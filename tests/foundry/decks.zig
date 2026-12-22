//! The foundry-ledger cross-checks, one test per shipped foundry deck: the
//! foundry's own KLayout deck and GPurify's shipped deck on the foundry's
//! test structures and standard cells, held to `tests/xcheck/<deck>.tsv`
//! (compare.zig). Ported from tests/foundry/main.rs (`foundry_deck_*`;
//! its `checkout`, `need` and `files` are pins.zig's, `files` as
//! `gdsUnder`). Built only with `-Dcomparison-tests=true`; it fails, never
//! skips, without `klayout` on PATH or without a checkout.
//!
//! The inputs are the repositories tests/foundry/pdks.tsv pins, checked
//! out sparse by `tests/foundry/fetch.sh <root>` as
//! `<root>/<name>-<commit>`, `<root>` the build's `-Dfoundry-root`
//! (default `$HOME/.cache/gpurify/foundry`), found by pins.zig. A checkout
//! at another commit fails like a missing one.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const klayout = @import("klayout.zig");
const Layout = klayout.Layout;
const Run = klayout.Run;
const compare = @import("compare.zig");
const Problems = @import("ledger.zig").Problems;
const cells = @import("cells.zig");
const wrong = @import("wrong.zig");
const record = @import("record.zig");
const pins = @import("pins.zig");
const checkout = pins.checkout;
const need = pins.need;
const gdsUnder = pins.gdsUnder;
const gpa = testing.allocator;
const io = testing.io;

/// gf180mcu unit structures of other stacks than the shipped deck's
/// (variant A's metaltop_30k and mim_a, F's antenna-2, C's metaltop and
/// mim_b, drawn on Metal5's 81/0), and tables whose rows are all
/// ours_missing or ERC: not run.
const gf180_other = [_][]const u8{
    "metaltop_30k",        "mim_a",  "antenna-2",     "metaltop", "mim_b",   "antenna-1",
    "ldnmos",              "ldpmos", "efuse",         "otp_mk",   "ymtp_mk", "sram_3p3",
    "sram_5p0",            "mcell",  "dummy_exclude", "drc_bjt",  "lvs_bjt", "density-MT30_7_pass",
    "density-MT30_7_fail",
};

/// IHP unit cells of tables the shipped deck has no rule for, and
/// metalslits and pad, whose rule texts run along a row instead of down the
/// PASS and FAIL columns: not run. The antenna cell runs antenna.drc alone;
/// its ERC rows are not compared, its DRC rows (Ant.g, Ant.h, Ant.i) are.
const ihp_other = [_][]const u8{ "copperpillar", "solderbump", "schottkydiode", "npnsubstratetie", "metalslits", "pad" };

// ---- private ----

/// Runs the cross-check and fails listing every problem.
fn held(a: Allocator, deck: []const u8, layouts: []const Layout) !void {
    var problems: Problems = .empty;
    try compare.crossCheck(gpa, a, deck, layouts, &problems);
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}

fn gfRun(a: Allocator, script: []const u8, tables: []const u8) ![]const Run {
    // The shipped deck's stack: 6 metals, 9 kA MetalTop, MIM option B.
    const switches = try a.dupe([2][]const u8, &.{ .{ "variant", "E" }, .{ "run_mode", "flat" }, .{ "decks", tables } });
    return a.dupe(Run, &.{.{ .script = script, .switches = switches }});
}

/// The cells of `gds`, one per file by its stem, each once, with the
/// netlist beside it whose extension is `ext`; null without one.
fn perFile(a: Allocator, gds: []const []const u8, ext: []const u8) ![]const cells.Cell {
    var out: std.ArrayList(cells.Cell) = .empty;
    for (gds) |path| {
        const name = std.fs.path.stem(path);
        const twice = for (out.items) |c| (if (std.mem.eql(u8, c.name, name)) break true) else false;
        if (twice) continue;
        const beside = try std.fmt.allocPrint(a, "{s}.{s}", .{ path[0 .. path.len - ".gds".len], ext });
        const text = std.Io.Dir.cwd().readFileAlloc(io, beside, a, .unlimited) catch |err| if (err == error.FileNotFound) null else return err;
        try out.append(a, .{ .name = name, .layout = path, .netlist = text });
    }
    return out.items;
}

/// `<library>`'s cells named by the `.SUBCKT` lines of `netlist`, each
/// with its own subcircuit's lines.
fn perSubckt(a: Allocator, library: []const u8, netlist: []const u8) ![]const cells.Cell {
    var out: std.ArrayList(cells.Cell) = .empty;
    var rest = netlist;
    while (std.mem.find(u8, rest, ".SUBCKT ")) |at| {
        rest = rest[at..];
        const end = (std.mem.find(u8, rest, "\n.ENDS") orelse return error.TestNoEnds) + "\n.ENDS\n".len;
        var words = std.mem.tokenizeAny(u8, rest, " \n");
        _ = words.next();
        try out.append(a, .{ .name = words.next().?, .layout = library, .netlist = rest[0..@min(end, rest.len)] });
        rest = rest[@min(end, rest.len)..];
    }
    return out.items;
}

fn isIn(list: []const []const u8, name: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}

/// The three PDKs' standard cells, each with its own netlist.
const Library = struct { sky130: []const cells.Cell, gf180mcu: []const cells.Cell, ihp_sg13g2: []const cells.Cell };

fn library(a: Allocator) !Library {
    const sky = try a.dupe(cells.Cell, try perFile(a, try gdsUnder(a, try need(a, try checkout(a, "sky130_fd_sc_hd"), "cells")), "spice"));
    // The one cell that places others: its netlist calls theirs.
    for (sky) |*cell| if (std.mem.eql(u8, cell.name, "sky130_fd_sc_hd__macro_sparecell")) {
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(a, cell.netlist.?);
        for (sky) |c| if (isIn(&.{ "sky130_fd_sc_hd__conb_1", "sky130_fd_sc_hd__inv_2", "sky130_fd_sc_hd__nor2_2", "sky130_fd_sc_hd__nand2_2" }, c.name)) try text.appendSlice(a, c.netlist.?);
        cell.netlist = text.items;
    };
    const pdk = try checkout(a, "ihp_open_pdk");
    const cdl = try std.Io.Dir.cwd().readFileAlloc(io, try need(a, pdk, "ihp-sg13g2/libs.ref/sg13g2_stdcell/cdl/sg13g2_stdcell.cdl"), a, .unlimited);
    return .{
        .sky130 = sky,
        .gf180mcu = try perFile(a, try gdsUnder(a, try need(a, try checkout(a, "gf180mcu_fd_sc_mcu7t5v0"), "cells")), "cdl"),
        .ihp_sg13g2 = try perSubckt(a, try need(a, pdk, "ihp-sg13g2/libs.ref/sg13g2_stdcell/gds/sg13g2_stdcell.gds"), cdl),
    };
}

test "foundry ledger: gf180mcu against gf180mcu_fd_pv's KLayout deck" {
    // Oracle: GF's fd_pv unit structures (pass boxes on 2/222 clean, fail
    // boxes on 3/222 flagged) and the mcu7t5v0 cells (clean), to which
    // GPurify and fd_pv's gf180mcu.drc run by KLayout are both held, row by
    // row of tests/xcheck/gf180mcu.tsv.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const pv = try checkout(a, "gf180mcu_fd_pv");
    const script = try need(a, pv, "klayout/drc/gf180mcu.drc");
    var layouts: std.ArrayList(Layout) = .empty;
    for (try gdsUnder(a, try need(a, pv, "klayout/drc/testing/unit"))) |gds| {
        const stem = std.fs.path.stem(gds);
        if (isIn(&gf180_other, stem)) continue;
        const table = stem[0 .. std.mem.indexOfScalar(u8, stem, '-') orelse stem.len];
        var layout: Layout = .{ .name = stem, .gds = gds, .style = .gf, .runs = try gfRun(a, script, table) };
        if (std.mem.startsWith(u8, stem, "density-")) {
            const rest = stem["density-".len..];
            const cut = std.mem.lastIndexOfScalar(u8, rest, '_').?;
            layout.style = if (std.mem.eql(u8, rest[cut + 1 ..], "pass")) .pass else .fail;
            layout.label = try std.mem.replaceOwned(u8, a, rest[0..cut], "_", ".");
        }
        try layouts.append(a, layout);
    }
    const sc = try checkout(a, "gf180mcu_fd_sc_mcu7t5v0");
    // A sheet of cells is no die: density is compared on its own units.
    try layouts.append(a, .{ .name = "gf180mcu_fd_sc_mcu7t5v0", .gds = "", .style = .cells, .cells = try gdsUnder(a, try need(a, sc, "cells")), .runs = try gfRun(a, script, "all,-density") });
    try held(a, "gf180mcu", layouts.items);
}

test "foundry ledger: ihp_sg13g2 against IHP-Open-PDK's KLayout decks" {
    // Oracle: IHP's unit cells (each rule's PASS half clean, FAIL half
    // flagged) and the sg13g2_stdcell cells (clean), to which GPurify and
    // IHP's ihp-sg13g2.drc and sg13g2_maximal.drc run by KLayout are both
    // held, row by row of tests/xcheck/ihp_sg13g2.tsv.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const pdk = try checkout(a, "ihp_open_pdk");
    const drc = try need(a, pdk, "ihp-sg13g2/libs.tech/klayout/tech/drc");
    const json = try need(a, pdk, "ihp-sg13g2/libs.tech/klayout/python/sg13g2_pycell_lib/sg13g2_tech_mod.json");
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const log = try std.fmt.allocPrint(a, "{s}/drc.log", .{try tmp.dir.realPathFileAlloc(io, ".", a)});
    const common = [_][2][]const u8{ .{ "run_mode", "flat" }, .{ "drc_json", json }, .{ "log", log } };
    const main_deck = try need(a, drc, "ihp-sg13g2.drc");
    const maximal: Run = .{ .script = try need(a, drc, "rule_decks/sg13g2_maximal.drc"), .switches = &common };
    const antenna: Run = .{ .script = try need(a, drc, "rule_decks/antenna.drc"), .switches = &common };
    var layouts: std.ArrayList(Layout) = .empty;
    for (try gdsUnder(a, try need(a, drc, "testing/testcases/unit"))) |gds| {
        const stem = std.fs.path.stem(gds);
        // IHP's density cells stack one top cell per rule at the origin, a
        // run per cell; their rows are not compared.
        if (isIn(&ihp_other, stem) or std.mem.startsWith(u8, stem, "density_")) continue;
        const table = if (isIn(&.{ "metal2", "metal3", "metal4", "metal5" }, stem)) "metaln" else if (isIn(&.{ "via2", "via3", "via4" }, stem)) "vian" else stem;
        // Table mode, as IHP's run_drc.py runs one table; then the residual
        // rules of sg13g2_maximal.drc, which hold the rest of the manual.
        const switches = try std.mem.concat(a, [2][]const u8, &.{ &common, &.{
            .{ "tables", table },                                                      .{ "no_feol", "true" },
            .{ "no_beol", "true" },                                                    .{ "no_forbidden", "true" },
            .{ "no_pin", "true" },                                                     .{ "no_offgrid", if (std.mem.eql(u8, table, "offgrid")) "false" else "true" },
            .{ "no_angle", if (std.mem.eql(u8, table, "angle")) "false" else "true" },
        } });
        const runs = if (std.mem.eql(u8, stem, "antenna")) try a.dupe(Run, &.{antenna}) else try a.dupe(Run, &.{ .{ .script = main_deck, .switches = switches }, maximal });
        try layouts.append(a, .{ .name = stem, .gds = gds, .style = .ihp, .runs = runs });
    }
    const main_table = try std.mem.concat(a, [2][]const u8, &.{ &common, &.{.{ "tables", "main" }} });
    const sheet_runs = try a.dupe(Run, &.{ .{ .script = main_deck, .switches = main_table }, maximal, antenna });
    const lib = try need(a, pdk, "ihp-sg13g2/libs.ref/sg13g2_stdcell/gds/sg13g2_stdcell.gds");
    try layouts.append(a, .{ .name = "sg13g2_stdcell", .gds = "", .style = .cells, .cells = try a.dupe([]const u8, &.{lib}), .runs = sheet_runs });
    try held(a, "ihp_sg13g2", layouts.items);
}

test "foundry ledger: sky130 against sky130_klayout_pdk's sky130A_mr.drc" {
    // Oracle: a differential against the foundry's sky130A_mr.drc run by
    // KLayout on open_pdks' test_violators.gds (held to the foundry deck's
    // findings), and the sky130_fd_sc_hd cells (clean), row by row of
    // tests/xcheck/sky130.tsv.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const kl = try checkout(a, "sky130_klayout_pdk");
    // One thread: the deck runs deep with `threads(4)` unless `$thr` says
    // otherwise, and KLayout 0.30.8 once hung and once aborted so.
    const run: Run = .{ .script = try need(a, kl, "tech/sky130/drc/sky130A_mr.drc"), .switches = &.{
        .{ "feol", "true" }, .{ "beol", "true" }, .{ "offgrid", "true" }, .{ "thr", "1" },
    } };
    const runs = try a.dupe(Run, &.{run});
    const violators = try need(a, try checkout(a, "open_pdks"), "sky130/klayout/test_violators.gds");
    const hd = try gdsUnder(a, try need(a, try checkout(a, "sky130_fd_sc_hd"), "cells"));
    try held(a, "sky130", &.{
        .{ .name = "test_violators", .gds = violators, .style = .whole, .runs = runs },
        .{ .name = "sky130_fd_sc_hd", .gds = "", .style = .cells, .cells = hd, .runs = runs },
    });
}

test "every PDK standard cell runs with the decks as shipped, and what is not clean is on record" {
    // Oracle: as the pinned sample's (root.zig), on every cell: the
    // libraries are signed off, so each line of tests/xcheck/cells.tsv is a
    // rule a cell cannot meet alone, or a gap its header names. The foundry
    // decks' own verdicts on the same cells are the ledgers' `cells` layout.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var lines: std.ArrayList([]const u8) = .empty;
    const lib = try library(a);
    inline for (.{ "sky130", "gf180mcu", "ihp_sg13g2" }) |pdk| try cells.linesInto(gpa, a, pdk, @field(lib, pdk), &lines);
    std.debug.print("cells run as shipped: sky130 {d}, gf180mcu {d}, ihp_sg13g2 {d}\n", .{ lib.sky130.len, lib.gf180mcu.len, lib.ihp_sg13g2.len });
    var problems: Problems = .empty;
    try record.heldInto(a, "tests/xcheck/cells.tsv", "finding", lines.items, &problems);
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}

test "20 standard cells of each PDK stop matching when one transistor of their netlist is changed" {
    // Oracle: construct-from-answer: the layout matches the PDK's own
    // netlist, so it cannot match one with a transistor half as wide again,
    // its drain and gate traded, gone, or of another model (wrong.zig).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const lib = try library(a);
    var missed: std.ArrayList([]const u8) = .empty;
    var clean: [3]usize = undefined;
    inline for (.{ "sky130", "gf180mcu", "ihp_sg13g2" }, &clean) |pdk, *n| n.* = try wrong.missedInto(gpa, a, pdk, @field(lib, pdk), 20, &missed);
    for (missed.items) |line| std.debug.print("{s}\n", .{line});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), missed.items);
    // Known failure: gf180mcu's deck calls the cells' 5 V transistors 6 V
    // ones and has no well nets, so none of its cells with a transistor
    // matches yet (tests/xcheck/cells.tsv); 20 once it does.
    try testing.expectEqual([3]usize{ 20, 0, 20 }, clean);
}
