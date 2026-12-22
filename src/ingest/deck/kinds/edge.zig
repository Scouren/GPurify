//! The DRC kind rows on edge layers, in the Rust table order, after the
//! polygon rows (drc.zig). In: nothing (comptime). Out: `rows`, the second
//! part of `kinds` (kinds.zig).
//!
//! Contents:
//! - `pub const rows: [_]Kind`

const root = @import("../kinds.zig");
const Kind = root.Kind;
const Param = root.Param;
const params = @import("params.zig");
const limit = params.limit;
const length = params.length;
const p = params.p;
const drc = params.drc;
const over = params.over;

/// The rows, in table order (order decides ties); a new row goes at the end.
pub const rows = [_]Kind{
    drc("length", .ge, "edge_min_length", &.{0}, limit, &.{}),
    drc("space", .ge, "edge_spacing", &.{0}, limit, &.{}),
    drc("space", .ge, "edge_spacing", &.{ 0, 1 }, limit, &.{}),
    drc("enclosure", .ge, "edge_enclosure", &.{ 0, 1 }, limit, &.{}),
    // KLayout's `enclosed(euclidian)` on edges, pair by pair (gf180mcu ESD.4a).
    over(drc("enclosure", .ge, "edge_enclosure_euclidean", &.{ 0, 1 }, limit, &.{}), .{ .modifier = "euclidean" }),
    // The same on two layers' shapes, shielded: shape by shape of the inner
    // layer (gf180mcu PL.4, SB.6, SB.7), or of the outer as KLayout's
    // `enclosing` (DF.6).
    over(drc("enclosure", .ge, "enclosure_euclidean", &.{ 1, 0 }, limit, &.{}), .{ .modifier = "euclidean", .fixed = &.{.{ "by_outer", false }} }),
    over(drc("enclosure", .ge, "enclosure_euclidean", &.{ 1, 0 }, limit, &.{}), .{ .modifier = "euclidean_outer", .fixed = &.{.{ "by_outer", true }} }),
    // Edges facing each other across their shapes' material (back to back), as
    // a channel's length and width (sky130 poly.1b, difftap.2) or a width in
    // one direction (ASAP7 M4.W.1 on `met4.edges().horizontal()`).
    drc("width", .ge, "edge_width", &.{0}, limit, &.{}),
    // Edges whose outer sides face each other (face to face): a spacing in one
    // direction (ASAP7 M4.S.2 on `met4.edges().vertical()`).
    drc("facing_space", .ge, "edge_facing_space", &.{0}, limit, &.{}),
    // The same for pairs running alongside each other longer than `prl`
    // (`LEF58_SPACING ... WRONGDIRECTION PRL`).
    drc("facing_space", .ge, "edge_facing_space", &.{0}, limit, &.{p("prl", "prl", .length)}),
    // D04: the edge's outside covered out to the limit and round past its
    // ends, so a gap opening only diagonally past an end is measured.
    over(drc("enclosure", .ge, "edge_enclosure_round", &.{ 0, 1 }, limit, &.{}), .{ .modifier = "round" }),
    // KLayout's `separation(euclidian)` on two layers' shapes, shielded:
    // edge to edge across the space between them, so shapes that cross are
    // measured where their edges face (gf180mcu PL.5b).
    over(drc("space", .ge, "separation_euclidean", &.{ 0, 1 }, limit, &.{}), .{ .modifier = "euclidean" }),
};
