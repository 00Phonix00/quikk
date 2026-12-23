// Records everything a relay passes on, and checks that it holds neither messages nor sound.
// Usage: node native/test/sealed.ts zig-out/bin/quikk-node-test
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { peer, run, until } from './peer.ts'

const dir = mkdtempSync(join(tmpdir(), 'quikk-spy-'))
process.env.QUIKK_SPY = join(dir, 'seen')
const seen = () => (existsSync(process.env.QUIKK_SPY!) ? readFileSync(process.env.QUIKK_SPY!) : Buffer.alloc(0))

await run(async () => {
  const r = peer('r')
  const where = `127.0.0.1:${(await r.state()).port}`
  const [a, b] = [peer('a', 'none'), peer('b', 'none')]
  await a.call('relay', { value: where })
  await until('a can be met', () => a.call('invite').then(() => true, () => false))
  const { space } = await a.call('create', { name: 'Secret Club' })
  await b.call('accept', { code: (await a.call('invite', { space })).code })
  await until('they are linked', async () => (await a.state()).online.length === 1)
  for (const p of [a, b]) await p.call('voice', { space, id: 'lounge' })
  await until('both are in voice', async () => !!(await a.state()).online[0].voice)
  const before = seen().length
  await a.say(space, 'a very recognisable sentence')
  for (let i = 0; i < 50; i++) await a.speak(`recognisable sound ${i}`)
  await until('b gets all of it', () => b.heard('a very recognisable sentence') && b.sounds.length === 50)

  const all = seen()
  if (all.length - before < 50 * 160) throw new Error(`only ${all.length - before} bytes were recorded, so this proves nothing`)
  console.log(`ok  the relay passed on ${all.length - before} bytes of it`)
  for (const text of ['recognisable', 'Secret Club', 'lounge', 'voice', (await a.state()).me, (await b.state()).me])
    if (all.includes(text) || all.includes(Buffer.from(text, 'hex').toString('latin1') || '\0none', 'latin1')) throw new Error(`a relay can see "${text}"`)
  console.log('ok  and none of it can be read there\n\nAll sealed checks passed.')
})
rmSync(dir, { recursive: true, force: true })
