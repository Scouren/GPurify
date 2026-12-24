//! Virtual fill (catalog PEX-012): `pex_fill <layer> <treatment> virtual`
//! draws the layer's `fill` line inside the PEX run, as `gpurify fill`
//! would draw it (fill/root.zig), and writes no shape. In: the loaded design
//! and the shapes PEX extracts. Out: those shapes with every square added
//! on its layer, each square a net of its own numbered after the design's
//! nets, and each such net with its row's treatment, as `extract.fill`
//! takes it. The fill treatment then removes every square's node, so the
//! network holds the design's nets alone.
//!
//! Contents:
//! - `pub const Virtual = union(enum) { none, filled, refused }`, `pub const Filled = struct { shapes, fills }`
//! - `pub fn layersOf(scratch: Allocator, loaded: *const Loaded) Allocator.Error![]const LayerId`
//! - `pub fn virtualShapes(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, store: *const GeometryStore, poly_net: []const u32, net_count: u32) Allocator.Error!Virtual`
//! - `pub fn filledOf(scratch: Allocator, run_arena: Allocator, store: *const GeometryStore, poly_net: []const u32, net_count: u32, layers: []const LayerId, treatments: []const extract.fill.Treatment, drawn: []const fill_.Filled) Allocator.Error!Filled`
//! - `pub fn ignoredOf(arena: Allocator, fills: []const extract.fill.Fill) Allocator.Error![]const u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const GeometryStore = geom.GeometryStore;
const LayerId = geom.LayerId;
const extract = @import("extract");
const Loaded = @import("load.zig").Loaded;
const Shapes = @import("pex_corners.zig").Shapes;
const fill_ = @import("fill/root.zig");

/// The shapes with the virtual fill, and its nets, ascending.
pub const Filled = struct { shapes: *const Shapes, fills: []const extract.fill.Fill };

/// No virtual row, the shapes filled, or why the fill cannot be drawn.
pub const Virtual = union(enum) {
    none,
    filled: Filled,
    refused: []const u8,
};

/// Every `pex_fill` row's layer, drawn or virtual, in `scratch`: the
/// analytical joins couple each sideways to a coplanar metal.
pub fn layersOf(scratch: Allocator, loaded: *const Loaded) Allocator.Error![]const LayerId {
    const deck = &loaded.deck.deck;
    var out: std.ArrayList(LayerId) = .empty;
    for (deck.pex_models.fill.items) |row| if (deck.layers.id(&loaded.strings, row.layer)) |l| try out.append(scratch, l);
    return out.items;
}

/// `store` (with `poly_net` over `net_count` nets) and every virtual
/// fill layer's squares, in `run_arena`.
pub fn virtualShapes(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, store: *const GeometryStore, poly_net: []const u32, net_count: u32) Allocator.Error!Virtual {
    assert(poly_net.len == store.polyCount());
    const deck = &loaded.deck.deck;
    var layers: std.ArrayList(LayerId) = .empty;
    var treatments: std.ArrayList(extract.fill.Treatment) = .empty;
    for (deck.pex_models.fill.items) |row| if (row.virtual) {
        // The lowering checked the layer and its `fill` line.
        try layers.append(scratch, deck.layers.id(&loaded.strings, row.layer).?);
        try treatments.append(scratch, row.treatment);
    };
    if (layers.items.len == 0) return .none;
    var drawn: std.ArrayList(fill_.Filled) = .empty;
    var diag: fill_.Diagnostic = .{};
    fill_.fillInto(scratch, run_arena, loaded, .{}, &drawn, &diag) catch |err| return .{
        .refused = switch (err) {
            error.NotRectilinear => try std.fmt.allocPrint(run_arena, "pex_fill {s} virtual: the fill reads layer {s}, which is not rectilinear", .{ diag.fill, diag.layer }),
            error.NoDensityRule => try std.fmt.allocPrint(run_arena, "pex_fill {s} virtual: no density rule measures its fill's density layer {s}", .{ diag.fill, diag.layer }),
            error.TooManySites => try std.fmt.allocPrint(run_arena, "pex_fill {s} virtual: its fill has more sites than one fill size may block", .{diag.fill}),
            error.OutOfMemory => return error.OutOfMemory,
            // A `critical` key extracts the design's nets to find them.
            else => |e| try std.fmt.allocPrint(run_arena, "pex_fill {s} virtual: its fill's critical nets cannot be extracted: {t}", .{ diag.fill, e }),
        },
    };
    return .{ .filled = try filledOf(scratch, run_arena, store, poly_net, net_count, layers.items, treatments.items, drawn.items) };
}

/// `store` and the squares of each of `drawn` on one of `layers`, under
/// that layer's `treatments` row, in `run_arena`.
pub fn filledOf(scratch: Allocator, run_arena: Allocator, store: *const GeometryStore, poly_net: []const u32, net_count: u32, layers: []const LayerId, treatments: []const extract.fill.Treatment, drawn: []const fill_.Filled) Allocator.Error!Filled {
    assert(poly_net.len == store.polyCount());
    assert(layers.len == treatments.len);
    var builder: geom.GeometryStoreBuilder = .empty;
    for (0..store.polyCount()) |row| {
        const poly: geom.PolyId = @fromBackingInt(@as(u32, @intCast(row)));
        const ring = store.polyVerts(poly);
        _ = try builder.push(scratch, store.polyLayer(poly), ring.xs, ring.ys);
    }
    var fills: std.ArrayList(extract.fill.Fill) = .empty;
    for (drawn) |f| {
        const at = std.mem.findScalar(LayerId, layers, f.layer) orelse continue;
        for (f.squares) |b| {
            _ = try builder.push(scratch, f.layer, &.{ b.xlo, b.xhi, b.xhi, b.xlo }, &.{ b.ylo, b.ylo, b.yhi, b.yhi });
            try fills.append(run_arena, .{ .net = net_count + @as(u32, @intCast(fills.items.len)), .treatment = treatments[at] });
        }
    }
    const out = try run_arena.create(Shapes);
    out.* = .{};
    var permutation: std.ArrayList(u32) = .empty;
    try builder.finishAs(run_arena, store, &out.store, &permutation);
    try out.poly_net.resize(run_arena, permutation.items.len);
    const old = store.polyCount();
    for (out.poly_net.items, permutation.items) |*n, from| n.* = if (from < old) poly_net[from] else net_count + (from - old);
    try out.nets.buildInto(run_arena, out.poly_net.items, net_count + @as(u32, @intCast(fills.items.len)));
    return .{ .shapes = out, .fills = fills.items };
}
/// The nets of `fills` the deck ignores, ascending as `fills` is, in
/// `arena`: an extraction reads them as not drawn.
pub fn ignoredOf(arena: Allocator, fills: []const extract.fill.Fill) Allocator.Error![]const u32 {
    var out: std.ArrayList(u32) = .empty;
    for (fills) |f| if (f.treatment == .ignored) try out.append(arena, f.net);
    return out.items;
}
