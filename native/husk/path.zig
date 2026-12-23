//! Turns SVG path data into coverage masks: filled shapes and round-capped strokes.
const std = @import("std");
const gpa = std.heap.c_allocator;

pub const Point = struct { x: f32, y: f32 };
const Line = struct { points: []Point, closed: bool };

/// Coverage, 0 to 255, with its top left corner at (x, y) from the origin, in pixels.
pub const Mask = struct {
    x: i32,
    y: i32,
    w: u32,
    h: u32,
    cover: []u8,
};

pub const Path = struct {
    lines: std.ArrayList(Line) = .empty,
    current: std.ArrayList(Point) = .empty,

    pub fn deinit(p: *Path) void {
        for (p.lines.items) |l| gpa.free(l.points);
        p.lines.deinit(gpa);
        p.current.deinit(gpa);
    }

    fn finish(p: *Path, closed: bool) void {
        if (p.current.items.len > 0)
            p.lines.append(gpa, .{ .points = p.current.toOwnedSlice(gpa) catch return, .closed = closed }) catch {};
        p.current = .empty;
    }
    fn to(p: *Path, x: f32, y: f32) void {
        p.current.append(gpa, .{ .x = x, .y = y }) catch {};
    }
    fn cubic(p: *Path, a: Point, b: Point, c: Point, d: Point) void {
        const steps = 16;
        for (1..steps + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / steps;
            const u = 1 - t;
            const k = [4]f32{ u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t };
            p.to(k[0] * a.x + k[1] * b.x + k[2] * c.x + k[3] * d.x, k[0] * a.y + k[1] * b.y + k[2] * c.y + k[3] * d.y);
        }
    }
    /// Endpoint arc, as the SVG standard describes it.
    fn arc(p: *Path, from: Point, rx0: f32, ry0: f32, turn: f32, large: bool, sweep: bool, end: Point) void {
        var rx = @abs(rx0);
        var ry = @abs(ry0);
        if (rx == 0 or ry == 0 or (from.x == end.x and from.y == end.y)) return p.to(end.x, end.y);
        const phi = std.math.degreesToRadians(turn);
        const cos = @cos(phi);
        const sin = @sin(phi);
        const dx = (from.x - end.x) / 2;
        const dy = (from.y - end.y) / 2;
        const x1 = cos * dx + sin * dy;
        const y1 = -sin * dx + cos * dy;
        const grow = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry);
        if (grow > 1) {
            rx *= @sqrt(grow);
            ry *= @sqrt(grow);
        }
        const den = rx * rx * y1 * y1 + ry * ry * x1 * x1;
        var k = @sqrt(@max(0, (rx * rx * ry * ry - den) / den));
        if (large == sweep) k = -k;
        const cx1 = k * rx * y1 / ry;
        const cy1 = -k * ry * x1 / rx;
        const cx = cos * cx1 - sin * cy1 + (from.x + end.x) / 2;
        const cy = sin * cx1 + cos * cy1 + (from.y + end.y) / 2;
        const a0 = std.math.atan2((y1 - cy1) / ry, (x1 - cx1) / rx);
        var span = std.math.atan2((-y1 - cy1) / ry, (-x1 - cx1) / rx) - a0;
        const full = 2 * std.math.pi;
        if (sweep and span < 0) span += full;
        if (!sweep and span > 0) span -= full;
        const steps: usize = @intFromFloat(@max(4, @ceil(@abs(span) * 8)));
        for (1..steps + 1) |i| {
            const t = a0 + span * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
            const x = rx * @cos(t);
            const y = ry * @sin(t);
            p.to(cos * x - sin * y + cx, sin * x + cos * y + cy);
        }
    }

    /// For outlines that do not come from path data.
    pub fn moveTo(p: *Path, q: Point) void {
        p.finish(true);
        p.to(q.x, q.y);
    }
    pub fn lineTo(p: *Path, q: Point) void {
        p.to(q.x, q.y);
    }
    pub fn curveTo(p: *Path, b: Point, c: Point) void {
        const a = p.current.items[p.current.items.len - 1];
        const steps = 6;
        for (1..steps + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / steps;
            const u = 1 - t;
            p.to(u * u * a.x + 2 * u * t * b.x + t * t * c.x, u * u * a.y + 2 * u * t * b.y + t * t * c.y);
        }
    }
    pub fn done(p: *Path) void {
        p.finish(true);
    }

    pub fn parse(d: []const u8) !Path {
        var p: Path = .{};
        errdefer p.deinit();
        var r: Reader = .{ .d = d };
        var cmd: u8 = 0;
        var at: Point = .{ .x = 0, .y = 0 };
        var start = at;
        var handle = at; // the last control point, for smooth curves
        var last: u8 = 0;
        while (r.more()) {
            const ch = r.d[r.i];
            if (std.ascii.isAlphabetic(ch)) {
                cmd = ch;
                r.i += 1;
            }
            const rel = std.ascii.isLower(cmd);
            const o: Point = if (rel) at else .{ .x = 0, .y = 0 };
            const kind = std.ascii.toLower(cmd);
            switch (kind) {
                'm' => {
                    p.finish(false);
                    at = .{ .x = o.x + try r.num(), .y = o.y + try r.num() };
                    start = at;
                    p.to(at.x, at.y);
                    cmd = if (rel) 'l' else 'L';
                },
                'l', 'h', 'v' => {
                    if (kind != 'v') at.x = o.x + try r.num();
                    if (kind != 'h') at.y = o.y + try r.num();
                    p.to(at.x, at.y);
                },
                'c', 's', 'q', 't' => {
                    var b: Point = undefined;
                    var c: Point = undefined;
                    if (kind == 'c' or kind == 'q') b = .{ .x = o.x + try r.num(), .y = o.y + try r.num() } else {
                        const smooth = if (kind == 's') last == 'c' or last == 's' else last == 'q' or last == 't';
                        b = if (smooth) .{ .x = 2 * at.x - handle.x, .y = 2 * at.y - handle.y } else at;
                    }
                    if (kind == 'c' or kind == 's') c = .{ .x = o.x + try r.num(), .y = o.y + try r.num() };
                    const e: Point = .{ .x = o.x + try r.num(), .y = o.y + try r.num() };
                    if (kind == 'q' or kind == 't') {
                        handle = b;
                        c = .{ .x = e.x + (b.x - e.x) * 2 / 3, .y = e.y + (b.y - e.y) * 2 / 3 };
                        b = .{ .x = at.x + (b.x - at.x) * 2 / 3, .y = at.y + (b.y - at.y) * 2 / 3 };
                    } else handle = c;
                    p.cubic(at, b, c, e);
                    at = e;
                },
                'a' => {
                    const rx = try r.num();
                    const ry = try r.num();
                    const turn = try r.num();
                    const large = try r.flag();
                    const sweep = try r.flag();
                    const e: Point = .{ .x = o.x + try r.num(), .y = o.y + try r.num() };
                    p.arc(at, rx, ry, turn, large, sweep, e);
                    at = e;
                },
                'z' => {
                    p.finish(true);
                    at = start;
                    // Whatever follows without a move starts here again.
                    if (r.more() and std.ascii.toLower(r.d[r.i]) != 'm') p.to(at.x, at.y);
                },
                else => return error.BadPath,
            }
            last = kind;
        }
        p.finish(false);
        return p;
    }

    /// Applies x' = a x + c y + e, y' = b x + d y + f.
    pub fn transform(p: *Path, a: f32, b: f32, c: f32, d: f32, e: f32, f: f32) void {
        for (p.lines.items) |l| for (l.points) |*q| {
            q.* = .{ .x = a * q.x + c * q.y + e, .y = b * q.x + d * q.y + f };
        };
    }

    const Bounds = struct { x0: f32, y0: f32, x1: f32, y1: f32 };
    fn bounds(p: *const Path, grow: f32) Bounds {
        var b: Bounds = .{ .x0 = 1e9, .y0 = 1e9, .x1 = -1e9, .y1 = -1e9 };
        for (p.lines.items) |l| for (l.points) |q| {
            b = .{ .x0 = @min(b.x0, q.x), .y0 = @min(b.y0, q.y), .x1 = @max(b.x1, q.x), .y1 = @max(b.y1, q.y) };
        };
        if (b.x0 > b.x1) b = .{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 };
        return .{ .x0 = @floor(b.x0 - grow), .y0 = @floor(b.y0 - grow), .x1 = @ceil(b.x1 + grow), .y1 = @ceil(b.y1 + grow) };
    }
    fn emptyMask(b: Bounds) !Mask {
        const w: u32 = @intFromFloat(b.x1 - b.x0 + 1);
        const h: u32 = @intFromFloat(b.y1 - b.y0 + 1);
        const cover = try gpa.alloc(u8, w * h);
        @memset(cover, 0);
        return .{ .x = @intFromFloat(b.x0), .y = @intFromFloat(b.y0), .w = w, .h = h, .cover = cover };
    }

    /// Exact area coverage of the inside. Every outline counts as closed.
    pub fn fill(p: *const Path) !Mask {
        const m = try emptyMask(p.bounds(1));
        const acc = try gpa.alloc(f32, m.w * m.h + 2);
        defer gpa.free(acc);
        @memset(acc, 0);
        const ox: f32 = @floatFromInt(m.x);
        const oy: f32 = @floatFromInt(m.y);
        for (p.lines.items) |l| for (l.points, 0..) |a, i| {
            const b = l.points[(i + 1) % l.points.len];
            addEdge(acc, m.w, m.h, .{ .x = a.x - ox, .y = a.y - oy }, .{ .x = b.x - ox, .y = b.y - oy });
        };
        var sum: f32 = 0;
        for (m.cover, acc[0..m.cover.len]) |*out, v| {
            sum += v;
            out.* = @intFromFloat(@min(1, @abs(sum)) * 255 + 0.5);
        }
        return m;
    }

    /// Adds how much of each pixel lies to the right of an edge, as a running difference.
    fn addEdge(acc: []f32, w: u32, h: u32, p0: Point, p1: Point) void {
        if (p0.y == p1.y) return;
        const dir: f32 = if (p0.y < p1.y) 1 else -1;
        const a = if (p0.y < p1.y) p0 else p1;
        const b = if (p0.y < p1.y) p1 else p0;
        const dxdy = (b.x - a.x) / (b.y - a.y);
        var x = a.x;
        var y: usize = @intFromFloat(@max(0, @floor(a.y)));
        const y_end: usize = @min(h, @as(usize, @intFromFloat(@ceil(b.y))));
        while (y < y_end) : (y += 1) {
            const row = y * w;
            const fy: f32 = @floatFromInt(y);
            const dy = @min(fy + 1, b.y) - @max(fy, a.y);
            const xnext = x + dxdy * dy;
            const d = dy * dir;
            const x0 = @min(x, xnext);
            const x1 = @max(x, xnext);
            const x0f = @floor(x0);
            const x0i: usize = @intFromFloat(x0f);
            const x1c = @ceil(x1);
            const x1i: usize = @intFromFloat(x1c);
            if (x1i <= x0i + 1) {
                const mid = 0.5 * (x + xnext) - x0f;
                acc[row + x0i] += d - d * mid;
                acc[row + x0i + 1] += d * mid;
            } else {
                const s = 1 / (x1 - x0);
                const f0 = x0 - x0f;
                const a0 = 0.5 * s * (1 - f0) * (1 - f0);
                const f1 = x1 - x1c + 1;
                const am = 0.5 * s * f1 * f1;
                acc[row + x0i] += d * a0;
                if (x1i == x0i + 2) {
                    acc[row + x0i + 1] += d * (1 - a0 - am);
                } else {
                    const a1 = s * (1.5 - f0);
                    acc[row + x0i + 1] += d * (a1 - a0);
                    for (x0i + 2..x1i - 1) |xi| acc[row + xi] += d * s;
                    const a2 = a1 + @as(f32, @floatFromInt(x1i - x0i - 3)) * s;
                    acc[row + x1i - 1] += d * (1 - a2 - am);
                }
                acc[row + x1i] += d * am;
            }
            x = xnext;
        }
    }

    /// A line of the given width with round ends and corners. `dash` is on and off length.
    pub fn stroke(p: *const Path, width: f32, dash: ?[2]f32) !Mask {
        const r = width / 2;
        const m = try emptyMask(p.bounds(r + 1));
        for (p.lines.items) |l| {
            const n = if (l.closed) l.points.len else l.points.len - 1;
            if (l.points.len == 1) segment(m, l.points[0], l.points[0], r);
            var gone: f32 = 0;
            for (0..n) |i| {
                const a = l.points[i];
                const b = l.points[(i + 1) % l.points.len];
                const pattern = dash orelse {
                    segment(m, a, b, r);
                    continue;
                };
                const len = std.math.hypot(b.x - a.x, b.y - a.y);
                var t: f32 = 0;
                while (t < len) {
                    const phase = @mod(gone + t, pattern[0] + pattern[1]);
                    const on = phase < pattern[0];
                    const step = @max(0.01, @min(len - t, if (on) pattern[0] - phase else pattern[0] + pattern[1] - phase));
                    if (on) segment(m, mix(a, b, t / len), mix(a, b, (t + step) / len), r);
                    t += step;
                }
                gone += len;
            }
        }
        return m;
    }

    fn mix(a: Point, b: Point, t: f32) Point {
        return .{ .x = a.x + (b.x - a.x) * t, .y = a.y + (b.y - a.y) * t };
    }

    fn segment(m: Mask, a: Point, b: Point, r: f32) void {
        const ox: f32 = @floatFromInt(m.x);
        const oy: f32 = @floatFromInt(m.y);
        const reach = r + 1;
        const x0: usize = @intFromFloat(@max(0, @floor(@min(a.x, b.x) - reach - ox)));
        const y0: usize = @intFromFloat(@max(0, @floor(@min(a.y, b.y) - reach - oy)));
        const x1: usize = @min(m.w, @as(usize, @intFromFloat(@max(0, @ceil(@max(a.x, b.x) + reach - ox)))));
        const y1: usize = @min(m.h, @as(usize, @intFromFloat(@max(0, @ceil(@max(a.y, b.y) + reach - oy)))));
        const dx = b.x - a.x;
        const dy = b.y - a.y;
        const len2 = dx * dx + dy * dy;
        for (y0..y1) |y| for (x0..x1) |x| {
            const px = @as(f32, @floatFromInt(x)) + 0.5 + ox - a.x;
            const py = @as(f32, @floatFromInt(y)) + 0.5 + oy - a.y;
            const t = if (len2 == 0) 0 else std.math.clamp((px * dx + py * dy) / len2, 0, 1);
            const dist = std.math.hypot(px - t * dx, py - t * dy);
            const c: u8 = @intFromFloat(std.math.clamp(r - dist + 0.5, 0, 1) * 255);
            const out = &m.cover[y * m.w + x];
            out.* = @max(out.*, c);
        };
    }
};

const Reader = struct {
    d: []const u8,
    i: usize = 0,

    fn more(r: *Reader) bool {
        while (r.i < r.d.len and (r.d[r.i] == ' ' or r.d[r.i] == ',' or r.d[r.i] == '\n')) r.i += 1;
        return r.i < r.d.len;
    }
    fn flag(r: *Reader) !bool {
        if (!r.more()) return error.BadPath;
        defer r.i += 1;
        return r.d[r.i] == '1';
    }
    fn num(r: *Reader) !f32 {
        if (!r.more()) return error.BadPath;
        const from = r.i;
        var dot = false;
        while (r.i < r.d.len) : (r.i += 1) switch (r.d[r.i]) {
            '0'...'9' => {},
            '-', '+' => if (r.i != from) break,
            '.' => if (dot) break else {
                dot = true;
            },
            else => break,
        };
        return std.fmt.parseFloat(f32, r.d[from..r.i]) catch error.BadPath;
    }
};

test "a square covers exactly its area" {
    var p = try Path.parse("M1.5 1h2v3h-2z");
    defer p.deinit();
    const m = try p.fill();
    defer gpa.free(m.cover);
    var sum: f32 = 0;
    for (m.cover) |c| sum += @as(f32, @floatFromInt(c)) / 255;
    try std.testing.expectApproxEqAbs(6, sum, 0.05);
}

test "arcs with packed flags, and a circle's area" {
    var p = try Path.parse("M0 5a5 5 0 1010 0a5 5 0 10-10 0z");
    defer p.deinit();
    const m = try p.fill();
    defer gpa.free(m.cover);
    var sum: f32 = 0;
    for (m.cover) |c| sum += @as(f32, @floatFromInt(c)) / 255;
    try std.testing.expectApproxEqAbs(std.math.pi * 25.0, sum, 0.8);
    try std.testing.expectError(error.BadPath, Path.parse("M0 0 L5"));
}
