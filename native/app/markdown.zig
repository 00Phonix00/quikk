//! Splits message text into styled runs. Nothing here can fail: odd input is just text.
const std = @import("std");
const syntax = @import("syntax.zig");
const Allocator = std.mem.Allocator;

pub const Run = struct {
    text: []const u8,
    kind: enum { text, code, link, mention } = .text,
    bold: bool = false,
    italic: bool = false,
    strike: bool = false,
};
/// `raw` is what was typed, with its tabs, for copying.
pub const Block = struct { kind: enum { text, quote, code }, runs: []const Run = &.{}, text: []const u8 = "", raw: []const u8 = "", lang: ?*const syntax.Lang = null };

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

/// The length of a `Name#0000` at the start of `s`, or zero. Up to twelve digits can follow.
fn handleLen(s: []const u8) usize {
    var n: usize = 0;
    while (n < s.len and isWord(s[n])) n += 1;
    if (n < 2 or n > 20 or s.len < n + 5 or s[n] != '#') return 0;
    for (s[n + 1 .. n + 5]) |c| if (!std.ascii.isDigit(c)) return 0;
    n += 5;
    if (s.len > n and isWord(s[n])) return 0;
    for (0..2) |_| {
        if (s.len < n + 5 or s[n] != '-' or (s.len > n + 5 and isWord(s[n + 5]))) break;
        for (s[n + 1 .. n + 5]) |c| if (!std.ascii.isDigit(c)) return n;
        n += 5;
    }
    return n;
}

fn inlineRuns(a: Allocator, s: []const u8, base: Run, out: *std.ArrayList(Run)) Allocator.Error!void {
    var from: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const rest = s[i..];
        var used: usize = 0;
        var run = base;
        var inner: ?[]const u8 = null;
        switch (s[i]) {
            '`' => if (std.mem.indexOfAnyPos(u8, rest, 1, "`\n")) |e| if (e > 1 and rest[e] == '`') {
                run.kind = .code;
                run.text = rest[1..e];
                used = e + 1;
            },
            '*', '~' => |c| {
                if (rest.len > 4 and rest[1] == c) {
                    if (std.mem.indexOfPos(u8, rest, 3, rest[0..2])) |first| {
                        // In "**a *b***" the last two close the outer pair.
                        var e = first;
                        while (e + 2 < rest.len and rest[e + 2] == c) e += 1;
                        if (c == '*') run.bold = true else run.strike = true;
                        inner = rest[2..e];
                        used = e + 2;
                    }
                } else if (c == '*' and rest.len > 2 and rest[1] != ' ') if (std.mem.indexOfAnyPos(u8, rest, 1, "*\n")) |e| if (e > 1 and rest[e] == '*' and rest[e - 1] != ' ') {
                    run.italic = true;
                    inner = rest[1..e];
                    used = e + 1;
                };
            },
            'h' => if (std.mem.startsWith(u8, rest, "https://") or std.mem.startsWith(u8, rest, "http://")) {
                const stop = std.mem.indexOfAny(u8, rest, " \t\n<>") orelse rest.len;
                const link = std.mem.trimEnd(u8, rest[0..stop], ".,!?;:)'\"");
                if (link.len > 8) {
                    run.kind = .link;
                    run.text = link;
                    used = link.len;
                }
            },
            '@' => if (i == 0 or (!isWord(s[i - 1]) and s[i - 1] != '@')) {
                const n = handleLen(rest[1..]);
                if (n > 0) {
                    run.kind = .mention;
                    run.text = rest[1 .. n + 1];
                    used = n + 1;
                }
            },
            else => {},
        }
        if (used == 0) {
            i += 1;
            continue;
        }
        if (i > from) try out.append(a, plain(base, s[from..i]));
        if (inner) |x| try inlineRuns(a, x, run, out) else try out.append(a, run);
        i += used;
        from = i;
    }
    if (s.len > from) try out.append(a, plain(base, s[from..]));
}
fn plain(base: Run, text: []const u8) Run {
    var r = base;
    r.text = text;
    return r;
}

pub fn parse(a: Allocator, source: []const u8) Allocator.Error![]Block {
    var out: std.ArrayList(Block) = .empty;
    var rest = source;
    while (std.mem.indexOf(u8, rest, "```")) |start| {
        const end = std.mem.indexOfPos(u8, rest, start + 3, "```") orelse break;
        try lines(a, rest[0..start], &out);
        var code = rest[start + 3 .. end];
        // The first line may name the language.
        var lang: ?*const syntax.Lang = null;
        if (std.mem.indexOfScalar(u8, code, '\n')) |n| {
            const name = std.mem.trimEnd(u8, code[0..n], " \r");
            lang = syntax.find(name);
            const word = for (name) |c| {
                if (!isWord(c)) break false;
            } else true;
            if (word or lang != null) code = code[n + 1 ..];
        }
        // Fonts have no picture for a tab.
        const raw = std.mem.trimEnd(u8, code, "\n");
        const spaced = try std.mem.replaceOwned(u8, a, raw, "\t", "    ");
        try out.append(a, .{ .kind = .code, .text = spaced, .raw = raw, .lang = lang });
        rest = rest[end + 3 ..];
    }
    try lines(a, rest, &out);
    return out.items;
}

fn lines(a: Allocator, s: []const u8, out: *std.ArrayList(Block)) Allocator.Error!void {
    var quote = false;
    var text: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, s, '\n');
    var more = true;
    while (more) {
        const line = it.next();
        more = line != null;
        const q = if (line) |l| std.mem.startsWith(u8, l, "> ") else !quote;
        if (q != quote) {
            const body = std.mem.trim(u8, text.items, " \n");
            if (body.len > 0) {
                var runs: std.ArrayList(Run) = .empty;
                try inlineRuns(a, body, .{ .text = "" }, &runs);
                try out.append(a, .{ .kind = if (quote) .quote else .text, .runs = runs.items });
            }
            text = .empty;
            quote = q;
        }
        if (line) |l| {
            try text.appendSlice(a, if (q) l[2..] else l);
            try text.append(a, '\n');
        }
    }
}

/// Whether the text mentions somebody, whose `handle` has every digit. Fewer will do.
pub fn mentions(text: []const u8, handle: []const u8) bool {
    var at: usize = 0;
    while (std.mem.indexOfScalarPos(u8, text, at, '@')) |i| {
        at = i + 1;
        const n = handleLen(text[at..]);
        if (n > 0 and std.mem.startsWith(u8, handle, text[at..][0..n]) and (i == 0 or (!isWord(text[i - 1]) and text[i - 1] != '@'))) return true;
    }
    return false;
}

test "styles, links, mentions and leftovers" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const eq = std.testing.expectEqualStrings;
    const b = try parse(a, "hey **big *deal*** @Ana#0427, see https://a.dev/x. `**raw**` ~~no~~ me@Ana#0427");
    const r = b[0].runs;
    try eq("hey ", r[0].text);
    try std.testing.expect(r[1].bold and !r[1].italic);
    const kinds = .{ .mention, .link, .code };
    inline for (kinds, .{ "Ana#0427", "https://a.dev/x", "**raw**" }) |kind, want| {
        const hit = for (r) |x| {
            if (x.kind == kind) break x;
        } else return error.TestUnexpectedResult;
        try eq(want, hit.text);
    }
    var n: usize = 0;
    for (r) |x| n += @intFromBool(x.kind == .mention);
    try std.testing.expectEqual(1, n);
    const parts = try parse(a, "> q\nafter\n```ts\nlet a\n```");
    try std.testing.expectEqual(3, parts.len);
    try eq("let a", parts[2].text);
    try std.testing.expect(parts[2].lang == syntax.find("typescript").?);
    const cpp = try parse(a, "```c++\n\tint a;\n```");
    try eq("    int a;", cpp[0].text);
    const odd_name = try parse(a, "```what\nx\n```");
    try std.testing.expect(odd_name[0].lang == null);
    try eq("x", odd_name[0].text);
    for ([_][]const u8{ "", "**", "***", "****", "`", "```", "@", "http://", "~~~~", "*\n*", "> " }) |odd| _ = try parse(a, odd);
    try std.testing.expect(mentions("yo @Ana#0427!", "Ana#0427"));
    try std.testing.expect(!mentions("yo @Ana#04271", "Ana#0427"));
    const full = "Ana#0427-8153-2960";
    for ([_][]const u8{ "@Ana#0427", "@Ana#0427-8153,", "@Ana#0427-8153-2960", "@Ana#0427-ish" }) |t| try std.testing.expect(mentions(t, full));
    for ([_][]const u8{ "@Ana#0427-8154", "@Ana#0427-8153-2961", "@Ben#0427" }) |t| try std.testing.expect(!mentions(t, full));
}
