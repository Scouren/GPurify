//! The short and open isolation rows: one table per report id, each row
//! located on its first shape and carrying its pair of names, its marker
//! drawn only when markers were asked for. In: findings as shapes, joins,
//! steps, gaps and boxes. Out: rows appended to `Violations` one id at a
//! time, each with its `RuleRun`. Cites: KLayout's report database marker
//! shapes (polygon, box, edge, edge pair; gap report F02).
//!
//! Contents:
//! - `pub const Kind = enum(u8)`: the report ids, in report order; `Kind.id(k: Kind) []const u8`
//! - `pub const Mark = union(enum) { point, shape, join, step, gap, box }`: what a row draws.
//! - `pub const Row = struct`: one finding.
//! - `pub const Writer = struct`, `deinit`, `push(w: *Writer, gpa: Allocator, row: Row) Allocator.Error!void`,
//!   `flush(w: *Writer, gpa: Allocator, strings: *const StrTable, kinds: []const Kind, examined: u64, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Point = geom.Point;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const GeometryStore = geom.GeometryStore;
const report = @import("../../report.zig");
const Violations = report.Violations;
const Measurement = report.Measurement;
const RuleRun = report.RuleRun;

/// Every report id short and open isolation writes, in report order.
pub const Kind = enum(u8) {
    /// Per pair: how many routes share no cuttable shape.
    short_routes,
    /// A shape on every route: removing it alone separates the pair.
    short_articulation,
    /// A join on every route: parting its two shapes alone separates.
    short_bridge,
    /// A shape of the smallest set whose removal separates the pair.
    short_cut,
    /// A step of one of the routes sharing no cuttable shape.
    short_route,
    /// A step of a route no allowed cut can break.
    short_uncuttable,
    /// A net whose pairs were not all analysed.
    short_deferred,
    /// One piece of a name drawn on several nets.
    open_piece,
    /// The nearest approach joining two pieces of a name.
    open_gap,

    /// The report id: `lvs.` and the tag.
    pub fn id(k: Kind) []const u8 {
        return switch (k) {
            inline else => |tag| "lvs." ++ @tagName(tag),
        };
    }
};

/// What a row draws in a results database.
pub const Mark = union(enum) {
    /// Nothing beyond its point.
    point,
    /// The shape's outline.
    shape: PolyId,
    /// Where two shapes meet: the box their boxes share.
    join: [2]PolyId,
    /// A step of a route: the edge from one shape's box centre to the next.
    step: [2]PolyId,
    /// The two nearest edges of two shapes: an edge pair.
    gap: [4]Point,
    /// A box.
    box: Bbox,
};

/// One finding: on shape `a`, naming `b` too, about the names `names`.
pub const Row = struct {
    kind: Kind,
    a: PolyId,
    b: PolyId = report.no_shape,
    measured: Measurement,
    limit: Measurement,
    /// The pair of names a short row is about; an open row names one label,
    /// which its shape carries.
    names: ?[2]StrId,
    /// Where a short row sits among its short's rows (`report.Place`);
    /// needs `names`.
    place: report.Place = .none,
    mark: Mark = .point,
    severity: report.Severity = .@"error",
};

/// One row table per `Kind`, filled in any order and flushed in report
/// order. Invariant: every row's rule is its table's kind.
pub const Writer = struct {
    store: *const GeometryStore,
    strings: *const StrTable,
    /// Whether rows carry their marks (`--rdb`); off, only points.
    markers: bool,
    tables: [kind_count]Violations = @splat(.{}),

    pub fn deinit(w: *Writer, gpa: Allocator) void {
        for (&w.tables) |*t| t.deinit(gpa);
    }

    /// Appends `row` on its shape `a` (its layer and first vertex),
    /// carrying its names, drawing its mark when markers are on. Asserts
    /// the row's shapes are the store's.
    pub fn push(w: *Writer, gpa: Allocator, row: Row) Allocator.Error!void {
        assert(@backingInt(row.a) < w.store.polyCount());
        assert(row.b == report.no_shape or @backingInt(row.b) < w.store.polyCount());
        const table = &w.tables[@backingInt(row.kind)];
        try table.push(gpa, .{
            .rule = report.ruleId(w.strings, row.kind.id()),
            .layer = w.store.polyLayer(row.a),
            .severity = row.severity,
            .at = w.store.firstVertex(row.a),
            .measured = row.measured,
            .limit = row.limit,
            .shape_a = row.a,
            .shape_b = row.b,
        });
        const at = table.len() - 1;
        assert(row.place == .none or row.names != null);
        if (row.names) |names| {
            try table.setLabels(gpa, at, names);
            table.setPlace(at, row.place);
        }
        if (w.markers) try w.draw(gpa, table, at, row.mark);
    }

    /// Moves the tables of `kinds` into `out`, in that order, each with a
    /// `RuleRun` that examined `examined` items.
    pub fn flush(w: *Writer, gpa: Allocator, strings: *const StrTable, kinds: []const Kind, examined: u64, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void {
        for (kinds) |k| {
            const before = out.len();
            const table = &w.tables[@backingInt(k)];
            try out.extend(gpa, table);
            assert(out.len() == before + table.len());
            try report.recordRun(gpa, runs, out, before, report.ruleId(strings, k.id()), .ran, examined);
            table.truncate(0);
        }
    }

    // ---- private ----

    fn draw(w: *const Writer, gpa: Allocator, table: *Violations, row: u32, mark: Mark) Allocator.Error!void {
        const store = w.store;
        switch (mark) {
            .point => {},
            .shape => |p| {
                const ring = store.polyVerts(p);
                const points = try gpa.alloc(Point, ring.xs.len);
                defer gpa.free(points);
                for (points, ring.xs, ring.ys) |*q, x, y| q.* = .{ .x = x, .y = y };
                try table.setMarker(gpa, row, .{ .shape = .polygon, .points = points });
            },
            .join => |pair| {
                const meet = store.polyBbox(pair[0]).intersection(store.polyBbox(pair[1])) orelse store.polyBbox(pair[0]);
                try table.setMarker(gpa, row, .{ .shape = .box, .points = &.{ .{ .x = meet.xlo, .y = meet.ylo }, .{ .x = meet.xhi, .y = meet.yhi } } });
            },
            .step => |pair| try table.setMarker(gpa, row, .{ .shape = .edge, .points = &.{ centre(store.polyBbox(pair[0])), centre(store.polyBbox(pair[1])) } }),
            .gap => |points| try table.setMarker(gpa, row, .{ .shape = .edge_pair, .points = &points }),
            .box => |b| try table.setMarker(gpa, row, .{ .shape = .box, .points = &.{ .{ .x = b.xlo, .y = b.ylo }, .{ .x = b.xhi, .y = b.yhi } } }),
        }
    }
};

const kind_count = @typeInfo(Kind).@"enum".field_names.len;

// The LVS id list interns these last, in this order.
comptime {
    const ids = @import("../records.zig").rule_ids;
    assert(ids.len > kind_count);
    for (std.enums.values(Kind), ids[ids.len - kind_count ..]) |k, name| assert(std.mem.eql(u8, k.id(), name));
}

// ---- private ----

fn centre(b: Bbox) Point {
    return .{ .x = @divFloor(b.xlo + b.xhi, 2), .y = @divFloor(b.ylo + b.yhi, 2) };
}
