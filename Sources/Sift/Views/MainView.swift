import SwiftUI

/// The window: sidebar · Home or (list + reader). Double-click / ↩ opens the
/// reader across the whole window; Esc or the back arrow returns.
struct MainView: View {
    @Bindable var model: AppModel

    var body: some View {
        let theme = model.settings.theme
        ZStack {
            BackgroundView(palette: model.palette, theme: theme, isActive: true)

            if model.accessProblem != nil {
                AccessCard(model: model).pane().padding(40)
            } else {
                HStack(spacing: 8) {
                    if !model.isSidebarHidden && !model.readerMaximized {
                        Sidebar(model: model)
                            .frame(width: 214)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    content
                    if model.isAssistantVisible {
                        AssistantView(model: model)
                            .frame(width: 340)
                            .pane()
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .padding(8)
                .padding(.top, 20) // under the transparent title bar
            }
        }
        .tint(model.palette.accentColor)
        .preferredColorScheme(theme.colorScheme)
        .animation(.easeOut(duration: 0.18), value: model.isSidebarHidden)
        .animation(.easeOut(duration: 0.18), value: model.isAssistantVisible)
        .animation(.easeOut(duration: 0.18), value: model.readerMaximized)
        .overlay {
            if model.isCommandBarVisible {
                CommandBarView(model: model)
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .animation(.easeOut(duration: 0.12), value: model.isCommandBarVisible)
        .overlay {
            if model.composer.draft?.kind == .new {
                ZStack {
                    Color.black.opacity(0.35).ignoresSafeArea().onTapGesture { model.composer.close() }
                    ComposerView(model: model).frame(maxWidth: 660).shadow(color: .black.opacity(0.4), radius: 30, y: 12).padding(30)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: model.composer.draft?.kind == .new)
        .banners(model)
        .sheet(isPresented: $model.showSettings) {
            SettingsView(model: model).frame(width: 720, height: 740)
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.readerMaximized, let m = model.openMessage {
            ReaderView(model: model, message: m, maximized: true)
                .id(m.rowID)
                .pane()
        } else if model.filter == .home {
            HomeView(model: model).pane()
        } else {
            HStack(spacing: 8) {
                MessageListPane(model: model)
                    .frame(minWidth: 320, idealWidth: 380, maxWidth: 440)
                    .pane()
                Group {
                    if let m = model.openMessage {
                        ReaderView(model: model, message: m, maximized: false).id(m.rowID)
                    } else if model.selection.count > 1 {
                        MultiSelectionView(model: model)
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "envelope.open").font(.system(size: 30)).foregroundStyle(.tertiary)
                            Text("Double-click or ↩ to read full window").font(.callout).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .pane()
            }
        }
    }
}

// MARK: - Sidebar

private struct Sidebar: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                IconTile(symbol: "line.3.horizontal.decrease", color: model.palette.accentColor, size: 24)
                Text("Sift").font(.system(size: 17, weight: .bold, design: .rounded))
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)

            Button { model.openCommandBar() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    Text("Search").foregroundStyle(.secondary)
                    Spacer()
                    Text(model.settings.binding(for: .search).combo?.displayString ?? "⌘K")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.tertiary)
                }
                .font(.system(size: 13))
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(0.08)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 2).padding(.bottom, 10)

            row(.home)
            row(.important)
            row(.all)

            Text("Categories")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
            ForEach(Category.allCases) { row(.category($0)) }
            if model.count(.unsorted) > 0 { row(.unsorted).padding(.top, 8) }

            Spacer()
            StatusLine(model: model).padding(.horizontal, 10).padding(.bottom, 6)
            HStack {
                Button { model.showSettings = true } label: { Image(systemName: "gearshape") }
                    .help("Settings (⌘,)").keyboardShortcut(",")
                Button { model.isAssistantVisible.toggle() } label: { Image(systemName: "sparkle.magnifyingglass") }
                    .help("Ask your mail (⌘⇧B)")
                Button { model.newEmail() } label: { Image(systemName: "square.and.pencil") }
                    .help("New email (\(model.settings.binding(for: .newEmail).combo?.displayString ?? ""))")
                Spacer()
                Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Check for new mail")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 10)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 6)
        .frame(maxHeight: .infinity, alignment: .top)
        .pane()
    }

    private func row(_ f: Filter) -> some View {
        let selected = model.filter == f
        let n = f == .home || f == .important ? model.count(f == .home ? .home : .important) : model.unreadCount(f)
        return Button { model.filter = f } label: {
            HStack(spacing: 9) {
                IconTile(symbol: f.symbol, color: f.tint.color, size: 22)
                Text(f.title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer()
                if n > 0 {
                    Text("\(n)").font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? .white.opacity(0.12) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Mark All as Read") { model.markAllRead(f) }.disabled(model.unreadCount(f) == 0)
        }
    }
}

// MARK: - Home

/// Only what matters: unread important mail as cards. Empty = nothing to see.
private struct HomeView: View {
    let model: AppModel

    var body: some View {
        let cards = model.messages(in: .home)
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(greeting).font(.system(size: 28, weight: .bold, design: .rounded))
                Text(subtitle(cards.count)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 28).padding(.top, 26)

            if cards.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 54))
                        .foregroundStyle(model.palette.accentColor.gradient)
                    Text("Nothing needs you").font(.title3.weight(.semibold))
                    Text(quietSummary).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 520), spacing: 14)], spacing: 14) {
                            ForEach(cards) { m in
                                HomeCard(model: model, message: m, selected: model.homeSelection == m.rowID)
                                    .id(m.rowID)
                                    .onTapGesture(count: 2) { model.read(m) }
                                    .onTapGesture { model.homeSelection = m.rowID }
                            }
                        }
                        .padding(.horizontal, 28).padding(.bottom, 28)
                    }
                    .onChange(of: model.homeSelection) { _, id in
                        if let id { withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(id) } }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            if model.homeSelection == nil || !cards.contains(where: { $0.rowID == model.homeSelection }) {
                model.homeSelection = cards.first?.rowID
            }
        }
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }

    private func subtitle(_ n: Int) -> String {
        let date = Date().formatted(.dateTime.weekday(.wide).day().month(.wide))
        return n == 0 ? date : "\(date) · \(n) to look at"
    }

    /// A calm one-liner about everything else.
    private var quietSummary: String {
        let parts = [Category.work, .info, .noise].compactMap { c -> String? in
            let n = model.unreadCount(.category(c))
            return n > 0 ? "\(n) unread in \(c.shortTitle)" : nil
        }
        return parts.isEmpty ? "Your inboxes are calm." : parts.joined(separator: " · ")
    }
}

private struct HomeCard: View {
    let model: AppModel
    let message: MailMessage
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        let d = model.decision(message)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Avatar(name: message.senderName, address: message.senderAddress, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(message.displaySender).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(model.accountName(message.accountID)).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
                Spacer()
                if hovering || selected {
                    HStack(spacing: 2) {
                        iconButton("checkmark", "Mark read (R)") { model.setRead(model.threadMembers(of: message), true) }
                        iconButton("archivebox", "Archive (E)") { model.archive(model.threadMembers(of: message)) }
                    }
                } else {
                    Text(shortDate(message.date)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(message.subject.isEmpty ? "(no subject)" : message.subject)
                .font(.system(size: 14, weight: .semibold)).lineLimit(2)
            if let s = d?.summary, !s.isEmpty {
                Text(s).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2)
            }
            if let d { CategoryBadge(category: d.category) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(hovering ? 0.1 : 0.06)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(selected ? model.palette.accentColor : .white.opacity(0.08), lineWidth: selected ? 2 : 1))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { MessageMenu(model: model, messages: [message]) }
    }

    private func iconButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 24, height: 24)
                .background(.white.opacity(0.1), in: Circle())
        }
        .buttonStyle(.plain).help(help)
    }
}

// MARK: - List

private struct MessageListPane: View {
    @Bindable var model: AppModel
    @State private var anchor: Int64?

    var body: some View {
        let list = model.currentList
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                IconTile(symbol: model.filter == .results && model.searchIsAI ? "sparkles" : model.filter.symbol,
                         color: model.filter == .results && model.searchIsAI ? model.palette.accentColor : model.filter.tint.color, size: 24)
                Text(model.filter == .results ? model.searchTitle : model.filter.title)
                    .font(.system(size: 16, weight: .bold, design: .rounded)).lineLimit(1)
                Spacer()
                let unread = model.unreadCount(model.filter)
                if unread > 0 {
                    Button { model.markAllRead(model.filter) } label: {
                        Label("\(unread) unread", systemImage: "checkmark.circle")
                            .font(.caption.weight(.medium)).monospacedDigit()
                    }
                    .buttonStyle(PillButtonStyle())
                    .help("Mark all as read (\(model.settings.binding(for: .markAllRead).combo?.displayString ?? "⇧R"))")
                } else {
                    Text("\(list.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                if model.filter == .results {
                    SmallIconButton(symbol: "xmark", help: "Close results (Esc)") { model.filter = .home }
                }
            }
            .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 10)

            if list.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "tray").font(.system(size: 28)).foregroundStyle(.tertiary)
                    Text(model.filter == .results ? "No matches" : "Nothing here").foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(list) { m in
                                MessageRow(model: model, message: m, selected: model.selection.contains(m.rowID),
                                           showCategory: model.filter == .all || model.filter == .important || model.filter == .results)
                                    .id(m.rowID)
                                    .onTapGesture(count: 2) { model.read(m) }
                                    .onTapGesture { click(m, in: list) }
                                    .contextMenu {
                                        MessageMenu(model: model, messages: model.selection.contains(m.rowID) ? model.selectedMessages : [m])
                                    }
                            }
                        }
                        .padding(.horizontal, 6).padding(.bottom, 8)
                    }
                    .onChange(of: model.selection) { _, ids in
                        if ids.count == 1, let id = ids.first { withAnimation(.easeOut(duration: 0.1)) { proxy.scrollTo(id) } }
                    }
                }
            }
        }
    }

    /// Click selects, ⌘-click toggles, ⇧-click selects a range.
    private func click(_ m: MailMessage, in list: [MailMessage]) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if model.selection.contains(m.rowID) { model.selection.remove(m.rowID) } else { model.selection.insert(m.rowID) }
        } else if flags.contains(.shift), let anchor,
                  let a = list.firstIndex(where: { $0.rowID == anchor }), let b = list.firstIndex(where: { $0.rowID == m.rowID }) {
            model.selection = Set(list[min(a, b)...max(a, b)].map(\.rowID))
            return
        } else {
            model.selection = [m.rowID]
        }
        anchor = m.rowID
    }
}

/// Right-click menu.
struct MessageMenu: View {
    let model: AppModel
    let messages: [MailMessage]

    var body: some View {
        if let m = messages.first, messages.count == 1 { Button("Open Full Window") { model.read(m) } }
        Button("Archive") { model.archive(messages.flatMap(model.threadMembers)) }
        Button(messages.allSatisfy(\.flagged) ? "Unflag" : "Flag") { model.toggleFlag(messages) }
        Button(messages.allSatisfy(\.read) ? "Mark as Unread" : "Mark as Read") { model.toggleRead(messages) }
        Button(messages.allSatisfy(model.isImportant) ? "Not Important" : "Mark Important") {
            model.setImportant(messages, !messages.allSatisfy(model.isImportant))
        }
        Divider()
        Menu("Move to") {
            ForEach(Category.sortable) { c in Button(c.title) { model.setCategory(messages, c) } }
        }
        if let m = messages.first, messages.count == 1 {
            Menu("Always for \(m.senderAddress)") {
                ForEach(Category.sortable) { c in
                    Button(c.title) { model.addRule(for: m, category: c, archive: false) }
                }
                Divider()
                ForEach(Category.sortable) { c in
                    Button("\(c.title) for all of @\(m.senderDomain)") { model.addRule(for: m, category: c, archive: false, wholeDomain: true) }
                }
                Divider()
                Button("Always Archive") { model.addRule(for: m, category: .noise, archive: true) }
            }
            Button("Unsubscribe") { model.unsubscribe(m) }
            Divider()
            Button("Reply") { model.compose(.reply, m) }
            Button("Reply All") { model.compose(.replyAll, m) }
            Button("Forward") { model.compose(.forward, m) }
            Divider()
            Button("Open in Mail.app") { model.openInMail(m) }
        }
    }
}

private struct MultiSelectionView: View {
    let model: AppModel

    var body: some View {
        let list = model.selectedMessages
        VStack(spacing: 14) {
            Text("\(list.count) messages selected").font(.title3.bold())
            HStack(spacing: 6) {
                Button { model.archive(list.flatMap(model.threadMembers)) } label: { PillLabel(title: "Archive", symbol: "archivebox", key: "E") }
                    .buttonStyle(PillButtonStyle(prominent: true))
                Button { model.setRead(list.flatMap(model.threadMembers), true) } label: { PillLabel(title: "Mark Read", symbol: "envelope.open") }
                    .buttonStyle(PillButtonStyle())
                Menu {
                    ForEach(Category.sortable) { c in Button(c.title) { model.setCategory(list, c) } }
                } label: {
                    PillLabel(title: "Move to", symbol: "tray.and.arrow.down")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .background(Capsule(style: .continuous).fill(.white.opacity(0.07)))
                        .overlay(Capsule(style: .continuous).strokeBorder(.white.opacity(0.1)))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
