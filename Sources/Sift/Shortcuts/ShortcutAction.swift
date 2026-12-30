import Foundation

/// Every action that can be bound to a key. Adding a case makes it show up in
/// Settings → Shortcuts; give it a default in `defaultBindings`.
enum ShortcutAction: String, CaseIterable, Codable, Identifiable, Sendable {
    // Anywhere
    case quickPanel, showWindow
    // Navigation
    case goHome, goImportant, goAll, goWork, goSecurity, goInfo, goNoise, goUnsubscribed
    case toggleSidebar, toggleAssistant, search, refresh
    case selectNext, selectPrevious, openMessage, back
    // Message
    case archive, archiveAll, toggleFlag, toggleRead, markAllRead, toggleImportant
    case moveToWork, moveToSecurity, moveToInfo, moveToNoise
    case unsubscribe, undo, openInMail, cycleThreadView
    // Writing
    case newEmail, reply, replyAll, forward

    var id: String { rawValue }

    enum Group: String, CaseIterable {
        case anywhere = "Anywhere"
        case navigation = "Navigation"
        case message = "Messages"
        case writing = "Writing"
    }

    var group: Group {
        switch self {
        case .quickPanel, .showWindow: .anywhere
        case .goHome, .goImportant, .goAll, .goWork, .goSecurity, .goInfo, .goNoise, .goUnsubscribed,
             .toggleSidebar, .toggleAssistant, .search, .refresh, .selectNext, .selectPrevious, .openMessage, .back: .navigation
        case .newEmail, .reply, .replyAll, .forward: .writing
        default: .message
        }
    }

    var title: String {
        switch self {
        case .quickPanel: "Quick Panel"
        case .showWindow: "Show / Hide Sift Window"
        case .goHome: "Go to Home"
        case .goImportant: "Go to Important"
        case .goAll: "Go to All Inboxes"
        case .goWork: "Go to Work & People"
        case .goSecurity: "Go to Security"
        case .goInfo: "Go to Info"
        case .goNoise: "Go to Noise"
        case .goUnsubscribed: "Go to Unsubscribed"
        case .toggleSidebar: "Show / Hide Sidebar"
        case .toggleAssistant: "Show / Hide Assistant"
        case .search: "Search Everything / Go To (⌘K)"
        case .refresh: "Check for New Mail"
        case .selectNext: "Next Message"
        case .selectPrevious: "Previous Message"
        case .openMessage: "Open Message (Full Window)"
        case .back: "Back / Close"
        case .archive: "Archive"
        case .archiveAll: "Archive Everything in the List"
        case .toggleFlag: "Flag / Unflag"
        case .toggleRead: "Read / Unread"
        case .markAllRead: "Mark Everything in the List as Read"
        case .toggleImportant: "Important / Not Important"
        case .moveToWork: "Move to Work & People"
        case .moveToSecurity: "Move to Security"
        case .moveToInfo: "Move to Info"
        case .moveToNoise: "Move to Noise"
        case .unsubscribe: "Unsubscribe"
        case .undo: "Undo"
        case .openInMail: "Open in Mail.app"
        case .newEmail: "New Email"
        case .reply: "Reply"
        case .replyAll: "Reply All"
        case .forward: "Forward"
        case .cycleThreadView: "Switch Conversation View (Chat / Clean / Original)"
        }
    }

    /// Whether this works from any app (registered as a global hot key) rather than inside Sift.
    var isGlobal: Bool { group == .anywhere }

    var moveTarget: Category? {
        switch self {
        case .moveToWork: .work
        case .moveToSecurity: .security
        case .moveToInfo: .info
        case .moveToNoise: .noise
        default: nil
        }
    }
}

/// One key combo per action. Global actions work from any app; the rest work
/// inside Sift (window and quick panel).
struct ShortcutBinding: Codable, Hashable, Sendable {
    var combo: KeyCombo?
}

extension ShortcutAction {
    static let defaultBindings: [ShortcutAction: ShortcutBinding] = [
        .quickPanel: .init(combo: KeyCombo("m", option: true)),
        .showWindow: .init(combo: KeyCombo("m", option: true, shift: true)),
        .goHome: .init(combo: KeyCombo("1", command: true)),
        .goImportant: .init(combo: KeyCombo("2", command: true)),
        .goAll: .init(combo: KeyCombo("3", command: true)),
        .goWork: .init(combo: KeyCombo("4", command: true)),
        .goSecurity: .init(combo: KeyCombo("5", command: true)),
        .goInfo: .init(combo: KeyCombo("6", command: true)),
        .goNoise: .init(combo: KeyCombo("7", command: true)),
        .goUnsubscribed: .init(combo: KeyCombo("8", command: true)),
        .toggleSidebar: .init(combo: KeyCombo("b", command: true)),
        .toggleAssistant: .init(combo: KeyCombo("b", command: true, shift: true)),
        .search: .init(combo: KeyCombo("k", command: true)),
        .refresh: .init(combo: KeyCombo("r", command: true, option: true)),
        .selectNext: .init(combo: KeyCombo("down")),
        .selectPrevious: .init(combo: KeyCombo("up")),
        .openMessage: .init(combo: KeyCombo("return")),
        .back: .init(combo: KeyCombo("escape")),
        .archive: .init(combo: KeyCombo("e")),
        .archiveAll: .init(combo: KeyCombo("e", shift: true)),
        .toggleFlag: .init(combo: KeyCombo("f")),
        .toggleRead: .init(combo: KeyCombo("r")),
        .markAllRead: .init(combo: KeyCombo("r", shift: true)),
        .toggleImportant: .init(combo: KeyCombo("i")),
        .moveToWork: .init(combo: KeyCombo("1")),
        .moveToSecurity: .init(combo: KeyCombo("2")),
        .moveToInfo: .init(combo: KeyCombo("3")),
        .moveToNoise: .init(combo: KeyCombo("4")),
        .unsubscribe: .init(combo: KeyCombo("u")),
        .undo: .init(combo: KeyCombo("z", command: true)),
        .openInMail: .init(combo: KeyCombo("o", command: true, shift: true)),
        .cycleThreadView: .init(combo: KeyCombo("v")),
        // Same keys as Mail.
        .newEmail: .init(combo: KeyCombo("n", command: true)),
        .reply: .init(combo: KeyCombo("r", command: true)),
        .replyAll: .init(combo: KeyCombo("r", command: true, shift: true)),
        .forward: .init(combo: KeyCombo("f", command: true, shift: true)),
    ]
}
