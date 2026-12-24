//! Tells the person about something while they look elsewhere, the way their system does that.
const std = @import("std");
const builtin = @import("builtin");
const library = @import("library.zig");
const gpa = std.heap.c_allocator;

const Note = struct { title: [:0]const u8, body: [:0]const u8 };

/// Shows it without waiting. No sound, since Quikk has its own.
pub fn show(title: []const u8, body: []const u8) void {
    const n: Note = .{ .title = gpa.dupeSentinel(u8, title, 0) catch return, .body = gpa.dupeSentinel(u8, body, 0) catch return };
    if (builtin.os.tag == .linux) {
        // The desktop may take its time to answer.
        (std.Thread.spawn(.{}, linux.show, .{n}) catch return done(n)).detach();
        return;
    }
    defer done(n);
    switch (builtin.os.tag) {
        .windows => windows.show(n),
        .macos => mac.show(n),
        else => {},
    }
}
fn done(n: Note) void {
    gpa.free(n.title);
    gpa.free(n.body);
}

const linux = struct {
    const Iter = extern struct { room: [16]usize };
    const Failure = extern struct { name: ?[*:0]const u8 = null, message: ?[*:0]const u8 = null, bits: c_uint = 0, pad: ?*anyopaque = null };
    const Dbus = struct {
        dbus_threads_init_default: *const fn () callconv(.c) c_uint,
        dbus_error_init: *const fn (*Failure) callconv(.c) void,
        dbus_error_free: *const fn (*Failure) callconv(.c) void,
        dbus_bus_get_private: *const fn (c_int, *Failure) callconv(.c) ?*anyopaque,
        dbus_connection_set_exit_on_disconnect: *const fn (*anyopaque, c_uint) callconv(.c) void,
        dbus_connection_send_with_reply_and_block: *const fn (*anyopaque, *anyopaque, c_int, *Failure) callconv(.c) ?*anyopaque,
        dbus_connection_close: *const fn (*anyopaque) callconv(.c) void,
        dbus_connection_unref: *const fn (*anyopaque) callconv(.c) void,
        dbus_message_new_method_call: *const fn ([*:0]const u8, [*:0]const u8, [*:0]const u8, [*:0]const u8) callconv(.c) ?*anyopaque,
        dbus_message_unref: *const fn (*anyopaque) callconv(.c) void,
        dbus_message_iter_init: *const fn (*anyopaque, *Iter) callconv(.c) c_uint,
        dbus_message_iter_init_append: *const fn (*anyopaque, *Iter) callconv(.c) void,
        dbus_message_iter_append_basic: *const fn (*Iter, c_int, *const anyopaque) callconv(.c) c_uint,
        dbus_message_iter_open_container: *const fn (*Iter, c_int, ?[*:0]const u8, *Iter) callconv(.c) c_uint,
        dbus_message_iter_close_container: *const fn (*Iter, *Iter) callconv(.c) c_uint,
        dbus_message_iter_get_arg_type: *const fn (*Iter) callconv(.c) c_int,
        dbus_message_iter_recurse: *const fn (*Iter, *Iter) callconv(.c) void,
        dbus_message_iter_next: *const fn (*Iter) callconv(.c) c_uint,
        dbus_message_iter_get_basic: *const fn (*Iter, *anyopaque) callconv(.c) void,
    };
    const name = "org.freedesktop.Notifications";
    const path = "/org/freedesktop/Notifications";

    fn show(n: Note) void {
        defer done(n);
        tryShow(n) catch |e| std.log.warn("could not notify: {t}", .{e});
    }
    fn tryShow(n: Note) !void {
        const d = try library.load(Dbus, &.{"libdbus-1.so.3"});
        _ = d.dbus_threads_init_default();
        var failure: Failure = .{};
        d.dbus_error_init(&failure);
        defer d.dbus_error_free(&failure);
        const bus = d.dbus_bus_get_private(0, &failure) orelse return error.NoBus;
        defer {
            d.dbus_connection_close(bus);
            d.dbus_connection_unref(bus);
        }
        d.dbus_connection_set_exit_on_disconnect(bus, 0);

        // Some read the text as markup, where people's own signs would do something.
        const body = if (try readsMarkup(&d, bus)) try escaped(n.body) else try gpa.dupeSentinel(u8, n.body, 0);
        defer gpa.free(body);
        const m = d.dbus_message_new_method_call(name, path, name, "Notify") orelse return error.NoMemory;
        defer d.dbus_message_unref(m);
        var at: Iter = undefined;
        d.dbus_message_iter_init_append(m, &at);
        const zero: u32 = 0;
        const usual: i32 = -1;
        const own: [*:0]const u8 = "Quikk";
        const icon: [*:0]const u8 = "quikk";
        _ = d.dbus_message_iter_append_basic(&at, 's', @ptrCast(&own));
        _ = d.dbus_message_iter_append_basic(&at, 'u', &zero);
        _ = d.dbus_message_iter_append_basic(&at, 's', @ptrCast(&icon));
        _ = d.dbus_message_iter_append_basic(&at, 's', @ptrCast(&n.title.ptr));
        _ = d.dbus_message_iter_append_basic(&at, 's', @ptrCast(&body.ptr));
        var list: Iter = undefined;
        _ = d.dbus_message_iter_open_container(&at, 'a', "s", &list);
        _ = d.dbus_message_iter_close_container(&at, &list);
        _ = d.dbus_message_iter_open_container(&at, 'a', "{sv}", &list);
        var entry: Iter = undefined;
        var v: Iter = undefined;
        const key: [*:0]const u8 = "suppress-sound";
        const yes: u32 = 1;
        _ = d.dbus_message_iter_open_container(&list, 'e', null, &entry);
        _ = d.dbus_message_iter_append_basic(&entry, 's', @ptrCast(&key));
        _ = d.dbus_message_iter_open_container(&entry, 'v', "b", &v);
        _ = d.dbus_message_iter_append_basic(&v, 'b', &yes);
        _ = d.dbus_message_iter_close_container(&entry, &v);
        _ = d.dbus_message_iter_close_container(&list, &entry);
        _ = d.dbus_message_iter_close_container(&at, &list);
        _ = d.dbus_message_iter_append_basic(&at, 'i', &usual);
        d.dbus_message_unref(d.dbus_connection_send_with_reply_and_block(bus, m, 3000, &failure) orelse return error.NotShown);
    }
    fn readsMarkup(d: *const Dbus, bus: *anyopaque) !bool {
        const m = d.dbus_message_new_method_call(name, path, name, "GetCapabilities") orelse return error.NoMemory;
        defer d.dbus_message_unref(m);
        var failure: Failure = .{};
        d.dbus_error_init(&failure);
        defer d.dbus_error_free(&failure);
        const answer = d.dbus_connection_send_with_reply_and_block(bus, m, 3000, &failure) orelse return error.NobodyShowsThem;
        defer d.dbus_message_unref(answer);
        var at: Iter = undefined;
        if (d.dbus_message_iter_init(answer, &at) == 0 or d.dbus_message_iter_get_arg_type(&at) != 'a') return false;
        var list: Iter = undefined;
        d.dbus_message_iter_recurse(&at, &list);
        while (d.dbus_message_iter_get_arg_type(&list) == 's') : (_ = d.dbus_message_iter_next(&list)) {
            var word: [*:0]const u8 = "";
            d.dbus_message_iter_get_basic(&list, @ptrCast(&word));
            if (std.mem.eql(u8, std.mem.span(word), "body-markup")) return true;
        }
        return false;
    }
};

/// Text that stays the same when it is read as markup.
fn escaped(text: []const u8) ![:0]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (text) |ch| switch (ch) {
        '&' => try out.appendSlice(gpa, "&amp;"),
        '<' => try out.appendSlice(gpa, "&lt;"),
        '>' => try out.appendSlice(gpa, "&gt;"),
        else => try out.append(gpa, ch),
    };
    return out.toOwnedSliceSentinel(gpa, 0);
}

const windows = struct {
    const win32 = @import("win32.zig");
    const Handle = ?*anyopaque;
    const Data = extern struct { size: u32 = @sizeOf(Data), window: Handle, which: u32 = 1, flags: u32, message: u32 = win32.note_clicked, icon: Handle, tip: [128]u16 = @splat(0), state: u32 = 0, mask: u32 = 0, text: [256]u16 = @splat(0), wait: u32 = 0, title: [64]u16 = @splat(0), look: u32 = 0x10, guid: [16]u8 align(4) = @splat(0), picture: Handle = null };
    extern "shell32" fn Shell_NotifyIconW(what: u32, d: *const Data) callconv(.winapi) c_int;
    var there = false;

    fn show(n: Note) void {
        var d: Data = .{ .window = win32.window, .icon = win32.icon, .flags = 1 | 2 | 4 };
        put(&d.tip, "Quikk");
        // Windows only shows these for programs with an icon beside the clock.
        if (!there) there = Shell_NotifyIconW(0, &d) != 0;
        d.flags |= 0x10;
        put(&d.title, n.title);
        put(&d.text, n.body);
        _ = Shell_NotifyIconW(1, &d);
    }
    /// The icon would stay behind otherwise.
    fn end() void {
        if (there) _ = Shell_NotifyIconW(2, &.{ .window = win32.window, .icon = null, .flags = 0 });
        there = false;
    }
    /// As much as fits, never ending in half a sign.
    fn put(to: []u16, text: []const u8) void {
        var at: usize = 0;
        var it = (std.unicode.Utf8View.init(text) catch return).iterator();
        while (it.nextCodepointSlice()) |s| {
            var two: [2]u16 = undefined;
            const len = std.unicode.utf8ToUtf16Le(&two, s) catch return;
            if (at + len >= to.len) return;
            @memcpy(to[at..][0..len], two[0..len]);
            at += len;
        }
    }
};
/// Before the program ends.
pub fn end() void {
    if (builtin.os.tag == .windows) windows.end();
}

const mac = struct {
    const objc = @import("objc.zig");
    const id = objc.id;
    const msg = objc.msg;
    extern "c" var _NSConcreteGlobalBlock: anyopaque;
    const Shape = extern struct { reserved: usize = 0, size: usize = @sizeOf(Block) };
    const Block = extern struct { isa: *anyopaque, flags: c_int = 1 << 28, reserved: c_int = 0, call: *const fn (*Block, bool, id) callconv(.c) void, shape: *const Shape };
    const shape: Shape = .{};
    var answered: Block = undefined;
    var asked = false;
    fn nothing(_: *Block, _: bool, _: id) callconv(.c) void {}

    fn show(n: Note) void {
        const pool = objc.objc_autoreleasePoolPush();
        defer objc.objc_autoreleasePoolPop(pool);
        // Only programs in a bundle may do this, and asking without one ends them.
        if (msg(id, msg(id, objc.class("NSBundle"), "mainBundle", .{}), "bundleIdentifier", .{}) == null) return;
        const center = msg(id, objc.class("UNUserNotificationCenter"), "currentNotificationCenter", .{});
        if (!asked) {
            asked = true;
            answered = .{ .isa = &_NSConcreteGlobalBlock, .call = nothing, .shape = &shape };
            msg(void, center, "requestAuthorizationWithOptions:completionHandler:", .{ @as(usize, 4), @as(id, @ptrCast(&answered)) });
        }
        const what = objc.new("UNMutableNotificationContent");
        defer msg(void, what, "release", .{});
        msg(void, what, "setTitle:", .{objc.str(n.title)});
        msg(void, what, "setBody:", .{objc.str(n.body)});
        const name = msg(id, msg(id, objc.class("NSUUID"), "UUID", .{}), "UUIDString", .{});
        const ask = msg(id, objc.class("UNNotificationRequest"), "requestWithIdentifier:content:trigger:", .{ name, what, @as(id, null) });
        msg(void, center, "addNotificationRequest:withCompletionHandler:", .{ ask, @as(id, null) });
    }
};

test "people's own signs are not markup" {
    const t = try escaped("a <b>&</b>");
    defer gpa.free(t);
    try std.testing.expectEqualStrings("a &lt;b&gt;&amp;&lt;/b&gt;", t);
}
