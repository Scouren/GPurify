//! The cut-layer cases of the TritonRoute comparison (tritonroute.zig):
//! LEF58_SPACINGTABLE cut-class cells (DRC-063), LEF `SPACINGTABLE
//! ORTHOGONAL` and the LEF58_KEEPOUTZONE `EXTENSION` form (DRC-126), each a
//! LEF statement on `V1` or `V2`, the deck rows that state it, and cuts
//! (each a via with metal pads its own size) and metal rectangles. A case
//! is flagged on TritonRoute's side when it reports a violation on a cut
//! layer; on GPurify's when any deck row finds one. tritonroute.zig holds
//! the verdicts to the one ledger.
//!
//! Contents:
//! - `pub const CutCase`, `pub const cases`
//! - `pub fn ours(a: Allocator, case: CutCase) !bool`
//! - `pub fn theirs(a: Allocator, case: CutCase) !bool`

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const testgen = @import("testgen");
const common = @import("common.zig");
const io = testing.io;

/// One comparison: the LEF statements in `V1` and `V2` after their class
/// definitions, the deck rows, cuts `[net, layer (1 or 2), xlo, ylo, xhi,
/// yhi]` and metal rectangles `[net, layer (1 to 3), ...]`, in nanometres,
/// every cut side even.
pub const CutCase = struct { name: []const u8, v1: []const u8 = "", v2: []const u8 = "", deck: []const u8, cuts: []const [6]i64, metal: []const [6]i64 = &.{} };

/// Every cut case.
pub const cases = [_]CutCase{
    // Side by side 120 apart (run 100), then offset 70 (run 30).
    .{ .name = "cut_class.prl_second", .v1 = prl, .deck = prl_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(1, 1, 220, 0) } },
    .{ .name = "cut_class.prl_first", .v1 = prl, .deck = prl_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(1, 1, 220, 70) } },
    // Centres 199 apart, then 200.
    .{ .name = "cut_class.c2c_199", .v1 = c2c, .deck = c2c_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(1, 1, 199, 0) } },
    .{ .name = "cut_class.c2c_200", .v1 = c2c, .deck = c2c_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(1, 1, 200, 0) } },
    // Side by side, centres 199; apart (50, 50), edges 70.
    .{ .name = "cut_class.c2e_side", .v1 = c2e, .deck = c2e_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(1, 1, 199, 0) } },
    .{ .name = "cut_class.c2e_diagonal", .v1 = c2e, .deck = c2e_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(1, 1, 150, 150) } },
    // The first value above the second: side by side 50 apart, centres 150.
    .{ .name = "cut_class.c2e_falling", .v1 = c2e_falling, .deck = c2e_falling_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(1, 1, 150, 0) } },
    // One net on one m1 strip 150 and 90 apart; two nets 150 apart.
    .{ .name = "cut_class.same_net_150", .v1 = same_net, .deck = same_net_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(0, 1, 250, 0) }, .metal = &.{.{ 0, 1, -50, -50, 400, 150 }} },
    .{ .name = "cut_class.same_net_90", .v1 = same_net, .deck = same_net_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(0, 1, 190, 0) }, .metal = &.{.{ 0, 1, -50, -50, 340, 150 }} },
    .{ .name = "cut_class.two_nets_150", .v1 = same_net, .deck = same_net_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(1, 1, 250, 0) } },
    // One m1 strip; two m1 pads joined by m2 only.
    .{ .name = "cut_class.same_metal_150", .v1 = same_metal, .deck = same_metal_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(0, 1, 250, 0) }, .metal = &.{.{ 0, 1, -50, -50, 400, 150 }} },
    .{ .name = "cut_class.same_metal_above", .v1 = same_metal, .deck = same_metal_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(0, 1, 250, 0) }, .metal = &.{.{ 0, 2, -50, -50, 400, 150 }} },
    // V2 against V1: two nets 120 apart; one net (joined on m2) 120
    // apart; exactly stacked; half over each other on two nets.
    .{ .name = "cut_class.layer_two_nets", .v2 = layer_lef, .deck = layer_deck, .cuts = &.{ cut(0, 2, 0, 0), cut(1, 1, 220, 0) } },
    .{ .name = "cut_class.layer_one_net", .v2 = layer_lef, .deck = layer_deck, .cuts = &.{ cut(0, 2, 0, 0), cut(0, 1, 220, 0) }, .metal = &.{.{ 0, 2, 0, 0, 320, 100 }} },
    .{ .name = "cut_class.layer_stacked", .v2 = layer_lef, .deck = layer_deck, .cuts = &.{ cut(0, 2, 0, 0), cut(0, 1, 0, 0) } },
    .{ .name = "cut_class.layer_half_over", .v2 = layer_lef, .deck = layer_deck, .cuts = &.{ cut(0, 2, 0, 0), cut(1, 1, 50, 0) } },
    // 90 apart: aligned in a row, in a column, off line.
    .{ .name = "cut_class.exact_row", .v1 = exact, .deck = exact_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(1, 1, 190, 0) } },
    .{ .name = "cut_class.exact_column", .v1 = exact, .deck = exact_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(1, 1, 0, 190) } },
    .{ .name = "cut_class.exact_off_line", .v1 = exact, .deck = exact_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(1, 1, 190, 10) } },
    // An exact space past the table's widest cell: aligned 120 apart.
    .{ .name = "cut_class.exact_wide", .v1 = exact_wide, .deck = exact_wide_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(1, 1, 220, 0) } },
    // Two cuts 100 apart and a third above their run 100 and 120 off.
    .{ .name = "orthogonal.third_100", .v1 = ortho, .deck = ortho_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(1, 1, 200, 0), .{ 2, 1, 110, 200, 190, 300 } } },
    .{ .name = "orthogonal.third_120", .v1 = ortho, .deck = ortho_deck, .cuts = &.{ cut(0, 1, 0, 0), cut(1, 1, 200, 0), .{ 2, 1, 110, 220, 190, 320 } } },
    // A VB bar and a square 20 above it, inside the EXTENSION zone.
    .{ .name = "keep_out.extension", .v1 = keep_out, .deck = keep_out_deck, .cuts = &.{ .{ 0, 1, 0, 0, 200, 100 }, cut(1, 1, 50, 120) } },
    // ENDEXTENSION and SIDEEXTENSION 30 each way round a VB bar, a square
    // 20 past its end; round a VA square, a square 20 beside it.
    .{ .name = "keep_out.bar", .v1 = koz("VB"), .deck = kozDeck("200nm"), .cuts = &.{ .{ 0, 1, 0, 0, 200, 100 }, cut(1, 1, 220, 0) } },
    .{ .name = "keep_out.square", .v1 = koz("VA"), .deck = kozDeck("100nm"), .cuts = &.{ cut(0, 1, 0, 0), cut(1, 1, 120, 0) } },
};

/// The classes on both cut layers: VA a 100 nm square, VB 100 x 200.
const classes = "  PROPERTY LEF58_CUTCLASS \"CUTCLASS VA WIDTH 0.1 ; CUTCLASS VB WIDTH 0.1 LENGTH 0.2 ;\" ;\n";

const prl = table("SPACINGTABLE PRL 0.03 CUTCLASS VA VA 0.1 0.15 ;");
const prl_deck = "rule r cut_class_space(v1; " ++ va("100nm") ++ ", " ++ second("150nm") ++ ", prl: 30nm)\n";
const c2c = table("SPACINGTABLE CENTERTOCENTER VA TO VA CUTCLASS VA VA 0.2 0.2 ;");
const c2c_deck = "rule r cut_class_space(v1; " ++ va("200nm") ++ ", center_to_center: [0, 0])\n";
const c2e = table("SPACINGTABLE CENTERANDEDGE VA TO VA CUTCLASS VA VA 0.1 0.2 ;");
const c2e_deck = "rule r cut_class_space(v1; " ++ va("100nm") ++ ", " ++ second("200nm") ++ ", center_and_edge: [0, 0])\n";
const c2e_falling = table("SPACINGTABLE CENTERANDEDGE VA TO VA CUTCLASS VA VA 0.2 0.1 ;");
const c2e_falling_deck = "rule r cut_class_space(v1; " ++ va("200nm") ++ ", " ++ second("100nm") ++ ", center_and_edge: [0, 0])\n";
/// SAMENET at 100 over a plain table at 200, which exempts same-net pairs.
const same_net = table("SPACINGTABLE SAMENET CUTCLASS VA VA 0.1 0.1 ; SPACINGTABLE CUTCLASS VA VA 0.2 0.2 ;");
const same_net_deck = "connect conductors [m1, m2, m3]\nconnect touch_within_layer\nconnect via v1 [m1, m2]\nconnect via v2 [m2, m3]\nrule r cut_class_space(v1; " ++ va("100nm") ++ ", nets: same, net_metal: m1)\nrule r.x cut_class_space(v1; " ++ va("200nm") ++ ", nets: different, net_metal: m1)\n";
/// SAMEMETAL at 100 over a plain table at 200; the metal below, m1.
const same_metal = table("SPACINGTABLE SAMEMETAL CUTCLASS VA VA 0.1 0.1 ; SPACINGTABLE CUTCLASS VA VA 0.2 0.2 ;");
const same_metal_deck = "rule r cut_class_space(v1; " ++ va("100nm") ++ ", same_metal: m1)\nrule r.x cut_class_space(v1; " ++ va("200nm") ++ ", except_same_metal: m1)\n";
const layer_lef = table("SPACINGTABLE LAYER V1 CUTCLASS VA VA 0.15 0.15 ;");
const layer_deck = "rule r cut_class_space(v2, v1; " ++ va("150nm") ++ ")\n";
const exact = table("SPACINGTABLE EXACTALIGNEDSPACING HORIZONTAL VA 0.08 CUTCLASS VA VA 0.1 0.1 ;");
const exact_deck = "rule r cut_class_space(v1; " ++ va("100nm") ++ ", exact_aligned: [80nm], exact_axis: horizontal)\n";
const exact_wide = table("SPACINGTABLE EXACTALIGNEDSPACING VA 0.15 CUTCLASS VA VA 0.1 0.1 ;");
const exact_wide_deck = "rule r cut_class_space(v1; " ++ va("100nm") ++ ", exact_aligned: [150nm])\n";
const ortho = "  SPACINGTABLE ORTHOGONAL\n    WITHIN 0.15 SPACING 0.12 ;\n";
const ortho_deck = "rule r orthogonal_space(v1; within: [150nm], space: [120nm])\n";
const keep_out = "  PROPERTY LEF58_KEEPOUTZONE \"KEEPOUTZONE CUTCLASS VB EXTENSION 0.05 0.02 SPIRALEXTENSION 0 ;\" ;\n";
const keep_out_deck = "rule r keep_out_zone(v1; class: 100nm x 200nm, to: none, side: 50nm, forward: 20nm)\n";

/// Whether any of the case's deck rows flags it.
pub fn ours(a: Allocator, case: CutCase) !bool {
    var l: common.Layout = .{};
    defer l.deinit();
    const names = [_][]const u8{ "m1", "v1", "m2", "v2", "m3" };
    for (case.cuts) |c| {
        const at = 2 * @as(usize, @intCast(c[1])) - 1;
        for ([_]usize{ at - 1, at, at + 1 }) |k| try l.rect(names[k], c[2], c[3], c[4], c[5]);
    }
    for (case.metal) |m| try l.rect(names[2 * @as(usize, @intCast(m[1])) - 2], m[2], m[3], m[4], m[5]);
    var r = try common.run(try common.newDeck(a, &names, case.deck), &l);
    defer r.deinit();
    var flagged = false;
    for (r.rows) |row| {
        if (row.outcome != .ran) {
            std.debug.print("{s}: {s} did not run: {any}\n", .{ case.name, row.id, row.outcome });
            return error.TestUnexpectedResult;
        }
        flagged = flagged or row.findings.len > 0;
    }
    return flagged;
}

/// Whether TritonRoute reports a violation on a cut layer.
pub fn theirs(a: Allocator, case: CutCase) !bool {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lef: std.Io.Writer.Allocating = .init(a);
    const lw = &lef.writer;
    try lw.writeAll("VERSION 5.8 ;\nBUSBITCHARS \"[]\" ;\nDIVIDERCHAR \"/\" ;\nUNITS\n  DATABASE MICRONS 1000 ;\nEND UNITS\nMANUFACTURINGGRID 0.001 ;\n");
    for (1..4) |m| {
        try lw.print("LAYER M{d}\n  TYPE ROUTING ;\n  DIRECTION {s} ;\n  PITCH 0.2 ;\n  WIDTH 0.01 ;\n  SPACING 0.001 ;\nEND M{d}\n", .{ m, if (m == 2) "HORIZONTAL" else "VERTICAL", m });
        if (m < 3) try lw.print("LAYER V{d}\n  TYPE CUT ;\n  WIDTH 0.1 ;\n{s}{s}END V{d}\n", .{ m, classes, if (m == 1) case.v1 else case.v2, m });
    }
    // A via on each cut layer, so the router reads both.
    var seen: std.StringArrayHashMapUnmanaged(void) = .empty;
    for (try std.mem.concat(a, [6]i64, &.{ &.{ cut(0, 1, 0, 0), cut(0, 2, 0, 0) }, case.cuts })) |c| {
        const name = try viaName(a, c[1], c[4] - c[2], c[5] - c[3]);
        if ((try seen.getOrPut(a, name)).found_existing) continue;
        try lw.print("VIA {s} DEFAULT\n", .{name});
        for ([_][]const u8{ "M", "V", "M" }, [_]i64{ c[1], c[1], c[1] + 1 }) |kind, n| {
            try lw.print("  LAYER {s}{d} ;\n    RECT ", .{ kind, n });
            for ([_]i64{ -(c[4] - c[2]), -(c[5] - c[3]), c[4] - c[2], c[5] - c[3] }) |v| {
                try um(lw, @divExact(v, 2));
                try lw.writeByte(' ');
            }
            try lw.writeAll(";\n");
        }
        try lw.print("END {s}\n", .{name});
    }
    try lw.writeAll("END LIBRARY\n");
    var def: std.Io.Writer.Allocating = .init(a);
    const w = &def.writer;
    var nets: i64 = 0;
    for (case.cuts) |c| nets = @max(nets, c[0] + 1);
    for (case.metal) |m| nets = @max(nets, m[0] + 1);
    try w.print("VERSION 5.8 ;\nDIVIDERCHAR \"/\" ;\nBUSBITCHARS \"[]\" ;\nDESIGN top ;\nUNITS DISTANCE MICRONS 1000 ;\n" ++
        "DIEAREA ( -20000 -20000 ) ( 20000 20000 ) ;\nGCELLGRID X -20000 DO 41 STEP 1000 ;\nGCELLGRID Y -20000 DO 41 STEP 1000 ;\nNETS {d} ;\n", .{nets});
    for (0..@intCast(nets)) |n| {
        try w.print("- n{d}\n", .{n});
        var first = true;
        for (case.cuts) |c| if (c[0] == n) {
            try w.print("  {s} M{d} ( {d} {d} ) {s}\n", .{ if (first) "+ ROUTED" else "  NEW", c[1], @divExact(c[2] + c[4], 2), @divExact(c[3] + c[5], 2), try viaName(a, c[1], c[4] - c[2], c[5] - c[3]) });
            first = false;
        };
        for (case.metal) |m| if (m[0] == n) {
            try w.print("  {s} M{d} ( {d} {d} ) RECT ( 0 0 {d} {d} )\n", .{ if (first) "+ ROUTED" else "  NEW", m[1], m[2], m[3], m[4] - m[2], m[5] - m[3] });
            first = false;
        };
        try w.writeAll("  ;\n");
    }
    try w.writeAll("END NETS\nEND DESIGN\n");
    try tmp.dir.writeFile(io, .{ .sub_path = "t.lef", .data = lef.written() });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.def", .data = def.written() });
    try tmp.dir.writeFile(io, .{ .sub_path = "run.tcl", .data = "read_lef t.lef\nread_def t.def\ndrt::check_drc -output_file drc.rpt\nexit\n" });
    var diag: testgen.oracle.Diagnostic = .{};
    const stdout = try testgen.oracle.run(a, io, tmp.dir, &.{ "openroad", "-no_splash", "-exit", "run.tcl" }, 300, &diag);
    if (std.mem.indexOf(u8, stdout, "ERROR") != null or std.mem.indexOf(u8, stdout, "parse mismatch") != null) {
        std.debug.print("{s}: openroad did not read the case:\n{s}\n", .{ case.name, stdout });
        return error.TestUnexpectedResult;
    }
    const rpt = try tmp.dir.readFileAlloc(io, "drc.rpt", a, .unlimited);
    return std.mem.indexOf(u8, rpt, "on Layer V1") != null or std.mem.indexOf(u8, rpt, "on Layer V2") != null;
}

// ---- private ----

/// LEF58_KEEPOUTZONE round `class`, 30 nm every way.
fn koz(comptime class: []const u8) []const u8 {
    return "  PROPERTY LEF58_KEEPOUTZONE \"KEEPOUTZONE CUTCLASS " ++ class ++ " ENDEXTENSION 0.03 0.03 SIDEEXTENSION 0.03 0.03 SPIRALEXTENSION 0 ;\" ;\n";
}

/// The deck row of `koz`, the class 100 nm by `long`.
fn kozDeck(comptime long: []const u8) []const u8 {
    return "rule r keep_out_zone(v1; class: 100nm x " ++ long ++ ", to: none, end_side: 30nm, end_forward: 30nm, side_side: 30nm, side_forward: 30nm)\n";
}

/// The deck rows' one class, VA, all four cells `s`.
fn va(comptime s: []const u8) []const u8 {
    return "short: [100nm], long: [100nm], space: [[" ++ s ++ ", " ++ s ++ "], [" ++ s ++ ", " ++ s ++ "]]";
}

fn second(comptime s: []const u8) []const u8 {
    return "prl_space: [[" ++ s ++ ", " ++ s ++ "], [" ++ s ++ ", " ++ s ++ "]]";
}

fn table(comptime body: []const u8) []const u8 {
    return "  PROPERTY LEF58_SPACINGTABLE \"" ++ body ++ "\" ;\n";
}

/// A VA cut on `layer` of `net` at `(x, y)`.
fn cut(net: i64, layer: i64, x: i64, y: i64) [6]i64 {
    return .{ net, layer, x, y, x + 100, y + 100 };
}

/// `nm` in microns, three places.
fn um(w: *std.Io.Writer, nm: i64) !void {
    try w.print("{s}{d}.{d:0>3}", .{ if (nm < 0) "-" else "", @abs(nm) / 1000, @abs(nm) % 1000 });
}

/// The via placing a cut of `w x h` on `layer`.
fn viaName(a: Allocator, layer: i64, w: i64, h: i64) ![]const u8 {
    return std.fmt.allocPrint(a, "C{d}_{d}x{d}", .{ layer, w, h });
}
