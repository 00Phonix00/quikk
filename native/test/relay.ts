// Checks that people nobody can call still reach each other with nothing set up, and that
// the relays between them learn nothing. Usage: node native/test/relay.ts <path to quikk-node>
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { agree, peer, run, until, type Peer } from './peer.ts'

await run(async () => {
  const relay = peer('relay')
  const [a, b, c] = [peer('a', 'none'), peer('b', 'none'), peer('c', 'none')]
  const [ida, idb, idc] = await Promise.all([a, b, c].map(async (p) => (await p.state()).me))
  const address = `127.0.0.1:${(await relay.state()).port}`
  const sees = async (p: Peer, id: string) => (await p.state()).online.some((o) => o.id === id)

  // Only the first person needs to know a relay. A real install has them built in.
  await a.call('relay', { value: address })
  await until('a finds the relay', async () => (await a.state()).relays === 1)
  const { space } = await a.call('create', { name: 'Night Shift' })
  await a.say(space, 'said before anybody came')
  const { code } = await a.call('invite', { space })
  await b.call('accept', { code })
  await until('an invite code alone connects two people nobody can call', () => b.heard('said before anybody came'))
  await c.call('accept', { code })
  await until('and a third', () => c.heard('said before anybody came'))
  await until('people who never swapped codes find each other', async () => (await sees(b, idc!)) && (await sees(c, idb!)))
  await until('everybody shares one chain, the relay included', async () => (await agree(relay, a, b, c)) && (await a.state()).chain.enrolled >= 4)

  await b.call('message', { id: idc })
  const direct = (await b.state()).spaces.find((s) => s.peer === idc)!.id
  await b.say(direct, 'only for c')
  await until('a direct message goes through', () => c.heard('only for c'))

  await a.stop()
  await until('the others notice that a left', async () => !(await sees(b, ida!)))
  const long = 'x'.repeat(15_000)
  for (let i = 0; i < 300; i++) await b.say(space, `${i} ${long}`)
  await until('members carry on without the inviter', () => c.heard(`299 ${long}`))
  a.start()
  await until('a catches up on 4.5 MB through the relay', () => a.heard(`0 ${long}`) && a.heard(`299 ${long}`))

  // A second relay shows up. Nobody is told about it by hand.
  const second = peer('second')
  await second.call('relay', { value: address })
  await until('everybody hears about a second relay', async () => (await Promise.all([a, b, c].map((p) => p.state()))).every((s) => s.relays >= 2))

  for (const r of [relay, second]) {
    const s = await r.state()
    if (s.online.length || s.spaces.length || r.events.length || s.links) throw new Error('a relay knows who is behind it')
    const saved = ['state.json', 'events.jsonl'].map((f) => { try { return readFileSync(join(r.dir, f), 'utf8') } catch { return '' } }).join()
    if ([ida, idb, idc, 'Night Shift', 'only for c', space].some((x) => saved.includes(x!))) throw new Error('a relay stored something private')
  }
  console.log('ok  relays know no names, servers or messages')

  await relay.stop()
  await a.say(space, 'the first relay is gone')
  await until('talk moves to the second relay by itself', () => b.heard('the first relay is gone') && c.heard('the first relay is gone'), 40)

  // Somebody who can be called relays for the people they know, without a separate relay.
  await second.stop()
  const [open, d, e] = [peer('open'), peer('d', 'none'), peer('e', 'none')]
  const own = (await open.call('create', { name: 'Porch' })).space
  const invite = (await open.call('invite', { space: own })).code
  await Promise.all([d, e].map((p) => p.call('accept', { code: invite })))
  const [idd, ide] = await Promise.all([d, e].map(async (p) => (await p.state()).me))
  await until('one reachable person is enough for their friends to meet', async () => (await sees(d, ide!)) && (await sees(e, idd!)))
  console.log('\nAll relay checks passed.')
})
