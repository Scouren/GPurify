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
const paths = @import("paths");
const klayout = @import("klayout.zig");
const Layout = klayout.Layout;
const Run = klayout.Run;
const compare = @import("compare.zig");
const Problems = @import("ledger.zig").Problems;
const cells = @import("cells.zig");
const library = @import("library.zig");
const Library = library.Library;
const wrong = @import("wrong.zig");
const record = @import("record.zig");
const sky130_rules = @import("sky130_rules.zig");
const pins = @import("pins.zig");
const gf180_dies = @import("../gpurify/gf180_dies.zig");
const gf180_rules = @import("../gpurify/gf180_rules.zig");
const checkout = pins.checkout;
const need = pins.need;
const gdsUnder = pins.gdsUnder;
const gpa = testing.allocator;
const io = testing.io;

/// gf180mcu unit structures of other stacks than the shipped deck's
/// (variant A's metaltop_30k and mim_a, F's antenna-2, C's metaltop and
/// mim_b, drawn on Metal5's 81/0), and tables whose rows are all ERC: not
/// run.
const gf180_other = [_][]const u8{
    "metaltop_30k", "mim_a", "antenna-2", "metaltop", "mim_b", "antenna-1", "density-MT30_7_pass", "density-MT30_7_fail",
};

/// IHP unit cells `xcheck.rb` cannot split into structures: device texts
/// stand among the rule texts (npnsubstratetie), structures reach past the
/// middle between two texts (copperpillar), or the texts run along a row
/// instead of down the PASS and FAIL columns (metalslits, pad). Not run:
/// ihp_shapes.rb draws their rules' structures. The antenna cell runs
/// antenna.drc alone; its ERC rows are not compared, its DRC rows (Ant.g,
/// Ant.h, Ant.i) are.
const ihp_other = [_][]const u8{ "npnsubstratetie", "copperpillar", "metalslits", "pad" };

/// The sheets of tests/foundry/ihp_shapes.rb.
const ihp_sheets = [_][]const u8{
    "small", "devices", "blocks", "resistors", "hbt", "angles", "angles_gatpoly", "pads", "bumps", "pillars", "seal", "lbe", "chip_pass", "chip_fail", "latchup", "slits", "slit_sizes", "wells", "reach", "members", "seal_cuts",
};

/// The three PDKs' standard cells, each with its own netlist.
const Libraries = struct { sky130: Library, gf180mcu: Library, ihp_sg13g2: Library };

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

/// `layout`'s cells named by the `.SUBCKT` lines of `netlist`, each
/// with its own subcircuit's lines.
fn perSubckt(a: Allocator, layout: []const u8, netlist: []const u8) !Library {
    var out: std.ArrayList(cells.Cell) = .empty;
    var rest = netlist;
    while (std.ascii.findIgnoreCase(rest, ".subckt ")) |at| {
        rest = rest[at..];
        const end = (std.ascii.findIgnoreCase(rest, "\n.ends") orelse return error.TestNoEnds) + "\n.ends\n".len;
        var words = std.mem.tokenizeAny(u8, rest, " \n");
        _ = words.next();
        try out.append(a, .{ .name = words.next().?, .layout = layout, .netlist = rest[0..@min(end, rest.len)] });
        rest = rest[@min(end, rest.len)..];
    }
    return .{ .files = 1, .cells = out.items };
}

fn isIn(list: []const []const u8, name: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}

fn standardCells(a: Allocator) !Libraries {
    const hd = try library.read(a, try need(a, try checkout(a, "sky130_fd_sc_hd"), "cells"), ".spice");
    const sky = try a.dupe(cells.Cell, hd.cells);
    // The one cell that places others: its netlist calls theirs.
    for (sky) |*cell| if (std.mem.eql(u8, cell.name, "sky130_fd_sc_hd__macro_sparecell")) {
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(a, cell.netlist.?);
        for (sky) |c| if (isIn(&.{ "sky130_fd_sc_hd__conb_1", "sky130_fd_sc_hd__inv_2", "sky130_fd_sc_hd__nor2_2", "sky130_fd_sc_hd__nand2_2" }, c.name)) try text.appendSlice(a, c.netlist.?);
        cell.netlist = text.items;
    };
    const pdk = try checkout(a, "ihp_open_pdk");
    // The library's `cdl` has the same devices without the areas and
    // perimeters its schematic guesses; two cells of the sample read it.
    const spice = try std.Io.Dir.cwd().readFileAlloc(io, try need(a, pdk, "ihp-sg13g2/libs.ref/sg13g2_stdcell/spice/sg13g2_stdcell.spice"), a, .unlimited);
    return .{
        .sky130 = .{ .files = hd.files, .cells = sky },
        .gf180mcu = try library.read(a, try need(a, try checkout(a, "gf180mcu_fd_sc_mcu7t5v0"), "cells"), ".cdl"),
        .ihp_sg13g2 = try perSubckt(a, try need(a, pdk, "ihp-sg13g2/libs.ref/sg13g2_stdcell/gds/sg13g2_stdcell.gds"), spice),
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
    // The rows' own table (tests/fixtures/gf180mcu_rules.tsv): the dummy
    // fill, slot, circuit-under-pad and guard-ring rules have no unit layout.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var cases: std.ArrayList(gf180_rules.Case) = .empty;
    var sheet: std.ArrayList(u8) = .empty;
    try gf180_rules.writeSheet(a, &cases, &sheet, true);
    try tmp.dir.writeFile(io, .{ .sub_path = "rules.gds", .data = sheet.items });
    const rules_gds = try tmp.dir.realPathFileAlloc(io, "rules.gds", a);
    try layouts.append(a, .{ .name = "rules", .gds = rules_gds, .style = .gf, .runs = try gfRun(a, script, "all,-density,-geom,-antenna") });
    for (&gf180_dies.all, 0..) |*d, i| {
        const name = try std.fmt.allocPrint(a, "die{d}-{s}-{s}", .{ i, d.check, if (d.fails) "fail" else "pass" });
        const file = try std.fmt.allocPrint(a, "{s}.gds", .{name});
        var bytes: std.ArrayList(u8) = .empty;
        try gf180_dies.write(a, d, &bytes);
        try tmp.dir.writeFile(io, .{ .sub_path = file, .data = bytes.items });
        try layouts.append(a, .{ .name = name, .gds = try tmp.dir.realPathFileAlloc(io, file, a), .style = if (d.fails) .fail else .pass, .label = d.check, .runs = try gfRun(a, script, if (std.mem.eql(u8, d.check, "DF.2b")) "comp" else "dummy_comp,density") });
    }
    const sc = try checkout(a, "gf180mcu_fd_sc_mcu7t5v0");
    // A sheet of cells is no die: density, and the fill of the gaps in its
    // COMP, are compared on their own units.
    try layouts.append(a, .{ .name = "gf180mcu_fd_sc_mcu7t5v0", .gds = "", .style = .cells, .cells = try gdsUnder(a, try need(a, sc, "cells")), .runs = try gfRun(a, script, "all,-density,-dummy_comp") });
    try held(a, "gf180mcu", layouts.items);
}

test "foundry ledger: ihp_sg13g2 against IHP-Open-PDK's KLayout decks" {
    // Oracle: IHP's unit cells (each rule's PASS half clean, FAIL half
    // flagged), the structures of ihp_shapes.rb, drawn a grid step to each
    // side of the layout rule manual's limits, the sg13g2_stdcell cells
    // (clean) and the sg13g2_pr devices (IHP's verdict), to which GPurify and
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
    const devices = try need(a, pdk, "ihp-sg13g2/libs.ref/sg13g2_pr/gds/sg13g2_pr.gds");
    try layouts.append(a, .{ .name = "sg13g2_pr", .gds = "", .style = .devices, .cells = try a.dupe([]const u8, &.{devices}), .runs = sheet_runs });
    const shapes = try std.fmt.allocPrint(a, "{s}/tests/foundry/ihp_shapes.rb", .{paths.root});
    // The antenna rules need nets no sheet draws.
    for (ihp_sheets) |s| try layouts.append(a, .{ .name = s, .gds = "", .style = .drawn, .label = shapes, .sheet = s, .runs = sheet_runs[0..2] });
    try held(a, "ihp_sg13g2", layouts.items);
}

test "foundry ledger: sky130 against sky130_klayout_pdk's sky130A_mr.drc" {
    // Oracle: a differential against the foundry's sky130A_mr.drc run by
    // KLayout on open_pdks' test_violators.gds (held to the foundry deck's
    // findings), the structures of sky130_rules.txt (a pass at each limit, a
    // fail one grid step past it) and the sky130_fd_sc_hd cells (clean), row
    // by row of tests/xcheck/sky130.tsv.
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
    var bytes: std.ArrayList(u8) = .empty;
    _ = try sky130_rules.draw(a, .as_written, &bytes);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "rules.gds", .data = bytes.items });
    const rules = try std.fmt.allocPrint(a, "{s}/rules.gds", .{try tmp.dir.realPathFileAlloc(io, ".", a)});
    try held(a, "sky130", &.{
        .{ .name = "sky130_rules", .gds = rules, .style = .gf, .runs = runs },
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
    const lib = try standardCells(a);
    inline for (.{ "sky130", "gf180mcu", "ihp_sg13g2" }) |pdk| try cells.linesInto(gpa, a, pdk, @field(lib, pdk).files, @field(lib, pdk).cells, &lines);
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
    const lib = try standardCells(a);
    var missed: std.ArrayList([]const u8) = .empty;
    var clean: [3]usize = undefined;
    inline for (.{ "sky130", "gf180mcu", "ihp_sg13g2" }, &clean) |pdk, *n| n.* = try wrong.missedInto(gpa, a, pdk, @field(lib, pdk).cells, 20, &missed);
    for (missed.items) |line| std.debug.print("{s}\n", .{line});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), missed.items);
    try testing.expectEqual([3]usize{ 20, 20, 20 }, clean);
}
