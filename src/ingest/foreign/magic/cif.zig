//! A Magic `cifinput` section → each type's layer expression. One style
//! is read (`--rd cifinput=<style>`, else the first), under its first
//! variant. `calma NAME layer datatype` names a GDS layer; `layer type
//! NAMES` and `templayer name NAMES` start from the union of named
//! layers, and `and`, `and-not`, `or`, `grow` and `shrink` follow. A
//! `copyup` target holds what subcells pass up: GPurify reads the layout
//! flat, where the layer it copies is already there, so a target reads
//! as nothing. Any other operation refuses its type. In: the section's
//! lines. Out: `Tech.defs`, `Tech.lambda`. Cites
//! docs/src/reference/deck/magic.md.
//!
//! Contents:
//! - `pub fn read(t: *Tech, head: u32, body: []const Line) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const NodeId = program.NodeId;
const Node = program.Node;
const tech_ = @import("tech.zig");
const Tech = tech_.Tech;
const Line = tech_.Line;
const Def = tech_.Def;
const Fail = tech_.Fail;
const Dec = @import("../../deck/units.zig").Dec;

/// The steps of a layer block GPurify lowers.
const Op = enum { @"and", @"and-not", @"or", grow, shrink, copyup, labels };

const Block = struct {
    line: u32,
    /// The type's index, or null for a `templayer`.
    type: ?u16,
    name: []const u8,
    names: []const u8,
    steps: []const Line,
};

/// The GDS pairs a CIF layer name reads, or why it cannot be read.
const Calma = union(enum) { pairs: []const [2]u16, refused: []const u8 };

const Style = struct {
    t: *Tech,
    calma: std.StringHashMapUnmanaged(Calma) = .empty,
    temps: std.StringHashMapUnmanaged(Def) = .empty,
    copyups: std.StringHashMapUnmanaged(void) = .empty,
    drawn: std.AutoHashMapUnmanaged(u32, NodeId) = .empty,
    unit: ?Dec = null,
};

/// Reads the chosen style of the `cifinput` section `body`.
pub fn read(t: *Tech, head: u32, body: []const Line) Allocator.Error!void {
    const want = define(t, "cifinput");
    var chosen: ?usize = null;
    for (body, 0..) |l, i| if (eql(l.words[0], "style") and l.words.len >= 2) {
        if (chosen == null and (want == null or eql(l.words[1], want.?))) {
            chosen = i;
        } else {
            t.line = l.line;
            try t.note(try std.fmt.allocPrint(t.arena, "cifinput style {s}: another reading of the GDS layers", .{l.words[1]}), .N3851);
        }
    };
    t.line = head;
    const at = chosen orelse return t.note(if (want) |w| try std.fmt.allocPrint(t.arena, "cifinput: no style {s}", .{w}) else "cifinput: no style", .E3802);
    var end = at + 1;
    while (end < body.len and !eql(body[end].words[0], "style")) end += 1;
    var s: Style = .{ .t = t };
    const style = body[at];
    // The first variant: `variants (),(vendor)` reads `()`.
    const variant: []const u8 = if (style.words.len >= 4 and eql(style.words[2], "variants")) firstVariant(style.words[3]) else "";
    var blocks: std.ArrayList(Block) = .empty;
    var on = true;
    var i = at + 1;
    while (i < end) : (i += 1) {
        const l = body[i];
        t.line = l.line;
        const w = l.words[0];
        if (eql(w, "variants")) {
            if (l.words.len != 2) {
                // Which lines the style reads from here on is not known.
                t.lambda = null;
                return t.note(try std.fmt.allocPrint(t.arena, "variants of {d} words: the style is not read", .{l.words.len}), .E3802);
            }
            on = (eql(l.words[1], "*") or hasVariant(l.words[1], variant));
            continue;
        }
        if (!on) continue;
        if (eql(w, "layer") or eql(w, "templayer")) {
            var j = i + 1;
            while (j < end and isStep(body[j].words[0])) j += 1;
            if (l.words.len != 3) {
                try t.note(try std.fmt.allocPrint(t.arena, "{s} of {d} words", .{ w, l.words.len }), .E3802);
                if (l.words.len > 1) {
                    const why: Def = .{ .refused = try std.fmt.allocPrint(t.arena, "{s}, whose cifinput layer was refused", .{l.words[1]}) };
                    if (eql(w, "templayer")) try s.temps.put(t.arena, l.words[1], why) else if (t.types.get(l.words[1])) |k| t.defs.items[k] = why;
                }
            } else if (eql(w, "layer") and t.types.get(l.words[1]) == null) {
                try t.note(try std.fmt.allocPrint(t.arena, "layer {s}: no such type", .{l.words[1]}), .E3807);
            } else {
                try blocks.append(t.arena, .{ .line = l.line, .type = if (eql(w, "layer")) t.types.get(l.words[1]).? else null, .name = l.words[1], .names = l.words[2], .steps = body[i + 1 .. j] });
            }
            i = j - 1;
            continue;
        }
        statement(&s, l) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => {
                try t.note(try std.fmt.allocPrint(t.arena, "{s}: {s}", .{ w, t.why.what }), t.why.code);
                if (eql(w, "scalefactor")) s.unit = null;
                const said = l.words.len > 1 and s.calma.contains(l.words[1]) and s.calma.get(l.words[1]).? == .refused;
                if (eql(w, "calma") and l.words.len > 1 and !said) try s.calma.put(t.arena, l.words[1], .{ .refused = try std.fmt.allocPrint(t.arena, "CIF layer {s}, a calma line of it refused", .{l.words[1]}) });
            },
        };
    }
    t.line = style.line;
    if (s.unit == null) t.lambda = null;
    if (s.unit == null) return t.note("cifinput: no scalefactor", .E3806);
    for (blocks.items) |b| for (b.steps) |st| if (eql(st.words[0], "copyup") and st.words.len == 2) try s.copyups.put(t.arena, st.words[1], {});
    for (blocks.items) |b| try block(&s, b);
}

// ---- private ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// The value of `--rd name=value`, if given.
fn define(t: *const Tech, name: []const u8) ?[]const u8 {
    for (t.defines) |d| if (d.len > name.len and std.mem.startsWith(u8, d, name) and d[name.len] == '=') return d[name.len + 1 ..];
    return null;
}

fn firstVariant(list: []const u8) []const u8 {
    const first = std.mem.sliceTo(list, ',');
    return std.mem.trim(u8, first, "()");
}

fn hasVariant(list: []const u8, v: []const u8) bool {
    var it = std.mem.splitScalar(u8, list, ',');
    while (it.next()) |x| if (eql(std.mem.trim(u8, x, "()"), v)) return true;
    return false;
}

/// Whether a line continues a layer block: any word but a style-level one.
fn isStep(w: []const u8) bool {
    const top = [_][]const u8{ "layer", "templayer", "calma", "scalefactor", "gridlimit", "options", "ignore", "variants", "style" };
    for (top) |x| if (eql(w, x)) return false;
    return true;
}

/// A style-level statement.
fn statement(s: *Style, l: Line) Fail!void {
    const t = s.t;
    const w = l.words[0];
    if (eql(w, "scalefactor")) {
        if (l.words.len < 2) return t.refuse("no factor", .{}, .E3802);
        const n = Dec.parse(l.words[1], false) orelse return t.refuse("the factor {s}", .{l.words[1]}, .E3801);
        const nm = l.words.len >= 3 and eql(l.words[2], "nanometers");
        if (l.words.len >= 3 and !nm) return t.refuse("scalefactor {s}", .{l.words[2]}, .E3804);
        // A CIF unit is a centimicron, or a nanometre when the line says so.
        s.unit = .{ .m = 1, .e = if (nm) -3 else -2 };
        t.lambda = .{ .m = n.m, .e = n.e + s.unit.?.e };
        return;
    }
    if (eql(w, "calma")) {
        if (l.words.len != 4) return t.refuse("calma of {d} words", .{l.words.len}, .E3802);
        if (eql(l.words[3], "*") or eql(l.words[2], "*")) {
            try s.calma.put(t.arena, l.words[1], .{ .refused = try std.fmt.allocPrint(t.arena, "CIF layer {s}, read from every datatype of GDS layer {s}", .{ l.words[1], l.words[2] }) });
            return t.refuse("{s} {s}: every datatype, which a GPurify layer cannot name", .{ l.words[1], l.words[2] }, .E3804);
        }
        var pairs: std.ArrayList([2]u16) = .empty;
        var ls = std.mem.splitScalar(u8, l.words[2], ',');
        while (ls.next()) |a| {
            var ds = std.mem.splitScalar(u8, l.words[3], ',');
            while (ds.next()) |d| try pairs.append(t.arena, .{
                std.fmt.parseInt(u16, a, 10) catch return t.refuse("the GDS layer {s}", .{a}, .E3801),
                std.fmt.parseInt(u16, d, 10) catch return t.refuse("the GDS datatype {s}", .{d}, .E3801),
            });
        }
        if (s.calma.get(l.words[1])) |old| switch (old) {
            .refused => return,
            .pairs => |ps| try pairs.appendSlice(t.arena, ps),
        };
        try s.calma.put(t.arena, l.words[1], .{ .pairs = pairs.items });
        return;
    }
    if (eql(w, "ignore")) return t.note(try std.fmt.allocPrint(t.arena, "ignore {s}: read into no type, as GPurify reads it", .{if (l.words.len > 1) l.words[1] else ""}), .N3854);
    if (eql(w, "gridlimit") or eql(w, "options")) return t.note(try std.fmt.allocPrint(t.arena, "{s}: how Magic snaps and names, no check", .{w}), .N3851);
    return t.refuse("a cifinput statement", .{}, .E3821);
}

/// Evaluates one layer block into its type or temporary layer.
fn block(s: *Style, b: Block) Allocator.Error!void {
    const t = s.t;
    t.line = b.line;
    const def = steps(s, b) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => blk: {
            try t.note(try std.fmt.allocPrint(t.arena, "{s} {s}: {s}", .{ if (b.type == null) "templayer" else "layer", b.name, t.why.what }), t.why.code);
            break :blk Def{ .refused = try std.fmt.allocPrint(t.arena, "{s}, whose cifinput layer was refused", .{b.name}) };
        },
    };
    if (b.type) |k| {
        t.defs.items[k] = try join(t, t.defs.items[k], def);
    } else if (s.temps.contains(b.name)) {
        try t.note(try std.fmt.allocPrint(t.arena, "templayer {s} twice", .{b.name}), .E3811);
        try s.temps.put(t.arena, b.name, .{ .refused = try std.fmt.allocPrint(t.arena, "{s}, which two templayers set", .{b.name}) });
    } else try s.temps.put(t.arena, b.name, def);
}

fn steps(s: *Style, b: Block) Fail!Def {
    const t = s.t;
    var cur = try names(s, b.names);
    for (b.steps) |st| {
        t.line = st.line;
        const op = std.meta.stringToEnum(Op, st.words[0]) orelse return t.refuse("{s}", .{st.words[0]}, .E3804);
        if (op == .labels) {
            try t.note(try std.fmt.allocPrint(t.arena, "labels {s}: texts, no check", .{if (st.words.len > 1) st.words[1] else ""}), .N3851);
            continue;
        }
        if (st.words.len != 2) return t.refuse("{s} of {d} words", .{ st.words[0], st.words.len }, .E3802);
        switch (op) {
            .@"and" => cur = try binary(t, .@"and", cur, try names(s, st.words[1])),
            .@"and-not" => cur = try binary(t, .not, cur, try names(s, st.words[1])),
            .@"or" => cur = try join(t, cur, try names(s, st.words[1])),
            .grow, .shrink => {
                const d = Dec.parse(st.words[1], op == .shrink) orelse return t.refuse("the distance {s}", .{st.words[1]}, .E3801);
                if (cur == .node) {
                    const by: Dec = .{ .m = d.m * s.unit.?.m, .e = d.e + s.unit.?.e };
                    const n = try t.prog.number(t.arena, by);
                    cur = .{ .node = try t.prog.node(t.arena, .{ .tag = .size, .a = @backingInt(cur.node), .b = try t.prog.list(t.arena, &.{ @backingInt(n), @backingInt(program.SizeMode.plain) }) }) };
                }
            },
            .copyup => try t.note(try std.fmt.allocPrint(t.arena, "copyup {s}: to the parent cell, which reads the layout flat", .{st.words[1]}), .N3854),
            .labels => unreachable,
        }
        if (cur == .refused) return t.refuse("{s}", .{cur.refused}, .E3807);
    }
    return cur;
}

/// The union of the CIF layers `list` names.
fn names(s: *Style, list: []const u8) Fail!Def {
    const t = s.t;
    var cur: Def = .empty;
    var it = std.mem.splitScalar(u8, list, ',');
    while (it.next()) |n| {
        const d: Def = if (s.temps.get(n)) |d| d else if (s.calma.get(n)) |c| switch (c) {
            .refused => |why| .{ .refused = why },
            .pairs => |ps| try gds(s, ps),
        } else if (s.copyups.contains(n)) .empty else blk: {
            // Magic names a CIF layer on first use; one no calma line fills stays empty.
            try t.note(try std.fmt.allocPrint(t.arena, "the CIF layer {s}, which no calma line maps: empty, as Magic reads it", .{n}), .N3854);
            break :blk .empty;
        };
        if (d == .refused) return t.refuse("{s}", .{d.refused}, .E3807);
        cur = try join(t, cur, d);
    }
    return cur;
}

/// The union of drawn GDS pairs, each declared once.
fn gds(s: *Style, ps: []const [2]u16) Fail!Def {
    const t = s.t;
    var cur: Def = .empty;
    for (ps) |p| {
        const key = @as(u32, p[0]) << 16 | p[1];
        const n = s.drawn.get(key) orelse blk: {
            const name = try t.fresh(try std.fmt.allocPrint(t.arena, "gds_{d}_{d}", .{ p[0], p[1] }));
            try t.prog.stmt(t.arena, .assign, t.where(), @backingInt(name), try t.prog.list(t.arena, &.{ p[0], p[1] }));
            const n = try t.prog.node(t.arena, .{ .tag = .layer, .a = @backingInt(name), .b = 0 });
            try s.drawn.put(t.arena, key, n);
            break :blk n;
        };
        cur = try join(t, cur, .{ .node = n });
    }
    assert(cur != .refused);
    return cur;
}

fn join(t: *Tech, a: Def, b: Def) Allocator.Error!Def {
    if (a == .refused) return a;
    if (b == .refused) return b;
    if (a == .empty) return b;
    if (b == .empty) return a;
    return .{ .node = try t.prog.node(t.arena, .{ .tag = .@"or", .a = @backingInt(a.node), .b = @backingInt(b.node) }) };
}

fn binary(t: *Tech, tag: Node.Tag, a: Def, b: Def) Allocator.Error!Def {
    assert(tag == .@"and" or tag == .not);
    if (a == .refused) return a;
    if (b == .refused) return b;
    if (a == .empty) return .empty;
    if (b == .empty) return if (tag == .@"and") .empty else a;
    return .{ .node = try t.prog.node(t.arena, .{ .tag = tag, .a = @backingInt(a.node), .b = @backingInt(b.node) }) };
}
