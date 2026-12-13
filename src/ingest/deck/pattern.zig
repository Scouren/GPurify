//! Circuit patterns (the `pattern` statement): a named small circuit the
//! ERC kinds `esd_stage`, `rail_clamp` and `pattern_bounds` look for, as
//! devices of a kind and model glob whose terminals join named nets. The
//! outer nets are written after the name; every other net is the
//! pattern's own. One `chain` per pattern repeats its body from `lo` to
//! `hi` times between two nets, `in` and `out` naming a stage's ends.
//! An own net marked `open` may carry more terminals than the pattern's.
//! A part may bound its measures (`w`, `l`, `nf`, `area`). The deck states
//! them and the compiled deck stores them as written, one table for both;
//! the check side expands chains. In: the parser's appends. Out: the
//! columns and the first thing wrong with them. The language:
//! docs/src/reference/deck/pattern.md.
//!
//! Contents:
//! - `pub const max_patterns`, `max_parts`, `max_terminals`, `max_nets`, `max_stages`, `max_expanded`
//! - `pub const BoundParam = enum(u8) { w, l, nf, area }`, `pub const Sense = enum(u8) { at_least, at_most }`
//! - `pub const Chain = struct { lo, hi, from, to }`, `Chain.none`
//! - `pub const Patterns = struct`, `count(t) usize`, `find(t, name) ?u32`, `partsOf(t, pattern) [2]u32`,
//!   `netsOf(t, pattern) []const []const u8`, `termsOf(t, part) []const u8`, `boundsOf(t, part) [2]u32`
//! - `pub fn terminalsFit(kind: DeviceKind, n: usize) bool`, `pub fn isBody(kind: DeviceKind, pos: usize) bool`
//! - `pub fn problem(t: *const Patterns, arena: Allocator) Allocator.Error!?[]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const DeviceKind = @import("tables.zig").DeviceKind;

/// The most patterns one deck states.
pub const max_patterns = 1 << 10;
/// The most parts one pattern writes, a chain's body counted once.
pub const max_parts = 16;
/// The most terminals one part names.
pub const max_terminals = 8;
/// The most net names one pattern writes, outer and its own.
pub const max_nets = 32;
/// The most stages a chain repeats: IHP's I/O rail clamp trigger is 26
/// resistors in series (sg13g2_RCClampResistor).
pub const max_stages = 32;
/// The most devices a pattern holds with its chain at its longest: the
/// bound on one search's depth.
pub const max_expanded = 32;

/// What a bound measures on a matched part: its summed width, its length,
/// its summed finger count, or its summed area.
pub const BoundParam = enum(u8) { w, l, nf, area };

/// A bound's direction: the measure at least, or at most, the value.
pub const Sense = enum(u8) { at_least, at_most };

/// A pattern's chain: its body repeated `lo` to `hi` times from net `from`
/// to net `to` (indices into the pattern's nets). `hi == 0`: no chain.
pub const Chain = struct {
    lo: u8,
    hi: u8,
    from: u8,
    to: u8,

    /// A pattern with no chain.
    pub const none: Chain = .{ .lo = 0, .hi = 0, .from = 0, .to = 0 };
};

/// Every pattern of a deck, as written. Per pattern: its name, how many of
/// its first nets are outer, how many of the own nets after them are open
/// (`open`), its nets (CSR by `net_start`), its parts (CSR
/// by `part_start`) and its chain. Per part: its kind, model glob (`*`
/// any run, `?` one character), whether it is in the chain's body, its
/// terminals' nets (indices into its pattern's nets, CSR by `term_start`)
/// and its bounds (CSR by `bound_start`). Per bound: what, which way, and
/// the value in grid units (a length), square grid units (an area) or a
/// count. Lists grow in the parse arena; a CSR start column is one longer
/// than its owner's once a row is pushed.
pub const Patterns = struct {
    name: std.ArrayList([]const u8) = .empty,
    outer: std.ArrayList(u8) = .empty,
    open: std.ArrayList(u8) = .empty,
    net_start: std.ArrayList(u32) = .empty,
    net_name: std.ArrayList([]const u8) = .empty,
    part_start: std.ArrayList(u32) = .empty,
    chain: std.ArrayList(Chain) = .empty,
    part_kind: std.ArrayList(DeviceKind) = .empty,
    part_model: std.ArrayList([]const u8) = .empty,
    part_in_chain: std.ArrayList(bool) = .empty,
    term_start: std.ArrayList(u32) = .empty,
    term: std.ArrayList(u8) = .empty,
    bound_start: std.ArrayList(u32) = .empty,
    bound_param: std.ArrayList(BoundParam) = .empty,
    bound_sense: std.ArrayList(Sense) = .empty,
    bound_value: std.ArrayList(i64) = .empty,

    /// How many patterns the table holds.
    pub fn count(t: *const Patterns) usize {
        assert(t.outer.items.len == t.name.items.len and t.open.items.len == t.name.items.len);
        assert(t.chain.items.len == t.name.items.len);
        return t.name.items.len;
    }

    /// The row of the pattern named `name`, or null.
    pub fn find(t: *const Patterns, name: []const u8) ?u32 {
        for (t.name.items, 0..) |n, i| if (std.mem.eql(u8, n, name)) return @intCast(i);
        return null;
    }

    /// Pattern `pattern`'s parts, `[from, to)`.
    pub fn partsOf(t: *const Patterns, pattern: usize) [2]u32 {
        assert(pattern < t.count());
        return .{ t.part_start.items[pattern], t.part_start.items[pattern + 1] };
    }

    /// Pattern `pattern`'s net names, outer first.
    pub fn netsOf(t: *const Patterns, pattern: usize) []const []const u8 {
        assert(pattern < t.count());
        return t.net_name.items[t.net_start.items[pattern]..t.net_start.items[pattern + 1]];
    }

    /// Part `part`'s terminals' nets.
    pub fn termsOf(t: *const Patterns, part: usize) []const u8 {
        assert(part < t.part_kind.items.len);
        return t.term.items[t.term_start.items[part]..t.term_start.items[part + 1]];
    }

    /// Part `part`'s bounds, `[from, to)`.
    pub fn boundsOf(t: *const Patterns, part: usize) [2]u32 {
        assert(part < t.part_kind.items.len);
        return .{ t.bound_start.items[part], t.bound_start.items[part + 1] };
    }
};

/// A part of `kind` may name `n` terminals: a MOS gate, source, drain and
/// optionally bulk; a bipolar base, emitter, collector; a two-pin device
/// its two pins (a diode anode first); a cell one or more.
pub fn terminalsFit(kind: DeviceKind, n: usize) bool {
    return switch (kind) {
        .mos => n == 3 or n == 4,
        .bjt => n == 3,
        .resistor, .capacitor => n == 2 or n == 3,
        .diode, .inductor => n == 2,
        .cell => n >= 1 and n <= max_terminals,
    };
}

/// A `kind` part's terminal `pos` is its body: a MOS's bulk, a resistor's
/// or capacitor's third pin (its well or substrate). No net's degree
/// counts a body, and a part written without one matches a device with one.
pub fn isBody(kind: DeviceKind, pos: usize) bool {
    assert(pos < max_terminals);
    const body = switch (kind) {
        .mos => pos == 3,
        .resistor, .capacitor => pos == 2,
        .bjt, .diode, .inductor, .cell => false,
    };
    assert(!body or pos >= 2);
    return body;
}

/// The first thing wrong with `t`, or null: a column of the wrong length,
/// a name twice, a capacity passed, a terminal count its kind does not
/// take, a bound its kind does not measure, a net no part joins, `in` or
/// `out` outside a chain's body or missing from it, a chain's own net used
/// outside it or marked open, a chain's parts not written together, or a
/// pattern whose parts are not one connected circuit. The
/// parser refuses each as it reads; a table built otherwise is checked here.
pub fn problem(t: *const Patterns, arena: Allocator) Allocator.Error!?[]const u8 {
    const n = t.name.items.len;
    const parts = t.part_kind.items.len;
    const pattern_starts = (n == 0 and t.net_start.items.len <= 1 and t.part_start.items.len <= 1) or (t.net_start.items.len == n + 1 and t.part_start.items.len == n + 1);
    if (t.outer.items.len != n or t.open.items.len != n or t.chain.items.len != n or !pattern_starts) return "pattern: a column of the wrong length";
    const part_starts = (parts == 0 and t.term_start.items.len <= 1 and t.bound_start.items.len <= 1) or (t.term_start.items.len == parts + 1 and t.bound_start.items.len == parts + 1);
    if (t.part_model.items.len != parts or t.part_in_chain.items.len != parts or !part_starts) return "pattern: a part column of the wrong length";
    if (t.bound_param.items.len != t.bound_sense.items.len or t.bound_param.items.len != t.bound_value.items.len) return "pattern: a bound column of the wrong length";
    if (!ascends(t.net_start.items, t.net_name.items.len) or !ascends(t.part_start.items, parts) or !ascends(t.term_start.items, t.term.items.len) or !ascends(t.bound_start.items, t.bound_param.items.len)) return "pattern: a start column out of order";
    if (n > max_patterns) return try std.fmt.allocPrint(arena, "a deck states at most {d} patterns", .{max_patterns});
    for (0..n) |i| {
        if (try patternProblem(t, arena, i)) |why| return why;
    }
    return null;
}

// ---- private ----

fn patternProblem(t: *const Patterns, arena: Allocator, i: usize) Allocator.Error!?[]const u8 {
    const name = t.name.items[i];
    for (t.name.items[0..i]) |other| if (std.mem.eql(u8, other, name)) return try std.fmt.allocPrint(arena, "pattern {s}: stated twice", .{name});
    const nets = t.netsOf(i);
    const outer = t.outer.items[i];
    const open = t.open.items[i];
    if (nets.len > max_nets or @as(usize, outer) + open > nets.len) return try std.fmt.allocPrint(arena, "pattern {s}: at most {d} nets, the outer and open ones among them", .{ name, max_nets });
    for (nets, 0..) |a, k| for (nets[0..k]) |b| if (std.mem.eql(u8, a, b)) return try std.fmt.allocPrint(arena, "pattern {s}: net {s} named twice", .{ name, a });
    const from, const to = t.partsOf(i);
    if (to <= from or to - from > max_parts) return try std.fmt.allocPrint(arena, "pattern {s}: 1 to {d} parts", .{ name, max_parts });
    const chain = t.chain.items[i];
    var body: u32 = 0;
    var joined: [max_nets]u8 = undefined;
    for (&joined, 0..) |*j, k| j.* = @intCast(k);
    var used: [max_nets]u8 = @splat(0); // bit 0 outside the body, bit 1 inside
    var runs: u32 = 0; // chain-body runs among the parts: one at most
    for (from..to) |part| {
        if (t.part_in_chain.items[part] and (part == from or !t.part_in_chain.items[part - 1])) runs += 1;
        const terms = t.termsOf(part);
        const kind = t.part_kind.items[part];
        if (!terminalsFit(kind, terms.len)) return try std.fmt.allocPrint(arena, "pattern {s}: a {t} part takes {s} nets, not {d}", .{ name, kind, takes(kind), terms.len });
        if (t.part_model.items[part].len == 0) return try std.fmt.allocPrint(arena, "pattern {s}: an empty model glob", .{name});
        const in_chain = t.part_in_chain.items[part];
        body += @intFromBool(in_chain);
        for (terms) |net| {
            if (net >= nets.len) return try std.fmt.allocPrint(arena, "pattern {s}: a terminal on no net", .{name});
            used[net] |= if (in_chain) 2 else 1;
            union_(&joined, terms[0], net);
        }
        const b_from, const b_to = t.boundsOf(part);
        for (t.bound_param.items[b_from..b_to]) |param| if (!measures(kind, param)) return try std.fmt.allocPrint(arena, "pattern {s}: a {t} part has no {t}", .{ name, kind, param });
    }
    if (runs > 1) return try std.fmt.allocPrint(arena, "pattern {s}: a chain's parts are written together", .{name});
    const stages: u32 = if (chain.hi == 0) 1 else chain.hi;
    if (chain.hi == 0 and body > 0) return try std.fmt.allocPrint(arena, "pattern {s}: a chain part outside a chain", .{name});
    if (chain.hi > 0) {
        if (chain.lo == 0 or chain.lo > chain.hi or chain.hi > max_stages) return try std.fmt.allocPrint(arena, "pattern {s}: a chain repeats 1 to {d} times, low first", .{ name, max_stages });
        if (body == 0) return try std.fmt.allocPrint(arena, "pattern {s}: an empty chain", .{name});
        if (chain.from >= nets.len or chain.to >= nets.len or chain.from == chain.to) return try std.fmt.allocPrint(arena, "pattern {s}: a chain runs between two different nets", .{name});
        used[chain.from] |= 1;
        used[chain.to] |= 1;
    }
    if ((to - from - body) + stages * body > max_expanded) return try std.fmt.allocPrint(arena, "pattern {s}: at most {d} devices with its chain at its longest", .{ name, max_expanded });
    for (nets, 0..) |net, k| {
        const io = std.mem.eql(u8, net, "in") or std.mem.eql(u8, net, "out");
        if (used[k] == 0) return try std.fmt.allocPrint(arena, "pattern {s}: net {s} joins no part", .{ name, net });
        if (io and (k < outer or used[k] != 2)) return try std.fmt.allocPrint(arena, "pattern {s}: `{s}` names a chain stage's end, inside a chain only", .{ name, net });
        if (!io and k >= outer and used[k] == 3) return try std.fmt.allocPrint(arena, "pattern {s}: net {s} is a chain's own, used outside it", .{ name, net });
        if (k >= outer and k < outer + open and (io or used[k] & 1 == 0)) return try std.fmt.allocPrint(arena, "pattern {s}: open net {s} is a chain's own; only a net outside a chain may be open", .{ name, net });
    }
    if (chain.hi > 0) {
        const in = indexOf(nets, "in") orelse return try std.fmt.allocPrint(arena, "pattern {s}: a chain's body joins `in` and `out`", .{name});
        const out = indexOf(nets, "out") orelse return try std.fmt.allocPrint(arena, "pattern {s}: a chain's body joins `in` and `out`", .{name});
        union_(&joined, in, chain.from);
        union_(&joined, out, chain.to);
    }
    const root = find(&joined, 0);
    for (0..nets.len) |k| if (find(&joined, @intCast(k)) != root) return try std.fmt.allocPrint(arena, "pattern {s}: its parts are not one connected circuit", .{name});
    return null;
}

/// `starts` rises from 0 to `end`, or is empty with `end` 0.
fn ascends(starts: []const u32, end: usize) bool {
    if (starts.len == 0) return end == 0;
    if (starts[0] != 0 or starts[starts.len - 1] != end) return false;
    for (starts[1..], starts[0 .. starts.len - 1]) |b, a| if (b < a) return false;
    return true;
}

fn takes(kind: DeviceKind) []const u8 {
    return switch (kind) {
        .mos => "3 or 4",
        .bjt => "3",
        .resistor, .capacitor => "2 or 3",
        .diode, .inductor => "2",
        .cell => "1 or more",
    };
}

/// A matched part of `kind` has measure `param`: `w` and `l` on MOS and
/// resistors, `nf` on MOS, `area` on any device but a cell.
fn measures(kind: DeviceKind, param: BoundParam) bool {
    return switch (param) {
        .w, .l => kind == .mos or kind == .resistor,
        .nf => kind == .mos,
        .area => kind != .cell,
    };
}

fn indexOf(nets: []const []const u8, name: []const u8) ?u8 {
    for (nets, 0..) |n, k| if (std.mem.eql(u8, n, name)) return @intCast(k);
    return null;
}

fn find(joined: *[max_nets]u8, k: u8) u8 {
    var at = k;
    var steps: u32 = 0;
    while (joined[at] != at) : (steps += 1) {
        assert(steps < max_nets);
        at = joined[at];
    }
    return at;
}

fn union_(joined: *[max_nets]u8, a: u8, b: u8) void {
    if (a >= max_nets or b >= max_nets) return;
    const ra = find(joined, a);
    const rb = find(joined, b);
    joined[@max(ra, rb)] = @min(ra, rb);
}

// ---- tests ----

/// A one-pattern table for the tests: nets `nets` (`outer` of them outer)
/// and `parts` as (kind, terminals, in chain), with `chain`.
fn single(arena: Allocator, nets: []const []const u8, outer: u8, parts: []const struct { DeviceKind, []const u8, bool }, chain: Chain) !Patterns {
    var t: Patterns = .{};
    try t.name.append(arena, "p");
    try t.outer.append(arena, outer);
    try t.open.append(arena, 0);
    try t.net_start.appendSlice(arena, &.{ 0, @intCast(nets.len) });
    try t.net_name.appendSlice(arena, nets);
    try t.part_start.appendSlice(arena, &.{ 0, @intCast(parts.len) });
    try t.chain.append(arena, chain);
    try t.term_start.append(arena, 0);
    try t.bound_start.append(arena, 0);
    for (parts) |part| {
        try t.part_kind.append(arena, part[0]);
        try t.part_model.append(arena, "*");
        try t.part_in_chain.append(arena, part[2]);
        try t.term.appendSlice(arena, part[1]);
        try t.term_start.append(arena, @intCast(t.term.items.len));
        try t.bound_start.append(arena, 0);
    }
    return t;
}

test "a pattern is one connected circuit whose chain links in to out" {
    // Oracle: hand-built tables against the rules the doc comment states.
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const inverter_chain = try single(a, &.{ "power", "ground", "trig", "gate", "in", "out" }, 2, &.{
        .{ .resistor, &.{ 0, 2 }, false },
        .{ .capacitor, &.{ 2, 1 }, false },
        .{ .mos, &.{ 4, 0, 5 }, true },
        .{ .mos, &.{ 4, 1, 5 }, true },
        .{ .mos, &.{ 3, 1, 0 }, false },
    }, .{ .lo = 1, .hi = 3, .from = 2, .to = 3 });
    try std.testing.expect(try problem(&inverter_chain, a) == null);
    // Two separate resistors are two circuits.
    const apart = try single(a, &.{ "a", "b", "c", "d" }, 2, &.{ .{ .resistor, &.{ 0, 1 }, false }, .{ .resistor, &.{ 2, 3 }, false } }, .none);
    try std.testing.expect(std.mem.endsWith(u8, (try problem(&apart, a)).?, "not one connected circuit"));
    // `in` outside a chain, and a diode with three nets.
    const stray = try single(a, &.{ "a", "in" }, 1, &.{.{ .resistor, &.{ 0, 1 }, false }}, .none);
    try std.testing.expect(std.mem.indexOf(u8, (try problem(&stray, a)).?, "inside a chain only") != null);
    const three = try single(a, &.{ "a", "b", "c" }, 3, &.{.{ .diode, &.{ 0, 1, 2 }, false }}, .none);
    try std.testing.expect(std.mem.indexOf(u8, (try problem(&three, a)).?, "takes 2 nets") != null);
    // A resistor names its body or not, never a fourth net.
    const bodied = try single(a, &.{ "a", "b", "c" }, 3, &.{.{ .resistor, &.{ 0, 1, 2 }, false }}, .none);
    try std.testing.expect(try problem(&bodied, a) == null);
    const four = try single(a, &.{ "a", "b", "c", "d" }, 4, &.{.{ .resistor, &.{ 0, 1, 2, 3 }, false }}, .none);
    try std.testing.expect(std.mem.indexOf(u8, (try problem(&four, a)).?, "takes 2 or 3 nets") != null);
    // A chain of 15 inverters is 30 devices, 33 with the three parts around it.
    var long = inverter_chain;
    long.chain.items[0].hi = 15;
    try std.testing.expect(std.mem.indexOf(u8, (try problem(&long, a)).?, "at most 32 devices") != null);
    long.chain.items[0].hi = 14;
    try std.testing.expect(try problem(&long, a) == null);
}

test "only an own net outside a chain may be open" {
    // Oracle: hand-built tables against the rule the doc comment states.
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var rc = try single(a, &.{ "power", "ground", "t" }, 2, &.{
        .{ .resistor, &.{ 0, 2 }, false },
        .{ .capacitor, &.{ 2, 1 }, false },
    }, .none);
    rc.open.items[0] = 1;
    try std.testing.expect(try problem(&rc, a) == null);
    // Net m lives inside the chain only: each stage has its own copy.
    var two = try single(a, &.{ "a", "b", "m", "in", "out" }, 2, &.{
        .{ .resistor, &.{ 3, 2 }, true },
        .{ .resistor, &.{ 2, 4 }, true },
    }, .{ .lo = 1, .hi = 2, .from = 0, .to = 1 });
    try std.testing.expect(try problem(&two, a) == null);
    two.open.items[0] = 1;
    try std.testing.expect(std.mem.indexOf(u8, (try problem(&two, a)).?, "open net m is a chain's own") != null);
    // More open nets than own nets.
    rc.open.items[0] = 2;
    try std.testing.expect(std.mem.indexOf(u8, (try problem(&rc, a)).?, "outer and open ones") != null);
}
