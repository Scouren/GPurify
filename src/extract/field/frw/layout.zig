//! A layout's selected nets as a walk `Scene`. In: the boundary-element
//! solve's `Problem` (store, nets, global layers, stack, grid) and the
//! selected nets. Out: one conductor per net, in selection order, each its
//! regions' disjoint rectangles (conductor.zig, the closed forms' merge)
//! extruded from the layer's height through its thickness; the stack's
//! dielectric profile (profile.zig) as the scene's bands; the enclosure the
//! boundary-element solve models where it can be matched exactly.
//!
//! In a uniform stack that is open space over a grounded plane at height
//! 0, the substrate, as the boundary-element solve images it: the same
//! problem, so the two agree within their errors. A layered stack cannot be
//! open (scene.zig), so the scene is a window: the selection's footprint
//! grown by `profile.margin` times its highest top on each side and above,
//! a grounded floor (the substrate), reflecting sides and ceiling, so the
//! field beyond the window is the mirror image of the field inside it. The
//! boundary-element solve meshes each interface over a window of the same
//! reach and drops the polarisation beyond it, so the two models differ by
//! what lies past that reach. A shape at height 0 is a junction, in
//! neither solve's field (capacitance.zig); one on a global layer carries no
//! parasitics. Only the selected nets are conductors, as in that solve.
//!
//! Contents:
//! - `pub const Error = error{ EmptyConductor, MissingThickness, InvalidGeometry, DielectricConflict } || Allocator.Error`
//! - `pub fn sceneInto(gpa: Allocator, problem: Problem, selected: []const u32, profile: *Profile, out: *Scene, refused: *LayerId) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const Problem = @import("../capacitance.zig").Problem;
const mesh = @import("../mesh.zig");
const profile_mod = @import("../profile.zig");
const Profile = profile_mod.Profile;
const Regions = @import("../../conductor.zig").Regions;
const scene_mod = @import("scene.zig");
const Scene = scene_mod.Scene;

/// `EmptyConductor`: a selected net has no shape in the field (none at
/// all, or only junctions and global shapes). `MissingThickness`: a layer
/// in the field has no positive thickness, finite height and permittivity.
/// `InvalidGeometry`: a layer's shapes are not simple rectilinear rings.
/// `DielectricConflict`: two rows at one height state different
/// dielectrics. `refused` names the layer where one applies.
pub const Error = error{ EmptyConductor, MissingThickness, InvalidGeometry, DielectricConflict } || Allocator.Error;

/// Builds `selected`'s scene into `out` (cleared of boxes), its bands
/// pointing into `profile` (the caller keeps it alive as long as `out`).
pub fn sceneInto(gpa: Allocator, problem: Problem, selected: []const u32, profile: *Profile, out: *Scene, refused: *LayerId) Error!void {
    assert(selected.len < std.math.maxInt(u32));
    for (&out.lo, &out.hi) |*l, *h| {
        l.clearRetainingCapacity();
        h.clearRetainingCapacity();
    }
    out.owner.clearRetainingCapacity();
    out.conductors = 0;
    var conflict: u16 = 0;
    profile.ofInto(gpa, problem.stack, &conflict) catch |err| {
        if (err == error.DielectricConflict) refused.* = @fromBackingInt(conflict);
        return err;
    };
    const layers = problem.store.layerCount();
    const keep = try gpa.alloc(bool, layers);
    defer gpa.free(keep);
    for (keep, 0..) |*k, l| k.* = mesh.inField(problem.stack, problem.global, @fromBackingInt(@intCast(l)));
    // One database unit, in metres.
    const metre = 1e-6 / @as(f64, @floatFromInt(problem.grid.dbu_per_um));
    var regions: Regions = .empty;
    defer regions.deinit(gpa);
    var top: f64 = 0.0;
    for (selected, 0..) |net, conductor| {
        const first = regions.len();
        if (try regions.pushNet(gpa, problem.store, problem.nets.polysOf(net), net, keep, .rectilinear)) |bad| {
            refused.* = bad;
            return error.InvalidGeometry;
        }
        if (regions.len() == first) return error.EmptyConductor;
        for (first..regions.len()) |region| {
            const layer = regions.layer.items[region];
            const z = extrusion(problem, layer) orelse {
                refused.* = layer;
                return error.MissingThickness;
            };
            top = @max(top, z[1]);
            for (regions.rectsOf(@intCast(region))) |r| {
                const lo: [3]f64 = .{ @as(f64, @floatFromInt(r.xlo)) * metre, @as(f64, @floatFromInt(r.ylo)) * metre, z[0] };
                const hi: [3]f64 = .{ @as(f64, @floatFromInt(r.xhi)) * metre, @as(f64, @floatFromInt(r.yhi)) * metre, z[1] };
                try out.addBox(gpa, @intCast(conductor), lo, hi);
            }
        }
    }
    out.conductors = @intCast(selected.len);
    out.band_start = profile.start.items;
    out.band_epsilon = profile.epsilon.items;
    if (!profile.isLayered()) {
        out.enclosure = .{ .open = .{ .ground_plane = true } };
        return;
    }
    var lo: [3]f64 = @splat(std.math.inf(f64));
    var hi: [3]f64 = @splat(-std.math.inf(f64));
    for (0..out.boxCount()) |b| for (0..3) |a| {
        lo[a] = @min(lo[a], out.lo[a].items[b]);
        hi[a] = @max(hi[a], out.hi[a].items[b]);
    };
    const reach = profile_mod.margin * top;
    out.enclosure = .{ .box = .{
        .lo = .{ lo[0] - reach, lo[1] - reach, 0.0 },
        .hi = .{ hi[0] + reach, hi[1] + reach, top + reach },
        .wall = .{ .{ .reflect, .reflect }, .{ .reflect, .reflect }, .{ .ground, .reflect } },
    } };
    assert(top > 0.0);
}

// ---- private ----

/// `layer`'s bottom and top in metres, or null without a positive
/// thickness, a finite height and a positive permittivity (as mesh.zig
/// extrudes).
fn extrusion(problem: Problem, layer: LayerId) ?[2]f64 {
    const row = @backingInt(layer);
    const stack = problem.stack;
    if (row >= @min(stack.thickness_nm.len, stack.height_nm.len, stack.dielectric_k.len)) return null;
    const thickness = stack.thickness_nm[row];
    const height = stack.height_nm[row];
    if (!(thickness > 0.0) or !std.math.isFinite(height) or !(stack.dielectric_k[row] > 0.0)) return null;
    return .{ height * 1e-9, (height + thickness) * 1e-9 };
}
