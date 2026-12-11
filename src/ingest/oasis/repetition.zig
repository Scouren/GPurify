//! OASIS repetitions (SEMI P39 §7.6): bytes at a cursor → one `Repetition`,
//! kept structured: a regular lattice (types 1, 2, 3, 8, 9) as its counts
//! and steps, any other type as its list of offsets. Type 0 reuses the
//! modal one. Every position lies within ±`wire.max_coord` of the
//! element's own, checked here, so expanding one never overflows.
//!
//! The hierarchical seam: a lattice is what a later hierarchical reader
//! keeps unexpanded (a placement's already reaches `Library` that way, as a
//! `Ref` array); only `Positions` walks one out.
//!
//! Contents:
//! - `pub const Lattice`, `pub const Repetition = union(enum) { lattice, list }`,
//!   `Repetition.count(rep: Repetition) u64`
//! - `pub fn decode(c: *Cursor, gpa: Allocator, last: ?Repetition, buf: *std.ArrayList([2]i64)) Error!Repetition`
//! - `pub const Positions`, `Positions.init(rep: Repetition) Positions`, `Positions.next(p: *Positions) ?[2]i64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Error = @import("../gds/root.zig").Error;
const wire = @import("wire.zig");
const Cursor = wire.Cursor;

/// `cols` × `rows` positions, `(col, row)` at `col·col_step + row·row_step`
/// from the first. Invariant: `cols, rows >= 1`.
pub const Lattice = struct { cols: u32, rows: u32, col_step: [2]i64, row_step: [2]i64 };

/// Where an element repeats, its own position the first.
pub const Repetition = union(enum) {
    lattice: Lattice,
    /// Offsets from the first position, `(0, 0)` first; a view of the
    /// decoder's `buf`, valid until it decodes another list.
    list: []const [2]i64,

    /// How many positions.
    pub fn count(rep: Repetition) u64 {
        return switch (rep) {
            .lattice => |l| @as(u64, l.cols) * l.rows,
            .list => |l| l.len,
        };
    }
};

/// Every position of a repetition, row by row, as offsets from the first.
pub const Positions = struct {
    rep: Repetition,
    i: u64 = 0,

    pub fn init(rep: Repetition) Positions {
        return .{ .rep = rep };
    }

    /// The next offset, or null after the last.
    pub fn next(p: *Positions) ?[2]i64 {
        if (p.i >= p.rep.count()) return null;
        defer p.i += 1;
        return switch (p.rep) {
            .list => |l| l[@intCast(p.i)],
            .lattice => |l| blk: {
                const col: i64 = @intCast(p.i % l.cols);
                const row: i64 = @intCast(p.i / l.cols);
                break :blk .{ col * l.col_step[0] + row * l.row_step[0], col * l.col_step[1] + row * l.row_step[1] };
            },
        };
    }
};

/// Reads one repetition. Types 1-3 are axis lattices of unsigned spaces, 4-7
/// lists of spaces along x or y (5 and 7 on a grid), 8 and 9 lattices of
/// g-delta steps, 10 and 11 lists of g-deltas (11 on a grid); a dimension
/// field counts positions less two. Type 0 is `last`, refused when there is
/// none. A list goes into `buf` (cleared).
pub fn decode(c: *Cursor, gpa: Allocator, last: ?Repetition, buf: *std.ArrayList([2]i64)) Error!Repetition {
    const kind = try c.uint();
    switch (kind) {
        0 => return last orelse c.fail(error.UnsupportedRecord),
        1 => {
            const cols = try dimension(c);
            const rows = try dimension(c);
            const dx = try c.length();
            const dy = try c.length();
            return lattice(c, cols, rows, .{ dx, 0 }, .{ 0, dy });
        },
        2, 3 => {
            const n = try dimension(c);
            const space = try c.length();
            if (kind == 2) return lattice(c, n, 1, .{ space, 0 }, .{ 0, 0 });
            return lattice(c, 1, n, .{ 0, 0 }, .{ 0, space });
        },
        8 => {
            const cols = try dimension(c);
            const rows = try dimension(c);
            const col_step = try c.gdelta();
            return lattice(c, cols, rows, col_step, try c.gdelta());
        },
        9 => {
            const n = try dimension(c);
            return lattice(c, n, 1, try c.gdelta(), .{ 0, 0 });
        },
        4, 5, 6, 7, 10, 11 => {
            const n = try dimension(c);
            // Every space takes a byte at least: a count past the stream is a truncation.
            if (n - 1 > c.bytes.len - c.at) return c.fail(error.Truncated);
            const grid: i64 = if (kind == 5 or kind == 7 or kind == 11) try c.length() else 1;
            buf.clearRetainingCapacity();
            var p: [2]i64 = .{ 0, 0 };
            try buf.append(gpa, p);
            for (1..n) |_| {
                const d: [2]i64 = switch (kind) {
                    4, 5 => .{ try c.length(), 0 },
                    6, 7 => .{ 0, try c.length() },
                    10, 11 => try c.gdelta(),
                    else => unreachable, // the enclosing prong lists exactly these
                };
                // |grid| and each |d| are within 2^62, so the product fits i128.
                p = .{ try c.coord(clamp(@as(i128, p[0]) + @as(i128, d[0]) * grid), wire.max_coord), try c.coord(clamp(@as(i128, p[1]) + @as(i128, d[1]) * grid), wire.max_coord) };
                try buf.append(gpa, p);
            }
            assert(buf.items.len == n);
            return .{ .list = buf.items };
        },
        else => return c.fail(error.UnsupportedRecord),
    }
}

// ---- private ----

/// A dimension field: positions less two, as a `u32` count.
fn dimension(c: *Cursor) Error!u32 {
    const v = try c.uint();
    return c.narrow(u32, v +| 2);
}

/// A lattice whose every position is within `max_coord` of the first:
/// the far corners are the extremes, summed in `i128`.
fn lattice(c: *Cursor, cols: u32, rows: u32, col_step: [2]i64, row_step: [2]i64) Error!Repetition {
    assert(cols >= 1 and rows >= 1);
    for (0..2) |axis| {
        const a = @as(i128, cols - 1) * col_step[axis];
        const b = @as(i128, rows - 1) * row_step[axis];
        const extreme = @max(@abs(a), @abs(b), @abs(a + b));
        if (extreme > wire.max_coord) _ = try c.coord(@intCast(@min(extreme, std.math.maxInt(i64))), wire.max_coord);
    }
    return .{ .lattice = .{ .cols = cols, .rows = rows, .col_step = col_step, .row_step = row_step } };
}

/// `v` saturated into `i64`, for a diagnostic or a bound check.
fn clamp(v: i128) i64 {
    return @intCast(std.math.clamp(v, std.math.minInt(i64), std.math.maxInt(i64)));
}

// ---- tests ----

test "every repetition type places what KLayout places" {
    // Oracle: KLayout 0.30.12 reading the same repetitions on a 10 x 10
    // box (hand-built probe, `begin_shapes_rec`): type 1 (1, 0, 100, 200)
    // is 3 x 2 at 100 and 200; type 4 (2; 100, 300, 50) is x 0, 100, 400,
    // 450, and type 5 the same on grid 10; type 8 (1, 0, (100,10), (-10,200))
    // is 3 x 2 sheared; type 10 (2; (100,-10), (5,7), north 50) and type 11
    // the same on grid 10 accumulate. Positions listed row by row.
    const gpa = std.testing.allocator;
    var diag: @import("../gds/root.zig").Diagnostic = .{};
    var buf: std.ArrayList([2]i64) = .empty;
    defer buf.deinit(gpa);
    const cases = [_]struct { []const u8, []const [2]i64 }{
        .{ &.{ 1, 1, 0, 100, 0xc8, 0x01 }, &.{ .{ 0, 0 }, .{ 100, 0 }, .{ 200, 0 }, .{ 0, 200 }, .{ 100, 200 }, .{ 200, 200 } } },
        .{ &.{ 2, 1, 100 }, &.{ .{ 0, 0 }, .{ 100, 0 }, .{ 200, 0 } } },
        .{ &.{ 3, 0, 0xc8, 0x01 }, &.{ .{ 0, 0 }, .{ 0, 200 } } },
        .{ &.{ 4, 2, 100, 0xac, 0x02, 50 }, &.{ .{ 0, 0 }, .{ 100, 0 }, .{ 400, 0 }, .{ 450, 0 } } },
        .{ &.{ 5, 2, 10, 10, 30, 5 }, &.{ .{ 0, 0 }, .{ 100, 0 }, .{ 400, 0 }, .{ 450, 0 } } },
        .{ &.{ 7, 2, 10, 10, 30, 5 }, &.{ .{ 0, 0 }, .{ 0, 100 }, .{ 0, 400 }, .{ 0, 450 } } },
        .{ &.{ 8, 1, 0, 0x91, 0x03, 20, 0x2b, 0x90, 0x03 }, &.{ .{ 0, 0 }, .{ 100, 10 }, .{ 200, 20 }, .{ -10, 200 }, .{ 90, 210 }, .{ 190, 220 } } },
        .{ &.{ 9, 1, 0x91, 0x03, 21 }, &.{ .{ 0, 0 }, .{ 100, -10 }, .{ 200, -20 } } },
        .{ &.{ 10, 2, 0x91, 0x03, 21, 21, 14, 0xa2, 0x06 }, &.{ .{ 0, 0 }, .{ 100, -10 }, .{ 105, -3 }, .{ 105, 47 } } },
        .{ &.{ 11, 2, 10, 41, 3, 21, 14, 82 }, &.{ .{ 0, 0 }, .{ 100, -10 }, .{ 150, 60 }, .{ 150, 110 } } },
    };
    var last: ?Repetition = null;
    for (cases) |k| {
        var c: Cursor = .{ .bytes = k[0], .at = 0, .diag = &diag };
        const rep = try decode(&c, gpa, last, &buf);
        try std.testing.expectEqual(k[0].len, c.at);
        var got: std.ArrayList([2]i64) = .empty;
        defer got.deinit(gpa);
        var it: Positions = .init(rep);
        while (it.next()) |p| try got.append(gpa, p);
        try std.testing.expectEqualSlices([2]i64, k[1], got.items);
        last = rep;
    }
    // Type 0 is the last one again; with none before it, a refusal.
    var again: Cursor = .{ .bytes = &.{0}, .at = 0, .diag = &diag };
    try std.testing.expectEqual(@as(u64, 4), (try decode(&again, gpa, last, &buf)).count());
    var none: Cursor = .{ .bytes = &.{0}, .at = 0, .diag = &diag };
    try std.testing.expectError(error.UnsupportedRecord, decode(&none, gpa, null, &buf));
}

test "a repetition reaching past the coordinate domain is refused, not wrapped" {
    // Oracle: construct-from-answer: 2^31 + 2 columns 2^20 apart reach
    // past 2^51, beyond the 2^40 domain; a dimension past 32 bits is no count.
    const gpa = std.testing.allocator;
    var diag: @import("../gds/root.zig").Diagnostic = .{};
    var buf: std.ArrayList([2]i64) = .empty;
    defer buf.deinit(gpa);
    var far: Cursor = .{ .bytes = &.{ 2, 0x80, 0x80, 0x80, 0x80, 0x08, 0x80, 0x80, 0x40 }, .at = 0, .diag = &diag };
    try std.testing.expectError(error.CoordinateOutOfRange, decode(&far, gpa, null, &buf));
    var many: Cursor = .{ .bytes = &.{ 2, 0x80, 0x80, 0x80, 0x80, 0x10, 1 }, .at = 0, .diag = &diag };
    try std.testing.expectError(error.ValueOutOfRange, decode(&many, gpa, null, &buf));
}
