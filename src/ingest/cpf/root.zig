//! The Si2 CPF reader. In: a CPF file, by path (its `include` files read
//! in place, relative to it) or as bytes. Out: the `DesignIntent` the JSON
//! and UPF spellings of the same intent give: the commands append to the
//! UPF reader's model (rules.zig), which the UPF lowering turns into
//! `Builder` requests. A command outside the subset is refused by name
//! (E201), an option by name (E202), with the file and line.
//!
//! Edition: CPF 1.1; CPF 2.0 keeps every form read here. One flat design:
//! a second `set_design` before `end_design` (a hierarchical CPF) is
//! refused. Written from public tutorial and vendor material, not the
//! specification's text.
//!
//! Contents:
//! - `pub fn readCpf(arena: Allocator, gpa: Allocator, files: Files, sub_path: []const u8, strings: *StrTable, diag: *Diagnostic) Error!DesignIntent`
//! - `pub fn parseCpf(arena: Allocator, gpa: Allocator, source: []const u8, strings: *StrTable, diag: *Diagnostic) Error!DesignIntent`
//! - `pub const Command = enum`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrTable = geom.StrTable;
const intent = @import("../intent/root.zig");
const Error = intent.Error;
const Diagnostic = intent.Diagnostic;
const DesignIntent = intent.DesignIntent;
const Files = intent.Files;
const Builder = intent.Builder;
const tcl = @import("../tcl/root.zig");
const Where = tcl.Where;
const model = @import("../upf/model.zig");
const Reader = model.Reader;
const strategy = @import("../upf/strategy.zig");
const lower = @import("../upf/lower.zig");
const rules = @import("rules.zig");
const Cpf = rules.Cpf;

/// Every command the reader reads; any other is refused by name.
pub const Command = enum {
    set_cpf_version,
    set_hierarchy_separator,
    set_design,
    end_design,
    include,
    define_library_set,
    create_power_nets,
    create_ground_nets,
    create_power_domain,
    update_power_domain,
    create_nominal_condition,
    update_nominal_condition,
    create_power_mode,
    create_isolation_rule,
    update_isolation_rules,
    create_state_retention_rule,
    update_state_retention_rules,
    create_level_shifter_rule,
    update_level_shifter_rules,
    create_power_switch_rule,
    update_power_switch_rule,
    create_global_connection,
    define_isolation_cell,
    define_state_retention_cell,
    define_level_shifter_cell,
    define_always_on_cell,
    define_power_switch_cell,
};

/// The reader as `tcl.runScript` calls it, and where it is in the design.
const Dispatch = struct {
    c: Cpf,
    design: enum { before, open, closed } = .before,
    top: []const u8 = "",

    pub fn command(d: *Dispatch, words: []const []const u8, where: Where) Error!?[]const u8 {
        assert(words.len > 0);
        const r = d.c.r;
        r.where = where;
        const cmd = std.meta.stringToEnum(Command, words[0]) orelse return r.fail(.unknown_command, "{s}: a command this reader does not lower", .{words[0]});
        const c = &d.c;
        switch (cmd) {
            .set_cpf_version => try version(r, words),
            .set_hierarchy_separator => if (words.len != 2 or words[1].len != 1) return r.fail(.bad_value, "set_hierarchy_separator takes one character", .{}),
            .set_design => try d.setDesign(words),
            .end_design => {
                if (d.design != .open) return r.fail(.undeclared, "end_design with no set_design open", .{});
                if (words.len > 2) return r.fail(.positional, "end_design takes at most the design's name", .{});
                d.design = .closed;
            },
            .include => {
                if (words.len != 2) return r.fail(.positional, "include takes one file", .{});
                return words[1];
            },
            .define_library_set, .update_nominal_condition, .create_global_connection => try readOnly(r, cmd, words),
            .create_power_nets => try rules.createNets(c, .power, words),
            .create_ground_nets => try rules.createNets(c, .ground, words),
            .create_power_domain => try rules.createPowerDomain(c, words),
            .update_power_domain => try rules.updatePowerDomain(c, words),
            .create_nominal_condition => try rules.createNominalCondition(c, words),
            .create_power_mode => try rules.createPowerMode(c, words),
            .create_isolation_rule => try rules.createIsolationRule(c, words),
            .update_isolation_rules => try rules.updateIsolationRules(c, words),
            .create_state_retention_rule => try rules.createRetentionRule(c, words),
            .update_state_retention_rules => try rules.updateRetentionRules(c, words),
            .create_level_shifter_rule => try rules.createLevelShifterRule(c, words),
            .update_level_shifter_rules => try rules.updateLevelShifterRules(c, words),
            .create_power_switch_rule => try rules.createPowerSwitchRule(c, words),
            .update_power_switch_rule => try rules.updatePowerSwitchRule(c, words),
            .define_isolation_cell => try strategy.defineCell(r, .isolation, words),
            .define_state_retention_cell => try strategy.defineCell(r, .retention, words),
            .define_level_shifter_cell => try strategy.defineCell(r, .level_shifter, words),
            .define_always_on_cell => try strategy.defineCell(r, .always_on, words),
            .define_power_switch_cell => try strategy.defineCell(r, .power_switch, words),
        }
        return null;
    }

    /// `set_design top [-ports {..}]`: one flat design.
    fn setDesign(d: *Dispatch, words: []const []const u8) Error!void {
        const r = d.c.r;
        const Opt = enum { ports };
        const a = try r.args(Opt, .init(.{ .ports = .value }), words);
        try r.positional(a, 1);
        if (d.design != .before) return r.fail(.not_lowered, "set_design {s}: a second design (a hierarchical CPF) is not lowered", .{a.positional[0]});
        d.design = .open;
        d.top = a.positional[0];
    }
};

/// Reads the CPF file `sub_path` under `files` and every file it includes.
pub fn readCpf(arena: Allocator, gpa: Allocator, files: Files, sub_path: []const u8, strings: *StrTable, diag: *Diagnostic) Error!DesignIntent {
    assert(sub_path.len > 0);
    return run(arena, gpa, files, .{ .path = sub_path }, strings, diag);
}

/// Reads CPF from bytes; `include` is refused (there is no directory).
pub fn parseCpf(arena: Allocator, gpa: Allocator, source: []const u8, strings: *StrTable, diag: *Diagnostic) Error!DesignIntent {
    return run(arena, gpa, .{}, .{ .bytes = .{ .name = "<cpf>", .text = source } }, strings, diag);
}

// ---- private ----

fn run(arena: Allocator, gpa: Allocator, files: Files, input: tcl.Input, strings: *StrTable, diag: *Diagnostic) Error!DesignIntent {
    var r: Reader = .{ .arena = arena, .diag = diag };
    var vars: tcl.Vars = .empty;
    var d: Dispatch = .{ .c = .{ .r = &r } };
    try tcl.runScript(arena, files, &vars, input, 0, diag, &d);
    if (d.design == .open) return r.fail(.missing_option, "set_design {s} has no end_design", .{d.top});
    try d.c.finish();
    var b: Builder = .{};
    try lower.lower(&r, &b);
    var out: DesignIntent = .{};
    try b.supplies(arena, gpa, strings, diag, &out);
    try b.power(arena, gpa, strings, diag, &out);
    assert(out.supply_net.len == out.supply.len);
    return out;
}

/// `set_cpf_version v`: the editions whose forms are read.
fn version(r: *Reader, words: []const []const u8) Error!void {
    if (words.len != 2) return r.fail(.positional, "set_cpf_version takes one version", .{});
    for ([_][]const u8{ "1.0", "1.0e", "1.1", "2.0" }) |v| if (std.mem.eql(u8, words[1], v)) return;
    return r.fail(.not_lowered, "set_cpf_version {s}: 1.0 to 2.0 are read", .{words[1]});
}

/// Commands read for their shape only: library sets, the condition's
/// library binding, and global connections (the layout's connectivity is
/// what the checks see).
fn readOnly(r: *Reader, cmd: Command, words: []const []const u8) Error!void {
    const Opt = enum { name, libraries, library_set, net, pins, domain, instances };
    const a = try r.args(Opt, .init(.{ .name = .value, .libraries = .value, .library_set = .value, .net = .value, .pins = .value, .domain = .value, .instances = .value }), words);
    try r.positional(a, 0);
    switch (cmd) {
        .define_library_set => _ = try r.listOf(try r.required(a.one(.libraries), "libraries")),
        .update_nominal_condition => _ = try r.required(a.one(.name), "name"),
        .create_global_connection => {
            _ = try r.net(try r.required(a.one(.net), "net"));
            _ = try r.globsOf(try r.required(a.one(.pins), "pins"));
        },
        else => unreachable,
    }
}
