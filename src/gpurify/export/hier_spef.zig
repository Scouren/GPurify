//! Hierarchical SPEF (report P35): one document per cell master, then the
//! top's, in one stream, each opening with `*SPEF`. In: a hierarchical
//! run's netlist (hier_pex/root.zig `HierPex`), the ports that name the
//! top's nets, the header. Out: the SPEF text. New.
//!
//! A master's document is its `*DESIGN`, a `*PORTS` line per port, and a
//! `*D_NET` per net it extracts: an internal net `n<class>`, every node
//! `n<class>:<index>`; a port `p<class>`, one node, its `*CONN` a `*P`:
//! one per place on a boundary net the master's elements reach.
//! The top's document `*DEFINE`s each instance `X<i>` as its master, and
//! writes each net extracted in context as the flat writer does (spef.zig:
//! the label, the port node bare, every other node `net:index`), its
//! `*CONN` the label's `*P` and an `*I X<i>:p<class>` per instance port on
//! it, a zero ohm `*RES` line tying it to the node it meets. A coupling is in both its
//! nets' `*CAP`; a total counts a document's own elements. With corners
//! every value is the `min:typ:max` envelope (envelope.zig) of each
//! document's own networks.
//!
//! Internal nets have no label to name them (a cell's label is on every
//! instance's net, an open in the flat file), so their names are the
//! master's. A top net with no label is `n<number>`, as in every format
//! (network.zig), and a comment counts them. A net with neither a `*P` nor
//! an `*I` has no `*CONN`: a reader takes no empty one.
//!
//! Contents:
//! - `pub const Plan = struct`, `pub fn planInto(arena: Allocator, hp: *const HierPex, top: net.Given, top_pin: []const NodeId, top_name: []const u8, out: *Plan) Allocator.Error!void`
//! - `pub fn writeHierSpef(w: *std.Io.Writer, gpa: Allocator, hp: *const HierPex, plan: *const Plan, ports: *const PortTable, head: *const Header, diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const geom = @import("geom");
const float = geom.float;
const PortTable = @import("check").topology.PortTable;
const network_mod = @import("extract").network;
const NodeId = network_mod.NodeId;
const ParasiticNetwork = network_mod.ParasiticNetwork;
const header = @import("header.zig");
const Header = header.Header;
const Error = header.Error;
const Diagnostic = header.Diagnostic;
const net = @import("network.zig");
const Names = net.Names;
const envelope = @import("envelope.zig");
const HierPex = @import("../hier_pex/root.zig").HierPex;

/// The names every hierarchical writer gives (module doc), in an arena.
pub const Plan = struct {
    /// Per master: `Names` over its classes (DSPF spelling, as SPEF
    /// escapes); a port's one node is its pin.
    master: []Names = &.{},
    /// The top: each flat net's name (hier_pex/cards.zig `topNames`), its
    /// pin node in the nominal context network, and which names are
    /// GPurify's own.
    top: Names = .{ .net_name = &.{}, .spelling = .dspf },
    top_generated: []const bool = &.{},
    top_name: []const u8 = "",
    /// Per flat net, the instance ports on it: `(instance, class)`, and the
    /// index of the node met among the net's, at
    /// `conn_first[n]..conn_first[n + 1]`.
    conn_first: []u32 = &.{},
    conn_inst: []u32 = &.{},
    conn_class: []u32 = &.{},
    conn_at: []u32 = &.{},
};

/// The numbered sections of a net's block, in the grammar's order.
const Section = enum { cap, res, induc };

/// One document: a design name, its nets' names, and (the top's) the
/// instances it places.
const Doc = struct {
    w: *Writer,
    names: Names,
    design: []const u8,
    plan: *const Plan,
    hp: ?*const HierPex = null,

    fn write(d: *Doc, gpa: Allocator, stacks: []const ParasiticNetwork, h: *const Header, diag: *Diagnostic) Error!void {
        const nominal = &stacks[0];
        try net.checkCanonical(nominal, diag);
        for (stacks[1..]) |*s| {
            try net.checkCanonical(s, diag);
            if (!std.mem.eql(u32, s.node_net.items, nominal.node_net.items)) {
                diag.what = "process corners whose networks have different nodes";
                return error.Unrepresentable;
            }
        }
        var three: [3]ParasiticNetwork = @splat(.empty);
        defer for (&three) |*n| n.deinit(gpa);
        var values: [3]*const ParasiticNetwork = .{ nominal, nominal, nominal };
        var count: usize = 1;
        if (stacks.len > 1) {
            const corners = try gpa.alloc(*const ParasiticNetwork, stacks.len - 1);
            defer gpa.free(corners);
            for (corners, stacks[1..]) |*p, *s| p.* = s;
            try envelope.envelopeInto(gpa, nominal, corners, &three, diag);
            values = .{ &three[0], &three[1], &three[2] };
            count = 3;
        }
        try d.head(h, nominal, diag);
        try d.blocks(gpa, values[0..count], diag);
    }

    fn head(d: *Doc, h: *const Header, nominal: *const ParasiticNetwork, diag: *Diagnostic) Error!void {
        const w = d.w;
        try w.print("*SPEF \"IEEE 1481-1999\"\n*DESIGN \"{s}\"\n*DATE \"{s}\"\n", .{ d.design, h.timestamp orelse "" });
        try w.print("*VENDOR \"gpurify\"\n*PROGRAM \"gpurify\"\n*VERSION \"{s}\"\n// deck {s}\n// layout {s}\n", .{ h.tool_version, h.deck_path, h.layout_path });
        try header.writeState(w, "//", h);
        if (d.hp != null) try net.writeGenerated(w, "//", nominal.node_net.items, d.plan.top_generated);
        try w.writeAll("*DESIGN_FLOW \"EXTRACTED\"\n*DIVIDER /\n*DELIMITER :\n*BUS_DELIMITER [ ]\n" ++
            "*T_UNIT 1 NS\n*C_UNIT 1 FF\n*R_UNIT 1 OHM\n*L_UNIT 0.000001 UH\n\n");
        // The grammar has no empty section.
        var ports: u32 = 0;
        for (d.names.pin_node, 0..) |pin, id| if (pin != .ground) {
            if (ports == 0) try w.writeAll("*PORTS\n");
            ports += 1;
            try net.writeNameAs(w, @intCast(id), d.names, diag);
            try w.writeAll(" B\n");
        };
        if (ports > 0) try w.writeByte('\n');
        if (d.hp) |hp| {
            for (hp.inst_master, 0..) |m, i| try w.print("*DEFINE X{d} \"{s}\"\n", .{ i, hp.masters[m].name });
            try w.writeByte('\n');
        }
    }

    /// One `*D_NET` per net run of `values[0]` (spef.zig's walk).
    fn blocks(d: *Doc, gpa: Allocator, values: []const *const ParasiticNetwork, diag: *Diagnostic) Error!void {
        const w = d.w;
        const network = values[0];
        const nets = network.node_net.items;
        var totals: [3]std.ArrayList(f64) = @splat(.empty);
        defer for (&totals) |*t| t.deinit(gpa);
        for (values, totals[0..values.len]) |v, *t| try v.capacitancePerNetInto(gpa, t);
        var incoming: std.ArrayList(u64) = .empty;
        defer incoming.deinit(gpa);
        for (network.kind.items, network.from.items, network.to.items, 0..) |kind, from, to, row| {
            if (kind != .coupling_cap) continue;
            const near = try net.nodePlace(network, from, diag);
            const far = try net.nodePlace(network, to, diag);
            if (far.net != near.net) try incoming.append(gpa, @as(u64, far.net) << 32 | row);
        }
        std.mem.sortUnstable(u64, incoming.items, {}, std.sort.asc(u64));
        var element: usize = 0;
        var mirror: usize = 0;
        var node: usize = 0;
        while (node < nets.len) {
            const node_end = net.netRunEnd(nets, node);
            const id = nets[node];
            var element_end = element;
            while (element_end < network.elementCount() and @backingInt(network.from.items[element_end]) < node_end) element_end += 1;
            var mirror_end = mirror;
            while (mirror_end < incoming.items.len and incoming.items[mirror_end] >> 32 <= id) mirror_end += 1;
            try w.writeAll("*D_NET ");
            try net.writeNameAs(w, id, d.names, diag);
            try w.writeByte(' ');
            for (totals[0..values.len], 0..) |t, k| {
                if (k > 0) try w.writeByte(':');
                try float.fixed6(w, t.items[id]);
            }
            try w.writeByte('\n');
            try d.conn(id, diag);
            _ = try d.section(values, element, element_end, incoming.items[mirror..mirror_end], .cap, diag);
            var resistors = try d.section(values, element, element_end, &.{}, .res, diag);
            if (d.hp != null) try d.ties(values, @intCast(node), id, &resistors, diag);
            _ = try d.section(values, element, element_end, &.{}, .induc, diag);
            try w.writeAll("*END\n\n");
            node = node_end;
            element = element_end;
            mirror = mirror_end;
        }
        if (element != network.elementCount()) {
            diag.what = "a parasitic element on a node outside the network";
            return error.Unrepresentable;
        }
    }

    /// The net's `*P` (a master's port, a top net's label) and, at the
    /// top, each instance port on it.
    fn conn(d: *Doc, id: u32, diag: *Diagnostic) Error!void {
        const w = d.w;
        const pin = id < d.names.pin_node.len and d.names.pin_node[id] != .ground;
        const at = d.hp != null and d.plan.conn_first[id + 1] > d.plan.conn_first[id];
        if (pin or at) try w.writeAll("*CONN\n");
        if (pin) {
            try w.writeAll("*P ");
            try net.writeNameAs(w, id, d.names, diag);
            try w.writeAll(" B\n");
        }
        if (d.hp == null) return;
        const p = d.plan;
        for (p.conn_first[id]..p.conn_first[id + 1]) |k| try w.print("*I X{d}:p{d} B\n", .{ p.conn_inst[k], p.conn_class[k] });
    }

    /// The `*RES` lines that tie each instance port on net `id`, whose
    /// nodes start at `first`, to the node it meets, numbered from `index`.
    fn ties(d: *Doc, values: []const *const ParasiticNetwork, first: u32, id: u32, index: *u32, diag: *Diagnostic) Error!void {
        const p = d.plan;
        for (p.conn_first[id]..p.conn_first[id + 1]) |k| {
            try d.number(.res, index);
            try d.w.print("X{d}:p{d} ", .{ p.conn_inst[k], p.conn_class[k] });
            const met: NodeId = .at(first + p.conn_at[k]);
            assert(values[0].node_net.items[@backingInt(met)] == id);
            try net.writeNodeAs(d.w, values[0], met, d.names, diag);
            try d.w.writeAll(if (values.len == 1) " 0\n" else " 0:0:0\n");
        }
    }

    /// The next line's number, after the section's heading for the first.
    fn number(d: *Doc, which: Section, index: *u32) Error!void {
        if (index.* == 0) try d.w.writeAll(switch (which) {
            .cap => "*CAP\n",
            .res => "*RES\n",
            .induc => "*INDUC\n",
        });
        index.* += 1;
        try d.w.print("{d} ", .{index.*});
    }

    /// One section's lines; how many.
    fn section(d: *Doc, values: []const *const ParasiticNetwork, lo: usize, hi: usize, mirrored: []const u64, which: Section, diag: *Diagnostic) Error!u32 {
        const network = values[0];
        var index: u32 = 0;
        for (lo..hi) |row| {
            const in = switch (network.kind.items[row]) {
                .ground_cap, .coupling_cap => which == .cap,
                .resistance => which == .res,
                .inductance => which == .induc,
                .mutual_inductance, .substrate_resistance, .junction_cap => false,
            };
            if (!in) continue;
            try d.number(which, &index);
            try d.line(values, row, false, diag);
        }
        for (mirrored) |entry| {
            try d.number(which, &index);
            try d.line(values, @as(u32, @truncate(entry)), true, diag);
        }
        return index;
    }

    fn line(d: *Doc, values: []const *const ParasiticNetwork, row: usize, far_first: bool, diag: *Diagnostic) Error!void {
        const w = d.w;
        const network = values[0];
        const from = network.from.items[row];
        const to = network.to.items[row];
        const first, const second = if (far_first) .{ to, from } else .{ from, to };
        try net.writeNodeAs(w, network, first, d.names, diag);
        if (second != .ground) {
            try w.writeByte(' ');
            try net.writeNodeAs(w, network, second, d.names, diag);
        }
        try w.writeByte(' ');
        for (values, 0..) |v, k| {
            if (k > 0) try w.writeByte(':');
            try float.fixed6(w, v.value.items[row]);
        }
        try w.writeByte('\n');
    }
};

/// `hp`'s names into `out`: `top_pin` each flat net's pin node in the
/// nominal context network (`.ground`: none), `top` its name, `top_name`
/// the top cell's. A net no label of its own names is no port.
pub fn planInto(arena: Allocator, hp: *const HierPex, top: net.Given, top_pin: []const NodeId, top_name: []const u8, out: *Plan) Allocator.Error!void {
    out.* = .{ .top_name = top_name };
    out.master = try arena.alloc(Names, hp.masters.len);
    for (hp.masters, out.master) |*m, *names| {
        const n = m.role.len;
        const name = try arena.alloc(?[]const u8, n);
        const pin = try arena.alloc(NodeId, n);
        @memset(pin, .ground);
        for (m.role, name, 0..) |r, *s, c| s.* = switch (r) {
            .keep => try std.fmt.allocPrint(arena, "n{d}", .{c}),
            .port => try std.fmt.allocPrint(arena, "p{d}", .{c}),
            .drop => null,
        };
        const nominal = &m.networks[0];
        for (nominal.node_net.items, 0..) |c, k| if (m.role[c] == .port) {
            pin[c] = NodeId.at(k);
        };
        names.* = .{ .net_name = name, .spelling = .dspf, .pin_node = pin };
    }
    const net_count = top_pin.len;
    assert(top.name.len == net_count and top.generated.len == net_count);
    const port = try arena.dupe(NodeId, top_pin);
    for (port, top.generated) |*p, generated| if (generated) {
        p.* = .ground;
    };
    out.top = .{ .net_name = top.name, .spelling = .dspf, .pin_node = port };
    out.top_generated = top.generated;
    // Instance ports by net: counted, then placed.
    out.conn_first = try arena.alloc(u32, net_count + 1);
    @memset(out.conn_first, 0);
    const Count = struct {
        fn f(first: []u32, n: u32, _: u32, _: u32) void {
            first[n + 1] += 1;
        }
    };
    for (0..hp.inst_master.len) |i| eachPort(hp, out.master, i, out.conn_first, Count.f);
    for (1..net_count + 1) |n| out.conn_first[n] += out.conn_first[n - 1];
    out.conn_inst = try arena.alloc(u32, out.conn_first[net_count]);
    out.conn_class = try arena.alloc(u32, out.conn_first[net_count]);
    out.conn_at = try arena.alloc(u32, out.conn_first[net_count]);
    const Place = struct {
        cursor: []u32,
        plan: *Plan,
        i: u32,
        fn f(c: *@This(), n: u32, class: u32, at: u32) void {
            c.plan.conn_inst[c.cursor[n]] = c.i;
            c.plan.conn_class[c.cursor[n]] = class;
            c.plan.conn_at[c.cursor[n]] = at;
            c.cursor[n] += 1;
        }
    };
    var place: Place = .{ .cursor = try arena.dupe(u32, out.conn_first[0..net_count]), .plan = out, .i = 0 };
    for (0..hp.inst_master.len) |i| {
        place.i = @intCast(i);
        eachPort(hp, out.master, i, &place, Place.f);
    }
    assert(out.conn_first[net_count] == out.conn_inst.len);
}

/// Writes every master's document, then the top's (module doc). Refuses
/// as the flat writer does: a network out of canonical order, corners
/// whose nodes differ, a non-finite value; a split or shorted label.
pub fn writeHierSpef(w: *Writer, gpa: Allocator, hp: *const HierPex, plan: *const Plan, ports: *const PortTable, head: *const Header, diag: *Diagnostic) Error!void {
    assert(plan.master.len == hp.masters.len);
    for (hp.top) |*t| try net.checkCanonical(t, diag);
    const top = &hp.top[0];
    var start: usize = 0;
    while (start < top.nodeCount()) : (start = net.netRunEnd(top.node_net.items, start)) try net.checkLabels(ports, @fromBackingInt(top.node_net.items[start]), diag);
    for (hp.masters, plan.master) |*m, names| {
        var doc: Doc = .{ .w = w, .names = names, .design = m.name, .plan = plan };
        try doc.write(gpa, m.networks, head, diag);
    }
    var doc: Doc = .{ .w = w, .names = plan.top, .design = plan.top_name, .plan = plan, .hp = hp };
    try doc.write(gpa, hp.top, head, diag);
}

// ---- private ----

/// Calls `f(ctx, net, class, at)` for each live port of instance `i`: a
/// port class its master's nominal network still holds.
fn eachPort(hp: *const HierPex, masters: []const Names, i: usize, ctx: anytype, comptime f: anytype) void {
    const m = hp.inst_master[i];
    const nets = hp.class_net[hp.inst_first[i]..hp.inst_first[i + 1]];
    const ats = hp.class_at[hp.inst_first[i]..hp.inst_first[i + 1]];
    for (hp.masters[m].role, masters[m].pin_node, nets, ats, 0..) |r, pin, n, at, c| {
        if (r == .port and pin != .ground) f(ctx, n, @intCast(c), at);
    }
}
