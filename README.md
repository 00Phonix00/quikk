# Quikk

Chat with servers, channels and direct messages, and no company in the middle. Messages go
between the people in the conversation, encrypted. A small public chain certifies names.

## Run it

Needs macOS on Apple silicon and Zig 0.17.

```bash
pnpm app
```

`pnpm dev` starts a browser demo of the same design with made-up people. It connects to nobody.

## Names

A name looks like `Ana#0427`. The number comes from your key, so two people can both be Ana.
Certifying writes the name to the chain. The certificate shows that it belongs to somebody who
is enrolled, but not to whom.

## Connecting

There is nothing to set up. Nodes that can be reached relay for the ones that cannot, and nodes
tell each other about relays. An invite code also carries the relays its sender knows. A relay
passes on sealed traffic, and sees neither names nor messages.

Somebody has to be reachable, though. To run a relay, on a computer with a public address:

```bash
zig build node
```

That builds it for this Mac. For a Linux server, build one file and copy it over
(`aarch64-linux-musl` for ARM):

```bash
zig build node -Dtarget=x86_64-linux-musl
```

Then start it, and let port 47110 through the firewall:

```bash
zig-out/bin/quikk-node ~/quikk-relay 47110
```

List its address in `native/core/seeds.txt` before building the app, and fresh installs find it
by themselves.

## Where things are

| Folder | What it holds |
| --- | --- |
| `native/core` | Keys, encryption, the chain, connections and relays |
| `native/husk` | The window, drawing, text and input, with no web view |
| `native/app` | The desktop interface |
| `native/test` | Tests that run several real nodes or windows |
| `src` | The browser demo, in Svelte |

## Tests

```bash
pnpm test
```

```bash
pnpm test:native
```

To test the desktop interface with two windows, build with `zig build -Dtesting=true` and run
`node native/test/app.ts`.

## Limits

- Experimental. Nobody else has reviewed the encryption or the chain.
- While few people use it, somebody with a lot of computing power could rewrite the chain. They
  still could not take over a key.
- People you talk to directly can see your IP address. A relay sees the addresses of the people it
  connects, and when they talk.
- A direct message arrives once both people are online at the same time.
- Voice channels have no sound yet.
- A server invite cannot be taken back.
- The key file is not encrypted. Only your macOS account can read it.
