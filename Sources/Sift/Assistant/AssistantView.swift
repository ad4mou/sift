import SwiftUI

/// The assistant pane on the right of the window (⌘⇧B).
struct AssistantView: View {
    @Bindable var model: AppModel
    @FocusState private var inputFocused: Bool

    private var assistant: Assistant { model.assistant }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                IconTile(symbol: "sparkle.magnifyingglass", color: model.palette.accentColor, size: 24)
                Text("Ask your mail").font(.system(size: 15, weight: .bold, design: .rounded))
                Spacer()
                if !assistant.items.isEmpty {
                    Button { assistant.newChat() } label: { Image(systemName: "square.and.pencil") }
                        .buttonStyle(.borderless).help("New conversation")
                }
                Button { model.isAssistantVisible = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).help("Hide (⌘⇧B)")
            }
            .padding(.horizontal, 14).padding(.vertical, 12)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if assistant.items.isEmpty { examples }
                        ForEach(assistant.items) { item in
                            bubble(item).id(item.id)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: assistant.items) {
                    if let last = assistant.items.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask anything about your email…", text: Binding(get: { assistant.draft }, set: { assistant.draft = $0 }), axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .focused($inputFocused)
                    .onSubmit(send)
                if assistant.running {
                    Button { assistant.stop() } label: { Image(systemName: "stop.circle.fill").font(.title3) }
                        .buttonStyle(.plain).help("Stop")
                } else {
                    Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title3) }
                        .buttonStyle(.plain)
                        .foregroundStyle(assistant.draft.isEmpty ? Color.secondary : model.palette.accentColor)
                        .disabled(assistant.draft.isEmpty)
                }
            }
            .padding(10)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            .padding(10)
        }
        .environment(\.openURL, OpenURLAction { url in
            model.handle(url) ? .handled : .systemAction
        })
        .onAppear { inputFocused = true }
        .onChange(of: model.assistantFocusRequest) { inputFocused = true }
    }

    private func send() {
        assistant.send(model: model.settings.model, claudePath: model.settings.claudePath,
                       accounts: model.accountNames)
    }

    private var examples: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Claude searches all your mail, every account and year, and reads only what it needs. Ask for a list and it opens it as a page.")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(["What was my exam ranking?", "When is my next exam?", "List every reply I got to my internship applications"], id: \.self) { q in
                Button {
                    model.assistant.draft = q
                    send()
                } label: {
                    Text(q).font(.callout)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.white.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func bubble(_ item: Assistant.Item) -> some View {
        switch item.role {
        case .user:
            Text(item.text)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(model.palette.accentTint.opacity(0.3), in: RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .textSelection(.enabled)
        case .assistant, .error:
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(item.steps.enumerated()), id: \.offset) { _, step in
                    Label(step, systemImage: step.hasPrefix("Reading") ? "envelope.open" : "magnifyingglass")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if item.text.isEmpty && !item.done {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Thinking…").font(.caption).foregroundStyle(.secondary) }
                }
                if !item.text.isEmpty {
                    Text(Self.markdown(item.text))
                        .foregroundStyle(item.role == .error ? .orange : .primary)
                        .textSelection(.enabled)
                        .tint(model.palette.accentColor)
                }
                if let r = item.results {
                    Button { model.showAIResults(r) } label: {
                        PillLabel(title: "\(r.title) · \(r.ids.count)", symbol: "list.bullet.rectangle")
                    }
                    .buttonStyle(PillButtonStyle(tint: model.palette.accentColor))
                    .help("Open this list")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}
