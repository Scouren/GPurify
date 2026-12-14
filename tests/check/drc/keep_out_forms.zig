//! `keep_out_zone`'s LEF58_KEEPOUTZONE forms beyond ENDEXTENSION and
//! SIDEEXTENSION (DRC-126, D28): the `EXTENSION side forward` form (one
//! zone), square cut classes, and the qualifiers refused by name
//! (`SPIRALEXTENSION` but 0, `EXCEPTEXACTALIGNED`, `SAMEMASK`). Each
//! case is drawn by hand and run under the eight symmetries of the square
//! at two translations; `cut_class_brute.zig` holds the EXTENSION form to a
//! brute-force reference.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const check = @import("check");
const common = @import("common.zig");
const F = common.Finding;
const Layout = common.Layout;
const gpa = common.gpa;

const head = "grid 1nm\nlayer v = gds(1, 0)\n";

const none: []const F = &.{};

// ---- private ----

/// `rule` over `boxes` on `v`: row `k`'s findings, everywhere.
fn expect(rule: []const u8, boxes: []const [4]i64, findings: []const F) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var l: Layout = .{};
    defer l.deinit();
    try l.rects("v", boxes);
    try common.checkEverywhere(rule, try std.mem.concat(arena.allocator(), u8, &.{ head, rule, "\n" }), &l, &.{.{ .id = "k", .findings = findings }});
}

fn area(comptime a: i128) []const F {
    return comptime &[_]F{F.area(a)};
}

/// Compiles `rule`; the error and the parameter its diagnostic names, or
/// null for a deck that loads.
fn load(a: Allocator, rule: []const u8) !?struct { anyerror, []const u8 } {
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: check.deck.compile.Diag = .{};
    var deck = check.deck.compile.compile(gpa, a, try std.mem.concat(a, u8, &.{ head, rule, "\n" }), try geom.Grid.init(1000), &strings, &diag) catch |err| {
        return .{ err, try a.dupe(u8, diag.rule.param) };
    };
    deck.deinit(gpa);
    return null;
}

// ---- tests ----

test "the EXTENSION form keeps one zone out round the cut" {
    // Oracle: LEF58_KEEPOUTZONE CUTCLASS c EXTENSION side forward: one
    // zone, the cut lengthened by forward at each end and widened by side
    // each side. By hand for a 300 x 100 bar, zone x -20..320, y -50..150:
    // a square above it 20 off (30 inside: 3000); past its end 10 off
    // (10 inside: 1000); 20 off (touching: clean); 60 above (clean, though
    // the END/SIDE form's end zone of 80 would hold it).
    const d = "rule k keep_out_zone(v; class: 100nm x 300nm, to: none, side: 50nm, forward: 20nm)";
    const bar = [4]i64{ 0, 0, 300, 100 };
    try expect(d, &.{ bar, .{ 100, 120, 200, 220 } }, area(3000));
    try expect(d, &.{ bar, .{ 310, 0, 410, 100 } }, area(1000));
    try expect(d, &.{ bar, .{ 320, 0, 420, 100 } }, none);
    try expect(d, &.{ bar, .{ 100, 160, 200, 260 } }, none);
    // `to`: only 100 nm squares are held; a 100 x 120 cut is not.
    const to = "rule k keep_out_zone(v; class: 100nm x 300nm, to: 100nm x 100nm, side: 50nm, forward: 20nm)";
    try expect(to, &.{ bar, .{ 100, 120, 200, 220 } }, area(3000));
    try expect(to, &.{ bar, .{ 100, 120, 200, 240 } }, none);
}

test "a square class keeps out alike both ways" {
    // Oracle: a square cut has no long axis, so a zone growing alike along
    // and across is the same either way round. By hand for a 100 square,
    // zone -30..130 both ways: a square 20 to its right or above it (10
    // inside: 1000); 30 off (touching: clean). In the END/SIDE form with
    // each zone alike (end 10, side 40): the union is the larger, 40.
    const d = "rule k keep_out_zone(v; class: 100nm x 100nm, to: none, side: 30nm, forward: 30nm)";
    try expect(d, &.{ .{ 0, 0, 100, 100 }, .{ 120, 0, 220, 100 } }, &[_]F{ F.area(1000), F.area(1000) });
    try expect(d, &.{ .{ 0, 0, 100, 100 }, .{ 130, 0, 230, 100 } }, none);
    const both = "rule k keep_out_zone(v; class: 100nm x 100nm, to: none, end_side: 10nm, end_forward: 10nm, side_side: 40nm, side_forward: 40nm)";
    try expect(both, &.{ .{ 0, 0, 100, 100 }, .{ 120, 0, 220, 100 } }, &[_]F{ F.area(2000), F.area(2000) });
}

test "a keep-out qualifier GPurify cannot read is refused by name" {
    // Oracle: the kind's contract (docs/src/reference/drc/cut.md, DRC-126):
    // SPIRALEXTENSION (but 0) and EXCEPTEXACTALIGNED have no public
    // definition, mask colours are not read, and a square class whose
    // zones grow unlike along and across has no axis to grow them on; each
    // refuses the row by the parameter's name, never loads as if absent.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const base = "rule k keep_out_zone(v; class: 100nm x 300nm, to: none, side: 50nm, forward: 20nm";
    for ([_][3][]const u8{
        .{ base, ", spiral: 10nm)", "spiral" },
        .{ base, ", except_exact_aligned: 10nm)", "except_exact_aligned" },
        .{ base, ", same_mask: true)", "same_mask" },
        .{ "rule k keep_out_zone(v; class: 100nm x 100nm, to: none, side: 50nm, forward: 20nm", ")", "class" },
    }) |cs| {
        const got = (try load(a, try std.mem.concat(a, u8, &.{ cs[0], cs[1] }))) orelse return error.TestExpectedRefusal;
        try testing.expectEqualStrings(cs[2], got[1]);
    }
    const masked = (try load(a, base ++ ", same_mask: true)")).?;
    try testing.expectEqual(error.NeedsMasks, masked[0]);
    const spiral = (try load(a, base ++ ", spiral: 10nm)")).?;
    try testing.expectEqual(error.UndefinedCondition, spiral[0]);
    try testing.expectEqual(null, try load(a, base ++ ", spiral: 0nm, same_mask: false)"));
    try testing.expectEqual(null, try load(a, base ++ ")"));
}
