//! The UPF commands that declare supplies, domains, switches and power
//! states. In: one command's words. Out: rows appended to the reader's
//! `Model`, or the command refused. Each command cites its IEEE 1801-2015
//! clause 6 subclause by name; the edition followed is 1801-2015 (UPF
//! 3.0), whose forms here are also 1801-2009's and -2013's, except
//! `add_power_state -supply_expr`, which is 2013 on. Worked from public
//! tutorial and vendor material, not the standard's text: the PST
//! commands, `-on_state` lists and the `` `{FULL_ON, v} `` value form as
//! the ISLPED 2014 UPF tutorial and the DVCon UPF papers write them.
//!
//! Contents:
//! - `pub fn createSupplyPort(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn createSupplyNet(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn connectSupplyNet(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn createSupplySet(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn associateSupplySet(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn createPowerDomain(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn setDomainSupplyNet(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn createPowerSwitch(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn mapPowerSwitch(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn addPortState(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn createPst(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn addPstState(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn addPowerState(r: *Reader, words: []const []const u8) Error!void`

const std = @import("std");
const assert = std.debug.assert;
const intent = @import("../intent/root.zig");
const Error = intent.Error;
const tcl = @import("../tcl/root.zig");
const Arity = tcl.Arity;
const model = @import("model.zig");
const Reader = model.Reader;
const PortOwner = model.PortOwner;
const SupplyRef = model.SupplyRef;
const none = model.none;

/// One function's value in a supply expression.
const FnValue = union(enum) { off, on: f64 };

/// `create_supply_port name [-domain d] [-direction in|out]` (6,
/// create_supply_port): a supply port; its states reach the net
/// `connect_supply_net` joins it to.
pub fn createSupplyPort(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { domain, direction };
    const a = try r.args(Opt, .init(.{ .domain = .value, .direction = .value }), words);
    try r.positional(a, 1);
    if (a.one(.domain)) |d| _ = try r.domain(d);
    if (a.one(.direction)) |d| if (!oneOf(d, &.{ "in", "out", "inout" })) return r.fail(.bad_value, "-direction {s}", .{d});
    const name = a.positional[0];
    if (r.m.findPort(name) != null) return r.fail(.redeclared, "supply port {s} is declared twice", .{name});
    try r.m.ports.append(r.arena, .{ .name = name });
}

/// `create_supply_net name [-domain d] [-reuse]` (6, create_supply_net):
/// a supply net, one per name (`-reuse` names an existing one again).
pub fn createSupplyNet(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { domain, reuse };
    const a = try r.args(Opt, .init(.{ .domain = .value, .reuse = .flag }), words);
    try r.positional(a, 1);
    if (a.one(.domain)) |d| _ = try r.domain(d);
    const name = a.positional[0];
    if (r.m.findNet(name) != null) {
        if (a.has(.reuse)) return;
        return r.fail(.redeclared, "supply net {s} is declared twice (without -reuse)", .{name});
    }
    if (a.has(.reuse)) return r.fail(.undeclared, "-reuse of {s}, which is no supply net yet", .{name});
    try r.m.nets.append(r.arena, .{ .name = name });
}

/// `connect_supply_net net [-ports {p..}] [-pins {p..}]` (6,
/// connect_supply_net): joins supply ports to a net. Pin connections are
/// read, not lowered: the layout's connectivity is what the checks see.
/// `-cells` and the other forms are refused.
pub fn connectSupplyNet(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { ports, pins };
    const a = try r.args(Opt, .init(.{ .ports = .value, .pins = .value }), words);
    try r.positional(a, 1);
    const net = try r.net(a.positional[0]);
    if (a.one(.pins)) |p| _ = try r.globsOf(p);
    const ports = a.one(.ports) orelse {
        if (!a.has(.pins)) return r.fail(.missing_option, "needs -ports or -pins", .{});
        return;
    };
    for (try r.globsOf(ports)) |name| {
        const p = r.m.findPort(name) orelse return r.fail(.undeclared, "{s} is no supply port (create_supply_port)", .{name});
        const port = &r.m.ports.items[p];
        if (port.net != none and port.net != net) return r.fail(.contradiction, "supply port {s} is joined to two nets", .{name});
        port.net = net;
    }
}

/// `create_supply_set name -function {power|ground net}.. [-update]` (6,
/// create_supply_set): a supply set's power and ground nets. Other
/// functions (the bias nets) are refused.
pub fn createSupplySet(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { function, update };
    const a = try r.args(Opt, .init(.{ .function = .repeated, .update = .flag }), words);
    try r.positional(a, 1);
    const name = a.positional[0];
    const found = r.m.findSet(name);
    if (a.has(.update) and found == null) return r.fail(.undeclared, "-update of {s}, which is no supply set", .{name});
    if (!a.has(.update) and found != null) return r.fail(.redeclared, "supply set {s} is declared twice", .{name});
    const at = found orelse at: {
        try r.m.sets.append(r.arena, .{ .name = name });
        break :at @as(u32, @intCast(r.m.sets.items.len - 1));
    };
    for (a.all(.function)) |f| {
        const fn_name, const net_name = try r.pair(f, "function");
        const net = try r.net(net_name);
        const set = &r.m.sets.items[at];
        const slot = if (std.mem.eql(u8, fn_name, "power")) &set.power else if (std.mem.eql(u8, fn_name, "ground")) &set.ground else return r.fail(.not_lowered, "-function {s}: only power and ground are lowered", .{fn_name});
        if (slot.* != none and slot.* != net) return r.fail(.contradiction, "supply set {s}: {s} is given two nets", .{ name, fn_name });
        slot.* = net;
    }
}

/// `associate_supply_set set -handle PD.primary` (6,
/// associate_supply_set): a domain's primary supplies are the set's.
pub fn associateSupplySet(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { handle };
    const a = try r.args(Opt, .init(.{ .handle = .value }), words);
    try r.positional(a, 1);
    const set = r.m.findSet(a.positional[0]) orelse return r.fail(.undeclared, "{s} is no supply set", .{a.positional[0]});
    const handle = try r.required(a.one(.handle), "handle");
    if (!std.mem.endsWith(u8, handle, ".primary")) return r.fail(.not_lowered, "-handle {s}: only a domain's primary handle is lowered", .{handle});
    try setPrimary(r, try r.domain(handle[0 .. handle.len - ".primary".len]), set);
}

/// `create_power_domain name [-elements {..}] [-include_scope] [-supply
/// {primary [set]}] [-update]` (6, create_power_domain). The element `.`
/// and `-include_scope` name the scope itself, lowered as no member glob.
pub fn createPowerDomain(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { elements, include_scope, supply, update };
    const a = try r.args(Opt, .init(.{ .elements = .value, .include_scope = .flag, .supply = .repeated, .update = .flag }), words);
    try r.positional(a, 1);
    const name = a.positional[0];
    const found = r.m.findDomain(name);
    if (a.has(.update) and found == null) return r.fail(.undeclared, "-update of {s}, which is no power domain", .{name});
    if (!a.has(.update) and found != null) return r.fail(.redeclared, "power domain {s} is declared twice", .{name});
    const at = found orelse at: {
        try r.m.domains.append(r.arena, .{ .name = name });
        break :at @as(u32, @intCast(r.m.domains.items.len - 1));
    };
    if (a.one(.elements)) |e| for (try r.globsOf(e)) |glob| {
        if (!std.mem.eql(u8, glob, ".")) try r.m.domains.items[at].elements.append(r.arena, glob);
    };
    for (a.all(.supply)) |s| {
        const items = try r.listOf(s);
        if (items.len == 0 or !std.mem.eql(u8, items[0], "primary")) return r.fail(.not_lowered, "-supply {s}: only the primary handle is lowered", .{s});
        if (items.len > 2) return r.fail(.bad_value, "-supply {s}", .{s});
        if (items.len == 2) try setPrimary(r, at, r.m.findSet(items[1]) orelse return r.fail(.undeclared, "{s} is no supply set", .{items[1]}));
    }
}

/// `set_domain_supply_net PD -primary_power_net n -primary_ground_net g`
/// (6, set_domain_supply_net).
pub fn setDomainSupplyNet(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { primary_power_net, primary_ground_net };
    const a = try r.args(Opt, .init(.{ .primary_power_net = .value, .primary_ground_net = .value }), words);
    try r.positional(a, 1);
    const d = &r.m.domains.items[try r.domain(a.positional[0])];
    const power = try r.net(try r.required(a.one(.primary_power_net), "primary_power_net"));
    const ground = try r.net(try r.required(a.one(.primary_ground_net), "primary_ground_net"));
    if ((d.power != none and d.power != power) or (d.ground != none and d.ground != ground)) return r.fail(.contradiction, "power domain {s} is given two primary supplies", .{d.name});
    d.power = power;
    d.ground = ground;
}

/// `create_power_switch name -domain d -input_supply_port {p net}
/// -output_supply_port {p net} -control_port {p net}.. -on_state {..}..
/// [-off_state {..}..]` (6, create_power_switch): one input, the output
/// virtual. The on and off state expressions are read, not lowered.
pub fn createPowerSwitch(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { domain, input_supply_port, output_supply_port, control_port, on_state, off_state };
    const a = try r.args(Opt, .init(.{ .domain = .value, .input_supply_port = .repeated, .output_supply_port = .value, .control_port = .repeated, .on_state = .repeated, .off_state = .repeated }), words);
    try r.positional(a, 1);
    const name = a.positional[0];
    if (r.m.findSwitch(name) != null) return r.fail(.redeclared, "power switch {s} is declared twice", .{name});
    _ = try r.domain(try r.required(a.one(.domain), "domain"));
    const inputs = a.all(.input_supply_port);
    if (inputs.len != 1) return r.fail(.not_lowered, "power switch {s} has {d} input supply ports; one is lowered", .{ name, inputs.len });
    const in_port, const in_net = try r.pair(inputs[0], "input_supply_port");
    const out_port, const out_net = try r.pair(try r.required(a.one(.output_supply_port), "output_supply_port"), "output_supply_port");
    const control = try r.arena.alloc([]const u8, a.all(.control_port).len);
    for (a.all(.control_port), control) |c, *net| _, net.* = try r.pair(c, "control_port");
    for (a.all(.on_state)) |s| try stateList(r, s, "on_state");
    for (a.all(.off_state)) |s| try stateList(r, s, "off_state");
    try r.m.switches.append(r.arena, .{ .name = name, .input_port = in_port, .input = try r.net(in_net), .output_port = out_port, .output = try r.net(out_net), .control = control });
}

/// `map_power_switch sw -domain d -lib_cells {..}` (6, map_power_switch):
/// the cells that implement a switch.
pub fn mapPowerSwitch(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { domain, lib_cells };
    const a = try r.args(Opt, .init(.{ .domain = .value, .lib_cells = .value }), words);
    try r.positional(a, 1);
    if (r.m.findSwitch(a.positional[0]) == null) return r.fail(.undeclared, "{s} is no power switch", .{a.positional[0]});
    _ = try r.domain(try r.required(a.one(.domain), "domain"));
    try r.m.cells.getPtr(.power_switch).appendSlice(r.arena, try r.globsOf(try r.required(a.one(.lib_cells), "lib_cells")));
}

/// `add_port_state port -state {name value}..` (6, add_port_state): a
/// supply port's (or `switch/port`'s) states; a value is `off` or volts,
/// one or `min nom max` (the nominal kept).
pub fn addPortState(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { state };
    const a = try r.args(Opt, .init(.{ .state = .repeated }), words);
    try r.positional(a, 1);
    const owner = try portOwner(r, a.positional[0]);
    if (a.all(.state).len == 0) return r.fail(.missing_option, "needs -state", .{});
    for (a.all(.state)) |s| {
        const items = try r.listOf(s);
        if (items.len != 2 and items.len != 4) return r.fail(.bad_value, "-state {s}: a name, then off or one or three voltages", .{s});
        const mv: ?f64 = if (items.len == 2 and std.ascii.eqlIgnoreCase(items[1], "off")) null else try volts(r, items[items.len / 2]);
        try r.m.port_states.append(r.arena, .{ .owner = owner, .name = items[0], .mv = mv });
    }
}

/// `create_pst table -supplies {..}` (6, create_pst): a power state table
/// over supply nets, supply ports (their net) and switch ports.
pub fn createPst(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { supplies };
    const a = try r.args(Opt, .init(.{ .supplies = .value }), words);
    try r.positional(a, 1);
    const name = a.positional[0];
    if (r.m.findPst(name) != null) return r.fail(.redeclared, "power state table {s} is declared twice", .{name});
    const names = try r.globsOf(try r.required(a.one(.supplies), "supplies"));
    const nets = try r.arena.alloc(u32, names.len);
    for (names, nets) |n, *net| net.* = r.m.findNet(n) orelse netOfOwner(r, try portOwner(r, n)) orelse
        return r.fail(.undeclared, "supply port {s} is joined to no supply net", .{n});
    try r.m.psts.append(r.arena, .{ .name = name, .supplies = nets });
}

/// `add_pst_state name -pst table -state {s..}` (6, add_pst_state): one
/// power state, a state name per supply of the table, in its order.
pub fn addPstState(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { pst, state };
    const a = try r.args(Opt, .init(.{ .pst = .value, .state = .value }), words);
    try r.positional(a, 1);
    const table_name = try r.required(a.one(.pst), "pst");
    const table = r.m.findPst(table_name) orelse return r.fail(.undeclared, "{s} is no power state table", .{table_name});
    const values = try r.globsOf(try r.required(a.one(.state), "state"));
    const width = r.m.psts.items[table].supplies.len;
    if (values.len != width) return r.fail(.bad_value, "-state names {d} states for {d} supplies", .{ values.len, width });
    try r.m.states.append(r.arena, .{ .name = a.positional[0], .where = r.where, .of = .{ .pst = .{ .table = table, .values = values } } });
}

/// `add_power_state set -state {name -supply_expr {..} [-simstate s]}..`
/// (6, add_power_state, 1801-2013 on): a supply set's states. A state
/// turning the power function `OFF` is a power state with that net off;
/// `FULL_ON` states give the voltages. Domain states (`-domain`,
/// `-logic_expr`) are refused; `-simstate` is read, not lowered.
pub fn addPowerState(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { state, supply, update };
    const a = try r.args(Opt, .init(.{ .state = .repeated, .supply = .flag, .update = .flag }), words);
    try r.positional(a, 1);
    const of = try r.supplyRef(a.positional[0]);
    if (of == .net) return r.fail(.not_lowered, "add_power_state on {s}: a supply set or PD.primary is lowered", .{a.positional[0]});
    for (a.all(.state)) |s| {
        const items = try r.listOf(s);
        if (items.len == 0) return r.fail(.bad_value, "-state {{}}", .{});
        var expr: ?[]const u8 = null;
        var k: usize = 1;
        while (k < items.len) : (k += 2) {
            if (k + 1 >= items.len) return r.fail(.missing_value, "-state {s}: {s} needs a value", .{ items[0], items[k] });
            if (std.mem.eql(u8, items[k], "-supply_expr")) {
                expr = items[k + 1];
            } else if (!std.mem.eql(u8, items[k], "-simstate")) return r.fail(.not_lowered, "-state {s}: {s}", .{ items[0], items[k] });
        }
        const e = expr orelse return r.fail(.missing_option, "-state {s} needs -supply_expr", .{items[0]});
        const power, const ground = try supplyExpr(r, e);
        if (power) |p| if (p == .off) {
            try r.m.states.append(r.arena, .{ .name = try std.fmt.allocPrint(r.arena, "{s}.{s}", .{ a.positional[0], items[0] }), .where = r.where, .of = .{ .set_off = of } });
            continue;
        };
        try r.m.set_on.append(r.arena, .{ .of = of, .power = onVolts(power), .ground = onVolts(ground), .where = r.where });
    }
}

// ---- private ----

fn oneOf(word: []const u8, words: []const []const u8) bool {
    for (words) |w| if (std.mem.eql(u8, w, word)) return true;
    return false;
}

/// A domain's primary supply set; a second, different one contradicts.
fn setPrimary(r: *Reader, domain: u32, set: u32) Error!void {
    const d = &r.m.domains.items[domain];
    if (d.primary_set != none and d.primary_set != set) return r.fail(.contradiction, "power domain {s} is given two primary supply sets", .{d.name});
    d.primary_set = set;
}

/// Volts written as a number, in mV.
fn volts(r: *Reader, word: []const u8) Error!f64 {
    return tcl.millivolts(word) orelse r.fail(.bad_value, "{s} is not a voltage", .{word});
}

/// A switch's `-on_state`/`-off_state` list: a name and at least one more word.
fn stateList(r: *Reader, value: []const u8, comptime option: []const u8) Error!void {
    const items = try r.listOf(value);
    if (items.len < 2) return r.fail(.bad_value, "-" ++ option ++ " {s}: a name and its expression", .{value});
}

/// A supply port by name, or a switch's input or output port as `sw/port`.
fn portOwner(r: *Reader, name: []const u8) Error!PortOwner {
    if (r.m.findPort(name)) |p| return .{ .port = p };
    const slash = std.mem.lastIndexOfScalar(u8, name, '/') orelse return r.fail(.undeclared, "{s} is no supply port", .{name});
    const sw = r.m.findSwitch(name[0..slash]) orelse return r.fail(.undeclared, "{s} is no supply port or switch port", .{name});
    const port = name[slash + 1 ..];
    const s = r.m.switches.items[sw];
    if (std.mem.eql(u8, port, s.input_port)) return .{ .switch_input = sw };
    if (std.mem.eql(u8, port, s.output_port)) return .{ .switch_output = sw };
    return r.fail(.undeclared, "{s}: switch {s} has no supply port {s}", .{ name, s.name, port });
}

/// The supply net a port owner is on, null for an unjoined supply port.
fn netOfOwner(r: *const Reader, owner: PortOwner) ?u32 {
    return switch (owner) {
        .port => |p| if (r.m.ports.items[p].net == none) null else r.m.ports.items[p].net,
        .switch_input => |s| r.m.switches.items[s].input,
        .switch_output => |s| r.m.switches.items[s].output,
    };
}

fn onVolts(v: ?FnValue) ?f64 {
    const value = v orelse return null;
    return switch (value) {
        .on => |mv| mv,
        .off => null,
    };
}

/// `power == `{FULL_ON, 1.8}` && ground == `{FULL_ON, 0}`` and the like:
/// each function at `OFF` or `FULL_ON` volts. Anything else (another
/// state, another operator) is refused; a ground `OFF` too.
fn supplyExpr(r: *Reader, expr: []const u8) Error!struct { ?FnValue, ?FnValue } {
    const cleaned = try r.arena.dupe(u8, expr);
    for (cleaned) |*c| if (c.* == '`' or c.* == '{' or c.* == '}' or c.* == ',') {
        c.* = ' ';
    };
    var it = std.mem.tokenizeAny(u8, cleaned, " \t\n\r");
    var power: ?FnValue = null;
    var ground: ?FnValue = null;
    while (true) {
        const name = it.next() orelse return r.fail(.bad_value, "-supply_expr {s}: empty", .{expr});
        const op = it.next() orelse "";
        const state = it.next() orelse "";
        if (!std.mem.eql(u8, op, "==")) return r.fail(.not_lowered, "-supply_expr {s}: only fn == state terms joined by && are lowered", .{expr});
        const value: FnValue = if (std.mem.eql(u8, state, "OFF")) .off else if (std.mem.eql(u8, state, "FULL_ON"))
            .{ .on = try volts(r, it.next() orelse return r.fail(.bad_value, "-supply_expr {s}: FULL_ON needs a voltage", .{expr})) }
        else
            return r.fail(.not_lowered, "-supply_expr {s}: state {s}", .{ expr, state });
        if (std.mem.eql(u8, name, "power")) {
            power = value;
        } else if (std.mem.eql(u8, name, "ground") and value == .on) {
            ground = value;
        } else return r.fail(.not_lowered, "-supply_expr {s}: {s} == {s}", .{ expr, name, state });
        const join = it.next() orelse break;
        if (!std.mem.eql(u8, join, "&&")) return r.fail(.not_lowered, "-supply_expr {s}: only && joins terms", .{expr});
    }
    assert(power != null or ground != null);
    return .{ power, ground };
}
