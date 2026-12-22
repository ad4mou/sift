import Foundation

/// One node of a parsed MIME message. Bodies are kept as Latin-1 strings
/// (one character per byte) and only decoded when needed.
struct MIMEPart: Sendable {
    var headers: [String: String]
    var rawBody: String
    var children: [MIMEPart] = []
    /// IMAP-style part number ("1", "2.1"); "" for the root of a single-part message.
    var number: String

    var contentType: String {
        (headers["content-type"] ?? "text/plain").split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? "text/plain"
    }
    var isMultipart: Bool { contentType.hasPrefix("multipart/") }
    var disposition: String { (headers["content-disposition"] ?? "").lowercased() }
    var contentID: String? {
        headers["content-id"].map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")) }
    }

    var filename: String? {
        let cd = headers["content-disposition"] ?? ""
        let ct = headers["content-type"] ?? ""
        let raw = Emlx.parameter("filename*", in: cd).map(MIME.decodeRFC2231)
            ?? Emlx.parameter("filename", in: cd)
            ?? Emlx.parameter("name*", in: ct).map(MIME.decodeRFC2231)
            ?? Emlx.parameter("name", in: ct)
        return raw.map(MIME.decodeEncodedWords)
    }

    var decodedData: Data {
        Emlx.decodeTransfer(rawBody, encoding: (headers["content-transfer-encoding"] ?? "").lowercased())
    }

    var decodedText: String {
        Emlx.decodeCharset(decodedData, charset: Emlx.parameter("charset", in: headers["content-type"] ?? "") ?? "utf-8")
    }

    /// Every leaf part, depth first.
    var leaves: [MIMEPart] { children.isEmpty ? [self] : children.flatMap(\.leaves) }
}

/// A file attached to a message.
struct Attachment: Sendable, Hashable, Identifiable {
    var name: String
    var mimeType: String
    var data: Data?
    var fileURL: URL?
    var contentID: String?
    var id: String { (contentID ?? "") + name }

    var size: Int? {
        if let data { return data.count }
        return fileURL.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
    }

    func loadData() -> Data? { data ?? fileURL.flatMap { try? Data(contentsOf: $0) } }
}

/// What the reader shows.
struct FullMessage: Sendable {
    var from: String
    var to: String
    var cc: String
    var replyTo: String
    var date: String
    /// HTML ready to display (inline images already embedded), or nil for plain-text mail.
    var html: String?
    var text: String
    var attachments: [Attachment]
    var hasRemoteContent: Bool
}

enum MIME {
    static func parse(_ raw: String, number: String = "", depth: Int = 0) -> MIMEPart {
        let (h, b) = Emlx.splitHeaders(raw)
        var part = MIMEPart(headers: Emlx.parseHeaders(h), rawBody: b, number: number)
        guard part.isMultipart, depth < 10, let boundary = Emlx.parameter("boundary", in: part.headers["content-type"] ?? "") else {
            return part
        }
        let pieces = b.components(separatedBy: "--" + boundary).dropFirst()
        var i = 0
        for piece in pieces {
            if piece.hasPrefix("--") { break } // closing boundary
            var p = piece
            if p.hasPrefix("\r\n") { p.removeFirst() } else if p.hasPrefix("\n") { p.removeFirst() }
            i += 1
            part.children.append(parse(p, number: number.isEmpty ? "\(i)" : "\(number).\(i)", depth: depth + 1))
        }
        part.rawBody = ""
        return part
    }

    /// Builds what the reader displays. `attachmentsDir` is where Mail stores
    /// parts it didn't keep inside a `.partial.emlx` file.
    static func fullMessage(from data: Data, attachmentsDir: URL?) -> FullMessage {
        let raw = String(data: Emlx.rfc822Bytes(from: data), encoding: .isoLatin1) ?? ""
        let root = parse(raw)
        let h = root.headers

        // Pick the body: HTML if any, else plain text (skipping attachments).
        var html: String?
        var text: String?
        var attachments: [Attachment] = []
        for leaf in root.leaves {
            let isAttachment = leaf.disposition.hasPrefix("attachment") || (leaf.filename != nil && !leaf.contentType.hasPrefix("text/"))
            if !isAttachment, leaf.contentType == "text/html", html == nil {
                html = leaf.decodedText
            } else if !isAttachment, leaf.contentType == "text/plain", text == nil {
                text = leaf.decodedText
            } else if leaf.contentType != "text/plain" && leaf.contentType != "text/html" || isAttachment {
                let name = leaf.filename ?? (leaf.contentID.map { "inline-\($0)" } ?? "Attachment \(leaf.number)")
                var att = Attachment(name: name, mimeType: leaf.contentType, contentID: leaf.contentID)
                if leaf.rawBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    att.fileURL = storedFile(in: attachmentsDir, part: leaf.number, name: leaf.filename)
                } else {
                    att.data = leaf.decodedData
                }
                if att.data != nil || att.fileURL != nil { attachments.append(att) }
            }
        }

        // Embed inline images (cid:) as data URLs so the page needs no network.
        var inlineIDs = Set<String>()
        if var page = html {
            for att in attachments {
                guard let cid = att.contentID, page.contains("cid:\(cid)"), let bytes = att.loadData() else { continue }
                page = page.replacingOccurrences(of: "cid:\(cid)", with: "data:\(att.mimeType);base64,\(bytes.base64EncodedString())")
                inlineIDs.insert(att.id)
            }
            html = page
        }
        let visible = attachments.filter { !inlineIDs.contains($0.id) && !($0.contentID != nil && $0.name.hasPrefix("inline-")) }
        let remote = html.map { $0.range(of: #"(src|background)\s*=\s*["']?https?:"#, options: [.regularExpression, .caseInsensitive]) != nil
            || $0.range(of: #"url\(\s*["']?https?:"#, options: [.regularExpression, .caseInsensitive]) != nil } ?? false

        return FullMessage(
            from: decodeEncodedWords(h["from"] ?? ""), to: decodeEncodedWords(h["to"] ?? ""),
            cc: decodeEncodedWords(h["cc"] ?? ""), replyTo: decodeEncodedWords(h["reply-to"] ?? ""),
            date: h["date"] ?? "",
            html: html, text: text ?? (html.map(Emlx.stripHTML) ?? ""),
            attachments: visible, hasRemoteContent: remote)
    }

    /// Mail keeps big parts in `Attachments/<row>/<part>/<filename>`.
    private static func storedFile(in dir: URL?, part: String, name: String?) -> URL? {
        guard let dir else { return nil }
        let fm = FileManager.default
        let partDir = dir.appendingPathComponent(part)
        if let name, fm.fileExists(atPath: partDir.appendingPathComponent(name).path) { return partDir.appendingPathComponent(name) }
        if let first = try? fm.contentsOfDirectory(atPath: partDir.path).first(where: { !$0.hasPrefix(".") }) {
            return partDir.appendingPathComponent(first)
        }
        return nil
    }

    // MARK: Header decoding

    /// RFC 2047: `=?utf-8?Q?R=C3=A9sultat?=` / `=?utf-8?B?...?=`.
    static func decodeEncodedWords(_ s: String) -> String {
        guard s.contains("=?") else { return s }
        // Whitespace between two encoded words is dropped.
        let input = s.replacingOccurrences(of: #"\?=\s+=\?"#, with: "?==?", options: .regularExpression)
        guard let re = try? NSRegularExpression(pattern: #"=\?([^?]+)\?([bBqQ])\?([^?]*)\?="#) else { return s }
        let ns = input as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: input, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let charset = ns.substring(with: m.range(at: 1)).split(separator: "*").first.map(String.init) ?? "utf-8"
            let payload = ns.substring(with: m.range(at: 3))
            let bytes = ns.substring(with: m.range(at: 2)).uppercased() == "B"
                ? Data(base64Encoded: payload, options: .ignoreUnknownCharacters) ?? Data()
                : Emlx.decodeQuotedPrintable(Data(payload.replacingOccurrences(of: "_", with: " ").utf8))
            out += Emlx.decodeCharset(bytes, charset: charset)
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    /// RFC 2231: `utf-8''R%C3%A9sum%C3%A9.pdf`.
    static func decodeRFC2231(_ s: String) -> String {
        let parts = s.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return s.removingPercentEncoding ?? s }
        return String(parts[2]).removingPercentEncoding ?? String(parts[2])
    }
}
