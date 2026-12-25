//! Hierarchical ERC (report ids E43, S02; catalog ERC-I1): the deck's
//! `.cell` kinds (kinds.zig) checked once per cell master on the nets no
//! placement joins outward, and once on the nets traced across cell
//! boundaries, with the report the flat run gives: each finding at every
//! placement of its cell, named by its polygon's flat id. Every other
//! kind runs on the flat extraction, as without this path. The flat ids
//! come from the hierarchy (path_ids.zig) when hierarchical LVS expanded
//! no placement, so no flat store is read; else from the flat store's
//! boxes (flat_ids.zig), when there is one.
//!
//! The spine, one transform per line:
//! 1. `layoutCells`: the layout's hierarchy, or why the run is flat;
//! 2. `hier_lvs.extractInto`: each cell extracted once, its nets joined
//!    to its children's at each placement (L-HIER's connectivity);
//! 3. `part.classify` per cell: closed, open and phantom nets;
//! 4. `trace.traceInto`: the open nets joined through every placement
//!    into one design over their own placed polygons, and the counts;
//! 5. per cell, the `.cell` rows on its closed nets (`part.closedInto`),
//!    each finding checked to sit on its net's lowest polygon; then the
//!    same rows on the traced design;
//! 6. `emit`: per row, the parts' outcomes joined, `examined` summed (a
//!    cell's times its placements), the traced findings copied and each
//!    cell's findings placed at every instance.
//!
//! A step that cannot hold the flat answer (a polygon with no single flat
//! id, a device on a child's net its cell never joins,
//! parts whose outcomes differ but by a refusal) leaves nothing appended
//! and returns why: the caller then runs every row flat.
//!
//! Contents:
//! - `pub const Trace = struct`, `pub const Done = struct`, `pub const Request = struct`
//! - `pub fn checkCells(scratch: Allocator, run_arena: Allocator, req: Request, out: *Violations, runs: *std.ArrayList(RuleRun), spared: *std.ArrayList(report.Spared), trace: *Trace) Allocator.Error!?[]const u8`
//! - `pub fn flatView(arena: Allocator, rs: *const RuleSet) Allocator.Error!RuleSet`
//! - `kinds`: the route table; `part`, `trace`, `ids`, `path_ids`, `flat_ids`: the steps

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const PolyId = geom.PolyId;
const hier = geom.hier;
const CellId = hier.CellId;
const Place = hier.Place;
const ingest = @import("ingest");
const check = @import("check");
const erc = check.erc;
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const Outcome = report.Outcome;
const RuleSet = erc.RuleSet;
const Kind = erc.Kind;
const Record = erc.head.Record;
const Design = erc.head.Design;
const topology = check.topology;
const hier_lvs = @import("../hier_lvs/root.zig");
const Loaded = @import("../load.zig").Loaded;
pub const kinds = @import("kinds.zig");
pub const part = @import("part.zig");
pub const trace = @import("trace.zig");
pub const flat_ids = @import("flat_ids.zig");
pub const path_ids = @import("path_ids.zig");
pub const ids = @import("ids.zig");
const FlatIds = flat_ids.FlatIds;
const PathIds = path_ids.PathIds;
const Ids = ids.Ids;
const Part = part.Part;
const Classes = part.Classes;

/// What a hierarchical ERC run did, for tests and benchmarks.
pub const Trace = struct {
    /// Cells extracted once each, and instances placed in all.
    cells: u32 = 0,
    instances: u64 = 0,
    /// Nets the trace joined across cell boundaries.
    traced_nets: u32 = 0,
    /// Findings of the cells' closed nets as placed, and of traced nets.
    cell_findings: u64 = 0,
    traced_findings: u64 = 0,
};

/// `checkCells`'s findings and runs, and its trace: what load keeps when
/// it checked ERC's rules ahead of a run without the flat layout
/// (`Loaded.erc_cells`).
pub const Done = struct {
    violations: Violations = .{},
    runs: std.ArrayList(RuleRun) = .empty,
    spared: std.ArrayList(report.Spared) = .empty,
    trace: Trace = .{},
};

/// What `checkCells` reads.
pub const Request = struct {
    /// The deck's ERC rules; only the `.cell` kinds' tables are read.
    rs: *const RuleSet,
    loaded: *const Loaded,
};

const Error = trace.Error || part.Error || error{Unproven};

/// One part's rows run: its findings and runs, in dispatch order.
const Ran = struct {
    found: Violations = .{},
    runs: std.ArrayList(RuleRun) = .empty,
    spared: std.ArrayList(report.Spared) = .empty,
};

const Hier = struct {
    scratch: Allocator,
    rs: *const RuleSet,
    loaded: *const Loaded,
    ext: *const hier_lvs.Extraction,
    ids: Ids,
    /// Per cell, its classes, closed part and rows' result.
    classes: []?Classes = &.{},
    parts: []Part = &.{},
    ran: []Ran = &.{},

    fn run(h: *Hier, out: *Violations, runs: *std.ArrayList(RuleRun), spared: *std.ArrayList(report.Spared), tr: *Trace) Error!void {
        const ext = h.ext;
        const cells = ext.circuits.len;
        h.classes = try h.scratch.alloc(?Classes, cells);
        @memset(h.classes, null);
        h.parts = try h.scratch.alloc(Part, cells);
        h.ran = try h.scratch.alloc(Ran, cells);
        for (h.parts, h.ran) |*p, *r| {
            p.* = .{};
            r.* = .{};
        }
        for (ext.order) |cell| h.classes[@backingInt(cell)] = try part.classify(h.scratch, &ext.circuits[@backingInt(cell)], h.loaded.deck.deck.layers.derived_start);
        var traced: trace.Traced = .{};
        try trace.traceInto(h.scratch, .{ .ext = ext, .classes = h.classes, .ids = h.ids, .layer_count = @intCast(h.loaded.deck.deck.layers.len()) }, &traced);
        for (ext.order) |cell| {
            const k = @backingInt(cell);
            const c = &ext.circuits[k];
            try part.closedInto(h.scratch, c.store.polyCount(), &c.extracted, &h.classes[k].?, &h.parts[k]);
            try h.runRows(.{ .store = &c.store, .nets = &h.parts[k].nets, .devices = &h.parts[k].devices }, &h.parts[k].ports, &h.ran[k]);
            try checkAnchors(&c.store, &h.parts[k], &h.ran[k]);
        }
        var top: Ran = .{};
        try h.runRows(.{ .store = &traced.store, .nets = &traced.part.nets, .devices = &traced.part.devices }, &traced.part.ports, &top);
        // Placed into tables of its own first: a placement that fails
        // leaves `out`, `runs` and `spared` as they were.
        var found: Violations = .{};
        var rows: std.ArrayList(RuleRun) = .empty;
        var ports: std.ArrayList(report.Spared) = .empty;
        var counts: Trace = .{ .cells = @intCast(ext.order.len), .instances = traced.instances, .traced_nets = traced.part.nets.netCount() };
        try h.emit(&traced, &top, &found, &rows, &ports, &counts);
        try out.extend(h.scratch, &found);
        try runs.appendSlice(h.scratch, rows.items);
        try spared.appendSlice(h.scratch, ports.items);
        tr.* = counts;
    }

    /// Every `.cell` kind's rows over one design, in a fixed order.
    fn runRows(h: *Hier, d: Design, ports: *const topology.port.PortTable, into: *Ran) Allocator.Error!void {
        var facts: erc.facts.NetFacts = .{};
        try erc.facts.classifyNetsInto(h.scratch, d.nets, d.devices, &facts);
        const r: Record = .{ .gpa = h.scratch, .out = &into.found, .runs = &into.runs, .spared = &into.spared };
        const t = &h.rs.tables;
        inline for (comptime cellKinds()) |k| switch (k) {
            .floating_gate => try erc.topology.checkFloatingGate(r, d, &facts, ports, &t.floating_gate),
            .fanout => try erc.topology.checkFanout(r, d, &t.fanout),
            else => @compileError("hier_erc: kind " ++ @tagName(k) ++ " is routed .cell but has no dispatch here"),
        };
    }

    /// Per row: the parts' outcomes joined, `examined` summed and the nets
    /// spared merged; the traced findings, then each cell's at every instance, when it ran.
    fn emit(h: *Hier, traced: *const trace.Traced, top: *const Ran, out: *Violations, runs: *std.ArrayList(RuleRun), ports: *std.ArrayList(report.Spared), tr: *Trace) Error!void {
        const rows = top.runs.items.len;
        const count = traced.count;
        for (0..rows) |i| {
            var outcome = top.runs.items[i].outcome;
            var examined = top.runs.items[i].examined;
            var spared: report.Spared = .{ .rule = top.runs.items[i].rule };
            if (report.Spared.of(top.spared.items, spared.rule)) |s| spared.merge(s);
            for (h.ext.order) |cell| {
                const k = @backingInt(cell);
                const ran = h.ran[k].runs.items[i];
                assert(ran.rule == top.runs.items[i].rule);
                outcome = try joinOutcome(outcome, ran.outcome);
                examined +|= ran.examined *| count[k];
                const own = report.Spared.of(h.ran[k].spared.items, spared.rule) orelse continue;
                // Labels are the top cell's alone, and it is placed once.
                assert(count[k] == 1);
                spared.merge(own);
            }
            const before = out.len();
            if (outcome == .ran) {
                const from = firstOf(top, i);
                for (from..from + top.runs.items[i].violations) |row| {
                    // A traced finding names its net's row in the traced
                    // store; the flat id is that row's.
                    var v = top.found.get(@intCast(row));
                    if (v.shape_a == report.no_shape or v.shape_b != report.no_shape) return error.Unproven;
                    v.shape_a = @fromBackingInt(traced.flat[@backingInt(v.shape_a)]);
                    try out.push(h.scratch, v);
                }
                tr.traced_findings += top.runs.items[i].violations;
                try h.placeRow(i, out);
                tr.cell_findings += out.len() - before - top.runs.items[i].violations;
            }
            try runs.append(h.scratch, .{ .rule = top.runs.items[i].rule, .outcome = outcome, .examined = examined, .violations = @intCast(@min(out.len() - before, std.math.maxInt(u32))) });
            if (spared.count > 0) try ports.append(h.scratch, spared);
        }
    }

    /// Row `i`'s findings of every cell, at every instance, top down.
    fn placeRow(h: *Hier, i: usize, out: *Violations) Error!void {
        var any = false;
        for (h.ran) |*r| any = any or (r.runs.items.len > i and r.runs.items[i].violations > 0);
        if (!any) return;
        const frame = try h.ids.root(h.ext.top);
        defer h.ids.leave(frame);
        try h.placeAt(i, h.ext.top, .identity, 0, frame, out);
    }

    /// The instance of `cell` at `place` (its ids' `frame`): row `i`'s
    /// findings, each at its net's least flat polygon there, placed.
    fn placeAt(h: *Hier, i: usize, cell: CellId, place: Place, depth: u32, frame: u32, out: *Violations) Error!void {
        assert(depth <= h.ext.circuits.len);
        const k = @backingInt(cell);
        const ran = &h.ran[k];
        const c = &h.ext.circuits[k];
        const from = firstOf(ran, i);
        for (from..from + ran.runs.items[i].violations) |row| {
            var v = ran.found.get(@intCast(row));
            const net = h.parts[k].nets.netOf(v.shape_a);
            var least: ?struct { flat: u32, poly: PolyId } = null;
            for (h.parts[k].nets.polysOf(net)) |poly| {
                const flat = try h.ids.of(frame, cell, &c.store, @backingInt(poly), place) orelse continue;
                if (least == null or flat < least.?.flat) least = .{ .flat = flat, .poly = poly };
            }
            const at = least orelse return error.Unproven;
            const first = c.store.firstVertex(at.poly);
            const q = place.apply(first.x, first.y) orelse return error.Overflow;
            v.shape_a = @fromBackingInt(at.flat);
            v.layer = c.store.polyLayer(at.poly);
            v.at = .{ .x = q[0], .y = q[1] };
            try out.push(h.scratch, v);
        }
        for (h.ext.work.cells[k].refs.items, 0..) |ref, r| for (0..ref.count()) |e| {
            const child = place.compose(ref.element(@intCast(e))) orelse return error.Overflow;
            const child_frame = try h.ids.enter(frame, cell, @intCast(r), @intCast(e));
            defer h.ids.leave(child_frame);
            try h.placeAt(i, ref.child, child, depth + 1, child_frame, out);
        };
    }
};

/// The `.cell` rows of `req.rs` checked hierarchically into `out`, `runs`
/// and `spared` (module doc), all grown in `scratch` (as `erc.check` grows
/// them); null when they were. Otherwise nothing is appended and the
/// reason the run is flat returns, in `run_arena` or static.
pub fn checkCells(scratch: Allocator, run_arena: Allocator, req: Request, out: *Violations, runs: *std.ArrayList(RuleRun), spared: *std.ArrayList(report.Spared), tr: *Trace) Allocator.Error!?[]const u8 {
    const loaded = req.loaded;
    const deck = &loaded.deck.deck;
    if (hier_lvs.flatReason(deck)) |why| return why;
    const lib = if (loaded.library) |*l| l else return "the layout is not a cell library (a DEF is drawn flat)";
    const hs = try layoutCells(scratch, loaded, lib) orelse return "the layout's hierarchy could not be read cell by cell, or it has several top cells";
    const ext = try scratch.create(hier_lvs.Extraction);
    var hdiag: hier_lvs.Diagnostic = .{};
    hier_lvs.extractInto(scratch, hs, lib, hs.roots.items[0], deck, &loaded.strings, &loaded.net_names, ext, &hdiag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return try std.fmt.allocPrint(run_arena, "the extraction of cell {s} alone could not be made ({t})", .{ loaded.strings.resolve(lib.cells.items(.name)[@backingInt(hdiag.cell)]), err }),
    };
    // Flat ids from the hierarchy when hierarchical LVS expanded nothing;
    // else from the flat store's boxes, when load built one.
    const path = try scratch.create(PathIds);
    const flat = try scratch.create(FlatIds);
    const named: Ids = if (PathIds.init(scratch, hs, &ext.work, deck.layers.derived_start)) |p| path: {
        path.* = p;
        break :path .{ .path = path };
    } else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TooLarge => return reasonOf(error.TooLarge),
        error.Expanded => if (loaded.hierarchy != null) return reasonOf(error.Expanded) else by_box: {
            flat.* = try .init(scratch, &loaded.store);
            break :by_box .{ .flat = flat };
        },
    };
    var h: Hier = .{ .scratch = scratch, .rs = req.rs, .loaded = loaded, .ext = ext, .ids = named };
    h.run(out, runs, spared, tr) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => reasonOf(err),
    };
    return null;
}

/// `rs` without its `.cell` kinds' rows: what the flat extraction checks
/// under a hierarchical run. Shares every other table with `rs`.
pub fn flatView(arena: Allocator, rs: *const RuleSet) Allocator.Error!RuleSet {
    var view = rs.*;
    inline for (comptime std.enums.values(Kind)) |k| if (comptime kinds.route(k) == .cell) {
        @field(view.tables, @tagName(k)) = .{};
    };
    view.order = .empty;
    for (rs.order.items) |slot| if (kinds.route(slot.kind) == .flat) try view.order.append(arena, slot);
    return view;
}

// ---- private ----

/// The `.cell` kinds, in kind order.
fn cellKinds() []const Kind {
    var out: []const Kind = &.{};
    for (std.enums.values(Kind)) |k| if (kinds.route(k) == .cell) {
        out = out ++ &[_]Kind{k};
    };
    return out;
}

/// Every finding of a cell's part names a closed net at its lowest
/// polygon, the anchor `placeAt` moves: the context rule (kinds.zig).
fn checkAnchors(store: *const geom.GeometryStore, p: *const Part, ran: *const Ran) Error!void {
    for (0..ran.found.len()) |row| {
        const v = ran.found.get(@intCast(row));
        if (v.shape_a == report.no_shape or v.shape_b != report.no_shape) return error.Unproven;
        const net = p.nets.netOf(v.shape_a);
        if (net == .none or p.nets.polysOf(net)[0] != v.shape_a) return error.Unproven;
        if (!std.meta.eql(v.at, store.firstVertex(v.shape_a)) or v.layer != store.polyLayer(v.shape_a)) return error.Unproven;
    }
}

/// The first finding row of run `i` in `ran`.
fn firstOf(ran: *const Ran, i: usize) usize {
    var from: usize = 0;
    for (ran.runs.items[0..i]) |r| from += r.violations;
    assert(from + ran.runs.items[i].violations <= ran.found.len());
    return from;
}

/// Two parts' outcomes of one row as the flat run's: a refusal in any
/// part refuses the row (the flat run refuses on the same input); any
/// other difference is unproven.
fn joinOutcome(a: Outcome, b: Outcome) Error!Outcome {
    if (std.meta.eql(a, b)) return a;
    if ((a == .ran and b == .refused) or (a == .refused and b == .ran)) return .refused;
    return error.Unproven;
}

/// The layout's hierarchy, the one load read or one read here; null when
/// it cannot be read cell by cell or has several top cells.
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

fn reasonOf(err: Error) []const u8 {
    return switch (err) {
        error.OutOfMemory => unreachable,
        error.Missing => "a cell's polygon, placed, is no flat polygon (a derived figure the flat layout merges across cells)",
        error.Ambiguous => "two flat polygons on one layer share a box, so a placed polygon has no single flat name",
        error.Phantom => "a device of a cell has a terminal on a child's net the cell never joins",
        error.Derived => "a cell that brings in a child's shapes has a net drawn only on derived layers, which may be the child's",
        error.Overflow => "a placement leaves the coordinate domain",
        error.Inconsistent => "the cell-by-cell extraction and the flat layout disagree",
        error.TooLarge => "the traced nets need 2^32 or more nodes, or a flat id passes 2^32",
        error.Expanded => "hierarchical LVS expanded overlapping placements into their parents, and without the flat layout their shapes have no flat ids",
        error.Unproven => "a cell's finding is not on its net's lowest polygon, or its parts disagree",
    };
}

// ---- tests ----

test {
    _ = kinds;
    _ = part;
    _ = trace;
    _ = flat_ids;
    _ = ids;
    _ = path_ids;
}
