//! Pictures from the camera, 16 by 9 and small, since they are shown next to each other.
const std = @import("std");
const builtin = @import("builtin");
const options = @import("options");
const sys = @import("core").sys;
const capture = @import("capture.zig");
const gpa = std.heap.c_allocator;

pub const w = 640;
pub const h = 360;
const pause = 62;
pub const missing = "Quikk finds no camera that it can use.";
pub const busy = "Quikk can't use the camera. Another program may be using it, or your system's privacy settings forbid it.";

var sink: capture.Sink = undefined;
var on: std.atomic.Value(bool) = .init(false);
var thread: ?std.Thread = null;
var last: i64 = 0;
var small: [w * h]u32 = undefined;

/// Call from the main thread.
pub fn start(s: capture.Sink) void {
    stop();
    sink = s;
    last = 0;
    if (!options.testing and builtin.os.tag == .macos) return mac.start();
    on.store(true, .release);
    thread = std.Thread.spawn(.{}, work, .{}) catch return s.ended(.failed);
}
pub fn stop() void {
    if (!options.testing and builtin.os.tag == .macos) mac.stop();
    on.store(false, .release);
    if (thread) |t| t.join();
    thread = null;
}
fn work() void {
    if (options.testing) return pretend();
    (switch (builtin.os.tag) {
        .linux => linux.watch(),
        .windows => windows.watch(),
        else => error.NoCamera,
    }) catch |e| sink.ended(if (e == error.NoCamera) .not_here else .failed);
}
/// Somebody with a hat who nods.
fn pretend() void {
    const px = gpa.alloc(u32, w * h) catch return;
    defer gpa.free(px);
    var t: usize = 0;
    while (on.load(.acquire)) : (t += 1) {
        for (px, 0..) |*p, i| p.* = 0xff30465a + @as(u32, @intCast(i / w / 8));
        const down = if (t / 6 % 2 == 0) @as(usize, 0) else 8;
        for (0..h) |y| for (0..w) |x| {
            const dx = @as(i32, @intCast(x)) - 320;
            const dy = @as(i32, @intCast(y)) - 190 - @as(i32, @intCast(down));
            if (dx * dx + dy * dy < 80 * 80) px[y * w + x] = 0xffd9a679;
            if (dy < -45 and dy > -105 and @abs(dx) < 90) px[y * w + x] = 0xff7a2e3a;
        };
        sink.picture(px.ptr, w, w, h);
        sys.sleepMs(pause);
    }
}

/// Whether it is time for another picture.
fn due() bool {
    return sys.now() - last >= pause;
}
/// Takes the middle of a picture, as much as has the right shape, and shrinks it.
fn hand(px: [*]align(1) const u32, stride: usize, pw: usize, ph: usize) void {
    if (pw < 16 or ph < 9) return;
    last = sys.now();
    cropped(px, stride, pw, ph, &small);
    sink.picture(&small, w, w, h);
}
fn cropped(px: [*]align(1) const u32, stride: usize, pw: usize, ph: usize, out: *[w * h]u32) void {
    const cw = @min(pw, ph * 16 / 9);
    const ch = @min(ph, pw * 9 / 16);
    const left = (pw - cw) / 2;
    const top = (ph - ch) / 2;
    for (0..h) |y| {
        const y0 = top + y * ch / h;
        const y1 = @max(y0 + 1, top + (y + 1) * ch / h);
        for (out[y * w ..][0..w], 0..) |*o, x| {
            const x0 = left + x * cw / w;
            const x1 = @max(x0 + 1, left + (x + 1) * cw / w);
            var sum: [3]u32 = @splat(0);
            for (y0..y1) |yy| for (px[yy * stride + x0 .. yy * stride + x1]) |v| for (&sum, [_]u5{ 16, 8, 0 }) |*s, shift| {
                s.* += v >> shift & 255;
            };
            const n: u32 = @intCast((x1 - x0) * (y1 - y0));
            o.* = 0xff000000 | sum[0] / n << 16 | sum[1] / n << 8 | sum[2] / n;
        }
    }
}

/// Two points for every four bytes, the way most cameras speak.
fn fromYuyv(in: []const u8, stride: usize, pw: usize, ph: usize, out: []u32) void {
    for (0..ph) |y| {
        const line = in[y * stride ..][0 .. pw * 2];
        for (out[y * pw ..][0..pw], 0..) |*o, x| {
            const at = x / 2 * 4;
            const l = (@as(i32, line[x * 2]) - 16) * 298;
            const u = @as(i32, line[at + 1]) - 128;
            const v = @as(i32, line[at + 3]) - 128;
            const one = struct {
                fn one(x_: i32) u32 {
                    return @intCast(std.math.clamp((x_ + 128) >> 8, 0, 255));
                }
            }.one;
            o.* = 0xff000000 | one(l + 409 * v) << 16 | one(l - 100 * u - 208 * v) << 8 | one(l + 516 * u);
        }
    }
}

/// Straight from the kernel, which every ordinary camera works with.
const linux = struct {
    const c = std.c;
    const Capability = extern struct { driver: [16]u8, card: [32]u8, bus: [32]u8, version: u32, all: u32, own: u32, reserved: [3]u32 };
    const Format = extern struct { kind: u32 = 1, w: u32 align(8), h: u32, four: u32, field: u32 = 1, stride: u32 = 0, size: u32 = 0, room: [176]u8 = @splat(0) };
    const Request = extern struct { count: u32, kind: u32 = 1, memory: u32 = 1, more: [2]u32 = @splat(0) };
    const Buffer = extern struct { index: u32 = 0, kind: u32 = 1, used: u32 = 0, flags: u32 = 0, field: u32 = 0, time: [2]i64 = @splat(0), code: [4]u32 = @splat(0), sequence: u32 = 0, memory: u32 = 1, offset: u64 = 0, len: u32 = 0, more: [2]u32 = @splat(0) };
    comptime {
        std.debug.assert(@sizeOf(Capability) == 104 and @sizeOf(Format) == 208 and @sizeOf(Request) == 20 and @sizeOf(Buffer) == 88);
    }
    const yuyv = 0x56595559;
    const mjpg = 0x47504a4d;

    fn tell(fd: c_int, way: u32, number: u32, x: anytype) bool {
        const size: u32 = @sizeOf(@typeInfo(@TypeOf(x)).pointer.child);
        while (true) {
            const r = c.ioctl(fd, @bitCast(way << 30 | size << 16 | 'V' << 8 | number), x);
            if (r >= 0) return true;
            if (c.errno(r) != .INTR) return false;
        }
    }
    const read = 2;
    const write = 1;

    fn watch() !void {
        var refused = false;
        for (0..16) |i| {
            var name: [32]u8 = undefined;
            const path = std.fmt.bufPrintSentinel(&name, "/dev/video{d}", .{i}, 0) catch unreachable;
            const fd = c.open(path, .{ .ACCMODE = .RDWR, .NONBLOCK = true, .CLOEXEC = true });
            if (fd < 0) {
                if (c.errno(fd) != .NOENT) refused = true;
                continue;
            }
            defer _ = c.close(fd);
            var what: Capability = undefined;
            // One that gives pictures, by way of memory it shares.
            if (!tell(fd, read, 0, &what) or what.own & 1 == 0 or what.own & 0x04000000 == 0) continue;
            for ([_]u32{ yuyv, mjpg }) |four| {
                var f: Format = .{ .w = w, .h = h, .four = four };
                if (!tell(fd, read | write, 5, &f)) {
                    refused = true;
                    continue;
                }
                if (f.four != four or f.w == 0 or f.h == 0 or f.w > 4096 or f.h > 4096) continue;
                return from(fd, f);
            }
        }
        return if (refused) error.Busy else error.NoCamera;
    }
    fn from(fd: c_int, f: Format) !void {
        var r: Request = .{ .count = 4 };
        if (!tell(fd, read | write, 8, &r) or r.count < 2) return error.Busy;
        var seen: [8][]align(std.heap.page_size_min) u8 = undefined;
        var n: usize = 0;
        defer for (seen[0..n]) |s| {
            _ = c.munmap(s.ptr, s.len);
        };
        for (0..@min(seen.len, r.count)) |i| {
            var b: Buffer = .{ .index = @intCast(i) };
            if (!tell(fd, read | write, 9, &b)) return error.Busy;
            const at = c.mmap(null, b.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, @intCast(b.offset & 0xffffffff));
            if (at == c.MAP_FAILED) return error.Busy;
            seen[i] = @as([*]align(std.heap.page_size_min) u8, @ptrCast(@alignCast(at)))[0..b.len];
            n += 1;
            if (!tell(fd, read | write, 15, &b)) return error.Busy;
        }
        const kind: c_int = 1;
        if (!tell(fd, write, 18, &kind)) return error.Busy;
        defer _ = tell(fd, write, 19, &kind);
        const px = try gpa.alloc(u32, @as(usize, f.w) * f.h);
        defer gpa.free(px);
        const stride = @max(f.stride, f.w * 2);
        var heard = sys.now();
        while (on.load(.acquire)) {
            var p = [_]c.pollfd{.{ .fd = fd, .events = 1, .revents = 0 }};
            // It may have been unplugged.
            if (sys.now() - heard > 5000) return error.Busy;
            if (c.poll(&p, 1, 200) <= 0) continue;
            var b: Buffer = .{};
            if (!tell(fd, read | write, 17, &b)) {
                if (p[0].revents & 0x18 != 0) return error.Busy;
                sys.sleepMs(10);
                continue;
            }
            heard = sys.now();
            defer _ = tell(fd, read | write, 15, &b);
            // Damaged ones say so.
            if (b.index >= n or b.flags & 0x40 != 0 or !due()) continue;
            const data = seen[b.index][0..@min(b.used, seen[b.index].len)];
            if (f.four == yuyv) {
                if (data.len < stride * (f.h - 1) + f.w * 2) continue;
                fromYuyv(data, stride, f.w, f.h, px);
                hand(px.ptr, f.w, f.w, f.h);
            } else if (@import("linux.zig").unpack(data, 4096)) |i| {
                defer i.deinit();
                hand(i.px.ptr, i.w, i.w, i.h);
            }
        }
    }
};

/// Through Media Foundation, which also turns every format into the one we want.
const windows = struct {
    const com = @import("com.zig");
    const Object = com.Object;
    const Guid = com.Guid;
    extern "kernel32" fn LoadLibraryW(name: [*:0]const u16) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(lib: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
    extern "ole32" fn CoTaskMemFree(p: ?*anyopaque) callconv(.winapi) void;
    const L = std.unicode.utf8ToUtf16LeStringLiteral;
    const source_type = com.guid("c60ac5fe-252a-478f-a0ef-bc8fa5f7cad3");
    const cameras = com.guid("8ac3587a-4ae7-42d8-99e0-0a6013eef90f");
    const media_source = com.guid("279a808d-aec7-40c8-9c6b-a6b492c78a66");
    const processing = com.guid("fb394f3d-ccf1-42ee-bbb3-f9b845d5681d");
    const major = com.guid("48eba18e-f8c9-4687-bf11-0a74c9f96a8f");
    const minor = com.guid("f7e34c9a-42e8-4714-b74b-cb29d72c35e5");
    const video = com.guid("73646976-0000-0010-8000-00aa00389b71");
    const rgb32 = com.guid("00000016-0000-0010-8000-00aa00389b71");
    const frame_size = com.guid("1652c33d-d6b2-4012-b834-72030849a37d");
    const default_stride = com.guid("644b4e48-1e02-4516-b0eb-c01ca9d49ac6");
    const first = 0xfffffffc;

    fn get(comptime F: type, lib: [*:0]const u16, name: [*:0]const u8) !F {
        const l = LoadLibraryW(lib) orelse return error.NoCamera;
        return @ptrCast(@alignCast(GetProcAddress(l, name) orelse return error.NoCamera));
    }
    fn attributes(n: u32) !Object {
        var out: ?Object = null;
        try com.check((try get(*const fn (*?Object, u32) callconv(.winapi) i32, L("mfplat.dll"), "MFCreateAttributes"))(&out, n));
        return out orelse error.Busy;
    }
    fn setGuid(o: Object, key: Guid, v: Guid) !void {
        try com.check(com.method(o, 24, *const fn (Object, *const Guid, *const Guid) callconv(.winapi) i32)(o, &key, &v));
    }

    fn watch() !void {
        com.begin();
        try com.check((try get(*const fn (u32, u32) callconv(.winapi) i32, L("mfplat.dll"), "MFStartup"))(0x00020070, 0));
        const list = try attributes(1);
        defer com.release(list);
        try setGuid(list, source_type, cameras);
        var all: ?[*]Object = null;
        var n: u32 = 0;
        try com.check((try get(*const fn (Object, *?[*]Object, *u32) callconv(.winapi) i32, L("mf.dll"), "MFEnumDeviceSources"))(list, &all, &n));
        const found = (all orelse return error.NoCamera)[0..n];
        defer CoTaskMemFree(@ptrCast(all));
        defer for (found) |x| com.release(x);
        if (n == 0) return error.NoCamera;
        var source_: ?Object = null;
        for (found) |x| {
            if (com.method(x, 33, *const fn (Object, *const Guid, *?Object) callconv(.winapi) i32)(x, &media_source, &source_) >= 0 and source_ != null) break;
        }
        const source = source_ orelse return error.Busy;
        defer com.release(source);
        // Or its light would stay on.
        defer _ = com.method(source, 12, *const fn (Object) callconv(.winapi) i32)(source);
        const how = try attributes(1);
        defer com.release(how);
        try com.check(com.method(how, 21, *const fn (Object, *const Guid, u32) callconv(.winapi) i32)(how, &processing, 1));
        var reader_: ?Object = null;
        try com.check((try get(*const fn (Object, ?Object, *?Object) callconv(.winapi) i32, L("mfreadwrite.dll"), "MFCreateSourceReaderFromMediaSource"))(source, how, &reader_));
        const reader = reader_ orelse return error.Busy;
        defer com.release(reader);
        try choose(reader);

        const want = try attributesOfType();
        defer com.release(want);
        try setGuid(want, major, video);
        try setGuid(want, minor, rgb32);
        try com.check(com.method(reader, 7, *const fn (Object, u32, ?*u32, Object) callconv(.winapi) i32)(reader, first, null, want));
        var now_: ?Object = null;
        try com.check(com.method(reader, 6, *const fn (Object, u32, *?Object) callconv(.winapi) i32)(reader, first, &now_));
        const now = now_ orelse return error.Busy;
        defer com.release(now);
        const pw, const ph = sizeOf(now) orelse return error.Busy;
        // These begin with the lowest line, unless it says something else.
        var stride: u32 = @bitCast(-@as(i32, @intCast(pw * 4)));
        _ = com.method(now, 7, *const fn (Object, *const Guid, *u32) callconv(.winapi) i32)(now, &default_stride, &stride);
        const upside_down = @as(i32, @bitCast(stride)) < 0;
        const turned = try gpa.alloc(u32, @as(usize, pw) * ph);
        defer gpa.free(turned);
        while (on.load(.acquire)) {
            var flags: u32 = 0;
            var sample_: ?Object = null;
            try com.check(com.method(reader, 9, *const fn (Object, u32, u32, ?*u32, *u32, ?*i64, *?Object) callconv(.winapi) i32)(reader, first, 0, null, &flags, null, &sample_));
            // An error, or the end.
            if (flags & 3 != 0) return error.Busy;
            const sample = sample_ orelse continue;
            defer com.release(sample);
            if (!due()) continue;
            var buffer_: ?Object = null;
            if (com.method(sample, 41, *const fn (Object, *?Object) callconv(.winapi) i32)(sample, &buffer_) < 0) continue;
            const buffer = buffer_ orelse continue;
            defer com.release(buffer);
            var data: ?[*]align(1) const u32 = null;
            var len: u32 = 0;
            if (com.method(buffer, 3, *const fn (Object, *?[*]align(1) const u32, ?*u32, *u32) callconv(.winapi) i32)(buffer, &data, null, &len) < 0) continue;
            defer _ = com.method(buffer, 4, *const fn (Object) callconv(.winapi) i32)(buffer);
            const px = data orelse continue;
            if (len / 4 < turned.len) continue;
            if (upside_down) {
                for (0..ph) |y| @memcpy(turned[y * pw ..][0..pw], px[(ph - 1 - y) * pw ..][0..pw]);
                hand(turned.ptr, pw, pw, ph);
            } else hand(px, pw, pw, ph);
        }
    }
    fn attributesOfType() !Object {
        var out: ?Object = null;
        try com.check((try get(*const fn (*?Object) callconv(.winapi) i32, L("mfplat.dll"), "MFCreateMediaType"))(&out));
        return out orelse error.Busy;
    }
    fn sizeOf(t: Object) ?[2]u32 {
        var both: u64 = 0;
        if (com.method(t, 8, *const fn (Object, *const Guid, *u64) callconv(.winapi) i32)(t, &frame_size, &both) < 0) return null;
        const pw: u32 = @truncate(both >> 32);
        const ph: u32 = @truncate(both);
        return if (pw == 0 or ph == 0 or pw > 8192 or ph > 8192) null else .{ pw, ph };
    }
    /// The smallest size that is large enough, so nothing has to be unpacked in vain.
    fn choose(reader: Object) !void {
        var best: ?Object = null;
        defer if (best) |b| com.release(b);
        var least: u64 = std.math.maxInt(u64);
        for (0..200) |i| {
            var t_: ?Object = null;
            if (com.method(reader, 5, *const fn (Object, u32, u32, *?Object) callconv(.winapi) i32)(reader, first, @intCast(i), &t_) < 0) break;
            const t = t_ orelse break;
            const s = sizeOf(t) orelse .{ 0, 0 };
            const area = @as(u64, s[0]) * s[1];
            if (s[0] >= w and s[1] >= h and area < least) {
                if (best) |b| com.release(b);
                best = t;
                least = area;
            } else com.release(t);
        }
        if (best) |b| _ = com.method(reader, 7, *const fn (Object, u32, ?*u32, Object) callconv(.winapi) i32)(reader, first, null, b);
    }
};

const mac = struct {
    const objc = @import("objc.zig");
    const id = objc.id;
    const msg = objc.msg;
    const str = objc.str;
    extern "c" fn dispatch_queue_create(name: [*:0]const u8, attr: id) id;
    extern "c" fn dispatch_async_f(queue: id, context: ?*anyopaque, f: *const fn (?*anyopaque) callconv(.c) void) void;
    extern "c" fn CMSampleBufferGetImageBuffer(b: id) id;
    extern "c" fn CVPixelBufferLockBaseAddress(b: id, flags: u64) i32;
    extern "c" fn CVPixelBufferUnlockBaseAddress(b: id, flags: u64) i32;
    extern "c" fn CVPixelBufferGetBaseAddress(b: id) ?[*]const u8;
    extern "c" fn CVPixelBufferGetBytesPerRow(b: id) usize;
    extern "c" fn CVPixelBufferGetWidth(b: id) usize;
    extern "c" fn CVPixelBufferGetHeight(b: id) usize;
    var session: id = null;
    var eye: id = null;
    var queue: id = null;

    fn start() void {
        const pool = objc.objc_autoreleasePoolPush();
        defer objc.objc_autoreleasePoolPop(pool);
        const kind = objc.class("AVCaptureDevice");
        const device = msg(id, kind, "defaultDeviceWithMediaType:", .{str("vide")});
        if (device == null) return sink.ended(.not_here);
        // Asks the person the first time. Until they answer, pictures are black.
        const status = msg(isize, kind, "authorizationStatusForMediaType:", .{str("vide")});
        const input = msg(id, objc.class("AVCaptureDeviceInput"), "deviceInputWithDevice:error:", .{ device, @as(id, null) });
        if (input == null or status == 1 or status == 2) return sink.ended(.failed);
        if (eye == null) eye = objc.new(objc.subclass("HuskEye", "NSObject", null, &.{
            .{ .sel = "captureOutput:didOutputSampleBuffer:fromConnection:", .imp = @ptrCast(&got), .types = "v@:@@@" },
        }));
        if (queue == null) queue = dispatch_queue_create("app.quikk.camera", null);
        const s = objc.new("AVCaptureSession");
        const output = objc.new("AVCaptureVideoDataOutput");
        defer msg(void, output, "release", .{});
        const small_ = str("AVCaptureSessionPreset640x480");
        if (msg(bool, s, "canSetSessionPreset:", .{small_})) msg(void, s, "setSessionPreset:", .{small_});
        msg(void, output, "setVideoSettings:", .{msg(id, objc.class("NSDictionary"), "dictionaryWithObject:forKey:", .{ msg(id, objc.class("NSNumber"), "numberWithUnsignedInt:", .{@as(c_uint, 0x42475241)}), str("PixelFormatType") })});
        msg(void, output, "setSampleBufferDelegate:queue:", .{ eye, queue });
        if (!msg(bool, s, "canAddInput:", .{input}) or !msg(bool, s, "canAddOutput:", .{output})) {
            msg(void, s, "release", .{});
            return sink.ended(.failed);
        }
        msg(void, s, "addInput:", .{input});
        msg(void, s, "addOutput:", .{output});
        on.store(true, .release);
        session = s;
        // Takes a while.
        dispatch_async_f(queue, msg(id, s, "retain", .{}), begin);
    }
    fn begin(s: ?*anyopaque) callconv(.c) void {
        if (on.load(.acquire)) msg(void, s, "startRunning", .{});
        msg(void, s, "release", .{});
    }
    fn end(s: ?*anyopaque) callconv(.c) void {
        msg(void, s, "stopRunning", .{});
        msg(void, s, "release", .{});
    }
    fn stop() void {
        const s = session orelse return;
        on.store(false, .release);
        session = null;
        dispatch_async_f(queue, s, end);
    }
    fn got(_: id, _: objc.SEL, _: id, sample: id, _: id) callconv(.c) void {
        if (!on.load(.acquire) or !due()) return;
        const b = CMSampleBufferGetImageBuffer(sample);
        if (b == null or CVPixelBufferLockBaseAddress(b, 1) != 0) return;
        defer _ = CVPixelBufferUnlockBaseAddress(b, 1);
        const px = CVPixelBufferGetBaseAddress(b) orelse return;
        hand(@ptrCast(px), CVPixelBufferGetBytesPerRow(b) / 4, CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(b));
    }
};

test "colours of a camera" {
    // White, black, and the red, green and blue of a television.
    const cases = [_]struct { [4]u8, u32 }{ .{ .{ 235, 128, 235, 128 }, 0xffffff }, .{ .{ 16, 128, 16, 128 }, 0 }, .{ .{ 82, 90, 82, 240 }, 0xff0000 }, .{ .{ 145, 54, 145, 34 }, 0x00ff00 }, .{ .{ 41, 240, 41, 110 }, 0x0000ff } };
    for (cases) |x| {
        var out: [2]u32 = undefined;
        fromYuyv(&x[0], 4, 2, 1, &out);
        for ([_]u5{ 0, 8, 16 }) |s| try std.testing.expect(@abs(@as(i32, @intCast(out[1] >> s & 255)) - @as(i32, @intCast(x[1] >> s & 255))) < 4);
    }
}
test "a square picture loses its top and bottom" {
    const px = try gpa.alloc(u32, 720 * 720);
    defer gpa.free(px);
    for (px, 0..) |*p, i| p.* = if (i / 720 < 150 or i / 720 >= 570) 0xffff0000 else 0xff00ff00;
    const out = try gpa.create([w * h]u32);
    defer gpa.destroy(out);
    cropped(px.ptr, 720, 720, 720, out);
    for (out) |p| try std.testing.expectEqual(0xff00ff00, p);
}
