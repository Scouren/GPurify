//! What a UPF file has declared so far, by name, and the reader's cursor.
//! In: the commands supply.zig and strategy.zig read. Out: the `Model`
//! tables lower.zig turns into intent requests. Every object is a row,
//! referenced by its `u32` index; names are compared once, when a command
//! names an object. Cites IEEE 1801-2015 clause 6 (the objects each
//! command creates) and 5.2 (supply sets and their `primary` handle).
//!
//! Contents:
//! - `pub const none`, `pub const Role`, `pub const SupplyRef = union(enum)`, `pub const PortOwner = union(enum)`
//! - `pub const Net`, `pub const Port`, `pub const SupplySet`, `pub const Domain`, `pub const Switch`, `pub const PortState`,
//!   `pub const Pst`, `pub const StateRow`, `pub const SetOn`, `pub const Isolation`, `pub const Retention`, `pub const Shifter`
//! - `pub const Model = struct`, `findNet`, `findPort`, `findSet`, `findDomain`, `findSwitch`, `findPst`
//! - `pub const Reader = struct`, `fail(r: *Reader, code: Code, comptime fmt: []const u8, args: anytype) Error`,
//!   `args(r: *Reader, comptime Opt: type, arity: std.EnumArray(Opt, tcl.Arity), words: []const []const u8) Error!tcl.Args(Opt)`,
//!   `positional(r: *Reader, a: anytype, n: usize) Error!void`, `required(r: *Reader, value: ?[]const u8, comptime option: []const u8) Error![]const u8`,
//!   `net(r: *Reader, name: []const u8) Error!u32`, `domain(r: *Reader, name: []const u8) Error!u32`, `pair(r: *Reader, value: []const u8, comptime option: []const u8) Error![2][]const u8`,
//!   `supplyRef(r: *Reader, name: []const u8) Error!SupplyRef`, `listOf(r: *Reader, value: []const u8) Error![]const []const u8`,
//!   `globsOf(r: *Reader, value: []const u8) Error![]const []const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const intent = @import("../intent/root.zig");
const Error = intent.Error;
const Diagnostic = intent.Diagnostic;
const CellRole = intent.CellRole;
const tcl = @import("../tcl/root.zig");
const Code = tcl.Code;
const Where = tcl.Where;

/// The sentinel of an absent row reference.
pub const none = std.math.maxInt(u32);

/// A supply named by a strategy or a power state: a supply net, a supply
/// set, or a domain's `primary` handle (`PD.primary`).
pub const SupplyRef = union(enum) { net: u32, set: u32, primary: u32 };

/// Whose port a port state is on: a supply port, or a switch's input or
/// output supply port (`sw/port`).
pub const PortOwner = union(enum) { port: u32, switch_input: u32, switch_output: u32 };

/// How a supply net is used: not yet said, as a power, as a ground.
pub const Role = enum { unused, power, ground };

/// A supply net (`create_supply_net`; CPF's `create_power_nets` and
/// `create_ground_nets` state its role).
pub const Net = struct { name: []const u8, role: Role = .unused };

/// A supply port (`create_supply_port`) and the net `connect_supply_net`
/// joined it to.
pub const Port = struct { name: []const u8, net: u32 = none };

/// A supply set (`create_supply_set`) and its power and ground functions.
pub const SupplySet = struct { name: []const u8, power: u32 = none, ground: u32 = none };

/// A power domain: its elements, its primary supplies as nets
/// (`set_domain_supply_net`) and as a set (`-supply {primary SS}`,
/// `associate_supply_set`).
pub const Domain = struct {
    name: []const u8,
    elements: std.ArrayList([]const u8) = .empty,
    power: u32 = none,
    ground: u32 = none,
    primary_set: u32 = none,
};

/// A power switch: its domain, its input and output supply ports and
/// their nets, its control nets.
pub const Switch = struct {
    name: []const u8,
    input_port: []const u8,
    input: u32,
    output_port: []const u8,
    output: u32,
    control: []const []const u8,
};

/// One `add_port_state` state: null `mv` is `off`.
pub const PortState = struct { owner: PortOwner, name: []const u8, mv: ?f64 };

/// A power state table (`create_pst`) over supply nets.
pub const Pst = struct { name: []const u8, supplies: []const u32 };

/// A power state, in the order the file declares them: a PST row
/// (`add_pst_state`, its supplies' state names), a supply set's state
/// turning its power off (`add_power_state ... power == OFF`), or a CPF
/// power mode's domains off (their primary power off).
pub const StateRow = struct {
    name: []const u8,
    where: Where,
    of: union(enum) { pst: struct { table: u32, values: []const []const u8 }, set_off: SupplyRef, domains_off: []const u32 },
};

/// A supply's FULL_ON voltage in one `add_power_state` state, mV.
pub const SetOn = struct { of: SupplyRef, power: ?f64, ground: ?f64, where: Where };

/// An isolation strategy, its supply and enable as stated so far.
pub const Isolation = struct { name: []const u8, domain: u32, supply: ?SupplyRef = null, enable: ?[]const u8 = null, where: Where };

/// A retention strategy, its supply and controls as stated so far.
pub const Retention = struct { name: []const u8, domain: u32, supply: ?SupplyRef = null, save: ?[]const u8 = null, restore: ?[]const u8 = null, where: Where };

/// A level-shifter strategy: read so `map_level_shifter_cell` and
/// `use_interface_cell` can name it.
pub const Shifter = struct { name: []const u8, domain: u32 };

/// Everything declared so far, every row in the reader's arena.
pub const Model = struct {
    nets: std.ArrayList(Net) = .empty,
    ports: std.ArrayList(Port) = .empty,
    sets: std.ArrayList(SupplySet) = .empty,
    domains: std.ArrayList(Domain) = .empty,
    switches: std.ArrayList(Switch) = .empty,
    port_states: std.ArrayList(PortState) = .empty,
    psts: std.ArrayList(Pst) = .empty,
    states: std.ArrayList(StateRow) = .empty,
    set_on: std.ArrayList(SetOn) = .empty,
    isolation: std.ArrayList(Isolation) = .empty,
    retention: std.ArrayList(Retention) = .empty,
    shifters: std.ArrayList(Shifter) = .empty,
    cells: std.EnumArray(CellRole, std.ArrayList([]const u8)) = .initFill(.empty),

    /// The supply net named `name`, if declared.
    pub fn findNet(m: *const Model, name: []const u8) ?u32 {
        return findName(Net, m.nets.items, name);
    }

    /// The supply port named `name`, if declared.
    pub fn findPort(m: *const Model, name: []const u8) ?u32 {
        return findName(Port, m.ports.items, name);
    }

    /// The supply set named `name`, if declared.
    pub fn findSet(m: *const Model, name: []const u8) ?u32 {
        return findName(SupplySet, m.sets.items, name);
    }

    /// The power domain named `name`, if declared.
    pub fn findDomain(m: *const Model, name: []const u8) ?u32 {
        return findName(Domain, m.domains.items, name);
    }

    /// The power switch named `name`, if declared.
    pub fn findSwitch(m: *const Model, name: []const u8) ?u32 {
        return findName(Switch, m.switches.items, name);
    }

    /// The power state table named `name`, if declared.
    pub fn findPst(m: *const Model, name: []const u8) ?u32 {
        return findName(Pst, m.psts.items, name);
    }
};

/// The reader: its arena, the model, the diagnostic, and where the
/// command being read sits.
pub const Reader = struct {
    arena: Allocator,
    diag: *Diagnostic,
    m: Model = .{},
    where: Where = .{ .file = "", .line = 0 },

    /// The diagnostic at the current command.
    pub fn fail(r: *Reader, code: Code, comptime fmt: []const u8, args_: anytype) Error {
        return tcl.fail(r.diag, code, r.where, fmt, args_);
    }

    /// The command's words after its name, read against `Opt`.
    pub fn args(r: *Reader, comptime Opt: type, arity: std.EnumArray(Opt, tcl.Arity), words: []const []const u8) Error!tcl.Args(Opt) {
        assert(words.len > 0);
        var out: tcl.Args(Opt) = .{};
        var bad: tcl.Bad = .{};
        tcl.parse(Opt, arity, r.arena, words[1..], &out, &bad) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Bad => return r.fail(bad.code, "{s} {s}: {s}", .{ words[0], bad.word, switch (bad.code) {
                .unknown_option => "an option this reader does not lower",
                .missing_value => "needs a value",
                else => "given twice",
            } }),
        };
        return out;
    }

    /// Exactly `n` positional words.
    pub fn positional(r: *Reader, a: anytype, n: usize) Error!void {
        if (a.positional.len != n) return r.fail(.positional, "takes {d} name(s), got {d}", .{ n, a.positional.len });
    }

    /// A required option's value.
    pub fn required(r: *Reader, value: ?[]const u8, comptime option: []const u8) Error![]const u8 {
        return value orelse r.fail(.missing_option, "needs -" ++ option, .{});
    }

    /// The supply net `name`.
    pub fn net(r: *Reader, name: []const u8) Error!u32 {
        return r.m.findNet(name) orelse r.fail(.undeclared, "{s} is no supply net (create_supply_net)", .{name});
    }

    /// The power domain `name`.
    pub fn domain(r: *Reader, name: []const u8) Error!u32 {
        return r.m.findDomain(name) orelse r.fail(.undeclared, "{s} is no power domain (create_power_domain)", .{name});
    }

    /// A two-element list such as `{port net}` or `{signal high}`.
    pub fn pair(r: *Reader, value: []const u8, comptime option: []const u8) Error![2][]const u8 {
        const items = tcl.list(r.arena, value) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadList => return r.fail(.bad_list, "-" ++ option ++ " {s}", .{value}),
        };
        if (items.len != 2) return r.fail(.bad_value, "-" ++ option ++ " {s}: needs two words", .{value});
        return .{ items[0], items[1] };
    }

    /// A supply set, a domain's `primary` handle, or else a supply net.
    pub fn supplyRef(r: *Reader, name: []const u8) Error!SupplyRef {
        if (r.m.findSet(name)) |s| return .{ .set = s };
        if (std.mem.endsWith(u8, name, ".primary")) return .{ .primary = try r.domain(name[0 .. name.len - ".primary".len]) };
        if (std.mem.indexOfScalar(u8, name, '.') != null) return r.fail(.not_lowered, "{s}: only a domain's primary handle is lowered", .{name});
        return .{ .net = try r.net(name) };
    }

    /// A Tcl list's elements, any number.
    pub fn listOf(r: *Reader, value: []const u8) Error![]const []const u8 {
        return tcl.list(r.arena, value) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadList => return r.fail(.bad_list, "{s}", .{value}),
        };
    }

    /// A list of names or globs, at least one.
    pub fn globsOf(r: *Reader, value: []const u8) Error![]const []const u8 {
        const items = try r.listOf(value);
        if (items.len == 0) return r.fail(.bad_value, "an empty list", .{});
        return items;
    }
};

// ---- private ----

fn findName(comptime T: type, rows: []const T, name: []const u8) ?u32 {
    for (rows, 0..) |row, k| if (std.mem.eql(u8, row.name, name)) return @intCast(k);
    return null;
}
