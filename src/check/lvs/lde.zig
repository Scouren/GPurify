//! Layout-dependent effects as LVS device parameters (catalog LVS-074):
//! each `lvs lde` row's layers resolved by name, the transistors measured
//! (topology/lde: BSIM4's `sa`, `sb`, `sd` and the well-proximity
//! integrals `sca`, `scb`, `scc`), and the values added to the layout
//! graph in metres or dimensionless. In: the layout graph, its design, the
//! deck's `lvs lde` rows. Out: the graph with those parameters on every
//! transistor the geometry lets be measured, each only where its name is
//! interned. Ported from crates/check/src/lvs/lde.rs.
//!
//! Contents:
//! - `pub const Measured`, `pub const wpe` (topology/lde)
//! - `pub fn measureInto(gpa: Allocator, design: Design, rows: []const LvsLde, layers: *const LayerTable, strings: *const StrTable, out: *std.ArrayList(Measured)) Allocator.Error!void`:
//!   the same measures as data, for the SPICE cards `pex` writes (report P14)
//! - `pub fn addLdeParams(gpa: Allocator, g: *Graph, design: Design, rows: []const LvsLde, layers: *const LayerTable, strings: *const StrTable, grid: Grid) Allocator.Error!void`
//! - private `AppendCtx`: its `rewrite` is `pub` only because `graph.rewriteParams` looks it up at comptime

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const GeometryStore = geom.GeometryStore;
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const deck = @import("ingest").deck;
const LvsLde = deck.LvsLde;
const LayerTable = deck.LayerTable;
const graph = @import("graph.zig");
const Graph = graph.Graph;
const Param = graph.Param;
const Design = @import("project.zig").Design;
const measure = @import("../topology/lde/root.zig");
const Row = measure.Row;

pub const Measured = measure.Measured;
pub const wpe = measure.wpe;

const Added = struct {
    device: u32,
    param: Param,

    fn less(_: void, a: Added, b: Added) bool {
        return a.device < b.device;
    }
};

const AppendCtx = struct {
    added: []const Added,

    pub fn rewrite(c: AppendCtx, gpa: Allocator, g: *const Graph, device: u32, out: *std.ArrayList(Param)) Allocator.Error!void {
        try out.appendSlice(gpa, g.paramsOf(device));
        var at = std.sort.lowerBound(Added, c.added, device, struct {
            fn order(want: u32, item: Added) std.math.Order {
                return std.math.order(want, item.device);
            }
        }.order);
        while (at < c.added.len and c.added[at].device == device) : (at += 1) try out.append(gpa, c.added[at].param);
    }
};

/// Every transistor of `design` whose model a row names and whose gate the
/// measurement reads (topology/lde) into `out` (cleared), rows in deck
/// order, devices ascending within each; a row whose OD layer was not
/// computed measures nothing, and one whose well layer was not computed
/// measures no well.
pub fn measureInto(gpa: Allocator, design: Design, rows: []const LvsLde, layers: *const LayerTable, strings: *const StrTable, out: *std.ArrayList(Measured)) Allocator.Error!void {
    const store = design.store;
    var resolved: std.ArrayList(Row) = .empty;
    defer resolved.deinit(gpa);
    for (rows) |row| {
        const od = layerOf(layers, strings, store, row.od) orelse continue;
        const well: ?Row.Well = if (row.well) |w| (if (layerOf(layers, strings, store, w.layer)) |l| .{ .layer = l, .scref = w.scref } else null) else null;
        try resolved.append(gpa, .{ .model = row.model, .od = od, .well = well, .max = row.max });
    }
    std.debug.assert(resolved.items.len <= rows.len);
    try measure.measureInto(gpa, store, design.devices, resolved.items, out);
}

/// Adds `sa`, `sb`, `sd` and, with a well, `sca`, `scb`, `scc` to every
/// transistor of `g` whose model a row names, each where its name is
/// interned, in metres or dimensionless. `g` must be `fromLayoutInto` of
/// `design`. A device whose gate the measurement does not read
/// (topology/lde), or whose layer was not computed, gets nothing.
pub fn addLdeParams(gpa: Allocator, g: *Graph, design: Design, rows: []const LvsLde, layers: *const LayerTable, strings: *const StrTable, grid: Grid) Allocator.Error!void {
    var names: [6]?StrId = undefined;
    for (&names, [_][]const u8{ "sa", "sb", "sd", "sca", "scb", "scc" }) |*n, text| n.* = strings.get(text);
    const any = for (names) |n| (if (n != null) break true) else false;
    if (rows.len == 0 or !any) return;
    std.debug.assert(g.deviceCount() == design.devices.len());
    const metre = 1e-6 / @as(f64, @floatFromInt(grid.dbu_per_um));
    var measured: std.ArrayList(Measured) = .empty;
    defer measured.deinit(gpa);
    try measureInto(gpa, design, rows, layers, strings, &measured);
    // Per device, the parameters to add, CSR built in row order below.
    var added: std.ArrayList(Added) = .empty;
    defer added.deinit(gpa);
    for (measured.items) |m| {
        for ([_]?StrId{ names[0], names[1] }, [_]f64{ m.sa, m.sb }) |name, v| if (name) |n| try added.append(gpa, .{ .device = m.device, .param = .{ .name = n, .value = v * metre } });
        if (names[2]) |n| if (m.sd) |v| try added.append(gpa, .{ .device = m.device, .param = .{ .name = n, .value = v * metre } });
        const integrals = m.integrals(metre) orelse continue;
        for (names[3..], integrals) |name, v| if (name) |n| try added.append(gpa, .{ .device = m.device, .param = .{ .name = n, .value = v } });
    }
    if (added.items.len == 0) return;
    // Stable by device: each device's additions in the order made.
    std.mem.sort(Added, added.items, {}, Added.less);
    try graph.rewriteParams(gpa, g, AppendCtx{ .added = added.items });
}

// ---- private ----

fn layerOf(layers: *const LayerTable, strings: *const StrTable, store: *const GeometryStore, name: StrId) ?LayerId {
    const layer = layers.id(strings, strings.resolve(name)) orelse return null;
    return if (store.isUncomputed(layer)) null else layer;
}
