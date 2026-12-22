import Foundation

/// Pulls out what a message actually *adds* to a conversation: the body without
/// the quoted history below it ("On … wrote:", Outlook's "From: … Sent: …"
/// block, `>` lines, Gmail/Apple/Outlook quote containers) and without
/// "Sent from my iPhone" footers. Pure string work, no AI.
enum ReplyText {
    struct Result: Sendable, Equatable {
        /// The new text of the message.
        var text: String
        /// The whole body as text (shown when you expand the quoted part).
        var full: String
        /// For a forward: who it was from originally, and its own new text.
        var forwardedFrom: String? = nil
        var forwarded: String? = nil
        /// True when something was cut.
        var trimmed: Bool { text.count + (forwarded?.count ?? 0) + 20 < full.count }
    }

    static func extract(html: String?, text: String) -> Result {
        let full: String
        var fresh: String
        let whole = tidy(html.map(htmlToText) ?? text)
        if let fwd = splitForward(whole) {
            return Result(text: fwd.note, full: whole, forwardedFrom: fwd.from, forwarded: fwd.body)
        }
        if let html, !html.isEmpty {
            full = tidy(htmlToText(html))
            fresh = tidy(cutQuotedLines(htmlToText(cutQuotedHTML(html))))
        } else {
            full = tidy(text)
            fresh = tidy(cutQuotedLines(text))
        }
        // A bare forward, or a heuristic gone wrong: show everything.
        if fresh.isEmpty { fresh = full }
        return Result(text: fresh, full: full)
    }

    // MARK: HTML

    /// Markers where the quoted history starts in common clients' HTML.
    private static let htmlMarkers = [
        #"<div[^>]*class="?[^">]*gmail_quote"#,                 // Gmail
        #"<blockquote[^>]*type="?cite"#,                         // Apple Mail
        #"<div[^>]*id="?(x_)?divRplyFwdMsg"#,                    // Outlook web
        #"<div[^>]*id="?(x_)?appendonsend"#,
        #"<div[^>]*id="?mail-editor-reference-message-container"#, // new Outlook
        #"<hr[^>]*id="?(x_)?stopSpelling"#,
        #"<div[^>]*class="?[^">]*moz-cite-prefix"#,              // Thunderbird
        #"<div[^>]*class="?[^">]*yahoo_quoted"#,                 // Yahoo
        #"<div[^>]*class="?[^">]*protonmail_quote"#,             // Proton
        #"<div[^>]*style="[^"]*border-top:\s*solid\s+#(E1E1E1|B5C4DF)"#, // Outlook desktop
        #"<hr[^>]*display:\s*inline-block;\s*width:\s*98%"#,     // Outlook web separator
    ]

    static func cutQuotedHTML(_ html: String) -> String {
        var cut = html.endIndex
        for pattern in htmlMarkers {
            if let r = html.range(of: pattern, options: [.regularExpression, .caseInsensitive]), r.lowerBound < cut {
                cut = r.lowerBound
            }
        }
        return String(html[..<cut])
    }

    static func htmlToText(_ html: String) -> String {
        var s = html
        for tag in ["style", "script", "head", "title"] {
            s = s.replacingOccurrences(of: "<\(tag)[^>]*>[\\s\\S]*?</\(tag)>", with: " ", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: "", options: .regularExpression)
        // Source line breaks mean nothing in HTML; tags make the lines.
        s = s.replacingOccurrences(of: "[\\r\\n]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "</(p|div|tr|li|h[1-6]|table|blockquote)>|<(p|li|tr|h[1-6])[\\s>]", with: "\n$0", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<li[^>]*>", with: "• ", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return decodeEntities(s)
    }

    private static let named: [String: String] = [
        "nbsp": " ", "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "rsquo": "’", "lsquo": "‘",
        "rdquo": "”", "ldquo": "“", "hellip": "…", "ndash": "–", "mdash": "—", "euro": "€", "laquo": "«", "raquo": "»",
        "eacute": "é", "egrave": "è", "ecirc": "ê", "agrave": "à", "acirc": "â", "ccedil": "ç", "ocirc": "ô",
        "ucirc": "û", "ugrave": "ù", "icirc": "î", "iuml": "ï", "euml": "ë", "uuml": "ü", "ouml": "ö", "auml": "ä",
        "Eacute": "É", "Agrave": "À", "szlig": "ß", "copy": "©", "reg": "®", "zwnj": "", "zwj": "", "shy": "",
    ]

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                let name = s[s.index(after: i)..<semi]
                var rep: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    rep = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else if name.hasPrefix("#") {
                    rep = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else {
                    rep = named[String(name)]
                }
                if let rep {
                    out += rep
                    i = s.index(after: semi)
                    continue
                }
            }
            out.append(s[i])
            i = s.index(after: i)
        }
        return out
    }

    // MARK: Forwards

    private static let forwardMarker = #"^(-{2,}\s*)?(begin forwarded message|forwarded message|début du message réexpédié|message transféré|weitergeleitete nachricht|messaggio inoltrato|mensaje reenviado)\s*:?\s*-*$"#
    private static let headerLine = #"^\*?[\p{L}][\p{L} -]{0,20}\s?:\*?\s"#

    /// "Begin forwarded message:" → your note above it, and the forwarded
    /// email's own text below its From/Subject/Date/To block.
    static func splitForward(_ text: String) -> (note: String, from: String?, body: String)? {
        let lines = text.components(separatedBy: "\n")
        guard let i = lines.firstIndex(where: { $0.range(of: forwardMarker, options: [.regularExpression, .caseInsensitive]) != nil }) else { return nil }
        var j = i + 1
        var from: String?
        while j < lines.count {
            let l = lines[j]
            if l.isEmpty { j += 1; continue }
            guard l.range(of: headerLine, options: .regularExpression) != nil else { break }
            if from == nil, l.range(of: #"^\*?(from|de|von|da|van)\s?:"#, options: [.regularExpression, .caseInsensitive]) != nil {
                let value = l.drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces)
                // "Ann Lee <ann@x.com>" → "Ann Lee"
                let name = value.components(separatedBy: "<").first?.trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "\"*"))) ?? value
                from = name.isEmpty ? value : name
            }
            j += 1
        }
        let note = tidy(cutQuotedLines(lines[..<i].joined(separator: "\n")))
        var body = tidy(cutQuotedLines(lines[j...].joined(separator: "\n")))
        if body.isEmpty { body = tidy(lines[j...].joined(separator: "\n")) }
        return (note, from, body)
    }

    // MARK: Plain text

    /// A line that starts the quoted history (everything from it on is cut).
    private static let headerPatterns = [
        #"^on\b.{0,200}\bwrote:?$"#,                       // On Mon, 3 Nov 2025, Ann <a@b> wrote:
        #"^le\b.{0,200}\ba écrit\s?:?$"#,
        #"^am\b.{0,200}\bschrieb.{0,40}:?$"#,
        #"^el\b.{0,200}\bescribió:?$"#,
        #"^il\b.{0,200}\bha scritto:?$"#,
        #"^op\b.{0,200}\bschreef.{0,40}:?$"#,
        #"^-{2,}\s*(original message|message d'origine|ursprüngliche nachricht|forwarded message|message transféré|messaggio originale|mensaje original)"#,
        #"^_{10,}$"#,
        #"^(sent from my|envoyé de mon|envoyé depuis|von meinem|get outlook for|obtenir outlook pour|télécharger outlook)\b"#,
    ]

    /// Outlook's quoted header: "From: …" then "Sent:/Date:/To:" within a few lines.
    private static let fromLine = #"^\*?(from|de|von|da|van)\s?:\*?\s"#
    private static let sentLine = #"^\*?(sent|date|envoyé|gesendet|inviato|enviado|verzonden|to|à|an)\s?:\*?\s"#

    static func cutQuotedLines(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        func matches(_ s: String, _ p: String) -> Bool {
            s.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil
        }
        var end = lines.count
        for (i, line) in trimmed.enumerated() {
            if line.hasPrefix(">") { end = i; break }
            if line == "--" || line == "-- " { end = i; break }  // signature delimiter
            // "On … wrote:" is often wrapped over two lines.
            let joined = i + 1 < trimmed.count ? line + " " + trimmed[i + 1] : line
            if headerPatterns.contains(where: { matches(line, $0) }) { end = i; break }
            if line.count < 120, (matches(line, #"^(on|le|am|el|il|op)\b"#)),
               headerPatterns.prefix(6).contains(where: { matches(joined, $0) }) { end = i; break }
            if matches(line, fromLine), trimmed[(i + 1)..<min(i + 5, trimmed.count)].contains(where: { matches($0, sentLine) }) {
                end = i; break
            }
        }
        return lines[..<end].joined(separator: "\n")
    }

    /// Trims lines, squeezes spaces and blank runs.
    static func tidy(_ s: String) -> String {
        let cleaned = s.replacingOccurrences(of: "[\\u{034F}\\u{200B}-\\u{200D}\\u{FEFF}\\u{00AD}]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        var out: [String] = []
        for raw in cleaned.components(separatedBy: .newlines) {
            let line = raw.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            if line.isEmpty, out.last?.isEmpty ?? true { continue }
            out.append(line)
        }
        while out.last?.isEmpty == true { out.removeLast() }
        return out.joined(separator: "\n")
    }
}
