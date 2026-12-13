//! Black boxes on the layout side (catalog LVS-033, LVS-067; report id
//! L29): each placement of a cell the deck's `lvs blackbox` names for the
//! layout becomes one device of kind `cell` on its pins' nets, and the
//! devices drawn under it leave the comparison, as KLayout's
//! `blank_circuit` and Netgen's `model ... blackbox` compare a cell by its
//! pins alone. A device is the box's by the cell that drew it
//! (member.zig), never by the box's extent; a pin is a label the cell
//! carries, or a net that crosses the box's edge unlabelled (pins.zig).
//! In: the layout graph, the design it came from, the rows and pins each
//! placement drew, the port names the reference kept for each such cell.
//! Out: the graph rewritten in place. Ported from
//! crates/check/src/lvs/blackbox.rs; membership by cell and unlabelled
//! pins are this port's.
//!
//! Contents:
//! - `pub const BoxPorts = struct`, `pub const Inputs = struct`, `pub const Error`
//! - `pub fn addBlackBoxes(gpa: Allocator, layout: *Graph, in: Inputs, owner: []u32, bad_name: *StrId) (Error || Allocator.Error)!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const LayerTable = ingest.deck.LayerTable;
const Swappable = ingest.deck.Swappable;
const Provenance = ingest.provenance.Provenance;
const BoxPin = ingest.provenance.BoxPin;
const no_box = ingest.provenance.no_box;
const max_cell_pins = ingest.netlist.max_cell_pins;
const graph = @import("../graph.zig");
const Graph = graph.Graph;
const Design = @import("../project.zig").Design;
const retainDevices = @import("../retain.zig").retainDevices;
const swappable_mod = @import("../swappable.zig");
const member = @import("member.zig");
const pins_mod = @import("pins.zig");

/// The ports the reference states for each cell it kept whole, CSR
/// (`Netlist.black_box_*`).
pub const BoxPorts = struct { cell: []const StrId = &.{}, port_start: []const u32 = &.{}, port: []const StrId = &.{} };

/// What `addBlackBoxes` reads: the extraction, the layers its markers are
/// derived from, the placements with the rows and pins each drew
/// (`Provenance`'s box columns), the reference's ports per kept cell and
/// the deck's `lvs swappable` rows.
pub const Inputs = struct {
    design: Design,
    layers: *const LayerTable,
    provenance: *const Provenance,
    ports: BoxPorts,
    swappable: []const Swappable,
    strings: *const StrTable,
};

pub const Error = error{
    /// A box whose pins need a position past `max_cell_pins` (`bad_name`
    /// names its cell), which a device's pin role cannot hold.
    TooManyPins,
    /// A box with unlabelled pins that pair with its unnamed ports in more
    /// than one way (`bad_name` names its cell): label them.
    AmbiguousPins,
    /// A layer membership reads that does not validate (`bad_name` names
    /// it).
    InvalidLayer,
};

/// Lists reused across boxes.
const Scratch = struct {
    extra: std.ArrayList([]const u8) = .empty,
    labelled: std.ArrayList(u32) = .empty,
    unlabelled: std.ArrayList(u32) = .empty,
    free_ports: std.ArrayList(u32) = .empty,
    position: std.ArrayList(u32) = .empty,
    roots: std.ArrayList(u16) = .empty,

    fn deinit(s: *Scratch, gpa: Allocator) void {
        inline for (@typeInfo(Scratch).@"struct".field_names) |f| @field(s, f).deinit(gpa);
    }
};

/// Replaces what each black box holds with one `cell` device whose model is
/// the cell's name: every device the box's cell drew is dropped, with the
/// nets only such devices reached that are no port; each box gets one
/// terminal per distinct `(pin, net)`, role `pin = k` with `k` the pin's
/// position among the reference's ports for the cell: a label's by its
/// name, one it does not state past them in name order; an unlabelled
/// pin's by `pins.pairUnlabelled`, past both when no port is free. The
/// box's own wiring stays in the nets as drawn. `owner` gets each drawn
/// device's box, or `no_box` (one row per device of `layout` as given).
pub fn addBlackBoxes(gpa: Allocator, layout: *Graph, in: Inputs, owner: []u32, bad_name: *StrId) (Error || Allocator.Error)!void {
    const p = in.provenance;
    const drawn = layout.deviceCount();
    assert(drawn == in.design.devices.marker.items.len and owner.len == drawn);
    @memset(owner, no_box);
    if (p.blackBoxCount() == 0) return;
    var bad_layer: LayerId = undefined;
    member.boxOfDevicesInto(gpa, in.design, in.layers, p, owner, &bad_layer) catch |err| switch (err) {
        error.InvalidLayer => {
            bad_name.* = in.layers.name(bad_layer);
            return error.InvalidLayer;
        },
        error.OutOfMemory => return error.OutOfMemory,
    };
    var kept: std.ArrayList(u32) = .empty;
    defer kept.deinit(gpa);
    for (owner, 0..) |o, d| if (o == no_box) try kept.append(gpa, @intCast(d));
    for (0..p.blackBoxCount()) |b| try kept.append(gpa, drawn + @as(u32, @intCast(b)));

    var boundary: pins_mod.Boundary = .{};
    defer boundary.deinit(gpa);
    try pins_mod.boundaryInto(gpa, in.design, in.layers, p, &boundary);
    var terminals: std.ArrayList([2]u32) = .empty;
    defer terminals.deinit(gpa);
    var scratch: Scratch = .{};
    defer scratch.deinit(gpa);
    for (p.box_cell.items, 0..) |cell, at| {
        terminals.clearRetainingCapacity();
        terminalsInto(gpa, in, &boundary, @intCast(at), &scratch, &terminals) catch |err| switch (err) {
            error.TooManyPins, error.AmbiguousPins => {
                bad_name.* = cell;
                return err;
            },
            else => |e| return e,
        };
        std.mem.sortUnstable([2]u32, terminals.items, {}, lessPair);
        try layout.device_kind.append(gpa, .cell);
        try layout.device_model.append(gpa, cell);
        for (terminals.items, 0..) |t, i| {
            if (i > 0 and terminals.items[i - 1][0] == t[0] and terminals.items[i - 1][1] == t[1]) continue;
            try layout.terminal_net.append(gpa, t[1]);
            try layout.terminal_role.append(gpa, .{ .pin = @intCast(t[0]) });
        }
        try layout.device_terminal_start.append(gpa, @intCast(layout.terminal_net.items.len));
        try layout.device_param_start.append(gpa, @intCast(layout.param.items.len));
    }
    try graph.transposeInto(gpa, layout, layout.netCount());
    try retainDevices(gpa, layout, kept.items);
}

// ---- private ----

/// Box `at`'s `(position, net)` terminals into `out`: its labels, then its
/// unlabelled boundary nets.
fn terminalsInto(gpa: Allocator, in: Inputs, boundary: *const pins_mod.Boundary, at: u32, s: *Scratch, out: *std.ArrayList([2]u32)) (Error || Allocator.Error)!void {
    const p = in.provenance;
    const cell = p.box_cell.items[at];
    const stated = statedPorts(in.ports, cell);
    assert(stated.len <= max_cell_pins);
    const range = std.sort.equalRange(BoxPin, p.box_pins.items, at, orderBox);
    const pins = p.box_pins.items[range[0]..range[1]];
    s.extra.clearRetainingCapacity();
    s.labelled.clearRetainingCapacity();
    for (pins) |pin| {
        assert(pin.box == at);
        try s.labelled.append(gpa, @backingInt(in.design.nets.netOf(pin.poly)));
        if (std.mem.indexOfScalar(StrId, stated, pin.name) == null) try s.extra.append(gpa, in.strings.resolve(pin.name));
    }
    std.mem.sortUnstable([]const u8, s.extra.items, {}, lessText);
    s.extra.shrinkRetainingCapacity(uniqueText(s.extra.items));
    for (pins) |pin| {
        const position = std.mem.indexOfScalar(StrId, stated, pin.name) orelse
            stated.len + (rankOf(s.extra.items, in.strings.resolve(pin.name)) orelse 0);
        try out.append(gpa, .{ @intCast(position), @backingInt(in.design.nets.netOf(pin.poly)) });
    }

    s.unlabelled.clearRetainingCapacity();
    for (boundary.netsOf(at)) |net| {
        if (std.mem.indexOfScalar(u32, s.labelled.items, net) == null) try s.unlabelled.append(gpa, net);
    }
    s.free_ports.clearRetainingCapacity();
    for (stated, 0..) |name, k| {
        const named = for (pins) |pin| (if (pin.name == name) break true) else false;
        if (!named) try s.free_ports.append(gpa, @intCast(k));
    }
    try s.roots.resize(gpa, stated.len);
    _ = swappable_mod.rootsInto(in.swappable, cell, stated, s.roots.items);
    const one_class = for (s.free_ports.items) |k| (if (s.roots.items[k] != s.roots.items[s.free_ports.items[0]]) break false) else true;
    try s.position.resize(gpa, s.unlabelled.items.len);
    if (!pins_mod.pairUnlabelled(s.unlabelled.items, s.free_ports.items, one_class, stated.len + s.extra.items.len, s.position.items)) return error.AmbiguousPins;
    for (s.unlabelled.items, s.position.items) |net, position| try out.append(gpa, .{ position, net });
    for (out.items) |t| if (t[0] >= max_cell_pins) return error.TooManyPins;
}

fn statedPorts(ports: BoxPorts, cell: StrId) []const StrId {
    for (ports.cell, 0..) |c, row| if (c == cell) return ports.port[ports.port_start[row]..ports.port_start[row + 1]];
    return &.{};
}

fn orderBox(box: u32, pin: BoxPin) std.math.Order {
    return std.math.order(box, pin.box);
}

fn lessText(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn lessPair(_: void, a: [2]u32, b: [2]u32) bool {
    return if (a[0] != b[0]) a[0] < b[0] else a[1] < b[1];
}

fn uniqueText(sorted: [][]const u8) usize {
    var unique: usize = 0;
    for (sorted) |t| {
        if (unique > 0 and std.mem.eql(u8, sorted[unique - 1], t)) continue;
        sorted[unique] = t;
        unique += 1;
    }
    return unique;
}

fn rankOf(sorted: []const []const u8, text: []const u8) ?usize {
    for (sorted, 0..) |t, at| if (std.mem.eql(u8, t, text)) return at;
    return null;
}
