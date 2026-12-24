//! Keeps Quikk up to date, for people who turned that on. Off unless they did.
//!
//! News of a version is a short list of its files, signed with a key that is not on GitHub.
//! It spreads from node to node, so nobody has to keep asking for it, and whoever passes it on
//! can't change it. Files come from GitHub and have to match the list, and a new program has to
//! start before it takes the place of the old one.
const std = @import("std");
const builtin = @import("builtin");
const options = @import("options");
const sys = @import("sys.zig");
const Ed25519 = std.crypto.sign.Ed25519;
const Sha256 = std.crypto.hash.sha2.Sha256;
const Allocator = std.mem.Allocator;
const gpa = sys.gpa;

pub const version: []const u8 = options.version;
pub const page = "https://github.com/00Phonix00/quikk/releases/latest";
const news_url = "https://raw.githubusercontent.com/00Phonix00/quikk/main/release.txt";
const files_url = "https://github.com/00Phonix00/quikk/releases/download/v";
const max_file = 200 << 20;
pub const max_news = 8 << 10;

/// Set by `main`, so that programs we start have the same surroundings.
pub var environ: std.process.Environ = .empty;

fn stringOf(comptime name: []const u8) ?[]const u8 {
    return if (options.testing) sys.env(name) else null;
}
/// Tests have a key and a server of their own.
fn publicKey() ![32]u8 {
    if (options.testing) return sys.unhex(32, stringOf("QUIKK_UPDATE_KEY") orelse return error.NoKey);
    return sys.unhex(32, std.mem.trim(u8, @embedFile("release.pub"), " \r\n"));
}

// ---------------------------------------------------------------- news of a version

pub const Release = struct {
    version: []const u8,
    /// The lines with files.
    list: []const u8,

    const Found = struct { hash: [32]u8, size: usize };
    fn find(r: Release, name: []const u8) !Found {
        var lines = std.mem.tokenizeScalar(u8, r.list, '\n');
        while (lines.next()) |line| {
            var parts = std.mem.tokenizeScalar(u8, line, ' ');
            const hash = parts.next() orelse continue;
            const size = parts.next() orelse continue;
            if (!std.mem.eql(u8, parts.rest(), name)) continue;
            const out: Found = .{ .hash = try sys.unhex(32, hash), .size = try std.fmt.parseInt(usize, size, 10) };
            if (out.size == 0 or out.size > max_file) return error.BadNews;
            return out;
        }
        return error.NotForThisSystem;
    }
};

const first_line = "quikk release 1\n";
const context = "quikk/release/v1\n";

/// Checks who wrote it. The result points into `text`.
pub fn read(text: []const u8, key: [32]u8) !Release {
    if (text.len > max_news or !std.mem.startsWith(u8, text, first_line)) return error.BadNews;
    const mark = "\nsignature ";
    const cut = (std.mem.lastIndexOf(u8, text, mark) orelse return error.BadNews) + 1;
    const proof = std.mem.trimEnd(u8, text[cut + mark.len - 1 ..], "\n");
    const sig: Ed25519.Signature = .fromBytes(sys.unhex(64, proof) catch return error.BadNews);
    var v = sig.verifier(Ed25519.PublicKey.fromBytes(key) catch return error.BadNews) catch return error.NotSigned;
    v.update(context);
    v.update(text[0..cut]);
    v.verify() catch return error.NotSigned;
    const rest = text[first_line.len..cut];
    const word = "version ";
    if (!std.mem.startsWith(u8, rest, word)) return error.BadNews;
    const end = std.mem.indexOfScalar(u8, rest, '\n') orelse return error.BadNews;
    const name = rest[word.len..end];
    if (name.len > 32) return error.BadNews;
    _ = std.SemanticVersion.parse(name) catch return error.BadNews;
    return .{ .version = name, .list = rest[end + 1 ..] };
}

pub fn newer(a: []const u8, than: []const u8) bool {
    const x = std.SemanticVersion.parse(a) catch return false;
    const y = std.SemanticVersion.parse(than) catch return false;
    return x.order(y) == .gt;
}

// ---------------------------------------------------------------- what we know

pub const State = enum { idle, checking, loading, current, ready, failed };

var lock: sys.Mutex = .{};
var state: State = .idle;
var problem: anyerror = error.None;
/// The newest news so far, to pass on. Empty while it is nothing new.
var news: []const u8 = "";
/// The newest version that is already in place, perhaps waiting for a restart.
var have: []const u8 = version;
var on = false;
var running = false;
var started_at: i64 = 0;
var round: u32 = 0;
var due: i64 = 0;
var every: i64 = 0;
/// Whether GitHub is asked at all the next time, or only the news that we have used.
var ask_first = true;

/// Called from any thread when something above changes.
pub var changed: ?*const fn () void = null;
/// Passes news on to everybody we are connected to.
pub var spread: ?*const fn (text: []const u8) void = null;
/// Runs a new version right away, for a relay. Otherwise it waits for a restart.
pub var restart: ?*const fn (path: []const u8) void = null;

pub const Seen = struct { state: State, on: bool, problem: anyerror, ready: [32]u8, ready_len: usize, out: [32]u8, out_len: usize };
pub fn look() Seen {
    lock.lock();
    defer lock.unlock();
    var s: Seen = .{ .state = state, .on = on, .problem = problem, .ready = undefined, .ready_len = have.len, .out = undefined, .out_len = 0 };
    @memcpy(s.ready[0..have.len], have);
    if (news.len > 0) if (read(news, publicKey() catch return s)) |r| {
        s.out_len = r.version.len;
        @memcpy(s.out[0..r.version.len], r.version);
    } else |_| {};
    return s;
}
fn tell(s: State) void {
    lock.lock();
    state = s;
    lock.unlock();
    if (changed) |f| f();
}

/// What to say to somebody we just connected to. Free it.
pub fn current() ?[]const u8 {
    lock.lock();
    defer lock.unlock();
    return if (news.len > 0) gpa.dupe(u8, news) catch null else null;
}

/// News from anywhere. Returns whether it was new, and an error if somebody made it up.
pub fn hear(text: []const u8) !bool {
    const r = try read(text, try publicKey());
    lock.lock();
    defer lock.unlock();
    if (!newer(r.version, version)) return false;
    if (news.len > 0) if (!newer(r.version, (read(news, try publicKey()) catch unreachable).version)) return false;
    const mine = try gpa.dupe(u8, text);
    gpa.free(news);
    news = mine;
    // Not everybody at the same moment.
    ask_first = false;
    due = sys.now() + if (options.testing) 0 else std.mem.readInt(u16, &sys.randomBytes(2), .little) * 4;
    return true;
}

/// Turns it on or off. `minutes` is how often to ask GitHub; zero is only now.
pub fn set(want: bool, minutes: u32) void {
    lock.lock();
    defer lock.unlock();
    every = @as(i64, minutes) * 60 * 1000;
    if (on == want) return;
    on = want;
    ask_first = true;
    due = 0;
    if (!on or running) return;
    running = true;
    (std.Thread.spawn(.{}, loop, .{}) catch {
        running = false;
        return;
    }).detach();
}
pub fn checkNow() void {
    lock.lock();
    defer lock.unlock();
    ask_first = true;
    due = 0;
}

fn loop() void {
    const patience = 60 * 60 * 1000;
    while (true) : (sys.sleepMs(500)) {
        const now = sys.now();
        lock.lock();
        const busy = (state == .checking or state == .loading) and now - started_at < patience;
        if (!on or busy or due > now) {
            lock.unlock();
            continue;
        }
        const ask = ask_first or news.len == 0;
        ask_first = true;
        due = if (every > 0) now + every else std.math.maxInt(i64);
        started_at = now;
        round += 1;
        const mine = round;
        state = .checking;
        lock.unlock();
        (std.Thread.spawn(.{}, attempt, .{ mine, ask }) catch continue).detach();
    }
}

fn attempt(mine: u32, ask: bool) void {
    const result = tryAttempt(mine, ask);
    lock.lock();
    // One that hung for an hour has been given up on.
    const ours = round == mine;
    if (ours) {
        if (result) |s| state = s else |e| {
            std.log.warn("could not update: {t}", .{e});
            state = .failed;
            problem = e;
            due = @min(due, sys.now() + 60 * 60 * 1000);
        }
    }
    lock.unlock();
    if (ours) if (changed) |f| f();
}

fn tryAttempt(mine: u32, ask: bool) !State {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(gpa, .{ .environ = environ });
    defer threaded.deinit();
    const io = threaded.io();
    if (ask) {
        const text = try fetch(a, io, stringOf("QUIKK_NEWS_URL") orelse news_url, max_news);
        if (hear(text) catch |e| return e) if (spread) |f| f(text);
    }
    const text = current() orelse return .current;
    defer gpa.free(text);
    const r = try read(text, try publicKey());
    lock.lock();
    const wanted = on and newer(r.version, have);
    const waiting = !std.mem.eql(u8, have, version);
    lock.unlock();
    if (!wanted) return if (waiting) .ready else .current;
    const to = try place(a, io);
    tell(.loading);
    const file = try r.find(asset);
    const url = try std.fmt.allocPrint(a, "{s}{s}/{s}", .{ stringOf("QUIKK_FILES_URL") orelse files_url, r.version, asset });
    const bytes = try fetch(a, io, url, file.size);
    var hash: [32]u8 = undefined;
    Sha256.hash(bytes, &hash, .{});
    if (bytes.len != file.size or !std.mem.eql(u8, &hash, &file.hash)) return error.WrongFile;
    lock.lock();
    const still = round == mine and on;
    lock.unlock();
    if (!still) return .idle;
    try put(a, io, bytes, to, r.version);
    lock.lock();
    have = gpa.dupe(u8, r.version) catch have;
    lock.unlock();
    if (restart) |f| f(to);
    return .ready;
}

fn fetch(a: Allocator, io: std.Io, url: []const u8, max: usize) ![]u8 {
    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();
    const buf = try a.alloc(u8, max);
    var w: std.Io.Writer = .fixed(buf);
    const r = try client.fetch(.{ .location = .{ .url = url }, .response_writer = &w, .keep_alive = false, .headers = .{ .user_agent = .{ .override = "quikk" }, .accept_encoding = .omit } });
    if (r.status != .ok) return error.NotThere;
    return buf[0..w.end];
}

// ---------------------------------------------------------------- putting it in place

const arch = @tagName(builtin.cpu.arch);
/// Set for a relay, which keeps new versions with its other files.
pub var copy: ?[]const u8 = null;
/// Our file in a release. A build without a system library runs on any Linux, as a relay.
pub const asset = switch (builtin.os.tag) {
    .macos => "Quikk-macos-" ++ arch ++ ".zip",
    .windows => "Quikk-windows-" ++ arch ++ ".exe",
    else => if (builtin.abi.isMusl()) "quikk-relay-linux-" ++ arch else "Quikk-linux-" ++ arch ++ ".AppImage",
};

/// Where the program is that runs now, as somebody would copy it.
fn place(a: Allocator, io: std.Io) ![]const u8 {
    if (copy) |x| return x;
    if (builtin.os.tag == .linux) return sys.env("APPIMAGE") orelse error.NotInstalled;
    const exe = try std.process.executablePathAlloc(io, a);
    if (builtin.os.tag != .macos) return exe;
    const end = ".app/Contents/MacOS/";
    const cut = std.mem.lastIndexOf(u8, exe, end) orelse return error.NotInstalled;
    // macOS runs programs from a hidden copy until somebody moves them.
    if (std.mem.indexOf(u8, exe, "/AppTranslocation/") != null) return error.NotMoved;
    return exe[0 .. cut + 4];
}
/// Whether this copy of Quikk could be replaced. Null when it can, or why not.
pub fn obstacle() ?anyerror {
    if (options.testing and stringOf("QUIKK_NEWS_URL") == null) return error.NotInstalled;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var threaded: std.Io.Threaded = .init(gpa, .{ .environ = environ });
    defer threaded.deinit();
    _ = place(arena.allocator(), threaded.io()) catch |e| return e;
    return null;
}

/// Which version a program says it is, if it runs at all.
pub fn versionOf(a: Allocator, io: std.Io, exe: []const u8) ![]const u8 {
    const r = std.process.run(a, io, .{ .argv = &.{ exe, "--version" }, .stdout_limit = .limited(4096), .stderr_limit = .limited(1 << 16), .timeout = .{ .duration = .{ .raw = .fromSeconds(30), .clock = .awake } } }) catch return error.DoesNotRun;
    if (r.term != .exited or r.term.exited != 0) return error.DoesNotRun;
    const text = std.mem.trim(u8, r.stdout, " \r\n");
    return if (std.mem.startsWith(u8, text, "quikk ")) text[6..] else error.DoesNotRun;
}
fn mustBe(a: Allocator, io: std.Io, exe: []const u8, want: []const u8) !void {
    if (!std.mem.eql(u8, try versionOf(a, io, exe), want)) return error.DoesNotRun;
}

extern "c" fn renamex_np(from: [*:0]const u8, to: [*:0]const u8, flags: c_uint) c_int;

fn put(a: Allocator, io: std.Io, bytes: []const u8, to: []const u8, want: []const u8) !void {
    if (builtin.os.tag == .macos and copy == null) {
        // Beside the old one, since only then can they trade places in one step.
        const dir = try std.fmt.allocPrint(a, "{s}/.quikk-update", .{std.fs.path.dirname(to).?});
        const cwd = std.Io.Dir.cwd();
        cwd.deleteTree(io, dir) catch {};
        defer cwd.deleteTree(io, dir) catch {};
        sys.makeDir(dir) catch return error.NotAllowed;
        const zip = try std.fmt.allocPrint(a, "{s}/new.zip", .{dir});
        sys.writeFile(zip, bytes) catch return error.NotAllowed;
        const r = try std.process.run(a, io, .{ .argv = &.{ "/usr/bin/ditto", "-x", "-k", zip, dir } });
        if (r.term != .exited or r.term.exited != 0) return error.WrongFile;
        const fresh = try std.fmt.allocPrintSentinel(a, "{s}/Quikk.app", .{dir}, 0);
        try mustBe(a, io, try std.fmt.allocPrint(a, "{s}/Contents/MacOS/Quikk", .{fresh}), want);
        const swap = 2;
        if (renamex_np(fresh, try a.dupeSentinel(u8, to, 0), swap) != 0) return error.NotAllowed;
        return;
    }
    const fresh = try std.fmt.allocPrint(a, "{s}.new{s}", .{ to, builtin.os.tag.exeFileExt(builtin.cpu.arch) });
    sys.writeFile(fresh, bytes) catch return error.NotAllowed;
    errdefer sys.unlink(fresh);
    sys.allowRunning(fresh);
    try mustBe(a, io, fresh, want);
    if (builtin.os.tag == .windows) {
        // A program that runs can't be replaced there, only moved out of the way.
        const old = try oldName(a, to);
        sys.rename(to, old) catch return error.NotAllowed;
        errdefer sys.rename(old, to) catch {};
        sys.rename(fresh, to) catch return error.NotAllowed;
    } else sys.rename(fresh, to) catch return error.NotAllowed;
}
fn oldName(a: Allocator, to: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}.old", .{to});
}
/// Removes what an update had to leave behind.
pub fn tidy() void {
    if (builtin.os.tag != .windows) return;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var threaded: std.Io.Threaded = .init(gpa, .{ .environ = environ });
    defer threaded.deinit();
    sys.unlink(oldName(arena.allocator(), place(arena.allocator(), threaded.io()) catch return) catch return);
}

/// Starts the version that is in place now, which waits until we are gone.
pub fn startAgain() !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(gpa, .{ .environ = environ });
    defer threaded.deinit();
    const io = threaded.io();
    const to = try place(a, io);
    const me = try std.fmt.allocPrint(a, "{d}", .{sys.processId()});
    const mac = builtin.os.tag == .macos;
    const argv: []const []const u8 = if (mac and !options.testing) &.{ "/usr/bin/open", "-n", to, "--args", "--after", me } else &.{ if (mac) try std.fmt.allocPrint(a, "{s}/Contents/MacOS/Quikk", .{to}) else to, "--after", me };
    _ = try std.process.spawn(io, .{ .argv = argv });
}

// ---------------------------------------------------------------- a relay's own copy

/// How often a new version may stop early before the one it came from takes over again.
const max_tries = 3;
fn triesFile(a: Allocator) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}.tries", .{copy.?});
}

/// If a relay has a newer version among its files, that one takes over and this does not
/// return. The program that was installed stays as it was, to fall back on.
pub fn handOver(dir: []const u8, args: []const [:0]const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(gpa, .{ .environ = environ });
    defer threaded.deinit();
    const io = threaded.io();
    copy = try std.fmt.allocPrint(gpa, "{s}/quikk-latest", .{dir});
    if (sys.env(handed) != null) return;
    const tries = try triesFile(a);
    const it = versionOf(a, io, copy.?) catch return;
    if (!newer(it, version)) return;
    const text = (try sys.readFile(tries)) orelse try gpa.dupe(u8, "0");
    defer gpa.free(text);
    const count = std.fmt.parseInt(u32, text, 10) catch 0;
    if (count >= max_tries) {
        // Nor is it worth fetching again.
        have = try gpa.dupe(u8, it);
        return error.KeepsStopping;
    }
    try sys.writeFile(tries, try std.fmt.allocPrint(a, "{d}", .{count + 1}));
    try become(a, io, args);
}
const handed = "QUIKK_HANDED_OVER";
fn become(a: Allocator, io: std.Io, args: []const [:0]const u8) !void {
    if (builtin.os.tag == .windows) return error.NotInstalled;
    // Nothing that is open here should stay open there.
    for (3..4096) |fd| _ = std.c.fcntl(@intCast(fd), std.c.F.SETFD, @as(c_int, std.c.FD_CLOEXEC));
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.append(a, copy.?);
    for (args) |x| try argv.append(a, x);
    var env = try environ.createMap(a);
    try env.put(handed, "1");
    return std.process.replace(io, .{ .argv = argv.items, .environ_map = &env });
}
/// Replaces this program by the version that was just put in place.
pub fn becomeLatest(args: []const [:0]const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var threaded: std.Io.Threaded = .init(gpa, .{ .environ = environ });
    defer threaded.deinit();
    const a = arena.allocator();
    // Its first try. It counts as good once it has run for a while.
    try sys.writeFile(try triesFile(a), "1");
    try become(a, threaded.io(), args);
}
/// Called once this version has run for a while.
pub fn works() void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    if (copy != null and sys.env(handed) != null) sys.unlink(triesFile(arena.allocator()) catch return);
}

// ---------------------------------------------------------------- tests

fn signed(a: Allocator, pair: Ed25519.KeyPair, body: []const u8) ![]const u8 {
    const s = try pair.sign(try std.mem.concat(a, u8, &.{ context, body }), null);
    return std.fmt.allocPrint(a, "{s}signature {s}\n", .{ body, &sys.hex(s.toBytes()) });
}

test "only signed news counts" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const pair = try Ed25519.KeyPair.generateDeterministic(@splat(3));
    const key = pair.public_key.toBytes();
    const body = first_line ++ "version 0.2.0\n" ++ "abababababababababababababababababababababababababababababababab" ++ " 1234 Quikk-macos-aarch64.zip\n";
    const text = try signed(a, pair, body);
    const r = try read(text, key);
    try std.testing.expectEqualStrings("0.2.0", r.version);
    const f = try r.find("Quikk-macos-aarch64.zip");
    try std.testing.expectEqual(1234, f.size);
    try std.testing.expectEqual(@as([32]u8, @splat(0xab)), f.hash);
    try std.testing.expectError(error.NotForThisSystem, r.find("Quikk-macos"));
    // Every letter counts.
    for (0..text.len - 1) |i| {
        const bad = try a.dupe(u8, text);
        bad[i] ^= 1;
        try std.testing.expect(std.meta.isError(read(bad, key)));
    }
    const other = try Ed25519.KeyPair.generateDeterministic(@splat(4));
    try std.testing.expectError(error.NotSigned, read(text, other.public_key.toBytes()));
    try std.testing.expectError(error.BadNews, read(body, key));
    // A list from before does not vouch for lines that were added.
    try std.testing.expect(std.meta.isError(read(try std.mem.concat(a, u8, &.{ text, "more\n" }), key)));
}

test "versions only go up" {
    try std.testing.expect(newer("0.2.0", "0.1.9"));
    try std.testing.expect(newer("0.10.0", "0.9.0"));
    try std.testing.expect(!newer("0.1.0", "0.1.0"));
    try std.testing.expect(!newer("0.1.0-beta", "0.1.0"));
    try std.testing.expect(!newer("nonsense", "0.1.0"));
}
