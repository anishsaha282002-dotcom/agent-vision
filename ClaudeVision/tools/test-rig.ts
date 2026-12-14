#!/usr/bin/env bun
// End-to-end test rig: runs the real channel server on a spare port and plays Claude's part,
// so the app can be exercised without a live session, tokens or memory writes.
//
//   bun tools/test-rig.ts            # 127.0.0.1:18795, temp HOME (its own token)
//
// Scripted answers: "slow ..." replies after 9 s; a message carrying the Fast-first-reply hint
// gets two replies (acknowledgement, then answer); everything else gets one quick echo.
// Then launch the app in the simulator with:
//   SIMCTL_CHILD_VC_HOST=127.0.0.1 SIMCTL_CHILD_VC_PORT=18795 SIMCTL_CHILD_VC_TOKEN_FILE=<printed path> \
//   SIMCTL_CHILD_VC_BETA=ack,firstReply SIMCTL_CHILD_VC_SEND='hello|slow question' \
//   xcrun simctl launch --terminate-running-process booted <bundle id>
import { mkdtempSync } from 'fs'
import { tmpdir } from 'os'
import { join } from 'path'
import { spawn } from 'child_process'

const home = process.env.RIG_HOME ?? mkdtempSync(join(tmpdir(), 'vc-rig-'))
const port = process.env.RIG_PORT ?? '18795'
const server = spawn('bun', ['run', join(import.meta.dir, '..', 'channel', 'server.ts')], {
  env: { ...process.env, HOME: home, VISIONCLAUDE_PORT: port, VISIONCLAUDE_HOST: '127.0.0.1' },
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
    if (msg.method !== 'notifications/claude/channel') continue
    const { content, meta } = msg.params
    const said = String(content).split('\n')[0]
    log('got ←', JSON.stringify(content), `(${meta.source})`)
    if (String(content).includes('acknowledgement')) {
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
log(`rig on 127.0.0.1:${port}; token file: ${join(home, '.claude/channels/visionclaude/.channel-token')}`)
