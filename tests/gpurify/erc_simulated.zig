//! The simulated ERC kinds (catalog ERC-H5, report E08) through the real
//! reader and engine, without a simulator's answers: a run with no
//! simulator, or one whose program is not on PATH, refuses each simulated
//! rule by name while the static rules beside it still report; a program
//! that answers nothing refuses each row; no intent skips them. The
//! refusal reasons reach the JSON report. The closed-form circuits under
//! ngspice are ngspice/erc_simulated.zig's (comparison suite); the fixture is shared.
//!
//! Contents:
//! - `pub const deck`, `pub const models`, `pub const Part = struct`, `pub fn layoutOf(arena, nets, parts) !Layout`
//! - `pub fn runOf(arena, rules, intent: ?[]const u8, nets, parts, program: ?[]const u8) !gpurify.Run`, `pub fn runWith(arena, head, library, rules, intent, nets, parts, program) !gpurify.Run`
//! - `pub fn findingsOf(arena, ran: *const gpurify.Run, parts: []const Part) ![]const []const u8`
//! - `pub fn outcomeOf(ran: *const gpurify.Run, rule: []const u8) ?check.report.Outcome`

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const geom = @import("geom");
const check = @import("check");
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const Layout = harness.Layout;

/// Met1 device terminals rising to one met2 track per net (via1), poly
/// gates reaching met1 through `cont`; a marker per device kind, each
/// kind's model named after it.
pub const deck =
    \\grid 1nm
    \\layer met1 = gds(1, 0)
    \\layer poly = gds(2, 0)
    \\layer cont = gds(3, 0)
    \\layer met2 = gds(4, 0)
    \\layer via1 = gds(5, 0)
    \\layer m2txt = gds(4, 1)
    \\layer mkr = gds(10, 0)
    \\layer mkb = gds(11, 0)
    \\layer mkc = gds(12, 0)
    \\layer mkn = gds(13, 0)
    \\layer mkp = gds(14, 0)
    \\connect conductors [met1, poly, met2]
    \\connect touch_within_layer
    \\connect via cont [poly, met1]
    \\connect via via1 [met1, met2]
    \\connect label m2txt names met2
    \\device resistor mkr model "rs" terminals [met1, met1]
    \\device resistor mkb model "rb" terminals [met1, met1]
    \\device capacitor mkc model "cap" terminals [met1, met1] measure plate
    \\device mos mkn model "nfet" terminals [poly, met1, met1]
    \\device mos mkp model "pfet" terminals [poly, met1, met1]
    \\
;

/// The models file the benches include: a 400 nm square body is one
/// square, so `rs` is 1 kΩ and `rb` 2 kΩ, and `cap` is 0.01 F/m² over
/// (0.4 µm)², 1.6 fF; the MOS junctions are negligible.
pub const models =
    \\.model rs r rsh=1000
    \\.model rb r rsh=2000
    \\.model cap c cj=0.01
    \\.model nfet nmos level=1 vto=0.4 kp=1e-4 is=1e-40
    \\.model pfet pmos level=1 vto=-0.4 kp=5e-5 is=1e-40
    \\
;

/// One device: its marker layer, its terminals' nets (indices into the
/// nets), `a b` for a resistor or capacitor, `gate s d` for a MOS.
pub const Part = struct { marker: []const u8, nets: []const u8, name: []const u8 };

/// Two 1 kΩ resistors from VDD, to VSS and to VDD2: the dc_path circuit,
/// small enough to plan whatever the outcome.
const nets_dc = [_][]const u8{ "VDD", "VSS", "VDD2" };
const parts_dc = [_]Part{
    .{ .marker = "mkr", .nets = &.{ 0, 1 }, .name = "R0" },
    .{ .marker = "mkr", .nets = &.{ 0, 2 }, .name = "R1" },
};
const intent_dc =
    \\{"domains":{"a":{"voltage_mv":1800}},"supplies":[{"net":"VDD","domain":"a","role":"power"},
    \\ {"net":"VDD2","domain":"a","role":"power"},{"net":"VSS","domain":"a","role":"ground"}]}
;
const rules_dc = "rule dc sim_dc_path(; max_current: 2mA, shunt: 1Tohm)\n";
/// The dc circuit and an nfet across VDD and VSS (gate on VSS), with a
/// static ERC rule beside the simulated one: its drain-source voltage is
/// the supplies' 1.8 V, past 1 V, simulator or not.
const parts_mixed = parts_dc ++ [_]Part{.{ .marker = "mkn", .nets = &.{ 1, 1, 0 }, .name = "N0" }};
const rules_mixed = rules_dc ++ "rule ds drain_source(; models: [\"nfet\"], max: 1V)\n";
/// All three simulated kinds beside the static `ds`.
const rules_three = rules_mixed ++
    \\rule fg sim_floating_gate(; start: 1.8V, time: 1us, max_drift: 100mV, shunt: 1Tohm)
    \\rule op sim_operating(; models: ["nfet"], max_vgs: 2V, max_vds: none, shunt: 1Tohm)
    \\
;
/// A staged deck: the static `ds` (an error) in the first stage, two
/// simulated rules in the second, which the first stage's error holds back.
const rules_staged =
    \\stage s1
    \\rule ds drain_source(; models: ["nfet"], max: 1V)
    \\stage s2
    \\rule dc sim_dc_path(; max_current: 2mA, shunt: 1Tohm)
    \\rule fg sim_floating_gate(; start: 1.8V, time: 1us, max_drift: 100mV, shunt: 1Tohm)
    \\
;

/// Net `k` a met2 track at y 3000 + 1000 k, labelled at its left end;
/// part `i` in a 3 µm column from x 3000 i: two met1 terminal boxes
/// abutting a 400 nm square marker (a MOS's poly gate over it), each
/// terminal rising in met1 to its net's track.
pub fn layoutOf(arena: Allocator, nets: []const []const u8, parts: []const Part) !Layout {
    var l: Layout = .{};
    const width: i64 = @intCast(3000 * parts.len);
    for (nets, 0..) |name, k| {
        const ty = track(k);
        try l.rect(arena, "met2", -1000, ty, width, ty + 400);
        try l.label(arena, "m2txt", -900, ty + 200, name);
    }
    for (parts, 0..) |p, i| {
        const x0: i64 = @intCast(3000 * i);
        try l.rect(arena, "met1", x0, 0, x0 + 1000, 1000);
        try l.rect(arena, p.marker, x0 + 1000, 300, x0 + 1400, 700);
        try l.rect(arena, "met1", x0 + 1400, 0, x0 + 2400, 1000);
        const mos = p.nets.len == 3;
        const ends = p.nets[@intFromBool(mos)..];
        try riser(arena, &l, x0, 1000, 200, ends[0]);
        try riser(arena, &l, x0 + 2200, 1000, 200, ends[1]);
        if (!mos) continue;
        try l.rect(arena, "poly", x0 + 1000, 300, x0 + 1400, 1600);
        try l.rect(arena, "cont", x0 + 1100, 1450, x0 + 1300, 1550);
        try riser(arena, &l, x0 + 1000, 1400, 400, p.nets[0]);
    }
    return l;
}

/// One ERC run of `rules` on `deck` over `layoutOf(nets, parts)`, with
/// `models` beside it; `program` the simulator, none when null.
pub fn runOf(arena: Allocator, rules: []const u8, intent: ?[]const u8, nets: []const []const u8, parts: []const Part, program: ?[]const u8) !gpurify.Run {
    return runWith(arena, deck, models, rules, intent, nets, parts, program);
}

/// `runOf` on `head` in place of `deck` and `library` of `models`.
pub fn runWith(arena: Allocator, head: []const u8, library: []const u8, rules: []const u8, intent: ?[]const u8, nets: []const []const u8, parts: []const Part, program: ?[]const u8) !gpurify.Run {
    var f: Fixture = .init("erc/simulated", &.{"ERC-H5"}, try std.mem.concat(arena, u8, &.{ head, rules }), .{ .erc = true });
    f.layout = try layoutOf(arena, nets, parts);
    f.files = &.{.{ .path = "models.sp", .text = library }};
    f.intent = intent;
    if (program) |p| f.simulator = .{ .program = p, .models = &.{"models.sp"} };
    return harness.run(arena, &f);
}

/// Every finding as `<rule> <net or part> <state or "on"> <measured>`,
/// the measure rounded to a tenth (mV, µA), sorted: a net finding named
/// by its net's label, a part's by its marker's first vertex.
pub fn findingsOf(arena: Allocator, ran: *const gpurify.Run, parts: []const Part) ![]const []const u8 {
    const v = &ran.outputs.violations;
    var out: std.ArrayList([]const u8) = .empty;
    for (0..v.len()) |i| {
        const row = v.get(@intCast(i));
        const rule = ran.loaded.strings.resolve(row.rule);
        const subject = if (ran.extracted.ports.nameOf(ran.extracted.nets.netOf(row.shape_a))) |name|
            ran.loaded.strings.resolve(name)
        else if (row.at.x >= 1000 and @mod(row.at.x - 1000, 3000) == 0 and @divTrunc(row.at.x - 1000, 3000) < parts.len)
            parts[@intCast(@divTrunc(row.at.x - 1000, 3000))].name
        else
            "?";
        var state: []const u8 = "on";
        for (v.prop_row.items, v.props.items) |r, p| if (r == i) {
            state = ran.loaded.strings.resolve(p.name);
        };
        try out.append(arena, try std.fmt.allocPrint(arena, "{s} {s} {s} {d:.1}", .{ rule, subject, state, row.measured.float() }));
    }
    std.mem.sort([]const u8, out.items, {}, lessThan);
    return out.items;
}

/// Rule `rule`'s outcome, or null without a run row.
pub fn outcomeOf(ran: *const gpurify.Run, rule: []const u8) ?check.report.Outcome {
    for (ran.outputs.runs.items) |r| if (std.mem.eql(u8, ran.loaded.strings.resolve(r.rule), rule)) return r.outcome;
    return null;
}

// ---- private ----

fn track(k: usize) i64 {
    return 3000 + 1000 * @as(i64, @intCast(k));
}

/// A met1 riser `w` wide from `base` to net `net`'s track, a via1 on it.
fn riser(arena: Allocator, l: *Layout, x: i64, base: i64, w: i64, net: u8) !void {
    const ty = track(net);
    try l.rect(arena, "met1", x, base, x + w, ty + 400);
    try l.rect(arena, "via1", x + 50, ty + 150, x + 150, ty + 250);
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// The stage ran; `dc` alone was refused, saying `why`; the static `ds`
/// finding is reported; the run does not pass.
fn expectRowRefused(arena: Allocator, ran: *const gpurify.Run, why: []const u8) !void {
    switch (ran.summary.erc) {
        .ran => {},
        .refused => |stage| {
            std.debug.print("the ERC stage was refused ({s}); wanted the dc row alone refused\n", .{stage});
            return error.TestUnexpectedResult;
        },
        else => |st| {
            std.debug.print("erc {t}\n", .{st});
            return error.TestUnexpectedResult;
        },
    }
    try testing.expectEqual(check.report.Outcome.refused, outcomeOf(ran, "dc").?);
    try testing.expectEqual(check.report.Outcome.ran, outcomeOf(ran, "ds").?);
    try testing.expectEqual(@as(usize, 1), ran.outputs.refusals.items.len);
    try testing.expectEqualStrings("dc", ran.loaded.strings.resolve(ran.outputs.refusals.items[0].rule));
    try testing.expectEqualStrings(why, ran.outputs.refusals.items[0].why);
    const found = try findingsOf(arena, ran, &parts_mixed);
    try testing.expectEqual(@as(usize, 1), found.len);
    try testing.expectEqualStrings("ds N0 on 1800.0", found[0]);
    try testing.expect(!ran.summary.passed());
}

/// The rules of `ran`'s runs whose outcome is `.ran` (`want_ran`) or
/// `.refused`, sorted.
fn rulesWith(arena: Allocator, ran: *const gpurify.Run, want_ran: bool) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (ran.outputs.runs.items) |r| {
        const keep = if (want_ran) r.outcome == .ran else r.outcome == .refused;
        if (keep) try out.append(arena, ran.loaded.strings.resolve(r.rule));
    }
    std.mem.sort([]const u8, out.items, {}, lessThan);
    return out.items;
}

/// The rules `ran`'s refusal rows name, each with `why`, sorted.
fn refusalRules(arena: Allocator, ran: *const gpurify.Run, why: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (ran.outputs.refusals.items) |r| {
        try testing.expectEqualStrings(why, r.why);
        try out.append(arena, ran.loaded.strings.resolve(r.rule));
    }
    std.mem.sort([]const u8, out.items, {}, lessThan);
    return out.items;
}

fn expectNames(what: []const u8, got: []const []const u8, want: []const []const u8) !void {
    const same = got.len == want.len and for (got, want) |g, w| {
        if (!std.mem.eql(u8, g, w)) break false;
    } else true;
    if (same) return;
    std.debug.print("{s}: got", .{what});
    for (got) |g| std.debug.print(" {s}", .{g});
    std.debug.print(", wanted", .{});
    for (want) |w| std.debug.print(" {s}", .{w});
    std.debug.print("\n", .{});
    return error.TestUnexpectedResult;
}

// ---- tests ----

test "a run with no simulator refuses each simulated rule by name, and the static rules still run" {
    // Oracle: spec example: E08, "a missing simulator fails by name"; a
    // dynamic check a run cannot answer is refused, never passed, and the
    // rules that need no simulator answer as without one (closed form:
    // the nfet's ends sit on VDD and VSS, 1.8 V apart).
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try runOf(arena, rules_mixed, intent_dc, &nets_dc, &parts_mixed, null);
    try expectRowRefused(arena, &ran, "this run has no circuit simulator");
}

test "a simulator not on PATH refuses each simulated rule naming the program, and the static rules still run" {
    // Oracle: spec example: E08, "the simulator is an external program
    // found on PATH; a missing simulator fails by name"; the static rule
    // as in the test above.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try runOf(arena, rules_mixed, intent_dc, &nets_dc, &parts_mixed, "gpurify-no-such-simulator");
    try expectRowRefused(arena, &ran, "gpurify-no-such-simulator is not on PATH");
}

test "a simulator that answers nothing refuses each simulated row, the stage runs" {
    // Oracle: spec example: a bench whose program exits with a failure
    // (POSIX `false`) has no value; its row is refused, not clean.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try runOf(arena, rules_dc, intent_dc, &nets_dc, &parts_dc, "false");
    try testing.expect(ran.summary.erc == .ran);
    try testing.expect(outcomeOf(&ran, "dc").? == .refused);
    try testing.expectEqual(@as(u32, 0), ran.outputs.violations.len());
}

test "without design intent the simulated rows skip and no simulator is asked for" {
    // Oracle: spec example: every intent-gated ERC kind skips with
    // `no_design_intent` when the run has no intent (catalog ERC-H5 notes).
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try runOf(arena, rules_dc, null, &nets_dc, &parts_dc, null);
    try testing.expect(ran.summary.erc == .ran);
    try testing.expectEqual(check.report.Outcome{ .skipped = .no_design_intent }, outcomeOf(&ran, "dc").?);
}

test "with no simulator every simulated rule is refused by name and the static rule runs" {
    // Oracle: spec example: E08, a missing simulator fails each dynamic
    // check by name; three simulated rules of three kinds beside one
    // static rule: the refused runs, the refusal rows and the rules that
    // ran are compared as name lists.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try runOf(arena, rules_three, intent_dc, &nets_dc, &parts_mixed, null);
    try testing.expect(ran.summary.erc == .ran);
    const sims: []const []const u8 = &.{ "dc", "fg", "op" };
    try expectNames("refused runs", try rulesWith(arena, &ran, false), sims);
    try expectNames("refusal rows", try refusalRules(arena, &ran, "this run has no circuit simulator"), sims);
    try expectNames("rules that ran", try rulesWith(arena, &ran, true), &.{"ds"});
    try testing.expect(!ran.summary.passed());
}

test "the JSON report gives a refused simulated rule its reason, and a rule that ran none" {
    // Oracle: spec example: export/json.zig's key order, `why` between
    // `outcome` and `examined` where a refused rule has a refusal row.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try runOf(arena, rules_mixed, intent_dc, &nets_dc, &parts_mixed, "gpurify-no-such-simulator");
    var out: std.Io.Writer.Allocating = .init(arena);
    const header: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = "fixture.deck", .layout_path = "fixture.gds" };
    const o = &ran.outputs;
    try gpurify.@"export".json.writeReport(&out.writer, &header, &ran.loaded.strings, &ran.loaded.deck.deck.layers, ran.loaded.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, ran.summary);
    const json = out.written();
    for ([_][]const u8{
        "{\"rule\":\"dc\",\"domain\":\"erc\",\"outcome\":\"refused\",\"why\":\"gpurify-no-such-simulator is not on PATH\",\"examined\":0,\"violations\":0}",
        "{\"rule\":\"ds\",\"domain\":\"erc\",\"outcome\":\"ran\",\"examined\":",
    }) |want| if (std.mem.indexOf(u8, json, want) == null) {
        std.debug.print("no {s} in\n{s}\n", .{ want, json });
        return error.TestUnexpectedResult;
    };
}

test "the JSON report gives each refused rule its own reason once, and a rule not refused none" {
    // Oracle: spec example: export/json.zig's doc, `why` "where a refused
    // rule has a refusals row": two refused rules with different reasons
    // (their rows listed in the other order), a rule that ran and one
    // skipped each with a row of their own; the runs array written out by
    // hand.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(testing.allocator);
    var ids: [4]geom.StrId = undefined;
    for (&ids, [_][]const u8{ "a", "b", "c", "d" }) |*id, name| id.* = try strings.intern(testing.allocator, name);
    const report = check.report;
    const runs = [_]report.RuleRun{
        .{ .rule = ids[0], .outcome = .refused, .examined = 0, .violations = 0 },
        .{ .rule = ids[1], .outcome = .refused, .examined = 0, .violations = 0 },
        .{ .rule = ids[2], .outcome = .ran, .examined = 3, .violations = 0 },
        .{ .rule = ids[3], .outcome = .{ .skipped = .earlier_stage }, .examined = 0, .violations = 0 },
    };
    const refusals = [_]gpurify.Refusal{
        .{ .rule = ids[1], .why = "B is missing" },
        .{ .rule = ids[0], .why = "A is missing" },
        .{ .rule = ids[2], .why = "C is missing" },
        .{ .rule = ids[3], .why = "D is missing" },
    };
    const none: report.Violations = .{};
    const layers: gpurify.@"export".LayerTable = .{};
    const header: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = "d", .layout_path = "l" };
    const summary: gpurify.Summary = .{ .drc = .not_selected, .erc = .ran, .lvs = .not_selected, .pex = .not_selected, .violations = 0, .errors = 0, .warnings = 0, .rules_clean = 1, .rules_skipped = 3 };
    var out: std.Io.Writer.Allocating = .init(arena);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &strings, &layers, try .init(1000), &none, &none, &runs, &.{ .erc, .erc, .erc, .erc }, &refusals, summary);
    const want =
        \\"runs":[{"rule":"a","domain":"erc","outcome":"refused","why":"A is missing","examined":0,"violations":0},
    ++
        \\{"rule":"b","domain":"erc","outcome":"refused","why":"B is missing","examined":0,"violations":0},
    ++
        \\{"rule":"c","domain":"erc","outcome":"ran","examined":3,"violations":0},
    ++
        \\{"rule":"d","domain":"erc","outcome":"skipped:earlier_stage","examined":0,"violations":0}],
    ;
    if (std.mem.indexOf(u8, out.written(), want) == null) {
        std.debug.print("no\n{s}\nin\n{s}\n", .{ want, out.written() });
        return error.TestUnexpectedResult;
    }
}

test "a simulated rule a staged deck holds back keeps its refusal row, and its JSON run has no why" {
    // Oracle: spec example: checks_after.zig `holdBackLaterStages` turns
    // every rule of a stage after the first with an error into `skipped:
    // earlier_stage`; the refusal rows simulate.zig wrote stay, so a real
    // run has rows whose rule was not refused. The first stage's `ds` is
    // an error (the nfet's ends 1.8 V apart, past 1 V); `why` is written
    // for a refused run only (export/json.zig).
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try runOf(arena, rules_staged, intent_dc, &nets_dc, &parts_mixed, null);
    try expectNames("refusal rows", try refusalRules(arena, &ran, "this run has no circuit simulator"), &.{ "dc", "fg" });
    for ([_][]const u8{ "dc", "fg" }) |rule| {
        try testing.expectEqual(check.report.Outcome{ .skipped = .earlier_stage }, outcomeOf(&ran, rule).?);
    }
    try testing.expectEqual(check.report.Outcome.ran, outcomeOf(&ran, "ds").?);
    var out: std.Io.Writer.Allocating = .init(arena);
    const header: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = "fixture.deck", .layout_path = "fixture.gds" };
    const o = &ran.outputs;
    try gpurify.@"export".json.writeReport(&out.writer, &header, &ran.loaded.strings, &ran.loaded.deck.deck.layers, ran.loaded.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, ran.summary);
    for ([_][]const u8{ "dc", "fg" }) |rule| {
        const want = try std.fmt.allocPrint(arena, "{{\"rule\":\"{s}\",\"domain\":\"erc\",\"outcome\":\"skipped:earlier_stage\",\"examined\":0,\"violations\":0}}", .{rule});
        if (std.mem.indexOf(u8, out.written(), want) == null) {
            std.debug.print("no {s} in\n{s}\n", .{ want, out.written() });
            return error.TestUnexpectedResult;
        }
    }
    try testing.expect(std.mem.indexOf(u8, out.written(), "\"why\"") == null);
}
