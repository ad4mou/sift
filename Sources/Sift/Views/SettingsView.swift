import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @State private var startsAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginProblem: String?

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("Instructions").tag(0)
                Text("Sorting").tag(1)
                Text("Appearance").tag(2)
                Text("Shortcuts").tag(3)
                Text("Rules").tag(4)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding()

            Group {
                switch tab {
                case 0: instructions
                case 1: sorting
                case 2: appearance
                case 3: ShortcutSettings(model: model)
                default: rules
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            Divider()
            HStack {
                Spacer()
                Button("Done") { model.saveInstructions(); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
    }

    // MARK: Instructions

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tell Claude what matters to you, in plain English. It reads this with every batch of email. “Important” mail shows on Home while unread.")
                .foregroundStyle(.secondary)
            TextEditor(text: $model.instructions)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("Save") { model.saveInstructions() }
                Button("Save and Re-sort Inbox") {
                    model.saveInstructions()
                    model.resort()
                }
                .help("Claude sorts the mail on screen again. Messages you moved yourself stay where you put them.")
                Spacer()
                Text("\(model.correctionCount) corrections learned").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal)
    }

    // MARK: Sorting

    private var sorting: some View {
        Form {
            Section("Claude") {
                Picker("Model", selection: $model.settings.model) {
                    Text("Sonnet (balanced)").tag("sonnet")
                    Text("Haiku (fastest, lightest on limits)").tag("haiku")
                    Text("Opus (most careful)").tag("opus")
                    if !["sonnet", "haiku", "opus"].contains(model.settings.model) {
                        Text(model.settings.model).tag(model.settings.model)
                    }
                }
                Stepper("Emails per request: \(model.settings.batchSize)", value: $model.settings.batchSize, in: 5...60, step: 5)
                LabeledContent("claude command") {
                    if let path = ClaudeClassifier.findClaude(model.settings.claudePath) {
                        Text(path).foregroundStyle(.secondary).textSelection(.enabled)
                    } else {
                        Text("Not found").foregroundStyle(.red)
                    }
                }
                TextField("Custom path (optional)", text: $model.settings.claudePath)
                if let p = model.claudeProblem {
                    HStack {
                        Text(p).foregroundStyle(.orange).font(.caption)
                        Button("Retry") { model.retryClaude() }
                    }
                }
            }
            Section("Background") {
                Toggle("Start Sift when I log in", isOn: Binding(get: { startsAtLogin }, set: setStartsAtLogin))
                Text(loginProblem ?? "Starts without a window. New mail is sorted whenever Sift is running and your Mac is awake.")
                    .font(.caption).foregroundStyle(loginProblem == nil ? Color.secondary : .orange)
            }
            Section("Notifications") {
                HStack {
                    Toggle("Notify me when Claude thinks I should know right away", isOn: $model.settings.notifications)
                    Spacer()
                    Button("Send a Test") { Notifier.shared.postTest() }
                }
                Text("Which emails count is up to your instructions. Only new mail notifies, never old mail.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Unsubscribe") {
                Toggle("Also ask the sender to stop, when they support one-click unsubscribe", isOn: $model.settings.unsubscribeOneClick)
                Text("Unsubscribing always moves the sender's mail to Unsubscribed. With this on, Sift also sends the standard one-click request (RFC 8058) in the background. No browser, no email.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Auto-archive") {
                Toggle("Archive automatically", isOn: $model.settings.autoArchive)
                ForEach([Category.security, .info, .noise, .unsubscribed]) { c in
                    Toggle(c.title, isOn: Binding(
                        get: { model.settings.autoArchiveCategories.contains(c) },
                        set: { on in
                            if on { model.settings.autoArchiveCategories.insert(c) } else { model.settings.autoArchiveCategories.remove(c) }
                        }))
                    .disabled(!model.settings.autoArchive)
                    .padding(.leading, 16)
                }
                Text("Only mail that arrives after you turn this on. Important or flagged mail and messages you moved yourself are never archived. Nothing is deleted.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Mail") {
                Toggle("Load remote images in emails", isOn: $model.settings.loadRemoteImages)
                    .help("Off blocks tracking pixels. You can still load them per message.")
                LabeledContent("Accounts") {
                    if let p = model.accountsProblem {
                        Button("Allow Sift to control Mail…") { model.openAutomationSettings() }.help(p)
                    } else {
                        Text(model.accountNames.joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                HStack {
                    Button("Full Disk Access…") { model.openFullDiskAccessSettings() }
                    Button("Show Data Folder") { NSWorkspace.shared.activateFileViewerSelecting([Store.stateURL]) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func setStartsAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginProblem = nil
        } catch { loginProblem = error.localizedDescription }
        startsAtLogin = SMAppService.mainApp.status == .enabled
        if on, !startsAtLogin, loginProblem == nil { loginProblem = "Allow Sift in System Settings → General → Login Items." }
    }

    // MARK: Appearance

    private var appearance: some View {
        Form {
            Section("Theme") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
                    ForEach(ThemePreset.all) { preset in
                        let selected = model.settings.theme.presetID == preset.id
                        Button {
                            model.settings.theme.presetID = preset.id
                            model.settings.theme.accentHex = nil
                        } label: {
                            VStack(spacing: 5) {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(LinearGradient(colors: preset.colors.map(\.color), startPoint: .topLeading, endPoint: .bottomTrailing))
                                    .frame(height: 46)
                                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? preset.accent.color : .clear, lineWidth: 2.5))
                                Text(preset.name).font(.caption)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
            Section("Accent") {
                HStack(spacing: 8) {
                    ForEach(AccentSwatches.all, id: \.self) { hex in
                        Circle().fill(RGB(hex: hex).color).frame(width: 20, height: 20)
                            .overlay(Circle().strokeBorder(.white, lineWidth: model.palette.accent.hex == hex ? 2 : 0))
                            .onTapGesture { model.settings.theme.accentHex = hex }
                    }
                }
            }
            Section("Menu bar") {
                Toggle("Show Sift in the menu bar", isOn: $model.settings.showMenuBarIcon)
                Text("When hidden, Sift keeps running. Open it with \(openHint).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Look") {
                Picker("Appearance", selection: $model.settings.theme.appearance) {
                    Text("Dark").tag(ThemeSettings.Appearance.dark)
                    Text("Light").tag(ThemeSettings.Appearance.light)
                    Text("System").tag(ThemeSettings.Appearance.system)
                }
                .pickerStyle(.segmented)
                Slider(value: $model.settings.theme.vividness, in: 0...1) { Text("Calm ↔ Vivid") }
                Toggle("Animated background", isOn: $model.settings.theme.animatedBackground)
                Picker("Rows", selection: $model.settings.theme.density) {
                    Text("Comfortable (with summary)").tag(ThemeSettings.Density.comfortable)
                    Text("Compact").tag(ThemeSettings.Density.compact)
                }
            }
        }
        .formStyle(.grouped)
    }

    /// "⌥M, ⇧⌥M or by opening the app again", with your own shortcuts.
    private var openHint: String {
        let keys = [ShortcutAction.quickPanel, .showWindow].compactMap { model.settings.binding(for: $0).combo?.displayString }
        return keys.isEmpty ? "the app itself, from Applications" : keys.joined(separator: ", ") + " or by opening the app again"
    }

    // MARK: Rules

    private var rules: some View {
        VStack(alignment: .leading) {
            if model.rules.isEmpty {
                ContentUnavailableView("No sender rules yet", systemImage: "line.3.horizontal.decrease.circle",
                                       description: Text("Right-click a message → “Always for…”, or Unsubscribe (U)."))
            } else {
                List {
                    ForEach(model.rules) { rule in
                        HStack {
                            Text(rule.pattern)
                            Spacer()
                            CategoryBadge(category: rule.category)
                            if rule.archive { Label("Archive", systemImage: "archivebox").font(.caption).foregroundStyle(.secondary) }
                            Button { model.removeRule(rule) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        .padding(.horizontal)
    }
}

// MARK: - Shortcuts

private struct ShortcutSettings: View {
    let model: AppModel

    var body: some View {
        Form {
            ForEach(ShortcutAction.Group.allCases, id: \.self) { group in
                Section(group == .anywhere ? "Anywhere (works from any app)" : group.rawValue) {
                    ForEach(ShortcutAction.allCases.filter { $0.group == group }) { action in
                        LabeledContent(action.title) {
                            ShortcutRecorder(model: model, combo: model.settings.binding(for: action).combo,
                                             conflict: conflict(for: action)) { combo in
                                model.settings.setBinding(ShortcutBinding(combo: combo), for: action)
                            }
                        }
                    }
                }
            }
            Section {
                HStack {
                    Text("Click a shortcut, then press the new keys. Delete clears it, Esc cancels. Single keys (like E) only work when you're not typing in a text field.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Restore Defaults") { model.settings.shortcuts = [:] }
                }
            }
        }
        .formStyle(.grouped)
    }

    /// Another action already using the same keys, if any.
    private func conflict(for action: ShortcutAction) -> String? {
        guard let combo = model.settings.binding(for: action).combo else { return nil }
        return ShortcutAction.allCases.first { $0 != action && model.settings.binding(for: $0).combo == combo }?.title
    }
}

/// A button that shows a shortcut and records a new one when clicked (from Flow).
struct ShortcutRecorder: View {
    let model: AppModel
    let combo: KeyCombo?
    var conflict: String?
    let onChange: (KeyCombo?) -> Void
    @State private var recording = false

    var body: some View {
        Button {
            recording ? stopRecording() : startRecording()
        } label: {
            Text(recording ? "Type keys…" : combo?.displayString ?? "None")
                .font(.system(.body, design: .rounded))
                .foregroundStyle(combo == nil && !recording ? .tertiary : .primary)
                .frame(width: 104)
        }
        .buttonStyle(.bordered)
        .tint(recording ? .accentColor : conflict != nil ? .orange : nil)
        .help(conflict.map { "Also used by “\($0)”" } ?? "Click to record a shortcut")
        .onDisappear { if recording { stopRecording() } }
    }

    private func startRecording() {
        recording = true
        model.setKeyCapture { event in
            switch event.keyCode {
            case 53: stopRecording() // Esc
            case 51, 117: onChange(nil); stopRecording() // Delete
            default:
                if let combo = KeyCombo(event: event) { onChange(combo); stopRecording() }
            }
            return true
        }
    }

    private func stopRecording() {
        recording = false
        model.setKeyCapture(nil)
    }
}
