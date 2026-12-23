//! The early subset's class table (src/gpurify/early/classes.zig) against
//! what "local" means, as two metamorphic relations on seeded layouts:
//!
//! - reach: a local rule's findings in the layout's window do not change
//!   when shapes are added on every drawn layer a millimetre away, farther
//!   than any local rule's lengths, to the left, so the die's lower-left
//!   corner moves too;
//! - nets: a local rule's findings do not change whatever net column it
//!   is given: the extraction's, none, every shape on one net, or every
//!   shape on its own.
//!
//! Every rule a harness deck classes local is held to both, on the shipped
//! decks and on a deck with a row of every local kind they lack; every
//! local kind must be among them. A global kind (window density) breaks
//! the first and a connectivity kind (net spacing) the second, so the
//! relations would catch either misclassified; a kind hier_drc runs per
//! cell, local by its own differential, must be classed local.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const check = @import("check");
const report = check.report;
const gpurify = @import("gpurify");
const paths = @import("paths");
const classes = gpurify.early.classes;
const common = @import("common.zig");
const gpa = testing.allocator;
const io = testing.io;

/// The far shapes' left side, nm: a millimetre left of the window, off
/// every grid a deck's window step or pitch is likely to divide.
const far_x0: i32 = -1_000_337;

/// A finding at or right of this x is in the window: the far shapes and
/// every finding they make lie left of it.
const window_x: i64 = -500_000;

/// The local DRC kinds no shipped deck writes, one row each, on the
/// layers of a three-metal stack, `allowed_width`, `overlap` and
/// `space_table`, which the shipped decks' random layouts break only by
/// luck, and a `measure` rule of each local source; the rows as
/// docs/src/reference writes them.
const extra_deck =
    \\grid 1nm
    \\layer m1 = gds(1, 0)
    \\layer v1 = gds(2, 0)
    \\layer m2 = gds(3, 0)
    \\layer v2 = gds(4, 0)
    \\layer m3 = gds(5, 0)
    \\layer p = gds(6, 0)
    \\layer pe = p.edges()
    \\connect conductors [m1, m2, m3]
    \\connect via v1 [m2, m1]
    \\connect via v2 [m3, m2]
    \\rule pj space(m1, m2, projection) >= 100nm
    \\rule prl prl_space(m1; prl: 1um) >= 300nm
    \\rule chs cheesing(m1) <= 2um2
    \\rule red redundant_via(v1; within: 200nm) >= 2
    \\rule mc min_cuts(v1, m2, m1; width: 1um) >= 2
    \\rule vs via_stack(v1, v2) <= 1
    \\rule map via_map(v1, m1, m2; below_min: 100nm, below_max: 1um, above_min: 100nm, above_max: 1um, cut: 100nm x 100nm)
    \\rule mxc max_space(v1) <= 2um
    \\rule cs space(v1, center) >= 300nm
    \\rule vas via_array_space(v1; array: 15) >= 280nm
    \\rule ar aspect_ratio(m1) <= 3
    \\rule cc size(v1; allowed: [200nm x 200nm, 100nm x 300nm])
    \\rule ia interior_angle(p) >= 87deg
    \\rule ok valid(p)
    \\rule ang angle(p; allowed: [0deg, 90deg])
    \\rule st min_step(m1; max_edges: 1) >= 140nm
    \\rule sta min_step(m1; between_eol: 100nm) >= 140nm
    \\rule fs forbidden_space(m2; min: 100nm, max: 150nm, prl: 200nm)
    \\rule eolw eol_space(m2; eol_width: 90nm, within: 25nm, parallel: none, end_to_end: none) >= 100nm
    \\rule ko eol_keep_out(m2; eol_width: 90nm, backward: 0nm, side: 50nm, forward: 150nm)
    \\rule eolx eol_extension_space(m2; eol_width: [90nm], extension: [50nm], end_to_end: [none], side_length: none) >= 100nm
    \\rule pw protrusion_width(m1; wide: 1um) >= 300nm
    \\rule koz keep_out_zone(v1; class: 100nm x 200nm, to: none, end_side: 50nm, end_forward: 80nm, side_side: 60nm, side_forward: 40nm)
    \\rule tw two_width_table(m2; width: [0nm, 500nm], prl: [none, 500nm], space: [[150nm, 200nm], [200nm, 300nm]])
    \\rule sl span_length(m1; x: [100nm, 200nm, 400nm], y: [100nm, 200nm, 400nm])
    \\rule inf influence_space(m1; width: [1um], within: [500nm], space: [300nm])
    \\rule cor corner_space(m1; corner: convex, width: [0nm, 200nm], space: [50nm, 100nm], space_y: none, corner_to_corner: false, except_eol: 80nm, min_length: none, except_same: none)
    \\rule trk on_track(m2, horizontal; pitch: 200nm, offset: 100nm, count: none)
    \\rule mxw max_wire_space(m1) <= 2um
    \\rule ort orthogonal_space(v1; within: [100nm], space: [200nm])
    \\rule dw diag_width(p) >= 300nm
    \\rule ds diag_space(p) >= 400nm
    \\rule de diag_edge_length(p) >= 500nm
    \\rule er enclosure(pe, m2, round) >= 200nm
    \\rule psh pad_shape(p; circle: true, octagon: true)
    \\rule sepe space(m1, m2, euclidean) >= 200nm
    \\rule aw width(m2; allowed: [100nm, 200nm])
    \\rule ov overlap(m1, m2) >= 300nm
    \\rule tab space_table(m1; prl: [0um, 100nm], width: [0um, 200nm], space: [[100nm, 100nm], [100nm, 300nm]])
    \\rule fig measure(figures(m1), require: area >= 0.5um2)
    \\rule hole measure(holes(m1), require: area >= 0.01um2)
    \\rule pair measure(pairs(m1; within: 200nm), require: space >= 150nm)
    \\rule edge measure(edges(m1), require: length >= 50nm)
    \\rule cov measure(figures(m1, m2), require: covered <= 0.02um2)
    \\
;

/// Local kinds whose seeded layouts give no finding in the window on
/// any harness deck, in kind order: their relations hold vacuously (the
/// rule ran, found nothing in either layout). A known gap in the oracle,
/// named: a kind leaves this list when a layout finds something for it,
/// and the test fails until it does.
const vacuous = [_][]const u8{
    "eol_spacing",
    "corner_to_corner",
    "min_enclosed_area",
    "cheesing",
    "max_enclosure",
    "gate_corner",
    "redundant_via",
    "minimum_cut",
    "metal_width_via",
    "max_cut_spacing",
    "cut_class_spacing",
    "attached_wide_spacing",
    "polygon_validity",
    "protrusion_width",
    "convex_corner_spacing",
    "influence_spacing",
    "max_wire_spacing",
};

/// How densely a harness deck's layouts are drawn.
const Harness = struct { per_layer: u32, seeds: u32, shaped: bool, field: common.Field };

// ---- private ----

/// One rule's findings in the window, as `rule layer x,y measured limit
/// severity` lines, sorted: no shape ids, which far shapes renumber.
fn windowFindings(a: Allocator, strings: *const geom.StrTable, layers: *const @import("ingest").deck.LayerTable, v: *const report.Violations, rule: geom.StrId) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (v.rule.items, 0..) |id, row| {
        if (id != rule or v.at.items[row].x < window_x) continue;
        const layer = v.layer.items[row];
        const lname = if (layer == report.no_layer) "-" else strings.resolve(layers.name(layer));
        try out.append(a, try std.fmt.allocPrint(a, "{s} {s} {d},{d} {d} {d} {t}", .{ strings.resolve(id), lname, v.at.items[row].x, v.at.items[row].y, v.measured.items[row], v.limit.items[row], v.severity.items[row] }));
    }
    std.mem.sort([]const u8, out.items, {}, lessName);
    return out.items;
}

/// `r`'s rule record of `rule`.
fn recordOf(r: *const gpurify.Run, rule: geom.StrId) ?report.RuleRun {
    for (r.outputs.runs.items) |run| if (run.rule == rule) return run;
    return null;
}

/// The engine kind a rule row names (`min_width`, `measure`), or `custom`.
fn kindOf(loaded: *const gpurify.Loaded, rule: geom.StrId) []const u8 {
    for (loaded.deck.deck.rules.spec) |s| if (s.id == rule) return loaded.strings.resolve(s.kind);
    return "custom";
}

/// The flat DRC of `deck` over `base` and `polys`.
fn runBase(a: Allocator, dir: std.Io.Dir, deck: []const u8, base: []const common.Rect, polys: []const common.Poly) !gpurify.Run {
    try dir.writeFile(io, .{ .sub_path = "base.gds", .data = try common.gdsWith(a, base, polys) });
    return common.runDrc(a, dir, "base.gds", deck, .{ .drc_mode = .flat });
}

/// The rules of `deck` the reach relation fails for on `base` (and
/// `polys`) plus `far`, `ra` the run without `far` (`runBase`): their
/// window findings or their outcome differ.
fn reachBreaks(a: Allocator, dir: std.Io.Dir, deck: []const u8, ra: *const gpurify.Run, base: []const common.Rect, polys: []const common.Poly, far: []const common.Rect) ![]const []const u8 {
    try dir.writeFile(io, .{ .sub_path = "both.gds", .data = try common.gdsWith(a, try std.mem.concat(a, common.Rect, &.{ base, far }), polys) });
    const rb = try common.runDrc(a, dir, "both.gds", deck, .{ .drc_mode = .flat });
    var out: std.ArrayList([]const u8) = .empty;
    for (ra.outputs.runs.items) |run| {
        const name = ra.loaded.strings.resolve(run.rule);
        const other = rb.loaded.strings.get(name).?;
        const fa = try windowFindings(a, &ra.loaded.strings, &ra.loaded.deck.deck.layers, &ra.outputs.violations, run.rule);
        const fb = try windowFindings(a, &rb.loaded.strings, &rb.loaded.deck.deck.layers, &rb.outputs.violations, other);
        const same_outcome = std.meta.eql(run.outcome, recordOf(&rb, other).?.outcome);
        if (!same_outcome or !try sameLines(a, fa, fb)) try out.append(a, name);
    }
    return out.items;
}

/// The DRC and measure rules of `r` whose findings change with the net
/// column they are given (module doc).
fn netBreaks(a: Allocator, r: *const gpurify.Run) ![]const []const u8 {
    const loaded = &r.loaded;
    const rows = loaded.store.polyCount();
    try testing.expectEqual(rows, r.extracted.nets.netColumn().len);
    const zeros = try a.alloc(u32, rows);
    @memset(zeros, 0);
    const own = try a.alloc(u32, rows);
    for (own, 0..) |*n, k| n.* = @intCast(k);
    // `r` itself ran at the extracted column.
    const columns = [_]?[]const u32{ null, zeros, own };
    var found: [columns.len]report.Violations = @splat(.{});
    var runs: [columns.len]std.ArrayList(report.RuleRun) = @splat(.empty);
    defer for (&found, &runs) |*f, *ru| {
        f.deinit(gpa);
        ru.deinit(gpa);
    };
    for (columns, &found, &runs) |nets, *f, *ru| {
        try check.drc.runWith(gpa, .cpu, null, &loaded.deck.drc, &loaded.store, nets, .{}, f, ru);
        try check.deck.measure.run(gpa, .cpu, null, loaded.deck.measures.items, loaded.deck.deck.measures.exprs.slice(), &loaded.deck.drc, &loaded.store, nets, f, ru);
    }
    var out: std.ArrayList([]const u8) = .empty;
    for (runs[0].items, 0..) |run, k| {
        const want = try windowFindings(a, &loaded.strings, &loaded.deck.deck.layers, &r.outputs.violations, run.rule);
        const outcome = recordOf(r, run.rule).?.outcome;
        const breaks = for (&found, &runs) |*f, ru| {
            if (!std.meta.eql(outcome, ru.items[k].outcome)) break true;
            if (!try sameLines(a, want, try windowFindings(a, &loaded.strings, &loaded.deck.deck.layers, f, run.rule))) break true;
        } else false;
        if (breaks) try out.append(a, loaded.strings.resolve(run.rule));
    }
    return out.items;
}

/// Holds every local rule of `deck` to both relations on two seeded
/// layouts, adding each local rule's kind to `covered`, and to `found`
/// when some layout found something for it, and each rule that breaks one
/// to `broken`.
/// `deck` names a shipped deck or a file in `dir`; `source` is the
/// shipped deck's name or the file's text, for `randomRects`. `per_layer`
/// rectangles a layer, and with `shaped` as many L shapes a layer and
/// slanted ones on GDS layer 6, over `seeds` seeds.
fn holdLocal(a: Allocator, dir: std.Io.Dir, deck: []const u8, source: []const u8, h: Harness, covered: *std.StringArrayHashMapUnmanaged(void), found: *std.StringArrayHashMapUnmanaged(void), broken: *std.ArrayList([]const u8)) !void {
    for (0..h.seeds) |k| {
        const seed: u64 = 7 + k;
        const drawn = try common.randomRectsIn(a, source, seed, h.per_layer, 0, h.field);
        const base = if (h.shaped) try std.mem.concat(a, common.Rect, &.{ drawn, try targetRects(a, seed) }) else drawn;
        const polys = if (h.shaped) try randomPolys(a, base, seed) else &.{};
        const far = try common.randomRectsIn(a, source, seed + 1000, h.per_layer, far_x0, h.field);
        const r = try runBase(a, dir, deck, base, polys);
        const reach = try reachBreaks(a, dir, deck, &r, base, polys, far);
        const nets = try netBreaks(a, &r);
        for (r.outputs.runs.items) |run| {
            if (gpurify.early.classOf(&r.loaded, run.rule) != .local) continue;
            const name = r.loaded.strings.resolve(run.rule);
            const kind = kindOf(&r.loaded, run.rule);
            try covered.put(a, kind, {});
            if ((try windowFindings(a, &r.loaded.strings, &r.loaded.deck.deck.layers, &r.outputs.violations, run.rule)).len > 0) try found.put(a, kind, {});
            for ([_][]const []const u8{ reach, nets }, [_][]const u8{ "reach", "nets" }) |breaks, relation| {
                if (contains(breaks, name)) try broken.append(a, try std.fmt.allocPrint(a, "{s} {s} ({s}) breaks {s}, seed {d}", .{ deck, name, kind, relation, seed }));
            }
        }
    }
}

/// `extra_deck`'s targets, seeded, in its 4 um window: thin wires on
/// each metal (line ends for the end-of-line rules), cuts of the sizes its
/// cut rules name on v1, and m1 frames (holes).
fn targetRects(a: Allocator, seed: u64) ![]const common.Rect {
    var prng: std.Random.DefaultPrng = .init(seed *% 17 +% 3);
    const random = prng.random();
    var out: std.ArrayList(common.Rect) = .empty;
    for ([_]u16{ 1, 3, 5 }) |metal| for (0..12) |_| {
        const x = random.intRangeLessThan(i32, 0, 3_500);
        const y = random.intRangeLessThan(i32, 0, 3_500);
        const w = random.intRangeLessThan(i32, 50, 130);
        const l = random.intRangeLessThan(i32, 200, 800);
        try out.append(a, if (random.boolean()) .{ metal, 0, .{ x, y, x + w, y + l } } else .{ metal, 0, .{ x, y, x + l, y + w } });
    };
    for ([_][2]i32{ .{ 100, 100 }, .{ 100, 200 }, .{ 200, 100 }, .{ 200, 200 } }) |size| for (0..6) |_| {
        const x = random.intRangeLessThan(i32, 0, 3_800);
        const y = random.intRangeLessThan(i32, 0, 3_800);
        try out.append(a, .{ 2, 0, .{ x, y, x + size[0], y + size[1] } });
    };
    for (0..3) |_| {
        const x = random.intRangeLessThan(i32, 0, 3_000);
        const y = random.intRangeLessThan(i32, 0, 3_000);
        const side = random.intRangeLessThan(i32, 400, 900);
        const bar = random.intRangeLessThan(i32, 60, 150);
        try out.appendSlice(a, &.{ .{ 1, 0, .{ x, y, x + side, y + bar } }, .{ 1, 0, .{ x, y + side - bar, x + side, y + side } }, .{ 1, 0, .{ x, y, x + bar, y + side } }, .{ 1, 0, .{ x + side - bar, y, x + side, y + side } } });
    }
    return out.items;
}

/// For every rectangle of `rects`, an L shape on its layer inside its box
/// (a notch out of its top right corner), and on GDS layer 6 a trapezoid
/// with a 45-degree side and a triangle with an acute corner, seeded.
fn randomPolys(a: Allocator, rects: []const common.Rect, seed: u64) ![]const common.Poly {
    var prng: std.Random.DefaultPrng = .init(seed *% 31 +% 1);
    const random = prng.random();
    var out: std.ArrayList(common.Poly) = .empty;
    for (rects) |r| {
        const b = r[2];
        const w = b[2] - b[0];
        const h = b[3] - b[1];
        if (w < 40 or h < 40) continue;
        const nx = b[0] + random.intRangeLessThan(i32, 10, w - 10);
        const ny = b[1] + random.intRangeLessThan(i32, 10, h - 10);
        try out.append(a, .{ r[0], r[1], try a.dupe([2]i32, &.{ .{ b[0], b[1] }, .{ b[2], b[1] }, .{ b[2], ny }, .{ nx, ny }, .{ nx, b[3] }, .{ b[0], b[3] } }) });
        const d = @min(w, h) - 10;
        try out.append(a, .{ 6, 0, try a.dupe([2]i32, &.{ .{ b[0], b[1] }, .{ b[0] + w + d, b[1] }, .{ b[0] + w, b[1] + d }, .{ b[0], b[1] + d } }) });
        try out.append(a, .{ 6, 0, try a.dupe([2]i32, &.{ .{ b[0], b[3] + 100 }, .{ b[2] + 500, b[3] + 100 }, .{ b[2], b[3] + 100 + @divTrunc(h, 3) } }) });
    }
    return out.items;
}

fn sameLines(a: Allocator, x: []const []const u8, y: []const []const u8) !bool {
    return std.mem.eql(u8, try std.mem.join(a, "\n", x), try std.mem.join(a, "\n", y));
}

fn lessName(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

fn contains(list: []const []const u8, name: []const u8) bool {
    for (list) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

// ---- tests ----

test "every rule classed local keeps its findings under far shapes and under any nets" {
    // Oracle: the two relations (module doc), on three seeded layouts of
    // each shipped deck and two of `extra_deck` (four slow); every local DRC kind and every
    // local measure source must be held, and the kinds no layout found
    // anything for are exactly `vacuous`, compared by name.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var covered: std.StringArrayHashMapUnmanaged(void) = .empty;
    var found: std.StringArrayHashMapUnmanaged(void) = .empty;
    try tmp.dir.writeFile(io, .{ .sub_path = "extra.deck", .data = extra_deck });
    var broken: std.ArrayList([]const u8) = .empty;
    for (gpurify.pdks.all) |deck| try holdLocal(a, tmp.dir, deck.name, deck.name, .{ .per_layer = 10, .seeds = 3, .shaped = false, .field = .{ .span = 5_000, .side = 1_000 } }, &covered, &found, &broken);
    try holdLocal(a, tmp.dir, "extra.deck", extra_deck, .{ .per_layer = 20, .seeds = if (paths.slow_tests) 4 else 2, .shaped = true, .field = .{ .span = 4_000, .side = 600 } }, &covered, &found, &broken);
    for (broken.items) |b| std.debug.print("{s}\n", .{b});
    try testing.expectEqual(0, broken.items.len);
    var missing: std.ArrayList([]const u8) = .empty;
    var empty: std.ArrayList([]const u8) = .empty;
    for (std.enums.values(check.drc.Kind)) |k| if (classes.drcClass(k) == .local) {
        if (!covered.contains(k.name())) try missing.append(a, k.name());
        if (covered.contains(k.name()) and !found.contains(k.name())) try empty.append(a, k.name());
    };
    if (!covered.contains("measure")) try missing.append(a, "measure");
    if (missing.items.len > 0) std.debug.print("local kinds no harness deck writes: {s}\n", .{try std.mem.join(a, " ", missing.items)});
    try testing.expectEqual(0, missing.items.len);
    try testing.expectEqualStrings(try std.mem.join(a, " ", &vacuous), try std.mem.join(a, " ", empty.items));
}

test "a window density breaks the reach relation and a net spacing the nets one" {
    // Oracle: by hand. The density windows are placed from the die's
    // lower-left corner, which the far rectangle moves by an amount no
    // window step divides, so the window's findings move; the two m1
    // shapes 50 nm apart are one net through the m2 bridge, so a
    // different-net spacing finds them only when each shape is its own net.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try tmp.dir.writeFile(io, .{ .sub_path = "demo.deck", .data =
        \\grid 1nm
        \\layer m1 = gds(1, 0)
        \\layer v1 = gds(2, 0)
        \\layer m2 = gds(3, 0)
        \\connect conductors [m1, m2]
        \\connect via v1 [m2, m1]
        \\rule m1.w width(m1) >= 100nm
        \\rule m1.den density(m1; window: 4um, step: 2um) >= 30%
        \\rule m1.ns space(m1; nets: different) >= 100nm
        \\
    });
    const base = [_]common.Rect{
        .{ 1, 0, .{ 0, 0, 1000, 1000 } },
        .{ 1, 0, .{ 1050, 0, 2050, 1000 } },
        .{ 1, 0, .{ 0, 5000, 9000, 9000 } },
        .{ 2, 0, .{ 100, 100, 300, 300 } },
        .{ 2, 0, .{ 1150, 100, 1350, 300 } },
        .{ 3, 0, .{ 0, 0, 2050, 1000 } },
    };
    const far = [_]common.Rect{.{ 1, 0, .{ far_x0, 0, far_x0 + 500, 500 } }};
    const r = try runBase(a, tmp.dir, "demo.deck", &base, &.{});
    const reach = try reachBreaks(a, tmp.dir, "demo.deck", &r, &base, &.{}, &far);
    try testing.expect(contains(reach, "m1.den"));
    try testing.expect(!contains(reach, "m1.w"));
    const nets = try netBreaks(a, &r);
    try testing.expect(contains(nets, "m1.ns"));
    try testing.expect(!contains(nets, "m1.w"));
    try testing.expectEqual(classes.Class.global, gpurify.early.classOf(&r.loaded, r.loaded.strings.get("m1.den").?));
    try testing.expectEqual(classes.Class.connectivity, gpurify.early.classOf(&r.loaded, r.loaded.strings.get("m1.ns").?));
}

test "every kind hier_drc runs per cell is classed local, and its flat kinds by what they read" {
    // Oracle: hier_drc's route table, held by the hierarchical-against-flat
    // differential: a kind it runs per cell reads its figure or its reach
    // alone; one it runs flat for the nets reads the nets; one it runs
    // flat for the whole die reads the whole layout. An unproven flat kind
    // may be either local or global.
    const route = gpurify.hier_drc.kinds;
    for (std.enums.values(check.drc.Kind)) |k| {
        const want: ?classes.Class = switch (route.route(k)) {
            .figure, .reach => .local,
            .flat_nets => .connectivity,
            .flat_global => .global,
            .flat_unproven => null,
        };
        const got = classes.drcClass(k);
        if (want) |w| testing.expectEqual(w, got) catch |err| {
            std.debug.print("{s}\n", .{k.name()});
            return err;
        } else try testing.expect(got != .connectivity);
    }
}

test "every kind TILE tiles is classed local, and each untiled one by why it is untiled" {
    // Oracle: TILE's tiling table (src/gpurify/tile/reach.zig), held by
    // the tiled-against-flat differential: a tiled kind's verdict sums
    // over clusters farther apart than its reach, which is locality; an
    // untiled kind reads nets or the whole die. An unproven kind may be
    // local or global, never connectivity. A disagreement is an exception
    // named here with its reason; there is none.
    const exceptions = [_]struct { []const u8, []const u8 }{};
    var a_state: std.heap.ArenaAllocator = .init(gpa);
    defer a_state.deinit();
    const a = a_state.allocator();
    var off: std.ArrayList([]const u8) = .empty;
    for (std.enums.values(check.drc.Kind)) |k| {
        const got = classes.drcClass(k);
        const agrees = switch (gpurify.tile.reach.tiling(k)) {
            .tiled => got == .local,
            .nets => got == .connectivity,
            .global => got == .global,
            .unproven => got != .connectivity,
        };
        if (!agrees) try off.append(a, k.name());
    }
    var named: std.ArrayList([]const u8) = .empty;
    for (exceptions) |e| try named.append(a, e[0]);
    try testing.expectEqualStrings(try std.mem.join(a, "\n", named.items), try std.mem.join(a, "\n", off.items));
}
