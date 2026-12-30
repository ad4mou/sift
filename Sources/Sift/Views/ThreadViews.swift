import AppKit
import SwiftUI

/// How the reader lays out a conversation.
enum ThreadStyle: String, CaseIterable, Identifiable, Sendable {
    /// Bubbles, oldest first, yours on the right, quotes removed.
    case chat
    /// Clean cards, newest first, quotes removed.
    case clean
    /// Every email as it was sent (HTML), oldest first.
    case original

    var id: String { rawValue }
    var title: String {
        switch self {
        case .chat: "Chat"
        case .clean: "Clean"
        case .original: "Original"
        }
    }
    var symbol: String {
        switch self {
        case .chat: "bubble.left.and.bubble.right"
        case .clean: "text.justify.left"
        case .original: "envelope"
        }
    }
    var next: ThreadStyle {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

/// A message's body, ready for the chat / clean views.
struct LoadedBody: Sendable {
    var reply: ReplyText.Result
    var attachments: [Attachment]
}

// MARK: Chat

/// Oldest first; consecutive messages from the same person are stacked under
/// one name; a date line whenever the day changes.
struct ChatThreadView: View {
    let model: AppModel
    let thread: [MailMessage]
    let bodies: [Int64: LoadedBody]
    let showOriginal: (MailMessage) -> Void
    /// Little room (small window, assistant open): bubbles get all of it.
    @State private var narrow = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(thread.enumerated()), id: \.element.rowID) { i, m in
                let prev = i > 0 ? thread[i - 1] : nil
                let next = i + 1 < thread.count ? thread[i + 1] : nil
                let newDay = prev.map { !Calendar.current.isDate($0.date, inSameDayAs: m.date) } ?? true
                let startsRun = newDay || prev.map { !Self.sameRun($0, m) } ?? true
                let endsRun = next.map { !Self.sameRun(m, $0) || !Calendar.current.isDate(m.date, inSameDayAs: $0.date) } ?? true
                if newDay { DayDivider(date: m.date).padding(.top, i == 0 ? 0 : 14) }
                ChatRow(model: model, message: m, body: bodies[m.rowID], startsRun: startsRun, endsRun: endsRun,
                        narrow: narrow, showOriginal: { showOriginal(m) })
                    .padding(.top, startsRun && !newDay ? 10 : 0)
                    .id(m.rowID)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Bool.self) { $0.size.width < 380 } action: { narrow = $0 }
    }

    /// Same sender, within a few hours: shown as one run of bubbles.
    static func sameRun(_ a: MailMessage, _ b: MailMessage) -> Bool {
        guard senderKey(a) == senderKey(b) else { return false }
        return abs(b.date.timeIntervalSince(a.date)) < 6 * 3600
    }

    static func senderKey(_ m: MailMessage) -> String { m.fromMe ? "me" : m.senderAddress.lowercased() }
}

private struct DayDivider: View {
    let date: Date

    var body: some View {
        HStack(spacing: 10) {
            line
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary).fixedSize()
            line
        }
        .padding(.vertical, 6)
    }

    private var line: some View { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }

    private var label: String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        let sameYear = cal.isDate(date, equalTo: .now, toGranularity: .year)
        return date.formatted(sameYear ? .dateTime.weekday(.wide).day().month(.wide) : .dateTime.day().month(.wide).year())
    }
}

private struct ChatRow: View {
    let model: AppModel
    let message: MailMessage
    let body_: LoadedBody?
    let startsRun: Bool
    let endsRun: Bool
    let narrow: Bool
    let showOriginal: () -> Void

    init(model: AppModel, message: MailMessage, body: LoadedBody?, startsRun: Bool, endsRun: Bool, narrow: Bool, showOriginal: @escaping () -> Void) {
        self.model = model
        self.message = message
        self.body_ = body
        self.startsRun = startsRun
        self.endsRun = endsRun
        self.narrow = narrow
        self.showOriginal = showOriginal
    }

    private let avatarSize: CGFloat = 28

    var body: some View {
        let mine = message.fromMe
        HStack(alignment: .bottom, spacing: 8) {
            if mine {
                Spacer(minLength: narrow ? 14 : 80)
            } else if !narrow {
                // The avatar sits by the last bubble of a run, like Messages.
                if endsRun { Avatar(name: message.senderName, address: message.senderAddress, size: avatarSize) }
                else { Color.clear.frame(width: avatarSize, height: 1) }
            }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                if startsRun && !mine {
                    Text(message.displaySender).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.leading, 12)
                }
                Bubble(model: model, message: message, loaded: body_, mine: mine, showOriginal: showOriginal)
            }
            if !mine { Spacer(minLength: narrow ? 14 : 80) }
        }
    }
}

/// One message's new text in a bubble, with attachments and the time.
private struct Bubble: View {
    let model: AppModel
    let message: MailMessage
    let loaded: LoadedBody?
    let mine: Bool
    let showOriginal: () -> Void
    @State private var showQuoted = false

    var body: some View {
        let accent = model.palette.accentColor
        VStack(alignment: .leading, spacing: 8) {
            MessageText(message: message, loaded: loaded, showQuoted: showQuoted)
            if let atts = loaded?.attachments, !atts.isEmpty { AttachmentChips(list: atts) }
            HStack(spacing: 8) {
                if loaded?.reply.trimmed == true {
                    Button { withAnimation(.snappy) { showQuoted.toggle() } } label: {
                        Image(systemName: "ellipsis").font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(.white.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(showQuoted ? "Hide quoted text" : "Show quoted text")
                }
                Spacer(minLength: 0)
                Text(message.date.formatted(date: .omitted, time: .shortened))
                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 9)
        .frame(maxWidth: 580, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(mine ? AnyShapeStyle(model.palette.accentTint.opacity(0.28)) : AnyShapeStyle(.white.opacity(0.07)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(mine ? model.palette.accentTint.opacity(0.4) : .white.opacity(0.06), lineWidth: 1)
        )
        .overlay(alignment: .topTrailing) {
            if !message.read { Circle().fill(accent).frame(width: 7, height: 7).offset(x: 2, y: -2) }
        }
        .contextMenu {
            Button("Show Original Email") { showOriginal() }
            Button(showQuoted ? "Hide Quoted Text" : "Show Quoted Text") { showQuoted.toggle() }
            Button("Copy Text") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(loaded?.reply.text ?? message.summary, forType: .string)
            }
        }
    }
}

// MARK: Clean

/// Newest first: one card per email, just who, when and what they added.
struct CleanThreadView: View {
    let model: AppModel
    let thread: [MailMessage]
    let bodies: [Int64: LoadedBody]
    let showOriginal: (MailMessage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(thread.reversed()) { m in
                CleanCard(model: model, message: m, loaded: bodies[m.rowID], showOriginal: { showOriginal(m) })
                    .id(m.rowID)
            }
        }
    }
}

private struct CleanCard: View {
    let model: AppModel
    let message: MailMessage
    let loaded: LoadedBody?
    let showOriginal: () -> Void
    @State private var showQuoted = false
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Avatar(name: message.fromMe ? "Me" : message.senderName, address: message.senderAddress, size: 32)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(message.fromMe ? "You" : message.displaySender).fontWeight(.semibold)
                    if !message.read { Circle().fill(model.palette.accentColor).frame(width: 6, height: 6) }
                    Spacer()
                    if hovering {
                        if loaded?.reply.trimmed == true {
                            SmallIconButton(symbol: showQuoted ? "text.quote" : "ellipsis.bubble", help: showQuoted ? "Hide quoted text" : "Show quoted text") {
                                withAnimation(.snappy) { showQuoted.toggle() }
                            }
                        }
                        SmallIconButton(symbol: "envelope", help: "Show original email", action: showOriginal)
                    }
                    Text(relative(message.date)).font(.caption).foregroundStyle(.secondary)
                        .help(message.date.formatted(date: .complete, time: .shortened))
                }
                MessageText(message: message, loaded: loaded, showQuoted: showQuoted)
                if let atts = loaded?.attachments, !atts.isEmpty { AttachmentChips(list: atts) }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(message.fromMe ? 0.07 : 0.045)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.06)))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Show Original Email") { showOriginal() }
            Button(showQuoted ? "Hide Quoted Text" : "Show Quoted Text") { showQuoted.toggle() }
        }
    }

    private func relative(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(date) { return "Yesterday, " + date.formatted(date: .omitted, time: .shortened) }
        let sameYear = cal.isDate(date, equalTo: .now, toGranularity: .year)
        return date.formatted(sameYear ? .dateTime.day().month(.abbreviated).hour().minute() : .dateTime.day().month(.abbreviated).year())
    }
}

// MARK: Shared pieces

/// The new text (or everything, with quotes), selectable, with live links.
private struct MessageText: View {
    let message: MailMessage
    let loaded: LoadedBody?
    let showQuoted: Bool

    var body: some View {
        if let loaded {
            let r = loaded.reply
            VStack(alignment: .leading, spacing: 8) {
                if showQuoted {
                    body(r.full, limit: 40_000)
                } else {
                    if !r.text.isEmpty { body(r.text, limit: 12_000) }
                    if let fwd = r.forwarded {
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 1.5).fill(.secondary.opacity(0.5)).frame(width: 3)
                            VStack(alignment: .leading, spacing: 4) {
                                Label("Forwarded" + (r.forwardedFrom.map { " from \($0)" } ?? ""), systemImage: "arrowshape.turn.up.right.fill")
                                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                body(fwd, limit: 12_000).opacity(0.9)
                            }
                        }
                    }
                }
            }
        } else {
            HStack(spacing: 8) {
                Text(message.summary.isEmpty ? "Loading…" : message.summary).foregroundStyle(.secondary).lineLimit(3)
                ProgressView().controlSize(.small)
            }
            .font(.system(size: 13.5))
        }
    }

    private func body(_ text: String, limit: Int) -> some View {
        Text(Linkify.attributed(String(text.prefix(limit))))
            .font(.system(size: 13.5))
            .lineSpacing(2)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct AttachmentChips: View {
    let list: [Attachment]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(list) { att in
                    Button { AttachmentActions.open(att) } label: {
                        HStack(spacing: 5) {
                            Image(nsImage: AttachmentActions.icon(att)).resizable().frame(width: 16, height: 16)
                            Text(att.name).lineLimit(1).font(.caption)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.black.opacity(0.18), in: Capsule())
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

enum Linkify {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Plain text with URLs and email addresses made clickable.
    static func attributed(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        guard let detector else { return out }
        let ns = text as NSString
        for match in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let url = match.url, let range = Range(match.range, in: text),
                  let lower = AttributedString.Index(range.lowerBound, within: out),
                  let upper = AttributedString.Index(range.upperBound, within: out) else { continue }
            out[lower..<upper].link = url
            out[lower..<upper].underlineStyle = .single
        }
        return out
    }
}

// MARK: Buttons

/// A soft glass pill: icon, label, and the key that does the same thing.
struct PillButtonStyle: ButtonStyle {
    var tint: Color? = nil
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, tint: tint, prominent: prominent)
    }

    private struct PillBody: View {
        let configuration: Configuration
        let tint: Color?
        let prominent: Bool
        @State private var hovering = false

        var body: some View {
            let base = tint ?? .white
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary))
                .padding(.horizontal, 11).padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(base.opacity(configuration.isPressed ? 0.24 : hovering ? 0.16 : prominent ? 0.12 : 0.07))
                )
                .overlay(Capsule(style: .continuous).strokeBorder(base.opacity(hovering ? 0.22 : 0.1), lineWidth: 1))
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.snappy(duration: 0.15), value: hovering)
                .animation(.snappy(duration: 0.1), value: configuration.isPressed)
                .onHover { hovering = $0 }
                .contentShape(Capsule())
        }
    }
}

/// Label for a pill: icon, title, and a faint key cap.
struct PillLabel: View {
    let title: String
    let symbol: String
    var key: String? = nil
    /// How much to show; narrower spaces drop the key cap, then the title.
    var style: Style = .full

    enum Style: CaseIterable { case full, label, icon }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11.5, weight: .semibold)).frame(width: 14)
            if style != .icon { Text(title).lineLimit(1).fixedSize() }
            if style == .full, let key, !key.isEmpty {
                Text(key)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
        }
        .fixedSize()
        .help(style == .icon ? title + (key.map { " (\($0))" } ?? "") : "")
    }
}

/// A round, borderless icon button that lights up on hover.
struct SmallIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .frame(width: 26, height: 26)
                .background(Circle().fill(.white.opacity(hovering ? 0.14 : 0.0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// The Chat / Clean / Original switch.
struct ThreadStylePicker: View {
    let model: AppModel
    var compact = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ThreadStyle.allCases) { style in
                let on = model.threadStyle == style
                Button { withAnimation(.snappy) { model.threadStyle = style } } label: {
                    HStack(spacing: 5) {
                        Image(systemName: style.symbol).font(.system(size: 10.5, weight: .semibold))
                        if !compact { Text(style.title).font(.system(size: 11.5, weight: .medium)).lineLimit(1).fixedSize() }
                    }
                    .padding(.horizontal, 9).padding(.vertical, 4.5)
                    .foregroundStyle(on ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .background(Capsule(style: .continuous).fill(on ? .white.opacity(0.16) : .clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(style.title)
            }
        }
        .fixedSize()
        .padding(2.5)
        .background(Capsule(style: .continuous).fill(.white.opacity(0.06)))
        .overlay(Capsule(style: .continuous).strokeBorder(.white.opacity(0.08)))
        .help("Conversation view (\(model.settings.binding(for: .cycleThreadView).combo?.displayString ?? "V") to switch)")
    }
}
