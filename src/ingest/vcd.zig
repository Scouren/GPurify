//! A value change dump (IEEE 1364-2005 clause 18, the four-state text
//! format) → each variable's toggles in ps, for vector-driven dynamic IR
//! drop (catalog ERC-E11, report E22). In: the dump's bytes. Out: a `Dump`:
//! every variable's hierarchical name below the top scope and the times
//! it toggled. A toggle is a change of value between two known values (a
//! scalar 0 to 1 or 1 to 0; a vector or real to another fully known value);
//! a change to or from `x` or `z`, and the values `$dumpvars` and
//! `$dumpall` restate, are not. FSDB, a closed binary format, is refused
//! by name: its content is not public.
//!
//! Refusals are coded, the code first in the diagnostic: E4001 an FSDB (or
//! any binary) file; E4002 a dump that is not VCD (a section left open, a
//! value change before `$enddefinitions`, a `$var` without its fields); E4003
//! a `$timescale` other than 1, 10 or 100 of s, ms, us, ns, ps or fs; E4004
//! a time not after the last one; E4005 a value change of an identifier no
//! `$var` declares.
//!
//! `activity_codes` lists every code the activity path spells (this
//! reader, ingest/windows.zig, check's erc/power/switching.zig and
//! gpurify/checks_erc.zig); its test fails when one of those files spells
//! a code the list lacks or the list holds a deck diagnostic's code.
//!
//! Contents:
//! - `pub const Error`, `pub const Diagnostic`, `Diagnostic.text(d: *const Diagnostic) []const u8`
//! - `pub const Dump = struct`, `Dump.togglesOf(d: *const Dump, v: u32) []const f64`
//! - `pub fn parseDump(arena: Allocator, source: []const u8, diag: *Diagnostic) Error!Dump`
//! - `pub fn isFsdbName(path: []const u8) bool`
//! - `pub const activity_codes`, `pub fn unlistedCode(source: []const u8) ?[]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

/// The switching-activity codes, E4001 to E4008: FSDB or binary, not VCD,
/// timescale, time order, undeclared identifier (this file), a window
/// table (ingest/windows.zig), a dump scope and a window row naming no
/// instance (check's erc/power/switching.zig). Apart from the deck's codes
/// (deck/diagnostic.zig `Code`), which the test below checks.
pub const activity_codes = [_][]const u8{ "E4001", "E4002", "E4003", "E4004", "E4005", "E4006", "E4007", "E4008" };

/// Why a dump was refused; the diagnostic's text starts with the code.
pub const Error = error{ Refused, OutOfMemory };

/// The refusal in words.
pub const Diagnostic = struct {
    buf: [256]u8 = undefined,
    len: usize = 0,

    pub fn text(d: *const Diagnostic) []const u8 {
        return d.buf[0..d.len];
    }

    fn set(d: *Diagnostic, comptime fmt: []const u8, args: anytype) Error {
        d.len = if (std.fmt.bufPrint(&d.buf, fmt, args)) |t| t.len else |_| d.buf.len;
        return error.Refused;
    }
};

/// Every variable in declaration order, its toggles CSR. Its slices live
/// in the `arena` `parseDump` was given.
pub const Dump = struct {
    /// Scopes below the top one and the reference, joined by `.`.
    name: []const []const u8 = &.{},
    /// `toggle_ps[toggle_start[v]..toggle_start[v + 1]]`, ascending.
    toggle_start: []const u32 = &.{0},
    toggle_ps: []const f64 = &.{},
    /// The last time the dump states, ps.
    end_ps: f64 = 0.0,

    /// Variable `v`'s toggle times, ps.
    pub fn togglesOf(d: *const Dump, v: u32) []const f64 {
        assert(d.toggle_start.len == d.name.len + 1);
        return d.toggle_ps[d.toggle_start[v]..d.toggle_start[v + 1]];
    }
};

/// Whitespace-separated words, counting lines.
const Tokens = struct {
    source: []const u8,
    at: usize = 0,
    line: u32 = 1,

    fn next(t: *Tokens) ?[]const u8 {
        while (t.at < t.source.len and std.ascii.isWhitespace(t.source[t.at])) : (t.at += 1) {
            if (t.source[t.at] == '\n') t.line += 1;
        }
        if (t.at == t.source.len) return null;
        const start = t.at;
        while (t.at < t.source.len and !std.ascii.isWhitespace(t.source[t.at])) t.at += 1;
        return t.source[start..t.at];
    }

    /// Steps past the `$end` closing the section just opened.
    fn skipSection(t: *Tokens, diag: *Diagnostic) Error!void {
        const from = t.line;
        while (t.next()) |w| if (std.mem.eql(u8, w, "$end")) return;
        return diag.set("E4002: a section opened at line {d} has no $end", .{from});
    }
};

/// Whether a path names an FSDB file, which `parseDump` would refuse.
pub fn isFsdbName(path: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(path, ".fsdb");
}

/// The first code `source` spells as a string literal's start (`"E` and
/// four digits) that `activity_codes` lacks; null when it spells none.
pub fn unlistedCode(source: []const u8) ?[]const u8 {
    assert(activity_codes.len == 8);
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, source, at, "\"E")) |q| : (at = q + 1) {
        assert(q < source.len);
        if (q + 6 > source.len) return null;
        const code = source[q + 1 .. q + 6];
        const digits = for (code[1..]) |c| {
            if (!std.ascii.isDigit(c)) break false;
        } else true;
        if (!digits) continue;
        for (activity_codes) |listed| {
            if (std.mem.eql(u8, listed, code)) break;
        } else return code;
    }
    return null;
}

/// Parses `source` (module doc). Names, toggles and scratch go to `arena`.
pub fn parseDump(arena: Allocator, source: []const u8, diag: *Diagnostic) Error!Dump {
    for (source[0..@min(source.len, 4096)]) |c| if (c == 0 or (c < 0x20 and c != '\n' and c != '\r' and c != '\t')) {
        return diag.set("E4001: a binary file, not a value change dump (FSDB is a closed format; dump VCD instead)", .{});
    };
    var tok: Tokens = .{ .source = source };
    var scope: std.ArrayList([]const u8) = .empty;
    var names: std.ArrayList([]const u8) = .empty;
    var codes: std.ArrayList([]const u8) = .empty;
    var ps_per_tick: f64 = 1.0;
    // The declarations.
    while (true) {
        const word = tok.next() orelse return diag.set("E4002: no $enddefinitions", .{});
        if (std.mem.eql(u8, word, "$enddefinitions")) {
            try tok.skipSection(diag);
            break;
        } else if (std.mem.eql(u8, word, "$scope")) {
            _ = tok.next();
            try scope.append(arena, tok.next() orelse return diag.set("E4002: $scope without a name at line {d}", .{tok.line}));
            try tok.skipSection(diag);
        } else if (std.mem.eql(u8, word, "$upscope")) {
            _ = scope.pop() orelse return diag.set("E4002: $upscope outside any scope at line {d}", .{tok.line});
            try tok.skipSection(diag);
        } else if (std.mem.eql(u8, word, "$var")) {
            var field: [4][]const u8 = undefined;
            for (&field) |*f| f.* = tok.next() orelse "$end";
            for (field) |f| if (std.mem.eql(u8, f, "$end")) return diag.set("E4002: a $var without type, size, code and reference at line {d}", .{tok.line});
            try codes.append(arena, field[2]);
            var name: std.ArrayList(u8) = .empty;
            for (scope.items[@min(scope.items.len, 1)..]) |s| {
                try name.appendSlice(arena, s);
                try name.append(arena, '.');
            }
            try name.appendSlice(arena, field[3]);
            try names.append(arena, name.items);
            try tok.skipSection(diag);
        } else if (std.mem.eql(u8, word, "$timescale")) {
            ps_per_tick = try timescale(&tok, diag);
        } else if (word.len > 0 and word[0] == '$') {
            try tok.skipSection(diag);
        } else return diag.set("E4002: `{s}` before $enddefinitions at line {d}", .{ word, tok.line });
    }
    return changes(arena, &tok, names.items, codes.items, ps_per_tick, diag);
}

// ---- private ----

/// `$timescale 10 ns $end` (the number and unit may touch) → ps per tick.
fn timescale(tok: *Tokens, diag: *Diagnostic) Error!f64 {
    var text: [32]u8 = undefined;
    var len: usize = 0;
    while (tok.next()) |w| {
        if (std.mem.eql(u8, w, "$end")) break;
        if (len + w.len > text.len) return diag.set("E4003: a $timescale too long at line {d}", .{tok.line});
        @memcpy(text[len..][0..w.len], w);
        len += w.len;
    } else return diag.set("E4002: $timescale has no $end", .{});
    const s = text[0..len];
    const digits = std.mem.indexOfNone(u8, s, "0123456789") orelse s.len;
    const number: f64 = if (std.mem.eql(u8, s[0..digits], "1")) 1 else if (std.mem.eql(u8, s[0..digits], "10")) 10 else if (std.mem.eql(u8, s[0..digits], "100")) 100 else return diag.set("E4003: $timescale `{s}` is not 1, 10 or 100 of a unit", .{s});
    const units = [_]struct { []const u8, f64 }{ .{ "s", 1e12 }, .{ "ms", 1e9 }, .{ "us", 1e6 }, .{ "ns", 1e3 }, .{ "ps", 1 }, .{ "fs", 1e-3 } };
    for (units) |u| if (std.mem.eql(u8, s[digits..], u[0])) return number * u[1];
    return diag.set("E4003: $timescale `{s}` has no unit of s, ms, us, ns, ps or fs", .{s});
}

/// The value changes after `$enddefinitions` → the dump.
fn changes(arena: Allocator, tok: *Tokens, names: []const []const u8, codes: []const []const u8, ps_per_tick: f64, diag: *Diagnostic) Error!Dump {
    // Each identifier's variables, and its last value ("" unknown).
    var vars: std.StringHashMapUnmanaged(std.ArrayList(u32)) = .empty;
    for (codes, 0..) |code, v| {
        const got = try vars.getOrPut(arena, code);
        if (!got.found_existing) got.value_ptr.* = .empty;
        try got.value_ptr.append(arena, @intCast(v));
    }
    var last: std.StringHashMapUnmanaged([]const u8) = .empty;
    const times = try arena.alloc(std.ArrayList(f64), names.len);
    @memset(times, .empty);
    var now: ?f64 = null;
    var restating = false;
    while (tok.next()) |word| {
        if (word[0] == '#') {
            const ticks = std.fmt.parseInt(u64, word[1..], 10) catch return diag.set("E4002: `{s}` is no time at line {d}", .{ word, tok.line });
            const t = @as(f64, @floatFromInt(ticks)) * ps_per_tick;
            if (now) |n| if (!(t > n)) return diag.set("E4004: time {s} is not after the last at line {d}", .{ word, tok.line });
            now = t;
            continue;
        }
        if (std.mem.eql(u8, word, "$dumpvars") or std.mem.eql(u8, word, "$dumpall")) {
            restating = true;
            continue;
        }
        if (std.mem.eql(u8, word, "$end")) {
            restating = false;
            continue;
        }
        if (word[0] == '$') {
            if (!std.mem.eql(u8, word, "$dumpon") and !std.mem.eql(u8, word, "$dumpoff")) try tok.skipSection(diag);
            continue;
        }
        // A scalar `0!`, or a vector `b0101 !` / real `r1.5 !`.
        const vector = word[0] == 'b' or word[0] == 'B' or word[0] == 'r' or word[0] == 'R';
        // A vector's leading zeros are dropped, so `b0011` and `b11` agree.
        const raw = if (vector) word[1..] else word[0..1];
        const zeros = if (vector and (word[0] == 'b' or word[0] == 'B')) std.mem.indexOfNone(u8, raw, "0") orelse raw.len -| 1 else 0;
        const value = raw[@min(zeros, raw.len -| 1)..];
        const code = if (vector) tok.next() orelse return diag.set("E4002: `{s}` without an identifier at line {d}", .{ word, tok.line }) else word[1..];
        const list = vars.get(code) orelse return diag.set("E4005: a change of `{s}`, which no $var declares, at line {d}", .{ code, tok.line });
        const known = std.mem.indexOfAny(u8, value, "xXzZ") == null;
        const before = last.get(code) orelse "";
        const toggled = !restating and known and before.len > 0 and !std.mem.eql(u8, before, value);
        try last.put(arena, code, if (known) value else "");
        if (!toggled) continue;
        const t = now orelse 0.0;
        for (list.items) |v| try times[v].append(arena, t);
    }
    var start: std.ArrayList(u32) = .empty;
    var flat: std.ArrayList(f64) = .empty;
    try start.append(arena, 0);
    for (times) |t| {
        try flat.appendSlice(arena, t.items);
        try start.append(arena, @intCast(flat.items.len));
    }
    return .{ .name = names, .toggle_start = start.items, .toggle_ps = flat.items, .end_ps = now orelse 0.0 };
}

// ---- tests ----

test "a hand-written dump gives each variable its toggles in ps" {
    // Oracle: spec example, worked by hand: timescale 10 ps; `u1.out` goes
    // 0 (dumpvars) → 1 at #5 → x at #7 → 1 at #9 → 0 at #12, so it toggles
    // at 50 ps and 120 ps only (x breaks the run); `u2.q` (bus) changes at
    // #7 and #12; the top scope `tb` is not part of the names.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text =
        \\$date today $end
        \\$timescale 10ps $end
        \\$scope module tb $end
        \\$scope module u1 $end
        \\$var wire 1 ! out $end
        \\$upscope $end
        \\$scope module u2 $end
        \\$var reg 2 " q [1:0] $end
        \\$upscope $end
        \\$upscope $end
        \\$enddefinitions $end
        \\#0
        \\$dumpvars 0! b00 " $end
        \\#5
        \\1!
        \\#7
        \\x! b01 "
        \\#9
        \\1!
        \\#12
        \\0! b11 "
    ;
    var diag: Diagnostic = .{};
    const d = try parseDump(arena.allocator(), text, &diag);
    try std.testing.expectEqual(@as(usize, 2), d.name.len);
    try std.testing.expectEqualStrings("u1.out", d.name[0]);
    try std.testing.expectEqualStrings("u2.q", d.name[1]);
    try std.testing.expectEqualSlices(f64, &.{ 50, 120 }, d.togglesOf(0));
    try std.testing.expectEqualSlices(f64, &.{ 70, 120 }, d.togglesOf(1));
    try std.testing.expectEqual(@as(f64, 120), d.end_ps);
}

test "refusals carry their codes" {
    // Oracle: construct-from-answer: one malformed input per code.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "FSDB\x00\x01\x02", "E4001" },
        .{ "$scope module tb $end", "E4002" },
        .{ "$timescale 3 ns $end $enddefinitions $end", "E4003" },
        .{ "$scope module t $end $var wire 1 ! a $end $upscope $end $enddefinitions $end #5 1! #5 0!", "E4004" },
        .{ "$enddefinitions $end #0 1?", "E4005" },
    };
    for (cases) |c| {
        var diag: Diagnostic = .{};
        try std.testing.expectError(error.Refused, parseDump(arena.allocator(), c[0], &diag));
        try std.testing.expect(std.mem.startsWith(u8, diag.text(), c[1]));
    }
    try std.testing.expect(isFsdbName("run/top.FSDB"));
}

test "every activity code is listed and none is a deck diagnostic code" {
    // Oracle: the deck's own code enum (deck/diagnostic.zig `Code`), whose
    // names are the codes a deck error prints: no activity code may be one
    // of them, and every code this reader and ingest/windows.zig spell is
    // in `activity_codes` (check's switching.zig and gpurify's
    // checks_erc.zig check their own spelling against the list).
    const deck_code = @import("deck/diagnostic.zig").Code;
    for (activity_codes) |code| {
        if (std.meta.stringToEnum(deck_code, code)) |_| {
            std.debug.print("{s} is also a deck diagnostic code\n", .{code});
            return error.TestUnexpectedResult;
        }
    }
    try std.testing.expectEqual(@as(?[]const u8, null), unlistedCode(@embedFile("vcd.zig")));
    try std.testing.expectEqual(@as(?[]const u8, null), unlistedCode(@embedFile("windows.zig")));
    try std.testing.expectEqualStrings("E" ++ "4009", unlistedCode("x \"" ++ "E" ++ "4009: y\"").?);
}
