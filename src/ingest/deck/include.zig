//! `include "file.deck"` (D57): a deck split over files. The caller reads
//! the files (`Files`, a request loop: `next` names a file to read,
//! `provide` hands its text or says it cannot be read), and the parser
//! reads them as one text: each included file's text spliced in after the
//! `include` line naming it (a path relative to the including file), the
//! `include` line itself left unread. A file that cannot be read, a cycle, a chain deeper
//! than `max_depth` and a malformed `include` line are coded diagnostics
//! at the `include` line, in the file that holds it. A `layermap` line's
//! file (and the `.lyp` a `.lyt` names) is requested the same way and
//! carried as a `.layermap` file, never spliced: the parser reads it
//! (parse/layermap.zig). The language: docs/src/reference/deck/include.md.
//!
//! Contents:
//! - `pub const DeckFile`, `DeckFile.Kind`, `pub const max_depth`, `pub const max_files`
//! - `pub const Files = struct`, `Files.init`, `Files.next`, `Files.provide`
//! - `pub const Segment`, `pub const Joined = struct`, `pub fn join(arena: Allocator, files: []const DeckFile, gpa: Allocator, errors: *std.ArrayList(Diagnostic)) Allocator.Error!Joined`
//! - `pub fn place(segments: []const Segment, offset: u32) struct { file: u32, at: u32 }`
//! - `pub fn relative(arena: Allocator, from: []const u8, path: []const u8) Allocator.Error![]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const lex = @import("lex.zig");
const Token = lex.Token;
const diagnostic = @import("diagnostic.zig");
const Diagnostic = diagnostic.Diagnostic;
const Code = diagnostic.Code;
const layermap = @import("../layermap.zig");

/// One file of a deck: its path (the deck file's as the caller names it;
/// an included one's joined to its includer's directory), its text, or
/// null when it could not be read, and whether it is deck text or a
/// layer map a `layermap` line names.
pub const DeckFile = struct {
    name: []const u8,
    text: ?[]const u8,
    kind: Kind = .deck,

    /// Deck text, spliced by `include`, or a map a `layermap` line reads.
    pub const Kind = enum(u8) { deck, layermap };
};

/// How many `include`s deep a chain may go below the deck file.
pub const max_depth = 16;

/// How many files one deck may read.
pub const max_files = 256;

/// The files a deck reads, grown by its caller: `next` names the next
/// file an `include` line asks for, `provide` gives its text. Every list
/// grows in the caller's arena.
pub const Files = struct {
    list: std.ArrayList(DeckFile) = .empty,
    /// Files scanned for `include` lines so far.
    scanned: u32 = 0,
    /// Paths asked for and not yet provided, oldest first, and what each is.
    wanted: std.ArrayList([]const u8) = .empty,
    wanted_kind: std.ArrayList(DeckFile.Kind) = .empty,

    /// The deck file `name` with its text.
    pub fn init(arena: Allocator, name: []const u8, text: []const u8) Allocator.Error!Files {
        var f: Files = .{};
        try f.list.append(arena, .{ .name = name, .text = text });
        return f;
    }

    /// The next path to read, or null when every file an `include` names
    /// is read (or `max_files` are).
    pub fn next(f: *Files, arena: Allocator) Allocator.Error!?[]const u8 {
        var steps: u32 = 0;
        while (f.wanted.items.len == 0 and f.scanned < f.list.items.len) : (steps += 1) {
            assert(steps < max_files);
            const file = f.list.items[f.scanned];
            f.scanned += 1;
            const text = file.text orelse continue;
            if (file.kind == .layermap) {
                try f.propertiesOf(arena, file);
                continue;
            }
            var ignored: std.ArrayList(Diagnostic) = .empty;
            const toks = try lex.lex(arena, text, &ignored);
            for (0..toks.len) |i| {
                const line = includeAt(toks, text, i, "include") orelse includeAt(toks, text, i, "layermap") orelse continue;
                const path = try relative(arena, file.name, unquote(text, toks[line.path]));
                if (f.known(path)) continue;
                try f.wanted.append(arena, path);
                try f.wanted_kind.append(arena, if (std.mem.eql(u8, text[toks[i].start..toks[i].end], "include")) .deck else .layermap);
            }
        }
        if (f.wanted.items.len == 0 or f.list.items.len >= max_files) return null;
        return f.wanted.items[0];
    }

    /// Gives the path `next` returned its text, or null: it could not be read.
    pub fn provide(f: *Files, arena: Allocator, path: []const u8, text: ?[]const u8) Allocator.Error!void {
        assert(f.wanted.items.len > 0 and std.mem.eql(u8, f.wanted.items[0], path));
        _ = f.wanted.orderedRemove(0);
        const kind = f.wanted_kind.orderedRemove(0);
        try f.list.append(arena, .{ .name = path, .text = text, .kind = kind });
        assert(f.list.items.len <= max_files);
    }

    /// Asks for the `.lyp` a `.lyt` map names, beside it; a map that does
    /// not read is left to the parser's error.
    fn propertiesOf(f: *Files, arena: Allocator, file: DeckFile) Allocator.Error!void {
        if (layermap.formatOf(file.name) != .lyt) return;
        var map: layermap.Map = .{};
        var diag: layermap.Diagnostic = .{};
        layermap.readInto(arena, file.text.?, .lyt, &map, &diag) catch |err| if (err == error.OutOfMemory) return error.OutOfMemory else return;
        const named = map.properties_file orelse return;
        const path = try relative(arena, file.name, named);
        if (f.known(path)) return;
        try f.wanted.append(arena, path);
        try f.wanted_kind.append(arena, .layermap);
    }

    fn known(f: *const Files, path: []const u8) bool {
        for (f.list.items) |file| if (std.mem.eql(u8, file.name, path)) return true;
        for (f.wanted.items) |w| if (std.mem.eql(u8, w, path)) return true;
        return false;
    }
};

/// A run of one file's text in the joined text: from `src` (in the joined
/// text) on, file `file`'s text from `at` on, up to the next segment.
pub const Segment = struct { src: u32, file: u32, at: u32 };

/// The deck as one text in reading order: each file's text with every
/// included file's text spliced in after its `include` line, so offsets
/// grow in the order the parser reads; the tokens of that text with the
/// `include` lines left out; and the segments mapping it back to files.
pub const Joined = struct {
    src: []const u8,
    toks: []const Token,
    /// Ascending by `src`; the first starts at 0.
    segments: []const Segment,
    /// The files read, the deck file first, in the order first included.
    read: []const []const u8,
};

const Line = struct { word: usize, path: usize };

/// What `join` threads through its recursion.
const Joiner = struct {
    arena: Allocator,
    files: []const DeckFile,
    lexed: []const []const Token,
    lex_errors: []const []const Diagnostic,
    errors: *std.ArrayList(Diagnostic),
    src: std.ArrayList(u8) = .empty,
    out: std.ArrayList(Token) = .empty,
    segments: std.ArrayList(Segment) = .empty,
    /// The chain of files being expanded, the deck file first.
    stack: std.ArrayList(usize) = .empty,
    read: std.ArrayList([]const u8) = .empty,
    /// The segment being written: where it started in the joined text and
    /// in its file.
    seg_src: u32 = 0,
    seg_at: u32 = 0,

    fn expand(j: *Joiner, file: usize, depth: u32) Allocator.Error!void {
        assert(depth <= max_depth);
        assert(j.files[file].text != null);
        const text = j.files[file].text.?;
        try j.stack.append(j.arena, file);
        defer _ = j.stack.pop();
        try j.begin(file, 0);
        const first_read = for (j.read.items) |r| {
            if (std.mem.eql(u8, r, j.files[file].name)) break false;
        } else true;
        if (first_read) try j.read.append(j.arena, j.files[file].name);
        // The file's lexing errors, once, each placed as its segment is
        // written (they come in text order).
        const lex_errors = if (first_read) j.lex_errors[file] else &.{};
        var e: usize = 0;
        const toks = j.lexed[file];
        const end = toks.len - 1; // the eof; a newline precedes it
        var i: usize = 0;
        while (i < end) : (i += 1) {
            const t = toks[i];
            const first = i == 0 or toks[i - 1].tok == .newline;
            while (e < lex_errors.len and lex_errors[e].start < t.start) : (e += 1) try j.lexError(lex_errors[e]);
            if (!(first and t.tok == .ident and std.mem.eql(u8, text[t.start..t.end], "include"))) {
                try j.out.append(j.arena, j.moved(t));
                continue;
            }
            // The statement's tokens, to its newline.
            var stop = i + 1;
            while (toks[stop].tok != .newline) stop += 1;
            defer i = stop - 1;
            if (stop != i + 2 or toks[i + 1].tok != .str) {
                try j.fail(.{ t.start, toks[stop - 1].end }, .E3204, "`include` takes one file name in quotes: include \"file.deck\"", .{});
                continue;
            }
            const quoted: [2]u32 = .{ toks[i + 1].start, toks[i + 1].end };
            const path = try relative(j.arena, j.files[file].name, text[quoted[0] + 1 .. quoted[1] - 1]);
            const target = for (j.files, 0..) |f, k| {
                if (std.mem.eql(u8, f.name, path)) break k;
            } else null;
            const k = target orelse {
                try j.fail(quoted, .E3201, "{s} was not read; a deck reads at most {d} files", .{ path, max_files });
                continue;
            };
            if (j.files[k].kind != .deck) {
                try j.fail(quoted, .E3201, "{s} is read as a layer map, not deck text", .{path});
                continue;
            }
            if (j.files[k].text == null) {
                try j.fail(quoted, .E3201, "cannot read {s}", .{path});
                continue;
            }
            if (std.mem.indexOfScalar(usize, j.stack.items, k)) |at| {
                var chain: std.ArrayList(u8) = .empty;
                for (j.stack.items[at..]) |f| try chain.print(j.arena, "{s} -> ", .{j.files[f].name});
                try j.fail(quoted, .E3202, "include cycle: {s}{s}", .{ chain.items, path });
                continue;
            }
            if (depth + 1 > max_depth) {
                try j.fail(quoted, .E3203, "includes nest past {d} files deep", .{max_depth});
                continue;
            }
            // This file's text up to the include line's newline, then the
            // included file, then this file again from the newline.
            const cut = toks[stop].start;
            while (e < lex_errors.len and lex_errors[e].start < cut) : (e += 1) try j.lexError(lex_errors[e]);
            try j.close(file, cut);
            try j.expand(k, depth + 1);
            try j.begin(file, cut);
        }
        while (e < lex_errors.len) : (e += 1) try j.lexError(lex_errors[e]);
        try j.close(file, @intCast(text.len));
    }

    fn lexError(j: *Joiner, d: Diagnostic) Allocator.Error!void {
        var placed = d;
        placed.start = j.here(d.start);
        placed.end = j.here(d.end);
        try j.errors.append(j.arena, placed);
    }

    /// Starts a segment of `file` at its offset `at`.
    fn begin(j: *Joiner, file: usize, at: u32) Allocator.Error!void {
        j.seg_src = @intCast(j.src.items.len);
        j.seg_at = at;
        try j.segments.append(j.arena, .{ .src = j.seg_src, .file = @intCast(file), .at = at });
    }

    /// Ends the current segment of `file` at its offset `to`.
    fn close(j: *Joiner, file: usize, to: u32) Allocator.Error!void {
        assert(to >= j.seg_at);
        try j.src.appendSlice(j.arena, j.files[file].text.?[j.seg_at..to]);
        assert(j.src.items.len == j.seg_src + (to - j.seg_at));
    }

    /// Offset `at` of the file being written, in the joined text.
    fn here(j: *const Joiner, at: u32) u32 {
        assert(at >= j.seg_at);
        return j.seg_src + (at - j.seg_at);
    }

    fn moved(j: *const Joiner, t: Token) Token {
        return .{ .tok = t.tok, .start = j.here(t.start), .end = j.here(t.end), .unit_at = if (t.tok == .num) j.here(t.unit_at) else 0 };
    }

    fn fail(j: *Joiner, span: [2]u32, code: Code, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        try j.errors.append(j.arena, .{ .message = try std.fmt.allocPrint(j.arena, fmt, args), .code = code, .start = j.here(span[0]), .end = j.here(span[1]) });
    }
};

/// Joins `files` (the deck file first) in reading order; `include` errors
/// go to `errors` with their codes, spans in the joined text.
pub fn join(arena: Allocator, files: []const DeckFile, gpa: Allocator, errors: *std.ArrayList(Diagnostic)) Allocator.Error!Joined {
    assert(files.len >= 1 and files[0].text != null);
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const s = scratch.allocator();
    // Each file lexed alone, so the deck file's tokens are what a one-file
    // parse reads, then placed where the file lands in the joined text.
    const lexed = try s.alloc([]const Token, files.len);
    const lex_errors = try s.alloc([]const Diagnostic, files.len);
    for (files, lexed, lex_errors) |file, *toks, *errs| {
        var own: std.ArrayList(Diagnostic) = .empty;
        toks.* = if (file.text != null and file.kind == .deck) try lex.lex(s, file.text.?, &own) else &.{};
        errs.* = own.items;
    }
    var j: Joiner = .{ .arena = arena, .files = files, .lexed = lexed, .lex_errors = lex_errors, .errors = errors };
    try j.expand(0, 0);
    const eof: u32 = @intCast(j.src.items.len);
    try j.out.append(arena, .{ .tok = .eof, .start = eof, .end = eof });
    assert(j.segments.items[0].src == 0);
    return .{ .src = j.src.items, .toks = j.out.items, .segments = j.segments.items, .read = j.read.items };
}

/// Where joined offset `offset` lies: its file and the offset in that file.
pub fn place(segments: []const Segment, offset: u32) struct { file: u32, at: u32 } {
    assert(segments.len > 0 and segments[0].src == 0);
    var lo: usize = 0;
    var hi: usize = segments.len;
    // The last segment starting at or before `offset`.
    while (hi - lo > 1) {
        const mid = lo + (hi - lo) / 2;
        if (segments[mid].src <= offset) lo = mid else hi = mid;
    }
    const seg = segments[lo];
    assert(seg.src <= offset);
    return .{ .file = seg.file, .at = seg.at + (offset - seg.src) };
}

/// `path` as named by an `include` in `from`: joined to `from`'s directory,
/// `.` and `..` resolved where they can be.
pub fn relative(arena: Allocator, from: []const u8, path: []const u8) Allocator.Error![]const u8 {
    const dir = std.fs.path.dirnamePosix(from) orelse "";
    const whole = if (path.len > 0 and path[0] == '/') path else try std.fmt.allocPrint(arena, "{s}{s}{s}", .{ dir, if (dir.len > 0) "/" else "", path });
    var parts: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, whole, '/');
    while (it.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".")) continue;
        const last = if (parts.items.len > 0) parts.items[parts.items.len - 1] else "..";
        if (std.mem.eql(u8, part, "..") and !std.mem.eql(u8, last, "..")) {
            _ = parts.pop();
        } else try parts.append(arena, part);
    }
    const joined = try std.mem.join(arena, "/", parts.items);
    return if (whole[0] == '/') std.fmt.allocPrint(arena, "/{s}", .{joined}) else joined;
}

// ---- private ----

/// The `<word> "path"` statement starting at token `i`, if it is one:
/// `word` (`include` or `layermap`) first on its line, then a string.
fn includeAt(toks: []const Token, text: []const u8, i: usize, word: []const u8) ?Line {
    if (toks[i].tok != .ident or (i > 0 and toks[i - 1].tok != .newline)) return null;
    if (!std.mem.eql(u8, text[toks[i].start..toks[i].end], word)) return null;
    if (i + 1 >= toks.len or toks[i + 1].tok != .str) return null;
    return .{ .word = i, .path = i + 1 };
}

fn unquote(text: []const u8, t: Token) []const u8 {
    return text[t.start + 1 .. t.end - 1];
}

// ---- tests ----

test "an included path is relative to the including file" {
    // Oracle: hand-worked POSIX path arithmetic: a sibling, a parent, a
    // dot, and an absolute path.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("pdks/rules.deck", try relative(a, "pdks/top.deck", "rules.deck"));
    try std.testing.expectEqualStrings("common/m.deck", try relative(a, "pdks/top.deck", "../common/./m.deck"));
    try std.testing.expectEqualStrings("rules.deck", try relative(a, "top.deck", "rules.deck"));
    try std.testing.expectEqualStrings("../up.deck", try relative(a, "top.deck", "../up.deck"));
    try std.testing.expectEqualStrings("/abs/x.deck", try relative(a, "pdks/top.deck", "/abs/./x.deck"));
}
