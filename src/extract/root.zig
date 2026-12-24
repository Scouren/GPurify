//! extract: parasitic extraction, the resistance, capacitance and inductance a
//! layout adds to the circuit it draws. Only re-exports; extract's Gompute
//! kernel root. Ported from crates/extract/src/lib.rs.
//!
//! Nets come as check's per-polygon net column (`poly_net`, to `NetPolys`),
//! devices as plain columns (`device_region.Mos`), the process as plain
//! columns (`Stack`, `Vias`), so nothing here imports check. Two methods
//! write one `ParasiticNetwork` (Ω, fF, pH): `analytical`, closed forms
//! over every net (Weste & Harris ch. 6: `Rs·L/W` per region, `Rcut/n` per
//! via array, `Ca·A + Cf·P` to ground, lateral `ε₀εr·t·L/S`, interlayer
//! `ε₀εr·A/d`); and `quasistatic`, a field solve of named nets laid over it.
//! The pex spine then adds device-region, TSV, substrate and fill effects
//! and `reduce`s to the deck's extraction type; `compare` qualifies one
//! extraction against another, `spef`/`dspf` read another tool's.
//!
//! Known gaps, so a number reads for what it is: analytical R chains a
//! net's regions in layer order, not along the current path, and a region
//! reads as the rectangle of its area and perimeter; analytical coupling is
//! plates and the closed forms of long wires' fringe between rectangles
//! (plates alone between facing 45-degree edges), and only where no metal is
//! between them, without line ends, corners, crossings or second neighbours
//! (docs, PEX-003); a layer
//! with an edge off a multiple of 45 degrees is refused, and the field
//! solves, inductance and Liberty still refuse a 45-degree one; dielectric interfaces in the field solve are windowed and
//! horizontal only; a junction (height 0) is closed form; only selected
//! nets are in the field; inductance resolves crowding to a four-cell grid
//! and one frequency (1 MHz, no skin effect). An undescribed layer is
//! refused by both methods, never read as a perfect wire.
//!
//! Contents:
//! - `Stack`, `Vias`, `none`, `isGlobal` (stack.zig)
//! - `NetPolys` (net_polys.zig)
//! - `conductor`: `Regions`
//! - `trapezoid`: a 45-degree region's slab trapezoids, `Slopes`, `Trap`, `Edge` (trapezoid.zig)
//! - `cholesky`: `factorInPlace`, `solveInPlace`
//! - `solve`: GMRES and refinement (field/solve.zig)
//! - `mesh`: `Mesh`, `MeshOptions`, `buildInto` (field/mesh.zig)
//! - `panel`: `Panel`, `Panels`, `Axis`, `Ref` (field/panel.zig)
//! - `capacitance`: `CapMatrix`, `Accuracy`, `extractInto`, ... (field/capacitance.zig)
//! - `matvec`, `dielectric`: the row kernels and their host operators; `NearPairs` (field/near.zig)
//! - `tree`: the potential rows' far field by cell expansions (field/tree.zig)
//! - `estimate`: the field solve's error estimate between refinement levels (field/estimate.zig)
//! - `window`: one net's row from a window of the layout, `netsInto`, `rowInto` (field/window.zig)
//! - `gpu`: `Gpu`, the row kernels' host GPU path (field/gpu.zig)
//! - `filament`: partial-inductance integrals (field/filament.zig)
//! - `henry`: `InductMatrix`, `extractInductanceInto` (field/henry/root.zig)
//! - `frw`: the floating-random-walk capacitance solve, `solveInto`, `extractInto` (field/frw/root.zig)
//! - `network`: `ParasiticNetwork`, `NodeId`, `Kind` (network.zig)
//! - `quasistatic`: `extractInto`, `extractInductanceInto`, `overlay` (quasistatic.zig)
//! - `compare`: `Comparison`, `Metric`, `Errors`, `errors`, `compareInto` (compare.zig)
//! - `foreign`: `Read`, `Error`, `Diagnostic` (foreign.zig); `spef.readInto`, `spef.rnet` (spef/), `dspf.readInto`
//! - `fill`: `Treatment`, `Fill`, `treat`, `max_dense`, `inFieldInto`, `dropBetween`, `reduceMatrix` (fill/root.zig)
//! - `tsv`: `Tsv`, `Depletion`, `linerCapacitanceFf`, `depletionRadiusUm`, `capacitanceFf`, `cylindersFf`, `cutLawsInto`, `addInto` (tsv.zig)
//! - `bond_stack`: `Side`, `Joined`, `joinInto`, two dies' stacks joined at a face-to-face bond (bond_stack.zig)
//! - `process`: `Effects`, `Layer`, `Via`, `Profile`, `Colour`, `Density`, `Clamps`, the tables (process/root.zig)
//! - `capacitors`: `Capacitors`, `Own`, `keepClosedForm`, where a coupling is a device's (capacitors.zig)
//! - `device_region`: `Mos`, `addInto` (device_region.zig)
//! - `substrate`: `Profile`, `Admittance`, `linesInto`, `admittanceInto`, `addInto` (substrate/root.zig)
//! - `resist`: region resistance along the current path and by mesh (resist/root.zig)
//! - `reduce`: `reduce` (reduce.zig)
//! - `one_node`: `Bare`, `settle` (one_node.zig)
//! - `admittance`: `Graph`, `mul`, `reciprocal`, node elimination (admittance.zig)
//! - `elimination`: `reduce`, `replay`, `groundCouplings`, `max_degree` (elimination.zig)
//! - `pi_model`: `Pi`, `piOf`, `elmoreFs` (pi_model.zig)
//! - `select`: `keepNetsInto`, a network kept to some nets (select.zig)
//! - `closed_form`: the Weste & Harris closed forms, `couplingCapacitance`, ... (closed_form.zig)
//! - `wire_fringe`: a wire side's fringe and coupling over the metal around it (wire_fringe.zig)
//! - `scale`: `Factors`, `scale`, what-if RC scaling (scale.zig)
//! - `gpdb`: `Database`, `readInto`, the multi-corner parasitic database read back (gpdb.zig)
//! - `analytical`: `Problem`, `Error`, `Refusal`, `extractInto`, `nodeRectsInto` (analytical.zig)
//! - `pattern`: pattern capacitance tables, their characterisation and lookup (pattern/root.zig)

const stack = @import("stack.zig");
pub const conductor = @import("conductor.zig");
pub const trapezoid = @import("trapezoid.zig");
pub const cholesky = @import("cholesky.zig");
pub const solve = @import("field/solve.zig");
pub const mesh = @import("field/mesh.zig");
pub const panel = @import("field/panel.zig");
pub const capacitance = @import("field/capacitance.zig");
pub const matvec = @import("field/matvec.zig");
pub const dielectric = @import("field/dielectric.zig");
pub const tree = @import("field/tree.zig");
pub const estimate = @import("field/estimate.zig");
pub const window = @import("field/window.zig");
pub const gpu = @import("field/gpu.zig");
pub const filament = @import("field/filament.zig");
pub const henry = @import("field/henry/root.zig");
pub const frw = @import("field/frw/root.zig");
pub const network = @import("network.zig");
pub const quasistatic = @import("quasistatic.zig");
pub const analytical = @import("analytical.zig");
/// The closed forms the analytical extraction prices R and C by.
pub const closed_form = @import("closed_form.zig");
pub const wire_fringe = @import("wire_fringe.zig");
/// Pattern capacitance tables (P01, P02).
pub const pattern = @import("pattern/root.zig");
pub const reduce = @import("reduce.zig");
pub const one_node = @import("one_node.zig");
pub const admittance = @import("admittance.zig");
pub const elimination = @import("elimination.zig");
pub const pi_model = @import("pi_model.zig");
/// A network kept to some of its nets (P34).
pub const select = @import("select.zig");
/// What-if RC scaling (P38).
pub const scale = @import("scale.zig");
/// The GPDB reader (P40).
pub const gpdb = @import("gpdb.zig");
pub const compare = @import("compare.zig");
pub const foreign = @import("foreign.zig");
pub const spef = @import("spef/root.zig");
pub const dspf = @import("dspf.zig");
pub const fill = @import("fill/root.zig");
pub const tsv = @import("tsv.zig");
/// Two dies' stacks joined face to face (PEX-015).
pub const bond_stack = @import("bond_stack.zig");
pub const process = @import("process/root.zig");
/// Where two plates' coupling is a recognised capacitor's.
pub const capacitors = @import("capacitors.zig");
pub const device_region = @import("device_region.zig");
pub const substrate = @import("substrate/root.zig");
pub const resist = @import("resist/root.zig");
pub const NetPolys = @import("net_polys.zig").NetPolys;
pub const NearPairs = @import("field/near.zig").NearPairs;

pub const Stack = stack.Stack;
pub const Vias = stack.Vias;
pub const none = stack.none;
pub const isGlobal = stack.isGlobal;

// The device compile reads only this root's comptime blocks: name every
// kernel-owning file here.
comptime {
    _ = matvec;
    _ = dielectric;
}

// ---- tests ----

test {
    _ = stack;
    _ = conductor;
    _ = cholesky;
    _ = solve;
    _ = mesh;
    _ = capacitance;
    _ = matvec;
    _ = dielectric;
    _ = tree;
    _ = estimate;
    _ = window;
    _ = gpu;
    _ = filament;
    _ = henry;
    _ = frw;
    _ = network;
    _ = quasistatic;
    _ = analytical;
    _ = pattern;
    _ = reduce;
    _ = one_node;
    _ = admittance;
    _ = elimination;
    _ = pi_model;
    _ = select;
    _ = scale;
    _ = gpdb;
    _ = compare;
    _ = foreign;
    _ = spef;
    _ = dspf;
    _ = fill;
    _ = tsv;
    _ = bond_stack;
    _ = process;
    _ = device_region;
    _ = substrate;
    _ = resist;
    _ = @import("closed_form.zig");
    _ = @import("joins.zig");
    _ = @import("lateral.zig");
    _ = @import("overlap.zig");
    _ = @import("rects.zig");
    _ = @import("net_polys.zig");
    _ = @import("field/morton.zig");
    _ = @import("field/faces.zig");
    _ = @import("field/profile.zig");
    _ = @import("field/integrals.zig");
    _ = @import("field/near.zig");
    _ = @import("field/rows.zig");
    _ = @import("field/lanes.zig");
}
