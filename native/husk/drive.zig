//! Uses the app the way a person would, for tests. Lines on the standard input say what to do.
const std = @import("std");
const sys = @import("core").sys;
const ui = @import("ui.zig");
const owner = @import("owner.zig");
const held = @import("held.zig");
const gpa = std.heap.c_allocator;

pub fn Driver(comptime back: type) type {
    return struct {
        /// What a test would have heard.
        pub var played: std.ArrayList([]const u8) = .empty;
        pub var focused = true;
        /// What the system would have shown.
        pub var noticed: std.ArrayList([]const u8) = .empty;
        /// What was copied last.
        pub var copied: []const u8 = "";
        /// The file a person would choose next.
        pub var pick: []const u8 = "";
        var file: []const u8 = "";

        pub fn start() !void {
            (try std.Thread.spawn(.{}, testInput, .{})).detach();
        }

        fn save(px: []const u32, stride: usize, w: usize, h: usize) void {
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(gpa);
            var head: [54]u8 = @splat(0);
            head[0..2].* = "BM".*;
            std.mem.writeInt(u32, head[2..6], @intCast(54 + w * h * 4), .little);
            head[10] = 54;
            head[14] = 40;
            std.mem.writeInt(i32, head[18..22], @intCast(w), .little);
            std.mem.writeInt(i32, head[22..26], -@as(i32, @intCast(h)), .little);
            head[26] = 1;
            head[28] = 32;
            out.appendSlice(gpa, &head) catch return;
            for (0..h) |y| out.appendSlice(gpa, std.mem.sliceAsBytes(px[y * stride ..][0..w])) catch return;
            sys.writeFile(file, out.items) catch {};
        }

        fn testInput() void {
            var line: std.ArrayList(u8) = .empty;
            var buf: [4096]u8 = undefined;
            while (true) {
                const n = sys.input(&buf);
                if (n == 0) std.process.exit(0);
                for (buf[0..n]) |ch| {
                    if (ch != '\n') {
                        line.append(gpa, ch) catch return;
                        continue;
                    }
                    back.post(line.items, testLine);
                    line.clearRetainingCapacity();
                }
            }
        }

        fn answer(v: anytype) void {
            const text = std.json.Stringify.valueAlloc(gpa, v, .{}) catch return;
            defer gpa.free(text);
            sys.output(text);
            sys.output("\n");
        }

        fn findName(name: []const u8) ?ui.Rect {
            var best: ?ui.Named = null;
            for (back.state.names.items) |n| if (std.mem.eql(u8, n.name, name) and (best == null or n.layer >= best.?.layer)) {
                best = n;
            };
            return if (best) |b| b.rect else null;
        }

        fn testLine(text: []const u8) void {
            const cut = std.mem.indexOfScalar(u8, text, ' ') orelse text.len;
            const cmd = text[0..cut];
            const arg = if (cut < text.len) text[cut + 1 ..] else "";
            const eq = std.mem.eql;
            if (eq(u8, cmd, "click") or eq(u8, cmd, "hover") or eq(u8, cmd, "menu")) {
                back.present();
                const r = findName(arg) orelse return answer(.{ .@"error" = "not on screen" });
                back.state.mx = r.x + r.w / 2;
                back.state.my = r.y + r.h / 2;
                back.present();
                if (cmd[0] == 'm') {
                    back.state.context = true;
                    back.present();
                }
                if (cmd[0] == 'c') {
                    back.state.down = true;
                    back.state.pressed = true;
                    back.state.clicks = 1;
                    back.present();
                    back.state.down = false;
                    back.state.released = true;
                    back.present();
                }
            } else if (eq(u8, cmd, "point")) {
                var it = std.mem.splitScalar(u8, arg, ' ');
                back.state.mx = std.fmt.parseFloat(f32, it.first()) catch 0;
                back.state.my = std.fmt.parseFloat(f32, it.rest()) catch 0;
                back.present();
            } else if (eq(u8, cmd, "press")) {
                // Presses the button where the mouse is, and keeps it down.
                back.state.down = true;
                back.state.pressed = true;
                back.state.clicks = std.fmt.parseInt(usize, arg, 10) catch 1;
                back.present();
            } else if (eq(u8, cmd, "release")) {
                back.state.down = false;
                back.state.released = true;
                back.present();
            } else if (eq(u8, cmd, "where")) {
                back.present();
                return answer(findName(arg) orelse return answer(.{ .@"error" = "not on screen" }));
            } else if (eq(u8, cmd, "copied")) {
                return answer(.{ .text = copied });
            } else if (eq(u8, cmd, "focus")) {
                focused = eq(u8, arg, "on");
            } else if (eq(u8, cmd, "sounds")) {
                defer played.clearRetainingCapacity();
                return answer(.{ .played = played.items });
            } else if (eq(u8, cmd, "drop")) {
                back.tookFile(arg);
            } else if (eq(u8, cmd, "notices")) {
                defer noticed.clearRetainingCapacity();
                return answer(.{ .shown = noticed.items });
            } else if (eq(u8, cmd, "hold") or eq(u8, cmd, "letgo")) {
                held.known[@backingInt(std.meta.stringToEnum(held.Key, arg) orelse return answer(.{ .@"error" = "no such key" }))].store(cmd[0] == 'h', .monotonic);
            } else if (eq(u8, cmd, "owner")) {
                owner.pretend = std.meta.stringToEnum(owner.Answer, arg) orelse .no;
            } else if (eq(u8, cmd, "pick")) {
                pick = gpa.dupe(u8, arg) catch "";
            } else if (eq(u8, cmd, "type")) {
                if (back.state.input == null) return answer(.{ .@"error" = "no field has focus" });
                back.state.insert(arg, null, false);
                back.present();
            } else if (eq(u8, cmd, "mark")) {
                back.state.insert(arg, null, true);
                back.present();
            } else if (eq(u8, cmd, "key")) {
                back.state.shift = std.mem.startsWith(u8, arg, "shift+");
                back.command(if (back.state.shift) arg[6..] else arg);
                back.state.shift = false;
            } else if (eq(u8, cmd, "wheel")) {
                back.state.wheel = std.fmt.parseFloat(f32, arg) catch 0;
                back.present();
            } else if (eq(u8, cmd, "size")) {
                var it = std.mem.splitScalar(u8, arg, ' ');
                const w = std.fmt.parseFloat(f64, it.first()) catch 1200;
                const h = std.fmt.parseFloat(f64, it.rest()) catch 780;
                back.setSize(w, h);
                back.present();
            } else if (eq(u8, cmd, "screen")) {
                back.present();
                var names: std.ArrayList([]const u8) = .empty;
                defer names.deinit(gpa);
                for (back.state.names.items) |n| names.append(gpa, n.name) catch {};
                return answer(.{ .text = back.state.words.items, .names = names.items, .field = if (back.state.input) |b| b.items else null });
            } else if (eq(u8, cmd, "speed")) {
                const from = back.now();
                for (0..50) |_| back.paintAgain();
                return answer(.{ .ms = @as(f64, @floatFromInt(back.now() - from)) / 50 });
            } else if (eq(u8, cmd, "picture")) {
                file = arg;
                if (!back.snapshot(save)) return answer(.{ .old = true });
            } else return answer(.{ .@"error" = "unknown test command" });
            answer(.{ .ok = true });
        }
    };
}
