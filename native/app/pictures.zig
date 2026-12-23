//! Profile pictures: packed small enough to travel with a profile, and unpacked once.
const std = @import("std");
const core = @import("core");
const gpa = std.heap.c_allocator;

pub const side = 128;
/// Of the packed picture, as text.
pub const max_text = 12 << 10;
const max_kept = 300;

/// The same picture at full, half and quarter size, so small ones stay smooth.
pub const Picture = struct { levels: [3][]u32 };

var kept: std.AutoHashMapUnmanaged([32]u8, ?*const Picture) = .empty;

/// Forgets everything when there is too much. Only while nothing points at them.
pub fn tidy() void {
    if (kept.count() < max_kept) return;
    var it = kept.valueIterator();
    while (it.next()) |x| if (x.*) |p| {
        for (p.levels) |l| gpa.free(l);
        gpa.destroy(p);
    };
    kept.clearRetainingCapacity();
}

pub fn get(text: []const u8) ?*const Picture {
    if (text.len == 0 or text.len > max_text) return null;
    var key: [32]u8 = undefined;
    std.crypto.hash.Blake3.hash(text, &key, .{});
    const got = kept.getOrPut(gpa, key) catch return null;
    if (!got.found_existing) got.value_ptr.* = unpack(text) catch null;
    return got.value_ptr.*;
}

fn unpack(text: []const u8) !*const Picture {
    const dec = std.base64.standard.Decoder;
    const raw = try gpa.alloc(u8, try dec.calcSizeForSlice(text));
    defer gpa.free(raw);
    try dec.decode(raw, text);
    var c: core.codec.Codec = try .init(side, side);
    defer c.deinit();
    try c.decode(raw);
    const p = try gpa.create(Picture);
    var size: usize = side;
    for (&p.levels, 0..) |*l, i| {
        l.* = try gpa.alloc(u32, size * size);
        if (i == 0) c.read(l.*) else for (l.*, 0..) |*out, n| {
            const above = p.levels[i - 1];
            const at = n / size * 2 * size * 2 + n % size * 2;
            var px: u32 = 0;
            for ([_]u5{ 0, 8, 16, 24 }) |s| {
                var sum: u32 = 2;
                for ([_]usize{ at, at + 1, at + size * 2, at + size * 2 + 1 }) |k| sum += above[k] >> s & 255;
                px |= (sum / 4) << s;
            }
            out.* = px;
        }
        size /= 2;
    }
    return p;
}

/// Packs a square of `side` pixels as well as fits.
pub fn pack(px: []const u32) ![]const u8 {
    var q: u8 = 4;
    while (true) : (q += 4) {
        var c: core.codec.Codec = try .init(side, side);
        defer c.deinit();
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(gpa);
        _ = try c.encode(px, side, q, true, &out);
        const enc = std.base64.standard.Encoder;
        if (enc.calcSize(out.items.len) > max_text and q < 200) continue;
        return enc.encode(try gpa.alloc(u8, enc.calcSize(out.items.len)), out.items);
    }
}

test "even noise fits in a profile" {
    var rnd: std.Random.DefaultPrng = .init(3);
    var px: [side * side]u32 = undefined;
    for (&px) |*p| p.* = rnd.random().int(u32) | 0xff000000;
    const text = try pack(&px);
    defer gpa.free(text);
    try std.testing.expect(text.len <= max_text);
    try std.testing.expect(get(text) != null);
    try std.testing.expect(get("not a picture") == null);
}
