//! One side of one compared cell pair as the comparison reads it: the
//! cell's own devices and those of every cell inlined into it, then one
//! device of kind `cell` per placement of a paired cell kept whole, on the
//! nets its pins land on (catalog LVS-010, LVS-017). The builders
//! (layout_graph.zig, reference_graph.zig) append rows; `finish` drops the
//! pins of a kept placement that reach nothing in the parent, so both
//! sides compare a placement by the pins its parent uses. A port of the
//! top on such a pin alone keeps it no pin: it stays the child's own port,
//! which no series merge crosses.
//!
//! Six questions:
//! 1. In/out: projected cells' device rows and placements' pins → a
//!    `CellGraph`: an `lvs.Graph` and, per cell device, its pair and per
//!    terminal the child pin it stands for.
//! 2. How many: devices as the cell and its inlined cells hold, plus one
//!    per kept placement; terminals as many.
//! 3. How wide: rows `u32` (an `lvs.Graph`'s), pins `u32` (a layout net
//!    class or a port position), `none` the sentinel.
//! 4. Access: appended in order, then read by row.
//! 5. Lifetime: one LVS stage, in its arena.
//! 6. Parallel: none; one pair at a time.
//!
//! Contents:
//! - `pub const none`, `pub const CellGraph = struct`, `CellGraph.cellCount(c: *const CellGraph) u32`,
//!   `CellGraph.pinsOf(c: *const CellGraph, k: u32) [2]u32`
//! - `pub const Use = enum`, `pub const Port = struct`
//! - `pub const Builder = struct`, `Builder.freshNet`, `Builder.appendDevices`, `Builder.addCell`, `Builder.finish`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const lvs = @import("check").lvs;
const Graph = lvs.Graph;
const no_net = lvs.graph.no_net;

/// No pair, pin or net.
pub const none: u32 = std.math.maxInt(u32);

/// One side of a compared pair (module doc). Device rows `[0, own)` are
/// drawn or stated devices; row `own + k` is cell device `k`, whose
/// terminals are rows `pinsOf(k)` of the graph's terminal columns, `pin`
/// parallel to them from the first. A pair below the top has one more
/// row, its own pins (`Builder.finish`).
pub const CellGraph = struct {
    g: Graph = .{},
    own: u32 = 0,
    cell_pair: std.ArrayList(u32) = .empty,
    pin: std.ArrayList(u32) = .empty,
    /// Per graph net, the compared cell's own net it is (a layout net
    /// class, a reference net rank), `none` for an inlined cell's.
    net_of: std.ArrayList(u32) = .empty,
    /// Per own device row: the cell it was drawn or stated in and its row
    /// there (a `DeviceId`, a netlist device row), for names.
    origin_cell: std.ArrayList(u32) = .empty,
    origin_row: std.ArrayList(u32) = .empty,

    pub fn cellCount(c: *const CellGraph) u32 {
        return @intCast(c.cell_pair.items.len);
    }

    /// Cell device `k`'s terminal rows, `[from, to)` of the graph's
    /// terminal columns.
    pub fn pinsOf(c: *const CellGraph, k: u32) [2]u32 {
        assert(k < c.cellCount());
        return .{ c.g.device_terminal_start.items[c.own + k], c.g.device_terminal_start.items[c.own + k + 1] };
    }
};

/// What reaches a cell's pin from outside, weakest first: nothing; a port
/// of the top and no device, which stops a series merge as the flat
/// comparison's ports do and pairs nothing; a parent's wiring.
pub const Use = enum(u8) {
    unused,
    top_port,
    joined,

    /// The stronger of the two.
    fn raise(u: *Use, by: Use) void {
        if (@backingInt(by) > @backingInt(u.*)) u.* = by;
    }
};

/// A port net of a cell graph and what reaches it.
pub const Port = struct { net: u32, use: Use };

/// Appends a side's rows; `finish` makes the `CellGraph`.
pub const Builder = struct {
    out: CellGraph = .{},
    nets: u32 = 0,
    net_name: std.ArrayList(?StrId) = .empty,
    /// Cell devices, kept apart until `finish`: pair, model, and CSR
    /// terminals `(net, pin, role)`.
    cells: std.ArrayList(struct { pair: u32, model: StrId }) = .empty,
    cell_term_start: std.ArrayList(u32) = .empty,
    cell_term: std.ArrayList(struct { net: u32, pin: u32, role: u16 }) = .empty,
    /// Set by the side's builder: per pin of the compared pair, its graph
    /// net; for the top, its port nets.
    pin_net: []const u32 = &.{},
    top_ports: []const u32 = &.{},

    /// A new net of the graph, its own-cell net `of` (or `none`), named.
    pub fn freshNet(b: *Builder, arena: Allocator, of: u32, name: ?StrId) Allocator.Error!u32 {
        const net = b.nets;
        b.nets += 1;
        try b.out.net_of.append(arena, of);
        try b.net_name.append(arena, name);
        assert(b.out.net_of.items.len == b.nets);
        return net;
    }

    /// Appends every device of `src`, its net `n` on graph net
    /// `net_map[n]` (`no_net` stays), each from `cell`, row by row.
    pub fn appendDevices(b: *Builder, arena: Allocator, src: *const Graph, net_map: []const u32, cell: u32) Allocator.Error!void {
        assert(net_map.len == src.netCount());
        const g = &b.out.g;
        assert(g.device_kind.items.len == b.out.origin_cell.items.len);
        if (g.device_terminal_start.items.len == 0) try g.device_terminal_start.append(arena, 0);
        if (g.device_param_start.items.len == 0) try g.device_param_start.append(arena, 0);
        try g.device_kind.appendSlice(arena, src.device_kind.items);
        try g.device_model.appendSlice(arena, src.device_model.items);
        for (0..src.deviceCount()) |d| {
            const t = src.terminalsOf(@intCast(d));
            for (t.nets, t.roles) |n, role| {
                try g.terminal_net.append(arena, if (n == no_net) no_net else net_map[n]);
                try g.terminal_role.append(arena, role);
            }
            try g.device_terminal_start.append(arena, @intCast(g.terminal_net.items.len));
            try g.param.appendSlice(arena, src.paramsOf(@intCast(d)));
            try g.device_param_start.append(arena, @intCast(g.param.items.len));
            try b.out.origin_cell.append(arena, cell);
            try b.out.origin_row.append(arena, @intCast(d));
        }
    }

    /// One placement of pair `pair` kept whole: a cell device of `model`
    /// whose terminal `i` is on graph net `nets[i]`, standing for child pin
    /// `pins[i]`, with pin role `roles[i]` (rewritten later on the layout).
    pub fn addCell(b: *Builder, arena: Allocator, pair: u32, model: StrId, nets: []const u32, pins: []const u32, roles: []const u16) Allocator.Error!void {
        assert(nets.len == pins.len and pins.len == roles.len);
        if (b.cell_term_start.items.len == 0) try b.cell_term_start.append(arena, 0);
        try b.cells.append(arena, .{ .pair = pair, .model = model });
        for (nets, pins, roles) |n, p, r| {
            assert(n < b.nets);
            try b.cell_term.append(arena, .{ .net = n, .pin = p, .role = r });
        }
        try b.cell_term_start.append(arena, @intCast(b.cell_term.items.len));
    }

    /// The graph, `ports` its port nets (the strongest of repeats counts).
    /// `joined[q]` is each pin of pair `q`'s representative
    /// (`context.joinedInto`; empty: each its own). A cell device's
    /// terminals on a net that nothing but its own pins of one
    /// representative reach are dropped, and the net with them, unless the
    /// net is a `.joined` port; of its terminals of one representative on
    /// one net, one is kept. `used[q][pin]` is raised to `.joined` for each
    /// kept, to `.top_port` for each dropped with a `.top_port` net. With
    /// `pins_model`, the cell's pins are one more device of that model, the
    /// last, one terminal per `.joined` port net, all of one role: what a
    /// parent connects to a placed cell is then told from what it does not,
    /// as the flat comparison tells them by the parent's devices.
    pub fn finish(b: *Builder, arena: Allocator, ports_in: []const Port, used: []const []Use, pins_model: ?StrId, joined: []const []const u32) Allocator.Error!CellGraph {
        const g = &b.out.g;
        if (g.device_terminal_start.items.len == 0) try g.device_terminal_start.append(arena, 0);
        if (g.device_param_start.items.len == 0) try g.device_param_start.append(arena, 0);
        b.out.own = g.deviceCount();
        if (b.cell_term_start.items.len == 0) try b.cell_term_start.append(arena, 0);
        const port = try arena.alloc(Use, b.nets);
        @memset(port, .unused);
        var ports: std.ArrayList(u32) = .empty;
        for (ports_in) |p| {
            if (p.use == .unused) continue;
            if (port[p.net] == .unused) try ports.append(arena, p.net);
            port[p.net].raise(p.use);
        }
        const reach = try arena.alloc(u32, b.nets);
        @memset(reach, 0);
        for (g.terminal_net.items) |n| if (n != no_net) {
            reach[n] += 1;
        };
        for (b.cell_term.items) |t| reach[t.net] += 1;
        const lost = try arena.alloc(bool, b.nets);
        @memset(lost, false);
        // Per net, for the device at hand: the representative of its pins
        // there (`mixed` for several) and how many.
        const mixed = none - 1;
        const rep_on = try arena.alloc(u32, b.nets);
        const count_on = try arena.alloc(u32, b.nets);
        for (b.cells.items, 0..) |c, k| {
            const terms = b.cell_term.items[b.cell_term_start.items[k]..b.cell_term_start.items[k + 1]];
            const reps = if (joined.len > c.pair and joined[c.pair].len != 0) joined[c.pair] else &.{};
            for (terms) |t| rep_on[t.net] = none;
            for (terms) |t| {
                const r = if (reps.len != 0) reps[t.pin] else t.pin;
                if (rep_on[t.net] == none) {
                    rep_on[t.net] = r;
                    count_on[t.net] = 0;
                } else if (rep_on[t.net] != r) rep_on[t.net] = mixed;
                count_on[t.net] += 1;
            }
            try g.device_kind.append(arena, .cell);
            try g.device_model.append(arena, c.model);
            const from = g.terminal_net.items.len;
            const pin_from = b.out.pin.items.len;
            for (terms) |t| {
                const r = if (reps.len != 0) reps[t.pin] else t.pin;
                if (port[t.net] != .joined and rep_on[t.net] != mixed and count_on[t.net] == reach[t.net]) {
                    lost[t.net] = true;
                    used[c.pair][t.pin].raise(port[t.net]);
                    continue;
                }
                const seen = for (g.terminal_net.items[from..], b.out.pin.items[pin_from..]) |n, pin| {
                    if (n == t.net and (if (reps.len != 0) reps[pin] else pin) == r) break true;
                } else false;
                if (seen) continue;
                try g.terminal_net.append(arena, t.net);
                try g.terminal_role.append(arena, .{ .pin = t.role });
                try b.out.pin.append(arena, t.pin);
                used[c.pair][t.pin] = .joined;
            }
            try g.device_terminal_start.append(arena, @intCast(g.terminal_net.items.len));
            try g.device_param_start.append(arena, @intCast(g.param.items.len));
            try b.out.cell_pair.append(arena, c.pair);
        }
        if (pins_model) |model| {
            try g.device_kind.append(arena, .cell);
            try g.device_model.append(arena, model);
            for (ports.items) |n| if (port[n] == .joined) {
                try g.terminal_net.append(arena, n);
                try g.terminal_role.append(arena, .{ .pin = 0 });
            };
            try g.device_terminal_start.append(arena, @intCast(g.terminal_net.items.len));
            try g.device_param_start.append(arena, @intCast(g.param.items.len));
        }
        assert(g.deviceCount() == b.out.own + b.out.cellCount() + @intFromBool(pins_model != null));
        // Nets left bare by a dropped pin go; the rest keep their order.
        const renumber = try arena.alloc(u32, b.nets);
        var kept: u32 = 0;
        for (renumber, lost, 0..) |*r, bare, n| {
            r.* = if (bare) none else kept;
            if (bare) continue;
            b.out.net_of.items[kept] = b.out.net_of.items[n];
            try g.net_name.append(arena, b.net_name.items[n]);
            kept += 1;
        }
        b.out.net_of.shrinkRetainingCapacity(kept);
        for (g.terminal_net.items) |*n| if (n.* != no_net) {
            n.* = renumber[n.*];
            assert(n.* != none);
        };
        for (ports.items) |n| if (!lost[n]) try g.port_net.append(arena, renumber[n]);
        try lvs.graph.transposeInto(arena, g, kept);
        g.assertValid();
        return b.out;
    }
};

// ---- tests ----

test "a placement's pin on a net nothing else reaches is dropped with its net" {
    // Oracle: hand-worked. One resistor on nets a, b; a cell device with
    // pins on b (shared with the resistor) and c (nothing else): pin c
    // goes, and with it net c; a port d with nothing on it stays.
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var src: Graph = .{};
    try src.device_kind.append(arena, .resistor);
    try src.device_model.append(arena, @fromBackingInt(0));
    try src.device_terminal_start.appendSlice(arena, &.{ 0, 2 });
    try src.terminal_net.appendSlice(arena, &.{ 0, 1 });
    try src.terminal_role.appendSlice(arena, &.{ .{ .pin = 0 }, .{ .pin = 0 } });
    try src.device_param_start.appendSlice(arena, &.{ 0, 0 });
    try src.net_name.appendSlice(arena, &.{ null, null });
    try lvs.graph.transposeInto(arena, &src, 2);
    var b: Builder = .{};
    var nets: [4]u32 = undefined;
    for (&nets) |*n| n.* = try b.freshNet(arena, none, null);
    try b.appendDevices(arena, &src, nets[0..2], 7);
    try b.addCell(arena, 3, @fromBackingInt(1), &.{ nets[1], nets[2] }, &.{ 10, 11 }, &.{ 0, 1 });
    var pins: [12]Use = @splat(.unused);
    var other: [12]Use = @splat(.unused);
    const c = try b.finish(arena, &.{.{ .net = nets[3], .use = .joined }}, &.{ &other, &other, &other, &pins }, null, &.{});
    try std.testing.expectEqual(3, c.g.netCount());
    var want: [12]Use = @splat(.unused);
    want[10] = .joined;
    try std.testing.expectEqualSlices(Use, &want, &pins);
    try std.testing.expect(std.mem.allEqual(Use, &other, .unused));
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 1 }, c.g.terminal_net.items);
    try std.testing.expectEqualSlices(u32, &.{2}, c.g.port_net.items);
    try std.testing.expectEqual(1, c.own);
    try std.testing.expectEqualSlices(u32, &.{10}, c.pin.items);
}

test "two pins of one placement on a net of their own go when the cell joins them, and stay when it does not" {
    // Oracle: hand-worked. A cell device of pair 0 with pins 0 and 1 on
    // net a and nothing else there: when every placement joins them (one
    // representative) the parent's net is the child's own, and both go
    // with it; as two representatives they join two child nets, and stay.
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][]const u32{ &.{ 0, 0 }, &.{ 0, 1 } }, [_]u32{ 0, 2 }) |reps, kept| {
        var b: Builder = .{};
        const a = try b.freshNet(arena, none, null);
        try b.addCell(arena, 0, @fromBackingInt(0), &.{ a, a }, &.{ 0, 1 }, &.{ 0, 1 });
        var used: [2]Use = @splat(.unused);
        const c = try b.finish(arena, &.{}, &.{&used}, null, &.{reps});
        try std.testing.expectEqual(kept, c.g.terminal_net.items.len);
        try std.testing.expectEqual(@as(u32, if (kept == 0) 0 else 1), c.g.netCount());
    }
}
