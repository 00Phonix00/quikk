//! Files that only the owner of the key can read. Every line is encrypted on its own, so
//! things can be added at the end, and a crash costs no more than the last line.
const std = @import("std");
const sys = @import("sys.zig");
const noise = @import("noise.zig");
const Cipher = std.crypto.aead.chacha_poly.XChaCha20Poly1305;
const base64 = std.base64.standard_no_pad;
const Allocator = std.mem.Allocator;
const gpa = sys.gpa;
const Key = [32]u8;
const extra = Cipher.nonce_length + Cipher.tag_length;

pub fn keyFor(seed: Key) Key {
    return noise.derive(seed, "quikk/disk/v1");
}

/// `kind` keeps a line from being passed off as something else.
pub fn seal(a: Allocator, key: Key, kind: []const u8, plain: []const u8) ![]u8 {
    const raw = try gpa.alloc(u8, plain.len + extra);
    defer gpa.free(raw);
    const nonce = sys.randomBytes(Cipher.nonce_length);
    raw[0..nonce.len].* = nonce;
    Cipher.encrypt(raw[nonce.len..][0..plain.len], raw[nonce.len + plain.len ..][0..Cipher.tag_length], plain, kind, nonce, key);
    const out = try a.alloc(u8, base64.Encoder.calcSize(raw.len));
    _ = base64.Encoder.encode(out, raw);
    return out;
}
pub fn open(a: Allocator, key: Key, kind: []const u8, line: []const u8) ![]u8 {
    const size = base64.Decoder.calcSizeForSlice(line) catch return error.Unreadable;
    if (size < extra) return error.Unreadable;
    const raw = try gpa.alloc(u8, size);
    defer gpa.free(raw);
    base64.Decoder.decode(raw, line) catch return error.Unreadable;
    const len = size - extra;
    const out = try a.alloc(u8, len);
    errdefer a.free(out);
    Cipher.decrypt(out, raw[Cipher.nonce_length..][0..len], raw[Cipher.nonce_length + len ..][0..Cipher.tag_length].*, kind, raw[0..Cipher.nonce_length].*, key) catch return error.Unreadable;
    return out;
}

/// Replaces a file that is a single line.
pub fn write(path: []const u8, key: Key, kind: []const u8, plain: []const u8) !void {
    const line = try seal(gpa, key, kind, plain);
    defer gpa.free(line);
    try sys.writeFile(path, line);
}
/// Null when there is no such file.
pub fn read(a: Allocator, path: []const u8, key: Key, kind: []const u8) !?[]u8 {
    const line = try sys.readFile(path) orelse return null;
    defer gpa.free(line);
    return try open(a, key, kind, line);
}

/// Adds lines to a file, all in one go.
pub fn append(path: []const u8, key: Key, kind: []const u8, lines: []const []const u8) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    // Starts on a new line, in case a crash cut the one before short.
    try out.append(gpa, '\n');
    for (lines) |x| {
        const line = try seal(gpa, key, kind, x);
        defer gpa.free(line);
        try out.appendSlice(gpa, line);
        try out.append(gpa, '\n');
    }
    try sys.appendFile(path, out.items);
}
/// Every line that can be read. Fails when there are lines and the key opens none.
pub fn readLines(a: Allocator, path: []const u8, key: Key, kind: []const u8) ![]const []const u8 {
    const text = try sys.readFile(path) orelse return &.{};
    defer gpa.free(text);
    var out: std.ArrayList([]const u8) = .empty;
    var bad: usize = 0;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| try out.append(a, open(a, key, kind, line) catch |e| switch (e) {
        error.OutOfMemory => return e,
        else => {
            bad += 1;
            continue;
        },
    });
    if (bad > 0) std.log.warn("{d} lines of {s} cannot be read", .{ bad, std.fs.path.basename(path) });
    if (bad > 1 and out.items.len == 0) return error.Unreadable;
    return out.items;
}

test "only the right key and kind open a line" {
    const a = std.testing.allocator;
    const key: Key = @splat(3);
    const line = try seal(a, key, "event", "good evening");
    defer a.free(line);
    try std.testing.expect(std.mem.indexOf(u8, line, "good") == null);
    const back = try open(a, key, "event", line);
    defer a.free(back);
    try std.testing.expectEqualStrings("good evening", back);
    try std.testing.expectError(error.Unreadable, open(a, @splat(4), "event", line));
    try std.testing.expectError(error.Unreadable, open(a, key, "state", line));
    line[20] = if (line[20] == 'A') 'B' else 'A';
    try std.testing.expectError(error.Unreadable, open(a, key, "event", line));
    try std.testing.expectError(error.Unreadable, open(a, key, "event", "short"));
}

test "a line cut short does not take the next one with it" {
    const path = try sys.temporary("lines");
    defer gpa.free(path);
    defer sys.unlink(path);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const key: Key = @splat(5);
    try append(path, key, "event", &.{ "one", "two" });
    try sys.appendFile(path, "\nhalf a li");
    try append(path, key, "event", &.{"three"});
    const lines = try readLines(arena.allocator(), path, key, "event");
    try std.testing.expectEqual(3, lines.len);
    try std.testing.expectEqualStrings("three", lines[2]);
    try std.testing.expectError(error.Unreadable, readLines(arena.allocator(), path, @splat(6), "event"));
}
