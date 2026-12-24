//! What Unix systems without AppKit have in common.
const std = @import("std");
const c = std.c;

const Tm = extern struct { sec: c_int, min: c_int, hour: c_int, day: c_int, month: c_int, year: c_int, weekday: c_int, yearday: c_int, summer: c_int, offset: c_long, zone: ?[*:0]const u8 };
extern "c" fn localtime_r(t: *const c.time_t, out: *Tm) ?*Tm;
extern "c" fn strftime(buf: [*]u8, len: usize, format: [*:0]const u8, tm: *const Tm) usize;
extern "c" fn setlocale(kind: c_int, name: [*:0]const u8) ?[*:0]const u8;
var ready = false;
var american = false;

/// The time, or the day with its name, the way the settings of the system want it.
pub fn date(arena: std.mem.Allocator, ms: i64, clock: bool) ![]const u8 {
    if (!ready) {
        if (setlocale(if (@import("builtin").os.tag == .linux) 2 else 5, "")) |l| american = std.mem.startsWith(u8, std.mem.span(l), "en_US") or l[0] == 'C';
        ready = true;
    }
    const t: c.time_t = @intCast(@divFloor(ms, 1000));
    var tm: Tm = undefined;
    if (localtime_r(&t, &tm) == null) return "";
    var buf: [128]u8 = undefined;
    if (!clock) return arena.dupe(u8, buf[0..strftime(&buf, buf.len, if (american) "%A, %B %e" else "%A %e %B", &tm)]);
    // Whether a system that is asked for the time says morning or afternoon.
    var noon = tm;
    noon.hour = 15;
    const text = buf[0..strftime(&buf, buf.len, "%X", &noon)];
    const half = std.mem.startsWith(u8, std.mem.trimStart(u8, text, "0 "), "3");
    return arena.dupe(u8, std.mem.trimStart(u8, buf[0..strftime(&buf, buf.len, if (half) "%I:%M %p" else "%H:%M", &tm)], if (half) "0" else ""));
}
