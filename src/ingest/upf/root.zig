//! The IEEE 1801 (UPF) reader. In: a UPF file, by path (its `load_upf`
//! files read in place, relative to it) or as bytes. Out: the
//! `DesignIntent` the JSON spelling of the same intent gives, through the
//! one `Builder`; or a coded diagnostic `file:line: E<code> ...` naming the
//! first command, option or form outside the subset read. Nothing is
//! skipped silently: a command this reader does not lower is refused by
//! name (E201), an option by name (E202).
//!
//! Edition: IEEE 1801-2015 (UPF 3.0). The commands read are 1801-2009's
//! and -2013's too, except `add_power_state -supply_expr` (2013 on);
//! 1801-2018 (UPF 3.1) changed none of them in the forms read here (it
//! deprecates the PST commands in favour of `add_power_state`; both are
//! read). Written from public tutorial and vendor material, not the
//! standard's text: the semantics marked "unconfirmed" in
//! docs/src/reference/design-intent.md are this reader's reading.
//!
//! Contents:
//! - `pub fn readUpf(arena: Allocator, gpa: Allocator, files: Files, sub_path: []const u8, strings: *StrTable, diag: *Diagnostic) Error!DesignIntent`
//! - `pub fn parseUpf(arena: Allocator, gpa: Allocator, source: []const u8, strings: *StrTable, diag: *Diagnostic) Error!DesignIntent`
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
const model = @import("model.zig");
const Reader = model.Reader;
const supply = @import("supply.zig");
const strategy = @import("strategy.zig");
const lower = @import("lower.zig");

/// Every command the reader reads; any other is refused by name.
pub const Command = enum {
    upf_version,
    set_scope,
    load_upf,
    set_design_top,
    create_supply_port,
    create_supply_net,
    connect_supply_net,
    create_supply_set,
    associate_supply_set,
    create_power_domain,
    set_domain_supply_net,
    create_power_switch,
    map_power_switch,
    add_port_state,
    create_pst,
    add_pst_state,
    add_power_state,
    set_isolation,
    set_isolation_control,
    map_isolation_cell,
    set_retention,
    set_retention_control,
    map_retention_cell,
    set_level_shifter,
    map_level_shifter_cell,
    use_interface_cell,
    define_isolation_cell,
    define_retention_cell,
    define_level_shifter_cell,
    define_always_on_cell,
    define_power_switch_cell,
    set_design_attributes,
    set_port_attributes,
};

/// The reader as `tcl.runScript` calls it: one command at a time.
const Dispatch = struct {
    r: *Reader,

    pub fn command(d: *const Dispatch, words: []const []const u8, where: Where) Error!?[]const u8 {
        assert(words.len > 0);
        const r = d.r;
        r.where = where;
        const cmd = std.meta.stringToEnum(Command, words[0]) orelse return r.fail(.unknown_command, "{s}: a command this reader does not lower", .{words[0]});
        switch (cmd) {
            .upf_version => try version(r, words),
            .set_scope => try scope(r, words),
            .load_upf => return try loadUpf(r, words),
            .set_design_top => if (words.len != 2) return r.fail(.positional, "set_design_top takes one name", .{}),
            .create_supply_port => try supply.createSupplyPort(r, words),
            .create_supply_net => try supply.createSupplyNet(r, words),
            .connect_supply_net => try supply.connectSupplyNet(r, words),
            .create_supply_set => try supply.createSupplySet(r, words),
            .associate_supply_set => try supply.associateSupplySet(r, words),
            .create_power_domain => try supply.createPowerDomain(r, words),
            .set_domain_supply_net => try supply.setDomainSupplyNet(r, words),
            .create_power_switch => try supply.createPowerSwitch(r, words),
            .map_power_switch => try supply.mapPowerSwitch(r, words),
            .add_port_state => try supply.addPortState(r, words),
            .create_pst => try supply.createPst(r, words),
            .add_pst_state => try supply.addPstState(r, words),
            .add_power_state => try supply.addPowerState(r, words),
            .set_isolation => try strategy.setIsolation(r, words),
            .set_isolation_control => try strategy.setIsolationControl(r, words),
            .map_isolation_cell => try strategy.mapCell(r, .isolation, words),
            .set_retention => try strategy.setRetention(r, words),
            .set_retention_control => try strategy.setRetentionControl(r, words),
            .map_retention_cell => try strategy.mapCell(r, .retention, words),
            .set_level_shifter => try strategy.setLevelShifter(r, words),
            .map_level_shifter_cell => try strategy.mapCell(r, .level_shifter, words),
            .use_interface_cell => try strategy.useInterfaceCell(r, words),
            .define_isolation_cell => try strategy.defineCell(r, .isolation, words),
            .define_retention_cell => try strategy.defineCell(r, .retention, words),
            .define_level_shifter_cell => try strategy.defineCell(r, .level_shifter, words),
            .define_always_on_cell => try strategy.defineCell(r, .always_on, words),
            .define_power_switch_cell => try strategy.defineCell(r, .power_switch, words),
            // ponytail: no attribute of these two names a cell role or a
            // supply the checks read; define_*_cell states the roles.
            .set_design_attributes, .set_port_attributes => return r.fail(.not_lowered, "{s}: no attribute it sets is lowered; state cell roles with define_*_cell", .{words[0]}),
        }
        return null;
    }
};

/// Reads the UPF file `sub_path` under `files` and every file it loads.
pub fn readUpf(arena: Allocator, gpa: Allocator, files: Files, sub_path: []const u8, strings: *StrTable, diag: *Diagnostic) Error!DesignIntent {
    assert(sub_path.len > 0);
    return run(arena, gpa, files, .{ .path = sub_path }, strings, diag);
}

/// Reads UPF from bytes; `load_upf` is refused (there is no directory).
pub fn parseUpf(arena: Allocator, gpa: Allocator, source: []const u8, strings: *StrTable, diag: *Diagnostic) Error!DesignIntent {
    return run(arena, gpa, .{}, .{ .bytes = .{ .name = "<upf>", .text = source } }, strings, diag);
}

// ---- private ----

fn run(arena: Allocator, gpa: Allocator, files: Files, input: tcl.Input, strings: *StrTable, diag: *Diagnostic) Error!DesignIntent {
    var r: Reader = .{ .arena = arena, .diag = diag };
    var vars: tcl.Vars = .empty;
    try tcl.runScript(arena, files, &vars, input, 0, diag, &Dispatch{ .r = &r });
    var b: Builder = .{};
    try lower.lower(&r, &b);
    var out: DesignIntent = .{};
    try b.supplies(arena, gpa, strings, diag, &out);
    try b.power(arena, gpa, strings, diag, &out);
    assert(out.supply_net.len == out.supply.len);
    return out;
}

/// `upf_version v` (6, upf_version): the editions whose forms are read.
fn version(r: *Reader, words: []const []const u8) Error!void {
    if (words.len != 2) return r.fail(.positional, "upf_version takes one version", .{});
    for ([_][]const u8{ "1.0", "2.0", "2.1", "3.0", "3.1" }) |v| if (std.mem.eql(u8, words[1], v)) return;
    return r.fail(.not_lowered, "upf_version {s}: 1.0 to 3.1 are read", .{words[1]});
}

/// `set_scope .` or `/` (6, set_scope): the top; a scope below it would
/// prefix every element, which is not lowered.
fn scope(r: *Reader, words: []const []const u8) Error!void {
    if (words.len != 2) return r.fail(.positional, "set_scope takes one instance", .{});
    if (!std.mem.eql(u8, words[1], ".") and !std.mem.eql(u8, words[1], "/")) return r.fail(.not_lowered, "set_scope {s}: only the top scope is lowered", .{words[1]});
}

/// `load_upf file` (6, load_upf): the file read in place. `-scope` and
/// `-version` are refused.
fn loadUpf(r: *Reader, words: []const []const u8) Error![]const u8 {
    const Opt = enum {};
    const a = try r.args(Opt, .init(.{}), words);
    try r.positional(a, 1);
    return a.positional[0];
}
