import Foundation
import SwiftUI

/// What kind of email it is. Separate from *importance*: any email can be
/// marked important (that's what Home shows), whatever its category.
enum Category: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Written by a person to you, conversations you're part of, replies about
    /// things you applied for or are involved in. Family counts.
    case work
    /// Verification codes, sign-in alerts, password resets.
    case security
    /// Automated but about your stuff: receipts, orders, account changes, notifications.
    case info
    /// Newsletters, promotions, mass mailings. The stuff you'd unsubscribe from.
    case noise
    /// Senders you unsubscribed from. Only your rules put mail here.
    case unsubscribed

    var id: String { rawValue }

    /// Categories Claude can choose (it never picks "unsubscribed").
    static let sortable: [Category] = [.work, .security, .info, .noise]

    var title: String {
        switch self {
        case .work: "Work & People"
        case .security: "Security"
        case .info: "Info"
        case .noise: "Noise"
        case .unsubscribed: "Unsubscribed"
        }
    }

    var shortTitle: String {
        switch self {
        case .work: "Work"
        default: title
        }
    }

    var symbol: String {
        switch self {
        case .work: "person.2.fill"
        case .security: "lock.shield.fill"
        case .info: "shippingbox.fill"
        case .noise: "megaphone.fill"
        case .unsubscribed: "hand.raised.slash.fill"
        }
    }

    var color: Color {
        switch self {
        case .work: Color(red: 0.36, green: 0.55, blue: 1.0)
        case .security: Color(red: 0.2, green: 0.78, blue: 0.6)
        case .info: Color(red: 0.98, green: 0.7, blue: 0.25)
        case .noise: Color(red: 1.0, green: 0.42, blue: 0.62)
        case .unsubscribed: .gray
        }
    }

    /// Low-priority buckets a sender can be "learned" into without asking Claude.
    var isLowPriority: Bool { self != .work }

    /// What the category means, sent to Claude.
    var help: String {
        switch self {
        case .work: "Written by a real person to the user, or a conversation they are part of (they replied in the thread). Professional, school, family and friends all count. Also replies about things they applied for or are personally involved in (job applications, admissions, interviews), even when sent through an automated system."
        case .security: "Verification and one-time codes, sign-in and new-device alerts, password resets, two-factor and account-security notices."
        case .info: "Automated messages about the user's own accounts and activity: receipts, order and shipping updates, bookings, account or settings changes, app and calendar notifications, statements."
        case .noise: "Newsletters, digests, marketing, promotions, sales, event ads, mass mailings (including university-wide and club lists) and anything they'd likely unsubscribe from."
        case .unsubscribed: "Senders the user unsubscribed from."
        }
    }

    /// Old category names (Sift 0.1) mapped to the new ones.
    static func legacy(_ raw: String) -> Category? {
        switch raw {
        case "action", "important": .work
        case "updates": .info
        case "newsletters", "promotions": .noise
        default: nil
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let c = Category(rawValue: raw) ?? Category.legacy(raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown category \(raw)"))
        }
        self = c
    }
}

/// Lets `[Category: Int]` encode as a JSON object instead of an array.
extension Category: CodingKeyRepresentable {
    init?<T: CodingKey>(codingKey: T) {
        guard let c = Category(rawValue: codingKey.stringValue) ?? Category.legacy(codingKey.stringValue) else { return nil }
        self = c
    }
}

/// One message in an inbox, read from Mail's local index.
struct MailMessage: Identifiable, Hashable, Sendable {
    let rowID: Int64
    let accountID: String
    let mailboxID: Int64
    let senderAddress: String
    let senderName: String
    let subject: String
    let date: Date
    var read: Bool
    var flagged: Bool
    /// Mail's own preview text, when it has one.
    let summary: String
    /// The Message-ID header without angle brackets.
    let messageID: String?
    /// Mail's thread id (shared by every message of a conversation).
    var conversationID: Int64 = 0
    /// You sent a message in this conversation.
    var youReplied = false
    /// This message is yours (it's in a Sent folder). Only set in conversations.
    var fromMe = false

    var id: Int64 { rowID }

    /// Stable across moves (Mail gives a moved message a new row).
    var key: String { messageID.map { "mid:" + $0 } ?? "row:\(rowID)" }

    var displaySender: String { senderName.isEmpty ? senderAddress : senderName }

    var senderDomain: String {
        guard let at = senderAddress.lastIndex(of: "@") else { return "" }
        return String(senderAddress[senderAddress.index(after: at)...]).lowercased()
    }
}

/// Headers and a plain-text preview pulled from the message file.
struct MessageDetails: Sendable, Hashable {
    var headers: [String: String] = [:]
    var body: String = ""

    var unsubscribe: UnsubscribePlan { UnsubscribePlan(headers: headers) }
}

/// Where a decision came from. Shown in the UI so you know what to trust.
enum DecisionSource: String, Codable, Sendable {
    case rule      // your sender rule (or unsubscribe)
    case learned   // the sender always got the same category before
    case heuristic // obvious from the headers/subject
    case claude
    case you       // you moved it by hand
    case backlog   // old mail from before Sift, filed as Info without asking Claude

    var label: String {
        switch self {
        case .rule: "Your rule"
        case .learned: "Learned"
        case .heuristic: "Obvious"
        case .claude: "Claude"
        case .you: "You"
        case .backlog: "Old mail"
        }
    }
}

struct Decision: Codable, Sendable, Hashable {
    var category: Category
    /// Worth your attention: shows on Home while unread.
    var important: Bool
    var summary: String
    var reason: String
    /// Worth a notification right away (a subset of important).
    var notify: Bool
    var source: DecisionSource
    var decidedAt: Date = Date()

    init(category: Category, important: Bool = false, summary: String = "", reason: String = "",
         notify: Bool = false, source: DecisionSource) {
        self.category = category
        self.important = important
        self.summary = summary
        self.reason = reason
        self.notify = notify
        self.source = source
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        category = try c.decode(Category.self, forKey: .category)
        important = try c.decodeIfPresent(Bool.self, forKey: .important) ?? false
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ""
        notify = try c.decodeIfPresent(Bool.self, forKey: .notify) ?? false
        source = try c.decode(DecisionSource.self, forKey: .source)
        decidedAt = try c.decodeIfPresent(Date.self, forKey: .decidedAt) ?? Date()
    }
}

/// "Always put mail from X in Y" (X is an address or "@domain").
struct SenderRule: Codable, Sendable, Hashable, Identifiable {
    var pattern: String
    var category: Category
    /// Archive matching mail as soon as it arrives.
    var archive: Bool = false

    var id: String { pattern }

    func matches(_ m: MailMessage) -> Bool {
        let p = pattern.lowercased()
        if p.hasPrefix("@") { return m.senderDomain == p.dropFirst() || m.senderDomain.hasSuffix("." + p.dropFirst()) }
        return m.senderAddress.lowercased() == p
    }
}

/// A correction you made, replayed to Claude so it learns your taste.
struct Correction: Codable, Sendable, Hashable {
    var from: String
    var subject: String
    var category: Category
    var was: Category?
    /// Set when the correction was about importance rather than category.
    var important: Bool?
}

/// What Mail.app knows about an account (from AppleScript).
struct AccountInfo: Sendable, Hashable {
    var id: String
    var name: String
    var emails: [String]
    var mailboxes: [String]
}

extension Array {
    func chunked(_ size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: Swift.max(1, size)).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
