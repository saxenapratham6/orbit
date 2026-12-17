<img src="Resources/logo.png" width="96" alt="Orbit logo">

# Orbit

A floating mini-player-style widget for macOS with four tools in one bubble: file conversion, a hardware-backed key vault, AI reminders from your notifications, and job-application autofill. Native Swift, no dependencies beyond ffmpeg (only needed for audio and video).

![Orbit tour: the bubble opens a tray with Files, Vault, Reminders and Jobs](docs/assets/orbit-tour.gif)

*An animated walkthrough of the four tabs, drawn from what each feature does. Sample data, not a screen recording.*

| Tool | In one line |
|---|---|
| [Files](#files) | Drop a file to shrink it under a size, convert it, zip it or extract it. The original is never touched. |
| [Vault](#vault) | API keys sealed with AES-256-GCM, unlocked with Touch ID through the Secure Enclave, with a post-quantum key layer. The AI code can't reach it. |
| [Reminders](#reminders) | Claude (or local Ollama) reads Calendar, Messages, notifications, Gmail and Canvas, keeps what's actionable and files it in Apple Reminders. |
| [Jobs](#jobs) | A browser extension that fills applications from your resume, your saved answers and AI drafts, asks you for anything personal, and never clicks Submit. |

## Using it

- It sits as a small **bubble**. Hover it and a tray slides out with Files, Vault, Reminders and Settings; click the bubble to open the full panel.
- **⌥⌘O** shows or hides the widget. **⌥⌘E** opens or closes the full panel.
- The menu-bar icon opens a panel with quick actions: hide or show the widget, switch between bubble and pill, reset its position, sync, lock the vault, and quit. Right-clicking the widget gives the same menu.
- Drag it anywhere. The tray opens toward the middle of the screen.
- The full panel shrinks to fit each tab. Drag the corner grip to resize it; it never grows past the size you set.
- Drop files on it to open the file tools.

## Install

```bash
./build.sh --install
```

This builds, signs with the hardened runtime, copies to /Applications and launches it.
If your Keychain has an Apple Development certificate, the build signs with it, so macOS permissions
(Full Disk Access, Reminders, Keychain items) survive rebuilds. Without one it falls back to an ad-hoc
signature, and those permissions reset on every build. Set `ORBIT_SIGN_IDENTITY` to pick a specific certificate.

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

**Encryption**
- Every secret is encrypted with **AES-256-GCM** under a random 256-bit master key. Names are encrypted too.
  Each secret is sealed on its own and bound to its entry ID, so only the key you ask for is ever decrypted,
  entries can't be swapped, and any modified byte fails authentication.
- The master key is wrapped by a key derived with **HKDF-SHA512** from secrets that are all required:
  1. **P-256 ECDH** with a Secure Enclave key (classical)
  2. **ML-KEM-768** decapsulation with a second Secure Enclave key (post-quantum, NIST FIPS 203)
  3. your passphrase through **PBKDF2-HMAC-SHA512 × 2,000,000**, if you set one

  An attacker would have to break *both* key exchanges, so a future quantum computer breaking P-256 isn't enough.
  Both keys are generated inside the Secure Enclave, can't be exported, and need Touch ID or your Mac password
  (or Touch ID only, if you choose that) for every use. Copied to another Mac, the vault files are useless.
- Vaults made before this upgrade gain the post-quantum layer automatically the next time you unlock them.
  It's the same master key and the same secrets, re-wrapped.

**Keeping the AI away from it**
- All AI code lives in a separate Swift module (`Sources/OrbitAI`) that depends on nothing else in Orbit.
  The compiler won't let it reference the vault's types, files or keys, and a test checks this.
- The only things it's given are notification items, your model choice, and the Anthropic API key.
  The API key is kept in your login Keychain, separate from the vault.
- Before anything leaves your Mac, a redactor strips anything that looks like a credential: API keys
  (OpenAI, Anthropic, GitHub, Slack, AWS, Google), JWTs, private keys, card numbers, one-time codes,
  and "password: …" lines. The model's reply is scrubbed too.
- The model has no tools. Its reply is decoded into plain text fields and can only ever become a reminder,
  so a malicious email telling it to "read the vault" has nothing to act with.

**Other protections**
- **Strict mode** is on by default: Touch ID for every copy or reveal, and the master key isn't kept in memory.
- It auto-locks after idle time, on sleep, on screen lock, and on user switch.
- Copied secrets stay off Universal Clipboard, are marked concealed so clipboard managers skip them, and clear after 30 seconds.
- While the vault is on screen, the window is excluded from screenshots and screen sharing, and Secure Input
  is on so keyloggers using event taps can't read keystrokes.
- Debugger attachment is denied, core dumps are disabled, it refuses to unlock if `DYLD_*` injection is detected,
  and the hardened runtime blocks code injection. Files are mode 0600 in a 0700 folder.
- `orbit get NAME` prints a key in Terminal and asks for Touch ID each time.
  To install it: `sudo ln -sf /Applications/Orbit.app/Contents/MacOS/Orbit /usr/local/bin/orbit`

**Backups:** export one from Settings › Vault. Because the vault is tied to this Mac's Secure Enclave, a backup is the only way back
if the Mac dies. Backups use a recovery passphrase of 16+ characters with PBKDF2-HMAC-SHA512 × 2,000,000 and AES-256-GCM.
Backups whose key-derivation settings were weakened are refused.

**Tests:** `./test-vault.sh` runs 36 checks against real Secure Enclave keys: tampering, downgrade attempts, foreign keys,
v1 upgrade, and backups. `swift test` covers the redactor and the AI module's isolation.

**What no local app can protect against:** malware already running as root, or as you with Accessibility rights,
*while the vault is unlocked* and you approve a prompt.

## Jobs

A personal take on application autofill tools like Simplify, written from scratch.

**Setup**
1. Open the **Jobs** tab and add your resume (PDF, Word or text). Orbit sends the text to your AI once to build a structured
   profile, and keeps the original file to upload on applications.
2. In Chrome, Brave, Edge or Arc: open the extensions page, turn on Developer mode, and drag the
   **Orbit Browser Extension** folder onto it (the Jobs tab has buttons for both).
3. On an application page Orbit asks **"Autofill this application?"** (bottom right). The widget on your desktop asks
   too: the bubble gets a lime dot and an **Autofill** callout (the pill and the Jobs tab show it as well); clicking it
   brings the browser tab forward and fills it. **Not now** dismisses it for that page; **Don't ask on this site**
   silences that site (the Jobs tab's Applied section lists silenced sites so you can turn them back on). The small
   **Orbit autofill** button stays on the page either way, and the toolbar button works on any other site.
   The widget only learns the page's address, company and title, never what's in the form.

**How a field gets its answer**, in order:
1. **Profile rules:** short factual labels (name, email, phone, links, address, location, school, degree, GPA, current role).
   Repeated education and work blocks get your first, second, … entry, including split month/year date fields.
2. **Your saved answers:** the same or nearly the same question you've answered before.
3. **AI:** for what's left. It gets your full resume text, facts you wrote in **About you**, your saved answers,
   your past written answers (to learn your voice), facts calculated from your resume (years of experience,
   whether you're a student), the full job description, and each field's format hints. It infers what your
   resume settles, drafts written answers tied to the actual job, and is told to *ask* instead of guess for
   personal facts it can't know: work authorization, sponsorship, demographics, salary, start date.
4. **You:** unanswered questions appear in the in-page panel, required ones first, with the form's own choices as
   buttons or a list and Orbit's best guess preselected. Pick one and Orbit fills the field and remembers it.

Steps 1 and 2 fill instantly; the AI step then runs with short questions and written answers as separate requests at the same time.

After filling, Orbit re-reads every field and only marks it green if the value really stuck; fields that appear because
of an earlier answer ("If yes, which visa?") are filled in a second pass.

Filled fields are outlined green, AI drafts yellow, and fields that need you orange.

**Learning from you:** after Orbit fills a page, anything you type, pick or click yourself is remembered within a couple
of seconds: answers it didn't know, and corrections to ones it got wrong (a corrected phone or email also updates your
profile). The panel says what it learned, with **Undo**. Orbit tells your edits apart from its own because the browser
marks real clicks and typing as trusted. Entries of education/work blocks are resume data and aren't saved as answers.
Everything on the page is also remembered when you submit (never passwords, SSNs or card numbers). It **never clicks Submit**, never fills
password fields, and leaves consent checkboxes for you. Submitted applications are logged in the Jobs tab.

**How well it's doing:** the Jobs tab's **Applied** section shows how much Orbit filled across every page (filled,
left for you, learned from you), and each logged application shows "Orbit 18/22". If Orbit misses or gets something
wrong, click **Report a miss** in the browser panel, then click the question (or press Esc for the whole form). Orbit
saves the form's layout to *Miss Reports* (questions, field types, choices and page structure, with typed values,
selected options and pressed/checked states stripped) so you can look at it and share it to get the miss fixed.

**Privacy and safety**
- Profile, saved answers, applications and the resume file are AES-256-GCM encrypted on this Mac. The key is in your login
  Keychain, separate from the vault; nothing in the jobs feature can open the vault, and the bridge has no message that reaches it.
- The browser talks to Orbit through Chrome native messaging. Only the Orbit extension's ID may start the bridge.
- Nothing is filled until you click, and only visible fields are filled.
- Your resume and profile are sent to the AI you chose (Claude or local Ollama) to build the profile and draft answers.
  Use Ollama if you want that to stay on your Mac.

**What it can fill:** native inputs, selects, radios, checkboxes, file uploads; react-select style dropdowns (Greenhouse
and many others, including multi-select and search-as-you-type lists that load results from the server, such as schools
and locations); Workday-style button dropdowns; and button-style choices: Yes/No toggles (Ashby), segmented buttons,
option cards and chips. Orbit opens each custom dropdown briefly to read its options, clicks buttons the way a mouse
would, and checks the choice took (pressed/selected state, or the button's look changing). It ignores action buttons
(Submit, Next, Upload, Add another) and cookie banners. It doesn't click "Add another" to create extra education or
work blocks; add those yourself and run Autofill again.

**Common questions:** the Answers section lists the questions nearly every application asks (authorization,
sponsorship, salary, start date, relocation, demographics and more). Answer them once and Orbit maps them onto
each form's wording.

**Tests:** `./test-bridge.sh` (checks over the real bridge protocol) and `swift test` (label rules, option matching, saved answers).

## Reminders

Sources: Calendar, iMessage/SMS, macOS notifications from any app (Slack, WhatsApp, Teams…), Gmail (IMAP with an app password),
and Canvas (API token, exact due dates, no AI needed). The AI is Claude (`claude-opus-5-5`, low effort, structured output) or local Ollama.

New items are batched and the AI decides what's actionable, skipping promos, codes and chatter. It doesn't duplicate open reminders.
Reminders go into your default Reminders list (iCloud, so they show up on your iPhone), with alarms, priority and source notes. Pick a different list in Settings › Reminders; the Reminders tab always shows where they are going.

**Other people can add reminders for you.** Any text or email to you that starts with `remind:` or `#remind` always becomes a reminder.
You can also share the Orbit list from the Reminders app, or use **From someone** in the quick-add box.

Permissions it asks for: Reminders, Calendars, and Full Disk Access for Messages and notifications (Settings has a button for this).
Integration tokens go in the login Keychain (this device only), so syncing works in the background without Touch ID.

## Tests

`./test-replicas.sh` serves local copies of Greenhouse-, Lever-, Ashby- and Workday-style application forms (structure
only, no real company content) against a debug build with a throwaway profile; open the printed URL and it fills
each form and scores every field (needs internet for the react-select widgets). Real company forms are never used for testing.
