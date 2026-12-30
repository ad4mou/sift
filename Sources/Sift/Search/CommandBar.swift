import AppKit
import Foundation
import SwiftUI

/// Turns what you type in ⌘K into a mail query. Plain words match subject,
/// sender, recipients and preview, in every mailbox. Also understands
/// `from:`, `to:`, `is:unread`, `is:flagged`, `in:sent` and "quoted phrases".
enum SearchParser {
    static func parse(_ text: String, limit: Int = 30) -> MailService.SearchQuery {
        var q = MailService.SearchQuery()
        q.limit = limit
        for token in tokens(text) {
            let lower = token.lowercased()
            if let v = value(lower, token, "from:") { q.from = v }
            else if let v = value(lower, token, "to:") { q.to = v }
            else if lower == "is:unread" { q.unread = true }
            else if lower == "is:read" { q.unread = false }
            else if lower == "is:flagged" || lower == "is:starred" { q.flagged = true }
            else if lower == "in:sent" || lower == "is:sent" { q.sentOnly = true }
            else { q.terms.append(token) }
        }
        return q
    }

    private static func value(_ lower: String, _ token: String, _ prefix: String) -> String? {
        guard lower.hasPrefix(prefix), token.count > prefix.count else { return nil }
        return String(token.dropFirst(prefix.count))
    }

    /// Words, keeping "quoted phrases" together.
    static func tokens(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        var quoted = false
        for ch in text {
            if ch == "\"" || ch == "“" || ch == "”" {
                if quoted, !current.isEmpty { out.append(current); current = "" }
                quoted.toggle()
            } else if ch.isWhitespace && !quoted {
                if !current.isEmpty { out.append(current); current = "" }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// "when is my flight?" reads like a question for the assistant.
    static func looksLikeQuestion(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        if t.hasSuffix("?") { return true }
        let starters = ["what ", "when ", "where ", "who ", "why ", "how ", "which ", "did ", "do ", "does ", "is ", "are ", "find ", "show me",
                        "quand ", "quel", "où ", "qui ", "pourquoi ", "comment ", "est-ce"]
        return t.split(separator: " ").count >= 3 && starters.contains { t.hasPrefix($0) }
    }
}

/// A place ⌘K can take you.
struct Place: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let tint: Color
    let keywords: [String]
    let hint: String?
    let run: @MainActor (AppModel) -> Void

    @MainActor
    static func all(_ model: AppModel) -> [Place] {
        func go(_ f: Filter, _ action: ShortcutAction, _ keywords: [String]) -> Place {
            Place(id: f.title, title: f.title, symbol: f.symbol, tint: f.tint.color, keywords: keywords,
                  hint: model.settings.binding(for: action).combo?.displayString) { $0.filter = f; $0.readerMaximized = false }
        }
        return [
            go(.home, .goHome, ["home", "start", "unread"]),
            go(.important, .goImportant, ["important", "starred", "priority"]),
            go(.all, .goAll, ["all", "inbox", "inboxes", "everything", "unfiltered"]),
            go(.category(.work), .goWork, ["work", "people", "humans", "replies", "threads", "family", "jobs"]),
            go(.category(.security), .goSecurity, ["security", "codes", "verification", "2fa", "otp", "sign-in", "login", "password"]),
            go(.category(.info), .goInfo, ["info", "orders", "receipts", "updates", "accounts", "shipping"]),
            go(.category(.noise), .goNoise, ["noise", "newsletters", "promotions", "marketing", "ads"]),
            go(.category(.unsubscribed), .goUnsubscribed, ["unsubscribed", "blocked"]),
            Place(id: "assistant", title: "Assistant", symbol: "sparkles", tint: model.palette.accentColor,
                  keywords: ["assistant", "ask", "ai", "claude", "chat"],
                  hint: model.settings.binding(for: .toggleAssistant).combo?.displayString) {
                $0.isAssistantVisible = true; $0.assistantFocusRequest += 1
            },
            Place(id: "settings", title: "Settings", symbol: "gearshape.fill", tint: .gray,
                  keywords: ["settings", "preferences", "shortcuts", "theme", "rules", "instructions"], hint: "⌘,") { $0.showSettings = true },
            Place(id: "newEmail", title: "New Email", symbol: "square.and.pencil", tint: .blue,
                  keywords: ["write", "compose", "email", "send"],
                  hint: model.settings.binding(for: .newEmail).combo?.displayString) { $0.newEmail() },
            Place(id: "refresh", title: "Check for New Mail", symbol: "arrow.clockwise", tint: .gray,
                  keywords: ["refresh", "check", "sync", "new mail", "fetch"],
                  hint: model.settings.binding(for: .refresh).combo?.displayString) { m in Task { await m.refresh() } },
            Place(id: "markAllRead", title: "Mark All as Read", symbol: "checkmark.circle.fill", tint: .gray,
                  keywords: ["read", "mark", "clear", "seen", "done"],
                  hint: model.settings.binding(for: .markAllRead).combo?.displayString) { $0.markAllRead($0.filter) },
        ]
    }

    /// Matches when every typed word starts a word of the title or a keyword.
    func matches(_ text: String) -> Bool {
        let words = Self.fold(text).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return false }
        let pool = (Self.fold(title).split { !$0.isLetter && !$0.isNumber }.map(String.init)) + keywords.map(Self.fold)
        return words.allSatisfy { w in pool.contains { $0.hasPrefix(w) } }
    }

    static func fold(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
    }
}

/// The ⌘K palette's state: what you typed, the results, the highlighted row.
@MainActor
@Observable
final class CommandBar {
    enum Item: Identifiable {
        case place(Place)
        case person(MailService.Person)
        case message(MailMessage, box: String)
        case showAll(String)
        case findAI(String)
        case ask(String)
        /// Quick panel, before you type: a recent important email.
        case recent(MailMessage)
        /// Quick panel: just arrived, Claude hasn't sorted it yet.
        case fresh(MailMessage)
        /// Quick panel: a fresh verification code (↩ copies it).
        case code(MailMessage, String)

        var id: String {
            switch self {
            case .place(let p): "place:\(p.id)"
            case .person(let p): "person:\(p.id)"
            case .message(let m, _): "msg:\(m.rowID)"
            case .showAll: "all"
            case .findAI: "findAI"
            case .ask: "ask"
            case .recent(let m): "recent:\(m.rowID)"
            case .fresh(let m): "fresh:\(m.rowID)"
            case .code(let m, _): "code:\(m.rowID)"
            }
        }
    }

    var query = ""
    private(set) var places: [Place] = []
    private(set) var people: [MailService.Person] = []
    private(set) var emails: [(MailMessage, String)] = []
    private(set) var searching = false
    var selected = 0
    private var task: Task<Void, Never>?
    /// What the quick panel shows before you type (nil in ⌘K: shows places).
    var recent: [Item]?

    /// Rows in order (what ↑↓ walks through).
    var items: [Item] {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty, let recent { return recent }
        var out: [Item] = []
        let question = SearchParser.looksLikeQuestion(q)
        if question { out.append(.ask(q)) }
        out += places.map(Item.place)
        out += people.map(Item.person)
        out += emails.map { Item.message($0.0, box: $0.1) }
        if !q.isEmpty {
            if emails.count >= 8 { out.append(.showAll(q)) }
            out.append(.findAI(q))
            if !question { out.append(.ask(q)) }
        }
        return out
    }

    func reset(_ text: String) {
        task?.cancel()
        query = text
        selected = 0
        people = []
        emails = []
        places = []
        searching = false
    }

    /// Re-runs the search (debounced) after the text changes.
    func update(_ model: AppModel) {
        task?.cancel()
        selected = 0
        let text = query.trimmingCharacters(in: .whitespaces)
        places = text.isEmpty && recent != nil ? [] : text.isEmpty ? Place.all(model).prefix(8).map { $0 } : Place.all(model).filter { $0.matches(text) }.prefix(3).map { $0 }
        guard !text.isEmpty else { people = []; emails = []; searching = false; return }
        searching = true
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(110))
            guard !Task.isCancelled else { return }
            let parsed = SearchParser.parse(text, limit: 40)
            // Names only make sense for plain words.
            let plain = parsed.terms.joined(separator: " ")
            async let found = model.searchMail(parsed)
            async let who = plain.isEmpty || parsed.from != nil ? [] : model.people(matching: plain)
            let (emails, people) = await (found, who)
            guard !Task.isCancelled, let self else { return }
            var seen = Set<Int64>()
            self.emails = emails.filter { $0.0.conversationID == 0 || seen.insert($0.0.conversationID).inserted }
            self.people = Array(people.prefix(4))
            self.searching = false
            self.selected = min(self.selected, max(0, self.items.count - 1))
        }
    }

    func move(_ step: Int) {
        let n = items.count
        guard n > 0 else { return }
        selected = (selected + step + n) % n
    }

    func run(_ item: Item, model: AppModel, fullWindow: Bool = true, inPanel: Bool = false) {
        model.closeCommandBar()
        if inPanel {
            // Everything else opens Sift's window (which closes the panel).
            if case .code(_, let code) = item {
                model.closePanel?()
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
                return
            }
            model.showInWindow?()
        }
        switch item {
        case .recent(let m), .fresh(let m), .code(let m, _):
            model.read(m)
        case .place(let p):
            p.run(model)
        case .person(let p):
            model.showPerson(p)
        case .message(let m, _):
            // Opens in the reader, with the results behind it (Esc).
            model.showResults(emails.map(\.0), title: "“\(query.trimmingCharacters(in: .whitespaces))”", open: fullWindow ? m : nil)
            if !fullWindow { model.selection = [m.rowID] }
        case .showAll(let q):
            model.showAllResults(for: q)
        case .findAI(let q):
            model.findWithAI(q)
        case .ask(let q):
            model.ask(q)
        }
    }
}
