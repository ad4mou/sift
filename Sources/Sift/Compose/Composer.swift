import Foundation
import Observation

/// The email being written, its saved drafts, and sending with time to undo.
@MainActor
@Observable
final class Composer {
    /// What's open. Only one at a time; the others wait as drafts.
    var draft: Draft? {
        didSet { if draft != oldValue { save() } }
    }
    /// The original of `draft`, for quoting and for a forward's attachments.
    private(set) var original: FullMessage?
    private(set) var focusRequest = 0
    /// Goes up after each email sent, so an open conversation reloads.
    private(set) var sentCount = 0
    /// Waiting to be sent; ⌘Z takes it back.
    private(set) var sending: Draft?

    static let undoSeconds = 6.0

    private var drafts: [String: Draft] = {
        guard let data = try? Data(contentsOf: fileURL) else { return [:] }
        return (try? JSONDecoder().decode([String: Draft].self, from: data)) ?? [:]
    }()
    private var timer: Task<Void, Never>?
    private var delivering = false
    /// App quit waits for this.
    var onIdle: (() -> Void)?
    var isBusy: Bool { sending != nil || delivering }

    nonisolated static var fileURL: URL { Store.directory.appendingPathComponent("drafts.json") }

    func isOpen(for thread: [MailMessage]) -> Bool {
        guard let s = draft?.source else { return false }
        return thread.contains { $0.rowID == s.rowID || ($0.conversationID != 0 && $0.conversationID == s.conversationID) }
    }

    /// Opens a draft, or the one you left for the same email.
    func open(_ new: Draft, original: FullMessage?) {
        close()
        self.original = original
        if var old = drafts[new.key], old.hasContent {
            // Same text, but you may have picked Forward instead of Reply this time.
            if old.kind != new.kind { old.kind = new.kind; old.to = new.to; old.cc = new.cc; old.subject = new.subject; old.source = new.source }
            draft = old
        } else {
            draft = new
        }
        focusRequest += 1
    }

    /// Closes the box and keeps what you wrote.
    func close() {
        guard let d = draft else { return }
        drafts[d.key] = d.hasContent ? d : nil
        draft = nil
        original = nil
    }

    func discard() {
        guard let d = draft else { return }
        draft = nil
        original = nil
        drafts[d.key] = nil
        save()
    }

    private func save() {
        if let d = draft { drafts[d.key] = d.hasContent ? d : nil }
        guard let data = try? JSONEncoder().encode(drafts) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }

    // MARK: Sending

    /// Sends after a few seconds. `deliver` does the work; the text stays saved until it succeeds.
    func send(deliver: @escaping (Draft, FullMessage?) async -> Bool) {
        guard let d = draft, !isBusy else { return }
        let full = original
        close()
        drafts[d.key] = d
        save()
        sending = d
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.undoSeconds))
            guard !Task.isCancelled, let self else { return }
            sending = nil
            delivering = true
            let ok = await deliver(d, full)
            delivering = false
            if ok {
                // Unless you've started another one for the same conversation.
                if drafts[d.key] == d { drafts[d.key] = nil }
                save()
                sentCount += 1
            }
            onIdle?()
        }
        undoOriginal = full
    }

    @ObservationIgnored private var undoOriginal: FullMessage?

    /// Takes back an email that hasn't left yet. Returns false if there's none.
    func undoSend() -> Bool {
        guard let d = sending else { return false }
        timer?.cancel()
        sending = nil
        open(d, original: undoOriginal)
        onIdle?()
        return true
    }
}
