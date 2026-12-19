//! Timing windows: when each instance switches, for phased dynamic IR
//! drop (catalog ERC-E11, report E22). In: a plain table, one row per
//! line: a name (an instance's flattened name, or a glob over them with
//! `*` and `?`, so a cell's instances under one path share a row), the
//! window's start and its width, each a number with `ps` or `ns`. `#`
//! starts a comment. Out: `Windows`, rows in file order.
//!
//! Refusals are coded (E3906): a row without three fields, a time without
//! a unit or not finite, a negative start, a width not above zero, or a
//! name stated twice.
//!
//! Contents:
//! - `pub const Error`, `pub const Diagnostic`, `Diagnostic.text(d: *const Diagnostic) []const u8`
//! - `pub const Windows = struct`
//! - `pub fn parseWindows(arena: Allocator, source: []const u8, diag: *Diagnostic) Error!Windows`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

/// Why a table was refused; the diagnostic says it, code first.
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

/// The rows, parallel, in file order; slices in the reader's arena.
pub const Windows = struct {
    name: []const []const u8 = &.{},
    start_ps: []const f64 = &.{},
    width_ps: []const f64 = &.{},
};

/// Parses the table (module doc) into `arena`.
pub fn parseWindows(arena: Allocator, source: []const u8, diag: *Diagnostic) Error!Windows {
    var name: std.ArrayList([]const u8) = .empty;
    var start: std.ArrayList(f64) = .empty;
    var width: std.ArrayList(f64) = .empty;
    var lines = std.mem.splitScalar(u8, source, '\n');
    var line: u32 = 0;
    while (lines.next()) |raw| {
        line += 1;
        const text = raw[0 .. std.mem.indexOfScalar(u8, raw, '#') orelse raw.len];
        var fields = std.mem.tokenizeAny(u8, text, " \t\r");
        const first = fields.next() orelse continue;
        const t0 = try time(fields.next(), line, diag);
        const w = try time(fields.next(), line, diag);
        if (fields.next() != null) return diag.set("E3906: line {d} has more than a name, a start and a width", .{line});
        if (t0 < 0.0) return diag.set("E3906: line {d}: the start is negative", .{line});
        if (!(w > 0.0)) return diag.set("E3906: line {d}: the width is not above zero", .{line});
        for (name.items) |n| if (std.mem.eql(u8, n, first)) return diag.set("E3906: line {d}: `{s}` is stated twice", .{ line, first });
        try name.append(arena, first);
        try start.append(arena, t0);
        try width.append(arena, w);
    }
    assert(name.items.len == start.items.len and start.items.len == width.items.len);
    return .{ .name = name.items, .start_ps = start.items, .width_ps = width.items };
}

// ---- private ----

/// `250ps` or `1.5ns` → ps.
fn time(field: ?[]const u8, line: u32, diag: *Diagnostic) Error!f64 {
    const f = field orelse return diag.set("E3906: line {d} needs a name, a start and a width", .{line});
    const scale: f64 = if (std.mem.endsWith(u8, f, "ps")) 1.0 else if (std.mem.endsWith(u8, f, "ns")) 1e3 else return diag.set("E3906: line {d}: `{s}` has no unit, ps or ns", .{ line, f });
    const v = std.fmt.parseFloat(f64, f[0 .. f.len - 2]) catch return diag.set("E3906: line {d}: `{s}` is no number", .{ line, f });
    if (!std.math.isFinite(v)) return diag.set("E3906: line {d}: `{s}` is not finite", .{ line, f });
    return v * scale;
}

// ---- tests ----

test "a table gives each row its window in ps" {
    // Oracle: hand-worked: 1.5 ns is 1500 ps; a comment and a blank line
    // are not rows.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const w = try parseWindows(arena.allocator(), "# name start width\nx1.mn1 100ps 50ps\n\nx2.* 1.5ns 0.2ns # a cell\n", &diag);
    try std.testing.expectEqual(@as(usize, 2), w.name.len);
    try std.testing.expectEqualStrings("x2.*", w.name[1]);
    try std.testing.expectEqualSlices(f64, &.{ 100, 1500 }, w.start_ps);
    try std.testing.expectEqualSlices(f64, &.{ 50, 200 }, w.width_ps);
    for ([_][]const u8{ "a 1ps", "a 1 2ps", "a -1ps 2ps", "a 1ps 0ps", "a 1ps 2ps\na 3ps 4ps", "a 1ps 2ps 3ps" }) |bad| {
        try std.testing.expectError(error.Refused, parseWindows(arena.allocator(), bad, &diag));
        try std.testing.expect(std.mem.startsWith(u8, diag.text(), "E3906"));
    }
}
