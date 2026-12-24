//! A window on Windows.
const std = @import("std");
const ui = @import("ui.zig");
const desk = @import("desk.zig");
const taken = @import("taken.zig");
const gpa = std.heap.c_allocator;
const Handle = ?*anyopaque;
const Text = [*:0]const u16;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

const Point = extern struct { x: i32, y: i32 };
const Rect = extern struct { l: i32, t: i32, r: i32, b: i32 };
const Msg = extern struct { window: Handle, kind: u32, w: usize, l: isize, time: u32, at: Point, private: u32 };
const Class = extern struct { size: u32 = @sizeOf(Class), style: u32 = 0, call: *const fn (Handle, u32, usize, isize) callconv(.winapi) isize, a: i32 = 0, b: i32 = 0, instance: Handle, icon: Handle, cursor: Handle, back: Handle = null, menu: ?Text = null, name: Text, small: Handle };
pub const Info = extern struct { size: u32 = 40, w: i32, h: i32, planes: u16 = 1, bits: u16 = 32, compression: u32 = 0, len: u32 = 0, x: i32 = 0, y: i32 = 0, used: u32 = 0, important: u32 = 0, colors: u32 = 0 };
const Track = extern struct { size: u32 = @sizeOf(Track), flags: u32 = 2, window: Handle, time: u32 = 0 };
const MinMax = extern struct { a: Point, b: Point, c: Point, least: Point, most: Point };
const Composition = extern struct { style: u32 = 2, at: Point, area: Rect = .{ .l = 0, .t = 0, .r = 0, .b = 0 } };
const Time = extern struct { year: u16, month: u16, weekday: u16, day: u16, hour: u16, minute: u16, second: u16, ms: u16 };
const Chooser = extern struct { size: u32 = @sizeOf(Chooser), owner: Handle, instance: Handle = null, filter: ?Text, own: ?*anyopaque = null, own_len: u32 = 0, index: u32 = 0, file: [*]u16, file_len: u32, title_out: ?*anyopaque = null, title_len: u32 = 0, folder: ?Text = null, title: ?Text = null, flags: u32, offset: u16 = 0, ext: u16 = 0, def: ?Text = null, data: isize = 0, hook: ?*anyopaque = null, template: ?Text = null, r1: ?*anyopaque = null, r2: u32 = 0, more: u32 = 0 };

extern "user32" fn RegisterClassExW(c: *const Class) callconv(.winapi) u16;
extern "user32" fn CreateWindowExW(ex: u32, class: Text, title: Text, style: u32, x: i32, y: i32, w: i32, h: i32, parent: Handle, menu: Handle, instance: Handle, data: ?*anyopaque) callconv(.winapi) Handle;
extern "user32" fn DefWindowProcW(w: Handle, m: u32, a: usize, b: isize) callconv(.winapi) isize;
extern "user32" fn ShowWindow(w: Handle, how: i32) callconv(.winapi) c_int;
extern "user32" fn PeekMessageW(m: *Msg, w: Handle, a: u32, b: u32, remove: u32) callconv(.winapi) c_int;
extern "user32" fn TranslateMessage(m: *const Msg) callconv(.winapi) c_int;
extern "user32" fn DispatchMessageW(m: *const Msg) callconv(.winapi) isize;
extern "user32" fn PostMessageW(w: Handle, m: u32, a: usize, b: isize) callconv(.winapi) c_int;
extern "user32" fn PostQuitMessage(code: i32) callconv(.winapi) void;
extern "user32" fn MsgWaitForMultipleObjectsEx(n: u32, h: ?*const Handle, ms: u32, mask: u32, flags: u32) callconv(.winapi) u32;
extern "user32" fn GetClientRect(w: Handle, r: *Rect) callconv(.winapi) c_int;
extern "user32" fn SetWindowPos(w: Handle, after: Handle, x: i32, y: i32, cx: i32, cy: i32, flags: u32) callconv(.winapi) c_int;
extern "user32" fn AdjustWindowRectExForDpi(r: *Rect, style: u32, menu: c_int, ex: u32, dpi: u32) callconv(.winapi) c_int;
extern "user32" fn GetDpiForWindow(w: Handle) callconv(.winapi) u32;
extern "user32" fn GetDpiForSystem() callconv(.winapi) u32;
extern "user32" fn SetProcessDpiAwarenessContext(v: isize) callconv(.winapi) c_int;
extern "user32" fn GetDC(w: Handle) callconv(.winapi) Handle;
extern "user32" fn ReleaseDC(w: Handle, dc: Handle) callconv(.winapi) c_int;
extern "user32" fn ValidateRect(w: Handle, r: ?*const Rect) callconv(.winapi) c_int;
extern "user32" fn LoadCursorW(i: Handle, name: usize) callconv(.winapi) Handle;
extern "user32" fn LoadIconW(i: Handle, name: usize) callconv(.winapi) Handle;
extern "user32" fn SetCursor(c: Handle) callconv(.winapi) Handle;
extern "user32" fn SetCapture(w: Handle) callconv(.winapi) Handle;
extern "user32" fn ReleaseCapture() callconv(.winapi) c_int;
extern "user32" fn TrackMouseEvent(t: *Track) callconv(.winapi) c_int;
extern "user32" fn GetKeyState(k: i32) callconv(.winapi) i16;
extern "user32" fn IsIconic(w: Handle) callconv(.winapi) c_int;
extern "user32" fn SetForegroundWindow(w: Handle) callconv(.winapi) c_int;
extern "user32" fn GetForegroundWindow() callconv(.winapi) Handle;
extern "user32" fn OpenClipboard(w: Handle) callconv(.winapi) c_int;
extern "user32" fn CloseClipboard() callconv(.winapi) c_int;
extern "user32" fn EmptyClipboard() callconv(.winapi) c_int;
extern "user32" fn SetClipboardData(kind: u32, h: Handle) callconv(.winapi) Handle;
extern "user32" fn GetClipboardData(kind: u32) callconv(.winapi) Handle;
extern "kernel32" fn GlobalAlloc(flags: u32, len: usize) callconv(.winapi) Handle;
extern "kernel32" fn GlobalLock(h: Handle) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GlobalUnlock(h: Handle) callconv(.winapi) c_int;
extern "kernel32" fn GetModuleHandleW(name: ?Text) callconv(.winapi) Handle;
extern "kernel32" fn FileTimeToSystemTime(t: *const u64, out: *Time) callconv(.winapi) c_int;
extern "kernel32" fn SystemTimeToTzSpecificLocalTime(zone: ?*anyopaque, t: *const Time, out: *Time) callconv(.winapi) c_int;
extern "kernel32" fn GetTimeFormatEx(locale: ?Text, flags: u32, t: *const Time, format: ?Text, out: [*]u16, len: i32) callconv(.winapi) i32;
extern "kernel32" fn GetDateFormatEx(locale: ?Text, flags: u32, t: *const Time, format: ?Text, out: [*]u16, len: i32, calendar: ?Text) callconv(.winapi) i32;
extern "kernel32" fn GetLocaleInfoEx(locale: ?Text, kind: u32, out: [*]u16, len: i32) callconv(.winapi) i32;
extern "gdi32" fn SetDIBitsToDevice(dc: Handle, x: i32, y: i32, w: u32, h: u32, sx: i32, sy: i32, first: u32, lines: u32, px: *const anyopaque, info: *const Info, use: u32) callconv(.winapi) i32;
extern "shell32" fn ShellExecuteW(w: Handle, verb: ?Text, file: Text, args: ?Text, dir: ?Text, show: i32) callconv(.winapi) Handle;
extern "comdlg32" fn GetSaveFileNameW(c: *Chooser) callconv(.winapi) c_int;
extern "comdlg32" fn GetOpenFileNameW(c: *Chooser) callconv(.winapi) c_int;
extern "winmm" fn PlaySoundW(data: ?*const anyopaque, m: Handle, flags: u32) callconv(.winapi) c_int;
extern "dwmapi" fn DwmSetWindowAttribute(w: Handle, kind: u32, v: *const anyopaque, len: u32) callconv(.winapi) i32;
extern "imm32" fn ImmGetContext(w: Handle) callconv(.winapi) Handle;
extern "imm32" fn ImmReleaseContext(w: Handle, c: Handle) callconv(.winapi) c_int;
extern "imm32" fn ImmSetCompositionWindow(c: Handle, f: *const Composition) callconv(.winapi) c_int;

pub const Open = struct { title: []const u8, w: f64, h: f64, min_w: f64, min_h: f64 };
const style = 0x00cf0000;
const wake_up = 0x8000;
pub const note_clicked = 0x8001;
pub var window: Handle = null;
pub var icon: Handle = null;
var least: Point = .{ .x = 0, .y = 0 };
var cursors: [3]Handle = undefined;
var cursor_now: usize = 0;
var inside = false;
/// Windows runs a loop of its own while a window is moved or a dialog is open.
var elsewhere = false;
var shown: []const u32 = &.{};
var shown_w: u32 = 0;
var shown_h: u32 = 0;
var half: u16 = 0;

pub fn open(o: Open) !void {
    _ = SetProcessDpiAwarenessContext(-4);
    const self = GetModuleHandleW(null);
    for (&cursors, [_]usize{ 32512, 32649, 32513 }) |*c, name| c.* = LoadCursorW(null, name);
    icon = LoadIconW(self, 1) orelse LoadIconW(null, 32512);
    if (RegisterClassExW(&.{ .call = &call, .instance = self, .icon = icon, .cursor = null, .name = L("Quikk"), .small = icon }) == 0) return error.NoWindow;
    const dpi = GetDpiForSystem();
    const s = @as(f64, @floatFromInt(dpi)) / 96;
    least = .{ .x = @round(o.min_w), .y = @round(o.min_h) };
    var r: Rect = .{ .l = 0, .t = 0, .r = @round(o.w * s), .b = @round(o.h * s) };
    _ = AdjustWindowRectExForDpi(&r, style, 0, 0, dpi);
    const title = try std.unicode.utf8ToUtf16LeAllocZ(gpa, o.title);
    const anywhere: i32 = std.math.minInt(i32);
    window = CreateWindowExW(0, L("Quikk"), title, style, anywhere, 0, r.r - r.l, r.b - r.t, null, null, self, null) orelse return error.NoWindow;
    DragAcceptFiles(window, 1);
    theme(false, .{ .r = 10, .g = 10, .b = 12 });
    size();
    _ = ShowWindow(window, 5);
}
fn size() void {
    var r: Rect = undefined;
    if (GetClientRect(window, &r) == 0 or r.r <= 0 or r.b <= 0) return;
    desk.resized(@intCast(r.r), @intCast(r.b), @as(f32, @floatFromInt(GetDpiForWindow(window))) / 96);
}

pub fn wake() void {
    _ = PostMessageW(window, wake_up, 0, 0);
}
pub fn step(ms: ?u32) bool {
    _ = MsgWaitForMultipleObjectsEx(0, null, ms orelse 0xffffffff, 0x1cff, 4);
    var m: Msg = undefined;
    while (PeekMessageW(&m, null, 0, 0, 1) != 0) {
        if (m.kind == 0x12) return false;
        _ = TranslateMessage(&m);
        _ = DispatchMessageW(&m);
    }
    return true;
}
/// Windows draw their own title bars here.
pub fn bar() f32 {
    return 0;
}
pub const Press = enum { move, close, minimize, maximize };
pub fn press(_: Press) void {}
pub fn fullscreen(_: bool) void {}

fn held(k: i32) bool {
    return GetKeyState(k) < 0;
}
fn low(l: isize) f32 {
    return @floatFromInt(@as(i16, @truncate(l)));
}
fn high(l: isize) f32 {
    return @floatFromInt(@as(i16, @truncate(l >> 16)));
}

fn call(w: Handle, m: u32, a: usize, b: isize) callconv(.winapi) isize {
    switch (m) {
        0x2 => {
            @import("notify.zig").end();
            PostQuitMessage(0);
        },
        note_clicked => if (b & 0xffff == 0x405 or b & 0xffff == 0x202) {
            _ = ShowWindow(w, if (IsIconic(w) != 0) 9 else 5);
            _ = SetForegroundWindow(w);
        },
        0x5 => if (window != null) size(),
        0x6 => desk.redraw(),
        0xf => {
            _ = ValidateRect(w, null);
            blit();
            return 0;
        },
        0x14 => return 1,
        0x20 => if (b & 0xffff == 1) {
            _ = SetCursor(cursors[cursor_now]);
            return 1;
        },
        0x24 => {
            const i: *MinMax = @ptrFromInt(@as(usize, @bitCast(b)));
            const dpi = if (window != null) GetDpiForWindow(window) else 96;
            const by = @as(f64, @floatFromInt(dpi)) / 96;
            var r: Rect = .{ .l = 0, .t = 0, .r = @round(@as(f64, @floatFromInt(least.x)) * by), .b = @round(@as(f64, @floatFromInt(least.y)) * by) };
            _ = AdjustWindowRectExForDpi(&r, style, 0, 0, dpi);
            i.least = .{ .x = r.r - r.l, .y = r.b - r.t };
            return 0;
        },
        0x233 => {
            const h: Handle = @ptrFromInt(a);
            const files = filesIn(h);
            DragFinish(h);
            _ = SetForegroundWindow(w);
            _ = hand(files);
            return 0;
        },
        0x231 => elsewhere = true,
        0x232 => elsewhere = false,
        0x2e0 => {
            const r: *const Rect = @ptrFromInt(@as(usize, @bitCast(b)));
            _ = SetWindowPos(w, null, r.l, r.t, r.r - r.l, r.b - r.t, 0x14);
            size();
            return 0;
        },
        wake_up => {
            if (elsewhere) desk.turn();
            return 0;
        },
        0x200 => {
            if (!inside) {
                inside = true;
                var t: Track = .{ .window = w };
                _ = TrackMouseEvent(&t);
            }
            desk.place(low(b), high(b), held(0x10));
            desk.redraw();
        },
        0x2a3 => {
            inside = false;
            desk.left();
        },
        0x201 => {
            _ = SetCapture(w);
            desk.place(low(b), high(b), held(0x10));
            desk.mouseDown();
        },
        0x202 => {
            desk.place(low(b), high(b), held(0x10));
            desk.mouseUp();
            _ = ReleaseCapture();
        },
        0x204 => {
            desk.place(low(b), high(b), held(0x10));
            desk.otherMouseDown();
        },
        0x20a => desk.wheel(high(@bitCast(a & 0xffffffff)) / 120 * 60),
        0x100 => {
            const k: ?desk.Key = switch (a) {
                0x25 => .left,
                0x26 => .up,
                0x27 => .right,
                0x28 => .down,
                0x24 => .home,
                0x23 => .end,
                0x08 => .backspace,
                0x2e => .delete,
                0x0d => .enter,
                0x09 => .tab,
                0x1b => .escape,
                'A' => .a,
                'C' => .c,
                'K' => .k,
                'V' => .v,
                'X' => .x,
                'Y' => .y,
                'Z' => .z,
                else => null,
            };
            // Some keyboards write letters with Ctrl and Alt together.
            if (k) |x| _ = desk.key(x, held(0x10), held(0x11) and !held(0x12));
            return 0;
        },
        0x102 => {
            const u: u16 = @truncate(a);
            if (u >= 0xd800 and u < 0xdc00) {
                half = u;
                return 0;
            }
            var out: [4]u8 = undefined;
            const char: u21 = if (u >= 0xdc00 and u < 0xe000) blk: {
                if (half == 0) return 0;
                defer half = 0;
                break :blk 0x10000 + (@as(u21, half & 0x3ff) << 10 | (u & 0x3ff));
            } else u;
            desk.typed(out[0 .. std.unicode.utf8Encode(char, &out) catch return 0]);
            return 0;
        },
        0x10d => {
            const c = ImmGetContext(w);
            const at = desk.caret();
            _ = ImmSetCompositionWindow(c, &.{ .at = .{ .x = @round(at.x), .y = @round(at.y) } });
            _ = ImmReleaseContext(w, c);
        },
        else => {},
    }
    return DefWindowProcW(w, m, a, b);
}

pub fn show(px: []const u32, w: u32, h: u32) void {
    shown = px;
    shown_w = w;
    shown_h = h;
    blit();
}
fn blit() void {
    if (shown.len == 0) return;
    const dc = GetDC(window);
    defer _ = ReleaseDC(window, dc);
    _ = SetDIBitsToDevice(dc, 0, 0, shown_w, shown_h, 0, 0, 0, shown_h, shown.ptr, &.{ .w = @intCast(shown_w), .h = -@as(i32, @intCast(shown_h)) }, 0);
}
pub fn cursor(c: ui.Cursor) void {
    const i: usize = switch (c) {
        .arrow => 0,
        .hand => 1,
        .text => 2,
    };
    if (i == cursor_now) return;
    cursor_now = i;
    if (inside) _ = SetCursor(cursors[i]);
}
pub fn focused() bool {
    return GetForegroundWindow() == window;
}
pub fn theme(light: bool, color: ui.Color) void {
    const dark: c_int = @intFromBool(!light);
    _ = DwmSetWindowAttribute(window, 20, &dark, 4);
    const v: u32 = @as(u32, color.b) << 16 | @as(u32, color.g) << 8 | color.r;
    _ = DwmSetWindowAttribute(window, 35, &v, 4);
}

// ---------------------------------------------------------------- things the app can ask for

pub fn copy(text: []const u8) void {
    const w = std.unicode.utf8ToUtf16LeAllocZ(gpa, text) catch return;
    defer gpa.free(w);
    if (OpenClipboard(window) == 0) return;
    defer _ = CloseClipboard();
    _ = EmptyClipboard();
    const h = GlobalAlloc(2, (w.len + 1) * 2) orelse return;
    const to: [*]u16 = @ptrCast(@alignCast(GlobalLock(h) orelse return));
    @memcpy(to[0 .. w.len + 1], w[0 .. w.len + 1]);
    _ = GlobalUnlock(h);
    _ = SetClipboardData(13, h);
}
pub fn paste() ?[]u8 {
    if (OpenClipboard(window) == 0) return null;
    defer _ = CloseClipboard();
    const h = GetClipboardData(13) orelse return null;
    const from: Text = @ptrCast(@alignCast(GlobalLock(h) orelse return null));
    defer _ = GlobalUnlock(h);
    const text = std.unicode.utf16LeToUtf8Alloc(gpa, std.mem.span(from)) catch return null;
    // Lines end with two characters here.
    const n = std.mem.replace(u8, text, "\r\n", "\n", text);
    return gpa.realloc(text, text.len - n) catch text;
}
pub fn openLink(link: []const u8) void {
    const w = std.unicode.utf8ToUtf16LeAllocZ(gpa, link) catch return;
    defer gpa.free(w);
    _ = ShellExecuteW(window, L("open"), w, null, null, 1);
}

var playing: []align(4) u8 = &.{};
pub fn play(wav: []align(4) u8) void {
    // From memory, without waiting for it to end. Starting one stops the last.
    _ = PlaySoundW(wav.ptr, null, 1 | 2 | 4);
    gpa.free(playing);
    playing = wav;
}

pub fn date(arena: std.mem.Allocator, ms: i64, clock: bool) ![]const u8 {
    const t: u64 = @intCast((ms + 11_644_473_600_000) * 10_000);
    var utc: Time = undefined;
    var here: Time = undefined;
    if (FileTimeToSystemTime(&t, &utc) == 0 or SystemTimeToTzSpecificLocalTime(null, &utc, &here) == 0) return "";
    var out: [128]u16 = undefined;
    if (clock) {
        const n = GetTimeFormatEx(null, 2, &here, null, &out, out.len);
        return if (n < 1) "" else std.unicode.utf16LeToUtf8Alloc(arena, out[0..@intCast(n - 1)]);
    }
    // The order of day and month, as people here write it.
    var format: [100]u16 = undefined;
    const head = L("dddd ");
    @memcpy(format[0..head.len], head);
    if (GetLocaleInfoEx(null, 0x78, format[head.len..].ptr, format.len - head.len) < 1) return "";
    const n = GetDateFormatEx(null, 0, &here, @ptrCast(&format), &out, out.len, null);
    return if (n < 1) "" else std.unicode.utf16LeToUtf8Alloc(arena, out[0..@intCast(n - 1)]);
}

pub fn pick(what: enum { picture, any, new }, name: []const u8) ?[]const u8 {
    var file: [1024:0]u16 = @splat(0);
    _ = std.unicode.utf8ToUtf16Le(&file, name) catch return null;
    var c: Chooser = .{ .owner = window, .filter = if (what == .picture) L("Pictures\x00*.png;*.jpg;*.jpeg;*.gif;*.bmp;*.tif;*.tiff\x00") else L("All files\x00*.*\x00"), .file = &file, .file_len = file.len, .flags = 0x8 | 0x80000 | if (what == .new) @as(u32, 0x2) else 0x1000 };
    if ((if (what == .new) GetSaveFileNameW(&c) else GetOpenFileNameW(&c)) == 0) return null;
    return std.unicode.utf16LeToUtf8Alloc(gpa, std.mem.sliceTo(&file, 0)) catch null;
}

const Start = extern struct { version: u32 = 1, debug: ?*anyopaque = null, a: c_int = 0, b: c_int = 0 };
const Item = extern struct { id: u32, len: u32, kind: u16, value: ?*const u16 };
extern "gdiplus" fn GdiplusStartup(token: *usize, in: *const Start, out: ?*anyopaque) callconv(.winapi) c_int;
extern "gdiplus" fn GdipCreateBitmapFromFile(path: Text, out: *Handle) callconv(.winapi) c_int;
extern "gdiplus" fn GdipCreateBitmapFromScan0(w: i32, h: i32, stride: i32, format: i32, px: ?*anyopaque, out: *Handle) callconv(.winapi) c_int;
extern "gdiplus" fn GdipGetImageGraphicsContext(i: Handle, out: *Handle) callconv(.winapi) c_int;
extern "gdiplus" fn GdipSetInterpolationMode(g: Handle, mode: c_int) callconv(.winapi) c_int;
extern "gdiplus" fn GdipDrawImageRectI(g: Handle, i: Handle, x: i32, y: i32, w: i32, h: i32) callconv(.winapi) c_int;
extern "gdiplus" fn GdipGetImageWidth(i: Handle, out: *u32) callconv(.winapi) c_int;
extern "gdiplus" fn GdipGetImageHeight(i: Handle, out: *u32) callconv(.winapi) c_int;
extern "gdiplus" fn GdipGetPropertyItemSize(i: Handle, id: u32, out: *u32) callconv(.winapi) c_int;
extern "gdiplus" fn GdipGetPropertyItem(i: Handle, id: u32, len: u32, out: *anyopaque) callconv(.winapi) c_int;
extern "gdiplus" fn GdipImageRotateFlip(i: Handle, how: c_int) callconv(.winapi) c_int;
extern "gdiplus" fn GdipDisposeImage(i: Handle) callconv(.winapi) c_int;
extern "gdiplus" fn GdipDeleteGraphics(g: Handle) callconv(.winapi) c_int;
var token: usize = 0;

fn load(path: []const u8) ?Handle {
    if (token == 0 and GdiplusStartup(&token, &.{}, null) != 0) return null;
    const wide = std.unicode.utf8ToUtf16LeAllocZ(gpa, path) catch return null;
    defer gpa.free(wide);
    var from: Handle = null;
    if (GdipCreateBitmapFromFile(wide, &from) != 0) return null;
    // Phones write down how they were held.
    var len: u32 = 0;
    var room: [128]u8 align(8) = undefined;
    if (GdipGetPropertyItemSize(from, 0x112, &len) == 0 and len <= room.len and GdipGetPropertyItem(from, 0x112, len, &room) == 0) {
        const item: *const Item = @ptrCast(&room);
        const turns = [_]c_int{ 0, 0, 4, 2, 6, 5, 1, 7, 3 };
        if (item.value) |v| if (v.* < turns.len) {
            _ = GdipImageRotateFlip(from, turns[v.*]);
        };
    }
    return from;
}
fn sizeOf(i: Handle) ?[2]u32 {
    var w: u32 = 0;
    var h: u32 = 0;
    _ = GdipGetImageWidth(i, &w);
    _ = GdipGetImageHeight(i, &h);
    return if (w == 0 or h == 0) null else .{ w, h };
}
fn shrunk(from: Handle, most: usize) ?taken.Image {
    const full = sizeOf(from) orelse return null;
    const w, const h = taken.fit(full[0], full[1], most);
    const out = taken.Image.init(w, h) orelse return null;
    if (paint(from, out.px, @intCast(w), @intCast(h), 0, 0, @intCast(w), @intCast(h))) return out;
    out.deinit();
    return null;
}
pub fn readImage(path: []const u8, most: usize) ?taken.Image {
    const from = load(path) orelse return null;
    defer _ = GdipDisposeImage(from);
    return shrunk(from, most);
}
/// Draws all of a picture into a part of `out`, over what is there.
fn paint(from: Handle, out: []u32, w: i32, h: i32, x: i32, y: i32, sw: i32, sh: i32) bool {
    var to: Handle = null;
    if (GdipCreateBitmapFromScan0(w, h, w * 4, 0x26200a, out.ptr, &to) != 0) return false;
    defer _ = GdipDisposeImage(to);
    var g: Handle = null;
    if (GdipGetImageGraphicsContext(to, &g) != 0) return false;
    defer _ = GdipDeleteGraphics(g);
    _ = GdipSetInterpolationMode(g, 7);
    return GdipDrawImageRectI(g, from, x, y, sw, sh) == 0;
}

// ---------------------------------------------------------------- files from elsewhere

extern "user32" fn IsClipboardFormatAvailable(kind: u32) callconv(.winapi) c_int;
extern "shell32" fn DragAcceptFiles(w: Handle, on: c_int) callconv(.winapi) void;
extern "shell32" fn DragQueryFileW(h: Handle, i: u32, out: ?[*]u16, len: u32) callconv(.winapi) u32;
extern "shell32" fn DragFinish(h: Handle) callconv(.winapi) void;
extern "gdiplus" fn GdipCreateBitmapFromHBITMAP(b: Handle, palette: Handle, out: *Handle) callconv(.winapi) c_int;

/// The paths of files that were dropped or copied.
fn filesIn(h: Handle) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (0..@min(20, DragQueryFileW(h, 0xffffffff, null, 0))) |i| {
        var buf: [1024]u16 = undefined;
        const n = DragQueryFileW(h, @intCast(i), &buf, buf.len);
        out.append(gpa, std.unicode.utf16LeToUtf8Alloc(gpa, buf[0..n]) catch continue) catch break;
    }
    return out.toOwnedSlice(gpa) catch &.{};
}
fn hand(files: []const []const u8) bool {
    defer gpa.free(files);
    for (files) |f| {
        desk.tookFile(f);
        gpa.free(f);
    }
    return files.len > 0;
}
pub fn pasteFiles() bool {
    if (IsClipboardFormatAvailable(15) == 0 or OpenClipboard(window) == 0) return false;
    const files = if (GetClipboardData(15)) |h| filesIn(h) else &.{};
    _ = CloseClipboard();
    return hand(files);
}
pub fn pastePicture(most: usize) ?taken.Image {
    if (token == 0 and GdiplusStartup(&token, &.{}, null) != 0) return null;
    if (IsClipboardFormatAvailable(2) == 0 or OpenClipboard(window) == 0) return null;
    defer _ = CloseClipboard();
    var from: Handle = null;
    if (GdipCreateBitmapFromHBITMAP(GetClipboardData(2) orelse return null, null, &from) != 0) return null;
    defer _ = GdipDisposeImage(from);
    return shrunk(from, most);
}

/// Puts the middle of a picture over what is in `out`.
pub fn readPicture(path: []const u8, side: usize, out: []u32) bool {
    const from = load(path) orelse return false;
    defer _ = GdipDisposeImage(from);
    const w, const h = sizeOf(from) orelse return false;
    const n: i32 = @intCast(side);
    const s = @as(f64, @floatFromInt(side)) / @as(f64, @floatFromInt(@min(w, h)));
    const sw: i32 = @round(@as(f64, @floatFromInt(w)) * s);
    const sh: i32 = @round(@as(f64, @floatFromInt(h)) * s);
    return paint(from, out, n, n, @divTrunc(n - sw, 2), @divTrunc(n - sh, 2), sw, sh);
}
