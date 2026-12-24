//! Showing our screen to people in the voice channel, and watching theirs.
const std = @import("std");
const core = @import("core");
const husk = @import("husk");
const app = @import("app.zig");
const kit = @import("kit.zig");
const gpa = std.heap.c_allocator;
const Codec = core.codec.Codec;
const Hash = app.Hash;

/// Bytes a second that each person who watches costs at most.
pub const max_rate = 300_000;

// ---------------------------------------------------------------- showing

var lock: core.sys.Mutex = .{};
/// The newest picture of our screen, when nobody has packed it yet.
var newest: []u32 = &.{};
var newest_w: usize = 0;
var newest_h: usize = 0;
var is_new = false;
var on: std.atomic.Value(bool) = .init(false);
var thread: ?std.Thread = null;
/// What to tell the person, once.
var ended: std.atomic.Value(u8) = .init(0);

pub fn sharing() bool {
    return on.load(.acquire);
}

pub fn start() void {
    if (sharing()) return;
    ended.store(0, .release);
    husk.capture.start(.{ .picture = took, .ended = over });
}

pub fn stop() void {
    husk.capture.stop();
    on.store(false, .release);
    if (thread) |t| t.join();
    thread = null;
    core.screen.share(app.node, false);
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

/// Things that have to happen on the main thread. Called before every drawing.
pub fn settle() void {
    // The first picture arrived, so the person has chosen.
    if (thread == null and on.load(.acquire)) {
        thread = std.Thread.spawn(.{}, work, .{}) catch null;
        core.screen.share(app.node, true);
    }
    const e = ended.swap(0, .acq_rel);
    if (e > 0) {
        stop();
        switch (@as(husk.capture.End, @fromBackingInt(@intCast(e - 1)))) {
            .stopped, .changed_mind => {},
            .failed => app.notice = "Quikk could not show your screen. Check that it may record the screen in your system's privacy settings.",
            .not_here => app.notice = husk.capture.missing,
        }
    }
    if (app.voice == null) {
        if (sharing()) stop();
        if (watching != null) watch(null);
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
    if (!on.swap(true, .acq_rel)) husk.redraw();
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
        const to = core.screen.watchers(app.node);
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
        if (changed > 0 or first) core.screen.show(app.node, @intCast(w), @intCast(h), out.items, first);
        if (!sharpen and !first) {
            if (out.items.len > max_rate / 10) q = @min(110, q + 6) else if (out.items.len < max_rate / 30) q = @max(12, q - 1);
        }
        // Never faster than the rate allows, nor than 20 pictures a second.
        const spent = core.sys.now() - began;
        const due: i64 = @max(50, @as(i64, @intCast(out.items.len * 1000 / max_rate)));
        if (spent < due) core.sys.sleepMs(@intCast(due - spent));
    }
}

// ---------------------------------------------------------------- watching

pub var watching: ?Hash = null;
var eyes: core.sys.Mutex = .{};
var theirs: ?Codec = null;
var picture: []u32 = &.{};
var picture_w: usize = 0;
var picture_h: usize = 0;

pub fn watch(who: ?Hash) void {
    watching = who;
    {
        eyes.lock();
        defer eyes.unlock();
        if (theirs) |*c| c.deinit();
        theirs = null;
        gpa.free(picture);
        picture = &.{};
    }
    core.screen.watch(app.node, who);
}

/// Unpacks a picture somebody sent.
pub fn see(_: Hash, w: u16, h: u16, data: []const u8) void {
    {
        eyes.lock();
        defer eyes.unlock();
        if (theirs == null or theirs.?.w != w or theirs.?.h != h) {
            if (theirs) |*c| c.deinit();
            theirs = null;
            theirs = Codec.init(w, h) catch return;
        }
        const c = &theirs.?;
        c.decode(data) catch return;
        if (picture.len != c.w * c.h) {
            gpa.free(picture);
            picture = gpa.alloc(u32, c.w * c.h) catch {
                picture = &.{};
                return;
            };
        }
        c.read(picture);
        picture_w = c.w;
        picture_h = c.h;
    }
    husk.redraw();
}

/// Draws the screen we watch as large as fits, and says where. Null while there is nothing yet.
pub fn draw(u: *kit.Ui, r: kit.Rect, radius: f32) ?kit.Rect {
    eyes.lock();
    defer eyes.unlock();
    if (picture.len == 0) return null;
    const w: f32 = @floatFromInt(picture_w);
    const h: f32 = @floatFromInt(picture_h);
    const s = @min(r.w / w, r.h / h);
    const box: kit.Rect = .{ .x = r.x + (r.w - w * s) / 2, .y = r.y + (r.h - h * s) / 2, .w = w * s, .h = h * s };
    u.c.picture(picture, picture_w, picture_h, box, radius, 255);
    return box;
}
