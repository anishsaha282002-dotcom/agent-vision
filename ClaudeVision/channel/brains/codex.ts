// ChatGPT through the Codex CLI's app-server (JSON-RPC over stdio), using the ChatGPT sign-in
// on this Mac. It runs with its own config folder: no MCP servers or plugins from your normal
// Codex setup, no web search, no network, no writes, and it can read only what the glasses
// session may read.
import { spawn, type ChildProcess } from 'child_process'
import { existsSync, lstatSync, mkdirSync, readFileSync, realpathSync, symlinkSync, writeFileSync } from 'fs'
import { homedir } from 'os'
import { join } from 'path'
import type { Access } from './context'
import { redact } from '../notes'
import type { Step } from '../activity'

/** `models` in order of preference; the first one this account offers is used, else Codex's default. */
export type CodexModel = { models: string[]; effort: string }

/** The one ChatGPT thread, resumed every time and shown under this name in Codex. */
export const CODEX_THREAD_NAME = 'AGENT Vision - Codex Session'

type Pending = { resolve: (v: any) => void; reject: (e: Error) => void }

export class Codex {
  private proc: ChildProcess | null = null
  private pending = new Map<number, Pending>()
  private nextId = 0
  private threadId = ''
  private onStep: (s: Step) => void = () => {}
  private turn: { done: (text: string) => void; fail: (e: Error) => void; text: string } | null = null
  private queue: Promise<unknown> = Promise.resolve()
  private configured = ''
  private offered: string[] = []

  constructor(private dir: string, private log: (s: string) => void) {}

  private get bin(): string {
    return process.env.CODEX_BIN || ['/opt/homebrew/bin/codex', '/usr/local/bin/codex', join(homedir(), '.local/bin/codex')].find(p => existsSync(p)) || ''
  }
  private get authFile(): string { return process.env.CODEX_AUTH_FILE || join(homedir(), '.codex', 'auth.json') }

  status(): { available: boolean; note: string } {
    if (!this.bin) return { available: false, note: 'Codex not installed' }
    if (!existsSync(this.authFile)) return { available: false, note: 'run "codex login"' }
    return { available: true, note: '' }
  }

  /** True when the next question starts a new thread that knows nothing yet. */
  get fresh(): boolean { return !this.threadId }

  private writeConfig(access: Access, cwd: string): string {
    const home = join(this.dir, 'codex-home')
    mkdirSync(home, { recursive: true, mode: 0o700 })
    mkdirSync(cwd, { recursive: true })
    const link = join(home, 'auth.json')
    try { lstatSync(link) } catch { symlinkSync(this.authFile, link) }
    const q = (s: string) => JSON.stringify(s)
    const both = (p: string) => { try { return [...new Set([p, realpathSync(p)])] } catch { return [p] } }
    const config = [
      '# Written by the VisionClaude channel server. Changes here are overwritten.',
      'web_search = "disabled"',
      'default_permissions = "glasses"',
      '[permissions.glasses.filesystem]',
      '":minimal" = "read"',
      ...[cwd, ...access.roots].flatMap(both).map(p => `${q(p)} = "read"`),
      ...access.denied.flatMap(both).map(p => `${q(p)} = "deny"`),
      '[permissions.glasses.network]',
      'enabled = false',
      '',
    ].join('\n')
    writeFileSync(join(home, 'config.toml'), config, { mode: 0o600 })
    return home
  }

  private start(access: Access, cwd: string): void {
    const home = this.writeConfig(access, cwd)
    // A clean environment: commands Codex runs must not see the server's keys.
    const env: Record<string, string> = { CODEX_HOME: home }
    for (const k of ['HOME', 'USER', 'PATH', 'LANG', 'TMPDIR']) if (process.env[k]) env[k] = process.env[k]!
    const proc = spawn(this.bin, ['app-server'], { cwd, env, stdio: ['pipe', 'pipe', 'ignore'] })
    this.proc = proc
    let buffer = ''
    proc.stdout!.on('data', chunk => {
      buffer += chunk
      let nl: number
      while ((nl = buffer.indexOf('\n')) >= 0) {
        const line = buffer.slice(0, nl); buffer = buffer.slice(nl + 1)
        try { this.receive(JSON.parse(line)) } catch {}
      }
    })
    const lost = (why: string) => {
      if (this.proc !== proc) return
      this.proc = null; this.threadId = ''
      const error = new Error(why)
      this.pending.forEach(p => p.reject(error)); this.pending.clear()
      this.turn?.fail(error); this.turn = null
    }
    proc.on('error', e => lost(e.message))
    proc.on('exit', code => lost(`Codex stopped (${code})`))
  }

  private write(message: object): void { this.proc?.stdin?.write(JSON.stringify(message) + '\n') }

  private call(method: string, params: object): Promise<any> {
    const id = ++this.nextId
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => { this.pending.delete(id); reject(new Error(`${method} timed out`)) }, 30_000)
      this.pending.set(id, { resolve: v => { clearTimeout(timer); resolve(v) }, reject: e => { clearTimeout(timer); reject(e) } })
      this.write({ id, method, params })
    })
  }

  private receive(msg: any): void {
    if (msg.id !== undefined && msg.method) {          // it asks for approval: always no
      this.write({ id: msg.id, result: { decision: 'decline' } })
    } else if (msg.id !== undefined) {
      const p = this.pending.get(msg.id); this.pending.delete(msg.id)
      if (msg.error) p?.reject(new Error(msg.error.message ?? 'Codex error'))
      else p?.resolve(msg.result)
    } else if (msg.method === 'item/completed' && msg.params?.item?.type === 'reasoning') {
      const text = [...(msg.params.item.summary ?? []), ...(msg.params.item.content ?? [])].filter((x: any) => typeof x === 'string').join(' ').replace(/\s+/g, ' ').trim()
      if (text) this.onStep({ kind: 'thinking', title: 'Thought', detail: redact(text).slice(0, 600) })
    } else if (msg.method === 'item/completed' && msg.params?.item?.type === 'commandExecution') {
      this.onStep({ kind: 'tool', title: 'Looking something up', detail: redact(String(msg.params.item.command ?? '').replace(/\/[^\s"']*\/([^\s"'\/]+)/g, '$1').replace(/^\/bin\/\w+ -lc /, '')).slice(0, 160) })
    } else if (msg.method === 'item/completed' && msg.params?.item?.type === 'agentMessage') {
      if (this.turn) this.turn.text = msg.params.item.text       // the last one is the answer
    } else if (msg.method === 'turn/completed') {
      const turn = this.turn; this.turn = null
      const failed = msg.params?.turn?.error
      if (failed) turn?.fail(new Error(failed.message ?? 'the turn failed'))
      else turn?.done(turn.text)
    }
  }

  private get threadFile(): string { return join(this.dir, 'codex-thread.json') }

  /** Resume the saved thread; only when there is none (or Codex no longer has it) start one. */
  private async openThread(cwd: string, instructions: string): Promise<void> {
    let saved = ''
    try { saved = JSON.parse(readFileSync(this.threadFile, 'utf8')).id ?? '' } catch {}
    if (saved) {
      try {
        await this.call('thread/resume', { threadId: saved, cwd, approvalPolicy: 'never', developerInstructions: instructions })
        this.threadId = saved
        this.log('codex: resumed the saved thread')
      } catch (e) {
        this.log(`codex: saved thread not usable (${(e as Error).message}), starting a new one`)
      }
    }
    if (!this.threadId) {
      const { thread } = await this.call('thread/start', { cwd, approvalPolicy: 'never', developerInstructions: instructions })
      this.threadId = thread.id
      try { writeFileSync(this.threadFile, JSON.stringify({ id: thread.id }), { mode: 0o600 }) } catch {}
    }
    await this.call('thread/name/set', { threadId: this.threadId, name: CODEX_THREAD_NAME }).catch(() => {})
  }

  ask(req: { text: string; onStep?: (s: Step) => void; images?: string[]; choice: CodexModel; instructions: string; access: Access }): Promise<string> {
    const run = () => this.runTurn(req)
    const next = this.queue.then(run, run)
    this.queue = next.catch(() => {})
    return next
  }

  private async runTurn(req: { text: string; onStep?: (s: Step) => void; images?: string[]; choice: CodexModel; instructions: string; access: Access }): Promise<string> {
    const cwd = join(this.dir, 'codex-cwd')
    const rules = JSON.stringify(req.access)
    if (this.proc && rules !== this.configured) { this.proc.kill(); this.proc = null; this.threadId = '' }
    if (!this.proc) {
      this.configured = rules
      this.start(req.access, cwd)
      await this.call('initialize', { clientInfo: { name: 'visionclaude', version: '1.0.0' } })
      this.write({ method: 'initialized' })
      // What the account can use depends on the plan and the Codex version.
      const list = await this.call('model/list', {}).catch(() => null)
      this.offered = (list?.data ?? []).map((m: any) => m.model)
    }
    if (!this.threadId) await this.openThread(cwd, req.instructions)
    this.onStep = req.onStep ?? (() => {})
    const answer = new Promise<string>((done, fail) => { this.turn = { done, fail, text: '' } })
    const timer = setTimeout(() => {
      this.log('codex: no answer in 90 s, restarting it')
      this.proc?.kill()
    }, 90_000)
    try {
      const model = req.choice.models.find(m => this.offered.includes(m))
      this.log(`codex: ${model ?? 'default model'}, ${req.choice.effort} effort`)
      await this.call('turn/start', {
        threadId: this.threadId,
        input: [{ type: 'text', text: req.text }, ...(req.images ?? []).map(path => ({ type: 'localImage', path }))],
        ...(model ? { model } : {}),
        effort: req.choice.effort,
      })
      return await answer
    } catch (e) {
      this.turn = null
      answer.catch(() => {})
      throw e
    } finally {
      clearTimeout(timer)
    }
  }

  stop(): void { this.proc?.kill() }
}
