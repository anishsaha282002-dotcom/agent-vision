#!/usr/bin/env bun
// Nightly cleanup for the memory bank: moves old notes into Archive/ (never deletes), moves duplicate lines out of
// Shared Memory.md into an archive file, and refreshes the "Recent" links in MEMORY.md.
//   bun tools/memory-maintain.ts <memory folder>
import { appendFileSync, existsSync, mkdirSync, readdirSync, readFileSync, renameSync, writeFileSync } from 'fs'
import { join } from 'path'

const pad = (n: number) => String(n).padStart(2, '0')
const day = (d: Date) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`
const stamp = (d: Date) => `${day(d)} ${pad(d.getHours())}:${pad(d.getMinutes())}`

/** Moves files named YYYY-MM-DD... older than `days` into Archive/<folder>/<year>/. */
export function archiveOld(dir: string, folder: string, days: number, now: Date): number {
  const src = join(dir, folder)
  if (!existsSync(src)) return 0
  const cutoff = new Date(now.getTime() - days * 86_400_000)
  let moved = 0
  for (const name of readdirSync(src)) {
    const m = name.match(/^(\d{4})-(\d{2})-(\d{2})/)
    if (!m || !name.endsWith('.md')) continue
    if (new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3])) >= cutoff) continue
    const dest = join(dir, 'Archive', folder, m[1])
    mkdirSync(dest, { recursive: true })
    let target = join(dest, name)
    for (let n = 2; existsSync(target); n++) target = join(dest, name.replace(/\.md$/, ` ${n}.md`))
    renameSync(join(src, name), target)
    moved++
  }
  return moved
}

/** Moves repeated "- ..." lines (after the first copy) out of Shared Memory.md into an archive file. */
export function dedupeShared(dir: string, now: Date): number {
  const file = join(dir, 'Shared Memory.md')
  if (!existsSync(file)) return 0
  const seen = new Set<string>(); const keep: string[] = []; const dupes: string[] = []
  for (const line of readFileSync(file, 'utf8').split('\n')) {
    const key = line.replace(/^- \d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}\s*·\s*[^·]*·\s*/, '- ').trim().toLowerCase()
    if (line.startsWith('- ') && seen.has(key)) dupes.push(line)
    else { if (line.startsWith('- ')) seen.add(key); keep.push(line) }
  }
  if (!dupes.length) return 0
  mkdirSync(join(dir, 'Archive'), { recursive: true })
  appendFileSync(join(dir, 'Archive', 'Shared Memory duplicates.md'), `\n## Moved ${stamp(now)}\n${dupes.join('\n')}\n`)
  writeFileSync(file + '.tmp', keep.join('\n')); renameSync(file + '.tmp', file)
  return dupes.length
}

const START = '<!-- agent-vision:recent -->', END = '<!-- /agent-vision:recent -->'

/** Rewrites the block between the markers in MEMORY.md with links to the latest notes. */
export function rebuildRecent(dir: string): boolean {
  const file = join(dir, 'MEMORY.md')
  if (!existsSync(file)) return false
  const latest = (folder: string, n: number) => existsSync(join(dir, folder))
    ? readdirSync(join(dir, folder)).filter(f => f.endsWith('.md')).sort().reverse().slice(0, n).map(f => `- [[${folder}/${f.replace(/\.md$/, '')}]]`) : []
  const block = [START, '## Recent', '', '**Days**', ...latest('Daily', 7), '', '**Meetings**', ...latest('Meetings', 8), '', '**Quick notes**', ...latest('Inbox', 3), END].join('\n')
  let text = readFileSync(file, 'utf8')
  const a = text.indexOf(START), b = text.indexOf(END)
  text = a >= 0 && b > a ? text.slice(0, a) + block + text.slice(b + END.length) : text.replace(/\s*$/, '\n\n') + block + '\n'
  writeFileSync(file + '.tmp', text); renameSync(file + '.tmp', file)
  return true
}

export function maintain(dir: string, now = new Date()): { archived: number; duplicates: number } {
  const archived = archiveOld(dir, 'Daily', 60, now) + archiveOld(dir, 'Inbox', 30, now) + archiveOld(dir, 'Meetings', 365, now)
  const duplicates = dedupeShared(dir, now)
  rebuildRecent(dir)
  mkdirSync(join(dir, 'Archive'), { recursive: true })
  appendFileSync(join(dir, 'Archive', 'maintenance-log.md'), `- ${stamp(now)} archived ${archived} note(s), moved ${duplicates} duplicate line(s)\n`)
  writeFileSync(join(dir, 'Archive', '.maintenance.json'), JSON.stringify({ at: now.toISOString(), archived, duplicates }))
  return { archived, duplicates }
}

if (import.meta.main) {
  const dir = process.argv[2]
  if (!dir || !existsSync(join(dir, 'MEMORY.md'))) { console.error('usage: memory-maintain.ts <memory folder containing MEMORY.md>'); process.exit(2) }
  console.log(JSON.stringify(maintain(dir)))
}
