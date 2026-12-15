# Memory bank

Plain Markdown files. Your assistants (Claude, ChatGPT, Gemini) read the notes you allow, and the Agent Vision app
writes notes here: quick notes, meeting notes and a note for each day. It works with Obsidian (open this folder as a
vault) but does not need it.

- `MEMORY.md`: the index. Start here. The "Recent" part at the bottom is kept up to date automatically.
- `Shared Memory.md`: short facts the assistants add for each other ("REMEMBER: ..."). Append-only; edit it freely yourself.
- `People/`, `Projects/`, `Reference/`: yours. Add a note per person, project or topic. The more the assistants can read, the more useful they are.
- `Inbox/`, `Meetings/`, `Daily/`: written by the app. `Archive/`: where old notes are moved by the nightly cleanup.

**Nothing is ever deleted.** Cleanup only moves old notes into `Archive/` and keeps a log in `Archive/maintenance-log.md`.
Do not put passwords or keys in these notes: the assistants can read them.
