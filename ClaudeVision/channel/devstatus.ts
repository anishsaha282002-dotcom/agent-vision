// Read-only status checks the assistant can run by name ("what is the build doing?"). The owner lists them in
// dev-status.json in the state folder; the assistant can only pick a name. Every command is checked against a short
// allowlist (git and gh read commands, plus tail/ls/df/uptime/pgrep), runs without a shell, in a folder under your home,
// with a time limit, and its output is trimmed and scrubbed of secrets.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { redact } from './notes'

export type Check = { cmd: string[]; cwd?: string; about?: string }

const READ_ONLY: Record<string, RegExp | true> = {
  git: /^(status|log|diff|branch|show|describe|rev-parse|remote|tag|shortlog|stash)$/,
  gh: /^(pr|run|issue|workflow|repo)$/,
  tail: true, ls: true, df: true, uptime: true, pgrep: true,
}
const GH_READ = /^(list|view|status|checks|diff)$/
const GIT_BLOCK = /^(--exec-path|-c|--git-dir|--work-tree)/

/** True if this exact command is on the allowlist. */
export function allowed(cmd: string[]): string {
  const bin = cmd[0] ?? ''
  const rule = READ_ONLY[bin]
  if (!rule) return `"${bin}" is not an allowed command`
  if (cmd.some(a => /[;&|`$<>]/.test(a))) return 'shell characters are not allowed'
  if (bin === 'git') {
    if (cmd.slice(1).some(a => GIT_BLOCK.test(a))) return 'that git option is not allowed'
    if (!(rule as RegExp).test(cmd[1] ?? '')) return `git ${cmd[1] ?? ''} is not a read-only command`
    if (cmd[1] === 'stash' && cmd[2] !== 'list') return 'only git stash list is allowed'
    if (cmd[1] === 'branch' && cmd.slice(2).some(a => /^-[dDmMcC]|--delete|--move|--copy|--set-upstream|--unset/.test(a))) return 'that git branch option changes things'
    if (cmd[1] === 'tag' && cmd.slice(2).some(a => !a.startsWith('-') || /^-[dfa]|--delete|--force/.test(a))) return 'only listing tags is allowed'
    if (cmd[1] === 'remote' && cmd.length > 2 && !/^(-v|show)$/.test(cmd[2])) return 'only git remote -v is allowed'
  }
  if (bin === 'gh') {
    if (!(rule as RegExp).test(cmd[1] ?? '') || !GH_READ.test(cmd[2] ?? '')) return 'only gh list, view, status, checks and diff are allowed'
  }
  return ''
}

const DEFAULT = {
  checks: {
    'visionclaude-status': { cmd: ['git', 'status', '-sb'], cwd: '~/Developer/GitHub/visionclaude-glasses', about: 'uncommitted changes in the glasses repo' },
    'visionclaude-log': { cmd: ['git', 'log', '--oneline', '-8'], cwd: '~/Developer/GitHub/visionclaude-glasses', about: 'latest commits in the glasses repo' },
    'agent-vision-prs': { cmd: ['gh', 'pr', 'list', '--repo', 'thebestbradley/agent-vision', '--limit', '5'], about: 'open pull requests on the glasses fork' },
    'disk': { cmd: ['df', '-h', '/'], about: 'free disk space on the Mac' },
  } as Record<string, Check>,
}

export class DevStatus {
  readonly file: string
  constructor(private o: { stateDir: string; log: (l: string) => void; run?: (cmd: string[], cwd: string) => Promise<{ code: number; out: string }> }) {
    this.file = join(o.stateDir, 'dev-status.json')
    if (!existsSync(this.file)) {
      try { mkdirSync(o.stateDir, { recursive: true }); writeFileSync(this.file, JSON.stringify(DEFAULT, null, 2) + '\n', { mode: 0o600 }) } catch {}
    }
  }

  checks(): Record<string, Check> {
    try {
      const c = JSON.parse(readFileSync(this.file, 'utf8')).checks as Record<string, Check>
      return c && typeof c === 'object' ? c : {}
    } catch { return {} }
  }

  list(): string {
    const c = this.checks()
    const names = Object.keys(c)
    return names.length ? 'Available checks: ' + names.map(n => `${n}${c[n].about ? ` (${c[n].about})` : ''}`).join('; ') : 'No checks are set up. The owner adds them to dev-status.json.'
  }

  async run(name: string): Promise<string> {
    const check = this.checks()[name]
    if (!check) return `Not done: no check called "${name}". ${this.list()}`
    if (!Array.isArray(check.cmd) || !check.cmd.every(a => typeof a === 'string')) return 'Not done: that check is set up wrongly.'
    const why = allowed(check.cmd)
    if (why) return `Not done: ${why}.`
    const cwd = (check.cwd ?? '~').replace(/^~(?=\/|$)/, homedir())
    if (cwd !== homedir() && !cwd.startsWith(homedir() + '/')) return 'Not done: the folder must be inside your home folder.'
    if (!existsSync(cwd)) return 'Not done: the folder does not exist.'
    const r = await (this.o.run ?? defaultRun)(check.cmd, cwd)
    this.o.log(`🛠 dev_status ${name}: exit ${r.code}`)
    const out = redact(r.out.trim()).slice(0, 3000)
    return r.code === 0 ? (out || '(no output)') : `The check failed (exit ${r.code}).${out ? '\n' + out : ''}`
  }
}

async function defaultRun(cmd: string[], cwd: string) {
  const env = { ...process.env, PATH: `/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:${process.env.PATH ?? ''}`, GIT_TERMINAL_PROMPT: '0', GH_PROMPT_DISABLED: '1', GIT_OPTIONAL_LOCKS: '0' }
  const p = Bun.spawn(cmd, { cwd, env, stdout: 'pipe', stderr: 'pipe' })
  const timer = setTimeout(() => p.kill(), 20_000)
  const [out, err] = await Promise.all([new Response(p.stdout).text(), new Response(p.stderr).text()])
  const code = await p.exited
  clearTimeout(timer)
  return { code, out: out + (code === 0 ? '' : err) }
}
