//! Text through CoreText: shaping, every script, emoji and fallback fonts come from the
//! system. Glyph pictures are kept and drawn by our own canvas.
const std = @import("std");
const objc = @import("objc.zig");
const canvas = @import("canvas.zig");
const gpa = std.heap.c_allocator;
const id = objc.id;
const msg = objc.msg;

const CGPoint = extern struct { x: f64, y: f64 };
const CGRect = extern struct { x: f64, y: f64, w: f64, h: f64 };
const CFRange = extern struct { at: isize, len: isize };
extern "c" fn CFRelease(v: id) void;
extern "c" fn CFRetain(v: id) id;
extern "c" fn CFArrayGetCount(a: id) isize;
extern "c" fn CFArrayGetValueAtIndex(a: id, i: isize) id;
extern "c" fn CFDictionaryGetValue(d: id, k: id) id;
extern "c" fn CGColorSpaceCreateWithName(name: id) id;
extern "c" const kCGColorSpaceSRGB: id;
extern "c" fn CGBitmapContextCreate(data: ?*anyopaque, w: usize, h: usize, bits: usize, stride: usize, space: id, info: u32) id;
extern "c" fn CGContextRelease(ctx: id) void;
extern "c" fn CGContextScaleCTM(ctx: id, x: f64, y: f64) void;
extern "c" fn CGContextTranslateCTM(ctx: id, x: f64, y: f64) void;
extern "c" fn CGContextSetShouldSmoothFonts(ctx: id, on: bool) void;
extern "c" fn CGContextSetShouldSubpixelQuantizeFonts(ctx: id, on: bool) void;
extern "c" fn CTFontManagerCreateFontDescriptorFromData(data: id) id;
extern "c" fn CTFontDescriptorCreateCopyWithVariation(d: id, axis: id, value: f64) id;
extern "c" fn CTFontDescriptorCreateCopyWithAttributes(d: id, attrs: id) id;
extern "c" fn CTFontCreateWithFontDescriptor(d: id, size: f64, m: ?*anyopaque) id;
extern "c" fn CTFontCreateUIFontForLanguage(kind: u32, size: f64, lang: id) id;
extern "c" fn CTFontGetAscent(f: id) f64;
extern "c" fn CTFontGetDescent(f: id) f64;
extern "c" fn CTFontGetSymbolicTraits(f: id) u32;
extern "c" fn CTFontGetBoundingRectsForGlyphs(f: id, orientation: u32, glyphs: [*]const u16, rects: ?[*]CGRect, n: isize) CGRect;
extern "c" fn CTFontDrawGlyphs(f: id, glyphs: [*]const u16, at: [*]const CGPoint, n: usize, ctx: id) void;
extern "c" fn CTLineCreateWithAttributedString(s: id) id;
extern "c" fn CTLineGetGlyphRuns(l: id) id;
extern "c" fn CTLineGetTypographicBounds(l: id, a: ?*f64, d: ?*f64, lead: ?*f64) f64;
extern "c" fn CTRunGetGlyphCount(r: id) isize;
extern "c" fn CTRunGetGlyphs(r: id, range: CFRange, out: [*]u16) void;
extern "c" fn CTRunGetPositions(r: id, range: CFRange, out: [*]CGPoint) void;
extern "c" fn CTRunGetAttributes(r: id) id;
extern "c" const kCTFontAttributeName: id;
extern "c" const kCTFontCascadeListAttribute: id;

pub const Family = enum(u8) { body, display, mono };
pub const Style = struct {
    family: Family = .body,
    size: f32 = 15,
    weight: u16 = 400,
    italic: bool = false,
};

const Font = struct { ref: id, ascent: f32, descent: f32 };
const Glyph = struct { font: u32, glyph: u16, x: f32, y: f32 };
/// One line of shaped text.
pub const Shaped = struct { glyphs: []Glyph, width: f32, used: u32 };

const Picture = struct {
    x: i32,
    y: i32,
    w: u32,
    h: u32,
    cover: []u8 = &.{},
    pixels: []u32 = &.{},
};

const files = .{
    .body = .{ @embedFile("fonts/hanken-grotesk-latin-wght-normal.woff2"), @embedFile("fonts/hanken-grotesk-latin-ext-wght-normal.woff2") },
    .display = .{ @embedFile("fonts/bricolage-grotesque-latin-wght-normal.woff2"), @embedFile("fonts/bricolage-grotesque-latin-ext-wght-normal.woff2") },
};

pub const Text = struct {
    descriptors: [2][2]id = undefined,
    fonts: std.AutoHashMapUnmanaged(u64, Font) = .empty,
    /// Fonts the system picked for characters ours do not have, plus our own.
    used: std.ArrayList(id) = .empty,
    lines: std.StringHashMapUnmanaged(Shaped) = .empty,
    pictures: std.AutoHashMapUnmanaged(u64, Picture) = .empty,
    picture_bytes: usize = 0,
    frame: u32 = 0,
    scale: f32 = 2,
    space: id = null,

    pub fn init() !Text {
        var t: Text = .{ .space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB) };
        inline for (.{ files.body, files.display }, 0..) |pair, i| inline for (pair, 0..) |bytes, j| {
            const data = msg(id, objc.class("NSData"), "dataWithBytesNoCopy:length:freeWhenDone:", .{ @as([*]const u8, bytes.ptr), @as(usize, bytes.len), false });
            t.descriptors[i][j] = CTFontManagerCreateFontDescriptorFromData(data) orelse return error.BadFont;
        };
        return t;
    }

    fn font(t: *Text, s: Style) Font {
        const key = @as(u64, @intFromEnum(s.family)) << 48 | @as(u64, s.weight) << 32 | @as(u32, @bitCast(s.size));
        const got = t.fonts.getOrPut(gpa, key) catch unreachable;
        if (!got.found_existing) {
            const ref = switch (s.family) {
                .mono => CTFontCreateUIFontForLanguage(1, s.size, null),
                else => blk: {
                    const axis = msg(id, objc.class("NSNumber"), "numberWithUnsignedInt:", .{@as(c_uint, 0x77676874)}); // wght
                    const pair = t.descriptors[@intFromEnum(s.family)];
                    const wide = CTFontDescriptorCreateCopyWithVariation(pair[1], axis, @floatFromInt(s.weight));
                    defer CFRelease(wide);
                    const list = msg(id, objc.class("NSArray"), "arrayWithObject:", .{wide});
                    const attrs = msg(id, objc.class("NSDictionary"), "dictionaryWithObject:forKey:", .{ list, kCTFontCascadeListAttribute });
                    const main = CTFontDescriptorCreateCopyWithVariation(pair[0], axis, @floatFromInt(s.weight));
                    defer CFRelease(main);
                    const both = CTFontDescriptorCreateCopyWithAttributes(main, attrs);
                    defer CFRelease(both);
                    break :blk CTFontCreateWithFontDescriptor(both, s.size, null);
                },
            };
            got.value_ptr.* = .{ .ref = ref, .ascent = @floatCast(CTFontGetAscent(ref)), .descent = @floatCast(CTFontGetDescent(ref)) };
        }
        return got.value_ptr.*;
    }

    fn fontIndex(t: *Text, ref: id) u32 {
        for (t.used.items, 0..) |f, i| if (f == ref or msg(bool, f, "isEqual:", .{ref})) return @intCast(i);
        t.used.append(gpa, CFRetain(ref)) catch unreachable;
        return @intCast(t.used.items.len - 1);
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
        const pool = objc.objc_autoreleasePoolPush();
        defer objc.objc_autoreleasePoolPop(pool);
        const out = t.shapeNew(s, text);
        t.lines.put(gpa, gpa.dupe(u8, key) catch unreachable, out) catch unreachable;
        return out;
    }

    fn shapeNew(t: *Text, s: Style, text: []const u8) Shaped {
        const string = objc.str(text);
        if (string == null or text.len == 0) return .{ .glyphs = &.{}, .width = 0, .used = t.frame };
        const attrs = msg(id, objc.class("NSDictionary"), "dictionaryWithObject:forKey:", .{ t.font(s).ref, kCTFontAttributeName });
        const rich = msg(id, msg(id, objc.class("NSAttributedString"), "alloc", .{}), "initWithString:attributes:", .{ string, attrs });
        defer CFRelease(rich);
        const line = CTLineCreateWithAttributedString(rich);
        defer CFRelease(line);
        var out: std.ArrayList(Glyph) = .empty;
        const runs = CTLineGetGlyphRuns(line);
        for (0..@intCast(CFArrayGetCount(runs))) |i| {
            const run = CFArrayGetValueAtIndex(runs, @intCast(i));
            const n: usize = @intCast(CTRunGetGlyphCount(run));
            const glyphs = gpa.alloc(u16, n) catch unreachable;
            defer gpa.free(glyphs);
            const at = gpa.alloc(CGPoint, n) catch unreachable;
            defer gpa.free(at);
            CTRunGetGlyphs(run, .{ .at = 0, .len = 0 }, glyphs.ptr);
            CTRunGetPositions(run, .{ .at = 0, .len = 0 }, at.ptr);
            const f = t.fontIndex(CFDictionaryGetValue(CTRunGetAttributes(run), kCTFontAttributeName));
            for (glyphs, at) |g, p| out.append(gpa, .{ .font = f, .glyph = g, .x = @floatCast(p.x), .y = @floatCast(p.y) }) catch unreachable;
        }
        return .{ .glyphs = out.toOwnedSlice(gpa) catch unreachable, .width = @floatCast(CTLineGetTypographicBounds(line, null, null, null)), .used = t.frame };
    }

    pub fn width(t: *Text, s: Style, text: []const u8) f32 {
        return t.shape(s, text).width;
    }

    /// Draws a line whose box starts at (x, y) and is `line_height` tall. Returns its width.
    pub fn draw(t: *Text, c: *canvas.Canvas, s: Style, text: []const u8, x: f32, y: f32, line_height: f32, color: canvas.Color) f32 {
        const line = t.shape(s, text);
        const f = t.font(s);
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
        if (!got.found_existing) got.value_ptr.* = t.paint(t.used.items[f], glyph, part, italic);
        return if (got.value_ptr.w == 0) null else got.value_ptr.*;
    }

    const Matrix = extern struct { a: f64, b: f64, c: f64, d: f64, x: f64, y: f64 };
    extern "c" fn CGContextConcatCTM(ctx: id, m: Matrix) void;

    fn paint(t: *Text, ref: id, glyph: u16, part: u32, italic: bool) Picture {
        const s: f64 = t.scale;
        const b = CTFontGetBoundingRectsForGlyphs(ref, 0, &.{glyph}, null, 1);
        if (b.w <= 0 or b.h <= 0) return .{ .x = 0, .y = 0, .w = 0, .h = 0 };
        const lean: f64 = if (italic) 0.2 else 0;
        const x0 = @floor((b.x + @min(0, b.y * lean)) * s) - 2;
        const x1 = @ceil((b.x + b.w + (b.y + b.h) * lean) * s) + 3;
        const y0 = @floor(b.y * s) - 2;
        const y1 = @ceil((b.y + b.h) * s) + 2;
        const w: usize = @intFromFloat(x1 - x0);
        const h: usize = @intFromFloat(y1 - y0);
        const colorful = CTFontGetSymbolicTraits(ref) & (1 << 13) != 0;
        const bytes = gpa.alloc(u8, w * h * @as(usize, if (colorful) 4 else 1)) catch unreachable;
        @memset(bytes, 0);
        const ctx = if (colorful)
            CGBitmapContextCreate(bytes.ptr, w, h, 8, w * 4, t.space, 2 | 2 << 12)
        else
            CGBitmapContextCreate(bytes.ptr, w, h, 8, w, null, 7);
        CGContextSetShouldSmoothFonts(ctx, false);
        CGContextSetShouldSubpixelQuantizeFonts(ctx, false);
        CGContextTranslateCTM(ctx, -x0 + @as(f64, @floatFromInt(part)) / 4, -y0);
        CGContextScaleCTM(ctx, s, s);
        if (italic) CGContextConcatCTM(ctx, .{ .a = 1, .b = 0, .c = lean, .d = 1, .x = 0, .y = 0 });
        CTFontDrawGlyphs(ref, &.{glyph}, &.{.{ .x = 0, .y = 0 }}, 1, ctx);
        CGContextRelease(ctx);
        t.picture_bytes += bytes.len;
        var out: Picture = .{ .x = @intFromFloat(x0), .y = @intFromFloat(-y1), .w = @intCast(w), .h = @intCast(h) };
        if (!colorful) {
            out.cover = bytes;
            return out;
        }
        out.pixels = gpa.alloc(u32, w * h) catch unreachable;
        @memcpy(std.mem.sliceAsBytes(out.pixels), bytes);
        gpa.free(bytes);
        return out;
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

/// The next place a caret may stand after byte `i`, or before it. Never inside an emoji.
pub fn boundary(text: []const u8, i: usize, forward: bool) usize {
    if (forward and i >= text.len) return text.len;
    if (!forward and i == 0) return 0;
    const pool = objc.objc_autoreleasePoolPush();
    defer objc.objc_autoreleasePoolPop(pool);
    // One line is enough context, and keeps long texts quick.
    const from = if (std.mem.lastIndexOfScalar(u8, text[0 .. i - @intFromBool(!forward)], '\n')) |n| n + 1 else 0;
    if (!forward and from == i) return i - 1;
    const to = std.mem.indexOfScalarPos(u8, text, i, '\n') orelse text.len;
    if (forward and to == i) return i + 1;
    const part = text[from..to];
    const at = utf16(part[0 .. i - from]) - @intFromBool(!forward);
    const Range = extern struct { at: usize, len: usize };
    const r = msg(Range, objc.str(part), "rangeOfComposedCharacterSequenceAtIndex:", .{at});
    return from + bytesFor(part, if (forward) r.at + r.len else r.at);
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
