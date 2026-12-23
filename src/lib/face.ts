export interface Face {
  tone: 'light' | 'mid' | 'dark'
  eyes: 'dots' | 'tall' | 'happy' | 'wink'
  mouth: 'smile' | 'grin' | 'smirk' | 'oh'
}

const TONES = ['light', 'mid', 'dark'] as const
const EYES = ['dots', 'tall', 'happy', 'wink'] as const
const MOUTHS = ['smile', 'grin', 'smirk', 'oh'] as const

// Chosen so the demo people all look different.
const SALT = 39

/** Picks a face from an id, so a person looks the same everywhere, every time. */
export function faceFor(id: string): Face {
  let h = 2166136261 ^ SALT
  for (const c of id) h = Math.imul(h ^ c.charCodeAt(0), 16777619)
  // Final mix, so ids that differ by a letter still land far apart.
  h = Math.imul(h ^ (h >>> 16), 2246822507)
  h = Math.imul(h ^ (h >>> 13), 3266489909)
  h = (h ^ (h >>> 16)) >>> 0
  return { tone: TONES[h % 3]!, eyes: EYES[(h >>> 8) % 4]!, mouth: MOUTHS[(h >>> 16) % 4]! }
}
