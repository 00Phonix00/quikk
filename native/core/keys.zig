//! Where the key to an account is kept, and how to get it back.
//!
//! The key belongs in the system's own keychain, and the folder only says whose files these
//! are. Without a keychain, as on a server, the key is a file that only its owner can read.
const std = @import("std");
const sys = @import("sys.zig");
const disk = @import("disk.zig");
const noise = @import("noise.zig");
const Allocator = std.mem.Allocator;
const gpa = sys.gpa;
const Hash = [32]u8;

/// The keychain of the system. The name is the public half of the key.
pub const Store = struct {
    save: *const fn (dir: []const u8, name: []const u8, key: Hash) bool,
    load: *const fn (dir: []const u8, name: []const u8) ?Hash,
};

pub const Found = union(enum) {
    key: Hash,
    /// Nobody has used this folder yet.
    nobody,
    /// There are files here, and nothing gives us the key to them.
    locked,
};

const name_file = "identity.pub";
const key_file = "identity.key";
/// Everything that belongs to an account.
const files = [_][]const u8{ name_file, key_file, "identity.sealed", "state.sealed", "events.sealed", "retired.sealed" };

fn join(a: Allocator, dir: []const u8, name: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "{s}/{s}", .{ dir, name });
}

pub fn nameOf(key: Hash) ![64]u8 {
    return sys.hex((try noise.Identity.fromSeed(key)).id());
}

var claimed: ?[]const u8 = null;
/// Two programs writing the same files would ruin them. Lasts as long as this program does.
pub fn claim(dir: []const u8) !void {
    if (claimed) |x| if (std.mem.eql(u8, x, dir)) return;
    try sys.makeDir(dir);
    const path = try join(gpa, dir, "lock");
    defer gpa.free(path);
    try sys.lockFile(path);
    claimed = try gpa.dupe(u8, dir);
}

fn readKey(a: Allocator, dir: []const u8) !?Hash {
    const text = try sys.readFile(try join(a, dir, key_file)) orelse return null;
    defer gpa.free(text);
    defer std.crypto.secureZero(u8, text);
    // Never replace a key file we cannot read; it is somebody's identity.
    return sys.unhex(32, std.mem.trim(u8, text, " \r\n")) catch return error.DamagedIdentityFile;
}
/// Whether the old files in this folder come from somebody else. An older version makes a new
/// key when it finds none.
pub fn foreign(dir: []const u8, key: Hash) bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const there = (readKey(arena.allocator(), dir) catch return true) orelse return false;
    return !std.mem.eql(u8, &there, &key);
}

pub fn find(dir: []const u8, store: ?Store) !Found {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    if (try sys.readFile(try join(a, dir, name_file))) |text| {
        defer gpa.free(text);
        const name = std.mem.trim(u8, text, " \r\n");
        if (store) |s| if (s.load(dir, name)) |key| if (std.mem.eql(u8, &try nameOf(key), name)) {
            // Left behind when moving it was interrupted.
            if (!foreign(dir, key)) sys.unlink(try join(a, dir, key_file));
            return .{ .key = key };
        };
        if (readKey(a, dir) catch null) |key| if (std.mem.eql(u8, &try nameOf(key), name)) return .{ .key = key };
        return .locked;
    }
    if (try readKey(a, dir)) |key| {
        if (store != null) _ = try keep(dir, store, key);
        return .{ .key = key };
    }
    for ([_][]const u8{ "state.sealed", "events.sealed" }) |name| if (exists(try join(a, dir, name))) return .locked;
    return .nobody;
}
fn exists(path: []const u8) bool {
    const f = sys.openFile(path, .{}) catch return false;
    sys.closeFile(f);
    return true;
}

/// Puts the key where it stays. True when that is the keychain.
pub fn keep(dir: []const u8, store: ?Store, key: Hash) !bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const name = try nameOf(key);
    const path = try join(a, dir, key_file);
    if (store) |s| if (s.save(dir, &name, key)) if (s.load(dir, &name)) |back| if (std.mem.eql(u8, &back, &key)) {
        try sys.writeFile(try join(a, dir, name_file), &name);
        sys.unlink(path);
        return true;
    };
    if (foreign(dir, key) or !exists(path)) try sys.writeFile(path, &sys.hex(key));
    sys.unlink(try join(a, dir, name_file));
    return false;
}
/// Everything in a folder as plain text, for whoever has its key file.
pub fn show(a: Allocator, dir: []const u8) ![]const u8 {
    const key = disk.keyFor(try readKey(a, dir) orelse return error.Locked);
    var out: std.ArrayList(u8) = .empty;
    if (try disk.read(a, try join(a, dir, "state.sealed"), key, "state")) |x| {
        try out.appendSlice(a, x);
        try out.append(a, '\n');
    }
    for (try disk.readLines(a, try join(a, dir, "events.sealed"), key, "event")) |x| {
        try out.appendSlice(a, x);
        try out.append(a, '\n');
    }
    return out.items;
}
/// Puts a backup in place of what is in a folder that has its key file.
pub fn restoreFile(a: Allocator, dir: []const u8, from: []const u8) !void {
    const key = try readKey(a, dir) orelse return error.Locked;
    try restore(dir, key, try readBackup(a, from, key));
}
/// Whether the key is a file among the others.
pub fn inFile(dir: []const u8) bool {
    const path = join(gpa, dir, key_file) catch return false;
    defer gpa.free(path);
    return exists(path);
}

/// Whether this key opens the files that are here.
pub fn fits(dir: []const u8, key: Hash) !bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    if (try sys.readFile(try join(a, dir, name_file))) |text| {
        defer gpa.free(text);
        return std.mem.eql(u8, &try nameOf(key), std.mem.trim(u8, text, " \r\n"));
    }
    return (disk.read(a, try join(a, dir, "state.sealed"), disk.keyFor(key), "state") catch return false) != null;
}

/// Makes room for another account. The files stay, under other names.
pub fn setAside(dir: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const now = sys.now();
    for (files) |name| {
        const from = try join(a, dir, name);
        if (exists(from)) try sys.rename(from, try std.fmt.allocPrint(a, "{s}.old-{d}", .{ from, now }));
    }
}

// ---------------------------------------------------------------- backups

const first_line = "quikk backup 1";

/// Everything needed to carry on somewhere else, apart from the key.
pub const Backup = struct { state: []const u8 = "", events: []const []const u8 = &.{}, retired: []const []const u8 = &.{} };

fn backupKey(key: Hash) Hash {
    return noise.derive(key, "quikk/backup/v1");
}

pub fn writeBackup(path: []const u8, key: Hash, b: Backup) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try out.appendSlice(gpa, first_line ++ "\n");
    var at: usize = 0;
    try addLine(&out, key, &at, 's', b.state);
    for (b.events) |x| try addLine(&out, key, &at, 'e', x);
    for (b.retired) |x| try addLine(&out, key, &at, 'r', x);
    // Shows that nothing is missing.
    try addLine(&out, key, &at, 'z', "");
    try sys.writeFile(path, out.items);
}
/// Every line knows its place, so none can be moved or left out unnoticed.
fn addLine(out: *std.ArrayList(u8), key: Hash, at: *usize, kind: u8, text: []const u8) !void {
    var place: [32]u8 = undefined;
    const plain = try std.mem.concat(gpa, u8, &.{ &.{kind}, text });
    defer gpa.free(plain);
    const line = try disk.seal(gpa, backupKey(key), try std.fmt.bufPrint(&place, "backup/{d}", .{at.*}), plain);
    defer gpa.free(line);
    try out.appendSlice(gpa, line);
    try out.append(gpa, '\n');
    at.* += 1;
}

pub fn readBackup(a: Allocator, path: []const u8, key: Hash) !Backup {
    const text = try sys.readFile(path) orelse return error.NoBackup;
    defer gpa.free(text);
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    if (!std.mem.eql(u8, lines.next() orelse "", first_line)) return error.NotABackup;
    var b: Backup = .{};
    var events: std.ArrayList([]const u8) = .empty;
    var retired: std.ArrayList([]const u8) = .empty;
    var at: usize = 0;
    while (lines.next()) |line| : (at += 1) {
        var place: [32]u8 = undefined;
        const x = disk.open(a, backupKey(key), try std.fmt.bufPrint(&place, "backup/{d}", .{at}), line) catch |e| switch (e) {
            error.OutOfMemory => return e,
            else => return if (at == 0) error.NotYourBackup else error.DamagedBackup,
        };
        if (x.len == 0) return error.DamagedBackup;
        switch (x[0]) {
            's' => b.state = x[1..],
            'e' => try events.append(a, x[1..]),
            'r' => try retired.append(a, x[1..]),
            'z' => {
                b.events = events.items;
                b.retired = retired.items;
                return b;
            },
            else => {},
        }
    }
    return error.DamagedBackup;
}

/// Fills an empty folder from a backup.
pub fn restore(dir: []const u8, key: Hash, b: Backup) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const k = disk.keyFor(key);
    for ([_][]const u8{ "events.sealed", "retired.sealed" }) |name| sys.unlink(try join(a, dir, name));
    if (b.events.len > 0) try disk.append(try join(a, dir, "events.sealed"), k, "event", b.events);
    if (b.retired.len > 0) try disk.append(try join(a, dir, "retired.sealed"), k, "retired", b.retired);
    try disk.write(try join(a, dir, "state.sealed"), k, "state", b.state);
}

// ---------------------------------------------------------------- tests

const Fake = struct {
    var name: [64]u8 = undefined;
    var key: ?Hash = null;
    var works = true;
    fn save(_: []const u8, n: []const u8, k: Hash) bool {
        if (!works) return false;
        name = n[0..64].*;
        key = k;
        return true;
    }
    fn load(_: []const u8, n: []const u8) ?Hash {
        return if (works and std.mem.eql(u8, n, &name)) key else null;
    }
    const store: Store = .{ .save = save, .load = load };
};

test "a key moves to the keychain, and is never replaced" {
    const dir = try sys.temporary("keys");
    try sys.makeDir(dir);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    defer for (files) |x| sys.unlink(join(a, dir, x) catch "");
    const key: Hash = @splat(9);
    try std.testing.expectEqual(Found.nobody, try find(dir, Fake.store));

    // No keychain: a file. Later there is one, and the file goes.
    try std.testing.expect(!try keep(dir, null, key));
    try std.testing.expectEqual(key, (try find(dir, null)).key);
    try std.testing.expect(inFile(dir));
    try std.testing.expectEqual(key, (try find(dir, Fake.store)).key);
    try std.testing.expect(!inFile(dir));
    try std.testing.expectEqual(key, (try find(dir, Fake.store)).key);

    // The keychain refuses.
    Fake.works = false;
    try std.testing.expectEqual(Found.locked, try find(dir, Fake.store));
    try std.testing.expectEqual(Found.locked, try find(dir, null));
    try std.testing.expect(try fits(dir, key));
    try std.testing.expect(!try fits(dir, @splat(8)));
    // The words bring it back, even while the keychain does not work.
    try std.testing.expect(!try keep(dir, Fake.store, key));
    try std.testing.expectEqual(key, (try find(dir, Fake.store)).key);
    Fake.works = true;

    // An older version came by and made a key of its own.
    try std.testing.expect(try keep(dir, Fake.store, key));
    try sys.writeFile(try join(a, dir, key_file), &sys.hex(@as(Hash, @splat(7))));
    try std.testing.expectEqual(key, (try find(dir, Fake.store)).key);
    try std.testing.expect(inFile(dir) and foreign(dir, key));

    // Files without any key are somebody's too.
    for (files) |x| sys.unlink(try join(a, dir, x));
    try sys.writeFile(try join(a, dir, "events.sealed"), "x");
    try std.testing.expectEqual(Found.locked, try find(dir, Fake.store));
}

test "a backup opens with its key only, and notices what is missing" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try sys.temporary("backup");
    defer sys.unlink(path);
    const key: Hash = @splat(1);
    try writeBackup(path, key, .{ .state = "{}", .events = &.{ "one", "two" }, .retired = &.{"three"} });
    const b = try readBackup(a, path, key);
    try std.testing.expectEqualStrings("{}", b.state);
    try std.testing.expectEqualStrings("two", b.events[1]);
    try std.testing.expectEqualStrings("three", b.retired[0]);
    try std.testing.expectError(error.NotYourBackup, readBackup(a, path, @splat(2)));
    const text = (try sys.readFile(path)).?;
    try sys.writeFile(path, text[0..std.mem.lastIndexOfScalar(u8, text[0 .. text.len - 1], '\n').?]);
    try std.testing.expectError(error.DamagedBackup, readBackup(a, path, key));
    try sys.writeFile(path, "a letter");
    try std.testing.expectError(error.NotABackup, readBackup(a, path, key));
    try std.testing.expectError(error.NoBackup, readBackup(a, "/nowhere/at/all", key));
}
