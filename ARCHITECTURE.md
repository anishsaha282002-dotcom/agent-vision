# Architecture

## Data flow (Channel Mode)

```
Meta glasses ──BT Classic or Wi-Fi──▶ iPhone app ──WebSocket (LAN)──▶ channel/server.ts ──MCP (stdio)──▶ Claude Code
  camera frames                        RayBanManager                    ws://<mac-ip>:18790/ws            your session
  mic (Bluetooth HFP)                  SpeechManager (on-device STT)    token required                    tools + skills
                                                                              │
  speakers ◀── HA voice / Apple TTS ◀─── reply tool ◀───────────────────────┘
```

1. **Glasses → iPhone.** Meta's Wearables Device Access Toolkit (`MWDATCore`, `MWDATCamera`, `MWDATInputs`, v1.1) streams camera frames on demand and reports button presses. Audio uses the glasses as a normal Bluetooth headset (HFP).
2. **iPhone → Mac.** When you pause speaking (`speechPauseThreshold`, default 2.0 s, and the mic must also have heard about 0.9 s of real silence), the app sends the transcript (plus one fresh JPEG frame if the request needs to see; `POST /upload`, multipart) to the channel server. Plain home commands go to Home Assistant instead (see below).
3. **Mac → Claude.** `channel/server.ts` is an MCP server started by Claude Code (`start.sh` → `claude --dangerously-load-development-channels "server:visionclaude"`). It saves the image to `~/.claude/channels/visionclaude/inbox/` and pushes a channel notification into the running session.
4. **Claude → glasses.** Claude calls the `reply` tool. The server broadcasts it over the WebSocket and the phone speaks it: with a Home Assistant TTS engine if one is chosen (`/api/tts_get_url`, WAV, streamed into `AVAudioEngine` by `WAVStreamPlayer` so it starts before the file is complete), otherwise Apple TTS.

## Glasses lifecycle (`ios/ClaudeVision/Services/RayBanManager.swift`)

1. **Register once.** `Wearables.shared.startRegistration()` opens Meta AI. Meta AI calls back via `claudevision://…?metaWearablesAction=register`, handled in `ClaudeVisionApp.onOpenURL`. With Developer Mode on and `MetaAppID = 0`, attestation is skipped.
2. **Wait for a device.** An `AutoDeviceSelector` yields from `activeDeviceStream()`. A session is created only once a device is active; creating one earlier throws `noEligibleDevice`.
3. **Let audio settle.** Wait until the input route is the glasses' HFP mic and has been stable for 2 s. Changing the audio route during session start makes the glasses answer "Device unavailable" until they're power-cycled.
4. **Session → inputs.** `createSession` → `start()` → on `.started`, `addInputs` (capture button, touchpad, action button). The camera is **not** started here.
5. **Camera on demand.** `startCamera()` (permission check → `addCamera(config:)` → `stream.start()`) runs on a capture-button double press or when the live transcript contains pointing words. `captureFrame()` waits for ~10 frames so exposure settles, never awaits the start itself (its permission check can stall while the phone is locked), and `stopCamera()` runs after 20 s idle.
6. **Retry.** If the session stops on its own, retry up to 4 times (the counter resets after a successful stream), then show the power-cycle hint.

## Listening (`Services/SpeechManager.swift`, `ViewModels/SessionViewModel.swift`)

- **The mic never turns off while connected.** `AVAudioEngine` and its input tap run continuously; only the `SFSpeechAudioBufferRecognitionRequest` starts and stops, and buffers are dropped while a reply plays. iOS lets a backgrounded app keep recording but often refuses to *start* recording again (`AVAudioEngine.start()` fails with `'what'`), so stopping the engine between requests made the app go deaf with the phone locked. The engine restarts itself on `AVAudioEngineConfigurationChange`.
- **Recognition** is on-device. Apple ends a task after silence (`kAFAssistantErrorDomain 1110`); the app just starts a new one.
- **Wake word mode.** Sentences are sent only if they start with the wake word (stripped, with common mishearings), or while "armed": after the bare wake word, a button press (10 s), or a reply ending in a question (8 s follow-up window).
- **Chimes.** Rising = listening, two taps = sent, falling = stopped without sending.
- **Background.** `UIBackgroundModes` audio + Bluetooth keep the app, WebSocket and glasses session alive with the screen locked.
- **Log.** Every `print` also goes to `Documents/visionclaude.log` (`Services/FileLog.swift`).

## Home Assistant fast path (`Services/HomeAssistantClient.swift`)

Before a sentence goes to Claude, the app posts it to `api/conversation/process` with `agent_id: conversation.home_assistant` (the local intent matcher, 2.5 s timeout). An `action_done` or `query_answer` is spoken directly; anything else falls through to Claude. Sentences skip this path when they need to see (`needsVision`: this/that/here/it…, or a double press) or are personal questions (`isPersonalQuestion`), because the matcher is fuzzy and answers "what time is my appointment" with the current time. The token lives in the Keychain.

## Transport choice

Meta's SDK uses Wi-Fi for camera streaming only when the app has the Hotspot Configuration + Wi-Fi Info entitlements **and** declares `_bonjour._tcp` in `NSBonjourServices`. Free Apple IDs can't get those entitlements, so by default the app leaves them out and the SDK streams over Bluetooth Classic (`com.meta.ar.wearable` external accessory). `VC_WIFI_STREAMING = YES` in `Config/Local.xcconfig` switches the entitlements file. `Base.xcconfig` turns it into `VC_WIFI_BONJOUR_SERVICE` (`_bonjour._tcp`, or a harmless duplicate `_http._tcp`), which Xcode writes into Info.plist's `NSBonjourServices` along with `VCWiFiStreaming`. This happens while Xcode processes the Info.plist, not in a script, so it can't be overwritten. At runtime `RayBanManager.usesWiFiStreaming` reads `VCWiFiStreaming`: Wi-Fi builds request 720×1280 at 30 fps, Bluetooth builds 504×896 at 15 fps. The SDK lowers resolution, then frame rate, on its own if the link can't keep up.

## Home / away host selection (`Services/ClaudeBridge.swift`)

`ClaudeConfig` holds `gatewayHost` (home) and an optional `awayHost` (e.g. the Mac's Tailscale MagicDNS name). ATS blocks plain HTTP to `100.x` CGNAT addresses (only private LAN ranges fall under `NSAllowsLocalNetworking`), so Info.plist has an `NSExceptionDomains` entry allowing insecure loads to `*.ts.net` only; WireGuard encrypts that hop. Before every connect and reconnect, `selectHost()` probes `/health` on both at the same time (home 1.5 s, away 8 s because a sleeping VPN tunnel is slow to wake), uses home if it answers, otherwise away, and if neither answers keeps the route that last worked. An `NWPathMonitor` reconnects when the phone's path changes between Wi-Fi and cellular, and a ping every 25 s with a 10 s deadline (and one when the app returns to the front) drops a socket the OS hasn't noticed is dead, and sending waits up to 10 s for a connection, so a socket left pointing at the home LAN IP doesn't hang after you leave or after the phone sleeps. Uploads, audio URLs and `/chat` all go through the currently selected host. Settings saved by older builds still load because `ClaudeConfig` decodes each key with `decodeIfPresent`.

## Configuration

- `ios/project.yml`: XcodeGen spec. Run `xcodegen generate` (setup.sh does this).
- `ios/Config/Base.xcconfig`: defaults (blank team, `com.example.visionclaude`, Bluetooth mode).
- `ios/Config/Local.xcconfig`: your team, bundle ID and Wi-Fi option. Ignored by git.
- `session/`: written by setup.sh with `.mcp.json` (absolute path to the channel server), a minimal `.claude/settings.local.json`, and `CLAUDE.md` from `session-template/`. Ignored by git.
- `always-on/`: `run.sh` (Claude Code in a private tmux server, auto-answers the development-channel prompt), systemd user units (restart on exit, fresh start daily), example `.mcp.json` / `dontAsk` settings, and a home guide template. Channel server env: `VISIONCLAUDE_HOST` (bind address), `VISIONCLAUDE_NO_BROWSER`, `VISIONCLAUDE_REFERENCE_DIR` (where `save_reference` copies the latest frame).

## Channel server endpoints

| Path | Auth | Purpose |
|---|---|---|
| `/health`, `/local-ip` | none | status, Mac IP for the dashboard |
| `/token` | loopback peer only | dashboard reads the token |
| `/ws` | token | phone ↔ Claude messages |
| `/upload`, `/message` | token | phone → Claude |
| `/files/<name>` | token | TTS audio for the phone |
| `/activity`, `/config/tts` | token | dashboard features |
| `/brain` | token | choose Claude, ChatGPT or Gemini and the depth |
| `/history` | token | earlier messages for scroll-back |
| `/ask` | token | quiet request/answer for Siri Shortcuts |
| `/note`, `/meeting`, `/daily`, `/notes`, `/notes/config` | token | notes, meeting notes, the daily vault note, the notes folder |
| `/log` | token | requests the phone answered itself |
| `/memory/status`, `/memory/init`, `/memory/schedule` | token | memory bank: starter notes, assistant access, nightly cleanup |
| `/approvals`, `/approval` | token | Claude's pending permission requests, and answering one |
| `/inbox`, `/notes/search`, `/shortcuts` | token | webhook in, note search, Shortcuts the assistant may run |
| `/send-sms` | token + loopback + `VISIONCLAUDE_ENABLE_IMESSAGE=1` | dashboard iMessage sender, off by default |

## Assistants and shared memory (`channel/brains/`)

`brains/index.ts` routes each request to Claude (the running Claude Code session), ChatGPT (`codex app-server` over stdio with its own `CODEX_HOME` and a read-only sandbox profile) or Gemini (REST with two read-only note tools). One conversation journal (`history.jsonl`, last 2,000 turns) lets whichever assistant you switch to catch up on what the others answered. Claude and ChatGPT each keep **one** thread across restarts ("AGENT Vision - Claude Session" resumed by id, "AGENT Vision - Codex Session" resumed by thread id). Memory files to load are listed in `brains.json`.

## What the assistant did (`channel/activity.ts`)

While a request is in flight the server tails Claude's session file for tool calls and notes the model wrote to itself, takes ChatGPT's reasoning summaries and lookups, and Gemini's note lookups, and sends each as a `step` message. The app folds them into one line between the chat bubbles. `<think>` text is moved out of the spoken reply.

## Listening profile and background voices (`Services/ListeningProfile.swift`, `PauseHeuristics.swift`)

Distant-voice filter (speech quieter than your usual level is not sent, learned per microphone from speech that is certainly yours), a "you may stay silent" hint to the assistant for speech without the wake word, and a learned follow-up window. Settings can turn the learning off and set the values by hand.

## Notes (`Services/NoteCommands.swift`, `MeetingNotes.swift`, `MeetingScheduler.swift`, `CallWatcher.swift`, `AppleSync.swift`; server `notes.ts`, `applenotes.ts`)

Quick notes, live meeting notes (on-device transcription, text only, summary by the on-device model), calendar prompts and opt-in auto-start, a spoken note after a work call, voice reminders and calendar events through EventKit, action items to a "Vision Agent - <assistant>" Reminders list, a Daily note in the vault, and an optional copy into an iCloud Notes folder named "Vision Agent - <assistant>". The server writes plain Markdown (`Inbox/`, `Meetings/`, `Daily/`) into a folder you choose; it works as an Obsidian vault and needs no Obsidian.

## Memory bank (`channel/memory.ts`, `memory-template/`, `tools/memory-maintain.ts`)

Settings → Memory Bank asks the Mac to copy a starter set of Markdown notes (`MEMORY.md` index, `Shared Memory.md`, `People/`, `Projects/`, `Reference/`) into the notes folder without overwriting anything, and optionally lets the assistants use it (index and shared note loaded for ChatGPT/Gemini, read rule for Claude, one editable note, a marked memory block in the session `CLAUDE.md`). An optional launchd job runs `memory-maintain.ts` at 03:30: old days and quick notes move into `Archive/`, repeated lines leave `Shared Memory.md` for an archive file, and the Recent links in `MEMORY.md` are refreshed. Nothing is deleted.

## Approvals, watch and extensions

`channel/approvals.ts` relays Claude Code's permission prompts (channel capability `claude/channel/permission`); `Services/ApprovalCenter.swift` shows them as a card, a notification with Approve/Deny and a spoken prompt on the glasses, and `WatchLink` mirrors them to `ClaudeVisionWatch`. `phone_action` and `run_shortcut` (MCP tools), `/inbox`, `/notes/search` and `/shortcuts` are the Mac-to-phone and outside-world bridges. Extensions: share sheet, widgets/controls/Live Activity (see docs/PORTING.md).

## Siri and Shortcuts (`Services/AgentIntents.swift`)

App Intents and App Shortcuts: Ask, Take a note, Open and listen, Start meeting notes. Ask and Take a note run without opening the app and call `/ask` and `/note` through `IntentChannel`; the other two open the app and queue an action for when it is connected.

## Screen layout (`Views/ContentView.swift`, `TranscriptView.swift`, `ListeningGlow.swift`)

One continuous thread: messages fill the screen and scroll under floating controls (system scroll-edge blur on iOS 26, a tint-free material below). Bubbles are solid like iMessage; controls are Liquid Glass. Status is animated text on the assistant's side; the bottom edge glows with the microphone level while listening. Light and dark follow the system. Long-press a message to reply to it.

## Porting

See [docs/PORTING.md](docs/PORTING.md) for the protocol, behaviours and the iOS to Android mapping.

## Gateway Mode (`server/`)

A standalone Express server that calls the Anthropic API directly instead of going through Claude Code. It's unchanged from the original project and wasn't tested in this edition.
