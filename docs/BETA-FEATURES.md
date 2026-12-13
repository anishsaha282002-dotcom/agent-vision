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

## Measured (macOS 27.2 harness, busy Mac)
- SpeechAnalyzer: transcribed a synthesized sentence with live partial results and punctuation; first start 0.1-4 s.
- On-device model, warm: about 1-1.8 s per answer; cold/loaded: often over the 3 s limit and then correctly hands off to Claude.
- Not built: local TTS (Kokoro / Qwen3-TTS via MLX). Needs a package dependency and a real device; kept out so the base build can't break.
