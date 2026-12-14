//! Bump-to-bump point-to-point resistance and current density
//! (`esd_bump_p2p`, catalog ERC-C7, report E15) on `pad` bumps joined to
//! `met1` bars of `ported_common.esd_process` by one `padv` cut each:
//! closed forms on a straight bar and on two parallel bars, reciprocity
//! under a mirror (the grounded bump changes ends), the segment and cut
//! currents of the worst pair, a translated copy of a net reusing the first
//! one's solve with the same values, and the deck contract.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const ingest = @import("ingest");
const check = @import("check");
const geom = @import("geom");
const fixture = @import("fixture.zig");
const Layout = fixture.Layout;
const common = @import("ported_common.zig");
const bumps = check.erc.esd.bumps;
const gpa = testing.allocator;

/// The bumps' x centres on a bar from 0 to 20 µm.
const bump_x = [3]i64{ 2000, 10_000, 18_000 };

/// A `pad` cut's resistance and `met1`'s sheet, `esd_process`'s `pex`
/// lines; every bar 1 µm wide, so a micrometre of bar is 0.125 Ω.
const cut_ohms: f64 = 0.25;
const bar_ohms_per_um: f64 = 0.125;
const pad_sheet: f64 = 0.0625;

// ---- private ----

/// A `met1` bar from x 0 to 20 µm at height `y`, labelled `name`, with a
/// 1 µm square `pad` bump over it at each of `xs`, joined by one 200 nm
/// `padv` cut under its centre.
fn bar(l: *Layout, arena: Allocator, y: i64, name: []const u8, xs: []const i64) !void {
    try l.rect(arena, "met1", 0, y, 20_000, y + 1000);
    try l.label(arena, "m1txt", 100, y + 500, name);
    for (xs) |x| {
        try l.rect(arena, "pad", x - 500, y, x + 500, y + 1000);
        try l.rect(arena, "padv", x - 100, y + 400, x + 100, y + 600);
    }
}

fn fixtureOf(arena: Allocator, name: []const u8, layout: Layout, rows: []const u8) !fixture.Fixture {
    return .{ .name = name, .deck = try std.mem.concat(arena, u8, &.{ common.esd_process, rows }), .layout = layout, .intent = null, .expect = &.{} };
}

/// The findings of row `id` whose measured kind is `kind`.
fn of(arena: Allocator, ran: fixture.Ran, id: []const u8, kind: check.report.Kind) ![]const fixture.Found {
    var out: std.ArrayList(fixture.Found) = .empty;
    for (ran.findings) |f| if (std.mem.eql(u8, f.id, id) and f.measured.kind == kind) try out.append(arena, f);
    return out.items;
}

/// The resistance finding at `xy`, Ω; fails when there is none.
fn ohmsAt(found: []const fixture.Found, xy: [2]i64, other: usize) !f64 {
    var hits: usize = 0;
    for (found) |f| if (f.at[0] == xy[0] and f.at[1] == xy[1]) {
        if (hits == other) return f.measured.float();
        hits += 1;
    };
    return error.TestNoFinding;
}

test "a straight bar: each bump pair reads its two cuts and the bar between them" {
    // Oracle: closed form. Bumps at 2, 10 and 18 µm on a 1 µm bar of
    // 0.125 Ω/sq, each through one 0.25 Ω cut at its centre: R = 0.25 +
    // 0.125 Δx + 0.25, so 1.5, 2.5 and 1.5 Ω. With 100 mA forced between
    // two bumps, the bar between them carries all of it and each cut on
    // the path too: both bar segments and all three cuts carry 100 mA in
    // their worst pair, against 50 mA/µm × 1 µm and 80 mA per cut.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var l: Layout = .{};
    try bar(&l, arena, 0, "VSS", &bump_x);
    const f = try fixtureOf(arena, "erc/esd_bumps/bar", l,
        \\rule all esd_bump_p2p(pad; nets: ["VSS"], current: 100mA, max_resistance: 0.1ohm, max_density: none, max_current_per_cut: none)
        \\rule cd esd_bump_p2p(pad; nets: ["VSS"], current: 100mA, max_resistance: 2ohm, max_density: 50mA/um, max_current_per_cut: 80mA)
        \\rule other esd_bump_p2p(pad; nets: ["VDD"], current: 100mA, max_resistance: 0.1ohm, max_density: none, max_current_per_cut: none)
        \\
    );
    const ran = try fixture.run(arena, &f);
    for (ran.rows) |r| try testing.expectEqual(check.report.Outcome.ran, r.outcome);
    try testing.expectEqual(@as(u64, 3), ran.rows[0].examined);
    try testing.expectEqual(@as(u64, 0), ran.rows[2].examined);
    const all = try of(arena, ran, "all", .resistance);
    try testing.expectEqual(@as(usize, 3), all.len);
    const r_near = 2 * cut_ohms + bar_ohms_per_um * 8;
    const r_far = 2 * cut_ohms + bar_ohms_per_um * 16;
    try testing.expectApproxEqRel(r_near, try ohmsAt(all, .{ 1500, 0 }, 0), 1e-12);
    try testing.expectApproxEqRel(r_far, try ohmsAt(all, .{ 1500, 0 }, 1), 1e-12);
    try testing.expectApproxEqRel(r_near, try ohmsAt(all, .{ 9500, 0 }, 0), 1e-12);
    // Only the far pair passes 2 Ω; five carriers pass their ratings.
    const cd_r = try of(arena, ran, "cd", .resistance);
    try testing.expectEqual(@as(usize, 1), cd_r.len);
    try testing.expectApproxEqRel(r_far, cd_r[0].measured.float(), 1e-12);
    const cd_i = try of(arena, ran, "cd", .current);
    var metal: usize = 0;
    var cuts: usize = 0;
    for (cd_i) |c| {
        try testing.expectApproxEqRel(@as(f64, 100_000), c.measured.float(), 1e-12);
        if (std.mem.eql(u8, c.layer, "met1")) metal += 1;
        if (std.mem.eql(u8, c.layer, "padv")) cuts += 1;
    }
    try testing.expectEqual(@as(usize, 2), metal);
    try testing.expectEqual(@as(usize, 3), cuts);
    try testing.expectEqual(@as(usize, 5), cd_i.len);
}

test "two parallel bars halve the path between two bumps, and carry half the current each" {
    // Oracle: closed form. Two 1 µm bars 16 µm apart joined at x = 2 and
    // 18 µm by a 1 × 3 µm `pad` bump each, one cut onto each bar. Each
    // branch: 1 µm of pad (0.0625 Ω) from the bump's centre to a cut, the
    // cut (0.25 Ω), 16 µm of bar (2 Ω), the cut and the pad again: 2.625
    // Ω; two in parallel, 1.3125 Ω. 100 mA splits evenly: 50 mA per bar,
    // under 60 mA/µm, so nothing is overloaded.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var l: Layout = .{};
    for ([_]i64{ 0, 2000 }) |y| try l.rect(arena, "met1", 0, y, 20_000, y + 1000);
    try l.label(arena, "m1txt", 100, 500, "VSS");
    for ([_]i64{ 2000, 18_000 }) |x| {
        try l.rect(arena, "pad", x - 500, 0, x + 500, 3000);
        for ([_]i64{ 500, 2500 }) |y| try l.rect(arena, "padv", x - 100, y - 100, x + 100, y + 100);
    }
    const f = try fixtureOf(arena, "erc/esd_bumps/parallel", l,
        \\rule par esd_bump_p2p(pad; nets: ["VSS"], current: 100mA, max_resistance: 0.1ohm, max_density: 60mA/um, max_current_per_cut: none)
        \\
    );
    const ran = try fixture.run(arena, &f);
    const found = try of(arena, ran, "par", .resistance);
    try testing.expectEqual(@as(usize, 1), found.len);
    const branch = 2 * pad_sheet + 2 * cut_ohms + bar_ohms_per_um * 16;
    try testing.expectApproxEqRel(branch / 2, found[0].measured.float(), 1e-12);
    try testing.expectEqual(@as(usize, 0), (try of(arena, ran, "par", .current)).len);
}

test "reciprocity: mirrored, the bar grounds its other end bump and reads the same pairs" {
    // Oracle: metamorphic relation (reciprocity, R(a, b) = R(b, a)). The
    // engine grounds the first bump in store order and injects into the
    // others; mirroring the bar in x reverses which end that is, so each
    // pair's value comes from different transfer resistances. Every pair
    // must read the same, to 1e-12, at its mirrored marker.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var l: Layout = .{};
    // Unequal gaps, so the pairs are told apart by value.
    try bar(&l, arena, 0, "VSS", &.{ 1000, 4000, 15_000 });
    const rows =
        \\rule all esd_bump_p2p(pad; nets: ["VSS"], current: 100mA, max_resistance: 0.1ohm, max_density: none, max_current_per_cut: none)
        \\
    ;
    const f = try fixtureOf(arena, "erc/esd_bumps/mirror", l, rows);
    const m = try fixtureOf(arena, "erc/esd_bumps/mirrored", try l.transformed(arena, .{ .turns = 0, .mirror = true }, 0, 0), rows);
    const a = try of(arena, try fixture.run(arena, &f), "all", .resistance);
    const b = try of(arena, try fixture.run(arena, &m), "all", .resistance);
    try testing.expectEqual(@as(usize, 3), a.len);
    try testing.expectEqual(@as(usize, 3), b.len);
    var want: [3]f64 = undefined;
    var got: [3]f64 = undefined;
    for (a, &want) |x, *w| w.* = x.measured.float();
    for (b, &got) |x, *g| g.* = x.measured.float();
    std.mem.sortUnstable(f64, &want, {}, std.sort.asc(f64));
    std.mem.sortUnstable(f64, &got, {}, std.sort.asc(f64));
    for (want, got) |w, g| try testing.expectApproxEqRel(w, g, 1e-12);
    try testing.expectApproxEqRel(2 * cut_ohms + bar_ohms_per_um * 3, want[0], 1e-12);
}

test "a translated copy of a bump net reuses the first net's solve and reports the same values" {
    // Oracle: law (translation invariance) and construct-from-answer: two
    // copies of the bar 10 µm apart, both labelled ESD, are two nets of
    // one row. The second's network is the first's moved, so `solveNet`
    // must keep one analysis for both (the reuse count is observable), and
    // the report's values must be the first net's, bit for bit, at markers
    // 10 µm up. A third copy with one bump moved is solved afresh.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var l: Layout = .{};
    try bar(&l, arena, 0, "ESD", &bump_x);
    try bar(&l, arena, 10_000, "ESD", &bump_x);
    try bar(&l, arena, 20_000, "ESD", &.{ 2000, 10_000, 17_000 });
    const f = try fixtureOf(arena, "erc/esd_bumps/cells", l,
        \\rule cells esd_bump_p2p(pad; nets: ["ESD"], current: 100mA, max_resistance: 0.1ohm, max_density: 50mA/um, max_current_per_cut: none)
        \\
    );
    const ran = try fixture.run(arena, &f);
    try testing.expectEqual(@as(u64, 9), ran.rows[0].examined);
    for (ran.findings) |x| if (x.at[1] < 10_000) {
        var twins: usize = 0;
        for (ran.findings) |y| if (y.at[0] == x.at[0] and y.at[1] == x.at[1] + 10_000 and y.measured.kind == x.measured.kind and y.measured.raw == x.measured.raw) {
            twins += 1;
        };
        try testing.expect(twins >= 1);
    };
    // The reuse itself, through the per-net entry the rule calls.
    var built: fixture.Built = .{};
    defer built.deinit();
    try fixture.build(arena, &f, &built);
    var work: bumps.Work = .{};
    defer work.deinit(gpa);
    var reuse: bumps.Reuse = .{};
    defer reuse.deinit(gpa);
    const nets = built.ports.netsOf(built.strings.get("ESD").?);
    try testing.expectEqual(@as(usize, 3), nets.len);
    const pad = built.cd.deck.layers.id(&built.strings, "pad").?;
    for (nets, [_]usize{ 1, 1, 2 }) |net, entries| {
        var on: std.ArrayList(geom.PolyId) = .empty;
        for (built.nets.polysOf(net)) |q| if (built.store.polyLayer(q) == pad) try on.append(arena, q);
        _ = (try bumps.solveNet(gpa, built.design(), built.process(), net, on.items, .{ .raw = 100_000 }, &work, &reuse)) orelse return error.TestRefused;
        try testing.expectEqual(entries, reuse.entries.items.len);
    }
}

test "a bump P2P row bounding nothing, or naming no net, is a deck error" {
    // Oracle: the kind's contract (validate/window.zig): a net named, the
    // current positive, at least one limit, each positive.
    const bad = [_][2][]const u8{
        .{ "rule b esd_bump_p2p(pad; nets: [\"VSS\"], current: 1A, max_resistance: none, max_density: none, max_current_per_cut: none)\n", "max_resistance" },
        .{ "rule b esd_bump_p2p(pad; nets: none, current: 1A, max_resistance: 1ohm, max_density: none, max_current_per_cut: none)\n", "net" },
        .{ "rule b esd_bump_p2p(pad; nets: [\"VSS\"], current: 0A, max_resistance: 1ohm, max_density: none, max_current_per_cut: none)\n", "current" },
    };
    for (bad) |case| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var strings: geom.StrTable = .empty;
        defer strings.deinit(gpa);
        const text = try std.mem.concat(arena.allocator(), u8, &.{ common.esd_process, case[0] });
        var idiag: ingest.deck.Diag = .{};
        const d = ingest.deck.parseDeck(arena.allocator(), gpa, text, @import("common.zig").manufacturingGrid(), &strings, &idiag) catch {
            // `none` where the kind needs names is the parser's refusal.
            try testing.expect(std.mem.indexOf(u8, case[1], "net") != null);
            continue;
        };
        var diag: check.drc.params.Diagnostic = .{};
        if (check.erc.fromDeck(gpa, &d, &strings, &diag)) |accepted| {
            var rs = accepted;
            rs.deinit(gpa);
            return error.TestExpectedError;
        } else |_| {}
        try testing.expectEqualStrings(case[1], diag.param);
    }
}
