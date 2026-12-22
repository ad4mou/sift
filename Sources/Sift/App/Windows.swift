import AppKit
import SwiftUI

/// A borderless panel that takes the keyboard without activating Sift, so it
/// pops up over any app like Spotlight or Raycast. (Same as Flow's.)
final class FloatingPanel: NSPanel {
    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        canHide = false // shows over a hidden (⌘H) Sift without unhiding its window
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var onFocusLost: (() -> Void)?
    private var shownAt = Date.distantPast
    private var resignObserver: NSObjectProtocol?

    func present() {
        if resignObserver == nil {
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: self, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.focusLost() }
            }
        }
        shownAt = Date()
        makeKeyAndOrderFront(nil)
    }

    private func focusLost() {
        guard isVisible else { return }
        if Date().timeIntervalSince(shownAt) < 0.6 {
            DispatchQueue.main.async { [weak self] in self?.makeKeyAndOrderFront(nil) }
        } else {
            onFocusLost?()
        }
    }
}

/// The quick panel (⌥M from anywhere).
@MainActor
final class QuickPanelController {
    private let model: AppModel
    private weak var delegate: AppDelegate?
    private var panel: FloatingPanel?
    static let width: CGFloat = 680

    init(model: AppModel, delegate: AppDelegate) {
        self.model = model
        self.delegate = delegate
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        model.quickBar.reset("")
        model.quickBar.recent = model.quickPanelItems()
        panel.contentView = makeContent() // fresh view each time, so it gets the keyboard
        if let screen = NSScreen.main?.visibleFrame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: screen.midX - size.width / 2, y: screen.maxY - size.height - screen.height * 0.12))
        }
        panel.present()
        Task { await MailActions.checkForNewMail() }
        Task {
            await model.findRecentCodes()
            await model.refresh()
            await model.findRecentCodes()
            if model.quickBar.query.isEmpty { model.quickBar.recent = model.quickPanelItems() }
        }
    }

    func hide() { panel?.orderOut(nil) }

    func owns(_ window: NSWindow?) -> Bool { window != nil && window === panel }

    private func makePanel() -> FloatingPanel {
        let panel = FloatingPanel(size: NSSize(width: Self.width + 80, height: 620))
        panel.hasShadow = false // the SwiftUI view draws its own; the rest is see-through
        panel.onFocusLost = { [weak self] in self?.hide() }
        return panel
    }

    private func makeContent() -> NSView {
        let root = CommandBarView(model: model, bar: model.quickBar, inPanel: true)
            .frame(width: Self.width)
            .shadow(color: .black.opacity(0.35), radius: 30, y: 14)
            .padding(.horizontal, 40).padding(.top, 10)
            .frame(maxHeight: .infinity, alignment: .top)
            .tint(model.palette.accentColor)
            .preferredColorScheme(model.settings.theme.colorScheme)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        return host
    }
}

/// The full window. Sift lives in the menu bar, so it only shows a Dock icon
/// while this window is open.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private(set) var window: NSWindow?

    init(model: AppModel) {
        self.model = model
    }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.setActivationPolicy(.regular)
        if NSApp.isHidden { NSApp.unhide(nil) }
        // Coming from the ⌥M panel or a hot key, another app is in front:
        // a plain activate() can be refused, leaving the window behind it.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        // Still refused (e.g. opened from the background)? Ask Launch Services,
        // like clicking Sift in the Dock.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard !NSApp.isActive else { return }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in }
        }
    }

    private func makeWindow() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "Sift"
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 760, height: 460)
        w.contentView = NSHostingView(rootView: MainView(model: model))
        w.setFrameAutosaveName("SiftMain")
        if !w.setFrameUsingName("SiftMain") { w.center() }
        w.delegate = self
        return w
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}
