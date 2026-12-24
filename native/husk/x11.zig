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
    changed: extern struct { type: c_int, serial: c_ulong, sent: c_int, display: ?*anyopaque, window: Id, atom: Id, time: c_ulong, state: c_int },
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
    XDeleteProperty: *const fn (Display, Id, Id) callconv(.c) c_int,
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
var atoms: struct { protocols: Id, delete: Id, clipboard: Id, utf8: Id, targets: Id, property: Id, files: Id, png: Id, parts: Id, enter: Id, position: Id, status: Id, leave: Id, drop: Id, finished: Id, dragged: Id, copying: Id } = undefined;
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
    atoms = .{ .protocols = atom("WM_PROTOCOLS"), .delete = atom("WM_DELETE_WINDOW"), .clipboard = atom("CLIPBOARD"), .utf8 = atom("UTF8_STRING"), .targets = atom("TARGETS"), .property = atom("QUIKK_PASTE"), .files = atom("text/uri-list"), .png = atom("image/png"), .parts = atom("INCR"), .enter = atom("XdndEnter"), .position = atom("XdndPosition"), .status = atom("XdndStatus"), .leave = atom("XdndLeave"), .drop = atom("XdndDrop"), .finished = atom("XdndFinished"), .dragged = atom("XdndSelection"), .copying = atom("XdndActionCopy") };
    // The version of dropping things that we know.
    _ = x.XChangeProperty(d, win, atom("XdndAware"), 4, 32, 0, &@as(c_ulong, 5), 1);
    _ = x.XSetWMProtocols(d, win, &atoms.delete, 1);
    _ = x.XChangeProperty(d, win, atom("_GTK_THEME_VARIANT"), atoms.utf8, 8, 0, "dark", 4);
    // Keys, buttons, coming, leaving, moving, showing, sizes and focus.
    _ = x.XSelectInput(d, win, 1 | 2 | 4 | 8 | 0x10 | 0x20 | 0x40 | 0x8000 | 0x20000 | 0x200000 | 0x400000);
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
/// What other programs call our window, so that their dialogs open in front of it.
pub fn nameForOthers() [:0]const u8 {
    if (win == 0) return "";
    const own = struct {
        var text: [32]u8 = undefined;
    };
    return std.fmt.bufPrintSentinel(&own.text, "x11:{x}", .{win}, 0) catch "";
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
        33 => {
            dragging(e);
            return !(e.client.kind == atoms.protocols and e.client.data[0] == @as(c_long, @bitCast(atoms.delete)));
        },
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
    return convert(atoms.clipboard, atoms.utf8, 0);
}
pub fn pasteAs(what: linux.Other) ?[]u8 {
    const owner = x.XGetSelectionOwner(d, atoms.clipboard);
    if (owner == 0 or owner == win) return null;
    return convert(atoms.clipboard, if (what == .files) atoms.files else atoms.png, 0);
}
/// Asks another program for something, in one of its forms.
fn convert(selection: Id, form: Id, time: c_ulong) ?[]u8 {
    _ = x.XDeleteProperty(d, win, atoms.property);
    _ = x.XConvertSelection(d, selection, form, atoms.property, win, time);
    var e: Event = undefined;
    for (0..200) |_| {
        if (x.XCheckTypedWindowEvent(d, win, 31, &e) != 0) break;
        sys.sleepMs(5);
    } else return null;
    if (e.answer.property == 0) return null;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    // Forget what happened to the property so far.
    while (x.XCheckTypedWindowEvent(d, win, 28, &e) != 0) {}
    if (!(readProperty(&out) orelse return null)) return out.toOwnedSlice(gpa) catch null;
    // Large things come in parts, each after we took away the one before, up to an empty one.
    var quiet: usize = 0;
    while (quiet < 200 and out.items.len < 64 << 20) {
        if (x.XCheckTypedWindowEvent(d, win, 28, &e) == 0) {
            sys.sleepMs(5);
            quiet += 1;
            continue;
        }
        if (e.changed.atom != atoms.property or e.changed.state != 0) continue;
        quiet = 0;
        const had = out.items.len;
        _ = readProperty(&out) orelse return null;
        if (out.items.len == had) return out.toOwnedSlice(gpa) catch null;
    }
    return null;
}
/// Adds what is in our property and takes it away. True when it only says that parts follow.
fn readProperty(out: *std.ArrayList(u8)) ?bool {
    var at: c_long = 0;
    while (true) {
        var kind: Id = 0;
        var format: c_int = 0;
        var n: c_ulong = 0;
        var rest: c_ulong = 0;
        var data: ?[*]const u8 = null;
        if (x.XGetWindowProperty(d, win, atoms.property, at, 1 << 18, 1, 0, &kind, &format, &n, &rest, &data) != 0) return null;
        const got = data orelse return null;
        defer _ = x.XFree(@constCast(got));
        if (kind == atoms.parts) return true;
        if (format != 8 and n > 0) return null;
        out.appendSlice(gpa, got[0..n]) catch return null;
        if (rest == 0) return false;
        at += @intCast(n / 4);
    }
}

// ---------------------------------------------------------------- dropping files on us

var drag: struct { from: Id = 0, files: bool = false } = .{};
fn dragging(e: *const Event) void {
    const m = e.client;
    if (m.kind == atoms.enter) {
        drag = .{ .from = @bitCast(m.data[0]) };
        for (m.data[2..5]) |t| if (@as(Id, @bitCast(t)) == atoms.files) {
            drag.files = true;
        };
        // More than three forms are listed elsewhere, where files are as good as always.
        if (m.data[1] & 1 != 0) drag.files = true;
    } else if (m.kind == atoms.position) {
        tellSource(atoms.status, @intFromBool(drag.files), @bitCast(atoms.copying));
    } else if (m.kind == atoms.leave) {
        drag = .{};
    } else if (m.kind == atoms.drop) {
        const list = if (drag.files) convert(atoms.dragged, atoms.files, @bitCast(m.data[2])) else null;
        tellSource(atoms.finished, @intFromBool(list != null), @bitCast(atoms.copying));
        drag = .{};
        const l = list orelse return;
        defer gpa.free(l);
        _ = @import("taken.zig").eachFile(l, desk.tookFile);
    }
}
fn tellSource(kind: Id, yes: c_long, action: c_long) void {
    var e: Event = .{ .room = @splat(0) };
    // Where the last number goes differs between the two kinds.
    const end = kind == atoms.finished;
    e.client = .{ .type = 33, .serial = 0, .sent = 1, .display = d, .window = drag.from, .kind = kind, .format = 32, .data = .{ @bitCast(win), yes, if (end) action else 0, 0, if (end) 0 else action } };
    _ = x.XSendEvent(d, drag.from, 0, 0, &e);
    _ = x.XFlush(d);
}
