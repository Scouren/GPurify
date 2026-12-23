//! A label on a label layer that lies on no shape names no net. In: the
//! run's unplaced labels (`Provenance.unplaced`) and the extraction's
//! names. Out: one `lvs.unplaced_label` warning per label, the names no
//! other label places (`Outputs.lost`), and the words a refusal for a net
//! the layout lacks adds when such a label would have named it (catalog
//! LVS-001).
//!
//! Contents:
//! - `pub const rule_id`, `pub const Lost = struct`
//! - `pub fn recordInto(run_arena: Allocator, loaded: *const Loaded, provenance: *const Provenance, ports: *const PortTable, out: *Outputs) Allocator.Error!void`
//! - `pub fn whereOf(arena: Allocator, loaded: *const Loaded, label: PlacedLabel) Allocator.Error![]const u8`
//! - `pub fn clause(arena: Allocator, loaded: *const Loaded, name: []const u8) Allocator.Error![]const u8`
//! - `pub fn clauseOfAny(arena: Allocator, loaded: *const Loaded, ports: *const PortTable, names: []const StrId) Allocator.Error![]const u8`
//! - `pub fn clauseOfAll(arena: Allocator, loaded: *const Loaded, ports: *const PortTable) Allocator.Error![]const u8`
//! - `pub fn lostOf(scratch: Allocator, provenance: *const Provenance, ports: *const PortTable) Allocator.Error![]const PlacedLabel`
//! - `pub fn labelOf(loaded: *const Loaded, name: []const u8) ?PlacedLabel`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const ingest = @import("ingest");
const Provenance = ingest.Provenance;
const PlacedLabel = ingest.provenance.PlacedLabel;
const no_cell = ingest.provenance.no_cell;
const check = @import("check");
const report = check.report;
const PortTable = check.topology.PortTable;
const Loaded = @import("load.zig").Loaded;
const Outputs = @import("run.zig").Outputs;
const placeName = @import("lvs_result/root.zig").placeName;

/// The rule id of an unplaced label's row.
pub const rule_id = "lvs.unplaced_label";

/// A name an unplaced label alone carries: no net of the layout has it.
pub const Lost = struct {
    name: StrId,
    /// Whose name it is and where the label lies, as the comparison's
    /// report prints it after the name: `a port of the reference: its label
    /// at (1, 2) um on met1_label in cell TOP lies on no shape`.
    why: []const u8,
};

/// One warning per label of `provenance.unplaced`, in its order: the
/// label's layer, point, text and cell, measured the nets that carry its
/// name through other labels (`ports`), for a black box's pin the pins of
/// the same box, against the one it is drawn to name. Those whose name no
/// net carries are `out.lost`. One run row, examining every text and
/// black-box pin on a label layer; nothing at all when every label is placed.
pub fn recordInto(run_arena: Allocator, loaded: *const Loaded, provenance: *const Provenance, ports: *const PortTable, out: *Outputs) Allocator.Error!void {
    const labels = provenance.unplaced.items;
    if (labels.len == 0) return;
    const rule = report.ruleId(&loaded.strings, rule_id);
    const before = out.violations.len();
    var lost: std.ArrayList(Lost) = .empty;
    for (labels) |l| {
        const nets = carriersOf(provenance, ports, l);
        if (nets == 0) try lost.append(run_arena, .{ .name = l.name, .why = try std.fmt.allocPrint(run_arena, "{s}its label {s} lies on no shape", .{ try knownAs(run_arena, loaded, provenance, l), try whereOf(run_arena, loaded, l) }) });
        try out.violations.push(run_arena, .{
            .rule = rule,
            .layer = l.layer,
            .severity = .warning,
            .at = .{ .x = l.x, .y = l.y },
            .measured = .count(@intCast(nets)),
            .limit = .count(1),
            .shape_a = report.no_shape,
            .shape_b = report.no_shape,
        });
        try out.violations.setSubject(run_arena, out.violations.len() - 1, .{ .what = .label, .name = l.name, .cell = if (l.cell == no_cell) null else l.cell });
    }
    var examined: u64 = 0;
    const label_layers = loaded.deck.deck.connectivity.label_layer;
    for (provenance.placed.items(.layer)) |layer| examined += @intFromBool(std.mem.findScalar(@TypeOf(layer), label_layers, layer) != null);
    for (provenance.box_pins_placed.items) |pin| examined += @intFromBool(std.mem.findScalar(@TypeOf(pin.layer), label_layers, pin.layer) != null);
    assert(examined >= labels.len);
    try report.recordRun(run_arena, &out.runs, &out.violations, before, rule, .ran, examined);
    out.lost = lost.items;
    if (lost.items.len > 0) try explainRefused(run_arena, loaded, out);
    assert(out.violations.len() - before == labels.len);
}

/// Where `label` is drawn: `at (x, y) um on <layer> in cell <cell>`, the
/// cell left out when none draws it.
pub fn whereOf(arena: Allocator, loaded: *const Loaded, label: PlacedLabel) Allocator.Error![]const u8 {
    const strings = &loaded.strings;
    const place = try placeName(arena, loaded.grid, "", label.x, label.y);
    const layer = strings.resolve(loaded.deck.deck.layers.name(label.layer));
    if (label.cell == no_cell) return std.fmt.allocPrint(arena, "{s} on {s}", .{ place[1..], layer });
    return std.fmt.allocPrint(arena, "{s} on {s} in cell {s}", .{ place[1..], layer, strings.resolve(label.cell) });
}

/// What a refusal saying no net is called `name` adds: `; its label <where>
/// lies on no shape`, or nothing when no unplaced label carries the name.
pub fn clause(arena: Allocator, loaded: *const Loaded, name: []const u8) Allocator.Error![]const u8 {
    const label = labelOf(loaded, name) orelse return "";
    return std.fmt.allocPrint(arena, "; its label {s} lies on no shape", .{try whereOf(arena, loaded, label)});
}

/// The unplaced labels whose name no net, or no pin of their black box,
/// carries, in `scratch`.
pub fn lostOf(scratch: Allocator, provenance: *const Provenance, ports: *const PortTable) Allocator.Error![]const PlacedLabel {
    var out: std.ArrayList(PlacedLabel) = .empty;
    for (provenance.unplaced.items) |l| if (carriersOf(provenance, ports, l) == 0) try out.append(scratch, l);
    return out.items;
}

/// The first unplaced label of the flat layout spelled `name`, or null.
pub fn labelOf(loaded: *const Loaded, name: []const u8) ?PlacedLabel {
    const unplaced = loaded.provenance.unplaced.items;
    if (unplaced.len == 0) return null;
    const id = loaded.strings.get(name) orelse return null;
    return for (unplaced) |l| (if (l.name == id) break l) else null;
}

/// `clause`, led by the name, for the first of `names` that no net carries
/// and an unplaced label does.
pub fn clauseOfAny(arena: Allocator, loaded: *const Loaded, ports: *const PortTable, names: []const StrId) Allocator.Error![]const u8 {
    for (names) |name| {
        if (ports.netsOf(name).len > 0) continue;
        const why = try clause(arena, loaded, loaded.strings.resolve(name));
        if (why.len > 0) return try std.fmt.allocPrint(arena, "; {s}: {s}", .{ loaded.strings.resolve(name), why[2..] });
    }
    return "";
}

/// `clauseOfAny` over every unplaced label: what a refusal about a net with
/// no name adds, since one of them may have been that name.
pub fn clauseOfAll(arena: Allocator, loaded: *const Loaded, ports: *const PortTable) Allocator.Error![]const u8 {
    const names = try arena.alloc(StrId, loaded.provenance.unplaced.items.len);
    for (names, loaded.provenance.unplaced.items) |*n, l| n.* = l.name;
    return clauseOfAny(arena, loaded, ports, names);
}

// ---- private ----

/// One refusal per refused DRC rule of `out` that reads a layer picked by
/// net name and left uncomputed because a label on no shape has such a name
/// (`topology.picks`), or a layer made from one.
fn explainRefused(run_arena: Allocator, loaded: *const Loaded, out: *Outputs) Allocator.Error!void {
    const layers = &loaded.deck.deck.layers;
    const first = layers.netStart();
    if (first == layers.len()) return;
    // Per layer from `first`: the selection it could not be computed for.
    const stuck = try run_arena.alloc(?LayerId, layers.len() - first);
    for (stuck, first..) |*s, i| {
        const layer: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
        s.* = null;
        if (!loaded.store.isUncomputed(layer)) continue;
        const known = for (layers.operands(layer)) |o| {
            if (loaded.store.isUncomputed(o)) break false;
        } else true;
        if (known) {
            if (layers.op(layer).?.selectsByNet()) s.* = layer;
        } else for (layers.operands(layer)) |o| if (@backingInt(o) >= first) {
            s.* = s.* orelse stuck[@backingInt(o) - first];
        };
    }
    const rules = &loaded.deck.drc;
    for (0..rules.len()) |at| {
        const selection = for (check.drc.rule_layers.layersOf(rules.get(@intCast(at))).main) |maybe| {
            const l = maybe orelse continue;
            if (@backingInt(l) >= first) if (stuck[@backingInt(l) - first]) |by| break by;
        } else continue;
        const id = rules.id.items[at];
        const refused = for (out.runs.items) |r| (if (r.rule == id and r.outcome == .refused) break true) else false;
        if (refused) try out.refusals.append(run_arena, .{ .rule = id, .why = try std.fmt.allocPrint(run_arena, "layer {s} picks nets by name, and a label on no shape has such a name ({s})", .{ loaded.strings.resolve(layers.name(selection)), rule_id }) });
    }
}

/// How many nets carry `label`'s name without it. A black box's pin names a
/// pin of that box alone: 0 when some placement of the box has no other.
fn carriersOf(provenance: *const Provenance, ports: *const PortTable, label: PlacedLabel) usize {
    if (!isBoxPin(provenance, label)) return ports.netsOf(label.name).len;
    var least: usize = std.math.maxInt(u32);
    for (provenance.box_cell.items, 0..) |cell, box| {
        if (cell != label.cell) continue;
        var pins: usize = 0;
        for (provenance.box_pins.items) |p| pins += @intFromBool(p.box == box and p.name == label.name);
        least = @min(least, pins);
    }
    return least;
}

fn isBoxPin(provenance: *const Provenance, label: PlacedLabel) bool {
    return std.mem.findScalar(StrId, provenance.box_cell.items, label.cell) != null;
}

/// What `label`'s name is: its box's pin, else what the reference's top
/// cell calls it, with a colon and a space; nothing for a net without a
/// reference that has one top.
fn knownAs(arena: Allocator, loaded: *const Loaded, provenance: *const Provenance, label: PlacedLabel) Allocator.Error![]const u8 {
    if (isBoxPin(provenance, label)) return std.fmt.allocPrint(arena, "a pin of black box {s}: ", .{loaded.strings.resolve(label.cell)});
    const reference = if (loaded.reference) |*r| r else return "";
    const top = try reference.top(arena) orelse return "";
    for (reference.portsOf(top)) |n| if (reference.net_name.items[@backingInt(n)] == label.name) return "a port of the reference: ";
    for (reference.net_name.items, reference.net_subckt.items) |n, cell| if (cell == top and n == label.name) return "a net of the reference: ";
    return "no net of the reference: ";
}
