//! What people are called: a name they choose, and a number that comes from their key.
//!
//! Nobody hands the numbers out, so nothing has to be agreed on. Twelve digits are enough
//! that two people with the same name practically never share one, and each takes long enough
//! to work out that finding a key for somebody else's number is not worth trying.
const std = @import("std");
const sys = @import("sys.zig");
const Ed25519 = std.crypto.sign.Ed25519;
const gpa = sys.gpa;
const Hash = [32]u8;

pub const Number = [12]u8;

pub fn valid(name: []const u8) bool {
    if (name.len < 2 or name.len > 20) return false;
    for (name) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_') return false;
    return true;
}

/// Slow on purpose: 4 MiB of memory and several milliseconds.
fn work(id: Hash) !Number {
    var raw: [16]u8 = undefined;
    try std.crypto.pwhash.scrypt.kdf(gpa, &raw, &id, "quikk/number/v1", .{ .ln = 12, .r = 8, .p = 1 });
    var out: Number = undefined;
    _ = std.fmt.bufPrint(&out, "{d:0>12}", .{std.mem.readInt(u128, &raw, .big) % 1_000_000_000_000}) catch unreachable;
    return out;
}

var lock: sys.Mutex = .{};
var known: std.AutoHashMapUnmanaged(Hash, Number) = .empty;
var asked: std.ArrayList(Hash) = .empty;
var working = false;
/// Called from another thread when numbers that were missing are there.
pub var ready: ?*const fn ([]const u8) void = null;

/// Somebody's number, or null while it is being worked out.
pub fn number(id: Hash) ?Number {
    lock.lock();
    defer lock.unlock();
    if (known.get(id)) |x| return x;
    for (asked.items) |x| if (std.mem.eql(u8, &x, &id)) return null;
    asked.append(gpa, id) catch return null;
    if (!working) {
        (std.Thread.spawn(.{}, workAll, .{}) catch return null).detach();
        working = true;
    }
    return null;
}
/// The same, but waits for it.
pub fn numberNow(id: Hash) !Number {
    {
        lock.lock();
        defer lock.unlock();
        if (known.get(id)) |x| return x;
    }
    const x = try work(id);
    lock.lock();
    defer lock.unlock();
    try known.put(gpa, id, x);
    return x;
}
fn workAll() void {
    while (true) {
        lock.lock();
        if (asked.items.len == 0) {
            working = false;
            lock.unlock();
            break;
        }
        // It stays in line until it is done, so nobody asks for it twice.
        const id = asked.items[0];
        lock.unlock();
        const x = work(id) catch null;
        lock.lock();
        if (x) |n| known.put(gpa, id, n) catch {};
        _ = asked.orderedRemove(0);
        const last = asked.items.len == 0;
        lock.unlock();
        if (last) if (ready) |f| f("");
    }
}

/// The first 4, 8 or 12 digits, the way people read them: 0427-8153-2960.
pub fn write(out: *[14]u8, n: Number, digits: usize) []const u8 {
    var len: usize = 0;
    for (n[0..digits], 0..) |d, i| {
        if (i > 0 and i % 4 == 0) {
            out[len] = '-';
            len += 1;
        }
        out[len] = d;
        len += 1;
    }
    return out[0..len];
}

// ---------------------------------------------------------------- giving up an identity

const retire_context = "quikk/retire/v1";

/// Proof that the owner of a key wants nobody to trust it any more. There is no way back, so
/// it does not matter who hears of it first or when.
pub fn retire(id: Ed25519.KeyPair) ![64]u8 {
    return (try id.sign(retire_context ++ id.public_key.toBytes(), null)).toBytes();
}
pub fn checkRetired(id: Hash, proof: [64]u8) !void {
    try Ed25519.Signature.fromBytes(proof).verifyStrict(retire_context ++ id, try .fromBytes(id));
}

test "numbers stay the same and read well" {
    const a = try numberNow(@splat(1));
    try std.testing.expectEqual(a, try work(@splat(1)));
    try std.testing.expect(!std.mem.eql(u8, &a, &try numberNow(@splat(2))));
    for (a) |d| try std.testing.expect(std.ascii.isDigit(d));
    var buf: [14]u8 = undefined;
    try std.testing.expectEqualStrings("0427", write(&buf, "042781532960".*, 4));
    try std.testing.expectEqualStrings("0427-8153", write(&buf, "042781532960".*, 8));
    try std.testing.expectEqualStrings("0427-8153-2960", write(&buf, "042781532960".*, 12));
}

test "only the owner can retire a key" {
    const a: Ed25519.KeyPair = try .generateDeterministic(@splat(1));
    const b: Ed25519.KeyPair = try .generateDeterministic(@splat(2));
    try checkRetired(a.public_key.toBytes(), try retire(a));
    if (checkRetired(a.public_key.toBytes(), try retire(b))) |_| return error.TestUnexpectedResult else |_| {}
}
