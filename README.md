# PocketDesk

[简体中文](README.zh.md) · [العربية](README.ar.md) · [Français](README.fr.md) · [Русский](README.ru.md) · [Español](README.es.md) · [日本語](README.ja.md)

**Command the AI coding tools on your Mac from your Android phone — as naturally as sending a chat message.**

PocketDesk brings Claude Code, Codex, Pi, DSH, and Antigravity to your phone. Work runs on the computer; you read streaming output, approve actions, review changes, and get notified from anywhere.

It does more than aggregate several agents’ chat windows: it brings the computer’s files, screen, clipboard, and documents into the phone.

<img src="assets/en/phone-chat.webp" width="260" alt="PocketDesk chat on a phone">

## 1. Highlights

1. **Multiple local agents, presented as contacts** — Claude Code, Codex, Pi, DSH, and Antigravity each get an avatar, a chat, pinning, mute, and preset assistants. It is not just several chat windows in one list.
2. **Manage the whole computer’s files from your phone** — browse workspaces and the entire disk, search, upload, edit, move, delete to Trash, and open or reveal files on the computer. It is not limited to sending attachments.
3. **Control the computer from anywhere** — view and operate the live screen with a touchpad, keyboard, and shortcuts; switch windows, search and open apps, and send screenshots to the phone.
4. **A full cross-device toolkit** — favorites, clipboard (text, images, files; 25 MB each, 200 items, pinnable), prompt library, file transfers, and one-tap screenshots, all shared between phone and desktop.
5. **Documents are not just viewable — ask them directly** — Word, Excel, PowerPoint, PDF, images, and scans open in the app, and any document gets its own AI chat; scans go through OCR.
6. **The complete agent workflow** — per-action approvals, line-by-line diffs, queued messages you can edit, interrupt and retry, completion notifications, and resuming sessions started on the computer.
7. **Model, provider, and skills per session** — read the CC Switch profiles already on the computer, with no re-login or API key entry; each session gets its own configuration.
8. **Looks like a daily app, not an ops tool** — eight themes (WeChat, QQ, Codex, Claude, Cursor, IntelliJ IDEA, iOS, GitHub), light and dark, individual avatars for each AI, and seven languages.
9. **Preset assistants work like ready-made contacts** — built-in roles for translation, OCR, polishing, summarization, code review, and prompt improvement can be assigned to any agent, or you can create your own.
10. **Desktop and phone are on par** — not a phone remote plus a desktop web page; both manage sessions, files, documents, favorites, clipboard, and AI settings.

## 2. How it differs

| Typical mobile multi-agent aggregator | PocketDesk |
| --- | --- |
| Several agents’ chat windows in one list | Agents as contacts, with avatars, pinning, mute, and preset assistants |
| Mostly messages and replies, with shallow approvals and diffs | Approvals, line-by-line diffs, queue editing, interrupt and retry, notifications, desktop-session resume |
| Files are attachments; the computer’s folders are invisible | Whole-computer browse, search, upload, edit, move, delete, and Trash |
| The computer only runs agents | Live screen and touchpad, keyboard shortcuts, window switching, app search, screenshots, terminal |
| After a web edit, you open a browser and find it yourself | The app opens the changed page automatically and keeps login state and cache, with fullscreen and source toggle |
| Documents are attachments; asking AI means copy-paste | Per-document AI chat, OCR for scans, Office/PDF/images viewed in place |
| Favorites, clipboard, and prompts are usually absent | All three, shared by phone and desktop; clipboard 25 MB, 200 items, pinnable |
| Developer-tool interface | Eight themes (WeChat, QQ, Claude, and more), AI avatars, seven languages |
| Switching providers needs a new login or API key | Reads CC Switch on the computer and switches model, provider, and skills per session |
| Depends on a cloud relay or a public address | Local-first, LAN QR pairing, Tailscale remote access, no public IP or port forwarding |

## 3. Features

### 3.1 Multiple agents

- Supports Claude Code, Codex, Pi, DSH, and Antigravity, with automatic detection of installed tools.
- Regular sessions and approval-free sessions are both available; let an agent run continuously when you are ready to hand over control.
- Resume a session started on the computer. New messages from the computer are filled in when the phone opens it.

### 3.2 A complete workflow

- **Approvals:** File changes and command executions arrive as cards on the phone. Allow, reject, or always allow for the current session.
- **Changes:** Every turn lists changed files with added and removed line counts. Open one for a line-by-line diff. Files produced by scripts, files outside the workspace, and text changes inside Office documents are included.
- **Notifications:** Get alerts when approval is needed or a task finishes. If the phone is offline, ntfy or Bark can deliver them without code or prompts.
- **Queue:** Keep sending while the previous turn runs; edit, cancel, or force a queued message to the front.
- **Interrupt and retry:** Stop the current task at any time, or retry from a failure.

### 3.3 Model and provider per session

- Choose a model for each session, or enter a model name manually.
- When CC Switch is used on the computer, Claude Code and Codex sessions can switch providers independently, for example to DeepSeek or a gateway. The change applies only to that session.
- View, enable, or disable installed skills; selected skills apply to the next message.

### 3.4 Files and transfers

- **Workspaces:** Add computer folders and browse, search, create, upload, edit, move, and delete to Trash from the phone.
- **This computer:** Browse and search the entire disk, and open or reveal files on the computer.
- **Phone workspace:** Map a phone folder as a workspace that the desktop can also manage.
- **Transfers:** Send text, images, and any file in both directions. Large files use parallel chunks and resume after a network drop or app restart. Received files are organized into date folders.
- **Screenshots:** Capture the computer screen and send it to the phone in one tap.

### 3.5 Remote computer control

- **Screen and touchpad:** View the live computer screen and use single-finger movement, tap for left click, and two-finger right click or scroll.
- **Keyboard and shortcuts:** Type, send key combinations, and copy or paste from the phone.
- **Windows and apps:** Switch windows, switch displays, and search for and open installed apps.
- **Viewing:** Landscape or portrait screen, zoom, and refresh.
- **Terminal:** With the terminal feature enabled, use the computer terminal directly from the phone.

### 3.6 Documents and document AI

| Format | Capabilities |
| --- | --- |
| Markdown | Formatted reading, Mermaid diagrams, formulas, horizontally scrollable wide tables, outline |
| Word / Excel / PowerPoint | In-app viewing that preserves headings, tables, images, worksheets, and source layout |
| PDF / images | In-app viewing; OCR extracts text from scanned PDFs and images |
| TXT | Book-style reader with chapters, pagination, serif layout, and three page colors |

- Code blocks and Mermaid diagrams can be expanded, zoomed, and saved as images.
- Each document has its own chat history. Create, rename, switch, or delete chats, and limit context to 1–50 turns.
- Document AI supports Chat Completions, Responses, and Anthropic Messages. Enter a model manually or choose a CC Switch profile.
- With **Connect to model from phone** enabled, the phone sends extracted text and questions directly to an HTTPS endpoint. The key stays on the phone, and chat history still syncs with the computer.

### 3.7 Automatic frontend preview

- After an agent edits HTML or a frontend project, the server identifies the entry point and starts a preview.
- Both phone and desktop open it inside the app, never in an external browser.
- Previews use a stable address, so login state, localStorage, and page state survive tab switches.
- Fullscreen, exit fullscreen, and rendered/source switching are built in. Resources are fetched again only on an explicit refresh.

### 3.8 Preset assistants and productivity tools

- Built-in assistants cover translation, OCR, polishing, summarization, code review, and prompt improvement. You can also create your own.
- Choose an installed agent on the computer; parameters are inserted into its system prompt.
- **Favorites**, **clipboard**, and **prompt library** live on the computer and are shared by phone and desktop. Clipboard items can hold text, images, or files, up to 25 MB each.
- Pin workspace files or folders to show them in the **File Management** group on the chat page.

### 3.9 Appearance, avatars, and languages

- Eight interface styles: WeChat, Codex, QQ, Claude, Cursor, IntelliJ IDEA, iOS, and GitHub, each with light and dark modes.
- Set a separate avatar for yourself and each AI.
- Phone and desktop support Simplified Chinese, English, Arabic, French, Russian, Spanish, and Japanese.

## 4. How it works

AI coding tools always run on the computer and read or change files there. The phone sends messages, displays results, and handles approvals.

- **Desktop service:** Runs in the background, starts agents on request, streams replies, tool calls, and changes to the phone, and provides file access and transfers.
- **Phone app:** Connects to the desktop service over an encrypted connection. The first QR pairing records the computer’s certificate fingerprint, which is checked on every later connection.
- **Remote access:** The local network is used when both devices share a Wi-Fi. Otherwise Tailscale forms a private mesh network, connecting directly when possible and relaying encrypted traffic when not.

## 5. Install and use

### 5.1 Supported platforms

| Device | Platform |
| --- | --- |
| Phone | Android 8.0 or later |
| Computer | macOS on Intel or Apple silicon. Windows is not currently adapted. |

Install at least one supported AI coding tool on the computer. PocketDesk detects it automatically.

### 5.2 Build from source

Install Go and Flutter, then run:

```bash
# macOS desktop app. Output: server/dist/. Add --install to install it in Applications.
scripts/package-mac.sh

# Android APKs split by CPU architecture. Output: app/build/app/outputs/flutter-apk/
scripts/build-apk.sh
```

### 5.3 Pair and start

1. Open PocketDesk on the computer and choose **Pair a phone** to show a QR code.
2. Scan it with the phone app, then choose **Allow** on the computer.

For remote access, install Tailscale on the Mac and phone and sign in to the same account.

## 6. Notes

If Clash Verge uses TUN mode on the computer, turn off **Use Tailscale DNS settings** in Tailscale.

Otherwise, DNS queries and some traffic can bypass Clash, leave the proxy, and expose your real network location.

| Device | Action |
| --- | --- |
| Mac | Select the Tailscale menu bar icon and turn off **Use Tailscale DNS settings**. |
| Android phone | If the phone also uses a proxy, turn off **Use Tailscale DNS** in Tailscale settings. |

## 7. Community

[LINUX DO](https://linux.do/) is a community for developers to discuss open-source projects and AI tools. Thanks to its members for their discussions and feedback on open-source tools and Agent workflows.

## 8. License

MIT. See [LICENSE](LICENSE).
