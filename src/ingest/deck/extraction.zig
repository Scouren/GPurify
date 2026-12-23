//! What a PEX run writes and how it reads resistance: the deck's
//! `extraction` and `resistance` statements, lowered. In: nothing (types).
//! Out: the rows tables.zig's `Deck` holds, each with its default when the
//! deck states none.
//!
//! Contents:
//! - `pub const Extraction`, `ExtractionKind`, `ExtractionKind.keepsCoupling(k: ExtractionKind) bool`
//! - `pub const Resistance`, `ResistanceModel`

const Dbu = @import("geom").Dbu;

/// The `extraction` statement. Without one, every element is kept (`rcc`).
pub const Extraction = struct {
    kind: ExtractionKind = .rcc,
    /// A coupling below this many aF is grounded; zero grounds none.
    coupling_threshold_af: f64 = 0,
    /// `coupling_halo n`; null: no reach stated, so no capacitance extracted.
    coupling_halo: ?f64 = null,
};

/// The `resistance` statement (catalog PEX-001, PEX-016): how a PEX run
/// reads each conductor region's resistance. Without one, `region`.
pub const Resistance = struct {
    model: ResistanceModel = .region,
    /// `cell <len>`: the mesh's pitch, and the side of the square a pin or
    /// a point-to-point point contacts; zero with no statement.
    cell: Dbu = 0,
    /// `plate <r>`: under `path`, a region whose width over length (of the
    /// rectangle with its area and perimeter) reaches `r` is meshed.
    plate_ratio: ?f64 = null,
    /// `nets ["..", ..]`: under `path`, these nets are meshed.
    mesh_nets: []const []const u8 = &.{},
};

/// How a region's resistance is read.
pub const ResistanceModel = enum {
    /// `Rs L / W` of the rectangle with the region's area and perimeter,
    /// one resistor per region, the regions chained.
    region,
    /// The current's path between the region's terminals (pins and via
    /// landings), by a field solve at the region's own scale.
    path,
    /// The same at the deck's `cell` pitch, every region.
    mesh,
};

/// An extraction type, as Calibre names them.
pub const ExtractionKind = enum {
    r,
    c,
    cc,
    rc,
    rcc,

    /// Whether the type keeps coupling capacitance between nets.
    pub fn keepsCoupling(k: ExtractionKind) bool {
        return k == .cc or k == .rcc;
    }
};
