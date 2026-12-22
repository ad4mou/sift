import Foundation

/// The free, instant part of triage. Anything these can't settle goes to Claude.
enum Rules {
    /// Header hints, also sent to Claude as context.
    static func signals(_ h: [String: String]) -> [String] {
        var s: [String] = []
        if h["list-unsubscribe"] != nil { s.append("has List-Unsubscribe") }
        if let id = h["list-id"] { s.append("List-Id: \(id.prefix(80))") }
        if let p = h["precedence"], p.range(of: "bulk|list", options: [.regularExpression, .caseInsensitive]) != nil { s.append("Precedence: \(p)") }
        if let a = h["auto-submitted"], a.lowercased() != "no" { s.append("auto-submitted") }
        if h["feedback-id"] != nil || h["x-campaign"] != nil || h["x-mailgun-tag"] != nil || h["x-sg-eid"] != nil { s.append("email-marketing headers") }
        return s
    }

    static func isBulk(_ h: [String: String]) -> Bool {
        h["list-unsubscribe"] != nil || h["list-id"] != nil
            || (h["precedence"]?.range(of: "bulk|list", options: [.regularExpression, .caseInsensitive]) != nil)
    }

    static let promoPattern = #"(?i)(\d+\s?%\s?off|\bsale\b|\bdeals?\b|discount|promo|black friday|cyber monday|limited time|last chance|free shipping|soldes|réduction|code promo)"#

    static func looksPromotional(_ subject: String) -> Bool {
        subject.range(of: promoPattern, options: .regularExpression) != nil
    }

    /// Codes and resets you asked for. Sign-in alerts are left to Claude, which
    /// can tell when one looks like it wasn't you.
    static let securityPattern = #"(?i)(verification code|security code|one[- ]time (pass)?code|your code|login code|sign[- ]in code|confirmation code|password reset|reset your password|code de (vérification|sécurité|connexion|confirmation)|réinitialis\w+ (de )?(votre )?mot de passe|bestätigungscode)"#

    static func looksLikeSecurity(_ subject: String) -> Bool {
        subject.range(of: securityPattern, options: .regularExpression) != nil
    }

    static func isAutomatedSender(_ address: String) -> Bool {
        address.range(of: #"(?i)(no-?reply|do-?not-?reply|notifications?@|alerts?@|security@|account@|accounts@|verify@|mailer-daemon|postmaster)"#,
                      options: .regularExpression) != nil
    }

    /// Whether the message was sent to one of the account's own addresses
    /// (as opposed to a list or Bcc).
    static func addressedDirectly(_ h: [String: String], myEmails: [String]) -> Bool? {
        guard !myEmails.isEmpty, let to = h["to"] else { return nil }
        let lower = (to + " " + (h["cc"] ?? "")).lowercased()
        return myEmails.contains { lower.contains($0) }
    }

    /// Settles a message without Claude when it's safe to.
    static func cheapDecision(for m: MailMessage, details: MessageDetails?, rules: [SenderRule],
                              senderHistory: [Category: Int]) -> Decision? {
        if let rule = rules.first(where: { $0.matches(m) }) {
            return Decision(category: rule.category, reason: "Rule for \(rule.pattern)", source: .rule)
        }
        // Conversations you're in always go to Claude (it decides importance and writes the summary).
        if m.youReplied { return nil }
        // A sender that always landed in the same low-priority bucket.
        let total = senderHistory.values.reduce(0, +)
        if total >= 3, let (cat, n) = senderHistory.max(by: { $0.value < $1.value }),
           cat.isLowPriority, Double(n) / Double(total) >= 0.9 {
            return Decision(category: cat, reason: "Always \(cat.title.lowercased()) before", source: .learned)
        }
        let h = details?.headers ?? [:]
        if isBulk(h), looksPromotional(m.subject) {
            return Decision(category: .noise, reason: "Bulk mail with sale wording", source: .heuristic)
        }
        if isAutomatedSender(m.senderAddress), looksLikeSecurity(m.subject) {
            return Decision(category: .security, reason: "Verification code or reset", source: .heuristic)
        }
        if m.senderAddress.range(of: "mailer-daemon|postmaster", options: [.regularExpression, .caseInsensitive]) != nil {
            return Decision(category: .info, reason: "Delivery report", source: .heuristic)
        }
        return nil
    }
}
