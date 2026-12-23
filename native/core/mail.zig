//! Messages for people who are not there at the moment.
//!
//! Everything said is also left, sealed, at the relays where people meet. Each conversation has
//! a box there, under a tag that changes monthly and that only its members can work out. Whoever
//! was away looks into their boxes on coming back. A relay sees how much is in a box and when,
//! but not whose it is, who wrote it or what it says.
const std = @import("std");
const c = std.c;
const sys = @import("sys.zig");
const net = @import("net.zig");
const noise = @import("noise.zig");
const relay = @import("relay.zig");
const nodes = @import("node.zig");
const rules = @import("rules.zig");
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
    fd: c.fd_t,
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
            if (c.pread(s.fd, &head, head_len, @intCast(s.end)) != head_len) break;
            const len = std.mem.readInt(u32, head[72..76], .little);
            var last: [1]u8 = undefined;
            // A crash can cut the last item short.
            if (len == 0 or len > max_item or c.pread(s.fd, &last, 1, @intCast(s.end + head_len + len - 1)) != 1) break;
            const at = std.mem.readInt(i64, head[64..72], .little);
            if (now - at < keep_ms) try s.index(head[0..32].*, .{ .id = head[32..64].*, .at = at, .offset = s.end + head_len, .len = len });
            s.end += head_len + len;
        }
        if (c.ftruncate(s.fd, @intCast(s.end)) != 0) return error.WriteFailed;
        try s.tidy(now);
        return s;
    }

    fn openFile(z: [:0]const u8, fresh: bool) !c.fd_t {
        const fd = c.open(z, .{ .ACCMODE = .RDWR, .CREAT = true, .TRUNC = fresh, .CLOEXEC = true }, @as(c_uint, 0o600));
        return if (fd < 0) error.CannotWrite else fd;
    }

    pub fn close(s: *Store) void {
        _ = c.close(s.fd);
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
        if (c.pwrite(s.fd, bytes.ptr, bytes.len, @intCast(at)) != bytes.len) return error.WriteFailed;
    }

    pub fn read(s: *Store, a: Allocator, tag: Hash, id: Hash) !?[]u8 {
        for (s.list(tag)) |x| if (std.mem.eql(u8, &x.id, &id)) {
            const out = try a.alloc(u8, x.len);
            if (c.pread(s.fd, out.ptr, out.len, @intCast(x.offset)) != out.len) return error.ReadFailed;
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
        if (c.rename(temporary, s.path) != 0) return error.RenameFailed;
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
fn itemId(key: Hash, event: Hash) Hash {
    return keyed(key, "quikk/mail/id/v1", &.{&event});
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

fn sealEvent(a: Allocator, key: Hash, e: Event, relays: []const u8) ![]u8 {
    var numbers: [12]u8 = undefined;
    std.mem.writeInt(i64, numbers[0..8], e.at, .little);
    std.mem.writeInt(u16, numbers[8..10], @intCast(e.body.len), .little);
    std.mem.writeInt(u16, numbers[10..12], @intCast(relays.len), .little);
    const plain = try padded(a, &.{ &e.author, &e.sig, &numbers, e.body, relays });
    return seal(a, noise.derive(key, "quikk/mail/key/v1"), itemId(key, e.id), plain);
}

fn openEvent(a: Allocator, key: Hash, space: Hash, id: Hash, sealed: []const u8) !struct { event: Event, relays: []const u8 } {
    const x = try unseal(a, noise.derive(key, "quikk/mail/key/v1"), id, sealed);
    if (x.len < 108) return error.Damaged;
    const at = std.mem.readInt(i64, x[96..104], .little);
    const body_len: usize = std.mem.readInt(u16, x[104..106], .little);
    const relays_len: usize = std.mem.readInt(u16, x[106..108], .little);
    if (x.len < 108 + body_len + relays_len) return error.Damaged;
    const e = Event.rebuild(space, x[0..32].*, at, x[108..][0..body_len], x[32..96].*);
    if (!std.mem.eql(u8, &itemId(key, e.id), &id)) return error.Damaged;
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

fn letterProof(to: Hash, public: Hash, secret: Hash, relays: []const u8) Hash {
    return keyed(secret, "quikk/letter/v1", &.{ &to, &public, relays });
}

fn sealLetter(a: Allocator, me: *const noise.Identity, to: Hash, secret: Hash, relays: []const u8) ![]u8 {
    const once: X25519.KeyPair = .generateDeterministic(sys.randomBytes(32));
    const shared = try X25519.scalarmult(once.secret_key, try X25519.publicKeyFromEd25519(try .fromBytes(to)));
    const sig = (try me.sign.sign(&letterProof(to, once.public_key, secret, relays), null)).toBytes();
    var len: [2]u8 = undefined;
    std.mem.writeInt(u16, &len, @intCast(relays.len), .little);
    const plain = try padded(a, &.{ &me.id(), &sig, &len, relays });
    const sealed = try seal(a, keyed(shared, "quikk/letter/key/v1", &.{&secret}), once.public_key, plain);
    return std.mem.concat(a, u8, &.{ &once.public_key, sealed });
}

fn openLetter(a: Allocator, me: *const noise.Identity, secret: Hash, data: []const u8) !struct { from: Hash, relays: []const u8 } {
    if (data.len < 32) return error.Damaged;
    const public = data[0..32].*;
    const mine: X25519.KeyPair = try .fromEd25519(me.sign);
    const shared = try X25519.scalarmult(mine.secret_key, public);
    const x = try unseal(a, keyed(shared, "quikk/letter/key/v1", &.{&secret}), public, data[32..]);
    if (x.len < 98) return error.Damaged;
    const len: usize = std.mem.readInt(u16, x[96..98], .little);
    if (x.len < 98 + len) return error.Damaged;
    const relays = x[98..][0..len];
    const from = x[0..32].*;
    try Ed25519.Signature.fromBytes(x[32..96].*).verifyStrict(&letterProof(me.id(), public, secret, relays), try .fromBytes(from));
    return .{ .from = from, .relays = relays };
}

// ---------------------------------------------------------------- our own boxes

const Mine = union(enum) {
    space: struct { id: Hash, key: Hash, until: i64 },
    /// Letters, with the secret they are sealed with.
    letters: Hash,
};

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
    m.boxes.clearRetainingCapacity();
    var period = periodOf(now - keep_ms);
    const token = codeSecret(n.token());
    while (period <= periodOf(now + 60 * 60 * 1000)) : (period += 1) {
        try m.boxes.put(gpa, boxTag(token, period), .{ .letters = token });
        for (n.spaces.items) |*s| {
            if (m.boxes.count() + 2 > max_boxes) break;
            var buf: [4096]u8 = undefined;
            var small: std.heap.FixedBufferAllocator = .init(&buf);
            for (rules.keys(s, small.allocator()) catch break) |k| if (k.until > now - keep_ms)
                try m.boxes.put(gpa, boxTag(k.key, period), .{ .space = .{ .id = s.id, .key = k.key, .until = k.until } });
            if (s.peer != null) continue;
            const secret = memberSecret(rules.access(s), n.me.id());
            try m.boxes.put(gpa, boxTag(secret, period), .{ .letters = secret });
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

fn leaveEvent(n: *Node, p: *Peer, key: Hash, e: Event) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const relays = try std.mem.join(a, ",", try relay.mine(n, a));
    leave(p, boxTag(key, periodOf(e.at)), itemId(key, e.id), try sealEvent(a, key, e, relays));
}

/// Leaves something we just said for those who are away.
pub fn post(n: *Node, e: Event) void {
    const s = n.findSpace(e.space) orelse return;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    for (rules.keys(s, arena.allocator()) catch return) |k| if (rules.belongs(s, k.key, e.at, e.body))
        for (n.peers.items) |p| if (p.told != 0) leaveEvent(n, p, k.key, e) catch {};
}

/// Lets somebody who may be away know that we want to talk.
pub fn write(n: *Node, to: Hash, secret: Hash) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try gpa.dupe(u8, try sealLetter(a, &n.me, to, secret, try std.mem.join(a, ",", try relay.mine(n, a))));
    errdefer gpa.free(data);
    const now = sys.now();
    const letter: Letter = .{ .to = to, .tag = boxTag(secret, periodOf(now)), .id = sys.randomBytes(32), .data = data, .at = now };
    try n.mail.letters.append(gpa, letter);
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
            const s = n.findSpace(id).?;
            const now = sys.now();
            const me = n.me.id();
            var own: usize = 0;
            var i = n.events.items.len;
            while (i > 0) {
                i -= 1;
                const e = n.events.items[i];
                if (!std.mem.eql(u8, &e.space, &id) or !std.mem.eql(u8, &boxTag(key, periodOf(e.at)), &tag) or !rules.belongs(s, key, e.at, e.body)) continue;
                if (there.swapRemove(itemId(key, e.id)) or !std.mem.eql(u8, &e.author, &me) or now - e.at >= keep_ms) continue;
                own += 1;
                if (own <= max_own) try leaveEvent(n, p, key, e);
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
            const got = try openEvent(a, box.key, box.id, id, data);
            // Whoever was removed still has the old key, but may not go on using it.
            if (got.event.at > box.until and !rules.bringsKey(got.event.body)) return error.Refused;
            if (rules.banned(n.findSpace(box.id).?, n.me.id()) and !rules.isRule(got.event.body)) {
                _ = n.mail.junk.remove(id);
                return error.Banned;
            }
            try n.receiveMail(got.event, got.relays);
        },
        .letters => |secret| {
            const got = try openLetter(a, &n.me, secret, data);
            try n.receiveLetter(got.from, got.relays);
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
    if (n.mail.store) |*s| s.tidy(now) catch |e| std.log.err("could not tidy up mail: {t}", .{e});
}

// ---------------------------------------------------------------- tests

test "a relay keeps things across restarts, once, and not for ever" {
    const path = try std.fmt.allocPrintSentinel(gpa, "/tmp/quikk-mail-{s}", .{&sys.hex(sys.randomBytes(8))}, 0);
    defer gpa.free(path);
    defer _ = c.unlink(path);
    const a, const b = .{ @as(Hash, @splat(1)), @as(Hash, @splat(2)) };
    var s: Store = try .open(path, 1 << 20, 0);
    try std.testing.expect(try s.put(a, a, "first", 1000));
    try std.testing.expect(!try s.put(a, a, "again", 1000));
    try std.testing.expect(try s.put(a, b, "second", 5000));
    try std.testing.expect(try s.put(b, b, "elsewhere", 5000));
    // Cut the last one short, as a crash would.
    _ = c.ftruncate(s.fd, @intCast(s.end - 3));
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
    const path = try std.fmt.allocPrintSentinel(gpa, "/tmp/quikk-mail-{s}", .{&sys.hex(sys.randomBytes(8))}, 0);
    defer gpa.free(path);
    defer _ = c.unlink(path);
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
    const id = itemId(key, e.id);
    const sealed = try sealEvent(a, key, e, "relay.example.org:47110");
    const got = try openEvent(a, key, space, id, sealed);
    try std.testing.expectEqualStrings(e.body, got.event.body);
    try std.testing.expectEqualStrings("relay.example.org:47110", got.relays);
    try std.testing.expectError(error.Damaged, openEvent(a, @splat(9), space, id, sealed));
    try std.testing.expectError(error.Damaged, openEvent(a, key, space, @splat(0), sealed));
    // Short messages all look alike.
    const other = try Event.create(&me, space, 1000, "{\"t\":\"msg\",\"text\":\"a bit longer\"}");
    try std.testing.expectEqual(sealed.len, (try sealEvent(a, key, other, "relay.example.org:47110")).len);
}

test "a letter shows its writer to its reader only" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const ana: noise.Identity = try .fromSeed(@splat(4));
    const ben: noise.Identity = try .fromSeed(@splat(5));
    const secret = codeSecret(@splat(3));
    const data = try sealLetter(a, &ana, ben.id(), secret, "relay.example.org:1");
    const got = try openLetter(a, &ben, secret, data);
    try std.testing.expectEqual(ana.id(), got.from);
    try std.testing.expectEqualStrings("relay.example.org:1", got.relays);
    try std.testing.expectError(error.Damaged, openLetter(a, &ana, secret, data));
    try std.testing.expectError(error.Damaged, openLetter(a, &ben, codeSecret(@splat(2)), data));
}
