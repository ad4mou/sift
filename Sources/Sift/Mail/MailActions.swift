import AppKit

/// Runs AppleScript in-process with `NSAppleScript` on one serial queue
/// (it isn't thread-safe). Same approach as Flow's ScriptRunner.
final class ScriptRunner: @unchecked Sendable {
    struct ScriptError: LocalizedError {
        let message: String
        let number: Int
        var errorDescription: String? {
            if number == -1743 { return "Sift isn't allowed to control Mail. Turn it on in System Settings → Privacy & Security → Automation." }
            return "\(message) (\(number))"
        }
    }

    static let shared = ScriptRunner()
    private let queue = DispatchQueue(label: "sift.applescript", qos: .userInitiated)

    @discardableResult
    func run(_ source: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard let script = NSAppleScript(source: source) else {
                    continuation.resume(throwing: ScriptError(message: "Couldn't create script", number: 0)); return
                }
                var errorInfo: NSDictionary?
                let result = script.executeAndReturnError(&errorInfo)
                if let errorInfo {
                    let message = errorInfo[NSAppleScript.errorMessage] as? String ?? "AppleScript error"
                    let number = errorInfo[NSAppleScript.errorNumber] as? Int ?? 0
                    continuation.resume(throwing: ScriptError(message: message, number: number))
                } else {
                    continuation.resume(returning: result.stringValue ?? "")
                }
            }
        }
    }
}

extension String {
    /// Escapes a value for an AppleScript string literal.
    var appleScriptQuoted: String {
        "\"" + replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// Everything Sift asks Mail.app to do. Messages are found by their Mail id
/// (the Envelope Index row) and, if that misses, by Message-ID header.
enum MailActions {
    private static let runner = ScriptRunner.shared

    /// Archive folder names to try, in order.
    static let archiveNames = ["Archive", "Archives", "[Gmail]/All Mail", "[Google Mail]/All Mail", "All Mail", "Archived", "Archiv", "Archivio", "Archivo", "Tous les messages"]

    static func accounts() async throws -> [AccountInfo] {
        if Demo.isOn { return Demo.accounts }
        let out = try await runner.run("""
        tell application "Mail"
            set out to ""
            set AppleScript's text item delimiters to "|"
            repeat with acc in accounts
                set mbs to (name of every mailbox of acc) as text
                set addrs to (email addresses of acc) as text
                set out to out & (id of acc) & tab & (name of acc) & tab & mbs & tab & addrs & linefeed
            end repeat
            set AppleScript's text item delimiters to ""
            return out
        end tell
        """)
        return out.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 4 else { return nil }
            return AccountInfo(id: f[0], name: f[1],
                               emails: f[3].split(separator: "|").map { $0.lowercased() },
                               mailboxes: f[2].split(separator: "|").map(String.init))
        }
    }

    /// Asks Mail to fetch now (it otherwise follows its own schedule while hidden).
    static func checkForNewMail() async {
        if Demo.isOn { return }
        _ = try? await runner.run("tell application \"Mail\" to check for new mail")
    }

    enum Operation {
        case archive
        case moveToInbox
        case setFlagged(Bool)
        case setRead(Bool)
    }

    /// Applies `op` to messages of one account. Returns the keys that worked.
    @discardableResult
    static func perform(_ op: Operation, on messages: [MailMessage]) async throws -> Int {
        if Demo.isOn { return Demo.perform(op, on: messages) }
        var done = 0
        for (account, group) in Dictionary(grouping: messages, by: \.accountID) {
            let out = try await runner.run(script(op, account: account, messages: group))
            if out.hasPrefix("noarchive") {
                throw ScriptRunner.ScriptError(message: "No Archive folder found in this account. Create one called “Archive” in Mail.", number: 1)
            }
            done += Int(out) ?? 0
        }
        return done
    }

    private static func script(_ op: Operation, account: String, messages: [MailMessage]) -> String {
        let ids = messages.map { String($0.rowID) }.joined(separator: ", ")
        let mids = messages.map { ($0.messageID ?? "").appleScriptQuoted }.joined(separator: ", ")
        let names = archiveNames.map(\.appleScriptQuoted).joined(separator: ", ")
        let findArchive = """
            set dest to missing value
            repeat with nm in {\(names)}
                try
                    set dest to mailbox (contents of nm) of acc
                    get name of dest
                    exit repeat
                on error
                    set dest to missing value
                end try
            end repeat
            if dest is missing value then
                try
                    set dest to mailbox "All Mail" of mailbox "[Gmail]" of acc
                    get name of dest
                on error
                    set dest to missing value
                end try
            end if
        """
        // Where to look for the message, and what to do with it.
        let (source, prepare, act): (String, String, String) = switch op {
        case .archive:
            ("src", findArchive + "\nif dest is missing value then return \"noarchive\"", "move m to dest")
        case .moveToInbox:
            ("dest", findArchive + "\nif dest is missing value then return \"noarchive\"", "move m to src")
        case .setFlagged(let on):
            ("src", "", "set flagged status of m to \(on)")
        case .setRead(let on):
            ("src", "", "set read status of m to \(on)")
        }
        return """
        tell application "Mail"
            set acc to first account whose id is \(account.appleScriptQuoted)
            set src to missing value
            repeat with mb in (mailboxes of inbox)
                try
                    if (id of account of mb) is \(account.appleScriptQuoted) then set src to contents of mb
                end try
            end repeat
            if src is missing value then
                repeat with nm in {"INBOX", "Inbox"}
                    try
                        set src to mailbox (contents of nm) of acc
                        exit repeat
                    end try
                end repeat
            end if
            \(prepare)
            set rowIDs to {\(ids)}
            set mids to {\(mids)}
            set n to 0
            repeat with i from 1 to count of rowIDs
                set found to {}
                try
                    set found to (messages of \(source) whose id is (item i of rowIDs))
                end try
                if (count of found) is 0 and (item i of mids) is not "" then
                    try
                        set found to (messages of \(source) whose message id is (item i of mids))
                    end try
                end if
                if (count of found) > 0 then
                    set m to item 1 of found
                    \(act)
                    set n to n + 1
                end if
            end repeat
            return n as text
        end tell
        """
    }
}

/// Mail.app is Sift's sync engine: it has to run, but you never need to see it.
@MainActor
enum MailApp {
    static let bundleID = "com.apple.mail"

    static func launchHidden() {
        if Demo.isOn { return }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        config.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
    }
}
