//! Derived-layer operations past the three booleans, as one namespace: the
//! deck's sizing, selection by relation or measure, holes, extents and edge
//! layers. Only re-exports; crates/geom/src/derive.rs split along its
//! transforms.
//!
//! Contents:
//! - `Error`, `mergeInto`, `sizedInto`, `holesInto`, `extentsInto`, `cornersInto`, `boxesInto` (size.zig)
//! - `withAreaInto`, `withWidthInto`, `withBboxInto`, `Side`, `withHolesInto`, `withRectInto`, `rectanglesInto` (measure.zig)
//! - `interactingInto`, `insideInto`, `insideFlags`, `outsideInto`, `overlappingInto`, `overlappingFlags`,
//!   `coveringInto`, `touchingInto`, `holdingFigures`, `interiorPoint8`, `sharingAreaPairs`, `boxPairs` (relate.zig);
//!   `containsScaled` (poly_grid.zig)
//! - `EdgeOp`, `Extension`, `edgesInto`, `edgeBooleanInto`, `edgePartInto`, `edgeInteractingInto`,
//!   `extendedInto`, `withLengthInto` (edges.zig)
//! - `Near`, `nearPairsInto`, `Conflicts`, `leleInto`, `leleMaskInto`, `SadpPart`, `sadpInto` (decompose.zig)
//! - `gapsInto` (gaps.zig)
//! - `TrackScheme`, `Grid`, `trackMaskInto`, `trackCutsInto` (tracks.zig)

const size = @import("size.zig");
const measure = @import("measure.zig");
const relate = @import("relate.zig");
const poly_grid = @import("poly_grid.zig");
const edges = @import("edges.zig");
const decompose = @import("decompose.zig");
const tracks = @import("tracks.zig");
const gaps = @import("gaps.zig");

pub const Error = size.Error;
pub const mergeInto = size.mergeInto;
pub const sizedInto = size.sizedInto;
pub const holesInto = size.holesInto;
pub const extentsInto = size.extentsInto;
pub const cornersInto = size.cornersInto;
pub const boxesInto = size.boxesInto;

pub const withAreaInto = measure.withAreaInto;
pub const withWidthInto = measure.withWidthInto;
pub const withBboxInto = measure.withBboxInto;
pub const Side = measure.Side;
pub const withHolesInto = measure.withHolesInto;
pub const withRectInto = measure.withRectInto;
pub const rectanglesInto = measure.rectanglesInto;

pub const interactingInto = relate.interactingInto;
pub const touchingInto = relate.touchingInto;
pub const insideInto = relate.insideInto;
pub const insideFlags = relate.insideFlags;
pub const outsideInto = relate.outsideInto;
pub const overlappingInto = relate.overlappingInto;
pub const overlappingFlags = relate.overlappingFlags;
pub const coveringInto = relate.coveringInto;
pub const holdingFigures = relate.holdingFigures;
pub const interiorPoint8 = relate.interiorPoint8;
pub const containsScaled = poly_grid.containsScaled;
pub const sharingAreaPairs = relate.sharingAreaPairs;
pub const boxPairs = relate.boxPairs;

pub const EdgeOp = edges.EdgeOp;
pub const Extension = edges.Extension;
pub const edgesInto = edges.edgesInto;
pub const edgeBooleanInto = edges.edgeBooleanInto;
pub const edgePartInto = edges.edgePartInto;
pub const edgeInteractingInto = edges.edgeInteractingInto;
pub const extendedInto = edges.extendedInto;
pub const withLengthInto = edges.withLengthInto;

pub const Near = decompose.Near;
pub const nearPairsInto = decompose.nearPairsInto;
pub const Conflicts = decompose.Conflicts;
pub const leleInto = decompose.leleInto;
pub const leleMaskInto = decompose.leleMaskInto;
pub const SadpPart = decompose.SadpPart;
pub const sadpInto = decompose.sadpInto;

pub const gapsInto = gaps.gapsInto;

pub const TrackScheme = tracks.TrackScheme;
pub const Grid = tracks.Grid;
pub const trackMaskInto = tracks.trackMaskInto;
pub const trackCutsInto = tracks.trackCutsInto;

// ---- tests ----

test {
    _ = poly_grid;
}
