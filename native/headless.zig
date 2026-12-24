//! `quikk --headless`: no window and no person, only a relay for others. Made for a Linux
//! server that is always on.
const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const sys = core.sys;
const gpa = sys.gpa;

const help =
    \\Usage: quikk --headless [options]
    \\
    \\Runs a Quikk relay. It passes on sealed messages and calls for people who can't
    \\connect directly, and can't read or hear any of it.
    \\
    \\  --port <number>       Port to listen on (47110)
    \\  --data <folder>       Where to keep its files
    \\  --storage <MB>        Most disk space for waiting messages (4096)
    \\  --relay <host:port>   Another relay to connect to; can be given more than once
    \\  --update              Install new versions by itself (Linux only, off otherwise)
    \\  --version             Show the version
    \\  --help                Show this
    \\
    \\It uses internet traffic in both directions, about 100 MB an hour for a call between
    \\two people, and disk space for messages to people who are offline.
    \\Other relays list its address publicly. With --update it asks GitHub for signed news
    \\every 15 minutes, passes it on, and keeps the new version with its other files.
    \\
;

fn print(comptime format: []const u8, args: anytype) void {
    var buf: [2048]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, format ++ "\n", args) catch return;
    sys.output(text);
}
fn fail(comptime format: []const u8, args: anytype) noreturn {
    print(format, args);
    std.process.exit(2);
}
fn quiet(_: []const u8) void {}
fn stop(_: std.c.SIG) callconv(.c) void {
    std.c._exit(0);
}

pub fn wanted(args: []const [:0]const u8) bool {
    for (args) |x| if (std.mem.eql(u8, x, "--headless")) return true;
    return false;
}

fn env(name: []const u8) ?[]const u8 {
    const x = sys.env(name) orelse return null;
    return if (x.len > 0) x else null;
}

fn dataFolder() ![]const u8 {
    if (builtin.os.tag == .windows) if (env("LOCALAPPDATA")) |x| return std.fmt.allocPrint(gpa, "{s}/Quikk Relay", .{x});
    if (builtin.os.tag != .macos) if (env("XDG_DATA_HOME")) |x| return std.fmt.allocPrint(gpa, "{s}/quikk", .{x});
    const home = env("HOME") orelse fail("Say where to keep files with --data <folder>.", .{});
    return std.fmt.allocPrint(gpa, "{s}/{s}", .{ home, if (builtin.os.tag == .macos) "Library/Application Support/Quikk Relay" else ".local/share/quikk" });
}

pub fn run(args: []const [:0]const u8) !void {
    var port: u16 = core.node.default_port;
    var data: ?[]const u8 = null;
    var storage: u64 = 4096;
    var relays: std.ArrayList([]const u8) = .empty;
    var updates = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const name = args[i];
        if (std.mem.eql(u8, name, "--headless")) continue;
        if (std.mem.eql(u8, name, "--help")) {
            print("{s}", .{help});
            return;
        }
        if (std.mem.eql(u8, name, "--update")) {
            if (builtin.os.tag != .linux) fail("--update works on Linux only.", .{});
            updates = true;
            continue;
        }
        const known = for ([_][]const u8{ "--port", "--data", "--storage", "--relay" }) |x| {
            if (std.mem.eql(u8, name, x)) break true;
        } else false;
        if (!known) fail("Unknown option {s}. Try --help.", .{name});
        i += 1;
        if (i == args.len) fail("{s} needs a value. Try --help.", .{name});
        const value = args[i];
        if (std.mem.eql(u8, name, "--port")) {
            port = std.fmt.parseInt(u16, value, 10) catch 0;
            if (port == 0) fail("{s} is not a port. Use a number from 1 to 65535.", .{value});
        } else if (std.mem.eql(u8, name, "--storage")) {
            storage = std.fmt.parseInt(u32, value, 10) catch 0;
            if (storage == 0) fail("{s} is not a size. Write megabytes, such as 1024.", .{value});
        } else if (std.mem.eql(u8, name, "--data")) {
            data = value;
        } else {
            _ = core.net.splitAddress(value) catch fail("Write the relay like example.org:47110.", .{});
            try relays.append(gpa, value);
        }
    }
    const folder = data orelse try dataFolder();
    // The folders above it may not exist on a fresh server.
    sys.makeParents(folder);
    if (updates) {
        sys.makeDir(folder) catch {};
        // Does not come back if there is a newer version to run.
        core.update.handOver(folder, args) catch |e| print("Running version " ++ core.update.version ++ ", because the newer one in {s} does not work ({t}).", .{ folder, e });
    }
    const node = core.node.Node.start(.{ .dir = folder, .port = port, .guests = 1000, .mail_limit = storage << 20, .direct = true, .relay = true, .only_relay = true, .emit = quiet }) catch |e| switch (e) {
        error.Locked => fail("The files in {s} belong to an account whose key is in a keychain. Choose another folder with --data.", .{folder}),
        error.PortInUse => fail("Port {d} is already in use. Choose another with --port.", .{port}),
        else => fail("Could not start with files in {s} ({t}). Another copy may be running.", .{ folder, e }),
    };
    // In a container, nothing stops the first process unless it asks for it.
    if (builtin.os.tag != .windows) {
        const action: std.c.Sigaction = .{ .handler = .{ .handler = stop }, .mask = std.mem.zeroes(std.c.sigset_t), .flags = 0 };
        _ = std.c.sigaction(.TERM, &action, null);
        _ = std.c.sigaction(.INT, &action, null);
    }
    print("Quikk relay " ++ core.update.version ++ " started on port {d}. Its files are in {s}.", .{ node.port, folder });
    if (updates) {
        given = args;
        core.update.restart = startLatest;
        core.update.set(true, 15);
    }
    for (relays.items) |x| {
        const json = try std.json.Stringify.valueAlloc(gpa, .{ .value = x }, .{});
        defer gpa.free(json);
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        _ = node.call(arena.allocator(), "relay", json) catch |e| print("Could not use the relay {s} ({t}).", .{ x, e });
    }
    watch(node);
}

var given: []const [:0]const u8 = &.{};
fn startLatest(_: []const u8) void {
    print("Installed a new version. Starting it now.", .{});
    core.update.becomeLatest(given) catch |e| {
        print("Could not start it ({t}).", .{e});
        // Whatever watches over us starts us again, and then the new one.
        std.process.exit(1);
    };
}

/// Says when something changes that its owner would want to know.
fn watch(node: *core.node.Node) noreturn {
    var reach = node.relay.reach;
    var people: usize = 0;
    var seconds: u32 = 0;
    while (true) : (seconds += 1) {
        sys.sleepMs(1000);
        var public: [260]u8 = undefined;
        node.lock.lock();
        const now = node.relay.reach;
        const guests = core.relay.guests(node);
        const links = node.linkCount(true);
        const size = @min(public.len, node.relay.public.len);
        @memcpy(public[0..size], node.relay.public[0..size]);
        node.lock.unlock();
        if (now != reach) switch (now) {
            .open => print("Others can reach this relay at {s}.", .{public[0..size]}),
            .closed => print("Nobody can reach port {d} from outside. Let TCP port {d} through your firewall or router. Checking again every 5 minutes.", .{ node.port, node.port }),
            .unknown => {},
        };
        reach = now;
        if (seconds == 60) core.update.works();
        if (seconds == 15 and links == 0)
            print("No other relay is connected, so it can't tell whether port {d} is open. Name one with --relay <host:port>.", .{node.port});
        if (seconds % 60 == 0 and guests != people) {
            print("{d} connected.", .{guests});
            people = guests;
        }
    }
}
