//! Pictures and small files in messages. A message only says what they are. They stay with
//! people who have them, and go to somebody else once both are online, over the link between
//! the two. A relay in between passes that link on and keeps nothing of it.
//!
//! Whoever misses one asks for it a portion at a time, so nobody has to keep track of what
//! others have, and it goes on where it stopped when the link breaks.
const std = @import("std");
const sys = @import("sys.zig");
const disk = @import("disk.zig");
const noise = @import("noise.zig");
const nodes = @import("node.zig");
const Node = nodes.Node;
const Peer = nodes.Peer;
const gpa = sys.gpa;
const Hash = [32]u8;

pub const mark = 4;
pub const max_size = 25 << 20;
/// Small, so that sound never waits long for one of them.
const piece = 8000;
const portion = 4 * piece;
const head = 1 + 32 + 4;
/// Asked for ahead, and how many files at a time.
const ahead = 2 * portion;
const at_once = 2;
/// Nobody gets more than this into the line of one link.
const max_behind = 256 << 10;
const patience = 10_000;
/// What others send is only fetched by itself up to here.
pub const max_kept = 2 << 30;

pub const Ref = struct { space: Hash, author: Hash, id: Hash, size: u32 };

const Want = struct {
    ref: Ref,
    data: []u8 = &.{},
    got: u32 = 0,
    asked: u32 = 0,
    /// The link it comes over.
    from: ?u64 = null,
    heard: i64 = 0,
    /// Links where it is not to be had for now, and until when.
    without: std.AutoHashMapUnmanaged(u64, i64) = .empty,

    fn free(w: *Want) void {
        gpa.free(w.data);
        w.without.deinit(gpa);
    }
    /// Another link may have it.
    fn giveUp(w: *Want, ms: i64) void {
        w.without.put(gpa, w.from orelse return, sys.now() + ms) catch {};
        w.from = null;
        w.asked = w.got;
    }
};
const Open = struct { id: Hash, space: Hash, data: []u8, used: i64 };

/// Belongs to the node, and is used under its lock.
pub const State = struct {
    /// Newest first.
    wants: std.ArrayList(Want) = .empty,
    /// Whether files are on this computer, as far as we looked.
    kept: std.AutoHashMapUnmanaged(Hash, bool) = .empty,
    /// Whether the other one in a direct conversation has a file of ours.
    given: std.AutoHashMapUnmanaged(Hash, bool) = .empty,
    /// What others are getting from us right now, and how far they are.
    open: std.ArrayList(Open) = .empty,
    going: std.AutoHashMapUnmanaged(Hash, struct { part: f32, at: i64 }) = .empty,
    said: i64 = 0,
};

pub const Look = union(enum) {
    here,
    /// How much of it came.
    coming: f32,
    /// Until somebody who has it is online.
    waiting,
};

/// The same file has another name in every conversation, so nobody can ask whether we have
/// one that they know from elsewhere.
fn idOf(key: Hash, data: []const u8) Hash {
    var out: Hash = undefined;
    std.crypto.hash.Blake3.hash(data, &out, .{ .key = noise.derive(key, "quikk/file/v1") });
    return out;
}
fn pathOf(n: *const Node, id: Hash, ending: []const u8) ![]u8 {
    return std.fmt.allocPrint(gpa, "{s}/files/{s}{s}", .{ n.dir, &sys.hex(id), ending });
}
fn there(n: *const Node, id: Hash, ending: []const u8) bool {
    const path = pathOf(n, id, ending) catch return false;
    defer gpa.free(path);
    sys.closeFile(sys.openFile(path, .{}) catch return false);
    return true;
}
fn has(n: *Node, id: Hash) bool {
    const got = n.files.kept.getOrPut(gpa, id) catch return false;
    if (!got.found_existing) got.value_ptr.* = there(n, id, "");
    return got.value_ptr.*;
}
fn write(n: *const Node, id: Hash, ending: []const u8, data: []const u8) !void {
    const path = try pathOf(n, id, ending);
    defer gpa.free(path);
    sys.makeParent(std.fs.path.dirname(path).?);
    try disk.write(path, n.disk_key, "file", data);
}

/// Keeps one of our own, for a message in that space.
pub fn add(n: *Node, space: Hash, data: []const u8) !Hash {
    if (data.len == 0 or data.len > max_size) return error.TooLong;
    n.lock.lock();
    const key = (n.findSpace(space) orelse {
        n.lock.unlock();
        return error.UnknownSpace;
    }).key;
    n.lock.unlock();
    const id = idOf(key, data);
    try write(n, id, "", data);
    n.lock.lock();
    defer n.lock.unlock();
    try n.files.kept.put(gpa, id, true);
    return id;
}

/// What is in a file. The caller frees it.
pub fn read(n: *const Node, id: Hash) ![]u8 {
    const path = try pathOf(n, id, "");
    defer gpa.free(path);
    return try disk.read(gpa, path, n.disk_key, "file") orelse error.NotHere;
}

/// Says which files the messages have, newest first. Those that are missing get fetched.
pub fn want(n: *Node, all: []const Ref) void {
    n.lock.lock();
    defer n.lock.unlock();
    const s = &n.files;
    var old = s.wants;
    defer {
        for (old.items) |*w| w.free();
        old.deinit(gpa);
    }
    s.wants = .empty;
    var sum: u64 = 0;
    for (all) |r| {
        if (r.size == 0 or r.size > max_size) continue;
        sum += r.size;
        if (has(n, r.id)) continue;
        if (sum > max_kept) break;
        for (s.wants.items) |w| {
            if (std.mem.eql(u8, &w.ref.id, &r.id)) break;
        } else s.wants.append(gpa, for (old.items, 0..) |w, i| {
            if (std.mem.eql(u8, &w.ref.id, &r.id) and w.ref.size == r.size) break old.swapRemove(i);
        } else .{ .ref = r }) catch return;
    }
    next(n);
}

pub fn look(n: *Node, id: Hash) Look {
    n.lock.lock();
    defer n.lock.unlock();
    if (has(n, id)) return .here;
    for (n.files.wants.items) |w| if (std.mem.eql(u8, &w.ref.id, &id) and w.from != null)
        return .{ .coming = @as(f32, @floatFromInt(w.got)) / @as(f32, @floatFromInt(w.ref.size)) };
    return .waiting;
}
/// How far one of ours is on its way to somebody, or null when it isn't.
pub fn going(n: *Node, id: Hash) ?f32 {
    n.lock.lock();
    defer n.lock.unlock();
    const g = n.files.going.get(id) orelse return null;
    return if (sys.now() - g.at < 3000) g.part else null;
}
/// Whether somebody said that they have it now.
pub fn arrived(n: *Node, id: Hash) bool {
    n.lock.lock();
    defer n.lock.unlock();
    const got = n.files.given.getOrPut(gpa, id) catch return false;
    if (!got.found_existing) got.value_ptr.* = there(n, id, ".given");
    return got.value_ptr.*;
}

/// Forgets a file whose message is gone.
pub fn drop(n: *Node, id: Hash) void {
    n.lock.lock();
    defer n.lock.unlock();
    if (!has(n, id)) return;
    for ([_][]const u8{ "", ".given" }) |ending| {
        const path = pathOf(n, id, ending) catch return;
        defer gpa.free(path);
        sys.unlink(path);
    }
    for (n.files.open.items, 0..) |o, i| if (std.mem.eql(u8, &o.id, &id)) {
        gpa.free(n.files.open.swapRemove(i).data);
        break;
    };
    n.files.kept.put(gpa, id, false) catch {};
}

// ---------------------------------------------------------------- getting

/// Tells the interface, but not for every piece.
fn say(n: *Node, now_: bool) void {
    const t = sys.now();
    if (!now_ and t - n.files.said < 250) return;
    n.files.said = t;
    n.emitFn("{\"t\":\"files\"}");
}

/// Starts on what can be had. Called under the lock.
fn next(n: *Node) void {
    var busy: usize = 0;
    for (n.files.wants.items) |w| busy += @intFromBool(w.from != null);
    for (n.files.wants.items) |*w| {
        if (busy >= at_once) return;
        if (w.from != null) continue;
        var best: ?*Peer = null;
        for (n.peers.items) |p| {
            if (!p.ready or p.network or !p.shares(w.ref.space)) continue;
            if (w.without.get(p.serial)) |until| if (sys.now() < until) continue;
            if (best == null or std.mem.eql(u8, &p.id(), &w.ref.author)) best = p;
        }
        const p = best orelse continue;
        if (w.data.len == 0) w.data = gpa.alloc(u8, w.ref.size) catch return;
        w.from = p.serial;
        w.heard = sys.now();
        w.asked = w.got;
        busy += 1;
        ask(p, w);
    }
}
fn ask(p: *Peer, w: *Want) void {
    while (w.asked < w.ref.size and w.asked < w.got + ahead) {
        Node.send(p, .{ .t = "want", .space = &sys.hex(w.ref.space), .item = &sys.hex(w.ref.id), .at = @as(i64, w.asked) });
        w.asked = @min(w.ref.size, w.asked + portion);
    }
}

/// Every second, under the lock.
pub fn tick(n: *Node) void {
    const t = sys.now();
    for (n.files.wants.items) |*w| if (w.from) |serial| {
        const linked = for (n.peers.items) |p| {
            if (p.serial == serial) break true;
        } else false;
        if (!linked or t - w.heard > patience) w.giveUp(60_000);
    };
    var i: usize = 0;
    while (i < n.files.open.items.len) if (t - n.files.open.items[i].used > 20_000) {
        gpa.free(n.files.open.swapRemove(i).data);
    } else {
        i += 1;
    };
    next(n);
}

/// Takes a piece from somebody, on the thread of their link.
pub fn take(n: *Node, p: *Peer, text: []const u8) !void {
    if (p.network or text.len <= head or text.len > head + piece) return error.TooLong;
    const id = text[1..33].*;
    const at = std.mem.readInt(u32, text[33..37], .little);
    const data = text[head..];
    var done: Want = undefined;
    var key: Hash = undefined;
    {
        n.lock.lock();
        defer n.lock.unlock();
        const i = for (n.files.wants.items, 0..) |w, i| {
            if (std.mem.eql(u8, &w.ref.id, &id) and w.from == p.serial) break i;
        } else return;
        const w = &n.files.wants.items[i];
        // Left over from before we changed our mind.
        if (at != w.got or data.len > w.data.len - w.got) return;
        @memcpy(w.data[w.got..][0..data.len], data);
        w.got += @intCast(data.len);
        w.heard = sys.now();
        if (w.got < w.ref.size) {
            // Whole portions at a time.
            if (w.got % portion == 0) ask(p, w);
            return say(n, false);
        }
        key = (n.findSpace(w.ref.space) orelse return).key;
        done = n.files.wants.orderedRemove(i);
    }
    defer done.free();
    // Checked and written without holding up anybody.
    const right = std.mem.eql(u8, &idOf(key, done.data), &id);
    if (right) try write(n, id, "", done.data);
    n.lock.lock();
    defer n.lock.unlock();
    if (right) {
        try n.files.kept.put(gpa, id, true);
        Node.send(p, .{ .t = "got", .item = &sys.hex(id) });
    } else {
        // Not what the message promised.
        var again: Want = .{ .ref = done.ref, .from = p.serial };
        again.giveUp(60 * 60_000);
        n.files.wants.append(gpa, again) catch again.free();
    }
    next(n);
    say(n, true);
}

// ---------------------------------------------------------------- giving

/// Answers somebody who asks for a portion, on the thread of their link.
pub fn give(n: *Node, p: *Peer, w: nodes.Wire) !void {
    const id = try sys.unhex(32, w.item);
    const space = try sys.unhex(32, w.space);
    if (p.network) return error.NotAMember;
    const key = blk: {
        n.lock.lock();
        defer n.lock.unlock();
        if (p.shares(space) and has(n, id)) if (n.findSpace(space)) |s| {
            for (n.files.open.items) |*o| if (std.mem.eql(u8, &o.id, &id) and std.mem.eql(u8, &o.space, &space)) {
                o.used = sys.now();
                return portionOf(n, p, id, o.data, w.at);
            };
            break :blk s.key;
        };
        return Node.send(p, .{ .t = "lack", .item = &sys.hex(id) });
    };
    const data: ?[]u8 = read(n, id) catch null;
    // It has to belong where they say, or they could ask for what is not theirs.
    const right = if (data) |d| std.mem.eql(u8, &idOf(key, d), &id) else false;
    n.lock.lock();
    defer n.lock.unlock();
    if (!right) {
        if (data) |d| gpa.free(d) else n.files.kept.put(gpa, id, false) catch {};
        return Node.send(p, .{ .t = "lack", .item = &sys.hex(id) });
    }
    if (n.files.open.items.len >= 4) gpa.free(n.files.open.orderedRemove(0).data);
    n.files.open.append(gpa, .{ .id = id, .space = space, .data = data.?, .used = sys.now() }) catch return gpa.free(data.?);
    portionOf(n, p, id, data.?, w.at);
}
fn portionOf(n: *Node, p: *Peer, id: Hash, data: []const u8, from: i64) void {
    if (from < 0 or from >= data.len or p.link.slowBacklog() > max_behind) return;
    var at: usize = @intCast(from);
    const end = @min(data.len, at + portion);
    var out: [head + piece]u8 = undefined;
    out[0] = mark;
    out[1..33].* = id;
    while (at < end) {
        const len = @min(piece, end - at);
        std.mem.writeInt(u32, out[33..37], @intCast(at), .little);
        @memcpy(out[head..][0..len], data[at..][0..len]);
        p.link.sendSlow(out[0 .. head + len]);
        at += len;
    }
    n.files.going.put(gpa, id, .{ .part = @as(f32, @floatFromInt(end)) / @as(f32, @floatFromInt(data.len)), .at = sys.now() }) catch {};
    say(n, false);
}

/// They don't have what we asked for.
pub fn lack(n: *Node, p: *Peer, w: nodes.Wire) !void {
    const id = try sys.unhex(32, w.item);
    n.lock.lock();
    defer n.lock.unlock();
    for (n.files.wants.items) |*x| if (std.mem.eql(u8, &x.ref.id, &id) and x.from == p.serial) x.giveUp(60_000);
    next(n);
}
/// They have one of ours now.
pub fn received(n: *Node, p: *Peer, w: nodes.Wire) !void {
    const id = try sys.unhex(32, w.item);
    {
        n.lock.lock();
        defer n.lock.unlock();
        // Only for what was on its way, or anybody could fill our disk with notes.
        if (p.network or !n.files.going.remove(id)) return;
        try n.files.given.put(gpa, id, true);
        say(n, true);
    }
    try write(n, id, ".given", "");
}
