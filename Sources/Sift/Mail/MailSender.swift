import Foundation

/// Sends through Mail.app, from the right account, without showing Mail.
///
/// Replies start from Mail's own `reply`, which links them to the conversation.
/// Forwards are built as new emails: Mail's scripted `forward` drops the
/// attachments and the original as soon as you add text.
enum MailSender {
    /// One folder per email, cleaned up at the next launch (Mail reads the files after `send` returns).
    static let outbox = FileManager.default.temporaryDirectory.appendingPathComponent("SiftOutgoing", isDirectory: true)

    static func cleanUp() { try? FileManager.default.removeItem(at: outbox) }

    static func send(_ d: Draft, original: FullMessage?, mailboxPath: [String]) async throws {
        let dir = outbox.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let page = dir.appendingPathComponent("body.html")
        try Data(d.html(original: original).utf8).write(to: page)

        var files = try d.files.enumerated().map { i, url in try copy(Data(contentsOf: url), name: url.lastPathComponent, into: dir, i) }
        if d.kind == .forward, let original {
            for (i, a) in original.attachments.enumerated() where !d.skipped.contains(a.name) {
                guard let data = a.loadData() else {
                    throw ScriptRunner.ScriptError(message: "“\(a.name)” isn't downloaded yet. Open the email in Mail once, or remove the file.", number: 1)
                }
                files.append(try copy(data, name: a.name, into: dir, 100 + i))
            }
        }
        if Demo.isOn { Demo.send(d); return }
        let bytes = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let out = try await ScriptRunner.shared.run(script(d, page: page, files: files, bytes: bytes, mailboxPath: mailboxPath))
        guard out == "true" else {
            throw ScriptRunner.ScriptError(message: out == "nomessage" ? "Mail couldn't find the email you're answering." : "Mail refused to send it.", number: 1)
        }
    }

    private static func copy(_ data: Data, name: String, into dir: URL, _ i: Int) throws -> URL {
        // Own folder each: two attachments can share a name.
        let sub = dir.appendingPathComponent("\(i)", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let url = sub.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-"))
        try data.write(to: url)
        return url
    }

    static func script(_ d: Draft, page: URL, files: [URL], bytes: Int, mailboxPath: [String]) -> String {
        func q(_ s: String) -> String {
            s.components(separatedBy: .newlines).joined(separator: " ").appleScriptQuoted
        }
        func add(_ kind: String, _ list: [Recipient]) -> String {
            list.map { r in
                let name = r.name.isEmpty ? "" : "name:\(q(r.name)), "
                return "make new \(kind) recipient at end of \(kind) recipients with properties {\(name)address:\(q(r.address))}"
            }.joined(separator: "\n")
        }
        var create = "set d to make new outgoing message with properties {visible:false}"
        if d.kind == .reply || d.kind == .replyAll, let s = d.source {
            // "a/b" nested mailboxes: mailbox "b" of mailbox "a" of acc.
            let box = mailboxPath.reversed().map { "mailbox \(q($0))" }.joined(separator: " of ")
            create = """
            set src to missing value
            try
                set src to first message of \(box.isEmpty ? "inbox" : box + " of acc") whose id is \(s.rowID)
            end try
            if src is missing value then
                try
                    set src to first message of inbox whose id is \(s.rowID)
                end try
            end if
            if src is missing value and \(q(s.messageID ?? "")) is not "" then
                try
                    set src to first message of inbox whose message id is \(q(s.messageID ?? ""))
                end try
            end if
            if src is missing value then return "nomessage"
            set d to reply src opening window no reply to all no
            delay 0.5
            """
        }
        let attach = files.map { "make new attachment with properties {file name:(POSIX file \($0.path.appleScriptQuoted))} at after last paragraph" }.joined(separator: "\n")
        return """
        set page to read POSIX file \(page.path.appleScriptQuoted) as «class utf8»
        with timeout of 120 seconds
        tell application "Mail"
            set acc to first account whose id is \(q(d.accountID))
            \(create)
            set html content of d to page
            \(attach.isEmpty ? "" : "tell content of d\n\(attach)\nend tell")
            set subject of d to \(q(d.subject))
            set sender of d to (full name of acc) & " <" & \(q(d.from.address)) & ">"
            tell d
                delete every to recipient
                delete every cc recipient
                delete every bcc recipient
                \(add("to", d.to))
                \(add("cc", d.cc))
                \(add("bcc", d.bcc))
            end tell
            delay \(files.isEmpty ? 0.5 : min(8, 1.5 + Double(bytes) / 4_000_000))
            return (send d) as text
        end tell
        end timeout
        """
    }

    /// Emails still waiting in Mail's Outbox (offline, or the server refused).
    static func stuckInOutbox(subject: String) async -> Bool {
        if Demo.isOn { return false }
        let out = try? await ScriptRunner.shared.run("tell application \"Mail\" to return (count of (messages of outbox whose subject is \(subject.appleScriptQuoted))) as text")
        return (Int(out ?? "") ?? 0) > 0
    }
}
