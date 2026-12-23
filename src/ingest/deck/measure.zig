//! The measure language's facts: what a `measure` rule can select (its
//! sources), what each source measures per row (its columns, with their
//! types), and the as-written table of every `measure` rule a deck holds.
//! In: nothing (tables). Out: the facts the parser types names against,
//! the printer writes back and the check module evaluates. One row per
//! fact, so a new column is one line. The language:
//! docs/src/reference/deck/measure.md.
//!
//! Contents:
//! - `pub const Source = enum(u8)`, `Source.layers(s: Source) [2]u8`, `Source.isErc(s: Source) bool`
//! - `pub const Column = struct`, `pub const columns: []const Column`,
//!   `pub fn column(source: Source, name: []const u8) ?u8`
//! - `pub const Param = struct`, `pub const params: []const Param`,
//!   `pub fn param(source: Source, name: []const u8) ?u8`
//! - `pub const Shape = struct`, `Shape.fits(s: Shape, c: Column) bool`
//! - `pub const no_node`, `pub const max_rules`, `pub const max_properties`
//! - `pub const Measures = struct`, `pub const MeasureRule = struct`, `pub const Property = struct`,
//!   `Measures.find(m: *const Measures, rule: []const u8) ?u32`, `Measures.propertiesOf(m: *const Measures, row: MeasureRule) []const Property`

const std = @import("std");
const assert = std.debug.assert;
const expr = @import("expr.zig");
const Ty = expr.Ty;

/// What a `measure` rule selects, one row of measurements each.
pub const Source = enum(u8) {
    /// Each merged figure of one layer; a second layer is measured inside
    /// each (`covered`).
    figures,
    /// Each hole of one layer's merged figures.
    holes,
    /// Each pair of shapes within `within` of each other: on one layer, in
    /// two different merged figures; across two, every pair (overlap included).
    pairs,
    /// Each straight run of one layer's merged figures' boundaries, holes
    /// included.
    edges,
    /// Each window of a square swept over the die in steps.
    windows,
    /// The whole layer, one row.
    layer,
    /// Each net of the extracted netlist (ERC, report E01).
    nets,
    /// Each device of the listed models (ERC, report E01).
    devices,

    /// The least and most layers the source takes; an ERC source none.
    pub fn layers(s: Source) [2]u8 {
        return switch (s) {
            .holes, .edges, .windows, .layer => .{ 1, 1 },
            .figures, .pairs => .{ 1, 2 },
            .nets, .devices => .{ 0, 0 },
        };
    }

    /// Whether ERC runs the rule over the netlist, not DRC over shapes.
    pub fn isErc(s: Source) bool {
        return s == .nets or s == .devices;
    }
};

/// One measurement a source gives per row.
pub const Column = struct {
    source: Source,
    name: []const u8,
    ty: Ty,
    /// Only on a `manhattan` source (rectilinear layers; others refused).
    manhattan: bool = false,
    /// Only on a source over one layer.
    one_layer: bool = false,
    /// Only on a source over two layers.
    two_layers: bool = false,
    /// What the column is, for the reference and for an error.
    doc: []const u8,
};

/// Every column, grouped by source; a column's index here is what a
/// `column` node stores.
pub const columns: []const Column = &.{
    .{ .source = .figures, .name = "area", .ty = .number(2), .doc = "the figure's area, holes excluded" },
    .{ .source = .figures, .name = "holes", .ty = .{ .count = true }, .doc = "how many holes the figure has" },
    .{ .source = .figures, .name = "width", .ty = .number(1), .doc = "the figure's bounding box along x" },
    .{ .source = .figures, .name = "height", .ty = .number(1), .doc = "the figure's bounding box along y" },
    .{ .source = .figures, .name = "covered", .ty = .number(2), .two_layers = true, .doc = "the area the second layer covers inside the figure, its overlaps counted once" },
    .{ .source = .holes, .name = "area", .ty = .number(2), .doc = "the hole's area" },
    .{ .source = .pairs, .name = "space", .ty = .number(1), .doc = "the least distance between the two shapes, 0 where they touch or overlap" },
    .{ .source = .pairs, .name = "run", .ty = .number(1), .manhattan = true, .one_layer = true, .doc = "the longest parallel run of the two figures' facing edges at most `within` apart" },
    .{ .source = .edges, .name = "length", .ty = .number(1), .doc = "the run's length: exact along an axis, the square root of its squared length at any other angle" },
    .{ .source = .windows, .name = "density", .ty = .number(0), .doc = "the layer's area inside the window and the die over the whole window's" },
    .{ .source = .windows, .name = "area", .ty = .number(2), .doc = "the layer's area inside the window and the die" },
    .{ .source = .layer, .name = "area", .ty = .number(2), .manhattan = true, .doc = "the area the merged layer covers, holes excluded" },
    .{ .source = .layer, .name = "perimeter", .ty = .number(1), .manhattan = true, .doc = "the merged layer's boundary length, holes included" },
    .{ .source = .layer, .name = "figures", .ty = .{ .count = true }, .doc = "how many merged figures the layer has" },
    .{ .source = .nets, .name = "gates", .ty = .{ .count = true }, .doc = "MOS gate terminals on the net" },
    .{ .source = .nets, .name = "sources", .ty = .{ .count = true }, .doc = "MOS source terminals on the net" },
    .{ .source = .nets, .name = "drains", .ty = .{ .count = true }, .doc = "MOS drain terminals on the net" },
    .{ .source = .nets, .name = "bulks", .ty = .{ .count = true }, .doc = "MOS bulk terminals on the net" },
    .{ .source = .nets, .name = "bases", .ty = .{ .count = true }, .doc = "bipolar base terminals on the net" },
    .{ .source = .nets, .name = "emitters", .ty = .{ .count = true }, .doc = "bipolar emitter terminals on the net" },
    .{ .source = .nets, .name = "collectors", .ty = .{ .count = true }, .doc = "bipolar collector terminals on the net" },
    .{ .source = .nets, .name = "pins", .ty = .{ .count = true }, .doc = "pins of resistors, capacitors, diodes, inductors and cells on the net" },
    .{ .source = .nets, .name = "terminals", .ty = .{ .count = true }, .doc = "device terminals on the net, of every role" },
    .{ .source = .nets, .name = "devices", .ty = .{ .count = true }, .doc = "distinct devices with a terminal on the net" },
    .{ .source = .nets, .name = "port", .ty = expr.condition, .doc = "the net is named from outside: a layout label, or a port of the netlist's top cell" },
    .{ .source = .nets, .name = "supply", .ty = expr.condition, .doc = "the design intent declares the net a power supply" },
    .{ .source = .nets, .name = "ground", .ty = expr.condition, .doc = "the design intent declares the net a ground" },
    .{ .source = .nets, .name = "power_path", .ty = expr.condition, .doc = "the net is a declared power supply, or MOS channels and resistor pins join it to one without crossing another supply" },
    .{ .source = .nets, .name = "ground_path", .ty = expr.condition, .doc = "the net is a declared ground, or MOS channels and resistor pins join it to one without crossing another supply" },
    .{ .source = .nets, .name = "vmax", .ty = expr.voltage, .doc = "the highest voltage the declared supplies reach the net with" },
    .{ .source = .nets, .name = "vmin", .ty = expr.voltage, .doc = "the lowest voltage the declared supplies reach the net with" },
    .{ .source = .devices, .name = "gate_supply", .ty = expr.condition, .doc = "the device's gate is on a declared power supply" },
    .{ .source = .devices, .name = "gate_ground", .ty = expr.condition, .doc = "the device's gate is on a declared ground" },
    .{ .source = .devices, .name = "source_supply", .ty = expr.condition, .doc = "the device's source is on a declared power supply" },
    .{ .source = .devices, .name = "source_ground", .ty = expr.condition, .doc = "the device's source is on a declared ground" },
    .{ .source = .devices, .name = "drain_supply", .ty = expr.condition, .doc = "the device's drain is on a declared power supply" },
    .{ .source = .devices, .name = "drain_ground", .ty = expr.condition, .doc = "the device's drain is on a declared ground" },
    .{ .source = .devices, .name = "bulk_supply", .ty = expr.condition, .doc = "the device's bulk is on a declared power supply" },
    .{ .source = .devices, .name = "bulk_ground", .ty = expr.condition, .doc = "the device's bulk is on a declared ground" },
    .{ .source = .devices, .name = "power_terminals", .ty = .{ .count = true }, .doc = "the device's terminals on declared power supplies" },
    .{ .source = .devices, .name = "ground_terminals", .ty = .{ .count = true }, .doc = "the device's terminals on declared grounds" },
    .{ .source = .devices, .name = "gate_vmax", .ty = expr.voltage, .doc = "the highest voltage the supplies reach the gate with" },
    .{ .source = .devices, .name = "gate_vmin", .ty = expr.voltage, .doc = "the lowest voltage the supplies reach the gate with" },
    .{ .source = .devices, .name = "channel_vmax", .ty = expr.voltage, .doc = "the highest voltage the supplies reach the source or the drain with, over the ends they reach" },
    .{ .source = .devices, .name = "channel_vmin", .ty = expr.voltage, .doc = "the lowest voltage the supplies reach the source or the drain with, over the ends they reach" },
    .{ .source = .devices, .name = "bulk_vmax", .ty = expr.voltage, .doc = "the highest voltage the supplies reach the bulk with" },
    .{ .source = .devices, .name = "bulk_vmin", .ty = expr.voltage, .doc = "the lowest voltage the supplies reach the bulk with" },
};

/// A named parameter of a source's line: a positive length, after the
/// layers and a `;`.
pub const Param = struct {
    source: Source,
    name: []const u8,
    /// What it sets, for the reference and for an error.
    doc: []const u8,
};

/// Every parameter, grouped by source; each is required where it exists.
pub const params: []const Param = &.{
    .{ .source = .pairs, .name = "within", .doc = "how far apart a pair may be" },
    .{ .source = .windows, .name = "window", .doc = "the window's side" },
    .{ .source = .windows, .name = "step", .doc = "how far the window moves each step" },
};

/// What a rule's source line states: which source, over how many layers,
/// with or without `manhattan`.
pub const Shape = struct {
    source: Source,
    layer_count: u8,
    manhattan: bool,

    /// Whether `c` can be measured on this source as stated.
    pub fn fits(s: Shape, c: Column) bool {
        assert(c.source == s.source);
        assert(s.layer_count >= 1 or s.source.isErc());
        return (!c.manhattan or s.manhattan) and (!c.one_layer or s.layer_count == 1) and (!c.two_layers or s.layer_count == 2);
    }
};

/// An absent node (no `where`).
pub const no_node: u32 = std.math.maxInt(u32);

/// `measure` rules one deck holds.
pub const max_rules = 1 << 12;

/// Properties one `measure` rule attaches to each finding.
pub const max_properties = 8;

/// A named number a rule attaches to each of its findings (D54): `name =
/// expr` after `property:`, the expression's root in `Measures.exprs`.
pub const Property = struct { name: []const u8, node: u32 };

/// One `measure` rule's program, as written: the rule it belongs to (its
/// `RuleSource` row holds the layers, `within`, `manhattan` and `warning`),
/// its source, and its two expressions' root nodes in `Measures.exprs`.
pub const MeasureRule = struct {
    /// The rule's id.
    rule: []const u8,
    source: Source,
    /// The `where:` condition's root, or `no_node`: every row is examined.
    where: u32 = no_node,
    /// The `require:` comparison's root: a `ge`, `le`, `gt`, `lt`, `eq` or
    /// `ne` node, whose left side is what the report calls measured and
    /// whose right side its limit.
    require: u32,
    /// The rule's text for a reader of the report; empty when none.
    message: []const u8 = "",
    /// The first node of this rule's expressions; every node from here to
    /// `last` is the rule's, in evaluation order.
    first: u32,
    /// The rule's last node: `require`, or its last property's.
    last: u32,
    /// The rule's properties: `Measures.properties[props..][0..props_len]`.
    props: u32 = 0,
    props_len: u8 = 0,
};

/// Every `measure` rule of a deck and their expression nodes. Shared by
/// `DeckSource` and `Deck` (as written: rules by id), so its lists grow in
/// the deck's arena.
pub const Measures = struct {
    rules: std.ArrayList(MeasureRule) = .empty,
    exprs: expr.Exprs = .{},
    /// Every rule's properties, by `MeasureRule.props`.
    properties: std.ArrayList(Property) = .empty,

    /// The properties of `row`, in the order the deck names them.
    pub fn propertiesOf(m: *const Measures, row: MeasureRule) []const Property {
        assert(row.props_len <= max_properties);
        assert(row.props + row.props_len <= m.properties.items.len);
        return m.properties.items[row.props..][0..row.props_len];
    }

    /// The row of the rule with id `rule`.
    pub fn find(m: *const Measures, rule: []const u8) ?u32 {
        for (m.rules.items, 0..) |r, i| if (std.mem.eql(u8, r.rule, rule)) return @intCast(i);
        return null;
    }
};

/// The index of `source`'s column `name`, or null when it has none.
pub fn column(source: Source, name: []const u8) ?u8 {
    for (columns, 0..) |c, i| if (c.source == source and std.mem.eql(u8, c.name, name)) return @intCast(i);
    return null;
}

/// The index of `source`'s parameter `name`, or null when it has none.
pub fn param(source: Source, name: []const u8) ?u8 {
    for (params, 0..) |p, i| if (p.source == source and std.mem.eql(u8, p.name, name)) return @intCast(i);
    return null;
}

// ---- tests ----

test "every source's columns are grouped and named once" {
    // Oracle: the table's own invariant, checked by brute force: a column
    // name appears once per source, and a source's columns are contiguous.
    for (columns, 0..) |a, i| {
        for (columns[i + 1 ..]) |b| try std.testing.expect(!(a.source == b.source and std.mem.eql(u8, a.name, b.name)));
        try std.testing.expectEqual(@as(?u8, @intCast(i)), column(a.source, a.name));
    }
    try std.testing.expectEqual(@as(?u8, null), column(.holes, "run"));
    for (params, 0..) |a, i| {
        for (params[i + 1 ..]) |b| try std.testing.expect(!(a.source == b.source and std.mem.eql(u8, a.name, b.name)));
        try std.testing.expectEqual(@as(?u8, @intCast(i)), param(a.source, a.name));
    }
}
