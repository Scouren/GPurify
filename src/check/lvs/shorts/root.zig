//! Short and open isolation (gap report L02, L03; catalog LVS-005,
//! DRC-086): where every route between two joined names runs and what
//! breaks them all, and where the pieces of a split name come nearest.
//! Only re-exports. The engine calls `isolateShorts` wherever
//! `lvs.net_seed_conflict` runs, and `isolateOpens` beside
//! `lvs.label_conflict`.
//!
//! Contents:
//! - graph.zig: `Graph`, `Role`, `Scope`, `ShapeGraph`, `landingsInto`, `buildInto`
//! - separate.zig: `Separators`, `separatorsInto`
//! - flow.zig: `Found`, `Routes`, `routesInto`
//! - rows.zig: `Kind` (the report ids), `Mark`, `Row`, `Writer`
//! - isolate.zig: `isolateShorts`, `Options`, `Layout`, `routes_max`, `pairs_max`, `work_max`
//! - opens.zig: `isolateOpens`, `OpenOptions` (its `Options`), `OpenLayout` (its `Layout`), `pieces_max`
pub const graph = @import("graph.zig");
pub const separate = @import("separate.zig");
pub const flow = @import("flow.zig");
pub const rows = @import("rows.zig");
pub const isolate = @import("isolate.zig");
pub const opens = @import("opens.zig");

pub const Kind = rows.Kind;
pub const Options = isolate.Options;
pub const Layout = isolate.Layout;
pub const routes_max = isolate.routes_max;
pub const pairs_max = isolate.pairs_max;
pub const work_max = isolate.work_max;
pub const isolateShorts = isolate.isolateShorts;
pub const OpenOptions = opens.Options;
pub const OpenLayout = opens.Layout;
pub const pieces_max = opens.pieces_max;
pub const isolateOpens = opens.isolateOpens;
