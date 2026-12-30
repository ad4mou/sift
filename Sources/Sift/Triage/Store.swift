import Foundation

/// Your settings. Saved to `~/Library/Application Support/Sift/settings.json`.
struct SiftSettings: Codable, Sendable, Hashable {
    /// Passed to `claude --model` ("sonnet", "haiku", "opus" or a full model id).
    var model = "sonnet"
    var claudePath = ""
    var notifications = true
    /// Archive these categories automatically (only mail that arrives after you turn it on).
    var autoArchive = false
    var autoArchiveCategories: Set<Category> = [.noise]
    var batchSize = 25
    /// Load remote images in emails (off: blocks tracking pixels).
    var loadRemoteImages = false
    /// When you unsubscribe, also ask the sender to stop (RFC 8058 one-click, only when they support it).
    var unsubscribeOneClick = true
    /// The tray icon with the unread count.
    var showMenuBarIcon = true
    /// Bindings keyed by `ShortcutAction.rawValue`; missing ones use the defaults.
    var shortcuts: [String: ShortcutBinding] = [:]
    var theme = ThemeSettings()

    init() {}

    func binding(for action: ShortcutAction) -> ShortcutBinding {
        shortcuts[action.rawValue] ?? ShortcutAction.defaultBindings[action] ?? ShortcutBinding()
    }

    mutating func setBinding(_ binding: ShortcutBinding, for action: ShortcutAction) {
        shortcuts[action.rawValue] = binding
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SiftSettings()
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        claudePath = try c.decodeIfPresent(String.self, forKey: .claudePath) ?? d.claudePath
        notifications = try c.decodeIfPresent(Bool.self, forKey: .notifications) ?? d.notifications
        autoArchive = try c.decodeIfPresent(Bool.self, forKey: .autoArchive) ?? d.autoArchive
        autoArchiveCategories = try c.decodeIfPresent(Set<Category>.self, forKey: .autoArchiveCategories) ?? d.autoArchiveCategories
        batchSize = try c.decodeIfPresent(Int.self, forKey: .batchSize) ?? d.batchSize
        loadRemoteImages = try c.decodeIfPresent(Bool.self, forKey: .loadRemoteImages) ?? d.loadRemoteImages
        unsubscribeOneClick = try c.decodeIfPresent(Bool.self, forKey: .unsubscribeOneClick) ?? d.unsubscribeOneClick
        showMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? d.showMenuBarIcon
        shortcuts = try c.decodeIfPresent([String: ShortcutBinding].self, forKey: .shortcuts) ?? d.shortcuts
        theme = try c.decodeIfPresent(ThemeSettings.self, forKey: .theme) ?? d.theme
    }
}

/// What Sift remembers between launches: every decision, your rules and corrections.
struct SiftState: Codable, Sendable {
    var decisions: [String: Decision] = [:]
    var rules: [SenderRule] = []
    var corrections: [Correction] = []
    /// sender address → how often each category was chosen.
    var senderHistory: [String: [Category: Int]] = [:]
    var notified: Set<String> = []
    /// Only mail newer than this triggers notifications.
    var firstRunAt = Date()
    /// Only mail newer than this is auto-archived.
    var autoArchiveSince: Date?
    /// Bumped when the categories change; older decisions get re-sorted.
    var version: Int?
    /// Unsorted mail older than this is filed as Info without Claude (old backlog).
    var backlogBefore: Date?

    static let currentVersion = 2

    /// Sift 0.1 had different categories: keep your rules and corrections,
    /// sort everything else again.
    mutating func migrate() {
        guard (version ?? 1) < Self.currentVersion else { return }
        decisions = decisions.filter { $0.value.source == .rule }
        senderHistory = [:]
        version = Self.currentVersion
    }
}

/// Reads and writes Sift's files in Application Support.
enum Store {
    static let directory: URL = {
        if Demo.isOn { return Demo.prepare() }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sift", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static var stateURL: URL { directory.appendingPathComponent("state.json") }
    static var settingsURL: URL { directory.appendingPathComponent("settings.json") }
    static var instructionsURL: URL { directory.appendingPathComponent("instructions.md") }
    static var diagnosticsURL: URL { directory.appendingPathComponent("diagnostics.txt") }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    static func loadState() -> SiftState {
        guard let data = try? Data(contentsOf: stateURL),
              var s = try? decoder().decode(SiftState.self, from: data) else {
            var fresh = SiftState()
            fresh.version = SiftState.currentVersion
            return fresh
        }
        s.migrate()
        return s
    }

    static func save(_ state: SiftState) {
        var s = state
        s.corrections = Array(s.corrections.suffix(200))
        if s.notified.count > 2000 { s.notified = Set(s.notified.prefix(1000)) }
        if let data = try? encoder().encode(s) { try? data.write(to: stateURL, options: .atomic) }
    }

    static func loadSettings() -> SiftSettings {
        guard let data = try? Data(contentsOf: settingsURL),
              let s = try? decoder().decode(SiftSettings.self, from: data) else { return SiftSettings() }
        return s
    }

    static func save(_ settings: SiftSettings) {
        if let data = try? encoder().encode(settings) { try? data.write(to: settingsURL, options: .atomic) }
    }

    static func loadInstructions() -> String {
        if let text = try? String(contentsOf: instructionsURL, encoding: .utf8) { return text }
        try? defaultInstructions.write(to: instructionsURL, atomically: true, encoding: .utf8)
        return defaultInstructions
    }

    static func save(instructions: String) {
        try? instructions.write(to: instructionsURL, atomically: true, encoding: .utf8)
    }

    static let defaultInstructions = """
    # What matters to me

    Plain English. Sift sends this to Claude with every batch of email.
    Make it yours: names, projects, companies, what you don't care about.

    ## Important (show on Home) and notify me
    - People replying in conversations I'm part of
    - Anything that needs an answer or action from me soon (deadlines, payments due, forms)
    - Replies about things I applied for (jobs, courses, housing) and results I'm waiting for
    - Security alerts I didn't trigger

    ## Important, no need to notify
    - Work or school admin, housing, bank, insurance, taxes
    - People I know writing to me

    ## Not important
    - Newsletters, digests, marketing, promotions, event ads
    - Receipts, shipping, verification codes, app notifications
    - Company-wide or school-wide mass mailings
    """
}
