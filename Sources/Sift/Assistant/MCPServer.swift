import Foundation

/// A tiny read-only MCP server (JSON-RPC over stdin/stdout) that gives the
/// assistant three tools: `search_mail`, `read_message` and `show_results`.
///
/// It runs when Sift is started as `Sift --mcp` (the assistant's `claude -p`
/// starts it). Because it's Sift's own binary launched from Sift, it uses
/// Sift's Full Disk Access. It can only read; it can't move, send or delete.
final class MCPServer: @unchecked Sendable {
    private let mail = MailService()
    private let out = FileHandle.standardOutput

    nonisolated(unsafe) static let tools: [[String: Any]] = [
        [
            "name": "search_mail",
            "description": """
            Search all of the user's email (every account and folder, all time) by metadata. \
            Returns up to `limit` matches, newest first, one per line with id, date, sender, subject, folder, \
            flagged and a short preview. `query` words must ALL appear in the subject, sender or preview, so use \
            few, distinctive words and try synonyms\(Demo.isOn ? "" : "/other languages the user gets mail in") if \
            nothing comes back. Use `body_contains` to search inside message text (slower; combine with from/after/before).
            """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "Words that must all appear in subject, sender or preview"],
                    "from": ["type": "string", "description": "Part of the sender's address or name, e.g. 'uni.edu'"],
                    "to": ["type": "string", "description": "Part of a recipient's address or name"],
                    "sent_only": ["type": "boolean", "description": "Only mail the user sent"],
                    "after": ["type": "string", "description": "Only mail on/after this date, YYYY-MM-DD"],
                    "before": ["type": "string", "description": "Only mail before this date, YYYY-MM-DD"],
                    "flagged": ["type": "boolean", "description": "Only flagged (true) or unflagged (false) mail"],
                    "body_contains": ["type": "string", "description": "Text that must appear in the message body"],
                    "limit": ["type": "integer", "description": "Max results (default 20, max 100)"],
                ],
            ],
        ],
        [
            "name": "read_message",
            "description": "Read one email by the id from search_mail: headers, full text (up to ~12k characters) and attachment names.",
            "inputSchema": [
                "type": "object",
                "properties": ["id": ["type": "integer", "description": "Message id from search_mail"]],
                "required": ["id"],
            ],
        ],
        [
            "name": "show_results",
            "description": """
            Show a list of emails to the user in Sift's main window, as a results page they can open, archive and \
            sort. Use it whenever the user wants a set of emails (find / list / compile / "all the emails about…"). \
            Pass every relevant id from search_mail, best first. Call it once, at the end, with the complete list.
            """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "title": ["type": "string", "description": "Short page title, e.g. 'Job application replies'"],
                    "ids": ["type": "array", "items": ["type": "integer"], "description": "Message ids from search_mail"],
                ],
                "required": ["title", "ids"],
            ],
        ],
    ]

    func run() async {
        while let line = readLine(strippingNewline: true) {
            guard let data = line.data(using: .utf8),
                  let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let id = msg["id"]
            let method = msg["method"] as? String ?? ""
            let params = msg["params"] as? [String: Any] ?? [:]
            guard id != nil else { continue } // notifications need no answer
            switch method {
            case "initialize":
                reply(id, result: [
                    "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                    "capabilities": ["tools": [:]],
                    "serverInfo": ["name": "sift", "version": "0.2"],
                ])
            case "ping":
                reply(id, result: [:])
            case "tools/list":
                reply(id, result: ["tools": Self.tools])
            case "tools/call":
                let name = params["name"] as? String ?? ""
                let args = params["arguments"] as? [String: Any] ?? [:]
                do {
                    let text = try await call(name, args)
                    reply(id, result: ["content": [["type": "text", "text": text]]])
                } catch {
                    reply(id, result: ["content": [["type": "text", "text": "Error: \(error.localizedDescription)"]], "isError": true])
                }
            default:
                send(["jsonrpc": "2.0", "id": id!, "error": ["code": -32601, "message": "Unknown method \(method)"]])
            }
        }
    }

    private func call(_ name: String, _ args: [String: Any]) async throws -> String {
        switch name {
        case "search_mail":
            var q = MailService.SearchQuery()
            q.terms = (args["query"] as? String ?? "").split(separator: " ").map(String.init)
            q.from = args["from"] as? String
            q.to = args["to"] as? String
            q.sentOnly = args["sent_only"] as? Bool ?? false
            q.after = (args["after"] as? String).flatMap(Self.day)
            q.before = (args["before"] as? String).flatMap(Self.day)
            q.flagged = args["flagged"] as? Bool
            q.bodyContains = args["body_contains"] as? String
            q.limit = min(max(args["limit"] as? Int ?? 20, 1), 100)
            let results = try await mail.search(q)
            if results.isEmpty { return "No matches." }
            return results.map { m, folder in
                let date = m.date.formatted(.iso8601.year().month().day())
                let preview = m.summary.replacingOccurrences(of: "\n", with: " ").prefix(160)
                return "id=\(m.rowID) | \(date) | \(m.senderName.isEmpty ? "" : m.senderName + " ")<\(m.senderAddress)> | \(m.subject) | \(folder)\(m.flagged ? " | FLAGGED" : "") | \(preview)"
            }.joined(separator: "\n")
        case "read_message":
            guard let id = (args["id"] as? Int).map(Int64.init) ?? (args["id"] as? String).flatMap({ Int64($0) }),
                  let m = try await mail.message(rowID: id) else { return "No message with that id." }
            guard let full = await mail.fullMessage(for: m) else {
                return "From: \(m.displaySender) <\(m.senderAddress)>\nSubject: \(m.subject)\nDate: \(m.date)\n\n(Body not downloaded) \(m.summary)"
            }
            var text = """
            id: \(m.rowID)
            From: \(full.from)
            To: \(full.to)
            \(full.cc.isEmpty ? "" : "Cc: \(full.cc)\n")Date: \(m.date.formatted(date: .complete, time: .shortened))
            Subject: \(m.subject)
            Flagged: \(m.flagged)

            """
            text += String(Emlx.collapseWhitespace(full.text).prefix(12_000))
            if !full.attachments.isEmpty { text += "\n\nAttachments: " + full.attachments.map(\.name).joined(separator: ", ") }
            return text
        case "show_results":
            // Sift itself watches for this call in Claude's output and opens the page.
            let ids = args["ids"] as? [Any] ?? []
            return "Shown \(ids.count) emails to the user in Sift as “\(args["title"] as? String ?? "Results")”."
        default:
            throw NSError(domain: "sift", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unknown tool \(name)"])
        }
    }

    private static func day(_ s: String) -> Date? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.date(from: s)
    }

    private func reply(_ id: Any?, result: [String: Any]) {
        send(["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result])
    }

    private func send(_ obj: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        data.append(0x0A)
        out.write(data)
    }
}
