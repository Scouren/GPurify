//! The dynamic IR drop report (catalog ERC-E11, report E22). In: the
//! `DynamicOut` the first walked RLC `dynamic_ir_drop` row left (check's
//! erc/power/drops.zig). Out: its load and feed tables in the text report
//! and in the JSON one (its `dynamic` key), and the plain wave table
//! `--dynamic-waves <path>` writes. A run with no walked RLC row writes no
//! table, and the JSON report no `dynamic` key, so its bytes are as before.
//!
//! The text table, after the violations: `dynamic ir drop <rule>: <n>
//! loads, <m> feeds`, then a line per load, `load <instance or -> at (<x>
//! nm, <y> nm) <drop> mV at <t> ps`, and a line per feed, `feed at (<x>
//! nm, <y> nm) <current> uA at <t> ps, <di/dt> uA/ps at <t> ps`. Numbers as
//! the text report prints a measured value (geom.float `display`). In
//! JSON: `"dynamic":{"rule", "loads":[{"instance", "at", "drop", "time"}],
//! "feeds":[{"at", "current", "current_time", "slew", "slew_time"}]}`, each
//! number `{"unit", "value"}` in `fixed6`, a load's `instance` null when
//! unnamed.
//!
//! The wave file is text, `#` a comment, one record per line:
//! - `gpurify-dynamic-waves 1`
//! - `rule <rule>`
//! - per probe, `probe <k> <x nm> <y nm>`
//! - per step, `<t ps> <drop mV>...`, one drop per probe in probe order.
//! Every number is the shortest decimal that reads back as the same `f64`.
//!
//! Contents:
//! - `pub fn writeText(w: *std.Io.Writer, strings: *const StrTable, d: *const DynamicOut) std.Io.Writer.Error!void`
//! - `pub fn writeJson(w: *std.Io.Writer, strings: *const StrTable, d: *const DynamicOut) std.Io.Writer.Error!void`
//! - `pub fn writeWaves(w: *std.Io.Writer, strings: *const StrTable, d: *const DynamicOut) std.Io.Writer.Error!void`

const std = @import("std");
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const geom = @import("geom");
const Grid = geom.Grid;
const Point = geom.Point;
const StrTable = geom.StrTable;
const float = geom.float;
const DynamicOut = @import("check").erc.power.drops.DynamicOut;
const writeString = @import("json.zig").writeString;

/// The load and feed tables; nothing when no RLC row was walked.
pub fn writeText(w: *Writer, strings: *const StrTable, d: *const DynamicOut) Writer.Error!void {
    if (!d.solved) return;
    assertOut(d);
    try w.print("dynamic ir drop {s}: {d} loads, {d} feeds\n", .{ strings.resolve(d.rule), d.load_mv.items.len, d.feed_ua.items.len });
    for (d.load_instance.items, d.load_at.items, d.load_mv.items, d.load_ps.items) |instance, at, mv, ps| {
        try w.print("  load {s} at ", .{if (instance) |i| strings.resolve(i) else "-"});
        try point(w, d.grid, at);
        try w.writeByte(' ');
        try float.display(w, mv);
        try w.writeAll(" mV at ");
        try float.display(w, ps);
        try w.writeAll(" ps\n");
    }
    for (d.feed_at.items, d.feed_ua.items, d.feed_ps.items, d.feed_slew.items, d.feed_slew_ps.items) |at, ua, ps, slew, slew_ps| {
        try w.writeAll("  feed at ");
        try point(w, d.grid, at);
        try w.writeByte(' ');
        try float.display(w, ua);
        try w.writeAll(" uA at ");
        try float.display(w, ps);
        try w.writeAll(" ps, ");
        try float.display(w, slew);
        try w.writeAll(" uA/ps at ");
        try float.display(w, slew_ps);
        try w.writeAll(" ps\n");
    }
}

/// `,"dynamic":{...}`, to follow a JSON key; nothing when no RLC row was
/// walked.
pub fn writeJson(w: *Writer, strings: *const StrTable, d: *const DynamicOut) Writer.Error!void {
    if (!d.solved) return;
    assertOut(d);
    try w.writeAll(",\"dynamic\":{\"rule\":");
    try writeString(w, strings.resolve(d.rule));
    try w.writeAll(",\"loads\":[");
    for (d.load_instance.items, d.load_at.items, d.load_mv.items, d.load_ps.items, 0..) |instance, at, mv, ps, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeAll("{\"instance\":");
        if (instance) |id| try writeString(w, strings.resolve(id)) else try w.writeAll("null");
        try w.writeAll(",\"at\":");
        try jsonPoint(w, d.grid, at);
        try quantity(w, "drop", "mV", mv);
        try quantity(w, "time", "ps", ps);
        try w.writeByte('}');
    }
    try w.writeAll("],\"feeds\":[");
    for (d.feed_at.items, d.feed_ua.items, d.feed_ps.items, d.feed_slew.items, d.feed_slew_ps.items, 0..) |at, ua, ps, slew, slew_ps, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeAll("{\"at\":");
        try jsonPoint(w, d.grid, at);
        try quantity(w, "current", "uA", ua);
        try quantity(w, "current_time", "ps", ps);
        try quantity(w, "slew", "uA/ps", slew);
        try quantity(w, "slew_time", "ps", slew_ps);
        try w.writeByte('}');
    }
    try w.writeAll("]}");
}

/// The wave file (module doc). Asserts a walked row with its waves.
pub fn writeWaves(w: *Writer, strings: *const StrTable, d: *const DynamicOut) Writer.Error!void {
    assert(d.solved and d.want_waves);
    assertOut(d);
    try w.print("gpurify-dynamic-waves 1\nrule {s}\n", .{strings.resolve(d.rule)});
    for (d.probe_at.items, 0..) |at, k| {
        try w.print("probe {d} ", .{k});
        try float.display(w, d.grid.toLength(at.x).raw);
        try w.writeByte(' ');
        try float.display(w, d.grid.toLength(at.y).raw);
        try w.writeByte('\n');
    }
    try w.writeAll("# time_ps drop_mv per probe\n");
    const width = @as(usize, d.probeCount()) + 1;
    for (d.wave.items, 0..) |v, k| {
        try float.display(w, v);
        try w.writeByte(if ((k + 1) % width == 0) '\n' else ' ');
    }
}

// ---- private ----

fn assertOut(d: *const DynamicOut) void {
    const loads = d.load_mv.items.len;
    assert(d.load_instance.items.len == loads and d.load_at.items.len == loads and d.load_ps.items.len == loads);
    const feeds = d.feed_ua.items.len;
    assert(d.feed_at.items.len == feeds and d.feed_ps.items.len == feeds and d.feed_slew.items.len == feeds and d.feed_slew_ps.items.len == feeds);
    assert(d.wave.items.len % (@as(usize, d.probeCount()) + 1) == 0);
}

/// `,"<name>":{"unit":"<unit>","value":…}`.
fn quantity(w: *Writer, name: []const u8, unit: []const u8, value: f64) Writer.Error!void {
    try w.print(",\"{s}\":{{\"unit\":\"{s}\",\"value\":", .{ name, unit });
    try float.fixed6(w, value);
    try w.writeByte('}');
}

/// `(x nm, y nm)`.
fn point(w: *Writer, grid: Grid, p: Point) Writer.Error!void {
    try w.writeByte('(');
    try float.display(w, grid.toLength(p.x).raw);
    try w.writeAll(" nm, ");
    try float.display(w, grid.toLength(p.y).raw);
    try w.writeAll(" nm)");
}

/// `{"unit":"nm","x":…,"y":…}`, as a finding's `at`.
fn jsonPoint(w: *Writer, grid: Grid, p: Point) Writer.Error!void {
    try w.writeAll("{\"unit\":\"nm\",\"x\":");
    try float.fixed6(w, grid.toLength(p.x).raw);
    try w.writeAll(",\"y\":");
    try float.fixed6(w, grid.toLength(p.y).raw);
    try w.writeByte('}');
}
