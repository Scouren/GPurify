//! The deck's multi-patterning derived layer (report D40 to D43): the
//! operation that splits a layer into its masks or SADP parts
//! (layers.zig's `DerivedOp.decompose`). Its rule rows (`cut_*`,
//! `lele_conflict`) are at the end of kinds/drc.zig. In: nothing
//! (comptime). Out: `Decompose`.
//!
//! Contents:
//! - `pub const Decompose = union(enum(u8))`, `Decompose.word(d) []const u8`, `Decompose.reach(d) Dbu`

const geom = @import("geom");
const Dbu = geom.Dbu;
const SadpPart = geom.derive.SadpPart;
const TrackScheme = geom.derive.TrackScheme;
const Grid = geom.derive.Grid;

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
