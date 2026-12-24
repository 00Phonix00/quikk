//! Quikk for the desktop: a window drawn in Zig on one side, a peer-to-peer node on the other.
//! With `--headless` it is only a relay.
const std = @import("std");
const core = @import("core");
const headless = @import("headless.zig");
const gpa = std.heap.c_allocator;

pub fn main(init: std.process.Init.Minimal) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const args = (try init.args.toSlice(arena.allocator()))[1..];
    core.update.environ = init.environ;
    if (args.len == 1 and std.mem.eql(u8, args[0], "--version")) return core.sys.output("quikk " ++ core.update.version ++ "\n");
    // Started by the version before this one, which is about to close.
    if (args.len == 2 and std.mem.eql(u8, args[0], "--after")) core.sys.waitFor(std.fmt.parseInt(u32, args[1], 10) catch 0);
    if (headless.wanted(args)) return headless.run(args);
    return window();
}

/// Where this system wants programs to keep their things.
fn folder() ![]const u8 {
    const env = core.sys.env;
    if (env("QUIKK_DATA")) |d| return d;
    switch (@import("builtin").os.tag) {
        .windows => return std.fmt.allocPrint(gpa, "{s}\\Quikk", .{env("LOCALAPPDATA") orelse return error.NoHome}),
        .macos => return std.fmt.allocPrint(gpa, "{s}/Library/Application Support/Quikk", .{env("HOME") orelse return error.NoHome}),
        else => {
            if (env("XDG_DATA_HOME")) |d| if (d.len > 0 and d[0] == '/') return std.fmt.allocPrint(gpa, "{s}/quikk", .{d});
            return std.fmt.allocPrint(gpa, "{s}/.local/share/quikk", .{env("HOME") orelse return error.NoHome});
        },
    }
}

fn window() !void {
    const husk = @import("husk");
    const app = @import("app/app.zig");
    const data = try folder();
    core.update.tidy();
    app.begin(data) catch |e| {
        std.log.err("could not start: {t}", .{e});
        std.process.exit(1);
    };
    try husk.run(.{ .title = "Quikk", .min_width = 880, .min_height = 520, .draw = app.draw, .take = app.files.take });
}
