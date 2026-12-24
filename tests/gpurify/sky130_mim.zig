//! sky130's MiM capacitors (capm over met3 under met4, cap2m over met4 under
//! met5) on the shipped deck, end to end: the top plate is a conductor, so
//! another net's metal over it neither hides the device nor couples past it
//! to the bottom plate, and its resistance is in the network once.
//!
//! Contents:
//! - `pub const Plate = struct`, `pub const plates`: the two capacitors
//! - `pub const Over = struct`, `pub const over`: another net's wire over one, and FastCap's couplings
//! - `pub fn drawn(a: Allocator, p: Plate, wire: []const u8) !Layout`, `pub const boxes`, `pub const names`
//! - `pub fn couplings(r: *const gpurify.Run) [3]f64`, `pub fn labelLayer(a: Allocator, metal: []const u8) ![]const u8`, `runOf`
//! - recognition and coupling; a path through the plate; a marker refused

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const gpa = testing.allocator;
const io = testing.io;

/// A capacitor's model, its bottom metal, top plate, cut and top metal.
pub const Plate = struct { model: []const u8, bottom: []const u8, plate: []const u8, cut: []const u8, top: []const u8, cut_nm: i64 };

pub const plates = [_]Plate{
    .{ .model = "sky130_fd_pr__cap_mim_m3_1", .bottom = "met3", .plate = "capm", .cut = "via3", .top = "met4", .cut_nm = 200 },
    .{ .model = "sky130_fd_pr__cap_mim_m3_2", .bottom = "met4", .plate = "cap2m", .cut = "via4", .top = "met5", .cut_nm = 800 },
};

/// A drawing's boxes: conductor (0 BOT, 1 TOP, 2 W), layer (null: the wire's
/// own) and corners, nm. BOT 20 um square; the plate 10 um square; TOP's
/// metal on its left part; W, 2 um wide, over its right part and past it.
pub const boxes = [_]struct { u32, enum { bottom, plate, top, wire }, [4]i64 }{
    .{ 0, .bottom, .{ -5000, -5000, 15_000, 15_000 } },
    .{ 1, .plate, .{ 0, 0, 10_000, 10_000 } },
    .{ 1, .top, .{ 500, 500, 4000, 9500 } },
    .{ 2, .wire, .{ 6000, -4000, 8000, 14_000 } },
};
pub const names = [_][]const u8{ "BOT", "TOP", "W" };

/// The first capacitor under a wire of another net on `wire`, and what
/// FastCap gives W on 500 nm panels: in total, to BOT and to TOP, fF
/// (fastcap_mim.zig runs it again).
pub const Over = struct { wire: []const u8, fastcap: [3]f64 };
pub const over = [_]Over{
    .{ .wire = "met4", .fastcap = .{ 10.706, 2.723, 7.653 } },
    .{ .wire = "met5", .fastcap = .{ 3.147, 1.267, 1.286 } },
};

/// `boxes` with the capacitor `p` and W on `wire`, each net labelled.
pub fn drawn(a: Allocator, p: Plate, wire: []const u8) !Layout {
    var l: Layout = .{};
    for (boxes) |b| {
        const layer = switch (b[1]) {
            .bottom => p.bottom,
            .plate => p.plate,
            .top => p.top,
            .wire => wire,
        };
        try l.rect(a, layer, b[2][0], b[2][1], b[2][2], b[2][3]);
        if (b[1] != .plate) try l.label(a, try labelLayer(a, layer), b[2][0] + 100, b[2][1] + 100, names[b[0]]);
    }
    try l.rect(a, p.cut, 2000, 5000, 2000 + p.cut_nm, 5000 + p.cut_nm);
    return l;
}

/// W's capacitance in total, to BOT and to TOP, fF.
pub fn couplings(r: *const gpurify.Run) [3]f64 {
    const n = &r.outputs.parasitics.?;
    var nets: [3]u32 = undefined;
    for (names, &nets) |name, *net| net.* = @backingInt(r.extracted.ports.netsOf(r.loaded.strings.get(name).?)[0]);
    var out: [3]f64 = @splat(0);
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, v| {
        if (kind != .coupling_cap and kind != .ground_cap) continue;
        const p = n.node_net.items[@backingInt(from)];
        const q = if (kind == .ground_cap) p else n.node_net.items[@backingInt(to)];
        if (p != nets[2] and q != nets[2]) continue;
        out[0] += v;
        for (nets[0..2], out[1..]) |net, *sum| {
            if (p == net or q == net) sum.* += v;
        }
    }
    return out;
}

/// The deck's label layer of `metal`.
pub fn labelLayer(a: Allocator, metal: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}_label", .{metal});
}

// ---- private ----

fn runOf(a: Allocator, deck: []const u8, checks: gpurify.Checks, layout: Layout) !gpurify.Run {
    var f: Fixture = .init("sky130/mim", &.{"PEX-003"}, deck, checks);
    f.layout = layout;
    if (checks.lvs) f.reference = ".subckt TOP TOP BOT\n.ends\n";
    return harness.run(a, &f);
}

// ---- tests ----

test "sky130's MiM is a device under another net's metal, which couples to its top plate and not through it" {
    // Oracle: FastCap 2.0's values for the two drawings (`over`): W in total
    // within 10 %, to each plate within 20 %. For cap2m, by hand from the
    // deck's rows: W over the plate, 20 um^2 at 235 nm in k 4, is 3.01 fF,
    // and what its edges add is under half of that.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]Plate{ plates[0], plates[0], plates[1] }, [_][]const u8{ "met4", "met5", "met5" }, 0..) |p, wire, i| {
        errdefer std.debug.print("{s} under {s}\n", .{ p.plate, wire });
        const r = try runOf(a, gpurify.pdks.sky130, .{ .pex = true }, try drawn(a, p, wire));
        const devices = &r.extracted.devices;
        try testing.expectEqual(1, devices.len());
        try testing.expectEqualStrings(p.model, r.loaded.strings.resolve(devices.model.items[0]));
        for (devices.terminalsOf(@fromBackingInt(0)).nets, [_][]const u8{ "TOP", "BOT" }) |net, name| {
            try testing.expectEqualStrings(name, r.loaded.strings.resolve(r.extracted.ports.nameOf(net).?));
        }
        try testing.expectEqual(0, r.outputs.left_out.len);
        const got = couplings(&r);
        if (i < over.len) {
            for (got, over[i].fastcap, [_]f64{ 0.1, 0.2, 0.2 }) |ours, theirs, tolerance| try testing.expectApproxEqRel(theirs, ours, tolerance);
        } else {
            const plate = 8.8541878128e-3 * 4.0 * 20.0 / 0.235;
            try testing.expect(got[2] > plate and got[2] < 1.5 * plate);
        }
    }
}

test "a net through sky130's MiM top plate has the plate's resistance, and none of what the card holds" {
    // Oracle: by hand. Cuts over the plate's whole 5 um at its two ends,
    // 200 nm wide with their centres 38 um apart, leave 37.8 um by 5 um of
    // plate between them: 7.56 squares of 5.8 ohm, 43.848 ohm. A cut's own
    // resistance (rcvia3, rcvia4) and the bottom metal's are the card's
    // rs2 and rs1, so each cut joins the plate through 1 mohm.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const deck = try std.mem.concat(a, u8, &.{ gpurify.pdks.sky130, "\nresistance path cell 100nm\n" });
    for (plates) |p| {
        var l: Layout = .{};
        try l.rect(a, p.bottom, -600, -600, 40_600, 5600);
        try l.rect(a, p.plate, 0, 0, 40_000, 5000);
        for ([_]i64{ 1000, 39_000 }) |x| {
            try l.rect(a, p.cut, x - 100, 0, x + 100, 5000);
            try l.rect(a, p.top, x - 500, 0, x + 500, 5000);
        }
        try l.label(a, try labelLayer(a, p.bottom), -300, 2500, "BOT");
        try l.label(a, try labelLayer(a, p.top), 1000, 2500, "TOP");
        const r = try runOf(a, deck, .{ .pex = true }, l);
        try testing.expectEqual(1, r.extracted.devices.len());
        const n = &r.outputs.parasitics.?;
        var plate_ohm: usize = 0;
        var cuts: usize = 0;
        for (n.kind.items, n.value.items) |kind, v| {
            if (kind != .resistance) continue;
            plate_ohm += @intFromBool(@abs(v - 43.848) < 1e-6);
            cuts += @intFromBool(@abs(v - 0.001) < 1e-12);
            try testing.expect(@abs(v - 43.848) < 1e-6 or v < 0.1);
        }
        try testing.expectEqual(1, plate_ohm);
        try testing.expectEqual(2, cuts);
    }
}

test "a capacitor marker that is no device is named by PEX alone, as LVS names it" {
    // Oracle: the marker over no met3 has one of its two plates; LVS's
    // `lvs.terminal_net` finding is at the same place, measured 1 against 2.
    // Seventeen of them are sixteen notes and a count. A resistor body with
    // no head is refused too, and is no capacitor: LVS alone names it, at
    // the first point of its outline, the upper left of a derived shape.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]usize{ 1, 17 }) |count| {
        var cell: Layout = .{};
        for (0..count) |i| {
            const x: i64 = 3000 + 20_000 * @as(i64, @intCast(i));
            try cell.rect(a, "capm", x, 2000, x + 5000, 7000);
        }
        for ([_][]const u8{ "li", "li_rs" }) |layer| try cell.rect(a, layer, 3000, 20_000, 5000, 20_500);
        var l: Layout = .{};
        try l.cell(a, "plates", cell);
        try l.place(a, "plates", .identity, 0, 0);
        for ([_]bool{ false, true }) |hierarchical| {
            var tmp = testing.tmpDir(.{});
            defer tmp.cleanup();
            try tmp.dir.writeFile(io, .{ .sub_path = "f.deck", .data = gpurify.pdks.sky130 });
            try tmp.dir.writeFile(io, .{ .sub_path = "f.gds", .data = try harness.written(a, gpurify.pdks.sky130, &l) });
            var diag: gpurify.RunDiagnostic = .{};
            const alone = try gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "f.gds", .deck = "f.deck" }, .{ .checks = .{ .pex = true }, .pex_hierarchical = hierarchical }, &.{}, &diag);
            try testing.expectEqual(null, alone.outputs.pex_flat_because);
            const notes = alone.outputs.left_out;
            try testing.expectEqual(count, notes.len);
            try testing.expectEqualStrings("the capacitor marker at (3, 2) um on capm is no device: 1 of its 2 terminals are on a net, so the network couples its plates", notes[0]);
            if (count == 17) try testing.expectEqualStrings("1 more capacitor markers are no device", notes[16]);
        }
    }
    var l: Layout = .{};
    try l.rect(a, "capm", 3000, 2000, 8000, 7000);
    for ([_][]const u8{ "li", "li_rs" }) |layer| try l.rect(a, layer, 3000, 20_000, 5000, 20_500);
    const both = try runOf(a, gpurify.pdks.sky130, .{ .pex = true, .lvs = true }, l);
    const v = &both.outputs.violations;
    var at: std.ArrayList([2]i64) = .empty;
    for (0..v.len()) |i| {
        const row = v.get(@intCast(i));
        if (std.mem.eql(u8, both.loaded.strings.resolve(row.rule), "lvs.terminal_net")) try at.append(a, .{ row.at.x, row.at.y });
    }
    std.mem.sortUnstable([2]i64, at.items, {}, struct {
        fn lower(_: void, p: [2]i64, q: [2]i64) bool {
            return p[1] < q[1];
        }
    }.lower);
    try testing.expectEqualSlices([2]i64, &.{ .{ 3000, 2000 }, .{ 3000, 20_500 } }, at.items);
}
