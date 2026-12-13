# Making the glasses assistant faster and more natural: exploration plan

Written 2026-12-12. Goal: get Ava on the Meta glasses closer to the feel of Meta AI / ChatGPT voice (fast first sound, natural voice, no awkward gaps), while keeping Claude, the brain vault and Mac tools behind her.

Confidence notes: numbers marked (project) are the project's own claims; (blog) are secondary sources; (measured) are from our logs. Nothing here was benchmarked on the phone yet except where stated.

## 1. Where the delay comes from today (measured from phone + server logs)

| Step | Observed | Notes |
|---|---|---|
| Pause before sending | 2.0 s | `speechPauseThreshold`, slider in Settings |
| Claude reply (channel `reply` tool) | 2 to 8 s typical, one 30 s outlier | Sonnet 5.5, ~74k tokens of session context, non-streaming tool call |
| Speaking | after the whole reply arrives | Apple TTS starts only when the full text is there |
| Camera | stream errors on first start sometimes; fixed with one retry; idle timeout 25 s | |

Already fixed this session: glasses source started at launch, retry backoff (a 60 s retry bug), conversation window (25 s without wake word), wake word at end of sentence, latency logging (`[Latency]` lines), real device snapshot logging.

## 2. Options, cheapest first

1. **Switch the glasses session to Haiku 5.5** (one-line change in `always-on/run-mac.sh`, restart). Likely the biggest single gain for short spoken replies. Trade-off: less careful answers.
2. **Shorter pause + smarter turn detection.** Lower `speechPauseThreshold` to about 1.2 to 1.5 s; later use a model-based end-of-turn detector.
3. **Streaming voice output** so Ava starts talking while the reply is still being written. Needs a streaming path (the channel `reply` tool is whole-message).
4. **Apple on-device model (iOS 27 Foundation Models)** as a fast first tier for simple requests; anything harder goes to Claude. No latency numbers found yet. iOS 27 can also route the same interface to Claude in the cloud.
5. **Direct Anthropic API fast path** from the phone or Mac for everyday chat (Haiku, streaming), with the Claude Code session only for real tool tasks. Biggest redesign, biggest gain.

## 3. Local open-source models worth testing (verified at least against project pages)

Voice output (replacing ElevenLabs, free, on the phone)
- **Phonon 31m** (Gradium): 64 MB, English, Apache 2.0 weights. README reports 22x real time and under 20 ms to first audio on an iPhone 16 Pro (project). 40m model is non-commercial. https://gradium.ai/phonon , https://huggingface.co/blog/phonon-tts
- **Kokoro 82M**: runs via CoreML on the Neural Engine in Soniqo's Swift package; about 0.08x real time on iPhone 16 Pro (blog). https://github.com/soniqo/speech-swift
- **Qwen3-TTS 0.6B / 1.7B** (Apache 2.0, 10 languages, 97 to 101 ms first packet on a GPU per its report). iPhone: MLX builds exist (4-bit 0.6B), but the only iPhone number found was 4.07x slower than real time for voice cloning on an iPhone 17 Pro Max (heise, Echovo). Stretch candidate. https://arxiv.org/html/2601.15621v1
- No Qwen4 text-to-speech found. Qwen4 so far is language models (Qwen4-Max API-only; Qwen4-35B-A3B open weights, too large for a phone). Alibaba's speech line is "Qwen-Audio-3.1" (secondary sources, unconfirmed).

Listening
- **Apple SpeechAnalyzer (iOS 26+)**: built in, free, streaming volatile results; faster than Whisper in tests, accuracy results conflict; some early reports of slow first results. Phone runs iOS 27.
- **Parakeet** (NVIDIA) via Soniqo CoreML; **Whistle** (Cactus, 16.9 MB) license and iPhone numbers unconfirmed; Phonon-2 (164 MB) claims low WER.

Full conversation (speech-to-speech, like ChatGPT voice)
- NVIDIA **PersonaPlex-7B**, **Nemotron VoiceChat 11B** (runs on a MacBook with Soniqo, native MCP tool calling), Haru-4B. GPU or Mac class, not phone class. Would make the voice model the "front brain" with Claude for heavy tasks.

## 4. Siri-first idea (built as a separate app: `ava-siri`)

- Siri cannot hear the Ray-Ban glasses (Meta owns that mic path), and apps cannot invoke Siri. App Intents is one-way: Siri calls our app.
- So: glasses voice stays in VisionClaude; phone / AirPods / Watch get Siri-first via App Intents that call `POST /ask` on the Mac gateway (added to `channel/server.ts`).
- Open risk: Siri decides which intent runs; there is no documented "send anything I can't handle to my app" fallback. Test needed on the phone.

## 5. Proposed phases

1. Haiku switch + pause threshold change; measure with `[Latency]` logs. (hours)
2. In-app bake-off screen: STT (SpeechAnalyzer vs Parakeet vs Whistle) x TTS (Phonon vs Kokoro vs Apple Premium vs Qwen3-TTS 0.6B), logging time to first sound and word accuracy on our own sentences. (a day)
3. Streaming speech out + on-device first tier (Foundation Models) with escalation to Claude. (days)
4. Optional direct API fast path / speech-to-speech on the Mac. (a week+)
5. Ava-Siri: grow the intent list; decide which tools the Siri-facing session may use (security review first).

## 6. Decisions needed

- Haiku vs Sonnet for the live glasses session.
- Which paid cloud pieces are acceptable (none required for phases 1 to 3).
- Which Mac tools the Siri/glasses sessions may use (today: read-only vault, one shared memory file).

## 7. Sources
- https://www.coval.ai/blog/lowest-latency-voice-ai-stack
- https://dev.to/jays_tech/i-benchmarked-the-voice-ai-stack-in-may-2026-what-actually-holds-up-in-production-3fmn
- https://deepgram.com/blog/real-time-voice-ai-stack-agents-architecture-guide
- https://www.macrumors.com/2025/06/18/apple-transcription-api-faster-than-whisper/
- https://developer.apple.com/wwdc26/guides/ios/ , https://developer.apple.com/news/?id=gdk2umrf
- https://github.com/Blaizzy/mlx-audio-swift , https://heise.de/-11172097
- YouTube demos (not watched, titles/descriptions only): Nemotron VoiceChat on a MacBook https://www.youtube.com/watch?v=6LCxSnIMB-M ; Qwen3-TTS vs ElevenLabs https://www.youtube.com/watch?v=TFgCoMg3tyE ; Whistle https://www.youtube.com/watch?v=msUnOp6BjxU
