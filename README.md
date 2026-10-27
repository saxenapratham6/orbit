# Orbit

A floating mini-player-style widget for macOS with three tools: files, a key vault, and AI reminders.
It's a native Swift app with no dependencies beyond ffmpeg, which is only needed for audio and video.

- It sits as a small **bubble**. Hover it and a tray slides out with Files, Vault, Reminders and Settings; click the bubble to open the full panel.
- **⌥⌘O** shows or hides the widget. **⌥⌘E** opens or closes the full panel.
- The menu-bar icon opens a panel with quick actions: hide or show the widget, switch between bubble and pill, reset its position, sync, lock the vault, and quit. Right-clicking the widget gives the same menu.
- Drag it anywhere. The tray opens toward the middle of the screen.
- Drop files on it to open the file tools.

## Install

```bash
./build.sh --install
```

This builds, signs with the hardened runtime, copies to /Applications and launches it.

## Files

| Action | Works on |
|---|---|
| Zip / Extract | anything; extract handles zip, tar(.gz/.bz2/.xz), 7z, rar, iso… |
| Convert | images ↔ png/jpg/heic/webp/avif/tiff/gif/bmp/ico/pdf · PDF → png/jpg/txt/docx · docs (txt/md/rtf/html/doc/docx/odt) ↔ each other and → pdf · video → mp4/mov/mkv/webm/gif/mp3 · audio ↔ mp3/m4a/wav/flac/ogg/opus |
| Shrink under N MB | images (quality, then resolution) · PDFs (recompress images first; flatten pages only if needed, and it tells you) · video (2-pass bitrate targeting) · audio |

Output always goes next to the original with a new name, so the original is never touched.
Extraction refuses archives with `..` or absolute paths.

The same tools work from Terminal: `orbit zip|extract|convert|shrink …`.

## Vault

- A random 256-bit master key encrypts everything with AES-GCM. That master key is wrapped by a
  **Secure Enclave** P-256 key that is created with `userPresence`, so every unwrap needs Touch ID or
  your Mac password, enforced by the chip itself. The key can't be exported. Copying the vault to another
  Mac gets an attacker nothing.
- There's an optional passphrase that acts as a second factor. Guessing it still needs a Touch ID approval per guess.
- Names are encrypted too. Each secret is sealed separately and bound to its entry ID, so entries can't be swapped,
  and any tampering fails the GCM authentication check.
- **Strict mode** is on by default: Touch ID for every copy or reveal, and the master key isn't kept in memory.
- It auto-locks after idle time, on sleep, on screen lock, and on user switch.
- Copied secrets stay off Universal Clipboard, are marked concealed so clipboard managers skip them, and clear after 30 seconds.
- While the vault is on screen, the window is excluded from screenshots and screen sharing, and Secure Input
  is on so keyloggers using event taps can't read keystrokes.
- Debugger attachment is denied, core dumps are disabled, it refuses to unlock if `DYLD_*` injection is detected,
  and files are mode 0600 in a 0700 folder.
- `orbit get NAME` prints a key in Terminal and asks for Touch ID each time.
  To install it: `sudo ln -sf /Applications/Orbit.app/Contents/MacOS/Orbit /usr/local/bin/orbit`

**Export a backup** (Settings › Vault). The vault is tied to this Mac's Secure Enclave, so if the Mac dies or you wipe it,
the backup is the only way back.

What it can't protect against: malware already running as root, or as you with Accessibility rights, *while the vault
is unlocked* and you approve a prompt. No local app can.

## Reminders

Sources: Calendar, iMessage/SMS, macOS notifications from any app (Slack, WhatsApp, Teams…), Gmail (IMAP with an app password),
and Canvas (API token, exact due dates, no AI needed). The AI is Claude (`claude-opus-5-5`, low effort, structured output) or local Ollama.

New items are batched and the AI decides what's actionable, skipping promos, codes and chatter. It doesn't duplicate open reminders.
Reminders go into a Reminders list called **Orbit**, with alarms, priority and source notes.

**Other people can add reminders for you.** Any text or email to you that starts with `remind:` or `#remind` always becomes a reminder.
You can also share the Orbit list from the Reminders app, or use **From someone** in the quick-add box.

Permissions it asks for: Reminders, Calendars, and Full Disk Access for Messages and notifications (Settings has a button for this).
Integration tokens go in the login Keychain (this device only), so syncing works in the background without Touch ID.
