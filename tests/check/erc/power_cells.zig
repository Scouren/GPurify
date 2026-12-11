//! The power-intent cell-role kinds (catalog ERC-F14) on drawn circuits:
//! `retention_supply`, `isolation_supply`, `always_on_supply`,
//! `domain_supply`, and the intent's cell roles in `missing_isolation`,
//! `missing_level_shifter` and `power_switch`. Each case plants one fault
//! beside a clean twin; every finding is hand-derived in its group's doc
//! comment. Then the same intent in UPF, CPF and JSON gives the same
//! report, row for row and finding for finding.
//!
//! The nets: VDD (always on), VDDV (off in SLEEP), VSS, VDDL (1.2 V),
//! VSSA (a ground only `second_ground` declares), and
//! the signals SAVE, ISO_EN, EN, X, OUT and IN (IN never driven, so the
//! devices it gates are examined by no gate rule).

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const fixture = @import("fixture.zig");
const Fixture = fixture.Fixture;
const Expect = fixture.Expect;
const Finding = fixture.Finding;
const pc = @import("ported_circuit.zig");
const Dev = pc.Dev;
const dev = pc.dev;
const count = pc.count;
const gpa = testing.allocator;

const vdd = 0;
const vddv = 1;
const vss = 2;
const vddl = 3;
const save = 4;
const iso_en = 5;
const en = 6;
const x = 7;
const out_net = 8;
const in = 9;
const vssa = 10;
const labels = [_][]const u8{ "VDD", "VDDV", "VSS", "VDDL", "SAVE", "ISO_EN", "EN", "X", "OUT", "IN", "VSSA" };

/// The JSON intent the cases vary: one 1.8 V and one 1.2 V voltage domain;
/// PD_TOP on VDD/VSS, PD_SW on VDDV/VSS with member models `elements`;
/// ON and (with `states`) SLEEP turning VDDV off; the strategies and cell
/// globs as given (an empty supply leaves that strategy out).
const Spec = struct {
    states: bool = true,
    elements: []const u8 = "",
    iso_supply: []const u8 = "",
    ret_supply: []const u8 = "",
    switch_: bool = false,
    cells: []const u8 = "",
    strategy_domain: []const u8 = "PD_SW",
    /// VSSA declared a second ground (in the 1800mV domain).
    second_ground: bool = false,
};

const Case = struct { name: []const u8, devs: []const Dev, spec: Spec, findings: []const Finding = &.{}, outcome: fixture.Want = .ran, examined: ?u64 = null };

/// The intent of `same_report`'s three spellings.
const same_upf =
    \\create_supply_port VDD
    \\create_supply_port VSS
    \\create_supply_port VDDL
    \\create_supply_net VDD
    \\create_supply_net VDDV
    \\create_supply_net VSS
    \\create_supply_net VDDL
    \\connect_supply_net VDD -ports VDD
    \\connect_supply_net VSS -ports VSS
    \\connect_supply_net VDDL -ports VDDL
    \\add_port_state VDD -state {on 1.8}
    \\add_port_state VSS -state {gnd 0}
    \\add_port_state VDDL -state {on 1.2}
    \\create_power_domain PD_TOP -include_scope
    \\create_power_domain PD_SW -elements {pfet nfet}
    \\set_domain_supply_net PD_TOP -primary_power_net VDD -primary_ground_net VSS
    \\set_domain_supply_net PD_SW -primary_power_net VDDV -primary_ground_net VSS
    \\create_power_switch sw -domain PD_SW -input_supply_port {in VDD} -output_supply_port {out VDDV} \
    \\    -control_port {ctrl EN} -on_state {on in {ctrl}}
    \\add_port_state sw/out -state {on 1.8} -state {off off}
    \\create_pst pst -supplies {VDD VDDV VSS VDDL}
    \\add_pst_state ON -pst pst -state {on on gnd on}
    \\add_pst_state SLEEP -pst pst -state {on off gnd on}
    \\set_isolation iso -domain PD_SW -isolation_power_net VDD -isolation_signal ISO_EN
    \\set_retention ret -domain PD_SW -retention_power_net VDD -save_signal {SAVE high}
    \\define_always_on_cell -cells {clamp}
    \\
;

const same_cpf =
    \\set_cpf_version 1.1
    \\set_design top
    \\create_power_nets -nets VDD -voltage 1.8
    \\create_power_nets -nets VDDV -internal
    \\create_power_nets -nets VDDL -voltage 1.2
    \\create_ground_nets -nets VSS -voltage 0
    \\create_power_domain -name PD_TOP -default
    \\create_power_domain -name PD_SW -instances {pfet nfet} -shutoff_condition {!EN}
    \\update_power_domain -name PD_TOP -primary_power_net VDD -primary_ground_net VSS
    \\update_power_domain -name PD_SW -primary_power_net VDDV -primary_ground_net VSS
    \\create_nominal_condition -name on -voltage 1.8
    \\create_nominal_condition -name off -voltage 0
    \\create_power_mode -name ON -default -domain_conditions {PD_TOP@on PD_SW@on}
    \\create_power_mode -name SLEEP -domain_conditions {PD_TOP@on PD_SW@off}
    \\create_power_switch_rule -name sw -domain PD_SW -external_power_net VDD
    \\update_power_switch_rule -name sw -enable_condition_1 {EN}
    \\create_isolation_rule -name iso -from PD_SW -to PD_TOP -isolation_condition {ISO_EN}
    \\create_state_retention_rule -name ret -domain PD_SW -save_edge {SAVE} -secondary_domain PD_TOP
    \\define_always_on_cell -cells {clamp}
    \\end_design
    \\
;

// ---- private ----

fn intentJson(arena: Allocator, s: Spec) ![]const u8 {
    var o: std.ArrayList(u8) = .empty;
    try o.appendSlice(arena,
        \\{"domains":{"1800mV":{"voltage_mv":1800},"1200mV":{"voltage_mv":1200}},
        \\"supplies":[{"net":"VDD","domain":"1800mV","role":"power"},{"net":"VDDV","domain":"1800mV","role":"power"},
        \\{"net":"VSS","domain":"1800mV","role":"ground"},{"net":"VDDL","domain":"1200mV","role":"power"}
    );
    try o.appendSlice(arena, if (s.second_ground) ",{\"net\":\"VSSA\",\"domain\":\"1800mV\",\"role\":\"ground\"}]," else "],");
    if (s.states) try o.appendSlice(arena, "\"states\":[{\"name\":\"ON\"},{\"name\":\"SLEEP\",\"off\":[\"VDDV\"]}],");
    try o.print(arena, "\"power_domains\":[{{\"name\":\"PD_TOP\",\"power\":\"VDD\",\"ground\":\"VSS\"}},{{\"name\":\"PD_SW\",\"power\":\"VDDV\",\"ground\":\"VSS\",\"elements\":[{s}]}}],", .{s.elements});
    if (s.switch_) try o.appendSlice(arena, "\"switches\":[{\"name\":\"sw\",\"input\":\"VDD\",\"output\":\"VDDV\",\"control\":[\"EN\"]}],");
    if (s.iso_supply.len > 0) try o.print(arena, "\"isolation\":[{{\"name\":\"iso\",\"domain\":\"{s}\",\"supply\":\"{s}\",\"enable\":\"ISO_EN\"}}],", .{ s.strategy_domain, s.iso_supply });
    if (s.ret_supply.len > 0) try o.print(arena, "\"retention\":[{{\"name\":\"ret\",\"domain\":\"{s}\",\"supply\":\"{s}\",\"save\":\"SAVE\"}}],", .{ s.strategy_domain, s.ret_supply });
    try o.print(arena, "\"cells\":{{{s}}}}}", .{s.cells});
    return o.items;
}

/// A driver of `net` from `supply`: a pfet to it, an nfet from VSS, both
/// gated by IN.
fn driver(net: usize, supply: usize) [2]Dev {
    return .{ dev(.pfet, in, supply, net), dev(.nfet, in, vss, net) };
}

fn add(arena: Allocator, out: *std.ArrayList(Fixture), kind: []const u8, row: []const u8, cases: []const Case) !void {
    for (cases) |cs| try pc.everyPlacement(arena, out, .{
        .name = try std.fmt.allocPrint(arena, "erc/{s}/{s}", .{ kind, cs.name }),
        .deck = try std.fmt.allocPrint(arena, "{s}rule r {s}\n", .{ pc.topo_process, row }),
        .layout = try pc.circuit(arena, &labels, cs.devs, &.{}),
        .intent = try intentJson(arena, cs.spec),
        .expect = try arena.dupe(Expect, &.{.{ .id = "r", .outcome = cs.outcome, .findings = cs.findings, .examined = cs.examined }}),
    });
}

/// `retention_supply`, PD_SW's strategy saving on SAVE. Supply VDD and
/// SAVE driven from VDD: clean, 1 examined. Supply VDDV: off in SLEEP,
/// where PD_SW is off: 1 against 0 at VDDV. SAVE driven from VDDV: in
/// SLEEP only VSS reaches it through the nfet, no power: 1 against 0 at
/// SAVE. Both: two findings. Without states, or without a retention
/// strategy: skipped.
fn retention(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const good = driver(save, vdd);
    const bad = driver(save, vddv);
    try add(arena, out, "retention_supply", "retention_supply()", &.{
        .{ .name = "good", .devs = &good, .spec = .{ .ret_supply = "VDD" }, .examined = 1 },
        .{ .name = "switched_supply", .devs = &good, .spec = .{ .ret_supply = "VDDV" }, .findings = &.{count(1)} },
        .{ .name = "switched_save", .devs = &bad, .spec = .{ .ret_supply = "VDD" }, .findings = &.{count(1)} },
        .{ .name = "both", .devs = &bad, .spec = .{ .ret_supply = "VDDV" }, .findings = &.{ count(1), count(1) } },
        .{ .name = "no_states", .devs = &good, .spec = .{ .ret_supply = "VDD", .states = false }, .outcome = .skipped },
        .{ .name = "no_strategy", .devs = &good, .spec = .{}, .outcome = .skipped },
    });
}

/// `isolation_supply`, PD_SW's strategy enabled by ISO_EN: as
/// `retention`, the enable in SAVE's place. A strategy of PD_TOP, never
/// off, with its enable from VDDV: no state has its domain off, clean.
fn isolation(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const good = driver(iso_en, vdd);
    const bad = driver(iso_en, vddv);
    try add(arena, out, "isolation_supply", "isolation_supply()", &.{
        .{ .name = "good", .devs = &good, .spec = .{ .iso_supply = "VDD" }, .examined = 1 },
        .{ .name = "switched_supply", .devs = &good, .spec = .{ .iso_supply = "VDDV" }, .findings = &.{count(1)} },
        .{ .name = "switched_enable", .devs = &bad, .spec = .{ .iso_supply = "VDD" }, .findings = &.{count(1)} },
        .{ .name = "domain_never_off", .devs = &bad, .spec = .{ .iso_supply = "VDD", .strategy_domain = "PD_TOP" }, .examined = 1 },
        .{ .name = "no_states", .devs = &good, .spec = .{ .iso_supply = "VDD", .states = false }, .outcome = .skipped },
        .{ .name = "no_strategy", .devs = &good, .spec = .{}, .outcome = .skipped },
    });
}

/// `always_on_supply`, `clamp` the always-on model. A clamp from VDD to
/// OUT: clean, 1 examined. From VDDV: 1 end switched, 1 against 0. VDDV
/// to VDDV: 2 against 0. VDDV switched by the switch alone (no states):
/// still 1. No always-on glob: skipped.
fn alwaysOn(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const ao = "\"always_on\":[\"clamp\"]";
    try add(arena, out, "always_on_supply", "always_on_supply()", &.{
        .{ .name = "real", .devs = &.{dev(.clamp, in, vdd, out_net)}, .spec = .{ .cells = ao }, .examined = 1 },
        .{ .name = "virtual", .devs = &.{dev(.clamp, in, vddv, out_net)}, .spec = .{ .cells = ao }, .findings = &.{count(1)} },
        .{ .name = "both_ends", .devs = &.{dev(.clamp, in, vddv, vddv)}, .spec = .{ .cells = ao }, .findings = &.{count(2)} },
        .{ .name = "by_switch", .devs = &.{dev(.clamp, in, vddv, out_net)}, .spec = .{ .cells = ao, .states = false, .switch_ = true }, .findings = &.{count(1)} },
        .{ .name = "no_cells", .devs = &.{dev(.clamp, in, vddv, out_net)}, .spec = .{}, .outcome = .skipped },
    });
}

/// `domain_supply`, PD_SW holding the `pfet` and `nfet` models. An
/// inverter on VDDV/VSS: clean, 2 examined. Its pfet on VDD (the real
/// net): 1 against 0. Its nfet on VSSA, a declared ground that is not
/// PD_SW's primary VSS: 1 against 0. With every model in PD_SW, a `clamp` isolation cell
/// on VDD is exempt: 2 examined, clean. No member glob: skipped.
fn domainSupply(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const inv_virtual = [_]Dev{ dev(.pfet, in, vddv, out_net), dev(.nfet, in, vss, out_net) };
    const inv_real = [_]Dev{ dev(.pfet, in, vdd, out_net), dev(.nfet, in, vss, out_net) };
    const other_ground = [_]Dev{ dev(.pfet, in, vddv, out_net), dev(.nfet, in, vssa, out_net) };
    const with_iso = [_]Dev{ dev(.pfet, in, vddv, out_net), dev(.nfet, in, vss, out_net), dev(.clamp, in, vdd, x) };
    const members = "\"pfet\",\"nfet\"";
    try add(arena, out, "domain_supply", "domain_supply()", &.{
        .{ .name = "virtual", .devs = &inv_virtual, .spec = .{ .elements = members }, .examined = 2 },
        .{ .name = "real", .devs = &inv_real, .spec = .{ .elements = members }, .findings = &.{count(1)} },
        .{ .name = "other_ground", .devs = &other_ground, .spec = .{ .elements = members, .second_ground = true }, .findings = &.{count(1)} },
        .{ .name = "isolation_exempt", .devs = &with_iso, .spec = .{ .elements = "\"*\"", .cells = "\"isolation\":[\"clamp\"]" }, .examined = 2 },
        .{ .name = "no_members", .devs = &inv_real, .spec = .{}, .outcome = .skipped },
    });
}

/// The intent's roles in the older kinds. `missing_isolation`: a clamp on
/// VDD whose gate X only VDDV drives floats in SLEEP while its channel is
/// powered, 1 against 0; as an intent isolation cell it is exempt.
/// `missing_level_shifter`: X driven from VDDL (1.2 V) into a clamp on VDD
/// (1.8 V), 1 domain against 0; as an intent shifter, exempt.
/// `power_switch(models: nfet)`: a clamp VDD to VDDV gated by EN from VDD
/// is examined only as an intent power-switch cell, clean either way.
fn olderKinds(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const floating = [_]Dev{ dev(.pfet, in, vddv, x), dev(.clamp, x, vdd, out_net) };
    try add(arena, out, "missing_isolation", "missing_isolation(; isolation: none)", &.{
        .{ .name = "leaks", .devs = &floating, .spec = .{}, .findings = &.{count(1)} },
        .{ .name = "intent_cell", .devs = &floating, .spec = .{ .cells = "\"isolation\":[\"clamp\"]" } },
    });
    const crossing = [_]Dev{ dev(.pfet, in, vddl, x), dev(.nfet, in, vss, x), dev(.clamp, x, vdd, out_net) };
    try add(arena, out, "missing_level_shifter", "missing_level_shifter(; shifters: none)", &.{
        .{ .name = "crosses", .devs = &crossing, .spec = .{}, .findings = &.{count(1)} },
        .{ .name = "intent_cell", .devs = &crossing, .spec = .{ .cells = "\"level_shifter\":[\"clamp\"]" } },
    });
    const header = [_]Dev{ dev(.pfet, in, vdd, en), dev(.clamp, en, vdd, vddv) };
    try add(arena, out, "power_switch", "power_switch(; models: [\"nfet_b\"])", &.{
        .{ .name = "not_a_cell", .devs = &header, .spec = .{}, .examined = 0 },
        .{ .name = "intent_cell", .devs = &header, .spec = .{ .cells = "\"power_switch\":[\"clamp\"]" }, .examined = 1 },
    });
}

// ---- tests ----

test "the power-intent cell roles report their hand-derived findings" {
    // Oracle: hand-derived per case (each group's doc comment), each fault
    // beside its clean twin, in three placements.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var all: std.ArrayList(Fixture) = .empty;
    try retention(arena, &all);
    try isolation(arena, &all);
    try alwaysOn(arena, &all);
    try domainSupply(arena, &all);
    try olderKinds(arena, &all);
    try fixture.checkAll(all.items);
}

test "UPF, CPF and JSON spellings of one intent give one report" {
    // Oracle: round trip. One circuit with a fault for three of the kinds
    // (SAVE driven from VDDV, an always-on clamp on VDDV, a PD_SW pfet on
    // VDD) run under each spelling; the rows and findings are equal, and
    // the JSON run's findings are the three hand-derived ones.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const devs = driver(save, vddv) ++ driver(iso_en, vdd) ++ [_]Dev{ dev(.clamp, in, vddv, out_net), dev(.pfet, in, vdd, x), dev(.nfet, in, vss, x) };
    const deck = pc.topo_process ++ "rule rs retention_supply()\nrule is isolation_supply()\nrule ao always_on_supply()\nrule ds domain_supply()\n";
    const json = try intentJson(arena, .{ .elements = "\"pfet\",\"nfet\"", .iso_supply = "VDD", .ret_supply = "VDD", .switch_ = true, .cells = "\"always_on\":[\"clamp\"]" });
    const base: Fixture = .{ .name = "erc/power_cells/json", .deck = deck, .layout = try pc.circuit(arena, &labels, &devs, &.{}), .intent = json };
    var as_upf = base;
    as_upf.name = "erc/power_cells/upf";
    as_upf.intent = same_upf;
    as_upf.intent_format = .upf;
    var as_cpf = base;
    as_cpf.name = "erc/power_cells/cpf";
    as_cpf.intent = same_cpf;
    as_cpf.intent_format = .cpf;
    const want = try fixture.run(arena, &base);
    try testing.expectEqual(@as(usize, 4), want.rows.len);
    // rs: SAVE driven from VDDV. ao: the clamp on VDDV. ds: the two PD_SW
    // pfets on VDD (ISO_EN's driver and X's); is: none.
    var ids: [4]usize = @splat(0);
    for (want.findings) |f| ids[
        for ([_][]const u8{ "rs", "is", "ao", "ds" }, 0..) |id, k| {
            if (std.mem.eql(u8, id, f.id)) break k;
        } else unreachable
    ] += 1;
    try testing.expectEqual([4]usize{ 1, 0, 1, 2 }, ids);
    try testing.expectEqualDeep(want, try fixture.run(arena, &as_upf));
    try testing.expectEqualDeep(want, try fixture.run(arena, &as_cpf));
}
