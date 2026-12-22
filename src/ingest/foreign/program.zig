//! The rows every foreign-deck reader appends and the lowering reads: an
//! SVRF, PVL or PXL deck as statements in source order, its layer
//! expressions as nodes, its names interned and its numbers exact. In:
//! nothing (the readers append). Out: `Program`, read by lower/root.zig.
//! The readers own their dialect's spellings; the rows hold only meaning,
//! so one lowering serves the three languages (report F10).
//!
//! Data (the six questions): one row per statement and per expression
//! operation, a deck of at most a few 10^5 lines, so `u32` handles; a row
//! is a `u8` tag, a `u16` file, a `u32` line and two `u32` words, read once
//! in order by the lowering; every list lives in the translation's arena
//! and dies with it; one pass, no parallelism (compiler-construction rule 8).
//!
//! Contents:
//! - `pub const StrId`, `pub const NodeId`, `pub const NumId`, `pub const none`
//! - `pub const Node`, `Node.Tag`, `pub const Select`, `pub const SizeMode`, `pub const Cmp`, `pub const Bound`
//! - `pub const Stmt`, `Stmt.Tag`, `pub const Check`, `pub const Where`, `pub const DeviceKind`, `pub const Control`, `pub const Lost`, `pub const Unread`
//! - `pub const Program`, `Program.intern`, `Program.name`, `Program.number`, `Program.node`,
//!   `Program.stmt`, `Program.list`, `Program.items`, `Program.num`, `Program.lose`, `Program.refuse`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Dec = @import("../deck/units.zig").Dec;
const Code = @import("code.zig").Code;

/// An interned name, in first-seen order.
pub const StrId = enum(u32) { _ };
/// A layer expression node.
pub const NodeId = enum(u32) { _ };
/// An exact number of the deck, in the deck's own unit (micrometres for a
/// length, unless the deck says otherwise).
pub const NumId = enum(u32) { _ };

/// The word that stands for "absent" in a row's data.
pub const none: u32 = std.math.maxInt(u32);

/// A comparison as a deck writes it: `<`, `<=`, `>`, `>=`, `==`, `!=`.
pub const Cmp = enum(u8) { lt, le, gt, ge, eq, ne };

/// One side of a range: a comparison and its number.
pub const Bound = struct { cmp: Cmp, num: NumId };

/// What a selection keeps; `negate` on the row picks the rest.
pub const Select = enum(u8) { interact, inside, outside, enclose };

/// How a sizing is applied: once, shrink then grow, grow then shrink.
pub const SizeMode = enum(u8) { plain, underover, overunder };

/// One operation of a layer expression.
pub const Node = struct {
    tag: Tag,
    a: u32,
    b: u32,

    pub const Tag = enum(u8) {
        /// `a` = `StrId` of a declared or derived layer.
        layer,
        /// `a`, `b` = operand `NodeId`s.
        @"and",
        @"or",
        not,
        xor,
        /// `a` = operand; `b` = extra offset of `[NumId amount, SizeMode]`.
        size,
        /// `a` = operand; `b` = extra offset of `[Select, negate 0|1, NodeId other]`.
        select,
        /// `a` = operand; `b` unused.
        holes,
        extents,
        rectangles,
        /// `a` = operand; `b` = extra offset of `[n, (Cmp, NumId) * n]`, n in 1..2.
        with_area,
        with_length,
        /// `a`, `b` = operands: the edges of `a` that lie on an edge of `b`.
        coincident,
        /// `a` = edge operand, `b` = polygon operand: the parts inside or outside it.
        inside_part,
        outside_part,
        /// `a` = edge operand; `b` = `NumId`: a box grown out of each edge's shape.
        expand_out,
        /// The layout's drawn extent (SVRF `EXTENT`, PVL `extent`); `a`, `b` unused.
        extent,
        /// `a` = polygon operand: its shapes' boundaries, as an edge layer.
        edges,
        /// `a` = operand; `b` = extra offset of `[NumId dx, NumId dy]`, both of one sign.
        size_xy,
        /// `a` = operand; `b` = extra offset of `[n, (Cmp, NumId) * n]`, n in 1..2.
        with_width,
        with_bbox_max,
        with_bbox_min,
        /// `a` = operand; `b` unused.
        squares,
        non_rectangles,
        non_squares,
        /// `a` = edge operand; `b` = extra offset of `[NumId begin, NumId end,
        /// NumId out, NumId in]`: a box round each edge (KLayout `extended`).
        extended,
        /// `a` = edge operand; `b` unused: its edges along that axis.
        horizontal,
        vertical,
    };

    comptime {
        assert(@sizeOf(Tag) == 1);
    }
};

/// The checks a rule can hold, as the lowering spells them.
pub const Check = enum(u8) {
    /// One layer's width, `< limit` flagged.
    width,
    /// The space between shapes of one layer, a notch included.
    space,
    /// The space between two layers.
    space2,
    /// How far layer 2 encloses layer 1.
    enclosure,
    /// Layer 2 encloses layer 1 by at least the limit on two opposite sides.
    enclosure_opposite,
    /// One shape's area.
    area,
    /// Every vertex of one layer on a lattice; the limit is the lattice
    /// pitch in database units, a whole number.
    off_grid,
    /// The space across a notch of one shape (KLayout `notch`).
    notch,
    /// The space between different shapes of one layer, no notch (KLayout `isolated`).
    isolated,
    /// Layer 1's shapes enclosed by layer 2, edge pairs measured Euclidean
    /// with layer 1's shapes as the subjects (KLayout `enclosed`).
    enclosed_euclidean,
    /// The same with layer 2's shapes as the subjects (KLayout `enclosing`).
    enclosing_euclidean,
    /// The narrowest width of the area two layers share (KLayout `overlap`).
    overlap,
    /// The space between two layers across facing edges only (KLayout
    /// `separation` with the `projection` metric).
    space_projection,
    /// The space between parallel edges of one layer facing away from each
    /// other, measured square across (KLayout `space` with `projection`).
    facing_space,
    /// The width between parallel edges of one layer facing each other,
    /// measured square across (KLayout `width` with `projection`).
    edge_width,
    /// How far layer 2 encloses each shape of layer 1, a shape it does not
    /// cover measuring 0 (Magic `surround`).
    enclosure_all,
    /// The space between two layers, shapes that touch or overlap at 0
    /// (Magic `spacing ... touching_illegal`).
    space_touch,
    /// How far layer 2 reaches out from each edge of layer 1, an edge
    /// layer, an edge on its boundary at 0 (Magic `overhang`).
    overhang,
};

/// The devices a `device` row describes.
pub const DeviceKind = enum(u8) { mos };

/// An LVS option a `control` row sets.
pub const Control = enum(u8) {
    /// The supply nets by name: `[n, StrId * n]`.
    power,
    ground,
    /// A transistor reduction law, on or off: `[1]` or `[0]`.
    reduce_parallel,
    reduce_series,
    reduce_semi_series,
    /// Switched on (`[1]`): logic gate inputs compare in any order.
    recognize_gates,
    /// Switched on (`[1]`): neither side has ports.
    ignore_ports,
    /// Switched on (`[1]`): a supply-name error stops LVS before comparing.
    abort_on_supply_error,
    /// The text layers whose labels are ports: `[n, StrId layer * n]`.
    port_text,
    /// One model's parameter compared exactly: `[3, StrId model, StrId
    /// reference param, StrId layout param]`.
    trace,
    /// One model's reduction law: `[n, StrId model, law (0 parallel, 1
    /// series), on 0|1, StrId param * (n - 3)]`, each param held equal.
    reduce_model,
    /// The value one model's merge writes: `[4, StrId model, law, StrId
    /// param, StrId expression]`, the expression in GPurify's spelling.
    merge,
};

/// What a `lost` row makes unknown: a statement refused, or in a branch
/// not read, may have set it, so nothing may read the value it has.
pub const Lost = enum(u8) {
    /// A layer name, `a` = its `StrId`; inside a rule, the rule's own layer.
    layer,
    /// `a` = the layer number whose GDS layers a refused map changes.
    number,
    /// Every layer number's; `a` unused, as below.
    numbers,
    /// The length unit.
    unit,
    precision,
    /// What is connected.
    connect,
    /// A rule check's or a group's name, `a` = its `StrId`.
    rule,
    group,
    /// A word the preprocessor replaces, `a` = its `StrId` (PXL).
    word,
    /// Every name and setting the rows after this one read: text the reader
    /// could not read may set any. `a` = `StrId` of that text and its place.
    everything,
};

/// Text the reader could not read: an include or an encrypted block, `what`
/// naming it, its file and its line; `line` counts the logical lines before it.
pub const Unread = struct { at: Where, what: []const u8, text: []const u8, line: u32 };

/// Where a row came from: the file (index into the translation's files)
/// and the 1-based line.
pub const Where = struct { file: u16, line: u32 };

/// One statement.
pub const Stmt = struct {
    tag: Tag,
    file: u16,
    line: u32,
    a: u32,
    b: u32,

    pub const Tag = enum(u8) {
        /// `a` = `StrId` name; `b` = extra offset of `[n, layer number * n]`.
        layer,
        /// `a` = layer number; `b` = extra offset of `[gds layer, datatype]`.
        layer_map,
        /// `a` = `StrId` name; `b` = extra offset of `[n, (gds layer, datatype) * n]`.
        assign,
        /// `a` = `StrId` name; `b` = `NodeId`.
        derived,
        /// `a` = `StrId` rule name; `b` = `StrId` of its comment, or `none`.
        rule_begin,
        /// `a`, `b` unused: the rule opened last ends.
        rule_end,
        /// `a` = `Check`; `b` = extra offset of `[NodeId, NodeId or none, NumId limit]`.
        check,
        /// `a` = `NodeId`: inside a rule, every shape of the layer is a violation.
        output,
        /// `a` = `NumId` limit; `b` = extra offset of `[n, 1 when it reads
        /// the `CONNECT`s above it only, NodeId gate, NodeId diode or none,
        /// NodeId collector * (n - 3)]`: inside a rule, a net whose summed
        /// collector area over its gate area is above the limit, no diode
        /// on it, is a violation.
        ratio,
        /// `a` = `StrId` via layer or `none`; `b` = extra offset of `[n, StrId layer * n]`:
        /// the first layer joined to each other through the via, or overlapping
        /// shapes of the listed layers joined directly.
        connect,
        /// `a` = `StrId` text layer; `b` = `StrId` layer its texts name.
        label,
        /// `a` = `NumId`: database units per micrometre.
        precision,
        /// `a` = `StrId` group name; `b` = extra offset of `[n, StrId pattern * n]`.
        group,
        /// `a` = `StrId` seed layer; `b` = extra offset of `[n, DeviceKind,
        /// StrId model, StrId pin layer * 4]`, the pins in GPurify's order
        /// (gate, source, drain, bulk), an absent bulk `none`.
        device,
        /// `a` = `Control`; `b` = extra offset of its values (`Control` says which).
        control,
        /// `a` as `Lost` says; `b` = `Lost`: what no later or earlier row
        /// may read. Prints nothing: the refusal beside it is the note.
        lost,
        /// `a` = `StrId` of the statement's name; `b` = `Code`: read and not
        /// lowered, refused (an `E` code) or noted as changing no check (`N`).
        not_lowered,
    };

    comptime {
        assert(@sizeOf(Tag) == 1);
    }
};

/// A deck as rows. Every list grows in the arena the reader was given.
pub const Program = struct {
    /// `StrId(i)` is `names[i]`, a copy in the arena.
    names: std.ArrayList([]const u8) = .empty,
    map: std.StringHashMapUnmanaged(StrId) = .empty,
    numbers: std.ArrayList(Dec) = .empty,
    nodes: std.MultiArrayList(Node) = .empty,
    stmts: std.MultiArrayList(Stmt) = .empty,
    extra: std.ArrayList(u32) = .empty,
    /// In reading order.
    unread: std.ArrayList(Unread) = .empty,

    /// The id of `text`, added on first sight. `text` must outlive the
    /// program only until this call returns: its bytes are copied.
    pub fn intern(p: *Program, arena: Allocator, text: []const u8) Allocator.Error!StrId {
        if (p.map.get(text)) |id| return id;
        const id: StrId = @fromBackingInt(@intCast(p.names.items.len));
        const copy = try arena.dupe(u8, text);
        try p.names.append(arena, copy);
        try p.map.put(arena, copy, id);
        assert(std.mem.eql(u8, p.name(id), text));
        return id;
    }

    /// The text of name `id`.
    pub fn name(p: *const Program, id: StrId) []const u8 {
        return p.names.items[@backingInt(id)];
    }

    /// Adds an exact number.
    pub fn number(p: *Program, arena: Allocator, d: Dec) Allocator.Error!NumId {
        try p.numbers.append(arena, d);
        return @fromBackingInt(@intCast(p.numbers.items.len - 1));
    }

    /// The number `id`.
    pub fn num(p: *const Program, id: NumId) Dec {
        return p.numbers.items[@backingInt(id)];
    }

    /// Appends a node; asserts its operands are earlier nodes.
    pub fn node(p: *Program, arena: Allocator, n: Node) Allocator.Error!NodeId {
        switch (n.tag) {
            .@"and", .@"or", .not, .xor, .coincident, .inside_part, .outside_part => assert(n.a < p.nodes.len and n.b < p.nodes.len),
            .size, .select, .holes, .extents, .rectangles, .with_area, .with_length, .expand_out => assert(n.a < p.nodes.len),
            .edges, .size_xy, .with_width, .with_bbox_max, .with_bbox_min, .squares, .non_rectangles, .non_squares, .extended, .horizontal, .vertical => assert(n.a < p.nodes.len),
            .layer => assert(n.a < p.names.items.len),
            .extent => assert(n.a == 0 and n.b == 0),
        }
        try p.nodes.append(arena, n);
        return @fromBackingInt(@intCast(p.nodes.len - 1));
    }

    /// Appends a statement row.
    pub fn stmt(p: *Program, arena: Allocator, tag: Stmt.Tag, where: Where, a: u32, b: u32) Allocator.Error!void {
        assert(where.line > 0);
        try p.stmts.append(arena, .{ .tag = tag, .file = where.file, .line = where.line, .a = a, .b = b });
    }

    /// Appends `[items.len, items...]` to `extra` and returns its offset.
    pub fn list(p: *Program, arena: Allocator, values: []const u32) Allocator.Error!u32 {
        const at: u32 = @intCast(p.extra.items.len);
        try p.extra.ensureUnusedCapacity(arena, values.len + 1);
        p.extra.appendAssumeCapacity(@intCast(values.len));
        p.extra.appendSliceAssumeCapacity(values);
        assert(p.extra.items[at] == values.len);
        return at;
    }

    /// The items of the list at `offset`.
    pub fn items(p: *const Program, offset: u32) []const u32 {
        const n = p.extra.items[offset];
        assert(offset + 1 + n <= p.extra.items.len);
        return p.extra.items[offset + 1 ..][0..n];
    }

    /// Appends a `lost` row: `name` (for a layer, a rule, a group or a
    /// word) or the whole kind is not to be read.
    pub fn lose(p: *Program, arena: Allocator, where: Where, what: Lost, lost: []const u8) Allocator.Error!void {
        assert(what != .number);
        try p.stmt(arena, .lost, where, @backingInt(try p.intern(arena, lost)), @backingInt(what));
    }

    /// Appends a `not_lowered` row naming the statement `what` and why.
    pub fn refuse(p: *Program, arena: Allocator, where: Where, what: []const u8, code: Code) Allocator.Error!void {
        try p.stmt(arena, .not_lowered, where, @backingInt(try p.intern(arena, what)), @backingInt(code));
    }
};

// ---- tests ----

test "a name interns once and lists read back their own items" {
    // Oracle: construct-from-answer. Two names, one repeated, and two lists
    // whose contents are known before they are read back.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var p: Program = .{};
    const m1 = try p.intern(a, "metal1");
    const m2 = try p.intern(a, "metal2");
    try std.testing.expectEqual(m1, try p.intern(a, "metal1"));
    try std.testing.expect(m1 != m2);
    try std.testing.expectEqualStrings("metal2", p.name(m2));
    const first = try p.list(a, &.{ 7, 8, 9 });
    const second = try p.list(a, &.{4});
    try std.testing.expectEqualSlices(u32, &.{ 7, 8, 9 }, p.items(first));
    try std.testing.expectEqualSlices(u32, &.{4}, p.items(second));
}
