//! What the computer plays, for people who watch our screen. Never what Quikk plays itself, or
//! everybody would hear themselves come back. On macOS it arrives together with the pictures,
//! see capture_mac.zig.
const std = @import("std");
const builtin = @import("builtin");
const options = @import("options");
const sys = @import("core").sys;
const gpa = std.heap.c_allocator;

const rate = 48_000;
/// 20 ms.
const part = rate / 50;
/// Mono samples at 48 kHz, from any thread.
pub const Heard = *const fn (x: []const f32) void;
pub var heard: ?Heard = null;

var on: std.atomic.Value(bool) = .init(false);
var thread: ?std.Thread = null;

pub fn start(h: Heard) void {
    stop();
    heard = h;
    if (!options.testing and builtin.os.tag == .macos) return;
    on.store(true, .release);
    thread = std.Thread.spawn(.{}, work, .{}) catch null;
}
pub fn stop() void {
    on.store(false, .release);
    if (thread) |t| t.join();
    thread = null;
    heard = null;
}
fn work() void {
    if (options.testing) return tone();
    (switch (builtin.os.tag) {
        .linux => linux.listen(),
        .windows => windows.listen(),
        else => {},
    }) catch |e| std.log.warn("the sound of this computer can't be shared: {t}", .{e});
}
fn tone() void {
    var phase: f32 = 0;
    while (on.load(.acquire)) {
        var x: [part]f32 = undefined;
        for (&x) |*v| {
            v.* = 0.2 * @sin(phase);
            phase = @mod(phase + 2 * std.math.pi * 330.0 / @as(f32, rate), 2 * std.math.pi);
        }
        heard.?(&x);
        sys.sleepMs(20);
    }
}

/// Listens to every program that plays something, apart from ourselves, and adds them up.
const linux = struct {
    const Spec = extern struct { format: c_int = 5, rate: u32 = rate, channels: u8 = 1 };
    const Sizes = extern struct { max: u32 = none, target: u32 = none, before: u32 = none, least: u32 = none, fragment: u32 = part * 4 };
    const none = std.math.maxInt(u32);
    const About = extern struct { index: u32, name: ?[*:0]const u8, module: u32, client: u32, sink: u32, spec: Spec, map: extern struct { n: u8, all: [32]c_int }, volume: extern struct { n: u8, all: [32]u32 }, buffer: u64, latency: u64, method: ?[*:0]const u8, driver: ?[*:0]const u8, mute: c_int, props: ?*anyopaque };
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
        pa_context_get_sink_input_info_list: *const fn (*anyopaque, *const fn (*anyopaque, ?*const About, c_int, ?*anyopaque) callconv(.c) void, ?*anyopaque) callconv(.c) ?*anyopaque,
        pa_operation_unref: *const fn (*anyopaque) callconv(.c) void,
        pa_proplist_gets: *const fn (*anyopaque, [*:0]const u8) callconv(.c) ?[*:0]const u8,
        pa_stream_new: *const fn (*anyopaque, [*:0]const u8, *const Spec, ?*anyopaque) callconv(.c) ?*anyopaque,
        pa_stream_set_monitor_stream: *const fn (*anyopaque, u32) callconv(.c) c_int,
        pa_stream_connect_record: *const fn (*anyopaque, ?[*:0]const u8, *const Sizes, c_int) callconv(.c) c_int,
        pa_stream_get_state: *const fn (*anyopaque) callconv(.c) c_int,
        pa_stream_peek: *const fn (*anyopaque, *?[*]align(1) const f32, *usize) callconv(.c) c_int,
        pa_stream_drop: *const fn (*anyopaque) callconv(.c) c_int,
        pa_stream_disconnect: *const fn (*anyopaque) callconv(.c) c_int,
        pa_stream_unref: *const fn (*anyopaque) callconv(.c) void,
    };
    /// One program that plays something.
    const Voice = struct { index: u32, stream: *anyopaque, waiting: std.ArrayList(f32) = .empty, there: bool = true };
    var p: Pulse = undefined;
    var voices: std.ArrayList(Voice) = .empty;

    fn listen() !void {
        p = try @import("library.zig").load(Pulse, &.{"libpulse.so.0"});
        const loop = p.pa_mainloop_new() orelse return error.SoundFailed;
        defer p.pa_mainloop_free(loop);
        const context = p.pa_context_new(p.pa_mainloop_get_api(loop), "Quikk") orelse return error.SoundFailed;
        defer p.pa_context_unref(context);
        if (p.pa_context_connect(context, null, 1, null) < 0) return error.SoundFailed;
        defer p.pa_context_disconnect(context);
        defer {
            for (voices.items) |*v| end(v);
            voices.clearRetainingCapacity();
        }
        var looked: i64 = 0;
        var due = sys.now();
        while (on.load(.acquire)) {
            while (true) {
                const n = p.pa_mainloop_iterate(loop, 0, null);
                if (n < 0) return error.SoundFailed;
                if (n == 0) break;
            }
            const state = p.pa_context_get_state(context);
            if (state >= 5) return error.SoundFailed;
            const now = sys.now();
            if (state == 4 and now - looked > 500) {
                looked = now;
                if (p.pa_context_get_sink_input_info_list(context, found, context)) |o| p.pa_operation_unref(o);
            }
            for (voices.items) |*v| take(v);
            if (now >= due) {
                due = if (now - due > 200) now + 20 else due + 20;
                add();
            }
            sys.sleepMs(4);
        }
    }
    fn found(context: *anyopaque, about: ?*const About, last: c_int, _: ?*anyopaque) callconv(.c) void {
        if (last != 0) {
            // Whoever was not in the list has stopped.
            var i: usize = 0;
            while (i < voices.items.len) {
                const v = &voices.items[i];
                if (v.there and p.pa_stream_get_state(v.stream) < 3) {
                    v.there = false;
                    i += 1;
                    continue;
                }
                end(v);
                _ = voices.swapRemove(i);
            }
            return;
        }
        const a = about orelse return;
        for (voices.items) |*v| if (v.index == a.index) {
            v.there = true;
            return;
        };
        if (voices.items.len >= 16) return;
        const props = a.props orelse return;
        if (p.pa_proplist_gets(props, "application.process.id")) |id| if ((std.fmt.parseInt(u32, std.mem.span(id), 10) catch 0) == sys.processId()) return;
        const s = p.pa_stream_new(context, "Shared with the screen", &.{}, null) orelse return;
        // Only what this one plays. It stays with it, and does not start anything that sleeps.
        if (p.pa_stream_set_monitor_stream(s, a.index) < 0 or p.pa_stream_connect_record(s, null, &.{}, 0x0200 | 0x2000) < 0) return p.pa_stream_unref(s);
        voices.append(gpa, .{ .index = a.index, .stream = s }) catch {
            _ = p.pa_stream_disconnect(s);
            p.pa_stream_unref(s);
        };
    }
    fn end(v: *Voice) void {
        _ = p.pa_stream_disconnect(v.stream);
        p.pa_stream_unref(v.stream);
        v.waiting.deinit(gpa);
    }
    fn take(v: *Voice) void {
        if (p.pa_stream_get_state(v.stream) != 2) return;
        while (true) {
            var data: ?[*]align(1) const f32 = null;
            var len: usize = 0;
            if (p.pa_stream_peek(v.stream, &data, &len) < 0 or len == 0) return;
            if (data) |d| for (d[0 .. len / 4]) |x| v.waiting.append(gpa, x) catch break;
            _ = p.pa_stream_drop(v.stream);
        }
    }
    fn add() void {
        var out: [part]f32 = @splat(0);
        var any = false;
        for (voices.items) |*v| {
            // Clocks differ a little, and nobody wants to lag behind the picture.
            if (v.waiting.items.len > part * 8) v.waiting.replaceRange(gpa, 0, v.waiting.items.len - part * 3, &.{}) catch {};
            const n = @min(part, v.waiting.items.len);
            for (out[0..n], v.waiting.items[0..n]) |*o, x| o.* += x;
            v.waiting.replaceRange(gpa, 0, n, &.{}) catch {};
            any = any or n > 0;
        }
        for (&out) |*x| x.* = std.math.clamp(x.*, -1, 1);
        if (any) heard.?(&out);
    }
};

/// Everything but this program. Needs Windows 10 from 2020 or newer.
const windows = struct {
    const com = @import("com.zig");
    const Object = com.Object;
    const Format = extern struct { tag: u16 = 1, channels: u16 = 2, rate: u32 align(2) = rate, bytes: u32 align(2) = rate * 4, block: u16 = 4, bits: u16 = 16, extra: u16 = 0 };
    /// AUDIOCLIENT_ACTIVATION_PARAMS: a loopback, of whom, and without them.
    const Which = extern struct { kind: u32 = 1, process: u32, without: u32 = 1 };
    /// PROPVARIANT with a blob.
    const Variant = extern struct { kind: u16 = 65, a: u16 = 0, b: u16 = 0, c: u16 = 0, len: u32, data: *const Which };
    const Load = *const fn ([*:0]const u16, *const com.Guid, *const Variant, *Handler, *?Object) callconv(.winapi) i32;
    extern "kernel32" fn LoadLibraryW(name: [*:0]const u16) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(lib: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
    extern "kernel32" fn CreateEventW(security: ?*anyopaque, manual: c_int, set: c_int, name: ?*anyopaque) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn WaitForSingleObject(h: ?*anyopaque, ms: u32) callconv(.winapi) u32;
    extern "kernel32" fn SetEvent(h: ?*anyopaque) callconv(.winapi) c_int;
    extern "kernel32" fn CloseHandle(h: ?*anyopaque) callconv(.winapi) c_int;
    const L = std.unicode.utf8ToUtf16LeStringLiteral;

    const client_id = com.guid("1cb9ad4c-dbfa-4c32-b178-c2f568a703b2");
    const capture_id = com.guid("c8adbd64-e71e-48a0-a4de-185c395cd317");

    /// Windows tells this object once the sound is ready.
    const Handler = extern struct {
        table: *const Table = &all,
        const Table = extern struct {
            query: *const fn (*Handler, *const com.Guid, *?*Handler) callconv(.winapi) i32,
            add: *const fn (*Handler) callconv(.winapi) u32,
            release: *const fn (*Handler) callconv(.winapi) u32,
            done: *const fn (*Handler, Object) callconv(.winapi) i32,
        };
        const all: Table = .{ .query = query, .add = count, .release = count, .done = done };
        fn query(h: *Handler, id: *const com.Guid, out: *?*Handler) callconv(.winapi) i32 {
            // Anything, the handler itself, and that any thread may call it.
            for ([_]com.Guid{ com.guid("00000000-0000-0000-c000-000000000046"), com.guid("41d949ab-9862-444a-80f6-c261334da5eb"), com.guid("94ea2b94-e9cc-49e0-c0ff-ee64ca8f5b90") }) |x| if (std.meta.eql(x, id.*)) {
                out.* = h;
                return 0;
            };
            out.* = null;
            return @bitCast(@as(u32, 0x80004002));
        }
        /// There is one, and it stays.
        fn count(_: *Handler) callconv(.winapi) u32 {
            return 1;
        }
        fn done(_: *Handler, _: Object) callconv(.winapi) i32 {
            _ = SetEvent(ready);
            return 0;
        }
    };
    var handler: Handler = .{};
    var ready: ?*anyopaque = null;

    fn listen() !void {
        com.begin();
        const lib = LoadLibraryW(L("mmdevapi.dll")) orelse return error.SoundFailed;
        const activate: Load = @ptrCast(@alignCast(GetProcAddress(lib, "ActivateAudioInterfaceAsync") orelse return error.TooOld));
        // Stays open, in case Windows answers after we gave up.
        if (ready == null) ready = CreateEventW(null, 0, 0, null);
        const which: Which = .{ .process = sys.processId() };
        var asked: ?Object = null;
        try com.check(activate(L("VAD\\Process_Loopback"), &client_id, &.{ .len = @sizeOf(Which), .data = &which }, &handler, &asked));
        const op = asked orelse return error.SoundFailed;
        defer com.release(op);
        if (WaitForSingleObject(ready, 5000) != 0) return error.SoundFailed;
        var result: i32 = -1;
        var client_: ?Object = null;
        try com.check(com.method(op, 3, *const fn (Object, *i32, *?Object) callconv(.winapi) i32)(op, &result, &client_));
        try com.check(result);
        const client = client_ orelse return error.SoundFailed;
        defer com.release(client);
        // Shared, a loopback, waking us, in our own format.
        try com.check(com.method(client, 3, *const fn (Object, u32, u32, i64, i64, *const Format, ?*anyopaque) callconv(.winapi) i32)(client, 0, 0x00020000 | 0x00040000 | 0x80000000, 200_000, 0, &.{}, null));
        const event = CreateEventW(null, 0, 0, null);
        defer _ = CloseHandle(event);
        try com.check(com.method(client, 13, *const fn (Object, ?*anyopaque) callconv(.winapi) i32)(client, event));
        var capture_: ?Object = null;
        try com.check(com.method(client, 14, *const fn (Object, *const com.Guid, *?Object) callconv(.winapi) i32)(client, &capture_id, &capture_));
        const capture = capture_ orelse return error.SoundFailed;
        defer com.release(capture);
        try com.check(com.method(client, 10, *const fn (Object) callconv(.winapi) i32)(client));
        defer _ = com.method(client, 11, *const fn (Object) callconv(.winapi) i32)(client);
        while (on.load(.acquire)) {
            _ = WaitForSingleObject(event, 100);
            while (true) {
                var data: ?[*]align(1) const [2]i16 = null;
                var n: u32 = 0;
                var flags: u32 = 0;
                if (com.method(capture, 3, *const fn (Object, *?[*]align(1) const [2]i16, *u32, *u32, ?*u64, ?*u64) callconv(.winapi) i32)(capture, &data, &n, &flags, null, null) != 0 or n == 0) break;
                var at: usize = 0;
                if (data) |d| while (at < n) {
                    var x: [part]f32 = undefined;
                    const len = @min(part, n - at);
                    for (x[0..len], d[at..][0..len]) |*o, v| o.* = if (flags & 2 != 0) 0 else (@as(f32, @floatFromInt(v[0])) + @as(f32, @floatFromInt(v[1]))) / 65536;
                    heard.?(x[0..len]);
                    at += len;
                };
                _ = com.method(capture, 4, *const fn (Object, u32) callconv(.winapi) i32)(capture, n);
            }
        }
    }
};
