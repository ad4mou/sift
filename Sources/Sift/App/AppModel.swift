import AppKit
import Observation
import os

enum Log {
    static let app = Logger(subsystem: Bundle.main.bundleIdentifier ?? "sift", category: "app")
}

/// What the window shows.
enum Filter: Hashable, Sendable {
    /// Unread important mail only, as cards. The landing page.
    case home
    /// Everything marked important (read or not).
    case important
    /// Every inbox, unfiltered.
    case all
    case category(Category)
    /// Not sorted yet.
    case unsorted
    /// ⌘K search results: any mailbox, any year.
    case results

    var title: String {
        switch self {
        case .home: "Home"
        case .important: "Important"
        case .all: "All Inboxes"
        case .category(let c): c.title
        case .unsorted: "Sorting…"
        case .results: "Search"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .important: "star.fill"
        case .all: "tray.2.fill"
        case .category(let c): c.symbol
        case .unsorted: "hourglass"
        case .results: "magnifyingglass"
        }
    }

    var tint: RGB {
        switch self {
        case .home: RGB(hex: "#9D7BFF")
        case .important: RGB(hex: "#FFC940")
        case .all: RGB(hex: "#8E9AAF")
        case .category(let c): RGB(c.color)
        case .unsorted, .results: RGB(hex: "#8E9AAF")
        }
    }
}

/// A short message at the bottom of the window/panel, optionally with Undo.
struct Banner: Equatable {
    var text: String
    var isError = false
    var canUndo = false
    var seconds = 4.0
    var id = UUID()
}

/// Which surface a key press came from.
enum Surface { case window, panel }

/// All of Sift's state and every action. Views read from it and call into it.
@MainActor
@Observable
final class AppModel {
    // MARK: State

    private(set) var messages: [MailMessage] = [] {
        didSet { threads = Dictionary(grouping: messages.filter { $0.conversationID != 0 }, by: \.conversationID) }
    }
    /// Inbox messages per conversation (newest first).
    private var threads: [Int64: [MailMessage]] = [:]
    private(set) var state = Store.loadState()
    var settings = Store.loadSettings() {
        didSet {
            guard settings != oldValue else { return }
            if settings.autoArchive && !oldValue.autoArchive { state.autoArchiveSince = Date(); saveState() }
            Store.save(settings)
            if settings.shortcuts != oldValue.shortcuts { onShortcutsChanged?() }
        }
    }
    var instructions = Store.loadInstructions()
    private(set) var accounts: [String: AccountInfo] = [:]
    private(set) var details: [String: MessageDetails] = [:]
    /// Keys removed from the list before Mail confirms (archive is optimistic).
    private(set) var hidden: Set<String> = []

    enum Phase: Equatable { case idle, reading, sorting(done: Int, total: Int) }
    private(set) var phase: Phase = .idle
    private(set) var accessProblem: MailAccessError?
    private(set) var claudeProblem: String?
    private(set) var accountsProblem: String?
    private(set) var lastSync: Date?
    var banner: Banner?

    // Window
    var filter: Filter = .home {
        didSet { if filter != oldValue { selection = []; readerMaximized = false } }
    }
    var selection: Set<Int64> = []
    var homeSelection: Int64?
    /// ⌘K: search everything / go anywhere.
    var isCommandBarVisible = false
    let commandBar = CommandBar()
    /// The ⌥M quick panel's search bar.
    let quickBar = CommandBar()
    /// Codes found in recent Security mail (row id → code), for the quick panel.
    private var codeCache: [Int64: String?] = [:]

    /// What the quick panel shows before you type, newest first and short on
    /// purpose (it never scrolls): fresh codes, mail that just arrived and
    /// isn't sorted yet, then the latest important mail.
    func quickPanelItems(limit: Int = 6) -> [CommandBar.Item] {
        let codeCutoff = Date().addingTimeInterval(-20 * 60)
        let codes: [CommandBar.Item] = messages
            .filter { $0.date > codeCutoff && decision($0).map { $0.category == .security } ?? true }
            .sorted { $0.date > $1.date }
            .compactMap { m in (codeCache[m.rowID] ?? nil).map { .code(m, $0) } }
            .prefix(2).map { $0 }
        let shown = Set(codes.map(\.id))
        let freshCutoff = Date().addingTimeInterval(-30 * 60)
        let fresh: [CommandBar.Item] = messages
            .filter { $0.date > freshCutoff && !$0.read && decision($0) == nil && !shown.contains("code:\($0.rowID)") }
            .sorted { $0.date > $1.date }
            .prefix(3)
            .map { .fresh($0) }
        let important = messages(in: .important)
            .sorted { $0.date > $1.date }
            .filter { m in !shown.contains("code:\(m.rowID)") }
            .prefix(max(0, limit - codes.count - fresh.count))
            .map { CommandBar.Item.recent($0) }
        return codes + fresh + important
    }

    /// Opening the quick panel: ask Mail to fetch, and look for fresh codes.
    func findRecentCodes() async {
        await fastLane()
        updatePanelItems()
    }
    /// What the Search list shows (from ⌘K), and its title.
    var searchResults: [MailMessage] = []
    var searchTitle = ""
    /// The Search list was put together by the assistant.
    var searchIsAI = false
    var showSettings = false
    var isSidebarHidden = false
    /// The reader fills the window (double-click / ↩). Esc goes back.
    var readerMaximized = false
    /// The assistant pane on the right (⌘⇧B).
    var isAssistantVisible = false
    /// How conversations are shown in the reader (remembered).
    var threadStyle: ThreadStyle = ThreadStyle(rawValue: UserDefaults.standard.string(forKey: "threadStyle") ?? "") ?? .chat {
        didSet { UserDefaults.standard.set(threadStyle.rawValue, forKey: "threadStyle") }
    }
    var assistantFocusRequest = 0
    let assistant = Assistant()
    let composer = Composer()
    /// A message opened from outside the inbox lists (assistant link): any folder, any year.
    var externalMessage: MailMessage?

    // Panel
    var panelFilter: Filter = .important
    var panelSelection: Int64?

    var palette: Palette { settings.theme.palette }

    // Hooks set by the app delegate.
    var showInWindow: (() -> Void)?
    var closePanel: (() -> Void)?
    var onShortcutsChanged: (() -> Void)?
    var setKeyCapture: (((NSEvent) -> Bool)?) -> Void = { _ in }

    // MARK: Plumbing

    private let mail = MailService()
    private var watcher: MailWatcher?
    private var timer: Timer?
    private var refreshing = false
    private var refreshAgain = false
    private var claudeBackoffUntil: Date?
    private var wroteDiagnostics = false
    private var undoStack: [UndoItem] = []

    private enum UndoItem {
        case archived([MailMessage])
        case decided([(MailMessage, Decision?)])
        case markedRead([MailMessage])
    }

    func start() {
        assistant.onShowResults = { [weak self] r in self?.showAIResults(r) }
        MailApp.launchHidden()
        MailSender.cleanUp()
        Notifier.shared.onOpen = { [weak self] mid in self?.read(messageID: mid) }
        Notifier.shared.requestPermission()
        saveState() // writes the migrated state
        Task { await loadAccounts() }
        Task { await refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await MailActions.checkForNewMail()
                await self?.refresh()
            }
        }
    }

    private var lastCatchUp = Date.distantPast

    /// Fetches and sorts right away: when you come to Sift, and when the Mac wakes.
    /// Also ends the pause after a Claude error (often just Wi-Fi not back yet).
    func catchUp(_ why: String) {
        guard Date().timeIntervalSince(lastCatchUp) > 5 else { return }
        lastCatchUp = Date()
        claudeBackoffUntil = nil
        Log.app.notice("catch up: \(why, privacy: .public)")
        Task {
            async let check: Void = MailActions.checkForNewMail()
            await refresh() // what Mail already has, without waiting for the servers
            await check
            await refresh()
        }
    }

    func loadAccounts() async {
        do {
            let list = try await MailActions.accounts()
            accounts = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            accountsProblem = nil
        } catch {
            accountsProblem = error.localizedDescription
            Log.app.error("accounts: \(error.localizedDescription, privacy: .public)")
        }
    }

    var accountNames: [String] { accounts.values.map(\.name).sorted() }

    func accountName(_ id: String) -> String { accounts[id]?.name ?? String(id.prefix(8)) }

    // MARK: Reading mail

    func refresh() async {
        if refreshing { refreshAgain = true; return }
        refreshing = true
        defer { refreshing = false }
        if phase == .idle { phase = .reading }
        do {
            let list = try await mail.inboxMessages()
            messages = list
            hidden.formIntersection(Set(list.map(\.key)))
            accessProblem = nil
            lastSync = Date()
            startWatching()
            if !wroteDiagnostics {
                wroteDiagnostics = true
                if accounts.isEmpty { await loadAccounts() }
                var report = await mail.diagnostics()
                report += "\n\nMail.app accounts (id · name · emails):\n"
                report += accounts.values.sorted { $0.name < $1.name }
                    .map { "  \($0.id) · \($0.name) · \($0.emails.joined(separator: ", "))" }.joined(separator: "\n")
                if let p = accountsProblem { report += "\n  (AppleScript error: \(p))" }
                try? report.write(to: Store.diagnosticsURL, atomically: true, encoding: .utf8)
            }
        } catch let e as MailAccessError {
            accessProblem = e
        } catch {
            banner = Banner(text: error.localizedDescription, isError: true)
        }
        if phase == .reading { phase = .idle }
        await fastLane()
        updatePanelItems()
        scheduleTriage()
        if refreshAgain { refreshAgain = false; await refresh() }
    }

    private var triaging = false
    private var triageAgain = false

    /// Sorting runs on its own: reading new mail never waits for Claude, and
    /// each Claude batch takes the newest unsorted mail first.
    private func scheduleTriage() {
        if triaging { triageAgain = true; return }
        triaging = true
        Task {
            var more = true
            while more || triageAgain {
                triageAgain = false
                more = await triagePending()
                updatePanelItems()
            }
            triaging = false
        }
    }

    /// Seconds-fast sorting for what can't wait: a fresh email with a
    /// verification code goes straight to Security (no Claude), and its code
    /// shows in the quick panel.
    private func fastLane() async {
        let since = Date().addingTimeInterval(-30 * 60)
        let fresh = messages.filter { $0.date > since && codeCache[$0.rowID] == nil
            && (state.decisions[$0.key] == nil || state.decisions[$0.key]?.category == .security) }
        guard !fresh.isEmpty else { return }
        var changed = false
        for m in fresh {
            var code = VerificationCode.find(subject: m.subject, body: m.summary)
            var text = m.summary
            if code == nil, let full = await loadFullMessage(m) {
                text = ReplyText.extract(html: full.html, text: full.text).full
                code = VerificationCode.find(subject: m.subject, body: text)
            }
            codeCache[m.rowID] = .some(code)
            guard let code, state.decisions[m.key] == nil else { continue }
            let securityWording = Rules.looksLikeSecurity(m.subject) || Rules.looksLikeSecurity(String(text.prefix(600)))
                || (Rules.isAutomatedSender(m.senderAddress) && m.subject.range(of: "code", options: .caseInsensitive) != nil)
            guard securityWording, !Rules.looksPromotional(m.subject) else { continue }
            apply(Decision(category: .security, summary: "Code \(code)", reason: "Verification code", notify: !m.read, source: .heuristic), to: m)
            changed = true
        }
        if changed { saveState() }
    }

    /// Keeps the quick panel's list live while it's open.
    func updatePanelItems() {
        if quickBar.recent != nil, quickBar.query.isEmpty { quickBar.recent = quickPanelItems() }
    }

    private func startWatching() {
        guard watcher == nil else { return }
        let w = MailWatcher { [weak self] in Task { @MainActor in await self?.refresh() } }
        watcher = w
        Task { [mail] in
            guard let index = await mail.indexPath else { return }
            w.start(path: index.deletingLastPathComponent())
        }
    }

    /// The full message for the reader (not cached: bodies can be big).
    func loadFullMessage(_ m: MailMessage) async -> FullMessage? {
        await mail.fullMessage(for: m)
    }

    func trustsRemoteContent(from m: MailMessage) -> Bool { settings.loadRemoteImages }

    /// Loads headers + preview for a message from its file (cached).
    func loadDetails(_ m: MailMessage) async -> MessageDetails? {
        if let d = details[m.key] { return d }
        let d = await mail.details(for: m)
        if let d { details[m.key] = d }
        return d
    }

    // MARK: Triage

    /// Sorts what's new: rules and heuristics for everything, then one Claude
    /// batch (newest first). Returns true if more is waiting for Claude.
    private func triagePending() async -> Bool {
        var pending = messages.filter { state.decisions[$0.key] == nil }
        guard !pending.isEmpty else { return false }
        // Mail that was already in your inboxes before Sift: Info, no Claude call.
        let cutoff = state.backlogBefore ?? state.firstRunAt.addingTimeInterval(-3 * 86400)
        if state.backlogBefore == nil { state.backlogBefore = cutoff }
        for m in pending where m.date < cutoff {
            state.decisions[m.key] = Decision(category: .info, reason: "Already in your inbox before Sift", source: .backlog)
        }
        pending.removeAll { $0.date < cutoff }
        guard !pending.isEmpty else { saveState(); return false }
        pending.sort { $0.date > $1.date }
        for m in pending.prefix(settings.batchSize * 2) where details[m.key] == nil { _ = await loadDetails(m) }

        var forClaude: [MailMessage] = []
        var toArchive: [MailMessage] = []
        for m in pending {
            if let d = Rules.cheapDecision(for: m, details: details[m.key], rules: state.rules,
                                           senderHistory: state.senderHistory[m.senderAddress.lowercased()] ?? [:]) {
                if apply(d, to: m) { toArchive.append(m) }
            } else {
                forClaude.append(m)
            }
        }
        saveState()

        var more = false
        if !forClaude.isEmpty, (claudeBackoffUntil ?? .distantPast) < Date() {
            let classifier = ClaudeClassifier(model: settings.model, instructions: instructions,
                                              corrections: state.corrections, claudePath: settings.claudePath)
            let chunk = Array(forClaude.prefix(settings.batchSize))
            let remaining = messages.filter { state.decisions[$0.key] == nil && $0.date >= cutoff }.count
            phase = .sorting(done: 0, total: remaining)
            let items = chunk.map { m in
                ClaudeClassifier.Item(key: m.key, account: accountName(m.accountID), message: m, details: details[m.key],
                                      addressedToMe: details[m.key].flatMap { Rules.addressedDirectly($0.headers, myEmails: accounts[m.accountID]?.emails ?? []) })
            }
            do {
                let result = try await classifier.classify(items)
                for m in chunk {
                    if let d = result[m.key], state.decisions[m.key] == nil, apply(d, to: m) { toArchive.append(m) }
                }
                claudeProblem = nil
                more = remaining > chunk.count
            } catch {
                claudeProblem = error.localizedDescription
                claudeBackoffUntil = Date().addingTimeInterval(300)
                Log.app.error("claude: \(error.localizedDescription, privacy: .public)")
            }
            saveState()
            phase = .idle
        }
        if !toArchive.isEmpty { await archive(toArchive, quiet: true) }
        return more
    }

    /// Records a decision. Returns true if the message should be auto-archived.
    @discardableResult
    private func apply(_ d: Decision, to m: MailMessage) -> Bool {
        state.decisions[m.key] = d
        if d.source == .claude || d.source == .you {
            state.senderHistory[m.senderAddress.lowercased(), default: [:]][d.category, default: 0] += 1
        }
        if settings.notifications, d.notify, !m.read, m.date > state.firstRunAt, !state.notified.contains(m.key) {
            state.notified.insert(m.key)
            Notifier.shared.post(m, decision: d, account: accountName(m.accountID))
        }
        guard !m.flagged, d.source != .you, !d.important else { return false }
        if let rule = state.rules.first(where: { $0.matches(m) }), rule.archive { return true }
        if settings.autoArchive, let since = state.autoArchiveSince, m.date > since,
           settings.autoArchiveCategories.contains(d.category) { return true }
        return false
    }

    /// Forget Claude's decisions for the mail on screen and sort it again
    /// (after you change your instructions). Your own choices are kept.
    func resort() {
        for m in messages where state.decisions[m.key]?.source != .you && state.decisions[m.key]?.source != .rule {
            state.decisions[m.key] = nil
        }
        claudeBackoffUntil = nil
        saveState()
        Task { await triagePending() }
    }

    func retryClaude() {
        claudeBackoffUntil = nil
        Task { await triagePending() }
    }

    func saveInstructions() { Store.save(instructions: instructions) }

    private func saveState() { Store.save(state) }

    // MARK: Lists

    func decision(_ m: MailMessage) -> Decision? { state.decisions[m.key] }
    func isImportant(_ m: MailMessage) -> Bool { state.decisions[m.key]?.important == true }

    private func matches(_ m: MailMessage, _ filter: Filter) -> Bool {
        guard !hidden.contains(m.key) else { return false }
        let d = state.decisions[m.key]
        switch filter {
        case .home: return d?.important == true && !m.read
        case .important: return d?.important == true
        case .all: return true
        case .category(let c): return d?.category == c
        case .unsorted: return d == nil
        case .results: return false
        }
    }

    /// One entry per conversation: its newest message that matches the filter.
    func messages(in filter: Filter) -> [MailMessage] {
        if filter == .results { return searchResults }
        var seen = Set<Int64>()
        return messages.filter { m in
            guard matches(m, filter) else { return false }
            return m.conversationID == 0 || seen.insert(m.conversationID).inserted
        }
    }

    /// Number of conversations in a list.
    func count(_ filter: Filter) -> Int { countThreads(filter, unreadOnly: false) }

    func unreadCount(_ filter: Filter) -> Int {
        if filter == .results { return searchResults.filter { !$0.read }.count }
        return countThreads(filter, unreadOnly: true)
    }

    private func countThreads(_ filter: Filter, unreadOnly: Bool) -> Int {
        var seen = Set<Int64>()
        var n = 0
        for m in messages where (!unreadOnly || !m.read) && matches(m, filter) {
            if m.conversationID == 0 || seen.insert(m.conversationID).inserted { n += 1 }
        }
        return n
    }

    /// The inbox messages of the same conversation (just `m` if it has none).
    func threadMembers(of m: MailMessage) -> [MailMessage] {
        guard m.conversationID != 0, let list = threads[m.conversationID] else { return [m] }
        let visible = list.filter { !hidden.contains($0.key) }
        return visible.isEmpty ? [m] : visible
    }

    /// How many messages the conversation has in the inbox.
    func threadSize(_ m: MailMessage) -> Int { m.conversationID == 0 ? 1 : threads[m.conversationID]?.count ?? 1 }

    private func expandThreads(_ list: [MailMessage]) -> [MailMessage] {
        var seen = Set<Int64>()
        return list.flatMap(threadMembers).filter { seen.insert($0.rowID).inserted }
    }

    /// The whole conversation for the reader, from every mailbox.
    func loadThread(_ m: MailMessage) async -> [MailMessage] {
        (try? await mail.conversation(m.conversationID, fallback: m)) ?? [m]
    }

    /// Menu bar number: unread important mail (what Home shows).
    var badgeCount: Int { count(.home) }

    var rules: [SenderRule] { state.rules }
    var correctionCount: Int { state.corrections.count }

    func message(_ id: Int64?) -> MailMessage? {
        guard let id else { return nil }
        return messages.first { $0.rowID == id } ?? (filter == .results ? searchResults.first { $0.rowID == id } : nil)
    }

    /// The message the reader shows.
    var openMessage: MailMessage? {
        if readerMaximized, let externalMessage { return externalMessage }
        if filter == .home { return readerMaximized ? message(homeSelection) : nil }
        return selection.count == 1 ? message(selection.first) : nil
    }

    // MARK: Navigation

    /// Opens a message in Sift's reader, full window (from Home, the panel or a notification).
    func read(_ m: MailMessage) {
        if filter == .home || !messages(in: filter).contains(where: { $0.rowID == m.rowID }) {
            if filter != .home {
                filter = isImportant(m) ? .important : decision(m).map { .category($0.category) } ?? .all
            }
        }
        if filter == .home { homeSelection = m.rowID } else { selection = [m.rowID] }
        readerMaximized = true
        showInWindow?()
    }

    /// Opens any message by its Mail row id (links from the assistant).
    func read(rowID: Int64) {
        if let m = messages.first(where: { $0.rowID == rowID }) { read(m); return }
        Task {
            guard let m = try? await mail.message(rowID: rowID) else {
                banner = Banner(text: "That message isn't in Mail anymore", isError: true); return
            }
            externalMessage = m
            readerMaximized = true
            showInWindow?()
        }
    }

    /// `sift://message/<id>` links. Returns false for other URLs.
    func handle(_ url: URL) -> Bool {
        guard url.scheme == "sift" else { return false }
        if url.host == "message", let id = Int64(url.lastPathComponent) {
            read(rowID: id)
            return true
        }
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value
        // sift://ask?q=… opens the assistant and asks (Raycast, Shortcuts).
        if url.host == "ask" {
            if let q { ask(q) } else { isAssistantVisible = true; showInWindow?() }
            return true
        }
        // sift://search?q=… opens ⌘K with that text.
        // (&all=1 skips straight to the full results list.)
        if url.host == "search" {
            showInWindow?()
            let all = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "all" } ?? false
            if all, let q, !q.isEmpty { showAllResults(for: q) } else { openCommandBar(q ?? "") }
            return true
        }
        return false
    }

    /// Opens the assistant and asks it something.
    func ask(_ q: String) {
        isAssistantVisible = true
        showInWindow?()
        assistant.draft = q
        assistant.send(model: settings.model, claudePath: settings.claudePath, accounts: accountNames)
    }

    /// ⌘K "Find with AI": the assistant searches, filters and opens a list.
    func findWithAI(_ q: String) {
        ask("Find all my emails matching this and show them as a list: \(q)")
    }

    // MARK: Search (⌘K)

    func openCommandBar(_ text: String = "") {
        commandBar.reset(text)
        isCommandBarVisible = true
        if !text.isEmpty { commandBar.update(self) }
    }

    func closeCommandBar() { isCommandBarVisible = false }

    func searchMail(_ q: MailService.SearchQuery) async -> [(MailMessage, String)] {
        (try? await mail.search(q)) ?? []
    }

    func people(matching text: String) async -> [MailService.Person] {
        let mine = Set(accounts.values.flatMap(\.emails))
        return (try? await mail.people(matching: text, myEmails: mine)) ?? []
    }

    /// A list the assistant compiled (show_results), newest first.
    func showAIResults(_ r: Assistant.Results) {
        Task {
            let found = (try? await mail.messages(rowIDs: r.ids)) ?? []
            showResults(found, title: r.title, open: nil, ai: true)
        }
    }

    /// Shows a list of results in the main pane (Esc goes back).
    func showResults(_ list: [MailMessage], title: String, open: MailMessage? = nil, ai: Bool = false) {
        searchIsAI = ai
        var seen = Set<Int64>()
        searchResults = list.filter { $0.conversationID == 0 || seen.insert($0.conversationID).inserted }
        searchTitle = title
        filter = .results
        if let open {
            selection = [open.rowID]
            readerMaximized = true
        } else {
            selection = searchResults.first.map { [$0.rowID] } ?? []
        }
        showInWindow?()
    }

    /// Everything matching a ⌘K query, in the main list.
    func showAllResults(for text: String) {
        Task {
            let found = await searchMail(SearchParser.parse(text, limit: 400))
            showResults(found.map(\.0), title: "“\(text)”")
        }
    }

    /// Everything from (or with) someone.
    func showPerson(_ p: MailService.Person) {
        Task {
            var q = MailService.SearchQuery()
            q.addresses = p.addresses
            q.withAddresses = !p.isMe
            q.limit = 400
            let found = await searchMail(q)
            showResults(found.map(\.0), title: p.isMe ? "Sent by you" : "With \(p.name)")
        }
    }



    func read(messageID: String) {
        if let m = messages.first(where: { $0.messageID == messageID }) { read(m) } else { MailLinks.open(messageID: messageID) }
    }

    /// Esc: close ⌘K, then the full-window reader, then leave the list.
    @discardableResult
    func back() -> Bool {
        if isCommandBarVisible { isCommandBarVisible = false; return true }
        if readerMaximized { readerMaximized = false; externalMessage = nil; return true }
        if filter != .home { filter = .home; return true }
        return false
    }

    // MARK: Keyboard

    /// Runs a shortcut. Returns false if it doesn't apply here (the key then
    /// goes on to the focused view).
    func perform(_ action: ShortcutAction, surface: Surface) -> Bool {
        let list = surface == .panel ? messages(in: panelFilter) : currentList
        let selected = surface == .panel ? message(panelSelection).map { [$0] } ?? [] : selectedMessages

        switch action {
        case .quickPanel, .showWindow:
            return false
        case .goHome: go(.home)
        case .goImportant: go(.important)
        case .goAll: go(.all)
        case .goWork: go(.category(.work))
        case .goSecurity: go(.category(.security))
        case .goInfo: go(.category(.info))
        case .goNoise: go(.category(.noise))
        case .goUnsubscribed: go(.category(.unsubscribed))
        case .toggleSidebar:
            guard surface == .window else { return false }
            isSidebarHidden.toggle()
        case .toggleAssistant:
            if surface == .panel { closePanel?() }
            isAssistantVisible.toggle()
            if isAssistantVisible { assistantFocusRequest += 1; showInWindow?() }
        case .search:
            if surface == .panel { closePanel?(); showInWindow?() }
            if isCommandBarVisible { closeCommandBar() } else { openCommandBar() }
        case .refresh:
            Task { await refresh() }
        case .selectNext, .selectPrevious:
            move(action == .selectNext ? 1 : -1, in: list, surface: surface)
        case .openMessage:
            guard let m = selected.first else { return false }
            if surface == .panel { closePanel?() }
            read(m)
        case .back:
            if surface == .panel { closePanel?(); return true }
            return back()
        case .archive:
            guard !selected.isEmpty else { return false }
            act(on: selected, in: list, surface: surface) { archive(expandThreads($0)) }
        case .archiveAll:
            // Never sweep Home or Important in one go.
            let current = surface == .panel ? panelFilter : filter
            guard current != .home, current != .important else { return true }
            archive(expandThreads(list).filter { !$0.flagged })
        case .markAllRead:
            markAllRead(surface == .panel ? panelFilter : filter)
        case .toggleFlag:
            guard !selected.isEmpty else { return false }
            toggleFlag(selected)
        case .toggleRead:
            guard !selected.isEmpty else { return false }
            if filter == .home && surface == .window && !readerMaximized {
                act(on: selected, in: list, surface: surface) { toggleRead(expandThreads($0)) }
            } else {
                toggleRead(expandThreads(selected))
            }
        case .toggleImportant:
            guard !selected.isEmpty else { return false }
            act(on: selected, in: list, surface: surface) { setImportant(expandThreads($0), !$0.allSatisfy(isImportant)) }
        case .moveToWork, .moveToSecurity, .moveToInfo, .moveToNoise:
            guard !selected.isEmpty, let c = action.moveTarget else { return false }
            act(on: selected, in: list, surface: surface) { setCategory(expandThreads($0), c) }
        case .unsubscribe:
            guard let m = selected.first else { return false }
            act(on: [m], in: list, surface: surface) { unsubscribe($0[0]) }
        case .undo:
            undo()
        case .newEmail:
            if surface == .panel { closePanel?() }
            newEmail()
        case .reply, .replyAll, .forward:
            guard surface == .window, let m = readerMaximized ? openMessage : selected.first else { return false }
            compose(action == .reply ? .reply : action == .replyAll ? .replyAll : .forward, m)
        case .openInMail:
            guard let m = selected.first else { return false }
            openInMail(m)
        case .cycleThreadView:
            guard !selected.isEmpty else { return false }
            threadStyle = threadStyle.next
        }
        return true
    }

    private func go(_ f: Filter) {
        filter = f
        readerMaximized = false
        showInWindow?()
    }

    /// The list the window is showing.
    var currentList: [MailMessage] { messages(in: filter) }

    var selectedMessages: [MailMessage] {
        if filter == .home { return message(homeSelection).map { [$0] } ?? [] }
        return currentList.filter { selection.contains($0.rowID) }
    }

    private func move(_ step: Int, in list: [MailMessage], surface: Surface) {
        guard !list.isEmpty else { return }
        let current: Int64? = switch surface {
        case .panel: panelSelection
        case .window: filter == .home ? homeSelection : (selection.count == 1 ? selection.first : nil)
        }
        let i = list.firstIndex { $0.rowID == current } ?? (step > 0 ? -1 : list.count)
        let next = list[min(max(i + step, 0), list.count - 1)].rowID
        switch surface {
        case .panel: panelSelection = next
        case .window: if filter == .home { homeSelection = next } else { selection = [next] }
        }
    }

    /// Runs an action that may remove messages from the list, then selects the next one.
    private func act(on selected: [MailMessage], in list: [MailMessage], surface: Surface, _ body: ([MailMessage]) -> Void) {
        let ids = Set(selected.map(\.rowID))
        let next = KeyActions.nextSelection(after: ids, in: list)
        body(selected)
        let now = surface == .panel ? messages(in: panelFilter) : currentList
        guard now.allSatisfy({ !ids.contains($0.rowID) }) else { return }
        switch surface {
        case .panel: panelSelection = next
        case .window:
            if filter == .home { homeSelection = next; if next == nil { readerMaximized = false } }
            else { selection = next.map { [$0] } ?? [] }
        }
    }

    // MARK: Actions

    /// Opens the message in Mail.app (only for debugging Sift).
    func openInMail(_ m: MailMessage) {
        if Demo.isOn { return }
        if let mid = m.messageID {
            MailLinks.open(messageID: mid)
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mail.app"))
        }
    }

    func archive(_ list: [MailMessage], quiet: Bool = false) async {
        guard !list.isEmpty else { return }
        hidden.formUnion(list.map(\.key))
        do {
            try await MailActions.perform(.archive, on: list)
            undoStack.append(.archived(list))
            if !quiet { banner = Banner(text: list.count == 1 ? "Archived" : "Archived \(list.count) messages", canUndo: true) }
        } catch {
            hidden.subtract(list.map(\.key))
            banner = Banner(text: error.localizedDescription, isError: true)
        }
    }

    func archive(_ list: [MailMessage]) { Task { await archive(list, quiet: false) } }

    func toggleFlag(_ list: [MailMessage]) {
        let on = !list.allSatisfy(\.flagged)
        update(list) { $0.flagged = on }
        Task {
            do { try await MailActions.perform(.setFlagged(on), on: list) }
            catch { banner = Banner(text: error.localizedDescription, isError: true) }
        }
    }

    func setRead(_ list: [MailMessage], _ on: Bool) {
        let changing = list.filter { $0.read != on }
        guard !changing.isEmpty else { return }
        update(changing) { $0.read = on }
        Task {
            do { try await MailActions.perform(.setRead(on), on: changing) }
            catch { banner = Banner(text: error.localizedDescription, isError: true) }
        }
    }

    func toggleRead(_ list: [MailMessage]) { setRead(list, !list.allSatisfy(\.read)) }

    /// Marks every unread message in a list (whole threads) as read, with undo.
    func markAllRead(_ f: Filter) {
        let unread = expandThreads(messages(in: f)).filter { !$0.read }
        guard !unread.isEmpty else { banner = Banner(text: "Nothing unread here"); return }
        setRead(unread, true)
        undoStack.append(.markedRead(unread))
        let n = Set(unread.map { $0.conversationID == 0 ? -$0.rowID : $0.conversationID }).count
        banner = Banner(text: n == 1 ? "Marked 1 conversation as read" : "Marked \(n) conversations as read", canUndo: true)
    }

    private func update(_ list: [MailMessage], _ change: (inout MailMessage) -> Void) {
        let ids = Set(list.map(\.rowID))
        for i in messages.indices where ids.contains(messages[i].rowID) { change(&messages[i]) }
        for i in searchResults.indices where ids.contains(searchResults[i].rowID) { change(&searchResults[i]) }
    }

    /// You moved a message to another category. Sift remembers it as an example for Claude.
    func setCategory(_ list: [MailMessage], _ category: Category) {
        var undo: [(MailMessage, Decision?)] = []
        for m in list {
            let old = state.decisions[m.key]
            guard old?.category != category else { continue }
            undo.append((m, old))
            var d = old ?? Decision(category: category, source: .you)
            d.category = category
            d.source = .you
            d.reason = "You moved it here"
            if category == .noise { d.important = false }
            apply(d, to: m)
            state.corrections.append(Correction(from: m.senderAddress, subject: m.subject, category: category, was: old?.category))
        }
        guard !undo.isEmpty else { return }
        undoStack.append(.decided(undo))
        saveState()
        banner = Banner(text: "Moved to \(category.title)", canUndo: true)
    }

    /// You marked something (not) important. Also remembered for Claude.
    func setImportant(_ list: [MailMessage], _ on: Bool) {
        var undo: [(MailMessage, Decision?)] = []
        for m in list {
            let old = state.decisions[m.key]
            guard old?.important != on else { continue }
            undo.append((m, old))
            var d = old ?? Decision(category: .work, source: .you)
            d.important = on
            d.source = .you
            state.decisions[m.key] = d
            state.corrections.append(Correction(from: m.senderAddress, subject: m.subject, category: d.category, important: on))
        }
        guard !undo.isEmpty else { return }
        undoStack.append(.decided(undo))
        saveState()
        banner = Banner(text: on ? "Marked important" : "Not important", canUndo: true)
    }

    /// "Always put mail from this sender here" (optionally archiving it).
    func addRule(for m: MailMessage, category: Category, archive: Bool, wholeDomain: Bool = false, quiet: Bool = false) {
        let pattern = wholeDomain ? "@" + m.senderDomain : m.senderAddress.lowercased()
        state.rules.removeAll { $0.pattern == pattern }
        let rule = SenderRule(pattern: pattern, category: category, archive: archive)
        state.rules.append(rule)
        let matching = messages.filter { rule.matches($0) && !hidden.contains($0.key) }
        var undo: [(MailMessage, Decision?)] = []
        for msg in matching {
            undo.append((msg, state.decisions[msg.key]))
            state.decisions[msg.key] = Decision(category: category, summary: state.decisions[msg.key]?.summary ?? "",
                                                reason: "Rule for \(pattern)", source: .rule)
        }
        undoStack.append(.decided(undo))
        saveState()
        if archive { Task { await self.archive(matching.filter { !$0.flagged }, quiet: true) } }
        guard !quiet else { return }
        banner = Banner(text: archive ? "Mail from \(pattern) is now archived automatically" : "Mail from \(pattern) now goes to \(category.title)")
    }

    func removeRule(_ rule: SenderRule) {
        state.rules.removeAll { $0.pattern == rule.pattern }
        for m in messages where rule.matches(m) && state.decisions[m.key]?.source == .rule { state.decisions[m.key] = nil }
        saveState()
        Task { await triagePending() }
    }

    /// Unsubscribe = their mail goes to the Unsubscribed box from now on (and
    /// what's already here moves there). If the sender supports RFC 8058
    /// one-click unsubscribe, Sift also quietly asks them to stop. Nothing
    /// opens in your browser and no email is sent.
    func unsubscribe(_ m: MailMessage) {
        addRule(for: m, category: .unsubscribed, archive: false, quiet: true)
        banner = Banner(text: "Unsubscribed from \(m.displaySender)", canUndo: true)
        guard settings.unsubscribeOneClick else { return }
        Task {
            if let plan = await loadDetails(m)?.unsubscribe, plan.oneClick != nil {
                let ok = await Unsubscribe.oneClick(plan)
                Log.app.info("one-click unsubscribe \(m.senderAddress, privacy: .public): \(ok)")
            }
        }
    }

    // MARK: Writing

    private var myAddresses: Set<String> { Set(accounts.values.flatMap(\.emails)) }

    /// Accounts you can send from.
    var senders: [(accountID: String, name: String, address: String)] {
        accounts.values.sorted { $0.name < $1.name }.flatMap { a in a.emails.map { (a.id, a.name, $0) } }
    }

    func newEmail(to: [Recipient] = []) {
        let last = UserDefaults.standard.string(forKey: "lastSender")
        guard let s = senders.first(where: { $0.address == last }) ?? senders.first else {
            banner = Banner(text: accountsProblem ?? "Mail's accounts aren't loaded yet. Try again in a moment.", isError: true); return
        }
        composer.open(Draft(kind: .new, from: Recipient(address: s.address), accountID: s.accountID, to: to), original: nil)
        showInWindow?()
    }

    /// Reply, reply all or forward, in the conversation's reader.
    func compose(_ kind: Draft.Kind, _ m: MailMessage) {
        Task {
            let thread = await loadThread(m)
            // Answer the newest email that isn't yours, wherever you are in the conversation.
            let target = kind == .forward ? m : thread.last(where: { !$0.fromMe && !myAddresses.contains($0.senderAddress.lowercased()) }) ?? m
            guard let account = accounts[target.accountID], let address = account.emails.first else {
                banner = Banner(text: accountsProblem ?? "Mail's accounts aren't loaded yet. Try again in a moment.", isError: true); return
            }
            let full = await loadFullMessage(target)
            if full == nil { banner = Banner(text: "Mail hasn't downloaded this email yet", isError: true); return }
            let sender = Recipient(name: target.senderName, address: target.senderAddress)
            // Send from the address it was written to, when the account has several.
            let sentTo = Set((Recipient.parse(full?.to ?? "") + Recipient.parse(full?.cc ?? "")).map(\.id))
            var d = Draft(kind: kind, from: Recipient(address: account.emails.first(where: { sentTo.contains($0) }) ?? address), accountID: account.id,
                          subject: Draft.subject(target.subject, kind),
                          source: .init(rowID: target.rowID, mailboxID: target.mailboxID, accountID: target.accountID, messageID: target.messageID,
                                        conversationID: target.conversationID, from: sender, to: full?.to ?? "", subject: target.subject, date: target.date))
            if kind != .forward {
                (d.to, d.cc) = Draft.replyRecipients(from: sender, replyTo: full?.replyTo ?? "", to: full?.to ?? "", cc: full?.cc ?? "",
                                                     fromMe: target.fromMe, all: kind == .replyAll, mine: myAddresses)
            }
            if openMessage.map({ $0.rowID != m.rowID && ($0.conversationID == 0 || $0.conversationID != m.conversationID) }) ?? true { read(m) }
            composer.open(d, original: full)
        }
    }

    func sendDraft() {
        guard let d = composer.draft, !d.to.isEmpty || !d.cc.isEmpty || !d.bcc.isEmpty else {
            banner = Banner(text: "Add someone to send it to", isError: true); return
        }
        if let bad = d.recipients.first(where: { !$0.isValid }) {
            banner = Banner(text: "“\(bad.address)” isn't an email address", isError: true); return
        }
        guard !composer.isBusy else { banner = Banner(text: "Still sending the last one, one moment"); return }
        if d.kind == .new { UserDefaults.standard.set(d.from.address, forKey: "lastSender") }
        composer.send { [weak self] d, original in
            guard let self else { return false }
            do {
                let path = d.source == nil ? [] : await mail.mailboxPath(d.source!.mailboxID)
                try await MailSender.send(d, original: original, mailboxPath: path)
                banner = Banner(text: "Sent")
                Task {
                    for delay in [2.0, 6, 20] { try? await Task.sleep(for: .seconds(delay)); await refresh() }
                    if await MailSender.stuckInOutbox(subject: d.subject) {
                        banner = Banner(text: "“\(d.subject)” is still in Mail's Outbox. It will go out when Mail can reach the server.", isError: true, seconds: 10)
                    }
                }
                return true
            } catch {
                Log.app.error("send: \(error.localizedDescription, privacy: .public)")
                banner = Banner(text: "Not sent: \(error.localizedDescription) Your draft is saved.", isError: true, seconds: 10)
                return false
            }
        }
        banner = Banner(text: "Sending…", canUndo: true, seconds: Composer.undoSeconds)
    }

    func undo() {
        if composer.undoSend() { banner = Banner(text: "Not sent"); showInWindow?(); return }
        guard let item = undoStack.popLast() else { banner = Banner(text: "Nothing to undo"); return }
        switch item {
        case .archived(let list):
            hidden.subtract(list.map(\.key))
            Task {
                do {
                    try await MailActions.perform(.moveToInbox, on: list)
                    banner = Banner(text: "Moved back to the inbox")
                    await refresh()
                } catch {
                    banner = Banner(text: error.localizedDescription, isError: true)
                }
            }
        case .markedRead(let list):
            update(list) { $0.read = false }
            Task {
                do { try await MailActions.perform(.setRead(false), on: list) }
                catch { banner = Banner(text: error.localizedDescription, isError: true) }
            }
            banner = Banner(text: "Marked unread again")
        case .decided(let list):
            for (m, old) in list {
                state.decisions[m.key] = old
                if state.corrections.last?.subject == m.subject { state.corrections.removeLast() }
            }
            // Undoing an unsubscribe / rule also removes the rule.
            if let m = list.first?.0, let d = state.decisions[m.key], d.source != .rule {
                state.rules.removeAll { $0.matches(m) }
            }
            saveState()
            banner = Banner(text: "Undone")
        }
    }

    // MARK: Permissions

    func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }

    func openAutomationSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
    }
}
