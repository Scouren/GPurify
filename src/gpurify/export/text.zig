//! The text report, for a human. In: what LVS concluded, the rule records,
//! the violation rows, what LVS merged, and the run summary. Out: the lines
//! the CLI prints by default, in that order. Ported from src/cli/format.rs.
//!
//! Each section is its own call, and the CLI calls them in order:
//! `writeVerdict`, `writeRuns`, `writeViolations`, `writeMerges`,
//! `writeSummary`. Numbers are Rust's `{}` (geom.float). A row LVS found is
//! one plain sentence (difference.zig), where Rust printed its `{:?}`.
//! `Summary` and `StageStatus` are the minimal shape the summary prints;
//! the engine fills them. Rust's `write_error` (an error's
//! cause chain) stays with the CLI: a Zig error has no chain.
//!
//! Contents:
//! - `pub const StageStatus = union(enum) { ran, not_selected, skipped: []const u8, refused: []const u8 }`
//! - `pub const Domain = enum { drc, erc, lvs, pex }`
//! - `pub const Summary = struct`, `Summary.passed(s: Summary) bool`
//! - `pub const Refusal = struct { rule: StrId, why: []const u8 }`
//! - `pub fn writeRuns(w: *std.Io.Writer, strings: *const StrTable, runs: []const RuleRun, refusals: []const Refusal, spared: []const report.Spared) std.Io.Writer.Error!void`
//! - `pub fn shapeOf(v: *const Violations, shape: PolyId) ?report.LayerShape`
//! - `pub fn writeViolations(w: *std.Io.Writer, strings: *const StrTable, layers: *const LayerTable, grid: Grid, violations: *const Violations, waived: *const Violations) std.Io.Writer.Error!void`
//! - `pub fn writeMerges(w: *std.Io.Writer, layout_merges: *const Merges, reference_merges: *const Merges) std.Io.Writer.Error!void`
//! - `pub fn writeVerdict(w: *std.Io.Writer, strings: *const StrTable, verdict: ?Verdict, found: usize, lost: []const Lost, early: bool) std.Io.Writer.Error!void`
//! - `pub fn writeSummary(w: *std.Io.Writer, summary: Summary) std.Io.Writer.Error!void`

const std = @import("std");
const Writer = std.Io.Writer;
const geom = @import("geom");
const Grid = geom.Grid;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const LayerTable = ingest.deck.LayerTable;
const check = @import("check");
const report = check.report;
const Measurement = report.Measurement;
const RuleRun = report.RuleRun;
const Violations = report.Violations;
const lvs = check.lvs;
const Merges = lvs.Merges;
const MergeKind = lvs.MergeKind;
const Verdict = lvs.verdict.Verdict;
const float = geom.float;
const assert = std.debug.assert;
const difference = @import("difference.zig");
const Alike = @import("alike.zig").Alike;
const lvs_result = @import("../lvs_result/root.zig");
const Lost = @import("../unplaced.zig").Lost;

/// Whether a stage ran; a skip or refusal carries its reason.
pub const StageStatus = union(enum) {
    ran,
    not_selected,
    /// A required input was absent.
    skipped: []const u8,
    /// The input is outside what the tool represents exactly.
    refused: []const u8,
};

/// The stage a rule run belongs to, one per `Summary` stage.
pub const Domain = enum { drc, erc, lvs, pex };

/// Why one rule was refused, where the run can say: a simulated ERC rule
/// whose simulator is missing names the program.
pub const Refusal = struct { rule: StrId, why: []const u8 };

/// The run at a glance; `0 violations` without `rules_skipped` is a false
/// clean, so both print.
pub const Summary = struct {
    drc: StageStatus,
    erc: StageStatus,
    lvs: StageStatus,
    pex: StageStatus,
    violations: u32,
    errors: u32,
    warnings: u32,
    rules_clean: u32,
    rules_skipped: u32,
    /// Rules the run was not asked to check (`gpurify.asked`: not
    /// selected, outside the early subset, past its budget): neither clean
    /// nor skipped, and printed only when there are any.
    rules_not_selected: u32 = 0,
    /// The window, `x0, y0, x1, y1` in um, outside which findings are not
    /// reported (`gpurify --area`); null for the whole layout.
    area_um: ?[4]f64 = null,
    /// With `area_um`: the violations the rules found outside the window,
    /// not listed (the rules ran on the whole layout).
    violations_outside_area: u32 = 0,

    /// The pass criterion: no errors, no skipped rule, and no selected stage
    /// skipped or refused; warnings and stages not selected do not fail it.
    /// The CLI exits 0 only when this holds.
    pub fn passed(s: Summary) bool {
        for ([_]StageStatus{ s.drc, s.erc, s.lvs, s.pex }) |st| switch (st) {
            .ran, .not_selected => {},
            .skipped, .refused => return false,
        };
        return s.errors == 0 and s.rules_skipped == 0;
    }
};

/// The rule records, even when clean: they tell "ran, found nothing" from
/// "never ran". A refused rule with a `refusals` row says why, and one with
/// a `spared` row names the nets it took as ports by label alone.
pub fn writeRuns(w: *Writer, strings: *const StrTable, runs: []const RuleRun, refusals: []const Refusal, spared: []const report.Spared) Writer.Error!void {
    try w.writeAll("rules:\n");
    if (runs.len == 0) try w.writeAll("  none recorded — nothing was checked\n");
    for (runs) |run| {
        try w.print("  {s}: ", .{strings.resolve(run.rule)});
        switch (run.outcome) {
            .ran => try w.writeAll("ran"),
            .refused => {
                try w.writeAll("refused");
                for (refusals) |r| if (r.rule == run.rule) try w.print(" ({s})", .{r.why});
            },
            .skipped => |why| try w.print("{s}", .{switch (why) {
                .no_design_intent => "skipped, no design intent was supplied",
                .not_in_deck => "skipped, the deck does not configure this rule",
                .empty_layer => "skipped, the layer it names holds no geometry",
                .earlier_stage => "skipped, an earlier stage of the deck found errors; fix those first",
                .not_selected => "not selected",
                .not_early => "not selected (early)",
                .over_budget => "not reached (budget)",
                .needs_layout => "skipped, it needs a layout and the run read a netlist alone",
            }}),
        }
        try w.print(", examined {d} shapes, found {d} violations", .{ run.examined, run.violations });
        if (report.Spared.of(spared, run.rule)) |s| try writeSpared(w, strings, s);
        try w.writeByte('\n');
    }
}

/// `shape` as a report names it: its layer and its number there; null for
/// `report.no_shape`. The run names every layer its rows' shapes are on
/// (`Violations.layers`), and a row number is no answer: without a layer
/// this stops, in every build mode.
pub fn shapeOf(v: *const Violations, shape: geom.PolyId) ?report.LayerShape {
    if (shape == report.no_shape) return null;
    return v.layers.of(shape) orelse @panic("a finding is on a shape whose layer the run did not name");
}

/// The violation count and one line per row, then the waived rows only
/// when there are any. A row's layer prints as `layers` names it, the
/// deck's name for a drawn or derived layer and the hidden name of an
/// inner one (`x#1`, `<rule id>@k`). A row on no layer (`report.no_layer`,
/// an LVS or system finding) has no `layer` clause, and a row on no shape
/// (`report.no_shape`) no `on shape` clause. A shape's number counts within
/// its layer; the clause names the layers when one is not the row's own
/// (`on via1 shape 7 and met1 shape 0`). A short's row names its two
/// labels (`labels VDD and VSS`), and a row placed among its short's
/// rows says where in place of its measured and limit (`route 2 of 3,
/// step 4 of 5`; `report.Place`). `layers` is the run's deck's
/// table; an LVS difference's row says in words what differs, in place of
/// its measured and limit, and `at` only where the layout has an end of it. A run with no one deck (a system) passes an empty one. Asserts
/// that every row's layer is in `layers` or is `report.no_layer`.
pub fn writeViolations(w: *Writer, strings: *const StrTable, layers: *const LayerTable, grid: Grid, violations: *const Violations, waived: *const Violations) Writer.Error!void {
    try w.print("violations: {d}\n", .{violations.len()});
    try writeRows(w, strings, layers, grid, violations);
    if (waived.len() > 0) {
        try w.print("waived: {d}\n", .{waived.len()});
        try writeRows(w, strings, layers, grid, waived);
    }
}

/// What LVS reduced before it compared, one line per side and kind of
/// merge: `layout parallel: 40 devices in 12 groups, each one device`. The
/// `--lvs-report` file lists the groups.
pub fn writeMerges(w: *Writer, layout_merges: *const Merges, reference_merges: *const Merges) Writer.Error!void {
    if (layout_merges.len() + reference_merges.len() > 0) try w.writeAll("lvs merges:\n");
    for ([_]*const Merges{ layout_merges, reference_merges }, [_][]const u8{ "layout", "reference" }) |merges, side| {
        for (std.enums.values(MergeKind)) |kind| {
            var groups: u32 = 0;
            var devices: u64 = 0;
            for (merges.kind.items, 0..) |k, i| if (k == kind) {
                groups += 1;
                devices += merges.devicesOf(@intCast(i)).len;
            };
            if (groups == 0) continue;
            try w.print("  {s} {t}: {d} devices in {d} {s}, each one device\n", .{ side, kind, devices, groups, if (groups == 1) "group" else "groups" });
        }
    }
}

/// `lvs: ` and the verdict, when LVS compared: `match`, `inconclusive, <why>`,
/// or `mismatch, <n> discrepancies`, each of the `found` a row of the
/// violations. An `early` comparison (catalog LVS-082) says so on the verdict
/// line, `lvs (early): `, and after it names every check it left out.
/// Whatever the verdict, the names `lost` to labels on no shape follow it,
/// each with its label.
pub fn writeVerdict(w: *Writer, strings: *const StrTable, verdict: ?Verdict, found: usize, lost: []const Lost, early: bool) Writer.Error!void {
    const v = verdict orelse return;
    try w.writeAll(if (early) "lvs (early): " else "lvs: ");
    switch (v) {
        .match => try w.writeAll("match\n"),
        .inconclusive => |why| try w.print("inconclusive, {s}\n", .{switch (why) {
            .round_limit => "refinement kept splitting a class past its round limit",
            .ambiguous_top => "the reference has no unique top subcircuit",
        }}),
        .mismatch => {
            // A mismatch always names what differs (verdict.zig's `Verdict`).
            assert(found > 0);
            try w.print("mismatch, {d} {s}\n", .{ found, if (found == 1) "discrepancy" else "discrepancies" });
        },
    }
    if (lost.len > 0) {
        try w.writeAll("lvs names no net carries:\n");
        for (lost) |l| try w.print("  {s}, {s}\n", .{ strings.resolve(l.name), l.why });
    }
    if (!early) return;
    try w.writeAll("lvs (early) left out:\n");
    for (lvs_result.early_left_out) |what| try w.print("  {s}\n", .{what});
}

/// The stage lines, the area when there is one, then skipped (and not
/// selected, when any) before clean before the count.
pub fn writeSummary(w: *Writer, summary: Summary) Writer.Error!void {
    try w.writeAll("summary:\n");
    const stages = [_]struct { []const u8, StageStatus }{ .{ "drc", summary.drc }, .{ "erc", summary.erc }, .{ "lvs", summary.lvs }, .{ "pex", summary.pex } };
    for (stages) |stage| {
        try w.print("  {s}: ", .{stage[0]});
        switch (stage[1]) {
            .ran => try w.writeAll("ran\n"),
            .not_selected => try w.writeAll("not selected\n"),
            .skipped => |why| try w.print("skipped, {s}\n", .{why}),
            .refused => |why| try w.print("refused, {s}\n", .{why}),
        }
    }
    if (summary.area_um) |a| {
        try w.writeAll("  area: findings that touch (");
        try float.display(w, a[0]);
        try w.writeAll(", ");
        try float.display(w, a[1]);
        try w.writeAll(")-(");
        try float.display(w, a[2]);
        try w.writeAll(", ");
        try float.display(w, a[3]);
        try w.writeAll(") um\n");
        try w.print("  {d} violations outside the area, not listed; every rule ran on the whole layout\n", .{summary.violations_outside_area});
    }
    try w.print("  {d} rules skipped\n", .{summary.rules_skipped});
    if (summary.rules_not_selected > 0) try w.print("  {d} rules not selected\n", .{summary.rules_not_selected});
    try w.print("  {d} rules clean\n", .{summary.rules_clean});
    try w.print("  {d} violations: {d} errors, {d} warnings\n", .{ summary.violations, summary.errors, summary.warnings });
}

// ---- private ----

/// `, 2 gate nets nothing drives taken as ports by their label alone: a, b`,
/// `and N more` past the names held.
fn writeSpared(w: *Writer, strings: *const StrTable, spared: *const report.Spared) Writer.Error!void {
    assert(spared.count > 0);
    var buf: [report.Spared.most]StrId = undefined;
    const names = spared.sorted(strings, &buf);
    try w.print(", {d} gate {s} nothing drives taken as {s} by label alone: ", .{ spared.count, if (spared.count == 1) "net" else "nets", if (spared.count == 1) "a port" else "ports" });
    for (names, 0..) |name, k| try w.print("{s}{s}", .{ if (k > 0) ", " else "", strings.resolve(name) });
    if (spared.count > names.len) try w.print(" and {d} more", .{spared.count - names.len});
}

fn writeRows(w: *Writer, strings: *const StrTable, layers: *const LayerTable, grid: Grid, v: *const Violations) Writer.Error!void {
    // The sentinel sits past every table, so it never reads as a name.
    assert(layers.len() <= @backingInt(report.no_layer));
    var alike: Alike = .{};
    for (0..v.len()) |i| {
        const row: u32 = @intCast(i);
        const r = v.get(row);
        if (r.layer != report.no_layer) assert(@backingInt(r.layer) < layers.len());
        const differs = v.differences.of(row);
        if (differs) |x| if (!alike.lists(r.rule, x, if (v.markerOf(row) != null) r.at else null)) continue;
        // A second shape is only ever the partner of a first.
        if (r.shape_a == report.no_shape) assert(r.shape_b == report.no_shape);
        try w.print("  {s} {s}", .{ strings.resolve(r.rule), @tagName(r.severity) });
        if (r.layer != report.no_layer) try w.print(" layer {s}", .{strings.resolve(layers.name(r.layer))});
        if (differs) |x| {
            // One the reference alone has lies nowhere.
            if (v.markerOf(row) != null) try writeAt(w, grid, r.at);
            try writeShapes(w, strings, if (r.layer == report.no_layer) null else layers.name(r.layer), .{ shapeOf(v, r.shape_a), null });
            try w.writeAll(": ");
            try difference.writeText(w, strings, x, r.measured, r.limit);
            try w.writeByte('\n');
            continue;
        }
        try writeAt(w, grid, r.at);
        const place = v.placeOf(row);
        if (place == .none) {
            try w.writeAll(" measured ");
            try writeMeasurement(w, grid, r.measured);
            try w.writeAll(" against limit ");
            try writeMeasurement(w, grid, r.limit);
        } else {
            try w.writeByte(' ');
            try place.write(w, r.measured.exact(), r.limit.exact());
        }
        try writeShapes(w, strings, if (r.layer == report.no_layer) null else layers.name(r.layer), .{ shapeOf(v, r.shape_a), shapeOf(v, r.shape_b) });
        if (v.labelsOf(row)) |names| try w.print(" labels {s} and {s}", .{ strings.resolve(names[0]), strings.resolve(names[1]) });
        if (v.loadOf(row)) |load| try w.print(" loaded most by {s} {s}", .{ strings.resolve(load.instance), strings.resolve(load.terminal) });
        if (v.subjectOf(row)) |x| {
            try w.print(" {t} {s}", .{ x.what, strings.resolve(x.name) });
            if (x.layer) |layer| try w.print(" on {s}", .{strings.resolve(layer)});
            if (x.cell) |cell| try w.print(" in cell {s}", .{strings.resolve(cell)});
        }
        if (v.fixOf(row)) |fix| {
            try w.writeAll(" fix ");
            try writeMeasurement(w, grid, fix);
        }
        try w.writeByte('\n');
    }
    try alike.writeText(w, strings, grid);
}

/// ` at (2100 nm, 4300 nm)`.
fn writeAt(w: *Writer, grid: Grid, at: geom.Point) Writer.Error!void {
    try w.writeAll(" at (");
    try float.display(w, grid.toLength(at.x).raw);
    try w.writeAll(" nm, ");
    try float.display(w, grid.toLength(at.y).raw);
    try w.writeAll(" nm)");
}

/// ` on shape 7 and shape 9` when both are on the row's `layer`; else each
/// after its own layer's name, ` on via1 shape 7 and met1 shape 0`.
fn writeShapes(w: *Writer, strings: *const StrTable, layer: ?geom.StrId, shapes: [2]?report.LayerShape) Writer.Error!void {
    const bare = for (shapes) |maybe| {
        if (maybe) |s| if (layer == null or s.layer != layer.?) break false;
    } else true;
    for (shapes, [_][]const u8{ " on ", " and " }) |maybe, word| if (maybe) |s| {
        try w.writeAll(word);
        if (!bare) try w.print("{s} ", .{strings.resolve(s.layer)});
        try w.print("shape {d}", .{s.number});
    };
}

/// Lengths in `nm` and areas in `nm^2` through the grid; the rest as Rust's
/// `Measurement` Display: a ratio or count bare, `mV`, `uA`, `ohm`.
fn writeMeasurement(w: *Writer, grid: Grid, m: Measurement) Writer.Error!void {
    switch (m.kind) {
        .length => {
            try float.display(w, grid.toLength(@intCast(m.raw)).raw);
            try w.writeAll(" nm");
        },
        .area => {
            const per_dbu = grid.toLength(1).raw;
            try float.display(w, @as(f64, @floatFromInt(m.raw)) * per_dbu * per_dbu);
            try w.writeAll(" nm^2");
        },
        .count => try w.print("{d}", .{m.raw}),
        .ratio => try float.display(w, m.float()),
        .voltage, .current, .resistance => {
            try float.display(w, m.float());
            try w.writeAll(switch (m.kind) {
                .voltage => " mV",
                .current => " uA",
                else => " ohm",
            });
        },
    }
}

// ---- tests ----

test "a run renders to this exact text" {
    // Oracle: golden, written by hand in the format
    // docs/src/reference/report.md (Text report) shows, with the units
    // converted by hand: on a 2000 dbu/um grid (4200, 8600) is (2100 nm, 4300
    // nm), 4 dbu is 2 nm and 48 dbu^2 is 12 nm^2. Rust's row measured a length
    // against an area, which a Zig row (one kind per row) cannot hold, so the
    // area moved to a waived row with a fix hint, the two paths Rust's test
    // left out. Layer names: id 3 is the fourth entry the table was built from,
    // `met1`; the waived row is on `report.no_layer` and `report.no_shape`, so
    // the doc says its line has neither a layer nor a shape clause; its labels,
    // as a short's row carries them, print by name.
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var entries: [4]LayerTable.Entry = undefined;
    for (&entries, [_][]const u8{ "diff", "poly", "li1", "met1" }, 0..) |*e, name, k| e.* = .{ .name = try strings.intern(gpa, name), .layer = @intCast(k), .datatype = 0 };
    const layers = try LayerTable.build(arena.allocator(), &entries);
    const width = try strings.intern(gpa, "m1_min_width");
    const antenna = try strings.intern(gpa, "antenna_ratio");
    const sim = try strings.intern(gpa, "sim_dc");
    const runs = [_]RuleRun{
        .{ .rule = width, .outcome = .ran, .examined = 4_231, .violations = 1 },
        .{ .rule = antenna, .outcome = .{ .skipped = .no_design_intent }, .examined = 0, .violations = 0 },
        .{ .rule = sim, .outcome = .refused, .examined = 0, .violations = 0 },
    };
    const refusals = [_]Refusal{.{ .rule = sim, .why = "ngspice is not on PATH" }};
    var violations: Violations = .{};
    defer violations.deinit(gpa);
    try violations.push(gpa, .{ .rule = width, .layer = @fromBackingInt(3), .severity = .@"error", .at = .{ .x = 4_200, .y = 8_600 }, .measured = .length(4), .limit = .length(200), .shape_a = @fromBackingInt(17), .shape_b = @fromBackingInt(19) });
    // li1's shapes start at row 4 and met1's at row 10; diff and poly hold none.
    try violations.layers.name(gpa, layers.name(@fromBackingInt(3)), @fromBackingInt(10));
    try violations.layers.name(gpa, layers.name(@fromBackingInt(2)), @fromBackingInt(4));
    try violations.push(gpa, .{ .rule = width, .layer = @fromBackingInt(3), .severity = .@"error", .at = .{ .x = 0, .y = 0 }, .measured = .length(4), .limit = .length(200), .shape_a = @fromBackingInt(10), .shape_b = @fromBackingInt(9) });
    try violations.push(gpa, .{ .rule = width, .layer = @fromBackingInt(3), .severity = .@"error", .at = .{ .x = 0, .y = 0 }, .measured = .length(4), .limit = .length(200), .shape_a = @fromBackingInt(4), .shape_b = report.no_shape });
    var waived: Violations = .{};
    defer waived.deinit(gpa);
    try waived.push(gpa, .{ .rule = antenna, .layer = report.no_layer, .severity = .warning, .at = .{ .x = 1, .y = -3 }, .measured = .area(48), .limit = .area(40), .shape_a = report.no_shape, .shape_b = report.no_shape });
    try waived.setFix(gpa, 0, .area(8));
    try waived.setLabels(gpa, 0, .{ try strings.intern(gpa, "VDD"), try strings.intern(gpa, "VSS") });
    const summary: Summary = .{
        .drc = .ran,
        .erc = .{ .refused = "bad grid" },
        .lvs = .{ .skipped = "no reference netlist was supplied" },
        .pex = .not_selected,
        .violations = 1,
        .errors = 1,
        .warnings = 0,
        .rules_clean = 0,
        .rules_skipped = 1,
    };
    const grid = try Grid.init(2_000);
    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    const no_merges: Merges = .{};
    try writeRuns(&out.writer, &strings, &runs, &refusals, &.{});
    try writeViolations(&out.writer, &strings, &layers, grid, &violations, &waived);
    try writeMerges(&out.writer, &no_merges, &no_merges);
    try writeVerdict(&out.writer, &strings, null, 0, &.{}, false);
    try writeSummary(&out.writer, summary);
    try std.testing.expectEqualStrings(
        \\rules:
        \\  m1_min_width: ran, examined 4231 shapes, found 1 violations
        \\  antenna_ratio: skipped, no design intent was supplied, examined 0 shapes, found 0 violations
        \\  sim_dc: refused (ngspice is not on PATH), examined 0 shapes, found 0 violations
        \\violations: 3
        \\  m1_min_width error layer met1 at (2100 nm, 4300 nm) measured 2 nm against limit 100 nm on shape 7 and shape 9
        \\  m1_min_width error layer met1 at (0 nm, 0 nm) measured 2 nm against limit 100 nm on met1 shape 0 and li1 shape 5
        \\  m1_min_width error layer met1 at (0 nm, 0 nm) measured 2 nm against limit 100 nm on li1 shape 0
        \\waived: 1
        \\  antenna_ratio warning at (0.5 nm, -1.5 nm) measured 12 nm^2 against limit 10 nm^2 labels VDD and VSS fix 2 nm^2
        \\summary:
        \\  drc: ran
        \\  erc: refused, bad grid
        \\  lvs: skipped, no reference netlist was supplied
        \\  pex: not selected
        \\  1 rules skipped
        \\  0 rules clean
        \\  1 violations: 1 errors, 0 warnings
        \\
    , out.written());
}

test "the lvs merges and verdict render as plain sentences, names bare" {
    // Oracle: spec example, written by hand from each `Discrepancy` field's
    // doc (check/lvs/verdict.zig): every name id is the text it interns,
    // bare; a net with no name says `unnamed`; a role is its own word, a
    // passive's terminal `pin <k>`; no Debug form (`Some(`, `None`, quotes,
    // `Variant { .. }`) appears. The merge and instance lines are
    // format.rs's `writeln!` formats.
    const gpa = std.testing.allocator;
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    const nch = try strings.intern(gpa, "nch");
    const path = try strings.intern(gpa, "X1.X2");
    const cell = try strings.intern(gpa, "inv");
    const vdd = try strings.intern(gpa, "VDD");
    const w_param = try strings.intern(gpa, "w");
    const l_param = try strings.intern(gpa, "l");
    const pch = try strings.intern(gpa, "pch");
    var layout_merges: Merges = .{};
    defer layout_merges.deinit(gpa);
    try layout_merges.kind.append(gpa, .parallel);
    try layout_merges.model.append(gpa, nch);
    try layout_merges.device_start.appendSlice(gpa, &.{ 0, 3 });
    try layout_merges.device.appendSlice(gpa, &.{ 0, 4, 7 });
    var reference_merges: Merges = .{};
    defer reference_merges.deinit(gpa);
    try reference_merges.kind.append(gpa, .series);
    try reference_merges.model.append(gpa, nch);
    try reference_merges.device_start.appendSlice(gpa, &.{ 0, 2 });
    try reference_merges.device.appendSlice(gpa, &.{ 1, 2 });
    // One row per kind of difference, `at` where the layout has an end, in
    // nm on a 1 nm grid, with its shape's number on its layer.
    var entries = [_]LayerTable.Entry{.{ .name = try strings.intern(gpa, "ngate"), .layer = 0, .datatype = 0 }};
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const layers = try LayerTable.build(arena.allocator(), &entries);
    const rule = try strings.intern(gpa, "lvs.r");
    const m0 = try strings.intern(gpa, "M0");
    const card: report.End = .{ .model = nch, .path = path, .name = m0 };
    const drawn: report.End = .{ .model = nch };
    const on = struct {
        fn net(end: report.End, n: report.End.Net) report.End {
            var out = end;
            out.net = n;
            return out;
        }
    }.net;
    const rows = [_]struct { report.Difference, bool, Measurement, Measurement }{
        .{ .{ .layout = drawn }, true, .count(1), .count(0) },
        .{ .{ .reference = .{ .model = nch, .path = path, .name = m0, .more = 2 } }, false, .count(1), .count(0) },
        .{ .{ .reference = .{ .model = cell, .path = path } }, false, .count(2), .count(0) },
        .{ .{ .reference = .{ .net = .unnamed } }, false, .count(1), .count(0) },
        .{ .{ .layout = .{ .net = .{ .named = vdd }, .cell = cell } }, true, .count(1), .count(0) },
        .{ .{ .what = .{ .terminal = .{ .pin = 1 } }, .layout = on(drawn, .{ .named = vdd }), .reference = on(card, .unnamed) }, true, .count(1), .count(0) },
        .{ .{ .what = .{ .terminal = .drain }, .layout = drawn, .reference = on(card, .{ .named = vdd }) }, true, .count(1), .count(0) },
        .{ .{ .what = .{ .param = w_param }, .layout = drawn, .reference = card }, true, .ratio(1e-6), .ratio(1.5) },
        .{ .{ .what = .{ .unmeasured = l_param }, .layout = drawn, .reference = card }, true, .count(1), .count(0) },
        .{ .{ .what = .{ .bent_gate = w_param }, .layout = drawn, .reference = card }, true, .count(1), .count(0) },
        .{ .{ .layout = .{ .model = nch, .more = 1 }, .reference = .{ .model = pch, .name = m0 } }, true, .count(1), .count(0) },
        .{ .{}, false, .count(2), .count(3) },
    };
    var found: Violations = .{};
    defer found.deinit(gpa);
    try found.layers.name(gpa, layers.name(@fromBackingInt(0)), @fromBackingInt(5));
    for (rows, 0..) |r, k| {
        const layer: geom.LayerId = if (r[1]) @fromBackingInt(0) else report.no_layer;
        const shape: geom.PolyId = if (r[1]) @fromBackingInt(8) else report.no_shape;
        try found.push(gpa, .{ .rule = rule, .layer = layer, .severity = .@"error", .at = .{ .x = 3, .y = 4 }, .measured = r[2], .limit = r[3], .shape_a = shape, .shape_b = report.no_shape });
        try found.differences.append(gpa, @intCast(k), r[0]);
        if (r[1]) try found.setMarker(gpa, @intCast(k), .{ .shape = .box, .points = &.{ .{ .x = 3, .y = 4 }, .{ .x = 5, .y = 6 } } });
    }
    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    try writeVerdict(&out.writer, &strings, .mismatch, rows.len, &.{}, false);
    try writeViolations(&out.writer, &strings, &layers, .{ .dbu_per_um = 1000 }, &found, &.{});
    try writeMerges(&out.writer, &layout_merges, &reference_merges);
    try writeVerdict(&out.writer, &strings, .{ .inconclusive = .round_limit }, 0, &.{}, false);
    try writeVerdict(&out.writer, &strings, .match, 0, &.{.{ .name = vdd, .why = "a port of the reference: its label at (1, 2) um on met1_label in cell TOP lies on no shape" }}, false);
    try std.testing.expectEqualStrings(
        \\lvs: mismatch, 12 discrepancies
        \\violations: 12
        \\  lvs.r error layer ngate at (3 nm, 4 nm) on shape 3: layout nch has no partner
        \\  lvs.r error: reference X1.X2.M0 (nch, 2 more merged) has no partner
        \\  lvs.r error: none of the 2 devices of reference X1.X2 (inv) has a partner
        \\  lvs.r error: an unnamed reference net has no partner
        \\  lvs.r error layer ngate at (3 nm, 4 nm) on shape 3: layout net VDD in cell inv has no partner
        \\  lvs.r error layer ngate at (3 nm, 4 nm) on shape 3: the pin 1 of layout nch is on net VDD, of reference X1.X2.M0 (nch) on an unnamed net
        \\  lvs.r error layer ngate at (3 nm, 4 nm) on shape 3: the drain of reference X1.X2.M0 (nch) is on net VDD, where layout nch has none
        \\  lvs.r error layer ngate at (3 nm, 4 nm) on shape 3: w is 1e-6 on layout nch, 1.5 on reference X1.X2.M0 (nch)
        \\  lvs.r error layer ngate at (3 nm, 4 nm) on shape 3: reference X1.X2.M0 (nch) states l, which layout nch does not measure
        \\  lvs.r error layer ngate at (3 nm, 4 nm) on shape 3: reference X1.X2.M0 (nch) states w, which layout nch does not measure: its gate is not a rectangle between its source and drain, so its box gives no w or l; put `measure edges` on its `device` line
        \\  lvs.r error layer ngate at (3 nm, 4 nm) on shape 3: layout nch (1 more merged) is paired with reference M0 (pch), another model
        \\  lvs.r error: a class holds 2 layout nodes against 3 reference nodes
        \\lvs merges:
        \\  layout parallel: 3 devices in 1 group, each one device
        \\  reference series: 2 devices in 1 group, each one device
        \\lvs: inconclusive, refinement kept splitting a class past its round limit
        \\lvs: match
        \\lvs names no net carries:
        \\  VDD, a port of the reference: its label at (1, 2) um on met1_label in cell TOP lies on no shape
        \\
    , out.written());
}
