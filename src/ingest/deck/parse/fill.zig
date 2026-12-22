//! The `fill` statement → one `FillSpec` row of the deck's edits (catalog
//! FLOW-007). Grammar and the refusals' codes:
//! docs/src/reference/deck/fill-and-enhance.md (Density fill). Every value
//! out of its range is refused where it is written, with its code: a
//! length (E3001), a density target (E3002), sizes that do not strictly
//! decrease (E3003), a `keep_by` layer off the `avoid` list (E3004), a
//! timing-aware key without the key it needs (E3005), a `masks` list that
//! is none (E3007), a grounded-fill key without the keys it needs or a cut
//! no square holds (E3008).
//!
//! Contents:
//! - `pub fn fill(p: *Parser) PErr!void`
//! - `Reader.read`, the `keyed` callback

const std = @import("std");
const geom = @import("geom");
const Dbu = geom.Dbu;
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const Span = parser.Span;
const Val = parser.Val;
const tables = @import("../tables.zig");
const convert = @import("../convert.zig");

/// The keys of a `fill` line, in the order `Reader` indexes them.
const keys = [_][]const u8{ "size", "space", "keep", "avoid", "keep_by", "stagger", "cover_density", "density_balance", "density_cmp", "critical", "critical_keep", "max_coupling", "masks", "mask_space", "ground", "tie", "tie_size", "tie_enclosure", "tie_space", "link" };
const key_list = "size, space, keep, avoid, keep_by, stagger, cover_density, density_balance, density_cmp, critical, critical_keep, max_coupling, masks, mask_space, ground, tie, tie_size, tie_enclosure, tie_space or link";

/// The most masks of a line: past quadruple patterning and its cut masks.
const max_masks = 8;

const Key = enum(u8) { size, space, keep, avoid, keep_by, stagger, cover_density, density_balance, density_cmp, critical, critical_keep, max_coupling, masks, mask_space, ground, tie, tie_size, tie_enclosure, tie_space, link };

comptime {
    for (keys, std.meta.fieldNames(Key)) |k, f| std.debug.assert(std.mem.eql(u8, k, f));
}

/// The values read so far, by key, and where each key was written.
const Reader = struct {
    /// Every length but `size`, by `Key`.
    lengths: [keys.len]?Dbu = @splat(null),
    sizes: ?[]const Dbu = null,
    avoid: ?[]const []const u8 = null,
    keep_by: []const tables.FillKeep = &.{},
    /// `cover_density`, `density_balance`, `density_cmp`.
    fractions: [3]?f64 = @splat(null),
    critical: ?[]const u8 = null,
    max_coupling_af: ?f64 = null,
    masks: []const tables.FillMask = &.{},
    ground: ?[]const u8 = null,
    tie: ?[]const u8 = null,
    seen: [keys.len]bool = @splat(false),
    spans: [keys.len]Span = @splat(.{ .start = 0, .end = 0 }),

    pub fn read(r: *Reader, q: *Parser, at: usize, key: []const u8) PErr!bool {
        const was = r.seen[at];
        r.seen[at] = true;
        const t = q.peek();
        r.spans[at] = .{ .start = t.start, .end = t.end };
        switch (@as(Key, @fromBackingInt(@intCast(at)))) {
            .size => r.sizes = try sizesOf(q, try q.value()),
            .space, .mask_space, .tie_size, .tie_space, .link => {
                const v = try q.value();
                const len = try convert.length(q, v, key);
                if (len <= 0) return q.failCode(v.span(), .E3001, "{s} must be positive", .{key});
                r.lengths[at] = len;
            },
            // `keep` may be zero: fill may touch what it avoids.
            .keep, .stagger, .critical_keep, .tie_enclosure => {
                const v = try q.value();
                const len = try convert.length(q, v, key);
                if (len < 0) return q.failCode(v.span(), .E3001, "{s} must be zero or more", .{key});
                r.lengths[at] = len;
            },
            .avoid => r.avoid = try q.layerList(),
            .keep_by => r.keep_by = try keepByOf(q, try q.value()),
            .cover_density, .density_balance, .density_cmp => {
                const v = try q.value();
                const f = try convert.physical(q, v, .fraction, key);
                const cover = at == @backingInt(Key.cover_density);
                // A cover target may be the whole window; a bound of 1 bounds nothing.
                const fits = f > 0 and (if (cover) f <= 1 else f < 1);
                if (!fits) return q.failCode(v.span(), .E3002, "{s} must be {s}, got {s}", .{ key, if (cover) "above 0 and at most 1" else "above 0 and below 1", try v.shown(q.scratch) });
                r.fractions[at - @backingInt(Key.cover_density)] = f;
            },
            .critical => {
                const pattern = try q.quoted("a net name pattern in quotes");
                if (pattern.len == 0) return q.failCode(r.spans[at], .E3005, "an empty pattern matches no net", .{});
                r.critical = pattern;
            },
            .max_coupling => {
                const v = try q.value();
                const af = try convert.physical(q, v, .capacitance, key);
                if (!(af > 0 and std.math.isFinite(af))) return q.failCode(v.span(), .E3005, "max_coupling must be positive, got {s}", .{try v.shown(q.scratch)});
                r.max_coupling_af = af;
            },
            .masks => r.masks = try masksOf(q, try q.value()),
            .ground => {
                const pattern = try q.quoted("a net name pattern in quotes");
                if (pattern.len == 0) return q.failCode(r.spans[at], .E3008, "an empty pattern matches no net", .{});
                r.ground = pattern;
            },
            .tie => r.tie = try q.layerWord(),
        }
        return !was;
    }

    // ---- private ----

    fn span(r: *const Reader, k: Key) Span {
        return r.spans[@backingInt(k)];
    }
};

/// `fill <layer> for <layer> size <l>|[<l>, ..] space <l> keep <l> avoid
/// [..]` and the optional keys, each at most once, in any order.
pub fn fill(p: *Parser) PErr!void {
    const on = try p.layerWord();
    _ = try p.expect("for");
    const density = try p.layerWord();
    var r: Reader = .{};
    try p.keyed("fill", &keys, key_list, key_list, &r);
    if (r.sizes == null or r.lengths[@backingInt(Key.space)] == null or r.lengths[@backingInt(Key.keep)] == null or r.avoid == null) {
        return p.failTok(p.peek(), "fill states size, space, keep and avoid", .{});
    }
    const sizes = r.sizes.?;
    const space = r.lengths[@backingInt(Key.space)].?;
    const keep = r.lengths[@backingInt(Key.keep)].?;
    const avoid = r.avoid.?;
    // A stagger is less than every pitch: the smallest size's.
    const stagger = r.lengths[@backingInt(Key.stagger)] orelse 0;
    const pitch = sizes[sizes.len - 1] + space;
    if (stagger >= pitch) return p.failCode(r.span(.stagger), .E3001, "stagger must be less than the smallest pitch, {d} database units (size plus space)", .{pitch});
    for (r.keep_by, 0..) |k, at| {
        for (avoid) |a| {
            if (std.mem.eql(u8, a, k.layer)) break;
        } else return p.failCode(r.span(.keep_by), .E3004, "keep_by names {s}, which is not on the avoid list", .{k.layer});
        for (r.keep_by[0..at]) |e| if (std.mem.eql(u8, e.layer, k.layer)) return p.failCode(r.span(.keep_by), .E3004, "keep_by names {s} twice", .{k.layer});
    }
    const critical = try criticalOf(p, &r, keep);
    const mask_space = try maskSpaceOf(p, &r, on);
    const ground = try groundOf(p, &r, sizes);
    try p.out.edits.fill.append(p.arena, .{
        .layer = on,
        .density = density,
        .sizes = sizes,
        .space = space,
        .keep = keep,
        .avoid = avoid,
        .keep_by = r.keep_by,
        .stagger = stagger,
        .cover_density = r.fractions[0],
        .density_balance = r.fractions[1],
        .density_cmp = r.fractions[2],
        .critical = critical,
        .masks = r.masks,
        .mask_space = mask_space,
        .ground = ground,
    });
}

// ---- private ----

/// `size <len>` or `size [<len>, ..]`: positive (E3001), strictly
/// decreasing (E3003).
fn sizesOf(p: *Parser, v: Val) PErr![]const Dbu {
    const items: []const Val = if (v == .list) v.list.items else &.{v};
    if (items.len == 0) return p.failCode(v.span(), .E3003, "size states no length", .{});
    const out = try p.arena.alloc(Dbu, items.len);
    for (items, out, 0..) |item, *o, at| {
        o.* = try convert.length(p, item, "size");
        if (o.* <= 0) return p.failCode(item.span(), .E3001, "size must be positive", .{});
        if (at > 0 and o.* >= out[at - 1]) return p.failCode(item.span(), .E3003, "sizes are drawn largest first: each is less than the one before it", .{});
    }
    return out;
}

/// `keep_by [(layer, len), ..]`, each keep zero or more (E3001).
fn keepByOf(p: *Parser, v: Val) PErr![]const tables.FillKeep {
    if (v != .list) return p.fail(v.span(), "keep_by needs a list of (layer, length) pairs, got {s}", .{try v.shown(p.scratch)});
    const out = try p.arena.alloc(tables.FillKeep, v.list.items.len);
    for (v.list.items, out) |item, *o| {
        if (item != .tuple or item.tuple.items.len != 2) return p.fail(item.span(), "keep_by needs (layer, length), got {s}", .{try item.shown(p.scratch)});
        const len = try convert.length(p, item.tuple.items[1], "keep_by");
        if (len < 0) return p.failCode(item.tuple.items[1].span(), .E3001, "a keep_by length must be zero or more", .{});
        o.* = .{ .layer = try p.layerName(item.tuple.items[0]), .keep = len };
    }
    return out;
}

/// The timing-aware keys: `critical` needs `critical_keep`, at least the
/// line's `keep` (E3001), and neither `critical_keep` nor `max_coupling`
/// stands without `critical` (E3005).
fn criticalOf(p: *Parser, r: *const Reader, keep: Dbu) PErr!?tables.FillCritical {
    const critical_keep = r.lengths[@backingInt(Key.critical_keep)];
    const pattern = r.critical orelse {
        if (r.seen[@backingInt(Key.critical_keep)]) return p.failCode(r.span(.critical_keep), .E3005, "critical_keep needs critical \"<net pattern>\"", .{});
        if (r.seen[@backingInt(Key.max_coupling)]) return p.failCode(r.span(.max_coupling), .E3005, "max_coupling needs critical \"<net pattern>\"", .{});
        return null;
    };
    const larger = critical_keep orelse return p.failCode(r.span(.critical), .E3005, "critical needs critical_keep, the keep-out from the critical nets", .{});
    if (larger < keep) return p.failCode(r.span(.critical_keep), .E3001, "critical_keep must be at least keep, {d} database units", .{keep});
    return .{ .net = pattern, .keep = larger, .max_coupling_af = r.max_coupling_af };
}

/// `masks [(<mask layer>, <fill layer>), ..]`: two masks or more, each
/// layer once (E3007).
fn masksOf(p: *Parser, v: Val) PErr![]const tables.FillMask {
    if (v != .list) return p.fail(v.span(), "masks needs a list of (mask layer, fill layer) pairs, got {s}", .{try v.shown(p.scratch)});
    if (v.list.items.len < 2) return p.failCode(v.span(), .E3007, "masks needs two masks or more: fill on one mask is a line without `masks`", .{});
    if (v.list.items.len > max_masks) return p.failCode(v.span(), .E3007, "masks names at most {d} masks", .{max_masks});
    const out = try p.arena.alloc(tables.FillMask, v.list.items.len);
    for (v.list.items, out, 0..) |item, *o, at| {
        if (item != .tuple or item.tuple.items.len != 2) return p.fail(item.span(), "masks needs (mask layer, fill layer), got {s}", .{try item.shown(p.scratch)});
        o.* = .{ .layer = try p.layerName(item.tuple.items[0]), .fill = try p.layerName(item.tuple.items[1]) };
        for (out[0..at]) |e| if (std.mem.eql(u8, e.layer, o.layer) or std.mem.eql(u8, e.fill, o.fill)) return p.failCode(item.span(), .E3007, "two masks share a layer: each has its own shapes and its own fill layer", .{});
    }
    return out;
}

/// `mask_space` with `masks` and never one alone; the first mask's fill
/// layer is the line's (E3007).
fn maskSpaceOf(p: *Parser, r: *const Reader, on: []const u8) PErr!Dbu {
    const space = r.lengths[@backingInt(Key.mask_space)];
    if (r.masks.len == 0) {
        if (space != null) return p.failCode(r.span(.mask_space), .E3007, "mask_space needs masks [(<mask layer>, <fill layer>), ..]", .{});
        return 0;
    }
    if (!std.mem.eql(u8, r.masks[0].fill, on)) return p.failCode(r.span(.masks), .E3007, "the first mask's fill layer is {s}, and the line fills {s}", .{ r.masks[0].fill, on });
    return space orelse p.failCode(r.span(.masks), .E3007, "masks needs mask_space, the least distance between two shapes of one mask", .{});
}

/// The grounded-fill keys: `ground` needs the cut its ties are drawn with
/// (E3008), which the largest square holds with its enclosure; a link is no
/// wider than the smallest square; no tie key stands without `ground`.
fn groundOf(p: *Parser, r: *const Reader, sizes: []const Dbu) PErr!?tables.FillGround {
    const net = r.ground orelse {
        for ([_]Key{ .tie, .tie_size, .tie_enclosure, .tie_space, .link }) |k| if (r.seen[@backingInt(k)]) return p.failCode(r.span(k), .E3008, "{t} needs ground \"<net pattern>\"", .{k});
        return null;
    };
    const tie = r.tie orelse return p.failCode(r.span(.ground), .E3008, "ground needs tie <cut layer>: the line names no via to tie the fill to the net with", .{});
    for ([_]Key{ .tie_size, .tie_enclosure, .tie_space }) |k| if (!r.seen[@backingInt(k)]) return p.failCode(r.span(.tie), .E3008, "tie needs {t}", .{k});
    const size = r.lengths[@backingInt(Key.tie_size)].?;
    const enclosure = r.lengths[@backingInt(Key.tie_enclosure)].?;
    if (size + 2 * enclosure > sizes[0]) return p.failCode(r.span(.tie_size), .E3008, "a cut and its enclosure, {d} database units, do not fit the largest square, {d}", .{ size + 2 * enclosure, sizes[0] });
    const link = r.lengths[@backingInt(Key.link)];
    if (link) |w| if (w > sizes[sizes.len - 1]) return p.failCode(r.span(.link), .E3008, "a link is no wider than the smallest square, {d} database units", .{sizes[sizes.len - 1]});
    return .{ .net = net, .tie = tie, .size = size, .enclosure = enclosure, .space = r.lengths[@backingInt(Key.tie_space)].?, .link = link };
}
