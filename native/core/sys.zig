//! The few operating system services the core needs, straight from libc.
const std = @import("std");
const c = std.c;

pub const gpa = std.heap.c_allocator;

extern "c" fn getentropy(buf: [*]u8, len: usize) c_int;
extern "c" fn chmod(path: [*:0]const u8, mode: c.mode_t) c_int;

pub const Mutex = struct {
    raw: c.pthread_mutex_t = .{},

    pub fn lock(m: *Mutex) void {
        _ = c.pthread_mutex_lock(&m.raw);
    }
    pub fn unlock(m: *Mutex) void {
        _ = c.pthread_mutex_unlock(&m.raw);
    }
};

pub fn random(buf: []u8) void {
    if (comptime @import("builtin").os.tag.isDarwin()) return c.arc4random_buf(buf.ptr, buf.len);
    var rest = buf;
    while (rest.len > 0) {
        const n = @min(rest.len, 256);
        // Keys come from here, so going on without it is not an option.
        if (getentropy(rest.ptr, n) != 0) @panic("no random numbers");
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
    var ts: c.timespec = undefined;
    _ = c.clock_gettime(.REALTIME, &ts);
    return @as(i64, @intCast(ts.sec)) * 1000 + @divTrunc(@as(i64, @intCast(ts.nsec)), 1_000_000);
}

pub fn sleepMs(ms: u32) void {
    const ts: c.timespec = .{ .sec = @intCast(ms / 1000), .nsec = @intCast(@as(u64, ms % 1000) * 1_000_000) };
    _ = c.nanosleep(&ts, null);
}

pub fn makeDir(path: []const u8) !void {
    const z = try gpa.dupeSentinel(u8, path, 0);
    defer gpa.free(z);
    _ = c.mkdir(z, 0o700);
    _ = chmod(z, 0o700);
}

/// Creates a folder if it is missing, and leaves it alone otherwise.
pub fn makeParent(path: []const u8) void {
    const z = gpa.dupeSentinel(u8, path, 0) catch return;
    defer gpa.free(z);
    _ = c.mkdir(z, 0o755);
}

fn writeAll(fd: c.fd_t, bytes: []const u8) !void {
    var done: usize = 0;
    while (done < bytes.len) {
        const n = c.write(fd, bytes[done..].ptr, bytes.len - done);
        if (n <= 0) return error.WriteFailed;
        done += @intCast(n);
    }
}

/// Returns null when the file does not exist.
pub fn readFile(path: []const u8) !?[]u8 {
    const z = try gpa.dupeSentinel(u8, path, 0);
    defer gpa.free(z);
    const fd = c.open(z, .{ .ACCMODE = .RDONLY });
    if (fd < 0) return null;
    defer _ = c.close(fd);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var buf: [16384]u8 = undefined;
    while (true) {
        const n = c.read(fd, &buf, buf.len);
        if (n < 0) return error.ReadFailed;
        if (n == 0) break;
        try out.appendSlice(gpa, buf[0..@intCast(n)]);
    }
    return try out.toOwnedSlice(gpa);
}

/// Replaces a file in one step, so a crash never leaves half of it. Only the owner can read it.
pub fn writeFile(path: []const u8, bytes: []const u8) !void {
    const z = try gpa.dupeSentinel(u8, path, 0);
    defer gpa.free(z);
    const tmp = try std.fmt.allocPrintSentinel(gpa, "{s}.tmp", .{path}, 0);
    defer gpa.free(tmp);
    const fd = c.open(tmp, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, @as(c_int, 0o600));
    if (fd < 0) return error.OpenFailed;
    {
        defer _ = c.close(fd);
        try writeAll(fd, bytes);
        _ = c.fsync(fd);
    }
    if (c.rename(tmp, z) != 0) return error.RenameFailed;
}

pub fn appendFile(path: []const u8, bytes: []const u8) !void {
    const z = try gpa.dupeSentinel(u8, path, 0);
    defer gpa.free(z);
    const fd = c.open(z, .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true }, @as(c_int, 0o600));
    if (fd < 0) return error.OpenFailed;
    defer _ = c.close(fd);
    try writeAll(fd, bytes);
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

/// Holds `path` for as long as this program runs.
pub fn lockFile(path: []const u8) !void {
    const z = try gpa.dupeSentinel(u8, path, 0);
    defer gpa.free(z);
    const fd = std.c.open(z, .{ .ACCMODE = .RDWR, .CREAT = true, .CLOEXEC = true }, @as(c_uint, 0o600));
    if (fd < 0) return error.CannotWrite;
    const exclusive_now = 2 | 4;
    if (std.c.flock(fd, exclusive_now) != 0) return error.AlreadyRunning;
}
