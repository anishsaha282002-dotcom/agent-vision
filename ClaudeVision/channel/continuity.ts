// Keeps Ava from going quiet: replies that arrive while the phone is away, "hold on" promises that never get
// answered, follow-ups she schedules for herself, and a context note so a resumed session knows what changed.
// Everything here is plain logic with an injectable clock, so it is tested without a phone or a Claude session.

import { existsSync, readFileSync, writeFileSync, renameSync, chmodSync } from 'node:fs'
import { join } from 'node:path'
import { createHash } from 'node:crypto'

const writePrivate = (file: string, data: string) => {
  const tmp = `${file}.tmp`
  writeFileSync(tmp, data, { mode: 0o600 })
  renameSync(tmp, file)
  try { chmodSync(file, 0o600) } catch {}
}
const readJSON = <T>(file: string, fallback: T): T => {
  try { return existsSync(file) ? (JSON.parse(readFileSync(file, 'utf8')) as T) : fallback } catch { return fallback }
}

// ── Replies the phone missed ────────────────────────────────────────────────

export interface QueuedReply { ts: number; json: string }

/** Replies sent while no phone was connected. They are delivered, oldest first, when the app connects again. */
export class Outbox {
  private items: QueuedReply[]
  private file: string
  constructor(stateDir: string, private now: () => number = Date.now, private maxAgeMs = 20 * 60_000, private max = 20) {
    this.file = join(stateDir, 'outbox.json')
    this.items = readJSON<QueuedReply[]>(this.file, [])
  }
  add(json: string) {
    this.items.push({ ts: this.now(), json })
    if (this.items.length > this.max) this.items.splice(0, this.items.length - this.max)
    this.save()
  }
  /** Fresh replies, removed from the queue. Old ones are dropped: a six-hour-old answer would only confuse. */
  take(): string[] {
    const cutoff = this.now() - this.maxAgeMs
    const fresh: string[] = []
    for (const i of this.items) {
      if (i.ts < cutoff) continue
      try {
        const m = JSON.parse(i.json) as { text?: string; audio_url?: string }
        if (promisesMore(String(m.text ?? ''))) continue   // an old "hold on" would only confuse
        delete m.audio_url                                  // the signed audio link has expired; the app speaks it with its own voice
        fresh.push(JSON.stringify(m))
      } catch { fresh.push(i.json) }
    }
    this.items = []
    this.save()
    return fresh
  }
  get size() { return this.items.length }
  private save() { try { writePrivate(this.file, JSON.stringify(this.items)) } catch {} }
}

// ── "Hold on" promises ──────────────────────────────────────────────────────

// A promise is a SHORT reply that opens with the promise ("Hold on.", "Sure thing, checking that.", "Let me look into it.") and
// says nothing substantive after it. A longer reply, a phrase buried in an answer ("the text on it reads 40 volts"), or a promise
// followed by the actual answer ("Let me check. You have a dentist at 3.") is a real answer and settles the request.
const HOLD_ON = /^(?:(?:ok(?:ay)?(?: then)?|sure(?: thing)?|yes|yep|got it|right(?: then)?|alright(?: then)?|hmm+|well|one sec|one moment)[.,!]?\s+)?(?:hold on|hang on|one (?:sec|second|moment)\b|give me a (?:sec|second|moment|minute)|just a (?:sec|second|moment)\b|bear with me|stand by\b|let me (?:check|look|pull|find|get|try|dig|run|grab|see if)\b|checking\b|taking (?:a|that|the|your)\b|pulling\b|grabbing\b|working on (?:it|that)\b|on it[.!,]|i(?:'ll| will) (?:check|look|find|get back|let you know|report back|come back|follow up|tell you)\b|looking (?:into|that up)\b)/i

/** True when a reply promises more to come, so the answer is owed. A question back to the user is not a promise. */
export function promisesMore(text: string): boolean {
  const t = text.replace(/[\u2018\u2019]/g, "'").trim()
  if (!t || t.length > 110 || t.endsWith('?')) return false
  if (!HOLD_ON.test(t)) return false
  const rest = t.split(/(?<=[.!?])\s+/).slice(1).join(' ').split(/\s+/).filter(Boolean)
  return rest.length < 4   // anything substantive after the promise means the answer is already in this reply
}

export type WatchAction =
  | { kind: 'nudge'; text: string }   // wake Claude and tell it an answer is owed
  | { kind: 'speak'; text: string }   // Claude never answered: tell the user plainly

export interface WatchdogOptions {
  now?: () => number
  /** Where an owed request is remembered, so a restart can tell the user what was lost. */
  file?: string
  /** True while Claude is legitimately inside a slow tool call (an approval, a camera, a build). */
  busy?: () => boolean
  /** Seconds before the first nudge, if no reply at all / after a hold-on reply. */
  noReplyAfter?: number
  holdOnAfter?: number
  /** Seconds after the nudge before giving up and telling the user. */
  giveUpAfter?: number
}

/**
 * Watches one request at a time. A request is "owed" from the moment the user speaks until Claude sends a reply that is
 * not itself a promise. If it stays owed too long, Claude is nudged once; if it is still owed after that, the user is told.
 */
export class Watchdog {
  private owedSince = 0
  private promisedAt = 0
  private nudgedAt = 0
  private heardText = ''
  private now: () => number
  private file?: string
  /** What the user asked just before a restart, if it was never answered. */
  restored = ''
  private o: Required<Omit<WatchdogOptions, 'now' | 'busy' | 'file'>> & { busy: () => boolean }
  constructor(opts: WatchdogOptions = {}) {
    this.now = opts.now ?? Date.now
    this.file = opts.file
    if (this.file) {
      const prior = readJSON<{ ts?: number; text?: string }>(this.file, {})
      if (prior.text && prior.ts && this.now() - prior.ts < 10 * 60_000) this.restored = prior.text
      this.forget()
    }
    this.o = { busy: opts.busy ?? (() => false), noReplyAfter: opts.noReplyAfter ?? 75, holdOnAfter: opts.holdOnAfter ?? 40, giveUpAfter: opts.giveUpAfter ?? 75 }
  }
  /** The user said something that Claude must answer. */
  heard(text: string) {
    const clean = text.split('\n')[0].replace(/\s*\[(?:Voice mode|Open microphone)[^\]]*\]/g, '').replace(/\s+/g, ' ').trim()
    if (clean.split(' ').filter(Boolean).length < 2) return   // a clipped fragment ("That", "I") is not a request
    this.owedSince = this.now(); this.promisedAt = 0; this.nudgedAt = 0
    this.heardText = clean.slice(0, 120)
    if (this.file) try { writePrivate(this.file, JSON.stringify({ ts: this.now(), text: this.heardText })) } catch {}
  }
  private forget() { if (this.file) try { writePrivate(this.file, '{}') } catch {} }
  /** Claude replied. A hold-on reply keeps the answer owed; anything else settles it. */
  replied(text: string) {
    if (!this.owedSince) return
    if (/^\(?ignore\)?\.?$/i.test(text.trim())) { this.owedSince = 0; this.promisedAt = 0; this.nudgedAt = 0; this.forget(); return }
    if (promisesMore(text)) { this.promisedAt = this.now(); return }
    this.owedSince = 0; this.promisedAt = 0; this.nudgedAt = 0
    this.forget()
  }
  get owed() { return this.owedSince > 0 }
  /** True while a request is waiting for its answer. */
  /** Called every few seconds. Returns what to do now, if anything. */
  tick(): WatchAction | null {
    if (!this.owedSince) return null
    const t = this.now()
    // A slow tool excuses silence, but not forever: a hung call must not hide a lost answer.
    const excused = (since: number) => this.o.busy() && t - since < 150_000
    if (this.nudgedAt) {
      if (excused(this.nudgedAt)) return null
      if (t - this.nudgedAt < this.o.giveUpAfter * 1000) return null
      this.owedSince = 0; this.promisedAt = 0; this.nudgedAt = 0; this.forget()
      return { kind: 'speak', text: "Sorry, I lost track of that and never finished. Ask me again and I'll pick it straight back up." }
    }
    const since = this.promisedAt || this.owedSince
    if (excused(since)) return null
    const limit = (this.promisedAt ? this.o.holdOnAfter : this.o.noReplyAfter) * 1000
    if (t - since < limit) return null
    this.nudgedAt = t
    const secs = Math.round((t - since) / 1000)
    return {
      kind: 'nudge',
      text: this.promisedAt
        ? `[System note, not from the user] You told the user to hold on ${secs} seconds ago and have not given them the answer. They are waiting and cannot see your screen. Finish now and call reply with the result, or call reply with one short sentence on where it stands and when you will report back (and schedule that with the followup tool). Their request was: "${this.heardText}". If you already gave them the final answer, reply with exactly (ignore) and nothing else.`
        : `[System note, not from the user] The user asked "${this.heardText}" ${secs} seconds ago and has had no spoken answer. Call reply now with the answer, or one short sentence on what is taking time (and schedule a report back with the followup tool). If you already answered, reply with exactly (ignore) and nothing else.`,
    }
  }
}

// ── Follow-ups Ava schedules for herself ────────────────────────────────────

export interface Followup { id: string; due: number; note: string; tied?: boolean; born?: number }

/** Lets Ava "come back on her own": a note that is handed to her at a set time. Survives restarts. */
export class Followups {
  private items: Followup[]
  private file: string
  constructor(stateDir: string, private now: () => number = Date.now) {
    this.file = join(stateDir, 'followups.json')
    this.items = readJSON<Followup[]>(this.file, [])
  }
  add(seconds: number, note: string, tied = false): Followup {
    const clean = note.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/g, '').trim().slice(0, 500)
    if (!clean) throw new Error('a follow-up needs a note saying what to check or report')
    if (!Number.isFinite(seconds) || seconds < 10 || seconds > 86_400) throw new Error('seconds must be between 10 and 86400')
    if (this.items.length >= 20) throw new Error('too many follow-ups waiting (20); wait for some to fire')
    const f = { id: `f${this.now().toString(36)}${Math.random().toString(36).slice(2, 5)}`, due: this.now() + Math.round(seconds) * 1000, note: clean, born: this.now(), ...(tied ? { tied: true } : {}) }
    this.items.push(f); this.save()
    return f
  }
  /** Follow-ups that are due, removed from the list. */
  due(): Followup[] {
    const t = this.now()
    const fire = this.items.filter(f => f.due <= t)
    if (!fire.length) return []
    this.items = this.items.filter(f => f.due > t)
    this.save()
    // After a long outage a short follow-up is stale and skipped; a reminder still fires, marked late.
    return fire.filter(f => !f.tied || t - f.due <= 10 * 60_000).map(f => t - f.due > 2 * 60_000 ? { ...f, note: `(this is ${Math.round((t - f.due) / 60_000)} minutes late) ${f.note}` } : f)
  }
  /** The question a short follow-up was waiting on has been answered: drop the ones tied to it. */
  cancelTied(): number {
    const t = this.now(), n = this.items.length
    // Not ones made in the last few seconds: those belong to the reply being sent ("I'll remind you in two minutes").
    this.items = this.items.filter(f => !f.tied || t - (f.born ?? 0) < 8000)
    if (this.items.length !== n) this.save()
    return n - this.items.length
  }
  cancelAll(): number { const n = this.items.length; this.items = []; this.save(); return n }
  list(): Followup[] { return [...this.items] }
  private save() { try { writePrivate(this.file, JSON.stringify(this.items)) } catch {} }
}

// ── Context note ────────────────────────────────────────────────────────────

export interface ContextFacts { tools: string[]; phoneFeatures: string[]; phoneVersion?: string; session?: string }

/** Changes whenever the tools or the phone app's abilities change. */
export function contextSignature(f: ContextFacts): string {
  return createHash('sha256').update(JSON.stringify([[...f.tools].sort(), [...f.phoneFeatures].sort(), f.phoneVersion ?? '', f.session ?? ''])).digest('hex').slice(0, 16)
}

const FEATURE_WORDS: Record<string, string> = {
  camera: 'camera requests (glasses, phone, Mac, Home Assistant)',
  ambient: 'ambient mode',
  staging: 'the ambient inbox review',
  timer: 'timers',
  navigate: 'directions in Maps',
}

/**
 * What a resumed session needs to hear: the tools it has now, what the phone app can do, and that earlier statements in the
 * conversation about missing abilities are out of date.
 */
export function contextNote(f: ContextFacts, today: string): string {
  const have = f.phoneFeatures.map(x => FEATURE_WORDS[x]).filter(Boolean)
  const missing = Object.keys(FEATURE_WORDS).filter(k => !f.phoneFeatures.includes(k)).map(k => FEATURE_WORDS[k])
  return [
    `[System update, not from the user. Date: ${today}. No reply needed; stay silent unless the user speaks next.]`,
    `Your tools now are: ${f.tools.join(', ')}.`,
    f.phoneFeatures.length
      ? `The phone app connected${f.phoneVersion ? ` (version ${f.phoneVersion})` : ''} supports ${have.join(', ')}.${missing.length ? ` It does NOT support ${missing.join(', ')}; if the user asks for one, say the phone app needs updating from the Mac, do not try it.` : ''}`
      : 'The phone app has not reported its abilities yet (not connected, or an old build that cannot). Camera and ambient requests will say so if the app is too old.',
    'Anything you said earlier in this conversation about lacking a camera, a recording tool or a way to follow up may be out of date. Trust this note and your tool list, not those earlier messages.',
    'You CAN come back on your own: if you tell the user to hold on or that you will report back, call the followup tool first so you are woken at that time, then reply with the result when you are. Never say you cannot come back.',
  ].join('\n')
}
