// Talks to an app built with -Dtesting=true, which uses the window the way a person would.
import { execFileSync, spawn, type ChildProcess } from 'node:child_process'
import { rmSync } from 'node:fs'

// Never let test people loose on the real relays.
process.env.QUIKK_NO_SEEDS = '1'

export interface Screen { text: string; names: string[]; field: string | null }

export class Window {
  child!: ChildProcess
  readonly name: string
  #waiting: ((v: any) => void)[] = []
  #binary: string
  #env: Record<string, string>
  constructor(name: string, binary: string, env: Record<string, string> = {}) {
    this.name = name
    this.#binary = binary
    this.#env = env
    this.open()
  }
  open() {
    let rest = ''
    this.child = spawn(this.#binary, [], { env: { ...process.env, ...this.#env }, stdio: ['pipe', 'pipe', process.env.VERBOSE ? 'inherit' : 'ignore'] })
    this.child.stdout!.setEncoding('utf8').on('data', (d: string) => {
      const lines = (rest + d).split('\n')
      rest = lines.pop()!
      for (const line of lines) this.#waiting.shift()?.(JSON.parse(line))
    })
  }
  async send<T = unknown>(line: string): Promise<T> {
    const r = await new Promise<any>((done, fail) => {
      const timer = setTimeout(() => fail(new Error(`${this.name} did not answer "${line.slice(0, 80)}"`)), 10_000)
      this.#waiting.push((v) => (clearTimeout(timer), done(v)))
      this.child.stdin!.write(line + '\n')
    })
    if (r.error) throw new Error(`${this.name}: ${r.error}: ${line.slice(0, 80)}`)
    return r
  }
  screen = () => this.send<Screen>('screen')
  sees = async (text: string) => (await this.screen()).text.includes(text)
  has = async (name: string) => (await this.screen()).names.includes(name)
  click = (name: string) => this.send(`click ${name}`)
  /** Moves the mouse over the first thing whose name starts like this. */
  hoverAt = async (part: string) => this.send(`hover ${(await this.screen()).names.find((n) => n.startsWith(part))}`)
  type = (text: string) => this.send(`type ${text}`)
  key = (name: string) => this.send(`key ${name}`)
  async picture(file: string) {
    // The window can be a moment behind the last click.
    for (let i = 0; (await this.send<{ old?: boolean }>(`picture ${file}.bmp`)).old; i++) {
      if (i === 200) throw new Error(`${this.name} stopped drawing`)
      await new Promise((r) => setTimeout(r, 10))
    }
    execFileSync('sips', ['-s', 'format', 'png', `${file}.bmp`, '--out', `${file}.png`], { stdio: 'ignore' })
    rmSync(`${file}.bmp`)
  }
  /** Megabytes, counted the way Activity Monitor does. */
  memory() {
    const out = execFileSync('footprint', [String(this.child.pid)], { encoding: 'utf8' })
    const m = /Footprint: ([\d.]+) (KB|MB)/.exec(out)!
    return Number(m[1]) / (m[2] === 'KB' ? 1024 : 1)
  }
  close = () => new Promise<void>((done) => (this.child.once('exit', () => done()), this.child.kill()))
}

export async function until(what: string, test: () => Promise<boolean>, seconds = 20) {
  const start = Date.now()
  while (!(await test())) {
    if (Date.now() - start > seconds * 1000) throw new Error(`Timed out: ${what}`)
    await new Promise((r) => setTimeout(r, 60))
  }
  console.log(`ok  ${what} (${((Date.now() - start) / 1000).toFixed(1)}s)`)
}
