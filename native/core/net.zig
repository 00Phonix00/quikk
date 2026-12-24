//! TCP sockets and the encrypted, framed link on top of them.
const std = @import("std");
const sockets = @import("sockets.zig");
const sys = @import("sys.zig");
const noise = @import("noise.zig");
const gpa = sys.gpa;

pub const Socket = sockets.Socket;
pub const none = sockets.none;
pub const close = sockets.close;
pub const cut = sockets.cut;

pub const max_message = 8 << 20;
const max_queue = 32 << 20;
const chunk = 60_000;

pub fn listen(port: u16) !@typeInfo(@typeInfo(@TypeOf(sockets.listen)).@"fn".return_type.?).error_union.payload {
    return sockets.listen(.{ 0, 0, 0, 0 }, port);
}

fn ipText(buf: *[16]u8, b: [4]u8) []const u8 {
    return std.fmt.bufPrint(buf, "{d}.{d}.{d}.{d}", .{ b[0], b[1], b[2], b[3] }) catch unreachable;
}

pub fn accept(fd: Socket, ip: *[16]u8) !struct { fd: Socket, ip: []const u8 } {
    const got = try sockets.accept(fd);
    return .{ .fd = got.fd, .ip = ipText(ip, got.ip) };
}

/// Addresses other computers on the same network can use to reach this one.
pub fn localAddresses(arena: std.mem.Allocator) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var all: [32][4]u8 = undefined;
    for (sockets.own(&all)) |b| {
        if (b[0] == 127 or (b[0] == 169 and b[1] == 254)) continue;
        var buf: [16]u8 = undefined;
        try out.append(arena, try arena.dupe(u8, ipText(&buf, b)));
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

pub fn dial(address: []const u8) !Socket {
    const parts = try splitAddress(address);
    const host = try gpa.dupeSentinel(u8, parts.host, 0);
    defer gpa.free(host);
    var found: [1][4]u8 = undefined;
    _ = try sockets.lookUp(host, &found);
    // A harmless looking name can lead into the network this computer is on, where a stranger
    // has no business. Whoever means that has to write the address itself.
    var ip: [16]u8 = undefined;
    const isPrivate = @import("relay.zig").isPrivate;
    if (isPrivate(ipText(&ip, found[0])) and !isPrivate(parts.host)) return error.PrivateAddress;
    return sockets.connect(found[0], parts.port);
}

/// How many bytes came. Zero when nothing will come any more.
pub fn receive(fd: Socket, out: []u8) usize {
    return sockets.read(fd, out) catch 0;
}

fn readAll(fd: Socket, out: []u8) !void {
    var done: usize = 0;
    while (done < out.len) done += try sockets.read(fd, out[done..]);
}

pub fn sendAll(fd: Socket, bytes: []const u8) !void {
    var done: usize = 0;
    while (done < bytes.len) done += try sockets.write(fd, bytes[done..]);
}

/// What a caller wants. Somebody who calls a person also shows a tag that only people they
/// know can work out, so strangers never learn who is at an address.
pub const Purpose = enum(u8) { network = 0, person = 1, _ };

fn prepare(fd: Socket) void {
    sockets.quiet(fd);
    sockets.setTimeouts(fd, 10, 10);
}

pub fn hail(fd: Socket, purpose: Purpose, tag: [32]u8) !void {
    prepare(fd);
    var out: [33]u8 = undefined;
    out[0] = @backingInt(purpose);
    out[1..].* = tag;
    try sendAll(fd, &out);
}

pub fn hear(fd: Socket) !struct { purpose: Purpose, tag: [32]u8 } {
    prepare(fd);
    var in: [33]u8 = undefined;
    try readAll(fd, &in);
    return .{ .purpose = @fromBackingInt(@intCast(in[0])), .tag = in[1..].* };
}

/// Prepares a connection that carries somebody else's link, which has its own pings.
pub fn carry(fd: Socket) void {
    prepare(fd);
    sockets.hurry(fd);
    sockets.setTimeouts(fd, 90, 90);
}

/// Two sockets joined to each other.
pub fn pair() ![2]Socket {
    const fds = try sockets.pair(128 << 10);
    // The end that carries traffic waits for as long as the other one is open.
    prepare(fds[1]);
    prepare(fds[0]);
    sockets.setTimeouts(fds[0], 0, 20);
    return fds;
}

/// One encrypted connection. One thread reads; another drains the outgoing queue, so a
/// slow peer never holds anybody else up.
pub const Link = struct {
    fd: Socket,
    session: noise.Session,
    outgoing: bool,

    lock: sys.Mutex = .{},
    wake: sys.Signal = .{},
    queue: std.ArrayList([]u8) = .empty,
    queued: usize = 0,
    /// Goes out only while nothing else is waiting.
    slow: std.ArrayList([]u8) = .empty,
    slow_queued: usize = 0,
    closed: bool = false,
    writer: ?std.Thread = null,

    pub fn open(fd: Socket, me: *const noise.Identity, outgoing: bool) !Link {
        sockets.hurry(fd);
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
        sockets.setTimeouts(fd, 60, 60);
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
        l.wake.wake();
    }

    /// Queues something that may wait behind everything sent with `send`.
    pub fn sendSlow(l: *Link, message: []const u8) void {
        l.lock.lock();
        defer l.lock.unlock();
        if (l.closed) return;
        const copy = gpa.dupe(u8, message) catch return;
        l.slow.append(gpa, copy) catch return gpa.free(copy);
        l.slow_queued += copy.len;
        l.wake.wake();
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
        sockets.cut(l.fd);
        l.wake.wake();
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
        sockets.close(l.fd);
        for (l.queue.items) |m| gpa.free(m);
        l.queue.deinit(gpa);
        for (l.slow.items) |m| gpa.free(m);
        l.slow.deinit(gpa);
    }

    fn write(l: *Link) void {
        while (true) {
            l.lock.lock();
            while (l.queue.items.len + l.slow.items.len == 0 and !l.closed) l.wake.wait(&l.lock);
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
    for ([_][]const u8{ "127.1:9", "2130706433:9", "0x7f000001:9" }) |x| {
        // Windows does not read these as addresses in the first place.
        const e = if (dial(x)) |_| return error.TestUnexpectedResult else |e| e;
        try std.testing.expect(e == error.PrivateAddress or (@import("builtin").os.tag == .windows and e == error.UnknownHost));
    }
    for ([_][]const u8{ "", ":1", "a:", "a:0", "a:99999", "a b:1", "http://a:1" }) |bad|
        try std.testing.expectError(error.BadAddress, splitAddress(bad));
}
