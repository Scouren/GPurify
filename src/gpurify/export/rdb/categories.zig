//! What the two results-database writers share (gap report F02). In: a run's
//! rule records and its findings in canonical order. Out: one category per
//! rule (its rows, a contiguous run of the table, and a description from
//! the deck), and coordinates in micrometres at the grid's precision.
//! Cites: KLayout's report database (`rdb::Category`), whose categories the
//! ASCII results format calls rule checks.
//!
//! Contents:
//! - `pub const Report = struct`
//! - `pub const Categories = struct`, `deinit(c: *Categories, gpa: Allocator) void`, `len(c: *const Categories) u32`
//! - `pub fn categoriesInto(gpa: Allocator, report: *const Report, out: *Categories) Allocator.Error!void`
//! - `pub fn writeDescription(w: *Writer, report: *const Report, rule: StrId) Writer.Error!void`
//! - `pub fn writeUm(w: *Writer, v: Dbu, dbu_per_um: i64) Writer.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Grid = geom.Grid;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const LayerTable = ingest.deck.LayerTable;
const RuleTable = ingest.deck.RuleTable;
const check = @import("check");
const RuleRun = check.report.RuleRun;
const Violations = check.report.Violations;

/// One run's report, as both writers read it. Every pointer is borrowed.
pub const Report = struct {
    /// The cell every item is in: the layout is flattened, so its top.
    top: []const u8,
    grid: Grid,
    strings: *const StrTable,
    /// The deck's rules and layers, which describe each category.
    rules: *const RuleTable,
    layers: *const LayerTable,
    /// One category per record, in this order, clean rules included.
    runs: []const RuleRun,
    /// The findings, in canonical order (each rule's rows contiguous).
    violations: *const Violations,
};

/// The categories, SoA: rule `rule[k]` holds rows `first[k]..` of the
/// table, `count[k]` of them.
pub const Categories = struct {
    rule: std.ArrayList(StrId) = .empty,
    first: std.ArrayList(u32) = .empty,
    count: std.ArrayList(u32) = .empty,

    pub fn deinit(c: *Categories, gpa: Allocator) void {
        c.rule.deinit(gpa);
        c.first.deinit(gpa);
        c.count.deinit(gpa);
    }

    pub fn len(c: *const Categories) u32 {
        return @intCast(c.rule.items.len);
    }
};

/// Refills `out`: the records' rules in their order (a `not_selected` one
/// left out), then any rule with a finding but no record, in row order. Asserts each rule's rows are
/// contiguous (canonical order guarantees it) and every row lands in
/// exactly one category.
pub fn categoriesInto(gpa: Allocator, report: *const Report, out: *Categories) Allocator.Error!void {
    out.rule.clearRetainingCapacity();
    out.first.clearRetainingCapacity();
    out.count.clearRetainingCapacity();
    var index: std.AutoArrayHashMapUnmanaged(StrId, u32) = .empty;
    defer index.deinit(gpa);
    // A rule the run's recipe left out was not checked: it gets no
    // category, so it never reads as a clean one, and it has no findings.
    for (report.runs) |run| if (run.outcome != .not_selected) try add(gpa, out, &index, run.rule);
    const v = report.violations;
    var row: u32 = 0;
    while (row < v.len()) {
        const rule = v.rule.items[row];
        const end = std.mem.findNonePos(StrId, v.rule.items, row, &.{rule}) orelse v.len();
        for (report.runs) |run| if (run.rule == rule) assert(run.outcome != .not_selected);
        try add(gpa, out, &index, rule);
        const k = index.get(rule).?;
        assert(out.count.items[k] == 0); // a rule's rows are one run
        out.first.items[k] = row;
        out.count.items[k] = @intCast(end - row);
        row = @intCast(end);
    }
    var total: u64 = 0;
    for (out.count.items) |n| total += n;
    assert(total == v.len());
}

/// The deck's statement of `rule` as `kind(layer, ...)`; nothing for a rule
/// the deck does not state (an LVS or system report id).
pub fn writeDescription(w: *Writer, report: *const Report, rule: StrId) Writer.Error!void {
    const spec = for (report.rules.spec) |s| {
        if (s.id == rule) break s;
    } else return;
    try w.print("{s}(", .{report.strings.resolve(spec.kind)});
    for (report.rules.layersOf(spec), 0..) |layer, i| {
        if (i > 0) try w.writeAll(", ");
        try w.writeAll(report.strings.resolve(report.layers.name(layer)));
    }
    try w.writeByte(')');
}

/// `v` grid units in micrometres: exact digits when the grid is a power of
/// ten per micrometre (`0.05`, `-12`, never `0.05000`), else Rust's
/// shortest `{}` of the quotient.
pub fn writeUm(w: *Writer, v: Dbu, dbu_per_um: i64) Writer.Error!void {
    assert(dbu_per_um > 0);
    var digits: usize = 0;
    var scale: i64 = 1;
    while (scale < dbu_per_um and digits < 18) : (digits += 1) scale *= 10;
    if (scale != dbu_per_um) return geom.float.display(w, @as(f64, @floatFromInt(v)) / @as(f64, @floatFromInt(dbu_per_um)));
    if (v < 0) try w.writeByte('-');
    const magnitude = @abs(v);
    try w.print("{d}", .{magnitude / @as(u64, @intCast(scale))});
    var frac = magnitude % @as(u64, @intCast(scale));
    if (frac == 0) return;
    // Trailing zeros dropped: the shortest exact decimal.
    while (frac % 10 == 0) : (digits -= 1) frac /= 10;
    var text: [20]u8 = undefined;
    const shown = std.fmt.bufPrint(&text, "{d}", .{frac}) catch unreachable; // a u64 fits 20 digits
    assert(shown.len <= digits);
    try w.writeByte('.');
    try w.splatByteAll('0', digits - shown.len);
    try w.writeAll(shown);
}

// ---- private ----

/// Appends `rule` as a category unless it is one.
fn add(gpa: Allocator, out: *Categories, index: *std.AutoArrayHashMapUnmanaged(StrId, u32), rule: StrId) Allocator.Error!void {
    const slot = try index.getOrPut(gpa, rule);
    if (slot.found_existing) return;
    slot.value_ptr.* = out.len();
    try out.rule.append(gpa, rule);
    try out.first.append(gpa, 0);
    try out.count.append(gpa, 0);
    assert(out.rule.items.len == index.count());
}

// ---- tests ----

test "micrometres print exactly at the grid's precision" {
    // Oracle: hand-worked decimals. On a 1 nm grid (1000 per um) 50 is
    // 0.05, -1500 is -1.5 and 2000 is 2; on a 0.5 nm grid (2000 per um),
    // 1 is 0.0005; on 3 per um, 1 is 1/3 as an f64.
    const cases = [_]struct { Dbu, i64, []const u8 }{
        .{ 50, 1000, "0.05" },     .{ -1500, 1000, "-1.5" }, .{ 2000, 1000, "2" },
        .{ 0, 1000, "0" },         .{ 1, 2000, "0.0005" },   .{ 1, 3, "0.3333333333333333" },
        .{ -7, 10000, "-0.0007" },
    };
    var buf: [64]u8 = undefined;
    for (cases) |c| {
        var w: Writer = .fixed(&buf);
        try writeUm(&w, c[0], c[1]);
        try std.testing.expectEqualStrings(c[2], w.buffered());
    }
}
