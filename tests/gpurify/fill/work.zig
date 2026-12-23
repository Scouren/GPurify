//! The fill suites' harness: a deck and a layout written to a temporary
//! directory, `gpurify fill` run on them into `out.gds`, and the three
//! readings every fill oracle takes of the result: the squares on a layer,
//! the deck's own DRC findings, and a plain window-area count.
//!
//! Contents:
//! - `pub const Rect`, `pub const Label`, `pub const Work = struct`, `Work.init`, `Work.deinit`, `Work.arena`,
//!   `Work.fill`, `Work.eco`, `Work.off`, `Work.boxes`, `Work.drc`, `Work.densities`
//! - `pub fn squares(arena: Allocator, side: i64, corners: []const [2]i64) ![]const [4]i64`
//! - `pub fn lessBox(_: void, a: [4]i64, b: [4]i64) bool`

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const ingest = @import("ingest");
const testgen = @import("testgen");
const gpurify = @import("gpurify");
const gpa = testing.allocator;
const io = testing.io;

/// A rectangle in nm on a deck layer, by name: layer, xlo, ylo, xhi, yhi.
pub const Rect = struct { []const u8, i64, i64, i64, i64 };

/// A label: layer, text, x, y.
pub const Label = struct { []const u8, []const u8, i64, i64 };

/// A deck (owned, freed with the work) and a layout written to a temporary
/// directory as `test.deck` and `in.gds`; the fill's output as `out.gds`.
pub const Work = struct {
    tmp: testing.TmpDir,
    arena_state: std.heap.ArenaAllocator,

    /// Writes `deck` and a GDS of `rects` and `labels` to a fresh directory.
    pub fn init(deck: []u8, rects: []const Rect, labels: []const Label) !Work {
        defer gpa.free(deck);
        var w: Work = .{ .tmp = testing.tmpDir(.{}), .arena_state = .init(gpa) };
        errdefer w.deinit();
        const a = w.arena();
        var strings: geom.StrTable = .empty;
        var diag: ingest.deck.Diag = .{};
        const parsed = try ingest.deck.parseDeck(a, a, deck, try .init(1000), &strings, &diag);
        var builder: geom.GeometryStoreBuilder = .{};
        for (rects) |r| _ = try builder.push(a, parsed.layers.id(&strings, r[0]).?, &.{ r[1], r[3], r[3], r[1] }, &.{ r[2], r[2], r[4], r[4] });
        var store: geom.GeometryStore = .empty;
        var order: std.ArrayList(u32) = .empty;
        try builder.finish(a, @intCast(parsed.layers.len()), &store, &order);
        const ls = try a.alloc(testgen.gds.Label, labels.len);
        for (labels, ls) |l, *o| o.* = .{ .layer = parsed.layers.id(&strings, l[0]).?, .x = l[2], .y = l[3], .text = l[1] };
        var bytes: std.ArrayList(u8) = .empty;
        try testgen.gds.writeStoreLabelled(a, &store, &parsed.layers, ls, "top", &bytes);
        try w.tmp.dir.writeFile(io, .{ .sub_path = "in.gds", .data = bytes.items });
        try w.tmp.dir.writeFile(io, .{ .sub_path = "test.deck", .data = deck });
        return w;
    }

    /// Frees the arena and removes the directory.
    pub fn deinit(w: *Work) void {
        w.arena_state.deinit();
        w.tmp.cleanup();
    }

    /// The arena every result is allocated in.
    pub fn arena(w: *Work) Allocator {
        return w.arena_state.allocator();
    }

    /// Fills in.gds into out.gds; what each line drew, and the bytes.
    pub fn fill(w: *Work, options: gpurify.fill.Options) !struct { []const gpurify.fill.Filled, []const u8 } {
        return w.run("in.gds", "out.gds", options);
    }

    /// Fills `bytes`, an edited filled layout, written as edited.gds, into
    /// eco.gds as `--eco` does.
    pub fn eco(w: *Work, bytes: []const u8, options: gpurify.fill.Options) !struct { []const gpurify.fill.Filled, []const u8 } {
        try w.tmp.dir.writeFile(io, .{ .sub_path = "edited.gds", .data = bytes });
        var o = options;
        o.eco = true;
        return w.run("edited.gds", "eco.gds", o);
    }

    /// How many shapes of drawn layer `layer` in `layout` are off every net
    /// whose name matches `net`, by the connectivity extraction: conductor
    /// `on` is `layer` or holds it.
    pub fn off(w: *Work, layout: []const u8, layer: []const u8, on: []const u8, net: []const u8) !usize {
        const a = w.arena();
        var diag: gpurify.LoadDiagnostic = .{};
        const loaded = try gpurify.load(gpa, a, io, w.tmp.dir, inputs(layout), &.{}, &diag);
        var why: gpurify.ExtractDiagnostic = .none;
        const x = try gpurify.extract(gpa, a, &loaded, &why);
        const conductor = loaded.deck.deck.layers.id(&loaded.strings, on).?;
        var missing: usize = 0;
        for (loaded.store.layerBboxes(loaded.deck.deck.layers.id(&loaded.strings, layer).?)) |b| {
            const tied = for (0..loaded.store.polyCount()) |p| {
                const poly: geom.PolyId = @fromBackingInt(@as(u32, @intCast(p)));
                if (loaded.store.polyLayer(poly) != conductor) continue;
                const ring = loaded.store.polyVerts(poly);
                if (geom.Bbox.ofPoints(ring.xs, ring.ys).intersection(b) == null) continue;
                if (!holdsPoint(ring.xs, ring.ys, @divFloor(b.xlo + b.xhi, 2), @divFloor(b.ylo + b.yhi, 2))) continue;
                const names = x.ports.namesOf(x.nets.netOf(poly));
                if (names.len == 1 and ingest.globMatches(net, loaded.strings.resolve(names[0]))) break true;
            } else false;
            missing += @intFromBool(!tied);
        }
        return missing;
    }

    /// The boxes on `layer` of `layout`, sorted.
    pub fn boxes(w: *Work, layout: []const u8, layer: []const u8) ![]const [4]i64 {
        var diag: gpurify.LoadDiagnostic = .{};
        const loaded = try gpurify.load(gpa, w.arena(), io, w.tmp.dir, inputs(layout), &.{}, &diag);
        const id = loaded.deck.deck.layers.id(&loaded.strings, layer).?;
        var out: std.ArrayList([4]i64) = .empty;
        for (loaded.store.layerBboxes(id)) |b| try out.append(w.arena(), .{ b.xlo, b.ylo, b.xhi, b.yhi });
        std.mem.sort([4]i64, out.items, {}, lessBox);
        return out.items;
    }

    /// DRC of `layout`: every finding's rule name, sorted.
    pub fn drc(w: *Work, layout: []const u8) ![]const []const u8 {
        var diag: gpurify.RunDiagnostic = .{};
        const r = try gpurify.run(gpa, w.arena(), io, w.tmp.dir, inputs(layout), .{ .checks = .{ .drc = true } }, &.{}, &diag);
        const rules = try w.arena().alloc([]const u8, r.outputs.violations.len());
        for (rules, r.outputs.violations.rule.items) |*n, id| n.* = r.loaded.strings.resolve(id);
        std.mem.sort([]const u8, rules, {}, lessString);
        return rules;
    }

    /// The density of the union of `layers`' boxes of `layout` in each
    /// `side` window at `step` over the `cols` by `rows` windows from the
    /// origin, row by row: the area counted cell by cell over the boxes'
    /// own coordinates, the window's area as its whole square.
    pub fn densities(w: *Work, layout: []const u8, layers: []const []const u8, side: i64, step: i64, cols: usize, rows: usize) ![]const f64 {
        var all: std.ArrayList([4]i64) = .empty;
        for (layers) |l| try all.appendSlice(w.arena(), try w.boxes(layout, l));
        const out = try w.arena().alloc(f64, cols * rows);
        for (out, 0..) |*d, k| {
            const x0: i64 = @as(i64, @intCast(k % cols)) * step;
            const y0: i64 = @as(i64, @intCast(k / cols)) * step;
            d.* = @as(f64, @floatFromInt(try unionArea(w.arena(), all.items, .{ x0, y0, x0 + side, y0 + side }))) / @as(f64, @floatFromInt(side * side));
        }
        return out;
    }

    // ---- private ----

    fn run(w: *Work, from: []const u8, to: []const u8, options: gpurify.fill.Options) !struct { []const gpurify.fill.Filled, []const u8 } {
        var filled: std.ArrayList(gpurify.fill.Filled) = .empty;
        var diag: gpurify.fill.Diagnostic = .{};
        const bytes = try gpurify.fill.fillGds(gpa, w.arena(), io, w.tmp.dir, inputs(from), &.{}, options, &filled, &diag);
        try w.tmp.dir.writeFile(io, .{ .sub_path = to, .data = bytes });
        return .{ filled.items, bytes };
    }

    fn inputs(layout: []const u8) gpurify.Inputs {
        return .{ .layout = layout, .deck = "test.deck" };
    }
};

/// The `side` squares at these (x, y) corners in nm, sorted.
pub fn squares(arena: Allocator, side: i64, corners: []const [2]i64) ![]const [4]i64 {
    const out = try arena.alloc([4]i64, corners.len);
    for (corners, out) |c, *o| o.* = .{ c[0], c[1], c[0] + side, c[1] + side };
    std.mem.sort([4]i64, out, {}, lessBox);
    return out;
}

pub fn lessBox(_: void, a: [4]i64, b: [4]i64) bool {
    return std.mem.order(i64, &a, &b) == .lt;
}

// ---- private ----

/// Whether the ring holds (`x` + ½, `y` + ½), by counting the vertical
/// edges to its left (every ring here is rectilinear).
fn holdsPoint(xs: []const i64, ys: []const i64, x: i64, y: i64) bool {
    var inside = false;
    for (xs, ys, 0..) |x0, y0, i| {
        const j = (i + 1) % xs.len;
        if (x0 == xs[j] and x0 <= x and @min(y0, ys[j]) <= y and y < @max(y0, ys[j])) inside = !inside;
    }
    return inside;
}

fn lessString(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

/// The area of the union of `boxes` inside `window`: the window cut at
/// every box edge, each cell counted once if any box holds it.
fn unionArea(arena: Allocator, boxes: []const [4]i64, window: [4]i64) !i128 {
    var xs: std.ArrayList(i64) = .empty;
    var ys: std.ArrayList(i64) = .empty;
    try xs.appendSlice(arena, &.{ window[0], window[2] });
    try ys.appendSlice(arena, &.{ window[1], window[3] });
    for (boxes) |b| {
        try xs.appendSlice(arena, &.{ std.math.clamp(b[0], window[0], window[2]), std.math.clamp(b[2], window[0], window[2]) });
        try ys.appendSlice(arena, &.{ std.math.clamp(b[1], window[1], window[3]), std.math.clamp(b[3], window[1], window[3]) });
    }
    std.mem.sort(i64, xs.items, {}, std.sort.asc(i64));
    std.mem.sort(i64, ys.items, {}, std.sort.asc(i64));
    var area: i128 = 0;
    for (xs.items[0 .. xs.items.len - 1], xs.items[1..]) |xa, xb| {
        if (xa == xb) continue;
        for (ys.items[0 .. ys.items.len - 1], ys.items[1..]) |ya, yb| {
            if (ya == yb) continue;
            const held = for (boxes) |b| (if (b[0] <= xa and xb <= b[2] and b[1] <= ya and yb <= b[3]) break true) else false;
            if (held) area += @as(i128, xb - xa) * (yb - ya);
        }
    }
    return area;
}
