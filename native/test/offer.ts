// Checks that a computer relays for others only when its owner agrees.
// Usage: node native/test/offer.ts zig-out/bin/quikk-node-test (it counts this computer as "outside")
import { peer, run, until, type Peer } from './peer.ts'

await run(async () => {
  const r = peer('r')
  const where = `127.0.0.1:${(await r.state()).port}`
  const x = peer('x', '0', 'ask')
  const at = `127.0.0.1:${(await x.state()).port}`
  await x.call('relay', { value: where })
  await until('it finds out that it could relay', async () => (await x.state()).relay.reach === 'open')
  const knows = async (p: Peer, a: string) => (await p.call('network')).known.some((k: any) => k.address === a && k.works)
  const s = await x.state()
  if (s.relay.offer !== null || (await knows(r, at))) throw new Error('it relays without being asked')
  console.log('ok  and tells nobody before its owner agrees')

  const a = peer('a', 'none')
  await a.call('relay', { value: at })
  await until('somebody who tries anyway is turned away', async () => (await a.call('network')).known.some((k: any) => k.address === at && !k.works))
  await new Promise((d) => setTimeout(d, 1500))
  if ((await x.state()).tags) throw new Error('it holds tags for a stranger')
  if (await a.call('invite').then(() => true, () => false)) throw new Error('a relies on somebody who never agreed')
  console.log('ok  and does not rely on it')

  await x.call('offer', { value: 'on' })
  await until('once it agrees, others hear of it', () => knows(r, at))
  const [b, c] = [peer('b', 'none'), peer('c', 'none')]
  await b.call('relay', { value: at })
  await until('and use it', async () => (await x.state()).relay.guests > 0 && (await b.call('invite').then(() => true, () => false)))
  await c.call('accept', { code: (await b.call('invite')).code })
  await until('two people meet through it', async () => (await b.state()).online.length === 1 && (await c.state()).online.length === 1)

  await x.call('offer', { value: 'off' })
  await until('it stops when told to', async () => (await x.state()).relay.guests === 0 && (await x.state()).tags === 0)
  await until('and the two meet elsewhere', async () => (await b.state()).online.length === 1 && (await c.state()).online.length === 1, 60)
  await x.stop()
  x.start()
  if ((await x.state()).relay.offer !== false) throw new Error('it forgot the answer')
  console.log('ok  the answer is remembered\n\nAll offer checks passed.')
})
