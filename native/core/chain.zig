//! Keys that only go forward.
//!
//! Every day the key is replaced by a hash of itself, and nobody can work a hash backwards.
//! Once a day is so long ago that relays have dropped its mail, its key is forgotten. Somebody
//! who recorded that mail and steals everything we have later on finds nothing that opens it.
const std = @import("std");
const sys = @import("sys.zig");
const noise = @import("noise.zig");
const Hash = [32]u8;

const day_ms = 24 * 60 * 60 * 1000;
/// Relays keep mail for 30 days. The rest is for clocks that disagree.
pub const keep_days = 32;
/// More than anybody stays away, and quick to work through.
const max_steps = 100_000;

pub fn dayOf(ms: i64) u32 {
    return @intCast(std.math.clamp(@divFloor(ms, day_ms), 0, std.math.maxInt(u32)));
}

pub const Chain = struct {
    /// Tells the chains of one conversation apart.
    name: [16]u8,
    /// The first day we can still work out.
    day: u32,
    key: Hash,
    /// When it was made.
    made: i64 = 0,
    /// Made by us, for others to write to us.
    mine: bool = false,
    /// It was given away in a letter rather than over a live link.
    posted: bool = false,

    pub fn new(now: i64) Chain {
        // Somebody whose clock is behind may use it too.
        return .{ .name = sys.randomBytes(16), .day = dayOf(now) -| 1, .key = sys.randomBytes(32), .made = now };
    }

    fn next(key: Hash) Hash {
        return noise.derive(key, "quikk/chain/next/v1");
    }

    /// The key of a day, if it is not forgotten yet.
    pub fn at(c: Chain, day: u32) !Hash {
        if (day < c.day) return error.Forgotten;
        if (day - c.day > max_steps) return error.TooFar;
        var key = c.key;
        for (c.day..day) |_| key = next(key);
        return key;
    }

    /// Forgets every day before this one. Returns whether there was anything to forget.
    pub fn forget(c: *Chain, before: u32) bool {
        if (before <= c.day) return false;
        const key = c.at(before) catch return false;
        std.crypto.secureZero(u8, &c.key);
        c.key = key;
        c.day = before;
        return true;
    }

    /// Takes over days that we forgot too early, as with a clock that was wrong for a while.
    /// Only if it leads to the key we have.
    pub fn recover(c: *Chain, other: Chain, now: i64) bool {
        if (other.day >= c.day) return false;
        if (!std.mem.eql(u8, &(other.at(c.day) catch return false), &c.key)) return false;
        var x = other;
        _ = x.forget(dayOf(now) -| keep_days);
        if (x.day >= c.day) return false;
        c.day = x.day;
        c.key = x.key;
        return true;
    }

    /// What it is written with today.
    pub fn today(c: Chain, now: i64) u32 {
        return @max(c.day, dayOf(now));
    }
};

test "a chain goes forward only" {
    const now: i64 = 20_000 * day_ms;
    const first: Chain = .new(now);
    var c = first;
    const tenth = try c.at(20_010);
    const last = try c.at(20_040);
    try std.testing.expect(c.forget(20_020));
    try std.testing.expect(!c.forget(20_015));
    try std.testing.expectError(error.Forgotten, c.at(20_010));
    try std.testing.expectError(error.Forgotten, c.at(20_019));
    try std.testing.expectEqual(last, try c.at(20_040));
    try std.testing.expect(!std.mem.eql(u8, &tenth, &c.key));
    try std.testing.expectError(error.TooFar, c.at(std.math.maxInt(u32)));
}

test "days come back only from the same chain, and not old ones" {
    const now: i64 = 20_000 * day_ms;
    const first: Chain = .new(now);
    var c = first;
    // A clock that was a year ahead.
    _ = c.forget(20_365);
    try std.testing.expect(!c.recover(.new(now), now));
    var far = first;
    try std.testing.expect(c.recover(far, now + 50 * day_ms));
    try std.testing.expectEqual(20_050 - keep_days, c.day);
    try std.testing.expectEqual(try first.at(20_100), try c.at(20_100));
    far.key[0] ^= 1;
    try std.testing.expect(!c.recover(far, now));
}
