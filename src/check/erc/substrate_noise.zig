//! Substrate noise limits (`substrate_noise`, reports E30, P31): a victim
//! net whose noise voltage, with the deck's currents injected at the
//! aggressor nets and coupled through the silicon, exceeds a limit. In:
//! the design, one table, and the voltages the caller solved for each row
//! (the substrate network is PEX's, which sits above `check`; gpurify
//! solves it with `extract.substrate.noise` and passes the answers here,
//! never solved again). Out: one violation per victim over the limit and
//! each row's run. New in GPurify: no Rust original.
//!
//! A row's aggressors each carry their own current (µA, in deck order),
//! all at once; its quiet nets are held at 0 V (the supplies a victim's
//! noise is measured against); each frequency (MHz, 0 for DC) is solved on
//! its own and the worst counts. A row with no answer (no `pex_substrate`
//! line, a name on no net, a network with no path to a quiet node)
//! refuses.
//!
//! Contents:
//! - `pub const SubstrateNoiseTable = struct`, `rowOf`, `pub const Answer = struct { net, worst_mv }`, `pub const Inputs = struct { answers }`
//! - `pub fn build(c: Ctx) Error!void`
//! - `pub fn validateRow(c: Check, t: *const SubstrateNoiseTable, r: u32) Error!void`
//! - `pub fn checkSubstrateNoise(r: Record, design: Design, in: Inputs, t: *const SubstrateNoiseTable) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const head_ = @import("head.zig");
const Record = head_.Record;
const Design = head_.Design;
const RuleHead = head_.RuleHead;
const compile = @import("compile.zig");
const Ctx = compile.Ctx;
const Error = @import("../drc/params.zig").Error;
const more = @import("validate/more.zig");
const Check = more.Check;

/// `substrate_noise` rows: the aggressors and their currents (µA), the
/// victims, the quiet nets and the frequencies (MHz), each CSR; the limit
/// (mV).
pub const SubstrateNoiseTable = struct {
    head: RuleHead = .{},
    aggressor_start: std.ArrayList(u32) = .empty,
    aggressor: std.ArrayList(StrId) = .empty,
    current_start: std.ArrayList(u32) = .empty,
    current: std.ArrayList(f64) = .empty,
    victim_start: std.ArrayList(u32) = .empty,
    victim: std.ArrayList(StrId) = .empty,
    quiet_start: std.ArrayList(u32) = .empty,
    quiet: std.ArrayList(StrId) = .empty,
    frequency_start: std.ArrayList(u32) = .empty,
    frequency: std.ArrayList(f64) = .empty,
    max: std.ArrayList(f64) = .empty,

    /// Row `r`'s aggressors, currents, victims, quiet nets and frequencies.
    pub fn rowOf(t: *const SubstrateNoiseTable, r: u32) struct { aggressor: []const StrId, current: []const f64, victim: []const StrId, quiet: []const StrId, frequency: []const f64 } {
        assert(r < t.head.len());
        assert(t.aggressor_start.items.len == t.head.len() + 1);
        return .{
            .aggressor = more.span(t.aggressor.items, t.aggressor_start.items, r),
            .current = more.span(t.current.items, t.current_start.items, r),
            .victim = more.span(t.victim.items, t.victim_start.items, r),
            .quiet = more.span(t.quiet.items, t.quiet_start.items, r),
            .frequency = more.span(t.frequency.items, t.frequency_start.items, r),
        };
    }
};

/// One row's answer: each victim's net (in the row's victim order) and its
/// worst noise over the row's frequencies, mV.
pub const Answer = struct { net: []const u32, worst_mv: []const f64 };

/// What the rows compare: one answer per row, null for a row the caller
/// could not solve; null when the caller solved nothing.
pub const Inputs = struct { answers: ?[]const ?Answer = null };

/// One deck row: `aggressor` names and their `current`s, `victim` names,
/// `quiet` names, `frequency` list (absent: DC alone) and the limit `max`.
pub fn build(c: Ctx) Error!void {
    _ = try c.row.layers(0);
    const aggressors = try c.row.models("aggressor");
    const currents = try c.row.numbers("current");
    const victims = try c.row.models("victim");
    const quiet = try c.row.models("quiet");
    const frequencies = try c.row.numbers("frequency");
    const max = try c.row.number("max");
    const t = &c.rs.tables.substrate_noise;
    try c.row.head(c.gpa, &t.head);
    try compile.pushCsr(c.gpa, &t.aggressor_start, &t.aggressor, aggressors);
    try compile.pushCsr(c.gpa, &t.current_start, &t.current, currents);
    try compile.pushCsr(c.gpa, &t.victim_start, &t.victim, victims);
    try compile.pushCsr(c.gpa, &t.quiet_start, &t.quiet, quiet);
    try compile.pushCsr(c.gpa, &t.frequency_start, &t.frequency, if (frequencies.len == 0) &[_]f64{0.0} else frequencies);
    try t.max.append(c.gpa, max);
}

/// Row `r`: an aggressor and a victim, one finite current per aggressor,
/// every frequency at least 0, the limit positive.
pub fn validateRow(c: Check, t: *const SubstrateNoiseTable, r: u32) Error!void {
    const row = t.rowOf(r);
    if (row.aggressor.len == 0) return c.missing("aggressor");
    if (row.victim.len == 0) return c.missing("victim");
    if (row.current.len != row.aggressor.len) return c.badTable("a substrate_noise row needs one current per aggressor");
    for (row.current) |v| try c.finite("current", v);
    for (row.frequency) |v| try c.notNegative("frequency", v);
    try c.positive("max", t.max.items[r]);
}

/// Every row over the caller's answers (module doc). A violation sits on
/// the victim net and measures its worst noise; `examined` counts the
/// victims.
pub fn checkSubstrateNoise(r: Record, design: Design, in: Inputs, t: *const SubstrateNoiseTable) Allocator.Error!void {
    const n = t.head.len();
    if (n == 0) return;
    assert(t.max.items.len == n and t.victim_start.items.len == n + 1);
    if (in.answers) |answers| assert(answers.len == n);
    for (0..n) |row| {
        const rule = t.head.rule.items[row];
        const before = r.out.len();
        const answer = if (in.answers) |a| a[row] else null;
        const got = answer orelse {
            try r.run(rule, before, .refused, 0);
            continue;
        };
        assert(got.net.len == got.worst_mv.len);
        const max = t.max.items[row];
        for (got.net, got.worst_mv) |net, mv| {
            if (!(mv > max)) continue;
            try r.netViolations(design, &.{net}, rule, t.head.severity.items[row], .voltage(.{ .raw = mv }), .voltage(.{ .raw = max }));
        }
        try r.run(rule, before, .ran, got.net.len);
    }
}
