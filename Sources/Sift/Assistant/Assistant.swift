import Foundation
import Observation

/// The mail assistant on the right (⌘⇧B). Each question runs `claude -p` with
/// only Sift's two read-only tools (search_mail, read_message), so Claude looks
/// up just the emails it needs instead of reading your whole mailbox.
@MainActor
@Observable
final class Assistant {
    struct Item: Identifiable, Equatable {
        enum Role { case user, assistant, error }
        let id = UUID()
        var role: Role
        var text: String
        /// What Claude is doing ("Searching “rank” from uni.edu").
        var steps: [String] = []
        var done = false
        /// A list Claude put together (show_results), to reopen from the chat.
        var results: Results?
    }

    struct Results: Equatable {
        var title: String
        var ids: [Int64]
    }

    /// Opens a list of emails in the main window (set by the app).
    var onShowResults: ((Results) -> Void)?

    private(set) var items: [Item] = []
    private(set) var running = false
    var draft = ""
    private var sessionID: String?
    private var process: Process?
    private var outputDone = false
    private var exitInfo: (Int32, String)?

    private func finishIfDone() {
        guard outputDone, let (status, err) = exitInfo else { return }
        exitInfo = nil
        finished(status: status, stderr: err)
    }

    func newChat() {
        stop()
        items = []
        sessionID = nil
    }

    func stop() {
        process?.terminate()
        process = nil
        running = false
    }

    func send(model: String, claudePath: String?, accounts: [String]) {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !running else { return }
        draft = ""
        items.append(Item(role: .user, text: question, done: true))
        items.append(Item(role: .assistant, text: ""))
        guard let claude = ClaudeClassifier.findClaude(claudePath) else {
            fail("Couldn't find the claude command. Set its path in Settings → Sorting.")
            return
        }
        running = true

        let sift = Bundle.main.executableURL?.path ?? "/Applications/Sift.app/Contents/MacOS/Sift"
        let mcp = #"{"mcpServers":{"sift":{"command":"\#(sift)","args":["--mcp"]}}}"#
        var args = ["-p", "--output-format", "stream-json", "--verbose", "--model", model,
                    "--system-prompt", Self.systemPrompt(accounts: accounts),
                    "--mcp-config", mcp, "--strict-mcp-config",
                    "--tools", "", "--allowedTools", "mcp__sift__search_mail,mcp__sift__read_message,mcp__sift__show_results",
                    "--setting-sources", ""]
        if let sessionID { args += ["--resume", sessionID] }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = args
        p.currentDirectoryURL = ClaudeClassifier.workDir
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        // Load Sift's tools up front instead of deferring them behind a tool-search tool
        // (which `--tools ""` removes, leaving Claude with nothing).
        env["ENABLE_TOOL_SEARCH"] = "false"
        p.environment = env
        let input = Pipe(), output = Pipe(), errors = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = errors

        // Everything goes through the main queue in order, and we finish only
        // once both the output is fully read and the process has exited.
        let buffer = LineBuffer()
        outputDone = false
        exitInfo = nil
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            let lines = data.isEmpty ? [] : buffer.append(data)
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    lines.forEach { self?.handle($0) }
                    if data.isEmpty { self?.outputDone = true; self?.finishIfDone() }
                }
            }
        }
        p.terminationHandler = { [weak self] proc in
            let err = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let status = proc.terminationStatus
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.exitInfo = (status, err)
                    self?.finishIfDone()
                }
            }
        }
        do {
            try p.run()
        } catch {
            fail("Couldn't start claude: \(error.localizedDescription)")
            return
        }
        process = p
        input.fileHandleForWriting.write(Data(question.utf8))
        try? input.fileHandleForWriting.close()
    }

    static func systemPrompt(accounts: [String]) -> String {
        """
        You are the mail assistant inside Sift, the user's email app. Answer questions about their email \
        by searching it with search_mail and reading messages with read_message.
        Today is \(Date().formatted(date: .complete, time: .omitted)). Their accounts: \(accounts.joined(separator: ", ")).

        How to work:
        - Search first with a few distinctive words; if nothing comes back, try synonyms, \(Demo.isOn ? "" : "any other language their mail is in, ")\
        the sender's domain (from), a date range, or body_contains.
        - Read the most promising 1–3 messages before answering. Don't guess: say if you couldn't find it.
        - Keep answers short and concrete (the date, the number, the name).
        - Cite the emails you used as markdown links: [Subject](sift://message/ID), using the id from search_mail.

        When they want a SET of emails ("find/list/compile/show me all the emails about…"):
        - Search broadly: several queries with synonyms, \(Demo.isOn ? "" : "every language their mail is in, ")likely sender domains (from), sent_only for \
        their own messages, date ranges; use limit 100. Judge relevance from sender, subject and preview; read a message \
        only when the preview isn't enough. Leave out what doesn't fit (e.g. verification codes, newsletters, ads) \
        unless they asked for it.
        - Then call show_results ONCE with every relevant id (best first) and a short title. Sift opens that list for them.
        - Your reply is then 1–2 sentences: how many you found and what you included or left out. Don't list them in chat.
        - If they ask to narrow or extend the list, search again and call show_results with the new complete list.
        - You can only read. If they ask you to send, move or delete mail, say Sift's assistant can't do that yet.
        """
    }

    private func handle(_ line: String) {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let sid = obj["session_id"] as? String { sessionID = sid }
        switch obj["type"] as? String {
        case "assistant":
            let content = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            for block in content {
                switch block["type"] as? String {
                case "tool_use":
                    let input = block["input"] as? [String: Any] ?? [:]
                    let name = block["name"] as? String ?? ""
                    if name.hasSuffix("show_results") {
                        let ids = (input["ids"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.int64Value ?? ($0 as? String).flatMap { Int64($0) } }
                        let r = Results(title: input["title"] as? String ?? "Results", ids: ids)
                        updateLast { $0.results = r }
                        onShowResults?(r)
                    } else {
                        updateLast { $0.steps.append(Self.describe(name, input)) }
                    }
                case "text":
                    if let t = block["text"] as? String, !t.isEmpty { updateLast { $0.text = t } }
                default: break
                }
            }
        case "result":
            if obj["is_error"] as? Bool == true {
                fail(obj["result"] as? String ?? "Claude returned an error")
            } else if let t = obj["result"] as? String, !t.isEmpty {
                updateLast { $0.text = t; $0.done = true }
            }
        default: break
        }
    }

    private func finished(status: Int32, stderr: String) {
        process = nil
        running = false
        if let last = items.last {
            // Last exchange, for debugging Sift (Application Support/Sift/assistant-last.txt).
            let log = "status \(status)\nsteps: \(last.steps.joined(separator: " / "))\nanswer: \(last.text)\nstderr: \(stderr.prefix(500))"
            try? log.write(to: Store.directory.appendingPathComponent("assistant-last.txt"), atomically: true, encoding: .utf8)
        }
        if let last = items.last, last.role == .assistant, !last.done {
            if last.text.isEmpty {
                fail(status == 15 ? "Stopped." : "Claude stopped (\(status)). \(stderr.prefix(200))")
            } else {
                updateLast { $0.done = true }
            }
        }
    }

    private func fail(_ message: String) {
        running = false
        if let i = items.indices.last, items[i].role == .assistant, items[i].text.isEmpty {
            items[i] = Item(role: .error, text: message, steps: items[i].steps, done: true)
        } else {
            items.append(Item(role: .error, text: message, done: true))
        }
    }

    private func updateLast(_ change: (inout Item) -> Void) {
        guard let i = items.indices.last, items[i].role == .assistant else { return }
        change(&items[i])
    }

    /// "mcp__sift__search_mail {query: rank}" → "Searching “rank”".
    static func describe(_ tool: String, _ input: [String: Any]) -> String {
        if tool.hasSuffix("read_message") { return "Reading message \(input["id"].map { "\($0)" } ?? "")" }
        if input["sent_only"] as? Bool == true { return "Searching your sent mail" + ((input["query"] as? String).map { " “\($0)”" } ?? "") }
        var parts: [String] = []
        if let q = input["query"] as? String, !q.isEmpty { parts.append("“\(q)”") }
        if let f = input["from"] as? String, !f.isEmpty { parts.append("from \(f)") }
        if let b = input["body_contains"] as? String, !b.isEmpty { parts.append("text “\(b)”") }
        if input["flagged"] as? Bool == true { parts.append("flagged") }
        if let a = input["after"] as? String { parts.append("after \(a)") }
        if let b = input["before"] as? String { parts.append("before \(b)") }
        return "Searching " + (parts.isEmpty ? "all mail" : parts.joined(separator: " "))
    }
}

/// Splits a byte stream into lines (thread-safe; called from the pipe's queue).
final class LineBuffer: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()

    func append(_ chunk: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        data.append(chunk)
        var lines: [String] = []
        while let nl = data.firstIndex(of: 0x0A) {
            lines.append(String(decoding: data[data.startIndex..<nl], as: UTF8.self))
            data.removeSubrange(data.startIndex...nl)
        }
        return lines
    }
}
