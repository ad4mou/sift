import Foundation

enum Unsubscribe {
    /// RFC 8058 one-click unsubscribe: a single background POST to the URL the
    /// sender put in its `List-Unsubscribe` header. Gmail and Yahoo require bulk
    /// senders to support it, so it works for most legitimate newsletters.
    /// (Mail.app's Unsubscribe usually sends an email instead, which often goes nowhere.)
    static func oneClick(_ plan: UnsubscribePlan) async -> Bool {
        guard !Demo.isOn, let url = plan.oneClick else { return false }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("List-Unsubscribe=One-Click".utf8)
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let code = (resp as? HTTPURLResponse)?.statusCode else { return false }
        return (200..<400).contains(code)
    }
}
