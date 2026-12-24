//! Messages for people who are not there at the moment.
//!
//! Everything said is also left, sealed, at the relays where people meet. Each conversation has
//! a box there, under a tag that changes monthly and that only its members can work out. Whoever
//! was away looks into their boxes on coming back. A relay sees how much is in a box and when,
//! but not whose it is, who wrote it or what it says.
//!
//! What opens it changes daily and is forgotten after a month (see chain.zig), so stealing
//! somebody's key does not open what was recorded before. A server has one such chain, which
//! its members and invite codes pass on, and another if its owner had to start over. Between two people, each makes one for the other to
//! write with. It is handed over as soon as both are there, and until then in a letter.
const std = @import("std");
const sys = @import("sys.zig");
const net = @import("net.zig");
const noise = @import("noise.zig");
const relay = @import("relay.zig");
const nodes = @import("node.zig");
const rules = @import("rules.zig");
const chain = @import("chain.zig");
const Chain = chain.Chain;
const Space = nodes.Space;
const Node = nodes.Node;
const Peer = nodes.Peer;
const Event = nodes.Event;
const Blake3 = std.crypto.hash.Blake3;
const X25519 = std.crypto.dh.X25519;
const Ed25519 = std.crypto.sign.Ed25519;
const Aead = std.crypto.aead.chacha_poly.XChaCha20Poly1305;
const gpa = sys.gpa;
const Hash = [32]u8;
const Allocator = std.mem.Allocator;

/// How long a relay keeps something.
pub const keep_ms: i64 = 30 * 24 * 60 * 60 * 1000;
const period_ms = keep_ms;
const max_item = 40 << 10;
const max_box_items = 3000;
const max_box_bytes = 32 << 20;
const max_boxes = 20_000;
/// How many of our own messages in a conversation we make sure are there.
const max_own = 1000;
const batch = 64;
const pad = 256;

// ---------------------------------------------------------------- what a relay keeps

/// Items on disk, with only their place in memory.
pub const Store = struct {
    const Item = struct { id: Hash, at: i64, offset: u64, len: u32 };
    const Box = struct { items: std.ArrayList(Item) = .empty, bytes: u64 = 0 };
    const head_len = 32 + 32 + 8 + 4;

    path: [:0]const u8,
    fd: sys.File,
    end: u64 = 0,
    /// Bytes in use. The rest of the file is waiting to be cleaned up.
    live: u64 = 0,
    max: u64,
    boxes: std.AutoArrayHashMapUnmanaged(Hash, Box) = .empty,

    pub fn open(path: []const u8, max: u64, now: i64) !Store {
        const z = try gpa.dupeSentinel(u8, path, 0);
        errdefer gpa.free(z);
        var s: Store = .{ .path = z, .fd = try openFile(z, false), .max = max };
        errdefer s.close();
        while (true) {
            var head: [head_len]u8 = undefined;
            if (sys.readAt(s.fd, &head, s.end) != head_len) break;
            const len = std.mem.readInt(u32, head[72..76], .little);
            var last: [1]u8 = undefined;
            // A crash can cut the last item short.
            if (len == 0 or len > max_item or sys.readAt(s.fd, &last, s.end + head_len + len - 1) != 1) break;
            const at = std.mem.readInt(i64, head[64..72], .little);
            if (now - at < keep_ms) try s.index(head[0..32].*, .{ .id = head[32..64].*, .at = at, .offset = s.end + head_len, .len = len });
            s.end += head_len + len;
        }
        try sys.cutFile(s.fd, s.end);
        try s.tidy(now);
        return s;
    }

    fn openFile(path: []const u8, fresh: bool) !sys.File {
        return sys.openFile(path, .{ .write = true, .create = true, .fresh = fresh }) catch error.CannotWrite;
    }

    pub fn close(s: *Store) void {
        sys.closeFile(s.fd);
        for (s.boxes.values()) |*b| b.items.deinit(gpa);
        s.boxes.deinit(gpa);
    }

    fn index(s: *Store, tag: Hash, item: Item) !void {
        const got = try s.boxes.getOrPut(gpa, tag);
        if (!got.found_existing) got.value_ptr.* = .{};
        try got.value_ptr.items.append(gpa, item);
        got.value_ptr.bytes += item.len;
        s.live += item.len + head_len;
    }

    fn drop(s: *Store, box: *Box, i: usize) void {
        const item = box.items.orderedRemove(i);
        box.bytes -= item.len;
        s.live -= item.len + head_len;
    }

    pub fn list(s: *Store, tag: Hash) []const Item {
        return if (s.boxes.get(tag)) |b| b.items.items else &.{};
    }

    /// Returns whether it is new.
    pub fn put(s: *Store, tag: Hash, id: Hash, data: []const u8, now: i64) !bool {
        if (data.len == 0 or data.len > max_item) return error.TooLong;
        for (s.list(tag)) |x| if (std.mem.eql(u8, &x.id, &id)) return false;
        if (s.live + data.len + head_len > s.max) return error.Full;
        var head: [head_len]u8 = undefined;
        head[0..32].* = tag;
        head[32..64].* = id;
        std.mem.writeInt(i64, head[64..72], now, .little);
        std.mem.writeInt(u32, head[72..76], @intCast(data.len), .little);
        try s.write(&head, s.end);
        try s.write(data, s.end + head_len);
        try s.index(tag, .{ .id = id, .at = now, .offset = s.end + head_len, .len = @intCast(data.len) });
        s.end += head_len + data.len;
        const box = s.boxes.getPtr(tag).?;
        while (box.items.items.len > max_box_items or box.bytes > max_box_bytes) s.drop(box, 0);
        return true;
    }

    fn write(s: *Store, bytes: []const u8, at: u64) !void {
        try sys.writeAt(s.fd, bytes, at);
    }

    pub fn read(s: *Store, a: Allocator, tag: Hash, id: Hash) !?[]u8 {
        for (s.list(tag)) |x| if (std.mem.eql(u8, &x.id, &id)) {
            const out = try a.alloc(u8, x.len);
            if (sys.readAt(s.fd, out, x.offset) != out.len) return error.ReadFailed;
            return out;
        };
        return null;
    }

    /// Forgets what is old, and shrinks the file once most of it is.
    pub fn tidy(s: *Store, now: i64) !void {
        var i: usize = 0;
        while (i < s.boxes.count()) {
            const box = &s.boxes.values()[i];
            while (box.items.items.len > 0 and now - box.items.items[0].at >= keep_ms) s.drop(box, 0);
            if (box.items.items.len > 0) {
                i += 1;
                continue;
            }
            box.items.deinit(gpa);
            s.boxes.swapRemoveAt(i);
        }
        if (s.end < (1 << 20) or s.live * 2 > s.end) return;
        const temporary = try std.fmt.allocPrintSentinel(gpa, "{s}.tmp", .{s.path}, 0);
        defer gpa.free(temporary);
        var next: Store = .{ .path = s.path, .fd = try openFile(temporary, true), .max = std.math.maxInt(u64) };
        errdefer next.close();
        for (s.boxes.keys(), s.boxes.values()) |tag, box| for (box.items.items) |x| {
            const data = (try s.read(gpa, tag, x.id)).?;
            defer gpa.free(data);
            _ = try next.put(tag, x.id, data, x.at);
        };
        // Windows does not replace a file that is open.
        sys.closeFile(s.fd);
        const renamed = sys.rename(temporary, s.path);
        s.fd = openFile(s.path, false) catch @panic("the file with mail is gone");
        try renamed;
        next.max = s.max;
        s.close();
        s.* = next;
    }
};

// ---------------------------------------------------------------- sealing

fn keyed(key: Hash, label: []const u8, parts: []const []const u8) Hash {
    var h = Blake3.init(.{ .key = key });
    h.update(label);
    for (parts) |x| h.update(x);
    var out: Hash = undefined;
    h.final(&out);
    return out;
}

fn periodOf(at: i64) i64 {
    return @divFloor(at, period_ms);
}

/// Where things written at that time are, for whoever has the key.
fn boxTag(key: Hash, period: i64) Hash {
    return keyed(key, "quikk/box/v1", &.{std.mem.asBytes(&std.mem.nativeToLittle(i64, period))});
}

/// The same for every copy, so a relay keeps only one and nobody fetches what they have.
fn itemId(key: Hash, c: Chain, event: Hash) Hash {
    return keyed(key, "quikk/mail/id/v2", &.{ &c.name, &event });
}

/// Takes the key of the conversation as well as the one of the day: whoever was removed from a
/// server has only the second, and a thief who comes later only the first.
fn mailKey(key: Hash, c: Chain, day: u32) !Hash {
    return keyed(try c.at(day), "quikk/mail/key/v2", &.{&key});
}

fn withDay(a: Allocator, day: u32, parts: []const []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, std.mem.asBytes(&std.mem.nativeToLittle(u32, day)));
    for (parts) |x| try out.appendSlice(a, x);
    return out.items;
}

fn seal(a: Allocator, key: Hash, id: Hash, plain: []const u8) ![]u8 {
    const out = try a.alloc(u8, Aead.nonce_length + plain.len + Aead.tag_length);
    const nonce = sys.randomBytes(Aead.nonce_length);
    out[0..nonce.len].* = nonce;
    const body = out[nonce.len..][0..plain.len];
    Aead.encrypt(body, out[nonce.len + plain.len ..][0..Aead.tag_length], plain, &id, nonce, key);
    return out;
}

fn unseal(a: Allocator, key: Hash, id: Hash, sealed: []const u8) ![]u8 {
    if (sealed.len < Aead.nonce_length + Aead.tag_length) return error.Damaged;
    const len = sealed.len - Aead.nonce_length - Aead.tag_length;
    const out = try a.alloc(u8, len);
    Aead.decrypt(out, sealed[Aead.nonce_length..][0..len], sealed[Aead.nonce_length + len ..][0..Aead.tag_length].*, &id, sealed[0..Aead.nonce_length].*, key) catch return error.Damaged;
    return out;
}

/// Lengths are rounded up, so they say less about what is inside.
fn padded(a: Allocator, parts: []const []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    for (parts) |x| try out.appendSlice(a, x);
    try out.appendNTimes(a, 0, std.mem.alignForward(usize, out.items.len, pad) - out.items.len);
    return out.items;
}

fn sealEvent(a: Allocator, key: Hash, c: Chain, now: i64, e: Event, relays: []const u8) ![]u8 {
    var numbers: [12]u8 = undefined;
    std.mem.writeInt(i64, numbers[0..8], e.at, .little);
    std.mem.writeInt(u16, numbers[8..10], @intCast(e.body.len), .little);
    std.mem.writeInt(u16, numbers[10..12], @intCast(relays.len), .little);
    const plain = try padded(a, &.{ &e.author, &e.sig, &numbers, e.body, relays });
    const day = c.today(now);
    return withDay(a, day, &.{try seal(a, try mailKey(key, c, day), itemId(key, c, e.id), plain)});
}

fn openEvent(a: Allocator, key: Hash, c: Chain, space: Hash, id: Hash, sealed: []const u8) !struct { event: Event, relays: []const u8 } {
    if (sealed.len < 4) return error.Damaged;
    const x = try unseal(a, try mailKey(key, c, std.mem.readInt(u32, sealed[0..4], .little)), id, sealed[4..]);
    if (x.len < 108) return error.Damaged;
    const at = std.mem.readInt(i64, x[96..104], .little);
    const body_len: usize = std.mem.readInt(u16, x[104..106], .little);
    const relays_len: usize = std.mem.readInt(u16, x[106..108], .little);
    if (x.len < 108 + body_len + relays_len) return error.Damaged;
    const e = Event.rebuild(space, x[0..32].*, at, x[108..][0..body_len], x[32..96].*);
    if (!std.mem.eql(u8, &itemId(key, c, e.id), &id)) return error.Damaged;
    try e.check();
    return .{ .event = e, .relays = x[108 + body_len ..][0..relays_len] };
}

/// Asks somebody who is away to talk, in a box that only people they gave a code to, or who
/// share a server with them, can find.
pub const Letter = struct { to: Hash, tag: Hash, id: Hash, data: []const u8, at: i64 };

pub fn codeSecret(token: [16]u8) Hash {
    return keyed(@splat(0), "quikk/letters/code/v1", &.{&token});
}

pub fn memberSecret(space_key: Hash, id: Hash) Hash {
    return keyed(space_key, "quikk/letters/member/v1", &.{&id});
}

fn letterProof(to: Hash, public: Hash, secret: Hash, given: []const u8, relays: []const u8) Hash {
    return keyed(secret, "quikk/letter/v2", &.{ &to, &public, given, relays });
}

/// `intro` is a chain that reader and writer both have already: the one from the code, or of
/// the server where they met.
fn letterKey(shared: Hash, secret: Hash, intro: Chain, day: u32) !Hash {
    return keyed(shared, "quikk/letter/key/v2", &.{ &secret, &(try intro.at(day)) });
}
/// Name, key, time and first day of a chain.
const given_len = 16 + 32 + 8 + 4;

fn sealLetter(a: Allocator, me: *const noise.Identity, to: Hash, secret: Hash, intro: Chain, own: Chain, now: i64, relays: []const u8) ![]u8 {
    const once: X25519.KeyPair = .generateDeterministic(sys.randomBytes(32));
    const shared = try X25519.scalarmult(once.secret_key, try X25519.publicKeyFromEd25519(try .fromBytes(to)));
    var given: [given_len]u8 = undefined;
    given[0..16].* = own.name;
    given[16..48].* = own.key;
    std.mem.writeInt(i64, given[48..56], own.made, .little);
    std.mem.writeInt(u32, given[56..60], own.day, .little);
    const sig = (try me.sign.sign(&letterProof(to, once.public_key, secret, &given, relays), null)).toBytes();
    var len: [2]u8 = undefined;
    std.mem.writeInt(u16, &len, @intCast(relays.len), .little);
    const plain = try padded(a, &.{ &me.id(), &sig, &given, &len, relays });
    const day = intro.today(now);
    const sealed = try seal(a, try letterKey(shared, secret, intro, day), once.public_key, plain);
    return withDay(a, day, &.{ &once.public_key, sealed });
}

fn openLetter(a: Allocator, me: *const noise.Identity, secret: Hash, intro: Chain, data: []const u8) !struct { from: Hash, relays: []const u8, given: Chain } {
    if (data.len < 36) return error.Damaged;
    const public = data[4..36].*;
    const mine: X25519.KeyPair = try .fromEd25519(me.sign);
    const shared = try X25519.scalarmult(mine.secret_key, public);
    const x = try unseal(a, try letterKey(shared, secret, intro, std.mem.readInt(u32, data[0..4], .little)), public, data[36..]);
    const head = 96 + given_len + 2;
    if (x.len < head) return error.Damaged;
    const given = x[96..][0..given_len];
    const len: usize = std.mem.readInt(u16, x[head - 2 ..][0..2], .little);
    if (x.len < head + len) return error.Damaged;
    const relays = x[head..][0..len];
    const from = x[0..32].*;
    try Ed25519.Signature.fromBytes(x[32..96].*).verifyStrict(&letterProof(me.id(), public, secret, given, relays), try .fromBytes(from));
    return .{ .from = from, .relays = relays, .given = .{
        .name = given[0..16].*,
        .key = given[16..48].*,
        .made = std.mem.readInt(i64, given[48..56], .little),
        .day = std.mem.readInt(u32, given[56..60], .little),
    } };
}

// ---------------------------------------------------------------- our own boxes

const Mine = union(enum) {
    space: struct { id: Hash, key: Hash, until: i64 },
    /// Letters, with the secret they are sealed with, from people in that server or with our code.
    letters: struct { secret: Hash, space: ?Hash = null },
};

// ---------------------------------------------------------------- chains

/// How many a server keeps, and a conversation between two people from each side.
const max_chains = 4;

pub fn newest(s: *const Space, mine: bool) ?*Chain {
    var best: ?*Chain = null;
    // Those without a time are kept for reading only.
    for (s.chains.items) |*c| if (c.mine == mine and (s.peer == null or c.made > 0) and (best == null or c.made > best.?.made)) {
        best = c;
    };
    return best;
}
/// What to write with: something the reader made, or else gets from us.
fn writer(s: *const Space) ?Chain {
    return (newest(s, false) orelse newest(s, true) orelse return null).*;
}

fn insert(s: *Space, c: Chain) !void {
    var count: usize = 0;
    var oldest: usize = 0;
    for (s.chains.items, 0..) |x, i| if (x.mine == c.mine) {
        if (count == 0 or x.made < s.chains.items[oldest].made) oldest = i;
        count += 1;
    };
    if (count >= max_chains) _ = s.chains.orderedRemove(oldest);
    try s.chains.append(gpa, c);
}

/// Makes sure there is a chain where it is up to us to make one.
pub fn prepare(n: *Node, s: *Space) !void {
    var c: Chain = .new(sys.now());
    if (s.peer != null) {
        if (newest(s, true) != null) return;
        c.mine = true;
    } else {
        if (s.chains.items.len > 0 or s.rules.owner == null or !std.mem.eql(u8, &s.rules.owner.?, &n.me.id())) return;
    }
    try learn(n, s, c);
    n.save();
}

/// Takes in a chain from somebody else, or one that was just made.
pub fn learn(n: *Node, s: *Space, from: Chain) !void {
    const now = sys.now();
    var c = from;
    c.made = @min(c.made, now);
    for (s.chains.items) |*x| if (std.mem.eql(u8, &x.name, &c.name) and x.mine == c.mine) {
        if (x.recover(c, now)) lookAgain(n);
        return;
    };
    try insert(s, c);
    lookAgain(n);
    if (s.peer == null) for (n.peers.items) |p| if (p.shares(s.id)) handOver(p, s.*, c);
}

fn handOver(p: *Peer, s: Space, c: Chain) void {
    Node.send(p, .{ .t = "chain", .space = &sys.hex(s.id), .item = &sys.hex(c.name), .data = &sys.hex(c.key), .id = c.day, .at = c.made });
}
/// Gives somebody who is there what they need for when they, or we, are not.
pub fn meet(p: *Peer, s: *Space) !void {
    if (s.peer == null) {
        for (s.chains.items) |c| handOver(p, s.*, c);
        return;
    }
    const own = newest(s, true);
    // One that never left the two of us is better than one from a letter.
    if (own == null or own.?.posted) {
        var c: Chain = .new(@max(sys.now(), if (own) |x| x.made + 1 else 0));
        c.mine = true;
        try insert(s, c);
    }
    handOver(p, s.*, newest(s, true).?.*);
}

/// What we could not open may open now, and what we could not write can be written.
fn lookAgain(n: *Node) void {
    n.mail.junk.clearRetainingCapacity();
    for (n.peers.items) |p| ask(n, p, false);
    n.relay.stale = true;
}

/// Forgets the keys of days whose mail is gone. Connected or not.
pub fn forget(n: *Node, now: i64) void {
    const today = chain.dayOf(now);
    var any = false;
    if (n.codes.forget(today -| chain.keep_days)) any = true;
    for (n.spaces.items) |s| for (s.chains.items) |*c| {
        if (c.forget(today -| chain.keep_days)) any = true;
    };
    for (n.people.values()) |*p| if (p.intro) |*c| {
        // We only write with these.
        if (c.forget(today -| 2)) any = true;
    };
    if (any) n.save();
}

/// Lets somebody who may be away know that we want to talk, and gives them our chain, in every
/// place where they look.
pub fn introduce(n: *Node, s: *Space) !void {
    const to = s.peer orelse return;
    if (n.people.get(to)) |p| if (p.door != null and p.intro != null) try write(n, s, codeSecret(p.door.?), p.intro.?);
    for (n.spaces.items) |*x| if (x.peer == null and n.isMember(x.id, to)) if (writer(x)) |c|
        try write(n, s, memberSecret(rules.access(x), to), c);
    n.save();
}
fn waiting(n: *Node, to: Hash) bool {
    for (n.mail.letters.items) |x| if (std.mem.eql(u8, &x.to, &to)) return true;
    return false;
}

/// What somebody can read who stole this folder and has everything a relay ever kept. For tests.
pub fn steal(n: *Node, a: Allocator, path: []const u8) !struct { items: usize, read: usize } {
    if (!@import("options").testing) return error.UnknownCommand;
    var s: Store = try .open(path, 1 << 40, 0);
    defer s.close();
    var items: usize = 0;
    var read: usize = 0;
    for (s.boxes.keys()) |tag| for (s.list(tag)) |item| {
        items += 1;
        const data = try s.read(a, tag, item.id) orelse continue;
        read += @intFromBool(opens(n, a, item.id, data));
    };
    return .{ .items = items, .read = read };
}
fn opens(n: *Node, a: Allocator, id: Hash, data: []const u8) bool {
    for (n.spaces.items) |*s| {
        for (s.chains.items) |c| {
            for (rules.keys(s, a) catch return false) |k| if (openEvent(a, k.key, c, s.id, id, data)) |_| return true else |_| {};
            if (openLetter(a, &n.me, memberSecret(rules.access(s), n.me.id()), c, data)) |_| return true else |_| {}
        }
    }
    return if (openLetter(a, &n.me, codeSecret(n.token()), n.codes, data)) |_| true else |_| false;
}

pub const State = struct {
    /// Only nodes that others can call keep things for them.
    store: ?Store = null,
    next_tidy: i64 = 0,
    boxes: std.AutoArrayHashMapUnmanaged(Hash, Mine) = .empty,
    digest: Hash = @splat(0),
    /// Items that turned out to be nothing for us.
    junk: std.AutoHashMapUnmanaged(Hash, void) = .empty,
    letters: std.ArrayList(Letter) = .empty,
};

pub fn start(n: *Node) !void {
    if (n.port == 0) return;
    const path = try std.fmt.allocPrint(gpa, "{s}/mail.log", .{n.dir});
    defer gpa.free(path);
    n.mail.store = try .open(path, n.mail_limit, sys.now());
}

/// Works out which boxes are ours, when conversations or the month have changed.
pub fn refresh(n: *Node) !void {
    const now = sys.now();
    const m = &n.mail;
    for (n.spaces.items) |*s| try prepare(n, s);
    m.boxes.clearRetainingCapacity();
    var period = periodOf(now - keep_ms);
    const token = codeSecret(n.token());
    while (period <= periodOf(now + 60 * 60 * 1000)) : (period += 1) {
        try m.boxes.put(gpa, boxTag(token, period), .{ .letters = .{ .secret = token } });
        for (n.spaces.items) |*s| {
            if (m.boxes.count() + 2 > max_boxes) break;
            var buf: [4096]u8 = undefined;
            var small: std.heap.FixedBufferAllocator = .init(&buf);
            for (rules.keys(s, small.allocator()) catch break) |k| if (k.until > now - keep_ms)
                try m.boxes.put(gpa, boxTag(k.key, period), .{ .space = .{ .id = s.id, .key = k.key, .until = k.until } });
            if (s.peer != null) continue;
            const secret = memberSecret(rules.access(s), n.me.id());
            try m.boxes.put(gpa, boxTag(secret, period), .{ .letters = .{ .secret = secret, .space = s.id } });
        }
    }
    // In an order that says nothing about what belongs together.
    m.boxes.sort(struct {
        keys: []const Hash,
        pub fn lessThan(s: @This(), a: usize, b: usize) bool {
            return std.mem.lessThan(u8, &s.keys[a], &s.keys[b]);
        }
    }{ .keys = m.boxes.keys() });
    var h = Blake3.init(.{});
    for (m.boxes.keys()) |x| h.update(&x);
    h.final(&m.digest);
    var i: usize = 0;
    while (i < m.letters.items.len) {
        if (now - m.letters.items[i].at < keep_ms) i += 1 else gpa.free(m.letters.swapRemove(i).data);
    }
    // They may never have been back while the last one was there.
    for (n.spaces.items) |*s| if (s.peer) |to| {
        if (newest(s, false) == null and !waiting(n, to) and !n.connected(to)) try introduce(n, s);
    };
}

/// Tells a relay which boxes to watch for us, or to stop.
pub fn ask(n: *Node, p: *Peer, open: bool) void {
    const digest = if (open) n.mail.digest else @as(Hash, @splat(0));
    if (std.mem.eql(u8, &p.asked, &digest)) return;
    p.asked = digest;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const out = a.alloc([]const u8, if (open) n.mail.boxes.count() else 0) catch return;
    if (open) for (out, n.mail.boxes.keys()) |*to, t| {
        to.* = a.dupe(u8, &sys.hex(t)) catch return;
    };
    Node.send(p, .{ .t = "boxes", .tags = out });
}

fn leave(p: *Peer, tag: Hash, id: Hash, data: []const u8) void {
    const enc = std.base64.standard.Encoder;
    const text = gpa.alloc(u8, enc.calcSize(data.len)) catch return;
    defer gpa.free(text);
    Node.send(p, .{ .t = "leave", .tag = &sys.hex(tag), .item = &sys.hex(id), .data = enc.encode(text, data) });
}

pub fn leaveLetters(n: *Node, p: *Peer) void {
    for (n.mail.letters.items) |x| leave(p, x.tag, x.id, x.data);
}

fn leaveEvent(n: *Node, p: *Peer, key: Hash, c: Chain, e: Event) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const relays = try std.mem.join(a, ",", try relay.mine(n, a));
    leave(p, boxTag(key, periodOf(e.at)), itemId(key, c, e.id), try sealEvent(a, key, c, sys.now(), e, relays));
}

/// Leaves something we just said for those who are away.
pub fn post(n: *Node, e: Event) void {
    const s = n.findSpace(e.space) orelse return;
    // Without a chain it waits until somebody gives us one.
    const c_ = writer(s) orelse return;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    for (rules.keys(s, arena.allocator()) catch return) |k| if (rules.belongs(s, k.key, e.at, e.body))
        for (n.peers.items) |p| if (p.told != 0) leaveEvent(n, p, k.key, c_, e) catch {};
}

fn write(n: *Node, s: *Space, secret: Hash, intro: Chain) !void {
    const to = s.peer.?;
    const own = newest(s, true) orelse return;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const now = sys.now();
    const data = try gpa.dupe(u8, try sealLetter(a, &n.me, to, secret, intro, own.*, now, try std.mem.join(a, ",", try relay.mine(n, a))));
    errdefer gpa.free(data);
    const letter: Letter = .{ .to = to, .tag = boxTag(secret, periodOf(now)), .id = sys.randomBytes(32), .data = data, .at = now };
    try n.mail.letters.append(gpa, letter);
    own.posted = true;
    for (n.peers.items) |p| if (p.told != 0) leave(p, letter.tag, letter.id, letter.data);
}

/// Works through what is in a box: takes what we lack and adds what is missing from us.
fn compare(n: *Node, p: *Peer, tag: Hash, ids: []const []const u8) !void {
    const mine = n.mail.boxes.get(tag) orelse return;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var there: std.AutoArrayHashMapUnmanaged(Hash, void) = .empty;
    for (ids) |x| try there.put(a, try sys.unhex(32, x), {});
    switch (mine) {
        .letters => {},
        .space => |box| {
            const id = box.id;
            const key = box.key;
            const s = n.findSpace(id) orelse return;
            const with = writer(s);
            const now = sys.now();
            const me = n.me.id();
            var own: usize = 0;
            var i = n.events.items.len;
            while (i > 0) {
                i -= 1;
                const e = n.events.items[i];
                if (!std.mem.eql(u8, &e.space, &id) or !std.mem.eql(u8, &boxTag(key, periodOf(e.at)), &tag) or !rules.belongs(s, key, e.at, e.body)) continue;
                const kept = if (with) |x| there.contains(itemId(key, x, e.id)) else true;
                for (s.chains.items) |x| _ = there.swapRemove(itemId(key, x, e.id));
                if (kept or !std.mem.eql(u8, &e.author, &me) or now - e.at >= keep_ms) continue;
                own += 1;
                if (own <= max_own) try leaveEvent(n, p, key, with.?, e);
            }
        },
    }
    for (there.keys()) |x| if (!n.mail.junk.contains(x)) try p.wanted.append(gpa, .{ .tag = tag, .item = x });
    if (p.awaiting == 0) try fetch(n, p);
}

fn fetch(n: *Node, p: *Peer) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var ids: std.ArrayList([]const u8) = .empty;
    var tag: ?Hash = null;
    while (p.wanted.items.len > 0 and ids.items.len < batch) {
        const w = p.wanted.items[p.wanted.items.len - 1];
        if (tag) |t| if (!std.mem.eql(u8, &t, &w.tag)) break;
        _ = p.wanted.pop();
        // Another relay may have been faster.
        if (n.mail.junk.contains(w.item)) continue;
        tag = w.tag;
        try ids.append(a, try a.dupe(u8, &sys.hex(w.item)));
    }
    p.awaiting = ids.items.len;
    if (tag) |t| Node.send(p, .{ .t = "fetch", .tag = &sys.hex(t), .ids = ids.items });
}

fn take(n: *Node, tag: Hash, id: Hash, data: []const u8) !void {
    const mine = n.mail.boxes.get(tag) orelse return;
    if (n.mail.junk.contains(id)) return;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // Whatever becomes of it, once is enough.
    try n.mail.junk.put(gpa, id, {});
    switch (mine) {
        .space => |box| {
            // Anything we have no chain for yet is looked at again when we get one.
            // We may have left a moment ago.
            const s = n.findSpace(box.id) orelse return;
            const got = for (s.chains.items) |x| {
                break openEvent(a, box.key, x, box.id, id, data) catch continue;
            } else return error.NoChain;
            // Whoever was removed still has the old key, but may not go on using it.
            if (got.event.at > box.until and !rules.bringsKey(got.event.body)) return error.Refused;
            if (rules.banned(s, n.me.id()) and !rules.isRule(got.event.body)) {
                _ = n.mail.junk.remove(id);
                return error.Banned;
            }
            try n.receiveMail(got.event, got.relays);
        },
        .letters => |box| {
            const intros = if (box.space) |x| (n.findSpace(x) orelse return).chains.items else (&n.codes)[0..1];
            const got = for (intros) |x| {
                break openLetter(a, &n.me, box.secret, x, data) catch continue;
            } else return error.NoChain;
            try n.receiveLetter(got.from, got.relays, got.given);
        },
    }
}

// ---------------------------------------------------------------- both sides of the talk

/// Handles messages about boxes, with the lock held. Returns false if it is not one.
pub fn handle(n: *Node, p: *Peer, w: nodes.Wire) !bool {
    const is = struct {
        fn is(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
    }.is;
    const dec = std.base64.standard.Decoder;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    if (is(w.t, "stock") and p.link.outgoing) {
        if (w.ids.len > max_box_items) return error.TooLong;
        try compare(n, p, try sys.unhex(32, w.tag), w.ids);
        return true;
    }
    if (is(w.t, "mail") and p.link.outgoing) {
        const data = try a.alloc(u8, try dec.calcSizeForSlice(w.data));
        try dec.decode(data, w.data);
        if (data.len > 0) take(n, try sys.unhex(32, w.tag), try sys.unhex(32, w.item), data) catch |e| std.log.info("skipping mail: {t}", .{e});
        if (w.more and p.awaiting > 0) {
            p.awaiting -= 1;
            if (p.awaiting == 0) try fetch(n, p);
        }
        return true;
    }
    const known = for ([_][]const u8{ "boxes", "leave", "fetch" }) |x| {
        if (is(w.t, x)) break true;
    } else false;
    if (!known or p.link.outgoing) return false;
    const store = if (n.mail.store) |*s| s else return true;
    if (is(w.t, "boxes")) {
        if (w.tags.len > max_boxes) return error.TooLong;
        var old = p.boxes;
        defer old.deinit(gpa);
        p.boxes = .empty;
        for (w.tags) |x| {
            const tag = try sys.unhex(32, x);
            try p.boxes.put(gpa, tag, {});
            if (old.contains(tag)) continue;
            const items = store.list(tag);
            const ids = try a.alloc([]const u8, items.len);
            for (ids, items) |*to, item| to.* = try a.dupe(u8, &sys.hex(item.id));
            Node.send(p, .{ .t = "stock", .tag = x, .ids = ids });
        }
        return true;
    }
    const tag = try sys.unhex(32, w.tag);
    if (is(w.t, "leave")) {
        // Enough for anybody who writes, not for somebody who wants to fill the disk.
        const elapsed: u64 = @intCast(@max(0, sys.now() - p.since));
        p.left += w.data.len;
        if (p.left > (32 << 20) + elapsed * 20) return true;
        const data = try a.alloc(u8, try dec.calcSizeForSlice(w.data));
        try dec.decode(data, w.data);
        const fresh = store.put(tag, try sys.unhex(32, w.item), data, sys.now()) catch |e| {
            std.log.info("not keeping mail: {t}", .{e});
            return true;
        };
        if (fresh) for (n.peers.items) |x| if (x != p and x.boxes.contains(tag))
            Node.send(x, .{ .t = "mail", .tag = w.tag, .item = w.item, .data = w.data });
        return true;
    }
    if (w.ids.len > batch) return error.TooLong;
    for (w.ids) |x| {
        const data = (store.read(a, tag, try sys.unhex(32, x)) catch null) orelse "";
        const text = try a.alloc(u8, std.base64.standard.Encoder.calcSize(data.len));
        Node.send(p, .{ .t = "mail", .tag = w.tag, .item = x, .data = std.base64.standard.Encoder.encode(text, data), .more = true });
    }
    return true;
}

pub fn tick(n: *Node) void {
    const now = sys.now();
    if (n.mail.next_tidy > now) return;
    n.mail.next_tidy = now + 60 * 60 * 1000;
    forget(n, now);
    if (n.mail.store) |*s| s.tidy(now) catch |e| std.log.err("could not tidy up mail: {t}", .{e});
}

// ---------------------------------------------------------------- tests

test "a relay keeps things across restarts, once, and not for ever" {
    const path = try sys.temporary("mail");
    defer gpa.free(path);
    defer sys.unlink(path);
    const a, const b = .{ @as(Hash, @splat(1)), @as(Hash, @splat(2)) };
    var s: Store = try .open(path, 1 << 20, 0);
    try std.testing.expect(try s.put(a, a, "first", 1000));
    try std.testing.expect(!try s.put(a, a, "again", 1000));
    try std.testing.expect(try s.put(a, b, "second", 5000));
    try std.testing.expect(try s.put(b, b, "elsewhere", 5000));
    // Cut the last one short, as a crash would.
    try sys.cutFile(s.fd, s.end - 3);
    s.close();
    s = try .open(path, 1 << 20, 6000);
    try std.testing.expectEqual(2, s.list(a).len);
    try std.testing.expectEqual(0, s.list(b).len);
    const back = (try s.read(gpa, a, b)).?;
    defer gpa.free(back);
    try std.testing.expectEqualStrings("second", back);
    try std.testing.expect(try s.put(b, b, "elsewhere", 6000));
    try s.tidy(1000 + keep_ms);
    try std.testing.expectEqual(1, s.list(a).len);
    s.close();
    s = try .open(path, 1 << 20, 5000 + keep_ms);
    defer s.close();
    try std.testing.expectEqual(0, s.list(a).len);
    try std.testing.expectEqual(1, s.list(b).len);
    s.max = 100;
    try std.testing.expectError(error.Full, s.put(a, a, "no room", 0));
}

test "an old file shrinks and keeps what is still wanted" {
    const path = try sys.temporary("mail");
    defer gpa.free(path);
    defer sys.unlink(path);
    var s: Store = try .open(path, 1 << 30, 0);
    defer s.close();
    const big: [30_000]u8 = @splat(7);
    for (0..60) |i| _ = try s.put(@splat(1), @splat(@intCast(i)), &big, 0);
    _ = try s.put(@splat(2), @splat(9), "keep me", keep_ms);
    try s.tidy(keep_ms);
    try std.testing.expect(s.end < 1000);
    const back = (try s.read(gpa, @splat(2), @splat(9))).?;
    defer gpa.free(back);
    try std.testing.expectEqualStrings("keep me", back);
}

test "only members can open what is left for them" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const me: noise.Identity = try .fromSeed(@splat(4));
    const key, const space = .{ @as(Hash, @splat(8)), @as(Hash, @splat(1)) };
    const e = try Event.create(&me, space, 1000, "{\"t\":\"msg\",\"text\":\"hi\"}");
    const now: i64 = 20_000 * 24 * 60 * 60 * 1000;
    var c: Chain = .new(now);
    const id = itemId(key, c, e.id);
    const sealed = try sealEvent(a, key, c, now, e, "relay.example.org:47110");
    const got = try openEvent(a, key, c, space, id, sealed);
    try std.testing.expectEqualStrings(e.body, got.event.body);
    try std.testing.expectEqualStrings("relay.example.org:47110", got.relays);
    try std.testing.expectError(error.Damaged, openEvent(a, @splat(9), c, space, id, sealed));
    try std.testing.expectError(error.Damaged, openEvent(a, key, .new(now), space, id, sealed));
    try std.testing.expectError(error.Damaged, openEvent(a, key, c, space, @splat(0), sealed));
    // Short messages all look alike.
    const other = try Event.create(&me, space, 1000, "{\"t\":\"msg\",\"text\":\"a bit longer\"}");
    try std.testing.expectEqual(sealed.len, (try sealEvent(a, key, c, now, other, "relay.example.org:47110")).len);
    // A month later not even members can.
    _ = c.forget(20_001);
    try std.testing.expectError(error.Forgotten, openEvent(a, key, c, space, id, sealed));
}

test "a letter shows its writer to its reader only" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const ana: noise.Identity = try .fromSeed(@splat(4));
    const ben: noise.Identity = try .fromSeed(@splat(5));
    const secret = codeSecret(@splat(3));
    const now: i64 = 20_000 * 24 * 60 * 60 * 1000;
    var intro: Chain = .new(now);
    const own: Chain = .new(now);
    const data = try sealLetter(a, &ana, ben.id(), secret, intro, own, now, "relay.example.org:1");
    const got = try openLetter(a, &ben, secret, intro, data);
    try std.testing.expectEqual(own, got.given);
    try std.testing.expectEqual(ana.id(), got.from);
    try std.testing.expectEqualStrings("relay.example.org:1", got.relays);
    try std.testing.expectError(error.Damaged, openLetter(a, &ana, secret, intro, data));
    try std.testing.expectError(error.Damaged, openLetter(a, &ben, codeSecret(@splat(2)), intro, data));
    try std.testing.expectError(error.Damaged, openLetter(a, &ben, secret, own, data));
    _ = intro.forget(20_001);
    try std.testing.expectError(error.Forgotten, openLetter(a, &ben, secret, intro, data));
}
