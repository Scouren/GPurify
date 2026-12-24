//! Hierarchical LVS extraction (report ids L22, S02) against the flat one:
//! each cell extracted once, its nets joined to its children's at each
//! placement, expanded back to the top must be the flat extraction of the
//! same layout, device for device and net for net.
//!
//! Contents:
//! - the differential over random hierarchies (hier_lvs_gen.zig)
//! - an array past the flat loader's 2^28 cap, extracted in bounded memory
//! - `pub const Both = struct`, `pub fn loadBoth(arena: Allocator, spec: gen.Spec, extra: []const u8) !Both`,
//!   `pub fn loadParts(arena: Allocator, bytes: []const u8, spice: []const u8, extra: []const u8) !Both`

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Bbox = geom.Bbox;
const StrId = geom.StrId;
const hier = geom.hier;
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const hier_lvs = gpurify.hier_lvs;
const gen = @import("hier_lvs_gen.zig");
const gds = @import("testgen").gds;
const gpa = testing.allocator;
const io = testing.io;

/// A generated design loaded flat and extracted both ways.
pub const Both = struct {
    design: gen.Design,
    loaded: gpurify.Loaded,
    flat: gpurify.Extracted,
    /// In the caller's arena: `ext.work` keeps this pointer.
    hs: *hier.HierStore,
    ext: hier_lvs.Extraction,
};

/// `spec`'s design written, loaded through the run's loader with `extra`
/// after the generator's deck, extracted flat and cell by cell.
pub fn loadBoth(arena: Allocator, spec: gen.Spec, extra: []const u8) !Both {
    const design = try gen.generate(arena, spec);
    var b = try loadParts(arena, try gen.layout(arena, &design), try gen.spice(arena, &design), extra);
    b.design = design;
    return b;
}

/// GDSII `bytes` and SPICE `spice` loaded as `loadBoth` loads a design,
/// under the generator's deck and `extra`; `design` holds no cells.
pub fn loadParts(arena: Allocator, bytes: []const u8, spice: []const u8, extra: []const u8) !Both {
    var b: Both = undefined;
    b.design = .{ .cells = &.{} };
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = try std.mem.concat(arena, u8, &.{ gen.deck, extra }) });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.spice", .data = spice });
    var diag: gpurify.LoadDiagnostic = .{};
    b.loaded = try gpurify.loadBytes(gpa, arena, io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck", .reference = &.{"t.spice"} }, bytes, &.{}, &diag);
    var ediag: gpurify.ExtractDiagnostic = .none;
    b.flat = try gpurify.extract(gpa, arena, &b.loaded, &ediag);
    b.hs = try arena.create(hier.HierStore);
    b.hs.* = .empty;
    var gdiag: ingest.gds.Diagnostic = .{};
    try ingest.layout.hierarchyInto(arena, &b.loaded.library.?, &b.loaded.deck.deck.layers, .reject, b.hs, &gdiag);
    try testing.expectEqual(1, b.hs.roots.items.len);
    var hdiag: hier_lvs.Diagnostic = .{};
    try hier_lvs.extractInto(arena, b.hs, &b.loaded.library.?, b.hs.roots.items[0], &b.loaded.deck.deck, &b.loaded.strings, &.{}, &b.ext, &hdiag);
    return b;
}

// ---- tests ----

test "per-cell extraction joined at its placements is the flat extraction" {
    // Oracle: the flat extraction of the same layout (load flattens it,
    // `extract` traces it), which never sees a cell. Expanded instance by
    // instance, the hierarchical devices must be the flat ones (model,
    // marker box, terminals) and two terminals must share a net in one
    // exactly when they do in the other.
    var kept: usize = 0;
    var joins: usize = 0;
    for (0..16) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const b = try loadBoth(arena, .{ .seed = seed }, "");
        try expectSameCircuit(arena, &b);
        kept += b.ext.order.len - 1;
        for (b.ext.order) |c| joins += b.ext.circuits[@backingInt(c)].joins.items.len;
    }
    // Not flat in disguise: cells stayed whole and joined their parents.
    try testing.expect(kept >= 16);
    try testing.expect(joins >= 32);
}

test "an array whose flat expansion passes 2^28 devices extracts cell by cell in bounded memory" {
    // Oracle: arithmetic on the drawing, and the flat loader. A bit of two
    // transistors (gates on one met1 rail per row) placed 128 x 128 in a
    // row cell, that placed 128 x 128 in the top: 2^29 transistors, which
    // the flat loader refuses before expanding anything. The rails touch
    // the gate pads' metal but not their contacts (a parent's conductor on
    // a child's contact over a device layer expands that placement). Cell
    // by cell, the bit holds 2 devices and 2 gate pins, the row cell 128
    // nets each joining 256 gates, the top nothing, and the run stays
    // under 64 MiB.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const n = 128;
    var bit: std.ArrayList(struct { u16, u16, [4]i32 }) = .empty;
    for ([_]i32{ 0, 1500 }) |x0| {
        for ([_]struct { u16, [4]i32 }{
            .{ 1, .{ x0, 0, x0 + 1000, 500 } },          .{ 3, .{ x0 - 100, -100, x0 + 1100, 600 } },
            .{ 2, .{ x0 + 425, -200, x0 + 575, 1100 } }, .{ 2, .{ x0 + 400, 900, x0 + 600, 1100 } },
            .{ 8, .{ x0 + 450, 950, x0 + 550, 1050 } },  .{ 10, .{ x0 + 400, 900, x0 + 600, 1100 } },
        }) |r| try bit.append(arena, .{ r[0], 0, r[1] });
    }
    var rails: std.ArrayList(struct { u16, u16, [4]i32 }) = .empty;
    for (0..n) |row| {
        const y: i32 = @intCast(row * 1800);
        try rails.append(arena, .{ 10, 0, .{ -200, y + 1060, n * 3200, y + 1160 } });
    }
    const cells = [_]gds.Structure{
        .{ .name = "BIT", .rects = bit.items },
        .{ .name = "ROWS", .rects = rails.items, .refs = &.{.{ .cell = "BIT", .array = .{ .cols = n, .rows = n, .col_step = .{ 3200, 0 }, .row_step = .{ 0, 1800 } } }} },
        .{ .name = "TOP", .refs = &.{.{ .cell = "ROWS", .array = .{ .cols = n, .rows = n, .col_step = .{ 411_000, 0 }, .row_step = .{ 0, 232_000 } } }} },
    };
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = gen.deck });
    var diag: gpurify.LoadDiagnostic = .{};
    try testing.expectError(error.TooManyPolygons, gpurify.loadBytes(gpa, arena, io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck" }, bytes.items, &.{}, &diag));

    var strings: geom.StrTable = .empty;
    var ddiag: ingest.deck.Diag = .{};
    const deck = try ingest.deck.parseDeck(arena, arena, gen.deck, try .init(1000), &strings, &ddiag);
    var gdiag: ingest.gds.Diagnostic = .{};
    const lib = try ingest.gds.readFile(arena, arena, io, tmp.dir, "t.gds", .refuse, &strings, &gdiag);
    var hs: hier.HierStore = .empty;
    try ingest.layout.hierarchyInto(arena, &lib, &deck.layers, .reject, &hs, &gdiag);
    var ext: hier_lvs.Extraction = undefined;
    var hdiag: hier_lvs.Diagnostic = .{};
    try hier_lvs.extractInto(arena, &hs, &lib, hs.roots.items[0], &deck, &strings, &.{}, &ext, &hdiag);

    try testing.expectEqual(3, ext.order.len);
    const leaf = &ext.circuits[@backingInt(ext.order[0])];
    const rows = &ext.circuits[@backingInt(ext.order[1])];
    const top = &ext.circuits[@backingInt(ext.order[2])];
    try testing.expectEqual(2, leaf.extracted.devices.len());
    var pins: u32 = 0;
    for (leaf.pin.items) |p| pins += @intFromBool(p);
    try testing.expectEqual(2, pins);
    var roots: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    for (rows.joins.items) |j| (try roots.getOrPutValue(arena, rows.find(j.net), 0)).value_ptr.* += 1;
    try testing.expectEqual(n, roots.count());
    var it = roots.valueIterator();
    while (it.next()) |c| try testing.expectEqual(2 * n, c.*);
    try testing.expectEqual(0, top.joins.items.len);
    // Each cell is placed by one array of its parent, never expanded.
    const in_rows: u64 = ext.work.cells[@backingInt(ext.order[1])].refs.items[0].count();
    const in_top: u64 = ext.work.cells[@backingInt(ext.order[2])].refs.items[0].count();
    const flat_devices = (leaf.extracted.devices.len() * in_rows + rows.extracted.devices.len()) * in_top + top.extracted.devices.len();
    try testing.expectEqual(@as(u64, 1) << 29, flat_devices);
    try testing.expect(arena_state.queryCapacity() < 64 << 20);
}

const Dev = struct { model: StrId, box: Bbox, nets: [3]u32 };

/// One extraction's device `d`, its nets offset by `base` through `find`,
/// placed by `place`: source and drain, which recognition takes in row
/// order (a placement may reverse it), ordered by the box of their
/// terminal shape at the gate.
fn device(deck: *const ingest.deck.Deck, store: *const geom.GeometryStore, ex: *const gpurify.Extracted, d: usize, place: hier.Place, root: ?*const hier_lvs.Circuit, base: u32) !Dev {
    const devs = &ex.devices;
    const t = devs.terminalsOf(@fromBackingInt(@as(u32, @intCast(d))));
    try testing.expectEqual(3, t.nets.len);
    const model = devs.model.items[d];
    const rec = &deck.devices;
    const row = std.mem.findScalar(StrId, rec.model, model).?;
    const layer = rec.terminal[rec.terminal_start[row] + 1];
    const marker = store.polyBbox(devs.marker.items[d]);
    var out: Dev = .{ .model = model, .box = place.applyBox(marker).?, .nets = undefined };
    var at: [3][4]i64 = undefined;
    for (&out.nets, t.nets, &at) |*n, net, *key| {
        n.* = base + if (root) |c| c.find(@backingInt(net)) else @backingInt(net);
        key.* = @splat(std.math.maxInt(i64));
        for (ex.nets.polysOf(net)) |poly| {
            const box = store.polyBbox(poly);
            if (store.polyLayer(poly) != layer or box.xhi < marker.xlo or marker.xhi < box.xlo or box.yhi < marker.ylo or marker.yhi < box.ylo) continue;
            const pb = place.applyBox(box).?;
            const k = [4]i64{ pb.xlo, pb.ylo, pb.xhi, pb.yhi };
            if (std.mem.order(i64, &k, &key.*) == .lt) key.* = k;
        }
    }
    if (std.mem.order(i64, &at[2], &at[1]) == .lt) std.mem.swap(u32, &out.nets[1], &out.nets[2]);
    return out;
}

fn expectSameCircuit(arena: Allocator, b: *const Both) !void {
    const deck = &b.loaded.deck.deck;
    var flat: std.ArrayList(Dev) = .empty;
    for (0..b.flat.devices.len()) |d| try flat.append(arena, try device(deck, &b.loaded.store, &b.flat, d, .identity, null, 0));
    var uf: std.ArrayList(u32) = .empty;
    var hdevs: std.ArrayList(Dev) = .empty;
    _ = try expand(arena, &b.ext, deck, b.ext.top, .identity, &uf, &hdevs);
    for (hdevs.items) |*d| for (&d.nets) |*n| {
        n.* = find(uf.items, n.*);
    };
    std.mem.sortUnstable(Dev, flat.items, {}, lessDev);
    std.mem.sortUnstable(Dev, hdevs.items, {}, lessDev);
    try testing.expectEqual(flat.items.len, hdevs.items.len);
    var to_hier: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    var to_flat: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    for (flat.items, hdevs.items) |f, h| {
        try testing.expectEqual(f.model, h.model);
        try testing.expectEqual(f.box, h.box);
        for (f.nets, h.nets) |fn_, hn| {
            const a = try to_hier.getOrPut(arena, fn_);
            if (a.found_existing) try testing.expectEqual(a.value_ptr.*, hn) else a.value_ptr.* = hn;
            const r = try to_flat.getOrPut(arena, hn);
            if (r.found_existing) try testing.expectEqual(r.value_ptr.*, fn_) else r.value_ptr.* = fn_;
        }
    }
}

/// Cell `cell` placed by `place` and everything under it: its devices with
/// nets in one union-find over every instance's nets, joined at each
/// element as its joins say. Returns the instance's first net.
fn expand(arena: Allocator, ext: *const hier_lvs.Extraction, deck: *const ingest.deck.Deck, cell: hier.CellId, place: hier.Place, uf: *std.ArrayList(u32), out: *std.ArrayList(Dev)) !u32 {
    const c = &ext.circuits[@backingInt(cell)];
    try testing.expect(c.done);
    const base: u32 = @intCast(uf.items.len);
    for (0..c.netCount()) |n| try uf.append(arena, base + @as(u32, @intCast(n)));
    for (0..c.extracted.devices.len()) |d| try out.append(arena, try device(deck, &c.store, &c.extracted, d, place, c, base));
    var bases: std.AutoHashMapUnmanaged([2]u32, u32) = .empty;
    for (ext.work.cells[@backingInt(cell)].refs.items, 0..) |r, k| for (0..r.count()) |e| {
        const at = place.compose(r.element(@intCast(e))).?;
        try bases.put(arena, .{ @intCast(k), @intCast(e) }, try expand(arena, ext, deck, r.child, at, uf, out));
    };
    for (c.joins.items) |j| {
        const x = find(uf.items, base + c.find(j.net));
        const y = find(uf.items, bases.get(.{ j.ref, j.elem }).? + j.child_net);
        uf.items[@max(x, y)] = @min(x, y);
    }
    return base;
}

fn find(root: []u32, n: u32) u32 {
    var at = n;
    while (root[at] != at) at = root[at];
    return at;
}

fn lessDev(_: void, a: Dev, b: Dev) bool {
    if (a.model != b.model) return @backingInt(a.model) < @backingInt(b.model);
    const ka = [4]i64{ a.box.xlo, a.box.ylo, a.box.xhi, a.box.yhi };
    const kb = [4]i64{ b.box.xlo, b.box.ylo, b.box.xhi, b.box.yhi };
    return std.mem.order(i64, &ka, &kb) == .lt;
}
