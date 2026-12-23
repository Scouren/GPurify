//! The PEX stage: a loaded and extracted design → its parasitic network,
//! nominal and per process corner, in `Outputs`. Ported from
//! src/engine/run.rs (`run_pex`, `pex_network`, `coupling_halo`,
//! `fill_nets`, `layer_name`, `pex_refusal`, `solve_refusal`,
//! `reciprocity_refusal`).
//!
//! Closed forms over every net, or the deck's pattern tables
//! (pex_patterns.zig); the named nets and those its `pex_field` policy
//! sends field-solved for capacitance and inductance and laid over them; device-region, TSV,
//! substrate and fill effects, the deck's virtual fill drawn first
//! (pex_fill.zig); reduced to the deck's extraction type,
//! scaled by its `pex_scale` lines (pex_scale.zig), kept to its
//! `pex_select` nets (pex_select.zig) and reduced by its
//! `pex_reduce` lines (pex_reduce.zig), over the shapes its `pex_exclude`
//! markers leave (pex_exclude.zig); and
//! the `--loop` nets' loops through their returns over frequency, on the
//! nominal stack and on each corner's stack and shapes (checks_loops.zig).
//! Every refusal on the way, a
//! non-reciprocal solve included, refuses the stage, a corner's naming the
//! corner; a refused stage leaves no partial network.
//! The adapters here map check's tables to extract's plain columns.
//!
//! Contents:
//! - `pub fn runPex(scratch: Allocator, run_arena: Allocator, device: Device, loaded: *const Loaded, extracted: *const Extracted, names: []const []const u8, random_walk: ?f64, loops: run_.LoopOptions, out: *Outputs) Allocator.Error!StageStatus`
//! - `pub fn namedNets(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, names: []const []const u8, out: *std.ArrayList(u32)) Allocator.Error!?[]const u8`
//! - `pub fn fieldOverlay(scratch: Allocator, run_arena: Allocator, device: Device, loaded: *const Loaded, extracted: *const Extracted, shapes: FieldShapes, stack: *const ProcessStack, random_walk: ?f64, net: *ParasiticNetwork, why: *[]const u8) Allocator.Error!?void`,
//!   `pub const FieldShapes = struct { store, poly_net, nets, selected }`, `pub const soft_via`
//! - `pub fn reciprocityRefusal(arena: Allocator, accuracy: Accuracy) Allocator.Error!?[]const u8`
//! - `pub const walk_reciprocity: f64`, `pub fn walkAccuracyRefusal(arena: Allocator, report: extract.frw.Report, target: f64) Allocator.Error!?[]const u8`
//! - `pub const no_halo`, `pub fn couplingHalo(extraction: ingest.deck.Extraction) ?f64`
//! - `pub fn pexRefusal(arena: Allocator, loaded: *const Loaded, err: extract.analytical.Error, layer: LayerId) Allocator.Error![]const u8`
//! - `pub fn solveRefusal(arena: Allocator, loaded: *const Loaded, err: extract.capacitance.Error, diag: extract.capacitance.Diagnostic) Allocator.Error![]const u8`
//! - `pub fn stackOf(s: *const ProcessStack) extract.Stack`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Device = geom.Device;
const LayerId = geom.LayerId;
const Dbu = geom.Dbu;
const ingest = @import("ingest");
const ProcessStack = ingest.deck.ProcessStack;
const check = @import("check");
const topology = check.topology;
const NetId = topology.NetId;
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const Accuracy = extract.capacitance.Accuracy;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const bent_gate = @import("export/text.zig").bent_gate;
const run_ = @import("run.zig");
const Outputs = run_.Outputs;
const StageStatus = run_.StageStatus;
const designExtent = @import("checks_erc.zig").designExtent;
const pex_corners = @import("pex_corners.zig");
const checks_loops = @import("checks_loops.zig");
const pex_reduce = @import("pex_reduce.zig");
const pex_select = @import("pex_select.zig");
const pex_scale = @import("pex_scale.zig");
const pex_exclude = @import("pex_exclude.zig");
const pex_resistance = @import("pex_resistance.zig");
const pex_inner = @import("pex_inner.zig");
const pex_effects = @import("pex_effects.zig");
const pex_patterns = @import("pex_patterns.zig");
const pex_fill = @import("pex_fill.zig");
const pex_unstated = @import("pex_unstated.zig");
const substrate = @import("substrate/root.zig");

/// The refusal when the deck states no lateral coupling reach.
pub const no_halo = "the deck states no `coupling_halo` on its `extraction` line, so no lateral coupling reach is the deck's";

/// The shapes `fieldOverlay` solves over: a store, its per-polygon net
/// column and nets, and the nets solved, ascending.
pub const FieldShapes = struct {
    store: *const geom.GeometryStore,
    poly_net: []const u32,
    nets: *const extract.NetPolys,
    selected: []const u32,
};

/// The refusal of a deck with a `connect soft_via`.
pub const soft_via = "`connect soft_via` joins one way, and the resistor network joins each via both ways";

/// How far apart, in their own standard errors, a random-walk solve's two
/// estimates of one coupling may be: a correct solve's pair exceeds 6 once
/// in 5e8 (the normal two-sided tail).
pub const walk_reciprocity: f64 = 6.0;

/// What one stack's network reads.
const Pex = struct {
    scratch: Allocator,
    run_arena: Allocator,
    device: Device,
    loaded: *const Loaded,
    extracted: *const Extracted,
    /// The shapes extracted: the loaded store, or a corner's edited copy.
    store: *const geom.GeometryStore,
    poly_net: []const u32,
    nets: *const extract.NetPolys,
    selected: []const u32,
    /// The capacitance's target relative error by random walk; null for
    /// the boundary-element solve.
    random_walk: ?f64,
    /// The deck's process effects (pex_effects.zig), and where the tables
    /// read outside their grids are noted.
    effects: extract.process.Effects = .{},
    clamps: ?*extract.process.Clamps = null,
    /// The deck's pattern capacitance tables (pex_patterns.zig).
    patterns: ?pex_patterns.Tables = null,
    /// The virtual fill's nets, after the design's (pex_fill.zig).
    virtual: []const extract.fill.Fill = &.{},

    /// One stack's network in the run arena, or null with `why` set.
    fn network(p: Pex, stack_in: *const ProcessStack, why: *[]const u8) Allocator.Error!?ParasiticNetwork {
        const scratch = p.scratch;
        const loaded = p.loaded;
        const deck = &loaded.deck.deck;
        const grid = loaded.grid;
        const conn = &deck.connectivity;
        const stack = stackOf(stack_in);
        const vias: extract.Vias = .{ .cut = conn.via_cut, .connects = conn.via_connects };
        // The deck's lateral coupling reach: 0 for an `r` extraction, which
        // keeps no capacitance; no reach is every process's.
        const halo = couplingHalo(deck.extraction) orelse {
            why.* = no_halo;
            return null;
        };
        const resistance = try pex_resistance.optionsOf(p.run_arena, loaded, p.extracted, why) orelse return null;
        if (p.patterns) |*t| if (try pex_patterns.stackRefusal(p.run_arena, t, stack)) |refused| {
            why.* = refused;
            return null;
        };
        var tsvs: std.ArrayList(extract.tsv.Tsv) = .empty;
        for (deck.pex_models.tsv.items) |m| if (deck.layers.id(&loaded.strings, m.layer)) |layer|
            try tsvs.append(scratch, .{ .layer = layer, .length_nm = m.length_nm, .liner_nm = m.liner_nm, .liner_k = m.liner_k, .resistivity_ohm_um = m.resistivity_ohm_um, .depletion = m.depletion, .coupling_reach_nm = m.coupling_reach_nm });
        var cut_laws: std.ArrayList(extract.analytical.CutLaw) = .empty;
        try extract.tsv.cutLawsInto(scratch, tsvs.items, &cut_laws);
        const fills = try p.fillNets();
        var net: ParasiticNetwork = .empty;
        var refusal: extract.analytical.Refusal = .{ .layer = @fromBackingInt(0) };
        extract.analytical.extractInto(scratch, .{ .store = p.store, .nets = p.nets, .conductors = conn.conductors, .global = conn.bare, .vias = vias, .stack = stack, .halo = halo, .grid = grid, .resistance = resistance, .effects = p.effects, .clamps = p.clamps, .patterns = if (p.patterns) |t| t.table else null, .cut_laws = cut_laws.items, .fill = try pex_fill.layersOf(scratch, loaded), .absent = try pex_fill.ignoredOf(scratch, fills) }, &net, &refusal) catch |err| {
            why.* = try pexRefusal(p.run_arena, loaded, err, refusal.layer);
            return null;
        };
        if (try pex_unstated.settle(scratch, p.run_arena, loaded, p.extracted, try p.unstatedNets(), p.selected, &net)) |refused| {
            why.* = refused;
            return null;
        }
        if (p.selected.len != 0 and !p.effects.isEmpty()) {
            why.* = "the field solve reads the drawn rectangle in the nominal stack, and the deck states process effects (pex_etch, pex_sheet, pex_density, pex_colour, pex_profile, pex_via)";
            return null;
        }
        if (p.selected.len != 0) if (try p.fieldSolve(stack, vias, &net, why) == null) return null;

        if (try pex_inner.stackedOf(scratch, loaded, p.extracted)) |pair| {
            why.* = try std.fmt.allocPrint(p.run_arena, "pex_device: MOS devices {d} and {d} overlap in plan, a stacked pair (a CFET): the parasitics inside stacked transistors are not modelled", .{ pair[0], pair[1] });
            return null;
        }
        try extract.device_region.addInto(scratch, &net, try p.mosColumns(why) orelse return null, deck.pex_models.device.items, grid);
        var tsv_refusal: extract.tsv.Refusal = .{};
        extract.tsv.addInto(scratch, &net, p.store, p.poly_net, vias, tsvs.items, grid, &tsv_refusal) catch |err| {
            why.* = switch (err) {
                error.Overlap => try std.fmt.allocPrint(p.run_arena, "pex_tsv: the depletion edges of TSV cuts PolyId({d}) and PolyId({d}) meet, where no pair model holds", .{ @backingInt(tsv_refusal.a), @backingInt(tsv_refusal.b) }),
                error.OutOfMemory => return error.OutOfMemory,
            };
            return null;
        };
        if (try substrate.modelOf(scratch, loaded)) |model| {
            var sub_refusal: extract.substrate.Refusal = .{};
            extract.substrate.addInto(scratch, p.device.threads, &net, p.store, p.poly_net, model, designExtent(loaded), grid, &sub_refusal) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => |e| {
                    why.* = try substrate.refusalText(p.run_arena, e, sub_refusal);
                    return null;
                },
            };
        }
        var fill_refusal: extract.fill.Refusal = .{};
        extract.fill.treat(scratch, &net, fills, &fill_refusal) catch |err| {
            why.* = switch (err) {
                error.Cluster => try std.fmt.allocPrint(p.run_arena, "{d} floating fill pieces couple into one cluster whose elimination passes {d} couplings", .{ fill_refusal.pieces, extract.fill.max_edges }),
                error.OutOfMemory => return error.OutOfMemory,
            };
            return null;
        };
        // A node inside each terminal a `gate_sheet` or `trench_contact`
        // line names, where the extraction keeps resistance.
        switch (deck.extraction.kind) {
            .c, .cc => {},
            .r, .rc, .rcc => {
                const rows = pex_inner.innerOf(scratch, loaded, p.extracted, p.store, p.nets, p.selected, &net) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.Refused => {
                        why.* = "pex_device: a device terminal's layer is not valid geometry, so its region cannot be found";
                        return null;
                    },
                };
                try extract.device_region.innerInto(scratch, &net, rows);
            },
        }
        try extract.reduce.reduce(scratch, &net, deck.extraction);
        return try clone(p.run_arena, &net);
    }

    /// The nets a layer of no stated resistance leaves unresolved.
    fn unstatedNets(p: Pex) Allocator.Error!pex_unstated.Unstated {
        return pex_unstated.inShapes(p.scratch, p.loaded, p.store, p.poly_net, @intCast(p.nets.start.items.len - 1));
    }

    /// `p` over the shapes `edits` make of the drawn ones, kept in
    /// `shapes`; `p` itself with no edits; null with `why` set.
    fn over(p: Pex, edits: []const ingest.deck.CornerEdit, shapes: *pex_corners.Shapes, why: *[]const u8) Allocator.Error!?Pex {
        if (edits.len == 0) return p;
        if (try pex_corners.editedInto(p.scratch, p.store, p.poly_net, p.extracted.nets.netCount() + @as(u32, @intCast(p.virtual.len)), edits, shapes)) |r| {
            why.* = try pex_corners.refusalText(p.run_arena, p.loaded, p.extracted, r);
            return null;
        }
        var q = p;
        q.store = &shapes.store;
        q.poly_net = shapes.poly_net.items;
        q.nets = &shapes.nets;
        return q;
    }

    /// `stack` over `p`'s shapes, which `edits` made; null with `why`
    /// set, and refused when the wire is not `nominal`'s.
    fn edited(p: Pex, stack: *const ProcessStack, edits: []const ingest.deck.CornerEdit, nominal: *const ParasiticNetwork, why: *[]const u8) Allocator.Error!?ParasiticNetwork {
        const out = try p.network(stack, why) orelse return null;
        if (edits.len == 0) return out;
        if (pex_corners.changedNet(nominal, &out)) |net| {
            why.* = try pex_corners.changedText(p.run_arena, p.loaded, p.extracted, net, edits);
            return null;
        }
        return out;
    }

    /// `o`'s loops on `stack` over `p`'s shapes into `out`; false with
    /// `why` set.
    fn loops(p: Pex, stack: *const ProcessStack, o: run_.LoopOptions, out: *?run_.Loops, why: *[]const u8) Allocator.Error!bool {
        const conn = &p.loaded.deck.deck.connectivity;
        const problem: extract.henry.Problem = .{ .store = p.store, .nets = p.nets, .global = conn.bare, .vias = .{ .cut = conn.via_cut, .connects = conn.via_connects }, .stack = stackOf(stack), .grid = p.loaded.grid };
        return checks_loops.solveInto(p.scratch, p.run_arena, p.device.threads, problem, p.loaded, p.extracted, o, out, why);
    }

    /// The selected nets field-solved, checked reciprocal, solved for
    /// inductance and laid over `net`; null with `why` set on a refusal.
    fn fieldSolve(p: Pex, stack: extract.Stack, vias: extract.Vias, net: *ParasiticNetwork, why: *[]const u8) Allocator.Error!?void {
        const scratch = p.scratch;
        const loaded = p.loaded;
        const conn = &loaded.deck.deck.connectivity;
        var matrix: extract.capacitance.CapMatrix = .{};
        var solved: ParasiticNetwork = .empty;
        var diag: extract.capacitance.Diagnostic = .{};
        const problem: extract.capacitance.Problem = .{ .store = p.store, .nets = p.nets, .global = conn.bare, .stack = stack, .grid = loaded.grid };
        // The fill clusters every neighbour of which is solved join the
        // field as conductors, then leave the matrix by their treatment.
        var in_field: std.ArrayList(extract.fill.Fill) = .empty;
        try extract.fill.inFieldInto(scratch, net, try p.fillNets(), p.selected, &in_field);
        const conductors = try withFill(scratch, p.selected, in_field.items);
        if (p.random_walk) |target| {
            if (try p.walkSolve(problem, conductors, target, &matrix, why) == null) return null;
        } else {
            const accuracy = extract.capacitance.extractInto(scratch, p.device, problem, conductors, &matrix, &diag) catch |err| {
                why.* = try solveRefusal(p.run_arena, loaded, err, diag);
                return null;
            };
            if (try reciprocityRefusal(p.run_arena, accuracy)) |r| {
                why.* = r;
                return null;
            }
        }
        extract.fill.reduceMatrix(scratch, &matrix, in_field.items) catch |err| switch (err) {
            error.Singular => {
                why.* = "field solve: the floating fill's rows of the solved matrix are not positive definite, so no charge-free state of the fill was solved";
                return null;
            },
            error.OutOfMemory => return error.OutOfMemory,
        };
        try extract.quasistatic.readInto(scratch, problem, &matrix, &solved);
        var inductance: extract.henry.InductMatrix = .{};
        var refusal: extract.henry.Refusal = .{};
        const henry: extract.henry.Problem = .{ .store = p.store, .nets = p.nets, .global = conn.bare, .vias = vias, .stack = stack, .grid = loaded.grid };
        extract.quasistatic.extractInductanceInto(scratch, p.device.threads, henry, p.selected, &inductance, &solved, &refusal) catch |err| {
            why.* = switch (err) {
                error.NoSheetResistance => try std.fmt.allocPrint(p.run_arena, "layer {d} has no positive sheet resistance in the process stack, so its conductivity is undefined and net inductance cannot be solved", .{refusal.layer}),
                error.NoThickness => try std.fmt.allocPrint(p.run_arena, "layer {d} has no positive thickness in the process stack", .{refusal.layer}),
                error.EmptyNet => try std.fmt.allocPrint(p.run_arena, "net {d} has no geometry to build a filament from", .{refusal.net}),
                error.Singular => "singular system at frequency 1000000 Hz",
                error.InvalidGeometry => try std.fmt.allocPrint(p.run_arena, "layer {d} is not valid rectilinear geometry, so it cannot be cut into filaments", .{refusal.layer}),
                error.Disconnected => try std.fmt.allocPrint(p.run_arena, "net {d}'s shapes do not join into one circuit through shared edges and vias, so its inductance is undefined", .{refusal.net}),
                error.OutOfMemory => return error.OutOfMemory,
            };
            return null;
        };
        extract.fill.dropBetween(net, p.selected, in_field.items);
        try extract.quasistatic.overlay(scratch, net, &solved);
    }

    /// The capacitance of `conductors` (the selected nets and the fill in
    /// the field) by floating random walk to `target` into `matrix`; null
    /// with `why` set when the solve refuses, stops on its walk budget, or
    /// is not reciprocal within its errors.
    fn walkSolve(p: Pex, problem: extract.capacitance.Problem, conductors: []const u32, target: f64, matrix: *extract.capacitance.CapMatrix, why: *[]const u8) Allocator.Error!?void {
        var result: extract.frw.Result = .empty;
        defer result.deinit(p.scratch);
        var diag: extract.frw.ExtractDiagnostic = .{};
        const options: extract.frw.Options = .{ .target = target, .threads = p.device.threads };
        const report = extract.frw.extractInto(p.scratch, problem, conductors, options, matrix, &result, &diag) catch |err| {
            why.* = try walkRefusal(p.run_arena, p.loaded, err, diag);
            return null;
        };
        if (try walkAccuracyRefusal(p.run_arena, report, target)) |r| {
            why.* = r;
            return null;
        }
    }

    /// The MOS devices whose model a `pex_device` line names and whose
    /// width is measured, as extract's plain columns; one sized by its fins
    /// has none and is left out. Null with `why` set for a gate that is no
    /// box and so has no width (topology/device.zig).
    fn mosColumns(p: Pex, why: *[]const u8) Allocator.Error!?extract.device_region.Mos {
        const scratch = p.scratch;
        const devices = &p.extracted.devices;
        const models = p.loaded.deck.deck.pex_models.device.items;
        var model: std.ArrayList(u32) = .empty;
        var width: std.ArrayList(Dbu) = .empty;
        var gate: std.ArrayList(u32) = .empty;
        var source: std.ArrayList(u32) = .empty;
        var drain: std.ArrayList(u32) = .empty;
        if (models.len == 0) return .{ .model = &.{}, .width = &.{}, .gate = &.{}, .source = &.{}, .drain = &.{} };
        for (0..devices.len()) |d| {
            if (devices.kind.items[d] != .mos) continue;
            const name = p.loaded.strings.resolve(devices.model.items[d]);
            const row = for (models, 0..) |m, i| (if (std.mem.eql(u8, m.model, name)) break i) else continue;
            const id: topology.DeviceId = @fromBackingInt(@as(u32, @intCast(d)));
            const params = devices.paramsOf(id);
            const w = for (params.names, params.measures) |n, m| {
                if (n == .width) switch (m) {
                    .length => |l| break l,
                    else => {},
                };
            } else {
                if (std.mem.findScalar(topology.device.DeviceParam, params.names, .fins) != null) continue;
                why.* = try std.fmt.allocPrint(p.run_arena, "pex_device: MOS device {d} ({s}) {s}, so its gate's parasitics are unknown", .{ d, name, if (check.lvs.records.isBent(devices, id)) "has no width: " ++ bent_gate else "has no whole measured width" });
                return null;
            };
            const terms = devices.terminalsOf(id);
            try model.append(scratch, @intCast(row));
            try width.append(scratch, w);
            try gate.append(scratch, roleNet(terms, .gate));
            try source.append(scratch, roleNet(terms, .source));
            try drain.append(scratch, roleNet(terms, .drain));
        }
        return .{ .model = model.items, .width = width.items, .gate = gate.items, .source = source.items, .drain = drain.items };
    }

    /// Every net drawn only on `pex_fill` layers, ascending, with the
    /// treatment of the first fill layer (deck order) it is on; then the
    /// virtual fill's.
    fn fillNets(p: Pex) Allocator.Error![]const extract.fill.Fill {
        const loaded = p.loaded;
        const deck = &loaded.deck.deck;
        var layers: std.ArrayList(LayerId) = .empty;
        var treatments: std.ArrayList(extract.fill.Treatment) = .empty;
        for (deck.pex_models.fill.items) |row| if (deck.layers.id(&loaded.strings, row.layer)) |l| {
            try layers.append(p.scratch, l);
            try treatments.append(p.scratch, row.treatment);
        };
        var out: std.ArrayList(extract.fill.Fill) = .empty;
        if (layers.items.len != 0) for (0..p.extracted.nets.netCount()) |n| {
            const polys = p.extracted.nets.polysOf(@fromBackingInt(@as(u32, @intCast(n))));
            if (polys.len == 0) continue;
            const all_fill = for (polys) |poly| {
                if (std.mem.findScalar(LayerId, layers.items, loaded.store.polyLayer(poly)) == null) break false;
            } else true;
            if (!all_fill) continue;
            const first = for (layers.items, treatments.items) |l, t| {
                if (for (polys) |poly| (if (loaded.store.polyLayer(poly) == l) break true) else false) break t;
            } else unreachable; // every polygon is on a fill layer
            try out.append(p.scratch, .{ .net = @intCast(n), .treatment = first });
        };
        try out.appendSlice(p.scratch, p.virtual);
        return out.items;
    }
};

pub fn runPex(scratch: Allocator, run_arena: Allocator, device: Device, loaded: *const Loaded, extracted: *const Extracted, names: []const []const u8, random_walk: ?f64, loops: run_.LoopOptions, out: *Outputs) Allocator.Error!StageStatus {
    if (loaded.deck.deck.connectivity.soft_cut.len > 0) return .{ .refused = soft_via };
    // The names are the user's input, refused before any extraction.
    var selected: std.ArrayList(u32) = .empty;
    if (try namedNets(scratch, run_arena, loaded, extracted, names, &selected)) |why| return .{ .refused = why };
    const unique = selected.items;

    var nets: extract.NetPolys = .empty;
    try nets.buildInto(scratch, extracted.nets.netColumn(), extracted.nets.netCount());
    var clamps: extract.process.Clamps = .{};
    var pex: Pex = .{ .scratch = scratch, .run_arena = run_arena, .device = device, .loaded = loaded, .extracted = extracted, .store = &loaded.store, .poly_net = extracted.nets.netColumn(), .nets = &nets, .selected = unique, .random_walk = random_walk, .effects = try pex_effects.effectsOf(scratch, loaded), .clamps = &clamps };
    switch (try pex_exclude.excludedShapes(run_arena, loaded, extracted)) {
        .none => {},
        .refused => |why| return .{ .refused = why },
        .shapes => |s| {
            pex.store = &s.store;
            pex.poly_net = s.poly_net.items;
            pex.nets = &s.nets;
            out.pex_shapes = s;
        },
    }
    switch (try pex_fill.virtualShapes(scratch, run_arena, loaded, pex.store, pex.poly_net, extracted.nets.netCount())) {
        .none => {},
        .refused => |why| return .{ .refused = why },
        .filled => |f| {
            pex.store = &f.shapes.store;
            pex.poly_net = f.shapes.poly_net.items;
            pex.nets = &f.shapes.nets;
            pex.virtual = f.fills;
        },
    }
    const deck = &loaded.deck.deck;
    var why: []const u8 = "";
    // The tables, then which nets the field solver takes instead (P04).
    const conn = &deck.connectivity;
    switch (try pex_patterns.tablesOf(run_arena, loaded, stackOf(&deck.stack))) {
        .none => {},
        .refused => |refused| return .{ .refused = refused },
        .tables => |t| pex.patterns = t,
    }
    var engine: pex_patterns.Engine = .{};
    const problem: extract.analytical.Problem = .{ .store = pex.store, .nets = pex.nets, .conductors = conn.conductors, .global = conn.bare, .vias = .{ .cut = conn.via_cut, .connects = conn.via_connects }, .stack = stackOf(&deck.stack), .halo = 0, .grid = loaded.grid, .patterns = if (pex.patterns) |t| t.table else null };
    if (!try pex_patterns.engineInto(scratch, run_arena, loaded, extracted, problem, unique, &engine, &why)) return .{ .refused = why };
    pex.selected = engine.nets;
    const nominal = try pex.network(&deck.stack, &why) orelse return .{ .refused = why };
    const left_out = try std.mem.concat(run_arena, []const u8, &.{ try pex_unstated.notesOf(run_arena, loaded, extracted, try pex.unstatedNets()), try pex_inner.finNotes(run_arena, loaded, &extracted.devices) });
    var solved_loops: ?run_.Loops = null;
    if (loops.signals.len > 0) if (!try pex.loops(&deck.stack, loops, &solved_loops, &why)) return .{ .refused = why };
    var corners: std.ArrayList(run_.Corner) = .empty;
    for (deck.corners) |*corner| {
        // Each corner's network and loops over its own shapes and stack.
        var shapes: pex_corners.Shapes = .{};
        const at = try pex.over(corner.edits, &shapes, &why) orelse return .{ .refused = try cornerRefusal(run_arena, loaded, corner.name, why) };
        const network = try at.edited(&corner.stack, corner.edits, &nominal, &why) orelse return .{ .refused = try cornerRefusal(run_arena, loaded, corner.name, why) };
        var corner_loops: ?run_.Loops = null;
        if (loops.signals.len > 0) if (!try at.loops(&corner.stack, loops, &corner_loops, &why)) return .{ .refused = try cornerRefusal(run_arena, loaded, corner.name, why) };
        const operating: ?f64 = if (deck.temperature) |t| t.raw else null;
        try corners.append(run_arena, .{ .name = corner.name, .network = network, .temperature_k = corner.temperature_k orelse operating, .notes = try std.mem.concat(run_arena, []const u8, &.{ try pex_corners.notesOf(run_arena, loaded, corner), left_out }), .loops = corner_loops });
    }
    var variations: std.ArrayList(run_.Variation) = .empty;
    for (deck.sensitivities) |s| {
        const name = try std.fmt.allocPrint(run_arena, "sensitivity {s} {t}", .{ try layerName(run_arena, loaded, s.layer), s.parameter });
        var two: [2]ParasiticNetwork = undefined;
        for (&two, [2]f64{ 1.0, -1.0 }) |*n, sign| {
            var edit: [1]ingest.deck.CornerEdit = undefined;
            const m = try pex_corners.moved(scratch, loaded.grid, &deck.stack, s, sign, &edit) orelse
                return .{ .refused = try std.fmt.allocPrint(run_arena, "{s}: half the step is off the layout grid, so no edge can move by it", .{name}) };
            var shapes: pex_corners.Shapes = .{};
            const at = try pex.over(m.edits, &shapes, &why) orelse return .{ .refused = try std.fmt.allocPrint(run_arena, "{s}: {s}", .{ name, why }) };
            n.* = try at.edited(&m.stack, m.edits, &nominal, &why) orelse
                return .{ .refused = try std.fmt.allocPrint(run_arena, "{s}: {s}", .{ name, why }) };
        }
        try variations.append(run_arena, .{ .sensitivity = s, .plus = two[0], .minus = two[1] });
    }
    out.parasitics = nominal;
    out.pex_notes = try pex_effects.clampNotes(run_arena, loaded, &clamps);
    out.left_out = left_out;
    out.loops = solved_loops;
    out.corners = corners;
    out.variations = variations;
    out.field_solved = engine.nets;
    out.engine_notes = engine.notes;
    if (try pex_scale.scaleOutputs(scratch, run_arena, loaded, extracted, out)) |refused| return .{ .refused = refused };
    if (try pex_select.selectOutputs(scratch, run_arena, loaded, extracted, out)) |refused| return .{ .refused = refused };
    if (try pex_reduce.reduceOutputs(scratch, run_arena, loaded, extracted, out)) |refused| return .{ .refused = refused };
    return .ran;
}

/// The nets `names` label, the `--quasistatic` nets, ascending and each
/// once (a net named twice is one conductor: solved twice, it is a
/// singular system that never converges), appended to `out` in
/// `scratch`; null when done. A name on no net, or on several (an open),
/// returns the refusal, in `run_arena`, before any extraction.
pub fn namedNets(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, names: []const []const u8, out: *std.ArrayList(u32)) Allocator.Error!?[]const u8 {
    assert(out.items.len == 0);
    for (names) |name| {
        // `get`, never `intern`: a name the run never saw is not a net.
        const pieces = if (loaded.strings.get(name)) |id| extracted.ports.netsOf(id) else &.{};
        switch (pieces.len) {
            1 => try out.append(scratch, @backingInt(pieces[0])),
            0 => return try std.fmt.allocPrint(run_arena, "no extracted net is named {s}, so it cannot be field solved", .{name}),
            else => return try std.fmt.allocPrint(run_arena, "{s} labels {d} disconnected nets, an open, so no one net of that name can be field solved", .{ name, pieces.len }),
        }
    }
    std.mem.sort(u32, out.items, {}, std.sort.asc(u32));
    out.shrinkRetainingCapacity(dedup(out.items).len);
    assert(std.sort.isSorted(u32, out.items, {}, std.sort.asc(u32)));
    return null;
}

/// `net`, the closed forms over `store`'s nets (`nets`, on `poly_net`)
/// on `stack`, with the `selected` nets (ascending) solved by boundary
/// elements, or by random walk to `random_walk`, and laid over it as
/// the nominal extraction lays them: the hierarchical route's context
/// (hier_pex/networks.zig), which holds every solved net whole. Null
/// with `why` set, in `run_arena`, when the solve refuses. The deck must
/// state no fill and no process effects (the route sends those flat).
pub fn fieldOverlay(scratch: Allocator, run_arena: Allocator, device: Device, loaded: *const Loaded, extracted: *const Extracted, shapes: FieldShapes, stack: *const ProcessStack, random_walk: ?f64, net: *ParasiticNetwork, why: *[]const u8) Allocator.Error!?void {
    assert(shapes.selected.len != 0 and shapes.poly_net.len == shapes.store.polyCount());
    assert(loaded.deck.deck.pex_models.fill.items.len == 0);
    const conn = &loaded.deck.deck.connectivity;
    const p: Pex = .{ .scratch = scratch, .run_arena = run_arena, .device = device, .loaded = loaded, .extracted = extracted, .store = shapes.store, .poly_net = shapes.poly_net, .nets = shapes.nets, .selected = shapes.selected, .random_walk = random_walk };
    return p.fieldSolve(stackOf(stack), .{ .cut = conn.via_cut, .connects = conn.via_connects }, net, why);
}

/// The refusal when the matrix is not reciprocal within what its solve
/// allows (its own tolerance with a symmetric operator, the
/// discretisation's with dielectric interfaces); a NaN or infinite
/// asymmetry is refused too. Null when reciprocal.
pub fn reciprocityRefusal(arena: Allocator, accuracy: Accuracy) Allocator.Error!?[]const u8 {
    if (std.math.isFinite(accuracy.asymmetry) and accuracy.asymmetry <= accuracy.reciprocity) return null;
    return try std.fmt.allocPrint(arena, "the capacitance matrix is not reciprocal: asymmetry {e} against the {e} its solve allows, after {d} iterations", .{ accuracy.asymmetry, accuracy.reciprocity, accuracy.iterations });
}

/// The refusal when a random-walk solve stopped on its walk budget short
/// of `target`, or its two estimates of a coupling differ by more than
/// `walk_reciprocity` of their errors. Null when neither.
pub fn walkAccuracyRefusal(arena: Allocator, report: extract.frw.Report, target: f64) Allocator.Error!?[]const u8 {
    if (report.stopped_early) return try std.fmt.allocPrint(arena, "the random walk stopped at its walk budget after {d} walks, a relative error of {e} against the target {e}", .{ report.walks, report.worst, target });
    if (!(report.asymmetry <= walk_reciprocity)) return try std.fmt.allocPrint(arena, "the random-walk capacitance matrix is not reciprocal: a pair's two estimates differ by {d:.1} standard errors, over the {d:.0} a correct solve reaches once in 5e8", .{ report.asymmetry, walk_reciprocity });
    return null;
}

/// The deck's lateral coupling reach: 0 for an `r` extraction, which keeps
/// no capacitance; null when the deck states none (`no_halo`).
pub fn couplingHalo(extraction: ingest.deck.Extraction) ?f64 {
    return if (extraction.kind == .r) 0 else extraction.coupling_halo;
}

/// Why the closed forms refused `layer`, named as the deck names it.
pub fn pexRefusal(arena: Allocator, loaded: *const Loaded, err: extract.analytical.Error, layer: LayerId) Allocator.Error![]const u8 {
    const why = switch (err) {
        error.Undescribed => "no pex row gives this conductor a positive sheet resistance",
        error.UndescribedVia => "no pex row gives this via layer a positive resistance per cut",
        error.InvalidGeometry => "not valid geometry for this extraction (an edge off a multiple of 45 degrees, a self-touching or zero-width ring, or a 45-degree edge where this extraction takes rectilinear shapes only), so its conductors cannot be merged exactly",
        error.TooManyTerminals => try std.fmt.allocPrint(arena, "a region has more than {d} terminals for its resistance to be solved between", .{extract.resist.spine.max_terminals}),
        error.MeshTooLarge => try std.fmt.allocPrint(arena, "a region needs more than {d} cells for its resistance to be solved at the deck's resistance cell", .{extract.resist.grid.max_cells}),
        error.PatternEffects => "pex_etch, pex_profile or a pex_colour shift moves the capacitance of a layer the pex_pattern tables price from the drawn shapes",
        error.EffectsUnmodelled => "process effects are read by the area-perimeter regions only, not beside `resistance path|mesh`",
        error.NoWidth => "an etch bias or side-wall slope leaves a region no width",
        error.Shorted => "a mask shift or side-wall slope closes the gap between two shapes",
        error.NoMask => "a region lies on neither of its colour's masks",
        error.Slanted => "process effects read rectangles, and the layer has a 45-degree edge",
        error.NoThickness => "the density table gives a region no thickness",
        error.NoCurrent => "a current-dependent via table, and PEX has no current through the via",
        error.OutOfMemory => return error.OutOfMemory,
    };
    return std.fmt.allocPrint(arena, "layer {s}: {s}", .{ try layerName(arena, loaded, layer), why });
}

/// Why a field solve produced no capacitance, naming the deck layer a mesh
/// refusal is about.
pub fn solveRefusal(arena: Allocator, loaded: *const Loaded, err: extract.capacitance.Error, diag: extract.capacitance.Diagnostic) Allocator.Error![]const u8 {
    const mesh: []const u8 = switch (err) {
        error.TooManyPanels => return "field solve: mesh would exceed the panel limit",
        error.EmptyConductor => return "field solve: selected net has no geometry",
        error.MissingThickness => "no pex row gives this layer a positive thickness and permittivity, so it cannot be meshed",
        error.InvalidGeometry => "not valid rectilinear geometry, so it cannot be meshed exactly",
        error.DielectricConflict => "its dielectric differs from another layer's at the same height, so the stack's permittivity there is not defined",
        error.NotConverged => return std.fmt.allocPrint(arena, "field solve: did not converge: residual {d} after {d} iterations", .{ diag.failure.residual, diag.failure.iterations }),
        error.Breakdown => return std.fmt.allocPrint(arena, "field solve: system broke down at iteration {d}", .{diag.failure.iterations}),
        error.NonFinite => return std.fmt.allocPrint(arena, "field solve: the operator produced a non-finite value at iteration {d}", .{diag.failure.iterations}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    return std.fmt.allocPrint(arena, "layer {s}: {s}", .{ try layerName(arena, loaded, diag.layer), mesh });
}

/// A deck's process stack as the field solver's plain columns.
pub fn stackOf(s: *const ProcessStack) extract.Stack {
    return .{ .thickness_nm = s.thickness_nm, .height_nm = s.height_nm, .sheet_res_ohm_sq = s.sheet_res_ohm_sq, .area_cap_af_um2 = s.area_cap_af_um2, .fringe_cap_af_um = s.fringe_cap_af_um, .dielectric_k = s.dielectric_k, .side_k = s.side_k };
}

// ---- private ----

/// Why a random-walk solve produced no capacitance, naming the deck layer
/// where one applies.
fn walkRefusal(arena: Allocator, loaded: *const Loaded, err: extract.frw.ExtractError, diag: extract.frw.ExtractDiagnostic) Allocator.Error![]const u8 {
    const layer: []const u8 = switch (err) {
        error.EmptyConductor, error.Empty => return "random walk: a selected net has no shape in the field, only junctions or global shapes",
        error.MissingThickness => "no pex row gives this layer a positive thickness and permittivity, so it cannot be extruded",
        error.InvalidGeometry => "not valid rectilinear geometry, so it cannot be cut into boxes exactly",
        error.DielectricConflict => "its dielectric differs from another layer's at the same height, so the stack's permittivity there is not defined",
        error.Invalid => return "random walk: a coordinate, height or permittivity is not finite, or a permittivity not positive",
        error.Short => return std.fmt.allocPrint(arena, "random walk: two selected nets' shapes touch (boxes {d} and {d}), a short with no capacitance between them", .{ diag.solve.scene.box, diag.solve.scene.other }),
        error.OnEnclosure => return std.fmt.allocPrint(arena, "random walk: box {d} of a selected net touches the grounded substrate", .{diag.solve.scene.box}),
        error.OpenLayered => return "random walk: a layered dielectric in open space, which the walk cannot model",
        error.WalkTooLong => return std.fmt.allocPrint(arena, "random walk: walk {d} of selected net {d} passed {d} steps without ending", .{ diag.solve.walk, diag.solve.row, extract.frw.max_steps }),
        error.OutOfMemory => return error.OutOfMemory,
    };
    return std.fmt.allocPrint(arena, "layer {s}: {s}", .{ try layerName(arena, loaded, diag.layer), layer });
}

/// A corner's refusal, under the corner's name.
fn cornerRefusal(arena: Allocator, loaded: *const Loaded, name: geom.StrId, why: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena, "corner {s}: {s}", .{ loaded.strings.resolve(name), why });
}

/// The net of the first terminal in `role`, `extract.none` without one.
fn roleNet(terms: topology.device.Terminals, role: std.meta.Tag(topology.TerminalRole)) u32 {
    for (terms.nets, terms.roles) |n, r| if (r == role) return @backingInt(n);
    return extract.none;
}

/// `selected` and the fill nets of `in_field`, both ascending and
/// disjoint, merged ascending.
fn withFill(scratch: Allocator, selected: []const u32, in_field: []const extract.fill.Fill) Allocator.Error![]const u32 {
    if (in_field.len == 0) return selected;
    const out = try scratch.alloc(u32, selected.len + in_field.len);
    for (selected, out[0..selected.len]) |n, *o| o.* = n;
    for (in_field, out[selected.len..]) |f, *o| o.* = f.net;
    std.mem.sort(u32, out, {}, std.sort.asc(u32));
    for (1..out.len) |i| std.debug.assert(out[i - 1] < out[i]);
    return out;
}

fn dedup(sorted: []u32) []u32 {
    if (sorted.len == 0) return sorted;
    var n: usize = 1;
    for (sorted[1..]) |v| if (v != sorted[n - 1]) {
        sorted[n] = v;
        n += 1;
    };
    return sorted[0..n];
}

/// A layer as the deck names it; its id past the deck's table.
fn layerName(arena: Allocator, loaded: *const Loaded, layer: LayerId) Allocator.Error![]const u8 {
    const layers = &loaded.deck.deck.layers;
    if (@backingInt(layer) < layers.len()) return loaded.strings.resolve(layers.name(layer));
    return std.fmt.allocPrint(arena, "LayerId({d})", .{@backingInt(layer)});
}

/// `n`'s columns copied into `arena`.
fn clone(arena: Allocator, n: *const ParasiticNetwork) Allocator.Error!ParasiticNetwork {
    var out: ParasiticNetwork = .empty;
    inline for (@typeInfo(ParasiticNetwork).@"struct".field_names) |f| try @field(out, f).appendSlice(arena, @field(n, f).items);
    return out;
}

// ---- tests ----

test "a matrix that is not reciprocal is refused, and a non-finite one too" {
    // Oracle: `reciprocityRefusal`'s doc: refused when the asymmetry exceeds
    // the solve's own tolerance (1e-10 here) or is not finite, so 1e-11 and
    // 0 pass and 1e-9, infinity and NaN are refused.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const at = struct {
        fn f(asymmetry: f64) Accuracy {
            return .{ .tolerance = 1e-10, .iterations = 7, .asymmetry = asymmetry, .reciprocity = 1e-10 };
        }
    }.f;
    try std.testing.expect(try reciprocityRefusal(a, at(1e-11)) == null);
    try std.testing.expect(try reciprocityRefusal(a, at(0)) == null);
    try std.testing.expect(try reciprocityRefusal(a, at(1e-9)) != null);
    try std.testing.expect(try reciprocityRefusal(a, at(std.math.inf(f64))) != null);
    try std.testing.expect(try reciprocityRefusal(a, at(std.math.nan(f64))) != null);
}

test "a random walk stopped on its budget, or not reciprocal within its errors, is refused" {
    // Oracle: `walkAccuracyRefusal`'s doc: refused when the budget stopped
    // a row or a pair differs by more than 6 standard errors (NaN too).
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ok: extract.frw.Report = .{ .walks = 1000, .stopped_early = false, .worst = 0.009, .asymmetry = 2.0 };
    try std.testing.expect(try walkAccuracyRefusal(a, ok, 0.01) == null);
    var early = ok;
    early.stopped_early = true;
    try std.testing.expect(try walkAccuracyRefusal(a, early, 0.01) != null);
    var apart = ok;
    apart.asymmetry = 6.5;
    try std.testing.expect(try walkAccuracyRefusal(a, apart, 0.01) != null);
    apart.asymmetry = std.math.nan(f64);
    try std.testing.expect(try walkAccuracyRefusal(a, apart, 0.01) != null);
}
