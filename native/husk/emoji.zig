//! Quikk's own emoji, drawn for it: every one the picker offers. Faces are rounded squares, like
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

const all = blk: {
    @setEvalBranchQuota(20_000_000);
    break :blk drawings();
};
fn drawings() [56]Emoji {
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
