//! A hierarchical run's netlist as SPICE subcircuits (report P35): one
//! `.subckt` per cell master, its pins its ports, its cards its internal
//! nets' elements; then the top's, an `X` call per instance on the nodes
//! its ports meet and the context's elements. In: a `HierPex` and its
//! names (hier_spef.zig `Plan`), its devices (hier_pex/cards.zig), the
//! header. Out: the netlist text. New.
//!
//! Nodes are spelled as the flat writers spell them, `net:index` for
//! DSPF and `net#index` for SPICE, a port or pin node by its bare name;
//! an internal net is `n<class>` and a port `p<class>` inside its master,
//! one per place on a boundary net the master's elements reach. An
//! instance port ties to the node of the top net at that place.
//! A master's device `j` with its terminal `k` on a net the master does
//! not extract has a pin `t<j>_<k>`, which each call ties to the node that
//! terminal sits on in the top. A top net is named as cards.zig says.
//!
//! Contents:
//! - `pub fn writeHierNetlist(w: *std.Io.Writer, gpa: Allocator, hp: *const HierPex, plan: *const Plan, cards: *const Cards, spelling: Spelling, head: *const Header, diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const network_mod = @import("extract").network;
const NodeId = network_mod.NodeId;
const ParasiticNetwork = network_mod.ParasiticNetwork;
const header = @import("header.zig");
const Header = header.Header;
const Error = header.Error;
const Diagnostic = header.Diagnostic;
const net = @import("network.zig");
const Names = net.Names;
const Spelling = net.Spelling;
const Plan = @import("hier_spef.zig").Plan;
const subckt = @import("subckt.zig");
const float = @import("geom").float;
const HierPex = @import("../hier_pex/root.zig").HierPex;
const cards_ = @import("../hier_pex/cards.zig");
const Cards = cards_.Cards;
const layoutName = @import("../subckt_build.zig").layoutName;

/// Writes every master's `.subckt`, then the top's (module doc), the
/// nominal stack. Refused before the first byte: a network out of
/// canonical order, a non-finite value. Refused while writing: a name a
/// card cannot carry.
pub fn writeHierNetlist(w: *Writer, gpa: Allocator, hp: *const HierPex, plan: *const Plan, cards: *const Cards, spelling: Spelling, head: *const Header, diag: *Diagnostic) Error!void {
    assert(plan.master.len == hp.masters.len);
    for (hp.masters) |*m| try net.checkCanonical(&m.networks[0], diag);
    try net.checkCanonical(&hp.top[0], diag);
    // Each master's devices: its first instance's.
    const rep = try gpa.alloc([]const u32, hp.masters.len);
    defer gpa.free(rep);
    @memset(rep, &.{});
    for (hp.inst_master, cards.inst) |m, devices| if (rep[m].len == 0) {
        rep[m] = devices.items;
    };
    try w.print("* {s} pex hierarchical: {s}, deck {s}\n", .{ head.tool_version, head.layout_path, head.deck_path });
    if (head.timestamp) |stamp| try w.print("* written: {s}\n", .{stamp});
    try header.writeState(w, "*", head);
    if (cards.flat.deviceCount() > 0) {
        try w.writeAll("* devices are named by their place in each subcircuit; sizes in units of ");
        try float.debug(w, cards.flat.unit_nm / 1e9);
        try w.writeAll(" m: a bench's .option scale must say the same\n");
    }
    // A master's card is one card, however many instances call it.
    var tied: subckt.Tied = .{};
    defer tied.cards.deinit(gpa);
    for (rep) |devices| for (devices) |d| try tied.add(gpa, &cards.flat, d);
    for (cards.top) |d| try tied.add(gpa, &cards.flat, d);
    try tied.write(w);
    for (hp.masters, plan.master, rep) |*m, names_, devices| {
        var names = names_;
        names.spelling = spelling;
        try w.print(".subckt {s}", .{m.name});
        for (names.pin_node, 0..) |pin, c| if (pin != .ground) {
            try w.writeByte(' ');
            try net.writeNameAs(w, @intCast(c), names, diag);
        };
        for (devices, 0..) |d, j| for (terminalsOf(cards, d), 0..) |t, k| if (t == .pin) try w.print(" t{d}_{d}", .{ j, k });
        try w.writeByte('\n');
        for (devices, 0..) |d, j| {
            try cardName(w, gpa, cards, d, j);
            const terminals = terminalsOf(cards, d);
            for (0..nodesOf(cards, d)) |at| {
                const k = @min(at, terminals.len - 1);
                try w.writeByte(' ');
                switch (terminals[k]) {
                    .pin => try w.print("t{d}_{d}", .{ j, k }),
                    .inner => |in| if (in.node == .ground) try net.writeNameAs(w, in.class, names, diag) else try net.writeNodeAs(w, &m.networks[0], in.node, names, diag),
                }
            }
            try cardEnd(w, cards, d);
        }
        try elements(w, gpa, &m.networks[0], names, diag);
        try w.print(".ends {s}\n\n", .{m.name});
    }
    const top: Names = .{ .net_name = plan.top.net_name, .spelling = spelling, .pin_node = plan.top.pin_node };
    const network = &hp.top[0];
    try w.print(".subckt {s}", .{plan.top_name});
    for (top.pin_node, 0..) |pin, n| if (pin != .ground) {
        try w.writeByte(' ');
        try net.writeNameAs(w, @intCast(n), top, diag);
    };
    try w.writeByte('\n');
    for (hp.inst_master, 0..) |m, i| {
        try w.print("X{d}", .{i});
        const nets = hp.class_net[hp.inst_first[i]..hp.inst_first[i + 1]];
        const ats = hp.class_at[hp.inst_first[i]..hp.inst_first[i + 1]];
        for (plan.master[m].pin_node, nets, ats) |pin, n, at| if (pin != .ground) {
            try w.writeByte(' ');
            const first = network.firstNode(n) orelse {
                diag.net = n;
                diag.what = "an instance port on a net the context does not hold";
                return error.Unrepresentable;
            };
            try net.writeNodeAs(w, network, .at(@backingInt(first) + at), top, diag);
        };
        for (cards.inst[i].items) |d| {
            const from = cards.flat.terminal_start.items[d];
            for (terminalsOf(cards, d), from..) |t, row| if (t == .pin) {
                try w.writeByte(' ');
                try topNode(w, network, cards, row, top, diag);
            };
        }
        try w.print(" {s}\n", .{hp.masters[m].name});
    }
    for (cards.top, 0..) |d, j| {
        try cardName(w, gpa, cards, d, j);
        const from = cards.flat.terminal_start.items[d];
        const last = cards.flat.terminal_start.items[d + 1] - 1;
        for (0..nodesOf(cards, d)) |k| {
            try w.writeByte(' ');
            try topNode(w, network, cards, @min(from + k, last), top, diag);
        }
        try cardEnd(w, cards, d);
    }
    try elements(w, gpa, network, top, diag);
    try w.print(".ends {s}\n", .{plan.top_name});
}

// ---- private ----

fn terminalsOf(cards: *const Cards, d: u32) []const cards_.Terminal {
    const starts = cards.flat.terminal_start.items;
    return cards.terminal[starts[d]..starts[d + 1]];
}

/// How many nodes flat device `d`'s card has.
fn nodesOf(cards: *const Cards, d: u32) usize {
    return subckt.cardNodes(cards.flat.device_kind.items[d], terminalsOf(cards, d).len);
}

/// Flat terminal `row`'s node in the top's network, or its net's name
/// where the network has none.
fn topNode(w: *Writer, network: *const ParasiticNetwork, cards: *const Cards, row: usize, names: Names, diag: *Diagnostic) Error!void {
    const node = cards.top_node[row];
    if (node != .ground) return net.writeNodeAs(w, network, node, names, diag);
    try net.writeNameAs(w, cards.flat.terminal_net.items[row], names, diag);
}

fn cardName(w: *Writer, gpa: Allocator, cards: *const Cards, d: u32, j: usize) Error!void {
    const name = try layoutName(gpa, cards.flat.device_kind.items[d], cards.flat.device_called.items[d], terminalsOf(cards, d).len, j);
    defer gpa.free(name);
    try w.writeAll(name);
}

fn cardEnd(w: *Writer, cards: *const Cards, d: u32) Error!void {
    try w.print(" {s}", .{cards.flat.device_model.items[d]});
    try subckt.writeParams(w, &cards.flat, d);
    try w.writeByte('\n');
}

fn elements(w: *Writer, gpa: Allocator, network: *const ParasiticNetwork, names: Names, diag: *Diagnostic) Error!void {
    var couplings: std.ArrayList(?net.Coupling) = .empty;
    defer couplings.deinit(gpa);
    try net.mutualCouplingsInto(gpa, network, &couplings, diag);
    assert(couplings.items.len == network.elementCount());
    try net.writeElements(w, gpa, network, couplings.items, names, diag);
}
