//! The deck's multi-patterning vocabulary past the Rust table (report D40
//! to D43): the kind rows, kept beside kinds.zig so that file stays under
//! its size (kinds.zig appends them to its rows), and the derived layer
//! that splits a layer into its masks (layers.zig's `DerivedOp.decompose`).
//! In: nothing (comptime). Out: `rows`, `Decompose`.
//!
//! Contents:
//! - `pub const rows`
//! - `pub const Decompose = union(enum(u8))`, `Decompose.word(d) []const u8`, `Decompose.reach(d) Dbu`

const geom = @import("geom");
const Dbu = geom.Dbu;
const SadpPart = geom.derive.SadpPart;
const TrackScheme = geom.derive.TrackScheme;
const Grid = geom.derive.Grid;
const kinds = @import("kinds.zig");
const Kind = kinds.Kind;
const Param = kinds.Param;
const Cmp = kinds.Cmp;
const Fixed = kinds.Fixed;

/// The rows, in the order they tie.
pub const rows = cut_rows ++ [_]Kind{
    // D43: each odd cycle of the LELE split at the same-mask space.
    .{ .name = "lele_conflict", .cmp = .ge, .engine = "lele_conflict", .layers = &.{0}, .limit = limit },
};

/// One mask, or one part, of a layer split for multi-patterning; its
/// receiver's figures merged first. Masks count from 0 here and from 1 in
/// the deck.
pub const Decompose = union(enum(u8)) {
    /// `lele(mask: k, space: s)`: LELE mask `k` of the two-mask split at
    /// same-mask space `s` (geom `leleMaskInto`).
    lele: struct { mask: u8, space: Dbu },
    /// `sadp_mask(<part>, different:, same:, spacer:, overlay:)`: the
    /// mandrel, gap, spacer or trim of SADP's split (geom `sadpInto`).
    sadp: struct { part: SadpPart, different: Dbu, same: Dbu, spacer: Dbu, overlay: Dbu },
    /// `track_mask(<direction>, <scheme>, mask: k, pitch:, offset:)`: the
    /// parts on the tracks the scheme puts on mask `k` (geom `trackMaskInto`).
    track: struct { scheme: TrackScheme, mask: u8, grid: Grid },
    /// `track_cuts(<direction>, pitch:, offset:, extension:)`: the SADP cut
    /// mask between lines on one track (geom `trackCutsInto`).
    cuts: struct { grid: Grid, extension: Dbu },

    /// The operation's name in the deck.
    pub fn word(d: Decompose) []const u8 {
        return switch (d) {
            .lele => "lele",
            .sadp => "sadp_mask",
            .track => "track_mask",
            .cuts => "track_cuts",
        };
    }

    /// How far the result reaches past its receiver's figures: the
    /// spacer's width, or the cuts' extension. A mask's split itself is
    /// no reach: it reads whole components.
    pub fn reach(d: Decompose) Dbu {
        return switch (d) {
            .lele, .track => 0,
            .sadp => |s| s.spacer,
            .cuts => |c| c.extension,
        };
    }
};

/// The limit every row here compares with: a length.
const limit: Param = .{ .name = "", .engine = "limit", .dim = .length };

/// Cut-mask rules of SADP, SAQP and SALELE (D42; the Siemens SAMP cut-mask
/// series names the kinds): `cut_width(cut, horizontal) >= 20nm` holds each
/// cut's extent along the horizontal lines it cuts, `cut_length` its extent
/// across them (`>=` or `<=`), `cut_tip`, `cut_side` and `cut_corner` the
/// gap between two cuts end to end, side by side and corner to corner. The
/// modifier names the direction of the lines, not of the cut.
const cut_rows = cutRows("cut_width", .ge, &.{.{ "width", true }}) ++
    cutRows("cut_length", .ge, &.{ .{ "length", true }, .{ "maximum", false } }) ++
    cutRows("cut_length", .le, &.{ .{ "length", true }, .{ "maximum", true } }) ++
    cutRows("cut_tip", .ge, &.{.{ "tip", true }}) ++
    cutRows("cut_side", .ge, &.{.{ "side", true }}) ++
    cutRows("cut_corner", .ge, &.{.{ "corner", true }});

// ---- private ----

/// One deck name's two rows, lines horizontal then vertical, each fixing
/// `vertical` and the `measure` flags.
fn cutRows(comptime name: []const u8, comptime cmp: Cmp, comptime measure: []const Fixed) [2]Kind {
    var out: [2]Kind = undefined;
    inline for (&out, .{ "horizontal", "vertical" }, .{ false, true }) |*k, word, vertical| {
        const fixed = [1]Fixed{.{ "vertical", vertical }} ++ measure[0..measure.len].*;
        k.* = .{ .name = name, .modifier = word, .cmp = cmp, .engine = "cut_mask", .layers = &.{0}, .limit = limit, .fixed = &fixed };
    }
    return out;
}
