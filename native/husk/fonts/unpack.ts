// Turns the packed fonts of the web into plain TrueType, which Quikk reads itself.
// The originals are in node_modules/@fontsource-variable, under files.
// node native/husk/fonts/unpack.ts <from.woff2> <to.ttf>
import { readFileSync, writeFileSync } from 'node:fs'
import { brotliDecompressSync } from 'node:zlib'

const tags = 'cmap head hhea hmtx maxp name OS/2 post cvt_ fpgm glyf loca prep CFF_ VORG EBDT EBLC gasp hdmx kern LTSH PCLT VDMX vhea vmtx BASE GDEF GPOS GSUB EBSC JSTF MATH CBDT CBLC COLR CPAL SVG_ sbix acnt avar bdat bloc bsln cvar fdsc feat fmtx fvar gvar hsty just lcar mort morx opbd prop trak Zapf Silf Glat Gloc Feat Sill'.split(' ').map((t) => t.replace('_', ' '))

class Reader {
  at = 0
  bytes: Buffer
  constructor(bytes: Buffer) { this.bytes = bytes }
  u8() { return this.bytes[this.at++] }
  u16() { return (this.u8() << 8) | this.u8() }
  i16() { return (this.u16() << 16) >> 16 }
  u32() { return this.u16() * 65536 + this.u16() }
  take(n: number) { this.at += n; return this.bytes.subarray(this.at - n, this.at) }
  base128() {
    for (let n = 0, i = 0; i < 5; i++) { const b = this.u8(); n = n * 128 + (b & 127); if (!(b & 128)) return n }
    throw new Error('bad length')
  }
  short() {
    const b = this.u8()
    return b === 253 ? this.u16() : b === 255 ? this.u8() + 253 : b === 254 ? this.u8() + 506 : b
  }
}
const u16 = (...v: number[]) => { const b = Buffer.alloc(v.length * 2); v.forEach((x, i) => b.writeUInt16BE(x & 65535, i * 2)); return b }

function glyphs(data: Buffer) {
  const r = new Reader(data)
  r.u16()
  const options = r.u16(), count = r.u16()
  r.u16()
  const sizes = Array.from({ length: 7 }, () => r.u32())
  const [contours, points, flags, shapes, parts, boxes, code] = sizes.map((n) => new Reader(r.take(n)))
  if (options & 1) r.take(Math.ceil(count / 8))
  const hasBox = boxes.take(4 * Math.floor((count + 31) / 32))
  const out: Buffer[] = [], left: number[] = []
  for (let g = 0; g < count; g++) {
    const n = contours.i16(), boxed = hasBox[g >> 3] & (128 >> (g & 7))
    if (n === 0) { out.push(Buffer.alloc(0)); left.push(0); continue }
    let box = boxed ? [boxes.i16(), boxes.i16(), boxes.i16(), boxes.i16()] : [0, 0, 0, 0]
    const body: Buffer[] = []
    if (n < 0) {
      const from = parts.at
      let more = true, coded = false
      while (more) {
        const f = parts.u16()
        parts.take(2 + (f & 1 ? 4 : 2) + (f & 8 ? 2 : f & 64 ? 4 : f & 128 ? 8 : 0))
        more = !!(f & 32); coded ||= !!(f & 256)
      }
      body.push(parts.bytes.subarray(from, parts.at))
      if (coded) { const len = shapes.short(); body.push(u16(len), code.take(len)) }
    } else {
      const ends: number[] = []
      for (let i = 0, end = -1; i < n; i++) ends.push(end += points.short())
      const total = ends[n - 1] + 1, on: number[] = [], xs: number[] = [], ys: number[] = []
      let x = 0, y = 0, lo = [1e9, 1e9], hi = [-1e9, -1e9]
      for (let i = 0; i < total; i++) {
        const raw = flags.u8(), f = raw & 127
        const sign = (bit: number, v: number) => (bit & 1 ? v : -v)
        let dx = 0, dy = 0
        if (f < 10) dy = sign(f, ((f & 14) << 7) + shapes.u8())
        else if (f < 20) dx = sign(f, (((f - 10) & 14) << 7) + shapes.u8())
        else if (f < 84) { const b = f - 20, a = shapes.u8(); dx = sign(f, 1 + (b & 48) + (a >> 4)); dy = sign(f >> 1, 1 + ((b & 12) << 2) + (a & 15)) }
        else if (f < 120) { const b = f - 84; dx = sign(f, 1 + (Math.floor(b / 12) << 8) + shapes.u8()); dy = sign(f >> 1, 1 + (((b % 12) >> 2) << 8) + shapes.u8()) }
        else if (f < 124) { const a = shapes.u8(), b = shapes.u8(); dx = sign(f, (a << 4) + (b >> 4)); dy = sign(f >> 1, ((b & 15) << 8) + shapes.u8()) }
        else { dx = sign(f, shapes.u16()); dy = sign(f >> 1, shapes.u16()) }
        x += dx; y += dy
        on.push(raw & 128 ? 0 : 1); xs.push(dx); ys.push(dy)
        lo = [Math.min(lo[0], x), Math.min(lo[1], y)]; hi = [Math.max(hi[0], x), Math.max(hi[1], y)]
      }
      if (!boxed) box = [...lo, ...hi]
      const len = shapes.short()
      // Small steps take one byte, as in the original.
      const bits = on.map((o, i) => {
        const part = (d: number, short: number, same: number) => (d === 0 ? same : Math.abs(d) < 256 ? short | (d > 0 ? same : 0) : 0)
        return o | part(xs[i], 2, 16) | part(ys[i], 4, 32)
      })
      const packed = (d: number) => (d === 0 ? Buffer.alloc(0) : Math.abs(d) < 256 ? Buffer.from([Math.abs(d)]) : u16(d))
      body.push(u16(...ends, len), code.take(len), Buffer.from(bits), ...xs.map(packed), ...ys.map(packed))
    }
    left.push(box[0])
    const glyph = Buffer.concat([u16(n, ...box), ...body])
    out.push(glyph.length % 2 ? Buffer.concat([glyph, Buffer.alloc(1)]) : glyph)
  }
  const loca = Buffer.alloc(4 * (count + 1))
  let at = 0
  out.forEach((g, i) => loca.writeUInt32BE(at += g.length, 4 * (i + 1)))
  return { glyf: Buffer.concat(out), loca, left }
}

const r = new Reader(readFileSync(process.argv[2]))
if (r.take(4).toString() !== 'wOF2') throw new Error('not a WOFF2 file')
const flavor = r.u32()
r.u32()
const count = r.u16()
r.u16(); r.u32()
const packed = r.u32()
r.at = 48
const list = Array.from({ length: count }, () => {
  const f = r.u8(), tag = (f & 63) === 63 ? r.take(4).toString('latin1') : tags[f & 63], version = f >> 6
  const original = r.base128(), changed = tag === 'glyf' || tag === 'loca' ? version !== 3 : version !== 0
  return { tag, changed, length: changed ? r.base128() : original }
})
const all = new Reader(brotliDecompressSync(r.take(packed)))
const tables = new Map(list.map((t) => [t.tag, { ...t, data: Buffer.from(all.take(t.length)) }]))
if (tables.get('glyf')!.changed) {
  const { glyf, loca, left } = glyphs(tables.get('glyf')!.data)
  tables.get('glyf')!.data = glyf
  tables.get('loca')!.data = loca
  tables.get('head')!.data.writeInt16BE(1, 50)
  const hmtx = tables.get('hmtx')!
  if (hmtx.changed) {
    const h = new Reader(hmtx.data), f = h.u8(), wide = tables.get('hhea')!.data.readUInt16BE(34)
    const advances = Array.from({ length: wide }, () => h.u16())
    const a = f & 1 ? left.slice(0, wide) : Array.from({ length: wide }, () => h.i16())
    const b = f & 2 ? left.slice(wide) : Array.from({ length: left.length - wide }, () => h.i16())
    hmtx.data = Buffer.concat([...advances.map((v, i) => u16(v, a[i])), u16(...b)])
  }
}
const sorted = [...tables.values()].sort((a, b) => (a.tag < b.tag ? -1 : 1))
const sum = (b: Buffer) => { let s = 0; for (let i = 0; i < b.length; i += 4) s = (s + ((b[i] << 24) | ((b[i + 1] ?? 0) << 16) | ((b[i + 2] ?? 0) << 8) | (b[i + 3] ?? 0))) >>> 0; return s }
const head = Buffer.alloc(12 + 16 * count), power = 2 ** Math.floor(Math.log2(count))
head.writeUInt32BE(flavor, 0); head.writeUInt16BE(count, 4); head.writeUInt16BE(power * 16, 6); head.writeUInt16BE(Math.log2(power), 8); head.writeUInt16BE((count - power) * 16, 10)
let at = head.length
const body = sorted.map((t, i) => {
  if (t.tag === 'head') t.data.writeUInt32BE(0, 8)
  head.write(t.tag, 12 + i * 16, 'latin1')
  head.writeUInt32BE(sum(t.data), 16 + i * 16); head.writeUInt32BE(at, 20 + i * 16); head.writeUInt32BE(t.data.length, 24 + i * 16)
  const padded = Buffer.concat([t.data, Buffer.alloc((4 - (t.data.length % 4)) % 4)])
  at += padded.length
  return padded
})
const file = Buffer.concat([head, ...body])
const where = 12 + 16 * sorted.findIndex((t) => t.tag === 'head')
file.writeUInt32BE((0xb1b0afba - sum(file)) >>> 0, file.readUInt32BE(where + 8) + 8)
writeFileSync(process.argv[3], file)
console.log(process.argv[3], file.length, sorted.map((t) => `${t.tag}:${t.data.length}`).join(' '))
