// Copies a finished meeting note into Apple Notes (iCloud folder "Vision Agent - <assistant>"), so it syncs by iCloud to every Apple
// device and shows up in Notes search. macOS only. The first time, macOS asks whether to let this program control
// Notes; that is the user's choice. The text goes to AppleScript as arguments, never inside the script itself.
import { spawn } from 'child_process'

const SCRIPT = `on run argv
  set theTitle to item 1 of argv
  set theFolder to item 2 of argv
  set theBody to item 3 of argv
  tell application "Notes"
    if (count of (accounts whose name is "iCloud")) is 0 then error "iCloud is not turned on for Notes on this Mac"
    tell account "iCloud"
      if not (exists folder theFolder) then make new folder with properties {name:theFolder}
      make new note at folder theFolder with properties {name:theTitle, body:theBody}
    end tell
  end tell
end run`

/** "Vision Agent - Claude": one iCloud folder per assistant. */
export function appleNotesFolder(agent: string): string {
  const name = agent.replace(/[^\w .\-]/g, '').trim().slice(0, 40)
  return `Vision Agent - ${name || 'Claude'}`
}

const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')

export function appleNotesBody(m: { title: string; summary?: string; decisions?: string[]; actionItems?: string[]; openQuestions?: string[] }): string {
  const list = (name: string, items?: string[]) => items?.length ? `<h3>${name}</h3><ul>${items.map(i => `<li>${esc(i)}</li>`).join('')}</ul>` : ''
  return [
    `<h1>${esc(m.title)}</h1>`,
    m.summary ? `<p>${esc(m.summary)}</p>` : '',
    list('Decisions', m.decisions), list('Action items', m.actionItems), list('Open questions', m.openQuestions),
  ].join('')
}

export const appleNotesScript = SCRIPT

/** '' on success, otherwise why not. */
export function copyToAppleNotes(title: string, folder: string, bodyHtml: string): Promise<string> {
  if (process.platform !== 'darwin') return Promise.resolve('Apple Notes copying needs a Mac')
  return new Promise(resolve => {
    const p = spawn('osascript', ['-e', SCRIPT, title.slice(0, 120), folder, bodyHtml.slice(0, 60_000)], { stdio: ['ignore', 'ignore', 'pipe'] })
    let err = ''
    p.stderr!.on('data', d => { err += d })
    const timer = setTimeout(() => { p.kill(); resolve('Notes did not answer (is the permission prompt waiting on the Mac?)') }, 25_000)
    p.on('error', e => { clearTimeout(timer); resolve(e.message) })
    p.on('close', code => { clearTimeout(timer); resolve(code === 0 ? '' : (err.trim().slice(0, 200) || `osascript exited ${code}`)) })
  })
}
