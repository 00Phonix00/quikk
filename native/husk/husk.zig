//! Husk: a small shell for desktop apps drawn entirely in Zig. It owns the window, the
//! keyboard and mouse, and the pixels. There is no web view anywhere.
//!
//! macOS only for now. Another system needs its own version of this file and of text.zig.
const std = @import("std");
const builtin = @import("builtin");
const options = @import("options");
/// Built to be driven by a test.
pub const testing = options.testing;
pub const objc = @import("objc.zig");
pub const canvas = @import("canvas.zig");
pub const ui = @import("ui.zig");
pub const capture = @import("capture.zig");
const texts = @import("text.zig");
const gpa = std.heap.c_allocator;
const id = objc.id;
const msg = objc.msg;
const str = objc.str;

comptime {
    if (builtin.os.tag != .macos) @compileError("Husk only supports macOS so far");
}

pub const Options = struct {
    title: []const u8,
    width: f64 = 1200,
    height: f64 = 780,
    min_width: f64 = 760,
    min_height: f64 = 480,
    /// Describes everything on screen. Runs on the main thread.
    draw: *const fn (*ui.Ui) void,
};

const Point = extern struct { x: f64, y: f64 };
const Size = extern struct { w: f64, h: f64 };
const Rect = extern struct { x: f64, y: f64, w: f64, h: f64 };
const Range = extern struct { at: usize, len: usize };
const none = std.math.maxInt(isize);

extern "c" fn CFRelease(v: id) void;
extern "c" fn CGColorSpaceCreateWithName(name: id) id;
extern "c" fn CGColorSpaceCopyPropertyList(space: id) id;
extern "c" const kCGColorSpaceSRGB: id;
extern "c" fn IOSurfaceCreate(props: id) id;
extern "c" fn IOSurfaceSetValue(s: id, key: id, value: id) void;
extern "c" fn IOSurfaceLock(s: id, opts: u32, seed: ?*u32) c_int;
extern "c" fn IOSurfaceUnlock(s: id, opts: u32, seed: ?*u32) c_int;
extern "c" fn IOSurfaceGetBaseAddress(s: id) [*]u8;
extern "c" fn IOSurfaceGetBytesPerRow(s: id) usize;
extern "c" fn IOSurfaceIsInUse(s: id) bool;

var opts: Options = undefined;
var state: ui.Ui = undefined;
var window: id = null;
var view: id = null;
var layer: id = null;
var size: Size = undefined;
var scale: f64 = 2;
/// Pictures shared with the window server. One is on screen; the others are let go of as
/// soon as nothing moves, since each is several megabytes.
var surfaces: [3]id = @splat(null);
var shown: usize = 0;
var waiting: std.atomic.Value(bool) = .init(false);
var last_drawn: i64 = 0;
const idle_ms = 300;
var light = false;

fn now() i64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(ts.nsec, 1_000_000);
}

// ---- drawing

/// Asks for a new picture. Safe from any thread, and cheap to call often.
pub fn redraw() void {
    if (view == null or waiting.swap(true, .acq_rel)) return;
    objc.dispatch(objc.mainQueue(), "", struct {
        fn run(_: []const u8) void {
            waiting.store(false, .release);
            present();
        }
    }.run);
}

/// Asks for a new picture after a while.
pub fn redrawIn(ms: u32) void {
    // One timer at a time, or every key press would start another.
    const at = now() + ms;
    if (timer_at != 0 and timer_at <= at) return;
    timer_at = at;
    objc.dispatchAfter(ms, struct {
        fn fire() void {
            if (timer_at == 0 or now() < timer_at - 2) return;
            timer_at = 0;
            redraw();
        }
    }.fire);
}
var timer_at: i64 = 0;

fn surface(w: usize, h: usize) ?usize {
    for (surfaces, 0..) |s, i| if (s != null and i != shown and !IOSurfaceIsInUse(s)) return i;
    for (&surfaces, 0..) |*s, i| if (s.* == null) {
        const props = msg(id, objc.class("NSMutableDictionary"), "dictionary", .{});
        const values = [_]struct { []const u8, usize }{ .{ "IOSurfaceWidth", w }, .{ "IOSurfaceHeight", h }, .{ "IOSurfaceBytesPerElement", 4 }, .{ "IOSurfacePixelFormat", 0x42475241 } };
        for (values) |v| msg(void, props, "setObject:forKey:", .{ msg(id, objc.class("NSNumber"), "numberWithUnsignedLong:", .{v[1]}), str(v[0]) });
        s.* = IOSurfaceCreate(props) orelse return null;
        const space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        defer CFRelease(space);
        const list = CGColorSpaceCopyPropertyList(space);
        defer CFRelease(list);
        IOSurfaceSetValue(s.*, str("IOSurfaceColorSpace"), list);
        return i;
    };
    return null;
}

fn dropSurfaces(keep: ?usize) void {
    for (&surfaces, 0..) |*s, i| if (s.* != null and i != keep) {
        CFRelease(s.*);
        s.* = null;
    };
}

fn present() void {
    const pool = objc.objc_autoreleasePoolPush();
    defer objc.objc_autoreleasePoolPop(pool);
    const w: usize = @intFromFloat(@round(size.w * scale));
    const h: usize = @intFromFloat(@round(size.h * scale));
    if (w == 0 or h == 0) return;
    // Clicks and keys take effect right away, even when no picture is free to draw into, and
    // before drawing, since they can change what is drawn above them.
    const acted = state.pressed or state.released or state.command.len > 0;
    if (acted or state.input != null) rehearse(w, h);
    const i = surface(w, h) orelse {
        // The next key may already be meant for something that just opened.
        if (acted) rehearse(w, h);
        return redrawIn(4);
    };
    paint(i, w, h);
    const ca = objc.class("CATransaction");
    msg(void, ca, "begin", .{});
    msg(void, ca, "setDisableActions:", .{true});
    msg(void, layer, "setContents:", .{surfaces[i]});
    msg(void, ca, "commit", .{});
    shown = i;
    last_drawn = now();
    showCursor();
    objc.dispatchAfter(idle_ms, trim);
    if (state.input != null and now() - state.caret_since < ui.Ui.blink_for) redrawIn(530);
    if (state.tip_id != 0 and now() - state.tip_since < 560) redrawIn(570);
}

/// Goes through the motions of drawing, to let everything react.
fn rehearse(w: usize, h: usize) void {
    state.c.dry = true;
    picture(&.{}, 0, w, h);
    state.c.dry = false;
}

fn picture(px: []u32, stride: usize, w: usize, h: usize) void {
    state.begin(px, @intCast(stride), @intCast(w), @intCast(h), @floatCast(scale), now());
    opts.draw(&state);
    state.end();
}

fn paint(i: usize, w: usize, h: usize) void {
    const s = surfaces[i];
    _ = IOSurfaceLock(s, 0, null);
    const stride = IOSurfaceGetBytesPerRow(s) / 4;
    const px = @as([*]u32, @ptrCast(@alignCast(IOSurfaceGetBaseAddress(s))))[0 .. stride * h];
    for (0..3) |_| {
        picture(px, stride, w, h);
        if (!state.again) break;
    }
    _ = IOSurfaceUnlock(s, 0, null);
}

fn trim() void {
    if (now() - last_drawn >= idle_ms - 10) dropSurfaces(shown);
}

var cursor_shown: ui.Cursor = .arrow;
fn showCursor() void {
    if (state.cursor == cursor_shown) return;
    cursor_shown = state.cursor;
    const name: [:0]const u8 = switch (state.cursor) {
        .arrow => "arrowCursor",
        .hand => "pointingHandCursor",
        .text => "IBeamCursor",
    };
    msg(void, msg(id, objc.class("NSCursor"), name, .{}), "set", .{});
}

// ---- things the app can ask for

/// A date the way this Mac's settings want it. `template` lists the parts, such as "jmm".
pub fn date(arena: std.mem.Allocator, ms: i64, template: []const u8) []const u8 {
    const pool = objc.objc_autoreleasePoolPush();
    defer objc.objc_autoreleasePoolPop(pool);
    const f = formatters.get(template) orelse blk: {
        const made = objc.new("NSDateFormatter");
        msg(void, made, "setLocalizedDateFormatFromTemplate:", .{str(template)});
        formatters.put(gpa, template, made) catch return "";
        break :blk made;
    };
    const d = msg(id, objc.class("NSDate"), "dateWithTimeIntervalSince1970:", .{@as(f64, @floatFromInt(ms)) / 1000});
    return arena.dupe(u8, objc.text(msg(id, f, "stringFromDate:", .{d}))) catch "";
}
var formatters: std.StringHashMapUnmanaged(id) = .empty;

pub fn copy(text: []const u8) void {
    const board = msg(id, objc.class("NSPasteboard"), "generalPasteboard", .{});
    _ = msg(isize, board, "clearContents", .{});
    _ = msg(bool, board, "setString:forType:", .{ str(text), str("public.utf8-plain-text") });
}

/// Plays a short WAV recording, at a volume from 0 to 1. The bytes have to stay.
pub fn play(name: []const u8, wav: []const u8, volume: f32) void {
    if (options.testing) return played.append(gpa, name) catch {};
    const pool = objc.objc_autoreleasePoolPush();
    defer objc.objc_autoreleasePoolPop(pool);
    const got = players.getOrPut(gpa, wav.ptr) catch return;
    if (!got.found_existing) {
        const data = msg(id, objc.class("NSData"), "dataWithBytesNoCopy:length:freeWhenDone:", .{ @as([*]const u8, wav.ptr), wav.len, false });
        got.value_ptr.* = msg(id, msg(id, objc.class("NSSound"), "alloc", .{}), "initWithData:", .{data});
    }
    const s = got.value_ptr.*;
    _ = msg(bool, s, "stop", .{});
    msg(void, s, "setVolume:", .{volume});
    _ = msg(bool, s, "play", .{});
}
var players: std.AutoHashMapUnmanaged([*]const u8, id) = .empty;
/// What a test would have heard.
var played: std.ArrayList([]const u8) = .empty;

/// Whether the person is using this window right now.
pub fn focused() bool {
    if (options.testing) return test_focused;
    return msg(bool, msg(id, objc.class("NSApplication"), "sharedApplication", .{}), "isActive", .{});
}
var test_focused = true;

/// Opens a web link in the person's browser.
pub fn openLink(link: []const u8) void {
    if (!std.mem.startsWith(u8, link, "https://") and !std.mem.startsWith(u8, link, "http://")) return;
    const url = msg(id, objc.class("NSURL"), "URLWithString:", .{str(link)});
    if (url != null) _ = msg(bool, msg(id, objc.class("NSWorkspace"), "sharedWorkspace", .{}), "openURL:", .{url});
}

/// Lets the person choose a picture of their own, and gives its middle as a square.
/// Returns null when they change their mind.
pub fn pickPicture(comptime side: usize) error{Unreadable}!?[]const u32 {
    const pool = objc.objc_autoreleasePoolPush();
    defer objc.objc_autoreleasePoolPop(pool);
    const url = if (options.testing) msg(id, objc.class("NSURL"), "fileURLWithPath:", .{str(test_pick)}) else blk: {
        const panel = msg(id, objc.class("NSOpenPanel"), "openPanel", .{});
        msg(void, panel, "setAllowedFileTypes:", .{msg(id, objc.class("NSArray"), "arrayWithObject:", .{str("public.image")})});
        if (msg(isize, panel, "runModal", .{}) != 1) return null;
        break :blk msg(id, panel, "URL", .{});
    };
    const source = CGImageSourceCreateWithURL(url, null) orelse return error.Unreadable;
    defer CFRelease(source);
    const how = msg(id, objc.class("NSMutableDictionary"), "dictionary", .{});
    const yes_ = msg(id, objc.class("NSNumber"), "numberWithBool:", .{true});
    msg(void, how, "setObject:forKey:", .{ yes_, kCGImageSourceCreateThumbnailFromImageAlways });
    msg(void, how, "setObject:forKey:", .{ yes_, kCGImageSourceCreateThumbnailWithTransform });
    msg(void, how, "setObject:forKey:", .{ msg(id, objc.class("NSNumber"), "numberWithInt:", .{@as(c_int, side * 8)}), kCGImageSourceThumbnailMaxPixelSize });
    const image = CGImageSourceCreateThumbnailAtIndex(source, 0, how) orelse return error.Unreadable;
    defer CFRelease(image);
    const w: f64 = @floatFromInt(CGImageGetWidth(image));
    const h: f64 = @floatFromInt(CGImageGetHeight(image));
    const out = gpa.alloc(u32, side * side) catch return error.Unreadable;
    // What shows through where a picture is transparent.
    @memset(out, 0xff1b1b20);
    const space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    defer CFRelease(space);
    const ctx = CGBitmapContextCreate(out.ptr, side, side, 8, side * 4, space, 2 | 2 << 12) orelse return error.Unreadable;
    defer CFRelease(ctx);
    CGContextSetInterpolationQuality(ctx, 3);
    const s: f64 = side / @min(w, h);
    CGContextDrawImage(ctx, .{ .x = (side - w * s) / 2, .y = (side - h * s) / 2, .w = w * s, .h = h * s }, image);
    return out;
}
var test_pick: []const u8 = "";
extern "c" fn CGImageSourceCreateWithURL(url: id, how: id) id;
extern "c" fn CGImageSourceCreateThumbnailAtIndex(s: id, i: usize, how: id) id;
extern "c" const kCGImageSourceCreateThumbnailFromImageAlways: id;
extern "c" const kCGImageSourceCreateThumbnailWithTransform: id;
extern "c" const kCGImageSourceThumbnailMaxPixelSize: id;
extern "c" fn CGImageGetWidth(i: id) usize;
extern "c" fn CGImageGetHeight(i: id) usize;
extern "c" fn CGBitmapContextCreate(data: ?*anyopaque, w: usize, h: usize, bits: usize, stride: usize, space: id, info: u32) id;
extern "c" fn CGContextSetInterpolationQuality(ctx: id, q: c_int) void;
extern "c" fn CGContextDrawImage(ctx: id, r: Rect, image: id) void;

/// Matches the title bar to the page.
pub fn setTheme(is_light: bool, bar: ui.Color) void {
    if (window == null) return;
    light = is_light;
    const f = struct {
        fn f(v: u8) f64 {
            return @as(f64, @floatFromInt(v)) / 255;
        }
    }.f;
    msg(void, window, "setBackgroundColor:", .{msg(id, objc.class("NSColor"), "colorWithSRGBRed:green:blue:alpha:", .{ f(bar.r), f(bar.g), f(bar.b), @as(f64, 1) })});
    msg(void, window, "setAppearance:", .{msg(id, objc.class("NSAppearance"), "appearanceNamed:", .{str(if (is_light) "NSAppearanceNameAqua" else "NSAppearanceNameDarkAqua")})});
}

// ---- mouse

const SEL = objc.SEL;

fn place(event: id) void {
    const p = msg(Point, event, "locationInWindow", .{});
    state.mx = @floatCast(p.x);
    state.my = @floatCast(size.h - p.y);
    state.shift = msg(usize, event, "modifierFlags", .{}) & (1 << 17) != 0;
}
fn rightMouseDown(_: id, _: SEL, event: id) callconv(.c) void {
    place(event);
    state.context = true;
    present();
}
fn mouseDown(self: id, sel: SEL, event: id) callconv(.c) void {
    // The other button, for those who have only one.
    if (msg(usize, event, "modifierFlags", .{}) & (1 << 18) != 0) return rightMouseDown(self, sel, event);
    place(event);
    if (state.input != null) state.commitMark();
    msg(void, msg(id, view, "inputContext", .{}), "discardMarkedText", .{});
    state.down = true;
    state.pressed = true;
    state.clicks = msg(usize, event, "clickCount", .{});
    present();
}
fn mouseUp(_: id, _: SEL, event: id) callconv(.c) void {
    place(event);
    state.down = false;
    state.released = true;
    present();
}
fn mouseMoved(_: id, _: SEL, event: id) callconv(.c) void {
    place(event);
    redraw();
}
fn mouseExited(_: id, _: SEL, _: id) callconv(.c) void {
    if (state.down) return;
    state.mx = -1;
    state.my = -1;
    cursor_shown = .arrow;
    redraw();
}
fn scrollWheel(_: id, _: SEL, event: id) callconv(.c) void {
    place(event);
    const d = msg(f64, event, "scrollingDeltaY", .{});
    state.wheel += @floatCast(if (msg(bool, event, "hasPreciseScrollingDeltas", .{})) d else d * 24);
    redraw();
}

// ---- keyboard, following NSTextInputClient so accents and every input method work

fn keyDown(self: id, _: SEL, event: id) callconv(.c) void {
    state.shift = msg(usize, event, "modifierFlags", .{}) & (1 << 17) != 0;
    if (state.input == null and std.mem.eql(u8, objc.text(msg(id, event, "characters", .{})), " ")) return command("space");
    msg(void, self, "interpretKeyEvents:", .{msg(id, objc.class("NSArray"), "arrayWithObject:", .{event})});
}

/// Commands a list or dialog may want before a text field does.
fn capturable(name: []const u8) bool {
    for ([_][]const u8{ "moveUp:", "moveDown:", "insertNewline:", "insertTab:", "cancelOperation:" }) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

fn command(name: []const u8) void {
    if ((state.capture_last and capturable(name)) or !state.act(name)) {
        // Lives only until `present` returns.
        state.command = name;
    }
    present();
}

fn doCommand(_: id, _: SEL, sel: SEL) callconv(.c) void {
    command(std.mem.span(sel_getName(sel)));
}
extern "c" fn sel_getName(s: SEL) [*:0]const u8;

fn menuCommand(_: id, sel: SEL, _: id) callconv(.c) void {
    command(std.mem.span(sel_getName(sel)));
}
fn paste(_: id, _: SEL, _: id) callconv(.c) void {
    const board = msg(id, objc.class("NSPasteboard"), "generalPasteboard", .{});
    state.insert(objc.text(msg(id, board, "stringForType:", .{str("public.utf8-plain-text")})), null, false);
    present();
}

fn plain(s: id) []const u8 {
    return objc.text(if (msg(bool, s, "isKindOfClass:", .{objc.class("NSAttributedString")})) msg(id, s, "string", .{}) else s);
}
fn toBytes(r: Range) ?ui.Line {
    const buf = state.input orelse return null;
    if (r.at >= none) return null;
    return .{ .start = texts.bytesFor(buf.items, r.at), .end = texts.bytesFor(buf.items, r.at + r.len) };
}
fn toRange(l: ui.Line) Range {
    const buf = state.input orelse return .{ .at = none, .len = 0 };
    const at = texts.utf16(buf.items[0..l.start]);
    return .{ .at = at, .len = texts.utf16(buf.items[l.start..l.end]) };
}
fn insertText(_: id, _: SEL, s: id, r: Range) callconv(.c) void {
    state.insert(plain(s), toBytes(r), false);
    present();
}
fn setMarked(_: id, _: SEL, s: id, _: Range, r: Range) callconv(.c) void {
    state.insert(plain(s), toBytes(r), true);
    present();
}
fn unmark(_: id, _: SEL) callconv(.c) void {
    state.commitMark();
}
fn hasMarked(_: id, _: SEL) callconv(.c) bool {
    return markedRange(null, undefined).len > 0;
}
fn markedRange(_: id, _: SEL) callconv(.c) Range {
    if (state.input == null) return .{ .at = none, .len = 0 };
    const m = state.edit(state.focus).mark;
    return if (m.end > m.start) toRange(m) else .{ .at = none, .len = 0 };
}
fn selectedRange(_: id, _: SEL) callconv(.c) Range {
    if (state.input == null) return .{ .at = none, .len = 0 };
    const e = state.edit(state.focus);
    return toRange(.{ .start = @min(e.caret, e.anchor), .end = @max(e.caret, e.anchor) });
}
fn substring(_: id, _: SEL, r: Range, _: ?*Range) callconv(.c) id {
    const l = toBytes(r) orelse return null;
    return msg(id, msg(id, objc.class("NSAttributedString"), "alloc", .{}), "initWithString:", .{str(state.input.?.items[l.start..l.end])});
}
fn noAttributes(_: id, _: SEL) callconv(.c) id {
    return msg(id, objc.class("NSArray"), "array", .{});
}
fn indexAt(_: id, _: SEL, _: Point) callconv(.c) usize {
    return none;
}
/// Where the accent menu or word list should appear, on the whole screen.
fn firstRect(_: id, _: SEL, _: Range, _: ?*Range) callconv(.c) Rect {
    const b = state.caret_box;
    const p = msg(Point, window, "convertPointToScreen:", .{Point{ .x = b.x, .y = size.h - b.y - b.h }});
    return .{ .x = p.x, .y = p.y, .w = b.w, .h = b.h };
}

// ---- window

fn yes(_: id, _: SEL) callconv(.c) bool {
    return true;
}
fn yesTo(_: id, _: SEL, _: id) callconv(.c) bool {
    return true;
}
fn setFrameSize(self: id, sel: SEL, s: Size) callconv(.c) void {
    objc.super(self, objc.class("NSView"), sel, s);
    resize(s, scale);
}
fn scaleChanged(self: id, _: SEL) callconv(.c) void {
    const w = msg(id, self, "window", .{});
    if (w != null) resize(size, msg(f64, w, "backingScaleFactor", .{}));
}
fn resize(s: Size, new_scale: f64) void {
    if (s.w == size.w and s.h == size.h and new_scale == scale) return;
    size = s;
    scale = new_scale;
    if (layer == null) return;
    msg(void, layer, "setContentsScale:", .{scale});
    dropSurfaces(null);
    present();
}
fn trackMouse(self: id, _: SEL) callconv(.c) void {
    const areas = msg(id, self, "trackingAreas", .{});
    if (msg(usize, areas, "count", .{}) > 0) return;
    // Moved, entered and exited, whenever the window is active, for whatever size it has.
    const area = msg(id, msg(id, objc.class("NSTrackingArea"), "alloc", .{}), "initWithRect:options:owner:userInfo:", .{ Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(usize, 0x01 | 0x02 | 0x40 | 0x200), self, @as(id, null) });
    msg(void, self, "addTrackingArea:", .{area});
}

fn addMenu(bar: id, title: []const u8, items: []const struct { []const u8, [:0]const u8, []const u8 }) void {
    const menu = msg(id, msg(id, objc.class("NSMenu"), "alloc", .{}), "initWithTitle:", .{str(title)});
    for (items) |i| {
        if (i[0].len == 0) msg(void, menu, "addItem:", .{msg(id, objc.class("NSMenuItem"), "separatorItem", .{})}) else _ = msg(id, menu, "addItemWithTitle:action:keyEquivalent:", .{ str(i[0]), objc.selector(i[1]), str(i[2]) });
    }
    const holder = objc.new("NSMenuItem");
    msg(void, holder, "setSubmenu:", .{menu});
    msg(void, bar, "addItem:", .{holder});
}

/// Opens the window and runs until the app quits. Call from the main thread.
pub fn run(o: Options) !void {
    opts = o;
    const pool = objc.objc_autoreleasePoolPush();
    defer objc.objc_autoreleasePoolPop(pool);
    state = .{ .t = try .init(), .copy = copy, .record = options.testing };
    size = .{ .w = o.width, .h = o.height };

    const app = msg(id, objc.class("NSApplication"), "sharedApplication", .{});
    _ = msg(bool, app, "setActivationPolicy:", .{@as(isize, if (options.testing) 2 else 0)});
    msg(void, app, "setDelegate:", .{objc.new(objc.subclass("HuskApp", "NSObject", null, &.{
        .{ .sel = "applicationShouldTerminateAfterLastWindowClosed:", .imp = @ptrCast(&yesTo), .types = "B@:@" },
    }))});
    const bar = objc.new("NSMenu");
    const quit = try std.fmt.allocPrint(gpa, "Quit {s}", .{o.title});
    const hide = try std.fmt.allocPrint(gpa, "Hide {s}", .{o.title});
    addMenu(bar, o.title, &.{ .{ hide, "hide:", "h" }, .{ "", "", "" }, .{ quit, "terminate:", "q" } });
    addMenu(bar, "Edit", &.{
        .{ "Undo", "undo:", "z" }, .{ "Redo", "redo:", "Z" },         .{ "", "", "" },
        .{ "Cut", "cut:", "x" },   .{ "Copy", "copy:", "c" },         .{ "Paste", "paste:", "v" },
        .{ "", "", "" },           .{ "Select All", "selectAll:", "a" }, .{ "Find a Chat", "findChat:", "k" },
    });
    addMenu(bar, "Window", &.{ .{ "Minimize", "performMiniaturize:", "m" }, .{ "Close", "performClose:", "w" } });
    msg(void, app, "setMainMenu:", .{bar});

    const rect: Rect = .{ .x = 0, .y = 0, .w = o.width, .h = o.height };
    window = msg(id, msg(id, objc.class("NSWindow"), "alloc", .{}), "initWithContentRect:styleMask:backing:defer:", .{ rect, @as(usize, 1 | 2 | 4 | 8), @as(usize, 2), false });
    msg(void, window, "setTitle:", .{str(o.title)});
    msg(void, window, "setTitlebarAppearsTransparent:", .{true});
    msg(void, window, "setReleasedWhenClosed:", .{false});
    msg(void, window, "setContentMinSize:", .{Size{ .w = o.min_width, .h = o.min_height }});

    const menu_types = "v@:@";
    const class = objc.subclass("HuskView", "NSView", "NSTextInputClient", &.{
        .{ .sel = "acceptsFirstResponder", .imp = @ptrCast(&yes), .types = "B@:" },
        .{ .sel = "isFlipped", .imp = @ptrCast(&yes), .types = "B@:" },
        .{ .sel = "acceptsFirstMouse:", .imp = @ptrCast(&yesTo), .types = "B@:@" },
        .{ .sel = "mouseDown:", .imp = @ptrCast(&mouseDown), .types = "v@:@" },
        .{ .sel = "rightMouseDown:", .imp = @ptrCast(&rightMouseDown), .types = "v@:@" },
        .{ .sel = "mouseUp:", .imp = @ptrCast(&mouseUp), .types = "v@:@" },
        .{ .sel = "mouseMoved:", .imp = @ptrCast(&mouseMoved), .types = "v@:@" },
        .{ .sel = "mouseDragged:", .imp = @ptrCast(&mouseMoved), .types = "v@:@" },
        .{ .sel = "mouseExited:", .imp = @ptrCast(&mouseExited), .types = "v@:@" },
        .{ .sel = "scrollWheel:", .imp = @ptrCast(&scrollWheel), .types = "v@:@" },
        .{ .sel = "keyDown:", .imp = @ptrCast(&keyDown), .types = "v@:@" },
        .{ .sel = "updateTrackingAreas", .imp = @ptrCast(&trackMouse), .types = "v@:" },
        .{ .sel = "setFrameSize:", .imp = @ptrCast(&setFrameSize), .types = "v@:{CGSize=dd}" },
        .{ .sel = "viewDidChangeBackingProperties", .imp = @ptrCast(&scaleChanged), .types = "v@:" },
        .{ .sel = "doCommandBySelector:", .imp = @ptrCast(&doCommand), .types = "v@::" },
        .{ .sel = "insertText:replacementRange:", .imp = @ptrCast(&insertText), .types = "v@:@{_NSRange=QQ}" },
        .{ .sel = "setMarkedText:selectedRange:replacementRange:", .imp = @ptrCast(&setMarked), .types = "v@:@{_NSRange=QQ}{_NSRange=QQ}" },
        .{ .sel = "unmarkText", .imp = @ptrCast(&unmark), .types = "v@:" },
        .{ .sel = "hasMarkedText", .imp = @ptrCast(&hasMarked), .types = "B@:" },
        .{ .sel = "markedRange", .imp = @ptrCast(&markedRange), .types = "{_NSRange=QQ}@:" },
        .{ .sel = "selectedRange", .imp = @ptrCast(&selectedRange), .types = "{_NSRange=QQ}@:" },
        .{ .sel = "attributedSubstringForProposedRange:actualRange:", .imp = @ptrCast(&substring), .types = "@@:{_NSRange=QQ}^{_NSRange=QQ}" },
        .{ .sel = "validAttributesForMarkedText", .imp = @ptrCast(&noAttributes), .types = "@@:" },
        .{ .sel = "characterIndexForPoint:", .imp = @ptrCast(&indexAt), .types = "Q@:{CGPoint=dd}" },
        .{ .sel = "firstRectForCharacterRange:actualRange:", .imp = @ptrCast(&firstRect), .types = "{CGRect={CGPoint=dd}{CGSize=dd}}@:{_NSRange=QQ}^{_NSRange=QQ}" },
        .{ .sel = "undo:", .imp = @ptrCast(&menuCommand), .types = menu_types },
        .{ .sel = "redo:", .imp = @ptrCast(&menuCommand), .types = menu_types },
        .{ .sel = "cut:", .imp = @ptrCast(&menuCommand), .types = menu_types },
        .{ .sel = "copy:", .imp = @ptrCast(&menuCommand), .types = menu_types },
        .{ .sel = "selectAll:", .imp = @ptrCast(&menuCommand), .types = menu_types },
        .{ .sel = "findChat:", .imp = @ptrCast(&menuCommand), .types = menu_types },
        .{ .sel = "paste:", .imp = @ptrCast(&paste), .types = menu_types },
    });
    view = msg(id, msg(id, class, "alloc", .{}), "initWithFrame:", .{rect});
    layer = msg(id, objc.class("CALayer"), "layer", .{});
    msg(void, layer, "setContentsGravity:", .{str("topLeft")});
    msg(void, view, "setLayer:", .{layer});
    msg(void, view, "setWantsLayer:", .{true});
    msg(void, window, "setContentView:", .{view});
    _ = msg(bool, window, "makeFirstResponder:", .{view});
    msg(void, window, "center", .{});
    scale = msg(f64, window, "backingScaleFactor", .{});
    msg(void, layer, "setContentsScale:", .{scale});

    if (options.testing) {
        // Never shown, so tests do not get in anybody's way.
        (try std.Thread.spawn(.{}, testInput, .{})).detach();
    } else {
        _ = msg(bool, window, "setFrameAutosaveName:", .{str("main")});
        msg(void, window, "makeKeyAndOrderFront:", .{@as(id, null)});
        msg(void, app, "activateIgnoringOtherApps:", .{true});
    }
    present();
    msg(void, app, "run", .{});
}

// ---- test driver, compiled in only with -Dtesting: uses the app the way a person would

fn testInput() void {
    var line: std.ArrayList(u8) = .empty;
    var buf: [4096]u8 = undefined;
    while (true) {
        const n = std.c.read(0, &buf, buf.len);
        if (n <= 0) std.process.exit(0);
        for (buf[0..@intCast(n)]) |ch| {
            if (ch != '\n') {
                line.append(gpa, ch) catch return;
                continue;
            }
            objc.dispatch(objc.mainQueue(), line.items, testLine);
            line.clearRetainingCapacity();
        }
    }
}

fn answer(v: anytype) void {
    const text = std.json.Stringify.valueAlloc(gpa, v, .{}) catch return;
    defer gpa.free(text);
    _ = std.c.write(1, text.ptr, text.len);
    _ = std.c.write(1, "\n", 1);
}

fn findName(name: []const u8) ?ui.Rect {
    var best: ?ui.Named = null;
    for (state.names.items) |n| if (std.mem.eql(u8, n.name, name) and (best == null or n.layer >= best.?.layer)) {
        best = n;
    };
    return if (best) |b| b.rect else null;
}

fn testLine(text: []const u8) void {
    const cut = std.mem.indexOfScalar(u8, text, ' ') orelse text.len;
    const cmd = text[0..cut];
    const arg = if (cut < text.len) text[cut + 1 ..] else "";
    const eq = std.mem.eql;
    if (eq(u8, cmd, "click") or eq(u8, cmd, "hover") or eq(u8, cmd, "menu")) {
        present();
        const r = findName(arg) orelse return answer(.{ .@"error" = "not on screen" });
        state.mx = r.x + r.w / 2;
        state.my = r.y + r.h / 2;
        present();
        if (cmd[0] == 'm') {
            state.context = true;
            present();
        }
        if (cmd[0] == 'c') {
            state.down = true;
            state.pressed = true;
            state.clicks = 1;
            present();
            state.down = false;
            state.released = true;
            present();
        }
    } else if (eq(u8, cmd, "point")) {
        var it = std.mem.splitScalar(u8, arg, ' ');
        state.mx = std.fmt.parseFloat(f32, it.first()) catch 0;
        state.my = std.fmt.parseFloat(f32, it.rest()) catch 0;
        present();
    } else if (eq(u8, cmd, "focus")) {
        test_focused = eq(u8, arg, "on");
    } else if (eq(u8, cmd, "sounds")) {
        defer played.clearRetainingCapacity();
        return answer(.{ .played = played.items });
    } else if (eq(u8, cmd, "pick")) {
        test_pick = gpa.dupe(u8, arg) catch "";
    } else if (eq(u8, cmd, "type")) {
        if (state.input == null) return answer(.{ .@"error" = "no field has focus" });
        state.insert(arg, null, false);
        present();
    } else if (eq(u8, cmd, "mark")) {
        state.insert(arg, null, true);
        present();
    } else if (eq(u8, cmd, "key")) {
        state.shift = std.mem.startsWith(u8, arg, "shift+");
        command(if (state.shift) arg[6..] else arg);
        state.shift = false;
    } else if (eq(u8, cmd, "wheel")) {
        state.wheel = std.fmt.parseFloat(f32, arg) catch 0;
        present();
    } else if (eq(u8, cmd, "size")) {
        var it = std.mem.splitScalar(u8, arg, ' ');
        const w = std.fmt.parseFloat(f64, it.first()) catch 1200;
        const h = std.fmt.parseFloat(f64, it.rest()) catch 780;
        msg(void, window, "setContentSize:", .{Size{ .w = w, .h = h }});
        present();
    } else if (eq(u8, cmd, "screen")) {
        present();
        var names: std.ArrayList([]const u8) = .empty;
        defer names.deinit(gpa);
        for (state.names.items) |n| names.append(gpa, n.name) catch {};
        return answer(.{ .text = state.words.items, .names = names.items, .field = if (state.input) |b| b.items else null });
    } else if (eq(u8, cmd, "speed")) {
        const from = now();
        for (0..50) |_| paint(shown, @intFromFloat(size.w * scale), @intFromFloat(size.h * scale));
        return answer(.{ .ms = @as(f64, @floatFromInt(now() - from)) / 50 });
    } else if (eq(u8, cmd, "picture")) {
        const before = shown;
        present();
        // Every new picture goes to another surface. None was free, so this one is old.
        if (shown == before) return answer(.{ .old = true });
        const s = surfaces[shown];
        _ = IOSurfaceLock(s, 1, null);
        defer _ = IOSurfaceUnlock(s, 1, null);
        const w: usize = @intFromFloat(size.w * scale);
        const h: usize = @intFromFloat(size.h * scale);
        const stride = IOSurfaceGetBytesPerRow(s);
        const base = IOSurfaceGetBaseAddress(s);
        const file = std.c.fopen(str8z(arg), "wb") orelse return answer(.{ .@"error" = "cannot write" });
        var head: [54]u8 = @splat(0);
        head[0..2].* = "BM".*;
        std.mem.writeInt(u32, head[2..6], @intCast(54 + w * h * 4), .little);
        head[10] = 54;
        head[14] = 40;
        std.mem.writeInt(i32, head[18..22], @intCast(w), .little);
        std.mem.writeInt(i32, head[22..26], -@as(i32, @intCast(h)), .little);
        head[26] = 1;
        head[28] = 32;
        _ = std.c.fwrite(&head, 1, 54, file);
        for (0..h) |y| _ = std.c.fwrite(base + y * stride, 4, w, file);
        _ = std.c.fclose(file);
    } else return answer(.{ .@"error" = "unknown test command" });
    answer(.{ .ok = true });
}

fn str8z(text: []const u8) [*:0]const u8 {
    return (gpa.dupeSentinel(u8, text, 0) catch unreachable).ptr;
}
