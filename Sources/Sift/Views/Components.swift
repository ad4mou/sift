import SwiftUI

/// A round avatar with the sender's initials, coloured per sender.
struct Avatar: View {
    let name: String
    let address: String
    var size: CGFloat = 32

    var body: some View {
        // Stable across launches (Swift's hashValue is randomized per run).
        let hash = address.lowercased().utf8.reduce(UInt32(5381)) { ($0 &<< 5) &+ $0 &+ UInt32($1) }
        let hue = Double(hash % 360) / 360
        let base = Color(hue: hue, saturation: 0.55, brightness: 0.85)
        Circle()
            .fill(LinearGradient(colors: [base, base.opacity(0.65)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(Text(initials).font(.system(size: size * 0.4, weight: .semibold, design: .rounded)).foregroundStyle(.white))
            .frame(width: size, height: size)
    }

    private var initials: String {
        let source = name.isEmpty ? address : name
        let words = source.split { !$0.isLetter && !$0.isNumber }.prefix(2)
        let s = words.compactMap(\.first).map { String($0).uppercased() }.joined()
        return s.isEmpty ? "?" : s
    }
}

/// One message in a list (window or panel).
struct MessageRow: View {
    let model: AppModel
    let message: MailMessage
    var selected = false
    var showCategory = true

    var body: some View {
        let d = model.decision(message)
        let compact = model.settings.theme.density == .compact
        HStack(alignment: .top, spacing: 10) {
            Avatar(name: message.senderName, address: message.senderAddress, size: compact ? 26 : 32)
                .overlay(alignment: .topLeading) {
                    if !message.read {
                        Circle().fill(model.palette.accentColor).frame(width: 9, height: 9)
                            .overlay(Circle().stroke(.black.opacity(0.4), lineWidth: 1))
                            .offset(x: -3, y: -2)
                    }
                }
            VStack(alignment: .leading, spacing: compact ? 1 : 2) {
                HStack(spacing: 5) {
                    Text(message.displaySender)
                        .font(.system(size: 13, weight: message.read ? .medium : .bold))
                        .lineLimit(1)
                    let size = model.threadSize(message)
                    if size > 1 {
                        Text("\(size)").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.white.opacity(0.1), in: Capsule())
                    }
                    if message.youReplied {
                        Image(systemName: "arrowshape.turn.up.left.fill").font(.system(size: 9)).foregroundStyle(.secondary)
                            .help("You replied in this conversation")
                    }
                    if d?.important == true {
                        Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow)
                    }
                    if showCategory, let d { CategoryIcon(category: d.category) }
                    Spacer(minLength: 4)
                    if message.flagged { Image(systemName: "flag.fill").foregroundStyle(.orange).font(.caption2) }
                    Text(shortDate(message.date)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Text(message.subject.isEmpty ? "(no subject)" : message.subject)
                    .font(.system(size: 12.5, weight: message.read ? .regular : .semibold))
                    .lineLimit(1)
                    .foregroundStyle(.primary.opacity(message.read ? 0.8 : 1))
                if !compact {
                    let line = (d?.summary).flatMap { $0.isEmpty ? nil : $0 } ?? message.summary
                    if !line.isEmpty {
                        Text(line).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, compact ? 5 : 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? model.palette.accentTint.opacity(0.28) : .clear)
        )
        .contentShape(Rectangle())
    }
}

func shortDate(_ date: Date) -> String {
    let cal = Calendar.current
    if cal.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
    if cal.isDateInYesterday(date) { return "Yesterday" }
    if let days = cal.dateComponents([.day], from: date, to: Date()).day, days < 7 {
        return date.formatted(.dateTime.weekday(.abbreviated))
    }
    // Within the last ~10 months the month is enough; older mail shows its year.
    if let months = cal.dateComponents([.month], from: date, to: Date()).month, months < 10 {
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
    return date.formatted(.dateTime.day().month(.abbreviated).year(.twoDigits))
}

/// A small coloured category glyph.
struct CategoryIcon: View {
    let category: Category
    var body: some View {
        Image(systemName: category.symbol)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(category.color)
            .help(category.title)
    }
}

/// A rounded square with a coloured glyph (sidebar, headers).
struct IconTile: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 22

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: [color, color.opacity(0.7)], startPoint: .top, endPoint: .bottom))
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white))
            .frame(width: size, height: size)
            .shadow(color: color.opacity(0.35), radius: 3, y: 1)
    }
}

struct CategoryBadge: View {
    let category: Category
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: category.symbol)
            Text(category.shortTitle)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(category.color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(category.color.opacity(0.16), in: Capsule())
    }
}

/// A key cap plus a label, for the shortcut hints.
struct KeyHint: View {
    let key: String
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

extension KeyHint {
    /// The current binding for an action, as a hint.
    init(_ action: ShortcutAction, _ label: String, model: AppModel) {
        self.init(key: model.settings.binding(for: action).combo?.displayString ?? "–", label: label)
    }
}

struct BannerView: View {
    let banner: Banner
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(banner.isError ? .orange : .green)
            Text(banner.text).lineLimit(2)
            if banner.canUndo {
                Button("Undo", action: undo).buttonStyle(.link)
            }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
    }
}

/// Shows the banner at the bottom of a view and hides it after a few seconds.
struct BannerOverlay: ViewModifier {
    let model: AppModel
    var bottom: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let b = model.banner {
                    BannerView(banner: b, undo: model.undo)
                        .padding(.bottom, bottom)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .task(id: b.id) {
                            try? await Task.sleep(for: .seconds(b.seconds))
                            if model.banner?.id == b.id { model.banner = nil }
                        }
                }
            }
            .animation(.easeOut(duration: 0.15), value: model.banner)
    }
}

/// Shown until Sift can read Mail's data.
struct AccessCard: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.shield").font(.system(size: 40)).foregroundStyle(.secondary)
            Text("Let Sift read your mail").font(.title2.bold())
            Text("Sift reads the messages Mail.app already downloaded, so it works with every account you have in Mail. macOS only allows that with **Full Disk Access**.\n\nTurn on Sift in the list, then come back here.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            HStack {
                Button("Open Privacy Settings") { model.openFullDiskAccessSettings() }
                    .buttonStyle(.borderedProminent)
                Button("Try Again") { Task { await model.refresh() } }
            }
            Text("If Sift isn't in the list, click + and pick Sift from Applications.")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .padding(30)
    }
}

/// Status line: syncing, sorting progress, problems.
struct StatusLine: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            switch model.phase {
            case .reading:
                ProgressView().controlSize(.mini)
                Text("Reading Mail…")
            case .sorting(let done, let total):
                ProgressView(value: Double(done), total: Double(max(total, 1))).frame(width: 40)
                Text("Sorting \(total - done)…")
            case .idle:
                if let p = model.claudeProblem {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(p).lineLimit(1).help(p)
                    Button("Retry") { model.retryClaude() }.buttonStyle(.link)
                } else if let t = model.lastSync {
                    Image(systemName: "checkmark.circle")
                    Text("Up to date · \(t.formatted(date: .omitted, time: .shortened))")
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

/// A translucent rounded pane over the animated background.
struct Pane: ViewModifier {
    var radius: CGFloat = 14
    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial.opacity(0.9), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.07)))
    }
}

extension View {
    func pane(radius: CGFloat = 14) -> some View { modifier(Pane(radius: radius)) }
    func banners(_ model: AppModel, bottom: CGFloat = 16) -> some View { modifier(BannerOverlay(model: model, bottom: bottom)) }
}
