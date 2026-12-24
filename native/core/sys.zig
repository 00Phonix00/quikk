//! The few operating system services the core needs: straight from libc, or from Windows.
const std = @import("std");
const builtin = @import("builtin");
const c = std.c;
const windows = builtin.os.tag == .windows;

pub const gpa = std.heap.c_allocator;

extern "c" fn getentropy(buf: [*]u8, len: usize) c_int;
extern "c" fn chmod(path: [*:0]const u8, mode: c.mode_t) c_int;

const win = struct {
    const Handle = *anyopaque;
    const bad: usize = std.math.maxInt(usize);
    const Overlapped = extern struct { a: usize = 0, b: usize = 0, offset: u32, high: u32, event: ?Handle = null };
    extern "kernel32" fn AcquireSRWLockExclusive(l: *?*anyopaque) callconv(.winapi) void;
    extern "kernel32" fn ReleaseSRWLockExclusive(l: *?*anyopaque) callconv(.winapi) void;
    extern "kernel32" fn SleepConditionVariableSRW(v: *?*anyopaque, l: *?*anyopaque, ms: u32, flags: u32) callconv(.winapi) c_int;
    extern "kernel32" fn WakeConditionVariable(v: *?*anyopaque) callconv(.winapi) void;
    extern "kernel32" fn GetSystemTimePreciseAsFileTime(out: *u64) callconv(.winapi) void;
    extern "kernel32" fn Sleep(ms: u32) callconv(.winapi) void;
    extern "kernel32" fn CreateFileW(path: [*:0]const u16, access: u32, share: u32, security: ?*anyopaque, how: u32, flags: u32, like: ?Handle) callconv(.winapi) Handle;
    extern "kernel32" fn CreateDirectoryW(path: [*:0]const u16, security: ?*anyopaque) callconv(.winapi) c_int;
    extern "kernel32" fn CloseHandle(h: Handle) callconv(.winapi) c_int;
    extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
    extern "kernel32" fn OpenProcess(access: u32, inherit: c_int, id: u32) callconv(.winapi) ?Handle;
    extern "kernel32" fn WaitForSingleObject(h: Handle, ms: u32) callconv(.winapi) u32;
    extern "kernel32" fn ReadFile(h: Handle, buf: [*]u8, len: u32, got: *u32, o: ?*Overlapped) callconv(.winapi) c_int;
    extern "kernel32" fn WriteFile(h: Handle, buf: [*]const u8, len: u32, put: *u32, o: ?*Overlapped) callconv(.winapi) c_int;
    extern "kernel32" fn SetFilePointerEx(h: Handle, to: i64, now: ?*i64, from: u32) callconv(.winapi) c_int;
    extern "kernel32" fn SetEndOfFile(h: Handle) callconv(.winapi) c_int;
    extern "kernel32" fn FlushFileBuffers(h: Handle) callconv(.winapi) c_int;
    extern "kernel32" fn MoveFileExW(from: [*:0]const u16, to: [*:0]const u16, flags: u32) callconv(.winapi) c_int;
    extern "kernel32" fn DeleteFileW(path: [*:0]const u16) callconv(.winapi) c_int;
    extern "kernel32" fn GetStdHandle(which: u32) callconv(.winapi) Handle;
    extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const u16, buf: [*]u16, len: u32) callconv(.winapi) u32;
    const Time = extern struct { year: u16, month: u16, weekday: u16, day: u16, hour: u16, minute: u16, second: u16, ms: u16 };
    extern "kernel32" fn FileTimeToSystemTime(t: *const u64, out: *Time) callconv(.winapi) c_int;
    extern "kernel32" fn SystemTimeToTzSpecificLocalTime(zone: ?*anyopaque, t: *const Time, out: *Time) callconv(.winapi) c_int;
    extern "kernel32" fn GetFileSizeEx(h: Handle, out: *i64) callconv(.winapi) c_int;
    extern "kernel32" fn CreateFileMappingW(h: Handle, security: ?*anyopaque, protect: u32, high: u32, low: u32, name: ?*anyopaque) callconv(.winapi) ?Handle;
    extern "kernel32" fn MapViewOfFile(h: Handle, access: u32, high: u32, low: u32, len: usize) callconv(.winapi) ?[*]const u8;
    extern "advapi32" fn SystemFunction036(buf: [*]u8, len: u32) callconv(.winapi) u8;
};

pub const Mutex = struct {
    raw: if (windows) ?*anyopaque else c.pthread_mutex_t = if (windows) null else .{},

    pub fn lock(m: *Mutex) void {
        if (windows) return win.AcquireSRWLockExclusive(&m.raw);
        _ = c.pthread_mutex_lock(&m.raw);
    }
    pub fn unlock(m: *Mutex) void {
        if (windows) return win.ReleaseSRWLockExclusive(&m.raw);
        _ = c.pthread_mutex_unlock(&m.raw);
    }
};

/// Wakes one thread that waits.
pub const Signal = struct {
    raw: if (windows) ?*anyopaque else c.pthread_cond_t = if (windows) null else .{},
    extern "c" fn pthread_cond_signal(cond: *c.pthread_cond_t) c_int;

    /// Lets go of the lock while it waits.
    pub fn wait(s: *Signal, m: *Mutex) void {
        if (windows) {
            _ = win.SleepConditionVariableSRW(&s.raw, &m.raw, std.math.maxInt(u32), 0);
        } else _ = c.pthread_cond_wait(&s.raw, &m.raw);
    }
    pub fn wake(s: *Signal) void {
        if (windows) return win.WakeConditionVariable(&s.raw);
        _ = pthread_cond_signal(&s.raw);
    }
};

pub fn random(buf: []u8) void {
    if (comptime builtin.os.tag.isDarwin()) return c.arc4random_buf(buf.ptr, buf.len);
    var rest = buf;
    while (rest.len > 0) {
        const n = @min(rest.len, 256);
        const fine = if (windows) win.SystemFunction036(rest.ptr, @intCast(n)) != 0 else getentropy(rest.ptr, n) == 0;
        // Keys come from here, so going on without it is not an option.
        if (!fine) @panic("no random numbers");
        rest = rest[n..];
    }
}

pub fn randomBytes(comptime n: usize) [n]u8 {
    var out: [n]u8 = undefined;
    random(&out);
    return out;
}

/// Milliseconds since 1970.
pub fn now() i64 {
    return clock() + ahead();
}
/// Tests can live in the future.
fn ahead() i64 {
    if (!@import("options").testing) return 0;
    const S = struct {
        var days: ?i64 = null;
    };
    if (S.days == null) S.days = std.fmt.parseInt(i64, env("QUIKK_DAYS_AHEAD") orelse "0", 10) catch 0;
    return S.days.? * 24 * 60 * 60 * 1000;
}
fn clock() i64 {
    if (windows) {
        // Tenths of microseconds since 1601.
        var t: u64 = 0;
        win.GetSystemTimePreciseAsFileTime(&t);
        return @as(i64, @intCast(t / 10_000)) - 11_644_473_600_000;
    }
    var ts: c.timespec = undefined;
    _ = c.clock_gettime(.REALTIME, &ts);
    return @as(i64, @intCast(ts.sec)) * 1000 + @divTrunc(@as(i64, @intCast(ts.nsec)), 1_000_000);
}

pub fn sleepMs(ms: u32) void {
    if (windows) return win.Sleep(ms);
    const ts: c.timespec = .{ .sec = @intCast(ms / 1000), .nsec = @intCast(@as(u64, ms % 1000) * 1_000_000) };
    _ = c.nanosleep(&ts, null);
}

/// A setting of the environment, or null when it is not there. Kept for good.
pub fn env(name: []const u8) ?[]const u8 {
    if (windows) {
        const z = wide(name) catch return null;
        defer gpa.free(z);
        var buf: [4096]u16 = undefined;
        const n = win.GetEnvironmentVariableW(z, &buf, buf.len);
        if (n == 0 or n >= buf.len) return null;
        return std.unicode.utf16LeToUtf8Alloc(gpa, buf[0..n]) catch null;
    }
    const z = gpa.dupeSentinel(u8, name, 0) catch return null;
    defer gpa.free(z);
    return std.mem.span(c.getenv(z) orelse return null);
}

// ---------------------------------------------------------------- files

pub const File = if (windows) *anyopaque else c.fd_t;

fn wide(path: []const u8) ![:0]u16 {
    const out = try std.unicode.utf8ToUtf16LeAllocZ(gpa, path);
    for (out) |*x| if (x.* == '/') {
        x.* = '\\';
    };
    return out;
}

pub const How = struct { write: bool = false, create: bool = false, fresh: bool = false, append: bool = false, alone: bool = false };

/// Only the owner can read files made here.
pub fn openFile(path: []const u8, how: How) !File {
    if (windows) {
        const z = try wide(path);
        defer gpa.free(z);
        const read, const write = .{ @as(u32, 0x80000000), @as(u32, 0x40000000) };
        const share: u32 = if (how.alone) 0 else 1 | 2 | 4;
        const disposition: u32 = if (how.fresh) 2 else if (how.create) 4 else 3;
        const h = win.CreateFileW(z, read | if (how.write) write else 0, share, null, disposition, 0x80, null);
        if (@intFromPtr(h) == win.bad) return error.OpenFailed;
        if (how.append) _ = win.SetFilePointerEx(h, 0, null, 2);
        return h;
    }
    const z = try gpa.dupeSentinel(u8, path, 0);
    defer gpa.free(z);
    const fd = c.open(z, .{ .ACCMODE = if (how.write) .RDWR else .RDONLY, .CREAT = how.create or how.fresh, .TRUNC = how.fresh, .APPEND = how.append, .CLOEXEC = true }, @as(c_uint, 0o600));
    if (fd < 0) return error.OpenFailed;
    if (how.alone and c.flock(fd, 2 | 4) != 0) {
        _ = c.close(fd);
        return error.InUse;
    }
    return fd;
}
pub fn closeFile(f: File) void {
    if (windows) {
        _ = win.CloseHandle(f);
    } else _ = c.close(f);
}
/// Reads as much as there is, up to the size of `buf`.
pub fn readAt(f: File, buf: []u8, at: u64) usize {
    if (windows) {
        var got: u32 = 0;
        var o: win.Overlapped = .{ .offset = @truncate(at), .high = @intCast(at >> 32) };
        return if (win.ReadFile(f, buf.ptr, @intCast(buf.len), &got, &o) == 0) 0 else got;
    }
    return @intCast(@max(0, c.pread(f, buf.ptr, buf.len, @intCast(at))));
}
pub fn writeAt(f: File, bytes: []const u8, at: u64) !void {
    if (windows) {
        var put: u32 = 0;
        var o: win.Overlapped = .{ .offset = @truncate(at), .high = @intCast(at >> 32) };
        if (win.WriteFile(f, bytes.ptr, @intCast(bytes.len), &put, &o) == 0 or put != bytes.len) return error.WriteFailed;
    } else if (c.pwrite(f, bytes.ptr, bytes.len, @intCast(at)) != bytes.len) return error.WriteFailed;
}
pub fn cutFile(f: File, len: u64) !void {
    if (windows) {
        if (win.SetFilePointerEx(f, @intCast(len), null, 0) == 0 or win.SetEndOfFile(f) == 0) return error.WriteFailed;
    } else if (c.ftruncate(f, @intCast(len)) != 0) return error.WriteFailed;
}
/// Puts one file in the place of another.
pub fn rename(from: []const u8, to: []const u8) !void {
    if (windows) {
        const a = try wide(from);
        defer gpa.free(a);
        const b = try wide(to);
        defer gpa.free(b);
        if (win.MoveFileExW(a, b, 1 | 8) == 0) return error.RenameFailed;
        return;
    }
    const a = try gpa.dupeSentinel(u8, from, 0);
    defer gpa.free(a);
    const b = try gpa.dupeSentinel(u8, to, 0);
    defer gpa.free(b);
    if (c.rename(a, b) != 0) return error.RenameFailed;
}
pub fn unlink(path: []const u8) void {
    if (windows) {
        const z = wide(path) catch return;
        defer gpa.free(z);
        _ = win.DeleteFileW(z);
        return;
    }
    const z = gpa.dupeSentinel(u8, path, 0) catch return;
    defer gpa.free(z);
    _ = c.unlink(z);
}

/// Lets a file run as a program.
pub fn allowRunning(path: []const u8) void {
    if (windows) return;
    const z = gpa.dupeSentinel(u8, path, 0) catch return;
    defer gpa.free(z);
    _ = chmod(z, 0o755);
}
pub fn processId() u32 {
    return if (windows) win.GetCurrentProcessId() else @intCast(c.getpid());
}
/// Waits a little for another program to end.
pub fn waitFor(id: u32) void {
    if (windows) {
        const synchronize = 0x100000;
        const h = win.OpenProcess(synchronize, 0, id) orelse return;
        defer _ = win.CloseHandle(h);
        _ = win.WaitForSingleObject(h, 10_000);
        return;
    }
    const pid = std.math.cast(c.pid_t, id) orelse return;
    if (pid <= 1) return;
    for (0..100) |_| {
        if (c.kill(pid, @fromBackingInt(0)) != 0) return;
        sleepMs(100);
    }
}

pub fn makeDir(path: []const u8) !void {
    if (windows) return makeParent(path);
    const z = try gpa.dupeSentinel(u8, path, 0);
    defer gpa.free(z);
    _ = c.mkdir(z, 0o700);
    _ = chmod(z, 0o700);
}

/// Creates a folder if it is missing, and leaves it alone otherwise.
pub fn makeParent(path: []const u8) void {
    if (windows) {
        const z = wide(path) catch return;
        defer gpa.free(z);
        _ = win.CreateDirectoryW(z, null);
        return;
    }
    const z = gpa.dupeSentinel(u8, path, 0) catch return;
    defer gpa.free(z);
    _ = c.mkdir(z, 0o755);
}
/// Creates every folder that leads to this one.
pub fn makeParents(path: []const u8) void {
    if (path.len > 1) for (path[1..], 1..) |ch, at| if (ch == '/' or (windows and ch == '\\')) makeParent(path[0..at]);
}

fn writeAll(f: File, bytes: []const u8) !void {
    var done: usize = 0;
    while (done < bytes.len) {
        if (windows) {
            var put: u32 = 0;
            if (win.WriteFile(f, bytes[done..].ptr, @intCast(@min(1 << 20, bytes.len - done)), &put, null) == 0 or put == 0) return error.WriteFailed;
            done += put;
            continue;
        }
        const n = c.write(f, bytes[done..].ptr, bytes.len - done);
        if (n <= 0) return error.WriteFailed;
        done += @intCast(n);
    }
}
fn readSome(f: File, buf: []u8) !usize {
    if (windows) {
        var got: u32 = 0;
        // The end of a pipe is an error here, and simply the end.
        return if (win.ReadFile(f, buf.ptr, @intCast(buf.len), &got, null) == 0) 0 else got;
    }
    const n = c.read(f, buf.ptr, buf.len);
    return if (n < 0) error.ReadFailed else @intCast(n);
}

/// Writes to whoever started this program.
pub fn output(text: []const u8) void {
    writeAll(if (windows) win.GetStdHandle(@bitCast(@as(i32, -11))) else 1, text) catch {};
}
/// Waits for something from whoever started this program. Zero when nothing will come.
pub fn input(buf: []u8) usize {
    return readSome(if (windows) win.GetStdHandle(@bitCast(@as(i32, -10))) else 0, buf) catch 0;
}

/// Returns null when the file does not exist.
pub fn readFile(path: []const u8) !?[]u8 {
    const f = openFile(path, .{}) catch return null;
    defer closeFile(f);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var buf: [16384]u8 = undefined;
    while (true) {
        const n = try readSome(f, &buf);
        if (n == 0) break;
        try out.appendSlice(gpa, buf[0..n]);
    }
    return try out.toOwnedSlice(gpa);
}

const Tm = extern struct { sec: c_int, min: c_int, hour: c_int, mday: c_int, mon: c_int, year: c_int, wday: c_int, yday: c_int, isdst: c_int, gmtoff: c_long, zone: ?[*:0]const u8 };
extern "c" fn localtime_r(t: *const c.time_t, out: *Tm) ?*Tm;
/// Differs for every day, as the clock on the wall sees it.
pub fn localDay(ms: i64) i32 {
    if (windows) {
        const t: u64 = @intCast(@max(0, ms + 11_644_473_600_000) * 10_000);
        var utc: win.Time = undefined;
        var here: win.Time = undefined;
        if (win.FileTimeToSystemTime(&t, &utc) == 0 or win.SystemTimeToTzSpecificLocalTime(null, &utc, &here) == 0) return 0;
        return (@as(i32, here.year) * 12 + here.month) * 32 + here.day;
    }
    var tm: Tm = undefined;
    const t: c.time_t = @intCast(@divFloor(ms, 1000));
    _ = localtime_r(&t, &tm) orelse return 0;
    return tm.year * 400 + tm.yday;
}

/// A file as memory, read as it is needed. It stays for good.
pub fn mapFile(path: []const u8) ?[]const u8 {
    const f = openFile(path, .{}) catch return null;
    defer closeFile(f);
    if (windows) {
        var len: i64 = 0;
        if (win.GetFileSizeEx(f, &len) == 0 or len <= 0) return null;
        const m = win.CreateFileMappingW(f, null, 2, 0, 0, null) orelse return null;
        defer _ = win.CloseHandle(m);
        return (win.MapViewOfFile(m, 4, 0, 0, 0) orelse return null)[0..@intCast(len)];
    }
    const len = c.lseek(f, 0, 2);
    if (len <= 0) return null;
    const at = c.mmap(null, @intCast(len), .{ .READ = true }, .{ .TYPE = .PRIVATE }, f, 0);
    if (at == c.MAP_FAILED) return null;
    return @as([*]const u8, @ptrCast(at))[0..@intCast(len)];
}

/// Replaces a file in one step, so a crash never leaves half of it. Only the owner can read it.
pub fn writeFile(path: []const u8, bytes: []const u8) !void {
    const tmp = try std.fmt.allocPrint(gpa, "{s}.tmp", .{path});
    defer gpa.free(tmp);
    const f = try openFile(tmp, .{ .write = true, .fresh = true });
    {
        defer closeFile(f);
        try writeAll(f, bytes);
        if (windows) {
            _ = win.FlushFileBuffers(f);
        } else _ = c.fsync(f);
    }
    try rename(tmp, path);
}

pub fn appendFile(path: []const u8, bytes: []const u8) !void {
    const f = try openFile(path, .{ .write = true, .create = true, .append = true });
    defer closeFile(f);
    try writeAll(f, bytes);
}

/// Waits until a file is really on the disk.
pub fn settleFile(path: []const u8) !void {
    const f = try openFile(path, .{ .write = true });
    defer closeFile(f);
    if (windows) {
        if (win.FlushFileBuffers(f) == 0) return error.WriteFailed;
    } else if (c.fsync(f) != 0) return error.WriteFailed;
}

/// Holds `path` for as long as this program runs.
pub fn lockFile(path: []const u8) !void {
    _ = openFile(path, .{ .write = true, .create = true, .alone = true }) catch return error.AlreadyRunning;
}

/// A new name for a file that may go, for tests.
pub fn temporary(comptime name: []const u8) ![]const u8 {
    const dir = if (windows) env("TEMP") orelse "." else "/tmp";
    return std.fmt.allocPrint(gpa, "{s}/quikk-" ++ name ++ "-{s}", .{ dir, &hex(randomBytes(8)) });
}

pub fn hex(bytes: anytype) [bytes.len * 2]u8 {
    return std.fmt.bytesToHex(bytes, .lower);
}

pub fn unhex(comptime n: usize, text: []const u8) ![n]u8 {
    if (text.len != n * 2) return error.BadHex;
    var out: [n]u8 = undefined;
    _ = try std.fmt.hexToBytes(&out, text);
    return out;
}
