//! The matched-group boards of the ERC-H2 constraint tests: transistor
//! units in columns 4 µm apart, each wired by met1 risers to one met2 track
//! per net, a group polygon on `grp`, and the extra shapes a case adds. In:
//! the units, the group box, the track labels. Out: a `Layout` in the
//! caller's arena.
//!
//! Contents:
//! - `pub const Unit = struct`, `pub const Box`, `pub const Extra = struct`, `pub const Board = struct`
//! - `pub const process`, `pub const a`, `pub const a_flipped`, `pub const b`, `pub const b_flipped`
//! - `pub fn rowGroup(n: i64) Box`, `pub fn layout(arena: Allocator, board: Board) !Layout`
//! - `pub fn deck(arena: Allocator, rows: []const u8) ![]const u8`
//! - `pub fn placed(arena: Allocator, out: *std.ArrayList(Fixture), f: Fixture, symmetries: []const Symmetry) !void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const fixture = @import("../fixture.zig");
const Layout = fixture.Layout;
const Fixture = fixture.Fixture;
const Symmetry = fixture.Symmetry;
const pc = @import("../ported_circuit.zig");
const rect = pc.rect;
const riser = pc.riser;

/// `pc.topo_process` with the group layer, and an active-area layer `od`
/// and a well `wellm` the circuit does not connect (the well check's).
pub const process = pc.topo_process ++
    \\layer grp = gds(40, 0)
    \\layer od = gds(41, 0)
    \\layer wellm = gds(42, 0)
    \\
;

/// A box `(xlo, ylo, xhi, yhi)` in nanometres.
pub const Box = [4]i64;

/// One transistor in column `col`: its gate, source and drain nets (the
/// source drawn at the lower end), its width, its channel along y when
/// `rotated`, moved by `(dx, dy)` and recognised by `marker`.
pub const Unit = struct {
    col: i64,
    nets: [3]usize,
    w: i64 = 1000,
    rotated: bool = false,
    dx: i64 = 0,
    dy: i64 = 0,
    marker: []const u8 = "mkn",
    /// Draw an `od` box over its diffusions and gate.
    od: bool = true,
};

/// A shape a case adds on a named layer.
pub const Extra = struct { layer: []const u8, box: Box };

/// One board: units, the group box, labels by net (empty for none),
/// extra shapes.
pub const Board = struct {
    units: []const Unit,
    group: Box,
    labels: []const []const u8 = &.{},
    extra: []const Extra = &.{},
};

/// Device A: gate on net 1, net 0 to net 3.
pub const a: [3]usize = .{ 1, 0, 3 };

/// Device A drawn with its ends swapped.
pub const a_flipped: [3]usize = .{ 1, 3, 0 };

/// Device B: gate on net 2, net 0 to net 3.
pub const b: [3]usize = .{ 2, 0, 3 };

/// Device B drawn with its ends swapped.
pub const b_flipped: [3]usize = .{ 2, 3, 0 };

/// Tracks drawn: nets 0 to 4.
const tracks: usize = 5;

/// The box of a group over columns `0 .. n - 1` of 1 µm units, centred on
/// their gates: x from -1 µm to 1 µm past the last gate's mirror image, y
/// -0.5 to 1.5 µm (gate centres at x `4000 k + 1100`, y 500).
pub fn rowGroup(n: i64) Box {
    assert(n >= 1);
    return .{ -1000, -500, (n - 1) * pc.pitch + 3200, 1500 };
}

/// The board drawn: each unit as `ported_topology`'s matched unit, tracks
/// from 2 µm left of the first column to 3 µm right of the last, labels at
/// the left end.
pub fn layout(arena: Allocator, board: Board) !Layout {
    var l: Layout = .{};
    var lo: i64 = 0;
    var hi: i64 = 0;
    for (board.units) |u| {
        const x0 = u.col * pc.pitch + u.dx;
        lo = @min(lo, x0);
        hi = @max(hi, x0);
        try unit(&l, arena, x0, u);
    }
    for (0..tracks) |net| {
        const ty = pc.trackY(net);
        try rect(&l, arena, "met2", .{ lo - 2000, ty, hi + 3000, ty + pc.track_h });
        if (net < board.labels.len and board.labels[net].len > 0) try l.label(arena, "m2txt", lo - 1900, ty + 200, board.labels[net]);
    }
    try rect(&l, arena, "grp", board.group);
    for (board.extra) |e| try rect(&l, arena, e.layer, e.box);
    assert(l.shapes.items.len > 0);
    return l;
}

/// `process` and the deck rows `rows`.
pub fn deck(arena: Allocator, rows: []const u8) ![]const u8 {
    return std.mem.concat(arena, u8, &.{ process, rows });
}

/// `f` under each of `symmetries`, the far ones moved off both axes.
pub fn placed(arena: Allocator, out: *std.ArrayList(Fixture), f: Fixture, symmetries: []const Symmetry) !void {
    assert(symmetries.len > 0);
    for (symmetries, 0..) |s, i| {
        const shift: i64 = if (i % 2 == 1) 987_654 else 0;
        try out.append(arena, try f.transformed(arena, s, shift, -shift));
    }
}

// ---- private ----

/// One unit with its lower-left diffusion corner at `(x0, dy)`.
fn unit(l: *Layout, arena: Allocator, x0: i64, u: Unit) !void {
    const g, const s, const d = u.nets;
    const y0 = u.dy;
    const w = u.w;
    if (u.rotated) {
        try rect(l, arena, "diff", .{ x0, y0, x0 + w, y0 + 1000 });
        try rect(l, arena, "diff", .{ x0, y0 + 1200, x0 + w, y0 + 2200 });
        try rect(l, arena, "poly", .{ x0 - 700, y0 + 1000, x0 + w, y0 + 1200 });
        try rect(l, arena, u.marker, .{ x0, y0 + 1000, x0 + w, y0 + 1200 });
        if (u.od) try rect(l, arena, "od", .{ x0, y0, x0 + w, y0 + 2200 });
        try riser(l, arena, x0 - 700, y0 + 1000, g);
        try riser(l, arena, x0 + 100, y0 + 400, s);
        try riser(l, arena, x0 + w - 300, y0 + 1600, d);
    } else {
        try rect(l, arena, "diff", .{ x0, y0, x0 + 1000, y0 + w });
        try rect(l, arena, "diff", .{ x0 + 1200, y0, x0 + 2200, y0 + w });
        try rect(l, arena, "poly", .{ x0 + 1000, y0, x0 + 1200, y0 + w + 600 });
        try rect(l, arena, u.marker, .{ x0 + 1000, y0, x0 + 1200, y0 + w });
        if (u.od) try rect(l, arena, "od", .{ x0, y0, x0 + 2200, y0 + w });
        try riser(l, arena, x0 + 400, y0 + 400, s);
        try riser(l, arena, x0 + 1600, y0 + 400, d);
        try riser(l, arena, x0 + 1000, y0 + w + 400, g);
    }
}
