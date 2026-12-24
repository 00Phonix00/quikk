//! The window everywhere but on macOS: when to draw, what keys mean, and everything else that
//! Windows and Linux have in common. What differs is in `below`.
const std = @import("std");
const builtin = @import("builtin");
const options = @import("options");
const sys = @import("core").sys;
const ui = @import("ui.zig");
const Options = @import("husk.zig").Options;
const taken = @import("taken.zig");
const driver = @import("drive.zig").Driver(@This());
const gpa = std.heap.c_allocator;

const below = switch (builtin.os.tag) {
    .windows => @import("win32.zig"),
    .linux => @import("linux.zig"),
    // For trying this layer on a Mac, without a window.
    else => @import("nowhere.zig"),
};

var opts: Options = undefined;
pub var state: ui.Ui = undefined;
var width: u32 = 0;
var height: u32 = 0;
var scale: f32 = 1;
var pixels: []u32 = &.{};
var waiting: std.atomic.Value(bool) = .init(false);
var running = false;
var timer_at: i64 = 0;
const Posted = struct { text: []u8, f: *const fn ([]const u8) void };
var posted: std.ArrayList(Posted) = .empty;
var posted_lock: sys.Mutex = .{};

pub const now = sys.now;

/// Asks for a new picture. Safe from any thread, and cheap to call often.
pub fn redraw() void {
    if (!running or waiting.swap(true, .acq_rel)) return;
    wake();
}
/// Asks for a new picture after a while.
pub fn redrawIn(ms: u32) void {
    // One timer at a time, or every key press would start another.
    const at = now() + ms;
    if (timer_at != 0 and timer_at <= at) return;
    timer_at = at;
}

fn wake() void {
    if (options.testing) idle.wake() else below.wake();
}

/// Tests have no window, so there is nothing else to wait for.
const idle = struct {
    var woken: std.atomic.Value(bool) = .init(false);
    fn wake() void {
        woken.store(true, .release);
    }
    fn wait(ms: ?u32) void {
        var rest = ms orelse std.math.maxInt(u32);
        while (rest > 0 and !woken.swap(false, .acq_rel)) : (rest -= 1) sys.sleepMs(1);
    }
};

var drawing = false;
pub fn present() void {
    if (width == 0 or height == 0) return;
    // A dialog that is open while we draw can ask for another picture.
    if (drawing) {
        waiting.store(true, .release);
        return;
    }
    drawing = true;
    defer drawing = false;
    // Clicks and keys take effect before drawing, since they can change what is drawn above them.
    if (state.pressed or state.released or state.command.len > 0 or state.input != null) {
        state.c.dry = true;
        picture(&.{});
        state.c.dry = false;
    }
    paintAgain();
    if (!options.testing) {
        below.show(pixels, width, height);
        below.cursor(state.cursor);
    }
    if (state.input != null and now() - state.caret_since < ui.Ui.blink_for) redrawIn(530);
    if (state.tip_id != 0 and now() - state.tip_since < 560) redrawIn(570);
}
fn picture(px: []u32) void {
    const top = barHeight();
    const from = if (px.len > 0) top * width else 0;
    state.begin(px[from..], width, width, height - top, scale, now());
    opts.draw(&state);
    state.end();
}

/// The title bar we draw where the desktop does not, in pixels.
fn barHeight() u32 {
    if (options.testing) return 0;
    return @min(height - 1, @as(u32, @round(below.bar() * scale)));
}
const buttons = [_]struct { below.Press, []const u8 }{ .{ .close, "M5 5l10 10M15 5L5 15" }, .{ .maximize, "M5 5h10v10H5z" }, .{ .minimize, "M5 10h10" } };
const button_w = 44;
var bar_color: ui.Color = .{ .r = 10, .g = 10, .b = 12 };
var bar_ink: ui.Color = .{ .r = 200, .g = 198, .b = 204 };
/// Where the mouse is in the title bar, in points.
var over_bar: ?[2]f32 = null;
fn drawBar() void {
    const h = barHeight();
    if (h == 0) return;
    const c = &state.c;
    c.begin(pixels, width, width, h, scale);
    const w = @as(f32, @floatFromInt(width)) / scale;
    const tall = below.bar();
    c.rect(.{ .x = 0, .y = 0, .w = w, .h = tall }, bar_color);
    const s: ui.Style = .{ .size = 13, .weight = 600 };
    _ = state.t.draw(c, s, opts.title, (w - state.t.width(s, opts.title)) / 2, 0, tall, bar_ink);
    for (buttons, 0..) |b, i| {
        const x = w - button_w * @as(f32, @floatFromInt(i + 1));
        if (over_bar) |o| if (o[0] >= x and o[0] < x + button_w) c.rect(.{ .x = x, .y = 0, .w = button_w, .h = tall }, bar_ink.fade(0.14));
        c.svg(b[1], x + (button_w - 16) / 2, (tall - 16) / 2, 20, 16, .{ .stroke = 1.5 }, 0, bar_ink);
    }
}
/// True when the press was meant for the title bar.
fn pressBar() bool {
    const o = over_bar orelse return false;
    const w = @as(f32, @floatFromInt(width)) / scale;
    const i: usize = @trunc((w - o[0]) / button_w);
    if (i < buttons.len) below.press(buttons[i][0]) else if (clicks() == 2) below.press(.maximize) else below.press(.move);
    return true;
}
pub fn paintAgain() void {
    if (pixels.len != width * height) {
        gpa.free(pixels);
        pixels = gpa.alloc(u32, width * height) catch {
            pixels = &.{};
            return;
        };
    }
    for (0..3) |_| {
        picture(pixels);
        if (!state.again) break;
    }
    drawBar();
}

/// Opens the window and runs until the app quits. Call from the main thread.
pub fn run(o: Options) !void {
    opts = o;
    state = .{ .t = try .init(), .copy = copy, .record = options.testing };
    if (options.testing) {
        scale = 2;
        setSize(o.width, o.height);
        try driver.start();
    } else try below.open(.{ .title = o.title, .w = o.width, .h = o.height, .min_w = o.min_width, .min_h = o.min_height });
    running = true;
    present();
    while (true) {
        turn();
        const wait: ?u32 = if (timer_at != 0) @intCast(@max(0, timer_at - now())) else null;
        if (options.testing) idle.wait(wait) else if (!below.step(wait)) std.process.exit(0);
    }
}

/// Does what is due: things from other threads, and a new picture.
pub fn turn() void {
    while (true) {
        posted_lock.lock();
        const p = if (posted.items.len > 0) posted.orderedRemove(0) else null;
        posted_lock.unlock();
        const x = p orelse break;
        x.f(x.text);
        gpa.free(x.text);
    }
    if (timer_at != 0 and now() >= timer_at) {
        timer_at = 0;
        waiting.store(true, .release);
    }
    if (!drawing and waiting.swap(false, .acq_rel)) present();
}

/// Runs something on the main thread.
pub fn post(text: []const u8, f: *const fn ([]const u8) void) void {
    const own = gpa.dupe(u8, text) catch return;
    posted_lock.lock();
    posted.append(gpa, .{ .text = own, .f = f }) catch {};
    posted_lock.unlock();
    wake();
}

// ---------------------------------------------------------------- what the layer below tells us

pub fn resized(w: u32, h: u32, s: f32) void {
    if (w == width and h == height and s == scale) return;
    width = w;
    height = h;
    scale = s;
    if (running) present();
}
/// Where the mouse is, in pixels.
pub fn place(x: f32, y: f32, shift: bool) void {
    state.mx = x / scale;
    state.my = y / scale - @as(f32, @floatFromInt(barHeight())) / scale;
    state.shift = shift;
    const was = over_bar != null;
    over_bar = if (state.my < 0 and !state.down) .{ state.mx, y / scale } else null;
    if (was or over_bar != null) redraw();
}
pub fn left() void {
    over_bar = null;
    if (state.down) return;
    state.mx = -1;
    state.my = -1;
    redraw();
}
var last_click: struct { at: i64 = 0, x: f32 = 0, y: f32 = 0, count: usize = 0 } = .{};
/// How often the button was pressed at this place, counting this time.
fn clicks() usize {
    const t = now();
    const again = t - last_click.at < 450 and @abs(state.mx - last_click.x) < 4 and @abs(state.my - last_click.y) < 4;
    last_click = .{ .at = t, .x = state.mx, .y = state.my, .count = if (again) last_click.count + 1 else 1 };
    return last_click.count;
}
pub fn mouseDown() void {
    if (pressBar()) return;
    if (state.input != null) state.commitMark();
    state.down = true;
    state.pressed = true;
    state.clicks = clicks();
    present();
}
pub fn mouseUp() void {
    if (!state.down) return;
    state.down = false;
    state.released = true;
    present();
}
pub fn otherMouseDown() void {
    state.context = true;
    present();
}
/// In points; up is positive.
pub fn wheel(by: f32) void {
    state.wheel += by;
    redraw();
}

pub fn typed(text: []const u8) void {
    if (text.len == 0 or text[0] < 0x20 or text[0] == 0x7f) return;
    if (state.input == null) {
        if (std.mem.eql(u8, text, " ")) command("space");
        return;
    }
    state.insert(text, null, false);
    present();
}

const paste_side = 2048;
/// Hands over something that was dropped or pasted.
pub fn took(x: taken.Taken) void {
    if (opts.take) |f| f(x) else if (x == .picture) x.picture.deinit();
    present();
}
pub fn tookFile(path: []const u8) void {
    took(.{ .file = path });
}

pub const Key = enum { left, right, up, down, home, end, backspace, delete, enter, tab, escape, a, c, k, v, x, y, z };
/// Returns whether the key meant something, so that it is not typed as well.
pub fn key(k: Key, shift: bool, ctrl: bool) bool {
    state.shift = shift;
    const letter = @backingInt(k) >= @backingInt(Key.a);
    if (letter and !ctrl) return false;
    if (k == .v) {
        if (!options.testing and opts.take != null and below.pasteFiles()) return true;
        const text = if (options.testing) null else below.paste();
        defer if (text) |t| gpa.free(t);
        if (text) |t| if (state.input != null) state.insert(t, null, false);
        if (!options.testing and opts.take != null and (text == null or text.?.len == 0)) if (below.pastePicture(paste_side)) |i| took(.{ .picture = i });
        present();
        return true;
    }
    const pick = struct {
        fn pick(s: bool, plain: []const u8, with: []const u8) []const u8 {
            return if (s) with else plain;
        }
    }.pick;
    command(switch (k) {
        .left => if (ctrl) pick(shift, "moveWordLeft:", "moveWordLeftAndModifySelection:") else pick(shift, "moveLeft:", "moveLeftAndModifySelection:"),
        .right => if (ctrl) pick(shift, "moveWordRight:", "moveWordRightAndModifySelection:") else pick(shift, "moveRight:", "moveRightAndModifySelection:"),
        .up => pick(shift, "moveUp:", "moveUpAndModifySelection:"),
        .down => pick(shift, "moveDown:", "moveDownAndModifySelection:"),
        .home => if (ctrl) pick(shift, "moveToBeginningOfDocument:", "moveToBeginningOfDocumentAndModifySelection:") else pick(shift, "moveToLeftEndOfLine:", "moveToLeftEndOfLineAndModifySelection:"),
        .end => if (ctrl) pick(shift, "moveToEndOfDocument:", "moveToEndOfDocumentAndModifySelection:") else pick(shift, "moveToRightEndOfLine:", "moveToRightEndOfLineAndModifySelection:"),
        .backspace => pick(ctrl, "deleteBackward:", "deleteWordBackward:"),
        .delete => pick(ctrl, "deleteForward:", "deleteWordForward:"),
        .enter => "insertNewline:",
        .tab => pick(shift, "insertTab:", "insertBacktab:"),
        .escape => "cancelOperation:",
        .a => "selectAll:",
        .c => "copy:",
        .x => "cut:",
        .k => "findChat:",
        .y => "redo:",
        .z => pick(shift, "undo:", "redo:"),
        .v => unreachable,
    });
    return true;
}

/// Commands a list or dialog may want before a text field does.
fn capturable(name: []const u8) bool {
    for ([_][]const u8{ "moveUp:", "moveDown:", "insertNewline:", "insertTab:", "cancelOperation:" }) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}
pub fn command(name: []const u8) void {
    if ((state.capture_last and capturable(name)) or !state.act(name)) {
        // Lives only until `present` returns.
        state.command = name;
    }
    present();
}

/// Where the caret is, in pixels, for windows that suggest words.
pub fn caret() ui.Rect {
    const b = state.caret_box;
    return .{ .x = b.x * scale, .y = b.y * scale + @as(f32, @floatFromInt(barHeight())), .w = b.w * scale, .h = b.h * scale };
}

// ---------------------------------------------------------------- things the app can ask for

pub fn date(arena: std.mem.Allocator, ms: i64, template: []const u8) []const u8 {
    return below.date(arena, ms, std.mem.eql(u8, template, "jmm")) catch "";
}
var copied: []const u8 = "";
pub fn copy(text: []const u8) void {
    gpa.free(copied);
    copied = gpa.dupe(u8, text) catch "";
    if (options.testing) driver.copied = copied else below.copy(copied);
}
/// Opens a web link in the person's browser.
pub fn openLink(link: []const u8) void {
    if (!std.mem.startsWith(u8, link, "https://") and !std.mem.startsWith(u8, link, "http://")) return;
    if (!options.testing) below.openLink(link);
}
/// Plays a short WAV recording, at a volume from 0 to 1. The bytes have to stay.
pub fn play(name: []const u8, wav: []const u8, volume: f32) void {
    if (options.testing) return driver.played.append(gpa, name) catch {};
    // The same recording, quieter. Its samples follow a head of 44 bytes.
    const own = gpa.alignedAlloc(u8, .@"4", wav.len) catch return;
    @memcpy(own[0..44], wav[0..44]);
    var i: usize = 44;
    while (i + 1 < wav.len) : (i += 2) {
        const v: f32 = @floatFromInt(std.mem.readInt(i16, wav[i..][0..2], .little));
        std.mem.writeInt(i16, own[i..][0..2], @round(v * volume), .little);
    }
    below.play(own);
}
/// Tells the person about something while they look elsewhere.
pub fn notify(title: []const u8, body: []const u8) void {
    if (options.testing) return driver.noticed.append(gpa, std.fmt.allocPrint(gpa, "{s}: {s}", .{ title, body }) catch return) catch {};
    @import("notify.zig").show(title, body);
}
/// Whether the person is using this window right now.
pub fn focused() bool {
    return if (options.testing) driver.focused else below.focused();
}
/// Lets the person choose any file. Null when they change their mind.
pub fn pickFile() ?[]const u8 {
    if (options.testing) return gpa.dupe(u8, driver.pick) catch null;
    return below.pick(.any, "");
}
/// Lets the person say where a new file should go.
pub fn saveFile(name: []const u8) ?[]const u8 {
    if (options.testing) return gpa.dupe(u8, driver.pick) catch null;
    return below.pick(.new, name);
}

/// Lets the person choose a picture of their own, and gives its middle as a square.
/// Returns null when they change their mind.
pub fn pickPicture(comptime side: usize) error{Unreadable}!?[]const u32 {
    const path = if (options.testing) gpa.dupe(u8, driver.pick) catch return error.Unreadable else below.pick(.picture, "") orelse return null;
    defer gpa.free(path);
    const out = gpa.alloc(u32, side * side) catch return error.Unreadable;
    errdefer gpa.free(out);
    // What shows through where a picture is transparent.
    @memset(out, 0xff1b1b20);
    if (!below.readPicture(path, side, out)) return error.Unreadable;
    return out;
}
pub fn readImage(path: []const u8, most: usize) ?taken.Image {
    return below.readImage(path, most);
}
pub fn fullscreen(on: bool) void {
    if (!options.testing) below.fullscreen(on);
}
/// Matches the title bar to the page.
pub fn setTheme(is_light: bool, bar: ui.Color) void {
    bar_color = bar;
    bar_ink = if (is_light) .{ .r = 60, .g = 58, .b = 64 } else .{ .r = 200, .g = 198, .b = 204 };
    if (!options.testing) below.theme(is_light, bar);
}

// ---------------------------------------------------------------- for tests

pub fn setSize(w: f64, h: f64) void {
    resized(@round(w * scale), @round(h * scale), scale);
}
pub fn snapshot(use: *const fn (px: []const u32, stride: usize, w: usize, h: usize) void) bool {
    present();
    use(pixels, width, width, height);
    return true;
}
