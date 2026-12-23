//! Text through CoreText: shaping, every script, emoji and fallback fonts come from the
//! system.
const std = @import("std");
const objc = @import("objc.zig");
const texts = @import("text.zig");
const Style = texts.Style;
const Glyph = texts.Glyph;
const Picture = texts.Picture;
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

const Font = struct { ref: id, ascent: f32, descent: f32 };

const files = .{
    .body = .{ @embedFile("fonts/hanken-grotesk-latin.ttf"), @embedFile("fonts/hanken-grotesk-latin-ext.ttf") },
    .display = .{ @embedFile("fonts/bricolage-grotesque-latin.ttf"), @embedFile("fonts/bricolage-grotesque-latin-ext.ttf") },
};

pub const Engine = struct {
    descriptors: [2][2]id = undefined,
    fonts: std.AutoHashMapUnmanaged(u64, Font) = .empty,
    /// Fonts the system picked for characters ours do not have, plus our own.
    used: std.ArrayList(id) = .empty,
    space: id = null,

    pub fn init() !Engine {
        var t: Engine = .{ .space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB) };
        inline for (.{ files.body, files.display }, 0..) |pair, i| inline for (pair, 0..) |bytes, j| {
            const data = msg(id, objc.class("NSData"), "dataWithBytesNoCopy:length:freeWhenDone:", .{ @as([*]const u8, bytes.ptr), @as(usize, bytes.len), false });
            t.descriptors[i][j] = CTFontManagerCreateFontDescriptorFromData(data) orelse return error.BadFont;
        };
        return t;
    }

    fn font(t: *Engine, s: Style) Font {
        const got = t.fonts.getOrPut(gpa, texts.keyOf(s)) catch unreachable;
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

    fn fontIndex(t: *Engine, ref: id) u32 {
        for (t.used.items, 0..) |f, i| if (f == ref or msg(bool, f, "isEqual:", .{ref})) return @intCast(i);
        t.used.append(gpa, CFRetain(ref)) catch unreachable;
        return @intCast(t.used.items.len - 1);
    }

    pub fn height(t: *Engine, s: Style) texts.Height {
        const f = t.font(s);
        return .{ .ascent = f.ascent, .descent = f.descent };
    }

    /// Adds the glyphs of a line and returns its width.
    pub fn shape(t: *Engine, s: Style, text: []const u8, out: *std.ArrayList(Glyph)) f32 {
        const pool = objc.objc_autoreleasePoolPush();
        defer objc.objc_autoreleasePoolPop(pool);
        const string = objc.str(text);
        if (string == null) return 0;
        const attrs = msg(id, objc.class("NSDictionary"), "dictionaryWithObject:forKey:", .{ t.font(s).ref, kCTFontAttributeName });
        const rich = msg(id, msg(id, objc.class("NSAttributedString"), "alloc", .{}), "initWithString:attributes:", .{ string, attrs });
        defer CFRelease(rich);
        const line = CTLineCreateWithAttributedString(rich);
        defer CFRelease(line);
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
        return @floatCast(CTLineGetTypographicBounds(line, null, null, null));
    }

    const Matrix = extern struct { a: f64, b: f64, c: f64, d: f64, x: f64, y: f64 };
    extern "c" fn CGContextConcatCTM(ctx: id, m: Matrix) void;

    pub fn paint(t: *Engine, f: u32, glyph: u16, part: u32, italic: bool, scale: f32) Picture {
        const ref = t.used.items[f];
        const s: f64 = scale;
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
    const at = texts.utf16(part[0 .. i - from]) - @intFromBool(!forward);
    const Range = extern struct { at: usize, len: usize };
    const r = msg(Range, objc.str(part), "rangeOfComposedCharacterSequenceAtIndex:", .{at});
    return from + texts.bytesFor(part, if (forward) r.at + r.len else r.at);
}
