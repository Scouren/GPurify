//! drc: a deck's DRC rows typed and run (the spine: run.zig). Only re-exports.
//!
//! Data decision. Rust's 83-variant `Rule` enum (one fat row per rule,
//! sized by its largest variant) becomes one SoA table per kind
//! (`std.MultiArrayList` of that kind's row, `rule_set.zig` `Tables`) plus
//! `order: []Slot` (`{ kind, row }`) in deck order, with the rule ids and
//! severities parallel to `order`. Side tables (spacing, cut-class, class
//! and span tables, cover and cut-area bands, defect sizes, cut classes,
//! allowed widths, via stacks, patterns, net sources) are CSR columns a row
//! names by index. `Rule`, a tagged union over the row types, is only the
//! boundary value a builder pushes and `RuleSet.get` gathers back. The
//! spine (`run.zig`) iterates `order` and switches exhaustively on the
//! kind, one `RuleRun` per rule. Net rules read the extraction as a column,
//! `poly_net` (`NetTable.netColumn`), so drc sits above topology's types.
//!
//! Contents:
//! - `kinds`: `Kind`, `byName`, `count`
//! - `angles`: `Reach`, `reach` (how far each kind reads slanted geometry, D02)
//! - `rows`: `Rule`, `Row`, the row types and their small types
//! - `tables`: `SpacingTable`, `CutClassTable`, `ClassTable`, `SpanTable`, `CoverBands`, `CutAreaBands`, `DefectSizes`
//! - `rule_set`: `RuleSet`, `Slot`, `Csr`
//! - `params`: `Error`, `Diagnostic`, `Reader`; `compile`: `fromDeck`; `validate`: `validate`
//! - `rule_layers`: `layersOf`; `scratch`: `Scratch`, `Ctx`; `run_` (run.zig): `run`, `runWith`, `runRule`, `Request`
//! - `markers`: `Source`, `sourceOf`, `markPairs`, what each kind's findings draw (gap report F02)
//! - family files: `patterning` (patterning/), `via_cuts`, `via_stack`, `via_connectors`, `dfm`, `overlay` (overlay/), `presence`, `edge` (edge/), `grid`, `area` (area/), `density`, `facing` (facing/),
//!   `width` (width/), `pattern`, `runs`, `parts`, `max_rects`, `spacing` (spacing/); each folder's root.zig names the parts other files call
//! - aliases: `Kind`, `Rule`, `RuleSet`, `Error`, `Diagnostic`, `fromDeck`, `run`, `runWith`, `runRule`, `Request`

pub const kinds = @import("kinds.zig");
pub const angles = @import("angles.zig");
pub const rows = @import("rows.zig");
pub const tables = @import("tables.zig");
pub const rule_set = @import("rule_set.zig");
pub const params = @import("params.zig");
pub const compile = @import("compile.zig");
pub const validate = @import("validate.zig");
pub const rule_layers = @import("rule_layers.zig");
pub const scratch = @import("scratch.zig");
pub const markers = @import("markers.zig");
pub const run_ = @import("run.zig");
pub const width = @import("width/root.zig");
pub const pattern = @import("pattern.zig");
pub const runs = @import("runs.zig");
pub const parts = @import("parts.zig");
pub const max_rects = @import("max_rects.zig");
pub const spacing = @import("spacing/root.zig");
pub const facing = @import("facing/root.zig");
pub const density = @import("density.zig");
pub const area = @import("area/root.zig");
pub const grid = @import("grid.zig");
pub const edge = @import("edge/root.zig");
pub const presence = @import("presence.zig");
pub const overlay = @import("overlay/root.zig");
pub const dfm = @import("dfm.zig");
pub const patterning = @import("patterning/root.zig");
pub const via_cuts = @import("via_cuts.zig");
pub const via_stack = @import("via_stack.zig");
pub const via_connectors = @import("via_connectors.zig");

pub const Kind = kinds.Kind;
pub const Rule = rows.Rule;
pub const RuleSet = rule_set.RuleSet;
pub const Error = params.Error;
pub const Diagnostic = params.Diagnostic;
pub const fromDeck = compile.fromDeck;
pub const run = run_.run;
pub const runWith = run_.runWith;
pub const runRule = run_.runRule;
pub const Request = run_.Request;

// ---- tests ----

test {
    _ = kinds;
    _ = angles;
    _ = rows;
    _ = tables;
    _ = rule_set;
    _ = compile;
    _ = validate;
    _ = rule_layers;
    _ = run_;
    _ = width;
    _ = width.edges;
    _ = width.step;
    _ = pattern;
    _ = runs;
    _ = parts;
    _ = spacing;
    _ = spacing.ends;
    _ = spacing.net;
    _ = spacing.table;
    _ = facing;
    _ = facing.keep_out;
    _ = facing.span;
    _ = density;
    _ = area;
    _ = area.density;
    _ = area.critical;
    _ = area.defect;
    _ = grid;
    _ = edge;
    _ = edge.inside_pair;
    _ = edge.euclidean;
    _ = @import("wide45.zig");
    _ = presence;
    _ = overlay.strips;
    _ = overlay.enclosure;
    _ = overlay.octilinear;
    _ = overlay;
    _ = dfm;
    _ = patterning;
    _ = patterning.color;
    _ = via_cuts;
    _ = via_stack;
    _ = via_connectors;
}
