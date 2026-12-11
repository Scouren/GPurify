//! The command line's selection, end to end (gap report S12): `--top` and
//! `--cell` against a file holding only the selected subtree, `--rule` and
//! `--skip-rule` against the whole run's report, and `--area` against the
//! synthetic generator's injected list.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const geom = @import("geom");
const paths = @import("paths");
const testgen = @import("testgen");
const gds = testgen.gds;
const synth = testgen.synth;
const main = @import("../../main.zig");
const runIn = main.runIn;

// ---- tests ----

/// The indented lines under the first line of `report` that starts with
/// `header` (`rules:`, `violations:`), without their newlines.
fn block(arena: Allocator, report: []const u8, header: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, report, '\n');
    var inside = false;
    while (lines.next()) |line| {
        if (!inside) {
            inside = std.mem.startsWith(u8, line, header);
            continue;
        }
        if (!std.mem.startsWith(u8, line, "  ")) break;
        try out.append(arena, line);
    }
    return out.items;
}

/// A `rules:` line's rule id (`  m1.w: ran, ...`).
fn runRule(line: []const u8) []const u8 {
    return line[2..std.mem.indexOf(u8, line, ": ").?];
}

/// A `violations:` line's rule id (`  m1.w error layer ...`).
fn violationRule(line: []const u8) []const u8 {
    return line[2 .. 2 + std.mem.indexOfScalar(u8, line[2..], ' ').?];
}

/// The deck's rule ids of `domain`, from its JSON dump.
fn deckRules(arena: Allocator, dir: std.Io.Dir, deck: []const u8, domain: []const u8) ![]const []const u8 {
    const dump = try runIn(arena, dir, &.{ "deck", deck, "--format", "json" });
    try testing.expectEqual(0, dump[0]);
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena, dump[1], .{});
    var out: std.ArrayList([]const u8) = .empty;
    for (parsed.object.get("rules").?.array.items) |rule| {
        if (std.mem.eql(u8, rule.object.get("domain").?.string, domain)) try out.append(arena, rule.object.get("id").?.string);
    }
    return out.items;
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

/// `drc layout --deck deck` with `--rule R` and with `--skip-rule R`, for
/// each rule R that found something and the first that ran clean, checked
/// against the whole run: R's rows byte for byte, every other deck rule
/// `not selected` (or, skipped, the whole run's row). Returns how many
/// rules it checked.
fn expectSelectionIsFilter(arena: Allocator, dir: std.Io.Dir, layout: []const u8, deck: []const u8, drc_rules: []const []const u8) !u32 {
    const full = try runIn(arena, dir, &.{ "drc", layout, "--deck", deck });
    try testing.expectEqualStrings("", full[2]);
    const full_runs = try block(arena, full[1], "rules:");
    const full_found = try block(arena, full[1], "violations:");
    var checked: u32 = 0;
    var clean_seen = false;
    for (full_runs) |run_line| {
        const rule = runRule(run_line);
        if (!contains(drc_rules, rule)) continue;
        const found = std.mem.indexOf(u8, run_line, "found 0 violations") == null;
        const clean = !found and std.mem.indexOf(u8, run_line, ": ran,") != null;
        if (!found and !(clean and !clean_seen)) continue;
        clean_seen = clean_seen or clean;
        checked += 1;
        for ([_][]const u8{ "--rule", "--skip-rule" }) |flag| {
            const picked = flag[2] == 'r';
            const sel = try runIn(arena, dir, &.{ "drc", layout, "--deck", deck, flag, rule });
            try testing.expectEqualStrings("", sel[2]);
            const runs = try block(arena, sel[1], "rules:");
            try testing.expectEqual(full_runs.len, runs.len);
            var not_selected: u32 = 0;
            for (full_runs, runs) |want, got| {
                const r = runRule(want);
                try testing.expectEqualStrings(r, runRule(got));
                const deselected = contains(drc_rules, r) and (std.mem.eql(u8, r, rule) != picked);
                if (deselected) {
                    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "  {s}: not selected, examined 0 shapes, found 0 violations", .{r}), got);
                    not_selected += 1;
                } else try testing.expectEqualStrings(want, got);
            }
            var want_found: std.ArrayList([]const u8) = .empty;
            for (full_found) |line| if (std.mem.eql(u8, violationRule(line), rule) == picked) try want_found.append(arena, line);
            const got_found = try block(arena, sel[1], "violations:");
            try testing.expectEqual(want_found.items.len, got_found.len);
            for (want_found.items, got_found) |w, g| try testing.expectEqualStrings(w, g);
            try testing.expect(std.mem.indexOf(u8, sel[1], try std.fmt.allocPrint(arena, "  {d} rules not selected\n", .{not_selected})) != null);
        }
    }
    return checked;
}

fn lessString(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

/// The full run's findings of `s` whose injected marker box touches
/// `window` (inclusive), as their report lines, in report order.
fn injectedIn(arena: Allocator, s: *const synth.Synth, found: []const []const u8, window: geom.Bbox) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (found) |line| {
        const at = pointOf(line);
        const k = synth.answer.markerOf(s.kind, s.box, violationRule(line), at[0], at[1]) orelse return error.StrayFinding;
        if (s.box[k].overlaps(window)) try out.append(arena, line);
    }
    return out.items;
}

/// A finding line's `at (X nm, Y nm)`, on the 1 nm grid.
fn pointOf(line: []const u8) [2]i64 {
    const from = std.mem.indexOf(u8, line, " at (").? + 5;
    const comma = from + std.mem.indexOf(u8, line[from..], " nm, ").?;
    const close = comma + 5 + std.mem.indexOf(u8, line[comma + 5 ..], " nm)").?;
    const x = std.fmt.parseFloat(f64, line[from..comma]) catch unreachable;
    const y = std.fmt.parseFloat(f64, line[comma + 5 .. close]) catch unreachable;
    return .{ @intFromFloat(x), @intFromFloat(y) };
}

/// `nm` as um text, exact in decimal.
fn um(arena: Allocator, nm: i64) ![]const u8 {
    const sign = if (nm < 0) "-" else "";
    const n = @abs(nm);
    return std.fmt.allocPrint(arena, "{s}{d}.{d:0>3}", .{ sign, n / 1000, n % 1000 });
}

test "--rule and --skip-rule report the whole run's rows for their rules, and the rest as not selected" {
    // Oracle: the whole run, filtered (metamorphic): for each corpus DRC
    // fixture on its deck and each asap7 cell on the shipped asap7 deck,
    // `--rule R` reports R's rule row and findings byte for byte as the
    // whole run does and every other DRC rule of the deck (from `deck
    // --format json`) as not selected; `--skip-rule R` reports every row
    // but R's as the whole run does. A rule not asked for never reads as
    // clean, and a misspelled name is refused before any work.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(testing.io, paths.root, .{});
    defer root.close(testing.io);
    var total: u32 = 0;
    for ([_][]const u8{ "tests/fixtures/drc", "tests/fixtures/asap7" }, [_][]const u8{ "tests/fixtures/params.deck", "asap7" }) |sub, deck| {
        const drc_rules = try deckRules(arena, root, deck, "drc");
        try testing.expect(drc_rules.len > 0);
        var dir = try root.openDir(testing.io, sub, .{ .iterate = true });
        defer dir.close(testing.io);
        var names: std.ArrayList([]const u8) = .empty;
        var it = dir.iterate();
        while (try it.next(testing.io)) |entry| if (std.mem.endsWith(u8, entry.name, ".gds")) try names.append(arena, try std.fmt.allocPrint(arena, "{s}/{s}", .{ sub, entry.name }));
        std.mem.sort([]const u8, names.items, {}, lessString);
        try testing.expect(names.items.len > 0);
        for (names.items) |layout| total += try expectSelectionIsFilter(arena, root, layout, deck, drc_rules);
    }
    try testing.expect(total > 100);
    const typo = try runIn(arena, root, &.{ "drc", "tests/fixtures/asap7/INVx1_ASAP7_75t_R.gds", "--deck", "asap7", "--rule", "no.such.rule" });
    try testing.expectEqual(1, typo[0]);
    try testing.expectEqualStrings("", typo[1]);
    try testing.expectEqualStrings("error: --rule no.such.rule: the deck has no rule of that name\n", typo[2]);
}

test "--top and --cell check what a file of that subtree alone checks, in GDSII and OASIS" {
    // Oracle: the layout writer (testgen/gds.zig) writes the subtree alone:
    // checking the two-root file with `--top a` (or b), and its OASIS copy,
    // reports what the file holding only a and its leaf reports, byte for
    // byte; `--cell leaf` what the leaf alone reports. Without `--top` the
    // file names no one design and is refused, naming both roots; a cell
    // another places is no top; a name no cell has is refused. `--rdb`
    // names the checked cell as the database's top.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const leaf: gds.Structure = .{ .name = "leaf", .rects = &.{.{ 68, 20, .{ 0, 0, 100, 1000 } }} };
    const a: gds.Structure = .{ .name = "a", .refs = &.{ .{ .cell = "leaf" }, .{ .cell = "leaf", .at = .{ 5000, 0 } } } };
    const b: gds.Structure = .{ .name = "b", .rects = &.{.{ 68, 20, .{ 0, 2000, 1000, 3000 } }}, .refs = &.{.{ .cell = "leaf", .at = .{ 10000, 0 } }} };
    const files = [_]struct { []const u8, []const gds.Structure }{
        .{ "two.gds", &.{ leaf, a, b } },
        .{ "a.gds", &.{ leaf, a } },
        .{ "b.gds", &.{ leaf, b } },
        .{ "leaf.gds", &.{leaf} },
    };
    var two: []const u8 = "";
    for (files) |f| {
        var bytes: std.ArrayList(u8) = .empty;
        try gds.writeLibrary(arena, f[1], &bytes);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = f[0], .data = bytes.items });
        if (two.len == 0) two = bytes.items;
    }
    var diag: gpurify.@"export".rdb.GdsDiagnostic = .{};
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "two.oas", .data = try gpurify.layout_file.encode(arena, two, "two.oas", &diag) });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = "grid 1nm\nlayer met1 = gds(68, 20)\nrule m1.w width(met1) >= 140nm\n" });
    const deck = [_][]const u8{ "--deck", "t.deck" };
    const cases = [_]struct { []const []const u8, []const u8, []const u8 }{
        .{ &.{ "--top", "a" }, "a.gds", "violations: 2\n" },
        .{ &.{"--top=a"}, "a.gds", "violations: 2\n" },
        .{ &.{ "--top", "b" }, "b.gds", "violations: 1\n" },
        .{ &.{ "--cell", "leaf" }, "leaf.gds", "violations: 1\n" },
    };
    for (cases) |c| {
        const alone = try runIn(arena, tmp.dir, &(.{ "drc", c[1] } ++ deck));
        try testing.expectEqualStrings("", alone[2]);
        try testing.expect(std.mem.indexOf(u8, alone[1], c[2]) != null);
        for ([_][]const u8{ "two.gds", "two.oas" }) |layout| {
            var argv: std.ArrayList([]const u8) = .empty;
            try argv.appendSlice(arena, &.{ "drc", layout, "--deck", "t.deck" });
            try argv.appendSlice(arena, c[0]);
            const picked = try runIn(arena, tmp.dir, argv.items);
            try testing.expectEqualStrings("", picked[2]);
            try testing.expectEqual(alone[0], picked[0]);
            try testing.expectEqualStrings(alone[1], picked[1]);
        }
    }
    const refusals = [_]struct { []const []const u8, []const u8 }{
        .{ &.{}, "error: layout two.gds has 2 top cells (a, b); name the one to check with --top <cell>\n" },
        .{ &.{ "--top", "leaf" }, "error: layout two.gds: --top leaf: a places it, so it is no top cell; --cell leaf checks it alone\n" },
        .{ &.{ "--top", "zz" }, "error: layout two.gds has no cell named zz\n" },
        .{ &.{ "--cell", "zz" }, "error: layout two.gds has no cell named zz\n" },
        .{ &.{ "--top", "a", "--cell", "b" }, "error: --top and --cell each name the one cell to check; give one\n" },
        .{ &.{ "--top", "a", "--top", "b" }, "error: --top was given twice; it takes one value\n" },
    };
    for (refusals) |r| {
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(arena, &.{ "drc", "two.gds", "--deck", "t.deck" });
        try argv.appendSlice(arena, r[0]);
        const refused = try runIn(arena, tmp.dir, argv.items);
        try testing.expectEqual(1, refused[0]);
        try testing.expectEqualStrings("", refused[1]);
        try testing.expectEqualStrings(r[1], refused[2]);
    }
    const marked = try runIn(arena, tmp.dir, &.{ "drc", "two.gds", "--deck", "t.deck", "--top", "b", "--rdb", "r.db", "--rdb-format", "ascii" });
    try testing.expectEqual(1, marked[0]);
    try testing.expect(std.mem.startsWith(u8, try tmp.dir.readFileAlloc(testing.io, "r.db", arena, .unlimited), "b 1000\nm1.w\n"));
}

test "--area reports the whole run's findings that touch the window, on, across and away from each injected defect" {
    // Oracle: the synthetic generator's injected list (testgen/synth): the
    // whole run reports exactly the injected defects, each in its marker
    // box. For a window around each box (on), a window whose corner is the
    // finding's own reported point (across, the boundary counting), and a
    // window inside a clean block (away), `--area` reports the whole run's
    // finding lines whose injected box touches the window, in order, and
    // no other; the exit code follows the errors it keeps.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]u64{ 1, 2 }) |seed| {
        const s = try synth.generate(arena, .{ .seed = seed, .shapes = 2_000 });
        var bytes: std.ArrayList(u8) = .empty;
        try synth.writeGds(arena, &s, &bytes);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "s.gds", .data = bytes.items });
        var deck: std.Io.Writer.Allocating = .init(arena);
        try synth.scripts.deckText(&deck.writer, s.window);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "s.deck", .data = deck.written() });
        const full = try runIn(arena, tmp.dir, &.{ "drc", "s.gds", "--deck", "s.deck" });
        try testing.expectEqualStrings("", full[2]);
        const found = try block(arena, full[1], "violations:");
        try testing.expectEqual(s.box.len, found.len);
        var windows: std.ArrayList(geom.Bbox) = .empty;
        for (s.box) |b| try windows.append(arena, .{ .xlo = @divFloor(b.xlo, 500) * 500, .ylo = @divFloor(b.ylo, 500) * 500, .xhi = -@divFloor(-b.xhi, 500) * 500, .yhi = -@divFloor(-b.yhi, 500) * 500 });
        for (found) |line| {
            const p = pointOf(line);
            try windows.append(arena, .{ .xlo = p[0], .ylo = p[1], .xhi = p[0] + 1500, .yhi = p[1] + 1500 });
        }
        // Away: the first block no injected box touches, inset by 500 nm.
        const away = for (0..s.blocks * s.blocks) |slot| {
            const ox: i64 = @as(i64, @intCast(slot % s.blocks)) * s.window;
            const oy: i64 = @as(i64, @intCast(slot / s.blocks)) * s.window;
            const w: geom.Bbox = .{ .xlo = ox + 500, .ylo = oy + 500, .xhi = ox + s.window - 500, .yhi = oy + s.window - 500 };
            if (for (s.box) |b| (if (b.overlaps(w)) break false) else true) break w;
        } else return error.NoCleanBlock;
        try windows.append(arena, away);
        var empty_windows: u32 = 0;
        for (windows.items) |w| {
            const area = try std.fmt.allocPrint(arena, "{s},{s},{s},{s}", .{ try um(arena, w.xlo), try um(arena, w.ylo), try um(arena, w.xhi), try um(arena, w.yhi) });
            const ran = try runIn(arena, tmp.dir, &.{ "drc", "s.gds", "--deck", "s.deck", "--area", area });
            try testing.expectEqualStrings("", ran[2]);
            const want = try injectedIn(arena, &s, found, w);
            const got = try block(arena, ran[1], "violations:");
            try testing.expectEqual(want.len, got.len);
            for (want, got) |x, y| try testing.expectEqualStrings(x, y);
            var errors: u32 = 0;
            for (want) |line| errors += @intFromBool(std.mem.indexOf(u8, line, " error ") != null);
            try testing.expectEqual(@intFromBool(errors > 0), ran[0]);
            try testing.expect(std.mem.indexOf(u8, ran[1], "  area: findings that touch (") != null);
            empty_windows += @intFromBool(want.len == 0);
        }
        try testing.expectEqual(1, empty_windows);
    }
}

test "--area corners are read onto the grid as typed, and a corner between grid points is refused" {
    // Oracle: decimal arithmetic: 1.001 um is 1001 units of a 1 nm grid
    // exactly, though 1.001 * 1000 is 1000.9999999999999 in binary; 0.0005
    // um is half a unit, on no grid point.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const select = @import("../select.zig");
    var why: []const u8 = "";
    const w = try select.windowOf(arena, .{ .dbu_per_um = 1000 }, .{ 1.001, -2.5, 1003.007, 0.001 }, &why);
    try testing.expectEqual(geom.Bbox{ .xlo = 1001, .ylo = -2500, .xhi = 1_003_007, .yhi = 1 }, w);
    try testing.expectError(error.Refused, select.windowOf(arena, .{ .dbu_per_um = 1000 }, .{ 0.0005, 0, 1, 1 }, &why));
    try testing.expectEqualStrings("--area: 0.0005 um is not on the layout's 1000-per-um grid", why);
}
