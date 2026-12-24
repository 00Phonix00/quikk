//! Showing a screen or a camera to people in the same voice channel. Pictures go only to those
//! who ask to watch, over the same encrypted links as everything else, and wait behind everything
//! else, so a call stays clear however much there is to show.
const std = @import("std");
const sys = @import("sys.zig");
const nodes = @import("node.zig");
const Node = nodes.Node;
const Peer = nodes.Peer;
const gpa = sys.gpa;
const Hash = [32]u8;

pub const mark = 3;
pub const Kind = enum { screen, camera };
/// What we show one person and they show us, once for each kind.
pub const View = struct {
    /// They show something, and whether we asked to see it.
    sharing: bool = false,
    watched: bool = false,
    /// What came of a picture so far.
    picture: std.ArrayList(u8) = .empty,
    /// They see ours, whether they skipped a picture, and how many are on their way.
    watching: bool = false,
    missed: bool = false,
    unseen: u32 = 0,
};
/// Small, so that sound never waits long for one of them.
const piece = 8000;
const max_picture = 4 << 20;
/// Somebody with this many pictures still on the way, or this many bytes not even sent, skips
/// some. It also keeps lines from filling up, which would hold up the sound on them.
const max_unseen = 4;
const max_behind = 96 << 10;

/// Called with a whole packed picture, on the thread of that person's link.
pub const See = *const fn (from: Hash, kind: Kind, w: u16, h: u16, data: []const u8) void;

pub const Watchers = struct {
    /// How many get the next picture.
    ready: usize = 0,
    /// How many want to watch.
    all: usize = 0,
    /// Somebody missed one or just arrived, so the next has to stand by itself.
    whole: bool = false,
};

fn together(n: *const Node, p: *const Peer) bool {
    const v = n.voice orelse return false;
    return p.ready and !p.network and p.voice != null and p.voice.?.eql(v) and p.shares(v.space);
}

fn behind(p: *Peer, v: *const View) bool {
    return v.unseen >= max_unseen or p.link.slowBacklog() > max_behind;
}

/// Tells everybody whether there is something to watch.
pub fn share(n: *Node, kind: Kind, on: bool) void {
    const k = @backingInt(kind);
    n.lock.lock();
    defer n.lock.unlock();
    if (n.sharing[k] == on) return;
    n.sharing[k] = on;
    for (n.peers.items) |p| {
        if (!on) p.views[k].watching = false;
        if (p.ready and !p.network) n.sendVoice(p);
    }
    n.emitState();
}

/// Asks somebody for pictures of their screen, and everybody else for none.
pub fn watch(n: *Node, who: ?Hash) void {
    n.lock.lock();
    defer n.lock.unlock();
    n.watched = who;
    for (n.peers.items) |p| if (p.ready and !p.network) ask(n, p);
}
/// Whether to see the cameras of everybody in the channel.
pub fn watchCameras(n: *Node, on: bool) void {
    n.lock.lock();
    defer n.lock.unlock();
    if (n.cameras == on) return;
    n.cameras = on;
    for (n.peers.items) |p| if (p.ready and !p.network) ask(n, p);
}
/// Brings one link in line with whom we want to watch.
pub fn ask(n: *Node, p: *Peer) void {
    const here = together(n, p);
    const want = [2]bool{
        here and p.views[0].sharing and n.watched != null and std.mem.eql(u8, &n.watched.?, &p.id()),
        here and p.views[1].sharing and n.cameras,
    };
    if (want[0] == p.views[0].watched and want[1] == p.views[1].watched) return;
    for (&p.views, want) |*v, w| {
        if (v.watched != w) v.picture.clearAndFree(gpa);
        v.watched = w;
    }
    // Versions before cameras only know the first of these.
    Node.send(p, .{ .t = "watch", .screen = want[0], .camera = want[1], .sound = want[0] });
}
/// They say what they want to see.
pub fn asked(n: *Node, p: *Peer, w: nodes.Wire) void {
    for (&p.views, [2]bool{ w.screen, w.camera }, n.sharing) |*v, want, on| {
        const now = want and on;
        // A first picture has to stand by itself.
        if (now and !v.watching) {
            v.missed = true;
            v.unseen = 0;
        }
        v.watching = now;
    }
    p.hears = w.sound;
}

pub fn watchers(n: *Node, kind: Kind) Watchers {
    const k = @backingInt(kind);
    n.lock.lock();
    defer n.lock.unlock();
    var out: Watchers = .{};
    if (!n.sharing[k]) return out;
    for (n.peers.items) |p| {
        const v = &p.views[k];
        if (!v.watching or !together(n, p)) continue;
        out.all += 1;
        if (behind(p, v)) {
            v.missed = true;
            continue;
        }
        out.ready += 1;
        if (v.missed) out.whole = true;
    }
    return out;
}

/// Sends a packed picture to everybody who watches and keeps up.
pub fn show(n: *Node, kind: Kind, w: u16, h: u16, data: []const u8, whole: bool) void {
    const k = @backingInt(kind);
    n.lock.lock();
    defer n.lock.unlock();
    if (!n.sharing[k] or data.len == 0) return;
    for (n.peers.items) |p| {
        const v = &p.views[k];
        if (!v.watching or !together(n, p)) continue;
        if (behind(p, v) or (v.missed and !whole)) {
            v.missed = true;
            continue;
        }
        v.missed = false;
        v.unseen += 1;
        var out: [6 + piece]u8 = undefined;
        out[0] = mark;
        std.mem.writeInt(u16, out[2..4], w, .little);
        std.mem.writeInt(u16, out[4..6], h, .little);
        var at: usize = 0;
        while (at < data.len) {
            const len = @min(piece, data.len - at);
            out[1] = @as(u8, @intFromBool(at == 0)) | @as(u8, @intFromBool(at + len == data.len)) << 1 | @as(u8, k) << 2;
            @memcpy(out[6..][0..len], data[at..][0..len]);
            p.link.sendSlow(out[0 .. 6 + len]);
            at += len;
        }
    }
}

/// Takes a piece from somebody else. Only their link's own thread touches the picture,
/// except to empty it, which happens under the lock.
pub fn take(n: *Node, p: *Peer, text: []const u8) !void {
    if (p.network or text.len < 7 or text.len > 6 + piece) return error.TooLong;
    const kind: Kind = @fromBackingInt(@intCast(text[1] >> 2 & 1));
    var done: ?[]u8 = null;
    defer if (done) |d| gpa.free(d);
    {
        n.lock.lock();
        defer n.lock.unlock();
        const v = &p.views[@backingInt(kind)];
        // A few may still be on their way when we stop watching.
        if (!v.watched or !together(n, p)) return;
        if (text[1] & 1 != 0) v.picture.clearRetainingCapacity();
        if (v.picture.items.len + text.len > max_picture) return error.TooLong;
        try v.picture.appendSlice(gpa, text[6..]);
        if (text[1] & 2 != 0) {
            done = try v.picture.toOwnedSlice(gpa);
            Node.send(p, .{ .t = "seen", .camera = kind == .camera });
        }
    }
    if (done) |d| if (n.seeFn) |see| see(p.id(), kind, std.mem.readInt(u16, text[2..4], .little), std.mem.readInt(u16, text[4..6], .little), d);
}
