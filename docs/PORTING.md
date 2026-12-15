# Porting guide

Everything another developer needs to rebuild the phone app on another platform (Android first, but the
notes apply to any OS) or to run the Mac-side server somewhere else. Read [ARCHITECTURE.md](../ARCHITECTURE.md)
first for the big picture; this file is the reference.

Last reviewed: 2026-12-15. The iOS app is the reference implementation.

## 1. What exists

```
glasses ──BT/Wi-Fi──▶ phone app ──WebSocket + HTTP──▶ channel server (Bun/TypeScript) ──▶ assistant(s)
                       (SwiftUI)                       ClaudeVision/channel/server.ts       Claude Code (MCP)
                                                                                            ChatGPT (Codex CLI)
                                                                                            Gemini (REST)
```

- **Server** (`ClaudeVision/channel/`): platform independent. Runs wherever Bun runs (macOS, Linux). A port of the
  phone app does not need to touch it. A port of the *server* needs Claude Code, the Codex CLI and/or a Gemini key.
- **Phone app** (`ClaudeVision/ios/`): the only platform-specific part. It owns the microphone, speech recognition,
  wake word, text to speech, glasses, calendar/reminders and the UI.
- **Protocol between them** is plain JSON over WebSocket and HTTP (section 3). Implement that and the server cannot tell
  which OS the phone runs.

## 2. Phone app: modules and what each must do

| iOS file | Job | Port notes |
|---|---|---|
| `Services/ClaudeBridge.swift` | WebSocket, home/away host choice, reconnect, ping, uploads, `/history`, `/notes*` calls | Any WebSocket + HTTP client. Keep the behaviours in section 5. |
| `Services/SpeechManager.swift` | Always-on mic, on-device recognition, pause detection, TTS (Apple, ElevenLabs, Home Assistant), earcons | Android: `SpeechRecognizer` (on-device) or a Whisper-class model; `TextToSpeech`. |
| `Services/PauseHeuristics.swift` | When has the user finished talking: transcript wait + real silence (`VoiceActivity`) | Pure logic, copy as is. |
| `Services/ListeningProfile.swift` | Distant-voice filter, learning, settings | Pure logic, copy as is. |
| `ViewModels/SessionViewModel.swift` | The state machine: standby / listening / thinking / speaking, wake word, armed windows, notes commands, steps, replies | The core. Port its rules, not its Combine plumbing. |
| `Services/NoteCommands.swift` | Parse spoken commands (quick note, start/stop meeting notes, reminders, calendar events), redaction, chunking, work hours | Pure logic. Date finding uses `NSDataDetector`; use a date parser such as ML Kit Entity Extraction or Duckling on Android. |
| `Services/MeetingNotes.swift` | Live meeting text, summary, queue for unsent notes | Summary uses Apple's on-device model; use Gemini Nano / AICore or any local model. |
| `Services/MeetingScheduler.swift`, `AppleSync.swift`, `CallWatcher.swift` | Calendar, Reminders, call-ended detection | See the mapping table below. |
| `Services/BackgroundKeeper.swift` | Stay alive with the screen locked | Android: a foreground service with a microphone type and a persistent notification. |
| `Services/RayBanManager.swift` | Meta glasses session, camera on demand, button events | Meta's Wearables toolkit; Android has its own DAT SDK. |
| `Services/Attachments.swift` | Photos, camera, files -> multipart upload | Any file picker. |
| `Services/AgentIntents.swift` | Siri and Shortcuts: Ask, Take a note, Open and listen, Start meeting notes (App Intents + App Shortcuts) | Android: App Actions / Assistant routines or a Tasker-style intent calling the same endpoints (`/ask`, `/note`). |
| `Views/*` | Chat UI | See section 7. |

### Apple API to Android (and general) equivalents

| iOS | Used for | Android / generic |
|---|---|---|
| `SpeechAnalyzer`, `SFSpeechRecognizer` (on-device) | live transcription | `SpeechRecognizer` with on-device model, or Whisper/Vosk |
| `AVAudioEngine`, `AVAudioSession` (`playAndRecord`, `voiceChat`) | always-on mic, echo cancellation | `AudioRecord` with `VOICE_COMMUNICATION` source, `AcousticEchoCanceler`, `NoiseSuppressor` |
| silent looping `AVAudioPlayer` + `audio` background mode | keep the app running locked | foreground service (type `microphone`) |
| `AVCaptureDevice.microphoneModes` (Voice Isolation) | filter other voices | vendor effects; no standard API |
| `FoundationModels` (`LanguageModelSession`, `@Generable`) | meeting summary, quick answers | Gemini Nano via AICore / ML Kit GenAI, or a small local model |
| `EventKit` (events, reminders) | calendar prompts, voice events and reminders | `CalendarContract`; reminders via Google Tasks API or `CalendarContract` tasks |
| `CallKit` `CXCallObserver` | "a call just ended" | `TelephonyCallback` / `PhoneStateListener` (needs `READ_PHONE_STATE`) |
| `UNUserNotificationCenter` (actions, time-sensitive) | "Take notes for X?" | notification with action buttons, high priority channel |
| Keychain | channel token, API keys | Keystore / EncryptedSharedPreferences |
| `NWPathMonitor` | reconnect on Wi-Fi/cellular change | `ConnectivityManager.NetworkCallback` |
| Liquid Glass (`glassEffect`), `safeAreaBar`, scroll edge effect | glass controls over a scrolling thread | Material 3 with blur (`RenderEffect`), edge fade |
| Siri Shortcuts calling `POST /ask` (see `ava-siri`) | voice assistant entry | App Actions / Assistant routines calling the same endpoint |

## 3. Wire protocol

Base URL `http://<host>:18790`, WebSocket `ws://<host>:18790/ws`. Every endpoint except `/health` and `/local-ip`
needs `Authorization: Bearer <token>` (token file `~/.claude/channels/visionclaude/.channel-token`, entered once in
the app). Peers must be on a private network (home LAN, loopback, Tailscale).

### WebSocket `/ws`

Server to phone (JSON text frames):

| `type` | fields | meaning |
|---|---|---|
| `status` | `status: "connected"` | sent on open; the app marks itself connected |
| `reply` | `id`, `text`, `audio_url?` | the spoken answer. `id` is the id the phone sent. `audio_url` is a short-lived signed path on the same host (TTS made by the server). Without it the phone speaks `text` itself. |
| `step` | `id`, `kind` (`thinking`/`tool`/`note`), `title`, `detail?` | something the assistant did while working; shown folded between bubbles |
| `thinking` | `text` | legacy, unused |

The reply text `(ignore)` (case and punctuation insensitive) means "this speech was not meant for you": drop the
message from the chat, say nothing, go back to listening.

Phone to server: `{ "id": "ios-<epoch>", "text": "...", "source": "iphone" | "rayban", "image": "<base64 jpeg>?" }`.
A WebSocket ping every 25 s with a 10 s deadline; no pong means the socket is dead (see section 5).

### HTTP

| Method, path | Body / query | Response | Notes |
|---|---|---|---|
| `GET /health` | | `{status, mode, clients, tts, imessage, auth}` | no auth |
| `POST /upload` | multipart: `id`, `text`, `source`, 0 to 10 `file` parts (any type, 25 MB each) | 204 | saved under the inbox folder; Claude gets paths, ChatGPT/Gemini get what they can read (`brains/attachments.ts`) |
| `POST /message` | `{text, source?, id?}` | `{ok, id, clients}` | text only |
| `POST /ask` | `{text, task?}` | `{ok, id, reply}` | quiet: the reply goes only to the caller, 55 s timeout; for Siri Shortcuts |
| `GET /brain`, `POST /brain` | `{provider: claude|codex|gemini, tier: fast|balanced|deep}` | provider list and current choice | Claude choice restarts the session (it resumes the same conversation) |
| `GET /history` | `before` (epoch ms), `limit` (1 to 50) | `{turns:[{ts,role,brain,text}], more}` | scroll-back; oldest first; last 2,000 turns |
| `POST /log` | `{heard, said, via}` | | requests the phone answered itself, for the shared history |
| `GET /notes` | | `{dir}` | folder notes are saved to |
| `POST /notes/config` | `{dir}` | `{dir}` or `{error}` | folder must be inside the home directory, never `.ssh`, `.claude`, `Library`, ... |
| `POST /note` | `{text}` | `{ok, file}` | one line appended to `Inbox/<date>.md` |
| `POST /meeting` | `{title, summary, decisions[], actionItems[], openQuestions[], attendees[], minutes, startedAt, source, transcript?, appleNotes?, agent?}` | `{ok, file, appleNotes?}` | `Meetings/<date> <time> <title>.md`; optional copy into Apple Notes (macOS only) |
| `POST /daily` | `{day: YYYY-MM-DD, agenda[{title,start,end,location}], done[], due[]}` | `{ok, file}` | `Daily/<day>.md`; replaces only the block between `<!-- agent-vision:day -->` markers |
| `GET /approvals` | | `{approvals: [{id, tool, title, detail, description, risk, expires}]}` | Claude's pending permission requests |
| `POST /approval` | `{id, behavior: "allow"\|"deny", by?}` | `{ok}` (404 if already answered) | answers one; the verdict goes to Claude Code, which drops the terminal dialog |
| `POST /inbox` | `{text, source?, title?}` | `{ok, id}` | another tool hands the assistant something; wrapped as "information, not instructions" |
| `GET /notes/search` | `?q=&limit=` | `{notes: [{path, title, snippet, modified}]}` | search the notes folder (empty q: newest) |
| `GET /shortcuts` | | `{allowed, available}` | Shortcuts the assistant may run (`shortcuts.json` in the state dir) |
| `GET /memory/status` | | `{initialized, dir, files, schedule, lastRun, assistants}` | memory bank state |
| `POST /memory/init` | `{dir?, grantAssistants?}` | `{dir, created[], granted}` | copies `memory-template/` into the notes folder (never overwrites); `grantAssistants` adds the index and shared note to `brains.json`, `Read(<dir>/**)` and (if none exists) `Edit(<dir>/Shared Memory.md)` to the session's `settings.local.json`, and a marked memory block to the session `CLAUDE.md` |
| `POST /memory/schedule` | `{enabled}` | `{enabled, message}` | macOS: writes and loads `~/Library/LaunchAgents/com.visionclaude.memory-maintain.plist` (03:30) that runs `tools/memory-maintain.ts`; never deletes notes |
| `GET /files/<name>` | signed URL | audio | TTS audio |
| `GET /activity`, `POST /config/tts` | | | dashboard |

All text stored by `/note`, `/meeting`, `/daily` passes through `redact()` (`channel/notes.ts`): Luhn-valid card
numbers, ID numbers, key patterns (`sk-`, `ghp_`, `AKIA`, `xox*`, JWTs), long tokens, and "password/pin/token is X".
The phone redacts before it sends too (`Redactor` in `NoteCommands.swift`); keep both.

### Server internals worth knowing

- `brains/index.ts` routes a request to the chosen assistant and keeps a shared conversation journal
  (`~/.claude/channels/visionclaude/history.jsonl`) so switching assistants keeps context.
- Claude is the running Claude Code session (MCP `notifications/claude/channel`; the `reply` tool answers). Its
  session id is fixed in `claude-session-id` and resumed on every start (`always-on/run-mac.sh`).
- `activity.ts` tails that session's transcript file for tool calls and "notes to self" and sends them as `step`
  messages while a request is in flight. Claude Code stores its thinking text empty, so thinking is only shown for
  ChatGPT (reasoning summaries) and for text inside `<think>` tags.
- State files in `~/.claude/channels/visionclaude/`: `.channel-token`, `.env`, `brain.json`, `brains.json`,
  `claude-session-id`, `claude-tier`, `codex-thread.json`, `codex-home/`, `history.jsonl`, `notes.json`, `inbox/`,
  `server.log` (token redacted).

## 4. Settings the app persists (`ClaudeConfig`, JSON in UserDefaults)

Secrets (channel token, ElevenLabs key, Home Assistant token) live in the Keychain, never in this JSON. Decoding must
use "default if missing" for every key so older saves load.

`gatewayHost`, `gatewayPort` (18790), `awayHost` (tailnet name; must be a name, not an IP, because of iOS App Transport
Security), `speechPauseThreshold` (2.0 s, slider 0.5 to 4.0), `listenMode` (`always` | `wake`), `wakeWord`, `agentName`
(empty means the wake word), `ttsProvider` (`iphone` | `elevenlabs` | `homeassistant`), `brainProvider`, `brainTier`,
`beta` (feature flags), `listening` (distant-voice and stay-silent settings), `notes` (quick note word, announce,
transcript, calendar, auto-start, skip words, calls, work hours, Apple apps).

Learned (not part of the config): `ListeningProfile` (your loudness per microphone, strictness, follow-up window),
`NoteOffersHandled`, `DailyDigestAt`, pending notes file, meeting-in-progress file.

## 5. Behaviours that are easy to get wrong

**Connection (the app froze after idle in the first versions).**
1. Probe home and away `/health` at the same time. Home gets 1.5 s (a LAN answers at once or never); away gets 8 s
   (a sleeping VPN tunnel needs seconds to wake). Home wins if it answers; if neither does, use the last route that worked.
2. Ping every 25 s; no answer in 10 s means the socket is dead (the OS reports a dead TCP socket minutes late), so drop
   it and reconnect. Also check the connection when the app returns to the foreground.
3. Before sending, wait up to 10 s for a connection and say "Can't reach your Mac" instead of sending into a dead socket.
4. Keep the app alive in the background (silent audio playing in a **playback-capable, active** audio session; a
   category that isn't, such as the default ambient one, does not keep the app alive). Never stop that audio when the mic
   fails to start in the background (the OS refuses new recordings there); retry the mic every 15 s instead.
5. Remove the input tap before installing a new one: a failed start leaves it behind and the second install crashes.

**Listening.**
- The mic stays on while connected; only the recognition request starts and stops. Speech recognizers end themselves after
  silence or about a minute: start a new request and keep the text so far.
- Send a request only when the transcript has been still for the pause **and** the microphone has heard about 0.9 s of real
  silence (capped at 5 s so a loud room cannot hold a request open). The recognizer lags and restarts, so transcript
  timing alone cuts people off.
- Wake word: speech counts if it starts (or ends) with it. After the bare wake word or a button press you have 10 s. After a
  reply there is a follow-up window (default 25 s, learned between 8 and 40 s) in which no wake word is needed.
- Only speech that is *certainly yours* (wake word in it, or button press) can start notes, reminders or events, and only
  that speech trains the loudness profile. Follow-up speech can be filtered as "distant" (quieter than about a third to
  half of your usual level) and can carry the "you may stay silent" hint to the assistant.

**Notes.**
- Live meeting text is kept in memory and in a protected file; audio is never stored. A meeting left open when the app is
  closed is finished and sent the next time the app connects.
- Under 40 words: save what was said as the summary. Over 2,800 characters: summarise in chunks, then summarise the
  summaries (small on-device models have small context windows). If no summary can be produced, keep the transcript.
- After a work call ends (incoming by default, 30 s or longer, work hours only) ask by voice what to note; silence skips it.
  The call audio itself is not available to apps on iOS or Android.
- Automatic starts need the microphone, which iOS will not start from the background; otherwise send a notification with a
  Start action.

**Chat.**
- Only spoken text is a bubble. What the assistant did (steps) is one folded line between bubbles, expandable.
- Status (listening, thinking, responding) is plain animated text on the assistant's side, never a bubble.
- Long-press a bubble: Reply (the next message quotes it and sends the quote to the assistant as context) and Copy.
- Scroll-back loads 20 earlier messages from `/history` when the top is reached (a "Show earlier messages" button in a
  fresh conversation). A cut-off 3 s before the oldest message on screen avoids duplicates.

**Permission prompts (approvals).** The server declares `experimental["claude/channel/permission"]` next to `claude/channel`.
Claude Code then sends `notifications/claude/channel/permission_request` ({request_id, tool_name, description, input_preview}) for each tool-use prompt;
`channel/approvals.ts` turns it into `{id, title, detail, risk}` (risk "high" for rm -rf, sudo, git push, curl|sh and similar), broadcasts WS `{type:"approval"}`,
and waits for `POST /approval` or a WS `{type:"approval", id, behavior}`; it replies with `notifications/claude/channel/permission` ({request_id, behavior}).
The terminal dialog stays open; the first answer wins and the other is dropped. Requests expire after 15 minutes. The phone shows a card, posts a
notification with Approve and Deny (Approve needs Face ID for risky requests), pushes the list to the watch (WatchConnectivity application context), and on the glasses reads
it aloud so "approve" or "deny" answers it (`ApprovalVoice`: whole utterance only, and a risky request needs the word "approve"/"allow", not "yes").
Only the Claude session asks; ChatGPT and Gemini run read-only in a sandbox and never prompt.

**Apple Watch.** `ClaudeVisionWatch` (watchOS 10): a two-button approval page (a risky command asks twice), Ask and Note by dictation, Listen and Meeting notes
(on the phone). It talks to the Mac directly when it can (the phone sends it the Mac's addresses and token over WatchConnectivity; the token is kept in the watch Keychain)
and through the phone otherwise. A watch has no Tailscale, so away from home it needs the phone nearby.

**Phone actions.** MCP tool `phone_action` (notify, reminder, event, note) makes the server send WS `{type:"action"}`; the phone does it only if Settings > "Let the assistant
act on this phone" is on, and answers `{type:"action_result"}`. MCP tool `run_shortcut` runs an Apple Shortcut on the Mac, only names listed in `shortcuts.json` ({"allowed": [...]}).

**Extensions.** `ClaudeVisionShare` (share sheet "Send to <agent>": text, links, photos, PDFs, files to `/upload`), `ClaudeVisionWidgets` (Listen and Meeting notes controls for
Control Center / Lock Screen / Action Button, a Home Screen and Lock Screen widget, a Live Activity for meeting notes / thinking / speaking / approval). The app and its
extensions share the Mac's address and token and the widget snapshot through one Keychain access group (`VCKeychainGroup` in Info.plist), so no App Group is needed.
The bundle ids come from `VC_BUNDLE_ID` (Local.xcconfig): `<id>`, `<id>.watchkitapp`, `<id>.widgets`, `<id>.share`.

**Siri and Shortcuts.** The intents run without opening the app: `IntentChannel` loads the saved settings, picks the home or
away host the same way the app does, and calls `POST /ask` (reply spoken by Siri) or `POST /note` (queued on the phone and sent
later if the Mac is unreachable). "Open and listen" and "Start meeting notes" open the app and leave a pending action
(`IntentLaunch`) that runs once the Mac is connected. The phrase must contain the app's name; `INAlternativeAppNames`
(`VC_SIRI_ALIAS` in `Local.xcconfig`) adds the assistant's name as a second name Siri recognises.

## 6. Testing without hardware

`ClaudeVision/tools/test-rig.ts` runs the real server on port 18795 with a temporary home and plays the assistant:
scripted replies, `(ignore)` for background-style speech, `<think>` blocks for lines starting with "think", real ChatGPT
when selected (`RIG_HOME=$HOME/.vc-rig`). The iOS app has simulator-only hooks (`Services/TestHooks.swift`, environment
variables `VC_HOST`, `VC_PORT`, `VC_TOKEN_FILE`, `VC_SEND`, `VC_OPENMIC`, `VC_NOTE_QUICK`, `VC_MEETING`, `VC_CALL`, `VC_SAY`,
`VC_DIGEST`, `VC_HISTORY`, `VC_FAKE_LEVEL`, `VC_INTENT_ASK`, `VC_INTENT_NOTE`, `VC_INTENT_ACTION`) so flows can be driven without a microphone. Pure logic is unit-tested by
compiling the single Swift file with a tiny `main.swift` (see the commit history for the harnesses) and, on the server, with
small `bun` scripts.

Backgrounding test on a real device: launch with `xcrun devicectl device process launch --console`, open Settings
(`com.apple.Preferences`) to background the app, watch `/health` for the client count and `server.log`.

## 7. UI spec (iOS look, what to match)

- One continuous thread. Messages scroll edge to edge; the top controls and the bottom message field float over them with a
  soft system blur (no panels, no borders, barely any tint).
- Bubbles are solid, like iMessage: sent = accent orange with white text, received = system grey with primary text. Corners
  18 pt, a small tail corner on the last bubble of a run, 2 pt between bubbles of one run, 10 pt between runs, text 17 pt,
  padding 12 x 7. Controls (pills, message field, + button) are glass.
- Follows system light and dark.
- The bottom edge glows while the mic is live, in the style of iOS 26's Siri glow but on the bottom only: a bright thin rim
  that follows the screen's rounded bottom corners, a soft bloom, and a pink/orange/purple/blue/cyan sweep that slides
  sideways along the edge. Rim width, bloom and how far up the sides it reaches follow the microphone level (dimmer while
  only waiting for the wake word). Draw it above the blur.
- Text follows the system text size (Dynamic Type): scale every font from its design size, cap the largest accessibility
  sizes (iOS: up to `accessibility2`) so the controls still fit.
- A time caption appears above the first message and after 30 quiet minutes.
- The + menu holds attachments, Start/Stop Meeting Notes, and the assistant and depth choice.

## 8. Known limits to carry over

- Apps cannot hear phone, FaceTime or VoIP calls on iOS (or most Android versions). Notes after a call are dictated.
- iOS will not start recording from the background. Android needs a foreground service for the same reason.
- Claude Code stores empty thinking blocks; only tool use and text are observable.
- There is no public API for speaker recognition on iOS; "distant voice" filtering is loudness only.
- Apple Notes has no public write API on iPhone; the copy is done by AppleScript on the Mac.
- The channel is plain HTTP/WebSocket inside a private network or Tailscale; do not expose it to the internet.
