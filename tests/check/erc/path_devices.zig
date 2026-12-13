//! The path kinds' conducting devices per row (catalog ERC-H3, ERC-G9) and
//! the weighed fanout (ERC-H4), on drawn circuits. `gate_path` and
//! `supply_path` rows that list `through` device kinds, a `min_width`, and
//! model pin pairs, on random circuits of MOS, diodes, resistors and
//! capacitors, against a breadth-first search this file runs over its own
//! list of the parts it drew; then hand-derived cases: a diode joining a
//! path, and a net's gate area and per-model load.
//!
//! The nets: VDD (power), VSS (ground) and N2.. (signals), each a labelled
//! met2 track. A part is one column: two diffusions, a marker `w` tall,
//! and met1 risers to its nets' tracks.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const fixture = @import("fixture.zig");
const Fixture = fixture.Fixture;
const Expect = fixture.Expect;
const pc = @import("ported_circuit.zig");
const drawn_ = @import("drawn.zig");
const process = drawn_.process;
const Part = drawn_.Part;
const Kind = drawn_.Kind;
const draw = drawn_.draw;
const netAt = drawn_.netAt;
const railIntent = drawn_.railIntent;
const gpa = testing.allocator;

/// One row as the oracle reads it: which kinds conduct, which models'
/// terminal pairs, the least width, and the row's own settings.
const Rule = struct {
    id: []const u8,
    text: []const u8,
    gate: bool,
    ground: bool = true,
    both: bool = true,
    max: u32 = 0,
    kinds: []const Kind,
    pins: []const struct { Kind, [2]u8 } = &.{},
    min_width: i64 = 0,
};

const rules = [_]Rule{
    .{ .id = "gp_default", .text = "gate_path(; ground: true, max_devices: 1)", .gate = true, .max = 1, .kinds = &.{ .nfet, .pfet, .res } },
    .{ .id = "gp_diode", .text = "gate_path(; ground: true, max_devices: 1, through: [\"mos\", \"resistor\", \"diode\"], min_width: none, pin_models: none, pin_pairs: none)", .gate = true, .max = 1, .kinds = &.{ .nfet, .pfet, .res, .diode } },
    .{ .id = "gp_wide", .text = "gate_path(; ground: false, max_devices: 2, through: [\"mos\", \"capacitor\"], min_width: 500nm, pin_models: [\"rs\"], pin_pairs: [0, 1])", .gate = true, .ground = false, .max = 2, .kinds = &.{ .nfet, .pfet, .cap }, .pins = &.{.{ .res, .{ 0, 1 } }}, .min_width = 500 },
    .{ .id = "sp_default", .text = "supply_path(; both: true, labels_are_ports: false)", .gate = false, .kinds = &.{ .nfet, .pfet, .res } },
    .{ .id = "sp_all", .text = "supply_path(; both: true, labels_are_ports: false, through: [\"mos\", \"resistor\", \"diode\", \"capacitor\"], min_width: none, pin_models: none, pin_pairs: none)", .gate = false, .kinds = &.{ .nfet, .pfet, .res, .diode, .cap } },
    .{ .id = "sp_wide", .text = "supply_path(; both: false, labels_are_ports: false, through: [\"resistor\"], min_width: 500nm, pin_models: [\"nfet\"], pin_pairs: [1, 2])", .gate = false, .both = false, .kinds = &.{.res}, .pins = &.{.{ .nfet, .{ 1, 2 } }}, .min_width = 500 },
};

// ---- private ----

/// The two nets part `p` joins under `rule`, or null: a listed kind's
/// conducting pair, else a listed model's pin pair (terminal 0 a MOS's
/// gate, 1 its source, 2 its drain; a two-pin device's pins 0 and 1).
/// With a `min_width`, a part with no `w` (the recogniser measures one on
/// MOS and resistors only) joins nothing.
fn joins(rule: Rule, p: Part) ?[2]usize {
    const sized = p.kind.isMos() or p.kind == .res;
    if (rule.min_width > 0 and (!sized or p.w < rule.min_width)) return null;
    for (rule.kinds) |k| if (k == p.kind) return .{ p.a, p.b };
    const terminals: []const usize = if (p.kind.isMos()) &.{ p.g, p.a, p.b } else &.{ p.a, p.b };
    for (rule.pins) |pin| if (pin[0] == p.kind) return .{ terminals[pin[1][0]], terminals[pin[1][1]] };
    return null;
}

/// What `rule` must report on `parts` over `n` nets (0 VDD power, 1 VSS
/// ground), as sorted `name:measured` strings, and its examined count.
/// `gate_path`: per MOS gate net, the fewest parts on a path to the asked
/// rail (supplies pass), 0 when none, listed past `max`. `supply_path`: per
/// non-supply net on a part, the rails a path reaches without entering a
/// supply, listed when fewer than needed.
fn expected(arena: Allocator, rule: Rule, parts: []const Part, labels: []const []const u8) !struct { []const []const u8, u64 } {
    const n = labels.len;
    var out: std.ArrayList([]const u8) = .empty;
    if (rule.gate) {
        const target: usize = if (rule.ground) 1 else 0;
        const dist = try arena.alloc(?u32, n);
        @memset(dist, null);
        dist[target] = 0;
        // Bellman-Ford over the parts: n rounds settle every shortest path.
        for (0..n) |_| for (parts) |p| {
            const e = joins(rule, p) orelse continue;
            for ([2][2]usize{ e, .{ e[1], e[0] } }) |ft| if (dist[ft[0]]) |d| {
                if (dist[ft[1]] == null or dist[ft[1]].? > d + 1) dist[ft[1]] = d + 1;
            };
        };
        const gate = try arena.alloc(bool, n);
        @memset(gate, false);
        for (parts) |p| if (p.kind.isMos()) {
            gate[p.g] = true;
        };
        var examined: u64 = 0;
        for (0..n) |net| if (gate[net]) {
            examined += 1;
            const d = dist[net] orelse {
                try out.append(arena, try std.fmt.allocPrint(arena, "{s}:0", .{labels[net]}));
                continue;
            };
            if (d > rule.max) try out.append(arena, try std.fmt.allocPrint(arena, "{s}:{d}", .{ labels[net], d }));
        };
        std.mem.sort([]const u8, out.items, {}, lessText);
        return .{ out.items, examined };
    }
    const on_part = try arena.alloc(bool, n);
    @memset(on_part, false);
    for (parts) |p| {
        on_part[p.a] = true;
        on_part[p.b] = true;
        if (p.kind.isMos()) on_part[p.g] = true;
    }
    var examined: u64 = 0;
    const seen = try arena.alloc(bool, n);
    for (2..n) |start| if (on_part[start]) {
        examined += 1;
        // Flood from `start` through non-supply nets; a step onto a rail
        // records it and stops there.
        @memset(seen, false);
        seen[start] = true;
        var power = false;
        var ground = false;
        var changed = true;
        while (changed) {
            changed = false;
            for (parts) |p| {
                const e = joins(rule, p) orelse continue;
                for ([2][2]usize{ e, .{ e[1], e[0] } }) |ft| {
                    if (!seen[ft[0]] or ft[0] < 2) continue;
                    if (ft[1] == 0) power = true else if (ft[1] == 1) ground = true else if (!seen[ft[1]]) {
                        seen[ft[1]] = true;
                        changed = true;
                    }
                }
            }
        }
        const reached = @as(u32, @intFromBool(power)) + @intFromBool(ground);
        const need: u32 = if (rule.both) 2 else 1;
        if (reached < need) try out.append(arena, try std.fmt.allocPrint(arena, "{s}:{d}", .{ labels[start], reached }));
    };
    std.mem.sort([]const u8, out.items, {}, lessText);
    return .{ out.items, examined };
}

fn lessText(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// A random circuit of 1 to 7 parts on 3 to 7 nets.
fn randomParts(arena: Allocator, rand: std.Random, n: usize) ![]const Part {
    const parts = try arena.alloc(Part, rand.intRangeAtMost(usize, 1, 7));
    const widths = [_]i64{ 300, 600, 1000 };
    for (parts) |*p| p.* = .{
        .kind = rand.enumValue(Kind),
        .g = rand.uintLessThan(usize, n),
        .a = rand.uintLessThan(usize, n),
        .b = rand.uintLessThan(usize, n),
        .w = widths[rand.uintLessThan(usize, widths.len)],
    };
    return parts;
}

// ---- tests ----

test "path rows cross the devices they list, as a separate search over the drawn parts finds" {
    // Oracle: a Bellman-Ford (gate_path) and a flood per net (supply_path)
    // over this file's own part list and per-row conducting set, never the
    // recogniser's device table; findings are mapped back to nets through
    // the drawn shapes and compared as sorted name lists.
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var prng = std.Random.DefaultPrng.init(0x70b0_e06);
    const rand = prng.random();
    var deck: std.ArrayList(u8) = .empty;
    try deck.appendSlice(arena, process);
    for (rules) |r| try deck.print(arena, "rule {s} {s}\n", .{ r.id, r.text });
    var failures: std.ArrayList([]const u8) = .empty;
    for (0..60) |case| {
        const n = rand.intRangeAtMost(usize, 3, 7);
        const labels = try arena.alloc([]const u8, n);
        for (labels, 0..) |*name, i| name.* = switch (i) {
            0 => "VDD",
            1 => "VSS",
            else => try std.fmt.allocPrint(arena, "N{d}", .{i}),
        };
        const parts = try randomParts(arena, rand, n);
        const drawn = try draw(arena, labels, parts);
        const f: Fixture = .{ .name = "erc/path_devices/random", .deck = deck.items, .layout = drawn.layout, .intent = try railIntent(arena) };
        const ran = try fixture.run(arena, &f);
        for (rules) |r| {
            const want, const want_examined = try expected(arena, r, parts, labels);
            var got: std.ArrayList([]const u8) = .empty;
            for (ran.findings) |fd| if (std.mem.eql(u8, fd.id, r.id)) {
                const net = netAt(drawn.shapes, fd.layer, fd.at) orelse 0;
                try got.append(arena, try std.fmt.allocPrint(arena, "{s}:{d}", .{ labels[net], fd.measured.raw }));
            };
            std.mem.sort([]const u8, got.items, {}, lessText);
            const examined = for (ran.rows) |row| {
                if (std.mem.eql(u8, row.id, r.id)) break row.examined;
            } else 0;
            const same = examined == want_examined and want.len == got.items.len and for (want, got.items) |a, b| {
                if (!std.mem.eql(u8, a, b)) break false;
            } else true;
            if (!same) try failures.append(arena, try std.fmt.allocPrint(arena, "case {d} {s}: want {s} examined {d}, got {s} examined {d}; parts {any}", .{
                case, r.id, try std.mem.join(arena, " ", want), want_examined, try std.mem.join(arena, " ", got.items), examined, parts,
            }));
        }
    }
    for (failures.items) |line| std.debug.print("{s}\n", .{line});
    try testing.expectEqual(@as(usize, 0), failures.items.len);
}

test "a diode listed in through joins a path, unlisted it is an open" {
    // Oracle: hand-derived. An nfet pulls A to VSS under gate G, a resistor
    // joins A to B, a diode B to C, and an nfet gated by C has both ends on
    // VSS. Default rows: C reaches nothing (gate_path 0, supply_path a net
    // with no rail). With the diode listed: C is three parts from VSS.
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const vss, const a, const b, const g, const c = .{ 1, 2, 3, 4, 5 };
    const labels = [_][]const u8{ "VDD", "VSS", "A", "B", "G", "C" };
    const parts = [_]Part{
        .{ .kind = .nfet, .g = g, .a = vss, .b = a },
        .{ .kind = .nfet, .g = c, .a = vss, .b = vss },
        .{ .kind = .res, .a = a, .b = b },
        .{ .kind = .diode, .a = b, .b = c },
    };
    const deck = process ++
        \\rule plain gate_path(; ground: true, max_devices: 3)
        \\rule diode gate_path(; ground: true, max_devices: 2, through: ["mos", "resistor", "diode"], min_width: none, pin_models: none, pin_pairs: none)
        \\rule sp_plain supply_path(; both: false, labels_are_ports: false)
        \\rule sp_diode supply_path(; both: false, labels_are_ports: false, through: ["mos", "resistor", "diode"], min_width: none, pin_models: none, pin_pairs: none)
        \\
    ;
    var out: std.ArrayList(Fixture) = .empty;
    try pc.everyPlacement(arena, &out, .{
        .name = "erc/gate_path/through_diode",
        .deck = deck,
        .layout = (try draw(arena, &labels, &parts)).layout,
        .intent = try railIntent(arena),
        .expect = &.{
            // G and C reach no rail; C has no path at all.
            .{ .id = "plain", .findings = &.{ pc.count(0), pc.count(0) }, .examined = 2 },
            .{ .id = "diode", .findings = &.{ pc.count(0), pc.count(3) }, .examined = 2 },
            .{ .id = "sp_plain", .findings = &.{ pc.count(0), pc.count(0) }, .examined = 4 },
            .{ .id = "sp_diode", .findings = &.{pc.count(0)}, .examined = 4 },
        },
    });
    try fixture.checkAll(out.items);
}

test "fanout weighs a net's gates by count, by gate area and by per-model load" {
    // Oracle: hand-derived from the drawn markers (l 200 nm, w the marker's
    // height). Net A gates an nfet w 1000 nm and a pfet w 600 nm: 2 gates,
    // 200000 + 120000 = 320000 nm2, load 1 + 2 = 3 with the pfet weighing
    // 2. Net B gates one nfet w 300 nm: 1 gate, 60000 nm2, load 1.
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const vdd, const vss, const a, const b, const y = .{ 0, 1, 2, 3, 4 };
    const labels = [_][]const u8{ "VDD", "VSS", "A", "B", "Y" };
    const parts = [_]Part{
        .{ .kind = .nfet, .g = a, .a = vss, .b = y, .w = 1000 },
        .{ .kind = .pfet, .g = a, .a = vdd, .b = y, .w = 600 },
        .{ .kind = .nfet, .g = b, .a = vss, .b = y, .w = 300 },
    };
    const deck = process ++
        \\rule gates fanout(; max: 1)
        \\rule area fanout(; max_area: 0.3um2)
        \\rule area_wide fanout(; max_area: 0.32um2)
        \\rule load fanout(; max_load: 2.5, weight_models: ["pfet"], weights: [2])
        \\rule load_plain fanout(; max_load: 1.5, weight_models: none, weights: none)
        \\
    ;
    var out: std.ArrayList(Fixture) = .empty;
    try pc.everyPlacement(arena, &out, .{
        .name = "erc/fanout/weighed",
        .deck = deck,
        .layout = (try draw(arena, &labels, &parts)).layout,
        .intent = try railIntent(arena),
        .expect = &.{
            .{ .id = "gates", .findings = &.{pc.count(2)}, .examined = 2 },
            .{ .id = "area", .findings = &.{.{ .measured = .area(320_000) }}, .examined = 2 },
            .{ .id = "area_wide", .examined = 2 },
            .{ .id = "load", .findings = &.{pc.ratio(3)}, .examined = 2 },
            .{ .id = "load_plain", .findings = &.{pc.ratio(2)}, .examined = 2 },
        },
    });
    try fixture.checkAll(out.items);
}
