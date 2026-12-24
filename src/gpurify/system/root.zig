//! `gpurify system`: several dies placed into one assembly and checked as
//! one: system LVS (catalog LVS-073, gap report L10) and package- and
//! system-level ESD (ERC-C12, ERC-C13), whose checks are bonds.zig and
//! checks.zig. Ported from src/engine/system.rs.
//!
//! In: a system description (`ingest.system`) naming each die's layout,
//! deck, intent, placement and through-silicon vias, its bonded faces and
//! its package face; and the system netlist, whose unique top places one
//! instance per die, named as the die, and whose ports are the package
//! pins. Out: `Outputs` and a `Summary`, the comparison as the LVS stage,
//! the ESD rows as ERC, on the assembly's grid: the least common multiple
//! of 1 nm and every die's grid, so a die drawn on any grid lands on it
//! exactly. A run: reads every die into one string table, then the system
//! netlist (its model-less cards bind to every die deck's recognisers
//! together); extracts each die, its vias joined as its deck's, and
//! projects it to a graph whose labelled nets are `<die>.<label>`; places
//! and bonds every bonded face's bumps; merges the dies' graphs through
//! the bonds and compares the pins by name; compares the merged graph with
//! the flattened netlist, every net of the top a port, each row naming its
//! die's device or net; compares each die alone with its cell; with an
//! `esd` section, holds die-to-die bumps to their own die's clamps and
//! package pins to the assembly's. Asked for parasitics (a `Pex`
//! request, `--format spef|dspf`), extracts each die's network and joins
//! them through the bonds (pex.zig, catalog PEX-015).
//!
//! Contents:
//! - `pub const SystemRun = struct { strings, grid, outputs, summary }`, `pub const Error`, `pub const Diagnostic`, `pub const Pex = struct { device, out }`
//! - `pub fn run(gpa: Allocator, run_arena: Allocator, io: std.Io, dir: std.Io.Dir, system_path: []const u8, reference_path: []const u8, parasitics: ?Pex, diag: *Diagnostic) Error!SystemRun`
//! - `pub fn allModels(arena: Allocator, dies: []const Die) Allocator.Error!DeviceRecognition`
//! - `pub fn assemblyGrid(arena: Allocator, spec: *const System, dies: []const Die, diag: *Diagnostic) Error!Grid`
//! - `pub fn checkSystem(gpa: Allocator, run_arena: Allocator, spec: *const System, dies: []const Die, intents: []const ?DesignIntent, reference: *const Netlist, strings: *StrTable, parasitics: ?Pex, out: *Outputs, diag: *Diagnostic) Error!Summary`
//! - `pub fn assembleSystem(run_arena: Allocator, spec: *const System, dies: []const Die, strings: *StrTable, out: *lvs.Graph, diag: *Diagnostic) Error!void`
//! - `pub const checks` (checks.zig): `assemble`, pins, ESD rails; `pub const bonds` (bonds.zig): placement, bumps, bonds, alignment, overlap;
//!   `pub const overlap` (overlap.zig): exact shared area; `pub const pex` (pex.zig): the assembly's parasitic network

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Grid = geom.Grid;
const Point = geom.Point;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const System = ingest.system.System;
const Face = ingest.system.Face;
const DesignIntent = ingest.intent.DesignIntent;
const Netlist = ingest.netlist.Netlist;
const DeviceRecognition = ingest.deck.DeviceRecognition;
const check = @import("check");
const lvs = check.lvs;
const Graph = lvs.Graph;
const report = check.report;
const load_ = @import("../load.zig");
const Die = load_.Die;
const extracted_ = @import("../extracted.zig");
const Extracted = extracted_.Extracted;
const unplaced = @import("unplaced.zig");
const run_ = @import("../run.zig");
const Outputs = run_.Outputs;
const Summary = run_.Summary;
const StageStatus = run_.StageStatus;
const reference_ = @import("../reference.zig");
const paramNames = @import("../checks_lvs.zig").paramNames;
const sys = @import("checks.zig");
const names = @import("names.zig");
const alone = @import("alone.zig");
pub const bonds = @import("bonds.zig");
pub const overlap = @import("overlap.zig");
pub const pex = @import("pex.zig");
const Bump = bonds.Bump;
pub const checks = sys;

/// What a system run produced, with the table its names are in and the
/// assembly's grid; everything in the run arena.
pub const SystemRun = struct { strings: StrTable, grid: Grid, outputs: Outputs, summary: Summary };

/// The description (`ingest.system.Error`), a die's or the netlist's read
/// (`load.Error`, `Diagnostic.what` naming it), a die's extraction, or dies
/// and a netlist that make no one assembly (`Assembly`, `Diagnostic.why`).
pub const Error = ingest.system.Error || load_.Error || extracted_.Error || run_.Error || error{Assembly};

pub const Diagnostic = struct {
    system: ingest.system.Diagnostic = .{},
    /// The die, or "the system netlist", a load or extract error is about.
    what: []const u8 = "",
    load: load_.Diagnostic = .{},
    extract: extracted_.Diagnostic = .none,
    /// Why the dies make no one assembly.
    why: []const u8 = "",
};

/// A request for the assembly's parasitics: where the field solves run,
/// and the table the network goes to (empty on entry). A die whose
/// extraction refuses, or a bond with bumps and no interface values,
/// fails the run with `Assembly`.
pub const Pex = struct { device: geom.Device, out: *pex.Assembly };

/// One die, extracted on its own grid and projected, with where it sits
/// and the deck it was extracted with (its system `tsv` joined).
const Placed = struct { extracted: Extracted, graph: Graph, placement: bonds.Placement, deck: ingest.deck.Deck };

/// Where each die's nets landed in the assembled graph.
const Assembly = struct {
    class: []const u32,
    offset: []const u32,

    fn net(s: Assembly, die: u32, n: u32) u32 {
        return s.class[s.offset[die] + n];
    }
};

/// The dies placed, their faces' bumps, the bonded pairs and the graph
/// they make together.
const Built = struct {
    grid: Grid,
    placed: []Placed,
    faces: [][2][]const Bump,
    package: []const Bump,
    pairs: [][]const [2]u32,
    layout: Graph,
    at: Assembly,
};

/// Reads a system description and the system netlist (paths under `dir`),
/// then checks them.
pub fn run(gpa: Allocator, run_arena: Allocator, io: std.Io, dir: std.Io.Dir, system_path: []const u8, reference_path: []const u8, parasitics: ?Pex, diag: *Diagnostic) Error!SystemRun {
    const spec = try ingest.system.readSystem(run_arena, io, dir, system_path, &diag.system);
    var out: SystemRun = .{ .strings = .empty, .grid = undefined, .outputs = .{}, .summary = undefined };
    const dies = try run_arena.alloc(Die, spec.dies.len);
    const intents = try run_arena.alloc(?DesignIntent, spec.dies.len);
    for (spec.dies, dies, intents) |d, *read, *intent| {
        diag.what = d.name;
        read.* = try load_.loadDie(gpa, run_arena, io, dir, d.layout, d.deck, &out.strings, &diag.load);
        intent.* = null;
        if (d.intent) |path| {
            diag.load = .{ .stage = .intent, .path = path };
            intent.* = try ingest.intent.readIntent(run_arena, run_arena, io, dir, path, &out.strings, &diag.load.intent);
        }
    }
    diag.what = "the system netlist";
    diag.load = .{ .stage = .reference, .path = reference_path };
    const text = dir.readFileAlloc(io, reference_path, run_arena, .unlimited) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.Unreadable,
    };
    const ext = std.fs.path.extension(reference_path);
    const models = try allModels(run_arena, dies);
    const reference = try reference_.readReferenceText(run_arena, text, std.mem.eql(u8, ext, ".scs") or std.mem.eql(u8, ext, ".spectre"), &models, &out.strings, &diag.load.netlist);
    out.grid = try assemblyGrid(run_arena, &spec, dies, diag);
    out.summary = try checkSystem(gpa, run_arena, &spec, dies, intents, &reference, &out.strings, parasitics, &out.outputs, diag);
    return out;
}

/// Every die deck's device models together, which a model-less card or an
/// `X` card calling a device of the system netlist binds to.
pub fn allModels(arena: Allocator, dies: []const Die) Allocator.Error!DeviceRecognition {
    var kind: std.ArrayList(ingest.deck.DeviceKind) = .empty;
    var model: std.ArrayList(StrId) = .empty;
    for (dies) |d| {
        try kind.appendSlice(arena, d.deck.deck.devices.kind);
        try model.appendSlice(arena, d.deck.deck.devices.model);
    }
    return .{ .kind = kind.items, .model = model.items };
}

/// The grid the assembly is checked on: the least common multiple of 1000
/// units per µm (so every length the system file states in nanometres
/// lands on it) and every die's grid, so each die's coordinates scale onto
/// it by a whole factor. `Assembly` when a die's factor would pass
/// `Placement.max_scale`.
pub fn assemblyGrid(arena: Allocator, spec: *const System, dies: []const Die, diag: *Diagnostic) Error!Grid {
    std.debug.assert(dies.len == spec.dies.len);
    var per_um: i64 = 1000;
    for (spec.dies, dies) |d, read| {
        const g = read.grid.dbu_per_um;
        std.debug.assert(g > 0);
        const gcd: i64 = @intCast(std.math.gcd(@as(u64, @intCast(per_um)), @as(u64, @intCast(g))));
        const lcm = std.math.mul(i64, @divExact(per_um, gcd), g) catch std.math.maxInt(i64);
        if (@divFloor(lcm, g) > bonds.Placement.max_scale or @divFloor(lcm, per_um) > bonds.Placement.max_scale)
            return assembly(arena, diag, "die {s} is on a grid of {d} units per µm: no common grid with the dies before it ({d} per µm) is a factor of at most {d} finer", .{ d.name, g, per_um, bonds.Placement.max_scale });
        per_um = lcm;
    }
    for (dies) |read| std.debug.assert(@mod(per_um, read.grid.dbu_per_um) == 0);
    return Grid.init(per_um) catch unreachable;
}

/// Checks a system whose dies are read (`dies[i]`, `intents[i]` belong to
/// `spec.dies[i]`), `reference` the system netlist as read, every name in
/// `strings`, into `out` (empty on entry), on `assemblyGrid`; with
/// `parasitics`, the assembly's network too.
pub fn checkSystem(gpa: Allocator, run_arena: Allocator, spec: *const System, dies: []const Die, intents: []const ?DesignIntent, reference: *const Netlist, strings: *StrTable, parasitics: ?Pex, out: *Outputs, diag: *Diagnostic) Error!Summary {
    std.debug.assert(dies.len == spec.dies.len and intents.len == spec.dies.len);
    _ = gpa;
    const a = run_arena;
    const top = try reference.top(a) orelse return assembly(a, diag, "the system netlist has no unique top subcircuit", .{});
    const instance_of = try instances(a, spec, reference, top, strings, diag);
    diag.what = "the system netlist";
    const flat = try ingest.netlist.flattenTop(a, reference, top, strings, &diag.load.netlist);
    try lvs.internRuleIds(a, strings);
    try sys.internRuleIds(a, strings);

    const b = try build(a, spec, dies, strings, out, diag);
    const limits = try a.alloc([2]?geom.Dbu, spec.bond_limits.len);
    const min_area = try a.alloc(?geom.DbuArea, spec.bond_limits.len);
    for (spec.bond_limits, limits, min_area) |l, *o, *m| {
        o.* = .{ try onGrid(a, b.grid, l.max_offset_nm, "max_offset_nm", diag), try onGrid(a, b.grid, l.min_space_nm, "min_space_nm", diag) };
        m.* = try onGridArea(a, b.grid, l.min_overlap_nm2, diag);
    }
    try bonds.checkAlignment(a, b.faces, b.pairs, limits, strings, &out.violations, &out.runs);
    try bonds.checkOverlap(a, b.faces, b.pairs, min_area, strings, &out.violations, &out.runs);

    // A pin's place: the first bump on its die's net, bonded faces first.
    var first_bump: std.AutoHashMapUnmanaged([2]u32, Point) = .empty;
    for (spec.bonds, b.faces) |bond, f| for (bond, f) |face, side| for (side) |bump| {
        const got = try first_bump.getOrPut(a, .{ face.die, @backingInt(bump.net) });
        if (!got.found_existing) got.value_ptr.* = geom.ops.centre(bump.at);
    };
    if (spec.package) |face| for (b.package) |bump| {
        const got = try first_bump.getOrPut(a, .{ face.die, @backingInt(bump.net) });
        if (!got.found_existing) got.value_ptr.* = geom.ops.centre(bump.at);
    };
    var pins: std.ArrayList(sys.Pin) = .empty;
    // Pins in the system netlist's instance order, which the order the
    // description lists its dies in does not change.
    var placing: std.ArrayList([2]u32) = .empty; // (instance, die)
    for (instance_of, 0..) |maybe, die| if (maybe) |instance| try placing.append(a, .{ instance, @intCast(die) });
    std.mem.sort([2]u32, placing.items, {}, lessInstance);
    for (placing.items) |pair| {
        const instance, const die = pair;
        const callee = @backingInt(reference.instance_of.items[instance]);
        const ports = reference.port_net.items[reference.subckt_port_start.items[callee]..reference.subckt_port_start.items[callee + 1]];
        const passed = reference.instance_net.items[reference.instance_net_start.items[instance]..reference.instance_net_start.items[instance + 1]];
        for (ports, passed) |port, net| try pins.append(a, pinOf(b.placed, &first_bump, b.at, die, reference.net_name.items[@backingInt(port)], @backingInt(net)));
    }
    // The top's ports are the package pins, labelled on the package face's die.
    if (spec.package) |face| {
        const row = @backingInt(top);
        for (reference.port_net.items[reference.subckt_port_start.items[row]..reference.subckt_port_start.items[row + 1]]) |port| try pins.append(a, pinOf(b.placed, &first_bump, b.at, face.die, reference.net_name.items[@backingInt(port)], @backingInt(port)));
    }
    try sys.checkPins(a, pins.items, strings, &out.violations, &out.runs);

    const labels = try a.alloc(unplaced.DieLabels, dies.len);
    for (labels, spec.dies, dies, b.placed) |*l, d, *read, *p| l.* = .{ .name = d.name, .grid = read.grid, .provenance = &read.provenance, .layers = &read.deck.deck.layers, .ports = &p.extracted.ports, .placement = p.placement };
    try unplaced.recordInto(a, labels, strings, &out.violations, &out.runs);
    const lvs_status = try compare(a, &b, &flat, reference, top, spec, dies, strings, out);
    try alone.compareDies(a, .{ .spec = spec, .dies = dies, .extracted = try extractions(a, b.placed), .instance_of = instance_of, .reference = reference }, strings, &out.violations, &out.runs, &diag.load.netlist);
    // Bonds, alignment, pins and the dies alone count as LVS, the stage the
    // system's summary reports them under (DRC is not selected).
    try run_.tagRuns(a, out, .lvs);
    const erc: StageStatus = if (spec.esd) |esd| try esdRows(a, spec, esd, b.placed, labels, intents, b.faces, b.package, &b.layout, b.at, strings, out, diag) else .not_selected;
    try run_.tagRuns(a, out, .erc);
    if (parasitics) |request| {
        const extracted = try a.alloc(*const Extracted, b.placed.len);
        const decks = try a.alloc(ingest.deck.Deck, b.placed.len);
        const placement = try a.alloc(bonds.Placement, b.placed.len);
        for (b.placed, extracted, decks, placement) |*p, *e, *d, *at| {
            e.* = &p.extracted;
            d.* = p.deck;
            at.* = p.placement;
        }
        const in: pex.Inputs = .{ .spec = spec, .grid = b.grid, .placement = placement, .dies = dies, .decks = decks, .extracted = extracted, .faces = b.faces, .pairs = b.pairs, .class = b.at.class, .offset = b.at.offset, .net_name = b.layout.net_name.items, .strings = strings };
        if (!try pex.extractInto(a, request.device, in, request.out, &diag.why)) return error.Assembly;
    }
    try nameShapes(a, spec, dies, strings, out);
    return run_.summarize(run_arena, out, .{ .not_selected, erc, lvs_status, .not_selected });
}

/// The graph `checkSystem` compares: every die extracted and projected, its
/// labelled nets `<die>.<label>`, the dies' nets merged through the bonded
/// bumps, into `out` (empty on entry). Refuses what `checkSystem` refuses
/// of the dies and the system file.
pub fn assembleSystem(run_arena: Allocator, spec: *const System, dies: []const Die, strings: *StrTable, out: *Graph, diag: *Diagnostic) Error!void {
    std.debug.assert(dies.len == spec.dies.len);
    std.debug.assert(out.netCount() == 0);
    try sys.internRuleIds(run_arena, strings);
    var rows: Outputs = .{};
    out.* = (try build(run_arena, spec, dies, strings, &rows, diag)).layout;
}

// ---- private ----

fn assembly(arena: Allocator, diag: *Diagnostic, comptime fmt: []const u8, args: anytype) Error {
    diag.why = try std.fmt.allocPrint(arena, fmt, args);
    return error.Assembly;
}

/// Per die, the top instance of the system netlist named as it, if any.
/// Every instance the top places must be a die.
fn instances(arena: Allocator, spec: *const System, reference: *const Netlist, top: ingest.netlist.SubcktId, strings: *const StrTable, diag: *Diagnostic) Error![]const ?u32 {
    const out = try arena.alloc(?u32, spec.dies.len);
    @memset(out, null);
    for (0..reference.instance_of.items.len) |instance| {
        if (reference.instance_subckt.items[instance] != top) continue;
        const name = strings.resolve(reference.instance_name.items[instance]);
        const die = for (spec.dies, 0..) |d, i| (if (std.mem.eql(u8, d.name, name)) break i) else return assembly(arena, diag, "the system netlist places instance {s}, which is no die of the system", .{name});
        out[die] = @intCast(instance);
    }
    return out;
}

/// Places, extracts and bonds every die (`system.unbonded_bump` and
/// `system.multi_bonded_bump` into `out`), then assembles their graphs.
fn build(a: Allocator, spec: *const System, dies: []const Die, strings: *StrTable, out: *Outputs, diag: *Diagnostic) Error!Built {
    const grid = try assemblyGrid(a, spec, dies, diag);
    const placed = try place(a, spec, dies, grid, strings, diag);
    // Each face once, however many dies it meets (an interposer's).
    var unique: std.ArrayList(Face) = .empty;
    const face_of = try a.alloc([2]u32, spec.bonds.len);
    for (spec.bonds, face_of, 0..) |bond, *ids, k| {
        for (bond, ids) |face, *id| id.* = for (unique.items, 0..) |u, i| {
            if (u.die == face.die and std.mem.eql(u8, u.layer, face.layer)) break @intCast(i);
        } else blk: {
            try unique.append(a, face);
            break :blk @intCast(unique.items.len - 1);
        };
        for (face_of[0..k]) |other| if (@min(other[0], other[1]) == @min(ids[0], ids[1]) and @max(other[0], other[1]) == @max(ids[0], ids[1]))
            return assembly(a, diag, "two bonds join die {s}'s {s} to die {s}'s {s}", .{ spec.dies[bond[0].die].name, bond[0].layer, spec.dies[bond[1].die].name, bond[1].layer });
    }
    const placed_faces = try a.alloc([]const Bump, unique.items.len);
    for (unique.items, placed_faces) |face, *f| f.* = try bumps(a, spec, dies, placed, face, strings, diag);
    const faces = try a.alloc([2][]const Bump, spec.bonds.len);
    for (face_of, faces) |ids, *f| f.* = .{ placed_faces[ids[0]], placed_faces[ids[1]] };
    const package: []const Bump = if (spec.package) |face| try bumps(a, spec, dies, placed, face, strings, diag) else &.{};
    const pairs = try a.alloc([]const [2]u32, faces.len);
    try bonds.checkBonds(a, placed_faces, face_of, strings, &out.violations, &out.runs, pairs);

    const offset = try a.alloc(u32, placed.len);
    var nets: u32 = 0;
    for (placed, offset) |p, *o| {
        o.* = nets;
        nets += p.graph.netCount();
    }
    var joins: std.ArrayList([2]u32) = .empty;
    for (spec.bonds, faces, pairs) |bond, f, ps| for (ps) |pr| try joins.append(a, .{ offset[bond[0].die] + @backingInt(f[0][pr[0]].net), offset[bond[1].die] + @backingInt(f[1][pr[1]].net) });
    const graphs = try a.alloc(*const Graph, placed.len);
    for (placed, graphs) |*p, *g| g.* = &p.graph;
    var layout: Graph = .{};
    var class: std.ArrayList(u32) = .empty;
    try sys.assemble(a, graphs, joins.items, &layout, &class);
    std.debug.assert(class.items.len == nets);
    return .{ .grid = grid, .placed = placed, .faces = faces, .package = package, .pairs = pairs, .layout = layout, .at = .{ .class = class.items, .offset = offset } };
}

/// Extracts every die on its own grid, its system-stated vias joined as its
/// deck's `connect via` lines, projects it to a graph whose labelled nets
/// are `<die>.<label>`, and converts its placement onto the assembly's grid.
fn place(arena: Allocator, spec: *const System, dies: []const Die, grid: Grid, strings: *StrTable, diag: *Diagnostic) Error![]Placed {
    const out = try arena.alloc(Placed, dies.len);
    for (spec.dies, dies, out) |d, read, *p| {
        diag.what = d.name;
        p.deck = try withTsv(arena, d, &read, strings, diag);
        p.extracted = try extracted_.extractLayout(arena, arena, &read.store, &p.deck, &read.provenance, &diag.extract);
        p.graph = .{};
        try lvs.fromLayoutInto(arena, &p.extracted.nets, &p.extracted.devices, &p.extracted.ports, strings, read.grid, &p.graph);
        for (p.graph.net_name.items) |*name| if (name.*) |label| {
            name.* = try strings.intern(arena, try std.fmt.allocPrint(arena, "{s}.{s}", .{ d.name, strings.resolve(label) }));
        };
        const dx = grid.toDbu(geom.Qty(.length, .nano){ .raw = d.origin_nm[0] }) catch return assembly(arena, diag, "die {s}: origin_nm {any} is not a whole number of grid units", .{ d.name, d.origin_nm });
        const dy = grid.toDbu(geom.Qty(.length, .nano){ .raw = d.origin_nm[1] }) catch return assembly(arena, diag, "die {s}: origin_nm {any} is not a whole number of grid units", .{ d.name, d.origin_nm });
        const scale = @divExact(grid.dbu_per_um, read.grid.dbu_per_um);
        p.placement = .{ .scale = scale, .mirror = d.mirror, .quarter_turns = d.quarter_turns, .dx = dx, .dy = dy };
    }
    return out;
}

/// The die's deck, with the system's `tsv` as one more `connect via` row
/// when it states one: its layers must be the deck's, the ends conductors.
fn withTsv(arena: Allocator, d: ingest.system.DieSpec, read: *const Die, strings: *const StrTable, diag: *Diagnostic) Error!ingest.deck.Deck {
    var deck = read.deck.deck;
    const tsv = d.tsv orelse return deck;
    var ids: [3]geom.LayerId = undefined;
    for ([3][]const u8{ tsv.layer, tsv.front, tsv.back }, &ids) |name, *id| {
        id.* = deck.layers.id(strings, name) orelse return assembly(arena, diag, "die {s}: its tsv names {s}, which its deck does not declare", .{ d.name, name });
        if (deck.layers.isEdges(id.*)) return assembly(arena, diag, "die {s}: its tsv names {s}, an edge layer, which carries no net", .{ d.name, name });
    }
    const c = &deck.connectivity;
    for (ids[1..], [2][]const u8{ tsv.front, tsv.back }) |id, name| {
        if (std.mem.indexOfScalar(geom.LayerId, c.conductors, id) == null) return assembly(arena, diag, "die {s}: its tsv joins {s}, which its deck does not connect as a conductor", .{ d.name, name });
    }
    const row: u32 = @intCast(c.via_cut.len);
    c.via_cut = try std.mem.concat(arena, geom.LayerId, &.{ c.via_cut, &.{ids[0]} });
    c.via_connects = try std.mem.concat(arena, [2]geom.LayerId, &.{ c.via_connects, &.{.{ ids[1], ids[2] }} });
    if (c.via_stack.len != 0) c.via_stack = try std.mem.concat(arena, u32, &.{ c.via_stack, &.{row} });
    std.debug.assert(c.via_cut.len == c.via_connects.len);
    return deck;
}

/// The bumps of one face, placed.
fn bumps(arena: Allocator, spec: *const System, dies: []const Die, placed: []const Placed, face: Face, strings: *const StrTable, diag: *Diagnostic) Error![]const Bump {
    const name = spec.dies[face.die].name;
    const read = &dies[face.die];
    const layer = read.deck.deck.layers.id(strings, face.layer) orelse return assembly(arena, diag, "die {s}: its deck has no layer {s}", .{ name, face.layer });
    const die = &placed[face.die];
    var out: std.ArrayList(Bump) = .empty;
    var bad: geom.PolyId = undefined;
    const first = if (@backingInt(layer) < read.store.layerCount()) read.store.polysOnLayer(layer).start else 0;
    bonds.bumpsInto(arena, .{ .store = &read.store, .nets = &die.extracted.nets, .devices = &die.extracted.devices }, layer, die.placement, &out, &bad) catch |err| return switch (err) {
        error.Hole => assembly(arena, diag, "die {s}, layer {s}: shape {d} is a hole: a bump is one outline", .{ name, face.layer, @backingInt(bad) - first }),
        error.NoArea => assembly(arena, diag, "die {s}, layer {s}: shape {d} encloses no area", .{ name, face.layer, @backingInt(bad) - first }),
        error.NoNet => assembly(arena, diag, "die {s}, layer {s}: shape {d} is on no net: the layer is not a conductor", .{ name, face.layer, @backingInt(bad) - first }),
        error.OutOfRange => assembly(arena, diag, "die {s}, layer {s}: shape {d} lands past the assembly's range on its grid of {d} units per µm", .{ name, face.layer, @backingInt(bad) - first, die.placement.scale * read.grid.dbu_per_um }),
        error.OutOfMemory => error.OutOfMemory,
    };
    const base = shapeBase(dies, face.die);
    if (base + read.store.polyCount() > std.math.maxInt(u32)) return assembly(arena, diag, "die {s}: the dies up to it hold more than 2^32 - 1 shapes", .{name});
    for (out.items) |*b| b.poly = @fromBackingInt(@as(u32, @intCast(base + @backingInt(b.poly))));
    return out.items;
}

/// The assembly's row of die `die`'s first shape: the dies' stores one
/// after another, so a finding names a shape of any die.
fn shapeBase(dies: []const Die, die: usize) u64 {
    var base: u64 = 0;
    for (dies[0..die]) |d| base += d.store.polyCount();
    return base;
}

/// Tells the report which layer of which die each shape a finding names is
/// on: `<die>.<layer>`, as an assembly's nets are named.
fn nameShapes(arena: Allocator, spec: *const System, dies: []const Die, strings: *StrTable, out: *Outputs) Allocator.Error!void {
    if (out.violations.len() == 0) return;
    for (spec.dies, dies, 0..) |d, read, die| {
        const base = shapeBase(dies, die);
        const start = read.store.layer_start.items;
        if (base + read.store.polyCount() > std.math.maxInt(u32)) return; // no bump of it, nor of a later die, was placed
        for (0..read.store.layerCount()) |l| if (start[l] != start[l + 1]) {
            const name = try std.fmt.allocPrint(arena, "{s}.{s}", .{ d.name, strings.resolve(read.deck.deck.layers.name(@fromBackingInt(@as(u16, @intCast(l))))) });
            try out.violations.layers.name(arena, try strings.intern(arena, name), @fromBackingInt(@as(u32, @intCast(base + start[l]))));
        };
    }
}

fn onGrid(arena: Allocator, grid: Grid, nm: ?f64, what: []const u8, diag: *Diagnostic) Error!?geom.Dbu {
    const v = nm orelse return null;
    return grid.toDbu(geom.Qty(.length, .nano){ .raw = v }) catch assembly(arena, diag, "a bond's {s} {d} is not a whole number of grid units", .{ what, v });
}

/// An area in nm² as square units of `grid`, exactly or refused. The grid
/// is a whole multiple of 1000 per µm, so a whole nm² always lands.
fn onGridArea(arena: Allocator, grid: Grid, nm2: ?f64, diag: *Diagnostic) Error!?geom.DbuArea {
    const v = nm2 orelse return null;
    const k: f64 = @floatFromInt(@divExact(grid.dbu_per_um, 1000));
    const units = v * k * k;
    if (!(units == @floor(units) and units < 0x1p100)) return assembly(arena, diag, "a bond's min_overlap_nm2 {d} is not a whole number of square grid units", .{v});
    return @intFromFloat(units);
}

fn pinOf(placed: []const Placed, first_bump: *const std.AutoHashMapUnmanaged([2]u32, Point), at: Assembly, die: u32, name: StrId, reference: u32) sys.Pin {
    const nets = placed[die].extracted.ports.netsOf(name);
    if (nets.len == 0) return .{ .reference = reference, .layout = std.math.maxInt(u32), .at = report.nowhere };
    const net = @backingInt(nets[0]);
    return .{ .reference = reference, .layout = at.net(die, net), .at = first_bump.get(.{ die, net }) orelse report.nowhere };
}

fn lessInstance(_: void, x: [2]u32, y: [2]u32) bool {
    return x[0] < y[0];
}

fn extractions(a: Allocator, placed: []const Placed) Allocator.Error![]const *const Extracted {
    const out = try a.alloc(*const Extracted, placed.len);
    for (placed, out) |*p, *o| o.* = &p.extracted;
    return out;
}

/// The flat comparison: the assembled graph against the flattened system
/// netlist, every net of its top a port, within the strictest of the dies'
/// `lvs tolerance default`s; refused when a die's deck states none. Each
/// discrepancy row names its die's device or net (names.zig).
fn compare(a: Allocator, b: *const Built, flat: *const Netlist, reference: *const Netlist, top: ingest.netlist.SubcktId, spec: *const System, dies: []const Die, strings: *StrTable, out: *Outputs) Error!StageStatus {
    var tolerance = std.math.inf(f64);
    for (spec.dies, dies) |d, read| {
        const stated = read.deck.deck.lvs.default_tolerance orelse return .{ .refused = try std.fmt.allocPrint(a, "die {s}: its deck states no `lvs tolerance default`", .{d.name}) };
        tolerance = @min(tolerance, stated);
    }
    var schematic: Graph = .{};
    try lvs.fromReferenceInto(a, flat, @fromBackingInt(0), &schematic);
    // The top's own nets are the flattened netlist's first rows: each joins
    // pins of dies, as a bonded net joins labelled ones in the layout.
    var top_nets: usize = 0;
    for (reference.net_subckt.items) |s| top_nets += @intFromBool(s == top);
    const is_port = try a.alloc(bool, top_nets);
    @memset(is_port, false);
    for (schematic.port_net.items) |net| if (net < top_nets) {
        is_port[net] = true;
    };
    for (is_port, 0..) |port, net| if (!port) try schematic.port_net.append(a, @intCast(net));
    var traced: lvs.Traced = .{};
    try lvs.compareTraced(a, &b.layout, &schematic, .{ .params = paramNames(strings), .param_tolerance = tolerance }, &.{}, &traced);
    out.lvs = traced;
    return switch (traced.verdict) {
        .match => .ran,
        .mismatch => {
            const first = out.violations.len();
            try lvs.records.recordDiscrepancies(a, traced.found.items, &.{}, strings, &out.violations);
            const views = try a.alloc(names.DieView, dies.len);
            for (views, spec.dies, dies, b.placed) |*v, d, *read, *p| v.* = .{ .name = d.name, .grid = read.grid, .store = &read.store, .extracted = &p.extracted, .devices = p.graph.deviceCount() };
            try names.nameRows(a, .{ .dies = views, .layout = &b.layout, .class = b.at.class, .offset = b.at.offset, .schematic = &schematic, .flat = flat, .traced = &out.lvs.? }, first, strings, &out.violations);
            return .ran;
        },
        .inconclusive => |why| .{ .refused = switch (why) {
            .round_limit => "the comparison did not conclude: RoundLimit",
            .ambiguous_top => "the comparison did not conclude: AmbiguousTop",
        } },
    };
}

/// The ESD rows: `system.esd_d2d` per die through its own clamps,
/// `system.esd_package` through the assembly's, `system.esd_iec` for the
/// named pins through the system-rated clamps; skipped for no intent,
/// refused when a die's intent names a supply only a label on no shape has.
fn esdRows(a: Allocator, spec: *const System, esd: ingest.system.EsdSpec, placed: []const Placed, labels: []const unplaced.DieLabels, intents: []const ?DesignIntent, faces: []const [2][]const Bump, package: []const Bump, layout: *const Graph, at: Assembly, strings: *StrTable, out: *Outputs, diag: *Diagnostic) Error!StageStatus {
    const clamps = try internAll(a, strings, esd.clamps);
    const rated = try internAll(a, strings, esd.system_clamps);
    const named = try internAll(a, strings, esd.system_pins);
    const rules = [3]StrId{ strings.get("system.esd_d2d").?, strings.get("system.esd_package").?, strings.get("system.esd_iec").? };
    const any_intent = for (intents) |i| (if (i != null) break true) else false;
    if (!any_intent) {
        const configured: usize = if (named.len == 0) 2 else 3;
        for (rules[0..configured]) |rule| try out.runs.append(a, .{ .rule = rule, .outcome = .{ .skipped = .no_design_intent }, .examined = 0, .violations = 0 });
        return .ran;
    }
    for (labels, intents) |l, intent| if (intent) |i| if (try unplaced.lostSupply(a, l, i.supply_net, strings)) |why| return .{ .refused = why };
    const supply = try a.alloc([]u8, placed.len);
    for (placed, intents, supply) |*p, intent, *s| s.* = try rails(a, p, if (intent) |*i| i else null);
    const assembled = try a.alloc(u8, layout.netCount());
    @memset(assembled, 0);
    for (supply, 0..) |bits, die| for (bits, 0..) |b, net| {
        assembled[at.net(@intCast(die), @intCast(net))] |= b;
    };
    // Die-to-die bumps, each through its own die alone.
    var before = out.violations.len();
    var examined: u64 = 0;
    for (placed, 0..) |*p, die| {
        var pads: std.ArrayList(sys.Pad) = .empty;
        for (spec.bonds, faces) |bond, f| for (bond, f) |face, side| if (face.die == die) for (side) |b| try pads.append(a, .{ .net = @backingInt(b.net), .at = geom.ops.centre(b.at) });
        examined += try sys.esdPadsInto(a, rules[0], &p.graph, supply[die], clamps, pads.items, &out.violations);
    }
    try appendRun(a, out, rules[0], before, examined);
    const face = spec.package.?; // the system reader refuses esd without a package face
    var pads: std.ArrayList(sys.Pad) = .empty;
    for (package) |b| try pads.append(a, .{ .net = at.net(face.die, @backingInt(b.net)), .at = geom.ops.centre(b.at) });
    before = out.violations.len();
    examined = try sys.esdPadsInto(a, rules[1], layout, assembled, clamps, pads.items, &out.violations);
    try appendRun(a, out, rules[1], before, examined);
    if (named.len == 0) return .ran;
    const ports = &placed[face.die].extracted.ports;
    var exposed: std.ArrayList(sys.Pad) = .empty;
    for (package) |b| {
        const is_named = for (ports.namesOf(b.net)) |n| (if (std.mem.findScalar(StrId, named, n) != null) break true) else false;
        if (is_named) try exposed.append(a, .{ .net = at.net(face.die, @backingInt(b.net)), .at = geom.ops.centre(b.at) });
    }
    for (named, esd.system_pins) |name, text| {
        const on_a_bump = for (package) |b| (if (std.mem.findScalar(StrId, ports.namesOf(b.net), name) != null) break true) else false;
        if (!on_a_bump) return assembly(a, diag, "system pin {s} labels no bump of the package face", .{text});
    }
    before = out.violations.len();
    examined = try sys.esdPadsInto(a, rules[2], layout, assembled, rated, exposed.items, &out.violations);
    try appendRun(a, out, rules[2], before, examined);
    return .ran;
}

fn internAll(a: Allocator, strings: *StrTable, texts: []const []const u8) Allocator.Error![]const StrId {
    const out = try a.alloc(StrId, texts.len);
    for (texts, out) |n, *o| o.* = try strings.intern(a, n);
    return out;
}

fn appendRun(a: Allocator, out: *Outputs, rule: StrId, before: u32, examined: u64) Allocator.Error!void {
    try out.runs.append(a, .{ .rule = rule, .outcome = .ran, .examined = examined, .violations = std.math.lossyCast(u32, out.violations.len() - before) });
}

/// A die's supply bits per net, from the labels its intent declares.
fn rails(a: Allocator, die: *const Placed, intent: ?*const DesignIntent) Allocator.Error![]u8 {
    const bits = try a.alloc(u8, die.graph.netCount());
    @memset(bits, 0);
    const i = intent orelse return bits;
    for (bits, 0..) |*slot, net| for (die.extracted.ports.namesOf(@fromBackingInt(@as(u32, @intCast(net))))) |name| {
        if (i.supplyRole(name)) |s| slot.* |= switch (s.role) {
            .power => sys.power,
            .ground => sys.ground,
        };
    };
    return bits;
}
