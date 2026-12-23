//! Text: lines that were shaped once are kept, and so are the pictures of glyphs. On macOS
//! the system does the shaping. Elsewhere Quikk reads the fonts itself.
const std = @import("std");
const builtin = @import("builtin");
const options = @import("options");
const canvas = @import("canvas.zig");
const gpa = std.heap.c_allocator;
const system = if (builtin.os.tag == .macos and !options.portable) @import("text_mac.zig") else @import("text_own.zig");

/// The next place a caret may stand after byte `i`, or before it. Never inside an emoji.
pub const boundary = system.boundary;

pub const Family = enum(u8) { body, display, mono };
pub const Style = struct {
    family: Family = .body,
    size: f32 = 15,
    weight: u16 = 400,
    italic: bool = false,
};
pub const Height = struct { ascent: f32, descent: f32 };
pub const Glyph = struct { font: u32, glyph: u16, x: f32, y: f32 };
/// One line of shaped text.
pub const Shaped = struct { glyphs: []Glyph, width: f32, used: u32 };
/// Coverage, or colours that are already multiplied by it.
pub const Picture = struct {
    x: i32,
    y: i32,
    w: u32,
    h: u32,
    cover: []u8 = &.{},
    pixels: []u32 = &.{},
};

pub const Text = struct {
    engine: system.Engine,
    heights: std.AutoHashMapUnmanaged(u64, Height) = .empty,
    lines: std.StringHashMapUnmanaged(Shaped) = .empty,
    pictures: std.AutoHashMapUnmanaged(u64, Picture) = .empty,
    picture_bytes: usize = 0,
    frame: u32 = 0,
    scale: f32 = 2,

    pub fn init() !Text {
        return .{ .engine = try .init() };
    }

    fn height(t: *Text, s: Style) Height {
        const got = t.heights.getOrPut(gpa, keyOf(s)) catch unreachable;
        if (!got.found_existing) got.value_ptr.* = t.engine.height(s);
        return got.value_ptr.*;
    }

    /// Shapes one line. The result stays valid until the end of the next frame.
    pub fn shape(t: *Text, s: Style, text: []const u8) Shaped {
        var buf: [512]u8 = undefined;
        const head = std.mem.asBytes(&[_]u32{ @intFromEnum(s.family), s.weight, @bitCast(s.size) });
        var heap: ?[]u8 = null;
        defer if (heap) |h| gpa.free(h);
        const key = if (head.len + text.len <= buf.len) buf[0 .. head.len + text.len] else blk: {
            heap = gpa.alloc(u8, head.len + text.len) catch unreachable;
            break :blk heap.?;
        };
        @memcpy(key[0..head.len], head);
        @memcpy(key[head.len..], text);
        if (t.lines.getPtr(key)) |hit| {
            hit.used = t.frame;
            return hit.*;
        }
        var glyphs: std.ArrayList(Glyph) = .empty;
        const w = if (text.len > 0) t.engine.shape(s, text, &glyphs) else 0;
        const out: Shaped = .{ .glyphs = glyphs.toOwnedSlice(gpa) catch unreachable, .width = w, .used = t.frame };
        t.lines.put(gpa, gpa.dupe(u8, key) catch unreachable, out) catch unreachable;
        return out;
    }

    pub fn width(t: *Text, s: Style, text: []const u8) f32 {
        return t.shape(s, text).width;
    }

    /// Draws a line whose box starts at (x, y) and is `line_height` tall. Returns its width.
    pub fn draw(t: *Text, c: *canvas.Canvas, s: Style, text: []const u8, x: f32, y: f32, line_height: f32, color: canvas.Color) f32 {
        const line = t.shape(s, text);
        const f = t.height(s);
        const base = @round((y + (line_height - f.ascent - f.descent) / 2 + f.ascent) * c.scale);
        for (line.glyphs) |g| {
            const px = (x + g.x) * c.scale;
            const whole = @floor(px);
            const part: u32 = @intFromFloat((px - whole) * 4);
            const pic = t.picture(g.font, g.glyph, part, s.italic) orelse continue;
            const at_x = @as(i32, @intFromFloat(whole)) + pic.x;
            const at_y = @as(i32, @intFromFloat(base - g.y * c.scale)) + pic.y;
            if (pic.pixels.len > 0)
                c.image(pic.pixels, pic.w, pic.h, at_x, at_y, color.a)
            else
                c.mask(.{ .x = 0, .y = 0, .w = pic.w, .h = pic.h, .cover = pic.cover }, at_x, at_y, color);
        }
        return line.width;
    }

    fn picture(t: *Text, f: u32, glyph: u16, part: u32, italic: bool) ?Picture {
        const key = @as(u64, f) << 32 | @as(u64, glyph) << 8 | @as(u64, @intFromBool(italic)) << 4 | part;
        const got = t.pictures.getOrPut(gpa, key) catch return null;
        if (!got.found_existing) {
            const p = t.engine.paint(f, glyph, part, italic, t.scale);
            t.picture_bytes += p.cover.len + p.pixels.len * 4;
            got.value_ptr.* = p;
        }
        return if (got.value_ptr.w == 0) null else got.value_ptr.*;
    }

    /// Call once per picture. Forgets text that has not been on screen for a while.
    pub fn nextFrame(t: *Text, scale: f32) void {
        t.frame +%= 1;
        if (scale != t.scale or t.picture_bytes > 6 << 20) {
            var it = t.pictures.valueIterator();
            while (it.next()) |p| {
                gpa.free(p.cover);
                gpa.free(p.pixels);
            }
            t.pictures.clearRetainingCapacity();
            t.picture_bytes = 0;
            t.scale = scale;
        }
        if (t.frame % 64 != 0) return;
        var old: std.ArrayList([]const u8) = .empty;
        defer old.deinit(gpa);
        var it = t.lines.iterator();
        while (it.next()) |e| if (t.frame -% e.value_ptr.used > 128) old.append(gpa, e.key_ptr.*) catch return;
        for (old.items) |k| {
            const e = t.lines.fetchRemove(k).?;
            gpa.free(e.value.glyphs);
            gpa.free(e.key);
        }
    }
};

pub fn keyOf(s: Style) u64 {
    return @as(u64, @intFromEnum(s.family)) << 48 | @as(u64, s.weight) << 32 | @as(u32, @bitCast(s.size));
}

pub fn utf16(text: []const u8) usize {
    var n: usize = 0;
    for (text) |b| n += if (b & 0xC0 == 0x80) 0 else if (b >= 0xF0) @as(usize, 2) else 1;
    return n;
}

/// Bytes taken by the first `units` UTF-16 units.
pub fn bytesFor(text: []const u8, units: usize) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < text.len and n < units) {
        n += if (text[i] >= 0xF0) 2 else 1;
        i += std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
    }
    return @min(i, text.len);
}
