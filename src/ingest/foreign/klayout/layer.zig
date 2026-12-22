//! The KLayout DSL's layers: `input` and `polygons` to drawn layers, the
//! boolean operators, the selections, filters and edge operations to
//! program nodes, the checks to pending edge pairs, and `output` to a rule
//! row. Each method maps to the program node whose GPurify result KLayout
//! describes the same way; a method, option or metric with no such node
//! refuses the statement by name (E3804, E3821). In: a receiver and its
//! argument values. Out: a `Value`, and rows for `input` and `output`.
//! Cites docs/src/reference/deck/klayout.md (Layers, Checks).
//!
//! Contents:
//! - `pub fn input(r: *Reader, name: []const u8, a: []const Value) Fail!Value`
//! - `pub fn operator(r: *Reader, op: []const u8, left: Value, right: Value) Fail!Value`
//! - `pub fn method(r: *Reader, l: Layer, name: []const u8, a: []const Value) Fail!Value`
//! - `pub fn pairsMethod(r: *Reader, p: Pairs, name: []const u8, a: []const Value) Fail!Value`
//! - `pub fn category(arena: Allocator, text: []const u8) Allocator.Error![]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const NodeId = program.NodeId;
const Node = program.Node;
const Check = program.Check;
const Select = program.Select;
const Cmp = program.Cmp;
const none = program.none;
const state = @import("state.zig");
const Reader = state.Reader;
const Value = state.Value;
const Layer = state.Layer;
const Pairs = state.Pairs;
const Fail = state.Fail;
const Dec = @import("../../deck/units.zig").Dec;

const booleans = [_]struct { []const u8, Node.Tag }{
    .{ "and", .@"and" }, .{ "or", .@"or" }, .{ "join", .@"or" }, .{ "not", .not }, .{ "xor", .xor },
};

/// Methods that leave a layer as it is: GPurify layers are merged.
const identities = [_][]const u8{ "merged", "merge", "clean", "dup", "polygons?", "is_deep?", "data" };

const Selection = struct { name: []const u8, how: Select, negate: bool, rest: bool = false };
const selections = [_]Selection{
    .{ .name = "interacting", .how = .interact, .negate = false },
    .{ .name = "not_interacting", .how = .interact, .negate = true },
    .{ .name = "inside", .how = .inside, .negate = false },
    .{ .name = "not_inside", .how = .inside, .negate = false, .rest = true },
    .{ .name = "outside", .how = .outside, .negate = false },
    .{ .name = "not_outside", .how = .outside, .negate = true },
    .{ .name = "overlapping", .how = .outside, .negate = true },
    .{ .name = "not_overlapping", .how = .outside, .negate = false },
    .{ .name = "covering", .how = .enclose, .negate = false },
    .{ .name = "not_covering", .how = .enclose, .negate = true },
};

const shapes = [_]struct { []const u8, Node.Tag }{
    .{ "holes", .holes },                   .{ "extents", .extents }, .{ "rectangles", .rectangles },
    .{ "non_rectangles", .non_rectangles }, .{ "squares", .squares }, .{ "non_squares", .non_squares },
};

/// Filters, each with its `without_` twin: the rest of the layer.
const Filter = struct { name: []const u8, tag: Node.Tag };
const filters = [_]Filter{
    .{ .name = "with_area", .tag = .with_area },
    .{ .name = "with_bbox_max", .tag = .with_bbox_max },
    .{ .name = "with_bbox_min", .tag = .with_bbox_min },
};

const CheckKind = struct {
    name: []const u8,
    /// Two layers: the receiver and the first argument.
    two: bool,
    euclidean: ?Check,
    projection: ?Check,
    /// The receiver is the outer layer: the operands swap.
    outer: bool = false,
};
const checks = [_]CheckKind{
    .{ .name = "width", .two = false, .euclidean = .width, .projection = .edge_width },
    .{ .name = "space", .two = false, .euclidean = .space, .projection = .facing_space },
    .{ .name = "notch", .two = false, .euclidean = .notch, .projection = null },
    .{ .name = "isolated", .two = false, .euclidean = .isolated, .projection = null },
    .{ .name = "iso", .two = false, .euclidean = .isolated, .projection = null },
    .{ .name = "separation", .two = true, .euclidean = .space2, .projection = .space_projection },
    .{ .name = "sep", .two = true, .euclidean = .space2, .projection = .space_projection },
    .{ .name = "enclosing", .two = true, .euclidean = .enclosing_euclidean, .projection = .enclosure, .outer = true },
    .{ .name = "enc", .two = true, .euclidean = .enclosing_euclidean, .projection = .enclosure, .outer = true },
    .{ .name = "enclosed", .two = true, .euclidean = .enclosed_euclidean, .projection = .enclosure },
    .{ .name = "overlap", .two = true, .euclidean = .overlap, .projection = null },
};

/// Options a check reads that change nothing GPurify measures.
const benign = [_][]const u8{ "shielded", "euclidian", "euclidean" };

/// `input`, `polygons` (and `source.` either): a drawn layer by GDS layer
/// and datatype; `labels` in a DRC script is refused, its texts no shapes.
pub fn input(r: *Reader, name: []const u8, a: []const Value) Fail!Value {
    if (eql(name, "labels") and r.mode == .drc) return r.refuse("labels (a text layer) in a DRC script", .{}, .E3821);
    const pair = try gdsPair(r, a);
    const n = try r.drawn(pair[0], pair[1]);
    if (eql(name, "labels")) try r.texts.put(r.arena, @backingInt(n), {});
    return .{ .layer = .{ .node = n, .edges = false } };
}

/// A binary operator with a layer on one side.
pub fn operator(r: *Reader, op: []const u8, left: Value, right: Value) Fail!Value {
    if (left != .layer or right != .layer) return r.refuse("`{s}` on {s} and {s}", .{ op, @tagName(left), @tagName(right) }, .E3821);
    const l = left.layer;
    const o = right.layer;
    const tag: Node.Tag = if (eql(op, "&")) .@"and" else if (eql(op, "|") or eql(op, "+")) .@"or" else if (eql(op, "-")) .not else if (eql(op, "^")) .xor else return r.refuse("`{s}` on layers", .{op}, .E3821);
    return boolean(r, tag, l, o);
}

/// `layer.name(a...)`.
pub fn method(r: *Reader, l: Layer, name: []const u8, a: []const Value) Fail!Value {
    for (booleans) |b| if (eql(name, b[0])) {
        if (a.len != 1 or a[0] != .layer) return r.refuse(".{s} wants one layer", .{name}, .E3802);
        return boolean(r, b[1], l, a[0].layer);
    };
    for (identities) |w| if (eql(name, w)) {
        if (a.len != 0) return r.refuse(".{s} with arguments", .{name}, .E3804);
        return .{ .layer = l };
    };
    if (eql(name, "output")) return output(r, .{ .layer = l }, a);
    if (eql(name, "forget")) return .nil;
    if (eql(name, "andnot")) {
        if (a.len != 1 or a[0] != .layer) return r.refuse(".andnot wants one layer", .{}, .E3802);
        const both = try boolean(r, .@"and", l, a[0].layer);
        const rest = try boolean(r, .not, l, a[0].layer);
        return .{ .split = .{ both.layer, rest.layer } };
    }
    if (std.mem.startsWith(u8, name, "split_") and !l.edges) {
        // `split_x(o)`: `[x(o), not_x(o)]`.
        const kept = try method(r, l, name["split_".len..], a);
        const rest = try method(r, l, try std.fmt.allocPrint(r.arena, "not_{s}", .{name["split_".len..]}), a);
        return .{ .split = .{ kept.layer, rest.layer } };
    }
    if (eql(name, "edges")) {
        if (l.edges) return .{ .layer = l };
        if (a.len != 0) return r.refuse(".edges with a mode", .{}, .E3804);
        return node(r, .edges, l.node, 0, true);
    }
    if (eql(name, "polygons") and !l.edges and a.len == 0) return .{ .layer = l };
    if (l.edges) return edgeMethod(r, l, name, a);
    for (selections) |s| if (eql(name, s.name)) {
        if (a.len != 1 or a[0] != .layer) return r.refuse(".{s} wants one layer (counts are not lowered)", .{name}, .E3804);
        if (a[0].layer.edges) return r.refuse(".{s} against an edge layer", .{name}, .E3804);
        const kept = try node(r, .select, l.node, try r.prog.list(r.arena, &.{ @backingInt(s.how), @intFromBool(s.negate), @backingInt(a[0].layer.node) }), false);
        // The rest of a merged layer's shapes: the layer less the shapes kept.
        if (s.rest) return boolean(r, .not, l, kept.layer);
        return kept;
    };
    for (shapes) |s| if (eql(name, s[0])) {
        if (a.len != 0) return r.refuse(".{s} with arguments", .{name}, .E3804);
        return node(r, s[1], l.node, 0, false);
    };
    for (filters) |f| if (eql(name, f.name) or (std.mem.startsWith(u8, name, "without") and eql(name["without".len..], f.name["with".len..]))) {
        const kept = try node(r, f.tag, l.node, try bounds(r, a, f.tag == .with_area, name), false);
        return if (eql(name, f.name)) kept else boolean(r, .not, l, kept.layer);
    };
    if (eql(name, "size") and r.holds(l.node)) return r.refuse(".size of a layer a variable holds, which it changes in place", .{}, .E3821);
    if (eql(name, "sized") or eql(name, "size")) return sized(r, l, a);
    if (eql(name, "ongrid")) {
        if (a.len != 1) return r.refuse(".ongrid with a grid per axis", .{}, .E3804);
        const pitch = try r.length(a[0], ".ongrid");
        _ = try r.unit();
        const g = state.mul(pitch, r.precision) orelse return r.refuse(".ongrid: a grid too large", .{}, .E3804);
        if (g.integer() == null or g.m <= 0) return r.refuse(".ongrid: a grid off the database unit", .{}, .E3806);
        return .{ .pairs = .{ .check = .off_grid, .a = l.node, .b = none, .limit = g } };
    }
    for (checks) |c| if (eql(name, c.name)) return check(r, l, c, a);
    return r.refuse("the method .{s}", .{name}, .E3821);
}

/// A method on a check's edge pairs: `output` writes them as a rule;
/// `.polygons` and then `.without_area(0)` drop no violation the rule
/// reports, and `with_angle(0 | 90)` on a projection width or space keeps
/// the edges along one axis.
pub fn pairsMethod(r: *Reader, p: Pairs, name: []const u8, a: []const Value) Fail!Value {
    if (eql(name, "output")) return output(r, .{ .pairs = p }, a);
    if (eql(name, "forget")) return .nil;
    if (eql(name, "polygons") and a.len == 0 and !p.polygons) {
        var q = p;
        q.polygons = true;
        return .{ .pairs = q };
    }
    // A zero-area marker is a pair of edges that touch: a distance of 0.
    if (eql(name, "without_area") and p.polygons and a.len == 1 and a[0] == .number and a[0].number.d.m == 0) {
        if (p.check != .enclosure and p.check != .space_projection) return r.refuse(".polygons.without_area(0) after .{s}", .{@tagName(p.check)}, .E3823);
        return .{ .pairs = p };
    }
    if (eql(name, "with_angle") and !p.polygons and (p.check == .edge_width or p.check == .facing_space)) {
        const tag = try axis(r, a);
        const tags = r.prog.nodes.items(.tag);
        if (tags[@backingInt(p.a)] == .horizontal or tags[@backingInt(p.a)] == .vertical) return r.refuse(".with_angle twice", .{}, .E3823);
        const e = try node(r, .edges, p.a, 0, true);
        var q = p;
        q.a = (try node(r, tag, e.layer.node, 0, true)).layer.node;
        return .{ .pairs = q };
    }
    return r.refuse(".{s} on a check's edge pairs", .{name}, .E3823);
}

/// An output category as a GPurify rule id: each character a rule id
/// cannot hold becomes `_`, and a category that starts with none of a
/// letter, digit or `_` gets `r_` in front.
pub fn category(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    const out = try arena.dupe(u8, if (text.len == 0) "_" else text);
    for (out) |*c| if (!(std.ascii.isAlphanumeric(c.*) or c.* == '_' or c.* == '.')) {
        c.* = '_';
    };
    if (out[0] == '.') return std.fmt.allocPrint(arena, "r_{s}", .{out});
    assert(out.len > 0);
    return out;
}

// ---- private ----

/// `with_angle(0)` or `with_angle(90)`: the horizontal or vertical edges,
/// either direction.
fn axis(r: *Reader, a: []const Value) Fail!Node.Tag {
    if (a.len != 1 or a[0] != .number) return r.refuse(".with_angle other than of one angle", .{}, .E3804);
    const deg = a[0].number.d.integer() orelse return r.refuse(".with_angle of a fractional angle", .{}, .E3804);
    if (deg == 0 or deg == 180) return .horizontal;
    if (deg == 90) return .vertical;
    return r.refuse(".with_angle({d})", .{deg}, .E3804);
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn node(r: *Reader, tag: Node.Tag, a: NodeId, b: u32, edges: bool) Fail!Value {
    return .{ .layer = .{ .node = try r.prog.node(r.arena, .{ .tag = tag, .a = @backingInt(a), .b = b }), .edges = edges } };
}

fn boolean(r: *Reader, tag: Node.Tag, l: Layer, o: Layer) Fail!Value {
    if (l.edges and !o.edges) {
        // Edges against polygons: the parts inside (the boundary counted) or outside.
        switch (tag) {
            .@"and" => {
                const inside = try node(r, .inside_part, l.node, @backingInt(o.node), true);
                const on = try node(r, .coincident, l.node, @backingInt(o.node), true);
                return node(r, .@"or", inside.layer.node, @backingInt(on.layer.node), true);
            },
            .not => return node(r, .outside_part, l.node, @backingInt(o.node), true),
            else => return r.refuse("`{s}` of an edge layer and a polygon layer", .{@tagName(tag)}, .E3804),
        }
    }
    if (l.edges != o.edges) return r.refuse("`{s}` of a polygon layer and an edge layer", .{@tagName(tag)}, .E3804);
    if (l.edges and tag == .xor) return r.refuse("XOR of edge layers", .{}, .E3804);
    return node(r, tag, l.node, @backingInt(o.node), l.edges);
}

fn edgeMethod(r: *Reader, l: Layer, name: []const u8, a: []const Value) Fail!Value {
    assert(l.edges);
    if (eql(name, "with_length") or eql(name, "without_length")) {
        const kept = try node(r, .with_length, l.node, try bounds(r, a, false, name), true);
        return if (eql(name, "with_length")) kept else boolean(r, .not, l, kept.layer);
    }
    if (eql(name, "with_angle") or eql(name, "without_angle")) {
        const kept = try node(r, try axis(r, a), l.node, 0, true);
        return if (eql(name, "with_angle")) kept else boolean(r, .not, l, kept.layer);
    }
    if (eql(name, "inside_part") or eql(name, "outside_part") or eql(name, "interacting") or eql(name, "not_interacting")) {
        if (a.len != 1 or a[0] != .layer or a[0].layer.edges) return r.refuse(".{s} wants one polygon layer", .{name}, .E3804);
        if (eql(name, "inside_part")) return node(r, .inside_part, l.node, @backingInt(a[0].layer.node), true);
        if (eql(name, "outside_part")) {
            // KLayout's outside part keeps the parts on the boundary.
            const out = try node(r, .outside_part, l.node, @backingInt(a[0].layer.node), true);
            const on = try node(r, .coincident, l.node, @backingInt(a[0].layer.node), true);
            return node(r, .@"or", out.layer.node, @backingInt(on.layer.node), true);
        }
        return node(r, .select, l.node, try r.prog.list(r.arena, &.{ @backingInt(Select.interact), @intFromBool(eql(name, "not_interacting")), @backingInt(a[0].layer.node) }), true);
    }
    if (eql(name, "extended") or eql(name, "extended_out") or eql(name, "extended_in")) {
        var parts = [4]Dec{ .{ .m = 0, .e = 0 }, .{ .m = 0, .e = 0 }, .{ .m = 0, .e = 0 }, .{ .m = 0, .e = 0 } };
        if (eql(name, "extended")) {
            if (a.len < 1 or a.len > 4) return r.refuse(".extended with {d} arguments", .{a.len}, .E3804);
            if (a.len == 1) parts = .{ parts[0], parts[0], try r.length(a[0], ".extended"), parts[0] };
            if (a.len > 1) for (a, 0..) |v, k| {
                parts[k] = try r.length(v, ".extended");
            };
        } else {
            if (a.len != 1) return r.refuse(".{s} wants one length", .{name}, .E3802);
            parts[if (eql(name, "extended_out")) 2 else 3] = try r.length(a[0], name);
        }
        var ids: [4]u32 = undefined;
        for (parts, &ids) |d, *id| id.* = @backingInt(try r.prog.number(r.arena, d));
        const out = try node(r, .extended, l.node, try r.prog.list(r.arena, &ids), false);
        return out;
    }
    if (eql(name, "polygons")) return r.refuse(".polygons of an edge layer", .{}, .E3804);
    return r.refuse("the edge method .{s}", .{name}, .E3821);
}

/// `with_x(min, max)`: `min <= x < max`, a `nil` side open; one value is
/// that value exactly.
fn bounds(r: *Reader, a: []const Value, area: bool, name: []const u8) Fail!u32 {
    if (a.len == 1 and a[0] == .range) {
        const lo: Value = .{ .number = a[0].range.lo };
        const hi: Value = .{ .number = a[0].range.hi };
        return bounds(r, &.{ lo, hi }, area, name);
    }
    if (a.len == 0 or a.len > 2) return r.refuse(".{s} with {d} arguments", .{ name, a.len }, .E3804);
    var row: [4]u32 = undefined;
    var n: usize = 0;
    for (a, 0..) |v, k| {
        if (v == .nil) continue;
        const d = if (area) try r.area(v, name) else try r.length(v, name);
        const cmp: Cmp = if (a.len == 1) .eq else if (k == 0) .ge else .lt;
        row[n] = @backingInt(cmp);
        row[n + 1] = @backingInt(try r.prog.number(r.arena, d));
        n += 2;
    }
    if (n == 0) return r.refuse(".{s} with no bound", .{name}, .E3804);
    assert(n == 2 or n == 4);
    return r.prog.list(r.arena, row[0..n]);
}

fn sized(r: *Reader, l: Layer, a: []const Value) Fail!Value {
    if (l.edges) return r.refuse(".sized of an edge layer", .{}, .E3804);
    if (a.len == 0 or a.len > 2) return r.refuse(".sized with {d} arguments", .{a.len}, .E3804);
    if (a.len == 2 and a[1] != .number) return r.refuse(".sized with a mode", .{}, .E3804);
    if (a.len == 2) {
        const dx = try r.prog.number(r.arena, try r.length(a[0], ".sized"));
        const dy = try r.prog.number(r.arena, try r.length(a[1], ".sized"));
        return node(r, .size_xy, l.node, try r.prog.list(r.arena, &.{ @backingInt(dx), @backingInt(dy) }), false);
    }
    const d = try r.prog.number(r.arena, try r.length(a[0], ".sized"));
    return node(r, .size, l.node, try r.prog.list(r.arena, &.{ @backingInt(d), @backingInt(program.SizeMode.plain) }), false);
}

fn check(r: *Reader, l: Layer, c: CheckKind, a: []const Value) Fail!Value {
    if (l.edges) return r.refuse(".{s} on an edge layer", .{c.name}, .E3804);
    const first: usize = @intFromBool(c.two);
    if (a.len < first + 1) return r.refuse(".{s} without a limit", .{c.name}, .E3802);
    if (c.two and (a[0] != .layer or a[0].layer.edges)) return r.refuse(".{s} wants a polygon layer first", .{c.name}, .E3804);
    const limit = try r.length(a[first], c.name);
    var projection = false;
    for (a[first + 1 ..]) |opt| switch (opt) {
        .word => |w| {
            if (eql(w, "projection")) {
                projection = true;
                continue;
            }
            for (benign) |b| {
                if (eql(w, b)) break;
            } else return r.refuse(".{s} with the option {s}", .{ c.name, w }, .E3804);
        },
        .angle => |n| if (n.d.integer() != 90) return r.refuse(".{s} with angle_limit other than 90", .{c.name}, .E3804),
        .nil => {},
        else => return r.refuse(".{s} with an option of {s}", .{ c.name, @tagName(opt) }, .E3804),
    };
    const kind = (if (projection) c.projection else c.euclidean) orelse return r.refuse(".{s} with the projection metric", .{c.name}, .E3804);
    if (!c.two) return .{ .pairs = .{ .check = kind, .a = l.node, .b = none, .limit = limit } };
    const other = a[0].layer.node;
    // A layer against itself: the space between its shapes, a notch included.
    if (other == l.node and kind == .space2) return .{ .pairs = .{ .check = .space, .a = l.node, .b = none, .limit = limit } };
    const inner = if (c.outer) other else l.node;
    const outer = if (c.outer) l.node else other;
    return .{ .pairs = .{ .check = kind, .a = inner, .b = @backingInt(outer), .limit = limit } };
}

/// `x.output("category", "description")`: a rule of one check, or of one
/// layer every shape of which is a violation (an edge layer's each edge,
/// as a box one database unit wide on the side away from its shape).
fn output(r: *Reader, v: Value, a: []const Value) Fail!Value {
    if (a.len == 0 or a.len > 2 or a[0] != .string) return r.refuse(".output to a layer or report other than a category", .{}, .E3804);
    // The description is only the rule's comment: a `#{...}` in it stays as written.
    if (a[0].string.interp or a[a.len - 1] != .string) return r.refuse(".output with an interpolated or computed name", .{}, .E3801);
    const base = try category(r.arena, a[0].string.text);
    const key = try std.ascii.allocLowerString(r.arena, base);
    const seen = r.outputs.get(key) orelse 0;
    try r.outputs.put(r.arena, key, seen + 1);
    const id = if (seen == 0) base else try std.fmt.allocPrint(r.arena, "{s}._{d}", .{ base, seen + 1 });
    const comment: u32 = if (a.len == 2 and a[1].string.text.len > 0) @backingInt(try r.prog.intern(r.arena, oneLine(a[1].string.text))) else none;
    try r.prog.stmt(r.arena, .rule_begin, r.where(), @backingInt(try r.prog.intern(r.arena, id)), comment);
    switch (v) {
        .layer => |l| {
            // An edge is drawn as a box one database unit out of its shape.
            const shown = if (!l.edges) l.node else blk: {
                const zero = @backingInt(try r.prog.number(r.arena, .{ .m = 0, .e = 0 }));
                const unit = @backingInt(try r.prog.number(r.arena, try r.unit()));
                break :blk (try node(r, .extended, l.node, try r.prog.list(r.arena, &.{ zero, zero, unit, zero }), false)).layer.node;
            };
            try r.prog.stmt(r.arena, .output, r.where(), @backingInt(shown), 0);
        },
        .pairs => |p| {
            const lim = try r.prog.number(r.arena, p.limit);
            try r.prog.stmt(r.arena, .check, r.where(), @backingInt(p.check), try r.prog.list(r.arena, &.{ @backingInt(p.a), p.b, @backingInt(lim) }));
        },
        else => unreachable,
    }
    try r.prog.stmt(r.arena, .rule_end, r.where(), 0, 0);
    return .nil;
}

/// A description on one line: a newline would end the comment it becomes.
fn oneLine(text: []const u8) []const u8 {
    const end = std.mem.indexOfAny(u8, text, "\r\n") orelse text.len;
    return text[0..end];
}

/// The (layer, datatype) an `input` names: `(l)`, `(l, d)`, `"l"` or `"l/d"`.
fn gdsPair(r: *Reader, a: []const Value) Fail![2]u32 {
    if (a.len == 0) return r.refuse("input with no layer", .{}, .E3802);
    if (a.len > 2) return r.refuse("input of more than one layer", .{}, .E3804);
    if (a[0] == .string) {
        if (a.len != 1 or a[0].string.interp) return r.refuse("input by a computed name", .{}, .E3801);
        const t = a[0].string.text;
        const slash = std.mem.indexOfScalar(u8, t, '/');
        const l = std.fmt.parseInt(u32, if (slash) |i| t[0..i] else t, 10) catch return r.refuse("input by layer name \"{s}\"", .{t}, .E3804);
        const d = if (slash) |i| std.fmt.parseInt(u32, t[i + 1 ..], 10) catch return r.refuse("input \"{s}\"", .{t}, .E3804) else 0;
        return .{ l, d };
    }
    var out = [2]u32{ 0, 0 };
    for (a, 0..) |v, k| {
        if (v != .number or v.number.float) return r.refuse("input with an argument of {s}", .{@tagName(v)}, .E3804);
        out[k] = std.math.cast(u32, v.number.d.integer() orelse -1) orelse return r.refuse("input with a negative or fractional number", .{}, .E3804);
    }
    return out;
}

// ---- tests ----

test "an output category becomes a rule id GPurify spells" {
    // Oracle: hand-derived from the rule-id alphabet (letters, digits, `_`, `.`).
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("m1.1", try category(a, "m1.1"));
    try std.testing.expectEqualStrings("poly.1a_b", try category(a, "poly.1a/b"));
    try std.testing.expectEqualStrings("r_.x", try category(a, ".x"));
}
