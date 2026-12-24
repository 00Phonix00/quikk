//! Text without help from macOS. Quikk's two fonts are read here; characters they do not have
//! come from the fonts of the system. Accents, emoji and most scripts work. Scripts whose
//! letters join, such as Arabic, show their letters one by one.
const std = @import("std");
const builtin = @import("builtin");
const sys = @import("core").sys;
const texts = @import("text.zig");
const paths = @import("path.zig");
const truetype = @import("truetype.zig");
const free = @import("freetype.zig");
const drawn = @import("emoji.zig");
const gpa = std.heap.c_allocator;
const Style = texts.Style;
const Glyph = texts.Glyph;
const Picture = texts.Picture;
const linux = builtin.os.tag == .linux;

const own = [_][]const u8{
    @embedFile("fonts/hanken-grotesk-latin.ttf"),      @embedFile("fonts/hanken-grotesk-latin-ext.ttf"),
    @embedFile("fonts/bricolage-grotesque-latin.ttf"), @embedFile("fonts/bricolage-grotesque-latin-ext.ttf"),
};

/// Fonts that come with the system, in the order they are asked. Linux finds its own.
const Listed = struct { mono: []const []const u8, emoji: []const []const u8, rest: []const []const u8 };
const listed: Listed = switch (builtin.os.tag) {
    .windows => .{
        .mono = &.{ "consola.ttf", "cour.ttf" },
        .emoji = &.{"seguiemj.ttf"},
        .rest = &.{ "segoeui.ttf", "seguisym.ttf", "msyh.ttc", "YuGothM.ttc", "malgun.ttf", "msjh.ttc", "Nirmala.ttc", "Nirmala.ttf", "LeelawUI.ttf", "ebrima.ttf", "gadugi.ttf", "micross.ttf", "simsun.ttc" },
    },
    // Only for trying this on a Mac.
    .macos => .{ .mono = &.{"Menlo.ttc"}, .emoji = &.{}, .rest = &.{"Supplemental/Arial Unicode.ttf"} },
    else => .{ .mono = &.{}, .emoji = &.{}, .rest = &.{} },
};

const Source = union(enum) { own: truetype.Font, free: free.Face, drawn };
const Face = struct { source: u16, size: f32, place: f32 };

pub const Engine = struct {
    sources: std.ArrayList(Source) = .empty,
    /// A source at a size and weight. Glyphs name one of these.
    faces: std.ArrayList(Face) = .empty,
    names: std.StringHashMapUnmanaged(?u16) = .empty,
    /// Where characters were found that ours do not have.
    found: std.AutoHashMapUnmanaged(u32, ?u16) = .empty,
    mono: ?u16 = null,
    /// Where our own emoji are. Linux systems often have none that FreeType can draw.
    emoji: ?u16 = null,

    pub fn init() !Engine {
        var e: Engine = .{};
        for (own) |bytes| try e.sources.append(gpa, .{ .own = try .open(bytes, 0) });
        if (linux) {
            e.emoji = @intCast(e.sources.items.len);
            try e.sources.append(gpa, .drawn);
        }
        if (linux) e.mono = e.fromSystem("monospace", 'a') else for (listed.mono) |n| if (e.mono == null) {
            e.mono = e.named(n);
        };
        return e;
    }

    fn base(e: *const Engine, s: Style) u16 {
        return switch (s.family) {
            .body => 0,
            .display => 2,
            .mono => e.mono orelse 0,
        };
    }

    pub fn height(e: *Engine, s: Style) texts.Height {
        return switch (e.sources.items[e.base(s)]) {
            .own => |*f| .{ .ascent = f.ascent * s.size, .descent = f.descent * s.size },
            .free => |*f| .{ .ascent = f.ascent * s.size, .descent = f.descent * s.size },
            .drawn => unreachable,
        };
    }

    // ---------------------------------------------------------------- finding fonts

    fn named(e: *Engine, name: []const u8) ?u16 {
        const got = e.names.getOrPut(gpa, name) catch return null;
        if (!got.found_existing) got.value_ptr.* = e.load(name);
        return got.value_ptr.*;
    }
    fn load(e: *Engine, name: []const u8) ?u16 {
        const folder = if (builtin.os.tag == .windows) std.fmt.allocPrint(gpa, "{s}\\Fonts\\", .{sys.env("WINDIR") orelse "C:\\Windows"}) catch return null else gpa.dupe(u8, "/System/Library/Fonts/") catch return null;
        defer gpa.free(folder);
        const path = std.fmt.allocPrint(gpa, "{s}{s}", .{ folder, name }) catch return null;
        defer gpa.free(path);
        const f = truetype.Font.open(sys.mapFile(path) orelse return null, 0) catch return null;
        e.sources.append(gpa, .{ .own = f }) catch return null;
        return @intCast(e.sources.items.len - 1);
    }
    fn fromSystem(e: *Engine, family: [:0]const u8, char: u21) ?u16 {
        if (!linux) return null;
        const f = free.find(family, char) orelse return null;
        for (e.sources.items, 0..) |x, i| if (x == .free and x.free.ref == f.ref) return @intCast(i);
        e.sources.append(gpa, .{ .free = f }) catch return null;
        return @intCast(e.sources.items.len - 1);
    }

    fn glyphIn(e: *const Engine, source: u16, char: u21) u16 {
        return switch (e.sources.items[source]) {
            .own => |*f| f.glyph(char),
            .free => |*f| f.glyph(char),
            .drawn => drawn.find(char),
        };
    }

    const Hit = struct { source: u16, glyph: u16 };
    fn look(e: *Engine, s: Style, char: u21, emoji: bool) Hit {
        const first = e.base(s);
        if (!emoji) {
            const g = e.glyphIn(first, char);
            if (g != 0) return .{ .source = first, .glyph = g };
            const second: u16 = if (s.family == .display) 3 else 1;
            for ([_]u16{ second, 0 }) |x| {
                const h = e.glyphIn(x, char);
                if (h != 0) return .{ .source = x, .glyph = h };
            }
        }
        const key = @as(u32, char) << 1 | @intFromBool(emoji);
        const known = e.found.get(key) orelse blk: {
            const f = e.search(char, emoji);
            e.found.put(gpa, key, f) catch {};
            break :blk f;
        };
        if (known) |x| return .{ .source = x, .glyph = e.glyphIn(x, char) };
        // An empty box says that something is missing.
        return .{ .source = first, .glyph = if (emoji) e.glyphIn(first, char) else 0 };
    }
    fn search(e: *Engine, char: u21, emoji: bool) ?u16 {
        if (linux) {
            if (!emoji) return e.fromSystem("sans-serif", char);
            if (drawn.find(char) != 0) return e.emoji;
            // Some fonts say they have an emoji, but in a way that comes out empty.
            for ([_][:0]const u8{ "emoji", "Noto Emoji", "Symbola", "sans-serif" }) |family| {
                const x = e.fromSystem(family, char) orelse continue;
                const f = &e.sources.items[x].free;
                if (f.draws(f.glyph(char))) return x;
            }
            return null;
        }
        const lists: [2][]const []const u8 = if (emoji) .{ listed.emoji, listed.rest } else .{ listed.rest, listed.emoji };
        for (lists) |list| for (list) |n| if (e.named(n)) |x| if (e.glyphIn(x, char) != 0) return x;
        return null;
    }

    fn face(e: *Engine, source: u16, s: Style) u32 {
        const at = switch (e.sources.items[source]) {
            .own => |*f| f.place(@floatFromInt(s.weight)),
            .free, .drawn => 0,
        };
        for (e.faces.items, 0..) |f, i| if (f.source == source and f.size == s.size and f.place == at) return @intCast(i);
        e.faces.append(gpa, .{ .source = source, .size = s.size, .place = at }) catch unreachable;
        return @intCast(e.faces.items.len - 1);
    }

    // ---------------------------------------------------------------- lines

    /// Adds the glyphs of a line and returns its width.
    pub fn shape(e: *Engine, s: Style, text: []const u8, out: *std.ArrayList(Glyph)) f32 {
        var x: f32 = 0;
        var last: ?Hit = null;
        var i: usize = 0;
        var before: u21 = 0;
        while (i < text.len) {
            const char = decode(text, &i);
            defer before = char;
            if (char < 0x20 or hidden(char)) continue;
            var ahead = i;
            const next = if (i < text.len) decode(text, &ahead) else 0;
            const emoji = next == 0xfe0f or (next != 0xfe0e and isEmoji(char));
            // Skin tones and the like change what comes before them, which needs more than we do.
            if (char >= 0x1f3fb and char <= 0x1f3ff and before != 0) continue;
            const hit = e.look(s, char, emoji);
            const f = e.face(hit.source, s);
            const size = e.faces.items[f].size;
            const place = e.faces.items[f].place;
            switch (e.sources.items[hit.source]) {
                .own => |*font| {
                    if (last) |l| if (l.source == hit.source) {
                        x += font.kern(l.glyph, hit.glyph) * size;
                    };
                    out.append(gpa, .{ .font = f, .glyph = hit.glyph, .x = x, .y = 0 }) catch unreachable;
                    x += font.advance(hit.glyph, place) * size;
                },
                .free => |*font| {
                    out.append(gpa, .{ .font = f, .glyph = hit.glyph, .x = x, .y = 0 }) catch unreachable;
                    x += font.advance(hit.glyph) * size;
                },
                .drawn => {
                    out.append(gpa, .{ .font = f, .glyph = hit.glyph, .x = x, .y = 0 }) catch unreachable;
                    x += drawn.advance * size;
                },
            }
            last = hit;
        }
        return x;
    }

    // ---------------------------------------------------------------- pictures

    pub fn paint(e: *Engine, face_: u32, glyph: u16, part: u32, italic: bool, scale: f32) Picture {
        const none: Picture = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
        const f = e.faces.items[face_];
        const s = f.size * scale;
        const font = switch (e.sources.items[f.source]) {
            .own => |*x| x,
            .free => |*x| return x.paint(glyph, s) orelse none,
            .drawn => {
                const d = drawn.paint(glyph, s, @as(f32, @floatFromInt(part)) / 4) orelse return none;
                return .{ .x = d.x, .y = d.y, .w = d.side, .h = d.side, .pixels = d.pixels };
            },
        };
        const shift = @as(f32, @floatFromInt(part)) / 4;
        const lean: f32 = if (italic) 0.2 else 0;
        if (font.layers(glyph)) |found| {
            var layers = found;
            return colors(font, &layers, s, shift) orelse none;
        }
        const m = mask(font, glyph, f.place, s, shift, lean) orelse return none;
        return .{ .x = m.x, .y = m.y, .w = m.w, .h = m.h, .cover = m.cover };
    }

    fn mask(font: *const truetype.Font, glyph: u16, place: f32, s: f32, shift: f32, lean: f32) ?paths.Mask {
        var p = font.outline(glyph, place);
        defer p.deinit();
        if (p.lines.items.len == 0) return null;
        p.transform(s, 0, -lean * s, s, shift, 0);
        return p.fill() catch null;
    }

    /// Lays flat colours over each other.
    fn colors(font: *const truetype.Font, layers: *truetype.Font.Layers, s: f32, shift: f32) ?Picture {
        const side: u32 = @intFromFloat(@ceil(s * 1.6) + 4);
        const x0: i32 = -@as(i32, @intFromFloat(@ceil(s * 0.1))) - 1;
        const y0: i32 = -@as(i32, @intFromFloat(@ceil(s * 1.2))) - 1;
        const px = gpa.alloc(u32, side * side) catch return null;
        @memset(px, 0);
        while (layers.next()) |l| {
            const m = mask(font, l.glyph, 0, s, shift, 0) orelse continue;
            defer gpa.free(m.cover);
            for (0..m.h) |y| for (0..m.w) |x| {
                const ox = m.x - x0 + @as(i32, @intCast(x));
                const oy = m.y - y0 + @as(i32, @intCast(y));
                const c: u32 = m.cover[y * m.w + x];
                if (c == 0 or ox < 0 or oy < 0 or ox >= side or oy >= side) continue;
                const out = &px[@as(usize, @intCast(oy)) * side + @as(usize, @intCast(ox))];
                const a = c * l.a / 255;
                const k = 255 - a;
                const d = out.*;
                out.* = (a + (d >> 24) * k / 255) << 24 | (l.r * a / 255 + (d >> 16 & 255) * k / 255) << 16 | (l.g * a / 255 + (d >> 8 & 255) * k / 255) << 8 | (l.b * a / 255 + (d & 255) * k / 255);
            };
        }
        return .{ .x = x0, .y = y0, .w = side, .h = side, .pixels = px };
    }
};

fn decode(text: []const u8, i: *usize) u21 {
    const n = std.unicode.utf8ByteSequenceLength(text[i.*]) catch 1;
    defer i.* = @min(text.len, i.* + n);
    if (i.* + n > text.len) return 0xfffd;
    return std.unicode.utf8Decode(text[i.*..][0..n]) catch 0xfffd;
}

/// Characters that only say something about their neighbours.
fn hidden(c: u21) bool {
    return switch (c) {
        0xad, 0x200b...0x200f, 0x202a...0x202e, 0x2060...0x2064, 0xfe00...0xfe0f, 0xfeff, 0xe0000...0xe0fff => true,
        else => false,
    };
}
/// Characters that are pictures unless said otherwise.
fn isEmoji(c: u21) bool {
    return switch (c) {
        0x231a, 0x231b, 0x23e9...0x23ec, 0x23f0, 0x23f3, 0x25fd, 0x25fe, 0x2614, 0x2615, 0x2648...0x2653, 0x267f, 0x2693, 0x26a1, 0x26aa, 0x26ab, 0x26bd, 0x26be, 0x26c4, 0x26c5, 0x26ce, 0x26d4, 0x26ea, 0x26f2, 0x26f3, 0x26f5, 0x26fa, 0x26fd, 0x2705, 0x270a, 0x270b, 0x2728, 0x274c, 0x274e, 0x2753...0x2755, 0x2757, 0x2795...0x2797, 0x27b0, 0x27bf, 0x2b1b, 0x2b1c, 0x2b50, 0x2b55, 0x1f004, 0x1f0cf, 0x1f18e, 0x1f191...0x1f19a, 0x1f1e6...0x1f1ff, 0x1f300...0x1faff => true,
        else => false,
    };
}
/// Characters that belong to the one before them.
fn joins(c: u21) bool {
    return switch (c) {
        0x300...0x36f, 0x483...0x489, 0x591...0x5bd, 0x5bf, 0x5c1, 0x5c2, 0x610...0x61a, 0x64b...0x65f, 0x670, 0x93a...0x93c, 0x93e...0x94f, 0xe31, 0xe34...0xe3a, 0xe47...0xe4e, 0x1ab0...0x1aff, 0x1dc0...0x1dff, 0x200d, 0x20d0...0x20ff, 0x3099, 0x309a, 0xfe00...0xfe0f, 0xfe20...0xfe2f, 0x1f3fb...0x1f3ff, 0xe0020...0xe007f => true,
        else => false,
    };
}

/// The end of what a person takes for one character.
fn whole(text: []const u8, from: usize) usize {
    var i = from;
    var last = decode(text, &i);
    const flag = last >= 0x1f1e6 and last <= 0x1f1ff;
    if (last == '\r' and i < text.len and text[i] == '\n') return i + 1;
    var flags: usize = 1;
    while (i < text.len) {
        var j = i;
        const c = decode(text, &j);
        const other = flag and flags == 1 and c >= 0x1f1e6 and c <= 0x1f1ff;
        if (!joins(c) and !other and !(last == 0x200d and isEmoji(c))) break;
        if (other) flags += 1;
        last = c;
        i = j;
    }
    return i;
}

pub fn boundary(text: []const u8, i: usize, forward: bool) usize {
    if (forward) return if (i >= text.len) text.len else whole(text, i);
    if (i == 0) return 0;
    // From the start of the line, since only that says where characters begin.
    var at = if (std.mem.lastIndexOfScalar(u8, text[0 .. i - 1], '\n')) |n| n + 1 else 0;
    while (true) {
        const next = whole(text, at);
        if (next >= i) return at;
        at = next;
    }
}

test "a caret never stops inside an emoji or accent" {
    const text = "a\u{65}\u{301}👩‍👩‍👧🇫🇷🇩🇪👍🏽\nb";
    const stops = [_]usize{ 0, 1, 4, 22, 30, 38, 46, 47, 48 };
    for (stops[0 .. stops.len - 1], stops[1..]) |a, b| {
        try std.testing.expectEqual(b, boundary(text, a, true));
        try std.testing.expectEqual(a, boundary(text, b, false));
    }
}
