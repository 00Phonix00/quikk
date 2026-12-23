//! Sound in voice channels: from the microphone to Opus, and from Opus to the speakers. macOS
//! brings the codec and takes out echo. Knows nothing about people or connections.
const std = @import("std");
const core = @import("core");
const gpa = std.heap.c_allocator;
const sleepMs = core.sys.sleepMs;

const rate = 48_000;
/// 20 ms, sent as one packet.
const chunk = 960;
/// Wait for this much before playing somebody, so small delays go unnoticed.
const cushion = 3 * chunk;
/// More than this means we have fallen behind, and skip ahead.
const too_late = 12 * chunk;
const bitrate: u32 = 32_000;
/// Quieter than this counts as silence, which is not sent.
const quiet = 0.003;
const max_speakers = 24;

// ---------------------------------------------------------------- what macOS offers

const Status = i32;
const Format = extern struct {
    rate: f64 = rate,
    id: u32,
    flags: u32 = 0,
    bytes_per_packet: u32 = 0,
    frames_per_packet: u32,
    bytes_per_frame: u32 = 0,
    channels: u32 = 1,
    bits: u32 = 0,
    reserved: u32 = 0,
};
const pcm: Format = .{ .id = code("lpcm"), .flags = 1 | 8, .bytes_per_packet = 4, .frames_per_packet = 1, .bytes_per_frame = 4, .bits = 32 };
const opus: Format = .{ .id = code("opus"), .frames_per_packet = chunk };
const Buffers = extern struct { count: u32 = 1, channels: u32 align(8) = 1, bytes: u32, data: ?*anyopaque };
const Packet = extern struct { start: i64 = 0, frames: u32 = 0, bytes: u32 };
const Component = extern struct { type: u32, subtype: u32, maker: u32, flags: u32 = 0, mask: u32 = 0 };
const Render = *const fn (?*anyopaque, *u32, *const anyopaque, u32, u32, ?*Buffers) callconv(.c) Status;
const Callback = extern struct { call: Render, context: ?*anyopaque = null };
const Unit = *opaque {};
const Converter = *opaque {};
const Input = *const fn (Converter, *u32, *Buffers, ?*?*const Packet, ?*anyopaque) callconv(.c) Status;

extern "c" fn AudioComponentFindNext(after: ?*anyopaque, wanted: *const Component) ?*anyopaque;
extern "c" fn AudioComponentInstanceNew(component: *anyopaque, out: *?Unit) Status;
extern "c" fn AudioComponentInstanceDispose(unit: Unit) Status;
extern "c" fn AudioUnitSetProperty(unit: Unit, id: u32, scope: u32, element: u32, data: *const anyopaque, size: u32) Status;
extern "c" fn AudioUnitInitialize(unit: Unit) Status;
extern "c" fn AudioUnitUninitialize(unit: Unit) Status;
extern "c" fn AudioOutputUnitStart(unit: Unit) Status;
extern "c" fn AudioOutputUnitStop(unit: Unit) Status;
extern "c" fn AudioUnitRender(unit: Unit, flags: *u32, time: *const anyopaque, element: u32, frames: u32, data: *Buffers) Status;
extern "c" fn AudioConverterNew(from: *const Format, to: *const Format, out: *?Converter) Status;
extern "c" fn AudioConverterDispose(converter: Converter) Status;
extern "c" fn AudioConverterSetProperty(converter: Converter, id: u32, size: u32, data: *const anyopaque) Status;
extern "c" fn AudioConverterFillComplexBuffer(converter: Converter, input: Input, context: ?*anyopaque, packets: *u32, out: *Buffers, described: ?*Packet) Status;

fn code(comptime text: *const [4]u8) u32 {
    return std.mem.readInt(u32, text, .big);
}
fn check(s: Status) !void {
    if (s != 0) return error.SoundFailed;
}

// ---------------------------------------------------------------- codec

const Feed = struct {
    buffers: Buffers,
    units: u32,
    packet: ?Packet = null,

    /// Hands over what there is, once.
    fn next(_: Converter, count: *u32, out: *Buffers, described: ?*?*const Packet, context: ?*anyopaque) callconv(.c) Status {
        const f: *Feed = @ptrCast(@alignCast(context.?));
        count.* = f.units;
        out.bytes = 0;
        if (f.units == 0) return 1;
        f.units = 0;
        out.* = f.buffers;
        if (described) |d| if (f.packet) |*p| {
            d.* = p;
        };
        return 0;
    }
};

const Encoder = struct {
    converter: Converter,

    fn init() !Encoder {
        var c: ?Converter = null;
        try check(AudioConverterNew(&pcm, &opus, &c));
        _ = AudioConverterSetProperty(c.?, code("brat"), 4, &bitrate);
        return .{ .converter = c.? };
    }
    fn encode(e: Encoder, in: *[chunk]f32, out: []u8) ![]u8 {
        var feed: Feed = .{ .buffers = .{ .bytes = chunk * 4, .data = in }, .units = chunk };
        var packets: u32 = 1;
        var described: Packet = .{ .bytes = 0 };
        var to: Buffers = .{ .bytes = @intCast(out.len), .data = out.ptr };
        const s = AudioConverterFillComplexBuffer(e.converter, Feed.next, &feed, &packets, &to, &described);
        if (packets == 0) return if (s == 1) out[0..0] else error.SoundFailed;
        return out[0..to.bytes];
    }
};

const Decoder = struct {
    converter: Converter,

    fn init() !Decoder {
        var c: ?Converter = null;
        try check(AudioConverterNew(&opus, &pcm, &c));
        return .{ .converter = c.? };
    }
    fn decode(d: Decoder, in: []const u8, out: *[chunk]f32) ![]f32 {
        var feed: Feed = .{ .buffers = .{ .bytes = @intCast(in.len), .data = @constCast(in.ptr) }, .units = 1, .packet = .{ .bytes = @intCast(in.len) } };
        var frames: u32 = chunk;
        var to: Buffers = .{ .bytes = chunk * 4, .data = out };
        const s = AudioConverterFillComplexBuffer(d.converter, Feed.next, &feed, &frames, &to, null);
        if (s != 0 and s != 1) return error.SoundFailed;
        return out[0..frames];
    }
};

/// One thread writes, another reads, and neither ever waits. The sound card cannot.
const Ring = struct {
    const size = 1 << 15;
    data: [size]f32 = undefined,
    in: std.atomic.Value(u32) = .init(0),
    out: std.atomic.Value(u32) = .init(0),

    fn len(r: *const Ring) u32 {
        return r.in.load(.acquire) -% r.out.load(.acquire);
    }
    fn write(r: *Ring, from: []const f32) void {
        const at = r.in.load(.monotonic);
        if (size - r.len() < from.len) return;
        for (from, 0..) |x, i| r.data[(at +% @as(u32, @intCast(i))) % size] = x;
        r.in.store(at +% @as(u32, @intCast(from.len)), .release);
    }
    /// Adds what there is onto \`to\`, or replaces it.
    fn read(r: *Ring, to: []f32, comptime add: bool) usize {
        const at = r.out.load(.monotonic);
        const n = @min(r.len(), to.len);
        for (to[0..n], 0..) |*x, i| {
            const y = r.data[(at +% @as(u32, @intCast(i))) % size];
            x.* = if (add) x.* + y else y;
        }
        r.out.store(at +% @as(u32, @intCast(n)), .release);
        return n;
    }
    fn skipTo(r: *Ring, left: u32) void {
        const have = r.len();
        if (have > left) _ = r.out.fetchAdd(have - left, .acq_rel);
    }
};

// ---------------------------------------------------------------- the running engine

const Speaker = struct {
    who: [32]u8,
    decoder: Decoder,
    ring: Ring = .{},
    /// Only the playing side touches this.
    going: bool = false,
    heard_at: std.atomic.Value(i64) = .init(0),
};

pub const Options = struct {
    /// Receives each packet to send.
    send: *const fn (packet: []const u8) void,
    /// Called when somebody starts or stops speaking.
    changed: *const fn () void,
    /// A tone instead of the microphone, and nothing on the speakers.
    pretend: bool = false,
};

pub var muted: std.atomic.Value(bool) = .init(false);
pub var deafened: std.atomic.Value(bool) = .init(false);
pub const Trouble = enum(u8) { none, no_device, no_microphone };
pub var trouble: std.atomic.Value(Trouble) = .init(.none);

var options: Options = undefined;
var on: std.atomic.Value(bool) = .init(false);
var thread: ?std.Thread = null;
var unit: ?Unit = null;
var microphone: Ring = .{};
var speakers: [max_speakers]std.atomic.Value(?*Speaker) = @splat(.init(null));
/// Guards adding and removing speakers. The playing side never takes it.
var lock: core.sys.Mutex = .{};
var spoke_at: std.atomic.Value(i64) = .init(0);
/// Loudness of what was last played, for tests.
var played: std.atomic.Value(u32) = .init(0);

pub fn start(o: Options) void {
    stop();
    options = o;
    trouble.store(.none, .monotonic);
    on.store(true, .release);
    // Getting hold of the sound card takes a while.
    thread = std.Thread.spawn(.{}, work, .{}) catch null;
}

pub fn stop() void {
    on.store(false, .release);
    if (thread) |t| t.join();
    thread = null;
}

fn remember(when: *std.atomic.Value(i64)) void {
    const now = core.sys.now();
    const was = when.swap(now, .monotonic);
    if (now - was > 400) options.changed();
}

/// Whether this person made a sound just now. Null asks about ourselves.
pub fn speaking(who: ?[32]u8) bool {
    if (!on.load(.acquire)) return false;
    const now = core.sys.now();
    const id = who orelse return now - spoke_at.load(.monotonic) < 400;
    return spokeAfter(id, now - 400);
}

fn spokeAfter(id: [32]u8, when: i64) bool {
    lock.lock();
    defer lock.unlock();
    for (&speakers) |*slot| if (slot.load(.acquire)) |s| {
        if (std.mem.eql(u8, &s.who, &id)) return s.heard_at.load(.monotonic) > when;
    };
    return false;
}

/// Takes a packet from somebody else.
pub fn hear(who: [32]u8, packet: []const u8) void {
    if (deafened.load(.monotonic)) return;
    lock.lock();
    defer lock.unlock();
    if (!on.load(.acquire)) return;
    const s = for (&speakers) |*slot| {
        const s = slot.load(.monotonic) orelse continue;
        if (std.mem.eql(u8, &s.who, &who)) break s;
    } else for (&speakers) |*slot| {
        // Somebody long silent makes room. The playing side has nothing left to read there.
        const s = slot.load(.monotonic) orelse continue;
        if (core.sys.now() - s.heard_at.load(.monotonic) < 30_000) continue;
        const decoder = Decoder.init() catch return;
        _ = AudioConverterDispose(s.decoder.converter);
        s.decoder = decoder;
        s.who = who;
        break s;
    } else blk: {
        const slot = for (&speakers) |*slot| {
            if (slot.load(.monotonic) == null) break slot;
        } else return;
        const s = gpa.create(Speaker) catch return;
        s.* = .{ .who = who, .decoder = Decoder.init() catch return gpa.destroy(s) };
        slot.store(s, .release);
        break :blk s;
    };
    var out: [chunk]f32 = undefined;
    s.ring.write(s.decoder.decode(packet, &out) catch return);
    remember(&s.heard_at);
}

fn work() void {
    const encoder = Encoder.init() catch return trouble.store(.no_device, .monotonic);
    defer _ = AudioConverterDispose(encoder.converter);
    if (!options.pretend) open() catch {
        trouble.store(.no_device, .monotonic);
        options.changed();
    };
    var phase: f32 = 0;
    var silent_for: u32 = 0;
    var dead_for: u32 = 0;
    var was_speaking = false;
    while (on.load(.acquire)) {
        if (options.pretend) {
            var tone: [chunk]f32 = undefined;
            for (&tone) |*x| {
                x.* = 0.2 * @sin(phase);
                phase = @mod(phase + 2 * std.math.pi * 440.0 / @as(f32, rate), 2 * std.math.pi);
            }
            microphone.write(&tone);
            var out: [chunk]f32 = undefined;
            mix(&out);
            played.store(@bitCast(loudness(&out)), .monotonic);
            sleepMs(20);
        } else if (microphone.len() < chunk) sleepMs(4);
        // The interface shows who is speaking, so it has to know when they stop.
        const now_speaking = anybody();
        if (was_speaking and !now_speaking) options.changed();
        was_speaking = now_speaking;
        if (microphone.len() < chunk) continue;

        var in: [chunk]f32 = undefined;
        _ = microphone.read(&in, false);
        const loud = loudness(&in);
        // Without permission macOS sends perfect silence.
        dead_for = if (loud == 0) dead_for + 1 else 0;
        const heard: Trouble = if (dead_for > 150) .no_microphone else .none;
        if (heard != trouble.load(.monotonic)) {
            trouble.store(heard, .monotonic);
            options.changed();
        }
        silent_for = if (loud < quiet) silent_for + 1 else 0;
        if (muted.load(.monotonic) or silent_for > 25) continue;
        var out: [1500]u8 = undefined;
        const packet = encoder.encode(&in, &out) catch continue;
        if (packet.len == 0) continue;
        options.send(packet);
        if (loud >= quiet) remember(&spoke_at);
    }
    if (unit) |x| {
        _ = AudioOutputUnitStop(x);
        _ = AudioUnitUninitialize(x);
        _ = AudioComponentInstanceDispose(x);
        unit = null;
    }
    lock.lock();
    defer lock.unlock();
    for (&speakers) |*slot| if (slot.swap(null, .acq_rel)) |s| {
        _ = AudioConverterDispose(s.decoder.converter);
        gpa.destroy(s);
    };
    microphone.skipTo(0);
}

fn anybody() bool {
    const now = core.sys.now();
    if (now - spoke_at.load(.monotonic) < 400) return true;
    for (&speakers) |*slot| if (slot.load(.acquire)) |s| {
        if (now - s.heard_at.load(.monotonic) < 400) return true;
    };
    return false;
}

fn loudness(x: []const f32) f32 {
    var sum: f32 = 0;
    for (x) |y| sum += y * y;
    return @sqrt(sum / @as(f32, @floatFromInt(x.len)));
}

fn mix(out: []f32) void {
    @memset(out, 0);
    const off = deafened.load(.monotonic);
    for (&speakers) |*slot| if (slot.load(.acquire)) |s| {
        if (off) {
            s.ring.skipTo(0);
            continue;
        }
        if (s.ring.len() > too_late) s.ring.skipTo(cushion);
        if (!s.going) s.going = s.ring.len() >= cushion;
        if (s.going and s.ring.read(out, true) < out.len) s.going = false;
    };
    for (out) |*x| x.* = std.math.clamp(x.*, -1, 1);
}

fn open() !void {
    const wanted: Component = .{ .type = code("auou"), .subtype = code("vpio"), .maker = code("appl") };
    const found = AudioComponentFindNext(null, &wanted) orelse return error.SoundFailed;
    var got: ?Unit = null;
    try check(AudioComponentInstanceNew(found, &got));
    const x = got.?;
    errdefer _ = AudioComponentInstanceDispose(x);
    const input, const output = .{ 1, 0 };
    // What the microphone gives us and what we give the speakers.
    try check(AudioUnitSetProperty(x, 8, 2, input, &pcm, @sizeOf(Format)));
    try check(AudioUnitSetProperty(x, 8, 1, output, &pcm, @sizeOf(Format)));
    try check(AudioUnitSetProperty(x, 2005, 0, input, &Callback{ .call = captured }, @sizeOf(Callback)));
    try check(AudioUnitSetProperty(x, 23, 1, output, &Callback{ .call = wantsSound }, @sizeOf(Callback)));
    unit = x;
    errdefer unit = null;
    try check(AudioUnitInitialize(x));
    try check(AudioOutputUnitStart(x));
}

fn captured(_: ?*anyopaque, flags: *u32, time: *const anyopaque, element: u32, frames: u32, _: ?*Buffers) callconv(.c) Status {
    var data: [4096]f32 = undefined;
    if (frames > data.len) return 0;
    var to: Buffers = .{ .bytes = frames * 4, .data = &data };
    const s = AudioUnitRender(unit orelse return 0, flags, time, element, frames, &to);
    if (s == 0) microphone.write(data[0..frames]);
    return s;
}

fn wantsSound(_: ?*anyopaque, _: *u32, _: *const anyopaque, _: u32, frames: u32, out: ?*Buffers) callconv(.c) Status {
    const to = out orelse return 0;
    const data: [*]f32 = @ptrCast(@alignCast(to.data orelse return 0));
    mix(data[0..frames]);
    return 0;
}

// ---------------------------------------------------------------- tests

var sent: std.atomic.Value(u32) = .init(0);
fn loop(packet: []const u8) void {
    _ = sent.fetchAdd(1, .monotonic);
    hear(@splat(1), packet);
}
fn nothing() void {}

test "a tone survives the trip and comes out as loud" {
    const e: Encoder = try .init();
    const d: Decoder = try .init();
    var before: f32, var after: f32, var bytes: usize, var crossings: usize = .{ 0, 0, 0, 0 };
    var last: f32 = 0;
    for (0..50) |i| {
        var in: [chunk]f32 = undefined;
        for (&in, 0..) |*x, j| x.* = 0.2 * @sin(2 * std.math.pi * 440.0 * @as(f32, @floatFromInt(i * chunk + j)) / @as(f32, rate));
        before = loudness(&in);
        var packed_: [1500]u8 = undefined;
        const p = try e.encode(&in, &packed_);
        if (p.len == 0) continue;
        bytes += p.len;
        var out: [chunk]f32 = undefined;
        const got = try d.decode(p, &out);
        if (i < 25) continue;
        after = loudness(got);
        for (got) |x| {
            if (last < 0 and x >= 0) crossings += 1;
            last = x;
        }
    }
    try std.testing.expectApproxEqAbs(before, after, 0.03);
    // Half a second of 440 Hz.
    try std.testing.expect(crossings > 210 and crossings < 230);
    try std.testing.expect(bytes < 8000);
}

test "the engine sends, plays, mutes and deafens" {
    start(.{ .send = loop, .changed = nothing, .pretend = true });
    defer stop();
    sleepMs(700);
    try std.testing.expect(sent.load(.monotonic) > 15);
    try std.testing.expect(speaking(null) and speaking(@splat(1)));
    try std.testing.expectApproxEqAbs(@as(f32, 0.141), @as(f32, @bitCast(played.load(.monotonic))), 0.03);
    deafened.store(true, .monotonic);
    sleepMs(100);
    try std.testing.expectEqual(0, played.load(.monotonic));
    deafened.store(false, .monotonic);
    muted.store(true, .monotonic);
    sleepMs(100);
    const count = sent.load(.monotonic);
    sleepMs(500);
    try std.testing.expectEqual(count, sent.load(.monotonic));
    try std.testing.expect(!speaking(null) and !speaking(@splat(1)));
    muted.store(false, .monotonic);
}
