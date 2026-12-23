//! Everything that opens above the page: dialogs, small popovers and the notice bar.
const std = @import("std");
const husk = @import("husk");
const core = @import("core");
const app = @import("app.zig");
const kit = @import("kit.zig");
const icons = @import("icons.zig");
const emoji = @import("emoji.zig");
const models = @import("model.zig");
const chat = @import("chat.zig");
const gpa = std.heap.c_allocator;
const Ui = kit.Ui;
const Rect = kit.Rect;
const Buffer = kit.Buffer;
const id = kit.id;
const text = kit.text;
const same = models.same;

var first = true;
var name: Buffer = .empty;
var bio: Buffer = .empty;
var address: Buffer = .empty;
var relay: Buffer = .empty;
var code: Buffer = .empty;
var query: Buffer = .empty;
var problem: []const u8 = "";
var my_code: []const u8 = "";
var copied_at: i64 = -9999;
var voice = false;
var choice: usize = 0;
var measured: f32 = 0;

fn set(b: *Buffer, value: []const u8) void {
    b.clearRetainingCapacity();
    b.appendSlice(gpa, value) catch {};
}
fn trimmed(b: *const Buffer) []const u8 {
    return std.mem.trim(u8, b.items, " \t\n");
}
fn print(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(app.arena(), f, args) catch "";
}
fn plural(n: usize, one: []const u8, many: []const u8) []const u8 {
    return if (n == 1) one else many;
}

pub fn open(d: app.Dialog) void {
    app.dialog = d;
    app.popover = null;
    first = true;
    for ([_]*Buffer{ &name, &bio, &address, &relay, &code, &query }) |b| b.clearRetainingCapacity();
    problem = "";
    copied_at = -9999;
    voice = false;
    choice = 0;
    switch (d) {
        .settings => {
            set(&name, if (lockedName()) app.me().name else app.my_name);
            set(&bio, app.my_bio);
            set(&address, app.node.address);
        },
        .friend => my_code = app.invite(null),
        .invite => |s| my_code = app.invite(s),
        // Points into data that is rebuilt whenever news arrives.
        .channel => |c| app.dialog = .{ .channel = .{ .space = c.space, .category = gpa.dupe(u8, c.category) catch "" } },
        else => {},
    }
}

/// A name that is on the chain, or on its way there, can no longer change.
fn lockedName() bool {
    const s = app.model.claim;
    return std.mem.eql(u8, s, "certified") or std.mem.eql(u8, s, "pending");
}

// ---------------------------------------------------------------- frame

const Page = struct { x: f32, y: f32, w: f32, top: f32, rect: Rect };
const modal_key = id(.{"modal"});

fn begin(u: *Ui, title: []const u8) Page {
    if (first) {
        first = false;
        measured = 0;
        u.focus = 0;
        _ = u.scrolls.remove(modal_key);
    }
    u.c.rect(.{ .x = 0, .y = 0, .w = u.w, .h = u.h }, kit.c.scrim);
    const h = @min(measured, u.h - 24);
    const r: Rect = .{ .x = @round((u.w - 440) / 2), .y = @round((u.h - h) / 2), .w = 440, .h = h };
    u.openLayer(r, true);
    if (u.clickedOutside(r)) app.closeDialog(u);
    u.c.shadow(r, 16, 40, 16, kit.c.shadow);
    u.c.round(r, 16, kit.c.main);
    u.c.border(r, @splat(16), 1, kit.c.line);
    const inner = r.inset(1, 1);
    u.bar_inset = 14; // clear of the round corners
    const top = inner.y - u.scroll(modal_key, inner, measured - 2);
    const x = r.x + 21;
    _ = u.label(kit.display(22, 700), title, x, top + 20, 34, 340, kit.c.text);
    if (kit.iconButton(u, id(.{"close"}), "Close", icons.x, .{ .x = r.right() - 55, .y = top + 20, .w = 34, .h = 34 }, .{})) app.closeDialog(u);
    return .{ .x = x, .y = top + 72, .w = 398, .top = top, .rect = inner };
}
fn finish(u: *Ui, p: Page) void {
    const h = p.y - p.top + 20 + 2;
    u.endScroll(modal_key, p.rect, measured - 2);
    u.bar_inset = 2;
    if (@abs(h - measured) > 0.1) {
        measured = h;
        u.again = true;
    }
}

fn say(u: *Ui, p: *Page, message: []const u8, color: kit.Color) void {
    p.y += u.paragraph(kit.body, message, p.x, p.y, kit.line_height, p.w, color);
}
fn title_(u: *Ui, p: *Page, label: []const u8) void {
    _ = u.label(text(15, 600), label, p.x, p.y, kit.line_height, p.w, kit.c.text);
    p.y += kit.line_height + 6;
}
fn field(u: *Ui, p: *Page, label: []const u8, buf: *Buffer, o: husk.ui.FieldOptions) Ui.FieldResult {
    title_(u, p, label);
    defer p.y += kit.input_height;
    return kit.input(u, id(.{ "field", label }), label, .{ .x = p.x, .y = p.y, .w = p.w, .h = kit.input_height }, buf, o);
}
fn divider(u: *Ui, p: *Page) void {
    u.c.rect(.{ .x = p.x, .y = p.y, .w = p.w, .h = 1 }, kit.c.line);
    p.y += 17;
}
fn act(u: *Ui, p: *Page, label: []const u8, o: kit.ButtonOptions) bool {
    defer p.y += kit.button_height;
    return kit.action(u, id(.{ "act", label }), label, p.x, p.y, p.w, o);
}

pub fn draw(u: *Ui) void {
    switch (app.dialog.?) {
        .settings => settings(u),
        .relay => askToRelay(u),
        .switcher => switcher(u),
        .friend => {
            var p = begin(u, "Add a friend");
            codeBox(u, &p, "Your code");
            p.y += 18;
            say(u, &p, "Send it to a friend, or paste theirs below. One of you needs to do this, not both.", kit.c.muted);
            p.y += 18;
            codeForm(u, &p, "Their code", "Add friend", true);
            finish(u, p);
        },
        .invite => {
            var p = begin(u, "Invite people");
            codeBox(u, &p, "Server code");
            p.y += 18;
            say(u, &p, "Anyone with this code can join and read what has been said here, and it can't be taken back. Send it privately.", kit.c.muted);
            finish(u, p);
        },
        .server => {
            var p = begin(u, "Create a server");
            const f = field(u, &p, "Server name", &name, .{ .max = 40, .placeholder = "Sunday Sketch Club", .autofocus = true });
            p.y += 14;
            say(u, &p, "It starts with one text channel and one voice channel.", kit.c.muted);
            p.y += 14;
            const ready = trimmed(&name).len > 0;
            if ((act(u, &p, "Create server", .{ .kind = .primary, .enabled = ready }) or f.submit) and ready) {
                app.createServer(trimmed(&name));
                app.closeDialog(u);
            }
            p.y += 18;
            codeForm(u, &p, "Or join one with a code", "Join server", false);
            finish(u, p);
        },
        .channel => |c| channel(u, c.space, c.category),
    }
}

fn codeBox(u: *Ui, p: *Page, label: []const u8) void {
    title_(u, p, label);
    const box: Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = 51.75 };
    u.c.round(box, 9, kit.c.side);
    u.c.border(box, @splat(9), 1, kit.c.line);
    _ = u.label(.{ .family = .mono, .size = 13 }, my_code, box.x + 13, box.y, box.h, box.w - 13 - 101, kit.c.muted);
    const age = u.now - copied_at;
    if (kit.button(u, id(.{"copy"}), if (age < 1600) "Copied" else "Copy", .{ .x = box.right() - 91, .y = box.y + 7, .w = 84, .h = kit.button_height }, .{ .name = "Copy" })) {
        husk.copy(my_code);
        copied_at = u.now;
        husk.redrawIn(1620);
    }
    p.y += box.h;
}

fn codeForm(u: *Ui, p: *Page, label: []const u8, action: []const u8, autofocus: bool) void {
    divider(u, p);
    const f = field(u, p, label, &code, .{ .max = 4096, .placeholder = "quikk:", .autofocus = autofocus });
    if (f.changed) problem = "";
    if (problem.len > 0) {
        p.y += 12;
        say(u, p, problem, kit.c.danger);
    }
    p.y += 12;
    const ready = trimmed(&code).len > 0;
    if ((act(u, p, action, .{ .kind = .primary, .enabled = ready }) or f.submit) and ready) {
        if (app.accept(trimmed(&code))) |why| problem = why else app.closeDialog(u);
    }
}

fn channel(u: *Ui, space: app.Hash, category: []const u8) void {
    var p = begin(u, "Create a channel");
    title_(u, &p, "Type");
    var hit = false;
    const w = kit.radio(u, id(.{"kind-text"}), "Text", p.x, p.y, !voice, &hit);
    if (hit) voice = false;
    _ = kit.radio(u, id(.{"kind-voice"}), "Voice", p.x + w + 20, p.y, voice, &hit);
    if (hit) voice = true;
    p.y += kit.line_height + 16;
    const f = field(u, &p, "Channel name", &name, .{ .max = 40, .autofocus = true });
    const typed = trimmed(&name);
    var final: []const u8 = typed;
    if (!voice) {
        var out: std.ArrayList(u8) = .empty;
        var words = std.mem.tokenizeAny(u8, typed, " \t");
        while (words.next()) |x| {
            if (out.items.len > 0) out.append(app.arena(), '-') catch {};
            for (x) |ch| out.append(app.arena(), std.ascii.toLower(ch)) catch {};
        }
        final = out.items;
    }
    if (!std.mem.eql(u8, final, typed)) {
        p.y += 16;
        say(u, &p, print("It will be called #{s}.", .{final}), kit.c.muted);
    }
    p.y += 16;
    if ((act(u, &p, "Create channel", .{ .kind = .primary, .enabled = final.len > 0 }) or f.submit) and final.len > 0) {
        app.createChannel(space, category, final, voice);
        app.closeDialog(u);
    }
    finish(u, p);
}

// ---------------------------------------------------------------- relaying for others

fn costs(u: *Ui, p: *Page) void {
    for ([_][2][]const u8{
        .{ "Internet", "About 100 MB an hour while two people have a call through it. Messages use very little." },
        .{ "Storage", "Up to 128 MB, for messages to people who are offline." },
        .{ "Your address", "Your IP address becomes public as a relay, without your name." },
        .{ "Always on", "It relays only while Quikk is open." },
    }) |x| {
        title_(u, p, x[0]);
        p.y -= 4;
        say(u, p, x[1], kit.c.muted);
        p.y += 12;
    }
}

fn askToRelay(u: *Ui) void {
    var p = begin(u, "Help others connect?");
    say(u, &p, "Others can reach this computer, so it could be a relay. Relays pass on messages and calls for people who can't connect directly. They can't read or hear them.", kit.c.text);
    p.y += 18;
    costs(u, &p);
    p.y += 6;
    const yes, const no = .{ "Be a relay", "No thanks" };
    const w = kit.buttonWidth(u, yes);
    var answer: ?bool = null;
    if (kit.button(u, id(.{"relay-yes"}), yes, .{ .x = p.x + p.w - w, .y = p.y, .w = w, .h = kit.button_height }, .{ .kind = .primary })) answer = true;
    const nw = kit.buttonWidth(u, no);
    if (kit.button(u, id(.{"relay-no"}), no, .{ .x = p.x + p.w - w - 10 - nw, .y = p.y, .w = nw, .h = kit.button_height }, .{})) answer = false;
    p.y += kit.button_height + 14;
    say(u, &p, "You can change this in Settings.", kit.c.muted);
    finish(u, p);
    if (answer) |on| {
        app.setRelaying(on);
        app.closeDialog(u);
    }
}

/// The same choice in Settings, with how it is going.
fn relaying(u: *Ui, p: *Page) void {
    const m = &app.model;
    const on = m.offer == true;
    title_(u, p, "Relay for others");
    var hit = false;
    const w = kit.radio(u, id(.{"relay-off"}), "Don't relay", p.x, p.y, !on, &hit);
    if (hit) app.setRelaying(false);
    _ = kit.radio(u, id(.{"relay-on"}), "Be a relay", p.x + w + 18, p.y, on, &hit);
    if (hit and !on) app.setRelaying(true);
    p.y += kit.line_height + 6;
    const state = switch (m.reach) {
        .open => if (on) print("Working. {d} {s} connected through this computer.", .{ m.guests, plural(m.guests, "other is", "others are") }) else "Others can reach this computer, so it can be a relay.",
        .closed => print("Others can't reach this computer. To be a relay, let TCP port {d} through your router and firewall.", .{m.port}),
        .unknown => "Quikk checks whether this computer can be a relay once it is connected to one.",
    };
    say(u, p, state, kit.c.muted);
    if (on) say(u, p, "Uses about 100 MB an hour for a call between two people, and up to 128 MB of storage. Your IP address is public, without your name.", kit.c.muted);
    p.y += 18;
}

// ---------------------------------------------------------------- settings

fn settings(u: *Ui) void {
    var p = begin(u, "Settings");
    const me = app.me();
    const locked = lockedName();
    var submit = false;
    const tag = print("#{s}", .{&me.tag});
    const tw = u.t.width(kit.body, tag);
    if (locked) {
        title_(u, &p, "Username");
        const box: Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = kit.input_height };
        u.c.border(box, @splat(9), 1, kit.c.line);
        _ = u.label(kit.body, me.name, box.x + 13, box.y, box.h, 300, kit.c.muted);
        p.y += kit.input_height;
    } else submit = field(u, &p, "Username", &name, .{ .max = 20, .placeholder = "What should people call you?", .autofocus = true }).submit;
    _ = u.label(kit.body, tag, p.x + p.w - 13 - tw, p.y - kit.input_height, kit.input_height, 80, kit.c.muted);
    p.y += 6;
    const valid = core.chain.validName(name.items);
    const odd = name.items.len > 1 and !valid;
    say(u, &p, if (odd) "Use 2 to 20 letters, numbers or underscores." else "The number comes from your key, so it is always yours.", if (odd) kit.c.danger else kit.c.muted);
    p.y += 14;
    submit = field(u, &p, "About you", &bio, .{ .max = 240, .autofocus = locked }).submit or submit;
    p.y += 14;
    if ((act(u, &p, "Save profile", .{ .kind = .primary, .enabled = valid }) or submit) and valid) {
        app.setProfile(name.items, trimmed(&bio));
        app.closeDialog(u);
    }

    p.y += 18;
    title_(u, &p, "Status");
    var x = p.x;
    inline for (.{ .{ "Online", .online }, .{ "Idle", .idle }, .{ "Busy", .busy }, .{ "Offline", .offline } }) |s| {
        var hit = false;
        x += kit.radio(u, id(.{ "status", s[0] }), s[0], x, p.y, me.presence == s[1], &hit) + 18;
        if (hit) _ = app.run("status", .{ .value = @tagName(@as(models.Presence, s[1])) });
    }
    p.y += kit.line_height + 18;
    title_(u, &p, "Theme");
    var hit = false;
    const dw = kit.radio(u, id(.{"theme-dark"}), "Dark", p.x, p.y, !app.light, &hit);
    if (hit) app.setLight(false);
    _ = kit.radio(u, id(.{"theme-light"}), "Light", p.x + dw + 18, p.y, app.light, &hit);
    if (hit) app.setLight(true);
    p.y += kit.line_height + 18;

    divider(u, &p);
    certificate(u, &p, me);
    p.y += 18;

    const m = &app.model;
    title_(u, &p, "Your IP address");
    hit = false;
    const hw = kit.radio(u, id(.{"ip-hidden"}), "Hidden", p.x, p.y, m.hidden, &hit);
    if (hit) _ = app.run("direct", .{ .value = "off" });
    _ = kit.radio(u, id(.{"ip-shown"}), "Shown to friends", p.x + hw + 18, p.y, !m.hidden, &hit);
    if (hit and m.hidden) _ = app.run("direct", .{ .value = "on" });
    p.y += kit.line_height + 6;
    say(u, &p, if (m.hidden) "Everything goes through relays. Friends never see your address, and relays can't read what you send." else "Friends connect straight to you when they can, which is a little faster. They see your address.", kit.c.muted);
    p.y += 18;
    const f = if (m.hidden)
        field(u, &p, "Add a relay (optional)", &relay, .{ .max = 200, .placeholder = "relay.example.org:47110" })
    else
        field(u, &p, "Public address (optional)", &address, .{ .max = 200, .placeholder = print("example.org:{d}", .{m.port}) });
    p.y += 10;
    say(u, &p, if (m.hidden) "Quikk finds relays by itself once it knows one." else "You can leave this empty. It helps friends reach you if you opened a port yourself.", kit.c.muted);
    if (f.changed) problem = "";
    if (problem.len > 0) {
        p.y += 10;
        say(u, &p, problem, kit.c.danger);
    }
    p.y += 10;
    if (m.hidden) {
        const some = trimmed(&relay).len > 0;
        if ((act(u, &p, "Add relay", .{ .enabled = some }) or f.submit) and some) {
            problem = "";
            if (app.ask("relay", .{ .value = trimmed(&relay) })) |_| relay.clearRetainingCapacity() else |e| {
                problem = app.explain(e);
            }
        }
        p.y += 18;
        summary(u, &p);
        return finish(u, p);
    }
    const changed = !std.mem.eql(u8, trimmed(&address), app.node.address);
    if ((act(u, &p, "Save address", .{ .enabled = changed }) or f.submit) and changed) {
        problem = "";
        _ = app.ask("address", .{ .value = trimmed(&address) }) catch |e| {
            problem = app.explain(e);
        };
    }
    p.y += 18;
    summary(u, &p);
    finish(u, p);
}

fn summary(u: *Ui, p: *Page) void {
    relaying(u, p);
    const m = &app.model;
    say(u, p, print("Connected to {d} {s} and {d} {s}. Chain has {d} {s}.", .{ m.links, plural(m.links, "person", "people"), m.relays, plural(m.relays, "relay", "relays"), m.height, plural(m.height, "block", "blocks") }), kit.c.muted);
}

fn certificate(u: *Ui, p: *Page, me: models.Person) void {
    const m = &app.model;
    const is = struct {
        fn is(s: []const u8) bool {
            return std.mem.eql(u8, app.model.claim, s);
        }
    }.is;
    if (is("certified")) {
        kit.icon(u, icons.shield_check, p.x, p.y + 2, 18, kit.c.accent_text);
        _ = u.label(text(15, 600), print("{s} is certified as yours.", .{app.handleOf(me)}), p.x + 26, p.y, kit.line_height, p.w - 26, kit.c.text);
        p.y += kit.line_height + 6;
        return say(u, p, if (me.crowd <= 1) "The chain shows it belongs to one of 1 enrolled person, so it is not hidden yet." else print("The chain shows it belongs to one of {d} enrolled people, not which one.", .{me.crowd}), kit.c.muted);
    }
    title_(u, p, "Certified name");
    if (is("revoked")) return say(u, p, "Your certificate was revoked. This key can't certify another name.", kit.c.muted);
    if (is("pending")) return say(u, p, print("Certifying {s}. This takes a few seconds.", .{m.claimed}), kit.c.muted);
    if (is("taken")) say(u, p, print("{s} went to somebody else first. Choose another name.", .{m.claimed}), kit.c.muted) else say(u, p, print("Proves to everybody that this name is yours. It can't be changed afterwards. {d} {s} enrolled; the more there are, the better you are hidden.", .{ m.enrolled, plural(m.enrolled, "person is", "people are") }), kit.c.muted);
    p.y += 10;
    const ready = app.my_name.len > 0 and std.mem.eql(u8, name.items, app.my_name);
    if (act(u, p, if (app.my_name.len > 0) print("Certify {s}#{s}", .{ app.my_name, &me.tag }) else "Certify name", .{ .enabled = ready, .name = "Certify name" })) {
        _ = app.run("claim", .{ .name = app.my_name });
    }
}

// ---------------------------------------------------------------- quick switcher

fn switcher(u: *Ui) void {
    var p = begin(u, "Jump to");
    const f = kit.input(u, id(.{"jump"}), "Channel or person", .{ .x = p.x, .y = p.y, .w = p.w, .h = 45.75 }, &query, .{ .placeholder = "Channel or person", .autofocus = true, .max = 60 });
    if (f.changed) choice = 0;
    p.y += 45.75 + 18;
    const Target = struct { label: []const u8, where: []const u8, place: app.Place, fresh: bool };
    var found: std.ArrayList(Target) = .empty;
    const a = app.arena();
    for (app.model.spaces.items) |s| {
        if (s.peer) |peer| {
            const place: app.Place = .direct(peer);
            found.append(a, .{ .label = app.model.person(peer).name, .where = "Direct message", .place = place, .fresh = app.unread(place).any }) catch {};
        } else for (s.categories.items) |c| for (c.channels.items) |ch| {
            const place: app.Place = .channel(s.id, ch.id);
            found.append(a, .{ .label = if (ch.voice) ch.name else print("#{s}", .{ch.name}), .where = s.name, .place = place, .fresh = app.unread(place).any }) catch {};
        };
    }
    var n: usize = 0;
    for (found.items) |t| {
        const all = print("{s} {s}", .{ t.label, t.where });
        var words = std.mem.tokenizeScalar(u8, query.items, ' ');
        while (words.next()) |w| {
            if (std.ascii.findIgnoreCase(all, w) == null) break;
        } else {
            found.items[n] = t;
            n += 1;
        }
    }
    std.mem.sort(Target, found.items[0..n], {}, struct {
        fn before(_: void, x: Target, y: Target) bool {
            return x.fresh and !y.fresh;
        }
    }.before);
    const hits = found.items[0..@min(n, 8)];
    u.capture = true;
    if (hits.len > 0) {
        if (u.is("moveDown:")) choice = (choice + 1) % hits.len;
        if (u.is("moveUp:")) choice = (choice + hits.len - 1) % hits.len;
        choice = @min(choice, hits.len - 1);
    }
    var go: ?app.Place = if (u.is("insertNewline:") and hits.len > 0) hits[choice].place else null;
    for (hits, 0..) |t, i| {
        const row: Rect = .{ .x = p.x, .y = p.y + 37.75 * @as(f32, @floatFromInt(i)), .w = p.w, .h = 37.75 };
        const b = u.button(id(.{ "hit", i }), t.label, row);
        if (b.hover or i == choice) u.c.round(row, 8, kit.activeColor());
        const ww = @min(150, u.t.width(kit.body, t.where));
        _ = u.label(kit.strong, t.label, row.x + 10, row.y, row.h, row.w - ww - 34, kit.c.text);
        _ = u.label(kit.body, t.where, row.right() - 10 - ww, row.y, row.h, 150, kit.c.muted);
        if (b.clicked) go = t.place;
    }
    if (hits.len == 0) _ = u.paragraph(kit.body, print("Nothing matches “{s}”.", .{query.items}), p.x + 10, p.y + 8, kit.line_height, p.w - 20, kit.c.muted);
    p.y += 302;
    if (go) |t| {
        app.closeDialog(u);
        if (t.peer) |peer| app.openDirect(peer) else app.openChannel(t.space, t.name());
    }
    finish(u, p);
}

// ---------------------------------------------------------------- popovers

var pop_height: f32 = 0;

pub fn drawPopover(u: *Ui) void {
    const pop = &app.popover.?;
    const w: f32 = switch (pop.kind) {
        .profile => 274,
        .emoji => 306,
        .search, .pins => 382,
    };
    if (pop.fresh) {
        pop.fresh = false;
        query.clearRetainingCapacity();
        if (pop.kind != .profile) u.focus = 0;
        _ = u.scrolls.remove(id(.{"results"}));
    }
    const a = pop.anchor;
    const h = pop_height;
    const below = a.bottom() + 8 + h <= u.h;
    const r: Rect = .{
        .x = std.math.clamp(a.right() - w, 8, u.w - w - 8),
        .y = std.math.clamp(if (below) a.bottom() + 8 else a.y - h - 8, 8, @max(8, u.h - h - 8)),
        .w = w,
        .h = h,
    };
    u.openLayer(r, false);
    if (u.clickedOutside(r)) return app.closePopover(u);
    u.c.shadow(r, 14, 40, 16, kit.c.shadow);
    u.c.round(r, 14, kit.c.raised);
    const inner = r.inset(1, 1);
    u.c.pushClip(inner);
    const got = 2 + switch (pop.kind) {
        .profile => |who| profile(u, inner, who),
        .emoji => |to| emojis(u, inner, to),
        .search, .pins => results(u, inner, pop.kind == .pins),
    };
    u.c.popClip();
    u.c.border(r, @splat(14), 1, kit.c.line);
    if (@abs(got - pop_height) > 0.1) {
        pop_height = got;
        u.again = true;
    }
}

fn profile(u: *Ui, r: Rect, who: app.Hash) f32 {
    const p = app.model.person(who);
    const mine = same(who, app.model.me);
    u.c.roundEach(.{ .x = r.x, .y = r.y, .w = r.w, .h = 60 }, .{ 13, 13, 0, 0 }, kit.c.accent);
    const x = r.x + 16;
    const w = r.w - 32;
    var y = r.y + 28;
    u.c.round(.{ .x = x - 4, .y = y - 4, .w = 72, .h = 72 }, 24.5, kit.c.raised);
    kit.avatar(u, p, x, y, 64, .{ .me = mine, .under = kit.c.raised });
    y += 75;
    const s = kit.display(20, 700);
    const nw = u.label(s, p.name, x, y, 24, w - 60, kit.c.text);
    _ = u.label(.{ .family = .display, .size = 20 }, print("#{s}", .{&p.tag}), x + nw, y, 24, 70, kit.c.muted);
    y += 29;
    if (app.here()) |space| if (space.peer == null and space.owner != null and same(space.owner.?, who)) {
        _ = u.label(kit.body, "Owner", x, y, kit.line_height, w, kit.c.muted);
        y += 26.75;
    };
    const sure = p.crowd > 0;
    kit.icon(u, if (sure) icons.shield_check else icons.shield_question_mark, x, y + 3, 16, if (sure) kit.c.accent_text else kit.c.muted);
    _ = u.label(kit.body, if (sure) "Certified name" else "Name not certified", x + 22, y, kit.line_height, w, if (sure) kit.c.text else kit.c.muted);
    y += 26.75;
    if (p.bio.len > 0) y += u.paragraph(kit.body, p.bio, x, y, kit.line_height, w, kit.c.muted) + 5;
    y += 10;
    const label = if (mine) "Edit profile" else "Message";
    if (kit.button(u, id(.{"profile-act"}), label, .{ .x = x, .y = y, .w = w, .h = kit.button_height }, .{ .kind = .primary, .name = if (mine) label else "Message them" })) {
        app.closePopover(u);
        if (mine) open(.settings) else app.openDirect(who);
    }
    return y + kit.button_height + 16 - r.y;
}

fn emojis(u: *Ui, r: Rect, to: ?app.Hash) f32 {
    _ = kit.input(u, id(.{"emoji-query"}), "Search emoji", .{ .x = r.x + 12, .y = r.y + 12, .w = r.w - 24, .h = 39.75 }, &query, .{ .placeholder = "Search emoji", .autofocus = true, .max = 30 });
    const grid: Rect = .{ .x = r.x + 12, .y = r.y + 62, .w = r.w - 24, .h = 200 };
    const cell = grid.w / 7;
    const words = std.ascii.allocLowerString(app.arena(), trimmed(&query)) catch "";
    var found: std.ArrayList([2][]const u8) = .empty;
    for (emoji.all) |e| if (std.mem.indexOf(u8, e[1], words) != null) found.append(app.arena(), e) catch {};
    const rows: f32 = @floatFromInt((found.items.len + 6) / 7);
    const key = id(.{"results"});
    const off = u.scroll(key, grid, rows * cell);
    var picked: ?[]const u8 = null;
    for (found.items, 0..) |e, i| {
        const box: Rect = .{ .x = grid.x + cell * @as(f32, @floatFromInt(i % 7)), .y = grid.y - off + cell * @as(f32, @floatFromInt(i / 7)), .w = cell, .h = cell };
        if (box.bottom() < grid.y or box.y > grid.bottom()) continue;
        const label = std.mem.sliceTo(e[1], ' ');
        const b = u.button(id(.{ "emoji", e[0] }), label, box);
        if (b.hover) u.c.round(box, 8, kit.activeColor());
        const s = text(21, 400);
        _ = u.label(s, e[0], box.x + (cell - u.t.width(s, e[0])) / 2, box.y, cell, 60, kit.c.text);
        u.tooltip(b, box, label);
        if (b.clicked) picked = e[0];
    }
    if (found.items.len == 0) _ = u.paragraph(kit.body, print("No emoji match “{s}”.", .{query.items}), grid.x + 4, grid.y + 12, kit.line_height, grid.w - 8, kit.c.muted);
    u.endScroll(key, grid, rows * cell);
    if (picked) |e| {
        if (to) |target| {
            if (app.find(target)) |m| if (!m.reacted(e, app.model.me)) app.react(m, e);
        } else chat.insertion = e;
        app.closePopover(u);
    }
    return 62 + 200 + 12;
}

fn results(u: *Ui, r: Rect, pins: bool) f32 {
    var y = r.y + 12;
    const x = r.x + 12;
    const w = r.w - 24;
    if (pins) {
        _ = u.label(kit.display(17, 700), "Pinned messages", x + 6, y + 2, 22, w, kit.c.text);
        y += 26;
    } else {
        _ = kit.input(u, id(.{"message-query"}), "Search this conversation", .{ .x = x, .y = y, .w = w, .h = 39.75 }, &query, .{ .placeholder = "Search this conversation", .autofocus = true, .max = 100 });
        y += 39.75;
    }
    y += 8;
    const words = trimmed(&query);
    var found: std.ArrayList(*models.Message) = .empty;
    const all = if (app.place) |p| app.messagesOf(p) else &.{};
    var i = all.len;
    while (i > 0 and found.items.len < 100) {
        i -= 1;
        const hit = if (pins) all[i].pinned else words.len > 0 and std.ascii.findIgnoreCase(all[i].text, words) != null;
        if (hit) found.append(app.arena(), all[i]) catch {};
    }
    if (found.items.len == 0) {
        const note = if (pins) "Nothing pinned yet. Use the pin button on a message to keep it here." else if (words.len > 0) print("No messages match “{s}”.", .{words}) else "Type a word to search this conversation.";
        return y + 8 + u.paragraph(kit.body, note, x + 8, y + 8, kit.line_height, w - 16, kit.c.muted) + 20 - r.y;
    }
    var lines: std.ArrayList(husk.ui.Line) = .empty;
    defer lines.deinit(gpa);
    var content: f32 = 0;
    for (found.items) |m| {
        u.wrap(kit.body, chat.preview(m.text), w - 16, &lines);
        content += 16 + kit.line_height * @as(f32, @floatFromInt(1 + @min(3, lines.items.len)));
    }
    const area: Rect = .{ .x = x, .y = y, .w = w, .h = @min(content, u.h / 2) };
    const key = id(.{"results"});
    var ry = y - u.scroll(key, area, content);
    var chosen: ?app.Hash = null;
    for (found.items) |m| {
        const shown = chat.preview(m.text);
        u.wrap(kit.body, shown, w - 16, &lines);
        const n = @min(3, lines.items.len);
        const h = 16 + kit.line_height * @as(f32, @floatFromInt(1 + n));
        const box: Rect = .{ .x = x, .y = ry, .w = w, .h = h };
        const b = u.button(id(.{ "result", &m.id }), print("Go to: {s}", .{m.text}), box);
        if (b.hover) u.c.round(box, 9, kit.hoverColor());
        const author = app.model.person(m.author).name;
        const nw = u.label(kit.strong, author, x + 8, ry + 8, kit.line_height, w / 2, kit.c.text);
        _ = u.label(text(12, 400), print("{s}, {s}", .{ chat.day(m.at), chat.clock(m.at) }), x + 13 + nw, ry + 9, kit.line_height, w / 2, kit.c.muted);
        for (lines.items[0..n], 0..) |l, k| {
            const part = std.mem.trimEnd(u8, shown[l.start..l.end], " ");
            const more = k == 2 and lines.items.len > 3;
            _ = u.label(kit.body, if (more) print("{s}…", .{part}) else part, x + 8, ry + 8 + kit.line_height * @as(f32, @floatFromInt(k + 1)), kit.line_height, w - 16, kit.c.text);
        }
        if (b.clicked) chosen = m.id;
        ry += h;
    }
    u.endScroll(key, area, content);
    if (chosen) |m| {
        chat.jump(m);
        app.closePopover(u);
        u.again = true;
    }
    return y + area.h + 12 - r.y;
}

pub fn drawNotice(u: *Ui) void {
    const bw = kit.buttonWidth(u, "Dismiss");
    const tw = @min(u.t.width(kit.body, app.notice), u.w - bw - 100);
    const w = 18 + tw + 14 + bw + 11;
    const r: Rect = .{ .x = (u.w - w) / 2, .y = u.h - 96 - 60, .w = w, .h = 59.75 };
    u.openLayer(r, false);
    u.c.shadow(r, 12, 40, 16, kit.c.shadow);
    u.c.round(r, 12, kit.c.raised);
    u.c.border(r, @splat(12), 1, kit.c.line);
    _ = u.label(kit.body, app.notice, r.x + 19, r.y, r.h, tw + 1, kit.c.text);
    if (kit.button(u, id(.{"dismiss"}), "Dismiss", .{ .x = r.right() - bw - 11, .y = r.y + 11, .w = bw, .h = kit.button_height }, .{})) app.notice = "";
}
