#!/usr/bin/env bun
// Read the sealed (encrypted) memories that ambient mode kept. Run this yourself in a terminal; it is the only way to
// read them. The key is in your macOS Keychain (item "visionclaude-sealed"). The assistant cannot run this (it is denied
// in the glasses session) and the server only holds the public key, so it can seal but never open.
//
//   bun tools/staging-reveal.ts init                      make the key (Keychain) and turn sealing on
//   bun tools/staging-reveal.ts list                      every sealed note: id, date, category, place (no content)
//   bun tools/staging-reveal.ts show <id>                 decrypt one and print it
//   bun tools/staging-reveal.ts export <id> <file>        write one decrypted note to a file only you can read
//   bun tools/staging-reveal.ts export --since 2026-12-01 <file>   every sealed note since a date
//   bun tools/staging-reveal.ts tag <id> tag1,tag2        add tags to the readable stub (to find it again)
//   bun tools/staging-reveal.ts backup-key <file>         save a copy of the private key (keep it somewhere safe and offline)
import { existsSync, readFileSync, writeFileSync, mkdirSync, chmodSync } from 'node:fs'
import { homedir, userInfo } from 'node:os'
import { dirname, isAbsolute, join, resolve } from 'node:path'
import { spawnSync } from 'node:child_process'
import { SealedStore, SEAL_KEYCHAIN_ACCOUNT, SEAL_KEYCHAIN_SERVICE, sealedRecipientFile } from '../channel/sealed'

const STATE = join(homedir(), '.claude', 'channels', 'visionclaude')
const DIR = process.env.VISIONCLAUDE_STAGING_DIR?.startsWith(homedir() + '/') ? process.env.VISIONCLAUDE_STAGING_DIR : join(STATE, 'staging-vault')
const store = () => new SealedStore({ dir: DIR, recipientFile: sealedRecipientFile(STATE), log: () => {} })
const die = (m: string): never => { console.error(m); process.exit(1) }
const realHome = () => { const h = `/Users/${userInfo().username}`; return existsSync(h) ? h : homedir() }

function sh(cmd: string, args: string[], input?: string) {
  return spawnSync(cmd, args, { input, encoding: 'utf8', env: { ...process.env, HOME: realHome() } })
}
function privateKey(): string {
  const kc = join(realHome(), 'Library', 'Keychains', 'login.keychain-db')
  const r = sh('/usr/bin/security', ['find-generic-password', '-s', SEAL_KEYCHAIN_SERVICE, '-a', SEAL_KEYCHAIN_ACCOUNT, '-w', ...(existsSync(kc) ? [kc] : [])])
  if (r.status !== 0 || !r.stdout.trim()) return die('The sealing key is not in the Keychain (locked, or not set up: run init).')
  return r.stdout.trim()
}
function decrypt(id: string): string {
  const s = store()
  const rec = s.all().find(r => r.id === id)
  if (!rec) return die('No sealed note has that id. Run: list')
  if (!rec.hasBlob) return die('That entry has nothing stored: a password, code or account number was mentioned and deliberately not kept.')
  const r = sh('age', ['-d', '-i', '-', s.blobPath(id)], privateKey() + '\n')
  if (r.status !== 0) return die('Could not decrypt it (wrong key?).')
  return r.stdout
}
const safeOut = (p: string) => {
  const full = isAbsolute(p) ? p : resolve(p.replace(/^~(?=\/)/, homedir()))
  if (!full.startsWith(homedir() + '/')) die('Write the file inside your home folder.')
  if (existsSync(full)) die('That file already exists; choose a new name.')
  return full
}
const stamp = (t: number) => new Date(t).toLocaleString()

const [cmd, ...args] = process.argv.slice(2)
if (cmd === 'init') {
  const recipientFile = sealedRecipientFile(STATE)
  if (existsSync(recipientFile)) die('Already set up. (Refusing to replace the key: sealed notes would become unreadable.)')
  const g = sh('age-keygen', [])
  const text = (g.stdout || '') + (g.stderr || '')
  const pub = text.match(/(age1[a-z0-9]{50,})/)?.[1]
  const secret = text.match(/(AGE-SECRET-KEY-[A-Z0-9]+)/)?.[1]
  if (g.status !== 0 || !pub || !secret) die('age-keygen failed (is age installed?).')
  const k = sh('/usr/bin/security', ['add-generic-password', '-s', SEAL_KEYCHAIN_SERVICE, '-a', SEAL_KEYCHAIN_ACCOUNT, '-l', 'Ava sealed memories key', '-T', '/usr/bin/security', '-w', secret!])
  if (k.status !== 0) die('Could not save the key to the Keychain: ' + k.stderr.trim())
  mkdirSync(STATE, { recursive: true, mode: 0o700 })
  writeFileSync(recipientFile, pub + '\n', { mode: 0o600 })
  console.log('Sealing is on. The private key is in your Keychain (item "visionclaude-sealed").\nRun: bun tools/staging-reveal.ts backup-key ~/some/safe/place.txt  and keep that copy offline: if the key is lost, sealed notes cannot be recovered.\nRestart the glasses session so the server starts sealing.')
} else if (cmd === 'list') {
  const all = store().all().sort((a, b) => b.ts - a.ts)
  if (!all.length) console.log('Nothing sealed yet.')
  for (const r of all) console.log(`${r.id}  ${stamp(r.ts)}  ${r.category.padEnd(10)} ${r.place ?? ''}  ${r.hasBlob ? 'encrypted' : 'nothing stored'}  ${r.status}  [${r.tags.join(', ')}]`)
} else if (cmd === 'show') {
  if (!args[0]) die('usage: show <id>')
  const rec = store().all().find(r => r.id === args[0])
  const text = decrypt(args[0])
  console.log(`--- ${rec ? `${rec.category}, ${stamp(rec.ts)}${rec.place ? ', ' + rec.place : ''}` : args[0]} ---\n${text.trim()}\n---`)
} else if (cmd === 'export') {
  const since = args[0] === '--since' ? args[1] : undefined
  const out = since ? args[2] : args[1]
  if (!out || (!since && !args[0])) die('usage: export <id> <file>   or   export --since YYYY-MM-DD <file>')
  const s = store()
  const ids = since ? s.find({ since }).filter(r => r.hasBlob).map(r => r.id) : [args[0]]
  if (!ids.length) die('Nothing matches.')
  const file = safeOut(out)
  const body = ids.map(id => { const r = s.all().find(x => x.id === id)!; return `## ${r.category} · ${stamp(r.ts)}${r.place ? ' · ' + r.place : ''} · ${id}\n\n${decrypt(id).trim()}\n` }).join('\n')
  mkdirSync(dirname(file), { recursive: true })
  writeFileSync(file, body, { mode: 0o600 })
  chmodSync(file, 0o600)
  console.log(`Wrote ${ids.length} note(s) to ${file} (readable only by you). Delete it when you are done.`)
} else if (cmd === 'tag') {
  if (!args[0] || !args[1]) die('usage: tag <id> tag1,tag2')
  console.log(store().setTags(args[0], args[1].split(',')) ? 'Tags updated on the stub.' : 'No sealed note has that id.')
} else if (cmd === 'backup-key') {
  if (!args[0]) die('usage: backup-key <file>')
  const file = safeOut(args[0])
  writeFileSync(file, `# Ava sealed memories key. Anyone with this file can read your sealed notes. Keep it offline.\n${privateKey()}\n`, { mode: 0o600 })
  console.log(`Saved to ${file}. Move it somewhere safe and offline, then delete this copy.`)
} else {
  die('usage: init | list | show <id> | export <id|--since DATE> <file> | tag <id> <tags> | backup-key <file>')
}
