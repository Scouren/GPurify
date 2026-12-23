//! Built-in DRC kinds re-expressed as `measure` rules (D55): for each kind
//! the language claims, the rule written in the language gives the same
//! JSON report bytes as the compiled kind, on every DRC fixture. Every
//! other DRC kind is named with the primitive the language lacks for it.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const gpurify = @import("gpurify");
const check = @import("check");
const geom = @import("geom");
const ingest = @import("ingest");
const testgen = @import("testgen");
const gpa = testing.allocator;
const io = testing.io;

const params_deck = @embedFile("../fixtures/params.deck");

/// params.deck up to its first rule: the layers and derived layers.
const layers = params_deck[0 .. std.mem.indexOf(u8, params_deck, "\nrule ").? + 1];

/// A built-in rule and the same rule in the language, under one id.
const Pair = struct { kind: []const u8, builtin: []const u8, language: []const u8 };

/// The kinds the language expresses, each over params.deck's met1 limits.
const expressed = [_]Pair{
    .{ .kind = "min_area", .builtin = "rule r area(met1) >= 40000nm2", .language = "rule r measure(figures(met1), require: area >= 40000nm2)" },
    .{ .kind = "min_enclosed_area", .builtin = "rule r hole_area(met1) >= 40000nm2", .language = "rule r measure(holes(met1), require: area >= 40000nm2)" },
    .{ .kind = "cheesing", .builtin = "rule r cheesing(met1) <= 2250000nm2", .language = "rule r measure(figures(met1, manhattan), require: (if holes == 0 then area else 0nm2) <= 2250000nm2)" },
    .{ .kind = "aspect_ratio", .builtin = "rule r aspect_ratio(met1) <= 3", .language = "rule r measure(figures(met1, manhattan), require: max(width, height) / min(width, height) <= 3)" },
    .{ .kind = "min_spacing", .builtin = "rule r space(met1) >= 100nm", .language = "rule r measure(pairs(met1; within: 100nm), require: space >= 100nm)" },
    .{ .kind = "min_spacing_diff", .builtin = "rule r space(met1, met2) >= 100nm", .language = "rule r measure(pairs(met1, met2; within: 100nm), require: space >= 100nm)" },
    .{ .kind = "prl_spacing", .builtin = "rule r prl_space(met1; prl: 500nm) >= 200nm", .language = "rule r measure(pairs(met1, manhattan; within: 200nm), where: run >= 500nm, require: space >= 200nm)" },
    .{ .kind = "min_edge_length", .builtin = "rule r edge_length(met1) >= 100nm\nrule s edge_length(poly) >= 300nm", .language = "rule r measure(edges(met1), require: length >= 100nm)\nrule s measure(edges(poly), require: length >= 300nm)" },
    .{ .kind = "density", .builtin = "rule r density(met1; window: 2000nm, step: 2000nm) >= 0.3\nrule s density(met1; window: 2000nm, step: 1000nm) <= 0.8", .language = "rule r measure(windows(met1; window: 2000nm, step: 2000nm), require: density >= 0.3)\nrule s measure(windows(met1; window: 2000nm, step: 1000nm), require: density <= 0.8)" },
    .{ .kind = "total_area", .builtin = "rule r total_area(met1) <= 1000000nm2", .language = "rule r measure(layer(met1, manhattan), require: area <= 1000000nm2)" },
    .{ .kind = "region_density", .builtin = "rule r region_density(met1, met2) <= 25%\nrule s region_density(met1, met2) >= 90%", .language = "rule r measure(figures(met2, met1, manhattan), require: covered / area <= 25%)\nrule s measure(figures(met2, met1, manhattan), require: covered / area >= 90%)" },
};

/// Every other DRC kind and what the language would need to state it.
const not_expressed = [_]struct { []const u8, []const u8 }{
    .{ "min_width", "a widths source; min_width and notch also count drawn polygons where a figure source counts merged figures" },
    .{ "notch", "a widths source over one figure's own facing edges" },
    .{ "max_width", "a widths source" },
    .{ "cut_size", "a widths source over cuts" },
    .{ "protrusion_width", "a widths source over protrusions" },
    .{ "allowed_width", "a widths source and a value-in-list test" },
    .{ "width_table", "a maximal-rectangles source and a value-in-list test" },
    .{ "cut_class", "a widths source over cuts and a value-in-list test" },
    .{ "metal_width_via", "a widths source joined to the cuts under it" },
    .{ "min_step", "edges has no column for a run's neighbouring runs" },
    .{ "min_step_adjacent", "edges has no column for a run's neighbouring runs" },
    .{ "span_length", "a source of facing edge pairs (spans across a figure)" },
    .{ "exact_pitch", "a source of facing edge pairs (spans across a figure)" },
    .{ "convex_corner_spacing", "a corners source" },
    .{ "corner_spacing", "a corners source and a width table lookup" },
    .{ "max_wire_spacing", "a nearest-other-figure search with no upper bound" },
    .{ "on_track", "a wire decomposition along a direction and a track lattice" },
    .{ "projection_spacing", "a projection-gap column of pairs" },
    .{ "eol_spacing", "an end-of-line classification of a pair's edges" },
    .{ "corner_to_corner", "a corner classification of a pair's nearest points" },
    .{ "wide_dependent_spacing", "a wide-part width column of pairs" },
    .{ "attached_wide_spacing", "a wide-part width column of pairs" },
    .{ "spacing_table", "a table lookup over width and run" },
    .{ "two_width_spacing_table", "a table lookup over two widths" },
    .{ "tip_spacing_table", "an end-of-line classification and a table lookup" },
    .{ "forbidden_spacing", "a facing-gap column of pairs and a value-in-range test" },
    .{ "eol_within_spacing", "an end-of-line classification of a pair's edges" },
    .{ "eol_keep_out", "an end-of-line keep-out region source" },
    .{ "eol_extension_spacing", "an end-of-line classification and a table lookup" },
    .{ "influence_spacing", "a wide-part region and a table lookup" },
    .{ "stack_spacing", "net columns of pairs" },
    .{ "net_spacing", "net columns of pairs" },
    .{ "global_density", "layer counts its figures as examined where global_density counts one, and cannot clip to a boundary layer" },
    .{ "density_balance", "windows over two layers; a window neither covers is examined but not judged" },
    .{ "cover_density", "windows over two layers and a limit looked up in a band table" },
    .{ "count", "layer counts its figures as examined where count counts at least one" },
    .{ "critical_area", "a critical-area source" },
    .{ "mean_critical_area", "a critical-area source" },
    .{ "defect_area", "a critical-area source over nets and defect sizes" },
    .{ "dfm_score", "a sum over rows and per-check scoring" },
    .{ "min_enclosure", "a two-layer containment source (enclosure per side)" },
    .{ "noncoincident_enclosure", "a two-layer containment source" },
    .{ "full_width", "a two-layer containment source" },
    .{ "asymmetric_enclosure", "a two-layer containment source (enclosure per side)" },
    .{ "max_enclosure", "a two-layer containment source" },
    .{ "adjacent_enclosure", "a two-layer containment source" },
    .{ "min_extension", "a two-layer extension source" },
    .{ "gate_corner", "a two-layer corner source" },
    .{ "overlap", "a two-layer overlap source" },
    .{ "max_distance_to_tap", "a nearest-of-another-layer distance column" },
    .{ "edge_enclosure", "an edge-layer source" },
    .{ "edge_enclosure_euclidean", "an edge-layer source" },
    .{ "enclosure_euclidean", "a two-layer containment source" },
    .{ "edge_min_length", "an edge-layer source" },
    .{ "edge_spacing", "an edge-layer source" },
    .{ "edge_width", "an edge-layer source" },
    .{ "edge_facing_space", "an edge-layer source" },
    .{ "off_grid", "a vertices source" },
    .{ "angle", "edges has no angle column, and angle reads drawn polygons, not merged figures" },
    .{ "min_interior_angle", "a corners source with each corner's angle" },
    .{ "polygon_validity", "a drawn-polygon validity source" },
    .{ "origin", "a cell-origin source" },
    .{ "redundant_via", "a cuts-per-connection source" },
    .{ "via_redundancy", "a cuts-per-connection source" },
    .{ "minimum_cut", "a cuts-per-connection source" },
    .{ "via_stack", "a stacked-cut source" },
    .{ "max_cut_spacing", "a cut-array source" },
    .{ "via_array_spacing", "a cut-array source" },
    .{ "cut_spacing", "a cut-centre distance column" },
    .{ "cut_class_spacing", "a cut-class column of pairs" },
    .{ "cut_orthogonal_spacing", "a source of cuts across the run between two close cuts" },
    .{ "cut_area_change", "a cut-area source across layers" },
    .{ "keep_out_zone", "a keep-out region source" },
    .{ "multi_patterning", "a graph colouring over the pair graph" },
    .{ "anchored_patterning", "a graph colouring over the pair graph" },
    .{ "sadp", "a graph colouring over the pair graph" },
    .{ "sadp_line_end", "a graph colouring and an end-of-line classification" },
    .{ "cut_mask", "a merged-rectangle source with each pair's relation along the lines" },
    .{ "lele_conflict", "a graph two-colouring over the pair graph" },
    .{ "forbidden", "a presence source" },
    .{ "must_contain", "a two-layer containment source" },
    .{ "must_be_inside", "a two-layer containment source" },
    .{ "pattern_match", "a pattern source" },
    .{ "diag_width", "a widths source over diagonal edges at any angle" },
    .{ "diag_spacing", "a spacings source over diagonal edges at any angle" },
    .{ "diag_min_edge_length", "an edge source filtered to diagonal directions" },
    .{ "edge_enclosure_round", "an edge-layer source with a Euclidean distance to any outer edge" },
    .{ "separation_euclidean", "a two-layer pair source over facing edges" },
    .{ "pad_shape", "a figure source with each figure's vertex count and edge directions" },
    .{ "slot_pattern", "nothing: every row is refused at load" },
};

// ---- private ----

/// A deck built from `text`, for `NamedDeck`.
fn Deck(comptime text: []const u8) type {
    return struct {
        fn build(g: Allocator, arena: Allocator, grid: geom.Grid, strings: *geom.StrTable, diag: *check.deck.compile.Diag) check.deck.compile.Error!check.deck.CompiledDeck {
            return check.deck.compile.compile(g, arena, text, grid, strings, diag);
        }
    };
}

/// The DRC fixtures, by name.
fn fixtureNames(a: Allocator, root: std.Io.Dir) ![]const []const u8 {
    var dir = try root.openDir(io, "tests/fixtures/drc", .{ .iterate = true });
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |e| if (std.mem.endsWith(u8, e.name, ".gds")) try names.append(a, try a.dupe(u8, e.name));
    std.mem.sortUnstable([]const u8, names.items, {}, lessText);
    return names.items;
}

fn lessText(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

/// The JSON report of a DRC-only run of `layout` under the named deck.
fn reportOf(a: Allocator, root: std.Io.Dir, decks: []const gpurify.NamedDeck, deck: []const u8, layout: []const u8) ![]const u8 {
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, a, io, root, .{ .layout = layout, .deck = deck }, .{ .checks = .{ .drc = true } }, decks, &diag);
    const header: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = "deck", .layout_path = layout };
    var out: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &r.outputs.violations, &r.outputs.waived, r.outputs.runs.items, r.outputs.run_domain.items, r.outputs.refusals.items, r.summary);
    return out.written();
}

test "each claimed kind in the language reports the same bytes as the kind" {
    // Oracle: a differential against the compiled kinds (src/check/drc),
    // whose own suites and the Rust goldens are their oracle: the two decks
    // differ only in the one rule's line, so equal JSON reports (findings,
    // points, shapes, measured and limit, examined counts) on every DRC
    // fixture mean the language rule is the kind.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var names_arena: std.heap.ArenaAllocator = .init(gpa);
    defer names_arena.deinit();
    const names = try fixtureNames(names_arena.allocator(), root);
    try testing.expect(names.len >= 90);
    inline for (expressed) |pair| {
        var findings: usize = 0;
        const decks = [_]gpurify.NamedDeck{
            .{ .name = "builtin", .build = Deck(layers ++ pair.builtin ++ "\n").build },
            .{ .name = "language", .build = Deck(layers ++ pair.language ++ "\n").build },
        };
        for (names) |name| {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const a = arena.allocator();
            const layout = try std.fmt.allocPrint(a, "tests/fixtures/drc/{s}", .{name});
            const want = try reportOf(a, root, &decks, "builtin", layout);
            const got = try reportOf(a, root, &decks, "language", layout);
            if (!std.mem.eql(u8, want, got)) {
                std.debug.print("{s} on {s}:\n--- built-in\n{s}\n--- language\n{s}\n", .{ pair.kind, name, want, got });
                return error.TestUnexpectedResult;
            }
            findings += std.mem.count(u8, want, "\"measured\"");
        }
        // The fixtures exercise each claimed kind: it reports findings.
        if (findings == 0) std.debug.print("{s}: no fixture reports a finding\n", .{pair.kind});
        try testing.expect(findings > 0);
    }
}

test "every DRC kind is either expressed or names the primitive it lacks" {
    // Oracle: the kind table (src/check/drc/kinds.zig), compared by name:
    // the two lists together are every kind once, so a new kind fails here
    // until it is classified.
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    for (expressed) |p| try names.append(gpa, p.kind);
    for (not_expressed) |p| {
        try testing.expect(p[1].len > 0);
        try names.append(gpa, p[0]);
    }
    std.mem.sortUnstable([]const u8, names.items, {}, lessText);
    var all: std.ArrayList([]const u8) = .empty;
    defer all.deinit(gpa);
    for (std.enums.values(check.drc.kinds.Kind)) |k| try all.append(gpa, k.name());
    std.mem.sortUnstable([]const u8, all.items, {}, lessText);
    try testing.expectEqual(all.items.len, names.items.len);
    for (all.items, names.items) |x, y| try testing.expectEqualStrings(x, y);
}

test "the holes column counts the holes .with_holes selects by" {
    // Oracle: a differential between two readings of one merged figure's
    // rings: on every DRC fixture `holes == n` fails as many figures as
    // `.with_holes` keeps on the bound's other side, for n = 0 and 1. The
    // fixtures hold rings, or nothing is compared.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var names_arena: std.heap.ArenaAllocator = .init(gpa);
    defer names_arena.deinit();
    const decks = [_]gpurify.NamedDeck{
        .{ .name = "class", .build = Deck(layers ++ "rule r forbidden(met1.with_holes(>= 1))\nrule s forbidden(met1.with_holes(> 1))\n").build },
        .{ .name = "column", .build = Deck(layers ++ "rule r measure(figures(met1), require: holes == 0)\nrule s measure(figures(met1), require: holes <= 1)\n").build },
    };
    var rings: usize = 0;
    for (try fixtureNames(names_arena.allocator(), root)) |name| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const layout = try std.fmt.allocPrint(a, "tests/fixtures/drc/{s}", .{name});
        const kept = try reportOf(a, root, &decks, "class", layout);
        const failed = try reportOf(a, root, &decks, "column", layout);
        const n = std.mem.count(u8, kept, "\"measured\"");
        if (n != std.mem.count(u8, failed, "\"measured\"")) std.debug.print("{s}:\n--- class\n{s}\n--- column\n{s}\n", .{ name, kept, failed });
        try testing.expectEqual(n, std.mem.count(u8, failed, "\"measured\""));
        rings += n;
    }
    try testing.expect(rings > 0);
}

test "a measure rule's properties reach the JSON report as the test recomputes them" {
    // Oracle: hand-placed, isolated met1 rectangles under 1 um2: each is
    // one finding, and its properties recomputed here from the rectangle
    // the finding's point lies in: its sides in nm, their ratio (printed
    // to six places, so held to 5e-7) and its hole count plus one. The
    // report is read back with std.json, not with the writer's code.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "grid 1nm\nlayer met1 = gds(7, 0)\nrule p measure(figures(met1), require: area >= 1um2, property: w = width, h = height, ratio = width / height, n = holes + 1)\n";
    const rects = [_][4]i64{ .{ 0, 0, 300, 100 }, .{ 1000, 0, 1200, 700 }, .{ 2000, 0, 2050, 50 } };
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: ingest.deck.Diag = .{};
    const parsed = try ingest.deck.parseDeck(a, gpa, text, try .init(1000), &strings, &diag);
    var builder: geom.GeometryStoreBuilder = .{};
    for (rects) |r| _ = try builder.push(a, parsed.layers.id(&strings, "met1").?, &.{ r[0], r[2], r[2], r[0] }, &.{ r[1], r[1], r[3], r[3] });
    var store: geom.GeometryStore = .empty;
    var order: std.ArrayList(u32) = .empty;
    try builder.finish(a, @intCast(parsed.layers.len()), &store, &order);
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeStore(a, &store, &parsed.layers, "top", &bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "in.gds", .data = bytes.items });
    const decks = [_]gpurify.NamedDeck{.{ .name = "p", .build = Deck(text).build }};
    const json = try reportOf(a, tmp.dir, &decks, "p", "in.gds");
    const root = try std.json.parseFromSliceLeaky(std.json.Value, a, json, .{});
    const found = root.object.get("violations").?.array.items;
    try testing.expectEqual(rects.len, found.len);
    for (found) |f| {
        const x = f.object.get("at").?.object.get("x").?.float;
        const r = for (rects) |r| {
            if (x > @as(f64, @floatFromInt(r[0])) and x < @as(f64, @floatFromInt(r[2]))) break r;
        } else return error.TestUnexpectedResult;
        const props = (f.object.get("properties") orelse return error.TestUnexpectedResult).object;
        const w: f64 = @floatFromInt(r[2] - r[0]);
        const h: f64 = @floatFromInt(r[3] - r[1]);
        try testing.expectEqualStrings("length", props.get("w").?.object.get("kind").?.string);
        try testing.expectEqual(w, props.get("w").?.object.get("value").?.float);
        try testing.expectEqual(h, props.get("h").?.object.get("value").?.float);
        try testing.expectApproxEqAbs(w / h, props.get("ratio").?.object.get("value").?.float, 5e-7);
        try testing.expectEqual(@as(i64, 1), props.get("n").?.object.get("value").?.integer);
        try testing.expectEqualSlices(u8, "w", props.keys()[0]);
    }
}
