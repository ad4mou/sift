import Foundation

enum MailAccessError: LocalizedError {
    case fullDiskAccess
    case noMailData

    var errorDescription: String? {
        switch self {
        case .fullDiskAccess: "Sift needs Full Disk Access to read Mail's messages."
        case .noMailData: "Couldn't find Mail's data folder. Open Mail once and let it sync."
        }
    }
}

/// A mailbox row from the Envelope Index.
struct MailboxInfo: Sendable, Hashable {
    let rowID: Int64
    let url: String
    let accountID: String
    /// Decoded path components, e.g. ["INBOX"] or ["[Gmail]", "All Mail"].
    let path: [String]

    /// Inboxes across providers and languages (Exchange localizes the name).
    var isInbox: Bool {
        path.count == 1 && ["inbox", "boîte de réception", "posteingang", "posta in arrivo", "bandeja de entrada",
                            "caixa de entrada", "postvak in"].contains(path[0].lowercased())
    }

    /// Sent folders across providers and languages.
    var isSent: Bool {
        let last = (path.last ?? "").lowercased()
        return ["sent", "sent messages", "sent items", "sent mail", "éléments envoyés", "messages envoyés", "envoyés", "gesendet", "gesendete elemente", "inviata", "posta inviata", "enviados"].contains(last)
    }

    init?(rowID: Int64, url: String) {
        guard let u = URL(string: url), let host = u.host, let scheme = u.scheme, scheme != "local" else { return nil }
        self.rowID = rowID
        self.url = url
        self.accountID = host
        self.path = u.path.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
    }
}

/// Reads Mail.app's local store: the `Envelope Index` SQLite database for the
/// message list and `.emlx` files for headers and body text.
///
/// Everything is read-only. Mail keeps writing to the database while we read,
/// so each refresh opens a fresh connection.
actor MailService {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    private(set) var root: URL?
    private var mailboxes: [Int64: MailboxInfo] = [:]
    private var emlxScan: [Int64: (at: Date, files: [Int64: URL])] = [:]

    /// `~/Library/Mail/V<n>` with the highest n that has an Envelope Index.
    func locateRoot() throws -> URL {
        let mail = Demo.isOn ? Demo.mailFolder : Self.home.appendingPathComponent("Library/Mail")
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: mail.path)
        } catch {
            throw MailAccessError.fullDiskAccess
        }
        let versions = names.filter { $0.hasPrefix("V") }.compactMap { name -> (Int, URL)? in
            guard let n = Int(name.dropFirst()) else { return nil }
            let dir = mail.appendingPathComponent(name)
            let index = dir.appendingPathComponent("MailData/Envelope Index")
            return FileManager.default.fileExists(atPath: index.path) ? (n, dir) : nil
        }
        guard let best = versions.max(by: { $0.0 < $1.0 })?.1 else { throw MailAccessError.noMailData }
        root = best
        return best
    }

    var indexPath: URL? { root?.appendingPathComponent("MailData/Envelope Index") }

    private func open() throws -> SQLiteDB {
        let root = try self.root ?? locateRoot()
        do {
            return try SQLiteDB(readOnly: root.appendingPathComponent("MailData/Envelope Index").path)
        } catch {
            throw MailAccessError.fullDiskAccess
        }
    }

    /// What this Mail version's database has (columns vary between macOS versions).
    private struct Schema {
        var hasSummary = false
        var hasMessageID = false
        var hasConversation = false
        var hasLabels = false
        var hasRead = false
        var hasFlagged = false
        var hasRecipients = false
        var prefix = "''"
        var deleted = ""
    }

    private func schema(_ db: SQLiteDB) throws -> Schema {
        let tables = try db.tables()
        let cols = try db.columns(of: "messages")
        var s = Schema()
        s.hasSummary = cols.contains("summary") && tables.contains("summaries")
        if cols.contains("global_message_id"), tables.contains("message_global_data") {
            s.hasMessageID = try db.columns(of: "message_global_data").contains("message_id_header")
        }
        s.hasConversation = cols.contains("conversation_id")
        s.hasLabels = try tables.contains("labels") && db.columns(of: "labels").isSuperset(of: ["message_id", "mailbox_id"])
        s.hasRead = cols.contains("read")
        s.hasFlagged = cols.contains("flagged")
        s.hasRecipients = try tables.contains("recipients") && db.columns(of: "recipients").isSuperset(of: ["message", "address"])
        s.prefix = cols.contains("subject_prefix") ? "COALESCE(m.subject_prefix, '')" : "''"
        s.deleted = cols.contains("deleted") ? "AND m.deleted = 0" : ""
        return s
    }

    private func loadMailboxes(_ db: SQLiteDB) throws -> [Int64: MailboxInfo] {
        var boxes: [Int64: MailboxInfo] = [:]
        try db.query("SELECT ROWID, url FROM mailboxes") { row in
            if let mb = MailboxInfo(rowID: row.int(0), url: row.string(1)) { boxes[mb.rowID] = mb }
        }
        mailboxes = boxes
        return boxes
    }

    /// SQL that matches messages in any of `ids`, either stored there or, for
    /// Gmail, carrying it as a label (Gmail keeps everything in All Mail).
    private func inMailboxes(_ ids: [Int64], _ s: Schema) -> String {
        let list = ids.isEmpty ? "-1" : ids.map(String.init).joined(separator: ",")
        if s.hasLabels { return "(m.mailbox IN (\(list)) OR m.ROWID IN (SELECT message_id FROM labels WHERE mailbox_id IN (\(list))))" }
        return "m.mailbox IN (\(list))"
    }

    private func select(_ db: SQLiteDB, _ s: Schema, _ boxes: [Int64: MailboxInfo], where clause: String,
                        params: [Int64] = [], order: String = "m.date_received DESC", limit: Int = 1_000_000,
                        replied: Set<Int64> = [], sentIDs: Set<Int64> = []) throws -> [MailMessage] {
        let sql = """
        SELECT m.ROWID, m.mailbox, COALESCE(a.address, ''), COALESCE(a.comment, ''),
               \(s.prefix) || COALESCE(su2.subject, ''), m.date_received,
               \(s.hasRead ? "m.read" : "0"), \(s.hasFlagged ? "m.flagged" : "0"),
               \(s.hasSummary ? "COALESCE(su.summary, '')" : "''"),
               \(s.hasMessageID ? "COALESCE(g.message_id_header, '')" : "''"),
               \(s.hasConversation ? "COALESCE(m.conversation_id, 0)" : "0")
        FROM messages m
        LEFT JOIN addresses a ON a.ROWID = m.sender
        LEFT JOIN subjects su2 ON su2.ROWID = m.subject
        \(s.hasSummary ? "LEFT JOIN summaries su ON su.ROWID = m.summary" : "")
        \(s.hasMessageID ? "LEFT JOIN message_global_data g ON g.ROWID = m.global_message_id" : "")
        WHERE \(clause) \(s.deleted)
        ORDER BY \(order)
        LIMIT \(limit)
        """
        var out: [MailMessage] = []
        try db.query(sql, params) { row in
            guard let mb = boxes[row.int(1)] else { return }
            let mid = row.string(9).trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
            let conversation = row.int(10)
            var m = MailMessage(
                rowID: row.int(0), accountID: mb.accountID, mailboxID: mb.rowID,
                senderAddress: row.string(2), senderName: row.string(3),
                subject: row.string(4), date: Self.date(fromStored: row.double(5)),
                read: row.int(6) != 0, flagged: row.int(7) != 0,
                summary: row.string(8), messageID: mid.isEmpty ? nil : mid,
                conversationID: conversation,
                youReplied: conversation != 0 && replied.contains(conversation))
            m.fromMe = sentIDs.contains(mb.rowID)
            out.append(m)
        }
        return out
    }

    private func sentMailboxIDs(_ boxes: [Int64: MailboxInfo]) -> [Int64] { boxes.values.filter(\.isSent).map(\.rowID) }

    /// Every message in every account's inbox (all time), newest first.
    func inboxMessages() throws -> [MailMessage] {
        let db = try open()
        let s = try schema(db)
        let boxes = try loadMailboxes(db)
        let inboxIDs = boxes.values.filter(\.isInbox).map(\.rowID)
        guard !inboxIDs.isEmpty else { return [] }

        // Conversations you've written in (any message of yours in a Sent folder).
        var replied = Set<Int64>()
        let sentIDs = sentMailboxIDs(boxes)
        if s.hasConversation, !sentIDs.isEmpty {
            try db.query("SELECT DISTINCT m.conversation_id FROM messages m WHERE \(inMailboxes(sentIDs, s)) AND m.conversation_id != 0") {
                replied.insert($0.int(0))
            }
        }
        // Gmail: the message lives in All Mail but belongs to the inbox through a
        // label, so report the inbox as its mailbox... except for finding its file.
        return try select(db, s, boxes, where: inMailboxes(inboxIDs, s), replied: replied)
    }

    /// Every message of a conversation, in any mailbox (yours from Sent included), oldest first.
    func conversation(_ id: Int64, fallback: MailMessage) throws -> [MailMessage] {
        guard id != 0 else { return [fallback] }
        let db = try open()
        let s = try schema(db)
        guard s.hasConversation else { return [fallback] }
        let boxes = try mailboxes.isEmpty ? loadMailboxes(db) : mailboxes
        let sent = Set(sentMailboxIDs(boxes))
        var list = try select(db, s, boxes, where: "m.conversation_id = ?", params: [id], order: "m.date_received ASC", limit: 200, sentIDs: sent)
        // The same message can exist in several mailboxes (Gmail labels, copies): keep one.
        var seen = Set<String>()
        list = list.filter { seen.insert($0.messageID ?? "row\($0.rowID)").inserted }
        return list.isEmpty ? [fallback] : list
    }

    func mailboxPath(_ id: Int64) -> [String] { mailboxes[id]?.path ?? [] }

    /// One message by its row id (for links from the assistant).
    func message(rowID: Int64) throws -> MailMessage? {
        let db = try open()
        let s = try schema(db)
        let boxes = try mailboxes.isEmpty ? loadMailboxes(db) : mailboxes
        return try select(db, s, boxes, where: "m.ROWID = ?", params: [rowID], limit: 1, sentIDs: Set(sentMailboxIDs(boxes))).first
    }

    /// Several messages by id (any folder), newest first.
    func messages(rowIDs: [Int64]) throws -> [MailMessage] {
        guard !rowIDs.isEmpty else { return [] }
        let db = try open()
        let s = try schema(db)
        let boxes = try mailboxes.isEmpty ? loadMailboxes(db) : mailboxes
        let list = rowIDs.prefix(2000).map(String.init).joined(separator: ",")
        return try select(db, s, boxes, where: "m.ROWID IN (\(list))", sentIDs: Set(sentMailboxIDs(boxes)))
    }

    /// Metadata search over all mail, all time (for the assistant).
    struct SearchQuery: Sendable {
        var terms: [String] = []
        var from: String?
        /// Recipient name or address.
        var to: String?
        /// Exact addresses: mail from any of them (or, with `withAddresses`, to them too).
        var addresses: [String] = []
        var withAddresses = false
        var after: Date?
        var before: Date?
        var flagged: Bool?
        var unread: Bool?
        var sentOnly = false
        var bodyContains: String?
        var limit = 25
    }

    private static func lit(_ t: String) -> String {
        "'%" + t.lowercased().replacingOccurrences(of: "'", with: "''").replacingOccurrences(of: "%", with: "") + "%'"
    }

    private static func quoted(_ t: String) -> String { "'" + t.lowercased().replacingOccurrences(of: "'", with: "''") + "'" }

    /// Messages with a recipient whose name or address matches.
    /// (Your own addresses are left out: every email is "to you".)
    private func recipientMatch(_ pattern: String, _ s: Schema, excluding mine: Set<String> = []) -> String? {
        guard s.hasRecipients else { return nil }
        let skip = mine.isEmpty ? "" : " AND LOWER(address) NOT IN (\(mine.map(Self.quoted).joined(separator: ",")))"
        return "m.ROWID IN (SELECT r.message FROM recipients r WHERE r.address IN (SELECT ROWID FROM addresses WHERE (LOWER(address) LIKE \(pattern) OR LOWER(COALESCE(comment, '')) LIKE \(pattern))\(skip)))"
    }

    /// Every mailbox of every account (Inbox, Sent, Archive, folders), any year.
    func search(_ q: SearchQuery) throws -> [(MailMessage, String)] {
        let db = try open()
        let s = try schema(db)
        let boxes = try mailboxes.isEmpty ? loadMailboxes(db) : mailboxes
        var clauses: [String] = ["1 = 1"]
        let mine = (try? myIdentity(db, s, boxes).addresses) ?? []
        for t in q.terms where !t.isEmpty {
            let l = Self.lit(t)
            var parts = ["LOWER(COALESCE(su2.subject, '')) LIKE \(l)", "LOWER(COALESCE(a.address, '')) LIKE \(l)",
                         "LOWER(COALESCE(a.comment, '')) LIKE \(l)"]
            if s.hasSummary { parts.append("LOWER(COALESCE(su.summary, '')) LIKE \(l)") }
            if let r = recipientMatch(l, s, excluding: mine) { parts.append(r) }
            clauses.append("(" + parts.joined(separator: " OR ") + ")")
        }
        if let f = q.from, !f.isEmpty { clauses.append("(LOWER(a.address) LIKE \(Self.lit(f)) OR LOWER(a.comment) LIKE \(Self.lit(f)))") }
        if let t = q.to, !t.isEmpty, let r = recipientMatch(Self.lit(t), s) { clauses.append(r) }
        if !q.addresses.isEmpty {
            let list = q.addresses.map(Self.quoted).joined(separator: ",")
            var parts = ["LOWER(a.address) IN (\(list))"]
            if q.withAddresses, s.hasRecipients {
                parts.append("m.ROWID IN (SELECT r.message FROM recipients r WHERE r.address IN (SELECT ROWID FROM addresses WHERE LOWER(address) IN (\(list))))")
            }
            clauses.append("(" + parts.joined(separator: " OR ") + ")")
        }
        if let d = q.after { clauses.append("m.date_received >= \(Int64(d.timeIntervalSince1970))") }
        if let d = q.before { clauses.append("m.date_received < \(Int64(d.timeIntervalSince1970))") }
        if let f = q.flagged, s.hasFlagged { clauses.append("m.flagged = \(f ? 1 : 0)") }
        if let u = q.unread, s.hasRead { clauses.append("m.read = \(u ? 0 : 1)") }
        let sent = Set(sentMailboxIDs(boxes))
        if q.sentOnly { clauses.append(inMailboxes(Array(sent), s)) }
        // Body search reads message files, so look at more candidates and filter.
        let wantBody = (q.bodyContains ?? "").trimmingCharacters(in: .whitespaces)
        let candidates = try select(db, s, boxes, where: clauses.joined(separator: " AND "),
                                    limit: wantBody.isEmpty ? q.limit * 3 : 3000, sentIDs: sent)
        var seen = Set<String>()
        var out: [(MailMessage, String)] = []
        for m in candidates where seen.insert(m.messageID ?? "row\(m.rowID)").inserted {
            let box = boxes[m.mailboxID].map { $0.path.joined(separator: "/") } ?? ""
            if !wantBody.isEmpty {
                guard let d = details(for: m, bodyLimit: 20_000), d.body.range(of: wantBody, options: [.caseInsensitive, .diacriticInsensitive]) != nil else { continue }
            }
            out.append((m, box))
            if out.count >= q.limit { break }
        }
        return out
    }

    struct Person: Sendable, Hashable, Identifiable {
        var name: String
        var addresses: [String]
        var count: Int
        var isMe: Bool
        var id: String { addresses.joined(separator: ",") }
    }

    /// People whose name or address matches, as senders or recipients, most
    /// mail first. One entry per name (your iCloud, Gmail and school addresses
    /// are one "you").
    func people(matching text: String, myEmails: Set<String> = [], limit: Int = 5) throws -> [Person] {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard t.count >= 2 else { return [] }
        let db = try open()
        let s = try schema(db)
        let boxes = try mailboxes.isEmpty ? loadMailboxes(db) : mailboxes
        let l = Self.lit(t)
        let match = "(LOWER(a.address) LIKE \(l) OR LOWER(COALESCE(a.comment, '')) LIKE \(l))"
        var parts = ["SELECT a.address AS addr, COALESCE(a.comment, '') AS name, COUNT(*) AS n FROM messages m JOIN addresses a ON a.ROWID = m.sender WHERE \(match) GROUP BY a.ROWID"]
        if s.hasRecipients {
            parts.append("SELECT a.address, COALESCE(a.comment, ''), COUNT(*) FROM recipients r JOIN addresses a ON a.ROWID = r.address WHERE \(match) GROUP BY a.ROWID")
        }
        let sql = "SELECT LOWER(addr), MAX(name), SUM(n) FROM (\(parts.joined(separator: " UNION ALL "))) GROUP BY LOWER(addr) ORDER BY SUM(n) DESC LIMIT 60"
        var rows: [(addr: String, name: String, n: Int)] = []
        try db.query(sql) { row in rows.append((row.string(0), row.string(1), Int(row.int(2)))) }

        let me = try myIdentity(db, s, boxes)
        let mine = me.addresses.union(myEmails.map { $0.lowercased() })
        // Merge addresses that share a display name.
        var byKey: [String: Person] = [:]
        var order: [String] = []
        for r in rows where !r.addr.isEmpty {
            let name = r.name.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            let isMe = mine.contains(r.addr) || (!name.isEmpty && me.names.contains(Self.normalizedName(name)))
            let key = isMe ? "\u{1}me" : (name.isEmpty ? r.addr : Self.normalizedName(name))
            if var p = byKey[key] {
                p.addresses.append(r.addr)
                p.count += r.n
                if !isMe, p.name.isEmpty || p.name.contains("@") { p.name = name }
                byKey[key] = p
            } else {
                byKey[key] = Person(name: isMe ? "You" : (name.isEmpty ? r.addr : name), addresses: [r.addr], count: r.n, isMe: isMe)
                order.append(key)
            }
        }
        if let me = byKey["\u{1}me"] {
            // Also every other address you send from, so "you" is complete.
            var all = Set(me.addresses)
            all.formUnion(mine)
            byKey["\u{1}me"]?.addresses = all.sorted()
        }
        // Better matches first: you, then names or addresses that *start* with
        // what you typed ("ann" → Ann Lee before Mary Ann Smith).
        let typed = Self.normalizedName(t)
        let myNames = me.names
        func rank(_ p: Person) -> Int {
            let first = p.name.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            let starts = first.hasPrefix(typed) || p.addresses.contains(where: { $0.hasPrefix(typed) })
                || (p.isMe && myNames.contains { $0.split(separator: " ").contains { $0.hasPrefix(typed) } })
            if p.isMe { return starts ? 0 : 3 }
            return starts ? 1 : 2
        }
        return order.compactMap { byKey[$0] }
            .sorted { (rank($0), -$0.count) < (rank($1), -$1.count) }
            .prefix(limit).map { $0 }
    }

    static func normalizedName(_ name: String) -> String {
        name.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .split { !$0.isLetter }.sorted().joined(separator: " ")
    }

    private var cachedMe: (addresses: Set<String>, names: Set<String>)?

    /// The addresses you send from (senders of mail in Sent folders) and the
    /// names you send as ("Alex Kim"), so the same name on another address is you too.
    private func myIdentity(_ db: SQLiteDB, _ s: Schema, _ boxes: [Int64: MailboxInfo]) throws -> (addresses: Set<String>, names: Set<String>) {
        if let cachedMe { return cachedMe }
        let sent = sentMailboxIDs(boxes)
        var addresses = Set<String>()
        var counts: [String: Int] = [:]
        try db.query("SELECT LOWER(a.address), COALESCE(a.comment, ''), COUNT(*) FROM messages m JOIN addresses a ON a.ROWID = m.sender WHERE \(inMailboxes(sent, s)) GROUP BY a.ROWID") { row in
            addresses.insert(row.string(0))
            let name = row.string(1).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if name.count > 3, !name.contains("@"), !name.lowercased().contains("displayname") {
                counts[Self.normalizedName(name), default: 0] += Int(row.int(2))
            }
        }
        // Names used on at least a few sent emails (one-off oddities aren't "you").
        let names = Set(counts.filter { $0.value >= 3 }.map(\.key))
        cachedMe = (addresses, names)
        return cachedMe!
    }

    /// Mail has stored dates as Unix time in recent versions; older ones used
    /// seconds since 2001. Anything that looks too small is the latter.
    static func date(fromStored v: Double) -> Date {
        v < 1_200_000_000 ? Date(timeIntervalSinceReferenceDate: v) : Date(timeIntervalSince1970: v)
    }

    static func storedTime(_ d: Date) -> Double { d.timeIntervalSince1970 }

    // MARK: Message files

    func details(for m: MailMessage, bodyLimit: Int = 1500) -> MessageDetails? {
        guard let url = emlxURL(rowID: m.rowID, mailboxID: m.mailboxID),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        var d = Emlx.parse(data, bodyLimit: bodyLimit)
        if d.body.isEmpty { d.body = m.summary }
        return d
    }

    /// The whole message for the reader: HTML/text body and attachments.
    func fullMessage(for m: MailMessage) -> FullMessage? {
        guard let url = emlxURL(rowID: m.rowID, mailboxID: m.mailboxID),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        // …/Data/4/3/2/1/Messages/1234567.emlx → …/Data/4/3/2/1/Attachments/1234567
        let attachments = url.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Attachments").appendingPathComponent(String(m.rowID))
        return MIME.fullMessage(from: data, attachmentsDir: attachments)
    }

    private func mboxDirectory(_ mb: MailboxInfo) -> URL? {
        guard let root else { return nil }
        var dir = root.appendingPathComponent(mb.accountID)
        for c in mb.path { dir.appendPathComponent(c + ".mbox") }
        return dir
    }

    /// Mail shards files by the row id: row 1234567 → Data/4/3/2/1/Messages.
    /// If the guess misses, scan the mailbox folder once and remember it.
    private func emlxURL(rowID: Int64, mailboxID: Int64) -> URL? {
        if Demo.isOn { return Demo.messageFile(rowID) }
        guard let mb = mailboxes[mailboxID], let mbox = mboxDirectory(mb) else { return nil }
        let fm = FileManager.default
        var shard = "Data"
        var x = rowID / 1000
        while x > 0 { shard += "/\(x % 10)"; x /= 10 }
        shard += "/Messages"
        let stores = ((try? fm.contentsOfDirectory(atPath: mbox.path)) ?? []).map { mbox.appendingPathComponent($0) } + [mbox]
        for store in stores {
            for name in ["\(rowID).emlx", "\(rowID).partial.emlx"] {
                let url = store.appendingPathComponent(shard).appendingPathComponent(name)
                if fm.fileExists(atPath: url.path) { return url }
            }
        }
        if let cached = emlxScan[mailboxID], let url = cached.files[rowID] { return url }
        if let cached = emlxScan[mailboxID], Date().timeIntervalSince(cached.at) < 60 { return nil }
        var files: [Int64: URL] = [:]
        if let e = fm.enumerator(at: mbox, includingPropertiesForKeys: nil) {
            for case let url as URL in e where url.pathExtension == "emlx" {
                let base = url.lastPathComponent.split(separator: ".").first.flatMap { Int64($0) }
                if let base { files[base] = url }
            }
        }
        emlxScan[mailboxID] = (Date(), files)
        return files[rowID]
    }

    // MARK: Diagnostics

    /// A short report of what Sift sees, written to Application Support.
    func diagnostics() -> String {
        var lines: [String] = ["Sift diagnostics \(Date())"]
        do {
            let root = try self.root ?? locateRoot()
            lines.append("Mail root: \(root.path)")
            let db = try open()
            let tables = try db.tables()
            lines.append("Tables: \(tables.sorted().joined(separator: ", "))")
            for t in ["messages", "mailboxes", "addresses", "summaries", "message_global_data", "labels", "server_labels", "server_messages"] where tables.contains(t) {
                lines.append("\(t): \(try db.columns(of: t).sorted().joined(separator: ", "))")
            }
            if tables.contains("labels") {
                var sample: [String] = []
                try db.query("SELECT * FROM labels LIMIT 3") { row in sample.append("\(row.int(0)),\(row.int(1)),\(row.int(2))") }
                lines.append("labels sample: \(sample.joined(separator: " | "))")
                try db.query("SELECT mailbox_id, COUNT(*) FROM labels GROUP BY mailbox_id ORDER BY 2 DESC LIMIT 12") { row in
                    lines.append("  label mailbox \(row.int(0)): \(row.int(1))")
                }
            }
            lines.append("All mailboxes (rowid · url · messages):")
            try db.query("SELECT mb.ROWID, mb.url, COUNT(m.ROWID) FROM mailboxes mb LEFT JOIN messages m ON m.mailbox = mb.ROWID GROUP BY mb.ROWID ORDER BY mb.url") { row in
                let info = MailboxInfo(rowID: row.int(0), url: row.string(1))
                let tag = info?.isInbox == true ? " [INBOX]" : info?.isSent == true ? " [SENT]" : ""
                lines.append("  \(row.int(0)) · \(row.string(1)) · \(row.int(2))\(tag)")
            }
            try db.query("SELECT MAX(date_received) FROM messages") { lines.append("Newest date_received: \($0.double(0)) → \(Self.date(fromStored: $0.double(0)))") }
        } catch {
            lines.append("Error: \(error.localizedDescription)")
        }
        return lines.joined(separator: "\n")
    }
}
