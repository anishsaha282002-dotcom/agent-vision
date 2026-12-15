// Gemini through the Gemini API (an API key, not the Gemini CLI: Google stopped serving CLI
// requests for personal accounts in June 2026). It has no access to this Mac beyond two
// lookups that obey the same read rules as the glasses session.
import { readFileSync } from 'fs'
import type { Inline } from './attachments'
import type { Step } from '../activity'
import { readAllowed, searchNotes, type Access } from './context'

const TOOLS = [{ functionDeclarations: [
  { name: 'read_note', description: 'Read one note or file by its full path.',
    parameters: { type: 'OBJECT', properties: { path: { type: 'STRING' } }, required: ['path'] } },
  { name: 'search_notes', description: 'Search the notes for a word or phrase; returns matching lines with their file paths.',
    parameters: { type: 'OBJECT', properties: { query: { type: 'STRING' } }, required: ['query'] } },
] }]

export class Gemini {
  private history: any[] = []

  constructor(private key: () => string) {}

  status(): { available: boolean; note: string } {
    return this.key() ? { available: true, note: '' } : { available: false, note: 'needs an API key' }
  }

  get fresh(): boolean { return this.history.length === 0 }

  async ask(req: { text: string; onStep?: (s: Step) => void; inline?: Inline[]; model: string; instructions: string; access: Access }): Promise<string> {
    const parts: any[] = [{ text: req.text }]
    for (const i of req.inline ?? []) parts.push({ inlineData: i })
    const contents = [...this.history, { role: 'user', parts }]
    const base = process.env.GEMINI_BASE_URL || 'https://generativelanguage.googleapis.com'
    for (let step = 0; step < 5; step++) {
      const res = await fetch(`${base}/v1beta/models/${encodeURIComponent(req.model)}:generateContent`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-goog-api-key': this.key() },
        body: JSON.stringify({ systemInstruction: { parts: [{ text: req.instructions }] }, contents, tools: TOOLS }),
        signal: AbortSignal.timeout(60_000),
      })
      const data = await res.json().catch(() => ({})) as any
      if (!res.ok) throw new Error(data?.error?.message?.slice(0, 160) ?? `HTTP ${res.status}`)
      const content = data?.candidates?.[0]?.content
      if (!content?.parts) throw new Error('empty answer')
      contents.push(content)                       // kept as sent: tool calls carry signatures
      const calls = content.parts.filter((p: any) => p.functionCall)
      if (!calls.length) {
        const answer = content.parts.filter((p: any) => p.text && !p.thought).map((p: any) => p.text).join('').trim()
        // Keep a short text-only memory of the exchange; photos are not resent.
        this.history = [...this.history, { role: 'user', parts: [{ text: req.text }] }, { role: 'model', parts: [{ text: answer }] }].slice(-20)
        return answer
      }
      for (const p of calls) req.onStep?.({ kind: 'tool', title: p.functionCall.name === 'search_notes' ? 'Searching notes' : 'Reading a note', detail: String(JSON.stringify(p.functionCall.args ?? {})).slice(0, 160) })
      contents.push({ role: 'user', parts: calls.map((p: any) => {
        let result: string
        try {
          const args = p.functionCall.args ?? {}
          result = p.functionCall.name === 'read_note' ? readAllowed(req.access, String(args.path ?? ''))
            : p.functionCall.name === 'search_notes' ? searchNotes(req.access, String(args.query ?? ''))
            : 'no such tool'
        } catch (e) { result = e instanceof Error ? e.message : String(e) }
        return { functionResponse: { name: p.functionCall.name, ...(p.functionCall.id ? { id: p.functionCall.id } : {}), response: { result } } }
      }) })
    }
    throw new Error('too many lookups')
  }
}
