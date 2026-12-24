//! No window at all. Lets the layer above run on a Mac, driven by a test.
const std = @import("std");
const ui = @import("ui.zig");
pub const date = @import("unix.zig").date;

pub const Open = struct { title: []const u8, w: f64, h: f64, min_w: f64, min_h: f64 };
pub fn open(_: Open) !void {
    return error.NoWindow;
}
pub fn wake() void {}
pub fn bar() f32 {
    return 0;
}
pub const Press = enum { move, close, minimize, maximize };
pub fn press(_: Press) void {}
pub fn fullscreen(_: bool) void {}
pub fn step(_: ?u32) bool {
    return false;
}
pub fn show(_: []const u32, _: u32, _: u32) void {}
pub fn cursor(_: ui.Cursor) void {}
pub fn copy(_: []const u8) void {}
pub fn paste() ?[]u8 {
    return null;
}
pub fn play(_: []align(4) u8) void {}
pub fn focused() bool {
    return false;
}
pub fn openLink(_: []const u8) void {}
pub fn pick() ?[]const u8 {
    return null;
}
pub fn readPicture(_: []const u8, _: usize, _: []u32) bool {
    return false;
}
pub fn theme(_: bool, _: ui.Color) void {}
const taken = @import("taken.zig");
pub fn pasteFiles() bool {
    return false;
}
pub fn pastePicture(_: usize) ?taken.Image {
    return null;
}
pub fn readImage(_: []const u8, _: usize) ?taken.Image {
    return null;
}
