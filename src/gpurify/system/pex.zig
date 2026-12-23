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
//! hybrid-bond interface, a π. A bond that states a `pillar` instead gives
//! each pair the resistance of a column on the area its bumps share, and
//! couples pairs of different nets within its reach, half at each end
//! (pillars.zig). Across a face-to-face bond (neither face a
//! die's TSV back), the nets the two dies' `pex_field` policies solved, or
//! every net where the bond says `joint_region: all`, are
//! solved again in one region spanning both stacks (joint.zig), and the
//! change it makes is laid over the dies' own values, closed-form ones
//! too, couplings between
//! the dies' nets included: the lower-listed die is the bottom of that
//! region. Where either die's deck keeps no coupling (`extraction c|rc`)
//! a bond's couplings are ground, and where one keeps no capacitance (`r`)
//! a bond has none. Not modelled: nodes inside devices (`pex_device gate_sheet`,
//! refused).
//!
//! Contents:
//! - `pub const Assembly = struct { network, ports, pin_node, notes }`
//! - `pub const Inputs = struct { ... }`
//! - `pub fn extractInto(arena: Allocator, device: Device, in: Inputs, out: *Assembly, why: *[]const u8) Allocator.Error!bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Device = geom.Device;
const Grid = geom.Grid;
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
const bonds = @import("bonds.zig");
const Bump = bonds.Bump;
const joint = @import("joint.zig");
const pillars = @import("pillars.zig");

/// The assembly's network, its nets named, and each net's port node
/// (`.ground`: none), as `export.spef.writeSpef` takes them. A name's
/// `poly` is 0: an assembled net spans dies, so no one polygon is its.
pub const Assembly = struct {
    network: ParasiticNetwork = .empty,
    ports: PortTable = .{},
    pin_node: []const NodeId = &.{},
    /// What each die's network leaves out (`Outputs.left_out`), its die
    /// named.
    notes: std.ArrayList([]const u8) = .empty,
};

/// What a system run assembled: the description, every die as read, the
/// deck it was extracted with (its system `tsv` joined) and its extraction
/// (`dies[i]`, `decks[i]`, `extracted[i]` are `spec.dies[i]`), each bond's
/// faces' bumps and bonded pairs, and per die net (`offset[die] + net`) its
/// assembled net, whose name is `net_name[class]`; the assembly's grid
/// and each die's placement on it.
pub const Inputs = struct {
    spec: *const System,
    grid: Grid,
    placement: []const bonds.Placement,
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

/// What a bond keeps of its capacitances.
const Keep = enum { nothing, ground, coupling };

/// The assembly's parasitics into `out` (empty), every allocation in
/// `arena`; false with `why` set when a die's extraction refuses, a die's
/// network has nodes inside devices, or a bond with bonded bumps states no
/// interface values.
pub fn extractInto(arena: Allocator, device: Device, in: Inputs, out: *Assembly, why: *[]const u8) Allocator.Error!bool {
    assert(in.dies.len == in.spec.dies.len and in.extracted.len == in.dies.len and in.decks.len == in.dies.len);
    assert(in.faces.len == in.spec.bonds.len and in.pairs.len == in.faces.len);
    for (in.spec.bonds, in.pairs, 0..) |bond, pairs, b| {
        if (pairs.len == 0 or in.spec.bond_interface[b] != null or in.spec.bond_pillar[b] != null) continue;
        why.* = try std.fmt.allocPrint(arena, "the bond of die {s} to die {s} states no resistance_ohm and capacitance_ff and no pillar, so its interface has no value", .{ in.spec.dies[bond[0].die].name, in.spec.dies[bond[1].die].name });
        return false;
    }
    // Each die's network and port nodes, as `gpurify pex` extracts it.
    const networks = try arena.alloc(ParasiticNetwork, in.dies.len);
    const pins = try arena.alloc([]NodeId, in.dies.len);
    const solved = try arena.alloc([]const u32, in.dies.len);
    for (in.dies, in.decks, in.extracted, in.spec.dies, networks, pins, solved) |*die, deck, extracted, spec, *network, *pin, *field| {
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
        field.* = outputs.field_solved;
        for (outputs.left_out) |note| try out.notes.append(arena, try std.fmt.allocPrint(arena, "die {s}: {s}", .{ spec.name, note }));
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
    if (!try acrossBonds(arena, device, in, networks, solved, new_id, &out.network, why)) return false;
    for (0..in.spec.bonds.len) |b| if (!try interfaceInto(arena, in, b, networks, new_id, &out.network, why)) return false;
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

/// Every bonded pair of bond `b`, between the first nodes of its two die
/// nets: its interface, a π, or its pillar and the pillars' couplings;
/// false with `why` set where two pillars meet.
fn interfaceInto(arena: Allocator, in: Inputs, b: usize, networks: []const ParasiticNetwork, new_id: []const []const NodeId, out: *ParasiticNetwork, why: *[]const u8) Allocator.Error!bool {
    const bond = in.spec.bonds[b];
    const pairs = in.pairs[b];
    // A pair whose net has no node (it was fill) has no ends.
    const ends = try arena.alloc(?[2]NodeId, pairs.len);
    for (ends, pairs) |*end, pair| {
        var at: [2]NodeId = undefined;
        end.* = for (&at, bond, in.faces[b], pair) |*n, face, bumps, bump| {
            const node = networks[face.die].firstNode(@backingInt(bumps[bump].net)) orelse break null;
            n.* = new_id[face.die][@backingInt(node)];
        } else at;
    }
    if (in.spec.bond_interface[b]) |values| for (ends) |end| if (end) |e| {
        try pushOrdered(arena, out, e[0], e[1], .resistance, values.resistance_ohm);
        for (e) |n| try out.push(arena, n, .ground, .ground_cap, values.capacitance_ff / 2.0);
    };
    const pillar = in.spec.bond_pillar[b] orelse return true;
    const columns = try pillars.columnsInto(arena, pillar, in.faces[b], pairs, in.grid);
    for (ends, columns) |end, c| if (end) |e| try pushOrdered(arena, out, e[0], e[1], .resistance, c.resistance_ohm);
    const keep = keepOf(in.decks, bond);
    if (keep == .nothing) return true;
    var couplings: std.ArrayList(pillars.Coupling) = .empty;
    var touching: [2]u32 = undefined;
    pillars.couplingsInto(arena, pillar, columns, &couplings, &touching) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Touching => {
            const at = columns[touching[0]].at;
            why.* = try std.fmt.allocPrint(arena, "the bond of die {s} to die {s}: the pillar at ({d}, {d}) µm meets its neighbour, where no pair model holds", .{ in.spec.dies[bond[0].die].name, in.spec.dies[bond[1].die].name, at[0], at[1] });
            return false;
        },
    };
    for (couplings.items) |c| {
        const x = ends[c.a] orelse continue;
        const y = ends[c.b] orelse continue;
        if (out.node_net.items[@backingInt(x[0])] == out.node_net.items[@backingInt(y[0])]) continue;
        for (x, y) |p, q| switch (keep) {
            .nothing => unreachable,
            .ground => for ([2]NodeId{ p, q }) |n| try out.push(arena, n, .ground, .ground_cap, c.ff / 2.0),
            .coupling => try pushOrdered(arena, out, p, q, .coupling_cap, c.ff / 2.0),
        };
    }
    return true;
}

/// What `bond` keeps: the least its two decks' extractions keep.
fn keepOf(decks: []const ingest.deck.Deck, bond: [2]ingest.system.Face) Keep {
    var keep: Keep = .coupling;
    for (bond) |face| {
        const kind = decks[face.die].extraction.kind;
        if (kind == .r) return .nothing;
        if (!kind.keepsCoupling()) keep = .ground;
    }
    return keep;
}

/// Every face-to-face bond's joint region laid over `out`: each change
/// added to the element it changes, or a new one; false with `why` set.
fn acrossBonds(arena: Allocator, device: Device, in: Inputs, networks: []const ParasiticNetwork, solved: []const []const u32, new_id: []const []const NodeId, out: *ParasiticNetwork, why: *[]const u8) Allocator.Error!bool {
    const Key = struct { from: NodeId, to: NodeId, kind: extract.network.Kind };
    var element: std.AutoHashMapUnmanaged(Key, u32) = .empty;
    var indexed = false;
    for (in.spec.bonds, in.spec.bond_region, in.spec.bond_pillar) |bond, region, pillar| {
        const keep = keepOf(in.decks, bond);
        if (keep == .nothing) continue;
        const lower: u1 = @intFromBool(bond[1].die < bond[0].die);
        const order = [2]ingest.system.Face{ bond[lower], bond[1 - lower] };
        if (region == .field and solved[order[0].die].len + solved[order[1].die].len == 0) continue;
        if (backFace(in.spec, order[0]) or backFace(in.spec, order[1])) {
            if (region == .field) continue;
            why.* = try std.fmt.allocPrint(arena, "the bond of die {s} to die {s}: joint_region all needs a face-to-face bond, and a face is its die's TSV back", .{ in.spec.dies[bond[0].die].name, in.spec.dies[bond[1].die].name });
            return false;
        }
        var dies: [2]joint.Die = undefined;
        for (&dies, order) |*d, face| {
            d.* = try jointDie(arena, in, face, solved[face.die], why) orelse return false;
            if (region == .all) d.selected = try allNets(arena, d.*, &networks[face.die]);
        }
        if (dies[0].selected.len + dies[1].selected.len == 0) continue;
        const gap: ?extract.bond_stack.Gap = if (pillar) |p| (if (p.height_nm > 0.0) .{ .height_nm = p.height_nm, .k = p.dielectric_k } else null) else null;
        var correction: joint.Correction = .{};
        if (!try joint.solveInto(arena, device, in.grid, dies, gap, &correction, why)) return false;
        if (!indexed) {
            for (out.from.items, out.to.items, out.kind.items, 0..) |from, to, kind, i| {
                if (kind == .ground_cap or kind == .coupling_cap) try element.put(arena, .{ .from = from, .to = to, .kind = kind }, @intCast(i));
            }
            indexed = true;
        }
        const k = correction.net.len;
        const node = try arena.alloc(NodeId, k);
        for (node, correction.die, correction.net) |*n, side, net| {
            const die = order[side].die;
            n.* = if (networks[die].firstNode(net)) |first| new_id[die][@backingInt(first)] else .ground;
        }
        for (0..k) |i| {
            if (node[i] == .ground) continue;
            var ground: f64 = 0.0;
            for (correction.delta_ff[i * k ..][0..k], 0..) |d, j| {
                // A coupling not kept is ground: only the net's own total moves.
                if (keep == .coupling or j == i) ground += d;
            }
            try addTo(arena, out, &element, node[i], .ground, .ground_cap, ground);
            if (keep == .coupling) for (i + 1..k) |j| {
                if (node[j] == .ground) continue;
                const lo = if (@backingInt(node[i]) < @backingInt(node[j])) node[i] else node[j];
                const hi = if (lo == node[i]) node[j] else node[i];
                try addTo(arena, out, &element, lo, hi, .coupling_cap, 0.0 - correction.delta_ff[i * k + j]);
            };
        }
    }
    return true;
}

/// Every net of `die` the region can solve, ascending: one with a node in
/// its network (fill left it) and a shape the field solve meshes.
fn allNets(arena: Allocator, die: joint.Die, network: *const ParasiticNetwork) Allocator.Error![]const u32 {
    const in_field = try arena.alloc(bool, die.net_count);
    @memset(in_field, false);
    for (die.poly_net, 0..) |net, poly| {
        if (net < die.net_count and extract.mesh.inField(die.stack, die.global, die.store.polyLayer(@fromBackingInt(@as(u32, @intCast(poly)))))) in_field[net] = true;
    }
    var out: std.ArrayList(u32) = .empty;
    for (in_field, 0..) |yes, net| if (yes and network.firstNode(@intCast(net)) != null) try out.append(arena, @intCast(net));
    return out.items;
}

/// `value` added to `out`'s element `from`–`to` of `kind`, or pushed as one.
fn addTo(arena: Allocator, out: *ParasiticNetwork, element: anytype, from: NodeId, to: NodeId, kind: extract.network.Kind, value: f64) Allocator.Error!void {
    const got = try element.getOrPut(arena, .{ .from = from, .to = to, .kind = kind });
    if (got.found_existing) {
        out.value.items[got.value_ptr.*] += value;
        return;
    }
    got.value_ptr.* = @intCast(out.elementCount());
    try out.push(arena, from, to, kind, value);
}

/// Whether `face` is its die's TSV back: a face-to-back bond.
fn backFace(spec: *const System, face: ingest.system.Face) bool {
    const tsv = spec.dies[face.die].tsv orelse return false;
    return std.mem.eql(u8, tsv.back, face.layer);
}

/// The die of `face` as the joint region reads it; null with `why` set
/// when its face layer states no height and thickness.
fn jointDie(arena: Allocator, in: Inputs, face: ingest.system.Face, selected: []const u32, why: *[]const u8) Allocator.Error!?joint.Die {
    const die = &in.dies[face.die];
    const deck = &in.decks[face.die];
    const extracted = in.extracted[face.die];
    const stack = checks_pex.stackOf(&deck.stack);
    const name = in.spec.dies[face.die].name;
    const layer = deck.layers.id(in.strings, face.layer) orelse {
        why.* = try std.fmt.allocPrint(arena, "die {s}: its face {s} is not a layer of its deck", .{ name, face.layer });
        return null;
    };
    const row = @backingInt(layer);
    const stated = row < @min(stack.height_nm.len, stack.thickness_nm.len);
    const thickness = if (stated) stack.thickness_nm[row] else 0.0;
    const top = if (stated) stack.height_nm[row] + thickness else 0.0;
    if (!(thickness > 0.0) or !(top > 0.0) or !std.math.isFinite(top)) {
        why.* = try std.fmt.allocPrint(arena, "die {s}: its face {s} states no height and thickness in its pex rows, so the face-to-face bond's joint region has no bond plane", .{ name, face.layer });
        return null;
    }
    const rows = @max(die.store.layerCount(), stack.height_nm.len, stack.thickness_nm.len, stack.dielectric_k.len);
    return .{ .store = &die.store, .poly_net = extracted.nets.netColumn(), .net_count = extracted.nets.netCount(), .stack = stack, .rows = @intCast(rows), .global = deck.connectivity.bare, .grid = die.grid, .placement = in.placement[face.die], .selected = selected, .face_nm = top };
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
