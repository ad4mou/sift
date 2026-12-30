import Foundation
import Testing
@testable import Sift

private func emlx(_ message: String) -> Data {
    let body = Data(message.utf8)
    return Data("\(body.count)\n".utf8) + body + Data("<?xml version=\"1.0\"?><plist><dict/></plist>".utf8)
}

private func msg(_ from: String = "news@shop.com", subject: String = "Hello") -> MailMessage {
    MailMessage(rowID: 1, accountID: "A", mailboxID: 1, senderAddress: from, senderName: "", subject: subject,
                date: Date(), read: false, flagged: false, summary: "", messageID: "abc@x")
}

@Suite struct EmlxTests {
    @Test func plainTextAndHeaders() {
        let d = Emlx.parse(emlx("""
        From: Prof <prof@uni.edu>\r
        To: me@uni.edu\r
        List-Unsubscribe: <https://x.com/u?id=1>,\r
         <mailto:unsub@x.com>\r
        List-Unsubscribe-Post: List-Unsubscribe=One-Click\r
        Content-Type: text/plain; charset=utf-8\r
        \r
        Your grade   is\r
        16/20.\r
        """))
        #expect(d.headers["to"] == "me@uni.edu")
        #expect(d.headers["list-unsubscribe"] == "<https://x.com/u?id=1>, <mailto:unsub@x.com>")
        #expect(d.body == "Your grade is 16/20.")
        #expect(d.unsubscribe.oneClick?.absoluteString == "https://x.com/u?id=1")
        #expect(d.unsubscribe.mailto?.scheme == "mailto")
    }

    @Test func multipartPrefersPlainAndDecodesQuotedPrintable() {
        let d = Emlx.parse(emlx("""
        Content-Type: multipart/alternative; boundary="b1"

        --b1
        Content-Type: text/html; charset=utf-8

        <p>HTML version</p>
        --b1
        Content-Type: text/plain; charset=iso-8859-1
        Content-Transfer-Encoding: quoted-printable

        R=E9sultat de l'examen =3D 15
        --b1--
        """))
        #expect(d.body == "Résultat de l'examen = 15")
    }

    @Test func htmlOnlyBase64() {
        let html = Data("<html><head><style>p{}</style></head><body><p>Hi&nbsp;there</p><br>bye</body></html>".utf8).base64EncodedString()
        let d = Emlx.parse(emlx("Content-Type: text/html\nContent-Transfer-Encoding: base64\n\n\(html)\n"))
        #expect(d.body == "Hi there bye")
    }

    @Test func noOneClickWithoutPostHeader() {
        let p = UnsubscribePlan(headers: ["list-unsubscribe": "<https://x.com/u>"])
        #expect(p.oneClick == nil)
        #expect(p.web != nil)
    }
}

@Suite struct MailboxTests {
    @Test func parsesMailboxURLs() {
        let inbox = MailboxInfo(rowID: 1, url: "imap://ABC-123/INBOX")
        #expect(inbox?.accountID == "ABC-123")
        #expect(inbox?.isInbox == true)
        let gmail = MailboxInfo(rowID: 2, url: "imap://ABC-123/%5BGmail%5D/All%20Mail")
        #expect(gmail?.path == ["[Gmail]", "All Mail"])
        #expect(gmail?.isInbox == false)
        #expect(MailboxInfo(rowID: 3, url: "ews://XYZ/Inbox")?.isInbox == true)
        #expect(MailboxInfo(rowID: 4, url: "local://local/Drafts") == nil)
    }

    @Test func storedDates() {
        #expect(MailService.date(fromStored: 1_765_000_000).timeIntervalSince1970 == 1_765_000_000)
        #expect(MailService.date(fromStored: 700_000_000).timeIntervalSinceReferenceDate == 700_000_000)
    }
}

@Suite struct RulesTests {
    @Test func senderRuleWins() {
        let rules = [SenderRule(pattern: "@shop.com", category: .noise)]
        let d = Rules.cheapDecision(for: msg(), details: nil, rules: rules, senderHistory: [:])
        #expect(d?.category == .noise)
        #expect(d?.source == .rule)
        #expect(SenderRule(pattern: "@shop.com", category: .info).matches(msg("a@mail.shop.com")))
        #expect(!SenderRule(pattern: "@shop.com", category: .info).matches(msg("a@workshop.com")))
    }

    @Test func learnsOnlyLowPriority() {
        #expect(Rules.cheapDecision(for: msg(), details: nil, rules: [], senderHistory: [.noise: 5])?.source == .learned)
        #expect(Rules.cheapDecision(for: msg(), details: nil, rules: [], senderHistory: [.work: 5]) == nil)
        #expect(Rules.cheapDecision(for: msg(), details: nil, rules: [], senderHistory: [.noise: 2]) == nil)
    }

    @Test func bulkSaleIsPromotion() {
        let details = MessageDetails(headers: ["list-unsubscribe": "<https://x>"], body: "")
        #expect(Rules.cheapDecision(for: msg(subject: "30% off everything"), details: details, rules: [], senderHistory: [:])?.category == .noise)
        // Not bulk → Claude decides.
        #expect(Rules.cheapDecision(for: msg(subject: "30% off everything"), details: nil, rules: [], senderHistory: [:]) == nil)
        #expect(Rules.cheapDecision(for: msg(subject: "Wholesale order"), details: details, rules: [], senderHistory: [:]) == nil)
    }

    @Test func addressedDirectly() {
        #expect(Rules.addressedDirectly(["to": "Me <me@x.com>"], myEmails: ["me@x.com"]) == true)
        #expect(Rules.addressedDirectly(["to": "list@x.com"], myEmails: ["me@x.com"]) == false)
        #expect(Rules.addressedDirectly(["to": "list@x.com"], myEmails: []) == nil)
    }
}

@Suite struct ClaudeTests {
    @Test func parsesStructuredOutput() throws {
        let items = [ClaudeClassifier.Item(key: "k0", account: "A", message: msg(), details: nil, addressedToMe: nil),
                     ClaudeClassifier.Item(key: "k1", account: "A", message: msg(), details: nil, addressedToMe: nil)]
        let json = """
        {"type":"result","is_error":false,"structured_output":{"items":[
          {"n":0,"category":"work","important":true,"notify":true,"summary":"Grade posted","reason":"From professor"},
          {"n":1,"category":"bogus","notify":false,"summary":"","reason":""},
          {"n":7,"category":"updates","notify":false,"summary":"","reason":""}]}}
        """
        let out = try ClaudeClassifier.parse(Data(json.utf8), items: items)
        #expect(out.count == 1)
        #expect(out["k0"]?.category == .work)
        #expect(out["k0"]?.important == true)
        #expect(out["k0"]?.notify == true)
    }

    @Test func reportsErrors() {
        #expect(throws: ClaudeClassifier.ClaudeError.self) {
            try ClaudeClassifier.parse(Data(#"{"is_error":true,"result":"rate limited"}"#.utf8), items: [])
        }
    }

    @Test func promptIncludesInstructionsAndCorrections() {
        let c = ClaudeClassifier(model: "sonnet", instructions: "Grades matter", corrections: [Correction(from: "a@b.c", subject: "Hi", category: .work, was: .noise)], claudePath: nil)
        let s = c.systemPrompt()
        #expect(s.contains("Grades matter"))
        #expect(s.contains("a@b.c"))
        let p = c.prompt(for: [ClaudeClassifier.Item(key: "k", account: "Uni", message: msg(subject: "Exam"), details: MessageDetails(headers: [:], body: "Your exam"), addressedToMe: true)])
        #expect(p.contains("\"preview\":\"Your exam\""))
        #expect(p.contains("\"addressed_to_me\":true"))
    }
}

@Suite struct MiscTests {
    @Test func categoryHistoryEncodesAsObject() throws {
        var s = SiftState()
        s.senderHistory["a@b.c"] = [.noise: 3]
        let data = try JSONEncoder().encode(s)
        #expect(String(decoding: data, as: UTF8.self).contains(#""noise":3"#))
    }

    @Test @MainActor func nextSelection() {
        let list = (1...4).map { i in
            MailMessage(rowID: Int64(i), accountID: "A", mailboxID: 1, senderAddress: "", senderName: "", subject: "",
                        date: Date(), read: true, flagged: false, summary: "", messageID: nil)
        }
        #expect(KeyActions.nextSelection(after: [2], in: list) == 3)
        #expect(KeyActions.nextSelection(after: [4], in: list) == 3)
        #expect(KeyActions.nextSelection(after: [1, 2, 3, 4], in: list) == nil)
    }

    @Test func messageLinks() {
        #expect(MailLinks.url(messageID: "abc+1/2@mail.gmail.com")?.absoluteString == "message://%3Cabc%2B1%2F2@mail.gmail.com%3E")
    }
}

/// Calls the real `claude` CLI. Run with: SIFT_LIVE=1 swift test --filter LiveClaude
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SIFT_LIVE"] == "1"))
struct LiveClaude {
    @Test func classifiesABatch() async throws {
        func m(_ from: String, _ subject: String) -> MailMessage {
            MailMessage(rowID: 1, accountID: "A", mailboxID: 1, senderAddress: from, senderName: "", subject: subject,
                        date: Date(), read: false, flagged: false, summary: "", messageID: nil)
        }
        let items = [
            ClaudeClassifier.Item(key: "grade", account: "University", message: m("noreply@moodle.uni.edu", "Grade released: Algorithms midterm"),
                                  details: MessageDetails(headers: [:], body: "Your grade for Algorithms midterm is 16/20."), addressedToMe: true),
            ClaudeClassifier.Item(key: "promo", account: "Gmail", message: m("deals@shop.com", "Last chance: 40% off"),
                                  details: MessageDetails(headers: ["list-unsubscribe": "<https://x>"], body: "Shop now"), addressedToMe: false),
        ]
        let c = ClaudeClassifier(model: "haiku", instructions: Store.defaultInstructions, corrections: [], claudePath: nil)
        let out = try await c.classify(items)
        print("LIVE:", out)
        #expect(out["grade"]?.important == true)
        #expect(out["grade"]?.notify == true)
        #expect(out["promo"]?.category == .noise)
    }
}

@Suite struct MIMETests {
    @Test func encodedWords() {
        #expect(MIME.decodeEncodedWords("=?utf-8?Q?R=C3=A9sultat_final?=") == "Résultat final")
        #expect(MIME.decodeEncodedWords("=?UTF-8?B?w6l0w6k=?= =?UTF-8?B?IQ==?= ok") == "été! ok")
        #expect(MIME.decodeEncodedWords("plain") == "plain")
        #expect(MIME.decodeRFC2231("utf-8''R%C3%A9sum%C3%A9.pdf") == "Résumé.pdf")
    }

    @Test func htmlWithInlineImageAndAttachment() {
        let png = Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString()
        let pdf = Data("PDFDATA".utf8).base64EncodedString()
        let raw = """
        From: =?utf-8?Q?Prof_Andr=C3=A9?= <a@uni.edu>
        To: me@uni.edu
        Content-Type: multipart/mixed; boundary="outer"

        --outer
        Content-Type: multipart/related; boundary="rel"

        --rel
        Content-Type: text/html; charset=utf-8

        <p>Hi</p><img src="cid:logo123">
        --rel
        Content-Type: image/png
        Content-ID: <logo123>
        Content-Transfer-Encoding: base64

        \(png)
        --rel--
        --outer
        Content-Type: application/pdf; name="grades.pdf"
        Content-Disposition: attachment; filename="grades.pdf"
        Content-Transfer-Encoding: base64

        \(pdf)
        --outer--
        """
        let full = MIME.fullMessage(from: emlx(raw), attachmentsDir: nil)
        #expect(full.from == "Prof André <a@uni.edu>")
        #expect(full.html?.contains("data:image/png;base64,\(png)") == true)
        #expect(full.attachments.map(\.name) == ["grades.pdf"])
        #expect(full.attachments.first?.data == Data("PDFDATA".utf8))
        #expect(full.hasRemoteContent == false)
        #expect(full.text.contains("Hi"))
    }

    @Test func partialAttachmentFromDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("2"), withIntermediateDirectories: true)
        try Data("big".utf8).write(to: dir.appendingPathComponent("2/report.docx"))
        let raw = """
        Content-Type: multipart/mixed; boundary="b"

        --b
        Content-Type: text/plain

        See attached. https://example.com/x
        --b
        Content-Type: application/vnd.openxmlformats-officedocument.wordprocessingml.document; name="report.docx"
        Content-Disposition: attachment; filename="report.docx"
        Content-Transfer-Encoding: base64


        --b--
        """
        let full = MIME.fullMessage(from: emlx(raw), attachmentsDir: dir)
        #expect(full.html == nil)
        #expect(full.text.hasPrefix("See attached."))
        #expect(full.attachments.first?.fileURL?.lastPathComponent == "report.docx")
        #expect(full.attachments.first?.loadData() == Data("big".utf8))
        #expect(MessageWebView.plainText("a <b> https://x.com/y").contains("<a href=\"https://x.com/y\">"))
    }

    @Test func detectsRemoteImages() {
        let full = MIME.fullMessage(from: emlx("Content-Type: text/html\n\n<img src=\"https://track.er/p.gif\">"), attachmentsDir: nil)
        #expect(full.hasRemoteContent)
        #expect(MessageWebView.document("x", allowRemote: false).contains("img-src data:;"))
    }
}


@Suite struct CategoryTests {
    @Test func legacyDecisionsDecodeAndMigrate() throws {
        let json = #"""
        {"decisions":{"mid:a":{"category":"promotions","summary":"","reason":"","notify":false,"source":"claude","decidedAt":"2026-12-16T10:00:00Z"},
                      "mid:b":{"category":"updates","summary":"","reason":"","notify":false,"source":"rule","decidedAt":"2026-12-16T10:00:00Z"}},
         "rules":[{"pattern":"x@y.z","category":"newsletters","archive":true}],
         "corrections":[{"from":"a","subject":"s","category":"action"}],
         "senderHistory":{"a@b.c":{"promotions":3}},
         "notified":[], "firstRunAt":"2026-12-16T10:00:00Z"}
        """#
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        var s = try d.decode(SiftState.self, from: Data(json.utf8))
        #expect(s.decisions["mid:a"]?.category == .noise)
        #expect(s.rules.first?.category == .noise)
        #expect(s.corrections.first?.category == .work)
        #expect(s.senderHistory["a@b.c"]?[.noise] == 3)
        s.migrate()
        #expect(s.decisions.keys.sorted() == ["mid:b"]) // only rule decisions survive
        #expect(s.senderHistory.isEmpty)
        #expect(s.version == SiftState.currentVersion)
    }

    @Test func cheapSecurityAndReplied() {
        var m = msg("no-reply@accounts.google.com", subject: "Your verification code is 123456")
        #expect(Rules.cheapDecision(for: m, details: nil, rules: [], senderHistory: [:])?.category == .security)
        // A sign-in alert is left to Claude (it may be suspicious).
        m = msg("no-reply@accounts.google.com", subject: "New sign-in on Mac")
        #expect(Rules.cheapDecision(for: m, details: nil, rules: [], senderHistory: [:]) == nil)
        // Threads you replied in always go to Claude, even from a "learned" sender.
        m = msg("boss@corp.com", subject: "Re: plan")
        m.youReplied = true
        #expect(Rules.cheapDecision(for: m, details: nil, rules: [], senderHistory: [.info: 9]) == nil)
    }

    @Test func notifyRequiresImportant() throws {
        let items = [ClaudeClassifier.Item(key: "k", account: "A", message: msg(), details: nil, addressedToMe: nil)]
        let json = #"{"structured_output":{"items":[{"n":0,"category":"info","important":false,"notify":true,"summary":"","reason":""}]}}"#
        #expect(try ClaudeClassifier.parse(Data(json.utf8), items: items)["k"]?.notify == false)
        let bad = #"{"structured_output":{"items":[{"n":0,"category":"unsubscribed","important":false,"notify":false,"summary":"","reason":""}]}}"#
        #expect(try ClaudeClassifier.parse(Data(bad.utf8), items: items).isEmpty)
    }

    @Test func mailboxKinds() {
        #expect(MailboxInfo(rowID: 1, url: "imap://A/Sent%20Messages")?.isSent == true)
        #expect(MailboxInfo(rowID: 1, url: "ews://A/Sent%20Items")?.isSent == true)
        #expect(MailboxInfo(rowID: 1, url: "imap://A/%5BGmail%5D/Sent%20Mail")?.isSent == true)
        #expect(MailboxInfo(rowID: 1, url: "imap://A/INBOX")?.isSent == false)
    }
}

@Suite struct ReplyTextTests {
    @Test func cutsOnWroteAndQuotes() {
        let t = "Sounds good, see you then.\n\nOn Mon, 3 Nov 2025 at 10:02, Ann Lee <ann@x.com>\nwrote:\n> Shall we meet at 3?\n> Ann"
        let r = ReplyText.extract(html: nil, text: t)
        #expect(r.text == "Sounds good, see you then.")
        #expect(r.trimmed)
    }

    @Test func cutsFrenchAndOutlookHeader() {
        let fr = "Merci beaucoup !\nAlex\n\nLe lun. 3 nov. 2025 à 10:02, Ann <ann@x.com> a écrit :\n> Bonjour"
        #expect(ReplyText.extract(html: nil, text: fr).text == "Merci beaucoup !\nAlex")
        let ol = "Yes, confirmed.\n\nFrom: Bob Smith <bob@uni.edu>\nSent: Monday, 3 November 2025 10:00\nTo: Alex\nSubject: Re: exam\n\nIs it confirmed?"
        #expect(ReplyText.extract(html: nil, text: ol).text == "Yes, confirmed.")
    }

    @Test func cutsGmailAndAppleHTMLQuotes() {
        let gmail = "<div dir=\"ltr\">Great, thanks!<br>Alex</div><br><div class=\"gmail_quote\"><div>On Mon … wrote:</div><blockquote>old</blockquote></div>"
        #expect(ReplyText.extract(html: gmail, text: "").text == "Great, thanks!\nAlex")
        let apple = "<html><body><div>Ok &amp; done&#33;</div><div><br><blockquote type=\"cite\">old stuff</blockquote></div></body></html>"
        #expect(ReplyText.extract(html: apple, text: "").text == "Ok & done!")
    }

    @Test func dropsSentFromIphoneAndKeepsForwards() {
        #expect(ReplyText.extract(html: nil, text: "See attached\n\nSent from my iPhone").text == "See attached")
        let fwd = "---------- Forwarded message ---------\nFrom: X\nHello"
        #expect(ReplyText.extract(html: nil, text: fwd).forwarded == "Hello")
    }

    @Test func chatRunsGroupSameSender() {
        func msg(_ id: Int64, me: Bool, from: String, at: TimeInterval) -> MailMessage {
            var m = MailMessage(rowID: id, accountID: "A", mailboxID: 1, senderAddress: from, senderName: "", subject: "",
                                date: Date(timeIntervalSince1970: at), read: true, flagged: false, summary: "", messageID: nil)
            m.fromMe = me
            return m
        }
        let a = msg(1, me: true, from: "me@x.com", at: 0)
        let b = msg(2, me: true, from: "me@x.com", at: 600)
        let c = msg(3, me: false, from: "ann@x.com", at: 900)
        #expect(ChatThreadView.sameRun(a, b))
        #expect(!ChatThreadView.sameRun(b, c))
    }
}

@Suite struct ForwardTests {
    @Test func appleForwardShowsInnerReply() {
        let t = "FYI\n\nBegin forwarded message:\n\nFrom: Claire Dubois <c@uni.edu>\nSubject: RE: Résultats\nDate: 24 July 2025\nTo: Alex <a@uni.edu>\n\nBonjour,\nVotre note est publiée.\n\nDe : Alex <a@uni.edu>\nEnvoyé : lundi\nÀ : X\n\nBonjour Madame"
        let r = ReplyText.extract(html: nil, text: t)
        #expect(r.text == "FYI")
        #expect(r.forwardedFrom == "Claire Dubois")
        #expect(r.forwarded == "Bonjour,\nVotre note est publiée.")
    }
}

@Suite struct SearchParserTests {
    @Test func operatorsAndPhrases() {
        let q = SearchParser.parse("from:claire \"exam results\" is:unread exam")
        #expect(q.from == "claire")
        #expect(q.terms == ["exam results", "exam"])
        #expect(q.unread == true)
        #expect(SearchParser.parse("in:sent to:bob").sentOnly)
        #expect(SearchParser.parse("in:sent to:bob").to == "bob")
    }

    @Test func questionsGoToTheAssistant() {
        #expect(SearchParser.looksLikeQuestion("when is my exam?"))
        #expect(SearchParser.looksLikeQuestion("what was my exam ranking"))
        #expect(!SearchParser.looksLikeQuestion("claire"))
        #expect(!SearchParser.looksLikeQuestion("is:unread"))
    }

    @Test func personNamesMergeRegardlessOfOrder() {
        #expect(MailService.normalizedName("Alex Kim") == MailService.normalizedName("KIM Alex"))
        #expect(MailService.normalizedName("Dubois Clàire") == MailService.normalizedName("claire dubois"))
    }
}

@Suite struct AccentTests {
    @Test func everyAccentIsReadableInBothModes() {
        let all = AccentSwatches.all + ThemePreset.all.map(\.accent.hex)
        for hex in all {
            let c = RGB(hex: hex)
            let light = c.forLightBackground, dark = c.forDarkBackground
            print("accent \(hex) → light \(light.hex)  dark \(dark.hex)")
            #expect(light.contrast(with: RGB(0.97, 0.97, 0.97)) >= 3.5, "\(hex) on light")
            #expect(dark.contrast(with: RGB(0.08, 0.08, 0.09)) >= 4.5, "\(hex) on dark")
        }
    }
}

@Suite struct VerificationCodeTests {
    @Test func digits() {
        #expect(VerificationCode.find(subject: "Your verification code", body: "Hi! Your code is 482913. It expires in 10 minutes.") == "482913")
    }
    @Test func spaced() {
        #expect(VerificationCode.find(subject: "Sign in", body: "Use code 482 913 to sign in") == "482 913")
    }
    @Test func google() {
        #expect(VerificationCode.find(subject: "G-482913 is your Google verification code", body: "") == "G-482913")
    }
    @Test func french() {
        #expect(VerificationCode.find(subject: "Code de vérification", body: "Votre code : 7391. Valable 5 minutes.") == "7391")
    }
    @Test func ignoresYearsAndPrices() {
        #expect(VerificationCode.find(subject: "Your code", body: "Order 19.99€ for 2026.\nYour code is 55817\n© 2026 Acme") == "55817")
    }
    @Test func noKeywordNoCode() {
        #expect(VerificationCode.find(subject: "Invoice 123456", body: "Thanks for your payment") == nil)
    }
    @Test func alnum() {
        #expect(VerificationCode.find(subject: "Your one-time passcode", body: "Enter X7K2PQ to continue") == "X7K2PQ")
    }
    @Test func ignoresFooterAddress() {
        let body = "Verify your email\nClick the button below to verify your email address.\nVerify email\n\nAcme Corp, 100 Main Street, Springfield, NY 10016"
        #expect(VerificationCode.find(subject: "Verify your email for Acme", body: body) == nil)
    }
    @Test func farFromKeyword() {
        let body = "Your sign-in code is below.\n" + String(repeating: "Lorem ipsum dolor sit amet. ", count: 10) + "Order 58213 shipped"
        #expect(VerificationCode.find(subject: "Welcome", body: body) == nil)
    }
}

@Suite struct ComposeTests {
    private let mine: Set<String> = ["alex@uni.edu", "alex@home.com"]

    @Test func parsesHeaders() {
        let r = Recipient.parse(#""Lee, Ann" <ann@x.com>, bob@y.com; Zoé <zoe@z.fr>, undisclosed-recipients:;"#)
        #expect(r.map(\.address) == ["ann@x.com", "bob@y.com", "zoe@z.fr"])
        #expect(r.map(\.name) == ["Lee, Ann", "", "Zoé"])
    }

    @Test func replyGoesToSender() {
        let r = Draft.replyRecipients(from: Recipient(address: "ann@x.com"), replyTo: "", to: "alex@uni.edu, bob@y.com", cc: "zoe@z.fr", fromMe: false, all: false, mine: mine)
        #expect(r.to.map(\.address) == ["ann@x.com"] && r.cc.isEmpty)
    }

    @Test func replyAllLeavesMeOut() {
        let r = Draft.replyRecipients(from: Recipient(address: "ann@x.com"), replyTo: "", to: "Alex@uni.edu, bob@y.com", cc: "zoe@z.fr, ann@x.com, alex@home.com", fromMe: false, all: true, mine: mine)
        #expect(r.to.map(\.address) == ["ann@x.com", "bob@y.com"])
        #expect(r.cc.map(\.address) == ["zoe@z.fr"])
    }

    @Test func replyToHeaderWins() {
        let r = Draft.replyRecipients(from: Recipient(address: "no-reply@x.com"), replyTo: "Help <help@x.com>", to: "alex@uni.edu", cc: "", fromMe: false, all: false, mine: mine)
        #expect(r.to.map(\.address) == ["help@x.com"])
    }

    @Test func answeringMyselfWritesToThem() {
        let r = Draft.replyRecipients(from: Recipient(address: "alex@uni.edu"), replyTo: "", to: "ann@x.com", cc: "", fromMe: true, all: false, mine: mine)
        #expect(r.to.map(\.address) == ["ann@x.com"])
    }

    @Test func subjects() {
        #expect(Draft.subject("Lunch", .reply) == "Re: Lunch")
        #expect(Draft.subject("RE: Lunch", .replyAll) == "RE: Lunch")
        #expect(Draft.subject("Re: Lunch", .forward) == "Fwd: Re: Lunch")
        #expect(Draft.subject("TR: Lunch", .forward) == "TR: Lunch")
    }

    @Test func htmlEscapesMineAndKeepsTheirs() {
        var d = Draft(kind: .forward, from: Recipient(address: "alex@uni.edu"), accountID: "A", text: "a < b\nhttps://x.com/y.")
        d.source = .init(rowID: 1, mailboxID: 1, accountID: "A", conversationID: 0, from: Recipient(name: "Ann", address: "ann@x.com"), to: "alex@uni.edu", subject: "Hi", date: Date())
        let full = FullMessage(from: "", to: "", cc: "", replyTo: "", date: "", html: "<html><head><style>p{color:red}</style><title>T</title></head><body class=x><p>Hey</p></body></html>", text: "", attachments: [], hasRemoteContent: false)
        let h = d.html(original: full)
        #expect(h.contains("a &lt; b<br><a href=\"https://x.com/y\">https://x.com/y</a>."))
        #expect(h.contains("<style>p{color:red}</style><p>Hey</p>") && !h.contains("<title>"))
        #expect(h.contains("Forwarded message"))
    }

    @Test func scriptQuotesEverything() {
        var d = Draft(kind: .new, from: Recipient(address: "alex@uni.edu"), accountID: "A", to: [Recipient(name: #"A "B" \"#, address: "ann@x.com")])
        d.subject = "Hi\" & (do shell script \"x\") & \"\nBcc"
        let s = MailSender.script(d, page: URL(fileURLWithPath: "/tmp/a.html"), files: [], bytes: 0, mailboxPath: [])
        #expect(s.contains(#"set subject of d to "Hi\" & (do shell script \"x\") & \" Bcc""#))
        #expect(s.contains(#"name:"A \"B\" \\""#))
    }
}
