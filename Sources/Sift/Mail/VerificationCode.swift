import Foundation

/// Pulls a one-time code ("Your code is 482 913") out of an email, no AI.
enum VerificationCode {
    private static let keywords = [
        "code", "otp", "passcode", "pin", "verification", "verify", "one-time", "one time", "2fa", "security code",
        "código", "codigo", "vérification", "verification", "mot de passe à usage unique", "bestätigungscode", "codice",
    ]

    /// Code candidates: 4–8 digits (optionally split by a space or dash), or
    /// short letter+digit tokens like "G-482913" / "X7K2PQ".
    private static let patterns: [NSRegularExpression] = [
        #"(?<![\w.,/:-])([A-Z]-\d{4,8})(?![\w])"#,
        #"(?<![\w.,/:€$£+-])(\d{3}[ -]\d{3})(?![\w.,/:%€$£-]?\d)"#,
        #"(?<![\w.,/:€$£+#-])(\d{4,8})(?![\w%€$£]|[.,/:-]\d)"#,
        #"(?<![\w-])((?=[A-Z0-9]*\d)(?=[A-Z0-9]*[A-Z])[A-Z0-9]{6,8})(?![\w-])"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    static func find(subject: String, body: String) -> String? {
        let text = subject + "\n" + body.prefix(1500)
        let lower = text.lowercased()
        guard keywords.contains(where: lower.contains) else { return nil }
        // A code sits shortly after a keyword ("Your code is 482913"), or in the subject.
        var anchors: [Int] = []
        for k in keywords {
            var from = lower.startIndex
            while let r = lower.range(of: k, range: from..<lower.endIndex) {
                anchors.append(lower.distance(from: lower.startIndex, to: r.lowerBound))
                from = r.upperBound
            }
        }
        let subjectEnd = subject.utf16.count
        var best: (score: Int, code: String)?
        let ns = text as NSString
        for re in patterns {
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let code = ns.substring(with: m.range(at: 1))
                let pos = m.range.location
                guard plausible(code), !onAddressLine(ns, at: m.range) else { continue }
                // Distance (in UTF-16 units, close enough) to the nearest keyword before it.
                let gaps = anchors.map { pos - $0 }.filter { $0 >= 0 }
                let gap = gaps.min() ?? .max
                guard pos < subjectEnd || gap <= 160 else { continue }
                let score = pos < subjectEnd ? 0 : gap
                if best == nil || score < best!.score { best = (score, code) }
            }
        }
        return best?.code
    }

    /// Footers: "169 Madison Ave, New York, NY 10016", "Suite 400", "© 2026 Acme Inc."
    private static let addressWords = try! NSRegularExpression(pattern:
        #"(?i)(\b(ave|avenue|street|st\.|road|rd\.|blvd|boulevard|suite|ste\.?|floor|rue|strasse|straße|p\.?o\.? box|inc\.?|llc|ltd|gmbh|s\.?a\.?|unsubscribe)\b|©|(?-i:\b[A-Z]{2}\s+\d{5}\b))"#)

    private static func onAddressLine(_ ns: NSString, at range: NSRange) -> Bool {
        let line = ns.substring(with: ns.lineRange(for: range))
        return addressWords.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
    }

    private static func plausible(_ code: String) -> Bool {
        let digits = code.filter(\.isNumber)
        if code.count == 4, let n = Int(code), (1900...2100).contains(n) { return false } // years
        if Set(digits).count == 1 && digits.count > 3 { return false } // 0000
        return true
    }
}
