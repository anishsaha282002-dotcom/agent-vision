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
  constructor(stateDir: string, private now: () => number = Date.now, private maxAgeMs = 6 * 3600_000, private max = 20) {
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
    const fresh = this.items.filter(i => i.ts >= cutoff).map(i => i.json)
    this.items = []
    this.save()
    return fresh
  }
  get size() { return this.items.length }
  private save() { try { writePrivate(this.file, JSON.stringify(this.items)) } catch {} }
}

// ── "Hold on" promises ──────────────────────────────────────────────────────

const HOLD_ON = /\b(hold on|hang on|one (sec|second|moment|minute|sec)\b|give me a (sec|second|moment|minute)|just a (sec|second|moment|minute)|bear with me|stand by|let me (check|look|pull|find|see|get|try|work|dig|run|grab)|checking (on )?(that|it)|working on (it|that)|on it\b|i'?ll (check|look|find|get back|let you know)|looking (into|that up))/i

/** True when a reply promises more to come, so the answer is owed. A question back to the user is not a promise. */
export function promisesMore(text: string): boolean {
  const t = text.trim()
  if (!t || t.endsWith('?')) return false
  return HOLD_ON.test(t)
}

export type WatchAction =
  | { kind: 'nudge'; text: string }   // wake Claude and tell it an answer is owed
  | { kind: 'speak'; text: string }   // Claude never answered: tell the user plainly

export interface WatchdogOptions {
  now?: () => number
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
  private o: Required<Omit<WatchdogOptions, 'now' | 'busy'>> & { busy: () => boolean }
  constructor(opts: WatchdogOptions = {}) {
    this.now = opts.now ?? Date.now
    this.o = { busy: opts.busy ?? (() => false), noReplyAfter: opts.noReplyAfter ?? 75, holdOnAfter: opts.holdOnAfter ?? 40, giveUpAfter: opts.giveUpAfter ?? 75 }
  }
  /** The user said something that Claude must answer. */
  heard(text: string) {
    this.owedSince = this.now(); this.promisedAt = 0; this.nudgedAt = 0
    this.heardText = text.replace(/\s+/g, ' ').trim().slice(0, 120)
  }
  /** Claude replied. A hold-on reply keeps the answer owed; anything else settles it. */
  replied(text: string) {
    if (!this.owedSince) return
    if (promisesMore(text)) { this.promisedAt = this.now(); return }
    this.owedSince = 0; this.promisedAt = 0; this.nudgedAt = 0
  }
  get owed() { return this.owedSince > 0 }
  /** Called every few seconds. Returns what to do now, if anything. */
  tick(): WatchAction | null {
    if (!this.owedSince) return null
    const t = this.now()
    // A slow tool excuses silence, but not forever: a hung call must not hide a lost answer.
    const excused = (since: number) => this.o.busy() && t - since < 150_000
    if (this.nudgedAt) {
      if (excused(this.nudgedAt)) return null
      if (t - this.nudgedAt < this.o.giveUpAfter * 1000) return null
      this.owedSince = 0; this.promisedAt = 0; this.nudgedAt = 0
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
        ? `[System note, not from the user] You told the user to hold on ${secs} seconds ago and have not given them the answer. They are waiting and cannot see your screen. Finish now and call reply with the result, or call reply with one short sentence on where it stands and when you will report back (and schedule that with the followup tool). Their request was: "${this.heardText}"`
        : `[System note, not from the user] The user asked "${this.heardText}" ${secs} seconds ago and has had no spoken answer. Call reply now with the answer, or one short sentence on what is taking time (and schedule a report back with the followup tool).`,
    }
  }
}

// ── Follow-ups Ava schedules for herself ────────────────────────────────────

export interface Followup { id: string; due: number; note: string }

/** Lets Ava "come back on her own": a note that is handed to her at a set time. Survives restarts. */
export class Followups {
  private items: Followup[]
  private file: string
  constructor(stateDir: string, private now: () => number = Date.now) {
    this.file = join(stateDir, 'followups.json')
    this.items = readJSON<Followup[]>(this.file, [])
  }
  add(seconds: number, note: string): Followup {
    const clean = note.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/g, '').trim().slice(0, 500)
    if (!clean) throw new Error('a follow-up needs a note saying what to check or report')
    if (!Number.isFinite(seconds) || seconds < 10 || seconds > 86_400) throw new Error('seconds must be between 10 and 86400')
    if (this.items.length >= 20) throw new Error('too many follow-ups waiting (20); wait for some to fire')
    const f = { id: `f${this.now().toString(36)}${Math.random().toString(36).slice(2, 5)}`, due: this.now() + Math.round(seconds) * 1000, note: clean }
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
    return fire
  }
  cancelAll(): number { const n = this.items.length; this.items = []; this.save(); return n }
  list(): Followup[] { return [...this.items] }
  private save() { try { writePrivate(this.file, JSON.stringify(this.items)) } catch {} }
}

// ── Context note ────────────────────────────────────────────────────────────

export interface ContextFacts { tools: string[]; phoneFeatures: string[]; phoneVersion?: string }

/** Changes whenever the tools or the phone app's abilities change. */
export function contextSignature(f: ContextFacts): string {
  return createHash('sha256').update(JSON.stringify([[...f.tools].sort(), [...f.phoneFeatures].sort(), f.phoneVersion ?? ''])).digest('hex').slice(0, 16)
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
      : 'No phone app has connected yet since the restart, so its abilities are unknown. Camera and ambient requests will say so if the app is too old.',
    'Anything you said earlier in this conversation about lacking a camera, a recording tool or a way to follow up may be out of date. Trust this note and your tool list, not those earlier messages.',
    'You CAN come back on your own: if you tell the user to hold on or that you will report back, call the followup tool first so you are woken at that time, then reply with the result when you are. Never say you cannot come back.',
  ].join('\n')
}
