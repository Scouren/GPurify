//! PEX beside a recognised capacitor (PEX-003), end to end: the network goes
//! next to the device's card, whose model holds the plates' capacitance, so
//! the network does not couple the plates inside the device again.
//!
//! Contents:
//! - `Plates`, `drawn`, `runOf`, `between`, `pairSums`
//! - the shipped sky130 and ihp_sg13g2 MIMs, against the same metal with no
//!   MIM drawn; a third net's wire beside the device; the same with LVS run
//! - a capacitor's nets field-solved; two placements of one, hierarchical

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const gpa = testing.allocator;
const io = testing.io;

/// A shipped deck's MIM: its layers, bottom plate, metal over it, the cut
/// between them and its size, and the plates' gap and k.
const Plates = struct {
    deck: []const u8,
    bottom: []const u8,
    top: []const u8,
    marker: []const u8,
    cut: []const u8,
    cut_nm: i64,
    labels: [2][]const u8,
    gap_um: f64,
    k: f64,

    /// ε₀ k A / d over `um2`, fF.
    fn ff(p: Plates, um2: f64) f64 {
        return 8.8541878128e-3 * p.k * um2 / p.gap_um;
    }
};

/// The gaps are the decks' own rows: met3's top 3631.1 nm to met4's bottom
/// 4021.1, Metal5's 5580 to TopMetal1's 6430.
const shipped = [_]Plates{
    .{ .deck = gpurify.pdks.sky130, .bottom = "met3", .top = "met4", .marker = "capm", .cut = "via3", .cut_nm = 200, .labels = .{ "met3_label", "met4_label" }, .gap_um = 0.390, .k = 4.1 },
    .{ .deck = gpurify.pdks.ihp_sg13g2, .bottom = "metal5", .top = "topmetal1", .marker = "mim", .cut = "topvia1", .cut_nm = 420, .labels = .{ "metal5_label", "topmetal1_label" }, .gap_um = 0.850, .k = 4.1 },
};

/// A deck of three metals with a capacitor of `m2` over `m1`.
const plain =
    \\grid 1nm
    \\extraction rcc coupling_halo 4
    \\layer m1 = gds(1, 0)
    \\layer m2 = gds(2, 0)
    \\layer cap = gds(3, 0)
    \\connect conductors [m1, m2]
    \\connect touch_within_layer
    \\connect label m1 names m1
    \\connect label m2 names m2
    \\device capacitor cap model "plates" terminals [m2, m1]
    \\pex m1 thickness 500nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
    \\pex m2 thickness 500nm height 2000nm sheet 0.1ohm dielectric 3.9 area_cap 15aF/um2 fringe_cap 30aF/um
    \\
;

// ---- private ----

/// BOT, 14 um square; TOP, 10 um by 6 over it; W, a wire 10 um by 1 on
/// TOP's layer over BOT 2 um from TOP. With `device`, a MIM 10 um by 7 under
/// TOP, 1 um past it toward W, its cut in TOP.
fn drawn(a: Allocator, p: Plates, device: bool) !Layout {
    var l: Layout = .{};
    try l.rect(a, p.bottom, -2000, -2000, 12_000, 12_000);
    try l.rect(a, p.top, 0, 0, 10_000, 6000);
    try l.rect(a, p.top, 0, 8000, 10_000, 9000);
    try l.label(a, p.labels[0], -1000, 5000, "BOT");
    try l.label(a, p.labels[1], 5000, 1000, "TOP");
    try l.label(a, p.labels[1], 5000, 8500, "W");
    if (device) {
        try l.rect(a, p.marker, 0, 0, 10_000, 7000);
        try l.rect(a, p.cut, 5000, 3000, 5000 + p.cut_nm, 3000 + p.cut_nm);
    }
    return l;
}

fn runOf(a: Allocator, deck: []const u8, layout: Layout, reference: ?[]const u8, solved: []const []const u8) !gpurify.Run {
    var f: Fixture = .init("pex/capacitor", &.{"PEX-003"}, deck, .{ .pex = true, .lvs = reference != null });
    f.layout = layout;
    f.reference = reference;
    f.quasistatic = solved;
    return harness.run(a, &f);
}

/// The coupling between the nets labelled `x` and `y`, or `x`'s ground C
/// when they are one, fF.
fn between(r: *const gpurify.Run, x: []const u8, y: []const u8) f64 {
    const n = &r.outputs.parasitics.?;
    var nets: [2]u32 = undefined;
    for ([2][]const u8{ x, y }, &nets) |name, *net| net.* = @backingInt(r.extracted.ports.netsOf(r.loaded.strings.get(name).?)[0]);
    var total: f64 = 0;
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, v| {
        if (kind != .coupling_cap and kind != .ground_cap) continue;
        const p = n.node_net.items[@backingInt(from)];
        const q = if (kind == .ground_cap) p else n.node_net.items[@backingInt(to)];
        if ((p == nets[0] and q == nets[1]) or (p == nets[1] and q == nets[0])) total += v;
    }
    return total;
}

/// Every pair of nets' coupling, and each net's ground C on the diagonal,
/// fF: `out[a * nets + b]`, `a <= b`.
fn pairSums(a: Allocator, r: *const gpurify.Run) ![]f64 {
    const n = &r.outputs.parasitics.?;
    const nets = r.extracted.nets.netCount();
    const out = try a.alloc(f64, nets * nets);
    @memset(out, 0);
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, v| {
        if (kind != .coupling_cap and kind != .ground_cap) continue;
        const p = n.node_net.items[@backingInt(from)];
        const q = if (kind == .ground_cap) p else n.node_net.items[@backingInt(to)];
        out[@min(p, q) * nets + @max(p, q)] += v;
    }
    return out;
}

// ---- tests ----

test "a shipped deck's MIM couples its plates once: in its card, not in the network too" {
    // Oracle: the same metal with no MIM drawn, less the plates' part inside
    // the device, by hand from the deck's rows: TOP over BOT is 60 um^2, all of
    // it in the MIM. TOP's fringe on the side toward W lands within 2 um, the
    // gap, and the fraction atan(1/d) / atan(2/d) of it within the MIM's 1 um,
    // some 85 %; that side is under a third of TOP's outline and has W to
    // share with, so 65 to 90 % of the fringe is left. W's couplings and
    // every ground C are those they have with no MIM.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for (shipped) |p| {
        const without = try runOf(a, p.deck, try drawn(a, p, false), null, &.{});
        const with = try runOf(a, p.deck, try drawn(a, p, true), null, &.{});
        try testing.expectEqual(0, without.extracted.devices.len());
        try testing.expectEqual(1, with.extracted.devices.len());
        const plate = p.ff(60);
        const fringe = between(&without, "TOP", "BOT") - plate;
        // ihp_sg13g2 states no fringe, so none is left.
        try testing.expect(if (std.mem.eql(u8, p.marker, "mim")) @abs(fringe) < 1e-9 else fringe > 0);
        const left = between(&with, "TOP", "BOT");
        try testing.expect(left <= fringe * 0.9 + 1e-9 and left >= fringe * 0.65 - 1e-9);
        for ([_][2][]const u8{ .{ "W", "BOT" }, .{ "W", "TOP" }, .{ "TOP", "TOP" }, .{ "BOT", "BOT" }, .{ "W", "W" } }) |pair| {
            try testing.expectApproxEqRel(between(&without, pair[0], pair[1]), between(&with, pair[0], pair[1]), 1e-12);
        }
        try testing.expect(between(&with, "W", "BOT") > 0.999 * p.ff(10));
    }
}

test "the network beside a capacitor does not depend on whether LVS ran" {
    // Oracle: metamorphic, bit for bit.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const p = shipped[0];
    const alone = try runOf(a, p.deck, try drawn(a, p, true), null, &.{});
    const both = try runOf(a, p.deck, try drawn(a, p, true), ".subckt TOP TOP BOT W\nX0 TOP BOT sky130_fd_pr__cap_mim_m3_1 w=10 l=7\n.ends\n", &.{});
    const x = &alone.outputs.parasitics.?;
    const y = &both.outputs.parasitics.?;
    try testing.expect(both.outputs.lvs != null);
    try testing.expect(x.elementCount() > 6);
    try testing.expectEqualSlices(f64, x.value.items, y.value.items);
}

test "a capacitor's two nets field-solved keep the closed forms' coupling outside it, and the run says so" {
    // Oracle: the closed forms' run of the same layout for TOP to BOT; for W
    // to BOT, which no capacitor joins, the solve's own value in the layout
    // without the device, bit for bit.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const p: Plates = .{ .deck = plain, .bottom = "m1", .top = "m2", .marker = "cap", .cut = "cap", .cut_nm = 10, .labels = .{ "m1", "m2" }, .gap_um = 0.5, .k = 3.9 };
    const nets = [_][]const u8{ "TOP", "BOT", "W" };
    var layout = try drawn(a, p, false);
    const free = try runOf(a, plain, layout, null, &nets);
    try layout.rect(a, "cap", 0, 0, 10_000, 7000);
    const closed = try runOf(a, plain, layout, null, &.{});
    const solved = try runOf(a, plain, layout, null, &nets);
    try testing.expectEqual(0, free.outputs.left_out.len);
    try testing.expectEqual(0, closed.outputs.left_out.len);
    try testing.expectEqual(1, solved.outputs.left_out.len);
    try testing.expect(std.mem.find(u8, solved.outputs.left_out[0], "recognised capacitor") != null);
    try testing.expect(between(&free, "TOP", "BOT") > p.ff(60));
    try testing.expectApproxEqRel(between(&closed, "TOP", "BOT"), between(&solved, "TOP", "BOT"), 1e-12);
    try testing.expectEqual(between(&free, "W", "BOT"), between(&solved, "W", "BOT"));
}

test "hierarchical PEX leaves a placed capacitor's own coupling out as the flat run does" {
    // Oracle: the flat run, per pair of nets, over two placements of a cell
    // that holds a capacitor and a wire; and by hand, a plate of TOP over BOT
    // whole in the device adds nothing: with no fringe stated the plates of
    // both placements do not couple at all.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var cell: Layout = .{};
    try cell.rect(a, "m1", -2000, -2000, 12_000, 12_000);
    try cell.rect(a, "m2", 0, 0, 10_000, 6000);
    try cell.rect(a, "cap", 0, 0, 10_000, 7000);
    try cell.rect(a, "m1", -2000, 20_000, 12_000, 21_000);
    try cell.rect(a, "m2", 0, 20_000, 1000, 24_000);
    var layout: Layout = .{};
    try layout.cell(a, "mim", cell);
    for ([_]i64{ 0, 40_000 }) |x| try layout.place(a, "mim", .identity, x, 0);
    const bare = try std.mem.replaceOwned(u8, a, try std.mem.replaceOwned(u8, a, plain, "40aF/um\n", "0aF/um\n"), "30aF/um\n", "0aF/um\n");
    for ([_][]const u8{ plain, bare }) |deck| {
        var got: [2][]f64 = undefined;
        for (&got, [_]bool{ false, true }) |*sums, hierarchical| {
            var tmp = testing.tmpDir(.{});
            defer tmp.cleanup();
            try tmp.dir.writeFile(io, .{ .sub_path = "f.deck", .data = deck });
            try tmp.dir.writeFile(io, .{ .sub_path = "f.gds", .data = try harness.written(a, deck, &layout) });
            var diag: gpurify.RunDiagnostic = .{};
            const r = try gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "f.gds", .deck = "f.deck" }, .{ .checks = .{ .pex = true }, .pex_hierarchical = hierarchical }, &.{}, &diag);
            try testing.expectEqual(null, r.outputs.pex_flat_because);
            try testing.expectEqual(2, r.extracted.devices.len());
            if (hierarchical) try testing.expect(r.outputs.pex_trace.internal_nets == 4 and r.outputs.pex_trace.top_nets == 4);
            sums.* = try pairSums(a, &r);
        }
        try testing.expectEqual(8 * 8, got[0].len);
        for (got[0], got[1]) |x, y| try testing.expectApproxEqAbs(x, y, 1e-12);
        // The two wires' pairs couple; the capacitors' only by fringe.
        var coupled: usize = 0;
        for (0..8) |x| for (x + 1..8) |y| {
            coupled += @intFromBool(got[0][x * 8 + y] > 0);
        };
        try testing.expectEqual(@as(usize, if (deck.ptr == plain.ptr) 4 else 2), coupled);
    }
}
