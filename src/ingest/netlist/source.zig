//! A netlist's files → one stream of cards, every include replaced by the
//! cards of the file it names: SPICE `.include`/`.inc`, `.lib <file>
//! <section>` (only the cards between that file's `.lib <section>` and
//! `.endl`) and Spectre `include`. A path is relative to the including
//! file's directory. The caller owns every read: the files are a table it
//! fills, and a missing one is either an error or, when asked, a request
//! the caller reads and retries with. Cycles, chains past
//! `max_include_depth` and expansions past a token capacity (a file may be
//! included many times without a cycle) are refused. Cites: ngspice manual §2.6 (.include),
//! §2.7 (.lib), Spectre's `include` statement.
//!
//! Contents:
//! - `pub const File`, `pub const max_include_depth`, `pub const max_files`, `pub const max_expanded_tokens`
//! - `pub fn expand(gpa: Allocator, files: []const File, dialect: Dialect, capacity: u32, missing: ?*std.ArrayList([]const u8), diag: *Diagnostic) Error!Cards`
//! - `pub fn resolve(gpa: Allocator, including: []const u8, target: []const u8) Allocator.Error![]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const netlist = @import("root.zig");
const Error = netlist.Error;
const Diagnostic = netlist.Diagnostic;
const lexer = @import("lex.zig");
const Dialect = lexer.Dialect;
const Tok = lexer.Tok;
const Cards = lexer.Cards;

/// One file of a netlist: the path it was read from, as `resolve` writes
/// paths, and its text. Row 0 is the netlist given; the rest are includes.
pub const File = struct { path: []const u8, text: []const u8 };

/// The longest chain of files including one another, the netlist given
/// counted: expansion recurses once per level.
pub const max_include_depth: u32 = 32;

/// The most files one netlist may read: a file row is a `u16`.
pub const max_files: u32 = std.math.maxInt(u16);

/// The most tokens one expansion may lex, counting a file once per time
/// it is included: without it a chain where each file includes the next
/// twice expands 2^31 times inside the depth cap. Sized from a reference
/// with its model library: every file of sky130_fd_pr, all corners, is
/// 51 MB in 884 files, 8.5 M words and 2.0 M `=` (measured), so at most
/// 12.5 M tokens; a 5 M-card hierarchical netlist at ~10 tokens a card is
/// 50 M more. 2^26 = 67 M holds both. At the cap the arena holds each
/// lexed token and its copy in the output, 2 * 24 B * 2^26 = 3.2 GB.
pub const max_expanded_tokens: u32 = 1 << 26;

const Expander = struct {
    gpa: Allocator,
    files: []const File,
    missing: ?*std.ArrayList([]const u8),
    diag: *Diagnostic,
    out: *Cards,
    /// The files being expanded, outermost first.
    chain: *std.ArrayList(u16),
    /// Tokens lexed so far, every inclusion of a file counted, and the
    /// most there may be.
    lexed: u64 = 0,
    capacity: u32,

    /// Appends file `row`'s cards, or only those of `.lib` section
    /// `section`, expanding its includes.
    fn file(ex: *Expander, row: u16, dialect: Dialect, section: ?Tok) Error!void {
        if (ex.chain.items.len >= max_include_depth) return ex.fail(error.TooDeep, ex.files[row].path, 0);
        for (ex.chain.items) |open| if (open == row) return ex.fail(error.CyclicInclude, ex.files[row].path, 0);
        try ex.chain.append(ex.gpa, row);
        defer _ = ex.chain.pop();
        var cards = try lexer.lex(ex.gpa, ex.files[row].text, row, dialect, ex.diag);
        defer cards.deinit(ex.gpa);
        ex.lexed += cards.toks.items.len;
        if (ex.lexed > ex.capacity) return ex.fail(error.TooLarge, ex.files[row].path, 0);
        var in_section = section == null;
        var found = section == null;
        for (0..cards.count()) |k| {
            const card = cards.card(k);
            const d = cards.dialect.items[k];
            const head = card[0];
            if (d == .spice and isWord(head.text, ".lib") and card.len == 2) {
                // `.lib <section>`: a section of a library file opens.
                const s = section orelse return ex.failTok(error.Unsupported, head);
                in_section = std.ascii.eqlIgnoreCase(card[1].text, s.text);
                found = found or in_section;
                continue;
            }
            if (d == .spice and isWord(head.text, ".endl")) {
                if (section == null) return ex.failTok(error.Unexpected, head);
                in_section = false;
                continue;
            }
            if (!in_section) continue;
            const is_include = d == .spice and (isWord(head.text, ".include") or isWord(head.text, ".inc"));
            const lib = d == .spice and isWord(head.text, ".lib");
            const spectre_include = d == .spectre and std.mem.eql(u8, head.text, "include");
            if (is_include or spectre_include) {
                if (card.len != 2) return ex.failTok(error.Unexpected, head);
                try ex.include(row, card[1], d, null);
            } else if (lib) {
                if (card.len != 3) return ex.failTok(error.Unexpected, head);
                try ex.include(row, card[1], d, card[2]);
            } else if (d == .spectre and std.mem.eql(u8, head.text, "ahdl_include")) {
                return ex.failTok(error.Unsupported, head);
            } else {
                try ex.out.start.append(ex.gpa, @intCast(ex.out.toks.items.len));
                try ex.out.dialect.append(ex.gpa, d);
                try ex.out.toks.appendSlice(ex.gpa, card);
            }
        }
        if (!found) return ex.failTok(error.Unexpected, section.?);
    }

    /// The file `name` (a token of file `row`) names, expanded in place.
    fn include(ex: *Expander, row: u16, name: Tok, d: Dialect, section: ?Tok) Error!void {
        const path = try resolve(ex.gpa, ex.files[row].path, unquote(name.text));
        const target = for (ex.files, 0..) |f, at| {
            if (std.mem.eql(u8, f.path, path)) break at;
        } else {
            const want = ex.missing orelse return ex.failTok(error.MissingInclude, name);
            for (want.items) |p| if (std.mem.eql(u8, p, path)) return;
            if (ex.files.len + want.items.len >= max_files) return ex.failTok(error.TooLarge, name);
            return want.append(ex.gpa, path);
        };
        ex.file(@intCast(target), d, section) catch |err| {
            // The include card is where the chain is seen from: name it
            // when the cycle, depth or size error names no line of its own.
            if ((err == error.CyclicInclude or err == error.TooDeep or err == error.TooLarge) and ex.diag.line == 0) {
                ex.diag.line = name.line;
                ex.diag.file = name.file;
            }
            return err;
        };
    }

    fn fail(ex: *Expander, err: Error, text: []const u8, line: u32) Error {
        ex.diag.set(line, "{s}", .{text});
        return err;
    }

    fn failTok(ex: *Expander, err: Error, t: Tok) Error {
        ex.diag.set(t.line, "{s}", .{t.text});
        ex.diag.file = t.file;
        return err;
    }
};

/// The cards of `files[0]` with every include expanded in place. With
/// `missing`, a file the table does not hold is appended to it (once) and
/// its include skipped, so the caller can read it and expand again;
/// without, it is `MissingInclude`. Past `capacity` tokens lexed
/// (`max_expanded_tokens` but in tests) it is `TooLarge`, the diagnostic
/// naming the include card whose file crossed it. `gpa` should be an
/// arena: the cards slice into the files.
pub fn expand(gpa: Allocator, files: []const File, dialect: Dialect, capacity: u32, missing: ?*std.ArrayList([]const u8), diag: *Diagnostic) Error!Cards {
    assert(files.len > 0 and files.len <= max_files);
    assert(capacity <= max_expanded_tokens);
    var out: Cards = .{};
    var chain: std.ArrayList(u16) = .empty;
    defer chain.deinit(gpa);
    var ex: Expander = .{ .gpa = gpa, .files = files, .missing = missing, .diag = diag, .out = &out, .chain = &chain, .capacity = capacity };
    try ex.file(0, dialect, null);
    try out.start.append(gpa, @intCast(out.toks.items.len));
    assert(out.start.items.len == out.dialect.items.len + 1);
    assert(out.toks.items.len <= ex.lexed and ex.lexed <= capacity);
    return out;
}

/// `target` as named from the file `including`: itself when absolute,
/// else beside `including`; `.` and `..` segments folded, so one file has
/// one spelling.
pub fn resolve(gpa: Allocator, including: []const u8, target: []const u8) Allocator.Error![]const u8 {
    const dir = std.fs.path.dirnamePosix(including) orelse "";
    const joined = if (std.fs.path.isAbsolutePosix(target) or dir.len == 0) target else try std.fmt.allocPrint(gpa, "{s}/{s}", .{ dir, target });
    var parts: std.ArrayList([]const u8) = .empty;
    defer parts.deinit(gpa);
    var it = std.mem.splitScalar(u8, joined, '/');
    while (it.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".")) continue;
        const last = if (parts.items.len > 0) parts.items[parts.items.len - 1] else "";
        if (std.mem.eql(u8, part, "..") and last.len > 0 and !std.mem.eql(u8, last, "..")) {
            _ = parts.pop();
            continue;
        }
        try parts.append(gpa, part);
    }
    const body = try std.mem.join(gpa, "/", parts.items);
    return if (joined.len > 0 and joined[0] == '/') std.fmt.allocPrint(gpa, "/{s}", .{body}) else body;
}

// ---- private ----

fn isWord(text: []const u8, word: []const u8) bool {
    return std.ascii.eqlIgnoreCase(text, word);
}

/// A file name without its quotes.
fn unquote(text: []const u8) []const u8 {
    if (text.len >= 2 and (text[0] == '"' or text[0] == '\'') and text[text.len - 1] == text[0]) return text[1 .. text.len - 1];
    return text;
}

// ---- tests ----

test "a relative include resolves beside the including file" {
    // Oracle: POSIX path arithmetic worked by hand.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("lib/models.sp", try resolve(a, "lib/top.sp", "models.sp"));
    try std.testing.expectEqualStrings("models.sp", try resolve(a, "lib/top.sp", "../models.sp"));
    try std.testing.expectEqualStrings("/pdk/m.sp", try resolve(a, "lib/top.sp", "/pdk/./m.sp"));
    try std.testing.expectEqualStrings("cells.sp", try resolve(a, "top.sp", "./cells.sp"));
    try std.testing.expectEqualStrings("../x.sp", try resolve(a, "top.sp", "../x.sp"));
}

test "an include chain that doubles is refused past the token capacity, naming the include card" {
    // Oracle: construct-from-answer, the tokens counted by hand. `f4.sp`
    // has 4 cards of 4 tokens (16); each of f0..f3 includes the next
    // twice (2 tokens a card, 4 a file), so the whole expansion lexes
    // 4 * (1 + 2 + 4 + 8) + 16 * 16 = 316 tokens and keeps 256. At 316
    // it reads; at 315 it is `TooLarge`, named at the include card in
    // f3.sp (line 2, its second) whose last copy of f4.sp crossed it.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_]File{
        .{ .path = "f0.sp", .text = ".include f1.sp\n.include f1.sp\n" },
        .{ .path = "f1.sp", .text = ".include f2.sp\n.include f2.sp\n" },
        .{ .path = "f2.sp", .text = ".include f3.sp\n.include f3.sp\n" },
        .{ .path = "f3.sp", .text = ".include f4.sp\n.include f4.sp\n" },
        .{ .path = "f4.sp", .text = "R1 a b 1\nR2 a b 1\nR3 a b 1\nR4 a b 1\n" },
    };
    var diag: Diagnostic = .{};
    const cards = try expand(a, &files, .spice, 316, null, &diag);
    try std.testing.expectEqual(256, cards.toks.items.len);
    try std.testing.expectError(error.TooLarge, expand(a, &files, .spice, 315, null, &diag));
    try std.testing.expectEqual(3, diag.file);
    try std.testing.expectEqual(2, diag.line);
    try std.testing.expectEqualStrings("f4.sp", diag.token());
}
