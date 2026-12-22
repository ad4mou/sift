import Foundation

/// Parses Apple Mail's `.emlx` files: a byte count line, the raw RFC 822
/// message, then a plist. We only need a few headers and a short text preview.
enum Emlx {
    /// Headers Sift cares about (lowercased).
    static let wantedHeaders: Set<String> = [
        "to", "cc", "reply-to", "list-unsubscribe", "list-unsubscribe-post", "list-id",
        "precedence", "auto-submitted", "x-mailer", "feedback-id", "x-campaign",
        "x-mailgun-tag", "x-sg-eid", "x-ms-exchange-organization-scl", "content-type",
    ]

    static func parse(_ data: Data, bodyLimit: Int = 1500) -> MessageDetails {
        let message = rfc822Bytes(from: data)
        // Latin-1 maps every byte to one character, so we can slice freely and
        // turn parts back into bytes for proper charset decoding later.
        let raw = String(data: message, encoding: .isoLatin1) ?? ""
        let (headerText, body) = splitHeaders(raw)
        let allHeaders = parseHeaders(headerText)
        var details = MessageDetails()
        for (k, v) in allHeaders where wantedHeaders.contains(k) { details.headers[k] = String(v.prefix(3000)) }
        let text = extractText(contentType: allHeaders["content-type"] ?? "text/plain",
                               encoding: allHeaders["content-transfer-encoding"] ?? "",
                               body: body, depth: 0)
        details.body = String(collapseWhitespace(text).prefix(bodyLimit))
        return details
    }

    /// Strips the leading byte-count line and the trailing plist.
    static func rfc822Bytes(from data: Data) -> Data {
        guard let newline = data.firstIndex(of: UInt8(ascii: "\n")) else { return data }
        let countText = String(decoding: data[data.startIndex..<newline], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        let start = data.index(after: newline)
        guard let count = Int(countText) else { return data } // plain .eml
        let end = min(data.endIndex, start + count)
        return data[start..<end]
    }

    static func splitHeaders(_ raw: String) -> (String, String) {
        for sep in ["\r\n\r\n", "\n\n"] {
            if let r = raw.range(of: sep) {
                return (String(raw[..<r.lowerBound]), String(raw[r.upperBound...]))
            }
        }
        return (raw, "")
    }

    /// Unfolds continuation lines; keeps the first occurrence of each header.
    static func parseHeaders(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        var current: (String, String)?
        func flush() {
            if let (k, v) = current, out[k] == nil { out[k] = v.trimmingCharacters(in: .whitespaces) }
        }
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let line = line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
            if let first = line.first, first == " " || first == "\t" {
                current?.1 += " " + line.trimmingCharacters(in: .whitespaces)
                continue
            }
            flush()
            guard let colon = line.firstIndex(of: ":") else { current = nil; continue }
            current = (line[..<colon].lowercased(), String(line[line.index(after: colon)...]))
        }
        flush()
        return out
    }

    /// A parameter of a header like `multipart/mixed; boundary="abc"`.
    static func parameter(_ name: String, in header: String) -> String? {
        for part in header.split(separator: ";").dropFirst() {
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2, kv[0].lowercased() == name else { continue }
            return kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return nil
    }

    private static func extractText(contentType: String, encoding: String, body: String, depth: Int) -> String {
        let type = contentType.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? "text/plain"
        if type.hasPrefix("multipart/"), depth < 6, let boundary = parameter("boundary", in: contentType) {
            let parts = body.components(separatedBy: "--" + boundary).dropFirst().filter { !$0.hasPrefix("--") }
            var html: String?
            for part in parts {
                let (h, b) = splitHeaders(part.hasPrefix("\r\n") ? String(part.dropFirst(2)) : part.hasPrefix("\n") ? String(part.dropFirst()) : part)
                let headers = parseHeaders(h)
                let ct = headers["content-type"] ?? "text/plain"
                if (headers["content-disposition"] ?? "").lowercased().hasPrefix("attachment") { continue }
                let text = extractText(contentType: ct, encoding: headers["content-transfer-encoding"] ?? "", body: b, depth: depth + 1)
                guard !text.isEmpty else { continue }
                if ct.lowercased().hasPrefix("text/html") { html = html ?? text } else { return text }
            }
            return html ?? ""
        }
        guard type.hasPrefix("text/") else { return "" }
        let bytes = decodeTransfer(body, encoding: encoding.lowercased())
        let charset = parameter("charset", in: contentType) ?? "utf-8"
        let text = decodeCharset(bytes, charset: charset)
        return type == "text/html" ? stripHTML(text) : text
    }

    static func decodeTransfer(_ body: String, encoding: String) -> Data {
        let latin = body.data(using: .isoLatin1) ?? Data()
        if encoding.contains("base64") {
            let clean = body.filter { !$0.isWhitespace }
            return Data(base64Encoded: clean, options: .ignoreUnknownCharacters) ?? latin
        }
        if encoding.contains("quoted-printable") { return decodeQuotedPrintable(latin) }
        return latin
    }

    static func decodeQuotedPrintable(_ data: Data) -> Data {
        var out = Data(capacity: data.count)
        let bytes = [UInt8](data)
        var i = 0
        func hex(_ b: UInt8) -> UInt8? {
            switch b {
            case 48...57: b - 48
            case 65...70: b - 55
            case 97...102: b - 87
            default: nil
            }
        }
        while i < bytes.count {
            let b = bytes[i]
            if b == UInt8(ascii: "=") {
                if i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "\n") { i += 2; continue }
                if i + 2 < bytes.count, bytes[i + 1] == UInt8(ascii: "\r"), bytes[i + 2] == UInt8(ascii: "\n") { i += 3; continue }
                if i + 2 < bytes.count, let h = hex(bytes[i + 1]), let l = hex(bytes[i + 2]) {
                    out.append(h << 4 | l); i += 3; continue
                }
            }
            out.append(b); i += 1
        }
        return out
    }

    static func decodeCharset(_ data: Data, charset: String) -> String {
        let cf = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
        if cf != kCFStringEncodingInvalidId {
            let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
            if let s = String(data: data, encoding: enc) { return s }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    static func stripHTML(_ html: String) -> String {
        var s = html
        for tag in ["style", "script", "head"] {
            s = s.replacingOccurrences(of: "<\(tag)[^>]*>[\\s\\S]*?</\(tag)>", with: " ", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "<br\\s*/?>|</p>|</div>|</tr>|</li>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&rsquo;": "’", "&eacute;": "é", "&egrave;": "è", "&agrave;": "à", "&zwnj;": "", "&#8203;": ""]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        return s
    }

    static func collapseWhitespace(_ s: String) -> String {
        s.replacingOccurrences(of: "[\\u{034F}\\u{200B}-\\u{200D}\\u{FEFF}\\u{00AD}]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The `List-Unsubscribe` options a sender offers.
struct UnsubscribePlan: Sendable, Hashable {
    var oneClick: URL?   // RFC 8058: POST and done
    var web: URL?        // needs a click in the browser
    var mailto: URL?

    init(headers: [String: String]) {
        let raw = headers["list-unsubscribe"] ?? ""
        let urls = raw.matches(of: /<([^>]+)>/).compactMap { URL(string: String($0.1).trimmingCharacters(in: .whitespaces)) }
        web = urls.first { $0.scheme == "https" || $0.scheme == "http" }
        mailto = urls.first { $0.scheme == "mailto" }
        let oneClickOK = (headers["list-unsubscribe-post"] ?? "").range(of: "List-Unsubscribe=One-Click", options: .caseInsensitive) != nil
        oneClick = oneClickOK && web?.scheme == "https" ? web : nil
    }

    var isAvailable: Bool { oneClick != nil || web != nil || mailto != nil }
}
