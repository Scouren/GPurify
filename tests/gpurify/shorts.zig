//! Short and open isolation through the real reader and run spine
//! (catalog LVS-005, DRC-086; gap report L02, L03): a DRC run's routes and
//! cut, drawn in the results database, the same bytes on one thread and
//! on four; the text and json saying which route and step each route row
//! is; temporary labels seeding the analysis alone, and refused when
//! malformed or on no shape; a selection the run cannot honour refused;
//! and an open isolated by LVS with a reference.
//!
//! Contents: tests only.

const std = @import("std");
const geom = @import("geom");
const check = @import("check");
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const testing = std.testing;
const report = check.report;
const gpa = testing.allocator;
const io = testing.io;
const Allocator = std.mem.Allocator;
const Layout = harness.Layout;
const rdb = gpurify.@"export".rdb;

const deck =
    \\grid 1nm
    \\layer met1 = gds(68, 20)
    \\layer via1 = gds(68, 44)
    \\layer met2 = gds(69, 20)
    \\layer lbl = gds(68, 5)
    \\connect conductors [met1, met2]
    \\connect touch_within_layer
    \\connect via via1 [met1, met2]
    \\connect label lbl names met1
    \\rule m1.w width(met1) >= 10nm
    \\
;

const Files = struct { reference: ?[]const u8 = null, labels: ?[]const u8 = null };

// ---- private ----

/// Two pads joined over the top by a met1 strap and along the bottom by a
/// stub, a via, a met2 strap and a via (tests/check/lvs/shorts.zig's
/// drawing); `vss` labels the right pad too.
fn twoRoutes(arena: Allocator, vss: bool) !Layout {
    var l: Layout = .{};
    try l.rect(arena, "met1", 0, 0, 100, 300);
    try l.rect(arena, "met1", 500, 0, 600, 300);
    try l.rect(arena, "met1", 90, 200, 510, 300);
    try l.rect(arena, "met1", 90, 0, 200, 80);
    try l.rect(arena, "via1", 150, 20, 190, 60);
    try l.rect(arena, "met2", 140, 10, 590, 70);
    try l.rect(arena, "via1", 540, 20, 580, 60);
    try l.label(arena, "lbl", 50, 150, "VDD");
    if (vss) try l.label(arena, "lbl", 550, 150, "VSS");
    return l;
}

fn runOn(arena: Allocator, drawn: Layout, files: Files, options: gpurify.RunOptions, threads: u16) !gpurify.Run {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = try harness.written(arena, deck, &drawn) });
    var inputs: gpurify.Inputs = .{ .layout = "t.gds", .deck = "t.deck" };
    if (files.reference) |text| {
        try tmp.dir.writeFile(io, .{ .sub_path = "r.spice", .data = text });
        inputs.reference = &.{"r.spice"};
    }
    if (files.labels) |text| {
        try tmp.dir.writeFile(io, .{ .sub_path = "l.txt", .data = text });
        inputs.short_labels = "l.txt";
    }
    var with = options;
    with.device = .{ .backend = .cpu, .min_work = .never, .threads = threads };
    var diag: gpurify.RunDiagnostic = .{};
    return gpurify.run(gpa, arena, io, tmp.dir, inputs, with, &.{}, &diag);
}

/// The run's rows of `id`.
fn rowsOf(arena: Allocator, r: *const gpurify.Run, id: []const u8) ![]const u32 {
    var out: std.ArrayList(u32) = .empty;
    const v = &r.outputs.violations;
    const rule = r.loaded.strings.get(id) orelse return out.items;
    for (v.rule.items, 0..) |x, row| if (x == rule) try out.append(arena, @intCast(row));
    return out.items;
}

fn outcomeOf(r: *const gpurify.Run, id: []const u8) ?report.Outcome {
    const rule = r.loaded.strings.get(id).?;
    for (r.outputs.runs.items) |run| if (run.rule == rule) return run.outcome;
    return null;
}

fn lyrdbOf(arena: Allocator, r: *const gpurify.Run) ![]const u8 {
    const rep: rdb.Report = .{ .top = "TOP", .grid = r.loaded.grid, .strings = &r.loaded.strings, .rules = &r.loaded.deck.deck.rules, .layers = &r.loaded.deck.deck.layers, .runs = r.outputs.runs.items, .violations = &r.outputs.violations };
    var w: std.Io.Writer.Allocating = .init(arena);
    try rdb.writeLyrdb(arena, &w.writer, &rep, null);
    return w.written();
}

test "a drc run isolates the routes and draws the cut and the steps in the results database" {
    // Oracle: construct-from-answer (the drawing's two routes, the top
    // strap and the via nearest VDD as the cut), and determinism: one
    // thread and four write the same database bytes.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const drawn = try twoRoutes(arena, true);
    const r = try runOn(arena, drawn, .{}, .{ .checks = .{ .drc = true }, .markers = true }, 1);
    const v = &r.outputs.violations;
    const routes = try rowsOf(arena, &r, "lvs.short_routes");
    try testing.expectEqual(@as(usize, 1), routes.len);
    try testing.expect(v.get(routes[0]).measured.eql(.count(2)));
    const cut = try rowsOf(arena, &r, "lvs.short_cut");
    try testing.expectEqual(@as(usize, 2), cut.len);
    var boxes: [2]geom.Bbox = undefined;
    for (cut, &boxes) |row, *b| {
        const m = v.markerOf(row).?;
        try testing.expectEqual(report.MarkerShape.polygon, m.shape);
        var box: geom.Bbox = .empty;
        for (m.points) |p| box = box.include(p.x, p.y);
        b.* = box;
    }
    const strap: geom.Bbox = .{ .xlo = 90, .ylo = 200, .xhi = 510, .yhi = 300 };
    const via: geom.Bbox = .{ .xlo = 150, .ylo = 20, .xhi = 190, .yhi = 60 };
    try testing.expect((std.meta.eql(boxes[0], strap) and std.meta.eql(boxes[1], via)) or (std.meta.eql(boxes[0], via) and std.meta.eql(boxes[1], strap)));
    const steps = try rowsOf(arena, &r, "lvs.short_route");
    try testing.expectEqual(@as(usize, 7), steps.len);
    for (steps) |row| try testing.expectEqual(report.MarkerShape.edge, v.markerOf(row).?.shape);
    const written = try lyrdbOf(arena, &r);
    try testing.expect(std.mem.indexOf(u8, written, "lvs.short_cut") != null);
    const four = try runOn(arena, drawn, .{}, .{ .checks = .{ .drc = true }, .markers = true }, 4);
    try testing.expectEqualStrings(written, try lyrdbOf(arena, &four));
}

test "the text report lists each route step by step and each cut shape in place, and the json says so" {
    // Oracle: construct-from-answer (the drawing's two routes, 2 steps over
    // the top and 5 along the bottom; a cut of 2), as the reference page
    // words a place: the route rows are consecutive, route 1's steps then
    // route 2's, each in order; the json carries the same numbers.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const r = try runOn(arena, try twoRoutes(arena, true), .{}, .{ .checks = .{ .drc = true } }, 1);
    var text: std.Io.Writer.Allocating = .init(arena);
    try gpurify.@"export".text.writeViolations(&text.writer, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &r.outputs.violations, &r.outputs.waived);
    var places: std.ArrayList([]const u8) = .empty;
    var cuts: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, text.written(), '\n');
    while (lines.next()) |line| {
        const at = std.mem.indexOf(u8, line, " nm) ") orelse continue;
        const rest = line[at + 5 ..];
        const end = std.mem.indexOf(u8, rest, " on ").?;
        if (std.mem.startsWith(u8, line, "  lvs.short_route ")) try places.append(arena, rest[0..end]);
        if (std.mem.startsWith(u8, line, "  lvs.short_cut ")) try cuts.append(arena, rest[0..end]);
    }
    // Which route the flow numbers first is its choice: the 2-step one or
    // the 5-step one; the listing is route 1's steps in order, then route 2's.
    try testing.expectEqual(@as(usize, 7), places.items.len);
    const first: u32 = if (std.mem.endsWith(u8, places.items[0], "of 2")) 2 else 5;
    for (places.items, 0..) |got, i| {
        const route: u32 = if (i < first) 1 else 2;
        const steps: u32 = if (route == 1) first else 7 - first;
        const step = if (route == 1) i + 1 else i + 1 - first;
        try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "route {d} of 2, step {d} of {d}", .{ route, step, steps }), got);
    }
    try testing.expectEqual(@as(usize, 2), cuts.items.len);
    try testing.expectEqualStrings("shape 1 of a 2-shape cut", cuts.items[0]);
    try testing.expectEqualStrings("shape 2 of a 2-shape cut", cuts.items[1]);
    var json: std.Io.Writer.Allocating = .init(arena);
    const header: gpurify.@"export".Header = .{ .tool_version = "t", .deck_path = "t.deck", .layout_path = "t.gds" };
    const o = &r.outputs;
    try gpurify.@"export".json.writeReport(&json.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, r.summary);
    const step = try std.fmt.allocPrint(arena, "\"place\":{{\"route\":{d},\"routes\":2,\"step\":5,\"steps\":5}}", .{@as(u32, if (first == 2) 2 else 1)});
    try testing.expect(std.mem.indexOf(u8, json.written(), step) != null);
    try testing.expect(std.mem.indexOf(u8, json.written(), "\"place\":{\"cut_shape\":2,\"cut_size\":2}") != null);
}

test "the text and json reports say why pairs of names were not searched" {
    // Oracle: construct-from-answer. Seven names on one net are 21 pairs,
    // 16 of them searched.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var drawn = try twoRoutes(arena, true);
    for ([_][]const u8{ "A", "B", "C", "D", "E" }, 0..) |name, i| try drawn.label(arena, "lbl", 10 + 10 * @as(i64, @intCast(i)), 50, name);
    const r = try runOn(arena, drawn, .{}, .{ .checks = .{ .drc = true } }, 1);
    const o = &r.outputs;
    var text: std.Io.Writer.Allocating = .init(arena);
    try gpurify.@"export".text.writeViolations(&text.writer, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &o.violations, &o.waived);
    try testing.expect(std.mem.indexOf(u8, text.written(), " nm) 5 of 21 pairs of names not searched, past the pairs of one net; shorted all the same on shape ") != null);
    var json: std.Io.Writer.Allocating = .init(arena);
    const header: gpurify.@"export".Header = .{ .tool_version = "t", .deck_path = "t.deck", .layout_path = "t.gds" };
    try gpurify.@"export".json.writeReport(&json.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, r.summary);
    try testing.expect(std.mem.indexOf(u8, json.written(), "\"place\":{\"deferred\":5,\"pairs\":21,\"because\":\"net_pairs\"}") != null);
}

test "temporary labels seed the short analysis alone" {
    // Oracle: construct-from-answer. The layout names VDD only; a temporary
    // VSS on the right pad makes the same two-route short for the
    // isolation, while ports (one) and `lvs.net_seed_conflict` (no row)
    // never see it.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const drawn = try twoRoutes(arena, false);
    const r = try runOn(arena, drawn, .{ .labels = "# locator\nVSS met1 0.55 0.15\n" }, .{ .checks = .{ .drc = true } }, 1);
    try testing.expectEqual(@as(usize, 1), r.loaded.short_labels.len);
    try testing.expectEqual(@as(u32, 1), r.extracted.ports.len());
    try testing.expectEqual(@as(usize, 0), (try rowsOf(arena, &r, "lvs.net_seed_conflict")).len);
    const routes = try rowsOf(arena, &r, "lvs.short_routes");
    try testing.expectEqual(@as(usize, 1), routes.len);
    try testing.expect(r.outputs.violations.get(routes[0]).measured.eql(.count(2)));
}

test "a malformed temporary label, or one on no shape, is refused" {
    // Oracle: spec example (docs/src/reference/cli.md, Short isolation): a
    // line of three fields, a layer the deck does not name, a layer that is
    // no conductor, and a point on no shape of its layer are each refused.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const drawn = try twoRoutes(arena, false);
    const bad = [_]struct { []const u8, anyerror }{
        .{ "# ok\nVSS met1 0.55\n", error.BadShortLabel },
        .{ "VSS poly 0.55 0.15\n", error.BadShortLabel },
        .{ "VSS via1 0.16 0.03\n", error.BadShortLabel },
        .{ "VSS met1 5 5\n", error.Unplaced },
    };
    for (bad) |b| try testing.expectError(b[1], runOn(arena, drawn, .{ .labels = b[0] }, .{ .checks = .{ .drc = true } }, 1));
}

test "a net no label carries refuses the analysis" {
    // Oracle: the module doc of src/gpurify/shorts.zig: a name never
    // interned, and a name the run knows (a layer's) that no label
    // carries, each refuse every short id, never a clean run that looked
    // at nothing; a net a label carries runs.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const drawn = try twoRoutes(arena, true);
    for ([_][]const u8{ "NOPE", "met1" }) |name| {
        const r = try runOn(arena, drawn, .{}, .{ .checks = .{ .drc = true }, .shorts = .{ .nets = &.{name} } }, 1);
        try testing.expectEqual(report.Outcome.refused, outcomeOf(&r, "lvs.short_routes").?);
        try testing.expectEqual(report.Outcome.refused, outcomeOf(&r, "lvs.short_cut").?);
    }
    const ok = try runOn(arena, drawn, .{}, .{ .checks = .{ .drc = true }, .shorts = .{ .nets = &.{"VSS"} } }, 1);
    try testing.expectEqual(report.Outcome.ran, outcomeOf(&ok, "lvs.short_routes").?);
}

test "a layer the deck does not name refuses the analysis" {
    // Oracle: the module doc of src/gpurify/shorts.zig: an ignored or cut
    // layer the deck does not name refuses every short id; deck layers run.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const drawn = try twoRoutes(arena, true);
    const selections = [_]@FieldType(gpurify.RunOptions, "shorts"){ .{ .ignore_layers = &.{"poly"} }, .{ .cut_layers = &.{"poly"} } };
    for (selections) |s| {
        const r = try runOn(arena, drawn, .{}, .{ .checks = .{ .drc = true }, .shorts = s }, 1);
        try testing.expectEqual(report.Outcome.refused, outcomeOf(&r, "lvs.short_routes").?);
        try testing.expectEqual(report.Outcome.refused, outcomeOf(&r, "lvs.short_cut").?);
    }
    const ok = try runOn(arena, drawn, .{}, .{ .checks = .{ .drc = true }, .shorts = .{ .ignore_layers = &.{"lbl"}, .cut_layers = &.{"via1"} } }, 1);
    try testing.expectEqual(report.Outcome.ran, outcomeOf(&ok, "lvs.short_routes").?);
}

test "lvs with a reference isolates an open: each piece and the gap joining them" {
    // Oracle: construct-from-answer. VDD drawn on two met1 pieces 50 apart
    // (a 30 by 40 diagonal): two piece rows and one gap row measured 50.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var drawn: Layout = .{};
    try drawn.rect(arena, "met1", 0, 0, 100, 100);
    try drawn.rect(arena, "met1", 130, 140, 230, 240);
    try drawn.label(arena, "lbl", 50, 50, "VDD");
    try drawn.label(arena, "lbl", 180, 190, "VDD");
    const r = try runOn(arena, drawn, .{ .reference = ".subckt top VDD\n.ends\n" }, .{ .checks = .{ .lvs = true }, .markers = true }, 1);
    try testing.expectEqual(@as(usize, 2), (try rowsOf(arena, &r, "lvs.open_piece")).len);
    const gaps = try rowsOf(arena, &r, "lvs.open_gap");
    try testing.expectEqual(@as(usize, 1), gaps.len);
    const g = r.outputs.violations.get(gaps[0]);
    try testing.expect(g.measured.eql(.length(50)));
    try testing.expectEqual(report.MarkerShape.edge_pair, r.outputs.violations.markerOf(gaps[0]).?.shape);
}
