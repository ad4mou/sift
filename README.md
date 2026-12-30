<p align="center"><img src="design/icon.png" width="128" alt="Sift icon"></p>

# Sift

A fast, keyboard-first Mac email client that sorts every inbox you have with Claude.

Sift doesn't talk to mail servers itself. It reads **Mail.app**'s local store
(kept running hidden in the background as the sync engine) and gives you a modern
UI on top: one place for all your accounts (iCloud, Gmail, Outlook, Exchange…), sorted
by Claude through your **Claude subscription** via the Claude Code CLI (`claude -p`).
No API keys, no IMAP passwords, no server.

```
Mail.app (hidden, syncs) ──▶ local store ──read──▶ Sift ──rules──▶ sorted for free
                                                    │
                                                    └──▶ claude -p ──▶ category · important · summary
  send / archive / flag / read ◀── AppleScript ◀────┘
```

## Install

There's no ready-made download yet, so you build it on your Mac. It takes a minute or two once you have Xcode.

You need macOS 15 or later, [Xcode](https://apps.apple.com/app/xcode/id497799835) (free, a large download; open it once so it
finishes setting up), Mail with your accounts added, and
[Claude Code](https://docs.anthropic.com/en/docs/claude-code) installed and signed in with a Claude subscription.

Paste this into the Terminal app:

```sh
git clone https://github.com/ad4mou/sift.git && cd sift
scripts/build-app.sh install      # builds, signs and copies Sift to /Applications
open -a Sift
```

If it says something about `xcodebuild` or missing macros, run
`sudo xcode-select -s /Applications/Xcode.app` and try again.

The first time:

1. **Full Disk Access**: System Settings → Privacy & Security → Full Disk Access → turn on Sift.
   Sift reads Mail's local data this way. It never writes to it. If Sift isn't in the list, click + and pick it.
2. **Automation**: allow "Sift wants to control Mail". Used to send, archive, flag and mark as read.
3. **Notifications** (optional): alerts for important mail and verification codes.
4. **Settings → Instructions**: tell Claude what matters to you.
5. **Settings → Sorting → Start Sift when I log in**, so mail is sorted before you look at it.

The build script signs with your *Apple Development* certificate if you have one, so macOS
remembers these permissions across rebuilds. Without one (free with any Apple ID, in Xcode →
Settings → Accounts) everything works, but after a rebuild you may have to turn Full Disk
Access off and on again.

**Update**: `git pull && scripts/build-app.sh install`. **Uninstall**: quit Sift, delete it from
Applications, and delete `~/Library/Application Support/Sift`. Your mail stays in Mail.

To use your own bundle id, put
`BUNDLE_ID=com.yourname.sift` in `scripts/local.env` (ignored by git).

## Use it

- **⌥M from anywhere** opens a Spotlight-style search bar. Before you type it shows fresh
  verification codes (↩ copies), mail that just arrived, and your latest important mail.
  Type to search all mail or ask Claude; ↩ opens the result in Sift.
- **⇧⌥M** shows or hides the Sift window.
- The menu bar icon shows your unread count. Hide it in **Settings → Appearance**; Sift keeps running.
- **Write**: ⌘N new email, ⌘R reply, ⇧⌘R reply all, ⇧⌘F forward; ⌘↩ sends, with a few seconds
  to undo (⌘Z). Mail sends it in the background from the right account. Closing keeps a draft.
- **⌘K** searches every email in every account and folder, any year. Type a name to see a
  person and everything you exchanged, "important" to jump to that list, or a question to
  ask the assistant. Supports `from:` `to:` `is:unread` `is:flagged` `in:sent` `"exact phrase"`.
- **Home** shows only unread important mail as cards. Everything else is filed into
  **Work & People**, **Security**, **Info** and **Noise**.
- **Conversations** read as a chat (oldest first, quotes and signatures stripped), as clean
  cards (newest first), or as the original emails. **V** switches.
- **Assistant (⌘⇧B)**: ask about your mail ("When is my next flight?"). Claude searches
  all of it and answers with links, or compiles a list ("every reply to my job applications")
  that opens as a results page.

| Key | Does | Key | Does |
|---|---|---|---|
| ↩ / Esc | open full screen / back | ⌘1 – ⌘8 | Home, Important, All, categories |
| E | archive | ⇧E | archive the whole list |
| R | read / unread | ⇧R | mark the whole list read |
| F | flag | I | important / not |
| 1 – 4 | move to a category (Sift learns) | U | unsubscribe |
| ⌘B | sidebar | ⌘Z | undo |
| ⌥⌘R | check for new mail | ⌘⇧O | open in Mail |

Every shortcut can be changed in Settings → Shortcuts.

**Raycast / Alfred / Shortcuts** can open `sift://panel?q=…`, `sift://search?q=…`,
`sift://ask?q=…`, `sift://window` and `sift://settings`.

## How it sorts

1. **Free first**: your sender rules, senders that always landed in the same bucket,
   bulk mail with sale wording, and verification codes (detected locally in about a second,
   no Claude call).
2. **Claude for the rest**: batches of 25, newest first (sender, subject, header signals and a
   short preview), with your plain-English **instructions** (Settings → Instructions) and your
   recent corrections as examples. Claude returns a category, whether it's important, whether
   to notify you, and a one-line summary.
3. **You correct it**: moving a message teaches Sift; later batches include it as an example.

Mail that was already in your inboxes before you first ran Sift is filed under Info
without asking Claude. Archiving moves mail to the account's Archive (Gmail: All Mail).
Nothing is ever deleted.

## Privacy

Your email content is sent to Claude (Anthropic) for sorting and for assistant questions,
exactly like using Claude Code yourself, and it counts towards your Claude usage limits. Nothing
else leaves your Mac, except emails you send, the one-click unsubscribe request (can be turned
off), and remote images if you load them (blocked by default). No analytics.

## Good to know

- Mail has to stay running (hidden is fine), and sorting happens while your Mac is awake.
- With an attachment, Mail simplifies the formatting of a quoted or forwarded original.
- Archive, flag and read changes reach Mail for messages in your inboxes. For mail found in other
  folders they only show in Sift.
- Sift reads Mail's private database, so a macOS update can break it. Please open an issue.

## Demo mode

`scripts/build-demo.sh install` builds **Sift Demo**, a separate app with an invented mailbox, to
try Sift without giving it your mail or to record your screen. ⌃⌥N makes a new email arrive.
Edit the emails in `demo/emails.json`; every launch starts fresh.

## Files

`~/Library/Application Support/Sift/`: `state.json` (decisions, rules, corrections),
`settings.json`, `instructions.md`, `drafts.json`.

## Develop

```sh
swift build
swift test                                    # unit tests
SIFT_LIVE=1 swift test --filter LiveClaude    # one real claude -p call
log stream --predicate 'subsystem == "app.sift.mail"' --level debug
```

The icon is drawn in code: `swift design/make-icon.swift design/icon.png`.

## License

MIT
