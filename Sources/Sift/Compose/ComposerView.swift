import SwiftUI
import UniformTypeIdentifiers

/// Where you write: under a conversation for replies and forwards, or as a
/// card over the window for a new email. ⌘↩ sends, Esc closes (kept as a draft).
struct ComposerView: View {
    let model: AppModel
    @State private var showCopies = false
    @State private var dropping = false
    @FocusState private var focus: Field?

    enum Field: Hashable { case to, cc, bcc, subject, text }

    /// The open draft; edits go straight to the composer, which saves them.
    private var draft: Binding<Draft> {
        Binding(get: { model.composer.draft ?? Draft(kind: .new, from: Recipient(address: ""), accountID: "") },
                set: { if model.composer.draft != nil { model.composer.draft = $0 } })
    }

    var body: some View {
        let d = draft.wrappedValue
        VStack(alignment: .leading, spacing: 0) {
            header(d)
            RecipientField(model: model, title: "To", list: draft.to, field: .to, focus: $focus) {
                if !showCopies { Button("Cc Bcc") { showCopies = true; focus = .cc }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary) }
            }
            if showCopies {
                RecipientField(model: model, title: "Cc", list: draft.cc, field: .cc, focus: $focus) { EmptyView() }
                RecipientField(model: model, title: "Bcc", list: draft.bcc, field: .bcc, focus: $focus) { EmptyView() }
            }
            if d.kind == .new || d.kind == .forward {
                HStack(spacing: 8) {
                    Text("Subject").foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                    TextField("", text: draft.subject).textFieldStyle(.plain).focused($focus, equals: .subject)
                }
                .font(.system(size: 13)).padding(.vertical, 7)
                line
            }
            TextEditor(text: draft.text)
                .font(.system(size: 14))
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .focused($focus, equals: .text)
                .frame(minHeight: d.kind == .new ? 220 : 90, maxHeight: d.kind == .new ? 380 : 220)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, -5).padding(.vertical, 8)
            files(d)
            footer(d)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(dropping ? model.palette.accentColor : .white.opacity(0.12), lineWidth: dropping ? 2 : 1))
        .dropDestination(for: URL.self) { urls, _ in attach(urls); return true } isTargeted: { dropping = $0 }
        .onAppear { arrive() }
        .onChange(of: model.composer.focusRequest) { arrive() }
    }

    private var line: some View { Rectangle().fill(.white.opacity(0.07)).frame(height: 1) }

    private func arrive() {
        guard let d = model.composer.draft else { return }
        showCopies = !d.cc.isEmpty || !d.bcc.isEmpty
        // The field exists a moment after the box appears.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { focus = d.to.isEmpty ? .to : .text }
    }

    private func header(_ d: Draft) -> some View {
        HStack(spacing: 8) {
            Image(systemName: d.kind.symbol).foregroundStyle(model.palette.accentColor)
            Text(d.kind.title).fontWeight(.semibold)
            Text("from").foregroundStyle(.secondary)
            Menu {
                ForEach(model.senders, id: \.address) { s in
                    Button(s.name == s.address ? s.address : "\(s.name) · \(s.address)") {
                        var n = d; n.from = Recipient(address: s.address); n.accountID = s.accountID; draft.wrappedValue = n
                    }
                }
            } label: { Text(d.from.address) }
                .menuStyle(.borderlessButton).fixedSize()
            Spacer()
            Button { model.composer.close() } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Close and keep as a draft (esc)")
        }
        .font(.system(size: 13)).padding(.bottom, 8)
    }

    @ViewBuilder
    private func files(_ d: Draft) -> some View {
        let originals = d.kind == .forward ? (model.composer.original?.attachments ?? []).filter { !d.skipped.contains($0.name) } : []
        if !d.files.isEmpty || !originals.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(originals) { a in chip(a.name) { draft.wrappedValue.skipped.insert(a.name) } }
                    ForEach(d.files, id: \.self) { u in chip(u.lastPathComponent) { draft.wrappedValue.files.removeAll { $0 == u } } }
                }
            }
            .padding(.bottom, 10)
        }
    }

    private func chip(_ name: String, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "paperclip").foregroundStyle(.secondary)
            Text(name).lineLimit(1)
            Button(action: remove) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .font(.caption).padding(.horizontal, 10).padding(.vertical, 5)
        .background(.white.opacity(0.08), in: Capsule())
    }

    private func footer(_ d: Draft) -> some View {
        HStack(spacing: 8) {
            Button { model.sendDraft() } label: { PillLabel(title: "Send", symbol: "paperplane.fill", key: "⌘↩") }
                .buttonStyle(PillButtonStyle(tint: model.palette.accentColor, prominent: true))
                .keyboardShortcut(.return, modifiers: .command)
            Button { pickFiles() } label: { PillLabel(title: "Attach", symbol: "paperclip") }
                .buttonStyle(PillButtonStyle())
            Spacer()
            if d.source != nil {
                Text(d.kind == .forward ? "The original email is included" : "Their email is quoted below yours")
                    .font(.caption).foregroundStyle(.tertiary).lineLimit(1)
            }
            Button { model.composer.discard() } label: { Image(systemName: "trash") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Delete this draft")
        }
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Attach"
        if panel.runModal() == .OK { attach(panel.urls) }
    }

    private func attach(_ urls: [URL]) {
        let files = urls.filter { $0.isFileURL && !$0.hasDirectoryPath && !draft.wrappedValue.files.contains($0) }
        if !files.isEmpty { draft.wrappedValue.files += files }
    }
}

extension Draft.Kind {
    var title: String {
        switch self {
        case .new: "New email"
        case .reply: "Reply"
        case .replyAll: "Reply all"
        case .forward: "Forward"
        }
    }

    var symbol: String {
        switch self {
        case .new: "square.and.pencil"
        case .reply: "arrowshape.turn.up.left.fill"
        case .replyAll: "arrowshape.turn.up.left.2.fill"
        case .forward: "arrowshape.turn.up.right.fill"
        }
    }
}

/// People as chips, with suggestions from everyone you've exchanged mail with.
private struct RecipientField<Extra: View>: View {
    let model: AppModel
    let title: String
    @Binding var list: [Recipient]
    let field: ComposerView.Field
    @FocusState.Binding var focus: ComposerView.Field?
    @ViewBuilder let extra: Extra
    @State private var typed = ""
    @State private var suggestions: [Recipient] = []
    @State private var picked = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                FlowLayout(spacing: 5) {
                    ForEach(list) { r in chip(r) }
                    TextField("", text: $typed)
                        .textFieldStyle(.plain).frame(width: 220).padding(.vertical, 3)
                        .focused($focus, equals: field)
                        .onSubmit { commit(suggestion: true) }
                        .onKeyPress(.downArrow) { move(1) }
                        .onKeyPress(.upArrow) { move(-1) }
                        .onKeyPress(.delete) {
                            guard typed.isEmpty, !list.isEmpty else { return .ignored }
                            list.removeLast(); return .handled
                        }
                }
                extra
            }
            .font(.system(size: 13)).padding(.vertical, 4)
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(suggestions.enumerated()), id: \.element.id) { i, r in
                        Button { add(r) } label: {
                            HStack(spacing: 8) {
                                Avatar(name: r.name, address: r.address, size: 22)
                                Text(r.label)
                                if !r.name.isEmpty { Text(r.address).foregroundStyle(.secondary) }
                                Spacer()
                            }
                            .lineLimit(1).font(.system(size: 12.5)).padding(.horizontal, 8).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 7).fill(i == picked ? .white.opacity(0.1) : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, 52).padding(.bottom, 6)
            }
            Rectangle().fill(.white.opacity(0.07)).frame(height: 1)
        }
        .onChange(of: typed) {
            if typed.contains(where: { ",;".contains($0) }) { commit(suggestion: false) }
        }
        .onChange(of: focus) { if focus != field { commit(suggestion: false) } }
        .task(id: typed) {
            picked = 0
            let t = typed.trimmingCharacters(in: .whitespaces)
            guard t.count >= 2 else { suggestions = []; return }
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            let found = await model.people(matching: t)
            guard !Task.isCancelled else { return }
            let have = Set(list.map(\.id))
            suggestions = Array(found.flatMap { p in
                p.addresses.prefix(3).map { Recipient(name: p.isMe || p.name == $0 ? "" : p.name, address: $0) }
            }.filter { $0.isValid && !have.contains($0.id) }.prefix(5))
        }
    }

    private func chip(_ r: Recipient) -> some View {
        HStack(spacing: 5) {
            Text(r.label).lineLimit(1)
            Button { list.removeAll { $0.id == r.id } } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .foregroundStyle(r.isValid ? AnyShapeStyle(.primary) : AnyShapeStyle(.red))
        .padding(.horizontal, 9).padding(.vertical, 3)
        .background(.white.opacity(0.1), in: Capsule())
        .help(r.address)
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard !suggestions.isEmpty else { return .ignored }
        picked = min(max(picked + step, 0), suggestions.count - 1)
        return .handled
    }

    private func add(_ r: Recipient) {
        if !list.contains(where: { $0.id == r.id }) { list.append(r) }
        typed = ""
        suggestions = []
        focus = field
    }

    /// ↩ takes the highlighted person; a comma or leaving the field keeps what you typed.
    private func commit(suggestion: Bool) {
        let t = typed.trimmingCharacters(in: CharacterSet(charactersIn: ",; "))
        if suggestion, !Recipient.isAddress(t), suggestions.indices.contains(picked) { add(suggestions[picked]); return }
        guard !t.isEmpty else { typed = ""; return }
        let parsed = Recipient.parse(t)
        for r in parsed.isEmpty ? [Recipient(address: t)] : parsed where !list.contains(where: { $0.id == r.id }) { list.append(r) }
        typed = ""
        suggestions = []
    }
}

/// Lays views out in rows, wrapping when a row is full.
private struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (p, v) in zip(arrange(bounds.width, subviews).points, subviews) {
            v.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }

    private func arrange(_ width: CGFloat, _ views: Subviews) -> (points: [CGPoint], width: CGFloat, height: CGFloat) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for v in views {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            points.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            row = max(row, s.height)
            widest = max(widest, x - spacing)
        }
        return (points, widest, y + row)
    }
}

/// Reply · Reply All · Forward, at the bottom of a conversation.
struct ReplyBar: View {
    let model: AppModel
    let message: MailMessage

    var body: some View {
        ViewThatFits(in: .horizontal) { row(.full); row(.label); row(.icon) }
            .padding(.horizontal, 16).padding(.vertical, 9)
            .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.06)).frame(height: 1) }
    }

    private func row(_ style: PillLabel.Style) -> some View {
        HStack(spacing: 6) {
            button(.reply, .reply, "Reply", style, prominent: true)
            button(.replyAll, .replyAll, "Reply All", style)
            button(.forward, .forward, "Forward", style)
            Spacer(minLength: 0)
        }
    }

    private func button(_ kind: Draft.Kind, _ action: ShortcutAction, _ title: String, _ style: PillLabel.Style, prominent: Bool = false) -> some View {
        Button { model.compose(kind, message) } label: {
            PillLabel(title: title, symbol: kind.symbol, key: model.settings.binding(for: action).combo?.displayString, style: style)
        }
        .buttonStyle(PillButtonStyle(prominent: prominent)).help(title)
    }
}
