import Foundation

/// Classifies batches of email by running the Claude Code CLI (`claude -p`)
/// installed on this Mac, so it uses your Claude subscription.
struct ClaudeClassifier: Sendable {
    struct Item: Sendable {
        let key: String
        let account: String
        let message: MailMessage
        let details: MessageDetails?
        let addressedToMe: Bool?
    }

    struct ClaudeError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    var model: String
    var instructions: String
    var corrections: [Correction]
    var claudePath: String?

    static let schema = """
    {"type":"object","additionalProperties":false,"required":["items"],"properties":{"items":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["n","category","important","notify","summary","reason"],"properties":{"n":{"type":"integer"},"category":{"type":"string","enum":["work","security","info","noise"]},"important":{"type":"boolean"},"notify":{"type":"boolean"},"summary":{"type":"string"},"reason":{"type":"string"}}}}}}
    """

    func systemPrompt() -> String {
        var s = """
        You triage email for one person. For each email decide:
        1. category: what kind of email it is.
        2. important: whether they should see it. Important mail is shown on their home screen while unread, so be selective: only what they would be annoyed to miss.
        3. notify: whether it deserves an alert right now (a small subset of important).

        Categories:
        \(Category.sortable.map { "- \($0.rawValue): \($0.help)" }.joined(separator: "\n"))

        Rules:
        - you_replied_in_thread true means the user wrote in this conversation: it is "work", and a new reply from the other side is usually important.
        - A human writing to the user personally is "work" even if it's family or a friend.
        - Replies about the user's applications (jobs, internships, admissions) are "work" and important, even from automated systems.
        - addressed_to_me false means the user was not in To/Cc (mailing list or Bcc).
        - Security alerts that look like they were not triggered by the user are important and notify. Ordinary codes and resets are not important.
        - Noise is never important unless the user's instructions say otherwise.
        - summary: what the email says, at most 12 words, in English, concrete (e.g. "Algorithms midterm grade posted: 16/20", "Interview invite for Thursday 14:00"). No filler.
        - reason: why this category/importance, at most 8 words.

        The user's instructions (they take priority over the rules above):
        <instructions>
        \(instructions)
        </instructions>
        """
        if !corrections.isEmpty {
            s += "\n\nThe user corrected these before. Follow the same pattern for similar email:\n"
            s += corrections.suffix(40).map { c in
                "- from \(c.from), subject \"\(c.subject.prefix(80))\" → \(c.category.rawValue)"
                    + (c.was.map { " (not \($0.rawValue))" } ?? "")
                    + (c.important.map { $0 ? ", important" : ", not important" } ?? "")
            }.joined(separator: "\n")
        }
        return s
    }

    func prompt(for items: [Item]) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withFullDate]
        let lines = items.enumerated().map { n, item -> String in
            var o: [String: Any] = [
                "n": n,
                "account": item.account,
                "from": item.message.senderName.isEmpty ? item.message.senderAddress : "\(item.message.senderName) <\(item.message.senderAddress)>",
                "subject": item.message.subject,
                "date": iso.string(from: item.message.date),
            ]
            if let d = item.details {
                let sig = Rules.signals(d.headers)
                if !sig.isEmpty { o["signals"] = sig }
                if !d.body.isEmpty { o["preview"] = String(d.body.prefix(600)) }
            } else if !item.message.summary.isEmpty {
                o["preview"] = String(item.message.summary.prefix(600))
            }
            if let a = item.addressedToMe { o["addressed_to_me"] = a }
            if item.message.youReplied { o["you_replied_in_thread"] = true }
            let data = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
        return "Triage these \(items.count) emails (one JSON object per line):\n" + lines.joined(separator: "\n")
    }

    /// Returns a decision per item key. Items Claude skipped are missing.
    func classify(_ items: [Item]) async throws -> [String: Decision] {
        let data = try await runClaude(prompt: prompt(for: items))
        return try Self.parse(data, items: items)
    }

    static func parse(_ data: Data, items: [Item]) throws -> [String: Decision] {
        guard let top = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClaudeError(message: "Claude returned something that isn't JSON")
        }
        if top["is_error"] as? Bool == true {
            throw ClaudeError(message: "Claude: \(top["result"] as? String ?? "unknown error")")
        }
        var payload = top["structured_output"] as? [String: Any]
        if payload == nil, let text = top["result"] as? String, let d = text.data(using: .utf8) {
            payload = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        }
        guard let list = payload?["items"] as? [[String: Any]] else {
            throw ClaudeError(message: "Claude's answer had no items")
        }
        var out: [String: Decision] = [:]
        for it in list {
            guard let n = it["n"] as? Int, items.indices.contains(n),
                  let cat = (it["category"] as? String).flatMap(Category.init(rawValue:)),
                  Category.sortable.contains(cat) else { continue }
            let important = it["important"] as? Bool ?? false
            out[items[n].key] = Decision(category: cat,
                                         important: important,
                                         summary: it["summary"] as? String ?? "",
                                         reason: it["reason"] as? String ?? "",
                                         notify: important && (it["notify"] as? Bool ?? false),
                                         source: .claude)
        }
        return out
    }

    // MARK: Running the CLI

    static func findClaude(_ override: String?) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [override, "\(home)/.local/bin/claude", "\(home)/.claude/local/claude",
                          "/opt/homebrew/bin/claude", "/usr/local/bin/claude"].compactMap { $0 }.filter { !$0.isEmpty }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// A quiet folder to run in, so no project CLAUDE.md gets picked up.
    static let workDir: URL = {
        let dir = Store.directory.appendingPathComponent("claude", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private func runClaude(prompt: String) async throws -> Data {
        guard let path = Self.findClaude(claudePath) else {
            throw ClaudeError(message: "Couldn't find the claude command. Install Claude Code or set its path in Settings.")
        }
        let args = ["-p", "--output-format", "json", "--model", model,
                    "--system-prompt", systemPrompt(), "--json-schema", Self.schema,
                    "--tools", "", "--setting-sources", "", "--no-session-persistence"]
        return try await Self.run(path: path, args: args, stdin: prompt, timeout: 240)
    }

    static func run(path: String, args: [String], stdin: String, timeout: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = args
                p.currentDirectoryURL = workDir
                var env = ProcessInfo.processInfo.environment
                let home = FileManager.default.homeDirectoryForCurrentUser.path
                env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
                p.environment = env
                let input = Pipe(), output = Pipe(), errors = Pipe()
                p.standardInput = input
                p.standardOutput = output
                p.standardError = errors
                do { try p.run() } catch {
                    continuation.resume(throwing: ClaudeError(message: "Couldn't start claude: \(error.localizedDescription)")); return
                }
                let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                input.fileHandleForWriting.write(Data(stdin.utf8))
                try? input.fileHandleForWriting.close()
                var errData = Data()
                let errReader = DispatchWorkItem { errData = errors.fileHandleForReading.readDataToEndOfFile() }
                DispatchQueue.global().async(execute: errReader)
                let out = output.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                errReader.wait()
                timer.cancel()
                if out.isEmpty || (p.terminationStatus != 0 && !out.starts(with: Data("{".utf8))) {
                    let msg = String(decoding: errData.isEmpty ? out : errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(throwing: ClaudeError(message: "claude exited with \(p.terminationStatus): \(msg.prefix(300))"))
                } else {
                    continuation.resume(returning: out)
                }
            }
        }
    }
}
