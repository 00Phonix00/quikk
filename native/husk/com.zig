//! Just enough to talk to the parts of Windows that are objects.
const std = @import("std");

/// The first thing in an object is a pointer to the list of what it can do.
pub const Object = *const *const [64]*const anyopaque;
pub const Guid = extern struct { a: u32, b: u16, c: u16, d: [8]u8 };

pub fn guid(comptime text: *const [36]u8) Guid {
    return comptime blk: {
        @setEvalBranchQuota(4000);
        var d: [8]u8 = undefined;
        for (&d, [_]usize{ 19, 21, 24, 26, 28, 30, 32, 34 }) |*x, at| x.* = std.fmt.parseInt(u8, text[at..][0..2], 16) catch unreachable;
        break :blk .{
            .a = std.fmt.parseInt(u32, text[0..8], 16) catch unreachable,
            .b = std.fmt.parseInt(u16, text[9..13], 16) catch unreachable,
            .c = std.fmt.parseInt(u16, text[14..18], 16) catch unreachable,
            .d = d,
        };
    };
}
pub fn method(o: Object, comptime at: usize, comptime F: type) F {
    return @ptrCast(@alignCast(o.*[at]));
}
pub fn release(o: Object) void {
    _ = method(o, 2, *const fn (Object) callconv(.winapi) u32)(o);
}
pub fn check(result: i32) !void {
    if (result < 0) {
        std.log.warn("Windows said 0x{x:0>8}", .{@as(u32, @bitCast(result))});
        return error.Refused;
    }
}
extern "ole32" fn CoInitializeEx(reserved: ?*anyopaque, how: u32) callconv(.winapi) i32;
/// On every thread that uses objects.
pub fn begin() void {
    _ = CoInitializeEx(null, 0);
}

test "names of interfaces" {
    const g = guid("1cb9ad4c-dbfa-4c32-b178-c2f568a703b2");
    try std.testing.expectEqual(0x1cb9ad4c, g.a);
    try std.testing.expectEqual(0x4c32, g.c);
    try std.testing.expectEqualSlices(u8, &.{ 0xb1, 0x78, 0xc2, 0xf5, 0x68, 0xa7, 0x03, 0xb2 }, &g.d);
}
