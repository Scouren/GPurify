//! Device property programs (L11) run over the recognised devices: per
//! recogniser row with a program, its devices in batches of `lanes`, the
//! loads measured (geometry.zig), then the row's compiled instructions
//! once per batch (eval.zig `evaluate`, the measure language's batch
//! evaluator, which `measure` rules run too). A property replaces the
//! device's fixed measure of its SPICE name in place, or is dropped with
//! it where the device lacks a load it reads; any other is a named
//! measure (`DeviceTable.named`).
//! A value is stored exactly where the recogniser's own would be: a
//! division's numerator and denominator kept as a share or ratio, a whole
//! value as a length, area or count.
//!
//! Contents:
//! - `pub const Bound` (geometry.zig), `pub const Named = struct`, `pub const NamedTable = struct`, `deinit`,
//!   `clearRetainingCapacity`, `of(t: *const NamedTable, device: DeviceId) Named`
//! - `pub fn applyMatched(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, recognition: *const DeviceRecognition, matched: anytype, poly: []const PolyId, served: []const PolyId, out: *DeviceTable) Allocator.Error!void`
//! - `pub fn applyInto(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, recognition: *const DeviceRecognition, bound: Bound, out: *DeviceTable) Allocator.Error!void`
//! - `pub const Ratio = struct`, `pub fn measureOf(ty: Ty, v: f64, ratio: ?Ratio) ?DeviceMeasure`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const GeometryStore = geom.GeometryStore;
const PolyId = geom.PolyId;
const deck = @import("ingest").deck;
const DeviceRecognition = deck.DeviceRecognition;
const props = deck.props;
const Ty = deck.expr.Ty;
const Holes = @import("../../rects.zig").Holes;
const device_mod = @import("../device.zig");
const DeviceTable = device_mod.DeviceTable;
const param = @import("../param.zig");
const DeviceParam = param.DeviceParam;
const DeviceMeasure = param.DeviceMeasure;
const program = @import("eval.zig");
const geometry = @import("geometry.zig");

pub const Bound = geometry.Bound;

/// A device's property-program measures under names no fixed measure of
/// it has.
pub const Named = struct { names: []const []const u8, measures: []const DeviceMeasure };

/// Every device's `Named`: CSR, one longer than the device table, or empty
/// when no recogniser has a program. Names are the deck's.
pub const NamedTable = struct {
    start: std.ArrayList(u32) = .empty,
    name: std.ArrayList([]const u8) = .empty,
    measure: std.ArrayList(DeviceMeasure) = .empty,

    pub fn deinit(t: *NamedTable, gpa: Allocator) void {
        t.start.deinit(gpa);
        t.name.deinit(gpa);
        t.measure.deinit(gpa);
    }

    pub fn clearRetainingCapacity(t: *NamedTable) void {
        t.start.clearRetainingCapacity();
        t.name.clearRetainingCapacity();
        t.measure.clearRetainingCapacity();
    }

    /// Device `device`'s named measures; none in a table without them.
    pub fn of(t: *const NamedTable, device: device_mod.DeviceId) Named {
        const d = @backingInt(device);
        if (t.start.items.len == 0) return .{ .names = &.{}, .measures = &.{} };
        assert(d + 1 < t.start.items.len);
        const from = t.start.items[d];
        const to = t.start.items[d + 1];
        return .{ .names = t.name.items[from..to], .measures = t.measure.items[from..to] };
    }
};

/// A property whose root is a division: its two operands, and whether the
/// denominator counts things (a share among `ways`, as a recogniser
/// splits a terminal among the transistors it serves) or is a dimension
/// (a ratio, as `l` is area over `w`).
pub const Ratio = struct { num: f64, den: f64, ways: bool };

/// One batch's devices, their loads and instruction values.
const Batch = struct {
    devices: std.ArrayList(u32) = .empty,
    cols: std.ArrayList(program.Batch) = .empty,
    vals: std.ArrayList(program.Batch) = .empty,

    fn deinit(b: *Batch, gpa: Allocator) void {
        b.devices.deinit(gpa);
        b.cols.deinit(gpa);
        b.vals.deinit(gpa);
    }
};

/// `applyInto` over recognition's matches (each with its `row` and `at`,
/// in device order), the lone terminal polygons `poly` they index and the
/// sorted `served` source and drain polygons.
pub fn applyMatched(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, recognition: *const DeviceRecognition, matched: anytype, poly: []const PolyId, served: []const PolyId, out: *DeviceTable) Allocator.Error!void {
    assert(matched.len == out.len());
    const row_at = try gpa.alloc([2]u32, matched.len);
    defer gpa.free(row_at);
    for (matched, row_at) |m, *ra| ra.* = .{ m.row, m.at };
    try applyInto(gpa, store, holes, recognition, .{ .row_at = row_at, .poly = poly, .served = served }, out);
}

/// Runs every row's program over its devices in `out` (recognised by
/// `recognition` from `store`, `bound` as recognition bound them) and
/// rewrites `out`'s measures: replaced in place, dropped, or named.
pub fn applyInto(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, recognition: *const DeviceRecognition, bound: Bound, out: *DeviceTable) Allocator.Error!void {
    const code = recognition.code;
    const n = out.len();
    assert(bound.row_at.len == n);
    assert(code.programs.len == recognition.kind.len);
    // Each device's results, `outs_len` of its row's from `first[d]`.
    const first = try gpa.alloc(u32, n + 1);
    defer gpa.free(first);
    first[0] = 0;
    for (bound.row_at, 0..) |ra, d| first[d + 1] = first[d] + code.programs[ra[0]].outs_len;
    const result = try gpa.alloc(?DeviceMeasure, first[n]);
    defer gpa.free(result);
    var c: geometry.Places = .{ .store = store, .holes = holes, .bound = bound, .out = out };
    defer c.deinit(gpa);
    var batch: Batch = .{};
    defer batch.deinit(gpa);
    for (code.programs, 0..) |g, row| {
        if (g.outs_len == 0) continue;
        try layersOf(&c, gpa, recognition, row);
        var d: u32 = 0;
        while (d < n) {
            // The next `lanes` devices of the row.
            batch.devices.clearRetainingCapacity();
            while (d < n and batch.devices.items.len < program.lanes) : (d += 1) {
                if (bound.row_at[d][0] == row) try batch.devices.append(gpa, d);
            }
            if (batch.devices.items.len > 0) try runBatch(&c, gpa, code, @intCast(row), &batch, first, result);
        }
    }
    try rewrite(gpa, recognition, bound, first, result, out);
}

/// `v` of type `ty` as the measure the recogniser would store: a
/// division (`ratio`) whole over whole as a share (over a count) or a
/// ratio, a whole value as itself, any other a ratio over a power of two
/// up to 2^31, rounded there; null for a value not finite, past 2^53, or
/// no count where one is due.
pub fn measureOf(ty: Ty, v: f64, ratio: ?Ratio) ?DeviceMeasure {
    assert(!ty.condition);
    assert(ty.length >= 0 and ty.length <= 2);
    if (!std.math.isFinite(v)) return null;
    const exact = 0x1p53;
    if (ty.length == 0) {
        if (!(v >= 0 and v <= std.math.maxInt(u32) and @floor(v) == v)) return null;
        return .{ .count = @intFromFloat(v) };
    }
    if (ratio) |r| {
        if (whole(r.num, exact) and whole(@abs(r.den), std.math.maxInt(u32)) and r.den != 0) {
            const num: i128 = @intFromFloat(if (r.den < 0) -r.num else r.num);
            const den: u32 = @intFromFloat(@abs(r.den));
            if (ty.length == 2) return .{ .area_share = .{ .area = num, .ways = den } };
            if (r.ways) return .{ .length_share = .{ .length = @intCast(num), .ways = den } };
            const wide: i128 = den;
            if (@rem(num, wide) == 0) return .{ .length = @intCast(@divExact(num, wide)) };
            return .{ .length_ratio = .{ .num = num, .den = den } };
        }
    }
    if (whole(v, exact)) {
        const num: i128 = @intFromFloat(v);
        return if (ty.length == 1) .{ .length = @intCast(num) } else .{ .area = num };
    }
    // Over the largest power of two up to 2^31 that keeps it exact in
    // `f64`, rounded there (a dyadic fraction exactly), then reduced.
    if (!(@abs(v) < exact)) return null;
    var shift: u5 = 31;
    while (shift > 0 and !(@abs(v) * std.math.pow(f64, 2, @floatFromInt(shift)) < exact)) shift -= 1;
    var num: i128 = @intFromFloat(@round(v * std.math.pow(f64, 2, @floatFromInt(shift))));
    var den: u32 = @as(u32, 1) << shift;
    while (den > 1 and @rem(num, 2) == 0) : (den /= 2) num = @divExact(num, 2);
    if (den == 1) return if (ty.length == 1) .{ .length = @intCast(num) } else .{ .area = num };
    return if (ty.length == 1) .{ .length_ratio = .{ .num = num, .den = den } } else .{ .area_share = .{ .area = num, .ways = den } };
}

// ---- private ----

fn whole(v: f64, bound: f64) bool {
    return @abs(v) < bound and @floor(v) == v;
}

/// Readies the layers row `row`'s loads read.
fn layersOf(c: *geometry.Places, gpa: Allocator, recognition: *const DeviceRecognition, row: usize) Allocator.Error!void {
    const code = recognition.code;
    const g = code.programs[row];
    for (code.loads[g.loads..][0..g.loads_len]) |l| for ([2]props.Place{ l.a, l.b }) |p| {
        if (p.kind == .layer) try c.layerInto(gpa, recognition.marker[row], @fromBackingInt(@as(u16, @intCast(p.at))));
    };
}

/// Row `row`'s program over `batch`'s devices into their `result` slots.
fn runBatch(c: *geometry.Places, gpa: Allocator, code: props.Code, row: u32, batch: *Batch, first: []const u32, result: []?DeviceMeasure) Allocator.Error!void {
    const g = code.programs[row];
    const devices = batch.devices.items;
    assert(devices.len > 0 and devices.len <= program.lanes);
    try batch.cols.resize(gpa, g.loads_len);
    try batch.vals.resize(gpa, g.len);
    for (batch.cols.items, code.loads[g.loads..][0..g.loads_len]) |*col, l| {
        // Padding lanes read 0: their values are never stored.
        @memset(col, 0);
        for (devices, 0..) |d, lane| col[lane] = try geometry.value(c, gpa, l, d);
    }
    const t = code.instructions(row);
    program.evaluate(t, 0, g.len - 1, batch.cols.items, batch.vals.items);
    for (code.outs[g.outs..][0..g.outs_len], 0..) |o, k| {
        const node = t.node(o.node);
        for (devices, 0..) |d, lane| {
            // A device missing a load the property reads has no such property.
            var present = true;
            for (batch.cols.items, 0..) |*col, j| {
                if ((o.reads >> @intCast(j)) & 1 == 1 and std.math.isNan(col[lane])) present = false;
            }
            const ratio: ?Ratio = if (node.tag == .div) .{ .num = batch.vals.items[node.lhs][lane], .den = batch.vals.items[node.rhs][lane], .ways = t.node(node.rhs).ty.length == 0 } else null;
            result[first[d] + k] = if (present) measureOf(o.ty, batch.vals.items[o.node][lane], ratio) else null;
        }
    }
}

/// `out`'s measures with each device's program results: a fixed measure
/// of a property's name replaced (or dropped), the rest named.
fn rewrite(gpa: Allocator, recognition: *const DeviceRecognition, bound: Bound, first: []const u32, result: []const ?DeviceMeasure, out: *DeviceTable) Allocator.Error!void {
    const code = recognition.code;
    var names: std.ArrayList(DeviceParam) = .empty;
    defer names.deinit(gpa);
    var measures: std.ArrayList(DeviceMeasure) = .empty;
    defer measures.deinit(gpa);
    var starts: std.ArrayList(u32) = .empty;
    defer starts.deinit(gpa);
    try starts.append(gpa, 0);
    out.named.clearRetainingCapacity();
    try out.named.start.append(gpa, 0);
    var used: [props.max_props]bool = undefined;
    for (bound.row_at, 0..) |ra, d| {
        const g = code.programs[ra[0]];
        const outs = code.outs[g.outs..][0..g.outs_len];
        const got = result[first[d]..first[d + 1]];
        @memset(used[0..outs.len], false);
        const p = out.paramsOf(@fromBackingInt(@as(u32, @intCast(d))));
        for (p.names, p.measures) |name, m| {
            const k = for (outs, 0..) |o, j| {
                if (std.mem.eql(u8, o.name, param.spiceName(name))) break j;
            } else null;
            if (k) |at| used[at] = true;
            const kept = if (k) |at| got[at] else m;
            if (kept) |v| {
                try names.append(gpa, name);
                try measures.append(gpa, v);
            }
        }
        try starts.append(gpa, @intCast(names.items.len));
        for (outs, got, used[0..outs.len]) |o, v, replaced| {
            if (replaced) continue;
            if (v) |m| {
                try out.named.name.append(gpa, o.name);
                try out.named.measure.append(gpa, m);
            }
        }
        try out.named.start.append(gpa, @intCast(out.named.name.items.len));
    }
    out.param_name.clearRetainingCapacity();
    try out.param_name.appendSlice(gpa, names.items);
    out.param_measure.clearRetainingCapacity();
    try out.param_measure.appendSlice(gpa, measures.items);
    out.param_start.clearRetainingCapacity();
    try out.param_start.appendSlice(gpa, starts.items);
    assert(out.param_start.items.len == out.len() + 1);
    assert(out.named.start.items.len == out.len() + 1);
}
