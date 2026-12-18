#!/usr/bin/env bun
// Owner-only editor for Ava's personal details (the encrypted file the channel server reads, read-only).
//   bun tools/ava-personal.ts init                      make Ava's own key (Keychain) + an empty encrypted file
//   bun tools/ava-personal.ts edit                      decrypt to a private temp file, open $EDITOR, check, re-encrypt
//   bun tools/ava-personal.ts add "Title" [--speak yes|confirm] [--also "a, b"] [--text "..."]   (text may also come from stdin)
//   bun tools/ava-personal.ts remove "Title"
//   bun tools/ava-personal.ts list                      titles and speak levels, never the text
//   bun tools/ava-personal.ts check                     counts and problems, never the text
// The private key never prints. Run it yourself in a terminal; the glasses session has no write path to this file.
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from 'fs'
import { homedir, tmpdir } from 'os'
import { join } from 'path'
import { spawnSync } from 'child_process'
import { ageDecrypt, keychainKey, KEYCHAIN_ACCOUNT, KEYCHAIN_SERVICE, parsePersonal, PERSONAL_FILE, PERSONAL_PUB, validate } from '../channel/personal'

const STATE = join(homedir(), '.claude', 'channels', 'visionclaude')
const FILE = join(STATE, PERSONAL_FILE)
const PUB = join(STATE, PERSONAL_PUB)

const STARTER = [
  '# Ava personal details: facts you approve for Ava to SAY ALOUD. Nothing else belongs here.',
  '# Each entry: a "## Title" line, then "speak: yes" (say it) or "speak: confirm" (ask on your watch/phone first),',
  '# optional "also: other names", then the text. Entries without a speak line are never used.',
  '# No passwords, keys, codes, card, bank, ID or Social Security numbers: saving is refused if they appear.',
  '#',
  '# ## Preferred name',
  '# speak: yes',
  '# also: what to call me, nickname',
  '# Bradley',
  '',
].join('\n')

const die = (m: string): never => { console.error(m); process.exit(1) }
const sh = (cmd: string, args: string[], input?: string) => spawnSync(cmd, args, { input, encoding: 'utf8' })

function encrypt(text: string) {
  const { errors } = validate(text)
  if (errors.length) die(`Not saved:\n  ${errors.join('\n  ')}`)
  if (!existsSync(PUB)) die('No key yet: run init first.')
  const tmp = FILE + '.new'
  const r = sh('age', ['-R', PUB, '-o', tmp], text)
  if (r.status !== 0) die(`age failed: ${r.stderr.trim()}`)
  chmodSync(tmp, 0o600)
  if (existsSync(FILE)) { const bak = FILE + '.bak'; writeFileSync(bak, readFileSync(FILE), { mode: 0o600 }) }
  renameSync(tmp, FILE)
}

const current = () => ageDecrypt(keychainKey)(FILE)

function wipe(dir: string) {
  try { const f = join(dir, 'personal.md'); if (existsSync(f)) writeFileSync(f, ' '.repeat(Math.max(1, statSync(f).size))) } catch {}
  rmSync(dir, { recursive: true, force: true })
}

async function main() {
  const [cmd, ...rest] = process.argv.slice(2)
  mkdirSync(STATE, { recursive: true })
  if (cmd === 'init') {
    if (existsSync(FILE) || sh('/usr/bin/security', ['find-generic-password', '-s', KEYCHAIN_SERVICE, '-a', KEYCHAIN_ACCOUNT]).status === 0)
      die('Already set up (key or file exists). Nothing changed.')
    const g = sh('age-keygen', [])
    const out = (g.stdout ?? '') + (g.stderr ?? '')
    const pub = out.match(/public key:\s*(age1[a-z0-9]+)/)?.[1]
    const secret = out.match(/AGE-SECRET-KEY-[A-Z0-9]+/)?.[0]
    if (g.status !== 0 || !pub || !secret) die('age-keygen failed.')
    // Only this Mac user's `security` tool may read the item without a prompt.
    const k = sh('/usr/bin/security', ['add-generic-password', '-s', KEYCHAIN_SERVICE, '-a', KEYCHAIN_ACCOUNT, '-l', 'Ava personal details key', '-T', '/usr/bin/security', '-w', secret!])
    if (k.status !== 0) die('Could not store the key in Keychain.')
    writeFileSync(PUB, pub + '\n', { mode: 0o644 })
    encrypt(STARTER)
    console.log(`Done. Key stored in Keychain item "${KEYCHAIN_SERVICE}". Encrypted file: ${FILE}\nNext: bun tools/ava-personal.ts edit   (or add)`)
    return
  }
  if (!existsSync(FILE)) die('Not set up yet: run init first.')

  if (cmd === 'edit') {
    const dir = mkdtempSync(join(tmpdir(), 'ava-personal-'))
    chmodSync(dir, 0o700)
    const f = join(dir, 'personal.md')
    try {
      writeFileSync(f, await current(), { mode: 0o600 })
      for (;;) {
        const e = spawnSync(process.env.EDITOR || 'nano', [f], { stdio: 'inherit' })
        if (e.status !== 0) die('Editor did not exit cleanly. Nothing saved.')
        const text = readFileSync(f, 'utf8')
        const v = validate(text)
        if (!v.errors.length) { encrypt(text); v.warnings.forEach(w => console.log('note: ' + w)); console.log(`Saved ${parsePersonal(text).entries.length} entries.`); break }
        console.log('Not saved yet:\n  ' + v.errors.join('\n  '))
        if (/^n/i.test(prompt('Re-open the editor? [Y/n]') ?? 'n')) { console.log('Discarded.'); break }
      }
    } finally { wipe(dir) }
    return
  }

  if (cmd === 'add') {
    const title = rest[0]?.trim()
    if (!title || title.startsWith('--')) die('usage: add "Title" [--speak yes|confirm] [--also "a, b"] [--text "..."]')
    const opt = (n: string) => { const i = rest.indexOf(n); return i >= 0 ? rest[i + 1] : undefined }
    const speak = (opt('--speak') ?? 'yes').toLowerCase()
    if (speak !== 'yes' && speak !== 'confirm') die('--speak must be yes or confirm')
    const body = (opt('--text') ?? (process.stdin.isTTY ? '' : await Bun.stdin.text())).trim()
    if (!body) die('No text given (use --text or pipe it in).')
    const old = await current()
    const kept = splitEntries(old).filter(e => e.title.toLowerCase() !== title.toLowerCase())
    const block = `## ${title}\nspeak: ${speak}\n${opt('--also') ? `also: ${opt('--also')}\n` : ''}${body}\n`
    encrypt([...kept.map(e => e.raw), block].join('\n').replace(/^\n+/, ''))
    console.log(`Saved "${title}" (${speak}).`)
    return
  }

  if (cmd === 'remove') {
    const title = rest[0]?.trim() ?? ''
    const old = await current()
    const all = splitEntries(old)
    const kept = all.filter(e => e.title.toLowerCase() !== title.toLowerCase())
    if (kept.length === all.length) die(`No entry called "${title}".`)
    encrypt(kept.map(e => e.raw).join('\n'))
    console.log(`Removed "${title}". (The previous encrypted version is kept as ${PERSONAL_FILE}.bak.)`)
    return
  }

  if (cmd === 'list' || cmd === 'check') {
    const text = await current()
    const { entries } = parsePersonal(text)
    const v = validate(text)
    if (cmd === 'list') entries.forEach(e => console.log(`${e.speak.padEnd(8)} ${e.title}`))
    console.log(`${entries.length} entries (${entries.filter(e => e.speak === 'confirm').length} ask first). Problems: ${v.errors.length}.`)
    v.errors.forEach(x => console.log('  ' + x)); v.warnings.forEach(x => console.log('  note: ' + x))
    return
  }
  die('usage: init | edit | add | remove | list | check')
}

/** Splits the plaintext into the header comments and one raw block per "## " entry, so edits keep everything else. */
function splitEntries(text: string): { title: string; raw: string }[] {
  const out: { title: string; raw: string }[] = []
  let cur: string[] | null = null, title = ''
  const head: string[] = []
  for (const line of text.split(/\r?\n/)) {
    const h = line.match(/^##\s+(.+)$/)
    if (h) { if (cur) out.push({ title, raw: cur.join('\n').trimEnd() + '\n' }); cur = [line]; title = h[1].trim() }
    else if (cur) cur.push(line)
    else head.push(line)
  }
  if (cur) out.push({ title, raw: cur.join('\n').trimEnd() + '\n' })
  return [{ title: '\u0000header', raw: head.join('\n').trimEnd() + '\n' }, ...out]
}

main().catch(e => die(String(e instanceof Error ? e.message : e)))
