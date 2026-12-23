//! Quikk's own way of packing pictures: profile pictures and shared screens. It is written
//! here, with every index checked, because it unpacks what strangers send.
//!
//! A picture is cut into squares of 16 by 16. A square is left as it was, moved from somewhere
//! in the last picture, or drawn anew, and what is still wrong is sent as an 8 by 8 cosine
//! transform. An adaptive range coder packs the result. All arithmetic is on whole numbers, so
//! every computer ends up with exactly the same picture.
const std = @import("std");
const gpa = std.heap.c_allocator;

pub const max_side = 2048;
const big = 16;

// ---------------------------------------------------------------- range coder

pub const Prob = u16;
const half: Prob = 1 << 10;

const Encoder = struct {
    out: *std.ArrayList(u8),
    gpa: std.mem.Allocator = gpa,
    low: u64 = 0,
    range: u32 = 0xffffffff,
    cache: u8 = 0,
    pending: u64 = 1,

    fn shift(e: *Encoder) !void {
        if (e.low < 0xff000000 or e.low > 0xffffffff) {
            const carry: u8 = @truncate(e.low >> 32);
            var first = true;
            while (e.pending > 0) : (e.pending -= 1) {
                try e.out.append(e.gpa, (if (first) e.cache else 0xff) +% carry);
                first = false;
            }
            e.cache = @truncate(e.low >> 24);
        }
        e.pending += 1;
        e.low = (e.low & 0x00ffffff) << 8;
    }
    fn bit(e: *Encoder, p: *Prob, b: bool) !void {
        const bound = (e.range >> 11) * p.*;
        if (!b) {
            e.range = bound;
            p.* += ((1 << 11) - p.*) >> 4;
        } else {
            e.low += bound;
            e.range -= bound;
            p.* -= p.* >> 4;
        }
        while (e.range < 1 << 24) {
            e.range <<= 8;
            try e.shift();
        }
    }
    fn plain(e: *Encoder, v: u32, n: u5) !void {
        var i = n;
        while (i > 0) {
            i -= 1;
            e.range >>= 1;
            if (v >> i & 1 != 0) e.low += e.range;
            while (e.range < 1 << 24) {
                e.range <<= 8;
                try e.shift();
            }
        }
    }
    pub fn finish(e: *Encoder) !void {
        for (0..5) |_| try e.shift();
    }
};

const Decoder = struct {
    in: []const u8,
    at: usize = 0,
    range: u32 = 0xffffffff,
    code: u32 = 0,

    pub fn init(in: []const u8) Decoder {
        var d: Decoder = .{ .in = in };
        for (0..5) |_| d.code = d.code << 8 | d.next();
        return d;
    }
    /// Past the end there are only zeros, so a cut-off picture is wrong but harmless.
    fn next(d: *Decoder) u8 {
        defer d.at += 1;
        return if (d.at < d.in.len) d.in[d.at] else 0;
    }
    fn bit(d: *Decoder, p: *Prob) bool {
        const bound = (d.range >> 11) * p.*;
        const b = d.code >= bound;
        if (!b) {
            d.range = bound;
            p.* += ((1 << 11) - p.*) >> 4;
        } else {
            d.code -= bound;
            d.range -= bound;
            p.* -= p.* >> 4;
        }
        while (d.range < 1 << 24) {
            d.range <<= 8;
            d.code = d.code << 8 | d.next();
        }
        return b;
    }
    fn plain(d: *Decoder, n: u5) u32 {
        var v: u32 = 0;
        for (0..n) |_| {
            d.range >>= 1;
            const b = d.code >= d.range;
            if (b) d.code -= d.range;
            v = v << 1 | @intFromBool(b);
            while (d.range < 1 << 24) {
                d.range <<= 8;
                d.code = d.code << 8 | d.next();
            }
        }
        return v;
    }
};

/// Packs and unpacks with the same code, so the two can't drift apart.
pub fn Coder(comptime packing: bool) type {
    return struct {
        c: if (packing) Encoder else Decoder,
        const Self = @This();

        pub fn bit(s: *Self, p: *Prob, b: bool) !bool {
            if (packing) {
                try s.c.bit(p, b);
                return b;
            } else return s.c.bit(p);
        }
        pub fn plain(s: *Self, v: u32, n: u5) !u32 {
            if (packing) {
                try s.c.plain(v, n);
                return v;
            } else return s.c.plain(n);
        }
        /// Small numbers one step at a time, large ones by their length.
        pub fn number(s: *Self, ps: *[14]Prob, v: u32) !u32 {
            var n: u32 = 0;
            while (n < 14) : (n += 1) if (!try s.bit(&ps[n], v > n)) return n;
            var len: u5 = 0;
            const rest = v -% 14;
            const need: u5 = if (packing) @intCast(32 - @clz(rest)) else 0;
            while (len < 15) : (len += 1) if (try s.plain(@intFromBool(len < need), 1) == 0) break;
            if (len == 0) return 14;
            return 14 + (try s.plain(rest, len) & 0x7fff);
        }
        fn signed(s: *Self, ps: *[14]Prob, v: i32) !i32 {
            const n: i32 = @intCast(try s.number(ps, @abs(v)));
            if (n == 0) return 0;
            return if (try s.plain(@intFromBool(v < 0), 1) != 0) -n else n;
        }
    };
}

// ---------------------------------------------------------------- transform

const cosines = [8][8]i32{
    .{ 64, 64, 64, 64, 64, 64, 64, 64 },
    .{ 89, 75, 50, 18, -18, -50, -75, -89 },
    .{ 83, 36, -36, -83, -83, -36, 36, 83 },
    .{ 75, -18, -89, -50, 50, 89, 18, -75 },
    .{ 64, -64, -64, 64, 64, -64, -64, 64 },
    .{ 50, -89, 18, 75, -75, -18, 89, -50 },
    .{ 36, -83, 83, -36, -36, 83, -83, 36 },
    .{ 18, -50, 75, -89, 89, -75, 50, -18 },
};
const Row = @Vector(8, i32);
const Block = [8][8]i32;

fn turned(b: Block) Block {
    var out: Block = undefined;
    for (0..8) |y| for (0..8) |x| {
        out[y][x] = b[x][y];
    };
    return out;
}
fn pass(b: Block, comptime back: bool, comptime shift: u5) Block {
    var out: Block = undefined;
    const round: Row = @splat(1 << (shift - 1));
    for (0..8) |i| {
        var sum: Row = round;
        inline for (0..8) |k| sum +%= @as(Row, b[k]) *% @as(Row, @splat(if (back) cosines[k][i] else cosines[i][k]));
        out[i] = sum >> @splat(shift);
    }
    return out;
}
/// Results are 8 times those of an orthonormal transform.
fn forward(b: Block) Block {
    return turned(pass(turned(pass(b, false, 6)), false, 6));
}
fn inverse(b: Block) Block {
    return turned(pass(turned(pass(b, true, 7)), true, 11));
}

const zigzag = blk: {
    var out: [64]u8 = undefined;
    var n: usize = 0;
    for (0..15) |sum| for (0..8) |i| {
        const j = @as(i32, sum) - @as(i32, i);
        if (j < 0 or j > 7) continue;
        const y, const x = if (sum % 2 == 0) .{ @as(usize, @intCast(j)), i } else .{ i, @as(usize, @intCast(j)) };
        out[n] = y * 8 + x;
        n += 1;
    };
    break :blk out;
};

/// Eyes forgive mistakes in fine detail and in colour.
fn stepFor(q: u8, plane: usize, at: usize) i32 {
    const fine: i32 = @intCast(at / 8 + at % 8);
    const base: i32 = @as(i32, q) + 1;
    const colour: i32 = if (plane == 0) 8 else 13;
    return @max(8, @divTrunc(base * colour * (16 + fine * 2), 16));
}

// ---------------------------------------------------------------- pictures

const Plane = []u8;
const Planes = struct {
    w: usize,
    h: usize,
    data: [3]Plane,

    fn init(w: usize, h: usize) !Planes {
        const wide = std.mem.alignForward(usize, w, big);
        const high = std.mem.alignForward(usize, h, big);
        const all = try gpa.alloc(u8, wide * high * 3);
        @memset(all, 128);
        return .{ .w = wide, .h = high, .data = .{ all[0 .. wide * high], all[wide * high ..][0 .. wide * high], all[2 * wide * high ..] } };
    }
    fn deinit(p: Planes) void {
        gpa.free(p.data[0].ptr[0 .. p.w * p.h * 3]);
    }
    fn load(p: Planes, plane: usize, x: usize, y: usize) Block {
        var out: Block = undefined;
        for (&out, 0..) |*r, i| {
            const line: @Vector(8, u8) = p.data[plane][(y + i) * p.w + x ..][0..8].*;
            r.* = @as(Row, line);
        }
        return out;
    }
    fn store(p: Planes, plane: usize, x: usize, y: usize, b: Block) void {
        for (b, 0..) |r, i| {
            const line: @Vector(8, u8) = @intCast(@min(@as(Row, @splat(255)), @max(@as(Row, @splat(0)), @as(Row, r))));
            p.data[plane][(y + i) * p.w + x ..][0..8].* = line;
        }
    }
};

const Mode = enum { same, moved, fresh };
const Move = struct { x: i32 = 0, y: i32 = 0 };

const Model = struct {
    same: [3]Prob = @splat(half),
    moved: Prob = half,
    again: Prob = half,
    dx: [14]Prob = @splat(half),
    dy: [14]Prob = @splat(half),
    coded: [2][3]Prob = @splat(@splat(half)),
    dc: [2][14]Prob = @splat(@splat(half)),
    more: [2][64]Prob = @splat(@splat(half)),
    zero: [2][64][3]Prob = @splat(@splat(@splat(half))),
    size: [2][3][14]Prob = @splat(@splat(@splat(half))),
};

/// Packs or unpacks one series of pictures. Each one builds on the last.
pub const Codec = struct {
    w: usize,
    h: usize,
    /// What the other side has, and what it had before.
    now: Planes,
    old: Planes,
    source: ?Planes = null,
    /// The picture before `source`, and how rough each square was sent.
    earlier: ?Planes = null,
    /// Also send squares again that stand still but were sent rougher than now.
    refine: bool = false,
    sent: []u8 = &.{},
    begun: bool = false,

    pub fn init(w: usize, h: usize) !Codec {
        if (w == 0 or h == 0 or w > max_side or h > max_side) return error.BadSize;
        const now: Planes = try .init(w, h);
        errdefer now.deinit();
        return .{ .w = w, .h = h, .now = now, .old = try .init(w, h) };
    }
    pub fn deinit(c: *Codec) void {
        c.now.deinit();
        c.old.deinit();
        if (c.source) |s| s.deinit();
        if (c.earlier) |s| s.deinit();
        gpa.free(c.sent);
    }

    /// Adds a packed picture to `out`. `px` holds 0xAARRGGBB with `stride` per line. A higher
    /// `q`, up to 255, is smaller and rougher. Returns how many squares changed.
    pub fn encode(c: *Codec, px: []const u32, stride: usize, q: u8, whole: bool, out: *std.ArrayList(u8)) !usize {
        if (c.source == null) {
            c.sent = try gpa.alloc(u8, c.now.w / big * (c.now.h / big));
            c.earlier = try .init(c.w, c.h);
            c.source = try .init(c.w, c.h);
        }
        std.mem.swap(Planes, &c.source.?, &c.earlier.?);
        const s = c.source.?;
        for (0..s.h) |y| {
            const line = px[@min(y, c.h - 1) * stride ..][0..c.w];
            for (0..s.w) |x| {
                const v = line[@min(x, c.w - 1)];
                const r: i32 = @intCast(v >> 16 & 255);
                const g: i32 = @intCast(v >> 8 & 255);
                const b: i32 = @intCast(v & 255);
                const at = y * s.w + x;
                s.data[0][at] = @intCast((77 * r + 150 * g + 29 * b + 128) >> 8);
                s.data[1][at] = @intCast(std.math.clamp(((-43 * r - 85 * g + 128 * b + 128) >> 8) + 128, 0, 255));
                s.data[2][at] = @intCast(std.math.clamp(((128 * r - 107 * g - 21 * b + 128) >> 8) + 128, 0, 255));
            }
        }
        const fresh = whole or !c.begun;
        try out.appendSlice(gpa, &.{ @intFromBool(fresh), q });
        var k: Coder(true) = .{ .c = .{ .out = out } };
        const changed = try c.run(true, &k, q, fresh);
        try k.c.finish();
        return changed;
    }

    pub fn decode(c: *Codec, in: []const u8) !void {
        if (in.len < 2 or in[0] > 1) return error.Damaged;
        if (in[0] == 0 and !c.begun) return error.NoStart;
        var k: Coder(false) = .{ .c = .init(in[2..]) };
        _ = try c.run(false, &k, in[1], in[0] == 1);
    }

    /// The picture as it is now, as 0xFFRRGGBB.
    pub fn read(c: *const Codec, out: []u32) void {
        for (0..c.h) |y| {
            const from = y * c.now.w;
            for (out[y * c.w ..][0..c.w], c.now.data[0][from..][0..c.w], c.now.data[1][from..][0..c.w], c.now.data[2][from..][0..c.w]) |*o, l, cb, cr| {
                const yy: i32 = @as(i32, l) * 256 + 128;
                const u: i32 = @as(i32, cb) - 128;
                const v: i32 = @as(i32, cr) - 128;
                const r: u32 = @intCast(std.math.clamp((yy + 359 * v) >> 8, 0, 255));
                const g: u32 = @intCast(std.math.clamp((yy - 88 * u - 183 * v) >> 8, 0, 255));
                const b: u32 = @intCast(std.math.clamp((yy + 454 * u) >> 8, 0, 255));
                o.* = 0xff000000 | r << 16 | g << 8 | b;
            }
        }
    }

    fn run(c: *Codec, comptime packing: bool, k: *Coder(packing), q: u8, fresh: bool) !usize {
        std.mem.swap(Planes, &c.now, &c.old);
        c.begun = true;
        const m = try gpa.create(Model);
        defer gpa.destroy(m);
        m.* = .{};
        const across = c.now.w / big;
        const above = try gpa.alloc(bool, across);
        defer gpa.free(above);
        @memset(above, true);
        var last: Move = .{};
        var changed: usize = 0;
        for (0..c.now.h / big) |my| {
            var left = true;
            for (0..across) |mx| {
                const x = mx * big;
                const y = my * big;
                var mode: Mode = .fresh;
                var move: Move = .{};
                if (packing and !fresh) mode, move = c.choose(x, y, last, q);
                if (!fresh) {
                    const near = @as(usize, @intFromBool(left)) + @intFromBool(above[mx]);
                    if (try k.bit(&m.same[near], mode == .same)) mode = .same else mode = if (try k.bit(&m.moved, mode == .moved)) .moved else .fresh;
                }
                left = mode == .same;
                above[mx] = left;
                if (mode == .same) {
                    for (0..3) |p| for (0..big) |i| {
                        const at = (y + i) * c.now.w + x;
                        @memcpy(c.now.data[p][at..][0..big], c.old.data[p][at..][0..big]);
                    };
                    continue;
                }
                changed += 1;
                if (packing) c.sent[my * across + mx] = q;
                if (mode == .moved) {
                    if (try k.bit(&m.again, move.x == last.x and move.y == last.y)) move = last else {
                        move.x = last.x + try k.signed(&m.dx, move.x - last.x);
                        move.y = last.y + try k.signed(&m.dy, move.y - last.y);
                    }
                    move = c.held(x, y, move);
                    last = move;
                }
                for (0..3) |p| for ([_][2]usize{ .{ 0, 0 }, .{ 8, 0 }, .{ 0, 8 }, .{ 8, 8 } }) |d|
                    try c.block(packing, k, m, p, x + d[0], y + d[1], if (mode == .moved) move else null, q);
            }
        }
        return changed;
    }

    /// Never outside the last picture, whatever was asked for.
    fn held(c: *const Codec, x: usize, y: usize, m: Move) Move {
        return .{
            .x = std.math.clamp(m.x, -@as(i32, @intCast(x)), @as(i32, @intCast(c.now.w - big - x))),
            .y = std.math.clamp(m.y, -@as(i32, @intCast(y)), @as(i32, @intCast(c.now.h - big - y))),
        };
    }

    fn block(c: *Codec, comptime packing: bool, k: *Coder(packing), m: *Model, p: usize, x: usize, y: usize, move: ?Move, q: u8) !void {
        const kind: usize = @intFromBool(p > 0);
        const guess: Block = if (move) |v|
            c.old.load(p, @intCast(@as(i32, @intCast(x)) + v.x), @intCast(@as(i32, @intCast(y)) + v.y))
        else
            c.around(p, x, y);
        var levels: [64]i32 = @splat(0);
        var end: usize = 0;
        if (packing) {
            const real = c.source.?.load(p, x, y);
            var diff: Block = undefined;
            for (&diff, real, guess) |*d, a, b| d.* = @as(Row, a) - @as(Row, b);
            const t = forward(diff);
            for (zigzag, 0..) |at, i| {
                const step = stepFor(q, p, at);
                const v = t[at / 8][at % 8];
                // Rounds towards zero a little, which saves more than it costs.
                const n: i32 = @intCast(@divTrunc(@as(i32, @intCast(@abs(v))) + @divTrunc(step * (if (move == null) @as(i32, 3) else 2), 8), step));
                levels[i] = @min(n, 32000) * @as(i32, if (v < 0) -1 else 1);
                if (levels[i] != 0) end = i + 1;
            }
        }
        if (!try k.bit(&m.coded[kind][if (move == null) 0 else 1], end > 0)) return c.now.store(p, x, y, guess);
        if (!packing) end = 64;
        var t: Block = @splat(@splat(0));
        var i: usize = 0;
        var before: usize = 1;
        while (i < 64) : (i += 1) {
            // Whether anything is left.
            if (i > 0) if (!try k.bit(&m.more[kind][i], end > i)) break;
            // Zeros up to the next one that counts.
            while (i < 63) : (i += 1) {
                if (!try k.bit(&m.zero[kind][i][before], levels[i] == 0)) break;
                before = 0;
            }
            var v = levels[i];
            if (packing and v == 0) unreachable;
            const band: usize = if (i == 0) 0 else if (i < 10) 1 else 2;
            const n: i32 = @intCast(try k.number(&m.size[kind][band], @abs(v) -| 1) + 1);
            v = if (try k.plain(@intFromBool(v < 0), 1) != 0) -n else n;
            before = if (n > 1) 2 else 1;
            const at = zigzag[i];
            t[at / 8][at % 8] = std.math.clamp(v *| stepFor(q, p, at), -32768, 32767);
        }
        const diff = inverse(t);
        var done: Block = undefined;
        for (&done, diff, guess) |*o, a, b| o.* = @as(Row, a) +% @as(Row, b);
        c.now.store(p, x, y, done);
    }

    /// Continues what is above and to the left.
    fn around(c: *const Codec, p: usize, x: usize, y: usize) Block {
        const w = c.now.w;
        const d = c.now.data[p];
        if (x == 0 and y == 0) return @splat(@splat(128));
        var top: [8]i32 = undefined;
        var side: [8]i32 = undefined;
        for (0..8) |i| {
            if (y > 0) top[i] = d[(y - 1) * w + x + i];
            if (x > 0) side[i] = d[(y + i) * w + x - 1];
        }
        if (x == 0) return @splat(top);
        var out: Block = undefined;
        if (y == 0) {
            for (&out, side) |*r, v| r.* = @splat(v);
            return out;
        }
        const corner: i32 = d[(y - 1) * w + x - 1];
        // Whichever of the edges is flatter leads; flat areas and straight lines come out exact.
        var rough_top: u32 = 0;
        var rough_side: u32 = 0;
        for (0..8) |i| {
            rough_top += @abs(top[i] - corner);
            rough_side += @abs(side[i] - corner);
        }
        for (&out, side) |*r, v| r.* = if (rough_top <= rough_side) @splat(v) else top;
        return out;
    }

    // ------------------------------------------------------------ choosing, only when packing

    fn cost(c: *const Codec, x: usize, y: usize, m: Move, most: u32) u32 {
        const s = c.source.?;
        var sum: u32 = 0;
        const ox: usize = @intCast(@as(i32, @intCast(x)) + m.x);
        const oy: usize = @intCast(@as(i32, @intCast(y)) + m.y);
        for (0..big) |i| {
            const a: @Vector(big, i16) = @as(@Vector(big, u8), s.data[0][(y + i) * s.w + x ..][0..big].*);
            const b: @Vector(big, i16) = @as(@Vector(big, u8), c.old.data[0][(oy + i) * s.w + ox ..][0..big].*);
            sum += @reduce(.Add, @as(@Vector(big, u32), @abs(a - b)));
            if (sum >= most) return sum;
        }
        return sum;
    }

    fn choose(c: *const Codec, x: usize, y: usize, last: Move, q: u8) struct { Mode, Move } {
        const s = c.source.?;
        const known = !c.refine or c.sent[y / big * (s.w / big) + x / big] <= q;
        // Good enough to leave alone, in every colour.
        var worst: u32 = 0;
        var still = known;
        for (0..3) |p| for (0..big) |i| {
            const at = (y + i) * s.w + x;
            if (still and !std.mem.eql(u8, s.data[p][at..][0..big], c.earlier.?.data[p][at..][0..big])) still = false;
            const a: @Vector(big, i16) = @as(@Vector(big, u8), s.data[p][at..][0..big].*);
            const b: @Vector(big, i16) = @as(@Vector(big, u8), c.old.data[p][at..][0..big].*);
            worst = @max(worst, @reduce(.Max, @abs(a - b)));
        };
        if (still or (known and worst <= 3 + @as(u32, q) / 6)) return .{ .same, .{} };
        var best: Move = .{};
        var least = c.cost(x, y, best, std.math.maxInt(u32));
        const enough = big * big;
        const tryOne = struct {
            fn f(codec: *const Codec, px: usize, py: usize, m: Move, b: *Move, l: *u32) void {
                const h = codec.held(px, py, m);
                const v = codec.cost(px, py, h, l.*);
                if (v < l.*) {
                    l.* = v;
                    b.* = h;
                }
            }
        }.f;
        tryOne(c, x, y, last, &best, &least);
        // Scrolling moves things straight up or down, further than anything else does.
        if (least > enough) {
            var d: i32 = 1;
            while (d <= 128 and least > enough) : (d += 1) {
                tryOne(c, x, y, .{ .x = 0, .y = d }, &best, &least);
                tryOne(c, x, y, .{ .x = 0, .y = -d }, &best, &least);
            }
        }
        var reach: i32 = 16;
        while (reach > 0 and least > enough) : (reach = @divTrunc(reach, 2)) {
            const from = best;
            for ([_][2]i32{ .{ -1, 0 }, .{ 1, 0 }, .{ 0, -1 }, .{ 0, 1 }, .{ -1, -1 }, .{ 1, 1 }, .{ -1, 1 }, .{ 1, -1 } }) |d|
                tryOne(c, x, y, .{ .x = from.x + d[0] * reach, .y = from.y + d[1] * reach }, &best, &least);
        }
        // How rough the square is by itself.
        var sum: u32 = 0;
        for (0..big) |i| for (s.data[0][(y + i) * s.w + x ..][0..big]) |v| {
            sum += v;
        };
        const mean: i16 = @intCast(sum / (big * big));
        var rough: u32 = 0;
        for (0..big) |i| {
            const a: @Vector(big, i16) = @as(@Vector(big, u8), s.data[0][(y + i) * s.w + x ..][0..big].*);
            rough += @reduce(.Add, @as(@Vector(big, u32), @abs(a - @as(@Vector(big, i16), @splat(mean)))));
        }
        return if (least < rough + 200) .{ .moved, best } else .{ .fresh, .{} };
    }
};

// ---------------------------------------------------------------- tests

fn sample(px: []u32, w: usize, t: usize) void {
    for (px, 0..) |*p, i| {
        const x = i % w;
        const y = i / w + t * 5;
        const v: u32 = @intCast((x * 2 + y) % 256);
        p.* = if ((y / 9) % 3 == 0 and (x * 7 + y * 13) % 11 < 4) 0xffe0186c else 0xff000000 | v << 16 | (v / 2) << 8 | (255 - v);
    }
}

test "pictures come back close to what they were, and both sides agree" {
    const w, const h = .{ 203, 117 };
    var a: Codec = try .init(w, h);
    defer a.deinit();
    var b: Codec = try .init(w, h);
    defer b.deinit();
    var px: [w * h]u32 = undefined;
    var got: [w * h]u32 = undefined;
    var kept: [w * h]u32 = undefined;
    for (0..6) |t| {
        sample(&px, w, t);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(gpa);
        _ = try a.encode(&px, w, 6, t == 0, &out);
        try b.decode(out.items);
        a.read(&kept);
        b.read(&got);
        try std.testing.expectEqualSlices(u32, &kept, &got);
        var wrong: u64 = 0;
        for (px, got) |x, y| for ([_]u5{ 0, 8, 16 }) |s| {
            const d = @as(i64, x >> s & 255) - @as(i64, y >> s & 255);
            wrong += @intCast(d * d);
        };
        try std.testing.expect(wrong / (w * h * 3) < 60);
    }
    // Nothing moved, so nearly nothing is sent.
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try std.testing.expectEqual(0, try a.encode(&px, w, 6, false, &out));
    try std.testing.expect(out.items.len < 40);
}

test "damaged pictures do no harm" {
    var rnd: std.Random.DefaultPrng = .init(5);
    const r = rnd.random();
    var px: [64 * 48]u32 = undefined;
    sample(&px, 64, 0);
    var a: Codec = try .init(64, 48);
    defer a.deinit();
    var first: std.ArrayList(u8) = .empty;
    defer first.deinit(gpa);
    _ = try a.encode(&px, 64, 10, true, &first);
    sample(&px, 64, 3);
    var second: std.ArrayList(u8) = .empty;
    defer second.deinit(gpa);
    _ = try a.encode(&px, 64, 10, false, &second);
    var b: Codec = try .init(64, 48);
    defer b.deinit();
    for (0..3000) |i| {
        const from = if (i % 2 == 0) first.items else second.items;
        const bad = try gpa.dupe(u8, from[0..r.intRangeAtMost(usize, 0, from.len)]);
        defer gpa.free(bad);
        for (0..r.intRangeAtMost(usize, 0, 6)) |_| if (bad.len > 0) {
            bad[r.uintLessThan(usize, bad.len)] = r.int(u8);
        };
        b.decode(bad) catch {};
    }
    var noise: [500]u8 = undefined;
    for (0..2000) |i| {
        r.bytes(&noise);
        noise[0] = @intCast(i % 2);
        b.decode(&noise) catch {};
    }
}
