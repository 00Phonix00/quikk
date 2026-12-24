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
const settings = @import("settings.zig");
const menu = @import("menu.zig");
const share = @import("share.zig");
const gpa = std.heap.c_allocator;
const Ui = kit.Ui;
const Rect = kit.Rect;
const Buffer = kit.Buffer;
const id = kit.id;
const text = kit.text;
const same = models.same;

var first = true;
var name: Buffer = .empty;
var code: Buffer = .empty;
var query: Buffer = .empty;
var problem: []const u8 = "";
var my_code: []const u8 = "";
var copied_at: i64 = -9999;
var voice = false;
var wipe = false;
var choice: usize = 0;
var measured: f32 = 0;
var phrase: Buffer = .empty;
var file: []const u8 = "";
var sure = false;
var pause: u32 = 0;

pub fn set(b: *Buffer, value: []const u8) void {
    b.clearRetainingCapacity();
    b.appendSlice(gpa, value) catch {};
}
pub fn trimmed(b: *const Buffer) []const u8 {
    return std.mem.trim(u8, b.items, " \t\n");
}
pub fn print(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(app.arena(), f, args) catch "";
}
pub fn plural(n: usize, one: []const u8, many: []const u8) []const u8 {
    return if (n == 1) one else many;
}

pub fn open(d: app.Dialog) void {
    app.dialog = d;
    app.popover = null;
    first = true;
    for ([_]*Buffer{ &name, &code, &query }) |b| b.clearRetainingCapacity();
    problem = "";
    copied_at = -9999;
    voice = false;
    wipe = false;
    choice = 0;
    std.crypto.secureZero(u8, phrase.items);
    phrase.clearRetainingCapacity();
    file = "";
    sure = false;
    husk.owner.forget();
    switch (d) {
        .friend => my_code = app.invite(null),
        .invite => |s| my_code = app.invite(s),
        .edit_channel => |p| if (channelOf(p)) |ch| {
            set(&name, ch.name);
            pause = ch.pause;
        },
        // Points into data that is rebuilt whenever news arrives.
        .channel => |c| app.dialog = .{ .channel = .{ .space = c.space, .category = gpa.dupe(u8, c.category) catch "" } },
        else => {},
    }
}

// ---------------------------------------------------------------- frame

pub const Page = struct { x: f32, y: f32, w: f32, top: f32, rect: Rect };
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
    // Nothing works behind it before there is an account.
    const stays = app.gate != .open;
    if (!stays and u.clickedOutside(r)) app.closeDialog(u);
    u.c.shadow(r, 16, 40, 16, kit.c.shadow);
    u.c.round(r, 16, kit.c.main);
    u.c.border(r, @splat(16), 1, kit.c.line);
    const inner = r.inset(1, 1);
    u.bar_inset = 14; // clear of the round corners
    const top = inner.y - u.scroll(modal_key, inner, measured - 2);
    const x = r.x + 21;
    _ = u.label(kit.display(22, 700), title, x, top + 20, 34, 340, kit.c.text);
    if (!stays and kit.iconButton(u, id(.{"close"}), "Close", icons.x, .{ .x = r.right() - 55, .y = top + 20, .w = 34, .h = 34 }, .{})) app.closeDialog(u);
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

pub fn say(u: *Ui, p: *Page, message: []const u8, color: kit.Color) void {
    p.y += u.paragraph(kit.body, message, p.x, p.y, kit.line_height, p.w, color);
}
pub fn title_(u: *Ui, p: *Page, label: []const u8) void {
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
        .welcome => welcome(u),
        .restore => restore(u),
        .unlock => unlock(u),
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
        .edit_channel => |x| editChannel(u, x),
        .delete_channel => |x| deleteChannel(u, x),
        .updates => askToUpdate(u),
        .words => confirmWords(u),
        .picture => |f| if (app.files.viewer(u, f)) app.closeDialog(u),
        .remove => |x| remove(u, x.space, x.who, x.ban),
        .banned => |s| bannedPeople(u, s),
        .leave => |s| leave(u, s),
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
    const final = finalName(u, &p, voice);
    p.y += 16;
    if ((act(u, &p, "Create channel", .{ .kind = .primary, .enabled = final.len > 0 }) or f.submit) and final.len > 0) {
        app.createChannel(space, category, final, voice);
        app.closeDialog(u);
    }
    finish(u, p);
}

/// What a channel will be called, which is said when it differs from what was typed.
fn finalName(u: *Ui, p: *Page, is_voice: bool) []const u8 {
    const typed = trimmed(&name);
    if (is_voice) return typed;
    var out: std.ArrayList(u8) = .empty;
    var words = std.mem.tokenizeAny(u8, typed, " \t");
    while (words.next()) |x| {
        if (out.items.len > 0) out.append(app.arena(), '-') catch {};
        for (x) |ch| out.append(app.arena(), std.ascii.toLower(ch)) catch {};
    }
    if (!std.mem.eql(u8, out.items, typed)) {
        p.y += 16;
        say(u, p, print("It will be called #{s}.", .{out.items}), kit.c.muted);
    }
    return out.items;
}

fn channelOf(p: app.Place) ?*models.Channel {
    return (app.model.space(p.space) orelse return null).channel(p.name());
}

const pauses = [_]struct { u32, []const u8 }{
    .{ 0, "Off" },         .{ 5, "5 seconds" },   .{ 10, "10 seconds" },  .{ 30, "30 seconds" },
    .{ 60, "1 minute" },   .{ 300, "5 minutes" }, .{ 900, "15 minutes" }, .{ 3600, "1 hour" },
    .{ 21600, "6 hours" },
};

fn editChannel(u: *Ui, place: app.Place) void {
    // Somebody may have deleted it from another computer.
    const ch = channelOf(place) orelse return app.closeDialog(u);
    var p = begin(u, "Edit channel");
    const f = field(u, &p, "Channel name", &name, .{ .max = 40, .autofocus = true });
    const final = finalName(u, &p, ch.voice);
    p.y += 18;
    if (!ch.voice) {
        title_(u, &p, "Cooldown");
        for (pauses, 0..) |x, i| {
            var hit = false;
            const column: f32 = @floatFromInt(i % 3);
            _ = kit.radio(u, id(.{ "pause", i }), x[1], p.x + column * p.w / 3, p.y, pause == x[0], &hit);
            if (hit) pause = x[0];
            if (i % 3 == 2) p.y += kit.line_height + 8;
        }
        p.y += 2;
        say(u, &p, "How long everybody except you waits between two messages here.", kit.c.muted);
        p.y += 20;
    }
    const ready = final.len > 0;
    switch (pair(u, &p, "Save", .{ .kind = .primary, .enabled = ready }, "Cancel")) {
        .main => save(u, place, ch, final),
        .other => app.closeDialog(u),
        .neither => if (f.submit and ready) save(u, place, ch, final),
    }
    finish(u, p);
}
fn save(u: *Ui, place: app.Place, ch: *const models.Channel, final: []const u8) void {
    if (final.len == 0) return;
    if (!std.mem.eql(u8, final, ch.name) or pause != ch.pause) app.editChannel(place, final, pause);
    app.closeDialog(u);
}

fn deleteChannel(u: *Ui, place: app.Place) void {
    const ch = channelOf(place) orelse return app.closeDialog(u);
    var p = begin(u, print("Delete {s}{s}?", .{ if (ch.voice) "" else "#", ch.name }));
    say(u, &p, if (ch.voice) "It disappears for everybody in this server, and whoever is in it leaves. You can't undo this." else "It disappears for everybody in this server, with all its messages. You can't undo this.", kit.c.text);
    p.y += 20;
    if (choose(u, &p, "Delete channel", "Cancel")) {
        app.deleteChannel(place);
        app.closeDialog(u);
    }
    finish(u, p);
}

// ---------------------------------------------------------------- keeping up to date

fn askToUpdate(u: *Ui) void {
    var p = begin(u, "Keep Quikk up to date?");
    say(u, &p, "Quikk can install new versions by itself. They are ready the next time you open it.", kit.c.text);
    p.y += 12;
    say(u, &p, "They come from GitHub, which sees your IP address when Quikk looks for one. Each has to carry our signature, or it is not installed.", kit.c.muted);
    p.y += 20;
    switch (pair(u, &p, "Turn on", .{ .kind = .primary }, "Not now")) {
        .main => {
            app.setUpdates(true);
            app.closeDialog(u);
        },
        .other => app.closeDialog(u),
        .neither => {},
    }
    p.y += 14;
    say(u, &p, "You can change this in Settings.", kit.c.muted);
    finish(u, p);
}

// ---------------------------------------------------------------- before the recovery words

fn confirmWords(u: *Ui) void {
    var p = begin(u, "Show your recovery words?");
    if (share.sharing()) {
        say(u, &p, "You are showing your screen, so others could read them. Stop sharing first.", kit.c.text);
        return finish(u, p);
    }
    say(u, &p, "Anybody who sees them can take over your account for good, and you can't change them. Never send them to anybody, whoever asks.", kit.c.text);
    p.y += 18;
    const answer = husk.owner.answer();
    // Once it was asked, the answer decides.
    if (sure) switch (answer) {
        .yes, .impossible => {
            husk.owner.forget();
            settings.reveal();
            app.closeDialog(u);
            return finish(u, p);
        },
        .no, .none => {
            husk.owner.forget();
            sure = false;
            problem = "Your computer could not confirm that it is you, so the words stay hidden.";
        },
        .asking => {},
    };
    const f = field(u, &p, "Type quikk to continue", &code, .{ .max = 20, .autofocus = true });
    if (f.changed) problem = "";
    const ready = std.ascii.eqlIgnoreCase(trimmed(&code), "quikk") and !sure;
    p.y += 12;
    say(u, &p, if (problem.len > 0) problem else if (sure) "Confirm it in the window that your computer opened." else "Then your computer asks for your password. Quikk doesn't see it.", if (problem.len > 0) kit.c.danger else kit.c.muted);
    p.y += 20;
    const pressed = pair(u, &p, "Continue", .{ .kind = .primary, .enabled = ready }, "Cancel");
    if (pressed == .other) app.closeDialog(u);
    if ((pressed == .main or f.submit) and ready) {
        problem = "";
        sure = true;
        husk.owner.ask();
        u.again = true;
    }
    finish(u, p);
}

// ---------------------------------------------------------------- who may be here

const Pressed = enum { neither, main, other };
/// The main button at the right with another one beside it. Says which was pressed.
fn pair(u: *Ui, p: *Page, main: []const u8, o: kit.ButtonOptions, other: []const u8) Pressed {
    const w = kit.buttonWidth(u, main);
    const ow = kit.buttonWidth(u, other);
    defer p.y += kit.button_height;
    const second = kit.button(u, id(.{ "act", other }), other, .{ .x = p.x + p.w - w - 10 - ow, .y = p.y, .w = ow, .h = kit.button_height }, .{});
    if (kit.button(u, id(.{ "act", main }), main, .{ .x = p.x + p.w - w, .y = p.y, .w = w, .h = kit.button_height }, o)) return .main;
    return if (second) .other else .neither;
}

/// Two buttons at the right. Returns whether the first was pressed, and closes on the second.
fn choose(u: *Ui, p: *Page, yes: []const u8, no: []const u8) bool {
    const w = kit.buttonWidth(u, yes);
    const nw = kit.buttonWidth(u, no);
    const done = kit.button(u, id(.{"yes"}), yes, .{ .x = p.x + p.w - w, .y = p.y, .w = w, .h = kit.button_height }, .{ .kind = .danger });
    if (kit.button(u, id(.{"no"}), no, .{ .x = p.x + p.w - w - 10 - nw, .y = p.y, .w = nw, .h = kit.button_height }, .{})) app.closeDialog(u);
    p.y += kit.button_height;
    return done;
}

fn remove(u: *Ui, space: app.Hash, who: app.Hash, ban: bool) void {
    const s = app.model.space(space) orelse return app.closeDialog(u);
    const person = app.model.person(who);
    var p = begin(u, print("{s} {s}?", .{ if (ban) "Ban" else "Kick", person.name }));
    if (s.proven == null) {
        say(u, &p, "This server was made before Quikk could remove people, so nobody can prove they own it. Create a new server to be able to kick and ban.", kit.c.text);
        return finish(u, p);
    }
    say(u, &p, if (ban)
        "They lose access now and can't come back, even with a new code, until you unban them. They keep what they have already received."
    else
        "They lose access now, but can come back with a new code. They keep what they have already received.", kit.c.text);
    p.y += 12;
    say(u, &p, "Invite codes you sent before stop working for everybody.", kit.c.muted);
    p.y += 16;
    const b = u.button(id(.{"wipe"}), "Also remove their messages", .{ .x = p.x, .y = p.y, .w = 230, .h = kit.line_height });
    const box: Rect = .{ .x = p.x, .y = p.y + 2.5, .w = 17, .h = 17 };
    if (wipe) {
        u.c.round(box, 5, kit.c.accent);
        u.c.svg("M6 12.5l4 4 8-9", box.x, box.y, 24, 17, .{ .stroke = 3 }, 0, kit.c.ink);
    } else u.c.border(box, @splat(5), 1.5, if (b.hover) kit.c.muted else kit.c.offline);
    _ = u.label(kit.body, "Also remove their messages", p.x + 26, p.y, kit.line_height, p.w, kit.c.text);
    if (b.clicked) wipe = !wipe;
    p.y += kit.line_height + 20;
    if (choose(u, &p, if (ban) "Ban" else "Kick", "Cancel")) {
        app.removePerson(space, who, ban, wipe);
        app.closeDialog(u);
    }
    finish(u, p);
}

fn bannedPeople(u: *Ui, space: app.Hash) void {
    const s = app.model.space(space) orelse return app.closeDialog(u);
    var p = begin(u, "Banned people");
    var any = false;
    for (s.gone.keys(), s.gone.values()) |who, x| {
        if (!x.ban) continue;
        any = true;
        const person = app.model.person(who);
        kit.avatar(u, person, p.x, p.y + 2, 34, .{ .key = id(.{ "gone", &who }) });
        const w = kit.buttonWidth(u, "Unban");
        _ = u.label(text(15, 600), app.handleOf(person), p.x + 46, p.y, 38, p.w - 56 - w, kit.c.text);
        if (kit.button(u, id(.{ "unban", &who }), "Unban", .{ .x = p.x + p.w - w, .y = p.y, .w = w, .h = kit.button_height }, .{ .name = print("Unban {s}", .{person.name}) })) {
            app.unban(space, who);
            break;
        }
        p.y += 48;
    }
    say(u, &p, if (any) "After an unban, send them a new code so they can come back." else "Nobody is banned. To ban somebody, right-click them.", kit.c.muted);
    finish(u, p);
}

fn leave(u: *Ui, space: app.Hash) void {
    const s = app.model.space(space) orelse return app.closeDialog(u);
    var p = begin(u, print("Leave {s}?", .{s.name}));
    say(u, &p, if (menu.owns(s))
        "It is your server. If you leave, nobody can kick or ban people any more, and you need a code to come back."
    else if (s.outside) "It disappears from your list." else "It disappears from your list, and you need a new code to come back.", kit.c.text);
    p.y += 20;
    if (choose(u, &p, "Leave server", "Stay")) {
        app.leaveServer(space);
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
        .{ "When", "Only while Quikk is open." },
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

// ---------------------------------------------------------------- first start

fn welcome(u: *Ui) void {
    var p = begin(u, "Welcome to Quikk");
    const f = field(u, &p, "Username", &name, .{ .max = 20, .placeholder = "What should people call you?", .autofocus = true });
    const tag = app.tagOf(app.me());
    _ = u.label(kit.body, tag, p.x + p.w - 13 - u.t.width(kit.body, tag), p.y - kit.input_height, kit.input_height, 80, kit.c.muted);
    p.y += 8;
    const valid = core.names.valid(name.items);
    const odd = name.items.len > 1 and !valid;
    say(u, &p, if (odd) "Use 2 to 20 letters, numbers or underscores." else "The number comes from your key, so it is always yours.", if (odd) kit.c.danger else kit.c.muted);
    p.y += 18;
    const go: kit.ButtonOptions = .{ .kind = .primary, .enabled = valid };
    const pressed: Pressed = if (app.gate == .new) pair(u, &p, "Continue", go, "Restore an account") else if (act(u, &p, "Continue", go)) .main else .neither;
    if (pressed == .other) {
        open(.restore);
        return finish(u, p);
    }
    if ((pressed == .main or f.submit) and valid) {
        if (app.gate == .new) {
            problem = app.join(name.items) orelse "";
        } else app.setProfile(name.items, app.my_bio);
        if (problem.len == 0) app.closeDialog(u);
    }
    if (problem.len > 0) {
        p.y += 12;
        say(u, &p, problem, kit.c.danger);
    }
    finish(u, p);
}

// ---------------------------------------------------------------- coming back

const words_style: husk.ui.FieldOptions = .{ .style = kit.body, .multiline = true, .line_height = kit.line_height, .max = 600, .autofocus = true, .placeholder = "All 24 words, in order" };

/// Room for all the words, and how far along they are. True when they are complete.
fn wordsField(u: *Ui, p: *Page) bool {
    title_(u, p, "Recovery words");
    const key = id(.{"recovery-words"});
    const h = @max(kit.line_height * 4, u.fieldHeight(key, &phrase, p.w - 26, words_style));
    const box: Rect = .{ .x = p.x, .y = p.y, .w = p.w, .h = h + 20 };
    u.c.round(box, 9, kit.c.side);
    u.c.border(box, @splat(9), 1, if (u.focus == key) kit.c.accent else kit.c.line);
    if (u.field(key, "Recovery words", .{ .x = box.x + 13, .y = box.y + 10, .w = box.w - 26, .h = h }, box, &phrase, words_style).changed) problem = "";
    p.y += box.h + 8;
    const r = core.words.read(phrase.items);
    const odd = r.odd;
    say(u, p, if (odd) |w| print("\"{s}\" is not a recovery word.", .{w[0..@min(w.len, 20)]}) else print("{d} of 24 words", .{r.count}), if (odd != null or r.count > 24) kit.c.danger else kit.c.muted);
    return odd == null and r.count == 24;
}
fn explainProblem(u: *Ui, p: *Page) void {
    if (problem.len == 0) return;
    say(u, p, problem, kit.c.danger);
    p.y += 12;
}

fn restore(u: *Ui) void {
    var p = begin(u, "Restore an account");
    const ready = wordsField(u, &p);
    p.y += 16;
    title_(u, &p, "Backup file (optional)");
    const w = kit.buttonWidth(u, "Choose file");
    if (kit.button(u, id(.{"choose-backup"}), "Choose file", .{ .x = p.x, .y = p.y, .w = w, .h = kit.button_height }, .{})) if (husk.pickFile()) |x| {
        file = x;
        problem = "";
    };
    if (file.len > 0) _ = u.label(kit.body, std.fs.path.basename(file), p.x + w + 12, p.y, kit.button_height, p.w - w - 12, kit.c.text);
    p.y += kit.button_height + 8;
    say(u, &p, "It brings back your friends, servers and messages. With the words alone you only get your number back.", kit.c.muted);
    p.y += 14;
    say(u, &p, "Use an account on one computer at a time, or messages may reach only one of them.", kit.c.muted);
    p.y += 18;
    explainProblem(u, &p);
    switch (pair(u, &p, "Restore", .{ .kind = .primary, .enabled = ready }, "Back")) {
        .main => if (ready) {
            problem = app.restore(phrase.items, file) orelse "";
        },
        .other => open(.welcome),
        .neither => {},
    }
    finish(u, p);
}

/// The files are here, but the key to them is not.
fn unlock(u: *Ui) void {
    var p = begin(u, "Unlock Quikk");
    if (sure) {
        say(u, &p, "You get a new number, and your friends have to add you again. Your old files stay in Quikk's folder, still encrypted, in case you find your words.", kit.c.muted);
        p.y += 18;
        explainProblem(u, &p);
        switch (pair(u, &p, "Start with a new account", .{ .kind = .danger }, "Go back")) {
            .main => problem = app.startOver() orelse "",
            .other => sure = false,
            .neither => {},
        }
        return finish(u, p);
    }
    say(u, &p, "Your messages are here, but their key could not be read from " ++ husk.secrets.place ++ ". Try again if you turned the request down, or enter your recovery words.", kit.c.muted);
    p.y += 16;
    if (act(u, &p, "Try again", .{})) problem = app.unlock(null) orelse "";
    if (app.gate == .open) return finish(u, p);
    p.y += 16;
    const ready = wordsField(u, &p);
    p.y += 14;
    explainProblem(u, &p);
    switch (pair(u, &p, "Unlock", .{ .kind = .primary, .enabled = ready }, "I don't have my words")) {
        .main => if (ready) {
            problem = app.unlock(phrase.items) orelse "";
        },
        .other => {
            sure = true;
            problem = "";
        },
        .neither => {},
    }
    finish(u, p);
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
        .menu => menu.width,
    };
    if (pop.fresh) {
        pop.fresh = false;
        query.clearRetainingCapacity();
        if (pop.kind != .profile) u.focus = 0;
        pop_height = 0;
        _ = u.scrolls.remove(id(.{"results"}));
    }
    const a = pop.anchor;
    const h = pop_height;
    const is_menu = pop.kind == .menu;
    const space: f32 = if (is_menu) 2 else 8;
    const below = a.bottom() + space + h <= u.h;
    const r: Rect = .{
        .x = std.math.clamp(if (is_menu and a.w == 0) a.x + 2 else a.right() - w, 8, u.w - w - 8),
        .y = std.math.clamp(if (below) a.bottom() + space else a.y - h - space, 8, @max(8, u.h - h - 8)),
        .w = w,
        .h = h,
    };
    u.openLayer(r, false);
    if (u.clickedOutside(r) or (u.context and !r.has(u.mx, u.my))) return app.pressOutside(u);
    u.c.shadow(r, 14, 40, 16, kit.c.shadow);
    u.c.round(r, 14, kit.c.raised);
    const inner = r.inset(1, 1);
    u.c.pushClip(inner);
    const got = 2 + switch (pop.kind) {
        .profile => |who| profile(u, inner, who),
        .emoji => |to| emojis(u, inner, to),
        .search, .pins => results(u, inner, pop.kind == .pins),
        .menu => |t| menu.draw(u, inner, t, a),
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
    _ = u.label(.{ .family = .display, .size = 20 }, app.tagOf(p), x + nw, y, 24, w - nw, kit.c.muted);
    y += 29;
    if (app.here()) |space| if (space.peer == null and space.owner != null and same(space.owner.?, who)) {
        _ = u.label(kit.body, "Owner", x, y, kit.line_height, w, kit.c.muted);
        y += 26.75;
    };
    if (p.bio.len > 0) y += u.paragraph(kit.body, p.bio, x, y, kit.line_height, w, kit.c.muted) + 5;
    if (!mine) {
        // Twice as loud as they are, at most.
        const now = app.volumeOf(who);
        y += 6;
        _ = u.label(text(13, 600), "Volume in calls", x, y, 18, w - 60, kit.c.muted);
        const shown = print("{d}%", .{now});
        _ = u.label(text(13, 600), shown, x + w - u.t.width(text(13, 600), shown), y, 18, 60, kit.c.muted);
        y += 20;
        if (kit.slider(u, id(.{ "their-volume", &who }), "Their volume", .{ .x = x, .y = y, .w = w, .h = 20 }, @as(f32, @floatFromInt(now)) / 200)) |to| {
            var percent: u16 = @round(to * 40);
            percent *= 5;
            app.setVolumeOf(who, percent, !u.down);
        }
        y += 24;
    }
    y += 10;
    const label = if (mine) "Edit profile" else "Message";
    const more: Rect = .{ .x = x + w - kit.button_height, .y = y, .w = kit.button_height, .h = kit.button_height };
    u.c.round(more, 9, kit.activeColor());
    if (kit.iconButton(u, id(.{"profile-more"}), "More", icons.ellipsis, more, .{})) menu.openAt(.{ .person = who }, more);
    if (kit.button(u, id(.{"profile-act"}), label, .{ .x = x, .y = y, .w = w - kit.button_height - 8, .h = kit.button_height }, .{ .kind = .primary, .name = if (mine) label else "Message them" })) {
        app.closePopover(u);
        if (mine) settings.open(.profile) else app.openDirect(who);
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
        const hit = if (pins) all[i].pinned else words.len > 0 and (std.ascii.findIgnoreCase(all[i].text, words) != null or for (all[i].files) |f| {
            if (std.ascii.findIgnoreCase(f.name, words) != null) break true;
        } else false);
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
        u.wrap(kit.body, chat.summary(m), w - 16, &lines);
        content += 16 + kit.line_height * @as(f32, @floatFromInt(1 + @min(3, lines.items.len)));
    }
    const area: Rect = .{ .x = x, .y = y, .w = w, .h = @min(content, u.h / 2) };
    const key = id(.{"results"});
    var ry = y - u.scroll(key, area, content);
    var chosen: ?app.Hash = null;
    for (found.items) |m| {
        const shown = chat.summary(m);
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
