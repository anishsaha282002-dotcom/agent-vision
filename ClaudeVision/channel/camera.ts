// Ava's cameras: a photo or a short video from the glasses, the iPhone, this Mac or a Home Assistant camera.
//
// Every capture is approved on the phone/watch first (the server's confirm list), so nothing records on a guess.
// The Mac records here with ffmpeg; the phone, glasses and Home Assistant cameras are captured by the app, which
// posts the file back to /camera-result. Files stay in one private folder; only the path goes to Claude.

import { mkdirSync, existsSync, writeFileSync, renameSync, unlinkSync, chmodSync } from 'node:fs'
import { join } from 'node:path'

export type Source = 'mac' | 'phone' | 'glasses' | 'home'
export type Kind = 'photo' | 'video'
export interface CameraRequest { source: Source; kind: Kind; seconds: number; camera: string }

export const MAX_VIDEO_SECONDS = 60
const SOURCES: Source[] = ['mac', 'phone', 'glasses', 'home']
const NAMES: Record<Source, string> = { mac: 'the Mac camera', phone: 'the iPhone camera', glasses: 'the glasses camera', home: 'a Home Assistant camera' }

export function parseRequest(args: Record<string, unknown>): CameraRequest {
  const source = String(args.source ?? '').toLowerCase() as Source
  if (!SOURCES.includes(source)) throw new Error(`source must be one of: ${SOURCES.join(', ')}`)
  const kind = String(args.kind ?? 'photo').toLowerCase()
  if (kind !== 'photo' && kind !== 'video') throw new Error('kind must be "photo" or "video"')
  let seconds = Number(args.seconds ?? 10)
  if (!Number.isFinite(seconds)) seconds = 10
  seconds = Math.min(MAX_VIDEO_SECONDS, Math.max(2, Math.round(seconds)))
  const camera = String(args.camera ?? '').replace(/[^\w .\-']/g, '').trim().slice(0, 60)
  return { source, kind: kind as Kind, seconds: kind === 'video' ? seconds : 0, camera }
}

/** The question shown on the phone and watch. */
export function describeRequest(r: CameraRequest): string {
  const which = r.camera ? `${NAMES[r.source]} "${r.camera}"` : NAMES[r.source]
  return r.kind === 'photo' ? `Ava wants to take a photo with ${which}` : `Ava wants to record ${r.seconds} seconds of video with ${which}`
}

export interface PhoneAnswer { ok: boolean; message: string }
export interface Runner { (cmd: string[], timeoutMs: number): Promise<{ code: number; stderr: string }> }

const defaultRun: Runner = async (cmd, timeoutMs) => {
  const proc = Bun.spawn(cmd, { stdout: 'ignore', stderr: 'pipe', stdin: 'ignore' })
  const timer = setTimeout(() => proc.kill(), timeoutMs)
  const stderr = await new Response(proc.stderr).text()
  const code = await proc.exited
  clearTimeout(timer)
  return { code, stderr }
}

export interface CameraOptions {
  dir: string
  confirm: (question: string) => Promise<boolean>
  askPhone: (req: CameraRequest, id: string) => Promise<PhoneAnswer>   // sends the request to the app and waits
  newId: () => string
  log: (line: string) => void
  ffmpeg?: string
  run?: Runner
  now?: () => Date
}

/** Picks the first camera (or the one whose name contains `want`) from `ffmpeg -list_devices` output. */
export function pickMacCamera(listing: string, want: string): { index: string; name: string } | null {
  const devices: { index: string; name: string }[] = []
  for (const line of listing.split('\n')) {
    if (/AVFoundation audio devices/i.test(line)) break
    const m = line.match(/\[(\d+)\]\s+(.+?)\s*$/)
    if (m && !/capture screen/i.test(m[2])) devices.push({ index: m[1], name: m[2] })
  }
  const w = want.toLowerCase()
  return (w ? devices.find(d => d.name.toLowerCase().includes(w)) : devices[0]) ?? null
}

export class Camera {
  private recent: number[] = []
  private pending = new Map<string, CameraRequest>()
  private ffmpeg: string
  private run: Runner
  private now: () => Date
  /** The most recent captured photo, so "save this" works on it. */
  lastPhoto = ''

  constructor(private o: CameraOptions) {
    this.ffmpeg = o.ffmpeg ?? ['/opt/homebrew/bin/ffmpeg', '/usr/local/bin/ffmpeg'].find(existsSync) ?? 'ffmpeg'
    this.run = o.run ?? defaultRun
    this.now = o.now ?? (() => new Date())
    mkdirSync(o.dir, { recursive: true, mode: 0o700 })
  }

  private target(r: CameraRequest, ext: string): string {
    const d = this.now()
    const p = (n: number) => String(n).padStart(2, '0')
    const stamp = `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}${p(d.getSeconds())}`
    let path = join(this.o.dir, `${r.source}-${r.kind}-${stamp}.${ext}`)
    for (let n = 2; existsSync(path); n++) path = join(this.o.dir, `${r.source}-${r.kind}-${stamp}-${n}.${ext}`)
    return path
  }

  /** Takes or records, after the user approves it on the phone/watch. Returns text for Claude. */
  async capture(args: Record<string, unknown>): Promise<string> {
    const req = parseRequest(args)
    const cutoff = Date.now() - 10 * 60_000
    this.recent = this.recent.filter(t => t > cutoff)
    if (this.recent.length >= 8) return 'Not done: too many camera requests in the last 10 minutes. Wait a bit.'
    this.recent.push(Date.now())

    this.o.log(`🎥 camera request: ${req.source} ${req.kind}${req.camera ? ` "${req.camera}"` : ''}`)
    if (!(await this.o.confirm(describeRequest(req)))) {
      this.o.log('🎥 camera request: not approved')
      return 'Not done: no approval came from the phone or watch (declined or not answered in time). Tell the user and offer to try again.'
    }
    const path = req.source === 'mac' ? await this.captureMac(req) : await this.captureViaPhone(req)
    if (!path.startsWith('/')) return `Not done: ${path}`
    if (req.kind === 'photo') this.lastPhoto = path
    this.o.log(`🎥 camera saved ${path.split('/').pop()}`)
    return req.kind === 'photo'
      ? `Done: photo saved at ${path}. Read that file to look at it.`
      : `Done: ${req.seconds}-second video saved at ${path}. You cannot watch video. Tell the user it is saved on the Mac (never read the file path aloud), or attach it with reply files if they want it sent.`
  }

  private async captureViaPhone(req: CameraRequest): Promise<string> {
    const id = this.o.newId()
    this.pending.set(id, req)
    try {
      const r = await this.o.askPhone(req, id)
      if (!r.ok) return r.message || 'the phone could not capture it'
      return r.message  // the saved path, set when the app posts the file
    } finally { this.pending.delete(id) }
  }

  /** True while a request with this id is waiting for the app's file. */
  waitingFor(id: string): boolean { return this.pending.has(id) }

  /** The app posted the captured file: save it. Returns the saved path. */
  async accept(id: string, bytes: Uint8Array, ext: string): Promise<string> {
    const req = this.pending.get(id)
    if (!req) throw new Error('no camera request is waiting for that file')
    const clean = /^[a-z0-9]{2,5}$/.test(ext) ? ext : req.kind === 'photo' ? 'jpg' : 'mp4'
    let path = this.target(req, clean)
    writeFileSync(path, bytes, { mode: 0o600 })
    if (clean === 'mjpeg' || clean === 'mjpg') {  // Home Assistant video arrives as a motion-JPEG stream
      const mp4 = this.target(req, 'mp4')
      const r = await this.run([this.ffmpeg, '-y', '-loglevel', 'error', '-f', 'mjpeg', '-i', path, '-c:v', 'libx264', '-preset', 'veryfast', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', mp4], 120_000)
      try { unlinkSync(path) } catch {}
      if (r.code !== 0 || !existsSync(mp4)) throw new Error('could not convert the camera video')
      path = mp4
    }
    try { chmodSync(path, 0o600) } catch {}
    return path
  }

  private async captureMac(req: CameraRequest): Promise<string> {
    const list = await this.run([this.ffmpeg, '-hide_banner', '-f', 'avfoundation', '-list_devices', 'true', '-i', ''], 15_000)
    const cam = pickMacCamera(list.stderr, req.camera)
    if (!cam) return req.camera ? `no Mac camera named "${req.camera}" was found` : 'this Mac has no camera that ffmpeg can see'
    const ext = req.kind === 'photo' ? 'jpg' : 'mp4'
    const out = this.target(req, ext)
    const tmp = `${out}.part.${ext}`
    const input = ['-f', 'avfoundation', '-framerate', '30', '-video_size', '1280x720', '-i', cam.index]
    const cmd = req.kind === 'photo'
      // About a second of frames while exposure settles; the last one is kept.
      ? [this.ffmpeg, '-y', '-loglevel', 'error', ...input, '-t', '1.5', '-update', '1', '-q:v', '2', tmp]
      : [this.ffmpeg, '-y', '-loglevel', 'error', ...input, '-t', String(req.seconds), '-c:v', 'libx264', '-preset', 'veryfast', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', tmp]
    const r = await this.run(cmd, (req.kind === 'photo' ? 30 : req.seconds + 30) * 1000)
    if (r.code !== 0 || !existsSync(tmp)) {
      try { unlinkSync(tmp) } catch {}
      const denied = /not authorized|permission|denied/i.test(r.stderr)
      this.o.log(`🎥 mac capture failed: ${r.stderr.trim().split('\n').pop()?.slice(0, 160) ?? ''}`)
      return denied ? 'macOS has not allowed camera access for this session. Allow it in System Settings > Privacy & Security > Camera.' : 'the Mac camera could not be read'
    }
    renameSync(tmp, out)
    try { chmodSync(out, 0o600) } catch {}
    return out
  }
}
