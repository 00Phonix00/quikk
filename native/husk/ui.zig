//! Immediate-mode interface: each picture, the app describes everything on screen, and
//! widgets answer right there. State that has to survive is kept here by id.
const std = @import("std");
const canvas = @import("canvas.zig");
const texts = @import("text.zig");
const gpa = std.heap.c_allocator;
pub const Rect = canvas.Rect;
pub const Color = canvas.Color;
pub const Style = texts.Style;
pub const Buffer = std.ArrayList(u8);

pub fn hash(parts: anytype) u64 {
    var h = std.hash.Wyhash.init(7);
    inline for (parts) |p| {
        if (@TypeOf(p) == u64 or @TypeOf(p) == usize) h.update(std.mem.asBytes(&p)) else h.update(p);
        h.update("\x00");
    }
    return h.final();
}

pub const Theme = struct {
    text: Color,
    muted: Color,
    line: Color,
    field: Color,
    accent: Color,
    ring: Color,
    tip: Color,
};

pub const Button = struct { hover: bool, held: bool, clicked: bool, id: u64 };

pub const Line = struct { start: usize, end: usize };

const Snapshot = struct { text: []u8, caret: usize };
pub const Edit = struct {
    caret: usize = 0,
    anchor: usize = 0,
    /// Text still being composed, such as an accent waiting for its letter.
    mark: Line = .{ .start = 0, .end = 0 },
    lines: std.ArrayList(Line) = .empty,
    style: Style = .{},
    multiline: bool = false,
    max: usize = 200,
    changed: bool = false,
    submit: bool = false,
    follow: bool = true,
    scroll: f32 = 0,
    goal: ?f32 = null,
    undo: std.ArrayList(Snapshot) = .empty,
    redo: std.ArrayList(Snapshot) = .empty,
    typing: bool = false,

    fn sel(e: Edit) Line {
        return .{ .start = @min(e.caret, e.anchor), .end = @max(e.caret, e.anchor) };
    }
};

const Layer = struct { rect: Rect, modal: bool };
pub const Cursor = enum { arrow, hand, text };
pub const Named = struct { name: []const u8, rect: Rect, layer: usize };

pub const FieldOptions = struct {
    style: Style = .{},
    placeholder: []const u8 = "",
    line_height: f32 = 21.75,
    multiline: bool = false,
    max: usize = 200,
    /// Takes the keyboard whenever nothing else has it.
    autofocus: bool = false,
};

pub const Ui = struct {
    c: canvas.Canvas = .{},
    t: texts.Text,
    theme: Theme = undefined,
    w: f32 = 0,
    h: f32 = 0,
    now: i64 = 0,

    mx: f32 = -1,
    my: f32 = -1,
    down: bool = false,
    pressed: bool = false,
    released: bool = false,
    clicks: usize = 0,
    wheel: f32 = 0,
    shift: bool = false,
    /// A key command nobody in particular handled, named as macOS names it.
    command: []const u8 = "",
    /// While set, arrows, return, tab and escape go to `command` even from a text field.
    capture: bool = false,
    capture_last: bool = false,

    active: u64 = 0,
    focus: u64 = 0,
    /// Room above and below a scroll bar.
    bar_inset: f32 = 2,
    /// Given to something that may only appear in the next picture.
    focus_new: bool = false,
    ring: bool = false,
    tabs: std.ArrayList(u64) = .empty,
    layer: usize = 0,
    layers: std.ArrayList(Layer) = .empty,
    last_layers: std.ArrayList(Layer) = .empty,
    scrolls: std.AutoHashMapUnmanaged(u64, f32) = .empty,
    /// Each one stays where it is in memory while others are added.
    edits: std.AutoHashMapUnmanaged(u64, *Edit) = .empty,
    cursor: Cursor = .arrow,

    /// The focused field, for the system's text input.
    input: ?*Buffer = null,
    caret_box: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    caret_since: i64 = 0,

    tip: []const u8 = "",
    tip_box: Rect = undefined,
    tip_since: i64 = 0,
    tip_id: u64 = 0,
    tip_seen: bool = false,

    /// Everything on screen by name, filled only while testing.
    record: bool = false,
    /// Set while drawing when a size turned out different, to draw once more right away.
    again: bool = false,
    /// The other mouse button was just pressed.
    context: bool = false,
    names: std.ArrayList(Named) = .empty,
    words: std.ArrayList(u8) = .empty,

    copy: *const fn ([]const u8) void,

    // ---------------------------------------------------------- one picture

    pub fn begin(u: *Ui, px: []u32, stride: u32, w: u32, h: u32, scale: f32, now: i64) void {
        u.t.nextFrame(scale);
        u.c.begin(px, stride, w, h, scale);
        u.w = @as(f32, @floatFromInt(w)) / scale;
        u.h = @as(f32, @floatFromInt(h)) / scale;
        u.now = now;
        u.cursor = .arrow;
        u.layer = 0;
        u.input = null;
        u.capture = false;
        u.tip_seen = false;
        u.again = false;
        std.mem.swap(std.ArrayList(Layer), &u.layers, &u.last_layers);
        u.layers.clearRetainingCapacity();
        u.tabs.clearRetainingCapacity();
        for (u.names.items) |n| gpa.free(n.name);
        u.names.clearRetainingCapacity();
        u.words.clearRetainingCapacity();
    }

    pub fn end(u: *Ui) void {
        if (std.mem.eql(u8, u.command, "insertTab:") or std.mem.eql(u8, u.command, "insertBacktab:")) u.moveFocus(u.command.len == 10);
        u.capture_last = u.capture;
        if (u.pressed and u.active == 0) u.focus = 0;
        // Whatever had the focus may be gone, or behind a dialog.
        if (!u.focus_new and u.focus != 0 and std.mem.indexOfScalar(u64, u.tabs.items, u.focus) == null) u.focus = 0;
        u.focus_new = false;
        if (u.released) u.active = 0;
        if (!u.tip_seen) u.tip_id = 0;
        if (u.tip_id != 0 and u.now - u.tip_since > 550 and !u.down) u.drawTip();
        u.pressed = false;
        u.released = false;
        u.context = false;
        u.wheel = 0;
        u.command = "";
    }

    fn moveFocus(u: *Ui, forward: bool) void {
        const n = u.tabs.items.len;
        if (n == 0) return;
        u.ring = true;
        const at = std.mem.indexOfScalar(u64, u.tabs.items, u.focus);
        const next = if (at) |i| (if (forward) (i + 1) % n else (i + n - 1) % n) else if (forward) 0 else n - 1;
        u.focus = u.tabs.items[next];
        if (u.edits.get(u.focus)) |e| e.follow = true;
        u.caret_since = u.now;
    }

    /// Opens something above everything so far. A modal one also blocks all clicks below.
    pub fn openLayer(u: *Ui, rect: Rect, modal: bool) void {
        u.layers.append(gpa, .{ .rect = rect, .modal = modal }) catch {};
        u.layer = u.layers.items.len;
        if (modal) u.tabs.clearRetainingCapacity();
    }

    /// Whether the mouse can reach this place, with nothing in front of it.
    pub fn over(u: *const Ui, r: Rect) bool {
        if (!r.has(u.mx, u.my) or !u.c.clipRect().has(u.mx, u.my)) return false;
        for (u.last_layers.items, 1..) |l, i| if (i > u.layer and (l.modal or l.rect.has(u.mx, u.my))) return false;
        return true;
    }

    /// A click that landed outside `r`, for closing things.
    pub fn clickedOutside(u: *const Ui, r: Rect) bool {
        return u.pressed and !r.has(u.mx, u.my) and u.last_layers.items.len <= u.layer;
    }

    /// Whether this was just clicked with the other mouse button.
    pub fn asked(u: *Ui, hover: bool) bool {
        if (!hover or !u.context) return false;
        u.context = false;
        return true;
    }

    pub fn is(u: *Ui, command: []const u8) bool {
        if (!std.mem.eql(u8, u.command, command)) return false;
        u.command = "";
        return true;
    }

    // ---------------------------------------------------------- widgets

    /// Names something that is only looked at.
    pub fn note(u: *Ui, name: []const u8, r: Rect) void {
        if (!u.record) return;
        const seen = r.overlap(u.c.clipRect());
        if (seen.w <= 0 or seen.h <= 0) return;
        u.names.append(gpa, .{ .name = gpa.dupe(u8, name) catch return, .rect = seen, .layer = u.layer }) catch {};
    }

    /// Notes text that was drawn in pieces, for tests to find.
    pub fn say(u: *Ui, text: []const u8) void {
        if (!u.record) return;
        u.words.appendSlice(gpa, text) catch {};
        u.words.append(gpa, '\n') catch {};
    }

    pub fn button(u: *Ui, id: u64, name: []const u8, r: Rect) Button {
        u.note(name, r);
        if (r.overlap(u.c.clipRect()).h > 0) u.tabs.append(gpa, id) catch {};
        const hover = u.over(r);
        if (hover) u.cursor = .hand;
        if (hover and u.pressed) {
            u.active = id;
            u.ring = false;
        }
        var clicked = hover and u.released and u.active == id;
        if (u.focus == id and u.ring) {
            u.c.border(r.inset(-3, -3), @splat(11), 2, u.theme.ring);
            if (u.is("insertNewline:") or u.is("space")) clicked = true;
        }
        return .{ .hover = hover, .held = hover and u.active == id, .clicked = clicked, .id = id };
    }

    pub fn tooltip(u: *Ui, b: Button, r: Rect, text: []const u8) void {
        if (!b.hover) return;
        u.tip_seen = true;
        if (u.tip_id != b.id) {
            u.tip_id = b.id;
            u.tip_since = u.now;
        }
        u.tip = text;
        u.tip_box = r;
    }

    fn drawTip(u: *Ui) void {
        const s: Style = .{ .size = 13, .weight = 600 };
        const w = u.t.width(s, u.tip) + 18;
        const x = std.math.clamp(u.tip_box.x + (u.tip_box.w - w) / 2, 6, @max(6, u.w - w - 6));
        const low = u.tip_box.bottom() + 6;
        const y = if (low + 28 > u.h) u.tip_box.y - 34 else low;
        const r: Rect = .{ .x = x, .y = y, .w = w, .h = 28 };
        u.c.shadow(r, 7, 14, 4, Color.hex(0).fade(0.4));
        u.c.round(r, 7, u.theme.tip);
        u.c.border(r, @splat(7), 1, u.theme.line);
        _ = u.t.draw(&u.c, s, u.tip, x + 9, y, 28, u.theme.text);
    }

    /// Draws text on one line, shortened with an ellipsis if it does not fit.
    pub fn label(u: *Ui, s: Style, text: []const u8, x: f32, y: f32, line_height: f32, max: f32, color: Color) f32 {
        if (u.record and u.c.clipRect().overlap(.{ .x = x, .y = y, .w = 1, .h = line_height }).h > 0) {
            u.words.appendSlice(gpa, text) catch {};
            u.words.append(gpa, '\n') catch {};
        }
        if (u.t.width(s, text) <= max + 0.5) return u.t.draw(&u.c, s, text, x, y, line_height, color);
        const dots = "…";
        const room = max - u.t.width(s, dots);
        var fit: usize = 0;
        while (fit < text.len) {
            const next = fit + (std.unicode.utf8ByteSequenceLength(text[fit]) catch 1);
            if (next > text.len or u.t.width(s, text[0..next]) > room) break;
            fit = next;
        }
        const w = u.t.draw(&u.c, s, std.mem.trimEnd(u8, text[0..fit], " "), x, y, line_height, color);
        return w + u.t.draw(&u.c, s, dots, x + w, y, line_height, color);
    }

    /// Splits text into lines no wider than `width`.
    pub fn wrap(u: *Ui, s: Style, text: []const u8, width: f32, out: *std.ArrayList(Line)) void {
        out.clearRetainingCapacity();
        var start: usize = 0;
        while (true) {
            const stop = std.mem.indexOfScalarPos(u8, text, start, '\n') orelse text.len;
            var line = start;
            var at = start;
            var used: f32 = 0;
            while (at < stop) {
                var word = at;
                while (word < stop and text[word] != ' ') word += 1;
                const bare = word;
                while (word < stop and text[word] == ' ') word += 1;
                const w = u.t.width(s, text[at..bare]);
                if (used + w > width and at > line) {
                    out.append(gpa, .{ .start = line, .end = at }) catch {};
                    line = at;
                    used = 0;
                }
                if (w > width) { // break inside a word that no line can hold
                    var i = at;
                    while (i < bare) {
                        const n = i + (std.unicode.utf8ByteSequenceLength(text[i]) catch 1);
                        if (i > line and u.t.width(s, text[line..@min(n, bare)]) > width) {
                            out.append(gpa, .{ .start = line, .end = i }) catch {};
                            line = i;
                        }
                        i = n;
                    }
                    used = u.t.width(s, text[line..word]);
                } else used += u.t.width(s, text[at..word]);
                at = word;
            }
            out.append(gpa, .{ .start = line, .end = stop }) catch {};
            if (stop == text.len) return;
            start = stop + 1;
        }
    }

    /// Draws wrapped text and returns its height.
    pub fn paragraph(u: *Ui, s: Style, text: []const u8, x: f32, y: f32, line_height: f32, width: f32, color: Color) f32 {
        var lines: std.ArrayList(Line) = .empty;
        defer lines.deinit(gpa);
        u.wrap(s, text, width, &lines);
        for (lines.items, 0..) |l, i|
            _ = u.label(s, std.mem.trimEnd(u8, text[l.start..l.end], " "), x, y + line_height * @as(f32, @floatFromInt(i)), line_height, 1e6, color);
        return line_height * @as(f32, @floatFromInt(lines.items.len));
    }

    // ---------------------------------------------------------- scrolling

    /// Clips to `r` and returns how far its content has moved up. Match with `endScroll`.
    pub fn scroll(u: *Ui, id: u64, r: Rect, content: f32) f32 {
        const most = @max(0, content - r.h);
        const got = u.scrolls.getOrPutValue(gpa, id, 0) catch unreachable;
        const at = got.value_ptr;
        if (u.over(r) and u.wheel != 0) {
            at.* -= u.wheel;
            u.wheel = 0;
        }
        const bar = hash(.{ id, "bar" });
        if (most > 0) {
            const track: Rect = .{ .x = r.right() - 9, .y = r.y + u.bar_inset, .w = 9, .h = r.h - 2 * u.bar_inset };
            const size = @max(28, track.h * r.h / content);
            if (u.over(track) and u.pressed) u.active = bar;
            if (u.active == bar and u.down) at.* = (u.my - track.y - size / 2) / (track.h - size) * most;
        }
        at.* = std.math.clamp(at.*, 0, most);
        u.c.pushClip(r);
        return @round(at.* * u.c.scale) / u.c.scale;
    }
    pub fn endScroll(u: *Ui, id: u64, r: Rect, content: f32) void {
        u.c.popClip();
        if (content <= r.h) return;
        const room = r.h - 2 * u.bar_inset;
        const size = @max(28, room * r.h / content);
        const y = r.y + u.bar_inset + (u.scrolls.get(id) orelse 0) / (content - r.h) * (room - size);
        const held = u.active == hash(.{ id, "bar" });
        u.c.round(.{ .x = r.right() - 7, .y = y, .w = 5, .h = size }, 2.5, if (held) u.theme.muted else u.theme.line);
    }

    // ---------------------------------------------------------- text fields

    pub fn edit(u: *Ui, id: u64) *Edit {
        if (u.edits.get(id)) |e| return e;
        const e = gpa.create(Edit) catch unreachable;
        e.* = .{};
        u.edits.put(gpa, id, e) catch unreachable;
        return e;
    }

    pub fn setFocus(u: *Ui, id: u64, buf: *const Buffer) void {
        u.focus = id;
        u.focus_new = true;
        u.ring = false;
        u.caret_since = u.now;
        const e = u.edit(id);
        e.caret = buf.items.len;
        e.anchor = e.caret;
        e.follow = true;
    }

    /// How tall a field's text is at this width.
    pub fn fieldHeight(u: *Ui, id: u64, buf: *const Buffer, width: f32, o: FieldOptions) f32 {
        const e = u.edit(id);
        u.wrap(o.style, buf.items, if (o.multiline) width else 1e9, &e.lines);
        return o.line_height * @as(f32, @floatFromInt(e.lines.items.len));
    }

    pub const FieldResult = struct { changed: bool, submit: bool, focused: bool };

    /// The editable text itself; the app draws whatever box goes around it. `hit` is the
    /// area that reacts to the mouse.
    pub fn field(u: *Ui, id: u64, name: []const u8, r: Rect, hit: Rect, buf: *Buffer, o: FieldOptions) FieldResult {
        u.note(name, hit);
        u.tabs.append(gpa, id) catch {};
        const fresh = !u.edits.contains(id);
        const e = u.edit(id);
        e.style = o.style;
        e.multiline = o.multiline;
        e.max = o.max;
        if (o.autofocus and u.focus == 0) {
            u.focus = id;
            u.ring = false;
            u.caret_since = u.now;
            if (fresh) u.setFocus(id, buf);
        }
        e.caret = @min(e.caret, buf.items.len);
        e.anchor = @min(e.anchor, buf.items.len);
        const height = u.fieldHeight(id, buf, r.w, o);
        const lh = o.line_height;

        const hover = u.over(hit);
        if (hover) u.cursor = .text;
        if (hover and u.pressed) {
            u.active = id;
            u.focus = id;
            u.ring = false;
            e.typing = false;
        }
        if (u.active == id and u.down) {
            const at = u.placeAt(e, buf.items, u.mx - r.x + (if (o.multiline) 0 else e.scroll), u.my - r.y + (if (o.multiline) e.scroll else 0), lh);
            if (at != e.caret or u.pressed) u.caret_since = u.now;
            e.caret = at;
            if (u.pressed) {
                if (!u.shift) e.anchor = at;
                if (u.clicks == 2) {
                    e.anchor = wordEdge(buf.items, at, false);
                    e.caret = wordEdge(buf.items, at, true);
                } else if (u.clicks > 2) {
                    e.anchor = 0;
                    e.caret = buf.items.len;
                }
            } else if (u.clicks > 1) e.caret = @max(e.caret, e.anchor);
            e.goal = null;
        }
        const focused = u.focus == id;

        // Keep the caret in sight.
        const row = u.lineOf(e, e.caret);
        const line = e.lines.items[row];
        const cx = u.t.width(o.style, buf.items[line.start..e.caret]);
        const cy = @as(f32, @floatFromInt(row)) * lh;
        if (o.multiline) {
            if (hover and u.wheel != 0 and height > r.h) {
                e.scroll -= u.wheel;
                u.wheel = 0;
            }
            if (e.follow) e.scroll = std.math.clamp(e.scroll, cy + lh - r.h, @max(0, cy));
            e.scroll = std.math.clamp(e.scroll, 0, @max(0, height - r.h));
        } else {
            e.scroll = std.math.clamp(e.scroll, cx + 2 - r.w, @max(0, cx));
            e.scroll = @max(0, e.scroll);
        }
        e.follow = false;
        const ox = r.x - (if (o.multiline) 0 else e.scroll);
        const oy = r.y - (if (o.multiline) e.scroll else 0);

        u.c.pushClip(.{ .x = r.x - 1, .y = r.y, .w = r.w + 2, .h = r.h });
        defer u.c.popClip();
        if (buf.items.len == 0) _ = u.label(o.style, o.placeholder, r.x, r.y, lh, r.w, u.theme.muted);
        const sel = e.sel();
        for (e.lines.items, 0..) |l, i| {
            const y = oy + @as(f32, @floatFromInt(i)) * lh;
            if (y + lh < r.y or y > r.bottom()) continue;
            if (focused and sel.end > sel.start and sel.start <= l.end and sel.end >= l.start) {
                const a = @max(sel.start, l.start);
                const b = @min(sel.end, l.end);
                const x0 = u.t.width(o.style, buf.items[l.start..a]);
                const x1 = u.t.width(o.style, buf.items[l.start..b]) + @as(f32, if (sel.end > l.end) 5 else 0);
                u.c.rect(.{ .x = ox + x0, .y = y, .w = x1 - x0, .h = lh }, u.theme.accent.fade(0.45));
            }
            _ = u.label(o.style, buf.items[l.start..l.end], ox, y, lh, 1e6, u.theme.text);
            if (e.mark.end > e.mark.start and e.mark.start < l.end and e.mark.end > l.start) {
                const x0 = u.t.width(o.style, buf.items[l.start..@max(l.start, e.mark.start)]);
                const x1 = u.t.width(o.style, buf.items[l.start..@min(l.end, e.mark.end)]);
                u.c.rect(.{ .x = ox + x0, .y = y + lh - 2, .w = x1 - x0, .h = 1 }, u.theme.text);
            }
        }
        if (focused) {
            u.input = buf;
            u.caret_box = .{ .x = ox + cx, .y = oy + cy, .w = 1.5, .h = lh };
            // Blinks at first, then rests, so an idle window does no work.
            const age = u.now - u.caret_since;
            if (sel.start == sel.end and (age > blink_for or @mod(age, 1060) < 530))
                u.c.rect(.{ .x = ox + cx, .y = oy + cy + 2, .w = 1.5, .h = lh - 4 }, u.theme.text);
        }
        defer {
            e.changed = false;
            e.submit = false;
        }
        return .{ .changed = e.changed, .submit = e.submit, .focused = focused };
    }
    pub const blink_for = 12_000;

    fn lineOf(_: *Ui, e: *const Edit, at: usize) usize {
        var row: usize = 0;
        for (e.lines.items, 0..) |l, i| if (l.start <= at) {
            row = i;
        };
        return row;
    }
    fn placeInLine(u: *Ui, e: *const Edit, text: []const u8, l: Line, x: f32) usize {
        var i = l.start;
        var before: f32 = 0;
        // The end of a wrapped line belongs to the next one.
        const end_ = if (l.end < text.len and text[l.end] != '\n' and l.end > l.start) texts.boundary(text, l.end, false) else l.end;
        while (i < end_) {
            const n = texts.boundary(text, i, true);
            const w = u.t.width(e.style, text[l.start..n]);
            if (x < (before + w) / 2) return i;
            before = w;
            i = n;
        }
        return end_;
    }
    fn placeAt(u: *Ui, e: *const Edit, text: []const u8, x: f32, y: f32, lh: f32) usize {
        const row: usize = @intFromFloat(std.math.clamp(@floor(y / lh), 0, @as(f32, @floatFromInt(e.lines.items.len - 1))));
        return u.placeInLine(e, text, e.lines.items[row], x);
    }

    fn isWord(b: u8) bool {
        return std.ascii.isAlphanumeric(b) or b == '_' or b >= 0x80;
    }
    pub fn wordEdge(text: []const u8, from: usize, forward: bool) usize {
        var i = from;
        if (forward) {
            while (i < text.len and isWord(text[i])) i += 1;
        } else while (i > 0 and isWord(text[i - 1])) i -= 1;
        return i;
    }
    fn wordMove(text: []const u8, from: usize, forward: bool) usize {
        var i = from;
        if (forward) {
            while (i < text.len and !isWord(text[i])) i += 1;
        } else while (i > 0 and !isWord(text[i - 1])) i -= 1;
        return wordEdge(text, i, forward);
    }

    fn remember(e: *Edit, buf: *const Buffer) void {
        e.undo.append(gpa, .{ .text = gpa.dupe(u8, buf.items) catch return, .caret = e.caret }) catch return;
        if (e.undo.items.len > 100) gpa.free(e.undo.orderedRemove(0).text);
        for (e.redo.items) |s| gpa.free(s.text);
        e.redo.clearRetainingCapacity();
    }
    fn restore(e: *Edit, buf: *Buffer, from: *std.ArrayList(Snapshot), to: *std.ArrayList(Snapshot)) void {
        const s = from.pop() orelse return;
        defer gpa.free(s.text);
        to.append(gpa, .{ .text = gpa.dupe(u8, buf.items) catch return, .caret = e.caret }) catch return;
        buf.clearRetainingCapacity();
        buf.appendSlice(gpa, s.text) catch {};
        e.caret = @min(s.caret, buf.items.len);
        e.anchor = e.caret;
        e.typing = false;
        e.changed = true;
    }

    /// Replaces the selection, the text being composed, or `range`.
    pub fn insert(u: *Ui, text: []const u8, range: ?Line, composing: bool) void {
        const buf = u.input orelse return;
        const e = u.edit(u.focus);
        const marked = e.mark.end > e.mark.start;
        const cut = range orelse if (marked) e.mark else e.sel();
        if (!marked and (!e.typing or cut.end > cut.start or std.mem.startsWith(u8, text, " "))) remember(e, buf);
        e.typing = true;
        var clean: std.ArrayList(u8) = .empty;
        defer clean.deinit(gpa);
        for (text) |b| {
            if (b == '\r' or (b < ' ' and b != '\n' and b != '\t')) continue;
            clean.append(gpa, if (b == '\n' and !e.multiline) ' ' else b) catch return;
        }
        var n = clean.items.len;
        const room = e.max -| (buf.items.len - (cut.end - cut.start));
        if (n > room) {
            n = room;
            while (n > 0 and clean.items[n] & 0xC0 == 0x80) n -= 1;
        }
        buf.replaceRange(gpa, cut.start, cut.end - cut.start, clean.items[0..n]) catch return;
        e.caret = cut.start + n;
        e.anchor = e.caret;
        e.mark = if (composing and n > 0) .{ .start = cut.start, .end = cut.start + n } else .{ .start = 0, .end = 0 };
        u.touched(e);
        e.changed = true;
    }
    fn touched(u: *Ui, e: *Edit) void {
        e.follow = true;
        e.goal = null;
        u.caret_since = u.now;
    }
    pub fn commitMark(u: *Ui) void {
        if (u.input != null) u.edit(u.focus).mark = .{ .start = 0, .end = 0 };
    }

    /// Carries out an editing command from the keyboard or a menu. Returns false if it means
    /// nothing to a text field.
    pub fn act(u: *Ui, name: []const u8) bool {
        const buf = u.input orelse return false;
        const e = u.edit(u.focus);
        const text = buf.items;
        const eq = std.mem.eql;
        const row = u.lineOf(e, e.caret);
        if (row >= e.lines.items.len) return false;
        const line = e.lines.items[row];

        if (eq(u8, name, "insertNewline:") or eq(u8, name, "insertLineBreak:") or eq(u8, name, "insertNewlineIgnoringFieldEditor:")) {
            if (e.multiline and (u.shift or name.len != "insertNewline:".len)) u.insert("\n", null, false) else e.submit = true;
            return true;
        }
        if (eq(u8, name, "selectAll:")) {
            e.anchor = 0;
            e.caret = text.len;
            return true;
        }
        if (eq(u8, name, "copy:") or eq(u8, name, "cut:")) {
            const s = e.sel();
            // Then something else may be selected.
            if (s.end == s.start and name.len == "copy:".len) return false;
            if (s.end > s.start) u.copy(text[s.start..s.end]);
            if (eq(u8, name, "cut:") and s.end > s.start) u.insert("", null, false);
            return true;
        }
        if (eq(u8, name, "undo:")) {
            restore(e, buf, &e.undo, &e.redo);
            u.touched(e);
            return true;
        }
        if (eq(u8, name, "redo:")) {
            restore(e, buf, &e.redo, &e.undo);
            u.touched(e);
            return true;
        }

        const select = std.mem.endsWith(u8, name, "AndModifySelection:");
        const base = if (select) name[0 .. name.len - "AndModifySelection:".len] else std.mem.trimEnd(u8, name, ":");
        const sel = e.sel();
        const goal = e.goal orelse u.t.width(e.style, text[line.start..e.caret]);
        const Move = enum { moveLeft, moveBackward, moveRight, moveForward, moveUp, moveDown, moveWordLeft, moveWordBackward, moveWordRight, moveWordForward, moveToLeftEndOfLine, moveToBeginningOfLine, moveToRightEndOfLine, moveToEndOfLine, moveToBeginningOfParagraph, moveToEndOfParagraph, moveToBeginningOfDocument, moveToEndOfDocument, scrollToBeginningOfDocument, scrollToEndOfDocument, deleteBackward, deleteForward, deleteWordBackward, deleteWordForward, deleteToBeginningOfLine, deleteToEndOfLine, deleteToEndOfParagraph };
        const move = std.meta.stringToEnum(Move, base) orelse return false;
        const has = sel.end > sel.start;
        const to = switch (move) {
            .moveLeft, .moveBackward => if (has and !select) sel.start else texts.boundary(text, e.caret, false),
            .moveRight, .moveForward => if (has and !select) sel.end else texts.boundary(text, e.caret, true),
            .moveUp => if (row == 0) 0 else u.placeInLine(e, text, e.lines.items[row - 1], goal),
            .moveDown => if (row + 1 == e.lines.items.len) text.len else u.placeInLine(e, text, e.lines.items[row + 1], goal),
            .moveWordLeft, .moveWordBackward, .deleteWordBackward => wordMove(text, e.caret, false),
            .moveWordRight, .moveWordForward, .deleteWordForward => wordMove(text, e.caret, true),
            .moveToLeftEndOfLine, .moveToBeginningOfLine, .moveToBeginningOfParagraph, .deleteToBeginningOfLine => line.start,
            .moveToRightEndOfLine, .moveToEndOfLine, .moveToEndOfParagraph, .deleteToEndOfLine, .deleteToEndOfParagraph => line.end,
            .moveToBeginningOfDocument, .scrollToBeginningOfDocument => 0,
            .moveToEndOfDocument, .scrollToEndOfDocument => text.len,
            .deleteBackward => texts.boundary(text, e.caret, false),
            .deleteForward => texts.boundary(text, e.caret, true),
        };
        if (std.mem.startsWith(u8, base, "delete")) {
            u.insert("", if (has) sel else .{ .start = @min(to, e.caret), .end = @max(to, e.caret) }, false);
            return true;
        }
        e.caret = to;
        if (!select) e.anchor = to;
        e.typing = false;
        u.touched(e);
        if (move == .moveUp or move == .moveDown) e.goal = goal;
        return true;
    }
};
