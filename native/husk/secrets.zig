//! The place where the system keeps secrets: the keychain on macOS, the keyring on Linux, and
//! on Windows a file that only the same account on the same computer can open.
const std = @import("std");
const builtin = @import("builtin");
const options = @import("options");
const sys = @import("core").sys;
const keys = @import("core").keys;
const gpa = std.heap.c_allocator;
const Hash = [32]u8;

const system = switch (builtin.os.tag) {
    .macos => mac,
    .windows => windows,
    else => linux,
};
/// What people call it here.
pub const name = switch (builtin.os.tag) {
    .macos => "your Mac's keychain",
    .windows => "Windows, which only gives it to your account",
    else => "your keyring",
};
pub const place = if (builtin.os.tag == .windows) "Windows" else name;
const label = "Quikk account key";

/// Null when there is none to use. Tests never touch the one of whoever runs them.
pub fn store() ?keys.Store {
    if (options.testing and !system.prepareTest()) return null;
    return .{ .save = system.save, .load = system.load };
}

const mac = struct {
    const objc = @import("objc.zig");
    const id = objc.id;
    const msg = objc.msg;
    const str = objc.str;
    extern "c" fn SecItemAdd(what: id, out: ?*id) i32;
    extern "c" fn SecItemCopyMatching(what: id, out: ?*id) i32;
    extern "c" fn SecKeychainOpen(path: [*:0]const u8, out: *id) i32;
    extern "c" fn SecKeychainSetUserInteractionAllowed(yes: u8) i32;
    extern "c" fn CFRelease(v: id) void;
    extern "c" const kSecClass: id;
    extern "c" const kSecClassGenericPassword: id;
    extern "c" const kSecAttrService: id;
    extern "c" const kSecAttrAccount: id;
    extern "c" const kSecAttrLabel: id;
    extern "c" const kSecValueData: id;
    extern "c" const kSecReturnData: id;
    extern "c" const kSecUseKeychain: id;
    extern "c" const kSecMatchSearchList: id;
    const duplicate = -25299;

    /// One made for a test, which must never ask anybody anything.
    var other: id = null;
    fn prepareTest() bool {
        const path = sys.env("QUIKK_KEYCHAIN") orelse return false;
        const z = gpa.dupeSentinel(u8, path, 0) catch return false;
        defer gpa.free(z);
        _ = SecKeychainSetUserInteractionAllowed(0);
        return SecKeychainOpen(z, &other) == 0 and other != null;
    }

    fn question(account: []const u8) id {
        const d = msg(id, objc.class("NSMutableDictionary"), "dictionary", .{});
        put(d, kSecClass, kSecClassGenericPassword);
        put(d, kSecAttrService, str("Quikk"));
        put(d, kSecAttrAccount, str(account));
        return d;
    }
    fn put(d: id, k: id, v: id) void {
        msg(void, d, "setObject:forKey:", .{ v, k });
    }

    fn save(_: []const u8, account: []const u8, key: Hash) bool {
        const pool = objc.objc_autoreleasePoolPush();
        defer objc.objc_autoreleasePoolPop(pool);
        const d = question(account);
        const hex = sys.hex(key);
        put(d, kSecAttrLabel, str(label));
        put(d, kSecValueData, msg(id, objc.class("NSData"), "dataWithBytes:length:", .{ @as(*const anyopaque, &hex), @as(usize, hex.len) }));
        if (other != null) put(d, kSecUseKeychain, other);
        const r = SecItemAdd(d, null);
        // It is named after the key, so one that is there already is the same.
        if (r != 0 and r != duplicate) std.log.warn("the keychain refused the key ({d})", .{r});
        return r == 0 or r == duplicate;
    }
    fn load(_: []const u8, account: []const u8) ?Hash {
        const pool = objc.objc_autoreleasePoolPush();
        defer objc.objc_autoreleasePoolPop(pool);
        const d = question(account);
        put(d, kSecReturnData, msg(id, objc.class("NSNumber"), "numberWithBool:", .{true}));
        if (other != null) put(d, kSecMatchSearchList, msg(id, objc.class("NSArray"), "arrayWithObject:", .{other}));
        var out: id = null;
        const r = SecItemCopyMatching(d, &out);
        if (r != 0 or out == null) {
            std.log.warn("the keychain did not give out the key ({d})", .{r});
            return null;
        }
        defer CFRelease(out);
        const len = msg(usize, out, "length", .{});
        const bytes = msg(?[*]const u8, out, "bytes", .{}) orelse return null;
        return sys.unhex(32, bytes[0..len]) catch null;
    }
};

const windows = struct {
    const Blob = extern struct { len: u32, at: ?[*]u8 };
    extern "crypt32" fn CryptProtectData(in: *const Blob, about: ?[*:0]const u16, salt: ?*const Blob, r: ?*anyopaque, ask: ?*anyopaque, flags: u32, out: *Blob) callconv(.winapi) c_int;
    extern "crypt32" fn CryptUnprotectData(in: *const Blob, about: ?*anyopaque, salt: ?*const Blob, r: ?*anyopaque, ask: ?*anyopaque, flags: u32, out: *Blob) callconv(.winapi) c_int;
    extern "kernel32" fn LocalFree(at: ?*anyopaque) callconv(.winapi) ?*anyopaque;
    const quiet = 1;

    fn prepareTest() bool {
        return sys.env("QUIKK_KEYCHAIN") != null;
    }
    fn path(dir: []const u8) ![]u8 {
        return std.fmt.allocPrint(gpa, "{s}/identity.sealed", .{dir});
    }
    fn blob(bytes: []const u8) Blob {
        return .{ .len = @intCast(bytes.len), .at = @constCast(bytes.ptr) };
    }
    fn save(dir: []const u8, account: []const u8, key: Hash) bool {
        var out: Blob = .{ .len = 0, .at = null };
        if (CryptProtectData(&blob(&key), null, &blob(account), null, null, quiet, &out) == 0) return false;
        defer _ = LocalFree(out.at);
        const to = path(dir) catch return false;
        defer gpa.free(to);
        sys.writeFile(to, out.at.?[0..out.len]) catch return false;
        return true;
    }
    fn load(dir: []const u8, account: []const u8) ?Hash {
        const from = path(dir) catch return null;
        defer gpa.free(from);
        const bytes = (sys.readFile(from) catch return null) orelse return null;
        defer gpa.free(bytes);
        var out: Blob = .{ .len = 0, .at = null };
        if (CryptUnprotectData(&blob(bytes), null, &blob(account), null, null, quiet, &out) == 0) return null;
        defer _ = LocalFree(out.at);
        return if (out.len == 32) out.at.?[0..32].* else null;
    }
};

/// Through libsecret, which GNOME and KDE both answer.
const linux = struct {
    const Attribute = extern struct { name: ?[*:0]const u8 = null, kind: c_int = 0 };
    const Schema = extern struct { name: [*:0]const u8, flags: c_int = 0, attributes: [32]Attribute, reserved: c_int = 0, more: [7]?*anyopaque = @splat(null) };
    const Library = struct {
        secret_password_store_sync: *const fn (*const Schema, ?[*:0]const u8, [*:0]const u8, [*:0]const u8, ?*anyopaque, ?*?*anyopaque, ...) callconv(.c) c_int,
        secret_password_lookup_sync: *const fn (*const Schema, ?*anyopaque, ?*?*anyopaque, ...) callconv(.c) ?[*:0]u8,
        secret_password_free: *const fn (?[*:0]u8) callconv(.c) void,
    };
    const schema: Schema = .{ .name = "quikk.Account", .attributes = [_]Attribute{.{ .name = "account" }} ++ @as([31]Attribute, @splat(.{})) };
    const end: ?*anyopaque = null;

    fn prepareTest() bool {
        return sys.env("QUIKK_KEYCHAIN") != null;
    }
    fn library() ?Library {
        return @import("library.zig").load(Library, &.{ "libsecret-1.so.0", "libsecret-1.so" }) catch null;
    }
    fn save(_: []const u8, account: []const u8, key: Hash) bool {
        const l = library() orelse return false;
        const who = gpa.dupeSentinel(u8, account, 0) catch return false;
        defer gpa.free(who);
        const hex = gpa.dupeSentinel(u8, &sys.hex(key), 0) catch return false;
        defer gpa.free(hex);
        return l.secret_password_store_sync(&schema, "default", label, hex, null, null, @as([*:0]const u8, "account"), who.ptr, end) != 0;
    }
    fn load(_: []const u8, account: []const u8) ?Hash {
        const l = library() orelse return null;
        const who = gpa.dupeSentinel(u8, account, 0) catch return null;
        defer gpa.free(who);
        const hex = l.secret_password_lookup_sync(&schema, null, null, @as([*:0]const u8, "account"), who.ptr, end) orelse return null;
        defer l.secret_password_free(hex);
        return sys.unhex(32, std.mem.span(hex)) catch null;
    }
};
