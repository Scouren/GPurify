//! What each side of a comparison held, per device model, and what each
//! reduction law did to it. In: one side's graph as the comparison was
//! given it, the rows each reduced device stands for, the merges its
//! reduction made, and (layout only) the deck's `lvs filter_unused`. Out:
//! one `ModelCounts` row per side and model, in the report's order. The
//! counts close: given less what `lvs ignore` and `lvs filter_unused` left
//! out, less what each merge law removed, is what was compared (catalog
//! LVS-034, LVS-040 to LVS-048; gap report L31).
//!
//! Contents:
//! - `pub const ModelCounts = struct`, `ModelCounts.len(c: *const ModelCounts) u32`
//! - `pub const SideCounts = struct`
//! - `pub fn modelCountsInto(arena: Allocator, scratch: Allocator, side: lvs.Side, given: *const lvs.Graph, row_start: []const u32, rows: []const u32, merges: *const lvs.Merges, controls: ?*const LvsControls, strings: *const StrTable, out: *ModelCounts) Allocator.Error!void`
//! - `pub fn sideCountsOf(side: lvs.Side, given: *const lvs.Graph, traced: *const lvs.Traced) SideCounts`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const LvsControls = @import("ingest").deck.LvsControls;
const lvs = @import("check").lvs;

/// One row per side and device model, sides layout first, models by name
/// within a side. Invariant, asserted where built: `given - ignored -
/// filtered - parallel_removed - series_removed == compared`.
pub const ModelCounts = struct {
    side: std.ArrayList(lvs.Side) = .empty,
    model: std.ArrayList(StrId) = .empty,
    /// The model's devices as the comparison was given them.
    given: std.ArrayList(u32) = .empty,
    /// Left out by `lvs ignore`, `ignore_shorted`, `max_res` or `min_caps`.
    ignored: std.ArrayList(u32) = .empty,
    /// Left out by `lvs filter_unused` (layout only).
    filtered: std.ArrayList(u32) = .empty,
    /// Parallel merges made, and the devices they took away.
    parallel_merges: std.ArrayList(u32) = .empty,
    parallel_removed: std.ArrayList(u32) = .empty,
    series_merges: std.ArrayList(u32) = .empty,
    series_removed: std.ArrayList(u32) = .empty,
    /// The model's devices after reduction: what refinement paired.
    compared: std.ArrayList(u32) = .empty,

    pub fn len(c: *const ModelCounts) u32 {
        return @intCast(c.side.items.len);
    }
};

/// One side's totals: devices, nets and pins given; devices and nets
/// after reduction, and how many of those paired.
pub const SideCounts = struct {
    devices: u32,
    nets: u32,
    pins: u32,
    devices_compared: u32,
    nets_compared: u32,
    devices_paired: u32,
    nets_paired: u32,
};

/// Appends `side`'s rows to `out`. `row_start`/`rows` and `merges` are
/// `traced`'s for this side (`Traced.layout_row_*`, `layout_merges`);
/// `controls` is the deck's on the layout side, whose `lvs filter_unused`
/// is judged again on `given` (as `compareTraced` judges it), and null on
/// the reference side, which no filter touches. Asserts the counts close.
pub fn modelCountsInto(arena: Allocator, scratch: Allocator, side: lvs.Side, given: *const lvs.Graph, row_start: []const u32, rows: []const u32, merges: *const lvs.Merges, controls: ?*const LvsControls, strings: *const StrTable, out: *ModelCounts) Allocator.Error!void {
    const n = given.deviceCount();
    assert(row_start.len > 0 or n == 0);
    const first = out.len();
    // The models this side has, by name.
    var models: std.ArrayList(StrId) = .empty;
    for (given.device_model.items) |m| if (std.mem.indexOfScalar(StrId, models.items, m) == null) try models.append(scratch, m);
    std.mem.sortUnstable(StrId, models.items, strings, byName);
    for (models.items) |m| {
        try out.side.append(arena, side);
        try out.model.append(arena, m);
        inline for (.{ "given", "ignored", "filtered", "parallel_merges", "parallel_removed", "series_merges", "series_removed", "compared" }) |f| try @field(out, f).append(arena, 0);
    }
    const at = struct {
        fn row(ms: []const StrId, model: StrId, base: u32) u32 {
            return base + @as(u32, @intCast(std.mem.indexOfScalar(StrId, ms, model).?));
        }
    }.row;
    for (given.device_model.items) |m| out.given.items[at(models.items, m, first)] += 1;

    // Rows no reduced device stands for were left out; the filter's are
    // the rows it drops from the graph as given.
    const kept = try scratch.alloc(bool, n);
    @memset(kept, false);
    for (rows) |r| kept[r] = true;
    const filtered = try scratch.alloc(bool, n);
    @memset(filtered, false);
    if (controls) |c| {
        var copy = try given.clone(scratch);
        var survivors: std.ArrayList(u32) = .empty;
        if (try lvs.retain.filterUnused(scratch, &copy, c, &survivors)) {
            @memset(filtered, true);
            for (survivors.items) |r| filtered[r] = false;
        }
    }
    for (kept, filtered, given.device_model.items) |k, f, m| {
        if (k) continue;
        const row = at(models.items, m, first);
        if (f) out.filtered.items[row] += 1 else out.ignored.items[row] += 1;
    }

    // Each merge takes away one device fewer than the groups it joins.
    const root = try scratch.alloc(u32, n);
    for (root, 0..) |*r, d| r.* = @intCast(d);
    var heads: std.ArrayList(u32) = .empty;
    for (0..merges.len()) |k| {
        const merged = merges.devicesOf(@intCast(k));
        if (merged.len == 0) continue;
        heads.clearRetainingCapacity();
        for (merged) |r| {
            const h = lvs.graph.find(root, r);
            if (std.mem.indexOfScalar(u32, heads.items, h) == null) try heads.append(scratch, h);
        }
        for (merged[1..]) |r| lvs.graph.join(root, merged[0], r);
        const removed: u32 = @intCast(heads.items.len - 1);
        const row = at(models.items, merges.model.items[k], first);
        switch (merges.kind.items[k]) {
            .parallel => {
                out.parallel_merges.items[row] += @intFromBool(removed > 0);
                out.parallel_removed.items[row] += removed;
            },
            .series => {
                out.series_merges.items[row] += @intFromBool(removed > 0);
                out.series_removed.items[row] += removed;
            },
        }
    }
    for (0..row_start.len -| 1) |d| {
        const group = rows[row_start[d]..row_start[d + 1]];
        assert(group.len > 0);
        out.compared.items[at(models.items, given.device_model.items[group[0]], first)] += 1;
    }
    for (first..out.len()) |r| {
        const gone = out.ignored.items[r] + out.filtered.items[r] + out.parallel_removed.items[r] + out.series_removed.items[r];
        assert(out.given.items[r] >= gone);
        assert(out.given.items[r] - gone == out.compared.items[r]);
    }
}

/// `side`'s totals. `given` is the graph the comparison was given on that
/// side; `traced` concluded, so its pairing is filled.
pub fn sideCountsOf(side: lvs.Side, given: *const lvs.Graph, traced: *const lvs.Traced) SideCounts {
    const ref_devices: u32 = @intCast(traced.reference_row_start.items.len -| 1);
    const lay_devices: u32 = @intCast(traced.layout_row_start.items.len -| 1);
    const ref_nets: u32 = @intCast(traced.reference_net_origin.items.len);
    assert(traced.reference_mate.items.len == ref_devices + ref_nets);
    var devices_paired: u32 = 0;
    var nets_paired: u32 = 0;
    for (traced.reference_mate.items, 0..) |mate, node| {
        if (mate == lvs.compare.unpaired) continue;
        if (node < ref_devices) devices_paired += 1 else nets_paired += 1;
    }
    return .{
        .devices = given.deviceCount(),
        .nets = given.netCount(),
        .pins = @intCast(given.port_net.items.len),
        .devices_compared = if (side == .layout) lay_devices else ref_devices,
        .nets_compared = @intCast(if (side == .layout) traced.layout_net_origin.items.len else ref_nets),
        .devices_paired = devices_paired,
        .nets_paired = nets_paired,
    };
}

// ---- private ----

fn byName(strings: *const StrTable, a: StrId, b: StrId) bool {
    return std.mem.lessThan(u8, strings.resolve(a), strings.resolve(b));
}
