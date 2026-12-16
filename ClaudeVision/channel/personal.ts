// Ava's personal details: a small encrypted file of facts the owner approved to be SPOKEN ALOUD, with its own age key.
// The channel server only ever reads it (one lookup tool, no write path). Edits happen in a terminal with
// tools/ava-personal.ts. It is separate from any main profile or vault and holds no secrets: save is refused when
// text looks like a password, key, card, account or ID number.
import { existsSync } from 'fs'
import { homedir, userInfo } from 'os'
import { join } from 'path'
import { spawn } from 'child_process'

export type Speak = 'yes' | 'confirm'
export interface Entry { title: string; also: string[]; speak: Speak; body: string }

export const KEYCHAIN_SERVICE = 'visionclaude-ava-personal'
export const KEYCHAIN_ACCOUNT = 'ava'
export const PERSONAL_FILE = 'ava-personal.md.age'
export const PERSONAL_PUB = 'ava-personal.pub'
export const MAX_BODY = 500

/** Entries look like:   ## Preferred name / speak: yes / also: nickname, what to call me / <the text to say>
 *  Lines starting with a single # are comments. An entry without a valid "speak:" line is ignored (never returned). */
export function parsePersonal(text: string): { entries: Entry[]; ignored: string[] } {
  const entries: Entry[] = []
  const ignored: string[] = []
  let cur: { title: string; speak?: string; also: string[]; body: string[]; head: boolean } | null = null
  const flush = () => {
    if (!cur) return
    const body = cur.body.join('\n').trim()
    if ((cur.speak === 'yes' || cur.speak === 'confirm') && body) entries.push({ title: cur.title, also: cur.also, speak: cur.speak, body })
    else ignored.push(cur.title)
    cur = null
  }
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trimEnd()
    const h = line.match(/^##\s+(.+)$/)
    if (h) { flush(); cur = { title: h[1].trim(), also: [], body: [], head: true }; continue }
    if (!cur) continue
    if (/^#(?!#)/.test(line)) continue
    if (cur.head) {
      const m = line.match(/^(speak|also):\s*(.*)$/i)
      if (m) {
        if (m[1].toLowerCase() === 'speak') cur.speak = m[2].trim().toLowerCase()
        else cur.also = m[2].split(',').map(s => s.trim()).filter(Boolean)
        continue
      }
      if (line.trim() === '') continue
      cur.head = false
    }
    cur.body.push(line)
  }
  flush()
  return { entries, ignored }
}

const luhn = (digits: string) => {
  let sum = 0, alt = false
  for (let i = digits.length - 1; i >= 0; i--) { let n = digits.charCodeAt(i) - 48; if (alt) { n *= 2; if (n > 9) n -= 9 } sum += n; alt = !alt }
  return sum % 10 === 0
}

/** Why a line must not be saved (never includes the text itself). Empty = fine. */
export function findSecrets(text: string): string[] {
  const out: string[] = []
  text.split(/\r?\n/).forEach((line, i) => {
    if (/^#(?!#)/.test(line)) return
    const at = (why: string) => out.push(`line ${i + 1}: ${why}`)
    if (/-----BEGIN [A-Z ]*(PRIVATE|SECRET)/.test(line)) at('looks like a private key')
    if (/\b(sk|pk|rk)-[A-Za-z0-9_-]{16,}|\bghp_[A-Za-z0-9]{20,}|\bAKIA[0-9A-Z]{12,}|\bxox[bpa]-[A-Za-z0-9-]{10,}|AGE-SECRET-KEY-/.test(line)) at('looks like an API key or token')
    if (/(^|[\s"'=:/])[A-Za-z0-9+/_-]{32,}($|[\s"',.])/.test(line.replace(/https?:\/\/\S+/g, ''))) at('has a long key-like string')
    if (/\b(password|passcode|passwd|pin|secret|api[ _-]?key|token|seed phrase|recovery (code|key|phrase)|security code|one[- ]time code|otp|2fa)\b\s*(:|=|\bis\b)/i.test(line)) at('looks like a password, key or code')
    if (/\b\d{3}-\d{2}-\d{4}\b/.test(line) || /\b(ssn|social security)\b[^\n]*\d/i.test(line)) at('looks like a Social Security number')
    if (/\b(passport|driver'?s? licen[sc]e|license number|tax id|ein|itin)\b[^\n]*\d{5,}/i.test(line)) at('looks like a government ID number')
    if (/\b(account|acct|routing|iban|swift|sort code)\b[^\n]*\d[\d -]{5,}/i.test(line)) at('looks like a bank account number')
    for (const m of line.matchAll(/(?:\d[ -]?){13,19}/g)) {
      const d = m[0].replace(/\D/g, '')
      if (d.length >= 13 && d.length <= 19 && luhn(d)) { at('looks like a card number'); break }
    }
    if (/https?:\/\/\S*[?&](token|key|secret|sig|password)=/i.test(line)) at('has a link with a secret in it')
  })
  return out
}

/** Problems that block saving (secrets, too-long text) and notes that do not (ignored entries). */
export function validate(text: string): { errors: string[]; warnings: string[] } {
  const errors = findSecrets(text)
  const { entries, ignored } = parsePersonal(text)
  for (const e of entries) if (e.body.length > MAX_BODY) errors.push(`"${e.title}": longer than ${MAX_BODY} characters (it is spoken aloud; keep it short)`)
  const seen = new Set<string>()
  for (const e of entries) { const k = e.title.toLowerCase(); if (seen.has(k)) errors.push(`"${e.title}": appears twice`); seen.add(k) }
  const warnings = ignored.map(t => `"${t}" is ignored (needs "speak: yes" or "speak: confirm" and some text)`)
  return { errors, warnings }
}

const STOP = new Set(['my', 'the', 'a', 'an', 'is', 'what', 'whats', 'are', 'me', 'i', 'of', 'to', 'for', 'and', 'your', 'tell', 'say', 'about', 'do', 'does', 'where', 'who'])
const words = (s: string) => s.toLowerCase().replace(/[^a-z0-9]+/g, ' ').split(' ').filter(w => w.length > 1 && !STOP.has(w))

export function findEntries(entries: Entry[], topic: string): Entry[] {
  const q = words(topic)
  if (!q.length) return []
  const qs = q.join(' ')
  const scored = entries.map(e => {
    let best = 0
    for (const label of [e.title, ...e.also]) {
      const l = words(label)
      const ls = l.join(' ')
      if (!ls) continue
      if (ls === qs) best = Math.max(best, 3)
      else if (ls.includes(qs) || qs.includes(ls)) best = Math.max(best, 2)
      else if (l.some(w => q.includes(w))) best = Math.max(best, 1)
    }
    return { e, best }
  }).filter(x => x.best > 0)
  const top = Math.max(0, ...scored.map(x => x.best))
  return scored.filter(x => x.best === top).slice(0, 3).map(x => x.e)
}

// ── age ─────────────────────────────────────────────────────────────────────
export type Decrypt = (file: string) => Promise<string>

function run(cmd: string, args: string[], stdin?: string, env?: NodeJS.ProcessEnv): Promise<{ code: number; out: string; err: string }> {
  return new Promise(resolve => {
    const p = spawn(cmd, args, { stdio: ['pipe', 'pipe', 'pipe'], env: env ?? process.env })
    let out = '', err = ''
    p.stdout.on('data', d => (out += d)); p.stderr.on('data', d => (err += d))
    p.on('error', e => resolve({ code: 127, out, err: String(e) }))
    p.on('close', code => resolve({ code: code ?? 1, out, err }))
    p.stdin.on('error', () => {})
    p.stdin.end(stdin ?? '')
  })
}

/** The private key lives in the macOS Keychain under its own item and goes straight into age's stdin. */
const realHome = () => { const h = `/Users/${userInfo().username}`; return existsSync(h) ? h : homedir() }

export async function keychainKey(): Promise<string> {
  // Name the login keychain by the account's real home so this works even when $HOME is not the user's (launchd, test rigs).
  const kc = join(realHome(), 'Library', 'Keychains', 'login.keychain-db')
  const r = await run('/usr/bin/security', ['find-generic-password', '-s', KEYCHAIN_SERVICE, '-a', KEYCHAIN_ACCOUNT, '-w', ...(existsSync(kc) ? [kc] : [])], undefined, { ...process.env, HOME: realHome() })
  if (r.code !== 0 || !r.out.trim()) throw new Error('the personal key is not available (Keychain locked or not set up)')
  return r.out.trim()
}

export function ageDecrypt(getKey: () => Promise<string> = keychainKey): Decrypt {
  return async file => {
    const key = await getKey()
    const r = await run('age', ['-d', '-i', '-', file], key + '\n')
    if (r.code !== 0) throw new Error('could not decrypt the personal file')
    return r.out
  }
}

// ── The lookup the server exposes ───────────────────────────────────────────
export class Personal {
  private hits: number[] = []
  readonly file: string
  constructor(private o: {
    stateDir: string
    decrypt?: Decrypt
    /** Asks the owner on the phone/watch before a "confirm" entry is spoken. */
    confirm: (title: string) => Promise<boolean>
    log: (msg: string) => void
    now?: () => number
  }) { this.file = join(o.stateDir, PERSONAL_FILE) }

  enabled(): boolean { return existsSync(this.file) }

  /** Read-only: returns text for Claude to say aloud, and writes only the topic (never the value) to the log. */
  async lookup(topic: string): Promise<string> {
    const now = this.o.now ? this.o.now() : Date.now()
    this.hits = this.hits.filter(t => now - t < 600_000)
    if (this.hits.length >= 10) { this.o.log('🔒 personal: rate limit'); return 'Too many personal lookups just now. Ask the user to try again in a few minutes.' }
    this.hits.push(now)
    let text: string
    try { text = await (this.o.decrypt ?? ageDecrypt())(this.file) }
    catch (e) { this.o.log(`🔒 personal: ${e instanceof Error ? e.message : e}`); return 'Personal details are not available right now.' }
    const { entries } = parsePersonal(text)
    const t = topic.trim().slice(0, 80)
    if (!t) return entries.length ? `Approved topics: ${entries.map(e => e.title).join(', ')}.` : 'No personal details are set up.'
    const found = findEntries(entries, t)
    if (!found.length) { this.o.log(`🔒 personal: "${t}" → nothing approved`); return 'There is nothing approved to say about that. Say you do not have it; do not guess.' }
    const said: string[] = []
    for (const e of found) {
      if (e.speak === 'confirm' && !(await this.o.confirm(e.title))) {
        this.o.log(`🔒 personal: "${e.title}" → not approved`)
        return `Not shared: the user did not approve saying "${e.title}" aloud (no answer or denied). Tell them it needs a tap on their phone or watch.`
      }
      said.push(`${e.title}: ${e.body}`)
      this.o.log(`🔒 personal: "${e.title}" → shared (${e.speak})`)
    }
    return `${said.join('\n')}\n\n(For a spoken reply to the user only. Do not write it to notes, files, messages or memory.)`
  }
}
