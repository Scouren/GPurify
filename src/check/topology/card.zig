//! SPICE instance cards for recognised devices: where a terminal stands on
//! its family's card, what a card calls each measure, and the whole card.
//! In: a device's `TerminalRole`s, `DeviceKind`, `DeviceParam`s and the
//! node each terminal sits on. Out: card positions and parameter names, for
//! the netlists `pex --format spice` and Liberty write, and the card text
//! the ESD sub-network export and the ERC simulator's circuit write.
//!
//! Contents:
//! - `pub fn cardRank(role: TerminalRole) u8`, `pub fn cardName(kind: DeviceKind, param: DeviceParam) ?[]const u8`
//! - `pub fn namePrefix(kind: DeviceKind, called: bool, terminals: usize) []const u8`
//! - `pub fn cardNodes(kind: DeviceKind, terminals: usize) usize`
//! - `pub const Tied = struct`, `add(t: *Tied, gpa: Allocator, kind: DeviceKind, terminals: usize, model: []const u8) Allocator.Error!void`, `write(t: *const Tied, w: *std.Io.Writer) std.Io.Writer.Error!void`
//! - `pub const max_terminals: usize`, `pub const Sizes = enum { all, primitive }`
//! - `pub fn writeCard(w: *std.Io.Writer, kind: DeviceKind, called: bool, index: u32, roles: []const TerminalRole, nodes: []const []const u8, model: []const u8, params: Params, dbu_per_unit: f64, sizes: Sizes) std.Io.Writer.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const float = @import("geom").float;
const DeviceKind = @import("ingest").deck.DeviceKind;
const device = @import("device.zig");
const TerminalRole = device.TerminalRole;
const DeviceParam = device.DeviceParam;
const Params = device.Params;

/// The most terminals `writeCard` orders: a recogniser lists a handful.
pub const max_terminals: usize = 16;

/// Which sizes a card carries: `all` that `cardName` names, or what a
/// simulator's own primitives take (`primitive`: an `R` or `C` card's `w`
/// and `l` alone, since ngspice refuses `area` and `perim` on them; a MOS
/// card without `nf=1`, every model's default, which ngspice's levels 1
/// to 3 refuse), every other family's in full.
pub const Sizes = enum { all, primitive };

/// The cards of one netlist whose bulk `cardNodes` ties to the source, by
/// model: an assumption the simulated threshold follows, so the netlist
/// states it.
pub const Tied = struct {
    cards: std.StringArrayHashMapUnmanaged(u32) = .empty,

    /// Counts the card of a device of `kind` with `terminals` if it is
    /// one. `model` outlives `t`.
    pub fn add(t: *Tied, gpa: Allocator, kind: DeviceKind, terminals: usize, model: []const u8) Allocator.Error!void {
        if (cardNodes(kind, terminals) == terminals) return;
        const count = try t.cards.getOrPutValue(gpa, model, 0);
        assert(count.value_ptr.* < std.math.maxInt(u32));
        count.value_ptr.* += 1;
    }

    /// The netlist's comment line; nothing when no card is tied.
    pub fn write(t: *const Tied, w: *Writer) Writer.Error!void {
        if (t.cards.count() == 0) return;
        try w.writeAll("* bulk not in the deck's device line: tied to the source on");
        for (t.cards.keys(), t.cards.values(), 0..) |model, n, k| {
            assert(n > 0);
            try w.print("{s} {d} card{s} of {s}", .{ if (k == 0) "" else ",", n, if (n == 1) "" else "s", model });
        }
        try w.writeByte('\n');
    }
};

/// How many nodes the card of a device with `terminals` has: one each, and
/// a fourth for a MOS the deck recognises without a bulk, which repeats
/// the source's.
pub fn cardNodes(kind: DeviceKind, terminals: usize) usize {
    return if (kind == .mos and terminals == 3) 4 else terminals;
}

/// Where a terminal of `role` stands on its family's SPICE card: `d g s
/// b`, `c b e`, a pin at its position.
pub fn cardRank(role: TerminalRole) u8 {
    return switch (role) {
        .drain, .collector => 0,
        .gate, .base => 1,
        .source, .emitter => 2,
        .bulk => 3,
        .pin => |position| @intCast(position),
    };
}

/// The name a simulator's instance card gives a measure of a device of
/// `kind`, as the SPICE primitives and PDK models take them: a diode's
/// perimeter `pj`; null for one no card takes (a MOS's `area` and `perim`,
/// which its diffusions say, a bipolar's emitter, base and collector
/// measures, which no card names alike, and a spiral's geometry, which an
/// `L` card does not take).
pub fn cardName(kind: DeviceKind, param: DeviceParam) ?[]const u8 {
    return switch (param) {
        .width => "w",
        .length => "l",
        .fins => "nfin",
        .fingers => "nf",
        .source_area => "as",
        .drain_area => "ad",
        .source_perimeter => "ps",
        .drain_perimeter => "pd",
        .area => if (kind == .mos) null else "area",
        .perimeter => if (kind == .mos) null else if (kind == .diode) "pj" else "perim",
        .emitter_area, .emitter_perimeter, .emitters, .base_area, .base_perimeter, .collector_area, .collector_perimeter => null,
        .quarter_turns, .sides, .outer_diameter, .inner_diameter, .trace_width, .spacing => null,
        .bends => "b",
        .fold_gap => "ps",
        .source_junction_area => "asej",
        .drain_junction_area => "adej",
        .source_junction_perimeter => "psej",
        .drain_junction_perimeter => "pdej",
    };
}

/// What a card's name starts with, before its index: the family letter
/// (`M`, `Q`, `R`, `C`, `D`, `L`), after an `X` when the model is `called`
/// as a subcircuit (the deck's `subckt`) or when a resistor or capacitor
/// has a body, whose third token would otherwise read as its value. A
/// cell is an `X`.
pub fn namePrefix(kind: DeviceKind, called: bool, terminals: usize) []const u8 {
    const spelled: []const u8 = switch (kind) {
        .mos => "XM",
        .bjt => "XQ",
        .resistor => "XR",
        .capacitor => "XC",
        .diode => "XD",
        .inductor => "XL",
        .cell => return "X",
    };
    const bodied = (kind == .resistor or kind == .capacitor) and terminals > 2;
    return if (called or bodied) spelled else spelled[1..];
}

/// One device's instance card and a newline: its name (`namePrefix` and
/// `index`, `M3`), each terminal's
/// node in card order (`nodes` parallel to `roles`, in the recogniser's
/// order; a MOS with no bulk terminal takes its source's node, since a
/// SPICE `M` card has four), the model, and each size a card takes:
/// lengths divided by `dbu_per_unit`, areas by its square, in the
/// shortest digits that read back, as `sizes` says. Asserts one node per
/// role, at most `max_terminals`.
pub fn writeCard(w: *Writer, kind: DeviceKind, called: bool, index: u32, roles: []const TerminalRole, nodes: []const []const u8, model: []const u8, params: Params, dbu_per_unit: f64, sizes: Sizes) Writer.Error!void {
    assert(roles.len == nodes.len and roles.len <= max_terminals);
    assert(dbu_per_unit > 0);
    try w.print("{s}{d}", .{ namePrefix(kind, called, roles.len), index });
    var order: [max_terminals]u8 = undefined;
    for (order[0..roles.len], 0..) |*o, i| o.* = @intCast(i);
    std.sort.insertion(u8, order[0..roles.len], roles, rankLess);
    var source: ?[]const u8 = null;
    for (order[0..roles.len]) |i| {
        try w.print(" {s}", .{nodes[i]});
        if (roles[i] == .source) source = nodes[i];
    }
    if (cardNodes(kind, roles.len) > roles.len) if (source) |s| try w.print(" {s}", .{s});
    try w.print(" {s}", .{model});
    for (params.names, params.measures) |param, measure| {
        const name = cardName(kind, param) orelse continue;
        const passive = kind == .resistor or kind == .capacitor;
        if (sizes == .primitive and passive and param != .width and param != .length) continue;
        if (sizes == .primitive and param == .fingers and measure == .count and measure.count == 1) continue;
        try w.print(" {s}=", .{name});
        const length_dbu: f64, const squared: bool = switch (measure) {
            .length => |v| .{ @floatFromInt(v), false },
            .area => |v| .{ @floatFromInt(v), true },
            .count => |v| {
                try w.print("{d}", .{v});
                continue;
            },
            .length_share => |l| .{ @as(f64, @floatFromInt(l.length)) / @as(f64, @floatFromInt(l.ways)), false },
            .area_share => |a| .{ @as(f64, @floatFromInt(a.area)) / @as(f64, @floatFromInt(a.ways)), true },
            .length_ratio => |r| .{ @as(f64, @floatFromInt(r.num)) / @as(f64, @floatFromInt(r.den)), false },
        };
        try float.debug(w, if (squared) length_dbu / (dbu_per_unit * dbu_per_unit) else length_dbu / dbu_per_unit);
    }
    try w.writeByte('\n');
}

// ---- private ----

fn rankLess(roles: []const TerminalRole, a: u8, b: u8) bool {
    return cardRank(roles[a]) < cardRank(roles[b]);
}

// ---- tests ----

test "a card lists its terminals in card order, a three-terminal MOS takes its source as bulk, sizes in the written unit" {
    // Oracle: the SPICE card grammar (ngspice manual, `M` and `R`
    // elements): `M<name> d g s b model w= l=`, `R<name> n+ n- model`; a
    // 400 nm length at 1000 database units per micrometre over a 1 um
    // written unit is 0.4, and 80000 nm2 is 0.08; ngspice's `R` primitive
    // takes `w` and `l` and refuses `area`; its level-1 `M` refuses `nf`,
    // whose default is 1.
    var buf: [256]u8 = undefined;
    var w: Writer = .fixed(&buf);
    const mos_roles = [_]TerminalRole{ .gate, .source, .drain };
    const nodes = [_][]const u8{ "g", "s", "d" };
    const names = [_]DeviceParam{ .width, .length, .area };
    const measures = [_]device.DeviceMeasure{ .{ .length = 400 }, .{ .length = 200 }, .{ .area = 80_000 } };
    try writeCard(&w, .mos, false, 3, &mos_roles, &nodes, "nfet", .{ .names = &names, .measures = &measures }, 1000, .all);
    try writeCard(&w, .resistor, false, 7, &.{ .{ .pin = 0 }, .{ .pin = 1 } }, &.{ "a", "b" }, "rs", .{ .names = &names, .measures = &measures }, 1000, .all);
    try writeCard(&w, .resistor, false, 8, &.{ .{ .pin = 0 }, .{ .pin = 1 } }, &.{ "a", "b" }, "rs", .{ .names = &names, .measures = &measures }, 1000, .primitive);
    const fingers = [_]DeviceParam{ .width, .fingers };
    const one = [_]device.DeviceMeasure{ .{ .length = 400 }, .{ .count = 1 } };
    const two = [_]device.DeviceMeasure{ .{ .length = 400 }, .{ .count = 2 } };
    try writeCard(&w, .mos, false, 4, &mos_roles, &nodes, "nfet", .{ .names = &fingers, .measures = &one }, 1000, .primitive);
    try writeCard(&w, .mos, false, 5, &mos_roles, &nodes, "nfet", .{ .names = &fingers, .measures = &two }, 1000, .primitive);
    try std.testing.expectEqualStrings("M3 d g s s nfet w=0.4 l=0.2\nR7 a b rs w=0.4 l=0.2 area=0.08\nR8 a b rs w=0.4 l=0.2\nM4 d g s s nfet w=0.4\nM5 d g s s nfet w=0.4 nf=2\n", w.buffered());
}

test "a called model's card is an X before its family letter" {
    // Oracle: the ngspice manual: a subcircuit is called by an `X` card
    // and by no other; docs/src/reference/deck/devices.md (`subckt`).
    const want = [_]struct { DeviceKind, []const u8, []const u8 }{
        .{ .mos, "M", "XM" },       .{ .bjt, "Q", "XQ" },   .{ .resistor, "R", "XR" },
        .{ .capacitor, "C", "XC" }, .{ .diode, "D", "XD" }, .{ .inductor, "L", "XL" },
        .{ .cell, "X", "X" },
    };
    for (want) |t| {
        try std.testing.expectEqualStrings(t[1], namePrefix(t[0], false, 2));
        try std.testing.expectEqualStrings(t[2], namePrefix(t[0], true, 2));
    }
    try std.testing.expectEqualStrings("XR", namePrefix(.resistor, false, 3));
    try std.testing.expectEqualStrings("Q", namePrefix(.bjt, false, 3));
}
