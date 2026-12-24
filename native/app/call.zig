//! A voice channel: a dark stage with everybody on it, a shared screen as large as fits, and
//! round controls below.
const std = @import("std");
const husk = @import("husk");
const app = @import("app.zig");
const kit = @import("kit.zig");
const icons = @import("icons.zig");
const models = @import("model.zig");
const menu = @import("menu.zig");
const share = @import("share.zig");
const sound = @import("sound.zig");
const Ui = kit.Ui;
const Rect = kit.Rect;
const Color = kit.Color;
const id = kit.id;
const text = kit.text;
const same = models.same;
const hex = Color.hex;

// The stage is dark in both themes, so that faces and screens stand out.
const stage = hex(0x050507);
const ink = hex(0xf4f4f6);
const quiet = hex(0xa6a6b0);
const control = hex(0x2a2a31);
const live = hex(0xd63b41);
/// What people stand in front of, one for each.
const backs = [_]Color{ hex(0x3d2b52), hex(0x24425e), hex(0x24493c), hex(0x5b3826), hex(0x55283c), hex(0x2f3766), hex(0x4c4522), hex(0x1f484f), hex(0x5a2d2d), hex(0x3b4650) };

const gap = 12;
const header = 56;
const bar_h = 64;
const strip_h = 96;

/// The call fills the window, and the screen where the system lets us ask for that.
pub var full = false;
var mouse: [2]f32 = .{ -1, -1 };
var moved_at: i64 = 0;

pub fn setFull(on: bool) void {
    if (full == on) return;
    full = on;
    husk.fullscreen(on);
}

/// Ends a full window whose call is gone or not in front. Called before every drawing.
pub fn settle() void {
    if (!full) return;
    if (app.voice) |*v| if (app.settings == null) if (app.place) |p| if (v.eql(p)) return;
    setFull(false);
}

pub fn draw(u: *Ui, r: Rect, ch: *models.Channel, p: app.Place) void {
    const joined = if (app.voice) |*v| v.eql(p) else false;
    const people = app.inVoice(p);
    u.c.rect(r, stage);

    // Whoever we watch may have stopped.
    if (joined) if (share.watching) |who| {
        for (people) |x| {
            if (same(x.id, who) and x.sharing) break;
        } else share.watch(null);
    };
    const watched: ?models.Person = if (joined) if (share.watching) |who| app.model.person(who) else null else null;

    if (mouse[0] != u.mx or mouse[1] != u.my) {
        mouse = .{ u.mx, u.my };
        moved_at = u.now;
    }
    // Over a screen that fills the window, everything else goes away when the mouse rests.
    if (full and watched != null) {
        screen(u, r, watched.?, 0);
        const rest = u.now - moved_at;
        if (rest > 2500 and !u.record) return;
        husk.redrawIn(@intCast(@max(1, 2550 - rest)));
        return controls(u, r, p, joined);
    }

    kit.icon(u, icons.volume_2, r.x + 18, r.y + 18, 20, quiet);
    const w = u.label(kit.display(17, 700), ch.name, r.x + 48, r.y, 55, r.w - 68, ink);
    const room = r.w - 48 - w - 38;
    if (joined and room > 40) _ = u.label(text(14, 400), app.voiceNote(), r.x + 66 + w, r.y, 55, room, quiet);

    var area: Rect = .{ .x = r.x + 16, .y = r.y + header, .w = r.w - 32, .h = r.h - header - bar_h - 14 - gap };
    if (watched) |who| {
        screen(u, .{ .x = area.x, .y = area.y, .w = area.w, .h = area.h - strip_h - gap }, who, 12);
        area.y = area.bottom() - strip_h;
        area.h = strip_h;
    }
    if (people.len == 0) {
        const note = "Nobody is here yet.";
        _ = u.label(kit.body, note, area.x + (area.w - u.t.width(kit.body, note)) / 2, area.y + area.h / 2 - 11, kit.line_height, area.w, quiet);
    }
    grid(u, area, people, watched != null, joined);
    controls(u, r, p, joined);
}

/// The screen somebody shows.
fn screen(u: *Ui, r: Rect, who: models.Person, radius: f32) void {
    u.c.round(r, radius, hex(0));
    const shown = share.draw(u, r, radius);
    if (shown == null) {
        const note = std.fmt.allocPrint(app.arena(), "Waiting for {s}'s screen", .{who.name}) catch "";
        _ = u.label(kit.body, note, r.x + (r.w - u.t.width(kit.body, note)) / 2, r.y + r.h / 2 - 11, kit.line_height, r.w, quiet);
    }
    if (!u.record and (!u.over(r) or u.now - moved_at > 2500)) return;
    if (!full) husk.redrawIn(@intCast(@max(1, 2550 - (u.now - moved_at))));
    const box = shown orelse r;
    const nw = namePlate(u, who, box.x + 12, box.y + 12, box.w - 180, null);
    badge(u, box.x + 12 + nw + 8, box.y + 15);
    const leave = "Stop watching";
    const lw = kit.buttonWidth(u, leave);
    const b: Rect = .{ .x = box.right() - lw - 12, .y = box.y + 12, .w = lw, .h = kit.button_height };
    // The picture must not shine through.
    u.c.round(b, 9, control);
    if (round(u, id(.{"unwatch"}), leave, b)) return share.watch(null);
    const hush = if (share.quiet) "Unmute sound" else "Mute sound";
    const hw = kit.buttonWidth(u, hush);
    const q: Rect = .{ .x = b.x - hw - 8, .y = b.y, .w = hw, .h = b.h };
    if (q.x < box.x + 12 + nw + 56 or !sound.known(sound.ofScreen(who.id))) return;
    u.c.round(q, 9, control);
    if (round(u, id(.{"hush"}), hush, q)) share.setQuiet(!share.quiet);
}

/// A button with words, for the dark stage.
fn round(u: *Ui, key: u64, label: []const u8, r: Rect) bool {
    return labelled(u, key, label, label, r);
}
fn labelled(u: *Ui, key: u64, name: []const u8, label: []const u8, r: Rect) bool {
    const b = u.button(key, name, r);
    u.c.round(r, 9, if (b.hover) hex(0x45454f) else hex(0x34343c));
    const s = text(15, 650);
    _ = u.label(s, label, r.x + (r.w - u.t.width(s, label)) / 2, r.y, r.h, r.w, ink);
    return b.clicked;
}

fn badge(u: *Ui, x: f32, y: f32) void {
    u.c.round(.{ .x = x, .y = y, .w = 40, .h = 20 }, 6, live);
    const s = text(11.5, 800);
    _ = u.label(s, "LIVE", x + (40 - u.t.width(s, "LIVE")) / 2, y, 20, 40, hex(0xffffff));
}

/// A name on a dark plate, so it can be read over anything. Returns its width.
fn namePlate(u: *Ui, who: models.Person, x: f32, y: f32, most: f32, off: ?[]const u8) f32 {
    const s = text(14, 650);
    const sign: f32 = if (off != null) 20 else 0;
    const w = @min(@max(40, most), @ceil(u.t.width(s, who.name)) + 20 + sign);
    u.c.round(.{ .x = x, .y = y, .w = w, .h = 26 }, 8, hex(0).fade(0.6));
    if (off) |i| kit.icon(u, i, x + 9, y + 6, 14, hex(0xff7b80));
    _ = u.label(s, who.name, x + 10 + sign, y, 26, w - 20 - sign, ink);
    return w;
}

/// The columns and size of the largest 16 by 9 tiles that all fit.
fn fit(n: usize, w: f32, h: f32) struct { usize, f32 } {
    var best: struct { usize, f32 } = .{ 1, 0 };
    for (1..n + 1) |columns| {
        const across: f32 = @floatFromInt(columns);
        const down: f32 = @floatFromInt((n + columns - 1) / columns);
        const size = @min((w - gap * (across - 1)) / across, (h - gap * (down - 1)) / down * 16 / 9);
        if (size > best[1]) best = .{ columns, size };
    }
    // Rather scroll than have faces nobody can make out.
    const least = 190;
    if (best[1] < least) {
        const columns: usize = @trunc(@max(1, (w + gap) / (least + gap)));
        const across: f32 = @floatFromInt(@min(columns, n));
        return .{ @min(columns, n), @min(least, (w - gap * (across - 1)) / across) };
    }
    return .{ best[0], @min(best[1], 760) };
}

fn grid(u: *Ui, area: Rect, people: []models.Person, small: bool, joined: bool) void {
    if (people.len == 0) return;
    const columns, const wide = if (small) .{ @min(people.len, @as(usize, @trunc(@max(1, (area.w + gap) / (strip_h * 16.0 / 9.0 + gap))))), strip_h * 16.0 / 9.0 } else fit(people.len, area.w, area.h);
    const high = wide * 9 / 16;
    const rows: f32 = @floatFromInt((people.len + columns - 1) / columns);
    const content = rows * (high + gap) - gap;
    const key = id(.{"stage"});
    const top = area.y + @max(0, (area.h - content) / 2) - u.scroll(key, area, content);
    for (people, 0..) |who, i| {
        const row = i / columns;
        // The last row stands in the middle too.
        const here: f32 = @floatFromInt(@min(columns, people.len - row * columns));
        const left = area.x + (area.w - here * (wide + gap) + gap) / 2;
        const box: Rect = .{ .x = left + (wide + gap) * @as(f32, @floatFromInt(i % columns)), .y = top + (high + gap) * @as(f32, @floatFromInt(row)), .w = wide, .h = high };
        if (box.bottom() < area.y or box.y > area.bottom()) continue;
        tile(u, box, who, small, joined);
    }
    u.endScroll(key, area, content);
}

fn tile(u: *Ui, box: Rect, who: models.Person, small: bool, joined: bool) void {
    const mine = same(who.id, app.model.me);
    const talks = app.speaking(who.id);
    const k = id(.{ "tile", &who.id });
    const b = u.button(k, std.fmt.allocPrint(app.arena(), "{s} in voice{s}", .{ who.name, if (who.deafened) ", deafened" else if (who.muted) ", muted" else if (talks) ", speaking" else "" }) catch "", box);
    const back = backs[std.hash.Wyhash.hash(3, &who.id) % backs.len];
    const radius: f32 = if (small) 10 else 14;
    u.c.round(box, radius, if (b.hover) back.over(0.88, hex(0xffffff)) else back);
    const seen = who.camera and joined and share.face(u, who.id, box, radius);
    if (seen) u.note(if (mine) "Your camera" else std.fmt.allocPrint(app.arena(), "{s}'s camera", .{who.name}) catch "", box);
    if (talks) {
        u.c.border(box, @splat(radius), 3, kit.dark.online);
        u.c.border(box.inset(3, 3), @splat(radius - 3), 1.5, stage);
    }
    const watchable = who.sharing and joined and !mine;
    const offers = watchable and !small;
    const watch_label = "Watch screen";
    const face = std.math.clamp(box.h * 0.42, 34, 112);
    const lift: f32 = if (offers) (kit.button_height + 10) * 0.5 else 0;
    if (!seen) kit.avatar(u, who, box.x + (box.w - face) / 2, box.y + (box.h - face) / 2 - lift, face, .{ .me = mine, .hover = b.hover, .key = k });
    const inner: f32 = if (small) 6 else 10;
    _ = namePlate(u, who, box.x + inner, box.bottom() - inner - 26, box.w - 2 * inner, if (who.deafened) icons.headphone_off else if (who.muted) icons.mic_off else null);
    if (who.sharing) badge(u, box.right() - inner - 40, box.y + inner);
    if (offers) {
        // Asks for the pictures, which are sent to nobody else.
        const ww = kit.buttonWidth(u, watch_label);
        const name = std.fmt.allocPrint(app.arena(), "Watch {s}'s screen", .{who.name}) catch "";
        if (labelled(u, id(.{ "watch", &who.id }), name, watch_label, .{ .x = box.x + (box.w - ww) / 2, .y = if (seen) box.y + (box.h - kit.button_height) / 2 else box.y + (box.h + face) / 2 - lift + 10, .w = ww, .h = kit.button_height })) return share.watch(who.id);
    }
    if (u.asked(b.hover)) menu.open(u, .{ .person = who.id });
    if (!b.clicked) return;
    const watching = if (share.watching) |x| same(x, who.id) else false;
    if (watchable and !watching) share.watch(who.id) else app.pop(.{ .profile = who.id }, box);
}

const Look = enum { plain, off, on, leave };
fn circle(u: *Ui, key: u64, name: []const u8, icon: []const u8, x: f32, y: f32, w: f32, look: Look) bool {
    const r: Rect = .{ .x = x, .y = y, .w = w, .h = 48 };
    const b = u.button(key, name, r);
    const back, const pen = switch (look) {
        .plain => .{ control, ink },
        .off => .{ hex(0x4a1d24), hex(0xff8a8f) },
        .on => .{ kit.dark.online, hex(0x06170e) },
        .leave => .{ live, hex(0xffffff) },
    };
    u.c.round(r, 24, if (b.hover) back.over(0.86, hex(0xffffff)) else back);
    kit.icon(u, icon, x + (w - 21) / 2, y + 13.5, 21, pen);
    u.tooltip(b, r, name);
    return b.clicked;
}

fn controls(u: *Ui, r: Rect, p: app.Place, joined: bool) void {
    const y = r.bottom() - 14 - bar_h;
    if (!joined) {
        const jw = kit.buttonWidth(u, "Join voice") + 24;
        if (kit.button(u, id(.{"join"}), "Join voice", .{ .x = r.x + (r.w - jw) / 2, .y = y + 10, .w = jw, .h = 44 }, .{ .kind = .primary })) app.joinVoice(p);
        return;
    }
    const w = 8 + 5 * (48 + 8) + 68 + 8;
    var x = r.x + (r.w - w) / 2;
    u.c.round(.{ .x = x, .y = y, .w = w, .h = bar_h }, 32, hex(0x16161a));
    x += 8;
    if (circle(u, id(.{"call-mute"}), if (app.muted) "Unmute" else "Mute", if (app.muted) icons.mic_off else icons.mic, x, y + 8, 48, if (app.muted) .off else .plain)) app.toggleMute();
    x += 56;
    if (circle(u, id(.{"call-deafen"}), if (app.deafened) "Undeafen" else "Deafen", if (app.deafened) icons.headphone_off else icons.headphones, x, y + 8, 48, if (app.deafened) .off else .plain)) app.toggleDeafen();
    x += 56;
    const filming = share.filming();
    if (circle(u, id(.{"call-camera"}), if (filming) "Turn off camera" else "Turn on camera", if (filming) icons.video else icons.video_off, x, y + 8, 48, if (filming) .on else .plain)) if (filming) share.stopFilming() else share.film();
    x += 56;
    const showing = share.sharing();
    if (circle(u, id(.{"call-screen"}), if (showing) "Stop sharing" else "Share your screen", if (showing) icons.monitor_x else icons.monitor_up, x, y + 8, 48, if (showing) .on else .plain)) if (showing) share.stop() else share.start();
    x += 56;
    if (circle(u, id(.{"call-full"}), if (full) "Leave full screen" else "Full screen", if (full) icons.minimize else icons.maximize, x, y + 8, 48, .plain)) setFull(!full);
    x += 56;
    if (circle(u, id(.{"call-leave"}), "Leave voice", icons.phone_off, x, y + 8, 68, .leave)) app.leaveVoice();
}
