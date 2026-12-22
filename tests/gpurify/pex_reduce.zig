//! The PEX stage's `pex_reduce` (P33) end to end: a run with the lines
//! against the same run without them. The layout: net W, six alternating
//! met1 and met2 segments joined by vias, labelled on the first, beside
//! net Q, a met1 wire 600 nm from it, labelled at its left end; a hot corner and a
//! width sensitivity, so the corners and the sensitivity ends must follow
//! the nominal's reduction for the envelope and `*SC` writers to align.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const gpa = testing.allocator;
const ex = gpurify.@"export";

const base =
    \\grid 1nm
    \\extraction rcc coupling_halo 10
    \\layer met1 = gds(1, 0)
    \\layer via1 = gds(2, 0)
    \\layer met2 = gds(3, 0)
    \\connect conductors [met1, met2]
    \\connect touch_within_layer
    \\connect via via1 [met1, met2]
    \\connect label met1 names met1
    \\connect label met2 names met2
    \\temperature 25C nominal 25C
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um tc1 3e-3/K tc2 1e-6/K2 dielectric_tc -2e-4/K
    \\pex via1 thickness 100nm height 1100nm sheet 2ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um tc1 0/K tc2 0/K2
    \\pex met2 thickness 100nm height 2000nm sheet 0.05ohm dielectric 3.9 area_cap 20aF/um2 fringe_cap 30aF/um tc1 3e-3/K tc2 1e-6/K2
    \\corner hot temperature 125C
    \\sensitivity met1 width step 20nm
    \\
;

// ---- private ----

/// W: segments of 4000 nm alternating met1 and met2, each 200 wide, joined
/// by 200 × 200 vias where they overlap; Q: a met1 wire 600 below.
fn layout(arena: Allocator) !harness.Layout {
    var l: harness.Layout = .{};
    for (0..6) |i| {
        const x: i64 = @intCast(i * 3800);
        try l.rect(arena, if (i % 2 == 0) "met1" else "met2", x, 0, x + 4000, 200);
        if (i > 0) try l.rect(arena, "via1", x, 0, x + 200, 200);
    }
    try l.rect(arena, "met1", 0, -800, 22000, -600);
    try l.label(arena, "met1", 100, 100, "W");
    try l.label(arena, "met1", 100, -700, "Q");
    return l;
}

fn runWith(a: Allocator, lines: []const u8) !gpurify.Run {
    var f: harness.Fixture = .init("pex_reduce", &.{"PEX-008"}, try std.mem.concat(a, u8, &.{ base, lines }), .{ .pex = true });
    f.layout = try layout(a);
    const r = try harness.run(a, &f);
    switch (r.summary.pex) {
        .ran => return r,
        .refused => |why| std.debug.print("pex refused: {s}\n", .{why}),
        else => {},
    }
    return error.TestUnexpectedResult;
}

fn totals(n: *const ParasiticNetwork) ![]f64 {
    var out: std.ArrayList(f64) = .empty;
    try n.capacitancePerNetInto(gpa, &out);
    return out.toOwnedSlice(gpa);
}

/// Holds DSPF's own law on `text`: each `*|S` names a node some element
/// card uses, and each node a card uses (but ground `0`) is declared by a
/// `*|S` or `*|P` line; returns how many `*|S` lines it read.
fn expectSubnodesMatchCards(a: Allocator, text: []const u8) !usize {
    var declared: std.StringHashMapUnmanaged(void) = .empty;
    var subnodes: std.ArrayList([]const u8) = .empty;
    var used: std.StringHashMapUnmanaged(void) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const sub = std.mem.startsWith(u8, line, "*|S (");
        if (sub or std.mem.startsWith(u8, line, "*|P (")) {
            const name = line[5..std.mem.findScalarPos(u8, line, 5, ' ').?];
            try declared.put(a, name, {});
            if (sub) try subnodes.append(a, name);
            continue;
        }
        if (line.len == 0 or std.mem.findScalar(u8, "RCL", line[0]) == null) continue;
        var fields = std.mem.tokenizeScalar(u8, line, ' ');
        _ = fields.next();
        for (0..2) |_| {
            const node = fields.next().?;
            if (!std.mem.eql(u8, node, "0")) try used.put(a, node, {});
        }
    }
    for (subnodes.items) |name| if (!used.contains(name)) {
        std.debug.print("*|S ({s}) is a node no card uses\n", .{name});
        return error.TestUnexpectedResult;
    };
    var it = used.keyIterator();
    while (it.next()) |name| if (!declared.contains(name.*)) {
        std.debug.print("card node {s} is declared nowhere\n", .{name.*});
        return error.TestUnexpectedResult;
    };
    return subnodes.items.len;
}

// ---- tests ----

test "pex_reduce ticer writes no DSPF subnode for a node it eliminated" {
    // Oracle: DSPF's own law, read off the text: a `*|S` line declares a
    // node some element card uses, and every node a card uses is declared
    // (`*|S` or `*|P`). An eliminated node keeps its row with no element
    // (extract/elimination.zig), so the reduced file must declare fewer
    // subnodes than the unreduced one, which holds the same law. Planted
    // fault: the writer before this test printed an empty `*|S` per
    // eliminated row (red at the first such line).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var count: [2]usize = undefined;
    for ([_][]const u8{ "", "pex_reduce ticer 1ns\n" }, &count) |lines, *n| {
        const r = try runWith(a, lines);
        const nominal = &r.outputs.parasitics.?;
        const pins = try a.alloc(gpurify.foreign.NodeId, r.extracted.nets.netCount());
        try gpurify.subckt_build.pinNodesInto(a, &r.loaded, &r.extracted, &r.outputs, nominal, pins);
        var diag: ex.Diagnostic = .{};
        const head: ex.Header = .{ .tool_version = "test", .deck_path = "t.deck", .layout_path = "top" };
        var out: std.Io.Writer.Allocating = .init(a);
        try ex.dspf.writeDspf(&out.writer, a, nominal, &r.extracted.ports, &r.loaded.strings, pins, &head, &diag);
        n.* = try expectSubnodesMatchCards(a, out.written());
    }
    try testing.expect(count[1] < count[0]);
}

test "pex_reduce ticer keeps every net's capacitance at every corner and the writers still align" {
    // Oracle: law. TICER keeps each net's total capacitance (the module doc
    // of extract/elimination.zig), so the reduced run's totals equal the
    // unreduced run's for the nominal, the corner and both sensitivity
    // ends, to 1e-12; it eliminates W's internal nodes (fewer elements, the
    // same nodes); and the envelope and sensitivity SPEF, which refuse
    // networks that do not align, still write. Planted fault: skipping
    // the corners' replay leaves the corner unreduced (red at its element
    // count).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const full = try runWith(a, "");
    const reduced = try runWith(a, "pex_reduce ticer 1ns\n");
    const pairs = [_][2]*const ParasiticNetwork{
        .{ &full.outputs.parasitics.?, &reduced.outputs.parasitics.? },
        .{ &full.outputs.corners.items[0].network, &reduced.outputs.corners.items[0].network },
        .{ &full.outputs.variations.items[0].plus, &reduced.outputs.variations.items[0].plus },
        .{ &full.outputs.variations.items[0].minus, &reduced.outputs.variations.items[0].minus },
    };
    for (pairs) |p| {
        const want = try totals(p[0]);
        defer gpa.free(want);
        const got = try totals(p[1]);
        defer gpa.free(got);
        for (want, got) |w, g| try testing.expectApproxEqRel(w, g, 1e-12);
        try testing.expectEqual(p[0].nodeCount(), p[1].nodeCount());
        try testing.expect(p[1].elementCount() < p[0].elementCount());
    }
    const nominal = &reduced.outputs.parasitics.?;
    const pins = try a.alloc(gpurify.foreign.NodeId, reduced.extracted.nets.netCount());
    try gpurify.subckt_build.pinNodesInto(a, &reduced.loaded, &reduced.extracted, &reduced.outputs, nominal, pins);
    var diag: ex.Diagnostic = .{};
    const head: ex.Header = .{ .tool_version = "test", .deck_path = "t.deck", .layout_path = "top" };
    var out: std.Io.Writer.Allocating = .init(a);
    try ex.spef.writeSpefCorners(&out.writer, a, nominal, &.{&reduced.outputs.corners.items[0].network}, .{ .ports = &reduced.extracted.ports, .strings = &reduced.loaded.strings, .pin_node = pins }, &head, &diag);
    const v = &reduced.outputs.variations.items[0];
    try ex.spef.writeSpefSensitivity(&out.writer, a, nominal, &.{.{ .name = "met1_width", .step = v.sensitivity.step }}, &.{.{ &v.plus, &v.minus }}, .{ .ports = &reduced.extracted.ports, .strings = &reduced.loaded.strings, .pin_node = pins }, &head, &diag);
}
