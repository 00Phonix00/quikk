//! Asks the system whether the person at the computer is the one it belongs to. The system
//! shows its own window for the password, so Quikk never gets to see it.
const std = @import("std");
const builtin = @import("builtin");
const options = @import("options");
const husk = @import("husk.zig");
const gpa = std.heap.c_allocator;

/// `impossible` when the system has no way to ask, or the account has no password.
pub const Answer = enum(u8) { none, asking, yes, no, impossible };
var state: std.atomic.Value(Answer) = .init(.none);
/// What a test wants the answer to be. Tests never open a real window.
pub var pretend: Answer = .no;

pub fn answer() Answer {
    return state.load(.acquire);
}
/// Forgets an answer once it has been used.
pub fn forget() void {
    if (answer() != .asking) state.store(.none, .release);
}
fn settle(a: Answer) void {
    state.store(a, .release);
    husk.redraw();
}

/// Asks, and returns right away. The reason is shown to the person.
pub fn ask() void {
    if (answer() == .asking) return;
    if (options.testing) return settle(pretend);
    state.store(.asking, .release);
    system.ask();
}
const system = switch (builtin.os.tag) {
    .macos => mac,
    .windows => windows,
    else => linux,
};
/// For systems where asking takes until there is an answer.
fn inThread(comptime f: fn () Answer) void {
    (std.Thread.spawn(.{}, struct {
        fn go() void {
            settle(f());
        }
    }.go, .{}) catch return settle(.impossible)).detach();
}

const mac = struct {
    const objc = @import("objc.zig");
    /// What the compiler makes of a block that captures nothing.
    const Block = extern struct {
        isa: *const anyopaque,
        flags: c_int = 1 << 28, // global
        reserved: c_int = 0,
        invoke: *const fn (*const Block, bool, objc.id) callconv(.c) void,
        descriptor: *const [2]usize = &.{ 0, @sizeOf(Block) },
    };
    extern "c" var _NSConcreteGlobalBlock: [32]?*anyopaque;
    var block: Block = undefined;
    var context: objc.id = null;
    /// The account's password, or a finger where that is set up.
    const owner: isize = 2;

    fn ask() void {
        const pool = objc.objc_autoreleasePoolPush();
        defer objc.objc_autoreleasePoolPop(pool);
        if (context != null) objc.msg(void, context, "release", .{});
        context = objc.new("LAContext");
        var why: objc.id = null;
        if (!objc.msg(bool, context, "canEvaluatePolicy:error:", .{ owner, &why })) return settle(.impossible);
        block = .{ .isa = @ptrCast(&_NSConcreteGlobalBlock), .invoke = done };
        objc.msg(void, context, "evaluatePolicy:localizedReason:reply:", .{ owner, objc.str("show your recovery words"), @as(*const Block, &block) });
    }
    fn done(_: *const Block, yes: bool, _: objc.id) callconv(.c) void {
        settle(if (yes) .yes else .no);
    }
};

const linux = struct {
    extern "c" fn popen(command: [*:0]const u8, how: [*:0]const u8) ?*std.c.FILE;
    extern "c" fn pclose(f: *std.c.FILE) c_int;

    fn ask() void {
        inThread(run);
    }
    /// The desktop asks for the password before it lets this do nothing at all.
    fn run() Answer {
        const f = popen("LC_ALL=C pkexec --disable-internal-agent /bin/true 2>&1", "r") orelse return .impossible;
        var buf: [1024]u8 = undefined;
        const n = std.c.fread(&buf, 1, buf.len, f);
        const code = (pclose(f) >> 8) & 0xff;
        if (code == 0) return .yes;
        // 126 is somebody who closed the window. 127 can also be a wrong password.
        const absent = code == 127 and std.mem.indexOf(u8, buf[0..n], "Not authorized") == null;
        return if (absent) .impossible else .no;
    }
};

const windows = struct {
    const Handle = ?*anyopaque;
    const Luid = extern struct { low: u32, high: i32 };
    const Info = extern struct { size: u32 = @sizeOf(Info), parent: Handle = null, message: [*:0]const u16, caption: [*:0]const u16, banner: Handle = null };
    const String = extern struct { len: u16, max: u16, at: [*]const u8 };
    const Source = extern struct { name: [8]u8 = "Quikk   ".*, id: Luid };
    const Quotas = extern struct { sizes: [5]usize, limit: i64 };
    const User = extern struct { sid: Handle, attributes: u32, room: [128]u8 };
    extern "credui" fn CredUIPromptForWindowsCredentialsW(info: *const Info, problem: u32, package: *u32, in: ?*const anyopaque, in_len: u32, out: *?*anyopaque, out_len: *u32, save: ?*c_int, flags: u32) callconv(.winapi) u32;
    extern "credui" fn CredPackAuthenticationBufferW(flags: u32, user: [*:0]const u16, password: [*:0]const u16, out: ?[*]u8, len: *u32) callconv(.winapi) c_int;
    extern "secur32" fn GetUserNameExW(kind: c_int, out: [*]u16, len: *u32) callconv(.winapi) u8;
    extern "secur32" fn LsaConnectUntrusted(out: *Handle) callconv(.winapi) i32;
    extern "secur32" fn LsaDeregisterLogonProcess(h: Handle) callconv(.winapi) i32;
    extern "secur32" fn LsaFreeReturnBuffer(at: ?*anyopaque) callconv(.winapi) i32;
    extern "secur32" fn LsaLogonUser(h: Handle, origin: *const String, kind: c_int, package: u32, info: *const anyopaque, len: u32, groups: ?*anyopaque, source: *const Source, profile: *?*anyopaque, profile_len: *u32, id: *Luid, token: *Handle, quotas: *Quotas, detail: *i32) callconv(.winapi) i32;
    extern "advapi32" fn AllocateLocallyUniqueId(out: *Luid) callconv(.winapi) c_int;
    extern "advapi32" fn OpenProcessToken(process: Handle, access: u32, out: *Handle) callconv(.winapi) c_int;
    extern "advapi32" fn GetTokenInformation(token: Handle, what: c_int, out: *anyopaque, len: u32, needed: *u32) callconv(.winapi) c_int;
    extern "advapi32" fn EqualSid(a: Handle, b: Handle) callconv(.winapi) c_int;
    extern "kernel32" fn GetCurrentProcess() callconv(.winapi) Handle;
    extern "kernel32" fn CloseHandle(h: Handle) callconv(.winapi) c_int;
    extern "ole32" fn CoTaskMemFree(at: ?*anyopaque) callconv(.winapi) void;
    const cancelled = 1223;
    const current_user = 0x200;
    const interactive = 2;
    const restricted: i32 = @bitCast(@as(u32, 0xC000006E));

    fn ask() void {
        inThread(run);
    }
    fn run() Answer {
        const lit = std.unicode.utf8ToUtf16LeStringLiteral;
        var name: [512]u16 = undefined;
        var name_len: u32 = name.len;
        const with_domain = 2;
        if (GetUserNameExW(with_domain, &name, &name_len) == 0 or name_len >= name.len) return .impossible;
        name[name_len] = 0;
        var in: [2048]u8 align(8) = undefined;
        var in_len: u32 = in.len;
        if (CredPackAuthenticationBufferW(0, name[0..name_len :0], lit(""), &in, &in_len) == 0) return .impossible;
        var package: u32 = 0;
        var out: ?*anyopaque = null;
        var out_len: u32 = 0;
        const r = CredUIPromptForWindowsCredentialsW(&.{ .message = lit("Confirm that it is you to show your recovery words."), .caption = lit("Quikk") }, 0, &package, &in, in_len, &out, &out_len, null, current_user);
        if (r == cancelled) return .no;
        if (r != 0) return .impossible;
        const typed = @as([*]u8, @ptrCast(out.?))[0..out_len];
        defer CoTaskMemFree(out);
        defer std.crypto.secureZero(u8, typed);

        var lsa: Handle = null;
        if (LsaConnectUntrusted(&lsa) != 0) return .impossible;
        defer _ = LsaDeregisterLogonProcess(lsa);
        var source: Source = .{ .id = undefined };
        if (AllocateLocallyUniqueId(&source.id) == 0) return .impossible;
        var profile: ?*anyopaque = null;
        var profile_len: u32 = 0;
        var id: Luid = undefined;
        var token: Handle = null;
        var quotas: Quotas = undefined;
        var detail: i32 = 0;
        const s = LsaLogonUser(lsa, &.{ .len = 5, .max = 5, .at = "Quikk" }, interactive, package, typed.ptr, out_len, null, &source, &profile, &profile_len, &id, &token, &quotas, &detail);
        // An account without a password, which Windows does not let anybody check.
        if (s == restricted) return .impossible;
        if (s != 0) return .no;
        defer _ = CloseHandle(token);
        if (profile != null) _ = LsaFreeReturnBuffer(profile);
        // Somebody else who has a password here is not enough.
        var mine: Handle = null;
        const query = 8;
        if (OpenProcessToken(GetCurrentProcess(), query, &mine) == 0) return .impossible;
        defer _ = CloseHandle(mine);
        var users: [2]User = undefined;
        for ([_]Handle{ token, mine }, &users) |t, *user| {
            var needed: u32 = 0;
            const token_user = 1;
            if (GetTokenInformation(t, token_user, user, @sizeOf(User), &needed) == 0) return .impossible;
        }
        return if (EqualSid(users[0].sid, users[1].sid) != 0) .yes else .no;
    }
};
