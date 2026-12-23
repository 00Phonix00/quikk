import type { Channel, Message, Reaction, Snapshot, User } from './types'

export const ME = 'me'

const text = (id: string, name: string, topic?: string): Channel => ({ id, name, kind: 'text', topic })
const voice = (id: string, name: string): Channel => ({ id, name, kind: 'voice' })

const people: User[] = [
  { id: ME, name: 'You', tag: '0427', presence: 'online', bio: 'New around here.' },
  { id: 'juno', name: 'Juno', tag: '4821', presence: 'online', activity: 'Patching a new voice', bio: 'Runs the Thursday jam. Owns too many cables.' },
  { id: 'teo', name: 'Teo', tag: '0093', presence: 'busy', activity: 'Mixing, back at nine', bio: 'Tape loops and long reverbs.' },
  { id: 'mirei', name: 'Mirei', tag: '7316', presence: 'online', activity: 'Drawing tiles', bio: 'Pixel artist. Ask me about dithering.' },
  { id: 'osk', name: 'Oskar', tag: '2250', presence: 'idle', bio: 'Trail maps, weather nerd.' },
  { id: 'fenn', name: 'Fenn', tag: '6604', presence: 'online', activity: 'Chasing a physics bug', bio: 'Writes small engines for small games.' },
  { id: 'saoirse', name: 'Saoirse', tag: '1978', presence: 'offline', bio: 'Carries the good snacks.' },
  { id: 'dev', name: 'Devika', tag: '3382', presence: 'online', activity: 'Reading datasheets', bio: 'Solders first, reads the manual second.' },
  { id: 'bram', name: 'Bram', tag: '9145', presence: 'offline', bio: 'Sound design and field recordings.' },
]

export function seed(now = Date.now()): Snapshot {
  let n = 0
  const m = (
    minutesAgo: number,
    authorId: string,
    body: string,
    extra: { id?: string; replyTo?: string; pinned?: boolean; reactions?: Reaction[] } = {},
  ): Message => ({ id: `s${n++}`, authorId, text: body, at: now - minutesAgo * 60_000, reactions: [], ...extra })
  const DAY = 1440

  return {
    users: Object.fromEntries(people.map((p) => [p.id, p])),
    friends: ['juno', 'mirei', 'fenn', 'osk', 'saoirse', 'dev'],
    dms: ['mirei', 'juno', 'osk'],
    theme: 'dark',
    voiceMembers: { 'jam-room': ['juno', 'dev'], 'co-work': ['fenn'] },
    servers: [
      {
        id: 'nightshift',
        name: 'Night Shift Synths',
        short: 'NS',
        categories: [
          { id: 'ns-front', name: 'Front desk', channels: [text('ns-news', 'announcements', 'Jam dates and house news'), text('ns-hello', 'introductions', 'Say hi and tell us what you play')] },
          { id: 'ns-studio', name: 'Studio', channels: [text('ns-patch', 'patch-notes', 'Share a patch, say what each cable does'), text('ns-gear', 'gear-talk', 'Repairs, mods and regrettable purchases'), text('ns-loops', 'loops-and-drafts', 'Unfinished is welcome')] },
          { id: 'ns-voice', name: 'Voice', channels: [voice('jam-room', 'Jam room'), voice('listening', 'Listening corner')] },
        ],
        roles: [
          { name: 'Hosts', members: ['juno', 'teo'] },
          { name: 'Solder club', members: ['dev'] },
          { name: 'Members', members: [ME, 'mirei', 'bram'] },
        ],
      },
      {
        id: 'kiln',
        name: 'Pixel Kiln',
        short: 'PK',
        categories: [
          { id: 'pk-main', name: 'Workshop', channels: [text('pk-general', 'general', 'Small games, made slowly'), text('pk-art', 'sprites', 'Post work in progress, ask for notes'), text('pk-code', 'code-help', 'Bring the error message')] },
          { id: 'pk-voice', name: 'Voice', channels: [voice('co-work', 'Co-working')] },
        ],
        roles: [
          { name: 'Keepers', members: ['mirei'] },
          { name: 'Makers', members: ['fenn', 'dev'] },
          { name: 'Members', members: [ME, 'juno', 'saoirse'] },
        ],
      },
      {
        id: 'ridge',
        name: 'Ridgeline Walkers',
        short: 'RW',
        categories: [
          { id: 'rw-main', name: 'Trailhead', channels: [text('rw-plans', 'weekend-plans', 'Where, when, and who has a car'), text('rw-photos', 'trail-reports', 'Conditions, closures and views')] },
          { id: 'rw-voice', name: 'Voice', channels: [voice('rw-call', 'Planning call')] },
        ],
        roles: [
          { name: 'Guides', members: ['osk'] },
          { name: 'Members', members: [ME, 'saoirse', 'bram', 'teo'] },
        ],
      },
    ],
    messages: {
      'ns-news': [m(DAY * 3, 'juno', '**Thursday jam is on.** Doors at 19:00, first patch at 19:30. Bring headphones, we have a spare mixer.', { pinned: true, reactions: [{ emoji: '🎛️', users: ['dev', 'teo', 'bram'] }] })],
      'ns-hello': [m(DAY * 2, 'bram', 'Hi all, Bram here. I mostly record rain and doors.'), m(DAY * 2 - 4, 'teo', 'Doors are underrated. Welcome!')],
      'ns-patch': [
        m(DAY + 95, 'teo', "Tonight's loop: two detuned saws into a low-pass, with a very slow LFO on the cutoff. It breathes about once every nine seconds."),
        m(DAY + 93, 'teo', 'Settings if anyone wants to try it:\n```\nosc A   saw   -7 cents\nosc B   saw   +6 cents\nLFO     0.11 Hz to cutoff, 30%\nreverb  8 s, 40% wet\n```', { id: 'teo-patch', pinned: true, reactions: [{ emoji: '🌊', users: ['juno', 'mirei', 'bram'] }] }),
        m(DAY + 80, 'bram', 'Ran a creaky gate through this. *Very* haunted boat.'),
        m(58, 'dev', 'I swapped the LFO for a random source and now it sounds like it is thinking.', { replyTo: 'teo-patch' }),
        m(56, 'dev', 'Will post the schematic once I redraw it. The current one is on a napkin.', { reactions: [{ emoji: '😂', users: ['juno', 'teo'] }] }),
        m(31, 'juno', 'Napkin schematics are fully supported here.'),
        m(12, 'juno', '@You#0427 welcome in! What are you playing with at the moment? Hardware, software, kitchen utensils?', { reactions: [{ emoji: '👋', users: ['dev', 'mirei'] }] }),
      ],
      'ns-gear': [m(300, 'dev', 'Anyone have a spare 100k slider? Mine now only does *quiet* and *extremely loud*.'), m(288, 'juno', 'Drawer three at the studio. Take two.')],
      'ns-loops': [],
      'pk-general': [
        m(DAY + 40, 'mirei', 'Theme for this month: **one room, one button**.', { pinned: true, reactions: [{ emoji: '🔥', users: ['fenn', 'juno'] }] }),
        m(74, 'fenn', 'My button currently launches the player through the ceiling. Calling it a feature.'),
        m(70, 'mirei', '> through the ceiling\nThen the ceiling is the second room. Disqualified.'),
        m(22, 'fenn', 'Harsh but fair.'),
      ],
      'pk-art': [m(200, 'mirei', 'Trying a six-colour lantern tile. The glow is only two shades, the rest is dithering.')],
      'pk-code': [m(130, 'fenn', 'If your jump feels floaty, raise gravity on the way down only:\n```ts\nconst g = velocity.y < 0 ? GRAVITY : GRAVITY * 1.8\n```')],
      'rw-plans': [m(DAY + 200, 'osk', 'Saturday looks clear until about 15:00. I vote for the lake loop, 11 km, one proper climb.'), m(DAY + 190, 'saoirse', 'In. I have a car with three seats and one dog.', { reactions: [{ emoji: '🐕', users: ['osk', 'bram', 'teo'] }] }), m(44, 'osk', 'Meeting at the north car park, 08:30. @You#0427 there is a seat if you want it.')],
      'rw-photos': [m(DAY * 2, 'osk', 'North path is muddy past the second bridge. Boots, not trainers.')],
      'dm:mirei': [m(DAY + 12, 'mirei', 'Did you get a chance to look at the lantern tiles?'), m(DAY + 5, ME, 'Yes! The third one is my favourite, the shadow is perfect.'), m(17, 'mirei', 'Then the third one goes in the game.')],
      'dm:juno': [m(DAY * 2, 'juno', 'Studio code changed, ask me at the door.'), m(DAY * 2 - 3, ME, 'Will do, thanks.')],
      'dm:osk': [m(DAY * 4, 'osk', 'Your map is in my bag, sorry!')],
    },
    lastRead: {
      'ns-news': now, 'ns-hello': now, 'ns-gear': now, 'pk-art': now, 'pk-code': now, 'rw-photos': now,
      'ns-patch': now - 40 * 60_000,
      'pk-general': now - 60 * 60_000,
      'rw-plans': now - DAY * 60_000,
      'dm:mirei': now - 60 * 60_000,
      'dm:juno': now,
      'dm:osk': now,
    },
  }
}
