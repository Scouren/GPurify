//! Devices a deck filters out of the comparison (report id L27): `lvs
//! filter` as an open or a short, per side, and `lvs filter_unused`'s
//! path-to-pad options `k` and `p`, its repeat `q`, and its reference side.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const StrId = geom.StrId;
const ingest = @import("ingest");
const deck = ingest.deck;
const DeviceKind = deck.DeviceKind;
const LvsControls = deck.LvsControls;
const UnusedFilter = deck.UnusedFilter;
const check = @import("check");
const lvs = check.lvs;
const Graph = lvs.Graph;
const TerminalRole = check.topology.TerminalRole;
const Rng = @import("testgen").Rng;
const common = @import("common.zig");
const id = common.id;
const nch = common.nch;
const res = common.res;
const T = common.T;
const gpa = testing.allocator;

const cap = id(40);

const supply_name = id(42);

// ---- private ----

fn verdictOf(layout: *const Graph, reference: *const Graph, controls: *const LvsControls) !bool {
    var r = try common.compareWith(layout, reference, .{}, controls);
    defer r.deinit(gpa);
    return r.verdict == .match;
}

/// Two transistors in a chain between ports 0 and 3, gate port 4: the
/// first on 0..1, the second on `second_source`..3. With `bridge`, a
/// resistor joins 1 and 2; with `decap`, a capacitor sits on 3 and 4.
fn pair(nets: u32, second_source: u32, bridge: bool, decap: bool) !Graph {
    var b = common.GraphBuilder.init(nets);
    defer b.deinit();
    for ([_]u32{ 0, 3, 4 }) |p| try b.port(p);
    _ = try b.device(.mos, nch, &.{ .{ .gate, 4 }, .{ .source, 0 }, .{ .drain, 1 } });
    if (bridge) _ = try b.device(.resistor, res, &.{ .{ .{ .pin = 0 }, 1 }, .{ .{ .pin = 1 }, 2 } });
    _ = try b.device(.mos, nch, &.{ .{ .gate, 4 }, .{ .source, second_source }, .{ .drain, 3 } });
    if (decap) _ = try b.device(.capacitor, cap, &.{ .{ .{ .pin = 0 }, 3 }, .{ .{ .pin = 1 }, 4 } });
    return b.finish();
}

/// Whether a terminal of `role` on a `kind` carries direct current: the
/// definition, restated (docs/src/reference/deck/lvs-controls.md).
fn conducting(kind: DeviceKind, role: TerminalRole) bool {
    return switch (role) {
        .source, .drain => kind == .mos,
        .emitter, .collector => kind == .bjt,
        .pin => |p| p <= 1 and (kind == .resistor or kind == .inductor or kind == .diode),
        .gate, .bulk, .base => false,
    };
}

/// The rows `k`, `p` and `u` (with `q`, repeated) keep, by breadth-first
/// search over the live devices: the oracle, sharing no code with the
/// filter. Pads are ports and nets named `supply_name`.
fn keptRows(g: *const Graph, options: []const UnusedFilter, out: *std.ArrayList(u32)) !void {
    const n = g.deviceCount();
    const nets = g.netCount();
    const alive = try gpa.alloc(bool, n);
    defer gpa.free(alive);
    @memset(alive, true);
    const reach = try gpa.alloc(bool, nets);
    defer gpa.free(reach);
    var queue: std.ArrayList(u32) = .empty;
    defer queue.deinit(gpa);
    const again = std.mem.indexOfScalar(UnusedFilter, options, .q) != null;
    var round: usize = 0;
    while (round <= n) : (round += 1) {
        @memset(reach, false);
        queue.clearRetainingCapacity();
        for (0..nets) |net| {
            const port = std.mem.indexOfScalar(u32, g.port_net.items, @intCast(net)) != null;
            if (port or g.net_name.items[net] == supply_name) {
                reach[net] = true;
                try queue.append(gpa, @intCast(net));
            }
        }
        while (queue.pop()) |net| {
            for (0..n) |d| {
                if (!alive[d]) continue;
                const t = g.terminalsOf(@intCast(d));
                const touches = for (t.nets, t.roles) |x, r| (if (x == net and conducting(g.device_kind.items[d], r)) break true) else false;
                if (!touches) continue;
                for (t.nets, t.roles) |x, r| if (x != lvs.graph.no_net and conducting(g.device_kind.items[d], r) and !reach[x]) {
                    reach[x] = true;
                    try queue.append(gpa, x);
                };
            }
        }
        var dropped = false;
        const was = try gpa.dupe(bool, alive);
        defer gpa.free(was);
        for (0..n) |d| {
            if (!was[d]) continue;
            const t = g.terminalsOf(@intCast(d));
            const kind = g.device_kind.items[d];
            var hit = false;
            for (options) |o| switch (o) {
                .k => hit = hit or (kind != .cell and for (t.nets) |x| (if (x != lvs.graph.no_net and reach[x]) break false) else true),
                .p => if (kind == .mos) for (t.nets, t.roles) |x, r| if (r == .gate) {
                    hit = hit or x == lvs.graph.no_net or !reach[x];
                    break;
                },
                .u => if (kind == .mos) {
                    var ends: u32 = 0;
                    for (t.nets, t.roles) |x, r| if ((r == .source or r == .drain) and floating(g, was, x)) {
                        ends += 1;
                    };
                    hit = hit or ends == 2;
                },
                else => {},
            };
            if (hit) {
                alive[d] = false;
                dropped = true;
            }
        }
        if (!dropped or !again) break;
    }
    out.clearRetainingCapacity();
    for (alive, 0..) |a, d| if (a) try out.append(gpa, @intCast(d));
}

/// A net that is no port and holds exactly one live terminal.
fn floating(g: *const Graph, alive: []const bool, net: u32) bool {
    if (net == lvs.graph.no_net) return true;
    if (std.mem.indexOfScalar(u32, g.port_net.items, net) != null) return false;
    var count: u32 = 0;
    for (g.terminalsOn(net).devices) |d| count += @intFromBool(alive[d]);
    return count == 1;
}

/// A random graph of transistors, resistors and capacitors over `nets`
/// nets, ports among the first three, net 3 the supply.
fn randomCircuit(rng: *Rng, devices: u32, nets: u32) !Graph {
    var b = common.GraphBuilder.init(nets);
    defer b.deinit();
    try b.port(0);
    if (rng.below(2) == 0) try b.port(1);
    try b.nameNet(3, supply_name);
    for (0..devices) |_| {
        const pick = rng.below(4);
        const x: u32 = @intCast(rng.below(nets));
        const y: u32 = @intCast(rng.below(nets));
        const z: u32 = @intCast(rng.below(nets));
        switch (pick) {
            0, 1 => _ = try b.device(.mos, nch, &.{ .{ .gate, x }, .{ .source, y }, .{ .drain, z } }),
            2 => _ = try b.device(.resistor, res, &.{ .{ .{ .pin = 0 }, x }, .{ .{ .pin = 1 }, y } }),
            else => _ = try b.device(.capacitor, cap, &.{ .{ .{ .pin = 0 }, x }, .{ .{ .pin = 1 }, y } }),
        }
    }
    return b.finish();
}

// ---- tests ----

test "lvs filter open leaves a model out on the sides it names" {
    // Oracle: construct-from-answer: the layout's decap is the only
    // difference from the reference, so leaving it out on the layout (or
    // both sides) matches and leaving it out on the reference alone does not.
    var layout = try pair(5, 1, false, true);
    defer layout.deinit(gpa);
    var reference = try pair(5, 1, false, false);
    defer reference.deinit(gpa);
    try testing.expect(!try verdictOf(&layout, &reference, &.{}));
    for ([_]struct { deck.FilterSides, bool }{ .{ .both, true }, .{ .layout, true }, .{ .reference, false } }) |row| {
        const controls: LvsControls = .{ .filter = &.{.{ .target = .{ .model = cap }, .as = .open, .sides = row[0] }} };
        try testing.expectEqual(row[1], try verdictOf(&layout, &reference, &controls));
    }
    // A kind row covers the model too.
    const kind: LvsControls = .{ .filter = &.{.{ .target = .{ .kind = .capacitor }, .as = .open, .sides = .both }} };
    try testing.expect(try verdictOf(&layout, &reference, &kind));
}

test "lvs filter short joins a device's ends into one net" {
    // Oracle: construct-from-answer: a resistor bridging nets 1 and 2 shorted
    // is the same circuit with 1 and 2 one net. Either side may carry the
    // resistor; the traced rows of the side it left skip its row.
    var bridged = try pair(5, 2, true, false);
    defer bridged.deinit(gpa);
    var joined = try pair(5, 1, false, false);
    defer joined.deinit(gpa);
    try testing.expect(!try verdictOf(&bridged, &joined, &.{}));
    const short: LvsControls = .{ .filter = &.{.{ .target = .{ .kind = .resistor }, .as = .short, .sides = .both }} };
    try testing.expect(try verdictOf(&bridged, &joined, &short));
    try testing.expect(try verdictOf(&joined, &bridged, &short));
    const open: LvsControls = .{ .filter = &.{.{ .target = .{ .kind = .resistor }, .as = .open, .sides = .both }} };
    try testing.expect(!try verdictOf(&bridged, &joined, &open));
    var r = try common.compareWith(&bridged, &joined, .{}, &short);
    defer r.deinit(gpa);
    var rows: std.ArrayList(u32) = .empty;
    defer rows.deinit(gpa);
    for (0..r.layout_row_start.items.len - 1) |d| try rows.appendSlice(gpa, r.layoutRowsOf(@intCast(d)));
    std.mem.sort(u32, rows.items, {}, std.sort.asc(u32));
    try testing.expectEqualSlices(u32, &.{ 0, 2 }, rows.items);
}

test "filter_unused k, p and q keep what a breadth-first search reaches" {
    // Oracle: a reference implementation (`keptRows`): breadth-first search
    // from the pads over conducting terminals, re-run on the survivors
    // under `q`, against the filter's union-find, on random circuits.
    var rng = Rng.init(0x27);
    const option_sets = [_][]const UnusedFilter{ &.{.k}, &.{.p}, &.{ .k, .p }, &.{ .p, .q }, &.{ .u, .q }, &.{ .k, .p, .u, .q } };
    var want: std.ArrayList(u32) = .empty;
    defer want.deinit(gpa);
    var kept: std.ArrayList(u32) = .empty;
    defer kept.deinit(gpa);
    var trials: u32 = 0;
    while (trials < 300) : (trials += 1) {
        var g = try randomCircuit(&rng, 2 + @as(u32, @intCast(rng.below(6))), 4 + @as(u32, @intCast(rng.below(5))));
        defer g.deinit(gpa);
        for (option_sets) |options| {
            try keptRows(&g, options, &want);
            var work = try g.clone(gpa);
            defer work.deinit(gpa);
            const controls: LvsControls = .{ .supply = &.{supply_name} };
            const dropped = try lvs.retain.filterUnusedBy(gpa, &work, &controls, options, &kept);
            if (!dropped) {
                kept.clearRetainingCapacity();
                for (0..g.deviceCount()) |d| try kept.append(gpa, @intCast(d));
            }
            try testing.expectEqualSlices(u32, want.items, kept.items);
        }
    }
}

test "q repeats until a cascade of unreached gates is gone" {
    // Oracle: the definition, by hand: a transistor gated by floating net 5
    // carries port 0 to net 1; a second, gated by net 1, sits on 2..3. `p`
    // alone drops the first only; with `q` the second's gate no longer
    // reaches a pad and it goes too.
    var b = common.GraphBuilder.init(6);
    defer b.deinit();
    try b.port(0);
    try b.port(3);
    _ = try b.device(.mos, nch, &.{ .{ .gate, 5 }, .{ .source, 0 }, .{ .drain, 1 } });
    _ = try b.device(.mos, nch, &.{ .{ .gate, 1 }, .{ .source, 2 }, .{ .drain, 3 } });
    var g = try b.finish();
    defer g.deinit(gpa);
    var kept: std.ArrayList(u32) = .empty;
    defer kept.deinit(gpa);
    for ([_]struct { []const UnusedFilter, []const u32 }{ .{ &.{.p}, &.{1} }, .{ &.{ .p, .q }, &.{} } }) |row| {
        var work = try g.clone(gpa);
        defer work.deinit(gpa);
        try testing.expect(try lvs.retain.filterUnusedBy(gpa, &work, &.{}, row[0], &kept));
        try testing.expectEqualSlices(u32, row[1], kept.items);
    }
}

test "filter_unused on the reference side filters the reference" {
    // Oracle: construct-from-answer: the reference's extra transistor has
    // both ends floating; `u` on the reference leaves it out and the two
    // match; `u` on the layout alone does not touch it.
    var layout = try pair(5, 1, false, false);
    defer layout.deinit(gpa);
    var b = common.GraphBuilder.init(7);
    defer b.deinit();
    for ([_]u32{ 0, 3, 4 }) |p| try b.port(p);
    _ = try b.device(.mos, nch, &.{ .{ .gate, 4 }, .{ .source, 0 }, .{ .drain, 1 } });
    _ = try b.device(.mos, nch, &.{ .{ .gate, 4 }, .{ .source, 1 }, .{ .drain, 3 } });
    _ = try b.device(.mos, nch, &.{ .{ .gate, 4 }, .{ .source, 5 }, .{ .drain, 6 } });
    var reference = try b.finish();
    defer reference.deinit(gpa);
    try testing.expect(!try verdictOf(&layout, &reference, &.{ .filter_unused = &.{.u} }));
    try testing.expect(try verdictOf(&layout, &reference, &.{ .filter_unused_reference = &.{.u} }));
}
