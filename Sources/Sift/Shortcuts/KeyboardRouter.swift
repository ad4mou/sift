import AppKit
import Carbon.HIToolbox

/// Routes key presses inside Sift (window and quick panel) to `ShortcutAction`s.
///
/// A local event monitor sees every key-down before views and menus, so any
/// binding works. Bindings without ⌘/⌥/⌃ are skipped while you type in a text
/// field, so searching for "e" doesn't archive anything. (Same as Flow.)
@MainActor
final class KeyboardRouter {
    private var monitor: Any?
    private var lookup: [KeyCombo: ShortcutAction] = [:]
    private let perform: (ShortcutAction, NSWindow?) -> Bool

    /// While set (a shortcut recorder is listening), keys go there instead.
    var captureHandler: ((NSEvent) -> Bool)?
    /// Tab / ⇧Tab (the panel uses it to switch lists). Return true if handled.
    var onTab: ((_ back: Bool, NSWindow?) -> Bool)?
    /// Esc inside a text field (⌘K closes itself). Return true if handled.
    var onEscapeWhileEditing: ((NSWindow?) -> Bool)?

    init(perform: @escaping (ShortcutAction, NSWindow?) -> Bool) {
        self.perform = perform
    }

    func update(settings: SiftSettings) {
        var lookup: [KeyCombo: ShortcutAction] = [:]
        for action in ShortcutAction.allCases where !action.isGlobal {
            if let combo = settings.binding(for: action).combo { lookup[combo] = action }
        }
        self.lookup = lookup
    }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            nonisolated(unsafe) let event = event
            let consumed = MainActor.assumeIsolated { self.handle(event) }
            return consumed ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        if let captureHandler { return captureHandler(event) }
        if event.keyCode == 48, !Self.isEditingText(in: event.window),
           let onTab, onTab(event.modifierFlags.contains(.shift), event.window) { return true }
        guard let combo = KeyCombo(event: event), let action = lookup[combo] else { return false }
        let editing = Self.isEditingText(in: event.window)
        if editing {
            // In a text field only modifier shortcuts work, plus Esc to leave it.
            if action == .back {
                if onEscapeWhileEditing?(event.window) == true { return true }
                event.window?.makeFirstResponder(nil); return true
            }
            guard combo.hasModifiers, action != .undo else { return false }
        }
        // Sheets (Settings) keep their own keys.
        if event.window?.sheetParent != nil || event.window?.attachedSheet != nil { return false }
        return perform(action, event.window)
    }

    static func isEditingText(in window: NSWindow?) -> Bool {
        guard let responder = window?.firstResponder else { return false }
        if let textView = responder as? NSTextView { return textView.isEditable }
        return responder is NSTextField
    }
}

/// System-wide hot keys via Carbon (no Accessibility permission needed).
@MainActor
final class GlobalHotKeys {
    private var refs: [EventHotKeyRef] = []
    private var actions: [UInt32: ShortcutAction] = [:]
    private var installed = false
    private let perform: (ShortcutAction) -> Void
    /// Combos macOS refused (usually taken by another app).
    private(set) var failed: Set<ShortcutAction> = []

    init(perform: @escaping (ShortcutAction) -> Void) {
        self.perform = perform
    }

    func update(settings: SiftSettings) {
        install()
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        actions.removeAll()
        failed.removeAll()
        for (i, action) in ShortcutAction.allCases.enumerated() where action.isGlobal {
            guard let combo = settings.binding(for: action).combo else { continue }
            guard let code = combo.carbonKeyCode else { failed.insert(action); continue }
            let id = UInt32(i + 1)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(code, combo.carbonModifiers, EventHotKeyID(signature: 0x5349_4654, id: id), // "SIFT"
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref); actions[id] = action } else { failed.insert(action) }
        }
    }

    fileprivate func fire(_ id: UInt32) {
        if let action = actions[id] { perform(action) }
    }

    private func install() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let keys = Unmanaged<GlobalHotKeys>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { keys.fire(hotKeyID.id) }
            return noErr
        }, 1, &spec, context, nil)
    }
}
