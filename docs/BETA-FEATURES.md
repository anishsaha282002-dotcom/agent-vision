# Beta features

Settings → **Beta**. Everything is off by default. The master switch gates all of it: with it off the
app behaves exactly like the base build. Flags live in `ClaudeConfig.beta` (`Models/BetaFeatures.swift`).

| Switch | What it does | Needs | Falls back to |
|---|---|---|---|
| On-device speech recognition | Apple SpeechAnalyzer (iOS 26+) instead of `SFSpeechRecognizer`. Audio heard while the model starts is kept (pre-roll). | iOS 26+, English model (downloads once) | Classic recognizer, automatically, on any error |
| Quick send | A sentence ending in `. ? !` is sent after ~0.9 s of silence instead of the full pause setting. | nothing | the pause setting |
| Quick answers on the phone | Time/date answered exactly in code; greetings, thanks, simple math and well-known facts answered by Apple's on-device model (plain text, `PASS` = not sure). 3 s timeout. Anything about you, memory, the camera, tools, the web, or the Mac always goes to Claude. Logged to the shared activity log as `on-device (beta)`. | iOS 26+, Apple Intelligence | Claude |
| Fast brain (Haiku) | App asks the Mac (`POST /beta/model`, authed) to type `/model haiku` (or `/model default`) into the `visionclaude` tmux session. Only two fixed aliases are accepted. Re-sent on every reconnect. | `channel/server.ts` restarted with this change; session started by `run-mac.sh` | stays on the current model; failure is only logged |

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

## Liquid Glass
`Views/Glass.swift`: iOS 26 `glassEffect` / `GlassEffectContainer` (frosted-material fallback below 26). Tinted bubbles
(you = orange, Ava = indigo), pills, header, input bar, mic button (interactive), banners; soft colour backdrop
when there is no camera picture so the glass has something to refract.

## Researched, not built
- Parakeet streaming ASR + Kokoro TTS on-device via FluidAudio (SPM; Kokoro's espeak dependency is GPL; models download at runtime; needs a device).
- Semantic turn detection (separate model deciding finished vs. paused).
- Full-duplex speech-to-speech models (Moshi-style) — no iOS path yet.
- Location background mode as an extra keep-alive / relaunch trick (needs Always location permission).
- Claude Code `/effort` or fast mode on the Mac session (fast mode is Opus-only and billed as usage credits).

## Measured (macOS 27.2 harness, busy Mac)
- SpeechAnalyzer: transcribed a synthesized sentence with live partial results and punctuation; first start 0.1-4 s.
- On-device model, warm: about 1-1.8 s per answer; cold/loaded: often over the 3 s limit and then correctly hands off to Claude.
- Not built: local TTS (Kokoro / Qwen3-TTS via MLX). Needs a package dependency and a real device; kept out so the base build can't break.

## Testing without a live session
`bun ClaudeVision/tools/test-rig.ts` runs the real channel server on 127.0.0.1:18795 with a temporary HOME and
plays Claude's part. A simulator build of the app reads `VC_HOST`, `VC_PORT`, `VC_TOKEN_FILE`, `VC_BETA` and
`VC_SEND` (see the header of the rig). These hooks are compiled only into DEBUG simulator builds.
