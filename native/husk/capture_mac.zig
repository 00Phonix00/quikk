//! Pictures of the screen on macOS. ScreenCaptureKit asks the person what to show.
const std = @import("std");
const capture = @import("capture.zig");
const objc = @import("objc.zig");
const id = objc.id;
const msg = objc.msg;

pub const missing = "Sharing your screen needs macOS 14 or newer.";
var sink: capture.Sink = undefined;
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
    if (kind == 1) return sound(sample);
    if (kind != 0) return;
    const b = CMSampleBufferGetImageBuffer(sample);
    if (b == null or CVPixelBufferLockBaseAddress(b, 1) != 0) return;
    defer _ = CVPixelBufferUnlockBaseAddress(b, 1);
    const px = CVPixelBufferGetBaseAddress(b) orelse return;
    sink.picture(@ptrCast(@alignCast(px)), CVPixelBufferGetBytesPerRow(b) / 4, CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(b));
}

const Block = opaque {};
extern "c" fn CMSampleBufferGetDataBuffer(b: id) ?*Block;
extern "c" fn CMBlockBufferCopyDataBytes(b: *Block, at: usize, len: usize, to: *anyopaque) i32;
extern "c" fn CMBlockBufferGetDataLength(b: *Block) usize;
/// What the computer plays, as single numbers one after the other.
fn sound(sample: id) void {
    const heard = @import("playback.zig").heard orelse return;
    const b = CMSampleBufferGetDataBuffer(sample) orelse return;
    const all = CMBlockBufferGetDataLength(b) / 4;
    var at: usize = 0;
    while (at < all) {
        var x: [960]f32 = undefined;
        const n = @min(x.len, all - at);
        if (CMBlockBufferCopyDataBytes(b, at * 4, n * 4, &x) != 0) return;
        heard(x[0..n]);
        at += n;
    }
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
    const fit = @min(1, capture.max_w / @max(1, r.w * s), capture.max_h / @max(1, r.h * s));
    msg(void, config, "setWidth:", .{@as(usize, @intFromFloat(@max(16, r.w * s * fit)))});
    msg(void, config, "setHeight:", .{@as(usize, @intFromFloat(@max(16, r.h * s * fit)))});
    msg(void, config, "setPixelFormat:", .{@as(u32, 0x42475241)});
    msg(void, config, "setMinimumFrameInterval:", .{Time{ .value = 1, .scale = 20 }});
    // Without what we play ourselves, or everybody would hear themselves come back.
    msg(void, config, "setCapturesAudio:", .{true});
    msg(void, config, "setExcludesCurrentProcessAudio:", .{true});
    msg(void, config, "setSampleRate:", .{@as(isize, 48_000)});
    msg(void, config, "setChannelCount:", .{@as(isize, 1)});
    // The person picked something else while sharing.
    if (stream != null) {
        msg(void, stream, "updateContentFilter:completionHandler:", .{ filter, @as(id, null) });
        msg(void, stream, "updateConfiguration:completionHandler:", .{ config, @as(id, null) });
        return;
    }
    if (queue == null) queue = dispatch_queue_create("app.quikk.screen", null);
    stream = msg(id, msg(id, objc.class("SCStream"), "alloc", .{}), "initWithFilter:configuration:delegate:", .{ filter, config, watcher });
    if (stream == null or !msg(bool, stream, "addStreamOutput:type:sampleHandlerQueue:error:", .{ watcher, @as(isize, 0), queue, @as(id, null) })) return sink.ended(.failed);
    _ = msg(bool, stream, "addStreamOutput:type:sampleHandlerQueue:error:", .{ watcher, @as(isize, 1), queue, @as(id, null) });
    msg(void, stream, "startCaptureWithCompletionHandler:", .{@as(id, null)});
}

pub fn start(s: capture.Sink) void {
    sink = s;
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
pub fn stop() void {
    const kind = objc_getClass("SCContentSharingPicker") orelse return;
    msg(void, msg(id, kind, "sharedPicker", .{}), "setActive:", .{false});
    if (stream == null) return;
    msg(void, stream, "stopCaptureWithCompletionHandler:", .{@as(id, null)});
    msg(void, stream, "release", .{});
    stream = null;
}
