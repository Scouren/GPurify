//! The PEX stage's `pex_scale` (P38) end to end: what-if factors on the
//! extracted values. The layout: met1 wires A and B, 10 µm long, 200 nm
//! wide, 600 nm apart, each joined at its middle by a via to a met2 stub.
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
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
    \\pex via1 thickness 100nm height 1100nm sheet 2ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
    \\pex met2 thickness 100nm height 2000nm sheet 0.05ohm dielectric 3.9 area_cap 20aF/um2 fringe_cap 30aF/um
    \\
;

/// Per net: total resistance, capacitance to ground, coupling.
const Sums = struct { r: [2]f64 = @splat(0), c: [2]f64 = @splat(0), cc: [2]f64 = @splat(0) };

// ---- private ----

fn runWith(a: Allocator, lines: []const u8) !gpurify.Run {
    var f: harness.Fixture = .init("pex_scale", &.{"PEX-008"}, try std.mem.concat(a, u8, &.{ base, lines }), .{ .pex = true });
    var l: harness.Layout = .{};
    for ([2]i64{ 0, 800 }) |y| {
        try l.rect(a, "met1", 0, y, 10000, y + 200);
        try l.rect(a, "via1", 4900, y, 5100, y + 200);
        try l.rect(a, "met2", 4800, y, 6000, y + 200);
    }
    try l.label(a, "met1", 100, 100, "A");
    try l.label(a, "met1", 100, 900, "B");
    f.layout = l;
    const r = try harness.run(a, &f);
    switch (r.summary.pex) {
        .ran => return r,
        .refused => |why| std.debug.print("pex refused: {s}\n", .{why}),
        else => {},
    }
    return error.TestUnexpectedResult;
}

/// `r`'s nominal network summed per kind on A (row 0) and B (row 1), a
/// coupling counted on its near node's net.
fn sumsOf(r: *const gpurify.Run) !Sums {
    const n = &r.outputs.parasitics.?;
    const a_net = @backingInt(r.extracted.ports.netsOf(r.loaded.strings.get("A").?)[0]);
    var s: Sums = .{};
    for (n.from.items, n.kind.items, n.value.items) |from, kind, value| {
        const row: usize = if (n.node_net.items[@backingInt(from)] == a_net) 0 else 1;
        switch (kind) {
            .resistance => s.r[row] += value,
            .ground_cap => s.c[row] += value,
            .coupling_cap => s.cc[row] += value,
            else => return error.TestUnexpectedResult,
        }
    }
    return s;
}

// ---- tests ----

test "pex_scale multiplies each kind's sum by its factor, on the named nets only" {
    // Oracle: metamorphic. Scaling every resistance by 2, capacitance by 3
    // and coupling by 0.5 on top multiplies each net's resistance sum by 2,
    // its ground capacitance by 3 and the coupling by 1.5 (sums of scaled
    // terms, to 1e-12); with `nets "A"` net B's resistance and ground
    // capacitance stay to the bit and the A-B coupling scales (A is one of
    // its nets). Planted fault: scaling an element only when its near
    // node's net is named leaves a coupling whose near node is on B alone
    // (red at the coupling sum).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const full = try sumsOf(&try runWith(a, ""));
    try testing.expect(full.r[0] > 0 and full.c[0] > 0 and full.cc[0] + full.cc[1] > 0);
    const all = try sumsOf(&try runWith(a, "pex_scale resistance 2 capacitance 3 coupling 0.5\n"));
    for (0..2) |i| {
        try testing.expectApproxEqRel(2 * full.r[i], all.r[i], 1e-12);
        try testing.expectApproxEqRel(3 * full.c[i], all.c[i], 1e-12);
        try testing.expectApproxEqRel(1.5 * full.cc[i], all.cc[i], 1e-12);
    }
    const only_a = try sumsOf(&try runWith(a, "pex_scale resistance 2 capacitance 3 nets \"A\"\n"));
    try testing.expectApproxEqRel(2 * full.r[0], only_a.r[0], 1e-12);
    try testing.expectApproxEqRel(3 * full.c[0], only_a.c[0], 1e-12);
    try testing.expectEqual(full.r[1], only_a.r[1]);
    try testing.expectEqual(full.c[1], only_a.c[1]);
    try testing.expectApproxEqRel(3 * (full.cc[0] + full.cc[1]), only_a.cc[0] + only_a.cc[1], 1e-12);
}
