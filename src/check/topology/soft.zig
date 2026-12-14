//! One-way soft vias (catalog LVS-003, report L05): `connect soft_via
//! <cut> [<upper>, <lower>]` gives each piece of the lower side one net
//! that reaches it through such a cut, and never joins two nets through
//! it. A piece is a net of the extraction without soft vias. The net that
//! wins a piece is the one whose cut's box is leftmost, then lowest (least
//! `xlo`, then `ylo`); a tie, the net whose least polygon is least. A
//! piece two nets or more reach is a conflict, one row. In: the store, the
//! deck's soft rows and the components without them. Out: one join edge
//! per piece, between the winning cut's two shapes, and the conflicts.
//!
//! Contents:
//! - `pub const SoftConflict = struct { piece: PolyId, winner: PolyId, loser: PolyId, nets: u32 }`
//! - `pub fn softEdgesAppend(gpa: Allocator, store: *const GeometryStore, connectivity: *const Connectivity, labels: []const u32, edges: *std.ArrayList([2]u32), conflicts: *std.ArrayList(SoftConflict)) Allocator.Error!u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const Connectivity = @import("ingest").deck.Connectivity;
const net = @import("net.zig");

/// A lower piece two nets or more reach through soft cuts: `piece` its
/// shape under the winning cut, `winner` the winning net's shape on that
/// cut, `loser` the first other net's shape (by the winner rule's order),
/// `nets` how many nets reach it.
pub const SoftConflict = struct { piece: PolyId, winner: PolyId, loser: PolyId, nets: u32 };

/// One soft cut on an upper and a lower shape: `piece` and `net` the
/// components of the lower and upper shape, the cut's box corner, and the
/// two shapes' rows.
const Landing = struct {
    piece: u32,
    xlo: Dbu,
    ylo: Dbu,
    net: u32,
    upper: u32,
    lower: u32,

    /// By piece, then the winner rule: leftmost, lowest, least net.
    fn less(_: void, a: Landing, b: Landing) bool {
        if (a.piece != b.piece) return a.piece < b.piece;
        if (a.xlo != b.xlo) return a.xlo < b.xlo;
        if (a.ylo != b.ylo) return a.ylo < b.ylo;
        if (a.net != b.net) return a.net < b.net;
        return a.upper < b.upper or (a.upper == b.upper and a.lower < b.lower);
    }
};

/// Appends, per lower piece a soft cut reaches, the edge joining it to
/// the winning net (between the winning cut's two shapes; none when the
/// piece is already on that net), and a `SoftConflict` per piece two nets
/// or more reach. `labels` are the components without soft vias, each a
/// component's least row. Returns the count of pieces reached. Asserts
/// `labels` holds a row per store row.
pub fn softEdgesAppend(gpa: Allocator, store: *const GeometryStore, connectivity: *const Connectivity, labels: []const u32, edges: *std.ArrayList([2]u32), conflicts: *std.ArrayList(SoftConflict)) Allocator.Error!u32 {
    assert(labels.len == store.polyCount());
    assert(connectivity.soft_cut.len == connectivity.soft_connects.len);
    var cuts: std.ArrayList([3]u32) = .empty;
    defer cuts.deinit(gpa);
    var landings: std.ArrayList(Landing) = .empty;
    defer landings.deinit(gpa);
    for (connectivity.soft_cut, connectivity.soft_connects) |cut, ends| {
        // Rows `(cut, upper, lower)`: `connects[0]` is the upper end.
        try net.viaCutsInto(gpa, store, cut, ends, &cuts);
        for (cuts.items) |c| {
            const box = store.polyBbox(@fromBackingInt(c[0]));
            try landings.append(gpa, .{ .piece = labels[c[2]], .xlo = box.xlo, .ylo = box.ylo, .net = labels[c[1]], .upper = c[1], .lower = c[2] });
        }
    }
    std.mem.sortUnstable(Landing, landings.items, {}, Landing.less);
    var seen: std.ArrayList(u32) = .empty;
    defer seen.deinit(gpa);
    var pieces: u32 = 0;
    var at: usize = 0;
    const all = landings.items;
    while (at < all.len) {
        const win = all[at];
        var end = at;
        seen.clearRetainingCapacity();
        var loser: ?u32 = null;
        while (end < all.len and all[end].piece == win.piece) : (end += 1) {
            if (std.mem.indexOfScalar(u32, seen.items, all[end].net) == null) try seen.append(gpa, all[end].net);
            if (loser == null and all[end].net != win.net) loser = all[end].upper;
        }
        assert(end > at and seen.items.len >= 1);
        pieces += 1;
        if (win.net != win.piece) try edges.append(gpa, .{ @min(win.upper, win.lower), @max(win.upper, win.lower) });
        if (loser) |l| try conflicts.append(gpa, .{ .piece = @fromBackingInt(win.lower), .winner = @fromBackingInt(win.upper), .loser = @fromBackingInt(l), .nets = @intCast(seen.items.len) });
        at = end;
    }
    return pieces;
}
