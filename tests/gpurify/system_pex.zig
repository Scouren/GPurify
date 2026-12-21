//! A multi-die assembly's parasitics (catalog PEX-015, `gpurify system
//! --format spef|dspf`): two dies, each a met1 wire to a bump, bonded face
//! to face, read through the real readers and joined by
//! `gpurify.system.checkSystem` with a `Pex` request.
//!
//! - The joined net is each die's own network, as the die alone extracts
//!   it, with the bond's interface between the two: its ground capacitance
//!   the dies' and the bond's summed, and the resistance from one die's
//!   label to the other's the two dies' and the bond's in series (an
//!   effective resistance solved here on the network's Laplacian).
//! - Neither the dies' order in the system file nor a die drawn mirrored
//!   and placed mirrored changes a value (a metamorphic relation).
//! - A bond whose bumps meet and whose interface the file does not state
//!   is refused, never priced at zero.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const ParasiticNetwork = gpurify.foreign.ParasiticNetwork;
const NodeId = gpurify.foreign.NodeId;
const harness = @import("harness.zig");
const Layout = harness.Layout;

/// Every die's deck: a met1 wire reaching a bump through one cut, each
/// with its own extraction row.
const deck =
    \\grid 1nm
    \\layer met1 = gds(1, 0)
    \\layer met1_label = gds(1, 5)
    \\layer vbump = gds(2, 0)
    \\layer bump = gds(3, 0)
    \\connect conductors [met1, bump]
    \\connect via vbump [met1, bump]
    \\connect label met1_label names met1
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 10aF/um2 fringe_cap 2aF/um
    \\pex vbump thickness 500nm height 1100nm sheet 0.5ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
    \\pex bump thickness 2000nm height 1600nm sheet 0.01ohm dielectric 3.9 area_cap 5aF/um2 fringe_cap 0aF/um
    \\extraction rcc coupling_halo 10
    \\lvs tolerance default relative 2%
    \\
;

/// The bond's interface: one micro-bump, ohms and femtofarads.
const bond_ohm = 0.025;
const bond_ff = 12.5;

/// One die as the system file states it.
const Die = struct { name: []const u8, label: []const u8, mirror: bool };

/// One net of an assembly: its nodes (`first`, `count`), its port node
/// as an index among them, and its ground capacitance.
const Net = struct { first: u32, count: u32, pin: u32, ground_ff: f64 };

// ---- private ----

/// A die: a 10 × 1 µm met1 wire labelled at its left end, a 1 µm cut and
/// a 2 µm bump at its right; drawn reflected in x when `mirror`, which
/// the system's `mirror` undoes.
fn dieLayout(arena: Allocator, label: []const u8, mirror: bool) !Layout {
    const s: i64 = if (mirror) -1 else 1;
    var l: Layout = .{};
    try l.rect(arena, "met1", 0, @min(0, s * 1000), 10_000, @max(0, s * 1000));
    try l.rect(arena, "vbump", 9000, @min(0, s * 1000), 10_000, @max(0, s * 1000));
    try l.rect(arena, "bump", 8500, @min(s * -500, s * 1500), 10_500, @max(s * -500, s * 1500));
    try l.label(arena, "met1_label", 500, s * 500, label);
    return l;
}

/// The system netlist: each die a cell with its one port, joined at the top.
fn netlist(arena: Allocator, dies: []const Die) ![]const u8 {
    var text: std.Io.Writer.Allocating = .init(arena);
    for (dies) |d| try text.writer.print(".subckt c{s} {s}\n.ends\n", .{ d.name, d.label });
    try text.writer.writeAll(".subckt top\n");
    for (dies) |d| try text.writer.print("{s} n c{s}\n", .{ d.name, d.name });
    try text.writer.writeAll(".ends\n");
    return text.written();
}

/// The system file: every die at the origin, bump faces bonded when there
/// are two, with the interface values when `interface`.
fn systemJson(arena: Allocator, dies: []const Die, interface: bool) ![]const u8 {
    var text: std.Io.Writer.Allocating = .init(arena);
    try text.writer.writeAll("{ \"dies\": [");
    for (dies, 0..) |d, i| try text.writer.print("{s}{{ \"name\": \"{s}\", \"layout\": \"{s}.gds\", \"deck\": \"d.deck\", \"mirror\": {s} }}", .{ if (i == 0) "" else ", ", d.name, d.name, if (d.mirror) "true" else "false" });
    try text.writer.writeAll("]");
    if (dies.len == 2) {
        try text.writer.print(", \"bonds\": [{{ \"a\": {{ \"die\": \"{s}\", \"layer\": \"bump\" }}, \"b\": {{ \"die\": \"{s}\", \"layer\": \"bump\" }}", .{ dies[0].name, dies[1].name });
        if (interface) try text.writer.print(", \"resistance_ohm\": {d}, \"capacitance_ff\": {d}", .{ bond_ohm, bond_ff });
        try text.writer.writeAll(" }]");
    }
    try text.writer.writeAll(" }");
    return text.written();
}

/// The assembly's parasitics, or the refusal's reason in `why`.
fn assembled(arena: Allocator, dies: []const Die, interface: bool, out: *gpurify.system.pex.Assembly, strings: *geom.StrTable, why: *[]const u8) !void {
    const read = try arena.alloc(gpurify.Die, dies.len);
    for (dies, read) |d, *r| {
        var load_diag: gpurify.LoadDiagnostic = .{};
        const layout = try dieLayout(arena, d.label, d.mirror);
        r.* = try gpurify.readDie(arena, try harness.written(arena, deck, &layout), deck, "d.deck", strings, &load_diag);
    }
    const intents = try arena.alloc(?ingest.intent.DesignIntent, dies.len);
    @memset(intents, null);
    var system_diag: ingest.system.Diagnostic = .{};
    const spec = try ingest.system.parseSystem(arena, try systemJson(arena, dies, interface), "", &system_diag);
    const models = try gpurify.system.allModels(arena, read);
    var netlist_diag: ingest.netlist.Diagnostic = .{};
    const reference = try gpurify.reference.readReferenceText(arena, try netlist(arena, dies), false, &models, strings, &netlist_diag);
    var outputs: gpurify.Outputs = .{};
    var diag: gpurify.system.Diagnostic = .{};
    _ = gpurify.system.checkSystem(testing.allocator, arena, &spec, read, intents, &reference, strings, .{ .device = .cpu, .out = out }, &outputs, &diag) catch |err| {
        why.* = diag.why;
        return err;
    };
}

/// The net named `name` in `a`.
fn netNamed(a: *const gpurify.system.pex.Assembly, strings: *const geom.StrTable, name: []const u8) !Net {
    const net = @backingInt(a.ports.netOf(strings.get(name) orelse return error.TestUnexpectedResult) orelse return error.TestUnexpectedResult);
    const n = &a.network;
    const first = @backingInt(n.firstNode(net) orelse return error.TestUnexpectedResult);
    var count: u32 = 0;
    for (n.node_net.items) |x| count += @intFromBool(x == net);
    var ground: f64 = 0;
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, value| {
        if (kind == .ground_cap and to == .ground and n.node_net.items[@backingInt(from)] == net) ground += value;
    }
    return .{ .first = first, .count = count, .pin = @backingInt(a.pin_node[net]) - first, .ground_ff = ground };
}

/// One die alone, as a system of that die: its net and the resistance
/// from its label to the node a bond attaches to, its net's first.
fn alone(arena: Allocator, d: Die) !struct { Net, f64 } {
    var strings: geom.StrTable = .empty;
    var a: gpurify.system.pex.Assembly = .{};
    var why: []const u8 = "";
    try assembled(arena, &.{d}, true, &a, &strings, &why);
    const net = try netNamed(&a, &strings, try std.fmt.allocPrint(arena, "{s}.{s}", .{ d.name, d.label }));
    return .{ net, try effective(arena, &a.network, net, .{ net.pin, 0 }) };
}

/// The effective resistance between `ends`, indices among `net`'s nodes,
/// on its resistances: the Laplacian, `ends[1]` grounded, solved for a
/// unit current into `ends[0]` by Gaussian elimination with partial
/// pivoting.
fn effective(arena: Allocator, n: *const ParasiticNetwork, net: Net, ends: [2]u32) !f64 {
    if (ends[0] == ends[1]) return 0;
    const first = net.first;
    const count: usize = net.count;
    const lap = try arena.alloc(f64, count * count);
    @memset(lap, 0);
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, value| {
        if (kind != .resistance) continue;
        const i = @backingInt(from) - first;
        const j = @backingInt(to) - first;
        if (i >= count or j >= count) continue;
        const g = 1.0 / value;
        lap[i * count + i] += g;
        lap[j * count + j] += g;
        lap[i * count + j] -= g;
        lap[j * count + i] -= g;
    }
    const ground = ends[1];
    const rhs = try arena.alloc(f64, count);
    @memset(rhs, 0);
    rhs[ends[0]] = 1;
    // Grounding a node: its row and column become the identity's.
    for (0..count) |k| {
        lap[ground * count + k] = 0;
        lap[k * count + ground] = 0;
    }
    lap[ground * count + ground] = 1;
    rhs[ground] = 0;
    for (0..count) |col| {
        var pivot = col;
        for (col + 1..count) |r| if (@abs(lap[r * count + col]) > @abs(lap[pivot * count + col])) {
            pivot = r;
        };
        for (0..count) |k| std.mem.swap(f64, &lap[col * count + k], &lap[pivot * count + k]);
        std.mem.swap(f64, &rhs[col], &rhs[pivot]);
        for (col + 1..count) |r| {
            const f = lap[r * count + col] / lap[col * count + col];
            for (col..count) |k| lap[r * count + k] -= f * lap[col * count + k];
            rhs[r] -= f * rhs[col];
        }
    }
    const x = try arena.alloc(f64, count);
    var row = count;
    while (row > 0) {
        row -= 1;
        var s = rhs[row];
        for (row + 1..count) |k| s -= lap[row * count + k] * x[k];
        x[row] = s / lap[row * count + row];
    }
    return x[ends[0]];
}

// ---- tests ----

test "a bonded pair is each die's network joined by the bond's interface" {
    // Oracle: a reference composition and a circuit law. Each die alone,
    // a system of one die, gives its net's nodes, ground capacitance and
    // label-to-bump resistance (solved on its Laplacian); bonded, the one
    // joined net holds both dies' nodes, die A's then die B's in each
    // one's own order, the ground capacitance is the two dies' and the
    // bond's 12.5 fF, and label to label is A's, the bond's 0.025 Ω and
    // B's in series. Its port is die A's label, the lowest named member.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dies = [2]Die{ .{ .name = "XA", .label = "x", .mirror = false }, .{ .name = "XB", .label = "y", .mirror = false } };
    const one, const r_one = try alone(a, dies[0]);
    const two, const r_two = try alone(a, dies[1]);
    var strings: geom.StrTable = .empty;
    var pair: gpurify.system.pex.Assembly = .{};
    var why: []const u8 = "";
    try assembled(a, &dies, true, &pair, &strings, &why);
    const joined = try netNamed(&pair, &strings, "XA.x");
    // One name per joined net: die B's label is a member, not a name.
    try testing.expectEqual(null, pair.ports.netOf(strings.get("XB.y").?));
    try testing.expectEqual(one.count + two.count, joined.count);
    try testing.expectEqual(one.pin, joined.pin);
    const ground = one.ground_ff + two.ground_ff + bond_ff;
    try testing.expectApproxEqRel(ground, joined.ground_ff, 1e-12);
    const series = r_one + bond_ohm + r_two;
    const r = try effective(a, &pair.network, joined, .{ joined.pin, one.count + two.pin });
    try testing.expectApproxEqRel(series, r, 1e-9);
    // Every net of the assembly is named: the writers name every node.
    for (pair.network.node_net.items) |net| try testing.expect(pair.ports.nameOf(@fromBackingInt(net)) != null);
}

test "die order and a mirrored die change no value of the joined net" {
    // Oracle: a metamorphic relation. The same placed geometry, written
    // with the dies in the other order, or with die B drawn reflected in x
    // and placed with `mirror`, joins the same circuit: the same node
    // count, ground capacitance, and label-to-label resistance. The name
    // follows the lowest named member, so it follows the order.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const xa: Die = .{ .name = "XA", .label = "x", .mirror = false };
    const xb: Die = .{ .name = "XB", .label = "y", .mirror = false };
    const xb_flipped: Die = .{ .name = "XB", .label = "y", .mirror = true };
    var values: [3][3]f64 = undefined;
    for ([_][2]Die{ .{ xa, xb }, .{ xb, xa }, .{ xa, xb_flipped } }, &values) |dies, *v| {
        var strings: geom.StrTable = .empty;
        var pair: gpurify.system.pex.Assembly = .{};
        var why: []const u8 = "";
        try assembled(a, &dies, true, &pair, &strings, &why);
        const name = try std.fmt.allocPrint(a, "{s}.{s}", .{ dies[0].name, dies[0].label });
        const net = try netNamed(&pair, &strings, name);
        // The other die's label: its port node, past the first die's nodes.
        const first_die, _ = try alone(a, dies[0]);
        const second_die, _ = try alone(a, dies[1]);
        v.* = .{ @floatFromInt(net.count), net.ground_ff, try effective(a, &pair.network, net, .{ net.pin, first_die.count + second_die.pin }) };
    }
    for (values[1..]) |v| for (values[0], v) |want, got| try testing.expectApproxEqRel(want, got, 1e-9);
}

test "a bond with bumps and no interface values is refused" {
    // Oracle: the contract of `system.pex.extractInto`: a bond's
    // interface is never priced at zero; the refusal names the bond.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dies = [2]Die{ .{ .name = "XA", .label = "x", .mirror = false }, .{ .name = "XB", .label = "y", .mirror = false } };
    var strings: geom.StrTable = .empty;
    var pair: gpurify.system.pex.Assembly = .{};
    var why: []const u8 = "";
    try testing.expectError(error.Assembly, assembled(a, &dies, false, &pair, &strings, &why));
    try testing.expect(std.mem.indexOf(u8, why, "the bond of die XA to die XB states no resistance_ohm and capacitance_ff") != null);
}
