//! What a finding is about, by name, where a layer and a place do not say
//! it: the net, device, die or label of a finding with no shape
//! (`Subject`), and both ends of an LVS difference (`Difference`): the
//! layout's device or net, the reference's, and what of them differs. In:
//! a row and its value, from the check that found it. Out: the value by
//! row, for the writers.
//!
//! Six questions (the `Differences` table):
//! 1. In/out: (row, `Difference`) appended, then read by row.
//! 2. How many: one per LVS discrepancy: a handful, or one per device and
//!    net when the two circuits are not the same design.
//! 3. How wide: 96 bytes and a `u32` row; names are interned ids.
//! 4. Access: rows ascend strictly, so a read is a binary search.
//! 5. Lifetime: the findings table's (`report.Violations`).
//! 6. Parallel: none.
//!
//! Contents:
//! - `pub const Subject = struct { what: Subject.What, name: StrId, layer, cell }`
//! - `pub const End = struct { model, name, path, cell, more, net: End.Net }`, `pub const Difference = struct { what: Difference.What, layout: End, reference: End }`
//! - `pub const Differences = struct`, `deinit`, `len(d: *const Differences) u32`,
//!   `of(d: *const Differences, row: u32) ?*const Difference`,
//!   `append(d: *Differences, gpa: Allocator, row: u32, x: Difference) Allocator.Error!void`,
//!   `ensureRoomFor(d: *Differences, gpa: Allocator, other: *const Differences) Allocator.Error!void`,
//!   `extendAssumeRoom(d: *Differences, other: *const Differences, base: u32) void`,
//!   `truncate(d: *Differences, rows: u32) void`,
//!   `permute(d: *Differences, gpa: Allocator, inverse: []const u32) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const StrId = @import("geom").StrId;
const TerminalRole = @import("role.zig").TerminalRole;

/// The net, device, die or label a finding with no shape is about, by its
/// name: a netlist-only ERC run's findings (report E02), a system run's per
/// die (report L10), a label on no shape (catalog LVS-001).
pub const Subject = struct {
    what: What,
    name: StrId,
    /// A label's layer, for a row the run has no one deck to name by
    /// `Violation.layer` (a system run); null for the rest.
    layer: ?StrId = null,
    /// The cell that draws a label; null for the rest, and for a label no
    /// cell draws.
    cell: ?StrId = null,

    pub const What = enum(u8) { net, device, die, label };
};

/// One side of an LVS difference: its device, its net, or neither where
/// that side has none.
pub const End = struct {
    /// The device's model, or the cell of a placement kept whole; null for
    /// no device.
    model: ?StrId = null,
    /// A reference device's card or instance; null on the layout, whose
    /// devices have no name but their place (the row's).
    name: ?StrId = null,
    /// The placements a reference device lies in, outermost first
    /// (`X1.X2`); null at the top. A reference net's name holds its own.
    path: ?StrId = null,
    /// The cell or subcircuit the device or net lies in, in a comparison
    /// made cell by cell; its names count within it. Null in a flat one.
    cell: ?StrId = null,
    /// How many more devices of that side were merged into this one.
    more: u32 = 0,
    net: Net = .none,

    pub const Net = union(enum) { none, unnamed, named: StrId };
};

/// An LVS difference as a report names it. The row's `rule` says which kind
/// it is, `at`, `layer` and the marker where the layout's end lies.
pub const Difference = struct {
    what: What = .node,
    layout: End = .{},
    reference: End = .{},

    /// What of the two ends differs.
    pub const What = union(enum) {
        /// The device or net itself: it has no partner, or another model.
        node,
        /// Which net a terminal is on. An end whose net is `.none` has no
        /// single net to set against the other's.
        terminal: TerminalRole,
        /// A parameter: the row's `measured` is the layout's value, its
        /// `limit` the reference's, when both are finite.
        param: StrId,
        /// One the reference states and the layout does not measure.
        unmeasured: StrId,
        /// Such a `w` or `l`, of a gate whose box gives neither (catalog
        /// LVS-060).
        bent_gate: StrId,
    };
};

/// `x[k]` is what row `row[k]` is about, `row` strictly ascending.
pub const Differences = struct {
    row: std.ArrayList(u32) = .empty,
    x: std.ArrayList(Difference) = .empty,

    pub fn deinit(d: *Differences, gpa: Allocator) void {
        d.row.deinit(gpa);
        d.x.deinit(gpa);
        d.* = undefined;
    }

    pub fn len(d: *const Differences) u32 {
        return @intCast(d.row.items.len);
    }

    /// Row `row`'s, or null for a row that is no LVS difference.
    /// `O(log n)`; the table's next write invalidates it.
    pub fn of(d: *const Differences, row: u32) ?*const Difference {
        const k = std.sort.binarySearch(u32, d.row.items, row, order) orelse return null;
        return &d.x.items[k];
    }

    /// Asserts `row` is past every row held.
    pub fn append(d: *Differences, gpa: Allocator, row: u32, x: Difference) Allocator.Error!void {
        assert(d.row.items.len == d.x.items.len);
        if (d.row.items.len != 0) assert(d.row.items[d.row.items.len - 1] < row);
        try d.row.ensureUnusedCapacity(gpa, 1);
        try d.x.append(gpa, x);
        d.row.appendAssumeCapacity(row);
    }

    pub fn ensureRoomFor(d: *Differences, gpa: Allocator, other: *const Differences) Allocator.Error!void {
        try d.row.ensureUnusedCapacity(gpa, other.row.items.len);
        try d.x.ensureUnusedCapacity(gpa, other.x.items.len);
    }

    /// Appends `other`'s, `base` added to each row. Asserts the room
    /// (`ensureRoomFor`) and that `base` is past every row held.
    pub fn extendAssumeRoom(d: *Differences, other: *const Differences, base: u32) void {
        if (d.row.items.len != 0) assert(d.row.items[d.row.items.len - 1] < base);
        for (other.row.items) |r| d.row.appendAssumeCapacity(base + r);
        d.x.appendSliceAssumeCapacity(other.x.items);
    }

    /// Drops those of rows from `rows` on.
    pub fn truncate(d: *Differences, rows: u32) void {
        const kept = std.sort.lowerBound(u32, d.row.items, rows, order);
        d.row.shrinkRetainingCapacity(kept);
        d.x.shrinkRetainingCapacity(kept);
    }

    /// Follows a sort of the rows: old row `r` is now `inverse[r]`.
    pub fn permute(d: *Differences, gpa: Allocator, inverse: []const u32) Allocator.Error!void {
        const n = d.row.items.len;
        const at = try gpa.alloc([2]u32, n);
        defer gpa.free(at);
        const old = try gpa.dupe(Difference, d.x.items);
        defer gpa.free(old);
        for (at, d.row.items, 0..) |*a, r, k| a.* = .{ inverse[r], @intCast(k) };
        std.mem.sortUnstable([2]u32, at, {}, struct {
            fn less(_: void, a: [2]u32, b: [2]u32) bool {
                return a[0] < b[0];
            }
        }.less);
        for (at, d.row.items, d.x.items) |a, *r, *x| {
            r.* = a[0];
            x.* = old[a[1]];
        }
    }

    fn order(a: u32, b: u32) std.math.Order {
        return std.math.order(a, b);
    }
};

comptime {
    assert(@sizeOf(Difference) <= 96);
}
