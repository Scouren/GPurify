//! geom: coordinates, quantities, stored geometry, and exact integer geometry
//! on it. Only re-exports; geom's Gompute kernel root.
//!
//! A layout coordinate is a `Dbu`, an `i64` count of database units within
//! ±`max_abs_dbu` (`2^40`). Two coordinates multiply into a `DbuArea`
//! (`i128`) that cannot overflow, so every predicate and measure is exact
//! integer arithmetic. A physical value is a `Qty(dim, prefix)`; `Grid.toDbu`
//! crosses from physical length to grid units exactly or not at all.
//!
//! Rings live in a `GeometryStore` (rows grouped by layer); `view.validateLayer`
//! turns one layer into a `ValidatedLayer` every algorithm below reads. Functions
//! named `*Into` clear and refill a caller-owned output.
//!
//! Contents:
//! - `Dbu`, `DbuArea`, `max_abs_dbu`, `inDomain`, `mulWide`, `Grid`, `GridError` (dbu.zig)
//! - `Qty`, `Dimension`, `Prefix`, `celsius`, `mul`, `div`, `Product`, `Quotient` (qty.zig)
//! - `StrTable`, `StrId` (intern.zig)
//! - `LayerId`, `PolyId` (ids.zig)
//! - `Bbox` (bbox.zig)
//! - `Device` (device.zig), `ResidentStore` (resident.zig)
//! - `float`: Rust's `{}`, `{:?}` and `{:.6}` of an `f64` (`display`, `debug`, `fixed6`)
//! - `bulk`: one-allocation, one-copy device uploads (bulk.zig)
//! - `linalg`: `dot`, `nrm2`, `spmv`, and the `axpy` / `xpay` Gompute specs
//! - `connectivity`: `componentsInto`
//! - `ops`: `Point`, `Seg`, `Ring`, predicates and exact distances
//! - `simple`: `selfIntersects`; `leaves`: `Leaves`, `leavesInto`, near segments and points filed together
//! - `store`: `GeometryStore`, `GeometryStoreBuilder`
//! - `view`: `ValidatedLayer`, `Polygon`, `validateLayer`, `ringDefect`
//! - `index`: `SpatialIndex`, `candidatePairsInto`, `crossLayerPairsInto`
//! - `rects`: `decomposeInto`, `coveredArea`, `clippedArea`
//! - `relation`: `pairThreshold2`, `projectedReach2`, `pairThresholdAny`, `rightOfTwice2`
//! - `diagonal`: `isDiagonal`, `edgesInto`, `narrowestWidth`, `spaceTwice2` (D03)
//! - `arc`: `segments`, `errorBound`, `point`, `circleInto`, `capInto` (circles and round ends as rings, D02)
//! - `width`: `narrowestFacing`, `narrowestWidth`, `narrowestWidth2`, `narrowestUnder`, `narrowestNeck`, `narrowestPair2`, `narrowestPairAny`, `polyEdges`
//! - `boolean`: `unionInto`, `intersectionInto`, `subtractionInto`, `canonicalRingsInto`
//! - `derive`: sizing, selections, holes, extents and edge layers (derive/)
//! - `hier`: `HierStore`, `CellId`, `Place`, `finish`: a layout kept as cells (hier/)
//! - aliases: `Point`, `Seg`, `Ring`, `GeometryStore`, `GeometryStoreBuilder`,
//!   `ValidatedLayer`, `Polygon`

const dbu = @import("dbu.zig");
const qty = @import("qty.zig");
const intern = @import("intern.zig");
const ids = @import("ids.zig");
const bbox = @import("bbox.zig");
const device = @import("device.zig");
const resident = @import("resident.zig");
pub const bulk = @import("bulk.zig");
pub const float = @import("float.zig");
pub const linalg = @import("linalg.zig");
pub const connectivity = @import("connectivity.zig");
pub const ops = @import("ops.zig");
pub const simple = @import("simple.zig");
pub const leaves = @import("leaves.zig");
pub const store = @import("store.zig");
pub const view = @import("view.zig");
pub const index = @import("index.zig");
pub const rects = @import("rects.zig");
pub const relation = @import("relation.zig");
pub const diagonal = @import("diagonal.zig");
pub const arc = @import("arc.zig");
pub const width = @import("width.zig");
pub const boolean = @import("boolean/root.zig");
pub const derive = @import("derive/root.zig");
pub const hier = @import("hier/root.zig");

pub const Dbu = dbu.Dbu;
pub const DbuArea = dbu.DbuArea;
pub const max_abs_dbu = dbu.max_abs_dbu;
pub const inDomain = dbu.inDomain;
pub const mulWide = dbu.mulWide;
pub const Grid = dbu.Grid;
pub const GridError = dbu.GridError;

pub const Qty = qty.Qty;
pub const Dimension = qty.Dimension;
pub const Prefix = qty.Prefix;
pub const celsius = qty.celsius;
pub const mul = qty.mul;
pub const div = qty.div;
pub const Product = qty.Product;
pub const Quotient = qty.Quotient;

pub const StrTable = intern.StrTable;
pub const StrId = intern.StrId;

pub const LayerId = ids.LayerId;
pub const PolyId = ids.PolyId;

pub const Bbox = bbox.Bbox;
pub const Device = device.Device;
pub const ResidentStore = resident.ResidentStore;

pub const Point = ops.Point;
pub const Seg = ops.Seg;
pub const Ring = ops.Ring;
pub const GeometryStore = store.GeometryStore;
pub const GeometryStoreBuilder = store.GeometryStoreBuilder;
pub const ValidatedLayer = view.ValidatedLayer;
pub const Polygon = view.Polygon;

// The device compile reads only this root's comptime blocks: name every
// kernel-owning file here.
comptime {
    _ = linalg;
}

// ---- tests ----

test {
    _ = bulk;
    _ = resident;
    _ = float;
    _ = dbu;
    _ = qty;
    _ = intern;
    _ = linalg;
    _ = connectivity;
    _ = ops;
    _ = simple;
    _ = leaves;
    _ = store;
    _ = view;
    _ = @import("holes.zig");
    _ = index;
    _ = rects;
    _ = relation;
    _ = diagonal;
    _ = arc;
    _ = width;
    _ = boolean;
    _ = derive;
    _ = hier;
}
