//! The Noise XX handshake (Noise_XX_25519_ChaChaPoly_BLAKE2s) and the encrypted stream after it.
//!
//! Both sides use fresh keys for every connection, so recording traffic today and stealing
//! a key tomorrow does not reveal it. Each side then signs its Noise key with its identity
//! key, which is how a connection is tied to a person.
const std = @import("std");
const sys = @import("sys.zig");
const X25519 = std.crypto.dh.X25519;
const Aead = std.crypto.aead.chacha_poly.ChaCha20Poly1305;
const Blake2s = std.crypto.hash.blake2.Blake2s256;
const Hmac = std.crypto.auth.hmac.Hmac(Blake2s);
const Ed25519 = std.crypto.sign.Ed25519;

const Key = [32]u8;
const name = "Noise_XX_25519_ChaChaPoly_BLAKE2s";
const bind_context = "quikk/link/bind/v1";
/// Identity key and its signature over the Noise key.
const proof_len = 32 + 64;

pub const Cipher = struct {
    key: Key = undefined,
    n: u64 = 0,

    fn nonce(n: u64) [12]u8 {
        var out: [12]u8 = @splat(0);
        std.mem.writeInt(u64, out[4..12], n, .little);
        return out;
    }

    /// `out` must hold 16 more bytes than `plain`.
    pub fn seal(c: *Cipher, out: []u8, ad: []const u8, plain: []const u8) !void {
        if (c.n == std.math.maxInt(u64)) return error.KeyWornOut;
        Aead.encrypt(out[0..plain.len], out[plain.len..][0..16], plain, ad, nonce(c.n), c.key);
        c.n += 1;
    }

    /// `out` must hold 16 fewer bytes than `sealed`.
    pub fn open(c: *Cipher, out: []u8, ad: []const u8, sealed: []const u8) !void {
        if (sealed.len < 16) return error.Truncated;
        if (c.n == std.math.maxInt(u64)) return error.KeyWornOut;
        const n = sealed.len - 16;
        try Aead.decrypt(out[0..n], sealed[0..n], sealed[n..][0..16].*, ad, nonce(c.n), c.key);
        c.n += 1;
    }
};

const Symmetric = struct {
    ck: Key,
    h: Key,
    cipher: Cipher = .{},
    keyed: bool = false,

    fn init() Symmetric {
        // The protocol name is longer than a hash, so Noise says to hash it.
        var h: Key = undefined;
        comptime std.debug.assert(name.len > 32);
        Blake2s.hash(name, &h, .{});
        var s: Symmetric = .{ .ck = h, .h = h };
        s.mixHash(""); // empty prologue
        return s;
    }

    fn mixHash(s: *Symmetric, data: []const u8) void {
        var h = Blake2s.init(.{});
        h.update(&s.h);
        h.update(data);
        h.final(&s.h);
    }

    fn hkdf(ck: Key, input: []const u8) [2]Key {
        var temp: Key = undefined;
        Hmac.create(&temp, input, &ck);
        var a: Key = undefined;
        Hmac.create(&a, &.{1}, &temp);
        var b: Key = undefined;
        Hmac.create(&b, &(a ++ [_]u8{2}), &temp);
        return .{ a, b };
    }

    fn mixKey(s: *Symmetric, secret: Key, public: Key) !void {
        const shared = try X25519.scalarmult(secret, public);
        s.ck, s.cipher.key = hkdf(s.ck, &shared);
        s.cipher.n = 0;
        s.keyed = true;
    }

    fn seal(s: *Symmetric, out: []u8, plain: []const u8) !void {
        const ad = s.h;
        try s.cipher.seal(out, &ad, plain);
        s.mixHash(out);
    }

    fn open(s: *Symmetric, out: []u8, sealed: []const u8) !void {
        const ad = s.h;
        try s.cipher.open(out, &ad, sealed);
        s.mixHash(sealed);
    }
};

/// The permanent keys of one person.
pub const Identity = struct {
    sign: Ed25519.KeyPair,
    link: X25519.KeyPair,
    proof: [proof_len]u8,

    pub fn fromSeed(seed: Key) !Identity {
        const sign: Ed25519.KeyPair = try .generateDeterministic(derive(seed, "quikk/seed/sign/v1"));
        const link: X25519.KeyPair = .generateDeterministic(derive(seed, "quikk/seed/link/v1"));
        const sig = try sign.sign(&(bind_context.* ++ link.public_key), null);
        return .{ .sign = sign, .link = link, .proof = sign.public_key.toBytes() ++ sig.toBytes() };
    }

    pub fn id(self: *const Identity) Key {
        return self.sign.public_key.toBytes();
    }
};

pub fn derive(seed: Key, comptime label: []const u8) Key {
    var out: Key = undefined;
    std.crypto.hash.Blake3.hash(label, &out, .{ .key = seed });
    return out;
}

fn checkBinding(proof: [proof_len]u8, link: Key) !Key {
    const id = proof[0..32].*;
    try Ed25519.Signature.fromBytes(proof[32..96].*).verifyStrict(&(bind_context.* ++ link), try .fromBytes(id));
    return id;
}

pub const Session = struct {
    send: Cipher,
    recv: Cipher,
    peer: Key,
    /// Unique to this connection and equal on both sides.
    binding: Key,
};

pub const len1 = 32;
pub const len2 = 32 + 48 + proof_len + 16;
pub const len3 = 48 + proof_len + 16;

pub const Initiator = struct {
    s: Symmetric,
    e: X25519.KeyPair,
    me: *const Identity,

    pub fn start(me: *const Identity, out: *[len1]u8) Initiator {
        var i: Initiator = .{ .s = .init(), .e = .generateDeterministic(sys.randomBytes(32)), .me = me };
        out.* = i.e.public_key;
        i.s.mixHash(out);
        i.s.mixHash(""); // empty payload
        return i;
    }

    pub fn finish(i: *Initiator, in: *const [len2]u8, out: *[len3]u8) !Session {
        const re = in[0..32].*;
        i.s.mixHash(&re);
        try i.s.mixKey(i.e.secret_key, re);
        var rs: Key = undefined;
        try i.s.open(&rs, in[32..80]);
        try i.s.mixKey(i.e.secret_key, rs);
        var proof: [proof_len]u8 = undefined;
        try i.s.open(&proof, in[80..]);
        const peer = try checkBinding(proof, rs);

        try i.s.seal(out[0..48], &i.me.link.public_key);
        try i.s.mixKey(i.me.link.secret_key, re);
        try i.s.seal(out[48..], &i.me.proof);
        const keys = Symmetric.hkdf(i.s.ck, "");
        return .{ .send = .{ .key = keys[0] }, .recv = .{ .key = keys[1] }, .peer = peer, .binding = i.s.h };
    }
};

pub const Responder = struct {
    s: Symmetric,
    e: X25519.KeyPair,

    pub fn reply(me: *const Identity, in: *const [len1]u8, out: *[len2]u8) !Responder {
        var r: Responder = .{ .s = .init(), .e = .generateDeterministic(sys.randomBytes(32)) };
        r.s.mixHash(in);
        r.s.mixHash("");
        out[0..32].* = r.e.public_key;
        r.s.mixHash(out[0..32]);
        try r.s.mixKey(r.e.secret_key, in.*);
        try r.s.seal(out[32..80], &me.link.public_key);
        try r.s.mixKey(me.link.secret_key, in.*);
        try r.s.seal(out[80..], &me.proof);
        return r;
    }

    pub fn finish(r: *Responder, in: *const [len3]u8) !Session {
        var rs: Key = undefined;
        try r.s.open(&rs, in[0..48]);
        try r.s.mixKey(r.e.secret_key, rs);
        var proof: [proof_len]u8 = undefined;
        try r.s.open(&proof, in[48..]);
        const peer = try checkBinding(proof, rs);
        const keys = Symmetric.hkdf(r.s.ck, "");
        return .{ .send = .{ .key = keys[1] }, .recv = .{ .key = keys[0] }, .peer = peer, .binding = r.s.h };
    }
};

test "handshake agrees on keys and identities" {
    const a: Identity = try .fromSeed(@splat(1));
    const b: Identity = try .fromSeed(@splat(2));
    var m1: [len1]u8 = undefined;
    var m2: [len2]u8 = undefined;
    var m3: [len3]u8 = undefined;
    var i = Initiator.start(&a, &m1);
    var r = try Responder.reply(&b, &m1, &m2);
    var sa = try i.finish(&m2, &m3);
    var sb = try r.finish(&m3);
    try std.testing.expectEqual(b.id(), sa.peer);
    try std.testing.expectEqual(a.id(), sb.peer);
    try std.testing.expectEqual(sa.binding, sb.binding);

    var sealed: [5 + 16]u8 = undefined;
    var plain: [5]u8 = undefined;
    try sa.send.seal(&sealed, "", "hello");
    try sb.recv.open(&plain, "", &sealed);
    try std.testing.expectEqualStrings("hello", &plain);
    // Replaying the same bytes fails.
    try std.testing.expectError(error.AuthenticationFailed, sb.recv.open(&plain, "", &sealed));
}

test "a changed byte anywhere breaks the handshake" {
    const a: Identity = try .fromSeed(@splat(1));
    const b: Identity = try .fromSeed(@splat(2));
    for (0..len2) |at| {
        var m1: [len1]u8 = undefined;
        var m2: [len2]u8 = undefined;
        var m3: [len3]u8 = undefined;
        var i = Initiator.start(&a, &m1);
        _ = try Responder.reply(&b, &m1, &m2);
        m2[at] ^= 1;
        if (i.finish(&m2, &m3)) |_| return error.TestUnexpectedResult else |_| {}
    }
    for (0..len3) |at| {
        var m1: [len1]u8 = undefined;
        var m2: [len2]u8 = undefined;
        var m3: [len3]u8 = undefined;
        var i = Initiator.start(&a, &m1);
        var r = try Responder.reply(&b, &m1, &m2);
        _ = try i.finish(&m2, &m3);
        m3[at] ^= 1;
        if (r.finish(&m3)) |_| return error.TestUnexpectedResult else |_| {}
    }
}

test "nobody can present somebody else's identity" {
    const a: Identity = try .fromSeed(@splat(1));
    const b: Identity = try .fromSeed(@splat(2));
    var mallory: Identity = try .fromSeed(@splat(3));
    mallory.proof = b.proof;
    var m1: [len1]u8 = undefined;
    var m2: [len2]u8 = undefined;
    var m3: [len3]u8 = undefined;
    var i = Initiator.start(&a, &m1);
    _ = try Responder.reply(&mallory, &m1, &m2);
    try std.testing.expectError(error.SignatureVerificationFailed, i.finish(&m2, &m3));
}
