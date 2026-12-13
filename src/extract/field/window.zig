//! One net's capacitance from a window of the layout: the net and every net
//! with a field-meshed shape within `halo` of the net's bounding box,
//! solved together, the rest of the layout left out. In: the problem, the
//! net, the halo. Out: the net's row of the Maxwell matrix over the
//! window's nets (by reciprocity its column: one solve, the net at one volt).
//!
//! What it leaves out is the field of the nets past the halo: a conductor
//! left out neither draws charge from the net nor screens it, so the net's
//! own capacitance reads low by about its coupling to them and its coupling
//! to the window's nets high by what the left-out conductors would have
//! screened. tests/extract/capacitance/window.zig measures the error
//! against the untiled solve as the halo grows; tiling a whole layout by
//! such windows is the tiling engine's.
//!
//! Contents:
//! - `pub fn netsInto(gpa: Allocator, problem: Problem, net: u32, halo: Dbu, out: *std.ArrayList(u32)) Allocator.Error!void`
//! - `pub fn rowInto(gpa: Allocator, device: Device, problem: Problem, net: u32, halo: Dbu, meshing: ?MeshOptions, row: *CapMatrix, diag: *Diagnostic) Error!u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const Device = geom.Device;
const capacitance = @import("capacitance.zig");
const CapMatrix = capacitance.CapMatrix;
const Diagnostic = capacitance.Diagnostic;
const Error = capacitance.Error;
const Problem = capacitance.Problem;
const mesh = @import("mesh.zig");
const MeshOptions = mesh.MeshOptions;

/// `net`, then every other net with a field-meshed shape whose bounding box
/// comes within `halo` of `net`'s on both axes, ascending, into `out` (cleared). A net
/// with no field-meshed shape has nothing to reach and stands alone.
pub fn netsInto(gpa: Allocator, problem: Problem, net: u32, halo: Dbu, out: *std.ArrayList(u32)) Allocator.Error!void {
    assert(halo >= 0);
    out.clearRetainingCapacity();
    try out.append(gpa, net);
    const reach = boxOf(problem, net) orelse return;
    const nets: u32 = @intCast(problem.nets.start.items.len -| 1);
    for (0..nets) |other| {
        if (other == net) continue;
        for (problem.nets.polysOf(@intCast(other))) |poly| {
            if (!mesh.inField(problem.stack, problem.global, problem.store.polyLayer(poly))) continue;
            if (reach.within(problem.store.polyBbox(poly), halo)) {
                try out.append(gpa, @intCast(other));
                break;
            }
        }
    }
    std.mem.sortUnstable(u32, out.items[1..], {}, std.sort.asc(u32));
    assert(out.items[0] == net);
}

/// `net`'s row over its window's nets (`netsInto`) into `row`: one column,
/// `row.net` the window's nets ascending, the net's own entry its
/// capacitance. `meshing` null meshes at `capacitance.meshOptions` of the
/// window. Returns the GMRES iterations. Errors as
/// `capacitance.extractColumnsInto`.
pub fn rowInto(gpa: Allocator, device: Device, problem: Problem, net: u32, halo: Dbu, meshing: ?MeshOptions, row: *CapMatrix, diag: *Diagnostic) Error!u32 {
    var nets: std.ArrayList(u32) = .empty;
    defer nets.deinit(gpa);
    try netsInto(gpa, problem, net, halo, &nets);
    const options = meshing orelse try capacitance.meshOptions(gpa, problem, nets.items);
    const driven = [_][]const u32{&.{net}};
    const iterations = try capacitance.extractColumnsInto(gpa, device, problem, nets.items, &driven, options, .default, row, diag);
    assert(row.value.items.len == nets.items.len);
    return iterations;
}

// ---- private ----

/// The bounding box of `net`'s field-meshed shapes; null for none.
fn boxOf(problem: Problem, net: u32) ?Bbox {
    var box: ?Bbox = null;
    for (problem.nets.polysOf(net)) |poly| {
        if (!mesh.inField(problem.stack, problem.global, problem.store.polyLayer(poly))) continue;
        const b = problem.store.polyBbox(poly);
        box = if (box) |a| a.merge(b) else b;
    }
    return box;
}
