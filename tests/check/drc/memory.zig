//! A DRC run that memory fails, at any allocation, returns and holds
//! nothing. A scheduler that stops a rule for memory and runs it again
//! relies on it.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const ingest = @import("ingest");
const check = @import("check");
const testgen = @import("testgen");
const gpa = testing.allocator;

const head =
    \\grid 1nm
    \\layer well = gds(1, 0)
    \\layer m1 = gds(3, 0)
    \\layer hv = gds(4, 0)
    \\connect conductors [well, m1]
    \\connect touch_within_layer
    \\layer well_hv = well.interacting(hv)
    \\rule pair space(well_hv, m1; nets: different) >= 40nm
    \\
;

// ---- private ----

/// The deck's one rule over `store`, all of it on `a`.
fn ruleOn(a: Allocator, rules: *const check.drc.RuleSet, store: *const geom.GeometryStore, nets: []const u32) !void {
    var out: check.report.Violations = .{};
    defer out.deinit(a);
    var runs: std.ArrayList(check.report.RuleRun) = .empty;
    defer runs.deinit(a);
    try check.drc.run(a, .cpu, null, rules, store, nets, &out, &runs);
    try testing.expectEqual(.ran, runs.items[0].outcome);
    try testing.expect(out.len() > 0);
}

// ---- tests ----

test "a net spacing over a derived layer leaks nothing at any failed allocation" {
    // Oracle: std.testing.checkAllAllocationFailures, every allocation of
    // the rule failed in turn: `error.OutOfMemory` and all freed. The
    // derived wells take their nets from the drawn ones they overlap, on the
    // rectangle path and, with one corner cut, on the polygon path.
    for ([_]bool{ false, true }) |cut| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var strings: geom.StrTable = .empty;
        var diag: check.deck.compile.Diag = .{};
        const grid = try geom.Grid.init(1000);
        const parsed = try ingest.deck.parseDeck(a, a, head, grid, &strings, &diag.deck);
        var lb: testgen.shapes.LayoutBuilder = .init(@intCast(parsed.layers.len()));
        const id = struct {
            fn of(d: *const @TypeOf(parsed), s: *const geom.StrTable, name: []const u8) u16 {
                return @backingInt(d.layers.id(s, name).?);
            }
        }.of;
        for ([_]i64{ 0, 400 }) |x| {
            const well = id(&parsed, &strings, "well");
            if (cut) {
                _ = try lb.push(a, well, &.{ x, x + 70, x + 100, x + 100, x }, &.{ 0, 0, 30, 100, 100 });
            } else _ = try lb.push(a, well, &.{ x, x + 100, x + 100, x }, &.{ 0, 0, 100, 100 });
            _ = try lb.push(a, id(&parsed, &strings, "hv"), &.{ x, x + 50, x + 50, x }, &.{ 0, 0, 50, 50 });
            _ = try lb.push(a, id(&parsed, &strings, "m1"), &.{ x + 120, x + 140, x + 140, x + 120 }, &.{ 0, 0, 50, 50 });
        }
        var store: geom.GeometryStore = .empty;
        var ids: testgen.shapes.Ids = .{};
        try lb.finish(a, &store, &ids);
        try ingest.layout.deriveLayersInto(a, &store, &parsed.layers, &.{}, &strings, &.{});
        var nets: check.topology.NetTable = .{};
        try check.topology.extractNetsInto(a, a, &store, &parsed.connectivity, &nets);
        const compiled = try check.deck.compile.fromDeck(a, parsed, grid, &strings, &diag);
        try testing.checkAllAllocationFailures(gpa, ruleOn, .{ &compiled.drc, &store, nets.netColumn() });
    }
}
