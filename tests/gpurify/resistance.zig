//! The deck's `resistance` line through a whole PEX run (catalog PEX-001,
//! PEX-016; report P25, P26): point-to-point and transfer resistance with
//! each region solved between its terminals, the refusal of a meshed net
//! the layout lacks, and of a corner that moves a terminal. New in the Zig
//! port.
//!
//! Contents: helper `Case`; then the tests.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const gpa = testing.allocator;
const io = testing.io;

const lef =
    \\VERSION 5.8 ;
    \\UNITS DATABASE MICRONS 1000 ; END UNITS
    \\LAYER met1 TYPE ROUTING ; DIRECTION HORIZONTAL ; WIDTH 0.2 ; END met1
    \\END LIBRARY
    \\
;

/// One 100 µm met1 wire 0.2 µm wide, net `a`, on the x axis.
const def =
    \\VERSION 5.8 ;
    \\DESIGN top ;
    \\UNITS DISTANCE MICRONS 1000 ;
    \\DIEAREA ( 0 0 ) ( 200000 200000 ) ;
    \\NETS 1 ;
    \\- a + ROUTED met1 ( 0 0 ) ( 100000 0 ) ;
    \\END NETS
    \\END DESIGN
    \\
;

const deck =
    \\grid 1nm
    \\extraction rcc coupling_halo 10
    \\layer met1 = gds(1, 0)
    \\connect conductors [met1]
    \\connect label met1 names met1
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
    \\report p2p "a" at [(10um, 0um), (60um, 0um), (85um, 0um)] transfer
    \\
;

/// A layout, its LEF and a deck written to a temporary directory.
const Case = struct {
    tmp: testing.TmpDir,
    arena_state: std.heap.ArenaAllocator,

    fn init(deck_text: []const u8) !Case {
        var c: Case = .{ .tmp = testing.tmpDir(.{}), .arena_state = .init(gpa) };
        errdefer c.deinit();
        try c.tmp.dir.writeFile(io, .{ .sub_path = "top.def", .data = def });
        try c.tmp.dir.writeFile(io, .{ .sub_path = "top.deck", .data = deck_text });
        try c.tmp.dir.writeFile(io, .{ .sub_path = "tech.lef", .data = lef });
        return c;
    }

    fn deinit(c: *Case) void {
        c.arena_state.deinit();
        c.tmp.cleanup();
    }

    fn run(c: *Case) !gpurify.Run {
        var diag: gpurify.RunDiagnostic = .{};
        const inputs: gpurify.Inputs = .{ .layout = "top.def", .deck = "top.deck", .lef = &.{"tech.lef"} };
        return gpurify.run(gpa, c.arena_state.allocator(), io, c.tmp.dir, inputs, .{ .checks = .{ .pex = true } }, &.{}, &diag);
    }
};

// ---- tests ----

test "resistance path: p2p points contact a cell and the transfer follows" {
    // Oracle: closed forms by hand. Each point contacts a 0.2 µm square,
    // the wire's width, so between contact edges the wire is a bar of
    // 0.1 Ω/□: 49.8 µm (24.9 Ω) from 10 to 60 µm, 24.8 µm (12.4 Ω) from
    // 60 to 85, and 10 to 85 is their series sum, 37.3 Ω (the middle
    // contact floats, equipotential). With 1 A into a point returning
    // through the first, the voltage at the middle point is the first
    // bar's: Z_11 = Z_12 = 24.9 Ω, Z_22 = 37.3 Ω.
    var c: Case = try .init(deck ++ "resistance path cell 200nm\n");
    defer c.deinit();
    const r = try c.run();
    try testing.expect(r.summary.pex == .ran);
    const a = c.arena_state.allocator();
    const line = r.loaded.deck.deck.reports.p2p.items[0];
    var pairs: std.ArrayList(gpurify.p2p.Pair) = .empty;
    var why: []const u8 = "";
    try gpurify.p2p.resistanceInto(a, a, &r.loaded, &r.extracted, line.net, line.points, &pairs, &why);
    try testing.expectEqual(3, pairs.items.len);
    for (pairs.items, [_]f64{ 24.9, 37.3, 12.4 }) |p, want| try testing.expectApproxEqRel(want, p.ohms, 1e-9);
    var transfer: std.ArrayList(gpurify.p2p.Pair) = .empty;
    try gpurify.p2p.transferInto(a, pairs.items, 3, &transfer);
    try testing.expectEqual(3, transfer.items.len);
    for (transfer.items, [_]f64{ 24.9, 24.9, 37.3 }) |z, want| try testing.expectApproxEqRel(want, z.ohms, 1e-9);
}

test "resistance path: a meshed net the layout lacks refuses PEX" {
    // Oracle: definition (fail closed): `nets` names a net to mesh; one no
    // label names is refused by name, not ignored.
    var c: Case = try .init(deck ++ "resistance path cell 200nm nets \"zz\"\n");
    defer c.deinit();
    const r = try c.run();
    try testing.expect(r.summary.pex == .refused);
    try testing.expectEqualStrings("resistance: no net is named zz, so it cannot be meshed", r.summary.pex.refused);
}

test "resistance path: a corner that moves a pin off its region is refused by name" {
    // Oracle: definition (fail closed; PEX-006 with PEX-001). A met1 wire
    // 0..10000 x 0..200 labelled A at both ends, the far label 20 nm from
    // the end: under `resistance path` its two pins are its two nodes and
    // one resistor. A corner biasing met1 by -100 nm (50 nm an edge) moves
    // the end past the far label, so the corner's wire has one node and no
    // resistor; reusing the nominal's nodes would misplace every corner
    // value, so the corner is refused, naming the corner, the layer, the
    // net and the terminals. A +100 nm bias keeps both pins on the wire:
    // the corner runs, with the nominal's nodes.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const head =
        \\grid 1nm
        \\extraction rcc coupling_halo 10
        \\layer met1 = gds(1, 0)
        \\connect conductors [met1]
        \\connect label met1 names met1
        \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
        \\resistance path cell 100nm
        \\
    ;
    var l: harness.Layout = .{};
    try l.rect(a, "met1", 0, 0, 10_000, 200);
    try l.label(a, "met1", 100, 100, "A");
    try l.label(a, "met1", 9_980, 100, "A");
    var f: harness.Fixture = .init("resistance/corner_moves_pin", &.{"PEX-001"}, head ++ "corner thin bias met1 -100nm\n", .{ .pex = true });
    f.layout = l;
    const thin = try harness.run(a, &f);
    try testing.expect(thin.summary.pex == .refused);
    try testing.expectEqualStrings("corner thin: the edit of layer met1 moves a pin or via landing of net A on or off its region, or opens, erases or reroutes the net: under the deck's resistance line its nodes or resistors differ from the nominal's, and a corner changes values, never where current enters or leaves", thin.summary.pex.refused);
    f.deck = head ++ "corner fat bias met1 100nm\n";
    const fat = try harness.run(a, &f);
    try testing.expect(fat.summary.pex == .ran);
    const nominal = &fat.outputs.parasitics.?;
    try testing.expectEqual(2, nominal.nodeCount());
    try testing.expectEqualSlices(u32, nominal.node_net.items, fat.outputs.corners.items[0].network.node_net.items);
}
