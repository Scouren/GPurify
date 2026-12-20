//! ERC rules written in the deck (report E01, catalog FLOW-006): a
//! `measure` rule over `nets` or `devices("m", ...)` selects the items of
//! the extracted netlist its `where` holds for and flags each its `require`
//! fails, in the measure language DRC's measure rules use (one parser, one
//! node table, one batch evaluator). In: the compiled rules, the design and
//! the run's tables (labelled nets, intent, voltages). Out: one finding per
//! failing item (a net at its lowest polygon, a device at its marker) with
//! the rule's properties, and one `RuleRun` per rule. A rule fails closed:
//! one reading a voltage with no declared supply, or a compared value that
//! is not finite or reaches 2^53, is refused; one reading the declared
//! supplies with none declared is skipped for want of intent. A rule
//! reading a voltage examines only the items the supplies reach.
//!
//! Contents:
//! - `pub const Rule = struct`, `pub const Prop = struct`, `pub const Rules = struct`, `deinit`, `modelsOf(rules, r: Rule) []const StrId`
//! - `pub fn compileInto(gpa: Allocator, d: *const Deck, strings: *const StrTable, out: *Rules) Allocator.Error!void`
//! - `pub const Inputs = struct { ports, intent, voltage }`
//! - `pub fn run(r: Record, design: Design, in: Inputs, rules: *const Rules) Allocator.Error!void`
//! - `pub const columns` (columns.zig)

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const ingest_deck = @import("ingest").deck;
const Deck = ingest_deck.Deck;
const expr = ingest_deck.expr;
const ExprTable = expr.ExprTable;
const measure = ingest_deck.measure;
const report = @import("../../report.zig");
const Measurement = report.Measurement;
const Severity = report.Severity;
const Outcome = report.Outcome;
const PortTable = @import("../../topology/port.zig").PortTable;
const eval = @import("../../topology/props/eval.zig");
const head = @import("../head.zig");
const Record = head.Record;
const Design = head.Design;
const IntentMap = @import("../facts.zig").IntentMap;
const NetVoltage = @import("../voltage.zig").NetVoltage;
pub const columns = @import("columns.zig");
const Col = columns.Col;

/// A property, compiled: its interned name and its expression's root.
pub const Prop = struct { name: StrId, node: u32 };

/// One ERC `measure` rule: its source, its models (`Rules.model`), and
/// its program's node range in the deck's table.
pub const Rule = struct {
    id: StrId,
    first: u32,
    require: u32,
    last: u32,
    /// `measure.no_node`: every item is examined.
    where: u32,
    model_start: u32,
    model_len: u32,
    source: measure.Source,
    severity: Severity,
    props_len: u8,
    props: [measure.max_properties]Prop,
};

comptime {
    assert(@sizeOf(Rule) <= 128);
}

/// Every ERC `measure` rule of a deck, in deck order, the models CSR and
/// the deck's node table (a view of its arena).
pub const Rules = struct {
    rule: std.ArrayList(Rule) = .empty,
    model: std.ArrayList(StrId) = .empty,
    exprs: ExprTable = .{},

    pub fn deinit(rules: *Rules, gpa: Allocator) void {
        rules.rule.deinit(gpa);
        rules.model.deinit(gpa);
    }

    /// The models a `devices` rule lists; empty for `nets`.
    pub fn modelsOf(rules: *const Rules, r: Rule) []const StrId {
        return rules.model.items[r.model_start..][0..r.model_len];
    }
};

/// What a rule reads besides the design.
pub const Inputs = struct {
    ports: *const PortTable,
    intent: *const IntentMap,
    voltage: *const NetVoltage,
};

const Verdict = struct { outcome: Outcome, examined: u64 };

/// Every `measure` rule of `d` over nets or devices, in deck order, into
/// `out` (cleared first). Lowering checked each program's nodes and that
/// each model is a declared device's.
pub fn compileInto(gpa: Allocator, d: *const Deck, strings: *const StrTable, out: *Rules) Allocator.Error!void {
    out.rule.clearRetainingCapacity();
    out.model.clearRetainingCapacity();
    out.exprs = d.measures.exprs.slice();
    const t = &d.rules;
    for (t.spec) |spec| {
        if (!std.mem.eql(u8, strings.resolve(spec.kind), "measure")) continue;
        const row = d.measures.rules.items[d.measures.find(strings.resolve(spec.id)).?];
        if (!row.source.isErc()) continue;
        assert(t.layersOf(spec).len == 0);
        var m: Rule = .{
            .id = spec.id,
            .first = row.first,
            .require = row.require,
            .last = row.last,
            .where = row.where,
            .model_start = @intCast(out.model.items.len),
            .model_len = 0,
            .source = row.source,
            .severity = .@"error",
            .props_len = row.props_len,
            .props = undefined,
        };
        for (d.measures.propertiesOf(row), m.props[0..row.props_len]) |prop, *to| to.* = .{ .name = strings.get(prop.name).?, .node = prop.node };
        for (t.paramsOf(spec)) |p| {
            const name = strings.resolve(p.name);
            if (std.mem.eql(u8, name, "model")) {
                try out.model.append(gpa, p.value.model);
                m.model_len += 1;
            }
            if (std.mem.eql(u8, name, "warning") and p.value.flag) m.severity = .warning;
        }
        assert((m.source == .devices) == (m.model_len > 0));
        try out.rule.append(gpa, m);
    }
}

/// Runs every rule of `rules` over `design`, one `RuleRun` each, in order.
pub fn run(r: Record, design: Design, in: Inputs, rules: *const Rules) Allocator.Error!void {
    if (rules.rule.items.len == 0) return;
    const gpa = r.gpa;
    var facts: columns.Facts = .{};
    defer facts.deinit(gpa);
    try columns.factsInto(gpa, design, in.intent, &facts);
    const view: columns.View = .{ .design = design, .facts = &facts, .ports = in.ports, .intent = in.intent, .voltage = in.voltage };
    const cols = try gpa.alloc(eval.Batch, measure.columns.len);
    defer gpa.free(cols);
    var vals: std.ArrayList(eval.Batch) = .empty;
    defer vals.deinit(gpa);
    var items: std.ArrayList(u32) = .empty;
    defer items.deinit(gpa);
    const runs_before = r.runs.items.len;
    for (rules.rule.items) |m| {
        const before = r.out.len();
        const outcome = try runOne(r, view, rules, m, cols, &vals, &items);
        if (outcome.outcome != .ran) r.out.truncate(before);
        try r.run(m.id, before, outcome.outcome, outcome.examined);
    }
    assert(r.runs.items.len == runs_before + rules.rule.items.len);
}

// ---- private ----

fn runOne(r: Record, v: columns.View, rules: *const Rules, m: Rule, cols: []eval.Batch, vals: *std.ArrayList(eval.Batch), items: *std.ArrayList(u32)) Allocator.Error!Verdict {
    const t = rules.exprs;
    assert(m.first <= m.require and m.require <= m.last and m.last < t.tag.len);
    var needed: std.EnumSet(Col) = .empty;
    for (m.first..m.last + 1) |i| if (t.tag[i] == .column) needed.insert(columns.col_of[t.lhs[i]].?);
    var it = needed.iterator();
    while (it.next()) |c| {
        // No supply: no voltage reaches anything, and no net is a rail.
        if (v.intent.supply_net.items.len > 0) continue;
        if (columns.isVoltage(c)) return .{ .outcome = .refused, .examined = 0 };
        if (columns.isIntent(c)) return .{ .outcome = .{ .skipped = .no_design_intent }, .examined = 0 };
    }
    try itemsInto(r.gpa, v, rules, m, needed, items);
    try vals.resize(r.gpa, m.last - m.first + 1);
    const out = vals.items;
    const req = t.node(m.require);
    var examined: u64 = 0;
    var start: usize = 0;
    while (start < items.items.len) : (start += eval.lanes) {
        const batch = items.items[start..@min(start + eval.lanes, items.items.len)];
        for (0..measure.columns.len) |k| if (columns.col_of[k]) |c| if (needed.contains(c)) {
            columns.fill(v, c, batch, &cols[k]);
            @memset(cols[k][batch.len..], 0);
        };
        eval.evaluate(t, m.first, m.last, cols, out);
        if (!exact(t, m, out, batch.len)) return .{ .outcome = .refused, .examined = 0 };
        for (batch, 0..) |item, lane| {
            if (m.where != measure.no_node and out[m.where - m.first][lane] == 0) continue;
            examined += 1;
            if (out[m.require - m.first][lane] != 0) continue;
            // A required condition shows it held 0 times where 1 was due.
            const comparison = isComparison(req.tag);
            const minimum = req.tag == .ge or req.tag == .gt;
            const measured: Measurement = if (comparison) shown(t.ty[req.lhs], out[req.lhs - m.first][lane], false) else .count(0);
            const limit: Measurement = if (comparison) shown(t.ty[req.rhs], out[req.rhs - m.first][lane], minimum) else .count(1);
            const at = r.out.len();
            if (m.source == .nets) {
                try r.netViolations(v.design, &.{item}, m.id, m.severity, measured, limit);
            } else try r.deviceViolation(v.design, item, m.id, m.severity, measured, limit);
            if (r.out.len() == at) continue;
            for (m.props[0..m.props_len]) |prop| {
                const value = shown(t.ty[prop.node], out[prop.node - m.first][lane], false);
                try r.out.addProperty(r.gpa, at, .{ .name = prop.name, .value = value });
            }
        }
    }
    return .{ .outcome = .ran, .examined = examined };
}

fn isComparison(tag: expr.Tag) bool {
    return switch (tag) {
        .lt, .le, .gt, .ge, .eq, .ne => true,
        else => false,
    };
}

/// The items of `m`'s source, ascending: every net, or every device of a
/// listed model; with a voltage column, only those the supplies reach.
fn itemsInto(gpa: Allocator, v: columns.View, rules: *const Rules, m: Rule, needed: std.EnumSet(Col), out: *std.ArrayList(u32)) Allocator.Error!void {
    out.clearRetainingCapacity();
    const count = if (m.source == .nets) v.design.nets.netCount() else v.design.devices.len();
    const models = rules.modelsOf(m);
    for (0..count) |i| {
        const item: u32 = @intCast(i);
        if (m.source == .devices and std.mem.indexOfScalar(StrId, models, v.design.devices.model.items[i]) == null) continue;
        var it = needed.iterator();
        const reached = while (it.next()) |c| {
            if (!columns.known(v, c, item)) break false;
        } else true;
        if (reached) try out.append(gpa, item);
    }
}

/// Whether every comparison's operands and every property, over the first
/// `rows` lanes, are finite and below 2^53: where each verdict is exact.
fn exact(t: ExprTable, m: Rule, vals: []const eval.Batch, rows: usize) bool {
    assert(rows <= eval.lanes);
    for (m.first..m.last + 1) |i| switch (t.tag[i]) {
        .lt, .le, .gt, .ge, .eq, .ne => if (!finite(vals[t.lhs[i] - m.first][0..rows]) or !finite(vals[t.rhs[i] - m.first][0..rows])) return false,
        else => {}, // else: only a comparison draws a verdict
    };
    for (m.props[0..m.props_len]) |prop| if (!finite(vals[prop.node - m.first][0..rows])) return false;
    return true;
}

fn finite(xs: []const f64) bool {
    for (xs) |x| if (!(@abs(x) < 0x1p53)) return false;
    return true;
}

/// A value of type `ty` as the report shows it: a voltage in mV, a whole
/// count, a length or an area in grid units (a limit rounded up when it is
/// a minimum), anything else a ratio.
fn shown(ty: expr.Ty, x: f64, up: bool) Measurement {
    assert(!ty.condition and @abs(x) < 0x1p53);
    if (ty.volt) return .voltage(.{ .raw = x });
    const r = if (up) @ceil(x) else @floor(x);
    return switch (ty.length) {
        1 => .length(@intFromFloat(r)),
        2 => .area(@intFromFloat(r)),
        0 => if (ty.count and @floor(x) == x and x >= 0 and x <= std.math.maxInt(u32)) .count(@intFromFloat(x)) else .ratio(x),
        else => unreachable, // the parser refuses a `require` side or a property past an area
    };
}
