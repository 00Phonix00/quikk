// Checks that nothing readable is left on the disk, and that files from older versions move
// over without losing anything. Usage: node native/test/disk.ts <path to quikk-node>
import { execFileSync } from 'node:child_process'
import { appendFileSync, existsSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { binary, peer, run, until } from './peer.ts'

const check = (what: string, ok: boolean) => {
  if (!ok) throw new Error(`Failed: ${what}`)
  console.log(`ok  ${what}`)
}
await run(async () => {
  const [a, b] = [peer('a'), peer('b')]
  const file = (name: string) => join(a.dir, name)
  const secrets = ['Night Shift', 'the cake is', 'say nothing', (await b.state()).me]
  // A file can be replaced while we look.
  const content = (f: string) => { try { return readFileSync(file(f)) } catch { return Buffer.alloc(0) } }
  const readable = () => readdirSync(a.dir).filter((f) => f !== 'identity.key').filter((f) => secrets.some((s) => content(f).includes(s)))

  const { space } = await a.call('create', { name: 'Night Shift' })
  await b.call('accept', { code: (await a.call('invite', { space })).code })
  await a.say(space, 'the cake is for Ben')
  await b.say(space, 'say nothing')
  await until('they talk', () => a.heard('say nothing') && b.heard('the cake is for Ben'))
  await a.stop()
  check('nothing readable is on the disk', existsSync(file('events.sealed')) && existsSync(file('state.sealed')) && readable().length === 0)

  // The way version 0.0 kept them.
  const [state, ...events] = execFileSync(binary, ['show', a.dir], { encoding: 'utf8' }).trim().split('\n')
  check('its owner can still look', JSON.parse(state!).spaces[0].name === 'Night Shift' && events.length >= 2)
  const old = () => {
    writeFileSync(file('state.json'), state!)
    writeFileSync(file('events.jsonl'), events.join('\n') + '\n{"cut sho')
  }
  rmSync(file('state.sealed')); rmSync(file('events.sealed'))
  old()
  check('the old files were readable', readable().length === 2)
  a.start()
  const after = await a.call('boot')
  check('old files are taken over whole', after.state.spaces[0].name === 'Night Shift' && events.every((e) => after.events.some((x: { id: string }) => x.id === JSON.parse(e).id)))
  check('and are gone', !existsSync(file('state.json')) && !existsSync(file('events.jsonl')) && readable().length === 0)
  await a.stop()

  // Interrupted halfway: some lines had moved, and the last one was cut.
  const lines = readFileSync(file('events.sealed'), 'utf8').split('\n').filter(Boolean)
  rmSync(file('state.sealed'))
  writeFileSync(file('events.sealed'), `\n${lines[0]}\n${lines[1]!.slice(0, 50)}`)
  old()
  a.start()
  const again = await a.call('boot')
  check('an interrupted move is finished', again.events.length === after.events.length && !existsSync(file('events.jsonl')) && readable().length === 0)
  await a.stop()

  // Damage is not mistaken for a new start.
  const whole = readFileSync(file('state.sealed'), 'utf8')
  writeFileSync(file('state.sealed'), 'A' + whole.slice(1, -1) + 'A')
  let refused = false
  try { execFileSync(binary, [a.dir, 'none'], { input: 'state {}\n', stdio: 'pipe', timeout: 5000 }) } catch (e) { refused = (e as { status: number | null }).status !== null }
  check('damaged files are left alone', refused && readFileSync(file('state.sealed'), 'utf8') !== whole)
  writeFileSync(file('state.sealed'), whole)
  appendFileSync(file('events.sealed'), 'junk')
  a.start()
  check('and work once they are repaired', (await a.call('boot')).events.length === after.events.length)
  await a.say(space, 'back again')
  await a.stop(); a.start()
  check('what is said after a damaged line stays', (await a.call('boot')).events.some((e: { body: string }) => e.body.includes('back again')))
})
