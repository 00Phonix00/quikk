//! Files and pictures that somebody drops on the window or pastes.
const std = @import("std");
const gpa = std.heap.c_allocator;

/// Rows of 0xFFRRGGBB. The pixels belong to whoever gets it.
pub const Image = struct {
    px: []u32,
    w: usize,
    h: usize,

    pub fn init(w: usize, h: usize) ?Image {
        const px = gpa.alloc(u32, w * h) catch return null;
        // What shows through where a picture is transparent.
        @memset(px, 0xffffffff);
        return .{ .px = px, .w = w, .h = h };
    }
    pub fn deinit(i: Image) void {
        gpa.free(i.px);
    }
};
pub const Taken = union(enum) {
    /// Where it is. Only valid during the call.
    file: []const u8,
    picture: Image,
};

/// The size of a picture that has to fit in a square of `most`, never larger than it was.
pub fn fit(w: usize, h: usize, most: usize) [2]usize {
    const long = @max(w, h);
    if (long <= most) return .{ w, h };
    return .{ @max(1, w * most / long), @max(1, h * most / long) };
}

/// Calls `f` with the path of each file in a list of links, as desktops on Linux hand them over.
pub fn eachFile(list: []const u8, f: *const fn ([]const u8) void) bool {
    var any = false;
    var lines = std.mem.tokenizeAny(u8, list, "\r\n");
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "file://")) continue;
        const rest = line[7..];
        // The name of the computer may come first.
        const own = gpa.dupe(u8, rest[std.mem.indexOfScalar(u8, rest, '/') orelse continue ..]) catch return any;
        defer gpa.free(own);
        any = true;
        f(std.Uri.percentDecodeInPlace(own));
    }
    return any;
}

test "links to files" {
    const got = struct {
        var paths: std.ArrayList(u8) = .empty;
        fn add(p: []const u8) void {
            paths.appendSlice(gpa, p) catch {};
            paths.append(gpa, '|') catch {};
        }
    };
    defer got.paths.deinit(gpa);
    try std.testing.expect(eachFile("file:///home/a%20b/%C3%A9.png\r\nhttps://example.org/x\r\nfile://host/c\r\n", got.add));
    try std.testing.expectEqualStrings("/home/a b/é.png|/c|", got.paths.items);
    try std.testing.expect(!eachFile("just text", got.add));
}
test "large pictures shrink" {
    try std.testing.expectEqual([2]usize{ 2048, 1024 }, fit(4096, 2048, 2048));
    try std.testing.expectEqual([2]usize{ 10, 20 }, fit(10, 20, 2048));
    try std.testing.expectEqual([2]usize{ 1, 2048 }, fit(1, 9000, 2048));
}
