const std = @import("std");
pub fn ms(n: u32) void {
    const t: std.c.timespec = .{ .sec = @intCast(n / 1000), .nsec = @intCast(@as(u64, n % 1000) * 1_000_000) };
    _ = std.c.nanosleep(&t, null);
}
