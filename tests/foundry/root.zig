//! The foundry-ledger harness (report F28): each shipped foundry deck in
//! `pdks/` held, rule by rule, to the foundry's own KLayout deck through
//! its ledger `tests/xcheck/<deck>.tsv`. Ported from tests/foundry/main.rs.
//!
//! Ledger statuses (ledger.zig's `Status`, defined again in each ledger's
//! header): `agrees`, both sides have the rule and give every compared
//! structure its verdict, and flag the same structures among those drawn for
//! other checks; `differs`, both have it and some structure shows the
//! difference `tests/xcheck/<deck>.differences.tsv` records, or, drawn for
//! another check, `tests/xcheck/<deck>.cross.tsv` (cross.zig);
//! `ours_missing`, the foundry deck reports the check and GPurify's deck
//! has no rule for it; `theirs_missing`, GPurify's deck has the rule and the
//! foundry deck reports no category for it, and what it does on the
//! library cells is `tests/xcheck/<deck>.theirs_missing.tsv`;
//! `not_comparable`, both have it and the harness does not compare it (the
//! note says why). Every comparison skipped because GPurify refused is a
//! line of `tests/xcheck/<deck>.refused.tsv`.
//!
//! The default suite holds each ledger to its deck and its header (no
//! KLayout, no checkout). `-Dcomparison-tests=true` adds decks.zig: KLayout
//! running the foundry decks and GPurify on the foundry's structures and
//! cells (compare.zig), and on the sky130 rules' own structures, which the
//! default suite holds to the shipped deck alone (sky130_rules.zig), and on
//! random shapes over its SRAM core's edge (sky130_core.zig). ASAP7 has its
//! own ledger and differential, tests/gpurify/asap7/klayout.zig.
//!
//! The PEX bench (pex_bench.zig, also `-Dcomparison-tests=true`) holds the
//! shipped decks' PEX to JKU's hand-computed bench values through its own
//! ledger of measured values, `tests/xcheck/pex_bench.tsv` (values.zig);
//! the default suite holds every such ledger to its contract.
//!
//! The PDKs' standard cells run through the decks as shipped (cells.zig):
//! a pinned sample here, every cell in decks.zig; and each one's netlist
//! with a transistor changed must not match (wrong.zig).
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const paths = @import("paths");
const geom = @import("geom");
const ingest = @import("ingest");
const ledger = @import("ledger.zig");
const klayout = @import("klayout.zig");
const values = @import("values.zig");
const cells = @import("cells.zig");
const wrong = @import("wrong.zig");
const record = @import("record.zig");
const gpa = testing.allocator;
const io = testing.io;

/// The decks whose ledgers this harness reads.
const decks = [_][]const u8{ "gf180mcu", "ihp_sg13g2", "sky130" };

/// What an `unwritten` line of a shipped deck may name of its foundry's
/// ledger: a check GPurify lacks.
const Names = std.StringArrayHashMapUnmanaged(ledger.Status);

/// The ledgers of measured values (values.zig) and the comparisons that
/// hold them, which define both statuses in their headers.
const value_ledgers = [_][]const u8{
    "tests/xcheck/esd_transient.tsv",
    "tests/xcheck/esd_window.tsv",
    "tests/xcheck/fastcap.tsv",
    "tests/xcheck/fastcap_3d.tsv",
    "tests/xcheck/fasthenry.tsv",
    "tests/xcheck/mos_measure.tsv",
    "tests/xcheck/netgen.tsv",
    "tests/xcheck/netgen_boxes.tsv",
    "tests/xcheck/openroad_spef.tsv",
    "tests/xcheck/passive_measure.tsv",
    "tests/xcheck/pex_bench.tsv",
    "tests/xcheck/voltage_drop.tsv",
    "tests/xcheck/yosys.tsv",
};

// ---- private ----

/// Appends a problem for each check an `unwritten` line of `deck` names
/// that the ledger gives a rule of ours; no line at all is an error.
fn unwrittenInto(a: std.mem.Allocator, deck: []const u8, deck_text: []const u8, rows: *const ledger.Ledger, problems: *ledger.Problems) !void {
    var known: Names = .empty;
    for (rows.items(.checks), rows.items(.status)) |checks, status| for (checks) |c| try known.put(a, c, status);
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const parsed = try ingest.deck.parseDeck(a, a, deck_text, try .init(1000), &strings, &diag);
    try testing.expect(parsed.unwritten.len != 0);
    for (parsed.unwritten) |line| for (line.names) |name| {
        const status = known.get(name) orelse continue;
        if (status != .ours_missing) try problems.append(a, try std.fmt.allocPrint(a, "{s}: unwritten {s} names {s}, which is {t}", .{ deck, strings.resolve(line.id), name, status }));
    };
}

// ---- tests ----

test {
    _ = @import("pins.zig");
    _ = @import("fetch.zig");
    _ = @import("sky130_rules.zig");
    _ = @import("library.zig");
    _ = @import("cross.zig");
    _ = cells;
    _ = wrong;
    if (paths.comparison_tests) {
        _ = @import("decks.zig");
        _ = @import("pex_bench.zig");
        _ = @import("gf180_mim.zig");
        _ = @import("ihp_lvs.zig");
        _ = @import("devices.zig");
        _ = @import("sky130_mim.zig");
        _ = @import("sky130_core.zig");
        _ = @import("magic_stack.zig");
        _ = @import("models.zig");
    }
}

test "foundry ledger: every deck rule has exactly one row and the header defines every status" {
    // Oracle: the ledgers' own contract (header and row rules), checked
    // against the decks as the deck parser reads them, so a deck change that
    // skips its ledger fails here rather than only under -Dcomparison-tests.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var problems: ledger.Problems = .empty;
    for (decks) |deck| {
        const deck_text = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/pdks/{s}.deck", .{ paths.root, deck }), a, .unlimited);
        const path = try std.fmt.allocPrint(a, "tests/xcheck/{s}.tsv", .{deck});
        const text = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/{s}", .{ paths.root, path }), a, .unlimited);
        const rows = try ledger.read(a, path, text, &problems);
        try testing.expect(rows.len != 0);
        try ledger.gapsInto(a, deck_text, &rows, &problems);
        try ledger.statusesDefinedInto(a, path, text, &problems);
    }
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}

test "foundry ledger: a deck's unwritten lines name no check the deck has" {
    // Oracle: the ledgers: a check on a row with a rule of ours is written,
    // so no `unwritten` line of that deck may still name it, and every
    // foundry check id an `unwritten` line names is on an ours_missing row
    // or on none (a rule of the manual the foundry's deck has no check for).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var problems: ledger.Problems = .empty;
    for (decks) |deck| {
        const deck_text = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/pdks/{s}.deck", .{ paths.root, deck }), a, .unlimited);
        const path = try std.fmt.allocPrint(a, "tests/xcheck/{s}.tsv", .{deck});
        const rows = try ledger.read(a, path, try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/{s}", .{ paths.root, path }), a, .unlimited), &problems);
        try unwrittenInto(a, deck, deck_text, &rows, &problems);
    }
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}

test "foundry ledger: an unwritten line that names a written check is a named problem" {
    // Oracle: hand-written. A1 has a rule of ours, B1 has none, and C1 is on
    // no row, so the one line at fault is `old`, for A1.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var problems: ledger.Problems = .empty;
    const rows = try ledger.read(a, "t.tsv", "ours\tfoundry\tcheck\tstatus\tnote\n" ++
        "a.1\ta.1\tA1\tagrees\t\n" ++
        "-\tb.1\tB1\tours_missing\tn\n", &problems);
    try unwrittenInto(a, "t",
        \\grid 1nm
        \\layer m = gds(1, 0)
        \\layer n = gds(2, 0)
        \\unwritten new m rules ["B1", "C1"]
        \\unwritten old n rules ["B1", "A1"]
        \\
    , &rows, &problems);
    try testing.expectEqualDeep(@as([]const []const u8, &.{"t: unwritten old names A1, which is agrees"}), problems.items);
}

test "foundry ledger: a ledger row whose sides contradict its status is a named problem" {
    // Oracle: hand-written rows against the status definitions (ledger.zig
    // `Status`): ours_missing has no rule of ours, theirs_missing no
    // foundry check, every other status both.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var problems: ledger.Problems = .empty;
    const text = "# header\n" ++
        "ours\tfoundry\tcheck\tstatus\tnote\n" ++
        "a.1\ta.1\tA1\tagrees\tn\n" ++
        "-\tb.1\tB1\tours_missing\tn\n" ++
        "c.1\t-\t-\ttheirs_missing\tn\n" ++
        "-\td.1\tD1\tagrees\tn\n" ++
        "e.1\te.1\t-\tours_missing\tn\n" ++
        "f.1\tf.1\tF1\tsideways\tn\n" ++
        "g.1\tg.1\tG1\n";
    const rows = try ledger.read(a, "t.tsv", text, &problems);
    try testing.expectEqual(3, rows.len);
    try testing.expectEqualDeep(@as([]const []const u8, &.{
        "t.tsv:6: agrees with ours `-` and check `D1`",
        "t.tsv:7: ours_missing with ours `e.1` and check `-`",
        "t.tsv:8: status sideways",
        "t.tsv:9: 3 columns, not 5",
    }), problems.items);
}

test "foundry ledger: a compound IHP rule text names each rule" {
    // Oracle: the texts as IHP's unit cells draw them on 63/0 (activ.gds
    // `Act.a/b`, gatpoly.gds `Gat.a/a1`, cont.gds `Cnt.g/1/2`, nwell.gds
    // `NW.f1.digibnd`, forbidden.gds `BasPoly`) and the rule ids IHP's deck
    // reports for them.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { []const u8, []const []const u8 }{
        .{ "Act.a/b", &.{ "Act.a", "Act.b" } },
        .{ "Gat.a/a1", &.{ "Gat.a", "Gat.a1" } },
        .{ "Cnt.g/1/2", &.{ "Cnt.g", "Cnt.g1", "Cnt.g2" } },
        .{ "NW.f1.digibnd", &.{"NW.f1.digibnd"} },
        .{ "BasPoly", &.{"BasPoly"} },
    };
    for (cases) |c| try testing.expectEqualDeep(c[1], try klayout.labels(a, c[0]));
}

test "value ledgers: every row is well formed and each header defines both statuses" {
    // Oracle: the ledgers' own contract (values.zig `read`): six columns, a
    // known status, a recorded value and a note on exactly the differs
    // rows, one row per key; and each header's text.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var problems: ledger.Problems = .empty;
    for (value_ledgers) |rel| {
        const text = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/{s}", .{ paths.root, rel }), a, .unlimited);
        const rows = try values.read(a, rel, text, &problems);
        try testing.expect(rows.len != 0);
        for (std.enums.values(values.Status)) |status| {
            if (std.mem.indexOf(u8, text, try std.fmt.allocPrint(a, " {t}: ", .{status})) == null)
                try problems.append(a, try std.fmt.allocPrint(a, "{s}: the header does not define `{t}`", .{ rel, status }));
        }
    }
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}

test "value ledgers: a malformed row is a named problem" {
    // Oracle: hand-written rows against the row contract in values.zig.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var problems: ledger.Problems = .empty;
    const text = "# header\n" ++
        "pdk\ttable\tkey\tstatus\tours\tnote\n" ++
        "p\tA\tm1_wire\tagrees\t-\t\n" ++
        "p\tA\tm1_wire\tagrees\t-\t\n" ++
        "p\tB\tx\tagrees\tabc\t\n" ++
        "p\tB\ty\tdiffers\t-\twhy\n" ++
        "p\tB\tz\tagrees\t1.5\t\n" ++
        "p\tB\tw\tsideways\t-\t\n" ++
        "p\tC\tv\tdiffers\t2.5\n";
    const rows = try values.read(a, "t.tsv", text, &problems);
    try testing.expectEqual(1, rows.len);
    try testing.expectEqualDeep(@as([]const []const u8, &.{
        "t.tsv:4: p A m1_wire again (line 3)",
        "t.tsv:5: ours abc",
        "t.tsv:6: differs without a recorded value and a note",
        "t.tsv:7: agrees with a recorded value or a note",
        "t.tsv:8: status sideways",
        "t.tsv:9: 5 columns, not 6",
    }), problems.items);
}

test "value ledgers: a measured value its row does not hold fails by name" {
    // Oracle: hand-worked relative errors against a 0.05 % tolerance: 100.04
    // is 0.04 % from 100, 100.1 is 0.1 %; a differing 50.0 recorded as 50.01
    // is 0.02 % from it, 51 is 2 %.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var problems: ledger.Problems = .empty;
    const text = "pdk\ttable\tkey\tstatus\tours\tnote\n" ++
        "p\tA\tok\tagrees\t-\t\n" ++
        "p\tA\toff\tagrees\t-\t\n" ++
        "p\tB\tkept\tdiffers\t50.01\tclosed form\n" ++
        "p\tB\tmoved\tdiffers\t50.01\tclosed form\n" ++
        "p\tB\tsame\tdiffers\t100\tclosed form\n" ++
        "p\tD\tgone\tagrees\t-\t\n" ++
        "p\tD\tnot_run\tagrees\t-\t\n";
    const rows = try values.read(a, "t.tsv", text, &problems);
    try testing.expectEqual(7, rows.len);
    const t = 5e-4;
    const m = [_]values.Measured{
        .{ .key = "p A ok", .want = 100, .tolerance = t, .got = .{ .value = 100.04 } },
        .{ .key = "p A off", .want = 100, .tolerance = t, .got = .{ .value = 100.1 } },
        .{ .key = "p B kept", .want = 40, .tolerance = t, .got = .{ .value = 50.0 } },
        .{ .key = "p B moved", .want = 40, .tolerance = t, .got = .{ .value = 51.0 } },
        .{ .key = "p B same", .want = 100, .tolerance = t, .got = .{ .value = 100.0 } },
        .{ .key = "p D not_run", .want = 1, .tolerance = t, .got = .{ .refused = "no net" } },
        .{ .key = "p E new", .want = 1, .tolerance = t, .got = .{ .value = 1 } },
    };
    try values.judgeInto(a, "t.tsv", rows, &m, &problems);
    try testing.expectEqualDeep(@as([]const []const u8, &.{
        "t.tsv:3 p A off: marked agrees, off by 0.100 % (tolerance 0.050 %)",
        "t.tsv:5 p B moved: differs, ours moved from the recorded 50.01 to 51",
        "t.tsv:6 p B same: marked differs, but agrees",
        "t.tsv:8 p D not_run: did not run: no net",
        "p E new: no ledger row",
        "t.tsv:7 p D gone: nothing measured it",
    }), problems.items);
}

test "pinned PDK cells: the decks as shipped run every sample, and what is not clean is on record" {
    // Oracle: the PDKs' own files (tests/fixtures/pdk_cells/sources.tsv):
    // signed-off cells, so DRC flags only what a cell cannot satisfy alone
    // (a tap, a density) and each netlist is the layout's. What GPurify
    // reports beyond that is a line of expected.tsv, whose header gives
    // each one's cause; a run that a layer stops fails the test.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try std.fmt.allocPrint(a, "{s}/tests/fixtures/pdk_cells", .{paths.root});
    const sources = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/sources.tsv", .{root}), a, .unlimited);
    var problems: ledger.Problems = .empty;
    var lines: std.ArrayList([]const u8) = .empty;
    var listed: usize = 0;
    var clean: usize = 0;
    var missed: std.ArrayList([]const u8) = .empty;
    for (decks) |deck| {
        var sample: std.ArrayList(cells.Cell) = .empty;
        var rows = std.mem.tokenizeScalar(u8, sources, '\n');
        while (rows.next()) |row| {
            const file = row[0 .. std.mem.indexOfScalar(u8, row, '\t') orelse continue];
            if (row[0] == '#' or !std.mem.eql(u8, std.fs.path.dirname(file).?, deck)) continue;
            listed += 1;
            if (!std.mem.endsWith(u8, file, ".gds")) continue;
            const stem = try std.fmt.allocPrint(a, "{s}/{s}", .{ root, file[0 .. file.len - ".gds".len] });
            const netlist = for ([_][]const u8{ "spice", "cdl" }) |ext| {
                if (std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}.{s}", .{ stem, ext }), a, .unlimited)) |text| break text else |_| {}
            } else return error.TestMissingFile;
            try sample.append(a, .{ .name = std.fs.path.basename(stem), .layout = try std.fmt.allocPrint(a, "{s}.gds", .{stem}), .netlist = netlist });
        }
        try cells.linesInto(gpa, a, deck, sample.items.len, sample.items, &lines);
        // Oracle: construct-from-answer: a cell that matches its netlist
        // cannot match it with a transistor changed (wrong.zig).
        clean += try wrong.missedInto(gpa, a, deck, sample.items, sample.items.len, &missed);
    }
    try testing.expectEqual(34, listed);
    // sky130 inv_1, nand2_1, a21bo_2, dfxtp_1 and probe_p_8, IHP inv_1,
    // nand2_1 and dlhq_1, gf180mcu's two.
    try testing.expectEqual(10, clean);
    for (missed.items) |line| std.debug.print("{s}\n", .{line});
    try testing.expectEqual(0, missed.items.len);
    try record.heldInto(a, "tests/fixtures/pdk_cells/expected.tsv", "finding", lines.items, &problems);
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
