//! What the hierarchical suites share: a layout and deck loaded from bytes
//! through the loader a run uses, the flat and hierarchical DRC run side by
//! side over it, and their reports compared row by row.
//!
//! Contents:
//! - `pub const test_deck`: every hierarchical kind, a derived layer, a global and an unproven kind
//! - `pub const local_deck`: its local rules
//! - `pub const test_layers`: the deck's drawn stream pairs
//! - `pub fn loadCells(arena: Allocator, cells: []const gds.Structure, deck: []const u8) !gpurify.Loaded`
//! - `pub const Both = struct`, `pub fn runBoth(arena: Allocator, loaded: *const gpurify.Loaded, device: Device) !Both`
//! - `pub fn runHier(arena: Allocator, loaded: *const gpurify.Loaded, device: Device) !Both`
//! - `pub fn expectSame(strings: *const StrTable, b: *const Both) !void`
//! - `pub fn cpu(threads: u16) Device`
//! - `pub const Json = struct { json, flatless }`, `pub fn runJson(a: Allocator, cells: []const gds.Structure, deck: []const u8, mode: gpurify.hier_drc.Mode) !Json`

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Device = geom.Device;
const StrTable = geom.StrTable;
const check = @import("check");
const Violations = check.report.Violations;
const RuleRun = check.report.RuleRun;
const gpurify = @import("gpurify");
const Path = gpurify.hier_drc.Path;
const testgen = @import("testgen");
const gds = testgen.gds;
const gpa = testing.allocator;
const io = testing.io;

/// The generated hierarchies' deck: on `a`, `b` and the cut `v`, one rule
/// per hierarchical kind (a minimum area with LEF58_AREA's exceptions, an
/// enclosure meeting one of several overhang pairs, both enclosure halos, forbidden, wide, attached and corner spacing,
/// angle, a width table and the Euclidean enclosure both ways among them), then rules on
/// derived layers
/// computed cell by cell (one per operation `need.localDerived` takes,
/// then layers made from those, two and three deep, then edge layers and
/// a rule of each edge kind on them, the Euclidean one also with a limit
/// that reaches across neighbouring placements, then a sized layer of a
/// sized layer, whose frames grow by both sizings, and the gaps of one
/// layer and of two),
/// then rules the table sends flat: a density, an end of line and an
/// angle over every layer. `ab_counted` is read by no rule: without the
/// flat store its figures are only counted, to number those above it.
pub const test_deck =
    \\grid 1nm
    \\layer a = gds(1, 0)
    \\layer b = gds(2, 0)
    \\layer v = gds(3, 0)
    \\layer ab_counted = a and b
    \\layer ab = a and b
    \\layer a_not_b = a not b
    \\layer a_or_v = a or v
    \\layer a_by_b = a.interacting(b)
    \\layer a_apart = a.not_interacting(b)
    \\layer v_out = v.outside(a)
    \\layer v_in = v.inside(b)
    \\layer ab_by_v = ab.interacting(v)
    \\layer anb_out = a_not_b.outside(v)
    \\layer chain = ab_by_v or a_apart
    \\layer a_over_b = a.overlapping(b)
    \\layer b_cov_v = b.covering(v)
    \\layer b_uncov_v = b.not_covering(v)
    \\layer b_two_a = b.interacting(a, 2, 3)
    \\layer ab_holes = a_or_v.holes()
    \\layer a_big = a.with_area(>= 0.005um2)
    \\layer a_wide = a.with_width(> 60nm)
    \\layer a_rect = a.rectangles()
    \\layer a_nonrect = a.non_rectangles()
    \\layer a_long = a.with_bbox_max(>= 200nm)
    \\layer a_ring = a_or_v.with_holes(>= 1)
    \\layer a_box = a.extents()
    \\layer a_grow = a.sized(20nm)
    \\layer a_shrink = a.sized(-8nm)
    \\layer ab_grow = ab.sized(31nm, 12nm)
    \\layer grow_not_b = a_grow not b
    \\layer box_grow = a_box.sized(15nm)
    \\layer ea_v = a.edges().vertical()
    \\layer ea_h = a.edges().horizontal()
    \\layer ea_and_b = a.edges() and b.edges()
    \\layer ea_not_b = a.edges() not b.edges()
    \\layer ea_apart = a.edges().not_interacting(v)
    \\layer eab_by_v = ab.edges().interacting(v)
    \\layer ea_in_b = ea_v.inside_part(b)
    \\layer grow_grow = a.sized(10nm).sized(12nm)
    \\layer a_gap = a.gaps(< 45nm)
    \\layer ab_gap = a.gaps(b, < 30nm)
    \\rule a.width width(a) >= 40nm
    \\rule a.max_width width(a) <= 300nm
    \\rule v.size size(v) == 30nm x 30nm
    \\rule a.notch notch(a) >= 35nm
    \\rule a.space space(a) >= 50nm
    \\rule a.space.tol tolerance 6nm space(a) >= 50nm
    \\rule a.b.space space(a, b) >= 25nm
    \\rule a.area area(a) >= 5000nm2
    \\rule a.area.except area(a; except_min_width: 60nm, except_edge_length: 250nm, except_min_size: [45nm x 120nm], rect_width: 80nm) >= 20000nm2
    \\rule v.a.enclosure enclosure(v, a) >= 15nm
    \\rule v.b.noncoincident enclosure(v, b, noncoincident) >= 10nm
    \\rule v.a.full_width full_width(v, a)
    \\rule v.b.adjacent enclosure(v, b, adjacent) >= 12nm
    \\rule v.a.opposite enclosure(v, a, opposite) >= 20nm
    \\rule v.a.any enclosure(v, a; any: [5nm x 25nm, 12nm x 18nm])
    \\rule v.b.extra_cut enclosure(v, b; width: 100nm, extra_cut: 70nm, other: a) >= 18nm
    \\rule v.a.euclid enclosure(v, a, euclidean) >= 15nm
    \\rule v.b.euclid_outer enclosure(v, b, euclidean_outer) >= 12nm
    \\rule b.a.extension extension(b, a) >= 20nm
    \\rule a.b.overlap overlap(a, b) >= 15nm
    \\rule a.hole hole_area(a) >= 20000nm2
    \\rule v.forbidden forbidden(v)
    \\rule a.wide wide_space(a; width: 100nm) >= 70nm
    \\rule a.corner corner_space(a) >= 45nm
    \\rule a.wide_attached wide_space(a; width: 100nm, attached: 30nm) >= 60nm
    \\rule a.wide_stub wide_space(a; width: 100nm, attached: 30nm, stub: (min: 20nm, max: 60nm)) >= 60nm
    \\rule a.angle angle(a; allowed: [0deg, 90deg])
    \\rule a.width_table width(a, horizontal; allowed: [50nm, 100nm], open_last: true)
    \\rule ab.space space(ab) >= 30nm
    \\rule anb.width width(a_not_b) >= 40nm
    \\rule aov.space space(a_or_v) >= 50nm
    \\rule aby.area area(a_by_b) >= 5000nm2
    \\rule aap.notch notch(a_apart) >= 35nm
    \\rule vout.size size(v_out) == 30nm x 30nm
    \\rule vin.b.enclosure enclosure(v_in, b) >= 15nm
    \\rule abv.space space(ab_by_v) >= 30nm
    \\rule anbo.width width(anb_out) >= 40nm
    \\rule chain.space space(chain) >= 40nm
    \\rule abv.forbidden forbidden(ab_by_v)
    \\rule aob.space space(a_over_b) >= 50nm
    \\rule bcv.width width(b_cov_v) >= 40nm
    \\rule bucv.notch notch(b_uncov_v) >= 35nm
    \\rule b2a.width width(b_two_a) >= 40nm
    \\rule eaob.width width(a_over_b.edges() and b.edges()) >= 40nm
    \\rule abh.area area(ab_holes) >= 3000nm2
    \\rule abig.space space(a_big) >= 60nm
    \\rule awide.notch notch(a_wide) >= 40nm
    \\rule arect.space space(a_rect) >= 55nm
    \\rule anr.width width(a_nonrect) >= 45nm
    \\rule along.space space(a_long, b) >= 25nm
    \\rule aring.space space(a_ring) >= 40nm
    \\rule aring.forbidden forbidden(a_ring)
    \\rule eabig.length length(a_big.edges() and b.edges()) >= 30nm
    \\rule abox.space space(a_box, b) >= 20nm
    \\rule agrow.space space(a_grow) >= 45nm
    \\rule ashrink.width width(a_shrink) >= 30nm
    \\rule abgrow.notch notch(ab_grow) >= 40nm
    \\rule gnb.area area(grow_not_b) >= 4000nm2
    \\rule bgrow.forbidden forbidden(box_grow.interacting(v))
    \\rule e.length length(ea_and_b) >= 30nm
    \\rule e.width width(ea_v) >= 40nm
    \\rule e.facing facing_space(ea_h) >= 50nm
    \\rule e.space space(ea_apart) >= 45nm
    \\rule e.b.space space(ea_not_b, b.edges()) >= 30nm
    \\rule e.enclosure enclosure(ea_not_b, b) >= 20nm
    \\rule e.euclid enclosure(eab_by_v, b, euclidean) >= 20nm
    \\rule e.euclid.far enclosure(ea_v, b, euclidean) >= 90nm
    \\rule e.forbidden forbidden(ea_in_b or (ea_h and b.edges()))
    \\rule ggrow.space space(grow_grow) >= 30nm
    \\rule agap.forbidden forbidden(a_gap)
    \\rule abgap.forbidden forbidden(ab_gap.interacting(v))
    \\rule a.density density(a; window: 1000nm, step: 1000nm) >= 0.01
    \\rule a.eol eol_space(a; eol_width: 45nm) >= 40nm
    \\rule all.angle angle(; allowed: [0deg, 90deg])
    \\
;

/// `test_deck` up to the rules the table sends flat: every rule runs per
/// cell without the flat store (each derived polygon layer up to those
/// the rules read is computed cell by cell, so its figures are numbered
/// there), so a hierarchical DRC-only run needs none.
pub const local_deck = blk: {
    @setEvalBranchQuota(100_000);
    break :blk test_deck[0..std.mem.indexOf(u8, test_deck, "rule a.density").?];
};

/// `test_deck`'s drawn stream pairs.
pub const test_layers = [_][2]u16{ .{ 1, 0 }, .{ 2, 0 }, .{ 3, 0 } };

/// One layout's DRC both ways, each report sorted canonically, and the path
/// each rule took. Everything in the caller's arena.
pub const Both = struct {
    flat: Violations,
    flat_runs: []const RuleRun,
    hier: Violations,
    hier_runs: []const RuleRun,
    paths: []const Path,
    /// Placement elements whose cell result was reused, and expanded; of
    /// the reused, those of interacting arrays evaluated by pitch.
    reused: u64,
    expanded: u64,
    stencilled: u64 = 0,

    /// How many rules ran per cell.
    pub fn hierarchical(b: *const Both) u32 {
        var n: u32 = 0;
        for (b.paths) |p| n += @intFromBool(p == .hierarchical);
        return n;
    }
};

/// One run's JSON report, and whether it left out the flat store.
pub const Json = struct { json: []const u8, flatless: bool };

/// CPU kernels on `threads` workers.
pub fn cpu(threads: u16) Device {
    return .{ .backend = .cpu, .min_work = .never, .threads = threads };
}

/// One DRC-only run of `cells` under `deck` as the CLI runs it, in `mode`:
/// its JSON report, in `a`.
pub fn runJson(a: Allocator, cells: []const gds.Structure, deck: []const u8, mode: gpurify.hier_drc.Mode) !Json {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, cells, &bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });
    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, run_arena.allocator(), io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck" }, .{ .checks = .{ .drc = true }, .drc_mode = mode }, &.{}, &diag);
    const header: gpurify.@"export".Header = .{ .tool_version = "0.1.0", .deck_path = "t.deck", .layout_path = "t.gds" };
    var out: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &r.outputs.violations, &r.outputs.waived, r.outputs.runs.items, r.outputs.run_domain.items, r.outputs.refusals.items, r.summary);
    return .{ .json = out.written(), .flatless = r.loaded.hierarchy != null };
}

/// `cells` written as GDSII and loaded with `deck` from a scratch directory.
pub fn loadCells(arena: Allocator, cells: []const gds.Structure, deck: []const u8) !gpurify.Loaded {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, cells, &bytes);
    var diag: gpurify.LoadDiagnostic = .{};
    return gpurify.loadBytes(gpa, arena, io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck" }, bytes.items, &.{}, &diag);
}

/// The deck's DRC rows over `loaded`, flat (`check.drc.run`, the spine a
/// run calls) and hierarchical; no net column, so a net rule refuses both
/// ways alike.
pub fn runBoth(arena: Allocator, loaded: *const gpurify.Loaded, device: Device) !Both {
    var b = try runHier(arena, loaded, device);
    var runs: std.ArrayList(RuleRun) = .empty;
    try check.drc.run(arena, device, null, &loaded.deck.drc, &loaded.store, null, &b.flat, &runs);
    b.flat_runs = runs.items;
    try b.flat.sortCanonical(arena);
    return b;
}

/// `runBoth`'s hierarchical half alone, its flat half empty.
pub fn runHier(arena: Allocator, loaded: *const gpurify.Loaded, device: Device) !Both {
    const rs = &loaded.deck.drc;
    var b: Both = .{ .flat = .{}, .flat_runs = &.{}, .hier = .{}, .hier_runs = &.{}, .paths = &.{}, .reused = 0, .expanded = 0 };
    var trace: gpurify.hier_drc.Trace = .{ .paths = try arena.alloc(Path, rs.len()) };
    var hruns: std.ArrayList(RuleRun) = .empty;
    var hs: geom.hier.HierStore = .empty;
    defer hs.deinit(gpa);
    const usable = try gpurify.hier_drc.prepare(gpa, loaded, &hs);
    // Each rule's evaluation on the testing allocator: a leak fails the test.
    try gpurify.hier_drc.run(arena, gpa, device, null, rs, loaded, if (usable) &hs else null, null, .{}, &b.hier, &hruns, &trace);
    b.hier_runs = hruns.items;
    b.paths = trace.paths;
    b.reused = trace.reused;
    b.expanded = trace.expanded;
    b.stencilled = trace.stencilled;
    try b.hier.sortCanonical(arena);
    return b;
}

/// Fails, naming the first rule and row that differ, unless both reports
/// hold the same rows and the same runs.
pub fn expectSame(strings: *const StrTable, b: *const Both) !void {
    try testing.expectEqual(b.flat_runs.len, b.hier_runs.len);
    for (b.flat_runs, b.hier_runs) |f, h| {
        if (!std.meta.eql(f, h)) {
            std.debug.print("rule {s}: flat {any}, hierarchical {any}\n", .{ strings.resolve(f.rule), f, h });
            return error.TestExpectedEqual;
        }
    }
    try testing.expectEqual(b.flat.len(), b.hier.len());
    for (0..b.flat.len()) |row| {
        const f = b.flat.get(@intCast(row));
        const h = b.hier.get(@intCast(row));
        if (!std.meta.eql(f, h)) {
            std.debug.print("row {d} of rule {s}: flat {any}, hierarchical {any}\n", .{ row, strings.resolve(f.rule), f, h });
            return error.TestExpectedEqual;
        }
    }
    try testing.expectEqual(b.flat.fix_row.items.len, b.hier.fix_row.items.len);
}
