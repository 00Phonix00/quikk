//! Pictures of the screen on Linux. The desktop itself asks the person what to show, through
//! its portal, and the pictures arrive through PipeWire. Without a portal, X11 is asked.
//!
//! Some desktops, such as niri, only have pictures in memory of the graphics card. Those are read
//! too, as long as the card can lay them out line by line, which is called linear.
const std = @import("std");
const sys = @import("core").sys;
const capture = @import("capture.zig");
const library = @import("library.zig");
const x11 = @import("x11.zig");
const linux = @import("linux.zig");
const c = std.c;
const gpa = std.heap.c_allocator;

pub const missing = "Sharing your screen needs PipeWire and the portal of your desktop, such as xdg-desktop-portal-gnome.";

var sink: capture.Sink = undefined;
var on: std.atomic.Value(bool) = .init(false);
var thread: ?std.Thread = null;

pub fn start(s: capture.Sink) void {
    sink = s;
    on.store(true, .release);
    thread = std.Thread.spawn(.{}, work, .{}) catch return s.ended(.failed);
}
pub fn stop() void {
    on.store(false, .release);
    if (thread) |t| t.join();
    thread = null;
}
fn work() void {
    portal() catch |e| switch (e) {
        error.ChangedMind => sink.ended(.changed_mind),
        error.Over => sink.ended(.stopped),
        error.Stopped => {},
        else => {
            // Under Wayland, X11 only gets to see black.
            if (sys.env("WAYLAND_DISPLAY") == null) return throughX() catch sink.ended(.failed);
            sink.ended(.not_here);
        },
    };
}

// ---------------------------------------------------------------- the portal, over D-Bus

const Iter = extern struct { room: [16]usize };
const Failure = extern struct { name: ?[*:0]const u8 = null, message: ?[*:0]const u8 = null, bits: c_uint = 0, pad: ?*anyopaque = null };
const Dbus = struct {
    dbus_threads_init_default: *const fn () callconv(.c) c_uint,
    dbus_error_init: *const fn (*Failure) callconv(.c) void,
    dbus_error_free: *const fn (*Failure) callconv(.c) void,
    dbus_bus_get_private: *const fn (c_int, *Failure) callconv(.c) ?*anyopaque,
    dbus_bus_get_unique_name: *const fn (*anyopaque) callconv(.c) ?[*:0]const u8,
    dbus_bus_add_match: *const fn (*anyopaque, [*:0]const u8, ?*Failure) callconv(.c) void,
    dbus_connection_set_exit_on_disconnect: *const fn (*anyopaque, c_uint) callconv(.c) void,
    dbus_connection_send_with_reply_and_block: *const fn (*anyopaque, *anyopaque, c_int, *Failure) callconv(.c) ?*anyopaque,
    dbus_connection_send: *const fn (*anyopaque, *anyopaque, ?*u32) callconv(.c) c_uint,
    dbus_connection_flush: *const fn (*anyopaque) callconv(.c) void,
    dbus_connection_read_write: *const fn (*anyopaque, c_int) callconv(.c) c_uint,
    dbus_connection_pop_message: *const fn (*anyopaque) callconv(.c) ?*anyopaque,
    dbus_connection_close: *const fn (*anyopaque) callconv(.c) void,
    dbus_connection_unref: *const fn (*anyopaque) callconv(.c) void,
    dbus_message_new_method_call: *const fn ([*:0]const u8, [*:0]const u8, [*:0]const u8, [*:0]const u8) callconv(.c) ?*anyopaque,
    dbus_message_unref: *const fn (*anyopaque) callconv(.c) void,
    dbus_message_is_signal: *const fn (*anyopaque, [*:0]const u8, [*:0]const u8) callconv(.c) c_uint,
    dbus_message_get_path: *const fn (*anyopaque) callconv(.c) ?[*:0]const u8,
    dbus_message_iter_init: *const fn (*anyopaque, *Iter) callconv(.c) c_uint,
    dbus_message_iter_init_append: *const fn (*anyopaque, *Iter) callconv(.c) void,
    dbus_message_iter_append_basic: *const fn (*Iter, c_int, *const anyopaque) callconv(.c) c_uint,
    dbus_message_iter_open_container: *const fn (*Iter, c_int, ?[*:0]const u8, *Iter) callconv(.c) c_uint,
    dbus_message_iter_close_container: *const fn (*Iter, *Iter) callconv(.c) c_uint,
    dbus_message_iter_get_arg_type: *const fn (*Iter) callconv(.c) c_int,
    dbus_message_iter_recurse: *const fn (*Iter, *Iter) callconv(.c) void,
    dbus_message_iter_next: *const fn (*Iter) callconv(.c) c_uint,
    dbus_message_iter_get_basic: *const fn (*Iter, *anyopaque) callconv(.c) void,
};
const Value = union(enum) { text: [*:0]const u8, number: u32, flag: bool };
const Option = struct { [*:0]const u8, Value };
const desktop = "org.freedesktop.portal.Desktop";
const casting = "org.freedesktop.portal.ScreenCast";

const Portal = struct {
    d: Dbus,
    bus: *anyopaque,
    session: ?[:0]u8 = null,
    count: u32 = 0,

    fn call(p: *Portal, method: [*:0]const u8, before: []const struct { c_int, [*:0]const u8 }, options: []const Option) !*anyopaque {
        const m = p.d.dbus_message_new_method_call(desktop, "/org/freedesktop/portal/desktop", casting, method) orelse return error.NoPortal;
        defer p.d.dbus_message_unref(m);
        var at: Iter = undefined;
        p.d.dbus_message_iter_init_append(m, &at);
        for (before) |b| _ = p.d.dbus_message_iter_append_basic(&at, b[0], @ptrCast(&b[1]));
        var dict: Iter = undefined;
        _ = p.d.dbus_message_iter_open_container(&at, 'a', "{sv}", &dict);
        for (options) |o| {
            var entry: Iter = undefined;
            var v: Iter = undefined;
            _ = p.d.dbus_message_iter_open_container(&dict, 'e', null, &entry);
            _ = p.d.dbus_message_iter_append_basic(&entry, 's', @ptrCast(&o[0]));
            switch (o[1]) {
                .text => |t| {
                    _ = p.d.dbus_message_iter_open_container(&entry, 'v', "s", &v);
                    _ = p.d.dbus_message_iter_append_basic(&v, 's', @ptrCast(&t));
                },
                .number => |n| {
                    _ = p.d.dbus_message_iter_open_container(&entry, 'v', "u", &v);
                    _ = p.d.dbus_message_iter_append_basic(&v, 'u', &n);
                },
                .flag => |f| {
                    const n: u32 = @intFromBool(f);
                    _ = p.d.dbus_message_iter_open_container(&entry, 'v', "b", &v);
                    _ = p.d.dbus_message_iter_append_basic(&v, 'b', &n);
                },
            }
            _ = p.d.dbus_message_iter_close_container(&entry, &v);
            _ = p.d.dbus_message_iter_close_container(&dict, &entry);
        }
        _ = p.d.dbus_message_iter_close_container(&at, &dict);
        var failure: Failure = .{};
        p.d.dbus_error_init(&failure);
        defer p.d.dbus_error_free(&failure);
        return p.d.dbus_connection_send_with_reply_and_block(p.bus, m, 10_000, &failure) orelse error.NoPortal;
    }

    /// Asks something the person or the desktop answers later.
    fn ask(p: *Portal, method: [*:0]const u8, before: []const struct { c_int, [*:0]const u8 }, options: []const Option) !Answer {
        p.count += 1;
        var token: [32:0]u8 = @splat(0);
        _ = std.fmt.bufPrint(&token, "quikk{d}", .{p.count}) catch unreachable;
        var all: std.ArrayList(Option) = .empty;
        defer all.deinit(gpa);
        try all.append(gpa, .{ "handle_token", .{ .text = &token } });
        try all.appendSlice(gpa, options);
        p.d.dbus_message_unref(try p.call(method, before, all.items));
        const end = std.mem.sliceTo(&token, 0);
        while (true) {
            const m = try p.next();
            const path = std.mem.span(p.d.dbus_message_get_path(m) orelse "");
            const ours = std.mem.endsWith(u8, path, end) and path[path.len - end.len - 1] == '/';
            if (!ours or p.d.dbus_message_is_signal(m, "org.freedesktop.portal.Request", "Response") == 0) {
                p.d.dbus_message_unref(m);
                continue;
            }
            errdefer p.d.dbus_message_unref(m);
            var out: Answer = .{ .p = p, .m = m, .at = undefined };
            var code: u32 = 2;
            if (p.d.dbus_message_iter_init(m, &out.at) == 0) return error.NoPortal;
            p.d.dbus_message_iter_get_basic(&out.at, &code);
            if (code == 1) return error.ChangedMind;
            if (code != 0) return error.NoPortal;
            _ = p.d.dbus_message_iter_next(&out.at);
            return out;
        }
    }

    /// The next message, unless we should stop or the desktop ended it.
    fn next(p: *Portal) !*anyopaque {
        while (true) {
            if (!on.load(.acquire)) return error.Stopped;
            if (p.d.dbus_connection_pop_message(p.bus)) |m| {
                if (p.d.dbus_message_is_signal(m, "org.freedesktop.portal.Session", "Closed") != 0) {
                    const path = std.mem.span(p.d.dbus_message_get_path(m) orelse "");
                    defer p.d.dbus_message_unref(m);
                    if (p.session != null and std.mem.eql(u8, path, p.session.?)) return error.Over;
                    continue;
                }
                return m;
            }
            if (p.d.dbus_connection_read_write(p.bus, if (stream != null) 40 else 100) == 0) return error.Over;
            if (stream != null) catchUp();
        }
    }

    fn close(p: *Portal) void {
        if (p.session) |s| {
            if (p.d.dbus_message_new_method_call(desktop, s, "org.freedesktop.portal.Session", "Close")) |m| {
                _ = p.d.dbus_connection_send(p.bus, m, null);
                p.d.dbus_connection_flush(p.bus);
                p.d.dbus_message_unref(m);
            }
            gpa.free(s);
        }
        p.d.dbus_connection_close(p.bus);
        p.d.dbus_connection_unref(p.bus);
    }
};
const Answer = struct {
    p: *Portal,
    m: *anyopaque,
    at: Iter,
    fn done(a: *Answer) void {
        a.p.d.dbus_message_unref(a.m);
    }
    /// The value with this name, in what was answered.
    fn find(a: *Answer, name: []const u8) ?Iter {
        const d = &a.p.d;
        var list: Iter = undefined;
        d.dbus_message_iter_recurse(&a.at, &list);
        while (d.dbus_message_iter_get_arg_type(&list) == 'e') : (_ = d.dbus_message_iter_next(&list)) {
            var entry: Iter = undefined;
            d.dbus_message_iter_recurse(&list, &entry);
            var key: [*:0]const u8 = "";
            d.dbus_message_iter_get_basic(&entry, @ptrCast(&key));
            if (!std.mem.eql(u8, std.mem.span(key), name)) continue;
            _ = d.dbus_message_iter_next(&entry);
            var v: Iter = undefined;
            d.dbus_message_iter_recurse(&entry, &v);
            return v;
        }
        return null;
    }
};

fn portal() !void {
    var p: Portal = .{ .d = try library.load(Dbus, &.{"libdbus-1.so.3"}), .bus = undefined };
    const pw = try library.load(Pipewire, &.{"libpipewire-0.3.so.0"});
    _ = p.d.dbus_threads_init_default();
    var failure: Failure = .{};
    p.d.dbus_error_init(&failure);
    p.bus = p.d.dbus_bus_get_private(0, &failure) orelse {
        p.d.dbus_error_free(&failure);
        return error.NoPortal;
    };
    defer p.close();
    p.d.dbus_connection_set_exit_on_disconnect(p.bus, 0);
    p.d.dbus_bus_add_match(p.bus, "type='signal',interface='org.freedesktop.portal.Request'", null);
    p.d.dbus_bus_add_match(p.bus, "type='signal',interface='org.freedesktop.portal.Session'", null);
    {
        var a = try p.ask("CreateSession", &.{}, &.{.{ "session_handle_token", .{ .text = "quikk" } }});
        defer a.done();
        var v = a.find("session_handle") orelse return error.NoPortal;
        var path: [*:0]const u8 = "";
        p.d.dbus_message_iter_get_basic(&v, @ptrCast(&path));
        p.session = try gpa.dupeSentinel(u8, std.mem.span(path), 0);
    }
    const session: struct { c_int, [*:0]const u8 } = .{ 'o', p.session.? };
    // A screen or a window, with the mouse pointer where the desktop can do that.
    const what = [_]Option{ .{ "types", .{ .number = 3 } }, .{ "multiple", .{ .flag = false } }, .{ "cursor_mode", .{ .number = 2 } } };
    var chosen = p.ask("SelectSources", &.{.{ session[0], session[1] }}, &what) catch |e| switch (e) {
        error.NoPortal => try p.ask("SelectSources", &.{.{ session[0], session[1] }}, what[0..2]),
        else => return e,
    };
    chosen.done();
    var node: u32 = 0;
    {
        var a = try p.ask("Start", &.{ .{ session[0], session[1] }, .{ 's', linux.parent().ptr } }, &.{});
        defer a.done();
        var v = a.find("streams") orelse return error.NoPortal;
        var list: Iter = undefined;
        p.d.dbus_message_iter_recurse(&v, &list);
        if (p.d.dbus_message_iter_get_arg_type(&list) != 'r') return error.NoPortal;
        var first: Iter = undefined;
        p.d.dbus_message_iter_recurse(&list, &first);
        p.d.dbus_message_iter_get_basic(&first, &node);
    }
    const answer = try p.call("OpenPipeWireRemote", &.{.{ session[0], session[1] }}, &.{});
    var at: Iter = undefined;
    var fd: c_int = -1;
    if (p.d.dbus_message_iter_init(answer, &at) != 0 and p.d.dbus_message_iter_get_arg_type(&at) == 'h') p.d.dbus_message_iter_get_basic(&at, &fd);
    p.d.dbus_message_unref(answer);
    if (fd < 0) return error.NoPortal;
    try watch(&pw, fd, node);
    defer unwatch(&pw);
    while (true) p.d.dbus_message_unref(try p.next());
}

// ---------------------------------------------------------------- PipeWire

const Chunk = extern struct { offset: u32, size: u32, stride: i32, flags: i32 };
const Data = extern struct { kind: u32, flags: u32, fd: i64, map_offset: u32, size: u32, data: ?[*]const u8, chunk: *Chunk };
const Datas = extern struct { metas: u32, count: u32, meta_list: ?*anyopaque, list: [*]Data };
const Got = extern struct { buffer: *Datas };
const Events = extern struct {
    version: u32 = 2,
    destroy: ?*anyopaque = null,
    state: ?*const fn (?*anyopaque, c_int, c_int, ?[*:0]const u8) callconv(.c) void = null,
    control: ?*anyopaque = null,
    io: ?*anyopaque = null,
    param: ?*const fn (?*anyopaque, u32, ?[*]align(8) const u8) callconv(.c) void = null,
    add: ?*anyopaque = null,
    remove: ?*const fn (?*anyopaque, *Got) callconv(.c) void = null,
    process: ?*const fn (?*anyopaque) callconv(.c) void = null,
    drained: ?*anyopaque = null,
    command: ?*anyopaque = null,
    trigger: ?*anyopaque = null,
};
const Pipewire = struct {
    pw_init: *const fn (?*c_int, ?*anyopaque) callconv(.c) void,
    pw_thread_loop_new: *const fn ([*:0]const u8, ?*anyopaque) callconv(.c) ?*anyopaque,
    pw_thread_loop_get_loop: *const fn (*anyopaque) callconv(.c) ?*anyopaque,
    pw_thread_loop_start: *const fn (*anyopaque) callconv(.c) c_int,
    pw_thread_loop_lock: *const fn (*anyopaque) callconv(.c) void,
    pw_thread_loop_unlock: *const fn (*anyopaque) callconv(.c) void,
    pw_thread_loop_stop: *const fn (*anyopaque) callconv(.c) void,
    pw_thread_loop_destroy: *const fn (*anyopaque) callconv(.c) void,
    pw_context_new: *const fn (?*anyopaque, ?*anyopaque, usize) callconv(.c) ?*anyopaque,
    pw_context_connect_fd: *const fn (*anyopaque, c_int, ?*anyopaque, usize) callconv(.c) ?*anyopaque,
    pw_context_destroy: *const fn (*anyopaque) callconv(.c) void,
    pw_properties_new_string: *const fn ([*:0]const u8) callconv(.c) ?*anyopaque,
    pw_stream_new: *const fn (*anyopaque, [*:0]const u8, ?*anyopaque) callconv(.c) ?*anyopaque,
    pw_stream_add_listener: *const fn (*anyopaque, *[8]usize, *const Events, ?*anyopaque) callconv(.c) void,
    pw_stream_connect: *const fn (*anyopaque, c_int, u32, c_int, [*]const *const anyopaque, u32) callconv(.c) c_int,
    pw_stream_update_params: *const fn (*anyopaque, [*]const *const anyopaque, u32) callconv(.c) c_int,
    pw_stream_dequeue_buffer: *const fn (*anyopaque) callconv(.c) ?*Got,
    pw_stream_queue_buffer: *const fn (*anyopaque, *Got) callconv(.c) c_int,
    pw_stream_destroy: *const fn (*anyopaque) callconv(.c) void,
};

/// Writes the descriptions PipeWire uses for what somebody can give or take.
const modifier = 0x20002;
const Pod = struct {
    b: [512]u8 align(8) = @splat(0),
    n: usize = 0,
    fn int(p: *Pod, v: u32) void {
        std.mem.writeInt(u32, p.b[p.n..][0..4], v, .native);
        p.n += 4;
    }
    fn begin(p: *Pod, kind: u32, param: u32) void {
        for ([_]u32{ 0, 15, kind, param }) |v| p.int(v);
    }
    /// A value of one or two numbers, or a choice between several.
    fn prop(p: *Pod, key: u32, choice: ?u32, kind: u32, wide: u32, values: []const u32) void {
        p.int(key);
        p.int(0);
        const size: u32 = @intCast(values.len * 4);
        if (choice) |ch| for ([_]u32{ size + 16, 19, ch, 0 }) |v| p.int(v);
        p.int(if (choice != null) wide * 4 else size);
        p.int(kind);
        for (values) |v| p.int(v);
        p.n = std.mem.alignForward(usize, p.n, 8);
    }
    /// A long number that both sides have to know about.
    fn must(p: *Pod, key: u32, value: u64) void {
        for ([_]u32{ key, 1 << 3, 8, 5 }) |v| p.int(v);
        std.mem.writeInt(u64, p.b[p.n..][0..8], value, .native);
        p.n += 8;
    }
    fn end(p: *Pod) void {
        std.mem.writeInt(u32, p.b[0..4], @intCast(p.n - 8), .native);
    }
};

var lib: *const Pipewire = undefined;
var loop: ?*anyopaque = null;
var context: ?*anyopaque = null;
var stream: ?*anyopaque = null;
var hook: [8]usize = @splat(0);
var width: u32 = 0;
var height: u32 = 0;
var swapped = false;
/// Pictures that could not be read, one after another.
var unread: u32 = 0;
var last: i64 = 0;
/// One that came too soon after the last. It counts if nothing newer follows, or the mouse
/// pointer would stand still a little before where it really stopped.
var held: ?*Got = null;
var small: []u32 = &.{};
const events: Events = .{ .state = changed, .param = described, .remove = gone, .process = arrived };

fn watch(l: *const Pipewire, fd: c_int, node: u32) !void {
    lib = l;
    l.pw_init(null, null);
    loop = l.pw_thread_loop_new("quikk-screen", null) orelse return error.NoPortal;
    errdefer unwatch(l);
    context = l.pw_context_new(l.pw_thread_loop_get_loop(loop.?), null, 0) orelse return error.NoPortal;
    const core = l.pw_context_connect_fd(context.?, fd, null, 0) orelse return error.NoPortal;
    stream = l.pw_stream_new(core, "Quikk", l.pw_properties_new_string("media.type=Video media.category=Capture media.role=Screen")) orelse return error.NoPortal;
    hook = @splat(0);
    held = null;
    width = 0;
    unread = 0;
    l.pw_stream_add_listener(stream.?, &hook, &events, null);
    // The first is the favourite, because ordinary memory is the fastest to read.
    const ordinary = wanted(false);
    const graphics = wanted(true);
    const params = [_]*const anyopaque{ &ordinary.b, &graphics.b };
    // Find it by itself, and give us memory we can read.
    if (l.pw_stream_connect(stream.?, 0, node, 1 | 4, &params, params.len) < 0) return error.NoPortal;
    if (l.pw_thread_loop_start(loop.?) < 0) return error.NoPortal;
}
/// The pictures we can use, in ordinary memory or in that of the graphics card.
fn wanted(graphics: bool) Pod {
    var p: Pod = .{};
    p.begin(0x40003, 3);
    p.prop(1, null, 3, 1, &.{2});
    p.prop(2, null, 3, 1, &.{1});
    // Blue first, as we want it, or red first. The first of the list is the favourite.
    p.prop(0x20001, 3, 3, 1, &.{ 8, 8, 12, 7, 11 });
    // Line by line. Every card has layouts of its own as well, which only it can read.
    if (graphics) p.must(modifier, 0);
    p.prop(0x20003, 1, 10, 2, &.{ 1920, 1080, 1, 1, 16384, 16384 });
    p.prop(0x20004, 1, 11, 2, &.{ 20, 1, 0, 1, 60, 1 });
    p.end();
    return p;
}
fn unwatch(l: *const Pipewire) void {
    if (loop) |x| l.pw_thread_loop_stop(x);
    if (stream) |x| l.pw_stream_destroy(x);
    if (context) |x| l.pw_context_destroy(x);
    if (loop) |x| l.pw_thread_loop_destroy(x);
    loop = null;
    stream = null;
    context = null;
}

fn changed(_: ?*anyopaque, _: c_int, now: c_int, _: ?[*:0]const u8) callconv(.c) void {
    if (now == -1) sink.ended(.failed);
}
/// Which size and order of colours it will be.
fn described(_: ?*anyopaque, id: u32, param: ?[*]align(8) const u8) callconv(.c) void {
    if (id != 4) return;
    const d = param orelse return;
    const int = struct {
        fn int(b: [*]const u8, at: usize) u32 {
            return std.mem.readInt(u32, b[at..][0..4], .native);
        }
    }.int;
    const end = int(d, 0) + 8;
    var graphics = false;
    var at: usize = 16;
    while (at + 16 <= end) {
        const key = int(d, at);
        const size = int(d, at + 8);
        // A choice of one has its value behind a longer head.
        const v = at + 16 + @as(usize, if (int(d, at + 12) == 19) 16 else 0);
        if (v + 4 > end) break;
        if (key == modifier) graphics = true;
        if (key == 0x20001) swapped = int(d, v) == 7 or int(d, v) == 11;
        if (key == 0x20003 and v + 8 <= end) {
            width = int(d, v);
            height = int(d, v + 4);
        }
        at += 16 + std.mem.alignForward(usize, size, 8);
    }
    var p: Pod = .{};
    p.begin(0x40004, 5);
    p.prop(6, 4, 4, 1, &.{if (graphics) 1 << in_graphics else 1 << 1 | 1 << 2});
    p.end();
    const params = [_]*const anyopaque{&p.b};
    _ = lib.pw_stream_update_params(stream.?, &params, 1);
}
fn arrived(_: ?*anyopaque) callconv(.c) void {
    const s = stream orelse return;
    // Only the newest counts.
    while (lib.pw_stream_dequeue_buffer(s)) |newer| {
        // Some only say that the mouse moved, and must not push out one that has a picture.
        if (held != null and isEmpty(newer)) {
            _ = lib.pw_stream_queue_buffer(s, newer);
            continue;
        }
        if (held) |h| _ = lib.pw_stream_queue_buffer(s, h);
        held = newer;
    }
    if (sys.now() - last >= 45) show(s);
}
fn isEmpty(got: *Got) bool {
    if (got.buffer.count == 0) return true;
    const d = got.buffer.list[0];
    // Memory of the card never says how much is in it, but may say that it is nothing of use.
    return if (d.kind == in_graphics) d.chunk.flags & 1 != 0 else d.chunk.size == 0;
}
/// The memory is taken back, for example when the size changes.
fn gone(_: ?*anyopaque, got: *Got) callconv(.c) void {
    if (held == got) held = null;
}
/// Shows what came too soon, once it is time.
fn catchUp() void {
    const l = loop orelse return;
    lib.pw_thread_loop_lock(l);
    defer lib.pw_thread_loop_unlock(l);
    if (held != null and sys.now() - last >= 45) if (stream) |s| show(s);
}
fn show(s: *anyopaque) void {
    const got = held orelse return;
    held = null;
    defer _ = lib.pw_stream_queue_buffer(s, got);
    if (isEmpty(got) or width == 0 or height == 0) return;
    const d = got.buffer.list[0];
    const now = sys.now();
    const stride: usize = @intCast(@max(0, d.chunk.stride));
    if (stride < width * 4 or stride % 4 != 0) return;
    const end = @as(usize, d.chunk.offset) + stride * height;
    if (d.kind == in_graphics) {
        const seen = Seen.open(@intCast(d.fd), end) catch {
            unread += 1;
            if (unread == 30) sink.ended(.failed);
            return;
        };
        defer seen.close();
        unread = 0;
        return use(seen.bytes.ptr + d.chunk.offset, stride, now);
    }
    const px = d.data orelse return;
    if (end > d.size) return;
    use(px + d.chunk.offset, stride, now);
}
fn use(from: [*]const u8, stride: usize, now: i64) void {
    if (@intFromPtr(from) % 4 != 0) return;
    last = now;
    shrink(@ptrCast(@alignCast(from)), stride / 4, width, height, swapped);
}

const in_graphics = 3;
/// Memory of the graphics card, while we look at it.
const Seen = struct {
    bytes: []align(std.heap.page_size_min) const u8,
    fd: c_int,

    fn open(fd: c_int, len: usize) !Seen {
        const p = c.mmap(null, len, .{ .READ = true }, .{ .TYPE = .SHARED }, fd, 0);
        if (p == c.MAP_FAILED) return error.Unreadable;
        const s: Seen = .{ .bytes = @as([*]align(std.heap.page_size_min) const u8, @ptrCast(@alignCast(p)))[0..len], .fd = fd };
        // Waits until the card is done drawing.
        s.tell(0);
        return s;
    }
    fn close(s: Seen) void {
        s.tell(4);
        _ = c.munmap(@ptrCast(@alignCast(@constCast(s.bytes.ptr))), s.bytes.len);
    }
    /// DMA_BUF_IOCTL_SYNC, for reading.
    fn tell(s: Seen, what: u64) void {
        const flags: u64 = 1 | what;
        while (c.ioctl(s.fd, @bitCast(@as(u32, 0x40086200)), &flags) < 0) switch (c.errno(-1)) {
            .INTR, .AGAIN => {},
            else => return,
        };
    }
};

/// Makes it fit, and puts the colours in our order.
fn shrink(px: [*]const u32, stride: usize, w: u32, h: u32, swap: bool) void {
    const fit = capture.fitting(w, h);
    if (fit[0] == w and fit[1] == h and !swap) return sink.picture(px, stride, w, h);
    const len = @as(usize, fit[0]) * fit[1];
    if (small.len != len) {
        gpa.free(small);
        small = gpa.alloc(u32, len) catch {
            small = &.{};
            return;
        };
    }
    for (0..fit[1]) |y| {
        const y0 = y * h / fit[1];
        const y1 = @max(y0 + 1, (y + 1) * h / fit[1]);
        for (small[y * fit[0] ..][0..fit[0]], 0..) |*o, x| {
            const x0 = x * w / fit[0];
            const x1 = @max(x0 + 1, (x + 1) * w / fit[0]);
            var r: u32 = 0;
            var g: u32 = 0;
            var b: u32 = 0;
            for (y0..y1) |yy| for (px[yy * stride ..][x0..x1]) |v| {
                r += v >> 16 & 255;
                g += v >> 8 & 255;
                b += v & 255;
            };
            const n: u32 = @intCast((x1 - x0) * (y1 - y0));
            o.* = if (swap) 0xff000000 | b / n << 16 | g / n << 8 | r / n else 0xff000000 | r / n << 16 | g / n << 8 | b / n;
        }
    }
    sink.picture(small.ptr, fit[0], fit[0], fit[1]);
}

// ---------------------------------------------------------------- X11

const Pointer = struct {
    XFixesGetCursorImage: *const fn (*anyopaque) callconv(.c) ?*Shape,

    /// The colours are multiplied with how much they cover, one to a long.
    const Shape = extern struct {
        x: c_short,
        y: c_short,
        w: c_ushort,
        h: c_ushort,
        hot_x: c_ushort,
        hot_y: c_ushort,
        serial: c_ulong,
        px: [*]const c_ulong,

        fn draw(s: *const Shape, to: [*]u32, stride: usize, w: usize, h: usize) void {
            const left = @as(i32, s.x) - s.hot_x;
            const top = @as(i32, s.y) - s.hot_y;
            for (0..s.h) |y| for (0..s.w) |x| {
                const tx = left + @as(i32, @intCast(x));
                const ty = top + @as(i32, @intCast(y));
                if (tx < 0 or ty < 0 or tx >= w or ty >= h) continue;
                const from: u32 = @truncate(s.px[y * s.w + x]);
                const rest = 255 - (from >> 24);
                const o = &to[@as(usize, @intCast(ty)) * stride + @as(usize, @intCast(tx))];
                var sum: u32 = 0xff000000;
                for ([_]u5{ 0, 8, 16 }) |at| sum |= @as(u32, @min(255, (from >> at & 255) + (o.* >> at & 255) * rest / 255)) << at;
                o.* = sum;
            };
        }
    };
};

fn throughX() !void {
    const x = try library.load(x11.X, &.{"libX11.so.6"});
    const d = x.XOpenDisplay(null) orelse return error.NoDisplay;
    defer _ = x.XCloseDisplay(d);
    const screen = x.XDefaultScreen(d);
    const pointer: ?Pointer = library.load(Pointer, &.{"libXfixes.so.3"}) catch null;
    while (on.load(.acquire)) {
        const began = sys.now();
        const w: c_uint = @intCast(x.XDisplayWidth(d, screen));
        const h: c_uint = @intCast(x.XDisplayHeight(d, screen));
        const i = x.XGetImage(d, x.XDefaultRootWindow(d), 0, 0, w, h, std.math.maxInt(c_ulong), 2) orelse return error.NoPicture;
        defer _ = x.XDestroyImage(i);
        if (i.bits != 32 or i.data == null) return error.NoPicture;
        if (pointer) |p| if (p.XFixesGetCursorImage(d)) |m| {
            defer _ = x.XFree(m);
            m.draw(@ptrCast(@alignCast(@constCast(i.data.?))), @as(usize, @intCast(i.stride)) / 4, w, h);
        };
        shrink(@ptrCast(@alignCast(i.data.?)), @as(usize, @intCast(i.stride)) / 4, w, h, false);
        sys.sleepMs(@intCast(std.math.clamp(50 - (sys.now() - began), 5, 50)));
    }
}
