//! Linkable ring signatures (the LSAG scheme) over Ristretto255.
//!
//! A signature proves that the signer owns one key out of a list, without saying which.
//! It also carries a key image: the same key always gives the same image, so using a key
//! twice is visible even though the key itself stays hidden.
const std = @import("std");
const sys = @import("sys.zig");
const Point = std.crypto.ecc.Ristretto255;
const Sha512 = std.crypto.hash.sha2.Sha512;
const scalar = Point.scalar;

pub const Bytes32 = [32]u8;
pub const max_ring = 16;

fn hashScalar(domain: []const u8, parts: []const []const u8) Bytes32 {
    var h = Sha512.init(.{});
    h.update(domain);
    for (parts) |p| h.update(p);
    return scalar.reduce64(h.finalResult());
}

fn hashPoint(key: Bytes32) Point {
    var h = Sha512.init(.{});
    h.update("quikk/ring/point/v1");
    h.update(&key);
    return Point.fromUniform(h.finalResult());
}

fn randomScalar() Bytes32 {
    return scalar.reduce64(sys.randomBytes(64));
}

fn decode(bytes: Bytes32) !Point {
    const p = try Point.fromBytes(bytes);
    try p.rejectIdentity();
    return p;
}

fn nonZero(s: Bytes32) bool {
    return !std.mem.eql(u8, &s, &scalar.zero);
}

pub const Key = struct {
    secret: Bytes32,
    public: Bytes32,

    pub fn fromSeed(seed: Bytes32) !Key {
        const secret = hashScalar("quikk/ring/key/v1", &.{&seed});
        return .{ .secret = secret, .public = (try Point.basePoint.mul(secret)).toBytes() };
    }

    pub fn image(k: Key) !Bytes32 {
        return (try hashPoint(k.public).mul(k.secret)).toBytes();
    }

    /// Proves ownership of the key, so nobody can enrol somebody else's.
    pub fn prove(k: Key, context: []const u8) ![64]u8 {
        const nonce = randomScalar();
        const commit = (try Point.basePoint.mul(nonce)).toBytes();
        const e = hashScalar("quikk/ring/own/v1", &.{ &k.public, &commit, context });
        return commit ++ scalar.mulAdd(e, k.secret, nonce);
    }
};

pub fn checkProof(public: Bytes32, context: []const u8, proof: [64]u8) !void {
    const p = try decode(public);
    const commit = proof[0..32].*;
    const s = proof[32..64].*;
    try scalar.rejectNonCanonical(s);
    if (!nonZero(s)) return error.BadProof;
    const e = hashScalar("quikk/ring/own/v1", &.{ &public, &commit, context });
    const left = try Point.basePoint.mul(s);
    const right = (try decode(commit)).add(try p.mul(e));
    if (!left.equivalent(right)) return error.BadProof;
}

fn challenge(message: []const u8, ring: []const Bytes32, image: Bytes32, l: Point, r: Point) Bytes32 {
    var h = Sha512.init(.{});
    h.update("quikk/ring/chal/v1");
    h.update(&[_]u8{@intCast(ring.len)});
    for (ring) |*k| h.update(k);
    h.update(&image);
    h.update(&l.toBytes());
    h.update(&r.toBytes());
    h.update(message);
    return scalar.reduce64(h.finalResult());
}

/// Fills `s` (one scalar for each ring member) and returns the first challenge.
pub fn sign(key: Key, ring: []const Bytes32, message: []const u8, s: []Bytes32) !Bytes32 {
    if (ring.len == 0 or ring.len > max_ring or s.len != ring.len) return error.BadRing;
    const me = for (ring, 0..) |k, i| {
        if (std.mem.eql(u8, &k, &key.public)) break i;
    } else return error.NotInRing;

    const image = try key.image();
    const image_point = try decode(image);
    const alpha = randomScalar();
    var c = challenge(message, ring, image, try Point.basePoint.mul(alpha), try hashPoint(key.public).mul(alpha));
    var first: Bytes32 = undefined;

    var step: usize = 1;
    while (step <= ring.len) : (step += 1) {
        const i = (me + step) % ring.len;
        if (i == 0) first = c;
        if (i == me) break;
        s[i] = randomScalar();
        const l = (try Point.basePoint.mul(s[i])).add(try (try decode(ring[i])).mul(c));
        const r = (try hashPoint(ring[i]).mul(s[i])).add(try image_point.mul(c));
        c = challenge(message, ring, image, l, r);
    }
    s[me] = scalar.sub(alpha, scalar.mul(c, key.secret));
    return first;
}

pub fn verify(ring: []const Bytes32, image: Bytes32, message: []const u8, first: Bytes32, s: []const Bytes32) !void {
    if (ring.len == 0 or ring.len > max_ring or s.len != ring.len) return error.BadRing;
    const image_point = try decode(image);
    try scalar.rejectNonCanonical(first);
    var c = first;
    for (ring, s) |k, si| {
        try scalar.rejectNonCanonical(si);
        const l = (try Point.basePoint.mul(si)).add(try (try decode(k)).mul(c));
        const r = (try hashPoint(k).mul(si)).add(try image_point.mul(c));
        c = challenge(message, ring, image, l, r);
    }
    if (!std.mem.eql(u8, &c, &first)) return error.BadSignature;
}

test "any ring position signs, and the ring does not reveal which" {
    var keys: [8]Key = undefined;
    var ring: [8]Bytes32 = undefined;
    for (&keys, &ring) |*k, *r| {
        k.* = try .fromSeed(sys.randomBytes(32));
        r.* = k.public;
    }
    for (1..9) |n| for (0..n) |who| {
        var s: [8]Bytes32 = undefined;
        const c = try sign(keys[who], ring[0..n], "hello", s[0..n]);
        try verify(ring[0..n], try keys[who].image(), "hello", c, s[0..n]);
    };
}

test "tampering, outsiders and borrowed images fail" {
    var keys: [4]Key = undefined;
    var ring: [4]Bytes32 = undefined;
    for (&keys, &ring) |*k, *r| {
        k.* = try .fromSeed(sys.randomBytes(32));
        r.* = k.public;
    }
    var s: [4]Bytes32 = undefined;
    const image = try keys[2].image();
    const c = try sign(keys[2], &ring, "hello", &s);

    try std.testing.expectError(error.BadSignature, verify(&ring, image, "hellO", c, &s));
    try std.testing.expectError(error.BadSignature, verify(&ring, try keys[1].image(), "hello", c, &s));
    var swapped = ring;
    std.mem.swap(Bytes32, &swapped[0], &swapped[1]);
    try std.testing.expectError(error.BadSignature, verify(&swapped, image, "hello", c, &s));
    var bent = s;
    bent[1][0] ^= 1;
    try std.testing.expectError(error.BadSignature, verify(&ring, image, "hello", c, &bent));

    const outsider: Key = try .fromSeed(sys.randomBytes(32));
    try std.testing.expectError(error.NotInRing, sign(outsider, &ring, "hello", &s));
}

test "one key gives one image" {
    const k: Key = try .fromSeed(@splat(7));
    const other: Key = try .fromSeed(@splat(8));
    try std.testing.expectEqual(try k.image(), try k.image());
    try std.testing.expect(!std.mem.eql(u8, &try k.image(), &try other.image()));
}

test "ownership proof is bound to the key and context" {
    const k: Key = try .fromSeed(sys.randomBytes(32));
    const other: Key = try .fromSeed(sys.randomBytes(32));
    const proof = try k.prove("a");
    try checkProof(k.public, "a", proof);
    try std.testing.expectError(error.BadProof, checkProof(k.public, "b", proof));
    try std.testing.expectError(error.BadProof, checkProof(other.public, "a", proof));
}
