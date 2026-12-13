//! The fix hint of an antenna row whose ratio moves with the diode (LEF's
//! `ANTENNAAREAMINUSDIFF`, `ANTENNAGATEPLUSDIFF`, `ANTENNAAREADIFFREDUCEPWL`,
//! so GF180MCU's ANT.16 rows): each gate's partial-ratio terms are kept as
//! the row sums them, and the ratio is summed again with a diode added, so
//! the hint is the row's own check re-run with the diode in place. In: the
//! terms the row recorded per gate, its `Par`, its judge. Out: the least
//! added diode area (square database units) that clears a gate group, when
//! the diode joins the net from stage `from` of the row on (0: at or below
//! the lowest; a router's diode wired on a higher layer joins later), or
//! null when no area up to `area_max` clears it.
//!
//! Contents:
//! - `pub const Terms = struct`, `deinit`, `push(t, gpa: Allocator, term: Term) Allocator.Error!void`,
//!   `index(t, gpa: Allocator, total: usize) Allocator.Error!void`, `ratio(t, g: usize, par: Par, extra: i128, from: usize) f64`
//! - `pub const Term = struct`, `pub const area_max: i128`
//! - `pub fn leastDiode(t: *const Terms, group: []const usize, par: Par, judge: anytype, diode: i128, from: usize) ?i128`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Measurement = @import("../../report.zig").Measurement;
const row_ = @import("row.zig");
const Par = row_.Par;
const pwl = row_.pwl;

/// One partial-ratio term of one gate, in the order the row adds them: the
/// ratio a pin's gate brings first (`car`), then, with `area` non-zero,
/// `(area * reduce(d) - minus * d) / (gate + plus * d)` truncated at zero,
/// `d` the net's diode at that stage. Doubled square database units.
pub const Term = struct {
    gate_index: u32,
    /// The term's position in the row's sorted stages.
    stage: u16,
    car: f64,
    /// The cut factor times the layer's collecting area.
    area: f64,
    gate: f64,
    diode: i128,
};

/// No hint past this added area: 2^50 square database units (about 10^9
/// µm² at 1 nm).
pub const area_max: i128 = 1 << 50;

/// A row's terms, appended in its order, then indexed by gate (CSR).
pub const Terms = struct {
    gate_index: std.ArrayList(u32) = .empty,
    stage: std.ArrayList(u16) = .empty,
    car: std.ArrayList(f64) = .empty,
    area: std.ArrayList(f64) = .empty,
    gate: std.ArrayList(f64) = .empty,
    diode: std.ArrayList(i128) = .empty,
    /// `index`'s: gate `g`'s terms are `order[start[g]..start[g + 1]]`, in
    /// the order pushed.
    start: std.ArrayList(u32) = .empty,
    order: std.ArrayList(u32) = .empty,

    pub fn deinit(t: *Terms, gpa: Allocator) void {
        inline for (.{ "gate_index", "stage", "car", "area", "gate", "diode", "start", "order" }) |f| @field(t, f).deinit(gpa);
    }

    pub fn push(t: *Terms, gpa: Allocator, term: Term) Allocator.Error!void {
        assert(term.gate > 0 or term.area == 0);
        try t.gate_index.append(gpa, term.gate_index);
        try t.stage.append(gpa, term.stage);
        try t.car.append(gpa, term.car);
        try t.area.append(gpa, term.area);
        try t.gate.append(gpa, term.gate);
        try t.diode.append(gpa, term.diode);
        assert(t.diode.items.len == t.gate_index.items.len);
    }

    /// Groups the terms by gate (`total` gates), each gate's in push order.
    pub fn index(t: *Terms, gpa: Allocator, total: usize) Allocator.Error!void {
        assert(t.gate_index.items.len <= std.math.maxInt(u32));
        t.start.clearRetainingCapacity();
        try t.start.appendNTimes(gpa, 0, total + 1);
        for (t.gate_index.items) |g| t.start.items[g + 1] += 1;
        for (1..total + 1) |g| t.start.items[g] += t.start.items[g - 1];
        try t.order.resize(gpa, t.gate_index.items.len);
        const next = try gpa.dupe(u32, t.start.items[0..total]);
        defer gpa.free(next);
        for (t.gate_index.items, 0..) |g, k| {
            t.order.items[next[g]] = @intCast(k);
            next[g] += 1;
        }
        assert(t.start.items[total] == t.order.items.len);
    }

    /// Gate `g`'s summed ratio with `extra` square database units of diode
    /// on its net from stage `from` on.
    pub fn ratio(t: *const Terms, g: usize, par: Par, extra: i128, from: usize) f64 {
        assert(extra >= 0);
        assert(g + 1 < t.start.items.len);
        var sum: f64 = 0.0;
        for (t.order.items[t.start.items[g]..t.start.items[g + 1]]) |k| {
            sum += t.car.items[k];
            const area = t.area.items[k];
            if (area == 0) continue;
            const d2 = t.diode.items[k] + (if (t.stage.items[k] >= from) 2 * extra else 0);
            const diff: f64 = @floatFromInt(d2);
            const reduce = if (par.reduce.len == 0) 1.0 else pwl(par.reduce, @divTrunc(d2, 2));
            sum = @max(sum + (area * reduce - par.minus * diff) / (t.gate.items[k] + par.plus * diff), 0.0);
        }
        return sum;
    }
};

/// The least diode area added to `diode` (the group's net at the row's
/// stage) from stage `from` on that brings the group within its limit, its
/// worst gate's ratio judged by `judge.of(ratio, diode) ?Judged` as the row
/// judges it: doubled until it clears, then halved down to the boundary.
/// The least where the excess falls as the diode grows, as each LEF term
/// does; null when no area up to `area_max` clears. Asserts a group.
pub fn leastDiode(t: *const Terms, group: []const usize, par: Par, judge: anytype, diode: i128, from: usize) ?i128 {
    assert(group.len > 0);
    assert(diode >= 0);
    const at: Probe(@TypeOf(judge)) = .{ .t = t, .group = group, .par = par, .judge = judge, .diode = diode, .from = from };
    if (at.clears(0)) return 0;
    var hi: i128 = 1;
    while (!at.clears(hi)) : (hi *= 2) if (hi >= area_max) return null;
    var lo: i128 = @divTrunc(hi, 2);
    // `lo` violates (or is 0), `hi` clears: at most 50 halvings.
    while (hi - lo > 1) {
        const mid = lo + @divTrunc(hi - lo, 2);
        if (at.clears(mid)) hi = mid else lo = mid;
    }
    assert(at.clears(hi));
    return hi;
}

// ---- private ----

fn Probe(comptime Judge: type) type {
    return struct {
        t: *const Terms,
        group: []const usize,
        par: Par,
        judge: Judge,
        diode: i128,
        from: usize,

        /// Whether the group is within its limit with `extra` added.
        fn clears(p: @This(), extra: i128) bool {
            var worst = -std.math.floatMax(f64);
            for (p.group) |g| worst = @max(worst, p.t.ratio(g, p.par, extra, p.from));
            const j = p.judge.of(worst, p.diode + extra) orelse return true;
            return !Measurement.ratio(j.value).violates(Measurement.ratio(j.limit), .maximum);
        }
    };
}
