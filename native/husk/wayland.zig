//! A Wayland window. Talks to the compositor directly, without any library, except for the
//! one that knows keyboard layouts.
const std = @import("std");
const sys = @import("core").sys;
const ui = @import("ui.zig");
const paths = @import("path.zig");
const desk = @import("desk.zig");
const linux = @import("linux.zig");
const library = @import("library.zig");
const held_keys = @import("held.zig");
const c = std.c;
const gpa = std.heap.c_allocator;

const Kind = enum { none, registry, compositor, shm, pool, buffer, surface, callback, seat, pointer, keyboard, wm, xdg_surface, toplevel, decorations, decoration, shapes, shape, scales, fraction, viewporter, viewport, clipboard, device, source, offer, exporter, exported };
/// What every object we made is. Its number is its place here.
var objects: std.ArrayList(Kind) = .empty;
var free_ids: std.ArrayList(u32) = .empty;
/// Things others copied. The compositor makes these, with numbers of its own.
const Offer = struct { id: u32, text: ?[:0]const u8 = null, files: bool = false, picture: bool = false };
/// What is being dragged over us, if it is files.
var dragged: u32 = 0;
var clipboard_version: u32 = 1;
var offers: std.ArrayList(Offer) = .empty;

var fd: c.fd_t = -1;
var out: std.ArrayList(u8) = .empty;
var in: std.ArrayList(u8) = .empty;
var in_fds: std.ArrayList(c.fd_t) = .empty;
var broken = false;
var bell: linux.Bell = undefined;

/// The few things there is only one of, and zero while there is none.
var the: struct {
    registry: u32 = 0,
    compositor: u32 = 0,
    shm: u32 = 0,
    seat: u32 = 0,
    wm: u32 = 0,
    decorations: u32 = 0,
    decoration: u32 = 0,
    shapes: u32 = 0,
    shape: u32 = 0,
    scales: u32 = 0,
    viewporter: u32 = 0,
    viewport: u32 = 0,
    clipboard: u32 = 0,
    device: u32 = 0,
    source: u32 = 0,
    offer: u32 = 0,
    surface: u32 = 0,
    xdg_surface: u32 = 0,
    toplevel: u32 = 0,
    pointer: u32 = 0,
    keyboard: u32 = 0,
    synced: u32 = 0,
    exporter: u32 = 0,
} = .{};
var compositor_version: u32 = 0;

var points_w: u32 = 1200;
var points_h: u32 = 780;
var asked_w: u32 = 0;
var asked_h: u32 = 0;
var scale: f32 = 1;
var configured = false;
var maximized = false;
/// Over everything, without a title bar.
var filling = false;
var system_bar = false;
var closed = false;
var serial: u32 = 0;
var enter_serial: u32 = 0;
var mouse: struct { x: f32 = 0, y: f32 = 0 } = .{};
pub var has_focus = false;
/// What other programs call our window, so that their dialogs open in front of it.
pub var name_for_others: [:0]const u8 = "";

// ---------------------------------------------------------------- the wire

fn new(k: Kind) u32 {
    if (free_ids.pop()) |i| {
        objects.items[i] = k;
        return i;
    }
    objects.append(gpa, k) catch unreachable;
    return @intCast(objects.items.len - 1);
}

/// Numbers go as they are, texts and lists with their length.
fn send(object: u32, op: u16, args: anytype) void {
    const from = out.items.len;
    out.appendSlice(gpa, &std.mem.toBytes(object)) catch return;
    out.appendSlice(gpa, &.{ 0, 0, 0, 0 }) catch return;
    inline for (args) |a| {
        if (@TypeOf(a) == u32 or @TypeOf(a) == i32) {
            out.appendSlice(gpa, &std.mem.toBytes(a)) catch return;
        } else {
            const text: []const u8 = a;
            out.appendSlice(gpa, &std.mem.toBytes(@as(u32, @intCast(text.len + 1)))) catch return;
            out.appendSlice(gpa, text) catch return;
            out.appendNTimes(gpa, 0, 4 - text.len % 4) catch return;
        }
    }
    const size: u32 = @intCast(out.items.len - from);
    std.mem.writeInt(u32, out.items[from + 4 ..][0..4], size << 16 | op, .native);
}
fn n(v: anytype) u32 {
    return @intCast(v);
}

const Control = extern struct { len: usize, level: c_int, kind: c_int, fds: [8]c.fd_t align(@alignOf(usize)) };
/// Sends what is waiting, with a file alongside if there is one.
fn flush(file: ?c.fd_t) void {
    var done: usize = 0;
    while (done < out.items.len and !broken) {
        var io = [_]c.iovec_const{.{ .base = out.items[done..].ptr, .len = out.items.len - done }};
        var control: Control = .{ .len = @sizeOf(usize) + 8 + 4, .level = 1, .kind = 1, .fds = undefined };
        const with = done == 0 and file != null;
        if (with) control.fds[0] = file.?;
        const m: c.msghdr_const = .{ .name = null, .namelen = 0, .iov = &io, .iovlen = 1, .control = if (with) &control else null, .controllen = if (with) @intCast(std.mem.alignForward(usize, control.len, @sizeOf(usize))) else 0, .flags = 0 };
        const sent = c.sendmsg(fd, &m, c.MSG.NOSIGNAL);
        if (sent <= 0) {
            broken = true;
        } else done += @intCast(sent);
    }
    out.clearRetainingCapacity();
}
fn sendWith(file: c.fd_t, object: u32, op: u16, args: anytype) void {
    flush(null);
    send(object, op, args);
    flush(file);
}

/// Takes in what is there, and waits for something first if asked to.
fn receive(wait: bool) void {
    var buf: [16 << 10]u8 = undefined;
    var first = wait;
    while (!broken) {
        var io = [_]c.iovec{.{ .base = &buf, .len = buf.len }};
        var control: Control = undefined;
        var m: c.msghdr = .{ .name = null, .namelen = 0, .iov = &io, .iovlen = 1, .control = &control, .controllen = @sizeOf(Control), .flags = 0 };
        const got = c.recvmsg(fd, &m, c.MSG.CMSG_CLOEXEC | if (first) 0 else @as(u32, c.MSG.DONTWAIT));
        if (got < 0) {
            if (c.errno(got) == .AGAIN) return;
            if (c.errno(got) == .INTR) continue;
        }
        if (got <= 0) {
            broken = true;
            return;
        }
        first = false;
        if (m.controllen >= @sizeOf(usize) + 8 and control.kind == 1) {
            const count = @min(8, (control.len - @sizeOf(usize) - 8) / 4);
            in_fds.appendSlice(gpa, control.fds[0..count]) catch return;
        }
        in.appendSlice(gpa, buf[0..@intCast(got)]) catch return;
    }
}

/// Reads the parts of a message one after the other.
const Args = struct {
    b: []const u8,
    fn int(a: *Args) u32 {
        if (a.b.len < 4) return 0;
        defer a.b = a.b[4..];
        return std.mem.readInt(u32, a.b[0..4], .native);
    }
    fn fixed(a: *Args) f32 {
        return @as(f32, @floatFromInt(@as(i32, @bitCast(a.int())))) / 256;
    }
    fn list(a: *Args) []const u8 {
        const len = @min(a.int(), a.b.len);
        defer a.b = a.b[@min(a.b.len, std.mem.alignForward(usize, len, 4))..];
        return a.b[0..len];
    }
    fn text(a: *Args) []const u8 {
        return std.mem.sliceTo(a.list(), 0);
    }
};

fn dispatch() void {
    var at: usize = 0;
    // Copied out, because handling a message can read more of them.
    while (in.items.len - at >= 8) {
        const object = std.mem.readInt(u32, in.items[at..][0..4], .native);
        const word = std.mem.readInt(u32, in.items[at + 4 ..][0..4], .native);
        const size = word >> 16;
        if (size < 8) {
            broken = true;
            return;
        }
        if (in.items.len - at < size) break;
        const body = gpa.dupe(u8, in.items[at + 8 .. at + size]) catch return;
        defer gpa.free(body);
        at += size;
        var args: Args = .{ .b = body };
        event(object, @truncate(word), &args);
    }
    in.replaceRange(gpa, 0, at, &.{}) catch {};
}

fn event(object: u32, op: u16, a: *Args) void {
    if (object >= 0xff000000) {
        if (op == 0) for (offers.items) |*o| if (o.id == object) {
            const mime = a.text();
            if (o.text == null and (std.mem.eql(u8, mime, "text/plain;charset=utf-8") or std.mem.eql(u8, mime, "UTF8_STRING")))
                o.text = if (mime[0] == 't') "text/plain;charset=utf-8" else "UTF8_STRING";
            if (std.mem.eql(u8, mime, files_type)) o.files = true;
            if (std.mem.eql(u8, mime, picture_type)) o.picture = true;
        };
        return;
    }
    if (object == 1) {
        if (op == 0) broken = true else {
            const id = a.int();
            if (id < objects.items.len) {
                objects.items[id] = .none;
                free_ids.append(gpa, id) catch {};
            }
        }
        return;
    }
    if (object >= objects.items.len) return;
    switch (objects.items[object]) {
        .registry => if (op == 0) found(a),
        .callback => the.synced = object,
        .wm => send(the.wm, 3, .{a.int()}),
        .buffer => for (&buffers) |*b| {
            if (b.id == object) b.busy = false;
        },
        .toplevel => switch (op) {
            0 => {
                asked_w = a.int();
                asked_h = a.int();
                maximized = false;
                filling = false;
                const states = a.list();
                var i: usize = 0;
                while (i + 4 <= states.len) : (i += 4) {
                    const s = std.mem.readInt(u32, states[i..][0..4], .native);
                    // Filling the screen, or one side of it.
                    if (s == 1 or s == 2) maximized = true;
                    if (s == 2) filling = true;
                }
            },
            1 => closed = true,
            else => {},
        },
        .xdg_surface => {
            send(the.xdg_surface, 4, .{a.int()});
            configured = true;
            if (asked_w > 0 and asked_h > 0) {
                points_w = asked_w;
                points_h = asked_h;
            }
            tell();
        },
        .exported => if (op == 0) {
            name_for_others = std.fmt.allocPrintSentinel(gpa, "wayland:{s}", .{a.text()}, 0) catch "";
        },
        .decoration => {
            system_bar = a.int() == 2;
            desk.redraw();
        },
        .fraction => {
            scale = @as(f32, @floatFromInt(a.int())) / 120;
            tell();
        },
        .surface => if (op == 2 and the.scales == 0) {
            scale = @floatFromInt(std.math.clamp(a.int(), 1, 4));
            tell();
        },
        .seat => if (op == 0) {
            const has = a.int();
            if (has & 1 != 0 and the.pointer == 0) {
                the.pointer = new(.pointer);
                send(the.seat, 0, .{the.pointer});
                if (the.shapes != 0) {
                    the.shape = new(.shape);
                    send(the.shapes, 1, .{ the.shape, the.pointer });
                }
            }
            if (has & 2 != 0 and the.keyboard == 0) {
                the.keyboard = new(.keyboard);
                send(the.seat, 1, .{the.keyboard});
            }
        },
        .pointer => pointer(op, a),
        .keyboard => keys(op, a),
        .device => switch (op) {
            0 => offers.append(gpa, .{ .id = a.int() }) catch {},
            1 => {
                const at = a.int();
                _ = a.int();
                _ = a.int();
                _ = a.int();
                const id = a.int();
                for (offers.items) |o| if (o.id == id and o.files) {
                    dragged = id;
                    send(id, 0, .{ at, @as([]const u8, files_type) });
                    // Only to copy, never to move.
                    if (clipboard_version >= 3) send(id, 4, .{ @as(u32, 1), @as(u32, 1) });
                };
            },
            2 => dropOffer(),
            4 => if (dragged != 0) {
                const list = fetch(dragged, files_type, 1 << 20);
                if (list != null and clipboard_version >= 3) send(dragged, 3, .{});
                dropOffer();
                if (list) |l| {
                    defer gpa.free(l);
                    _ = @import("taken.zig").eachFile(l, desk.tookFile);
                }
            },
            5 => {
                the.offer = a.int();
                var i: usize = 0;
                while (i < offers.items.len) if (offers.items[i].id == the.offer or offers.items[i].id == dragged) {
                    i += 1;
                } else send(offers.swapRemove(i).id, 2, .{});
            },
            else => {},
        },
        .source => switch (op) {
            1 => if (in_fds.items.len > 0) {
                const to = in_fds.orderedRemove(0);
                // Whoever asked may read slowly.
                const own = gpa.dupe(u8, copied) catch return;
                (std.Thread.spawn(.{}, give, .{ to, own }) catch return).detach();
            },
            2 => {
                send(object, 1, .{});
                if (the.source == object) the.source = 0;
            },
            else => {},
        },
        else => {},
    }
}

fn found(a: *Args) void {
    const name = a.int();
    const what = a.text();
    const version = a.int();
    const known = .{
        .{ "wl_compositor", Kind.compositor, "compositor", 6 },
        .{ "wl_shm", Kind.shm, "shm", 1 },
        .{ "wl_seat", Kind.seat, "seat", 5 },
        .{ "xdg_wm_base", Kind.wm, "wm", 2 },
        .{ "zxdg_decoration_manager_v1", Kind.decorations, "decorations", 1 },
        .{ "wp_cursor_shape_manager_v1", Kind.shapes, "shapes", 1 },
        .{ "wp_fractional_scale_manager_v1", Kind.scales, "scales", 1 },
        .{ "wp_viewporter", Kind.viewporter, "viewporter", 1 },
        .{ "wl_data_device_manager", Kind.clipboard, "clipboard", 3 },
        .{ "zxdg_exporter_v2", Kind.exporter, "exporter", 1 },
    };
    inline for (known) |k| if (std.mem.eql(u8, what, k[0]) and @field(the, k[2]) == 0) {
        const id = new(k[1]);
        @field(the, k[2]) = id;
        const use: u32 = @min(version, k[3]);
        if (k[1] == .compositor) compositor_version = use;
        if (k[1] == .clipboard) clipboard_version = use;
        send(the.registry, 0, .{ name, @as([]const u8, k[0]), use, id });
    };
}

// ---------------------------------------------------------------- opening

/// Waits until the compositor has answered everything so far.
fn sync() !void {
    const id = new(.callback);
    send(1, 0, .{id});
    flush(null);
    while (the.synced != id) {
        receive(true);
        dispatch();
        if (broken) return error.NoWayland;
    }
}

pub fn open(o: linux.Open) !void {
    const name = sys.env("WAYLAND_DISPLAY") orelse "wayland-0";
    var address: c.sockaddr.un = .{ .path = @splat(0) };
    const path = if (name[0] == '/') name else try std.fmt.allocPrint(gpa, "{s}/{s}", .{ sys.env("XDG_RUNTIME_DIR") orelse return error.NoWayland, name });
    if (path.len >= address.path.len) return error.NoWayland;
    for (path, 0..) |ch, i| address.path[i] = @intCast(ch);
    fd = c.socket(c.AF.UNIX, c.SOCK.STREAM | c.SOCK.CLOEXEC, 0);
    if (fd < 0 or c.connect(fd, @ptrCast(&address), @sizeOf(c.sockaddr.un)) != 0) return error.NoWayland;
    bell = try .init();
    try objects.appendNTimes(gpa, .none, 2);
    the.registry = new(.registry);
    send(1, 1, .{the.registry});
    try sync();
    if (the.compositor == 0 or the.shm == 0 or the.wm == 0) return error.NoWayland;
    keyboard_library = library.load(Xkb, &.{"libxkbcommon.so.0"}) catch null;

    points_w = @round(o.w);
    points_h = @round(o.h);
    the.surface = new(.surface);
    send(the.compositor, 0, .{the.surface});
    the.xdg_surface = new(.xdg_surface);
    send(the.wm, 2, .{ the.xdg_surface, the.surface });
    the.toplevel = new(.toplevel);
    send(the.xdg_surface, 1, .{the.toplevel});
    send(the.toplevel, 2, .{o.title});
    send(the.toplevel, 3, .{@as([]const u8, "quikk")});
    send(the.toplevel, 8, .{ @as(u32, @round(o.min_w)), @as(u32, @round(o.min_h)) + bar_height });
    if (the.decorations != 0) {
        the.decoration = new(.decoration);
        send(the.decorations, 1, .{ the.decoration, the.toplevel });
        send(the.decoration, 1, .{@as(u32, 2)});
    }
    if (the.scales != 0 and the.viewporter != 0) {
        send(the.scales, 1, .{ new(.fraction), the.surface });
        the.viewport = new(.viewport);
        send(the.viewporter, 1, .{ the.viewport, the.surface });
    } else the.scales = 0;
    if (the.clipboard != 0 and the.seat != 0) {
        the.device = new(.device);
        send(the.clipboard, 1, .{ the.device, the.seat });
    }
    if (the.exporter != 0) send(the.exporter, 1, .{ new(.exported), the.surface });
    // An empty commit asks how large the window should be.
    send(the.surface, 6, .{});
    while (!configured) try sync();
    try sync();
}

fn tell() void {
    if (!configured) return;
    desk.resized(@round(@as(f32, @floatFromInt(points_w)) * scale), @round(@as(f32, @floatFromInt(points_h)) * scale), scale);
}

const bar_height = 36;
pub fn bar() f32 {
    return if (system_bar or filling) 0 else bar_height;
}
pub fn fullscreen(on: bool) void {
    if (on) send(the.toplevel, 11, .{@as(u32, 0)}) else send(the.toplevel, 12, .{});
}
pub fn press(p: linux.Press) void {
    switch (p) {
        .move => send(the.toplevel, 5, .{ the.seat, serial }),
        .close => closed = true,
        .minimize => send(the.toplevel, 13, .{}),
        .maximize => send(the.toplevel, if (maximized) 10 else 9, .{}),
    }
}

pub fn wake() void {
    bell.ring();
}
pub fn step(ms: ?u32) bool {
    flush(null);
    var wait = ms;
    if (repeat_at != 0) wait = @min(wait orelse std.math.maxInt(u32), @as(u32, @intCast(@max(0, repeat_at - sys.now()))));
    bell.wait(fd, wait);
    receive(false);
    dispatch();
    if (repeat_at != 0 and sys.now() >= repeat_at) {
        repeat_at = sys.now() + @divTrunc(1000, @max(1, repeat_rate));
        pressKey(repeat_key);
    }
    flush(null);
    return !closed and !broken;
}

// ---------------------------------------------------------------- pictures

const Buffer = struct { id: u32 = 0, w: u32 = 0, h: u32 = 0, px: []align(std.heap.page_size_min) u8 = &.{}, busy: bool = false };
/// One is on screen while the next is drawn.
var buffers: [3]Buffer = @splat(.{});

fn memory(len: usize) !struct { file: c.fd_t, px: []align(std.heap.page_size_min) u8 } {
    const file = c.memfd_create("quikk", 1);
    if (file < 0) return error.NoMemory;
    errdefer _ = c.close(file);
    if (c.ftruncate(file, @intCast(len)) != 0) return error.NoMemory;
    const at = c.mmap(null, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, file, 0);
    if (at == c.MAP_FAILED) return error.NoMemory;
    return .{ .file = file, .px = @as([*]align(std.heap.page_size_min) u8, @ptrCast(@alignCast(at)))[0..len] };
}
fn drop(b: *Buffer) void {
    if (b.id == 0) return;
    send(b.id, 0, .{});
    _ = c.munmap(b.px.ptr, b.px.len);
    b.* = .{};
}
/// `format` is 0 with transparency and 1 without.
fn make(w: u32, h: u32, format: u32) !Buffer {
    const len = w * h * 4;
    const m = try memory(len);
    defer _ = c.close(m.file);
    const pool = new(.pool);
    sendWith(m.file, the.shm, 0, .{ pool, len });
    const id = new(.buffer);
    send(pool, 0, .{ id, @as(u32, 0), w, h, w * 4, format });
    send(pool, 1, .{});
    return .{ .id = id, .w = w, .h = h, .px = m.px };
}

pub fn show(px: []const u32, w: u32, h: u32) void {
    if (!configured) return;
    const b = for (&buffers) |*x| {
        if (!x.busy) break x;
    } else {
        // All are still being looked at. Another try comes soon.
        desk.redrawIn(8);
        return;
    };
    if (b.w != w or b.h != h) {
        drop(b);
        b.* = make(w, h, 1) catch return;
    }
    @memcpy(b.px, std.mem.sliceAsBytes(px));
    send(the.surface, 1, .{ b.id, @as(u32, 0), @as(u32, 0) });
    if (the.viewport != 0) send(the.viewport, 2, .{ points_w, points_h }) else if (compositor_version >= 3) send(the.surface, 8, .{@as(u32, @round(scale))});
    if (compositor_version >= 4) send(the.surface, 9, .{ @as(u32, 0), @as(u32, 0), w, h }) else send(the.surface, 2, .{ @as(u32, 0), @as(u32, 0), @as(u32, std.math.maxInt(i32)), @as(u32, std.math.maxInt(i32)) });
    send(the.surface, 6, .{});
    b.busy = true;
    flush(null);
}

// ---------------------------------------------------------------- mouse

const edge = 6;
/// Which edge of the window the mouse is at, for windows without a frame of their own.
fn atEdge() u32 {
    if (system_bar or maximized) return 0;
    const w: f32 = @floatFromInt(points_w);
    const h: f32 = @floatFromInt(points_h);
    var e: u32 = 0;
    if (mouse.y < edge) e |= 1 else if (mouse.y > h - edge) e |= 2;
    if (mouse.x < edge) e |= 4 else if (mouse.x > w - edge) e |= 8;
    return e;
}

fn pointer(op: u16, a: *Args) void {
    switch (op) {
        0, 2 => {
            if (op == 0) {
                enter_serial = a.int();
                _ = a.int();
                cursor_now = null;
            } else _ = a.int();
            mouse = .{ .x = a.fixed(), .y = a.fixed() };
            desk.place(mouse.x * scale, mouse.y * scale, shift);
            pointAt();
            desk.redraw();
        },
        1 => desk.left(),
        3 => {
            serial = a.int();
            _ = a.int();
            const button = a.int();
            const down = a.int() == 1;
            desk.place(mouse.x * scale, mouse.y * scale, shift);
            if (button == 0x110 and down and atEdge() != 0) return send(the.toplevel, 6, .{ the.seat, serial, atEdge() });
            if (button == 0x110) if (down) desk.mouseDown() else desk.mouseUp();
            if (button == 0x111 and down) desk.otherMouseDown();
        },
        4 => {
            _ = a.int();
            if (a.int() == 0) desk.wheel(-a.fixed() * 3);
        },
        else => {},
    }
}

var wanted: ui.Cursor = .arrow;
var cursor_now: ?u32 = null;
pub fn cursor(k: ui.Cursor) void {
    wanted = k;
    pointAt();
}
fn pointAt() void {
    if (the.pointer == 0 or enter_serial == 0) return;
    // The names of the pictures, as the compositor numbers them.
    const k: u32 = switch (atEdge()) {
        1 => 19,
        2 => 22,
        4 => 25,
        8 => 18,
        5 => 21,
        9 => 20,
        6 => 24,
        10 => 23,
        else => switch (wanted) {
            .arrow => 1,
            .hand => 4,
            .text => 9,
        },
    };
    if (cursor_now == k) return;
    cursor_now = k;
    if (the.shape != 0) return send(the.shape, 1, .{ enter_serial, k });
    drawCursor(k == 9);
}

var own_cursors: [2]u32 = @splat(0);
/// For compositors that leave the mouse pointer to us.
fn drawCursor(text: bool) void {
    const side = 32;
    const at: u32 = if (text) 8 else 1;
    const which = @intFromBool(text);
    if (own_cursors[which] == 0) {
        const b = make(side, side, 0) catch return;
        @memset(b.px, 0);
        const d = if (text) "M5 1h6M5 17h6M8 1v16" else "M1 1v15l4-4 3 6 2.5-1.2-3-5.8h5.5z";
        for ([_]struct { f32, u32 }{ .{ 3, 0 }, .{ if (text) 1.2 else 0, 0xffffff } }) |layer| {
            var p = paths.Path.parse(d) catch return;
            defer p.deinit();
            const m = (if (layer[0] > 0) p.stroke(layer[0], null) else p.fill()) catch return;
            defer gpa.free(m.cover);
            for (0..m.h) |y| for (0..m.w) |x| {
                const ox = m.x + @as(i32, @intCast(x));
                const oy = m.y + @as(i32, @intCast(y));
                if (ox < 0 or oy < 0 or ox >= side or oy >= side) continue;
                const q = b.px[(@as(usize, @intCast(oy)) * side + @as(usize, @intCast(ox))) * 4 ..][0..4];
                const v: u32 = m.cover[y * m.w + x];
                for (q[0..3], [_]u32{ layer[1] & 255, layer[1] >> 8 & 255, layer[1] >> 16 }) |*o, ink| o.* = @intCast((ink * v + o.* * (255 - v)) / 255);
                q[3] = @intCast(v + q[3] * (255 - v) / 255);
            };
        }
        const s = new(.surface);
        send(the.compositor, 0, .{s});
        send(s, 1, .{ b.id, @as(u32, 0), @as(u32, 0) });
        send(s, 2, .{ @as(u32, 0), @as(u32, 0), @as(u32, side), @as(u32, side) });
        send(s, 6, .{});
        own_cursors[which] = s;
    }
    send(the.pointer, 0, .{ enter_serial, own_cursors[which], at, if (text) @as(u32, 9) else at });
}

// ---------------------------------------------------------------- keyboard

const Xkb = struct {
    xkb_context_new: *const fn (c_int) callconv(.c) ?*anyopaque,
    xkb_keymap_new_from_string: *const fn (?*anyopaque, [*]const u8, c_int, c_int) callconv(.c) ?*anyopaque,
    xkb_keymap_key_repeats: *const fn (?*anyopaque, u32) callconv(.c) c_int,
    xkb_state_new: *const fn (?*anyopaque) callconv(.c) ?*anyopaque,
    xkb_state_update_mask: *const fn (?*anyopaque, u32, u32, u32, u32, u32, u32) callconv(.c) c_int,
    xkb_state_key_get_one_sym: *const fn (?*anyopaque, u32) callconv(.c) u32,
    xkb_state_key_get_utf8: *const fn (?*anyopaque, u32, [*]u8, usize) callconv(.c) c_int,
    xkb_state_mod_name_is_active: *const fn (?*anyopaque, [*:0]const u8, c_int) callconv(.c) c_int,
    xkb_compose_table_new_from_locale: *const fn (?*anyopaque, [*:0]const u8, c_int) callconv(.c) ?*anyopaque,
    xkb_compose_state_new: *const fn (?*anyopaque, c_int) callconv(.c) ?*anyopaque,
    xkb_compose_state_feed: *const fn (?*anyopaque, u32) callconv(.c) c_int,
    xkb_compose_state_get_status: *const fn (?*anyopaque) callconv(.c) c_int,
    xkb_compose_state_get_utf8: *const fn (?*anyopaque, [*]u8, usize) callconv(.c) c_int,
    xkb_compose_state_reset: *const fn (?*anyopaque) callconv(.c) void,
};
var keyboard_library: ?Xkb = null;
var context: ?*anyopaque = null;
var keymap: ?*anyopaque = null;
var keyboard: ?*anyopaque = null;
/// Accents that are typed before their letter.
var compose: ?*anyopaque = null;
var shift = false;
var ctrl = false;
var repeat_rate: u32 = 25;
var repeat_delay: u32 = 600;
var repeat_at: i64 = 0;
var repeat_key: u32 = 0;

fn keys(op: u16, a: *Args) void {
    const x = if (keyboard_library) |*l| l else {
        if (op == 0 and in_fds.items.len > 0) _ = c.close(in_fds.orderedRemove(0));
        return;
    };
    switch (op) {
        0 => {
            if (in_fds.items.len == 0) return;
            const file = in_fds.orderedRemove(0);
            defer _ = c.close(file);
            if (a.int() != 1) return;
            const len = a.int();
            const at = c.mmap(null, len, .{ .READ = true }, .{ .TYPE = .PRIVATE }, file, 0);
            if (at == c.MAP_FAILED) return;
            defer _ = c.munmap(@ptrCast(@alignCast(at)), len);
            if (context == null) {
                context = x.xkb_context_new(0);
                const locale = sys.env("LC_ALL") orelse sys.env("LC_CTYPE") orelse sys.env("LANG") orelse "C";
                const z = gpa.dupeSentinel(u8, locale, 0) catch return;
                if (x.xkb_compose_table_new_from_locale(context, z, 0)) |t| compose = x.xkb_compose_state_new(t, 0);
            }
            keymap = x.xkb_keymap_new_from_string(context, @ptrCast(at), 1, 0);
            keyboard = if (keymap != null) x.xkb_state_new(keymap) else null;
        },
        1, 2 => {
            has_focus = op == 1;
            if (!has_focus) held_keys.letGo();
            repeat_at = 0;
            serial = a.int();
            desk.redraw();
        },
        3 => {
            serial = a.int();
            _ = a.int();
            const code = a.int() + 8;
            const down = a.int() == 1;
            held_keys.tell(code - 8, down);
            if (keyboard == null) return;
            if (!down) {
                if (repeat_key == code) repeat_at = 0;
                return;
            }
            if (repeat_rate > 0 and x.xkb_keymap_key_repeats(keymap, code) != 0) {
                repeat_key = code;
                repeat_at = sys.now() + repeat_delay;
            }
            pressKey(code);
        },
        4 => {
            _ = a.int();
            const held = a.int();
            const latched = a.int();
            const locked = a.int();
            if (keyboard == null) return;
            _ = x.xkb_state_update_mask(keyboard, held, latched, locked, 0, 0, a.int());
            shift = x.xkb_state_mod_name_is_active(keyboard, "Shift", 8) > 0;
            ctrl = x.xkb_state_mod_name_is_active(keyboard, "Control", 8) > 0 and x.xkb_state_mod_name_is_active(keyboard, "Mod1", 8) <= 0;
        },
        5 => {
            repeat_rate = a.int();
            repeat_delay = a.int();
        },
        else => {},
    }
}

fn pressKey(code: u32) void {
    const x = if (keyboard_library) |*l| l else return;
    const sym = x.xkb_state_key_get_one_sym(keyboard, code);
    var buf: [64]u8 = undefined;
    if (compose != null and !ctrl) {
        _ = x.xkb_compose_state_feed(compose, sym);
        switch (x.xkb_compose_state_get_status(compose)) {
            1 => return,
            2 => {
                const len = x.xkb_compose_state_get_utf8(compose, &buf, buf.len);
                x.xkb_compose_state_reset(compose);
                if (len > 0) desk.typed(buf[0..@min(buf.len - 1, n(len))]);
                return;
            },
            3 => return x.xkb_compose_state_reset(compose),
            else => {},
        }
    }
    if (linux.keyOf(sym)) |k| if (desk.key(k, shift, ctrl)) return;
    if (ctrl) return;
    const len = x.xkb_state_key_get_utf8(keyboard, code, &buf, buf.len);
    if (len > 0) desk.typed(buf[0..@min(buf.len - 1, n(len))]);
}

// ---------------------------------------------------------------- copy and paste

var copied: []const u8 = "";
pub fn copy(text: []const u8) void {
    copied = text;
    if (the.device == 0) return;
    the.source = new(.source);
    send(the.clipboard, 0, .{the.source});
    for ([_][]const u8{ "text/plain;charset=utf-8", "UTF8_STRING", "text/plain" }) |mime| send(the.source, 0, .{mime});
    send(the.device, 1, .{ the.source, serial });
}
fn give(to: c.fd_t, text: []u8) void {
    defer gpa.free(text);
    defer _ = c.close(to);
    // Whoever asked may be gone already, which must not end us.
    var set: c.sigset_t = undefined;
    _ = c.sigemptyset(&set);
    _ = c.sigaddset(&set, .PIPE);
    var before: c.sigset_t = undefined;
    _ = c.pthread_sigmask(c.SIG.BLOCK, &set, &before);
    var done: usize = 0;
    while (done < text.len) {
        const k = c.write(to, text[done..].ptr, text.len - done);
        if (k <= 0) return;
        done += @intCast(k);
    }
}
const files_type = "text/uri-list";
const picture_type = "image/png";
fn dropOffer() void {
    for (offers.items, 0..) |o, i| if (o.id == dragged) {
        send(offers.swapRemove(i).id, 2, .{});
        break;
    };
    dragged = 0;
}
pub fn pasteAs(what: linux.Other) ?[]u8 {
    if (the.source != 0) return null;
    for (offers.items) |o| if (o.id == the.offer and (if (what == .files) o.files else o.picture))
        return fetch(o.id, if (what == .files) files_type else picture_type, 64 << 20);
    return null;
}
pub fn paste() ?[]u8 {
    // Asking ourselves would wait for ourselves.
    if (the.source != 0) return gpa.dupe(u8, copied) catch null;
    const mime = for (offers.items) |o| {
        if (o.id == the.offer) break o.text orelse return null;
    } else return null;
    return fetch(the.offer, mime, 1 << 20);
}
/// What another program offers, in one of its forms.
fn fetch(offer: u32, mime: []const u8, most: usize) ?[]u8 {
    var fds: [2]c.fd_t = undefined;
    if (c.pipe2(&fds, .{ .CLOEXEC = true, .NONBLOCK = true }) != 0) return null;
    defer _ = c.close(fds[0]);
    sendWith(fds[1], offer, 1, .{mime});
    _ = c.close(fds[1]);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    // As long as something keeps coming.
    var until = sys.now() + 1000;
    while (sys.now() < until and text.items.len < most) {
        var p = [_]c.pollfd{.{ .fd = fds[0], .events = 1, .revents = 0 }};
        if (c.poll(&p, 1, 200) <= 0) continue;
        var buf: [32 << 10]u8 = undefined;
        const got = c.read(fds[0], &buf, buf.len);
        if (got <= 0) break;
        until = sys.now() + 1000;
        text.appendSlice(gpa, buf[0..@intCast(got)]) catch return null;
    }
    return text.toOwnedSlice(gpa) catch null;
}
