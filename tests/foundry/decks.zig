//! The foundry-ledger cross-checks, one test per shipped foundry deck: the
//! foundry's own KLayout deck and GPurify's shipped deck on the foundry's
//! test structures and standard cells, held to `tests/xcheck/<deck>.tsv`
//! (compare.zig). Ported from tests/foundry/main.rs (`foundry_deck_*`,
//! `checkout`, `need`, `files`). Built only with `-Dcomparison-tests=true`;
//! it fails, never skips, without `klayout` on PATH or without a checkout.
//!
//! The inputs are the repositories tests/foundry/pdks.tsv pins, checked
//! out sparse by `tests/foundry/fetch.sh <root>` as
//! `<root>/<name>-<commit>`, `<root>` the build's `-Dfoundry-root`
//! (default `$HOME/.cache/gpurify/foundry`). A checkout at another commit
//! fails like a missing one.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const klayout = @import("klayout.zig");
const Layout = klayout.Layout;
const Run = klayout.Run;
const compare = @import("compare.zig");
const Problems = @import("ledger.zig").Problems;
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

/// IHP unit cells of tables the shipped deck has no rule for, or ERC
/// (antenna), and metalslits and pad, whose rule texts run along a row
/// instead of down the PASS and FAIL columns: not run.
const ihp_other = [_][]const u8{ "antenna", "copperpillar", "solderbump", "schottkydiode", "npnsubstratetie", "metalslits", "pad" };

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

/// The checkout of pinned repository `name`: `<foundry_root>/<name>-<commit>`
/// at that commit, or an error naming the path and the command to fetch it.
fn checkout(a: Allocator, name: []const u8) ![]const u8 {
    const pins = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/tests/foundry/pdks.tsv", .{paths.root}), a, .unlimited);
    var lines = std.mem.tokenizeScalar(u8, pins, '\n');
    const row = while (lines.next()) |line| {
        if (line[0] == '#') continue;
        var f = std.mem.splitScalar(u8, line, '\t');
        if (std.mem.eql(u8, f.next().?, name)) break f;
    } else {
        std.debug.print("tests/foundry/pdks.tsv pins no {s}\n", .{name});
        return error.TestUnpinned;
    };
    var f = row;
    const url = f.next().?;
    const commit = f.next().?;
    assert(commit.len == 40);
    const dir = try std.fmt.allocPrint(a, "{s}/{s}-{s}", .{ paths.foundry_root, name, commit });
    const head = std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/.git/HEAD", .{dir}), a, .limited(256)) catch "";
    if (!std.mem.eql(u8, std.mem.trim(u8, head, " \n"), commit)) {
        std.debug.print("{s} is missing or not at {s}: fetch it with `tests/foundry/fetch.sh {s} {s}` (a sparse clone of {s}), or point -Dfoundry-root at a root holding it\n", .{ dir, commit, paths.foundry_root, name, url });
        return error.TestMissingCheckout;
    }
    return dir;
}

/// `<dir>/<rel>`, which must exist.
fn need(a: Allocator, dir: []const u8, rel: []const u8) ![]const u8 {
    const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ dir, rel });
    std.Io.Dir.cwd().access(io, path, .{}) catch {
        std.debug.print("the foundry checkout lacks {s}\n", .{path});
        return error.TestMissingFile;
    };
    return path;
}

/// Every `.gds` under `dir`, absolute, sorted; none is an error.
fn files(a: Allocator, dir: []const u8) ![]const []const u8 {
    var root = try std.Io.Dir.cwd().openDir(io, dir, .{ .iterate = true });
    defer root.close(io);
    var walker = try root.walk(a);
    defer walker.deinit();
    var out: std.ArrayList([]const u8) = .empty;
    while (try walker.next(io)) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.basename, ".gds")) continue;
        try out.append(a, try std.fmt.allocPrint(a, "{s}/{s}", .{ dir, e.path }));
    }
    std.mem.sort([]const u8, out.items, {}, lessText);
    if (out.items.len == 0) {
        std.debug.print("no .gds file under {s}\n", .{dir});
        return error.TestNoLayouts;
    }
    return out.items;
}

fn isIn(list: []const []const u8, name: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}

fn lessText(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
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
    for (try files(a, try need(a, pv, "klayout/drc/testing/unit"))) |gds| {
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
    try layouts.append(a, .{ .name = "gf180mcu_fd_sc_mcu7t5v0", .gds = "", .style = .cells, .cells = try files(a, try need(a, sc, "cells")), .runs = try gfRun(a, script, "all,-density") });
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
    var layouts: std.ArrayList(Layout) = .empty;
    for (try files(a, try need(a, drc, "testing/testcases/unit"))) |gds| {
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
        const runs = try a.dupe(Run, &.{ .{ .script = main_deck, .switches = switches }, maximal });
        try layouts.append(a, .{ .name = stem, .gds = gds, .style = .ihp, .runs = runs });
    }
    const main_table = try std.mem.concat(a, [2][]const u8, &.{ &common, &.{.{ "tables", "main" }} });
    const antenna: Run = .{ .script = try need(a, drc, "rule_decks/antenna.drc"), .switches = &common };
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
    const hd = try files(a, try need(a, try checkout(a, "sky130_fd_sc_hd"), "cells"));
    try held(a, "sky130", &.{
        .{ .name = "test_violators", .gds = violators, .style = .whole, .runs = runs },
        .{ .name = "sky130_fd_sc_hd", .gds = "", .style = .cells, .cells = hd, .runs = runs },
    });
}
