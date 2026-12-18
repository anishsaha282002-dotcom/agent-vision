// Things the assistant can ask the phone to do: a notification, a reminder, a calendar event, a note.
// The phone has the final say (a switch in its settings) and answers with the result.
export type PhoneAction =
  | { kind: 'notify'; title: string; body: string }
  | { kind: 'reminder'; title: string; due?: string }
  | { kind: 'event'; title: string; start: string; minutes: number }
  | { kind: 'note'; text: string }
  | { kind: 'timer'; seconds: number; label: string }
  | { kind: 'navigate'; destination: string }

const cap = (v: unknown, n: number) => String(v ?? '').replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/g, '').trim().slice(0, n)
const iso = (v: unknown): string | undefined => {
  const t = Date.parse(String(v ?? ''))
  return Number.isFinite(t) ? new Date(t).toISOString() : undefined
}

/** Checks and trims what the model sent. Throws a plain sentence the model can act on. */
export function parseAction(args: Record<string, unknown>): PhoneAction {
  const kind = String(args.kind ?? '')
  if (kind === 'notify') {
    const title = cap(args.title, 60), body = cap(args.body, 240)
    if (!title && !body) throw new Error('a notification needs a title or a body')
    return { kind, title: title || 'Message', body }
  }
  if (kind === 'reminder') {
    const title = cap(args.title, 120)
    if (!title) throw new Error('a reminder needs a title')
    const due = args.due ? iso(args.due) : undefined
    if (args.due && !due) throw new Error('due must be a date and time like 2026-12-16T15:00:00-05:00')
    return { kind, title, due }
  }
  if (kind === 'event') {
    const title = cap(args.title, 120), start = iso(args.start)
    if (!title) throw new Error('an event needs a title')
    if (!start) throw new Error('start must be a date and time like 2026-12-16T15:00:00-05:00')
    const minutes = Math.min(Math.max(Math.round(Number(args.minutes) || 60), 5), 24 * 60)
    return { kind, title, start, minutes }
  }
  if (kind === 'note') {
    const text = cap(args.text, 2000)
    if (!text) throw new Error('a note needs text')
    return { kind, text }
  }
  if (kind === 'timer') {
    const seconds = Math.round(Number(args.seconds))
    if (!Number.isFinite(seconds) || seconds < 5 || seconds > 86_400) throw new Error('a timer needs seconds between 5 and 86400')
    return { kind, seconds, label: cap(args.label, 60) || 'Timer' }
  }
  if (kind === 'navigate') {
    const destination = cap(args.destination, 160)
    if (!destination) throw new Error('navigate needs a destination')
    return { kind, destination }
  }
  throw new Error('kind must be notify, reminder, event, note, timer or navigate')
}

/** Waits for the phone's answer to an action. */
export class PendingActions {
  private waiting = new Map<string, (r: { ok: boolean; message: string }) => void>()

  wait(id: string, ms: number): Promise<{ ok: boolean; message: string }> {
    return new Promise(resolve => {
      const timer = setTimeout(() => { this.waiting.delete(id); resolve({ ok: false, message: 'The phone did not answer in time.' }) }, ms)
      this.waiting.set(id, r => { clearTimeout(timer); this.waiting.delete(id); resolve(r) })
    })
  }

  answer(id: string, ok: boolean, message: string): boolean {
    const w = this.waiting.get(id)
    if (!w) return false
    w({ ok, message: cap(message, 600) })
    return true
  }
}
