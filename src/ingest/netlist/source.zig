//! A netlist's files → one stream of cards, every include replaced by the
//! cards of the file it names: SPICE `.include`/`.inc`, `.lib <file>
//! <section>` (only the cards between that file's `.lib <section>` and
//! `.endl`) and Spectre `include`. A path is relative to the including
//! file's directory. The caller owns every read: the files are a table it
//! fills, and a missing one is either an error or, when asked, a request
//! the caller reads and retries with. Cycles and chains past
//! `max_include_depth` are refused. Cites: ngspice manual §2.6 (.include),
//! §2.7 (.lib), Spectre's `include` statement.
//!
//! Contents:
//! - `pub const File`, `pub const max_include_depth`, `pub const max_files`
//! - `pub fn expand(gpa: Allocator, files: []const File, dialect: Dialect, missing: ?*std.ArrayList([]const u8), diag: *Diagnostic) Error!Cards`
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

const Expander = struct {
    gpa: Allocator,
    files: []const File,
    missing: ?*std.ArrayList([]const u8),
    diag: *Diagnostic,
    out: *Cards,
    /// The files being expanded, outermost first.
    chain: *std.ArrayList(u16),

    /// Appends file `row`'s cards, or only those of `.lib` section
    /// `section`, expanding its includes.
    fn file(ex: *Expander, row: u16, dialect: Dialect, section: ?Tok) Error!void {
        if (ex.chain.items.len >= max_include_depth) return ex.fail(error.TooDeep, ex.files[row].path, 0);
        for (ex.chain.items) |open| if (open == row) return ex.fail(error.CyclicInclude, ex.files[row].path, 0);
        try ex.chain.append(ex.gpa, row);
        defer _ = ex.chain.pop();
        var cards = try lexer.lex(ex.gpa, ex.files[row].text, row, dialect, ex.diag);
        defer cards.deinit(ex.gpa);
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
            // when the cycle or depth error names no line of its own.
            if ((err == error.CyclicInclude or err == error.TooDeep) and ex.diag.line == 0) {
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
/// without, it is `MissingInclude`. `gpa` should be an arena: the cards
/// slice into the files.
pub fn expand(gpa: Allocator, files: []const File, dialect: Dialect, missing: ?*std.ArrayList([]const u8), diag: *Diagnostic) Error!Cards {
    assert(files.len > 0 and files.len <= max_files);
    var out: Cards = .{};
    var chain: std.ArrayList(u16) = .empty;
    defer chain.deinit(gpa);
    var ex: Expander = .{ .gpa = gpa, .files = files, .missing = missing, .diag = diag, .out = &out, .chain = &chain };
    try ex.file(0, dialect, null);
    try out.start.append(gpa, @intCast(out.toks.items.len));
    assert(out.start.items.len == out.dialect.items.len + 1);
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
