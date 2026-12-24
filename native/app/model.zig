//! What the screens show, worked out from everything the node has received. The result
//! depends only on the set of events, never on the order they arrived in, so everybody sees
//! the same thing. All of it comes from other computers, so nothing is trusted.
const std = @import("std");
const core = @import("core");
const names = core.names;
const pictures = @import("pictures.zig");
const Node = core.node.Node;
const gpa = std.heap.c_allocator;
pub const Hash = [32]u8;

pub const max_text = 4000;
pub const max_files = 6;
pub const max_name = 120;
pub const max_side = core.codec.max_side;

/// A picture or another file in a message. What is in it comes by itself, see core/files.zig.
pub const File = struct {
    id: Hash,
    name: []const u8,
    size: u32,
    /// Zero for everything but pictures.
    w: u16 = 0,
    h: u16 = 0,
};
const RawFile = struct { id: []const u8, name: []const u8 = "", size: u32 = 0, w: u16 = 0, h: u16 = 0 };
fn readFiles(a: std.mem.Allocator, raw: []const RawFile) ?[]const File {
    if (raw.len > max_files) return null;
    const out = a.alloc(File, raw.len) catch return null;
    for (out, raw) |*f, r| {
        if (!isText(r.name, 1, max_name, false) or r.size == 0 or r.size > core.files.max_size) return null;
        if ((r.w == 0) != (r.h == 0) or r.w > max_side or r.h > max_side) return null;
        f.* = .{ .id = core.sys.unhex(32, r.id) catch return null, .name = r.name, .size = r.size, .w = r.w, .h = r.h };
    }
    return out;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}
pub fn same(a: Hash, b: Hash) bool {
    return eql(&a, &b);
}

pub const Body = struct {
    t: enum { server, category, channel, profile, msg, edit, delete, react, pin, channel_edit, channel_delete },
    id: []const u8 = "",
    name: []const u8 = "",
    category: []const u8 = "",
    kind: enum { text, voice } = .text,
    bio: []const u8 = "",
    picture: []const u8 = "",
    text: []const u8 = "",
    files: []const File = &.{},
    channel: []const u8 = "",
    reply: ?Hash = null,
    target: Hash = @splat(0),
    emoji: []const u8 = "",
    on: bool = false,
    /// Seconds between two messages of one person.
    pause: u32 = 0,
};

/// The longest pause a channel can have, as on Discord.
pub const max_pause = 6 * 60 * 60;

const Raw = struct {
    t: []const u8,
    id: []const u8 = "",
    name: []const u8 = "",
    category: []const u8 = "",
    kind: []const u8 = "text",
    bio: []const u8 = "",
    picture: []const u8 = "",
    text: []const u8 = "",
    files: []const RawFile = &.{},
    channel: []const u8 = "",
    reply: ?[]const u8 = null,
    target: ?[]const u8 = null,
    emoji: []const u8 = "",
    on: bool = false,
    pause: u32 = 0,
};

fn isKey(s: []const u8) bool {
    if (s.len == 0 or s.len > 40) return false;
    for (s) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return false;
    return true;
}
/// Text without control characters that could upset the layout.
fn isText(s: []const u8, min: usize, max: usize, lines: bool) bool {
    if (s.len < min or s.len > max) return false;
    for (s) |c| if (c < ' ' and !(lines and (c == '\n' or c == '\t'))) return false;
    return true;
}

/// Checks a message body. Strings are kept in `a`.
pub fn readBody(a: std.mem.Allocator, json: []const u8) ?Body {
    const r = std.json.parseFromSliceLeaky(Raw, a, json, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch return null;
    const t = std.meta.stringToEnum(@FieldType(Body, "t"), r.t) orelse return null;
    var b: Body = .{ .t = t, .id = r.id, .name = r.name, .category = r.category, .bio = r.bio, .picture = if (r.picture.len <= pictures.max_text) r.picture else "", .text = r.text, .channel = r.channel, .emoji = r.emoji, .on = r.on, .pause = r.pause };
    if (r.target) |x| b.target = core.sys.unhex(32, x) catch return null;
    if (r.reply) |x| b.reply = core.sys.unhex(32, x) catch return null;
    if (t == .msg) b.files = readFiles(a, r.files) orelse return null;
    const ok = switch (t) {
        .server => isText(b.name, 1, 100, false),
        .category => isKey(b.id) and isText(b.name, 1, 100, false),
        .channel => blk: {
            b.kind = std.meta.stringToEnum(@FieldType(Body, "kind"), r.kind) orelse return null;
            break :blk isKey(b.id) and isKey(b.category) and isText(b.name, 1, 100, false);
        },
        .channel_edit => isKey(b.id) and isText(b.name, 1, 100, false) and b.pause <= max_pause,
        .channel_delete => isKey(b.id),
        .profile => names.valid(b.name) and isText(b.bio, 0, 480, false),
        .msg => isText(b.text, if (b.files.len > 0) 0 else 1, max_text, true) and (b.channel.len == 0 or isKey(b.channel)),
        .edit => r.target != null and isText(b.text, 1, max_text, true),
        .react => r.target != null and isText(b.emoji, 1, 32, false),
        .delete, .pin => r.target != null,
    };
    return if (ok) b else null;
}

pub const Reaction = struct { emoji: []const u8, users: std.ArrayList(Hash) = .empty };
pub const Message = struct {
    id: Hash,
    author: Hash,
    at: i64,
    text: []const u8,
    files: []const File = &.{},
    edited: i64 = 0,
    reply: ?Hash = null,
    pinned: bool = false,
    gone: bool = false,
    reactions: std.ArrayList(Reaction) = .empty,
    /// First of a run, so it shows the face and name.
    leads: bool = true,
    new_day: bool = false,
    day: i32 = 0,

    pub fn reacted(m: *const Message, emoji: []const u8, who: Hash) bool {
        for (m.reactions.items) |r| if (eql(r.emoji, emoji)) {
            for (r.users.items) |x| if (same(x, who)) return true;
        };
        return false;
    }
};
pub const Channel = struct { id: []const u8, name: []const u8, voice: bool, pause: u32 = 0, messages: []*Message = &.{} };
pub const Category = struct { id: []const u8, name: []const u8, channels: std.ArrayList(*Channel) = .empty };
pub const Gone = core.rules.Gone;
pub const Profile = struct { name: []const u8, bio: []const u8, picture: []const u8, at: i64 };

/// People whose messages we do not want to see.
pub var blocked: std.AutoArrayHashMapUnmanaged(Hash, void) = .empty;

/// How fast people may write in a channel, and when each of them last did.
const Pace = struct { pause: u32 = 0, last: std.AutoHashMapUnmanaged(Hash, i64) = .empty };

const Item = struct { id: Hash, author: Hash, at: i64, body: Body };

pub const Space = struct {
    id: Hash,
    peer: ?Hash,
    given_name: []const u8,
    items: std.ArrayList(Item) = .empty,
    keep: std.heap.ArenaAllocator = .init(gpa),
    stale: bool = true,

    // What the node says about who may be here.
    version: u32 = 0,
    /// The owner can prove it. Servers from before that have an owner in name only.
    proven: ?Hash = null,
    /// We were removed.
    outside: bool = false,
    gone: std.AutoArrayHashMapUnmanaged(Hash, Gone) = .empty,
    wiped: std.AutoArrayHashMapUnmanaged(Hash, i64) = .empty,

    // Everything below is rebuilt from `items`.
    view: std.heap.ArenaAllocator = .init(gpa),
    name: []const u8 = "",
    owner: ?Hash = null,
    categories: std.ArrayList(Category) = .empty,
    members: std.ArrayList(Hash) = .empty,
    direct: []*Message = &.{},
    profiles: std.AutoArrayHashMapUnmanaged(Hash, Profile) = .empty,
    paces: std.StringHashMapUnmanaged(Pace) = .empty,
    /// What the messages have with them, newest first, and what only deleted ones had.
    files: std.ArrayList(struct { author: Hash, file: File }) = .empty,
    dropped: std.ArrayList(Hash) = .empty,

    pub fn add(s: *Space, id: Hash, author: Hash, at: i64, json: []const u8) void {
        const body = readBody(s.keep.allocator(), json) orelse return;
        const item: Item = .{ .id = id, .author = author, .at = at, .body = body };
        var i = s.items.items.len;
        while (i > 0 and before(item, s.items.items[i - 1])) i -= 1;
        s.items.insert(gpa, i, item) catch return;
        s.stale = true;
    }
    fn before(a: Item, b: Item) bool {
        return if (a.at != b.at) a.at < b.at else std.mem.lessThan(u8, &a.id, &b.id);
    }

    pub fn channel(s: *const Space, id: []const u8) ?*Channel {
        for (s.categories.items) |c| for (c.channels.items) |ch| if (eql(ch.id, id)) return ch;
        return null;
    }
    /// Whether somebody runs this server, and can prove it.
    pub fn isBoss(s: *const Space, who: Hash) bool {
        return s.proven != null and same(s.proven.?, who);
    }
    /// How long somebody has to wait before they can write here again, in milliseconds.
    pub fn wait(s: *const Space, id: []const u8, who: Hash, now: i64) i64 {
        if (s.isBoss(who)) return 0;
        const p = s.paces.get(id) orelse return 0;
        const pause = @as(i64, p.pause) * 1000;
        const last = p.last.get(who) orelse return 0;
        return std.math.clamp(last +| pause -| now, 0, pause);
    }
    pub fn firstText(s: *const Space) ?*Channel {
        for (s.categories.items) |c| for (c.channels.items) |ch| if (!ch.voice) return ch;
        return null;
    }

    pub fn build(s: *Space) void {
        s.stale = false;
        _ = s.view.reset(.retain_capacity);
        const a = s.view.allocator();
        s.name = s.given_name;
        s.owner = null;
        s.categories = .empty;
        s.members = .empty;
        s.profiles = .empty;
        s.paces = .empty;
        s.direct = &.{};
        s.files = .empty;
        s.dropped = .empty;
        s.fold(a) catch {};
    }

    fn fold(s: *Space, a: std.mem.Allocator) !void {
        var found: std.AutoHashMapUnmanaged(Hash, *Message) = .empty;
        var lists: std.StringArrayHashMapUnmanaged(std.ArrayList(*Message)) = .empty;
        var members: std.AutoArrayHashMapUnmanaged(Hash, void) = .empty;
        s.owner = s.proven orelse for (s.items.items) |e| {
            if (e.body.t == .server) break e.author;
        } else null;
        // First what exists, then what changed it: clocks differ, so a reaction can be dated
        // before the message it belongs to.
        for (s.items.items) |e| if (e.body.t == .category) {
            for (s.categories.items) |c| {
                if (eql(c.id, e.body.id)) break;
            } else try s.categories.append(a, .{ .id = e.body.id, .name = e.body.name });
        };
        for (s.items.items) |e| {
            const b = e.body;
            const left = s.gone.get(e.author);
            if (left) |x| if (x.ban and e.at > x.at) continue;
            // Somebody kicked is back once they do something again.
            if (left == null or (!left.?.ban and e.at > left.?.at)) try members.put(a, e.author, {});
            switch (b.t) {
                .server => if (same(e.author, s.owner.?)) {
                    s.name = b.name;
                },
                .profile => try s.profiles.put(a, e.author, .{ .name = b.name, .bio = b.bio, .picture = b.picture, .at = e.at }),
                .channel => if (s.channel(b.id) == null) for (s.categories.items) |*c| if (eql(c.id, b.category)) {
                    const ch = try a.create(Channel);
                    ch.* = .{ .id = b.id, .name = b.name, .voice = b.kind == .voice };
                    try c.channels.append(a, ch);
                },
                // Kept by itself, since it can be dated before the channel.
                .channel_edit => if (s.isBoss(e.author)) {
                    (try s.paces.getOrPutValue(a, b.id, .{})).value_ptr.pause = b.pause;
                },
                .msg => {
                    if ((s.peer == null) != (b.channel.len > 0)) continue;
                    // Everybody leaves out the same messages, so writing with a changed app
                    // that does not wait gets nobody anywhere.
                    if (s.peer == null and !s.isBoss(e.author)) {
                        const pace = (try s.paces.getOrPutValue(a, b.channel, .{})).value_ptr;
                        const last = try pace.last.getOrPut(a, e.author);
                        if (last.found_existing and e.at -| last.value_ptr.* < @as(i64, pace.pause) * 1000) continue;
                        last.value_ptr.* = e.at;
                    }
                    if (blocked.contains(e.author)) continue;
                    if (s.wiped.get(e.author)) |until| if (e.at <= until) {
                        for (b.files) |f| try s.dropped.append(a, f.id);
                        continue;
                    };
                    const m = try a.create(Message);
                    m.* = .{ .id = e.id, .author = e.author, .at = e.at, .text = b.text, .files = b.files, .reply = b.reply };
                    const list = try lists.getOrPutValue(a, b.channel, .empty);
                    try list.value_ptr.append(a, m);
                    try found.put(a, e.id, m);
                },
                else => {},
            }
        }
        for (s.items.items) |e| if (e.body.t == .channel_edit and s.isBoss(e.author)) if (s.channel(e.body.id)) |ch| {
            ch.name = e.body.name;
            ch.pause = if (ch.voice) 0 else e.body.pause;
        };
        for (s.items.items) |e| if (e.body.t == .channel_delete and s.isBoss(e.author)) for (s.categories.items) |*c| {
            for (c.channels.items, 0..) |ch, i| if (eql(ch.id, e.body.id)) {
                _ = c.channels.orderedRemove(i);
                break;
            };
        };
        for (s.items.items) |e| {
            const b = e.body;
            const m = switch (b.t) {
                .edit, .delete, .react, .pin => found.get(b.target) orelse continue,
                else => continue,
            };
            if (blocked.contains(e.author)) continue;
            // Only the author may change a message, and the owner may delete any.
            const mine = same(m.author, e.author);
            const boss = s.isBoss(e.author);
            switch (b.t) {
                .edit => if (mine) {
                    m.text = b.text;
                    m.edited = e.at;
                },
                .delete => if (mine or boss) {
                    m.gone = true;
                },
                .pin => m.pinned = b.on,
                .react => try react(a, m, b.emoji, e.author, b.on),
                else => unreachable,
            }
        }
        for (lists.values()) |list| {
            var i = list.items.len;
            while (i > 0) {
                i -= 1;
                const m = list.items[i];
                for (m.files) |f| if (m.gone) try s.dropped.append(a, f.id) else try s.files.append(a, .{ .author = m.author, .file = f });
            }
        }
        for (lists.keys(), lists.values()) |key, *list| {
            const done = arrange(list.items);
            if (s.peer != null) s.direct = done else if (s.channel(key)) |ch| ch.messages = done;
        }
        s.members = .fromOwnedSlice(members.keys());
    }

    fn react(a: std.mem.Allocator, m: *Message, emoji: []const u8, who: Hash, on: bool) !void {
        const at = for (m.reactions.items, 0..) |r, i| {
            if (eql(r.emoji, emoji)) break i;
        } else blk: {
            if (!on) return;
            try m.reactions.append(a, .{ .emoji = emoji });
            break :blk m.reactions.items.len - 1;
        };
        const users = &m.reactions.items[at].users;
        const has = for (users.items, 0..) |x, i| {
            if (same(x, who)) break i;
        } else null;
        if (on and has == null) try users.append(a, who);
        if (!on) if (has) |i| {
            _ = users.orderedRemove(i);
        };
        if (users.items.len == 0) _ = m.reactions.orderedRemove(at);
    }

    /// Drops deleted messages and marks where runs and days begin.
    fn arrange(all: []*Message) []*Message {
        var n: usize = 0;
        for (all) |m| if (!m.gone) {
            all[n] = m;
            n += 1;
        };
        for (all[0..n], 0..) |m, i| {
            m.day = dayOf(m.at);
            const prev = if (i > 0) all[i - 1] else null;
            m.new_day = prev == null or prev.?.day != m.day;
            m.leads = m.new_day or m.reply != null or !same(prev.?.author, m.author) or m.at - prev.?.at > 7 * 60_000;
        }
        return all[0..n];
    }
};

/// Differs for every local day.
pub const dayOf = core.sys.localDay;

pub const Presence = enum { online, idle, busy, offline };
pub const Person = struct {
    id: Hash,
    name: []const u8 = "New person",
    number: names.Number = @splat('0'),
    /// How much of the number tells them apart from everybody else here. Zero until it is known.
    digits: u8 = 0,
    bio: []const u8 = "",
    picture: ?*const pictures.Picture = null,
    presence: Presence = .offline,
    voice: ?core.node.Room = null,
    /// Whether they show their screen.
    sharing: bool = false,
    camera: bool = false,
    muted: bool = false,
    deafened: bool = false,
    typing: ?core.node.Typing = null,
};

fn fresh(id: Hash) Person {
    const n = names.number(id) orelse return .{ .id = id };
    return .{ .id = id, .number = n, .digits = 4 };
}

/// Shows more of the number where two people would otherwise look the same.
fn tellApart(a: std.mem.Allocator, people: anytype) void {
    for ([_]u8{ 4, 8 }) |digits| {
        var taken: std.StringHashMapUnmanaged(*Person) = .empty;
        for (people) |p| {
            if (p.digits != digits) continue;
            const key = std.fmt.allocPrint(a, "{s}#{s}", .{ p.name, p.number[0..digits] }) catch return;
            for (key) |*ch| ch.* = std.ascii.toLower(ch.*);
            const got = taken.getOrPut(a, key) catch return;
            if (got.found_existing) {
                got.value_ptr.*.digits = digits + 4;
                p.digits = digits + 4;
            } else got.value_ptr.* = p;
        }
    }
}

test "people who look the same show more digits" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var all = [_]Person{
        .{ .id = @splat(1), .name = "Ana", .number = "042711112222".*, .digits = 4 },
        .{ .id = @splat(2), .name = "ana", .number = "042711113333".*, .digits = 4 },
        .{ .id = @splat(3), .name = "Ana", .number = "042799993333".*, .digits = 4 },
        .{ .id = @splat(4), .name = "Ben", .number = "042711112222".*, .digits = 4 },
        .{ .id = @splat(5), .name = "Ana" },
    };
    tellApart(arena.allocator(), &[_]*Person{ &all[0], &all[1], &all[2], &all[3], &all[4] });
    for (all, [_]u8{ 12, 12, 8, 4, 0 }) |p, want| try std.testing.expectEqual(want, p.digits);
}

pub const Model = struct {
    node: *Node,
    me: Hash,
    seen: usize = 0,
    spaces: std.ArrayList(*Space) = .empty,
    people: std.AutoHashMapUnmanaged(Hash, Person) = .empty,
    arena: std.heap.ArenaAllocator = .init(gpa),
    links: usize = 0,
    relays: usize = 0,
    port: u16 = 0,
    hidden: bool = true,
    offer: ?bool = null,
    reach: @FieldType(core.relay.State, "reach") = .unknown,
    guests: usize = 0,

    /// Everybody in a voice channel, ourselves first.
    pub fn inVoice(m: *const Model, a: std.mem.Allocator, room: core.node.Room) []Person {
        var out: std.ArrayList(Person) = .empty;
        var it = m.people.valueIterator();
        while (it.next()) |p| if (p.voice) |v| if (v.eql(room)) out.append(a, p.*) catch break;
        const before = struct {
            fn before(me: Hash, x: Person, y: Person) bool {
                if (same(x.id, me) or same(y.id, me)) return same(x.id, me) and !same(y.id, me);
                return switch (std.ascii.orderIgnoreCase(x.name, y.name)) {
                    .lt => true,
                    .gt => false,
                    .eq => std.mem.lessThan(u8, &x.id, &y.id),
                };
            }
        }.before;
        std.mem.sort(Person, out.items, m.me, before);
        return out.items;
    }

    pub fn space(m: *const Model, id: Hash) ?*Space {
        for (m.spaces.items) |s| if (same(s.id, id)) return s;
        return null;
    }
    pub fn direct(m: *const Model, peer: Hash) ?*Space {
        for (m.spaces.items) |s| if (s.peer) |p| if (same(p, peer)) return s;
        return null;
    }
    pub fn person(m: *const Model, id: Hash) Person {
        return m.people.get(id) orelse fresh(id);
    }

    /// Takes in whatever changed in the node.
    pub fn sync(m: *Model, my_name: []const u8, my_bio: []const u8, my_picture: []const u8) void {
        const n = m.node;
        n.lock.lock();
        defer n.lock.unlock();
        _ = m.arena.reset(.retain_capacity);
        const a = m.arena.allocator();
        for (n.spaces.items) |s| if (m.space(s.id) == null) {
            const mine = gpa.create(Space) catch return;
            mine.* = .{ .id = s.id, .peer = s.peer, .given_name = gpa.dupe(u8, s.name) catch return };
            m.spaces.append(gpa, mine) catch return;
            // A server we left and came back to: what we have of it is not news.
            for (n.events.items[0..m.seen]) |e| if (same(e.space, s.id)) mine.add(e.id, e.author, e.at, e.body);
        };
        // Servers we left.
        var k: usize = 0;
        while (k < m.spaces.items.len) {
            const s = m.spaces.items[k];
            const there = n.findSpace(s.id) orelse {
                _ = m.spaces.orderedRemove(k);
                s.keep.deinit();
                s.view.deinit();
                s.items.deinit(gpa);
                s.gone.deinit(gpa);
                s.wiped.deinit(gpa);
                gpa.destroy(s);
                continue;
            };
            k += 1;
            if (there.rules.version == s.version) continue;
            s.version = there.rules.version;
            s.proven = there.rules.owner;
            s.outside = there.rules.outside;
            s.gone.deinit(gpa);
            s.wiped.deinit(gpa);
            s.gone = there.rules.gone.clone(gpa) catch .empty;
            s.wiped = there.rules.wiped.clone(gpa) catch .empty;
            s.stale = true;
        }
        for (n.events.items[m.seen..]) |e| if (m.space(e.space)) |s| s.add(e.id, e.author, e.at, e.body);
        m.seen = n.events.items.len;
        for (m.spaces.items) |s| if (s.stale) s.build();

        m.people = .empty;
        pictures.tidy();
        var newest: std.AutoHashMapUnmanaged(Hash, i64) = .empty;
        const get = struct {
            fn get(model: *Model, al: std.mem.Allocator, id: Hash) *Person {
                const got = model.people.getOrPut(al, id) catch unreachable;
                if (!got.found_existing) got.value_ptr.* = fresh(id);
                return got.value_ptr;
            }
        }.get;
        for (m.spaces.items) |s| {
            if (s.peer) |p| _ = get(m, a, p);
            for (s.members.items) |x| _ = get(m, a, x);
            for (s.profiles.keys(), s.profiles.values()) |id, p| {
                const at = newest.getOrPutValue(a, id, -1) catch return;
                if (p.at <= at.value_ptr.*) continue;
                at.value_ptr.* = p.at;
                const who = get(m, a, id);
                who.name = p.name;
                who.bio = p.bio;
                who.picture = if (blocked.contains(id)) null else pictures.get(p.picture);
            }
        }
        const me = get(m, a, m.me);
        me.name = if (my_name.len > 0) a.dupe(u8, my_name) catch "" else "You";
        me.bio = a.dupe(u8, my_bio) catch "";
        me.picture = pictures.get(my_picture);
        me.presence = std.meta.stringToEnum(Presence, n.status) orelse .online;
        for (n.peers.items) |p| if (p.ready and p.shared.items.len > 0) {
            const who = get(m, a, p.link.session.peer);
            who.presence = std.meta.stringToEnum(Presence, p.status) orelse .online;
            if (p.voice) |v| who.voice = v;
            who.sharing = p.views[0].sharing;
            who.camera = p.views[1].sharing;
            who.muted = p.muted;
            who.deafened = p.deafened;
            who.typing = p.typing;
        };
        get(m, a, m.me).voice = n.voice;
        get(m, a, m.me).sharing = n.sharing[0];
        get(m, a, m.me).camera = n.sharing[1];
        get(m, a, m.me).muted = n.muted;
        get(m, a, m.me).deafened = n.deafened;
        m.hidden = !n.direct;
        m.offer = n.relay.offer;
        m.reach = n.relay.reach;
        m.guests = core.relay.guests(n);
        var everybody: std.ArrayList(*Person) = .empty;
        var it = m.people.valueIterator();
        while (it.next()) |p| everybody.append(a, p) catch return;
        tellApart(a, everybody.items);
        m.links = n.linkCount(false);
        m.relays = n.linkCount(true);
        m.port = n.port;
    }
};

// ---------------------------------------------------------------- tests

const testing = std.testing;
fn h(n: u8) Hash {
    var out: Hash = @splat(0);
    out[31] = n;
    return out;
}
const Say = struct { id: Hash, author: Hash, at: i64, json: []const u8 };
fn text32(comptime n: u8) []const u8 {
    return comptime blk: {
        const x = std.fmt.bytesToHex(h(n), .lower);
        break :blk &x;
    };
}
const setup = [_]Say{
    .{ .id = h(1), .author = h(202), .at = 1, .json = "{\"t\":\"server\",\"name\":\"Sketch Club\"}" },
    .{ .id = h(2), .author = h(202), .at = 2, .json = "{\"t\":\"category\",\"id\":\"c1\",\"name\":\"Text\"}" },
    .{ .id = h(3), .author = h(202), .at = 3, .json = "{\"t\":\"channel\",\"id\":\"general\",\"category\":\"c1\",\"name\":\"general\",\"kind\":\"text\"}" },
    .{ .id = h(4), .author = h(201), .at = 10, .json = "{\"t\":\"msg\",\"channel\":\"general\",\"text\":\"original\"}" },
    // Dated before the message because this clock is behind.
    .{ .id = h(5), .author = h(202), .at = 9, .json = "{\"t\":\"react\",\"target\":\"" ++ text32(4) ++ "\",\"emoji\":\"x\",\"on\":true}" },
    .{ .id = h(6), .author = h(202), .at = 11, .json = "{\"t\":\"react\",\"target\":\"" ++ text32(4) ++ "\",\"emoji\":\"x\",\"on\":true}" },
    .{ .id = h(7), .author = h(202), .at = 12, .json = "{\"t\":\"edit\",\"target\":\"" ++ text32(4) ++ "\",\"text\":\"forged\"}" },
    .{ .id = h(8), .author = h(202), .at = 13, .json = "{\"t\":\"delete\",\"target\":\"" ++ text32(4) ++ "\"}" },
    .{ .id = h(9), .author = h(201), .at = 14, .json = "{\"t\":\"server\",\"name\":\"Taken over\"}" },
};

test "a server looks the same in any arrival order, and only authors change messages" {
    for (0..setup.len) |turn| {
        var s: Space = .{ .id = h(0), .peer = null, .given_name = "Invited name" };
        for (0..setup.len) |i| {
            const e = setup[(i * 4 + turn) % setup.len];
            s.add(e.id, e.author, e.at, e.json);
        }
        s.build();
        try testing.expectEqualStrings("Sketch Club", s.name);
        const list = s.channel("general").?.messages;
        try testing.expectEqual(1, list.len);
        try testing.expectEqualStrings("original", list[0].text);
        try testing.expectEqual(1, list[0].reactions.items.len);
        try testing.expectEqual(1, list[0].reactions.items[0].users.items.len);
        s.add(h(20), h(201), 20, "{\"t\":\"edit\",\"target\":\"" ++ comptime text32(4) ++ "\",\"text\":\"better\"}");
        s.build();
        try testing.expectEqualStrings("better", s.channel("general").?.messages[0].text);
        s.add(h(21), h(201), 21, "{\"t\":\"delete\",\"target\":\"" ++ comptime text32(4) ++ "\"}");
        s.build();
        try testing.expectEqual(0, s.channel("general").?.messages.len);
    }
}

const tools = [_]Say{
    .{ .id = h(1), .author = h(202), .at = 1000, .json = "{\"t\":\"server\",\"name\":\"Sketch Club\"}" },
    .{ .id = h(2), .author = h(202), .at = 2000, .json = "{\"t\":\"category\",\"id\":\"c1\",\"name\":\"Text\"}" },
    .{ .id = h(3), .author = h(202), .at = 3000, .json = "{\"t\":\"channel\",\"id\":\"a\",\"category\":\"c1\",\"name\":\"general\",\"kind\":\"text\"}" },
    .{ .id = h(4), .author = h(202), .at = 4000, .json = "{\"t\":\"channel\",\"id\":\"b\",\"category\":\"c1\",\"name\":\"old\",\"kind\":\"text\"}" },
    // Fast, but from before there was a pause.
    .{ .id = h(5), .author = h(201), .at = 5000, .json = "{\"t\":\"msg\",\"channel\":\"a\",\"text\":\"1\"}" },
    .{ .id = h(6), .author = h(201), .at = 5100, .json = "{\"t\":\"msg\",\"channel\":\"a\",\"text\":\"2\"}" },
    .{ .id = h(7), .author = h(202), .at = 6000, .json = "{\"t\":\"channel_edit\",\"id\":\"a\",\"name\":\"lobby\",\"pause\":10}" },
    .{ .id = h(8), .author = h(201), .at = 20000, .json = "{\"t\":\"msg\",\"channel\":\"a\",\"text\":\"3\"}" },
    .{ .id = h(9), .author = h(201), .at = 25000, .json = "{\"t\":\"msg\",\"channel\":\"a\",\"text\":\"too soon\"}" },
    // What was left out does not make the wait longer.
    .{ .id = h(10), .author = h(201), .at = 30000, .json = "{\"t\":\"msg\",\"channel\":\"a\",\"text\":\"4\"}" },
    .{ .id = h(11), .author = h(203), .at = 30001, .json = "{\"t\":\"msg\",\"channel\":\"a\",\"text\":\"5\"}" },
    .{ .id = h(12), .author = h(202), .at = 30002, .json = "{\"t\":\"msg\",\"channel\":\"a\",\"text\":\"6\"}" },
    .{ .id = h(13), .author = h(202), .at = 30003, .json = "{\"t\":\"msg\",\"channel\":\"a\",\"text\":\"7\"}" },
    // Only the owner may do any of this.
    .{ .id = h(14), .author = h(201), .at = 31000, .json = "{\"t\":\"channel_edit\",\"id\":\"a\",\"name\":\"mine\",\"pause\":0}" },
    .{ .id = h(15), .author = h(201), .at = 32000, .json = "{\"t\":\"channel_delete\",\"id\":\"a\"}" },
    .{ .id = h(16), .author = h(202), .at = 33000, .json = "{\"t\":\"channel_delete\",\"id\":\"b\"}" },
};

test "the owner can rename, slow down and delete channels" {
    for (0..tools.len) |turn| {
        var s: Space = .{ .id = h(0), .peer = null, .given_name = "", .proven = h(202) };
        for (0..tools.len) |i| {
            const e = tools[(i * 5 + turn) % tools.len];
            s.add(e.id, e.author, e.at, e.json);
        }
        s.build();
        try testing.expectEqual(1, s.categories.items[0].channels.items.len);
        const ch = s.channel("a").?;
        try testing.expectEqualStrings("lobby", ch.name);
        try testing.expectEqual(10, ch.pause);
        try testing.expectEqual(7, ch.messages.len);
        for (ch.messages, "1234567") |m, want| try testing.expectEqualStrings(&.{want}, m.text);
        try testing.expectEqual(4000, s.wait("a", h(201), 36000));
        try testing.expectEqual(0, s.wait("a", h(201), 40000));
        try testing.expectEqual(0, s.wait("a", h(202), 30004));
        try testing.expectEqual(0, s.wait("b", h(201), 30004));
        // Without proof nobody is the owner.
        s.proven = null;
        s.build();
        try testing.expectEqual(2, s.categories.items[0].channels.items.len);
        try testing.expectEqualStrings("general", s.channel("a").?.name);
    }
}

test "malformed bodies are ignored" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "", "null", "[]", "{\"t\":\"msg\"}", "{\"t\":\"msg\",\"text\":5}", "{\"t\":\"msg\",\"text\":\"a\",\"channel\":\"../x\"}", "{\"t\":\"edit\",\"target\":\"1\",\"text\":\"a\"}", "{\"t\":\"zzz\"}", "{\"t\":\"channel_edit\",\"id\":\"a\",\"name\":\"x\",\"pause\":21601}", "{\"t\":\"channel_edit\",\"id\":\"a\",\"name\":\"x\",\"pause\":-1}", "{\"t\":\"channel_edit\",\"id\":\"a\"}", "{\"t\":\"channel_delete\"}", "{\"t\":\"profile\",\"name\":\"a b\",\"bio\":\"\"}", "{\"t\":\"msg\",\"text\":\"a\\u0007\"}" }) |bad|
        try testing.expect(readBody(arena.allocator(), bad) == null);
    const long = "{\"t\":\"msg\",\"text\":\"" ++ @as([5000]u8, @splat('a')) ++ "\"}";
    try testing.expect(readBody(arena.allocator(), long) == null);
}
