//! Swappable pins on cells (report id L26, catalog LVS-030's cell form):
//! `lvs swappable "<cell>" <pin> <pin> ...` names pins of a cell, by port
//! name, that trade places, as Netgen's `permute` does for a subcircuit's
//! pins. In: a cell's port names in the reference's order and the deck's
//! rows. Out: each port position's role, a swappable pin's the lowest
//! position of its class, so a comparison pairs those pins of a cell
//! device as a set. The flat comparison remaps its black boxes' `cell`
//! devices here; the hierarchical one maps its cell pins with `rootsInto`.
//!
//! Contents:
//! - `pub fn rootsInto(rows: []const Swappable, cell: StrId, ports: []const StrId, out: []u16) bool`
//! - `pub fn unknownPin(rows: []const Swappable, cell: StrId, ports: []const StrId) ?StrId`
//! - `pub fn swapCellPins(gpa: Allocator, g: *Graph, rows: []const Swappable, cells: []const StrId, port_start: []const u32, port: []const StrId) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const StrId = @import("geom").StrId;
const Swappable = @import("ingest").deck.Swappable;
const max_cell_pins = @import("ingest").netlist.max_cell_pins;
const TerminalRole = @import("../topology/device.zig").TerminalRole;
const Graph = @import("graph.zig").Graph;

comptime {
    // A cell's pin positions `0..max_cell_pins` fit a pin role.
    assert(max_cell_pins - 1 == std.math.maxInt(@FieldType(TerminalRole, "pin")));
    assert(@sizeOf(TerminalRole) == 4);
}

/// Each port position's role into `out` (one per port): its own position,
/// or for a pin `rows` make swappable on `cell` the lowest position of its
/// class's pins among `ports`. Returns whether any position moved.
pub fn rootsInto(rows: []const Swappable, cell: StrId, ports: []const StrId, out: []u16) bool {
    assert(out.len == ports.len);
    assert(ports.len <= max_cell_pins);
    var moved = false;
    for (out, 0..) |*r, k| r.* = @intCast(k);
    for (rows) |row| {
        if (row.cell != cell) continue;
        var root: ?u16 = null;
        for (ports, out) |name, *r| {
            if (std.mem.indexOfScalar(StrId, row.pins, name) == null) continue;
            if (root) |at| {
                r.* = at;
                moved = true;
            } else root = r.*;
        }
    }
    for (out, 0..) |r, k| assert(r <= k);
    return moved;
}

/// A pin `rows` make swappable on `cell` that is none of `ports`, or null.
pub fn unknownPin(rows: []const Swappable, cell: StrId, ports: []const StrId) ?StrId {
    for (rows) |row| {
        if (row.cell != cell) continue;
        assert(row.pins.len >= 2);
        for (row.pins) |pin| if (std.mem.indexOfScalar(StrId, ports, pin) == null) return pin;
    }
    return null;
}

/// Gives every `cell` device of `g` whose model is `cells[c]` its
/// swappable pins' roles, `rootsInto` over the ports `port[port_start[c]..
/// port_start[c + 1]]`, both sides of the graph. A pin past the ports
/// keeps its role.
pub fn swapCellPins(gpa: Allocator, g: *Graph, rows: []const Swappable, cells: []const StrId, port_start: []const u32, port: []const StrId) Allocator.Error!void {
    assert(port_start.len == if (cells.len == 0) @as(usize, 0) else cells.len + 1);
    if (rows.len == 0) return;
    var roots: std.ArrayList(u16) = .empty;
    defer roots.deinit(gpa);
    for (cells, 0..) |cell, c| {
        const ports = port[port_start[c]..port_start[c + 1]];
        try roots.resize(gpa, ports.len);
        if (!rootsInto(rows, cell, ports, roots.items)) continue;
        for (g.device_kind.items, g.device_model.items, 0..) |kind, model, d| {
            if (kind != .cell or model != cell) continue;
            const span = g.device_terminal_start.items[d..][0..2];
            for (g.terminal_role.items[span[0]..span[1]]) |*role| role.* = rooted(role.*, roots.items);
        }
        for (g.net_terminal_device.items, g.net_terminal_role.items) |d, *role| {
            if (g.device_kind.items[d] == .cell and g.device_model.items[d] == cell) role.* = rooted(role.*, roots.items);
        }
    }
    g.assertValid();
}

// ---- private ----

fn rooted(role: TerminalRole, roots: []const u16) TerminalRole {
    const pin = switch (role) {
        .pin => |k| k,
        else => return role,
    };
    return if (pin < roots.len) .{ .pin = roots[pin] } else role;
}
