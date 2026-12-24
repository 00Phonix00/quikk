//! What the app is showing right now, and everything a person can do in it.
const std = @import("std");
const core = @import("core");
const husk = @import("husk");
const models = @import("model.zig");
const kit = @import("kit.zig");
const markdown = @import("markdown.zig");
const views = @import("views.zig");
const call = @import("call.zig");
const chat = @import("chat.zig");
const dialogs = @import("dialogs.zig");
const pages = @import("settings.zig");
const sound = @import("sound.zig");
pub const sounds = @import("sounds.zig");
const menu = @import("menu.zig");
const share = @import("share.zig");
const pictures = @import("pictures.zig");
pub const files = @import("files.zig");
const gpa = std.heap.c_allocator;
const Ui = kit.Ui;
const Buffer = kit.Buffer;
pub const Hash = models.Hash;
const same = models.same;

pub var node: *core.node.Node = undefined;
pub var model: models.Model = undefined;
/// Lives until the next picture.
var frame: std.heap.ArenaAllocator = .init(gpa);
pub fn arena() std.mem.Allocator {
    return frame.allocator();
}

/// Set from any thread when the node has news.
var stale: std.atomic.Value(bool) = .init(true);
pub fn news(_: []const u8) void {
    stale.store(true, .release);
    husk.redraw();
}

/// A conversation: with one person, or a channel of a server.
pub const Place = struct {
    peer: ?Hash = null,
    space: Hash = @splat(0),
    id: [40]u8 = @splat(0),
    len: u8 = 0,

    pub fn direct(peer: Hash) Place {
        return .{ .peer = peer };
    }
    pub fn channel(space: Hash, id: []const u8) Place {
        var p: Place = .{ .space = space, .len = @intCast(@min(id.len, 40)) };
        @memcpy(p.id[0..p.len], id[0..p.len]);
        return p;
    }
    pub fn name(p: *const Place) []const u8 {
        return p.id[0..p.len];
    }
    pub fn key(p: *const Place) []const u8 {
        const hex = std.fmt.bytesToHex(p.peer orelse p.space, .lower);
        return (if (p.peer != null) std.fmt.allocPrint(arena(), "dm:{s}", .{&hex}) else std.fmt.allocPrint(arena(), "{s}.{s}", .{ &hex, p.name() })) catch "";
    }
    pub fn eql(a: *const Place, b: Place) bool {
        if (a.peer) |x| return if (b.peer) |y| same(x, y) else false;
        return b.peer == null and same(a.space, b.space) and std.mem.eql(u8, a.name(), b.name());
    }
};

pub const Popover = struct {
    pub const Kind = union(enum) { profile: Hash, emoji: ?Hash, search, pins, menu: menu.Target };
    kind: Kind,
    anchor: kit.Rect,
    fresh: bool = true,
};
pub const Dialog = union(enum) { welcome, restore, unlock, relay, switcher, friend, server, invite: Hash, banned: Hash, leave: Hash, remove: struct { space: Hash, who: Hash, ban: bool }, channel: struct { space: Hash, category: []const u8 }, edit_channel: Place, delete_channel: Place, updates, words, picture: models.File };

pub var server: ?Hash = null;
pub var place: ?Place = null;
pub var last_place: std.AutoHashMapUnmanaged(Hash, Place) = .empty;
pub var popover: ?Popover = null;
pub var dialog: ?Dialog = null;
/// The open section of the settings, which take the place of the conversation.
pub var settings: ?pages.Section = null;
pub var notice: []const u8 = "";
pub var members_open = true;
pub var collapsed: std.AutoHashMapUnmanaged(u64, void) = .empty;
pub var voice: ?Place = null;
pub var muted = false;
pub var deafened = false;
pub var reply_to: ?Hash = null;
pub var editing: ?Hash = null;
/// Where unread messages began when the conversation was opened.
pub var opened_at: i64 = 0;
var drafts: std.StringHashMapUnmanaged(*Buffer) = .empty;

pub var my_name: []const u8 = "";
pub var my_bio: []const u8 = "";
pub var my_picture: []const u8 = "";
pub var light = false;
/// Whether Quikk keeps itself up to date. Null until somebody has said.
pub var updates: ?bool = null;
var last_read: std.StringArrayHashMapUnmanaged(i64) = .empty;
var opened: std.AutoArrayHashMapUnmanaged(Hash, void) = .empty;

// ---------------------------------------------------------------- start and drawing

const Prefs = struct {
    theme: []const u8 = "dark",
    name: []const u8 = "",
    bio: []const u8 = "",
    picture: []const u8 = "",
    sounds: []const u8 = "normal",
    updates: ?bool = null,
    lastRead: std.json.ArrayHashMap(i64) = .{},
    opened: []const []const u8 = &.{},
    blocked: []const []const u8 = &.{},
    notices: []const u8 = "all",
    microphone: []const u8 = "",
    speakers: []const u8 = "",
    /// The key to hold while talking, if there is one.
    talk: []const u8 = "",
    /// How loud some people are for us, in percent.
    volumes: std.json.ArrayHashMap(u16) = .{},
};

/// Before we know whose files these are, there is no node.
pub var gate: enum { open, new, locked } = .open;
pub var folder: []const u8 = "";
/// Whether the system keeps the key for us.
pub var in_keychain = false;

/// Finds out who uses this computer. Never makes a new account where there is one already.
pub fn begin(dir: []const u8) !void {
    folder = dir;
    try core.keys.claim(dir);
    core.names.ready = news;
    switch (try core.keys.find(dir, husk.secrets.store())) {
        .key => |key| try enter(key),
        .locked => {
            gate = .locked;
            dialogs.open(.unlock);
        },
        .nobody => newcomer(),
    }
}
/// A key of their own, which is only kept once they choose a name.
fn newcomer() void {
    gate = .new;
    fresh_key = core.sys.randomBytes(32);
    model = .{ .node = undefined, .me = (core.noise.Identity.fromSeed(fresh_key) catch unreachable).id() };
    _ = core.names.numberNow(model.me) catch {};
    dialogs.open(.welcome);
}
var fresh_key: Hash = undefined;
fn enter(key: Hash) !void {
    const n = try core.node.Node.start(.{ .dir = folder, .seed = key, .emit = news, .hear = hear, .see = share.see });
    in_keychain = !core.keys.inFile(folder);
    gate = .open;
    dialog = null;
    start(n);
}
fn keepAndEnter(key: Hash) !void {
    _ = try core.keys.keep(folder, husk.secrets.store(), key);
    try enter(key);
}

/// Somebody new. Returns what went wrong, if anything did.
pub fn join(name: []const u8) ?[]const u8 {
    // Of its own, since the field it was typed in is cleared when pages change.
    my_name = gpa.dupe(u8, name) catch return explain(error.OutOfMemory);
    keepAndEnter(fresh_key) catch |e| {
        my_name = "";
        return explain(e);
    };
    setProfile(my_name, my_bio);
    return null;
}
/// Somebody who has been here before, on another computer. The file is optional.
pub fn restore(typed: []const u8, file: []const u8) ?[]const u8 {
    tryRestore(typed, file) catch |e| return explain(e);
    return null;
}
fn tryRestore(typed: []const u8, file: []const u8) !void {
    const key = try core.words.read(typed).key();
    if (file.len > 0) {
        var a: std.heap.ArenaAllocator = .init(gpa);
        defer a.deinit();
        try core.keys.restore(folder, key, try core.keys.readBackup(a.allocator(), file, key));
    }
    try keepAndEnter(key);
}
/// Opens the files that are here with the words. With none, asks the keychain again.
pub fn unlock(typed: ?[]const u8) ?[]const u8 {
    tryUnlock(typed) catch |e| return explain(e);
    return null;
}
fn tryUnlock(typed: ?[]const u8) !void {
    const words = typed orelse switch (try core.keys.find(folder, husk.secrets.store())) {
        .key => |key| return enter(key),
        else => return error.StillLocked,
    };
    const key = try core.words.read(words).key();
    if (!try core.keys.fits(folder, key)) return error.SomebodyElse;
    try keepAndEnter(key);
}
/// Leaves the files that are here, and begins with a new account.
pub fn startOver() ?[]const u8 {
    core.keys.setAside(folder) catch |e| return explain(e);
    newcomer();
    return null;
}

fn start(n: *core.node.Node) void {
    node = n;
    model = .{ .node = n, .me = n.me.id() };
    stale.store(true, .release);
    _ = core.names.numberNow(model.me) catch {};
    if (std.json.parseFromSlice(Prefs, gpa, n.prefs, .{ .ignore_unknown_fields = true, .allocate = .alloc_always })) |parsed| {
        const p = parsed.value; // kept for good
        light = std.mem.eql(u8, p.theme, "light");
        sounds.volume = std.meta.stringToEnum(sounds.Volume, p.sounds) orelse .normal;
        if (core.names.valid(p.name)) my_name = p.name;
        my_bio = p.bio;
        my_picture = p.picture;
        updates = p.updates;
        last_read = p.lastRead.map;
        for (p.opened) |x| opened.put(gpa, core.sys.unhex(32, x) catch continue, {}) catch {};
        for (p.blocked) |x| models.blocked.put(gpa, core.sys.unhex(32, x) catch continue, {}) catch {};
        sounds.notices = std.meta.stringToEnum(sounds.Notices, p.notices) orelse .all;
        sound.audio.microphone = p.microphone;
        sound.audio.speakers = p.speakers;
        setTalk(std.meta.stringToEnum(husk.held.Key, p.talk));
        hushBlocked();
        var it = p.volumes.map.iterator();
        while (it.next()) |v| {
            const who = core.sys.unhex(32, v.key_ptr.*) catch continue;
            volumes.put(gpa, who, @min(200, v.value_ptr.*)) catch continue;
            sound.setGain(who, @as(f32, @floatFromInt(@min(200, v.value_ptr.*))) / 100);
        }
    } else |_| {}
    core.update.changed = &husk.redraw;
    obstacle = core.update.obstacle();
    if (updates == true and obstacle == null) core.update.set(true, 0);
    if (my_name.len == 0) dialogs.open(.welcome);
}

fn save() void {
    const a = arena();
    var ids: std.ArrayList([]const u8) = .empty;
    for (opened.keys()) |k| ids.append(a, a.dupe(u8, &std.fmt.bytesToHex(k, .lower)) catch return) catch return;
    var no: std.ArrayList([]const u8) = .empty;
    for (models.blocked.keys()) |k| no.append(a, hexOf(k)) catch return;
    var loud: std.StringArrayHashMapUnmanaged(u16) = .empty;
    for (volumes.keys(), volumes.values()) |k, v| loud.put(a, hexOf(k), v) catch return;
    const p: Prefs = .{ .blocked = no.items, .volumes = .{ .map = loud }, .notices = @tagName(sounds.notices), .microphone = sound.audio.microphone, .speakers = sound.audio.speakers, .talk = if (talkKey()) |k| @tagName(k) else "", .theme = if (light) "light" else "dark", .name = my_name, .bio = my_bio, .picture = my_picture, .sounds = @tagName(sounds.volume), .updates = updates, .lastRead = .{ .map = last_read }, .opened = ids.items };
    _ = run("prefs", .{ .value = json(p) });
}

var theme_shown: ?bool = null;
/// Asked once per start, until there is an answer.
var asked_to_relay = false;

/// Offers to help others connect, once we know this computer can.
fn maybeAsk() void {
    if (updates == null and obstacle == null and my_name.len > 0 and settings == null and !covered() and !writing()) return dialogs.open(.updates);
    if (asked_to_relay or model.offer != null or model.reach != .open or my_name.len == 0 or settings != null or covered()) return;
    if (writing()) return;
    asked_to_relay = true;
    dialogs.open(.relay);
}
/// Nobody is asked anything in the middle of a sentence.
fn writing() bool {
    const p = place orelse return false;
    const d = drafts.get(p.key()) orelse return false;
    return d.items.len > 0;
}
/// Why this copy of Quikk can't replace itself, if it can't.
pub var obstacle: ?anyerror = null;
pub fn setUpdates(on: bool) void {
    updates = on;
    core.update.set(on, 0);
    save();
}
/// Closes Quikk and opens the version that was installed.
pub fn restart() void {
    core.update.startAgain() catch |e| {
        notice = explain(e);
        return;
    };
    std.process.exit(0);
}
pub fn setRelaying(on: bool) void {
    _ = run("offer", .{ .value = if (on) "on" else "off" });
}

pub fn draw(u: *Ui) void {
    _ = frame.reset(.{ .retain_with_limit = 256 << 10 });
    if (gate == .open) {
        if (stale.swap(false, .acq_rel)) sync();
        share.settle();
        sounds.settle();
        maybeAsk();
    }
    if (theme_shown != light) {
        kit.useTheme(u, light);
        husk.setTheme(light, kit.c.rail);
        theme_shown = light;
    }
    if (gate == .open and u.is("findChat:")) {
        if (dialog != null and dialog.? == .switcher) closeDialog(u) else dialogs.open(.switcher);
    }
    if (popover != null and u.is("cancelOperation:")) closePopover(u);
    if (dialog != null and gate == .open and u.is("cancelOperation:")) closeDialog(u);
    if (settings != null and u.is("cancelOperation:")) pages.close(u);

    call.settle();
    if (call.full and u.is("cancelOperation:")) call.setFull(false);

    u.c.rect(.{ .x = 0, .y = 0, .w = u.w, .h = u.h }, kit.c.main);
    if (call.full) views.main(u, .{ .x = 0, .y = 0, .w = u.w, .h = u.h }) else {
        views.rail(u, .{ .x = 0, .y = 0, .w = 76, .h = u.h });
        views.sidebar(u, .{ .x = 76, .y = 0, .w = 256, .h = u.h });
        views.main(u, .{ .x = 332, .y = 0, .w = u.w - 332, .h = u.h });
    }
    if (popover != null) dialogs.drawPopover(u);
    if (dialog != null) dialogs.draw(u);
    if (notice.len > 0) dialogs.drawNotice(u);
    // The click is over.
    if (u.released) just_closed = null;
}

/// Whether anything is open above the page.
pub fn covered() bool {
    return popover != null or dialog != null;
}
/// The one that closed because the mouse button went down somewhere else.
var just_closed: ?Popover = null;
pub fn pressOutside(u: *Ui) void {
    just_closed = popover;
    closePopover(u);
}
/// Opens something small beside what was clicked, or closes it if it was open.
pub fn pop(kind: Popover.Kind, anchor: kit.Rect) void {
    if (just_closed) |x| if (std.meta.eql(x.kind, kind) and std.meta.eql(x.anchor, anchor)) return;
    popover = .{ .kind = kind, .anchor = anchor };
}
pub fn closePopover(u: *Ui) void {
    popover = null;
    u.focus = 0;
}
pub fn closeDialog(u: *Ui) void {
    // Closing it is an answer too, so that nobody is asked twice.
    if (dialog != null and dialog.? == .updates and updates == null) setUpdates(false);
    dialog = null;
    u.focus = 0;
}

fn sync() void {
    model.sync(my_name, my_bio, my_picture);
    sounds.listen();
    files.sync();
    chat.forget();
    if (server) |s| if (model.space(s) == null) openHome();
    if (voice) |v| if (model.space(v.space)) |s| {
        if (s.outside or s.channel(v.name()) == null) leaveVoice();
    } else leaveVoice();
    // The channel we were in was deleted.
    if (place != null and place.?.peer == null and server != null and channelHere() == null) place = null;
    // Being in a space means introducing yourself in it.
    if (my_name.len > 0) for (model.spaces.items) |s| {
        if (s.outside) continue;
        const known = s.profiles.get(model.me);
        const back = if (s.gone.get(model.me)) |x| known != null and known.?.at <= x.at else false;
        if (known == null or back or !std.mem.eql(u8, known.?.name, my_name) or !std.mem.eql(u8, known.?.bio, my_bio) or !std.mem.eql(u8, known.?.picture, my_picture))
            _ = post(s.id, .{ .t = "profile", .name = my_name, .bio = my_bio, .picture = if (my_picture.len > 0) @as(?[]const u8, my_picture) else null });
    };
    // A server that just finished loading opens on its first channel.
    if (server != null and place == null) {
        const kept = settings;
        openServer(server.?);
        settings = kept;
    }
}

// ---------------------------------------------------------------- asking the node

pub fn json(v: anytype) []const u8 {
    return std.json.Stringify.valueAlloc(arena(), v, .{ .emit_null_optional_fields = false }) catch "{}";
}

pub fn explain(e: anyerror) []const u8 {
    return switch (e) {
        error.BadCode => "That code is not complete. Copy all of it and try again.",
        error.ThatIsYou => "That is your own code. Send it to somebody else.",
        error.BadHandle => "Use 2 to 20 letters, numbers or underscores.",
        error.HandleTaken => "Somebody already has that name and number.",
        error.BadAddress => "Write it like example.org:47110.",
        error.Removed => "You are no longer in this server.",
        error.NotInstalled => "This copy of Quikk can't update itself. Get new versions from the download page.",
        error.NotMoved => "Move Quikk to your Applications folder first, then open it from there.",
        error.NotAllowed => "Quikk may not replace itself where it is. " ++ if (@import("builtin").os.tag == .macos) "Move it to your Applications folder, or allow it in System Settings, under Privacy & Security, App Management." else "Move it to a folder of your own.",
        error.NotSigned, error.BadNews, error.WrongFile, error.NoKey => "The update did not match its signature, so it was not installed.",
        error.DoesNotRun => "The new version does not start on this computer, so you still have the one from before.",
        error.NotForThisSystem => "There is no new version for this kind of computer.",
        error.NotTheOwner => "Only the owner can do that.",
        error.TooLong => "That is too long to send.",
        error.UnknownWord => "One of these is not a recovery word. Check the spelling.",
        error.WordsMissing => "Enter all 24 words, in order.",
        error.WordsDoNotFit => "These words don't belong together. One may be wrong, or two may be swapped.",
        error.SomebodyElse => "These words are for another account.",
        error.StillLocked => "The key is still not there.",
        error.NotABackup => "That file is not a Quikk backup.",
        error.NotYourBackup => "These words don't open that backup.",
        error.DamagedBackup => "That backup is damaged, so nothing was restored.",
        error.NoBackup => "That file can't be opened.",
        error.OpenFailed, error.WriteFailed, error.RenameFailed => "The file could not be written. Check that there is space and that you may write there.",
        error.NobodyToAsk => "Quikk is still missing something from this server. Try again when somebody else from it is online.",
        error.NoRelay => "No relay is connected, so friends could not reach you. Add one in Settings, or connect directly there.",
        else => std.fmt.allocPrint(gpa, "Something went wrong ({t}).", .{e}) catch "Something went wrong.",
    };
}

pub fn ask(command: []const u8, args: anytype) ![]const u8 {
    return node.call(arena(), command, json(args));
}

/// Like `ask`, but shows any problem in the notice bar.
pub fn run(command: []const u8, args: anytype) ?[]const u8 {
    return ask(command, args) catch |e| {
        notice = explain(e);
        return null;
    };
}

pub fn post(space: Hash, content: anytype) bool {
    return run("post", .{ .space = &std.fmt.bytesToHex(space, .lower), .body = json(content) }) != null;
}

fn postHere(content: anytype) bool {
    const s = here() orelse return false;
    return post(s.id, content);
}
fn hexOf(h: Hash) []const u8 {
    return arena().dupe(u8, &std.fmt.bytesToHex(h, .lower)) catch "";
}

// ---------------------------------------------------------------- where we are

pub fn spaceOf(p: Place) ?*models.Space {
    return if (p.peer) |x| model.direct(x) else model.space(p.space);
}
pub fn here() ?*models.Space {
    return spaceOf(place orelse return null);
}
pub fn channelHere() ?*models.Channel {
    const p = place orelse return null;
    if (p.peer != null) return null;
    return (model.space(p.space) orelse return null).channel(p.name());
}
pub fn messagesOf(p: Place) []*models.Message {
    const s = spaceOf(p) orelse return &.{};
    if (p.peer != null) return s.direct;
    return (s.channel(p.name()) orelse return &.{}).messages;
}
pub fn find(id: Hash) ?*models.Message {
    for (messagesOf(place orelse return null)) |m| if (same(m.id, id)) return m;
    return null;
}

pub const Unread = struct { any: bool = false, pings: usize = 0 };
pub fn unread(p: Place) Unread {
    const since = last_read.get(p.key()) orelse 0;
    const list = messagesOf(p);
    const handle = myHandle();
    var out: Unread = .{};
    var i = list.len;
    while (i > 0) {
        i -= 1;
        const m = list[i];
        if (m.at <= since) break;
        if (same(m.author, model.me)) continue;
        out.any = true;
        if (p.peer != null or markdown.mentions(m.text, handle)) out.pings += 1;
    }
    return out;
}
pub fn markRead(p: Place) void {
    const list = messagesOf(p);
    if (list.len == 0) return;
    const key = p.key();
    if (last_read.get(key)) |at| if (at >= list[list.len - 1].at) return;
    // Somebody else's clock can be ahead of ours.
    const at = @max(core.sys.now(), list[list.len - 1].at);
    const got = last_read.getOrPut(gpa, key) catch return;
    if (!got.found_existing) got.key_ptr.* = gpa.dupe(u8, key) catch return;
    got.value_ptr.* = at;
    save();
}

pub fn draft(p: Place) *Buffer {
    const key = p.key();
    const got = drafts.getOrPut(gpa, key) catch unreachable;
    if (!got.found_existing) {
        got.key_ptr.* = gpa.dupe(u8, key) catch unreachable;
        got.value_ptr.* = gpa.create(Buffer) catch unreachable;
        got.value_ptr.*.* = .empty;
    }
    return got.value_ptr.*;
}

pub fn me() models.Person {
    return model.person(model.me);
}
/// Our name with every digit, which is what a mention of us starts.
pub fn myHandle() []const u8 {
    return fullHandleOf(me());
}
/// "#0427", or more where that is not enough to tell people apart.
pub fn tagOf(p: models.Person) []const u8 {
    var buf: [14]u8 = undefined;
    return if (p.digits == 0) "" else std.fmt.allocPrint(arena(), "#{s}", .{core.names.write(&buf, p.number, p.digits)}) catch "";
}
pub fn handleOf(p: models.Person) []const u8 {
    return std.fmt.allocPrint(arena(), "{s}{s}", .{ p.name, tagOf(p) }) catch "";
}
pub fn fullHandleOf(p: models.Person) []const u8 {
    var all = p;
    if (all.digits > 0) all.digits = 12;
    return handleOf(all);
}
/// Finds who "Name#0000" means. The number belongs to the key, so it still finds somebody
/// who has changed their name, unless several people fit.
pub fn byHandle(handle: []const u8) ?models.Person {
    const cut = std.mem.indexOfScalar(u8, handle, '#') orelse return null;
    var named: ?models.Person = null;
    var other: ?models.Person = null;
    var names: usize = 0;
    var others: usize = 0;
    var it = model.people.valueIterator();
    while (it.next()) |p| {
        var buf: [14]u8 = undefined;
        if (p.digits == 0 or !std.mem.startsWith(u8, core.names.write(&buf, p.number, 12), handle[cut + 1 ..])) continue;
        if (std.ascii.eqlIgnoreCase(p.name, handle[0..cut])) {
            named = p.*;
            names += 1;
        } else {
            other = p.*;
            others += 1;
        }
    }
    if (names > 0) return if (names == 1) named else null;
    return if (others == 1) other else null;
}

/// People we have talked to directly, most recent first.
pub fn conversations() []Hash {
    var out: std.ArrayList(Hash) = .empty;
    for (model.spaces.items) |s| if (s.peer) |p| if (s.direct.len > 0 or opened.contains(p)) out.append(arena(), p) catch {};
    const Order = struct {
        fn last(p: Hash) i64 {
            const s = model.direct(p) orelse return 0;
            return if (s.direct.len > 0) s.direct[s.direct.len - 1].at else 0;
        }
        fn before(_: void, a: Hash, b: Hash) bool {
            return last(a) > last(b);
        }
    };
    std.mem.sort(Hash, out.items, {}, Order.before);
    return out.items;
}

// ---------------------------------------------------------------- moving around

fn show(p: ?Place) void {
    settings = null;
    if (p) |new| {
        if (place) |old| if (old.eql(new)) return;
        opened_at = last_read.get(new.key()) orelse 0;
    }
    place = p;
    reply_to = null;
    editing = null;
    chat.arrive();
}
pub fn openHome() void {
    server = null;
    show(null);
}
pub fn openServer(id: Hash) void {
    const s = model.space(id) orelse return;
    server = id;
    if (last_place.get(id)) |p| if (s.channel(p.name()) != null) return show(p);
    show(if (s.firstText()) |c| Place.channel(id, c.id) else null);
}
pub fn openChannel(space: Hash, id: []const u8) void {
    server = space;
    const p = Place.channel(space, id);
    last_place.put(gpa, space, p) catch {};
    show(p);
}
pub fn openDirect(peer: Hash) void {
    if (model.direct(peer) == null) {
        _ = run("message", .{ .id = hexOf(peer) }) orelse return;
        sync();
    }
    if (!opened.contains(peer)) {
        opened.put(gpa, peer, {}) catch {};
        save();
    }
    server = null;
    show(.direct(peer));
}

// ---------------------------------------------------------------- doing things

pub fn send(text: []const u8) bool {
    const p = place orelse return false;
    if (toWait() > 0) return false;
    const reply: ?[]const u8 = if (reply_to) |r| hexOf(r) else null;
    const with = files.settle(p, (here() orelse return false).id) orelse return false;
    if (!postHere(.{ .t = "msg", .text = text, .files = if (with.len > 0) @as(?@TypeOf(with), with) else null, .channel = if (p.peer == null) @as(?[]const u8, p.name()) else null, .reply = reply })) return false;
    files.clear(p);
    reply_to = null;
    typing(false);
    chat.toEnd();
    return true;
}
/// How many milliseconds until we may write here again.
pub fn toWait() i64 {
    const p = place orelse return 0;
    if (p.peer != null) return 0;
    const s = here() orelse return 0;
    return s.wait(p.name(), model.me, core.sys.now());
}
pub fn editChannel(p: Place, name: []const u8, pause: u32) void {
    if (post(p.space, .{ .t = "channel_edit", .id = p.name(), .name = name, .pause = pause })) sync();
}
pub fn deleteChannel(p: Place) void {
    if (post(p.space, .{ .t = "channel_delete", .id = p.name() })) sync();
}
pub fn edit(m: *const models.Message, text: []const u8) void {
    if (!std.mem.eql(u8, text, m.text)) _ = postHere(.{ .t = "edit", .target = hexOf(m.id), .text = text });
}
pub fn remove(id: Hash) void {
    _ = postHere(.{ .t = "delete", .target = hexOf(id) });
}
pub fn react(m: *const models.Message, emoji: []const u8) void {
    _ = postHere(.{ .t = "react", .target = hexOf(m.id), .emoji = emoji, .on = !m.reacted(emoji, model.me) });
}
pub fn pin(m: *const models.Message) void {
    _ = postHere(.{ .t = "pin", .target = hexOf(m.id), .on = !m.pinned });
}

pub fn mayDelete(m: *const models.Message) bool {
    if (same(m.author, model.me)) return true;
    const s = here() orelse return false;
    return s.proven != null and same(s.proven.?, model.me);
}
/// Hides somebody everywhere, only for us.
pub fn setBlocked(who: Hash, on: bool) void {
    if (on) models.blocked.put(gpa, who, {}) catch return else _ = models.blocked.orderedRemove(who);
    hushBlocked();
    for (model.spaces.items) |s| s.stale = true;
    save();
    sync();
}
/// Read from another thread, so every change is a new list.
var hushed: std.atomic.Value(?*const []const Hash) = .init(null);
fn hushBlocked() void {
    const all = gpa.create([]const Hash) catch return;
    all.* = gpa.dupe(Hash, models.blocked.keys()) catch return;
    hushed.store(all, .release);
}
/// Kicks or bans somebody from a server of ours.
pub fn removePerson(space: Hash, who: Hash, ban: bool, wipe: bool) void {
    _ = run("remove", .{ .space = hexOf(space), .id = hexOf(who), .value = if (ban) "ban" else "kick", .wipe = wipe });
    sync();
}
pub fn unban(space: Hash, who: Hash) void {
    _ = run("unban", .{ .space = hexOf(space), .id = hexOf(who) });
    sync();
}
pub fn leaveServer(space: Hash) void {
    files.leave(space);
    _ = run("leave", .{ .space = hexOf(space) });
    sync();
}

fn newId() []const u8 {
    return arena().dupe(u8, &std.fmt.bytesToHex(core.sys.randomBytes(8), .lower)) catch "";
}
pub fn createServer(name: []const u8) void {
    const answer = run("create", .{ .name = name }) orelse return;
    const r = std.json.parseFromSliceLeaky(struct { space: []const u8, seed: []const u8 }, arena(), answer, .{}) catch return;
    const space = core.sys.unhex(32, r.space) catch return;
    const texts, const voices, const general = .{ newId(), newId(), newId() };
    if (!post(space, .{ .t = "server", .name = name, .seed = r.seed })) return;
    if (!post(space, .{ .t = "category", .id = texts, .name = "Text" })) return;
    if (!post(space, .{ .t = "category", .id = voices, .name = "Voice" })) return;
    if (!post(space, .{ .t = "channel", .id = general, .category = texts, .name = "general", .kind = "text" })) return;
    if (!post(space, .{ .t = "channel", .id = newId(), .category = voices, .name = "Lounge", .kind = "voice" })) return;
    sync();
    openChannel(space, general);
}
pub fn createChannel(space: Hash, category: []const u8, name: []const u8, is_voice: bool) void {
    const id = newId();
    if (!post(space, .{ .t = "channel", .id = id, .category = category, .name = name, .kind = if (is_voice) "voice" else "text" })) return;
    _ = collapsed.remove(kit.id(.{ &space, category }));
    sync();
    openChannel(space, id);
}

/// Accepts a friend or server code. Returns what is wrong with it, if anything.
pub fn accept(code: []const u8) ?[]const u8 {
    const answer = ask("accept", .{ .code = code }) catch |e| return explain(e);
    const r = std.json.parseFromSliceLeaky(struct { id: []const u8, space: ?[]const u8 = null }, arena(), answer, .{}) catch return null;
    sync();
    if (r.space) |s| openServer(core.sys.unhex(32, s) catch return null) else openDirect(core.sys.unhex(32, r.id) catch return null);
    return null;
}
pub fn invite(space: ?Hash) []const u8 {
    const answer = run("invite", .{ .space = if (space) |s| hexOf(s) else "" }) orelse return "";
    const r = std.json.parseFromSliceLeaky(struct { code: []const u8 }, arena(), answer, .{}) catch return "";
    return gpa.dupe(u8, r.code) catch "";
}

pub fn setProfile(name: []const u8, bio: []const u8) void {
    my_name = gpa.dupe(u8, name) catch return;
    my_bio = gpa.dupe(u8, bio) catch return;
    save();
    sync();
}
/// Asks for a picture and uses it. Returns what went wrong, if anything did.
pub fn choosePicture() ?[]const u8 {
    const px = (husk.pickPicture(pictures.side) catch return "Quikk can't read that picture. Try a PNG or JPEG.") orelse return null;
    defer gpa.free(px);
    my_picture = pictures.pack(px) catch return "Quikk can't read that picture. Try a PNG or JPEG.";
    save();
    sync();
    return null;
}
pub fn removePicture() void {
    my_picture = "";
    save();
    sync();
}
/// Lets the person hear what they chose.
pub fn setVolume(v: sounds.Volume) void {
    sounds.volume = v;
    save();
    sounds.play(.message);
}
pub fn setLight(on: bool) void {
    light = on;
    save();
    husk.redraw();
}

/// How loud people are for us, in percent, where that is not 100.
var volumes: std.AutoArrayHashMapUnmanaged(Hash, u16) = .empty;
pub fn volumeOf(who: Hash) u16 {
    return volumes.get(who) orelse 100;
}
/// `done` once the person lets go, because writing it down takes longer than hearing it.
pub fn setVolumeOf(who: Hash, percent: u16, done: bool) void {
    if (percent == 100) _ = volumes.orderedRemove(who) else volumes.put(gpa, who, percent) catch return;
    sound.setGain(who, @as(f32, @floatFromInt(percent)) / 100);
    if (done) save();
}

/// When we last said that we are writing, and where.
var said_typing: ?struct { place: Place, at: i64 } = null;
/// Tells the others here that we are writing, now and then while we are.
pub fn typing(on: bool) void {
    const p = place orelse return;
    const s = here() orelse return;
    const now = core.sys.now();
    if (on) {
        if (said_typing) |*x| if (x.place.eql(p) and now - x.at < 3000) return;
        said_typing = .{ .place = p, .at = now };
    } else {
        if (said_typing == null) return;
        said_typing = null;
    }
    node.sendTyping(s.id, p.name(), on);
}
/// Who is writing here, as a sentence. Empty while nobody is.
pub fn typingNote() []const u8 {
    const p = place orelse return "";
    const s = here() orelse return "";
    const now = core.sys.now();
    var who: std.ArrayList([]const u8) = .empty;
    var it = model.people.valueIterator();
    while (it.next()) |x| {
        const t = x.typing orelse continue;
        const left = core.node.Typing.lasts - (now - t.at);
        if (left <= 0 or !same(t.space, s.id) or !std.mem.eql(u8, t.channel(), p.name()) or models.blocked.contains(x.id)) continue;
        who.append(arena(), x.name) catch return "";
        husk.redrawIn(@intCast(left + 20));
    }
    const n = who.items;
    std.mem.sort([]const u8, n, {}, struct {
        fn before(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.before);
    return switch (n.len) {
        0 => "",
        1 => std.fmt.allocPrint(arena(), "{s} is typing…", .{n[0]}),
        2 => std.fmt.allocPrint(arena(), "{s} and {s} are typing…", .{ n[0], n[1] }),
        else => "Several people are typing…",
    } catch "";
}

pub fn toggleMute() void {
    muted = !muted;
    if (!muted) deafened = false;
    tellSound();
    sounds.play(if (muted) .mute else .unmute);
}
fn tellSound() void {
    sound.muted.store(muted, .monotonic);
    sound.deafened.store(deafened, .monotonic);
    node.setMuted(muted, deafened);
}

pub fn joinVoice(p: Place) void {
    if (voice) |*v| if (v.eql(p)) return;
    if (run("voice", .{ .space = hexOf(p.space), .id = p.name() }) == null) return;
    node.setMuted(muted, deafened);
    if (voice == null) startSound();
    voice = p;
}
fn startSound() void {
    sound.start(.{ .send = sendSound, .changed = husk.redraw, .talks = talks, .pretend = husk.testing });
}
/// Uses another microphone or other speakers, in a call right away.
pub fn useDevice(input: bool, key: []const u8) void {
    const own = gpa.dupe(u8, key) catch return;
    // The sound reads these only while it starts.
    if (voice != null) sound.stop();
    if (input) sound.audio.microphone = own else sound.audio.speakers = own;
    if (voice != null) startSound();
    save();
}
/// The number of the key to hold while talking, or 255. Read from the thread with the sound.
var talk: std.atomic.Value(u8) = .init(255);
fn talks() ?bool {
    return husk.held.down(talkKey() orelse return null);
}
pub fn talkKey() ?husk.held.Key {
    const k = talk.load(.monotonic);
    return if (k == 255) null else @fromBackingInt(@intCast(k));
}
fn setTalk(k: ?husk.held.Key) void {
    talk.store(if (k) |x| @backingInt(x) else 255, .monotonic);
}
pub fn chooseTalk(k: ?husk.held.Key) void {
    setTalk(k);
    save();
}
pub fn setNotices(n: sounds.Notices) void {
    sounds.notices = n;
    save();
}
pub fn leaveVoice() void {
    _ = run("voice", .{ .id = "" });
    sound.stop();
    voice = null;
    share.settle();
}
fn sendSound(packet: []const u8) void {
    node.speak(.voice, packet);
}
pub fn hear(from: Hash, what: core.node.Heard, packet: []const u8) void {
    if (hushed.load(.acquire)) |all| for (all.*) |x| if (same(x, from)) return;
    sound.hear(if (what == .voice) from else sound.ofScreen(from), packet);
}
pub fn speaking(who: Hash) bool {
    return sound.speaking(if (same(who, model.me)) null else who);
}
pub fn voiceNote() []const u8 {
    return switch (sound.trouble.load(.monotonic)) {
        .none => "",
        .no_device => "Quikk can't use your microphone and speakers.",
        .no_microphone => switch (@import("builtin").os.tag) {
            .macos => "Quikk hears nothing. Allow the microphone in System Settings, under Privacy & Security.",
            .windows => "Quikk hears nothing. Allow the microphone in Settings, under Privacy & security.",
            else => "Quikk hears nothing. Check the microphone in your sound settings.",
        },
    };
}
pub fn inVoice(p: Place) []models.Person {
    return model.inVoice(arena(), core.node.Room.init(p.space, p.name()) catch return &.{});
}
/// Deafening also mutes, because nobody expects a reply from someone who can't hear.
pub fn toggleDeafen() void {
    deafened = !deafened;
    muted = deafened;
    tellSound();
    sounds.play(if (muted) .mute else .unmute);
}
