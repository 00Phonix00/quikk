//! Sharing a screen with people in the same voice channel. Pictures go only to those who ask
//! to watch, over the same encrypted links as everything else, and wait behind everything
//! else, so a call stays clear however much there is to show.
const std = @import("std");
const sys = @import("sys.zig");
const nodes = @import("node.zig");
const Node = nodes.Node;
const Peer = nodes.Peer;
const gpa = sys.gpa;
const Hash = [32]u8;

pub const mark = 3;
/// Small, so that sound never waits long for one of them.
const piece = 8000;
const max_picture = 4 << 20;
/// Somebody with this many pictures still on the way, or this many bytes not even sent, skips
/// some. It also keeps lines from filling up, which would hold up the sound on them.
const max_unseen = 4;
const max_behind = 96 << 10;

/// Called with a whole packed picture, on the thread of that person's link.
pub const See = *const fn (from: Hash, w: u16, h: u16, data: []const u8) void;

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

fn behind(p: *Peer) bool {
    return p.unseen >= max_unseen or p.link.slowBacklog() > max_behind;
}

/// Tells everybody whether there is something to watch.
pub fn share(n: *Node, on: bool) void {
    n.lock.lock();
    defer n.lock.unlock();
    if (n.sharing == on) return;
    n.sharing = on;
    for (n.peers.items) |p| {
        if (!on) p.watching = false;
        if (p.ready and !p.network) n.sendVoice(p);
    }
    n.emitState();
}

/// Asks somebody for their pictures, and everybody else for none.
pub fn watch(n: *Node, who: ?Hash) void {
    n.lock.lock();
    defer n.lock.unlock();
    n.watched = who;
    for (n.peers.items) |p| if (p.ready and !p.network) ask(n, p);
}
/// Brings one link in line with whom we want to watch.
pub fn ask(n: *Node, p: *Peer) void {
    const want = n.watched != null and std.mem.eql(u8, &n.watched.?, &p.id()) and p.sharing and together(n, p);
    if (want == p.watched) return;
    p.watched = want;
    p.picture.clearAndFree(gpa);
    Node.send(p, .{ .t = "watch", .screen = want });
}

pub fn watchers(n: *Node) Watchers {
    n.lock.lock();
    defer n.lock.unlock();
    var out: Watchers = .{};
    if (!n.sharing) return out;
    for (n.peers.items) |p| {
        if (!p.watching or !together(n, p)) continue;
        out.all += 1;
        if (behind(p)) {
            p.missed = true;
            continue;
        }
        out.ready += 1;
        if (p.missed) out.whole = true;
    }
    return out;
}

/// Sends a packed picture to everybody who watches and keeps up.
pub fn show(n: *Node, w: u16, h: u16, data: []const u8, whole: bool) void {
    n.lock.lock();
    defer n.lock.unlock();
    if (!n.sharing or data.len == 0) return;
    for (n.peers.items) |p| {
        if (!p.watching or !together(n, p)) continue;
        if (behind(p) or (p.missed and !whole)) {
            p.missed = true;
            continue;
        }
        p.missed = false;
        p.unseen += 1;
        var out: [6 + piece]u8 = undefined;
        out[0] = mark;
        std.mem.writeInt(u16, out[2..4], w, .little);
        std.mem.writeInt(u16, out[4..6], h, .little);
        var at: usize = 0;
        while (at < data.len) {
            const len = @min(piece, data.len - at);
            out[1] = @as(u8, @intFromBool(at == 0)) | @as(u8, @intFromBool(at + len == data.len)) << 1;
            @memcpy(out[6..][0..len], data[at..][0..len]);
            p.link.sendSlow(out[0 .. 6 + len]);
            at += len;
        }
    }
}

/// Takes a piece from somebody else. Only their link's own thread touches `p.picture`,
/// except to empty it, which happens under the lock.
pub fn take(n: *Node, p: *Peer, text: []const u8) !void {
    if (p.network or text.len < 7 or text.len > 6 + piece) return error.TooLong;
    var done: ?[]u8 = null;
    defer if (done) |d| gpa.free(d);
    {
        n.lock.lock();
        defer n.lock.unlock();
        // A few may still be on their way when we stop watching.
        if (!p.watched or !together(n, p)) return;
        if (text[1] & 1 != 0) p.picture.clearRetainingCapacity();
        if (p.picture.items.len + text.len > max_picture) return error.TooLong;
        try p.picture.appendSlice(gpa, text[6..]);
        if (text[1] & 2 != 0) {
            done = try p.picture.toOwnedSlice(gpa);
            Node.send(p, .{ .t = "seen" });
        }
    }
    if (done) |d| if (n.seeFn) |see| see(p.id(), std.mem.readInt(u16, text[2..4], .little), std.mem.readInt(u16, text[4..6], .little), d);
}
