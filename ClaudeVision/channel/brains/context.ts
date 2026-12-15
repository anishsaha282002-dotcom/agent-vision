// What every provider shares: the conversation journal, the memory files, and the list of
// files a provider may read. The read rules come from the Claude session's own permission
// settings, so there is one place to edit and Claude, ChatGPT and Gemini get the same limits.
import { appendFileSync, chmodSync, readFileSync, readdirSync, realpathSync, statSync, writeFileSync } from 'fs'
import { homedir } from 'os'
import { join, resolve, sep } from 'path'

export type Turn = { ts: number; role: 'user' | 'assistant'; brain: string; text: string }

const NEW_CONVERSATION_GAP = 30 * 60_000
const KEEP_TURNS = 2000   // also what the app can scroll back through
const MODEL_NAMES: Record<string, string> = { claude: 'Claude', codex: 'ChatGPT', gemini: 'Gemini' }

export class Journal {
  constructor(private file: string) {}

  all(): Turn[] {
    let lines: string[]
    try { lines = readFileSync(this.file, 'utf8').split('\n') } catch { return [] }
    const turns: Turn[] = []
    for (const line of lines) {
      if (!line) continue
      try { turns.push(JSON.parse(line)) } catch {}
    }
    return turns
  }

  /** Forget the last thing the user said (speech that turned out not to be meant for the assistant). */
  dropLastUser(): void {
    const turns = this.all()
    if (turns.length && turns[turns.length - 1].role === 'user') {
      try { writeFileSync(this.file, turns.slice(0, -1).map(t => JSON.stringify(t)).join('\n') + (turns.length > 1 ? '\n' : ''), { mode: 0o600 }) } catch {}
    }
  }

  add(turn: Turn): void {
    try {
      appendFileSync(this.file, JSON.stringify({ ...turn, text: turn.text.slice(0, 2000) }) + '\n', { mode: 0o600 })
      chmodSync(this.file, 0o600)
      const turns = this.all()
      if (turns.length > KEEP_TURNS * 1.5) {
        writeFileSync(this.file, turns.slice(-KEEP_TURNS).map(t => JSON.stringify(t)).join('\n') + '\n', { mode: 0o600 })
      }
    } catch {}
  }
}

/** The last few conversations (split by 30 quiet minutes), or only what `brain` missed. */
export function recap(turns: Turn[], brain: string, since: number, maxConversations = 4, maxChars = 6000): string {
  const wanted = since ? turns.filter(t => t.ts > since && t.brain !== brain) : turns
  if (!wanted.length) return ''
  const conversations: Turn[][] = []
  for (const turn of wanted) {
    const current = conversations.at(-1)
    if (current && turn.ts - current.at(-1)!.ts < NEW_CONVERSATION_GAP) current.push(turn)
    else conversations.push([turn])
  }
  const text = conversations.slice(-maxConversations).map(c => {
    const when = new Date(c[0].ts).toLocaleString('en-US', { dateStyle: 'medium', timeStyle: 'short' })
    return [`— Conversation of ${when} —`,
      ...c.map(t => `${t.role === 'user' ? 'User' : `${MODEL_NAMES[t.brain] ?? t.brain}`}: ${t.text}`)].join('\n')
  }).join('\n')
  return text.length > maxChars ? '…' + text.slice(-maxChars) : text
}

// ── Read rules ───────────────────────────────────────────────────────────
export type Access = { roots: string[]; denied: string[]; memoryFile: string }

function expand(pattern: string, base: string): string {
  const p = pattern.startsWith('~/') ? join(homedir(), pattern.slice(2)) : pattern.startsWith('//') ? pattern.slice(1) : pattern
  return resolve(base, p)
}

/** Parses Read(...) allow / deny rules and the first Edit(...) rule from .claude settings. */
export function accessFrom(sessionDir: string): Access {
  const access: Access = { roots: [], denied: [], memoryFile: '' }
  let permissions: { allow?: string[]; deny?: string[] } = {}
  try { permissions = JSON.parse(readFileSync(join(sessionDir, '.claude', 'settings.local.json'), 'utf8')).permissions ?? {} } catch { return access }
  const rules = (list: string[] | undefined, verb: string) =>
    (list ?? []).flatMap(r => r.startsWith(`${verb}(`) && r.endsWith(')') ? [r.slice(verb.length + 1, -1)] : [])
  for (const rule of rules(permissions.allow, 'Read')) {
    const path = rule.replace(/\/\*\*$/, '')
    if (!path.includes('*')) access.roots.push(expand(path, sessionDir))   // other globs: not granted
  }
  for (const rule of rules(permissions.deny, 'Read')) {
    // A deny with another kind of glob blocks the whole folder before the first "*".
    const path = rule.replace(/\/\*\*$/, '').replace(/\/[^/]*\*.*$/, '')
    access.denied.push(expand(path, sessionDir))
  }
  const edit = rules(permissions.allow, 'Edit').find(r => !r.includes('*'))
  if (edit) access.memoryFile = expand(edit, sessionDir)
  return access
}

const inside = (path: string, dir: string) => path === dir || path.startsWith(dir.endsWith(sep) ? dir : dir + sep)
const real = (path: string) => { try { return realpathSync(path) } catch { return path } }

/** Deny beats allow; symlinks are followed first. */
export function canRead(access: Access, path: string): boolean {
  const target = real(resolve(path)).toLowerCase()           // macOS file names ignore case
  const hit = (dirs: string[]) => dirs.some(d => inside(target, real(d).toLowerCase()))
  return hit(access.roots) && !hit(access.denied)
}

export function readAllowed(access: Access, path: string, max = 20_000, fromEnd = false): string {
  const full = path.startsWith('~/') ? join(homedir(), path.slice(2)) : path
  if (!canRead(access, full)) throw new Error('that file is not allowed')
  if (!statSync(full).isFile()) throw new Error('not a file')
  const text = readFileSync(full, 'utf8')
  return text.length <= max ? text : fromEnd ? '…' + text.slice(-max) : text.slice(0, max) + '…'
}

export function searchNotes(access: Access, query: string, maxHits = 20): string {
  const needle = query.trim().toLowerCase()
  if (needle.length < 2) return 'query too short'
  const hits: string[] = []
  let seen = 0
  const walk = (path: string) => {
    if (hits.length >= maxHits || seen > 3000 || !canRead(access, path)) return
    let info
    try { info = statSync(path) } catch { return }
    if (info.isDirectory()) {
      for (const name of readdirSync(path)) if (!name.startsWith('.')) walk(join(path, name))
    } else if (/\.(md|txt|json)$/i.test(path) && info.size < 500_000) {
      seen++
      for (const line of readFileSync(path, 'utf8').split('\n')) {
        if (line.toLowerCase().includes(needle)) {
          hits.push(`${path}: ${line.trim().slice(0, 200)}`)
          if (hits.length >= maxHits) return
        }
      }
    }
  }
  access.roots.forEach(walk)
  return hits.join('\n') || 'nothing found'
}

/** The memory files listed in brains.json, as one block. Only files the rules allow. */
export function memoryBlock(access: Access, files: string[], maxEach = 6000): string {
  return files.flatMap(file => {
    try { return [`### ${file}\n${readAllowed(access, file, maxEach, /shared-memory|context/i.test(file))}`] } catch { return [] }
  }).join('\n\n')
}

/** Takes "REMEMBER: …" lines off a reply and appends them to the shared memory note. */
export function takeMemories(access: Access, reply: string): string {
  const kept: string[] = []
  for (const line of reply.split('\n')) {
    const m = line.match(/^\s*REMEMBER:\s*(.+)$/i)
    if (!m) { kept.push(line); continue }
    if (!access.memoryFile) continue
    const now = new Date()
    const two = (n: number) => String(n).padStart(2, '0')
    const stamp = `${now.getFullYear()}-${two(now.getMonth() + 1)}-${two(now.getDate())} ${two(now.getHours())}:${two(now.getMinutes())}`
    try { appendFileSync(access.memoryFile, `\n- ${stamp} · glasses · ${m[1].trim().slice(0, 200)}`) } catch {}
  }
  return kept.join('\n').trim()
}
