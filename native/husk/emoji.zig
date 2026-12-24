//! Quikk's own emoji, drawn for it: every one the picker offers. The rest come from the system. Faces are rounded squares, like
//! the faces of people. Each is a few flat shapes on a field of 32 by 32, laid over each other.
const std = @import("std");
const paths = @import("path.zig");
const gpa = std.heap.c_allocator;

const Layer = struct {
    d: []const u8,
    color: u24,
    /// A line this wide instead of a filled shape.
    line: f32 = 0,
    /// Upside down.
    turned: bool = false,
};
const Emoji = struct { char: u21, layers: []const Layer };

fn oval(comptime x: f32, comptime y: f32, comptime rx: f32, comptime ry: f32) []const u8 {
    return std.fmt.comptimePrint("M{d} {d}a{d} {d} 0 1 0 {d} 0a{d} {d} 0 1 0 {d} 0z", .{ x - rx, y, rx, ry, 2 * rx, rx, ry, -2 * rx });
}
fn dot(comptime x: f32, comptime y: f32, comptime r: f32) []const u8 {
    return oval(x, y, r, r);
}
fn box(comptime x: f32, comptime y: f32, comptime w: f32, comptime h: f32, comptime r: f32) []const u8 {
    return std.fmt.comptimePrint("M{d} {d}h{d}a{d} {d} 0 0 1 {d} {d}v{d}a{d} {d} 0 0 1 {d} {d}h{d}a{d} {d} 0 0 1 {d} {d}v{d}a{d} {d} 0 0 1 {d} {d}z", .{ x + r, y, w - 2 * r, r, r, r, r, h - 2 * r, r, r, -r, r, 2 * r - w, r, r, -r, -r, 2 * r - h, r, r, r, -r });
}
fn fill(d: []const u8, color: u24) Layer {
    return .{ .d = d, .color = color };
}
fn line(d: []const u8, color: u24, thick: f32) Layer {
    return .{ .d = d, .color = color, .line = thick };
}
/// The same, upside down.
fn turned(comptime layers: []const Layer) []const Layer {
    comptime {
        var out: [layers.len]Layer = layers[0..layers.len].*;
        for (&out) |*l| l.turned = true;
        const done = out;
        return &done;
    }
}

const yellow = 0xffd54a;
const shade = 0xf3b42c;
const ink = 0x4b2e1a;
const white = 0xffffff;
const pink = 0xff8fa3;
const red = 0xe8364f;
const blue = 0x4aa8ff;
const gray = 0x8e95a3;
const dark = 0x33363f;
const low = "M2 18v1a11 11 0 0 0 11 11h6a11 11 0 0 0 11-11v-1a11 9 0 0 1-11 9h-6a11 9 0 0 1-11-9z";

fn faceIn(comptime skin: u24, comptime under: u24, comptime rest: []const Layer) []const Layer {
    return comptime &([_]Layer{ fill(box(2, 2, 28, 28, 11), skin), fill(low, under) } ++ rest[0..rest.len].*);
}
fn face(comptime rest: []const Layer) []const Layer {
    return faceIn(yellow, shade, rest);
}
const eyes = [_]Layer{ fill(oval(11, 13.5, 1.9, 2.6), ink), fill(oval(21, 13.5, 1.9, 2.6), ink) };
const glad = line("M8 14.5q3-4.5 6 0M18 14.5q3-4.5 6 0", ink, 2);
const smile = line("M10 20q6 5.5 12 0", ink, 2);
const grin = fill("M9 18.5h14a7 7 0 0 1-14 0z", ink);
const teeth = fill("M10 18.5h12v1.4a1 1 0 0 1-1 1h-10a1 1 0 0 1-1-1z", white);
const cheeks = [_]Layer{ fill(oval(7.5, 18.5, 2.3, 1.6), 0xff9d7a), fill(oval(24.5, 18.5, 2.3, 1.6), 0xff9d7a) };
const low_mouth = line("M11 23q5-4.5 10 0", ink, 2);

fn heart(comptime x: f32, comptime y: f32, comptime s: f32, comptime color: u24) Layer {
    return fill(std.fmt.comptimePrint("M{d} {d}c{d} {d} {d} {d} {d} {d}c0 {d} {d} {d} {d} {d}c{d} {d} {d} {d} {d} {d}c0 {d} {d} {d} {d} {d}z", .{ x, y + 0.9 * s, -0.4 * s, -0.3 * s, -s, -0.7 * s, -s, -1.25 * s, -0.75 * s, 0.75 * s, -0.8 * s, s, -0.1 * s, 0.25 * s, -0.7 * s, s, -0.65 * s, s, 0.1 * s, 0.55 * s, -0.6 * s, 0.95 * s, -s, 1.25 * s }), color);
}
fn star(comptime x: f32, comptime y: f32, comptime s: f32, comptime color: u24) Layer {
    return fill(std.fmt.comptimePrint("M{d} {d}q{d} {d} {d} {d}q{d} {d} {d} {d}q{d} {d} {d} {d}q{d} {d} {d} {d}z", .{ x, y - s, 0.18 * s, 0.82 * s, s, s, -0.82 * s, 0.18 * s, -s, s, -0.18 * s, -0.82 * s, -s, -s, 0.82 * s, -0.18 * s, s, -s }), color);
}

const thumb = [_]Layer{
    fill(box(3, 14, 6.5, 14, 2), blue),
    fill("M10.5 15.5l4.6-10.7c1-2.4 5-1.7 5 1.7c0 2.4-.7 4.6-1.3 6.5h6.7a2.8 2.8 0 0 1 1.7 5a2.7 2.7 0 0 1-.8 4.6a2.6 2.6 0 0 1-1.5 4a2.5 2.5 0 0 1-2.4 2.4h-7.5q-2.8 0-4.5-1.6z", yellow),
    line("M21 18h5.5M20.5 22.5h5.4M20 26.6h4.3", shade, 1.3),
};
const tilted_hand = "M7.4 14.2a2 2 0 0 1 3.4-2l3.6 4.4l-5-8.6a2 2 0 0 1 3.5-2l5 8.4l-2.8-8a2 2 0 0 1 3.8-1.4l3.9 11.4l1-4.6a2 2 0 0 1 4 .8l-1 8.8a9 9 0 0 1-14.4 6.2z";

/// A star with five points, as in flags.
fn five(comptime x: f32, comptime y: f32, comptime r: f32) []const u8 {
    comptime {
        var out: []const u8 = "";
        for (0..10) |i| {
            const a = std.math.pi * (@as(f32, @floatFromInt(i)) / 5 - 0.5);
            const d = if (i % 2 == 0) r else r * 0.5;
            out = out ++ std.fmt.comptimePrint("{s}{d:.2} {d:.2}", .{ if (i == 0) "M" else "L", x + d * @cos(a), y + d * @sin(a) });
        }
        return out ++ "z";
    }
}
fn bigHeart(comptime color: u24, comptime light: u24) []const Layer {
    return comptime &.{ heart(16, 16.5, 13, color), line("M7.5 12a4.5 4.5 0 0 1 3.5-4", light, 2) };
}
const wide = fill("M8 17h16q.5 10-8 10t-8-10z", ink);
const wide_teeth = fill("M9 17h14v1.700q0 1.300-1.500 1.300h-11q-1.500 0-1.500-1.300z", white);
const squeezed = line("M8 11l5 3l-5 3M24 11l-5 3l5 3", ink, 2);
const squint = line("M24 11l-5 3l5 3", ink, 2);
const tongue = fill("M12.500 21.500h7v4.500a3.500 3.500 0 0 1-7 0z", 0xff6b81);
const palm = [_]Layer{
    line("M10.500 17v-10.500M15 16v-13M19.500 16v-12M24 17v-9.500", yellow, 4),
    fill("M8.500 14h17.500v7q0 9-9 9q-5 0-8-4.500l-6-8q-1-2 1-3t3.500 1l1 1.500z", yellow),
    line("M12 21q5-2 8.500 2", shade, 1.4),
};
const pointing = [_]Layer{
    fill(box(9.5, 1.5, 4.8, 15, 2.4), yellow),
    fill(box(7.5, 12, 17, 14, 5), yellow),
    fill("M9 24l-4.500-6q-1.500-2.500.5-3.500t3.500 1.500l2.500 3z", 0xffbf33),
    line("M16 12.500v6M20.300 12.500v5.500", shade, 1.4),
    fill(box(8, 25, 16.5, 5.5, 1.6), blue),
};

const all = blk: {
    @setEvalBranchQuota(100_000_000);
    break :blk drawings();
};
fn drawings() [169]Emoji {
    return .{
        .{ .char = 0x1f44d, .layers = &thumb },
        .{ .char = 0x1f44e, .layers = turned(&thumb) },
        .{ .char = 0x2764, .layers = &.{ heart(16, 16.5, 13, red), line("M7.5 12a4.5 4.5 0 0 1 3.5-4", 0xff8494, 2) } },
        .{ .char = 0x1f525, .layers = &.{
            fill("M17 1.5c1 5 8.5 8.5 8.5 17.5a9.5 9.8 0 0 1-19 0c0-4 2-6.500 3.500-8.500c.5 2 1.300 3 2.500 3.500c-.5-5 1-9.500 4.500-12.500z", 0xff6a2b),
            fill("M16.500 13c.5 3.500 4.500 5 4.500 10a5 5.300 0 0 1-10 0c0-2.500 1.200-3.800 2-5c.5 1 1 1.500 1.700 1.700c-.2-2.500.4-5 1.800-6.700z", 0xffd23f),
        } },
        .{ .char = 0x1f602, .layers = face(&.{ glad, grin, teeth, fill("M6 15.500c-3 3-5 5-3.500 7a2.600 2.600 0 0 0 4.200-.8c.6-1.700 0-3.700-.7-6.200z", blue), fill("M26 15.500c3 3 5 5 3.500 7a2.600 2.600 0 0 1-4.200-.8c-.6-1.700 0-3.700.7-6.200z", blue) }) },
        .{ .char = 0x1f389, .layers = &.{
            fill("M9.500 11.500l11 11l-16.500 6.500a1.200 1.200 0 0 1-1.500-1.500z", 0xffc233),
            line("M7.500 17l7.500 7.500M5.300 22.500l4.500 4.500", 0xe0186c, 2.200),
            fill("M9 12c2-2 6 0 9 3s4.500 7 2.500 8.500s-5.500-.5-8.500-3.500s-4.500-6.500-3-8z", 0xc98a1b),
            line("M17 13q-1.500-5 2-9.500M20.500 17q4-4.500 9-3", blue, 2),
            fill(box(23, 4, 4, 4, 1), red),
            fill(dot(12, 5, 1.8), 0x2fd180),
            fill(dot(27, 21, 1.8), 0xb57bff),
            fill(dot(20.5, 10.5, 1.5), 0xffc233),
            fill(box(25, 25.5, 3, 3, 0.8), 0xffc233),
        } },
        .{ .char = 0x1f440, .layers = &.{ fill(oval(9, 16, 7, 9.5), white), line(oval(9, 16, 6.500, 9), 0xb9bec9, 1), fill(oval(11.5, 17, 3.2, 4.6), dark), fill(oval(23, 16, 7, 9.5), white), line(oval(23, 16, 6.500, 9), 0xb9bec9, 1), fill(oval(25.5, 17, 3.2, 4.6), dark), fill(dot(12.3, 15, 1.1), white), fill(dot(26.3, 15, 1.1), white) } },
        .{ .char = 0x1f64f, .layers = &.{
            fill("M3 25l5-6l5 6l-4.500 5.500z", blue),
            fill("M29 25l-5-6l-5 6l4.500 5.500z", blue),
            fill("M15.700 4a1.900 1.900 0 0 0-3.500-1l-3.200 8.500l-2.500 8.500l5.500 6q3.700-1 3.700-5z", yellow),
            fill("M16.300 4a1.900 1.900 0 0 1 3.500-1l3.200 8.500l2.500 8.500l-5.500 6q-3.700-1-3.700-5z", yellow),
            line("M16 4.500v16.500M12 13.500l-.8 5M20 13.500l.8 5", shade, 1.2),
        } },
        .{ .char = 0x1f600, .layers = face(&(eyes ++ .{ grin, teeth })) },
        .{ .char = 0x1f60a, .layers = face(&(cheeks ++ .{ glad, smile })) },
        .{ .char = 0x1f609, .layers = face(&.{ eyes[0], line("M18 14h6", ink, 2.2), smile }) },
        .{ .char = 0x1f60d, .layers = face(&.{ heart(10, 12.5, 4.6, red), heart(22, 12.5, 4.6, red), grin, teeth }) },
        .{ .char = 0x1f970, .layers = face(&(cheeks ++ .{ glad, smile, heart(26, 6, 4, red), heart(5, 24.5, 3.6, red), heart(27, 25.5, 3, red) })) },
        .{ .char = 0x1f60e, .layers = face(&.{ fill("M4 10h24v2.500l-1.500.8c0 4-2 6.200-5 6.200s-4.500-2.500-4.700-5.500h-1.600c-.2 3-1.700 5.500-4.700 5.500s-5-2.200-5-6.200l-1.500-.8z", dark), line("M8 12.500l3.500 3.500M20 12.500l3.500 3.500", 0x737a89, 1.5), line("M11 23q5 3 10 0", ink, 2) }) },
        .{ .char = 0x1f914, .layers = face(&.{ eyes[0], eyes[1], line("M8 9.500q3-2 5.500-.5M18.500 7.500q3-1.500 5.500.5", ink, 1.7), line("M12.500 20q4-1.500 7.500 0", ink, 2), fill("M7 31c-3-2-3.500-6-.5-8.500l6.500-2.300a1.600 1.600 0 0 1 1 3l-2.500 1.300l4.500.2a1.800 1.800 0 0 1 .3 3.500l-3.500 2.300q-3.200 1.700-5.800.5z", 0xffbf33), line("M11 25l4.500.2M12 28l3.500-.4", 0xc98a1b, 1) }) },
        .{ .char = 0x1f605, .layers = face(&.{ glad, grin, teeth, fill("M25 2c-2.500 3.500-3.500 5-3.500 6.700a3.500 3.500 0 0 0 7 0c0-1.700-1-3.200-3.500-6.700z", blue) }) },
        .{ .char = 0x1f643, .layers = face(turned(&(eyes ++ .{smile}))) },
        .{ .char = 0x1f634, .layers = face(&.{ line("M8 15q3 2.500 6 0M18 15q3 2.500 6 0", ink, 2), fill(oval(16, 22, 2.4, 3), ink), line("M22 2.500h5l-5 5.500h5", blue, 2), line("M27.500 10h3l-3 3.500h3", blue, 1.5) }) },
        .{ .char = 0x1f622, .layers = face(&(eyes ++ .{ low_mouth, line("M8 9.500q2-2 5-1.500M24 9.500q-2-2-5-1.500", ink, 1.5), fill("M10 17c-2 3-3 4.500-3 6a3 3 0 0 0 6 0c0-1.500-1-3-3-6z", blue) })) },
        .{ .char = 0x1f62d, .layers = face(&.{ fill("M8 15h5v15l-5-2z", blue), fill("M19 15h5v13l-5 2z", blue), line("M7.500 14q3 2 6 0M18.500 14q3 2 6 0", ink, 2), fill(oval(16, 22, 3.2, 3.8), ink) }) },
        .{ .char = 0x1f621, .layers = faceIn(0xf4574a, 0xd63a35, &.{ eyes[0], eyes[1], line("M7.500 9l6 2.500M24.500 9l-6 2.500", ink, 2.2), low_mouth }) },
        .{ .char = 0x1f631, .layers = faceIn(yellow, 0x8fb8e8, &.{ fill(dot(10.5, 12.5, 3.7), white), fill(dot(21.5, 12.5, 3.7), white), fill(dot(10.5, 12.5, 1.5), ink), fill(dot(21.5, 12.5, 1.5), ink), fill(oval(16, 22.5, 3, 4.8), ink), fill("M2 17q0-2 1.700-2t2 2l1.300 8q.5 4-2 5.500q-3-2-3-7z", 0xffbf33), fill("M30 17q0-2-1.700-2t-2 2l-1.300 8q-.5 4 2 5.500q3-2 3-7z", 0xffbf33) }) },
        .{ .char = 0x1f92f, .layers = &.{
            fill("M16 1c5 0 8 2 8 4.500c3 .2 4 4-.5 4.700c-2 .3-4 0-4-.700v5h-7v-5c0 .7-2 1-4 .7c-4.500-.7-3.500-4.500-.5-4.700c0-2.500 3-4.500 8-4.500z", 0xff8a3c),
            fill("M16 4c2.500 0 4 1 4 2.500l-2 1v7h-4v-7l-2-1c0-1.500 1.500-2.500 4-2.500z", 0xffd23f),
            fill("M2 14l4-1.500l3 2l3.500-2l3.500 2l3.500-2l3.500 2l3-2l4 1.500v5a11 11 0 0 1-11 11h-6a11 11 0 0 1-11-11z", yellow),
            fill(low, shade),
            fill(oval(11, 18.5, 1.9, 2.3), ink),
            fill(oval(21, 18.5, 1.9, 2.3), ink),
            fill(oval(16, 25, 2.6, 2.6), ink),
        } },
        .{ .char = 0x1f973, .layers = face(&.{ line("M9 15.500q2.500-4 5 0M19 15.500q2.500-4 5 0", ink, 2), fill("M10 6.500l9.500-5.500l2.500 8.500q-6.500 1-12-3z", 0xb57bff), line("M13.500 4.700l1.500 4.200M17 2.700l2 6.700", 0xffe28a, 1.4), fill(dot(20, 1.8, 1.7), red), line("M15 21h6", ink, 2.6), line("M21 21h6q3 0 3 2.500t-2.500 2.200t-1.500-2.200", 0xe0186c, 2), fill(dot(5, 9, 1.4), blue), fill(dot(27, 9, 1.4), 0x2fd180) }) },
        .{ .char = 0x1f91d, .layers = &.{
            fill("M1 9l6-2l4 13l-6 3z", blue),
            fill("M31 9l-6-2l-4 13l6 3z", 0x2fd180),
            fill("M8 9q4-1.500 8 .5q4-2 8-.5l3 9q-3 4-9 8.500q-2 1.500-4 0q-6-4.500-9-8.500z", yellow),
            line("M16 9.500l-4.500 5.500q1.500 2.500 5-.5l7 6M20.500 23.500l-3.500-3M17.500 25.500l-3-2.700", 0xc98a1b, 1.500),
        } },
        .{ .char = 0x1f44b, .layers = &.{ fill(tilted_hand, yellow), line("M13.300 18.500q3.500-1.500 7 .5", shade, 1.4), line("M3 21q1 5 6 7M25 3q4.500 1.500 5.500 6", blue, 2) } },
        .{ .char = 0x1f44f, .layers = &.{
            fill("M12 13a2 2 0 0 1 3.500-1.800l3 3.500l-2.500-6.500a2 2 0 0 1 3.700-1.500l5.500 11q3 7-3 10.500q-6 3-9.500-3z", 0xffbf33),
            fill("M4 17a2 2 0 0 1 3.300-2l3.700 4l-4.500-7.500a2 2 0 0 1 3.400-2l5 7.500l-3-7a2 2 0 0 1 3.600-1.600l6 11.600q2 7-3.500 10q-6 2.500-10-2.500z", yellow),
            line("M10 5.500l-1-3M15 4l.5-3M5.500 8.500l-2.500-2", blue, 1.8),
        } },
        .{ .char = 0x1f4aa, .layers = &.{ fill("M4 27c-2-7 0-15 4-21q1-3 4-3h4a3 3 0 0 1 1 5.500l-4 1.500l-.5 6.500q3-4 8-4q8 .5 9 8q0 7.500-8 8.500q-9 1.500-17.500-2z", yellow), line("M12.500 16.500q-1.500 2.500-1 5M12 8.500l3.500-1.500", 0xc98a1b, 1.5), line("M22 16.500q3 1 3 4", shade, 1.5) } },
        .{ .char = 0x1fae1, .layers = face(&.{ eyes[0], eyes[1], line("M12 21.500h8", ink, 2), fill("M31 24l-5.500 4l-4-13l-9.500-5.500a1.700 1.700 0 0 1 1.700-3l10 4.500q2.300 1.200 3.300 4z", 0xffbf33), line("M13.500 8.500l9.500 5", 0xc98a1b, 1) }) },
        .{ .char = 0x1f937, .layers = &.{
            fill("M7 31q-1-11 9-11t9 11z", 0x8a63d2),
            line("M8 27l-4-7.500M24 27l4-7.500", 0x8a63d2, 4),
            fill("M1 17.500q0-2 2-1.500l4 1.500q1.500 2-1 3q-4 .5-5-3z", yellow),
            fill("M31 17.500q0-2-2-1.500l-4 1.500q-1.500 2 1 3q4 .5 5-3z", yellow),
            fill(box(9, 3, 14, 15, 5.5), yellow),
            fill("M9 10q-1-9 7-9t7 9q-3-3.500-7-3.500t-7 3.500z", 0x7a4a2a),
            fill(dot(13, 11, 1.2), ink),
            fill(dot(19, 11, 1.2), ink),
            line("M13.500 15h5", ink, 1.4),
        } },
        .{ .char = 0x1f4af, .layers = &.{ line("M4 9.500l3-3v12", red, 2.700), line(oval(14, 11.5, 3.1, 5), red, 2.700), line(oval(24, 10, 3.1, 5), red, 2.700), line("M4 25.500q11-4 23-5M9 29.500q7-2.500 14-3", red, 2.300) } },
        .{ .char = 0x2705, .layers = &.{ fill(box(2, 2, 28, 28, 8), 0x27b567), line("M9 16.500l5 5l9.500-11", white, 3.6) } },
        .{ .char = 0x274c, .layers = &.{line("M7 7l18 18M25 7l-18 18", red, 5.5)} },
        .{ .char = 0x26a1, .layers = &.{ fill("M19 1.500l-13 16.500h8l-2.500 12.500l14-17.500h-8.500z", 0xffb921), fill("M17 6l-7.500 10h7l-2 8l7.500-9.500h-7z", 0xffe07a) } },
        .{ .char = 0x2728, .layers = &.{ star(13, 17, 12, 0xffc233), star(25.5, 7, 5.8, 0xffd96b), star(25.5, 25.5, 4.8, 0xffd96b) } },
        .{ .char = 0x1f30a, .layers = &.{ fill("M1 30c0-16 7-25 17-25c7 0 11 4.500 10 10c-2-4-7-5-9-1.500c-2.500 5 3 9.500 12 9.500v5q0 2-2 2z", 0x2f8fe8), fill("M1 30q2-6 8-6.500q5 0 8 3q5 2.500 14 .5v1q0 2-2 2z", 0x8fd0ff), line("M8 16q3-7.500 10-8q5 0 7 3", white, 2.4) } },
        .{ .char = 0x1f327, .layers = &.{ fill("M8.500 20a6.500 6.500 0 0 1-.5-13a8.500 8.500 0 0 1 16-1a7 7 0 0 1 0 14z", 0xb4bccb), fill("M2 14.500a6.500 6.500 0 0 0 6.500 5.500h15.500a7 7 0 0 0 6.900-6a9 6 0 0 1-7.400 3h-14a9 7 0 0 1-7.500-2.500z", 0x97a1b4), line("M9 23.500l-1.500 5M16 23.500l-1.500 5M23 23.500l-1.500 5", blue, 2.4) } },
        .{ .char = 0x2600, .layers = &.{ line("M16 1.500v4M16 26.500v4M1.500 16h4M26.500 16h4M5.700 5.700l2.900 2.900M23.400 23.400l2.900 2.900M26.300 5.700l-2.900 2.900M8.600 23.400l-2.900 2.900", 0xffae1f, 2.8), fill(dot(16, 16, 8), 0xffcb3d) } },
        .{ .char = 0x1f319, .layers = &.{ fill("M20 2a14 14 0 1 0 10 19.500a11.500 11.500 0 0 1-10-19.500z", 0xffce4f), fill(dot(11, 20, 1.8), 0xecb02e), fill(dot(9.5, 13, 1.3), 0xecb02e), star(26, 9, 4, 0xffe28a) } },
        .{ .char = 0x1f332, .layers = &.{ fill(box(13.5, 24, 5, 7, 1.2), 0x8a5a33), fill("M16 12l11 13q.5 1.500-1 1.500h-20q-1.500 0-1-1.500z", 0x1f8a4c), fill("M16 6.500l9 11q.5 1.500-1 1.500h-16q-1.500 0-1-1.500z", 0x27a35b), fill("M16 1l7 9.500q.4 1.500-1 1.500h-12q-1.400 0-1-1.500z", 0x34bd6d) } },
        .{ .char = 0x26f0, .layers = &.{ fill("M12 28l9-15q1-1.500 2 0l8 13q.8 2-1 2z", 0x6d7686), fill("M1 26l11.500-20q1.500-2 3 0l12 20q.8 2-1 2h-24.500q-1.800 0-1-2z", 0x8a93a5), fill("M8.600 12.800l3.900-6.800q1.500-2 3 0l4.100 6.900l-2.600 2l-2.700-2.300l-2.800 2.400z", white), fill("M1 26q7-3 14-1t16-.5l.2 1.500q0 2-1.200 2h-28q-1.800 0-1-2z", 0x3da866) } },
        .{ .char = 0x1f415, .layers = &.{
            line("M5 17q-4-2-2.500-6", 0xb9783f, 3),
            fill("M4 17q0-3 4-3h13l1 9v7h-3.500v-6h-7l-1.500 6h-3.500v-6q-2.500-2-2.500-7z", 0xc98a4b),
            fill("M18 6q2-3 6-3q4 .5 4.500 4l2 1.500q1.500 1 .5 3q-1 2-4 2h-2l-1 5h-6z", 0xc98a4b),
            fill("M19 4q-3 .5-3 5q0 4 2 4.500q2.500-1 3-4.500q.3-4-2-5z", 0x8f5a2c),
            fill(dot(25, 7.5, 1.1), ink),
            fill(oval(30, 9.3, 1.4, 1.1), ink),
            line("M18.500 16.500q3 1.500 5.500.5", red, 2),
        } },
        .{ .char = 0x1f408, .layers = &.{
            line("M6 24q-5-1-4-7q.5-3 2.500-3", 0x7a8294, 2.6),
            fill("M5 23q0-7 7-7.500h8l3 5v9.500h-3v-5.500h-7l-1.500 5.500h-3v-5q-3.500-.5-3.500-2z", 0x8e95a3),
            fill("M16 4.500q0-1.500 1.500-.8l3.500 2.300h3.500l3.500-2.300q1.500-.7 1.500.8v8q0 5.500-6.700 5.500t-6.800-5.500z", 0x9da4b3),
            fill(oval(20.3, 10.5, 1.1, 1.6), ink),
            fill(oval(25.3, 10.5, 1.1, 1.6), ink),
            fill("M21.800 13h2l-1 1.200z", pink),
            line("M12 16v3M15.500 16v3", 0x6d7484, 1.6),
        } },
        .{ .char = 0x1f438, .layers = &.{
            fill(dot(9, 8, 6), 0x4fbf5b),
            fill(dot(23, 8, 6), 0x4fbf5b),
            fill(box(2, 8, 28, 21, 10), 0x4fbf5b),
            fill(dot(9, 8, 4), white),
            fill(dot(23, 8, 4), white),
            fill(dot(9.5, 8.3, 2.1), ink),
            fill(dot(22.5, 8.3, 2.1), ink),
            line("M7 19q9 6.500 18 0", 0x1f6b35, 2),
            fill(dot(14, 14.5, 0.8), 0x1f6b35),
            fill(dot(18, 14.5, 0.8), 0x1f6b35),
        } },
        .{ .char = 0x2615, .layers = &.{ line("M23 14h2.500a4 4 0 0 1 0 8h-3", 0xd7dbe4, 2.6), fill("M4 11h20v9q0 8-8 8h-4q-8 0-8-8z", 0xeef0f5), fill(oval(14, 11, 10, 2.8), 0xd7dbe4), fill(oval(14, 11, 8.3, 1.9), 0x7a4a2a), line("M10 6.500q-2-2 0-4.500M15.500 6.500q-2-2 0-4.500", 0xa9b0bf, 1.7), line("M4 30h20", 0xd7dbe4, 2) } },
        .{ .char = 0x1f355, .layers = &.{ fill("M3 8q13-9 26 0l-11.500 21.500q-1.500 2-3 0z", 0xffcf55), line("M4 7.500q12-7.500 24 0", 0xd18a3c, 4.2), fill(dot(12, 14, 2.6), 0xe2453c), fill(dot(20, 13, 2.6), 0xe2453c), fill(dot(16, 21.5, 2.4), 0xe2453c), line("M15.500 15.500l1.500 1.500M12.500 19l-.5-1.500", 0x2f9e55, 1.4) } },
        .{ .char = 0x1f36a, .layers = &.{ fill("M16 2a14 14 0 1 0 14 14a4.500 4.500 0 0 1-5.500-4a4.500 4.500 0 0 1-5-5a4.500 4.500 0 0 1-3.500-5z", 0xd59a55), fill(dot(10, 11, 2.1), 0x6b3f22), fill(dot(9, 20, 1.9), 0x6b3f22), fill(dot(16.5, 15.5, 2.1), 0x6b3f22), fill(dot(17, 24, 2.1), 0x6b3f22), fill(dot(24, 20, 1.9), 0x6b3f22), fill(dot(13, 5.8, 1.2), 0x6b3f22), fill(dot(27, 6, 1.4), 0xd59a55) } },
        .{ .char = 0x1f34e, .layers = &.{ fill("M16 9c-3-2.500-13-2-13 8c0 7 4.500 13 8.500 13c2 0 2.700-1 4.500-1s2.500 1 4.500 1c4 0 8.500-6 8.500-13c0-10-10-10.500-13-8z", red), line("M16 9.500q0-4.500 2.500-7", 0x7a4a2a, 2), fill("M18 6.500q2-5 8-4.500q-1.500 5.500-8 4.500z", 0x3da866), line("M7 15q.5-3 3.500-3.500", 0xff8494, 2) } },
        .{ .char = 0x1f39b, .layers = &.{ fill(box(2, 3, 28, 26, 5), 0x4a5060), fill(dot(9.5, 11, 4), 0xdfe3ec), fill(dot(22.5, 11, 4), 0xdfe3ec), line("M9.500 11l-1.800-2.800M22.500 11l2.500-2", 0xe0186c, 1.8), line("M8 19v7M16 19v7M24 19v7", 0x23262f, 2), fill(box(5.7, 20, 4.6, 2.8, 1), 0xdfe3ec), fill(box(13.7, 23, 4.6, 2.8, 1), 0xdfe3ec), fill(box(21.7, 18.7, 4.6, 2.8, 1), 0xdfe3ec) } },
        .{ .char = 0x1f3b9, .layers = &.{ fill(box(2, 5, 28, 22, 3), dark), fill(box(4, 9, 24, 16, 1.2), white), line("M10 10v15M16 10v15M22 10v15", 0xb9bec9, 1), fill(box(8, 9, 4, 9.5, 0.8), dark), fill(box(14, 9, 4, 9.5, 0.8), dark), fill(box(20, 9, 4, 9.5, 0.8), dark), line("M4 7h24", 0xe0186c, 1.4) } },
        .{ .char = 0x1f3a7, .layers = &.{ line("M5 21v-5a11 11 0 0 1 22 0v5", 0x5a6172, 3), fill(box(2, 17, 8, 12, 3.4), dark), fill(box(22, 17, 8, 12, 3.4), dark), fill(box(7, 18, 4, 10, 1.8), 0xe0186c), fill(box(21, 18, 4, 10, 1.8), 0xe0186c) } },
        .{ .char = 0x1f3ae, .layers = &.{ fill("M9 7h14q5 0 6.500 7l1.300 8q.5 5-3.500 5q-2.500 0-4.500-3.500l-1.300-2.500h-11l-1.300 2.500q-2 3.500-4.500 3.500q-4 0-3.500-5l1.300-8q1.500-7 6.500-7z", 0x5a6172), line("M7.500 14h6M10.500 11v6", 0xeef0f5, 2.3), fill(dot(21, 16, 1.6), 0x2fd180), fill(dot(24.5, 13, 1.6), 0xff5a6e), fill(dot(16, 12, 1), 0xffd23f) } },
        .{ .char = 0x1f3a8, .layers = &.{ fill("M16 3c8.500 0 14 5 14 11.500c0 5-3.500 7-7.500 7c-3 0-4.500 1.200-4 3.500c.5 2.500-.5 4-3 4c-7.500 0-13.500-5.500-13.500-13s6-13 14-13z", 0xc98a4b), fill(dot(9, 12, 2.4), red), fill(dot(15.5, 8, 2.4), 0xffd23f), fill(dot(22.5, 10, 2.4), 0x2fd180), fill(dot(8, 19.5, 2.4), blue), fill(dot(24, 16.5, 1.9), 0xb57bff), fill(dot(13.5, 24, 1.8), 0x8a5a2c) } },
        .{ .char = 0x1f41b, .layers = &.{
            line("M24 8q0-4 3-5.500M20.500 7.500q-1-3.500 1-6", 0x3f7f3a, 1.7),
            line("M6 26v3.500M11.500 26v3.500M17 24v3.500", 0x3f7f3a, 1.8),
            fill(dot(5.5, 22, 4.5), 0x4faa48),
            fill(dot(11, 21.5, 5), 0x7ccc5b),
            fill(dot(16.5, 19, 5.2), 0x4faa48),
            fill(dot(22.5, 13.5, 7), 0x8fdc6a),
            fill(dot(21.5, 12.5, 1.3), ink),
            fill(dot(26.5, 12.5, 1.3), ink),
            line("M22 16.500q2 1.700 4 0", ink, 1.4),
        } },
        .{ .char = 0x1f6e0, .layers = &.{
            line("M25.500 26.500l-14-14", 0x97a1b4, 4),
            fill("M4 6l4.500 1l1-1l-1-4.500q5-1 6.500 3t-2 7t-7 2t-2-7.500z", 0x97a1b4),
            line("M6.500 26.500l12-12", 0xc77b3a, 4.4),
            fill("M15 9l6-6q4 0 6 2.500l-2 2l1.500 1.500l2-.5l2 2l-5 5l-2-2l.3-2l-1.300-1l-2.500 2.500z", 0x5a6172),
        } },
        .{ .char = 0x1f680, .layers = &.{
            fill("M9 19l-5.500 1.500q0-6 6.500-8z", red),
            fill("M13 23l-1.500 5.500q6 0 8-6.500z", red),
            fill("M8 20l4 4q-2.500 5-10 6q1-7.500 6-10z", 0xffa62b),
            fill("M8.500 21.500l2 2q-1.500 2.500-5 3q.5-3.500 3-5z", 0xffe07a),
            fill("M30 2q1 12-14 22.500l-8.500-8.500q10.500-15 22.500-14z", 0xe6e9f1),
            fill("M30 2q.3 4.500-2 9q-5-2-7-7q4.500-2.200 9-2z", red),
            fill(dot(18.5, 13.5, 3.4), 0x5a6172),
            fill(dot(18.5, 13.5, 2.1), 0x8fd0ff),
        } },
        // Faces.
        .{ .char = 0x1f603, .layers = face(&(eyes ++ .{ wide, wide_teeth })) },
        .{ .char = 0x1f604, .layers = face(&.{ glad, wide, wide_teeth }) },
        .{ .char = 0x1f601, .layers = face(&.{ glad, fill("M8.5 18h15a7.5 7.5 0 0 1-15 0z", white), line("M8.5 18h15a7.5 7.5 0 0 1-15 0zM9.5 21h13M13 18v6.5M16 18v7M19 18v6.5", ink, 1.3) }) },
        .{ .char = 0x1f606, .layers = face(&.{ squeezed, wide, wide_teeth }) },
        .{ .char = 0x1f923, .layers = face(&.{ squeezed, wide, wide_teeth, fill("M1.5 17c0-3 3.500-3.500 6-3c0 3-1 6-3.500 6q-2.500 0-2.500-3z", blue), fill("M30.500 17c0-3-3.500-3.500-6-3c0 3 1 6 3.500 6q2.500 0 2.500-3z", blue) }) },
        .{ .char = 0x1f642, .layers = face(&(eyes ++ .{line("M11 20.500q5 3.500 10 0", ink, 2)})) },
        .{ .char = 0x1f972, .layers = face(&(eyes ++ .{ smile, line("M8 9.500q2-2 5-1.500M24 9.500q-2-2-5-1.500", ink, 1.5), fill("M8.500 16.500c-1.500 2.300-2.200 3.400-2.200 4.600a2.200 2.200 0 0 0 4.400 0c0-1.200-.7-2.300-2.200-4.600z", blue) })) },
        .{ .char = 0x1f607, .layers = face(&.{ glad, smile, line(oval(16, 4.5, 9, 2.7), 0x57c7ff, 2.2) }) },
        .{ .char = 0x1f618, .layers = face(&.{ eyes[0], line("M18 14q3-2.500 6 0", ink, 2), line("M15 18q3.500 0 2 2.200q-.6.8-1.500.8q3.500 0 2 2.500q-.8 1-2.500 1", ink, 1.7), heart(25.5, 21.5, 4.5, red) }) },
        .{ .char = 0x1f60b, .layers = face(&.{ glad, smile, fill("M16.500 22.500q4.500-.5 6-3q3.500 2 1.500 5t-5 1.500t-2.500-3.500z", 0xff6b81) }) },
        .{ .char = 0x1f61b, .layers = face(&(eyes ++ .{ grin, tongue })) },
        .{ .char = 0x1f61c, .layers = face(&.{ eyes[0], squint, grin, tongue }) },
        .{ .char = 0x1f92a, .layers = face(&.{ fill(dot(10, 12.5, 4.4), white), line(dot(10, 12.5, 4.4), ink, 1.2), fill(dot(11.3, 13.5, 1.7), ink), fill(dot(22.5, 12.5, 3), white), line(dot(22.5, 12.5, 3), ink, 1.2), fill(dot(22, 11.8, 1.3), ink), grin, tongue }) },
        .{ .char = 0x1f929, .layers = face(&.{ fill(five(9.8, 12.3, 5.2), 0xff7a2b), fill(five(22.2, 12.3, 5.2), 0xff7a2b), wide, wide_teeth }) },
        .{ .char = 0x1f917, .layers = face(&(cheeks ++ .{ glad, smile, fill("M2.500 30q-1.500-5 2-6.500q1-3 3-1.500q2-1.500 3 .5q2 0 1.500 2.500q1.500 5-4 6q-4 1-5.500-1z", 0xffbf33), fill("M29.500 30q1.500-5-2-6.500q-1-3-3-1.500q-2-1.500-3 .5q-2 0-1.500 2.500q-1.500 5 4 6q4 1 5.500-1z", 0xffbf33) })) },
        .{ .char = 0x1f92b, .layers = face(&(eyes ++ .{ line("M12 20.500h8", ink, 2), fill("M14.200 17a1.800 1.800 0 0 1 3.600 0v6h4q2 0 2 3t-3 5h-6q-4-1-4-5t3.400-4z", 0xffbf33), line("M14.500 24.500h6", 0xc98a1b, 1.1) })) },
        .{ .char = 0x1f910, .layers = face(&(eyes ++ .{ line("M8 21h16", 0x8e95a3, 3.2), line("M9 21h14", white, 1), fill(box(22, 20, 3.4, 6.5, 1.4), 0x5a6172) })) },
        .{ .char = 0x1f610, .layers = face(&(eyes ++ .{line("M11 21h10", ink, 2)})) },
        .{ .char = 0x1f611, .layers = face(&.{line("M8 14h6M18 14h6M11 21h10", ink, 2)}) },
        .{ .char = 0x1f636, .layers = face(&eyes) },
        .{ .char = 0x1f60f, .layers = face(&.{ line("M8 11.500h6M18 11.500h6", ink, 1.6), fill(oval(12.5, 14, 1.6, 2), ink), fill(oval(22.5, 14, 1.6, 2), ink), line("M12 21.500q6 1.500 9.500-3", ink, 2) }) },
        .{ .char = 0x1f612, .layers = face(&.{ line("M8 11.500h6M18 11.500h6", ink, 1.6), fill(oval(9.5, 14, 1.6, 2), ink), fill(oval(19.5, 14, 1.6, 2), ink), low_mouth }) },
        .{ .char = 0x1f644, .layers = face(&.{ fill(dot(10.5, 13, 3.9), white), fill(dot(21.5, 13, 3.9), white), fill(dot(10.5, 10.8, 1.7), ink), fill(dot(21.5, 10.8, 1.7), ink), line("M11.500 22q4.500-1.500 9 0", ink, 2) }) },
        .{ .char = 0x1f62c, .layers = face(&(eyes ++ .{ fill(box(8, 18, 16, 7, 3), white), line(box(8, 18, 16, 7, 3), ink, 1.4), line("M8.500 21.500h15M12 18.500v6M16 18.500v6M20 18.500v6", ink, 1) })) },
        .{ .char = 0x1f614, .layers = face(&.{ line("M8 14.500q3 2.500 6 0M18 14.500q3 2.500 6 0", ink, 2), line("M8 10.500q3-.3 5-2.500M24 10.500q-3-.3-5-2.500", ink, 1.5), low_mouth }) },
        .{ .char = 0x1f924, .layers = face(&.{ line("M8 14.500q3-3 6 0M18 14.500q3-3 6 0", ink, 2), line("M10 20q6 4 12 0", ink, 2), fill("M21 20.500c-1.700 2.700-2.500 4-2.500 5.500a2.500 2.500 0 0 0 5 0c0-1.500-.8-2.800-2.500-5.500z", blue) }) },
        .{ .char = 0x1f637, .layers = face(&.{ line("M2.500 17l6 1.500M29.500 17l-6 1.500", 0xd7dbe4, 1.6), eyes[0], eyes[1], fill("M7.500 18q8.500-3 17 0v6q-2 5-8.500 5t-8.500-5z", 0xe6eef8), line("M11 21h10M11.500 24.500h9", 0xa9bccf, 1.3) }) },
        .{ .char = 0x1f922, .layers = faceIn(0x9ccf5a, 0x78ab3c, &.{ line("M8 14.500q3-2.500 6 0M18 14.500q3-2.500 6 0", ink, 2), line("M9.500 22q2-3 4.300-.5t4.400 0t4.300.5", ink, 2) }) },
        .{ .char = 0x1f92e, .layers = faceIn(0xc5d85c, 0x9fb23c, &.{ squeezed, fill(oval(16, 21, 5, 3.6), ink), fill("M12.500 21h7l1.500 9q-5 2-10 0z", 0x4faa48) }) },
        .{ .char = 0x1f975, .layers = faceIn(0xf4664a, 0xd6452f, &(eyes ++ .{ grin, tongue, fill("M25.500 3c-2 2.800-2.800 4-2.800 5.400a2.800 2.800 0 0 0 5.600 0c0-1.400-.8-2.600-2.800-5.400z", blue), fill("M5 18c-1.500 2-2.200 3-2.200 4a2.200 2.200 0 0 0 4.400 0c0-1-.7-2-2.200-4z", blue) })) },
        .{ .char = 0x1f976, .layers = faceIn(0x7cc4f5, 0x55a0dd, &(eyes ++ .{ fill(box(9, 18, 14, 6, 2), white), line(box(9, 18, 14, 6, 2), ink, 1.3), line("M12.500 18v6M16 18v6M19.500 18v6", ink, 1), fill("M2 23l2.500 7l2-5l2 6l2-3l2 3h7l2-3l2 3l2-6l2 5l2.500-7q-2 7-10 8h-8q-8-1-10-8z", white) })) },
        .{ .char = 0x1f974, .layers = face(&.{ line("M7.500 10l6 1M18.500 8.500l5.500-1.500", ink, 1.7), eyes[0], line("M18 14.500h6", ink, 2), line("M9.500 21.500q2.200-3 4.300 0t4.400 0t4.300-.5", ink, 2) }) },
        .{ .char = 0x1f635, .layers = face(&.{ line("M8 11l5 5M13 11l-5 5M19 11l5 5M24 11l-5 5", ink, 2), fill(oval(16, 22.5, 3, 3.2), ink) }) },
        .{ .char = 0x1f615, .layers = face(&(eyes ++ .{line("M11 22.500q5-3.500 10-1.500", ink, 2)})) },
        .{ .char = 0x1f61f, .layers = face(&(eyes ++ .{ low_mouth, line("M7.500 10q3-.3 5-2.300M24.500 10q-3-.3-5-2.300", ink, 1.5) })) },
        .{ .char = 0x1f641, .layers = face(&(eyes ++ .{low_mouth})) },
        .{ .char = 0x2639, .layers = face(&(eyes ++ .{line("M9.500 24q6.500-6.500 13 0", ink, 2)})) },
        .{ .char = 0x1f62e, .layers = face(&(eyes ++ .{fill(oval(16, 22, 2.8, 3.4), ink)})) },
        .{ .char = 0x1f632, .layers = face(&.{ eyes[0], eyes[1], line("M8 8.500q2.500-2 5.500-.5M18.500 8q3-1.500 5.500.5", ink, 1.5), fill(oval(16, 22, 4.2, 4.6), ink), fill("M12.700 19.200h6.600q-1-1.800-3.300-1.800t-3.300 1.800z", white) }) },
        .{ .char = 0x1f633, .layers = face(&.{ fill(oval(8, 20, 3.4, 2.1), 0xff8a70), fill(oval(24, 20, 3.4, 2.1), 0xff8a70), fill(dot(10.5, 13, 3.9), white), fill(dot(21.5, 13, 3.9), white), fill(dot(10.5, 13, 1.9), ink), fill(dot(21.5, 13, 1.9), ink), line("M13 23h6", ink, 2) }) },
        .{ .char = 0x1f97a, .layers = face(&.{ fill(dot(10, 14.5, 4.2), ink), fill(dot(22, 14.5, 4.2), ink), fill(dot(8.7, 13, 1.5), white), fill(dot(20.7, 13, 1.5), white), fill(dot(11.5, 16.5, 0.9), white), fill(dot(23.5, 16.5, 0.9), white), line("M7 8.500q3-.2 5-2.200M25 8.500q-3-.2-5-2.200", ink, 1.5), line("M13.500 23.500q2.500-2 5 0", ink, 1.8) }) },
        .{ .char = 0x1f628, .layers = faceIn(yellow, 0x8fb8e8, &(eyes ++ .{ fill(oval(16, 22.5, 3.6, 3), ink), line("M7.500 9.500q3-.3 5-2.300M24.500 9.500q-3-.3-5-2.300", ink, 1.5) })) },
        .{ .char = 0x1f630, .layers = faceIn(yellow, 0x8fb8e8, &(eyes ++ .{ low_mouth, line("M7.500 9.500q3-.3 5-2.300M24.500 9.500q-3-.3-5-2.300", ink, 1.5), fill("M4.500 11c-1.700 2.500-2.500 3.700-2.500 5a2.500 2.500 0 0 0 5 0c0-1.300-.8-2.500-2.500-5z", blue) })) },
        .{ .char = 0x1f625, .layers = face(&(eyes ++ .{ low_mouth, line("M7.500 9.500q3-.3 5-2.300M24.500 9.500q-3-.3-5-2.300", ink, 1.5), fill("M24 17.500c-1.700 2.500-2.500 3.700-2.500 5a2.500 2.500 0 0 0 5 0c0-1.300-.8-2.500-2.500-5z", blue) })) },
        .{ .char = 0x1f613, .layers = face(&.{ line("M8 14.500q3 2.500 6 0M18 14.500q3 2.500 6 0", ink, 2), low_mouth, fill("M6 5c-2 2.800-2.800 4-2.800 5.400a2.800 2.800 0 0 0 5.600 0c0-1.400-.8-2.600-2.800-5.400z", blue) }) },
        .{ .char = 0x1f629, .layers = face(&.{ line("M8 12.500q4 .5 5.500 3.500M24 12.500q-4 .5-5.500 3.500", ink, 2), fill("M9.500 25q0-6 6.500-6t6.500 6q-6.500-2.500-13 0z", ink) }) },
        .{ .char = 0x1f62b, .layers = face(&.{ squeezed, fill("M9.500 25q0-7 6.500-7t6.500 7q-6.500-1.500-13 0z", ink) }) },
        .{ .char = 0x1f624, .layers = face(&.{ line("M8 14.500q3 2.500 6 0M18 14.500q3 2.500 6 0", ink, 2), line("M7.500 10l5.500 2M24.500 10l-5.500 2", ink, 1.8), line("M12 21q4-2.500 8 0", ink, 2), fill("M12.500 23q-4-.5-6 1t-5 1q0 3.500 3.500 3.500q1 2 3.500 1q3-1 4-6.500z", 0xe6eef8), fill("M19.500 23q4-.5 6 1t5 1q0 3.500-3.500 3.500q-1 2-3.500 1q-3-1-4-6.500z", 0xe6eef8) }) },
        .{ .char = 0x1f620, .layers = face(&.{ eyes[0], eyes[1], line("M7.500 9l6 2.500M24.500 9l-6 2.500", ink, 2.2), low_mouth }) },
        .{ .char = 0x1f92c, .layers = faceIn(0xf4574a, 0xd63a35, &.{ eyes[0], eyes[1], line("M7.500 9l6 2.500M24.500 9l-6 2.500", ink, 2.2), fill(box(5, 18.5, 22, 7.5, 2), dark), line("M8 20.500l3 3.500M11 20.500l-3 3.500M14.500 20.300v3M14.500 24.500v.1M18 21.500h3.500M18 23.500h3.500M24 20.500v3.500", white, 1.2) }) },
        .{ .char = 0x1f608, .layers = &.{ fill("M4 11q-4-5-2-10q3 4 8 4zM28 11q4-5 2-10q-3 4-8 4z", 0x6a3fb0), fill(box(3, 4, 26, 26, 10), 0x9b6be0), fill("M3 18v2a10 10 0 0 0 10 10h6a10 10 0 0 0 10-10v-2a10 9 0 0 1-10 8h-6a10 9 0 0 1-10-8z", 0x7d4cc6), line("M8 11l5.500 2.500M24 11l-5.500 2.500", 0x2b1545, 2), fill(oval(11.5, 15.5, 1.8, 2.2), 0x2b1545), fill(oval(20.5, 15.5, 1.8, 2.2), 0x2b1545), line("M10 21q6 5 12 0", 0x2b1545, 2) } },
        .{ .char = 0x1f921, .layers = &.{ fill(dot(5, 11, 5), red), fill(dot(27, 11, 5), red), fill(box(4, 3, 24, 27, 11), 0xfdf0e2), fill("M9 9.500l2-3l2 3v8l-2 2.500l-2-2.500zM19 9.500l2-3l2 3v8l-2 2.500l-2-2.500z", 0x8fd0ff), fill(oval(11, 13, 1.7, 2.3), ink), fill(oval(21, 13, 1.7, 2.3), ink), fill(dot(16, 17.5, 3), red), fill("M8 20.500q8 4 16 0q-.5 7-8 7t-8-7z", red), line("M10.500 23q5.500 2.500 11 0", white, 1.6) } },
        .{ .char = 0x1f913, .layers = face(&.{ line("M13.500 13.500h5M5.500 12h-2.500M26.500 12h2.500", dark, 1.6), fill(dot(9.7, 13.5, 4.5), white), fill(dot(22.3, 13.5, 4.5), white), line(dot(9.7, 13.5, 4.5), dark, 1.7), line(dot(22.3, 13.5, 4.5), dark, 1.7), fill(oval(10, 13.7, 1.6, 2.1), ink), fill(oval(22, 13.7, 1.6, 2.1), ink), line("M10 21q6 4.500 12 0", ink, 2), fill(box(13.5, 22.3, 5, 3.4, 0.8), white) }) },
        .{ .char = 0x1f480, .layers = &.{ fill("M16 2c8 0 13 5 13 12c0 4-1.500 6.500-4.500 8l-.5 5q-.3 3-3 3h-10q-2.700 0-3-3l-.5-5c-3-1.500-4.500-4-4.500-8c0-7 5-12 13-12z", 0xe9ecf3), fill(oval(10.5, 14.5, 3.6, 4), dark), fill(oval(21.5, 14.5, 3.6, 4), dark), fill("M16 18.500l2 3.500h-4z", dark), line("M12.500 25.500v4M16 25.500v4M19.500 25.500v4", 0x9aa2b3, 1.4) } },
        .{ .char = 0x1f4a9, .layers = &.{ fill("M15 1.500q6 1.500 5 7q4.500 1 3.500 6q5 1.500 4 6q3.500 2 2 6q-1 3.500-5 3.500h-17q-4 0-5-3.500q-1.500-4 2-6q-1-4.500 4-6q-1-5 3.500-6q3.500-2 3-7z", 0x8d5a35), line("M10.500 14.500q6 2 11-.5M7.500 21q9 2.500 17 0", 0x70432a, 1.4), fill(oval(12, 17.5, 2.1, 2.6), white), fill(oval(20, 17.5, 2.1, 2.6), white), fill(dot(12.3, 18, 1.1), ink), fill(dot(19.7, 18, 1.1), ink), fill("M11 23.500q5 1.500 10 0q-1 4-5 4t-5-4z", white) } },
        .{ .char = 0x1f47b, .layers = &.{ fill("M4 28v-14q0-12 12-12t12 12v14q-1 2.500-3 .5t-3.500 0t-3 0t-2.500 0t-3 0t-3 0t-3 0t-3-.5z", 0xeef1f8), fill(oval(11.5, 13, 2.1, 3), dark), fill(oval(20.5, 13, 2.1, 3), dark), fill(oval(16, 20.5, 2.6, 3.4), dark), fill(oval(8, 18, 1.8, 1.2), pink), fill(oval(24, 18, 1.8, 1.2), pink) } },
        .{ .char = 0x1f47d, .layers = &.{ fill("M16 1.500c8.500 0 12.500 5.500 12.500 11.500c0 7.500-7.500 17.500-12.500 17.500s-12.500-10-12.500-17.500c0-6 4-11.500 12.500-11.500z", 0xa9dba0), fill("M6 12q6 0 8 7q-7 1-8-7zM26 12q-6 0-8 7q7 1 8-7z", dark), line("M13.500 25q2.500 1.500 5 0", 0x4d7f48, 1.6) } },
        .{ .char = 0x1f916, .layers = &.{ line("M16 2.500v5", 0x8e95a3, 2), fill(dot(16, 3, 2.3), red), fill(box(1, 13, 4, 9, 1.6), 0x6d7686), fill(box(27, 13, 4, 9, 1.6), 0x6d7686), fill(box(4, 6.5, 24, 22, 5), 0xa9b3c5), fill(box(7, 10.5, 18, 8, 3), dark), fill(dot(11.8, 14.5, 2.2), 0x57e0ff), fill(dot(20.2, 14.5, 2.2), 0x57e0ff), fill(box(9.5, 22, 13, 3.6, 1.4), dark), line("M13 22v3.600M16 22v3.600M19 22v3.600", 0xa9b3c5, 1) } },
        // Hands.
        .{ .char = 0x1f44c, .layers = &.{ line("M16 17l1.500-13M20.500 17.500l3.800-11.500M23.500 20l4.500-8", yellow, 4), fill("M13 17q7-3 13 1.500q0 7.500-4 11.500h-9q-4.500-3.500-5-8z", yellow), line(oval(10, 15.5, 5, 5.2), yellow, 3.6), line("M9 21q4 1.500 6.500-2", 0xc98a1b, 1.2) } },
        .{ .char = 0x270c, .layers = &.{ line("M13 17l-4-13M18 17l4-13", yellow, 4.4), fill(box(7.5, 15, 17, 15, 6), yellow), fill("M8 20q0-3.500 4-3.500h6.500q2.500.3 2 2.700t-3 2.300h-3.500q-.5 3.500-3 4.500z", 0xffbf33), line("M17.500 21.500q2 .5 2.500 2.500", 0xc98a1b, 1.2) } },
        .{ .char = 0x270b, .layers = &palm },
        .{ .char = 0x1f44a, .layers = &.{ fill(box(3, 8, 26, 19, 7), yellow), line("M9.500 9v8M16 8.500v8M22.500 9v8", shade, 1.5), fill("M6 18h15q3.500.3 3.500 3t-3.500 3h-9q-5 0-6-6z", 0xffbf33), line("M12 21h8", 0xc98a1b, 1.1) } },
        .{ .char = 0x1f449, .layers = &.{ fill(box(17, 10, 13, 4.6, 2.3), yellow), fill(box(5, 9, 16, 17, 5), yellow), fill("M8 11l6-4.500q2.500-1.500 3.500.5t-1.500 3.500l-3 2.500z", 0xffbf33), line("M14.500 17.500h6M14.500 21.500h5.500", shade, 1.4), fill(box(1.5, 9.5, 5, 16.5, 1.6), blue) } },
        .{ .char = 0x1f448, .layers = &.{ fill(box(2, 10, 13, 4.6, 2.3), yellow), fill(box(11, 9, 16, 17, 5), yellow), fill("M24 11l-6-4.500q-2.500-1.500-3.500.5t1.500 3.500l3 2.500z", 0xffbf33), line("M17.500 17.500h-6M17.500 21.500h-5.500", shade, 1.4), fill(box(25.5, 9.5, 5, 16.5, 1.6), blue) } },
        .{ .char = 0x1f446, .layers = &pointing },
        .{ .char = 0x1f447, .layers = turned(&pointing) },
        // Hearts.
        .{ .char = 0x1f9e1, .layers = bigHeart(0xff8a2b, 0xffb87a) },
        .{ .char = 0x1f49b, .layers = bigHeart(0xffcb3d, 0xffe68f) },
        .{ .char = 0x1f49a, .layers = bigHeart(0x2fae5e, 0x86dba4) },
        .{ .char = 0x1f499, .layers = bigHeart(0x3b8df0, 0x93c6ff) },
        .{ .char = 0x1f49c, .layers = bigHeart(0x9b6be0, 0xcbb0f5) },
        .{ .char = 0x1f5a4, .layers = bigHeart(0x3a3d47, 0x7c8292) },
        .{ .char = 0x1f90d, .layers = bigHeart(0xe9ecf3, white) },
        .{ .char = 0x1f90e, .layers = bigHeart(0x8d5a35, 0xc0936f) },
        .{ .char = 0x1f494, .layers = &.{ heart(16, 16.5, 13, red), line("M16.500 7l-3.500 6.500l5.500 4l-4 5l1.500 6.500", 0x5a0f1c, 1.8) } },
        .{ .char = 0x1f495, .layers = &.{ heart(12, 19.5, 10, 0xff6b9a), heart(24, 8.5, 6.5, 0xff8fb3) } },
        // Animals and plants.
        .{ .char = 0x1f436, .layers = &.{ fill(box(5, 4, 22, 25, 10), 0xd9a066), fill("M7 4.500q-6-.5-6 7.500t4 8.500q3-1 4-8zM25 4.500q6-.5 6 7.500t-4 8.500q-3-1-4-8z", 0x8f5a2c), fill(oval(16, 22, 6.5, 6), 0xfbeedd), fill(oval(11.5, 13.5, 1.7, 2.2), ink), fill(oval(20.5, 13.5, 1.7, 2.2), ink), fill(oval(16, 18.8, 2.7, 1.9), ink), line("M16 20.500v2M12.500 23q2 1.500 3.500-.5q1.500 2 3.500.5", ink, 1.3) } },
        .{ .char = 0x1f431, .layers = &.{ fill("M4 3.500q0-2 2-1l7 4.500h-9zM28 3.500q0-2-2-1l-7 4.500h9z", 0xf0a04b), fill(box(3, 5.5, 26, 24, 10.5), 0xf0a04b), line("M16 6v4M11.500 6.500v3M20.500 6.500v3", 0xc4742a, 1.7), fill(oval(10.5, 15.5, 1.9, 2.6), ink), fill(oval(21.5, 15.5, 1.9, 2.6), ink), fill("M14 19.500h4l-2 2.300z", 0xe0566e), line("M12.500 23q2 1.500 3.500-.8q1.500 2.300 3.500.8", ink, 1.3), line("M2 18.500l5 1M2 23l5-1M30 18.500l-5 1M30 23l-5-1", 0xfbe3c4, 1) } },
        .{ .char = 0x1f43c, .layers = &.{ fill(dot(6.5, 7, 4.8), dark), fill(dot(25.5, 7, 4.8), dark), fill(box(3, 4, 26, 25.5, 12), 0xf2f4f9), fill(oval(10, 15.5, 3.7, 4.4), dark), fill(oval(22, 15.5, 3.7, 4.4), dark), fill(dot(10.8, 15, 1.4), white), fill(dot(21.2, 15, 1.4), white), fill(oval(16, 20.5, 2.3, 1.6), dark), line("M13 23.800q3 2.200 6 0", dark, 1.4) } },
        .{ .char = 0x1f98a, .layers = &.{ fill("M3 2l9 6h8l9-6q2.500 9 0 15q-3 9-13 13q-10-4-13-13q-2.500-6 0-15z", 0xf07a2b), fill("M3 17q8 0 13 13q-10-4-13-13zM29 17q-8 0-13 13q10-4 13-13z", 0xfdf0e2), fill("M5 5l4.500 3.500l-4 3zM27 5l-4.500 3.500l4 3z", 0x5b2f17), fill(oval(10.5, 15, 1.6, 2), ink), fill(oval(21.5, 15, 1.6, 2), ink), fill(oval(16, 28.3, 2.4, 1.9), ink) } },
        .{ .char = 0x1f427, .layers = &.{ fill(box(5, 2, 22, 26, 10.5), 0x343a4a), fill("M16 9q3-3.500 6-1.500t1 6q3 13-7 13t-7-13q-2-4 1-6t6 1.500z", 0xf2f4f9), fill(dot(12.5, 11.5, 1.4), ink), fill(dot(19.5, 11.5, 1.4), ink), fill("M13 14h6l-3 3.500z", 0xffa62b), fill(oval(11.5, 28.5, 4, 1.8), 0xffa62b), fill(oval(20.5, 28.5, 4, 1.8), 0xffa62b) } },
        .{ .char = 0x1f338, .layers = &.{ fill(dot(16, 7.5, 5.6), 0xffa6c4), fill(dot(24.5, 13.8, 5.6), 0xffa6c4), fill(dot(21.3, 24, 5.6), 0xffa6c4), fill(dot(10.7, 24, 5.6), 0xffa6c4), fill(dot(7.5, 13.8, 5.6), 0xffa6c4), fill(dot(16, 17, 5.5), 0xff7faa), fill(dot(16, 17, 2.6), 0xffd23f) } },
        .{ .char = 0x1f339, .layers = &.{ line("M16 17q1 8-1 13", 0x2f8a4a, 2.2), fill("M16 25q7-1 8.500-6.500q-7-1-8.500 6.500zM15.500 28q-6-1-7-6q6 0 7 6z", 0x3da866), fill("M7.500 5q4 1 8.500-3.500q4.500 4.500 8.500 3.500q1.500 13-8.500 14q-10-1-8.500-14z", red), line("M11.500 8q4.500 4.500 9 0M16 10.500v5", 0xa81c33, 1.6) } },
        .{ .char = 0x1f340, .layers = &.{ line("M16 16q1 8 5 14", 0x2f8a4a, 2.2), heart(9.5, 9.5, 7, 0x3da866), heart(22.5, 9.5, 7, 0x4fbf6b), heart(9.5, 21, 7, 0x4fbf6b), heart(22.5, 21, 7, 0x3da866) } },
        // Weather and sky.
        .{ .char = 0x2b50, .layers = &.{ fill(five(16, 17, 15), 0xffc233), line("M11 13.500l2.500-.5l1.500-3.500", 0xffe6a0, 1.8) } },
        .{ .char = 0x1f308, .layers = &.{ line("M3 26a13 13 0 0 1 26 0", 0xf0483e, 3), line("M6 26a10 10 0 0 1 20 0", 0xffb52e, 3), line("M9 26a7 7 0 0 1 14 0", 0x35b765, 3), line("M12 26a4 4 0 0 1 8 0", 0x3b8df0, 3), fill(box(0.5, 23, 9, 6, 3), 0xe6eef8), fill(box(22.5, 23, 9, 6, 3), 0xe6eef8) } },
        .{ .char = 0x2601, .layers = &.{ fill("M8.500 26a7 7 0 0 1-.5-14a9 9 0 0 1 17-1a7.500 7.500 0 0 1-.5 15z", 0xdfe6f1), fill("M1.700 20a7 7 0 0 0 6.800 6h16a7.500 7.500 0 0 0 7-6.500a9 6 0 0 1-7.500 3.500h-14.500a9 7 0 0 1-7.800-3z", 0xbcc8da) } },
        .{ .char = 0x2744, .layers = &.{line("M16 2v28M4 9l24 14M28 9l-24 14M12 4l4 4l4-4M12 28l4-4l4 4M4 14l5.500-1.500l-1.500-5.500M28 18l-5.500 1.500l1.500 5.500M28 14l-5.500-1.500l1.500-5.500M4 18l5.500 1.500l-1.500 5.500", 0x5bb8f5, 2.1)} },
        .{ .char = 0x1f4a5, .layers = &.{ fill("M16 1l3 7l6.500-4l-1.500 7.500l7 .5l-5 5l5 5.500l-7.500.5l1 7.500l-6-4l-3.500 5.500l-3-6l-6.500 3.500l1.500-7l-7-1l5.500-5l-4.500-6l7.500 0l-1.500-7l6 3.500z", 0xff6a2b), fill("M16 8l2 5l4.500-1.500l-1.500 4l4 2.500l-4.500 1l.5 4.500l-4-2.500l-3.500 3l-.5-4.500l-4.500-1l3.500-3l-2-4l4.500.500z", 0xffd23f) } },
        .{ .char = 0x1f4a4, .layers = &.{line("M4 15h9l-9 12h9M16 8.500h6.500l-6.500 8.500h6.500M24.500 3h4.500l-4.500 6h4.500", blue, 2.6)} },
        // Food and parties.
        .{ .char = 0x1f382, .layers = &.{ line("M9.500 6.500v6M16 6.500v6M22.500 6.500v6", 0x8fd0ff, 2.2), fill(oval(9.5, 4, 1.4, 2.2), 0xffb52e), fill(oval(16, 4, 1.4, 2.2), 0xffb52e), fill(oval(22.5, 4, 1.4, 2.2), 0xffb52e), fill(box(3, 11.5, 26, 17, 4), 0xf7c98b), fill("M3 16q0-4.500 4.500-4.500h17q4.500 0 4.500 4.500v2.500q-2 3.500-4.300 0q-2.200 4-4.400 0q-2.200 3.500-4.300 0q-2.200 4-4.400 0q-2.200 3.500-4.300 0q-2.200 3-4.300 0z", 0xff8fb3), line("M3.500 25h25", 0xe0186c, 1.8), line("M1.500 29.500h29", 0xd7dbe4, 2) } },
        .{ .char = 0x1f381, .layers = &.{ fill(box(4, 13, 24, 17, 2.5), 0xe8364f), fill(box(2.5, 9, 27, 6.5, 2), 0xff5a6e), fill("M13.500 9h5v21h-5z", 0xffd23f), line("M16 8.500q-8 .5-8-3t4-2.500t4 5.500q0-4.500 4-5.500t4 2.500t-8 3z", 0xffd23f, 2.2) } },
        .{ .char = 0x1f37a, .layers = &.{ line("M23 13h2.500q3 0 3 3v5q0 3-3 3h-2.500", 0xd7dbe4, 2.8), fill(box(5, 9, 18, 21, 3), 0xffb52e), line("M10 15v10M14 15v10M18 15v10", 0xffdc85, 1.8), fill("M3.500 9.500q0-4 4-4q1.500-3.500 5.500-2.500q3-2 5.500.5q5.500-1 5.500 4q0 4-4 4h-5v4q-1.500 2-3 0v-4h-5q-3.500 0-3.500-2z", 0xf7f4ea) } },
        .{ .char = 0x1f354, .layers = &.{ fill("M2.500 14q0-11 13.500-11t13.500 11z", 0xe0a04b), line("M10 7.500h.1M16 6h.1M21.500 8h.1M13 10.500h.1M19 11h.1", 0xfbeac4, 1.7), fill("M2 14h28l-2 4q-2.500 1.500-4.500-.5q-2 2.500-4.500 0q-3 2.500-5.500 0q-2.500 2-5 0q-2.500 1.500-4.500-.5z", 0x4fbf5b), fill(box(2.5, 18, 27, 5.5, 2.5), 0x7a4a2a), fill("M2.500 24.500h27q.5 5-5 5h-17q-5.500 0-5-5z", 0xe0a04b) } },
        .{ .char = 0x1f35f, .layers = &.{ line("M8 16l-1.500-10M12.500 16v-13M17 16l.5-11M21 16l2-12M24.500 16l1.500-8", 0xffcf55, 3.6), fill("M4 12.500q12 6 24 0l-2.500 15.500q-.4 2-2.500 2h-14q-2.100 0-2.500-2z", red), fill(dot(16, 22.5, 3.2), 0xffd23f) } },
        .{ .char = 0x1f37f, .layers = &.{ fill(dot(8, 9, 4.2), 0xfbeec2), fill(dot(16, 6.5, 5), 0xfff7db), fill(dot(24, 9, 4.2), 0xfbeec2), fill(dot(12, 11, 3.6), 0xfff7db), fill(dot(20.5, 11, 3.6), 0xfff7db), fill("M4 12h24l-3 16.500q-.4 1.500-2 1.500h-14q-1.600 0-2-1.500z", 0xf4f5f9), fill("M4 12h4.800l1.700 18h-1.500q-1.600 0-2-1.500zM13.600 12h4.800l-.7 18h-3.400zM23.200 12h4.800l-3 16.500q-.4 1.500-2 1.500h-1.500z", red) } },
        .{ .char = 0x1f3c6, .layers = &.{ line("M8 6h-5q0 8 7 9M24 6h5q0 8-7 9", 0xe0a02b, 2.6), fill("M7 2.500h18v8q0 9-9 9.500q-9-.5-9-9.500z", 0xffc233), line("M11 6v5", 0xffe6a0, 2), fill(box(14, 19, 4, 6.5, 1), 0xe0a02b), fill(box(8.5, 25, 15, 5, 1.6), 0x7a4a2a) } },
        .{ .char = 0x1f451, .layers = &.{ fill("M2.500 8l6.500 6l7-10.500l7 10.500l6.500-6l-2.500 17h-22z", 0xffc233), fill(box(4.5, 24, 23, 4.5, 1.5), 0xe0a02b), fill(dot(16, 19, 2.3), red), fill(dot(9.3, 20, 1.6), blue), fill(dot(22.7, 20, 1.6), blue), fill(dot(2.8, 7.5, 1.8), 0xffc233), fill(dot(16, 3.5, 1.9), 0xffc233), fill(dot(29.2, 7.5, 1.8), 0xffc233) } },
        // Things.
        .{ .char = 0x26bd, .layers = &.{ fill(dot(16, 16, 14), 0xf4f5f9), line(dot(16, 16, 13.3), 0xb9bec9, 1.4), fill("M16 10l5.700 4.200l-2.200 6.700h-7l-2.200-6.700z", dark), fill("M12 3l4 2.500l4-2.500q-4-1.500-8 0zM3 12l1.500 5l-2 3.500q-1.500-4 .5-8.500zM29 12l-1.500 5l2 3.500q1.500-4-.5-8.500zM7 26l5-.5l1.500 4q-4-.5-6.500-3.500zM25 26l-5-.5l-1.500 4q4-.5 6.500-3.500z", dark), line("M16 10v-4.500M21.500 14.200l6-1.500M19.500 21l2.500 4.500M12.500 21l-2.500 4.500M10.500 14.200l-6-1.500", dark, 1.3) } },
        .{ .char = 0x1f3b5, .layers = &.{ line("M12 23.500v-17l14-3.500v16.500", 0x5f7de8, 3), line("M12 9.500l14-3.500", 0x5f7de8, 4), fill(oval(8.5, 24.5, 5, 4), 0x5f7de8), fill(oval(22.5, 20.5, 5, 4), 0x5f7de8) } },
        .{ .char = 0x1f4f7, .layers = &.{ fill("M10 8l2-3.500h8l2 3.500z", 0x4a5060), fill(box(2, 7, 28, 20, 4), 0x5a6172), fill(dot(16, 17.5, 7.5), 0xdfe3ec), fill(dot(16, 17.5, 5.6), dark), fill(dot(16, 17.5, 3), 0x4aa8ff), fill(dot(14.8, 16, 1.1), white), fill(box(23.5, 10, 4, 2.6, 0.8), 0xffd23f) } },
        .{ .char = 0x1f4bb, .layers = &.{ fill(box(4, 4, 24, 18, 2.5), 0x4a5060), fill(box(6, 6, 20, 14, 1), 0x8fd0ff), line("M9 10h8M9 13h11M9 16h5", white, 1.4), fill("M1 24h30q0 4-4 4h-22q-4 0-4-4z", 0xb4bccb), fill(box(12.5, 24, 7, 1.7, 0.7), 0x8a93a5) } },
        .{ .char = 0x1f4f1, .layers = &.{ fill(box(7, 1, 18, 30, 4), 0x343a4a), fill(box(9, 3.5, 14, 25, 2), 0x6db7ff), fill(box(11, 6, 4, 4, 1), 0xffd23f), fill(box(17, 6, 4, 4, 1), 0x2fd180), fill(box(11, 12, 4, 4, 1), 0xff5a6e), fill(box(17, 12, 4, 4, 1), white), line("M13.500 26h5", white, 1.4) } },
        .{ .char = 0x1f4a1, .layers = &.{ fill("M16 1.500c6 0 10 4.300 10 9.800c0 4.700-3.500 6.700-4.500 11.200h-11c-1-4.500-4.500-6.500-4.500-11.200c0-5.500 4-9.800 10-9.800z", 0xffd84f), line("M13 21l-1.500-7.500l4.500 2l4.500-2l-1.500 7.500", 0xe08a1b, 1.4), fill(box(11, 22.5, 10, 6, 1.6), 0x8e95a3), line("M11.500 25.500h9", 0x5a6172, 1.3), fill("M13.500 28.500h5q-.5 2-2.500 2t-2.500-2z", 0x5a6172) } },
        .{ .char = 0x1f512, .layers = &.{ line("M9.500 15v-5a6.500 6.500 0 0 1 13 0v5", 0x97a1b4, 3.4), fill(box(5, 14, 22, 16, 3.5), 0xffb52e), fill(dot(16, 20.5, 2.4), 0x7a4a1b), line("M16 21v4", 0x7a4a1b, 2.2) } },
        .{ .char = 0x1f511, .layers = &.{ line("M13 19l14.500-14.500M22 10l4 4M25.500 6.500l3 3", 0xf0a92e, 3.4), line(dot(9, 23, 5.5), 0xf0a92e, 3.8) } },
        .{ .char = 0x23f0, .layers = &.{ line("M8 27l-2.500 3M24 27l2.500 3", 0x5a6172, 2.4), fill(dot(6.5, 6.5, 4.5), red), fill(dot(25.5, 6.5, 4.5), red), fill(dot(16, 17.5, 12.3), red), fill(dot(16, 17.5, 9.5), white), line("M16 11.500v6l4 2.500", dark, 2) } },
        .{ .char = 0x1f4cc, .layers = &.{ line("M12 20l-9 9", 0x97a1b4, 2.2), fill("M19 2l11 11l-3 1.500l-1.500-.5l-5 5q1 4-1.500 6.500l-12.500-12.500q2.500-2.500 6.500-1.500l5-5l-.5-1.500z", red), line("M19.500 7.500l-5 5", 0xff8494, 1.8) } },
        .{ .char = 0x2753, .layers = &.{ line("M9 10a7 7 0 1 1 11 6q-4 2.500-4 5.500", red, 4.2), fill(dot(16, 27.5, 2.7), red) } },
        .{ .char = 0x2757, .layers = &.{ fill("M12.500 4q0-2.500 3.500-2.500t3.500 2.500l-1 15.500q-.2 2-2.500 2t-2.500-2z", red), fill(dot(16, 27, 3.2), red) } },
        .{ .char = 0x26a0, .layers = &.{ fill("M13.400 3.500q2.600-4 5.200 0l11.700 21q2 4.500-2.600 4.500h-23.400q-4.600 0-2.600-4.500z", 0xffc233), line("M16 11v8", dark, 3.2), fill(dot(16, 24.3, 1.9), dark) } },
        .{ .char = 0x1f697, .layers = &.{ fill("M7 14l2-7q.7-2 3-2h8q2.300 0 3 2l2 7z", red), fill("M9 13.500l1.500-5q.3-1 1.500-1h8q1.200 0 1.500 1l1.500 5z", 0xbfe3ff), fill(box(2.5, 13, 27, 11.5, 4), red), fill(dot(7.5, 18, 2.1), 0xffe07a), fill(dot(24.5, 18, 2.1), 0xffe07a), fill(box(11.5, 17.5, 9, 3.5, 1.2), 0xa81c33), fill(box(4, 23, 5.5, 5.5, 1.6), dark), fill(box(22.5, 23, 5.5, 5.5, 1.6), dark) } },
        .{ .char = 0x1f3e0, .layers = &.{ fill(box(22, 4, 4, 9, 0.8), 0xa8553a), fill(box(5.5, 13, 21, 17, 1.6), 0xfbeedd), fill("M14.400 2.600q1.600-1.400 3.200 0l12.900 11.400q1 2-1.500 2h-26q-2.500 0-1.500-2z", 0xd9533f), fill(box(8.5, 19, 6, 6, 0.8), 0x8fd0ff), fill(box(18, 19, 6, 11, 0.8), 0x7a4a2a) } },
    };
}

/// The number of our picture of this character, or zero.
pub fn find(char: u21) u16 {
    for (all, 1..) |e, i| if (e.char == char) return @intCast(i);
    return 0;
}

/// How far to move on, and where the picture begins, for a size of 1.
pub const advance = 1.24;
const width = 1.16;
const left = 0.04;
const above = 0.98;

/// Pixels with their colours already multiplied by how much of them is covered.
pub const Drawn = struct { x: i32, y: i32, side: u32, pixels: []u32 };
pub fn paint(n: u16, size: f32, shift: f32) ?Drawn {
    if (n == 0 or n > all.len) return null;
    const s = size * width / 32;
    const side: u32 = @intFromFloat(@ceil(size * width) + 3);
    const px = gpa.alloc(u32, side * side) catch return null;
    @memset(px, 0);
    for (all[n - 1].layers) |l| {
        var p = paths.Path.parse(l.d) catch continue;
        defer p.deinit();
        if (l.turned) p.transform(1, 0, 0, -1, 0, 32);
        p.transform(s, 0, 0, s, 1 + shift, 1);
        const m = (if (l.line > 0) p.stroke(l.line * s, null) else p.fill()) catch continue;
        defer gpa.free(m.cover);
        for (0..m.h) |y| for (0..m.w) |x| {
            const ox = m.x + @as(i32, @intCast(x));
            const oy = m.y + @as(i32, @intCast(y));
            const a: u32 = m.cover[y * m.w + x];
            if (a == 0 or ox < 0 or oy < 0 or ox >= side or oy >= side) continue;
            const out = &px[@as(usize, @intCast(oy)) * side + @as(usize, @intCast(ox))];
            const old = out.*;
            var v: u32 = (a + (old >> 24) * (255 - a) / 255) << 24;
            inline for (.{ 16, 8, 0 }) |at| v |= ((@as(u32, l.color) >> at & 255) * a / 255 + (old >> at & 255) * (255 - a) / 255) << at;
            out.* = v;
        };
    }
    return .{ .x = @as(i32, @intFromFloat(@round(size * left))) - 1, .y = -@as(i32, @intFromFloat(@round(size * above))) - 1, .side = side, .pixels = px };
}

test "every one can be drawn, and fills its place" {
    for (all, 1..) |e, i| {
        try std.testing.expectEqual(i, find(e.char));
        for (e.layers) |l| {
            var p = try paths.Path.parse(l.d);
            p.deinit();
        }
        for ([_]f32{ 13, 40 }) |size| {
            const d = paint(@intCast(i), size, 0.25).?;
            defer gpa.free(d.pixels);
            var seen: usize = 0;
            for (d.pixels) |p| {
                const a = p >> 24;
                try std.testing.expect(p >> 16 & 255 <= a and p >> 8 & 255 <= a and p & 255 <= a);
                seen += @intFromBool(a > 128);
            }
            try std.testing.expect(seen * 12 > d.pixels.len);
        }
    }
    try std.testing.expect(find('a') == 0 and paint(0, 20, 0) == null);
}
