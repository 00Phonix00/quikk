//! Showing our screen and camera to people in the voice channel, and watching theirs.
const std = @import("std");
const core = @import("core");
const husk = @import("husk");
const app = @import("app.zig");
const kit = @import("kit.zig");
const sound = @import("sound.zig");
const gpa = std.heap.c_allocator;
const Codec = core.codec.Codec;
const Hash = app.Hash;
const Kind = core.screen.Kind;

/// Bytes a second that each person who watches our screen costs at most.
pub const max_rate = 300_000;
/// The same for the camera, of which there may be many at once.
const max_camera_rate = 60_000;

// ---------------------------------------------------------------- showing

/// Our screen, or our camera.
fn Show(comptime kind: Kind) type {
    return struct {
        const source = if (kind == .screen) husk.capture else husk.camera;
        const rate = if (kind == .screen) max_rate else max_camera_rate;
        /// The shortest time between two pictures.
        const pause = if (kind == .screen) 50 else 66;

        var lock: core.sys.Mutex = .{};
        /// The newest picture, when nobody has packed it yet.
        var newest: []u32 = &.{};
        var newest_w: usize = 0;
        var newest_h: usize = 0;
        var is_new = false;
        var on: std.atomic.Value(bool) = .init(false);
        var thread: ?std.Thread = null;
        /// What to tell the person, once.
        var ended: std.atomic.Value(u8) = .init(0);
        /// Asked for, though there may be no picture yet.
        var wanted = false;

        fn begin() void {
            if (wanted) return;
            wanted = true;
            ended.store(0, .release);
            source.start(.{ .picture = took, .ended = over });
        }
        fn finish() void {
            wanted = false;
            source.stop();
            if (kind == .screen) husk.playback.stop();
            on.store(false, .release);
            if (thread) |t| t.join();
            thread = null;
            core.screen.share(app.node, kind, false);
            lock.lock();
            defer lock.unlock();
            gpa.free(newest);
            newest = &.{};
            is_new = false;
        }
        fn over(why: husk.capture.End) void {
            ended.store(@as(u8, @backingInt(why)) + 1, .release);
            husk.redraw();
        }
        fn check() void {
            // The first picture arrived, so the person has chosen.
            if (wanted and thread == null and on.load(.acquire)) {
                thread = std.Thread.spawn(.{}, work, .{}) catch null;
                core.screen.share(app.node, kind, true);
                if (kind == .screen) husk.playback.start(playing);
            }
            const e = ended.swap(0, .acq_rel);
            if (e == 0) return;
            finish();
            switch (@as(husk.capture.End, @fromBackingInt(@intCast(e - 1)))) {
                .stopped, .changed_mind => {},
                .failed => app.notice = if (kind == .camera) husk.camera.busy else "Quikk could not show your screen. Check that it may record the screen in your system's privacy settings.",
                .not_here => app.notice = source.missing,
            }
        }

        fn took(px: [*]const u32, stride: usize, w: usize, h: usize) void {
            if (w == 0 or h == 0 or w > core.codec.max_side or h > core.codec.max_side) return;
            {
                lock.lock();
                defer lock.unlock();
                if (newest.len != w * h) {
                    gpa.free(newest);
                    newest = gpa.alloc(u32, w * h) catch {
                        newest = &.{};
                        return;
                    };
                }
                for (0..h) |y| @memcpy(newest[y * w ..][0..w], px[y * stride ..][0..w]);
                newest_w = w;
                newest_h = h;
                is_new = true;
            }
            if (!on.swap(true, .acq_rel) or kind == .camera) husk.redraw();
        }

        /// Packs and sends pictures, as many and as good as fit.
        fn work() void {
            var codec: ?Codec = null;
            defer if (codec) |*c| c.deinit();
            var px: []u32 = &.{};
            defer gpa.free(px);
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(gpa);
            var q: u8 = 16;
            var rough = false;
            var whole_at: i64 = 0;
            var moved_at: i64 = 0;
            while (on.load(.acquire)) {
                const began = core.sys.now();
                const to = core.screen.watchers(app.node, kind);
                const whole = to.whole and began - whole_at > 1500;
                const sharpen = rough and began - moved_at > 400;
                // Nobody to send it to, or everybody still busy with the last ones.
                if (to.ready == 0 or !(is_new or whole or sharpen)) {
                    core.sys.sleepMs(if (to.all == 0) 100 else 10);
                    continue;
                }
                const w, const h = blk: {
                    lock.lock();
                    defer lock.unlock();
                    if (newest.len == 0) continue;
                    if (px.len != newest.len) {
                        gpa.free(px);
                        px = gpa.alloc(u32, newest.len) catch return;
                    }
                    @memcpy(px, newest);
                    is_new = false;
                    break :blk .{ newest_w, newest_h };
                };
                var first = whole;
                if (codec == null or codec.?.w != w or codec.?.h != h) {
                    if (codec) |*c| c.deinit();
                    codec = Codec.init(w, h) catch return;
                    first = true;
                }
                out.clearRetainingCapacity();
                codec.?.refine = sharpen;
                const changed = codec.?.encode(px, w, if (sharpen) 5 else q, first, &out) catch return;
                if (sharpen) rough = false else if (changed > 0) {
                    rough = true;
                    moved_at = began;
                }
                if (first) whole_at = began;
                if (changed > 0 or first) core.screen.show(app.node, kind, @intCast(w), @intCast(h), out.items, first);
                if (!sharpen and !first) {
                    if (out.items.len > rate / 10) q = @min(110, q + 6) else if (out.items.len < rate / 30) q = @max(12, q - 1);
                }
                // Never faster than the rate allows, nor than anybody would notice.
                const spent = core.sys.now() - began;
                const due: i64 = @max(pause, @as(i64, @intCast(out.items.len * 1000 / rate)));
                if (spent < due) core.sys.sleepMs(@intCast(due - spent));
            }
        }
    };
}
const Screen = Show(.screen);
const Camera = Show(.camera);

pub fn sharing() bool {
    return Screen.on.load(.acquire);
}
pub const start = Screen.begin;
pub const stop = Screen.finish;
/// Whether the camera is on, or about to be.
pub fn filming() bool {
    return Camera.wanted;
}
pub const film = Camera.begin;
pub const stopFilming = Camera.finish;

var sound_encoder: core.voice.Encoder = .{};
var sound_waiting: [core.voice.chunk]f32 = undefined;
var sound_len: usize = 0;
var silent_for: u32 = 0;
/// What the computer plays goes to those who watch.
fn playing(x: []const f32) void {
    for (x) |v| {
        sound_waiting[sound_len] = v;
        sound_len += 1;
        if (sound_len < sound_waiting.len) continue;
        sound_len = 0;
        var loudest: f32 = 0;
        for (sound_waiting) |y| loudest = @max(loudest, @abs(y));
        silent_for = if (loudest < 0.0005) silent_for +| 1 else 0;
        if (silent_for > 25) continue;
        var out: [core.voice.max_packet]u8 = undefined;
        app.node.speak(.screen, sound_encoder.encode(&sound_waiting, &out));
    }
}

/// Things that have to happen on the main thread. Called before every drawing.
pub fn settle() void {
    Screen.check();
    Camera.check();
    if (app.voice == null) {
        if (Screen.wanted) stop();
        if (Camera.wanted) stopFilming();
        if (watching != null) watch(null);
    }
    // Cameras cost everybody something, so only while we look at them.
    const looking = if (app.voice) |*v| if (app.place) |p| app.settings == null and v.eql(p) else false else false;
    core.screen.watchCameras(app.node, looking);
    eyes.lock();
    defer eyes.unlock();
    var i: usize = 0;
    while (i < faces.items.len) {
        const who = app.model.person(faces.items[i].who);
        if (looking and who.camera) {
            i += 1;
            continue;
        }
        var gone = faces.swapRemove(i);
        gone.view.clear();
    }
}

// ---------------------------------------------------------------- watching

/// What somebody shows, unpacked.
const View = struct {
    codec: ?Codec = null,
    px: []u32 = &.{},
    w: usize = 0,
    h: usize = 0,

    fn clear(v: *View) void {
        if (v.codec) |*c| c.deinit();
        gpa.free(v.px);
        v.* = .{};
    }
    fn take(v: *View, w: u16, h: u16, data: []const u8) !void {
        if (v.codec == null or v.codec.?.w != w or v.codec.?.h != h) {
            if (v.codec) |*c| c.deinit();
            v.codec = null;
            v.codec = try Codec.init(w, h);
        }
        const c = &v.codec.?;
        try c.decode(data);
        if (v.px.len != c.w * c.h) {
            gpa.free(v.px);
            v.px = &.{};
            v.px = try gpa.alloc(u32, c.w * c.h);
        }
        c.read(v.px);
        v.w = c.w;
        v.h = c.h;
    }
};

pub var watching: ?Hash = null;
/// Whether we hear what their computer plays.
pub var quiet = false;
/// Guards what follows.
var eyes: core.sys.Mutex = .{};
var theirs: View = .{};
var faces: std.ArrayList(struct { who: Hash, view: View }) = .empty;

pub fn watch(who: ?Hash) void {
    watching = who;
    setQuiet(false);
    {
        eyes.lock();
        defer eyes.unlock();
        theirs.clear();
    }
    core.screen.watch(app.node, who);
}
pub fn setQuiet(q: bool) void {
    quiet = q;
    if (watching) |who| sound.setGain(sound.ofScreen(who), if (q) 0 else 1);
}

/// Unpacks a picture somebody sent.
pub fn see(from: Hash, kind: Kind, w: u16, h: u16, data: []const u8) void {
    {
        eyes.lock();
        defer eyes.unlock();
        const view = if (kind == .screen) &theirs else for (faces.items) |*f| {
            if (std.mem.eql(u8, &f.who, &from)) break &f.view;
        } else blk: {
            const f = faces.addOne(gpa) catch return;
            f.* = .{ .who = from, .view = .{} };
            break :blk &f.view;
        };
        view.take(w, h, data) catch return;
    }
    husk.redraw();
}

/// Draws the screen we watch as large as fits, and says where. Null while there is nothing yet.
pub fn draw(u: *kit.Ui, r: kit.Rect, radius: f32) ?kit.Rect {
    eyes.lock();
    defer eyes.unlock();
    if (theirs.px.len == 0) return null;
    const w: f32 = @floatFromInt(theirs.w);
    const h: f32 = @floatFromInt(theirs.h);
    const s = @min(r.w / w, r.h / h);
    const box: kit.Rect = .{ .x = r.x + (r.w - w * s) / 2, .y = r.y + (r.h - h * s) / 2, .w = w * s, .h = h * s };
    u.c.picture(theirs.px, theirs.w, theirs.h, box, radius, 255);
    return box;
}

/// Draws the camera of somebody, or ours. False while there is nothing to see.
pub fn face(u: *kit.Ui, who: Hash, r: kit.Rect, radius: f32) bool {
    if (std.mem.eql(u8, &who, &app.model.me)) {
        Camera.lock.lock();
        defer Camera.lock.unlock();
        if (Camera.newest.len == 0) return false;
        u.c.picture(Camera.newest, Camera.newest_w, Camera.newest_h, r, radius, 255);
        return true;
    }
    eyes.lock();
    defer eyes.unlock();
    for (faces.items) |*f| if (std.mem.eql(u8, &f.who, &who) and f.view.px.len > 0) {
        u.c.picture(f.view.px, f.view.w, f.view.h, r, radius, 255);
        return true;
    };
    return false;
}
