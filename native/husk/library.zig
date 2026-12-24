//! Loads system libraries when they are needed, so Quikk starts without the ones it can spare.
const std = @import("std");

/// Fills in a struct of functions that are named like the ones in the library.
pub fn load(comptime T: type, names: []const [:0]const u8) !T {
    const lib = for (names) |n| {
        if (std.c.dlopen(n, .{ .NOW = true })) |l| break l;
    } else return error.Missing;
    var out: T = undefined;
    inline for (@typeInfo(T).@"struct".field_names) |n| {
        @field(out, n) = @ptrCast(@alignCast(std.c.dlsym(lib, n) orelse return error.Missing));
    }
    return out;
}
