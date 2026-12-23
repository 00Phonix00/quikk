//! Pictures of the screen. The person always chooses what to show, in the system's own
//! window, so Quikk never sees anything else.
const std = @import("std");
const options = @import("options");
const objc = @import("objc.zig");
const id = objc.id;
const msg = objc.msg;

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
pub const missing = "Sharing your screen needs macOS 14 or newer.";

var sink: Sink = undefined;

const mac = struct {
    const SEL = objc.SEL;
    const Rect = extern struct { x: f64, y: f64, w: f64, h: f64 };
    const Time = extern struct { value: i64, scale: i32, flags: u32 = 1, epoch: i64 = 0 };
    extern "c" fn objc_getClass(name: [*:0]const u8) id;
    extern "c" fn dispatch_queue_create(name: [*:0]const u8, attr: id) id;
    extern "c" fn CMSampleBufferGetImageBuffer(b: id) id;
    extern "c" fn CVPixelBufferLockBaseAddress(b: id, flags: u64) i32;
    extern "c" fn CVPixelBufferUnlockBaseAddress(b: id, flags: u64) i32;
    extern "c" fn CVPixelBufferGetBaseAddress(b: id) ?[*]const u8;
    extern "c" fn CVPixelBufferGetBytesPerRow(b: id) usize;
    extern "c" fn CVPixelBufferGetWidth(b: id) usize;
    extern "c" fn CVPixelBufferGetHeight(b: id) usize;

    var watcher: id = null;
    var queue: id = null;
    /// Only the main thread touches this.
    var stream: id = null;

    fn chosen(_: id, _: SEL, _: id, filter: id, for_stream: id) callconv(.c) void {
        _ = msg(id, filter, "retain", .{});
        if (for_stream != null) _ = msg(id, for_stream, "retain", .{});
        objc.dispatch(objc.mainQueue(), std.mem.asBytes(&[2]usize{ @intFromPtr(filter), @intFromPtr(for_stream) }), begin);
    }
    fn cancelled(_: id, _: SEL, _: id, for_stream: id) callconv(.c) void {
        if (for_stream == null) sink.ended(.changed_mind);
    }
    fn failed(_: id, _: SEL, _: id) callconv(.c) void {
        sink.ended(.failed);
    }
    fn over(_: id, _: SEL, _: id, _: id) callconv(.c) void {
        sink.ended(.stopped);
    }
    fn got(_: id, _: SEL, _: id, sample: id, kind: isize) callconv(.c) void {
        if (kind != 0) return;
        const b = CMSampleBufferGetImageBuffer(sample);
        if (b == null or CVPixelBufferLockBaseAddress(b, 1) != 0) return;
        defer _ = CVPixelBufferUnlockBaseAddress(b, 1);
        const px = CVPixelBufferGetBaseAddress(b) orelse return;
        sink.picture(@ptrCast(@alignCast(px)), CVPixelBufferGetBytesPerRow(b) / 4, CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(b));
    }

    fn begin(bytes: []const u8) void {
        var both: [2]usize = undefined;
        @memcpy(std.mem.asBytes(&both), bytes);
        const filter: id = @ptrFromInt(both[0]);
        defer msg(void, filter, "release", .{});
        const config = objc.new("SCStreamConfiguration");
        defer msg(void, config, "release", .{});
        const r = msg(Rect, filter, "contentRect", .{});
        const s: f64 = msg(f32, filter, "pointPixelScale", .{});
        const fit = @min(1, max_w / @max(1, r.w * s), max_h / @max(1, r.h * s));
        msg(void, config, "setWidth:", .{@as(usize, @intFromFloat(@max(16, r.w * s * fit)))});
        msg(void, config, "setHeight:", .{@as(usize, @intFromFloat(@max(16, r.h * s * fit)))});
        msg(void, config, "setPixelFormat:", .{@as(u32, 0x42475241)});
        msg(void, config, "setMinimumFrameInterval:", .{Time{ .value = 1, .scale = 20 }});
        // The person picked something else while sharing.
        if (stream != null) {
            msg(void, stream, "updateContentFilter:completionHandler:", .{ filter, @as(id, null) });
            msg(void, stream, "updateConfiguration:completionHandler:", .{ config, @as(id, null) });
            return;
        }
        if (queue == null) queue = dispatch_queue_create("app.quikk.screen", null);
        stream = msg(id, msg(id, objc.class("SCStream"), "alloc", .{}), "initWithFilter:configuration:delegate:", .{ filter, config, watcher });
        if (stream == null or !msg(bool, stream, "addStreamOutput:type:sampleHandlerQueue:error:", .{ watcher, @as(isize, 0), queue, @as(id, null) })) return sink.ended(.failed);
        msg(void, stream, "startCaptureWithCompletionHandler:", .{@as(id, null)});
    }

    fn start() void {
        const kind = objc_getClass("SCContentSharingPicker") orelse return sink.ended(.not_here);
        const picker = msg(id, kind, "sharedPicker", .{});
        if (watcher == null) {
            watcher = objc.new(objc.subclass("HuskCapture", "NSObject", "SCContentSharingPickerObserver", &.{
                .{ .sel = "contentSharingPicker:didUpdateWithFilter:forStream:", .imp = @ptrCast(&chosen), .types = "v@:@@@" },
                .{ .sel = "contentSharingPicker:didCancelForStream:", .imp = @ptrCast(&cancelled), .types = "v@:@@" },
                .{ .sel = "contentSharingPickerStartDidFailWithError:", .imp = @ptrCast(&failed), .types = "v@:@" },
                .{ .sel = "stream:didStopWithError:", .imp = @ptrCast(&over), .types = "v@:@@" },
                .{ .sel = "stream:didOutputSampleBuffer:ofType:", .imp = @ptrCast(&got), .types = "v@:@@q" },
            }));
            msg(void, picker, "addObserver:", .{watcher});
        }
        msg(void, picker, "setActive:", .{true});
        msg(void, picker, "present", .{});
    }
    fn stop() void {
        const kind = objc_getClass("SCContentSharingPicker") orelse return;
        msg(void, msg(id, kind, "sharedPicker", .{}), "setActive:", .{false});
        if (stream == null) return;
        msg(void, stream, "stopCaptureWithCompletionHandler:", .{@as(id, null)});
        msg(void, stream, "release", .{});
        stream = null;
    }
};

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
            @import("sleep.zig").ms(50);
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
    mac.start();
}
pub fn stop() void {
    if (options.testing) {
        pretend.on.store(false, .release);
        if (pretend.thread) |t| t.join();
        pretend.thread = null;
        return;
    }
    mac.stop();
}
