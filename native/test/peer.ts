// Drives real nodes as separate processes.
import { spawn, type ChildProcess } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

// Never let test people loose on the real relays.
process.env.QUIKK_NO_SEEDS = '1'
export const binary = process.argv[2] ?? 'zig-out/bin/quikk-node'
const root = mkdtempSync(join(tmpdir(), 'quikk-test-'))

export interface State {
  me: string
  claim: { handle: string; state: string }
  certs: { id: string; handle: string; crowd: number; revoked: boolean }[]
  spaces: { id: string; name: string; peer: string | null }[]
  online: { id: string; status: string; direct: boolean; voice: { space: string; channel: string } | null }[]
  chain: { height: number; tip: string; enrolled: number }
  port: number
  links: number
  relays: number
  relay: { offer: boolean | null; reach: 'unknown' | 'closed' | 'open'; guests: number }
  /** Ways to meet somebody that others registered here. */
  tags: number
}
export interface Event { id: string; space: string; author: string; body: string }

export class Peer {
  events: Event[] = []
  sounds: { from: string; data: string; at: number }[] = []
  pictures: { from: string; w: number; h: number; size: number; first: number }[] = []
  #child!: ChildProcess
  #replies: ((r: { ok?: unknown; error?: string }) => void)[] = []
  readonly dir: string
  readonly name: string
  readonly port: string
  readonly more: string[]
  /** Port 'none' is somebody nobody can call, as behind a router. */
  constructor(name: string, port = '0', more: string[] = []) {
    this.more = more
    this.name = name
    this.port = port
    this.dir = join(root, name)
    this.start()
  }
  /** Where it could be called, once asked for its state. */
  lastPort = '0'
  start(port = this.port) {
    let rest = ''
    this.#child = spawn(binary, [this.dir, port, ...this.more], { stdio: ['pipe', 'pipe', 'pipe'] })
    this.#child.stderr!.on('data', (d) => process.env.VERBOSE && process.stderr.write(`[${this.name}] ${d}`))
    this.#child.stdout!.setEncoding('utf8').on('data', (d: string) => {
      const lines = (rest + d).split('\n')
      rest = lines.pop()!
      for (const line of lines) {
        const m = JSON.parse(line)
        if (m.type === 'reply') this.#replies.shift()!(m)
        else if (m.type === 'event') this.events.push(m.event)
        else if (m.type === 'picture') this.pictures.push(m)
        else if (m.type === 'sound') this.sounds.push({ ...m, data: Buffer.from(m.data, 'hex').toString(), at: Date.now() })
      }
    })
  }
  get pid() {
    return this.#child.pid!
  }
  stop() {
    return new Promise<void>((done) => {
      if (this.#child.exitCode !== null || this.#child.signalCode) return done()
      this.#child.once('exit', () => done())
      this.#child.kill('SIGKILL')
    })
  }
  async call<T = any>(cmd: string, args: object = {}): Promise<T> {
    const r = await new Promise<{ ok?: unknown; error?: string }>((done) => {
      this.#replies.push(done)
      this.#child.stdin!.write(`${cmd} ${JSON.stringify(args)}\n`)
    })
    if (r.error) throw new Error(r.error)
    return r.ok as T
  }
  /** Commands that take plain text instead of JSON. */
  plain = <T = any>(line: string) =>
    new Promise<T>((done) => {
      this.#replies.push((r) => done(r.ok as T))
      this.#child.stdin!.write(`${line}\n`)
    })
  speak = (sound: string) => this.plain(`speak ${sound}`)
  state = async () => {
    const s = await this.call<State>('state')
    this.lastPort = String(s.port)
    return s
  }
  say = (space: string, text: string) => this.call('post', { space, body: JSON.stringify({ t: 'msg', text }) })
  heard = (text: string) => this.events.some((e) => JSON.parse(e.body).text === text)
}

export async function until(what: string, test: () => boolean | Promise<boolean>, seconds = 25) {
  const start = Date.now()
  while (!(await test())) {
    if (Date.now() - start > seconds * 1000) throw new Error(`Timed out: ${what}`)
    await new Promise((r) => setTimeout(r, 50))
  }
  console.log(`ok  ${what} (${((Date.now() - start) / 1000).toFixed(1)}s)`)
}
export async function fails(what: string, error: string, run: () => Promise<unknown>) {
  const got = await run().then(() => 'no error', (e: Error) => e.message)
  if (got !== error) throw new Error(`${what}: expected ${error}, got ${got}`)
  console.log(`ok  ${what}`)
}

const all: Peer[] = []
export const peer = (name: string, port?: string, ...more: string[]) => (all.push(new Peer(name, port, more)), all.at(-1)!)
export const agree = async (...ps: Peer[]) => new Set((await Promise.all(ps.map((p) => p.state()))).map((s) => s.chain.tip)).size === 1

/** Runs a test and cleans up whatever happens. */
export async function run(test: () => Promise<void>) {
  try {
    await test()
  } catch (e) {
    console.error(`\nFAILED ${(e as Error).message}`)
    for (const p of all) console.error(p.name, JSON.stringify(await Promise.race([Promise.all([p.state(), p.call('network')]).catch(String), new Promise((r) => setTimeout(r, 500, 'no answer'))])).slice(0, 4000))
    process.exitCode = 1
  } finally {
    await Promise.all(all.map((p) => p.stop()))
    rmSync(root, { recursive: true, force: true })
  }
}
