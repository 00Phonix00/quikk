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

/// Something to hear with or to speak into. `key` finds it again next time.
pub const Device = struct { key: []const u8, name: []const u8 };
/// What the person chose. Empty follows the system.
pub var microphone: []const u8 = "";
pub var speakers: []const u8 = "";

/// Every microphone, or everything that plays sound. Can take a moment.
pub fn devices(a: std.mem.Allocator, input: bool) []const Device {
    var out: std.ArrayList(Device) = .empty;
    system.list(a, input, &out) catch {};
    return out.items;
}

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
        // One that is gone by now is no reason to stay silent.
        if (find(microphone, true)) |d| _ = AudioUnitSetProperty(x, 2000, 0, input, &d, 4);
        if (find(speakers, false)) |d| _ = AudioUnitSetProperty(x, 2000, 0, output, &d, 4);
        unit = x;
        errdefer unit = null;
        try check(AudioUnitInitialize(x));
        try check(AudioOutputUnitStart(x));
    }
    const Address = extern struct { what: u32, scope: u32 = code("glob"), element: u32 = 0 };
    extern "c" fn AudioObjectGetPropertyDataSize(object: u32, a: *const Address, more: u32, with: ?*const anyopaque, size: *u32) Status;
    extern "c" fn AudioObjectGetPropertyData(object: u32, a: *const Address, more: u32, with: ?*const anyopaque, size: *u32, out: *anyopaque) Status;
    extern "c" fn CFStringGetCString(s: *anyopaque, out: [*]u8, len: isize, encoding: u32) bool;
    extern "c" fn CFRelease(x: *anyopaque) void;

    fn all(buf: []u32, input: bool) []u32 {
        var size: u32 = @intCast(buf.len * 4);
        if (AudioObjectGetPropertyData(1, &.{ .what = code("dev#") }, 0, null, &size, buf.ptr) != 0) return &.{};
        var n: usize = 0;
        for (buf[0 .. size / 4]) |d| {
            var streams: u32 = 0;
            _ = AudioObjectGetPropertyDataSize(d, &.{ .what = code("stm#"), .scope = if (input) code("inpt") else code("outp") }, 0, null, &streams);
            if (streams == 0) continue;
            buf[n] = d;
            n += 1;
        }
        return buf[0..n];
    }
    fn textOf(d: u32, what: u32, buf: []u8) ?[]const u8 {
        var s: ?*anyopaque = null;
        var size: u32 = @sizeOf(?*anyopaque);
        if (AudioObjectGetPropertyData(d, &.{ .what = what }, 0, null, &size, @ptrCast(&s)) != 0) return null;
        const x = s orelse return null;
        defer CFRelease(x);
        return if (CFStringGetCString(x, buf.ptr, @intCast(buf.len), 0x08000100)) std.mem.sliceTo(buf, 0) else null;
    }
    fn find(key: []const u8, input: bool) ?u32 {
        if (key.len == 0) return null;
        var ids: [64]u32 = undefined;
        var buf: [512]u8 = undefined;
        for (all(&ids, input)) |d| if (textOf(d, code("uid "), &buf)) |k| if (std.mem.eql(u8, k, key)) return d;
        return null;
    }
    fn list(a: std.mem.Allocator, input: bool, out: *std.ArrayList(Device)) !void {
        var ids: [64]u32 = undefined;
        var buf: [512]u8 = undefined;
        for (all(&ids, input)) |d| {
            const key = try a.dupe(u8, textOf(d, code("uid "), &buf) orelse continue);
            try out.append(a, .{ .key = key, .name = try a.dupe(u8, textOf(d, code("lnam"), &buf) orelse continue) });
        }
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
        const opened = struct {
            /// The one that was chosen, or the usual one when it is gone.
            fn opened(f: New, key: []const u8, way: c_int, what: [*:0]const u8, sizes: *const Sizes) ?*Simple {
                var buf: [512]u8 = undefined;
                if (key.len > 0) if (std.fmt.bufPrintSentinel(&buf, "{s}", .{key}, 0)) |z| {
                    if (f(null, "Quikk", way, z, what, &.{}, null, sizes, null)) |s| return s;
                } else |_| {};
                return f(null, "Quikk", way, null, what, &.{}, null, sizes, null);
            }
        }.opened;
        const out = opened(new, speakers, 1, "Voice", &.{ .target = part * 4 * 4 }) orelse return error.SoundFailed;
        const in = opened(new, microphone, 2, "Microphone", &.{ .fragment = part * 4 });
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
    const About = extern struct { name: [*:0]const u8, index: u32, description: ?[*:0]const u8 };
    const Found = *const fn (*anyopaque, ?*const About, c_int, ?*anyopaque) callconv(.c) void;
    const Pulse = struct {
        pa_mainloop_new: *const fn () callconv(.c) ?*anyopaque,
        pa_mainloop_free: *const fn (*anyopaque) callconv(.c) void,
        pa_mainloop_get_api: *const fn (*anyopaque) callconv(.c) *anyopaque,
        pa_mainloop_iterate: *const fn (*anyopaque, c_int, ?*c_int) callconv(.c) c_int,
        pa_context_new: *const fn (*anyopaque, [*:0]const u8) callconv(.c) ?*anyopaque,
        pa_context_connect: *const fn (*anyopaque, ?[*:0]const u8, c_int, ?*anyopaque) callconv(.c) c_int,
        pa_context_get_state: *const fn (*anyopaque) callconv(.c) c_int,
        pa_context_disconnect: *const fn (*anyopaque) callconv(.c) void,
        pa_context_unref: *const fn (*anyopaque) callconv(.c) void,
        pa_context_get_sink_info_list: *const fn (*anyopaque, Found, ?*anyopaque) callconv(.c) ?*anyopaque,
        pa_context_get_source_info_list: *const fn (*anyopaque, Found, ?*anyopaque) callconv(.c) ?*anyopaque,
        pa_operation_unref: *const fn (*anyopaque) callconv(.c) void,
    };
    const Asked = struct {
        a: std.mem.Allocator,
        out: *std.ArrayList(Device),
        done: bool = false,

        fn found(_: *anyopaque, about: ?*const About, end: c_int, own: ?*anyopaque) callconv(.c) void {
            const q: *Asked = @ptrCast(@alignCast(own.?));
            if (end != 0) q.done = true;
            const x = about orelse return;
            const key = std.mem.span(x.name);
            // What the speakers play can be recorded as well, but nobody speaks into that.
            if (end != 0 or std.mem.endsWith(u8, key, ".monitor")) return;
            q.out.append(q.a, .{ .key = q.a.dupe(u8, key) catch return, .name = q.a.dupe(u8, std.mem.span(x.description orelse x.name)) catch return }) catch {};
        }
    };
    fn list(a: std.mem.Allocator, input: bool, out: *std.ArrayList(Device)) !void {
        const lib = std.c.dlopen("libpulse.so.0", .{ .NOW = true }) orelse return error.SoundFailed;
        var p: Pulse = undefined;
        inline for (@typeInfo(Pulse).@"struct".field_names) |n| @field(p, n) = @ptrCast(@alignCast(std.c.dlsym(lib, n) orelse return error.SoundFailed));
        const loop = p.pa_mainloop_new() orelse return error.SoundFailed;
        defer p.pa_mainloop_free(loop);
        const context = p.pa_context_new(p.pa_mainloop_get_api(loop), "Quikk") orelse return error.SoundFailed;
        defer p.pa_context_unref(context);
        if (p.pa_context_connect(context, null, 1, null) < 0) return error.SoundFailed;
        defer p.pa_context_disconnect(context);
        var asked: Asked = .{ .a = a, .out = out };
        var began = false;
        // A sound server that hangs must not hang us.
        for (0..500) |_| {
            if (p.pa_mainloop_iterate(loop, 0, null) < 0 or asked.done) return;
            const state = p.pa_context_get_state(context);
            if (state >= 5) return error.SoundFailed;
            if (state == 4 and !began) {
                began = true;
                const f = if (input) p.pa_context_get_source_info_list else p.pa_context_get_sink_info_list;
                p.pa_operation_unref(f(context, Asked.found, &asked) orelse return error.SoundFailed);
            }
            var rest: std.c.timespec = .{ .sec = 0, .nsec = 1_000_000 };
            _ = std.c.nanosleep(&rest, null);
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
    extern "winmm" fn timeBeginPeriod(ms: u32) callconv(.winapi) u32;
    extern "winmm" fn timeEndPeriod(ms: u32) callconv(.winapi) u32;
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
    const About = extern struct { maker: u16, product: u16, version: u32, name: [32]u16, formats: u32, channels: u16, reserved: u16, more: u32 };
    extern "winmm" fn waveOutGetNumDevs() callconv(.winapi) u32;
    extern "winmm" fn waveInGetNumDevs() callconv(.winapi) u32;
    extern "winmm" fn waveOutGetDevCapsW(device: usize, out: *About, size: u32) callconv(.winapi) u32;
    extern "winmm" fn waveInGetDevCapsW(device: usize, out: *About, size: u32) callconv(.winapi) u32;

    fn nameOf(i: u32, input: bool, buf: *[96]u8) ?[]const u8 {
        var x: About = undefined;
        // What records has one number less in it.
        if ((if (input) waveInGetDevCapsW(i, &x, @sizeOf(About) - 4) else waveOutGetDevCapsW(i, &x, @sizeOf(About))) != 0) return null;
        const n = std.unicode.utf16LeToUtf8(buf, std.mem.sliceTo(&x.name, 0)) catch return null;
        return buf[0..n];
    }
    fn find(key: []const u8, input: bool) u32 {
        var buf: [96]u8 = undefined;
        if (key.len > 0) for (0..if (input) waveInGetNumDevs() else waveOutGetNumDevs()) |i| {
            if (nameOf(@intCast(i), input, &buf)) |n| if (std.mem.eql(u8, n, key)) return @intCast(i);
        };
        return default_device;
    }
    fn list(a: std.mem.Allocator, input: bool, out: *std.ArrayList(Device)) !void {
        var buf: [96]u8 = undefined;
        for (0..if (input) waveInGetNumDevs() else waveOutGetNumDevs()) |i| {
            const name = try a.dupe(u8, nameOf(@intCast(i), input, &buf) orelse continue);
            try out.append(a, .{ .key = name, .name = name });
        }
    }
    const by_event = 0x50000;
    const done = 1;
    /// Four parts are on their way to or from the card.
    const count = 4;

    var on: std.atomic.Value(bool) = .init(false);
    var threads: [2]?std.Thread = @splat(null);

    fn open() !void {
        const ready = CreateEventW(null, 0, 0, null);
        var out: Handle = null;
        if (waveOutOpen(&out, find(speakers, false), &.{}, @intFromPtr(ready), 0, by_event) != 0) {
            _ = CloseHandle(ready);
            return error.SoundFailed;
        }
        on.store(true, .release);
        // Otherwise short waits take up to 16 ms, and sound leaves unevenly.
        _ = timeBeginPeriod(1);
        threads[0] = std.Thread.spawn(.{}, play, .{ out, ready }) catch null;
        const filled = CreateEventW(null, 0, 0, null);
        var in: Handle = null;
        if (waveInOpen(&in, find(microphone, true), &.{}, @intFromPtr(filled), 0, by_event) != 0) {
            _ = CloseHandle(filled);
            return;
        }
        threads[1] = std.Thread.spawn(.{}, listen, .{ in, filled }) catch null;
    }
    fn close() void {
        if (on.swap(false, .acq_rel)) _ = timeEndPeriod(1);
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
