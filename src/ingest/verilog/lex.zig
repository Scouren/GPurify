//! Structural Verilog text → tokens and their lines, preprocessed:
//! comments and attributes dropped, escaped identifiers read without
//! their `\`, the compiler directives that select or name text applied
//! (`` `define `` without arguments, `` `undef ``, `` `ifdef ``,
//! `` `ifndef ``, `` `elsif ``, `` `else ``, `` `endif ``, a defined
//! `` `NAME `` expanded), the ones that say nothing about connectivity
//! skipped to the end of their line (`` `timescale ``, `` `celldefine ``,
//! `` `endcelldefine ``, `` `default_nettype ``, `` `resetall ``), and any
//! other refused. Cites IEEE 1364-2005 §19 (compiler directives). Ported
//! from crates/ingest/src/netlist/verilog.rs (`tokens`, `skip_block`).
//!
//! Contents:
//! - `pub const Tok`, `pub const max_conditional_depth`, `pub const max_macro_depth`
//! - `pub fn tokens(arena: Allocator, source: []const u8, defines: []const Define, diag: *Diagnostic) Error![]const Tok`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const netlist = @import("../netlist/root.zig");
const Error = netlist.Error;
const Diagnostic = netlist.Diagnostic;
const Define = netlist.Define;

/// One token: an identifier, a plain decimal number, any other literal
/// (a sized constant), or one punctuation character; and its line.
pub const Tok = struct { kind: enum { ident, number, constant, punct }, text: []const u8, number: u32 = 0, line: u32 };

/// The deepest `` `ifdef `` nesting a file may have.
pub const max_conditional_depth: u32 = 64;

/// The deepest a macro's text may expand other macros.
pub const max_macro_depth: u32 = 16;

/// One open conditional: whether its text is read now, whether a branch
/// has been read, whether the text around it is read, and where it opened.
const Cond = struct { active: bool, taken: bool, outer: bool, line: u32 };

const Lexer = struct {
    arena: Allocator,
    diag: *Diagnostic,
    out: std.ArrayList(Tok) = .empty,
    macros: std.StringHashMapUnmanaged([]const u8) = .empty,
    stack: std.ArrayList(Cond) = .empty,

    fn active(lx: *const Lexer) bool {
        return lx.stack.items.len == 0 or lx.stack.items[lx.stack.items.len - 1].active;
    }

    fn emit(lx: *Lexer, t: Tok) Error!void {
        if (lx.active()) try lx.out.append(lx.arena, t);
    }

    /// Lexes `source` from `first_line`; `depth` counts macro expansions,
    /// whose tokens all carry the line of the use.
    fn run(lx: *Lexer, source: []const u8, first_line: u32, depth: u32) Error!void {
        var at: usize = 0;
        var line: u32 = first_line;
        while (at < source.len) {
            const c = source[at];
            const next: u8 = if (at + 1 < source.len) source[at + 1] else 0;
            if (c == '\n') {
                line += @intFromBool(depth == 0);
                at += 1;
            } else if (std.ascii.isWhitespace(c)) {
                at += 1;
            } else if (c == '/' and next == '/') {
                while (at < source.len and source[at] != '\n') at += 1;
            } else if (c == '/' and next == '*') {
                try skipBlock(source, &at, &line, '/', "an unclosed /* comment", lx.diag);
            } else if (c == '(' and next == '*' and !(at + 2 < source.len and source[at + 2] == ')')) {
                // An attribute, `(* keep *)`, says nothing about connectivity.
                try skipBlock(source, &at, &line, ')', "an unclosed (* attribute", lx.diag);
            } else if (c == '`') {
                at = try lx.directive(source, at, line, depth);
            } else if (!lx.active()) {
                at += 1;
            } else if (c == '\\') {
                const end = wordEnd(source, at);
                try lx.emit(.{ .kind = .ident, .text = source[at + 1 .. end], .line = line });
                at = end;
            } else if (std.ascii.isAlphabetic(c) or c == '_') {
                const end = identEnd(source, at);
                try lx.emit(.{ .kind = .ident, .text = source[at..end], .line = line });
                at = end;
            } else if (std.ascii.isDigit(c) or c == '\'') {
                var end = at;
                while (end < source.len and (std.ascii.isAlphanumeric(source[end]) or source[end] == '_' or source[end] == '\'' or source[end] == '.' or source[end] == '?')) end += 1;
                const text = source[at..end];
                if (std.fmt.parseInt(u32, text, 10)) |n| {
                    try lx.emit(.{ .kind = .number, .text = text, .number = n, .line = line });
                } else |_| try lx.emit(.{ .kind = .constant, .text = text, .line = line });
                at = end;
            } else if (std.ascii.isPrint(c) and !std.ascii.isAlphanumeric(c)) {
                // Punctuation outside the subset is a token too, so the construct
                // it belongs to is named when refused.
                try lx.emit(.{ .kind = .punct, .text = source[at .. at + 1], .line = line });
                at += 1;
            } else {
                const len = std.unicode.utf8ByteSequenceLength(c) catch 1;
                lx.diag.set(line, "{s}", .{source[at..@min(source.len, at + len)]});
                return error.Unexpected;
            }
        }
    }

    /// The directive or macro use at `at` (a backtick); returns where the
    /// text after it starts.
    fn directive(lx: *Lexer, source: []const u8, at: usize, line: u32, depth: u32) Error!usize {
        const word_end = identEnd(source, at + 1);
        const word = source[at + 1 .. word_end];
        const line_end = std.mem.indexOfScalarPos(u8, source, word_end, '\n') orelse source.len;
        var rest_at = word_end;
        while (rest_at < line_end and (source[rest_at] == ' ' or source[rest_at] == '\t')) rest_at += 1;
        const name_end = identEnd(source, rest_at);
        const name = source[rest_at..name_end];
        const conditional = eql(word, "ifdef") or eql(word, "ifndef") or eql(word, "elsif");
        if (conditional and name.len == 0) return lx.fail(error.Unexpected, line, word);
        if (eql(word, "ifdef") or eql(word, "ifndef")) {
            if (lx.stack.items.len >= max_conditional_depth) return lx.fail(error.TooDeep, line, word);
            const outer = lx.active();
            const holds = lx.macros.contains(name) == eql(word, "ifdef");
            try lx.stack.append(lx.arena, .{ .active = outer and holds, .taken = holds, .outer = outer, .line = line });
            return name_end;
        }
        if (eql(word, "elsif") or eql(word, "else") or eql(word, "endif")) {
            if (lx.stack.items.len == 0) return lx.fail(error.Unexpected, line, word);
            const top = &lx.stack.items[lx.stack.items.len - 1];
            if (eql(word, "endif")) {
                _ = lx.stack.pop();
                return word_end;
            }
            const holds = eql(word, "else") or lx.macros.contains(name);
            top.active = top.outer and !top.taken and holds;
            top.taken = top.taken or holds;
            return if (eql(word, "else")) word_end else name_end;
        }
        if (!lx.active()) return word_end;
        if (eql(word, "define")) {
            if (name.len == 0) return lx.fail(error.Unexpected, line, word);
            if (name_end < source.len and source[name_end] == '(') return lx.fail(error.Unsupported, line, "a `define with arguments");
            if (std.mem.indexOfScalar(u8, source[name_end..line_end], '\\') != null) return lx.fail(error.Unsupported, line, "a `define continued over lines");
            var value = source[name_end..line_end];
            if (std.mem.indexOf(u8, value, "//")) |cut| value = value[0..cut];
            try lx.macros.put(lx.arena, name, std.mem.trim(u8, value, &std.ascii.whitespace));
            return line_end;
        }
        if (eql(word, "undef")) {
            _ = lx.macros.remove(name);
            return name_end;
        }
        for ([_][]const u8{ "timescale", "celldefine", "endcelldefine", "default_nettype", "resetall" }) |skip| {
            if (eql(word, skip)) return line_end;
        }
        const text = lx.macros.get(word) orelse return lx.fail(if (isDirective(word)) error.Unsupported else error.Unexpected, line, word);
        if (depth >= max_macro_depth) return lx.fail(error.TooDeep, line, word);
        try lx.run(text, line, depth + 1);
        return word_end;
    }

    fn fail(lx: *Lexer, err: Error, line: u32, what: []const u8) Error {
        lx.diag.set(line, "the compiler directive `{s}", .{what});
        return err;
    }
};

/// Splits Verilog text into tokens, the macros of `defines` defined first.
pub fn tokens(arena: Allocator, source: []const u8, defines: []const Define, diag: *Diagnostic) Error![]const Tok {
    var lx: Lexer = .{ .arena = arena, .diag = diag };
    for (defines) |d| try lx.macros.put(arena, d.name, d.value);
    try lx.run(source, 1, 0);
    if (lx.stack.items.len > 0) {
        diag.set(lx.stack.items[lx.stack.items.len - 1].line, "an `ifdef with no `endif", .{});
        return error.Unexpected;
    }
    return lx.out.items;
}

// ---- private ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// IEEE 1364-2005 §19's other directives, named when refused.
fn isDirective(word: []const u8) bool {
    for ([_][]const u8{ "include", "line", "unconnected_drive", "nounconnected_drive", "pragma", "begin_keywords", "end_keywords", "__FILE__", "__LINE__" }) |d| {
        if (eql(word, d)) return true;
    }
    return false;
}

fn identEnd(source: []const u8, at: usize) usize {
    var end = at;
    while (end < source.len and (std.ascii.isAlphanumeric(source[end]) or source[end] == '_' or source[end] == '$')) end += 1;
    return end;
}

fn wordEnd(source: []const u8, at: usize) usize {
    var end = at;
    while (end < source.len and !std.ascii.isWhitespace(source[end])) end += 1;
    return end;
}

/// Skips the `/* */` or `(* *)` opening at `at`, through its `*` and
/// `close`, counting the lines it spans.
fn skipBlock(source: []const u8, at: *usize, line: *u32, close: u8, what: []const u8, diag: *Diagnostic) Error!void {
    const start = line.*;
    at.* += 2;
    while (true) {
        if (at.* >= source.len) {
            diag.set(start, "{s}", .{what});
            return error.Unexpected;
        }
        if (source[at.*] == '*' and at.* + 1 < source.len and source[at.* + 1] == close) {
            at.* += 2;
            return;
        }
        line.* += @intFromBool(source[at.*] == '\n');
        at.* += 1;
    }
}

// ---- tests ----

test "ifdef selects text by the macros defined, nesting and elsif included" {
    // Oracle: IEEE 1364-2005 §19.4 worked by hand: with A defined and B
    // not, the kept identifiers are a1, b0 (B's else), c (the elsif A
    // branch), d (after the nest).
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const text =
        \\`ifdef A a1 `else a0 `endif
        \\`ifdef B b1 `else b0 `endif
        \\`ifdef B c0 `elsif A c `else c1 `endif
        \\`ifndef A `ifdef B x `endif `else d `endif
        \\`define W w
        \\`W
    ;
    const got = try tokens(arena.allocator(), text, &.{.{ .name = "A" }}, &diag);
    const want = [_][]const u8{ "a1", "b0", "c", "d", "w" };
    try std.testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try std.testing.expectEqualStrings(w, g.text);
    try std.testing.expectEqual(6, got[4].line);
    try std.testing.expectError(error.Unexpected, tokens(arena.allocator(), "`ifdef A\nx\n", &.{}, &diag));
    try std.testing.expectError(error.Unsupported, tokens(arena.allocator(), "`include \"a.v\"\n", &.{}, &diag));
}
