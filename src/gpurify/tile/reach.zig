//! Which DRC kinds a tiled run checks tile by tile, and how far each
//! reaches. In: a kind (or a rule row). Out: its tiling, one line per kind,
//! and for a tiled kind its reach: the distance within which one shape can
//! change another's verdict.
//!
//! A tiled kind is one whose verdict and `examined` count sum over groups
//! of shapes farther apart than its reach: the per-cell route's local
//! kinds (`hier_drc.kinds.route`, `.figure` and `.reach`), whose
//! differential against the flat run proves that property. A tile checks
//! whole clusters of shapes (shapes within the reach of each other,
//! transitively), so a figure kind's reach is 0: its verdict reads one
//! merged figure and what overlaps it, and a cluster at reach 0 holds the
//! whole figure. A pair kind's reach is its row's largest distance (the
//! spacing limit, the extension limit, the extra-cut reach). Every other
//! kind is untiled, for a stated reason: it reads windows or counts over
//! the whole die (`global`), it reads nets or the extraction (`nets`), or
//! no differential holds it to the flat run yet (`unproven`). An untiled
//! rule runs as the hierarchical run would run it: per cell or flat.
//!
//! Contents:
//! - `pub const Tiling = enum { tiled, global, nets, unproven }`
//! - `pub fn tiling(kind: Kind) Tiling`, `pub fn reachOf(rule: Rule) ?Dbu`
//! - `pub fn writeTable(w: *std.Io.Writer) std.Io.Writer.Error!void`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const drc = @import("check").drc;
const Kind = drc.Kind;
const Rule = drc.Rule;
const route = @import("../hier_drc/root.zig").kinds;

/// How a kind runs under `--hierarchy tiled`.
pub const Tiling = enum {
    /// Tile by tile, each tile over whole clusters at the rule's reach.
    tiled,
    /// Untiled: windows or a count over the whole die.
    global,
    /// Untiled: reads nets or the extraction.
    nets,
    /// Untiled: a local kind no differential holds to the flat run yet.
    unproven,
};

/// The tiling of every kind: the per-cell route table read as a tiling,
/// one exhaustive switch, so a new route is a compile error here.
pub fn tiling(kind: Kind) Tiling {
    return switch (route.route(kind)) {
        .figure, .reach => .tiled,
        .flat_global => .global,
        .flat_nets => .nets,
        .flat_unproven => .unproven,
    };
}

/// The rule's reach, or null when its kind is untiled or the row reads
/// every drawn layer (an `angle` row with no layer). Read from the
/// compiled row, never guessed: a figure kind 0, a pair kind its row's
/// largest distance (`hier_drc.kinds.haloOf`).
pub fn reachOf(rule: Rule) ?Dbu {
    const kind = std.meta.activeTag(rule);
    if (tiling(kind) != .tiled) return null;
    const reach = route.haloOf(rule) orelse return null;
    assert(reach >= 0);
    assert(route.route(kind) != .figure or reach == 0);
    return reach;
}

/// The table, one line per kind in kind order: `name tiling`.
pub fn writeTable(w: *std.Io.Writer) std.Io.Writer.Error!void {
    for (std.enums.values(Kind)) |k| try w.print("{s} {s}\n", .{ k.name(), @tagName(tiling(k)) });
}

// ---- tests ----

test "a tiled kind has a reach and every other kind has none" {
    // Oracle: the definition. A tiled figure kind reaches 0, a tiled pair
    // kind its limit (hand-worked: a 140-unit spacing row), an untiled kind
    // nothing.
    const layer: geom.LayerId = @fromBackingInt(0);
    try std.testing.expectEqual(@as(?Dbu, 140), reachOf(.{ .min_spacing = .{ .layer = layer, .limit = 140 } }));
    try std.testing.expectEqual(@as(?Dbu, 0), reachOf(.{ .min_width = .{ .layer = layer, .limit = 140 } }));
    try std.testing.expectEqual(Tiling.global, tiling(.density));
    try std.testing.expectEqual(Tiling.nets, tiling(.net_spacing));
    try std.testing.expectEqual(Tiling.unproven, tiling(.eol_spacing));
}
