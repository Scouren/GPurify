//! The rewrites that make two projected graphs comparable before and after
//! reduction, none a deck control: the reference bulk a three-terminal
//! layout cannot extract, the layout measures no reference card of the
//! model declares, the reference nets a layout label protects, the
//! stress-distance pair's and a plate's sides' order, the count every card
//! has and the folds a resistor's card may leave out. In: graphs.
//! Out: the same graphs rewritten in place. Ported from
//! crates/check/src/lvs/graph.rs (`drop_unextracted_bulk`,
//! `keep_declared_params`), compare.rs (`protect_labelled`, `state_count`)
//! and lde.rs (`sort_stress_pair`).
//!
//! Contents:
//! - `pub const Bodiless = struct { model: StrId, devices: u64 }`
//! - `pub fn dropUnextractedBulk(gpa: Allocator, layout: *const Graph, g: *Graph, dropped: *std.ArrayList(Bodiless)) Allocator.Error!void`
//! - `pub fn addBodiless(gpa: Allocator, rows: *std.ArrayList(Bodiless), row: Bodiless) Allocator.Error!void`
//! - `pub fn keepDeclaredParams(gpa: Allocator, reference: *const Graph, layout: *Graph, bends: ?StrId, models_aside: bool) Allocator.Error!void`
//! - `pub fn protectLabelled(gpa: Allocator, layout: *const Graph, reference: *Graph) Allocator.Error!void`
//! - `pub fn sortPlateSides(g: *Graph, sides: [2]?StrId) void`
//! - `pub fn sortStressPair(g: *Graph, stress: [2]?StrId) void`
//! - `pub fn stateCount(gpa: Allocator, g: *Graph, multiplier: StrId) Allocator.Error!void`
//! - `pub fn stateFolds(gpa: Allocator, layout: *const Graph, reference: *Graph, bends: StrId, models_aside: bool) Allocator.Error!void`
//! - private `Models`, `ModelKey` (which models a layout extracts a bulk for), `KeepCtx`, `CountCtx`, `FoldsCtx`: its `rewrite` is `pub` only because `graph.rewriteParams` looks it up at comptime

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const StrId = geom.StrId;
const graph = @import("graph.zig");
const Graph = graph.Graph;
const Param = graph.Param;
const DeviceKind = @import("ingest").deck.DeviceKind;
const assert = std.debug.assert;

/// A reference model whose devices' bulk pins the comparison left out, as the
/// deck extracts none for it, and how many devices those are.
pub const Bodiless = struct { model: StrId, devices: u64 };

const Declared = struct {
    kind: u64,
    model: u32,
    name: u32,

    fn less(_: void, a: Declared, b: Declared) bool {
        if (a.kind != b.kind) return a.kind < b.kind;
        if (a.model != b.model) return a.model < b.model;
        return a.name < b.name;
    }

    fn order(want: Declared, item: Declared) std.math.Order {
        if (less({}, want, item)) return .lt;
        if (less({}, item, want)) return .gt;
        return .eq;
    }
};

const KeepCtx = struct {
    declared: []const Declared,
    bends: ?StrId,
    models_aside: bool,

    pub fn rewrite(c: KeepCtx, gpa: Allocator, g: *const Graph, device: u32, out: *std.ArrayList(Param)) Allocator.Error!void {
        for (g.paramsOf(device)) |p| {
            if (p.name == c.bends or std.sort.binarySearch(Declared, c.declared, declaredOf(g, device, p.name, c.models_aside), Declared.order) != null) try out.append(gpa, p);
        }
    }
};

const CountCtx = struct {
    multiplier: StrId,

    pub fn rewrite(c: CountCtx, gpa: Allocator, g: *const Graph, device: u32, out: *std.ArrayList(Param)) Allocator.Error!void {
        const params = g.paramsOf(device);
        try out.appendSlice(gpa, params);
        if (indexOf(params, c.multiplier) == null) try out.append(gpa, .{ .name = c.multiplier, .value = 1.0 });
    }
};

const FoldsCtx = struct {
    measured: []const Declared,
    bends: StrId,
    models_aside: bool,

    pub fn rewrite(c: FoldsCtx, gpa: Allocator, g: *const Graph, device: u32, out: *std.ArrayList(Param)) Allocator.Error!void {
        const params = g.paramsOf(device);
        try out.appendSlice(gpa, params);
        if (indexOf(params, c.bends) != null) return;
        if (std.sort.binarySearch(Declared, c.measured, declaredOf(g, device, c.bends, c.models_aside), Declared.order) != null) try out.append(gpa, .{ .name = c.bends, .value = 0 });
    }
};

/// Which kinds and models of a layout carry a bulk: `seen` every
/// `(kind, model)` of its devices, `bulked` those of a device with a bulk,
/// each sorted; `kinds` the kinds of a device with a bulk.
const Models = struct {
    seen: std.ArrayList(ModelKey) = .empty,
    bulked: std.ArrayList(ModelKey) = .empty,
    kinds: std.EnumSet(DeviceKind) = .empty,

    fn deinit(m: *Models, gpa: Allocator) void {
        m.seen.deinit(gpa);
        m.bulked.deinit(gpa);
    }

    fn fill(m: *Models, gpa: Allocator, layout: *const Graph) Allocator.Error!void {
        for (0..layout.deviceCount()) |d| {
            const key: ModelKey = .{ .kind = graph.kindCode(layout.device_kind.items[d]), .model = @backingInt(layout.device_model.items[d]) };
            try m.seen.append(gpa, key);
            if (!hasBulk(layout, @intCast(d))) continue;
            try m.bulked.append(gpa, key);
            m.kinds.insert(layout.device_kind.items[d]);
        }
        std.mem.sortUnstable(ModelKey, m.seen.items, {}, ModelKey.less);
        std.mem.sortUnstable(ModelKey, m.bulked.items, {}, ModelKey.less);
        assert(m.bulked.items.len <= m.seen.items.len);
    }

    fn holds(m: *const Models, kind: DeviceKind, model: StrId) bool {
        const key: ModelKey = .{ .kind = graph.kindCode(kind), .model = @backingInt(model) };
        return std.sort.binarySearch(ModelKey, m.seen.items, key, ModelKey.order) != null;
    }

    /// Whether the layout extracts a bulk for `kind` and `model`.
    fn extracts(m: *const Models, kind: DeviceKind, model: StrId) bool {
        const key: ModelKey = .{ .kind = graph.kindCode(kind), .model = @backingInt(model) };
        if (!m.holds(kind, model)) return m.kinds.contains(kind);
        return std.sort.binarySearch(ModelKey, m.bulked.items, key, ModelKey.order) != null;
    }
};

/// A device kind's code and a model, ordered.
const ModelKey = struct {
    kind: u64,
    model: u32,

    fn less(_: void, a: ModelKey, b: ModelKey) bool {
        return a.kind < b.kind or (a.kind == b.kind and a.model < b.model);
    }

    fn order(want: ModelKey, item: ModelKey) std.math.Order {
        if (less({}, want, item)) return .lt;
        if (less({}, item, want)) return .gt;
        return .eq;
    }
};

/// Drops every `bulk` terminal of `g`'s devices whose model the layout
/// extracts no bulk for: no layout device of that kind and model carries
/// one (the deck's recogniser for it lists none: a three-terminal
/// transistor, a PDK passive's body), though another model of the kind may
/// (an `nmos` beside an `nmosb`). A model the layout holds no device of
/// goes by its kind: dropped when no layout device of the kind carries a
/// bulk. Side-wide per model, so a missing bulk strap still mismatches.
/// Only terminals go, never nets. `dropped` is refilled with each model the
/// layout holds that lost its bulks so, by id: what no verdict covers.
pub fn dropUnextractedBulk(gpa: Allocator, layout: *const Graph, g: *Graph, dropped: *std.ArrayList(Bodiless)) Allocator.Error!void {
    dropped.clearRetainingCapacity();
    var models: Models = .{};
    defer models.deinit(gpa);
    try models.fill(gpa, layout);
    const drops = try gpa.alloc(bool, g.deviceCount());
    defer gpa.free(drops);
    var any = false;
    for (drops, 0..) |*drop, d| {
        drop.* = !models.extracts(g.device_kind.items[d], g.device_model.items[d]);
        if (!drop.* or !hasBulk(g, @intCast(d))) continue;
        any = true;
        // Of a model the layout has none of, nothing is compared at all.
        if (models.holds(g.device_kind.items[d], g.device_model.items[d])) try addBodiless(gpa, dropped, .{ .model = g.device_model.items[d], .devices = 1 });
    }
    if (!any) return;
    var kept: usize = 0;
    var from: u32 = 0;
    // In place: kept terminals only move left.
    for (drops, 0..) |drop, device| {
        const to = g.device_terminal_start.items[device + 1];
        for (from..to) |slot| {
            if (drop and g.terminal_role.items[slot] == .bulk) continue;
            g.terminal_net.items[kept] = g.terminal_net.items[slot];
            g.terminal_role.items[kept] = g.terminal_role.items[slot];
            kept += 1;
        }
        from = to;
        g.device_terminal_start.items[device + 1] = @intCast(kept);
    }
    assert(kept < g.terminal_net.items.len);
    g.terminal_net.shrinkRetainingCapacity(kept);
    g.terminal_role.shrinkRetainingCapacity(kept);
    try graph.transposeInto(gpa, g, g.netCount());
}

/// Keeps each layout parameter only where the reference declares that name
/// on some device of the same kind and model: a reference sizing one model
/// says nothing about another (testing-plan F22), so such a measure must
/// not block a merge. Which parameters a pair compares is decided per
/// device after reduction (F68). With `models_aside` (`lvs subtypes
/// loose`) a kind's models declare for each other. `bends` stays whoever
/// declares it (`stateFolds`).
pub fn keepDeclaredParams(gpa: Allocator, reference: *const Graph, layout: *Graph, bends: ?StrId, models_aside: bool) Allocator.Error!void {
    var declared: std.ArrayList(Declared) = .empty;
    defer declared.deinit(gpa);
    for (0..reference.deviceCount()) |d| {
        for (reference.paramsOf(@intCast(d))) |p| try declared.append(gpa, declaredOf(reference, @intCast(d), p.name, models_aside));
    }
    std.mem.sortUnstable(Declared, declared.items, {}, Declared.less);
    try graph.rewriteParams(gpa, layout, KeepCtx{ .declared = declared.items, .bends = bends, .models_aside = models_aside });
}

/// Makes every reference net a layout label names a port of `reference`: a
/// label makes a layout port, and a series merge never crosses a port, so
/// the reference's net of that name must stop the merge too (testing-plan
/// F12).
pub fn protectLabelled(gpa: Allocator, layout: *const Graph, reference: *Graph) Allocator.Error!void {
    var labels: std.ArrayList(StrId) = .empty;
    defer labels.deinit(gpa);
    for (layout.port_net.items) |n| if (layout.net_name.items[n]) |name| try labels.append(gpa, name);
    std.mem.sortUnstable(StrId, labels.items, {}, lessStr);
    const is_port = try gpa.alloc(bool, reference.netCount());
    defer gpa.free(is_port);
    @memset(is_port, false);
    for (reference.port_net.items) |n| is_port[n] = true;
    for (is_port, 0..) |port, n| {
        const name = reference.net_name.items[n] orelse continue;
        if (!port and containsStr(labels.items, name)) try reference.port_net.append(gpa, @intCast(n));
    }
}

/// Sorts each capacitor's `sides`, `w` and `l`, the shorter first, as
/// `measure plate` measures them: a plate has no direction, so a card may
/// write its long side as either. One alone is kept.
pub fn sortPlateSides(g: *Graph, sides: [2]?StrId) void {
    const w = sides[0] orelse return;
    const l = sides[1] orelse return;
    for (g.device_kind.items, 0..) |kind, d| if (kind == .capacitor) sortPair(g, d, w, l);
}

/// Sorts each device's `sa` and `sb`, smaller first, as the layout's are
/// measured: the stress model reads them only as a pair. A device stating
/// one alone keeps it.
pub fn sortStressPair(g: *Graph, stress: [2]?StrId) void {
    const sa = stress[0] orelse return;
    const sb = stress[1] orelse return;
    for (0..g.deviceCount()) |d| sortPair(g, d, sa, sb);
}

/// Writes `m = 1` on each device that states no count: a card without `m`
/// is one device, compared like any stated count (a count is no measure,
/// so per-device presence, F68, does not apply).
pub fn stateCount(gpa: Allocator, g: *Graph, multiplier: StrId) Allocator.Error!void {
    try graph.rewriteParams(gpa, g, CountCtx{ .multiplier = multiplier });
}

/// Writes `b = 0` on each reference device that states no folds, where the
/// layout measures them on its model (`measure folds`): such a card's `l` is
/// one run, so against a folded body it is of a resistor `b + 1` times
/// shorter, and saying nothing must not match it.
pub fn stateFolds(gpa: Allocator, layout: *const Graph, reference: *Graph, bends: StrId, models_aside: bool) Allocator.Error!void {
    var measured: std.ArrayList(Declared) = .empty;
    defer measured.deinit(gpa);
    for (0..layout.deviceCount()) |d| {
        if (indexOf(layout.paramsOf(@intCast(d)), bends) != null) try measured.append(gpa, declaredOf(layout, @intCast(d), bends, models_aside));
    }
    if (measured.items.len == 0) return;
    std.mem.sortUnstable(Declared, measured.items, {}, Declared.less);
    try graph.rewriteParams(gpa, reference, FoldsCtx{ .measured = measured.items, .bends = bends, .models_aside = models_aside });
}

/// Adds `row` to `rows`, one per model, ascending by its id.
pub fn addBodiless(gpa: Allocator, rows: *std.ArrayList(Bodiless), row: Bodiless) Allocator.Error!void {
    const at = std.sort.lowerBound(Bodiless, rows.items, row.model, struct {
        fn order(want: StrId, item: Bodiless) std.math.Order {
            return std.math.order(@backingInt(want), @backingInt(item.model));
        }
    }.order);
    if (at < rows.items.len and rows.items[at].model == row.model) {
        rows.items[at].devices +|= row.devices;
    } else try rows.insert(gpa, at, row);
}

// ---- private ----

/// Device `d`'s parameters `a` and `b`, the smaller value first.
fn sortPair(g: *Graph, d: usize, a: StrId, b: StrId) void {
    const params = g.param.items[g.device_param_start.items[d]..g.device_param_start.items[d + 1]];
    const x = indexOf(params, a) orelse return;
    const y = indexOf(params, b) orelse return;
    if (params[x].value > params[y].value) std.mem.swap(f64, &params[x].value, &params[y].value);
}

fn declaredOf(g: *const Graph, device: u32, name: StrId, models_aside: bool) Declared {
    const model: u32 = if (models_aside) 0 else @backingInt(g.device_model.items[device]);
    return .{ .kind = graph.kindCode(g.device_kind.items[device]), .model = model, .name = @backingInt(name) };
}

/// Whether `device` of `g` has a bulk terminal.
fn hasBulk(g: *const Graph, device: u32) bool {
    const from = g.device_terminal_start.items[device];
    const to = g.device_terminal_start.items[device + 1];
    for (g.terminal_role.items[from..to]) |r| if (r == .bulk) return true;
    return false;
}

fn indexOf(params: []const Param, name: StrId) ?usize {
    for (params, 0..) |p, at| if (p.name == name) return at;
    return null;
}

fn lessStr(_: void, a: StrId, b: StrId) bool {
    return @backingInt(a) < @backingInt(b);
}

fn containsStr(sorted: []const StrId, name: StrId) bool {
    return std.sort.binarySearch(StrId, sorted, name, struct {
        fn order(want: StrId, item: StrId) std.math.Order {
            return std.math.order(@backingInt(want), @backingInt(item));
        }
    }.order) != null;
}
