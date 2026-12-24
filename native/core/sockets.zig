//! TCP sockets on every system.
const std = @import("std");
const builtin = @import("builtin");
const c = std.c;
const windows = builtin.os.tag == .windows;
const mac = builtin.os.tag.isDarwin();

pub const Socket = if (windows) usize else c.fd_t;
pub const none: Socket = if (windows) std.math.maxInt(usize) else -1;

pub const Address = extern struct {
    family: if (mac) extern struct { len: u8 = 16, family: u8 = 2 } else u16 = if (mac) .{} else 2,
    port: u16 = 0,
    ip: [4]u8 = .{ 0, 0, 0, 0 },
    zero: [8]u8 = @splat(0),
};

const Info = if (windows) extern struct {
    flags: c_int = 0,
    family: c_int = 0,
    kind: c_int = 0,
    protocol: c_int = 0,
    len: usize = 0,
    name: ?[*:0]u8 = null,
    address: ?*const Address = null,
    next: ?*const Info = null,
} else c.addrinfo;

const ws = struct {
    extern "ws2_32" fn WSAStartup(version: u16, data: *[512]u8) callconv(.winapi) c_int;
    extern "ws2_32" fn socket(family: c_int, kind: c_int, protocol: c_int) callconv(.winapi) Socket;
    extern "ws2_32" fn closesocket(s: Socket) callconv(.winapi) c_int;
    extern "ws2_32" fn shutdown(s: Socket, how: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn setsockopt(s: Socket, level: c_int, name: c_int, value: *const anyopaque, len: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn getsockopt(s: Socket, level: c_int, name: c_int, value: *anyopaque, len: *c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn bind(s: Socket, a: *const Address, len: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn listen(s: Socket, count: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn accept(s: Socket, a: *Address, len: *c_int) callconv(.winapi) Socket;
    extern "ws2_32" fn connect(s: Socket, a: *const Address, len: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn getsockname(s: Socket, a: *Address, len: *c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn getpeername(s: Socket, a: *Address, len: *c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn recv(s: Socket, buf: [*]u8, len: c_int, flags: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn send(s: Socket, buf: [*]const u8, len: c_int, flags: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn ioctlsocket(s: Socket, cmd: c_long, value: *c_ulong) callconv(.winapi) c_int;
    extern "ws2_32" fn WSAPoll(p: *Poll, count: c_ulong, ms: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn gethostname(buf: [*]u8, len: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn getaddrinfo(host: [*:0]const u8, port: ?[*:0]const u8, hints: *const Info, out: *?*const Info) callconv(.winapi) c_int;
    extern "ws2_32" fn freeaddrinfo(i: *const Info) callconv(.winapi) void;
    const Poll = extern struct { s: Socket, events: i16, got: i16 };

    var began: std.atomic.Value(bool) = .init(false);
    fn begin() void {
        if (began.swap(true, .acq_rel)) return;
        var data: [512]u8 align(8) = undefined;
        _ = WSAStartup(0x0202, &data);
    }
};

extern "c" fn fcntl(fd: c.fd_t, cmd: c_int, ...) c_int;

pub fn close(s: Socket) void {
    if (windows) {
        _ = ws.closesocket(s);
    } else _ = c.close(s);
}
/// Ends a connection. Whoever reads or writes on it stops.
pub fn cut(s: Socket) void {
    if (windows) {
        _ = ws.shutdown(s, 2);
    } else _ = c.shutdown(s, 2);
}

extern "kernel32" fn SetHandleInformation(h: *anyopaque, mask: u32, flags: u32) callconv(.winapi) c_int;
/// Programs that we start don't get our connections.
fn ours(s: Socket) Socket {
    if (windows) {
        const inherit = 1;
        _ = SetHandleInformation(@ptrFromInt(s), inherit, 0);
    } else _ = fcntl(s, c.F.SETFD, @as(c_int, c.FD_CLOEXEC));
    return s;
}

fn make() !Socket {
    if (windows) {
        ws.begin();
        const s = ws.socket(2, 1, 0);
        return if (s == none) error.SocketFailed else ours(s);
    }
    const s = c.socket(c.AF.INET, c.SOCK.STREAM, 0);
    return if (s < 0) error.SocketFailed else ours(s);
}

const Option = enum { read_wait, write_wait, send_room, receive_room, no_delay, no_signal, reuse };
fn set(s: Socket, o: Option, value: c_int) void {
    if (windows) {
        const level: c_int, const name: c_int = switch (o) {
            .read_wait => .{ 0xffff, 0x1006 },
            .write_wait => .{ 0xffff, 0x1005 },
            .send_room => .{ 0xffff, 0x1001 },
            .receive_room => .{ 0xffff, 0x1002 },
            .no_delay => .{ 6, 1 },
            .no_signal => return,
            // Only whoever listens on a port gets its calls.
            .reuse => .{ 0xffff, ~@as(c_int, 4) },
        };
        const v: c_int = if (o == .read_wait or o == .write_wait) value * 1000 else value;
        _ = ws.setsockopt(s, level, name, &v, 4);
        return;
    }
    if (o == .read_wait or o == .write_wait) {
        const tv: c.timeval = .{ .sec = value, .usec = 0 };
        _ = c.setsockopt(s, c.SOL.SOCKET, if (o == .read_wait) c.SO.RCVTIMEO else c.SO.SNDTIMEO, &tv, @sizeOf(c.timeval));
        return;
    }
    const level: c_int, const name: u32 = switch (o) {
        .send_room => .{ c.SOL.SOCKET, c.SO.SNDBUF },
        .receive_room => .{ c.SOL.SOCKET, c.SO.RCVBUF },
        .no_delay => .{ c.IPPROTO.TCP, 1 },
        .no_signal => if (mac) .{ c.SOL.SOCKET, c.SO.NOSIGPIPE } else return,
        .reuse => .{ c.SOL.SOCKET, c.SO.REUSEADDR },
        else => unreachable,
    };
    _ = c.setsockopt(s, level, name, &value, @sizeOf(c_int));
}

/// How many seconds to wait for the other side. Zero is for ever.
pub fn setTimeouts(s: Socket, reading: u31, writing: u31) void {
    set(s, .read_wait, reading);
    set(s, .write_wait, writing);
}
pub fn hurry(s: Socket) void {
    set(s, .no_delay, 1);
}
pub fn quiet(s: Socket) void {
    set(s, .no_signal, 1);
}

pub fn listen(ip: [4]u8, port: u16) !struct { fd: Socket, port: u16 } {
    const s = try make();
    errdefer close(s);
    set(s, .reuse, 1);
    var a: Address = .{ .ip = ip, .port = std.mem.nativeToBig(u16, port) };
    if (windows) {
        if (ws.bind(s, &a, 16) != 0) return error.PortInUse;
        if (ws.listen(s, 32) != 0) return error.ListenFailed;
        var len: c_int = 16;
        if (ws.getsockname(s, &a, &len) != 0) return error.ListenFailed;
    } else {
        if (c.bind(s, @ptrCast(&a), 16) != 0) return error.PortInUse;
        if (c.listen(s, 32) != 0) return error.ListenFailed;
        var len: c.socklen_t = 16;
        if (c.getsockname(s, @ptrCast(&a), &len) != 0) return error.ListenFailed;
    }
    return .{ .fd = s, .port = std.mem.bigToNative(u16, a.port) };
}

pub fn accept(s: Socket) !struct { fd: Socket, ip: [4]u8, port: u16 } {
    var a: Address = .{};
    const got = if (windows) blk: {
        var len: c_int = 16;
        const got = ws.accept(s, &a, &len);
        if (got == none) return error.AcceptFailed;
        break :blk got;
    } else blk: {
        var len: c.socklen_t = 16;
        const got = c.accept(s, @ptrCast(&a), &len);
        if (got < 0) return error.AcceptFailed;
        break :blk got;
    };
    return .{ .fd = ours(got), .ip = a.ip, .port = std.mem.bigToNative(u16, a.port) };
}

/// Every IPv4 address of a host, up to the size of `out`.
pub fn lookUp(host: [:0]const u8, out: [][4]u8) ![][4]u8 {
    var hints: Info = std.mem.zeroes(Info);
    hints.family = 2;
    if (windows) hints.kind = 1 else hints.socktype = c.SOCK.STREAM;
    var n: usize = 0;
    if (windows) {
        ws.begin();
        var found: ?*const Info = null;
        if (ws.getaddrinfo(host, null, &hints, &found) != 0) return error.UnknownHost;
        defer ws.freeaddrinfo(found.?);
        var at = found;
        while (at) |i| : (at = i.next) if (n < out.len and i.address != null) {
            out[n] = i.address.?.ip;
            n += 1;
        };
    } else {
        var found: ?*c.addrinfo = null;
        if (@backingInt(c.getaddrinfo(host, null, &hints, &found)) != 0) return error.UnknownHost;
        defer c.freeaddrinfo(found.?);
        var at = found;
        while (at) |i| : (at = i.next) if (n < out.len and i.addr != null) {
            out[n] = @as(*align(1) const Address, @ptrCast(i.addr.?)).ip;
            n += 1;
        };
    }
    return if (n == 0) error.UnknownHost else out[0..n];
}

/// Connects without blocking, so an address that is gone costs seconds instead of minutes.
pub fn connect(ip: [4]u8, port: u16) !Socket {
    const s = try make();
    errdefer close(s);
    var a: Address = .{ .ip = ip, .port = std.mem.nativeToBig(u16, port) };
    if (windows) {
        var on: c_ulong = 1;
        const nonblocking: c_long = @bitCast(@as(c_ulong, 0x8004667e));
        _ = ws.ioctlsocket(s, nonblocking, &on);
        if (ws.connect(s, &a, 16) != 0) {
            var p: ws.Poll = .{ .s = s, .events = 0x10, .got = 0 };
            if (ws.WSAPoll(&p, 1, 5000) != 1) return error.TimedOut;
            var len: c_int = 16;
            if (ws.getpeername(s, &a, &len) != 0) return error.Refused;
        }
        on = 0;
        _ = ws.ioctlsocket(s, nonblocking, &on);
        return s;
    }
    const get, const put = .{ 3, 4 };
    const nonblock: c_int = @bitCast(c.O{ .NONBLOCK = true });
    const flags = fcntl(s, get, @as(c_int, 0));
    _ = fcntl(s, put, flags | nonblock);
    if (c.connect(s, @ptrCast(&a), 16) != 0) {
        var p = [_]c.pollfd{.{ .fd = s, .events = c.POLL.OUT, .revents = 0 }};
        if (c.poll(&p, 1, 5000) != 1) return error.TimedOut;
        var len: c.socklen_t = 16;
        if (c.getpeername(s, @ptrCast(&a), &len) != 0) return error.Refused;
    }
    _ = fcntl(s, put, flags);
    return s;
}

pub fn read(s: Socket, buf: []u8) !usize {
    const n = if (windows) ws.recv(s, buf.ptr, @intCast(@min(buf.len, 1 << 20)), 0) else c.recv(s, buf.ptr, buf.len, 0);
    return if (n <= 0) error.Closed else @intCast(n);
}
pub fn write(s: Socket, bytes: []const u8) !usize {
    const n = if (windows) ws.send(s, bytes.ptr, @intCast(@min(bytes.len, 1 << 20)), 0) else c.send(s, bytes.ptr, bytes.len, if (mac) 0 else c.MSG.NOSIGNAL);
    return if (n <= 0) error.Closed else @intCast(n);
}

/// Two sockets joined to each other, with room for `size` bytes each way.
pub fn pair(size: c_int) ![2]Socket {
    var fds: [2]Socket = undefined;
    if (windows) {
        // Windows has no such thing, so this computer calls itself.
        const l = try listen(.{ 127, 0, 0, 1 }, 0);
        defer close(l.fd);
        fds[0] = try connect(.{ 127, 0, 0, 1 }, l.port);
        errdefer close(fds[0]);
        var mine: Address = .{};
        var len: c_int = 16;
        if (ws.getsockname(fds[0], &mine, &len) != 0) return error.SocketFailed;
        while (true) {
            const got = try accept(l.fd);
            // Another program could have called in between.
            if (got.port == std.mem.bigToNative(u16, mine.port) and got.ip[0] == 127) {
                fds[1] = got.fd;
                break;
            }
            close(got.fd);
        }
        for (fds) |s| hurry(s);
    } else if (c.socketpair(c.AF.UNIX, c.SOCK.STREAM, 0, &fds) != 0) return error.SocketFailed;
    for (fds) |s| {
        set(s, .send_room, size);
        set(s, .receive_room, size);
    }
    return fds;
}

const Interface = extern struct {
    next: ?*Interface,
    name: [*:0]const u8,
    flags: c_uint,
    address: ?*align(1) const Address,
    mask: ?*anyopaque,
    to: ?*anyopaque,
    data: ?*anyopaque,
};
extern "c" fn getifaddrs(out: *?*Interface) c_int;
extern "c" fn freeifaddrs(list: ?*Interface) void;

/// The addresses of this computer.
pub fn own(out: [][4]u8) [][4]u8 {
    if (windows) {
        ws.begin();
        var name: [256]u8 = undefined;
        if (ws.gethostname(&name, name.len) != 0) return out[0..0];
        const z = std.mem.sliceTo(&name, 0);
        name[z.len] = 0;
        return lookUp(name[0..z.len :0], out) catch out[0..0];
    }
    var n: usize = 0;
    var list: ?*Interface = null;
    if (getifaddrs(&list) != 0) return out[0..0];
    defer freeifaddrs(list);
    var at = list;
    while (at) |i| : (at = i.next) {
        const a = i.address orelse continue;
        if ((if (mac) a.family.family else a.family) != 2 or n == out.len) continue;
        out[n] = a.ip;
        n += 1;
    }
    return out[0..n];
}
