//! Reaching each other with nothing to set up, the way blockchain nodes do.
//!
//! Every node calls out to a few nodes that can be reached, over links that carry the public
//! chain and are made under a throwaway identity. Nodes that can be reached also pass sealed
//! traffic between two people who cannot connect directly. The two find each other with a tag
//! that changes daily and that only they can work out, and run the usual handshake through
//! the relay, so the relay learns neither who they are nor what they say.
//!
//! Unless somebody chooses direct connections, nobody they talk to learns their address. They
//! link to one relay, the front, and through it to the relays where people meet them. The front
//! knows an address but no tags. The others know tags but only the front's address.
const std = @import("std");
const c = std.c;
const sys = @import("sys.zig");
const net = @import("net.zig");
const noise = @import("noise.zig");
const mail = @import("mail.zig");
const nodes = @import("node.zig");
const options = @import("options");
const Node = nodes.Node;
const Peer = nodes.Peer;
const Blake3 = std.crypto.hash.Blake3;
const gpa = sys.gpa;
const Hash = [32]u8;
const Allocator = std.mem.Allocator;

const day_ms = 24 * 60 * 60 * 1000;
const wanted_links = 3;
const most_links = 16;
const max_known = 1000;
const max_tags = 12_000;
const max_routes = 4096;
const max_routes_each = 64;
const max_tunnels = 256;
const piece = 32 << 10;
/// More than this waiting for a slow receiver makes the sender wait too.
const max_backlog = 1 << 20;
const max_exits_each = 32;
/// How long to look for a second relay before settling for one.
const patience_ms = 10_000;
/// The same when others work, but not by way of the front.
const long_patience_ms = 60_000;
const max_homes = 3;
const from_relay = 1 << 31;
/// First byte of a message that carries somebody's traffic. The others are JSON.
pub const data_mark = 1;
const head = 5;

/// A node that may be reachable.
const Known = struct {
    /// When it last answered. Zero if it never has.
    good: i64 = 0,
    next_try: i64 = 0,
    wait_ms: i64 = 2000,
    fails: u8 = 0,
    dialing: bool = false,
    /// Until then somebody we want to reach may be behind it.
    wanted_until: i64 = 0,
    /// Only heard of from somebody we talk to, who could be trying to learn our address.
    hinted: bool = false,
    /// When we last found out for ourselves that it is gone.
    gone: i64 = 0,
    checking: bool = false,
    /// Until then it is not used as the front, because it kept others from us.
    shunned_until: i64 = 0,
    /// It answers, but its owner does not want it used as a relay.
    refuses: bool = false,
};

/// Two links that this node joins together for others.
const Route = struct { a: *Peer, a_id: u32, b: *Peer, b_id: u32 };

/// Our own end of a connection through a relay, or a connection we make for somebody else.
const Tunnel = struct {
    via: ?*Peer,
    id: u32,
    fd: net.Socket,
    busy: u32 = 0,
    /// What arrived before the connection was up. Null once it is.
    held: ?std.ArrayList(u8) = null,
};

pub const State = struct {
    /// Shown to strangers, and different every time the program starts.
    me: noise.Identity,
    known: std.StringArrayHashMapUnmanaged(Known) = .empty,
    routes: std.ArrayList(Route) = .empty,
    tunnels: std.ArrayList(*Tunnel) = .empty,
    next_id: u32 = 1,
    /// Where friends expect to meet us, so we keep going back there.
    homes: std.ArrayList([]const u8) = .empty,
    /// Tags under which somebody may reach us at the moment.
    open: std.AutoArrayHashMapUnmanaged(Hash, void) = .empty,
    open_hour: i64 = 0,
    version: u32 = 0,
    stale: bool = true,
    /// Where others managed to call us back, found out without anybody setting it up.
    public: []const u8 = "",
    /// Whether strangers may use this computer as a relay. Null until somebody has decided.
    offer: ?bool = null,
    /// Whether others can call us, as far as another node could tell.
    reach: enum { unknown, closed, open } = .unknown,
    asked_at: i64 = 0,
};

pub fn offers(n: *Node) bool {
    return n.relay.offer == true;
}

/// Starts or stops relaying for strangers.
pub fn setOffer(n: *Node, on: bool) void {
    n.relay.offer = on;
    n.save();
    askWhetherOpen(n);
    // Those who relied on us find somebody else.
    if (!on) for (n.peers.items) |p| if (p.network and !p.link.outgoing) p.link.close();
    n.emitState();
}

/// Has the nodes that know our address anyway try to call us.
fn askWhetherOpen(n: *Node) void {
    n.relay.asked_at = sys.now();
    if (n.port == 0) return;
    for (n.peers.items) |p| if (p.network and p.ready and p.link.outgoing and !p.hidden)
        Node.send(p, .{ .t = "port", .port = n.port, .relay = offers(n) });
}

pub fn init(n: *Node) !void {
    n.relay = .{ .me = try .fromSeed(sys.randomBytes(32)) };
    // Tests must stay among themselves.
    if (sys.env("QUIKK_NO_SEEDS") != null) return;
    var lines = std.mem.tokenizeAny(u8, @embedFile("seeds.txt"), "\r\n");
    while (lines.next()) |line| if (line[0] != '#') {
        _ = add(n, std.mem.trim(u8, line, " \t")) catch {};
    };
}

/// Addresses that only mean something on one network.
pub fn isPrivate(host: []const u8) bool {
    var parts: [4]u8 = undefined;
    var it = std.mem.splitScalar(u8, host, '.');
    for (&parts) |*p| p.* = std.fmt.parseInt(u8, it.next() orelse return std.mem.eql(u8, host, "localhost"), 10) catch return std.mem.eql(u8, host, "localhost");
    if (it.next() != null) return false;
    return switch (parts[0]) {
        0, 10, 127 => true,
        100 => parts[1] >= 64 and parts[1] < 128,
        169 => parts[1] == 254,
        172 => parts[1] >= 16 and parts[1] < 32,
        192 => parts[1] == 168,
        else => false,
    };
}

pub fn add(n: *Node, address: []const u8) !*Known {
    _ = try net.splitAddress(address);
    if (n.relay.known.getPtr(address)) |k| return k;
    if (n.relay.known.count() >= max_known) return error.Busy;
    const got = try n.relay.known.getOrPutValue(gpa, try gpa.dupe(u8, address), .{});
    return got.value_ptr;
}

/// Connects to this node soon, because somebody we look for may be there.
pub fn want(n: *Node, address: []const u8) void {
    const fresh = !n.relay.known.contains(address);
    const k = add(n, address) catch return;
    if (fresh) k.hinted = true;
    k.wanted_until = sys.now() + 2 * 60 * 1000;
}

/// Nodes that have worked, best first.
pub fn goodNodes(n: *Node, a: Allocator, most: usize) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (n.relay.known.keys(), n.relay.known.values()) |k, v| if (v.good > 0) try out.append(a, k);
    std.mem.sort([]const u8, out.items, n, struct {
        fn before(x: *Node, l: []const u8, r: []const u8) bool {
            return x.relay.known.get(l).?.good > x.relay.known.get(r).?.good;
        }
    }.before);
    return out.items[0..@min(out.items.len, most)];
}

/// Where friends can find us when they cannot reach us directly.
pub fn mine(n: *Node, a: Allocator) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    // Somebody who can be reached relays for the people they know.
    if (n.direct and n.address.len > 0) try out.append(a, n.address);
    if (n.direct and n.relay.public.len > 0) try out.append(a, n.relay.public);
    for ([_]bool{ true, false }) |home| {
        for (n.peers.items) |p| if (p.told != 0 and isHome(n, p.address) == home and out.items.len < 5) try out.append(a, p.address);
        if (out.items.len > 0) break;
    }
    // Not linked right now, but that is where we will be.
    if (out.items.len == 0) try out.appendSlice(a, n.relay.homes.items);
    return out.items;
}

// ---------------------------------------------------------------- tags

fn dayOf(ms: i64) i64 {
    return @divFloor(ms, day_ms);
}

/// For somebody who holds an invite code from the person with this token.
pub fn doorTag(token: [16]u8, day: i64) Hash {
    return tagOf("quikk/door/v1", &token, "", day);
}

/// For reaching `listener`, by the one person they share `key` with.
pub fn pairTag(key: Hash, listener: Hash, day: i64) Hash {
    return tagOf("quikk/meet/v1", &key, &listener, day);
}

fn tagOf(label: []const u8, secret: []const u8, who: []const u8, day: i64) Hash {
    var h = Blake3.init(.{});
    h.update(label);
    h.update(secret);
    h.update(who);
    h.update(std.mem.asBytes(&std.mem.nativeToLittle(i64, day)));
    var out: Hash = undefined;
    h.final(&out);
    return out;
}

/// The tag to call somebody with today.
pub fn callTag(n: *Node, id: Hash) !Hash {
    const p = n.people.getPtr(id) orelse return error.Unknown;
    const today = dayOf(sys.now());
    if (p.door) |token| return doorTag(token, today);
    return pairTag(try n.pairKey(id), id, today);
}

/// Works out the tags we answer to, when people or the day have changed.
fn refresh(n: *Node) void {
    const now = sys.now();
    const r = &n.relay;
    if (!r.stale and r.open_hour == @divFloor(now, 60 * 60 * 1000)) return;
    r.stale = false;
    r.open_hour = @divFloor(now, 60 * 60 * 1000);
    r.version += 1;
    r.open.clearRetainingCapacity();
    mail.refresh(n) catch {};
    // Around midnight clocks may disagree about the day.
    const days = [_]i64{ dayOf(now - 60 * 60 * 1000), dayOf(now + 60 * 60 * 1000) };
    const me = n.me.id();
    for (if (days[0] == days[1]) days[0..1] else days[0..]) |day| {
        r.open.put(gpa, doorTag(n.token(), day), {}) catch return;
        for (n.people.keys()) |id| {
            if (n.isRevoked(id) or r.open.count() >= max_tags) continue;
            r.open.put(gpa, pairTag(n.pairKey(id) catch continue, me, day), {}) catch return;
        }
    }
}

pub fn answersTo(n: *Node, tag: Hash) bool {
    refresh(n);
    return n.relay.open.contains(tag);
}

fn isHome(n: *Node, address: []const u8) bool {
    for (n.relay.homes.items) |x| if (std.mem.eql(u8, x, address)) return true;
    return false;
}

/// Makes a relay one of our homes if there is room, or if it can replace one that is gone.
pub fn settle(n: *Node, address: []const u8) void {
    if (isHome(n, address)) return;
    const homes = &n.relay.homes;
    if (homes.items.len >= max_homes) {
        const old = for (homes.items, 0..) |x, i| {
            if ((n.relay.known.get(x) orelse Known{ .fails = 255 }).fails > 5) break i;
        } else return;
        gpa.free(homes.swapRemove(old));
    }
    const copy = gpa.dupe(u8, address) catch return;
    homes.append(gpa, copy) catch gpa.free(copy);
}

/// Tells a relay which tags lead to us, or takes them back.
fn announce(n: *Node, p: *Peer, open: bool) void {
    const version = if (open) n.relay.version else 0;
    if (p.told == version) return;
    const first = p.told == 0;
    p.told = version;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const out = a.alloc([]const u8, if (open) n.relay.open.count() else 0) catch return;
    if (open) for (out, n.relay.open.keys()) |*to, t| {
        to.* = a.dupe(u8, &sys.hex(t)) catch return;
    };
    Node.send(p, .{ .t = "meet", .tags = out });
    mail.ask(n, p, open);
    if (open and !first) return;
    if (open) mail.leaveLetters(n, p);
    if (open) settle(n, p.address);
    tellFriends(n);
    if (!open) return;
    n.sendWaiting(p, .mine);
    // Somebody we could not reach may be here.
    for (n.people.values()) |*x| {
        x.next_try = 0;
        x.wait_ms = 5000;
    }
}

/// People find us at every relay but the front, unless that is the only one there is.
fn announceAll(n: *Node) void {
    refresh(n);
    var front: ?*Peer = null;
    var others = false;
    for (n.peers.items) |p| if (p.network and p.link.outgoing and p.ready and p.relay) {
        if (p.hidden) others = true else front = p;
    };
    const only = if (front) |f| !others and alone(n, f) else false;
    for (n.peers.items) |p| if (p.network and p.link.outgoing and p.ready and p.relay) announce(n, p, n.direct or p.hidden or only);
}

/// What a relay's owner may want to see. No names or tags.
pub fn describe(n: *Node, a: Allocator) ![]const u8 {
    const LinkJson = struct { address: []const u8, outgoing: bool, hidden: bool, ready: bool, meets_us: bool, tags: usize };
    const KnownJson = struct { address: []const u8, works: bool, fails: u8, dialing: bool, home: bool, wait: i64 };
    var links: std.ArrayList(LinkJson) = .empty;
    for (n.peers.items) |p| if (p.network)
        try links.append(a, .{ .address = p.address, .outgoing = p.link.outgoing, .hidden = p.hidden, .ready = p.ready, .meets_us = p.told != 0, .tags = p.meets.count() });
    var known: std.ArrayList(KnownJson) = .empty;
    for (n.relay.known.keys(), n.relay.known.values()) |x, k|
        try known.append(a, .{ .address = x, .works = k.good > 0, .fails = k.fails, .dialing = k.dialing, .home = isHome(n, x), .wait = k.next_try - sys.now() });
    return std.json.Stringify.valueAlloc(a, .{ .links = links.items, .known = known.items, .tunnels = n.relay.tunnels.items.len, .routes = n.relay.routes.items.len }, .{});
}

/// How many ways to meet somebody are registered here by others.
pub fn tagCount(n: *Node) usize {
    var count: usize = 0;
    for (n.peers.items) |p| count += p.meets.count();
    return count;
}

/// Whether to give up on finding a second relay for now.
fn alone(n: *Node, front: *Peer) bool {
    const waited = sys.now() - front.since;
    var untried = false;
    for (n.relay.known.keys(), n.relay.known.values()) |address, k| if (!linked(n, address, false)) {
        if (k.good > 0 and sys.now() - k.gone > 10 * 60 * 1000) {
            // The front may be keeping it from us, so we look for ourselves.
            if (waited > 1500) check(n, address, front);
            if (waited < long_patience_ms) return false;
        }
        if (k.fails == 0) untried = true;
    };
    return !untried or waited > patience_ms;
}

fn check(n: *Node, address: []const u8, front: *Peer) void {
    const k = n.relay.known.getPtr(address).?;
    if (k.checking) return;
    const copy = gpa.dupe(u8, address) catch return;
    k.checking = true;
    (std.Thread.spawn(.{}, checkNode, .{ n, copy, front.serial, front.id() }) catch {
        k.checking = false;
        return gpa.free(copy);
    }).detach();
}

fn checkNode(n: *Node, address: []u8, front: u64, front_id: Hash) void {
    defer gpa.free(address);
    const found: ?Hash = probe(address) catch null;
    n.lock.lock();
    defer n.lock.unlock();
    const k = n.relay.known.getPtr(address) orelse return;
    k.checking = false;
    const me = n.relay.me.id();
    if (found == null or std.mem.eql(u8, &found.?, &front_id) or std.mem.eql(u8, &found.?, &me)) {
        k.gone = sys.now();
        return;
    }
    // It works, so the front should have led there by now. Try another.
    if (linked(n, address, true)) return;
    const p = bySerial(n, front) orelse return;
    if (sys.now() - p.since < 5000) return;
    if (n.relay.known.getPtr(p.address)) |f| f.shunned_until = sys.now() + 10 * 60 * 1000;
    p.link.close();
}

// ---------------------------------------------------------------- links to other nodes

/// Runs every second, with the lock held.
pub fn tick(n: *Node) void {
    announceAll(n);
    mail.tick(n);
    const now = sys.now();
    for (n.peers.items) |p| if (p.try_back) tryBack(n, p) catch {};
    // The port may have been opened in the meantime.
    if (offers(n) and n.relay.reach != .open and now - n.relay.asked_at > 5 * 60 * 1000) askWhetherOpen(n);
    for (n.relay.homes.items) |x| if (n.relay.known.getPtr(x)) |k| {
        if (k.fails <= 5) k.wanted_until = @max(k.wanted_until, now + 5000);
    };
    var front: ?*Peer = null;
    var back: ?*Peer = null;
    var links: usize = 0;
    for (n.peers.items) |p| if (p.network and p.link.outgoing) {
        if (!n.direct and !p.hidden) {
            if (front == null) front = p else p.link.close();
            continue;
        }
        const wanted = (n.relay.known.get(p.address) orelse Known{}).wanted_until >= now;
        if (p.ready and !p.relay) {
            // No use as a relay, but somebody may be there.
            if (!wanted and !inUse(n, p)) p.link.close();
            continue;
        }
        links += 1;
        if (p.hidden and p.ready) back = p;
        // Extra links go once nobody is behind them any more.
        if (links > wanted_links and !wanted and !inUse(n, p)) p.link.close();
    };
    var dialing: usize = 0;
    for (n.relay.known.values()) |k| dialing += @intFromBool(k.dialing);
    if (!n.direct and front == null) {
        while (dialing < 2) : (dialing += 1) dialNext(n, pick(n, now, .front, null, false) orelse return, null);
        return;
    }
    if (front) |f| if (!f.ready) return;
    links += dialing;
    // A computer that relays for many needs to reach more places.
    while (links < @max(most_links, n.guests / 4)) : (links += 1) {
        const i = pick(n, now, if (links < wanted_links) .any else .wanted, front, back != null) orelse return;
        const f = front orelse {
            dialNext(n, i, null);
            continue;
        };
        // Never ask the front to lead back to itself. It would see both sides.
        dialNext(n, i, if (std.mem.eql(u8, n.relay.known.keys()[i], f.address)) back else f);
    }
}

/// The node to connect to next. `around` is whether there is another way to the front.
fn pick(n: *Node, now: i64, what: enum { front, any, wanted }, front: ?*Peer, around: bool) ?usize {
    var best: ?usize = null;
    for (n.relay.known.keys(), n.relay.known.values(), 0..) |address, k, i| {
        if (k.dialing or k.next_try > now or linked(n, address, !n.direct)) continue;
        const again = if (front) |f| std.mem.eql(u8, address, f.address) else false;
        if (again and !around) continue;
        if (k.wanted_until < now and (what == .wanted or again)) continue;
        if (k.refuses and k.shunned_until > now and (what == .front or k.wanted_until < now)) continue;
        if (best) |b| {
            const other = n.relay.known.values()[b];
            // First the places where somebody may be.
            if (what == .any and (k.wanted_until < now) != (other.wanted_until < now)) {
                if (k.wanted_until >= now) best = i;
                continue;
            }
            const worse = k.hinted or k.shunned_until > now;
            if (what == .front and worse != (other.hinted or other.shunned_until > now)) {
                if (worse) continue;
            } else if (k.good <= other.good) continue;
        }
        best = i;
    }
    return best;
}

/// Connects to a known node, through `via` if there is one.
fn dialNext(n: *Node, i: usize, via: ?*Peer) void {
    const address = gpa.dupe(u8, n.relay.known.keys()[i]) catch return;
    n.relay.known.values()[i].dialing = true;
    const through: ?Through = if (via) |p| .{ .serial = p.serial, .id = p.id() } else null;
    (std.Thread.spawn(.{}, dialNode, .{ n, address, through }) catch {
        n.relay.known.values()[i].dialing = false;
        return gpa.free(address);
    }).detach();
}

const Through = struct { serial: u64, id: Hash };

fn linked(n: *Node, address: []const u8, only_hidden: bool) bool {
    for (n.peers.items) |p| if (p.network and (p.hidden or !only_hidden) and std.mem.eql(u8, p.address, address)) return true;
    return false;
}

fn inUse(n: *Node, p: *Peer) bool {
    for (n.relay.tunnels.items) |t| if (t.via == p) return true;
    return false;
}

fn hostOf(address: []const u8) []const u8 {
    return address[0..std.mem.lastIndexOfScalar(u8, address, ':').?];
}

fn dialNode(n: *Node, address: []u8, through: ?Through) void {
    defer gpa.free(address);
    const fd = if (through) |t| askVia(n, t.serial, address) catch null else net.dial(address) catch null;
    var joined = false;
    if (fd) |f| {
        const ip = gpa.dupe(u8, hostOf(address)) catch return;
        joined = n.serve(.{ .fd = f, .ip = ip, .who = .{ .network = .{ .address = address, .through = if (through) |t| t.id else null } } });
    }
    n.lock.lock();
    defer n.lock.unlock();
    const k = n.relay.known.getPtr(address) orelse return;
    if (joined) {
        k.next_try = sys.now() + 1000;
        k.wait_ms = 2000;
        k.fails = 0;
        return;
    }
    k.dialing = false;
    // It answers but is ourselves, or a node that we already reach at another address.
    if (fd != null and through == null) k.wait_ms = @max(k.wait_ms, 60_000);
    k.next_try = sys.now() + k.wait_ms;
    k.wait_ms = @min(k.wait_ms * 2, 10 * 60 * 1000);
    k.fails +|= 1;
    if (k.fails > 20 and k.good == 0) {
        const key = n.relay.known.getKey(address).?;
        _ = n.relay.known.swapRemove(address);
        gpa.free(key);
    }
}

/// A call to another node was answered, with the lock held. From here the link itself counts.
pub fn answered(n: *Node, p: *Peer) void {
    if (n.relay.known.getPtr(p.address)) |k| k.dialing = false;
}

/// A link to another node is up, with the lock held.
pub fn ready(n: *Node, p: *Peer) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // Which nodes we know could give us away.
    if (!p.hidden) Node.send(p, .{ .t = "nodes", .nodes = shareable(a, goodNodes(n, a, 50) catch return, p) catch return });
    if (!p.link.outgoing) {
        if (p.port != 0) tryBack(n, p) catch {};
        return;
    }
    if (n.relay.known.getPtr(p.address)) |k| k.refuses = !p.relay;
    if (!p.relay) {
        if (n.relay.known.getPtr(p.address)) |k| {
            k.good = 0;
            k.shunned_until = sys.now() + 10 * 60 * 1000;
        }
        for (n.relay.homes.items, 0..) |x, i| if (std.mem.eql(u8, x, p.address)) {
            gpa.free(n.relay.homes.swapRemove(i));
            break;
        };
        n.save();
        if (!n.direct and !p.hidden) p.link.close();
        return;
    }
    if (n.relay.known.getPtr(p.address)) |k| {
        k.good = sys.now();
        k.fails = 0;
        n.save();
    }
    announceAll(n);
}

fn shareable(a: Allocator, list: []const []const u8, p: *const Peer) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (list) |x| if (!isPrivate(hostOf(x)) or isPrivate(p.ip)) try out.append(a, x);
    return out.items;
}

/// Lets people we know where to find us from now on.
fn tellFriends(n: *Node) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const list = mine(n, arena.allocator()) catch return;
    if (list.len == 0) return;
    for (n.peers.items) |p| if (!p.network and p.ready) Node.send(p, .{ .t = "relays", .relays = list });
}

/// Checks whether a node that called us can be called too, so nobody has to say so.
fn tryBack(n: *Node, p: *Peer) !void {
    // Not too often, but never forgotten either.
    p.try_back = sys.now() - p.tried_back < 2000;
    if (p.try_back) return;
    p.tried_back = sys.now();
    const address = try std.fmt.allocPrint(gpa, "{s}:{d}", .{ p.ip, p.port });
    errdefer gpa.free(address);
    (try std.Thread.spawn(.{}, callBack, .{ n, address, p.id(), p.relay })).detach();
}

/// Makes sure that a node answers at this address, and returns who it is.
fn probe(address: []const u8) !Hash {
    const fd = try net.dial(address);
    // Not our usual throwaway identity, which would replace the link that is already there.
    const nobody = noise.Identity.fromSeed(sys.randomBytes(32)) catch |e| {
        net.close(fd);
        return e;
    };
    var link = blk: {
        net.hail(fd, .network, @splat(0)) catch break :blk null;
        break :blk net.Link.open(fd, &nobody, true) catch null;
    } orelse {
        net.close(fd);
        return error.NotOurs;
    };
    defer link.deinit();
    return link.session.peer;
}

fn callBack(n: *Node, address: []u8, id: Hash, relays: bool) void {
    defer gpa.free(address);
    const found: ?Hash = probe(address) catch null;
    const works = found != null and std.mem.eql(u8, &found.?, &id);
    n.lock.lock();
    defer n.lock.unlock();
    // Only they need to know, unless they relay for others.
    if (!works or !relays) {
        for (n.peers.items) |p| if (p.network and p.ready and !p.link.outgoing and std.mem.eql(u8, &p.id(), &id))
            Node.send(p, .{ .t = "public", .address = if (works) address else "" });
        return;
    }
    const fresh = !n.relay.known.contains(address);
    const k = add(n, address) catch return;
    k.good = sys.now();
    // They came to us, so they could be anybody who wants to be our only relay.
    if (fresh) k.hinted = true;
    n.save();
    for (n.peers.items) |p| if (p.network and p.ready) {
        if (std.mem.eql(u8, &p.id(), &id)) {
            Node.send(p, .{ .t = "public", .address = address });
        } else if (!isPrivate(hostOf(address)) or isPrivate(p.ip)) Node.send(p, .{ .t = "nodes", .nodes = &[_][]const u8{address} });
    };
}

// ---------------------------------------------------------------- passing traffic on

/// Handles what only other nodes send, with the lock held. Returns false if it is not that.
pub fn handle(n: *Node, p: *Peer, w: nodes.Wire) !bool {
    const is = struct {
        fn is(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
    }.is;
    // Without its owner's consent this computer does nothing for strangers.
    if (!p.link.outgoing and !offers(n)) {
        for ([_][]const u8{ "meet", "boxes", "leave", "fetch" }) |x| if (is(w.t, x)) return true;
        const ours = is(w.t, "knock") and n.direct and answersTo(n, sys.unhex(32, w.tag) catch @splat(0));
        if ((is(w.t, "knock") and !ours) or is(w.t, "via")) {
            Node.send(p, .{ .t = "shut", .id = w.id });
            return true;
        }
    }
    if (is(w.t, "nodes")) {
        if (w.nodes.len > 100) return error.TooLong;
        for (w.nodes) |x| {
            const parts = try net.splitAddress(x);
            if (!isPrivate(parts.host) or isPrivate(p.ip)) (add(n, x) catch continue).hinted = false;
        }
    } else if (is(w.t, "port")) {
        if (p.link.outgoing) return true;
        p.port = w.port;
        p.relay = w.relay;
        if (p.port != 0) try tryBack(n, p);
    } else if (is(w.t, "public")) {
        if (!p.link.outgoing or p.hidden) return true;
        if (w.address.len == 0) {
            if (n.relay.reach != .unknown) return true;
            n.relay.reach = .closed;
            n.emitState();
            return true;
        }
        const parts = try net.splitAddress(w.address);
        // Being reachable on our own network says nothing about the internet.
        if (parts.port != n.port or (isPrivate(parts.host) and !options.testing)) return true;
        n.relay.reach = .open;
        if (is(n.relay.public, w.address)) {
            n.emitState();
            return true;
        }
        gpa.free(n.relay.public);
        n.relay.public = try gpa.dupe(u8, w.address);
        tellFriends(n);
        n.emitState();
    } else if (is(w.t, "meet")) {
        if (w.tags.len > max_tags) return error.TooLong;
        p.meets.clearRetainingCapacity();
        for (w.tags) |t| try p.meets.put(gpa, try sys.unhex(32, t), {});
    } else if (is(w.t, "knock")) {
        if (p.link.outgoing or w.id >= from_relay or taken(n, p, w.id)) return error.BadId;
        const tag = try sys.unhex(32, w.tag);
        // They may be looking for ourselves. If we hide, we do not say so.
        if (n.direct and n.relay.tunnels.items.len < max_tunnels and answersTo(n, tag)) {
            try welcome(n, p, w.id);
            return true;
        }
        var count: usize = 0;
        for (n.relay.routes.items) |r| count += @intFromBool(r.a == p or r.b == p);
        const there = for (n.peers.items) |x| {
            if (x != p and x.network and x.meets.contains(tag)) break x;
        } else null;
        if (there == null or count >= max_routes_each or n.relay.routes.items.len >= max_routes) {
            Node.send(p, .{ .t = "shut", .id = w.id });
            return true;
        }
        const id = newId(n) | from_relay;
        try n.relay.routes.append(gpa, .{ .a = p, .a_id = w.id, .b = there.?, .b_id = id });
        Node.send(there.?, .{ .t = "open", .id = id, .tag = w.tag });
    } else if (is(w.t, "via")) {
        if (p.link.outgoing or w.id >= from_relay or taken(n, p, w.id)) return error.BadId;
        const parts = try net.splitAddress(w.address);
        var count: usize = 0;
        for (n.relay.tunnels.items) |t| count += @intFromBool(t.via == p);
        if (count >= max_exits_each or n.relay.tunnels.items.len >= max_routes or (isPrivate(parts.host) and !isPrivate(p.ip))) {
            Node.send(p, .{ .t = "shut", .id = w.id });
            return true;
        }
        const address = try gpa.dupe(u8, w.address);
        errdefer gpa.free(address);
        const t = try gpa.create(Tunnel);
        errdefer gpa.destroy(t);
        t.* = .{ .via = p, .id = w.id, .fd = net.none, .held = .empty };
        try n.relay.tunnels.append(gpa, t);
        errdefer _ = n.relay.tunnels.pop();
        (try std.Thread.spawn(.{}, exit, .{ n, t, address })).detach();
    } else if (is(w.t, "open")) {
        if (!p.link.outgoing or w.id < from_relay or taken(n, p, w.id)) return error.BadId;
        if (!answersTo(n, try sys.unhex(32, w.tag)) or n.relay.tunnels.items.len >= max_tunnels) {
            Node.send(p, .{ .t = "shut", .id = w.id });
            return true;
        }
        try welcome(n, p, w.id);
    } else if (is(w.t, "shut")) {
        if (findTunnel(n, p, w.id)) |t| cut(t) else dropRoute(n, p, w.id);
    } else return mail.handle(n, p, w);
    return true;
}

/// Lets somebody in who calls through `p`.
fn welcome(n: *Node, p: *Peer, id: u32) !void {
    const fd = try makeTunnel(n, p, id);
    errdefer net.close(fd);
    const ip = try gpa.dupe(u8, "");
    errdefer gpa.free(ip);
    (try std.Thread.spawn(.{}, serveTunnel, .{ n, fd, ip })).detach();
}

fn serveTunnel(n: *Node, fd: net.Socket, ip: []const u8) void {
    _ = n.serve(.{ .fd = fd, .ip = ip, .who = .relayed });
}

fn newId(n: *Node) u32 {
    n.relay.next_id = (n.relay.next_id % (from_relay - 1)) + 1;
    return n.relay.next_id;
}

fn taken(n: *Node, p: *Peer, id: u32) bool {
    return findRoute(n, p, id) != null or findTunnel(n, p, id) != null;
}

fn findRoute(n: *Node, p: *Peer, id: u32) ?usize {
    for (n.relay.routes.items, 0..) |r, i| if ((r.a == p and r.a_id == id) or (r.b == p and r.b_id == id)) return i;
    return null;
}

fn otherEnd(r: Route, p: *Peer, id: u32) struct { peer: *Peer, id: u32 } {
    return if (r.a == p and r.a_id == id) .{ .peer = r.b, .id = r.b_id } else .{ .peer = r.a, .id = r.a_id };
}

fn dropRoute(n: *Node, p: *Peer, id: u32) void {
    const i = findRoute(n, p, id) orelse return;
    const other = otherEnd(n.relay.routes.swapRemove(i), p, id);
    Node.send(other.peer, .{ .t = "shut", .id = other.id });
}

fn findTunnel(n: *Node, p: *Peer, id: u32) ?*Tunnel {
    for (n.relay.tunnels.items) |t| if (t.via == p and t.id == id) return t;
    return null;
}

fn cut(t: *Tunnel) void {
    t.via = null;
    if (t.fd != net.none) net.cut(t.fd);
}

/// Passes a piece of somebody's traffic on. Runs without the lock, because it waits for
/// slow receivers, which in turn slows the sender down.
pub fn data(n: *Node, p: *Peer, frame: []u8) !void {
    if (!p.network or frame.len <= head or frame.len > head + piece) return error.TooLong;
    const id = std.mem.readInt(u32, frame[1..head], .little);
    var waited: u32 = 0;
    const t = while (true) : (waited += 5) {
        {
            n.lock.lock();
            defer n.lock.unlock();
            if (findTunnel(n, p, id)) |t| {
                if (t.held) |*h| {
                    // Only a handshake fits before the other side has answered.
                    if (h.items.len + frame.len > piece) return cut(t);
                    return h.appendSlice(gpa, frame[head..]);
                }
                if (t.fd == net.none) return;
                t.busy += 1;
                break t;
            }
            const i = findRoute(n, p, id) orelse return;
            const other = otherEnd(n.relay.routes.items[i], p, id);
            if (options.testing) spy(frame[head..]);
            if (other.peer.link.backlog() < max_backlog) return sendData(other.peer, other.id, frame);
            if (waited > 20_000) {
                Node.send(p, .{ .t = "shut", .id = id });
                return dropRoute(n, p, id);
            }
        }
        sys.sleepMs(5);
    };
    const sent = net.sendAll(t.fd, frame[head..]);
    n.lock.lock();
    defer n.lock.unlock();
    t.busy -= 1;
    sent catch {
        net.cut(t.fd);
    };
}

/// Returns a socket that leads through the relay to whoever is at the other end.
/// Writes down what a relay gets to see, for a test that looks for things it should not.
fn spy(bytes: []const u8) void {
    const path = sys.env("QUIKK_SPY") orelse return;
    sys.appendFile(path, bytes) catch {};
}

/// How many others use this computer at the moment.
pub fn guests(n: *Node) usize {
    var count: usize = 0;
    for (n.peers.items) |p| count += @intFromBool(p.network and p.ready and !p.link.outgoing);
    return count;
}

fn makeTunnel(n: *Node, via: *Peer, id: u32) !net.Socket {
    const fds = try net.pair();
    errdefer for (fds) |fd| {
        net.close(fd);
    };
    const t = try gpa.create(Tunnel);
    errdefer gpa.destroy(t);
    t.* = .{ .via = via, .id = id, .fd = fds[0] };
    try n.relay.tunnels.append(gpa, t);
    errdefer _ = n.relay.tunnels.pop();
    (try std.Thread.spawn(.{}, pump, .{ n, t })).detach();
    return fds[1];
}

fn sendData(p: *Peer, id: u32, frame: []u8) void {
    frame[0] = data_mark;
    std.mem.writeInt(u32, frame[1..head], id, .little);
    p.link.send(frame);
}

/// Connects to another node for somebody who does not want it to see their address. Only
/// ever to a node, so that nobody can use this one to get at anything else.
fn exit(n: *Node, t: *Tunnel, address: []u8) void {
    defer gpa.free(address);
    const fd: net.Socket = blk: {
        n.lock.lock();
        const seen = if (n.relay.known.get(address)) |k| k.good else 0;
        n.lock.unlock();
        if (sys.now() - seen > 10 * 60 * 1000) {
            _ = probe(address) catch break :blk net.none;
            n.lock.lock();
            defer n.lock.unlock();
            if (add(n, address)) |k| k.good = sys.now() else |_| {}
        }
        break :blk net.dial(address) catch net.none;
    };
    if (fd != net.none) net.carry(fd);
    n.lock.lock();
    t.fd = fd;
    while (fd != net.none and t.held.?.items.len > 0) {
        var part = t.held.?;
        t.held = .empty;
        n.lock.unlock();
        net.sendAll(fd, part.items) catch {};
        part.deinit(gpa);
        n.lock.lock();
    }
    t.held.?.deinit(gpa);
    t.held = null;
    const go = fd != net.none and t.via != null;
    n.lock.unlock();
    if (!go and fd != net.none) net.cut(fd);
    pump(n, t);
}

fn pump(n: *Node, t: *Tunnel) void {
    var buf: [head + piece]u8 = undefined;
    reading: while (t.fd != net.none) {
        const got = net.receive(t.fd, buf[head..][0..piece]);
        if (got <= 0) break;
        while (true) {
            {
                n.lock.lock();
                defer n.lock.unlock();
                const via = t.via orelse break :reading;
                if (via.link.backlog() < max_backlog) {
                    sendData(via, t.id, buf[0 .. head + @as(usize, @intCast(got))]);
                    break;
                }
            }
            sys.sleepMs(5);
        }
    }
    if (t.fd != net.none) net.cut(t.fd);
    n.lock.lock();
    if (t.via) |via| Node.send(via, .{ .t = "shut", .id = t.id });
    for (n.relay.tunnels.items, 0..) |x, i| if (x == t) {
        _ = n.relay.tunnels.swapRemove(i);
        break;
    };
    while (t.busy > 0) {
        n.lock.unlock();
        sys.sleepMs(1);
        n.lock.lock();
    }
    n.lock.unlock();
    if (t.fd != net.none) net.close(t.fd);
    gpa.destroy(t);
}

/// Tries to reach somebody through each relay we are linked to. Blocks for as long as the
/// connection lasts and returns whether there was one.
pub fn reach(n: *Node, id: Hash) bool {
    var via: [most_links]u64 = undefined;
    var count: usize = 0;
    {
        n.lock.lock();
        defer n.lock.unlock();
        for (n.peers.items) |p| if (p.told != 0 and count < via.len) {
            via[count] = p.serial;
            count += 1;
        };
    }
    for (via[0..count]) |one| {
        const fd = knock(n, one, id) catch continue;
        const ip = gpa.dupe(u8, "") catch return false;
        if (n.serve(.{ .fd = fd, .ip = ip, .who = .{ .person = .{ .id = id, .tag = null } } })) return true;
    }
    return false;
}

fn bySerial(n: *Node, serial: u64) ?*Peer {
    for (n.peers.items) |p| if (p.serial == serial) return p;
    return null;
}

/// Asks a relay to connect us to another node.
fn askVia(n: *Node, serial: u64, address: []const u8) !net.Socket {
    n.lock.lock();
    defer n.lock.unlock();
    if (n.relay.tunnels.items.len >= max_tunnels) return error.Busy;
    const p = bySerial(n, serial) orelse return error.Gone;
    const number = newId(n);
    Node.send(p, .{ .t = "via", .id = number, .address = address });
    return makeTunnel(n, p, number);
}

fn knock(n: *Node, serial: u64, id: Hash) !net.Socket {
    n.lock.lock();
    defer n.lock.unlock();
    if (n.connected(id)) return error.AlreadyThere;
    if (n.relay.tunnels.items.len >= max_tunnels) return error.Busy;
    const p = bySerial(n, serial) orelse return error.Gone;
    const tag = try callTag(n, id);
    const number = newId(n);
    Node.send(p, .{ .t = "knock", .id = number, .tag = &sys.hex(tag) });
    return makeTunnel(n, p, number);
}

/// A link is gone, and with it everything that went through it.
pub fn left(n: *Node, p: *Peer) void {
    var i: usize = 0;
    while (i < n.relay.routes.items.len) {
        const r = n.relay.routes.items[i];
        if (r.a != p and r.b != p) {
            i += 1;
            continue;
        }
        _ = n.relay.routes.swapRemove(i);
        if (r.a != p) Node.send(r.a, .{ .t = "shut", .id = r.a_id });
        if (r.b != p) Node.send(r.b, .{ .t = "shut", .id = r.b_id });
    }
    for (n.relay.tunnels.items) |t| if (t.via == p) cut(t);
}

test "private addresses" {
    for ([_][]const u8{ "10.0.0.1", "127.0.0.1", "192.168.1.9", "172.20.0.1", "100.100.1.1", "localhost" }) |x| try std.testing.expect(isPrivate(x));
    for ([_][]const u8{ "8.8.8.8", "172.32.0.1", "100.128.0.1", "relay.example.org", "10.example.org", "1.2.3.4.5" }) |x| try std.testing.expect(!isPrivate(x));
}

test "a tag fits one direction, one day and one pair" {
    const t = pairTag(@splat(1), @splat(2), 5);
    try std.testing.expectEqual(t, pairTag(@splat(1), @splat(2), 5));
    for ([_]Hash{ pairTag(@splat(1), @splat(3), 5), pairTag(@splat(1), @splat(2), 6), pairTag(@splat(9), @splat(2), 5) }) |x|
        try std.testing.expect(!std.mem.eql(u8, &t, &x));
}
