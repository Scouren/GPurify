//! Which layer a rule stated on a derived region answers for. A foundry
//! gives a marked area numbers of its own (sky130's SRAM core, areaid.ce),
//! and the layer's general rule then stands on a region: the layer less
//! the marker. A cut's rule may stand on its squares, its bars having
//! rules of their own (IHP's Cont and ContBar): a via is drawn as a square,
//! so the squares answer for the cut and the bars never do. In: a `CompiledDeck`, a kind's layer column. Out: the rows
//! of that column which speak for a layer. Read from the shape of the
//! derivation, never from a layer's name or its rule's id.
//!
//! Contents:
//! - `pub fn wholeOf(cd: *const CompiledDeck, on: LayerId) ?LayerId`
//! - `pub const Rows = struct`, `Rows.of(cd: *const CompiledDeck, column: []const LayerId, beside: ?Beside, layer: LayerId) Rows`,
//!   `Rows.speaks(r: *const Rows, row: usize) bool`, `pub const Beside = struct { column, layer }`

const std = @import("std");
const assert = std.debug.assert;
const LayerId = @import("geom").LayerId;
const CompiledDeck = @import("compile.zig").CompiledDeck;

/// The second layer column of a two-layer kind, and the layer its rows must
/// name there.
pub const Beside = struct { column: []const LayerId, layer: LayerId };

/// The rows of one layer column that speak for `layer`: the rows on it;
/// where none is, those on a region that is `layer` less a marker, which
/// hold its shapes everywhere but there, and with them those on `layer`
/// inside such a marker, so that the strictest is legal in both. A rule
/// inside a marker alone holds a part of the layer and never answers.
pub const Rows = struct {
    cd: *const CompiledDeck,
    column: []const LayerId,
    beside: ?Beside,
    layer: LayerId,
    own: bool,

    /// Asserts parallel columns.
    pub fn of(cd: *const CompiledDeck, column: []const LayerId, beside: ?Beside, layer: LayerId) Rows {
        if (beside) |b| assert(b.column.len == column.len);
        var r: Rows = .{ .cd = cd, .column = column, .beside = beside, .layer = layer, .own = false };
        r.own = for (column, 0..) |on, row| (if (on == layer and r.reads(row)) break true) else false;
        return r;
    }

    /// Whether row `row` of the column speaks for the layer.
    pub fn speaks(r: *const Rows, row: usize) bool {
        assert(row < r.column.len);
        if (!r.reads(row)) return false;
        const on = r.column[row];
        if (r.own or on == r.layer) return on == r.layer;
        if (lessMarkers(r.cd, on, r.layer) != null) return true;
        const marker = markedPart(r.cd, on, r.layer) orelse return false;
        return for (r.column, 0..) |other, at| {
            const away = lessMarkers(r.cd, other, r.layer) orelse continue;
            if (r.reads(at) and std.mem.findScalar(LayerId, away, marker) != null) break true;
        } else false;
    }

    fn reads(r: *const Rows, row: usize) bool {
        const b = r.beside orelse return true;
        return b.column[row] == b.layer;
    }
};

/// The layer `on` is a region of, everywhere but in a marker, or the
/// squares of when it is a cut; null for any other layer.
pub fn wholeOf(cd: *const CompiledDeck, on: LayerId) ?LayerId {
    var at = on;
    for (0..3) |_| { // `layer.squares().outside(M).squares()` is the deepest form
        const from = cd.deck.layers.operands(at);
        if (from.len == 0) return null;
        at = from[0];
        if (lessMarkers(cd, on, at) != null) return at;
    }
    return null;
}

// ---- private ----

/// The markers `on` is `layer` less of: `layer not M`, `layer.outside(M)`,
/// `layer.not_interacting(M)`, or the shapes of `layer` reaching out of `M`,
/// `layer.interacting(layer not M)`. Null when `on` is anything else, or
/// one of them is material (`diff not poly` is a source or drain, no
/// diffusion away from a marker). A cut's squares stand for the cut, and
/// alone are it less no marker.
fn lessMarkers(cd: *const CompiledDeck, on: LayerId, layer: LayerId) ?[]const LayerId {
    const table = &cd.deck.layers;
    if (on == layer) return null;
    const less = squaresOf(cd, on, layer);
    if (less == layer) return &.{};
    if (!table.isDerived(less)) return null;
    const op = table.op(less).?;
    const from = table.operands(less);
    if (from.len < 2 or squaresOf(cd, from[0], layer) != layer) return null;
    const away: []const LayerId = switch (op) {
        .not, .outside => from[1..],
        .interacting => |keep| if (!keep) from[1..] else blk: {
            const rest = table.operands(from[1]);
            if (!table.isDerived(from[1]) or table.op(from[1]).? != .not or squaresOf(cd, rest[0], layer) != layer) return null;
            break :blk rest[1..];
        },
        else => return null, // else: every other op grows, picks by shape or keeps the marked part
    };
    for (away) |m| if (!isMarker(cd, m)) return null;
    return away;
}

/// What `on` picks the squares of when `layer` is a cut; `on` itself
/// otherwise. `rectangles` keeps a cut's bars and is not taken.
fn squaresOf(cd: *const CompiledDeck, on: LayerId, layer: LayerId) LayerId {
    const table = &cd.deck.layers;
    const c = &cd.deck.connectivity;
    if (std.mem.findScalar(LayerId, c.via_cut, layer) == null and std.mem.findScalar(LayerId, c.soft_cut, layer) == null) return on;
    if (!table.isDerived(on)) return on;
    return switch (table.op(on).?) {
        .rectangles => |pick| if (pick.square and pick.keep) table.operands(on)[0] else on,
        else => on, // else: no other op picks the squares
    };
}

/// The marker `on` is `layer` inside of: `layer and M`, `layer.inside(M)`,
/// `layer.overlapping(M)` or `layer.interacting(M)`.
fn markedPart(cd: *const CompiledDeck, on: LayerId, layer: LayerId) ?LayerId {
    const table = &cd.deck.layers;
    if (!table.isDerived(on)) return null;
    const op = table.op(on).?;
    const from = table.operands(on);
    if (from.len != 2) return null;
    const by = switch (op) {
        .@"and" => if (from[1] == layer) from[0] else from[1],
        .inside, .overlapping => from[1],
        .interacting => |keep| if (keep) from[1] else return null,
        else => return null, // else: no other op keeps the part a marker covers
    };
    if ((from[0] != layer and (op != .@"and" or from[1] != layer)) or !isMarker(cd, by)) return null;
    return by;
}

/// Whether `layer` is drawn and no conductor or cut is cut out of it.
fn isMarker(cd: *const CompiledDeck, layer: LayerId) bool {
    if (cd.deck.layers.isDerived(layer)) return false;
    const c = &cd.deck.connectivity;
    for ([_][]const LayerId{ c.conductors, c.via_cut, c.soft_cut }) |material| {
        for (material) |m| if (cutFrom(cd, m, layer)) return false;
    }
    return true;
}

/// Whether `made` is `layer` or derived from it by first operands, any
/// operand of an `or`.
fn cutFrom(cd: *const CompiledDeck, made: LayerId, layer: LayerId) bool {
    const table = &cd.deck.layers;
    var at = made;
    for (0..table.len()) |_| {
        if (at == layer) return true;
        const from = table.operands(at);
        if (from.len == 0) return false;
        if (table.op(at).? == .@"or") for (from[1..]) |o| if (cutFrom(cd, o, layer)) return true;
        assert(@backingInt(from[0]) < @backingInt(at));
        at = from[0];
    }
    unreachable;
}
