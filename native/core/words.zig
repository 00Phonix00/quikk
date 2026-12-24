//! A key as 24 English words, the way wallets do it (BIP39), and back.
//!
//! 256 bits and 8 more that check them, cut into 24 numbers of 11 bits. A mistyped word is
//! noticed 255 times out of 256.
const std = @import("std");
const Hash = [32]u8;

pub const count = 24;
pub const list: [2048][]const u8 = blk: {
    @setEvalBranchQuota(100_000);
    var out: [2048][]const u8 = undefined;
    const text = @embedFile("words/english.txt");
    var from: usize = 0;
    var n: usize = 0;
    for (text, 0..) |ch, at| if (ch == '\n') {
        out[n] = text[from..at];
        n += 1;
        from = at + 1;
    };
    break :blk out;
};

fn check(key: Hash) u8 {
    var sum: Hash = undefined;
    std.crypto.hash.sha2.Sha256.hash(&key, &sum, .{});
    return sum[0];
}

pub fn write(key: Hash) [count][]const u8 {
    const bytes = key ++ [1]u8{check(key)};
    var out: [count][]const u8 = undefined;
    for (&out, 0..) |*w, i| {
        var n: u16 = 0;
        for (i * 11..i * 11 + 11) |bit| n = n << 1 | (bytes[bit / 8] >> @intCast(7 - bit % 8) & 1);
        w.* = list[n];
    }
    return out;
}

/// What somebody typed so far.
pub const Reading = struct {
    count: usize = 0,
    /// The first one that is not a word from the list.
    odd: ?[]const u8 = null,
    at: [count]u16 = @splat(0),

    pub fn key(r: Reading) !Hash {
        if (r.odd != null) return error.UnknownWord;
        if (r.count != count) return error.WordsMissing;
        var bytes: [33]u8 = @splat(0);
        for (r.at, 0..) |n, i| for (0..11) |b| {
            const bit = i * 11 + b;
            bytes[bit / 8] |= @as(u8, @intCast(n >> @intCast(10 - b) & 1)) << @intCast(7 - bit % 8);
        };
        if (check(bytes[0..32].*) != bytes[32]) return error.WordsDoNotFit;
        return bytes[0..32].*;
    }
};

fn find(typed: []const u8) union(enum) { word: u16, beginning, nothing } {
    var buf: [8]u8 = undefined;
    if (typed.len > buf.len) return .nothing;
    const w = std.ascii.lowerString(&buf, typed);
    var begins = false;
    for (list, 0..) |x, i| {
        if (std.mem.eql(u8, x, w)) return .{ .word = @intCast(i) };
        if (!std.mem.startsWith(u8, x, w)) continue;
        // The first four letters are enough to know which word it is.
        if (w.len == 4) return .{ .word = @intCast(i) };
        begins = true;
    }
    return if (begins) .beginning else .nothing;
}

/// Takes words with anything between them, such as numbers, dots or new lines.
pub fn read(text: []const u8) Reading {
    var r: Reading = .{};
    var at: usize = 0;
    while (at < text.len) {
        if (!std.ascii.isAlphabetic(text[at])) {
            at += 1;
            continue;
        }
        const from = at;
        while (at < text.len and std.ascii.isAlphabetic(text[at])) at += 1;
        const typed = text[from..at];
        switch (find(typed)) {
            .word => |n| {
                if (r.count < count) r.at[r.count] = n;
                r.count += 1;
            },
            // Somebody may still be typing the last one.
            .beginning => if (at < text.len and r.odd == null) {
                r.odd = typed;
            },
            .nothing => if (r.odd == null) {
                r.odd = typed;
            },
        }
    }
    return r;
}

test "matches the published examples" {
    const zeros = write(@splat(0));
    for (zeros[0..23]) |w| try std.testing.expectEqualStrings("abandon", w);
    try std.testing.expectEqualStrings("art", zeros[23]);
    const ones = write(@splat(0xff));
    for (ones[0..23]) |w| try std.testing.expectEqualStrings("zoo", w);
    try std.testing.expectEqualStrings("vote", ones[23]);
}

test "words lead back to the key, and mistakes are noticed" {
    var random: std.Random.DefaultPrng = .init(7);
    for (0..200) |_| {
        var key: Hash = undefined;
        random.fill(&key);
        const w = write(key);
        var buf: [600]u8 = undefined;
        var out: std.Io.Writer = .fixed(&buf);
        // The way people write them down.
        for (w, 1..) |x, i| try out.print("{d}. {c}{s}\n", .{ i, std.ascii.toUpper(x[0]), x[1..] });
        try std.testing.expectEqual(key, try read(out.buffered()).key());
        out = .fixed(&buf);
        for (w) |x| try out.print("{s} ", .{x[0..@min(4, x.len)]});
        try std.testing.expectEqual(key, try read(out.buffered()).key());
    }
    try std.testing.expectError(error.WordsMissing, read("abandon ability").key());
    const same: [25][8]u8 = @splat("abandon ".*);
    try std.testing.expectError(error.WordsDoNotFit, read(@ptrCast(same[0..24])).key());
    try std.testing.expectEqualStrings("abandn", read("ability abandn able").odd.?);
    try std.testing.expectEqual(null, read("ability aba").odd);
    try std.testing.expectError(error.WordsMissing, read(@ptrCast(&same)).key());
}
