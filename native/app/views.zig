//! The rail, both sidebars, the friends page, voice and the member list.
const std = @import("std");
const husk = @import("husk");
const app = @import("app.zig");
const kit = @import("kit.zig");
const icons = @import("icons.zig");
const models = @import("model.zig");
const chat = @import("chat.zig");
const dialogs = @import("dialogs.zig");
const settings = @import("settings.zig");
const menu = @import("menu.zig");
const share = @import("share.zig");
const Ui = kit.Ui;
const Rect = kit.Rect;
const id = kit.id;
const text = kit.text;
const same = models.same;

/// A 50 by 46 box with corners of 13.
const tile_path = "M13 2h24a13 13 0 0 1 13 13v20a13 13 0 0 1 -13 13h-24a13 13 0 0 1 -13 -13v-20a13 13 0 0 1 13 -13z";
const dashed_path = "M13 3h24a12 12 0 0 1 12 12v20a12 12 0 0 1 -12 12h-24a12 12 0 0 1 -12 -12v-20a12 12 0 0 1 12 -12z";

fn tile(u: *Ui, key: u64, name: []const u8, y: f32, active: bool, dashed: bool) struct { hit: husk.ui.Button, ink: kit.Color, back: kit.Color } {
    const r: Rect = .{ .x = 13, .y = y, .w = 50, .h = 46 };
    const hit = u.button(key, name, r);
    const back = if (active) kit.c.accent else if (hit.hover) kit.c.line else kit.c.raised;
    if (dashed and !hit.hover)
        u.c.svg(dashed_path, 13, y - 2, 50, 50, .{ .dashed = .{ .width = 2, .on = 5, .off = 6 } }, -9, kit.c.line)
    else
        u.c.svg(tile_path, 13, y - 2, 50, 50, .fill, -9, back);
    u.tooltip(hit, r, name);
    return .{ .hit = hit, .ink = if (active) kit.c.ink else if (hit.hover) kit.c.text else kit.c.muted, .back = back };
}

fn initials(name: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, name, ' ');
    var n: usize = 0;
    while (it.next()) |word| : (n += 1) {
        if (n == 2) break;
        const len = @min(word.len, std.unicode.utf8ByteSequenceLength(word[0]) catch 1);
        out.appendSlice(app.arena(), word[0..len]) catch {};
    }
    for (out.items) |*b| b.* = std.ascii.toUpper(b.*);
    return out.items;
}

pub fn rail(u: *Ui, r: Rect) void {
    u.c.rect(r, kit.c.rail);
    var servers: usize = 0;
    for (app.model.spaces.items) |s| servers += @intFromBool(s.peer == null);
    const content = 14 + 56 + 16 + 56 * @as(f32, @floatFromInt(servers + 1)) + 4;
    const key = id(.{"rail"});
    const off = u.scroll(key, r, content);
    var y = 14 - off;

    var pings: usize = 0;
    for (app.conversations()) |p| pings += app.unread(.direct(p)).pings;
    const home = app.server == null and app.settings == null;
    const h = tile(u, id(.{"home"}), "Friends and messages", y, home, false);
    kit.logo(u, 25, y + 10, 26, if (home) kit.c.ink else kit.c.accent_text, h.back);
    if (pings > 0) _ = kit.count(u, pings, 69, y + 30, kit.c.rail);
    if (h.hit.clicked) app.openHome();
    y += 58;
    u.c.rect(.{ .x = 24, .y = y, .w = 28, .h = 2 }, kit.c.line);
    y += 14;

    for (app.model.spaces.items) |s| {
        if (s.peer != null) continue;
        const active = if (app.server) |x| same(x, s.id) and app.settings == null else false;
        const t = tile(u, id(.{ "server", &s.id }), s.name, y, active, false);
        const short = initials(s.name);
        const style = kit.display(17, 750);
        _ = u.label(style, short, 38 - u.t.width(style, short) / 2, y, 46, 50, t.ink);
        var any = false;
        var mine: usize = 0;
        for (s.categories.items) |c| for (c.channels.items) |ch| {
            const n = app.unread(.channel(s.id, ch.id));
            any = any or n.any;
            mine += n.pings;
        };
        if (any and !active) u.c.roundEach(.{ .x = 0, .y = y + 16, .w = 4, .h = 14 }, .{ 0, 4, 4, 0 }, kit.c.text);
        if (mine > 0) _ = kit.count(u, mine, 69, y + 30, kit.c.rail);
        if (u.asked(t.hit.hover)) menu.open(u, .{ .server = s.id });
        if (t.hit.clicked) app.openServer(s.id);
        y += 56;
    }
    const add = tile(u, id(.{"add"}), "Create a server", y, false, true);
    kit.icon(u, icons.plus, 27, y + 12, 22, add.ink);
    if (add.hit.clicked) dialogs.open(.server);
    u.c.popClip();
}

pub fn sidebar(u: *Ui, r: Rect) void {
    u.c.rect(r, kit.c.side);
    u.c.rect(.{ .x = r.x, .y = 55, .w = r.w, .h = 1 }, kit.c.line);
    const panel_h: f32 = if (app.voice != null) 101 else 50;
    const nav: Rect = .{ .x = r.x, .y = 56, .w = r.w, .h = r.h - 56 - panel_h - 16 };
    if (app.settings != null) settings.list(u, nav) else if (app.server) |s| {
        if (app.model.space(s)) |space| channels(u, nav, space);
    } else homeList(u, nav);
    userPanel(u, .{ .x = r.x + 8, .y = r.h - panel_h - 8, .w = r.w - 16, .h = panel_h });
}

fn row(u: *Ui, key: u64, name: []const u8, r: Rect, active: bool) husk.ui.Button {
    const b = u.button(key, name, r);
    if (active) u.c.round(r, 9, kit.activeColor()) else if (b.hover) u.c.round(r, 9, kit.hoverColor());
    return b;
}

fn homeList(u: *Ui, r: Rect) void {
    const find: Rect = .{ .x = r.x + 10, .y = 10, .w = r.w - 20, .h = 35.75 };
    const f = u.button(id(.{"find"}), "Find a chat", find);
    u.c.round(find, 8, kit.c.rail);
    const fc = if (f.hover) kit.c.text else kit.c.muted;
    kit.icon(u, icons.search, find.x + 10, find.y + 10, 16, fc);
    _ = u.label(kit.body, "Find a chat", find.x + 34, find.y, find.h, 200, fc);
    if (f.clicked) dialogs.open(.switcher);

    const list = app.conversations();
    const content = 10 + 46 + 41 + 46 * @as(f32, @floatFromInt(list.len)) + 10;
    const key = id(.{"home-list"});
    var y = r.y + 10 - u.scroll(key, r, content);
    const x = r.x + 8;
    const w = r.w - 16;
    const on = app.place == null;
    const b = row(u, id(.{"friends"}), "Friends", .{ .x = x, .y = y + 1, .w = w, .h = 44 }, on);
    kit.icon(u, icons.users, x + 8, y + 13, 20, if (on) kit.c.accent_text else if (b.hover) kit.c.text else kit.c.muted);
    _ = u.label(text(15, 550), "Friends", x + 40, y + 1, 44, 180, if (on or b.hover) kit.c.text else kit.c.muted);
    if (b.clicked) app.openHome();
    y += 46;
    _ = u.label(text(13, 650), "Direct messages", x + 8, y + 16, 18.85, 200, kit.c.muted);
    y += 41;
    for (list) |who| {
        const p = app.model.person(who);
        const active = if (app.place) |*q| q.eql(.direct(who)) else false;
        const pings = app.unread(.direct(who)).pings;
        const k = id(.{ "dm", &who });
        const d = row(u, k, p.name, .{ .x = x, .y = y + 1, .w = w, .h = 44 }, active);
        kit.avatar(u, p, x + 8, y + 7, 32, .{ .under = kit.c.side, .hover = d.hover, .key = k });
        _ = u.label(text(15, if (pings > 0) 700 else 550), p.name, x + 52, y + 1, 44, w - 60 - @as(f32, if (pings > 0) 36 else 0), if (active or d.hover or pings > 0) kit.c.text else kit.c.muted);
        if (pings > 0) _ = kit.count(u, pings, x + w - 8, y + 13, null);
        if (u.asked(d.hover)) menu.open(u, .{ .person = who });
        if (d.clicked) app.openDirect(who);
        y += 46;
    }
    u.endScroll(key, r, content);
}

fn channels(u: *Ui, r: Rect, s: *models.Space) void {
    _ = u.label(kit.display(18, 700), s.name, r.x + 16, 0, 55, r.w - 66, kit.c.text);
    if (kit.iconButton(u, id(.{"invite"}), "Invite people", icons.user_plus, .{ .x = r.x + r.w - 44, .y = 10.5, .w = 34, .h = 34 }, .{})) dialogs.open(.{ .invite = s.id });
    const key = id(.{ "channels", &s.id });
    const x = r.x + 8;
    const w = r.w - 16;
    // The first pass only measures.
    var content: f32 = 0;
    for ([_]bool{ false, true }) |drawing| {
        const top = r.y + 6 - (if (drawing) u.scroll(key, r, content) else 0);
        var y = top;
        for (s.categories.items) |cat| {
            const fold = id(.{ &s.id, cat.id });
            const closed = app.collapsed.contains(fold);
            y += 12;
            if (drawing) {
                const b = u.button(fold, cat.name, .{ .x = x, .y = y, .w = w - 28, .h = 28 });
                const color = if (b.hover) kit.c.text else kit.c.muted;
                u.c.svg(if (closed) "M9 6l6 6-6 6" else icons.chevron_down, x + 2, y + 7, 24, 14, .{ .stroke = 2 }, 0, color);
                _ = u.label(text(13, 650), cat.name, x + 20, y, 28, w - 60, color);
                if (b.clicked) if (closed) {
                    _ = app.collapsed.remove(fold);
                } else app.collapsed.put(std.heap.c_allocator, fold, {}) catch {};
                const tip = std.fmt.allocPrint(app.arena(), "Create a channel in {s}", .{cat.name}) catch "";
                if (kit.iconButton(u, id(.{ "new", &s.id, cat.id }), tip, icons.plus, .{ .x = x + w - 28, .y = y, .w = 28, .h = 28 }, .{ .size = 16 }))
                    dialogs.open(.{ .channel = .{ .space = s.id, .category = cat.id } });
            }
            y += 28;
            for (cat.channels.items) |ch| {
                const p: app.Place = .channel(s.id, ch.id);
                const active = if (app.place) |*q| q.eql(p) else false;
                const n = app.unread(p);
                // A closed category still shows what needs attention.
                if (closed and !active and !n.any) continue;
                if (drawing) {
                    const box: Rect = .{ .x = x, .y = y + 1, .w = w, .h = 35.75 };
                    const b = u.button(id(.{ "channel", &s.id, ch.id }), ch.name, box);
                    if (active or b.hover) u.c.round(box, 8, if (active) kit.activeColor() else kit.hoverColor());
                    const lit = active or b.hover or n.any;
                    kit.icon(u, if (ch.voice) icons.volume_2 else icons.hash, x + 8, y + 10, 18, if (active) kit.c.accent_text else if (lit) kit.c.text else kit.c.muted);
                    _ = u.label(text(15, if (active) 600 else if (n.any) 700 else 400), ch.name, x + 34, box.y, box.h, w - 44 - @as(f32, if (n.pings > 0) 32 else 0), if (lit) kit.c.text else kit.c.muted);
                    if (n.pings > 0) _ = kit.count(u, n.pings, x + w - 8, y + 9, null);
                    if (u.asked(b.hover)) menu.open(u, .{ .channel = p });
                    if (b.clicked) {
                        if (ch.voice and !s.outside) app.joinVoice(p);
                        app.openChannel(s.id, ch.id);
                    }
                }
                y += 37.75;
                if (ch.voice and !closed) for (app.inVoice(p)) |who| {
                    if (drawing) {
                        const line: Rect = .{ .x = x + 28, .y = y, .w = w - 28, .h = 30 };
                        const b = u.button(id(.{ "talker", &who.id }), std.fmt.allocPrint(app.arena(), "{s}, in voice", .{who.name}) catch "", line);
                        if (b.hover) u.c.round(line, 8, kit.hoverColor());
                        if (u.asked(b.hover)) menu.open(u, .{ .person = who.id });
                        if (b.clicked) app.popover = .{ .kind = .{ .profile = who.id }, .anchor = line };
                        kit.avatar(u, who, x + 34, y + 4, 22, .{ .me = same(who.id, app.model.me) });
                        const talks = app.speaking(who.id);
                        if (talks) u.c.border(.{ .x = x + 32, .y = y + 2, .w = 26, .h = 26 }, @splat(9), 1.5, kit.c.online);
                        _ = u.label(text(14, 400), who.name, x + 64, y, 30, w - 72, if (talks) kit.c.text else kit.c.muted);
                    }
                    y += 30;
                };
            }
        }
        content = y - top + 6 + 16;
    }
    u.endScroll(key, r, content);
}

fn userPanel(u: *Ui, r: Rect) void {
    u.c.round(r, 12, kit.c.rail);
    var y = r.y;
    if (app.voice) |v| {
        const ch = if (app.model.space(v.space)) |s| s.channel(v.name()) else null;
        const name = if (ch) |x| x.name else "";
        if (u.button(id(.{"to-voice"}), "In voice", .{ .x = r.x + 4, .y = y + 4, .w = r.w - 84, .h = 42 }).clicked) app.openChannel(v.space, v.name());
        const showing = share.sharing();
        _ = u.label(text(14, 700), if (showing) "Showing your screen" else "In voice", r.x + 12, y + 8, 17.5, r.w - 94, kit.c.online);
        _ = u.label(text(13, 400), name, r.x + 12, y + 25.5, 16.25, r.w - 94, kit.c.muted);
        if (kit.iconButton(u, id(.{"screen"}), if (showing) "Stop sharing" else "Share your screen", if (showing) icons.monitor_x else icons.monitor_up, .{ .x = r.right() - 72, .y = y + 8, .w = 30, .h = 34 }, .{ .pressed = showing })) if (showing) share.stop() else share.start();
        if (kit.iconButton(u, id(.{"leave"}), "Leave voice", icons.phone_off, .{ .x = r.right() - 38, .y = y + 8, .w = 30, .h = 34 }, .{ .off = true })) app.leaveVoice();
        y += 50;
        u.c.rect(.{ .x = r.x, .y = y, .w = r.w, .h = 1 }, kit.c.line);
        y += 1;
    }
    const me = app.me();
    const k = id(.{"me"});
    const face: Rect = .{ .x = r.x + 8, .y = y + 8, .w = 128, .h = 34 };
    const b = u.button(k, "Your profile", face);
    kit.avatar(u, me, face.x, face.y, 34, .{ .me = true, .under = kit.c.rail, .hover = b.hover, .key = k });
    _ = u.label(text(14, 700), me.name, face.x + 44, y + 8, 17.5, 86, kit.c.text);
    _ = u.label(text(13, 400), std.fmt.allocPrint(app.arena(), "#{s}", .{&me.tag}) catch "", face.x + 44, y + 25.5, 16.25, 86, kit.c.muted);
    if (b.clicked) app.popover = .{ .kind = .{ .profile = me.id }, .anchor = face };
    var x = r.right() - 98;
    if (kit.iconButton(u, id(.{"mute"}), if (app.muted) "Unmute" else "Mute", if (app.muted) icons.mic_off else icons.mic, .{ .x = x, .y = y + 8, .w = 30, .h = 34 }, .{ .off = app.muted })) app.toggleMute();
    x += 30;
    if (kit.iconButton(u, id(.{"deafen"}), if (app.deafened) "Undeafen" else "Deafen", if (app.deafened) icons.headphone_off else icons.headphones, .{ .x = x, .y = y + 8, .w = 30, .h = 34 }, .{ .off = app.deafened })) app.toggleDeafen();
    x += 30;
    if (kit.iconButton(u, id(.{"settings"}), "Settings", icons.settings, .{ .x = x, .y = y + 8, .w = 30, .h = 34 }, .{ .pressed = app.settings != null })) if (app.settings != null) settings.close(u) else settings.open(.profile);
}

pub fn main(u: *Ui, r: Rect) void {
    if (app.settings != null) return settings.page(u, r);
    if (app.place) |*p| {
        if (app.channelHere()) |ch| if (ch.voice) return voice(u, r, ch, p.*);
        return chat.draw(u, r, p.*);
    }
    if (app.server) |s| {
        const name = if (app.model.space(s)) |x| x.name else "";
        kit.topBar(u, r, icons.hash, name, "", 0);
        return centered(u, r, "Looking for members", "Channels and messages appear as soon as somebody from this server is online.");
    }
    friends(u, r);
}

fn centered(u: *Ui, r: Rect, title: []const u8, note: []const u8) void {
    const s = kit.display(24, 700);
    const mid = r.x + r.w / 2;
    const y = r.y + 56 + (r.h - 56) / 2 - 45;
    _ = u.label(s, title, mid - u.t.width(s, title) / 2, y, 29, r.w, kit.c.text);
    var lines: std.ArrayList(husk.ui.Line) = .empty;
    defer lines.deinit(std.heap.c_allocator);
    u.wrap(kit.body, note, @min(372, r.w - 48), &lines);
    for (lines.items, 0..) |l, i| {
        const part = std.mem.trimEnd(u8, note[l.start..l.end], " ");
        _ = u.label(kit.body, part, mid - u.t.width(kit.body, part) / 2, y + 37 + kit.line_height * @as(f32, @floatFromInt(i)), kit.line_height, r.w, kit.c.muted);
    }
}

// ---------------------------------------------------------------- friends

var show_all = false;
var friend_query: kit.Buffer = .empty;

fn friends(u: *Ui, r: Rect) void {
    kit.topBar(u, r, icons.users, "Friends", "", 260);
    var x = r.right() - 12;
    inline for (.{ .{ "All", true }, .{ "Online", false } }) |t| {
        const s = text(15, 600);
        const w = u.t.width(s, t[0]) + 26;
        x -= w;
        const box: Rect = .{ .x = x, .y = 11.5, .w = w, .h = 31.75 };
        const b = u.button(id(.{ "tab", t[0] }), t[0], box);
        const on = show_all == t[1];
        if (on) u.c.round(box, 8, kit.activeColor());
        _ = u.label(s, t[0], x + 13, box.y, box.h, w, if (on or b.hover) kit.c.text else kit.c.muted);
        if (b.clicked) show_all = t[1];
        x -= 4;
    }
    const aw = @ceil(u.t.width(text(15, 650), "Add friend")) + 26;
    if (kit.button(u, id(.{"add-friend"}), "Add friend", .{ .x = x - 10 - aw, .y = 11.5, .w = aw, .h = 31.75 }, .{ .kind = .primary })) dialogs.open(.friend);

    const query = std.mem.trim(u8, friend_query.items, " ");
    var found: std.ArrayList(models.Person) = .empty;
    var total: usize = 0;
    for (app.model.spaces.items) |s| if (s.peer) |peer| {
        total += 1;
        const p = app.model.person(peer);
        if (!show_all and p.presence == .offline) continue;
        if (std.ascii.findIgnoreCase(app.handleOf(p), query) == null) continue;
        found.append(app.arena(), p) catch {};
    };
    const page: Rect = .{ .x = r.x, .y = r.y + 56, .w = r.w, .h = r.h - 56 };
    const content = 18 + 43.75 + 50 + 68 * @as(f32, @floatFromInt(found.items.len)) + 60;
    const key = id(.{"friends-page"});
    var y = page.y + 18 - u.scroll(key, page, content);
    const left = r.x + 20;
    const w = r.w - 40;
    _ = kit.input(u, id(.{"friend-query"}), "Search friends", .{ .x = left, .y = y, .w = w, .h = 43.75 }, &friend_query, .{ .placeholder = "Search friends", .max = 60 });
    y += 43.75;
    const head = std.fmt.allocPrint(app.arena(), "{s} ({d})", .{ if (show_all) "All friends" else "Online", found.items.len }) catch "";
    _ = u.label(text(14, 650), head, left + 10, y + 20, 20.3, w, kit.c.muted);
    y += 48.3;
    for (found.items) |p| {
        const box: Rect = .{ .x = left, .y = y, .w = w, .h = 62 };
        const k = id(.{ "friend", &p.id });
        const b = u.button(k, app.handleOf(p), box);
        if (b.hover) u.c.round(box, 11, kit.hoverColor());
        kit.avatar(u, p, left + 10, y + 10, 42, .{ .under = kit.c.main, .hover = b.hover, .key = k });
        const lone = p.bio.len == 0;
        const ty = y + @as(f32, if (lone) 21 else 10.75);
        const nw = u.label(kit.strong, p.name, left + 66, ty, 20.25, w - 170, kit.c.text);
        _ = u.label(kit.body, std.fmt.allocPrint(app.arena(), "#{s}", .{&p.tag}) catch "", left + 66 + nw, ty, 20.25, 80, kit.c.muted);
        if (!lone) _ = u.label(kit.body, p.bio, left + 66, y + 31, 20.25, w - 120, kit.c.muted);
        kit.icon(u, icons.message_circle, left + w - 30, y + 21, 20, kit.c.muted);
        if (u.asked(b.hover)) menu.open(u, .{ .person = p.id });
        if (b.clicked) app.openDirect(p.id);
        y += 62;
    }
    if (found.items.len == 0) {
        const note = if (query.len > 0) std.fmt.allocPrint(app.arena(), "No friends match “{s}”.", .{query}) catch "" else if (total > 0) "No friends are online right now." else "No friends yet. Swap codes with somebody to add them.";
        _ = u.paragraph(kit.body, note, left + 10, y + 10, kit.line_height, w - 20, kit.c.muted);
    }
    u.endScroll(key, page, content);
}

// ---------------------------------------------------------------- voice

fn voice(u: *Ui, r: Rect, ch: *models.Channel, p: app.Place) void {
    const joined = if (app.voice) |*v| v.eql(p) else false;
    kit.topBar(u, r, icons.volume_2, ch.name, if (joined) app.voiceNote() else "", 0);
    var stage: Rect = .{ .x = r.x + 16, .y = r.y + 72, .w = r.w - 32, .h = r.h - 72 - @as(f32, if (joined) 16 else 70) };
    const people = app.inVoice(p);
    // A screen takes the place, and the people line up below it.
    var small = false;
    if (joined) if (share.watching) |who| {
        for (people) |x| {
            if (same(x.id, who) and x.sharing) small = true;
        }
        if (!small) share.watch(null);
    };
    if (small) {
        const strip = 116;
        const screen: Rect = .{ .x = stage.x, .y = stage.y, .w = stage.w, .h = stage.h - strip - 12 };
        const who = app.model.person(share.watching.?);
        const hover = u.over(screen);
        const shown = share.draw(u, screen);
        if (shown == null) {
            u.c.round(screen, 16, kit.c.rail);
            const note = std.fmt.allocPrint(app.arena(), "Waiting for {s}'s screen", .{who.name}) catch "";
            _ = u.label(kit.body, note, screen.x + (screen.w - u.t.width(kit.body, note)) / 2, screen.y + screen.h / 2 - 11, kit.line_height, screen.w, kit.c.muted);
        }
        const leave = "Stop watching";
        const lw = kit.buttonWidth(u, leave);
        if (hover or u.record) {
            const box: Rect = .{ .x = screen.x + (screen.w - lw) / 2, .y = (shown orelse screen).bottom() - 14 - kit.button_height, .w = lw, .h = kit.button_height };
            // The picture must not shine through.
            u.c.round(box, 9, kit.c.main);
            if (kit.button(u, id(.{"unwatch"}), leave, box, .{})) share.watch(null);
        }
        stage.y = stage.bottom() - strip;
        stage.h = strip;
    }
    if (people.len == 0) {
        const note = "Nobody is here yet.";
        _ = u.label(kit.body, note, stage.x + (stage.w - u.t.width(kit.body, note)) / 2, stage.y + stage.h / 2 - 11, kit.line_height, stage.w, kit.c.muted);
    }
    // As many columns as fit, and tiles that share the height until they get too small.
    const n = @max(1, people.len);
    const columns = std.math.clamp(@as(usize, @trunc((stage.w + 12) / @as(f32, if (small) 172 else 252))), 1, n);
    const rows: f32 = @floatFromInt((n + columns - 1) / columns);
    const wide = if (small) @min(200, (stage.w + 12) / @as(f32, @floatFromInt(columns)) - 12) else (stage.w + 12) / @as(f32, @floatFromInt(columns)) - 12;
    const high = if (small) stage.h else @max(170, (stage.h + 12) / rows - 12);
    const face: f32 = if (small) 52 else 84;
    const content = rows * (high + 12) - 12;
    const key = id(.{"stage"});
    const top = stage.y - u.scroll(key, stage, content);
    for (people, 0..) |who, i| {
        const box: Rect = .{ .x = stage.x + (wide + 12) * @as(f32, @floatFromInt(i % columns)), .y = top + (high + 12) * @as(f32, @floatFromInt(i / columns)), .w = wide, .h = high };
        if (box.bottom() < stage.y or box.y > stage.bottom()) continue;
        const mine = same(who.id, app.model.me);
        const talks = app.speaking(who.id);
        const k = id(.{ "tile", &who.id });
        const b = u.button(k, std.fmt.allocPrint(app.arena(), "{s} in voice{s}", .{ who.name, if (talks) ", speaking" else "" }) catch "", box);
        u.c.round(box, 16, kit.c.raised);
        if (talks) u.c.border(box, @splat(16), 2, kit.c.online);
        kit.avatar(u, who, box.x + (box.w - face) / 2, box.y + (box.h - face) / 2 - @as(f32, if (small) 12 else 0), face, .{ .me = mine, .hover = b.hover, .key = k });
        var x = box.x + 12;
        if (mine and app.muted) {
            kit.icon(u, icons.mic_off, x, box.bottom() - 30, 15, kit.c.text);
            x += 21;
        }
        _ = u.label(text(15, 650), who.name, x, box.bottom() - 33.75, kit.line_height, box.right() - x - 12, kit.c.text);
        if (who.sharing) {
            // Asks for the pictures, which are sent to nobody else.
            const watch = "Watch screen";
            const ww = kit.buttonWidth(u, watch);
            kit.icon(u, icons.monitor_up, box.right() - 29, box.y + 12, 17, kit.c.accent_text);
            if (joined and !mine and !small) if (kit.button(u, id(.{ "watch", &who.id }), watch, .{ .x = box.x + (box.w - ww) / 2, .y = box.y + box.h / 2 + 52, .w = ww, .h = kit.button_height }, .{ .name = std.fmt.allocPrint(app.arena(), "Watch {s}'s screen", .{who.name}) catch "" })) {
                share.watch(who.id);
                continue;
            };
        }
        if (u.asked(b.hover)) menu.open(u, .{ .person = who.id });
        if (b.clicked) app.popover = .{ .kind = .{ .profile = who.id }, .anchor = box };
    }
    u.endScroll(key, stage, content);
    // Mute, deafen and leave are in the panel at the bottom left, on every page.
    if (joined) return;
    const w = kit.buttonWidth(u, "Join voice");
    if (kit.button(u, id(.{"join"}), "Join voice", .{ .x = r.x + (r.w - w) / 2, .y = r.bottom() - 16 - kit.button_height, .w = w, .h = kit.button_height }, .{ .kind = .primary })) app.joinVoice(p);
}

// ---------------------------------------------------------------- members

pub fn members(u: *Ui, r: Rect) void {
    u.c.rect(r, kit.c.side);
    u.c.rect(.{ .x = r.x, .y = r.y, .w = 1, .h = r.h }, kit.c.line);
    const a = app.arena();
    const Group = struct { name: []const u8, people: std.ArrayList(models.Person) = .empty };
    var groups = [_]Group{ .{ .name = "Owner" }, .{ .name = "Members" }, .{ .name = "Offline" } };
    const s = app.here() orelse return;
    var ids: []const app.Hash = s.members.items;
    if (s.peer) |peer| ids = a.dupe(app.Hash, &.{ app.model.me, peer }) catch return;
    for (ids) |who| {
        const p = app.model.person(who);
        const owner = s.peer == null and s.owner != null and same(s.owner.?, who);
        groups[if (p.presence == .offline) 2 else if (owner) 0 else 1].people.append(a, p) catch {};
    }
    var content: f32 = 22;
    for (groups) |g| if (g.people.items.len > 0) {
        content += 39 + 46 * @as(f32, @floatFromInt(g.people.items.len));
    };
    const key = id(.{"members"});
    var y = r.y + 6 - u.scroll(key, r, content);
    const x = r.x + 9;
    const w = r.w - 17;
    for (groups) |g| {
        if (g.people.items.len == 0) continue;
        _ = u.label(text(13, 650), std.fmt.allocPrint(a, "{s} ({d})", .{ g.name, g.people.items.len }) catch "", x + 8, y + 14, 18.85, w - 16, kit.c.muted);
        y += 39;
        for (g.people.items) |p| {
            const box: Rect = .{ .x = x, .y = y, .w = w, .h = 46 };
            if (box.bottom() > r.y and y < r.bottom()) {
                const k = id(.{ "member", &p.id });
                const b = u.button(k, p.name, box);
                if (b.hover) u.c.round(box, 9, kit.hoverColor());
                const away = p.presence == .offline;
                kit.avatar(u, p, x + 8, y + 6, 34, .{ .me = same(p.id, app.model.me), .under = kit.c.side, .dim = away, .hover = b.hover, .key = k });
                _ = u.label(text(15, 600), p.name, x + 54, y, 46, w - 62, kit.c.text.fade(if (away) 0.6 else 1));
                if (u.asked(b.hover)) menu.open(u, .{ .person = p.id });
                if (b.clicked) app.popover = .{ .kind = .{ .profile = p.id }, .anchor = box };
            }
            y += 46;
        }
    }
    u.endScroll(key, r, content);
}
