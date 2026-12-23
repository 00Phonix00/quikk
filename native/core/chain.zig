//! The identity chain. It holds three kinds of record and nothing else:
//!
//!   enrol    adds an anonymous key to the crowd
//!   certify  ties a handle to an identity key, signed by "someone in the crowd"
//!   revoke   retires an identity for good
//!
//! Messages never touch it, and there is no coin.
const std = @import("std");
const sys = @import("sys.zig");
const ring = @import("ring.zig");
const Blake3 = std.crypto.hash.Blake3;
const Ed25519 = std.crypto.sign.Ed25519;
const gpa = sys.gpa;

pub const Hash = [32]u8;
/// A certificate hides among this many enrolments, or all of them while there are fewer.
pub const ring_size = 8;
/// Average number of tries for one block is 2^work_bits.
pub const work_bits = 8;
pub const max_txs = 64;
pub const max_blocks = 200_000;
const max_clock_skew_ms = 2 * 60 * 60 * 1000;

pub const Tag = enum(u8) { enrol = 1, certify = 2, revoke = 3, _ };

pub const Tx = union(enum) {
    enrol: struct { key: Hash, proof: [64]u8 },
    certify: struct { id: Hash, handle: []const u8, image: Hash, members: []const Hash, first: Hash, s: []const Hash, sig: [64]u8 },
    revoke: struct { id: Hash, sig: [64]u8 },
};

const enrol_context = "quikk/chain/enrol/v1";
const revoke_context = "quikk/chain/revoke/v1";

/// The four digits after somebody's name. They come from the identity key, so nobody picks
/// them freely, and several people can share a name.
pub fn tagOf(id: Hash) [4]u8 {
    var out: [4]u8 = undefined;
    _ = std.fmt.bufPrint(&out, "{d:0>4}", .{std.mem.readInt(u32, id[0..4], .big) % 10_000}) catch unreachable;
    return out;
}

pub fn validName(name: []const u8) bool {
    if (name.len < 2 or name.len > 20) return false;
    for (name) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_') return false;
    return true;
}

/// A handle is `name#0000`, with the digits that belong to `id`.
pub fn validHandle(h: []const u8, id: Hash) bool {
    if (h.len < 7) return false;
    const cut = h.len - 5;
    return validName(h[0..cut]) and h[cut] == '#' and std.mem.eql(u8, h[cut + 1 ..], &tagOf(id));
}

/// Names that differ only in capitals look alike, so they count as the same.
const AnyCase = struct {
    pub fn hash(_: AnyCase, s: []const u8) u64 {
        var h = std.hash.Wyhash.init(0);
        for (s) |ch| h.update(&.{std.ascii.toLower(ch)});
        return h.final();
    }
    pub fn eql(_: AnyCase, a: []const u8, b: []const u8) bool {
        return std.ascii.eqlIgnoreCase(a, b);
    }
};
fn AnyCaseMap(comptime V: type) type {
    return std.HashMapUnmanaged([]const u8, V, AnyCase, 80);
}

const Reader = struct {
    bytes: []const u8,
    fn take(r: *Reader, n: usize) ![]const u8 {
        if (r.bytes.len < n) return error.Truncated;
        defer r.bytes = r.bytes[n..];
        return r.bytes[0..n];
    }
    fn array(r: *Reader, comptime n: usize) ![n]u8 {
        return (try r.take(n))[0..n].*;
    }
    fn hashes(r: *Reader, n: usize) ![]const Hash {
        return std.mem.bytesAsSlice(Hash, try r.take(n * 32));
    }
};

/// The result points into `bytes`.
pub fn decode(bytes: []const u8) !Tx {
    var r: Reader = .{ .bytes = bytes };
    const tx: Tx = switch (@as(Tag, @enumFromInt((try r.take(1))[0]))) {
        .enrol => .{ .enrol = .{ .key = try r.array(32), .proof = try r.array(64) } },
        .certify => blk: {
            const id = try r.array(32);
            const handle = try r.take((try r.take(1))[0]);
            const image = try r.array(32);
            const n = (try r.take(1))[0];
            if (n == 0 or n > ring.max_ring) return error.BadRing;
            break :blk .{ .certify = .{
                .id = id,
                .handle = handle,
                .image = image,
                .members = try r.hashes(n),
                .first = try r.array(32),
                .s = try r.hashes(n),
                .sig = try r.array(64),
            } };
        },
        .revoke => .{ .revoke = .{ .id = try r.array(32), .sig = try r.array(64) } },
        _ => return error.UnknownRecord,
    };
    if (r.bytes.len != 0) return error.TrailingBytes;
    return tx;
}

/// What the ring signs: everything up to and including the ring itself.
fn certifyPrefix(bytes: []const u8, tx: anytype) []const u8 {
    return bytes[0 .. 1 + 32 + 1 + tx.handle.len + 32 + 1 + tx.members.len * 32];
}

/// Checks everything that does not depend on the rest of the chain.
pub fn checkTx(bytes: []const u8) !Tx {
    const tx = try decode(bytes);
    switch (tx) {
        .enrol => |t| try ring.checkProof(t.key, enrol_context, t.proof),
        .certify => |t| {
            if (!validHandle(t.handle, t.id)) return error.BadHandle;
            for (t.members, 0..) |a, i| for (t.members[0..i]) |b| {
                if (std.mem.eql(u8, &a, &b)) return error.BadRing;
            };
            try ring.verify(t.members, t.image, certifyPrefix(bytes, t), t.first, t.s);
            try Ed25519.Signature.fromBytes(t.sig).verifyStrict(bytes[0 .. bytes.len - 64], try .fromBytes(t.id));
        },
        .revoke => |t| {
            var msg: [revoke_context.len + 32]u8 = undefined;
            @memcpy(msg[0..revoke_context.len], revoke_context);
            @memcpy(msg[revoke_context.len..], &t.id);
            try Ed25519.Signature.fromBytes(t.sig).verifyStrict(&msg, try .fromBytes(t.id));
        },
    }
    return tx;
}

pub fn makeEnrol(key: ring.Key) ![]u8 {
    var out: [97]u8 = undefined;
    out[0] = @intFromEnum(Tag.enrol);
    out[1..33].* = key.public;
    out[33..97].* = try key.prove(enrol_context);
    return gpa.dupe(u8, &out);
}

pub fn makeRevoke(id: Ed25519.KeyPair) ![]u8 {
    var out: [97]u8 = undefined;
    out[0] = @intFromEnum(Tag.revoke);
    out[1..33].* = id.public_key.toBytes();
    out[33..97].* = (try id.sign(&(revoke_context.* ++ id.public_key.toBytes()), null)).toBytes();
    return gpa.dupe(u8, &out);
}

pub const Cert = struct { handle: []const u8, height: u32, crowd: u8 };

/// What the chain adds up to. Rebuilt from the blocks, never trusted from disk.
pub const State = struct {
    enrolled: std.AutoArrayHashMapUnmanaged(Hash, u32) = .empty,
    images: std.AutoHashMapUnmanaged(Hash, void) = .empty,
    handles: AnyCaseMap(Hash) = .empty,
    certs: std.AutoArrayHashMapUnmanaged(Hash, Cert) = .empty,
    revoked: std.AutoArrayHashMapUnmanaged(Hash, void) = .empty,

    pub fn deinit(s: *State) void {
        s.enrolled.deinit(gpa);
        s.images.deinit(gpa);
        s.handles.deinit(gpa);
        for (s.certs.values()) |v| gpa.free(v.handle);
        s.certs.deinit(gpa);
        s.revoked.deinit(gpa);
        s.* = .{};
    }

    /// Whether a record is allowed at `height`. Assumes `checkTx` already passed.
    pub fn allows(s: *const State, tx: Tx, height: u32) !void {
        switch (tx) {
            .enrol => |t| if (s.enrolled.contains(t.key)) return error.AlreadyEnrolled,
            .certify => |t| {
                if (s.images.contains(t.image)) return error.EnrolmentAlreadyUsed;
                if (s.handles.contains(t.handle)) return error.HandleTaken;
                if (s.certs.contains(t.id)) return error.AlreadyCertified;
                if (s.revoked.contains(t.id)) return error.Revoked;
                var eligible: usize = 0;
                for (s.enrolled.values()) |h| eligible += @intFromBool(h < height);
                for (t.members) |m| {
                    const at = s.enrolled.get(m) orelse return error.UnknownRingMember;
                    if (at >= height) return error.UnknownRingMember;
                }
                // A new enrolment may land while a certificate is waiting, so a ring that was
                // full when it was made stays valid as long as it uses the standard size or
                // misses at most half of a still-small crowd.
                if (t.members.len > ring_size) return error.BadRing;
                if (t.members.len < @min(ring_size, (eligible + 1) / 2)) return error.CrowdTooSmall;
            },
            .revoke => |t| {
                if (!s.certs.contains(t.id)) return error.NotCertified;
                if (s.revoked.contains(t.id)) return error.Revoked;
            },
        }
    }

    pub fn apply(s: *State, tx: Tx, height: u32) !void {
        try s.allows(tx, height);
        switch (tx) {
            .enrol => |t| try s.enrolled.put(gpa, t.key, height),
            .certify => |t| {
                const handle = try gpa.dupe(u8, t.handle);
                try s.images.put(gpa, t.image, {});
                try s.handles.put(gpa, handle, t.id);
                try s.certs.put(gpa, t.id, .{ .handle = handle, .height = height, .crowd = @intCast(t.members.len) });
            },
            .revoke => |t| try s.revoked.put(gpa, t.id, {}),
        }
    }

    /// Builds a certificate that hides `key` among random other enrolments.
    pub fn makeCertify(s: *const State, key: ring.Key, id: Ed25519.KeyPair, handle: []const u8) ![]u8 {
        if (!validHandle(handle, id.public_key.toBytes())) return error.BadHandle;
        if (!s.enrolled.contains(key.public)) return error.NotEnrolled;
        const all = try gpa.dupe(Hash, s.enrolled.keys());
        defer gpa.free(all);
        for (all, 0..) |k, i| if (std.mem.eql(u8, &k, &key.public)) std.mem.swap(Hash, &all[0], &all[i]);
        const n = @min(ring_size, all.len);
        for (1..n) |i| std.mem.swap(Hash, &all[i], &all[i + pick(all.len - i)]);
        const members = all[0..n];
        // Sorted, so the position says nothing about who signed.
        std.mem.sort(Hash, members, {}, struct {
            fn less(_: void, a: Hash, b: Hash) bool {
                return std.mem.lessThan(u8, &a, &b);
            }
        }.less);

        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        try out.append(gpa, @intFromEnum(Tag.certify));
        try out.appendSlice(gpa, &id.public_key.toBytes());
        try out.append(gpa, @intCast(handle.len));
        try out.appendSlice(gpa, handle);
        try out.appendSlice(gpa, &try key.image());
        try out.append(gpa, @intCast(n));
        for (members) |*m| try out.appendSlice(gpa, m);
        var scalars: [ring_size]Hash = undefined;
        const first = try ring.sign(key, members, out.items, scalars[0..n]);
        try out.appendSlice(gpa, &first);
        for (scalars[0..n]) |*x| try out.appendSlice(gpa, x);
        try out.appendSlice(gpa, &(try id.sign(out.items, null)).toBytes());
        return out.toOwnedSlice(gpa);
    }
};

/// An unbiased random index below `n`.
fn pick(n: usize) usize {
    const limit = std.math.maxInt(u64) - std.math.maxInt(u64) % n;
    while (true) {
        const x = std.mem.readInt(u64, &sys.randomBytes(8), .little);
        if (x < limit) return @intCast(x % n);
    }
}

pub const Block = struct {
    height: u32,
    prev: Hash,
    time: i64,
    nonce: u64 = 0,
    txs: []const []const u8,

    pub fn clone(b: Block) !Block {
        const txs = try gpa.alloc([]const u8, b.txs.len);
        for (txs, b.txs) |*to, from| to.* = try gpa.dupe(u8, from);
        var out = b;
        out.txs = txs;
        return out;
    }

    pub fn deinit(b: Block) void {
        for (b.txs) |t| gpa.free(t);
        gpa.free(b.txs);
    }

    fn header(b: Block) [84]u8 {
        var h = Blake3.init(.{});
        h.update("quikk/chain/records/v1");
        for (b.txs) |t| {
            var one: Hash = undefined;
            Blake3.hash(t, &one, .{});
            h.update(&one);
        }
        var out: [84]u8 = undefined;
        std.mem.writeInt(u32, out[0..4], b.height, .little);
        out[4..36].* = b.prev;
        h.final(out[36..68]);
        std.mem.writeInt(i64, out[68..76], b.time, .little);
        std.mem.writeInt(u64, out[76..84], b.nonce, .little);
        return out;
    }

    pub fn hash(b: Block) Hash {
        var out: Hash = undefined;
        Blake3.hash(&b.header(), &out, .{});
        return out;
    }

    /// Memory-hard work (scrypt, 1 MiB), so ordinary computers stay competitive.
    fn work(head: *const [84]u8) !bool {
        var out: [32]u8 = undefined;
        try std.crypto.pwhash.scrypt.kdf(gpa, &out, head, "quikk/chain/work/v1", .{ .ln = 10, .r = 8, .p = 1 });
        return std.mem.readInt(u256, &out, .big) >> (256 - work_bits) == 0;
    }

    /// Finds the nonce. Gives up when `stop` says so.
    pub fn mine(b: *Block, stop: anytype) !bool {
        var head = b.header();
        b.nonce = std.mem.readInt(u64, &sys.randomBytes(8), .little);
        while (!stop.should()) : (b.nonce +%= 1) {
            std.mem.writeInt(u64, head[76..84], b.nonce, .little);
            if (try work(&head)) return true;
        }
        return false;
    }
};

pub const genesis: Hash = blk: {
    @setEvalBranchQuota(100_000);
    break :blk "quikk identity chain, genesis v1".*;
};

pub const Chain = struct {
    blocks: std.ArrayList(Block) = .empty,
    state: State = .{},

    pub fn deinit(c: *Chain) void {
        for (c.blocks.items) |b| b.deinit();
        c.blocks.deinit(gpa);
        c.state.deinit();
        c.* = .{};
    }

    pub fn height(c: *const Chain) u32 {
        return @intCast(c.blocks.items.len);
    }

    pub fn tip(c: *const Chain) Hash {
        return if (c.blocks.items.len == 0) genesis else c.blocks.items[c.blocks.items.len - 1].hash();
    }

    /// Checks a block completely and adds a copy. On error the chain must be thrown away.
    pub fn push(c: *Chain, b: Block) !void {
        if (b.height != c.height() + 1 or b.height > max_blocks) return error.WrongHeight;
        if (!std.mem.eql(u8, &b.prev, &c.tip())) return error.WrongParent;
        if (b.txs.len == 0 or b.txs.len > max_txs) return error.WrongRecordCount;
        if (b.time > sys.now() + max_clock_skew_ms) return error.FromTheFuture;
        if (c.blocks.items.len > 0 and b.time < c.blocks.items[c.blocks.items.len - 1].time) return error.TimeWentBack;
        if (!try Block.work(&b.header())) return error.NotEnoughWork;
        for (b.txs) |t| try c.state.apply(try checkTx(t), b.height);
        const copy = try b.clone();
        errdefer copy.deinit();
        try c.blocks.append(gpa, copy);
    }

    /// Replays blocks from scratch. Returns an error if any of them is bad.
    pub fn build(blocks: []const Block) !Chain {
        var c: Chain = .{};
        errdefer c.deinit();
        for (blocks) |b| try c.push(b);
        return c;
    }

    /// More work wins; every block costs the same, so that is the longer chain. A tie goes
    /// to the lower tip hash, so everybody settles on the same one.
    pub fn loses(c: *const Chain, other_height: u32, other_tip: Hash) bool {
        if (other_height != c.height()) return other_height > c.height();
        return std.mem.lessThan(u8, &other_tip, &c.tip());
    }

    /// Picks the waiting records that fit now and wraps them in an unmined block.
    pub fn draft(c: *const Chain, waiting: []const []const u8) !?Block {
        var chosen: std.ArrayList([]const u8) = .empty;
        defer chosen.deinit(gpa);
        const next = c.height() + 1;
        // Records in one block may not clash with each other either.
        var seen: AnyCaseMap(void) = .empty;
        defer seen.deinit(gpa);
        for (waiting) |bytes| {
            if (chosen.items.len == max_txs) break;
            const tx = decode(bytes) catch continue;
            c.state.allows(tx, next) catch continue;
            const claims: [3][]const u8 = switch (tx) {
                .enrol => |t| .{ bytes[1..33], "", t.key[0..0] },
                .certify => |t| .{ bytes[1..33], t.handle, bytes[34 + t.handle.len ..][0..32] },
                .revoke => |t| .{ bytes[1..33], "", t.id[0..0] },
            };
            const clash = for (claims) |k| {
                if (k.len > 0 and seen.contains(k)) break true;
            } else false;
            if (clash) continue;
            for (claims) |k| if (k.len > 0) try seen.put(gpa, k, {});
            try chosen.append(gpa, bytes);
        }
        if (chosen.items.len == 0) return null;
        const last = if (c.blocks.items.len > 0) c.blocks.items[c.blocks.items.len - 1].time else 0;
        const b: Block = .{ .height = next, .prev = c.tip(), .time = @max(sys.now(), last), .txs = chosen.items };
        return try b.clone();
    }
};

const Never = struct {
    fn should(_: Never) bool {
        return false;
    }
};

fn mineAll(c: *Chain, waiting: []const []const u8) !void {
    var b = (try c.draft(waiting)) orelse return error.NothingToMine;
    defer b.deinit();
    _ = try b.mine(Never{});
    try c.push(b);
}

const Person = struct {
    ring: ring.Key,
    id: Ed25519.KeyPair,
    fn new() !Person {
        return .{ .ring = try .fromSeed(sys.randomBytes(32)), .id = try .generateDeterministic(sys.randomBytes(32)) };
    }
    fn tag(p: Person) [4]u8 {
        return tagOf(p.id.public_key.toBytes());
    }
    fn handle(p: Person, comptime name: []const u8) [name.len + 5]u8 {
        return (name ++ "#").* ++ p.tag();
    }
};

test "enrol, certify in a crowd, revoke" {
    var c: Chain = .{};
    defer c.deinit();
    var people: [3]Person = undefined;
    var enrols: [3][]u8 = undefined;
    for (&people, &enrols) |*p, *e| {
        p.* = try .new();
        e.* = try makeEnrol(p.ring);
    }
    defer for (enrols) |e| gpa.free(e);
    try mineAll(&c, &.{ enrols[0], enrols[1], enrols[2] });

    const cert = try c.state.makeCertify(people[1].ring, people[1].id, &people[1].handle("juno"));
    defer gpa.free(cert);
    try mineAll(&c, &.{cert});
    const got = c.state.certs.get(people[1].id.public_key.toBytes()).?;
    try std.testing.expectEqualStrings(&people[1].handle("juno"), got.handle);
    try std.testing.expectEqual(3, got.crowd);

    // One enrolment gives one certificate, even for a different identity and handle.
    const second = try Person.new();
    const again = try c.state.makeCertify(people[1].ring, second.id, &second.handle("juno2"));
    defer gpa.free(again);
    try std.testing.expectError(error.EnrolmentAlreadyUsed, c.state.allows(try checkTx(again), 3));
    // Another person may share the name, but only with their own number.
    var other = people[2];
    while (std.mem.eql(u8, &other.tag(), &people[1].tag())) other.id = (try Person.new()).id;
    try std.testing.expectError(error.BadHandle, c.state.makeCertify(other.ring, other.id, &people[1].handle("juno")));
    const namesake = try c.state.makeCertify(other.ring, other.id, &other.handle("juno"));
    defer gpa.free(namesake);
    try c.state.allows(try checkTx(namesake), 3);
    // Making keys until the number matches does not help, whatever the capitals.
    while (!std.mem.eql(u8, &other.tag(), &people[1].tag())) other.id = (try Person.new()).id;
    const thief = try c.state.makeCertify(other.ring, other.id, &other.handle("JUNO"));
    defer gpa.free(thief);
    try std.testing.expectError(error.HandleTaken, c.state.allows(try checkTx(thief), 3));

    const revoke = try makeRevoke(people[1].id);
    defer gpa.free(revoke);
    try mineAll(&c, &.{revoke});
    try std.testing.expect(c.state.revoked.contains(people[1].id.public_key.toBytes()));

    // The whole chain replays to the same result.
    var replay = try Chain.build(c.blocks.items);
    defer replay.deinit();
    try std.testing.expectEqual(c.tip(), replay.tip());
}

test "forged and altered records are refused" {
    var c: Chain = .{};
    defer c.deinit();
    const p = try Person.new();
    const enrol = try makeEnrol(p.ring);
    defer gpa.free(enrol);
    try mineAll(&c, &.{enrol});
    const cert = try c.state.makeCertify(p.ring, p.id, &p.handle("teo"));
    defer gpa.free(cert);
    _ = try checkTx(cert);
    // Flipping any single byte must break it.
    for (0..cert.len) |i| {
        const bent = try gpa.dupe(u8, cert);
        defer gpa.free(bent);
        bent[i] ^= 1;
        if (checkTx(bent)) |_| return error.TestUnexpectedResult else |_| {}
    }
    // So must cutting it short.
    for (0..cert.len) |n| if (decode(cert[0..n])) |_| return error.TestUnexpectedResult else |_| {};

    // Somebody outside the crowd cannot certify.
    const outsider = try Person.new();
    try std.testing.expectError(error.NotEnrolled, c.state.makeCertify(outsider.ring, outsider.id, &outsider.handle("x1")));
    // Nor can anybody revoke for somebody else.
    var fake = try makeRevoke(outsider.id);
    defer gpa.free(fake);
    fake[1..33].* = p.id.public_key.toBytes();
    if (checkTx(fake)) |_| return error.TestUnexpectedResult else |_| {}
}

test "changed history is refused" {
    var c: Chain = .{};
    defer c.deinit();
    const a = try Person.new();
    const b = try Person.new();
    const ea = try makeEnrol(a.ring);
    defer gpa.free(ea);
    const eb = try makeEnrol(b.ring);
    defer gpa.free(eb);
    try mineAll(&c, &.{ea});
    try mineAll(&c, &.{eb});

    var blocks = [_]Block{ c.blocks.items[0], c.blocks.items[1] };
    blocks[0].txs = c.blocks.items[1].txs;
    try std.testing.expectError(error.NotEnoughWork, workOrParent(&blocks));
    blocks[0] = c.blocks.items[0];
    blocks[0].time += 1;
    try std.testing.expectError(error.NotEnoughWork, workOrParent(&blocks));
}

/// A changed block has a 1 in 2^work_bits chance of passing the work check by luck, but then
/// the next block no longer points at it. Both count as refused.
fn workOrParent(blocks: []const Block) !void {
    var c = Chain.build(blocks) catch |e| return if (e == error.WrongParent) error.NotEnoughWork else e;
    c.deinit();
}

test "the longer chain wins and ties settle the same way everywhere" {
    var a: Chain = .{};
    defer a.deinit();
    var b: Chain = .{};
    defer b.deinit();
    const p = try Person.new();
    const q = try Person.new();
    const ep = try makeEnrol(p.ring);
    defer gpa.free(ep);
    const eq = try makeEnrol(q.ring);
    defer gpa.free(eq);
    try mineAll(&a, &.{ep});
    try mineAll(&b, &.{eq});
    try std.testing.expect(a.loses(b.height(), b.tip()) != b.loses(a.height(), a.tip()));
    try mineAll(&b, &.{ep});
    try std.testing.expect(a.loses(b.height(), b.tip()));
    try std.testing.expect(!b.loses(a.height(), a.tip()));
}
