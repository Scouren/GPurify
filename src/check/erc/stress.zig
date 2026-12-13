//! Static device stress from the propagated voltages (catalog ERC-F4,
//! report E10): `hot_carrier_stress`, a transistor that can conduct
//! (gate-source at least `min_vgs`) while its drain-source exceeds the
//! deck's hot-carrier voltage `max_vds`; and `safe_operating_area`, a power
//! transistor whose (Vgs, Vds) can leave the deck's allowed region, the
//! drain-source at most a piecewise-linear limit of the gate-source. In: a
//! row table, the design and each net's voltage range (`NetVoltage`). Out:
//! one finding per device past its limit, and one run per row.
//!
//! The terminals' voltages vary independently within their ranges, and a
//! transistor's source and drain are interchangeable, so both orientations
//! are judged. A p-channel is an n-channel with every voltage negated: its
//! limits bound |Vgs| and |Vds|. The worst (Vgs, Vds) a device can see is
//! found exactly (`soaWorst`).
//!
//! Contents:
//! - `pub const Channel = enum(u8) { n, p }`, `pub const HotCarrierStressTable`, `pub const SafeOperatingAreaTable`
//! - `pub const Span = [2]f64`, `pub const Worst = struct { vgs: f64, vds: f64, limit: f64 }`
//! - `pub fn checkHotCarrierStress(r: Record, design: Design, intent: *const IntentMap, voltage: *const NetVoltage, t: *const HotCarrierStressTable) Allocator.Error!void`
//! - `pub fn checkSafeOperatingArea(r: Record, design: Design, intent: *const IntentMap, voltage: *const NetVoltage, t: *const SafeOperatingAreaTable) Allocator.Error!void`
//! - `pub fn hciWorst(g: Span, s: Span, d: Span, min_vgs: f64) ?f64`, `pub fn soaWorst(g: Span, s: Span, d: Span, vgs: []const f64, vds: []const f64) Worst`
//! - `pub fn limitAt(vgs: []const f64, vds: []const f64, x: f64) f64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const StrId = @import("geom").StrId;
const report = @import("../report.zig");
const Measurement = report.Measurement;
const Millivolts = report.Millivolts;
const NetId = @import("../topology/net.zig").NetId;
const head_ = @import("head.zig");
const Record = head_.Record;
const Design = head_.Design;
const RuleHead = head_.RuleHead;
const terminalNet = head_.terminalNet;
const IntentMap = @import("facts.zig").IntentMap;
const NetVoltage = @import("voltage.zig").NetVoltage;

/// A transistor's polarity, as the row states it.
pub const Channel = enum(u8) { n, p };

/// `hot_carrier_stress` rows: the models (CSR), the polarity, the most
/// drain-source voltage while conducting, and the gate-source voltage from
/// which the channel conducts.
pub const HotCarrierStressTable = struct {
    head: RuleHead = .{},
    model_start: std.ArrayList(u32) = .empty,
    model: std.ArrayList(StrId) = .empty,
    channel: std.ArrayList(Channel) = .empty,
    max_vds: std.ArrayList(Millivolts) = .empty,
    min_vgs: std.ArrayList(Millivolts) = .empty,
};

/// `safe_operating_area` rows: the models (CSR), the polarity, and the
/// boundary's knots (CSR by `knot_start`): gate-source voltages rising
/// strictly, each with the most drain-source voltage there.
pub const SafeOperatingAreaTable = struct {
    head: RuleHead = .{},
    model_start: std.ArrayList(u32) = .empty,
    model: std.ArrayList(StrId) = .empty,
    channel: std.ArrayList(Channel) = .empty,
    knot_start: std.ArrayList(u32) = .empty,
    vgs: std.ArrayList(f64) = .empty,
    vds: std.ArrayList(f64) = .empty,
};

/// A net's `[lo, hi]`, mV.
pub const Span = [2]f64;

/// The (Vgs, Vds) a device can see furthest past its boundary, and the
/// boundary's Vds there, mV.
pub const Worst = struct { vgs: f64, vds: f64, limit: f64 };

/// The largest drain-source voltage of a `hot_carrier_stress` row's
/// devices, measured against `max_vds`. `examined` counts devices of the
/// row's models whose gate, source and drain some supply reaches.
pub fn checkHotCarrierStress(r: Record, design: Design, intent: *const IntentMap, voltage: *const NetVoltage, t: *const HotCarrierStressTable) Allocator.Error!void {
    if (!intent.isUsable()) return r.skipRows(&t.head);
    assert(t.channel.items.len == t.head.len() and t.min_vgs.items.len == t.head.len());
    const devices = design.devices;
    for (t.head.rule.items, t.head.severity.items, 0..) |rule, severity, row| {
        const before = r.out.len();
        const limit = Measurement.voltage(t.max_vds.items[row]);
        const models = t.model.items[t.model_start.items[row]..t.model_start.items[row + 1]];
        const p = t.channel.items[row] == .p;
        var examined: u64 = 0;
        for (0..devices.len()) |d| {
            if (std.mem.indexOfScalar(StrId, models, devices.model.items[d]) == null) continue;
            const spans = terminalSpans(design, voltage, @intCast(d), p) orelse continue;
            examined += 1;
            const vds = hciWorst(spans[0], spans[1], spans[2], t.min_vgs.items[row].raw) orelse continue;
            const measured = Measurement.voltage(.{ .raw = vds });
            if (measured.violates(limit, .maximum)) try r.deviceViolation(design, @intCast(d), rule, severity, measured, limit);
        }
        try r.run(rule, before, .ran, examined);
    }
}

/// Each device of a `safe_operating_area` row's models, its worst
/// (Vgs, Vds): the drain-source measured against the boundary's limit at
/// that gate-source. `examined` counts devices whose gate, source and
/// drain some supply reaches.
pub fn checkSafeOperatingArea(r: Record, design: Design, intent: *const IntentMap, voltage: *const NetVoltage, t: *const SafeOperatingAreaTable) Allocator.Error!void {
    if (!intent.isUsable()) return r.skipRows(&t.head);
    assert(t.channel.items.len == t.head.len() and t.vgs.items.len == t.vds.items.len);
    const devices = design.devices;
    for (t.head.rule.items, t.head.severity.items, 0..) |rule, severity, row| {
        const before = r.out.len();
        const models = t.model.items[t.model_start.items[row]..t.model_start.items[row + 1]];
        const vgs = t.vgs.items[t.knot_start.items[row]..t.knot_start.items[row + 1]];
        const vds = t.vds.items[t.knot_start.items[row]..t.knot_start.items[row + 1]];
        const p = t.channel.items[row] == .p;
        var examined: u64 = 0;
        for (0..devices.len()) |d| {
            if (std.mem.indexOfScalar(StrId, models, devices.model.items[d]) == null) continue;
            const spans = terminalSpans(design, voltage, @intCast(d), p) orelse continue;
            examined += 1;
            const w = soaWorst(spans[0], spans[1], spans[2], vgs, vds);
            const measured = Measurement.voltage(.{ .raw = w.vds });
            const limit = Measurement.voltage(.{ .raw = w.limit });
            if (measured.violates(limit, .maximum)) try r.deviceViolation(design, @intCast(d), rule, severity, measured, limit);
        }
        try r.run(rule, before, .ran, examined);
    }
}

/// The largest drain-source voltage an n-channel with these gate, source
/// and drain ranges sees while its gate-source is at least `min_vgs`, in
/// either orientation; null when it can never conduct. The source at its
/// lowest serves both conditions at once, so each orientation's worst is
/// `hi_d - lo_s`, when `hi_g - lo_s` reaches `min_vgs`.
pub fn hciWorst(g: Span, s: Span, d: Span, min_vgs: f64) ?f64 {
    assert(g[0] <= g[1] and s[0] <= s[1] and d[0] <= d[1]);
    var best: ?f64 = null;
    for ([2][2]Span{ .{ s, d }, .{ d, s } }) |o| {
        if (!(g[1] - o[0][0] >= min_vgs)) continue;
        const vds = o[1][1] - o[0][0];
        best = if (best) |b| @max(b, vds) else vds;
    }
    assert(best == null or !std.math.isNan(best.?));
    return best;
}

/// The (Vgs, Vds) of an n-channel with these ranges furthest above the
/// boundary through the knots `(vgs[k], vds[k])`, in either orientation,
/// exactly. With the drain at its highest, a gate-source `u` is reached
/// with the source no lower than `max(lo_s, lo_g - u)` over `u` in
/// `[lo_g - hi_s, hi_g - lo_s]`; Vds less the boundary is then piecewise
/// linear in `u`, so its largest value is at an end of that span, at
/// `u = lo_g - lo_s`, or at a knot. Ties keep the first candidate.
pub fn soaWorst(g: Span, s: Span, d: Span, vgs: []const f64, vds: []const f64) Worst {
    assert(vgs.len == vds.len and vgs.len > 0);
    assert(g[0] <= g[1] and s[0] <= s[1] and d[0] <= d[1]);
    var best: ?Worst = null;
    for ([2][2]Span{ .{ s, d }, .{ d, s } }) |o| {
        const src = o[0];
        const top = o[1][1];
        const lo_u = g[0] - src[1];
        const hi_u = g[1] - src[0];
        const fixed = [_]f64{ lo_u, hi_u, g[0] - src[0] };
        for (0..fixed.len + vgs.len) |k| {
            const u = if (k < fixed.len) fixed[k] else vgs[k - fixed.len];
            if (!(u >= lo_u and u <= hi_u)) continue;
            const w: Worst = .{ .vgs = u, .vds = top - @max(src[0], g[0] - u), .limit = limitAt(vgs, vds, u) };
            if (best == null or w.vds - w.limit > best.?.vds - best.?.limit) best = w;
        }
    }
    assert(best != null);
    return best.?;
}

/// The boundary's most drain-source voltage at gate-source `x`: linear
/// between the knots, flat beyond the first and the last.
pub fn limitAt(vgs: []const f64, vds: []const f64, x: f64) f64 {
    assert(vgs.len == vds.len and vgs.len > 0);
    if (x <= vgs[0]) return vds[0];
    for (1..vgs.len) |k| {
        assert(vgs[k - 1] < vgs[k]);
        if (x > vgs[k]) continue;
        const t = (x - vgs[k - 1]) / (vgs[k] - vgs[k - 1]);
        return vds[k - 1] + t * (vds[k] - vds[k - 1]);
    }
    return vds[vds.len - 1];
}

// ---- private ----

/// Device `d`'s gate, source and drain ranges, mV, negated and swapped for
/// a p-channel; null when some supply reaches none of the three.
fn terminalSpans(design: Design, voltage: *const NetVoltage, d: u32, p: bool) ?[3]Span {
    const term = design.devices.terminalsOf(@fromBackingInt(d));
    var out: [3]Span = undefined;
    for ([_]@TypeOf(term.roles[0]){ .gate, .source, .drain }, &out) |role, *o| {
        const net: NetId = terminalNet(term.nets, term.roles, role);
        if (!voltage.known(net)) return null;
        const lo = voltage.lo.items[@backingInt(net)];
        const hi = voltage.hi.items[@backingInt(net)];
        o.* = if (p) .{ -hi, -lo } else .{ lo, hi };
    }
    assert(out[0][0] <= out[0][1]);
    return out;
}
