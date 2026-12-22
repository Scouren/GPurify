//! The layout edits a deck configures, as rows: what `gpurify fill` draws
//! (catalog FLOW-007, `fill` lines) and what `gpurify enhance` widens
//! (FLOW-009, `widen` lines). In: parse/fill.zig and parse/statements.zig.
//! Out: `Deck.edits`, read by gpurify's fill and enhance.
//!
//! Contents:
//! - `pub const Edits = struct { fill, widen }`
//! - `pub const FillSpec = struct`, `pub const FillKeep = struct { layer, keep }`, `pub const FillCritical = struct { net, keep, max_coupling_af }`,
//!   `pub const FillMask = struct { layer, fill }`, `pub const FillGround = struct { net, tie, size, enclosure, space, link }`
//! - `pub const WidenSpec = struct { layer, net, by }`
//! - `pub fn tieOf(layers: *const LayerTable, connectivity: Connectivity, cut: LayerId, on: LayerId) ?LayerId`

const std = @import("std");
const geom = @import("geom");
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const LayerTable = @import("layers.zig").LayerTable;
const Connectivity = @import("tables.zig").Connectivity;

/// What `gpurify fill` and `gpurify enhance` draw (catalog FLOW-007, FLOW-009).
pub const Edits = struct {
    fill: std.ArrayList(FillSpec) = .empty,
    widen: std.ArrayList(WidenSpec) = .empty,
};

/// `fill <layer> for <density layer> size <len> space <len> keep <len>
/// avoid [..]` and its optional keys (docs/src/reference/deck/fill-and-enhance.md).
pub const FillSpec = struct {
    /// The drawn layer the fill goes on.
    layer: []const u8,
    /// The layer whose density rules the fill meets.
    density: []const u8,
    /// The fill squares' sides, strictly decreasing, each positive: the
    /// first size is drawn first, each later one into the gaps the earlier
    /// left (`size [2um, 1um]`); one size is single-size fill.
    sizes: []const Dbu,
    /// The gap between neighbouring fill squares; positive.
    space: Dbu,
    /// The least distance from a fill square to a shape of `avoid`.
    keep: Dbu,
    avoid: []const []const u8,
    /// `keep_by [(layer, len), ..]`: the keep from one `avoid` layer in
    /// place of `keep`, each layer once.
    keep_by: []const FillKeep = &.{},
    /// `stagger <len>`: row `k` of each size's grid starts `k·stagger` mod
    /// its pitch to the right; 0 aligns the rows. Less than every pitch.
    stagger: Dbu = 0,
    /// `cover_density <frac>`: every window filled to at least this
    /// fraction, as far as room and the maxima allow; in (0, 1].
    cover_density: ?f64 = null,
    /// `density_balance <frac>`: two windows next to each other (one step
    /// apart, in x or y) differ by at most this; in (0, 1).
    density_balance: ?f64 = null,
    /// `density_cmp <frac>`: the range of a rule's window densities, its
    /// planarity proxy, at most this; in (0, 1).
    density_cmp: ?f64 = null,
    /// `critical "<pattern>" critical_keep <len> [max_coupling <cap>]`:
    /// timing-aware fill.
    critical: ?FillCritical = null,
    /// `masks [(<mask layer>, <fill layer>), ..] mask_space <len>`:
    /// multi-patterning-aware fill, each square on one mask's fill layer.
    /// Empty: fill on `layer` alone; else the first mask's `fill` is `layer`.
    masks: []const FillMask = &.{},
    /// The least distance from a square to a shape on its own mask.
    mask_space: Dbu = 0,
    /// `ground "<net>" tie <cut layer> ..`: each square tied to this net;
    /// null leaves fill floating.
    ground: ?FillGround = null,
};

/// One mask of a `masks` list: the layer that holds the mask's shapes and
/// the drawn layer its fill goes on.
pub const FillMask = struct { layer: []const u8, fill: []const u8 };

/// How a `fill` line ties its squares to a ground net.
pub const FillGround = struct {
    /// A glob over net names: `*` any run, `?` one character.
    net: []const u8,
    /// The drawn cut layer that joins the fill layer to the conductor the
    /// net is on, and its cut's side; positive.
    tie: []const u8,
    size: Dbu,
    /// How far the square and the net's shape reach past a cut; zero or more.
    enclosure: Dbu,
    /// The least distance between two cuts; positive.
    space: Dbu,
    /// The width of a bar joining a square to a tied neighbour, where no
    /// cut fits; null draws none.
    link: ?Dbu = null,
};

/// One `keep_by` entry: an `avoid` layer and its keep.
pub const FillKeep = struct { layer: []const u8, keep: Dbu };

/// The nets a `fill` line keeps farther from, and the coupling it may add
/// to each of them.
pub const FillCritical = struct {
    /// A glob over net names: `*` any run, `?` one character.
    net: []const u8,
    /// The least distance from a fill square to a shape of a matching net
    /// on an `avoid` layer; at least the line's `keep`.
    keep: Dbu,
    /// The most lateral coupling, in aF, the fill may add to one matching
    /// net; null bounds nothing (the coupling is still reported).
    max_coupling_af: ?f64 = null,
};

/// `widen <layer> net "<pattern>" by <len>`.
pub const WidenSpec = struct {
    layer: []const u8,
    /// A glob over net names: `*` any run, `?` one character.
    net: []const u8,
    /// How far each long side moves out; positive.
    by: Dbu,
};

/// The conductor a cut on `cut` joins drawn layer `on` to: the other side
/// of the first `connect via` row whose one side is `on`, or a union that
/// holds it (`met1_all = met1 or met1_fill`); null when no row does.
pub fn tieOf(layers: *const LayerTable, connectivity: Connectivity, cut: LayerId, on: LayerId) ?LayerId {
    for (connectivity.via_cut, connectivity.via_connects) |c, pair| if (c == cut) {
        if (holds(layers, pair[0], on)) return pair[1];
        if (holds(layers, pair[1], on)) return pair[0];
    };
    return null;
}

// ---- private ----

/// Whether every shape of `on` is part of `conductor`: the layer itself,
/// or an `or` over it. A derived layer's operands come before it.
fn holds(layers: *const LayerTable, conductor: LayerId, on: LayerId) bool {
    if (conductor == on) return true;
    if (!layers.isDerived(conductor)) return false;
    const op = layers.op(conductor) orelse return false;
    if (op != .@"or") return false;
    return for (layers.operands(conductor)) |o| (if (holds(layers, o, on)) break true) else false;
}
