//! Splits code into pieces to colour. It only knows words, strings, comments and numbers, which
//! is enough to read by. Nothing here can fail: odd input is just plain.
const std = @import("std");

pub const Kind = enum { plain, keyword, constant, string, comment, number, call, key };
pub const Token = struct { kind: Kind, text: []const u8 };

pub const Lang = struct {
    names: []const []const u8,
    /// Separated by spaces.
    words: []const u8 = "",
    constants: []const u8 = "true false null",
    line: []const []const u8 = &.{"//"},
    block: ?[2][]const u8 = .{ "/*", "*/" },
    quotes: []const u8 = "\"'",
    /// Those of `quotes` that may go on over several lines.
    long: []const u8 = "",
    /// Three quotes begin a text over several lines.
    triple: bool = false,
    /// A single quote is around one letter, or means something else.
    letter: bool = false,
    /// What follows a name that something is given to.
    key: ?u8 = null,
    /// Names can have dashes.
    dash: bool = false,
    /// Capitals make no difference.
    any_case: bool = false,
    /// `#word` is a command to the compiler.
    hash: bool = false,
    /// Tags, with text between them.
    tags: bool = false,
};

const c_words = "auto break case char const continue default do double else enum extern float for goto if inline int long register restrict return short signed sizeof static struct switch typedef union unsigned void volatile while bool size_t";
const js_words = "async await break case catch class const continue debugger default delete do else export extends finally for from function get if import in instanceof let new of return set static super switch this throw try typeof var void while with yield";
const langs = [_]Lang{
    .{ .names = &.{ "python", "py", "py3", "python3", "gd", "gdscript" }, .words = "and as assert async await break case class continue def del elif else except finally for from func global if import in is lambda match nonlocal not or pass raise return self try var while with yield", .constants = "True False None true false null", .line = &.{"#"}, .block = null, .triple = true },
    .{ .names = &.{ "javascript", "js", "jsx", "mjs", "cjs", "node" }, .words = js_words, .constants = "true false null undefined NaN Infinity", .quotes = "\"'`", .long = "`" },
    .{ .names = &.{ "typescript", "ts", "tsx", "mts" }, .words = js_words ++ " abstract any as asserts boolean declare enum implements interface is keyof namespace never number object private protected public readonly satisfies string symbol type unknown", .constants = "true false null undefined NaN Infinity", .quotes = "\"'`", .long = "`" },
    .{ .names = &.{ "json", "json5", "jsonc" }, .key = ':' },
    .{ .names = &.{ "c", "h" }, .words = c_words, .constants = "true false NULL nullptr", .hash = true },
    .{ .names = &.{ "cpp", "c++", "cc", "cxx", "hpp", "ino", "arduino" }, .words = c_words ++ " alignas alignof catch class concept consteval constexpr constinit const_cast co_await co_return co_yield decltype delete dynamic_cast explicit final friend mutable namespace new noexcept operator override private protected public reinterpret_cast requires static_assert static_cast template this throw try typename using virtual", .constants = "true false NULL nullptr", .hash = true },
    .{ .names = &.{ "csharp", "cs", "c#" }, .words = "abstract as async await base bool break byte case catch char checked class const continue decimal default delegate do double else enum event explicit extern finally fixed float for foreach get if implicit in init int interface internal is lock long namespace new object operator out override params private protected public readonly record ref return sbyte sealed set short sizeof static string struct switch this throw try typeof uint ulong unchecked unsafe ushort using var virtual void volatile when where while yield", .hash = true },
    .{ .names = &.{"java"}, .words = "abstract assert boolean break byte case catch char class continue default do double else enum extends final finally float for if implements import instanceof int interface long native new package permits private protected public record return sealed short static strictfp super switch synchronized this throw throws transient try var void volatile while yield", .triple = true },
    .{ .names = &.{ "kotlin", "kt", "kts" }, .words = "abstract as break by catch class companion constructor continue data do else enum final finally for fun if import in init inline interface internal is it lateinit object open operator out override package private protected public return sealed super suspend this throw try typealias val var when where while", .triple = true },
    .{ .names = &.{"swift"}, .words = "actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough fileprivate final for func get guard if import in init inout internal is lazy let mutating open operator override private protocol public repeat rethrows return self Self set some static struct subscript super switch throw throws try typealias unowned var weak where while", .constants = "true false nil", .triple = true, .quotes = "\"", .hash = true },
    .{ .names = &.{ "go", "golang" }, .words = "any bool break byte case chan const continue default defer else error fallthrough float32 float64 for func go goto if import int int32 int64 interface map package range return rune select string struct switch type uint uint32 uint64 var", .constants = "true false nil iota", .quotes = "\"'`", .long = "`" },
    .{ .names = &.{ "rust", "rs" }, .words = "as async await bool box break char const continue crate dyn else enum extern f32 f64 fn for i8 i16 i32 i64 i128 if impl in isize let loop match mod move mut pub ref return self Self static str struct super trait type u8 u16 u32 u64 u128 union unsafe use usize where while", .constants = "true false None Some Ok Err", .long = "\"", .letter = true },
    .{ .names = &.{"zig"}, .words = "align allowzero and anyframe anytype asm bool break callconv catch comptime const continue defer else enum errdefer error export extern f32 f64 fn for i32 i64 if inline isize linksection noalias noreturn opaque or orelse packed pub resume return struct suspend switch test threadlocal try type u8 u16 u32 u64 union unreachable usingnamespace usize var void volatile while", .constants = "true false null undefined", .block = null, .letter = true },
    .{ .names = &.{ "lua", "luau" }, .words = "and break continue do else elseif end export for function goto if in local not or repeat return self then type until while", .constants = "true false nil", .line = &.{"--"}, .block = .{ "--[[", "]]" } },
    .{ .names = &.{ "ruby", "rb" }, .words = "alias and attr_accessor attr_reader begin break case class def defined do else elsif end ensure extend for if in include module next not or private protected public raise redo require rescue retry return self super then undef unless until when while yield", .constants = "true false nil", .line = &.{"#"}, .block = .{ "=begin", "=end" } },
    .{ .names = &.{"php"}, .words = "abstract and array as break callable case catch class clone const continue declare default do echo else elseif enum extends final finally fn for foreach function global if implements include include_once instanceof interface isset list match namespace new or print private protected public readonly require require_once return static switch throw trait try unset use var while yield", .constants = "true false null TRUE FALSE NULL", .line = &.{ "//", "#" }, .long = "\"'" },
    .{ .names = &.{ "bash", "sh", "shell", "zsh", "fish", "console", "dockerfile", "docker", "makefile", "make" }, .words = "alias break case cd continue do done echo elif else end esac eval exec exit export fi for function if in local read return set shift source sudo switch then trap unset until while FROM RUN CMD COPY ADD ENV ARG WORKDIR EXPOSE ENTRYPOINT USER VOLUME", .constants = "true false", .line = &.{"#"}, .block = null, .long = "\"'", .dash = true, .key = '=' },
    .{ .names = &.{ "powershell", "ps1", "ps" }, .words = "begin break catch class continue do else elseif end exit filter finally for foreach function if in param process return switch throw trap try until while", .constants = "", .line = &.{"#"}, .block = .{ "<#", "#>" }, .long = "\"'", .dash = true, .any_case = true },
    .{ .names = &.{ "sql", "mysql", "postgres", "postgresql", "sqlite" }, .words = "add all alter and as asc between by case check column constraint create cross database default delete desc distinct drop else end exists foreign from full group having if in index inner insert into is join key left like limit not offset on or order outer primary references returning right select set table then union unique update using values view when where with int integer text varchar boolean timestamp date", .line = &.{"--"}, .any_case = true },
    .{ .names = &.{ "css", "scss", "sass", "less" }, .words = "important", .constants = "auto none inherit initial unset", .line = &.{}, .key = ':', .dash = true },
    .{ .names = &.{ "yaml", "yml" }, .constants = "true false null yes no on off", .line = &.{"#"}, .block = null, .key = ':', .dash = true },
    .{ .names = &.{ "toml", "ini", "conf", "cfg", "env", "properties", "desktop" }, .constants = "true false", .line = &.{ "#", ";" }, .block = null, .triple = true, .key = '=', .dash = true },
    .{ .names = &.{ "html", "xml", "svg", "svelte", "vue", "htm" }, .line = &.{}, .block = .{ "<!--", "-->" }, .long = "\"'", .dash = true, .tags = true },
};

/// The language that goes by this name.
pub fn find(name: []const u8) ?*const Lang {
    for (&langs) |*l| for (l.names) |n| if (std.ascii.eqlIgnoreCase(n, name)) return l;
    return null;
}

fn listed(list: []const u8, word: []const u8, any_case: bool) bool {
    var it = std.mem.tokenizeScalar(u8, list, ' ');
    while (it.next()) |w| if (if (any_case) std.ascii.eqlIgnoreCase(w, word) else std.mem.eql(u8, w, word)) return true;
    return false;
}
fn begins(b: u8) bool {
    return std.ascii.isAlphabetic(b) or b == '_' or b == '$' or b >= 0x80;
}

pub const Scanner = struct {
    lang: *const Lang,
    s: []const u8,
    at: usize = 0,
    in_tag: bool = false,

    /// The next piece. Together they are all of the text, in order.
    pub fn next(x: *Scanner) ?Token {
        if (x.at >= x.s.len) return null;
        const from = x.at;
        const kind, const end = x.look();
        x.at = std.math.clamp(end, from + 1, x.s.len);
        return .{ .kind = kind, .text = x.s[from..x.at] };
    }

    fn has(x: *const Scanner, at: usize, what: []const u8) bool {
        return std.mem.startsWith(u8, x.s[@min(at, x.s.len)..], what);
    }
    fn after(x: *const Scanner, from: usize, what: []const u8) usize {
        return if (std.mem.indexOfPos(u8, x.s, @min(from, x.s.len), what)) |i| i + what.len else x.s.len;
    }
    fn lineEnd(x: *const Scanner, from: usize) usize {
        return std.mem.indexOfScalarPos(u8, x.s, from, '\n') orelse x.s.len;
    }
    fn wordEnd(x: *const Scanner, from: usize) usize {
        var i = from;
        while (i < x.s.len and (begins(x.s[i]) or std.ascii.isDigit(x.s[i]) or (x.lang.dash and x.s[i] == '-'))) i += 1;
        return i;
    }
    /// Whether a name or text that ends here is followed by what gives it a value.
    fn isKey(x: *const Scanner, end: usize) bool {
        const k = x.lang.key orelse return false;
        var i = end;
        while (i < x.s.len and x.s[i] == ' ') i += 1;
        return i < x.s.len and x.s[i] == k and !x.has(i + 1, "/") and !x.has(i + 1, "=");
    }

    fn look(x: *Scanner) struct { Kind, usize } {
        const l = x.lang;
        const s = x.s;
        const i = x.at;
        const b = s[i];
        if (l.block) |k| if (x.has(i, k[0])) return .{ .comment, x.after(i + k[0].len, k[1]) };
        if (l.tags and !x.in_tag) {
            if (b != '<') return .{ .plain, std.mem.indexOfScalarPos(u8, s, i, '<') orelse s.len };
            var j = i + 1;
            while (j < s.len and (s[j] == '/' or s[j] == '!' or s[j] == '?')) j += 1;
            const end = x.wordEnd(j);
            if (end == j) return .{ .plain, i + 1 };
            x.in_tag = true;
            return .{ .keyword, end };
        }
        if (l.tags and b == '>') {
            x.in_tag = false;
            return .{ .keyword, i + 1 };
        }
        // `$#` and `a#b` are no comments.
        const free = i == 0 or std.ascii.isWhitespace(s[i - 1]) or std.mem.indexOfScalar(u8, ";,()[]{}:", s[i - 1]) != null;
        for (l.line) |mark| if (x.has(i, mark) and (mark[0] != '#' or free)) return .{ .comment, x.lineEnd(i) };
        if (l.triple) for ([_][]const u8{ "\"\"\"", "'''" }) |q| if (x.has(i, q)) return .{ .string, x.after(i + 3, q) };
        // A line of text in Zig.
        if (l.letter and l.block == null and x.has(i, "\\\\")) return .{ .string, x.lineEnd(i) };
        if (std.mem.indexOfScalar(u8, l.quotes, b) != null) {
            const long = std.mem.indexOfScalar(u8, l.long, b) != null;
            if (l.letter and b == '\'') {
                const n = if (x.has(i + 1, "\\")) std.mem.indexOfScalarPos(u8, s, @min(i + 3, s.len), '\'') orelse return .{ .plain, i + 1 } else i + 1 + (if (i + 1 < s.len) std.unicode.utf8ByteSequenceLength(s[i + 1]) catch 1 else 0);
                return if (n < s.len and n < i + 14 and s[n] == '\'') .{ .string, n + 1 } else .{ .plain, i + 1 };
            }
            var j = i + 1;
            while (j < s.len) : (j += 1) {
                if (s[j] == '\\') j += 1 else if (s[j] == b) {
                    j += 1;
                    break;
                } else if (s[j] == '\n' and !long) break;
            }
            j = @min(j, s.len);
            return .{ if (x.isKey(j)) .key else .string, j };
        }
        if (std.ascii.isDigit(b)) {
            var j = i + 1;
            while (j < s.len and (std.ascii.isAlphanumeric(s[j]) or s[j] == '_' or (s[j] == '.' and j + 1 < s.len and std.ascii.isDigit(s[j + 1])))) j += 1;
            return .{ .number, j };
        }
        if ((b == '@' or (b == '#' and l.hash)) and i + 1 < s.len and begins(s[i + 1])) return .{ if (b == '@') .call else .keyword, x.wordEnd(i + 1) };
        if (begins(b)) {
            const end = x.wordEnd(i);
            const word = s[i..end];
            if (x.in_tag) return .{ .key, end };
            if (x.isKey(end)) return .{ .key, end };
            if (listed(l.constants, word, l.any_case)) return .{ .constant, end };
            // `a.type` is only a name.
            const member = i > 0 and s[i - 1] == '.' and !(i > 1 and s[i - 2] == '.');
            if (!member and listed(l.words, word, l.any_case)) return .{ .keyword, end };
            return .{ if (x.has(end, "(")) .call else .plain, end };
        }
        // Everything up to where something could begin again.
        return .{ .plain, i + 1 };
    }
};

fn expectKind(lang: []const u8, code: []const u8, want: []const u8, kind: Kind) !void {
    var x: Scanner = .{ .lang = find(lang).?, .s = code };
    while (x.next()) |t| if (std.mem.eql(u8, t.text, want)) return std.testing.expectEqual(kind, t.kind);
    std.debug.print("no piece \"{s}\" in {s}\n", .{ want, code });
    return error.TestUnexpectedResult;
}

test "finds what to colour" {
    const py = "@app.get\nasync def hi(name): # say 'hi'\n    \"\"\"two\n    lines\"\"\"\n    return f\"a\\\"b\" + str(0x1F) if name else None";
    inline for (.{ .{ "def", .keyword }, .{ "hi", .call }, .{ "# say 'hi'", .comment }, .{ "\"\"\"two\n    lines\"\"\"", .string }, .{ "\"a\\\"b\"", .string }, .{ "0x1F", .number }, .{ "None", .constant }, .{ "name", .plain }, .{ "@app", .call } }) |t| try expectKind("PY", py, t[0], t[1]);
    try expectKind("rust", "fn f<'a>(x: &'a str) { 'x' }", "'x'", .string);
    try expectKind("rust", "fn f<'a>(x: &'a str) { 'x' }", "str", .keyword);
    try expectKind("js", "`a\nb` + x.type", "`a\nb`", .string);
    try expectKind("ts", "x.type", "type", .plain);
    try expectKind("json", "{\"a\": \"b\"}", "\"a\"", .key);
    try expectKind("json", "{\"a\": \"b\"}", "\"b\"", .string);
    try expectKind("sql", "SELECT 1 -- one", "SELECT", .keyword);
    try expectKind("lua", "--[[ a\nb ]] local x", "--[[ a\nb ]]", .comment);
    try expectKind("sh", "echo $# # count", "# count", .comment);
    try expectKind("html", "it's <a href=\"x\">if</a>", "href", .key);
    try expectKind("html", "it's <a href=\"x\">if</a>", "if", .plain);
    try expectKind("c++", "#include <a>\nint x;", "#include", .keyword);
    try expectKind("yaml", "my-key: http://a", "my-key", .key);
    try std.testing.expect(find("nonsense") == null and find("") == null);
}

test "every piece in order is the text, whatever it is" {
    var random: std.Random.DefaultPrng = .init(7);
    const r = random.random();
    const parts = [_][]const u8{ "\"", "'", "`", "\\", "\n", " ", "/*", "*/", "//", "#", "--[[", "]]", "<", ">", "<!--", "\"\"\"", "a", "if", "9", ".", "é", "\xff", "@", "$", ":", "=", "(", "-" };
    for (&langs) |*l| for (0..400) |_| {
        var buf: [256]u8 = undefined;
        var n: usize = 0;
        for (0..r.uintLessThan(usize, 40)) |_| {
            const p = parts[r.uintLessThan(usize, parts.len)];
            @memcpy(buf[n..][0..p.len], p);
            n += p.len;
        }
        var x: Scanner = .{ .lang = l, .s = buf[0..n] };
        var at: usize = 0;
        while (x.next()) |t| {
            try std.testing.expect(t.text.len > 0 and t.text.ptr == buf[at..].ptr);
            at += t.text.len;
        }
        try std.testing.expectEqual(n, at);
    };
}
