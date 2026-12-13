//! Which layout cell is compared with which reference subcircuit: the
//! correspondence list. The layout's top always pairs with the reference's
//! top; then each `lvs same_cells` statement, in deck order; then every
//! layout cell whose name is the name of exactly one reference subcircuit
//! (KLayout's `same_circuits`, Netgen's `equate classes`, and both tools'
//! pairing by name). A cell or subcircuit stated twice, or already paired,
//! keeps its first partner; a name the design does not hold pairs nothing.
//! A cell left without a partner is compared inside its parents.
//!
//! Six questions:
//! 1. In/out: the layout cells the top places, the subcircuits the
//!    reference top places, the deck's statements → `Pairs`.
//! 2. How many: one pair per paired cell, at most the smaller side's count.
//! 3. How wide: pair rows `u32`, `none` the sentinel; cells and
//!    subcircuits by their own ids.
//! 4. Access: by pair row, and by cell or subcircuit row to its pair.
//! 5. Lifetime: one LVS stage, in its arena.
//! 6. Parallel: none; one pass over each side.
//!
//! Contents:
//! - `pub const none`, `pub const Pairs = struct`, `Pairs.count(p: *const Pairs) u32`
//! - `pub const Sides = struct`
//! - `pub fn pairInto(arena: Allocator, sides: Sides, same: []const SameCells, strings: *const StrTable, out: *Pairs) Allocator.Error!void`
//! - `pub fn reachedInto(arena: Allocator, netlist: *const Netlist, top: SubcktId, out: *std.ArrayList(SubcktId)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const CellId = geom.hier.CellId;
const ingest = @import("ingest");
const Netlist = ingest.netlist.Netlist;
const SubcktId = ingest.netlist.SubcktId;
const SameCells = ingest.deck.SameCells;

/// No pair.
pub const none: u32 = std.math.maxInt(u32);

/// The correspondence (module doc). Pair 0 is the tops'.
pub const Pairs = struct {
    layout: std.ArrayList(CellId) = .empty,
    reference: std.ArrayList(SubcktId) = .empty,
    /// Per layout cell row, its pair or `none`.
    of_cell: []u32 = &.{},
    /// Per subcircuit row, its pair or `none`.
    of_subckt: []u32 = &.{},

    pub fn count(p: *const Pairs) u32 {
        return @intCast(p.layout.items.len);
    }
};

/// The two sides to pair: each layout cell's name by row, the cells the
/// layout top places (the top among them), the reference and the
/// subcircuits its top places (the top among them).
pub const Sides = struct {
    cell_name: []const StrId,
    cells: []const CellId,
    layout_top: CellId,
    netlist: *const Netlist,
    subckts: []const SubcktId,
    reference_top: SubcktId,
};

/// Pairs `sides` into `out`, as the module doc says.
pub fn pairInto(arena: Allocator, sides: Sides, same: []const SameCells, strings: *const StrTable, out: *Pairs) Allocator.Error!void {
    const n = sides.netlist;
    assert(std.mem.findScalar(CellId, sides.cells, sides.layout_top) != null);
    assert(std.mem.findScalar(SubcktId, sides.subckts, sides.reference_top) != null);
    out.* = .{};
    out.of_cell = try arena.alloc(u32, sides.cell_name.len);
    out.of_subckt = try arena.alloc(u32, n.subcktCount());
    @memset(out.of_cell, none);
    @memset(out.of_subckt, none);
    try add(arena, out, sides.layout_top, sides.reference_top);
    for (same) |row| {
        const cell = cellNamed(sides, strings.get(row.layout)) orelse continue;
        const subckt = subcktNamed(sides, strings.get(row.reference)) orelse continue;
        if (out.of_cell[@backingInt(cell)] == none and out.of_subckt[@backingInt(subckt)] == none) try add(arena, out, cell, subckt);
    }
    for (sides.cells) |cell| {
        if (out.of_cell[@backingInt(cell)] != none) continue;
        const subckt = subcktNamed(sides, sides.cell_name[@backingInt(cell)]) orelse continue;
        if (out.of_subckt[@backingInt(subckt)] == none) try add(arena, out, cell, subckt);
    }
    assert(out.of_cell[@backingInt(sides.layout_top)] == 0);
    assert(out.layout.items.len == out.reference.items.len);
}

/// The subcircuits `top` places, `top` among them, each once, children
/// before the subcircuits placing them. The hierarchy has no cycle (the
/// reader's flattening refused one).
pub fn reachedInto(arena: Allocator, netlist: *const Netlist, top: SubcktId, out: *std.ArrayList(SubcktId)) Allocator.Error!void {
    const cells = netlist.subcktCount();
    // 0 unseen, 1 on the walk, 2 done.
    const state = try arena.alloc(u8, cells);
    @memset(state, 0);
    const Frame = struct { cell: SubcktId, next: u32 };
    var stack: std.ArrayList(Frame) = .empty;
    try stack.append(arena, .{ .cell = top, .next = 0 });
    state[@backingInt(top)] = 1;
    var steps: usize = 0;
    while (stack.items.len > 0) : (steps += 1) {
        assert(steps <= 2 * netlist.instance_of.items.len + 2 * cells);
        const f = &stack.items[stack.items.len - 1];
        const next = nextCallee(netlist, f.cell, &f.next);
        if (next) |callee| {
            if (state[@backingInt(callee)] != 0) continue;
            state[@backingInt(callee)] = 1;
            try stack.append(arena, .{ .cell = callee, .next = 0 });
            continue;
        }
        state[@backingInt(f.cell)] = 2;
        try out.append(arena, f.cell);
        _ = stack.pop();
    }
    assert(out.items[out.items.len - 1] == top);
}

// ---- private ----

fn add(arena: Allocator, out: *Pairs, cell: CellId, subckt: SubcktId) Allocator.Error!void {
    const row: u32 = @intCast(out.layout.items.len);
    try out.layout.append(arena, cell);
    try out.reference.append(arena, subckt);
    out.of_cell[@backingInt(cell)] = row;
    out.of_subckt[@backingInt(subckt)] = row;
}

fn cellNamed(sides: Sides, name: ?StrId) ?CellId {
    const want = name orelse return null;
    for (sides.cells) |cell| if (sides.cell_name[@backingInt(cell)] == want) return cell;
    return null;
}

/// The one placed subcircuit named `name`; null for none or several
/// (a parameterised subcircuit's variants share a name).
fn subcktNamed(sides: Sides, name: ?StrId) ?SubcktId {
    const want = name orelse return null;
    var found: ?SubcktId = null;
    for (sides.subckts) |s| {
        if (sides.netlist.subckt_name.items[@backingInt(s)] != want) continue;
        if (found != null) return null;
        found = s;
    }
    return found;
}

/// The callee of the first instance of `cell` at or after `next.*`,
/// advancing `next.*` past it.
fn nextCallee(netlist: *const Netlist, cell: SubcktId, next: *u32) ?SubcktId {
    const rows = netlist.instance_subckt.items;
    while (next.* < rows.len) {
        const at = next.*;
        next.* += 1;
        if (rows[at] == cell) return netlist.instance_of.items[at];
    }
    return null;
}

// ---- tests ----

test "the tops pair whatever their names, a statement before a name, a shared name pairs nothing" {
    // Oracle: hand-worked from the module doc. Layout cells TOPL, A, B, C;
    // reference subcircuits TOPR, A, Bx, C, C (two variants). The tops
    // pair; `same_cells B Bx` pairs B; A pairs by name; C has two
    // namesakes and pairs nothing.
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: StrTable = .empty;
    var names: [6]StrId = undefined;
    for (&names, [_][]const u8{ "TOPL", "A", "B", "C", "TOPR", "Bx" }) |*id, text| id.* = try strings.intern(arena, text);
    var n: Netlist = .{};
    for ([_]u32{ 4, 1, 5, 3, 3 }) |k| try n.subckt_name.append(arena, names[k]);
    const cells = [_]CellId{ @fromBackingInt(1), @fromBackingInt(2), @fromBackingInt(3), @fromBackingInt(0) };
    const subckts = [_]SubcktId{ @fromBackingInt(1), @fromBackingInt(2), @fromBackingInt(3), @fromBackingInt(4), @fromBackingInt(0) };
    const sides: Sides = .{ .cell_name = names[0..4], .cells = &cells, .layout_top = @fromBackingInt(0), .netlist = &n, .subckts = &subckts, .reference_top = @fromBackingInt(0) };
    var p: Pairs = .{};
    try pairInto(arena, sides, &.{.{ .layout = "B", .reference = "Bx" }}, &strings, &p);
    try std.testing.expectEqual(3, p.count());
    try std.testing.expectEqualSlices(u32, &.{ 0, 2, 1, none }, p.of_cell);
    try std.testing.expectEqualSlices(u32, &.{ 0, 2, 1, none, none }, p.of_subckt);
}
