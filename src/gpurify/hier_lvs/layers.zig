//! Which drawn layers a hierarchical extraction may join across a cell
//! boundary, and which force a placement to be expanded. In: the deck's
//! layers, connectivity and devices. Out: `Rules`, and `flatReason`, the
//! deck statement that reads context across cells so the whole run
//! compares flat.
//!
//! A drawn layer is sensitive when a derived layer or a device reads it:
//! what the deck computes from it depends on every shape near it, so a
//! cell's own shapes and a child's on sensitive layers never meet in one
//! cell's extraction; the placement is expanded instead. Two drawn layers
//! relate when a net can pass between them: one conductor, or a via cut
//! and a layer it joins, each through the derived layers it feeds. A
//! child's shape on a related layer that is not sensitive is brought into
//! the parent's extraction, its child net attached.
//!
//! Contents:
//! - `pub const Rules = struct`, `Rules.of(arena: Allocator, deck: *const Deck) Allocator.Error!Rules`,
//!   `Rules.decide(r: *const Rules, own: LayerId, other: LayerId, other_only: bool) Class`,
//!   `Rules.maskOf(r: *const Rules, a: LayerId) []const bool`, `Rules.endsOf(r: *const Rules, cut: LayerId) []const bool`
//! - `pub const Class = enum { none, connect, expand }`
//! - `pub fn flatReason(deck: *const Deck) ?[]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const ingest = @import("ingest");
const Deck = ingest.deck.Deck;
const LayerTable = ingest.deck.LayerTable;

/// What two shapes on drawn layers, touching across a cell boundary, ask of
/// the extraction.
pub const Class = enum(u8) { none, connect, expand };

/// The deck's layers sorted for hierarchical extraction (module doc).
/// Square tables are row-major over the drawn layers.
pub const Rules = struct {
    drawn: u16,
    sensitive: []const bool,
    related: []const bool,
    /// Row `a`: the layers `decide` can answer other than `none` for with
    /// `a`; `any`: the layers some row holds.
    mask: []const bool,
    any: []const bool,
    /// Per drawn layer, whether it is a via cut; `cut_open`: a cut one of
    /// whose ends is sensitive or derived, so it cannot be brought in with
    /// its ends; row `cut` of `cut_ends`: the drawn ends it joins.
    is_cut: []const bool,
    cut_open: []const bool,
    cut_ends: []const bool,
    /// The farthest a derived layer reaches past the shapes it is made
    /// from: two sensitive shapes this close may meet.
    halo: Dbu,

    /// The tables for `deck`.
    pub fn of(arena: Allocator, deck: *const Deck) Allocator.Error!Rules {
        const t = &deck.layers;
        const drawn = t.derived_start;
        const n: usize = t.len();
        // reach[x * n + y]: drawn layer x feeds layer y (itself included).
        const reach = try arena.alloc(bool, @as(usize, drawn) * n);
        @memset(reach, false);
        for (0..drawn) |x| reach[x * n + x] = true;
        for (drawn..n) |y| {
            for (t.operands(@fromBackingInt(@intCast(y)))) |o| {
                for (0..drawn) |x| reach[x * n + y] = reach[x * n + y] or reach[x * n + @backingInt(o)];
            }
        }
        const sensitive = try arena.alloc(bool, drawn);
        for (sensitive, 0..) |*s, x| {
            s.* = false;
            for (drawn..n) |y| s.* = s.* or reach[x * n + y];
        }
        const dev = &deck.devices;
        var device_layers: std.ArrayList(LayerId) = .empty;
        try device_layers.appendSlice(arena, dev.marker);
        try device_layers.appendSlice(arena, dev.terminal);
        for (dev.fins) |f| if (f) |l| try device_layers.append(arena, l);
        for (device_layers.items) |l| {
            for (0..drawn) |x| sensitive[x] = sensitive[x] or reach[x * n + @backingInt(l)];
        }
        const related = try arena.alloc(bool, @as(usize, drawn) * drawn);
        for (0..drawn) |a| for (0..drawn) |b| {
            related[a * drawn + b] = relates(deck, reach, n, @intCast(a), @intCast(b));
        };
        const mask = try arena.alloc(bool, @as(usize, drawn) * drawn);
        const any = try arena.alloc(bool, drawn);
        @memset(any, false);
        for (0..drawn) |a| for (0..drawn) |b| {
            const m = (sensitive[a] and sensitive[b]) or related[a * drawn + b];
            mask[a * drawn + b] = m;
            any[a] = any[a] or m;
        };
        const is_cut = try arena.alloc(bool, drawn);
        const cut_open = try arena.alloc(bool, drawn);
        const cut_ends = try arena.alloc(bool, @as(usize, drawn) * drawn);
        @memset(is_cut, false);
        @memset(cut_open, false);
        @memset(cut_ends, false);
        for (deck.connectivity.via_cut, deck.connectivity.via_connects) |cut, ends| {
            const k: usize = @backingInt(cut);
            if (k >= drawn) continue;
            is_cut[k] = true;
            for (ends) |e| {
                const j: usize = @backingInt(e);
                if (j >= drawn or sensitive[j]) cut_open[k] = true else cut_ends[k * drawn + j] = true;
            }
        }
        return .{
            .drawn = drawn,
            .sensitive = sensitive,
            .related = related,
            .mask = mask,
            .any = any,
            .is_cut = is_cut,
            .cut_open = cut_open,
            .cut_ends = cut_ends,
            .halo = haloOf(t),
        };
    }

    /// What a shape on `own` meeting a shape on `other` asks: `expand` when
    /// both are sensitive, or they relate and a sensitive one would have to
    /// be brought in (`other` alone when `other_only`: the parent's own
    /// shape stays where it is); `connect` when they relate otherwise.
    pub fn decide(r: *const Rules, own: LayerId, other: LayerId, other_only: bool) Class {
        const a = @backingInt(own);
        const b = @backingInt(other);
        assert(a < r.drawn and b < r.drawn);
        if (r.sensitive[a] and r.sensitive[b]) return .expand;
        if (!r.related[@as(usize, a) * r.drawn + b]) return .none;
        const moved = r.sensitive[b] or (!other_only and r.sensitive[a]);
        return if (moved) .expand else .connect;
    }

    /// The drawn layers cut `cut` joins. Asserts it is a cut.
    pub fn endsOf(r: *const Rules, cut: LayerId) []const bool {
        const i: usize = @backingInt(cut);
        assert(r.is_cut[i]);
        return r.cut_ends[i * r.drawn ..][0..r.drawn];
    }

    /// The layers `decide` can answer other than `none` for with `a`.
    pub fn maskOf(r: *const Rules, a: LayerId) []const bool {
        const i: usize = @backingInt(a);
        assert(i < r.drawn);
        return r.mask[i * r.drawn ..][0..r.drawn];
    }
};

/// The deck statement whose meaning reads context across cells, so a
/// hierarchical comparison would differ from the flat one: the whole run
/// then compares flat. Null when none does.
pub fn flatReason(deck: *const Deck) ?[]const u8 {
    if (deck.connectivity.global.len != 0) return "the deck states a global layer, one net across every cell";
    if (deck.connectivity.soft_cut.len != 0) return "`connect soft_via` decides each lower piece's net across every cell";
    if (deck.lvs.lde.len != 0) return "`lvs lde` measures a device's surroundings across cells";
    if (deck.lvs.blackbox.len != 0) return "`lvs blackbox` keeps placements whole in the flat comparison";
    if (deck.layout.text_depth != .top) return "`layout text_depth` places texts below the top";
    if (!deck.layout.text.isPlain()) return "`layout text_cut`, `text_replace` or `text_numeric` rewrites texts as the flat load reads them";
    for (deck.layers.derived_ops.items) |op| switch (op) {
        .with_text, .texts_outside => return "a derived layer reads texts placed across cells",
        .in_cells => return "a derived layer selects shapes by the cells above them",
        .placements => return "`placements(..)` boxes whole placements across cells",
        .extent => return "`extent()` reads the whole layout's extent, not one cell's",
        else => {},
    };
    return null;
}

// ---- private ----

/// Whether a net can pass between drawn layers `a` and `b` (module doc).
fn relates(deck: *const Deck, reach: []const bool, n: usize, a: u16, b: u16) bool {
    const c = &deck.connectivity;
    for (c.conductors) |l| {
        if (reach[@as(usize, a) * n + @backingInt(l)] and reach[@as(usize, b) * n + @backingInt(l)]) return true;
    }
    for (c.via_cut, c.via_connects) |cut, pair| for (pair) |l| {
        const cut_l: usize = @backingInt(cut);
        const end: usize = @backingInt(l);
        if (reach[@as(usize, a) * n + cut_l] and reach[@as(usize, b) * n + end]) return true;
        if (reach[@as(usize, b) * n + cut_l] and reach[@as(usize, a) * n + end]) return true;
    };
    for (c.label_layer, c.label_names) |label, named| {
        if (a == @backingInt(label) and reach[@as(usize, b) * n + @backingInt(named)]) return true;
        if (b == @backingInt(label) and reach[@as(usize, a) * n + @backingInt(named)]) return true;
    }
    return false;
}

/// The sum of every growth a derived layer applies: no chain reaches past it.
fn haloOf(t: *const LayerTable) Dbu {
    var halo: Dbu = 0;
    for (t.derived_ops.items) |op| halo += switch (op) {
        .sized => |s| @max(s.dx, s.dy, 0),
        .gaps => |below| below,
        .corners => |half| half,
        .extended => |e| @max(e.begin, e.end, e.outside, e.inside, 0),
        .decompose => |m| m.reach(),
        else => 0,
    };
    assert(halo >= 0);
    return halo;
}

// ---- tests ----

test "a metal over a child's contact connects, a contact over its diffusion expands" {
    // Oracle: hand-worked from the module doc on a two-transistor deck:
    // `diff` and `poly` feed the gate and the active area (sensitive);
    // `met1` joins `cont`, which joins the derived active area.
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: geom.StrTable = .empty;
    const text =
        \\grid 1nm
        \\layer diff = gds(1, 0)
        \\layer poly = gds(2, 0)
        \\layer cont = gds(8, 0)
        \\layer met1 = gds(10, 0)
        \\layer met2 = gds(12, 0)
        \\layer via1 = gds(11, 0)
        \\layer diff_active = diff not poly
        \\layer gate = poly and diff
        \\connect conductors [diff_active, poly, met1, met2]
        \\connect via cont [diff_active, met1]
        \\connect via cont [poly, met1]
        \\connect via via1 [met1, met2]
        \\device mos gate model "nmos" terminals [poly, diff_active, diff_active]
        \\
    ;
    var diag: ingest.deck.Diag = .{};
    const deck = try ingest.deck.parseDeck(arena, arena, text, try .init(1000), &strings, &diag);
    const r = try Rules.of(arena, &deck);
    const id = struct {
        fn of(d: *const Deck, s: *const geom.StrTable, name: []const u8) LayerId {
            return d.layers.id(s, name).?;
        }
    };
    const diff = id.of(&deck, &strings, "diff");
    const cont = id.of(&deck, &strings, "cont");
    const met1 = id.of(&deck, &strings, "met1");
    const met2 = id.of(&deck, &strings, "met2");
    try std.testing.expectEqual(Class.connect, r.decide(met1, cont, true));
    try std.testing.expectEqual(Class.connect, r.decide(met1, met1, true));
    try std.testing.expectEqual(Class.expand, r.decide(cont, diff, true));
    try std.testing.expectEqual(Class.expand, r.decide(diff, diff, true));
    try std.testing.expectEqual(Class.none, r.decide(met2, cont, true));
    try std.testing.expectEqual(Class.none, r.decide(met1, diff, true));
    try std.testing.expectEqual(@as(Dbu, 0), r.halo);
    // A contact's lower end is derived: it cannot come in without it.
    try std.testing.expect(r.cut_open[@backingInt(cont)]);
    try std.testing.expect(!r.cut_open[@backingInt(id.of(&deck, &strings, "via1"))]);
}

test "the halo adds the growth of every derived layer, a gap's distance too" {
    // Oracle: by hand: a layer grown by 10, the gaps under 50 of it and,
    // from a second layer, those under 7 reach at most 67 past a drawn box.
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: geom.StrTable = .empty;
    const text =
        \\grid 1nm
        \\layer a = gds(1, 0)
        \\layer b = gds(2, 0)
        \\layer between = a.sized(10nm).gaps(< 50nm)
        \\layer beside = a.gaps(b, < 7nm)
        \\
    ;
    var diag: ingest.deck.Diag = .{};
    const deck = try ingest.deck.parseDeck(arena, arena, text, try .init(1000), &strings, &diag);
    try std.testing.expectEqual(@as(Dbu, 67), haloOf(&deck.layers));
}
