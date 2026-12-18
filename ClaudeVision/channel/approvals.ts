// Permission prompts from the Claude session, relayed to the phone and watch. Claude Code opens its normal terminal
// dialog at the same time; whichever answer arrives first wins and the other is dropped.

export type Behavior = 'allow' | 'deny'
export type Risk = 'low' | 'medium' | 'high'
export interface Approval {
  id: string            // Claude Code's request id (five letters)
  tool: string
  title: string         // one short line for a watch: "Run a command"
  detail: string        // the command or file, trimmed
  description: string   // Claude's own description of the call
  risk: Risk
  at: number
  expires: number
}
export interface Decided { id: string; behavior: Behavior | 'expired'; by: string }

const TTL_MS = 15 * 60_000
const clean = (s: string, n: number) => s.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/g, '').trim().slice(0, n)

/** What the call does, in words, and how careful the person should be. Claude Code has already masked credentials. */
export function describe(tool: string, description: string, preview: string): { title: string; detail: string; risk: Risk } {
  const p = preview.trim()
  let parsed: any = null
  try { parsed = JSON.parse(p) } catch {}
  const field = (...k: string[]) => { for (const x of k) { const v = parsed?.[x]; if (typeof v === 'string' && v) return v } return '' }
  const lower = tool.toLowerCase()
  if (lower === 'ava_camera') return { title: 'Use a camera?', detail: clean(description, 300), risk: 'high' }
  if (lower === 'ava_home') return { title: 'Control the home?', detail: clean(description, 300), risk: 'high' }
  if (lower === 'ava_staging') return { title: 'Save to your vault?', detail: clean(description, 300), risk: 'medium' }
  if (lower === 'ava_ambient') return { title: 'Ambient mode?', detail: clean(description, 300), risk: 'high' }
  if (lower === 'ava_personal') return { title: 'Say a personal detail?', detail: clean(description, 300), risk: 'medium' }
  if (lower === 'bash' || lower === 'powershell') {
    const cmd = field('command') || p
    const risky = /\b(rm\s+-[a-z]*[rf]|sudo|mkfs|dd\s+if=|chmod\s+-R|chown\s+-R|git\s+push|git\s+reset\s+--hard|curl[^|]*\|\s*(ba|z)?sh|wget[^|]*\|\s*(ba|z)?sh|launchctl|killall|pkill|shutdown|reboot|drop\s+table|--force)\b/i.test(cmd)
    return { title: risky ? 'Run a risky command' : 'Run a command', detail: clean(cmd, 400), risk: risky ? 'high' : 'medium' }
  }
  if (lower === 'write' || lower === 'edit' || lower === 'multiedit' || lower === 'notebookedit') {
    const f = field('file_path', 'path', 'notebook_path') || p
    return { title: lower === 'write' ? 'Write a file' : 'Edit a file', detail: clean(f, 300), risk: 'medium' }
  }
  if (['read', 'glob', 'grep', 'ls'].includes(lower)) return { title: 'Read files', detail: clean(field('file_path', 'path', 'pattern') || p, 300), risk: 'low' }
  if (lower === 'webfetch' || lower === 'websearch') return { title: 'Look something up online', detail: clean(field('url', 'query') || p, 300), risk: 'low' }
  if (lower.startsWith('mcp__')) return { title: `Use ${tool.split('__').slice(1).join(' · ')}`, detail: clean(description || p, 300), risk: 'medium' }
  return { title: `Use ${tool}`, detail: clean(description || p, 300), risk: 'medium' }
}

export class Approvals {
  private items = new Map<string, Approval>()
  constructor(private o: { verdict: (id: string, behavior: Behavior) => void | Promise<void>; changed: (kind: 'new' | 'done', a: Approval | Decided) => void; now?: () => number }) {}
  private now() { return this.o.now ? this.o.now() : Date.now() }

  add(req: { request_id: string; tool_name: string; description: string; input_preview: string }): Approval | null {
    this.sweep()
    const id = clean(req.request_id, 12)
    if (!/^[a-z]{3,12}$/.test(id) || this.items.has(id)) return null
    const d = describe(clean(req.tool_name, 80), clean(req.description ?? '', 600), clean(req.input_preview ?? '', 3600))
    const a: Approval = { id, tool: clean(req.tool_name, 80), ...d, description: clean(req.description ?? '', 300), at: this.now(), expires: this.now() + TTL_MS }
    this.items.set(id, a)
    while (this.items.size > 20) this.items.delete(this.items.keys().next().value as string)
    this.o.changed('new', a)
    return a
  }

  /** Drops a request nobody answered in time. */
  cancel(id: string) {
    if (this.items.delete(id)) this.o.changed('done', { id, behavior: 'expired', by: 'timeout' })
  }

  pending(): Approval[] { this.sweep(); return [...this.items.values()].sort((a, b) => a.at - b.at) }

  /** Returns false when the request is unknown or was already answered (here or at the terminal). */
  async resolve(id: string, behavior: Behavior, by: string): Promise<boolean> {
    this.sweep()
    if (behavior !== 'allow' && behavior !== 'deny') return false
    if (!this.items.has(id)) return false
    this.items.delete(id)
    await this.o.verdict(id, behavior)
    this.o.changed('done', { id, behavior, by })
    return true
  }

  private sweep() {
    for (const [id, a] of this.items) if (a.expires <= this.now()) { this.items.delete(id); this.o.changed('done', { id, behavior: 'expired', by: 'timeout' }) }
  }
}
