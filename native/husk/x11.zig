//! An X11 window, for desktops without Wayland.
const std = @import("std");
const sys = @import("core").sys;
const ui = @import("ui.zig");
const desk = @import("desk.zig");
const linux = @import("linux.zig");
const library = @import("library.zig");
const gpa = std.heap.c_allocator;

const Display = *opaque {};
const Id = c_ulong;
const Event = extern union {
    type: c_int,
    any: extern struct { type: c_int, serial: c_ulong, sent: c_int, display: ?*anyopaque, window: Id },
    key: extern struct { type: c_int, serial: c_ulong, sent: c_int, display: ?*anyopaque, window: Id, root: Id, sub: Id, time: c_ulong, x: c_int, y: c_int, x_root: c_int, y_root: c_int, state: c_uint, code: c_uint, same: c_int },
    size: extern struct { type: c_int, serial: c_ulong, sent: c_int, display: ?*anyopaque, event: Id, window: Id, x: c_int, y: c_int, w: c_int, h: c_int },
    client: extern struct { type: c_int, serial: c_ulong, sent: c_int, display: ?*anyopaque, window: Id, kind: Id, format: c_int, data: [5]c_long },
    ask: extern struct { type: c_int, serial: c_ulong, sent: c_int, display: ?*anyopaque, owner: Id, requestor: Id, selection: Id, target: Id, property: Id, time: c_ulong },
    answer: extern struct { type: c_int, serial: c_ulong, sent: c_int, display: ?*anyopaque, requestor: Id, selection: Id, target: Id, property: Id, time: c_ulong },
    room: [24]c_long,
};
const Hints = extern struct { flags: c_long = 16, a: [4]c_int = @splat(0), min_w: c_int, min_h: c_int, b: [10]c_int = @splat(0) };
const Class = extern struct { name: [*:0]const u8 = "quikk", class: [*:0]const u8 = "Quikk" };
pub const Image = extern struct { w: c_int, h: c_int, offset: c_int, format: c_int, data: ?[*]const u8, order: c_int, unit: c_int, bit_order: c_int, pad: c_int, depth: c_int, stride: c_int, bits: c_int };

pub const X = struct {
    XInitThreads: *const fn () callconv(.c) c_int,
    XOpenDisplay: *const fn (?[*:0]const u8) callconv(.c) ?Display,
    XCloseDisplay: *const fn (Display) callconv(.c) c_int,
    XDefaultScreen: *const fn (Display) callconv(.c) c_int,
    XDefaultRootWindow: *const fn (Display) callconv(.c) Id,
    XDefaultVisual: *const fn (Display, c_int) callconv(.c) ?*anyopaque,
    XDefaultDepth: *const fn (Display, c_int) callconv(.c) c_int,
    XDisplayWidth: *const fn (Display, c_int) callconv(.c) c_int,
    XDisplayHeight: *const fn (Display, c_int) callconv(.c) c_int,
    XCreateSimpleWindow: *const fn (Display, Id, c_int, c_int, c_uint, c_uint, c_uint, c_ulong, c_ulong) callconv(.c) Id,
    XSetWindowBackgroundPixmap: *const fn (Display, Id, Id) callconv(.c) c_int,
    XStoreName: *const fn (Display, Id, [*:0]const u8) callconv(.c) c_int,
    XSetClassHint: *const fn (Display, Id, *const Class) callconv(.c) c_int,
    XSetWMNormalHints: *const fn (Display, Id, *const Hints) callconv(.c) void,
    XSetWMProtocols: *const fn (Display, Id, *const Id, c_int) callconv(.c) c_int,
    XInternAtom: *const fn (Display, [*:0]const u8, c_int) callconv(.c) Id,
    XChangeProperty: *const fn (Display, Id, Id, Id, c_int, c_int, *const anyopaque, c_int) callconv(.c) c_int,
    XSelectInput: *const fn (Display, Id, c_long) callconv(.c) c_int,
    XMapWindow: *const fn (Display, Id) callconv(.c) c_int,
    XPending: *const fn (Display) callconv(.c) c_int,
    XNextEvent: *const fn (Display, *Event) callconv(.c) c_int,
    XSendEvent: *const fn (Display, Id, c_int, c_long, *const Event) callconv(.c) c_int,
    XCheckTypedWindowEvent: *const fn (Display, Id, c_int, *Event) callconv(.c) c_int,
    XFilterEvent: *const fn (*Event, Id) callconv(.c) c_int,
    XConnectionNumber: *const fn (Display) callconv(.c) c_int,
    XCreateGC: *const fn (Display, Id, c_ulong, ?*anyopaque) callconv(.c) ?*anyopaque,
    XCreateImage: *const fn (Display, ?*anyopaque, c_uint, c_int, c_int, ?*const anyopaque, c_uint, c_uint, c_int, c_int) callconv(.c) ?*Image,
    XPutImage: *const fn (Display, Id, ?*anyopaque, *Image, c_int, c_int, c_int, c_int, c_uint, c_uint) callconv(.c) c_int,
    XGetImage: *const fn (Display, Id, c_int, c_int, c_uint, c_uint, c_ulong, c_int) callconv(.c) ?*Image,
    XDestroyImage: *const fn (*Image) callconv(.c) c_int,
    XFlush: *const fn (Display) callconv(.c) c_int,
    XFree: *const fn (*anyopaque) callconv(.c) c_int,
    XCreateFontCursor: *const fn (Display, c_uint) callconv(.c) Id,
    XDefineCursor: *const fn (Display, Id, Id) callconv(.c) c_int,
    XResourceManagerString: *const fn (Display) callconv(.c) ?[*:0]const u8,
    XSetSelectionOwner: *const fn (Display, Id, Id, c_ulong) callconv(.c) c_int,
    XGetSelectionOwner: *const fn (Display, Id) callconv(.c) Id,
    XConvertSelection: *const fn (Display, Id, Id, Id, Id, c_ulong) callconv(.c) c_int,
    XGetWindowProperty: *const fn (Display, Id, Id, c_long, c_long, c_int, Id, *Id, *c_int, *c_ulong, *c_ulong, *?[*]const u8) callconv(.c) c_int,
    XLookupString: *const fn (*Event, [*]u8, c_int, *c_ulong, ?*anyopaque) callconv(.c) c_int,
    Xutf8LookupString: *const fn (*anyopaque, *Event, [*]u8, c_int, *c_ulong, *c_int) callconv(.c) c_int,
    XSetLocaleModifiers: *const fn ([*:0]const u8) callconv(.c) ?[*:0]const u8,
    XOpenIM: *const fn (Display, ?*anyopaque, ?[*:0]const u8, ?[*:0]const u8) callconv(.c) ?*anyopaque,
    XCreateIC: *const fn (*anyopaque, ...) callconv(.c) ?*anyopaque,
    XSetICFocus: *const fn (*anyopaque) callconv(.c) void,
};
extern "c" fn setlocale(kind: c_int, name: [*:0]const u8) ?[*:0]const u8;

var x: X = undefined;
var d: Display = undefined;
var win: Id = 0;
var gc: ?*anyopaque = null;
var ic: ?*anyopaque = null;
var bell: linux.Bell = undefined;
var scale: f32 = 1;
var depth: c_int = 24;
var visual: ?*anyopaque = null;
var atoms: struct { protocols: Id, delete: Id, clipboard: Id, utf8: Id, targets: Id, property: Id } = undefined;
var cursors: [3]Id = @splat(0);
var cursor_now: ui.Cursor = .arrow;
var copied: []const u8 = "";
pub var has_focus = false;

pub fn open(o: linux.Open) !void {
    x = try library.load(X, &.{"libX11.so.6"});
    _ = x.XInitThreads();
    d = x.XOpenDisplay(null) orelse return error.NoDisplay;
    bell = try .init();
    const screen = x.XDefaultScreen(d);
    depth = x.XDefaultDepth(d, screen);
    visual = x.XDefaultVisual(d, screen);
    if (depth != 24 and depth != 32) return error.TooFewColors;
    scale = wantedScale();
    const w: c_uint = @round(@min(o.w * scale, @as(f64, @floatFromInt(x.XDisplayWidth(d, screen))) * 0.95));
    const h: c_uint = @round(@min(o.h * scale, @as(f64, @floatFromInt(x.XDisplayHeight(d, screen))) * 0.9));
    win = x.XCreateSimpleWindow(d, x.XDefaultRootWindow(d), 0, 0, w, h, 0, 0, 0);
    _ = x.XSetWindowBackgroundPixmap(d, win, 0);
    const title = try gpa.dupeSentinel(u8, o.title, 0);
    _ = x.XStoreName(d, win, title);
    _ = x.XSetClassHint(d, win, &.{});
    x.XSetWMNormalHints(d, win, &.{ .min_w = @round(o.min_w * scale), .min_h = @round(o.min_h * scale) });
    atoms = .{ .protocols = atom("WM_PROTOCOLS"), .delete = atom("WM_DELETE_WINDOW"), .clipboard = atom("CLIPBOARD"), .utf8 = atom("UTF8_STRING"), .targets = atom("TARGETS"), .property = atom("QUIKK_PASTE") };
    _ = x.XSetWMProtocols(d, win, &atoms.delete, 1);
    _ = x.XChangeProperty(d, win, atom("_GTK_THEME_VARIANT"), atoms.utf8, 8, 0, "dark", 4);
    // Keys, buttons, coming, leaving, moving, showing, sizes and focus.
    _ = x.XSelectInput(d, win, 1 | 2 | 4 | 8 | 0x10 | 0x20 | 0x40 | 0x8000 | 0x20000 | 0x200000);
    gc = x.XCreateGC(d, win, 0, null);
    for (&cursors, [_]c_uint{ 68, 60, 152 }) |*c, shape| c.* = x.XCreateFontCursor(d, shape);
    _ = setlocale(0, "");
    _ = x.XSetLocaleModifiers("");
    if (x.XOpenIM(d, null, null, null)) |im| {
        // The input method keeps its own small window.
        ic = x.XCreateIC(im, @as([*:0]const u8, "inputStyle"), @as(c_long, 0x408), @as([*:0]const u8, "clientWindow"), win, @as([*:0]const u8, "focusWindow"), win, @as(?*anyopaque, null));
    }
    _ = x.XMapWindow(d, win);
    _ = x.XFlush(d);
    desk.resized(w, h, scale);
}
fn atom(name: [*:0]const u8) Id {
    return x.XInternAtom(d, name, 0);
}
fn wantedScale() f32 {
    if (sys.env("GDK_SCALE")) |t| if (std.fmt.parseFloat(f32, t)) |v| return std.math.clamp(v, 1, 4) else |_| {};
    const all = std.mem.span(x.XResourceManagerString(d) orelse return 1);
    const at = std.mem.indexOf(u8, all, "Xft.dpi:") orelse return 1;
    const line = std.mem.sliceTo(all[at + 8 ..], '\n');
    const dpi = std.fmt.parseFloat(f32, std.mem.trim(u8, line, " \t")) catch return 1;
    return std.math.clamp(dpi / 96, 1, 4);
}

pub fn wake() void {
    bell.ring();
}
pub fn step(ms: ?u32) bool {
    if (x.XPending(d) == 0) bell.wait(x.XConnectionNumber(d), ms);
    while (x.XPending(d) > 0) {
        var e: Event = undefined;
        _ = x.XNextEvent(d, &e);
        if (x.XFilterEvent(&e, 0) != 0) continue;
        if (!handle(&e)) return false;
    }
    return true;
}

fn handle(e: *Event) bool {
    switch (e.type) {
        2 => pressed(e),
        4 => {
            desk.place(@floatFromInt(e.key.x), @floatFromInt(e.key.y), e.key.state & 1 != 0);
            switch (e.key.code) {
                1 => desk.mouseDown(),
                3 => desk.otherMouseDown(),
                4 => desk.wheel(60),
                5 => desk.wheel(-60),
                else => {},
            }
        },
        5 => if (e.key.code == 1) {
            desk.place(@floatFromInt(e.key.x), @floatFromInt(e.key.y), e.key.state & 1 != 0);
            desk.mouseUp();
        },
        6, 7 => {
            desk.place(@floatFromInt(e.key.x), @floatFromInt(e.key.y), e.key.state & 1 != 0);
            desk.redraw();
        },
        8 => desk.left(),
        9, 10 => {
            has_focus = e.type == 9;
            if (has_focus) if (ic) |i| x.XSetICFocus(i);
            desk.redraw();
        },
        12 => desk.redraw(),
        22 => desk.resized(@intCast(@max(1, e.size.w)), @intCast(@max(1, e.size.h)), scale),
        30 => give(e),
        33 => return !(e.client.kind == atoms.protocols and e.client.data[0] == @as(c_long, @bitCast(atoms.delete))),
        else => {},
    }
    return true;
}

fn pressed(e: *Event) void {
    var buf: [128]u8 = undefined;
    var sym: c_ulong = 0;
    var status: c_int = 4;
    var n = if (ic) |i| x.Xutf8LookupString(i, e, &buf, buf.len, &sym, &status) else x.XLookupString(e, &buf, buf.len, &sym, null);
    const shift = e.key.state & 1 != 0;
    const ctrl = e.key.state & 4 != 0 and e.key.state & 8 == 0;
    // An input method can answer with a text and no key.
    if (status != 2) if (linux.keyOf(@truncate(sym))) |k| if (desk.key(k, shift, ctrl)) return;
    if (ctrl or n <= 0) return;
    if (ic == null and n == 1 and buf[0] >= 0x80) n = std.unicode.utf8Encode(buf[0], &buf) catch return;
    desk.typed(buf[0..@intCast(n)]);
}

pub fn show(px: []const u32, w: u32, h: u32) void {
    const i = x.XCreateImage(d, visual, @intCast(depth), 2, 0, px.ptr, w, h, 32, @intCast(w * 4)) orelse return;
    _ = x.XPutImage(d, win, gc, i, 0, 0, 0, 0, w, h);
    i.data = null;
    _ = x.XFree(i);
    _ = x.XFlush(d);
}
pub fn cursor(c: ui.Cursor) void {
    if (c == cursor_now) return;
    cursor_now = c;
    _ = x.XDefineCursor(d, win, cursors[
        switch (c) {
            .arrow => 0,
            .hand => 1,
            .text => 2,
        }
    ]);
}

pub fn copy(text: []const u8) void {
    copied = text;
    _ = x.XSetSelectionOwner(d, atoms.clipboard, win, 0);
}
/// Another program wants what was copied here.
fn give(e: *const Event) void {
    const a = e.ask;
    var out: Event = .{ .room = @splat(0) };
    out.answer = .{ .type = 31, .serial = 0, .sent = 1, .display = d, .requestor = a.requestor, .selection = a.selection, .target = a.target, .property = if (a.property != 0) a.property else a.target, .time = a.time };
    if (a.target == atoms.targets) {
        const list = [_]Id{ atoms.targets, atoms.utf8 };
        _ = x.XChangeProperty(d, a.requestor, out.answer.property, 4, 32, 0, &list, 2);
    } else if (a.target == atoms.utf8 or a.target == 31) {
        _ = x.XChangeProperty(d, a.requestor, out.answer.property, a.target, 8, 0, copied.ptr, @intCast(copied.len));
    } else out.answer.property = 0;
    _ = x.XSendEvent(d, a.requestor, 0, 0, &out);
    _ = x.XFlush(d);
}
pub fn paste() ?[]u8 {
    const owner = x.XGetSelectionOwner(d, atoms.clipboard);
    if (owner == 0) return null;
    if (owner == win) return gpa.dupe(u8, copied) catch null;
    _ = x.XConvertSelection(d, atoms.clipboard, atoms.utf8, atoms.property, win, 0);
    var e: Event = undefined;
    for (0..100) |_| {
        if (x.XCheckTypedWindowEvent(d, win, 31, &e) != 0) break;
        sys.sleepMs(5);
    } else return null;
    if (e.answer.property == 0) return null;
    var kind: Id = 0;
    var format: c_int = 0;
    var n: c_ulong = 0;
    var rest: c_ulong = 0;
    var data: ?[*]const u8 = null;
    if (x.XGetWindowProperty(d, win, atoms.property, 0, 1 << 18, 1, 0, &kind, &format, &n, &rest, &data) != 0) return null;
    const got = data orelse return null;
    defer _ = x.XFree(@constCast(got));
    return if (format == 8) gpa.dupe(u8, got[0..n]) catch null else null;
}
