//! Antenna repair as output edits (ERC-A17): a jumper, a layer hop and a
//! diode, each planned for the gate a row flags, applied to the layout as
//! the caller would, and the layout checked again. Two oracles, neither the
//! planner's own arithmetic: the antenna row re-run on the repaired layout
//! is clean (the metamorphic relation the repair promises), and the
//! repaired layout's nets join exactly the probe points the original's did
//! (connectivity equal, the LVS side of the promise).

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const fixture = @import("fixture.zig");
const pa = @import("ported_antenna/root.zig");
const Layout = fixture.Layout;
const Fixture = fixture.Fixture;
const repair = check.erc.antenna.repair;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;

/// A point in nm and the layers to look for it on, in order: where a net
/// is asked for (a hop moves a wire's far end up a layer).
const Probe = struct { layers: []const []const u8, at: [2]i64 };

/// The gate, the far end of its met1 wire, and a met1 shape of another net.
const wire_probes = [_]Probe{
    .{ .layers = &.{"poly"}, .at = .{ 500, 500 } },
    .{ .layers = &.{ "met1", "met2" }, .at = .{ 29_000, 1800 } },
    .{ .layers = &.{"met1"}, .at = .{ 1000, 5200 } },
};

/// The gate, the far end of its 10 µm² met2 wire, and a met1 shape of
/// another net.
const diode_probes = [_]Probe{
    .{ .layers = &.{"poly"}, .at = .{ 500, 500 } },
    .{ .layers = &.{"met2"}, .at = .{ 12_000, 2500 } },
    .{ .layers = &.{"met1"}, .at = .{ 1000, 5200 } },
};

/// met1's PAR on the 1 µm² gate: 30 µm × 0.4 µm = 12 against 10.
const par_met1 = "rule par antenna(gate, met1; max_ratio: 10, sidewall: none, diode: none, diode_area: none, diode_min: none)";

/// A jumper or hop on met1 up to met2 through via1.
const JumperPlan = struct {
    hop: bool,

    fn into(p: JumperPlan, b: *const fixture.Built, gate: PolyId, scratch: *check.erc.scratch.Scratch, out: *repair.Delta) !bool {
        const layers = &b.cd.deck.layers;
        const j: repair.Jumper = .{ .wire = layers.id(&b.strings, "met1").?, .upper = layers.id(&b.strings, "met2").?, .cut = layers.id(&b.strings, "via1").?, .cut_side = 200, .enclosure = 50, .gap = 400, .hop = p.hop };
        return repair.jumperInto(testing.allocator, b.design(), b.cd.erc.stack(), j, gate, scratch, out);
    }
};

/// A diode on diff joined to met1 through cont, of `area` nm².
const DiodePlan = struct {
    area: i128,

    fn into(p: DiodePlan, b: *const fixture.Built, gate: PolyId, scratch: *check.erc.scratch.Scratch, out: *repair.Delta) !bool {
        const layers = &b.cd.deck.layers;
        const d: repair.Diode = .{ .layers = &.{layers.id(&b.strings, "diff").?}, .conductor = layers.id(&b.strings, "met1").?, .cut = layers.id(&b.strings, "cont").?, .cut_side = 200, .enclosure = 50 };
        return repair.diodeInto(testing.allocator, b.design(), b.cd.erc.stack(), d, gate, p.area, scratch, out);
    }
};

// ---- private ----

/// The gate stub under a 30 µm met1 wire (0..30000, 1600..2000), and a
/// met1 shape of another net (0..5000, 5000..5400).
fn longWire(a: Allocator) !Layout {
    var l = try pa.gateStub(a, "gate");
    try pa.rect(a, &l, "met1", .{ 0, 1600, 30_000, 2000 });
    try pa.rect(a, &l, "met1", .{ 0, 5000, 5000, 5400 });
    return l;
}

/// The first polygon of the first of `layers` holding `at`.
fn polyAt(b: *const fixture.Built, layers: []const []const u8, at: [2]i64) !PolyId {
    for (layers) |layer| {
        const id = b.cd.deck.layers.id(&b.strings, layer) orelse return error.TestUnexpectedResult;
        const rows = b.store.polysOnLayer(id);
        for (rows.start..rows.end) |r| {
            const p: PolyId = @fromBackingInt(@as(u32, @intCast(r)));
            if (b.store.polyContainsPoint(p, .{ .x = at[0], .y = at[1] })) return p;
        }
    }
    std.debug.print("no shape on {s} holds ({d}, {d})\n", .{ layers[0], at[0], at[1] });
    return error.TestUnexpectedResult;
}

/// Which probes share a net, pair by pair (row-major).
fn joins(a: Allocator, f: *const Fixture, probes: []const Probe) ![]bool {
    var b: fixture.Built = .{};
    defer b.deinit();
    try fixture.build(a, f, &b);
    var out: std.ArrayList(bool) = .empty;
    for (probes) |p| for (probes) |q| {
        const np = b.nets.netOf(try polyAt(&b, p.layers, p.at));
        const nq = b.nets.netOf(try polyAt(&b, q.layers, q.at));
        try out.append(a, np == nq);
    };
    return out.items;
}

/// `f`'s layout with `plan`'s edits for the gate at (500, 500) applied:
/// additions as rectangles, removals cut out of the rectangles they cross.
fn repaired(a: Allocator, f: *const Fixture, plan: anytype) !?Layout {
    var b: fixture.Built = .{};
    defer b.deinit();
    try fixture.build(a, f, &b);
    var scratch: check.erc.scratch.Scratch = .{};
    defer scratch.deinit(testing.allocator);
    var delta: repair.Delta = .{};
    defer delta.deinit(testing.allocator);
    const gate = try polyAt(&b, &.{"gate"}, .{ 500, 500 });
    if (!try plan.into(&b, gate, &scratch, &delta)) return null;
    var l: Layout = .{};
    for (f.layout.shapes.items) |s| try l.shapes.append(a, s);
    for (delta.layer.items, delta.box.items, delta.op.items) |id, box, op| {
        const name = try a.dupe(u8, b.strings.resolve(b.cd.deck.layers.name(id)));
        if (op == .add) {
            try l.rect(a, name, box.xlo, box.ylo, box.xhi, box.yhi);
            continue;
        }
        var kept: Layout = .{};
        for (l.shapes.items) |s| {
            const hit = std.mem.eql(u8, s.layer, name) and s.xs.len == 4 and
                @max(s.xs[0], s.xs[2]) > box.xlo and @min(s.xs[0], s.xs[2]) < box.xhi and
                @max(s.ys[0], s.ys[2]) > box.ylo and @min(s.ys[0], s.ys[2]) < box.yhi;
            if (!hit) {
                try kept.shapes.append(a, s);
                continue;
            }
            const xlo = @min(s.xs[0], s.xs[2]);
            const xhi = @max(s.xs[0], s.xs[2]);
            const ylo = @min(s.ys[0], s.ys[2]);
            const yhi = @max(s.ys[0], s.ys[2]);
            // The rectangle less the box: left, right, then the middle
            // column's bottom and top.
            if (xlo < box.xlo) try kept.rect(a, name, xlo, ylo, box.xlo, yhi);
            if (box.xhi < xhi) try kept.rect(a, name, box.xhi, ylo, xhi, yhi);
            const mx: [2]i64 = .{ @max(xlo, box.xlo), @min(xhi, box.xhi) };
            if (ylo < box.ylo) try kept.rect(a, name, mx[0], ylo, mx[1], box.ylo);
            if (box.yhi < yhi) try kept.rect(a, name, mx[0], box.yhi, mx[1], yhi);
        }
        l.shapes = kept.shapes;
    }
    return l;
}

/// The findings of rule `id` in `deck` over `l`.
fn findings(a: Allocator, deck: []const u8, l: Layout) !usize {
    const f: Fixture = .{ .name = "erc/antenna_repair", .deck = deck, .layout = l };
    const ran = try fixture.run(a, &f);
    return ran.findings.len;
}

/// Plans `plan` on `original` under `deck`, applies it, and checks: one
/// finding before, none after, and the probes joined as before.
fn repairsClean(a: Allocator, deck: []const u8, original: Layout, plan: anytype, probes: []const Probe) !void {
    const before: Fixture = .{ .name = "erc/antenna_repair/before", .deck = deck, .layout = original };
    try testing.expectEqual(@as(usize, 1), try findings(a, deck, original));
    const l = (try repaired(a, &before, plan)) orelse return error.TestNoRepairPlanned;
    try testing.expectEqual(@as(usize, 0), try findings(a, deck, l));
    const after: Fixture = .{ .name = "erc/antenna_repair/after", .deck = deck, .layout = l };
    try testing.expectEqualSlices(bool, try joins(a, &before, probes), try joins(a, &after, probes));
}

// Oracle: the metamorphic relation (the row re-run on the repaired layout
// is clean: met1 left on the gate's side is 900 x 400 nm, 0.36 against
// 10) and connectivity equality on the probes (the far end still joins
// the gate, the other net still does not).
test "a jumper or a layer hop planned for an antenna finding clears it and keeps every net" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck = try pa.antennaDeck(a, par_met1);
    try repairsClean(a, deck, try longWire(a), JumperPlan{ .hop = false }, &wire_probes);
    try repairsClean(a, deck, try longWire(a), JumperPlan{ .hop = true }, &wire_probes);
}

// Oracle: the metamorphic relation on the ERC-A15 hint: the hinted 1 µm²
// (tests/check/erc/antenna_hints.zig, gate_plus_diode 1 against 7) drawn
// as the planned diode clears the gate; the probes keep their nets.
test "a diode planned at the hinted area clears its finding and keeps every net" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck = try pa.antennaDeck(a, "rule ae antenna_electrical(gate, met1, met2; max_ratio: 7, sidewall: none, cut_factor: 1, diode: diff, diode_credit: 0, diode_bonus: 0, area_minus_diode: 0, gate_plus_diode: 1, diode_reduce: none, diode_max_ratio: none, exempt: none)");
    var l = try pa.gateStub(a, "gate");
    for ([_][]const u8{ "met1", "via1", "met2", "met1" }, [_]pa.Rect{
        .{ 0, 1600, 4000, 2600 },
        .{ 3000, 2000, 3200, 2200 },
        .{ 3000, 2000, 13_000, 3000 },
        .{ 0, 5000, 5000, 5400 },
    }) |layer, r| try pa.rect(a, &l, layer, r);
    // The row's own hint, as a caller reads it from the report.
    const ran = try fixture.run(a, &.{ .name = "erc/antenna_repair/hint", .deck = deck, .layout = l });
    const fix = ran.findings[0].fix orelse return error.TestNoHint;
    try testing.expectEqual(@as(i128, 1_000_000), fix.raw);
    try repairsClean(a, deck, l, DiodePlan{ .area = fix.raw }, &diode_probes);
}

// Oracle: the planner's contract: a jumper whose bridge would land on a
// met2 shape (another net's) is not planned, so it cannot short two nets.
test "a jumper with no room on the layer above is not planned" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var l = try longWire(a);
    try pa.rect(a, &l, "met2", .{ 0, 1000, 3000, 3000 });
    const f: Fixture = .{ .name = "erc/antenna_repair/blocked", .deck = try pa.antennaDeck(a, par_met1), .layout = l };
    try testing.expect(try repaired(a, &f, JumperPlan{ .hop = false }) == null);
}
