//! One person's node: their keys, their conversations, and the links to everybody they talk to. The app and the command line both drive it with `call`.
const std = @import("std");
const sys = @import("sys.zig");
const net = @import("net.zig");
const noise = @import("noise.zig");
const names = @import("names.zig");
const disk = @import("disk.zig");
const keys = @import("keys.zig");
const relay = @import("relay.zig");
const mail = @import("mail.zig");
const update = @import("update.zig");
const rules = @import("rules.zig");
const Chain = @import("chain.zig").Chain;
const screen = @import("screen.zig");
const files = @import("files.zig");
const Ed25519 = std.crypto.sign.Ed25519;
const X25519 = std.crypto.dh.X25519;
const Blake3 = std.crypto.hash.Blake3;
const gpa = sys.gpa;
const Hash = [32]u8;
const Allocator = std.mem.Allocator;

pub const default_port = 47110;
const protocol = 5;
const max_body = 16 << 10;
/// Links to people. Relaying for others comes on top.
const max_links = 128;
/// People being called at the same moment.
const max_calls = 16;
const max_people = 5000;
const max_future_ms = 10 * 60 * 1000;
const code_prefix = "quikk:";

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn toJson(a: Allocator, v: anytype) ![]u8 {
    return std.json.Stringify.valueAlloc(a, v, .{});
}

// ---------------------------------------------------------------- signed messages

/// Anything said in a conversation. `body` is JSON that only the interface understands.
pub const Event = struct {
    id: Hash,
    space: Hash,
    author: Hash,
    at: i64,
    body: []const u8,
    sig: [64]u8,

    pub const Json = struct { id: []const u8, space: []const u8, author: []const u8, at: i64, body: []const u8, sig: []const u8 };

    fn computeId(space: Hash, author: Hash, at: i64, body: []const u8) Hash {
        var h = Blake3.init(.{});
        h.update("quikk/event/v1");
        h.update(&space);
        h.update(&author);
        h.update(std.mem.asBytes(&std.mem.nativeToLittle(i64, at)));
        h.update(body);
        var out: Hash = undefined;
        h.final(&out);
        return out;
    }

    pub fn create(me: *const noise.Identity, space: Hash, at: i64, body: []const u8) !Event {
        const id = computeId(space, me.id(), at, body);
        return .{ .id = id, .space = space, .author = me.id(), .at = at, .body = body, .sig = (try me.sign.sign(&id, null)).toBytes() };
    }

    pub fn rebuild(space: Hash, author: Hash, at: i64, body: []const u8, sig: [64]u8) Event {
        return .{ .id = computeId(space, author, at, body), .space = space, .author = author, .at = at, .body = body, .sig = sig };
    }

    pub fn check(e: Event) !void {
        if (!eql(&e.id, &computeId(e.space, e.author, e.at, e.body))) return error.WrongId;
        try Ed25519.Signature.fromBytes(e.sig).verifyStrict(&e.id, try .fromBytes(e.author));
    }

    pub fn json(e: Event, a: Allocator) !Json {
        return .{
            .id = try a.dupe(u8, &sys.hex(e.id)),
            .space = try a.dupe(u8, &sys.hex(e.space)),
            .author = try a.dupe(u8, &sys.hex(e.author)),
            .at = e.at,
            .body = e.body,
            .sig = try a.dupe(u8, &sys.hex(e.sig)),
        };
    }

    /// `body` still points into `j`.
    fn fromJson(j: Json) !Event {
        return .{
            .id = try sys.unhex(32, j.id),
            .space = try sys.unhex(32, j.space),
            .author = try sys.unhex(32, j.author),
            .at = j.at,
            .body = j.body,
            .sig = try sys.unhex(64, j.sig),
        };
    }
};

fn unhexAlloc(a: Allocator, text: []const u8) ![]u8 {
    if (text.len % 2 != 0 or text.len > 8192) return error.BadHex;
    const out = try a.alloc(u8, text.len / 2);
    _ = try std.fmt.hexToBytes(out, text);
    return out;
}

// ---------------------------------------------------------------- invites

/// What a pasted code contains. A server code includes the server's key, so whoever holds
/// the code can join.
pub const Invite = struct {
    id: Hash,
    token: [16]u8,
    space: ?struct { key: Hash, name: []const u8, access: ?Hash = null } = null,
    /// Where the inviter may be reached directly, separated by commas.
    addresses: []const u8,
    /// Relays that lead to them otherwise.
    relays: []const u8 = "",
    /// Opens what is left at relays: of the server, or for whoever gave out the code.
    day: u32,
    chain: Hash,
    chain_name: [16]u8,

    pub fn encode(i: Invite, a: Allocator) ![]u8 {
        var raw: std.ArrayList(u8) = .empty;
        try raw.append(a, 2);
        try raw.append(a, if (i.space) |s| if (s.access != null) 3 else 1 else 0);
        try raw.appendSlice(a, &i.id);
        try raw.appendSlice(a, &i.token);
        try raw.appendSlice(a, std.mem.asBytes(&std.mem.nativeToLittle(u32, i.day)));
        try raw.appendSlice(a, &i.chain);
        try raw.appendSlice(a, &i.chain_name);
        if (i.space) |s| {
            try raw.appendSlice(a, &s.key);
            try raw.append(a, @intCast(s.name.len));
            try raw.appendSlice(a, s.name);
            if (s.access) |x| try raw.appendSlice(a, &x);
        }
        try raw.appendSlice(a, i.addresses);
        if (i.relays.len > 0) try raw.print(a, "|{s}", .{i.relays});
        const enc = std.base64.url_safe_no_pad.Encoder;
        const out = try a.alloc(u8, code_prefix.len + enc.calcSize(raw.items.len));
        @memcpy(out[0..code_prefix.len], code_prefix);
        _ = enc.encode(out[code_prefix.len..], raw.items);
        return out;
    }

    pub fn decode(a: Allocator, text: []const u8) !Invite {
        const code = std.mem.trim(u8, text, " \t\r\n");
        if (!std.mem.startsWith(u8, code, code_prefix) or code.len > 4096) return error.BadCode;
        const dec = std.base64.url_safe_no_pad.Decoder;
        const raw = try a.alloc(u8, dec.calcSizeForSlice(code[code_prefix.len..]) catch return error.BadCode);
        dec.decode(raw, code[code_prefix.len..]) catch return error.BadCode;
        if (raw.len < 102 or raw[0] != 2 or raw[1] == 2 or raw[1] > 3) return error.BadCode;
        var out: Invite = .{ .id = raw[2..34].*, .token = raw[34..50].*, .day = std.mem.readInt(u32, raw[50..54], .little), .chain = raw[54..86].*, .chain_name = raw[86..102].*, .addresses = raw[102..] };
        if (raw[1] != 0) {
            if (raw.len < 135 or raw.len < 135 + @as(usize, raw[134])) return error.BadCode;
            const end = 135 + @as(usize, raw[134]);
            out.space = .{ .key = raw[102..134].*, .name = raw[135..end] };
            if (!std.unicode.utf8ValidateSlice(raw[135..end])) return error.BadCode;
            out.addresses = raw[end..];
            if (raw[1] == 3) {
                if (raw.len < end + 32) return error.BadCode;
                out.space.?.access = raw[end..][0..32].*;
                out.addresses = raw[end + 32 ..];
            }
        }
        if (std.mem.indexOfScalar(u8, out.addresses, '|')) |cut| {
            out.relays = out.addresses[cut + 1 ..];
            out.addresses = out.addresses[0..cut];
        }
        for ([_][]const u8{ out.addresses, out.relays }) |list| {
            var it = std.mem.tokenizeScalar(u8, list, ',');
            while (it.next()) |one| _ = net.splitAddress(one) catch return error.BadCode;
        }
        return out;
    }
};

// ---------------------------------------------------------------- node

pub const Space = struct {
    id: Hash,
    key: Hash,
    name: []const u8,
    /// Set for a direct conversation.
    peer: ?Hash = null,
    /// The key in use when we got our invite code, if it was no longer the first.
    given: ?Hash = null,
    rules: rules.Rules = .{},
    /// What opens and seals its mail. See mail.zig.
    chains: std.ArrayList(Chain) = .empty,
};

const Person = struct {
    contact: bool = false,
    addresses: std.ArrayList([]const u8) = .empty,
    /// Relays they were last linked to.
    relays: std.ArrayList([]const u8) = .empty,
    /// Sent when connecting, to show we were invited.
    token: ?[16]u8 = null,
    /// From their invite code: reaches them even though they do not know us yet.
    door: ?[16]u8 = null,
    /// Also from that code, to write them a first letter.
    intro: ?Chain = null,
    /// Known only to the two of us. Worked out once, because it takes a moment.
    pair: ?Hash = null,
    next_try: i64 = 0,
    wait_ms: i64 = 5000,
    dialing: bool = false,
};

/// A voice channel somebody is in.
pub const Room = struct {
    space: Hash,
    id: [40]u8 = @splat(0),
    len: u8,

    pub fn init(space: Hash, id: []const u8) !Room {
        if (id.len == 0 or id.len > 40) return error.BadChannel;
        var r: Room = .{ .space = space, .len = @intCast(id.len) };
        @memcpy(r.id[0..id.len], id);
        return r;
    }
    pub fn channel(r: *const Room) []const u8 {
        return r.id[0..r.len];
    }
    pub fn eql(a: Room, b: Room) bool {
        return std.meta.eql(a, b);
    }
};

/// A conversation somebody is writing in. Direct ones have no channel.
pub const Typing = struct {
    space: Hash,
    id: [40]u8 = @splat(0),
    len: u8 = 0,
    at: i64 = 0,

    /// It has to be said again before this many milliseconds are over.
    pub const lasts = 6000;
    pub fn channel(t: *const Typing) []const u8 {
        return t.id[0..t.len];
    }
};

/// First byte of a piece of sound, followed by its size. See `relay.data_mark`.
const sound_mark = 2;
/// What the computer of somebody plays while they show their screen.
const screen_sound_mark = 5;
pub const Heard = enum { voice, screen };
pub const Hear = *const fn (from: Hash, what: Heard, sound: []const u8) void;
pub const max_sound = 1500;
/// Sound is filled up to a multiple of this, because its size hints at what is being said.
const sound_step = 160;
/// Late sound is worse than none.
const max_sound_backlog = 12 << 10;

pub const Peer = struct {
    link: net.Link,
    ip: []const u8,
    /// Tells links apart. The same node can be at the end of two.
    serial: u64 = 0,
    since: i64 = 0,
    /// Another node, whoever that is, rather than a person we know.
    network: bool = false,
    /// We reach that node through another, so it does not see our address.
    hidden: bool = false,
    through: Hash = @splat(0),
    /// Where we called that node.
    address: []const u8 = "",
    /// Tags that lead to whoever is at the other end.
    meets: std.AutoHashMapUnmanaged(Hash, void) = .empty,
    /// The version of our own tags that they have. Zero if people cannot meet us there.
    told: u32 = 0,
    /// Relays the person said they can be found at.
    relays: std.ArrayList([]const u8) = .empty,
    tags: std.ArrayList(Hash) = .empty,
    shared: std.ArrayList(Hash) = .empty,
    status: []const u8 = "online",
    port: u16 = 0,
    ready: bool = false,
    voice: ?Room = null,
    /// Their screen and camera, and ours. See screen.zig.
    views: [2]screen.View = @splat(.{}),
    /// They want the sound of our computer with our screen.
    hears: bool = false,
    /// They can't be heard, or hear nobody.
    muted: bool = false,
    deafened: bool = false,
    /// They know that empty sound is silence. Versions before 0.3.1 do not.
    steady: bool = false,
    /// Where they are writing something, and since when.
    typing: ?Typing = null,
    /// Boxes they want to hear about.
    boxes: std.AutoHashMapUnmanaged(Hash, void) = .empty,
    /// What we asked them to watch.
    asked: Hash = @splat(0),
    /// Mail to fetch from them, and how much is on its way.
    wanted: std.ArrayList(struct { tag: Hash, item: Hash }) = .empty,
    awaiting: usize = 0,
    /// How much they left here.
    left: u64 = 0,
    /// Whether the node at the other end relays for others.
    relay: bool = false,
    tried_back: i64 = 0,
    try_back: bool = false,

    pub fn id(p: *const Peer) Hash {
        return p.link.session.peer;
    }
    pub fn shares(p: *const Peer, space: Hash) bool {
        for (p.shared.items) |s| if (eql(&s, &space)) return true;
        return false;
    }
};

pub const Wire = struct {
    t: []const u8,
    v: u32 = 0,
    port: u16 = 0,
    status: []const u8 = "",
    token: []const u8 = "",
    tags: []const []const u8 = &.{},
    space: []const u8 = "",
    ids: []const []const u8 = &.{},
    events: []const Event.Json = &.{},
    more: bool = false,
    people: []const PersonAddress = &.{},
    relays: []const []const u8 = &.{},
    nodes: []const []const u8 = &.{},
    address: []const u8 = "",
    id: u32 = 0,
    at: i64 = 0,
    tag: []const u8 = "",
    item: []const u8 = "",
    data: []const u8 = "",
    /// Where the sender can be called directly, if they allow that.
    addresses: []const []const u8 = &.{},
    /// From somebody who wants earlier addresses of theirs forgotten.
    hidden: bool = false,
    relay: bool = false,
    /// Whether the sender shows their screen, or wants to see ours.
    screen: bool = false,
    /// The same for a camera, and for the sound that goes with a screen.
    camera: bool = false,
    sound: bool = false,
    /// Whether empty sound is understood, see `Node.speak`.
    steady: bool = false,
    muted: bool = false,
    deafened: bool = false,
};

const PersonAddress = struct { id: []const u8, addresses: []const []const u8, relays: []const []const u8 = &.{} };

const Args = struct {
    space: []const u8 = "",
    body: []const u8 = "",
    code: []const u8 = "",
    value: []const u8 = "",
    id: []const u8 = "",
    name: []const u8 = "",
    wipe: bool = false,
};

const ChainJson = struct {
    name: []const u8,
    day: u32,
    key: []const u8,
    made: i64 = 0,
    mine: bool = false,
    posted: bool = false,

    fn from(a: Allocator, c: Chain) !ChainJson {
        return .{ .name = try a.dupe(u8, &sys.hex(c.name)), .day = c.day, .key = try a.dupe(u8, &sys.hex(c.key)), .made = c.made, .mine = c.mine, .posted = c.posted };
    }
    fn all(a: Allocator, list: []const Chain) ![]const ChainJson {
        const out = try a.alloc(ChainJson, list.len);
        for (out, list) |*to, c| to.* = try from(a, c);
        return out;
    }
    fn chain(j: ChainJson) !Chain {
        return .{ .name = try sys.unhex(16, j.name), .day = j.day, .key = try sys.unhex(32, j.key), .made = j.made, .mine = j.mine, .posted = j.posted };
    }
};

const Saved = struct {
    /// For letters from people with our code.
    codes: ?ChainJson = null,
    spaces: []const struct { key: []const u8, name: []const u8, given: []const u8 = "", chains: []const ChainJson = &.{} } = &.{},
    people: []const struct { id: []const u8, contact: bool, addresses: []const []const u8, relays: []const []const u8 = &.{}, token: []const u8 = "", door: []const u8 = "", intro: ?ChainJson = null, chains: []const ChainJson = &.{} } = &.{},
    nodes: []const []const u8 = &.{},
    address: []const u8 = "",
    status: []const u8 = "online",
    prefs: []const u8 = "",
    direct: ?bool = null,
    relay: ?bool = null,
    homes: []const []const u8 = &.{},
    letters: []const struct { to: []const u8, tag: []const u8, id: []const u8, data: []const u8, at: i64 } = &.{},
};

pub const Options = struct {
    dir: []const u8,
    /// The key of whoever uses this. Without one it is looked for in the folder, or made.
    seed: ?Hash = null,
    /// Null to only call others and never be called.
    port: ?u16 = default_port,
    /// How many strangers may use this node as their relay at a time.
    guests: usize = 64,
    /// Whether to connect to people directly, which shows them our address, unless they
    /// have chosen before.
    direct: bool = false,
    /// Whether to relay for strangers. Null leaves it to the person.
    relay: ?bool = null,
    /// How many bytes of other people's waiting messages to keep.
    mail_limit: u64 = 128 << 20,
    /// Run as nothing but a relay, for nobody in particular.
    only_relay: bool = false,
    /// Receives what others say in the voice channel we are in. Called from any thread.
    hear: ?Hear = null,
    /// Receives pictures of the screen we watch. Called from any thread.
    see: ?screen.See = null,
    /// Receives a JSON text for every change. Called from any thread; must not block.
    emit: *const fn (json: []const u8) void,
};

pub const Node = struct {
    lock: sys.Mutex = .{},
    dir: []const u8,
    emitFn: *const fn (json: []const u8) void,
    hearFn: ?Hear = null,
    voice: ?Room = null,
    seeFn: ?screen.See = null,
    files: files.State = .{},
    muted: bool = false,
    deafened: bool = false,
    /// Whether we show our screen and our camera, whose screen we want to see, and whether we
    /// want to see cameras.
    sharing: [2]bool = @splat(false),
    watched: ?Hash = null,
    cameras: bool = false,
    seed: Hash,
    /// Opens the files we keep.
    disk_key: Hash,
    me: noise.Identity,
    port: u16 = 0,
    listener: net.Socket = net.none,
    guests: usize = 0,
    calls: usize = 0,
    relay: relay.State = undefined,
    mail: mail.State = .{},
    /// What strangers with our code write their first letter with.
    codes: Chain,
    direct: bool = false,
    only_relay: bool = false,
    mail_limit: u64 = 128 << 20,
    serials: u64 = 0,

    /// Keys whose owners gave them up, with the proof.
    retired: std.AutoArrayHashMapUnmanaged(Hash, [64]u8) = .empty,

    spaces: std.ArrayList(Space) = .empty,
    people: std.AutoArrayHashMapUnmanaged(Hash, Person) = .empty,
    events: std.ArrayList(Event) = .empty,
    seen: std.AutoHashMapUnmanaged(Hash, void) = .empty,
    peers: std.ArrayList(*Peer) = .empty,

    address: []const u8 = "",
    status: []const u8 = "online",
    prefs: []const u8 = "",
    loaded: bool = false,

    pub fn start(o: Options) !*Node {
        try keys.claim(o.dir);
        const seed: Hash = o.seed orelse switch (try keys.find(o.dir, null)) {
            .key => |x| x,
            .locked => return error.Locked,
            .nobody => blk: {
                const fresh = sys.randomBytes(32);
                _ = try keys.keep(o.dir, null, fresh);
                break :blk fresh;
            },
        };
        const n = try gpa.create(Node);
        n.* = .{
            .dir = try gpa.dupe(u8, o.dir),
            .emitFn = o.emit,
            .hearFn = o.hear,
            .seeFn = o.see,
            .seed = seed,
            .disk_key = disk.keyFor(seed),
            .me = try .fromSeed(seed),
            .codes = .new(sys.now()),
        };
        n.guests = o.guests;
        only = n;
        update.spread = spreadNews;
        n.direct = o.direct;
        try relay.init(n);
        n.only_relay = o.only_relay;
        n.mail_limit = o.mail_limit;
        try n.load();
        if (o.relay) |x| n.relay.offer = x;
        if (o.port) |port| {
            const l = net.listen(port) catch |e| if (o.only_relay) return e else try net.listen(0);
            n.listener = l.fd;
            n.port = l.port;
            try mail.start(n);
            (try std.Thread.spawn(.{}, acceptLoop, .{n})).detach();
        }
        (try std.Thread.spawn(.{}, tickLoop, .{n})).detach();
        return n;
    }

    // ------------------------------------------------------------ disk

    fn path(n: *Node, a: Allocator, name: []const u8) ![]u8 {
        return std.fmt.allocPrint(a, "{s}/{s}", .{ n.dir, name });
    }

    fn load(n: *Node) !void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var fresh_codes = true;
        if (try n.takeState(a)) |text| {
            const s = try std.json.parseFromSliceLeaky(Saved, a, text, .{ .ignore_unknown_fields = true });
            for (s.spaces) |x| {
                const id = try n.addSpace(try sys.unhex(32, x.key), x.name, null);
                if (x.given.len > 0) n.findSpace(id).?.given = try sys.unhex(32, x.given);
                for (x.chains) |c| try n.findSpace(id).?.chains.append(gpa, try c.chain());
            }
            for (s.people) |x| {
                const p = try n.person(try sys.unhex(32, x.id));
                for (x.addresses) |addr| try addAddress(p, addr);
                try setRelays(&p.relays, x.relays);
                if (x.door.len > 0) p.door = try sys.unhex(16, x.door);
                if (x.token.len > 0) p.token = try sys.unhex(16, x.token);
                if (x.intro) |c| p.intro = try c.chain();
                if (x.contact) {
                    const s_ = try n.befriend(try sys.unhex(32, x.id));
                    for (x.chains) |c| try s_.chains.append(gpa, try c.chain());
                }
            }
            for (s.nodes, 0..) |x, i| (relay.add(n, x) catch continue).good = @intCast(s.nodes.len - i);
            if (s.codes) |c| n.codes = try c.chain();
            fresh_codes = s.codes == null;
            n.address = try gpa.dupe(u8, s.address);
            n.status = try gpa.dupe(u8, s.status);
            n.prefs = try gpa.dupe(u8, s.prefs);
            n.direct = s.direct orelse n.direct;
            n.relay.offer = s.relay;
            for (s.homes) |x| {
                _ = relay.add(n, x) catch continue;
                relay.settle(n, x);
            }
            for (s.letters) |x| try n.mail.letters.append(gpa, .{ .to = try sys.unhex(32, x.to), .tag = try sys.unhex(32, x.tag), .id = try sys.unhex(32, x.id), .data = try unhexAlloc(gpa, x.data), .at = x.at });
        }
        for (try n.takeLines(a, "events.jsonl", "events.sealed", "event")) |line| {
            // A crash can cut the last line short; peers will send it again.
            const j = std.json.parseFromSliceLeaky(Event.Json, a, line, .{}) catch continue;
            const e = Event.fromJson(j) catch continue;
            e.check() catch continue;
            try n.remember(e);
        }
        for (n.spaces.items) |*s| try rules.work(n, s);
        n.loaded = true;
        for (try n.takeLines(a, "retired.txt", "retired.sealed", "retired")) |line| {
            if (line.len != 193) continue;
            const id = sys.unhex(32, line[0..64]) catch continue;
            const proof = sys.unhex(64, line[65..]) catch continue;
            names.checkRetired(id, proof) catch continue;
            try n.retired.put(gpa, id, proof);
        }
        // Codes we give out must still work after a restart.
        if (fresh_codes) try n.trySave();
        mail.forget(n, sys.now());
    }

    /// Reads our settings, friends and servers. Versions before 0.1 kept them in plain sight;
    /// those are encrypted, and go once the new file is safe.
    fn takeState(n: *Node, a: Allocator) !?[]const u8 {
        const path_ = try n.path(a, "state.sealed");
        const old_path = try n.path(a, "state.json");
        const sealed = try disk.read(a, path_, n.disk_key, "state");
        if (keys.foreign(n.dir, n.seed)) return sealed;
        const old = try sys.readFile(old_path) orelse return sealed;
        defer gpa.free(old);
        // Another one that we did not make this file from is not ours to remove.
        if (sealed) |x| if (!std.mem.eql(u8, x, old)) return sealed;
        if (sealed == null) try disk.write(path_, n.disk_key, "state", old);
        const back = try disk.read(a, path_, n.disk_key, "state") orelse return error.WriteFailed;
        if (!std.mem.eql(u8, back, old)) return error.WriteFailed;
        sys.unlink(old_path);
        return back;
    }

    /// The same for files that only ever grow.
    fn takeLines(n: *Node, a: Allocator, old_name: []const u8, name: []const u8, comptime kind: []const u8) ![]const []const u8 {
        const path_ = try n.path(a, name);
        const old_path = try n.path(a, old_name);
        const there = try disk.readLines(a, path_, n.disk_key, kind);
        if (keys.foreign(n.dir, n.seed)) return there;
        const old = try sys.readFile(old_path) orelse return there;
        defer gpa.free(old);
        // Some may be there already when this was interrupted.
        var known: std.StringHashMapUnmanaged(void) = .empty;
        for (there) |x| try known.put(a, x, {});
        var missing: std.ArrayList([]const u8) = .empty;
        var lines = std.mem.tokenizeScalar(u8, old, '\n');
        while (lines.next()) |x| if (!known.contains(x)) try missing.append(a, x);
        if (missing.items.len > 0) {
            try disk.append(path_, n.disk_key, kind, missing.items);
            try sys.settleFile(path_);
        }
        const all = try disk.readLines(a, path_, n.disk_key, kind);
        for (all) |x| try known.put(a, x, {});
        for (missing.items) |x| if (!known.contains(x)) return error.WriteFailed;
        if (all.len < there.len + missing.items.len) return error.WriteFailed;
        sys.unlink(old_path);
        return all;
    }

    /// Everything but the key, for another computer or a bad day.
    fn backup(n: *Node, to: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const events = try a.alloc([]const u8, n.events.items.len);
        for (events, n.events.items) |*x, e| x.* = try toJson(a, try e.json(a));
        var retired: std.ArrayList([]const u8) = .empty;
        for (n.retired.keys(), n.retired.values()) |id, proof| try retired.append(a, try retiredLine(a, id, proof));
        // Letters on their way would arrive twice. And what opens mail is forgotten after a while,
        // which a file that is kept for years would undo.
        try keys.writeBackup(to, n.seed, .{ .state = try n.stateText(a, false), .events = events, .retired = retired.items });
    }
    fn retiredLine(a: Allocator, id: Hash, proof: [64]u8) ![]const u8 {
        return std.fmt.allocPrint(a, "{s} {s}", .{ &sys.hex(id), &sys.hex(proof) });
    }

    pub fn save(n: *Node) void {
        n.trySave() catch |e| std.log.err("could not save: {t}", .{e});
    }

    fn trySave(n: *Node) !void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        try disk.write(try n.path(a, "state.sealed"), n.disk_key, "state", try n.stateText(a, true));
    }

    fn stateText(n: *Node, a: Allocator, whole: bool) ![]const u8 {
        const SpaceJson = @typeInfo(@FieldType(Saved, "spaces")).pointer.child;
        const PersonJson = @typeInfo(@FieldType(Saved, "people")).pointer.child;
        var spaces: std.ArrayList(SpaceJson) = .empty;
        for (n.spaces.items) |s| if (s.peer == null)
            try spaces.append(a, .{ .key = try a.dupe(u8, &sys.hex(s.key)), .name = s.name, .given = if (s.given) |x| try a.dupe(u8, &sys.hex(x)) else "", .chains = if (whole) try ChainJson.all(a, s.chains.items) else &.{} });
        var people: std.ArrayList(PersonJson) = .empty;
        for (n.people.keys(), n.people.values()) |id, p| try people.append(a, .{
            .id = try a.dupe(u8, &sys.hex(id)),
            .contact = p.contact,
            .addresses = p.addresses.items,
            .relays = p.relays.items,
            .door = if (p.door) |t| try a.dupe(u8, &sys.hex(t)) else "",
            .token = if (p.token) |t| try a.dupe(u8, &sys.hex(t)) else "",
            .intro = if (p.intro) |c| try ChainJson.from(a, c) else null,
            .chains = for (n.spaces.items) |s| {
                if (whole and s.peer != null and eql(&s.peer.?, &id)) break try ChainJson.all(a, s.chains.items);
            } else &.{},
        });
        const LetterJson = @typeInfo(@FieldType(Saved, "letters")).pointer.child;
        var letters: std.ArrayList(LetterJson) = .empty;
        if (whole) for (n.mail.letters.items) |x| {
            const data = try a.alloc(u8, x.data.len * 2);
            for (x.data, 0..) |b, i| data[i * 2 ..][0..2].* = sys.hex([1]u8{b});
            try letters.append(a, .{ .to = try a.dupe(u8, &sys.hex(x.to)), .tag = try a.dupe(u8, &sys.hex(x.tag)), .id = try a.dupe(u8, &sys.hex(x.id)), .data = data, .at = x.at });
        };
        const s: Saved = .{ .codes = if (whole) try ChainJson.from(a, n.codes) else null, .spaces = spaces.items, .people = people.items, .nodes = try relay.goodNodes(n, a, 50), .address = n.address, .status = n.status, .prefs = n.prefs, .direct = n.direct, .relay = n.relay.offer, .homes = n.relay.homes.items, .letters = letters.items };
        return toJson(a, s);
    }

    // ------------------------------------------------------------ people and spaces

    fn person(n: *Node, id: Hash) !*Person {
        const got = try n.people.getOrPut(gpa, id);
        if (!got.found_existing) {
            got.value_ptr.* = .{};
            n.relay.stale = true;
        }
        return got.value_ptr;
    }

    fn setRelays(to: *std.ArrayList([]const u8), from: []const []const u8) !void {
        for (from) |x| _ = try net.splitAddress(x);
        for (to.items) |x| gpa.free(x);
        to.clearRetainingCapacity();
        for (from[0..@min(from.len, 5)]) |x| try to.append(gpa, try gpa.dupe(u8, x));
    }

    pub fn pairKey(n: *Node, id: Hash) !Hash {
        const p = n.people.getPtr(id) orelse return n.directKey(id);
        if (p.pair == null) p.pair = noise.derive(try n.directKey(id), "quikk/pair/v1");
        return p.pair.?;
    }

    fn addAddress(p: *Person, text: []const u8) !void {
        _ = try net.splitAddress(text);
        for (p.addresses.items, 0..) |a, i| if (eql(a, text)) {
            // Most recently useful first.
            std.mem.rotate([]const u8, p.addresses.items[0 .. i + 1], i);
            return;
        };
        try p.addresses.insert(gpa, 0, try gpa.dupe(u8, text));
        while (p.addresses.items.len > 6) gpa.free(p.addresses.pop().?);
    }

    fn spaceId(key: Hash) Hash {
        return noise.derive(key, "quikk/space/id/v1");
    }

    pub fn findSpace(n: *Node, id: Hash) ?*Space {
        for (n.spaces.items) |*s| if (eql(&s.id, &id)) return s;
        return null;
    }

    fn addSpace(n: *Node, key: Hash, name: []const u8, peer: ?Hash) !Hash {
        const id = spaceId(key);
        if (n.findSpace(id) == null) {
            try n.spaces.append(gpa, .{ .id = id, .key = key, .name = try gpa.dupe(u8, name), .peer = peer });
            // It has a box of its own.
            n.relay.stale = true;
        }
        return id;
    }

    /// The key of a direct conversation, which only its two people can work out.
    pub fn directKey(n: *Node, other: Hash) !Hash {
        const mine: X25519.KeyPair = try .fromEd25519(n.me.sign);
        const shared = try X25519.scalarmult(mine.secret_key, try X25519.publicKeyFromEd25519(try .fromBytes(other)));
        const me = n.me.id();
        const mine_first = std.mem.lessThan(u8, &me, &other);
        var h = Blake3.init(.{ .key = shared });
        h.update("quikk/direct/v1");
        h.update(if (mine_first) &me else &other);
        h.update(if (mine_first) &other else &me);
        var out: Hash = undefined;
        h.final(&out);
        return out;
    }

    fn befriend(n: *Node, id: Hash) !*Space {
        if (eql(&id, &n.me.id())) return error.ThatIsYou;
        const key = try n.directKey(id);
        (try n.person(id)).contact = true;
        return n.findSpace(try n.addSpace(key, "", id)).?;
    }

    pub fn token(n: *Node) [16]u8 {
        return noise.derive(n.seed, "quikk/seed/invite/v1")[0..16].*;
    }

    pub fn isRetired(n: *Node, id: Hash) bool {
        return n.retired.contains(id);
    }

    // ------------------------------------------------------------ telling the interface

    fn emit(n: *Node, v: anytype) void {
        const text = toJson(gpa, v) catch return;
        defer gpa.free(text);
        n.emitFn(text);
    }

    fn emitEvent(n: *Node, e: Event) void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        n.emit(.{ .type = "event", .event = e.json(arena.allocator()) catch return });
    }

    pub fn emitState(n: *Node) void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const s = n.stateJson(arena.allocator()) catch return;
        n.emit(.{ .type = "state", .state = s });
    }

    fn stateJson(n: *Node, a: Allocator) !std.json.Value {
        // Built as text once and parsed back, so it can be nested in replies.
        const SpaceJson = struct { id: []const u8, name: []const u8, peer: ?[]const u8, owner: ?[]const u8, outside: bool, gone: []const []const u8 };
        const OnlineJson = struct { id: []const u8, status: []const u8, direct: bool, voice: ?struct { space: []const u8, channel: []const u8 }, muted: bool, typing: ?[]const u8 };
        const retired = try a.alloc([]const u8, n.retired.count());
        for (retired, n.retired.keys()) |*to, id| to.* = try a.dupe(u8, &sys.hex(id));
        var spaces: std.ArrayList(SpaceJson) = .empty;
        for (n.spaces.items) |s| {
            const gone = try a.alloc([]const u8, s.rules.gone.count());
            for (gone, s.rules.gone.keys()) |*to, id| to.* = try a.dupe(u8, &sys.hex(id));
            try spaces.append(a, .{ .id = try a.dupe(u8, &sys.hex(s.id)), .name = s.name, .peer = if (s.peer) |p| try a.dupe(u8, &sys.hex(p)) else null, .owner = if (s.rules.owner) |o| try a.dupe(u8, &sys.hex(o)) else null, .outside = s.rules.outside, .gone = gone });
        }
        var online: std.ArrayList(OnlineJson) = .empty;
        for (n.peers.items) |p| if (p.ready and p.shared.items.len > 0)
            try online.append(a, .{ .voice = if (p.voice) |v| .{ .space = try a.dupe(u8, &sys.hex(v.space)), .channel = try a.dupe(u8, v.channel()) } else null, .id = try a.dupe(u8, &sys.hex(p.id())), .status = p.status, .direct = p.ip.len > 0, .muted = p.muted, .typing = if (p.typing) |t| try a.dupe(u8, t.channel()) else null });
        const text = try toJson(a, .{
            .me = &sys.hex(n.me.id()),
            .number = &try names.numberNow(n.me.id()),
            .retired = retired,
            .spaces = spaces.items,
            .online = online.items,
            .port = n.port,
            .address = n.address,
            .links = n.linkCount(false),
            .relays = n.linkCount(true),
            .public = n.relay.public,
            .direct = n.direct,
            .relay = .{ .offer = n.relay.offer, .reach = @tagName(n.relay.reach), .guests = relay.guests(n) },
            .tags = relay.tagCount(n),
            .status = n.status,
        });
        return std.json.parseFromSliceLeaky(std.json.Value, a, text, .{});
    }

    /// People we are connected to, or other nodes.
    pub fn linkCount(n: *Node, network: bool) usize {
        var count: usize = 0;
        for (n.peers.items) |p| count += @intFromBool(p.ready and p.network == network);
        return count;
    }

    // ------------------------------------------------------------ events

    fn remember(n: *Node, e: Event) !void {
        if ((try n.seen.getOrPut(gpa, e.id)).found_existing) return;
        var copy = e;
        copy.body = try gpa.dupe(u8, e.body);
        try n.events.append(gpa, copy);
        if (n.loaded and rules.isRule(copy.body)) if (n.findSpace(copy.space)) |s| try rules.work(n, s);
    }

    /// Signs something of our own. It still has to be published.
    pub fn say(n: *Node, space: Hash, body: []const u8) !Event {
        // Keep our own messages in order even if the clock steps back.
        var at = sys.now();
        var i = n.events.items.len;
        while (i > 0) {
            i -= 1;
            const last = n.events.items[i];
            if (!eql(&last.author, &n.me.id())) continue;
            at = @max(at, last.at + 1);
            break;
        }
        const e = try Event.create(&n.me, space, at, body);
        try n.keep(e);
        return e;
    }

    pub fn publish(n: *Node, e: Event) !void {
        n.shareEvent(e, null);
        mail.post(n, e);
    }

    fn keep(n: *Node, e: Event) !void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        try n.remember(e);
        try disk.append(try n.path(a, "events.sealed"), n.disk_key, "event", &.{try toJson(a, try e.json(a))});
        n.emitEvent(e);
    }

    /// Something left for us while we, or its author, were away. Only members can seal it.
    pub fn receiveMail(n: *Node, e: Event, relays: []const u8) !void {
        const s = n.findSpace(e.space) orelse return error.UnknownSpace;
        if (s.peer) |other| if (!eql(&e.author, &other) and !eql(&e.author, &n.me.id())) return error.NotAMember;
        if (e.body.len > max_body or n.isRetired(e.author) or e.at < 0 or e.at > sys.now() + max_future_ms) return error.Refused;
        if (!rules.accepts(s, e.author, e.at)) return error.Refused;
        try n.heardFrom(e.author, relays);
        if (n.seen.contains(e.id)) return;
        try n.keep(e);
        n.shareEvent(e, null);
        rules.settle(n);
    }

    /// Somebody who has our code, or is in a server with us, wants to talk.
    pub fn receiveLetter(n: *Node, from: Hash, relays: []const u8, given: Chain) !void {
        if (n.isRetired(from)) return error.Refused;
        try n.heardFrom(from, relays);
        const old = (try n.person(from)).contact;
        try mail.learn(n, try n.befriend(from), given);
        n.save();
        if (old) return;
        for (n.peers.items) |p| if (eql(&p.id(), &from)) {
            n.sendTags(p);
            try n.matchSpaces(p);
        };
        n.emitState();
    }

    fn heardFrom(n: *Node, id: Hash, relays: []const u8) !void {
        if (eql(&id, &n.me.id()) or n.connected(id)) return;
        if (!n.people.contains(id) and n.people.count() >= max_people) return error.Busy;
        const known = try n.person(id);
        var list: [5][]const u8 = undefined;
        var count: usize = 0;
        var it = std.mem.tokenizeScalar(u8, relays, ',');
        while (it.next()) |x| if (count < list.len) {
            list[count] = x;
            count += 1;
        };
        if (count > 0) try setRelays(&known.relays, list[0..count]);
    }

    /// Returns whether the event is new.
    fn receive(n: *Node, from: *Peer, j: Event.Json) !bool {
        const e = try Event.fromJson(j);
        if (n.seen.contains(e.id)) return false;
        const s = n.findSpace(e.space) orelse return error.UnknownSpace;
        if (!from.shares(e.space)) return error.NotAMember;
        if (s.peer) |other| if (!eql(&e.author, &other) and !eql(&e.author, &n.me.id())) return error.NotAMember;
        if (e.body.len > max_body) return error.TooLong;
        if (n.isRetired(e.author)) return false;
        if (e.at > sys.now() + max_future_ms or e.at < 0) return false;
        if (!rules.accepts(s, e.author, e.at)) return false;
        try e.check();
        try n.keep(e);
        return true;
    }

    // ------------------------------------------------------------ talking to peers

    pub fn send(p: *Peer, v: anytype) void {
        const text = toJson(gpa, v) catch return;
        defer gpa.free(text);
        p.link.send(text);
    }

    fn broadcast(n: *Node, v: anytype) void {
        const text = toJson(gpa, v) catch return;
        defer gpa.free(text);
        for (n.peers.items) |p| if (p.ready) p.link.send(text);
    }

    /// News of a version came from GitHub. Runs on the thread of the updater.
    fn spreadNews(text: []const u8) void {
        const n = only orelse return;
        n.lock.lock();
        defer n.lock.unlock();
        n.passOn(text, null);
    }
    var only: ?*Node = null;
    fn passOn(n: *Node, text: []const u8, except: ?*Peer) void {
        for (n.peers.items) |p| if (p != except and p.ready) send(p, .{ .t = "release", .data = text });
    }

    fn shareEvent(n: *Node, e: Event, except: ?*Peer) void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const text = toJson(gpa, .{ .t = "events", .events = &[_]Event.Json{e.json(arena.allocator()) catch return} }) catch return;
        defer gpa.free(text);
        for (n.peers.items) |p| if (p != except and p.shares(e.space)) p.link.send(text);
    }

    pub fn sendVoice(n: *Node, p: *Peer) void {
        const v = n.voice orelse return send(p, .{ .t = "voice" });
        // Others only learn that we are not anywhere they know.
        if (p.shares(v.space)) send(p, .{ .t = "voice", .space = &sys.hex(v.space), .item = v.channel(), .screen = n.sharing[0], .camera = n.sharing[1], .muted = n.muted, .deafened = n.deafened, .steady = true }) else send(p, .{ .t = "voice" });
    }

    /// Lets others see that we can't be heard, or can't hear.
    pub fn setMuted(n: *Node, muted: bool, deafened: bool) void {
        n.lock.lock();
        defer n.lock.unlock();
        if (n.muted == muted and n.deafened == deafened) return;
        n.muted = muted;
        n.deafened = deafened;
        if (n.voice != null) for (n.peers.items) |p| if (p.ready and !p.network) n.sendVoice(p);
        n.emitState();
    }

    /// Tells those who can read a conversation that we are writing there, or no longer.
    pub fn sendTyping(n: *Node, space: Hash, channel: []const u8, on: bool) void {
        n.lock.lock();
        defer n.lock.unlock();
        for (n.peers.items) |p| if (p.ready and !p.network and p.shares(space))
            send(p, .{ .t = "typing", .space = &sys.hex(space), .item = channel, .status = if (on) "on" else "" });
    }

    /// Sends a piece of sound to everybody in the same voice channel. An empty one is silence. It
    /// is as large as any other, so that nobody on the way can tell who is talking.
    pub fn speak(n: *Node, what: Heard, sound: []const u8) void {
        if (sound.len > max_sound) return;
        var out: [3 + max_sound + sound_step]u8 = @splat(0);
        out[0] = if (what == .voice) sound_mark else screen_sound_mark;
        std.mem.writeInt(u16, out[1..3], @intCast(sound.len), .little);
        @memcpy(out[3..][0..sound.len], sound);
        const size = 3 + @max(1, (sound.len + sound_step - 1) / sound_step) * sound_step;
        n.lock.lock();
        defer n.lock.unlock();
        const v = n.voice orelse return;
        for (n.peers.items) |p| if (p.voice) |x| {
            if (sound.len == 0 and !p.steady) continue;
            if (what == .screen and !(p.hears and p.views[0].watching)) continue;
            if (x.eql(v) and p.shares(v.space) and p.link.backlog() < max_sound_backlog) p.link.send(out[0..size]);
        };
    }

    fn listen(n: *Node, p: *Peer, what: Heard, sound: []const u8) !void {
        if (p.network or sound.len < 3 or sound.len > 2 + max_sound + sound_step) return error.TooLong;
        const len = std.mem.readInt(u16, sound[0..2], .little);
        if (len > max_sound or len > sound.len - 2) return error.TooLong;
        {
            n.lock.lock();
            defer n.lock.unlock();
            const v = n.voice orelse return;
            if (p.voice == null or !p.voice.?.eql(v) or !p.shares(v.space)) return;
            if (what == .screen and !p.views[0].watched) return;
        }
        if (len == 0) return;
        if (n.hearFn) |hear| hear(p.id(), what, sound[2..][0..len]);
    }

    /// Shows that `who` knows a space without naming it to people who do not.
    fn tag(space_key: Hash, binding: Hash, who: Hash) Hash {
        var h = Blake3.init(.{ .key = space_key });
        h.update("quikk/tag/v1");
        h.update(&binding);
        h.update(&who);
        var out: Hash = undefined;
        h.final(&out);
        return out;
    }

    pub fn sendTags(n: *Node, p: *Peer) void {
        if (p.network) return;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var tags: std.ArrayList([]const u8) = .empty;
        for (n.spaces.items) |*s| {
            if (s.peer) |other| if (!eql(&other, &p.id())) continue;
            const shown = if (s.peer != null) &[_]Hash{s.key} else rules.shownTo(s, a, p.id()) catch return;
            for (shown) |key| tags.append(a, a.dupe(u8, &sys.hex(tag(key, p.link.session.binding, n.me.id()))) catch return) catch return;
        }
        send(p, .{ .t = "tags", .tags = tags.items });
    }

    /// Whether somebody has shown that they belong in a space.
    pub fn recognises(n: *Node, p: *const Peer, s: *const Space) bool {
        _ = n;
        const id = p.id();
        if (s.peer != null) return has(p.tags.items, tag(s.key, p.link.session.binding, id));
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        for (rules.acceptedFrom(s, arena.allocator(), id) catch return false) |key|
            if (has(p.tags.items, tag(key, p.link.session.binding, id))) return true;
        return false;
    }

    /// Works out which spaces both sides have, and starts catching up on new ones.
    pub fn matchSpaces(n: *Node, p: *Peer) !void {
        if (!p.ready or p.network) return;
        const id = p.id();
        // Somebody from a shared server may open a direct conversation.
        if (p.shared.items.len > 0 and !eql(&id, &n.me.id())) {
            const key = try n.directKey(id);
            if (n.findSpace(spaceId(key)) == null and has(p.tags.items, tag(key, p.link.session.binding, id))) {
                _ = try n.befriend(id);
                n.save();
                n.sendTags(p);
            }
        }
        const before = p.shared.items.len;
        for (n.spaces.items) |*s| {
            if (p.shares(s.id) or !n.recognises(p, s)) continue;
            try p.shared.append(gpa, s.id);
            n.sendHave(p, s.id);
            try mail.meet(p, s);
        }
        if (p.shared.items.len != before) {
            const known = try n.person(id);
            if (p.port != 0 and p.ip.len > 0) {
                var buf: [280]u8 = undefined;
                try addAddress(known, try std.fmt.bufPrint(&buf, "{s}:{d}", .{ p.ip, p.port }));
            }
            if (p.relays.items.len > 0) try setRelays(&known.relays, p.relays.items);
            known.wait_ms = 5000;
            n.save();
            for (p.shared.items[before..]) |space| n.introduce(p, space) catch {};
            for (n.retired.keys(), n.retired.values()) |who, proof| n.tellRetired(p, who, proof);
            if (n.voice != null) n.sendVoice(p);
            if (before == 0) return n.matchSpaces(p);
        }
    }

    pub fn isMember(n: *Node, space: Hash, id: Hash) bool {
        if (n.findSpace(space)) |s| if (rules.banned(s, id)) return false;
        for (n.peers.items) |p| if (eql(&p.id(), &id) and p.shares(space)) return true;
        for (n.events.items) |e| if (eql(&e.space, &space) and eql(&e.author, &id)) return true;
        return false;
    }

    /// Tells members of a server how to reach each other, so it keeps working when the
    /// person who invited them is away.
    fn introduce(n: *Node, p: *Peer, space: Hash) !void {
        if (n.findSpace(space).?.peer != null) return;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var members: std.AutoArrayHashMapUnmanaged(Hash, void) = .empty;
        for (n.events.items) |e| if (eql(&e.space, &space)) try members.put(a, e.author, {});
        for (n.findSpace(space).?.rules.gone.keys()) |id| _ = members.orderedRemove(id);
        for (n.peers.items) |other| if (other.shares(space)) try members.put(a, other.id(), {});
        var list: std.ArrayList(PersonAddress) = .empty;
        for (members.keys()) |id| {
            const known = n.people.get(id) orelse continue;
            if (eql(&id, &p.id())) continue;
            try list.append(a, .{ .id = try a.dupe(u8, &sys.hex(id)), .addresses = known.addresses.items, .relays = known.relays.items });
        }
        if (list.items.len > 0) send(p, .{ .t = "people", .space = &sys.hex(space), .people = list.items });

        const newcomer = n.people.get(p.id()) orelse return;
        const one = [_]PersonAddress{.{ .id = &sys.hex(p.id()), .addresses = newcomer.addresses.items, .relays = newcomer.relays.items }};
        for (n.peers.items) |other| if (other != p and other.shares(space))
            send(other, .{ .t = "people", .space = &sys.hex(space), .people = &one });
    }

    fn has(list: []const Hash, x: Hash) bool {
        for (list) |y| if (eql(&x, &y)) return true;
        return false;
    }

    fn sendHave(n: *Node, p: *Peer, space: Hash) void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var ids: std.ArrayList([]const u8) = .empty;
        for (n.events.items) |e| if (eql(&e.space, &space))
            ids.append(a, a.dupe(u8, &sys.hex(e.id)) catch return) catch return;
        send(p, .{ .t = "have", .space = &sys.hex(space), .ids = ids.items });
    }

    fn sendMissing(n: *Node, p: *Peer, space: Hash, ids: []const []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var theirs: std.AutoHashMapUnmanaged(Hash, void) = .empty;
        for (ids) |x| try theirs.put(a, try sys.unhex(32, x), {});
        var batch: std.ArrayList(Event.Json) = .empty;
        for (n.events.items) |e| {
            if (!eql(&e.space, &space) or theirs.contains(e.id)) continue;
            try batch.append(a, try e.json(a));
            if (batch.items.len == 100) {
                send(p, .{ .t = "events", .events = batch.items });
                batch.clearRetainingCapacity();
            }
        }
        if (batch.items.len > 0) send(p, .{ .t = "events", .events = batch.items });
    }

    // ------------------------------------------------------------ keys that were given up

    /// Passes a proof on to somebody who may know that person too, and to nobody else.
    fn tellRetired(n: *Node, p: *Peer, id: Hash, proof: [64]u8) void {
        if (!p.ready or p.network or p.shared.items.len == 0) return;
        const known = eql(&id, &n.me.id()) or for (p.shared.items) |space| {
            if (n.isMember(space, id)) break true;
        } else false;
        if (known) send(p, .{ .t = "retired", .item = &sys.hex(id), .data = &sys.hex(proof) });
    }

    /// Only for people we know, or strangers could fill our disk with made-up ones.
    fn learnRetired(n: *Node, id: Hash, proof: [64]u8) !void {
        if (n.isRetired(id)) return;
        const known = eql(&id, &n.me.id()) or n.people.contains(id) or for (n.spaces.items) |s| {
            if (n.isMember(s.id, id)) break true;
        } else false;
        if (!known) return;
        try names.checkRetired(id, proof);
        // Before it takes effect, while they still count as a member.
        for (n.peers.items) |p| n.tellRetired(p, id, proof);
        try n.retired.put(gpa, id, proof);
        n.relay.stale = true;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        try disk.append(try n.path(a, "retired.sealed"), n.disk_key, "retired", &.{try retiredLine(a, id, proof)});
        n.emitState();
    }

    // ------------------------------------------------------------ threads

    fn acceptLoop(n: *Node) void {
        while (true) {
            var ip: [16]u8 = undefined;
            const got = net.accept(n.listener, &ip) catch {
                sys.sleepMs(200);
                continue;
            };
            n.lock.lock();
            const full = n.peers.items.len >= max_links + n.guests;
            n.lock.unlock();
            const where = gpa.dupe(u8, got.ip) catch null;
            if (full or where == null) {
                net.close(got.fd);
                continue;
            }
            const t = std.Thread.spawn(.{}, serveCaller, .{ n, got.fd, where.? }) catch {
                net.close(got.fd);
                continue;
            };
            t.detach();
        }
    }

    fn serveCaller(n: *Node, fd: net.Socket, ip: []const u8) void {
        _ = n.serve(.{ .fd = fd, .ip = ip, .who = .caller });
    }

    /// Directly if we may and can, else through a relay.
    fn dialPerson(n: *Node, id: Hash, shown: Hash, addresses: []const []const u8) void {
        if (!n.tryAddresses(id, shown, addresses)) _ = relay.reach(n, id);
        n.lock.lock();
        defer n.lock.unlock();
        n.calls -= 1;
        if (n.people.getPtr(id)) |p| p.dialing = false;
    }

    /// Owns `addresses`.
    fn tryAddresses(n: *Node, id: Hash, shown: Hash, addresses: []const []const u8) bool {
        var joined = false;
        for (addresses) |a| {
            const fd = net.dial(a) catch continue;
            const at = std.mem.lastIndexOfScalar(u8, a, ':').?;
            const ip = gpa.dupe(u8, a[0..at]) catch break;
            joined = n.serve(.{ .fd = fd, .ip = ip, .who = .{ .person = .{ .id = id, .tag = shown } } });
            if (joined) break;
        }
        for (addresses) |a| gpa.free(a);
        gpa.free(addresses);
        return joined;
    }

    /// Swaps a connection through a relay for a direct one, once both sides allow that.
    fn upgrade(n: *Node, p: *Peer, addresses: []const []const u8) !void {
        if (!n.direct or p.ip.len > 0 or !p.link.outgoing or addresses.len == 0 or n.calls >= max_calls) return;
        if (!n.people.contains(p.id())) return;
        const shown = try relay.callTag(n, p.id());
        const copy = try gpa.alloc([]const u8, @min(addresses.len, 4));
        for (copy, addresses[0..copy.len]) |*to, from| to.* = try gpa.dupe(u8, from);
        n.calls += 1;
        errdefer n.calls -= 1;
        (try std.Thread.spawn(.{}, dialDirect, .{ n, p.id(), shown, copy })).detach();
    }

    fn dialDirect(n: *Node, id: Hash, shown: Hash, addresses: []const []const u8) void {
        _ = n.tryAddresses(id, shown, addresses);
        n.lock.lock();
        defer n.lock.unlock();
        n.calls -= 1;
    }

    fn addressList(n: *Node, a: Allocator) []const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        var it = std.mem.tokenizeScalar(u8, n.reachable(a) catch return &.{}, ',');
        while (it.next()) |x| if (out.items.len < 4) out.append(a, x) catch break;
        return out.items;
    }

    fn dialAll(n: *Node) !void {
        const now = sys.now();
        for (n.people.keys(), n.people.values()) |id, *p| {
            if (n.calls >= max_calls) return;
            if (p.dialing or p.next_try > now or n.connected(id) or n.isRetired(id)) continue;
            const open: []const []const u8 = if (n.direct) p.addresses.items else &.{};
            if (open.len == 0 and p.relays.items.len == 0 and n.linkCount(true) == 0) continue;
            const shown = relay.callTag(n, id) catch continue;
            for (p.relays.items) |x| relay.want(n, x);
            const copy = try gpa.alloc([]const u8, open.len);
            for (copy, open) |*to, from| to.* = try gpa.dupe(u8, from);
            p.dialing = true;
            p.next_try = now + p.wait_ms;
            p.wait_ms = @min(p.wait_ms * 2, 2 * 60 * 1000);
            n.calls += 1;
            errdefer n.calls -= 1;
            (try std.Thread.spawn(.{}, dialPerson, .{ n, id, shown, copy })).detach();
        }
    }

    pub fn connected(n: *Node, id: Hash) bool {
        for (n.peers.items) |p| if (eql(&p.id(), &id)) return true;
        return false;
    }

    fn tickLoop(n: *Node) void {
        var tick: u32 = 0;
        while (true) : (tick += 1) {
            {
                n.lock.lock();
                defer n.lock.unlock();
                relay.tick(n);
                files.tick(n);
                n.dialAll() catch {};
                if (tick % 20 == 19) n.broadcast(.{ .t = "ping" });
            }
            sys.sleepMs(1000);
        }
    }

    const Call = struct {
        fd: net.Socket,
        /// Empty when it goes through a relay.
        ip: []const u8,
        who: union(enum) {
            /// Somebody called us; they say what they want.
            caller,
            /// The same through a relay, which has already shown us their tag.
            relayed,
            /// We call a person. No tag when a relay has already been shown it.
            person: struct { id: Hash, tag: ?Hash },
            /// We call another node, perhaps through one we are linked to.
            network: struct { address: []const u8, through: ?Hash },
        },
    };

    fn greet(n: *Node, call_: Call) !struct { link: net.Link, network: bool } {
        var network = false;
        switch (call_.who) {
            .caller => {
                const heard = try net.hear(call_.fd);
                switch (heard.purpose) {
                    .network => network = true,
                    .person => {
                        n.lock.lock();
                        defer n.lock.unlock();
                        // Answering would prove who lives at this address.
                        if (!n.direct or !relay.answersTo(n, heard.tag)) return error.Stranger;
                    },
                    _ => return error.NotOurs,
                }
            },
            .relayed => {},
            .person => |x| if (x.tag) |t| try net.hail(call_.fd, .person, t),
            .network => {
                network = true;
                try net.hail(call_.fd, .network, @splat(0));
            },
        }
        const outgoing = call_.who == .person or call_.who == .network;
        const nobody: noise.Identity = try .fromSeed(sys.randomBytes(32));
        const as = if (!network) &n.me else if (call_.who == .network and call_.who.network.through != null) &nobody else &n.relay.me;
        return .{ .link = try net.Link.open(call_.fd, as, outgoing), .network = network };
    }

    /// Runs one connection from handshake to hang-up. Owns `ip`. Returns whether the
    /// connection was ever of use.
    pub fn serve(n: *Node, call_: Call) bool {
        const ip = call_.ip;
        defer gpa.free(ip);
        const got = n.greet(call_) catch {
            net.close(call_.fd);
            return false;
        };
        const p = gpa.create(Peer) catch return false;
        p.* = .{ .link = got.link, .ip = ip, .network = got.network, .since = sys.now() };
        if (call_.who == .network) {
            p.address = call_.who.network.address;
            p.hidden = call_.who.network.through != null;
            p.through = call_.who.network.through orelse p.through;
        }
        defer {
            p.meets.deinit(gpa);
            p.boxes.deinit(gpa);
            p.wanted.deinit(gpa);
            for (p.relays.items) |x| gpa.free(x);
            p.relays.deinit(gpa);
            p.link.deinit();
            p.tags.deinit(gpa);
            for (&p.views) |*v| v.picture.deinit(gpa);
            p.shared.deinit(gpa);
            if (p.ready) gpa.free(p.status);
            gpa.destroy(p);
        }
        // The address said who should answer. Anybody else gets hung up on.
        if (call_.who == .person and !eql(&call_.who.person.id, &p.id())) return false;
        if (!n.join(p)) return false;
        defer n.leave(p);
        while (true) {
            const text = p.link.receive() catch return p.ready;
            defer gpa.free(text);
            n.handleMessage(p, text) catch |e| {
                std.log.info("dropping a peer: {t}", .{e});
                return p.ready;
            };
        }
    }

    fn join(n: *Node, p: *Peer) bool {
        n.lock.lock();
        defer n.lock.unlock();
        const me = if (p.network) n.relay.me.id() else n.me.id();
        const id = p.id();
        if (eql(&me, &id) or n.isRetired(id)) return false;
        if (p.network and !p.link.outgoing and n.linkCount(true) >= n.guests + 16) return false;
        for (n.peers.items) |old| if (eql(&old.id(), &id)) {
            if (p.network) {
                // One link each way is useful; the same node at a second address is not.
                if (old.link.outgoing != p.link.outgoing) continue;
                // Whoever called twice picks one. If both sides did, each could drop the other's choice.
                if (!p.link.outgoing) continue;
                // Neither is one that leads through the node to itself. By way of a third it is.
                if (old.hidden != p.hidden and !eql(&(if (p.hidden) p else old).through, &id)) continue;
                return false;
            }
            // Both sides called at once: keep the call from the lower id, so both agree.
            const ours_wins = std.mem.lessThan(u8, &me, &id);
            // A direct connection beats one through a relay.
            const direct, const was_direct = .{ p.ip.len > 0, old.ip.len > 0 };
            if (was_direct and !direct) return false;
            if (direct == was_direct and old.link.outgoing != p.link.outgoing and old.link.outgoing == ours_wins) return false;
            old.link.close();
        };
        p.link.startWriter() catch return false;
        n.serials += 1;
        p.serial = n.serials;
        n.peers.append(gpa, p) catch return false;
        if (p.network and p.link.outgoing) relay.answered(n, p);
        const known = if (p.network) null else n.people.getPtr(id);
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        // Before anything else, so that it also reaches versions that we can't talk to.
        if (update.current()) |news| {
            defer gpa.free(news);
            send(p, .{ .t = "release", .data = news });
        }
        send(p, .{
            .t = "hello",
            .v = protocol,
            .port = if (n.direct or (p.network and !p.hidden and n.relay.offer != false)) n.port else 0,
            .relay = p.network and !p.hidden and relay.offers(n),
            .hidden = !p.network and !n.direct,
            .addresses = if (!p.network and n.direct) n.addressList(arena.allocator()) else &.{},
            .status = if (p.network) "online" else n.status,
            .relays = if (p.network) &.{} else relay.mine(n, arena.allocator()) catch &.{},
            .token = if (known != null and known.?.token != null) &sys.hex(known.?.token.?) else "",
        });
        n.sendTags(p);
        return true;
    }

    fn leave(n: *Node, p: *Peer) void {
        n.lock.lock();
        defer n.lock.unlock();
        for (n.peers.items, 0..) |x, i| if (x == p) {
            _ = n.peers.swapRemove(i);
            break;
        };
        relay.left(n, p);
        if (n.people.getPtr(p.id())) |known| known.next_try = @min(known.next_try, sys.now() + 2000);
        n.emitState();
    }

    fn validStatus(s: []const u8) bool {
        for ([_][]const u8{ "online", "idle", "busy", "offline" }) |x| if (eql(x, s)) return true;
        return false;
    }

    fn handleMessage(n: *Node, p: *Peer, text: []u8) !void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        if (text.len > 0 and text[0] == relay.data_mark) return if (p.ready) relay.data(n, p, text) else error.ExpectedHello;
        if (text.len > 0 and text[0] == sound_mark) return n.listen(p, .voice, text[1..]);
        if (text.len > 0 and text[0] == screen_sound_mark) return n.listen(p, .screen, text[1..]);
        if (text.len > 0 and text[0] == screen.mark) return screen.take(n, p, text);
        if (text.len > 0 and text[0] == files.mark) return files.take(n, p, text);
        const w = try std.json.parseFromSliceLeaky(Wire, a, text, .{ .ignore_unknown_fields = true });
        if (!p.ready and !eql(w.t, "hello") and !eql(w.t, "release")) return error.ExpectedHello;
        // These read and write large files, which must not hold up the rest.
        if (eql(w.t, "want")) return files.give(n, p, w);
        if (eql(w.t, "lack")) return files.lack(n, p, w);
        if (eql(w.t, "got")) return files.received(n, p, w);

        n.lock.lock();
        defer n.lock.unlock();
        if (eql(w.t, "release")) {
            // Signed by somebody else is no reason to hang up. The key may have changed since.
            const fresh = update.hear(w.data) catch return;
            if (fresh) n.passOn(w.data, p);
            return;
        }
        if (eql(w.t, "hello")) {
            if (p.ready) return error.UnexpectedHello;
            if (w.v != protocol) return error.OtherVersion;
            p.status = try gpa.dupe(u8, if (validStatus(w.status)) w.status else "online");
            p.ready = true;
            p.port = w.port;
            p.relay = w.relay;
            if (!p.network) try setRelays(&p.relays, w.relays);
            if (w.hidden and !p.network) if (n.people.getPtr(p.id())) |known| {
                for (known.addresses.items) |x| gpa.free(x);
                known.addresses.clearRetainingCapacity();
            };
            if (w.token.len > 0 and !p.network) {
                const got = try sys.unhex(16, w.token);
                if (std.crypto.timing_safe.eql([16]u8, got, n.token()) and !(try n.person(p.id())).contact) {
                    _ = try n.befriend(p.id());
                    n.save();
                    n.sendTags(p);
                }
            }
            if (p.network) relay.ready(n, p) else {
                try n.matchSpaces(p);
                for (w.addresses) |x| _ = try net.splitAddress(x);
                n.upgrade(p, w.addresses) catch {};
            }
            n.emitState();
            return;
        }
        // The rest is either between people or between nodes.
        if (p.network) {
            _ = try relay.handle(n, p, w);
        } else if (eql(w.t, "retired")) {
            try n.learnRetired(try sys.unhex(32, w.item), try sys.unhex(64, w.data));
        } else if (eql(w.t, "relays")) {
            try setRelays(&p.relays, w.relays);
            if (n.people.getPtr(p.id())) |known| {
                try setRelays(&known.relays, w.relays);
                n.save();
            }
        } else if (eql(w.t, "tags")) {
            if (w.tags.len > 4096) return error.TooLong;
            p.tags.clearRetainingCapacity();
            for (w.tags) |t| try p.tags.append(gpa, try sys.unhex(32, t));
            try n.matchSpaces(p);
            n.emitState();
        } else if (eql(w.t, "status")) {
            if (!validStatus(w.status)) return error.BadStatus;
            const copy = try gpa.dupe(u8, w.status);
            gpa.free(p.status);
            p.status = copy;
            n.emitState();
        } else if (eql(w.t, "voice")) {
            p.voice = if (w.item.len > 0) try Room.init(try sys.unhex(32, w.space), w.item) else null;
            for (&p.views, [2]bool{ w.screen, w.camera }) |*v, on| v.sharing = on and p.voice != null;
            p.muted = w.muted;
            p.deafened = w.deafened;
            p.steady = w.steady;
            screen.ask(n, p);
            n.emitState();
        } else if (eql(w.t, "typing")) {
            const space = try sys.unhex(32, w.space);
            if (w.item.len > 40) return error.TooLong;
            if (!p.shares(space)) return;
            const was = p.typing;
            p.typing = null;
            if (w.status.len > 0) {
                var now: Typing = .{ .space = space, .len = @intCast(w.item.len), .at = sys.now() };
                @memcpy(now.id[0..w.item.len], w.item);
                p.typing = now;
                // Nobody can keep us busy by saying the same again and again.
                if (was) |x| if (eql(&x.space, &space) and eql(x.channel(), w.item) and now.at - x.at < 1000) {
                    p.typing.?.at = x.at;
                    return;
                };
            } else if (was == null) return;
            n.emitState();
        } else if (eql(w.t, "watch")) {
            screen.asked(n, p, w);
        } else if (eql(w.t, "seen")) {
            p.views[@intFromBool(w.camera)].unseen -|= 1;
        } else if (eql(w.t, "have")) {
            const space = try sys.unhex(32, w.space);
            // They may have matched a space a moment before we did.
            try n.matchSpaces(p);
            if (p.shares(space)) try n.sendMissing(p, space, w.ids);
        } else if (eql(w.t, "chain")) {
            const space = try sys.unhex(32, w.space);
            try n.matchSpaces(p);
            if (!p.shares(space)) return;
            const s = n.findSpace(space) orelse return;
            try mail.learn(n, s, .{ .name = try sys.unhex(16, w.item), .day = w.id, .key = try sys.unhex(32, w.data), .made = w.at });
            n.save();
        } else if (eql(w.t, "events")) {
            for (w.events) |j| {
                const fresh = n.receive(p, j) catch |e| switch (e) {
                    error.UnknownSpace, error.NotAMember => false,
                    else => return e,
                };
                if (fresh) n.shareEvent(n.events.items[n.events.items.len - 1], p);
            }
            rules.settle(n);
        } else if (eql(w.t, "people")) {
            if (!p.shares(try sys.unhex(32, w.space)) or w.people.len > 1000) return error.NotAMember;
            for (w.people) |x| {
                const id = try sys.unhex(32, x.id);
                if (eql(&id, &n.me.id())) continue;
                const is_new = !n.people.contains(id);
                if (n.people.count() >= max_people and is_new) break;
                const known = try n.person(id);
                if (is_new or !n.connected(id)) try setRelays(&known.relays, x.relays);
                // Hearsay never pushes out an address that we have used ourselves.
                for (x.addresses) |addr| if (known.addresses.items.len < 4) try addAddress(known, addr);
            }
            n.save();
        }
    }

    // ------------------------------------------------------------ commands

    /// Runs one command from the interface and returns its JSON result, allocated in `a`.
    pub fn call(n: *Node, a: Allocator, cmd: []const u8, args_json: []const u8) ![]const u8 {
        const x = try std.json.parseFromSliceLeaky(Args, a, args_json, .{ .ignore_unknown_fields = true });
        n.lock.lock();
        defer n.lock.unlock();
        if (eql(cmd, "boot")) {
            const events = try a.alloc(Event.Json, n.events.items.len);
            for (events, n.events.items) |*to, e| to.* = try e.json(a);
            return toJson(a, .{ .state = try n.stateJson(a), .events = events, .prefs = n.prefs });
        }
        if (eql(cmd, "state")) return toJson(a, try n.stateJson(a));
        if (eql(cmd, "backup")) {
            try n.backup(x.value);
            return "{}";
        }
        if (eql(cmd, "post")) {
            const space = try sys.unhex(32, x.space);
            if ((n.findSpace(space) orelse return error.UnknownSpace).rules.outside) return error.Removed;
            if (x.body.len > max_body) return error.TooLong;
            const e = try n.say(space, x.body);
            try n.publish(e);
            rules.settle(n);
            return toJson(a, .{ .id = &sys.hex(e.id) });
        }
        if (eql(cmd, "create")) {
            if (x.name.len == 0 or x.name.len > 100) return error.BadName;
            const seed = sys.randomBytes(32);
            const id = try n.addSpace(rules.serverKey(seed, n.me.id()), x.name, null);
            try mail.learn(n, n.findSpace(id).?, .new(sys.now()));
            n.save();
            // So that people we are already connected to can join right away.
            for (n.peers.items) |peer| n.sendTags(peer);
            n.emitState();
            // The seed belongs in the server's first event. It proves whose server this is.
            return toJson(a, .{ .space = &sys.hex(id), .seed = &sys.hex(seed) });
        }
        if (eql(cmd, "remove")) { // somebody from our server, for good with `ban`
            const s = n.findSpace(try sys.unhex(32, x.space)) orelse return error.UnknownSpace;
            try rules.remove(n, s, try sys.unhex(32, x.id), eql(x.value, "ban"), x.wipe);
            return "{}";
        }
        if (eql(cmd, "leave")) {
            const space = try sys.unhex(32, x.space);
            const i = for (n.spaces.items, 0..) |*s, i| {
                if (eql(&s.id, &space)) break i;
            } else return error.UnknownSpace;
            if (n.spaces.items[i].peer != null) return error.UnknownSpace;
            if (n.voice) |v| if (eql(&v.space, &space)) {
                n.voice = null;
            };
            _ = n.spaces.orderedRemove(i);
            for (n.peers.items) |p| {
                for (p.shared.items, 0..) |s, k| if (eql(&s, &space)) {
                    _ = p.shared.orderedRemove(k);
                    break;
                };
                if (p.ready and !p.network) {
                    n.sendTags(p);
                    n.sendVoice(p);
                }
            }
            n.relay.stale = true;
            n.save();
            n.emitState();
            return "{}";
        }
        if (eql(cmd, "unban")) {
            const s = n.findSpace(try sys.unhex(32, x.space)) orelse return error.UnknownSpace;
            try rules.unban(n, s, try sys.unhex(32, x.id));
            return "{}";
        }
        if (eql(cmd, "steal")) return toJson(a, try mail.steal(n, a, x.value));
        if (eql(cmd, "invite")) {
            // Letters come after the code, so it opens nothing older.
            const day = n.codes.today(sys.now() - 24 * 60 * 60 * 1000);
            var out: Invite = .{ .day = day, .chain = try n.codes.at(day), .chain_name = n.codes.name, .id = n.me.id(), .token = n.token(), .addresses = if (n.direct) try n.reachable(a) else "", .relays = try std.mem.join(a, ",", try relay.mine(n, a)) };
            if (out.addresses.len + out.relays.len == 0) return error.NoRelay;
            if (x.space.len > 0) {
                const s = n.findSpace(try sys.unhex(32, x.space)) orelse return error.UnknownSpace;
                if (s.peer != null) return error.UnknownSpace;
                if (s.rules.outside) return error.Removed;
                const now = rules.access(s);
                out.space = .{ .key = s.key, .name = s.name, .access = if (eql(&now, &s.key)) null else now };
                // A newcomer may read what is waiting.
                const c = mail.newest(s, false) orelse return error.NobodyToAsk;
                out.day = c.day;
                out.chain = c.key;
                out.chain_name = c.name;
            }
            return toJson(a, .{ .code = try out.encode(a) });
        }
        if (eql(cmd, "accept")) {
            const i = try Invite.decode(a, x.code);
            if (eql(&i.id, &n.me.id())) return error.ThatIsYou;
            const p = try n.person(i.id);
            var it = std.mem.tokenizeScalar(u8, i.addresses, ',');
            while (it.next()) |one| {
                try addAddress(p, one);
                // Whoever can be reached is also a way to everybody they know.
                relay.want(n, one);
            }
            var relays: std.ArrayList([]const u8) = .empty;
            it = std.mem.tokenizeScalar(u8, i.relays, ',');
            while (it.next()) |one| try relays.append(a, one);
            for (relays.items) |one| relay.want(n, one);
            if (relays.items.len > 0) try setRelays(&p.relays, relays.items);
            p.door = i.token;
            p.next_try = 0;
            p.wait_ms = 5000;
            var space: ?[64]u8 = null;
            if (i.space) |s| {
                const id = try n.addSpace(s.key, s.name, null);
                space = sys.hex(id);
                const mine = n.findSpace(id).?;
                if (s.access) |k| mine.given = k;
                try rules.work(n, mine);
                try mail.learn(n, mine, .{ .name = i.chain_name, .day = i.day, .key = i.chain, .made = sys.now() });
                n.relay.stale = true;
            } else {
                p.token = i.token;
                p.intro = .{ .name = i.chain_name, .day = i.day, .key = i.chain };
                const s = try n.befriend(i.id);
                // They may have started over, and lost what they once made for us.
                for (s.chains.items) |*c| if (!c.mine) {
                    c.made = 0;
                };
                try mail.prepare(n, s);
                try mail.introduce(n, s);
            }
            n.save();
            for (n.peers.items) |peer| {
                n.sendTags(peer);
                try n.matchSpaces(peer);
            }
            relay.tick(n);
            try n.dialAll();
            n.emitState();
            return toJson(a, .{ .id = &sys.hex(i.id), .space = if (space) |*s| @as([]const u8, s) else null });
        }
        if (eql(cmd, "message")) { // open a direct conversation with somebody we share a server with
            const id = try sys.unhex(32, x.id);
            const fresh = if (n.people.get(id)) |p| !p.contact else true;
            const s = try n.befriend(id);
            try mail.prepare(n, s);
            if (fresh) try mail.introduce(n, s);
            n.save();
            for (n.peers.items) |peer| if (eql(&peer.id(), &id)) {
                n.sendTags(peer);
                try n.matchSpaces(peer);
            };
            n.emitState();
            return "{}";
        }
        if (eql(cmd, "retire")) {
            try n.learnRetired(n.me.id(), try names.retire(n.me.sign));
            return "{}";
        }
        if (eql(cmd, "status")) {
            if (!validStatus(x.value)) return error.BadStatus;
            n.status = try gpa.dupe(u8, x.value);
            n.save();
            for (n.peers.items) |p| if (p.ready and !p.network) send(p, .{ .t = "status", .status = n.status });
            n.emitState();
            return "{}";
        }
        if (eql(cmd, "address")) {
            if (x.value.len > 0) _ = try net.splitAddress(x.value);
            n.address = try gpa.dupe(u8, x.value);
            n.save();
            n.emitState();
            return "{}";
        }
        if (eql(cmd, "voice")) { // the channel to be in, or none
            n.voice = if (x.id.len > 0) try Room.init(try sys.unhex(32, x.space), x.id) else null;
            for (n.peers.items) |p| if (p.ready and !p.network) {
                n.sendVoice(p);
                screen.ask(n, p);
            };
            n.emitState();
            return "{}";
        }
        if (eql(cmd, "offer")) { // whether to relay for strangers
            relay.setOffer(n, eql(x.value, "on"));
            return "{}";
        }
        if (eql(cmd, "network")) return relay.describe(n, a);
        if (eql(cmd, "direct")) {
            const on = eql(x.value, "on");
            if (on == n.direct) return "{}";
            n.direct = on;
            n.save();
            // Everything we have now was made the other way.
            for (n.peers.items) |p| if (!p.network or p.link.outgoing) p.link.close();
            for (n.people.values()) |*p| p.next_try = 0;
            n.emitState();
            return "{}";
        }
        if (eql(cmd, "relay")) {
            (try relay.add(n, x.value)).hinted = false;
            relay.want(n, x.value);
            relay.tick(n);
            return "{}";
        }
        if (eql(cmd, "prefs")) {
            if (x.value.len > 1 << 20) return error.TooLong;
            gpa.free(n.prefs);
            n.prefs = try gpa.dupe(u8, x.value);
            n.save();
            return "{}";
        }
        return error.UnknownCommand;
    }

    fn reachable(n: *Node, a: Allocator) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        if (n.port == 0) return "";
        if (n.address.len > 0) try out.appendSlice(a, n.address);
        if (n.relay.public.len > 0) try out.print(a, "{s}{s}", .{ if (out.items.len > 0) "," else "", n.relay.public });
        const local = try net.localAddresses(a);
        for (local) |ip| try out.print(a, "{s}{s}:{d}", .{ if (out.items.len > 0) "," else "", ip, n.port });
        if (out.items.len == 0) try out.print(a, "127.0.0.1:{d}", .{n.port});
        return out.items;
    }
};

test "events are bound to their author, space and text" {
    const me: noise.Identity = try .fromSeed(@splat(4));
    const other: noise.Identity = try .fromSeed(@splat(5));
    const e = try Event.create(&me, @splat(1), 1000, "{\"t\":\"msg\"}");
    try e.check();
    var x = e;
    x.body = "{\"t\":\"mSg\"}";
    try std.testing.expectError(error.WrongId, x.check());
    x = e;
    x.author = other.id();
    x.id = Event.computeId(x.space, x.author, x.at, x.body);
    if (x.check()) |_| return error.TestUnexpectedResult else |_| {}
}

test "invites survive the trip and junk is refused" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const i: Invite = .{ .day = 20_000, .chain = @splat(7), .chain_name = @splat(4), .id = @splat(3), .token = @splat(9), .space = .{ .key = @splat(5), .name = "Night Shift", .access = @splat(6) }, .addresses = "10.0.0.2:47110,example.org:1", .relays = "relay.example.org:47110" };
    const code = try i.encode(a);
    const back = try Invite.decode(a, code);
    try std.testing.expectEqualStrings("Night Shift", back.space.?.name);
    try std.testing.expectEqual(i.day, back.day);
    try std.testing.expectEqual(i.chain, back.chain);
    try std.testing.expectEqual(i.chain_name, back.chain_name);
    try std.testing.expectEqual(@as(Hash, @splat(6)), back.space.?.access.?);
    try std.testing.expectEqualStrings(i.addresses, back.addresses);
    try std.testing.expectEqualStrings(i.relays, back.relays);
    for (0..code.len) |n| if (Invite.decode(a, code[0..n])) |cut| {
        // Cutting inside the address lists can still leave valid shorter ones.
        try std.testing.expect(cut.addresses.len + cut.relays.len < i.addresses.len + i.relays.len);
    } else |_| {};
    try std.testing.expectError(error.BadCode, Invite.decode(a, "quikk:????"));
}
