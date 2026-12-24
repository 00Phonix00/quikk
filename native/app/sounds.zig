//! The short sounds Quikk makes, and when. Every one is a recording of a real marimba,
//! playing G and C. They come from VSCO 2 Community Edition, which is in the public domain.
const std = @import("std");
const husk = @import("husk");
const core = @import("core");
const app = @import("app.zig");
const models = @import("model.zig");
const markdown = @import("markdown.zig");
const gpa = std.heap.c_allocator;
const Hash = models.Hash;

pub const Kind = enum { message, mention, join, leave, mute, unmute, share, unshare };
const files = blk: {
    var out: [@typeInfo(Kind).@"enum".field_names.len][]const u8 = undefined;
    for (@typeInfo(Kind).@"enum".field_names, 0..) |n, i| out[i] = @embedFile("sounds/" ++ n ++ ".wav");
    break :blk out;
};

pub const Volume = enum { off, quiet, normal, loud };
pub var volume: Volume = .normal;

/// What the system shows about new messages while Quikk is not in front.
pub const Notices = enum { off, names, all };
pub var notices: Notices = .all;

pub fn play(kind: Kind) void {
    const v: f32 = switch (volume) {
        .off => return,
        .quiet => 0.4,
        .normal => 0.75,
        .loud => 1,
    };
    husk.play(@tagName(kind), files[@backingInt(kind)], v);
}

// ---------------------------------------------------------------- voice

/// Who was in our voice channel when we last looked.
var room: ?app.Place = null;
var around: std.ArrayList(Hash) = .empty;
var showing: std.ArrayList(Hash) = .empty;

fn has(list: []const Hash, who: Hash) bool {
    for (list) |x| if (models.same(x, who)) return true;
    return false;
}

/// Compares who is in our voice channel with before. One sound at a time is enough.
pub fn settle() void {
    const now = app.voice;
    const stayed = if (now) |*a| (if (room) |b| a.eql(b) else false) else room == null;
    const people = if (now) |p| app.inVoice(p) else &.{};
    var kind: ?Kind = null;
    if (!stayed) kind = if (now != null) .join else .leave else if (now != null) {
        for (people) |p| {
            const here = has(around.items, p.id);
            if (!here) kind = .join;
            if (here and p.sharing != has(showing.items, p.id)) kind = if (p.sharing) .share else .unshare;
        }
        if (kind == null) for (around.items) |x| {
            const here = for (people) |p| {
                if (models.same(p.id, x)) break true;
            } else false;
            if (!here) kind = .leave;
        };
    }
    room = now;
    around.clearRetainingCapacity();
    showing.clearRetainingCapacity();
    for (people) |p| {
        around.append(gpa, p.id) catch {};
        if (p.sharing) showing.append(gpa, p.id) catch {};
    }
    if (kind) |k| play(k);
}

// ---------------------------------------------------------------- messages

/// When the newest message we know of in each conversation was written.
var newest: std.StringHashMapUnmanaged(i64) = .empty;
var last_played: i64 = 0;

/// Looks for messages that just came in. What was written long ago arrives in silence.
pub fn listen() void {
    var kind: ?Kind = null;
    about = null;
    for (app.model.spaces.items) |s| {
        if (s.peer) |p| look(.direct(p), &kind) else if (!s.outside) for (s.categories.items) |c| for (c.channels.items) |ch| look(.channel(s.id, ch.id), &kind);
    }
    const k = kind orelse return;
    const now = core.sys.now();
    // A lively conversation should not ring all the time.
    if (now - last_played < 1500 or app.me().presence == .busy) return;
    last_played = now;
    play(k);
    if (about) |x| tell(x);
}

/// The message to tell about. Mentions come before others.
var about: ?struct { place: app.Place, m: *models.Message } = null;
fn tell(x: @TypeOf(about.?)) void {
    if (notices == .off or husk.focused()) return;
    const a = app.arena();
    const who = app.model.person(x.m.author).name;
    const where = if (x.place.peer != null) "" else if (app.model.space(x.place.space)) |s| if (s.channel(x.place.name())) |c| std.fmt.allocPrint(a, " in #{s}", .{c.name}) catch "" else "" else "";
    const title = std.fmt.allocPrint(a, "{s}{s}", .{ who, where }) catch return;
    const words = if (notices == .all) @import("chat.zig").summary(x.m) else "New message";
    var n = @min(words.len, 200);
    while (n > 0 and n < words.len and words[n] & 0xc0 == 0x80) n -= 1;
    husk.notify(title, words[0..n]);
}

fn look(p: app.Place, kind: *?Kind) void {
    const list = app.messagesOf(p);
    if (list.len == 0) return;
    const m = list[list.len - 1];
    const key = p.key();
    const got = newest.getOrPut(gpa, key) catch return;
    if (!got.found_existing) {
        got.key_ptr.* = gpa.dupe(u8, key) catch {
            newest.removeByPtr(got.key_ptr);
            return;
        };
        got.value_ptr.* = 0;
    }
    if (m.at <= got.value_ptr.*) return;
    got.value_ptr.* = m.at;
    if (models.same(m.author, app.model.me) or models.blocked.contains(m.author) or core.sys.now() - m.at > 60_000) return;
    const reading = husk.focused() and app.settings == null and if (app.place) |*x| x.eql(p) else false;
    if (reading) return;
    const mention = p.peer == null and markdown.mentions(m.text, app.myHandle());
    if (!mention and kind.* != null) return;
    if (mention) kind.* = .mention else kind.* = .message;
    about = .{ .place = p, .m = m };
}
