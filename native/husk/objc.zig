//! Just enough of the Objective-C runtime to talk to AppKit from Zig.
const std = @import("std");

pub const id = ?*anyopaque;
pub const SEL = *anyopaque;
pub const Class = *anyopaque;
pub const Imp = *const anyopaque;

extern "c" fn objc_getClass(name: [*:0]const u8) ?Class;
extern "c" fn sel_registerName(name: [*:0]const u8) SEL;
extern "c" fn objc_msgSend() void;
extern "c" fn objc_msgSend_stret() void;
extern "c" fn objc_allocateClassPair(super: ?Class, name: [*:0]const u8, extra: usize) ?Class;
extern "c" fn objc_registerClassPair(class: Class) void;
extern "c" fn class_addMethod(class: Class, sel: SEL, imp: Imp, types: [*:0]const u8) bool;
pub extern "c" fn objc_autoreleasePoolPush() ?*anyopaque;
pub extern "c" fn objc_autoreleasePoolPop(pool: ?*anyopaque) void;

pub fn class(name: [:0]const u8) id {
    return objc_getClass(name.ptr) orelse std.debug.panic("missing class {s}", .{name});
}

/// Sends a message. Arguments need exact C types, so wrap numbers in `@as`.
pub fn msg(comptime R: type, to: id, sel: [:0]const u8, a: anytype) R {
    const s = sel_registerName(sel.ptr);
    // Larger results come back in memory, which this processor does through another door.
    const f = if (comptime @import("builtin").cpu.arch == .x86_64 and @typeInfo(R) == .@"struct" and @sizeOf(R) > 16) &objc_msgSend_stret else &objc_msgSend;
    const T = @TypeOf(a);
    return switch (a.len) {
        0 => @as(*const fn (id, SEL) callconv(.c) R, @ptrCast(f))(to, s),
        1 => @as(*const fn (id, SEL, @FieldType(T, "0")) callconv(.c) R, @ptrCast(f))(to, s, a[0]),
        2 => @as(*const fn (id, SEL, @FieldType(T, "0"), @FieldType(T, "1")) callconv(.c) R, @ptrCast(f))(to, s, a[0], a[1]),
        3 => @as(*const fn (id, SEL, @FieldType(T, "0"), @FieldType(T, "1"), @FieldType(T, "2")) callconv(.c) R, @ptrCast(f))(to, s, a[0], a[1], a[2]),
        4 => @as(*const fn (id, SEL, @FieldType(T, "0"), @FieldType(T, "1"), @FieldType(T, "2"), @FieldType(T, "3")) callconv(.c) R, @ptrCast(f))(to, s, a[0], a[1], a[2], a[3]),
        else => @compileError("too many arguments"),
    };
}

/// `what` is a class or the name of one.
pub fn new(what: anytype) id {
    const c = if (@TypeOf(what) == id) what else class(what);
    return msg(id, msg(id, c, "alloc", .{}), "init", .{});
}

pub fn str(bytes: []const u8) id {
    const s = msg(id, class("NSString"), "alloc", .{});
    return msg(id, msg(id, s, "initWithBytes:length:encoding:", .{ bytes.ptr, bytes.len, @as(usize, 4) }), "autorelease", .{});
}

/// Valid until the current autorelease pool ends.
pub fn text(s: id) []const u8 {
    if (s == null) return "";
    return std.mem.span(msg(?[*:0]const u8, s, "UTF8String", .{}) orelse return "");
}

pub const Method = struct { sel: [:0]const u8, imp: Imp, types: [:0]const u8 };

extern "c" fn objc_getProtocol(name: [*:0]const u8) ?*anyopaque;
extern "c" fn class_addProtocol(class: Class, protocol: *anyopaque) bool;

pub fn subclass(name: [:0]const u8, parent: [:0]const u8, protocol: ?[:0]const u8, methods: []const Method) id {
    const c = objc_allocateClassPair(objc_getClass(parent.ptr), name.ptr, 0) orelse std.debug.panic("class {s} exists", .{name});
    if (protocol) |p| if (objc_getProtocol(p.ptr)) |found| {
        _ = class_addProtocol(c, found);
    };
    for (methods) |m| _ = class_addMethod(c, sel_registerName(m.sel.ptr), m.imp, m.types.ptr);
    objc_registerClassPair(c);
    return c;
}

pub fn selector(name: [:0]const u8) SEL {
    return sel_registerName(name.ptr);
}

/// Calls the parent class's version of a method with one argument and no result.
pub fn super(self: id, parent: id, sel: SEL, arg: anytype) void {
    const Target = extern struct { self: id, class: id };
    const f: *const fn (*const Target, SEL, @TypeOf(arg)) callconv(.c) void = @ptrCast(&objc_msgSendSuper);
    f(&.{ .self = self, .class = parent }, sel, arg);
}
extern "c" fn objc_msgSendSuper() void;

// ---- Grand Central Dispatch

pub const Queue = opaque {};
extern "c" var _dispatch_main_q: Queue;
extern "c" fn dispatch_async_f(queue: *Queue, context: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void;

pub fn mainQueue() *Queue {
    return &_dispatch_main_q;
}
extern "c" fn dispatch_time(from: u64, ns: i64) u64;
extern "c" fn dispatch_after_f(when: u64, queue: *Queue, context: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void;

/// Runs `f` on the main thread after a while.
pub fn dispatchAfter(ms: u32, comptime f: fn () void) void {
    dispatch_after_f(dispatch_time(0, @as(i64, ms) * 1_000_000), mainQueue(), null, struct {
        fn run(_: ?*anyopaque) callconv(.c) void {
            f();
        }
    }.run);
}

/// Runs `f(text)` on a queue with its own copy of the text.
pub fn dispatch(queue: *Queue, bytes: []const u8, comptime f: fn ([]const u8) void) void {
    const Job = struct {
        bytes: []u8,
        fn run(ctx: ?*anyopaque) callconv(.c) void {
            const job: *@This() = @ptrCast(@alignCast(ctx.?));
            const pool = objc_autoreleasePoolPush();
            defer objc_autoreleasePoolPop(pool);
            f(job.bytes);
            std.heap.c_allocator.free(job.bytes);
            std.heap.c_allocator.destroy(job);
        }
    };
    const job = std.heap.c_allocator.create(Job) catch return;
    job.bytes = std.heap.c_allocator.dupe(u8, bytes) catch return std.heap.c_allocator.destroy(job);
    dispatch_async_f(queue, job, Job.run);
}
