//! Hierarchical SPEF (report P35): one document per cell master and one
//! for the top. In: a hierarchical run's netlist (hier_pex/root.zig
//! `HierPex`), its devices (hier_pex/cards.zig), the ports that name the
//! top's nets, the header. Out: the SPEF text. New.
//!
//! A SPEF file holds one document, so a reader takes each master's apart
//! (`writeMasterSpef`) and then annotates each instance with it, after the
//! top's; `writeHierSpef` is all of them in one stream.
//!
//! A master's document is its `*DESIGN`, a `*PORTS` line per port and a
//! `*D_NET` per net it extracts, `n<class>`, every node `n<class>:<index>`.
//! A port `p<class>` is a place on a boundary net the master's elements
//! reach: a node its couplings end on and no net of the document, since a
//! boundary net is whole in the top's.
//! The top's document `*DEFINE`s each instance `X<i>` as its master, and
//! writes each net extracted in context as the flat file of the run does,
//! value for value (spef.zig: the label, the port node bare, every other
//! node `net:index`), from the run's flat network. A coupling to a net
//! inside an instance ends on `X<i>/n<class>:<index>`, and a device inside
//! one is `X<i>/M0:g`. A reader does not carry a net's delay from the
//! top's document into a cell's (OpenSTA leaves such a pin at zero wire
//! delay), so no net is in two documents.
//! Every device terminal on a net (hier_pins.zig) is an `*I` in its
//! `*CONN`, a zero ohm `*RES` line tying it to the node it meets. A
//! section with no line is left out: SPEF has no empty one. A coupling is
//! in both its nets' `*CAP`.
//! With corners every value is the `min:typ:max` envelope (envelope.zig)
//! of each document's own networks.
//!
//! Internal nets have no label to name them (a cell's label is on every
//! instance's net, an open in the flat file), so their names are the
//! master's. A top net with no label is `n<number>`, as in every format
//! (network.zig), and a comment counts them. A net with neither a `*P` nor
//! an `*I` has no `*CONN`: a reader takes no empty one.
//!
//! Contents:
//! - `pub const Plan = struct`, `pub fn planInto(arena: Allocator, hp: *const HierPex, top: net.Given, top_pin: []const NodeId, top_name: []const u8, out: *Plan) Allocator.Error!void`
//! - `pub fn writeMasterSpef(w: *std.Io.Writer, gpa: Allocator, hp: *const HierPex, plan: *const Plan, cards: *const Cards, m: usize, head: *const Header, diag: *Diagnostic) Error!void`
//! - `pub fn writeTopSpef(w: *std.Io.Writer, gpa: Allocator, hp: *const HierPex, flat: []const ParasiticNetwork, plan: *const Plan, cards: *const Cards, ports: *const PortTable, head: *const Header, diag: *Diagnostic) Error!void`
//! - `pub fn writeHierSpef(w: *std.Io.Writer, gpa: Allocator, hp: *const HierPex, flat: []const ParasiticNetwork, plan: *const Plan, cards: *const Cards, ports: *const PortTable, head: *const Header, diag: *Diagnostic) Error!void`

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
const pins_ = @import("hier_pins.zig");
const Pin = pins_.Pin;
const HierPex = @import("../hier_pex/root.zig").HierPex;
const cards_ = @import("../hier_pex/cards.zig");
const Cards = cards_.Cards;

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
};

/// One document: a design name, its nets' names, and (the top's) the
/// instances it places.
const Doc = struct {
    w: *Writer,
    names: Names,
    design: []const u8,
    pins: []const Pin,
    /// Per net, whether another document holds it.
    elsewhere: []const bool,
    /// The top's: the instances it places and its devices' (`net_owner`).
    hp: ?*const HierPex = null,
    cards: ?*const Cards = null,
    /// Which of the top's net names are GPurify's own.
    generated: []const bool = &.{},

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
        if (d.hp != null) try net.writeGenerated(w, "//", nominal.node_net.items, d.generated);
        try w.writeAll("*DESIGN_FLOW \"EXTRACTED\"\n*DIVIDER /\n*DELIMITER :\n*BUS_DELIMITER [ ]\n" ++
            "*T_UNIT 1 NS\n*C_UNIT 1 FF\n*R_UNIT 1 OHM\n*L_UNIT 0.000001 UH\n\n");
        // A section holds one line at least: a reader refuses an empty one.
        var ports: usize = 0;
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
            defer {
                node = node_end;
                element = element_end;
                mirror = mirror_end;
            }
            if (d.elsewhere[id]) continue;
            try w.writeAll("*D_NET ");
            try net.writeNameAs(w, id, d.names, diag);
            try w.writeByte(' ');
            for (totals[0..values.len], 0..) |t, k| {
                if (k > 0) try w.writeByte(':');
                try float.fixed6(w, t.items[id]);
            }
            try w.writeByte('\n');
            try d.conn(id, diag);
            try d.section(values, element, element_end, incoming.items[mirror..mirror_end], .cap, id, diag);
            try d.section(values, element, element_end, &.{}, .res, id, diag);
            try d.section(values, element, element_end, &.{}, .induc, id, diag);
            try w.writeAll("*END\n\n");
        }
        if (element != network.elementCount()) {
            diag.what = "a parasitic element on a node outside the network";
            return error.Unrepresentable;
        }
    }

    /// The net's `*P` (the top's nets with a label) and an `*I` per
    /// pin on it; nothing for a net with neither.
    fn conn(d: *Doc, id: u32, diag: *Diagnostic) Error!void {
        const w = d.w;
        const port = id < d.names.pin_node.len and d.names.pin_node[id] != .ground;
        const pins = pins_.of(d.pins, id);
        if (!port and pins.len == 0) return;
        try w.writeAll("*CONN\n");
        if (port) {
            try w.writeAll("*P ");
            try net.writeNameAs(w, id, d.names, diag);
            try w.writeAll(" B\n");
        }
        for (pins) |pin| {
            try w.writeAll("*I ");
            try pins_.writeName(w, pin);
            try w.writeAll(" B\n");
        }
    }

    /// One section's lines under its heading, a net's ties after its
    /// resistances; nothing when it has none.
    fn section(d: *Doc, values: []const *const ParasiticNetwork, lo: usize, hi: usize, mirrored: []const u64, which: enum { cap, res, induc }, id: u32, diag: *Diagnostic) Error!void {
        const network = values[0];
        const heading = switch (which) {
            .cap => "*CAP",
            .res => "*RES",
            .induc => "*INDUC",
        };
        var index: u32 = 0;
        for (lo..hi) |row| {
            const in = switch (network.kind.items[row]) {
                .ground_cap, .coupling_cap => which == .cap,
                .resistance => which == .res,
                .inductance => which == .induc,
                .mutual_inductance, .substrate_resistance, .junction_cap => false,
            };
            if (!in) continue;
            try d.number(heading, &index);
            try d.line(values, row, false, diag);
        }
        for (mirrored) |entry| {
            try d.number(heading, &index);
            try d.line(values, @as(u32, @truncate(entry)), true, diag);
        }
        if (which != .res) return;
        for (pins_.of(d.pins, id)) |pin| {
            assert(network.node_net.items[@backingInt(pin.node)] == id);
            try d.number(heading, &index);
            try pins_.writeName(d.w, pin);
            try d.w.writeByte(' ');
            try net.writeNodeAs(d.w, network, pin.node, d.names, diag);
            try d.w.writeAll(if (values.len == 1) " 0\n" else " 0:0:0\n");
        }
    }

    /// The next line's number, after the heading for the first.
    fn number(d: *Doc, heading: []const u8, index: *u32) Error!void {
        if (index.* == 0) try d.w.print("{s}\n", .{heading});
        index.* += 1;
        try d.w.print("{d} ", .{index.*});
    }

    fn line(d: *Doc, values: []const *const ParasiticNetwork, row: usize, far_first: bool, diag: *Diagnostic) Error!void {
        const w = d.w;
        const network = values[0];
        const from = network.from.items[row];
        const to = network.to.items[row];
        const first, const second = if (far_first) .{ to, from } else .{ from, to };
        try d.place(network, first, diag);
        if (second != .ground) {
            try w.writeByte(' ');
            try d.place(network, second, diag);
        }
        try w.writeByte(' ');
        for (values, 0..) |v, k| {
            if (k > 0) try w.writeByte(':');
            try float.fixed6(w, v.value.items[row]);
        }
        try w.writeByte('\n');
    }

    /// `node`'s name; one inside an instance is `X<i>/n<class>:<index>`,
    /// its `/` the document's `*DIVIDER`, no part of a name to escape.
    fn place(d: *Doc, network: *const ParasiticNetwork, node: NodeId, diag: *Diagnostic) Error!void {
        const at = try net.nodePlace(network, node, diag);
        if (d.cards) |c| if (c.net_owner[at.net] != cards_.none)
            return d.w.print("X{d}/n{d}:{d}", .{ c.net_owner[at.net], c.net_class[at.net], at.index });
        try net.writeNodeAs(d.w, network, node, d.names, diag);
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
}

/// Master `m`'s document (module doc). Refuses a network out of canonical
/// order, corners whose nodes differ, a non-finite value.
pub fn writeMasterSpef(w: *Writer, gpa: Allocator, hp: *const HierPex, plan: *const Plan, cards: *const Cards, m: usize, head: *const Header, diag: *Diagnostic) Error!void {
    assert(plan.master.len == hp.masters.len and m < hp.masters.len);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const master = &hp.masters[m];
    const elsewhere = try arena.alloc(bool, master.role.len);
    for (elsewhere, master.role) |*e, r| e.* = r != .keep;
    var doc: Doc = .{ .w = w, .names = plan.master[m], .design = master.name, .elsewhere = elsewhere, .pins = try pins_.ofMaster(arena, cards, m) };
    try doc.write(gpa, master.networks, head, diag);
}

/// The top's document, its nets read from `flat`, the run's flat network
/// at each of `hp.top`'s stacks. Refuses as `writeMasterSpef` does, and as
/// the flat writer does a split or shorted label.
pub fn writeTopSpef(w: *Writer, gpa: Allocator, hp: *const HierPex, flat: []const ParasiticNetwork, plan: *const Plan, cards: *const Cards, ports: *const PortTable, head: *const Header, diag: *Diagnostic) Error!void {
    assert(flat.len == hp.top.len);
    const top = &hp.top[0];
    var start: usize = 0;
    while (start < top.nodeCount()) : (start = net.netRunEnd(top.node_net.items, start)) try net.checkLabels(ports, @fromBackingInt(top.node_net.items[start]), diag);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const count = cards.net_owner.len;
    const elsewhere = try arena.alloc(bool, count);
    const generated = try arena.alloc(bool, count);
    const port = try arena.alloc(NodeId, count);
    for (elsewhere, generated, port, cards.net_owner, plan.top_generated, plan.top.pin_node, 0..) |*e, *g, *p, owner, ours, pin, n| {
        e.* = owner != cards_.none;
        g.* = ours and !e.*;
        p.* = .ground;
        if (pin == .ground) continue;
        // The same place of the net, whose nodes the flat network numbers
        // among every net's.
        const place = @backingInt(pin) - @backingInt(top.firstNode(@intCast(n)).?);
        p.* = .at(@backingInt(flat[0].firstNode(@intCast(n)).?) + place);
    }
    var names = plan.top;
    names.pin_node = port;
    var doc: Doc = .{ .w = w, .names = names, .design = plan.top_name, .elsewhere = elsewhere, .pins = try pins_.ofTop(arena, cards), .hp = hp, .cards = cards, .generated = generated };
    try doc.write(gpa, flat, head, diag);
}

/// Every master's document, then the top's, in one stream.
pub fn writeHierSpef(w: *Writer, gpa: Allocator, hp: *const HierPex, flat: []const ParasiticNetwork, plan: *const Plan, cards: *const Cards, ports: *const PortTable, head: *const Header, diag: *Diagnostic) Error!void {
    for (0..hp.masters.len) |m| try writeMasterSpef(w, gpa, hp, plan, cards, m, head, diag);
    try writeTopSpef(w, gpa, hp, flat, plan, cards, ports, head, diag);
}
