//! ECO fill: the fill an earlier `gpurify fill` drew, found in an edited
//! layout and told apart from what the re-fill leaves. In: the layout's
//! GDSII bytes, its deck, and the fill the re-fill ends with. Out: the
//! layout without that fill (what the deck's rules and nets are read from),
//! and the elements to leave out and the boxes to add for the output,
//! every other byte as it was.
//!
//! The earlier fill is what the line could have drawn: in the top cell, on
//! its fill layer, a square of one of its sizes or a bar `link` by `space`,
//! and on its tie layer a `tie_size` square inside one of those. Every
//! other shape on those layers is the design's: it stays, and fill keeps
//! clear of it. How many such rectangles a fill layer holds is counted: a
//! deck whose sizes changed since the earlier run finds its old fill there.
//!
//! Contents:
//! - `pub const Old = struct { layer, cut, box }`, `pub const Found = struct { old, spans, foreign, base }`
//! - `pub fn isSquare(spec: *const FillSpec, b: Bbox) bool`
//! - `pub const Error`, `pub fn find(arena: Allocator, bytes: []const u8, top: ?[]const u8, deck: *const Deck, strings: *const StrTable, diag: *Diagnostic) Error!Found`
//! - `pub fn rewrite(arena: Allocator, bytes: []const u8, top: ?[]const u8, found: *const Found, layers: *const LayerTable, final: []const StreamBox, diag: *Diagnostic) ingest.gds.Error![]u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const Deck = ingest.deck.Deck;
const FillSpec = ingest.deck.FillSpec;
const LayerTable = ingest.deck.LayerTable;
const StreamBox = ingest.layout.StreamBox;
const Diagnostic = ingest.gds.Diagnostic;
const Near = @import("near.zig").Near;

/// One rectangle of the earlier fill: on fill layer `layer`, or a cut on
/// tie layer `layer`.
pub const Old = struct { layer: LayerId, cut: bool, box: Bbox };

/// The earlier fill in file order, each rectangle's bytes, and the layout
/// without any of it; per fill layer, in deck and mask order, how many
/// other rectangles the top cell draws on it.
pub const Found = struct { old: []const Old, spans: []const [2]usize, foreign: []const usize, base: []const u8 };

/// `EcoOasis`: the layout is OASIS, whose records take their fields from
/// the ones before them, so none can be left out with the rest unchanged.
/// `SharedFillLayer`: two lines draw on one layer, so neither's earlier
/// fill can be told from the other's.
pub const Error = error{ EcoOasis, SharedFillLayer } || ingest.gds.Error;

const Key = struct { stream: [2]u16, box: Bbox };

/// The earlier fill of `deck`'s `fill` lines in `bytes`.
pub fn find(arena: Allocator, bytes: []const u8, top: ?[]const u8, deck: *const Deck, strings: *const StrTable, diag: *Diagnostic) Error!Found {
    if (ingest.oasis.isOasis(bytes)) return error.EcoOasis;
    // Each fill layer and tie layer, once a fill layer.
    var fills: std.ArrayList(struct { layer: LayerId, tie: ?LayerId, spec: *const FillSpec }) = .empty;
    var streams: std.ArrayList([2]u16) = .empty;
    for (deck.edits.fill.items) |*spec| {
        const tie = if (spec.ground) |g| deck.layers.id(strings, g.tie).? else null;
        const names = if (spec.masks.len == 0) &[_]ingest.deck.FillMask{.{ .layer = "", .fill = spec.layer }} else spec.masks;
        for (names) |m| {
            const layer = deck.layers.id(strings, m.fill).?; // the deck checked them
            for (fills.items) |f| if (f.layer == layer) return error.SharedFillLayer;
            try fills.append(arena, .{ .layer = layer, .tie = tie, .spec = spec });
            try streams.append(arena, deck.layers.streamOf(layer));
        }
        if (tie) |t| try streams.append(arena, deck.layers.streamOf(t));
    }
    var placed: std.ArrayList(ingest.layout.Placed) = .empty;
    try ingest.layout.boxesOnInto(arena, bytes, top, streams.items, &placed, diag);

    var extent = Bbox.empty;
    for (placed.items) |p| extent = extent.merge(p.drawn.box);
    const side = if (placed.items.len == 0) 1 else @max(placed.items[0].drawn.box.width(), 1);
    const foreign = try arena.alloc(usize, fills.items.len);
    @memset(foreign, 0);
    // The fill's own rectangles, tagged with their fill layer's row.
    var drawn: Near = .of(extent, side);
    for (placed.items) |p| for (fills.items, 0..) |f, i| {
        const b = p.drawn.box;
        if (b.width() == 0 or b.height() == 0) continue;
        if (!std.meta.eql(p.drawn.stream, deck.layers.streamOf(f.layer))) continue;
        if (isSquare(f.spec, b) or isLink(f.spec, b)) try drawn.add(arena, b, @intCast(i)) else foreign[i] += 1;
    };
    var old: std.ArrayList(Old) = .empty;
    var spans: std.ArrayList([2]usize) = .empty;
    for (placed.items) |p| {
        const b = p.drawn.box;
        if (b.width() == 0 or b.height() == 0) continue;
        const row: Old = for (fills.items, 0..) |f, i| {
            if (std.meta.eql(p.drawn.stream, deck.layers.streamOf(f.layer)) and (isSquare(f.spec, b) or isLink(f.spec, b))) break .{ .layer = f.layer, .cut = false, .box = b };
            const t = f.tie orelse continue;
            if (!std.meta.eql(p.drawn.stream, deck.layers.streamOf(t))) continue;
            if (b.width() != f.spec.ground.?.size or b.height() != b.width()) continue;
            const inside = for (try drawn.within(arena, b)) |k| {
                const o = drawn.boxes.items[k];
                if (drawn.tags.items[k] == i and o.xlo <= b.xlo and o.ylo <= b.ylo and b.xhi <= o.xhi and b.yhi <= o.yhi) break true;
            } else false;
            if (inside) break .{ .layer = t, .cut = true, .box = b };
        } else continue;
        try old.append(arena, row);
        try spans.append(arena, p.span);
    }
    return .{ .old = old.items, .spans = spans.items, .foreign = foreign, .base = try ingest.layout.withoutSpans(arena, bytes, spans.items) };
}

/// `bytes` with the earlier fill brought to `final`: a rectangle in both
/// keeps its bytes, one only in the earlier fill is left out, one only in
/// `final` is added; a rectangle drawn twice keeps one.
pub fn rewrite(arena: Allocator, bytes: []const u8, top: ?[]const u8, found: *const Found, layers: *const LayerTable, final: []const StreamBox, diag: *Diagnostic) ingest.gds.Error![]u8 {
    assert(found.old.len == found.spans.len);
    var wanted: std.AutoHashMapUnmanaged(Key, void) = .empty;
    for (final) |f| try wanted.put(arena, .{ .stream = f.stream, .box = f.box }, {});
    var out: std.ArrayList([2]usize) = .empty;
    for (found.old, found.spans) |o, span| {
        if (!wanted.remove(.{ .stream = layers.streamOf(o.layer), .box = o.box })) try out.append(arena, span);
    }
    var added: std.ArrayList(StreamBox) = .empty;
    for (final) |f| if (wanted.contains(.{ .stream = f.stream, .box = f.box })) try added.append(arena, f);
    return ingest.layout.withBoxesIn(arena, try ingest.layout.withoutSpans(arena, bytes, out.items), top, added.items, diag);
}

/// Whether `b` is a square of one of the line's sizes.
pub fn isSquare(spec: *const FillSpec, b: Bbox) bool {
    return b.width() == b.height() and std.mem.indexOfScalar(geom.Dbu, spec.sizes, b.width()) != null;
}

// ---- private ----

/// Whether `b` is a bar the line ties a square to its neighbour with.
fn isLink(spec: *const FillSpec, b: Bbox) bool {
    const g = spec.ground orelse return false;
    const wide = g.link orelse return false;
    return (b.width() == wide and b.height() == spec.space) or (b.width() == spec.space and b.height() == wide);
}
