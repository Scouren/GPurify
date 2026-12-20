//! The parasitics of a multi-die assembly (catalog PEX-015): `gpurify
//! system --format spef|dspf`. In: every die read and extracted, the bonds'
//! bonded bump pairs, the assembled nets (checks.zig `assemble`) and each
//! bond's interface resistance and capacitance from the system file. Out:
//! one `ParasiticNetwork` whose nets are the assembled nets, named as LVS
//! names them (`<die>.<label>`, a joined net by its lowest named member),
//! with the port table and port nodes the writers take.
//!
//! Each die is extracted alone with its own deck, as `gpurify pex` would
//! (checks_pex.zig): its TSVs by its `pex_tsv` lines, its redistribution
//! layers by their `pex` rows, an interposer as a die whose deck is its
//! wiring's stack. The dies' nodes are then numbered net by net of the
//! assembly, die by die within a net, and every bonded bump pair is the
//! bond's `resistance_ohm` between the first nodes of its two die nets,
//! with half its `capacitance_ff` to ground on each: one micro-bump or
//! hybrid-bond interface, a π. Not modelled: the coupling between the
//! facing top layers of two dies across the bond (each die's field ends
//! at its own top), and nodes inside devices (`pex_device gate_sheet`,
//! refused).
//!
//! Contents:
//! - `pub const Assembly = struct { network, ports, pin_node }`
//! - `pub const Inputs = struct { ... }`
//! - `pub fn extractInto(arena: Allocator, device: Device, in: Inputs, out: *Assembly, why: *[]const u8) Allocator.Error!bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Device = geom.Device;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const System = ingest.system.System;
const check = @import("check");
const PortTable = check.topology.PortTable;
const NetId = check.topology.NetId;
const extract = @import("extract");
const NodeId = extract.network.NodeId;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const load_ = @import("../load.zig");
const Die = load_.Die;
const Loaded = load_.Loaded;
const Extracted = @import("../extracted.zig").Extracted;
const run_ = @import("../run.zig");
const checks_pex = @import("../checks_pex.zig");
const subckt_build = @import("../subckt_build.zig");
const Bump = @import("bonds.zig").Bump;

/// The assembly's network, its nets named, and each net's port node
/// (`.ground`: none), as `export.spef.writeSpef` takes them. A name's
/// `poly` is 0: an assembled net spans dies, so no one polygon is its.
pub const Assembly = struct {
    network: ParasiticNetwork = .empty,
    ports: PortTable = .{},
    pin_node: []const NodeId = &.{},
};

/// What a system run assembled: the description, every die as read, the
/// deck it was extracted with (its system `tsv` joined) and its extraction
/// (`dies[i]`, `decks[i]`, `extracted[i]` are `spec.dies[i]`), each bond's
/// faces' bumps and bonded pairs, and per die net (`offset[die] + net`) its
/// assembled net, whose name is `net_name[class]`.
pub const Inputs = struct {
    spec: *const System,
    dies: []const Die,
    decks: []const ingest.deck.Deck,
    extracted: []const *const Extracted,
    faces: []const [2][]const Bump,
    pairs: []const []const [2]u32,
    class: []const u32,
    offset: []const u32,
    net_name: []const ?StrId,
    strings: *const StrTable,
};

/// The assembly's parasitics into `out` (empty), every allocation in
/// `arena`; false with `why` set when a die's extraction refuses, a die's
/// network has nodes inside devices, or a bond with bonded bumps states no
/// interface values.
pub fn extractInto(arena: Allocator, device: Device, in: Inputs, out: *Assembly, why: *[]const u8) Allocator.Error!bool {
    assert(in.dies.len == in.spec.dies.len and in.extracted.len == in.dies.len and in.decks.len == in.dies.len);
    assert(in.faces.len == in.spec.bonds.len and in.pairs.len == in.faces.len);
    for (in.spec.bonds, in.pairs, 0..) |bond, pairs, b| {
        if (pairs.len == 0 or in.spec.bond_interface[b] != null) continue;
        why.* = try std.fmt.allocPrint(arena, "the bond of die {s} to die {s} states no resistance_ohm and capacitance_ff, so its interface has no value", .{ in.spec.dies[bond[0].die].name, in.spec.dies[bond[1].die].name });
        return false;
    }
    // Each die's network and port nodes, as `gpurify pex` extracts it.
    const networks = try arena.alloc(ParasiticNetwork, in.dies.len);
    const pins = try arena.alloc([]NodeId, in.dies.len);
    for (in.dies, in.decks, in.extracted, in.spec.dies, networks, pins) |*die, deck, extracted, spec, *network, *pin| {
        var compiled = die.deck;
        compiled.deck = deck;
        const loaded: Loaded = .{ .strings = in.strings.*, .grid = die.grid, .deck = compiled, .store = die.store, .provenance = die.provenance, .reference = null, .intent = null, .design = null };
        var outputs: run_.Outputs = .{};
        const status = try checks_pex.runPex(arena, arena, device, &loaded, extracted, &.{}, null, .{}, &outputs);
        network.* = outputs.parasitics orelse {
            why.* = try std.fmt.allocPrint(arena, "die {s}: {s}", .{ spec.name, switch (status) {
                .refused, .skipped => |reason| reason,
                .ran, .not_selected => "its extraction gave no network",
            } });
            return false;
        };
        if (network.inner_node.items.len != 0) {
            why.* = try std.fmt.allocPrint(arena, "die {s}: its network has nodes inside devices (pex_device gate_sheet or trench_contact), which the assembly does not join", .{spec.name});
            return false;
        }
        pin.* = try arena.alloc(NodeId, extracted.nets.netCount());
        subckt_build.pinNodesInto(arena, &loaded, extracted, &outputs, network, pin.*) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => {
                why.* = try std.fmt.allocPrint(arena, "die {s}: a label's layer is not valid geometry, so its port node cannot be placed", .{spec.name});
                return false;
            },
        };
    }
    const new_id = try renumber(arena, in, networks, &out.network);
    for (networks, new_id) |*network, ids| {
        for (network.from.items, network.to.items, network.kind.items, network.value.items) |from, to, kind, value| {
            if (to == .ground) {
                try out.network.push(arena, ids[@backingInt(from)], .ground, kind, value);
                continue;
            }
            try pushOrdered(arena, &out.network, ids[@backingInt(from)], ids[@backingInt(to)], kind, value);
        }
    }
    // Every bonded pair: its interface, a π.
    for (in.spec.bonds, in.faces, in.pairs, 0..) |bond, faces, pairs, b| {
        const values = in.spec.bond_interface[b] orelse continue;
        for (pairs) |pair| {
            var ends: [2]NodeId = undefined;
            for (&ends, bond, faces, pair) |*end, face, bumps, at| {
                const node = networks[face.die].firstNode(@backingInt(bumps[at].net)) orelse break;
                end.* = new_id[face.die][@backingInt(node)];
            } else {
                try pushOrdered(arena, &out.network, ends[0], ends[1], .resistance, values.resistance_ohm);
                for (ends) |end| try out.network.push(arena, end, .ground, .ground_cap, values.capacitance_ff / 2.0);
            }
        }
    }
    try out.network.sortCanonical(arena);
    try portsInto(arena, in.net_name, &out.ports);
    // A net's port node: the first of its die nets', die by die.
    const pin_node = try arena.alloc(NodeId, in.net_name.len);
    @memset(pin_node, .ground);
    for (pins, in.offset, new_id) |pin, offset, ids| for (pin, 0..) |node, net| {
        const slot = &pin_node[in.class[offset + net]];
        if (slot.* == .ground and node != .ground) slot.* = ids[@backingInt(node)];
    };
    out.pin_node = pin_node;
    return true;
}

// ---- private ----

/// Numbers every die's nodes by assembled net, then die, then node, into
/// `out`'s node columns; per die, each old node's new id.
fn renumber(arena: Allocator, in: Inputs, networks: []const ParasiticNetwork, out: *ParasiticNetwork) Allocator.Error![]const []const NodeId {
    const Key = struct { class: u32, die: u32, node: u32 };
    var keys: std.ArrayList(Key) = .empty;
    for (networks, in.offset, 0..) |*network, offset, die| for (network.node_net.items, 0..) |net, node| {
        try keys.append(arena, .{ .class = in.class[offset + net], .die = @intCast(die), .node = @intCast(node) });
    };
    std.mem.sort(Key, keys.items, {}, struct {
        fn less(_: void, a: Key, b: Key) bool {
            if (a.class != b.class) return a.class < b.class;
            if (a.die != b.die) return a.die < b.die;
            return a.node < b.node;
        }
    }.less);
    const ids = try arena.alloc([]NodeId, networks.len);
    for (ids, networks) |*i, *network| i.* = try arena.alloc(NodeId, network.nodeCount());
    for (keys.items, 0..) |k, at| {
        ids[k.die][k.node] = .at(at);
        try out.node_net.append(arena, k.class);
        try out.node_layer.append(arena, networks[k.die].node_layer.items[k.node]);
    }
    return ids;
}

/// A two-node element, its lower node first as every extraction writes
/// it; a mutual inductance keeps its order, which is its dot convention.
fn pushOrdered(arena: Allocator, out: *ParasiticNetwork, a: NodeId, b: NodeId, kind: extract.network.Kind, value: f64) Allocator.Error!void {
    const swap = kind != .mutual_inductance and @backingInt(a) > @backingInt(b);
    try out.push(arena, if (swap) b else a, if (swap) a else b, kind, value);
}

/// One name per named assembled net, the table's both orders.
fn portsInto(arena: Allocator, net_name: []const ?StrId, out: *PortTable) Allocator.Error!void {
    assert(out.net.items.len == 0);
    for (net_name, 0..) |name, net| if (name) |n| {
        try out.net.append(arena, @fromBackingInt(@as(u32, @intCast(net))));
        try out.name.append(arena, n);
        try out.poly.append(arena, @fromBackingInt(0));
    };
    const order = try arena.alloc(u32, out.net.items.len);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sort(u32, order, @as(*const PortTable, out), struct {
        fn less(t: *const PortTable, a: u32, b: u32) bool {
            const na = @backingInt(t.name.items[a]);
            const nb = @backingInt(t.name.items[b]);
            return na < nb or (na == nb and @backingInt(t.net.items[a]) < @backingInt(t.net.items[b]));
        }
    }.less);
    for (order) |i| {
        try out.by_name.append(arena, out.name.items[i]);
        try out.by_name_net.append(arena, out.net.items[i]);
    }
}
