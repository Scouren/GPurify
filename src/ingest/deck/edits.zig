//! The layout edits a deck configures, as rows: what `gpurify fill` draws
//! (catalog FLOW-007, `fill` lines) and what `gpurify enhance` widens
//! (FLOW-009, `widen` lines). In: parse/fill.zig and parse/statements.zig.
//! Out: `Deck.edits`, read by gpurify's fill and enhance.
//!
//! Contents:
//! - `pub const Edits = struct { fill, widen }`
//! - `pub const FillSpec = struct`, `pub const FillKeep = struct { layer, keep }`, `pub const FillCritical = struct { net, keep, max_coupling_af }`
//! - `pub const WidenSpec = struct { layer, net, by }`

const std = @import("std");
const geom = @import("geom");
const Dbu = geom.Dbu;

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
