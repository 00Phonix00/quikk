//! Settings: a page of its own, with its sections where the channels are otherwise.
const std = @import("std");
const husk = @import("husk");
const core = @import("core");
const app = @import("app.zig");
const kit = @import("kit.zig");
const icons = @import("icons.zig");
const models = @import("model.zig");
const dialogs = @import("dialogs.zig");
const audio = @import("sound.zig").audio;
const Ui = kit.Ui;
const Rect = kit.Rect;
const Buffer = kit.Buffer;
const Page = dialogs.Page;
const id = kit.id;
const text = kit.text;
const say = dialogs.say;
const heading = dialogs.title_;
const set = dialogs.set;
const trimmed = dialogs.trimmed;
const print = dialogs.print;
const plural = dialogs.plural;

pub const Section = enum { profile, recovery, appearance, sounds, privacy, relays, updates };
const sections = [_]struct { Section, []const u8, []const u8 }{
    .{ .profile, "Profile", icons.user_round },
    .{ .recovery, "Recovery", icons.key_round },
    .{ .appearance, "Appearance", icons.palette },
    .{ .sounds, "Sounds", icons.volume_2 },
    .{ .privacy, "Privacy", icons.eye_off },
    .{ .relays, "Relays", icons.waypoints },
    .{ .updates, "Updates", icons.refresh_cw },
};

var fresh = false;
/// What there is to speak into and to hear with, as of when the page was opened.
var inputs: []const audio.Device = &.{};
var outputs: []const audio.Device = &.{};
var kept: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
var name: Buffer = .empty;
var bio: Buffer = .empty;
var address: Buffer = .empty;
var relay: Buffer = .empty;
var problem: []const u8 = "";
var saved_at: i64 = -9999;
var content: f32 = 0;

pub fn open(s: Section) void {
    app.settings = s;
    app.popover = null;
    set(&name, app.my_name);
    set(&bio, app.my_bio);
    set(&address, app.node.address);
    relay.clearRetainingCapacity();
    turn(s);
}
pub fn close(u: *Ui) void {
    app.settings = null;
    u.focus = 0;
}
/// What was typed stays while moving between sections.
fn turn(s: Section) void {
    app.settings = s;
    problem = "";
    saved_at = -9999;
    fresh = true;
    showing = false;
    if (s != .sounds) return;
    _ = kept.reset(.free_all);
    inputs = audio.devices(kept.allocator(), true);
    outputs = audio.devices(kept.allocator(), false);
}

/// Whether the recovery words are in plain sight.
var showing = false;
var copied_at: i64 = -9999;

/// Called once it is clear who is asking.
pub fn reveal() void {
    if (app.settings == .recovery) showing = true;
}

fn recovery(u: *Ui, p: *Page) void {
    heading(u, p, "Recovery words");
    say(u, p, "These 24 words are your account. If you lose this computer, they are the only way back, and nobody can reset them for you. Write them down, or keep them in a password manager. Anybody who has them can be you.", kit.c.muted);
    p.y += 12;
    if (showing) {
        const box: Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 8 * 30 + 24 };
        u.c.round(box, 9, kit.c.side);
        u.c.border(box, @splat(9), 1, kit.c.line);
        const list_ = core.words.write(app.node.seed);
        for (list_, 0..) |w, i| {
            // Down each column, like a written list.
            const x = box.x + 18 + @as(f32, @floatFromInt(i / 8)) * (box.w - 18) / 3;
            const y = box.y + 12 + @as(f32, @floatFromInt(i % 8)) * 30;
            const n = print("{d}", .{i + 1});
            _ = u.label(kit.body, n, x + 20 - u.t.width(kit.body, n), y, 30, 24, kit.c.muted);
            _ = u.label(text(15, 550), w, x + 30, y, 30, 120, kit.c.text);
        }
        p.y += box.h + 12;
        const w = kit.buttonWidth(u, "Hide words");
        if (kit.button(u, id(.{"hide-words"}), "Hide words", .{ .x = p.x, .y = p.y, .w = w, .h = kit.button_height }, .{})) showing = false;
        const recent = u.now - copied_at < 1600;
        if (kit.button(u, id(.{"copy-words"}), if (recent) "Copied" else "Copy", .{ .x = p.x + w + 10, .y = p.y, .w = kit.buttonWidth(u, "Copied"), .h = kit.button_height }, .{ .name = "Copy" })) {
            husk.copy(std.mem.join(app.arena(), " ", &list_) catch "");
            copied_at = u.now;
            husk.redrawIn(1620);
        }
        p.y += kit.button_height;
    } else if (button(u, p, "Show words", .{})) dialogs.open(.words);

    p.y += 28;
    heading(u, p, "Backup file");
    say(u, p, "Your friends, servers, settings and messages in one encrypted file. Only your words open it, so you can keep it anywhere. Save a new one now and then.", kit.c.muted);
    p.y += 12;
    const y = p.y;
    if (button(u, p, "Save backup", .{})) if (husk.saveFile("Quikk backup.quikk")) |path| {
        problem = "";
        saved_at = -9999;
        if (app.ask("backup", .{ .value = path })) |_| {
            saved_at = u.now;
            husk.redrawIn(4020);
        } else |e| problem = app.explain(e);
    };
    if (u.now - saved_at < 4000) _ = u.label(kit.body, "Saved", p.x + kit.buttonWidth(u, "Save backup") + 12, y, kit.button_height, 200, kit.c.muted);
    if (problem.len > 0) {
        p.y += 8;
        say(u, p, problem, kit.c.danger);
    }

    p.y += 28;
    heading(u, p, "On this computer");
    say(u, p, if (app.in_keychain) "Everything Quikk saves here is encrypted. The key is kept by " ++ husk.secrets.name ++ "." else "Your messages are encrypted, but Quikk could not use a keychain here, so the key is in a file next to them. Whoever can read your files can read your messages.", kit.c.muted);
}

pub fn list(u: *Ui, r: Rect) void {
    _ = u.label(kit.display(18, 700), "Settings", r.x + 16, 0, 55, r.w - 32, kit.c.text);
    const x = r.x + 8;
    var y = r.y + 10;
    for (sections) |s| {
        const on = app.settings == s[0];
        const box: Rect = .{ .x = x, .y = y + 1, .w = r.w - 16, .h = 40 };
        const b = u.button(id(.{ "section", s[1] }), s[1], box);
        if (on) u.c.round(box, 9, kit.activeColor()) else if (b.hover) u.c.round(box, 9, kit.hoverColor());
        kit.icon(u, s[2], x + 10, y + 12, 18, if (on) kit.c.accent_text else if (b.hover) kit.c.text else kit.c.muted);
        _ = u.label(text(15, 550), s[1], x + 38, box.y, box.h, box.w - 46, if (on or b.hover) kit.c.text else kit.c.muted);
        if (b.clicked and !on) turn(s[0]);
        y += 42;
    }
}

pub fn page(u: *Ui, r: Rect) void {
    const key = id(.{"settings-page"});
    if (fresh) {
        fresh = false;
        u.focus = 0;
        _ = u.scrolls.remove(key);
    }
    const now = app.settings.?;
    for (sections) |s| if (s[0] == now) kit.topBar(u, r, s[2], s[1], "", 60);
    if (kit.iconButton(u, id(.{"close-settings"}), "Close settings", icons.x, .{ .x = r.right() - 46, .y = 10.5, .w = 34, .h = 34 }, .{})) return close(u);

    // In line with the title above.
    const view: Rect = .{ .x = r.x, .y = 56, .w = r.w, .h = r.h - 56 };
    const top = view.y - u.scroll(key, view, content);
    var p: Page = .{ .x = r.x + 48, .y = top + 28, .w = @min(520, r.w - 96), .top = top, .rect = view };
    switch (now) {
        .profile => profile(u, &p),
        .recovery => recovery(u, &p),
        .appearance => appearance(u, &p),
        .sounds => sounds(u, &p),
        .privacy => privacy(u, &p),
        .relays => relays(u, &p),
        .updates => updates(u, &p),
    }
    const h = p.y - top + 28;
    u.endScroll(key, view, content);
    if (@abs(h - content) > 0.1) {
        content = h;
        u.again = true;
    }
}

fn button(u: *Ui, p: *Page, label: []const u8, o: kit.ButtonOptions) bool {
    defer p.y += kit.button_height;
    return kit.button(u, id(.{ "set", label }), label, .{ .x = p.x, .y = p.y, .w = kit.buttonWidth(u, label), .h = kit.button_height }, o);
}

/// A field with its button beside it. True when it should be used.
fn entry(u: *Ui, p: *Page, label: []const u8, buf: *Buffer, hint: []const u8, action: []const u8, enabled: bool) bool {
    heading(u, p, label);
    const bw = kit.buttonWidth(u, action);
    const f = kit.input(u, id(.{ "set-field", label }), label, .{ .x = p.x, .y = p.y, .w = p.w - bw - 10, .h = kit.input_height }, buf, .{ .max = 200, .placeholder = hint });
    const go = kit.button(u, id(.{ "set", action }), action, .{ .x = p.x + p.w - bw, .y = p.y, .w = bw, .h = kit.input_height }, .{ .enabled = enabled });
    p.y += kit.input_height + 8;
    if (f.changed) problem = "";
    if (problem.len > 0) {
        say(u, p, problem, kit.c.danger);
        p.y += 4;
    }
    return enabled and (go or f.submit);
}

// ---------------------------------------------------------------- sections

fn profile(u: *Ui, p: *Page) void {
    const me = app.me();
    var submit = false;
    heading(u, p, "Picture");
    kit.avatar(u, me, p.x, p.y, 72, .{ .me = true });
    const pick = if (me.picture == null) "Choose picture" else "Change picture";
    const pw = kit.buttonWidth(u, pick);
    const by = p.y + (72.0 - kit.button_height) / 2.0;
    if (kit.button(u, id(.{"pick"}), pick, .{ .x = p.x + 90, .y = by, .w = pw, .h = kit.button_height }, .{})) problem = app.choosePicture() orelse "";
    if (me.picture != null and kit.button(u, id(.{"unpick"}), "Remove", .{ .x = p.x + 98 + pw, .y = by, .w = kit.buttonWidth(u, "Remove"), .h = kit.button_height }, .{ .name = "Remove picture" })) app.removePicture();
    p.y += 72 + 8;
    say(u, p, if (problem.len > 0) problem else "Everybody you talk to sees it. Without one, you have a face of your own.", if (problem.len > 0) kit.c.danger else kit.c.muted);
    p.y += 20;
    heading(u, p, "Username");
    const box: Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = kit.input_height };
    submit = kit.input(u, id(.{"set-name"}), "Username", box, &name, .{ .max = 20 }).submit;
    const tag = app.tagOf(me);
    const tw = u.t.width(kit.body, tag);
    _ = u.label(kit.body, tag, box.right() - 13 - tw, box.y, box.h, 130, kit.c.muted);
    p.y += kit.input_height + 8;
    const valid = core.names.valid(name.items);
    if (valid) say(u, p, print("The number comes from your key, so it is always yours. In full it is {s}, which people only see when two names look the same.", .{app.fullHandleOf(me)[me.name.len..]}), kit.c.muted) else say(u, p, "Use 2 to 20 letters, numbers or underscores.", if (name.items.len > 1) kit.c.danger else kit.c.muted);
    p.y += 20;

    heading(u, p, "About you");
    submit = kit.input(u, id(.{"set-bio"}), "About you", .{ .x = p.x, .y = p.y, .w = p.w, .h = kit.input_height }, &bio, .{ .max = 240 }).submit or submit;
    p.y += kit.input_height + 16;
    const changed = !std.mem.eql(u8, trimmed(&bio), app.my_bio) or !std.mem.eql(u8, name.items, app.my_name);
    const beside = p.x + kit.buttonWidth(u, "Save profile") + 14;
    const at = p.y;
    if ((button(u, p, "Save profile", .{ .kind = .primary, .enabled = valid and changed }) or submit) and valid and changed) {
        app.setProfile(name.items, trimmed(&bio));
        saved_at = u.now;
        husk.redrawIn(2020);
    }
    if (u.now - saved_at < 2000) _ = u.label(kit.body, "Saved", beside, at, kit.button_height, 100, kit.c.muted);
    p.y += 32;

    heading(u, p, "Status");
    var x = p.x;
    inline for (.{ .{ "Online", .online }, .{ "Idle", .idle }, .{ "Busy", .busy }, .{ "Offline", .offline } }) |s| {
        var hit = false;
        x += kit.radio(u, id(.{ "status", s[0] }), s[0], x, p.y, me.presence == s[1], &hit) + 22;
        if (hit) _ = app.run("status", .{ .value = @tagName(@as(models.Presence, s[1])) });
    }
    p.y += kit.line_height;
}

fn appearance(u: *Ui, p: *Page) void {
    const w = @min(210, (p.w - 16) / 2);
    const h = @round(w * 0.6);
    var x = p.x;
    for ([_]bool{ false, true }) |light| {
        const c = if (light) kit.light else kit.dark;
        const label = if (light) "Light" else "Dark";
        const on = app.light == light;
        const box: Rect = .{ .x = x, .y = p.y, .w = w, .h = h };
        const b = u.button(id(.{ "theme", label }), label, .{ .x = x, .y = p.y, .w = w, .h = h + 34 });
        // The window itself, in small.
        u.c.round(box, 12, c.main);
        u.c.roundEach(.{ .x = x, .y = p.y, .w = @round(w * 0.38), .h = h }, .{ 12, 0, 0, 12 }, c.side);
        u.c.roundEach(.{ .x = x, .y = p.y, .w = @round(w * 0.12), .h = h }, .{ 12, 0, 0, 12 }, c.rail);
        u.c.round(.{ .x = x + w * 0.03, .y = p.y + 10, .w = w * 0.06, .h = w * 0.06 }, 4, c.accent);
        for ([_]f32{ 0.17, 0.13, 0.19 }, 0..) |part, i| u.c.round(.{ .x = x + w * 0.16, .y = p.y + 14 + 14 * @as(f32, @floatFromInt(i)), .w = w * part, .h = 5 }, 2.5, c.muted.fade(0.55));
        for ([_]f32{ 0.3, 0.46, 0.38 }, 0..) |part, i| u.c.round(.{ .x = x + w * 0.44, .y = p.y + 14 + 14 * @as(f32, @floatFromInt(i)), .w = w * part, .h = 5 }, 2.5, c.text.fade(0.7));
        u.c.round(.{ .x = x + w * 0.43, .y = p.y + h - 24, .w = w * 0.52, .h = 14 }, 5, c.raised);
        if (on) u.c.border(box.inset(-3, -3), @splat(15), 2, kit.c.accent_text) else u.c.border(box, @splat(12), 1, if (b.hover) kit.c.muted else kit.c.line);
        _ = u.label(text(15, if (on) 650 else 400), label, x + 2, p.y + h + 12, kit.line_height, w, if (on or b.hover) kit.c.text else kit.c.muted);
        if (b.clicked) app.setLight(light);
        x += w + 16;
    }
    p.y += h + 34;
}

fn sounds(u: *Ui, p: *Page) void {
    heading(u, p, "Volume");
    var x = p.x;
    inline for (.{ .{ "Off", .off }, .{ "Quiet", .quiet }, .{ "Normal", .normal }, .{ "Loud", .loud } }) |s| {
        var hit = false;
        x += kit.radio(u, id(.{ "volume", s[0] }), s[0], x, p.y, app.sounds.volume == s[1], &hit) + 22;
        if (hit) app.setVolume(s[1]);
    }
    p.y += kit.line_height + 8;
    say(u, p, "For new messages, and when somebody joins, leaves or shows their screen in your voice channel. Messages stay silent while you are busy.", kit.c.muted);
    p.y += 28;

    heading(u, p, "Notifications");
    x = p.x;
    inline for (.{ .{ "None", .off }, .{ "Name only", .names }, .{ "Name and message", .all } }) |s| {
        var hit = false;
        x += kit.radio(u, id(.{ "notices", s[0] }), s[0], x, p.y, app.sounds.notices == s[1], &hit) + 22;
        if (hit) app.setNotices(s[1]);
    }
    p.y += kit.line_height + 8;
    say(u, p, "Your system shows them while Quikk is not in front, and may keep them in a list.", kit.c.muted);
    p.y += 28;

    choices(u, p, "Microphone", inputs, true);
    choices(u, p, "Speakers", outputs, false);

    heading(u, p, "Talk");
    if (line(u, p, "talk", "Whenever you speak", app.talkKey() == null)) app.chooseTalk(null);
    for (std.enums.values(husk.held.Key)) |k| {
        if (line(u, p, @tagName(k), print("While you hold {s}", .{k.label()}), app.talkKey() == k)) app.chooseTalk(k);
    }
    p.y += 4;
    if (husk.held.onlyHere()) say(u, p, "Your desktop only tells Quikk about keys while its window is in front, so a key does not work from inside a game.", kit.c.muted);
}

/// One choice on a line of its own.
fn line(u: *Ui, p: *Page, key: []const u8, label: []const u8, on: bool) bool {
    var hit = false;
    _ = kit.radio(u, id(.{ "line", key }), label, p.x, p.y, on, &hit);
    p.y += kit.line_height + 6;
    return hit;
}
fn choices(u: *Ui, p: *Page, title: []const u8, all: []const audio.Device, input: bool) void {
    heading(u, p, title);
    const now = if (input) audio.microphone else audio.speakers;
    if (line(u, p, print("{s} default", .{title}), "Same as the system", now.len == 0)) app.useDevice(input, "");
    var there = now.len == 0;
    for (all) |d| {
        const on = std.mem.eql(u8, d.key, now);
        there = there or on;
        if (line(u, p, print("{s} {s}", .{ title, d.key }), d.name, on)) app.useDevice(input, d.key);
    }
    if (!there) say(u, p, "The one you chose is not connected, so Quikk uses the one of the system.", kit.c.muted);
    p.y += 22;
}

fn privacy(u: *Ui, p: *Page) void {
    const m = &app.model;
    heading(u, p, "Your IP address");
    var hit = false;
    const w = kit.radio(u, id(.{"ip-hidden"}), "Hidden", p.x, p.y, m.hidden, &hit);
    if (hit) _ = app.run("direct", .{ .value = "off" });
    _ = kit.radio(u, id(.{"ip-shown"}), "Shown to friends", p.x + w + 22, p.y, !m.hidden, &hit);
    if (hit and m.hidden) _ = app.run("direct", .{ .value = "on" });
    p.y += kit.line_height + 8;
    say(u, p, if (m.hidden) "Everything goes through relays. Friends never see your address, and relays can't read what you send." else "Friends connect straight to you when they can, which is a little faster. They see your address.", kit.c.muted);
    if (m.hidden) return;
    p.y += 28;
    const changed = !std.mem.eql(u8, trimmed(&address), app.node.address);
    if (entry(u, p, "Public address (optional)", &address, print("example.org:{d}", .{m.port}), "Save address", changed)) {
        problem = "";
        _ = app.ask("address", .{ .value = trimmed(&address) }) catch |e| {
            problem = app.explain(e);
        };
    }
    say(u, p, "It helps friends reach you if you opened a port yourself.", kit.c.muted);
}

fn updates(u: *Ui, p: *Page) void {
    const now = core.update.look();
    say(u, p, "You have version " ++ core.update.version ++ ".", kit.c.text);
    p.y += 28;
    heading(u, p, "Install new versions");
    if (app.obstacle) |why| {
        say(u, p, app.explain(why), kit.c.muted);
        p.y += 12;
        if (button(u, p, "Open download page", .{})) husk.openLink(core.update.page);
        return;
    }
    const on = app.updates == true;
    var hit = false;
    const w = kit.radio(u, id(.{"updates-off"}), "Off", p.x, p.y, !on, &hit);
    if (hit and on) app.setUpdates(false);
    _ = kit.radio(u, id(.{"updates-on"}), "By itself", p.x + w + 22, p.y, on, &hit);
    if (hit and !on) app.setUpdates(true);
    p.y += kit.line_height + 8;
    say(u, p, "Quikk asks GitHub when it starts, and hears about new versions from the network while it is open. GitHub sees your IP address. Only versions with our signature are installed.", kit.c.muted);
    if (@import("builtin").os.tag == .macos and app.in_keychain) {
        p.y += 8;
        say(u, p, "After an update, your Mac may ask whether Quikk can use its key in your keychain. Choose Always Allow.", kit.c.muted);
    }
    p.y += 20;
    if (now.state == .ready) {
        say(u, p, print("Version {s} is installed and starts the next time you open Quikk.", .{now.ready[0..now.ready_len]}), kit.c.text);
        p.y += 12;
        if (button(u, p, "Restart now", .{ .kind = .primary })) app.restart();
        return;
    }
    if (!on) {
        if (now.out_len > 0) say(u, p, print("Version {s} is out.", .{now.out[0..now.out_len]}), kit.c.text) else return;
        p.y += 12;
        if (button(u, p, "Open download page", .{})) husk.openLink(core.update.page);
        return;
    }
    switch (now.state) {
        .checking => say(u, p, "Looking for a new version.", kit.c.muted),
        .loading => say(u, p, "Downloading a new version.", kit.c.muted),
        .current => say(u, p, "This is the newest version.", kit.c.muted),
        .failed => say(u, p, switch (now.problem) {
            error.NotAllowed, error.NotSigned, error.BadNews, error.WrongFile, error.DoesNotRun, error.NotForThisSystem, error.NotMoved, error.NotInstalled => app.explain(now.problem),
            else => "GitHub could not be reached. Quikk tries again later.",
        }, kit.c.danger),
        .idle, .ready => {},
    }
    if (now.state == .checking or now.state == .loading) return;
    p.y += 12;
    if (button(u, p, "Check now", .{})) core.update.checkNow();
}

fn relays(u: *Ui, p: *Page) void {
    const m = &app.model;
    say(u, p, print("Connected to {d} {s} and {d} {s}.", .{ m.links, plural(m.links, "person", "people"), m.relays, plural(m.relays, "relay", "relays") }), kit.c.text);
    p.y += 28;

    if (entry(u, p, "Add a relay (optional)", &relay, "relay.example.org:47110", "Add relay", trimmed(&relay).len > 0)) {
        problem = "";
        if (app.ask("relay", .{ .value = trimmed(&relay) })) |_| relay.clearRetainingCapacity() else |e| {
            problem = app.explain(e);
        }
    }
    say(u, p, "Quikk finds relays by itself once it knows one.", kit.c.muted);
    p.y += 28;

    const on = m.offer == true;
    heading(u, p, "Relay for others");
    var hit = false;
    const w = kit.radio(u, id(.{"relay-off"}), "Don't relay", p.x, p.y, !on, &hit);
    if (hit) app.setRelaying(false);
    _ = kit.radio(u, id(.{"relay-on"}), "Be a relay", p.x + w + 22, p.y, on, &hit);
    if (hit and !on) app.setRelaying(true);
    p.y += kit.line_height + 8;
    say(u, p, switch (m.reach) {
        .open => if (on) print("Working. {d} {s} connected through this computer.", .{ m.guests, plural(m.guests, "other is", "others are") }) else "Others can reach this computer, so it can be a relay.",
        .closed => print("Others can't reach this computer. To be a relay, let TCP port {d} through your router and firewall.", .{m.port}),
        .unknown => "Quikk checks whether this computer can be a relay once it is connected to one.",
    }, kit.c.muted);
    if (on) say(u, p, "Uses about 100 MB an hour for a call between two people, and up to 128 MB of storage. Your IP address is public, without your name.", kit.c.muted);
}
