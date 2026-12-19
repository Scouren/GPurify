//! `matching_mismatch` against Pelgrom's closed form on hand-built matched
//! groups (catalog ERC-H2): σ(ΔV_T)² = A_VT²/2 · (1/(WL)₁ + 1/(WL)₂) +
//! (S_VT·D)², σ(Δβ/β) = A_β·√((1/(WL)₁ + 1/(WL)₂)/2) (Pelgrom, Duinmaijer
//! and Welbers, IEEE JSSC 24(5), 1989, eq. 2), every unit W = 1 µm and
//! L = 0.2 µm; and the row a deck may not write.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const check = @import("check");
const fixture = @import("../fixture.zig");
const Fixture = fixture.Fixture;
const Finding = fixture.Finding;
const Expect = fixture.Expect;
const pc = @import("../ported_circuit.zig");
const millivolts = pc.millivolts;
const ratio = pc.ratio;
const board = @import("board.zig");
const Unit = board.Unit;
const a = board.a;
const b = board.b;
const gpa = testing.allocator;

// ---- private ----

/// Units in columns 0, 1, .. with these nets, the group over all of them.
fn group(arena: Allocator, nets: []const [3]usize) !fixture.Layout {
    const units = try arena.alloc(Unit, nets.len);
    for (units, nets, 0..) |*u, n, k| u.* = .{ .col = @intCast(k), .nets = n };
    return board.layout(arena, .{ .units = units, .group = board.rowGroup(@intCast(nets.len)) });
}

/// Pelgrom's σ(ΔV_T) in mV for gate areas `wl1`, `wl2` in µm², A_VT in
/// mV·µm, S_VT in mV/µm and the centroids `d` µm apart.
fn sigmaVt(avt: f64, wl1: f64, wl2: f64, svt: f64, d: f64) f64 {
    return @sqrt(avt * avt / 2.0 * (1.0 / wl1 + 1.0 / wl2) + svt * svt * d * d);
}

/// Hand-derived from the closed form. A B B A: each device two units,
/// WL = 0.4 µm², centroids together: σ = 5/√0.4 ≈ 7.906 mV, flagged 0.1 %
/// below and clean 0.1 % above. A B A B with S_VT 1 mV/µm: centroids 4 µm
/// apart, σ = √(62.5 + 16) ≈ 8.860, flagged against 8.5 mV, where A B B A
/// (D = 0) is clean. A B B B: WL 0.2 and 0.6, σ = √(25/2 · (5 + 5/3)) =
/// √(250/3). A `single` statement's A_VT counts √2 times: √125 against 10
/// mV, where `pair` is clean. A_β 1.5 %·µm: 0.015/√0.4 against 2 %, clean
/// against 3 %. Three one-unit devices: three pairs, each 5/√0.2. No
/// statement for the group's model, or none of the coefficient a limit
/// needs: skipped.
fn mismatch(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const c: [3]usize = .{ 1, 0, 2 };
    const abba = [_][3]usize{ a, b, b, a };
    const abab = [_][3]usize{ a, b, a, b };
    const Case = struct { name: []const u8, coeff: []const u8, limit: []const u8, nets: []const [3]usize, findings: []const Finding = &.{}, outcome: fixture.Want = .ran };
    const pair = comptime sigmaVt(5, 0.4, 0.4, 0, 0);
    const cases = [_]Case{
        .{ .name = "vt/below", .coeff = "pair avt 5mV.um", .limit = try std.fmt.allocPrint(arena, "max_sigma_vt: {d}mV", .{pair * 0.999}), .nets = &abba, .findings = &.{millivolts(pair)} },
        .{ .name = "vt/above", .coeff = "pair avt 5mV.um", .limit = try std.fmt.allocPrint(arena, "max_sigma_vt: {d}mV", .{pair * 1.001}), .nets = &abba },
        .{ .name = "gradient", .coeff = "pair avt 5mV.um svt 1000uV/um", .limit = "max_sigma_vt: 8.5mV", .nets = &abab, .findings = &.{millivolts(comptime sigmaVt(5, 0.4, 0.4, 1, 4))} },
        .{ .name = "gradient/centred", .coeff = "pair avt 5mV.um svt 1000uV/um", .limit = "max_sigma_vt: 8.5mV", .nets = &abba },
        .{ .name = "unequal", .coeff = "pair avt 5mV.um", .limit = "max_sigma_vt: 9mV", .nets = &.{ a, b, b, b }, .findings = &.{millivolts(@sqrt(250.0 / 3.0))} },
        .{ .name = "single", .coeff = "single avt 5mV.um", .limit = "max_sigma_vt: 10mV", .nets = &abba, .findings = &.{millivolts(@sqrt(125.0))} },
        .{ .name = "single/pair", .coeff = "pair avt 5mV.um", .limit = "max_sigma_vt: 10mV", .nets = &abba },
        .{ .name = "beta", .coeff = "pair abeta 1.5%.um", .limit = "max_sigma_beta: 2%", .nets = &abba, .findings = &.{ratio(0.015 / @sqrt(0.4))} },
        .{ .name = "beta/clean", .coeff = "pair abeta 1.5%.um", .limit = "max_sigma_beta: 3%", .nets = &abba },
        .{ .name = "three", .coeff = "pair avt 5mV.um", .limit = "max_sigma_vt: 10mV", .nets = &.{ a, b, c }, .findings = &.{ millivolts(5.0 / @sqrt(0.2)), millivolts(5.0 / @sqrt(0.2)), millivolts(5.0 / @sqrt(0.2)) } },
        .{ .name = "no-statement", .coeff = "", .limit = "max_sigma_vt: 10mV", .nets = &abba, .outcome = .skipped },
        .{ .name = "no-coefficient", .coeff = "pair avt 5mV.um", .limit = "max_sigma_beta: 2%", .nets = &abba, .outcome = .skipped },
    };
    for (cases) |cs| {
        const statement = if (cs.coeff.len == 0) "matching \"pfet\" pair avt 5mV.um\n" else try std.fmt.allocPrint(arena, "matching \"nfet\" {s}\n", .{cs.coeff});
        try pc.everyPlacement(arena, out, .{
            .name = try std.fmt.allocPrint(arena, "erc/matching_mismatch/{s}", .{cs.name}),
            .deck = try board.deck(arena, try std.fmt.allocPrint(arena, "{s}rule mm matching_mismatch(grp; {s})\n", .{ statement, cs.limit })),
            .layout = try group(arena, cs.nets),
            .expect = try arena.dupe(Expect, &.{.{ .id = "mm", .outcome = cs.outcome, .findings = cs.findings }}),
        });
    }
}

// Oracle: Pelgrom's closed form (JSSC 1989, eq. 2) on the drawn W, L and
// centroid distance, each case worked in its doc comment.
test "matching_mismatch flags the pairs Pelgrom's sigma puts over the limit" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var all: std.ArrayList(Fixture) = .empty;
    try mismatch(arena, &all);
    try fixture.checkAll(all.items);
}

// Oracle: the kind's contract (validate/root.zig): a row bounding neither
// sigma checks nothing, and a limit is positive.
test "a mismatch row bounding nothing, or bounding by zero, is a deck error" {
    const Bad = struct { row: []const u8, err: anyerror, param: []const u8 };
    const bad = [_]Bad{
        .{ .row = "rule mm matching_mismatch(grp)\n", .err = error.MissingParam, .param = "max_sigma_vt" },
        .{ .row = "rule mm matching_mismatch(grp; max_sigma_vt: 0mV)\n", .err = error.NonPositiveLimit, .param = "max_sigma_vt" },
        .{ .row = "rule mm matching_mismatch(grp; max_sigma_beta: 0%)\n", .err = error.NonPositiveLimit, .param = "max_sigma_beta" },
    };
    for (bad) |case| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var strings: geom.StrTable = .empty;
        defer strings.deinit(gpa);
        const text = try board.deck(arena.allocator(), case.row);
        var idiag: ingest.deck.Diag = .{};
        const d = try ingest.deck.parseDeck(arena.allocator(), gpa, text, @import("../common.zig").manufacturingGrid(), &strings, &idiag);
        var diag: check.drc.params.Diagnostic = .{};
        try testing.expectError(case.err, check.erc.fromDeck(gpa, &d, &strings, &diag));
        try testing.expectEqualStrings(case.param, diag.param);
    }
}
