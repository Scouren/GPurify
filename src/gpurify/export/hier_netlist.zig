//! A hierarchical run's netlist as SPICE subcircuits (report P35): one
//! `.subckt` per cell master, its pins its ports, its cards its internal
//! nets' elements; then the top's, an `X` call per instance on the nodes
//! its ports meet and the context's elements. In: a `HierPex` and its
//! names (hier_spef.zig `Plan`), the header. Out: the netlist text. New.
//!
//! Nodes are spelled as the flat writers spell them, `net:index` for
//! DSPF and `net#index` for SPICE, a port or pin node by its bare name;
//! an internal net is `n<class>` and a port `p<class>` inside its master.
//! An instance port attaches at the first node of the top net it meets.
//! The netlist carries no devices: the caller refuses a design that has
//! any, which the flat netlist carries.
//!
//! Contents:
//! - `pub fn writeHierNetlist(w: *std.Io.Writer, gpa: Allocator, hp: *const HierPex, plan: *const Plan, spelling: Spelling, head: *const Header, diag: *Diagnostic) Error!void`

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
const HierPex = @import("../hier_pex/root.zig").HierPex;

/// Writes every master's `.subckt`, then the top's (module doc), the
/// nominal stack. Refused before the first byte: a network out of
/// canonical order, a non-finite value. Refused while writing: a top net
/// with no label, a name a card cannot carry.
pub fn writeHierNetlist(w: *Writer, gpa: Allocator, hp: *const HierPex, plan: *const Plan, spelling: Spelling, head: *const Header, diag: *Diagnostic) Error!void {
    assert(plan.master.len == hp.masters.len);
    for (hp.masters) |*m| try net.checkCanonical(&m.networks[0], diag);
    try net.checkCanonical(&hp.top[0], diag);
    try w.print("* {s} pex hierarchical: {s}, deck {s}\n", .{ head.tool_version, head.layout_path, head.deck_path });
    if (head.timestamp) |stamp| try w.print("* written: {s}\n", .{stamp});
    try header.writeState(w, "*", head);
    for (hp.masters, plan.master) |*m, names_| {
        var names = names_;
        names.spelling = spelling;
        try w.print(".subckt {s}", .{m.name});
        for (names.pin_node, 0..) |pin, c| if (pin != .ground) {
            try w.writeByte(' ');
            try net.writeNameAs(w, @intCast(c), names, diag);
        };
        try w.writeByte('\n');
        try elements(w, gpa, &m.networks[0], names, diag);
        try w.print(".ends {s}\n\n", .{m.name});
    }
    var top = plan.top;
    top.spelling = spelling;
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
        for (plan.master[m].pin_node, nets) |pin, n| if (pin != .ground) {
            try w.writeByte(' ');
            const first = network.firstNode(n) orelse {
                diag.net = n;
                diag.what = "an instance port on a net the context does not hold";
                return error.Unrepresentable;
            };
            try net.writeNodeAs(w, network, first, top, diag);
        };
        try w.print(" {s}\n", .{hp.masters[m].name});
    }
    try elements(w, gpa, network, top, diag);
    try w.print(".ends {s}\n", .{plan.top_name});
}

// ---- private ----

fn elements(w: *Writer, gpa: Allocator, network: *const ParasiticNetwork, names: Names, diag: *Diagnostic) Error!void {
    var couplings: std.ArrayList(?net.Coupling) = .empty;
    defer couplings.deinit(gpa);
    try net.mutualCouplingsInto(gpa, network, &couplings, diag);
    assert(couplings.items.len == network.elementCount());
    try net.writeElements(w, gpa, network, couplings.items, names, diag);
}
