//! The report every engine writes. In: one finding at a time from DRC, ERC
//! and LVS, and one rule row's outcome. Out: the `Violations` columns in
//! canonical order (`Violations.sortCanonical`, the byte-determinism gate)
//! and one `RuleRun` per configured rule, so a clean table can be told apart
//! from rules that never ran. Ported from crates/check/src/report/{mod,
//! violation,measure}.rs.
//!
//! Measurement layout (DOD): Rust's `Measurement` is a 32-byte enum (an
//! `i128` payload), and a row held two of them. Here a measurement is a kind
//! byte plus an `i128` payload (exact for lengths, areas and counts; the
//! `f64` bits for the rest), and the table stores the kind once per row,
//! shared by `measured` and `limit`: 33 bytes for the pair instead of 64,
//! and a row whose measured and limit differ in dimension is unrepresentable
//! (Rust only documented it). The rare fix hint lives in a sparse side table.
//!
//! Marker geometry (gap report F02: what a viewer draws for a finding, an edge
//! pair, an edge, a box or a ring) is another sparse side table: a row
//! without one costs nothing, a row with one costs a row index, a shape
//! byte, a start and its points. Its rows ascend strictly, so a lookup is a
//! binary search and every table operation keeps the order without a sort.
//!
//! Contents:
//! - `pub const Severity = enum(u8) { warning, @"error" }`
//! - `pub const Kind = enum(u8)`, `pub const LimitSense = enum(u8) { minimum, maximum }`
//! - `pub const Measurement = struct`, `Measurement.length(v: Dbu) Measurement`,
//!   `area(v: DbuArea)`, `ratio(v: f64)`, `count(v: u32)`, `voltage(v: Millivolts)`,
//!   `current(v: Microamps)`, `resistance(v: Ohms)`,
//!   `exact(m: Measurement) i128`, `float(m: Measurement) f64`,
//!   `isFinite(m: Measurement) bool`, `eql(a: Measurement, b: Measurement) bool`,
//!   `violates(m: Measurement, limit: Measurement, sense: LimitSense) bool`,
//!   `format(m: Measurement, w: *std.Io.Writer) std.Io.Writer.Error!void`
//! - `pub const Millivolts`, `pub const Microamps`, `pub const Ohms`
//! - `pub const nowhere: Point`, `pub const no_layer: LayerId`, `pub const no_shape: PolyId`
//! - `pub fn ruleId(strings: *const StrTable, name: []const u8) StrId`
//! - `pub const Violation = struct`, `pub const Load = struct { instance: StrId, terminal: StrId }`
//! - `pub const Place = union(enum(u8)) { none, step, cut }`,
//!   `Place.write(p: Place, w: *std.Io.Writer, measured: i128, limit: i128) std.Io.Writer.Error!void`
//! - `pub const MarkerShape = enum(u8) { edge_pair, edge, box, polygon }`, `MarkerShape.fits(s, points: usize) bool`,
//!   `pub const Marker = struct { shape: MarkerShape, points: []const Point }`
//! - `pub const Violations = struct`, `deinit`, `len(v: *const Violations) u32`,
//!   `push(v: *Violations, gpa: Allocator, row: Violation) Allocator.Error!void`,
//!   `get(v: *const Violations, row: u32) Violation`,
//!   `fixOf(v: *const Violations, row: u32) ?Measurement`,
//!   `setFix(v: *Violations, gpa: Allocator, row: u32, fix: Measurement) Allocator.Error!void`,
//!   `loadOf(v: *const Violations, row: u32) ?Load`,
//!   `setLoad(v: *Violations, gpa: Allocator, row: u32, load: Load) Allocator.Error!void`,
//!   `labelsOf(v: *const Violations, row: u32) ?[2]StrId`,
//!   `setLabels(v: *Violations, gpa: Allocator, row: u32, names: [2]StrId) Allocator.Error!void`,
//!   `placeOf(v: *const Violations, row: u32) Place`,
//!   `setPlace(v: *Violations, row: u32, place: Place) void`,
//!   `markerOf(v: *const Violations, row: u32) ?Marker`,
//!   `setMarker(v: *Violations, gpa: Allocator, row: u32, marker: Marker) Allocator.Error!void`,
//!   `pushRow(v: *Violations, gpa: Allocator, other: *const Violations, row: u32) Allocator.Error!void`,
//!   `extend(v: *Violations, gpa: Allocator, other: *const Violations) Allocator.Error!void`,
//!   `truncate(v: *Violations, new_len: u32) void`,
//!   `sortCanonical(v: *Violations, gpa: Allocator) Allocator.Error!void`
//! - `pub const RuleRun = struct`, `pub const Outcome = union(enum)`, `pub const Verdict = struct`,
//!   `pub const refused: Verdict`, `pub const SkipReason = enum(u8)`
//! - `pub fn recordRun(gpa: Allocator, runs: *std.ArrayList(RuleRun), out: *const Violations, violations_before: u32, rule: StrId, outcome: Outcome, examined: u64) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const Point = geom.Point;
const StrId = geom.StrId;
const StrTable = geom.StrTable;

/// How bad a finding is. Ordered, `warning < error`, so the max over a run
/// is its worst.
pub const Severity = enum(u8) {
    /// Does not fail the run: a DRC or ERC row the deck marks `warning`.
    /// LVS never reports one.
    warning,
    /// Fails the run.
    @"error",
};

/// A measurement's dimension, in Rust's variant order (the sort key's order).
/// The electrical kinds fix a prefix, so a report column has one scale.
pub const Kind = enum(u8) {
    /// Grid units, exact: spacing, width, enclosure, extension.
    length,
    /// Square grid units, exact.
    area,
    /// Dimensionless `f64`: antenna ratios, density fractions.
    ratio,
    /// A `u32` count: vias in an array, drivers on a net.
    count,
    /// Millivolts, `f64`.
    voltage,
    /// Microamps, `f64`.
    current,
    /// Ohms, `f64`.
    resistance,

    fn isFloat(k: Kind) bool {
        return switch (k) {
            .length, .area, .count => false,
            .ratio, .voltage, .current, .resistance => true,
        };
    }
};

/// Which side of a limit is the violation; the rule's, not the measurement's.
pub const LimitSense = enum(u8) {
    /// Violated below the limit: widths, spacings.
    minimum,
    /// Violated above: densities, antenna ratios, resistances, IR drop.
    maximum,
};

pub const Millivolts = geom.Qty(.voltage, .milli);
pub const Microamps = geom.Qty(.current, .micro);
pub const Ohms = geom.Qty(.resistance, .base);

/// A measured quantity carrying its dimension. Invariant: `raw` is the exact
/// value for `length`, `area` and `count`, and the `f64`'s bits
/// (zero-extended) for every other kind; the constructors establish it.
pub const Measurement = struct {
    kind: Kind,
    raw: i128,

    pub fn length(v: Dbu) Measurement {
        return .{ .kind = .length, .raw = v };
    }

    pub fn area(v: DbuArea) Measurement {
        return .{ .kind = .area, .raw = v };
    }

    pub fn ratio(v: f64) Measurement {
        return fromFloat(.ratio, v);
    }

    pub fn count(v: u32) Measurement {
        return .{ .kind = .count, .raw = v };
    }

    pub fn voltage(v: Millivolts) Measurement {
        return fromFloat(.voltage, v.raw);
    }

    pub fn current(v: Microamps) Measurement {
        return fromFloat(.current, v.raw);
    }

    pub fn resistance(v: Ohms) Measurement {
        return fromFloat(.resistance, v.raw);
    }

    /// The value of a `length`, `area` or `count`; asserts the kind.
    pub fn exact(m: Measurement) i128 {
        assert(!m.kind.isFloat());
        return m.raw;
    }

    /// The value of a `ratio`, `voltage`, `current` or `resistance` in its
    /// fixed unit; asserts the kind.
    pub fn float(m: Measurement) f64 {
        assert(m.kind.isFloat());
        return @bitCast(@as(u64, @intCast(m.raw)));
    }

    /// False for a NaN or an infinity, which would pass every rule silently.
    /// The exact kinds are always finite.
    pub fn isFinite(m: Measurement) bool {
        return !m.kind.isFloat() or std.math.isFinite(m.float());
    }

    /// Value equality, as Rust's derived `PartialEq`: floats compare as
    /// floats (`-0 == 0`, a NaN equals nothing).
    pub fn eql(a: Measurement, b: Measurement) bool {
        if (a.kind != b.kind) return false;
        return if (a.kind.isFloat()) a.float() == b.float() else a.raw == b.raw;
    }

    /// Whether `m` violates `limit` under `sense`. Strict: a value exactly
    /// at its limit is legal under both senses. Asserts one kind and, both
    /// finite.
    pub fn violates(m: Measurement, limit: Measurement, sense: LimitSense) bool {
        assert(m.kind == limit.kind);
        assert(m.isFinite() and limit.isFinite());
        const lo, const hi = switch (sense) {
            .minimum => .{ m, limit },
            .maximum => .{ limit, m },
        };
        return if (m.kind.isFloat()) lo.float() < hi.float() else lo.raw < hi.raw;
    }

    /// With its unit, at the kind's fixed scale: `200 dbu`, `400 dbu^2`,
    /// `1800 mV`, `120 uA`, `12.4 ohm`; a ratio or count bare. Use with `{f}`.
    pub fn format(m: Measurement, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (m.kind) {
            .length => try w.print("{d} dbu", .{m.raw}),
            .area => try w.print("{d} dbu^2", .{m.raw}),
            .ratio => try geom.float.display(w, m.float()),
            .count => try w.print("{d}", .{m.raw}),
            .voltage => try w.print("{f}", .{Millivolts{ .raw = m.float() }}),
            .current => try w.print("{f}", .{Microamps{ .raw = m.float() }}),
            .resistance => try w.print("{f}", .{Ohms{ .raw = m.float() }}),
        }
    }

    // ---- private ----

    fn fromFloat(kind: Kind, v: f64) Measurement {
        return .{ .kind = kind, .raw = @as(u64, @bitCast(v)) };
    }
};

/// `Violation.at` of a finding with no place (an LVS row): the origin.
pub const nowhere: Point = .{ .x = 0, .y = 0 };
/// `Violation.layer` of a finding on no layer: an LVS or system row.
pub const no_layer: LayerId = @fromBackingInt(std.math.maxInt(u16));
/// A shape column's "no shape": `shape_a` of an edge-layer or LVS finding,
/// `shape_b` of a finding naming one shape.
pub const no_shape: PolyId = @fromBackingInt(std.math.maxInt(u32));

/// One finding, as pushed and as `Violations.get` gathers it.
pub const Violation = struct {
    /// The deck's id for the rule, or the LVS report id (`lvs.*`), interned.
    rule: StrId,
    /// The layer reported on; `no_layer` for an LVS or system finding.
    layer: LayerId,
    severity: Severity,
    /// Where to look, in grid units; each rule kind picks its own point.
    at: Point,
    /// What the rule measured; the same kind as `limit`.
    measured: Measurement,
    /// The limit `measured` was held to: for a table rule, the cell applied.
    limit: Measurement,
    /// The offending shape, or `no_shape` when none can be named.
    shape_a: PolyId,
    /// The other shape of a pair, or `no_shape`.
    shape_b: PolyId,
};

/// The simulated terminal a finding is attributed to (`--currents`): the
/// simulator's instance (`x1.mn1`) and terminal (`d`).
pub const Load = struct { instance: StrId, terminal: StrId };

/// What a finding's marker draws, in grid units, as KLayout's report
/// database and the ASCII results format carry it (gap report F02).
pub const MarkerShape = enum(u8) {
    /// Two directed edges, points 0 to 1 and 2 to 3: the two sides a width,
    /// spacing or enclosure measured between.
    edge_pair,
    /// One directed edge, points 0 to 1.
    edge,
    /// An axis-aligned box, its low corner then its high corner.
    box,
    /// One open ring of at least three points, the closing edge implied.
    polygon,

    /// Whether `points` points make this shape.
    pub fn fits(s: MarkerShape, points: usize) bool {
        return switch (s) {
            .edge_pair => points == 4,
            .edge, .box => points == 2,
            .polygon => points >= 3,
        };
    }
};

/// One finding's marker. Read from `Violations.markerOf`, `points` borrows
/// the table's and is invalidated by the table's next write.
pub const Marker = struct { shape: MarkerShape, points: []const Point };

/// Where a short isolation row sits among its short's rows (catalog
/// LVS-005): the writers print it, and the canonical order lists a short's
/// routes route by route and step by step, and its cut shape by shape.
pub const Place = union(enum(u8)) {
    none,
    /// A step of route `route` of the `routes` listed, from 1; the row's
    /// `measured` is the step, its `limit` the route's steps.
    step: struct { route: u16, routes: u16 },
    /// A shape of the short's minimum cut; `measured` is its place in the
    /// cut, from 1, and `limit` the cut's size.
    cut,

    /// The place in words, with the row's counts `measured` and `limit`:
    /// `route 2 of 3, step 4 of 5`, `shape 1 of a 2-shape cut`. Asserts a
    /// place and counts from 1.
    pub fn write(p: Place, w: *std.Io.Writer, measured: i128, limit: i128) std.Io.Writer.Error!void {
        assert(p != .none);
        assert(measured >= 1 and measured <= limit);
        switch (p) {
            .none => unreachable,
            .step => |s| try w.print("route {d} of {d}, step {d} of {d}", .{ s.route, s.routes, measured, limit }),
            .cut => try w.print("shape {d} of a {d}-shape cut", .{ measured, limit }),
        }
    }
};

/// Every violation from a run, SoA. Invariant: every row column holds `len()`
/// rows; `fix_row` and `load_row` ascend only until the next `setFix` or
/// `setLoad`, `label_row` ascends strictly, and all name rows below
/// `len()`. Read the columns directly; write through the methods.
pub const Violations = struct {
    rule: std.ArrayList(StrId) = .empty,
    layer: std.ArrayList(LayerId) = .empty,
    severity: std.ArrayList(Severity) = .empty,
    at: std.ArrayList(Point) = .empty,
    /// One kind per row, shared by `measured` and `limit`.
    kind: std.ArrayList(Kind) = .empty,
    measured: std.ArrayList(i128) = .empty,
    limit: std.ArrayList(i128) = .empty,
    shape_a: std.ArrayList(PolyId) = .empty,
    shape_b: std.ArrayList(PolyId) = .empty,
    /// Sparse fix hints: row `fix_row[i]` has `fix_value[i]` (for an antenna
    /// finding, the least diode area that clears it; catalog ERC-A15).
    fix_row: std.ArrayList(u32) = .empty,
    fix_value: std.ArrayList(Measurement) = .empty,
    /// Sparse attributions: row `load_row[i]` is a grid finding whose
    /// current comes most from the simulated terminal `load[i]` (catalog
    /// ERC-E14).
    load_row: std.ArrayList(u32) = .empty,
    load: std.ArrayList(Load) = .empty,
    /// Label pairs: row `label_row[i]`, strictly ascending, is about a
    /// short between the two labels `labels[i]` (`lvs.net_seed_conflict`,
    /// `lvs.short_path` and the short isolation rows; catalog LVS-005).
    /// Every row of a long route carries one, so both ways are logarithmic.
    label_row: std.ArrayList(u32) = .empty,
    labels: std.ArrayList([2]StrId) = .empty,
    /// The labelled row's place among its short's rows; `.none` for most.
    label_place: std.ArrayList(Place) = .empty,
    /// Sparse markers (gap report F02): row `marker_row[k]`, strictly ascending,
    /// draws `marker_shape[k]` through `marker_points` from
    /// `marker_start[k]` to the next marker's start (the last to the end).
    marker_row: std.ArrayList(u32) = .empty,
    marker_shape: std.ArrayList(MarkerShape) = .empty,
    marker_start: std.ArrayList(u32) = .empty,
    marker_points: std.ArrayList(Point) = .empty,

    pub fn deinit(v: *Violations, gpa: Allocator) void {
        inline for (@typeInfo(Violations).@"struct".field_names) |name| @field(v, name).deinit(gpa);
    }

    /// Rows; alone, zero does not mean clean (see `RuleRun`).
    pub fn len(v: *const Violations) u32 {
        return @intCast(v.rule.items.len);
    }

    /// Appends one row. Asserts one kind for measured and limit, both finite
    /// (a NaN compares false against every limit and reads as clean), and
    /// the row count stays a `u32`. On error the table is unchanged.
    pub fn push(v: *Violations, gpa: Allocator, row: Violation) Allocator.Error!void {
        assert(row.measured.kind == row.limit.kind);
        assert(row.measured.isFinite() and row.limit.isFinite());
        assert(v.rule.items.len < std.math.maxInt(u32));
        try v.ensureUnusedCapacity(gpa, 1);
        v.rule.appendAssumeCapacity(row.rule);
        v.layer.appendAssumeCapacity(row.layer);
        v.severity.appendAssumeCapacity(row.severity);
        v.at.appendAssumeCapacity(row.at);
        v.kind.appendAssumeCapacity(row.measured.kind);
        v.measured.appendAssumeCapacity(row.measured.raw);
        v.limit.appendAssumeCapacity(row.limit.raw);
        v.shape_a.appendAssumeCapacity(row.shape_a);
        v.shape_b.appendAssumeCapacity(row.shape_b);
    }

    /// Row `row`, gathered from every column; the fix hint is `fixOf`'s.
    pub fn get(v: *const Violations, row: u32) Violation {
        const kind = v.kind.items[row];
        return .{
            .rule = v.rule.items[row],
            .layer = v.layer.items[row],
            .severity = v.severity.items[row],
            .at = v.at.items[row],
            .measured = .{ .kind = kind, .raw = v.measured.items[row] },
            .limit = .{ .kind = kind, .raw = v.limit.items[row] },
            .shape_a = v.shape_a.items[row],
            .shape_b = v.shape_b.items[row],
        };
    }

    /// Row `row`'s fix hint, or null for most rows.
    /// ponytail: a linear scan of the sparse hints, O(hints) per call; index
    /// it if a writer ever reads hints for many rows of a large table.
    pub fn fixOf(v: *const Violations, row: u32) ?Measurement {
        for (v.fix_row.items, v.fix_value.items) |r, f| if (r == row) return f;
        return null;
    }

    /// Attaches (or replaces) row `row`'s fix hint. Asserts the row exists
    /// and the hint is finite.
    pub fn setFix(v: *Violations, gpa: Allocator, row: u32, fix: Measurement) Allocator.Error!void {
        assert(row < v.len() and fix.isFinite());
        for (v.fix_row.items, v.fix_value.items) |r, *f| if (r == row) {
            f.* = fix;
            return;
        };
        try v.fix_row.ensureUnusedCapacity(gpa, 1);
        try v.fix_value.append(gpa, fix);
        v.fix_row.appendAssumeCapacity(row);
    }

    /// Row `row`'s attributed terminal, or null for most rows.
    /// ponytail: a linear scan, as `fixOf`.
    pub fn loadOf(v: *const Violations, row: u32) ?Load {
        for (v.load_row.items, v.load.items) |r, l| if (r == row) return l;
        return null;
    }

    /// Attaches (or replaces) row `row`'s attributed terminal. Asserts the
    /// row exists.
    pub fn setLoad(v: *Violations, gpa: Allocator, row: u32, load: Load) Allocator.Error!void {
        assert(row < v.len());
        for (v.load_row.items, v.load.items) |r, *l| if (r == row) {
            l.* = load;
            return;
        };
        try v.load_row.ensureUnusedCapacity(gpa, 1);
        try v.load.append(gpa, load);
        v.load_row.appendAssumeCapacity(row);
    }

    /// Row `row`'s two shorted labels, or null for most rows.
    /// `O(log labels)`.
    pub fn labelsOf(v: *const Violations, row: u32) ?[2]StrId {
        const k = std.sort.binarySearch(u32, v.label_row.items, row, orderU32) orelse return null;
        return v.labels.items[k];
    }

    /// Attaches (or replaces) row `row`'s two shorted labels. Asserts the
    /// row exists and the labels differ. `O(log labels)` for a row past
    /// every labelled one (the row just pushed), a shift otherwise.
    pub fn setLabels(v: *Violations, gpa: Allocator, row: u32, names: [2]StrId) Allocator.Error!void {
        assert(row < v.len());
        assert(names[0] != names[1]);
        const at = std.sort.lowerBound(u32, v.label_row.items, row, orderU32);
        if (at < v.label_row.items.len and v.label_row.items[at] == row) {
            v.labels.items[at] = names;
            return;
        }
        try v.label_row.ensureUnusedCapacity(gpa, 1);
        try v.labels.ensureUnusedCapacity(gpa, 1);
        try v.label_place.ensureUnusedCapacity(gpa, 1);
        v.label_row.insertAssumeCapacity(at, row);
        v.labels.insertAssumeCapacity(at, names);
        v.label_place.insertAssumeCapacity(at, .none);
        assert(v.label_row.items.len == v.labels.items.len);
        assert(v.label_place.items.len == v.labels.items.len);
    }

    /// Row `row`'s place among its short's rows; `.none` for a row with no
    /// labels or none set. `O(log labels)`.
    pub fn placeOf(v: *const Violations, row: u32) Place {
        const k = std.sort.binarySearch(u32, v.label_row.items, row, orderU32) orelse return .none;
        return v.label_place.items[k];
    }

    /// Sets labelled row `row`'s place. Asserts the row has labels (a place
    /// is within a short) and a step's route is one of the routes.
    pub fn setPlace(v: *Violations, row: u32, place: Place) void {
        const k = std.sort.binarySearch(u32, v.label_row.items, row, orderU32).?;
        switch (place) {
            .step => |s| assert(s.route >= 1 and s.route <= s.routes),
            .none, .cut => {},
        }
        v.label_place.items[k] = place;
    }

    /// Row `row`'s marker, or null for a row that records only its point.
    /// `O(log markers)`.
    pub fn markerOf(v: *const Violations, row: u32) ?Marker {
        assert(row < v.len());
        const k = markerIndex(v, row) orelse return null;
        return v.markerAt(k);
    }

    /// Attaches row `row`'s marker; the points are copied. Asserts the row
    /// exists, is past every row already marked (a kind marks the row it
    /// just pushed), and the points fit the shape (a box's low corner not
    /// above its high one). On error the table is unchanged.
    pub fn setMarker(v: *Violations, gpa: Allocator, row: u32, marker: Marker) Allocator.Error!void {
        assert(row < v.len());
        if (v.marker_row.items.len > 0) assert(v.marker_row.items[v.marker_row.items.len - 1] < row);
        assert(marker.shape.fits(marker.points.len));
        if (marker.shape == .box) assert(marker.points[0].x <= marker.points[1].x);
        if (marker.shape == .box) assert(marker.points[0].y <= marker.points[1].y);
        assert(v.marker_points.items.len + marker.points.len <= std.math.maxInt(u32));
        try v.marker_row.ensureUnusedCapacity(gpa, 1);
        try v.marker_shape.ensureUnusedCapacity(gpa, 1);
        try v.marker_start.ensureUnusedCapacity(gpa, 1);
        try v.marker_points.ensureUnusedCapacity(gpa, marker.points.len);
        v.marker_row.appendAssumeCapacity(row);
        v.marker_shape.appendAssumeCapacity(marker.shape);
        v.marker_start.appendAssumeCapacity(@intCast(v.marker_points.items.len));
        v.marker_points.appendSliceAssumeCapacity(marker.points);
    }

    /// Appends row `row` of `other`, its fix hint, attribution, labels and
    /// marker included.
    pub fn pushRow(v: *Violations, gpa: Allocator, other: *const Violations, row: u32) Allocator.Error!void {
        try v.push(gpa, other.get(row));
        if (other.fixOf(row)) |fix| try v.setFix(gpa, v.len() - 1, fix);
        if (other.loadOf(row)) |load| try v.setLoad(gpa, v.len() - 1, load);
        if (other.labelsOf(row)) |names| {
            try v.setLabels(gpa, v.len() - 1, names);
            v.setPlace(v.len() - 1, other.placeOf(row));
        }
        if (other.markerOf(row)) |marker| try v.setMarker(gpa, v.len() - 1, marker);
    }

    /// Appends `other`'s rows after this table's, in their order. The result
    /// is not canonical even when both inputs were. On error the table is
    /// unchanged.
    pub fn extend(v: *Violations, gpa: Allocator, other: *const Violations) Allocator.Error!void {
        const base = v.len();
        assert(@as(u64, base) + other.len() <= std.math.maxInt(u32));
        try v.ensureUnusedCapacity(gpa, other.len());
        try v.fix_row.ensureUnusedCapacity(gpa, other.fix_row.items.len);
        try v.fix_value.ensureUnusedCapacity(gpa, other.fix_value.items.len);
        try v.load_row.ensureUnusedCapacity(gpa, other.load_row.items.len);
        try v.load.ensureUnusedCapacity(gpa, other.load.items.len);
        try v.label_row.ensureUnusedCapacity(gpa, other.label_row.items.len);
        try v.labels.ensureUnusedCapacity(gpa, other.labels.items.len);
        try v.label_place.ensureUnusedCapacity(gpa, other.label_place.items.len);
        try v.marker_row.ensureUnusedCapacity(gpa, other.marker_row.items.len);
        try v.marker_shape.ensureUnusedCapacity(gpa, other.marker_shape.items.len);
        try v.marker_start.ensureUnusedCapacity(gpa, other.marker_start.items.len);
        try v.marker_points.ensureUnusedCapacity(gpa, other.marker_points.items.len);
        const point_base: u32 = @intCast(v.marker_points.items.len);
        assert(@as(u64, point_base) + other.marker_points.items.len <= std.math.maxInt(u32));
        inline for (row_columns) |name| @field(v, name).appendSliceAssumeCapacity(@field(other, name).items);
        // Every row of `other` lands past every row here: the order holds.
        for (other.marker_row.items) |r| v.marker_row.appendAssumeCapacity(base + r);
        v.marker_shape.appendSliceAssumeCapacity(other.marker_shape.items);
        for (other.marker_start.items) |s| v.marker_start.appendAssumeCapacity(point_base + s);
        v.marker_points.appendSliceAssumeCapacity(other.marker_points.items);
        for (other.fix_row.items) |r| v.fix_row.appendAssumeCapacity(base + r);
        v.fix_value.appendSliceAssumeCapacity(other.fix_value.items);
        for (other.load_row.items) |r| v.load_row.appendAssumeCapacity(base + r);
        v.load.appendSliceAssumeCapacity(other.load.items);
        for (other.label_row.items) |r| v.label_row.appendAssumeCapacity(base + r);
        v.labels.appendSliceAssumeCapacity(other.labels.items);
        v.label_place.appendSliceAssumeCapacity(other.label_place.items);
    }

    /// Drops every row from `new_len` on, with their fix hints,
    /// attributions and labels.
    pub fn truncate(v: *Violations, new_len: u32) void {
        assert(new_len <= v.len());
        inline for (row_columns) |name| @field(v, name).shrinkRetainingCapacity(new_len);
        var kept: usize = 0;
        for (v.fix_row.items, v.fix_value.items) |r, f| {
            if (r >= new_len) continue;
            v.fix_row.items[kept] = r;
            v.fix_value.items[kept] = f;
            kept += 1;
        }
        v.fix_row.shrinkRetainingCapacity(kept);
        v.fix_value.shrinkRetainingCapacity(kept);
        var loads: usize = 0;
        for (v.load_row.items, v.load.items) |r, l| {
            if (r >= new_len) continue;
            v.load_row.items[loads] = r;
            v.load.items[loads] = l;
            loads += 1;
        }
        v.load_row.shrinkRetainingCapacity(loads);
        v.load.shrinkRetainingCapacity(loads);
        var pairs: usize = 0;
        for (v.label_row.items, v.labels.items, v.label_place.items) |r, l, p| {
            if (r >= new_len) continue;
            v.label_row.items[pairs] = r;
            v.labels.items[pairs] = l;
            v.label_place.items[pairs] = p;
            pairs += 1;
        }
        v.label_row.shrinkRetainingCapacity(pairs);
        v.labels.shrinkRetainingCapacity(pairs);
        v.label_place.shrinkRetainingCapacity(pairs);
        // Markers ascend by row: the dropped ones are a suffix.
        const marks = std.sort.lowerBound(u32, v.marker_row.items, new_len, orderU32);
        if (marks < v.marker_row.items.len) v.marker_points.shrinkRetainingCapacity(v.marker_start.items[marks]);
        v.marker_row.shrinkRetainingCapacity(marks);
        v.marker_shape.shrinkRetainingCapacity(marks);
        v.marker_start.shrinkRetainingCapacity(marks);
        if (marks > 0) assert(v.marker_row.items[marks - 1] < new_len);
    }

    /// Establishes the canonical order: rule id, then a placed row's short
    /// (its labels' ids), route and step (`Place`; unplaced rows first),
    /// layer, `at.y`, `at.x`, `shape_a`, `shape_b` (no shape first, as
    /// Rust's `None`), then every remaining field. The key is total, so the order depends only on the
    /// set of rows, not on input order or thread count. Rule ids compare as
    /// interned ids, so the order also depends on the string table. Rows
    /// equal on every field but their marker order by the marker (none
    /// first, then shape, point count and points).
    /// `O(n log n)`; rebuilds every column through `gpa` scratch.
    pub fn sortCanonical(v: *Violations, gpa: Allocator) Allocator.Error!void {
        const n = v.len();
        const perm = try gpa.alloc(u32, n);
        defer gpa.free(perm);
        for (perm, 0..) |*p, i| p.* = @intCast(i);
        const pairs = try gpa.alloc(LabelPair, v.label_row.items.len);
        defer gpa.free(pairs);
        // Row to marker, dense, only when some row has one.
        const marker_of = try gpa.alloc(u32, if (v.marker_row.items.len > 0) n else 0);
        defer gpa.free(marker_of);
        @memset(marker_of, no_marker);
        for (v.marker_row.items, 0..) |r, k| marker_of[r] = @intCast(k);
        // Row to its label pair, dense, only when some row has a place.
        const placed = for (v.label_place.items) |p| {
            if (p != .none) break true;
        } else false;
        const label_of = try gpa.alloc(u32, if (placed) n else 0);
        defer gpa.free(label_of);
        @memset(label_of, no_marker);
        if (placed) for (v.label_row.items, 0..) |r, k| {
            label_of[r] = @intCast(k);
        };
        std.mem.sortUnstable(u32, perm, SortCtx{ .v = v, .marker_of = marker_of, .label_of = label_of }, SortCtx.less);
        inline for (row_columns) |name| try permute(gpa, perm, &@field(v, name));
        // A hint follows its row: new row of old row r is inverse[r].
        const inverse = try gpa.alloc(u32, n);
        defer gpa.free(inverse);
        for (perm, 0..) |old, new| inverse[old] = @intCast(new);
        for (v.fix_row.items) |*r| r.* = inverse[r.*];
        for (v.load_row.items) |*r| r.* = inverse[r.*];
        for (pairs, v.label_row.items, v.labels.items, v.label_place.items) |*p, r, l, place| p.* = .{ .row = inverse[r], .names = l, .place = place };
        std.mem.sortUnstable(LabelPair, pairs, {}, LabelPair.before);
        for (pairs, v.label_row.items, v.labels.items, v.label_place.items) |p, *r, *l, *place| {
            r.* = p.row;
            l.* = p.names;
            place.* = p.place;
        }
        if (marker_of.len > 0) try v.permuteMarkers(gpa, perm, marker_of);
    }

    // ---- private ----

    const row_columns = .{ "rule", "layer", "severity", "at", "kind", "measured", "limit", "shape_a", "shape_b" };
    const marker_columns = .{ "marker_row", "marker_shape", "marker_start", "marker_points" };

    fn ensureUnusedCapacity(v: *Violations, gpa: Allocator, n: usize) Allocator.Error!void {
        inline for (row_columns) |name| try @field(v, name).ensureUnusedCapacity(gpa, n);
    }

    /// A label pair with its row, sorted by the (distinct) rows.
    const LabelPair = struct {
        row: u32,
        names: [2]StrId,
        place: Place,

        fn before(_: void, a: LabelPair, b: LabelPair) bool {
            return a.row < b.row;
        }
    };

    /// `marker_of`'s entry for a row with no marker.
    const no_marker = std.math.maxInt(u32);

    /// The sort's context: the table, each row's marker (`no_marker` for
    /// none; empty when no row has one), and each row's label pair
    /// (`no_marker` for none; empty when no row has a place).
    const SortCtx = struct {
        v: *const Violations,
        marker_of: []const u32,
        label_of: []const u32,

        /// Strict weak order on rows by the rule, the place, the rest of the
        /// canonical key, then the marker, then the row index, so equal rows
        /// keep arrival order and the unstable sort is stable.
        fn less(ctx: SortCtx, a: u32, b: u32) bool {
            const ka = rowKey(ctx.v, a);
            const kb = rowKey(ctx.v, b);
            if (ka[0] != kb[0]) return ka[0] < kb[0];
            const pa = ctx.placeKey(a);
            const pb = ctx.placeKey(b);
            inline for (pa, pb) |x, y| if (x != y) return x < y;
            inline for (ka[1..], kb[1..]) |x, y| if (x != y) return x < y;
            if (ctx.marker_of.len > 0) switch (ctx.markerOrder(ctx.marker_of[a], ctx.marker_of[b])) {
                .lt => return true,
                .gt => return false,
                .eq => {},
            };
            return a < b;
        }

        /// A placed row's short, route and step (or cut place); zeros for a
        /// row with none, which so keeps its order among the rest.
        fn placeKey(ctx: SortCtx, row: u32) [5]i128 {
            if (ctx.label_of.len == 0 or ctx.label_of[row] == no_marker) return @splat(0);
            const k = ctx.label_of[row];
            const names = ctx.v.labels.items[k];
            const step = ctx.v.measured.items[row];
            return switch (ctx.v.label_place.items[k]) {
                .none => @splat(0),
                .step => |s| .{ 1, @backingInt(names[0]), @backingInt(names[1]), s.route, step },
                .cut => .{ 1, @backingInt(names[0]), @backingInt(names[1]), 0, step },
            };
        }

        fn markerOrder(ctx: SortCtx, ma: u32, mb: u32) std.math.Order {
            if (ma == mb) return .eq;
            if (ma == no_marker) return .lt;
            if (mb == no_marker) return .gt;
            const a = ctx.v.markerAt(ma);
            const b = ctx.v.markerAt(mb);
            if (a.shape != b.shape) return std.math.order(@backingInt(a.shape), @backingInt(b.shape));
            if (a.points.len != b.points.len) return std.math.order(a.points.len, b.points.len);
            for (a.points, b.points) |p, q| {
                if (p.x != q.x) return std.math.order(p.x, q.x);
                if (p.y != q.y) return std.math.order(p.y, q.y);
            }
            return .eq;
        }
    };

    /// Marker `k` of the side table.
    fn markerAt(v: *const Violations, k: usize) Marker {
        assert(k < v.marker_row.items.len);
        const start = v.marker_start.items[k];
        const end = if (k + 1 < v.marker_start.items.len) v.marker_start.items[k + 1] else v.marker_points.items.len;
        assert(start < end);
        return .{ .shape = v.marker_shape.items[k], .points = v.marker_points.items[start..end] };
    }

    fn markerIndex(v: *const Violations, row: u32) ?usize {
        return std.sort.binarySearch(u32, v.marker_row.items, row, orderU32);
    }

    /// Rebuilds the marker table in the sorted row order: new row `i` was
    /// old row `perm[i]`, whose marker is `marker_of[perm[i]]`.
    fn permuteMarkers(v: *Violations, gpa: Allocator, perm: []const u32, marker_of: []const u32) Allocator.Error!void {
        assert(perm.len == marker_of.len);
        var next: Violations = .{};
        defer next.deinit(gpa);
        try next.marker_row.ensureTotalCapacityPrecise(gpa, v.marker_row.items.len);
        try next.marker_shape.ensureTotalCapacityPrecise(gpa, v.marker_shape.items.len);
        try next.marker_start.ensureTotalCapacityPrecise(gpa, v.marker_start.items.len);
        try next.marker_points.ensureTotalCapacityPrecise(gpa, v.marker_points.items.len);
        for (perm, 0..) |old, new| {
            const k = marker_of[old];
            if (k == no_marker) continue;
            const m = v.markerAt(k);
            next.marker_row.appendAssumeCapacity(@intCast(new));
            next.marker_shape.appendAssumeCapacity(m.shape);
            next.marker_start.appendAssumeCapacity(@intCast(next.marker_points.items.len));
            next.marker_points.appendSliceAssumeCapacity(m.points);
        }
        assert(next.marker_row.items.len == v.marker_row.items.len);
        assert(next.marker_points.items.len == v.marker_points.items.len);
        inline for (marker_columns) |name| std.mem.swap(@TypeOf(@field(v, name)), &@field(v, name), &@field(next, name));
    }

    fn rowKey(v: *const Violations, row: u32) [11]i128 {
        const kind = v.kind.items[row];
        return .{
            @backingInt(v.rule.items[row]),
            @backingInt(v.layer.items[row]),
            v.at.items[row].y,
            v.at.items[row].x,
            @backingInt(v.shape_a.items[row]),
            shapeKey(v.shape_b.items[row]),
            @backingInt(v.severity.items[row]),
            @backingInt(kind),
            valueKey(kind, v.measured.items[row]),
            @backingInt(kind),
            valueKey(kind, v.limit.items[row]),
        };
    }
};

/// What a rule did, whether or not it found anything: "clean" means it ran,
/// examined at least one item, and found nothing.
pub const RuleRun = struct {
    /// The deck's id for the rule, or the LVS report id, interned.
    rule: StrId,
    /// Anything but `.ran` fails the run, but `skipped: not_selected`.
    outcome: Outcome,
    /// Items examined: polygons, figures, pairs, edges, windows...; zero with
    /// `.ran` means there was nothing to measure, not "did not run".
    examined: u64,
    /// Rows this rule added, saturating at `maxInt(u32)`.
    violations: u32,
};

/// Whether a rule executed; anything but `.ran` fails the run, but
/// `skipped: not_selected`.
pub const Outcome = union(enum) {
    /// Executed to completion.
    ran,
    /// A required input was absent; never collapsed into a clean result.
    skipped: SkipReason,
    /// The input was outside what the tool represents exactly: fail closed.
    refused,
};

/// How one rule row ended, and how many of its items it examined: a
/// `RuleRun` before its violation count is known.
pub const Verdict = struct { outcome: Outcome, examined: u64 };

/// The verdict of input a rule cannot represent exactly.
pub const refused: Verdict = .{ .outcome = .refused, .examined = 0 };

/// Why a rule did not run; each but `not_selected` fails the run.
pub const SkipReason = enum(u8) {
    /// The rule needs design intent and none was supplied.
    no_design_intent,
    /// The deck carries no limits for this check.
    not_in_deck,
    /// A layer the rule needs holds no geometry.
    empty_layer,
    /// The deck is staged and an earlier stage found an error.
    earlier_stage,
    /// The run was asked for other rules (`gpurify --rule`, `--skip-rule`).
    /// The one reason that does not fail the run: the rule was never asked
    /// for, and it never counts as clean.
    not_selected,
};

/// The interned id of rule `name`, or `maxInt(u32)` when its engine missed
/// interning it: `StrTable.resolve` then asserts rather than misattributing.
pub fn ruleId(strings: *const StrTable, name: []const u8) StrId {
    return strings.get(name) orelse @fromBackingInt(std.math.maxInt(u32));
}

/// Closes one rule row: appends its `RuleRun`, the violation count being
/// `out.len() - violations_before` (saturating). Asserts a rule that
/// reported a finding examined at least one item.
pub fn recordRun(gpa: Allocator, runs: *std.ArrayList(RuleRun), out: *const Violations, violations_before: u32, rule: StrId, outcome: Outcome, examined: u64) Allocator.Error!void {
    assert(violations_before <= out.len());
    const pushed = out.len() - violations_before;
    assert(pushed == 0 or examined > 0);
    try runs.append(gpa, .{ .rule = rule, .outcome = outcome, .examined = examined, .violations = pushed });
}

// ---- private ----

fn orderU32(key: u32, item: u32) std.math.Order {
    return std.math.order(key, item);
}

/// No shape before every shape, as Rust's `Option::None < Some`.
fn shapeKey(p: PolyId) i128 {
    return if (p == no_shape) -1 else @backingInt(p);
}

/// A total order over a payload: the exact value, or an `f64`'s bits mapped
/// to IEEE-754 total order.
fn valueKey(kind: Kind, raw: i128) i128 {
    if (!kind.isFloat()) return raw;
    const bits: u64 = @intCast(raw);
    const smear = 0 -% (bits >> 63);
    return bits ^ (smear | (1 << 63));
}

/// `column[i] = old[perm[i]]`.
fn permute(gpa: Allocator, perm: []const u32, column: anytype) Allocator.Error!void {
    const T = @TypeOf(column.items[0]);
    const next = try gpa.alloc(T, perm.len);
    for (next, perm) |*slot, old| slot.* = column.items[old];
    @memcpy(column.items, next);
    gpa.free(next);
}

// ---- tests ----

test "a ratio, a voltage and a current round-trip their bits" {
    // Oracle: law. A measurement built from a value reads back that value
    // bit for bit, negative zero and subnormals included.
    for ([_]f64{ -0.0, 0.0, 5e-324, -3.5, 1e300 }) |x| {
        try std.testing.expectEqual(@as(u64, @bitCast(x)), @as(u64, @bitCast(Measurement.ratio(x).float())));
        try std.testing.expectEqual(@as(u64, @bitCast(x)), @as(u64, @bitCast(Measurement.voltage(.{ .raw = x }).float())));
    }
}

test "a ratio prints Rust's Display, not Zig's {d}" {
    // Oracle: rustc 1.95 `format!("{}", x)`, the vectors in geom/float.zig:
    // NaN is `NaN` (Zig `{d}`: `nan`), and the exact tie 0x42e34af288390144
    // rounds up to `169700940171274.13` (Zig `{d}`: `...274.12`).
    const cases = [_]struct { f64, []const u8 }{
        .{ std.math.nan(f64), "NaN" },
        .{ @bitCast(@as(u64, 0x42e34af288390144)), "169700940171274.13" },
        .{ 2100, "2100" },
    };
    var buf: [64]u8 = undefined;
    for (cases) |c| {
        var w: std.Io.Writer = .fixed(&buf);
        try w.print("{f}", .{Measurement.ratio(c[0])});
        try std.testing.expectEqualStrings(c[1], w.buffered());
    }
}

test "a marker follows its row through sort, extend, pushRow and truncate" {
    // Oracle: law, construct-from-answer. Each marked row's marker starts at
    // the row's own `at`, so whatever reorders or copies the rows, a marker
    // read back must start where its row points; unmarked rows stay
    // unmarked, and the marked count is conserved.
    const gpa = std.testing.allocator;
    var v: Violations = .{};
    defer v.deinit(gpa);
    const ys = [_]Dbu{ 30, 10, 20, 0 };
    for (ys, 0..) |y, i| {
        try v.push(gpa, testRow(y));
        if (i % 2 == 0) try v.setMarker(gpa, @intCast(i), .{ .shape = .edge, .points = &.{ .{ .x = 5, .y = y }, .{ .x = 9, .y = y } } });
    }
    try expectMarkersAtRows(&v, 2);
    try v.sortCanonical(gpa);
    // Canonical order is by `at.y`: 0, 10, 20, 30; 30 and 20 were marked.
    for (v.at.items, [_]Dbu{ 0, 10, 20, 30 }) |p, y| try std.testing.expectEqual(y, p.y);
    try std.testing.expectEqual(null, v.markerOf(0));
    try std.testing.expect(v.markerOf(2) != null);
    try expectMarkersAtRows(&v, 2);
    var w: Violations = .{};
    defer w.deinit(gpa);
    try w.push(gpa, testRow(99));
    try w.extend(gpa, &v);
    try expectMarkersAtRows(&w, 2);
    try w.pushRow(gpa, &v, 3);
    try expectMarkersAtRows(&w, 3);
    try std.testing.expectEqual(@as(Dbu, 30), w.markerOf(5).?.points[0].y);
    w.truncate(4);
    try expectMarkersAtRows(&w, 1);
    try std.testing.expectEqual(2, w.marker_points.items.len);
}

test "rows that differ only in their marker sort the same from any arrival order" {
    // Oracle: law (determinism). Two rows equal in every column but their
    // markers, pushed in both orders, sort to the same marker sequence: the
    // unmarked row first, then the lower box.
    const gpa = std.testing.allocator;
    var orders: [2][3]Dbu = undefined;
    for ([2]bool{ false, true }, 0..) |flip, o| {
        var v: Violations = .{};
        defer v.deinit(gpa);
        const lows = if (flip) [3]?Dbu{ 7, null, 3 } else [3]?Dbu{ 3, 7, null };
        for (lows, 0..) |low, i| {
            try v.push(gpa, testRow(1));
            if (low) |l| try v.setMarker(gpa, @intCast(i), .{ .shape = .box, .points = &.{ .{ .x = l, .y = 1 }, .{ .x = 9, .y = 9 } } });
        }
        try v.sortCanonical(gpa);
        for (0..3) |row| orders[o][row] = if (v.markerOf(@intCast(row))) |m| m.points[0].x else -1;
    }
    try std.testing.expectEqual([3]Dbu{ -1, 3, 7 }, orders[0]);
    try std.testing.expectEqual(orders[0], orders[1]);
}

test "sorting a marked table leaks nothing when an allocation fails" {
    // Oracle: std.testing.checkAllAllocationFailures, every allocation of
    // push, setMarker and sortCanonical failed in turn.
    try std.testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn run(gpa: Allocator) !void {
            var v: Violations = .{};
            defer v.deinit(gpa);
            for ([_]Dbu{ 3, 1, 2 }, 0..) |y, i| {
                try v.push(gpa, testRow(y));
                try v.setMarker(gpa, @intCast(i), .{ .shape = .edge, .points = &.{ .{ .x = 0, .y = y }, .{ .x = 1, .y = y } } });
            }
            try v.sortCanonical(gpa);
        }
    }.run, .{});
}

/// A one-shape error row at `(5, y)`.
fn testRow(y: Dbu) Violation {
    return .{ .rule = @fromBackingInt(0), .layer = @fromBackingInt(0), .severity = .@"error", .at = .{ .x = 5, .y = y }, .measured = .length(1), .limit = .length(2), .shape_a = @fromBackingInt(0), .shape_b = no_shape };
}

/// Exactly `count` rows are marked, each marker starting at its row's `at`.
fn expectMarkersAtRows(v: *const Violations, count: usize) !void {
    var marked: usize = 0;
    for (0..v.len()) |row| if (v.markerOf(@intCast(row))) |m| {
        marked += 1;
        try std.testing.expectEqual(v.at.items[row], m.points[0]);
    };
    try std.testing.expectEqual(count, marked);
}
