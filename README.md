# PocketDesk

[简体中文](README.zh.md) · [العربية](README.ar.md) · [Français](README.fr.md) · [Русский](README.ru.md) · [Español](README.es.md) · [日本語](README.ja.md)

**At a glance:** Use AI coding tools running on your Mac from an Android phone, with a chat-style interface.

**Connections:** Local network or remote access through Tailscale.

**Highlights:**

1. Use Claude Code, Codex, Pi, and DSH from your phone.
2. Switch providers, models, and skills using configurations already managed by CC Switch on the computer.
3. Browse the computer’s files and folders, read documents, and make simple edits.
4. Send files between devices, including a one-tap screenshot of the computer.
5. Read Markdown, Mermaid, PPT, DOCX, formulas, and wide tables in the app.
6. Use preset assistants, favorites, clipboard, and prompt library.
7. Choose a visual theme and set separate avatars for yourself and each AI.

Remote access uses Tailscale. If you use Clash Verge in TUN mode, turn off **Use Tailscale DNS settings** in Tailscale settings to keep DNS traffic within the proxy.

<img src="assets/en/phone-sessions.webp" width="240" alt="Chat list"> <img src="assets/en/phone-chat.webp" width="240" alt="Chat, changes, and approvals"> <img src="assets/en/phone-preset.webp" width="240" alt="Preset assistant">

## 1. How it works

### 1.1 Desktop and phone

AI coding tools run on the computer and read or change files there. The phone sends messages, displays results, and handles approval requests.

- **Desktop service:** Runs in the background. It starts Claude Code, Codex, Pi, or DSH when requested, streams replies, tool calls, and changes to the phone, and provides file access and transfer.
- **Phone app:** Connects to the desktop service over an encrypted connection. Pairing records the computer’s certificate fingerprint, which is checked on later connections.

### 1.2 Remote access

Devices on the same Wi-Fi connect over the local network. When they are on different networks, Tailscale connects them through a private virtual network.

Tailscale assigns devices stable `100.x.x.x` addresses and encrypts traffic with WireGuard. It connects directly when possible and relays encrypted traffic when needed. PocketDesk requires no public IP, router port forwarding, or hosted server.

Install Tailscale on both devices, sign in to the same account, and keep it running.

| Device | Download |
| --- | --- |
| Android phone | [Tailscale for Android](https://github.com/tailscale/tailscale-android) or search for Tailscale in Google Play |
| Mac | [Tailscale for Mac](https://tailscale.com/download/mac) |

You can check connection status under **Me → Remote connection** in the app.

## 2. Screenshots

Screenshots use demo data. Provider names, IP addresses, and computer names are anonymized or replaced. The screenshots use the Claude dark theme.

### 2.1 Chats and sessions

The plus menu creates sessions for installed tools, approval-free sessions, terminals, and preset assistants. It can also resume a computer session, capture the computer screen, or pair a phone.

<img src="assets/en/phone-sessions.webp" width="240" alt="Chat list"> <img src="assets/en/phone-new-menu.webp" width="240" alt="New chat menu"> <img src="assets/en/phone-chat.webp" width="240" alt="Chat, changes, and approvals">

The input panel includes photos, camera, files, prompts, model and provider selection, and Skills. Type a slash to see available commands.

<img src="assets/en/phone-chat-panel.webp" width="240" alt="Chat input panel"> <img src="assets/en/phone-chat-slash.webp" width="240" alt="Slash commands"> <img src="assets/en/phone-diff.webp" width="240" alt="Line-by-line diff">

Each session can have its own name, notifications, model, provider, skills, and working folder.

<img src="assets/en/phone-settings.webp" width="240" alt="Session settings"> <img src="assets/en/phone-provider.webp" width="240" alt="Provider selection"> <img src="assets/en/phone-skills.webp" width="240" alt="Skills">

### 2.2 Contacts and preset assistants

Contacts lists installed AI tools and built-in preset assistants. Choose an Agent, set its parameters, and start chatting. Preset prompts can be edited or restored.

<img src="assets/en/phone-contacts.webp" width="240" alt="Contacts"> <img src="assets/en/phone-preset.webp" width="240" alt="Preset assistant parameters and prompt"> <img src="assets/en/phone-preset-chat.webp" width="240" alt="Preset assistant chat">

### 2.3 Discover

Files, transfers, clipboard, favorites, prompts, and computer screenshots are grouped under **Discover**.

<img src="assets/en/phone-discover.webp" width="240" alt="Discover"> <img src="assets/en/phone-files.webp" width="240" alt="Workspace files"> <img src="assets/en/phone-file-menu.webp" width="240" alt="File actions">

<img src="assets/en/phone-transfer.webp" width="240" alt="Transfers"> <img src="assets/en/phone-clip.webp" width="240" alt="Clipboard"> <img src="assets/en/phone-fav.webp" width="240" alt="Favorites">

<img src="assets/en/phone-prompt.webp" width="240" alt="Prompt library">

### 2.4 Documents

<img src="assets/en/phone-docx.webp" width="240" alt="Word preview"> <img src="assets/en/phone-xlsx.webp" width="240" alt="Excel preview">

<img src="assets/en/phone-md.webp" width="240" alt="Markdown reader"> <img src="assets/en/phone-md-outline.webp" width="240" alt="Markdown outline">

### 2.5 Connections and settings

<img src="assets/en/phone-me.webp" width="240" alt="Me"> <img src="assets/en/phone-computers.webp" width="240" alt="Paired computers"> <img src="assets/en/phone-remote.webp" width="240" alt="Remote connection">

<img src="assets/en/phone-security.webp" width="240" alt="Security settings"> <img src="assets/en/phone-transfer-settings.webp" width="240" alt="Transfer settings"> <img src="assets/en/phone-terminal.webp" width="240" alt="Terminal">

<img src="assets/en/phone-mermaid.webp" width="240" alt="Mermaid diagram in chat">

### 2.6 Appearance and themes

Choose one of eight interface styles under **Me → Appearance**.

<img src="assets/en/phone-appearance.webp" width="240" alt="Appearance styles">

### 2.7 Desktop app

<img src="assets/en/desktop-chat.webp" width="800" alt="Desktop chat">

<img src="assets/en/desktop-mermaid.webp" width="800" alt="Desktop Mermaid diagram">

<img src="assets/en/desktop-new-menu.webp" width="800" alt="Desktop new-chat menu">

The desktop app also includes contacts, preset assistants, and a toolbox with the clipboard, favorites, prompts, and workspace files.

<img src="assets/en/desktop-preset.webp" width="800" alt="Desktop preset assistant">

<img src="assets/en/desktop-clip.webp" width="800" alt="Desktop clipboard">

<img src="assets/en/desktop-fav.webp" width="800" alt="Desktop favorites">

<img src="assets/en/desktop-prompt.webp" width="800" alt="Desktop prompts">

<img src="assets/en/desktop-workspace.webp" width="800" alt="Desktop workspace files">

Use the context menu for workspace files and folders. The terminal runs directly on the computer.

<img src="assets/en/desktop-file-menu.webp" width="800" alt="Desktop file context menu">

<img src="assets/en/desktop-terminal.webp" width="800" alt="Desktop terminal">

### 2.8 Desktop settings

<img src="assets/en/desktop-settings-overview.webp" width="800" alt="Settings overview">

<img src="assets/en/desktop-settings-permissions.webp" width="800" alt="Permissions settings">

<img src="assets/en/desktop-settings-pair.webp" width="800" alt="Pairing settings">

<img src="assets/en/desktop-settings-transfer.webp" width="800" alt="Transfer settings">

<img src="assets/en/desktop-settings-security.webp" width="800" alt="Security settings">

<img src="assets/en/desktop-settings-appearance.webp" width="800" alt="Appearance and themes settings">

## 3. Features

### 3.1 Use several AI coding tools

| Tool | Features |
| --- | --- |
| Claude Code | Chat, approve each action, switch models and providers, use skills, and resume computer sessions |
| Codex | Same session features as Claude Code |
| Pi | Chat, approve commands from the phone, and switch models |
| DSH (DeepSeek Harness) | Chat and switch models |

You can also create approval-free sessions. Claude Code skips confirmations. Codex runs without approvals or its sandbox. Use these sessions when you want the tool to run without step-by-step approval.

### 3.2 Follow work from your phone

- **Approval cards:** Allow or reject file changes and commands, or choose **Always allow in this session**.
- **Changes in this turn:** See changed files and line counts after each turn. Open a file to review line-by-line differences. Changes from commands, scripts, files outside the workspace, and text in Word, PowerPoint, and Excel are included.
- **Notifications:** Receive alerts when approval is needed or a task is done. Opening an alert jumps to the session. If the phone is offline, ntfy or Bark can deliver notifications without code or prompts.

### 3.3 Change models and providers per session

- Choose a model for each session or enter one manually.
- If the computer uses [CC Switch](https://github.com/farion1231/cc-switch), Claude Code and Codex sessions can choose a provider, such as DeepSeek or a gateway. PocketDesk reads the saved CC Switch profile and applies it to that session without changing the computer’s global settings.
- View, enable, or disable installed Claude Code and Codex skills. Selected skills are used with the next message.
- Resume Claude Code and Codex sessions from the computer. New messages from the computer are synced when the phone opens the session.

### 3.4 Browse computer files

- **Workspace:** Add folders to browse, search, upload, create, and edit files from the phone.
- **This computer:** Find files across the computer’s disks.
- **Phone:** Add a phone folder as a workspace that can also be managed from the desktop.

### 3.5 Read documents on your phone

| Format | Viewing |
| --- | --- |
| Markdown | Formatted reading, Mermaid diagrams, horizontally scrollable wide tables, and formulas |
| PowerPoint | Preserves the source layout, fonts, and colors |
| Word and Excel | In-app viewing with headings, tables, images, and worksheets |
| PDF and images | In-app viewing |
| TXT | Book-style reader with chapters, pagination, serif layout, and three page colors |

Code blocks and Mermaid diagrams in chats can be rendered, expanded, zoomed, and saved as images.

Pin files from their viewer or pin folders in the file list. Pinned items appear in the **File Management** group on the chat page. Open a pinned file or enter a pinned folder. Group chats by project or date, sort by last update, and see each chat’s project name and message preview.

A document opens by itself. Select **Ask this document** to open its separate AI chat page, then return to the document. Each document has its own chat history. Create, rename, switch, or delete chats and set a limit of 1–50 turns.

Configure Document AI under **Me → Document AI** on the phone, **Settings → Document AI** on the computer, or the document chat menu. Enter a model manually, or choose a CC Switch profile and confirm before applying it. Supported APIs include Chat Completions, Responses, and Anthropic Messages. With **Connect to model from phone** enabled, the phone sends extracted document text and questions directly to an HTTPS model endpoint. The key stays on the phone and chat history still syncs with the computer. Answers stream as they arrive, and returned reasoning can be expanded separately. Images and scanned documents need extractable text.

### 3.6 Connect to the computer

- **Local network:** Pair by QR code while both devices are on the same Wi-Fi.
- **Tailscale:** Install it on both devices and sign in to the same account. PocketDesk tries the local network first, then Tailscale.
- **Manual address:** Enter the computer’s connection address yourself.

Pairing checks the computer’s certificate fingerprint. The app checks it again on every connection. Fingerprint or face unlock can be enabled in the app.

### 3.7 Transfer files

Send text, images, and files between the phone and computer. Large transfers use parallel chunks and resume after a network interruption or app restart. Received files are organized into date folders.

Choose **Clear transfer history** from the File Transfer Assistant menu to clear chat records on all paired devices. Files already sent or received are kept.

### 3.8 Main tabs

| Tab | Features |
| --- | --- |
| Messages | Chat list and the plus menu for new sessions |
| Contacts | AI tools (Claude Code, Codex, Pi, and DSH) and preset assistants |
| Discover | Files, transfers, clipboard, favorites, prompts, and computer screenshots |
| Me | Computer connection, workspaces, security, appearance, and logs |

### 3.9 Contacts and preset assistants

Preset assistants provide a system prompt that can be used with any Agent. Built-in assistants cover translation, OCR, editing, summarization, code review, and prompt improvement. You can create your own.

- **Choose an Agent:** Select an installed computer Agent before starting a chat.
- **Parameters:** Values are inserted into the preset prompt and sent before your message on each turn.
- **OCR:** Send an image or scan in the chat. The Agent reads it and returns the recognized text.

### 3.10 Favorites, clipboard, and prompts

These items are stored on the computer and shared between the phone and desktop. Changes sync across devices.

- **Favorites:** Save a chat message or add an item manually. Search, pin, and rename items.
- **Clipboard:** Move text, images, and files between devices. Each item can be up to 25 MB. The latest 200 items are kept, while pinned items stay. On desktop, paste an image or drag in a file.
- **Prompts:** Save and organize prompts, then add one to the chat input from the plus menu.

### 3.11 Themes, avatars, and languages

Choose from WeChat, Codex, QQ, Claude, Glacier Glass, Aurora, Neo-Brutalism, and Paper. Each style has light and dark modes. Set a separate avatar for yourself and each AI.

The phone and desktop apps support Simplified Chinese, English, Arabic, French, Russian, Spanish, and Japanese in **Appearance**.

## 4. Install and use

### 4.1 Supported platforms

| Device | Platform |
| --- | --- |
| Phone | Android 8.0 or later |
| Computer | macOS on Intel or Apple silicon. Windows is not currently adapted. |

Install at least one supported AI coding tool on the computer. PocketDesk detects Claude Code, Codex, Pi, and DSH automatically.

### 4.2 Build from source

Install Go and Flutter, then run:

```bash
# macOS desktop app. Output: server/dist/. Add --install to install it in Applications.
scripts/package-mac.sh

# Android APKs split by CPU architecture. Output: app/build/app/outputs/flutter-apk/
scripts/build-apk.sh
```

### 4.3 Pair and start chatting

1. Open PocketDesk on the computer and choose **Pair a phone** to show a QR code.
2. Scan it with the phone app, then choose **Allow** on the computer.

For remote access, install Tailscale on the Mac and phone, then sign in to the same account.

## 5. Notes

If Clash Verge uses TUN mode, turn off **Use Tailscale DNS settings** in Tailscale on the computer.

When enabled, DNS queries and some traffic can bypass Clash and leave the residential proxy, exposing your real network location.

| Device | Action |
| --- | --- |
| Mac | Select the Tailscale menu bar icon and turn off **Use Tailscale DNS settings**. |
| Android phone | If the phone also uses a proxy, turn off **Use Tailscale DNS** in Tailscale settings. |

## 6. Community

[LINUX DO](https://linux.do/) is a community for developers to discuss open-source projects and AI tools. Thanks to its members for their discussions and feedback on open-source tools and Agent workflows.

## 7. License

MIT. See [LICENSE](LICENSE).
