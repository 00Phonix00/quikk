//! The microphone and the speakers, as mono 32-bit samples at 48 kHz, on each system.
const std = @import("std");
const builtin = @import("builtin");

const rate = 48_000;
pub const Use = struct {
    /// Called with what the microphone heard, on a thread of its own.
    heard: *const fn (x: []const f32) void,
    /// Fills in what the speakers should play next, on a thread of its own.
    wanted: *const fn (out: []f32) void,
};
var use: Use = undefined;

const system = switch (builtin.os.tag) {
    .macos => mac,
    .windows => windows,
    .linux => linux,
    else => @compileError("no sound here"),
};

pub fn open(u: Use) !void {
    use = u;
    try system.open();
}
pub const close = system.close;

/// macOS also takes out echo.
const mac = struct {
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
    const Buffers = extern struct { count: u32 = 1, channels: u32 align(8) = 1, bytes: u32, data: ?*anyopaque };
    const Component = extern struct { type: u32, subtype: u32, maker: u32, flags: u32 = 0, mask: u32 = 0 };
    const Render = *const fn (?*anyopaque, *u32, *const anyopaque, u32, u32, ?*Buffers) callconv(.c) Status;
    const Callback = extern struct { call: Render, context: ?*anyopaque = null };
    const Unit = *opaque {};

    extern "c" fn AudioComponentFindNext(after: ?*anyopaque, wanted: *const Component) ?*anyopaque;
    extern "c" fn AudioComponentInstanceNew(component: *anyopaque, out: *?Unit) Status;
    extern "c" fn AudioComponentInstanceDispose(unit: Unit) Status;
    extern "c" fn AudioUnitSetProperty(unit: Unit, id: u32, scope: u32, element: u32, data: *const anyopaque, size: u32) Status;
    extern "c" fn AudioUnitInitialize(unit: Unit) Status;
    extern "c" fn AudioUnitUninitialize(unit: Unit) Status;
    extern "c" fn AudioOutputUnitStart(unit: Unit) Status;
    extern "c" fn AudioOutputUnitStop(unit: Unit) Status;
    extern "c" fn AudioUnitRender(unit: Unit, flags: *u32, time: *const anyopaque, element: u32, frames: u32, data: *Buffers) Status;

    var unit: ?Unit = null;

    fn code(comptime text: *const [4]u8) u32 {
        return std.mem.readInt(u32, text, .big);
    }
    fn check(s: Status) !void {
        if (s != 0) return error.SoundFailed;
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
    fn close() void {
        const x = unit orelse return;
        _ = AudioOutputUnitStop(x);
        _ = AudioUnitUninitialize(x);
        _ = AudioComponentInstanceDispose(x);
        unit = null;
    }
    fn captured(_: ?*anyopaque, flags: *u32, time: *const anyopaque, element: u32, frames: u32, _: ?*Buffers) callconv(.c) Status {
        var data: [4096]f32 = undefined;
        if (frames > data.len) return 0;
        var to: Buffers = .{ .bytes = frames * 4, .data = &data };
        const s = AudioUnitRender(unit orelse return 0, flags, time, element, frames, &to);
        if (s == 0) use.heard(data[0..frames]);
        return s;
    }
    fn wantsSound(_: ?*anyopaque, _: *u32, _: *const anyopaque, _: u32, frames: u32, out: ?*Buffers) callconv(.c) Status {
        const to = out orelse return 0;
        const data: [*]f32 = @ptrCast(@alignCast(to.data orelse return 0));
        use.wanted(data[0..frames]);
        return 0;
    }
};

/// Ten milliseconds, which the threads below handle at a time.
const part = rate / 100;

/// PulseAudio, which PipeWire also speaks. Loaded when needed, so Quikk starts without it.
const linux = struct {
    const Simple = opaque {};
    const Spec = extern struct { format: u32 = 5, rate: u32 = rate, channels: u8 = 1 };
    const Sizes = extern struct { max: u32 = none, target: u32 = none, before: u32 = none, least: u32 = none, fragment: u32 = none };
    const none = std.math.maxInt(u32);
    const New = *const fn (?[*:0]const u8, [*:0]const u8, c_int, ?[*:0]const u8, [*:0]const u8, *const Spec, ?*const anyopaque, ?*const Sizes, ?*c_int) callconv(.c) ?*Simple;
    const Read = *const fn (*Simple, *anyopaque, usize, ?*c_int) callconv(.c) c_int;
    const Write = *const fn (*Simple, *const anyopaque, usize, ?*c_int) callconv(.c) c_int;
    const Free = *const fn (*Simple) callconv(.c) void;
    extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, replace: c_int) c_int;

    var on: std.atomic.Value(bool) = .init(false);
    var threads: [2]?std.Thread = @splat(null);
    var read: Read = undefined;
    var write: Write = undefined;
    var free: Free = undefined;

    fn open() !void {
        const lib = std.c.dlopen("libpulse-simple.so.0", .{ .NOW = true }) orelse return error.SoundFailed;
        const new: New = @ptrCast(@alignCast(std.c.dlsym(lib, "pa_simple_new") orelse return error.SoundFailed));
        read = @ptrCast(@alignCast(std.c.dlsym(lib, "pa_simple_read") orelse return error.SoundFailed));
        write = @ptrCast(@alignCast(std.c.dlsym(lib, "pa_simple_write") orelse return error.SoundFailed));
        free = @ptrCast(@alignCast(std.c.dlsym(lib, "pa_simple_free") orelse return error.SoundFailed));
        // Asks the sound server to take out echo, where it can.
        _ = setenv("PULSE_PROP", "media.role=phone filter.want=echo-cancel", 0);
        const spec: Spec = .{};
        const out = new(null, "Quikk", 1, null, "Voice", &spec, null, &.{ .target = part * 4 * 4 }, null) orelse return error.SoundFailed;
        const in = new(null, "Quikk", 2, null, "Microphone", &spec, null, &.{ .fragment = part * 4 }, null);
        on.store(true, .release);
        threads[0] = std.Thread.spawn(.{}, play, .{out}) catch null;
        if (in) |x| threads[1] = std.Thread.spawn(.{}, listen, .{x}) catch null;
    }
    fn close() void {
        on.store(false, .release);
        for (&threads) |*t| {
            if (t.*) |x| x.join();
            t.* = null;
        }
    }
    fn play(s: *Simple) void {
        defer free(s);
        var x: [part]f32 = undefined;
        while (on.load(.acquire)) {
            use.wanted(&x);
            if (write(s, &x, @sizeOf(@TypeOf(x)), null) < 0) return;
        }
    }
    fn listen(s: *Simple) void {
        defer free(s);
        var x: [part]f32 = undefined;
        while (on.load(.acquire)) {
            if (read(s, &x, @sizeOf(@TypeOf(x)), null) < 0) return;
            use.heard(&x);
        }
    }
};

const windows = struct {
    const Handle = ?*anyopaque;
    const Format = extern struct { tag: u16 = 3, channels: u16 = 1, rate: u32 align(2) = rate, bytes: u32 align(2) = rate * 4, block: u16 = 4, bits: u16 = 32, extra: u16 = 0 };
    const Header = extern struct { data: [*]f32, len: u32, used: u32 = 0, user: usize = 0, flags: u32 = 0, loops: u32 = 0, next: ?*anyopaque = null, reserved: usize = 0 };
    extern "winmm" fn waveOutOpen(out: *Handle, device: u32, f: *const Format, event: usize, context: usize, flags: u32) callconv(.winapi) u32;
    extern "winmm" fn waveOutPrepareHeader(h: Handle, x: *Header, size: u32) callconv(.winapi) u32;
    extern "winmm" fn waveOutWrite(h: Handle, x: *Header, size: u32) callconv(.winapi) u32;
    extern "winmm" fn waveOutReset(h: Handle) callconv(.winapi) u32;
    extern "winmm" fn waveOutClose(h: Handle) callconv(.winapi) u32;
    extern "winmm" fn waveInOpen(out: *Handle, device: u32, f: *const Format, event: usize, context: usize, flags: u32) callconv(.winapi) u32;
    extern "winmm" fn waveInPrepareHeader(h: Handle, x: *Header, size: u32) callconv(.winapi) u32;
    extern "winmm" fn waveInAddBuffer(h: Handle, x: *Header, size: u32) callconv(.winapi) u32;
    extern "winmm" fn waveInStart(h: Handle) callconv(.winapi) u32;
    extern "winmm" fn waveInReset(h: Handle) callconv(.winapi) u32;
    extern "winmm" fn waveInClose(h: Handle) callconv(.winapi) u32;
    extern "kernel32" fn CreateEventW(security: ?*anyopaque, manual: c_int, set: c_int, name: ?*anyopaque) callconv(.winapi) Handle;
    extern "kernel32" fn WaitForSingleObject(h: Handle, ms: u32) callconv(.winapi) u32;
    extern "kernel32" fn CloseHandle(h: Handle) callconv(.winapi) c_int;
    const default_device = 0xffffffff;
    const by_event = 0x50000;
    const done = 1;
    /// Four parts are on their way to or from the card.
    const count = 4;

    var on: std.atomic.Value(bool) = .init(false);
    var threads: [2]?std.Thread = @splat(null);

    fn open() !void {
        const ready = CreateEventW(null, 0, 0, null);
        var out: Handle = null;
        if (waveOutOpen(&out, default_device, &.{}, @intFromPtr(ready), 0, by_event) != 0) {
            _ = CloseHandle(ready);
            return error.SoundFailed;
        }
        on.store(true, .release);
        threads[0] = std.Thread.spawn(.{}, play, .{ out, ready }) catch null;
        const filled = CreateEventW(null, 0, 0, null);
        var in: Handle = null;
        if (waveInOpen(&in, default_device, &.{}, @intFromPtr(filled), 0, by_event) != 0) {
            _ = CloseHandle(filled);
            return;
        }
        threads[1] = std.Thread.spawn(.{}, listen, .{ in, filled }) catch null;
    }
    fn close() void {
        on.store(false, .release);
        for (&threads) |*t| {
            if (t.*) |x| x.join();
            t.* = null;
        }
    }
    fn play(h: Handle, event: Handle) void {
        var data: [count][part]f32 = @splat(@splat(0));
        var heads: [count]Header = undefined;
        for (&heads, &data) |*x, *d| {
            x.* = .{ .data = d, .len = part * 4 };
            _ = waveOutPrepareHeader(h, x, @sizeOf(Header));
            _ = waveOutWrite(h, x, @sizeOf(Header));
        }
        var i: usize = 0;
        while (on.load(.acquire)) {
            if (@as(*volatile u32, &heads[i].flags).* & done == 0) {
                _ = WaitForSingleObject(event, 50);
                continue;
            }
            use.wanted(&data[i]);
            _ = waveOutWrite(h, &heads[i], @sizeOf(Header));
            i = (i + 1) % count;
        }
        _ = waveOutReset(h);
        _ = waveOutClose(h);
        _ = CloseHandle(event);
    }
    fn listen(h: Handle, event: Handle) void {
        var data: [count][part]f32 = @splat(@splat(0));
        var heads: [count]Header = undefined;
        for (&heads, &data) |*x, *d| {
            x.* = .{ .data = d, .len = part * 4 };
            _ = waveInPrepareHeader(h, x, @sizeOf(Header));
            _ = waveInAddBuffer(h, x, @sizeOf(Header));
        }
        _ = waveInStart(h);
        var i: usize = 0;
        while (on.load(.acquire)) {
            if (@as(*volatile u32, &heads[i].flags).* & done == 0) {
                _ = WaitForSingleObject(event, 50);
                continue;
            }
            use.heard(data[i][0..@min(part, heads[i].used / 4)]);
            _ = waveInAddBuffer(h, &heads[i], @sizeOf(Header));
            i = (i + 1) % count;
        }
        _ = waveInReset(h);
        _ = waveInClose(h);
        _ = CloseHandle(event);
    }
};
