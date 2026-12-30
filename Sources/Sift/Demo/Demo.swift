import AppKit
import SQLite3

/// Sift Demo: the same app with an invented mailbox, for screen recordings.
///
/// `scripts/build-demo.sh` builds it as a separate app whose Info.plist has
/// `SiftDemo`. It keeps its own data folder and writes a small copy of Mail's
/// database there from `demo/emails.json`, so all of Sift's real code runs on
/// it. It never opens your mail, Mail.app or any server (Claude aside).
/// The mailbox starts fresh every time the app opens.
enum Demo {
    static let isOn = Bundle.main.object(forInfoDictionaryKey: "SiftDemo") as? Bool ?? false

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sift Demo", isDirectory: true)
    }
    /// Stands in for `~/Library/Mail`.
    static var mailFolder: URL { directory.appendingPathComponent("Mail", isDirectory: true) }
    private static var root: URL { mailFolder.appendingPathComponent("V10", isDirectory: true) }
    private static var database: URL { root.appendingPathComponent("MailData/Envelope Index") }

    static func messageFile(_ rowID: Int64) -> URL { root.appendingPathComponent("Messages/\(rowID).emlx") }

    // MARK: demo/emails.json

    struct Script: Decodable, Sendable {
        struct Account: Decodable, Sendable { var id, name, email: String }
        struct Mail: Decodable, Sendable {
            var account: String
            /// "Name <address>"; nil when it's from you.
            var from: String?
            var to: String?
            var subject: String
            /// Minutes before now.
            var ago: Double
            var thread: Int64?
            var box: String?
            var read: Bool?
            var flagged: Bool?
            var category: Category?
            var important: Bool?
            var summary: String?
            var why: String?
            var source: DecisionSource?
            var text: String?
            var design: Design?
            /// File name of a one-page PDF to attach.
            var pdf: String?
        }
        /// A marketing or receipt email, turned into HTML.
        struct Design: Decodable, Sendable {
            struct Block: Decodable, Sendable { var title: String?; var text: String?; var icon: String?; var rows: [[String]]? }
            var brand: String
            var color: String
            var color2: String?
            var emoji: String?
            var headline: String
            var intro: String?
            var blocks: [Block]?
            var button: String?
        }
        var accounts: [Account]
        var mail: [Mail]
        /// Arrive one at a time while recording (⌃⌥N or the menu bar).
        var arriving: [Mail]
    }

    static let script: Script = {
        let url = Bundle.main.url(forResource: "emails", withExtension: "json")!
        return try! JSONDecoder().decode(Script.self, from: Data(contentsOf: url))
    }()

    static var accounts: [AccountInfo] {
        script.accounts.map { AccountInfo(id: $0.id, name: $0.name, emails: [$0.email], mailboxes: ["INBOX", "Sent", "Archive"]) }
    }

    // MARK: Seeding

    /// Writes a fresh mailbox and the matching sorting, and returns the data
    /// folder. The assistant's tool server only reads what's already there.
    static func prepare() -> URL {
        if CommandLine.arguments.contains("--mcp") { return directory }
        let fm = FileManager.default
        try? fm.removeItem(at: mailFolder)
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        // Look like your own Sift (theme, shortcuts), unless the demo was customised.
        let settings = directory.appendingPathComponent("settings.json")
        if !fm.fileExists(atPath: settings.path) {
            try? fm.copyItem(at: directory.deletingLastPathComponent().appendingPathComponent("Sift/settings.json"), to: settings)
        }
        for f in ["Messages", "MailData"] { try? fm.createDirectory(at: root.appendingPathComponent(f), withIntermediateDirectories: true) }
        execute("""
        CREATE TABLE mailboxes(url TEXT);
        CREATE TABLE addresses(address TEXT, comment TEXT);
        CREATE TABLE subjects(subject TEXT);
        CREATE TABLE summaries(summary TEXT);
        CREATE TABLE message_global_data(message_id_header TEXT);
        CREATE TABLE recipients(message INTEGER, address INTEGER);
        CREATE TABLE messages(mailbox INTEGER, sender INTEGER, subject INTEGER, summary INTEGER, global_message_id INTEGER,
            conversation_id INTEGER, date_received INTEGER, read INTEGER, flagged INTEGER, deleted INTEGER DEFAULT 0);
        """)
        for a in script.accounts {
            for box in ["INBOX", "Sent", "Archive"] { execute("INSERT INTO mailboxes(url) VALUES(\(quote("imap://\(a.id)/\(box)")))") }
        }
        var state = SiftState()
        state.version = SiftState.currentVersion
        state.firstRunAt = Date().addingTimeInterval(-3600)
        state.backlogBefore = Date().addingTimeInterval(-400 * 86400)
        var sql = "BEGIN;"
        for (i, m) in script.mail.enumerated() {
            let id = Int64(1001 + i)
            sql += insert(m, id: id, date: Date().addingTimeInterval(-m.ago * 60))
            guard let c = m.category else { continue }
            state.decisions["mid:" + messageID(id)] = Decision(category: c, important: m.important ?? false, summary: m.summary ?? "",
                                                               reason: m.why ?? "", source: m.source ?? .claude)
            if c == .unsubscribed, let from = m.from {
                state.rules.append(SenderRule(pattern: split(from).address.lowercased(), category: .unsubscribed))
            }
        }
        execute(sql + "COMMIT;")
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        try? e.encode(state).write(to: directory.appendingPathComponent("state.json"), options: .atomic)
        return directory
    }

    private static func messageID(_ id: Int64) -> String { "\(id)@demo.sift" }

    private static func split(_ s: String) -> (name: String, address: String) {
        let p = s.split(separator: "<").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " >")) }
        return p.count == 2 ? (p[0], p[1]) : ("", s)
    }

    /// Writes the message file and returns the SQL that adds it to the database.
    private static func insert(_ m: Script.Mail, id: Int64, date: Date) -> String {
        let account = script.accounts.first { $0.id == m.account }!
        let me = "Adam <\(account.email)>"
        let from = split(m.from ?? me), to = split(m.to ?? me)
        let plain = m.text ?? m.design.map { ([$0.headline, $0.intro] + ($0.blocks ?? []).flatMap { [$0.title, $0.text] }).compactMap { $0 }.joined(separator: "\n") } ?? ""
        let html = m.design.map(render)

        let boundary = "sift-demo-\(id)"
        func part(_ type: String, _ data: Data, _ extra: String = "") -> String {
            "--\(boundary)\r\nContent-Type: \(type)\r\nContent-Transfer-Encoding: base64\r\n\(extra)\r\n\(data.base64EncodedString(options: [.lineLength76Characters]))\r\n"
        }
        var raw = "From: \(from.name) <\(from.address)>\r\nTo: \(to.name) <\(to.address)>\r\nMessage-ID: <\(messageID(id))>\r\n"
        if m.category == .noise || m.category == .unsubscribed || (m.category == nil && m.design != nil) { raw += "List-Unsubscribe: <mailto:unsubscribe@example.com>\r\nPrecedence: bulk\r\n" }
        raw += "MIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary=\"\(boundary)\"\r\n\r\n"
        raw += html.map { part("text/html; charset=utf-8", Data($0.utf8)) } ?? part("text/plain; charset=utf-8", Data(plain.utf8))
        if let name = m.pdf {
            raw += part("application/pdf; name=\"\(name)\"", pdf(title: name), "Content-Disposition: attachment; filename=\"\(name)\"\r\n")
        }
        raw += "--\(boundary)--\r\n"
        try? Data("\(raw.utf8.count)\n\(raw)".utf8).write(to: messageFile(id))

        let box = "(SELECT ROWID FROM mailboxes WHERE url = \(quote("imap://\(account.id)/\(m.box ?? (m.from == nil ? "Sent" : "INBOX"))")))"
        let preview = plain.replacingOccurrences(of: "\n", with: " ").prefix(220)
        func address(_ p: (name: String, address: String)) -> String {
            "(SELECT ROWID FROM addresses WHERE address = \(quote(p.address)) LIMIT 1)"
        }
        var sql = ""
        for p in [from, to] {
            sql += "INSERT INTO addresses(address, comment) SELECT \(quote(p.address)), \(quote(p.name)) WHERE NOT EXISTS(SELECT 1 FROM addresses WHERE address = \(quote(p.address)));"
        }
        sql += "INSERT INTO subjects(ROWID, subject) VALUES(\(id), \(quote(m.subject)));"
        sql += "INSERT INTO summaries(ROWID, summary) VALUES(\(id), \(quote(String(preview))));"
        sql += "INSERT INTO message_global_data(ROWID, message_id_header) VALUES(\(id), \(quote("<\(messageID(id))>")));"
        sql += "INSERT INTO messages(ROWID, mailbox, sender, subject, summary, global_message_id, conversation_id, date_received, read, flagged) VALUES(\(id), \(box), \(address(from)), \(id), \(id), \(id), \(m.thread ?? id), \(Int(date.timeIntervalSince1970)), \((m.read ?? (m.from == nil)) ? 1 : 0), \(m.flagged == true ? 1 : 0));"
        sql += "INSERT INTO recipients VALUES(\(id), \(address(to)));"
        return sql
    }

    // MARK: While it runs

    @MainActor private static var arrived = 0

    /// Delivers the next email of `arriving`. Sift notices and sorts it like real mail.
    @MainActor static func receiveNext() {
        guard isOn, arrived < script.arriving.count else { NSSound.beep(); return }
        execute("BEGIN;" + insert(script.arriving[arrived], id: Int64(5001 + arrived), date: Date()) + "COMMIT;")
        arrived += 1
    }

    /// Your email appears in the conversation; nothing leaves the Mac.
    static func send(_ d: Draft) {
        let to = d.to.first.map { "\($0.name) <\($0.address)>" }
        let m = Script.Mail(account: d.accountID, from: nil, to: to, subject: d.subject, ago: 0, thread: d.source?.conversationID,
                            box: "Sent", read: true, text: d.text)
        execute("BEGIN;" + insert(m, id: 9000 + Int64(Date().timeIntervalSince1970) % 1_000_000, date: Date()) + "COMMIT;")
    }

    /// What Mail.app would do, on the demo database.
    static func perform(_ op: MailActions.Operation, on messages: [MailMessage]) -> Int {
        let ids = messages.map { String($0.rowID) }.joined(separator: ",")
        func move(_ box: String) -> String {
            messages.map { "UPDATE messages SET mailbox = (SELECT ROWID FROM mailboxes WHERE url = \(quote("imap://\($0.accountID)/\(box)"))) WHERE ROWID = \($0.rowID);" }.joined()
        }
        switch op {
        case .archive: execute(move("Archive"))
        case .moveToInbox: execute(move("INBOX"))
        case .setFlagged(let on): execute("UPDATE messages SET flagged = \(on ? 1 : 0) WHERE ROWID IN (\(ids))")
        case .setRead(let on): execute("UPDATE messages SET read = \(on ? 1 : 0) WHERE ROWID IN (\(ids))")
        }
        return messages.count
    }

    /// The real Sift uses the same shortcuts: close it while the demo runs, and
    /// bring it back afterwards.
    @MainActor private static var realSift: URL?

    @MainActor static func pauseRealSift() {
        for app in NSWorkspace.shared.runningApplications
        where app.executableURL?.lastPathComponent == "Sift" && app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            realSift = app.bundleURL
            app.terminate()
        }
    }

    @MainActor static func resumeRealSift() {
        guard let realSift else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-g", realSift.path]
        try? p.run()
    }

    // MARK: Helpers

    private static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }

    private static func execute(_ sql: String) {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(database.path, &db) == SQLITE_OK else { return }
        sqlite3_busy_timeout(db, 3000)
        var error: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &error) != SQLITE_OK, let error {
            Log.app.error("demo: \(String(cString: error), privacy: .public)")
            sqlite3_free(error)
        }
    }

    private static func pdf(title: String) -> Data {
        let data = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: &page, nil) else { return Data() }
        ctx.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: (title as NSString).deletingPathExtension, attributes: [.font: NSFont.boldSystemFont(ofSize: 24)]))
        ctx.textPosition = CGPoint(x: 60, y: 740)
        CTLineDraw(line, ctx)
        ctx.setFillColor(gray: 0.85, alpha: 1)
        for i in 0..<18 { ctx.fill(CGRect(x: 60, y: 690 - i * 30, width: i % 5 == 4 ? 260 : 475, height: 9)) }
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    private static func render(_ d: Script.Design) -> String {
        let blocks = (d.blocks ?? []).map { b -> String in
            if let rows = b.rows {
                let trs = rows.map { r in
                    "<tr><td style='padding:10px 0;border-bottom:1px solid #eee;color:#555'>\(r[0])&nbsp;&nbsp;</td><td style='padding:10px 0;border-bottom:1px solid #eee;text-align:right;font-weight:600'>\(r.count > 1 ? r[1] : "")</td></tr>"
                }.joined()
                return "<table width='100%' cellspacing='0' style='margin:8px 0 18px;font-size:14px'>\(trs)</table>"
            }
            let icon = b.icon.map { "<td width='64' valign='top'><div style='width:48px;height:48px;line-height:48px;border-radius:12px;background:\(d.color)1c;text-align:center;font-size:24px'>\($0)</div></td>" } ?? ""
            return "<table width='100%' cellspacing='0' style='margin:0 0 20px'><tr>\(icon)<td valign='top'><div style='font-weight:700;font-size:16px;margin-bottom:4px'>\(b.title ?? "")</div><div style='color:#555;line-height:1.55;font-size:14px'>\(b.text ?? "")</div></td></tr></table>"
        }.joined()
        let button = d.button.map { "<div style='text-align:center;margin:26px 0 8px'><a href='https://example.com' style='background:\(d.color);color:#fff;text-decoration:none;font-weight:600;padding:13px 28px;border-radius:999px;display:inline-block'>\($0)</a></div>" } ?? ""
        return """
        <div style="max-width:600px;margin:0 auto;font-family:-apple-system,Helvetica,Arial,sans-serif;color:#1d1d1f">
        <div style="font-weight:800;font-size:18px;letter-spacing:-.3px;padding:4px 0 16px;text-align:center">\(d.brand)</div>
        <div style="background:linear-gradient(135deg,\(d.color),\(d.color2 ?? d.color));border-radius:18px;padding:44px 32px;text-align:center;color:#fff">
        <div style="font-size:46px;line-height:1.2">\(d.emoji ?? "")</div>
        <div style="font-size:28px;font-weight:800;line-height:1.2;margin-top:8px">\(d.headline)</div></div>
        <div style="padding:26px 8px"><p style="font-size:15px;line-height:1.6;margin:0 0 22px">\(d.intro ?? "")</p>\(blocks)\(button)</div>
        <div style="border-top:1px solid #eee;padding:16px;text-align:center;font-size:11px;color:#999">\(d.brand) · You're receiving this because you signed up.</div>
        </div>
        """
    }
}
