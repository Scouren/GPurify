//! What the KLayout script reader holds while it reads: the program it
//! appends to, the Ruby variables and globals by name, the values the
//! DSL's expressions compute (numbers exact, layers as program nodes,
//! checks as pending rows), the GPurify layer names taken, the drawn
//! layers by GDS pair, and the refusal of the statement being read. In:
//! the reader's calls. Out: `Program` rows. Cites
//! docs/src/reference/deck/klayout.md (Values).
//!
//! Contents:
//! - `pub const Num`, `pub const Str`, `pub const Layer`, `pub const Pairs`, `pub const Range`, `pub const Value`, `pub const Fail`,
//!   `pub const Why`, `pub const Mode`
//! - `pub const Reader`, `Reader.refuse`, `Reader.note`, `Reader.where`, `Reader.fresh`, `Reader.drawn`,
//!   `Reader.layerNode`, `Reader.length`, `Reader.area`, `Reader.lengthOf`
//! - `pub const control`
//! - `pub fn add(a: Dec, b: Dec) ?Dec`, `pub fn mul(a: Dec, b: Dec) ?Dec`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const Program = program.Program;
const NodeId = program.NodeId;
const StrId = program.StrId;
const Check = program.Check;
const Where = program.Where;
const Code = @import("../code.zig").Code;
const Dec = @import("../../deck/units.zig").Dec;
const num = @import("../lower/num.zig");

/// A Ruby number, exact: `float` for a literal with a point or exponent and
/// for every result of a unit method (`.um`), else an integer, which the
/// DSL reads as database units where a length goes.
pub const Num = struct { d: Dec, float: bool };

/// A Ruby string; `interp` when it holds `#{...}`, a text only Ruby computes.
pub const Str = struct { text: []const u8, interp: bool };

/// A DSL layer: a program node and whether it holds polygons or edges.
pub const Layer = struct { node: NodeId, edges: bool };

/// A check's edge pairs, held until an `output` writes them as a rule.
/// `b` is a `NodeId` or `program.none`; `limit` is in micrometres;
/// `polygons` once `.polygons` made them marker polygons.
pub const Pairs = struct { check: Check, a: NodeId, b: u32, limit: Dec, polygons: bool = false };

/// `lo .. hi`: as a filter's bounds, `lo <= x < hi`.
pub const Range = struct { lo: Num, hi: Num };

/// What an expression computes. `word` is a DSL option or metric by name
/// (`euclidian`, `whole_edges`), `angle` an `angle_limit`, `ruby` a value
/// only Ruby computes, named for the refusal of whatever reads it.
pub const Value = union(enum) {
    nil,
    boolean: bool,
    number: Num,
    string: Str,
    layer: Layer,
    pairs: Pairs,
    range: Range,
    /// The two layers `andnot` or a `split_` method gives.
    split: [2]Layer,
    word: []const u8,
    angle: Num,
    /// `source`: the layout, whose `polygons`, `input` and `labels` are the
    /// DSL's own.
    source,
    ruby: []const u8,
    /// A variable whose assignment was refused, by name: whatever reads
    /// it is refused too (E3807).
    refused: []const u8,
};

/// Statements that change no check: run control, reports, logging.
pub const control = [_][]const u8{
    "source",         "report",   "target",   "deep",     "flat",    "tiles",  "tile_size", "tile_borders",
    "no_borders",     "threads",  "verbose",  "silent",   "log",     "info",   "warn",      "puts",
    "print",          "p",        "require",  "log_file", "profile", "logger", "error",     "report_netlist",
    "target_netlist", "lvs_data", "verbose?", "netlist",  "flatten", "exit",   "mode",
};

/// A statement's reading stops: `Reader.why` says why.
pub const Fail = error{Refused} || Allocator.Error;

/// The reason the statement being read is refused (an `E` code) or noted.
pub const Why = struct { what: []const u8, code: Code };

/// Which script the reader reads: a DRC script writes rules, an LVS script
/// also connectivity, devices and compare options.
pub const Mode = enum(u8) { drc, lvs };

/// One script's reading.
pub const Reader = struct {
    arena: Allocator,
    prog: *Program,
    mode: Mode,
    file: u16,
    /// Database units per micrometre: an integer length is that many units.
    precision: Dec,
    /// The line of the statement being read.
    line: u32 = 1,
    vars: std.StringHashMapUnmanaged(Value) = .empty,
    globals: std.StringHashMapUnmanaged(Value) = .empty,
    /// Layer names the rows declare.
    taken: std.StringHashMapUnmanaged(void) = .empty,
    /// (GDS layer << 16 | datatype) → the node of the drawn layer.
    pairs: std.AutoHashMapUnmanaged(u32, NodeId) = .empty,
    /// The nodes of `labels` layers: text, which only `connect` reads.
    texts: std.AutoHashMapUnmanaged(u32, void) = .empty,
    /// Output category → how many outputs wrote it.
    outputs: std.StringHashMapUnmanaged(u32) = .empty,
    /// The `assign` row and node the statement being read declared, which
    /// an assignment renames after its variable.
    last_drawn: ?struct { row: u32, node: NodeId } = null,
    why: Why = .{ .what = "", .code = .E3821 },

    pub fn refuse(r: *Reader, comptime fmt: []const u8, args: anytype, code: Code) Fail {
        assert(code.refuses());
        r.why = .{ .what = try std.fmt.allocPrint(r.arena, fmt, args), .code = code };
        return error.Refused;
    }

    /// Appends a `not_lowered` row for the statement being read.
    pub fn note(r: *Reader, what: []const u8, code: Code) Allocator.Error!void {
        try r.prog.refuse(r.arena, r.where(), what, code);
    }

    pub fn where(r: *const Reader) Where {
        assert(r.line > 0);
        return .{ .file = r.file, .line = r.line };
    }

    /// A layer name built from `base` that no row declares yet.
    pub fn fresh(r: *Reader, base: []const u8) Allocator.Error!StrId {
        var name = base;
        var k: u32 = 2;
        while (r.taken.contains(name)) : (k += 1) {
            assert(k < 1 << 20);
            name = try std.fmt.allocPrint(r.arena, "{s}_{d}", .{ base, k });
        }
        try r.taken.put(r.arena, name, {});
        return r.prog.intern(r.arena, name);
    }

    /// The node of drawn layer (`layer`, `datatype`), declared by an
    /// `assign` row on first use.
    pub fn drawn(r: *Reader, layer: u32, datatype: u32) Fail!NodeId {
        if (layer > std.math.maxInt(u16) or datatype > std.math.maxInt(u16)) return r.refuse("layer {d}/{d}: a GDS number above 65535", .{ layer, datatype }, .E3804);
        const key = layer << 16 | datatype;
        if (r.pairs.get(key)) |n| return n;
        const name = try r.fresh(try std.fmt.allocPrint(r.arena, "gds_{d}_{d}", .{ layer, datatype }));
        const row: u32 = @intCast(r.prog.stmts.len);
        try r.prog.stmt(r.arena, .assign, r.where(), @backingInt(name), try r.prog.list(r.arena, &.{ layer, datatype }));
        const n = try r.layerNode(name);
        try r.pairs.put(r.arena, key, n);
        r.last_drawn = .{ .row = row, .node = n };
        return n;
    }

    /// A node naming layer `name`.
    pub fn layerNode(r: *Reader, name: StrId) Allocator.Error!NodeId {
        return r.prog.node(r.arena, .{ .tag = .layer, .a = @backingInt(name), .b = 0 });
    }

    /// `n` as a length in micrometres: a float as written, an integer as
    /// that many database units.
    pub fn lengthOf(r: *Reader, n: Num) Fail!Dec {
        if (n.float) return n.d;
        return mul(n.d, num.gridOf(r.precision).?) orelse r.refuse("a length too large", .{}, .E3804);
    }

    /// The value `v` as a length in micrometres; `what` names the argument.
    pub fn length(r: *Reader, v: Value, what: []const u8) Fail!Dec {
        return switch (v) {
            .number => |n| r.lengthOf(n),
            else => r.refuse("{s}: wants a length, got {s}", .{ what, @tagName(v) }, .E3802),
        };
    }

    /// The value `v` as an area in square micrometres: a float as written,
    /// an integer as that many square database units.
    pub fn area(r: *Reader, v: Value, what: []const u8) Fail!Dec {
        const n = switch (v) {
            .number => |n| n,
            else => return r.refuse("{s}: wants an area, got {s}", .{ what, @tagName(v) }, .E3802),
        };
        if (n.float) return n.d;
        const g = num.gridOf(r.precision).?;
        return mul(n.d, mul(g, g) orelse return r.refuse("an area too large", .{}, .E3804)) orelse r.refuse("an area too large", .{}, .E3804);
    }
};

/// `a + b`, exact; null when it does not fit.
pub fn add(a: Dec, b: Dec) ?Dec {
    const e = @min(a.e, b.e);
    const x = a.at(e) orelse return null;
    const y = b.at(e) orelse return null;
    const s = @addWithOverflow(x, y);
    return if (s[1] == 0) .{ .m = s[0], .e = e } else null;
}

/// `a * b`, exact; null when it does not fit.
pub fn mul(a: Dec, b: Dec) ?Dec {
    const m = @mulWithOverflow(a.m, b.m);
    if (m[1] != 0) return null;
    const e = @addWithOverflow(a.e, b.e);
    return if (e[1] == 0) .{ .m = m[0], .e = e[0] } else null;
}

// ---- tests ----

test "decimal sums and products are exact" {
    // Oracle: hand-derived: 0.5 + 0.035 = 0.535 and 0.5 * (0.09 - 0.001) = 0.0445.
    const half: Dec = .{ .m = 5, .e = -1 };
    const s = add(half, .{ .m = 35, .e = -3 }).?;
    try std.testing.expectEqual(@as(i128, 535), s.at(-3).?);
    const p = mul(half, add(.{ .m = 9, .e = -2 }, .{ .m = -1, .e = -3 }).?).?;
    try std.testing.expectEqual(@as(i128, 445), p.at(-4).?);
    try std.testing.expectEqual(null, mul(.{ .m = std.math.maxInt(i128), .e = 0 }, .{ .m = 2, .e = 0 }));
}
