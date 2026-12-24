// Checks that messages reach people who were away, with nobody else online but relays.
// Usage: node native/test/mail.ts <path to quikk-node>
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { peer, run, until } from './peer.ts'

await run(async () => {
  // Somebody who quits in the same instant they write only sends it the next time.
  const sent = () => new Promise((r) => setTimeout(r, 700))
  const [r1, r2] = [peer('r1'), peer('r2')]
  const at = async (p: typeof r1) => `127.0.0.1:${(await p.state()).port}`
  await r2.call('relay', { value: await at(r1) })
  const [a, b, c] = [peer('a', 'none'), peer('b', 'none'), peer('c', 'none')]
  await a.call('relay', { value: await at(r1) })
  await until('a finds a place to be met', () => a.call('invite').then(() => true, () => false))
  const settled = async (p: typeof a) => (await p.call('network')).links.some((l: any) => l.meets_us)

  const { space } = await a.call('create', { name: 'Night Shift' })
  const { code } = await a.call('invite', { space })
  await a.say(space, 'written before anybody joined')
  await sent()
  await a.stop()
  await b.call('accept', { code })
  await until('a newcomer reads what was said while the inviter is away', () => b.heard('written before anybody joined'))
  await b.say(space, 'b was here')
  await sent()
  await b.stop()
  a.start()
  await until('the inviter gets the answer after coming back alone', () => a.heard('b was here'))
  await a.stop()

  // Direct messages, first to somebody only known from the server.
  b.start()
  await until('b is back', () => settled(b))
  const ida = JSON.parse(JSON.stringify(b.events.find((e) => JSON.parse(e.body).text === 'written before anybody joined')!)).author
  await b.call('message', { id: ida })
  const direct = (await b.state()).spaces.find((s) => s.peer === ida)!.id
  await b.say(direct, 'just for a')
  await sent()
  await b.stop()
  a.start()
  await until('a first direct message arrives with its writer gone', () => a.heard('just for a'))
  if ((await a.state()).online.length) throw new Error('somebody was online after all')

  // A friend code used while its owner is away.
  const friend = (await a.call('invite')).code
  await a.stop()
  await c.call('accept', { code: friend })
  await until('c is linked', () => settled(c))
  const toA = (await c.state()).spaces.find((s) => s.peer === ida)!.id
  for (let i = 0; i < 150; i++) await c.say(toA, `${i} hello`)
  await sent()
  await c.stop()
  a.start()
  await until('a new friend and 150 messages were waiting', () => a.heard('0 hello') && a.heard('149 hello'))
  const texts = a.events.map((e) => e.id)
  if (new Set(texts).size !== texts.length) throw new Error('something arrived twice')

  // Written with no connection at all, delivered later.
  await a.stop()
  await Promise.all([r1.stop(), r2.stop()])
  const [port1, port2] = [r1, r2].map((r) => r.lastPort)
  a.start()
  await a.say(space, 'written offline')
  r1.start(port1)
  r2.start(port2)
  await until('relays keep mail across a restart, and a finds them again', () => settled(a), 40)
  await new Promise((r) => setTimeout(r, 500))
  await a.stop()
  b.start()
  await until('a message written without any connection arrives', () => b.heard('written offline'), 40)

  for (const r of [r1, r2]) {
    const kept = readFileSync(join(r.dir, 'mail.log'))
    if (!kept.length) throw new Error('a relay kept nothing')
    if ([ida, 'just for a', 'b was here', 'Night Shift', '149 hello'].some((x) => kept.includes(x)) || kept.includes(Buffer.from(ida, 'hex'))) throw new Error('a relay can read the mail')
  }
  console.log('ok  what relays keep says nothing')
  console.log('\nAll mail checks passed.')
})
