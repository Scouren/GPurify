//! `Node` rows → a GPurify layer expression, with what it holds (shapes or
//! edges). Each operation maps to the GPurify operation whose result the
//! source language describes the same way; an operation with no such
//! counterpart, or one applied to the wrong kind of layer, refuses the
//! statement (E3804) naming the operation. Cites
//! docs/src/reference/deck/svrf.md (Layer operations) and
//! docs/src/reference/deck/layers.md for each GPurify result.
//!
//! Contents:
//! - `pub fn print(s: *State, n: NodeId, out: *std.ArrayList(u8)) Fail!Kind`
//! - `pub fn operand(s: *State, n: NodeId, out: *std.ArrayList(u8)) Fail!Kind`

const std = @import("std");
const assert = std.debug.assert;
const program = @import("../program.zig");
const NodeId = program.NodeId;
const Node = program.Node;
const Select = program.Select;
const SizeMode = program.SizeMode;
const Cmp = program.Cmp;
const state = @import("state.zig");
const State = state.State;
const Kind = state.Kind;
const Fail = state.Fail;
const num = @import("num.zig");

/// Appends node `n` as a GPurify expression to `out`.
pub fn print(s: *State, n: NodeId, out: *std.ArrayList(u8)) Fail!Kind {
    const i = @backingInt(n);
    assert(i < s.prog.nodes.len);
    const node = s.prog.nodes.get(i);
    const a: NodeId = @fromBackingInt(@intCast(node.a));
    switch (node.tag) {
        .layer => {
            const l = try s.lookup(@fromBackingInt(@intCast(node.a)));
            try out.appendSlice(s.arena, l.gp);
            return l.kind;
        },
        .@"and", .@"or", .not => {
            const b: NodeId = @fromBackingInt(@intCast(node.b));
            const ka = try operand(s, a, out);
            try out.appendSlice(s.arena, switch (node.tag) {
                .@"and" => " and ",
                .@"or" => " or ",
                else => " not ",
            });
            const kb = try operand(s, b, out);
            if (ka != kb) return s.refuse(try std.fmt.allocPrint(s.arena, "{s} of a polygon layer and an edge layer", .{upper(node.tag)}), .E3804);
            return ka;
        },
        .xor => {
            // (a not b) or (b not a): the area one covers and the other does not.
            const b: NodeId = @fromBackingInt(@intCast(node.b));
            try out.appendSlice(s.arena, "(");
            const ka = try operand(s, a, out);
            try out.appendSlice(s.arena, " not ");
            const kb = try operand(s, b, out);
            try out.appendSlice(s.arena, ") or (");
            _ = try operand(s, b, out);
            try out.appendSlice(s.arena, " not ");
            _ = try operand(s, a, out);
            try out.appendSlice(s.arena, ")");
            if (ka != .polygon or kb != .polygon) return s.refuse("XOR of edge layers", .E3804);
            return .polygon;
        },
        .size => {
            const row = s.prog.items(node.b);
            const amount = s.prog.num(@fromBackingInt(@intCast(row[0])));
            try polygon(s, a, out, "SIZE");
            const grow = try s.length(amount);
            const shrink = try s.length(num.negated(amount));
            switch (@as(SizeMode, @fromBackingInt(@intCast(row[1])))) {
                .plain => try out.print(s.arena, ".sized({s})", .{grow}),
                .underover => try out.print(s.arena, ".sized({s}).sized({s})", .{ shrink, grow }),
                .overunder => try out.print(s.arena, ".sized({s}).sized({s})", .{ grow, shrink }),
            }
            return .polygon;
        },
        .select => return select(s, node, out),
        .holes, .extents, .rectangles => {
            try polygon(s, a, out, upper(node.tag));
            try out.appendSlice(s.arena, switch (node.tag) {
                .holes => ".holes()",
                .extents => ".extents()",
                else => ".rectangles()",
            });
            return .polygon;
        },
        .extent => {
            try out.appendSlice(s.arena, "extent()");
            return .polygon;
        },
        .with_area, .with_length => {
            const area = node.tag == .with_area;
            const k = try operand(s, a, out);
            if (k != (if (area) Kind.polygon else Kind.edge)) return s.refuse(if (area) "AREA of an edge layer" else "LENGTH of a polygon layer", .E3804);
            try out.appendSlice(s.arena, if (area) ".with_area(" else ".with_length(");
            try bounds(s, node.b, area, out);
            try out.appendSlice(s.arena, ")");
            return k;
        },
        .coincident => {
            try edges(s, a, out);
            try out.appendSlice(s.arena, " and ");
            try edges(s, @fromBackingInt(@intCast(node.b)), out);
            return .edge;
        },
        .inside_part, .outside_part => {
            try edges(s, a, out);
            try out.appendSlice(s.arena, if (node.tag == .inside_part) ".inside_part(" else ".outside_part(");
            if (try print(s, @fromBackingInt(@intCast(node.b)), out) != .polygon) return s.refuse("INSIDE EDGE or OUTSIDE EDGE against an edge layer", .E3804);
            try out.appendSlice(s.arena, ")");
            return .edge;
        },
        .expand_out => {
            if (try operand(s, a, out) != .edge) return s.refuse("EXPAND EDGE of a polygon layer", .E3804);
            const by = s.prog.num(@fromBackingInt(@intCast(node.b)));
            if (by.m <= 0) return s.refuse("EXPAND EDGE by 0 or less", .E3804);
            try out.print(s.arena, ".extended(begin: 0um, end: 0um, out: {s}, in: 0um)", .{try s.length(by)});
            return .polygon;
        },
        .edges => {
            try polygon(s, a, out, "edges");
            try out.appendSlice(s.arena, ".edges()");
            return .edge;
        },
        .size_xy => {
            const row = s.prog.items(node.b);
            const dx = s.prog.num(@fromBackingInt(@intCast(row[0])));
            const dy = s.prog.num(@fromBackingInt(@intCast(row[1])));
            if ((dx.m < 0 and dy.m > 0) or (dx.m > 0 and dy.m < 0)) return s.refuse("sized(dx, dy) growing one way and shrinking the other", .E3804);
            try polygon(s, a, out, "sized");
            try out.print(s.arena, ".sized({s}, {s})", .{ try s.length(dx), try s.length(dy) });
            return .polygon;
        },
        .with_width, .with_bbox_max, .with_bbox_min => {
            try polygon(s, a, out, @tagName(node.tag));
            try out.print(s.arena, ".{s}(", .{@tagName(node.tag)});
            try bounds(s, node.b, false, out);
            try out.appendSlice(s.arena, ")");
            return .polygon;
        },
        .squares, .non_rectangles, .non_squares => {
            try polygon(s, a, out, @tagName(node.tag));
            try out.print(s.arena, ".{s}()", .{@tagName(node.tag)});
            return .polygon;
        },
        .horizontal, .vertical => {
            if (try operand(s, a, out) != .edge) return s.refuse("an axis selection of a polygon layer", .E3804);
            try out.print(s.arena, ".{s}()", .{@tagName(node.tag)});
            return .edge;
        },
        .extended => {
            if (try operand(s, a, out) != .edge) return s.refuse("extended of a polygon layer", .E3804);
            const row = s.prog.items(node.b);
            assert(row.len == 4);
            var parts: [4][]const u8 = undefined;
            for (row, &parts) |id, *part| {
                const d = s.prog.num(@fromBackingInt(@intCast(id)));
                if (d.m < 0) return s.refuse("extended by a negative length", .E3804);
                part.* = try s.length(d);
            }
            if (s.prog.num(@fromBackingInt(@intCast(row[2]))).m == 0 and s.prog.num(@fromBackingInt(@intCast(row[3]))).m == 0) return s.refuse("extended with no width out or in", .E3804);
            try out.print(s.arena, ".extended(begin: {s}, end: {s}, out: {s}, in: {s})", .{ parts[0], parts[1], parts[2], parts[3] });
            return .polygon;
        },
    }
}

/// An operand: parenthesised when it is an operator, so the GPurify
/// left-to-right reading keeps the tree's shape and an operation after it
/// applies to the whole.
pub fn operand(s: *State, n: NodeId, out: *std.ArrayList(u8)) Fail!Kind {
    const tag = s.prog.nodes.items(.tag)[@backingInt(n)];
    const wrap = switch (tag) {
        .@"and", .@"or", .not, .xor, .coincident => true,
        else => false,
    };
    if (wrap) try out.appendSlice(s.arena, "(");
    const k = try print(s, n, out);
    if (wrap) try out.appendSlice(s.arena, ")");
    return k;
}

// ---- private ----

fn polygon(s: *State, n: NodeId, out: *std.ArrayList(u8), what: []const u8) Fail!void {
    if (try operand(s, n, out) != .polygon) return s.refuse(try std.fmt.allocPrint(s.arena, "{s} of an edge layer", .{what}), .E3804);
}

/// An operand as edges: a polygon layer's boundary.
fn edges(s: *State, n: NodeId, out: *std.ArrayList(u8)) Fail!void {
    if (try operand(s, n, out) == .polygon) try out.appendSlice(s.arena, ".edges()");
}

fn select(s: *State, node: Node, out: *std.ArrayList(u8)) Fail!Kind {
    const row = s.prog.items(node.b);
    const how: Select = @fromBackingInt(@intCast(row[0]));
    const negate = row[1] == 1;
    const k = try operand(s, @fromBackingInt(@intCast(node.a)), out);
    const op: []const u8 = switch (how) {
        .interact => if (negate) "not_interacting" else "interacting",
        .inside => if (negate) "" else "inside",
        .outside => if (negate) "overlapping" else "outside",
        .enclose => if (negate) "not_covering" else "covering",
    };
    const word = try std.ascii.allocUpperString(s.arena, @tagName(how));
    if (op.len == 0) return s.refuse(try std.fmt.allocPrint(s.arena, "NOT {s}", .{word}), .E3804);
    if (k == .edge and how != .interact) return s.refuse(try std.fmt.allocPrint(s.arena, "{s} of an edge layer", .{word}), .E3804);
    try out.print(s.arena, ".{s}(", .{op});
    if (try print(s, @fromBackingInt(@intCast(row[2])), out) != .polygon) return s.refuse(try std.fmt.allocPrint(s.arena, "{s} against an edge layer", .{word}), .E3804);
    try out.appendSlice(s.arena, ")");
    return k;
}

/// `[n, (Cmp, NumId) * n]` as GPurify bounds: `< 1um2` or `>= 0.3um, < 2um`.
fn bounds(s: *State, offset: u32, area: bool, out: *std.ArrayList(u8)) Fail!void {
    const row = s.prog.items(offset);
    assert(row.len == 2 or row.len == 4);
    var k: usize = 0;
    while (k < row.len) : (k += 2) {
        const cmp: Cmp = @fromBackingInt(@intCast(row[k]));
        const value = s.prog.num(@fromBackingInt(@intCast(row[k + 1])));
        const sym = switch (cmp) {
            .lt => "<",
            .le => "<=",
            .gt => ">",
            .ge => ">=",
            .eq => "==",
            .ne => return s.refuse("a != constraint", .E3804),
        };
        if (k > 0) try out.appendSlice(s.arena, ", ");
        try out.print(s.arena, "{s} {s}", .{ sym, if (area) try s.area(value) else try s.length(value) });
    }
}

fn upper(tag: Node.Tag) []const u8 {
    return switch (tag) {
        .@"and" => "AND",
        .@"or" => "OR",
        .not => "NOT",
        .holes => "HOLES",
        .extents => "EXTENTS",
        .extent => "EXTENT",
        .rectangles => "RECTANGLE",
        else => @tagName(tag),
    };
}
