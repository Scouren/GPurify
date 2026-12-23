//! SPEF (IEEE 1481-1999; the sensitivity file IEEE 1481-2009, its header
//! naming the edition), the parasitic network for a timing tool. In: a
//! canonical `ParasiticNetwork` (or a nominal one and its process corners),
//! what names its nets, the header. Out: the SPEF text. Ported from
//! src/export/parasitic.rs (`write_spef`, `write_spef_corners`,
//! `write_spef_values`, `spef_section`).
//!
//! Units `1 FF`, `1 OHM` and `0.000001 UH` (one picohenry: the standard's
//! inductance units stop at `UH`). The header has every field `header_def`
//! requires, in its order, the deck path as a comment. Then one `*D_NET`
//! per net in ascending net order, named as DSPF and SPICE name it (its
//! label, a matched reference's name, else `n<number>`, which a header
//! comment counts), with its total capacitance (coupling
//! included), one bidirectional `*CONN` port, and `*CAP`, `*RES` and
//! `*INDUC` sections, each left out when it would hold no line: the
//! standard's grammar has no empty section. The port node, the region the net's label sits on
//! (`subckt_build.pinNodesInto`), is named `net` itself, the port `*P`
//! names, so a reader that walks the net from its port (OpenSTA's
//! reduction) reaches every element; every other node `i` is `net:i`. A
//! net with no port has its device terminals instead when the circuit is
//! given (`Nets.subckt`): an `*I <device>:<pin>` each, tied to the node it
//! sits on by a zero ohm `*RES` line. A coupling
//! capacitance is listed in both nets' `*CAP`, each net's node first, as
//! OpenSTA's reader (`SpefReader::makeCapacitor`) needs. A mutual
//! inductance, which the standard lacks, is a comment in the first net's
//! block, `// mutual <node> <node> <pH>`; so is a substrate resistance,
//! `// substrate <node> <node | 0> <Ω>`, and a junction capacitance to its
//! silicon node, `// junction <node> <node> <fF>`. With corners, every value is a
//! `min:typ:max` triplet: the envelope over the nominal and every corner
//! (`writeSpefCorners`, envelope.zig), or three named corners' values, the
//! IEEE 1481 reading (`writeSpefTriplet`), which a `// triplet` line names.
//! A header naming a corner, a temperature or notes adds a `// corner`,
//! `// temperature <K> K` and `// note:` line each after the deck's.
//!
//! With sensitivities (`writeSpefSensitivity`, P23) the units are followed
//! by `*VARIATION_PARAMETERS`, one line per parameter, `<index> <name>
//! INTERCONNECT 0 <step>` (its nominal offset and the step it was
//! differenced by), and every `*CAP` and `*RES` value by `*SC` and one
//! `<index>:<derivative>` per parameter: the value's change per unit of the
//! parameter (fF or Ω per nm of width, thickness or height; per unit of
//! relative permittivity), by central difference. That is GPurify's reading
//! of the IEEE 1481-2009 sensitivity extension; a reader without it can
//! drop every `*SC` field to read the nominal values.
//!
//! With a table of reduced nets (`writeSpefReduced`, P32) each net in it is
//! an `*R_NET` (rnet.zig) in place of its `*D_NET`, in the same net order.
//!
//! Contents:
//! - `pub const Nets = struct { ports, strings, pin_node, subckt }`
//! - `pub fn writeSpef(w: *std.Io.Writer, gpa: Allocator, network: *const ParasiticNetwork, nets: Nets, head: *const Header, diag: *Diagnostic) Error!void`
//! - `pub fn writeSpefCorners(w: *std.Io.Writer, gpa: Allocator, nominal: *const ParasiticNetwork, corners: []const *const ParasiticNetwork, nets: Nets, head: *const Header, diag: *Diagnostic) Error!void`
//! - `pub fn writeSpefTriplet(w: *std.Io.Writer, gpa: Allocator, slots: [3]*const ParasiticNetwork, names: [3][]const u8, nets: Nets, head: *const Header, diag: *Diagnostic) Error!void`
//! - `pub const Parameter = struct { name, step }`
//! - `pub fn writeSpefReduced(w: *std.Io.Writer, gpa: Allocator, network: *const ParasiticNetwork, reduced: rnet.Writing, nets: Nets, head: *const Header, diag: *Diagnostic) Error!void`
//! - `pub fn writeSpefSensitivity(w: *std.Io.Writer, gpa: Allocator, nominal: *const ParasiticNetwork, parameters: []const Parameter, ends: []const [2]*const ParasiticNetwork, nets: Nets, head: *const Header, diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const geom = @import("geom");
const StrTable = geom.StrTable;
const PortTable = @import("check").topology.PortTable;
const network_mod = @import("extract").network;
const Kind = network_mod.Kind;
const NodeId = network_mod.NodeId;
const ParasiticNetwork = network_mod.ParasiticNetwork;
const float = geom.float;
const header = @import("header.zig");
const Header = header.Header;
const Error = header.Error;
const Diagnostic = header.Diagnostic;
const net = @import("network.zig");
const envelope = @import("envelope.zig");
const rnet = @import("rnet.zig");
const subckt = @import("subckt.zig");

/// What names a file's nets.
pub const Nets = struct {
    /// The labels, refused when shorted or split.
    ports: *const PortTable,
    strings: *const StrTable,
    /// Per net its port node, spelled as the bare net name; `.ground` for
    /// a net with no port.
    pin_node: []const NodeId,
    /// The run's circuit over the same nodes (`gpurify.subckt_build`): its
    /// net names, and the device terminals of the nets with no port. Null:
    /// each net its label, else `n<number>`.
    subckt: ?*const subckt.Subckt = null,

    /// The names, in `arena` where they are not the circuit's.
    pub fn given(n: Nets, arena: Allocator, network: *const ParasiticNetwork) Allocator.Error!net.Given {
        if (n.subckt) |s| return .{ .name = s.net_name.items, .generated = s.net_generated.items };
        return net.labelNames(arena, network, n.ports, n.strings);
    }
};

/// A sensitivity as `*VARIATION_PARAMETERS` names it: a name with no
/// space, and the step its derivative was differenced by.
pub const Parameter = struct { name: []const u8, step: f64 };

/// One `*D_NET` block's three element sections.
const Section = enum { cap, res, induc };

/// What every line of one write names nodes through; `values[0]` gives the
/// nodes and elements, and each value goes out once per network.
const Ctx = struct {
    w: *Writer,
    values: []const *const ParasiticNetwork,
    nets: Nets,
    /// `nets`' names (`writeValues` fills it).
    names: net.Names = .{ .net_name = &.{}, .spelling = .dspf },
    diag: *Diagnostic,
    /// The three corners a `writeSpefTriplet` file holds, min, typ, max.
    triplet: ?[3][]const u8 = null,
    /// The sensitivities a `writeSpefSensitivity` file holds, and each
    /// one's derivatives aligned with `values[0]`.
    parameters: []const Parameter = &.{},
    derivatives: []const *const ParasiticNetwork = &.{},
    /// The nets a `writeSpefReduced` file writes as `*R_NET`.
    reduced: ?rnet.Writing = null,
};

/// Writes `network`, net `n`'s port node `nets.pin_node[n]` spelled `n` itself, as `*CONN`'s
/// `*P` names it, so a reader reaches every element from the port.
/// Refused before the first byte: a network out of
/// canonical order, a port node off its net, a resistance or inductance with no far node, a NaN or
/// infinite value (`Unrepresentable`); a split or shorted label. Refused
/// while writing: an element on a node outside the network. `gpa` holds
/// the names and per-net totals until the write returns.
pub fn writeSpef(w: *Writer, gpa: Allocator, network: *const ParasiticNetwork, nets: Nets, head: *const Header, diag: *Diagnostic) Error!void {
    try net.checkCanonical(network, diag);
    try writeValues(.{ .w = w, .values = &.{network}, .nets = nets, .diag = diag }, gpa, head);
}

/// Writes `nominal` with every value the triplet `min:typ:max` over it and
/// `corners`: each slot's smallest value, the nominal's, the largest
/// (envelope.zig). Without corners, `writeSpef` byte for byte. Refuses as
/// `writeSpef` for any network, and corners whose nodes differ or that
/// lack a resistance or inductance another has.
pub fn writeSpefCorners(w: *Writer, gpa: Allocator, nominal: *const ParasiticNetwork, corners: []const *const ParasiticNetwork, nets: Nets, head: *const Header, diag: *Diagnostic) Error!void {
    try net.checkCanonical(nominal, diag);
    if (corners.len == 0) return writeValues(.{ .w = w, .values = &.{nominal}, .nets = nets, .diag = diag }, gpa, head);
    try checkSameNodes(nominal, corners, diag);
    var three: [3]ParasiticNetwork = @splat(.empty);
    defer for (&three) |*n| n.deinit(gpa);
    try envelope.envelopeInto(gpa, nominal, corners, &three, diag);
    try writeValues(.{ .w = w, .values = &.{ &three[0], &three[1], &three[2] }, .nets = nets, .diag = diag }, gpa, head);
}

/// Writes the triplet `min:typ:max` as three corners' own values, the
/// IEEE 1481 reading: slot `k` of every value is `slots[k]`'s, aligned as
/// envelope.zig's `alignInto` aligns them, so each slot is one physical
/// state; `names` (the corners, in slot order) go on a `// triplet` line.
/// A slot may hold a smaller value than the one before it. Refuses as
/// `writeSpefCorners` refuses.
pub fn writeSpefTriplet(w: *Writer, gpa: Allocator, slots: [3]*const ParasiticNetwork, names: [3][]const u8, nets: Nets, head: *const Header, diag: *Diagnostic) Error!void {
    for (names) |name| assert(name.len > 0);
    try net.checkCanonical(slots[0], diag);
    try checkSameNodes(slots[0], slots[1..], diag);
    var three: [3]ParasiticNetwork = @splat(.empty);
    defer for (&three) |*n| n.deinit(gpa);
    try envelope.alignInto(gpa, &slots, &three, diag);
    assert(three[0].elementCount() == three[2].elementCount());
    try writeValues(.{ .w = w, .values = &.{ &three[0], &three[1], &three[2] }, .nets = nets, .diag = diag, .triplet = names }, gpa, head);
}

/// Writes `network` as `writeSpef` does, but each net of `reduced.table`
/// as its `*R_NET` (rnet.zig, `reducedInto` over this network and
/// `pin_node`). Refuses as `writeSpef` refuses, and a load's device name
/// that a pin name cannot hold.
pub fn writeSpefReduced(w: *Writer, gpa: Allocator, network: *const ParasiticNetwork, reduced: rnet.Writing, nets: Nets, head: *const Header, diag: *Diagnostic) Error!void {
    try net.checkCanonical(network, diag);
    try writeValues(.{ .w = w, .values = &.{network}, .nets = nets, .diag = diag, .reduced = reduced }, gpa, head);
}

/// Writes `nominal` as `writeSpef` does, with every `*CAP` and `*RES`
/// value followed by `*SC` and its derivative by each parameter, the
/// central difference of `ends[k]` (`+step`, `−step`) over `2·step`
/// (envelope.zig `derivativesInto`, so a capacitance one end lacks reads 0
/// there). Refuses as `writeSpefCorners` refuses, and a name with a space.
pub fn writeSpefSensitivity(w: *Writer, gpa: Allocator, nominal: *const ParasiticNetwork, parameters: []const Parameter, ends: []const [2]*const ParasiticNetwork, nets: Nets, head: *const Header, diag: *Diagnostic) Error!void {
    assert(parameters.len == ends.len);
    try net.checkCanonical(nominal, diag);
    for (ends) |pair| try checkSameNodes(nominal, &pair, diag);
    for (parameters) |p| if (p.name.len == 0 or std.mem.findScalar(u8, p.name, ' ') != null) {
        diag.what = "a sensitivity name that is empty or holds a space";
        return error.Unrepresentable;
    };
    const steps = try gpa.alloc(f64, parameters.len);
    defer gpa.free(steps);
    for (steps, parameters) |*h, p| h.* = p.step;
    const out = try gpa.alloc(ParasiticNetwork, ends.len + 1);
    defer gpa.free(out);
    @memset(out, .empty);
    defer for (out) |*n| n.deinit(gpa);
    try envelope.derivativesInto(gpa, nominal, ends, steps, out, diag);
    const derivatives = try gpa.alloc(*const ParasiticNetwork, ends.len);
    defer gpa.free(derivatives);
    for (derivatives, out[1..]) |*d, *n| d.* = n;
    try writeValues(.{ .w = w, .values = &.{&out[0]}, .nets = nets, .diag = diag, .parameters = parameters, .derivatives = derivatives }, gpa, head);
}

// ---- private ----

/// Refuses `others` unless each is canonical with `first`'s nodes.
fn checkSameNodes(first: *const ParasiticNetwork, others: []const *const ParasiticNetwork, diag: *Diagnostic) Error!void {
    for (others) |other| {
        try net.checkCanonical(other, diag);
        if (!std.mem.eql(u32, other.node_net.items, first.node_net.items)) {
            diag.what = "process corners whose networks have different nodes";
            return error.Unrepresentable;
        }
    }
}

/// The file over `ctx.values`, each canonical and aligned element for element.
fn writeValues(ctx: Ctx, gpa: Allocator, head: *const Header) Error!void {
    const network = ctx.values[0];
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const given = try ctx.nets.given(arena.allocator(), network);
    var c = ctx;
    c.names = .{ .net_name = given.name, .spelling = .dspf, .pin_node = c.nets.pin_node };
    const nets = network.node_net.items;
    assert(c.values.len <= 3);
    for (c.values) |aligned| assert(std.mem.eql(Kind, aligned.kind.items, network.kind.items));
    var start: usize = 0;
    while (start < nets.len) : (start = net.netRunEnd(nets, start)) {
        try net.checkLabels(c.nets.ports, @fromBackingInt(nets[start]), c.diag);
        // A port node must be one of its net's own, and a labelled net has
        // one: a reader walks from it. A reference can make a net with no
        // label a port.
        const pin = if (nets[start] < c.nets.pin_node.len) c.nets.pin_node[nets[start]] else NodeId.ground;
        if (pin == .ground and c.nets.ports.nameOf(@fromBackingInt(nets[start])) == null) continue;
        if (pin == .ground or @backingInt(pin) < start or @backingInt(pin) >= net.netRunEnd(nets, start)) {
            c.diag.net = nets[start];
            c.diag.what = "a net whose port node is not one of its nodes";
            return error.Unrepresentable;
        }
    }

    const w = c.w;
    // The edition the file follows: 2009's process-variation extension
    // only when it carries `*VARIATION_PARAMETERS` and `*SC`.
    const edition = if (c.parameters.len > 0) "IEEE 1481-2009" else "IEEE 1481-1999";
    try w.print("*SPEF \"{s}\"\n*DESIGN \"{s}\"\n*DATE \"{s}\"\n", .{ edition, head.layout_path, head.timestamp orelse "" });
    try w.print("*VENDOR \"gpurify\"\n*PROGRAM \"gpurify\"\n*VERSION \"{s}\"\n// deck {s}\n", .{ head.tool_version, head.deck_path });
    if (c.nets.subckt) |s| if (s.referenceOf(head)) |path| try w.print("// reference {s}\n", .{path});
    try header.writeState(w, "//", head);
    try net.writeGenerated(w, "//", nets, given.generated);
    if (c.triplet) |names| try w.print("// triplet {s} {s} {s}\n", .{ names[0], names[1], names[2] });
    try w.writeAll("*DESIGN_FLOW \"EXTRACTED\"\n*DIVIDER /\n*DELIMITER :\n*BUS_DELIMITER [ ]\n" ++
        "*T_UNIT 1 NS\n*C_UNIT 1 FF\n*R_UNIT 1 OHM\n*L_UNIT 0.000001 UH\n\n");
    if (c.parameters.len > 0) try w.writeAll("*VARIATION_PARAMETERS\n");
    for (c.parameters, 1..) |p, index| {
        try w.print("{d} {s} INTERCONNECT 0 ", .{ index, p.name });
        try float.display(w, p.step);
        try w.writeByte('\n');
    }
    if (c.parameters.len > 0) try w.writeByte('\n');

    var totals: [3]std.ArrayList(f64) = @splat(.empty);
    defer for (&totals) |*t| t.deinit(gpa);
    for (c.values, totals[0..c.values.len]) |aligned, *t| try aligned.capacitancePerNetInto(gpa, t);
    // Each coupling between two nets by its far node's net, so that net's
    // section lists it too, as `far_net << 32 | row`, ascending.
    var incoming: std.ArrayList(u64) = .empty;
    defer incoming.deinit(gpa);
    for (network.kind.items, network.from.items, network.to.items, 0..) |kind, from, to, row| {
        if (kind != .coupling_cap) continue;
        const near = try net.nodePlace(network, from, c.diag);
        const far = try net.nodePlace(network, to, c.diag);
        if (far.net != near.net) try incoming.append(gpa, @as(u64, far.net) << 32 | row);
    }
    std.mem.sortUnstable(u64, incoming.items, {}, std.sort.asc(u64));

    var terminals: std.ArrayList(subckt.Terminal) = .empty;
    if (c.nets.subckt) |s| try subckt.terminalsByNetInto(arena.allocator(), s, &terminals);

    // One `*D_NET` per run of nodes; two cursors, sound after checkCanonical.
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
        if (c.reduced) |r| if (r.table.find(id)) |row| {
            assert(mirror_end == mirror); // a reduced net holds no coupling
            try rnet.writeBlock(w, r, row, c.names, c.diag);
            continue;
        };
        try w.writeAll("*D_NET ");
        try net.writeNameAs(w, id, c.names, c.diag);
        try w.writeByte(' ');
        for (totals[0..c.values.len], 0..) |t, k| {
            if (k > 0) try w.writeByte(':');
            try float.fixed6(w, t.items[id]);
        }
        try w.writeByte('\n');
        const port = id < c.nets.pin_node.len and c.nets.pin_node[id] != .ground;
        const on: []const subckt.Terminal = if (port) &.{} else subckt.terminalsOn(terminals.items, id);
        // No per-terminal direction is known, so every pin is bidirectional.
        if (port or on.len > 0) try w.writeAll("*CONN\n");
        if (port) {
            try w.writeAll("*P ");
            try net.writeNameAs(w, id, c.names, c.diag);
            try w.writeAll(" B\n");
        }
        for (on) |t| {
            try w.writeAll("*I ");
            try rnet.writePin(w, c.nets.subckt.?, t, c.diag);
            try w.writeAll(" B\n");
        }

        _ = try section(c, element, element_end, incoming.items[mirror..mirror_end], .cap);
        var resistors = try section(c, element, element_end, &.{}, .res);
        for (on) |t| {
            try number(c, .res, &resistors);
            try rnet.writePin(w, c.nets.subckt.?, t, c.diag);
            try w.writeByte(' ');
            try net.writeNodeAs(w, network, c.nets.subckt.?.terminalsOf(t.device).nodes[t.position], c.names, c.diag);
            try w.writeAll(if (c.values.len == 1) " 0\n" else " 0:0:0\n");
        }
        _ = try section(c, element, element_end, &.{}, .induc);
        // IEEE 1481 has no mutual inductance, nor a resistor between two
        // nets or to ground: comments keep both in the file.
        for (element..element_end) |row| if (network.kind.items[row] == .mutual_inductance) {
            try w.writeAll("// mutual ");
            try elementLine(c, row, .from_first);
        };
        for (element..element_end) |row| if (network.kind.items[row] == .substrate_resistance) {
            try w.writeAll("// substrate ");
            try elementLine(c, row, .from_first);
        };
        // A junction's silicon node hangs on the substrate resistors.
        for (element..element_end) |row| if (network.kind.items[row] == .junction_cap) {
            try w.writeAll("// junction ");
            try elementLine(c, row, .from_first);
        };
        try w.writeAll("*END\n\n");
    }
    // A row no net claimed points outside the node columns.
    if (element != network.elementCount()) {
        c.diag.what = "a parasitic element on a node outside the network";
        return error.Unrepresentable;
    }
}

/// One numbered section over rows `[lo, hi)` of its kinds, then `mirrored`
/// (`far_net << 32 | row`), other nets' couplings onto this one; how many
/// lines it wrote.
fn section(c: Ctx, lo: usize, hi: usize, mirrored: []const u64, which: Section) Error!u32 {
    const network = c.values[0];
    var index: u32 = 0;
    for (lo..hi) |row| {
        const in: ?Section = switch (network.kind.items[row]) {
            .ground_cap, .coupling_cap => .cap,
            .resistance => .res,
            .inductance => .induc,
            .mutual_inductance, .substrate_resistance, .junction_cap => null,
        };
        if (in != which) continue;
        try number(c, which, &index);
        try elementLine(c, row, .from_first);
    }
    for (mirrored) |entry| {
        try number(c, which, &index);
        try elementLine(c, @as(u32, @truncate(entry)), .far_first);
    }
    return index;
}

/// The next line's number, after the section's heading for the first.
fn number(c: Ctx, which: Section, index: *u32) Error!void {
    if (index.* == 0) try c.w.writeAll(switch (which) {
        .cap => "*CAP\n",
        .res => "*RES\n",
        .induc => "*INDUC\n",
    });
    index.* += 1;
    try c.w.print("{d} ", .{index.*});
}

/// `<node> [<node> | 0] <values>\n` for element `row`. A missing far node is
/// omitted on a capacitance, `0` (ground) on a substrate resistance, and
/// refused on anything else.
fn elementLine(c: Ctx, row: usize, order: enum { from_first, far_first }) Error!void {
    const network = c.values[0];
    const from = network.from.items[row];
    const to = network.to.items[row];
    const first, const second = switch (order) {
        .from_first => .{ from, to },
        .far_first => .{ to, from },
    };
    try net.writeNodeAs(c.w, network, first, c.names, c.diag);
    if (second != .ground) {
        try c.w.writeByte(' ');
        try net.writeNodeAs(c.w, network, second, c.names, c.diag);
    } else switch (network.kind.items[row]) {
        .ground_cap, .coupling_cap => {},
        .substrate_resistance => try c.w.writeAll(" 0"),
        .resistance, .inductance, .mutual_inductance, .junction_cap => {
            c.diag.what = "a resistance or inductance with no far node";
            return error.Unrepresentable;
        },
    }
    try c.w.writeByte(' ');
    for (c.values, 0..) |aligned, k| {
        if (k > 0) try c.w.writeByte(':');
        try float.fixed6(c.w, aligned.value.items[row]);
    }
    const varies = switch (network.kind.items[row]) {
        .ground_cap, .coupling_cap, .resistance => c.derivatives.len > 0,
        .inductance, .mutual_inductance, .substrate_resistance, .junction_cap => false,
    };
    if (varies) try c.w.writeAll(" *SC");
    if (varies) for (c.derivatives, 1..) |d, index| {
        try c.w.print(" {d}:", .{index});
        try float.debug(c.w, d.value.items[row]);
    };
    try c.w.writeByte('\n');
}
