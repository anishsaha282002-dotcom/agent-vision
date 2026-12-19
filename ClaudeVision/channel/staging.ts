// The staging vault: a small Obsidian-compatible folder of SHORT-TERM memories picked up by ambient mode (what you said,
// what the glasses saw). Nothing here is trusted yet. Each item waits, expires after a week, and only moves into the real
// vault when it is safe and clearly useful (automatically) or when you approve it (the daily review).
// Nothing is ever hard-deleted: expired and dismissed items are archived as one line each.
import { appendFileSync, chmodSync, existsSync, mkdirSync, readFileSync, readdirSync, renameSync, statSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { redact } from './notes'
import { classify, type SealedStore } from './sealed'

export type StagedKind = 'decision' | 'todo' | 'fact' | 'idea' | 'person' | 'number' | 'observation'
export type StagedSource = 'audio' | 'vision' | 'assistant'
export type Sensitivity = 'low' | 'medium'
export type Staged = {
  id: string
  text: string
  kind: StagedKind
  source: StagedSource
  ts: number
  place?: string
  confidence: number
  sensitivity: Sensitivity
  status: 'pending' | 'promoted' | 'dismissed' | 'expired'
  expires: number
  promotedTo?: string
  decidedAt?: number
  decidedBy?: string
}

export type StagedInput = { kind?: unknown; text?: unknown; confidence?: unknown; sensitive?: unknown; ts?: unknown }

const KINDS: StagedKind[] = ['decision', 'todo', 'fact', 'idea', 'person', 'number', 'observation']
/** Kinds that may move on by themselves. People, numbers and raw observations always wait for you. */
const AUTO_KINDS: StagedKind[] = ['decision', 'fact', 'idea']
const DAY = 86_400_000


const clean = (v: unknown, n: number) => String(v ?? '').replace(/[\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, n)
const keyOf = (t: string) => t.toLowerCase().replace(/[^a-z0-9 ]+/g, ' ').replace(/\s+/g, ' ').trim()
const pad = (n: number) => String(n).padStart(2, '0')
const dayOf = (t: number) => { const d = new Date(t); return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}` }
const timeOf = (t: number) => { const d = new Date(t); return `${pad(d.getHours())}:${pad(d.getMinutes())}` }

export type StagingOptions = {
  dir: string
  /** Writes a promoted item into the real vault; returns where. */
  toVault: (item: Staged) => string
  /** Looks for the same thing already in the real vault. */
  inVault?: (key: string) => boolean
  /** Personal items are sealed (encrypted, readable only by you); credentials leave a stub and nothing else. */
  sealed?: SealedStore
  /** Makes a reminder on the phone. Returns false if it could not. */
  reminder?: (title: string) => Promise<boolean>
  log: (line: string) => void
  now?: () => number
  ttlDays?: number
  /** Auto-promotion waits this long so you can dismiss something first. */
  holdMs?: number
  newId?: () => string
}

export class Staging {
  private items: Staged[] = []
  private readonly now: () => number
  private readonly ttl: number
  private readonly hold: number
  private readonly file: string
  private addedThisHour: number[] = []

  constructor(private o: StagingOptions) {
    this.now = o.now ?? Date.now
    this.ttl = (o.ttlDays ?? 7) * DAY
    this.hold = o.holdMs ?? 30 * 60_000
    mkdirSync(join(o.dir, '.staging'), { recursive: true, mode: 0o700 })
    for (const d of ['Inbox', 'Archive']) mkdirSync(join(o.dir, d), { recursive: true, mode: 0o700 })
    this.file = join(o.dir, '.staging', 'items.json')
    try { this.items = JSON.parse(readFileSync(this.file, 'utf8')) } catch { this.items = [] }
    const readme = join(o.dir, 'README.md')
    if (!existsSync(readme)) {
      writeFileSync(readme, '# Ava staging vault\n\nShort-term memories picked up by ambient mode. **Not trusted yet.**\n\n- `Inbox/` one note per day: what is waiting, promoted or dismissed.\n- `Archive/` one line for everything that expired or was dismissed. Nothing is deleted.\n- Good items move into your real vault by themselves after a holding period; the rest wait for your daily review in the app.\n\nThe truth is in `.staging/items.json`; the notes are regenerated from it, so edit items in the app, not here.\n', { mode: 0o600 })
    }
  }

  get dir(): string { return this.o.dir }

  /** Adds items from the phone (spoken) or the assistant (seen). Returns what happened to each. */
  async add(source: StagedSource, inputs: StagedInput[], place?: string): Promise<{ added: number; sealed: number; skipped: string[] }> {
    const t = this.now()
    this.addedThisHour = this.addedThisHour.filter(x => t - x < 3_600_000)
    const skipped: string[] = []
    let added = 0, sealed = 0
    for (const input of inputs.slice(0, 10)) {
      if (this.addedThisHour.length >= 60) { skipped.push('hourly limit'); break }
      const raw = clean(input.text, 300)
      if (raw.length < 6) { skipped.push('too short'); continue }
      const category = classify(raw)
      if (category === 'credential') {
        // A password, card or account number: the value is never kept, only a note that one was mentioned.
        if (this.o.sealed) { await this.o.sealed.add(source, null, 'credential', place); sealed++; this.remindAboutCredential() }
        else skipped.push('credential, not stored')
        continue
      }
      if (category || input.sensitive === true) {
        // Something personal: encrypted so only you can read it, with a readable stub to find it again.
        if (!this.o.sealed?.available()) { skipped.push('private, sealing is not set up so it was not stored'); continue }
        try { await this.o.sealed.add(source, raw, category ?? 'personal', place); sealed++ } catch (e) { skipped.push(`could not seal (${e instanceof Error ? e.message : e})`) }
        continue
      }
      const text = redact(raw)
      const key = keyOf(text)
      if (this.items.some(i => keyOf(i.text) === key)) { skipped.push('duplicate'); continue }
      if (this.o.inVault?.(key)) { skipped.push('already in your vault'); continue }
      const kind = KINDS.includes(input.kind as StagedKind) ? (input.kind as StagedKind) : 'observation'
      const c = Number(input.confidence)
      const stamp = Number(input.ts)
      const item: Staged = {
        id: (this.o.newId ?? (() => Math.random().toString(36).slice(2, 10)))(),
        text, kind, source,
        ts: Number.isFinite(stamp) && stamp > t - 2 * DAY && stamp <= t + 60_000 ? stamp : t,
        ...(place ? { place: clean(place, 40) } : {}),
        confidence: Number.isFinite(c) ? Math.min(1, Math.max(0, c > 1 ? c / 100 : c)) : 0.5,
        sensitivity: 'low',
        status: 'pending',
        expires: t + this.ttl,
      }
      this.items.push(item)
      this.addedThisHour.push(t)
      added++
    }
    if (added) { this.save(); this.render() }
    this.o.log(`🗂 staging: +${added}${sealed ? `, ${sealed} sealed` : ''} from ${source}${skipped.length ? `, skipped ${skipped.length} (${[...new Set(skipped)].join(', ')})` : ''}`)
    return { added, sealed, skipped }
  }

  private lastCredentialReminder = 0
  /** At most one reminder every 30 minutes: save it in the Passwords app yourself. */
  private remindAboutCredential() {
    const t = this.now()
    if (!this.o.reminder || t - this.lastCredentialReminder < 30 * 60_000) return
    this.lastCredentialReminder = t
    void this.o.reminder('Save the password or account number you mentioned to Passwords (it was not stored)').catch(() => {})
  }

  pending(): Staged[] { return this.items.filter(i => i.status === 'pending').sort((a, b) => a.ts - b.ts) }
  find(id: string): Staged | undefined { return this.items.find(i => i.id === id) }

  /** You (or the assistant, approved) decide on one item. */
  async decide(id: string, action: 'promote' | 'dismiss', by: string): Promise<string> {
    const item = this.find(id)
    if (!item || item.status !== 'pending') return 'Not done: no waiting item has that id.'
    if (action === 'dismiss') { this.close(item, 'dismissed', by); return 'Done: dismissed.' }
    return await this.promote(item, by)
  }

  /** Expires old items, then moves the safe, confident ones on. Call every few minutes. */
  private sweeping = false
  async sweep(): Promise<{ expired: number; promoted: number }> {
    if (this.sweeping) return { expired: 0, promoted: 0 }   // two sweeps at once would promote the same item twice
    this.sweeping = true
    try { return await this.sweepOnce() } finally { this.sweeping = false }
  }
  private async sweepOnce(): Promise<{ expired: number; promoted: number }> {
    const t = this.now()
    let expired = 0, promoted = 0
    this.o.sealed?.sweep()
    for (const item of this.pending()) {
      if (t >= item.expires) { this.close(item, 'expired', 'timer'); expired++; continue }
      if (t - item.ts < this.hold) continue
      if (item.sensitivity !== 'low' || item.confidence < 0.8) continue
      if (AUTO_KINDS.includes(item.kind) || item.kind === 'todo') {
        const r = await this.promote(item, 'auto')
        if (r.startsWith('Done')) promoted++
      }
    }
    // Decided items stay in the index for a month so repeats are recognised; the archive keeps them forever.
    this.items = this.items.filter(i => i.status === 'pending' || (i.decidedAt ?? 0) > t - 30 * DAY)
    this.save()
    this.render()
    return { expired, promoted }
  }

  private async promote(item: Staged, by: string): Promise<string> {
    try {
      if (this.o.inVault?.(keyOf(item.text))) { this.close(item, 'dismissed', by, 'already in your vault'); return 'Done: it was already in your vault.' }
      if (item.kind === 'todo') {
        if (!this.o.reminder) return 'Not done: reminders are not set up.'
        if (!(await this.o.reminder(item.text))) return 'Not done: the phone could not add the reminder.'
        this.close(item, 'promoted', by, 'Reminders')
        return 'Done: added as a reminder on the phone.'
      }
      const where = this.o.toVault(item)
      this.close(item, 'promoted', by, where)
      return `Done: saved to your vault (${where}).`
    } catch (e) {
      this.o.log(`🗂 staging promote failed: ${e}`)
      return `Not done: ${e instanceof Error ? e.message : 'could not write to the vault'}.`
    }
  }

  private close(item: Staged, status: 'promoted' | 'dismissed' | 'expired', by: string, note?: string) {
    item.status = status
    item.decidedAt = this.now()
    item.decidedBy = by
    if (status === 'promoted' && note) item.promotedTo = note
    // One line in the archive, never deleted.
    const month = dayOf(item.decidedAt).slice(0, 7)
    const line = `- ${dayOf(item.ts)} ${timeOf(item.ts)} · ${status}${note ? ` (${note})` : ''} · ${item.kind} · ${item.text} · ${item.source}${item.place ? `, ${item.place}` : ''}\n`
    try {
      const f = join(this.o.dir, 'Archive', `${month}.md`)
      if (!existsSync(f)) writeFileSync(f, `# Archive ${month}\n\n`, { mode: 0o600 })
      appendFileSync(f, line)
    } catch {}
    this.save()
  }

  /** The day notes are regenerated from the index, so they always match it. */
  private render() {
    const byDay = new Map<string, Staged[]>()
    for (const i of this.items) { const d = dayOf(i.ts); byDay.set(d, [...(byDay.get(d) ?? []), i]) }
    for (const [day, list] of byDay) {
      const rows = list.sort((a, b) => a.ts - b.ts).map(i => {
        const box = i.status === 'pending' ? '[ ]' : i.status === 'promoted' ? '[x]' : '[-]'
        const tail = i.status === 'pending' ? `waiting, expires ${dayOf(i.expires)}` : `${i.status}${i.promotedTo ? ` → ${i.promotedTo}` : ''}`
        return `- ${box} ${timeOf(i.ts)} · **${i.kind}** · ${i.text} · _${i.source}${i.place ? `, ${i.place}` : ''}, ${Math.round(i.confidence * 100)}%, ${tail}_`
      })
      try { writeFileSync(join(this.o.dir, 'Inbox', `${day}.md`), `---\ntype: staging-day\ndate: ${day}\ntags: [staging, ava]\n---\n\n# Ambient inbox ${day}\n\n${rows.join('\n')}\n`, { mode: 0o600 }) } catch {}
    }
  }

  private save() {
    const tmp = this.file + '.part'
    try { writeFileSync(tmp, JSON.stringify(this.items), { mode: 0o600 }); renameSync(tmp, this.file); chmodSync(this.file, 0o600) } catch {}
  }

  /** For the assistant and the phone: what is waiting, without long text or internals. */
  summary(): string {
    const p = this.pending()
    if (!p.length) return 'Nothing is waiting in the ambient inbox.'
    return `${p.length} waiting: ` + p.slice(0, 8).map(i => `(${i.id}) ${i.kind}: ${i.text}`).join(' | ') + (p.length > 8 ? ` … and ${p.length - 8} more` : '')
  }
}

/** Does the real vault's Memory folder already say this? Cheap scan of the newest notes. */
export function vaultHas(vaultDir: string, key: string): boolean {
  const dir = join(vaultDir, 'Memory')
  try {
    const files = readdirSync(dir).filter(f => f.endsWith('.md')).map(f => ({ f, m: statSync(join(dir, f)).mtimeMs })).sort((a, b) => b.m - a.m).slice(0, 120)
    return files.some(x => keyOf(readFileSync(join(dir, x.f), 'utf8')).includes(key))
  } catch { return false }
}
