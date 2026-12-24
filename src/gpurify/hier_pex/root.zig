//! Hierarchical parasitic extraction (report ids P35, S02; catalog
//! PEX-019): each net a placement holds whole and alone extracted once
//! per cell master, every other net in context over the flat layout, and
//! the two joined into the hierarchical netlist (export/hier_spef.zig,
//! export/hier_netlist.zig) and the flat network of the same run.
//!
//! The spine, one transform per line:
//! 1. `flatReason`: a deck line no route bounds sends the run flat;
//! 2. `layoutCells`, `owners.ownersInto`: the top's placements as
//!    instances, their masters (cell and orientation), each flat
//!    polygon's instance; every instance checked to be its master moved;
//! 3. `routes`: the engines the run uses and how far their values read;
//! 4. `pieces.piecesInto`, `homes.homesInto`: each net's home, an instance or the top (a net
//!    its own label names, a recognised capacitor's, field-solved and
//!    field-adjacent nets stay);
//! 5. `classes.classesInto`: each master's nets, internal or boundary;
//!    a net no master holds whole at every placement joins the context;
//! 6. per stack (nominal, then each corner) each master's representative
//!    extracted, kept to its internal elements, the boundary regions
//!    they reach ports (`ports`); the top nets extracted in context, the field solve
//!    laid over them; each reduced and kept to `pex_select`;
//! 7. `flatten.flatInto`: the flat network, every master copied at each
//!    of its instances, for the outputs every flat reader takes.
//!
//! A step that cannot hold the flat answer returns why and leaves the
//! outputs as they were; the caller then runs PEX flat and says so.
//!
//! Contents:
//! - `pub const Master = struct`, `pub const HierPex = struct`, `pub const Trace = struct`
//! - `pub fn runPex(scratch: Allocator, run_arena: Allocator, device: Device, loaded: *const Loaded, extracted: *const Extracted, names: []const []const u8, random_walk: ?f64, loops: run_.LoopOptions, out: *Outputs) Allocator.Error!StageStatus`
//! - `pub fn planInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, out: *const Outputs, plan: *hier_spef.Plan) error{ Refused, OutOfMemory }!void`
//! - `pub fn flatReason(loaded: *const Loaded, loops: run_.LoopOptions) ?[]const u8`
//! - `routes`, `owners`, `derived`, `pieces`, `homes`, `classes`, `networks`, `ports`, `flatten`: the steps; `cards`: the netlist's devices

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Device = geom.Device;
const LayerId = geom.LayerId;
const hier = geom.hier;
const ingest = @import("ingest");
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const Loaded = @import("../load.zig").Loaded;
const Extracted = @import("../extracted.zig").Extracted;
const run_ = @import("../run.zig");
const Outputs = run_.Outputs;
const StageStatus = run_.StageStatus;
const checks_pex = @import("../checks_pex.zig");
const pex_patterns = @import("../pex_patterns.zig");
const pex_select = @import("../pex_select.zig");
const pex_capacitors = @import("../pex_capacitors.zig");
const pex_corners = @import("../pex_corners.zig");
const pex_unstated = @import("../pex_unstated.zig");
const subckt_build = @import("../subckt_build.zig");
const hier_spef = @import("../export/hier_spef.zig");
pub const routes = @import("routes.zig");
pub const owners = @import("owners.zig");
pub const pieces = @import("pieces.zig");
pub const homes = @import("homes.zig");
pub const classes = @import("classes.zig");
pub const networks = @import("networks.zig");
pub const ports = @import("ports.zig");
pub const flatten = @import("flatten.zig");
pub const derived = @import("derived.zig");
pub const cards = @import("cards.zig");
const Role = networks.Role;

/// One master: a cell under one orientation, extracted once.
pub const Master = struct {
    /// The cell's name, with its orientation when the cell has several
    /// masters (`<cell>_R<deg>[_MX][_X<mag>]`).
    name: []const u8,
    /// Per class (classes.zig, then ports.zig's): `keep` internal, `port` a
    /// boundary region an internal element reaches, `drop` neither.
    role: []const Role,
    /// Per stack, the nominal then each corner in deck order: the network
    /// over class ids, each port one node.
    networks: []const ParasiticNetwork,
};

/// A hierarchical run's netlist: the masters, where each is placed and
/// on which flat nets, and the context. Plain slices, so the checkpoint
/// codec stores it.
pub const HierPex = struct {
    masters: []const Master = &.{},
    /// Per instance: its master; its classes' flat nets at
    /// `class_net[inst_first[i]..inst_first[i + 1]]`.
    inst_master: []const u32 = &.{},
    inst_first: []const u32 = &.{},
    class_net: []const u32 = &.{},
    /// Per `class_net` entry, the node a port meets there as its index among
    /// the net's nodes (every stack's are the same); 0 for no port.
    class_at: []const u32 = &.{},
    /// Per stack: the context's network, over flat nets, with nodes only
    /// on the nets extracted in context.
    top: []const ParasiticNetwork = &.{},
    /// The top cell's name: the top subcircuit's and document's.
    top_name: []const u8 = "",
};

/// What a hierarchical run did, for the scale script and the tests.
pub const Trace = struct {
    masters: u32 = 0,
    instances: u32 = 0,
    /// Flat nets extracted in context, and inside some master.
    top_nets: u32 = 0,
    internal_nets: u32 = 0,
    /// The widest reach the homes were decided at, in database units.
    reach: geom.Dbu = 0,
};

/// Why a step refused that the flat run refuses too: it runs flat, so
/// the refusal is its own.
const refused = "the flat run refuses this deck or layout, and says why";

/// One run's extraction across stacks.
const Extraction = struct {
    scratch: Allocator,
    run_arena: Allocator,
    device: Device,
    loaded: *const Loaded,
    extracted: *const Extracted,
    problem: extract.analytical.Problem,
    o: *const owners.Owners,
    cls: *const classes.Classes,
    home: []const u32,
    keep: []const bool,
    class_keep: []const bool,
    field: []const u32,
    random_walk: ?f64,
    /// The recognised capacitors: their nets are all the context's.
    capacitors: extract.capacitors.Capacitors,
    reach: routes.Reaches,
    pieces: *const pieces.Pieces,
    root: hier.CellId,

    /// Every master's and the context's networks on every stack into
    /// `hp`; why not, when an extraction refuses.
    fn run(x: Extraction, stacks: []const *const ingest.deck.ProcessStack, tables: ?pex_patterns.Tables, lib: *const ingest.gds.Library, hp: *HierPex) Allocator.Error!?[]const u8 {
        const o = x.o;
        const masters = try x.run_arena.alloc(Master, o.masterCount());
        const splits = try x.scratch.alloc(ports.Split, masters.len);
        for (masters, splits, 0..) |*m, *split, i| {
            if (try x.master(@intCast(i), stacks, m, split)) |stop| return stop;
            m.name = try masterName(x.run_arena, x.loaded, lib, o, @intCast(i));
        }
        const top = try x.run_arena.alloc(ParasiticNetwork, stacks.len);
        if (try x.context(stacks, tables != null, top)) |stop| return stop;
        var joined: ports.Joined = .{};
        ports.joinInto(x.run_arena, x.scratch, .{ .store = &x.loaded.store, .nets = x.problem.nets, .global = x.problem.global, .owners = o, .splits = splits, .inst_first = x.cls.inst_first, .net = x.cls.net }, &joined) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => refused,
        };
        hp.* = .{ .top_name = x.loaded.strings.resolve(lib.cells.items(.name)[@backingInt(x.root)]), .masters = masters, .inst_master = try x.run_arena.dupe(u32, o.inst_master), .inst_first = joined.inst_first, .class_net = joined.class_net, .class_at = joined.class_at, .top = top };
        return null;
    }

    /// Master `m`'s networks on every stack: its representative over its
    /// classes, ports the union over stacks of the regions touched.
    fn master(x: Extraction, m: u32, stacks: []const *const ingest.deck.ProcessStack, out: *Master, split: *ports.Split) Allocator.Error!?[]const u8 {
        const o = x.o;
        const cls = x.cls;
        const n = cls.classCount(m);
        var polys: std.ArrayList(u32) = .empty;
        for (0..o.layers.len) |k| {
            const rows = o.rowsOf(o.master_rep[m], k);
            for (0..rows.len) |j| try polys.append(x.scratch, rows.at(j));
        }
        var sub: networks.Sub = .{};
        try networks.subInto(x.scratch, &x.loaded.store, polys.items, cls.polyClasses(m), n, &sub);
        const internal = cls.internal[cls.first[m]..cls.first[m + 1]];
        const side = try x.scratch.alloc(Role, n);
        for (side, internal) |*r, in| r.* = if (in) .keep else .drop;
        const raw = try x.scratch.alloc(ParasiticNetwork, stacks.len);
        var touched: []bool = &.{};
        for (raw, stacks, 0..) |*r, s, k| {
            r.* = .empty;
            if (try x.extractOn(&sub, .{}, s, r)) |stop| return stop;
            if (k == 0) {
                touched = try x.scratch.alloc(bool, r.nodeCount());
                @memset(touched, false);
            }
            // A stack changes values, never regions.
            assert(std.mem.eql(u32, r.node_net.items, raw[0].node_net.items));
            networks.touchInto(r, side, touched);
        }
        const lumps = switch (x.loaded.deck.deck.extraction.kind) {
            .c, .cc => true,
            .r, .rc, .rcc => false,
        };
        try ports.splitInto(x.scratch, &raw[0], touched, internal, lumps, split);
        try ports.boxesInto(x.scratch, &sub, x.problem.global, &raw[0], split);
        const role = try x.run_arena.dupe(Role, split.role);
        const keep = try x.scratch.alloc(bool, role.len);
        for (keep, split.base) |*k, c| k.* = x.class_keep[cls.first[m] + c];
        const nets = try x.run_arena.alloc(ParasiticNetwork, stacks.len);
        for (nets, raw) |*net, *r| {
            var kept: ParasiticNetwork = .empty;
            try networks.remapInto(x.scratch, r, role, split.class_of, &kept);
            try extract.reduce.reduce(x.scratch, &kept, x.loaded.deck.deck.extraction);
            net.* = .empty;
            try extract.select.keepNetsInto(x.run_arena, &kept, keep, net);
        }
        out.* = .{ .name = "", .role = role, .networks = nets };
        return null;
    }

    /// The context's network on every stack: the top nets, with the
    /// neighbours a pattern piece reads and the shapes that share a top
    /// net's fringe or stand between two, extracted whole and kept to the
    /// elements between top nets; the field solve laid over it.
    fn context(x: Extraction, stacks: []const *const ingest.deck.ProcessStack, patterns: bool, out: []ParasiticNetwork) Allocator.Error!?[]const u8 {
        const net_count: u32 = @intCast(x.home.len);
        const near = try x.scratch.alloc(bool, net_count);
        const extra = try x.scratch.alloc(bool, x.loaded.store.polyCount());
        const req: homes.Request = .{ .store = &x.loaded.store, .pieces = x.pieces, .owners = x.o, .poly_net = x.extracted.nets.netColumn(), .forced = &.{}, .spreads = &.{}, .reach = x.reach };
        try homes.contextInto(x.scratch, req, x.home, patterns, near, extra);
        const role = try x.scratch.alloc(Role, net_count);
        for (role, x.home) |*r, h| r.* = if (h == owners.top) .keep else .drop;
        var polys: std.ArrayList(u32) = .empty;
        var nets: std.ArrayList(u32) = .empty;
        const poly_net = x.extracted.nets.netColumn();
        for (x.o.layers) |layer| {
            const rows = x.loaded.store.polysOnLayer(layer);
            for (rows.start..rows.end) |p| {
                const net = poly_net[p];
                const take = extra[p] or (net != extract.none and (role[net] == .keep or near[net]));
                if (!take) continue;
                try polys.append(x.scratch, @intCast(p));
                try nets.append(x.scratch, net);
            }
        }
        var sub: networks.Sub = .{};
        try networks.subInto(x.scratch, &x.loaded.store, polys.items, nets.items, net_count, &sub);
        for (out, stacks) |*net, s| {
            var raw: ParasiticNetwork = .empty;
            if (try x.extractOn(&sub, x.capacitors, s, &raw)) |stop| return stop;
            var kept: ParasiticNetwork = .empty;
            const class_of = try x.scratch.dupe(u32, raw.node_net.items);
            for (class_of) |*c| if (role[c.*] != .keep) {
                c.* = networks.no_class;
            };
            try networks.remapInto(x.scratch, &raw, role, class_of, &kept);
            if (x.field.len > 0) {
                var why: []const u8 = "";
                const shapes: checks_pex.FieldShapes = .{ .store = &sub.store, .poly_net = sub.poly_net.items, .nets = &sub.nets, .selected = x.field };
                if (try checks_pex.fieldOverlay(x.scratch, x.run_arena, x.device, x.loaded, x.extracted, shapes, s, x.random_walk, &kept, &why) == null) return refused;
            }
            try extract.reduce.reduce(x.scratch, &kept, x.loaded.deck.deck.extraction);
            net.* = .empty;
            try extract.select.keepNetsInto(x.run_arena, &kept, x.keep, net);
        }
        return null;
    }

    /// The closed forms over `sub` on `stack` into `out`, `capacitors` told
    /// by its nets; why not.
    fn extractOn(x: Extraction, sub: *const networks.Sub, capacitors: extract.capacitors.Capacitors, stack: *const ingest.deck.ProcessStack, out: *ParasiticNetwork) Allocator.Error!?[]const u8 {
        var p = x.problem;
        p.store = &sub.store;
        p.nets = &sub.nets;
        p.capacitors = capacitors;
        p.stack = checks_pex.stackOf(stack);
        var refusal: extract.analytical.Refusal = .{};
        extract.analytical.extractInto(x.scratch, p, out, &refusal) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => refused,
        };
        return null;
    }
};

/// PEX under `--hierarchy hierarchical` (module doc); flat, with
/// `out.pex_flat_because` set, when a step says why.
pub fn runPex(scratch: Allocator, run_arena: Allocator, device: Device, loaded: *const Loaded, extracted: *const Extracted, names: []const []const u8, random_walk: ?f64, loops: run_.LoopOptions, out: *Outputs) Allocator.Error!StageStatus {
    assert(out.parasitics == null and out.pex_hier == null);
    const why = try hierInto(scratch, run_arena, device, loaded, extracted, names, random_walk, loops, out) orelse return .ran;
    assert(out.parasitics == null and out.pex_hier == null);
    out.pex_flat_because = why;
    return checks_pex.runPex(scratch, run_arena, device, loaded, extracted, names, random_walk, loops, out);
}

/// The names the hierarchical writers give `out.pex_hier` (export
/// hier_spef.zig `Plan`), in `arena`: each top net's pin node where the
/// flat writers put it. `Refused`: a label's layer is not valid geometry.
pub fn planInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, out: *const Outputs, plan: *hier_spef.Plan) error{ Refused, OutOfMemory }!void {
    const hp = &out.pex_hier.?;
    const flat = &out.parasitics.?;
    const pins = try arena.alloc(extract.network.NodeId, extracted.nets.netCount());
    try subckt_build.pinNodesInto(arena, loaded, extracted, out, flat, pins);
    const top_pin = try arena.alloc(extract.network.NodeId, pins.len);
    flatten.topPinsInto(hp, flat, pins, top_pin);
    try hier_spef.planInto(arena, hp, try cards.topNames(arena, loaded, extracted), top_pin, hp.top_name, plan);
}

/// Why the deck keeps PEX flat: a line whose values read more than a
/// route bounds, or that the flat writers alone carry. Null: none.
pub fn flatReason(loaded: *const Loaded, loops: run_.LoopOptions) ?[]const u8 {
    const deck = &loaded.deck.deck;
    const m = &deck.pex_models;
    if (deck.connectivity.soft_cut.len > 0) return "the deck joins vias one way (`connect soft_via`)";
    if (m.exclude.items.len > 0) return "`pex_exclude` erases shapes across cell boundaries";
    if (m.scale.items.len > 0) return "`pex_scale` scales the flat network";
    if (m.effects.items.len > 0 or m.via_effects.items.len > 0) return "process effects read each shape's surroundings over a window no route bounds";
    if (m.device.items.len > 0) return "`pex_device` lines add parasitics on the flat devices";
    if (m.tsv.items.len > 0) return "`pex_tsv` lines model cuts through the die";
    if (m.substrate != null) return "`pex_substrate` solves the whole die at once";
    if (m.fill.items.len > 0) return "`pex_fill` treats fill across cell boundaries";
    if (m.reduction.changesNetwork() or m.reduction.pi) return "`pex_reduce` rewrites the whole network";
    if (deck.extraction.coupling_threshold_af > 0) return "a coupling threshold grounds element by element, and a master splits its boundary couplings its own way";
    if (deck.resistance.model != .region) return "the `resistance` line meshes nets between their pins";
    if (deck.sensitivities.len > 0) return "`sensitivity` lines move edges across the flat layout";
    for (deck.corners) |c| if (c.edits.len > 0) return "a corner edits the shapes";
    if (loops.signals.len > 0) return "`--loop` solves loops over the flat layout";
    if (deck.reports.p2p.items.len > 0 or deck.reports.coupling.items.len > 0) return "`report p2p` and `report coupling` read the flat extraction";
    return null;
}

// ---- private ----

fn hierInto(scratch: Allocator, run_arena: Allocator, device: Device, loaded: *const Loaded, extracted: *const Extracted, names: []const []const u8, random_walk: ?f64, loops: run_.LoopOptions, out: *Outputs) Allocator.Error!?[]const u8 {
    if (flatReason(loaded, loops)) |why| return why;
    const deck = &loaded.deck.deck;
    const conn = &deck.connectivity;
    const lib = if (loaded.library) |*l| l else return "the layout is not a cell library (a DEF is drawn flat)";
    // One node on a net is a whole-net fact, and a master sees a part.
    const net_count = extracted.nets.netCount();
    const unstated = try pex_unstated.inShapes(scratch, loaded, &loaded.store, extracted.nets.netColumn(), net_count);
    if (unstated.bridged.len != 0) return try pex_unstated.netRefusal(run_arena, loaded, extracted, unstated.bridged[0]);
    if (unstated.bare.len != 0) return try std.fmt.allocPrint(run_arena, "a net is drawn on layer {s} alone, whose sheet resistance is unstated", .{pex_corners.layerName(loaded, unstated.bare[0].layer)});
    const hs = try layoutCells(scratch, loaded, lib) orelse return "the layout's hierarchy could not be read cell by cell, or it has several top cells";
    var named: std.ArrayList(u32) = .empty;
    if (try pex_select.namedNets(scratch, run_arena, loaded, extracted, names, &named) != null) return refused;
    const layers = try readLayers(scratch, conn);
    var o: owners.Owners = .{};
    owners.ownersInto(scratch, hs, &loaded.store, layers, &o) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Overflow => "a placement leaves the coordinate domain",
        error.Mismatch => "a placement is drawn differently in the flat layout than in its cell",
    };
    if (o.instanceCount() == 0) return "the top cell places nothing";
    // The engines, then the nets the field solver takes (P04).
    const nominal = checks_pex.stackOf(&deck.stack);
    var tables: ?pex_patterns.Tables = null;
    switch (try pex_patterns.tablesOf(run_arena, loaded, nominal)) {
        .none => {},
        .refused => return refused,
        .tables => |t| tables = t,
    }
    const halo = checks_pex.couplingHalo(deck.extraction) orelse return refused;
    var nets: extract.NetPolys = .empty;
    try nets.buildInto(scratch, extracted.nets.netColumn(), net_count);
    var problem: extract.analytical.Problem = .{ .store = &loaded.store, .nets = &nets, .conductors = conn.conductors, .global = conn.bare, .vias = .{ .cut = conn.via_cut, .connects = conn.via_connects }, .stack = nominal, .halo = 0, .grid = loaded.grid, .patterns = if (tables) |t| t.table else null };
    var engine: pex_patterns.Engine = .{};
    var why: []const u8 = "";
    if (!try pex_patterns.engineInto(scratch, run_arena, loaded, extracted, problem, named.items, &engine, &why)) return refused;
    problem.halo = halo;
    // Every stack's reach: the homes hold at each.
    const stacks = try scratch.alloc(*const ingest.deck.ProcessStack, deck.corners.len + 1);
    stacks[0] = &deck.stack;
    for (deck.corners, stacks[1..]) |*c, *s| s.* = &c.stack;
    for (stacks) |s| if (tables) |*t| if (try pex_patterns.stackRefusal(run_arena, t, checks_pex.stackOf(s)) != null) return refused;
    var engines: std.ArrayList(routes.Engine) = .empty;
    try engines.append(scratch, .analytical);
    if (tables != null) try engines.append(scratch, .pattern);
    if (engine.nets.len > 0) try engines.append(scratch, if (random_walk != null) .random_walk else .field);
    const per_um: f64 = @floatFromInt(loaded.grid.dbu_per_um);
    const table_reach = if (tables) |t| routes.tableReach(t.table, per_um) else 0;
    var drawn: std.ArrayList(LayerId) = .empty;
    for (conn.conductors) |layer| if (loaded.store.polysOnLayer(layer).len() > 0) try drawn.append(scratch, layer);
    const widest = routes.reachOf(engines.items, routes.couplingReach(stacks, drawn.items, halo, per_um), table_reach);
    const reach = routes.reachesInto(engines.items, stacks, layers, try unread(scratch, conn), halo, per_um, widest, try scratch.alloc(?geom.Dbu, layers.len));
    // Homes: labelled nets, the field's and a recognised capacitor's, whose
    // coupling is told by its nets, stay at the top.
    const poly_net = extracted.nets.netColumn();
    const forced = try scratch.alloc(bool, net_count);
    const spreads = try scratch.alloc(bool, net_count);
    @memset(forced, false);
    @memset(spreads, false);
    // A label on one net names it at the top; one drawn in a cell is on
    // every instance's net, an open no flat file writes, and stays there.
    for (extracted.ports.net.items, extracted.ports.name.items) |n, label| {
        if (extracted.ports.netsOf(label).len == 1) forced[@backingInt(n)] = true;
    }
    const capacitors = try pex_capacitors.capacitorsOf(scratch, loaded, extracted);
    for (capacitors.nets) |nets_of| for (nets_of) |n| {
        forced[n] = true;
    };
    for (engine.nets) |n| {
        forced[n] = true;
        spreads[n] = true;
    }
    var pieces_: pieces.Pieces = undefined;
    try pieces.piecesInto(scratch, &loaded.store, layers, &pieces_);
    const req: homes.Request = .{ .store = &loaded.store, .pieces = &pieces_, .owners = &o, .poly_net = poly_net, .forced = forced, .spreads = spreads, .reach = reach };
    const home = try scratch.alloc(u32, net_count);
    try homes.homesInto(scratch, req, home);
    var cls: classes.Classes = .{};
    classes.classesInto(scratch, scratch, &loaded.store, &o, poly_net, home, &cls) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Overflow => "the instances' nets pass 2^32 entries",
        error.Unnetted => "a placed polygon is on a net at one placement and on none at another",
    };
    // A net no class holds whole at every placement goes to the context
    // too: from here a home is where a net is extracted.
    const covered = try scratch.alloc(bool, net_count);
    @memset(covered, false);
    for (0..o.instanceCount()) |i| {
        const m = o.inst_master[i];
        for (cls.netsOf(@intCast(i)), cls.internal[cls.first[m]..cls.first[m + 1]]) |net, in| if (in) {
            covered[net] = true;
        };
    }
    for (home, covered) |*h, c| if (!c) {
        h.* = owners.top;
    };
    const keep = try scratch.alloc(bool, net_count);
    if (try pex_select.keptNetsInto(run_arena, loaded, extracted, keep) != null) return refused;
    const class_keep = try classKeep(scratch, &o, &cls, keep) orelse return "`pex_select` keeps a net at one placement of a cell and drops it at another";
    // Each stack's networks, then the flat one.
    const x: Extraction = .{ .scratch = scratch, .run_arena = run_arena, .device = device, .loaded = loaded, .extracted = extracted, .problem = problem, .o = &o, .cls = &cls, .home = home, .keep = keep, .class_keep = class_keep, .field = engine.nets, .random_walk = random_walk, .capacitors = capacitors, .reach = reach, .pieces = &pieces_, .root = hs.roots.items[0] };
    var hp: HierPex = .{};
    if (try x.run(stacks, tables, lib, &hp)) |stop| return stop;
    const notes = try std.mem.concat(run_arena, []const u8, &.{ try pex_unstated.notesOf(run_arena, loaded, extracted, unstated), try pex_capacitors.notesOf(run_arena, capacitors, engine.nets), try pex_capacitors.refusedNotes(run_arena, loaded, extracted) });
    try commit(scratch, run_arena, loaded, &hp, net_count, engine, notes, out);
    out.pex_trace = .{ .masters = o.masterCount(), .instances = o.instanceCount(), .top_nets = countTop(home, &nets), .internal_nets = countInternal(&o, &cls), .reach = widest };
    return null;
}

/// The outputs: the hierarchical netlist, and the flat network of each
/// stack (`flatten`) where the flat run puts it, `notes` with each.
fn commit(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, hp: *const HierPex, net_count: u32, engine: pex_patterns.Engine, notes: []const []const u8, out: *Outputs) Allocator.Error!void {
    const deck = &loaded.deck.deck;
    var nominal: ParasiticNetwork = .empty;
    try flatten.flatInto(run_arena, scratch, hp, 0, net_count, &nominal);
    var corners: std.ArrayList(run_.Corner) = .empty;
    const operating: ?f64 = if (deck.temperature) |t| t.raw else null;
    for (deck.corners, 1..) |*corner, s| {
        var n: ParasiticNetwork = .empty;
        try flatten.flatInto(run_arena, scratch, hp, s, net_count, &n);
        try corners.append(run_arena, .{ .name = corner.name, .network = n, .temperature_k = corner.temperature_k orelse operating, .notes = try std.mem.concat(run_arena, []const u8, &.{ try pex_corners.notesOf(run_arena, loaded, corner), notes }) });
    }
    out.parasitics = nominal;
    out.corners = corners;
    out.field_solved = engine.nets;
    out.engine_notes = engine.notes;
    out.left_out = notes;
    out.pex_hier = hp.*;
}

/// The layers whose polygons carry a net, ascending, each once.
fn readLayers(scratch: Allocator, conn: *const ingest.deck.Connectivity) Allocator.Error![]const LayerId {
    var all: std.ArrayList(LayerId) = .empty;
    try all.appendSlice(scratch, conn.conductors);
    try all.appendSlice(scratch, conn.via_cut);
    try all.appendSlice(scratch, conn.global);
    std.mem.sort(LayerId, all.items, {}, layerLess);
    var n: usize = 0;
    for (all.items) |l| {
        if (n > 0 and all.items[n - 1] == l) continue;
        all.items[n] = l;
        n += 1;
    }
    return all.items[0..n];
}

/// The layers no element reads: a `connect global` layer that is neither
/// conductor nor cut, and one with no stated sheet resistance.
fn unread(scratch: Allocator, conn: *const ingest.deck.Connectivity) Allocator.Error![]const LayerId {
    var out: std.ArrayList(LayerId) = .empty;
    for (conn.global) |l| {
        if (std.mem.findScalar(LayerId, conn.conductors, l) != null) continue;
        if (std.mem.findScalar(LayerId, conn.via_cut, l) == null) try out.append(scratch, l);
    }
    try out.appendSlice(scratch, conn.unstated);
    assert(out.items.len <= conn.bare.len);
    return out.items;
}

fn layerLess(_: void, a: LayerId, b: LayerId) bool {
    return @backingInt(a) < @backingInt(b);
}

/// Per global class its `pex_select` flag, or null when the instances
/// of a master disagree on one.
fn classKeep(scratch: Allocator, o: *const owners.Owners, cls: *const classes.Classes, keep: []const bool) Allocator.Error!?[]const bool {
    const out = try scratch.alloc(bool, cls.first[o.masterCount()]);
    for (0..o.masterCount()) |m| {
        const rep = o.master_rep[m];
        for (cls.netsOf(rep), 0..) |net, c| out[cls.first[m] + c] = keep[net];
    }
    for (0..o.instanceCount()) |i_| {
        const i: u32 = @intCast(i_);
        const base = cls.first[o.inst_master[i]];
        for (cls.netsOf(i), 0..) |net, c| if (out[base + c] != keep[net]) return null;
    }
    return out;
}

/// The cell's name, with the orientation when it has other masters.
fn masterName(arena: Allocator, loaded: *const Loaded, lib: *const ingest.gds.Library, o: *const owners.Owners, m: u32) Allocator.Error![]const u8 {
    const cell = o.master_cell[m];
    const name = loaded.strings.resolve(lib.cells.items(.name)[@backingInt(cell)]);
    var several = false;
    for (o.master_cell, 0..) |c, k| if (c == cell and k != m) {
        several = true;
    };
    if (!several) return name;
    const p = o.master_orient[m];
    const flip: []const u8 = if (p.flip) "_MX" else "";
    if (p.mag == 1) return std.fmt.allocPrint(arena, "{s}_R{d}{s}", .{ name, @as(u32, p.quadrant) * 90, flip });
    return std.fmt.allocPrint(arena, "{s}_R{d}{s}_X{d}", .{ name, @as(u32, p.quadrant) * 90, flip, p.mag });
}

fn countTop(home: []const u32, nets: *const extract.NetPolys) u32 {
    var n: u32 = 0;
    for (home, 0..) |h, net| if (h == owners.top and nets.polysOf(@intCast(net)).len > 0) {
        n += 1;
    };
    return n;
}

fn countInternal(o: *const owners.Owners, cls: *const classes.Classes) u32 {
    var n: u32 = 0;
    for (0..o.instanceCount()) |i| {
        const m = o.inst_master[i];
        for (cls.internal[cls.first[m]..cls.first[m + 1]]) |in| n += @intFromBool(in);
    }
    return n;
}

/// The layout's hierarchy as hier_erc reads it; null when it has several
/// roots or cannot be read.
fn layoutCells(scratch: Allocator, loaded: *const Loaded, lib: *const ingest.gds.Library) Allocator.Error!?*const hier.HierStore {
    const hs: *const hier.HierStore = if (loaded.hierarchy) |*hh| hh else if (loaded.read_hierarchy) |*read| read else read: {
        const hs = try scratch.create(hier.HierStore);
        hs.* = .empty;
        var diag: ingest.gds.Diagnostic = .{};
        ingest.layout.hierarchyInto(scratch, lib, &loaded.deck.deck.layers, .reject, hs, &diag) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        };
        break :read hs;
    };
    if (hs.roots.items.len != 1) return null;
    return hs;
}

// ---- tests ----

test {
    _ = routes;
    _ = owners;
    _ = homes;
    _ = classes;
    _ = networks;
    _ = flatten;
}
