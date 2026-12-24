//! Whether a key is held down right now, even while another program has the keyboard. Wayland
//! tells nobody but the window in front, so there it only works in Quikk itself.
const std = @import("std");
const builtin = @import("builtin");
const options = @import("options");
const library = @import("library.zig");

pub const Key = enum {
    right_ctrl,
    left_alt,
    f8,
    f9,

    pub fn label(k: Key) []const u8 {
        return switch (k) {
            .right_ctrl => if (builtin.os.tag == .macos) "Right Control" else "Right Ctrl",
            .left_alt => if (builtin.os.tag == .macos) "Left Option" else "Left Alt",
            .f8 => "F8",
            .f9 => "F9",
        };
    }
    /// The numbers Linux gives keys.
    pub fn code(k: Key) u8 {
        return switch (k) {
            .right_ctrl => 97,
            .left_alt => 56,
            .f8 => 66,
            .f9 => 67,
        };
    }
};

/// Set by tests, and by Wayland, for each key.
pub var known: [4]std.atomic.Value(bool) = @splat(.init(false));
pub fn tell(code: u32, is_down: bool) void {
    for (std.enums.values(Key)) |k| if (k.code() == code) known[@backingInt(k)].store(is_down, .monotonic);
}
pub fn letGo() void {
    for (&known) |*k| k.store(false, .monotonic);
}

/// Safe from one thread at a time.
pub fn down(k: Key) bool {
    if (options.testing) return known[@backingInt(k)].load(.monotonic);
    switch (builtin.os.tag) {
        .windows => {
            const keys = [_]c_int{ 0xa3, 0xa4, 0x77, 0x78 };
            return windows.GetAsyncKeyState(keys[@backingInt(k)]) < 0;
        },
        .macos => {
            const keys = [_]u16{ 62, 58, 100, 101 };
            return mac.CGEventSourceKeyState(1, keys[@backingInt(k)]);
        },
        else => return if (onlyHere()) known[@backingInt(k)].load(.monotonic) else x11.down(k),
    }
}
/// Whether it only works while our window is in front.
pub fn onlyHere() bool {
    return builtin.os.tag == .linux and @import("linux.zig").on_wayland;
}

const windows = struct {
    extern "user32" fn GetAsyncKeyState(k: c_int) callconv(.winapi) i16;
};
const mac = struct {
    extern "c" fn CGEventSourceKeyState(state: i32, key: u16) bool;
};
const x11 = struct {
    const X = struct {
        XOpenDisplay: *const fn (?[*:0]const u8) callconv(.c) ?*anyopaque,
        XQueryKeymap: *const fn (*anyopaque, *[32]u8) callconv(.c) c_int,
    };
    var lib: ?X = null;
    var display: ?*anyopaque = null;
    var tried = false;
    fn down(k: Key) bool {
        if (!tried) {
            tried = true;
            lib = library.load(X, &.{"libX11.so.6"}) catch null;
            // One of its own, because this is asked from another thread.
            if (lib) |l| display = l.XOpenDisplay(null);
        }
        const d = display orelse return false;
        var all: [32]u8 = @splat(0);
        _ = lib.?.XQueryKeymap(d, &all);
        const n = @as(usize, k.code()) + 8;
        return all[n / 8] >> @intCast(n % 8) & 1 != 0;
    }
};
