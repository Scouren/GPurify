//! The stack of two dies bonded face to face, as one field-solve region
//! (catalog PEX-015). In: each die's stack, its row count, and the height
//! of its face (the bond plane in its own frame: its face layer's top).
//! Out: one `Stack` holding die `a`'s rows (ids unchanged), then die `b`'s
//! (ids moved by `a.rows`) turned over above the bond plane, a row at the
//! top for a grounded plate standing for `b`'s substrate, and one row per
//! band of the joined dielectric that states it and nothing else.
//!
//! The bond plane is where the two faces' tops meet, `zb = a.face_nm`;
//! or, with a `Gap` of height `g` (the pillars between them), `b`'s face
//! lies `g` above it and the gap holds the gap's dielectric. `b`'s
//! substrate lies at `Z = a.face_nm + g + b.face_nm`, and a row of `b`
//! at height `h`, thickness `t`, lies at `Z − h − t`. A row is kept when it
//! is meshable and lies on its own side of the bond (its top at or
//! under its face); `b`'s rows on its substrate (height 0, junctions in
//! `b`'s plane) are left to `b`'s own extraction. A row not kept has no
//! height (NaN) and no thickness, so the solve neither meshes nor measures
//! it. The dielectric is `a`'s up to the bond plane and `b`'s, turned
//! over, above it or the gap; every kept row states the permittivity just above its
//! height in that profile, so no row contradicts another. The plate row is
//! as thick as the thickest kept row, so it sets no new mesh length.
//!
//! Contents:
//! - `pub const Side = struct { stack: Stack, rows: u16, face_nm: f64 }`, `pub const Gap = struct { height_nm: f64, k: f64 }`
//! - `pub const Joined = struct { stack: Stack, plate: LayerId, top_nm: f64 }`, `Joined.kept(j, layer: LayerId) bool`
//! - `pub const Error = error{ DielectricConflict, NoDielectric, TooManyRows } || Allocator.Error`
//! - `pub fn joinInto(arena: Allocator, a: Side, b: Side, gap: ?Gap, out: *Joined) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const stack_mod = @import("stack.zig");
const Stack = stack_mod.Stack;
const Profile = @import("field/profile.zig").Profile;

/// One die of the pair: its stack, how many layer ids it has (its rows,
/// stated or not), and its face layer's top above its substrate, nm.
pub const Side = struct { stack: Stack, rows: u16, face_nm: f64 };

/// What lies between the two faces: its height, nm, and permittivity, both
/// positive.
pub const Gap = struct { height_nm: f64, k: f64 };

/// The joined stack, its plate's row, and the plate's bottom (`Z`), nm.
pub const Joined = struct {
    stack: Stack,
    plate: LayerId,
    top_nm: f64,

    /// Whether `layer` (a joined id) is a kept row of either die.
    pub fn kept(j: Joined, layer: LayerId) bool {
        const row = @backingInt(layer);
        return row < @backingInt(j.plate) and std.math.isFinite(j.stack.height_nm[row]);
    }
};

/// `DielectricConflict`: a die's own rows disagree at one height.
/// `NoDielectric`: a die states no dielectric. `TooManyRows`: the joined
/// rows pass a layer id.
pub const Error = error{ DielectricConflict, NoDielectric, TooManyRows } || Allocator.Error;

/// `Profile`'s one-height tolerance, 1e-12 m, in nanometres.
const same_nm: f64 = 1e-3;

/// `a` and `b` joined into `out`, `gap` between their faces (null: they
/// meet), every column in `arena`. Asserts the faces and the gap positive
/// and finite.
pub fn joinInto(arena: Allocator, a: Side, b: Side, gap: ?Gap, out: *Joined) Error!void {
    assert(a.face_nm > 0.0 and std.math.isFinite(a.face_nm));
    assert(b.face_nm > 0.0 and std.math.isFinite(b.face_nm));
    const zb = a.face_nm;
    if (gap) |g| assert(g.height_nm > 0.0 and std.math.isFinite(g.height_nm) and g.k > 0.0 and std.math.isFinite(g.k));
    const gap_nm = if (gap) |g| g.height_nm else 0.0;
    const top = a.face_nm + gap_nm + b.face_nm;
    var pa: Profile = .empty;
    defer pa.deinit(arena);
    var pb: Profile = .empty;
    defer pb.deinit(arena);
    try profileOf(arena, a.stack, &pa);
    try profileOf(arena, b.stack, &pb);
    // The joined bands, ascending: a's under the bond plane, b's over it.
    var start: std.ArrayList(f64) = .empty;
    var eps: std.ArrayList(f64) = .empty;
    try band(arena, &start, &eps, 0.0, pa.above(0.0));
    for (0..pa.interfaceCount()) |k| {
        const i = pa.interface(@intCast(k));
        if (i.z * 1e9 < zb) try band(arena, &start, &eps, i.z * 1e9, i.above);
    }
    if (gap) |g| try band(arena, &start, &eps, zb, g.k);
    try band(arena, &start, &eps, zb + gap_nm, pb.below(b.face_nm * 1e-9));
    var k = pb.interfaceCount();
    while (k > 0) {
        k -= 1;
        const i = pb.interface(k);
        if (i.z * 1e9 < b.face_nm) try band(arena, &start, &eps, top - i.z * 1e9, i.below);
    }
    const rows = @as(usize, a.rows) + b.rows + 1 + start.items.len;
    if (rows > std.math.maxInt(u16)) return error.TooManyRows;
    const columns = [_][]f64{ try arena.alloc(f64, rows), try arena.alloc(f64, rows), try arena.alloc(f64, rows), try arena.alloc(f64, rows), try arena.alloc(f64, rows), try arena.alloc(f64, rows) };
    const thickness, const height, const sheet, const area, const fringe, const k_col = columns;
    for (columns[2..5]) |c| @memset(c, 0.0);
    @memset(thickness, 0.0);
    @memset(height, std.math.nan(f64));
    @memset(k_col, 0.0);
    var thickest: f64 = 0.0;
    for (0..a.rows) |row| if (keptRow(a.stack, row, a.face_nm, true)) {
        thickness[row] = a.stack.thickness_nm[row];
        height[row] = a.stack.height_nm[row];
        k_col[row] = at(start.items, eps.items, height[row]);
        sheet[row] = stack_mod.value(a.stack.sheet_res_ohm_sq, row);
        area[row] = stack_mod.value(a.stack.area_cap_af_um2, row);
        fringe[row] = stack_mod.value(a.stack.fringe_cap_af_um, row);
        thickest = @max(thickest, thickness[row]);
    };
    for (0..b.rows) |row| if (keptRow(b.stack, row, b.face_nm, false)) {
        const r = a.rows + row;
        thickness[r] = b.stack.thickness_nm[row];
        height[r] = top - b.stack.height_nm[row] - thickness[r];
        k_col[r] = at(start.items, eps.items, height[r]);
        sheet[r] = stack_mod.value(b.stack.sheet_res_ohm_sq, row);
        thickest = @max(thickest, thickness[r]);
    };
    const plate = a.rows + b.rows;
    thickness[plate] = if (thickest > 0.0) thickest else b.face_nm;
    height[plate] = top;
    k_col[plate] = at(start.items, eps.items, top);
    for (start.items, eps.items, @as(usize, plate) + 1..) |s, e, r| {
        height[r] = s;
        k_col[r] = e;
    }
    out.* = .{
        .stack = .{ .thickness_nm = thickness, .height_nm = height, .sheet_res_ohm_sq = sheet, .area_cap_af_um2 = area, .fringe_cap_af_um = fringe, .dielectric_k = k_col },
        .plate = @fromBackingInt(@as(u16, @intCast(plate))),
        .top_nm = top,
    };
}

// ---- private ----

fn profileOf(arena: Allocator, stack: Stack, out: *Profile) Error!void {
    var conflict: u16 = 0;
    out.ofInto(arena, stack, &conflict) catch |err| switch (err) {
        error.DielectricConflict => return error.DielectricConflict,
        error.OutOfMemory => return error.OutOfMemory,
    };
    if (out.epsilon.items.len == 0) return error.NoDielectric;
}

/// Appends a band starting at `z` nm unless it continues the last one.
fn band(arena: Allocator, start: *std.ArrayList(f64), eps: *std.ArrayList(f64), z: f64, e: f64) Allocator.Error!void {
    assert(start.items.len == 0 or z >= start.items[start.items.len - 1]);
    if (eps.items.len > 0 and eps.items[eps.items.len - 1] == e) return;
    try start.append(arena, z);
    try eps.append(arena, e);
}

/// The permittivity just above `z` in the joined bands: a band starting
/// within `same_nm` of `z` counts as starting at it, as `Profile` reads the
/// joined stack back (a turned-over height is `top − z` in floating point).
fn at(start: []const f64, eps: []const f64, z: f64) f64 {
    assert(start.len == eps.len and start.len > 0);
    var i: usize = 0;
    while (i + 1 < start.len and start[i + 1] <= z + same_nm) i += 1;
    return eps[i];
}

/// A row the solve could mesh, on its own side of its face; on `b`'s side
/// (`on_substrate` false) not in its substrate's plane.
fn keptRow(stack: Stack, row: usize, face_nm: f64, on_substrate: bool) bool {
    const t = stack_mod.value(stack.thickness_nm, row);
    const h = stack_mod.value(stack.height_nm, row);
    const k = stack_mod.value(stack.dielectric_k, row);
    if (!(t > 0.0) or !std.math.isFinite(t) or !std.math.isFinite(h) or !(k > 0.0)) return false;
    if (!on_substrate and !(h > 0.0)) return false;
    return h + t <= face_nm * (1.0 + 1e-12);
}

// ---- tests ----

test "a joined stack turns b over above the bond plane and keeps each die's dielectric" {
    // Oracle: model. The joined profile, read back by the solver's own
    // `Profile`, equals `a`'s at every height under the bond plane and
    // `b`'s at the mirrored height `Z − z` above it, sampled between every
    // boundary; a kept row of `b` at `h`, `t` lies at `Z − h − t`; a row
    // over its face and `b`'s junction row are dropped.
    const a_stack: Stack = .{ .thickness_nm = &.{ 100, 200, 300, 50 }, .height_nm = &.{ 0, 500, 1_000, 2_000 }, .sheet_res_ohm_sq = &.{}, .area_cap_af_um2 = &.{}, .fringe_cap_af_um = &.{}, .dielectric_k = &.{ 3.9, 3.9, 2.7, 7.0 } };
    const b_stack: Stack = .{ .thickness_nm = &.{ 100, 250, 400 }, .height_nm = &.{ 0, 300, 900 }, .sheet_res_ohm_sq = &.{}, .area_cap_af_um2 = &.{}, .fringe_cap_af_um = &.{}, .dielectric_k = &.{ 4.2, 3.0, 2.5 }, .side_k = &.{ 0, 5.0, 0 } };
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var j: Joined = undefined;
    try joinInto(arena, .{ .stack = a_stack, .rows = 4, .face_nm = 1_300 }, .{ .stack = b_stack, .rows = 3, .face_nm = 1_300 }, null, &j);
    try std.testing.expectEqual(2_600.0, j.top_nm);
    // a's row 3 sits over its face; b's row 0 is its junction.
    for ([_]u16{ 0, 1, 2, 5, 6 }) |l| try std.testing.expect(j.kept(@fromBackingInt(l)));
    for ([_]u16{ 3, 4 }) |l| try std.testing.expect(!j.kept(@fromBackingInt(l)));
    try std.testing.expectEqual(2_600.0 - 300.0 - 250.0, j.stack.height_nm[5]);
    try std.testing.expectEqual(2_600.0 - 900.0 - 400.0, j.stack.height_nm[6]);
    var pj: Profile = .empty;
    defer pj.deinit(arena);
    var pa: Profile = .empty;
    defer pa.deinit(arena);
    var pb: Profile = .empty;
    defer pb.deinit(arena);
    var conflict: u16 = 0;
    try pj.ofInto(arena, j.stack, &conflict);
    try pa.ofInto(arena, a_stack, &conflict);
    try pb.ofInto(arena, b_stack, &conflict);
    var z: f64 = 5.0;
    while (z < 2_600.0) : (z += 10.0) {
        const want = if (z < 1_300.0) pa.above(z * 1e-9) else pb.above((2_600.0 - z) * 1e-9);
        try std.testing.expectEqual(want, pj.above(z * 1e-9));
    }
}

test "a gap lifts b by its height and holds its own dielectric" {
    // Oracle: model. With a gap of 400 nm and permittivity 3.3 between the
    // faces, the profile read back is `a`'s under 1300 nm, the gap's up to
    // 1700 nm and `b`'s at `Z − z` above, `Z = 1300 + 400 + 1300`; a row of
    // `b` lies 400 nm above where it lies with no gap.
    const a_stack: Stack = .{ .thickness_nm = &.{ 200, 300 }, .height_nm = &.{ 500, 1_000 }, .sheet_res_ohm_sq = &.{}, .area_cap_af_um2 = &.{}, .fringe_cap_af_um = &.{}, .dielectric_k = &.{ 3.9, 2.7 } };
    const b_stack: Stack = .{ .thickness_nm = &.{ 250, 400 }, .height_nm = &.{ 300, 900 }, .sheet_res_ohm_sq = &.{}, .area_cap_af_um2 = &.{}, .fringe_cap_af_um = &.{}, .dielectric_k = &.{ 4.2, 2.5 } };
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var j: Joined = undefined;
    try joinInto(arena, .{ .stack = a_stack, .rows = 2, .face_nm = 1_300 }, .{ .stack = b_stack, .rows = 2, .face_nm = 1_300 }, .{ .height_nm = 400, .k = 3.3 }, &j);
    try std.testing.expectEqual(3_000.0, j.top_nm);
    try std.testing.expectEqual(3_000.0 - 300.0 - 250.0, j.stack.height_nm[2]);
    try std.testing.expectEqual(3_000.0 - 900.0 - 400.0, j.stack.height_nm[3]);
    var pj: Profile = .empty;
    var pa: Profile = .empty;
    var pb: Profile = .empty;
    var conflict: u16 = 0;
    try pj.ofInto(arena, j.stack, &conflict);
    try pa.ofInto(arena, a_stack, &conflict);
    try pb.ofInto(arena, b_stack, &conflict);
    var z: f64 = 5.0;
    while (z < 3_000.0) : (z += 10.0) {
        const want = if (z < 1_300.0) pa.above(z * 1e-9) else if (z < 1_700.0) 3.3 else pb.above((3_000.0 - z) * 1e-9);
        try std.testing.expectEqual(want, pj.above(z * 1e-9));
    }
}

test "a joined stack refuses a die with no dielectric" {
    // Oracle: spec example: a stack stating no permittivity has no field.
    const none: Stack = .{ .thickness_nm = &.{100}, .height_nm = &.{500}, .sheet_res_ohm_sq = &.{}, .area_cap_af_um2 = &.{}, .fringe_cap_af_um = &.{}, .dielectric_k = &.{0} };
    const some: Stack = .{ .thickness_nm = &.{100}, .height_nm = &.{500}, .sheet_res_ohm_sq = &.{}, .area_cap_af_um2 = &.{}, .fringe_cap_af_um = &.{}, .dielectric_k = &.{3.9} };
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var j: Joined = undefined;
    try std.testing.expectError(error.NoDielectric, joinInto(arena_state.allocator(), .{ .stack = some, .rows = 1, .face_nm = 600 }, .{ .stack = none, .rows = 1, .face_nm = 600 }, null, &j));
}
