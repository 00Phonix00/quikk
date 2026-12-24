//! Sound in voice channels: from the microphone to packets, and from packets to the speakers.
//! Knows nothing about people or connections.
const std = @import("std");
const core = @import("core");
pub const audio = @import("audio.zig");
const voice = core.voice;
const gpa = std.heap.c_allocator;
const sleepMs = core.sys.sleepMs;

const rate = 48_000;
/// 20 ms, sent as one packet.
const chunk = voice.chunk;
/// Wait for this much before playing somebody, so small delays go unnoticed.
const cushion = 3 * chunk;
/// More than this means we have fallen behind, and skip ahead.
const too_late = 12 * chunk;
/// Quieter than this counts as silence, which is not sent.
const quiet = 0.003;
const max_speakers = 24;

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
    fn read(r: *Ring, to: []f32, comptime add: bool, gain: f32) usize {
        const at = r.out.load(.monotonic);
        const n = @min(r.len(), to.len);
        for (to[0..n], 0..) |*x, i| {
            const y = r.data[(at +% @as(u32, @intCast(i))) % size];
            x.* = if (add) x.* + y * gain else y;
        }
        r.out.store(at +% @as(u32, @intCast(n)), .release);
        return n;
    }
    fn fromMicrophone(x: []const f32) void {
        microphone.write(x);
    }
    fn skipTo(r: *Ring, left: u32) void {
        const have = r.len();
        if (have > left) _ = r.out.fetchAdd(have - left, .acq_rel);
    }
};

// ---------------------------------------------------------------- the running engine

const Speaker = struct {
    who: [32]u8,
    decoder: voice.Decoder = .{},
    ring: Ring = .{},
    /// Only the playing side touches this.
    going: bool = false,
    heard_at: std.atomic.Value(i64) = .init(0),
    gain: std.atomic.Value(f32) = .init(1),
};

pub const Options = struct {
    /// Receives a packet to send every 20 ms, for as long as the call lasts. Empty ones are silence.
    send: *const fn (packet: []const u8) void,
    /// Called when somebody starts or stops speaking.
    changed: *const fn () void,
    /// Whether the person holds the key to talk. Null when they need none.
    talks: *const fn () ?bool = always,
    /// A tone instead of the microphone, and nothing on the speakers.
    pretend: bool = false,
};

fn always() ?bool {
    return null;
}

pub var muted: std.atomic.Value(bool) = .init(false);
pub var deafened: std.atomic.Value(bool) = .init(false);
pub const Trouble = enum(u8) { none, no_device, no_microphone };
pub var trouble: std.atomic.Value(Trouble) = .init(.none);

var options: Options = undefined;
var on: std.atomic.Value(bool) = .init(false);
var thread: ?std.Thread = null;
var sender: ?std.Thread = null;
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
    sender = std.Thread.spawn(.{}, pace, .{}) catch null;
}

pub fn stop() void {
    on.store(false, .release);
    if (thread) |t| t.join();
    thread = null;
    if (sender) |t| t.join();
    sender = null;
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

/// Whether anything ever came from them in this call.
pub fn known(id: [32]u8) bool {
    return spokeAfter(id, 0);
}

/// People who are louder or quieter for us than they are. Guarded by `lock`.
var gains: std.AutoHashMapUnmanaged([32]u8, f32) = .empty;
pub fn setGain(who: [32]u8, gain: f32) void {
    lock.lock();
    defer lock.unlock();
    gains.put(gpa, who, gain) catch return;
    for (&speakers) |*slot| if (slot.load(.acquire)) |s| {
        if (std.mem.eql(u8, &s.who, &who)) s.gain.store(gain, .monotonic);
    };
}

/// The sound of somebody's computer comes next to their voice, under a name of its own.
pub fn ofScreen(who: [32]u8) [32]u8 {
    var out = who;
    for (&out) |*b| b.* = ~b.*;
    return out;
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
        s.decoder = .{};
        s.who = who;
        s.gain.store(gains.get(who) orelse 1, .monotonic);
        break s;
    } else blk: {
        const slot = for (&speakers) |*slot| {
            if (slot.load(.monotonic) == null) break slot;
        } else return;
        const s = gpa.create(Speaker) catch return;
        s.* = .{ .who = who, .gain = .init(gains.get(who) orelse 1) };
        slot.store(s, .release);
        break :blk s;
    };
    var out: [chunk]f32 = undefined;
    s.decoder.decode(packet, &out);
    s.ring.write(&out);
    remember(&s.heard_at);
}

/// Packets on their way from the microphone to the clock below.
const Queue = struct {
    const room = 6;
    lock: core.sys.Mutex = .{},
    packets: [room][voice.max_packet]u8 = undefined,
    lens: [room]usize = undefined,
    first: usize = 0,
    count: usize = 0,
    /// Two have to wait before the first leaves, since microphones are not that regular.
    going: bool = false,

    fn put(q: *Queue, packet: []const u8) void {
        q.lock.lock();
        defer q.lock.unlock();
        // The clock of the sound card may be the faster one.
        if (q.count == room) {
            q.first = (q.first + 1) % room;
            q.count -= 1;
        }
        const at = (q.first + q.count) % room;
        @memcpy(q.packets[at][0..packet.len], packet);
        q.lens[at] = packet.len;
        q.count += 1;
        if (q.count >= 2) q.going = true;
    }
    /// The next packet, or nothing, which is silence.
    fn take(q: *Queue, to: *[voice.max_packet]u8) []const u8 {
        q.lock.lock();
        defer q.lock.unlock();
        if (q.count == 0) q.going = false;
        if (!q.going) return &.{};
        const packet = q.packets[q.first][0..q.lens[q.first]];
        @memcpy(to[0..packet.len], packet);
        q.first = (q.first + 1) % room;
        q.count -= 1;
        return to[0..packet.len];
    }
};
var queue: Queue = .{};

/// Sends something every 20 ms, whether anybody talks or not. If it stopped in between, relays
/// could tell from that alone who talks and when.
fn pace() void {
    queue = .{};
    var due = core.sys.now();
    while (on.load(.acquire)) {
        const now = core.sys.now();
        if (now < due) {
            sleepMs(@intCast(@min(20, due - now)));
            continue;
        }
        // After the computer slept, or its clock was set, nothing has to be made up for.
        due = if (now - due > 200) now + 20 else due + 20;
        var packet: [voice.max_packet]u8 = undefined;
        options.send(queue.take(&packet));
    }
}

fn work() void {
    var encoder: voice.Encoder = .{};
    if (!options.pretend) audio.open(.{ .heard = Ring.fromMicrophone, .wanted = mix }) catch {
        trouble.store(.no_device, .monotonic);
        options.changed();
    };
    var phase: f32 = 0;
    var silent_for: u32 = 0;
    var dead_for: u32 = 0;
    var was_speaking = false;
    var held_at: i64 = 0;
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
        _ = microphone.read(&in, false, 1);
        const loud = loudness(&in);
        // Without permission macOS sends perfect silence.
        dead_for = if (loud == 0) dead_for + 1 else 0;
        const heard: Trouble = if (dead_for > 150) .no_microphone else .none;
        if (heard != trouble.load(.monotonic)) {
            trouble.store(heard, .monotonic);
            options.changed();
        }
        silent_for = if (loud < quiet) silent_for + 1 else 0;
        // The end of a word may come after the key.
        if (options.talks()) |down| if (down) {
            held_at = core.sys.now();
        } else if (core.sys.now() - held_at > 250) continue;
        if (muted.load(.monotonic) or silent_for > 25) continue;
        var out: [voice.max_packet]u8 = undefined;
        queue.put(encoder.encode(&in, &out));
        if (loud >= quiet) remember(&spoke_at);
    }
    if (!options.pretend) audio.close();
    lock.lock();
    defer lock.unlock();
    for (&speakers) |*slot| if (slot.swap(null, .acq_rel)) |s| {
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
        if (s.going and s.ring.read(out, true, s.gain.load(.monotonic)) < out.len) s.going = false;
    };
    for (out) |*x| x.* = std.math.clamp(x.*, -1, 1);
}

// ---------------------------------------------------------------- tests

var sent: std.atomic.Value(u32) = .init(0);
var ticks: std.atomic.Value(u32) = .init(0);
fn loop(packet: []const u8) void {
    _ = ticks.fetchAdd(1, .monotonic);
    if (packet.len == 0) return;
    _ = sent.fetchAdd(1, .monotonic);
    hear(@splat(1), packet);
}
fn nothing() void {}

test "the engine sends, plays, mutes and deafens" {
    start(.{ .send = loop, .changed = nothing, .pretend = true });
    defer stop();
    // Busy computers take their time.
    const soon = struct {
        fn soon(f: *const fn () bool) !void {
            for (0..100) |_| {
                if (f()) return;
                sleepMs(50);
            }
            return error.TooLate;
        }
        fn sending() bool {
            return sent.load(.monotonic) > 15;
        }
        fn both() bool {
            return speaking(null) and speaking(@splat(1));
        }
        fn neither() bool {
            return !speaking(null) and !speaking(@splat(1));
        }
        fn playing() bool {
            return @abs(@as(f32, @bitCast(played.load(.monotonic))) - 0.141) < 0.03;
        }
        fn silent() bool {
            return played.load(.monotonic) == 0;
        }
    };
    try soon.soon(soon.sending);
    try soon.soon(soon.both);
    try soon.soon(soon.playing);
    setGain(@splat(1), 0);
    try soon.soon(soon.silent);
    setGain(@splat(1), 1);
    try soon.soon(soon.playing);
    deafened.store(true, .monotonic);
    try soon.soon(soon.silent);
    deafened.store(false, .monotonic);
    muted.store(true, .monotonic);
    try soon.soon(soon.neither);
    const count = sent.load(.monotonic);
    // As much leaves as when somebody talks. A computer that stood still for a moment does not
    // make up for it, so not every second has to be a good one.
    const steady = for (0..8) |_| {
        const before = ticks.load(.monotonic);
        const began = core.sys.now();
        sleepMs(1000);
        const due: i64 = @divTrunc(core.sys.now() - began, 20);
        if (@abs(@as(i64, ticks.load(.monotonic) - before) - due) <= 3) break true;
    } else false;
    try std.testing.expect(steady);
    try std.testing.expectEqual(count, sent.load(.monotonic));
    muted.store(false, .monotonic);
}
