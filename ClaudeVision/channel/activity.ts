// What the assistant did while working on a request (tools used, notes it made to itself, reasoning), so the
// app can show it folded away between the chat bubbles. The spoken answer is not part of this.
// For Claude it is read from the glasses session's own transcript file; ChatGPT and Gemini report theirs directly.
import { existsSync, readdirSync, readFileSync, statSync, openSync, readSync, closeSync } from 'fs'
import { homedir } from 'os'
import { basename, join } from 'path'
import { redact } from './notes'

export type Step = { kind: 'thinking' | 'tool' | 'note'; title: string; detail?: string }

const short = (s: unknown, n = 160) => redact(String(s ?? '').replace(/\s+/g, ' ').trim()).slice(0, n)

/** A plain-words step for a Claude tool call, or null for plumbing that isn't worth showing. */
export function toolStep(name: string, input: any): Step | null {
  if (!name || /visionclaude__reply$/.test(name) || name === 'ToolSearch') return null
  const i = input ?? {}
  switch (name) {
    case 'Read': return { kind: 'tool', title: `Reading ${basename(String(i.file_path ?? 'a file'))}` }
    case 'Grep': return { kind: 'tool', title: 'Searching notes', detail: short(i.pattern) }
    case 'Glob': return { kind: 'tool', title: 'Looking for files', detail: short(i.pattern) }
    case 'Bash': return { kind: 'tool', title: 'Running a command', detail: short(i.command) }
    case 'Edit': case 'Write': return { kind: 'tool', title: `Editing ${basename(String(i.file_path ?? 'a file'))}` }
    case 'WebSearch': return { kind: 'tool', title: 'Searching the web', detail: short(i.query) }
    case 'WebFetch': return { kind: 'tool', title: 'Reading a web page', detail: short(i.url) }
  }
  const mcp = name.match(/^mcp__(.+?)__(.+)$/)
  if (mcp) return { kind: 'tool', title: `Using ${mcp[2].replace(/_/g, ' ')}`, detail: mcp[1].replace(/_/g, ' ') }
  return { kind: 'tool', title: name }
}

/** Steps contained in one line of a Claude session transcript. */
export function stepsFromLine(line: string): Step[] {
  let d: any
  try { d = JSON.parse(line) } catch { return [] }
  if (d?.type !== 'assistant' || !Array.isArray(d.message?.content)) return []
  const out: Step[] = []
  for (const b of d.message.content) {
    if (b.type === 'tool_use') { const s = toolStep(b.name, b.input); if (s) out.push(s) }
    else if (b.type === 'thinking' && String(b.thinking ?? '').trim()) out.push({ kind: 'thinking', title: 'Thought', detail: short(b.thinking, 600) })
    else if (b.type === 'text') {
      const t = String(b.text ?? '').trim()
      // Text the model wrote outside the reply tool is for itself, not for the user.
      if (t && !/^no response requested\.?$/i.test(t)) out.push({ kind: 'note', title: 'Note to self', detail: short(t, 600) })
    }
  }
  return out
}

/** Follows the Claude session file and reports new steps while a request is being worked on. */
export class ClaudeActivity {
  private file = ''
  private offset = 0
  private rest = ''
  private timer: ReturnType<typeof setInterval> | null = null

  constructor(private stateDir: string, private active: () => boolean, private emit: (s: Step) => void,
              private root = join(homedir(), '.claude', 'projects')) {}

  private locate(): string {
    let sid = ''
    try { sid = readFileSync(join(this.stateDir, 'claude-session-id'), 'utf8').trim() } catch { return '' }
    if (!sid) return ''
    try {
      for (const dir of readdirSync(this.root)) {
        const f = join(this.root, dir, `${sid}.jsonl`)
        if (existsSync(f)) return f
      }
    } catch {}
    return ''
  }

  private poll(): void {
    try {
      const f = this.file && existsSync(this.file) ? this.file : this.locate()
      if (!f) return
      const size = statSync(f).size
      if (f !== this.file) { this.file = f; this.offset = size; this.rest = ''; return }   // start at the end: no backlog
      if (size < this.offset) { this.offset = size; this.rest = ''; return }              // file was replaced
      if (size === this.offset) return
      const fd = openSync(f, 'r')
      const buf = Buffer.alloc(Math.min(size - this.offset, 1_000_000))
      readSync(fd, buf, 0, buf.length, this.offset)
      closeSync(fd)
      this.offset += buf.length
      const text = this.rest + buf.toString('utf8')
      const lines = text.split('\n')
      this.rest = lines.pop() ?? ''
      for (const line of lines) if (this.active()) for (const s of stepsFromLine(line)) this.emit(s)
    } catch {}
  }

  start(): void { if (!this.timer) this.timer = setInterval(() => this.poll(), 700) }
  stop(): void { if (this.timer) clearInterval(this.timer); this.timer = null }
}

/** Reasoning the model wrote inside <think> tags is a step, not something to say out loud. */
export function splitThoughts(text: string): { spoken: string; thoughts: string[] } {
  const thoughts: string[] = []
  const spoken = text.replace(/<think(?:ing)?>([\s\S]*?)<\/think(?:ing)?>/gi, (_m, inner) => {
    const t = String(inner).replace(/\s+/g, ' ').trim()
    if (t) thoughts.push(redact(t).slice(0, 600))
    return ''
  }).trim()
  return { spoken, thoughts }
}
