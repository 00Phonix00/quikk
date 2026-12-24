//! Pictures of the main screen on Windows.
const std = @import("std");
const capture = @import("capture.zig");
const sys = @import("core").sys;
const win32 = @import("win32.zig");
const Handle = ?*anyopaque;
extern "user32" fn GetDC(w: Handle) callconv(.winapi) Handle;
extern "user32" fn ReleaseDC(w: Handle, dc: Handle) callconv(.winapi) c_int;
extern "user32" fn GetSystemMetrics(i: c_int) callconv(.winapi) c_int;
extern "gdi32" fn CreateCompatibleDC(dc: Handle) callconv(.winapi) Handle;
extern "gdi32" fn DeleteDC(dc: Handle) callconv(.winapi) c_int;
extern "gdi32" fn CreateDIBSection(dc: Handle, info: *const win32.Info, use: u32, px: *?[*]const u32, file: Handle, offset: u32) callconv(.winapi) Handle;
extern "gdi32" fn SelectObject(dc: Handle, o: Handle) callconv(.winapi) Handle;
extern "gdi32" fn DeleteObject(o: Handle) callconv(.winapi) c_int;
extern "gdi32" fn SetStretchBltMode(dc: Handle, mode: c_int) callconv(.winapi) c_int;
extern "gdi32" fn StretchBlt(to: Handle, x: c_int, y: c_int, w: c_int, h: c_int, from: Handle, sx: c_int, sy: c_int, sw: c_int, sh: c_int, how: u32) callconv(.winapi) c_int;
const Pointer = extern struct { size: u32 = @sizeOf(Pointer), flags: u32 = 0, shape: Handle = null, x: i32 = 0, y: i32 = 0 };
const Icon = extern struct { icon: c_int = 0, hot_x: u32 = 0, hot_y: u32 = 0, mask: Handle = null, color: Handle = null };
extern "user32" fn GetCursorInfo(p: *Pointer) callconv(.winapi) c_int;
extern "user32" fn GetIconInfo(shape: Handle, i: *Icon) callconv(.winapi) c_int;
extern "user32" fn DrawIconEx(dc: Handle, x: c_int, y: c_int, shape: Handle, w: c_int, h: c_int, step: u32, back: Handle, flags: u32) callconv(.winapi) c_int;

/// Windows leaves the mouse pointer out of pictures of the screen.
fn drawPointer(dc: Handle, size: [2]c_int, fit: [2]u32) void {
    var p: Pointer = .{};
    if (GetCursorInfo(&p) == 0 or p.flags & 1 == 0) return;
    var i: Icon = .{};
    if (GetIconInfo(p.shape, &i) == 0) return;
    defer _ = DeleteObject(i.mask);
    defer _ = DeleteObject(i.color);
    const x = @divTrunc((p.x - @as(i32, @intCast(i.hot_x))) * @as(i32, @intCast(fit[0])), @max(1, size[0]));
    const y = @divTrunc((p.y - @as(i32, @intCast(i.hot_y))) * @as(i32, @intCast(fit[1])), @max(1, size[1]));
    _ = DrawIconEx(dc, x, y, p.shape, 0, 0, 0, null, 3);
}

pub const missing = "Quikk can't share this screen.";
var on: std.atomic.Value(bool) = .init(false);
var thread: ?std.Thread = null;

pub fn start(sink: capture.Sink) void {
    on.store(true, .release);
    thread = std.Thread.spawn(.{}, work, .{sink}) catch return sink.ended(.failed);
}
pub fn stop() void {
    on.store(false, .release);
    if (thread) |t| t.join();
    thread = null;
}
fn work(sink: capture.Sink) void {
    const screen = GetDC(null);
    defer _ = ReleaseDC(null, screen);
    const dc = CreateCompatibleDC(screen);
    defer _ = DeleteDC(dc);
    _ = SetStretchBltMode(dc, 4);
    var bitmap: Handle = null;
    defer _ = DeleteObject(bitmap);
    var px: ?[*]const u32 = null;
    var size: [2]c_int = .{ 0, 0 };
    var fit: [2]u32 = .{ 0, 0 };
    while (on.load(.acquire)) {
        const began = sys.now();
        const now: [2]c_int = .{ GetSystemMetrics(0), GetSystemMetrics(1) };
        if (now[0] != size[0] or now[1] != size[1]) {
            size = now;
            fit = capture.fitting(@intCast(@max(1, now[0])), @intCast(@max(1, now[1])));
            const next = CreateDIBSection(screen, &.{ .w = @intCast(fit[0]), .h = -@as(i32, @intCast(fit[1])) }, 0, &px, null, 0) orelse return sink.ended(.failed);
            _ = SelectObject(dc, next);
            _ = DeleteObject(bitmap);
            bitmap = next;
        }
        // With windows that are partly transparent, too.
        if (StretchBlt(dc, 0, 0, @intCast(fit[0]), @intCast(fit[1]), screen, 0, 0, size[0], size[1], 0x40cc0020) != 0) {
            drawPointer(dc, size, fit);
            sink.picture(px.?, fit[0], fit[0], fit[1]);
        }
        sys.sleepMs(@intCast(std.math.clamp(50 - (sys.now() - began), 5, 50)));
    }
}
