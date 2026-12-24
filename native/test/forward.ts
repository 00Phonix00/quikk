// Checks that a stolen key does not open old mail that somebody recorded, and that nobody who
// is merely late misses anything.
// Usage: node native/test/forward.ts <path to quikk-node, built with -Dtesting=true>
import { execFileSync } from 'node:child_process'
import { copyFileSync, cpSync, mkdirSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { binary, peer, run, until, type Peer } from './peer.ts'

const check = (what: string, ok: boolean) => {
  if (!ok) throw new Error(`Failed: ${what}`)
  console.log(`ok  ${what}`)
}
/** Whoever is started from now on lives this many days from today. */
const day = (d: number) => (process.env.QUIKK_DAYS_AHEAD = String(d))
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms))

await run(async () => {
  day(0)
  const r = peer('r')
  const [a, b, c] = [peer('a', 'none'), peer('b', 'none'), peer('c', 'none')]
  await a.call('relay', { value: `127.0.0.1:${(await r.state()).port}` })
  const port = r.lastPort
  const settled = async (p: Peer) => (await p.call('network')).links.some((l: any) => l.meets_us)
  await until('a finds a place to be met', () => a.call('invite').then(() => true, () => false))
  const root = dirname(r.dir)
  let copies = 0
  /** What this person's key and files open of everything that was recorded. */
  const opens = (p: Peer, tape: string) => {
    const copy = join(root, `tape-${copies++}`)
    copyFileSync(tape, copy)
    return p.call<{ items: number; read: number }>('steal', { value: copy })
  }

  const { space } = await a.call('create', { name: 'Night Shift' })
  await b.call('accept', { code: (await a.call('invite', { space })).code })
  await a.say(space, 'hello b')
  await until('b joins', () => b.heard('hello b'))
  const [ida, idb] = [(await a.state()).me, (await b.state()).me]
  await a.call('message', { id: idb })
  const direct = (await a.state()).spaces.find((s) => s.peer === idb)!.id
  await a.say(direct, 'psst')
  await until('and they talk in private', () => b.heard('psst'))
  const friend = (await a.call('invite')).code
  const backup = join(root, 'backup.quikk')
  await a.call('backup', { value: backup })
  await b.stop()
  await a.say(space, 'to all')
  await a.say(direct, 'to b')
  await sleep(500)
  await a.stop()
  await c.call('accept', { code: friend })
  await until('c is linked', () => settled(c))
  await c.say((await c.state()).spaces.find((s) => s.peer === ida)!.id, 'c to a')
  await sleep(500)
  await Promise.all([c.stop(), r.stop()])
  const tape = join(root, 'tape')
  copyFileSync(join(r.dir, 'mail.log'), tape)

  // The same thief, too early: this shows that the check below can fail.
  const thief = (name: string, from: Peer) => (cpSync(from.dir, join(root, name), { recursive: true }), peer(name, 'none'))
  const [early, earlyA] = [thief('early-b', b), thief('early-a', a)]
  const [gotB, gotA] = [await opens(early, tape), await opens(earlyA, tape)]
  check(`on the same day a stolen folder opens mail (${gotB.read} and ${gotA.read} of ${gotB.items})`, gotB.read >= 3 && gotA.read >= 4)
  mkdirSync(join(root, 'old'))
  copyFileSync(join(a.dir, 'identity.key'), join(root, 'old', 'identity.key'))
  execFileSync(binary, ['restore', join(root, 'old'), backup])
  const old = peer('old', 'none')
  check('a backup file and its key open none of it', (await opens(old, tape)).read === 0 && (await old.state()).spaces.some((s) => s.id === space))
  await Promise.all([early.stop(), earlyA.stop(), old.stop()])

  day(25)
  r.start(port)
  b.start()
  await until('b reads what waited for 25 days', () => b.heard('to all') && b.heard('to b'))
  await b.stop()
  a.start()
  await until('so does a, from somebody new', () => a.heard('c to a'))
  await Promise.all([a.stop(), r.stop()])

  day(40)
  a.start()
  b.start()
  for (const p of [a, b]) {
    const got = await opens(p, tape)
    check(`after 40 days ${p.name}'s key and files open nothing (${got.read} of ${got.items})`, got.items === gotB.items && got.read === 0)
  }
  const kept = (await b.call('boot')).events.map((e: any) => JSON.parse(e.body).text)
  check('b still has the messages', ['to all', 'to b', 'psst'].every((x) => kept.includes(x)))
  r.start(port)
  await until('both are back', async () => (await settled(a)) && (await settled(b)))
  await b.stop()
  await a.say(space, 'later, to all')
  await a.say(direct, 'later, to b')
  await sleep(500)
  await a.stop()
  b.start()
  await until('mail still works after 40 days', () => b.heard('later, to all') && b.heard('later, to b'))

  // The owner of the server starts over from the backup. It has none of the changing keys.
  execFileSync(binary, ['restore', a.dir, backup])
  a.events = []
  a.start()
  await until('a is back from the backup', () => a.heard('later, to b'))
  await a.stop()
  await b.say(space, 'welcome back')
  await b.say(direct, 'really')
  await sleep(500)
  await b.stop()
  a.start()
  await until('a gets mail again', () => a.heard('welcome back') && a.heard('really'))
  await a.say(space, 'thanks')
  await a.say(direct, 'yes')
  await sleep(500)
  await a.stop()
  b.start()
  await until('and b does too', () => b.heard('thanks') && b.heard('yes'))
  console.log('\nAll forward checks passed.')
})
