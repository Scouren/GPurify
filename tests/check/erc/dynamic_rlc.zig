//! Dynamic IR drop on the RLC walk (catalog ERC-E11, reports E22 and
//! E23): the grid posed with feeds, package and wires
//! (power/package.zig), its loads' pulses (power/switching.zig) and the
//! walk's reports (power/dynamic.zig), held to the RC walk
//! (power/transient.zig) as a reference, to closed forms, to hand-worked
//! charges and to two metamorphic relations.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const check = @import("check");
const common = @import("common.zig");
const gpa = common.gpa;
const erc = check.erc;
const power = erc.power;
const PowerGrid = power.grid.PowerGrid;
const PowerSolution = power.grid.PowerSolution;
const Posed = power.package.Posed;
const Package = power.package.Package;
const Response = power.dynamic.Response;
const Activity = power.switching.Activity;
const Allocator = std.mem.Allocator;
const fixture = @import("fixture.zig");
const Fixture = fixture.Fixture;
const rails = @import("exhaustive_rails.zig");
const pc = @import("ported_circuit.zig");

/// A rail of `n` nodes 2 Ω apart on net 0 (nominal 1800 mV), fed at node 0
/// at its default point, each node drawing `load` µA; solved.
const Rail = struct {
    grid: PowerGrid = .{},
    solution: PowerSolution = .{},

    fn init(n: u32, load: f64) !Rail {
        var r: Rail = .{};
        for (0..n) |k| try r.grid.pushNode(gpa, .{ .net = @fromBackingInt(0), .at = .{ .x = @intCast(k * 1000), .y = 0 }, .poly = @fromBackingInt(0), .layer = @fromBackingInt(0), .nominal = .{ .raw = 1800.0 }, .load = .{ .raw = load } });
        for (1..n) |k| try r.grid.pushEdge(gpa, .{ .from = @intCast(k - 1), .to = @intCast(k), .ohms = 2.0, .width = 100, .length = 1000, .layer = @fromBackingInt(0), .kind = .metal });
        try r.grid.source_node.append(gpa, 0);
        try r.grid.source_voltage.append(gpa, .{ .raw = 1800.0 });
        var scratch: power.solve.SolveScratch = .{};
        defer scratch.deinit(gpa);
        var diag: power.grid.PowerDiag = .{};
        try power.solve.solveInto(gpa, &r.grid, &scratch, &r.solution, &diag);
        return r;
    }

    fn deinit(r: *Rail) void {
        r.grid.deinit(gpa);
        r.solution.deinit(gpa);
    }
};

// ---- private ----

/// Poses `rail` with `package` and `decap`, adds a triangle of `base` ps
/// and `peak` µA at each node in `at` starting at `start`, and walks
/// `window` ps.
fn walkRail(rail: *const Rail, package: Package, decap: []const f64, at: []const u32, start: []const f64, base: f64, peak: f64, window: f64, out: *Response) !void {
    var posed: Posed = .{};
    defer posed.deinit(gpa);
    var diag: power.grid.PowerDiag = .{};
    try power.package.poseInto(gpa, &rail.grid, &rail.solution, package, decap, &posed, &diag);
    for (at, start) |node, s| try posed.addPulse(gpa, node, s, base / 2.0, 0.0, base / 2.0, peak);
    try posed.indexPulses(gpa);
    var walk: power.rlc.Walk = .{};
    defer walk.deinit(gpa);
    try power.dynamic.respondInto(gpa, &rail.grid, &rail.solution, &posed, window, &.{}, &walk, out);
}

/// The 20 µm met1 rail of exhaustive_ir.zig (fed at 10 µm), one 1 mA load
/// at 18 µm, 1 Ω from the feed; its row `rule` under `dynamic` intent
/// switching a quarter of 1000 ps cycles as 100 ps pulses with no decap
/// (an 80 mA peak), the limit a part in a million either side of `total`.
fn railCases(arena: Allocator, out: *std.ArrayList(Fixture), name: []const u8, rule: []const u8, total: f64) !void {
    var layout: fixture.Layout = .{};
    try rails.rail(&layout, arena, "VDD", 20_000, 0, 1000, &.{18_000});
    for ([_]f64{ 1.0 - 1e-6, 1.0 + 1e-6 }) |factor| {
        const limit = total * factor;
        const limits = try std.fmt.allocPrint(arena, "{{\"net\":\"VDD\",\"budget_current_ua\":1000,\"dynamic\":{{\"max_drop_mv\":{d},\"toggle_rate\":0.25,\"clock_period_ps\":1000,\"rise_time_ps\":100,\"decap_pf\":0}}}}", .{limit});
        try out.append(arena, .{
            .name = try std.fmt.allocPrint(arena, "erc/dynamic_ir_drop/rlc/{s}/{s}", .{ name, pc.side(limit, total) }),
            .deck = try rails.railDeck(arena, rule),
            .layout = layout,
            .intent = try rails.intent(arena, &.{.{ "VDD", "power" }}, limits),
            .expect = try rails.claim(arena, "dir", if (limit < total) &.{rails.at(pc.millivolts(total), 18_000, 500)} else &.{}),
        });
    }
}

/// The deck's RLC rows on the one-load rail (`railCases`), worked by hand.
fn rlcRows(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    // No RLC parameter: the RC walk, 1 mV static and 80 mV at the peak.
    try railCases(arena, out, "rc", "rule dir dynamic_ir_drop()", 81.0);
    // A 1 Ω package doubles the resistance every current crosses: its DC
    // shift 1 mV and 80 mV more at the peak.
    try railCases(arena, out, "package", "rule dir dynamic_ir_drop(; package_resistance: 1ohm)", 162.0);
    // 10 pH at the feed with no capacitance carries the load exactly:
    // L dI/dt = 0.01 nH × 80 mA / 50 ps = 16 mV on the rise, whose last
    // step is the peak's.
    try railCases(arena, out, "feed", "rule dir dynamic_ir_drop(; feed_inductance: 10pH)", 97.0);
}

// ---- tests ----

// Oracle: closed form, worked by hand (`rlcRows`): 81 mV for the RC row, 162
// mV behind a 1 Ω package, 97 mV behind 10 pH of feed; each limit a part in
// a million either side.
test "the deck's RLC parameters add the package's and the feed's drops" {
    try rails.checkGroup(rlcRows);
}

test "an RLC row out of step is a deck error" {
    // Oracle: the kind's contract (build_stage.zig): one inductance per
    // named feed, one per wire layer, a package capacitance only behind a
    // package resistance or inductance.
    const bad = [_][2][]const u8{
        .{ "dynamic_ir_drop(; feeds: [\"a\", \"b\"], feed_inductances: [1nH])", "as many values" },
        .{ "dynamic_ir_drop(met1; wire_inductance: [1pH/um, 2pH/um])", "one value per layer" },
        .{ "dynamic_ir_drop(; package_capacitance: 10pF)", "needs `package_resistance`" },
    };
    for (bad) |case| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var strings: geom.StrTable = .empty;
        defer strings.deinit(gpa);
        const text = try rails.railDeck(arena.allocator(), try std.fmt.allocPrint(arena.allocator(), "rule t {s}", .{case[0]}));
        var idiag: ingest.deck.Diag = .{};
        const d = try ingest.deck.parseDeck(arena.allocator(), gpa, text, common.manufacturingGrid(), &strings, &idiag);
        var diag: check.drc.params.Diagnostic = .{};
        try testing.expectError(error.BadTable, check.erc.fromDeck(gpa, &d, &strings, &diag));
        if (std.mem.indexOf(u8, diag.why, case[1]) == null) {
            std.debug.print("{s}: {s}\n", .{ case[0], diag.why });
            return error.TestWrongReason;
        }
    }
}

test "with no inductance the RLC walk reads the RC walk's worst drops" {
    // Oracle: reference implementation: the vectorless RC walk
    // (transient.zig: backward Euler too, but conjugate gradient on the
    // reduced grid, its own pulse arithmetic and its own stop), on the same
    // rail, decap and in-phase pulses; agreement to its CG tolerance.
    var rail = try Rail.init(6, 100.0);
    defer rail.deinit();
    const peak = [_]f64{ 0, 2000, 0, 3000, 1000, 4000 };
    const cap = [_]f64{ 0, 0.5, 0.2, 0, 1.0, 0.3 };
    var s: power.transient.Stimulus = .{ .window_ps = 400.0 };
    defer s.deinit(gpa);
    for (peak) |p| try s.node_peak.append(gpa, .{ .raw = p });
    try s.node_rise_ps.appendNTimes(gpa, 100.0, peak.len);
    try s.node_cap_pf.appendSlice(gpa, &cap);
    var scratch: power.solve.SolveScratch = .{};
    defer scratch.deinit(gpa);
    var old: std.ArrayList(check.report.Millivolts) = .empty;
    defer old.deinit(gpa);
    var diag: power.grid.PowerDiag = .{};
    try power.transient.transientInto(gpa, &rail.grid, &s, &scratch, &old, &diag);
    var posed: Posed = .{};
    defer posed.deinit(gpa);
    try power.package.poseInto(gpa, &rail.grid, &rail.solution, .{}, &cap, &posed, &diag);
    for (peak, 0..) |p, node| if (p != 0) try posed.addPulse(gpa, @intCast(node), 0, 50, 0, 50, p);
    try posed.indexPulses(gpa);
    var walk: power.rlc.Walk = .{};
    defer walk.deinit(gpa);
    var got: Response = .{};
    defer got.deinit(gpa);
    try power.dynamic.respondInto(gpa, &rail.grid, &rail.solution, &posed, 400.0, &.{}, &walk, &got);
    try testing.expect(old.items[5].raw > 1.0);
    for (old.items, got.node_worst_mv.items, rail.solution.node_drop.items) |o, n, static| {
        try testing.expectApproxEqAbs(o.raw, n - static.raw, 1e-6 * old.items[5].raw);
    }
}

test "a feed inductance drops L di/dt and its report gives the peak current and slew" {
    // Oracle: closed form: one node, its own default feed behind 0.5 nH,
    // no decap, a 1 mA triangle 100 ps wide: the inductor carries the load,
    // so the drop is L dI/dt = 0.5 nH × 20 µA/ps = 10 mV on the rise (the
    // static drop is zero at a feed), the feed's peak current is the static
    // 100 µA plus 1000 µA at 50 ps, and its steepest change ±20 µA/ps.
    var rail = try Rail.init(1, 100.0);
    defer rail.deinit();
    var got: Response = .{};
    defer got.deinit(gpa);
    try walkRail(&rail, .{ .feed_nh = 0.5 }, &.{0}, &.{0}, &.{0}, 100.0, 1000.0, 200.0, &got);
    try testing.expectApproxEqAbs(10.0, got.node_worst_mv.items[0], 1e-9);
    try testing.expectApproxEqAbs(1100.0, got.feed_peak_ua.items[0], 1e-9);
    try testing.expectApproxEqAbs(50.0, got.feed_peak_ps.items[0], 1e-9);
    try testing.expectApproxEqAbs(20.0, got.feed_slew.items[0], 1e-9);
}

test "a package resistance shifts every drop by R times the net's DC current" {
    // Oracle: closed form: six loads of 100 µA return through one 0.25 Ω
    // package, 0.25 × 600 µA = 0.15 mV on top of each static drop; nothing
    // switches, so the walk adds nothing.
    var rail = try Rail.init(6, 100.0);
    defer rail.deinit();
    var got: Response = .{};
    defer got.deinit(gpa);
    try walkRail(&rail, .{ .package_ohms = 0.25, .package_nh = 1.0, .package_pf = 10.0 }, &.{ 1, 1, 1, 1, 1, 1 }, &.{}, &.{}, 100.0, 0.0, 300.0, &got);
    for (got.node_worst_mv.items, rail.solution.node_drop.items) |n, static| try testing.expectApproxEqAbs(static.raw + 0.15, n, 1e-9);
}

test "loads switched apart drop no more than in phase; doubled loads drop twice as far" {
    // Oracle: metamorphic: an RC grid's response to a pulse is never
    // negative, so the worst of two loads switched apart is at most the
    // worst of the same two in phase (and here strictly less); and the walk
    // is linear, so loads times two give dynamic drops times two.
    var rail = try Rail.init(4, 0.0);
    defer rail.deinit();
    const decap = [_]f64{ 0, 0.1, 0.1, 0.2 };
    var phase: Response = .{};
    defer phase.deinit(gpa);
    var apart: Response = .{};
    defer apart.deinit(gpa);
    var double: Response = .{};
    defer double.deinit(gpa);
    try walkRail(&rail, .{}, &decap, &.{ 3, 2 }, &.{ 0, 0 }, 100.0, 2000.0, 1000.0, &phase);
    try walkRail(&rail, .{}, &decap, &.{ 3, 2 }, &.{ 0, 400 }, 100.0, 2000.0, 1000.0, &apart);
    try walkRail(&rail, .{}, &decap, &.{ 3, 2 }, &.{ 0, 0 }, 100.0, 4000.0, 1000.0, &double);
    try testing.expect(apart.node_worst_mv.items[3] < phase.node_worst_mv.items[3]);
    for (phase.node_worst_mv.items, double.node_worst_mv.items) |p, d| try testing.expectApproxEqAbs(2.0 * p, d, 1e-9 * @max(1.0, @abs(d)));
}

test "a dump's toggles place one pulse each, carrying the charge worked by hand" {
    // Oracle: hand-worked: instance u1 draws 50 µA on a net switching a
    // quarter of its 1000 ps cycles with 100 ps rises: Q = 50 × 1000 / 0.25
    // = 200 000 µA·ps per toggle, a triangle peaking at 2Q/100 = 4000 µA;
    // toggles at 100 and 600 ps give two such pulses, and the window runs
    // to the dump's 900 ps end. With every instance toggling once at 0 the
    // pulses are the vectorless walk's, so the reports are the same bytes.
    var rail = try Rail.init(3, 0.0);
    defer rail.deinit();
    const inst = common.rule(901);
    try rail.grid.term_node.append(gpa, 2);
    try rail.grid.term_load.append(gpa, .{ .raw = 50.0 });
    try rail.grid.term_name.append(gpa, .{ .instance = inst, .terminal = common.rule(902) });
    var intent = try common.declaredSupplies(@fromBackingInt(0), @fromBackingInt(1), 1800.0);
    defer intent.deinit(gpa);
    try common.limitNet(&intent, @fromBackingInt(0), .{ .budget_current_ua = 50.0, .dynamic = .{ .max_drop = .{ .raw = 10.0 }, .toggle_rate = 0.25, .clock_period_ps = 1000.0, .rise_time_ps = 100.0, .decap_pf = 0.4 } });
    const toggled: Activity = .{ .instance = &.{inst}, .mode = &.{.toggles}, .start_ps = &.{0}, .width_ps = &.{0}, .toggle_start = &.{ 0, 2 }, .toggle_ps = &.{ 100, 600 }, .end_ps = 900.0 };
    var posed: Posed = .{};
    defer posed.deinit(gpa);
    var diag: power.grid.PowerDiag = .{};
    try power.package.poseInto(gpa, &rail.grid, &rail.solution, .{}, &.{ 0, 0, 0.4 }, &posed, &diag);
    const window = try power.switching.pulsesInto(gpa, &rail.grid, &intent, &toggled, &posed);
    try testing.expectEqual(@as(f64, 1000.0), window);
    try testing.expectEqualSlices(f64, &.{ 100, 600 }, posed.circuit.pulse_start.items);
    for (posed.circuit.pulse_peak.items, posed.circuit.pulse_rise.items, posed.circuit.pulse_fall.items) |p, rise, fall| {
        try testing.expectEqual(@as(f64, 4000.0), p);
        try testing.expectEqual(@as(f64, 200_000.0), p * (rise + fall) / 2.0);
    }
    // Every instance at 0 against the vectorless phase.
    var reports: [2]Response = .{ .{}, .{} };
    defer for (&reports) |*r| r.deinit(gpa);
    const at_zero: Activity = .{ .instance = &.{inst}, .mode = &.{.toggles}, .start_ps = &.{0}, .width_ps = &.{0}, .toggle_start = &.{ 0, 1 }, .toggle_ps = &.{0} };
    for ([2]?*const Activity{ null, &at_zero }, &reports) |activity, *out| {
        var p: Posed = .{};
        defer p.deinit(gpa);
        try power.package.poseInto(gpa, &rail.grid, &rail.solution, .{}, &.{ 0, 0, 0.4 }, &p, &diag);
        const w = try power.switching.pulsesInto(gpa, &rail.grid, &intent, activity, &p);
        var walk: power.rlc.Walk = .{};
        defer walk.deinit(gpa);
        try power.dynamic.respondInto(gpa, &rail.grid, &rail.solution, &p, w, &.{2}, &walk, out);
    }
    try testing.expect(reports[0].node_worst_mv.items[2] > 1.0);
    try testing.expectEqualSlices(f64, reports[0].node_worst_mv.items, reports[1].node_worst_mv.items);
    try testing.expectEqualSlices(f64, reports[0].wave.items, reports[1].wave.items);
}

test "a window places its instance's one pulse over the window" {
    // Oracle: hand-worked: a 300 ps window from 250 ps spreads the same
    // 200 000 µA·ps over 300 ps: a triangle peaking at 2Q/300 µA.
    var rail = try Rail.init(2, 0.0);
    defer rail.deinit();
    const inst = common.rule(903);
    try rail.grid.term_node.append(gpa, 1);
    try rail.grid.term_load.append(gpa, .{ .raw = 50.0 });
    try rail.grid.term_name.append(gpa, .{ .instance = inst, .terminal = common.rule(904) });
    var intent = try common.declaredSupplies(@fromBackingInt(0), @fromBackingInt(1), 1800.0);
    defer intent.deinit(gpa);
    try common.limitNet(&intent, @fromBackingInt(0), .{ .budget_current_ua = 50.0, .dynamic = .{ .max_drop = .{ .raw = 10.0 }, .toggle_rate = 0.25, .clock_period_ps = 1000.0, .rise_time_ps = 100.0, .decap_pf = 0.0 } });
    const windows: Activity = .{ .instance = &.{inst}, .mode = &.{.window}, .start_ps = &.{250}, .width_ps = &.{300} };
    var posed: Posed = .{};
    defer posed.deinit(gpa);
    var diag: power.grid.PowerDiag = .{};
    try power.package.poseInto(gpa, &rail.grid, &rail.solution, .{}, &.{ 0, 0 }, &posed, &diag);
    _ = try power.switching.pulsesInto(gpa, &rail.grid, &intent, &windows, &posed);
    try testing.expectEqualSlices(f64, &.{250}, posed.circuit.pulse_start.items);
    try testing.expectApproxEqRel(2.0 * 200_000.0 / 300.0, posed.circuit.pulse_peak.items[0], 1e-15);
    try testing.expectEqual(@as(f64, 150.0), posed.circuit.pulse_rise.items[0]);
}

test "a dump's scopes and a window table name the grid's instances; a name it lacks is refused by code" {
    // Oracle: spec example, worked by hand: in a 1 ps dump `u1` has two
    // variables, toggling at {100, 300} and {100, 200}, so it switches at
    // 100, 200 and 300 ps; `u2` toggles at 50 ps and also matches the
    // window glob `u*`, which the dump overrides; `u3` matches only the
    // glob: a window from 250 ps 300 ps wide. A top-scope variable has no
    // instance. A scope or a window row naming no load's instance is
    // refused with E4007 or E4008.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var rail = try Rail.init(3, 0.0);
    defer rail.deinit();
    for ([_][]const u8{ "u1", "u2", "u3" }, [_]u32{ 1, 2, 2 }) |name, node| {
        try rail.grid.term_node.append(gpa, node);
        try rail.grid.term_load.append(gpa, .{ .raw = 10.0 });
        try rail.grid.term_name.append(gpa, .{ .instance = try strings.intern(gpa, name), .terminal = try strings.intern(gpa, "vdd") });
    }
    _ = try strings.intern(gpa, "u4");
    const text =
        \\$timescale 1ps $end
        \\$scope module tb $end
        \\$var wire 1 ! clk $end
        \\$scope module u1 $end
        \\$var wire 1 a a $end
        \\$var wire 1 b b $end
        \\$upscope $end
        \\$scope module u2 $end
        \\$var wire 1 c c $end
        \\$upscope $end
        \\$upscope $end
        \\$enddefinitions $end
        \\#0
        \\$dumpvars 0! 0a 0b 0c $end
        \\#50
        \\1c 1!
        \\#100
        \\1a 1b 0!
        \\#200
        \\0b
        \\#300
        \\0a
        \\#400
        \\
    ;
    var vcd_diag: ingest.vcd.Diagnostic = .{};
    const dump = try ingest.vcd.parseDump(arena, text, &vcd_diag);
    var win_diag: ingest.windows.Diagnostic = .{};
    const windows = try ingest.windows.parseWindows(arena, "u* 250ps 300ps\n", &win_diag);
    var activity: Activity = .{};
    var unplaced: power.switching.Unplaced = .{};
    try power.switching.placeInto(arena, &strings, rail.grid.term_name.items, &dump, &windows, &activity, &unplaced);
    try testing.expectEqual(@as(usize, 3), activity.instance.len);
    for ([_][]const u8{ "u1", "u2", "u3" }, activity.instance) |name, id| try testing.expectEqualStrings(name, strings.resolve(id));
    try testing.expectEqualSlices(power.switching.Mode, &.{ .toggles, .toggles, .window }, activity.mode);
    try testing.expectEqualSlices(u32, &.{ 0, 3, 4, 4 }, activity.toggle_start);
    try testing.expectEqualSlices(f64, &.{ 100, 200, 300, 50 }, activity.toggle_ps);
    try testing.expectEqual(@as(f64, 250), activity.start_ps[2]);
    try testing.expectEqual(@as(f64, 300), activity.width_ps[2]);
    try testing.expectEqual(@as(f64, 400), activity.end_ps);
    const stray = try ingest.vcd.parseDump(arena, "$timescale 1ps $end $scope module tb $end $scope module u4 $end $var wire 1 ! o $end $upscope $end $upscope $end $enddefinitions $end #0 0! #10 1!", &vcd_diag);
    try testing.expectError(error.Unplaced, power.switching.placeInto(arena, &strings, rail.grid.term_name.items, &stray, null, &activity, &unplaced));
    try testing.expectEqualStrings("E4007", unplaced.code);
    try testing.expectEqualStrings("u4", unplaced.name);
    for ([_][]const u8{ "u4 0ps 10ps\n", "x* 0ps 10ps\n" }) |table| {
        const bad = try ingest.windows.parseWindows(arena, table, &win_diag);
        try testing.expectError(error.Unplaced, power.switching.placeInto(arena, &strings, rail.grid.term_name.items, null, &bad, &activity, &unplaced));
        try testing.expectEqualStrings("E4008", unplaced.code);
    }
}

test "a deck built in code states the RLC parameters as the deck text does" {
    // Oracle: round trip through the two front ends: the builder's
    // `dynamic_ir_drop` row with a package and a feed inductance compiles
    // to the same table row as the same rule written as deck text; with no
    // parameter it is the RC row.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    const text = try rails.railDeck(a, "rule dir dynamic_ir_drop(; feed_inductance: 10pH, package_resistance: 1ohm, package_capacitance: 5pF)\nrule rc dynamic_ir_drop()");
    var diag: check.deck.compile.Diag = .{};
    var written = try check.deck.compile.compile(gpa, a, text, common.manufacturingGrid(), &strings, &diag);
    defer written.deinit(gpa);
    var base = try check.deck.compile.compile(gpa, a, try rails.railDeck(a, ""), common.manufacturingGrid(), &strings, &diag);
    defer base.deinit(gpa);
    var b = try check.deck.DeckBuilder.fromDeck(a, &base, &strings);
    const rules = check.deck.rules;
    try b.rule("dir", rules.row(.dynamic_ir_drop, .{}, .{ .feed_inductance = 0.01, .package_resistance = 1.0, .package_capacitance = 5.0e6 }));
    try b.rule("rc", rules.row(.dynamic_ir_drop, .{}, .{}));
    var built = try b.finish(gpa, &diag);
    defer built.deinit(gpa);
    const want = &written.erc.tables.dynamic_ir_drop;
    const got = &built.erc.tables.dynamic_ir_drop;
    try testing.expectEqualSlices(bool, &.{ true, false }, want.rlc.items);
    try testing.expectEqualSlices(bool, want.rlc.items, got.rlc.items);
    inline for (.{ "feed_nh", "package_ohms", "package_nh", "package_pf" }) |f| try testing.expectEqualSlices(f64, @field(want, f).items, @field(got, f).items);
    try testing.expectEqual(@as(f64, 5.0), got.package_pf.items[0]);
}
