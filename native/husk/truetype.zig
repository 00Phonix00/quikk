//! Reads TrueType fonts: which glyph a character has, how wide it is, its outline, and how
//! pairs move closer. Fonts whose weight can vary do so. Knows nothing about any system.
//!
//! Reading past the end of a font gives zeros, so a broken one draws badly and does no harm.
const std = @import("std");
const paths = @import("path.zig");
const gpa = std.heap.c_allocator;
const Point = paths.Point;
const Path = paths.Path;

const Bytes = struct {
    d: []const u8 = &.{},

    fn u8_(b: Bytes, at: usize) u8 {
        return if (at < b.d.len) b.d[at] else 0;
    }
    fn u16_(b: Bytes, at: usize) u16 {
        return @as(u16, b.u8_(at)) << 8 | b.u8_(at +| 1);
    }
    fn i16_(b: Bytes, at: usize) i16 {
        return @bitCast(b.u16_(at));
    }
    fn u32_(b: Bytes, at: usize) u32 {
        return @as(u32, b.u16_(at)) << 16 | b.u16_(at +| 2);
    }
    fn from(b: Bytes, at: usize) Bytes {
        return .{ .d = b.d[@min(at, b.d.len)..] };
    }
    fn part(b: Bytes, at: usize, len: usize) Bytes {
        const rest = b.from(at).d;
        return .{ .d = rest[0..@min(len, rest.len)] };
    }
};

/// Parts of parts of parts are as deep as it goes.
const max_depth = 6;
const max_points = 8192;

pub const Font = struct {
    cmap: Bytes = .{},
    glyf: Bytes = .{},
    loca: Bytes = .{},
    hmtx: Bytes = .{},
    gvar: Bytes = .{},
    colr: Bytes = .{},
    cpal: Bytes = .{},
    gpos: Bytes = .{},
    long_loca: bool = false,
    glyphs: u16 = 0,
    wide: u16 = 0,
    em: f32 = 1000,
    ascent: f32 = 0,
    descent: f32 = 0,
    /// Lightest, normal and heaviest, when the weight is all that varies.
    weights: ?[3]f32 = null,
    avar: Bytes = .{},
    /// Where in GPOS the pairs are.
    pairs: [8]u32 = @splat(0),

    /// `which` picks a font from a collection. The bytes have to stay.
    pub fn open(d: []const u8, which: u32) !Font {
        const file: Bytes = .{ .d = d };
        var base: usize = 0;
        if (std.mem.startsWith(u8, d, "ttcf")) {
            if (which >= file.u32_(8)) return error.BadFont;
            base = file.u32_(12 + @as(usize, which) * 4);
        }
        var f: Font = .{};
        var head: Bytes = .{};
        var hhea: Bytes = .{};
        var maxp: Bytes = .{};
        var fvar: Bytes = .{};
        for (0..file.u16_(base + 4)) |i| {
            const e = base + 12 + i * 16;
            const t = file.part(file.u32_(e + 8), file.u32_(e + 12));
            const name = file.part(e, 4).d;
            inline for (.{ .{ "head", &head }, .{ "hhea", &hhea }, .{ "maxp", &maxp }, .{ "fvar", &fvar }, .{ "cmap", &f.cmap }, .{ "glyf", &f.glyf }, .{ "loca", &f.loca }, .{ "hmtx", &f.hmtx }, .{ "gvar", &f.gvar }, .{ "avar", &f.avar }, .{ "COLR", &f.colr }, .{ "CPAL", &f.cpal }, .{ "GPOS", &f.gpos } }) |x| {
                if (std.mem.eql(u8, name, x[0])) x[1].* = t;
            }
        }
        if (f.glyf.d.len == 0 or f.cmap.d.len == 0 or head.d.len < 54) return error.BadFont;
        f.em = @floatFromInt(@max(16, head.u16_(18)));
        f.long_loca = head.u16_(50) != 0;
        f.glyphs = maxp.u16_(4);
        f.wide = hhea.u16_(34);
        f.ascent = @as(f32, @floatFromInt(hhea.i16_(4))) / f.em;
        f.descent = -@as(f32, @floatFromInt(hhea.i16_(6))) / f.em;
        if (fvar.u16_(8) == 1) {
            const a = fvar.from(fvar.u16_(4));
            if (std.mem.startsWith(u8, a.d, "wght")) f.weights = .{ fixed(a.u32_(4)), fixed(a.u32_(8)), fixed(a.u32_(12)) };
        }
        f.cmap = bestMap(f.cmap) orelse return error.BadFont;
        f.findPairs();
        return f;
    }

    fn fixed(v: u32) f32 {
        return @as(f32, @floatFromInt(@as(i32, @bitCast(v)))) / 65536;
    }

    fn bestMap(cmap: Bytes) ?Bytes {
        var best: ?Bytes = null;
        for (0..cmap.u16_(2)) |i| {
            const t = cmap.from(cmap.u32_(4 + i * 8 + 4));
            const unicode = switch (cmap.u16_(4 + i * 8)) {
                0 => cmap.u16_(4 + i * 8 + 2) != 5,
                3 => cmap.u16_(4 + i * 8 + 2) == 1 or cmap.u16_(4 + i * 8 + 2) == 10,
                else => false,
            };
            if (!unicode) continue;
            if (t.u16_(0) == 12) return t;
            if (t.u16_(0) == 4) best = t;
        }
        return best;
    }

    /// Zero when the font does not have this character.
    pub fn glyph(f: *const Font, char: u21) u16 {
        const t = f.cmap;
        if (t.u16_(0) == 12) {
            var low: usize = 0;
            var high: usize = t.u32_(12);
            while (low < high) {
                const mid = (low + high) / 2;
                const g = 16 + mid * 12;
                if (char < t.u32_(g)) high = mid else if (char > t.u32_(g + 4)) low = mid + 1 else return @truncate(t.u32_(g + 8) +% (char - t.u32_(g)));
            }
            return 0;
        }
        if (char > 0xffff) return 0;
        const c: u16 = @intCast(char);
        const twice: usize = t.u16_(6);
        var low: usize = 0;
        var high: usize = twice / 2;
        while (low < high) {
            const mid = (low + high) / 2;
            if (t.u16_(14 + mid * 2) < c) low = mid + 1 else high = mid;
        }
        if (low >= twice / 2) return 0;
        const first = t.u16_(16 + twice + low * 2);
        if (c < first) return 0;
        const delta = t.u16_(16 + twice * 2 + low * 2);
        const at = 16 + twice * 3 + low * 2;
        const range = t.u16_(at);
        if (range == 0) return c +% delta;
        const g = t.u16_(at + range + @as(usize, c - first) * 2);
        return if (g == 0) 0 else g +% delta;
    }

    /// Where a weight lies between the drawings in the font, from -1 to 1.
    pub fn place(f: *const Font, weight: f32) f32 {
        const w = f.weights orelse return 0;
        const v = std.math.clamp(weight, w[0], w[2]);
        const x = if (v < w[1]) (v - w[1]) / @max(1, w[1] - w[0]) else (v - w[1]) / @max(1, w[2] - w[1]);
        const n = f.avar.u16_(8);
        if (n < 2) return x;
        const get = struct {
            fn get(b: Bytes, at: usize) f32 {
                return @as(f32, @floatFromInt(b.i16_(at))) / 16384;
            }
        }.get;
        for (1..n) |i| {
            const a = 10 + i * 4;
            const x1 = get(f.avar, a);
            if (x > x1) continue;
            const x0 = get(f.avar, a - 4);
            const y0 = get(f.avar, a - 2);
            return if (x1 == x0) y0 else y0 + (get(f.avar, a + 2) - y0) * (x - x0) / (x1 - x0);
        }
        return x;
    }

    fn plainAdvance(f: *const Font, g: u16) f32 {
        return @floatFromInt(f.hmtx.u16_(@as(usize, @min(g, f.wide -| 1)) * 4));
    }

    /// How far to move on after a glyph, for a size of 1.
    pub fn advance(f: *const Font, g: u16, at: f32) f32 {
        const w = f.plainAdvance(g);
        if (at == 0 or f.gvar.d.len == 0) return w / f.em;
        const n = f.pointCount(g);
        if (n > max_points) return w / f.em;
        const move = gpa.alloc(Point, n + 4) catch return w / f.em;
        defer gpa.free(move);
        // The last four points are the edges the glyph stands between.
        f.vary(g, at, &.{}, &.{}, move);
        return @round(w + move[n + 1].x - move[n].x) / f.em;
    }

    fn data(f: *const Font, g: u16) Bytes {
        if (g >= f.glyphs) return .{};
        const i: usize = g;
        const a: usize, const b: usize = if (f.long_loca) .{ f.loca.u32_(i * 4), f.loca.u32_(i * 4 + 4) } else .{ @as(usize, f.loca.u16_(i * 2)) * 2, @as(usize, f.loca.u16_(i * 2 + 2)) * 2 };
        return f.glyf.part(a, b -| a);
    }

    const Part = struct { glyph: u16, flags: u16, dx: f32, dy: f32, m: [4]f32 };
    /// Goes through the parts of a glyph that is made of others.
    const Parts = struct {
        d: Bytes,
        at: usize = 10,
        more: bool = true,
        fn next(p: *Parts) ?Part {
            if (!p.more or p.at >= p.d.d.len) return null;
            const flags = p.d.u16_(p.at);
            const g = p.d.u16_(p.at + 2);
            p.at += 4;
            var dx: f32 = 0;
            var dy: f32 = 0;
            if (flags & 1 != 0) {
                dx = @floatFromInt(p.d.i16_(p.at));
                dy = @floatFromInt(p.d.i16_(p.at + 2));
                p.at += 4;
            } else {
                dx = @floatFromInt(@as(i8, @bitCast(p.d.u8_(p.at))));
                dy = @floatFromInt(@as(i8, @bitCast(p.d.u8_(p.at + 1))));
                p.at += 2;
            }
            // Lining parts up by their points is rare, and left out.
            if (flags & 2 == 0) {
                dx = 0;
                dy = 0;
            }
            var m: [4]f32 = .{ 1, 0, 0, 1 };
            const count: usize = if (flags & 8 != 0) 1 else if (flags & 64 != 0) 2 else if (flags & 128 != 0) 4 else 0;
            var v: [4]f32 = undefined;
            for (0..count) |i| v[i] = @as(f32, @floatFromInt(p.d.i16_(p.at + i * 2))) / 16384;
            p.at += count * 2;
            switch (count) {
                1 => m = .{ v[0], 0, 0, v[0] },
                2 => m = .{ v[0], 0, 0, v[1] },
                4 => m = v,
                else => {},
            }
            p.more = flags & 32 != 0;
            return .{ .glyph = g, .flags = flags, .dx = dx, .dy = dy, .m = m };
        }
    };

    fn pointCount(f: *const Font, g: u16) usize {
        const d = f.data(g);
        const n = d.i16_(0);
        if (d.d.len == 0 or n == 0) return 0;
        if (n > 0) return @as(usize, d.u16_(10 + (@as(usize, @intCast(n)) - 1) * 2)) + 1;
        var count: usize = 0;
        var parts: Parts = .{ .d = d };
        while (parts.next()) |_| count += 1;
        return count;
    }

    /// The outline for a size of 1, with y going down. Belongs to the caller.
    pub fn outline(f: *const Font, g: u16, at: f32) Path {
        var p: Path = .{};
        f.add(&p, g, at, .{ 1 / f.em, 0, 0, -1 / f.em, 0, 0 }, 0);
        return p;
    }

    /// Adds a glyph after x' = a x + c y + e, y' = b x + d y + f.
    fn add(f: *const Font, p: *Path, g: u16, at: f32, m: [6]f32, depth: u8) void {
        const d = f.data(g);
        if (d.d.len < 10 or depth > max_depth) return;
        const count = f.pointCount(g);
        if (count == 0 or count > max_points) return;
        const contours = d.i16_(0);
        const move = gpa.alloc(Point, count + 4) catch return;
        defer gpa.free(move);
        if (contours < 0) {
            f.vary(g, at, &.{}, &.{}, move);
            var parts: Parts = .{ .d = d };
            var i: usize = 0;
            while (parts.next()) |x| : (i += 1) {
                const dx = x.dx + move[i].x;
                const dy = x.dy + move[i].y;
                f.add(p, x.glyph, at, .{
                    m[0] * x.m[0] + m[2] * x.m[1], m[1] * x.m[0] + m[3] * x.m[1],
                    m[0] * x.m[2] + m[2] * x.m[3], m[1] * x.m[2] + m[3] * x.m[3],
                    m[0] * dx + m[2] * dy + m[4],  m[1] * dx + m[3] * dy + m[5],
                }, depth + 1);
            }
            return;
        }
        const n: usize = @intCast(contours);
        const points = gpa.alloc(Point, count) catch return;
        defer gpa.free(points);
        const flags = gpa.alloc(u8, count) catch return;
        defer gpa.free(flags);
        const ends = gpa.alloc(u16, n) catch return;
        defer gpa.free(ends);
        for (ends, 0..) |*e, i| e.* = d.u16_(10 + i * 2);
        var r: usize = 10 + n * 2;
        r += 2 + @as(usize, d.u16_(r));
        var i: usize = 0;
        while (i < count) {
            const flag = d.u8_(r);
            r += 1;
            var times: usize = 1;
            if (flag & 8 != 0) {
                times += d.u8_(r);
                r += 1;
            }
            for (0..times) |_| if (i < count) {
                flags[i] = flag;
                i += 1;
            };
        }
        inline for (.{ .{ "x", 2, 16 }, .{ "y", 4, 32 } }) |axis| {
            var v: i32 = 0;
            for (points, flags) |*q, flag| {
                if (flag & axis[1] != 0) {
                    const step: i32 = d.u8_(r);
                    r += 1;
                    v += if (flag & axis[2] != 0) step else -step;
                } else if (flag & axis[2] == 0) {
                    v += d.i16_(r);
                    r += 2;
                }
                @field(q, axis[0]) = @floatFromInt(v);
            }
        }
        f.vary(g, at, points, ends, move);
        for (points, move[0..count]) |*q, by| {
            const x = q.x + by.x;
            const y = q.y + by.y;
            q.* = .{ .x = m[0] * x + m[2] * y + m[4], .y = m[1] * x + m[3] * y + m[5] };
        }
        var from: usize = 0;
        for (ends) |e| {
            const to = @min(count, @as(usize, e) + 1);
            if (to > from) contour(p, points[from..to], flags[from..to]);
            from = @max(from, to);
        }
        p.done();
    }

    fn mix(a: Point, b: Point) Point {
        return .{ .x = (a.x + b.x) / 2, .y = (a.y + b.y) / 2 };
    }
    /// Points off the line bend it. Between two of those lies one that is on it.
    fn contour(p: *Path, q: []const Point, flags: []const u8) void {
        const n = q.len;
        const first = for (flags, 0..) |x, i| {
            if (x & 1 != 0) break i;
        } else null;
        const start = if (first) |i| q[i] else mix(q[n - 1], q[0]);
        p.moveTo(start);
        var bend: ?Point = null;
        const skip: usize = if (first) |i| i + 1 else 0;
        for (0..if (first != null) n - 1 else n) |i| {
            const k = (skip + i) % n;
            if (flags[k] & 1 != 0) {
                if (bend) |b| p.curveTo(b, q[k]) else p.lineTo(q[k]);
                bend = null;
            } else {
                if (bend) |b| p.curveTo(b, mix(b, q[k]));
                bend = q[k];
            }
        }
        if (bend) |b| p.curveTo(b, start);
    }

    // ---------------------------------------------------------------- weight

    /// How far every point moves at this weight. `points` and `ends` are needed to move the
    /// points in between; without them only those that are named move.
    fn vary(f: *const Font, g: u16, at: f32, points: []const Point, ends: []const u16, move: []Point) void {
        @memset(move, .{ .x = 0, .y = 0 });
        const t = f.gvar;
        if (at == 0 or t.u16_(4) != 1 or g >= t.u16_(12)) return;
        const long = t.u16_(14) & 1 != 0;
        const i: usize = g;
        const a: usize, const b: usize = if (long) .{ t.u32_(20 + i * 4), t.u32_(24 + i * 4) } else .{ @as(usize, t.u16_(20 + i * 2)) * 2, @as(usize, t.u16_(22 + i * 2)) * 2 };
        if (b <= a) return;
        const d = t.part(t.u32_(16) + a, b - a);
        const shared = t.from(t.u32_(8));
        const count = d.u16_(0);
        var body: usize = d.u16_(2);
        var common: Points = .{};
        defer common.deinit();
        if (count & 0x8000 != 0) body += common.read(d.from(body));
        const here = gpa.alloc(Point, move.len) catch return;
        defer gpa.free(here);
        const named = gpa.alloc(bool, move.len) catch return;
        defer gpa.free(named);
        var h: usize = 4;
        for (0..count & 0xfff) |_| {
            const size = d.u16_(h);
            const index = d.u16_(h + 2);
            h += 4;
            const half = struct {
                fn half(x: Bytes, o: usize) f32 {
                    return @as(f32, @floatFromInt(x.i16_(o))) / 16384;
                }
            }.half;
            var peak: f32 = 0;
            if (index & 0x8000 != 0) {
                peak = half(d, h);
                h += 2;
            } else peak = half(shared, @as(usize, index & 0xfff) * 2);
            var low = @min(0, peak);
            var high = @max(0, peak);
            if (index & 0x4000 != 0) {
                low = half(d, h);
                high = half(d, h + 2);
                h += 4;
            }
            const part = d.part(body, size);
            body += size;
            const much: f32 = if (peak == 0 or at == peak) 1 else if (at <= low or at >= high) 0 else if (at < peak) (at - low) / (peak - low) else (high - at) / (high - peak);
            if (much == 0) continue;
            var own: Points = .{};
            defer own.deinit();
            var from: usize = 0;
            if (index & 0x2000 != 0) from = own.read(part);
            const who = if (index & 0x2000 != 0) &own else &common;
            @memset(here, .{ .x = 0, .y = 0 });
            @memset(named, who.all);
            const total = if (who.all) move.len else who.list.items.len;
            var steps: Steps = .{ .d = part, .at = from };
            inline for (.{ "x", "y" }) |axis| for (0..total) |k| {
                const v = steps.next();
                const p = if (who.all) k else who.list.items[k];
                if (p >= move.len) continue;
                named[p] = true;
                @field(here[p], axis) = v;
            };
            if (!who.all and points.len > 0) between(points, ends, here, named);
            for (move, here) |*m, x| m.* = .{ .x = m.x + x.x * much, .y = m.y + x.y * much };
        }
    }

    const Points = struct {
        all: bool = true,
        list: std.ArrayList(u16) = .empty,
        fn deinit(p: *Points) void {
            p.list.deinit(gpa);
        }
        /// Returns how many bytes it took.
        fn read(p: *Points, d: Bytes) usize {
            var n: usize = d.u8_(0);
            var at: usize = 1;
            if (n == 0) return 1;
            p.all = false;
            if (n & 128 != 0) {
                n = (n & 127) << 8 | d.u8_(1);
                at = 2;
            }
            var last: u16 = 0;
            while (p.list.items.len < n and at < d.d.len) {
                const run = d.u8_(at);
                at += 1;
                for (0..@as(usize, run & 127) + 1) |_| {
                    last +%= if (run & 128 != 0) d.u16_(at) else d.u8_(at);
                    at += if (run & 128 != 0) 2 else 1;
                    if (p.list.items.len < n) p.list.append(gpa, last) catch return at;
                }
            }
            return at;
        }
    };
    const Steps = struct {
        d: Bytes,
        at: usize,
        left: usize = 0,
        kind: u8 = 0,
        fn next(s: *Steps) f32 {
            if (s.left == 0) {
                const run = s.d.u8_(s.at);
                s.at += 1;
                s.left = @as(usize, run & 63) + 1;
                s.kind = run >> 6;
            }
            s.left -= 1;
            // Zeros, then one or two bytes each.
            if (s.kind & 2 != 0) return 0;
            defer s.at += if (s.kind == 1) 2 else 1;
            return if (s.kind == 1) @floatFromInt(s.d.i16_(s.at)) else @floatFromInt(@as(i8, @bitCast(s.d.u8_(s.at))));
        }
    };

    /// Points that were not named follow the named ones beside them.
    fn between(points: []const Point, ends: []const u16, here: []Point, named: []const bool) void {
        var from: usize = 0;
        for (ends) |e| {
            const to = @min(points.len, @as(usize, e) + 1);
            if (to <= from) continue;
            defer from = to;
            const n = to - from;
            const first = for (from..to) |i| {
                if (named[i]) break i;
            } else continue;
            var a = first;
            while (true) {
                var b = a;
                var gap: usize = 0;
                while (true) {
                    b = if (b + 1 == to) from else b + 1;
                    if (named[b]) break;
                    gap += 1;
                }
                var i = a;
                for (0..gap) |_| {
                    i = if (i + 1 == to) from else i + 1;
                    inline for (.{ "x", "y" }) |axis| @field(here[i], axis) =
                        follow(@field(points[i], axis), @field(points[a], axis), @field(points[b], axis), @field(here[a], axis), @field(here[b], axis));
                }
                a = b;
                if (a == first or gap >= n) break;
            }
        }
    }
    fn follow(v: f32, a: f32, b: f32, da: f32, db: f32) f32 {
        if (a == b) return if (da == db) da else 0;
        const low, const high, const dl, const dh = if (a < b) .{ a, b, da, db } else .{ b, a, db, da };
        if (v <= low) return dl;
        if (v >= high) return dh;
        return dl + (dh - dl) * (v - low) / (high - low);
    }

    // ---------------------------------------------------------------- pairs

    fn findPairs(f: *Font) void {
        const t = f.gpos;
        const features = t.from(t.u16_(6));
        const lookups = t.u16_(8);
        var n: usize = 0;
        for (0..features.u16_(0)) |i| {
            if (!std.mem.eql(u8, features.part(2 + i * 6, 4).d, "kern")) continue;
            const x = features.from(features.u16_(6 + i * 6));
            next: for (0..x.u16_(2)) |k| {
                const at = @as(u32, lookups) + t.u16_(@as(usize, lookups) + 2 + @as(usize, x.u16_(4 + k * 2)) * 2);
                for (f.pairs[0..n]) |p| if (p == at) continue :next;
                if (n == f.pairs.len) return;
                f.pairs[n] = at;
                n += 1;
            }
        }
    }

    /// How much closer or further two neighbours stand, for a size of 1.
    pub fn kern(f: *const Font, a: u16, b: u16) f32 {
        var sum: f32 = 0;
        for (f.pairs) |at| {
            if (at == 0) break;
            const l = f.gpos.from(at);
            const kind = l.u16_(0);
            for (0..l.u16_(4)) |i| {
                var s = l.from(l.u16_(6 + i * 2));
                if (kind == 9) {
                    if (s.u16_(2) != 2) continue;
                    s = s.from(s.u32_(4));
                } else if (kind != 2) continue;
                if (pair(s, a, b)) |v| {
                    sum += v;
                    break;
                }
            }
        }
        return sum / f.em;
    }

    fn pair(s: Bytes, a: u16, b: u16) ?f32 {
        const at = covered(s.from(s.u16_(2)), a) orelse return null;
        const one = s.u16_(4);
        const size1: usize = @as(usize, @popCount(one)) * 2;
        const size2: usize = @as(usize, @popCount(s.u16_(6))) * 2;
        // Only the width of the first one matters here. It comes after any shift.
        const skip: usize = @as(usize, @popCount(one & 3)) * 2;
        const value = struct {
            fn value(x: Bytes, o: usize, has: bool) f32 {
                return if (has) @floatFromInt(x.i16_(o)) else 0;
            }
        }.value;
        if (s.u16_(0) == 1) {
            const set = s.from(s.u16_(10 + at * 2));
            const size = 2 + size1 + size2;
            var low: usize = 0;
            var high: usize = set.u16_(0);
            while (low < high) {
                const mid = (low + high) / 2;
                const g = set.u16_(2 + mid * size);
                if (g == b) return value(set, 4 + mid * size + skip, one & 4 != 0);
                if (g < b) low = mid + 1 else high = mid;
            }
            return null;
        }
        if (s.u16_(0) != 2) return null;
        const c1: usize = classOf(s.from(s.u16_(8)), a);
        const c2: usize = classOf(s.from(s.u16_(10)), b);
        const wide: usize = s.u16_(14);
        if (c1 >= s.u16_(12) or c2 >= wide) return null;
        return value(s, 16 + (c1 * wide + c2) * (size1 + size2) + skip, one & 4 != 0);
    }
    fn covered(c: Bytes, g: u16) ?usize {
        const ranges = c.u16_(0) == 2;
        const size: usize = if (ranges) 6 else 2;
        var low: usize = 0;
        var high: usize = c.u16_(2);
        while (low < high) {
            const mid = (low + high) / 2;
            const at = 4 + mid * size;
            const first = c.u16_(at);
            const last = if (ranges) c.u16_(at + 2) else first;
            if (g < first) high = mid else if (g > last) low = mid + 1 else return if (ranges) @as(usize, c.u16_(at + 4)) + (g - first) else mid;
        }
        return null;
    }
    fn classOf(c: Bytes, g: u16) u16 {
        if (c.u16_(0) == 1) {
            const first = c.u16_(2);
            return if (g >= first and g - first < c.u16_(4)) c.u16_(6 + @as(usize, g - first) * 2) else 0;
        }
        var low: usize = 0;
        var high: usize = c.u16_(2);
        while (low < high) {
            const mid = (low + high) / 2;
            const at = 4 + mid * 6;
            if (g < c.u16_(at)) high = mid else if (g > c.u16_(at + 2)) low = mid + 1 else return c.u16_(at + 4);
        }
        return 0;
    }

    // ---------------------------------------------------------------- colours

    pub const Layer = struct { glyph: u16, r: u8, g: u8, b: u8, a: u8, ink: bool };
    pub const Layers = struct {
        f: *const Font,
        at: usize,
        left: usize,
        pub fn next(l: *Layers) ?Layer {
            if (l.left == 0) return null;
            defer {
                l.left -= 1;
                l.at += 4;
            }
            const color = l.f.colr.u16_(l.at + 2);
            const c = l.f.cpal;
            const o = @as(usize, c.u32_(8)) + (@as(usize, c.u16_(12)) + color) * 4;
            return .{ .glyph = l.f.colr.u16_(l.at), .b = c.u8_(o), .g = c.u8_(o + 1), .r = c.u8_(o + 2), .a = c.u8_(o + 3), .ink = color == 0xffff };
        }
    };
    /// The flat colours a glyph is made of, from back to front, if it has any.
    pub fn layers(f: *const Font, g: u16) ?Layers {
        const c = f.colr;
        const base: usize = c.u32_(4);
        var low: usize = 0;
        var high: usize = c.u16_(2);
        while (low < high) {
            const mid = (low + high) / 2;
            const at = base + mid * 6;
            const x = c.u16_(at);
            if (x == g) return .{ .f = f, .at = @as(usize, c.u32_(8)) + @as(usize, c.u16_(at + 2)) * 4, .left = c.u16_(at + 4) };
            if (x < g) low = mid + 1 else high = mid;
        }
        return null;
    }
};

test "the fonts Quikk brings can be read at any weight" {
    inline for (.{ "hanken-grotesk-latin", "bricolage-grotesque-latin" }) |name| {
        const f = try Font.open(@embedFile("fonts/" ++ name ++ ".ttf"), 0);
        try std.testing.expect(f.weights != null);
        const a = f.glyph('A');
        try std.testing.expect(a != 0 and f.glyph(0x4e00) == 0);
        try std.testing.expect(f.kern(a, f.glyph('V')) < 0);
        var last: f32 = 0;
        for ([_]f32{ 400, 550, 700 }) |w| {
            var p = f.outline(f.glyph('l'), f.place(w));
            defer p.deinit();
            p.transform(100, 0, 0, 100, 0, 0);
            const m = try p.fill();
            defer gpa.free(m.cover);
            var sum: f32 = 0;
            for (m.cover) |c| sum += @as(f32, @floatFromInt(c)) / 255;
            // Heavier means more ink.
            try std.testing.expect(sum > last * 1.1);
            last = sum;
        }
    }
}

test "a broken font does no harm" {
    const good = @embedFile("fonts/hanken-grotesk-latin.ttf");
    const bad = try gpa.dupe(u8, good);
    defer gpa.free(bad);
    var rnd: std.Random.DefaultPrng = .init(3);
    for (0..60) |round| {
        for (0..40) |_| bad[rnd.random().uintLessThan(usize, bad.len)] = rnd.random().int(u8);
        const f = Font.open(bad[0 .. bad.len - round * 700], 0) catch {
            @memcpy(bad, good);
            continue;
        };
        for ('A'..'Z') |ch| {
            const g = f.glyph(@intCast(ch));
            _ = f.advance(g, 0.5);
            _ = f.kern(g, g);
            var p = f.outline(g, 0.5);
            p.deinit();
        }
    }
}
