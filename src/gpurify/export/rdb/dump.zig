//! The derived-layer dump (gap report F21). In: the input layout's bytes
//! (GDSII or OASIS), the flattened store with every derived layer
//! computed, and the deck's layer table. Out: the input layout with each derived layer added to its top
//! cell on a fresh stream pair `(first + k, 0)`, `first` one above every
//! layer number the layout or the deck uses, as disjoint rectangles; and
//! the name-to-pair map, one `L/D : name` line per layer (KLayout's
//! layer-map syntax). Cites: no Rust counterpart; the boxes go through the
//! layout editor's writer (`ingest.gds.edit.withBoxes`), in the input's
//! format; the caller picks the file's format (`gpurify.layout_file`).
//!
//! A derived layer that is not rectilinear is refused, naming it: its
//! rectangles would be a wrong shape, not an approximate one. A derived
//! edge layer has no area to write; the map lists it as a comment.
//!
//! Contents:
//! - `pub const Error`, `pub const Diagnostic = struct`, `pub const max_layer: u16`
//! - `pub fn firstFreeLayer(gpa: Allocator, gds: []const u8, layers: *const LayerTable, diag: *Diagnostic) Error!u16`
//! - `pub fn dumpLayers(gpa: Allocator, gds: []const u8, store: *const GeometryStore, layers: *const LayerTable, first: u16, diag: *Diagnostic) Error![]u8`
//! - `pub fn dumpLayersIn(gpa: Allocator, gds: []const u8, root: ?[]const u8, store: *const GeometryStore, layers: *const LayerTable, first: u16, diag: *Diagnostic) Error![]u8`
//! - `pub fn writeLayerMap(w: *Writer, layers: *const LayerTable, strings: *const StrTable, first: u16) Writer.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const GeometryStore = geom.GeometryStore;
const LayerId = geom.LayerId;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const gds_ = ingest.gds;
const StreamBox = gds_.edit.StreamBox;
const LayerTable = ingest.deck.LayerTable;

/// `NotRectilinear`, `Uncomputed` and `Invalid` name `diag.layer`;
/// `TooManyLayers` when the derived layers would pass `max_layer`.
pub const Error = Allocator.Error || gds_.Error || error{ NotRectilinear, Uncomputed, Invalid, TooManyLayers };

/// What a refused dump names.
pub const Diagnostic = struct {
    /// The derived layer refused.
    layer: LayerId = @fromBackingInt(0),
    gds: gds_.Diagnostic = .{},
};

/// The highest layer number written: GDSII's `LAYER` is a signed 2-byte
/// integer.
pub const max_layer: u16 = std.math.maxInt(i16);

/// One above every layer number in `gds` (shapes and texts) and in the
/// deck's drawn and ignored pairs: the first derived layer's number.
/// `TooManyLayers` when the derived layers would not fit below `max_layer`.
pub fn firstFreeLayer(gpa: Allocator, gds: []const u8, layers: *const LayerTable, diag: *Diagnostic) Error!u16 {
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var lib = try gds_.Library.parse(gpa, gds, &strings, &diag.gds);
    defer lib.deinit(gpa);
    var used: u32 = 0;
    for (lib.elems.items(.layer)) |l| used = @max(used, l);
    for (lib.texts.items(.layer)) |l| used = @max(used, l);
    for (layers.streams.items[0..layers.derived_start]) |s| used = @max(used, s[0]);
    for (layers.ignored.items) |s| used = @max(used, s[0]);
    const derived = layers.len() - layers.derived_start;
    if (used + derived > max_layer) return error.TooManyLayers;
    assert(used + 1 <= max_layer or derived == 0);
    return @intCast(used + 1);
}

/// `gds` with derived layer `k` (id `derived_start + k`) written as disjoint
/// rectangles on `(first + k, 0)` in its first root cell; the caller owns
/// the bytes. Asserts `first` leaves room for every derived layer.
pub fn dumpLayers(gpa: Allocator, gds: []const u8, store: *const GeometryStore, layers: *const LayerTable, first: u16, diag: *Diagnostic) Error![]u8 {
    return dumpLayersIn(gpa, gds, null, store, layers, first, diag);
}

/// `dumpLayers` into the root cell named `root` (null: the first), the
/// top cell a run checked of a layout with several (`--top`).
pub fn dumpLayersIn(gpa: Allocator, gds: []const u8, root: ?[]const u8, store: *const GeometryStore, layers: *const LayerTable, first: u16, diag: *Diagnostic) Error![]u8 {
    assert(@as(u32, first) + layers.len() - layers.derived_start <= max_layer + 1);
    assert(store.layerCount() == layers.len());
    var boxes: std.ArrayList(StreamBox) = .empty;
    defer boxes.deinit(gpa);
    var valid: geom.view.ValidatedLayer = .empty;
    defer valid.deinit(gpa);
    var rects: std.ArrayList(Bbox) = .empty;
    defer rects.deinit(gpa);
    var poly_start: std.ArrayList(u32) = .empty;
    defer poly_start.deinit(gpa);
    for (layers.derived_start..layers.len()) |i| {
        const layer: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
        if (layers.isEdges(layer)) continue;
        diag.layer = layer;
        if (store.isUncomputed(layer)) return error.Uncomputed;
        if (try geom.view.validateLayer(gpa, store, layer, .rectilinear, &valid)) |defect| return switch (defect) {
            .not_rectilinear => error.NotRectilinear,
            // else: a derived layer is valid by construction; anything else is the deriver's bug, refused rather than written
            else => error.Invalid,
        };
        try geom.rects.decomposeInto(gpa, &valid, &rects, &poly_start);
        const stream: [2]u16 = .{ first + @as(u16, @intCast(i - layers.derived_start)), 0 };
        try boxes.ensureUnusedCapacity(gpa, rects.items.len);
        for (rects.items) |box| boxes.appendAssumeCapacity(.{ .stream = stream, .box = box });
    }
    return gds_.edit.withBoxesIn(gpa, gds, root, boxes.items, &diag.gds);
}

/// The map: per derived layer in id order, `L/D : name`, or
/// `# name: an edge layer, not written` for an edge layer.
pub fn writeLayerMap(w: *Writer, layers: *const LayerTable, strings: *const StrTable, first: u16) Writer.Error!void {
    assert(layers.derived_start <= layers.len());
    assert(@as(u32, first) + layers.len() - layers.derived_start <= max_layer + 1);
    for (layers.derived_start..layers.len()) |i| {
        const layer: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
        const name = strings.resolve(layers.name(layer));
        if (layers.isEdges(layer)) {
            try w.print("# {s}: an edge layer, not written\n", .{name});
        } else {
            try w.print("{d}/0 : {s}\n", .{ first + (i - layers.derived_start), name });
        }
    }
}
