//! Who may be in a server, and who decides.
//!
//! A server's key is made from a secret and its owner's identity, so nobody else can claim it.
//! Whoever has the key is in. Removing somebody therefore means changing the lock: the owner
//! makes a new key and seals it for each person who stays. From then on people recognise each
//! other by the new key, so the one who was removed, and every old invite code, is left out.
//!
//! Somebody who was away still knocks with an old key. The others let them in if the owner
//! sealed the new one for them, and that is how they learn of it.
//!
//! Anybody inside can still pass on what they read, or a new code. Somebody banned who gets
//! one is turned away by every member, and their own app shows them nothing, but a changed app
//! could read what relays keep until the next change of the lock.
const std = @import("std");
const sys = @import("sys.zig");
const nodes = @import("node.zig");
const Node = nodes.Node;
const Peer = nodes.Peer;
const Space = nodes.Space;
const Event = nodes.Event;
const Blake3 = std.crypto.hash.Blake3;
const Aead = std.crypto.aead.chacha_poly.XChaCha20Poly1305;
const gpa = sys.gpa;
const Hash = [32]u8;
const Allocator = std.mem.Allocator;

const sealed_len = 32 + Aead.tag_length;
const entry_len = 32 + sealed_len;
/// How many people one event has room for.
const per_event = 100;

/// The key in use from some moment on.
pub const Round = struct {
    at: i64,
    /// Names the key without giving it away.
    mark: Hash,
    key: ?Hash = null,
    /// Who it was sealed for.
    people: std.AutoHashMapUnmanaged(Hash, void) = .empty,
};
pub const Gone = struct { at: i64, ban: bool };

pub const Rules = struct {
    owner: ?Hash = null,
    rounds: std.ArrayList(Round) = .empty,
    gone: std.AutoArrayHashMapUnmanaged(Hash, Gone) = .empty,
    /// Whose messages up to when were taken away.
    wiped: std.AutoArrayHashMapUnmanaged(Hash, i64) = .empty,
    /// We were removed.
    outside: bool = false,
    /// The newest key was not sealed for us.
    locked: bool = false,
    /// Our invite code has a newer key than any we have heard of.
    newer: bool = false,
    /// Links still have to be brought in line.
    dirty: bool = false,
    /// Goes up with every change, for the interface.
    version: u32 = 0,

    fn clear(r: *Rules) void {
        for (r.rounds.items) |*x| x.people.deinit(gpa);
        r.rounds.clearRetainingCapacity();
        r.gone.clearRetainingCapacity();
        r.wiped.clearRetainingCapacity();
        r.owner = null;
        r.outside = false;
        r.locked = false;
        r.newer = false;
    }
};

fn eql(a: Hash, b: Hash) bool {
    return std.mem.eql(u8, &a, &b);
}
fn keyed(key: Hash, label: []const u8, part: []const u8) Hash {
    var h = Blake3.init(.{ .key = key });
    h.update(label);
    h.update(part);
    var out: Hash = undefined;
    h.final(&out);
    return out;
}

/// The key of a server that belongs to `owner`. Finding a seed that gives somebody else the
/// same key is as hard as guessing the key.
pub fn serverKey(seed: Hash, owner: Hash) Hash {
    return keyed(seed, "quikk/space/owner/v1", &owner);
}
fn markOf(key: Hash) Hash {
    return keyed(key, "quikk/round/mark/v1", "");
}

const Body = struct {
    t: []const u8,
    seed: []const u8 = "",
    who: []const u8 = "",
    ban: bool = false,
    wipe: bool = false,
    mark: []const u8 = "",
    keys: []const u8 = "",
};
fn starts(body: []const u8, comptime names: []const []const u8) bool {
    inline for (names) |x| if (std.mem.startsWith(u8, body, "{\"t\":\"" ++ x ++ "\"")) return true;
    return false;
}
pub fn isRule(body: []const u8) bool {
    return starts(body, &.{ "server", "remove", "keys", "unban" });
}
/// Whether an event brings a new key, and so has to reach people who only have the old one.
pub fn bringsKey(body: []const u8) bool {
    return starts(body, &.{ "remove", "keys" });
}

/// Works everything out again from the events we have. Depends only on which there are.
pub fn work(n: *Node, s: *Space) !void {
    const r = &s.rules;
    if (s.peer != null) return;
    const was_banned = banned(s, n.me.id());
    r.clear();
    r.newer = s.given != null;
    r.version += 1;
    r.dirty = true;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const Item = struct { at: i64, id: Hash, author: Hash, body: Body };
    var list: std.ArrayList(Item) = .empty;
    for (n.events.items) |e| {
        if (!eql(e.space, s.id) or !isRule(e.body)) continue;
        const b = std.json.parseFromSliceLeaky(Body, a, e.body, .{ .ignore_unknown_fields = true }) catch continue;
        if (std.mem.eql(u8, b.t, "server")) {
            const seed = sys.unhex(32, b.seed) catch continue;
            if (eql(serverKey(seed, e.author), s.key)) r.owner = e.author;
        } else try list.append(a, .{ .at = e.at, .id = e.id, .author = e.author, .body = b });
    }
    const owner = r.owner orelse return;
    std.mem.sort(Item, list.items, {}, struct {
        fn before(_: void, x: Item, y: Item) bool {
            return if (x.at != y.at) x.at < y.at else std.mem.lessThan(u8, &x.id, &y.id);
        }
    }.before);
    for (list.items) |x| if (eql(x.author, owner)) apply(n, r, owner, x.at, x.body) catch continue;
    if (s.given) |g| for (r.rounds.items) |*x| if (eql(markOf(g), x.mark)) {
        x.key = g;
        r.newer = false;
    };
    if (r.rounds.items.len > 0 and !r.newer) r.locked = r.rounds.items[r.rounds.items.len - 1].key == null;
    const out = banned(s, n.me.id());
    r.outside = r.locked or out;
    // Look again at what we refused to read.
    if (was_banned and !out) for (n.peers.items) |p| @import("mail.zig").ask(n, p, false);
}

fn apply(n: *Node, r: *Rules, owner: Hash, at: i64, b: Body) !void {
    if (std.mem.eql(u8, b.t, "unban")) {
        _ = r.gone.orderedRemove(try sys.unhex(32, b.who));
        return;
    }
    const mark = try sys.unhex(32, b.mark);
    const round = for (r.rounds.items) |*x| {
        if (eql(x.mark, mark)) break x;
    } else blk: {
        if (!std.mem.eql(u8, b.t, "remove")) return;
        try r.rounds.append(gpa, .{ .at = at, .mark = mark });
        break :blk &r.rounds.items[r.rounds.items.len - 1];
    };
    const dec = std.base64.standard.Decoder;
    const raw = try gpa.alloc(u8, try dec.calcSizeForSlice(b.keys));
    defer gpa.free(raw);
    try dec.decode(raw, b.keys);
    const me = n.me.id();
    var i: usize = 0;
    while (i + entry_len <= raw.len) : (i += entry_len) {
        const who = raw[i..][0..32].*;
        try round.people.put(gpa, who, {});
        if (!eql(who, me)) continue;
        var key: Hash = undefined;
        const sealed = raw[i + 32 ..][0..sealed_len];
        Aead.decrypt(&key, sealed[0..32], sealed[32..].*, &mark, mark[0..Aead.nonce_length].*, try sealingKey(n, owner, mark)) catch continue;
        if (eql(markOf(key), mark)) round.key = key;
    }
    if (!std.mem.eql(u8, b.t, "remove")) return;
    const who = try sys.unhex(32, b.who);
    if (eql(who, owner)) return;
    try r.gone.put(gpa, who, .{ .at = at, .ban = b.ban });
    if (b.wipe) try r.wiped.put(gpa, who, at);
}

/// Known only to the owner and one other person, and different for every new key.
fn sealingKey(n: *Node, other: Hash, mark: Hash) !Hash {
    return keyed(try n.directKey(other), "quikk/round/seal/v1", &mark);
}

// ---------------------------------------------------------------- asking

/// What members recognise each other by at the moment.
pub fn access(s: *const Space) Hash {
    if (s.rules.newer) return s.given.?;
    var i = s.rules.rounds.items.len;
    while (i > 0) {
        i -= 1;
        if (s.rules.rounds.items[i].key) |k| return k;
    }
    return s.key;
}
pub fn banned(s: *const Space, id: Hash) bool {
    return if (s.rules.gone.get(id)) |x| x.ban else false;
}
fn listed(s: *const Space, id: Hash) bool {
    const all = s.rules.rounds.items;
    return all.len > 0 and all[all.len - 1].people.contains(id);
}

/// Every key we know with the time it was replaced, oldest first.
pub fn keys(s: *const Space, a: Allocator) ![]const struct { key: Hash, until: i64 } {
    const T = @typeInfo(@typeInfo(@TypeOf(keys)).@"fn".return_type.?).error_union.payload;
    var out: std.ArrayList(@typeInfo(T).pointer.child) = .empty;
    const all = s.rules.rounds.items;
    try out.append(a, .{ .key = s.key, .until = if (all.len > 0) all[0].at else std.math.maxInt(i64) });
    for (all, 0..) |x, i| if (x.key) |k| try out.append(a, .{ .key = k, .until = if (i + 1 < all.len) all[i + 1].at else std.math.maxInt(i64) });
    if (s.rules.newer) try out.append(a, .{ .key = s.given.?, .until = std.math.maxInt(i64) });
    return out.items;
}

/// Whether something said at a time belongs in the box of this key. News of a new key also
/// goes where people with the old one look.
pub fn belongs(s: *const Space, key: Hash, at: i64, body: []const u8) bool {
    if (s.rules.newer and eql(s.given.?, key)) return true;
    const all = s.rules.rounds.items;
    var now = s.key;
    var before = s.key;
    for (all) |x| if (x.at <= at) {
        before = now;
        now = x.key orelse now;
    };
    return eql(now, key) or (bringsKey(body) and eql(before, key));
}

/// Whether to accept something its author signed, which reached us just now.
pub fn accepts(s: *const Space, author: Hash, at: i64) bool {
    return if (s.rules.gone.get(author)) |x| !x.ban or at <= x.at else true;
}

/// What to show somebody at the other end of a link, so that they recognise us.
pub fn shownTo(s: *const Space, a: Allocator, id: Hash) ![]const Hash {
    if (s.rules.locked or banned(s, id)) return &.{};
    var out: std.ArrayList(Hash) = .empty;
    try out.append(a, access(s));
    if (listed(s, id)) for (try keys(s, a)) |k| if (!eql(k.key, out.items[0])) try out.append(a, k.key);
    return out.items;
}
/// Which of our keys count when they come from this person: the same ones.
pub const acceptedFrom = shownTo;

// ---------------------------------------------------------------- deciding

/// Removes somebody, or bans them, and changes the lock.
pub fn remove(n: *Node, s: *Space, who: Hash, ban: bool, wipe: bool) !void {
    const me = n.me.id();
    if (s.peer != null or s.rules.owner == null or !eql(s.rules.owner.?, me)) return error.NotTheOwner;
    if (eql(who, me)) return error.ThatIsYou;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var stay: std.AutoArrayHashMapUnmanaged(Hash, void) = .empty;
    try stay.put(a, me, {});
    for (n.events.items) |e| if (eql(e.space, s.id)) try stay.put(a, e.author, {});
    for (n.peers.items) |p| if (p.shares(s.id)) try stay.put(a, p.id(), {});
    for (s.rules.gone.keys()) |x| {
        // Somebody who came back with a new code is here again.
        const back = !banned(s, x) and for (n.peers.items) |p| {
            if (eql(p.id(), x) and p.shares(s.id)) break true;
        } else false;
        if (!back) _ = stay.orderedRemove(x);
    }
    _ = stay.orderedRemove(who);

    const key = sys.randomBytes(32);
    const mark = markOf(key);
    var made: std.ArrayList(Event) = .empty;
    var from: usize = 0;
    while (from < stay.count()) : (from += per_event) {
        var raw: std.ArrayList(u8) = .empty;
        for (stay.keys()[from..@min(stay.count(), from + per_event)]) |id| {
            var sealed: [sealed_len]u8 = undefined;
            // A made-up identity has no key to seal anything for.
            const k = sealingKey(n, id, mark) catch continue;
            Aead.encrypt(sealed[0..32], sealed[32..], &key, &mark, mark[0..Aead.nonce_length].*, k);
            try raw.appendSlice(a, &id);
            try raw.appendSlice(a, &sealed);
        }
        const enc = std.base64.standard.Encoder;
        const text = enc.encode(try a.alloc(u8, enc.calcSize(raw.items.len)), raw.items);
        const body = if (from == 0)
            try std.json.Stringify.valueAlloc(a, .{ .t = "remove", .who = &sys.hex(who), .ban = ban, .wipe = wipe, .mark = &sys.hex(mark), .keys = text }, .{})
        else
            try std.json.Stringify.valueAlloc(a, .{ .t = "keys", .mark = &sys.hex(mark), .keys = text }, .{});
        try made.append(a, try n.say(s.id, body));
    }
    // Sent before the links are brought in line, so the person also hears of it.
    for (made.items) |e| try n.publish(e);
    settle(n);
}

pub fn unban(n: *Node, s: *Space, who: Hash) !void {
    if (s.rules.owner == null or !eql(s.rules.owner.?, n.me.id())) return error.NotTheOwner;
    var buf: [128]u8 = undefined;
    try n.publish(try n.say(s.id, try std.fmt.bufPrint(&buf, "{{\"t\":\"unban\",\"who\":\"{s}\"}}", .{&sys.hex(who)})));
    settle(n);
}

/// Brings links in line with rules that changed.
pub fn settle(n: *Node) void {
    var any = false;
    for (n.spaces.items) |*s| {
        if (!s.rules.dirty) continue;
        s.rules.dirty = false;
        any = true;
        for (n.peers.items) |p| {
            if (!p.shares(s.id) or n.recognises(p, s)) continue;
            for (p.shared.items, 0..) |x, i| if (eql(x, s.id)) {
                _ = p.shared.orderedRemove(i);
                break;
            };
        }
        if (s.rules.outside) if (n.voice) |v| if (eql(v.space, s.id)) {
            n.voice = null;
        };
    }
    if (!any) return;
    n.relay.stale = true;
    for (n.peers.items) |p| if (p.ready and !p.network) {
        n.sendTags(p);
        n.matchSpaces(p) catch {};
        n.sendVoice(p);
    };
    n.emitState();
}
