//! Pictures of the screen. On macOS and Linux the person chooses what to show in a window of
//! the system, so Quikk never sees anything else. On Windows it is the main screen.
const std = @import("std");
const options = @import("options");
const builtin = @import("builtin");
const system = switch (builtin.os.tag) {
    .macos => @import("capture_mac.zig"),
    .windows => @import("capture_windows.zig"),
    else => @import("capture_linux.zig"),
};

/// Pictures are made to fit in here.
pub const max_w = 1920;
pub const max_h = 1080;

pub const Sink = struct {
    /// Called from any thread with 0xAARRGGBB pixels, `stride` of them per line.
    picture: *const fn (px: [*]const u32, stride: usize, w: usize, h: usize) void,
    /// Called from any thread when it is over, or never began.
    ended: *const fn (why: End) void,
};
pub const End = enum { stopped, changed_mind, failed, not_here };

/// Said when this system can't do it.
pub const missing = system.missing;

/// The largest size with these proportions that is allowed. Both are even.
pub fn fitting(w: u32, h: u32) [2]u32 {
    const fw: f32 = @floatFromInt(w);
    const fh: f32 = @floatFromInt(h);
    const s = @min(1, max_w / fw, max_h / fh);
    return .{ @max(16, @as(u32, @round(fw * s)) & ~@as(u32, 1)), @max(16, @as(u32, @round(fh * s)) & ~@as(u32, 1)) };
}

var sink: Sink = undefined;

/// Something to look at, for tests: a page that scrolls and a square that moves.
const pretend = struct {
    var on: std.atomic.Value(bool) = .init(false);
    var thread: ?std.Thread = null;
    fn work() void {
        const w = 1280;
        const h = 720;
        const px = std.heap.c_allocator.alloc(u32, w * h) catch return;
        defer std.heap.c_allocator.free(px);
        var t: usize = 0;
        while (on.load(.acquire)) : (t += 1) {
            for (px, 0..) |*p, i| {
                const x = i % w;
                const y = i / w;
                const line = (y + t * 3) / 24;
                const ink = (y + t * 3) % 24 < 11 and x > 40 and x < 300 + (line * 7919) % 900 and (x * 31 + line * 17) % 9 < 5;
                p.* = if (ink) 0xffe8e6ea else 0xff26262c;
            }
            const at = 40 + t * 9 % (w - 200);
            for (0..120) |y| @memset(px[(300 + y) * w + at ..][0..120], 0xffe0186c);
            sink.picture(px.ptr, w, w, h);
            @import("core").sys.sleepMs(50);
        }
    }
};

/// Lets the person choose what to show. Call from the main thread.
pub fn start(s: Sink) void {
    stop();
    sink = s;
    if (options.testing) {
        pretend.on.store(true, .release);
        pretend.thread = std.Thread.spawn(.{}, pretend.work, .{}) catch null;
        return;
    }
    system.start(s);
}
pub fn stop() void {
    if (options.testing) {
        pretend.on.store(false, .release);
        if (pretend.thread) |t| t.join();
        pretend.thread = null;
        return;
    }
    system.stop();
}
