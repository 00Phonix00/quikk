//! Linux: a Wayland window where there is Wayland, an X11 one otherwise, and what both share.
const std = @import("std");
const sys = @import("core").sys;
const ui = @import("ui.zig");
const desk = @import("desk.zig");
const library = @import("library.zig");
const taken = @import("taken.zig");
const wayland = @import("wayland.zig");
const x11 = @import("x11.zig");
const gpa = std.heap.c_allocator;
pub const date = @import("unix.zig").date;

pub const Open = struct { title: []const u8, w: f64, h: f64, min_w: f64, min_h: f64 };
pub var on_wayland = false;

pub fn open(o: Open) !void {
    if (sys.env("WAYLAND_DISPLAY") != null or sys.env("DISPLAY") == null) {
        if (wayland.open(o)) {
            on_wayland = true;
            return;
        } else |e| if (sys.env("DISPLAY") == null) return e;
    }
    try x11.open(o);
}
pub fn wake() void {
    if (on_wayland) wayland.wake() else x11.wake();
}
pub fn step(ms: ?u32) bool {
    return if (on_wayland) wayland.step(ms) else x11.step(ms);
}
/// How tall the title bar is that we have to draw ourselves, in points.
pub fn bar() f32 {
    return if (on_wayland) wayland.bar() else 0;
}
pub const Press = enum { move, close, minimize, maximize };
pub fn press(p: Press) void {
    if (on_wayland) wayland.press(p);
}
pub fn fullscreen(on: bool) void {
    if (on_wayland) wayland.fullscreen(on);
}
pub fn show(px: []const u32, w: u32, h: u32) void {
    if (on_wayland) wayland.show(px, w, h) else x11.show(px, w, h);
}
pub fn cursor(c: ui.Cursor) void {
    if (on_wayland) wayland.cursor(c) else x11.cursor(c);
}
pub fn copy(text: []const u8) void {
    if (on_wayland) wayland.copy(text) else x11.copy(text);
}
pub fn paste() ?[]u8 {
    return if (on_wayland) wayland.paste() else x11.paste();
}
/// Files that were copied in a file manager.
pub fn pasteFiles() bool {
    const list = (if (on_wayland) wayland.pasteAs(.files) else x11.pasteAs(.files)) orelse return false;
    defer gpa.free(list);
    return taken.eachFile(list, desk.tookFile);
}
pub fn pastePicture(most: usize) ?taken.Image {
    const data = (if (on_wayland) wayland.pasteAs(.picture) else x11.pasteAs(.picture)) orelse return null;
    defer gpa.free(data);
    return unpack(data, most);
}
/// A picture in one of the usual formats.
pub fn unpack(data: []const u8, most: usize) ?taken.Image {
    const p = library.load(Pixbuf, &.{"libgdk_pixbuf-2.0.so.0"}) catch return null;
    const l = p.gdk_pixbuf_loader_new() orelse return null;
    defer p.g_object_unref(l);
    const whole = p.gdk_pixbuf_loader_write(l, data.ptr, data.len, null) != 0;
    if (p.gdk_pixbuf_loader_close(l, null) == 0 or !whole) return null;
    return shrunk(&p, p.gdk_pixbuf_loader_get_pixbuf(l) orelse return null, most);
}
pub const Other = enum { files, picture };
pub fn focused() bool {
    return if (on_wayland) wayland.has_focus else x11.has_focus;
}
/// How the portal knows our window. Empty when there is no way to say.
pub fn parent() [:0]const u8 {
    return if (on_wayland) wayland.name_for_others else x11.nameForOthers();
}
pub fn theme(_: bool, _: ui.Color) void {}

// ---------------------------------------------------------------- sounds

const Spec = extern struct { format: u32, rate: u32, channels: u8 };
const Pulse = struct {
    pa_simple_new: *const fn (?[*:0]const u8, [*:0]const u8, c_int, ?[*:0]const u8, [*:0]const u8, *const Spec, ?*const anyopaque, ?*const anyopaque, ?*c_int) callconv(.c) ?*anyopaque,
    pa_simple_write: *const fn (*anyopaque, *const anyopaque, usize, ?*c_int) callconv(.c) c_int,
    pa_simple_drain: *const fn (*anyopaque, ?*c_int) callconv(.c) c_int,
    pa_simple_free: *const fn (*anyopaque) callconv(.c) void,
};
pub fn play(wav: []align(4) u8) void {
    (std.Thread.spawn(.{}, playing, .{wav}) catch return gpa.free(wav)).detach();
}
fn playing(wav: []align(4) u8) void {
    defer gpa.free(wav);
    const p = library.load(Pulse, &.{"libpulse-simple.so.0"}) catch return;
    const s = p.pa_simple_new(null, "Quikk", 1, null, "Notifications", &.{ .format = 3, .rate = 48_000, .channels = 1 }, null, null, null) orelse return;
    defer p.pa_simple_free(s);
    _ = p.pa_simple_write(s, wav[44..].ptr, wav.len - 44, null);
    _ = p.pa_simple_drain(s, null);
}

// ---------------------------------------------------------------- other programs

extern "c" fn posix_spawnp(pid: *c_int, file: [*:0]const u8, actions: ?*const anyopaque, attr: ?*const anyopaque, argv: [*:null]const ?[*:0]const u8, env: [*:null]const ?[*:0]const u8) c_int;
extern "c" fn popen(command: [*:0]const u8, how: [*:0]const u8) ?*std.c.FILE;
extern "c" fn pclose(f: *std.c.FILE) c_int;
extern "c" var environ: [*:null]const ?[*:0]const u8;

pub fn openLink(link: []const u8) void {
    const z = gpa.dupeSentinel(u8, link, 0) catch return;
    (std.Thread.spawn(.{}, struct {
        fn go(l: [:0]u8) void {
            defer gpa.free(l);
            var pid: c_int = 0;
            // The link is a word of its own, never read by a shell.
            const argv = [_:null]?[*:0]const u8{ "xdg-open", l.ptr };
            if (posix_spawnp(&pid, "xdg-open", null, null, &argv, environ) != 0) return;
            var status: c_int = 0;
            _ = std.c.waitpid(pid, &status, 0);
        }
    }.go, .{z}) catch return gpa.free(z)).detach();
}

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, over: c_int) c_int;
/// A name others wrote never becomes part of a command: the shell only looks it up.
pub fn pick(what: enum { picture, any, new }, name: []const u8) ?[]const u8 {
    const z = gpa.dupeSentinel(u8, if (name.len > 0) name else "file", 0) catch return null;
    defer gpa.free(z);
    if (setenv("QUIKK_NAME", z, 1) != 0) return null;
    const f = popen(switch (what) {
        .any => "zenity --file-selection --title='Choose a file' 2>/dev/null || { [ $? = 127 ] && kdialog --getopenfilename \"$HOME\" 2>/dev/null; }",
        .new => "zenity --file-selection --save --confirm-overwrite --filename=\"$QUIKK_NAME\" 2>/dev/null || { [ $? = 127 ] && kdialog --getsavefilename \"$HOME/$QUIKK_NAME\" 2>/dev/null; }",
        .picture => "zenity --file-selection --title='Choose a picture' --file-filter='Pictures | *.png *.jpg *.jpeg *.gif *.webp *.bmp *.PNG *.JPG *.JPEG' 2>/dev/null || { [ $? = 127 ] && kdialog --getopenfilename \"$HOME\" 'image/png image/jpeg image/gif image/webp' 2>/dev/null; }",
    }, "r") orelse return null;
    var buf: [4096]u8 = undefined;
    const n = std.c.fread(&buf, 1, buf.len, f);
    _ = pclose(f);
    const path = std.mem.trimEnd(u8, buf[0..n], "\n");
    return if (path.len == 0) null else gpa.dupe(u8, path) catch null;
}

const Pixbuf = struct {
    gdk_pixbuf_new_from_file: *const fn ([*:0]const u8, ?*?*anyopaque) callconv(.c) ?*anyopaque,
    gdk_pixbuf_apply_embedded_orientation: *const fn (*anyopaque) callconv(.c) ?*anyopaque,
    gdk_pixbuf_scale_simple: *const fn (*anyopaque, c_int, c_int, c_int) callconv(.c) ?*anyopaque,
    gdk_pixbuf_get_width: *const fn (*anyopaque) callconv(.c) c_int,
    gdk_pixbuf_get_height: *const fn (*anyopaque) callconv(.c) c_int,
    gdk_pixbuf_get_rowstride: *const fn (*anyopaque) callconv(.c) c_int,
    gdk_pixbuf_get_n_channels: *const fn (*anyopaque) callconv(.c) c_int,
    gdk_pixbuf_get_pixels: *const fn (*anyopaque) callconv(.c) [*]const u8,
    gdk_pixbuf_loader_new: *const fn () callconv(.c) ?*anyopaque,
    gdk_pixbuf_loader_write: *const fn (*anyopaque, [*]const u8, usize, ?*?*anyopaque) callconv(.c) c_int,
    gdk_pixbuf_loader_close: *const fn (*anyopaque, ?*?*anyopaque) callconv(.c) c_int,
    gdk_pixbuf_loader_get_pixbuf: *const fn (*anyopaque) callconv(.c) ?*anyopaque,
    g_object_unref: *const fn (*anyopaque) callconv(.c) void,
};
/// Puts the middle of a picture over what is in `out`.
pub fn readPicture(path: []const u8, side: usize, out: []u32) bool {
    const p = library.load(Pixbuf, &.{"libgdk_pixbuf-2.0.so.0"}) catch return false;
    const z = gpa.dupeSentinel(u8, path, 0) catch return false;
    defer gpa.free(z);
    const raw = p.gdk_pixbuf_new_from_file(z, null) orelse return false;
    defer p.g_object_unref(raw);
    const turned = p.gdk_pixbuf_apply_embedded_orientation(raw) orelse return false;
    defer p.g_object_unref(turned);
    const w: f64 = @floatFromInt(p.gdk_pixbuf_get_width(turned));
    const h: f64 = @floatFromInt(p.gdk_pixbuf_get_height(turned));
    const s = @as(f64, @floatFromInt(side)) / @max(1, @min(w, h));
    const sw: c_int = @max(@as(c_int, @intCast(side)), @as(c_int, @round(w * s)));
    const sh: c_int = @max(@as(c_int, @intCast(side)), @as(c_int, @round(h * s)));
    const small = p.gdk_pixbuf_scale_simple(turned, sw, sh, 2) orelse return false;
    defer p.g_object_unref(small);
    const x0 = (@as(usize, @intCast(sw)) - side) / 2;
    const y0 = (@as(usize, @intCast(sh)) - side) / 2;
    put(&p, small, x0, y0, out, side, side);
    return true;
}
/// Draws a part of a picture over what is in `out`.
fn put(p: *const Pixbuf, small: *anyopaque, x0: usize, y0: usize, out: []u32, w: usize, h: usize) void {
    const from = p.gdk_pixbuf_get_pixels(small);
    const stride: usize = @intCast(p.gdk_pixbuf_get_rowstride(small));
    const n: usize = @intCast(p.gdk_pixbuf_get_n_channels(small));
    for (0..h) |y| for (0..w) |x| {
        const q = from[(y + y0) * stride + (x + x0) * n ..];
        const a: u32 = if (n == 4) q[3] else 255;
        const o = &out[y * w + x];
        var v: u32 = 0xff000000;
        inline for (.{ 16, 8, 0 }, 0..) |shift, i| v |= ((q[i] * a + (o.* >> shift & 255) * (255 - a)) / 255) << shift;
        o.* = v;
    };
}
fn shrunk(p: *const Pixbuf, raw: *anyopaque, most: usize) ?taken.Image {
    const turned = p.gdk_pixbuf_apply_embedded_orientation(raw) orelse return null;
    defer p.g_object_unref(turned);
    const w, const h = taken.fit(@intCast(p.gdk_pixbuf_get_width(turned)), @intCast(p.gdk_pixbuf_get_height(turned)), most);
    const small = p.gdk_pixbuf_scale_simple(turned, @intCast(w), @intCast(h), 2) orelse return null;
    defer p.g_object_unref(small);
    const out = taken.Image.init(w, h) orelse return null;
    put(p, small, 0, 0, out.px, w, h);
    return out;
}
pub fn readImage(path: []const u8, most: usize) ?taken.Image {
    const p = library.load(Pixbuf, &.{"libgdk_pixbuf-2.0.so.0"}) catch return null;
    const z = gpa.dupeSentinel(u8, path, 0) catch return null;
    defer gpa.free(z);
    const raw = p.gdk_pixbuf_new_from_file(z, null) orelse return null;
    defer p.g_object_unref(raw);
    return shrunk(&p, raw, most);
}

// ---------------------------------------------------------------- keys, whose numbers X11 and Wayland share

pub fn keyOf(sym: u32) ?desk.Key {
    return switch (sym) {
        0xff51, 0xff96 => .left,
        0xff53, 0xff98 => .right,
        0xff52, 0xff97 => .up,
        0xff54, 0xff99 => .down,
        0xff50, 0xff95 => .home,
        0xff57, 0xff9c => .end,
        0xff08 => .backspace,
        0xffff, 0xff9f => .delete,
        0xff0d, 0xff8d => .enter,
        0xff09, 0xfe20 => .tab,
        0xff1b => .escape,
        'a', 'A' => .a,
        'c', 'C' => .c,
        'k', 'K' => .k,
        'v', 'V' => .v,
        'x', 'X' => .x,
        'y', 'Y' => .y,
        'z', 'Z' => .z,
        else => null,
    };
}

/// Lets another thread interrupt a wait.
pub const Bell = struct {
    fds: [2]std.c.fd_t = .{ -1, -1 },
    pub fn init() !Bell {
        var b: Bell = .{};
        if (std.c.pipe2(&b.fds, .{ .NONBLOCK = true, .CLOEXEC = true }) != 0) return error.NoPipe;
        return b;
    }
    pub fn ring(b: *const Bell) void {
        _ = std.c.write(b.fds[1], "!", 1);
    }
    /// Waits until something can be read from `fd`, or the bell rings, or the time is up.
    pub fn wait(b: *const Bell, fd: std.c.fd_t, ms: ?u32) void {
        var p = [_]std.c.pollfd{ .{ .fd = fd, .events = 1, .revents = 0 }, .{ .fd = b.fds[0], .events = 1, .revents = 0 } };
        _ = std.c.poll(&p, 2, if (ms) |x| @intCast(@min(x, 1 << 30)) else -1);
        var buf: [64]u8 = undefined;
        while (std.c.read(b.fds[0], &buf, buf.len) > 0) {}
    }
};
