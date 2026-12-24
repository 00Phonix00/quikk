//! A conversation: its messages, the box you write in, and formatted text.
const std = @import("std");
const husk = @import("husk");
const app = @import("app.zig");
const kit = @import("kit.zig");
const icons = @import("icons.zig");
const models = @import("model.zig");
const markdown = @import("markdown.zig");
const syntax = @import("syntax.zig");
const views = @import("views.zig");
const dialogs = @import("dialogs.zig");
const menu = @import("menu.zig");
const gpa = std.heap.c_allocator;
const Ui = kit.Ui;
const Rect = kit.Rect;
const Message = models.Message;
const Hash = models.Hash;
const id = kit.id;
const text = kit.text;
const same = models.same;

/// How far the list is scrolled up from its end, so new messages keep the end in view.
var from_end: f32 = 0;
var last_content: f32 = 0;
/// Only this many of the newest messages are laid out; scrolling up brings in more.
var limit: usize = 100;
var heights: std.AutoHashMapUnmanaged(u64, f32) = .empty;
var target: ?Hash = null;
var flash: ?Hash = null;
var flash_from: i64 = 0;
var tools: ?struct { id: Hash, rect: Rect } = null;
var confirming: ?Hash = null;
var edit_text: kit.Buffer = .empty;
var suggest_off = false;
var suggest_choice: usize = 0;
/// An emoji on its way into the message being written.
pub var insertion: []const u8 = "";

/// A different conversation is on screen.
pub fn arrive() void {
    limit = 100;
    confirming = null;
    picked = null;
    toEnd();
}
pub fn toEnd() void {
    from_end = 0;
    last_content = 0;
}
/// Message heights may have changed.
pub fn forget() void {
    heights.clearRetainingCapacity();
}
pub fn jump(to: Hash) void {
    target = to;
}

pub fn clock(ms: i64) []const u8 {
    return husk.date(app.arena(), ms, "jmm");
}
pub fn day(ms: i64) []const u8 {
    const now = @import("core").sys.now();
    const d = models.dayOf(ms);
    if (d == models.dayOf(now)) return "Today";
    if (d == models.dayOf(now - 86_400_000)) return "Yesterday";
    return husk.date(app.arena(), ms, "EEEEMMMMd");
}

/// How long people wait between messages, if they do.
fn pauseNote() []const u8 {
    const ch = app.channelHere() orelse return "";
    if (ch.pause == 0) return "";
    const n, const unit = if (ch.pause % 3600 == 0) .{ ch.pause / 3600, "hour" } else if (ch.pause % 60 == 0) .{ ch.pause / 60, "minute" } else .{ ch.pause, "second" };
    return std.fmt.allocPrint(app.arena(), "One message every {d} {s}{s}", .{ n, unit, if (n == 1) "" else "s" }) catch "";
}

pub fn draw(u: *Ui, r: Rect, place: app.Place) void {
    const peer = if (place.peer) |p| app.model.person(p) else null;
    const title = if (peer) |p| p.name else if (app.channelHere()) |c| c.name else "";
    kit.topBar(u, r, if (peer != null) icons.at_sign else icons.hash, title, if (peer) |p| p.bio else pauseNote(), 130);
    const by = r.y + 10.5;
    const right = r.right() - 12;
    const search: Rect = .{ .x = right - 110, .y = by, .w = 34, .h = 34 };
    const pins: Rect = .{ .x = right - 72, .y = by, .w = 34, .h = 34 };
    const kind = if (app.popover) |p| std.meta.activeTag(p.kind) else null;
    if (kit.iconButton(u, id(.{"search"}), "Search messages", icons.search, search, .{ .size = 19, .pressed = kind == .search })) app.pop(.search, search);
    if (kit.iconButton(u, id(.{"pins"}), "Pinned messages", icons.pin, pins, .{ .size = 19, .pressed = kind == .pins })) app.pop(.pins, pins);
    if (kit.iconButton(u, id(.{"toggle-members"}), "Members", icons.users, .{ .x = right - 34, .y = by, .w = 34, .h = 34 }, .{ .size = 19, .pressed = app.members_open })) app.members_open = !app.members_open;

    app.markRead(place);
    const side: f32 = if (app.members_open) 240 else 0;
    if (app.members_open) views.members(u, .{ .x = r.right() - side, .y = r.y + 56, .w = side, .h = r.h - 56 });
    const area: Rect = .{ .x = r.x, .y = r.y + 56, .w = r.w - side, .h = r.h - 56 };
    const buf = app.draft(place);
    const key = id(.{ "composer", place.key() });
    const field_h = @min(u.fieldHeight(key, buf, area.w - 191, composer_options), u.h * 0.4 - 14);
    const box_h = field_h + 28 + @as(f32, if (app.reply_to != null) 42 else 0) + app.files.trayHeight(place);
    list(u, .{ .x = area.x, .y = area.y, .w = area.w, .h = area.h - box_h - 22 }, title, peer);
    composer(u, .{ .x = area.x + 16, .y = area.bottom() - box_h - 18, .w = area.w - 32, .h = box_h }, key, buf, field_h, title, peer != null);
    const note = app.typingNote();
    if (note.len > 0) _ = u.label(text(12, 500), note, area.x + 33, area.bottom() - 18, 18, area.w - 66, kit.c.muted);
}

// ---------------------------------------------------------------- messages

fn list(u: *Ui, r: Rect, title: []const u8, peer: ?models.Person) void {
    const all = app.messagesOf(app.place.?);
    if (target) |t| for (all, 0..) |m, i| if (same(m.id, t)) {
        limit = @max(limit, all.len - i + 20);
    };
    const shown = all[all.len -| limit..];
    const whole = shown.len == all.len;
    const intro: f32 = if (whole) 32 + 8 + 34.5 + 2 + kit.line_height + 12 + @as(f32, if (peer != null) 64 else 0) else 0;
    const fresh: ?Hash = for (shown) |m| {
        if (m.at > app.opened_at and !same(m.author, app.model.me)) break m.id;
    } else null;

    var content = intro;
    const tops = app.arena().alloc(f32, shown.len) catch return;
    for (shown, tops) |m, *top| {
        if (m.new_day) content += rule_height;
        if (fresh != null and same(fresh.?, m.id)) content += rule_height;
        top.* = content;
        content += height(u, m, r.w);
        if (target) |t| if (same(t, m.id)) {
            from_end = -1; // worked out below, once the full height is known
        };
    }
    content += 18;
    const most = @max(0, content - r.h);
    if (from_end > 0 and last_content > 0) from_end += content - last_content;
    last_content = content;
    if (target) |t| {
        for (shown, tops) |m, top| if (same(m.id, t)) {
            from_end = most - (top - r.h / 2 + height(u, m, r.w) / 2);
            flash = t;
            flash_from = u.now;
        };
        target = null;
    }
    from_end = std.math.clamp(from_end, 0, most);
    const key = id(.{"messages"});
    u.scrolls.put(gpa, key, most - from_end) catch {};
    const off = u.scroll(key, r, content);
    from_end = most - (u.scrolls.get(key) orelse 0);
    if (!whole and most - from_end < 400) {
        limit += 100;
        last_content = 0;
        u.again = true;
    }
    const start = if (content < r.h) r.bottom() - content else r.y - off;

    if (whole and start + intro > r.y) {
        var y = start + 32;
        if (peer) |p| {
            kit.avatar(u, p, r.x + 20, y, 64, .{});
            y += 64;
        }
        const big = if (peer != null) title else std.fmt.allocPrint(app.arena(), "#{s}", .{title}) catch "";
        _ = u.label(kit.display(30, 750), big, r.x + 20, y + 8, 34.5, r.w - 40, kit.c.text);
        const note = if (peer) |p| std.fmt.allocPrint(app.arena(), "This is the start of your messages with {s}.", .{app.handleOf(p)}) catch "" else if (all.len > 0) "This is where the channel starts." else "Nothing here yet. Send the first message.";
        _ = u.label(kit.body, note, r.x + 20, y + 44.5, kit.line_height, r.w - 40, kit.c.muted);
    }

    frags = .empty;
    const range = ordered(all);
    // The buttons float over the message above, so they are drawn last but keep their
    // message lit.
    const held = if (tools) |t| if (t.rect.has(u.mx, u.my) and !app.covered()) t.id else null else null;
    var lit: ?struct { m: *Message, top: f32 } = null;
    for (shown, tops, all.len - shown.len..) |m, top, nth| {
        const y = start + top;
        const h = height(u, m, r.w);
        const is_editing = app.editing != null and same(app.editing.?, m.id);
        const visible = y + h > r.y and y < r.bottom();
        if (visible) {
            var ry = y;
            if (fresh != null and same(fresh.?, m.id)) {
                ry -= rule_height;
                rule(u, r, ry, "New", true);
            }
            if (m.new_day) rule(u, r, ry - rule_height, day(m.at), false);
        } else if (!is_editing) continue;
        const gap: f32 = if (m.leads) 14 else 0;
        const box: Rect = .{ .x = r.x, .y = y + gap, .w = r.w, .h = h - gap };
        const busy = (confirming != null and same(confirming.?, m.id)) or if (app.popover) |p| p.kind == .emoji and p.kind.emoji != null and same(p.kind.emoji.?, m.id) else false;
        const hover = busy or (if (held) |x| same(x, m.id) else confirming == null and u.over(box));
        if (hover) lit = .{ .m = m, .top = box.y };
        const mine = same(m.author, app.model.me);
        if (!mine and markdown.mentions(m.text, app.myHandle())) {
            u.c.rect(box, kit.c.accent.fade(0.13));
            u.c.rect(.{ .x = box.x, .y = box.y, .w = 2, .h = box.h }, kit.c.accent);
        } else if (hover) u.c.rect(box, kit.hoverColor());
        if (flash) |f| if (same(f, m.id)) {
            const t = @as(f32, @floatFromInt(u.now - flash_from)) / 1400;
            if (t < 1) {
                u.c.rect(box, kit.c.accent.fade(0.22 * (1 - t) * (1 - t)));
                husk.redrawIn(30);
            } else flash = null;
        };
        lines_of = .{ .id = m.id };
        if (range) |g| if (nth >= g.first and nth <= g.last) {
            lines_of.?.from = if (nth == g.first) g.from else 0;
            lines_of.?.to = if (nth == g.last) g.to else std.math.maxInt(usize);
        };
        _ = item(u, m, r.x, y, r.w, true, hover);
        lines_of = null;
        if (visible and !is_editing and u.asked(u.over(box))) menu.open(u, .{ .message = m.id });
    }
    tools = null;
    if (app.here()) |s| if (s.outside) {
        lit = null;
    };
    if (u.active == select_key) lit = null;
    if (lit) |l| if (app.editing == null or !same(app.editing.?, l.m.id)) toolbar(u, l.m, r.right() - 20, l.top - 16);
    select(u, r, all);
    u.endScroll(key, r, content);
}

// ---------------------------------------------------------------- selecting

/// A place in a message, counted in the text people see, without formatting marks.
const Spot = struct { id: Hash, at: usize };
/// What the mouse selected, from where it went down to where it is now.
var picked: ?struct { from: Spot, to: Spot } = null;
const select_key = id(.{"select"});
/// Text on screen that can be selected, from top to bottom. Only for the picture being drawn.
const Frag = struct { spot: Spot, text: []const u8, style: kit.Style, x: f32, y: f32, w: f32, h: f32 };
var frags: std.ArrayList(Frag) = .empty;
/// The message being drawn, and how much of it is selected.
var lines_of: ?struct { id: Hash, from: usize = 0, to: usize = 0 } = null;

fn indexOf(all: []*Message, who: Hash) ?usize {
    for (all, 0..) |m, i| if (same(m.id, who)) return i;
    return null;
}
/// What is selected, first to last. Nothing any more once one of its ends is deleted.
fn ordered(all: []*Message) ?struct { first: usize, from: usize, last: usize, to: usize } {
    const p = picked orelse return null;
    const a = indexOf(all, p.from.id);
    const b = indexOf(all, p.to.id);
    if (a == null or b == null) {
        picked = null;
        return null;
    }
    if (a.? > b.? or (a.? == b.? and p.from.at > p.to.at)) return .{ .first = b.?, .from = p.to.at, .last = a.?, .to = p.from.at };
    return .{ .first = a.?, .from = p.from.at, .last = b.?, .to = p.to.at };
}
/// The message can have become shorter since, so this never ends up inside a letter.
fn within(s: []const u8, at: usize) usize {
    var i = @min(at, s.len);
    while (i > 0 and i < s.len and s[i] & 0xC0 == 0x80) i -= 1;
    return i;
}
fn selected(all: []*Message) []const u8 {
    const g = ordered(all) orelse return "";
    var out: std.ArrayList(u8) = .empty;
    for (all[g.first .. g.last + 1], g.first..) |m, i| {
        const s = preview(m.text);
        const from = if (i == g.first) within(s, g.from) else 0;
        const to = if (i == g.last) within(s, g.to) else s.len;
        if (i > g.first) out.append(app.arena(), '\n') catch {};
        out.appendSlice(app.arena(), s[from..@max(from, to)]) catch {};
    }
    return out.items;
}

/// Notes a piece of a line for the mouse, and draws what shows that it is selected. The last
/// piece `ends` its line.
fn mark(u: *Ui, s: kit.Style, part: []const u8, x: f32, y: f32, h: f32, at: usize, ends: bool) void {
    const m = lines_of orelse return;
    frags.append(app.arena(), .{ .spot = .{ .id = m.id, .at = at }, .text = part, .style = s, .x = x, .y = y, .w = u.t.width(s, part), .h = h }) catch {};
    if (m.to <= m.from or m.from > at + part.len or m.to <= at) return;
    const from = within(part, m.from -| at);
    const to = within(part, m.to - at);
    const x0 = u.t.width(s, part[0..from]);
    // A little more says that the end of the line is selected too.
    const x1 = u.t.width(s, part[0..to]) + @as(f32, if (ends and m.to > at + part.len) 4 else 0);
    u.c.rect(.{ .x = x + x0, .y = y, .w = x1 - x0, .h = h }, kit.c.accent.fade(0.45));
}

/// The place in the text that is closest to the mouse.
fn spotAt(u: *Ui, x: f32, y: f32) ?Spot {
    var best: ?Frag = null;
    var least: [2]f32 = .{ 0, 0 };
    for (frags.items) |f| {
        const away: [2]f32 = .{ @max(0, f.y - y, y - f.y - f.h), @max(0, f.x - x, x - f.x - f.w) };
        if (best != null and (away[0] > least[0] or (away[0] == least[0] and away[1] >= least[1]))) continue;
        best = f;
        least = away;
    }
    const f = best orelse return null;
    var i: usize = 0;
    var before: f32 = 0;
    while (i < f.text.len) {
        const n = @min(f.text.len, i + (std.unicode.utf8ByteSequenceLength(f.text[i]) catch 1));
        const w = u.t.width(f.style, f.text[0..n]);
        if (x - f.x < (before + w) / 2) break;
        before = w;
        i = n;
    }
    return .{ .id = f.spot.id, .at = f.spot.at + i };
}

/// Lets the mouse select text. Buttons and links on the page come first.
fn select(u: *Ui, r: Rect, all: []*Message) void {
    if (u.pressed) {
        const extend = u.shift and picked != null;
        if (u.over(r) and u.active == 0) if (spotAt(u, u.mx, u.my)) |s| {
            u.active = select_key;
            // Only one thing is selected at a time.
            if (u.edits.get(u.focus)) |e| e.anchor = e.caret;
            if (extend) picked.?.to = s else picked = .{ .from = s, .to = s };
            if (u.clicks > 1) if (indexOf(all, s.id)) |i| {
                const whole = preview(all[i].text);
                const at = within(whole, s.at);
                picked = .{
                    .from = .{ .id = s.id, .at = if (u.clicks == 2) Ui.wordEdge(whole, at, false) else 0 },
                    .to = .{ .id = s.id, .at = if (u.clicks == 2) Ui.wordEdge(whole, at, true) else whole.len },
                };
            };
        };
        if (u.active != select_key) picked = null;
        u.again = true;
    } else if (u.active == select_key and u.down and u.clicks < 2 and picked != null) {
        // Past the edge, the list comes along.
        const past = if (u.my < r.y) r.y - u.my else if (u.my > r.bottom()) r.bottom() - u.my else 0;
        if (past != 0) {
            from_end = @max(0, from_end + std.math.clamp(past * 0.4, -40, 40));
            husk.redrawIn(16);
        }
        if (spotAt(u, u.mx, u.my)) |s| if (!std.meta.eql(s, picked.?.to)) {
            picked.?.to = s;
            u.again = true;
        };
    }
    if (u.cursor == .arrow and (u.active == select_key or u.over(r))) for (frags.items) |f| {
        if (u.active == select_key or (Rect{ .x = f.x, .y = f.y, .w = f.w, .h = f.h }).has(u.mx, u.my)) u.cursor = .text;
    };
    if (picked == null or app.covered() or !std.mem.eql(u8, u.command, "copy:")) return;
    const s = selected(all);
    if (s.len > 0 and u.is("copy:")) husk.copy(s);
}

fn codeColor(k: syntax.Kind) kit.Color {
    return switch (k) {
        .plain => kit.c.text,
        .keyword => kit.c.code_word,
        .constant, .number => kit.c.code_number,
        .string => kit.c.code_text,
        .comment => kit.c.muted,
        .call => kit.c.code_call,
        .key => kit.c.code_key,
    };
}
/// Draws the lines of some code, each piece in its colour. `at` is where it begins in the message.
fn code(u: *Ui, s: kit.Style, source: []const u8, lang: ?*const syntax.Lang, lines: []const husk.ui.Line, x: f32, y: f32, at: usize) void {
    const high = 19.5;
    for (lines, 0..) |l, i| mark(u, s, source[l.start..l.end], x, y + high * @as(f32, @floatFromInt(i)), high, at + l.start, true);
    var scan: syntax.Scanner = .{ .lang = lang orelse {
        for (lines, 0..) |l, i| _ = u.t.draw(&u.c, s, source[l.start..l.end], x, y + high * @as(f32, @floatFromInt(i)), high, kit.c.text);
        return;
    }, .s = source };
    var row: usize = 0;
    var from: usize = 0;
    while (scan.next()) |t| {
        const end = from + t.text.len;
        // A comment can go on over many lines.
        while (row < lines.len) {
            const l = lines[row];
            const a = @max(from, l.start);
            const b = @min(end, l.end);
            if (b > a) _ = u.t.draw(&u.c, s, source[a..b], x + u.t.width(s, source[l.start..a]), y + high * @as(f32, @floatFromInt(row)), high, codeColor(t.kind));
            if (end <= l.end) break;
            row += 1;
        }
        from = end;
    }
}

var code_copied: struct { key: u64 = 0, at: i64 = -9999 } = .{};
/// Shows up in the corner of a block of code under the mouse.
fn copyCode(u: *Ui, box: Rect, b: markdown.Block, nth: usize) void {
    const m = lines_of orelse return;
    const key = id(.{ "copy-code", &m.id, nth });
    const done = code_copied.key == key and u.now - code_copied.at < 1500;
    if (!u.over(box) and !done and !u.record) return;
    const r: Rect = .{ .x = box.right() - 36, .y = box.y + 6, .w = 30, .h = 28 };
    u.c.round(r, 8, kit.c.raised);
    u.c.border(r, @splat(8), 1, kit.c.line);
    if (kit.iconButton(u, key, if (done) "Copied" else "Copy code", if (done) icons.check else icons.copy, r, .{ .size = 15, .pressed = done })) {
        husk.copy(b.raw);
        code_copied = .{ .key = key, .at = u.now };
    }
    if (done) husk.redrawIn(@intCast(@max(1, 1520 - (u.now - code_copied.at))));
}

const rule_height = 38.85;
fn rule(u: *Ui, r: Rect, y: f32, label: []const u8, new: bool) void {
    const s = text(13, 600);
    const w = u.t.width(s, label);
    const mid = y + 29.4;
    const left = r.x + 20;
    const right = r.right() - 20;
    const at = if (new) right - w else (left + right - w) / 2;
    u.c.rect(.{ .x = left, .y = mid, .w = at - 12 - left, .h = 1 }, if (new) kit.c.accent else kit.c.line);
    if (!new) u.c.rect(.{ .x = at + w + 12, .y = mid, .w = right - at - w - 12, .h = 1 }, kit.c.line);
    _ = u.label(s, label, at, y + 20, 18.85, w + 1, if (new) kit.c.accent_text else kit.c.muted);
}

fn height(u: *Ui, m: *Message, w: f32) f32 {
    if (app.editing) |e| if (same(e, m.id)) return item(u, m, 0, 0, w, false, false);
    const key = id(.{ &m.id, std.mem.asBytes(&w) });
    if (heights.get(key)) |h| return h;
    const h = item(u, m, 0, 0, w, false, false);
    heights.put(gpa, key, h) catch {};
    return h;
}

/// Lays out one message, drawing it if asked, and returns its height.
fn item(u: *Ui, m: *Message, x: f32, top: f32, w: f32, drawing: bool, hover: bool) f32 {
    const cx = x + 68;
    const cw = w - 88;
    const author = app.model.person(m.author);
    var y = top + 2 + @as(f32, if (m.leads) 14 else 0);
    if (m.reply) |to| {
        if (drawing) quoted(u, m, to, cx, y, cw);
        y += 22.85;
    }
    const row = y;
    if (m.leads) {
        if (drawing) {
            const k = id(.{ "face", &m.id });
            const face: Rect = .{ .x = x + 16, .y = y, .w = 40, .h = 40 };
            const b = u.button(k, std.fmt.allocPrint(app.arena(), "Profile of {s}", .{author.name}) catch "", face);
            kit.avatar(u, author, face.x, face.y, 40, .{ .me = same(m.author, app.model.me), .hover = b.hover, .key = k });
            const nw = @min(u.t.width(kit.strong, author.name), cw - 160);
            const name: Rect = .{ .x = cx, .y = y, .w = nw, .h = kit.line_height };
            const n = u.button(id(.{ "name", &m.id }), author.name, name);
            _ = u.label(kit.strong, author.name, cx, y, kit.line_height, nw, kit.c.text);
            if (n.hover) u.c.rect(.{ .x = cx, .y = y + 18, .w = nw, .h = 1 }, kit.c.text);
            if (u.asked(b.hover or n.hover)) menu.open(u, .{ .person = m.author });
            if (b.clicked or n.clicked) app.pop(.{ .profile = m.author }, if (b.clicked) face else name);
            var tx = cx + nw + 9;
            tx += u.label(text(12, 400), clock(m.at), tx, y + 1, kit.line_height, 100, kit.c.muted) + 9;
            if (m.pinned) {
                kit.icon(u, icons.pin, tx, y + 5, 13, kit.c.muted);
                _ = u.label(text(12, 400), "Pinned", tx + 16, y + 1, kit.line_height, 80, kit.c.muted);
            }
        }
        y += kit.line_height;
    } else if (drawing and hover) _ = u.label(text(11, 400), clock(m.at), x + 16, y, 22, 50, kit.c.muted);

    if (app.editing != null and same(app.editing.?, m.id)) {
        y += editor(u, m, cx, y, cw, drawing);
    } else {
        if (drawing) u.say(m.text);
        if (m.text.len > 0) y += rich(u, m.text, cx, y, cw, drawing);
        if (m.edited != 0) {
            if (drawing) _ = u.label(text(12, 400), "Edited", cx, y, 18, 100, kit.c.muted);
            y += 18;
        }
    }
    if (m.files.len > 0) y += app.files.draw(u, m, cx, y, cw, drawing);
    if (m.reactions.items.len > 0) y += reactions(u, m, cx, y, cw, drawing);
    if (m.leads) y = @max(y, row + 40);
    return y + 2 - top;
}

fn quoted(u: *Ui, m: *Message, to: Hash, x: f32, y: f32, w: f32) void {
    const s = text(13, 400);
    const old = app.find(to);
    var color = kit.c.muted;
    if (old != null) {
        const b = u.button(id(.{ "quoted", &m.id }), "Go to the original message", .{ .x = x, .y = y, .w = w, .h = 22.85 });
        if (b.hover) color = kit.c.text;
        if (b.clicked) jump(to);
    }
    u.c.svg("M4 18v-2a4 4 0 0 1 4-4H20 M15 17l5-5-5-5", x, y + 4, 24, 14, .{ .stroke = 2 }, 0, color);
    if (old) |o| {
        const name = app.model.person(o.author).name;
        const nw = u.label(text(13, 700), name, x + 20, y, 22.85, w / 2, color);
        const first = std.mem.sliceTo(summary(o), '\n');
        _ = u.label(s, first, x + 26 + nw, y, 22.85, w - 26 - nw, color);
    } else _ = u.label(s, "The original message was deleted", x + 20, y, 22.85, w - 20, color);
}

fn reactions(u: *Ui, m: *Message, x: f32, top: f32, w: f32, drawing: bool) f32 {
    var y = top + 5;
    var at = x;
    for (m.reactions.items, 0..) |r, i| {
        const n = std.fmt.allocPrint(app.arena(), "{d}", .{r.users.items.len}) catch "";
        const ew = u.t.width(text(14, 400), r.emoji);
        const bw = ew + u.t.width(text(13, 650), n) + 24;
        if (at + bw > x + w and at > x) {
            at = x;
            y += 31;
        }
        if (drawing) {
            const box: Rect = .{ .x = at, .y = y, .w = bw, .h = 26 };
            const on = m.reacted(r.emoji, app.model.me);
            const b = u.button(id(.{ "reaction", &m.id, i }), r.emoji, box);
            u.c.round(box, 8, if (on) kit.c.accent.over(0.24, kit.c.main) else kit.c.raised);
            u.c.border(box, @splat(8), 1, if (on) kit.c.accent else kit.c.line);
            _ = u.label(text(14, 400), r.emoji, at + 10, y, 26, 60, kit.c.text);
            _ = u.label(text(13, 650), n, at + 14 + ew, y, 26, 40, kit.c.text);
            if (b.hover) {
                var who: std.ArrayList(u8) = .empty;
                for (r.users.items, 0..) |p, k| {
                    if (k > 0) who.appendSlice(app.arena(), ", ") catch {};
                    if (k == 8) {
                        who.appendSlice(app.arena(), "and more") catch {};
                        break;
                    }
                    who.appendSlice(app.arena(), app.model.person(p).name) catch {};
                }
                u.tooltip(b, box, who.items);
            }
            if (b.clicked) app.react(m, r.emoji);
        }
        at += bw + 5;
    }
    return y + 26 + 3 - top;
}

const edit_options: husk.ui.FieldOptions = .{ .multiline = true, .max = models.max_text };
fn editor(u: *Ui, m: *Message, x: f32, y: f32, w: f32, drawing: bool) f32 {
    const key = id(.{"edit"});
    const inner = @min(u.fieldHeight(key, &edit_text, w - 26, edit_options), 8 * kit.line_height);
    const total = 4 + inner + 22 + 4 + kit.button_height + 8;
    if (!drawing) return total;
    const box: Rect = .{ .x = x, .y = y + 4, .w = w, .h = inner + 22 };
    u.c.round(box, 9, kit.c.side);
    u.c.border(box, @splat(9), 1, if (u.focus == key) kit.c.accent else kit.c.line);
    const f = u.field(key, "Edit message", .{ .x = x + 13, .y = box.y + 11, .w = w - 26, .h = inner }, box, &edit_text, edit_options);
    const now = std.mem.trim(u8, edit_text.items, " \n");
    const by = box.bottom() + 4;
    const cancel = kit.button(u, id(.{"edit-cancel"}), "Cancel", .{ .x = x, .y = by, .w = kit.buttonWidth(u, "Cancel"), .h = kit.button_height }, .{});
    const save = kit.button(u, id(.{"edit-save"}), "Save", .{ .x = x + kit.buttonWidth(u, "Cancel") + 8, .y = by, .w = kit.buttonWidth(u, "Save"), .h = kit.button_height }, .{ .kind = .primary, .enabled = now.len > 0 });
    if (cancel or (!app.covered() and u.is("cancelOperation:"))) {
        app.editing = null;
        u.focus = 0;
    } else if ((save or f.submit) and now.len > 0) {
        app.edit(m, now);
        app.editing = null;
        u.focus = 0;
    }
    return total;
}

fn toolbar(u: *Ui, m: *Message, right: f32, y: f32) void {
    const mine = same(m.author, app.model.me);
    const asking = confirming != null and same(confirming.?, m.id);
    const question = "Delete this message?";
    const deletes = app.mayDelete(m);
    const n: f32 = 4 + @as(f32, if (mine) 1 else 0) + @as(f32, if (deletes) 1 else 0);
    const w: f32 = if (asking) u.t.width(text(14, 400), question) + 16 + 56 + 64 + 14 else n * 32 + 4;
    const box: Rect = .{ .x = right - w, .y = y, .w = w, .h = 34 };
    tools = .{ .id = m.id, .rect = box };
    u.openLayer(box, false);
    defer u.layer = 0;
    u.c.round(box, 10, kit.c.raised);
    u.c.border(box, @splat(10), 1, kit.c.line);
    if (asking) {
        const tw = u.label(text(14, 400), question, box.x + 11, y, 34, 200, kit.c.text);
        const at = box.x + 11 + tw + 10;
        if (kit.button(u, id(.{"keep"}), "Keep", .{ .x = at, .y = y + 3, .w = 54, .h = 28 }, .{ .size = 14 })) confirming = null;
        if (kit.button(u, id(.{"delete-now"}), "Delete", .{ .x = at + 57, .y = y + 3, .w = 64, .h = 28 }, .{ .size = 14, .kind = .danger, .name = "Delete message" })) {
            confirming = null;
            app.remove(m.id);
        }
        return;
    }
    const looks = [_]struct { []const u8, []const u8 }{ .{ "React", icons.smile_plus }, .{ "Reply", icons.reply }, .{ if (m.pinned) "Unpin" else "Pin", icons.pin }, .{ "Copy text", icons.copy }, .{ "Edit", icons.pencil }, .{ "Delete", icons.trash_2 } };
    var at = box.x + 3;
    for (looks, 0..) |l, i| {
        const tool: Tool = @fromBackingInt(@intCast(i));
        if ((!mine and tool == .edit) or (!deletes and tool == .delete)) continue;
        const r: Rect = .{ .x = at, .y = y + 3, .w = 30, .h = 28 };
        at += 32;
        if (!kit.iconButton(u, id(.{ "tool", i }), l[0], l[1], r, .{ .size = 17, .pressed = tool == .pin and m.pinned })) continue;
        doTo(u, m, tool, r);
    }
}

pub const Tool = enum { react, reply, pin, copy, edit, delete };
pub fn doTo(u: *Ui, m: *Message, tool: Tool, r: Rect) void {
    switch (tool) {
        .react => app.pop(.{ .emoji = m.id }, r),
        .reply => {
            app.reply_to = m.id;
            u.focus = 0;
        },
        .pin => app.pin(m),
        .copy => husk.copy(m.text),
        .edit => {
            app.editing = m.id;
            edit_text.clearRetainingCapacity();
            edit_text.appendSlice(gpa, m.text) catch {};
            u.setFocus(id(.{"edit"}), &edit_text);
        },
        .delete => confirming = m.id,
    }
}

// ---------------------------------------------------------------- writing

const composer_options: husk.ui.FieldOptions = .{ .multiline = true, .max = models.max_text };

fn composer(u: *Ui, r: Rect, key: u64, buf: *kit.Buffer, field_h: f32, title: []const u8, direct: bool) void {
    if (app.here()) |s| if (s.outside) {
        u.c.round(r, 13, kit.c.side);
        _ = u.label(kit.body, "You are no longer in this server. Right-click it on the left to remove it.", r.x + 17, r.y, r.h, r.w - 34, kit.c.muted);
        return;
    };
    var y = r.y;
    if (app.reply_to) |to| {
        u.c.roundEach(.{ .x = r.x, .y = y, .w = r.w, .h = 42 }, .{ 13, 13, 0, 0 }, kit.c.side);
        const name = if (app.find(to)) |m| app.model.person(m.author).name else "a deleted message";
        const w = u.label(text(14, 400), "Replying to ", r.x + 16, y, 42, 200, kit.c.muted);
        _ = u.label(text(14, 700), name, r.x + 16 + w, y, 42, r.w - 160, kit.c.muted);
        if (kit.iconButton(u, id(.{"cancel-reply"}), "Cancel reply", icons.x, .{ .x = r.right() - 42, .y = y + 3, .w = 36, .h = 36 }, .{ .size = 16 })) app.reply_to = null;
        y += 42;
    }
    const e = u.edit(key);
    if (insertion.len > 0) {
        const at = @min(e.caret, buf.items.len);
        if (buf.items.len + insertion.len <= models.max_text) {
            buf.insertSlice(gpa, at, insertion) catch {};
            e.caret = at + insertion.len;
            e.anchor = e.caret;
        }
        insertion = "";
    }
    const here = app.place.?;
    const attached = app.files.count(here) > 0;
    const top: f32 = if (app.reply_to != null) 0 else 13;
    if (attached) {
        const h = app.files.trayHeight(here);
        const all: Rect = .{ .x = r.x, .y = y, .w = r.w, .h = r.bottom() - y };
        u.c.roundEach(all, .{ top, top, 13, 13 }, kit.c.raised);
        app.files.tray(u, here, .{ .x = r.x, .y = y, .w = r.w, .h = h });
        y += h;
    }
    const box: Rect = .{ .x = r.x, .y = y, .w = r.w, .h = r.bottom() - y };
    const under: kit.Color = kit.c.raised;
    const outer: Rect = if (attached) .{ .x = box.x, .y = box.y - app.files.trayHeight(here), .w = box.w, .h = box.h + app.files.trayHeight(here) } else box;
    if (!attached) u.c.roundEach(box, .{ top, top, 13, 13 }, under);
    u.c.border(outer, .{ top, top, 13, 13 }, 1, if (u.focus == key) kit.c.accent else kit.c.line);
    var o = composer_options;
    o.autofocus = !app.covered() and app.editing == null;
    const hint = std.fmt.allocPrint(app.arena(), "Message {s}{s}", .{ if (direct) "@" else "#", title }) catch "";
    o.placeholder = hint;
    const f = u.field(key, "Message", .{ .x = box.x + 17, .y = box.y + 14, .w = box.w - 159, .h = field_h }, .{ .x = box.x, .y = box.y, .w = box.w - 132, .h = box.h }, buf, o);
    if (f.changed) {
        suggest_off = false;
        suggest_choice = 0;
        app.typing(std.mem.trim(u8, buf.items, " \n\t").len > 0);
    }
    const full = attached or std.mem.trim(u8, buf.items, " \n\t").len > 0;
    const by = box.bottom() - 43;
    const smile: Rect = .{ .x = box.right() - 85, .y = by, .w = 36, .h = 36 };
    if (kit.iconButton(u, id(.{"emoji"}), "Emoji", icons.smile, smile, .{ .size = 21 })) app.pop(.{ .emoji = null }, smile);
    const clip: Rect = .{ .x = box.right() - 125, .y = by, .w = 36, .h = 36 };
    if (kit.iconButton(u, id(.{"attach"}), "Attach a file", icons.paperclip, clip, .{ .size = 20 })) app.files.choose();
    const go: Rect = .{ .x = box.right() - 43, .y = by, .w = 36, .h = 36 };
    var sent = false;
    const left = app.toWait();
    if (left > 0) {
        const s = @divTrunc(left + 999, 1000);
        const label = (if (s < 60) std.fmt.allocPrint(app.arena(), "{d}s", .{s}) else if (s < 3600) std.fmt.allocPrint(app.arena(), "{d}:{d:0>2}", .{ @divTrunc(s, 60), @as(u64, @intCast(@mod(s, 60))) }) else std.fmt.allocPrint(app.arena(), "{d}h {d}m", .{ @divTrunc(s, 3600), @divTrunc(@mod(s, 3600), 60) })) catch "";
        const style = text(13, 650);
        const b = u.button(id(.{"wait"}), "You can write again soon", go);
        u.tooltip(b, go, "You can write again soon");
        _ = u.label(style, label, go.x + (go.w - u.t.width(style, label)) / 2, go.y, go.h, 60, kit.c.muted);
        husk.redrawIn(@intCast(@mod(left - 1, 1000) + 1));
    } else if (full) {
        const b = u.button(id(.{"send"}), "Send message", go);
        u.c.round(go, 9, kit.c.accent);
        u.tooltip(b, go, "Send message");
        sent = b.clicked;
    }
    if (left == 0) kit.icon(u, icons.send_horizontal, go.x + 8.5, go.y + 8.5, 19, if (full) kit.c.ink else kit.c.muted.fade(0.5));

    if (f.focused and !app.covered()) if (suggest(u, r, buf, e)) return;
    if ((f.submit or sent) and full) {
        if (app.send(std.mem.trim(u8, buf.items, " \n\t"))) buf.clearRetainingCapacity();
        return;
    }
    if (app.reply_to != null and !app.covered() and u.is("cancelOperation:")) app.reply_to = null;
}

/// Offers people while an @name is being typed.
fn suggest(u: *Ui, r: Rect, buf: *kit.Buffer, e: *husk.ui.Edit) bool {
    if (suggest_off or e.caret != e.anchor or e.mark.end > e.mark.start) return false;
    var at = @min(e.caret, buf.items.len);
    while (at > 0 and (std.ascii.isAlphanumeric(buf.items[at - 1]) or buf.items[at - 1] == '_')) at -= 1;
    if (at == 0 or buf.items[at - 1] != '@') return false;
    if (at > 1 and std.mem.indexOfScalar(u8, " \n\t", buf.items[at - 2]) == null) return false;
    const query = buf.items[at..e.caret];
    const s = app.here() orelse return false;
    var found: std.ArrayList(models.Person) = .empty;
    const ids: []const Hash = if (s.peer) |p| app.arena().dupe(Hash, &.{p}) catch return false else s.members.items;
    for (ids) |who| {
        if (same(who, app.model.me)) continue;
        const p = app.model.person(who);
        if (found.items.len < 6 and std.ascii.startsWithIgnoreCase(p.name, query)) found.append(app.arena(), p) catch {};
    }
    const n = found.items.len;
    if (n == 0) return false;
    u.capture = true;
    if (u.is("moveDown:")) suggest_choice = (suggest_choice + 1) % n;
    if (u.is("moveUp:")) suggest_choice = (suggest_choice + n - 1) % n;
    suggest_choice = @min(suggest_choice, n - 1);
    var pick: ?models.Person = if (u.is("insertNewline:") or u.is("insertTab:")) found.items[suggest_choice] else null;
    if (u.is("cancelOperation:")) suggest_off = true;

    const h = 14 + 36 * @as(f32, @floatFromInt(n));
    const box: Rect = .{ .x = r.x, .y = r.y - 4 - h, .w = @min(380, r.w), .h = h };
    u.openLayer(box, false);
    defer u.layer = 0;
    u.c.shadow(box, 12, 40, 16, kit.c.shadow);
    u.c.round(box, 12, kit.c.raised);
    u.c.border(box, @splat(12), 1, kit.c.line);
    for (found.items, 0..) |p, i| {
        const row: Rect = .{ .x = box.x + 7, .y = box.y + 7 + 36 * @as(f32, @floatFromInt(i)), .w = box.w - 14, .h = 36 };
        const b = u.button(id(.{ "suggest", &p.id }), app.handleOf(p), row);
        if (b.hover or i == suggest_choice) u.c.round(row, 8, kit.activeColor());
        kit.avatar(u, p, row.x + 8, row.y + 6, 24, .{});
        const w = u.label(text(15, 600), p.name, row.x + 42, row.y, 36, row.w - 110, kit.c.text);
        _ = u.label(kit.body, app.tagOf(p), row.x + 42 + w, row.y, 36, 130, kit.c.muted);
        if (b.clicked) pick = p;
    }
    if (pick) |p| u.insert(std.fmt.allocPrint(app.arena(), "@{s} ", .{app.handleOf(p)}) catch "", .{ .start = at - 1, .end = e.caret }, false);
    return true;
}

// ---------------------------------------------------------------- formatted text

const Piece = struct { text: []const u8, run: usize, x: f32, w: f32, line: usize, end: enum { none, space, line } = .none };

fn styleOf(r: markdown.Run) kit.Style {
    return switch (r.kind) {
        .code => .{ .family = .mono, .size = 13 },
        .mention => .{ .weight = 600, .italic = r.italic },
        else => .{ .weight = if (r.bold) 700 else 400, .italic = r.italic },
    };
}
fn padding(r: markdown.Run) f32 {
    return switch (r.kind) {
        .code => 5,
        .mention => 4,
        else => 0,
    };
}

fn split(u: *Ui, runs: []const markdown.Run) []Piece {
    const a = app.arena();
    var out: std.ArrayList(Piece) = .empty;
    for (runs, 0..) |r, i| {
        const s = styleOf(r);
        if (r.kind != .text) {
            out.append(a, .{ .text = r.text, .run = i, .x = 0, .w = u.t.width(s, r.text) + 2 * padding(r), .line = 0 }) catch return out.items;
            continue;
        }
        var from: usize = 0;
        while (from < r.text.len) {
            var to = std.mem.indexOfAnyPos(u8, r.text, from, " \n") orelse r.text.len;
            const line = to < r.text.len and r.text[to] == '\n';
            const word = to;
            if (!line) while (to < r.text.len and r.text[to] == ' ') {
                to += 1;
            };
            const part = r.text[from..to];
            out.append(a, .{ .text = part, .run = i, .x = 0, .w = if (part.len > 0) u.t.width(s, part) else 0, .line = 0, .end = if (line) .line else if (to > word) .space else .none }) catch return out.items;
            from = if (line) to + 1 else to;
        }
    }
    return out.items;
}

/// Places runs on lines no wider than `width`. Returns the pieces and the number of lines.
fn flow(u: *Ui, runs: []const markdown.Run, width: f32) struct { []Piece, usize } {
    const a = app.arena();
    const parts = split(u, runs);
    var out: std.ArrayList(Piece) = .empty;
    var x: f32 = 0;
    var line: usize = 0;
    var i: usize = 0;
    while (i < parts.len) {
        // A word can change style halfway, and must still stay together.
        var j = i;
        var w: f32 = 0;
        while (true) : (j += 1) {
            w += parts[j].w;
            if (parts[j].end != .none or j + 1 == parts.len) break;
        }
        const last = parts[j];
        const bare = w - (if (last.end == .space) u.t.width(styleOf(runs[last.run]), " ") else 0);
        if (x > 0 and x + bare > width) {
            x = 0;
            line += 1;
        }
        for (parts[i .. j + 1]) |p| {
            const r = runs[p.run];
            const s = styleOf(r);
            var rest = p.text;
            // Only a word too long for a whole line is ever cut.
            while (bare > width and x + u.t.width(s, std.mem.trimEnd(u8, rest, " ")) + 2 * padding(r) > width) {
                var n: usize = 0;
                while (n < rest.len) {
                    const next = n + (std.unicode.utf8ByteSequenceLength(rest[n]) catch 1);
                    if (x + u.t.width(s, rest[0..@min(next, rest.len)]) + 2 * padding(r) > width) break;
                    n = @min(next, rest.len);
                }
                if (n == 0) {
                    if (x == 0) break;
                } else out.append(a, .{ .text = rest[0..n], .run = p.run, .x = x, .w = u.t.width(s, rest[0..n]) + 2 * padding(r), .line = line }) catch break;
                rest = rest[n..];
                x = 0;
                line += 1;
            }
            if (rest.len == 0) continue;
            const pw = if (rest.len == p.text.len) p.w else u.t.width(s, rest) + 2 * padding(r);
            const prev = if (out.items.len > 0) &out.items[out.items.len - 1] else null;
            if (prev != null and prev.?.run == p.run and prev.?.line == line and prev.?.text.ptr + prev.?.text.len == rest.ptr) {
                prev.?.text.len += rest.len;
                prev.?.w += pw;
            } else out.append(a, .{ .text = rest, .run = p.run, .x = x, .w = pw, .line = line }) catch {};
            x += pw;
        }
        if (last.end == .line) {
            x = 0;
            line += 1;
        }
        i = j + 1;
    }
    return .{ out.items, line + 1 };
}

/// Turns mentions into the name people go by now. Ones that mean nobody stay as typed.
fn resolve(runs: []const markdown.Run) []markdown.Run {
    const out = app.arena().dupe(markdown.Run, runs) catch return &.{};
    for (out) |*r| if (r.kind == .mention) {
        if (app.byHandle(r.text)) |p| {
            r.text = std.fmt.allocPrint(app.arena(), "@{s}", .{p.name}) catch "";
            r.strike = same(p.id, app.model.me); // marks a mention of ourselves
        } else {
            r.text = std.fmt.allocPrint(app.arena(), "@{s}", .{r.text}) catch "";
            r.kind = .text;
        }
    };
    return out;
}

/// Message text without its formatting marks, for lists and quotes.
pub fn preview(source: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    const a = app.arena();
    for (markdown.parse(a, source) catch return source) |b| {
        if (out.items.len > 0) out.append(a, '\n') catch {};
        out.appendSlice(a, b.text) catch {};
        for (resolve(b.runs)) |r| out.appendSlice(a, r.text) catch {};
    }
    return out.items;
}

/// The same for a whole message, which may only have files.
pub fn summary(m: *const Message) []const u8 {
    if (m.files.len == 0) return preview(m.text);
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(app.arena(), preview(m.text)) catch {};
    for (m.files) |f| {
        if (out.items.len > 0) out.append(app.arena(), '\n') catch {};
        out.appendSlice(app.arena(), f.name) catch {};
    }
    return out.items;
}

/// Draws formatted text and returns its height.
fn rich(u: *Ui, source: []const u8, x: f32, top: f32, width: f32, drawing: bool) f32 {
    var y = top;
    const blocks = markdown.parse(app.arena(), source) catch return 0;
    // Where each block begins in the text people see, counted the way `preview` joins them.
    var at: usize = 0;
    for (blocks, 0..) |b, n| {
        if (at > 0) at += 1;
        if (b.kind == .code) {
            defer at += b.text.len;
            const mono: kit.Style = .{ .family = .mono, .size = 13 };
            const w = @min(640, width);
            var lines: std.ArrayList(husk.ui.Line) = .empty;
            defer lines.deinit(gpa);
            u.wrap(mono, b.text, w - 30, &lines);
            const h = 19.5 * @as(f32, @floatFromInt(lines.items.len)) + 22;
            if (drawing) {
                const box: Rect = .{ .x = x, .y = y + 6, .w = w, .h = h };
                u.c.round(box, 10, kit.c.side);
                u.c.border(box, @splat(10), 1, kit.c.line);
                code(u, mono, b.text, b.lang, lines.items, x + 15, box.y + 11, at);
                copyCode(u, box, b, n);
            }
            y += h + 12;
            continue;
        }
        const quote = b.kind == .quote;
        const left: f32 = if (quote) 15 else 0;
        const runs = resolve(b.runs);
        const begins = app.arena().alloc(usize, runs.len) catch return y - top;
        for (runs, begins) |run, *begin| {
            begin.* = at;
            at += run.text.len;
        }
        const pieces, const lines = flow(u, runs, width - left);
        const h = kit.line_height * @as(f32, @floatFromInt(lines));
        if (quote) y += 2;
        if (drawing) {
            if (quote) u.c.rect(.{ .x = x, .y = y, .w = 3, .h = h }, kit.c.line);
            const base = if (quote) kit.c.muted else kit.c.text;
            for (pieces, 0..) |p, i| {
                const r = runs[p.run];
                const px = x + left + p.x;
                const py = y + kit.line_height * @as(f32, @floatFromInt(p.line));
                var color = base;
                switch (r.kind) {
                    .code => u.c.round(.{ .x = px, .y = py + 0.5, .w = p.w, .h = 21 }, 5, kit.c.side),
                    .mention => {
                        u.c.round(.{ .x = px, .y = py + 0.5, .w = p.w, .h = 21 }, 5, if (r.strike) kit.c.accent else kit.activeColor());
                        if (r.strike) color = kit.c.ink;
                    },
                    .link => {
                        color = kit.c.accent_text;
                        u.c.rect(.{ .x = px, .y = py + 18, .w = p.w, .h = 1 }, color);
                        if (u.button(id(.{ "link", source.ptr[0..@min(source.len, 64)], n, i }), r.text, .{ .x = px, .y = py, .w = p.w, .h = kit.line_height }).clicked) husk.openLink(r.text);
                    },
                    .text => {},
                }
                mark(u, styleOf(r), p.text, px + padding(r), py, kit.line_height, begins[p.run] + (p.text.ptr - r.text.ptr), i + 1 == pieces.len or pieces[i + 1].line != p.line);
                const w = u.t.draw(&u.c, styleOf(r), p.text, px + padding(r), py, kit.line_height, color);
                if (r.kind != .mention and r.strike) u.c.rect(.{ .x = px, .y = py + 11.5, .w = w, .h = 1 }, color);
            }
        }
        y += h + @as(f32, if (quote) 2 else 0);
    }
    return y - top;
}
