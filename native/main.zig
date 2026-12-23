//! Quikk for the desktop: a window drawn in Zig on one side, a peer-to-peer node on the other.
//! With `--headless` it is only a relay, which is also all there is outside macOS for now.
const std = @import("std");
const core = @import("core");
const headless = @import("headless.zig");
const gpa = std.heap.c_allocator;

pub fn main(init: std.process.Init.Minimal) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const args = (try init.args.toSlice(arena.allocator()))[1..];
    if (headless.wanted(args)) return headless.run(args);
    if (comptime @import("builtin").os.tag == .macos) return window();
    const text = "Quikk has a window only on macOS for now. To run a relay: quikk --headless\n";
    _ = std.c.write(2, text, text.len);
    std.process.exit(2);
}

fn env(name: [*:0]const u8) ?[]const u8 {
    return std.mem.span(std.c.getenv(name) orelse return null);
}

fn window() !void {
    const husk = @import("husk");
    const app = @import("app/app.zig");
    const data = env("QUIKK_DATA") orelse
        try std.fmt.allocPrint(gpa, "{s}/Library/Application Support/Quikk", .{env("HOME") orelse return error.NoHome});
    const node = core.node.Node.start(.{ .dir = data, .emit = app.news, .hear = app.hear, .see = @import("app/share.zig").see }) catch |e| {
        std.log.err("could not start: {t}", .{e});
        std.process.exit(1);
    };
    app.start(node);
    try husk.run(.{ .title = "Quikk", .min_width = 880, .min_height = 520, .draw = app.draw });
}
