// Notes the phone sends: quick one-line notes and finished meeting notes. Plain Markdown files in a
// folder you choose (works as an Obsidian vault or inbox, and needs no Obsidian). Audio never reaches
// the server; the phone sends text only. Everything is scrubbed of obvious secrets before it is written.
import { appendFileSync, chmodSync, existsSync, mkdirSync, readFileSync, readdirSync, realpathSync, statSync, writeFileSync } from 'fs'
import { homedir } from 'os'
import { basename, dirname, isAbsolute, join, resolve, sep } from 'path'

const MAX_TEXT = 2000
const MAX_ITEMS = 30
const MAX_ITEM = 400
const MAX_FILE = 100_000
/** Folders under the home directory that notes must never be written to. */
const FORBIDDEN = ['.ssh', '.gnupg', '.aws', '.claude', '.config', '.kube', '.docker', 'Library', '.Trash']

function luhn(digits: string): boolean {
  let sum = 0
  for (let i = 0; i < digits.length; i++) {
    let d = Number(digits[digits.length - 1 - i])
    if (i % 2 === 1) { d *= 2; if (d > 9) d -= 9 }
    sum += d
  }
  return sum % 10 === 0
}

/** Removes things that look like card numbers, ID numbers, keys and spoken passwords. */
export function redact(text: string): string {
  return text
    .replace(/\b\d(?:[ -]?\d){12,18}\b/g, m => { const d = m.replace(/\D/g, ''); return d.length >= 13 && d.length <= 19 && luhn(d) ? '[card number]' : m })
    .replace(/\b\d{3}-\d{2}-\d{4}\b/g, '[ID number]')
    .replace(/\b(?:sk|pk|rk)-[A-Za-z0-9_-]{16,}\b/g, '[secret]')
    .replace(/\bgh[pousr]_[A-Za-z0-9]{20,}\b/g, '[secret]')
    .replace(/\bAKIA[0-9A-Z]{16}\b/g, '[secret]')
    .replace(/\bxox[baprs]-[A-Za-z0-9-]{10,}\b/g, '[secret]')
    .replace(/\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b/g, '[secret]')
    .replace(/\b[A-Za-z0-9+/=_-]{40,}\b/g, '[secret]')
    .replace(/\b(password|passcode|pin|secret|api key|token)(\s*(?:is|:|=)?\s+)(\S+)/gi, '$1$2[hidden]')
}

function clean(s: unknown, max: number): string {
  return redact(String(s ?? '').replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, '').trim().slice(0, max))
}

function list(v: unknown): string[] {
  return Array.isArray(v) ? v.slice(0, MAX_ITEMS).map(x => clean(x, MAX_ITEM)).filter(Boolean) : []
}

function pad(n: number): string { return String(n).padStart(2, '0') }
function dateOf(d: Date): string { return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}` }
function timeOf(d: Date): string { return `${pad(d.getHours())}:${pad(d.getMinutes())}` }

export type DayDigest = {
  day?: string
  agenda?: { title?: string; start?: string; end?: string; location?: string }[]
  done?: string[]
  due?: string[]
}

export type MeetingNote = {
  title?: string; summary?: string; decisions?: string[]; actionItems?: string[]; openQuestions?: string[]
  attendees?: string[]; minutes?: number; appleNotes?: boolean; startedAt?: string; transcript?: string; source?: string
}

const BLOCK_START = '<!-- agent-vision:day -->'
const BLOCK_END = '<!-- /agent-vision:day -->'

export class Notes {
  constructor(private stateDir: string, private envDir: string) {}

  private get settingsFile(): string { return join(this.stateDir, 'notes.json') }

  /** The folder in use: chosen in the app, else VISIONCLAUDE_NOTES_DIR, else a folder in the state dir. */
  get dir(): string {
    try {
      const d = JSON.parse(readFileSync(this.settingsFile, 'utf8')).dir
      if (typeof d === 'string' && d && !this.problem(d)) return d
    } catch {}
    if (this.envDir && !this.problem(this.envDir)) return this.envDir
    return join(this.stateDir, 'notes')
  }

  /** Why a folder can't be used, or '' when it can. Notes stay inside your home folder, away from keys and settings. */
  problem(dir: string): string {
    if (!isAbsolute(dir)) return 'the folder must be a full path'
    const home = realpathSync(homedir())
    const under = (p: string, root: string) => p === root || p.startsWith(root + sep)
    // Resolve symlinks in the part that exists, so a link can't hide where the folder really is.
    let target = resolve(dir)
    const rest: string[] = []
    while (!existsSync(target) && dirname(target) !== target) { rest.unshift(basename(target)); target = dirname(target) }
    target = join(realpathSync(target), ...rest)
    let st = resolve(this.stateDir)
    try { st = realpathSync(st) } catch {}
    const state = join(st, 'notes')
    if (!under(target, home) && !under(target, state)) return 'the folder must be inside your home folder'
    if (target === home) return 'choose a folder inside your home folder, not the home folder itself'
    const rel = target.slice(home.length + 1).split(sep)
    if (under(target, home) && FORBIDDEN.includes(rel[0]) && !under(target, state)) return `${rel[0]} can't be used for notes`
    return ''
  }

  setDir(dir: string): string {
    const why = this.problem(dir)
    if (why) return why
    try {
      mkdirSync(dir, { recursive: true, mode: 0o700 })
      const again = this.problem(realpathSync(dir))   // a symlink must not lead somewhere forbidden
      if (again) return again
      mkdirSync(this.stateDir, { recursive: true })
      writeFileSync(this.settingsFile, JSON.stringify({ dir }), { mode: 0o600 })
      return ''
    } catch (e) { return e instanceof Error ? e.message : String(e) }
  }

  private dailyFile(day: string): string {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) throw new Error('bad date')
    const folder = join(this.dir, 'Daily')
    mkdirSync(folder, { recursive: true, mode: 0o700 })
    return join(folder, `${day}.md`)
  }

  private ensureDaily(day: string): string {
    const file = this.dailyFile(day)
    if (!existsSync(file)) {
      writeFileSync(file, `---\ndate: ${day}\ntype: daily\ntags: [daily]\n---\n\n# ${day}\n\n${BLOCK_START}\n${BLOCK_END}\n\n## Captured\n`, { mode: 0o600 })
    }
    return file
  }

  /** The agenda and reminders for a day, written between markers so everything else in the note is left alone. */
  daily(d: DayDigest, now = new Date()): string {
    const day = String(d.day ?? dateOf(now))
    const file = this.ensureDaily(day)
    const time = (iso?: string) => { const t = iso && !Number.isNaN(Date.parse(iso)) ? new Date(iso) : null; return t ? timeOf(t) : '' }
    const agenda = (d.agenda ?? []).slice(0, 60).map(a => {
      const when = [time(a.start), time(a.end)].filter(Boolean).join('–')
      const where = clean(a.location, 80)
      return `- ${when ? when + ' ' : ''}${clean(a.title || 'Event', 120)}${where ? ` (${where})` : ''}`
    })
    const done = list(d.done).map(t => `- [x] ${t}`)
    const due = list(d.due).map(t => `- [ ] ${t}`)
    const block = [BLOCK_START,
      '## Agenda', ...(agenda.length ? agenda : ['- Nothing on the calendar']),
      ...(done.length || due.length ? ['', '## Reminders', ...due, ...done] : []),
      BLOCK_END].join('\n')
    let text = readFileSync(file, 'utf8')
    const a = text.indexOf(BLOCK_START), b = text.indexOf(BLOCK_END)
    text = a >= 0 && b > a ? text.slice(0, a) + block + text.slice(b + BLOCK_END.length)
      : text.replace(/\n## Captured/, `\n${block}\n\n## Captured`)
    writeFileSync(file, text.slice(0, MAX_FILE), { mode: 0o600 })
    return file
  }

  /** Finds notes by words in the title or text (case-insensitive, all words must appear). With no query: the newest notes. */
  search(query: string, limit = 8): { path: string; title: string; snippet: string; modified: number }[] {
    const root = this.dir
    const words = query.toLowerCase().split(/\s+/).filter(w => w.length > 1).slice(0, 6)
    const found: { path: string; title: string; snippet: string; modified: number; score: number }[] = []
    let seen = 0
    const walk = (dir: string, depth: number) => {
      if (depth > 4 || seen > 3000) return
      let entries: import('fs').Dirent[]
      try { entries = readdirSync(dir, { withFileTypes: true }) } catch { return }
      for (const e of entries) {
        if (e.name.startsWith('.') || e.isSymbolicLink()) continue
        const full = join(dir, e.name)
        if (e.isDirectory()) { walk(full, depth + 1); continue }
        if (!e.name.endsWith('.md')) continue
        seen++
        try {
          const st = statSync(full)
          if (st.size > 200_000) continue
          const text = readFileSync(full, 'utf8')
          const hay = (e.name + '\n' + text).toLowerCase()
          if (!words.every(w => hay.includes(w))) continue
          const title = e.name.replace(/\.md$/, '')
          const at = words.length ? hay.indexOf(words[0]) - e.name.length - 1 : 0
          const body = text.replace(/^---[\s\S]*?---\s*/, '')
          const from = Math.max(0, (at < 0 ? 0 : at) - 60)
          const snippet = redact(body.slice(from, from + 240).replace(/\s+/g, ' ').trim())
          const score = words.reduce((n, w) => n + (title.toLowerCase().includes(w) ? 3 : 1), 0)
          found.push({ path: full.slice(root.length + 1), title, snippet, modified: st.mtimeMs, score })
        } catch {}
      }
    }
    walk(root, 0)
    return found.sort((a, b) => b.score - a.score || b.modified - a.modified).slice(0, Math.min(Math.max(limit, 1), 50)).map(({ score, ...r }) => r)
  }

  /** A line in the day's note linking to what was captured, as an Obsidian link from the vault root. */
  private captured(target: string, label: string, now: Date): void {
    try {
      const file = this.ensureDaily(dateOf(now))
      const rel = target.startsWith(this.dir + '/') ? target.slice(this.dir.length + 1).replace(/\.md$/, '') : ''
      if (!rel) return
      const line = `- ${timeOf(now)} [[${rel}|${label.replace(/[\[\]|]/g, '')}]]`
      const text = readFileSync(file, 'utf8')
      if (text.includes(`[[${rel}|`)) return
      appendFileSync(file, (text.endsWith('\n') ? '' : '\n') + line + '\n')
    } catch {}
  }

  /** One line appended to today's inbox note. */
  quick(text: string, now = new Date()): string {
    const line = clean(text, MAX_TEXT).replace(/\s*\n+\s*/g, ' ')
    if (!line) throw new Error('empty note')
    const folder = join(this.dir, 'Inbox')
    mkdirSync(folder, { recursive: true, mode: 0o700 })
    const file = join(folder, `${dateOf(now)}.md`)
    if (!existsSync(file)) writeFileSync(file, `# Notes ${dateOf(now)}\n\n`, { mode: 0o600 })
    appendFileSync(file, `- ${timeOf(now)} · ${line}\n`)
    try { chmodSync(file, 0o600) } catch {}
    this.captured(file, 'Quick notes', now)
    return file
  }

  /** A short-term memory that passed review (or was safe to move on by itself): one line in that day's "Ava memory" note. */
  memory(m: { id: string; kind: string; text: string; source: string; place?: string; ts: number }): string {
    const at = new Date(Number.isFinite(m.ts) ? m.ts : Date.now())
    const folder = join(this.dir, 'Memory')
    mkdirSync(folder, { recursive: true, mode: 0o700 })
    const file = join(folder, `${dateOf(at)} Ava memory.md`)
    if (!existsSync(file)) {
      writeFileSync(file, `---\ntitle: "Ava memory ${dateOf(at)}"\ndate: ${dateOf(at)}\ntype: memory\nstatus: active\ntags: [memory, ava-ambient]\n---\n\n# Ava memory ${dateOf(at)}\n\nShort-term memories from ambient mode that were checked and kept.\n\n`, { mode: 0o600 })
    }
    const kind = clean(m.kind, 20).replace(/[^\w-]/g, '')
    const place = m.place ? `, ${clean(m.place, 40).replace(/[()]/g, '')}` : ''
    const id = String(m.id).replace(/[^a-z0-9]/gi, '').slice(0, 16)
    appendFileSync(file, `- ${timeOf(at)} · ${kind} · ${clean(m.text, 300).replace(/\s*\n+\s*/g, ' ')} (${clean(m.source, 12).replace(/[^\w]/g, '')}${place})${id ? ` ^${id}` : ''}\n`)
    try { chmodSync(file, 0o600) } catch {}
    this.captured(file, 'Ava memory', at)
    return `Memory/${dateOf(at)} Ava memory`
  }

  /** A finished meeting: summary, decisions, action items (and the transcript only if the phone sent it). */
  meeting(m: MeetingNote, now = new Date()): string {
    const started = m.startedAt && !Number.isNaN(Date.parse(m.startedAt)) ? new Date(m.startedAt) : now
    const title = clean(m.title || 'Meeting notes', 80).replace(/\s+/g, ' ').trim() || 'Meeting notes'
    const fileTitle = title.replace(/[^\w .()\-]/g, '').trim() || 'Meeting notes'
    const folder = join(this.dir, 'Meetings')
    mkdirSync(folder, { recursive: true, mode: 0o700 })
    const base = `${dateOf(started)} ${pad(started.getHours())}${pad(started.getMinutes())} ${fileTitle}`
    let file = join(folder, `${base}.md`)
    for (let n = 2; existsSync(file); n++) file = join(folder, `${base} ${n}.md`)

    const section = (name: string, items: string[]) => items.length ? `\n## ${name}\n${items.map(i => `- ${i}`).join('\n')}\n` : ''
    const attendees = list(m.attendees)
    const transcript = clean(m.transcript ?? '', MAX_FILE / 2)
    const body = [
      '---',
      `title: "${title.replace(/"/g, "'")}"`,
      `date: ${dateOf(started)} ${timeOf(started)}`,
      'type: meeting',
      `source: ${clean(m.source || 'agent-vision', 40).replace(/[^\w -]/g, '')}`,
      ...(m.minutes ? [`minutes: ${Math.max(0, Math.min(1440, Math.round(Number(m.minutes) || 0)))}`] : []),
      'tags: [meeting]',
      '---',
      '',
      `# ${title}`,
      '',
      clean(m.summary, MAX_TEXT),
      section('Decisions', list(m.decisions)),
      section('Action items', list(m.actionItems).map(i => `[ ] ${i}`)),
      section('Open questions', list(m.openQuestions)),
      attendees.length ? `\n## Attendees\n${attendees.map(a => `- ${a}`).join('\n')}\n` : '',
      transcript ? `\n## Transcript\n${transcript}\n` : '',
    ].join('\n').replace(/\n{3,}/g, '\n\n').slice(0, MAX_FILE)
    writeFileSync(file, body, { mode: 0o600 })
    this.captured(file, title, now)
    return file
  }
}
