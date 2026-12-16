# Beta features

Settings → **Beta**. Everything is off by default. The master switch gates all of it: with it off the
app behaves exactly like the base build. Flags live in `ClaudeConfig.beta` (`Models/BetaFeatures.swift`).

| Switch | What it does | Needs | Falls back to |
|---|---|---|---|
| On-device speech recognition | Apple SpeechAnalyzer (iOS 26+) instead of `SFSpeechRecognizer`. Audio heard while the model starts is kept (pre-roll). | iOS 26+, English model (downloads once) | Classic recognizer, automatically, on any error |
| Quick send | A sentence ending in `. ? !` is sent after ~0.9 s of silence instead of the full pause setting. | nothing | the pause setting |
| Quick answers on the phone | Time/date answered exactly in code; greetings, thanks, simple math and well-known facts answered by Apple's on-device model (plain text, `PASS` = not sure). 3 s timeout. Anything about you, memory, the camera, tools, the web, or the Mac always goes to Claude. Logged to the shared activity log as `on-device (beta)`. | iOS 26+, Apple Intelligence | Claude |
| ~~Fast brain (Haiku)~~ | Removed: typing `/model` also saved the choice as the Mac's default for every new Claude Code session. Replaced by Fast / Balanced / Deep in the chat header (see README, "Providers"). | n/a | n/a |

Log lines to look for (Documents/visionclaude.log): `[Beta] active: ...`, `[Beta] Hearing: ...`,
`[Beta] SpeechAnalyzer failed/unavailable ...`, `[Beta] Quick answer on-device in N ms`,
`[Beta] Quick answers: passing to Claude`, `[Beta] Session model → ...`.

## Added in round 2

| Switch | What it does | Verified |
|---|---|---|
| Smart pause | Waits up to 1 s longer when the sentence ends in "and / so / the / to…" or a comma. | unit tests |
| Brief spoken answers | Appends a one-line voice hint asking Claude for 1-2 sentences. | wiring only |
| Say "one sec" when Claude is slow | After 5 s with no reply, speaks a short filler. | wiring only |
| Fast first reply | Hint asks Claude to reply twice: short acknowledgement, then the answer. Apple TTS queue now ends "speaking" only after the last utterance. | wiring only |
| Interrupt by talking | 0.4 s sustained-energy detector while a reply plays; only arms with a headset or glasses mic (no echo cancellation on the phone speaker). The last ~1 s of audio is replayed into the new recognition. | detector unit tests; **needs a real device** |
| Lock screen & AirPods control | Silent looping audio (keeps the app from being suspended), Now Playing card, play/pause remote commands act as the talk button. | builds; **needs a real device** |
| Offline alert | Time-sensitive local notification if the Mac connection drops while the app is backgrounded. | builds |

## Background (always on, not a switch)
- After a call, Siri, alarm or media-services reset the audio session is re-taken and listening restarts
  (previously the app stayed deaf until reopened; the "interruption ended" signal had no listener).
- 20 s watchdog restarts a mic that is idle when it shouldn't be (not if you paused it yourself).
- Short background-task grace periods around sending a request and around recovery.
- Existing: `audio` + Bluetooth background modes, one long-lived `.playAndRecord` session started in the foreground.
- iOS rule to know: recording can *continue* in the background but cannot be *started* from it; keep the app alive
  rather than relying on relaunch.

## Liquid Glass and the screen (updated 2026-12-15)
`Views/Glass.swift`: iOS 26 `glassEffect` / `GlassEffectContainer` for the controls (pills, message field, + button, mic
button, banners); a frosted-material fallback below iOS 26. Chat bubbles are solid like iMessage. The thread runs edge to
edge under the controls with `safeAreaBar` + `scrollEdgeEffectStyle(.soft)` on iOS 26 (a tint-free material mask below).
The system's Clear/Tinted Liquid Glass setting (iOS 26.1) applies to the system glass. The app follows system light and dark.
`Views/ListeningGlow.swift`: colour glow along the bottom edge, height follows the mic level.

## Added later (not behind the Beta switch)
Provider choice (Claude, ChatGPT, Gemini) and depth, one named thread each; attachments; background-connection fixes;
Background Voices (distant-voice filter, stay-silent hint, learning); quick notes, meeting notes, calendar prompts,
post-call notes, Reminders and Calendar by voice, Daily vault note, Apple Notes copy; scroll-back, long-press Reply,
activity rows. See the README and [PORTING.md](PORTING.md).

## Researched, not built
- Parakeet streaming ASR + Kokoro TTS on-device via FluidAudio (SPM; Kokoro's espeak dependency is GPL; models download at runtime; needs a device).
- Semantic turn detection (separate model deciding finished vs. paused).
- Full-duplex speech-to-speech models (Moshi-style) — no iOS path yet.
- Location background mode as an extra keep-alive / relaunch trick (needs Always location permission).
- Claude Code `/effort` or fast mode on the Mac session (fast mode is Opus-only and billed as usage credits).
- Apple `SpeechDetector` (voice activity inside SpeechAnalyzer) in place of the loudness check, and `SoundAnalysis` (speech vs
  music vs crowd) as a "busy room" signal. Foundation Models as an on-device "is this for me?" check so background speech never
  leaves the phone (today that check goes to the assistant).

## Measured (macOS 27.2 harness, busy Mac)
- SpeechAnalyzer: transcribed a synthesized sentence with live partial results and punctuation; first start 0.1-4 s.
- On-device model, warm: about 1-1.8 s per answer; cold/loaded: often over the 3 s limit and then correctly hands off to Claude.
- On-device meeting summary (same model, structured output): a short meeting in a few seconds; about 8,000 characters in about 21 s via chunking.
- Not built: local TTS (Kokoro / Qwen3-TTS via MLX). Needs a package dependency and a real device; kept out so the base build can't break.

## Testing without a live session
`bun ClaudeVision/tools/test-rig.ts` runs the real channel server on 127.0.0.1:18795 with a temporary HOME and
plays Claude's part. A simulator build of the app reads `VC_HOST`, `VC_PORT`, `VC_TOKEN_FILE`, `VC_BETA` and
`VC_SEND` (see the header of the rig, and [PORTING.md](PORTING.md) for the full list). These hooks are compiled only into
DEBUG simulator builds.

## Personal details Ava may say aloud (`personal_info`)

A small encrypted file of facts you approved to be spoken (preferred name, coffee order, sizes). It is separate from any
main profile or vault, has its own `age` key (macOS Keychain item `visionclaude-ava-personal`), and the glasses session
can only read it through one tool, `personal_info(topic)`. There is no write path from the session.

- Set up and edit in a terminal: `bun ClaudeVision/tools/ava-personal.ts init | edit | add | remove | list | check`.
  `list` and `check` never print the text. `remove` keeps the previous encrypted version as `ava-personal.md.age.bak`.
- Entry format: `## Title`, `speak: yes` or `speak: confirm`, optional `also: other names`, then the text (500 characters max).
  Entries without a speak line are never returned. `confirm` entries wait up to 45 s for an Approve on the phone or watch.
- No secrets: saving is refused for text that looks like a password, key, code, card, bank, ID or Social Security number.
- Server side: 10 lookups per 10 minutes, the log records the topic and result (never the text), and the tool only exists
  once the file does. Without the key (Keychain locked) lookups fail closed.
- This is scoping, not a sandbox: another process running as you could still read the Keychain item.
