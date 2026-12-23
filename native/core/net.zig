//! TCP sockets and the encrypted, framed link on top of them.
const std = @import("std");
const c = std.c;
const sys = @import("sys.zig");
const noise = @import("noise.zig");
const gpa = sys.gpa;
const mac = @import("builtin").os.tag.isDarwin();

pub const max_message = 8 << 20;
const max_queue = 32 << 20;
const chunk = 60_000;

const Ifaddrs = extern struct {
    next: ?*Ifaddrs,
    name: [*:0]const u8,
    flags: c_uint,
    addr: ?*c.sockaddr,
    netmask: ?*c.sockaddr,
    dst: ?*c.sockaddr,
    data: ?*anyopaque,
};
extern "c" fn getifaddrs(out: *?*Ifaddrs) c_int;
extern "c" fn freeifaddrs(list: ?*Ifaddrs) void;
extern "c" fn fcntl(fd: c.fd_t, cmd: c_int, ...) c_int;
extern "c" fn pthread_cond_signal(cond: *c.pthread_cond_t) c_int;

fn setTimeout(fd: c.fd_t, seconds: i32) void {
    const tv: c.timeval = .{ .sec = seconds, .usec = 0 };
    _ = c.setsockopt(fd, c.SOL.SOCKET, c.SO.RCVTIMEO, &tv, @sizeOf(c.timeval));
    _ = c.setsockopt(fd, c.SOL.SOCKET, c.SO.SNDTIMEO, &tv, @sizeOf(c.timeval));
}

pub fn listen(port: u16) !struct { fd: c.fd_t, port: u16 } {
    const fd = c.socket(c.AF.INET, c.SOCK.STREAM, 0);
    if (fd < 0) return error.SocketFailed;
    errdefer _ = c.close(fd);
    const on: c_int = 1;
    _ = c.setsockopt(fd, c.SOL.SOCKET, c.SO.REUSEADDR, &on, @sizeOf(c_int));
    var addr: c.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = 0 };
    if (c.bind(fd, @ptrCast(&addr), @sizeOf(c.sockaddr.in)) != 0) return error.PortInUse;
    if (c.listen(fd, 32) != 0) return error.ListenFailed;
    var len: c.socklen_t = @sizeOf(c.sockaddr.in);
    if (c.getsockname(fd, @ptrCast(&addr), &len) != 0) return error.ListenFailed;
    return .{ .fd = fd, .port = std.mem.bigToNative(u16, addr.port) };
}

fn ipText(buf: *[16]u8, addr: u32) []const u8 {
    const b: [4]u8 = @bitCast(addr);
    return std.fmt.bufPrint(buf, "{d}.{d}.{d}.{d}", .{ b[0], b[1], b[2], b[3] }) catch unreachable;
}

pub fn accept(fd: c.fd_t, ip: *[16]u8) !struct { fd: c.fd_t, ip: []const u8 } {
    var addr: c.sockaddr.in = undefined;
    var len: c.socklen_t = @sizeOf(c.sockaddr.in);
    const got = c.accept(fd, @ptrCast(&addr), &len);
    if (got < 0) return error.AcceptFailed;
    return .{ .fd = got, .ip = ipText(ip, addr.addr) };
}

/// Addresses other computers on the same network can use to reach this one.
pub fn localAddresses(arena: std.mem.Allocator) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var list: ?*Ifaddrs = null;
    if (getifaddrs(&list) != 0) return out.items;
    defer freeifaddrs(list);
    var at = list;
    while (at) |i| : (at = i.next) {
        const sa = i.addr orelse continue;
        if (sa.family != c.AF.INET) continue;
        const in: *align(1) const c.sockaddr.in = @ptrCast(sa);
        const b: [4]u8 = @bitCast(in.addr);
        if (b[0] == 127 or (b[0] == 169 and b[1] == 254)) continue;
        var buf: [16]u8 = undefined;
        try out.append(arena, try arena.dupe(u8, ipText(&buf, in.addr)));
    }
    return out.items;
}

/// Splits `host:port`.
pub fn splitAddress(text: []const u8) !struct { host: []const u8, port: u16 } {
    const at = std.mem.lastIndexOfScalar(u8, text, ':') orelse return error.BadAddress;
    if (at == 0 or at > 253) return error.BadAddress;
    for (text[0..at]) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '.' and ch != '-') return error.BadAddress;
    const port = std.fmt.parseInt(u16, text[at + 1 ..], 10) catch return error.BadAddress;
    if (port == 0) return error.BadAddress;
    return .{ .host = text[0..at], .port = port };
}

pub fn dial(address: []const u8) !c.fd_t {
    const parts = try splitAddress(address);
    const host = try gpa.dupeSentinel(u8, parts.host, 0);
    defer gpa.free(host);
    var port_buf: [8]u8 = undefined;
    const port = try std.fmt.bufPrintSentinel(&port_buf, "{d}", .{parts.port}, 0);
    var hints: c.addrinfo = std.mem.zeroes(c.addrinfo);
    hints.family = c.AF.INET;
    hints.socktype = c.SOCK.STREAM;
    var found: ?*c.addrinfo = null;
    if (@intFromEnum(c.getaddrinfo(host, port, &hints, &found)) != 0) return error.UnknownHost;
    const info = found orelse return error.UnknownHost;
    defer c.freeaddrinfo(info);
    // A harmless looking name can lead into the network this computer is on, where a stranger
    // has no business. Whoever means that has to write the address itself.
    const to: *align(1) const c.sockaddr.in = @ptrCast(info.addr.?);
    var ip: [16]u8 = undefined;
    const isPrivate = @import("relay.zig").isPrivate;
    if (isPrivate(ipText(&ip, to.addr)) and !isPrivate(parts.host)) return error.PrivateAddress;

    const fd = c.socket(c.AF.INET, c.SOCK.STREAM, 0);
    if (fd < 0) return error.SocketFailed;
    errdefer _ = c.close(fd);
    // Connect without blocking, so an address that is gone costs seconds instead of minutes.
    const F_GETFL = 3;
    const F_SETFL = 4;
    const nonblock: c_int = @bitCast(c.O{ .NONBLOCK = true });
    const flags = fcntl(fd, F_GETFL, @as(c_int, 0));
    _ = fcntl(fd, F_SETFL, flags | nonblock);
    if (c.connect(fd, info.addr.?, info.addrlen) != 0) {
        var p = [_]c.pollfd{.{ .fd = fd, .events = c.POLL.OUT, .revents = 0 }};
        if (c.poll(&p, 1, 5000) != 1) return error.TimedOut;
        var addr: c.sockaddr.in = undefined;
        var len: c.socklen_t = @sizeOf(c.sockaddr.in);
        if (c.getpeername(fd, @ptrCast(&addr), &len) != 0) return error.Refused;
    }
    _ = fcntl(fd, F_SETFL, flags);
    return fd;
}

fn readAll(fd: c.fd_t, out: []u8) !void {
    var done: usize = 0;
    while (done < out.len) {
        const n = c.recv(fd, out[done..].ptr, out.len - done, 0);
        if (n <= 0) return error.Closed;
        done += @intCast(n);
    }
}

pub fn sendAll(fd: c.fd_t, bytes: []const u8) !void {
    var done: usize = 0;
    while (done < bytes.len) {
        const n = c.send(fd, bytes[done..].ptr, bytes.len - done, if (mac) 0 else c.MSG.NOSIGNAL);
        if (n <= 0) return error.Closed;
        done += @intCast(n);
    }
}

/// What a caller wants. Somebody who calls a person also shows a tag that only people they
/// know can work out, so strangers never learn who is at an address.
pub const Purpose = enum(u8) { network = 0, person = 1, _ };

fn prepare(fd: c.fd_t) void {
    const on: c_int = 1;
    if (mac) _ = c.setsockopt(fd, c.SOL.SOCKET, c.SO.NOSIGPIPE, &on, @sizeOf(c_int));
    setTimeout(fd, 10);
}

pub fn hail(fd: c.fd_t, purpose: Purpose, tag: [32]u8) !void {
    prepare(fd);
    var out: [33]u8 = undefined;
    out[0] = @intFromEnum(purpose);
    out[1..].* = tag;
    try sendAll(fd, &out);
}

pub fn hear(fd: c.fd_t) !struct { purpose: Purpose, tag: [32]u8 } {
    prepare(fd);
    var in: [33]u8 = undefined;
    try readAll(fd, &in);
    return .{ .purpose = @enumFromInt(in[0]), .tag = in[1..].* };
}

/// Prepares a connection that carries somebody else's link, which has its own pings.
pub fn carry(fd: c.fd_t) void {
    prepare(fd);
    const on: c_int = 1;
    _ = c.setsockopt(fd, c.IPPROTO.TCP, 1, &on, @sizeOf(c_int)); // TCP_NODELAY
    setTimeout(fd, 90);
}

/// Two sockets joined to each other.
pub fn pair() ![2]c.fd_t {
    var fds: [2]c.fd_t = undefined;
    if (c.socketpair(c.AF.UNIX, c.SOCK.STREAM, 0, &fds) != 0) return error.SocketFailed;
    const size: c_int = 128 << 10;
    const wait: c.timeval = .{ .sec = 20, .usec = 0 };
    for (fds) |fd| {
        prepare(fd);
        _ = c.setsockopt(fd, c.SOL.SOCKET, c.SO.SNDBUF, &size, @sizeOf(c_int));
        _ = c.setsockopt(fd, c.SOL.SOCKET, c.SO.RCVBUF, &size, @sizeOf(c_int));
    }
    // The end that carries traffic waits for as long as the other one is open.
    const forever: c.timeval = .{ .sec = 0, .usec = 0 };
    _ = c.setsockopt(fds[0], c.SOL.SOCKET, c.SO.RCVTIMEO, &forever, @sizeOf(c.timeval));
    _ = c.setsockopt(fds[0], c.SOL.SOCKET, c.SO.SNDTIMEO, &wait, @sizeOf(c.timeval));
    return fds;
}

/// One encrypted connection. One thread reads; another drains the outgoing queue, so a
/// slow peer never holds anybody else up.
pub const Link = struct {
    fd: c.fd_t,
    session: noise.Session,
    outgoing: bool,

    lock: sys.Mutex = .{},
    wake: c.pthread_cond_t = .{},
    queue: std.ArrayList([]u8) = .empty,
    queued: usize = 0,
    /// Goes out only while nothing else is waiting.
    slow: std.ArrayList([]u8) = .empty,
    slow_queued: usize = 0,
    closed: bool = false,
    writer: ?std.Thread = null,

    pub fn open(fd: c.fd_t, me: *const noise.Identity, outgoing: bool) !Link {
        const on: c_int = 1;
        _ = c.setsockopt(fd, c.IPPROTO.TCP, 1, &on, @sizeOf(c_int)); // TCP_NODELAY
        prepare(fd);
        var m1: [noise.len1]u8 = undefined;
        var m2: [noise.len2]u8 = undefined;
        var m3: [noise.len3]u8 = undefined;
        const session = if (outgoing) blk: {
            var i = noise.Initiator.start(me, &m1);
            try sendAll(fd, &m1);
            try readAll(fd, &m2);
            const s = try i.finish(&m2, &m3);
            try sendAll(fd, &m3);
            break :blk s;
        } else blk: {
            try readAll(fd, &m1);
            var r = try noise.Responder.reply(me, &m1, &m2);
            try sendAll(fd, &m2);
            try readAll(fd, &m3);
            break :blk try r.finish(&m3);
        };
        setTimeout(fd, 60);
        return .{ .fd = fd, .session = session, .outgoing = outgoing };
    }

    pub fn startWriter(l: *Link) !void {
        l.writer = try std.Thread.spawn(.{}, write, .{l});
    }

    /// Queues a message. Drops the connection if the peer has stopped reading.
    pub fn send(l: *Link, message: []const u8) void {
        l.lock.lock();
        defer l.lock.unlock();
        if (l.closed) return;
        if (l.queued + message.len > max_queue) return l.closeLocked();
        const copy = gpa.dupe(u8, message) catch return l.closeLocked();
        l.queue.append(gpa, copy) catch {
            gpa.free(copy);
            return l.closeLocked();
        };
        l.queued += copy.len;
        _ = pthread_cond_signal(&l.wake);
    }

    /// Queues something that may wait behind everything sent with `send`.
    pub fn sendSlow(l: *Link, message: []const u8) void {
        l.lock.lock();
        defer l.lock.unlock();
        if (l.closed) return;
        const copy = gpa.dupe(u8, message) catch return;
        l.slow.append(gpa, copy) catch return gpa.free(copy);
        l.slow_queued += copy.len;
        _ = pthread_cond_signal(&l.wake);
    }
    pub fn slowBacklog(l: *Link) usize {
        l.lock.lock();
        defer l.lock.unlock();
        return l.slow_queued;
    }

    /// Bytes waiting to go out.
    pub fn backlog(l: *Link) usize {
        l.lock.lock();
        defer l.lock.unlock();
        return l.queued;
    }

    fn closeLocked(l: *Link) void {
        l.closed = true;
        _ = c.shutdown(l.fd, 2);
        _ = pthread_cond_signal(&l.wake);
    }

    pub fn close(l: *Link) void {
        l.lock.lock();
        defer l.lock.unlock();
        l.closeLocked();
    }

    /// Call once, from the reading thread, after the last use.
    pub fn deinit(l: *Link) void {
        l.close();
        if (l.writer) |w| w.join();
        _ = c.close(l.fd);
        for (l.queue.items) |m| gpa.free(m);
        l.queue.deinit(gpa);
        for (l.slow.items) |m| gpa.free(m);
        l.slow.deinit(gpa);
    }

    fn write(l: *Link) void {
        while (true) {
            l.lock.lock();
            while (l.queue.items.len + l.slow.items.len == 0 and !l.closed) _ = c.pthread_cond_wait(&l.wake, &l.lock.raw);
            if (l.closed) return l.lock.unlock();
            const first = l.queue.items.len > 0;
            const message = (if (first) &l.queue else &l.slow).orderedRemove(0);
            (if (first) &l.queued else &l.slow_queued).* -= message.len;
            l.lock.unlock();
            defer gpa.free(message);
            l.writeMessage(message) catch return l.close();
        }
    }

    fn writeMessage(l: *Link, message: []const u8) !void {
        var plain: [chunk + 1]u8 = undefined;
        var frame: [2 + chunk + 1 + 16]u8 = undefined;
        var rest = message;
        while (true) {
            const n = @min(rest.len, chunk);
            plain[0] = @intFromBool(n < rest.len);
            @memcpy(plain[1..][0..n], rest[0..n]);
            const sealed = n + 1 + 16;
            std.mem.writeInt(u16, frame[0..2], @intCast(sealed), .big);
            try l.session.send.seal(frame[2..][0..sealed], "", plain[0 .. n + 1]);
            try sendAll(l.fd, frame[0 .. 2 + sealed]);
            rest = rest[n..];
            if (rest.len == 0) return;
        }
    }

    /// Reads one message; the caller frees it.
    pub fn receive(l: *Link) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        var sealed: [chunk + 1 + 16]u8 = undefined;
        var plain: [chunk + 1]u8 = undefined;
        while (true) {
            var head: [2]u8 = undefined;
            try readAll(l.fd, &head);
            const n = std.mem.readInt(u16, &head, .big);
            if (n < 17 or n > sealed.len) return error.BadFrame;
            try readAll(l.fd, sealed[0..n]);
            try l.session.recv.open(plain[0 .. n - 16], "", sealed[0..n]);
            if (out.items.len + n > max_message) return error.TooLong;
            try out.appendSlice(gpa, plain[1 .. n - 16]);
            if (plain[0] == 0) return out.toOwnedSlice(gpa);
        }
    }
};

test "addresses" {
    try std.testing.expectEqual(47110, (try splitAddress("example.org:47110")).port);
    // Other ways to write 127.0.0.1.
    for ([_][]const u8{ "127.1:9", "2130706433:9", "0x7f000001:9" }) |x| try std.testing.expectError(error.PrivateAddress, dial(x));
    for ([_][]const u8{ "", ":1", "a:", "a:0", "a:99999", "a b:1", "http://a:1" }) |bad|
        try std.testing.expectError(error.BadAddress, splitAddress(bad));
}
