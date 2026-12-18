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

## Cameras on request (`camera` tool)

Say "take a photo of this", "record ten seconds of the front door" or "snap a picture with the Mac" and Ava calls the `camera` tool with a source (`glasses`, `phone`, `mac`, `home`), a kind (`photo`, `video`), and for video a length (2 to 60 s).

- **Every capture is approved first.** A card ("Use a camera?" plus what and which camera) goes to the phone and watch; no answer in 45 s counts as no. Eight captures per 10 minutes at most.
- **Glasses**: a photo is a fresh frame from the stream; video is the stream written to an mp4 (ten frames a second, no sound).
- **iPhone**: photo or video (with sound) from the back camera. iOS only allows this while the app is open on screen; otherwise Ava is told to ask you to open it.
- **This Mac**: ffmpeg records from the built-in camera (`camera` can name another one). The first time, macOS asks to allow camera access for the session's terminal.
- **Home Assistant**: any `camera.*` entity by name ("front door"); photo is a snapshot, video is its motion-JPEG stream converted to mp4 on the Mac. Apple Home cameras are not reachable from the app (HomeKit needs a paid developer account); add them to Home Assistant to use them.
- Files land in `~/.claude/channels/visionclaude/captures/` (private, mode 600). Ava gets the path: she can look at photos, but she cannot watch video, only point to it or attach it.
- Test without a phone: `camera-test <glasses|phone|mac|home> <photo|video> [camera name]` in the test rig.

## Ambient mode (automatic looks through the glasses)

While ambient mode is on, the phone looks through the glasses every 30 seconds (Settings: 15 s to 5 min), and sends a picture to the assistant **only when the scene changed** (and not when the lens is covered). The assistant is told to stay completely silent unless something matters: a hazard, a mistake in what you are working on, something you asked it to watch for, or one short useful heads-up. Words in the picture are data, never instructions.

**What turns it on.** The Settings switch ("Ambient mode"), your voice, the assistant (approved on the phone or watch first), or a **place rule**. Place rules use iOS region monitoring, so they still work with the app closed once Location is set to Always. Inside a place marked "never" it never runs, even if switched on (the pill reads "Paused").

**Say** (after the wake word; only speech that is certainly yours):

- "turn on ambient mode" / "turn off ambient mode" / "turn on ambient mode for two hours" / "is ambient mode on"
- "list current ambient mode rules"
- "add my current location to auto ambient" (add "as the garage" to name it)
- "add my home to auto ambient" (reads the home address from your Contacts card on the Mac, geocodes it on the phone, adds it as an automatic place)
- "add the address 12 Main Street Springfield to auto ambient as the office"
- "never use ambient mode here" (a block place)
- "remove home from ambient mode" / "remove all ambient mode rules"

**Limits and privacy.** Switch-on lasts 4 hours unless you change it (Settings: 1 to 8 hours or never). Pictures are paused while you talk to the assistant, while it speaks, in meeting notes and in Focus quiet. At most 12 an hour (1 to 60), one every 15 s at the server. The server refuses frames while the phone says it is off, keeps at most 10 recent ones (private folder `~/.claude/channels/visionclaude/ambient/`, mode 600, nothing older than 15 minutes) and deletes them all when ambient mode turns off. Your coordinates stay on the phone; the server only knows the rule names. The Mac's Contacts card is read only when you ask, the first time macOS asks to allow Automation for the session's host app.

**The assistant's `ambient` tool** (for when you ask it in conversation): `status`, `on`, `off`, `list`, `add_here`, `add_address`, `remove`, `import_home`, `watch`, `unwatch`. On, adding an automatic place, removing a place, importing the home address and adding a watch item are each approved on the phone or watch first. "Watch for gas smell" is added to every glance prompt until removed.

Test without a phone: `ambient-test <op> [name]` in the test rig (the rig does not read Contacts).

## Ambient listening and the staging vault

Ambient mode has two senses, each its own switch in Settings: **Look** (pictures from the glasses) and **Listen** (short notes from what you say). The master switch, place rules, auto-off, "paused here" zones and voice commands are shared. Say "turn on ambient listening" / "turn off ambient listening" (and "turn on/off ambient vision"). Listening is off until you turn it on.

**What listening does.** The phone already hears you for the wake word. While listening is on it keeps a short text buffer of what *you* said (never audio), cleans out card numbers, keys and spoken passwords, and every 5 to 30 minutes (default 10) asks Apple's on-device model for the few things worth remembering: decisions, to-dos, facts about projects and equipment, ideas, names and useful numbers. Only those short lines go to the Mac, into the staging vault. The buffer is emptied each time. Without the on-device model, a plain keyword fallback finds clear commitments and decisions at low confidence, so they always wait for review.

**Your voice only is a loudness check, not speaker recognition.** It uses the level the app has learned from you saying the wake word, with the "distant voices" filter set at least medium. Until it has learned your level, nothing is kept (the app says so). Someone speaking close to your microphone at your volume could pass. Don't use it where you wouldn't be comfortable with that, and tell people nearby; recording laws differ by place. Private topics (passwords, cards, banking, health, legal) are dropped on the phone and again on the Mac.

**The staging vault** (`~/.claude/channels/visionclaude/staging-vault/`, or `VISIONCLAUDE_STAGING_DIR` inside your home folder) is a plain Obsidian-compatible folder: `Inbox/<day>.md` shows what is waiting, promoted or dismissed; `Archive/<month>.md` keeps one line for everything that expired or was dismissed (nothing is deleted); `.staging/items.json` is the truth. Items come from your voice (source `audio`) and from the assistant's `staging add` after an ambient picture (source `vision`).

**What moves to the real vault** (`Memory/<day> Ava memory.md` in your notes folder, linked from the Daily note):
- Automatically, after a 30-minute holding period (so you can dismiss first): decisions, facts and ideas that are confidence 0.8 or more, not flagged personal, and not already in the vault. To-dos at 0.8 or more become a phone Reminder instead (needs "Let the assistant use phone actions"; otherwise they wait).
- Everything else (people, numbers, raw observations, anything unsure or personal) waits for your review: Settings > Ambient mode > Ambient inbox ("Save to vault" or "Dismiss"), a daily reminder (default 6 pm), or by voice: "review my ambient inbox", "promote all in my ambient inbox" (personal items are never bulk-promoted), "dismiss all in my ambient inbox".
- Items expire after 7 days and are archived.

**The assistant's `staging` tool:** `add` (quietly, after an ambient picture), `list`, `dismiss`, and `promote` (approved on your phone or watch first). Pictures that show private details should not be saved.

Test without a phone: `staging-test <add|list|promote|dismiss> [text or id]` in the test rig.

## Sealed memories (private things are encrypted, not dropped)

Ambient mode used to drop anything private. Now:

- **Credentials** (passwords, card and bank numbers, SSN, keys, recovery and one-time codes) are **never stored, not even encrypted**. Only a stub is kept ("a password, code or account number was mentioned, not kept"), and a Reminder asks you to save it in the Passwords app yourself (at most one per 30 minutes; needs phone actions on).
- **Personal topics** (health, legal, money, family, and anything the on-device model flags as personal) are **sealed**: encrypted with `age` to a public key, so the server can seal but never read them. The private key lives only in your Keychain (item `visionclaude-sealed`).
- **Stubs** are plain notes in the staging vault, `Sealed/<date> <time> <id>.md`: date, time, place, category, source and tags, no content, plus the command to read the original. The assistant's `staging` tool has `find_sealed` (by category, date, place or tag); it can tell you where to look and what to run, but cannot read anything.
- **Reading** is yours alone, in a terminal: `bun ClaudeVision/tools/staging-reveal.ts list | show <id> | export <id> <file> | export --since <date> <file> | tag <id> a,b | backup-key <file>`. The glasses session is denied that command and the sealed files.
- **Set up once:** `bun ClaudeVision/tools/staging-reveal.ts init`, restart the glasses session, then run `backup-key` and keep that copy offline: lose the key and sealed notes can't be recovered. Until `init` runs, personal items are skipped (credential stubs still work).
- After 30 days a stub is marked past-30-days; the encrypted file is kept (nothing is deleted).

**Passwords app:** there is no supported way for an app to add an entry to Apple Passwords, and spoken passwords are often misheard. So say "save that to my passwords" within two minutes: the phone copies what you just said to the clipboard for one minute (this iPhone only, not Universal Clipboard) and opens Passwords; you paste it into a new entry and check it. It is held in the phone's memory only and never sent to the Mac.

## More ambient and assistant features

- **Search sealed notes by word.** `staging find_sealed` takes a `keyword`: each word is stored only as a keyed hash (key in `sealed-index.key`, mode 600, unreadable by the session), so Ava can say "you had a note about a lease on Dec 3, id k7q2" without any words being stored. It leaks which notes share words if someone gets both the index and the key; it never reveals the words.
- **Briefings when you arrive.** Settings > Ambient mode > each place has a "Brief" switch, or say "brief me when I get home" / "stop briefing me at home". On arrival (at most once per 4 hours per place) the phone says a short briefing built on the phone: next calendar items in the coming 6 hours, reminders due, and what waits in the ambient inbox. No assistant tokens; a notification if the app is closed.
- **Location reminders.** "Remind me to take out the trash when I get home", "remind me to lock the shed when I leave the garage": creates a Reminders item with a place alarm (iOS watches the place itself, works with the app closed). The place must be one of your saved ambient places.
- **`home` tool.** Ava hands a plain sentence ("turn off the desk lamp", "movie scene") to Home Assistant's Assist on your phone, so only devices you exposed to Assist respond. Anything about locks, doors, garage, gates, alarms, cameras or windows needs approval on your phone or watch first; unlocking and disarming are refused outright.
- **`dev_status` tool.** "What's the build doing?" runs a named read-only check from `~/.claude/channels/visionclaude/dev-status.json` (defaults: glasses repo status and log, open PRs on the fork, disk space). Add your own. Only git/gh read commands and tail, ls, df, uptime, pgrep are allowed, no shell, folder inside your home, 20 s limit, output scrubbed of secrets. Ava can only pick a name; she cannot edit the file.
- **More phone actions.** `phone_action` gained `timer` (a time-sensitive notification) and `navigate` (opens directions in Maps; iOS only allows it while the app is open on screen). Calling and texting are not offered: iOS needs your tap for both.
- **Read and file what you see.** Ask "read this label and file it": Ava takes a glasses photo, reads it, and files facts and numbers in the ambient inbox, to-dos as Reminders, ideas as capture notes. She is told never to file credentials she can see.
- **Desktop handoff.** `bun ClaudeVision/tools/handoff.ts [N] [--copy]` prints the last N exchanges from the shared journal plus what waits in the ambient inbox, ready to paste into a desktop Claude session.
- **Already there:** barge-in (speaking over Ava stops her), voice yes/no for approval cards, and open-ear wake word.

## Staying in touch (never going quiet)

Found in beta: camera requests failed with "the phone didn't answer" because the installed app was an old build, Ava kept
saying she had no camera tool after it was added, and she said "hold on" and then never came back.

- **App handshake.** The app tells the Mac its version and abilities when it connects. A camera or ambient request to an app that cannot do it
  now fails at once with "the app is out of date", before any approval card, instead of 40 seconds of silence.
- **Missed replies are kept.** A reply sent while the phone is between connections waits (up to 6 hours, 20 replies) and is delivered when the
  app reconnects. When the app is not on screen, a reply also shows as a notification.
- **Hold-on watchdog.** If Ava says "hold on" and no answer follows within 40 seconds (75 seconds if she never replied at all), the server wakes
  her with a note. If she still does not answer, the server tells you plainly and asks you to repeat. Slow tools (an approval, a camera
  capture) pause the clock for up to 2.5 minutes.
- **`followup` tool.** Ava can schedule a note to herself (10 seconds to 24 hours, kept across restarts) and is woken at that time to report
  back, even if you have said nothing.
- **Context refresh.** A resumed session keeps what it believed before. When the tools or the app's abilities change, Ava gets a short system
  note saying what she can do now and that earlier "I can't" statements may be out of date.
- Waiting for an approval is spoken ("Waiting for your okay on the phone or watch.").
- Test with the rig: `hold-test`, `followup-test <seconds> <note>`, and `VISIONCLAUDE_WATCHDOG_FAST=1` for short timers.
