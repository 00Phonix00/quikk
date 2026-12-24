// Checks that sound reaches everybody in the same voice channel, and nobody else.
// Usage: node native/test/voice.ts <path to quikk-node>
import { peer, run, until, type Peer } from './peer.ts'

await run(async () => {
  const [r1, r2] = [peer('r1'), peer('r2')]
  const where = `127.0.0.1:${(await r1.state()).port}`
  await r2.call('relay', { value: where })
  const [a, b, c] = [peer('a', 'none'), peer('b', 'none'), peer('c', 'none')]
  await a.call('relay', { value: where })
  await until('a can be met', () => a.call('invite').then(() => true, () => false))
  const { space } = await a.call('create', { name: 'Night Shift' })
  const { code } = await a.call('invite', { space })
  await Promise.all([b, c].map((p) => p.call('accept', { code })))
  await until('three people are linked', async () => (await Promise.all([a, b, c].map((p) => p.state()))).every((s) => s.online.length === 2))

  const places = async (p: Peer) => (await p.state()).online.map((o) => o.voice?.channel ?? '-').sort().join()
  await a.call('voice', { space, id: 'lounge' })
  await b.call('voice', { space, id: 'lounge' })
  await c.call('voice', { space, id: 'garage' })
  await until('everybody sees who is where', async () => (await places(a)) === 'garage,lounge' && (await places(c)) === 'lounge,lounge')

  const began = Date.now()
  for (let i = 0; i < 50; i++) {
    void a.speak(`sound ${i}`)
    await new Promise((r) => setTimeout(r, 20))
  }
  await until('all of it arrives, in order', () => b.sounds.length === 50 && b.sounds.every((s, i) => s.data === `sound ${i}`))
  const late = b.sounds.map((s, i) => s.at - began - i * 20).sort((x, y) => x - y)
  console.log(`    typical delay through two relays on one computer: ${late[25]} ms`)
  if (c.sounds.length || a.sounds.length) throw new Error('sound went to the wrong channel')
  console.log('ok  another channel hears nothing')

  // Silence travels like sound does, but nobody takes it for some.
  for (let i = 0; i < 20; i++) await a.plain('speak')
  await a.speak('after silence')
  await until('silence is not heard', () => b.sounds.length === 51 && b.sounds[50]!.data === 'after silence')
  if ((await b.state()).online.length !== 2) throw new Error('silence broke a link')

  await b.call('voice', {})
  await until('leaving shows', async () => (await places(a)) === '-,garage')
  void a.speak('to nobody')
  await c.call('voice', { space, id: 'lounge' })
  await until('moving shows', async () => (await places(a)) === '-,lounge')
  void a.speak('to c')
  await until('and is enough to hear', () => c.sounds.some((s) => s.data === 'to c'))
  if (b.sounds.length !== 51 || c.sounds.length !== 1) throw new Error('somebody heard too much')
  console.log('\nAll voice checks passed.')
})
