//! ingest: every reader — GDSII layout, process deck, reference netlists,
//! design intent, multi-die system, LEF/DEF. Only re-exports.
//!
//! Readers fail closed: a malformed file, an unrepresentable coordinate or an
//! off-grid limit is an error with its location, never a partial result; a
//! construct a reader does not support is refused, never skipped. Every
//! reader interns its names into the run's one `StrTable`, so reading in the
//! same order (layout, deck, netlist, intent) gives the same ids.
//!
//! Contents:
//! - `gds` (gds/root.zig): `Library`, `Xform`, `readGdsBytes`
//! - `oasis` (oasis/root.zig): OASIS `parse`, `fromGds`, `withBoxes`, `isOasis`
//! - `deck` (deck/deck.zig): `parseDeck`, `Deck`, `print`, ...
//! - `netlist`: the `Netlist` tables with `Error`, `Diagnostic`, `SubcktId`,
//!   `RefNetId`, `Param`, `Placement`, `max_flat_elements`, `max_cell_pins`,
//!   `max_hierarchy_depth`, `Options`, `Case`, `BusNotation`, `Define`,
//!   `Dialect`, `File` (netlist/root.zig), `readSpice`, `readSpectre`,
//!   `readFiles` (netlist/read.zig), `gather` (netlist/disk.zig),
//!   `flattenTop`, `flattenTopWith` (netlist/flatten.zig),
//!   `readVerilogInto`, `verilogArenaBudget` (verilog/root.zig)
//! - `intent` (intent/root.zig): `parseIntent`, `readIntent`, `DesignIntent`, `Builder`
//! - `upf` (upf/root.zig): `parseUpf`, `readUpf`; `cpf` (cpf/root.zig): `parseCpf`, `readCpf`;
//!   `tcl` (tcl/root.zig): the diagnostic `Code`s both share, `errorOf`
//! - `currents` (currents.zig): `parseCurrents`, `readCurrents`, `Currents`
//! - `vcd` (vcd.zig): `parseDump`, `Dump`; `windows` (windows.zig): `parseWindows`, `Windows`: switching activity and timing windows
//! - `system` (system.zig): `parseSystem`, `readSystem`, `System`
//! - `lefdef` (lefdef/root.zig): `readLefInto`, `readDef`, `defUnits`, `flatten`, `toGds`
//! - `provenance` (provenance.zig), `Provenance`; `resolveLabels` (label_bind.zig);
//!   `stripColons` (virtual_colon.zig); `portNames` (port_text.zig);
//!   `TextPolicy`, `applyTextPolicy` (text_policy.zig); `NetNames` (net_names.zig)
//! - `layout`: `flattenInto`, `drawnInto`, `derivedInto`, `UnknownLayers`, `LabelDepth` (flatten.zig),
//!   `flatPolygons`, `max_hierarchy_depth`, `max_flat_polygons` (flat_count.zig),
//!   `deriveLayersInto`, `deriveLayerInto`, `deriveTextLayerInto`, `PlacedSlice`, `NetPicks`, `deriveNetLayersInto` (derive_layers.zig), `blackBoxesInto` (black_boxes.zig),
//!   `withBoxes`, `withBoxesIn`, `StreamBox`, `boxesOnInto`, `Placed`, `withoutSpans` (gds/edit.zig), `hierarchyInto`, `rootLabelsOn` (hierarchy.zig), `CellTexts`, `cellTextsInto`, `selectionReads` (selection_texts.zig): the same library kept as cells,
//!   `UnknownLayer`, `unknownInto` (unknown_layers.zig)
//! - `layermap` (layermap.zig): `readInto`, `checkDeck`, `formatOf`, `Map`
//! - `globMatches`, `globMatchesAnyCase` (glob.zig)
//! - `foreign` (foreign/root.zig): `translate` an SVRF, PVL or PXL deck to GPurify deck text
//! - `techfile` (techfile/root.zig): `readItf`, `readIct`, `writeItf`, `writeIct`, `Technology`

const flatten = @import("flatten.zig");
const counting = @import("flat_count.zig");
const edit = @import("gds/root.zig").edit;

pub const gds = @import("gds/root.zig");
pub const oasis = @import("oasis/root.zig");
pub const deck = @import("deck/deck.zig");
pub const foreign = @import("foreign/root.zig");
pub const intent = @import("intent/root.zig");
pub const upf = @import("upf/root.zig");
pub const cpf = @import("cpf/root.zig");
/// The Tcl surface the UPF and CPF readers share: its diagnostic codes.
pub const tcl = @import("tcl/root.zig");
pub const currents = @import("currents.zig");
pub const vcd = @import("vcd.zig");
pub const windows = @import("windows.zig");
pub const system = @import("system.zig");
pub const lefdef = @import("lefdef/root.zig");
pub const layermap = @import("layermap.zig");
pub const techfile = @import("techfile/root.zig");
pub const provenance = @import("provenance.zig");
pub const globMatches = @import("glob.zig").globMatches;
pub const globMatchesAnyCase = @import("glob.zig").globMatchesAnyCase;
pub const resolveLabels = @import("label_bind.zig").resolveLabels;
pub const stripColons = @import("virtual_colon.zig").stripColons;
pub const portNames = @import("port_text.zig").portNames;
pub const TextPolicy = @import("text_policy.zig").TextPolicy;
pub const applyTextPolicy = @import("text_policy.zig").applyTextPolicy;
pub const NetNames = @import("net_names.zig").NetNames;

pub const Provenance = provenance.Provenance;

/// Flattening a parsed `gds.Library` into a `GeometryStore`, and its edits.
pub const layout = struct {
    pub const flattenInto = flatten.flattenInto;
    pub const drawnInto = flatten.drawnInto;
    pub const derivedInto = flatten.derivedInto;
    pub const UnknownLayers = flatten.UnknownLayers;
    pub const LabelDepth = flatten.LabelDepth;
    pub const flatPolygons = counting.flatPolygons;
    pub const max_hierarchy_depth = counting.max_hierarchy_depth;
    pub const max_flat_polygons = counting.max_flat_polygons;
    pub const deriveLayersInto = @import("derive_layers.zig").deriveLayersInto;
    pub const deriveLayerInto = @import("derive_layers.zig").deriveLayerInto;
    pub const NetPicks = @import("derive_layers.zig").NetPicks;
    pub const deriveNetLayersInto = @import("derive_layers.zig").deriveNetLayersInto;
    pub const blackBoxesInto = @import("black_boxes.zig").blackBoxesInto;
    pub const withBoxes = edit.withBoxes;
    pub const withBoxesIn = edit.withBoxesIn;
    pub const StreamBox = edit.StreamBox;
    pub const boxesOnInto = edit.boxesOnInto;
    pub const Placed = edit.Placed;
    pub const withoutSpans = edit.withoutSpans;
    pub const UnknownLayer = @import("unknown_layers.zig").UnknownLayer;
    pub const unknownInto = @import("unknown_layers.zig").unknownInto;
    pub const hierarchyInto = @import("hierarchy.zig").hierarchyInto;
    pub const rootLabelsOn = @import("hierarchy.zig").rootLabelsOn;
    pub const CellTexts = @import("selection_texts.zig").CellTexts;
    pub const cellTextsInto = @import("selection_texts.zig").cellTextsInto;
    pub const selectionReads = @import("selection_texts.zig").reads;
    pub const deriveTextLayerInto = @import("derive_layers.zig").deriveTextLayerInto;
    pub const PlacedSlice = @import("derive_layers.zig").PlacedSlice;
};

/// The reference-netlist readers and their tables.
pub const netlist = struct {
    const tables = @import("netlist/root.zig");
    pub const Netlist = tables.Netlist;
    pub const Error = tables.Error;
    pub const Diagnostic = tables.Diagnostic;
    pub const SubcktId = tables.SubcktId;
    pub const RefNetId = tables.RefNetId;
    pub const Param = tables.Param;
    pub const Placement = tables.Placement;
    pub const max_flat_elements = tables.max_flat_elements;
    pub const max_cell_pins = tables.max_cell_pins;
    pub const max_hierarchy_depth = tables.max_hierarchy_depth;
    pub const Options = tables.Options;
    pub const Case = tables.Case;
    pub const BusNotation = tables.BusNotation;
    pub const Define = tables.Define;
    pub const Dialect = tables.Dialect;
    pub const File = tables.source.File;
    pub const readSpice = @import("netlist/root.zig").read.readSpice;
    pub const readSpectre = @import("netlist/root.zig").read.readSpectre;
    pub const readFiles = @import("netlist/root.zig").read.readFiles;
    pub const gather = tables.disk.gather;
    pub const flattenTop = @import("netlist/root.zig").flatten.flattenTop;
    pub const flattenTopWith = @import("netlist/root.zig").flatten.flattenTopWith;
    pub const readVerilogInto = @import("verilog/root.zig").readInto;
    pub const verilogArenaBudget = @import("verilog/root.zig").arenaBudget;
};

// ---- tests ----

test {
    _ = @import("glob.zig");
    _ = @import("gds/root.zig");
    _ = @import("oasis/root.zig");
    _ = @import("flat_count.zig");
    _ = @import("flatten.zig");
    _ = @import("hierarchy.zig");
    _ = @import("selection_texts.zig");
    _ = @import("derive_layers.zig");
    _ = @import("label_bind.zig");
    _ = @import("virtual_colon.zig");
    _ = @import("net_names.zig");
    _ = @import("port_text.zig");
    _ = @import("text_policy.zig");
    _ = @import("black_boxes.zig");
    _ = @import("intent/root.zig");
    _ = @import("tcl/root.zig");
    _ = @import("foreign/root.zig");
    _ = @import("upf/root.zig");
    _ = @import("cpf/root.zig");
    _ = @import("currents.zig");
    _ = @import("vcd.zig");
    _ = @import("windows.zig");
    _ = @import("system.zig");
    _ = @import("lefdef/root.zig");
    _ = @import("provenance.zig");
    _ = @import("deck/deck.zig");
    _ = @import("netlist/root.zig");
    _ = @import("verilog/root.zig");
    _ = @import("layermap.zig");
    _ = @import("techfile/root.zig");
}
