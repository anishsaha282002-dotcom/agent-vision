# Agent Vision

*A fork of VisionClaude — Glasses Edition. The iPhone app is still called VisionClaude.*

**Talk to Claude through your Meta Ray-Ban glasses. Claude sees what you see and answers in your ear.**

The glasses' camera and mic go to an iPhone app, the iPhone sends them to a live **Claude Code** session on your Mac, and Claude's reply plays back through the glasses' speakers. Because it's your own Claude Code session, Claude has every MCP tool and skill you've set up.

```
Glasses ──Bluetooth──▶ iPhone app ──home Wi-Fi──▶ Claude Code on your Mac
 (camera + mic)        (VisionClaude)              (your tools + skills)
     ▲                                                     │
     └─────────────── spoken reply ◀──────────────────────┘
```

This is a fixed and updated version of [VisionClaude](https://github.com/mrdulasolutions/visionclaude) by [@mrdulasolutions](https://github.com/mrdulasolutions) (MIT). The original no longer builds against Meta's current glasses SDK, so the glasses code was rewritten and a lot of bugs were fixed along the way. Tested end to end on **Ray-Ban Meta Gen 2** (no display).

---

## What's different in this fork

This is a fork of [nathanbolda/visionclaude-glasses](https://github.com/nathanbolda/visionclaude-glasses). On top of it:

**Look and feel**
- **One continuous thread** (iOS 26 Liquid Glass, a plain blur below 26): messages scroll edge to edge under floating controls with a soft system blur and barely any tint. Controls are glass; chat bubbles are solid like iMessage (orange for you, grey for the assistant). Follows the system light and dark setting.
- **Status as animated text** between the bubbles (Thinking, Responding, Listening), and a Siri-style colour glow along the bottom edge that follows your voice while the mic is live. Text follows your iPhone's text size setting.
- **What the assistant did** (tools it used, notes to itself, reasoning) is folded into one line between bubbles; tap to open. Only spoken text is a bubble.
- **Reply to a message**: long-press a bubble, then Reply. The next message quotes it, like iMessage.
- **Scroll back** through earlier conversations: 20 more messages each time you reach the top.
- **Attachments**: the + button takes photos, the camera or any file (up to 10, 25 MB each).
- **Apple voice pickers** (main and backup voice, with preview). Uses a Premium voice for free if you've downloaded one.
- **Choose who speaks** with Settings → Voice & Speech → TTS Provider: iPhone, ElevenLabs or Home Assistant.
- **Your agent's name and wake word** are settings (Settings → Voice & Speech), so anyone can use their own.

**Background voices** (Settings → Background Voices): ignore speech quieter than yours, let the assistant stay silent when speech wasn't for it, Voice Isolation, and learning that tunes these (or set them by hand).

**Notes and Apple apps** (Settings → Notes): quick notes, live meeting notes with no audio kept, calendar prompts, a spoken note after a work call, voice reminders and calendar events, a Daily note in your vault. See [Notes](#notes).

**Reliability and background use**
- Starts the glasses connection at launch, keeps retrying, logs what the glasses report, and can force a fresh registration with Meta AI.
- Takes the microphone back after calls, Siri and alarms, with a watchdog that restarts an idle mic.
- A 25-second conversation window after any reply, so follow-ups don't need the wake word.
- Longer default pause (2 s) before a request is sent, and timing lines in the log.
- Runs in the iOS Simulator (glasses disabled) so the UI can be worked on without hardware.

**Mac side**
- Security hardening (see [Security notes](#security-notes)).
- **Start at login** with launchd and tmux ([`always-on/run-mac.sh`](ClaudeVision/always-on/run-mac.sh)).
- `POST /ask`: send text and get the spoken-style answer back, for Siri Shortcuts or your own apps.

**Beta features** (Settings → Beta, all off by default, one master switch)

On-device speech recognition · quick send · smart pause · quick answers on the phone · brief answers · "one sec" filler · fast first reply · interrupt by talking · lock-screen and AirPods controls · offline alert.

These are experiments: most have not been proven on real glasses yet. What each does and what has been checked is in [docs/BETA-FEATURES.md](docs/BETA-FEATURES.md). Ideas not built are in [docs/OPTIMIZATION-EXPLORATION.md](docs/OPTIMIZATION-EXPLORATION.md).

---

## Providers

Switch who answers, and how hard it thinks, from the + menu next to the message field.

| Provider | How it connects | Fast | Balanced | Deep |
|---|---|---|---|---|
| Claude | the Claude Code session | Haiku, low | Sonnet, medium | Opus, high |
| ChatGPT | Codex CLI, your ChatGPT sign-in | Luna, low | best Sol you have, medium | best Astra you have, high |
| Gemini | Gemini API, your API key | Flash Lite | Flash | Pro |

- **Claude's** choice restarts the glasses session (10 to 30 seconds) and resumes the same conversation. It is always the one session named "AGENT Vision - Claude Session" (its id is kept in `~/.claude/channels/visionclaude/claude-session-id`; delete that file to start over).
- **ChatGPT** keeps one thread, "AGENT Vision - Codex Session", resumed after every restart. It lives in the app's own Codex folder (`~/.claude/channels/visionclaude/codex-home`), not your normal Codex history.
- **ChatGPT** needs [Codex](https://developers.openai.com/codex) installed and `codex login`. Which models you get depends on your plan and Codex version; otherwise Codex's default is used.
- **Gemini** needs a key from [Google AI Studio](https://aistudio.google.com/apikey) in `~/.claude/channels/visionclaude/.env` as `GEMINI_API_KEY=...`. Gemini CLI no longer serves personal accounts, so it isn't used. Google may use free-tier requests to improve its products.
- **Shared awareness:** the server keeps the last conversations and gives whichever provider you switch to what it missed. Put memory files to load in `~/.claude/channels/visionclaude/brains.json`: `{"memoryFiles": ["/path/to/memory.md"]}`.
- **Same limits:** ChatGPT and Gemini may read only what `session/.claude/settings.local.json` lets Claude read. ChatGPT runs sandboxed (no writes, no network); Gemini has only two read-only lookups. Home Assistant and save tools stay with Claude.
- **Your data:** switching to ChatGPT or Gemini sends your request, photos, recent conversations and memory files to OpenAI or Google.

## What's fixed compared with the original VisionClaude

- **Works with Meta's current glasses SDK (Wearables Device Access Toolkit 1.1).** The original targeted pre-1.0 versions whose camera API has since been renamed and restructured.
- **Developer Mode works without registering an app with Meta.** Uses Meta's documented development setup (`MetaAppID` = `0`), so you can test on your own glasses without the Wearables Developer Center.
- **Works with a free Apple ID.** Video streams over Bluetooth Classic, so no paid Apple Developer account is needed. A paid account can switch on Wi-Fi video with one setting, at the glasses' full 720×1280 resolution.
- **No more "Device unavailable" loop.** The app kept reconfiguring the Bluetooth audio while the glasses session started, which made the glasses refuse to connect. Audio is now set up once and allowed to settle first, as Meta's docs require.
- **No race on startup.** The session waits until the SDK has actually found your glasses (the original failed with `noEligibleDevice`).
- **Automatic retries,** clear error messages (firmware update needed, power-cycle the glasses).
- **No launch crash.** The original had the author's computer name hard-coded as the server and force-unwrapped it. The host now starts blank, and pasted values like `http://192.168.1.20:18790/` are cleaned up.
- **Security fixes on the Mac server.** The channel token could be read by any device on your Wi-Fi by faking a `Host: localhost` header. That's fixed, the files endpoint now requires the token, and the iMessage endpoint sanitizes recipients. In this fork the server also rejects requests with an unexpected `Host` header (blocks DNS rebinding), the dashboard's iMessage sender is off unless `VISIONCLAUDE_ENABLE_IMESSAGE=1` and only works from the Mac itself, and Claude can read only the `inbox/` folder (not the token or `.env`).
- **No one else's secrets or settings.** The original repo shipped the author's Claude Code permissions file and MCP config (including a live API key). None of that is here; your own settings live in files git ignores.
- **Works away from home.** An optional Away Host (your Mac's Tailscale name) is used automatically when the home address can't be reached, and the app reconnects when the phone moves between Wi-Fi and cellular.
- **Glasses button and wake word.** Press the glasses' capture button once to talk, double-press to talk *and* show Claude what you're looking at, or say "Hey Claude" (any wake word you choose). Chimes tell you when it's listening, when your request was sent, and when it stopped.
- **Camera only when needed.** The glasses camera stays off until you double-press or say something like "this", "look" or "that lamp", then turns off after 25 seconds. Saves a lot of glasses battery.
- **Works with the phone locked in your pocket.** The mic stays running between requests, because iOS won't let a locked app turn it back on.
- **Home Assistant built in (optional).** Plain commands go straight to Home Assistant in about a tenth of a second; "turn off that lamp" goes to Claude with what the glasses see. Replies can be spoken in any Home Assistant voice.
- **Runs on an always-on server (optional),** so the glasses work with your Mac closed. Templates included.
- **One setup script** that checks your tools, finds your Apple Team ID, generates the Xcode project, sets up Claude Code, and can install the app on your iPhone.

---

## What you need

| | |
|---|---|
| **Mac** | Xcode **26.4 or later** (needs macOS 26.2+). Homebrew. |
| **Claude Code** | Installed and signed in: [claude.com/claude-code](https://claude.com/claude-code) |
| **iPhone** | iOS 17.2+, plus a USB cable that carries data (not charge-only) |
| **Glasses** | Ray-Ban Meta (Gen 1 or Gen 2), Ray-Ban Meta Optics, Oakley Meta HSTN or Vanguard, or Meta Ray-Ban Display. Glasses firmware **V130+**, Meta AI app **V292+** (Meta's minimums for SDK 1.1). The upstream author tested Gen 2; this fork has also been run with Meta's Adventurer glasses (connection, buttons and voice). |
| **Apple ID** | A free one works. See [Free vs paid Apple account](#free-vs-paid-apple-account). |

`setup.sh` installs Bun and XcodeGen for you if they're missing.

---

## Setup

### 1. Mac

```bash
git clone https://github.com/thebestbradley/agent-vision.git
cd agent-vision
./setup.sh
```

Before running it, open Xcode once (accept the license and install the iOS platform) and sign in under **Xcode → Settings → Accounts**. The script asks for:
- **Your Apple Team ID.** It offers the one it finds in your keychain.
- **A bundle ID** unique to you, like `com.yourname.visionclaude`.
- **Whether you have a paid Apple Developer account.**

Your answers go in `ClaudeVision/ios/Config/Local.xcconfig`, which never gets committed.

### 2. iPhone

1. Plug the iPhone in, unlock it, and tap **Trust**.
2. Turn on **Developer Mode** (Settings → Privacy & Security → Developer Mode). The phone restarts.
3. Re-run `./setup.sh` and say yes to installing the app (or open `ClaudeVision/ios/ClaudeVision.xcodeproj` in Xcode and press Run).
4. First launch only: on the iPhone, go to Settings → General → **VPN & Device Management**, tap your Apple ID, then **Trust**.

### 3. Meta AI app and glasses

1. In Meta AI: **Settings → App Info → tap the app version 5 times**, then turn on **Developer Mode** for your glasses.
2. Power-cycle the glasses with the **power switch**: off, wait 5 seconds, on.

> **Heads-up:** starting December 9, 2026, Meta requires a verified developer account (business or ID verification at [wearables.developer.meta.com](https://wearables.developer.meta.com/)) and a designated test account before Developer Mode can be used.

### 4. Connect

1. On the Mac, run **`./start.sh`**. Accept Claude Code's development-channel prompt, and if macOS asks, allow **bun** to accept incoming connections. The dashboard opens at **http://localhost:18790** and shows your Mac's IP and token.
2. In the app's **Settings**, enter:
   - **Host:** your Mac's IP
   - **Port:** `18790`
   - **Channel Token:** from the dashboard
   
   Tap **Connect** and allow **Local Network** access. You should get a green dot.
3. Tap **Connect Glasses via Meta AI** and approve in Meta AI.
4. Wear the glasses with the arms unfolded. The first time Claude needs the camera, Meta AI asks for camera permission.

Now look at something and say *"What am I looking at?"*

---

### Start at login (optional, macOS)

After `./setup.sh` has run once, this starts the glasses session when you log in and restarts it if it stops. It needs `brew install tmux`.

```bash
sed -e "s|REPO_PATH|$PWD|g" -e "s|HOME_PATH|$HOME|g" ClaudeVision/always-on/com.visionclaude.session.plist.example > ~/Library/LaunchAgents/com.visionclaude.session.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.visionclaude.session.plist
```

Watch the session with `tmux -L visionclaude attach -t visionclaude`. The script answers Claude Code's development-channel prompt for you, and only that prompt, so use it only with channel code you trust.

## Away from home

The app can reach your Mac from anywhere through [Tailscale](https://tailscale.com), a free private network between your own devices. Nothing is opened to the internet.

1. Install Tailscale on the Mac and the iPhone and sign in to the same account on both.
2. Find your Mac's Tailscale name: in the [Tailscale admin console](https://login.tailscale.com/admin/machines) (MagicDNS on, which is the default), or by running `tailscale status --json | grep DNSName` on the Mac. It looks like `my-mac.tail1234.ts.net`.
3. In the app's **Settings**, put that name in **Away Host**. Keep **Host** as your Mac's home IP.
4. Leave the Tailscale VPN switched on on the iPhone.

Each time it connects, the app checks both addresses at once and uses Host if it answers, otherwise Away Host. When the phone switches between Wi-Fi and cellular it reconnects and checks again, so walking out the door doesn't need a settings change. **Test Connection** shows which one it used (`home` or `away`).

The Mac has to be awake and running `./start.sh`. The script uses `caffeinate` so the Mac won't idle-sleep while it runs, but closing the lid still sleeps a MacBook unless it's on power with an external display.

Use the `.ts.net` name, not the `100.x.y.z` address: iOS only allows unencrypted connections to home-network addresses, so it blocks the `100.x` address. The app makes an exception for `*.ts.net` names only, since Tailscale already encrypts that traffic with WireGuard.

## Home Assistant (optional)

Control your home from the glasses, quickly:

- **Plain commands** ("turn off the desk lamp", "is the front door closed?") go straight from the phone to Home Assistant's built-in Assist matcher and happen in under a second. Claude isn't involved, so this works even if the Claude session is down.
- **Anything it doesn't recognize** ("turn off that lamp") goes to Claude with what the glasses see. Give Claude Home Assistant's tools and it can work out which device you mean.

Which way a sentence goes is decided on the phone: anything with pointing words ("this", "that lamp", "in here") or a double press goes to Claude with a picture, and questions about your own life ("what time is my appointment", "do I work tomorrow") skip Home Assistant, whose matcher is fuzzy and would answer them with the current time.

Setup:

1. In Home Assistant: your profile → Security → **Long-lived access tokens** → Create. Make sure the devices you want are exposed under Settings → Voice assistants → Expose.
2. In the app's Settings → **Home Assistant**: enter its address (e.g. `homeassistant.local:8123`, or its Tailscale `.ts.net` name for use away from home) and paste the token. It's kept in the iPhone's Keychain. Tap **Test Home Assistant**.
3. Optional, for "that lamp": add Home Assistant's **Model Context Protocol Server** integration, then give the Claude session the tools by adding this to `session/.mcp.json` and starting Claude with `HA_TOKEN` set:

```json
"homeassistant": {
  "type": "http",
  "url": "http://homeassistant.local:8123/api/mcp",
  "headers": { "Authorization": "Bearer ${HA_TOKEN}" }
}
```

   and allow `mcp__homeassistant` in `session/.claude/settings.local.json`. It can only reach entities exposed to Assist, so expose what you want Claude to see (calendars too: exposing a calendar gives Claude Home Assistant's calendar tool).
4. Optional, a voice: in the app's Settings → Home Assistant → **Voice**, pick any of your Home Assistant text-to-speech engines (Piper, a cloud voice, etc.). Replies stream as they're generated, so they start in about a second. Leave it blank for the iPhone's voice.

### Saving notes and ideas

Say *"save this"* (double-press first to include a photo), *"note to self: …"* or *"content idea: …"*. Set these on the channel server (in `.mcp.json`, under the visionclaude server's `env`) and allow `mcp__visionclaude__save_capture`:

- `VISIONCLAUDE_CAPTURE_INBOX_DIR`: a folder where each note becomes its own Markdown file (works well as an Obsidian inbox).
- `VISIONCLAUDE_CAPTURE_IDEAS_FILE`: a Markdown file that content ideas are added to, one bullet each.
- `VISIONCLAUDE_CAPTURE_PHOTO_DIR` (defaults to the inbox folder) and `VISIONCLAUDE_TZ` (for dates in file names).

### Notes

- **Quick notes:** say "Hey <name>, note: call the plumber". It is saved as a line in today's file in the notes folder, with no assistant involved, and queued on the phone if the Mac can't be reached.
- **Meeting notes:** "Hey <name>, start meeting notes" (or the Start Meeting Notes item in the + menu, or a calendar prompt) turns on live transcription **on the phone**. The sound is dropped as soon as it is turned into words, and only the summary (decisions, action items, open questions) is saved, written by Apple's on-device model. The transcript is kept only if you ask, or if the phone can't write a summary. "Hey <name>, stop notes" ends it. A tone, a red Notes chip and (optionally) a spoken notice show whenever it is on.
- **Calendar:** with Settings → Notes → Offer notes before meetings, the phone reads your calendar locally and asks "Take notes for ...?" before a meeting with others or a call link. You can let it start by itself for chosen kinds of meeting, and skip meetings by title words (default: private, confidential, HR, legal, medical, therapy). Starting by itself needs the app open or already listening; iOS won't start the mic from the background.
- **Where they go:** Markdown files under `Inbox/` and `Meetings/` in a folder on the Mac (`VISIONCLAUDE_NOTES_DIR`, or choose one in Settings → Notes; it must be inside your home folder). It works as an Obsidian vault or inbox and needs no Obsidian. Card numbers, ID numbers, keys and spoken passwords are removed first.
- **Apple apps:** "Hey <name>, remind me to call Bob tomorrow at 3" adds a Reminder, and "add to my calendar lunch with Dana Friday at noon" adds a Calendar event, using Apple's own apps so they sync by iCloud and Siri can find them. Meeting action items can go to a Reminders list called Agent Vision. With "Daily note in the vault", the phone writes your agenda and reminders into `Daily/<date>.md`, which also links the notes and meetings you captured that day (as Obsidian links). "Copy meeting notes to Apple Notes" has the Mac put each summary in a Notes folder called Agent Vision; macOS asks once whether to allow that.
- **After a call:** when a work call ends (incoming by default, work hours only, both configurable), she asks what to note and writes down what you say. iOS never lets an app hear a call, so this is a spoken note after it, not a recording.
- **Memory bank:** Settings → Memory Bank creates a starter folder of notes (index, shared memory, people, projects, reference) in your notes folder, optionally lets your assistants read it, and can run a nightly cleanup that archives old notes (never deletes). Needs the Mac; no Obsidian required.
- **Siri and Shortcuts:** "Hey Siri, ask <app name>", "take a note with <app name>", "start listening with <app name>" and "start meeting notes with <app name>" work even when the app is not running (the first two don't open it at all). Put your assistant's name in `VC_SIRI_ALIAS` in `ios/Config/Local.xcconfig` so Siri also answers to it. The same actions appear in the Shortcuts app, where you can name a shortcut anything you like ("Ava") and run it by voice or from the Action Button.
- **Approvals on your wrist:** when Claude asks permission to run a command or edit a file, the request shows as a card in the app, a notification with Approve and Deny (risky ones need Face ID), a two-button page on the Apple Watch app, and is read out on the glasses ("approve" / "deny" answers it). Whichever answer comes first wins, including the terminal dialog. Turn on the permission relay by restarting the Claude session (the server declares it); a session in auto mode rarely asks.
- **Phone actions, Shortcuts, inbox:** the assistant can ask your phone for a notification, reminder, calendar event or note (switch in Settings, off by default), run Shortcuts you list in `shortcuts.json`, and take things from other tools at `POST /inbox`.
- **Share sheet, widgets, controls, Live Activity, Focus filter, Spotlight:** "Send to <agent>" from any app; Listen and Meeting notes controls for Control Center, the Lock Screen and the Action Button; a Home Screen widget; a Live Activity for notes and replies; a "Stay quiet" Focus filter; "Find a note with <app>" by voice and optional note titles in Spotlight.
- Laws about recording and transcribing conversations differ by place. Tell the people you are with.

### Sharing memory with another assistant

Set `VISIONCLAUDE_ACTIVITY_DB` to a SQLite file and every exchange (what you said, what Claude answered, including requests Home Assistant handled on the phone) is recorded in an `interactions` table, with `where_` = `Glasses` (change it with `VISIONCLAUDE_ACTIVITY_WHERE`). Point another assistant's log at the same file and each can look up what you told the other.

### Teaching it your home

So Claude knows which lamp is "that lamp" and which room you're in:

1. Copy [`ClaudeVision/always-on/home-guide-template.md`](ClaudeVision/always-on/home-guide-template.md) somewhere Claude can read, and fill in your rooms and devices using the exact Home Assistant names. Adding Home Assistant aliases ("Desk Light" for "Desk Lamp") helps the fast path too.
2. Put its path in place of `HOME_GUIDE_PATH` in `session/CLAUDE.md`, set `VISIONCLAUDE_REFERENCE_DIR` (in `.mcp.json`, under the visionclaude server's `env`) to a folder for photos, and allow `mcp__visionclaude__save_reference` plus Read/Edit of the guide in `settings.local.json`.
3. Walk around, look at each device, double-press, and say *"this is the floor lamp."* Claude saves the photo and writes a line in the guide, then compares against those photos later.

## Running it on an always-on server

The channel server and Claude Code session don't have to run on a Mac. Any always-on Linux machine with Claude Code, Bun and tmux works, so the glasses keep working with your laptop closed or away. Ready-made files are in [`ClaudeVision/always-on/`](ClaudeVision/always-on/):

1. Install Tailscale on the server and clone this repo there. Run `bun install` in `ClaudeVision/channel`.
2. Make a session folder (e.g. `~/visionclaude-session`) and copy in:
   - [`session-template/CLAUDE.md`](ClaudeVision/session-template/CLAUDE.md) → `CLAUDE.md` (edit to taste)
   - `always-on/mcp.json.example` → `.mcp.json`. Set the paths, and `VISIONCLAUDE_HOST` to the server's Tailscale IP so it only listens on your tailnet.
   - `always-on/settings.local.json.example` → `.claude/settings.local.json`
3. Optional: save a Home Assistant token to `~/.config/visionclaude/ha-token` (`chmod 600`).
4. Edit `SESSION_DIR` in `always-on/run.sh`, copy the three files in `always-on/systemd/` to `~/.config/systemd/user/`, then:
   ```bash
   systemctl --user daemon-reload
   systemctl --user enable --now visionclaude.service visionclaude-fresh.timer
   loginctl enable-linger $USER   # keep it running when you're logged out
   ```
   It restarts itself if it stops, and starts fresh at 4 a.m. so its context stays small.
5. Run it by hand once (`tmux -L visionclaude attach -t visionclaude`) to sign in and accept any prompts. The development-channel prompt is answered automatically.
6. In the app, use the server's Tailscale `.ts.net` name as the host, and the token from `~/.claude/channels/visionclaude/.channel-token` on the server.

**Permissions:** you can't approve prompts from the glasses, so this setup uses Claude Code's `dontAsk` mode. Only the listed tools are allowed (replying, Home Assistant, reading and adding to your home guide, web search). Everything else is refused, and the shell and file writing are explicitly denied. Don't use `bypassPermissions`: anyone who has your token, or speaks near your glasses, could then run anything on the server. If you add other MCP servers, allow just the tools you'd be fine with Claude using unprompted.

The session runs Claude Sonnet for speed (`--model sonnet` in `run.sh`). It uses your Claude subscription like any Claude Code session, but only when you actually talk to it.

## Using it

| Do this | What happens |
|---|---|
| **Press** the glasses' capture button | Rising chime, then it listens. Talk, then pause. Sends without the camera. |
| **Double-press** it | Same, but the camera turns on and Claude gets a picture of what you're looking at. |
| Say **"Hey Claude, …"** | Only in **Listen → Wake word or button** mode (Settings → Voice & Speech). Pick any wake word there. |
| Two quick taps | Your request was sent; the answer is on its way. |
| Falling chime | It stopped listening; nothing was sent. |

- In **Always** listen mode it sends everything you say after a pause of about two seconds (adjustable), no wake word.
- After a reply you have a follow-up window (25 seconds, learned between 8 and 40) to answer without the wake word or a button.
- Tap the status pill (top left) for connection details. Long-press a message to reply to it.
- Saying "this", "look", "see" or "that lamp" turns the camera on by itself, as you say it.
- You can lock the phone and put it in your pocket.
- **Tap the phone screen** to interrupt a reply.
- "Hey Meta" still goes to Meta AI.
- On a Mac, Claude still asks permission in the terminal before doing anything beyond replying (`session/.claude/settings.local.json`).
- The app keeps a log at `Documents/visionclaude.log` on the phone. With the phone plugged in: `xcrun devicectl device copy from --device <id> --domain-type appDataContainer --domain-identifier <your bundle ID> --source Documents/visionclaude.log --destination ./visionclaude.log`

## Free vs paid Apple account

| | Free Apple ID (Personal Team) | Paid Apple Developer Program ($99/yr) |
|---|---|---|
| Glasses video | Bluetooth Classic, 504×896 at 15 fps (plenty: Claude samples about 1 frame per second) | Wi-Fi, full 720×1280 at 30 fps (sharper for reading small text) |
| App keeps working for | **7 days**, then re-run `./setup.sh` with the iPhone plugged in (about a minute, settings are kept) | 1 year |
| Setup | Default | Answer "yes" to the paid-account question in `./setup.sh` |

Apple only grants the Hotspot and Wi-Fi Info capabilities that Meta's SDK uses for Wi-Fi video to paid teams.

## Limitations

- **Your Mac has to be on** (unless you [run it on a server](#running-it-on-an-always-on-server)). It must be awake with `./start.sh` running. At home the iPhone needs to be on the same Wi-Fi; away from home it needs Tailscale (see [Away from home](#away-from-home)). Don't expose port 18790 to the internet with port forwarding; the connection itself isn't encrypted.
- **The app has to be running** (open it once; then you can lock the phone). Force-quitting it stops everything. iOS lets a background app keep recording but not start recording, so open it again after a restart.
- **Meta's button access is experimental** (DAT 1.1 Inputs) and may change.
- **It's a developer setup** built on Meta's developer toolkit and Claude Code's development channels, not an App Store app.

## Troubleshooting

| Problem | Fix |
|---|---|
| "Device unavailable" / "session keeps stopping" | Turn the glasses off and on **with the power switch**, then reselect Meta Ray-Ban. |
| Registration fails | Check Developer Mode is still on in Meta AI (updates can turn it off). Meta AI keeps only one Developer Mode app at a time. |
| Stuck on "Connecting…" to the Mac | Host must be your Mac's IP, not `localhost`. Same Wi-Fi network. Allow Local Network for VisionClaude (iPhone Settings → Privacy → Local Network). Allow bun in the macOS firewall. |
| iPhone not found by `setup.sh` / Xcode | Use a data cable, unlock the phone, tap Trust, turn on Developer Mode. |
| "Personal development teams do not support the Hotspot…" | You turned on Wi-Fi video with a free Apple ID. Re-run `./setup.sh` and answer "no" to the paid-account question. |
| App stops opening after a week | Free Apple ID signing expired. Plug in and re-run `./setup.sh`. |
| "Glasses firmware update required" | Update the glasses in Meta AI (needs V130+). |

---

## How it's put together

```
ClaudeVision/
├── channel/      Mac/server side: MCP channel server + WebSocket + dashboard (Bun)
├── session-template/  CLAUDE.md instructions for the glasses session
├── always-on/    run.sh, systemd units, example .mcp.json / settings, home guide template
├── ios/          iPhone app (SwiftUI) — generated with XcodeGen from project.yml
│   └── Config/   Base.xcconfig (defaults) + your Local.xcconfig (ignored)
└── server/       Gateway Mode (standalone, uses an Anthropic API key) — unchanged from the original, not tested here
setup.sh          one-time setup
start.sh          starts Claude Code with the VisionClaude channel
```

See [ARCHITECTURE.md](ARCHITECTURE.md) for details, and [docs/PORTING.md](docs/PORTING.md) if you want to port the app to another OS.

## Security notes

- The channel server listens on your local network so the phone can reach it. Every endpoint except `/health` and `/local-ip` needs the token, which is stored at `~/.claude/channels/visionclaude/.channel-token` (owner-only).
- Requests from outside a private network (home LAN, loopback, Tailscale) are refused unless `VISIONCLAUDE_ALLOW_PUBLIC=1`. Set `VISIONCLAUDE_HOST` to your Tailscale IP to listen on your tailnet only.
- The token is sent in the `Authorization` header. Reply audio uses short-lived signed URLs, so the token is not put in URLs. `?token=` is off unless `VISIONCLAUDE_ALLOW_QUERY_TOKEN=1`.
- Traffic on your home Wi-Fi is plain HTTP/WebSocket (camera frames and what you say included). Over Tailscale it is encrypted by WireGuard. For TLS on the LAN, put the server behind `tailscale serve` or a reverse proxy with a certificate and use `https`/`wss`.
- Camera frames and reply audio are deleted after 24 hours (`VISIONCLAUDE_RETENTION_HOURS`, `0` keeps them). Files attached to a reply must be inside the channel's own folders or the photo/notes folders you configured.
- The channel token and ElevenLabs key are stored in the iPhone Keychain, and the ElevenLabs key file on the Mac is owner-only. Only `ELEVENLABS_API_KEY` and `ELEVENLABS_VOICE_ID` are read from `.env`.
- Home Assistant: the Claude session can use every tool Home Assistant exposes to Assist. Do not expose locks, garage doors, alarm panels or anything you would not want triggered by a spoken or photographed instruction, and keep `mcp__homeassistant` allow-rules as narrow as your setup allows. Prompt text alone is not a safety control.
- `start.sh` runs with normal approval prompts. Running Claude Code with permission checks bypassed would let anyone who has your token (or can talk near your glasses) act on your Mac without asking. Not recommended.

## License and credits

MIT. Forked from [visionclaude-glasses](https://github.com/nathanbolda/visionclaude-glasses) by [@nathanbolda](https://github.com/nathanbolda), which is based on [VisionClaude](https://github.com/mrdulasolutions/visionclaude) by [@mrdulasolutions](https://github.com/mrdulasolutions). Uses Meta's [Wearables Device Access Toolkit](https://github.com/meta/meta-wearables-dat-ios). By using it you agree to the [Meta Wearables Developer Terms](https://wearables.developer.meta.com/terms) and [Acceptable Use Policy](https://wearables.developer.meta.com/acceptable-use-policy).

Not affiliated with, endorsed by, or connected to Anthropic, PBC or Meta Platforms, Inc. Claude is a trademark of Anthropic. Meta and Ray-Ban are trademarks of their owners.
