//! `gpurify characterise`'s engine: a compiled deck → its pattern
//! capacitance tables as deck text (P02). In: the deck's stack and
//! conductors, its DRC width and spacing rules. Out: the `pex_patterns` and
//! `pex_pattern` lines a deck `include`s, behind a comment saying where
//! they came from; the same deck gives the same bytes, on 1 thread or N.
//!
//! The layers are the deck's `connect conductors` above the substrate
//! (positive thickness and height in the stack); a junction or global
//! layer stays closed form. Each layer's line width is the narrowest its
//! `width` rules allow (else half its thickness, a stand-in a layout's
//! narrower lines are flagged against), its first spacing what its `space`
//! rules require between two such lines (else the width). A conductor
//! with no rules of its own reads them along its derivation (`minWidthOf`,
//! `spacedLayer`): sky130's `li_c = li not li_rs` takes `li`'s spacing and
//! the larger minimum width of `li_not_vpp` and `li_vpp`, `li`'s two cell
//! selections, so the line is legal in every cell.
//!
//! Contents:
//! - `pub const Choice = struct { layer, width_nm, spacing_nm }`
//! - `pub fn choicesInto(gpa: Allocator, cd: *const CompiledDeck, out: *std.ArrayList(Choice)) Allocator.Error!void`
//! - `pub fn writeTables(gpa: Allocator, device: Device, cd: *const CompiledDeck, strings: *const StrTable, choices: []const Choice, options: Options, w: *std.Io.Writer, diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Device = geom.Device;
const LayerId = geom.LayerId;
const StrTable = geom.StrTable;
const check = @import("check");
const CompiledDeck = check.deck.CompiledDeck;
const query = check.deck.query;
const extract = @import("extract");
const pattern = extract.pattern;

/// One layer to characterise, its line width and first spacing in nm.
pub const Choice = struct { layer: LayerId, width_nm: f64, spacing_nm: f64 };

/// How many spacings per layer, the mesh level, and whether to measure
/// the error bound (pattern/characterise.zig).
pub const Options = struct { spacings: u8 = 5, level: u4 = 0, check: bool = true };

/// The field solve's errors and write failures.
pub const Error = extract.capacitance.Error || std.Io.Writer.Error;

/// The solve's refusal, naming the layer.
pub const Diagnostic = extract.capacitance.Diagnostic;

/// Every conductor of `cd` above the substrate, deck order, with its
/// width and first spacing, into `out` (cleared).
pub fn choicesInto(gpa: Allocator, cd: *const CompiledDeck, out: *std.ArrayList(Choice)) Allocator.Error!void {
    out.clearRetainingCapacity();
    const deck = &cd.deck;
    const stack = deck.stack;
    const per_dbu = 1000.0 / @as(f64, @floatFromInt(cd.grid.dbu_per_um));
    for (deck.connectivity.conductors) |layer| {
        if (extract.isGlobal(deck.connectivity.global, layer)) continue;
        const l = @backingInt(layer);
        const thickness = value(stack.thickness_nm, l);
        if (!(thickness > 0.0 and value(stack.height_nm, l) > 0.0)) continue;
        const seen = for (out.items) |c| (if (c.layer == layer) break true) else false;
        if (seen) continue;
        const width_dbu = minWidthOf(cd, layer);
        const w = width_dbu orelse @max(@as(geom.Dbu, @intFromFloat(@round(0.5 * thickness / per_dbu))), 1);
        const width = @as(f64, @floatFromInt(w)) * per_dbu;
        const space = query.requiredSpacing(cd, spacedLayer(cd, layer, w), .{ .width_a = w, .width_b = w, .run_length = 100 * w });
        const spacing = if (space) |d| @as(f64, @floatFromInt(d)) * per_dbu else width;
        try out.append(gpa, .{ .layer = layer, .width_nm = width, .spacing_nm = @max(spacing, per_dbu) });
    }
}

/// Characterises `choices` on `cd`'s stack and writes the tables to `w`:
/// a comment naming the generator and the layers' widths, then the deck
/// lines (`pattern.table.write`). Errors: the field solve's, `diag` naming
/// the layer; `w`'s.
pub fn writeTables(gpa: Allocator, device: Device, cd: *const CompiledDeck, strings: *const StrTable, choices: []const Choice, options: Options, w: *std.Io.Writer, diag: *Diagnostic) Error!void {
    const deck = &cd.deck;
    const stack = stackOf(&deck.stack);
    const layers = try gpa.alloc(LayerId, choices.len);
    defer gpa.free(layers);
    const widths = try gpa.alloc(f64, choices.len);
    defer gpa.free(widths);
    const spacings = try gpa.alloc(f64, choices.len);
    defer gpa.free(spacings);
    for (choices, layers, widths, spacings) |c, *l, *wd, *s| {
        l.* = c.layer;
        wd.* = c.width_nm;
        s.* = c.spacing_nm;
    }
    var tables: pattern.characterise.Tables = .{};
    defer tables.deinit(gpa);
    try pattern.characterise.characteriseInto(gpa, device, stack, cd.grid, layers, .{ .width_nm = widths, .spacing_nm = spacings, .spacings = options.spacings, .level = options.level, .check = options.check }, &tables, diag);
    const t = tables.table();
    const names = try gpa.alloc([]const u8, t.layer.len);
    defer gpa.free(names);
    for (t.layer, names) |layer, *n| n.* = strings.resolve(deck.layers.name(layer));
    try w.writeAll("# Pattern capacitance tables, written by `gpurify characterise` from this\n# deck's process stack by boundary-element field solves: regenerate, never\n# edit. The stack hash below must match the deck's, or PEX refuses them.\n");
    var mesh: [96]u8 = undefined;
    try pattern.table.write(w, t, names, .{ .stack = pattern.table.stackHash(stack), .solver = "bem", .mesh = tables.mesh(&mesh), .error_bound = tables.error_bound });
}

// ---- private ----

/// The narrowest line legal in every cell on `layer`: its own `width`
/// rule, else the largest of those on its cell selections (`in_cells` and
/// `not_in_cells` of it, as sky130's `li_not_vpp` at 170 nm and `li_vpp`
/// at 140 nm are of `li`; a device region such as `li_res = li and li_rs`
/// is no routing and does not count), else the same of the layer it is
/// first derived from (`li_c` of `li`); null when no rule states one.
fn minWidthOf(cd: *const CompiledDeck, layer: LayerId) ?geom.Dbu {
    const table = &cd.deck.layers;
    var at = layer;
    // Each operand is a lower id, so the walk ends within the table.
    for (0..table.len()) |_| {
        if (query.minWidth(cd, at)) |w| return w;
        var best: ?geom.Dbu = null;
        for (@backingInt(at) + 1..table.len()) |d| {
            const child: LayerId = @fromBackingInt(@intCast(d));
            const from = table.operands(child);
            if (from.len == 0 or from[0] != at or table.op(child).? != .in_cells) continue;
            if (query.minWidth(cd, child)) |w| best = if (best) |b| @max(b, w) else w;
        }
        if (best != null) return best;
        const from = table.operands(at);
        if (from.len == 0) return null;
        assert(@backingInt(from[0]) < @backingInt(at));
        at = from[0];
    }
    unreachable;
}

/// `layer`, or the first layer of its derivation chain whose spacing rules
/// hold two lines `w` wide; `layer` when none does.
fn spacedLayer(cd: *const CompiledDeck, layer: LayerId, w: geom.Dbu) LayerId {
    const table = &cd.deck.layers;
    var at = layer;
    for (0..table.len()) |_| {
        if (query.requiredSpacing(cd, at, .{ .width_a = w, .width_b = w, .run_length = 100 * w }) != null) return at;
        const from = table.operands(at);
        if (from.len == 0) return layer;
        assert(@backingInt(from[0]) < @backingInt(at));
        at = from[0];
    }
    unreachable;
}

/// `column`'s value for layer row `l`, 0 (not stated) past its end.
fn value(column: []const f64, l: usize) f64 {
    return if (l < column.len) column[l] else 0.0;
}

fn stackOf(s: *const @import("ingest").deck.ProcessStack) extract.Stack {
    return .{ .thickness_nm = s.thickness_nm, .height_nm = s.height_nm, .sheet_res_ohm_sq = s.sheet_res_ohm_sq, .area_cap_af_um2 = s.area_cap_af_um2, .fringe_cap_af_um = s.fringe_cap_af_um, .dielectric_k = s.dielectric_k, .side_k = s.side_k };
}
