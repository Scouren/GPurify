//! The PEX defaults a LEF states (catalog PEX-014): a routing layer's
//! `RESISTANCE RPERSQ`, `CAPACITANCE CPERSQDIST` and `EDGECAPACITANCE`
//! become the deck stack's sheet resistance, area and fringe capacitance
//! for a layer of the same name that the deck gives no `pex` row. The
//! row is first order, as OpenRCX's LEF RC model is: no thickness, height
//! or dielectric, so no lateral coupling. A layer the deck describes keeps
//! the deck's row. In: the LEF and the compiled deck. Out: the deck's
//! nominal stack, edited in place. New.
//!
//! Contents:
//! - `pub fn defaultsInto(arena: Allocator, lef: *const Lef, deck: *Deck, strings: *const StrTable) Allocator.Error!u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const Deck = ingest.deck.Deck;
const ProcessStack = ingest.deck.ProcessStack;
const Lef = ingest.lefdef.Lef;

/// Fills each deck layer with no `pex` row from the LEF routing layer of
/// its name, where that layer states any of the three values (pF → aF:
/// ×1e6); returns how many rows it filled. A deck with no `pex` row at
/// all gets a stack of zero rows first.
pub fn defaultsInto(arena: Allocator, lef: *const Lef, deck: *Deck, strings: *const StrTable) Allocator.Error!u32 {
    const count = deck.layers.len();
    const stack = &deck.stack;
    var filled: u32 = 0;
    for (lef.layers.items) |l| {
        if (l.kind != .routing) continue;
        if (l.rpersq_ohm == null and l.cpersqdist_pf_um2 == null and l.edge_cap_pf_um == null) continue;
        const id = deck.layers.id(strings, l.name) orelse continue;
        if (stack.sheet_res_ohm_sq.len == 0) stack.* = try zeroStack(arena, count);
        assert(stack.sheet_res_ohm_sq.len == count);
        const row = @backingInt(id);
        if (stated(stack, row)) continue;
        stack.sheet_res_ohm_sq[row] = l.rpersq_ohm orelse 0;
        stack.area_cap_af_um2[row] = (l.cpersqdist_pf_um2 orelse 0) * 1e6;
        stack.fringe_cap_af_um[row] = (l.edge_cap_pf_um orelse 0) * 1e6;
        filled += 1;
    }
    assert(filled <= lef.layers.items.len);
    return filled;
}

// ---- private ----

/// Whether the deck's `pex` row for `row` states anything.
fn stated(stack: *const ProcessStack, row: usize) bool {
    inline for (@typeInfo(ProcessStack).@"struct".field_names) |f| {
        if (@field(stack, f)[row] != 0) return true;
    }
    return false;
}

fn zeroStack(arena: Allocator, count: usize) Allocator.Error!ProcessStack {
    var stack: ProcessStack = undefined;
    inline for (@typeInfo(ProcessStack).@"struct".field_names) |f| {
        @field(stack, f) = try arena.alloc(f64, count);
        @memset(@field(stack, f), 0);
    }
    return stack;
}
