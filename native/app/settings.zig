//! Settings: a page of its own, with its sections where the channels are otherwise.
const std = @import("std");
const husk = @import("husk");
const core = @import("core");
const app = @import("app.zig");
const kit = @import("kit.zig");
const icons = @import("icons.zig");
const models = @import("model.zig");
const dialogs = @import("dialogs.zig");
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

pub const Section = enum { profile, certified, appearance, sounds, privacy, relays };
const sections = [_]struct { Section, []const u8, []const u8 }{
    .{ .profile, "Profile", icons.user_round },
    .{ .certified, "Certified name", icons.shield_check },
    .{ .appearance, "Appearance", icons.palette },
    .{ .sounds, "Sounds", icons.volume_2 },
    .{ .privacy, "Privacy", icons.eye_off },
    .{ .relays, "Relays", icons.waypoints },
};

var fresh = false;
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
    set(&name, if (lockedName()) app.me().name else app.my_name);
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
}

/// A name that is on the chain, or on its way there, can no longer change.
fn lockedName() bool {
    const s = app.model.claim;
    return std.mem.eql(u8, s, "certified") or std.mem.eql(u8, s, "pending");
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
        .certified => certified(u, &p),
        .appearance => appearance(u, &p),
        .sounds => sounds(u, &p),
        .privacy => privacy(u, &p),
        .relays => relays(u, &p),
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
    const locked = lockedName();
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
    if (locked) {
        u.c.border(box, @splat(9), 1, kit.c.line);
        _ = u.label(kit.body, me.name, box.x + 13, box.y, box.h, 300, kit.c.muted);
    } else submit = kit.input(u, id(.{"set-name"}), "Username", box, &name, .{ .max = 20 }).submit;
    const tag = print("#{s}", .{&me.tag});
    const tw = u.t.width(kit.body, tag);
    _ = u.label(kit.body, tag, box.right() - 13 - tw, box.y, box.h, 80, kit.c.muted);
    p.y += kit.input_height + 8;
    const valid = core.chain.validName(name.items);
    if (locked) say(u, p, "A certified name can't change.", kit.c.muted) else if (valid) say(u, p, "The number comes from your key, so it is always yours.", kit.c.muted) else say(u, p, "Use 2 to 20 letters, numbers or underscores.", if (name.items.len > 1) kit.c.danger else kit.c.muted);
    p.y += 20;

    heading(u, p, "About you");
    submit = kit.input(u, id(.{"set-bio"}), "About you", .{ .x = p.x, .y = p.y, .w = p.w, .h = kit.input_height }, &bio, .{ .max = 240 }).submit or submit;
    p.y += kit.input_height + 16;
    const changed = !std.mem.eql(u8, trimmed(&bio), app.my_bio) or (!locked and !std.mem.eql(u8, name.items, app.my_name));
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

fn certified(u: *Ui, p: *Page) void {
    const m = &app.model;
    const me = app.me();
    const is = struct {
        fn is(s: []const u8) bool {
            return std.mem.eql(u8, app.model.claim, s);
        }
    }.is;
    if (is("certified")) {
        heading(u, p, print("{s} is certified as yours.", .{app.handleOf(me)}));
        return say(u, p, if (me.crowd <= 1) "The chain shows it belongs to one of 1 enrolled person, so it is not hidden yet." else print("The chain shows it belongs to one of {d} enrolled people, not which one.", .{me.crowd}), kit.c.muted);
    }
    if (is("revoked")) return say(u, p, "Your certificate was revoked. This key can't certify another name.", kit.c.muted);
    if (is("pending")) return say(u, p, print("Certifying {s}. This takes a few seconds.", .{m.claimed}), kit.c.muted);
    if (is("taken")) {
        say(u, p, print("{s} went to somebody else first. Choose another name in Profile.", .{m.claimed}), kit.c.danger);
        p.y += 12;
    }
    say(u, p, "Proves to everybody that this name is yours. It can't be changed afterwards.", kit.c.text);
    p.y += 12;
    say(u, p, print("{d} {s} enrolled. The more there are, the better you are hidden.", .{ m.enrolled, plural(m.enrolled, "person is", "people are") }), kit.c.muted);
    p.y += 20;
    const named = app.my_name.len > 0;
    if (button(u, p, if (named) print("Certify {s}#{s}", .{ app.my_name, &me.tag }) else "Certify name", .{ .kind = .primary, .enabled = named, .name = "Certify name" }))
        _ = app.run("claim", .{ .name = app.my_name });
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

fn relays(u: *Ui, p: *Page) void {
    const m = &app.model;
    say(u, p, print("Connected to {d} {s} and {d} {s}. Chain has {d} {s}.", .{ m.links, plural(m.links, "person", "people"), m.relays, plural(m.relays, "relay", "relays"), m.height, plural(m.height, "block", "blocks") }), kit.c.text);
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
