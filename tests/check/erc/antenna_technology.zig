//! `antenna_technology` (ERC-A18): antenna limits for SOI, FinFET and
//! bonded wafers, where no public rule set gives a value, so the deck must.
//! A 1 µm² gate under 30 µm × 0.4 µm of met1 reads 12; a FinFET row's
//! `gate_factor` of 2 doubles the gate area and halves that to 6; a diode
//! on the net earns no credit. A row without its values is refused.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const fixture = @import("fixture.zig");
const pa = @import("ported_antenna/root.zig");
const Layout = fixture.Layout;
const Expect = fixture.Expect;

/// The first gate's centre, where its finding sits.
const g1 = [2]i64{ 500, 500 };

// ---- private ----

/// The gate stub under 12 µm² of met1, with a 1 µm² diode contacted to it
/// when `diode` is set.
fn layout(a: Allocator, diode: bool) !Layout {
    var l = try pa.gateStub(a, "gate");
    try pa.rect(a, &l, "met1", .{ 0, 1600, 30_000, 2000 });
    if (diode) {
        try pa.rect(a, &l, "diff", .{ 2000, 1000, 3000, 2000 });
        try pa.rect(a, &l, "cont", .{ 2400, 1700, 2600, 1900 });
    }
    return l;
}

/// The one row "at" for `technology` with the deck's `values`.
fn deck(a: Allocator, technology: []const u8, values: []const u8) ![]const u8 {
    return pa.antennaDeck(a, try std.fmt.allocPrint(a, "rule at antenna_technology(gate, met1; technology: {s}, {s})", .{ technology, values }));
}

// Oracle: hand-worked: met1 12 µm² over a 1 µm² gate is 12; FinFET's
// gate_factor 2 makes the gate 2 µm², so 6. Swept one part in a thousand
// either side. A drawn diode on the net leaves both unchanged (the kind
// credits none: the SOI junction drains into buried oxide).
test "an antenna technology row judges the ratio over the deck's gate factor and credits no diode" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var o: pa.Out = .{ .arena = a };
    for ([_]struct { []const u8, []const u8, f64 }{
        .{ "finfet", "gate_factor: 2", 6 },
        .{ "soi", "gate_factor: none", 12 },
        .{ "bonded", "gate_factor: 1", 12 },
    }) |c| for ([_]bool{ false, true }) |diode| for (pa.sweep(c[2])) |limit| try o.add(.{
        .name = try std.fmt.allocPrint(a, "erc/antenna_technology/{s}/{}/{s}", .{ c[0], diode, pa.side(limit, c[2]) }),
        .deck = try deck(a, c[0], try std.fmt.allocPrint(a, "max_ratio: {d}, {s}", .{ limit, c[1] })),
        .layout = try layout(a, diode),
        .expect = try pa.rule(a, "at", try pa.ratioFindings(a, &.{.{ .value = c[2], .at = g1 }}, limit)),
    });
    try fixture.checkAll(o.list.items);
}

// Oracle: the kind's contract (E37: no public values, fail closed): a row
// whose deck wrote `none` for the limit, or a FinFET row with no gate
// factor, is refused by its rule id and examines nothing.
test "an antenna technology row without the deck's values is refused" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var o: pa.Out = .{ .arena = a };
    for ([_]struct { []const u8, []const u8 }{
        .{ "soi", "max_ratio: none, gate_factor: none" },
        .{ "bonded", "max_ratio: none, gate_factor: 1" },
        .{ "finfet", "max_ratio: none, gate_factor: 2" },
        .{ "finfet", "max_ratio: 10, gate_factor: none" },
    }, 0..) |c, i| try o.add(.{
        .name = try std.fmt.allocPrint(a, "erc/antenna_technology/refused/{d}", .{i}),
        .deck = try deck(a, c[0], c[1]),
        .layout = try layout(a, false),
        .expect = try a.dupe(Expect, &.{.{ .id = "at", .outcome = .refused }}),
    });
    try fixture.checkAll(o.list.items);
}
