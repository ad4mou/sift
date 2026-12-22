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
        archive / flag / read ◀── AppleScript ◀─────┘
```

## Install

Needs macOS 15 or later, Mail with your accounts added, and
[Claude Code](https://docs.anthropic.com/en/docs/claude-code) installed and signed in.

```sh
xcode-select --install            # once, if you don't have the Swift tools
git clone https://github.com/ad4mou/sift.git && cd sift
scripts/build-app.sh install      # builds, signs and copies Sift to /Applications
open -a Sift
```

The first time:

1. **Full Disk Access**: System Settings → Privacy & Security → Full Disk Access → turn on Sift.
   Sift reads Mail's local data this way. It never writes to it.
2. **Automation**: allow "Sift wants to control Mail". Used to archive, flag and mark as read.
3. **Notifications** (optional): alerts for important mail and verification codes.

The build script signs with your *Apple Development* certificate if you have one, so macOS
remembers these permissions across rebuilds. To use your own bundle id, put
`BUNDLE_ID=com.yourname.sift` in `scripts/local.env` (ignored by git).

## Use it

- **⌥M from anywhere** opens a Spotlight-style search bar. Before you type it shows fresh
  verification codes (↩ copies), mail that just arrived, and your latest important mail.
  Type to search all mail or ask Claude; ↩ opens the result in Sift.
- **⇧⌥M** shows or hides the Sift window.
- **⌘K** searches every email in every account and folder, any year. Type a name to see a
  person and everything you exchanged, "important" to jump to that list, or a question to
  ask the assistant. Supports `from:` `to:` `is:unread` `is:flagged` `in:sent` `"exact phrase"`.
- **Home** shows only unread important mail as cards. Everything else is filed into
  **Work & People**, **Security**, **Info** and **Noise**.
- **Conversations** read as a chat (oldest first, quotes and signatures stripped), as clean
  cards (newest first), or as the original emails. **V** switches.
- **Assistant (⌘⇧B)**: ask about your mail ("When is my next exam?"). Claude searches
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

Your email content is sent to Claude (Anthropic) for sorting and for assistant questions,
exactly like using Claude Code yourself.

## Files

`~/Library/Application Support/Sift/`: `state.json` (decisions, rules, corrections),
`settings.json`, `instructions.md`.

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
