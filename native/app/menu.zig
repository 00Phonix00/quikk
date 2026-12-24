//! What the other mouse button opens: things to do with a person, a message, a channel or a
//! server. The same menu for a person is behind the button on their profile card.
const std = @import("std");
const husk = @import("husk");
const app = @import("app.zig");
const kit = @import("kit.zig");
const icons = @import("icons.zig");
const models = @import("model.zig");
const chat = @import("chat.zig");
const dialogs = @import("dialogs.zig");
const settings = @import("settings.zig");
const Ui = kit.Ui;
const Rect = kit.Rect;
const Hash = app.Hash;
const same = models.same;
const print = dialogs.print;

pub const Target = union(enum) { person: Hash, message: Hash, channel: app.Place, server: Hash };

pub const width: f32 = 224;
const row_height: f32 = 34;
const gap: f32 = 9;
var choice: ?usize = null;

pub fn open(u: *Ui, t: Target) void {
    openAt(t, .{ .x = u.mx, .y = u.my, .w = 0, .h = 0 });
}
pub fn openAt(t: Target, anchor: Rect) void {
    choice = null;
    app.popover = .{ .kind = .{ .menu = t }, .anchor = anchor };
}

const Do = enum { profile, edit_profile, message, mention, block, copy_name, kick, ban, unban, react, reply, edit, pin, copy_text, delete, read, invite, banned, leave, edit_channel, delete_channel };
const Item = struct { do: Do, label: []const u8, icon: []const u8, danger: bool = false, split: bool = false };

/// Whether we run this server.
pub fn owns(s: *const models.Space) bool {
    return s.peer == null and s.owner != null and same(s.owner.?, app.model.me);
}

fn items(t: Target) []const Item {
    var out: std.ArrayList(Item) = .empty;
    const a = app.arena();
    const add = struct {
        fn add(list: *std.ArrayList(Item), al: std.mem.Allocator, i: Item) void {
            list.append(al, i) catch {};
        }
    }.add;
    switch (t) {
        .person => |who| {
            const mine = same(who, app.model.me);
            add(&out, a, .{ .do = .profile, .label = "Profile", .icon = icons.user_round });
            if (mine) add(&out, a, .{ .do = .edit_profile, .label = "Edit profile", .icon = icons.pencil }) else add(&out, a, .{ .do = .message, .label = "Message", .icon = icons.message_circle });
            if (app.place != null and app.settings == null and !mine) if (app.channelHere() == null or !app.channelHere().?.voice)
                add(&out, a, .{ .do = .mention, .label = "Mention", .icon = icons.at_sign });
            add(&out, a, .{ .do = .copy_name, .label = "Copy name", .icon = icons.copy });
            if (mine) return out.items;
            const no = models.blocked.contains(who);
            add(&out, a, .{ .do = .block, .label = if (no) "Unblock" else "Block", .icon = icons.eye_off, .split = true });
            const s = app.model.space(app.server orelse return out.items) orelse return out.items;
            if (!owns(s)) return out.items;
            const gone = s.gone.get(who);
            if (gone != null and gone.?.ban) add(&out, a, .{ .do = .unban, .label = "Unban", .icon = icons.ban, .split = true }) else {
                add(&out, a, .{ .do = .kick, .label = "Kick from server", .icon = icons.user_x, .danger = true, .split = true });
                add(&out, a, .{ .do = .ban, .label = "Ban from server", .icon = icons.ban, .danger = true });
            }
        },
        .message => |which| {
            const m = app.find(which) orelse return &.{};
            const mine = same(m.author, app.model.me);
            const s = app.here() orelse return &.{};
            if (!s.outside) {
                add(&out, a, .{ .do = .reply, .label = "Reply", .icon = icons.reply });
                add(&out, a, .{ .do = .react, .label = "React", .icon = icons.smile_plus });
                if (mine) add(&out, a, .{ .do = .edit, .label = "Edit", .icon = icons.pencil });
                add(&out, a, .{ .do = .pin, .label = if (m.pinned) "Unpin" else "Pin", .icon = icons.pin });
            }
            add(&out, a, .{ .do = .copy_text, .label = "Copy text", .icon = icons.copy });
            if (!s.outside and app.mayDelete(m)) add(&out, a, .{ .do = .delete, .label = "Delete", .icon = icons.trash_2, .danger = true, .split = true });
        },
        .channel => |p| {
            add(&out, a, .{ .do = .read, .label = "Mark as read", .icon = icons.check_check });
            add(&out, a, .{ .do = .copy_name, .label = "Copy name", .icon = icons.copy });
            const s = app.model.space(p.space) orelse return out.items;
            if (!s.isBoss(app.model.me) or s.outside) return out.items;
            add(&out, a, .{ .do = .edit_channel, .label = "Edit channel", .icon = icons.pencil, .split = true });
            add(&out, a, .{ .do = .delete_channel, .label = "Delete channel", .icon = icons.trash_2, .danger = true });
        },
        .server => |id| {
            const s = app.model.space(id) orelse return &.{};
            add(&out, a, .{ .do = .read, .label = "Mark as read", .icon = icons.check_check });
            if (!s.outside) add(&out, a, .{ .do = .invite, .label = "Invite people", .icon = icons.user_plus });
            if (owns(s)) add(&out, a, .{ .do = .banned, .label = "Banned people", .icon = icons.ban });
            add(&out, a, .{ .do = .leave, .label = "Leave server", .icon = icons.log_out, .danger = true, .split = true });
        },
    }
    return out.items;
}

/// Draws the menu inside `r` and returns how tall it is.
pub fn draw(u: *Ui, r: Rect, t: Target, anchor: Rect) f32 {
    const all = items(t);
    if (all.len == 0) app.closePopover(u);
    u.capture = true;
    if (u.is("moveDown:")) choice = if (choice) |x| (x + 1) % all.len else 0;
    if (u.is("moveUp:")) choice = if (choice) |x| (x + all.len - 1) % all.len else all.len -| 1;
    var picked: ?Do = null;
    if (choice) |x| if (x < all.len and u.is("insertNewline:")) {
        picked = all[x].do;
    };
    var y = r.y + 5;
    for (all, 0..) |i, n| {
        if (i.split) {
            u.c.rect(.{ .x = r.x + 10, .y = y + gap / 2 - 0.5, .w = r.w - 20, .h = 1 }, kit.c.line);
            y += gap;
        }
        const box: Rect = .{ .x = r.x + 5, .y = y, .w = r.w - 10, .h = row_height };
        const b = u.button(kit.id(.{ "menu", n }), i.label, box);
        if (b.hover) choice = n;
        const on = choice == n;
        if (on) u.c.round(box, 8, if (i.danger) kit.c.alert else kit.activeColor());
        const color = if (i.danger) (if (on) kit.c.ink else kit.c.danger) else kit.c.text;
        kit.icon(u, i.icon, box.x + 9, y + 9, 16, if (i.danger or on) color else kit.c.muted);
        _ = u.label(kit.text(15, 500), i.label, box.x + 36, y, row_height, box.w - 44, color);
        if (b.clicked) picked = i.do;
        y += row_height;
    }
    if (picked) |p| {
        app.closePopover(u);
        act(u, t, p, anchor);
    }
    return y + 5 - r.y;
}

fn act(u: *Ui, t: Target, do: Do, anchor: Rect) void {
    switch (t) {
        .person => |who| {
            const p = app.model.person(who);
            const space = app.server orelse who;
            switch (do) {
                .profile => app.popover = .{ .kind = .{ .profile = who }, .anchor = anchor },
                .edit_profile => settings.open(.profile),
                .message => app.openDirect(who),
                .mention => chat.insertion = std.fmt.allocPrint(std.heap.c_allocator, "@{s} ", .{app.handleOf(p)}) catch "",
                .copy_name => husk.copy(app.handleOf(p)),
                .block => app.setBlocked(who, !models.blocked.contains(who)),
                .kick => dialogs.open(.{ .remove = .{ .space = space, .who = who, .ban = false } }),
                .ban => dialogs.open(.{ .remove = .{ .space = space, .who = who, .ban = true } }),
                .unban => app.unban(space, who),
                else => {},
            }
        },
        .message => |which| {
            const m = app.find(which) orelse return;
            switch (do) {
                .react => app.popover = .{ .kind = .{ .emoji = which }, .anchor = anchor },
                else => chat.doTo(u, m, switch (do) {
                    .reply => .reply,
                    .edit => .edit,
                    .pin => .pin,
                    .copy_text => .copy,
                    .delete => .delete,
                    else => return,
                }, anchor),
            }
        },
        .channel => |p| switch (do) {
            .read => app.markRead(p),
            .edit_channel => dialogs.open(.{ .edit_channel = p }),
            .delete_channel => dialogs.open(.{ .delete_channel = p }),
            .copy_name => if (app.model.space(p.space)) |s| if (s.channel(p.name())) |ch| husk.copy(ch.name),
            else => {},
        },
        .server => |id| switch (do) {
            .read => if (app.model.space(id)) |s| for (s.categories.items) |c| for (c.channels.items) |ch| app.markRead(.channel(id, ch.id)),
            .invite => dialogs.open(.{ .invite = id }),
            .banned => dialogs.open(.{ .banned = id }),
            .leave => dialogs.open(.{ .leave = id }),
            else => {},
        },
    }
}
