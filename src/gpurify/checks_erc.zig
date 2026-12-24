//! The ERC stage: a loaded and extracted design → its ERC findings and rule
//! records appended to `Outputs`. Ported from src/engine/run.rs (`run_erc`,
//! `antenna_pins`, `design_extent`, `sign_off_temperature`).
//!
//! Intent finds nets by label, and a net with two labels is two named nets
//! shorted: design intent on it refuses the stage. A layout with no
//! geometry has no die to divide a density by, so ERC skips. Otherwise ERC
//! refuses row by row (a supply grid that cannot be built or solved refuses
//! the rows that read it). With a simulator's terminal currents, LVS
//! places them first (currents.zig), and a file it cannot place refuses
//! the stage; so does a power table (`--power`, power_table.zig) it cannot
//! place, and one it places heats the thermal map. A converged map is
//! copied to `Outputs.thermal`. A VCD dump or a timing-window table
//! (`--vcd`, `--windows`) is placed on the instances `--currents` names
//! and times `dynamic_ir_drop`'s pulses; one it cannot place refuses the
//! stage. The first walked RLC `dynamic_ir_drop` row's report is copied to
//! `Outputs.dynamic`. The simulated rows' benches run before the check
//! (simulate.zig); no simulator, or none on PATH, refuses those rows,
//! each with its reason in `Outputs.refusals`. The `substrate_noise` rows
//! are answered on PEX's substrate network first (substrate/noise.zig),
//! their CSV copied to `Outputs.noise_map` when asked.
//!
//! Under `How.hierarchical` the `.cell` kinds' rows run cell by cell
//! (hier_erc/root.zig) and the rest on the flat extraction; when the
//! hierarchy cannot hold the flat answer every row runs flat, the reason
//! in `Outputs.erc_flat_because`. When load left out the flat layout it
//! checked those rows already (`Loaded.erc_cells`, every row `.cell`), and
//! the stage reports them.
//!
//! Contents:
//! - `pub const How = struct { dynamic_waves, hierarchical, noise_map }`
//! - `pub fn runErc(scratch: Allocator, gpa: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, options: CompareOptions, simulator: ?Simulator, deselected: []const StrId, how: How,
//!   out: *Outputs) Allocator.Error!StageStatus`
//! - `pub fn designExtent(loaded: *const Loaded) Bbox`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const ingest = @import("ingest");
const lefdef = ingest.lefdef;
const check = @import("check");
const erc = check.erc;
const report = check.report;
const MacroPinAntenna = erc.antenna.tables.MacroPinAntenna;
const PinValue = erc.antenna.tables.PinValue;
const Loaded = @import("load.zig").Loaded;
const erc_lost = @import("erc_lost.zig");
const Extracted = @import("extracted.zig").Extracted;
const CompareOptions = check.lvs.CompareOptions;
const placeCurrents = @import("currents.zig").placeCurrents;
const placePower = @import("power_table.zig").placePower;
const simulate = @import("simulate.zig");
const pex_unstated = @import("pex_unstated.zig");
const substrate_noise = @import("substrate/noise.zig");
const Simulator = simulate.Simulator;
const StrId = geom.StrId;
const run_ = @import("run.zig");
const Outputs = run_.Outputs;
const StageStatus = run_.StageStatus;
const hier_erc = @import("hier_erc/root.zig");

/// How the stage runs: whether the RLC walk keeps its waves, and whether
/// the `.cell` kinds run cell by cell.
pub const How = struct { dynamic_waves: bool = false, hierarchical: bool = false, noise_map: bool = false };

/// Why ERC skips a layout with no geometry.
const no_die = "the layout holds no geometry, so no die boundary bounds a density";

/// One placed macro pin wanting its polygon: its conductor, its shape's
/// bbox and its values.
const Wanted = struct { layer: LayerId, bbox: [4]i64, values: []const PinValue };

const Key = struct {
    wanted: []const Wanted,
    key: [4]i64,
    fn below(k: Key, w: u32) bool {
        return std.mem.order(i64, &k.wanted[w].bbox, &k.key) == .lt;
    }
};

pub fn runErc(scratch: Allocator, gpa: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, options: CompareOptions, simulator: ?Simulator, deselected: []const StrId, how: How, out: *Outputs) Allocator.Error!StageStatus {
    if (loaded.netlist_only) return runNetlistErc(scratch, run_arena, loaded, out);
    if (loaded.erc_cells) |*done| return reportCells(run_arena, loaded, done, out);
    if (loaded.intent != null) if (extracted.ports.shortedNet()) |net| {
        var names: std.ArrayList(u8) = .empty;
        for (extracted.ports.namesOf(net), 0..) |name, i| {
            if (i != 0) try names.appendSlice(run_arena, ", ");
            try names.appendSlice(run_arena, loaded.strings.resolve(name));
        }
        return .{ .refused = try std.fmt.allocPrint(run_arena, "one net carries the labels {s}, a short between named nets, so design intent cannot say which of them it is", .{names.items}) };
    };
    const die = designExtent(loaded);
    if (die.isEmpty()) return .{ .skipped = no_die };

    var why: []const u8 = "";
    const pins = antennaPins(scratch, run_arena, loaded, &why) catch |err| switch (err) {
        error.UndefinedLayer => return .{ .refused = why },
        error.OutOfMemory => return error.OutOfMemory,
    };
    var placed: erc.TerminalCurrents = .{};
    if (loaded.currents != null) placed = placeCurrents(scratch, run_arena, loaded, extracted, options, &why) catch |err| switch (err) {
        error.Refused => return .{ .refused = why },
        error.OutOfMemory => return error.OutOfMemory,
    };
    var activity: erc.power.switching.Activity = .{};
    const switching = loaded.vcd != null or loaded.windows != null;
    if (switching) activity = placeActivity(run_arena, loaded, placed.name, &why) catch |err| switch (err) {
        error.Refused => return .{ .refused = why },
        error.OutOfMemory => return error.OutOfMemory,
    };
    var dynamic: erc.power.drops.DynamicOut = .{ .want_waves = how.dynamic_waves };
    defer dynamic.deinit(scratch);
    var heat: erc.thermal.out.Heat = .{};
    if (loaded.power) |table| heat = placePower(scratch, run_arena, table, loaded, extracted, options, &why) catch |err| switch (err) {
        error.Refused => return .{ .refused = why },
        error.OutOfMemory => return error.OutOfMemory,
    };
    var simulation: simulate.Simulation = .{};
    defer simulation.deinit(scratch);
    const simulated = try simulate.simulateInto(scratch, run_arena, loaded, extracted, simulator, deselected, &simulation, &out.refusals);
    const deck = &loaded.deck.deck;
    var thermal: erc.thermal.out.ThermalOut = .{};
    defer thermal.deinit(scratch);
    const distances = try ldeDistances(scratch, loaded, extracted);
    defer scratch.free(distances);
    const noise = try substrate_noise.answersInto(scratch, run_arena, loaded, extracted, die, how.noise_map, &out.refusals);
    var unresolved: std.ArrayList(erc.Unresolved) = .empty;
    defer unresolved.deinit(scratch);
    var spared: std.ArrayList(report.Spared) = .empty;
    defer spared.deinit(scratch);
    const inputs: erc.Inputs = .{
        .design = .{ .store = &loaded.store, .nets = &extracted.nets, .devices = &extracted.devices },
        .ports = &extracted.ports,
        .intent = if (loaded.intent) |*i| i else null,
        .process = .{ .grid = loaded.grid, .stack = &deck.stack, .connectivity = &deck.connectivity, .bridged = extracted.bridged.items },
        .die = die,
        // The intent's junction temperature, else the deck's statement.
        .temperature = if (loaded.intent) |i| i.temperature orelse deck.temperature else deck.temperature,
        .antenna_pins = pins,
        .strings = &loaded.strings,
        .currents = if (loaded.currents != null) &placed else null,
        .simulated = simulated,
        .heat = heat,
        .thermal = &thermal,
        .lde = .{ .rows = deck.lvs.lde, .measured = distances },
        .substrate_noise = noise.inputs,
        .activity = if (switching) &activity else null,
        .dynamic = &dynamic,
        .unresolved = &unresolved,
        .spared = &spared,
    };
    var violations: report.Violations = .{};
    var runs: std.ArrayList(report.RuleRun) = .empty;
    try checkRules(scratch, gpa, run_arena, loaded, inputs, how.hierarchical, &violations, &runs, out);
    for (unresolved.items) |u| {
        const row = for (extracted.bridged.items) |b| (if (b.net == u.net) break b) else unreachable; // a net of `process.bridged`
        const cause = try pex_unstated.netRefusal(run_arena, loaded, extracted, row);
        try out.refusals.append(run_arena, .{ .rule = u.rule, .why = if (u.certain) cause else try std.fmt.allocPrint(run_arena, "a net it follows may be the cause: {s}", .{cause}) });
    }
    try erc_lost.withholdInto(scratch, gpa, run_arena, loaded, inputs, &violations, runs.items, &out.refusals);
    try run_.appendStage(run_arena, out, &violations, runs.items);
    try out.spared.appendSlice(run_arena, spared.items);
    if (thermal.solved) out.thermal = try thermal.clone(run_arena);
    if (dynamic.solved) out.dynamic = try dynamic.clone(run_arena);
    out.noise_map = noise.map;
    return .ran;
}

/// The die every density divides by: the deck's `boundary` layer if it is
/// drawn, else the union of every drawn (not derived) polygon's bbox;
/// `Bbox.empty` for an empty store. Without the flat store, the same
/// boxes from the hierarchy's roots (a derived `boundary` is not there).
pub fn designExtent(loaded: *const Loaded) Bbox {
    if (loaded.hierarchy) |*hs| return hierExtent(loaded, hs);
    const store = &loaded.store;
    if (loaded.deck.deck.boundary) |layer| if (@backingInt(layer) < store.layerCount()) {
        const outline = unionOf(store.layerBboxes(layer));
        if (!outline.isEmpty()) return outline;
    };
    var die = Bbox.empty;
    for (0..store.layerCount()) |l| {
        const layer: LayerId = @fromBackingInt(@as(u16, @intCast(l)));
        if (!loaded.deck.deck.layers.isDerived(layer)) die = die.merge(unionOf(store.layerBboxes(layer)));
    }
    return die;
}

// ---- private ----

/// Every ERC row into `violations` and `runs`: flat, or the `.cell` kinds
/// cell by cell and the rest flat (`hier_erc`), which skips the flat
/// check when no row, `measure` rule or simulated current is left for it.
fn checkRules(scratch: Allocator, gpa: Allocator, run_arena: Allocator, loaded: *const Loaded, inputs: erc.Inputs, hierarchical: bool, violations: *report.Violations, runs: *std.ArrayList(report.RuleRun), out: *Outputs) Allocator.Error!void {
    const rs = &loaded.deck.erc;
    if (!hierarchical) return erc.check(gpa, scratch, rs, inputs, violations, runs);
    if (try hier_erc.checkCells(scratch, run_arena, .{ .rs = rs, .loaded = loaded }, violations, runs, inputs.spared.?, &out.erc_trace)) |why| {
        out.erc_flat_because = why;
        out.erc_trace = .{};
        assert(violations.len() == 0 and runs.items.len == 0 and inputs.spared.?.items.len == 0);
        return erc.check(gpa, scratch, rs, inputs, violations, runs);
    }
    const view = try hier_erc.flatView(scratch, rs);
    if (view.isEmpty() and rs.measures.rule.items.len == 0 and inputs.currents == null) return;
    try erc.check(gpa, scratch, &view, inputs, violations, runs);
}

/// `--vcd` and `--windows` placed on the instances `--currents` names
/// (erc/power/switching.zig `placeInto`), in `run_arena`; refused, `why`
/// saying so with its code, for an FSDB, a malformed file, a name no
/// simulated instance carries, or either file without `--currents`.
fn placeActivity(run_arena: Allocator, loaded: *const Loaded, loads: []const report.Load, why: *[]const u8) error{ Refused, OutOfMemory }!erc.power.switching.Activity {
    assert(loaded.vcd != null or loaded.windows != null);
    if (loaded.currents == null) return refuse(run_arena, why, "--vcd and --windows need --currents: they name the simulated instances it places", .{});
    var dump: ?ingest.vcd.Dump = null;
    if (loaded.vcd) |file| {
        if (ingest.vcd.isFsdbName(file[0])) return refuse(run_arena, why, "E4001: --vcd {s}: an FSDB dump is a closed binary format; write a VCD instead", .{file[0]});
        var diag: ingest.vcd.Diagnostic = .{};
        dump = ingest.vcd.parseDump(run_arena, file[1], &diag) catch |err| switch (err) {
            error.Refused => return refuse(run_arena, why, "--vcd {s}: {s}", .{ file[0], diag.text() }),
            error.OutOfMemory => return error.OutOfMemory,
        };
    }
    var windows: ?ingest.windows.Windows = null;
    if (loaded.windows) |text| {
        var diag: ingest.windows.Diagnostic = .{};
        windows = ingest.windows.parseWindows(run_arena, text, &diag) catch |err| switch (err) {
            error.Refused => return refuse(run_arena, why, "--windows: {s}", .{diag.text()}),
            error.OutOfMemory => return error.OutOfMemory,
        };
    }
    var activity: erc.power.switching.Activity = .{};
    var unplaced: erc.power.switching.Unplaced = .{};
    erc.power.switching.placeInto(run_arena, &loaded.strings, loads, if (dump) |*d| d else null, if (windows) |*w| w else null, &activity, &unplaced) catch |err| switch (err) {
        error.Unplaced => return refuse(run_arena, why, "{s}: {s} {s} names no instance of --currents", .{ unplaced.code, if (std.mem.eql(u8, unplaced.code, "E4007")) "the --vcd scope" else "the --windows row", unplaced.name }),
        error.OutOfMemory => return error.OutOfMemory,
    };
    assert(activity.toggle_start.len == activity.instance.len + 1);
    return activity;
}

fn refuse(run_arena: Allocator, why: *[]const u8, comptime fmt: []const u8, args: anytype) error{ Refused, OutOfMemory } {
    assert(fmt.len > 0);
    why.* = try std.fmt.allocPrint(run_arena, fmt, args);
    assert(why.len > 0);
    return error.Refused;
}

/// ERC on the reference netlist alone (report E02): its topological rules
/// and deck `measure` rules; every other row `skipped: needs_layout`.
fn runNetlistErc(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, out: *Outputs) Allocator.Error!StageStatus {
    const flat = &(loaded.reference orelse unreachable); // load reads it when there is no layout
    if (flat.subcktCount() != 1) return .{ .refused = "the reference netlist has no unique top subcircuit to check" };
    var nd: erc.netlist.NetlistDesign = .{};
    defer nd.deinit(scratch);
    try erc.netlist.designInto(scratch, flat, &loaded.strings, &nd);
    const deck = &loaded.deck.deck;
    var violations: report.Violations = .{};
    var runs: std.ArrayList(report.RuleRun) = .empty;
    try erc.netlist.check(scratch, &loaded.deck.erc, .{
        .design = nd.design(),
        .ports = &nd.ports,
        .intent = if (loaded.intent) |*i| i else null,
        .strings = &loaded.strings,
        .process = .{ .grid = loaded.grid, .stack = &deck.stack, .connectivity = &deck.connectivity },
        .temperature = if (loaded.intent) |i| i.temperature orelse deck.temperature else deck.temperature,
    }, &violations, &runs);
    try run_.appendStage(run_arena, out, &violations, runs.items);
    return .ran;
}

/// LVS's distances of the transistors the `lvs lde` rows name, for the
/// `lde_limit` rows: measured once, by `lvs.lde.measureInto`, so the limits
/// and LVS read one number; nothing measured without such a row.
fn ldeDistances(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted) Allocator.Error![]const erc.lde.Distances {
    if (loaded.deck.erc.tables.lde_limit.head.len() == 0) return &.{};
    const deck = &loaded.deck.deck;
    var measured: std.ArrayList(check.lvs.lde.Measured) = .empty;
    defer measured.deinit(scratch);
    try check.lvs.lde.measureInto(scratch, .{ .store = &loaded.store, .nets = &extracted.nets, .devices = &extracted.devices }, deck.lvs.lde, &deck.layers, &loaded.strings, &measured);
    const out = try scratch.alloc(erc.lde.Distances, measured.items.len);
    for (measured.items, out) |m, *d| d.* = .{ .device = m.device, .sa = m.sa, .sb = m.sb, .sd = m.sd, .well = m.single() };
    std.debug.assert(out.len == measured.items.len);
    return out;
}

/// `designExtent` from the hierarchy: each root's subtree box per layer,
/// which `geom.hier` merges from its rings and its placements' corners.
fn hierExtent(loaded: *const Loaded, hs: *const geom.hier.HierStore) Bbox {
    const layers = &loaded.deck.deck.layers;
    var outline = Bbox.empty;
    var die = Bbox.empty;
    for (hs.roots.items) |root| {
        const rows = hs.layerRows(root);
        for (rows.start..rows.end) |row| {
            const layer = hs.layer_id.items[row];
            const box = hs.layer_box.items[row];
            if (loaded.deck.deck.boundary != null and loaded.deck.deck.boundary.? == layer) outline = outline.merge(box);
            if (!layers.isDerived(layer)) die = die.merge(box);
        }
    }
    return if (outline.isEmpty()) die else outline;
}

/// ERC on a layout load read without the flat store: the rows it checked
/// cell by cell (`Loaded.erc_cells`); skipped on no geometry, as flat.
fn reportCells(run_arena: Allocator, loaded: *const Loaded, done: *const hier_erc.Done, out: *Outputs) Allocator.Error!StageStatus {
    assert(loaded.hierarchy != null);
    assert(hier_erc.kinds.allCell(&loaded.deck.erc));
    if (designExtent(loaded).isEmpty()) return .{ .skipped = no_die };
    try run_.appendStage(run_arena, out, &done.violations, done.runs.items);
    // A net is spared for a label of the top cell, and one there has the
    // flat layout built (hier_drc/need.zig, `root_label`).
    assert(done.spared.items.len == 0);
    out.erc_trace = done.trace;
    return .ran;
}

fn unionOf(boxes: []const Bbox) Bbox {
    var out = Bbox.empty;
    for (boxes) |b| out = out.merge(b);
    return out;
}

/// Every placed pin's antenna data on the deck's layers (ERC-A14): per
/// component pin on a DEF net whose LEF `PIN` states any, the store polygon
/// its first shape on a deck conductor was drawn as (the one on that layer
/// with the shape's bbox); then per DEF `PINS` entry stating top-down
/// values, its first such shape's polygon. Areas in square database units.
/// Empty for a GDS layout. `UndefinedLayer` (with `why` in `run_arena`): a
/// statement on a layer the deck does not define, which would be dropped
/// unseen, or a DEF pin with values and no shape on a deck conductor to
/// carry them.
fn antennaPins(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, why: *[]const u8) error{ UndefinedLayer, OutOfMemory }![]const MacroPinAntenna {
    const design = loaded.design orelse return &.{};
    var diag: lefdef.Diagnostic = .{};
    const flat = lefdef.flatten(scratch, &design.def, &design.lef, &diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // `load` drew this design through the same flatten.
        error.Invalid => unreachable,
    };
    const deck = &loaded.deck.deck;
    var taken: std.AutoHashMapUnmanaged([2]u32, void) = .empty;
    var wanted: std.ArrayList(Wanted) = .empty;
    for (flat) |f| {
        const cp = switch (f.origin) {
            .macro_pin => |cp| cp,
            .route, .pin, .obstruction, .fill => continue,
        };
        if (f.net == null or taken.contains(cp)) continue;
        const model = design.def.components[cp[0]].model;
        const cell = for (design.lef.macros.items) |*m| (if (std.mem.eql(u8, m.name, model)) break m) else continue;
        const pin = cell.pins[cp[1]];
        const layer = deck.layers.id(&loaded.strings, f.shape.layer) orelse continue;
        if (std.mem.findScalar(LayerId, deck.connectivity.conductors, layer) == null) continue;
        if (pin.antenna.len == 0) continue;
        const owner = try std.fmt.allocPrint(run_arena, "LEF macro {s} pin {s}", .{ model, pin.name });
        try taken.put(scratch, cp, {});
        try wanted.append(scratch, .{ .layer = layer, .bbox = f.shape.bbox(), .values = try pinValues(run_arena, loaded, owner, pin.antenna, why) });
    }
    for (design.def.pins) |pin| {
        if (pin.antenna.len == 0) continue;
        const owner = try std.fmt.allocPrint(run_arena, "DEF pin {s}", .{pin.name});
        const shape = for (pin.shapes) |sh| {
            const layer = deck.layers.id(&loaded.strings, sh.layer) orelse continue;
            if (std.mem.findScalar(LayerId, deck.connectivity.conductors, layer) != null) break .{ layer, sh.bbox() };
        } else {
            why.* = try std.fmt.allocPrint(run_arena, "{s} states antenna data but has no placed shape on a deck conductor to carry it", .{owner});
            return error.UndefinedLayer;
        };
        try wanted.append(scratch, .{ .layer = shape[0], .bbox = shape[1], .values = try pinValues(run_arena, loaded, owner, pin.antenna, why) });
    }
    // Each pin's polygon: sweep each layer's polygons over the pins sorted
    // by (layer, bbox).
    const poly = try scratch.alloc(?PolyId, wanted.items.len);
    @memset(poly, null);
    const sorted = try scratch.alloc(u32, wanted.items.len);
    for (sorted, 0..) |*s, i| s.* = @intCast(i);
    std.mem.sort(u32, sorted, wanted.items, byLayerBbox);
    var start: usize = 0;
    while (start < sorted.len) {
        const layer = wanted.items[sorted[start]].layer;
        var end = start;
        while (end < sorted.len and wanted.items[sorted[end]].layer == layer) end += 1;
        const run = sorted[start..end];
        const rows = loaded.store.polysOnLayer(layer);
        for (rows.start..rows.end) |r| {
            const row: PolyId = @fromBackingInt(@as(u32, @intCast(r)));
            const b = loaded.store.polyBbox(row);
            const key: [4]i64 = .{ b.xlo, b.ylo, b.xhi, b.yhi };
            var k = std.sort.partitionPoint(u32, run, Key{ .wanted = wanted.items, .key = key }, Key.below);
            while (k < run.len and std.mem.eql(i64, &wanted.items[run[k]].bbox, &key)) : (k += 1) {
                if (poly[run[k]] == null) poly[run[k]] = row;
            }
        }
        start = end;
    }
    var out: std.ArrayList(MacroPinAntenna) = .empty;
    for (wanted.items, poly) |w, p| if (p) |row| try out.append(run_arena, .{ .poly = row, .values = w.values });
    return out.items;
}

/// A pin's statements on the deck's layers, areas from µm² to square
/// database units; `UndefinedLayer` names `owner` and a layer the deck
/// does not define.
fn pinValues(run_arena: Allocator, loaded: *const Loaded, owner: []const u8, statements: []const lefdef.PinAntenna, why: *[]const u8) error{ UndefinedLayer, OutOfMemory }![]const PinValue {
    const dbu: f64 = @floatFromInt(loaded.grid.dbu_per_um);
    const values = try run_arena.alloc(PinValue, statements.len);
    for (statements, values) |s, *v| {
        const on: ?LayerId = if (s.layer) |name| loaded.deck.deck.layers.id(&loaded.strings, name) orelse {
            why.* = try std.fmt.allocPrint(run_arena, "{s} states antenna data on layer {s}, which the deck does not define", .{ owner, name });
            return error.UndefinedLayer;
        } else null;
        const ratio = switch (s.kind) {
            .max_area_car, .max_side_area_car, .max_cut_car => true,
            .partial_metal, .partial_metal_side, .partial_cut, .diff, .gate => false,
        };
        v.* = .{ .kind = s.kind, .layer = on, .value = if (ratio) s.value else s.value * (dbu * dbu), .oxide = s.oxide };
    }
    return values;
}

fn byLayerBbox(wanted: []const Wanted, a: u32, b: u32) bool {
    const x = wanted[a];
    const y = wanted[b];
    if (x.layer != y.layer) return @backingInt(x.layer) < @backingInt(y.layer);
    return std.mem.order(i64, &x.bbox, &y.bbox) == .lt;
}

// ---- tests ----

test "every activity code this file spells is in the shared list" {
    // Oracle: ingest/vcd.zig `activity_codes`, the list its test checks
    // against the deck's diagnostic codes.
    try std.testing.expectEqual(@as(?[]const u8, null), ingest.vcd.unlistedCode(@embedFile("checks_erc.zig")));
}
