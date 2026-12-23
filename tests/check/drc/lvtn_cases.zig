//! sky130 lvtn.3b under both public readings (DRC-055, D21), shared by
//! lvtn_reading.zig (every build) and lvtn_magic.zig (`-Dcomparison-tests`):
//! the deck with its switch `lvtn_3b_magic`, the layouts Magic's reading is
//! held on, and the ledger of Magic's verdicts on them
//! (tests/xcheck/lvtn_3b_magic.tsv), which a live Magic run must equal.
//! Magic's sky130 technology file reads the rule from the gate: from each
//! source or drain edge of a transistor without lvtn, 415 nm out into the
//! diffusion must hold no low-threshold transistor (`edge4way allfetsnolvt
//! allactivenonfet 415 ~(pfetlvt,nfetlvt,pdiodelvt,ndiodelvt)/a ...`). The
//! deck writes that as a box 415 nm out from each standard gate's source
//! and drain edges, which must not overlap a gate under lvtn. sky130's
//! KLayout deck reads it as lvtn facing source and drain closer than 235 nm
//! by projection (`space(lvtn, sd, projection)`).
//!
//! Contents:
//! - `pub const deck_text`, `pub const Rect`, `pub const nfet`, `pub const Case`, `pub const cases`
//! - `pub const ledger_path`, `pub fn ledger(a: Allocator) ![cases.len]bool`
//! - `pub fn shapesOf(a: Allocator, case: Case) ![]const Rect`
//! - `pub fn flagged(magic: bool, shapes: []const Rect) !bool`
//! - `pub fn flaggedShipped(magic: bool, shapes: []const Rect) !bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const paths = @import("paths");
const check = @import("check");
const common = @import("common.zig");
const gpa = common.gpa;
const io = std.testing.io;

/// The deck: base layers, the switch bound to `{s}`, both readings.
pub const deck_text =
    \\grid 1nm
    \\layer diff = gds(65, 20)
    \\layer poly = gds(66, 20)
    \\layer lvtn = gds(125, 44)
    \\layer gate = poly and diff
    \\layer sd = diff not poly
    \\let lvtn_3b_magic = {s}
    \\if lvtn_3b_magic {{
    \\    layer lvtn_3b_std = gate not lvtn
    \\    layer lvtn_3b_lvt = gate and lvtn
    \\    layer lvtn_3b_sd = lvtn_3b_std.edges() and sd.edges()
    \\    layer lvtn_3b_zone = lvtn_3b_sd.extended(begin: 0nm, end: 0nm, out: 415nm, in: 0nm)
    \\    rule lvtn.3b forbidden(lvtn_3b_zone and lvtn_3b_lvt)
    \\}}
    \\if not lvtn_3b_magic {{
    \\    rule lvtn.3b space(lvtn, sd, projection) >= 235nm
    \\}}
    \\
;

/// A rectangle on a deck layer, nanometres.
pub const Rect = struct { []const u8, [4]i64 };

/// A standard nfet: a diffusion strip 500 tall and a 150-wide gate at x
/// 1000..1150, its source and drain edges vertical.
pub const nfet = [_]Rect{ .{ "diff", .{ 0, 0, 4000, 500 } }, .{ "poly", .{ 1000, -200, 1150, 600 } } };

/// One layout: its name in the ledger and the shapes drawn beside `nfet`.
pub const Case = struct { name: []const u8, extra: []const Rect };

/// An LVT gate (150 wide, lvtn over it) on the same strip past the
/// standard gate's drain edge by 300, 414, 415 and 600, and past its
/// source edge by 300; one on a second strip 300 above (the gate-width
/// direction), and one off the gate's corner.
pub const cases = [_]Case{
    .{ .name = "drain_300", .extra = &.{ .{ "poly", .{ 1450, -200, 1600, 700 } }, .{ "lvtn", .{ 1450, -300, 1650, 800 } } } },
    .{ .name = "drain_414", .extra = &.{ .{ "poly", .{ 1564, -200, 1714, 700 } }, .{ "lvtn", .{ 1564, -300, 1764, 800 } } } },
    .{ .name = "drain_415", .extra = &.{ .{ "poly", .{ 1565, -200, 1715, 700 } }, .{ "lvtn", .{ 1565, -300, 1765, 800 } } } },
    .{ .name = "drain_600", .extra = &.{ .{ "poly", .{ 1750, -200, 1900, 700 } }, .{ "lvtn", .{ 1750, -300, 1950, 800 } } } },
    .{ .name = "source_300", .extra = &.{ .{ "poly", .{ 550, -200, 700, 600 } }, .{ "lvtn", .{ 500, -300, 700, 800 } } } },
    .{ .name = "width_300", .extra = &.{ .{ "diff", .{ 0, 800, 4000, 1300 } }, .{ "poly", .{ 1000, 700, 1150, 1500 } }, .{ "lvtn", .{ 950, 650, 1250, 1600 } } } },
    .{ .name = "corner", .extra = &.{ .{ "diff", .{ 1300, 800, 4000, 1300 } }, .{ "poly", .{ 1450, 700, 1600, 1400 } }, .{ "lvtn", .{ 1400, 650, 1700, 1500 } } } },
};

/// Magic's verdicts on `cases`, relative to the repository root.
pub const ledger_path = "tests/xcheck/lvtn_3b_magic.tsv";

/// Magic's recorded verdict on each of `cases`, in their order (true:
/// flagged). Every case has exactly one line and every line names a case;
/// a verdict is `flagged` or `clean`.
pub fn ledger(a: Allocator) ![cases.len]bool {
    const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ paths.root, ledger_path });
    const text = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1 << 16));
    var out: [cases.len]?bool = @splat(null);
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |line| : (n += 1) {
        assert(n < 1 << 16);
        if (line[0] == '#') continue;
        var f = std.mem.splitScalar(u8, line, '\t');
        const name = f.next().?;
        const word = f.next() orelse return bad("a line without a verdict", line);
        const k = for (cases, 0..) |c, i| {
            if (std.mem.eql(u8, c.name, name)) break i;
        } else return bad("a line naming no case", line);
        if (out[k] != null) return bad("a second line for one case", line);
        out[k] = if (std.mem.eql(u8, word, "flagged")) true else if (std.mem.eql(u8, word, "clean")) false else return bad("a verdict other than flagged or clean", line);
    }
    var verdicts: [cases.len]bool = undefined;
    for (out, cases, &verdicts) |v, c, *w| w.* = v orelse return bad("no line for case", c.name);
    return verdicts;
}

/// `nfet` and `case`'s own shapes, in `a`.
pub fn shapesOf(a: Allocator, case: Case) ![]const Rect {
    assert(case.extra.len > 0);
    const out = try std.mem.concat(a, Rect, &.{ &nfet, case.extra });
    assert(out.len == nfet.len + case.extra.len);
    return out;
}

/// Runs the deck with the switch at `magic` over `shapes`: whether
/// lvtn.3b flags them. The rule must run, never be refused or skipped.
pub fn flagged(magic: bool, shapes: []const Rect) !bool {
    assert(shapes.len > 0);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    return flags(try std.fmt.allocPrint(arena.allocator(), deck_text, .{if (magic) "true" else "false"}), shapes);
}

/// `flagged` on `pdks/sky130.deck` with its switch at `magic`. A deck
/// without the switch, or with two, is an error.
pub fn flaggedShipped(magic: bool, shapes: []const Rect) !bool {
    assert(shapes.len > 0);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try std.Io.Dir.cwd().readFileAlloc(io, paths.root ++ "/pdks/sky130.deck", a, .unlimited);
    const switched = "let lvtn_3b_magic = true\n";
    try std.testing.expectEqual(1, std.mem.count(u8, text, switched));
    return flags(if (magic) text else try std.mem.replaceOwned(u8, a, text, switched, "let lvtn_3b_magic = false\n"), shapes);
}

// ---- private ----

/// Whether the deck `text`'s lvtn.3b flags `shapes`.
fn flags(text: []const u8, shapes: []const Rect) !bool {
    var l: common.Layout = .{};
    defer l.deinit();
    for (shapes) |r| try l.rect(r[0], r[1][0], r[1][1], r[1][2], r[1][3]);
    var run = try common.run(text, &l);
    defer run.deinit();
    const row = run.row("lvtn.3b");
    try std.testing.expectEqual(check.report.Outcome.ran, row.outcome);
    return row.findings.len > 0;
}

/// Prints which ledger line is wrong and why, and fails.
fn bad(why: []const u8, line: []const u8) error{BadLedger} {
    assert(why.len > 0);
    std.debug.print("{s}: {s}: {s}\n", .{ ledger_path, why, line });
    return error.BadLedger;
}
