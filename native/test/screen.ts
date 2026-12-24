// Checks that a shared screen reaches only those who watch, and never holds up the sound.
// Usage: node native/test/screen.ts <path to quikk-node>
import { peer, run, until, type Peer } from './peer.ts'

const wait = (ms: number) => new Promise((r) => setTimeout(r, ms))
await run(async () => {
  const relay = peer('r')
  const where = `127.0.0.1:${(await relay.state()).port}`
  const [a, b, c] = [peer('a', 'none'), peer('b', 'none'), peer('c', 'none')]
  await a.call('relay', { value: where })
  await until('a can be met', () => a.call('invite').then(() => true, () => false))
  const { space, seed } = await a.call('create', { name: 'Night Shift' })
  await a.call('post', { space, body: JSON.stringify({ t: 'server', name: 'Night Shift', seed }) })
  const { code } = await a.call('invite', { space })
  await Promise.all([b, c].map((p) => p.call('accept', { code })))
  await until('three people are linked', async () => (await Promise.all([a, b, c].map((p) => p.state()))).every((s) => s.online.length === 2))
  const me = (await a.state()).me
  for (const p of [a, b, c]) await p.call('voice', { space, id: 'lounge' })
  await until('all are in voice', async () => (await b.state()).online.every((o) => o.voice))

  const show = (size: number) => a.plain<{ ready: number; all: number; whole: boolean }>(`show ${size}`)
  await a.plain('share on')
  await b.plain(`watch ${me}`)
  await until('one person watches', async () => (await show(50_000)).all === 1)
  await until('and gets a picture that stands by itself', () => b.pictures.length > 0 && b.pictures[0].first === 1)
  if (b.pictures[0].size !== 50_000 || b.pictures[0].w !== 640) throw new Error('the picture came out wrong')

  // As many pictures as anybody takes, while talking.
  const began = Date.now()
  let bytes = 0
  let skipped = 0
  const before = b.pictures.length
  for (let i = 0; i < 100; i++) {
    void a.speak(`sound ${i}`)
    for (let k = 0; k < 4; k++) (await show(200_000)).ready ? (bytes += 200_000) : skipped++
    await wait(Math.max(0, began + (i + 1) * 20 - Date.now()))
  }
  await until('all sound arrives', () => b.sounds.length === 100 && c.sounds.length === 100)
  const late = (p: Peer) => p.sounds.map((s, i) => s.at - began - i * 20).sort((x, y) => x - y)[90]
  console.log(`    ${(bytes / 1e6).toFixed(0)} MB of pictures in ${((Date.now() - began) / 1000).toFixed(1)} s, ${skipped} skipped. Nine of ten sounds took under ${late(b)} ms next to them, ${late(c)} ms without`)
  if (late(b) > 150) throw new Error('pictures hold up the sound')
  await until('the pictures arrive', () => b.pictures.length > before + 5)
  if (c.pictures.length) throw new Error('somebody got pictures without asking')
  console.log('ok  who does not watch gets nothing')

  // The sound of the computer goes with the screen, and cameras stand by themselves.
  const film = (size: number) => a.plain<{ ready: number; all: number; whole: boolean }>(`pose ${size}`)
  const heard = (p: Peer) => p.sounds.filter((s) => s.what === 'screen').length
  await until('who watches hears the computer', async () => (await a.plain('play music'), heard(b) > 0))
  if (heard(c)) throw new Error('somebody heard the computer without watching')
  await a.plain('film on')
  if ((await film(1000)).all !== 0) throw new Error('a camera was sent to people who did not ask')
  await c.plain('look on')
  await until('who looks sees the camera', async () => (await film(9000), c.pictures.some((p) => p.what === 'camera' && p.size === 9000)))
  if (c.pictures.some((p) => p.what === 'screen') || b.pictures.some((p) => p.what === 'camera')) throw new Error('screen and camera were mixed up')
  if (c.pictures[0].first !== 1) throw new Error('the first picture does not stand by itself')
  await a.plain('film off')
  await until('turning it off ends it', async () => (await film(1000)).all === 0)
  c.pictures.length = 0

  await b.plain('watch -')
  await until('stopping is heard', async () => (await show(1000)).all === 0)
  await c.plain(`watch ${me}`)
  await until('somebody else can watch', async () => (await show(1000), c.pictures.length > 0))
  await c.call('voice', { space, id: 'garage' })
  await until('leaving the channel ends it', async () => (await show(1000)).all === 0)
  await c.call('voice', { space, id: 'lounge' })
  await until('coming back continues it', async () => (await show(1000)).all === 1)
  await a.call('remove', { space, id: (await c.state()).me, value: 'kick' })
  await until('somebody who was kicked sees nothing more', async () => (await show(1000)).all === 0)
  await a.plain('share off')
  const count = c.pictures.length + b.pictures.length
  await show(1000); await wait(200)
  if (c.pictures.length + b.pictures.length !== count) throw new Error('pictures after the end')
  console.log('\nAll screen checks passed.')
})
