// Sealed memories: personal things ambient mode heard or saw (health, legal, money, family) are not dropped. They are
// encrypted with age to a PUBLIC key, so this server can seal but never read them. Only the owner's private key (macOS
// Keychain, used by tools/staging-reveal.ts in a terminal) can open them. What stays readable is a stub: a note with the
// date, place, a category and tags, and the command to run to read the original. Credentials (passwords, card and bank
// numbers, keys, codes) are never stored at all, not even sealed: only a stub saying one was mentioned.
import { chmodSync, existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs'
import { createHmac, randomBytes } from 'node:crypto'
import { dirname, join } from 'node:path'
import { spawn } from 'node:child_process'
import { redact } from './notes'

export type SealCategory = 'credential' | 'health' | 'legal' | 'money' | 'family' | 'personal'

const CREDENTIAL = /\b(password|passcode|pass ?phrase|passwd|pin number|pin code|social security|ssn|credit card|debit card|card number|cvv|routing number|account number|bank account|private key|seed phrase|recovery (?:code|key|phrase)|security code|one[- ]time code|2fa code|otp)\b/i
const CATEGORIES: [SealCategory, RegExp][] = [
  ['health', /\b(diagnos(?:is|ed)|prescription|medication|therap(?:y|ist)|doctor|surgery|symptoms?|blood pressure|anxiety|depress(?:ion|ed)|pregnan\w*|miscarriage|cancer|chemo\w*)\b/i],
  ['legal', /\b(lawsuit|attorney|lawyer|divorce|custody|subpoena|arrest(?:ed)?|restraining order|settlement)\b/i],
  ['money', /\b(salary|mortgage|debt|bankrupt\w*|credit score|tax return|loan|owe(?:s|d)? (?:him|her|them|\w+) (?:money|\$)|paycheck|severance)\b/i],
  ['family', /\b(funeral|in-?laws|my (?:wife|husband|daughter|son|mother|father|brother|sister)['’]s (?:illness|surgery|problem)|family (?:argument|fight|secret))\b/i],
]

/** What kind of private thing a line is, or null when it is ordinary. A secret-looking value counts as a credential. */
export function classify(text: string): SealCategory | null {
  if (CREDENTIAL.test(text) || redact(text) !== text) return 'credential'
  for (const [cat, re] of CATEGORIES) if (re.test(text)) return cat
  return null
}

export type SealedRecord = {
  id: string
  ts: number
  source: string
  place?: string
  category: SealCategory
  tags: string[]
  hasBlob: boolean
  /** Keyed hashes of the words in the note (a blind index): lets you search by word without the words being stored. */
  kw?: string[]
  status: 'sealed' | 'expired'
  expires: number
}

const DAY = 86_400_000
const pad = (n: number) => String(n).padStart(2, '0')
const dayOf = (t: number) => { const d = new Date(t); return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}` }
const hhmm = (t: number) => { const d = new Date(t); return `${pad(d.getHours())}${pad(d.getMinutes())}` }
const clean = (v: unknown, n: number) => String(v ?? '').replace(/[\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, n)

function run(cmd: string, args: string[], stdin: string): Promise<{ code: number; out: string; err: string }> {
  return new Promise(resolve => {
    const p = spawn(cmd, args, { stdio: ['pipe', 'pipe', 'pipe'] })
    let out = '', err = ''
    p.stdout.on('data', d => (out += d)); p.stderr.on('data', d => (err += d))
    p.on('error', e => resolve({ code: 127, out, err: String(e) }))
    p.on('close', code => resolve({ code: code ?? 1, out, err }))
    p.stdin.on('error', () => {})
    p.stdin.end(stdin)
  })
}

const STOP = new Set('that this with have from they were been there their what when will would could should about which while where these those then than them also just like into over some very much more most such only other your yours mine does did done doing being because'.split(' '))

/** The distinct meaningful words in a text (4+ letters, no filler). */
export function words(text: string): string[] {
  return [...new Set((text.toLowerCase().match(/[a-z]{4,}/g) ?? []).filter(w => !STOP.has(w)))].slice(0, 60)
}

export type SealedOptions = {
  /** Where the blind-index key is kept (created on first use, mode 600). Default: next to the recipient file. */
  indexKeyFile?: string
  /** The staging vault folder. */
  dir: string
  /** File holding the age PUBLIC key (a line starting with "age1"). Sealing is off until it exists. */
  recipientFile: string
  /** Replaceable in tests. */
  encrypt?: (text: string, recipient: string) => Promise<string>
  now?: () => number
  newId?: () => string
  log: (line: string) => void
  ttlDays?: number
}

export class SealedStore {
  private records: SealedRecord[] = []
  private readonly now: () => number
  private readonly file: string
  private readonly ttl: number

  constructor(private o: SealedOptions) {
    this.now = o.now ?? Date.now
    this.ttl = (o.ttlDays ?? 30) * DAY
    mkdirSync(join(o.dir, 'Sealed', 'blobs'), { recursive: true, mode: 0o700 })
    mkdirSync(join(o.dir, '.staging'), { recursive: true, mode: 0o700 })
    this.file = join(o.dir, '.staging', 'sealed.json')
    try { this.records = JSON.parse(readFileSync(this.file, 'utf8')) } catch { this.records = [] }
  }

  private indexKey(): Buffer {
    const f = this.o.indexKeyFile ?? join(dirname(this.o.recipientFile), 'sealed-index.key')
    try { const k = Buffer.from(readFileSync(f, 'utf8').trim(), 'hex'); if (k.length === 32) return k } catch {}
    const k = randomBytes(32)
    mkdirSync(dirname(f), { recursive: true, mode: 0o700 })
    writeFileSync(f, k.toString('hex') + '\n', { mode: 0o600 })
    return k
  }
  private hash(word: string): string { return createHmac('sha256', this.indexKey()).update(word).digest('hex').slice(0, 16) }

  recipient(): string {
    try { const r = readFileSync(this.o.recipientFile, 'utf8').trim(); return /^age1[a-z0-9]{50,}$/.test(r) ? r : '' } catch { return '' }
  }
  available(): boolean { return this.recipient() !== '' }

  /** Seals the text (null for a credential: nothing is kept) and writes the readable stub. */
  async add(source: string, text: string | null, category: SealCategory, place?: string): Promise<SealedRecord> {
    const t = this.now()
    const id = (this.o.newId ?? (() => Math.random().toString(36).slice(2, 10)))()
    let hasBlob = false
    let kw: string[] | undefined
    if (text !== null && category !== 'credential') {
      const recipient = this.recipient()
      if (!recipient) throw new Error('sealing is not set up (run: bun tools/staging-reveal.ts init)')
      const sealed = await (this.o.encrypt ?? ageEncrypt)(text, recipient)
      if (!sealed.includes('BEGIN AGE ENCRYPTED FILE')) throw new Error('encryption failed')
      const blob = join(this.o.dir, 'Sealed', 'blobs', `${id}.age`)
      writeFileSync(blob, sealed, { mode: 0o600 })
      hasBlob = true
      kw = words(text).map(w => this.hash(w))
    }
    const rec: SealedRecord = { id, ts: t, source, ...(place ? { place: clean(place, 40) } : {}), category, tags: ['sealed', category], hasBlob, ...(kw ? { kw } : {}), status: 'sealed', expires: t + this.ttl }
    this.records.push(rec)
    this.save()
    this.writeStub(rec)
    this.o.log(`🔒 sealed ${category} item ${id}${hasBlob ? '' : ' (stub only, nothing stored)'}`)
    return rec
  }

  stubName(r: SealedRecord): string { return `${dayOf(r.ts)} ${hhmm(r.ts)} ${r.id}` }

  private writeStub(r: SealedRecord) {
    const how = r.hasBlob
      ? `The original is encrypted. To read it, run in a terminal on the Mac:\n\n\`bun ClaudeVision/tools/staging-reveal.ts show ${r.id}\`\n\nTo export it: \`bun ClaudeVision/tools/staging-reveal.ts export ${r.id} ~/Desktop/${r.id}.txt\``
      : 'Nothing was stored. A password, code or account number was mentioned and was deliberately not kept. Save it in the Passwords app if you still need it.'
    const body = [
      '---', 'type: sealed-stub', `id: ${r.id}`, `date: ${dayOf(r.ts)}`, `time: ${hhmm(r.ts).slice(0, 2)}:${hhmm(r.ts).slice(2)}`,
      `category: ${r.category}`, `source: ${r.source}`, ...(r.place ? [`place: "${r.place.replace(/"/g, "'")}"`] : []),
      `status: ${r.status}`, `tags: [${r.tags.join(', ')}]`, '---', '',
      `# Private ${r.category} note ${r.id}`, '', how, '',
    ].join('\n')
    try { writeFileSync(join(this.o.dir, 'Sealed', `${this.stubName(r)}.md`), body, { mode: 0o600 }) } catch {}
  }

  /** Finds stubs by category, date, place or tag. Never touches the encrypted content. */
  find(q: { category?: string; since?: string; place?: string; tag?: string; id?: string; keyword?: string }): SealedRecord[] {
    const since = q.since ? Date.parse(q.since) : NaN
    const wanted = q.keyword ? words(q.keyword).map(w => this.hash(w)) : null
    if (wanted && wanted.length === 0) return []
    return this.records.filter(r =>
      (!q.id || r.id === q.id) &&
      (!wanted || wanted.every(h => r.kw?.includes(h))) &&
      (!q.category || r.category === q.category) &&
      (!Number.isFinite(since) || r.ts >= since) &&
      (!q.place || (r.place ?? '').toLowerCase().includes(q.place.toLowerCase())) &&
      (!q.tag || r.tags.some(t => t.toLowerCase() === q.tag!.toLowerCase())),
    ).sort((a, b) => b.ts - a.ts)
  }

  /** A plain sentence per stub, with how the owner reads it. Safe to hand to the assistant. */
  describe(list: SealedRecord[]): string {
    if (!list.length) return 'No sealed notes match.'
    return list.slice(0, 12).map(r => `(${r.id}) ${dayOf(r.ts)} ${hhmm(r.ts).slice(0, 2)}:${hhmm(r.ts).slice(2)}, ${r.category}${r.place ? `, at ${r.place}` : ''}, tags ${r.tags.join('/')}${r.hasBlob ? `, encrypted: you can read it with "bun ClaudeVision/tools/staging-reveal.ts show ${r.id}" in a terminal` : ', nothing stored (a credential was mentioned)'}${r.status === 'expired' ? ' [past 30 days]' : ''}`).join('\n')
      + (list.length > 12 ? `\n… and ${list.length - 12} more` : '') + '\nI cannot read the originals; only you can, with the key in your Keychain.'
  }

  /** The owner adds or changes tags (the stub is rewritten). */
  setTags(id: string, tags: string[]): boolean {
    const r = this.records.find(x => x.id === id)
    if (!r) return false
    r.tags = [...new Set(['sealed', r.category, ...tags.map(t => clean(t, 30).toLowerCase().replace(/[^a-z0-9-]+/g, '-')).filter(Boolean)])].slice(0, 12)
    this.save(); this.writeStub(r)
    return true
  }

  all(): SealedRecord[] { return [...this.records] }
  blobPath(id: string): string { return join(this.o.dir, 'Sealed', 'blobs', `${id.replace(/[^a-z0-9]/gi, '')}.age`) }

  /** After 30 days the stub says so. The encrypted file is kept: nothing is deleted. */
  sweep(): number {
    const t = this.now(); let n = 0
    for (const r of this.records) if (r.status === 'sealed' && t >= r.expires) { r.status = 'expired'; r.tags = [...new Set([...r.tags, 'past-30-days'])]; this.writeStub(r); n++ }
    if (n) this.save()
    return n
  }

  private save() {
    const tmp = this.file + '.part'
    try { writeFileSync(tmp, JSON.stringify(this.records), { mode: 0o600 }); renameSync(tmp, this.file); chmodSync(this.file, 0o600) } catch {}
  }

  get count(): number { return this.records.length }
}

export async function ageEncrypt(text: string, recipient: string): Promise<string> {
  const r = await run('age', ['-r', recipient, '-a'], text)
  if (r.code !== 0) throw new Error('age could not encrypt')
  return r.out
}

export const SEAL_KEYCHAIN_SERVICE = 'visionclaude-sealed'
export const SEAL_KEYCHAIN_ACCOUNT = 'staging'
export const sealedRecipientFile = (stateDir: string) => join(stateDir, 'sealed-recipient.txt')
