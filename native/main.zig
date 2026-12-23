//! Quikk for the desktop: a window drawn in Zig on one side, a peer-to-peer node on the other.
const std = @import("std");
const core = @import("core");
const husk = @import("husk");
const app = @import("app/app.zig");
const gpa = std.heap.c_allocator;

fn env(name: [*:0]const u8) ?[]const u8 {
    return std.mem.span(std.c.getenv(name) orelse return null);
}

pub fn main() !void {
    const data = env("QUIKK_DATA") orelse
        try std.fmt.allocPrint(gpa, "{s}/Library/Application Support/Quikk", .{env("HOME") orelse return error.NoHome});
    const node = core.node.Node.start(.{ .dir = data, .emit = app.news, .hear = app.hear }) catch |e| {
        std.log.err("could not start: {t}", .{e});
        std.process.exit(1);
    };
    app.start(node);
    try husk.run(.{ .title = "Quikk", .min_width = 880, .min_height = 520, .draw = app.draw });
}
