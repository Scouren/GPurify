//! A ledger of measured values (`tests/xcheck/<comparison>.tsv`) → its
//! rows, and what a comparison measured → the rows it breaks. The
//! comparisons measure (pex_bench.zig against JKU's bench,
//! tests/extract/fastcap.zig against FastCap, ...); this file only reads and
//! judges, so the default suite holds each ledger's contract and the
//! judging rules without the other tool.
//!
//! A row names one compared value by three key columns, then a status:
//! `agrees`, ours is within the measurement's tolerance of the other
//! tool's value; `differs`, ours is not, the note says why, and the `ours`
//! column records our value, which ours must keep to the same tolerance (a
//! differing row that moves is a change to review, not noise).
//!
//! Contents:
//! - `pub const Status = enum { agrees, differs }`, `pub const Row = struct`.
//! - `pub const Measured = struct`: one value of the other tool's and ours, or why ours is missing.
//! - `pub fn read(arena: Allocator, path: []const u8, text: []const u8, problems: *Problems) Allocator.Error![]const Row`:
//!   every row, each malformed line a problem.
//! - `pub fn judgeInto(arena: Allocator, path: []const u8, rows: []const Row, measured: []const Measured, problems: *Problems) Allocator.Error!void`:
//!   each measured value its row does not hold, each row nothing measured.
//! - `pub fn relative(got: f64, want: f64) f64`: |got − want| / |want|, exact against 0.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Problems = @import("ledger.zig").Problems;

/// A row's verdict on one compared value.
pub const Status = enum(u8) {
    /// Ours is within the measurement's tolerance of the other tool's
    /// value; `ours` is `-` and the note empty.
    agrees,
    /// Ours is not; the note says why and `ours` records our value, to
    /// which ours is held at the same tolerance.
    differs,
};

/// One ledger line; every slice points into the ledger text or the arena.
pub const Row = struct {
    /// The three key columns joined by single spaces.
    key: []const u8,
    status: Status,
    /// Our recorded value for a `differs` row; null for `agrees`.
    ours: ?f64,
    note: []const u8,
    /// 1-based, for messages.
    line: u32,
};

/// One value of the other tool's and ours for it.
pub const Measured = struct {
    /// The row's three key columns joined by single spaces.
    key: []const u8,
    /// The other tool's value.
    want: f64,
    /// The relative tolerance the other tool's own accuracy leaves.
    tolerance: f64,
    /// Ours, or why the run gave none.
    got: union(enum) { value: f64, refused: []const u8 },
};

/// Bound on ledger lines.
const max_lines = 4096;

/// Reads every row after the column header (the first line that is no `#`
/// comment). A line without six columns, an unknown status, a `differs`
/// row with no note or no recorded value, an `agrees` row with one, and a
/// second row of one key are problems, and the line is left out.
pub fn read(arena: Allocator, path: []const u8, text: []const u8, problems: *Problems) Allocator.Error![]const Row {
    var rows: std.ArrayList(Row) = .empty;
    var keys: std.StringHashMapUnmanaged(u32) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var header = true;
    var n: u32 = 0;
    while (lines.next()) |line| {
        n += 1;
        assert(n <= max_lines);
        if (line.len == 0 or line[0] == '#') continue;
        if (header) {
            header = false;
            continue;
        }
        var f: [6][]const u8 = undefined;
        var cols = std.mem.splitScalar(u8, line, '\t');
        var k: usize = 0;
        while (cols.next()) |c| : (k += 1) if (k < f.len) {
            f[k] = c;
        };
        const why: ?[]const u8 = why: {
            if (k != f.len) break :why try std.fmt.allocPrint(arena, "{d} columns, not 6", .{k});
            const status = std.meta.stringToEnum(Status, f[3]) orelse break :why try std.fmt.allocPrint(arena, "status {s}", .{f[3]});
            const ours: ?f64 = if (std.mem.eql(u8, f[4], "-")) null else std.fmt.parseFloat(f64, f[4]) catch break :why try std.fmt.allocPrint(arena, "ours {s}", .{f[4]});
            switch (status) {
                .agrees => if (ours != null or f[5].len != 0) break :why "agrees with a recorded value or a note",
                .differs => if (ours == null or f[5].len == 0) break :why "differs without a recorded value and a note",
            }
            const key = try std.fmt.allocPrint(arena, "{s} {s} {s}", .{ f[0], f[1], f[2] });
            const seen = try keys.getOrPut(arena, key);
            if (seen.found_existing) break :why try std.fmt.allocPrint(arena, "{s} again (line {d})", .{ key, seen.value_ptr.* });
            seen.value_ptr.* = n;
            try rows.append(arena, .{ .key = key, .status = status, .ours = ours, .note = f[5], .line = n });
            break :why null;
        };
        if (why) |w| try problems.append(arena, try std.fmt.allocPrint(arena, "{s}:{d}: {s}", .{ path, n, w }));
    }
    assert(rows.items.len <= n);
    return rows.items;
}

/// Appends a problem, named by ledger line and key, for each measured value
/// with no row, one that did not run, an `agrees` row off by more than its
/// tolerance, a `differs` row within it or moved from its recorded value
/// by more than it; and one for each row nothing measured.
pub fn judgeInto(arena: Allocator, path: []const u8, rows: []const Row, measured: []const Measured, problems: *Problems) Allocator.Error!void {
    const used = try arena.alloc(bool, rows.len);
    @memset(used, false);
    for (measured) |m| {
        assert(m.tolerance > 0);
        const i = for (rows, 0..) |r, i| {
            if (std.mem.eql(u8, r.key, m.key)) break i;
        } else {
            try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: no ledger row", .{m.key}));
            continue;
        };
        assert(!used[i]);
        used[i] = true;
        const r = rows[i];
        const at = try std.fmt.allocPrint(arena, "{s}:{d} {s}", .{ path, r.line, m.key });
        const got = switch (m.got) {
            .refused => |why| {
                try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: did not run: {s}", .{ at, why }));
                continue;
            },
            .value => |v| v,
        };
        const off = relative(got, m.want);
        switch (r.status) {
            .agrees => if (!(off <= m.tolerance))
                try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: marked agrees, off by {d:.3} % (tolerance {d:.3} %)", .{ at, off * 100, m.tolerance * 100 })),
            .differs => if (off <= m.tolerance) {
                try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: marked differs, but agrees", .{at}));
            } else if (!(relative(got, r.ours.?) <= m.tolerance)) {
                try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: differs, ours moved from the recorded {d} to {d}", .{ at, r.ours.?, got }));
            },
        }
    }
    for (rows, used) |r, u| if (!u)
        try problems.append(arena, try std.fmt.allocPrint(arena, "{s}:{d} {s}: nothing measured it", .{ path, r.line, r.key }));
}

/// |got − want| / |want|: 0 or infinity when `want` is 0 (a count of
/// nothing agrees only with nothing); NaN, which fails every `<=`, for a
/// NaN input.
pub fn relative(got: f64, want: f64) f64 {
    if (want == 0) return if (got == 0) 0 else std.math.inf(f64);
    const out = @abs(got - want) / @abs(want);
    assert(std.math.isNan(out) or out >= 0);
    return out;
}
