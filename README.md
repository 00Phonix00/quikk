# Quikk

Chat with servers, channels and direct messages, and no company in the middle. Messages go
between the people in the conversation, encrypted.

## Run it

Needs macOS on Apple silicon and Zig 0.17.

```bash
zig build run
```

`pnpm dev` starts a browser demo of the same design with made-up people. It connects to nobody.

## Names

A name looks like `Ana#0427`. The number comes from your key, so nobody hands it out and two people
can both be Ana. It really has twelve digits, such as `0427-8153-2960`, and the app shows more of them
when two people you know would look the same. Working out a number is slow on purpose, so that nobody
can cheaply search for a key with somebody else's.

## Connecting

Friends never see your IP address, because everything goes through relays. Your app connects to one
relay, and through that one to the relays where friends meet you. The first sees your address but
not who you talk to. The others see codes that change, but not your address. None of them can read
messages or hear calls.

Relays also hold sealed messages for people who are offline, for up to 30 days. What opens them
changes every day, and Quikk forgets it after about a month. So somebody who recorded those messages
and steals your key later cannot open the old ones.

Fresh installs start with the relays listed in `native/core/seeds.txt` when the app was built, and
learn about others by themselves. You can also add one in Settings, under Relays. Without any relay, people can still choose "Shown to friends" in
Settings, under Privacy, and connect directly, which shows friends their address.

## Relays

If others can reach your computer, the app asks whether it may be a relay and says what that costs.
It relays for nobody until you agree, and you can change your mind in Settings.

A server can run nothing but a relay. Build one file and copy it over (`aarch64-linux-musl` for ARM):

```bash
zig build -Dtarget=x86_64-linux-musl
```

Then start it there, and let TCP port 47110 through the firewall:

```bash
./quikk --headless
```

To keep it running, use the service in `tools/quikk-relay.service`.

It says whether others can reach it, once it knows another relay (`--relay host:port`). `--help`
lists the other options. A call between two people uses about 100 MB an hour, and waiting messages
take up to 4 GB of disk space, or what `--storage` says.

## Where things are

| Folder | What it holds |
| --- | --- |
| `native/core` | Keys, names, encryption, connections and relays |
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

To test the desktop interface with two copies of the app, which stay invisible, build with
`zig build install node -Dtesting=true` and run `node native/test/app.ts`.

## Your key, and getting it back

Your account is a key that is made on your computer. It is kept in the keychain (macOS), the keyring
(Linux) or encrypted for your account (Windows), and everything Quikk saves is encrypted with it.

Settings, Recovery shows the key as 24 words. They are the only way back when the computer is gone.
The same page saves a backup file with your friends, servers and messages, which only those words
open. On a new computer, choose "Restore an account" when Quikk starts.

macOS asks once after each update whether Quikk may use its key, because the app is not signed with a
developer account. Choose "Always Allow".

## Limits

- Experimental. Nobody else has reviewed the encryption.
- Two people with the same name and number are very unlikely, not impossible. Friends are always told
  apart by their keys.
- While you know only one relay, it sees both your address and the codes friends use to find you.
  Relays that work together, or somebody who watches a lot of the network, could also connect the two.
- Relays see when data flows and roughly how much, though not what it is.
- A relay gives up on a message after 30 days, or sooner when its storage is full.
- The windows on Linux and Windows are new, and nobody has used them yet.
- A server invite cannot be taken back. Whoever has one can also read what waits at relays for that
  server, so treat it like a key.
- Somebody who has your key can connect as you, and friends' apps then send them your conversations.
- A first message to somebody who is away is protected less well until you have both been online at
  the same time.
- After restoring an account, messages that were waiting for you arrive once you and somebody from
  that conversation are online together.
- Without a keychain, as on most servers, the key is in a file next to the messages it encrypts.
- While Quikk runs, programs you run yourself may be able to read its memory, and so the key.
- Files from versions before the encryption are deleted, but a disk or an old backup of it can still
  hold copies.
- An account works on one computer at a time.
