//! Boundary-element capacitance solve. In: selected nets' polygons and the
//! process stack. Out: the Maxwell `CapMatrix`, one GMRES solve per
//! conductor at unit potential giving one column. Ported from
//! crates/extract/src/field/mod.rs.
//!
//! The pipeline is `mesh.buildInto`, then one `solve.refine` per column.
//! `extractInto` solves one mesh at the stack's finest stated length.
//! `extractRefinedInto` solves by refinement levels: a mesh at twice that
//! length with its end panels graded toward every edge (`default_grading`),
//! then every panel split in four and solved again, at least twice and
//! until the changes between levels say the finest is within its target of
//! the limit (`estimate.zig`); the matrix reported is the finest level's,
//! the estimate beside it.
//! The kernel images every panel in the substrate, a grounded plane at height
//! 0, so ground is the substrate. In a uniform stack every panel carries its
//! free charge in the stack's one dielectric. In a stratified one every
//! panel carries its total charge in vacuum and each interface between two
//! dielectrics is meshed too, its rows holding the continuity of the
//! displacement (`dielectric.zig`); those collocated rows make the operator
//! not symmetric, so the matrix is reciprocal to its discretisation
//! (`stratified_reciprocity`) and reported symmetrised. A shape on a layer
//! at height 0 (a well, a diffusion) is a junction in that plane: it is left
//! out of the mesh, and its closed-form capacitance `Ca·A + Cf·P` sits on its
//! conductor's diagonal. A shape on a global layer carries no parasitics: it
//! is left out too, and needs no `pex` row.
//!
//! Each GMRES iteration is a dense product over every pair of panels, O(P²)
//! for P panels, on the GPU (`device`) or the host threads; on the host, a
//! mesh of `matvec.tree_min_panels` or more takes the far pairs from a tree
//! (`tree.zig`, O(P log P)), whose bound then sets the reciprocity. The
//! panel count is capped at 2²⁰, a memory budget (`max_panels`), and a
//! refinement level past the first at 2¹⁵, a time budget
//! (`refine_max_panels`): `extractRefinedInto` coarsens the first level until an
//! estimate of the third's count fits the time budget, stops refining at a
//! level that would not, and refuses a first level past the memory one.
//!
//! Contents:
//! - `pub const CapMatrix = struct`, `CapMatrix.empty`, `deinit`, `dim(m) usize`, `asymmetry(m) f64`
//! - `pub const Accuracy = struct { tolerance: f64, iterations: u32, asymmetry: f64, reciprocity: f64, estimate: f64, levels: u8 }`
//! - `pub const stratified_reciprocity: f64`, `pub const tree_reciprocity: f64`
//! - `pub const Refinement = struct { target: f64, min_level: u4, max_level: u4 }`, `Refinement.default`, `Refinement.single`
//! - `pub const default_grading: u8`
//! - `pub const Error = mesh.Error || solve.Error`
//! - `pub const Diagnostic = struct { layer: LayerId, failure: solve.Failure }`
//! - `pub const Problem = struct { store, nets, global, stack, grid }`
//! - `pub fn extractInto(gpa: Allocator, device: Device, problem: Problem, selected: []const u32, matrix: *CapMatrix, diag: *Diagnostic) Error!Accuracy`
//! - `pub fn extractRefinedInto(gpa: Allocator, device: Device, problem: Problem, selected: []const u32, refinement: Refinement, matrix: *CapMatrix, diag: *Diagnostic) Error!Accuracy`
//! - `pub fn extractMeshedInto(gpa: Allocator, device: Device, problem: Problem, selected: []const u32, meshing: MeshOptions, matrix: *CapMatrix, diag: *Diagnostic) Error!Accuracy`
//! - `pub fn extractColumnsInto(gpa: Allocator, device: Device, problem: Problem, selected: []const u32, driven: []const []const u32, meshing: MeshOptions, options: solve.Options, matrix: *CapMatrix, diag: *Diagnostic) Error!u32`
//! - private `Operator.apply`: the operator interface `solve.zig` calls
//! - `pub fn meshOptions(gpa: Allocator, problem: Problem, selected: []const u32) Allocator.Error!MeshOptions`,
//!   `pub fn refinedMeshOptions(gpa: Allocator, problem: Problem, selected: []const u32) Allocator.Error!MeshOptions`
//! - `pub fn junctionsFarad(gpa: Allocator, problem: Problem, order: []const u32, out: []f64, refused: *LayerId) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Device = geom.Device;
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const Stack = @import("../stack.zig").Stack;
const NetPolys = @import("../net_polys.zig").NetPolys;
const Regions = @import("../conductor.zig").Regions;
const mesh = @import("mesh.zig");
const MeshOptions = mesh.MeshOptions;
const solve = @import("solve.zig");
const Profile = @import("profile.zig").Profile;
const matvec = @import("matvec.zig");
const Potential = matvec.Potential;
const Far = matvec.Far;
const Field = @import("dielectric.zig").Field;
const gpu_mod = @import("gpu.zig");
const estimate_mod = @import("estimate.zig");
const Gpu = gpu_mod.Gpu;

/// The Maxwell capacitance matrix, full square so symmetry is checkable.
/// `value[i][i]` is positive, `value[i][j]` for `i ≠ j` is minus the coupling
/// between nets `i` and `j`, and a row sums to net `i`'s capacitance to the
/// substrate. The diagonal also holds the closed-form junction capacitance
/// of net `i`'s shapes on the substrate. A converged solve is symmetric to
/// about its tolerance (reciprocity), which `asymmetry` measures.
pub const CapMatrix = struct {
    /// Each row's net, ascending.
    net: std.ArrayList(u32) = .empty,
    /// Row-major, farads: `n × n` from `extractInto`; `n` rows by one column
    /// per driven set from `extractColumnsInto`.
    value: std.ArrayList(f64) = .empty,

    pub const empty: CapMatrix = .{};

    pub fn deinit(m: *CapMatrix, gpa: Allocator) void {
        m.net.deinit(gpa);
        m.value.deinit(gpa);
    }

    pub fn dim(m: *const CapMatrix) usize {
        return m.net.items.len;
    }

    /// Largest `|C[i][j] − C[j][i]| / √(C[i][i]·C[j][j])`, relative to the
    /// pair's self-capacitances; NaN if any entry is non-finite, so a
    /// poisoned matrix fails every tolerance. The scale is the diagonal, not
    /// the entry: a weakly coupled pair's tiny off-diagonal would otherwise
    /// read the solve's error as a large relative asymmetry (testing-plan
    /// F47). Asserts the matrix square.
    pub fn asymmetry(m: *const CapMatrix) f64 {
        const n = m.dim();
        const v = m.value.items;
        assert(v.len >= n * n);
        var worst: f64 = 0.0;
        // `@max` drops NaN (folding away 0/0 from a zero diagonal), so poison
        // is carried separately: `x * 0` is NaN only for non-finite `x`.
        var poison: f64 = 0.0;
        for (0..n) |i| {
            for (0..n) |j| {
                const entry = v[i * n + j];
                const mirror = v[j * n + i];
                const scale = @sqrt(@abs(v[i * n + i] * v[j * n + j]));
                const gap = @abs(entry - mirror) / scale;
                if (gap > worst) worst = gap;
                poison += entry * 0.0 + mirror * 0.0;
            }
        }
        return worst + poison;
    }
};

/// What a solve achieved, measured in `f64`.
pub const Accuracy = struct {
    /// Relative residual every column was solved to.
    tolerance: f64,
    /// GMRES iterations summed over every column, saturating.
    iterations: u32,
    /// `CapMatrix.asymmetry` before symmetrising; 0 for a matrix that is not
    /// square, where it is undefined.
    asymmetry: f64,
    /// The asymmetry a reciprocal result may show: the tolerance when the
    /// operator is symmetric (a uniform dielectric), `stratified_reciprocity`
    /// when dielectric interfaces make it not, `tree_reciprocity` when the
    /// far pairs came from the tree; the larger when both.
    reciprocity: f64,
    /// The estimated largest distance of an entry from the limit the mesh
    /// converges to, relative to its two diagonals (`estimate.tail`);
    /// infinite from one level, which has nothing to compare.
    estimate: f64 = std.math.inf(f64),
    /// Refinement levels solved.
    levels: u8 = 1,
};

/// The asymmetry a capacitance matrix solved with dielectric interfaces may
/// show and still be reciprocal: the interfaces' rows are collocated at
/// panel centroids, so the discrete operator is not symmetric and the matrix
/// is reciprocal only to its discretisation, as `FastCap`'s multi-dielectric
/// matrices are. The matrix reported is the mean of it and its transpose.
pub const stratified_reciprocity: f64 = 5e-2;

/// The asymmetry a matrix whose far pairs came from the tree may show: each
/// row's far field errs by at most `θ³(1 + θ)/(1 − θ)` of its absolute far
/// field (`tree.zig`), and a row and its column err apart.
pub const tree_reciprocity: f64 = blk: {
    const theta = @import("tree.zig").default_theta;
    break :blk theta * theta * theta * (1.0 + theta) / (1.0 - theta);
};

/// How far `extractRefinedInto` refines: past `min_level` levels beyond the
/// first (two, so the estimate measures its convergence ratio), until the
/// estimate is at most `target`, or `max_level` levels past the first, or
/// the next level would exceed the panel cap, whichever comes first.
pub const Refinement = struct {
    /// Relative to the diagonals, as `Accuracy.estimate`.
    target: f64,
    min_level: u4,
    max_level: u4,

    /// One percent, two to four levels past the first.
    pub const default: Refinement = .{ .target = 1e-2, .min_level = 2, .max_level = 4 };
    /// The first level alone, with no estimate: for a caller that needs a
    /// law of the solve (a symmetry, a monotone trend), not its accuracy.
    pub const single: Refinement = .{ .target = std.math.inf(f64), .min_level = 0, .max_level = 0 };
};

/// The times `extractRefinedInto`'s end panels are halved toward each edge: the
/// classes of tests/extract/fastcap.zig converge from 2 % under the limit at
/// 0 to 0.6 % at 2 and 0.2 % at 3, with 2.5 to 4.5 times the panels of 0.
pub const default_grading: u8 = 2;

pub const Error = mesh.Error || solve.Error;

/// Where a refusal points: the layer a mesh error names, and what a solve
/// reached.
pub const Diagnostic = struct {
    layer: LayerId = @fromBackingInt(0),
    failure: solve.Failure = .{},
};

/// The geometry and process a solve reads: the store, its nets
/// (`NetPolys` from check's per-polygon net column), the deck's global
/// layers, its stack and the grid.
pub const Problem = struct {
    store: *const GeometryStore,
    nets: *const NetPolys,
    global: []const LayerId,
    stack: Stack,
    grid: Grid,
};

/// Refuse rather than mesh beyond this many panels. It began as the bound
/// on the dense matvec's `P²`, which the tree now replaces past
/// `matvec.tree_min_panels`; what it bounds now is memory. No index is
/// that narrow (panels and near pairs are `u32`), but a panel holds about
/// 2 KB: 116 to 143 near pairs of 12 bytes on a graded comb mesh
/// (measured), the GMRES basis's 51 columns of 8 bytes, and under 150
/// bytes of geometry and tree; so 2²⁰ panels is about 2 GB.
const max_panels: u32 = 1 << 20;

/// Panels a refinement level past the first may hold: a level the mesh
/// would make larger ends the refinement, and `refinedMeshOptions` sizes
/// the first level so the third fits. It bounds the time a solve takes,
/// not its memory (`max_panels`): `zig build bench` (bem far field, 4 host
/// threads) measured one product at 32768 panels as 1005 ms by the tree,
/// and a column takes tens to hundreds of products.
const refine_max_panels: u32 = 1 << 15;

/// The third level's panels per first-level panel the budget assumes: two
/// splits in four, and grading quadrupling a face (a face many panels wide
/// gains fewer, a face one panel wide more).
const refined_share: i128 = 64;

/// Most doublings of the interfaces' window `extractRefinedInto` tries.
const max_widen: u32 = 4;

/// `nmToDbu` for a length the stack does not state; folds away under `@min`.
const unstated: i64 = std.math.maxInt(i64);

/// The field operator one solve applies: the potential rows, the interface
/// rows when stratified, on the GPU when one was set up. A device error
/// drops to the host threads for good, mid-solve: the bodies are one, so the
/// iterate's bits do not change.
const Operator = struct {
    potential: *const Potential,
    field: ?*const Field,
    gpu: ?*Gpu,

    pub fn apply(op: *Operator, x: []const f64, y: []f64) void {
        if (op.gpu) |gpu| {
            if (gpu.apply(x, y)) return else |_| op.gpu = null;
        }
        op.potential.apply(x, y);
        if (op.field) |f| f.apply(x, y);
    }
};

/// Field-solves `selected` into `matrix` (cleared), rows in ascending net
/// order, on one mesh: the panel edge is the smallest length the stack
/// states, coarsened until the estimated mesh fits 2²⁰ panels
/// (`meshOptions`), with no grading and no estimate (`Accuracy.estimate`
/// infinite). `extractRefinedInto` refines to a stated target instead, at
/// tens of times the cost (measured: one column of a 23,680-panel level
/// took about 150 GMRES iterations, 4.5 minutes on 4 busy host threads).
/// Duplicates are kept: two conductors on one net is a singular system the
/// solver refuses, rather than a silently smaller matrix. Every column is
/// solved to `solve.Options.default`. Errors: every `mesh.Error` (with
/// `diag.layer`), and a column that does not converge, breaks down or goes
/// non-finite (with `diag.failure`).
pub fn extractInto(gpa: Allocator, device: Device, problem: Problem, selected: []const u32, matrix: *CapMatrix, diag: *Diagnostic) Error!Accuracy {
    return extractMeshedInto(gpa, device, problem, selected, try meshOptions(gpa, problem, selected), matrix, diag);
}

/// `extractInto` to a caller's `refinement`: the `refinedMeshOptions` mesh, then
/// each panel split in four per level, until `Accuracy.estimate` meets
/// `refinement.target`. In a stratified stack the interfaces' window is
/// first doubled at the first level until its own estimate
/// (`estimate.windowTail`) is at most half the target, and that estimate
/// is part of `Accuracy.estimate`. A level past `refine_max_panels` ends the refinement
/// short of the target, with the estimate the levels before it reached
/// (infinite from one level).
pub fn extractRefinedInto(gpa: Allocator, device: Device, problem: Problem, selected: []const u32, refinement: Refinement, matrix: *CapMatrix, diag: *Diagnostic) Error!Accuracy {
    assert(refinement.target >= 0.0 and refinement.min_level <= refinement.max_level);
    var meshing = try refinedMeshOptions(gpa, problem, selected);
    var accuracy = try extractMeshedInto(gpa, device, problem, selected, meshing, matrix, diag);
    var fine: CapMatrix = .empty;
    defer fine.deinit(gpa);
    const n = matrix.dim();
    const window = if (try interfaceCount(gpa, problem.stack) > 0) try widenInto(gpa, device, problem, selected, refinement, &meshing, matrix, &fine, diag) else 0.0;
    accuracy.estimate = std.math.inf(f64);
    var before: ?f64 = null;
    var level: u4 = 1;
    meshing.max_panels = refine_max_panels;
    while (level <= refinement.max_level) : (level += 1) {
        meshing.level = level;
        const next = extractMeshedInto(gpa, device, problem, selected, meshing, &fine, diag) catch |err| switch (err) {
            error.TooManyPanels => break,
            else => |e| return e,
        };
        const last = estimate_mod.change(matrix.value.items, fine.value.items, n);
        std.mem.swap(CapMatrix, matrix, &fine);
        accuracy = .{
            .tolerance = next.tolerance,
            .iterations = accuracy.iterations +| next.iterations,
            .asymmetry = next.asymmetry,
            .reciprocity = next.reciprocity,
            .estimate = estimate_mod.tail(last, before) + window,
            .levels = @as(u8, level) + 1,
        };
        before = last;
        if (level >= refinement.min_level and accuracy.estimate <= refinement.target) break;
    }
    assert(matrix.dim() == n);
    return accuracy;
}

/// `extractInto` at a caller's panel size rather than the stack-derived one;
/// `meshing.max_panels` is the cap `error.TooManyPanels` enforces.
pub fn extractMeshedInto(gpa: Allocator, device: Device, problem: Problem, selected: []const u32, meshing: MeshOptions, matrix: *CapMatrix, diag: *Diagnostic) Error!Accuracy {
    const order = try sortedCopy(gpa, selected);
    defer gpa.free(order);
    const columns = try gpa.alloc([]const u32, order.len);
    defer gpa.free(columns);
    const ones = try gpa.alloc(u32, order.len);
    defer gpa.free(ones);
    for (columns, ones, 0..) |*c, *one, i| {
        one.* = @intCast(i);
        c.* = one[0..1];
    }
    return columnsMeshedInto(gpa, device, problem, order, columns, meshing, .default, matrix, diag);
}

/// Columns of the Maxwell matrix with every selected conductor meshed: one
/// solve per entry of `driven`, each entry's nets at one volt together and
/// the rest at ground. `matrix` is `selected.len` rows (ascending net order,
/// `matrix.net`) by `driven.len` columns, row-major. An entry driving several
/// nets is the column of those conductors shorted, in one solve; a row is the
/// charge induced on that conductor, which is what a windowed extraction
/// wants: a net's row is its column, by reciprocity. A driven net not in
/// `selected` is ignored. Returns the GMRES iterations summed over every
/// column. Errors as `extractInto`, with `options` for the tolerance and
/// budgets.
pub fn extractColumnsInto(gpa: Allocator, device: Device, problem: Problem, selected: []const u32, driven: []const []const u32, meshing: MeshOptions, options: solve.Options, matrix: *CapMatrix, diag: *Diagnostic) Error!u32 {
    const order = try sortedCopy(gpa, selected);
    defer gpa.free(order);
    var rows: std.ArrayList(u32) = .empty;
    defer rows.deinit(gpa);
    var start: std.ArrayList(usize) = .empty;
    defer start.deinit(gpa);
    try start.append(gpa, 0);
    for (driven) |set| {
        for (set) |net| {
            if (std.sort.binarySearch(u32, order, net, orderU32)) |row| try rows.append(gpa, @intCast(row));
        }
        try start.append(gpa, rows.items.len);
    }
    const columns = try gpa.alloc([]const u32, driven.len);
    defer gpa.free(columns);
    for (columns, start.items[0..driven.len], start.items[1..]) |*c, from, to| c.* = rows.items[from..to];
    const accuracy = try columnsMeshedInto(gpa, device, problem, order, columns, meshing, options, matrix, diag);
    return accuracy.iterations;
}

/// Panel edge = the smallest length the stack states, coarsened until the
/// estimated panel count fits `max_panels`, floored at one database unit:
/// the one-level mesh `extractMeshedInto` callers start from. The scan
/// covers the whole stack, so one thin layer over-meshes a coarse
/// selection: slow and bounded, never under-meshed.
pub fn meshOptions(gpa: Allocator, problem: Problem, selected: []const u32) Allocator.Error!MeshOptions {
    return meshFor(gpa, problem, selected, 1, 1, max_panels, 0);
}

/// The first refinement level's mesh `extractRefinedInto` starts from: panel edge
/// twice the smallest length the stack states, coarsened until the third
/// level's estimated panel count fits `refine_max_panels`, floored at one
/// database unit; end panels graded `default_grading` times. The third
/// level's panels are then about `meshOptions`' graded toward the edges.
pub fn refinedMeshOptions(gpa: Allocator, problem: Problem, selected: []const u32) Allocator.Error!MeshOptions {
    return meshFor(gpa, problem, selected, 2, refined_share, refine_max_panels, default_grading);
}

/// Each conductor's junction capacitance in farads into `out`: the closed
/// form `Ca·A + Cf·P` of its regions on layers the stack puts on the
/// substrate, which the mesh leaves out. A global layer carries no
/// parasitics, so none of its shapes is a junction. The random-walk solve
/// (frw/root.zig) adds the same closed form. Errors: `InvalidGeometry` and
/// `MissingThickness` (a junction layer no row describes), `refused` naming
/// the layer.
pub fn junctionsFarad(gpa: Allocator, problem: Problem, order: []const u32, out: []f64, refused: *LayerId) Error!void {
    const layers = problem.store.layerCount();
    const keep = try gpa.alloc(bool, layers);
    defer gpa.free(keep);
    for (keep, 0..) |*k, l| {
        const layer: LayerId = @fromBackingInt(@intCast(l));
        k.* = mesh.onSubstrate(problem.stack, layer) and !@import("../stack.zig").isGlobal(problem.global, layer);
    }
    var regions: Regions = .empty;
    defer regions.deinit(gpa);
    const per_um: f64 = @floatFromInt(problem.grid.dbu_per_um);
    for (order, out) |net, *farads| {
        const first = regions.len();
        if (try regions.pushNet(gpa, problem.store, problem.nets.polysOf(net), net, keep, .rectilinear)) |bad| {
            refused.* = bad;
            return error.InvalidGeometry;
        }
        var femtofarads: f64 = 0.0;
        for (first..regions.len()) |region| {
            // A junction layer no row describes has unknown parasitics, not
            // none: an unstated row reads height 0, so lands here (F30).
            if (!@import("../stack.zig").described(problem.stack, regions.layer.items[region])) {
                refused.* = regions.layer.items[region];
                return error.MissingThickness;
            }
            const row = @backingInt(regions.layer.items[region]);
            const area_af_um2 = if (row < problem.stack.area_cap_af_um2.len) problem.stack.area_cap_af_um2[row] else 0.0;
            const fringe_af_um = if (row < problem.stack.fringe_cap_af_um.len) problem.stack.fringe_cap_af_um[row] else 0.0;
            const area_um2 = @as(f64, @floatFromInt(regions.area2.items[region])) / 2.0 / (per_um * per_um);
            const perimeter_um = @as(f64, @floatFromInt(regions.perimeter.items[region])) / per_um;
            // Two separate products, so the area and fringe terms superpose exactly.
            femtofarads += (area_af_um2 * area_um2 + fringe_af_um * perimeter_um) / 1_000.0;
        }
        farads.* = femtofarads * 1e-15;
    }
}

// ---- private ----

fn columnsMeshedInto(gpa: Allocator, device: Device, problem: Problem, order: []const u32, columns: []const []const u32, meshing: MeshOptions, options: solve.Options, matrix: *CapMatrix, diag: *Diagnostic) Error!Accuracy {
    matrix.net.clearRetainingCapacity();
    matrix.value.clearRetainingCapacity();
    var m: mesh.Mesh = .empty;
    defer m.deinit(gpa);
    try mesh.buildInto(gpa, problem.store, problem.nets, problem.global, order, problem.stack, meshing, problem.grid, &m, &diag.layer);
    const junction = try gpa.alloc(f64, order.len);
    defer gpa.free(junction);
    try junctionsFarad(gpa, problem, order, junction, &diag.layer);

    const n = order.len;
    const width = columns.len;
    try matrix.net.appendSlice(gpa, order);
    try matrix.value.appendNTimes(gpa, 0.0, n * width);

    const panels = m.panel.slice();
    const stratified = m.interface.items.len > 0;
    const first = m.conductor_start.items[n];
    // Stratified, every charge sits in vacuum: the conductors' rows are
    // potentials, the interfaces' rows hold the dielectrics.
    const vacuum = try gpa.alloc(f64, if (stratified) panels.len else 0);
    defer gpa.free(vacuum);
    @memset(vacuum, 1.0);
    const far: Far = if (panels.len >= matvec.tree_min_panels and !gpu_mod.wanted(device, panels.len)) .tree else .dense;
    var potential = try Potential.init(gpa, device.threads, panels, if (stratified) vacuum else m.epsilon.items, if (stratified) first else @intCast(panels.len), far);
    defer potential.deinit(gpa);
    var field: ?Field = if (stratified) try Field.init(gpa, device.threads, panels, first, m.interface.items) else null;
    defer if (field) |*f| f.deinit(gpa);
    var gpu: ?Gpu = if (gpu_mod.wanted(device, panels.len)) Gpu.init(gpa, device, &potential, if (field) |*f| f else null) else null;
    defer if (gpu) |*e| e.deinit();
    var op: Operator = .{ .potential = &potential, .field = if (field) |*f| f else null, .gpu = if (gpu) |*e| e else null };

    const iterations = try columnsInto(gpa, &op, &m, options, columns, matrix, diag);
    // A junction is a capacitor from its conductor to the substrate, in
    // parallel with the field: at one volt it adds its own charge.
    for (columns, 0..) |column, slot| {
        for (junction, 0..) |farads, row| {
            if (std.mem.findScalar(u32, column, @intCast(row)) != null) matrix.value.items[row * width + slot] += farads;
        }
    }
    const square = width == n;
    const asymmetry = if (square) matrix.asymmetry() else 0.0;
    // Reciprocal only to the discretisation: report the symmetric part.
    // The tree's asymmetry is left in view, checked against its bound.
    if (stratified and square) {
        const v = matrix.value.items;
        for (0..n) |i| {
            for (i + 1..n) |j| {
                const mean = midpoint(v[i * n + j], v[j * n + i]);
                v[i * n + j] = mean;
                v[j * n + i] = mean;
            }
        }
    }
    return .{
        .tolerance = options.tolerance,
        .iterations = iterations,
        .asymmetry = asymmetry,
        .reciprocity = @max(options.tolerance, if (stratified) stratified_reciprocity else 0.0, if (far == .tree) tree_reciprocity else 0.0),
    };
}

/// Doubles `meshing.margin` until the change a further doubling makes at
/// the first level says the window's truncation is at most half of
/// `refinement.target`, at most `max_widen` times; returns that estimate.
/// `matrix` holds the first level at the window kept; `scratch` is
/// overwritten. A wider window the panel cap refuses keeps the last.
fn widenInto(gpa: Allocator, device: Device, problem: Problem, selected: []const u32, refinement: Refinement, meshing: *MeshOptions, matrix: *CapMatrix, scratch: *CapMatrix, diag: *Diagnostic) Error!f64 {
    const n = matrix.dim();
    var widened: u32 = 0;
    while (true) : (widened += 1) {
        var wider = meshing.*;
        wider.margin = meshing.margin * 2.0;
        _ = extractMeshedInto(gpa, device, problem, selected, wider, scratch, diag) catch |err| switch (err) {
            error.TooManyPanels => return std.math.inf(f64),
            else => |e| return e,
        };
        const tail = estimate_mod.windowTail(estimate_mod.change(matrix.value.items, scratch.value.items, n));
        if (tail <= refinement.target / 2.0 or widened == max_widen) return tail;
        meshing.* = wider;
        std.mem.swap(CapMatrix, matrix, scratch);
    }
}

/// One solve per column into a sized `CapMatrix`; returns the total
/// iteration count. A conductor's charge is its panels' total charge each
/// times the permittivity outside it in a stratified stack, where the
/// unknown is total charge; their plain sum otherwise (an area weight would
/// break reciprocity). Interface panels are held to zero, the continuity
/// their rows state. Zero initial guess, never a warm start: columns stay
/// independent.
fn columnsInto(gpa: Allocator, op: *Operator, m: *const mesh.Mesh, options: solve.Options, columns: []const []const u32, matrix: *CapMatrix, diag: *Diagnostic) Error!u32 {
    const n = m.conductor_net.items.len;
    const width = columns.len;
    const panels = m.panel.len;
    const stratified = m.interface.items.len > 0;
    const conductor = m.panel.items(.conductor);
    var ws: solve.Workspace = .empty;
    defer ws.deinit(gpa);
    const potential = try gpa.alloc(f64, panels);
    defer gpa.free(potential);
    const charge = try gpa.alloc(f64, panels);
    defer gpa.free(charge);
    const driven = try gpa.alloc(bool, n);
    defer gpa.free(driven);
    const conductors_end = m.conductor_start.items[n];
    var iterations: u32 = 0;
    for (columns, 0..) |column, slot| {
        @memset(driven, false);
        for (column) |c| driven[c] = true;
        // One volt on the driven conductors, ground on the rest, and zero on
        // every interface panel's continuity row.
        @memset(potential, 0.0);
        for (potential[0..conductors_end], conductor[0..conductors_end]) |*p, c| p.* = if (driven[c]) 1.0 else 0.0;
        @memset(charge, 0.0);
        const converged = try solve.refine(gpa, op, potential, options, charge, &ws, &diag.failure);
        assert(converged.residual <= options.tolerance);
        iterations +|= converged.iterations;
        for (0..n) |row| {
            const from = m.conductor_start.items[row];
            const to = m.conductor_start.items[row + 1];
            var total: f64 = 0.0;
            if (stratified) {
                for (charge[from..to], m.epsilon.items[from..to]) |q, eps| total += eps * q;
            } else {
                for (charge[from..to]) |q| total += q;
            }
            if (!std.math.isFinite(total)) {
                diag.failure = .{ .iterations = iterations };
                return error.NonFinite;
            }
            matrix.value.items[row * width + slot] = total;
        }
    }
    return iterations;
}

/// The mesh at `widen` times the finest stated length, coarsened until
/// `share` times the estimated panel count fits `cap`; refused past
/// `max_panels`.
fn meshFor(gpa: Allocator, problem: Problem, selected: []const u32, widen: i64, share: i128, cap: u32, grading: u8) Allocator.Error!MeshOptions {
    assert(widen >= 1 and share >= 1 and cap >= 1);
    const feature = finestFeature(problem.stack, problem.grid);
    const t: i128 = thickestLayer(problem.stack, problem.grid);
    var surface: i128 = 0;
    var reach: Bbox = .empty;
    for (selected) |net| {
        for (problem.nets.polysOf(net)) |poly| {
            if (!mesh.inField(problem.stack, problem.global, problem.store.polyLayer(poly))) continue;
            const box = problem.store.polyBbox(poly);
            reach = reach.merge(box);
            const w: i128 = @max(box.xhi - box.xlo, 0);
            const h: i128 = @max(box.yhi - box.ylo, 0);
            surface += 2 * (w * h + (w + h) * t);
        }
    }
    // Each dielectric interface is meshed across the selection's footprint.
    const interfaces = try interfaceCount(gpa, problem.stack);
    if (interfaces > 0) {
        const w: i128 = @max(reach.xhi - reach.xlo, 0);
        const h: i128 = @max(reach.yhi - reach.ylo, 0);
        surface += w * h * interfaces;
    }
    const edge = std.math.clamp(@max(feature *| widen, budgetEdge(surface *| share, cap)), 1, geom.max_abs_dbu);
    return .{ .max_edge = edge, .proximity_refine = edge, .max_panels = max_panels, .grading = grading };
}

/// The smallest length the stack states, in database units: every layer's
/// thickness and every positive interlayer gap. `unstated` if none.
fn finestFeature(stack: Stack, grid: Grid) i64 {
    const rows = @min(stack.thickness_nm.len, stack.height_nm.len);
    var finest = unstated;
    for (0..rows) |a| {
        finest = @min(finest, nmToDbu(stack.thickness_nm[a], grid));
        const ceiling = stack.height_nm[a] + stack.thickness_nm[a];
        // Both orders: the reversed pair's negative gap is dropped by `nmToDbu`.
        for (0..rows) |b| finest = @min(finest, nmToDbu(stack.height_nm[b] - ceiling, grid));
    }
    return finest;
}

/// The largest stated layer thickness, in database units, or zero.
fn thickestLayer(stack: Stack, grid: Grid) i64 {
    var thickest: i64 = 0;
    for (stack.thickness_nm) |nm| {
        const stated = nmToDbu(nm, grid);
        if (stated != unstated) thickest = @max(thickest, stated);
    }
    return thickest;
}

/// The finest edge whose estimated panel count fits `cap`:
/// `2 √(S / cap)` rounded up (proximity refinement may quarter a
/// panel).
fn budgetEdge(surface: i128, cap: u32) i64 {
    const area: f64 = @floatFromInt(surface);
    const edge = @ceil(2.0 * @sqrt(area / @as(f64, @floatFromInt(cap))));
    return std.math.clamp(saturate(edge), 1, geom.max_abs_dbu);
}

/// A stated length in nm as database units, rounded down (a mesh target, not
/// a deck limit), floored at one; `unstated` for a non-positive or NaN length.
fn nmToDbu(nm: f64, grid: Grid) i64 {
    if (!(nm > 0.0)) return unstated;
    const per_um: f64 = @floatFromInt(grid.dbu_per_um);
    return std.math.clamp(saturate(@floor(nm * per_um / 1_000.0)), 1, geom.max_abs_dbu);
}

/// Rust's saturating `f64 as i64`: NaN to 0, out of range to the ends.
fn saturate(v: f64) i64 {
    if (std.math.isNan(v)) return 0;
    if (v >= 0x1p63) return std.math.maxInt(i64);
    if (v <= -0x1p63) return std.math.minInt(i64);
    return @intFromFloat(v);
}

/// The interfaces the stack's profile has; 0 for a stack with a conflict
/// (the mesh refuses it).
fn interfaceCount(gpa: Allocator, stack: Stack) Allocator.Error!u32 {
    var profile: Profile = .empty;
    defer profile.deinit(gpa);
    var conflict: u16 = 0;
    profile.ofInto(gpa, stack, &conflict) catch |err| switch (err) {
        error.DielectricConflict => return 0,
        error.OutOfMemory => |e| return e,
    };
    return profile.interfaceCount();
}

fn sortedCopy(gpa: Allocator, selected: []const u32) Allocator.Error![]u32 {
    const order = try gpa.dupe(u32, selected);
    std.mem.sortUnstable(u32, order, {}, std.sort.asc(u32));
    return order;
}

fn orderU32(a: u32, b: u32) std.math.Order {
    return std.math.order(a, b);
}

/// Rust's `f64::midpoint` for values far from overflow, as capacitances are.
fn midpoint(a: f64, b: f64) f64 {
    return (a + b) / 2.0;
}
