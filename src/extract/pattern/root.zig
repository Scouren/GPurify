//! Pattern capacitance: every net's capacitance from tables a field solver
//! measured on canonical patterns (`characterise`), looked up per piece of
//! layout with its neighbourhood (`pieces`, `price`). New for P01 and P02.
//! Only re-exports and the spine.
//!
//! Contents:
//! - `table`: `Table`, `lateral`, `validate`, `write`, `stackHash` (table.zig)
//! - `pieces`: `Pieces`, `Rects`, `Flag`, `Reason`, `collectInto` (pieces.zig)
//! - `price`: `priceInto` (price.zig)
//! - `characterise`: `Options`, `Tables`, `characteriseInto` (characterise.zig)
//! - `pub fn covers(t: ?Table, layer: LayerId) bool`
//! - `pub fn capacitanceInto(gpa: Allocator, rects: Rects, t: Table, stack: Stack, grid: Grid, pieces: *Pieces, out: *ParasiticNetwork) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const Stack = @import("../stack.zig").Stack;
const ParasiticNetwork = @import("../network.zig").ParasiticNetwork;
pub const table = @import("table.zig");
pub const pieces = @import("pieces.zig");
pub const price = @import("price.zig");
pub const characterise = @import("characterise.zig");

pub const Table = table.Table;
pub const Pieces = pieces.Pieces;
pub const Rects = pieces.Rects;

/// Whether tables `t` have a row for `layer`: its capacitance is theirs,
/// not the closed forms'.
pub fn covers(t: ?Table, layer: LayerId) bool {
    const tables = t orelse return false;
    return table.rowOf(tables, layer) != table.none;
}

/// Every rectangle on a table layer cut into pieces (`pieces`, the
/// caller's, so it reads the `Flag`s after) and priced into `out`: one
/// ground capacitance per node, one coupling per pair of nodes.
pub fn capacitanceInto(gpa: Allocator, rects: Rects, t: Table, stack: Stack, grid: Grid, p: *Pieces, out: *ParasiticNetwork) Allocator.Error!void {
    try pieces.collectInto(gpa, rects, t, stack, grid, p);
    try price.priceInto(gpa, p, t, out);
}

// ---- tests ----

test {
    _ = table;
    _ = pieces;
    _ = price;
    _ = characterise;
}
