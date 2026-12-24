//! Pictures and small files in messages: attaching, showing and saving them. How they get
//! from one person to another is in core/files.zig.
//!
//! A picture is packed again before it goes out. That drops where and when it was taken, which
//! cameras write into the file, and whoever gets it only ever unpacks Quikk's own format.
const std = @import("std");
const core = @import("core");
const husk = @import("husk");
const app = @import("app.zig");
const kit = @import("kit.zig");
const icons = @import("icons.zig");
const models = @import("model.zig");
const gpa = std.heap.c_allocator;
const Ui = kit.Ui;
const Rect = kit.Rect;
const Hash = models.Hash;
const File = models.File;
const id = kit.id;
const text = kit.text;
const print = @import("dialogs.zig").print;

pub const most = models.max_files;
const max_side = models.max_side;
/// How rough pictures are packed. Low enough that nobody sees it.
const roughness = 3;

const Waiting = struct {
    name: []const u8,
    data: []const u8,
    /// Set for a picture.
    image: ?husk.Image = null,
    /// The file it came from, for those who want exactly that.
    path: []const u8 = "",

    fn free(w: Waiting) void {
        gpa.free(w.name);
        gpa.free(w.data);
        gpa.free(w.path);
        if (w.image) |i| i.deinit();
    }
};
/// What goes along with the next message, for each conversation.
var waiting: std.StringHashMapUnmanaged(*std.ArrayList(Waiting)) = .empty;

fn listOf(p: app.Place) ?*std.ArrayList(Waiting) {
    const key = p.key();
    if (waiting.get(key)) |l| return l;
    const l = gpa.create(std.ArrayList(Waiting)) catch return null;
    l.* = .empty;
    waiting.put(gpa, gpa.dupe(u8, key) catch return null, l) catch return null;
    return l;
}
pub fn count(p: app.Place) usize {
    return if (waiting.get(p.key())) |l| l.items.len else 0;
}
fn refuse(comptime why: []const u8, args: anytype) void {
    app.notice = std.fmt.allocPrint(gpa, why, args) catch return;
}

/// Gets whatever is dropped on the window, pasted or chosen.
pub fn take(x: husk.Taken) void {
    const p = app.place orelse return if (x == .picture) x.picture.deinit();
    const list = listOf(p) orelse return;
    const no = app.gate != .open or app.settings != null or app.dialog != null or (p.peer == null and (app.channelHere() == null or app.channelHere().?.voice)) or app.here() == null or app.here().?.outside;
    if (no or list.items.len >= most) {
        if (x == .picture) x.picture.deinit();
        if (!no) refuse("A message can have {d} files at most.", .{most});
        return;
    }
    switch (x) {
        .picture => |i| addPicture(list, i, "picture", "") catch i.deinit(),
        .file => |path| {
            const name = std.fs.path.basename(path);
            if (looksLikePicture(name)) if (husk.readImage(path, max_side)) |i| {
                addPicture(list, i, name, path) catch i.deinit();
                return husk.redraw();
            };
            addFile(list, path);
        },
    }
    husk.redraw();
}
fn looksLikePicture(name: []const u8) bool {
    const ending = std.fs.path.extension(name);
    for ([_][]const u8{ ".png", ".jpg", ".jpeg", ".webp", ".bmp", ".gif", ".tif", ".tiff", ".heic", ".avif" }) |e| if (std.ascii.eqlIgnoreCase(e, ending)) return true;
    return false;
}
fn addFile(list: *std.ArrayList(Waiting), path: []const u8) void {
    const name = std.fs.path.basename(path);
    const data = readSome(path) catch |e| return switch (e) {
        error.TooLong => refuse("{s} is too large. Files can be up to {d} MB.", .{ name, core.files.max_size >> 20 }),
        error.Empty => refuse("{s} is empty or a folder.", .{name}),
        else => refuse("{s} can't be read.", .{name}),
    };
    list.append(gpa, .{ .name = nameFor(name), .data = data }) catch gpa.free(data);
}
/// Stops early, or a huge file would fill the memory first.
fn readSome(path: []const u8) ![]u8 {
    const f = try core.sys.openFile(path, .{});
    defer core.sys.closeFile(f);
    const room = try gpa.alloc(u8, core.files.max_size + 1);
    defer gpa.free(room);
    var n: usize = 0;
    while (n < room.len) {
        const got = core.sys.readAt(f, room[n..], n);
        if (got == 0) break;
        n += got;
    }
    if (n == 0) return error.Empty;
    if (n == room.len) return error.TooLong;
    return gpa.dupe(u8, room[0..n]);
}
fn addPicture(list: *std.ArrayList(Waiting), i: husk.Image, name: []const u8, path: []const u8) !void {
    var c: core.codec.Codec = try .init(i.w, i.h);
    defer c.deinit();
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    _ = try c.encode(i.px, i.w, roughness, true, &out);
    const stem = std.fs.path.stem(name);
    try list.append(gpa, .{ .name = nameFor(print("{s}.png", .{stem})), .data = try out.toOwnedSlice(gpa), .image = i, .path = try gpa.dupe(u8, path) });
}
/// A name that is fine everywhere, whoever thought of it.
fn nameFor(name: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = (std.unicode.Utf8View.init(name) catch return gpa.dupe(u8, "file") catch "").iterator();
    while (it.nextCodepointSlice()) |s| {
        if (out.items.len + s.len > models.max_name - 8) break;
        const bad = s.len == 1 and (s[0] < ' ' or s[0] == 127 or std.mem.indexOfScalar(u8, "/\\:*?\"<>|", s[0]) != null);
        out.appendSlice(gpa, if (bad) "_" else s) catch return "";
    }
    // Long names keep their ending.
    const ending = std.fs.path.extension(name);
    if (out.items.len < name.len and ending.len < 8 and !std.mem.endsWith(u8, out.items, ending)) out.appendSlice(gpa, ending) catch {};
    while (out.items.len > 0 and (out.items[0] == '.' or out.items[0] == '-' or out.items[0] == ' ')) _ = out.orderedRemove(0);
    if (out.items.len == 0) out.appendSlice(gpa, "file") catch {};
    return out.toOwnedSlice(gpa) catch "";
}

pub fn choose() void {
    const path = husk.pickFile() orelse return;
    defer gpa.free(path);
    take(.{ .file = path });
}

const Told = struct { id: []const u8, name: []const u8, size: usize, w: usize = 0, h: usize = 0 };
/// Keeps what is attached here and says how a message has to mention it.
pub fn settle(p: app.Place, space: Hash) ?[]const Told {
    const list = listOf(p) orelse return null;
    const out = app.arena().alloc(Told, list.items.len) catch return null;
    for (out, list.items) |*t, w| {
        const key = core.files.add(app.node, space, w.data) catch {
            refuse("{s} can't be kept on this computer. Is the disk full?", .{w.name});
            return null;
        };
        t.* = .{ .id = app.arena().dupe(u8, &core.sys.hex(key)) catch return null, .name = w.name, .size = w.data.len };
        if (w.image) |i| {
            t.w = i.w;
            t.h = i.h;
        }
    }
    return out;
}
pub fn clear(p: app.Place) void {
    const list = listOf(p) orelse return;
    for (list.items) |w| w.free();
    list.clearRetainingCapacity();
}

/// Tells the core what the messages have, and forgets what is no longer in any.
pub fn sync() void {
    const a = app.arena();
    var refs: std.ArrayList(core.files.Ref) = .empty;
    var gone: std.AutoArrayHashMapUnmanaged(Hash, void) = .empty;
    for (app.model.spaces.items) |s| {
        for (s.files.items) |f| refs.append(a, .{ .space = s.id, .author = f.author, .id = f.file.id, .size = f.file.size }) catch return;
        for (s.dropped.items) |x| gone.put(a, x, {}) catch return;
        // Newest first within each, which is close enough.
    }
    for (refs.items) |r| _ = gone.swapRemove(r.id);
    for (gone.keys()) |k| core.files.drop(app.node, k);
    core.files.want(app.node, refs.items);
}
/// Before leaving a server, since nothing leads to its files afterwards.
pub fn leave(space: Hash) void {
    const s = app.model.space(space) orelse return;
    for (s.files.items) |f| core.files.drop(app.node, f.file.id);
}

// ---------------------------------------------------------------- pictures

const Shown = struct { image: ?husk.Image, used: i64 };
/// Small enough to have many of them, and one at full size.
var shown: std.AutoHashMapUnmanaged(Hash, Shown) = .empty;
var full: ?struct { id: Hash, image: ?husk.Image } = null;
const small_side = 900;

fn unpack(f: File, side: usize) ?husk.Image {
    const data = core.files.read(app.node, f.id) catch return null;
    defer gpa.free(data);
    var c: core.codec.Codec = core.codec.Codec.init(f.w, f.h) catch return null;
    defer c.deinit();
    c.decode(data) catch return null;
    var i = husk.Image.init(f.w, f.h) orelse return null;
    c.read(i.px);
    // Halved as often as it takes.
    while (@max(i.w, i.h) > side) {
        const w = @max(1, i.w / 2);
        const h = @max(1, i.h / 2);
        const out = husk.Image.init(w, h) orelse return i;
        for (0..h) |y| for (0..w) |x| {
            var v: u32 = 0;
            for ([_]u5{ 0, 8, 16, 24 }) |shift| {
                var sum: u32 = 2;
                for ([_][2]usize{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |o| sum += i.px[@min(i.h - 1, y * 2 + o[1]) * i.w + @min(i.w - 1, x * 2 + o[0])] >> shift & 255;
                v |= sum / 4 << shift;
            }
            out.px[y * w + x] = v;
        };
        i.deinit();
        i = out;
    }
    return i;
}
fn small(f: File) ?husk.Image {
    const t = core.sys.now();
    if (shown.getPtr(f.id)) |x| {
        x.used = t;
        return x.image;
    }
    if (shown.count() >= 40) {
        // Whatever nobody looked at for longest.
        var oldest: ?Hash = null;
        var at: i64 = t - 1000;
        var it = shown.iterator();
        while (it.next()) |e| if (e.value_ptr.used < at) {
            at = e.value_ptr.used;
            oldest = e.key_ptr.*;
        };
        if (oldest) |o| if (shown.fetchRemove(o)) |e| if (e.value.image) |i| i.deinit();
    }
    const i = unpack(f, small_side);
    shown.put(gpa, f.id, .{ .image = i, .used = t }) catch {};
    return i;
}
/// The picture that is open, as large as it came.
pub fn large(f: File) ?husk.Image {
    if (full) |x| {
        if (models.same(x.id, f.id)) return x.image;
        if (x.image) |i| i.deinit();
    }
    full = .{ .id = f.id, .image = unpack(f, max_side) };
    return full.?.image;
}

pub fn save(f: File) void {
    const path = husk.saveFile(nameFor(f.name)) orelse return;
    defer gpa.free(path);
    write(f, path) catch refuse("{s} can't be saved there.", .{f.name});
}
fn write(f: File, path: []const u8) !void {
    if (f.w == 0) {
        const data = try core.files.read(app.node, f.id);
        defer gpa.free(data);
        return core.sys.writeFile(path, data);
    }
    const i = unpack(f, max_side) orelse return error.Damaged;
    defer i.deinit();
    const png = try toPng(i);
    defer gpa.free(png);
    try core.sys.writeFile(path, png);
}
fn toPng(i: husk.Image) ![]u8 {
    var packed_: std.Io.Writer.Allocating = try .initCapacity(gpa, 1 << 16);
    defer packed_.deinit();
    const room = try gpa.alloc(u8, 1 << 17);
    defer gpa.free(room);
    var z: std.compress.flate.Compress = try .init(&packed_.writer, room, .zlib, .fastest);
    const row = try gpa.alloc(u8, 1 + i.w * 3);
    defer gpa.free(row);
    for (0..i.h) |y| {
        // Each number as what it adds to the one on its left, which packs better.
        row[0] = 1;
        var left: [3]u8 = @splat(0);
        for (i.px[y * i.w ..][0..i.w], 0..) |v, x| for ([_]u5{ 16, 8, 0 }, 0..) |shift, k| {
            const now: u8 = @truncate(v >> shift);
            row[1 + x * 3 + k] = now -% left[k];
            left[k] = now;
        };
        try z.writer.writeAll(row);
    }
    try z.finish();
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "\x89PNG\r\n\x1a\n");
    var head: [13]u8 = undefined;
    std.mem.writeInt(u32, head[0..4], @intCast(i.w), .big);
    std.mem.writeInt(u32, head[4..8], @intCast(i.h), .big);
    head[8..].* = .{ 8, 2, 0, 0, 0 };
    for ([_]struct { *const [4]u8, []const u8 }{ .{ "IHDR", &head }, .{ "IDAT", packed_.written() }, .{ "IEND", "" } }) |part| {
        var n: [4]u8 = undefined;
        std.mem.writeInt(u32, &n, @intCast(part[1].len), .big);
        try out.appendSlice(gpa, &n);
        const from = out.items.len;
        try out.appendSlice(gpa, part[0]);
        try out.appendSlice(gpa, part[1]);
        std.mem.writeInt(u32, &n, std.hash.Crc32.hash(out.items[from..]), .big);
        try out.appendSlice(gpa, &n);
    }
    return out.toOwnedSlice(gpa);
}

// ---------------------------------------------------------------- drawing

pub fn sizeText(n: usize) []const u8 {
    if (n < 1000) return print("{d} bytes", .{n});
    if (n < 1_000_000) return print("{d} KB", .{(n + 500) / 1000});
    return print("{d}.{d} MB", .{ n / 1_000_000, n % 1_000_000 / 100_000 });
}

const card_h = 58;
/// How large a picture is in the conversation.
fn sized(f: File, w: f32) [2]f32 {
    const fw: f32 = @floatFromInt(f.w);
    const fh: f32 = @floatFromInt(f.h);
    const s = @min(1, @min(w, 420) / fw, 320 / fh);
    return .{ @max(40, @round(fw * s)), @max(40, @round(fh * s)) };
}
/// Where a file is, for people. Empty when it is here and nothing is left to say.
fn state(m: *const models.Message, f: File, look: core.files.Look) []const u8 {
    if (!models.same(m.author, app.model.me)) return switch (look) {
        .here => "",
        .coming => |part| print("Getting it, {d}%", .{@as(u32, @trunc(part * 100))}),
        .waiting => print("Waits until {s} is online", .{app.model.person(m.author).name}),
    };
    if (look != .here) return "No longer on this computer";
    if (core.files.going(app.node, f.id)) |part| if (part < 1) return print("Sending, {d}%", .{@as(u32, @trunc(part * 100))});
    const peer = if (app.place) |p| p.peer orelse return "" else return "";
    const other = app.model.person(peer);
    if (other.presence != .offline or core.files.arrived(app.node, f.id)) return "";
    return print("Goes out when {s} is online", .{other.name});
}

/// Lays out what a message has with it, drawing it if asked, and returns how tall it is.
pub fn draw(u: *Ui, m: *const models.Message, x: f32, top: f32, w: f32, drawing: bool) f32 {
    var y = top;
    for (m.files, 0..) |f, n| {
        y += 5;
        const is_picture = f.w > 0;
        const pw, const ph = if (is_picture) sized(f, w) else .{ @min(400, w), card_h };
        const box: Rect = .{ .x = x, .y = y, .w = pw, .h = ph };
        // Whatever is out of sight does not have to be unpacked. The line below keeps its place,
        // so nothing jumps when a file arrives.
        if (drawing and y < u.h and y + ph + 20 > 0) {
            const look = core.files.look(app.node, f.id);
            const note = state(m, f, look);
            if (is_picture) {
                const i = if (look == .here) small(f) else null;
                if (i) |img| u.c.picture(img.px, img.w, img.h, box, 10, 255) else {
                    u.c.round(box, 10, kit.c.side);
                    kit.icon(u, icons.file, box.x + pw / 2 - 12, box.y + ph / 2 - 12, 24, kit.c.muted.fade(0.5));
                }
                u.c.border(box, @splat(10), 1, kit.c.line);
                if (look == .here) {
                    const b = u.button(id(.{ "file", &m.id, n }), print("Picture: {s}", .{f.name}), box);
                    if (b.clicked and i != null) app.dialog = .{ .picture = f };
                }
            } else {
                u.c.round(box, 10, kit.c.side);
                u.c.border(box, @splat(10), 1, kit.c.line);
                kit.icon(u, icons.file, box.x + 14, box.y + 17, 24, kit.c.accent_text);
                const here = look == .here;
                const room = pw - 52 - @as(f32, if (here) 50 else 14);
                _ = u.label(text(15, 600), f.name, box.x + 50, box.y + 9, 21, room, kit.c.text);
                _ = u.label(text(12, 400), sizeText(f.size), box.x + 50, box.y + 30, 18, room, kit.c.muted);
                if (here and kit.iconButton(u, id(.{ "save", &m.id, n }), print("Save {s}", .{f.name}), icons.download, .{ .x = box.right() - 46, .y = box.y + 11, .w = 36, .h = 36 }, .{ .size = 19 })) save(f);
            }
            if (note.len > 0) _ = u.label(text(12, 500), note, x + 1, y + ph + 1, 18, w, kit.c.muted);
        }
        y += ph + 19;
    }
    return y - top;
}

const tile = 92;
/// How tall what is attached is, above the message box.
pub fn trayHeight(p: app.Place) f32 {
    return if (count(p) > 0) tile + 24 else 0;
}
pub fn tray(u: *Ui, p: app.Place, r: Rect) void {
    const list = listOf(p) orelse return;
    var gone: ?usize = null;
    const step = @min(tile + 60, (r.w - 24) / most);
    for (list.items, 0..) |w, n| {
        const box: Rect = .{ .x = r.x + 14 + step * @as(f32, @floatFromInt(n)), .y = r.y + 14, .w = step - 10, .h = tile };
        u.c.round(box, 9, kit.c.side);
        if (w.image) |i| {
            const fw: f32 = @floatFromInt(i.w);
            const fh: f32 = @floatFromInt(i.h);
            const s = @min((box.w - 8) / fw, (box.h - 8) / fh, 1);
            u.c.picture(i.px, i.w, i.h, .{ .x = box.x + (box.w - fw * s) / 2, .y = box.y + (box.h - fh * s) / 2, .w = @max(1, fw * s), .h = @max(1, fh * s) }, 5, 255);
        } else {
            kit.icon(u, icons.file, box.x + 10, box.y + 10, 22, kit.c.accent_text);
            _ = u.label(text(13, 600), w.name, box.x + 10, box.y + 42, 20, box.w - 20, kit.c.text);
        }
        u.c.border(box, @splat(9), 1, kit.c.line);
        if (w.image == null) _ = u.label(text(12, 400), sizeText(w.data.len), box.x + 10, box.y + 62, 18, box.w - 20, kit.c.muted);
        const off: Rect = .{ .x = box.right() - 29, .y = box.y + 4, .w = 25, .h = 25 };
        u.c.round(off, 7, kit.c.raised);
        if (kit.iconButton(u, id(.{ "detach", n }), print("Remove {s}", .{w.name}), icons.x, off, .{ .size = 14 })) gone = n;
        if (w.path.len > 0) {
            const b: Rect = .{ .x = box.x + 5, .y = box.bottom() - 27, .w = @min(76, box.w - 10), .h = 22 };
            u.c.round(b, 6, kit.c.raised);
            const hit = u.button(id(.{ "exact", n }), print("Send {s} as a file", .{w.name}), b);
            u.tooltip(hit, b, "Send the file as it is, with everything that is written in it");
            _ = u.label(text(12, 600), "Send as file", b.x + 5, b.y, b.h, b.w - 8, if (hit.hover) kit.c.text else kit.c.muted);
            if (hit.clicked) {
                const path = gpa.dupe(u8, w.path) catch return;
                defer gpa.free(path);
                const before = list.items.len;
                addFile(list, path);
                if (list.items.len > before) {
                    list.items[n].free();
                    list.items[n] = list.pop().?;
                }
                return;
            }
        }
    }
    if (gone) |n| list.orderedRemove(n).free();
}

/// A picture at full size. Returns whether it should close.
pub fn viewer(u: *Ui, f: File) bool {
    const i = large(f) orelse return true;
    const fw: f32 = @floatFromInt(i.w);
    const fh: f32 = @floatFromInt(i.h);
    const s = @min(1, (u.w - 80) / fw, (u.h - 150) / fh);
    const r: Rect = .{ .x = (u.w - fw * s) / 2, .y = (u.h - 60 - fh * s) / 2, .w = fw * s, .h = fh * s };
    const whole: Rect = .{ .x = 0, .y = 0, .w = u.w, .h = u.h };
    u.openLayer(whole, true);
    u.c.rect(whole, .{ .r = 0, .g = 0, .b = 0, .a = 215 });
    u.c.picture(i.px, i.w, i.h, r, 6, 255);
    u.say(f.name);
    const bar_y = @max(r.bottom() + 14, u.h - 62);
    const white: kit.Color = .{ .r = 235, .g = 235, .b = 238 };
    const tw = u.label(text(14, 600), f.name, 40, bar_y, 36, u.w - 300, white);
    _ = u.label(text(13, 400), print("{d} × {d}", .{ i.w, i.h }), 40 + tw + 12, bar_y, 36, 140, white.fade(0.6));
    if (kit.button(u, id(.{"save-picture"}), "Save", .{ .x = u.w - 190, .y = bar_y, .w = 70, .h = 36 }, .{ .name = "Save picture" })) save(f);
    if (kit.button(u, id(.{"close-picture"}), "Close", .{ .x = u.w - 110, .y = bar_y, .w = 70, .h = 36 }, .{ .name = "Close picture" })) return true;
    return u.pressed and !r.has(u.mx, u.my) and u.my < bar_y;
}
