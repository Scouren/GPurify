//! The deck's reduction rules, as a reduce pass reads them: which laws a
//! device's kind or model may merge under (`lvs reduce ... off`, the
//! semi-series law), the parameters each law holds to a tolerance, the
//! merged values a rule programs (`lvs merge`), and which law a pass tries
//! first (`lvs reduction_priority`). In: the deck's rows and a device's
//! kind, model and parameters. Out: answers and merged values (report ids
//! L20, L25). A model row wins over a kind row; with no row, parallel and
//! series are on and semi-series off.
//!
//! Contents:
//! - `pub const Rules = struct`, `on(r: Rules, kind: DeviceKind, model: StrId, mode: ReduceMode) bool`,
//!   `gate(r: Rules, kind: DeviceKind, model: StrId, mode: ReduceMode) []const ParamFraction`,
//!   `rule(r: Rules, kind: DeviceKind, model: StrId, mode: MergeMode, param: StrId) ?[]const MergeNode`,
//!   `eligible(r: Rules, kind: DeviceKind, model: StrId, mode: MergeMode, params: []const Param) bool`,
//!   `blankInto(r: Rules, gpa: Allocator, kind: DeviceKind, model: StrId, mode: ReduceMode, out: *std.ArrayList(?StrId)) Allocator.Error!void`
//! - `pub fn within(gate: []const ParamFraction, a: []const Param, b: []const Param) bool`
//! - `pub fn evaluate(program: []const MergeNode, src: *const Graph, group: []const u32) f64`
//! - `pub fn mean(src: *const Graph, group: []const u32, name: StrId) f64`
//! - `pub fn semiSeries(src: *const Graph, group: []const u32, width: StrId, length: StrId) ?[2]f64`
//! - `pub fn chunk(src: *const Graph, gate: []const ParamFraction, members: []u32, root: []u32) void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const StrId = @import("geom").StrId;
const deck = @import("ingest").deck;
const DeviceKind = deck.DeviceKind;
const LvsReduce = deck.LvsReduce;
const LvsMerge = deck.LvsMerge;
const ReduceMode = deck.ReduceMode;
const MergeMode = deck.MergeMode;
const MergeNode = deck.MergeNode;
const ParamFraction = deck.ParamFraction;
const graph = @import("../graph.zig");
const Graph = graph.Graph;
const Param = graph.Param;

/// The deck's reduction rows, read-only, as `ParamNames.rules` carries them.
pub const Rules = struct {
    reduce: []const LvsReduce = &.{},
    merge: []const LvsMerge = &.{},
    /// `lvs reduction_priority series`: a pass tries series first.
    series_first: bool = false,

    /// Whether devices of `kind` and `model` merge under `mode`.
    pub fn on(r: Rules, kind: DeviceKind, model: StrId, mode: ReduceMode) bool {
        const row = r.rowOf(kind, model, mode) orelse return mode != .semi_series;
        return row.on;
    }

    /// The parameters `mode` holds to a tolerance for `kind` and `model`.
    pub fn gate(r: Rules, kind: DeviceKind, model: StrId, mode: ReduceMode) []const ParamFraction {
        const row = r.rowOf(kind, model, mode) orelse return &.{};
        return row.gate;
    }

    /// The program writing `param` when devices of `kind` and `model` merge
    /// under `mode`, the most specific row's.
    pub fn rule(r: Rules, kind: DeviceKind, model: StrId, mode: MergeMode, param: StrId) ?[]const MergeNode {
        var best: ?*const LvsMerge = null;
        for (r.merge) |*row| {
            if (row.mode != mode or row.param != param or !row.target.covers(kind, model)) continue;
            if (best == null or row.target.rank() > best.?.target.rank()) best = row;
        }
        return if (best) |b| b.program else null;
    }

    /// Whether a device stating `params` states every parameter the rules
    /// of `mode` for its kind and model read: one that does not cannot be
    /// merged by them, so it does not merge.
    pub fn eligible(r: Rules, kind: DeviceKind, model: StrId, mode: MergeMode, params: []const Param) bool {
        for (r.merge) |row| {
            if (row.mode != mode or !row.target.covers(kind, model)) continue;
            const program = r.rule(kind, model, mode, row.param) orelse unreachable; // row itself covers
            for (program) |n| if (n.op == .param and stated(params, n.name) == null) return false;
        }
        return true;
    }

    /// Appends the names a `mode` merge of `kind` and `model` need not
    /// agree on bit for bit: the gated ones and those a rule writes.
    pub fn blankInto(r: Rules, gpa: Allocator, kind: DeviceKind, model: StrId, mode: ReduceMode, out: *std.ArrayList(?StrId)) Allocator.Error!void {
        for (r.gate(kind, model, mode)) |g| try out.append(gpa, g.param);
        const merge_mode: MergeMode = if (mode == .parallel) .parallel else .series;
        for (r.merge) |row| {
            if (row.mode == merge_mode and row.target.covers(kind, model)) try out.append(gpa, row.param);
        }
    }

    fn rowOf(r: Rules, kind: DeviceKind, model: StrId, mode: ReduceMode) ?*const LvsReduce {
        var best: ?*const LvsReduce = null;
        for (r.reduce) |*row| {
            if (row.mode != mode or !row.target.covers(kind, model)) continue;
            if (best == null or row.target.rank() > best.?.target.rank()) best = row;
        }
        return best;
    }
};

const ChunkCtx = struct {
    src: *const Graph,
    gate: []const ParamFraction,

    /// By each gated value in gate order (unstated first), then by row.
    fn less(c: ChunkCtx, a: u32, b: u32) bool {
        for (c.gate) |g| {
            const x = stated(c.src.paramsOf(a), g.param) orelse -std.math.inf(f64);
            const y = stated(c.src.paramsOf(b), g.param) orelse -std.math.inf(f64);
            if (x != y) return x < y;
        }
        return a < b;
    }
};

/// Whether `a` and `b` agree on every gated parameter, each within its
/// fraction of the larger magnitude: stated by both, or by neither.
pub fn within(gate: []const ParamFraction, a: []const Param, b: []const Param) bool {
    for (gate) |g| {
        const x = stated(a, g.param);
        const y = stated(b, g.param);
        if (x == null and y == null) continue;
        if (x == null or y == null) return false;
        // NaN fails: the comparison is false.
        if (!(@abs(x.? - y.?) <= g.relative * @max(@abs(x.?), @abs(y.?)))) return false;
    }
    return true;
}

/// A merge rule's value over `group`: postfix, children before parents,
/// the last node the root. An aggregate reads each member; a non-finite
/// result is NaN, which no comparison accepts.
pub fn evaluate(program: []const MergeNode, src: *const Graph, group: []const u32) f64 {
    assert(program.len > 0 and program.len <= deck.max_merge_nodes);
    assert(group.len > 0);
    const v = node(program, @intCast(program.len - 1), src, group, null);
    return if (std.math.isFinite(v)) v else std.math.nan(f64);
}

/// The arithmetic mean of `name` over `group`, every member stating it.
pub fn mean(src: *const Graph, group: []const u32, name: StrId) f64 {
    assert(group.len > 1);
    var total: f64 = 0;
    for (group) |d| total += stated(src.paramsOf(d), name) orelse std.math.nan(f64);
    const m = total / @as(f64, @floatFromInt(group.len));
    assert(!(m > 0) or total > 0);
    return m;
}

/// A semi-series stack of unequal widths as one transistor of the same
/// area and the same W/L conductance (report id L20): `W·L = Σ wᵢlᵢ` and
/// `L/W = Σ lᵢ/wᵢ`. Null when the widths agree: then the series law (`L`
/// summed, `W` kept) is the same transistor, exactly.
pub fn semiSeries(src: *const Graph, group: []const u32, width: StrId, length: StrId) ?[2]f64 {
    assert(group.len > 1);
    const w0 = stated(src.paramsOf(group[0]), width) orelse return null;
    var equal = true;
    var area: f64 = 0;
    var squares: f64 = 0;
    for (group) |d| {
        const params = src.paramsOf(d);
        const w = stated(params, width) orelse return null;
        const l = stated(params, length) orelse return null;
        equal = equal and w == w0;
        area += w * l;
        squares += l / w;
    }
    if (equal) return null;
    const out: [2]f64 = .{ @sqrt(area / squares), @sqrt(area * squares) };
    assert(!(out[0] > 0) or out[1] > 0);
    return out;
}

/// Joins `members` (one run agreeing on all but the gated values) in
/// groups whose every member lies within the gate of the group's first:
/// sorted by the gated values, each group grown greedily from its first.
pub fn chunk(src: *const Graph, gate: []const ParamFraction, members: []u32, root: []u32) void {
    assert(gate.len > 0);
    std.mem.sortUnstable(u32, members, ChunkCtx{ .src = src, .gate = gate }, ChunkCtx.less);
    var anchor: usize = 0;
    for (members, 0..) |d, at| {
        if (at == anchor) continue;
        if (!within(gate, src.paramsOf(members[anchor]), src.paramsOf(d))) {
            anchor = at;
            continue;
        }
        graph.join(root, members[anchor], d);
    }
    assert(anchor < members.len or members.len == 0);
}

// ---- private ----

fn stated(params: []const Param, name: StrId) ?f64 {
    for (params) |p| if (p.name == name) return p.value;
    return null;
}

/// Node `at` of `program`, `member` the device an aggregate's operand reads.
fn node(program: []const MergeNode, at: u8, src: *const Graph, group: []const u32, member: ?u32) f64 {
    const n = program[at];
    assert(n.op.arity() == 0 or n.lhs < at);
    return switch (n.op) {
        .number => n.value,
        .param => stated(src.paramsOf(member.?), n.name) orelse std.math.nan(f64),
        .count => @floatFromInt(group.len),
        .neg => -node(program, n.lhs, src, group, member),
        .sqrt => @sqrt(node(program, n.lhs, src, group, member)),
        .add => node(program, n.lhs, src, group, member) + node(program, n.rhs, src, group, member),
        .sub => node(program, n.lhs, src, group, member) - node(program, n.rhs, src, group, member),
        .mul => node(program, n.lhs, src, group, member) * node(program, n.rhs, src, group, member),
        .div => node(program, n.lhs, src, group, member) / node(program, n.rhs, src, group, member),
        .sum, .smallest, .largest => fold: {
            var acc: f64 = switch (n.op) {
                .sum => 0,
                .smallest => std.math.inf(f64),
                else => -std.math.inf(f64), // else: `.largest`, the third of the arm
            };
            for (group) |d| {
                const v = node(program, n.lhs, src, group, d);
                acc = switch (n.op) {
                    .sum => acc + v,
                    .smallest => if (v < acc or std.math.isNan(v)) v else acc,
                    else => if (v > acc or std.math.isNan(v)) v else acc, // else: `.largest`
                };
            }
            break :fold acc;
        },
    };
}
