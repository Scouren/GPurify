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

/// The run `base` (the command line) with `flag` (`--rule` or
/// `--skip-rule`) naming each of `names`, checked against `whole`, the run
/// of `base` alone: a row of a deselected rule (one of `selectable` the
/// flag leaves out) reads `not selected` and its findings are gone; every
/// other row and finding is the whole run's, byte for byte, in order.
fn expectFiltered(arena: Allocator, dir: std.Io.Dir, base: []const []const u8, whole: []const u8, selectable: []const []const u8, flag: []const u8, names: []const []const u8) !void {
    const picked = std.mem.eql(u8, flag, "--rule");
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, base);
    for (names) |n| try argv.appendSlice(arena, &.{ flag, n });
    const sel = try runIn(arena, dir, argv.items);
    try testing.expectEqualStrings("", sel[2]);
    const whole_runs = try block(arena, whole, "rules:");
    const runs = try block(arena, sel[1], "rules:");
    try testing.expectEqual(whole_runs.len, runs.len);
    var not_selected: u32 = 0;
    for (whole_runs, runs) |want, got| {
        const r = runRule(want);
        try testing.expectEqualStrings(r, runRule(got));
        if (contains(selectable, r) and contains(names, r) != picked) {
            try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "  {s}: not selected, examined 0 shapes, found 0 violations", .{r}), got);
            not_selected += 1;
        } else try testing.expectEqualStrings(want, got);
    }
    var want_found: std.ArrayList([]const u8) = .empty;
    for (try block(arena, whole, "violations:")) |line| {
        const r = violationRule(line);
        if (!(contains(selectable, r) and contains(names, r) != picked)) try want_found.append(arena, line);
    }
    const got_found = try block(arena, sel[1], "violations:");
    try testing.expectEqual(want_found.items.len, got_found.len);
    for (want_found.items, got_found) |w, g| try testing.expectEqualStrings(w, g);
    try testing.expect(std.mem.indexOf(u8, sel[1], try std.fmt.allocPrint(arena, "  {d} rules not selected\n", .{not_selected})) != null);
}

/// `command layout --deck deck` with `--rule R` and with `--skip-rule R`
/// (`expectFiltered`), for each rule R of `selectable` that found
/// something and the first that ran clean. Returns how many rules it
/// checked.
fn expectSelectionIsFilter(arena: Allocator, dir: std.Io.Dir, command: []const u8, layout: []const u8, deck: []const u8, selectable: []const []const u8) !u32 {
    const base = try arena.dupe([]const u8, &.{ command, layout, "--deck", deck });
    const whole = try runIn(arena, dir, base);
    try testing.expectEqualStrings("", whole[2]);
    var checked: u32 = 0;
    var clean_seen = false;
    for (try block(arena, whole[1], "rules:")) |run_line| {
        const rule = runRule(run_line);
        if (!contains(selectable, rule)) continue;
        const found = std.mem.indexOf(u8, run_line, "found 0 violations") == null;
        const clean = !found and std.mem.indexOf(u8, run_line, ": ran,") != null;
        if (!found and !(clean and !clean_seen)) continue;
        clean_seen = clean_seen or clean;
        checked += 1;
        for ([_][]const u8{ "--rule", "--skip-rule" }) |flag| try expectFiltered(arena, dir, base, whole[1], selectable, flag, &.{rule});
    }
    return checked;
}

/// The `.gds` files under `sub`, sorted, as paths from the root.
fn layoutsIn(arena: Allocator, root: std.Io.Dir, sub: []const u8) ![]const []const u8 {
    var dir = try root.openDir(testing.io, sub, .{ .iterate = true });
    defer dir.close(testing.io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(testing.io)) |entry| if (std.mem.endsWith(u8, entry.name, ".gds")) try names.append(arena, try std.fmt.allocPrint(arena, "{s}/{s}", .{ sub, entry.name }));
    std.mem.sort([]const u8, names.items, {}, lessString);
    try testing.expect(names.items.len > 0);
    return names.items;
}

/// The first rule of `rules` in `whole`'s records that found something,
/// else the first that is there at all.
fn firstFinding(whole: []const []const u8, rules: []const []const u8) ?[]const u8 {
    var any: ?[]const u8 = null;
    for (whole) |line| {
        const r = runRule(line);
        if (!contains(rules, r)) continue;
        if (std.mem.indexOf(u8, line, "found 0 violations") == null) return r;
        any = any orelse r;
    }
    return any;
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
    // fixture on its deck, each asap7 cell on the shipped asap7 deck (drc)
    // and each corpus ERC fixture on its deck (erc), `--rule R` reports R's
    // rule row and findings byte for byte as the whole run does and every
    // other rule of the command's check (from `deck --format json`) as not
    // selected; `--skip-rule R` reports every row but R's as the whole run
    // does. A rule not asked for never reads as clean, and a misspelled
    // name is refused before any work.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(testing.io, paths.root, .{});
    defer root.close(testing.io);
    const sets = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "drc", "tests/fixtures/drc", "tests/fixtures/params.deck" },
        .{ "drc", "tests/fixtures/asap7", "asap7" },
        .{ "erc", "tests/fixtures/erc", "tests/fixtures/params.deck" },
    };
    var totals: [sets.len]u32 = @splat(0);
    for (sets, &totals) |set, *total| {
        const command, const sub, const deck = set;
        const rules = try deckRules(arena, root, deck, command);
        try testing.expect(rules.len > 0);
        for (try layoutsIn(arena, root, sub)) |layout| total.* += try expectSelectionIsFilter(arena, root, command, layout, deck, rules);
    }
    try testing.expect(totals[0] + totals[1] > 100);
    try testing.expect(totals[2] > 20);
    const typo = try runIn(arena, root, &.{ "drc", "tests/fixtures/asap7/INVx1_ASAP7_75t_R.gds", "--deck", "asap7", "--rule", "no.such.rule" });
    try testing.expectEqual(1, typo[0]);
    try testing.expectEqualStrings("", typo[1]);
    try testing.expectEqualStrings("error: --rule no.such.rule: the deck has no rule of that name\n", typo[2]);
}

test "all with a DRC and an ERC rule selected or skipped in one run reports the whole run's rows" {
    // Oracle: the whole `all` run, filtered (metamorphic): one DRC and one
    // ERC rule of the corpus deck named together, on DRC and ERC fixtures;
    // the deselected rules of both checks read not selected and lose their
    // findings, every other row (LVS's and PEX's included) is the whole
    // run's.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(testing.io, paths.root, .{});
    defer root.close(testing.io);
    const deck = "tests/fixtures/params.deck";
    const drc_rules = try deckRules(arena, root, deck, "drc");
    const erc_rules = try deckRules(arena, root, deck, "erc");
    const selectable = try std.mem.concat(arena, []const u8, &.{ drc_rules, erc_rules });
    var checked: u32 = 0;
    for ([_][]const u8{ "tests/fixtures/drc", "tests/fixtures/erc" }) |sub| for ((try layoutsIn(arena, root, sub))[0..4]) |layout| {
        const base = try arena.dupe([]const u8, &.{ "all", layout, "--deck", deck });
        const whole = try runIn(arena, root, base);
        try testing.expectEqualStrings("", whole[2]);
        const records = try block(arena, whole[1], "rules:");
        const names = [_][]const u8{ firstFinding(records, drc_rules).?, firstFinding(records, erc_rules).? };
        for ([_][]const u8{ "--rule", "--skip-rule" }) |flag| try expectFiltered(arena, root, base, whole[1], selectable, flag, &names);
        checked += 1;
    };
    try testing.expectEqual(8, checked);
}

test "a staged deck holds back what the whole run holds back, and its deselected rules read not selected" {
    // Oracle: the whole run, filtered, on a two-stage deck: a 100 nm strip
    // fails stage one's width rule, so the whole run holds stage two back
    // and a selection must too (selecting only a stage-two rule does not
    // make stage one clean); a 150 nm square passes stage one and fails
    // stage two's area rule, so stage two runs, selected or not.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "s.deck", .data = "grid 1nm\nlayer met1 = gds(68, 20)\nstage first\nrule s1.w width(met1) >= 140nm\nstage second\nrule s2.a area(met1) >= 100000nm2\nrule s2.w width(met1) >= 120nm\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "strip.gds", .data = try main.rectsGds(arena, &.{.{ 68, 20, 100, 1000 }}) });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "square.gds", .data = try main.rectsGds(arena, &.{.{ 68, 20, 150, 150 }}) });
    const rules = [_][]const u8{ "s1.w", "s2.a", "s2.w" };
    for ([_][]const u8{ "strip.gds", "square.gds" }, [_][]const u8{ "  s2.a: skipped, an earlier stage of the deck found errors; fix those first", "  s2.a: ran, examined 1 shapes, found 1 violations" }) |layout, s2a| {
        const base = try arena.dupe([]const u8, &.{ "drc", layout, "--deck", "s.deck" });
        const whole = try runIn(arena, tmp.dir, base);
        try testing.expectEqual(1, whole[0]);
        try testing.expect(std.mem.indexOf(u8, whole[1], s2a) != null);
        for ([_][]const u8{ "--rule", "--skip-rule" }) |flag| for (rules) |r| {
            try expectFiltered(arena, tmp.dir, base, whole[1], &rules, flag, &.{r});
        };
        for ([_][]const u8{ "--rule", "--skip-rule" }) |flag| try expectFiltered(arena, tmp.dir, base, whole[1], &rules, flag, &.{ "s1.w", "s2.a" });
    }
}

test "a rule run alone reports the place it reports with its whole deck, on a layer drawn in slanted pieces" {
    // Oracle: metamorphic, the whole deck's run. Its first rule has `pieces`
    // merged, a rectangle, before the booleans read it; without that rule
    // they read its two slanted halves, whose cuts move a ring's first
    // vertex, where `forbidden` reports.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const top: gds.Structure = .{ .name = "top", .rects = &.{
        .{ 2, 0, .{ 0, 0, 10, 10 } },
        .{ 3, 0, .{ 0, 200, 10, 210 } },
        .{ 3, 0, .{ 1000, 0, 1010, 10 } },
    }, .polys = &.{
        .{ 6, 0, &.{ .{ 0, 0 }, .{ 60, 0 }, .{ 40, 100 }, .{ 0, 100 } } },
        .{ 6, 0, &.{ .{ 40, 0 }, .{ 200, 0 }, .{ 200, 100 }, .{ 35, 100 } } },
    } };
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &.{top}, &bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data =
        \\grid 1nm
        \\layer p = gds(2, 0)
        \\layer q = gds(3, 0)
        \\layer pieces = gds(6, 0)
        \\layer first = pieces.interacting(q)
        \\layer left = pieces or q
        \\layer right = q or pieces
        \\layer cut = pieces not q
        \\layer three = q or pieces or p
        \\rule first area(first) >= 1nm2
        \\rule left forbidden(left)
        \\rule right forbidden(right)
        \\rule cut forbidden(cut)
        \\rule three forbidden(three)
        \\
    });
    const base = [_][]const u8{ "drc", "t.gds", "--deck", "t.deck" };
    const rules = [_][]const u8{ "first", "left", "right", "cut", "three" };
    const whole = try runIn(arena, tmp.dir, &base);
    try testing.expectEqual(10, (try block(arena, whole[1], "violations:")).len);
    for (rules) |rule| try expectFiltered(arena, tmp.dir, &base, whole[1], &rules, "--rule", &.{rule});
}

test "an ERC rule run alone reports the places it reports in its whole deck, on layers drawn in slanted pieces" {
    // Oracle: metamorphic, as above: the DRC rules `first` and `second` have
    // the pieces merged first, and a run of one ERC rule has neither. Each
    // rule reports at a first vertex of a derived shape: the wells, a net's
    // least shape, the pads, or a device's marker.
    const intent =
        \\{"domains":{"a":{"voltage_mv":1800}},"supplies":[{"net":"VSS","domain":"a","role":"ground"}]}
    ;
    const wells: gds.Structure = .{ .name = "top", .rects = &.{
        .{ 3, 0, .{ 0, 20, 10, 30 } },
        .{ 3, 0, .{ 1000, 20, 1010, 30 } },
        .{ 3, 0, .{ 1000, 2020, 1010, 2030 } },
        .{ 2, 0, .{ -50, 10, 1150, 40 } },
        .{ 4, 0, .{ 1050, -50, 1070, 150 } },
        .{ 7, 0, .{ 1100, 20, 1160, 50 } },
    }, .polys = &.{
        .{ 6, 0, &.{ .{ 0, 0 }, .{ 120, 0 }, .{ 100, 100 }, .{ 0, 100 } } },
        .{ 6, 0, &.{ .{ 100, 0 }, .{ 200, 0 }, .{ 200, 100 }, .{ 95, 100 } } },
        .{ 6, 0, &.{ .{ 1000, 0 }, .{ 1120, 0 }, .{ 1100, 100 }, .{ 1000, 100 } } },
        .{ 6, 0, &.{ .{ 1100, 0 }, .{ 1200, 0 }, .{ 1200, 100 }, .{ 1095, 100 } } },
        .{ 6, 0, &.{ .{ 1000, 2000 }, .{ 1120, 2000 }, .{ 1100, 2100 }, .{ 1000, 2100 } } },
        .{ 6, 0, &.{ .{ 1100, 2000 }, .{ 1200, 2000 }, .{ 1200, 2100 }, .{ 1095, 2100 } } },
    }, .texts = &.{.{ 8, 0, -40, 20, "VSS" }} };
    const wells_deck =
        \\grid 1nm
        \\layer p = gds(2, 0)
        \\layer q = gds(3, 0)
        \\layer gate = gds(4, 0)
        \\layer tag = gds(7, 0)
        \\layer pieces = gds(6, 0)
        \\layer txt = gds(8, 0)
        \\layer first = pieces.interacting(q)
        \\layer well = pieces or q
        \\connect conductors [well, p]
        \\connect label txt names p
        \\connect via q [well, p]
        \\rule first area(first) >= 1nm2
        \\rule floating floating_well(well, tag)
        \\rule pin unconnected_pin(well)
        \\rule bias guard_ring_bias(well; power: true)
        \\rule area tie_area(well, q, gate; min_ratio: 100%)
        \\rule ring guard_ring(well, gate; max_space: 15um, min_width: none, pad: none, near: none, within: none, clear: none)
        \\rule tie missing_tie(well, p; max_distance: 1nm)
        \\rule tag mixed_tag(well, tag)
        \\rule parasitic esd_parasitic(p, well; min_spacing: 2um)
        \\rule net measure(nets, where: not port, require: terminals > 0)
        \\
    ;
    // Two pads and a ground strip, a diode from each pad to it.
    const pads: gds.Structure = .{ .name = "top", .rects = &.{
        .{ 3, 0, .{ 100, 20, 110, 30 } },
        .{ 3, 0, .{ 100, -5980, 110, -5970 } },
        .{ 2, 0, .{ 0, -3000, 20000, -2000 } },
        .{ 12, 0, .{ 18950, -3500, 18960, -3490 } },
        .{ 12, 0, .{ 18950, -1500, 18960, -1490 } },
    }, .polys = &.{
        .{ 6, 0, &.{ .{ 0, 0 }, .{ 10020, 0 }, .{ 10000, 1000 }, .{ 0, 1000 } } },
        .{ 6, 0, &.{ .{ 10000, 0 }, .{ 20000, 0 }, .{ 20000, 1000 }, .{ 9995, 1000 } } },
        .{ 6, 0, &.{ .{ 0, -6000 }, .{ 10020, -6000 }, .{ 10000, -5000 }, .{ 0, -5000 } } },
        .{ 6, 0, &.{ .{ 10000, -6000 }, .{ 20000, -6000 }, .{ 20000, -5000 }, .{ 9995, -5000 } } },
        .{ 9, 0, &.{ .{ 18900, -2100 }, .{ 19020, -2100 }, .{ 19000, 100 }, .{ 18900, 100 } } },
        .{ 9, 0, &.{ .{ 19000, -2100 }, .{ 19100, -2100 }, .{ 19100, 100 }, .{ 18995, 100 } } },
        .{ 9, 0, &.{ .{ 18900, -5100 }, .{ 19020, -5100 }, .{ 19000, -2900 }, .{ 18900, -2900 } } },
        .{ 9, 0, &.{ .{ 19000, -5100 }, .{ 19100, -5100 }, .{ 19100, -2900 }, .{ 18995, -2900 } } },
    }, .texts = &.{ .{ 1, 0, 200, 500, "PAD" }, .{ 1, 0, 200, -5500, "PAD2" }, .{ 1, 0, 200, -2500, "VSS" } } };
    const pads_deck =
        \\grid 1nm
        \\layer p = gds(2, 0)
        \\layer q = gds(3, 0)
        \\layer r = gds(12, 0)
        \\layer pieces = gds(6, 0)
        \\layer marks = gds(9, 0)
        \\layer txt = gds(1, 0)
        \\layer none = gds(11, 0)
        \\layer first = pieces.interacting(q)
        \\layer second = marks.interacting(r)
        \\layer pad = pieces or q
        \\layer mark = marks or r
        \\connect conductors [pad, p]
        \\connect touch_within_layer
        \\connect label txt names pad
        \\connect label txt names p
        \\device diode mark model "down" terminals [p, pad]
        \\device diode none model "other" terminals [p, pad]
        \\pex pad thickness 100nm height 500nm sheet 0.0625ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
        \\pex p thickness 100nm height 100nm sheet 0.125ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
        \\rule first area(first) >= 1nm2
        \\rule second area(second) >= 1nm2
        \\rule path esd_path(pad; clamps: ["down"], current: 1000mA, clamp_resistance: 1ohm, max_resistance: 100mohm, clamp_it2: none, max_density: none, max_current_per_cut: none, max_voltage: none, min_width: none, clamp_voltage: none)
        \\rule clamp esd_clamp_resistance(pad; clamps: ["down"], max_resistance: 100mohm)
        \\rule pair esd_pin_pair(pad; clamps: ["down"], current: 1.33A, clamp_resistance: 1ohm, max_resistance: 1mohm)
        \\rule bare esd_topological(pad; clamps: ["other"])
        \\rule device measure(devices("down"), require: power_terminals > 5)
        \\
    ;
    const well_rules = [_][]const u8{ "first", "floating", "pin", "bias", "area", "ring", "tie", "tag", "parasitic", "net" };
    const pad_rules = [_][]const u8{ "first", "second", "path", "clamp", "pair", "bare", "device" };
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.json", .data = intent });
    const Case = struct { gds.Structure, []const u8, []const []const u8 };
    for ([_]Case{ .{ wells, wells_deck, &well_rules }, .{ pads, pads_deck, &pad_rules } }) |case| {
        var bytes: std.ArrayList(u8) = .empty;
        try gds.writeLibrary(arena, &.{case[0]}, &bytes);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = case[1] });
        const base = [_][]const u8{ "all", "t.gds", "--deck", "t.deck", "--intent", "t.json" };
        const whole = try runIn(arena, tmp.dir, &base);
        const found = try block(arena, whole[1], "violations:");
        for (case[2]) |rule| {
            errdefer std.debug.print("rule {s}\n", .{rule});
            var n: u32 = 0;
            for (found) |line| n += @intFromBool(std.mem.eql(u8, violationRule(line), rule));
            try testing.expectEqual(!std.mem.eql(u8, rule, "first") and !std.mem.eql(u8, rule, "second"), n > 0);
            try expectFiltered(arena, tmp.dir, &base, whole[1], case[2], "--rule", &.{rule});
        }
    }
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
    // no other; the exit code follows the errors it keeps. Every rule ran
    // whole, so the `rules:` lines and the clean count are the whole run's,
    // and the summary counts the injected defects outside the window, in
    // text and in JSON.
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
        const whole_runs = try block(arena, full[1], "rules:");
        const clean_at = std.mem.indexOf(u8, full[1], " rules clean\n").?;
        const clean_line = full[1][std.mem.lastIndexOfScalar(u8, full[1][0..clean_at], '\n').? + 1 .. clean_at];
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
            const runs = try block(arena, ran[1], "rules:");
            try testing.expectEqual(whole_runs.len, runs.len);
            for (whole_runs, runs) |x, y| try testing.expectEqualStrings(x, y);
            try testing.expect(std.mem.indexOf(u8, ran[1], try std.fmt.allocPrint(arena, "\n{s} rules clean\n", .{clean_line})) != null);
            const outside = s.box.len - want.len;
            try testing.expect(std.mem.indexOf(u8, ran[1], try std.fmt.allocPrint(arena, "\n  {d} violations outside the area, not listed; every rule ran on the whole layout\n", .{outside})) != null);
            const json = try runIn(arena, tmp.dir, &.{ "drc", "s.gds", "--deck", "s.deck", "--area", area, "--format", "json" });
            const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena, json[1], .{});
            const summary = parsed.object.get("summary").?.object;
            try testing.expectEqual(@as(i64, @intCast(outside)), summary.get("violations_outside_area").?.integer);
            try testing.expectEqual(@as(i64, @intCast(want.len)), summary.get("violations").?.integer);
            empty_windows += @intFromBool(want.len == 0);
        }
        try testing.expectEqual(1, empty_windows);
    }
}

test "--area withdraws a waived finding outside the window as it does any other" {
    // Oracle: construction. Three 100 nm strips fail a 140 nm width rule,
    // at x = 0, 5 and 10 um; a waiver shape covers the first two. The whole
    // run lists one violation and two waived; a window around the first
    // strip keeps that strip's waived line, byte for byte, and no other
    // line: the second strip's waiver is as far outside as the third
    // strip's violation, which the summary counts.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const top: gds.Structure = .{ .name = "top", .rects = &.{
        .{ 68, 20, .{ 0, 0, 100, 1000 } },
        .{ 68, 20, .{ 5000, 0, 5100, 1000 } },
        .{ 68, 20, .{ 10000, 0, 10100, 1000 } },
        .{ 255, 1, .{ 0, 0, 100, 1000 } },
        .{ 255, 1, .{ 5000, 0, 5100, 1000 } },
    } };
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &.{top}, &bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "w.gds", .data = bytes.items });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "w.deck", .data = "grid 1nm\nlayer met1 = gds(68, 20)\nlayer waive_m1 = gds(255, 1)\nrule m1.w width(met1) >= 140nm\nwaive m1.w waive_m1\n" });
    const full = try runIn(arena, tmp.dir, &.{ "drc", "w.gds", "--deck", "w.deck" });
    try testing.expectEqualStrings("", full[2]);
    try testing.expectEqual(1, (try block(arena, full[1], "violations:")).len);
    const waived = try block(arena, full[1], "waived:");
    try testing.expectEqual(2, waived.len);
    const ran = try runIn(arena, tmp.dir, &.{ "drc", "w.gds", "--deck", "w.deck", "--area", "0,0,1,1" });
    try testing.expectEqualStrings("", ran[2]);
    try testing.expectEqual(0, ran[0]);
    try testing.expectEqual(0, (try block(arena, ran[1], "violations:")).len);
    const kept = try block(arena, ran[1], "waived:");
    try testing.expectEqual(1, kept.len);
    try testing.expectEqualStrings(waived[0], kept[0]);
    try testing.expect(std.mem.indexOf(u8, ran[1], "\n  1 violations outside the area, not listed; every rule ran on the whole layout\n") != null);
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
