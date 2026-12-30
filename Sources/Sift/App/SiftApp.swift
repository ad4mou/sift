import AppKit
import SwiftUI

@main
struct SiftApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        // `Sift --mcp`: run as the assistant's read-only mail tool server, no UI.
        if CommandLine.arguments.contains("--mcp") {
            Task.detached {
                await MCPServer().run()
                exit(0)
            }
            dispatchMain()
        }
    }

    var body: some Scene {
        MenuBarExtra(isInserted: menuBarIcon) {
            MenuBarContent(model: delegate.model, delegate: delegate)
        } label: {
            MenuBarLabel(model: delegate.model)
        }
    }

    /// Follows the setting. ⌘-dragging the icon off the menu bar turns it off too.
    private var menuBarIcon: Binding<Bool> {
        let model = delegate.model
        return Binding(
            get: { model.settings.showMenuBarIcon },
            set: { if model.settings.showMenuBarIcon != $0 { model.settings.showMenuBarIcon = $0 } })
    }
}

private struct MenuBarLabel: View {
    let model: AppModel
    var body: some View {
        let n = model.badgeCount
        HStack(spacing: 3) {
            Image(systemName: n > 0 ? "tray.full.fill" : "tray")
            if n > 0 { Text("\(n)") }
        }
    }
}

private struct MenuBarContent: View {
    let model: AppModel
    let delegate: AppDelegate

    var body: some View {
        Button("Quick Panel   \(combo(.quickPanel))") { delegate.togglePanel() }
        Button("Open Sift   \(combo(.showWindow))") { delegate.showWindow() }
        Divider()
        Text("\(model.count(.home)) unread important · \(model.count(.all)) in inboxes")
        if case .sorting(let done, let total) = model.phase {
            Text("Sorting with Claude… \(done)/\(total)")
        }
        if let p = model.claudeProblem { Text("⚠︎ \(p.prefix(60))") }
        if model.accessProblem != nil { Text("⚠︎ Needs Full Disk Access") }
        if Demo.isOn { Button("Receive Next Demo Email   ⌃⌥N") { Demo.receiveNext() } }
        Button("Check Now") { Task { await model.refresh() } }
        Divider()
        Button("Settings…") { delegate.showWindow(settings: true) }
        Button("Quit Sift") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private func combo(_ a: ShortcutAction) -> String { model.settings.binding(for: a).combo?.displayString ?? "" }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private lazy var panel = QuickPanelController(model: model, delegate: self)
    private lazy var window = MainWindowController(model: model)
    private var router: KeyboardRouter?
    private var hotKeys: GlobalHotKeys?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if Demo.isOn {
            Demo.pauseRealSift()
            // ⌃⌥N: the next demo email arrives.
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.keyCode == 45, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.control, .option] else { return event }
                Demo.receiveNext()
                return nil
            }
        }
        model.showInWindow = { [weak self] in self?.showWindow() }
        model.closePanel = { [weak self] in self?.panel.hide() }

        let router = KeyboardRouter { [weak self] action, window in
            guard let self else { return false }
            return self.model.perform(action, surface: self.panel.owns(window) ? .panel : .window)
        }
        router.onEscapeWhileEditing = { [weak self] window in
            guard let self else { return false }
            if self.panel.owns(window) {
                // Esc clears what you typed first, then closes.
                if self.model.quickBar.query.isEmpty { self.panel.hide() } else { self.model.quickBar.reset(""); self.model.quickBar.update(self.model) }
                return true
            }
            if self.model.isCommandBarVisible { self.model.closeCommandBar(); return true }
            // Esc closes what you're writing (it stays as a draft).
            if self.model.composer.draft != nil { self.model.composer.close(); return true }
            return false
        }
        router.update(settings: model.settings)
        router.start()
        self.router = router
        model.setKeyCapture = { [weak router] handler in router?.captureHandler = handler }

        let hotKeys = GlobalHotKeys { [weak self] action in
            switch action {
            case .quickPanel: self?.togglePanel()
            case .showWindow: self?.toggleWindow()
            default: break
            }
        }
        hotKeys.update(settings: model.settings)
        self.hotKeys = hotKeys
        model.onShortcutsChanged = { [weak self] in
            guard let self else { return }
            self.router?.update(settings: self.model.settings)
            self.hotKeys?.update(settings: self.model.settings)
        }

        model.start()
        // Without this, macOS slows down Sift's timers while its window is
        // closed (App Nap). The Mac can still sleep.
        backgroundActivity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                                   reason: "Sorting new mail")
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // Now for mail already here, again once Wi-Fi is surely back.
            for delay in [2.0, 15] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self?.model.catchUp("woke up") }
            }
        }
        // Opening Sift shows its window. The menu bar icon can hide behind the
        // notch, so never rely on it being the only way in. Started by macOS at
        // login, it stays in the background.
        if !Self.launchedAtLogin, !CommandLine.arguments.contains("--background") { showWindow() }
    }

    private var backgroundActivity: NSObjectProtocol?

    private static var launchedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// Quitting while an email is on its way: send it first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.composer.isBusy else { return .terminateNow }
        model.composer.onIdle = { DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: true) } }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { if Demo.isOn { Demo.resumeRealSift() } }

    func applicationDidBecomeActive(_ notification: Notification) { model.catchUp("opened") }

    /// Double-clicking Sift while it's running brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for var url in urls where url.scheme == (Demo.isOn ? "siftdemo" : "sift") {
            if Demo.isOn, let same = URL(string: url.absoluteString.replacingOccurrences(of: "siftdemo:", with: "sift:")) { url = same }
            if model.handle(url) { continue }
            switch url.host {
            case "panel":
                panel.show()
                // sift://panel?q=… opens it with text typed in.
                if let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value {
                    model.quickBar.query = q
                    model.quickBar.update(model)
                }
            case "settings": showWindow(settings: true)
            case "compose": model.newEmail()
            case "receive": Demo.receiveNext()
            case "test-notification": Notifier.shared.postTest()
            default: showWindow()
            }
        }
    }

    var failedHotKeys: Set<ShortcutAction> { hotKeys?.failed ?? [] }

    func togglePanel() { panel.isVisible ? panel.hide() : panel.show() }

    /// ⇧⌥M: Sift in front → hide it; otherwise bring the window up.
    func toggleWindow() {
        if NSApp.isActive, !panel.isVisible, window.window?.isVisible == true {
            NSApp.hide(nil)
        } else {
            showWindow()
        }
    }

    func showWindow(settings: Bool = false) {
        // Bring the window up first, while the panel still has the keyboard
        // (macOS grants activation to the app you're typing in), then close it.
        if settings { model.showSettings = true }
        window.show()
        panel.hide()
    }
}
