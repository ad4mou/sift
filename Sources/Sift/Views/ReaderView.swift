import AppKit
import QuickLookUI
import SwiftUI
import WebKit

/// Renders an email's HTML safely: no JavaScript, no remote content unless you
/// allow it (blocks tracking pixels), links open in your browser.
struct MessageWebView: NSViewRepresentable {
    let html: String
    let allowRemote: Bool
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let view = PassthroughWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.onWidthChange = { [weak view, weak coordinator = context.coordinator] in
            guard let view else { return }
            coordinator?.measure(view)
        }
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.parent = self
        let page = Self.document(html, allowRemote: allowRemote)
        guard context.coordinator.loaded != page else { return }
        context.coordinator.loaded = page
        view.loadHTMLString(page, baseURL: nil)
    }

    /// Wraps the email in a page with a strict Content-Security-Policy.
    static func document(_ html: String, allowRemote: Bool) -> String {
        let img = allowRemote ? "data: https: http:" : "data:"
        let csp = "default-src 'none'; img-src \(img); style-src 'unsafe-inline' \(allowRemote ? "https:" : ""); font-src data: \(allowRemote ? "https:" : ""); media-src 'none'; script-src 'none'"
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <meta name="color-scheme" content="light">
        <style>
          html, body { margin: 0; padding: 0; background: #fff; }
          body { padding: 20px 22px; font: 14px -apple-system, system-ui, sans-serif; color: #1d1d1f; overflow-wrap: anywhere; }
          img { max-width: 100%; height: auto; }
          table { max-width: 100% !important; }
          pre.sift-plain { white-space: pre-wrap; font: 14px -apple-system, system-ui, sans-serif; margin: 0; }
          blockquote { border-left: 3px solid #ccc; margin-left: 0; padding-left: 12px; color: #555; }
        </style></head><body>\(html)</body></html>
        """
    }

    static func plainText(_ text: String) -> String {
        let escaped = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        // Make bare links clickable.
        let linked = escaped.replacingOccurrences(of: #"(https?://[^\s<>"]+)"#, with: "<a href=\"$1\">$1</a>", options: .regularExpression)
        return "<pre class=\"sift-plain\">\(linked)</pre>"
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: MessageWebView
        var loaded: String?
        init(_ parent: MessageWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.navigationType == .linkActivated, let url = action.request.url {
                await MainActor.run { _ = NSWorkspace.shared.open(url) }
                return .cancel
            }
            return action.request.url?.scheme == "about" || action.navigationType == .other ? .allow : .cancel
        }

        /// Slow images hold back `didFinish`: size the text without waiting for them.
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            for delay in [0.1, 0.6, 2] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak webView] in
                    if let webView { self?.measure(webView) }
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { measure(webView) }

        /// Makes the view as tall as its email, so the conversation does all the
        /// vertical scrolling. The body is measured, not the document: the
        /// document is never shorter than the view, so it could only grow.
        func measure(_ webView: WKWebView) {
            // JavaScript is off for the email, but evaluateJavaScript from the app still works.
            webView.evaluateJavaScript("Math.max(document.body.scrollHeight, document.body.offsetHeight)") { [weak self] value, _ in
                guard let self, let h = (value as? NSNumber)?.doubleValue else { return }
                let height = max(CGFloat(h), 60)
                if abs(height - self.parent.height) > 1 { self.parent.height = height }
            }
        }
    }
}

/// A web view that leaves vertical scrolling to the conversation around it.
/// A plain WKWebView swallows every scroll event, even with nothing to scroll.
/// Sideways scrolling stays here, for emails wider than the reader.
final class PassthroughWebView: WKWebView {
    var onWidthChange: (() -> Void)?
    private var sideways = false
    private var axisChosen = false
    private var measuredWidth: CGFloat = 0

    override func scrollWheel(with event: NSEvent) {
        // A trackpad gesture keeps the direction it started with, momentum included.
        let isGesture = !event.phase.isEmpty || !event.momentumPhase.isEmpty
        if !isGesture || event.phase.contains(.began) || event.phase.contains(.mayBegin) { axisChosen = false }
        if !axisChosen {
            let dx = abs(event.scrollingDeltaX), dy = abs(event.scrollingDeltaY)
            sideways = dx > dy
            axisChosen = dx + dy > 0
        }
        if sideways { super.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard newSize.width != measuredWidth else { return }
        measuredWidth = newSize.width
        // Text rewraps a moment after the resize.
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(widthChanged), object: nil)
        perform(#selector(widthChanged), with: nil, afterDelay: 0.15)
    }

    @objc private func widthChanged() { onWidthChange?() }
}

/// A whole conversation: Claude's take on the latest message, then the thread
/// in one of three layouts (Chat, Clean, Original; V switches).
struct ReaderView: View {
    let model: AppModel
    let message: MailMessage
    /// Fills the window, with a back arrow (Esc).
    var maximized = false
    @State private var thread: [MailMessage] = []
    @State private var expanded: Set<Int64> = []
    @State private var bodies: [Int64: LoadedBody] = [:]
    @State private var scrollTarget: Int64?

    var body: some View {
        let d = model.decision(message)
        let style = model.threadStyle
        VStack(spacing: 0) {
            if maximized { backBar }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        header
                        if let d { triageCard(d) }
                        actions
                        Group {
                            switch style {
                            case .chat:
                                ChatThreadView(model: model, thread: thread, bodies: bodies, showOriginal: showOriginal)
                            case .clean:
                                CleanThreadView(model: model, thread: thread, bodies: bodies, showOriginal: showOriginal)
                            case .original:
                                VStack(alignment: .leading, spacing: 12) {
                                    ForEach(thread) { m in
                                        ThreadMessageView(model: model, message: m, expanded: expanded.contains(m.rowID)) {
                                            if expanded.contains(m.rowID) { expanded.remove(m.rowID) } else { expanded.insert(m.rowID) }
                                        }
                                        .id(m.rowID)
                                    }
                                }
                            }
                        }
                        .padding(.top, 6)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(20)
                    .frame(maxWidth: maximized ? 900 : .infinity)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: thread.count) { scrollToStart(proxy) }
                // Bubbles change height once their text loads: land on the newest again.
                .onChange(of: bodies.count) { if bodies.count == thread.count { scrollToStart(proxy) } }
                .onChange(of: style) { scrollToStart(proxy) }
                .onChange(of: model.composer.isOpen(for: thread)) { if model.composer.isOpen(for: thread) { scrollToStart(proxy) } }
                .onChange(of: scrollTarget) {
                    guard let id = scrollTarget else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { withAnimation { proxy.scrollTo(id, anchor: .top) } }
                    scrollTarget = nil
                }
            }
            if model.composer.isOpen(for: thread) {
                ComposerView(model: model)
                    .frame(maxWidth: 860).padding(.horizontal, 16).padding(.bottom, 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                ReplyBar(model: model, message: message)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.composer.isOpen(for: thread))
        // What you just sent joins the conversation once Mail has filed it.
        .task(id: model.composer.sentCount) {
            guard model.composer.sentCount > 0 else { return }
            for delay in [1.0, 3, 8, 15] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                let list = await model.loadThread(message)
                let new = list.filter { m in !thread.contains { $0.rowID == m.rowID } }
                guard !new.isEmpty else { continue }
                await loadBodies(new)
                thread = list
            }
        }
        .task(id: message.rowID) {
            bodies = [:]
            let list = await model.loadThread(message)
            expanded = Set(list.filter { !$0.read || $0.rowID == list.last?.rowID }.map(\.rowID))
            thread = list
            model.setRead(model.threadMembers(of: message), true)
            await loadBodies(list)
        }
    }

    /// Where a long thread opens: the newest message (the bottom of the chat,
    /// the top of Clean, the last email in Original).
    private func scrollToStart(_ proxy: ScrollViewProxy) {
        guard thread.count > 2 else { return }
        // Twice: long text finishes laying out a moment after it appears.
        for delay in [0.05, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                switch model.threadStyle {
                case .chat: proxy.scrollTo("end", anchor: .bottom)
                case .clean: break
                case .original: if let last = thread.last { proxy.scrollTo(last.rowID, anchor: .top) }
                }
            }
        }
    }

    private func showOriginal(_ m: MailMessage) {
        expanded.insert(m.rowID)
        model.threadStyle = .original
        scrollTarget = m.rowID
    }

    /// Reads every email of the thread and strips the quoted history, in parallel.
    private func loadBodies(_ list: [MailMessage]) async {
        let model = self.model
        await withTaskGroup(of: (Int64, LoadedBody).self) { group in
            for m in list {
                group.addTask {
                    let full = await model.loadFullMessage(m)
                    let reply = full.map { ReplyText.extract(html: $0.html, text: $0.text) }
                        ?? ReplyText.Result(text: m.summary.isEmpty ? "Mail hasn't downloaded this message yet." : m.summary, full: m.summary)
                    return (m.rowID, LoadedBody(reply: reply, attachments: full?.attachments ?? []))
                }
            }
            for await (id, body) in group {
                guard !Task.isCancelled else { return }
                bodies[id] = body
            }
        }
    }

    private var backBar: some View {
        HStack(spacing: 10) {
            Button { model.back() } label: { PillLabel(title: "Back", symbol: "chevron.left", key: "esc") }
                .buttonStyle(PillButtonStyle())
            Spacer()
            Text("\(model.settings.binding(for: .selectPrevious).combo?.displayString ?? "")\(model.settings.binding(for: .selectNext).combo?.displayString ?? "") previous / next")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background(.white.opacity(0.03))
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.06)).frame(height: 1) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(message.subject.isEmpty ? "(no subject)" : message.subject)
                .font(.title2.weight(.semibold))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text(model.accountName(message.accountID))
                if thread.count > 1 {
                    Text("·")
                    Text("\(thread.count) messages")
                    if thread.contains(where: \.fromMe) { Text("· you replied") }
                }
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func triageCard(_ d: Decision) -> some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(Category.sortable) { c in
                    Button(c.title) { model.setCategory(model.threadMembers(of: message), c) }
                }
            } label: { CategoryBadge(category: d.category) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            Button { model.setImportant(model.threadMembers(of: message), !d.important) } label: {
                Image(systemName: d.important ? "star.fill" : "star").foregroundStyle(d.important ? .yellow : .secondary)
            }
            .buttonStyle(.plain).help(d.important ? "Important: shows on Home while unread (I)" : "Mark important (I)")
            VStack(alignment: .leading, spacing: 1) {
                if !d.summary.isEmpty { Text(d.summary).font(.callout.weight(.medium)) }
                Text(d.reason).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if d.notify { Image(systemName: "bell.badge.fill").foregroundStyle(.orange).help("You were notified") }
            Text(d.source.label).font(.caption).foregroundStyle(.tertiary)
        }
        .padding(10)
        .background(d.category.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(d.category.color.opacity(0.18)))
    }

    private func key(_ a: ShortcutAction) -> String? { model.settings.binding(for: a).combo?.displayString }

    /// Buttons and the Chat/Clean/Original switch on one row. As the reader
    /// narrows: key caps go, then the switch's labels, then button labels,
    /// and finally the switch moves to its own row. Nothing ever wraps.
    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            actionRow(.full, pickerCompact: false)
            actionRow(.label, pickerCompact: false)
            actionRow(.label, pickerCompact: true)
            actionRow(.icon, pickerCompact: true)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) { buttons(.icon); Spacer(minLength: 6); moreMenu }
                ThreadStylePicker(model: model, compact: true)
            }
        }
    }

    private func actionRow(_ style: PillLabel.Style, pickerCompact: Bool) -> some View {
        HStack(spacing: 6) {
            buttons(style)
            Spacer(minLength: 12)
            ThreadStylePicker(model: model, compact: pickerCompact)
            moreMenu
        }
    }

    @ViewBuilder
    private func buttons(_ style: PillLabel.Style) -> some View {
        let members = model.threadMembers(of: message)
        Button { model.archive(members) } label: { PillLabel(title: "Archive", symbol: "archivebox", key: key(.archive), style: style) }
            .buttonStyle(PillButtonStyle(prominent: true))
        Button { model.toggleFlag([message]) } label: {
            PillLabel(title: message.flagged ? "Unflag" : "Flag", symbol: message.flagged ? "flag.slash" : "flag", key: key(.toggleFlag), style: style)
        }
        .buttonStyle(PillButtonStyle(tint: message.flagged ? .orange : nil))
        Button { model.toggleRead(members) } label: {
            PillLabel(title: message.read ? "Unread" : "Read", symbol: message.read ? "envelope.badge" : "envelope.open", key: key(.toggleRead), style: style)
        }
        .buttonStyle(PillButtonStyle())
        if model.decision(message)?.category != .unsubscribed && !message.youReplied {
            Button { model.unsubscribe(message) } label: { PillLabel(title: "Unsubscribe", symbol: "hand.raised", key: key(.unsubscribe), style: style) }
                .buttonStyle(PillButtonStyle())
                .help("Their mail goes to Unsubscribed from now on")
        }
    }

    private var moreMenu: some View {
        Menu { MessageMenu(model: model, messages: [message]) } label: {
            Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 26)
                .background(Capsule(style: .continuous).fill(.white.opacity(0.07)))
                .overlay(Capsule(style: .continuous).strokeBorder(.white.opacity(0.1)))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }
}

/// One message inside a conversation: a header line, and when open, the body.
private struct ThreadMessageView: View {
    let model: AppModel
    let message: MailMessage
    let expanded: Bool
    let toggle: () -> Void
    @State private var full: FullMessage?
    @State private var loaded = false
    @State private var allowRemote = false
    @State private var webHeight: CGFloat = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: toggle) {
                HStack(alignment: .top, spacing: 10) {
                    Avatar(name: message.fromMe ? "Me" : message.senderName, address: message.senderAddress, size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(message.fromMe ? "You" : message.displaySender).fontWeight(.semibold)
                            if !message.fromMe && !message.senderName.isEmpty {
                                Text(message.senderAddress).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(message.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        }
                        if expanded, let full {
                            Group {
                                if !full.to.isEmpty { Text("To: \(full.to)") }
                                if !full.cc.isEmpty { Text("Cc: \(full.cc)") }
                            }
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        } else if !expanded {
                            Text(model.decision(message)?.summary.nilIfEmpty ?? message.summary)
                                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                if let full {
                    if !full.attachments.isEmpty { AttachmentsRow(list: full.attachments) }
                    if full.hasRemoteContent && !allowRemote {
                        HStack(spacing: 6) {
                            Image(systemName: "eye.slash")
                            Text("Remote images blocked (they tell the sender you opened it).")
                            Button("Load Images") { allowRemote = true }.buttonStyle(.link)
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    MessageWebView(html: full.html ?? MessageWebView.plainText(full.text), allowRemote: allowRemote, height: $webHeight)
                        .frame(height: webHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                } else if loaded {
                    Text(message.summary.isEmpty ? "Mail hasn't downloaded this message yet." : message.summary)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(20)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(message.fromMe ? 0.07 : 0.04)))
        .task(id: expanded) {
            guard expanded, !loaded else { return }
            full = await model.loadFullMessage(message)
            allowRemote = model.trustsRemoteContent(from: message)
            loaded = true
        }
    }
}

private struct AttachmentsRow: View {
    let list: [Attachment]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(list) { att in
                    Button { AttachmentActions.open(att) } label: {
                        HStack(spacing: 6) {
                            Image(nsImage: AttachmentActions.icon(att)).resizable().frame(width: 20, height: 20)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(att.name).lineLimit(1).font(.callout)
                                if let size = att.size {
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Open") { AttachmentActions.open(att) }
                        Button("Save…") { AttachmentActions.save(att) }
                    }
                }
            }
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

@MainActor
enum AttachmentActions {
    static func icon(_ att: Attachment) -> NSImage {
        NSWorkspace.shared.icon(for: .init(mimeType: att.mimeType) ?? .data)
    }

    /// Writes the attachment to a temp folder and opens it with its default app.
    static func open(_ att: Attachment) {
        guard let url = materialize(att) else { return }
        NSWorkspace.shared.open(url)
    }

    static func save(_ att: Attachment) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = att.name
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let dest = panel.url, let data = att.loadData() else { return }
        try? data.write(to: dest)
    }

    private static func materialize(_ att: Attachment) -> URL? {
        if let url = att.fileURL { return url }
        guard let data = att.data else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Sift/\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(att.name.replacingOccurrences(of: "/", with: "-"))
        return (try? data.write(to: url)) != nil ? url : nil
    }
}
