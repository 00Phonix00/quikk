//! Quikk's own way of packing speech, the same on every system. 20 ms at a time go through a
//! cosine transform that overlaps with the last one; loud parts of the spectrum are sent with
//! as much detail as fits, and quiet ones only by how loud they are.
//!
//! A packet needs nothing from the ones before it, except to blend in with the last.
const std = @import("std");
const codec = @import("codec.zig");
const Prob = codec.Prob;

/// 20 ms at 48 kHz.
pub const chunk = 960;
/// Fits into what `node.speak` pads every packet to.
pub const max_packet = 158;

/// Where bands begin, in steps of 25 Hz. Narrow where ears are precise. Ends at 16 kHz.
const edges = [_]u16{ 0, 4, 8, 12, 16, 20, 24, 28, 32, 36, 42, 48, 56, 64, 74, 86, 100, 116, 136, 160, 188, 220, 260, 308, 364, 432, 520, 640 };
const bands = edges.len - 1;
const used = edges[bands];

/// Loudness in steps of 1.5 dB.
const loud_step = 0.25;
const loud_low = 0;

const Half = [chunk]f32;

// ---------------------------------------------------------------- transform

const n_fft = chunk / 2;
const factors = [_]usize{ 2, 2, 2, 2, 2, 3, 5 };
const C = struct {
    r: f32,
    i: f32,
    inline fn mul(a: C, b: C) C {
        return .{ .r = a.r * b.r - a.i * b.i, .i = a.r * b.i + a.i * b.r };
    }
    inline fn add(a: C, b: C) C {
        return .{ .r = a.r + b.r, .i = a.i + b.i };
    }
};

const Tables = struct {
    window: [chunk * 2]f32,
    twist: [n_fft]C,
    turns: [n_fft]C,
};
var tables: Tables = undefined;
var ready: std.atomic.Value(u8) = .init(0);

fn prepare() *const Tables {
    if (ready.load(.acquire) == 2) return &tables;
    if (ready.cmpxchgStrong(0, 1, .acq_rel, .acquire) == null) {
        const pi = std.math.pi;
        for (&tables.window, 0..) |*w, i| {
            const s = @sin(pi * (@as(f64, @floatFromInt(i)) + 0.5) / (2 * chunk));
            w.* = @floatCast(@sin(pi / 2.0 * s * s));
        }
        for (&tables.twist, 0..) |*t, i| {
            const a = -2 * pi * (@as(f64, @floatFromInt(i)) + 0.125) / (2 * chunk);
            t.* = .{ .r = @floatCast(@cos(a)), .i = @floatCast(@sin(a)) };
        }
        for (&tables.turns, 0..) |*t, i| {
            const a = -2 * pi * @as(f64, @floatFromInt(i)) / n_fft;
            t.* = .{ .r = @floatCast(@cos(a)), .i = @floatCast(@sin(a)) };
        }
        ready.store(2, .release);
    }
    while (ready.load(.acquire) != 2) std.atomic.spinLoopHint();
    return &tables;
}

fn fft(t: *const Tables, in: []const C, step: usize, out: []C, comptime at: usize) void {
    if (at == factors.len) {
        out[0] = in[0];
        return;
    }
    const f = factors[at];
    const m = out.len / f;
    for (0..f) |k| fft(t, in[k * step ..], step * f, out[k * m ..][0..m], at + 1);
    for (0..m) |k| {
        var parts: [f]C = undefined;
        for (0..f) |j| parts[j] = out[j * m + k].mul(t.turns[j * k * step % n_fft]);
        for (0..f) |j| {
            var sum = parts[0];
            for (1..f) |l| sum = sum.add(parts[l].mul(t.turns[j * l * (n_fft / f) % n_fft]));
            out[j * m + k] = sum;
        }
    }
}

/// Turns two chunks into the spectrum of their middle.
fn forward(t: *const Tables, x: *const [chunk * 2]f32, out: *Half) void {
    const n = chunk;
    var w: [n * 2]f32 = undefined;
    for (&w, x, t.window) |*o, a, b| o.* = a * b;
    var folded: Half = undefined;
    for (0..n / 2) |i| {
        folded[i] = -w[3 * n / 2 - 1 - i] - w[3 * n / 2 + i];
        folded[n / 2 + i] = w[i] - w[n - 1 - i];
    }
    dct4(t, &folded, out);
}
/// Gives two chunks to be added to their neighbours.
fn backward(t: *const Tables, in: *const Half, out: *[chunk * 2]f32) void {
    const n = chunk;
    var y: Half = undefined;
    dct4(t, in, &y);
    for (0..n / 2) |i| {
        out[i] = y[n / 2 + i];
        out[n - 1 - i] = -y[n / 2 + i];
        out[3 * n / 2 - 1 - i] = -y[i];
        out[3 * n / 2 + i] = -y[i];
    }
    for (out, t.window) |*o, w| o.* *= w;
}
fn dct4(t: *const Tables, in: *const Half, out: *Half) void {
    const n = chunk;
    var a: [n_fft]C = undefined;
    var b: [n_fft]C = undefined;
    for (&a, 0..) |*x, i| x.* = (C{ .r = in[2 * i], .i = in[n - 1 - 2 * i] }).mul(t.twist[i]);
    fft(t, &a, 1, &b, 0);
    const scale: f32 = @sqrt(2.0 / @as(f32, n));
    for (b, 0..) |x, i| {
        const y = x.mul(t.twist[i]);
        out[2 * i] = y.r * scale;
        out[n - 1 - 2 * i] = -y.i * scale;
    }
}

// ---------------------------------------------------------------- packing

const Model = struct {
    /// How far a band's loudness is from what was expected: not at all, which way, how much.
    far: [3][14]Prob = @splat(startNumber(&.{ 700, 1000, 1100 })),
    down: [3]Prob = @splat(1024),
    zero: [2][8]Prob = @splat(.{ 1850, 1500, 1150, 850, 650, 480, 330, 200 }),
    size: [8][14]Prob = .{
        startNumber(&.{ 1750, 1500 }), startNumber(&.{ 1650, 1400 }), startNumber(&.{ 1500, 1300 }), startNumber(&.{ 1300, 1200 }),
        startNumber(&.{ 1100, 1100 }), startNumber(&.{ 900, 1000 }),  startNumber(&.{ 700, 900 }),   startNumber(&.{ 400, 500 }),
    },
};
fn startNumber(comptime first: []const Prob) [14]Prob {
    var out: [14]Prob = @splat(first[first.len - 1]);
    @memcpy(out[0..first.len], first);
    return out;
}

/// How coarse each band is, given how loud it is and the detail this packet can afford.
/// Louder bands hide more noise, though not in proportion.
fn stepOf(loud: i32, near: i32, detail: u8) f32 {
    const l = @as(f32, @floatFromInt(@max(loud, near - 16))) * loud_step;
    return @exp2(l * 0.68 + 7.0 - @as(f32, @floatFromInt(detail)) * 0.25);
}

const Shape = struct { loud: [bands]i32 = @splat(0), detail: u8 = 0 };

fn run(comptime packing: bool, k: *codec.Coder(packing), s: *Shape, levels: *[used]i32) !void {
    var m: Model = .{};
    s.detail = @intCast(try k.plain(s.detail, 6));
    var before: i32 = 0;
    for (&s.loud, 0..) |*l, b| {
        // The first is sent as it is; the others as steps from the one before.
        if (b == 0) {
            l.* = @min(@as(i32, @intCast(try k.plain(@intCast(l.* - loud_low), 7))) + loud_low, loud_low + 80);
            before = l.*;
            continue;
        }
        const kind: usize = if (b < 9) 0 else if (b < 18) 1 else 2;
        const d = l.* - before;
        const far: i32 = @intCast(@min(80, try k.number(&m.far[kind], @abs(d))));
        const down = if (far > 0) try k.bit(&m.down[kind], d < 0) else false;
        l.* = std.math.clamp(before + (if (down) -far else far), loud_low, loud_low + 80);
        before = l.*;
    }
    var one: u32 = 0;
    var two: u32 = 0;
    for (0..bands) |b| {
        if (silent(s, b)) {
            if (!packing) for (levels[edges[b]..edges[b + 1]]) |*v| {
                v.* = 0;
            };
            one = 0;
            two = 0;
            continue;
        }
        for (levels[edges[b]..edges[b + 1]]) |*v| {
            const near: usize = @min(7, one * 2 + two);
            const high: usize = @intFromBool(b > 14);
            if (try k.bit(&m.zero[high][near], v.* != 0) == false) v.* = 0 else {
                const n: i32 = @intCast(@min(4000, try k.number(&m.size[near], @abs(v.*) -| 1) + 1));
                v.* = if (try k.plain(@intFromBool(v.* < 0), 1) != 0) -n else n;
            }
            two = one;
            one = @abs(v.*);
        }
    }
}

fn nearOf(s: *const Shape, b: usize) i32 {
    var out = s.loud[b];
    if (b > 0) out = @max(out, s.loud[b - 1]);
    if (b + 1 < bands) out = @max(out, s.loud[b + 1]);
    return out;
}
/// Whether nothing in a band can be loud enough to be sent.
fn silent(s: *const Shape, b: usize) bool {
    const width: f32 = @floatFromInt(edges[b + 1] - edges[b]);
    const peak = @exp2(@as(f32, @floatFromInt(s.loud[b])) * loud_step) * @min(4, @sqrt(width));
    return peak < 0.5 * stepOf(s.loud[b], nearOf(s, b), s.detail);
}

pub const Encoder = struct {
    last: Half = @splat(0),

    pub fn encode(e: *Encoder, in: *const Half, out: *[max_packet]u8) []u8 {
        const t = prepare();
        var both: [chunk * 2]f32 = undefined;
        both[0..chunk].* = e.last;
        both[chunk..].* = in.*;
        e.last = in.*;
        var spectrum: Half = undefined;
        forward(t, &both, &spectrum);
        var s: Shape = .{};
        for (&s.loud, 0..) |*l, b| {
            var sum: f32 = 1e-12;
            for (spectrum[edges[b]..edges[b + 1]]) |x| sum += x * x;
            const rms = @sqrt(sum / @as(f32, @floatFromInt(edges[b + 1] - edges[b]))) * 32768;
            l.* = @intFromFloat(std.math.clamp(@round(@log2(rms) / loud_step), loud_low, loud_low + 80));
        }
        // The most detail that fits.
        var low: u8 = 0;
        var high: u8 = 63;
        var best: usize = 0;
        while (low <= high) {
            const mid = (low + high) / 2;
            var buf: [2048]u8 = undefined;
            const len = tryAt(&spectrum, s, mid, &buf) orelse max_packet + 1;
            if (len <= max_packet) {
                best = len;
                @memcpy(out[0..len], buf[0..len]);
                low = mid + 1;
            } else {
                if (mid == 0) break;
                high = mid - 1;
            }
        }
        return out[0..best];
    }

    fn tryAt(spectrum: *const Half, from: Shape, detail: u8, buf: []u8) ?usize {
        var s = from;
        s.detail = detail;
        var levels: [used]i32 = undefined;
        for (0..bands) |b| {
            const step = stepOf(s.loud[b], nearOf(&s, b), detail);
            for (levels[edges[b]..edges[b + 1]], spectrum[edges[b]..edges[b + 1]]) |*l, x| {
                const v = @abs(x) * 32768 / step;
                const n: i32 = @intFromFloat(@min(4000, v + 0.36));
                l.* = if (x < 0) -n else n;
            }
        }
        var fixed: std.heap.FixedBufferAllocator = .init(buf);
        var list = std.ArrayList(u8).initCapacity(fixed.allocator(), buf.len) catch return null;
        var k: codec.Coder(true) = .{ .c = .{ .out = &list, .gpa = fixed.allocator() } };
        run(true, &k, &s, &levels) catch return null;
        k.c.finish() catch return null;
        // Zeros at the end are what the other side assumes anyway. The first byte is always zero.
        var len = list.items.len;
        while (len > 1 and list.items[len - 1] == 0) len -= 1;
        std.mem.copyForwards(u8, buf[0 .. len - 1], list.items[1..len]);
        return @max(1, len - 1);
    }
};

pub const Decoder = struct {
    tail: Half = @splat(0),
    noise: std.Random.Xoroshiro128 = .init(1),

    pub fn decode(d: *Decoder, in: []const u8, out: *Half) void {
        const t = prepare();
        var whole: [max_packet + 1]u8 = undefined;
        const n = @min(in.len, max_packet);
        whole[0] = 0;
        @memcpy(whole[1..][0..n], in[0..n]);
        var k: codec.Coder(false) = .{ .c = .init(whole[0 .. n + 1]) };
        var s: Shape = .{};
        var levels: [used]i32 = @splat(0);
        run(false, &k, &s, &levels) catch unreachable;
        var spectrum: Half = @splat(0);
        const r = d.noise.random();
        for (0..bands) |b| {
            const step = stepOf(s.loud[b], nearOf(&s, b), s.detail);
            const width: f32 = @floatFromInt(edges[b + 1] - edges[b]);
            const wanted = @exp2(@as(f32, @floatFromInt(s.loud[b])) * loud_step);
            var sum: f32 = 0;
            var empty: f32 = 0;
            for (levels[edges[b]..edges[b + 1]]) |l| {
                const v: f32 = @floatFromInt(l);
                sum += v * v * step * step;
                if (l == 0) empty += 1;
            }
            // What was too quiet to send comes back as noise, as loud as it was.
            const missing = @max(0, wanted * wanted * width - sum);
            const fill = @min(if (empty > 0) @sqrt(missing / empty) else 0, step * 0.36);
            for (spectrum[edges[b]..edges[b + 1]], levels[edges[b]..edges[b + 1]]) |*x, l| {
                const v: f32 = @floatFromInt(l);
                x.* = (if (l != 0) v * step else (r.float(f32) * 2 - 1) * 1.2 * fill) / 32768;
            }
        }
        var both: [chunk * 2]f32 = undefined;
        backward(t, &spectrum, &both);
        for (out, both[0..chunk], d.tail) |*o, a, b| o.* = a + b;
        d.tail = both[chunk..].*;
    }
};

// ---------------------------------------------------------------- tests

test "the transform gives back what it got" {
    const t = prepare();
    var rnd: std.Random.DefaultPrng = .init(1);
    var x: [chunk * 3]f32 = undefined;
    for (&x) |*v| v.* = rnd.random().float(f32) * 2 - 1;
    var a: Half = undefined;
    var b: Half = undefined;
    forward(t, x[0 .. chunk * 2], &a);
    forward(t, x[chunk..], &b);
    var ya: [chunk * 2]f32 = undefined;
    var yb: [chunk * 2]f32 = undefined;
    backward(t, &a, &ya);
    backward(t, &b, &yb);
    for (0..chunk) |i| try std.testing.expectApproxEqAbs(x[chunk + i], ya[chunk + i] + yb[i], 1e-4);
}

test "tones, silence and noise survive, and damage does no harm" {
    var e: Encoder = .{};
    var d: Decoder = .{};
    var rnd: std.Random.DefaultPrng = .init(2);
    const r = rnd.random();
    var in: Half = undefined;
    var out: Half = undefined;
    var buf: [max_packet]u8 = undefined;
    for (0..60) |i| {
        for (&in, 0..) |*v, j| {
            const at: f32 = @floatFromInt(i * chunk + j);
            v.* = switch (i / 20) {
                0 => 0.3 * @sin(at * 0.0576),
                1 => 0,
                else => (r.float(f32) * 2 - 1) * 0.5,
            };
        }
        const p = e.encode(&in, &buf);
        try std.testing.expect(p.len > 0 and p.len <= max_packet);
        d.decode(p, &out);
        var a: f32 = 0;
        var b: f32 = 0;
        for (in, out) |x, y| {
            a += x * x;
            b += y * y;
        }
        if (i % 20 > 2) try std.testing.expect(if (i / 20 == 1) b < 1e-3 else b > a * 0.3 and b < a * 1.5);
    }
    for (0..3000) |_| {
        const len = r.uintAtMost(usize, max_packet);
        r.bytes(buf[0..len]);
        d.decode(buf[0..len], &out);
        for (out) |x| try std.testing.expect(std.math.isFinite(x));
    }
}
