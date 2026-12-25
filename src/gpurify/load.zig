//! The load stage: input paths → `Loaded`, everything read from disk in one
//! string table on the grid the layout's `UNITS` record states. Ported from
//! src/engine/pipeline.rs (`Inputs`, `Loaded`, `load`, `load_with`,
//! `load_bytes`, `load_from`, `is_def`, `intern_report_ids`, `LoadError`).
//!
//! Order fixes every `StrId`: the layout's names, then the deck's, the
//! reference's, the intent's, the report rule ids, the current file's
//! instance and terminal names and the temporary labels' names (last, so
//! a run without them is unchanged by them). The layout's grid is
//! read before the deck is compiled, because every deck length is converted
//! onto it. Everything `Loaded` holds lives in the caller's `load_arena`;
//! the layout file is read through a window in `gpa`, freed before `load`
//! returns (`ingest.gds.readFile`), and never held whole.
//!
//! Contents:
//! - `pub const Inputs = struct`, `pub const Loaded = struct`, `pub const netlist_grid: Grid`
//! - `pub const DeckFn`, `pub const NamedDeck = struct { name, build }`
//! - `pub const Stage = enum`, `pub const Diagnostic = struct`, `pub const Error`
//! - `pub fn load(gpa: Allocator, load_arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, decks: []const NamedDeck, diag: *Diagnostic) Error!Loaded`
//! - `pub fn loadBytes(gpa: Allocator, load_arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, gds: []const u8, decks: []const NamedDeck, diag: *Diagnostic) Error!Loaded`
//! - `pub const DeckSource = struct { builtin, files, path }`, `pub fn readDeck(load_arena: Allocator, io: std.Io, dir: std.Io.Dir, deck: []const u8, decks: []const NamedDeck, diag: *Diagnostic) Error!DeckSource`
//! - `pub fn compileDeck(arena: Allocator, d: DeckSource, grid: Grid, strings: *StrTable, diag: *Diagnostic) Error!CompiledDeck`
//! - `pub const Prepared = struct { strings, grid, deck }`, `pub fn prepare(load_arena: Allocator, layout: []const u8, gds: []const u8, source: DeckSource, diag: *Diagnostic) Error!Prepared`
//! - `pub fn loadPrepared(gpa: Allocator, load_arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, gds: []const u8, prepared: *const Prepared, diag: *Diagnostic) Error!Loaded`
//! - `pub const Die = struct { grid, deck, store, provenance }`
//! - `pub fn loadDie(gpa: Allocator, load_arena: Allocator, io: std.Io, dir: std.Io.Dir, layout: []const u8, deck: []const u8, strings: *StrTable, diag: *Diagnostic) Error!Die`
//! - `pub fn readDie(load_arena: Allocator, gds: []const u8, deck: []const u8, deck_file: []const u8, strings: *StrTable, diag: *Diagnostic) Error!Die`
//! - `pub fn loadDeck(load_arena: Allocator, io: std.Io, dir: std.Io.Dir, deck: []const u8, grid: Grid, decks: []const NamedDeck, strings: *StrTable, diag: *Diagnostic) Error!CompiledDeck`
//! - `pub fn isDef(layout: []const u8) bool`
//! - `pub fn withUnknown(arena: Allocator, err: ingest.gds.Error, lib: *const ingest.gds.Library, deck: *const ingest.deck.Deck, strings: *const StrTable, diag: *Diagnostic) ingest.gds.Error`
//! - `pub fn parseKeeping(arena: Allocator, bytes: []const u8, strings: *StrTable, diag: *ingest.gds.Diagnostic) Error!ingest.gds.Library`
//! - `pub fn internReportIds(gpa: Allocator, strings: *StrTable) Allocator.Error!void`
//! - `pub fn loadHierarchy(arena: Allocator, lib: *const ingest.gds.Library, request: hier_drc.need.Request, out: *Loaded) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Grid = geom.Grid;
const StrTable = geom.StrTable;
const StrId = geom.StrId;
const GeometryStore = geom.GeometryStore;
const ingest = @import("ingest");
const lefdef = ingest.lefdef;
const pex_lef = @import("pex_lef.zig");
const drc_lef = @import("drc_lef.zig");
const check = @import("check");
const compile = check.deck.compile;
const CompiledDeck = compile.CompiledDeck;
const reference_ = @import("reference.zig");
const integration = @import("integration.zig");
const short_labels = @import("short_labels.zig");
const hier_drc = @import("hier_drc/root.zig");
const hier_erc = @import("hier_erc/root.zig");
const hier_lvs = @import("hier_lvs/root.zig");
const top_cell = @import("top_cell.zig");
const reads = @import("reads.zig");
const lvs_by_cell = @import("lvs_by_cell.zig");
const rule_groups = @import("rule_groups.zig");

/// A run with no layout reads its deck's lengths on a 1 nm grid.
pub const netlist_grid: Grid = Grid.init(1000) catch unreachable;

/// What a run was asked to work on: paths under the caller's `dir`.
pub const Inputs = struct {
    /// GDSII, whose `UNITS` record sets the run's grid, or a DEF (`*.def`),
    /// whose `UNITS DISTANCE MICRONS` does, drawn with `lef`. Empty: no
    /// layout, and ERC checks `reference` alone (`netlist_grid`, report E02).
    layout: []const u8,
    /// The LEF files a DEF reads, technology first; empty for GDSII.
    lef: []const []const u8 = &.{},
    /// The deck file, or the name of a `NamedDeck` the binary carries.
    deck: []const u8,
    /// How the reference is read: macros, tie nets, bus notation, case.
    netlist: ingest.netlist.Options = .{},
    /// At most one SPICE or Spectre netlist and any number of structural
    /// Verilog files (`.v`), read together. Empty: LVS is skipped.
    reference: []const []const u8 = &.{},
    /// The design-intent JSON. Null: the intent-gated ERC rules skip.
    intent: ?[]const u8 = null,
    /// A simulator's per-terminal current file (`espice-emir/1`): the ERC
    /// grid rules then read those currents, placed through LVS, in place of
    /// the intent's budgets. Needs `reference`.
    currents: ?[]const u8 = null,
    /// A per-instance power table (gpurify's power_table.zig): heat on the
    /// ERC thermal map, placed through LVS. Needs `reference`.
    power: ?[]const u8 = null,
    /// A value change dump (IEEE 1364 text VCD, ingest/vcd.zig): when each
    /// simulated instance switches, for `dynamic_ir_drop`. Needs `currents`.
    vcd: ?[]const u8 = null,
    /// A timing-window table (ingest/windows.zig): when each simulated
    /// instance switches, for `dynamic_ir_drop`. Needs `currents`.
    windows: ?[]const u8 = null,
    /// Temporary labels (short_labels.zig): seeds for short isolation in
    /// this run only.
    short_labels: ?[]const u8 = null,
    /// What the run will check, so load may leave out the flat store when
    /// nothing reads it (`hier_drc.need.flatNeed`); null always builds it.
    request: ?hier_drc.need.Request = null,
    /// How the DRC may run in groups inside the load (rule_groups.zig), of
    /// a run whose `request` selects its rules; null leaves every rule to
    /// the checks.
    groups: ?rule_groups.How = null,
    /// The cell whose subtree is checked (top_cell.zig): by default every
    /// root, flattened together; the command line asks for `.only`, which
    /// refuses a layout with several.
    top: top_cell.Top = .every,
    /// Early LVS (catalog LVS-082): every placed cell is a black box, as
    /// if the deck said `lvs blackbox "*"`, on both sides.
    every_cell_a_box: bool = false,
    /// LVS's comparison alone, cell by cell, without flattening (catalog
    /// LVS-010): under a deck stating `lvs hierarchical`, load reads the
    /// layout's hierarchy into `Loaded.hierarchy` and keeps the reference
    /// as read, building neither flat store nor flat reference, so neither
    /// 2^28 cap applies. The run then selects LVS alone and runs its
    /// comparison only: each layout check, which reads the flat
    /// extraction, is a refused rule run, and the stage is refused naming
    /// them (`lvs_by_cell.compareAlone`). Where
    /// the deck or the layout asks for what the comparison cannot do cell
    /// by cell (`lvs_by_cell.byCellReason`), load reads flat as without it
    /// and `Loaded.by_cell_because` says why.
    lvs_by_cell: bool = false,
};

/// Everything read from disk; every slice lives in the load arena.
pub const Loaded = struct {
    /// Every name the run knows, in the order the module doc gives.
    strings: StrTable,
    /// The layout's database unit; every deck length is on it.
    grid: Grid,
    /// The compiled deck: layers, connectivity, devices, stack, every rule typed.
    deck: CompiledDeck,
    /// The flattened layout, derived layers computed, on the deck's layer ids.
    store: GeometryStore,
    /// The layout's labels, placed and bound to polygons, and its black boxes.
    provenance: ingest.Provenance,
    /// One spelling per net name when `Inputs.netlist.case` is insensitive:
    /// the labels', the `lvs` statements' and the reference's names take it.
    /// Empty when case counts.
    net_names: ingest.NetNames = .{},
    /// The reference netlist, flattened below its unique top, or as read
    /// when load read the layout by cell (`Inputs.lvs_by_cell`); non-null
    /// exactly when `Inputs.reference` is non-empty.
    reference: ?ingest.netlist.Netlist,
    /// The reference as read, hierarchy kept, and its unique top: what a
    /// hierarchical comparison (`lvs hierarchical`) pairs with the layout's
    /// cells. Non-null exactly when `reference` is and its top is unique.
    reference_cells: ?ingest.netlist.Netlist = null,
    reference_top: ?ingest.netlist.SubcktId = null,
    /// Non-null exactly when `Inputs.intent` is.
    intent: ?ingest.intent.DesignIntent,
    /// Non-null exactly when `Inputs.currents` is.
    currents: ?ingest.currents.Currents = null,
    /// `Inputs.power`'s text, read as is; non-null exactly when it is.
    power: ?[]const u8 = null,
    /// `Inputs.vcd`'s path and bytes, read as is (an FSDB is refused by
    /// its name when the ERC stage reads it); non-null exactly when it is.
    vcd: ?[2][]const u8 = null,
    /// `Inputs.windows`'s text, read as is; non-null exactly when it is.
    windows: ?[]const u8 = null,
    /// The DEF and its LEFs, when the layout is a DEF.
    design: ?lefdef.Design,
    /// The parsed library `store` was flattened from, hierarchy intact, for
    /// the hierarchical DRC path; null when the layout came another way.
    library: ?ingest.gds.Library = null,
    /// `Inputs.short_labels` bound to shapes, ascending by shape; seen by
    /// short isolation alone.
    short_labels: []const ingest.provenance.Label = &.{},
    /// The layout as cells, when load left out the flat store: non-null
    /// exactly then, and `store` and `provenance` are empty.
    hierarchy: ?geom.hier.HierStore = null,
    /// Why load read flat although `Inputs.lvs_by_cell` asked; null when
    /// it read by cell, or was not asked.
    by_cell_because: ?[]const u8 = null,
    /// Why load built the flat store although `Inputs.request` asked;
    /// null when it did not, or was not asked.
    flat_need: ?hier_drc.need.Need = null,
    /// The hierarchy load read to decide `flat_need`, kept when it built
    /// the flat store all the same, so a hierarchical DRC reads it instead
    /// of reading it again (`hier_drc.agrees` asserts it counts to `store`).
    read_hierarchy: ?geom.hier.HierStore = null,
    /// ERC's rules checked cell by cell, when load left out the flat store
    /// with ERC selected (`hier_erc.checkCells`): the ERC stage reports them.
    erc_cells: ?hier_erc.Done = null,
    /// Why ERC's rules could not be checked cell by cell without the flat
    /// store, which load then built (`flat_need` is `.erc_cells`).
    erc_cells_because: ?[]const u8 = null,
    /// No layout was read (`Inputs.layout` empty): ERC checks `reference`
    /// alone, and `store` and `provenance` are empty.
    netlist_only: bool = false,
    /// The cell names the layout defines more than once, in string order,
    /// each read as the deck's `layout duplicate_cells` says; empty when
    /// none is, or the layout is a DEF.
    duplicate_cells: []const StrId = &.{},
    /// The cell names the checked layout places magnified (a GDSII `MAG`
    /// other than 1), each once, in name order, each read at the whole
    /// scaling its placements state; empty when none is.
    magnified: []const StrId = &.{},
    /// What the DRC found inside the load (rule_groups.zig); null when it
    /// kept one group. `store` then lacks the layers those rules alone read.
    early: ?rule_groups.Early = null,
};

/// One layout read with its deck: what `load` reads besides the reference
/// and the intent, and what a multi-die system reads per die. Its names are
/// in the string table it was read into; it lives in the load arena.
pub const Die = struct {
    grid: Grid,
    deck: CompiledDeck,
    store: GeometryStore,
    provenance: ingest.Provenance,
};

/// A deck a binary carries, built on the layout's grid into `strings` at the
/// point a deck file would be compiled.
pub const DeckFn = *const fn (gpa: Allocator, arena: Allocator, grid: Grid, strings: *StrTable, diag: *compile.Diag) compile.Error!CompiledDeck;

/// `Inputs.deck` equal to `name` builds `build` instead of reading a file.
pub const NamedDeck = struct { name: []const u8, build: DeckFn };

/// Which input a load error is about; its reader's field in `Diagnostic`.
pub const Stage = enum(u8) { layout, deck, reference, intent, currents, lefdef, labels, power, vcd, windows };

/// Where a load failed: the stage, the path at fault, and that reader's detail.
pub const Diagnostic = struct {
    stage: Stage = .layout,
    path: []const u8 = "",
    gds: ingest.gds.Diagnostic = .{},
    deck: compile.Diag = .{},
    netlist: ingest.netlist.Diagnostic = .{},
    intent: ingest.intent.Diagnostic = .{},
    currents: ingest.currents.Diagnostic = .{},
    lefdef: lefdef.Diagnostic = .{},
    /// Every stream pair the layout draws and the deck does not know, with
    /// the cells drawing them (`UnknownLayer`).
    unknown: []const ingest.layout.UnknownLayer = &.{},
    /// The cell selection's refusal (`SeveralRoots`, `UnknownCell`, `NotARoot`).
    top: top_cell.Diagnostic = .{},
    /// The temporary labels' line at fault (`BadShortLabel`), or whose
    /// label lies on no shape (`Unplaced`), from 1.
    line: u32 = 0,
};

/// Every reader's refusals, plus: a file that cannot be read
/// (`Unreadable`), two non-Verilog reference netlists (`SeveralNetlists`,
/// `path` the second), a DEF unit that is not a grid (`BadUnits`), the
/// top cell's selection (`top_cell.Error`), and a temporary label
/// malformed (`BadShortLabel`) or on no shape (`Unplaced`).
pub const Error = ingest.gds.Error || compile.Error || ingest.netlist.Error ||
    ingest.intent.Error || ingest.currents.Error || lefdef.Error || short_labels.Error ||
    top_cell.Error || error{ Unreadable, SeveralNetlists, BadUnits };

/// A deck read and not yet compiled (`readDeck`): a carried one's
/// builder, or the text of the file `path` and of every file it includes.
pub const DeckSource = struct { builtin: ?DeckFn, files: []const ingest.deck.DeckFile, path: []const u8 };

/// A layout's names and its deck compiled on its grid after them
/// (`prepare`): what `loadPrepared` reads that layout, or an edit of it,
/// with, compiling no deck again.
pub const Prepared = struct { strings: StrTable, grid: Grid, deck: CompiledDeck };

/// Reads every input (module doc), the layout from `inputs.layout`.
pub fn load(gpa: Allocator, load_arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, decks: []const NamedDeck, diag: *Diagnostic) Error!Loaded {
    return loadFrom(gpa, load_arena, io, dir, inputs, null, decks, diag);
}

/// `load`, with the layout given as GDSII bytes (`inputs.layout` only names
/// it): what a layout edit checks before writing it.
pub fn loadBytes(gpa: Allocator, load_arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, gds: []const u8, decks: []const NamedDeck, diag: *Diagnostic) Error!Loaded {
    return loadFrom(gpa, load_arena, io, dir, inputs, gds, decks, diag);
}

/// Reads one layout and its deck file into `strings`, as `load` does: the
/// deck file, then the layout's bytes, then `readDie`.
pub fn loadDie(gpa: Allocator, load_arena: Allocator, io: std.Io, dir: std.Io.Dir, layout: []const u8, deck: []const u8, strings: *StrTable, diag: *Diagnostic) Error!Die {
    const text = try readFile(load_arena, io, dir, deck, .deck, diag);
    const bytes = try readGds(gpa, io, dir, layout, diag);
    defer gpa.free(bytes);
    return readDie(load_arena, bytes, text, deck, strings, diag);
}

/// Reads GDSII `gds` and the deck text `deck` (named `deck_file` in its
/// diagnostic) into `strings`, layout names first: flattened through the
/// deck, layers derived, labels bound. A die is one design: a layout with
/// several top cells is refused (`SeveralRoots`, `diag.top` naming them),
/// as the command line refuses one.
pub fn readDie(load_arena: Allocator, gds: []const u8, deck: []const u8, deck_file: []const u8, strings: *StrTable, diag: *Diagnostic) Error!Die {
    diag.* = .{ .stage = .layout };
    var parsed = try parseKeeping(load_arena, gds, strings, &diag.gds);
    var out: Die = .{ .grid = try parsed.grid(&diag.gds), .deck = undefined, .store = .empty, .provenance = .{} };
    // One text: an `include` in it names a file not read (`loadDie` and
    // its callers hand the deck as bytes).
    const files = [_]ingest.deck.DeckFile{.{ .name = deck_file, .text = deck }};
    out.deck = try compileDeck(load_arena, .{ .builtin = null, .files = &files, .path = deck_file }, out.grid, strings, diag);
    diag.* = .{ .stage = .layout };
    var settled: std.ArrayList(StrId) = .empty;
    try ingest.gds.duplicate_cells.settle(load_arena, &parsed, out.deck.deck.layout.duplicate_cells, &settled, &diag.gds);
    const lib = try top_cell.select(load_arena, &parsed, strings, .only, &diag.top);
    var tags: std.ArrayList(u64) = .empty;
    ingest.layout.flattenInto(load_arena, &lib, &out.deck.deck.layers, strings, .reject, out.deck.deck.layout.text_depth, &out.store, &out.provenance, &tags, &diag.gds) catch |e| return withUnknown(load_arena, e, &lib, &out.deck.deck, strings, diag);
    try ingest.layout.deriveLayersInto(load_arena, &out.store, &out.deck.deck.layers, &out.provenance, strings, tags.items);
    diag.stage = .labels;
    // Label texts follow the deck's text policy before anything reads them (catalog LVS-001).
    try ingest.applyTextPolicy(load_arena, &out.provenance, strings, out.deck.deck.layout.text);
    if (out.deck.deck.lvs.virtual_colon) out.deck.deck.lvs.colon_names = try ingest.stripColons(load_arena, &out.provenance, strings);
    try portNamesInto(load_arena, &out.deck.deck, &out.provenance, &out.store, strings);
    try ingest.resolveLabels(load_arena, &out.provenance, &out.store, &out.deck.deck.connectivity);
    return out;
}

/// Compiles one deck with no layout, a carried one by name or a file
/// under `dir`, on `grid` into `strings`: the reader, the refusals and the
/// `diag` a run's load gives for the same deck. The deck lives in
/// `load_arena`.
pub fn loadDeck(load_arena: Allocator, io: std.Io, dir: std.Io.Dir, deck: []const u8, grid: Grid, decks: []const NamedDeck, strings: *StrTable, diag: *Diagnostic) Error!CompiledDeck {
    const d = try readDeck(load_arena, io, dir, deck, decks, diag);
    return compileDeck(load_arena, d, grid, strings, diag);
}

/// A carried deck named `deck`, else the text of the file `deck` and of
/// every file it includes, read into `load_arena`, compiled by nothing yet.
pub fn readDeck(arena: Allocator, io: std.Io, dir: std.Io.Dir, deck: []const u8, decks: []const NamedDeck, diag: *Diagnostic) Error!DeckSource {
    const builtin: ?DeckFn = for (decks) |d| (if (std.mem.eql(u8, d.name, deck)) break d.build) else null;
    if (builtin != null) return .{ .builtin = builtin, .files = &.{}, .path = deck };
    // The deck file, then each file its `include` lines name; one that
    // cannot be read is the parser's coded error at the line naming it.
    var files = try ingest.deck.Files.init(arena, deck, try readFile(arena, io, dir, deck, .deck, diag));
    while (try files.next(arena)) |path| {
        const text = dir.readFileAlloc(io, path, arena, .unlimited) catch |err| if (err == error.OutOfMemory) return error.OutOfMemory else null;
        try files.provide(arena, path, text);
    }
    return .{ .builtin = null, .files = files.list.items, .path = deck };
}

/// `source` compiled on `grid` into `strings`, in `arena`: what a load
/// does with the deck it read, the refusal in `diag` at the deck stage.
pub fn compileDeck(arena: Allocator, d: DeckSource, grid: Grid, strings: *StrTable, diag: *Diagnostic) Error!CompiledDeck {
    diag.* = .{ .stage = .deck, .path = d.path };
    if (d.builtin) |build| return build(arena, arena, grid, strings, &diag.deck);
    return compile.compileFiles(arena, arena, d.files, grid, strings, &diag.deck);
}

/// `gds`'s names and `source` compiled on its grid after them, in
/// `load_arena`: the deck compiled once for every `loadPrepared` of this
/// layout and of its edits. `layout` names the bytes in `diag`.
pub fn prepare(load_arena: Allocator, layout: []const u8, gds: []const u8, source: DeckSource, diag: *Diagnostic) Error!Prepared {
    var out: Prepared = .{ .strings = .empty, .grid = undefined, .deck = undefined };
    diag.* = .{ .stage = .layout, .path = layout };
    const lib = try parseKeeping(load_arena, gds, &out.strings, &diag.gds);
    out.grid = try lib.grid(&diag.gds);
    out.deck = try compileDeck(load_arena, source, out.grid, &out.strings, diag);
    assert(out.strings.count() > 0 or lib.cells.len == 0);
    return out;
}

/// `loadBytes` with the deck `prepare` compiled: the layout `gds`, which
/// is the prepared one or an edit of it that adds and removes shapes
/// alone (asserted: it names no new string, on the same grid), read into
/// a copy of the prepared names, so every `StrId` is the one a `load` of
/// the same bytes gives. No deck file is read and none is compiled.
pub fn loadPrepared(gpa: Allocator, load_arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, gds: []const u8, prepared: *const Prepared, diag: *Diagnostic) Error!Loaded {
    assert(inputs.layout.len > 0 and !isDef(inputs.layout));
    var out: Loaded = .{ .strings = .empty, .grid = prepared.grid, .deck = prepared.deck, .store = .empty, .provenance = .{}, .reference = null, .intent = null, .design = null };
    for (0..prepared.strings.count()) |at| _ = try out.strings.intern(load_arena, prepared.strings.resolve(@fromBackingInt(@intCast(at))));
    diag.* = .{ .stage = .layout, .path = inputs.layout };
    var lib = try parseKeeping(load_arena, gds, &out.strings, &diag.gds);
    assert(out.strings.count() == prepared.strings.count());
    assert((try lib.grid(&diag.gds)).dbu_per_um == prepared.grid.dbu_per_um);
    var settled: std.ArrayList(StrId) = .empty;
    try ingest.gds.duplicate_cells.settle(load_arena, &lib, out.deck.deck.layout.duplicate_cells, &settled, &diag.gds);
    out.duplicate_cells = settled.items;
    return finish(gpa, load_arena, io, dir, inputs, &lib, &out, diag);
}

/// Whether `layout` names a DEF (`*.def`, any case).
pub fn isDef(layout: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(layout, ".def");
}

/// Interns every LVS, integration and ERC-E14 report rule id, so the checks (which
/// read `Loaded` shared) find them. A `Loaded` built another way calls it
/// before `runChecks`.
pub fn internReportIds(gpa: Allocator, strings: *StrTable) Allocator.Error!void {
    try check.lvs.internRuleIds(gpa, strings);
    for (integration.rule_ids) |name| _ = try strings.intern(gpa, name);
    _ = try strings.intern(gpa, check.erc.check_.budget_unused_id);
}

/// `out.hierarchy` from `lib` when `request`'s run reads no flat store
/// (`hier_drc.need.flatNeed`), else the reason in `out.flat_need`. A
/// layout the hierarchical reader refuses, or a root label it would, is
/// left to the flattener, which reports its own error if it has one.
/// `out.deck` is compiled and `out.design` set; `load` calls it before
/// flattening, and a caller timing the phases apart calls it the same way.
pub fn loadHierarchy(arena: Allocator, lib: *const ingest.gds.Library, request: hier_drc.need.Request, out: *Loaded) Allocator.Error!void {
    assert(out.hierarchy == null);
    const need = hier_drc.need;
    const def = out.design != null;
    out.flat_need = need.deckNeed(request, &out.deck, def);
    if (out.flat_need != null) return;
    var hs: geom.hier.HierStore = .empty;
    var diag: ingest.gds.Diagnostic = .{};
    const layers = &out.deck.deck.layers;
    const read = if (ingest.layout.hierarchyInto(arena, lib, layers, .reject, &hs, &diag)) |_| true else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => false,
    };
    const labelled = ingest.layout.rootLabelsOn(arena, lib, layers, .reject, out.deck.deck.connectivity.label_layer, &diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => true,
    };
    out.flat_need = need.flatNeed(request, &out.deck, def, if (read) &hs else null, labelled);
    if (out.flat_need == null) {
        out.hierarchy = hs;
    } else if (read) out.read_hierarchy = hs else hs.deinit(arena);
    assert((out.hierarchy == null) != (out.flat_need == null));
}

/// `err`, a flattener's refusal of `lib`; for `UnknownLayer`, with every
/// pair it would refuse in `diag.unknown`, not the first alone.
pub fn withUnknown(arena: Allocator, err: ingest.gds.Error, lib: *const ingest.gds.Library, deck: *const ingest.deck.Deck, strings: *const StrTable, diag: *Diagnostic) ingest.gds.Error {
    if (err != error.UnknownLayer) return err;
    var rows: std.ArrayList(ingest.layout.UnknownLayer) = .empty;
    try ingest.layout.unknownInto(arena, lib, &deck.layers, strings, deck.layout.text_depth, &rows);
    assert(rows.items.len > 0);
    diag.unknown = rows.items;
    return err;
}

/// A layout held whole, read as `ingest.gds.Library.parse` reads it
/// except that cells of one name are kept for the deck to settle
/// (`ingest.gds.duplicate_cells.settle`).
pub fn parseKeeping(arena: Allocator, bytes: []const u8, strings: *StrTable, diag: *ingest.gds.Diagnostic) Error!ingest.gds.Library {
    if (ingest.oasis.isOasis(bytes)) return ingest.oasis.parse(arena, bytes, .{ .duplicates = .keep }, strings, diag);
    var reader: std.Io.Reader = .fixed(bytes);
    var src: ingest.gds.stream.Source = .{ .reader = &reader, .duplicates = .keep };
    return ingest.gds.stream.records(arena, &src, strings, diag);
}

// ---- private ----

/// ERC's rules checked cell by cell into `out.erc_cells`, on a run that
/// left out the flat store; when they cannot be (`hier_erc.checkCells`
/// says why, into `out.erc_cells_because`), the store is built after all
/// and the hierarchy kept for DRC (`flat_need` `.erc_cells`).
fn ercCellsInto(arena: Allocator, out: *Loaded) Allocator.Error!void {
    assert(out.hierarchy != null and out.library != null);
    var done: hier_erc.Done = .{};
    if (try hier_erc.checkCells(arena, arena, .{ .rs = &out.deck.erc, .loaded = out }, &done.violations, &done.runs, &done.spared, &done.trace)) |why| {
        out.erc_cells_because = why;
        out.flat_need = .{ .why = .erc_cells };
        out.read_hierarchy = out.hierarchy;
        out.hierarchy = null;
        return;
    }
    out.erc_cells = done;
}

/// One spelling for each net name, for `Inputs.netlist.case` insensitive:
/// `written`'s first, then `labels`', then the `lvs` statements', which are
/// respelled here.
fn netNamesInto(arena: Allocator, written: []const StrId, labels: []const ingest.provenance.PlacedLabel, out: *Loaded) Allocator.Error!void {
    var names: std.ArrayList(StrId) = .empty;
    try names.appendSlice(arena, written);
    for (labels) |l| try names.append(arena, l.name);
    out.net_names = try .read(arena, &out.strings, names.items, &out.deck.deck.lvs);
}

/// Under `lvs port_text`, the names its layers' labels give, within the
/// shapes of the `lvs port_polygon` layers when it states any, into the
/// deck's `port_names` (catalog LVS-022); nothing otherwise.
fn portNamesInto(arena: Allocator, deck: *ingest.deck.Deck, provenance: *const ingest.Provenance, store: *const geom.GeometryStore, strings: *const StrTable) Allocator.Error!void {
    if (deck.lvs.port_text.len == 0) return;
    // Lowering refused a port text or polygon layer the deck does not declare.
    const layers = try arena.alloc(geom.LayerId, deck.lvs.port_text.len);
    for (deck.lvs.port_text, layers) |name, *layer| layer.* = deck.layers.id(strings, strings.resolve(name)).?;
    const polygons = try arena.alloc(geom.LayerId, deck.lvs.port_polygon.len);
    for (deck.lvs.port_polygon, polygons) |name, *layer| layer.* = deck.layers.id(strings, strings.resolve(name)).?;
    deck.lvs.port_names = try ingest.portNames(arena, provenance, layers, store, polygons);
}

/// The names of the cells `lib` places with a magnification, each once,
/// in name order (catalog DRC-124).
fn magnifiedCells(arena: Allocator, lib: *const ingest.gds.Library, strings: *const StrTable) Allocator.Error![]const StrId {
    var out: std.ArrayList(StrId) = .empty;
    for (lib.refs.items(.place), lib.refs.items(.cell)) |place, cell| {
        assert(place.mag >= 1);
        if (place.mag != 1) try out.append(arena, cell);
    }
    std.mem.sort(StrId, out.items, strings, nameLess);
    var kept: usize = 0;
    for (out.items) |name| {
        if (kept != 0 and out.items[kept - 1] == name) continue;
        out.items[kept] = name;
        kept += 1;
    }
    assert(kept <= lib.refs.len);
    return out.items[0..kept];
}

fn nameLess(strings: *const StrTable, a: StrId, b: StrId) bool {
    return std.mem.lessThan(u8, strings.resolve(a), strings.resolve(b));
}

fn loadFrom(gpa: Allocator, arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, gds: ?[]const u8, decks: []const NamedDeck, diag: *Diagnostic) Error!Loaded {
    const deck_in = try readDeck(arena, io, dir, inputs.deck, decks, diag);

    var out: Loaded = .{ .strings = .empty, .grid = undefined, .deck = undefined, .store = .empty, .provenance = .{}, .reference = null, .intent = null, .design = null };
    if (inputs.layout.len == 0) {
        // A netlist alone: no layout to read, so no store and no labels.
        assert(inputs.reference.len > 0);
        out.grid = netlist_grid;
        out.netlist_only = true;
        out.deck = try compileDeck(arena, deck_in, out.grid, &out.strings, diag);
        var read = try readRest(gpa, arena, io, dir, inputs, &out, diag);
        // Each device's full name, which a finding names it by.
        if (read.reference.?.subcktCount() == 1) try check.erc.netlist.internNamesInto(arena, &read.reference.?, &read.strings);
        return read;
    }
    // ponytail: the parsed library interns into `strings`, so it shares the
    // load arena and outlives its last read; a second table if that matters.
    const parsed = if (gds == null and isDef(inputs.layout))
        try readDefLayout(gpa, arena, io, dir, inputs, deck_in, &out, diag)
    else blk: {
        diag.* = .{ .stage = .layout, .path = inputs.layout };
        // Layout strings are interned before the deck's, which fixes every
        // StrId. A file is streamed through a window, never held whole.
        // Duplicate cells are kept until the deck says how to read them.
        var lib = if (gds) |bytes|
            try parseKeeping(arena, bytes, &out.strings, &diag.gds)
        else
            try ingest.gds.readFile(gpa, arena, io, dir, inputs.layout, .keep, &out.strings, &diag.gds);
        out.grid = try lib.grid(&diag.gds);
        out.deck = try compileDeck(arena, deck_in, out.grid, &out.strings, diag);
        diag.* = .{ .stage = .layout, .path = inputs.layout };
        var settled: std.ArrayList(StrId) = .empty;
        try ingest.gds.duplicate_cells.settle(arena, &lib, out.deck.deck.layout.duplicate_cells, &settled, &diag.gds);
        out.duplicate_cells = settled.items;
        break :blk lib;
    };

    return finish(gpa, arena, io, dir, inputs, &parsed, &out, diag);
}

/// Everything after the deck is compiled and the library's duplicate
/// cells settled: the checked cell's subtree, its hierarchy alone when
/// nothing reads the flat store, else flattened, derived, boxed and
/// labelled; then `readRest`.
fn finish(gpa: Allocator, arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, parsed: *const ingest.gds.Library, out: *Loaded, diag: *Diagnostic) Error!Loaded {
    if (inputs.every_cell_a_box) {
        out.deck.deck.lvs.blackbox = &.{"*"};
        out.deck.deck.lvs.blackbox_side = &.{};
    }
    // The files beside the deck name nets, instances and points, and a
    // temporary label a conductor, which every run reads: none adds a layer.
    if (inputs.request) |request| if (request.select) |sel| {
        out.deck.deck.layers.uses = try reads.usesOf(arena, &out.deck, &out.strings, sel);
    };
    out.provenance.deck_includes = out.deck.deck.includes;
    out.provenance.deck_layermaps = out.deck.deck.layermaps;
    // The checked cell's subtree; the hierarchy alone when nothing reads
    // the flat store, else flatten, derive, black boxes, labels.
    diag.* = .{ .stage = .layout, .path = inputs.layout };
    const lib = try top_cell.select(arena, parsed, &out.strings, inputs.top, &diag.top);
    out.magnified = try magnifiedCells(arena, &lib, &out.strings);
    if (inputs.lvs_by_cell) {
        // LVS cell by cell: the hierarchy alone, or why not.
        out.by_cell_because = try lvs_by_cell.hierarchyInto(arena, &lib, inputs, out);
    } else if (inputs.request) |request| {
        // Temporary labels bind to the flat store's shapes.
        var asked = request;
        asked.short_labels = inputs.short_labels != null;
        asked.erc_inputs = inputs.intent != null or inputs.currents != null or inputs.power != null or inputs.vcd != null or inputs.windows != null;
        try loadHierarchy(arena, &lib, asked, out);
    }
    out.library = lib;
    // Naming respells the deck's lists; a run ERC sends back to the flat
    // store names again, from the deck's own.
    const stated = out.deck.deck.lvs;
    if (out.hierarchy) |*hs| if (inputs.netlist.case == .insensitive) {
        var labels: std.ArrayList(ingest.provenance.PlacedLabel) = .empty;
        for (hs.roots.items) |root| try hier_lvs.topLabelsInto(arena, &lib, root, &out.deck.deck.layers, &labels);
        try netNamesInto(arena, &.{}, labels.items, out);
    };
    if (out.hierarchy != null and inputs.request != null and inputs.request.?.erc) try ercCellsInto(arena, out);
    if (out.hierarchy == null) {
        // Flatten, derive, black boxes, labels.
        out.deck.deck.lvs = stated;
        diag.* = .{ .stage = .layout, .path = inputs.layout };
        const layers = &out.deck.deck.layers;
        // The boxes first: flattening records the rows each one draws.
        try ingest.layout.blackBoxesInto(arena, &lib, try boxPatterns(arena, &out.deck.deck.lvs, true), layers, &out.strings, &out.provenance, &diag.gds);
        // Built and derived on `gpa`, which takes back what a column grows
        // past and a freed layer held; the arena gets the finished columns.
        var work: GeometryStore = .empty;
        defer work.deinit(gpa);
        var cell_tags: std.ArrayList(u64) = .empty;
        defer cell_tags.deinit(gpa);
        ingest.layout.drawnInto(gpa, arena, &lib, layers, &out.strings, .reject, out.deck.deck.layout.text_depth, &work, &out.provenance, &cell_tags, &diag.gds) catch |e| return withUnknown(arena, e, &lib, &out.deck.deck, &out.strings, diag);
        if (inputs.groups) |how| if (inputs.request) |request| if (request.select) |sel| {
            out.early = rule_groups.run(gpa, arena, how, sel, out, &work, cell_tags.items);
        };
        try ingest.layout.derivedInto(gpa, arena, layers, &out.strings, &out.provenance, cell_tags.items, &work, &out.store, &diag.gds);
        diag.stage = .labels;
        // Label texts follow the deck's text policy (catalog LVS-001); colon
        // labels lose their colon before they bind (catalog LVS-002).
        try ingest.applyTextPolicy(arena, &out.provenance, &out.strings, out.deck.deck.layout.text);
        if (out.deck.deck.lvs.virtual_colon) out.deck.deck.lvs.colon_names = try ingest.stripColons(arena, &out.provenance, &out.strings);
        if (inputs.netlist.case == .insensitive) {
            const placed = out.provenance.placed.items(.name);
            const pins = out.provenance.box_pins_placed.items;
            try netNamesInto(arena, placed, pins, out);
            for (placed) |*name| name.* = out.net_names.of(&out.strings, name.*);
            for (pins) |*pin| pin.name = out.net_names.of(&out.strings, pin.name);
        }
        try portNamesInto(arena, &out.deck.deck, &out.provenance, &out.store, &out.strings);
        try ingest.resolveLabels(arena, &out.provenance, &out.store, &out.deck.deck.connectivity);
    }

    return readRest(gpa, arena, io, dir, inputs, out, diag);
}

/// The reference, the intent, the report ids, the currents, the power
/// table and the temporary labels, after the layout (or without one).
fn readRest(gpa: Allocator, arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, out: *Loaded, diag: *Diagnostic) Error!Loaded {
    assert(inputs.layout.len > 0 or inputs.reference.len > 0);
    if (inputs.reference.len != 0) out.reference = try readReference(gpa, arena, io, dir, inputs.reference, inputs.netlist, &out.deck.deck, &out.strings, out, diag);
    if (inputs.intent) |path| {
        diag.* = .{ .stage = .intent, .path = path };
        out.intent = try ingest.intent.readIntent(arena, arena, io, dir, path, &out.strings, &diag.intent);
    }
    try internReportIds(arena, &out.strings);
    if (inputs.currents) |path| {
        diag.* = .{ .stage = .currents, .path = path };
        out.currents = try ingest.currents.readCurrents(arena, arena, io, dir, path, &out.strings, &diag.currents);
    }
    if (inputs.power) |path| out.power = try readFile(arena, io, dir, path, .power, diag);
    if (inputs.vcd) |path| out.vcd = .{ path, try readFile(arena, io, dir, path, .vcd, diag) };
    if (inputs.windows) |path| out.windows = try readFile(arena, io, dir, path, .windows, diag);
    if (inputs.short_labels) |path| {
        const text = try readFile(arena, io, dir, path, .labels, diag);
        diag.* = .{ .stage = .labels, .path = path };
        const d = &out.deck.deck;
        out.short_labels = try short_labels.bindInto(arena, text, out.grid, &d.layers, &d.connectivity, &out.store, &out.strings, &diag.line);
    }
    assert((out.reference != null) == (inputs.reference.len != 0));
    return out.*;
}

fn readFile(arena: Allocator, io: std.Io, dir: std.Io.Dir, path: []const u8, stage: Stage, diag: *Diagnostic) Error![]const u8 {
    return dir.readFileAlloc(io, path, arena, .unlimited) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        diag.* = .{ .stage = stage, .path = path };
        return error.Unreadable;
    };
}

fn readGds(gpa: Allocator, io: std.Io, dir: std.Io.Dir, path: []const u8, diag: *Diagnostic) Error![]u8 {
    diag.* = .{ .stage = .layout, .path = path };
    return ingest.gds.readGdsBytes(gpa, io, dir, path);
}

/// A DEF states its grid in its UNITS; its LEFs are read on it, then the
/// deck, whose layers the design is drawn on as GDSII and parsed back.
fn readDefLayout(gpa: Allocator, arena: Allocator, io: std.Io, dir: std.Io.Dir, inputs: Inputs, deck_in: DeckSource, out: *Loaded, diag: *Diagnostic) Error!ingest.gds.Library {
    const text = try readFile(arena, io, dir, inputs.layout, .lefdef, diag);
    diag.* = .{ .stage = .lefdef, .path = inputs.layout };
    const dbu = try lefdef.defUnits(arena, text, &diag.lefdef);
    var lef: lefdef.Lef = .{};
    for (inputs.lef) |path| {
        const lef_text = try readFile(arena, io, dir, path, .lefdef, diag);
        diag.* = .{ .stage = .lefdef, .path = path };
        try lefdef.readLefInto(arena, lef_text, dbu, &lef, &diag.lefdef);
    }
    diag.* = .{ .stage = .lefdef, .path = inputs.layout };
    const def = try lefdef.readDef(arena, text, &lef, &diag.lefdef);
    out.grid = Grid.init(dbu) catch return error.BadUnits;
    out.deck = try compileDeck(arena, deck_in, out.grid, &out.strings, diag);
    // A deck file's layer with no diagonal rule of a kind reads the LEF's.
    if (deck_in.builtin == null) {
        var extra: std.ArrayList(u8) = .empty;
        diag.* = .{ .stage = .lefdef, .path = inputs.layout };
        if (try drc_lef.diagonalRulesInto(arena, &lef, &out.deck, &out.strings, dbu, &extra) > 0) {
            const files = try arena.dupe(ingest.deck.DeckFile, deck_in.files);
            files[0].text = try std.mem.concat(arena, u8, &.{ files[0].text.?, "\n", extra.items });
            out.deck = try compileDeck(arena, .{ .builtin = null, .files = files, .path = deck_in.path }, out.grid, &out.strings, diag);
        }
    }
    // A routing layer the deck gives no pex row reads the LEF's RC.
    _ = try pex_lef.defaultsInto(arena, &lef, &out.deck.deck, &out.strings);
    diag.* = .{ .stage = .lefdef, .path = inputs.layout };
    const flat = try lefdef.flatten(arena, &def, &lef, &diag.lefdef);
    const bytes = try lefdef.toGds(gpa, flat, dbu, def.design, &out.deck.deck.layers, &out.deck.deck.connectivity, &out.strings, &diag.lefdef);
    defer gpa.free(bytes);
    out.design = .{ .def = def, .lef = lef };
    diag.* = .{ .stage = .layout, .path = inputs.layout };
    return ingest.gds.Library.parse(arena, bytes, &out.strings, &diag.gds);
}

/// The reference files: `.v` structural Verilog, any other one SPICE or
/// Spectre netlist (`.scs`/`.spectre` decide the dialect only when no
/// subcircuit opener does). LVS compares leaf devices, so the netlist is
/// flattened below its unique top but for the deck's black boxes; with no
/// unique top it is kept, and LVS reports that instead of guessing; by
/// cell (`out.hierarchy` set) it is kept too. The read hierarchy and its
/// top go to `out.reference_cells`.
fn readReference(gpa: Allocator, arena: Allocator, io: std.Io, dir: std.Io.Dir, paths: []const []const u8, options: ingest.netlist.Options, d: *const ingest.deck.Deck, strings: *StrTable, out: *Loaded, diag: *Diagnostic) Error!ingest.netlist.Netlist {
    var netlist: ?reference_.Text = null;
    var netlist_path: []const u8 = "";
    var verilog: std.ArrayList([]const u8) = .empty;
    for (paths) |path| {
        const text = try readFile(arena, io, dir, path, .reference, diag);
        const ext = std.fs.path.extension(path);
        if (std.mem.eql(u8, ext, ".v")) {
            try verilog.append(arena, text);
            continue;
        }
        if (netlist != null) {
            diag.* = .{ .stage = .reference, .path = path };
            return error.SeveralNetlists;
        }
        // The netlist and every file it includes, paths relative to `dir`.
        const dialect = reference_.dialectOf(text, std.mem.eql(u8, ext, ".scs") or std.mem.eql(u8, ext, ".spectre"));
        diag.* = .{ .stage = .reference, .path = path };
        netlist = .{ .files = try ingest.netlist.gather(arena, gpa, io, dir, .{ .path = path, .text = text }, dialect, &diag.netlist), .dialect = dialect };
        netlist_path = path;
    }
    diag.* = .{ .stage = .reference, .path = if (netlist != null) netlist_path else paths[0] };
    // An error in an included file names that file.
    errdefer if (diag.netlist.path().len != 0) {
        diag.path = arena.dupe(u8, diag.netlist.path()) catch diag.path;
    };
    // A reference-side black box called and never defined is a
    // placeholder, its ports numbered (report id L29).
    const boxed = try boxPatterns(arena, &d.lvs, false);
    var reading = options;
    reading.placeholders = boxed;
    reading.layout_names = try out.net_names.keptInto(arena);
    const read = try reference_.readReferences(arena, gpa, netlist, verilog.items, &d.devices, reading, strings, &diag.netlist);
    const top = read.top orelse return read.netlist;
    out.reference_cells = read.netlist;
    out.reference_top = top;
    if (out.hierarchy != null) return read.netlist;
    return ingest.netlist.flattenTopWith(arena, &read.netlist, top, boxed, strings, &diag.netlist);
}

/// The `lvs blackbox` patterns that box the layout (`layout` true) or the
/// reference, in deck order.
fn boxPatterns(arena: Allocator, controls: *const ingest.deck.LvsControls, layout: bool) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (controls.blackbox, 0..) |pattern, row| if (controls.boxesOn(row, layout)) try out.append(arena, pattern);
    return out.items;
}
