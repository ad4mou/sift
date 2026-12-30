import Foundation

/// Someone you're writing to.
struct Recipient: Codable, Hashable, Sendable, Identifiable {
    var name = ""
    var address: String
    var id: String { address.lowercased() }
    var label: String { name.isEmpty ? address : name }
    var isValid: Bool { Self.isAddress(address) }

    static func isAddress(_ s: String) -> Bool {
        s.range(of: #"^[^\s@<>,;"]+@[^\s@<>,;"]+\.[^\s@<>,;".]{2,}$"#, options: .regularExpression) != nil
    }

    /// Splits a To/Cc header: `"Lee, Ann" <ann@x.com>, bob@y.com`.
    static func parse(_ header: String) -> [Recipient] {
        var parts: [String] = [], current = "", quoted = false, angle = false
        for c in header {
            switch c {
            case "\"": quoted.toggle(); current.append(c)
            case "<" where !quoted: angle = true; current.append(c)
            case ">" where !quoted: angle = false; current.append(c)
            case ",", ";": if quoted || angle { current.append(c) } else { parts.append(current); current = "" }
            default: current.append(c)
            }
        }
        parts.append(current)
        return parts.compactMap { part in
            let p = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let open = p.lastIndex(of: "<"), let close = p.lastIndex(of: ">"), open < close else {
                return isAddress(p) ? Recipient(address: p) : nil
            }
            let address = p[p.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            let name = p[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " \"'\t"))
            return isAddress(address) ? Recipient(name: name == address ? "" : name, address: address) : nil
        }
    }
}

/// An email you're writing. Saved as you type, so closing it, or Sift, loses nothing.
struct Draft: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable { case new, reply, replyAll, forward }
    /// The email being answered or forwarded.
    struct Source: Codable, Sendable, Equatable {
        var rowID: Int64
        var mailboxID: Int64
        var accountID: String
        var messageID: String?
        var conversationID: Int64
        var from: Recipient
        var to: String
        var subject: String
        var date: Date
    }

    var kind: Kind
    var from: Recipient
    var accountID: String
    var to: [Recipient] = []
    var cc: [Recipient] = []
    var bcc: [Recipient] = []
    var subject = ""
    var text = ""
    /// Files you attached.
    var files: [URL] = []
    /// Names of the original's attachments to leave out of a forward.
    var skipped: Set<String> = []
    var source: Source?

    /// One draft per conversation, plus one new email.
    var key: String { source.map { "\($0.conversationID == 0 ? $0.rowID : $0.conversationID)" } ?? "new" }
    var hasContent: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty || (kind == .new && !(to.isEmpty && subject.isEmpty)) }
    var recipients: [Recipient] { to + cc + bcc }

    static func subject(_ original: String, _ kind: Kind) -> String {
        switch kind {
        case .new: original
        case .reply, .replyAll: original.range(of: #"^(re|r[eé]p|aw|sv)\s*:"#, options: [.regularExpression, .caseInsensitive]) != nil ? original : "Re: " + original
        case .forward: original.range(of: #"^(fwd?|tr|wg)\s*:"#, options: [.regularExpression, .caseInsensitive]) != nil ? original : "Fwd: " + original
        }
    }

    /// Who a reply goes to. `mine` are your own addresses (lowercased).
    static func replyRecipients(from sender: Recipient, replyTo: String, to: String, cc: String,
                                fromMe: Bool, all: Bool, mine: Set<String>) -> (to: [Recipient], cc: [Recipient]) {
        func unique(_ list: [Recipient], excluding seen: Set<String> = []) -> [Recipient] {
            var seen = seen
            return list.filter { !mine.contains($0.id) && seen.insert($0.id).inserted }
        }
        let originalTo = Recipient.parse(to)
        // Answering your own email writes to the same people again.
        if fromMe {
            let t = unique(originalTo)
            return (t.isEmpty ? originalTo : t, all ? unique(Recipient.parse(cc), excluding: Set(t.map(\.id))) : [])
        }
        let answer = Recipient.parse(replyTo)
        let main = answer.isEmpty ? [sender] : answer
        guard all else { return (main, []) }
        let t = main + unique(originalTo, excluding: Set(main.map(\.id)))
        return (t, unique(Recipient.parse(cc), excluding: Set(t.map(\.id))))
    }

    // MARK: HTML

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func paragraphs(_ s: String) -> String {
        escape(s).replacingOccurrences(of: #"(https?://[^\s<>"]+[^\s<>".,;:!?)])"#, with: "<a href=\"$1\">$1</a>", options: .regularExpression)
            .replacingOccurrences(of: "\n", with: "<br>")
    }

    /// What's inside `<body>`, keeping the email's own styles.
    static func inner(_ html: String) -> String {
        let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
        var styles = "", rest = html[...]
        while let r = rest.range(of: #"<style[^>]*>[\s\S]*?</style>"#, options: options) { styles += rest[r]; rest = rest[r.upperBound...] }
        var body = html.replacingOccurrences(of: #"<style[^>]*>[\s\S]*?</style>|<script[\s\S]*?</script>|<head[\s>][\s\S]*?</head>"#, with: "", options: options)
        if let open = body.range(of: #"<body[^>]*>"#, options: options) { body = String(body[open.upperBound...]) }
        if let close = body.range(of: "</body>", options: [.caseInsensitive, .backwards]) { body = String(body[..<close.lowerBound]) }
        body = body.replacingOccurrences(of: #"<!doctype[^>]*>|</?html[^>]*>"#, with: "", options: options)
        return styles + body
    }

    /// The email as sent: your text, then the original.
    func html(original: FullMessage?) -> String {
        let mine = "<div style=\"font:14px -apple-system,Helvetica,Arial,sans-serif\">\(Self.paragraphs(text.trimmingCharacters(in: .whitespacesAndNewlines)))</div>"
        guard let source else { return mine }
        let body = original.map { o in o.html.map(Self.inner) ?? "<div>\(Self.paragraphs(o.text))</div>" } ?? ""
        let who = source.from.name.isEmpty ? Self.escape(source.from.address) : "\(Self.escape(source.from.name)) &lt;\(Self.escape(source.from.address))&gt;"
        if kind == .forward {
            return mine + """
            <br><div style="font:13px -apple-system,Helvetica,Arial,sans-serif;color:#555">---------- Forwarded message ----------<br>\
            <b>From:</b> \(who)<br><b>Date:</b> \(source.date.formatted(date: .long, time: .shortened))<br>\
            <b>Subject:</b> \(Self.escape(source.subject))<br><b>To:</b> \(Self.escape(source.to))</div><br>
            """ + body
        }
        return mine + """
        <br><div style="font:13px -apple-system,Helvetica,Arial,sans-serif;color:#555">On \(source.date.formatted(date: .long, time: .shortened)), \(who) wrote:</div>\
        <blockquote type="cite" style="margin:8px 0 0;padding-left:12px;border-left:2px solid #ccc">\(body)</blockquote>
        """
    }
}
