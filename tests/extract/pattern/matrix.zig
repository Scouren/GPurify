//! A layout's Maxwell capacitance matrix two ways, for the suites that set
//! the pattern tables against a field solve: the tables' (the analytical
//! spine with `Problem.patterns`, its ground and coupling capacitors folded
//! into the matrix) and the boundary-element solve's at the mesh settings
//! the tables were characterised with.
//!
//! Contents:
//! - `pub fn tablesFf(a: Allocator, rows: *const fixture.Rows, t: pattern.Table, c: *const fixture.Case, nets: u32) ![]f64`
//! - `pub fn solvedFf(a: Allocator, rows: *const fixture.Rows, c: *const fixture.Case, nets: u32) ![]f64`
//! - `pub fn coveredInto(a: Allocator, rows: *const fixture.Rows, t: pattern.Table, c: *const fixture.Case, nets: u32) ![]bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const extract = @import("extract");
const fixture = @import("../fixture.zig");
const pattern = extract.pattern;
const capacitance = extract.capacitance;
const ParasiticNetwork = extract.network.ParasiticNetwork;

/// The tables' matrix of `c`'s nets `0..nets` (fF, row-major): a ground
/// capacitor adds to its net's diagonal, a coupling to both diagonals and
/// subtracts from the two off-diagonal entries. `m1` and `m2` (layers 0
/// and 2) are the conductors.
pub fn tablesFf(a: Allocator, rows: *const fixture.Rows, t: pattern.Table, c: *const fixture.Case, nets: u32) ![]f64 {
    var n: ParasiticNetwork = .empty;
    defer n.deinit(a);
    var refusal: extract.analytical.Refusal = .{};
    try extract.analytical.extractInto(a, problemOf(rows, t, c), &n, &refusal);
    const out = try a.alloc(f64, nets * nets);
    @memset(out, 0);
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, v| {
        const i = n.node_net.items[@backingInt(from)];
        switch (kind) {
            .ground_cap => out[i * nets + i] += v,
            .coupling_cap => {
                const j = n.node_net.items[@backingInt(to)];
                out[i * nets + i] += v;
                out[j * nets + j] += v;
                out[i * nets + j] -= v;
                out[j * nets + i] -= v;
            },
            else => {},
        }
    }
    return out;
}

/// The boundary-element matrix of `c`'s nets `0..nets` (fF, row-major) at
/// the characterisation's settings: `meshOptions` with `default_grading`.
pub fn solvedFf(a: Allocator, rows: *const fixture.Rows, c: *const fixture.Case, nets: u32) ![]f64 {
    const selected = try a.alloc(u32, nets);
    defer a.free(selected);
    for (selected, 0..) |*s, i| s.* = @intCast(i);
    var matrix: capacitance.CapMatrix = .empty;
    defer matrix.deinit(a);
    var diag: capacitance.Diagnostic = .{};
    const bem = c.problem(rows);
    var meshing = try capacitance.meshOptions(a, bem, selected);
    meshing.grading = capacitance.default_grading;
    _ = try capacitance.extractMeshedInto(a, fixture.device, bem, selected, meshing, &matrix, &diag);
    const out = try a.alloc(f64, nets * nets);
    for (out, matrix.value.items) |*o, v| o.* = v * 1e15;
    return out;
}

/// Per net of `c`'s `0..nets`, whether the tables cover it: no coverage
/// flag names it.
pub fn coveredInto(a: Allocator, rows: *const fixture.Rows, t: pattern.Table, c: *const fixture.Case, nets: u32) ![]bool {
    var flags: std.ArrayList(pattern.pieces.Flag) = .empty;
    defer flags.deinit(a);
    var refusal: extract.analytical.Refusal = .{};
    try extract.analytical.patternFlagsInto(a, problemOf(rows, t, c), t, &flags, &refusal);
    const out = try a.alloc(bool, nets);
    @memset(out, true);
    for (flags.items) |f| out[f.net] = false;
    return out;
}

// ---- private ----

fn problemOf(rows: *const fixture.Rows, t: pattern.Table, c: *const fixture.Case) extract.analytical.Problem {
    return .{ .store = &c.store, .nets = &c.nets, .conductors = &.{ @fromBackingInt(0), @fromBackingInt(2) }, .global = &.{}, .vias = .{ .cut = &.{}, .connects = &.{} }, .stack = rows.stack(), .halo = 10.0, .grid = fixture.grid, .patterns = t };
}
