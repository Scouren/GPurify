//! The `measure` rules' spine (D50, D55): each rule's source → rows, its
//! program over the rows a batch at a time, each row whose `require` fails
//! → one finding; one `RuleRun` per rule. In: the compiled rules, the
//! deck's node table, the DRC set (for the shared context), the store. Out:
//! findings and rule records appended (not yet canonical). A rule fails
//! closed: a layer that does not validate, an uncomputed derived layer, a
//! `within` past 2^25 grid units, or a compared value that is not finite or
//! past 2^53 refuses it. The language: docs/src/reference/deck/measure.md.
//!
//! Contents:
//! - `pub const Measure = struct`, `pub const Prop = struct`, `pub const max_within`
//! - `pub fn compileInto(gpa: Allocator, d: *const Deck, strings: *const StrTable, out: *std.ArrayList(Measure)) Allocator.Error!void`
//! - `pub fn run(gpa: Allocator, device: Device, resident: ?*ResidentStore, rules: []const Measure, t: ExprTable, rs: *const RuleSet, store: *const GeometryStore, poly_net: ?[]const u32, out: *Violations, runs: *std.ArrayList(RuleRun)) Error!void`
//! - `pub const program` (program.zig), `pub const sources` (sources.zig), `pub const areas` (areas.zig)

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Device = geom.Device;
const ResidentStore = geom.ResidentStore;
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const GeometryStore = geom.GeometryStore;
const ingest_deck = @import("ingest").deck;
const Deck = ingest_deck.Deck;
const expr = ingest_deck.expr;
const ExprTable = expr.ExprTable;
const measure = ingest_deck.measure;
const report = @import("../../report.zig");
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const Verdict = report.Verdict;
const Measurement = report.Measurement;
const Severity = report.Severity;
const RuleSet = @import("../../drc/rule_set.zig").RuleSet;
const scratch = @import("../../drc/scratch.zig");
const Ctx = scratch.Ctx;
const Scratch = scratch.Scratch;
const Error = scratch.Error;
pub const program = @import("program.zig");
pub const sources = @import("sources.zig");
pub const areas = @import("areas.zig");

/// One `measure` rule, compiled: its source over its layers, and its
/// program's node range in the deck's table.
pub const Measure = struct {
    id: StrId,
    layers: [2]LayerId,
    /// `pairs`' reach; 0 for the rest.
    within: Dbu,
    /// `windows`' side and step; 0 for the rest.
    window: Dbu,
    step: Dbu,
    /// The program's first node; `last` its last, `require` or a property's.
    first: u32,
    require: u32,
    last: u32,
    /// `measure.no_node`: every row is examined.
    where: u32,
    source: measure.Source,
    layer_count: u8,
    manhattan: bool,
    severity: Severity,
    props_len: u8,
    /// The properties each finding carries (D54), `props_len` of them.
    props: [measure.max_properties]Prop,
};

/// A property, compiled: its interned name and its expression's root.
pub const Prop = struct { name: StrId, node: u32 };

comptime {
    assert(@sizeOf(Measure) <= 128);
}

/// The farthest `within` a rule runs at: below it a squared distance stays
/// below 2^50, where its square root floors exactly.
pub const max_within: Dbu = 1 << 25;

/// Every `measure` rule of `d` over shapes, in deck order, into `out` (a
/// rule over nets or devices is ERC's). Lowering checked
/// that each such rule has one program and each node is well formed.
pub fn compileInto(gpa: Allocator, d: *const Deck, strings: *const StrTable, out: *std.ArrayList(Measure)) Allocator.Error!void {
    const t = &d.rules;
    for (t.spec) |spec| {
        if (!std.mem.eql(u8, strings.resolve(spec.kind), "measure")) continue;
        const id = strings.resolve(spec.id);
        const row = d.measures.rules.items[d.measures.find(id).?];
        // A rule over nets or devices is ERC's (erc/deck_rules.zig).
        if (row.source.isErc()) continue;
        const layers = t.layersOf(spec);
        assert(layers.len >= 1 and layers.len <= 2);
        var m: Measure = .{
            .id = spec.id,
            .layers = .{ layers[0], layers[layers.len - 1] },
            .within = 0,
            .window = 0,
            .step = 0,
            .first = row.first,
            .require = row.require,
            .last = row.last,
            .where = row.where,
            .source = row.source,
            .layer_count = @intCast(layers.len),
            .manhattan = false,
            .severity = .@"error",
            .props_len = row.props_len,
            .props = undefined,
        };
        for (d.measures.propertiesOf(row), m.props[0..row.props_len]) |prop, *to| {
            // Lowering interned every property name.
            to.* = .{ .name = strings.get(prop.name).?, .node = prop.node };
        }
        for (t.paramsOf(spec)) |p| {
            const name = strings.resolve(p.name);
            if (std.mem.eql(u8, name, "within")) m.within = p.value.length;
            if (std.mem.eql(u8, name, "window")) m.window = p.value.length;
            if (std.mem.eql(u8, name, "step")) m.step = p.value.length;
            if (std.mem.eql(u8, name, "manhattan")) m.manhattan = p.value.flag;
            if (std.mem.eql(u8, name, "warning") and p.value.flag) m.severity = .warning;
        }
        try out.append(gpa, m);
    }
}

/// Runs every rule of `rules` over `store`, appending to `out` and `runs`.
/// `rs` is the deck's DRC set (its derived-layer boundary and side tables).
pub fn run(gpa: Allocator, device: Device, resident: ?*ResidentStore, rules: []const Measure, t: ExprTable, rs: *const RuleSet, store: *const GeometryStore, poly_net: ?[]const u32, out: *Violations, runs: *std.ArrayList(RuleRun)) Error!void {
    var s: Scratch = .{ .p = .{ .device = device, .resident = resident } };
    defer s.deinit(gpa);
    const drawn: u32 = if (rs.first_derived) |l| @min(@backingInt(l), store.layerCount()) else store.layerCount();
    var rows: sources.Rows = .{};
    defer rows.deinit(gpa);
    const cols = try gpa.create(program.Columns);
    defer gpa.destroy(cols);
    var vals: std.ArrayList(program.Batch) = .empty;
    defer vals.deinit(gpa);
    const runs_before = runs.items.len;
    for (rules) |m| {
        const before = out.len();
        // A measure finding is a point: it draws no marker (gap report F02).
        const c: Ctx = .{ .gpa = gpa, .store = store, .rule = m.id, .s = &s, .out = out, .drawn = drawn, .rs = rs, .poly_net = poly_net, .markers = false };
        const verdict = try runOne(&c, m, t, &rows, cols, &vals);
        if (verdict.outcome != .ran) out.truncate(before);
        if (m.severity == .warning) @memset(out.severity.items[before..], .warning);
        try report.recordRun(gpa, runs, out, before, m.id, verdict.outcome, verdict.examined);
        // The rule's working memory goes before the next rule runs, as in
        // `check.drc.runWith`; the validated layers stay for later rules.
        s.release(gpa);
        rows.deinit(gpa);
        rows = .{};
    }
    assert(runs.items.len == runs_before + rules.len);
}

// ---- private ----

fn runOne(c: *const Ctx, m: Measure, t: ExprTable, rows: *sources.Rows, cols: *program.Columns, vals: *std.ArrayList(program.Batch)) Error!Verdict {
    for (m.layers[0..m.layer_count]) |l| if (c.store.isUncomputed(l)) return report.refused;
    if (m.source == .pairs and !(m.within > 0 and m.within < max_within)) return report.refused;
    assert(m.first <= m.require and m.require <= m.last and m.last < t.tag.len);
    var needed: sources.Needed = @splat(false);
    for (m.first..m.last + 1) |i| if (t.tag[i] == .column) {
        needed[t.lhs[i]] = true;
    };
    switch (try sources.gather(c, m, needed, rows)) {
        .ok => {},
        .refused => return report.refused,
        .skipped => return .{ .outcome = .{ .skipped = .empty_layer }, .examined = 0 },
    }
    try vals.resize(c.gpa, m.last - m.first + 1);
    const v = vals.items;
    const req = t.node(m.require);
    var examined: u64 = 0;
    var start: u32 = 0;
    while (start < rows.len()) : (start += program.lanes) {
        const n = @min(program.lanes, rows.len() - start);
        for (needed, 0..) |read, k| if (read) {
            @memcpy(cols[k][0..n], rows.cols[k].items[start .. start + n]);
            @memset(cols[k][n..], 0);
        };
        program.evaluate(t, m.first, m.last, cols, v);
        if (!comparedExact(t, m, v, n)) return report.refused;
        for (m.props[0..m.props_len]) |prop| if (!program.checkExact(&.{v[prop.node - m.first]}, n)) return report.refused;
        for (0..n) |lane| {
            const row: u32 = start + @as(u32, @intCast(lane));
            if (m.where != measure.no_node and v[m.where - m.first][lane] == 0) continue;
            examined += rows.weightOf(row);
            if (v[m.require - m.first][lane] != 0) continue;
            if (rows.exempt.items.len > 0 and rows.exempt.items[row]) continue;
            const measured, const limit = measurements(t, req, v[req.lhs - m.first][lane], v[req.rhs - m.first][lane]);
            const mark = try sources.markOf(c, m, rows, row);
            try c.push(.{
                .rule = c.rule,
                .layer = m.layers[0],
                .severity = .@"error",
                .at = mark.at,
                .measured = measured,
                .limit = limit,
                .shape_a = mark.shape_a,
                .shape_b = mark.shape_b,
            });
            for (m.props[0..m.props_len]) |prop| {
                const value = shown(t.ty[prop.node], v[prop.node - m.first][lane], .floor);
                try c.out.addProperty(c.gpa, c.out.len() - 1, .{ .name = prop.name, .value = value });
            }
        }
    }
    return scratch.ran(examined);
}

/// Whether every comparison's operands, over the batch's `rows` lanes, are
/// finite and below 2^53: where every verdict is drawn exactly.
fn comparedExact(t: ExprTable, m: Measure, v: []const program.Batch, rows: u32) bool {
    for (m.first..m.last + 1) |i| switch (t.tag[i]) {
        .lt, .le, .gt, .ge, .eq, .ne => {
            const ops = [2]u32{ t.lhs[i], t.rhs[i] };
            if (!program.checkExact(&.{ v[ops[0] - m.first], v[ops[1] - m.first] }, rows)) return false;
        },
        else => {}, // else: only a comparison draws a verdict
    };
    return true;
}

/// The report's measured and limit for a failed `require`: lengths and
/// areas in grid units (measured floored; the limit rounded toward the
/// side it allows, up for a minimum and down otherwise), whole numbers on
/// both sides as a count, anything else a ratio.
fn measurements(t: ExprTable, req: expr.Node, lhs: f64, rhs: f64) struct { Measurement, Measurement } {
    const minimum = req.tag == .ge or req.tag == .gt;
    assert(@abs(lhs) < 0x1p53 and @abs(rhs) < 0x1p53);
    var a = t.ty[req.lhs];
    var b = t.ty[req.rhs];
    // A count only when both sides are whole counts.
    const counted = a.count and b.count and whole(lhs) and whole(rhs);
    a.count = counted;
    b.count = counted;
    return .{ shown(a, lhs, .floor), if (minimum) shown(b, rhs, .ceil) else shown(b, rhs, .floor) };
}

/// A value of type `ty` as the report shows it: a length or an area in
/// grid units rounded by `round`, a whole count, else a ratio.
fn shown(ty: expr.Ty, v: f64, comptime round: enum { floor, ceil }) Measurement {
    assert(@abs(v) < 0x1p53 and !ty.condition);
    const r = if (round == .floor) @floor(v) else @ceil(v);
    return switch (ty.length) {
        1 => .length(@intFromFloat(r)),
        2 => .area(@intFromFloat(r)),
        0 => if (ty.count and whole(v)) .count(@intFromFloat(v)) else .ratio(v),
        else => unreachable, // the parser refuses a `require` side or a property past an area
    };
}

fn whole(v: f64) bool {
    return @floor(v) == v and v >= 0 and v <= std.math.maxInt(u32);
}
