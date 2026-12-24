// Checks that everybody gets through to a node they know two addresses of, and call at both at once.
// Usage: node native/test/twice.ts <path to quikk-node>
import { networkInterfaces } from 'node:os'
import { peer, run, until } from './peer.ts'

const other = Object.values(networkInterfaces()).flat().find((x) => x!.family === 'IPv4' && !x!.internal)?.address
if (!other) {
  console.log('skipped: this computer has one address only')
  process.exit(0)
}
await run(async () => {
  const host = peer('host')
  const { port } = await host.state()
  for (let round = 0; round < 3; round++) {
    const callers = Array.from({ length: 40 }, (_, i) => peer(`${round}-${i}`, 'none'))
    await Promise.all(callers.map(async (p) => {
      await p.state()
      await Promise.all([`127.0.0.1:${port}`, `${other}:${port}`].map((value) => p.call('relay', { value })))
    }))
    // Both calls are over by then, and nobody may have to wait for another try.
    await new Promise((r) => setTimeout(r, 5000))
    const alone = (await Promise.all(callers.map((p) => p.state()))).filter((s) => s.relays === 0).length
    if (alone) throw new Error(`${alone} of ${callers.length} were left without a link`)
    console.log(`ok  everybody gets through (${round + 1})`)
    await Promise.all(callers.map((p) => p.stop()))
  }
  await until('and leaves nothing behind', async () => (await host.call('network')).links.length === 0)
})
