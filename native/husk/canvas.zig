//! Draws into a block of pixels in ordinary memory. Knows nothing about the system.
//! Positions are in points; `scale` turns them into pixels.
const std = @import("std");
const paths = @import("path.zig");
const gpa = std.heap.c_allocator;

pub const Rect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn has(r: Rect, x: f32, y: f32) bool {
        return x >= r.x and y >= r.y and x < r.x + r.w and y < r.y + r.h;
    }
    pub fn inset(r: Rect, dx: f32, dy: f32) Rect {
        return .{ .x = r.x + dx, .y = r.y + dy, .w = r.w - 2 * dx, .h = r.h - 2 * dy };
    }
    pub fn right(r: Rect) f32 {
        return r.x + r.w;
    }
    pub fn bottom(r: Rect) f32 {
        return r.y + r.h;
    }
    pub fn overlap(a: Rect, b: Rect) Rect {
        const x = @max(a.x, b.x);
        const y = @max(a.y, b.y);
        return .{ .x = x, .y = y, .w = @max(0, @min(a.right(), b.right()) - x), .h = @max(0, @min(a.bottom(), b.bottom()) - y) };
    }
};

pub const Color = struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8 = 255,

    pub fn hex(v: u24) Color {
        return .{ .r = @intCast(v >> 16), .g = @intCast(v >> 8 & 255), .b = @intCast(v & 255) };
    }
    pub fn fade(c: Color, amount: f32) Color {
        var out = c;
        out.a = @intFromFloat(@as(f32, @floatFromInt(c.a)) * amount + 0.5);
        return out;
    }
    /// `t` of this over the rest of `other`.
    pub fn over(c: Color, t: f32, other: Color) Color {
        const m = struct {
            fn m(a: u8, b: u8, k: f32) u8 {
                return @intFromFloat(@as(f32, @floatFromInt(a)) * k + @as(f32, @floatFromInt(b)) * (1 - k) + 0.5);
            }
        }.m;
        return .{ .r = m(c.r, other.r, t), .g = m(c.g, other.g, t), .b = m(c.b, other.b, t) };
    }
};

const Clip = struct { x0: i32, y0: i32, x1: i32, y1: i32 };

fn div255(v: u32) u32 {
    return (v + 128 + ((v + 128) >> 8)) >> 8;
}

/// Little-endian BGRA, the layout screens want.
fn blend(px: *u32, c: Color, cover: u32) void {
    const a = div255(@as(u32, c.a) * cover);
    if (a == 0) return;
    if (a == 255) {
        px.* = pack(c);
        return;
    }
    const d = px.*;
    const k = 255 - a;
    const r = div255(@as(u32, c.r) * a + (d >> 16 & 255) * k);
    const g = div255(@as(u32, c.g) * a + (d >> 8 & 255) * k);
    const b = div255(@as(u32, c.b) * a + (d & 255) * k);
    px.* = 0xff000000 | r << 16 | g << 8 | b;
}
fn pack(c: Color) u32 {
    return 0xff000000 | @as(u32, c.r) << 16 | @as(u32, c.g) << 8 | c.b;
}

pub const Shape = union(enum) { fill, stroke: f32, dashed: struct { width: f32, on: f32, off: f32 } };

pub const Canvas = struct {
    px: []u32 = &.{},
    stride: u32 = 0,
    w: u32 = 0,
    h: u32 = 0,
    scale: f32 = 2,
    dry: bool = false,
    clips: std.ArrayList(Clip) = .empty,
    masks: std.AutoHashMapUnmanaged(u64, paths.Mask) = .empty,

    /// Points the canvas at the pixels for the next picture.
    pub fn begin(c: *Canvas, px: []u32, stride: u32, w: u32, h: u32, scale: f32) void {
        if (scale != c.scale) c.dropMasks();
        c.px = px;
        c.stride = stride;
        c.w = w;
        c.h = h;
        c.scale = scale;
        c.clips.clearRetainingCapacity();
    }
    fn dropMasks(c: *Canvas) void {
        var it = c.masks.valueIterator();
        while (it.next()) |m| gpa.free(m.cover);
        c.masks.clearRetainingCapacity();
    }

    fn dev(c: *const Canvas, v: f32) i32 {
        return @intFromFloat(@round(v * c.scale));
    }
    fn box(c: *const Canvas, r: Rect) Clip {
        return .{ .x0 = c.dev(r.x), .y0 = c.dev(r.y), .x1 = c.dev(r.x + r.w), .y1 = c.dev(r.y + r.h) };
    }
    fn clip(c: *const Canvas) Clip {
        if (c.clips.items.len > 0) return c.clips.items[c.clips.items.len - 1];
        return .{ .x0 = 0, .y0 = 0, .x1 = @intCast(c.w), .y1 = @intCast(c.h) };
    }
    /// Nothing at all while only working out what a click or key does.
    fn paintable(c: *const Canvas) Clip {
        return if (c.dry) .{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 } else c.clip();
    }
    fn cut(a: Clip, b: Clip) Clip {
        const x0 = @max(a.x0, b.x0);
        const y0 = @max(a.y0, b.y0);
        return .{ .x0 = x0, .y0 = y0, .x1 = @max(x0, @min(a.x1, b.x1)), .y1 = @max(y0, @min(a.y1, b.y1)) };
    }
    pub fn pushClip(c: *Canvas, r: Rect) void {
        c.clips.append(gpa, cut(c.clip(), c.box(r))) catch {};
    }
    pub fn popClip(c: *Canvas) void {
        _ = c.clips.pop();
    }
    pub fn clipRect(c: *const Canvas) Rect {
        const k = c.clip();
        const s = c.scale;
        return .{ .x = @as(f32, @floatFromInt(k.x0)) / s, .y = @as(f32, @floatFromInt(k.y0)) / s, .w = @as(f32, @floatFromInt(k.x1 - k.x0)) / s, .h = @as(f32, @floatFromInt(k.y1 - k.y0)) / s };
    }

    fn row(c: *Canvas, y: i32, x0: i32, x1: i32) []u32 {
        const from = @as(usize, @intCast(y)) * c.stride;
        return c.px[from + @as(usize, @intCast(x0)) .. from + @as(usize, @intCast(x1))];
    }

    pub fn rect(c: *Canvas, r: Rect, color: Color) void {
        const b = cut(c.paintable(), c.box(r));
        if (b.x1 <= b.x0) return;
        var y = b.y0;
        while (y < b.y1) : (y += 1) {
            const line = c.row(y, b.x0, b.x1);
            if (color.a == 255) @memset(line, pack(color)) else for (line) |*p| blend(p, color, 255);
        }
    }

    /// Corner radii: top left, top right, bottom right, bottom left.
    pub const Radii = [4]f32;

    /// How much of a pixel is inside a rounded box.
    fn inside(b: Clip, rad: Radii, x: i32, y: i32) f32 {
        const fx = @as(f32, @floatFromInt(x)) + 0.5;
        const fy = @as(f32, @floatFromInt(y)) + 0.5;
        const x0: f32 = @floatFromInt(b.x0);
        const y0: f32 = @floatFromInt(b.y0);
        const x1: f32 = @floatFromInt(b.x1);
        const y1: f32 = @floatFromInt(b.y1);
        if (fx < x0 or fy < y0 or fx > x1 or fy > y1) return 0;
        const left = fx < (x0 + x1) / 2;
        const top = fy < (y0 + y1) / 2;
        const r = rad[if (top) (if (left) @as(usize, 0) else 1) else (if (left) @as(usize, 3) else 2)];
        const dx = r - (if (left) fx - x0 else x1 - fx);
        const dy = r - (if (top) fy - y0 else y1 - fy);
        if (dx <= 0 or dy <= 0) return 1;
        return std.math.clamp(r - std.math.hypot(dx, dy) + 0.5, 0, 1);
    }

    pub fn round(c: *Canvas, r: Rect, radius: f32, color: Color) void {
        c.roundEach(r, @splat(radius), color);
    }

    pub fn roundEach(c: *Canvas, r: Rect, radii: Radii, color: Color) void {
        const b = c.box(r);
        const k = cut(c.paintable(), b);
        const rad = c.devRadii(b, radii);
        const edge: i32 = @intFromFloat(@ceil(@max(@max(rad[0], rad[1]), @max(rad[2], rad[3]))));
        var y = k.y0;
        while (y < k.y1) : (y += 1) {
            const straight = y >= b.y0 + edge and y < b.y1 - edge;
            for (c.row(y, k.x0, k.x1), 0..) |*p, i| {
                const x = k.x0 + @as(i32, @intCast(i));
                if (straight or (x >= b.x0 + edge and x < b.x1 - edge)) blend(p, color, 255) else
                    blend(p, color, @intFromFloat(inside(b, rad, x, y) * 255));
            }
        }
    }
    fn devRadii(c: *const Canvas, b: Clip, radii: Radii) Radii {
        const most = @as(f32, @floatFromInt(@min(b.x1 - b.x0, b.y1 - b.y0))) / 2;
        var out: Radii = undefined;
        for (&out, radii) |*o, v| o.* = std.math.clamp(v * c.scale, 0, @max(0, most));
        return out;
    }

    /// A line just inside the edge of a rounded box.
    pub fn border(c: *Canvas, r: Rect, radii: Radii, width: f32, color: Color) void {
        const b = c.box(r);
        const w = @max(1, c.dev(width));
        const in: Clip = .{ .x0 = b.x0 + w, .y0 = b.y0 + w, .x1 = b.x1 - w, .y1 = b.y1 - w };
        const k = cut(c.paintable(), b);
        const rad = c.devRadii(b, radii);
        var rad_in: Radii = undefined;
        for (&rad_in, rad) |*o, v| o.* = @max(0, v - @as(f32, @floatFromInt(w)));
        const edge: i32 = @as(i32, @intFromFloat(@ceil(@max(@max(rad[0], rad[1]), @max(rad[2], rad[3]))))) + w;
        var y = k.y0;
        while (y < k.y1) : (y += 1) {
            const corner_row = y < b.y0 + edge or y >= b.y1 - edge;
            const line = c.row(y, k.x0, k.x1);
            var x = k.x0;
            while (x < k.x1) : (x += 1) {
                if (!corner_row and x >= b.x0 + w and x < b.x1 - w) {
                    x = b.x1 - w - 1;
                    continue;
                }
                const v = inside(b, rad, x, y) - inside(in, rad_in, x, y);
                if (v > 0) blend(&line[@intCast(x - k.x0)], color, @intFromFloat(@min(1, v) * 255));
            }
        }
    }

    /// A soft shadow under a rounded box, `drop` lower than it.
    pub fn shadow(c: *Canvas, r: Rect, radius: f32, blur: f32, drop: f32, color: Color) void {
        const b = c.box(.{ .x = r.x, .y = r.y + drop, .w = r.w, .h = r.h });
        const under = c.box(r);
        const reach: f32 = blur * c.scale;
        const n: i32 = @intFromFloat(reach);
        const k = cut(c.paintable(), .{ .x0 = b.x0 - n, .y0 = b.y0 - n, .x1 = b.x1 + n, .y1 = b.y1 + n });
        const cx = @as(f32, @floatFromInt(b.x0 + b.x1)) / 2;
        const cy = @as(f32, @floatFromInt(b.y0 + b.y1)) / 2;
        const rr = radius * c.scale + reach / 2;
        const hx = @as(f32, @floatFromInt(b.x1 - b.x0)) / 2 - rr;
        const hy = @as(f32, @floatFromInt(b.y1 - b.y0)) / 2 - rr;
        const pad: i32 = c.dev(radius);
        var y = k.y0;
        while (y < k.y1) : (y += 1) for (c.row(y, k.x0, k.x1), 0..) |*p, i| {
            const x = k.x0 + @as(i32, @intCast(i));
            // The box itself hides this part.
            if (x > under.x0 + pad and x < under.x1 - pad and y > under.y0 and y < under.y1) continue;
            const dx = @abs(@as(f32, @floatFromInt(x)) - cx) - hx;
            const dy = @abs(@as(f32, @floatFromInt(y)) - cy) - hy;
            const d = std.math.hypot(@max(0, dx), @max(0, dy)) + @min(0, @max(dx, dy)) - rr;
            const t = std.math.clamp(0.5 - d / (2 * reach), 0, 1);
            const v = t * t * (3 - 2 * t);
            if (v > 0) blend(p, color, @intFromFloat(v * 255));
        };
    }

    /// Draws SVG path data. `size` is the width on screen of `view` units. `skew` leans it,
    /// around its middle, by that many degrees.
    pub fn svg(c: *Canvas, d: []const u8, x: f32, y: f32, view: f32, size: f32, shape: Shape, skew: f32, color: Color) void {
        var h = std.hash.Wyhash.init(0);
        h.update(d);
        h.update(std.mem.asBytes(&[_]f32{ view, size, skew }));
        std.hash.autoHash(&h, @as(std.meta.Tag(Shape), shape));
        switch (shape) {
            .fill => {},
            .stroke => |w| h.update(std.mem.asBytes(&w)),
            .dashed => |v| h.update(std.mem.asBytes(&[_]f32{ v.width, v.on, v.off })),
        }
        const got = c.masks.getOrPut(gpa, h.final()) catch return;
        if (!got.found_existing) got.value_ptr.* = c.makeMask(d, view, size, shape, skew) catch {
            _ = c.masks.remove(h.final());
            return;
        };
        c.mask(got.value_ptr.*, c.dev(x), c.dev(y), color);
    }

    fn makeMask(c: *Canvas, d: []const u8, view: f32, size: f32, shape: Shape, skew: f32) !paths.Mask {
        var p = try paths.Path.parse(d);
        defer p.deinit();
        const s = size / view * c.scale;
        const lean = @tan(std.math.degreesToRadians(skew));
        p.transform(s, 0, lean * s, s, -lean * s * view / 2, 0);
        return switch (shape) {
            .fill => p.fill(),
            .stroke => |w| p.stroke(w * s, null),
            .dashed => |v| p.stroke(v.width * s, .{ v.on * s, v.off * s }),
        };
    }

    /// `x` and `y` are already pixels.
    pub fn mask(c: *Canvas, m: paths.Mask, x: i32, y: i32, color: Color) void {
        const b: Clip = .{ .x0 = x + m.x, .y0 = y + m.y, .x1 = x + m.x + @as(i32, @intCast(m.w)), .y1 = y + m.y + @as(i32, @intCast(m.h)) };
        const k = cut(c.paintable(), b);
        if (k.x1 <= k.x0) return;
        var yy = k.y0;
        while (yy < k.y1) : (yy += 1) {
            const from = @as(usize, @intCast(yy - b.y0)) * m.w + @as(usize, @intCast(k.x0 - b.x0));
            const line = c.row(yy, k.x0, k.x1);
            for (line, m.cover[from..][0..line.len]) |*p, v| if (v > 0) blend(p, color, v);
        }
    }

    /// A picture made to fit a box with round corners.
    pub fn picture(c: *Canvas, src: []const u32, sw: usize, sh: usize, r: Rect, radius: f32, opacity: u8) void {
        const b = c.box(r);
        const k = cut(c.paintable(), b);
        if (k.x1 <= k.x0 or k.y1 <= k.y0 or sw == 0 or sh == 0) return;
        const rad = c.devRadii(b, @splat(radius));
        const edge: i32 = @intFromFloat(@ceil(rad[0]));
        // In 1/65536 of a pixel.
        const step_x: i64 = @divTrunc(@as(i64, @intCast(sw)) << 16, b.x1 - b.x0);
        const step_y: i64 = @divTrunc(@as(i64, @intCast(sh)) << 16, b.y1 - b.y0);
        const last_x: i64 = @as(i64, @intCast(sw - 1)) << 16;
        const last_y: i64 = @as(i64, @intCast(sh - 1)) << 16;
        const shrink = step_x > 5 << 14;
        var y = k.y0;
        while (y < k.y1) : (y += 1) {
            const sy = std.math.clamp((y - b.y0) * step_y + @divTrunc(step_y, 2) - 32768, 0, last_y);
            const plain_row = y >= b.y0 + edge and y < b.y1 - edge;
            for (c.row(y, k.x0, k.x1), 0..) |*p, i| {
                const x = k.x0 + @as(i32, @intCast(i));
                const sx = (x - b.x0) * step_x + @divTrunc(step_x, 2) - 32768;
                var v = between(src, sw, sh, std.math.clamp(sx, 0, last_x), sy);
                if (shrink) {
                    // Twice as many looks, so thin lines do not vanish.
                    const q = @divTrunc(step_x, 4);
                    const qy = @divTrunc(step_y, 4);
                    v = mean(
                        mean(between(src, sw, sh, std.math.clamp(sx - q, 0, last_x), @max(0, sy - qy)), between(src, sw, sh, std.math.clamp(sx + q, 0, last_x), @max(0, sy - qy))),
                        mean(between(src, sw, sh, std.math.clamp(sx - q, 0, last_x), @min(last_y, sy + qy)), between(src, sw, sh, std.math.clamp(sx + q, 0, last_x), @min(last_y, sy + qy))),
                    );
                }
                const color: Color = .{ .r = @truncate(v >> 16), .g = @truncate(v >> 8), .b = @truncate(v), .a = opacity };
                if (plain_row or (x >= b.x0 + edge and x < b.x1 - edge)) blend(p, color, 255) else blend(p, color, @intFromFloat(inside(b, rad, x, y) * 255));
            }
        }
    }
    fn mean(a: u32, b: u32) u32 {
        return (a & b) + ((a ^ b) >> 1 & 0x7f7f7f7f);
    }
    fn between(src: []const u32, sw: usize, sh: usize, sx: i64, sy: i64) u32 {
        const x: usize = @intCast(sx >> 16);
        const y: usize = @intCast(sy >> 16);
        const fx: u32 = @intCast(sx >> 8 & 255);
        const fy: u32 = @intCast(sy >> 8 & 255);
        const x2 = @min(x + 1, sw - 1);
        const y2 = @min(y + 1, sh - 1);
        const top = mix(src[y * sw + x], src[y * sw + x2], fx);
        return mix(top, mix(src[y2 * sw + x], src[y2 * sw + x2], fx), fy);
    }
    fn mix(a: u32, b: u32, t: u32) u32 {
        const rb = ((a & 0xff00ff) * (256 - t) + (b & 0xff00ff) * t) >> 8 & 0xff00ff;
        const g = ((a >> 8 & 0xff) * (256 - t) + (b >> 8 & 0xff) * t) & 0xff00;
        return 0xff000000 | rb | g;
    }

    /// Premultiplied colour pixels, for emoji.
    pub fn image(c: *Canvas, src: []const u32, w: u32, h: u32, x: i32, y: i32, opacity: u8) void {
        const b: Clip = .{ .x0 = x, .y0 = y, .x1 = x + @as(i32, @intCast(w)), .y1 = y + @as(i32, @intCast(h)) };
        const k = cut(c.paintable(), b);
        if (k.x1 <= k.x0) return;
        var yy = k.y0;
        while (yy < k.y1) : (yy += 1) {
            const from = @as(usize, @intCast(yy - y)) * w + @as(usize, @intCast(k.x0 - x));
            const line = c.row(yy, k.x0, k.x1);
            for (line, src[from..][0..line.len]) |*p, v| {
                const a = div255((v >> 24) * opacity);
                if (a == 0) continue;
                const d = p.*;
                var out: u32 = 0xff000000;
                inline for (.{ 16, 8, 0 }) |sh| out |= @as(u32, @min(255, div255((v >> sh & 255) * opacity) + div255((d >> sh & 255) * (255 - a)))) << sh;
                p.* = out;
            }
        }
    }
};

test "drawing stays inside the clip, and solid means solid" {
    var px: [100]u32 = @splat(0xff000000);
    var c: Canvas = .{};
    defer c.clips.deinit(gpa);
    c.begin(&px, 10, 10, 10, 1);
    c.pushClip(.{ .x = 2, .y = 2, .w = 4, .h = 4 });
    c.round(.{ .x = -5, .y = -5, .w = 50, .h = 50 }, 3, .hex(0x123456));
    c.shadow(.{ .x = 3, .y = 3, .w = 2, .h = 2 }, 1, 4, 1, .hex(0xffffff));
    c.popClip();
    for (px, 0..) |p, i| {
        const in = i % 10 >= 2 and i % 10 < 6 and i / 10 >= 2 and i / 10 < 6;
        if (!in) try std.testing.expectEqual(0xff000000, p);
    }
    c.rect(.{ .x = -3, .y = -3, .w = 100, .h = 100 }, .hex(0x123456));
    for (px) |p| try std.testing.expectEqual(0xff123456, p);
}
