//! One power intent in three spellings, UPF, CPF and JSON, and the claim
//! that they are one value: the readers lower each into the same
//! `DesignIntent`, compared whole (`expectEqualDeep`) over one string
//! table, as a run interns them. The JSON is written by hand from the
//! lowering rules in docs/src/reference/design-intent.md, not printed
//! from a reader. Then the metamorphic relations: commands that commute
//! reordered, and every name renamed, give the same (renamed) value.
//!
//! Contents:
//! - `pub const upf`, `pub const cpf`, `pub const json`: the reference intent's three spellings
//! - `pub const Shared`, `Shared.deinit`, `Shared.upf`, `Shared.cpf`, `Shared.json`: one arena and string table for all three

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const intent = ingest.intent;
const DesignIntent = intent.DesignIntent;
const StrTable = geom.StrTable;
const gpa = testing.allocator;

/// The reference intent: an always-on 1.8 V top (VDD/VSS), a domain
/// PD_SW on VDD_SW behind header switch `sw`, a 1.2 V domain PD_LO, two
/// power states, an isolation and a retention strategy on PD_SW supplied
/// from VDD, and a model glob per cell role.
pub const upf =
    \\upf_version 2.1
    \\set_scope .
    \\# Supplies and their states (IEEE 1801-2015 6, add_port_state).
    \\create_supply_port VDD
    \\create_supply_port VDDL
    \\create_supply_port VSS
    \\create_supply_net VDD
    \\create_supply_net VDD_SW
    \\create_supply_net VDDL
    \\create_supply_net VSS
    \\connect_supply_net VDD -ports VDD
    \\connect_supply_net VDDL -ports VDDL
    \\connect_supply_net VSS -ports VSS
    \\add_port_state VDD -state {on18 1.8}
    \\add_port_state VDDL -state {on12 1.2}
    \\add_port_state VSS -state {gnd 0}
    \\create_power_domain PD_TOP -include_scope
    \\create_power_domain PD_SW -elements {sw_*}
    \\create_power_domain PD_LO -elements {lo_*}
    \\set_domain_supply_net PD_TOP -primary_power_net VDD -primary_ground_net VSS
    \\set_domain_supply_net PD_SW -primary_power_net VDD_SW -primary_ground_net VSS
    \\set_domain_supply_net PD_LO -primary_power_net VDDL -primary_ground_net VSS
    \\create_power_switch sw -domain PD_SW \
    \\    -input_supply_port {vin VDD} -output_supply_port {vout VDD_SW} \
    \\    -control_port {ctrl sw_en} -on_state {on vin {ctrl}} -off_state {off {!ctrl}}
    \\map_power_switch sw -domain PD_SW -lib_cells {HDR*}
    \\add_port_state sw/vout -state {on18 1.8} -state {off off}
    \\create_pst pst -supplies {VDD VDD_SW VDDL VSS}
    \\add_pst_state ON -pst pst -state {on18 on18 on12 gnd}
    \\add_pst_state SLEEP -pst pst -state {on18 off on12 gnd}
    \\set_isolation iso_sw -domain PD_SW -isolation_power_net VDD -isolation_ground_net VSS \
    \\    -clamp_value 0 -applies_to outputs
    \\set_isolation_control iso_sw -domain PD_SW -isolation_signal iso_en -isolation_sense high -location parent
    \\map_isolation_cell iso_sw -domain PD_SW -lib_cells {ISO*}
    \\set_retention ret_sw -domain PD_SW -retention_power_net VDD -retention_ground_net VSS
    \\set_retention_control ret_sw -domain PD_SW -save_signal {save high} -restore_signal {restore low}
    \\map_retention_cell ret_sw -domain PD_SW -lib_cells {RET*}
    \\set_level_shifter ls_lo -domain PD_LO -applies_to outputs -rule low_to_high -location parent
    \\map_level_shifter_cell ls_lo -domain PD_LO -lib_cells {LS*}
    \\define_always_on_cell -cells {AO*} -power VDDG -ground VSS
    \\
;

/// The same intent in CPF 1.1.
pub const cpf =
    \\set_cpf_version 1.1
    \\set_hierarchy_separator /
    \\set_design top
    \\create_power_nets -nets VDD -voltage 1.8
    \\create_power_nets -nets VDD_SW -internal
    \\create_power_nets -nets VDDL -voltage 1.2
    \\create_ground_nets -nets VSS -voltage 0
    \\create_power_domain -name PD_TOP -default
    \\create_power_domain -name PD_SW -instances {sw_*} -shutoff_condition {!sw_en}
    \\create_power_domain -name PD_LO -instances {lo_*}
    \\update_power_domain -name PD_TOP -primary_power_net VDD -primary_ground_net VSS
    \\update_power_domain -name PD_SW -primary_power_net VDD_SW -primary_ground_net VSS
    \\update_power_domain -name PD_LO -primary_power_net VDDL -primary_ground_net VSS
    \\create_nominal_condition -name on18 -voltage 1.8
    \\create_nominal_condition -name on12 -voltage 1.2
    \\create_nominal_condition -name off -voltage 0
    \\create_power_mode -name ON -default -domain_conditions {PD_TOP@on18 PD_SW@on18 PD_LO@on12}
    \\create_power_mode -name SLEEP -domain_conditions {PD_TOP@on18 PD_SW@off PD_LO@on12}
    \\create_power_switch_rule -name sw -domain PD_SW -external_power_net VDD
    \\update_power_switch_rule -name sw -enable_condition_1 {sw_en} -cells {HDR*}
    \\create_isolation_rule -name iso_sw -from PD_SW -to PD_TOP -isolation_condition {iso_en} -isolation_output low
    \\update_isolation_rules -names iso_sw -location to -cells {ISO*}
    \\create_state_retention_rule -name ret_sw -domain PD_SW -save_edge {save} -restore_edge {!restore} -secondary_domain PD_TOP
    \\update_state_retention_rules -names ret_sw -cells {RET*}
    \\create_level_shifter_rule -name ls_lo -from PD_LO -to PD_TOP
    \\update_level_shifter_rules -names ls_lo -cells {LS*}
    \\define_always_on_cell -cells {AO*} -power VDDG -ground VSS
    \\end_design
    \\
;

/// The same intent in JSON, written from the lowering rules: voltage
/// domains by voltage (`1800mV` holds VDD, VDD_SW and VSS, the ground
/// joining its highest power), states as stated.
pub const json =
    \\{"domains":{"1800mV":{"voltage_mv":1800},"1200mV":{"voltage_mv":1200}},
    \\ "supplies":[{"net":"VDD","domain":"1800mV","role":"power"},
    \\             {"net":"VDD_SW","domain":"1800mV","role":"power"},
    \\             {"net":"VDDL","domain":"1200mV","role":"power"},
    \\             {"net":"VSS","domain":"1800mV","role":"ground"}],
    \\ "states":[{"name":"ON"},{"name":"SLEEP","off":["VDD_SW"]}],
    \\ "power_domains":[{"name":"PD_TOP","power":"VDD","ground":"VSS"},
    \\                  {"name":"PD_SW","power":"VDD_SW","ground":"VSS","elements":["sw_*"]},
    \\                  {"name":"PD_LO","power":"VDDL","ground":"VSS","elements":["lo_*"]}],
    \\ "switches":[{"name":"sw","input":"VDD","output":"VDD_SW","control":["sw_en"]}],
    \\ "isolation":[{"name":"iso_sw","domain":"PD_SW","supply":"VDD","enable":"iso_en"}],
    \\ "retention":[{"name":"ret_sw","domain":"PD_SW","supply":"VDD","save":"save","restore":"restore"}],
    \\ "cells":{"isolation":["ISO*"],"retention":["RET*"],"level_shifter":["LS*"],
    \\          "always_on":["AO*"],"power_switch":["HDR*"]}}
;

/// Parses with one arena and one string table shared by every spelling.
pub const Shared = struct {
    arena: std.heap.ArenaAllocator = .init(gpa),
    strings: StrTable = .empty,
    diag: intent.Diagnostic = .{},

    pub fn deinit(s: *Shared) void {
        s.arena.deinit();
        s.strings.deinit(gpa);
    }

    pub fn upf(s: *Shared, source: []const u8) !DesignIntent {
        return ingest.upf.parseUpf(s.arena.allocator(), gpa, source, &s.strings, &s.diag) catch |e| return report(s, e);
    }

    pub fn cpf(s: *Shared, source: []const u8) !DesignIntent {
        return ingest.cpf.parseCpf(s.arena.allocator(), gpa, source, &s.strings, &s.diag) catch |e| return report(s, e);
    }

    pub fn json(s: *Shared, source: []const u8) !DesignIntent {
        return intent.parseIntent(s.arena.allocator(), gpa, source, &s.strings, &s.diag) catch |e| return report(s, e);
    }

    fn report(s: *Shared, e: anyerror) anyerror {
        std.debug.print("refused: {s}\n", .{s.diag.text()});
        return e;
    }
};

// ---- tests ----

test "UPF, CPF and JSON spellings of one intent are one DesignIntent" {
    // Oracle: round trip through three independent spellings; the JSON
    // is hand-written from the documented lowering, so a reader that
    // lowers wrong disagrees with it, whichever reader it is.
    var s: Shared = .{};
    defer s.deinit();
    const want = try s.json(json);
    try testing.expectEqualDeep(want, try s.upf(upf));
    try testing.expectEqualDeep(want, try s.cpf(cpf));
    try testing.expectEqual(@as(usize, 3), want.power_domains.len);
    try testing.expectEqual(@as(f64, 1800), want.domainVoltage(want.supplyRole(s.strings.get("VSS").?).?.domain).raw);
}

test "reordering commands that commute leaves the UPF intent unchanged" {
    // Oracle: metamorphic. Moving the cell definition to the front, the
    // PST after the strategies, and PD_LO's domain before PD_TOP's changes
    // no fact; the value is the reference's.
    var s: Shared = .{};
    defer s.deinit();
    const want = try s.upf(upf);
    const a = s.arena.allocator();
    const pst_at = std.mem.indexOf(u8, upf, "create_pst").?;
    const iso_at = std.mem.indexOf(u8, upf, "set_isolation ").?;
    const ao_at = std.mem.indexOf(u8, upf, "define_always_on_cell").?;
    const moved = try std.mem.concat(a, u8, &.{ upf[ao_at..], upf[0..pst_at], upf[iso_at..ao_at], upf[pst_at..iso_at] });
    const top = "create_power_domain PD_TOP -include_scope\n";
    const lo = "create_power_domain PD_LO -elements {lo_*}\n";
    const swapped = try std.mem.replaceOwned(u8, a, moved, top, "@");
    const reordered = try std.mem.replaceOwned(u8, a, try std.mem.replaceOwned(u8, a, swapped, lo, top), "@", lo);
    try testing.expect(!std.mem.eql(u8, moved, reordered));
    try testing.expectEqualDeep(want, try s.upf(reordered));
}

test "renaming every net and domain renames the intent and nothing else" {
    // Oracle: metamorphic. A prefix on every supply, domain and strategy
    // name in both spellings keeps UPF equal to JSON, and the count of
    // every table equal to the unrenamed one's.
    var s: Shared = .{};
    defer s.deinit();
    const a = s.arena.allocator();
    const names = [_][]const u8{ "VDD_SW", "VDDL", "VDD", "VSS", "PD_TOP", "PD_SW", "PD_LO", "iso_sw", "ret_sw" };
    var u: []const u8 = upf;
    var j: []const u8 = json;
    for (names) |n| {
        const to = try std.fmt.allocPrint(a, "x_{s}", .{n});
        u = try replaceWord(a, u, n, to);
        j = try replaceWord(a, j, n, to);
    }
    const renamed = try s.upf(u);
    try testing.expectEqualDeep(try s.json(j), renamed);
    const plain = try s.upf(upf);
    try testing.expectEqual(plain.supply.len, renamed.supply.len);
    try testing.expectEqual(plain.states.len, renamed.states.len);
    try testing.expect(renamed.supplyRole(s.strings.get("x_VDD_SW").?) != null);
}

/// `text` with every whole-word `from` (bounded by non-identifier bytes)
/// replaced by `to`.
fn replaceWord(a: std.mem.Allocator, text: []const u8, from: []const u8, to: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        const boundary_before = i == 0 or !isWord(text[i - 1]);
        const end = i + from.len;
        if (boundary_before and std.mem.startsWith(u8, text[i..], from) and (end == text.len or !isWord(text[end]))) {
            try out.appendSlice(a, to);
            i = end;
        } else {
            try out.append(a, text[i]);
            i += 1;
        }
    }
    return out.items;
}

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}
