//! Pattern capacitance tables as plain columns, their lookups, and their
//! deck text. In: the rows `characterise.zig` solves (or a deck states).
//! Out: per batch of edge and area pieces, the capacitance per µm and per
//! µm² a canonical pattern gives (`lateral`, `pairOf`), and the
//! `pex_pattern` lines a deck `include`s (`write`). New for P01 and P02.
//!
//! A layer row is an isolated line `width_nm` wide over the substrate,
//! `C' = area · w + 2 · fringe` per µm of run, and each exposed convex
//! corner of a region adds `end` (a line's two ends, past their edges'
//! fringe, are four such corners). Its spacing rows are two
//! such lines side by side, each pair's coupling per µm of run and the
//! fringe each facing edge keeps to the substrate, at spacings ascending;
//! between two spacings the coupling is interpolated in log-log (a power
//! law between its two points, so a falling table stays falling) and the
//! fringe linearly in log spacing; past the last spacing a line is
//! isolated (no coupling, its own fringe), and under the first the
//! coupling grows as `1/s` from it and the fringe stays the first's. A
//! pair row is one layer over another (docs/src/reference/deck/extraction.md).
//!
//! Contents:
//! - `pub const Table = struct { layer, width_nm, area_af_um2, fringe_af_um, end_af, spacing_start, spacing_nm, coupling_af_um, shielded_af_um, pair_upper, pair_lower, plate_af_um2, down_af_um, up_af_um, under_af_um, corner_af, corner_upper_af, corner_lower_af }`
//! - `pub const none: u16`
//! - `pub fn rowOf(t: Table, layer: LayerId) u16`
//! - `pub fn pairOf(t: Table, upper: u16, lower: u16) ?u32`
//! - `pub const Lateral = struct { coupling_af_um, fringe_af_um }`, `pub fn lateral(t: Table, row: u16, spacing_nm: f64) Lateral`
//! - `pub fn reachNm(t: Table, row: u16) f64`
//! - `pub const Error = error{ Unordered, Inverted, Undescribed, Uneven, Incomplete }`, `pub fn validate(t: Table, stack: Stack, refused: *LayerId) Error!void`
//! - `pub const Provenance = struct { stack: [64]u8, solver, mesh, error_bound }`, `pub fn stackHash(stack: Stack) [64]u8`
//! - `pub fn write(w: *std.Io.Writer, t: Table, names: []const []const u8, provenance: Provenance) std.Io.Writer.Error!void`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const stack_mod = @import("../stack.zig");
const Stack = stack_mod.Stack;

/// The tables, by row: rows are layers, `layer[r]` the layer of row `r`.
/// Spacing rows are CSR by layer row (`spacing_start.len == layer.len + 1`),
/// each layer's ascending. A pair row names two layer rows, `pair_upper`
/// above `pair_lower` in the stack. Every slice is the caller's.
pub const Table = struct {
    layer: []const LayerId,
    width_nm: []const f64,
    area_af_um2: []const f64,
    fringe_af_um: []const f64,
    /// Per exposed convex corner of a region, to the substrate: what a
    /// line's end adds past its end edge's fringe, signed.
    end_af: []const f64,
    spacing_start: []const u32,
    spacing_nm: []const f64,
    coupling_af_um: []const f64,
    /// The fringe to the substrate an edge keeps facing a neighbour.
    shielded_af_um: []const f64,
    pair_upper: []const u16,
    pair_lower: []const u16,
    plate_af_um2: []const f64,
    /// Per µm of an upper edge over a lower plane, to the plane.
    down_af_um: []const f64,
    /// Per µm of a lower edge under an upper plane, to the plane.
    up_af_um: []const f64,
    /// Per µm of a lower edge under an upper plane, to the substrate.
    under_af_um: []const f64,
    /// Per corner where an upper edge crosses a lower one, signed: to
    /// their coupling, and to the upper's and the lower's capacitance to
    /// the substrate (the crossing shields some of each line's fringe).
    corner_af: []const f64,
    corner_upper_af: []const f64,
    corner_lower_af: []const f64,
};

/// No row: a layer the tables do not describe.
pub const none: u16 = std.math.maxInt(u16);

/// What a lateral neighbour at a spacing gives one edge: the pair's
/// coupling per µm of run and the edge's fringe to the substrate.
pub const Lateral = struct { coupling_af_um: f64, fringe_af_um: f64 };

/// Why `validate` refused the tables, naming the layer.
pub const Error = error{
    /// A layer's spacings do not strictly ascend.
    Unordered,
    /// A pair's upper layer is not above its lower layer's top.
    Inverted,
    /// A row's layer has no thickness or height in the stack.
    Undescribed,
    /// A column's length disagrees with the rows it describes.
    Uneven,
    /// Two rows, one above the other, have no pair row.
    Incomplete,
};

/// Where a table came from (deck `pex_patterns`): the stack's hash, the
/// solver, its mesh settings, and the largest relative change its
/// convergence check measured.
pub const Provenance = struct {
    stack: [64]u8,
    solver: []const u8,
    mesh: []const u8,
    error_bound: f64,
};

/// Row of `layer`, or `none`. The tables hold tens of rows: a scan.
pub fn rowOf(t: Table, layer: LayerId) u16 {
    assert(t.layer.len < none);
    for (t.layer, 0..) |l, r| if (l == layer) return @intCast(r);
    return none;
}

/// The pair row of `upper` over `lower`, or null.
pub fn pairOf(t: Table, upper: u16, lower: u16) ?u32 {
    assert(t.pair_upper.len == t.pair_lower.len);
    for (t.pair_upper, t.pair_lower, 0..) |u, l, i| if (u == upper and l == lower) return @intCast(i);
    return null;
}

/// The farthest spacing row `row` states, nm; 0 with none: a neighbour
/// past it leaves an edge isolated.
pub fn reachNm(t: Table, row: u16) f64 {
    const lo = t.spacing_start[row];
    const hi = t.spacing_start[row + 1];
    return if (hi > lo) t.spacing_nm[hi - 1] else 0.0;
}

/// Row `row`'s coupling and fringe facing a neighbour `spacing_nm` away
/// (infinite: none), interpolated as the module doc says.
pub fn lateral(t: Table, row: u16, spacing_nm: f64) Lateral {
    assert(row < t.layer.len and spacing_nm > 0.0);
    const lo = t.spacing_start[row];
    const hi = t.spacing_start[row + 1];
    const isolated: Lateral = .{ .coupling_af_um = 0.0, .fringe_af_um = t.fringe_af_um[row] };
    if (hi == lo or spacing_nm > t.spacing_nm[hi - 1]) return isolated;
    const s = t.spacing_nm[lo..hi];
    const c = t.coupling_af_um[lo..hi];
    const f = t.shielded_af_um[lo..hi];
    if (spacing_nm <= s[0]) return .{ .coupling_af_um = c[0] * s[0] / spacing_nm, .fringe_af_um = f[0] };
    // The bracket: s[i] < spacing <= s[i + 1].
    var i: usize = 0;
    while (i + 2 < s.len and s[i + 1] < spacing_nm) i += 1;
    assert(s[i] < spacing_nm and spacing_nm <= s[i + 1]);
    const u = @log(spacing_nm / s[i]) / @log(s[i + 1] / s[i]);
    const coupling = if (c[i] > 0.0 and c[i + 1] > 0.0) c[i] * std.math.pow(f64, c[i + 1] / c[i], u) else c[i] + (c[i + 1] - c[i]) * u;
    return .{ .coupling_af_um = coupling, .fringe_af_um = f[i] + (f[i + 1] - f[i]) * u };
}

/// Refuses tables a lookup would misread, naming the layer in `refused`:
/// columns of unequal length (`Uneven`), a row on a layer the stack gives
/// no positive thickness (`Undescribed`), spacings not strictly ascending
/// (`Unordered`), a pair whose upper layer's bottom is below its lower
/// layer's top (`Inverted`), two rows one above the other with no pair
/// row (`Incomplete`, naming the upper).
pub fn validate(t: Table, stack: Stack, refused: *LayerId) Error!void {
    const n = t.layer.len;
    if (n >= none or t.width_nm.len != n or t.area_af_um2.len != n or t.fringe_af_um.len != n or t.end_af.len != n or t.spacing_start.len != n + 1) return error.Uneven;
    const m = t.spacing_nm.len;
    if (t.coupling_af_um.len != m or t.shielded_af_um.len != m or t.spacing_start[n] != m) return error.Uneven;
    const p = t.pair_upper.len;
    inline for (.{ "pair_lower", "plate_af_um2", "down_af_um", "up_af_um", "under_af_um", "corner_af", "corner_upper_af", "corner_lower_af" }) |f| if (@field(t, f).len != p) return error.Uneven;
    for (t.layer, 0..) |layer, r| {
        refused.* = layer;
        if (!(stack_mod.value(stack.thickness_nm, @backingInt(layer)) > 0.0)) return error.Undescribed;
        const lo = t.spacing_start[r];
        const hi = t.spacing_start[r + 1];
        if (lo > hi or hi > m) return error.Uneven;
        for (lo + 1..@max(hi, lo + 1)) |i| if (!(t.spacing_nm[i - 1] < t.spacing_nm[i])) return error.Unordered;
    }
    for (t.pair_upper, t.pair_lower) |u, l| {
        if (u >= n or l >= n) return error.Uneven;
        const upper = @backingInt(t.layer[u]);
        const lower = @backingInt(t.layer[l]);
        refused.* = t.layer[u];
        const top = stack_mod.value(stack.height_nm, lower) + stack_mod.value(stack.thickness_nm, lower);
        if (!(stack_mod.value(stack.height_nm, upper) >= top)) return error.Inverted;
    }
    for (t.layer, 0..) |upper, u| for (t.layer, 0..) |lower, l| {
        const top = stack_mod.value(stack.height_nm, @backingInt(lower)) + stack_mod.value(stack.thickness_nm, @backingInt(lower));
        if (u == l or !(stack_mod.value(stack.height_nm, @backingInt(upper)) >= top)) continue;
        refused.* = upper;
        if (pairOf(t, @intCast(u), @intCast(l)) == null) return error.Incomplete;
    };
}

/// SHA-256 of every stated row of the stack's thickness, height, dielectric
/// and side dielectric columns, row by row, as little-endian `f64` bits, in
/// lower-case hex: two stacks the field sees alike hash alike.
pub fn stackHash(stack: Stack) [64]u8 {
    var h: std.crypto.hash.sha2.Sha256 = .init(.{});
    const rows = @max(stack.thickness_nm.len, stack.height_nm.len, stack.dielectric_k.len, stack.side_k.len);
    for (0..rows) |r| {
        for ([_][]const f64{ stack.thickness_nm, stack.height_nm, stack.dielectric_k, stack.side_k }) |column| {
            const bits: u64 = @bitCast(stack_mod.value(column, r));
            h.update(&std.mem.toBytes(std.mem.nativeToLittle(u64, bits)));
        }
    }
    var digest: [32]u8 = undefined;
    h.final(&digest);
    return std.fmt.bytesToHex(digest, .lower);
}

/// The tables as deck lines: `pex_patterns` with `provenance`, then per row
/// its width line and spacing lines, then the pairs; `names[r]` is row
/// `r`'s layer as the deck names it. Every value to six significant
/// digits, so the same tables are the same bytes.
pub fn write(w: *std.Io.Writer, t: Table, names: []const []const u8, provenance: Provenance) std.Io.Writer.Error!void {
    assert(names.len == t.layer.len);
    try w.print("pex_patterns stack \"{s}\" solver \"{s}\" mesh \"{s}\" error ", .{ &provenance.stack, provenance.solver, provenance.mesh });
    try number(w, provenance.error_bound);
    try w.writeAll("\n");
    for (names, 0..) |name, r| {
        try w.print("pex_pattern {s} width ", .{name});
        try number(w, t.width_nm[r]);
        try w.writeAll("nm area_cap ");
        try number(w, t.area_af_um2[r]);
        try w.writeAll("aF/um2 fringe_cap ");
        try number(w, t.fringe_af_um[r]);
        try w.writeAll("aF/um corner ");
        try number(w, t.end_af[r]);
        try w.writeAll("aF\n");
        for (t.spacing_start[r]..t.spacing_start[r + 1]) |i| {
            try w.print("pex_pattern {s} spacing ", .{name});
            try number(w, t.spacing_nm[i]);
            try w.writeAll("nm coupling ");
            try number(w, t.coupling_af_um[i]);
            try w.writeAll("aF/um fringe_cap ");
            try number(w, t.shielded_af_um[i]);
            try w.writeAll("aF/um\n");
        }
    }
    for (t.pair_upper, t.pair_lower, 0..) |u, l, i| {
        try w.print("pex_pattern {s} over {s} area_cap ", .{ names[u], names[l] });
        try number(w, t.plate_af_um2[i]);
        try w.writeAll("aF/um2 fringe_down ");
        try number(w, t.down_af_um[i]);
        try w.writeAll("aF/um fringe_up ");
        try number(w, t.up_af_um[i]);
        try w.writeAll("aF/um fringe_under ");
        try number(w, t.under_af_um[i]);
        try w.writeAll("aF/um corner ");
        try number(w, t.corner_af[i]);
        try w.writeAll("aF corner_upper ");
        try number(w, t.corner_upper_af[i]);
        try w.writeAll("aF corner_lower ");
        try number(w, t.corner_lower_af[i]);
        try w.writeAll("aF\n");
    }
}

// ---- private ----

/// `v` to six significant digits, in plain decimal.
fn number(w: *std.Io.Writer, v: f64) std.Io.Writer.Error!void {
    assert(std.math.isFinite(v));
    if (v == 0.0) return w.writeAll("0");
    const exponent = @floor(@log10(@abs(v)));
    const scale = std.math.pow(f64, 10.0, 5.0 - exponent);
    try geom.float.display(w, @round(v * scale) / scale);
}

// ---- tests ----

/// One layer, spacings 100, 200 and 400 nm.
fn sample() Table {
    const S = struct {
        const layer = [_]LayerId{@fromBackingInt(3)};
        const spacing = [_]f64{ 100, 200, 400 };
        const coupling = [_]f64{ 80, 40, 10 };
        const shielded = [_]f64{ 5, 15, 25 };
    };
    return .{
        .layer = &S.layer,
        .width_nm = &.{150},
        .area_af_um2 = &.{30},
        .fringe_af_um = &.{40},
        .end_af = &.{-1.5},
        .spacing_start = &.{ 0, 3 },
        .spacing_nm = &S.spacing,
        .coupling_af_um = &S.coupling,
        .shielded_af_um = &S.shielded,
        .pair_upper = &.{},
        .pair_lower = &.{},
        .plate_af_um2 = &.{},
        .down_af_um = &.{},
        .up_af_um = &.{},
        .under_af_um = &.{},
        .corner_af = &.{},
        .corner_upper_af = &.{},
        .corner_lower_af = &.{},
    };
}

test "a lateral lookup returns the stated rows at their spacings and isolated past the last" {
    // Oracle: construct-from-answer. At a stated spacing the row is read
    // back as written; past the last spacing the edge is the isolated
    // line's (no coupling, the layer's own fringe).
    const t = sample();
    for ([_]f64{ 100, 200, 400 }, [_]f64{ 80, 40, 10 }, [_]f64{ 5, 15, 25 }) |s, c, f| {
        const got = lateral(t, 0, s);
        try std.testing.expectApproxEqRel(c, got.coupling_af_um, 1e-12);
        try std.testing.expectApproxEqRel(f, got.fringe_af_um, 1e-12);
    }
    const far = lateral(t, 0, 400.5);
    try std.testing.expectEqual(0.0, far.coupling_af_um);
    try std.testing.expectEqual(40.0, far.fringe_af_um);
    try std.testing.expectEqual(400.0, reachNm(t, 0));
}

test "between two spacings the coupling follows their power law and the fringe its log line" {
    // Oracle: closed form. 80 at 100 nm and 40 at 200 nm is `c = 8000 /
    // s`, so 141.42 nm reads 56.569; the fringe 5 to 15 is linear in log s,
    // halfway at the geometric mean. Under the first spacing, `1/s` from
    // it: 50 nm reads 160.
    const t = sample();
    const mid = lateral(t, 0, @sqrt(100.0 * 200.0));
    try std.testing.expectApproxEqRel(8000.0 / @sqrt(100.0 * 200.0), mid.coupling_af_um, 1e-12);
    try std.testing.expectApproxEqRel(10.0, mid.fringe_af_um, 1e-12);
    const close = lateral(t, 0, 50);
    try std.testing.expectApproxEqRel(160.0, close.coupling_af_um, 1e-12);
    try std.testing.expectEqual(5.0, close.fringe_af_um);
}

test "a falling table reads falling at every spacing" {
    // Oracle: law (monotone). Coupling never rises as a neighbour moves
    // away, between the rows and past the last.
    const t = sample();
    var last = std.math.inf(f64);
    var s: f64 = 20;
    while (s < 1000) : (s *= 1.07) {
        const c = lateral(t, 0, s).coupling_af_um;
        try std.testing.expect(c <= last);
        last = c;
    }
}

test "validation names a layer whose spacings are out of order or a pair upside down" {
    // Oracle: the documented refusals, one per broken invariant.
    const thickness = [_]f64{ 100, 100, 100, 100, 100 };
    const height = [_]f64{ 0, 0, 0, 500, 900 };
    const stack: Stack = .{ .thickness_nm = &thickness, .height_nm = &height, .sheet_res_ohm_sq = &.{}, .area_cap_af_um2 = &.{}, .fringe_cap_af_um = &.{}, .dielectric_k = &.{} };
    var refused: LayerId = @fromBackingInt(0);
    var t = sample();
    try validate(t, stack, &refused);
    t.spacing_nm = &.{ 100, 400, 200 };
    try std.testing.expectError(error.Unordered, validate(t, stack, &refused));
    try std.testing.expectEqual(@as(LayerId, @fromBackingInt(3)), refused);
    t = sample();
    t.layer = &.{ @fromBackingInt(3), @fromBackingInt(4) };
    t.width_nm = &.{ 150, 150 };
    t.area_af_um2 = &.{ 30, 30 };
    t.fringe_af_um = &.{ 40, 40 };
    t.end_af = &.{ 0, 0 };
    t.spacing_start = &.{ 0, 3, 3 };
    t.pair_upper = &.{0};
    t.pair_lower = &.{1};
    t.plate_af_um2 = &.{1};
    t.down_af_um = &.{1};
    t.up_af_um = &.{1};
    t.under_af_um = &.{1};
    t.corner_af = &.{1};
    t.corner_upper_af = &.{1};
    t.corner_lower_af = &.{1};
    try std.testing.expectError(error.Inverted, validate(t, stack, &refused));
    t.pair_upper = &.{1};
    t.pair_lower = &.{0};
    try validate(t, stack, &refused);
    t.corner_af = &.{};
    try std.testing.expectError(error.Uneven, validate(t, stack, &refused));
}

test "the deck text rounds to six digits and names each row's layer" {
    // Oracle: hand-written expected text for the sample table.
    var buf: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer buf.deinit();
    var t = sample();
    t.area_af_um2 = &.{25.7812345678};
    try write(&buf.writer, t, &.{"met1"}, .{ .stack = @splat('a'), .solver = "bem", .mesh = "edge 50nm", .error_bound = 0.0123 });
    const want = "pex_patterns stack \"" ++ @as([64]u8, @splat('a')) ++ "\" solver \"bem\" mesh \"edge 50nm\" error 0.0123\n" ++
        "pex_pattern met1 width 150nm area_cap 25.7812aF/um2 fringe_cap 40aF/um corner -1.5aF\n" ++
        "pex_pattern met1 spacing 100nm coupling 80aF/um fringe_cap 5aF/um\n" ++
        "pex_pattern met1 spacing 200nm coupling 40aF/um fringe_cap 15aF/um\n" ++
        "pex_pattern met1 spacing 400nm coupling 10aF/um fringe_cap 25aF/um\n";
    try std.testing.expectEqualStrings(want, buf.written());
}
