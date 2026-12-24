//! A node without a window. Reads `command {json}` lines and prints JSON lines, which is
//! handy for tests and for keeping a node running on a computer that is always on.
//!
//! When it can be reached from outside it also relays for people who cannot connect directly.
//!
//!   quikk-node <data folder> [port, or none to only call others] [ask]
//!
//! `quikk-node show <data folder>` prints what a folder holds, opened with its key file.
//! `quikk-node restore <data folder> <backup>` puts a backup in place, with the same key file.
//!
//! With `ask` it relays for nobody until told `offer {"value":"on"}`, like the app.
const std = @import("std");
const core = @import("core");

var out_lock: core.sys.Mutex = .{};

fn print(text: []const u8) void {
    out_lock.lock();
    defer out_lock.unlock();
    core.sys.output(text);
    core.sys.output("\n");
}

fn hear(from: [32]u8, what: core.node.Heard, sound: []const u8) void {
    var buf: [4096]u8 = undefined;
    print(std.fmt.bufPrint(&buf, "{{\"type\":\"sound\",\"from\":\"{s}\",\"what\":\"{t}\",\"data\":\"{x}\"}}", .{ &core.sys.hex(from), what, sound }) catch return);
}

fn see(from: [32]u8, kind: core.screen.Kind, w: u16, h: u16, data: []const u8) void {
    var buf: [256]u8 = undefined;
    print(std.fmt.bufPrint(&buf, "{{\"type\":\"picture\",\"from\":\"{s}\",\"what\":\"{t}\",\"w\":{d},\"h\":{d},\"size\":{d},\"first\":{d}}}", .{ &core.sys.hex(from), kind, w, h, data.len, data[0] }) catch return);
}

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = core.sys.gpa;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const args = try init.args.toSlice(arena.allocator());
    if (args.len < 2) {
        std.debug.print("usage: quikk-node <data folder> [port, or none]\n", .{});
        std.process.exit(2);
    }
    if (args.len == 3 and std.mem.eql(u8, args[1], "show")) return core.sys.output(try core.keys.show(arena.allocator(), args[2]));
    if (args.len == 4 and std.mem.eql(u8, args[1], "restore")) return core.keys.restoreFile(arena.allocator(), args[2], args[3]);
    const port: ?u16 = if (args.len < 3) core.node.default_port else if (std.mem.eql(u8, args[2], "none")) null else try std.fmt.parseInt(u16, args[2], 10);
    const node = try core.node.Node.start(.{ .dir = args[1], .port = port, .guests = 1000, .mail_limit = 4 << 30, .direct = port != null and args.len < 4, .relay = if (args.len < 4) true else null, .hear = hear, .see = see, .emit = print });

    var line: std.ArrayList(u8) = .empty;
    var buf: [4096]u8 = undefined;
    while (true) {
        const n = core.sys.input(&buf);
        // With no input, as when run as a service, just keep the node going.
        if (n == 0) while (true) core.sys.sleepMs(60_000);
        for (buf[0..n]) |ch| {
            if (ch != '\n') {
                try line.append(gpa, ch);
                continue;
            }
            defer line.clearRetainingCapacity();
            var a: std.heap.ArenaAllocator = .init(gpa);
            defer a.deinit();
            const text = std.mem.trim(u8, line.items, " \r");
            if (text.len == 0) continue;
            const cut = std.mem.indexOfScalar(u8, text, ' ') orelse text.len;
            const rest = std.mem.trim(u8, text[cut..], " ");
            if (std.mem.eql(u8, text[0..cut], "speak")) {
                node.speak(.voice, rest);
                print("{\"type\":\"reply\",\"ok\":{}}");
                continue;
            }
            if (std.mem.eql(u8, text[0..cut], "mute")) {
                node.setMuted(std.mem.eql(u8, rest, "on"), false);
                print("{\"type\":\"reply\",\"ok\":{}}");
                continue;
            }
            // Followed by the space, and the channel. Nothing after it means no longer.
            if (std.mem.eql(u8, text[0..cut], "typing")) {
                const gap = std.mem.indexOfScalar(u8, rest, ' ') orelse rest.len;
                node.sendTyping(core.sys.unhex(32, rest[0..gap]) catch continue, std.mem.trim(u8, rest[gap..], " "), gap < rest.len);
                print("{\"type\":\"reply\",\"ok\":{}}");
                continue;
            }
            if (std.mem.eql(u8, text[0..cut], "share")) {
                core.screen.share(node, .screen, std.mem.eql(u8, rest, "on"));
                print("{\"type\":\"reply\",\"ok\":{}}");
                continue;
            }
            if (std.mem.eql(u8, text[0..cut], "film")) {
                core.screen.share(node, .camera, std.mem.eql(u8, rest, "on"));
                print("{\"type\":\"reply\",\"ok\":{}}");
                continue;
            }
            if (std.mem.eql(u8, text[0..cut], "look")) {
                core.screen.watchCameras(node, std.mem.eql(u8, rest, "on"));
                print("{\"type\":\"reply\",\"ok\":{}}");
                continue;
            }
            // Sound that goes with the screen.
            if (std.mem.eql(u8, text[0..cut], "play")) {
                node.speak(.screen, rest);
                print("{\"type\":\"reply\",\"ok\":{}}");
                continue;
            }
            if (std.mem.eql(u8, text[0..cut], "watch")) {
                core.screen.watch(node, core.sys.unhex(32, rest) catch null);
                print("{\"type\":\"reply\",\"ok\":{}}");
                continue;
            }
            // Sends a made-up picture of so many bytes, if anybody is ready for it.
            if (std.mem.eql(u8, text[0..cut], "show") or std.mem.eql(u8, text[0..cut], "pose")) {
                const kind: core.screen.Kind = if (text[0] == 's') .screen else .camera;
                const size = try std.fmt.parseInt(usize, rest, 10);
                const data = try a.allocator().alloc(u8, size);
                const w = core.screen.watchers(node, kind);
                @memset(data, @intFromBool(w.whole));
                if (w.ready > 0) core.screen.show(node, kind, 640, 480, data, w.whole);
                print(try std.fmt.allocPrint(a.allocator(), "{{\"type\":\"reply\",\"ok\":{{\"ready\":{d},\"all\":{d},\"whole\":{}}}}}", .{ w.ready, w.all, w.whole }));
                continue;
            }
            if (node.call(a.allocator(), text[0..cut], if (rest.len > 0) rest else "{}")) |reply|
                print(try std.fmt.allocPrint(a.allocator(), "{{\"type\":\"reply\",\"ok\":{s}}}", .{reply}))
            else |e|
                print(try std.fmt.allocPrint(a.allocator(), "{{\"type\":\"reply\",\"error\":\"{t}\"}}", .{e}));
        }
    }
}
