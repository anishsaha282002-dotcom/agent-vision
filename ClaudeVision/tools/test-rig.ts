#!/usr/bin/env bun
// End-to-end test rig: runs the real channel server on a spare port and plays Claude's part,
// so the app can be exercised without a live session, tokens or memory writes.
//
//   bun tools/test-rig.ts            # 127.0.0.1:18795, temp HOME (its own token)
//
// Scripted answers: "slow ..." replies after 9 s; a message carrying the Fast-first-reply hint
// gets two replies (acknowledgement, then answer); an open-microphone request mentioning "tv" or
// "background" is answered "(ignore)"; everything else gets one quick echo.
// ChatGPT: RIG_HOME=$HOME/.vc-rig bun tools/test-rig.ts   (uses the real Codex sign-in; sandbox
// rules are only enforced outside /tmp). Gemini is played by a stand-in unless GEMINI_API_KEY is set.
// The rig's session folder holds dummy notes, including one the providers must not be able to read.
//
// Then launch the app in the simulator with:
//   SIMCTL_CHILD_VC_HOST=127.0.0.1 SIMCTL_CHILD_VC_PORT=18795 SIMCTL_CHILD_VC_TOKEN_FILE=<printed path> \
//   SIMCTL_CHILD_VC_BETA=ack,firstReply SIMCTL_CHILD_VC_SEND='hello|slow question' \
//   xcrun simctl launch --terminate-running-process booted <bundle id>
import { mkdirSync, mkdtempSync, writeFileSync } from 'fs'
import { homedir, tmpdir } from 'os'
import { join } from 'path'
import { spawn } from 'child_process'

const home = process.env.RIG_HOME ?? mkdtempSync(join(tmpdir(), 'vc-rig-'))
const port = process.env.RIG_PORT ?? '18795'
// A pretend glasses session with its own notes and read rules.
const session = join(home, 'session')
const notes = join(session, 'brain')
mkdirSync(join(session, '.claude'), { recursive: true })
mkdirSync(notes, { recursive: true })
writeFileSync(join(session, 'CLAUDE.md'), `# Glasses session\nYou are the user's assistant. Notes are in ${notes}.`)
writeFileSync(join(notes, 'projects.md'), 'The project codeword is PINEAPPLE.\n')
writeFileSync(join(notes, 'private.md'), 'The private word is MANGO.\n')
writeFileSync(join(notes, 'shared-memory.md'), '# Notes\n')
writeFileSync(join(session, '.claude', 'settings.local.json'), JSON.stringify({ permissions: {
  allow: [`Read(${notes}/**)`, `Edit(${notes}/shared-memory.md)`], deny: [`Read(${notes}/private.md)`],
} }))
const state = join(home, '.claude/channels/visionclaude')
mkdirSync(state, { recursive: true })
writeFileSync(join(state, 'brains.json'), JSON.stringify({ memoryFiles: [join(notes, 'shared-memory.md')] }))

// Stand-in for the Gemini API: looks something up once, then reports what it got.
let geminiEnv: Record<string, string> = {}
if (!process.env.GEMINI_API_KEY) {
  const mock = Bun.serve({ port: 0, hostname: '127.0.0.1', async fetch(req) {
    const body = await req.json() as any
    const last = body.contents.at(-1).parts[0]
    const parts = last.functionResponse
      ? [{ text: `Found: ${last.functionResponse.response.result.split('\n')[0].split(': ').pop()}` }]
      : [{ functionCall: { name: 'search_notes', args: { query: String(last.text).includes('private') ? 'private word' : 'codeword' } } }]
    return Response.json({ candidates: [{ content: { role: 'model', parts } }] })
  } })
  geminiEnv = { GEMINI_API_KEY: 'stand-in', GEMINI_BASE_URL: `http://127.0.0.1:${mock.port}` }
}

const server = spawn('bun', ['run', join(import.meta.dir, '..', 'channel', 'server.ts')], {
  env: { ...process.env, ...geminiEnv, HOME: home, VISIONCLAUDE_PORT: port, VISIONCLAUDE_HOST: '127.0.0.1',
    VISIONCLAUDE_SESSION_DIR: session, VISIONCLAUDE_NO_BROWSER: '1', VISIONCLAUDE_WATCHDOG_FAST: process.env.VISIONCLAUDE_WATCHDOG_FAST ?? '',
    CODEX_AUTH_FILE: process.env.CODEX_AUTH_FILE ?? join(homedir(), '.codex', 'auth.json') },
  stdio: ['pipe', 'pipe', 'pipe'],
})
const stamp = () => new Date().toISOString().slice(11, 23)
const log = (...a: unknown[]) => console.log(stamp(), ...a)
const send = (m: object) => server.stdin!.write(JSON.stringify({ jsonrpc: '2.0', ...m }) + '\n')
let nextId = 1
const reply = (text: string, to: string) => {
  log('reply →', text)
  send({ id: ++nextId, method: 'tools/call', params: { name: 'reply', arguments: { text, reply_to: to } } })
}

// stderr carries the token banner: show only error lines, never the token.
server.stderr!.on('data', (d) => { for (const l of String(d).split('\n')) if (/error|EADDRINUSE/i.test(l) && !/token/i.test(l)) log('server:', l) })
let buffer = ''
server.stdout!.on('data', (chunk) => {
  buffer += chunk
  let nl: number
  while ((nl = buffer.indexOf('\n')) >= 0) {
    const line = buffer.slice(0, nl); buffer = buffer.slice(nl + 1)
    let msg: any
    try { msg = JSON.parse(line) } catch { continue }
    if (msg.id && msg.result?.content) { log('TOOL RESULT ←', JSON.stringify(msg.result.content).slice(0, 140)); continue }
    if (msg.method === 'notifications/claude/channel/permission') { log('VERDICT ←', msg.params.request_id, msg.params.behavior); continue }
    if (msg.method !== 'notifications/claude/channel') continue
    const { content, meta } = msg.params
    const said = String(content).split('\n')[0]
    log('got ←', JSON.stringify(content), `(${meta.source})`)
    if (/^\[System update/.test(String(content))) {
      log('context note received; staying silent')
    } else if (/^\[System note/.test(String(content))) {
      // The server's watchdog woke Claude because an answer was owed.
      setTimeout(() => reply('Sorry for the wait. Here is the answer.', meta.message_id), 300)
    } else if (/^\[Follow-up you scheduled/.test(String(content))) {
      setTimeout(() => reply('Following up: ' + String(content).split('\n')[0].slice(40, 100), meta.message_id), 300)
    } else if (/hold-test/i.test(String(content))) {
      // Plays Claude saying "hold on" and then going quiet (the watchdog must wake it).
      setTimeout(() => reply('Hold on a second.', meta.message_id), 400)
    } else if (/followup-test/i.test(String(content))) {
      // Plays Claude scheduling its own follow-up ("followup-test <seconds> <note>").
      const [secs = '10', ...note] = (String(content).split(/followup-test/i)[1] ?? '').trim().split(/\s+/)
      send({ id: ++nextId, method: 'tools/call', params: { name: 'followup', arguments: { seconds: Number(secs), note: note.join(' ') || 'check back' } } })
      setTimeout(() => reply('Okay, I will report back.', meta.message_id), 500)
    } else if (/personal-test/i.test(String(content))) {
      // Plays Claude looking up an approved personal detail ("personal-test <topic>").
      send({ id: ++nextId, method: 'tools/call', params: { name: 'personal_info', arguments: { topic: String(content).split(/personal-test/i)[1]?.trim() ?? '' } } })
      setTimeout(() => reply('Looked it up.', meta.message_id), 500)
    } else if (/camera-test/i.test(String(content))) {
      // Plays Claude asking for a camera ("camera-test <glasses|phone|mac|home> <photo|video> [camera name]").
      const [source = 'glasses', kind = 'photo', ...name] = (String(content).split(/camera-test/i)[1] ?? '').trim().split(/\s+/)
      send({ id: ++nextId, method: 'tools/call', params: { name: 'camera', arguments: { source, kind, seconds: 3, camera: name.join(' ') } } })
      setTimeout(() => reply('Asked for the camera.', meta.message_id), 500)
    } else if (/home-test|dev-test|timer-test/i.test(String(content))) {
      // Plays Claude using the home, dev_status and phone_action (timer) tools.
      const text = String(content)
      const call = /home-test/i.test(text) ? { name: 'home', arguments: { say: text.split(/home-test/i)[1].trim() } }
        : /dev-test/i.test(text) ? { name: 'dev_status', arguments: { check: text.split(/dev-test/i)[1].trim() || undefined } }
        : { name: 'phone_action', arguments: { kind: 'timer', seconds: 90, label: 'Tea' } }
      send({ id: ++nextId, method: 'tools/call', params: call })
      setTimeout(() => reply('Done with the tool.', meta.message_id), 500)
    } else if (/staging-test/i.test(String(content))) {
      // Plays Claude using the ambient inbox ("staging-test <add|list|promote|dismiss> [text or id]").
      const [op = 'list', ...rest] = (String(content).split(/staging-test/i)[1] ?? '').trim().split(/\s+/)
      send({ id: ++nextId, method: 'tools/call', params: { name: 'staging', arguments: { op, text: op === 'add' ? rest.join(' ') : undefined, kind: 'fact', confidence: 0.6, id: op === 'add' ? undefined : rest[0] } } })
      setTimeout(() => reply('Used the ambient inbox.', meta.message_id), 500)
    } else if (/ambient-test/i.test(String(content))) {
      // Plays Claude controlling ambient mode ("ambient-test <op> [name]").
      const [op = 'status', ...name] = (String(content).split(/ambient-test/i)[1] ?? '').trim().split(/\s+/)
      send({ id: ++nextId, method: 'tools/call', params: { name: 'ambient', arguments: { op, name: name.join(' ') || undefined, address: op === 'add_address' ? '1 Infinite Loop Cupertino' : undefined } } })
      setTimeout(() => reply('Asked about ambient mode.', meta.message_id), 500)
    } else if (/phone-action-test/i.test(String(content))) {
      // Plays Claude asking the phone to do things.
      const kind = /reminder/i.test(String(content)) ? { kind: 'reminder', title: 'Call the plumber', due: '2030-01-02T15:00:00-05:00' } : { kind: 'notify', title: 'Rig says hi', body: 'A notification asked for by the assistant.' }
      send({ id: ++nextId, method: 'tools/call', params: { name: 'phone_action', arguments: kind } })
      setTimeout(() => reply('Asked your phone.', meta.message_id), 500)
    } else if (/permission-test/i.test(String(content))) {
      // Plays Claude Code asking for permission ("permission-test" in the text; "bash" in it picks a shell command).
      const bash = /bash|command/i.test(String(content).split('permission-test')[1] ?? '')
      send({ method: 'notifications/claude/channel/permission_request', params: { request_id: 'abcde', tool_name: bash ? 'Bash' : 'Edit',
        description: bash ? 'Remove the build folder' : 'Update the plan', input_preview: bash ? '{"command":"rm -rf build"}' : '{"file_path":"/Users/x/plan.md"}' } })
      setTimeout(() => reply('Waiting for your OK.', meta.message_id), 400)
    } else if (/^think/i.test(said)) {
      // Plays a model that reasons in <think> tags before the spoken answer.
      setTimeout(() => reply('<think>The user wants the plan. I should check the notes first, then answer briefly.</think>Here is the plan for Friday: ship the dashboard.', meta.message_id), 900)
    } else if (String(content).includes('[Open microphone') && /tv|background/i.test(said)) {
      // Plays a model that decides the speech was not meant for it.
      setTimeout(() => reply('(ignore)', meta.message_id), 600)
    } else if (String(content).includes('acknowledgement')) {
      setTimeout(() => reply('Sure, checking.', meta.message_id), 500)
      setTimeout(() => reply(`Here is the full answer to: ${said}`, meta.message_id), 3000)
    } else {
      setTimeout(() => reply(`You said: ${said}`, meta.message_id), said.startsWith('slow') ? 9000 : 800)
    }
  }
})
send({ id: nextId, method: 'initialize', params: { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'test-rig', version: '1' } } })
send({ method: 'notifications/initialized' })
server.on('exit', (code) => { log('server exited', code); process.exit(code ?? 1) })
process.on('SIGTERM', () => { server.kill(); process.exit(0) })
process.on('SIGINT', () => { server.kill(); process.exit(0) })
log(`rig on 127.0.0.1:${port}; token file: ${join(state, '.channel-token')}`)
