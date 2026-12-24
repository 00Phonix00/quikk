//! Fonts a Linux system already has: Fontconfig knows which one has a character, FreeType
//! draws it. Both are loaded when first needed, so Quikk also starts without them.
const std = @import("std");
const texts = @import("text.zig");
const gpa = std.heap.c_allocator;

const Long = c_long;
const Metrics = extern struct { width: Long, height: Long, x: Long, y: Long, advance: Long, rest: [3]Long };
const Bitmap = extern struct { rows: c_uint, width: c_uint, pitch: c_int, buffer: ?[*]const u8, grays: c_ushort, mode: u8, palette_mode: u8, palette: ?*anyopaque };
const Slot = extern struct { library: ?*anyopaque, face: ?*anyopaque, next: ?*anyopaque, index: c_uint, generic: [2]?*anyopaque, metrics: Metrics, wide: Long, high: Long, advance: [2]Long, format: c_uint, bitmap: Bitmap, left: c_int, top: c_int };
const Size = extern struct { height: c_short, width: c_short, size: Long, x_ppem: Long, y_ppem: Long };
const Ref = extern struct {
    count: Long,
    index: Long,
    flags: Long,
    style: Long,
    glyphs: Long,
    family_name: ?*anyopaque,
    style_name: ?*anyopaque,
    sizes: c_int,
    size_list: [*]const Size,
    maps: c_int,
    map_list: ?*anyopaque,
    generic: [2]?*anyopaque,
    box: [4]Long,
    em: c_ushort,
    ascender: c_short,
    descender: c_short,
    height: c_short,
    max_width: c_short,
    max_height: c_short,
    underline: c_short,
    underline_height: c_short,
    slot: *Slot,
};

const Library = struct {
    ft: ?*anyopaque,
    New: *const fn (?*anyopaque, [*:0]const u8, Long, *?*Ref) callconv(.c) c_int,
    Index: *const fn (*Ref, c_ulong) callconv(.c) c_uint,
    Load: *const fn (*Ref, c_uint, i32) callconv(.c) c_int,
    SetSize: *const fn (*Ref, Long, Long, c_uint, c_uint) callconv(.c) c_int,
    Select: *const fn (*Ref, c_int) callconv(.c) c_int,
    pattern: *const fn () callconv(.c) ?*anyopaque,
    chars: *const fn () callconv(.c) ?*anyopaque,
    addChar: *const fn (?*anyopaque, u32) callconv(.c) c_int,
    addChars: *const fn (?*anyopaque, [*:0]const u8, ?*anyopaque) callconv(.c) c_int,
    addString: *const fn (?*anyopaque, [*:0]const u8, [*:0]const u8) callconv(.c) c_int,
    substitute: *const fn (?*anyopaque, ?*anyopaque, c_int) callconv(.c) c_int,
    defaults: *const fn (?*anyopaque) callconv(.c) void,
    match: *const fn (?*anyopaque, ?*anyopaque, *c_int) callconv(.c) ?*anyopaque,
    string: *const fn (?*anyopaque, [*:0]const u8, c_int, *?[*:0]const u8) callconv(.c) c_int,
    integer: *const fn (?*anyopaque, [*:0]const u8, c_int, *c_int) callconv(.c) c_int,
    freePattern: *const fn (?*anyopaque) callconv(.c) void,
    freeChars: *const fn (?*anyopaque) callconv(.c) void,
};
var library: ?Library = null;
var tried = false;
var open: std.StringHashMapUnmanaged(*Ref) = .empty;

fn load() ?*const Library {
    // Windows reads its fonts without help.
    if (comptime @import("builtin").os.tag == .windows) return null;
    if (!tried) {
        tried = true;
        library = begin() catch null;
    }
    return if (library) |*l| l else null;
}
fn begin() !Library {
    const f = std.c.dlopen("libfreetype.so.6", .{ .NOW = true }) orelse return error.Missing;
    const g = std.c.dlopen("libfontconfig.so.1", .{ .NOW = true }) orelse return error.Missing;
    var l: Library = undefined;
    inline for (.{
        .{ "New", f, "FT_New_Face" },               .{ "Index", f, "FT_Get_Char_Index" },
        .{ "Load", f, "FT_Load_Glyph" },            .{ "SetSize", f, "FT_Set_Char_Size" },
        .{ "Select", f, "FT_Select_Size" },         .{ "pattern", g, "FcPatternCreate" },
        .{ "chars", g, "FcCharSetCreate" },         .{ "addChar", g, "FcCharSetAddChar" },
        .{ "addChars", g, "FcPatternAddCharSet" },  .{ "addString", g, "FcPatternAddString" },
        .{ "substitute", g, "FcConfigSubstitute" }, .{ "defaults", g, "FcDefaultSubstitute" },
        .{ "match", g, "FcFontMatch" },             .{ "string", g, "FcPatternGetString" },
        .{ "integer", g, "FcPatternGetInteger" },   .{ "freePattern", g, "FcPatternDestroy" },
        .{ "freeChars", g, "FcCharSetDestroy" },
    }) |x| @field(l, x[0]) = @ptrCast(@alignCast(std.c.dlsym(x[1], x[2]) orelse return error.Missing));
    const init: *const fn (*?*anyopaque) callconv(.c) c_int = @ptrCast(@alignCast(std.c.dlsym(f, "FT_Init_FreeType") orelse return error.Missing));
    l.ft = null;
    if (init(&l.ft) != 0) return error.Missing;
    return l;
}

/// A font of this family, or whichever is closest, that has the character.
pub fn find(family: [:0]const u8, char: u21) ?Face {
    const l = load() orelse return null;
    const p = l.pattern() orelse return null;
    defer l.freePattern(p);
    const set = l.chars() orelse return null;
    defer l.freeChars(set);
    _ = l.addChar(set, char);
    _ = l.addChars(p, "charset", set);
    _ = l.addString(p, "family", family);
    _ = l.substitute(null, p, 0);
    l.defaults(p);
    var result: c_int = 0;
    const got = l.match(null, p, &result) orelse return null;
    defer l.freePattern(got);
    var file: ?[*:0]const u8 = null;
    var index: c_int = 0;
    if (l.string(got, "file", 0, &file) != 0) return null;
    _ = l.integer(got, "index", 0, &index);
    const key = std.fmt.allocPrint(gpa, "{s}:{d}", .{ std.mem.span(file.?), index }) catch return null;
    const known = open.getOrPut(gpa, key) catch return null;
    if (known.found_existing) gpa.free(key) else {
        var ref: ?*Ref = null;
        if (l.New(l.ft, file.?, index, &ref) != 0 or ref == null) {
            _ = open.remove(key);
            gpa.free(key);
            return null;
        }
        known.value_ptr.* = ref.?;
    }
    const ref = known.value_ptr.*;
    if (l.Index(ref, char) == 0) return null;
    const em: f32 = @floatFromInt(@max(1, ref.em));
    const scalable = ref.flags & 1 != 0;
    return .{
        .ref = ref,
        .scalable = scalable,
        .ascent = if (scalable) @as(f32, @floatFromInt(ref.ascender)) / em else 0.95,
        .descent = if (scalable) -@as(f32, @floatFromInt(ref.descender)) / em else 0.25,
    };
}

const no_scale = 1;
const no_hinting = 2;
const render = 4;
const color = 1 << 20;

pub const Face = struct {
    ref: *Ref,
    scalable: bool,
    ascent: f32,
    descent: f32,

    pub fn glyph(f: *const Face, char: u21) u16 {
        return @truncate((load() orelse return 0).Index(f.ref, char));
    }

    /// Pictures only come in one size. Returns how many pixels stand for a size of 1.
    fn only(f: *const Face) f32 {
        if (f.ref.sizes < 1) return 1;
        _ = load().?.Select(f.ref, 0);
        return @as(f32, @floatFromInt(f.ref.size_list[0].y_ppem)) / 64;
    }

    /// How far to move on after a glyph, for a size of 1.
    pub fn advance(f: *const Face, g: u16) f32 {
        const l = load() orelse return 0;
        if (f.scalable) {
            if (l.Load(f.ref, g, no_scale) != 0) return 0;
            return @as(f32, @floatFromInt(f.ref.slot.metrics.advance)) / @as(f32, @floatFromInt(@max(1, f.ref.em)));
        }
        const size = f.only();
        if (l.Load(f.ref, g, color) != 0) return 0;
        return @as(f32, @floatFromInt(f.ref.slot.metrics.advance)) / 64 / size;
    }

    /// Whether anything can be seen of a glyph.
    pub fn draws(f: *const Face, g: u16) bool {
        const p = f.paint(g, 24) orelse return false;
        defer gpa.free(p.cover);
        defer gpa.free(p.pixels);
        for (p.cover) |v| if (v > 40) return true;
        for (p.pixels) |v| if (v >> 24 > 40) return true;
        return false;
    }

    pub fn paint(f: *const Face, g: u16, size: f32) ?texts.Picture {
        const l = load() orelse return null;
        var shrink: f32 = 1;
        if (f.scalable) _ = l.SetSize(f.ref, 0, @intFromFloat(size * 64), 72, 72) else shrink = size / f.only();
        if (l.Load(f.ref, g, render | no_hinting | color) != 0) return null;
        const s = f.ref.slot;
        const b = s.bitmap;
        const from = b.buffer orelse return null;
        if (b.rows == 0 or b.width == 0 or b.pitch <= 0) return null;
        const pitch: usize = @intCast(b.pitch);
        if (b.mode == 2) {
            const cover = gpa.alloc(u8, b.width * b.rows) catch return null;
            for (0..b.rows) |y| @memcpy(cover[y * b.width ..][0..b.width], from[y * pitch ..][0..b.width]);
            return .{ .x = s.left, .y = -s.top, .w = b.width, .h = b.rows, .cover = cover };
        }
        if (b.mode != 7) return null;
        const w: u32 = @intFromFloat(@max(1, @round(@as(f32, @floatFromInt(b.width)) * shrink)));
        const h: u32 = @intFromFloat(@max(1, @round(@as(f32, @floatFromInt(b.rows)) * shrink)));
        const px = gpa.alloc(u32, w * h) catch return null;
        // The average of everything that falls into a pixel.
        for (0..h) |y| for (0..w) |x| {
            const x0 = x * b.width / w;
            const x1 = @max(x0 + 1, (x + 1) * b.width / w);
            const y0 = y * b.rows / h;
            const y1 = @max(y0 + 1, (y + 1) * b.rows / h);
            var sum: [4]u32 = @splat(0);
            for (y0..y1) |yy| for (x0..x1) |xx| for (&sum, from[yy * pitch + xx * 4 ..][0..4]) |*o, v| {
                o.* += v;
            };
            const n: u32 = @intCast((x1 - x0) * (y1 - y0));
            px[y * w + x] = sum[3] / n << 24 | sum[2] / n << 16 | sum[1] / n << 8 | sum[0] / n;
        };
        return .{ .x = @intFromFloat(@round(@as(f32, @floatFromInt(s.left)) * shrink)), .y = @intFromFloat(@round(-@as(f32, @floatFromInt(s.top)) * shrink)), .w = w, .h = h, .pixels = px };
    }
};
