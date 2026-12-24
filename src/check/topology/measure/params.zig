//! The parameters a `measure path`, `folds`, `plate`, `emitters` or `spiral` row
//! adds to a device, appended to its row of the device table, and the
//! rules the device builder asks of a measuring row. In: the measurer, the
//! device's kind, marker, bound terminal shapes, emitter shapes and its
//! row's corner value. Out: `DeviceTable` parameter rows, after the
//! marker's `area` and `perim`.
//!
//! - A resistor (`path`): `w`, `l` from its centre path; (`folds`): `w`,
//!   an end run `l`, the folds `b` and the gap `ps` (resistor.zig).
//! - A capacitor (`plate`): `w` and `l` the sides of a rectangular plate,
//!   shorter first (the capacitance `ca w l + cp 2 (w + l)` reads both the
//!   same way); none for a plate that is no rectangle, whose `area` and
//!   `perim` stand.
//! - A bipolar (`emitters`): `ne`, `ae`, `pe`, `ab`, `pb`, `ac`, `pc`
//!   (bjt.zig).
//! - An inductor (`spiral`): its sides, quarter turns, `dout`, `din`, `w`
//!   and `s` (spiral.zig); none for a spiral the module refuses.
//! - A finned mos (`fins`): `nfin`; `w` its fins times the row's
//!   `fin_pitch`; under `fin_width` and `measure edges`, `asej`, `adej`,
//!   `psej`, `pdej` (finfet.zig).
//!
//! Contents:
//! - `pub const Input = struct`
//! - `pub fn ownGeometry(kind: DeviceKind) DeviceGeometry`, `pub fn cornerMilli(value: DeviceValue) u32`,
//!   `pub fn emittersOf(pairs: []const [2]u32, marker: PolyId) []const [2]u32`, `pub fn lessPair(_: void, a: [2]u32, b: [2]u32) bool`,
//!   `pub fn readsRegions(how: DeviceGeometry, measured: bool, role: TerminalRole) bool`
//! - `pub fn measuredInto(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, m: *Measurer, in: Input, out: *DeviceTable) Allocator.Error!void`
//! - `pub fn finnedInto(gpa: Allocator, out: *DeviceTable, fins: u32, geometry: Mos, value: DeviceValue) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const deck = @import("ingest").deck;
const DeviceKind = deck.DeviceKind;
const DeviceGeometry = deck.DeviceGeometry;
const DeviceValue = deck.DeviceValue;
const Holes = @import("../../rects.zig").Holes;
const device = @import("../device.zig");
const DeviceTable = device.DeviceTable;
const DeviceParam = device.DeviceParam;
const DeviceMeasure = device.DeviceMeasure;
const TerminalRole = device.TerminalRole;
const Measurer = @import("root.zig").Measurer;
const Mos = @import("root.zig").Mos;
const finfet = @import("finfet.zig");
const region = @import("region.zig");
const resistor = @import("resistor.zig");
const bjt = @import("bjt.zig");
const spiral = @import("spiral.zig");
const lengthOver = @import("root.zig").lengthOver;

/// One device as bound.
pub const Input = struct {
    how: DeviceGeometry,
    kind: DeviceKind,
    marker: PolyId,
    /// Each terminal position's shape, `region.none` where it bound none.
    shapes: []const PolyId,
    /// `(marker, emitter shape)` rows under the marker; a bipolar's only.
    emitters: []const [2]u32,
    /// Thousandths of a square a resistor's bend counts.
    corner_milli: u32,
    /// The marker's area, holes out.
    area: DbuArea,
};

/// Appends `in`'s measures (module doc) to the device row being built in
/// `out`. Asserts the kind measures by `path`, `folds`, `plate`,
/// `emitters` or `spiral`.
pub fn measuredInto(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, m: *Measurer, in: Input, out: *DeviceTable) Allocator.Error!void {
    assert(in.area >= 0);
    switch (in.kind) {
        .resistor => {
            // The two ends, then a PDK resistor's body, which the path ignores.
            assert(in.shapes.len == 2 or in.shapes.len == 3);
            if (in.shapes[0] == region.none or in.shapes[1] == region.none) return;
            if (in.how == .folds) {
                const f = try resistor.folded(m, gpa, store, holes, in.marker, .{ in.shapes[0], in.shapes[1] }) orelse return;
                try push(gpa, out, .width, f.width);
                try push(gpa, out, .length, f.length);
                try push(gpa, out, .bends, .{ .count = f.bends });
                return push(gpa, out, .fold_gap, .{ .length = f.gap });
            }
            const p = try resistor.path(m, gpa, store, holes, in.marker, .{ in.shapes[0], in.shapes[1] }, in.corner_milli);
            if (p.width) |v| try push(gpa, out, .width, v);
            if (p.length) |v| try push(gpa, out, .length, v);
        },
        .capacitor => {
            // A rectangle is a polygon without holes as large as its box.
            const b = store.polyBbox(in.marker);
            const ex = b.xhi - b.xlo;
            const ey = b.yhi - b.ylo;
            if (holes.holesOf(in.marker).len != 0 or @as(DbuArea, ex) * ey != in.area) return;
            try push(gpa, out, .width, .{ .length = @min(ex, ey) });
            try push(gpa, out, .length, .{ .length = @max(ex, ey) });
        },
        .bjt => {
            assert(in.shapes.len >= 3);
            if (in.emitters.len == 0) return;
            const base = if (in.shapes[0] == region.none) null else in.shapes[0];
            const collector = if (in.shapes[2] == region.none) null else in.shapes[2];
            const q = try bjt.bjt(m, gpa, store, holes, in.emitters, base, collector);
            if (q.emitters) |n| try push(gpa, out, .emitters, .{ .count = n });
            const names = [3][2]DeviceParam{ .{ .emitter_area, .emitter_perimeter }, .{ .base_area, .base_perimeter }, .{ .collector_area, .collector_perimeter } };
            for (names, [3]?[2]DeviceMeasure{ q.emitter, q.base, q.collector }) |pair, value| {
                const v = value orelse continue;
                try push(gpa, out, pair[0], v[0]);
                try push(gpa, out, pair[1], v[1]);
            }
        },
        .inductor => {
            if (holes.holesOf(in.marker).len != 0) return;
            if (!try m.loadMarker(gpa, store, holes, in.marker)) return;
            if (m.gate.len() != 1 or m.gate.get(0).ringCount() != 1) return;
            const c = try spiral.coil(gpa, &m.crossings, m.gate.get(0).ring(0)) orelse return;
            try push(gpa, out, .sides, .{ .count = @backingInt(c.sides) });
            try push(gpa, out, .quarter_turns, .{ .count = c.quarter_turns });
            const lengths = [4]struct { DeviceParam, ?spiral.Ratio }{ .{ .outer_diameter, c.outer }, .{ .inner_diameter, c.inner }, .{ .trace_width, c.width }, .{ .spacing, c.spacing } };
            for (lengths) |l| if (l[1]) |r| try push(gpa, out, l[0], lengthOver(r.num, r.den));
        },
        .mos, .diode, .cell => unreachable,
    }
}

/// Appends a finned mos's fin measures (module doc) to the device row
/// being built in `out`; `geometry` is empty unless it measures by edges.
pub fn finnedInto(gpa: Allocator, out: *DeviceTable, fins: u32, geometry: Mos, value: DeviceValue) Allocator.Error!void {
    try push(gpa, out, .fins, .{ .count = fins });
    if (value.fin_pitch) |pitch| {
        assert(pitch > 0);
        try push(gpa, out, .width, .{ .length = std.math.mul(Dbu, fins, pitch) catch return });
    }
    const t = value.fin_width orelse return;
    const faces = geometry.faces orelse return;
    const names = [2][2]DeviceParam{ .{ .source_junction_area, .source_junction_perimeter }, .{ .drain_junction_area, .drain_junction_perimeter } };
    for (names, faces) |pair, face| {
        const j = finfet.junction(face, fins, t) orelse continue;
        try push(gpa, out, pair[0], j[0]);
        try push(gpa, out, pair[1], j[1]);
    }
}

/// The one way a kind measures under `measure` (the deck parser's rule).
pub fn ownGeometry(kind: DeviceKind) DeviceGeometry {
    return switch (kind) {
        .mos => .edges,
        .resistor => .path,
        .capacitor => .plate,
        .bjt => .emitters,
        .inductor => .spiral,
        .diode, .cell => .box,
    };
}

/// A row's `corner` in thousandths of a square, Hall's by default.
pub fn cornerMilli(value: DeviceValue) u32 {
    const c = value.corner_squares orelse return resistor.default_corner_milli;
    assert(c > 0 and c <= 1);
    return @max(1, @as(u32, @intFromFloat(@round(c * 1000))));
}

/// The `(marker, emitter shape)` rows of `pairs` (sorted) under `marker`.
pub fn emittersOf(pairs: []const [2]u32, marker: PolyId) []const [2]u32 {
    const key = @backingInt(marker);
    const Order = struct {
        fn order(want: u32, item: [2]u32) std.math.Order {
            return std.math.order(want, item[0]);
        }
    };
    const from = std.sort.lowerBound([2]u32, pairs, key, Order.order);
    const to = std.sort.upperBound([2]u32, pairs, key, Order.order);
    assert(from <= to);
    return pairs[from..to];
}

/// Whether a row measuring `how` reads a terminal layer as regions: a
/// mos's diffusions (`measured`), a resistor's ends, a bipolar's three
/// terminals (`role` the layer's first position's).
pub fn readsRegions(how: DeviceGeometry, measured: bool, role: TerminalRole) bool {
    return switch (how) {
        .edges => measured,
        .path, .folds => true,
        .emitters => role != .pin,
        .box, .plate, .spiral => false,
    };
}

/// Orders `(marker, emitter shape)` rows by marker, then shape.
pub fn lessPair(_: void, a: [2]u32, b: [2]u32) bool {
    return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
}

// ---- private ----

fn push(gpa: Allocator, out: *DeviceTable, name: DeviceParam, value: DeviceMeasure) Allocator.Error!void {
    try out.param_name.append(gpa, name);
    try out.param_measure.append(gpa, value);
}
