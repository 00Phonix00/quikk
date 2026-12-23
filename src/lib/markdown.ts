export type Inline =
  | { type: 'text'; value: string }
  | { type: 'code'; value: string }
  | { type: 'link'; href: string }
  | { type: 'mention'; name: string }
  | { type: 'bold' | 'italic' | 'strike'; children: Inline[] }

export type Block =
  | { type: 'code'; value: string }
  | { type: 'quote' | 'text'; children: Inline[] }

const INLINE =
  /`(?<code>[^`\n]+)`|\*\*(?<bold>.+?)\*\*|~~(?<strike>.+?)~~|\*(?<italic>[^*\n]+)\*|(?<link>https?:\/\/[^\s<>]+[^\s<>.,!?;:)'"])|(?<![\w@])@(?<mention>\w{2,20}#\d{4})\b/gs

export function parseInline(source: string, names: ReadonlySet<string>): Inline[] {
  const out: Inline[] = []
  const pushText = (value: string) => {
    if (!value) return
    const last = out.at(-1)
    if (last?.type === 'text') last.value += value
    else out.push({ type: 'text', value })
  }

  let end = 0
  for (const match of source.matchAll(INLINE)) {
    pushText(source.slice(end, match.index))
    end = match.index + match[0].length
    const { code, bold, strike, italic, link, mention } = match.groups ?? {}
    if (code) out.push({ type: 'code', value: code })
    else if (bold) out.push({ type: 'bold', children: parseInline(bold, names) })
    else if (strike) out.push({ type: 'strike', children: parseInline(strike, names) })
    else if (italic) out.push({ type: 'italic', children: parseInline(italic, names) })
    else if (link) out.push({ type: 'link', href: link })
    else if (mention && names.has(mention)) out.push({ type: 'mention', name: mention })
    else pushText(match[0])
  }
  pushText(source.slice(end))
  return out
}

/** Turns message text into a tree. Rendering a tree means no raw HTML is ever injected. */
export function parse(source: string, names: ReadonlySet<string>): Block[] {
  const blocks: Block[] = []
  source.split(/```(?:\w*\n)?([\s\S]*?)```/).forEach((part, i) => {
    if (i % 2) {
      blocks.push({ type: 'code', value: part.replace(/\n$/, '') })
      return
    }
    let kind: 'quote' | 'text' = 'text'
    let lines: string[] = []
    const flush = () => {
      const text = lines.join('\n').trim()
      if (text) blocks.push({ type: kind, children: parseInline(text, names) })
      lines = []
    }
    for (const line of part.split('\n')) {
      const next = line.startsWith('> ') ? 'quote' : 'text'
      if (next !== kind) {
        flush()
        kind = next
      }
      lines.push(next === 'quote' ? line.slice(2) : line)
    }
    flush()
  })
  return blocks
}

/** `name` is a full one, such as `Juno#4821`. */
export function mentions(text: string, name: string): boolean {
  return new RegExp(`(?<![\\w@])@${name}\\b`).test(text)
}
