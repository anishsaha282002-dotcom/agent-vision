// Runs Apple Shortcuts on this Mac, only the ones the owner listed in shortcuts.json ({"allowed": ["Good Night"]}).
// With no list the tool is not offered at all.
import { existsSync, readFileSync } from 'fs'
import { join } from 'path'
import { spawn } from 'child_process'

export class Shortcuts {
  constructor(private stateDir: string, private bin = 'shortcuts') {}
  private get file() { return join(this.stateDir, 'shortcuts.json') }

  allowed(): string[] {
    if (process.platform !== 'darwin' || !existsSync(this.file)) return []
    try {
      const list = JSON.parse(readFileSync(this.file, 'utf8')).allowed
      return Array.isArray(list) ? list.filter((n: unknown): n is string => typeof n === 'string' && n.length > 0 && n.length <= 80).slice(0, 50) : []
    } catch { return [] }
  }

  /** What exists on this Mac, to help fill in the list. */
  available(): Promise<string[]> {
    return new Promise(resolve => {
      const p = spawn(this.bin, ['list'], { stdio: ['ignore', 'pipe', 'ignore'] })
      let out = ''
      p.stdout.on('data', d => { out += d })
      p.on('error', () => resolve([]))
      p.on('close', () => resolve(out.split('\n').map(s => s.trim()).filter(Boolean).slice(0, 200)))
    })
  }

  run(name: string, input?: string, timeoutMs = 30_000): Promise<{ ok: boolean; output: string }> {
    if (!this.allowed().includes(name)) return Promise.resolve({ ok: false, output: `"${name}" is not on the allowed list` })
    return new Promise(resolve => {
      const args = ['run', name, ...(input ? ['-i', '-'] : [])]
      const p = spawn(this.bin, args, { stdio: [input ? 'pipe' : 'ignore', 'pipe', 'pipe'] })
      let out = '', err = ''
      const timer = setTimeout(() => { p.kill(); resolve({ ok: false, output: 'timed out' }) }, timeoutMs)
      p.stdout.on('data', d => { out += d })
      p.stderr.on('data', d => { err += d })
      if (input) { p.stdin!.write(input.slice(0, 4000)); p.stdin!.end() }
      p.on('error', e => { clearTimeout(timer); resolve({ ok: false, output: e.message }) })
      p.on('close', code => { clearTimeout(timer); resolve({ ok: code === 0, output: (out || err).trim().slice(0, 600) }) })
    })
  }
}
