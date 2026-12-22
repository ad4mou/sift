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
        MenuBarExtra {
            MenuBarContent(model: delegate.model, delegate: delegate)
        } label: {
            MenuBarLabel(model: delegate.model)
        }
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
            guard self.model.isCommandBarVisible else { return false }
            self.model.closeCommandBar()
            return true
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
        // Opening Sift shows its window. The menu bar icon can hide behind the
        // notch, so never rely on it being the only way in.
        showWindow()
    }

    /// Double-clicking Sift while it's running brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "sift" {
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
