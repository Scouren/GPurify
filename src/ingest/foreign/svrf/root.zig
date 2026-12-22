//! SVRF tokens → `Program` rows. Statements are grouped first: a statement
//! starts at a line whose first word is a statement keyword, a name followed
//! by `=` (a layer) or `{` (a rule check), a `}` or an `@` comment, and runs
//! on through every line that starts otherwise (`GOOD ...`, `[ ... ]`, a
//! `GROUP`'s names). Then each statement is read: the layer, map, precision,
//! text, connectivity, group, variable, device and LVS option statements
//! and the rule checks' dimensional checks, antenna ratios (antenna.zig)
//! and outputs become rows; every other statement is a `not_lowered`
//! row under its keyword name, refused or, for run control, noted, and
//! what a refused one could set is lost to every other (taint.zig).
//! Keywords and layer names are read in any case. Cites
//! docs/src/reference/deck/svrf.md, whose rows each name the public deck
//! that writes the form.
//!
//! Contents:
//! - `pub fn read(arena: Allocator, lines: []const Line, prog: *Program) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const Program = program.Program;
const Where = program.Where;
const none = program.none;
const Code = @import("../code.zig").Code;
const lex = @import("../lex.zig");
const Tokens = lex.Tokens;
const Line = @import("../lines.zig").Line;
const cursor = @import("../cursor.zig");
const Cursor = cursor.Cursor;
const expr_ = @import("expr.zig");
const check = @import("check.zig");
const antenna = @import("antenna.zig");
const lvs = @import("lvs.zig");
const device = @import("../device.zig");
const taint = @import("taint.zig");

/// Statement names, longest first where one extends another: a refused
/// statement is named by the longest that starts it.
const names = [_][]const u8{
    "LAYOUT USE DATABASE PRECISION", "LVS SHOW SEED PROMOTIONS MAXIMUM", "LVS COMPONENT SUBTYPE PROPERTY",
    "LVS COMPONENT TYPE PROPERTY",   "LVS REDUCE SEMI SERIES MOS",       "LVS ABORT ON SUPPLY ERROR",
    "LVS SHORT EQUIVALENT NODES",    "LVS SHOW SEED PROMOTIONS",         "LVS REDUCE PARALLEL MOS",
    "LVS REDUCE SERIES MOS",         "LVS FILTER UNUSED OPTION",         "LVS FILTER UNUSED MOS",
    "LVS REDUCE SPLIT GATES",        "LVS ABORT ON SOFTCHK",             "LVS RECOGNIZE GATES",
    "LVS ISOLATE SHORTS",            "LVS REPORT MAXIMUM",               "LVS REPORT OPTION",
    "LVS IGNORE PORTS",              "LVS EXECUTE ERC",                  "LVS POWER NAME",
    "LVS GROUND NAME",               "LVS REPORT",                       "LVS FILTER",
    "LVS REDUCE",                    "DRC RESULTS DATABASE",             "DRC MAXIMUM RESULTS",
    "DRC MAXIMUM VERTEX",            "DRC SUMMARY REPORT",               "DRC INCREMENTAL CONNECT",
    "DRC KEEP EMPTY",                "DRC CELL NAME",                    "DRC ICSTATION",
    "ERC RESULTS DATABASE",          "ERC SUMMARY REPORT",               "ERC MAXIMUM RESULTS",
    "ERC MAXIMUM VERTEX",            "ERC CELL NAME",                    "MASK RESULTS DATABASE",
    "MASK SVDB DIRECTORY",           "VIRTUAL CONNECT COLON",            "VIRTUAL CONNECT REPORT",
    "VIRTUAL CONNECT NAME",          "PEX POWER LAYOUT",                 "PEX GROUND LAYOUT",
    "PEX REDUCE ANALOG",             "LAYOUT PATH",                      "LAYOUT PRIMARY",
    "LAYOUT SYSTEM",                 "LAYOUT CASE",                      "SOURCE PATH",
    "SOURCE PRIMARY",                "SOURCE SYSTEM",                    "SOURCE CASE",
    "PORT LAYER TEXT",               "PORT LAYER POLYGON",               "TEXT LAYER",
    "LAYER MAP",                     "NET AREA RATIO",                   "RECTANGLE ENCLOSURE",
    "TRACE PROPERTY",                "UNIT LENGTH",                      "LAYER",
    "TITLE",                         "PRECISION",                        "RESOLUTION",
    "VARIABLE",                      "GROUP",                            "ATTACH",
    "CONNECT",                       "SCONNECT",                         "DEVICE",
    "DMACRO",                        "CMACRO",                           "INTERNAL",
    "EXTERNAL",                      "ENCLOSURE",                        "DENSITY",
    "ANGLE",                         "OFFGRID",                          "TEXT",
    "PORT",                          "LVS",                              "DRC",
    "ERC",                           "PEX",                              "MASK",
    "LAYOUT",                        "SOURCE",                           "VIRTUAL",
    "UNIT",                          "SVRF",                             "DFM",
    "FLAG",                          "POLYGON",                          "NET",
};

/// Run control: where results go, how much a report holds, its title, the
/// names the run reads. None changes what a check flags.
const run_control = [_][]const u8{
    "LAYOUT PATH",                      "LAYOUT PRIMARY",       "LAYOUT SYSTEM",           "SOURCE PATH",            "SOURCE PRIMARY",
    "SOURCE SYSTEM",                    "DRC RESULTS DATABASE", "DRC MAXIMUM RESULTS",     "DRC MAXIMUM VERTEX",     "DRC SUMMARY REPORT",
    "DRC KEEP EMPTY",                   "DRC CELL NAME",        "DRC ICSTATION",           "ERC RESULTS DATABASE",   "ERC SUMMARY REPORT",
    "ERC MAXIMUM RESULTS",              "ERC MAXIMUM VERTEX",   "ERC CELL NAME",           "MASK RESULTS DATABASE",  "MASK SVDB DIRECTORY",
    "LVS REPORT",                       "LVS REPORT OPTION",    "LVS REPORT MAXIMUM",      "VIRTUAL CONNECT REPORT", "LVS SHOW SEED PROMOTIONS",
    "LVS SHOW SEED PROMOTIONS MAXIMUM", "TITLE",
    // How connectivity is built; the one check that reads it, `NET AREA
    // RATIO`, carries it in its row (antenna.zig).
                   "DRC INCREMENTAL CONNECT",
};

/// The operation keywords that start a statement in a rule check.
const operation_starts = [_][]const u8{ "AND", "OR", "NOT", "XOR", "SIZE", "INTERACT", "INSIDE", "OUTSIDE", "ENCLOSE", "HOLES", "EXTENT", "EXTENTS", "RECTANGLE", "AREA", "LENGTH", "COINCIDENT", "EXPAND", "COPY" };

const Reader = struct {
    arena: Allocator,
    p: *Program,
    toks: *const Tokens,
    lines: []const Line,
    vars: *cursor.Vars,
    /// How many `VARIABLE` statements name each variable.
    counts: *const taint.Counts,
    /// Inside a rule check's braces.
    in_rule: bool = false,
    /// `DRC INCREMENTAL CONNECT YES` came before: a `NET AREA RATIO` reads
    /// the `CONNECT`s above it only.
    incremental: bool = false,
    /// The open rule's comment lines so far, and its begin row.
    comment: std.ArrayList(u8) = .empty,
    rule_row: u32 = 0,

    fn cursorOf(r: *Reader, start: u32, end: u32) Cursor {
        return .{ .toks = r.toks, .lines = r.lines, .at = start, .end = end, .fold = true, .vars = r.vars };
    }

    /// Reads `start..end`, a statement or a rule check whole; what it could
    /// set is lost when it is refused or not every line of it is read.
    fn next(r: *Reader, start: u32, end: u32) Allocator.Error!void {
        const p = r.p;
        var c = r.cursorOf(start, end);
        const at = c.where(start);
        var seen: u32 = 0;
        for (r.toks.lines.items[start..end]) |l| seen += @intFromBool(r.lines[l].read);
        if (seen < end - start) {
            if (seen > 0) try p.refuse(r.arena, at, try std.fmt.allocPrint(r.arena, "`{s}`: part of it in a branch not read", .{try c.rest(r.arena)}), .E3809);
            const block = isHead(r.toks, start) and seen == 0;
            // A rule check not read at all sets no layer outside itself.
            return if (block) p.lose(r.arena, at, .rule, r.toks.text(start)) else taint.spoil(r.arena, r.toks, r.lines, p, start, end);
        }
        const before = p.stmts.len;
        r.vars.lost = null;
        try r.statement(start, end);
        // A net named by a variable: the deck means its value.
        if (c.is("LVS")) for (start..end) |i| if (r.toks.tags.items[i] == .word) {
            const name = try std.ascii.allocLowerString(r.arena, r.toks.text(@intCast(i)));
            if (r.vars.map.contains(name)) r.vars.lost = r.toks.text(@intCast(i));
        };
        if (r.vars.lost) |v| {
            p.stmts.shrinkRetainingCapacity(before);
            try p.refuse(r.arena, at, try std.fmt.allocPrint(r.arena, "`{s}`: the variable {s}, whose value no one read statement sets", .{ try c.rest(r.arena), v }), .E3807);
        }
        const refused = for (p.stmts.items(.tag)[before..], p.stmts.items(.b)[before..]) |tag, b| {
            if (tag == .not_lowered and @as(Code, @fromBackingInt(@intCast(b))).refuses()) break true;
        } else false;
        if (refused) try taint.spoil(r.arena, r.toks, r.lines, p, start, end);
    }

    fn statement(r: *Reader, start: u32, end: u32) Allocator.Error!void {
        var c = r.cursorOf(start, end);
        const at = c.where(start);
        const tag = r.toks.tags.items[start];
        if (try c.bad(r.arena)) |what| return r.p.refuse(r.arena, at, what, .E3801);
        if (tag == .comment) {
            if (!r.in_rule) return r.p.refuse(r.arena, at, "@ comment outside a rule check", .E3802);
            if (r.comment.items.len > 0) try r.comment.append(r.arena, ' ');
            try r.comment.appendSlice(r.arena, r.toks.text(start));
            return;
        }
        if (c.eatPunct("}")) {
            if (!r.in_rule) return r.p.refuse(r.arena, at, "}", .E3802);
            r.in_rule = false;
            if (r.comment.items.len > 0) r.p.stmts.items(.b)[r.rule_row] = @backingInt(try r.p.intern(r.arena, r.comment.items));
            r.comment = .empty;
            return r.p.stmt(r.arena, .rule_end, at, 0, 0);
        }
        if (tag == .word and end - start == 2 and std.mem.eql(u8, r.toks.text(start + 1), "{")) {
            if (r.in_rule) return r.p.refuse(r.arena, at, "a rule check inside a rule check", .E3802);
            r.in_rule = true;
            r.rule_row = @intCast(r.p.stmts.len);
            return r.p.stmt(r.arena, .rule_begin, at, @backingInt(try r.p.intern(r.arena, r.toks.text(start))), none);
        }
        if (tag == .word and end - start >= 2 and std.mem.eql(u8, r.toks.text(start + 1), "=")) return r.derived(&c, at);
        const name = statementName(&c);
        if (std.mem.eql(u8, name, "DRC INCREMENTAL CONNECT")) r.incremental = c.is("YES");
        if (inList(name, &run_control)) return r.p.refuse(r.arena, at, name, .N3851);
        if (std.mem.eql(u8, name, "LAYOUT USE DATABASE PRECISION")) return r.p.refuse(r.arena, at, name, .N3853);
        if (std.mem.eql(u8, name, "DMACRO")) return r.p.refuse(r.arena, at, try std.fmt.allocPrint(r.arena, "DMACRO {s}", .{c.peek()}), .N3852);
        if (std.mem.eql(u8, name, "LAYER")) return r.layer(&c, at);
        if (std.mem.eql(u8, name, "LAYER MAP")) return r.layerMap(&c, at);
        if (std.mem.eql(u8, name, "PRECISION")) return r.precision(&c, at);
        if (std.mem.eql(u8, name, "VARIABLE")) return r.variable(&c, at);
        if (std.mem.eql(u8, name, "TEXT LAYER")) return r.textLayer(&c, at);
        if (std.mem.eql(u8, name, "ATTACH")) return r.attach(&c, at);
        if (std.mem.eql(u8, name, "CONNECT")) return r.connect(&c, at);
        if (std.mem.eql(u8, name, "GROUP")) return r.group(&c, at);
        if (std.mem.eql(u8, name, "DEVICE")) return device.read(r.arena, &c, r.p, at, name);
        if (try lvs.read(r.arena, &c, r.p, at, name)) return;
        if (r.in_rule and std.mem.eql(u8, name, "NET AREA RATIO")) return antenna.netAreaRatio(r.arena, &c, r.p, at, r.incremental);
        if (r.in_rule) return check.ruleStatement(r.arena, &c, r.p, at, name, start);
        return r.p.refuse(r.arena, at, name, .E3803);
    }

    /// `name = expression`; a check's result or an unknown operation as a
    /// layer is refused under its keyword.
    fn derived(r: *Reader, c: *Cursor, at: Where) Allocator.Error!void {
        const name = try expr_.layerName(r.arena, r.p, c.word().?);
        _ = c.eatPunct("=");
        const save = c.at;
        if (try expr_.expr(r.arena, c, r.p, 0)) |n| {
            if (c.done()) return r.p.stmt(r.arena, .derived, at, @backingInt(name), @backingInt(n));
        }
        c.at = save;
        const what = statementName(c);
        const known = what.len > 0 and !std.mem.eql(u8, what, "?");
        return r.p.refuse(r.arena, at, if (known) try std.fmt.allocPrint(r.arena, "{s} (as a layer)", .{what}) else try c.rest(r.arena), if (known) .E3803 else .E3802);
    }

    /// `LAYER name number ...`.
    fn layer(r: *Reader, c: *Cursor, at: Where) Allocator.Error!void {
        const word = c.word() orelse return r.p.refuse(r.arena, at, "LAYER", .E3802);
        var numbers: std.ArrayList(u32) = .empty;
        while (!c.done()) {
            const n = wholeNumber(r.toks, c) orelse return r.p.refuse(r.arena, at, "LAYER", .E3802);
            try numbers.append(r.arena, n);
        }
        if (numbers.items.len == 0) return r.p.refuse(r.arena, at, "LAYER", .E3802);
        const name = try expr_.layerName(r.arena, r.p, word);
        return r.p.stmt(r.arena, .layer, at, @backingInt(name), try r.p.list(r.arena, numbers.items));
    }

    /// `LAYER MAP gds DATATYPE|TEXTTYPE type number`.
    fn layerMap(r: *Reader, c: *Cursor, at: Where) Allocator.Error!void {
        const gds = wholeNumber(r.toks, c) orelse return r.p.refuse(r.arena, at, "LAYER MAP", .E3804);
        if (!(c.eat("DATATYPE") or c.eat("TEXTTYPE"))) return r.p.refuse(r.arena, at, "LAYER MAP", .E3804);
        const dt = wholeNumber(r.toks, c) orelse return r.p.refuse(r.arena, at, "LAYER MAP", .E3804);
        const number = wholeNumber(r.toks, c) orelse return r.p.refuse(r.arena, at, "LAYER MAP", .E3802);
        if (!c.done() or gds > std.math.maxInt(u16) or dt > std.math.maxInt(u16)) return r.p.refuse(r.arena, at, "LAYER MAP", .E3802);
        return r.p.stmt(r.arena, .layer_map, at, number, try r.p.list(r.arena, &.{ gds, dt }));
    }

    /// `PRECISION n`: database units per user unit (a micrometre).
    fn precision(r: *Reader, c: *Cursor, at: Where) Allocator.Error!void {
        const n = try c.number(r.arena, r.p) orelse return r.p.refuse(r.arena, at, "PRECISION", .E3802);
        if (!c.done()) return r.p.refuse(r.arena, at, "PRECISION (with a second value)", .E3804);
        return r.p.stmt(r.arena, .precision, at, @backingInt(n), 0);
    }

    /// `VARIABLE name number`: the name stands for the number from here on.
    fn variable(r: *Reader, c: *Cursor, at: Where) Allocator.Error!void {
        const word = c.word() orelse return r.p.refuse(r.arena, at, "VARIABLE", .E3802);
        const n = try c.number(r.arena, r.p) orelse return r.p.refuse(r.arena, at, try std.fmt.allocPrint(r.arena, "VARIABLE {s} (not a number)", .{word}), .E3804);
        if (!c.done()) return r.p.refuse(r.arena, at, try std.fmt.allocPrint(r.arena, "VARIABLE {s} (not one number)", .{word}), .E3804);
        const name = try std.ascii.allocLowerString(r.arena, word);
        if (r.counts.get(name).? > 1) return r.p.refuse(r.arena, at, try std.fmt.allocPrint(r.arena, "VARIABLE {s} (set more than once)", .{word}), .E3811);
        try r.vars.map.put(r.arena, name, r.p.num(n));
    }

    /// `TEXT LAYER a b ...`: each layer's texts name its own nets.
    fn textLayer(r: *Reader, c: *Cursor, at: Where) Allocator.Error!void {
        if (c.done()) return r.p.refuse(r.arena, at, "TEXT LAYER", .E3802);
        while (c.word()) |w| {
            const name = @backingInt(try expr_.layerName(r.arena, r.p, w));
            try r.p.stmt(r.arena, .label, at, name, name);
        }
        if (!c.done()) return r.p.refuse(r.arena, at, "TEXT LAYER", .E3802);
    }

    /// `ATTACH text_layer layer`.
    fn attach(r: *Reader, c: *Cursor, at: Where) Allocator.Error!void {
        const t = c.word() orelse return r.p.refuse(r.arena, at, "ATTACH", .E3802);
        const l = c.word() orelse return r.p.refuse(r.arena, at, "ATTACH", .E3802);
        if (!c.done()) return r.p.refuse(r.arena, at, "ATTACH", .E3802);
        return r.p.stmt(r.arena, .label, at, @backingInt(try expr_.layerName(r.arena, r.p, t)), @backingInt(try expr_.layerName(r.arena, r.p, l)));
    }

    /// `CONNECT a b ... [BY via]`; `MASK` and `DIRECT` are refused.
    fn connect(r: *Reader, c: *Cursor, at: Where) Allocator.Error!void {
        var layers: std.ArrayList(u32) = .empty;
        while (!c.done() and !c.is("BY")) {
            if (c.is("MASK") or c.is("DIRECT")) return r.p.refuse(r.arena, at, try std.fmt.allocPrint(r.arena, "CONNECT ... {s}", .{try std.ascii.allocUpperString(r.arena, c.peek())}), .E3804);
            const w = c.word() orelse return r.p.refuse(r.arena, at, "CONNECT", .E3802);
            try layers.append(r.arena, @backingInt(try expr_.layerName(r.arena, r.p, w)));
        }
        var via: u32 = none;
        if (c.eat("BY")) via = @backingInt(try expr_.layerName(r.arena, r.p, c.word() orelse return r.p.refuse(r.arena, at, "CONNECT", .E3802)));
        if (!c.done()) {
            const what = if (c.is("MASK") or c.is("DIRECT")) try std.fmt.allocPrint(r.arena, "CONNECT ... BY ... {s}", .{try std.ascii.allocUpperString(r.arena, c.peek())}) else "CONNECT";
            return r.p.refuse(r.arena, at, what, if (c.is("MASK") or c.is("DIRECT")) .E3804 else .E3802);
        }
        if (layers.items.len < 2) return r.p.refuse(r.arena, at, "CONNECT", .E3802);
        return r.p.stmt(r.arena, .connect, at, via, try r.p.list(r.arena, layers.items));
    }

    /// `GROUP name pattern ...`.
    fn group(r: *Reader, c: *Cursor, at: Where) Allocator.Error!void {
        const name = c.word() orelse return r.p.refuse(r.arena, at, "GROUP", .E3802);
        var patterns: std.ArrayList(u32) = .empty;
        while (c.word()) |w| try patterns.append(r.arena, @backingInt(try r.p.intern(r.arena, w)));
        if (!c.done() or patterns.items.len == 0) return r.p.refuse(r.arena, at, "GROUP", .E3802);
        return r.p.stmt(r.arena, .group, at, @backingInt(try r.p.intern(r.arena, name)), try r.p.list(r.arena, patterns.items));
    }
};

/// Reads every statement of `lines` into `prog`.
pub fn read(arena: Allocator, lines: []const Line, prog: *Program) Allocator.Error!void {
    var toks: Tokens = .{};
    try lex.lex(arena, .svrf, lines, &toks);
    var vars: cursor.Vars = .{};
    const counts = try taint.variables(arena, &toks, &vars);
    var r: Reader = .{ .arena = arena, .p = prog, .toks = &toks, .lines = lines, .vars = &vars, .counts = &counts };
    var start: u32 = 0;
    var steps: u32 = 0;
    while (start < toks.len()) : (steps += 1) {
        assert(steps <= toks.len());
        const end = blockEnd(&toks, lines, start) orelse statementEnd(&toks, start);
        assert(end > start);
        try r.next(start, end);
        start = end;
    }
    assert(start == toks.len());
}

// ---- private ----

/// Whether token `i` opens a rule check: a name and a `{` on one line.
fn isHead(toks: *const Tokens, i: u32) bool {
    return i + 1 < toks.len() and toks.tags.items[i] == .word and isPunct(toks, i + 1, "{") and toks.lines.items[i] == toks.lines.items[i + 1];
}

/// Where the rule check starting at token `start` ends, when its first or
/// its last line stands in a branch not read: it is then one statement.
fn blockEnd(toks: *const Tokens, lines: []const Line, start: u32) ?u32 {
    if (!isHead(toks, start)) return null;
    var i = start + 2;
    while (i < toks.len() and !isPunct(toks, i, "}")) i += 1;
    const opened = lines[toks.lines.items[start]].read;
    const closed = i == toks.len() or lines[toks.lines.items[i]].read;
    if (opened and closed) return null;
    // A read head: on to the `}` that is read.
    if (opened) while (i < toks.len() and !(isPunct(toks, i, "}") and lines[toks.lines.items[i]].read)) {
        i += 1;
    };
    return @min(i + 1, toks.len());
}

/// Where the statement starting at token `start` ends.
fn statementEnd(toks: *const Tokens, start: u32) u32 {
    const n = toks.len();
    // A comment, a `}` and a rule check's `name {` are statements alone.
    if (toks.tags.items[start] == .comment or isPunct(toks, start, "}")) return start + 1;
    if (isHead(toks, start)) return start + 2;
    const dmacro = std.ascii.eqlIgnoreCase(toks.text(start), "DMACRO");
    var square: i32 = 0;
    var brace: i32 = 0;
    var i = start;
    while (i < n) : (i += 1) {
        if (i > start and toks.lines.items[i] != toks.lines.items[i - 1] and square == 0 and brace == 0 and startsStatement(toks, i)) break;
        if (i > start and !dmacro and square == 0 and isPunct(toks, i, "}")) break;
        if (isPunct(toks, i, "[")) square += 1;
        if (isPunct(toks, i, "]")) square -= 1;
        if (dmacro and isPunct(toks, i, "{")) brace += 1;
        if (dmacro and isPunct(toks, i, "}")) {
            brace -= 1;
            if (brace == 0) return i + 1;
        }
    }
    return i;
}

fn startsStatement(toks: *const Tokens, i: u32) bool {
    const tag = toks.tags.items[i];
    if (tag == .comment or isPunct(toks, i, "}")) return true;
    if (tag != .word) return false;
    if (i + 1 < toks.len() and toks.lines.items[i + 1] == toks.lines.items[i] and (isPunct(toks, i + 1, "=") or isPunct(toks, i + 1, "{"))) return true;
    const w = toks.text(i);
    for (names) |name| {
        const first = name[0 .. std.mem.indexOfScalar(u8, name, ' ') orelse name.len];
        if (std.ascii.eqlIgnoreCase(first, w)) return true;
    }
    for (operation_starts) |o| if (std.ascii.eqlIgnoreCase(o, w)) return true;
    return std.ascii.eqlIgnoreCase(w, "INCLUDE");
}

fn isPunct(toks: *const Tokens, i: u32, p: []const u8) bool {
    return toks.tags.items[i] == .punct and std.mem.eql(u8, toks.text(i), p);
}

/// The longest statement name that starts the cursor's statement, its
/// words consumed; else the first word in upper case, not consumed.
fn statementName(c: *Cursor) []const u8 {
    for (names) |name| {
        var words = std.mem.splitScalar(u8, name, ' ');
        var k: u32 = 0;
        const fits = while (words.next()) |w| : (k += 1) {
            if (!c.isAt(k, w)) break false;
        } else true;
        if (fits) {
            c.at += k;
            return name;
        }
    }
    for (operation_starts) |o| if (c.is(o)) return o;
    return "?";
}

fn inList(name: []const u8, list: []const []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}

fn wholeNumber(toks: *const Tokens, c: *Cursor) ?u32 {
    if (c.done() or toks.tags.items[c.at] != .number) return null;
    const v = std.fmt.parseInt(u32, toks.text(c.at), 10) catch return null;
    c.at += 1;
    return v;
}
