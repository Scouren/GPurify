//! The temporary labels of a locator run (gap report L03): a text file of
//! `NAME LAYER X Y` lines → each label bound to the shape it sits on, as
//! the layout's own labels bind. They seed short isolation for this run
//! only: no port, net name, open or comparison sees them, so moving one
//! and re-running asks where the short is without editing the layout.
//!
//! The format: one label a line, four fields split by spaces or tabs: the
//! net name, a conductor layer of the deck by name, and the point in
//! micrometres, rounded to the nearest grid unit. `#` starts a comment to
//! the end of its line; blank lines are skipped. A line of any other
//! shape, an unknown or non-conductor layer, or a coordinate that is no
//! finite number within the layout's range is `BadShortLabel` (`line` its
//! number); a point on no shape of its layer is `Unplaced`, never dropped as
//! a layout's text is (unplaced.zig): the user typed that point.
//!
//! Contents:
//! - `pub const Error = error{ BadShortLabel, Unplaced } || Allocator.Error`
//! - `pub fn bindInto(arena: Allocator, text: []const u8, grid: Grid, layers: *const LayerTable, connectivity: *const Connectivity, store: *const GeometryStore, strings: *StrTable, line: *u32) Error![]const Label`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const StrTable = geom.StrTable;
const GeometryStore = geom.GeometryStore;
const ingest = @import("ingest");
const LayerTable = ingest.deck.LayerTable;
const Connectivity = ingest.deck.Connectivity;
const Provenance = ingest.Provenance;
const Label = ingest.provenance.Label;

/// A malformed line, or a point on no shape (`Unplaced`).
pub const Error = error{ BadShortLabel, Unplaced } || Allocator.Error;

/// Parses `text` (module doc) and binds each label, names interned into
/// `strings`, returning the labels ascending by shape, in `arena`. On
/// `BadShortLabel` `line` is the line at fault (from 1), on `Unplaced` the
/// label's.
pub fn bindInto(arena: Allocator, text: []const u8, grid: Grid, layers: *const LayerTable, connectivity: *const Connectivity, store: *const GeometryStore, strings: *StrTable, line: *u32) Error![]const Label {
    assert(grid.dbu_per_um > 0);
    var p: Provenance = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    line.* = 0;
    // Each label's line.
    var drawn: std.ArrayList(u32) = .empty;
    while (lines.next()) |raw| {
        line.* += 1;
        const body = raw[0 .. std.mem.indexOfScalar(u8, raw, '#') orelse raw.len];
        var fields = std.mem.tokenizeAny(u8, body, " \t\r");
        var field: [4][]const u8 = undefined;
        var n: usize = 0;
        while (fields.next()) |f| : (n += 1) {
            if (n == field.len) return error.BadShortLabel;
            field[n] = f;
        }
        if (n == 0) continue;
        if (n != field.len) return error.BadShortLabel;
        const layer = layers.id(strings, field[1]) orelse return error.BadShortLabel;
        if (std.mem.indexOfScalar(LayerId, connectivity.conductors, layer) == null) return error.BadShortLabel;
        try drawn.append(arena, line.*);
        try p.placeLabel(arena, .{
            .x = try coordinate(grid, field[2]),
            .y = try coordinate(grid, field[3]),
            .layer = layer,
            .name = try strings.intern(arena, field[0]),
        });
    }
    // Each conductor is its own label layer: a label binds to a shape of
    // the layer it names, holes and boundaries as the layout's labels.
    const own: Connectivity = .{ .conductors = connectivity.conductors, .label_layer = connectivity.conductors, .label_names = connectivity.conductors };
    try ingest.resolveLabels(arena, &p, store, &own);
    if (p.unplaced.items.len > 0) {
        const first = p.unplaced.items[0];
        for (0..p.placed.len) |i| if (std.meta.eql(p.placed.get(i), first)) {
            line.* = drawn.items[i];
            break;
        };
        return error.Unplaced;
    }
    assert(p.labels().len == p.placed.len);
    return p.labels();
}

// ---- private ----

/// Micrometres to the nearest grid unit; `BadShortLabel` when the text is
/// no finite number or lands outside the layout's range.
fn coordinate(grid: Grid, text: []const u8) error{BadShortLabel}!Dbu {
    const um = std.fmt.parseFloat(f64, text) catch return error.BadShortLabel;
    const units = @round(um * @as(f64, @floatFromInt(grid.dbu_per_um)));
    if (!(@abs(units) <= @as(f64, @floatFromInt(geom.max_abs_dbu)))) return error.BadShortLabel;
    return @intFromFloat(units);
}
