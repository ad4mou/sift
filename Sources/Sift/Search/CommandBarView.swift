import SwiftUI

/// ⌘K: one box to search every email (any inbox, any folder, any year),
/// find a person, jump to a list, or ask the assistant.
struct CommandBarView: View {
    let model: AppModel
    let bar: CommandBar
    /// The ⌥M quick panel: no backdrop, recent mail before you type.
    let inPanel: Bool
    @FocusState private var focused: Bool

    init(model: AppModel, bar: CommandBar? = nil, inPanel: Bool = false) {
        self.model = model
        self.bar = bar ?? model.commandBar
        self.inPanel = inPanel
    }

    var body: some View {
        if inPanel {
            panel.onAppear { DispatchQueue.main.async { focused = true } }
        } else {
            overlay
        }
    }

    private var overlay: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .onTapGesture { model.closeCommandBar() }
            panel
                .frame(width: 700)
                .padding(.top, 70)
        }
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            field
            let items = bar.items
            if inPanel && bar.query.trimmingCharacters(in: .whitespaces).isEmpty {
                Divider().opacity(0.4)
                recentList(items)
            } else if !items.isEmpty || bar.searching {
                Divider().opacity(0.4)
                results(items)
            } else if !bar.query.trimmingCharacters(in: .whitespaces).isEmpty {
                Divider().opacity(0.4)
                Text("Nothing found").foregroundStyle(.secondary).padding(24)
            }
            Divider().opacity(0.4)
            footer
        }
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .shadow(color: .black.opacity(inPanel ? 0 : 0.35), radius: 40, y: 18)
    }

    /// Before you type in the quick panel: a fixed, short list. No scrolling.
    @ViewBuilder
    private func recentList(_ items: [CommandBar.Item]) -> some View {
        if items.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(model.palette.accentColor)
                Text("Nothing important lately").foregroundStyle(.secondary)
            }
            .font(.system(size: 13)).padding(20)
        } else {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                    if let header = header(for: item, previous: i > 0 ? items[i - 1] : nil) {
                        Text(header)
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 12).padding(.top, i == 0 ? 4 : 10).padding(.bottom, 3)
                    }
                    row(item, selected: i == bar.selected)
                        .contentShape(Rectangle())
                        .onTapGesture { run(item) }
                        .onHover { if $0 { bar.selected = i } }
                }
            }
            .padding(8)
        }
    }

    private func run(_ item: CommandBar.Item) { bar.run(item, model: model, inPanel: inPanel) }

    private var field: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary)
            TextField(inPanel ? "Search all mail, or ask Claude…" : "Search all mail, people, or go to…", text: Binding(
                get: { bar.query },
                set: { bar.query = $0; bar.update(model) }
            ))
            .textFieldStyle(.plain)
            .font(.system(size: 19))
            .focused($focused)
            .onKeyPress(keys: [.upArrow, .downArrow, .return, .tab]) { press in
                switch press.key {
                case .upArrow: bar.move(-1)
                case .downArrow, .tab: bar.move(press.key == .tab && press.modifiers.contains(.shift) ? -1 : 1)
                default:
                    let q = bar.query.trimmingCharacters(in: .whitespaces)
                    if press.modifiers.contains(.command), !q.isEmpty {
                        run(.showAll(q))
                    } else {
                        let items = bar.items
                        if items.indices.contains(bar.selected) { run(items[bar.selected]) }
                    }
                }
                return .handled
            }
            if bar.searching { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, 18).padding(.vertical, 15)
    }

    private func results(_ items: [CommandBar.Item]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        if let header = header(for: item, previous: i > 0 ? items[i - 1] : nil) {
                            Text(header)
                                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                .padding(.horizontal, 12).padding(.top, i == 0 ? 4 : 10).padding(.bottom, 3)
                        }
                        row(item, selected: i == bar.selected)
                            .id(item.id)
                            .contentShape(Rectangle())
                            .onTapGesture { run(item) }
                            .onHover { if $0 { bar.selected = i } }
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 460)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: bar.selected) {
                let items = bar.items
                if items.indices.contains(bar.selected) { proxy.scrollTo(items[bar.selected].id) }
            }
        }
    }

    private func kind(_ item: CommandBar.Item) -> Int {
        switch item {
        case .place: 0
        case .person: 1
        case .message, .showAll: 2
        case .findAI, .ask: 3
        case .code: 4
        case .fresh: 5
        case .recent: 6
        }
    }

    private func header(for item: CommandBar.Item, previous: CommandBar.Item?) -> String? {
        if let previous, kind(previous) == kind(item) { return nil }
        switch item {
        case .place: return "Go to"
        case .person: return "People"
        case .message: return "Mail"
        case .findAI: return "AI"
        case .showAll, .ask: return nil
        case .code: return "Verification code"
        case .fresh: return "Just arrived"
        case .recent: return "Recent important"

        }
    }

    @ViewBuilder
    private func row(_ item: CommandBar.Item, selected: Bool) -> some View {
        HStack(spacing: 11) {
            switch item {
            case .place(let p):
                IconTile(symbol: p.symbol, color: p.tint, size: 26)
                Text(p.title).font(.system(size: 13.5, weight: .medium))
                Spacer()
                if let hint = p.hint { keyCap(hint) }
            case .person(let p):
                Avatar(name: p.isMe ? "Me" : p.name, address: p.addresses.first ?? "", size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.name).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                    Text(p.addresses.prefix(3).joined(separator: ", ") + (p.addresses.count > 3 ? " +\(p.addresses.count - 3)" : ""))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(p.isMe ? "all you sent" : "\(p.count) emails").font(.system(size: 11.5)).foregroundStyle(.secondary)
            case .message(let m, let box):
                MessageResultRow(model: model, message: m, box: box, query: bar.query)
            case .showAll(let q):
                IconTile(symbol: "list.bullet", color: .gray, size: 26)
                Text("Show all results for “\(q)”").font(.system(size: 13.5, weight: .medium))
                Spacer()
                keyCap("⌘↩")
            case .findAI(let q):
                IconTile(symbol: "sparkle.magnifyingglass", color: model.palette.accentColor, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Find with AI").font(.system(size: 13.5, weight: .medium))
                    Text("Claude searches everything, keeps what fits “\(q)”, and opens the list")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            case .ask(let q):
                IconTile(symbol: "sparkles", color: model.palette.accentColor, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Ask the assistant").font(.system(size: 13.5, weight: .medium))
                    Text(q).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            case .code(let m, let code):
                IconTile(symbol: "key.fill", color: Category.security.color, size: 26)
                Text(code)
                    .font(.system(size: 20, weight: .semibold, design: .monospaced))
                    .foregroundStyle(model.palette.accentColor).textSelection(.enabled)
                VStack(alignment: .leading, spacing: 1) {
                    Text(m.displaySender).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text(m.subject).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(m.date.formatted(.relative(presentation: .named)))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                keyCap(selected ? "↩ copy" : "↩")
            case .recent(let m):
                RecentRow(model: model, message: m)
            case .fresh(let m):
                RecentRow(model: model, message: m, sorting: true)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(selected ? model.palette.accentTint.opacity(0.22) : .clear))
    }

    private func keyCap(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private var footer: some View {
        HStack(spacing: 14) {
            hint("↑↓", "move")
            hint("↩", "open")
            hint("⌘↩", "all results")
            hint("esc", "close")
            Spacer()
            if inPanel {
                Button { model.closePanel?(); model.showInWindow?() } label: { Image(systemName: "macwindow") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Open the Sift window")
            }
            if !inPanel {
            Text("from:  to:  is:unread  in:sent  \"phrase\"")
                .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary).lineLimit(1).fixedSize()
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            keyCap(key)
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
    }
}

/// An email in ⌘K: who, subject with your words highlighted, where it lives, when.
private struct MessageResultRow: View {
    let model: AppModel
    let message: MailMessage
    let box: String
    let query: String

    var body: some View {
        HStack(spacing: 11) { content }
    }

    @ViewBuilder
    private var content: some View {
        Avatar(name: message.fromMe ? "Me" : message.senderName, address: message.senderAddress, size: 26)
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(highlight(message.fromMe ? "You" : message.displaySender))
                    .font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                Text(highlight(message.subject.isEmpty ? "(no subject)" : message.subject))
                    .font(.system(size: 12.5)).lineLimit(1)
            }
            let line = model.decision(message)?.summary.nilIfEmpty ?? message.summary
            if !line.isEmpty {
                Text(highlight(line)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        Spacer(minLength: 8)
        if let d = model.decision(message) { CategoryIcon(category: d.category) }
        VStack(alignment: .trailing, spacing: 1) {
            Text(date).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            Text(where_).font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1)
        }
        .frame(minWidth: 70, alignment: .trailing)
    }

    private var date: String {
        let cal = Calendar.current
        if cal.isDateInToday(message.date) { return message.date.formatted(date: .omitted, time: .shortened) }
        if cal.isDate(message.date, equalTo: .now, toGranularity: .year) { return message.date.formatted(.dateTime.day().month(.abbreviated)) }
        return message.date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// "Inbox · School", "Sent · Gmail", "Archive · iCloud".
    private var where_: String {
        let last = box.split(separator: "/").last.map(String.init) ?? box
        let folder: String = switch last.lowercased() {
        case "inbox": "Inbox"
        case "sent messages", "sent items", "sent mail", "éléments envoyés": "Sent"
        case "all mail": "All Mail"
        default: last
        }
        return "\(folder) · \(model.accountName(message.accountID))"
    }

    private func highlight(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        let terms = SearchParser.parse(query).terms.filter { $0.count >= 2 }
        for term in terms {
            var searchRange = text.startIndex..<text.endIndex
            while let r = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange) {
                if let lo = AttributedString.Index(r.lowerBound, within: out), let hi = AttributedString.Index(r.upperBound, within: out) {
                    out[lo..<hi].foregroundColor = model.palette.accentColor
                    out[lo..<hi].inlinePresentationIntent = .stronglyEmphasized
                }
                searchRange = r.upperBound..<text.endIndex
            }
        }
        return out
    }
}

/// Quick panel, before you type: who, subject, Claude's one-liner, when.
private struct RecentRow: View {
    let model: AppModel
    let message: MailMessage
    var sorting = false

    var body: some View {
        HStack(spacing: 11) {
            Avatar(name: message.senderName, address: message.senderAddress, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    if !message.read {
                        Circle().fill(model.palette.accentColor).frame(width: 6, height: 6)
                    }
                    Text(message.displaySender)
                        .font(.system(size: 12.5, weight: message.read ? .medium : .bold)).lineLimit(1)
                    Text(message.subject.isEmpty ? "(no subject)" : message.subject)
                        .font(.system(size: 12.5)).foregroundStyle(message.read ? .secondary : .primary).lineLimit(1)
                }
                let line = model.decision(message)?.summary.nilIfEmpty ?? message.summary
                if !line.isEmpty {
                    Text(line).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let d = model.decision(message) { CategoryIcon(category: d.category) }
            if sorting {
                Text("sorting…").font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
            Text(shortDate(message.date)).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}
