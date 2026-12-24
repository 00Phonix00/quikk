// Turns the Lucide icons the interface uses into path data for the Zig renderer.
// Usage: node tools/icons.ts
import { readFileSync, writeFileSync } from 'node:fs'
const names = `at-sign ban bell check check-check download ellipsis file image key-round log-out maximize monitor-up monitor-x user-x chevron-down copy eye-off hash headphone-off headphones message-circle mic mic-off minimize palette paperclip pencil phone-off pin plus refresh-cw reply search send-horizontal settings shield-check shield-question-mark smile smile-plus trash-2 user-plus user-round users video video-off volume-2 waypoints x`.split(' ')
const n = (v: string | undefined) => Number(v ?? 0)
const ellipse = (cx: number, cy: number, rx: number, ry: number) => `M${cx - rx} ${cy}a${rx} ${ry} 0 1 0 ${2 * rx} 0a${rx} ${ry} 0 1 0 ${-2 * rx} 0z`
const toPath = (tag: string, a: Record<string, string>): string => {
  switch (tag) {
    // Parts are joined, so each has to start from a fixed place.
    case 'path': return a.d!.replace(/^m\s*(-?[\d.]+)[\s,]*(-?[\d.]+)\s*(?=[-\d.])/, 'M$1 $2l').replace(/^m/, 'M')
    case 'circle': return ellipse(n(a.cx), n(a.cy), n(a.r), n(a.r))
    case 'ellipse': return ellipse(n(a.cx), n(a.cy), n(a.rx), n(a.ry))
    case 'line': return `M${a.x1} ${a.y1}L${a.x2} ${a.y2}`
    case 'polyline': return `M${a.points}`
    case 'polygon': return `M${a.points}z`
    case 'rect': {
      const [x, y, w, h, r] = [n(a.x), n(a.y), n(a.width), n(a.height), n(a.rx ?? a.ry)]
      return `M${x + r} ${y}h${w - 2 * r}a${r} ${r} 0 0 1 ${r} ${r}v${h - 2 * r}a${r} ${r} 0 0 1 ${-r} ${r}h${2 * r - w}a${r} ${r} 0 0 1 ${-r} ${-r}v${2 * r - h}a${r} ${r} 0 0 1 ${r} ${-r}z`
    }
    default: throw new Error(`unknown shape ${tag}`)
  }
}
const lines = names.map((name) => {
  // Some names only point at another file.
  const dir = 'node_modules/@lucide/svelte/dist/icons'
  const target = /from "\.\/(.+?)"/.exec(readFileSync(`${dir}/${name}.js`, 'utf8'))![1]!
  const data = /__iconData = (\{.*\});/.exec(readFileSync(`${dir}/${target}`, 'utf8'))![1]!
  const { node: nodes } = JSON.parse(data) as { node: [string, Record<string, string>][] }
  return `pub const ${name.replaceAll('-', '_')} = "${nodes.map(([tag, a]) => toPath(tag, a)).join(' ')}";`
})
writeFileSync('native/app/icons.zig', `//! Lucide icons (ISC licence), made by tools/icons.ts. 24 by 24, 2 wide strokes.\n${lines.join('\n')}\n`)
