# Quikk

Chat with servers, channels and direct messages, and no company in the middle. Messages go
between the people in the conversation, encrypted.

## Get it

The [latest release](https://github.com/00Phonix00/quikk/releases/latest) has it for macOS 13 and
newer, Windows and Linux, each for ARM and Intel or AMD. It is not signed with a developer account,
so each system asks once:

- **macOS**: move Quikk to Applications and open it. Then go to System Settings, Privacy & Security,
  and choose "Open Anyway".
- **Windows**: choose "More info", then "Run anyway".
- **Linux**: `chmod +x Quikk-linux-*.AppImage`, then open it.

## Build it

Needs Zig 0.17. On macOS this builds the app and opens it:

```bash
zig build run
```

Elsewhere, `zig build` puts the program in `zig-out/bin`.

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

## Pictures and files

Paste them, drop them on the window, or choose them with the paper clip, up to 25 MB each. They wait
on your computer until somebody from the conversation is online, and then go straight through the
relays, which never keep them. Whoever has one passes it on to the others. Pictures are made smaller
and lose what the camera wrote into them, such as the place, unless you choose "Send as file".

## Calls

A voice channel can also show cameras and screens. Only people who look get the pictures. A shared
screen brings the sound of the computer along, without the call itself. On Windows that needs a
version from 2020 or newer, and on macOS 14 or newer. Click a person to change how loud they are.
Settings, Sounds has the microphone, the speakers and a key to hold while you talk. On Linux with
Wayland, that key only works while Quikk is in front.

## Servers

Whoever makes a server owns it. Right-click a person to kick or ban them, and a channel to rename it,
delete it, or set a cooldown, which is how long everybody else waits between two messages. Everybody's
app checks who signed such a change, and leaves out messages that came too fast.

## Updates

Quikk can install new versions by itself. That is off until you turn it on, when it asks at the start
or in Settings, under Updates. It then asks GitHub once when it starts. Word of a new version also
spreads from app to app and through relays, so it does not have to keep asking.

A version is only installed if `release.txt` lists it, signed with a key that is not on GitHub. So
nobody who gets into the GitHub account, or runs a relay, can hand out a version of their own.

To make a release, set the version in `build.zig.zon` and push a tag such as `v0.3.1`. When GitHub has
built it, sign it on the computer with the key, then commit and push `release.txt`:

```bash
node tools/release.ts sign v0.3.1
```

## Relays

If others can reach your computer, the app asks whether it may be a relay and says what that costs.
It relays for nobody until you agree, and you can change your mind in Settings.

### Run one on a server

The more there are, the better: each makes it harder to see who talks to whom, and Quikk keeps working
when one goes away. The smallest Linux server will do. Let TCP port 47110 through its firewall, then
get the program (`aarch64` instead of `x86_64` for ARM):

```bash
sudo curl -fLo /usr/local/bin/quikk https://github.com/00Phonix00/quikk/releases/latest/download/quikk-relay-linux-x86_64
```

```bash
sudo chmod +x /usr/local/bin/quikk
```

Then the service, which starts it now and whenever the server starts, and keeps it up to date:

```bash
sudo curl -fLo /etc/systemd/system/quikk-relay.service https://raw.githubusercontent.com/00Phonix00/quikk/main/tools/quikk-relay.service
```

```bash
sudo systemctl enable --now quikk-relay
```

`journalctl -u quikk-relay` says whether others can reach it. It finds the other relays by itself, and
they tell everybody about it. To have fresh installs start with it too, add its address to
`native/core/seeds.txt` in a pull request.

Without `--update` in the service it only changes when you replace it. `quikk --help` lists the other
options. A call between two people uses about 100 MB an hour, a
camera up to 200 MB and a shared screen up to 1 GB for each person who watches, and waiting messages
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

Settings, Recovery shows the key as 24 words, after you type "quikk" and your computer has asked for
its password. They are the only way back when the computer is gone.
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
- Relays, and whoever watches the network, see when data flows and how much, though not what it is.
  That shows that a call is going on, and for how long. Voices are sent at a steady rate, the same
  whether somebody talks or not, but only between apps from version 0.3.1. Cameras, screens and the
  sound of a screen are not steady: they show when something moves, scrolls or plays.
- A relay gives up on a message after 30 days, or sooner when its storage is full.
- The windows on Linux and Windows are new, and nobody has used them yet.
- A cooldown goes by the times that people sign. Somebody with a changed app could make those up, so
  ban whoever does.
- A picture or file only arrives while somebody who has it is online.
- Deleted channels and messages disappear from the app, but a changed one could still show them.
- A message you write just before closing Quikk may only leave the next time you open it.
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

## Licence and credits

[PolyForm Noncommercial 1.0.0](LICENSE.md): use it, change it and share it, but not to make money.
Beyond that, anyone may use the app for work and host relays, companies included. Only selling it, or
charging for access, is not allowed.

- Sounds: a real marimba from the [Versilian Studios Chamber Orchestra](https://github.com/sgossner/VSCO-2-CE),
  Community Edition (CC0)
- Letters: Bricolage Grotesque and Hanken Grotesk (SIL Open Font License, in `native/husk/fonts`)
- Icons: [Lucide](https://lucide.dev) (ISC)
- Recovery words: the English list of BIP 39
