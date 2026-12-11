//! Short and open isolation through the real reader and run spine
//! (catalog LVS-005, DRC-086; gap report L02, L03): a DRC run's routes and
//! cut, drawn in the results database, the same bytes on one thread and
//! on four; temporary labels seeding the analysis alone, and refused when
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

test "temporary labels seed the short analysis alone, and a bad one is refused" {
    // Oracle: construct-from-answer. The layout names VDD only; a temporary
    // VSS on the right pad makes the same two-route short for the
    // isolation, while ports (one) and `lvs.net_seed_conflict` (no row)
    // never see it. A line of three fields, an unknown layer and a point on
    // no shape are refused with the line or the label.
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

    const bad = [_]struct { []const u8, anyerror }{
        .{ "# ok\nVSS met1 0.55\n", error.BadShortLabel },
        .{ "VSS poly 0.55 0.15\n", error.BadShortLabel },
        .{ "VSS via1 0.16 0.03\n", error.BadShortLabel },
        .{ "VSS met1 5 5\n", error.Unplaced },
    };
    for (bad) |b| try testing.expectError(b[1], runOn(arena, drawn, .{ .labels = b[0] }, .{ .checks = .{ .drc = true } }, 1));
}

test "a selection the run cannot honour refuses the analysis" {
    // Oracle: the module doc of src/gpurify/shorts.zig: a net no label
    // carries, or a layer the deck does not name, refuses every short id,
    // never a clean run that looked at nothing; a good selection runs.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const drawn = try twoRoutes(arena, true);
    const selections = [_]@FieldType(gpurify.RunOptions, "shorts"){ .{ .nets = &.{"NOPE"} }, .{ .ignore_layers = &.{"poly"} }, .{ .cut_layers = &.{"poly"} } };
    for (selections) |s| {
        const r = try runOn(arena, drawn, .{}, .{ .checks = .{ .drc = true }, .shorts = s }, 1);
        try testing.expectEqual(report.Outcome.refused, outcomeOf(&r, "lvs.short_routes").?);
        try testing.expectEqual(report.Outcome.refused, outcomeOf(&r, "lvs.short_cut").?);
    }
    const ok = try runOn(arena, drawn, .{}, .{ .checks = .{ .drc = true }, .shorts = .{ .nets = &.{"VSS"}, .cut_layers = &.{"via1"} } }, 1);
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
