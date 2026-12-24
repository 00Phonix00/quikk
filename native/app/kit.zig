//! Colours and the small pieces every screen is made of.
const std = @import("std");
const husk = @import("husk");
const icons = @import("icons.zig");
const Person = @import("model.zig").Person;
pub const Ui = husk.ui.Ui;
pub const Rect = husk.ui.Rect;
pub const Color = husk.ui.Color;
pub const Style = husk.ui.Style;
pub const Buffer = husk.ui.Buffer;
pub const id = husk.ui.hash;
const hex = Color.hex;

pub const Colors = struct {
    rail: Color,
    side: Color,
    main: Color,
    raised: Color,
    line: Color,
    text: Color,
    muted: Color,
    accent: Color,
    ink: Color = hex(0xffffff),
    accent_text: Color,
    danger: Color,
    alert: Color = hex(0xd63b41),
    online: Color,
    idle: Color,
    busy: Color,
    offline: Color,
    scrim: Color,
    shadow: Color,
    code_word: Color,
    code_text: Color,
    code_number: Color,
    code_call: Color,
    code_key: Color,
};
pub const dark: Colors = .{
    .rail = hex(0x08080a),
    .side = hex(0x0d0d10),
    .main = hex(0x121215),
    .raised = hex(0x1b1b20),
    .line = hex(0x27272d),
    .text = hex(0xececef),
    .muted = hex(0x92929d),
    .accent = hex(0xe0186c),
    .accent_text = hex(0xff4d8d),
    .danger = hex(0xff7b80),
    .online = hex(0x2fd180),
    .idle = hex(0xf0b429),
    .busy = hex(0xd6555a),
    .offline = hex(0x5d5d67),
    .scrim = .{ .r = 0, .g = 0, .b = 0, .a = 168 },
    .shadow = .{ .r = 0, .g = 0, .b = 0, .a = 153 },
    .code_word = hex(0xff7ab2),
    .code_text = hex(0x8fdc8a),
    .code_number = hex(0xf5b86b),
    .code_call = hex(0x7cb7ff),
    .code_key = hex(0xc4a5ff),
};
pub const light: Colors = .{
    .rail = hex(0xe4e4e8),
    .side = hex(0xf0f0f3),
    .main = hex(0xfbfbfc),
    .raised = hex(0xffffff),
    .line = hex(0xd9d9df),
    .text = hex(0x17171a),
    .muted = hex(0x5f5f69),
    .accent = hex(0xd11463),
    .accent_text = hex(0xb80f57),
    .danger = hex(0xb4262c),
    .online = hex(0x2b8a5b),
    .idle = hex(0xa87614),
    .busy = hex(0xc23a40),
    .offline = hex(0x8b8b95),
    .scrim = .{ .r = 0, .g = 0, .b = 0, .a = 102 },
    .shadow = .{ .r = 0, .g = 0, .b = 0, .a = 41 },
    .code_word = hex(0xb80f57),
    .code_text = hex(0x1f7a3d),
    .code_number = hex(0x955600),
    .code_call = hex(0x1c5fc4),
    .code_key = hex(0x6d3fc0),
};
pub var c: Colors = dark;

pub fn hoverColor() Color {
    return c.text.fade(0.04);
}
pub fn activeColor() Color {
    return c.text.fade(0.09);
}

pub fn useTheme(u: *Ui, is_light: bool) void {
    c = if (is_light) light else dark;
    u.theme = .{ .text = c.text, .muted = c.muted, .line = c.line, .field = c.side, .accent = c.accent, .ring = c.accent_text, .tip = c.raised };
}

pub const body: Style = .{};
pub const strong: Style = .{ .weight = 700 };
pub const line_height = 21.75;
pub fn text(size: f32, weight: u16) Style {
    return .{ .size = size, .weight = weight };
}
pub fn display(size: f32, weight: u16) Style {
    return .{ .family = .display, .size = size, .weight = weight };
}

pub fn icon(u: *Ui, d: []const u8, x: f32, y: f32, size: f32, color: Color) void {
    u.c.svg(d, x, y, 24, size, .{ .stroke = 2 }, 0, color);
}

pub const IconOptions = struct { size: f32 = 18, off: bool = false, pressed: bool = false };
pub fn iconButton(u: *Ui, key: u64, name: []const u8, d: []const u8, r: Rect, o: IconOptions) bool {
    const b = u.button(key, name, r);
    if (b.hover or o.pressed) u.c.round(r, 8, hoverColor());
    const color = if (o.off) c.danger else if (b.hover or o.pressed) c.text else c.muted;
    icon(u, d, r.x + (r.w - o.size) / 2, r.y + (r.h - o.size) / 2, o.size, color);
    u.tooltip(b, r, name);
    return b.clicked;
}

pub const Kind = enum { plain, primary, danger };
pub const ButtonOptions = struct { kind: Kind = .plain, enabled: bool = true, size: f32 = 15, name: ?[]const u8 = null };
pub const button_height = 37.75;
pub fn buttonWidth(u: *Ui, label: []const u8) f32 {
    return @ceil(u.t.width(text(15, 650), label)) + 32;
}
pub fn button(u: *Ui, key: u64, label: []const u8, r: Rect, o: ButtonOptions) bool {
    const b: husk.ui.Button = if (o.enabled) u.button(key, o.name orelse label, r) else .{ .hover = false, .held = false, .clicked = false, .id = key };
    const dim: f32 = if (o.enabled) 1 else 0.5;
    const back = switch (o.kind) {
        .plain => if (b.hover) c.text.fade(0.2) else activeColor(),
        .primary => if (b.hover) c.accent.over(0.86, c.main) else c.accent,
        .danger => if (b.hover) c.alert.over(0.85, hex(0xffffff)) else c.alert,
    };
    u.c.round(r, 9, back.fade(dim));
    const s = text(o.size, 650);
    const w = u.t.width(s, label);
    _ = u.label(s, label, r.x + (r.w - w) / 2, r.y, r.h, r.w, (if (o.kind == .plain) c.text else c.ink).fade(dim));
    return b.clicked;
}

/// Right-aligned action under a form.
pub fn action(u: *Ui, key: u64, label: []const u8, x: f32, y: f32, w: f32, o: ButtonOptions) bool {
    const bw = buttonWidth(u, label);
    return button(u, key, label, .{ .x = x + w - bw, .y = y, .w = bw, .h = button_height }, o);
}

pub const input_height = 43.75;
pub fn input(u: *Ui, key: u64, name: []const u8, r: Rect, buf: *Buffer, o: husk.ui.FieldOptions) Ui.FieldResult {
    u.c.round(r, 9, c.side);
    u.c.border(r, @splat(9), 1, c.line);
    if (u.focus == key) u.c.border(r.inset(-4, -4), @splat(13), 2, c.accent_text);
    const pad = (r.h - o.line_height) / 2;
    return u.field(key, name, .{ .x = r.x + 13, .y = r.y + pad, .w = r.w - 26, .h = o.line_height }, r, buf, o);
}

pub fn radio(u: *Ui, key: u64, label: []const u8, x: f32, y: f32, on: bool, clicked: *bool) f32 {
    const w = 21 + u.t.width(body, label);
    const b = u.button(key, label, .{ .x = x, .y = y, .w = w, .h = line_height });
    const dot: Rect = .{ .x = x, .y = y + 4, .w = 14, .h = 14 };
    if (on) {
        u.c.round(dot, 7, c.accent);
        u.c.round(dot.inset(4.5, 4.5), 3, c.ink);
    } else u.c.border(dot, @splat(7), 1.5, if (b.hover) c.muted else c.offline);
    _ = u.label(body, label, x + 21, y, line_height, 1e4, c.text);
    clicked.* = b.clicked;
    return w;
}

/// Something between 0 and 1 to drag. Returns where it was dragged to.
pub fn slider(u: *Ui, key: u64, name: []const u8, r: Rect, value: f32) ?f32 {
    const b = u.button(key, name, r);
    const mid = r.y + r.h / 2;
    const knob = 7;
    const long = r.w - 2 * knob;
    var now = std.math.clamp(value, 0, 1);
    var out: ?f32 = null;
    if (u.active == key and (u.down or u.released)) out = std.math.clamp((u.mx - r.x - knob) / long, 0, 1);
    if (u.focus == key and u.ring) {
        if (u.is("moveLeft:")) out = @max(0, now - 0.05);
        if (u.is("moveRight:")) out = @min(1, now + 0.05);
    }
    if (out) |x| now = x;
    u.c.round(.{ .x = r.x, .y = mid - 2, .w = r.w, .h = 4 }, 2, activeColor());
    u.c.round(.{ .x = r.x, .y = mid - 2, .w = knob + long * now, .h = 4 }, 2, c.accent);
    u.c.round(.{ .x = r.x + long * now, .y = mid - knob, .w = 2 * knob, .h = 2 * knob }, knob, if (b.hover or u.active == key) c.text else c.accent_text);
    return out;
}

/// A round number, right-aligned to `right`. Returns its width.
pub fn count(u: *Ui, n: usize, right: f32, y: f32, around: ?Color) f32 {
    var b: [8]u8 = undefined;
    const label = if (n > 99) "99+" else std.fmt.bufPrint(&b, "{d}", .{n}) catch "";
    const s = text(12, 750);
    const tw = u.t.width(s, label);
    const w = @max(20, tw + 12);
    const r: Rect = .{ .x = right - w, .y = y, .w = w, .h = 20 };
    if (around) |x| u.c.round(r.inset(-3, -3), 13, x);
    u.c.round(r, 10, c.accent);
    _ = u.label(s, label, r.x + (w - tw) / 2, y, 20, w, c.ink);
    return w;
}

// ---------------------------------------------------------------- faces

const Tone = enum { light, mid, dark };
const Eyes = enum { dots, tall, happy, wink, asleep, shut };
const Mouth = enum { smile, grin, smirk, oh };

/// Picks a face from a key, so a person looks the same everywhere, every time.
fn faceFor(who: [32]u8) struct { Tone, Eyes, Mouth } {
    var h: u32 = 2166136261 ^ 39;
    for (std.fmt.bytesToHex(who, .lower)) |ch| h = (h ^ ch) *% 16777619;
    h = (h ^ (h >> 16)) *% 2246822507;
    h = (h ^ (h >> 13)) *% 3266489909;
    h ^= h >> 16;
    return .{ @fromBackingInt(@intCast(h % 3)), @fromBackingInt(@intCast((h >> 8) % 4)), @fromBackingInt(@intCast((h >> 16) % 4)) };
}

pub const AvatarOptions = struct {
    me: bool = false,
    /// Shows the status dot, ringed in this colour.
    under: ?Color = null,
    dim: bool = false,
    hover: bool = false,
    /// Tells two pictures of one person apart, so only the hovered one blinks.
    key: u64 = 0,
};
var blink_key: u64 = 0;
var blink_from: i64 = 0;

pub fn avatar(u: *Ui, p: Person, x: f32, y: f32, size: f32, o: AvatarOptions) void {
    if (p.picture) |shown| {
        const px = size * u.c.scale;
        const level: usize = if (px > 90) 0 else if (px > 45) 1 else 2;
        const s = @as(usize, 128) >> @intCast(level);
        u.c.picture(shown.levels[level], s, s, .{ .x = x, .y = y, .w = size, .h = size }, size * 0.32, if (o.dim) 130 else 255);
        return statusDot(u, p, x, y, size, o);
    }
    const face = faceFor(p.id);
    const tile, const ink = if (o.me) .{ c.accent, c.ink } else switch (face[0]) {
        .light => .{ hex(0xe6e6ea), hex(0x141417) },
        .mid => .{ hex(0x8b8b96), hex(0x101013) },
        .dark => .{ hex(0x3a3a43), hex(0xf4f4f6) },
    };
    const back = o.under orelse c.main;
    const fill = if (o.dim) tile.over(0.6, back) else tile;
    const pen = if (o.dim) ink.over(0.6, tile).over(0.6, back) else ink;
    u.c.round(.{ .x = x, .y = y, .w = size, .h = size }, size * 0.32, fill);
    var eyes = if (p.presence == .offline) Eyes.asleep else face[1];
    if (o.hover) {
        if (blink_key != o.key) {
            blink_key = o.key;
            blink_from = u.now;
        }
        const t = u.now - blink_from;
        if (t < 220) husk.redrawIn(40);
        if (t > 60 and t < 200) eyes = .shut;
    } else if (blink_key == o.key) blink_key = 0;
    const draw = struct {
        ui: *Ui,
        x: f32,
        y: f32,
        size: f32,
        pen: Color,
        fn line(d: @This(), path: []const u8) void {
            d.ui.c.svg(path, d.x, d.y, 40, d.size, .{ .stroke = 2.6 }, 0, d.pen);
        }
        fn shape(d: @This(), path: []const u8) void {
            d.ui.c.svg(path, d.x, d.y, 40, d.size, .fill, 0, d.pen);
        }
    }{ .ui = u, .x = x, .y = y, .size = size, .pen = pen };
    const left = "M10.9 17a2.6 2.6 0 1 0 5.2 0a2.6 2.6 0 1 0 -5.2 0z";
    switch (eyes) {
        .dots => draw.shape(left ++ "M23.9 17a2.6 2.6 0 1 0 5.2 0a2.6 2.6 0 1 0 -5.2 0z"),
        .tall => draw.shape("M11.7 16.5a2.3 4 0 1 0 4.6 0a2.3 4 0 1 0 -4.6 0zM23.7 16.5a2.3 4 0 1 0 4.6 0a2.3 4 0 1 0 -4.6 0z"),
        .happy => draw.line("M10 18.5q3.5-5 7 0M23 18.5q3.5-5 7 0"),
        .wink => {
            draw.shape(left);
            draw.line("M23 17.5h7");
        },
        .asleep => draw.line("M10 17q3.5 3.5 7 0M23 17q3.5 3.5 7 0"),
        .shut => draw.line("M11 17h5M24 17h5"),
    }
    switch (face[2]) {
        .smile => draw.line("M13 25.5q7 6.5 14 0"),
        .grin => draw.shape("M12.5 24h15a7.5 7.5 0 0 1-15 0z"),
        .smirk => draw.line("M15 27q6 2.5 11-2.5"),
        .oh => draw.shape("M17 27a3 3.4 0 1 0 6 0a3 3.4 0 1 0 -6 0z"),
    }
    statusDot(u, p, x, y, size, o);
}

fn statusDot(u: *Ui, p: Person, x: f32, y: f32, size: f32, o: AvatarOptions) void {
    if (o.under) |ring| {
        const d = @max(11, size * 0.32);
        const r: Rect = .{ .x = x + size + 3 - d, .y = y + size + 3 - d, .w = d, .h = d };
        const share: f32 = if (p.presence == .busy) 0.35 else 0.5;
        u.c.round(r, d * share, ring);
        const color = switch (p.presence) {
            .online => c.online,
            .idle => c.idle,
            .busy => c.busy,
            .offline => c.offline,
        };
        u.c.round(r.inset(2.5, 2.5), (d - 5) * share, color);
    }
}

pub fn logo(u: *Ui, x: f32, y: f32, size: f32, color: Color, cut: Color) void {
    u.c.svg("M9 3h21l-5 21H14l-7 6 1.4-6H2z", x, y, 32, size, .fill, 0, color);
    u.c.svg("M13 9l4 4.5-6 4.5M20 9l4 4.5-6 4.5", x, y, 32, size, .{ .stroke = 2.6 }, 0, cut);
}

/// The bar above the middle column. Returns where its buttons end on the right.
pub fn topBar(u: *Ui, r: Rect, d: []const u8, title: []const u8, note: []const u8, buttons: f32) void {
    u.c.rect(.{ .x = r.x, .y = r.y + 55, .w = r.w, .h = 1 }, c.line);
    icon(u, d, r.x + 18, r.y + 18, 20, c.muted);
    const w = u.label(display(17, 700), title, r.x + 48, r.y, 55, r.w - 60 - buttons, c.text);
    const room = r.w - 48 - w - 28 - buttons;
    if (note.len > 0 and room > 40) _ = u.label(text(14, 400), note, r.x + 48 + w + 18, r.y, 55, room, c.muted);
}

comptime {
    _ = icons;
}
