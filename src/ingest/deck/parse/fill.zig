//! The `fill` statement → one `FillSpec` row of the deck's edits (catalog
//! FLOW-007). Grammar and the refusals' codes:
//! docs/src/reference/deck/fill-and-enhance.md (Density fill). Every value
//! out of its range is refused where it is written, with its code: a
//! length (E3001), a density target (E3002), sizes that do not strictly
//! decrease (E3003), a `keep_by` layer off the `avoid` list (E3004), a
//! timing-aware key without the key it needs (E3005).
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
const keys = [_][]const u8{ "size", "space", "keep", "avoid", "keep_by", "stagger", "cover_density", "density_balance", "density_cmp", "critical", "critical_keep", "max_coupling" };
const key_list = "size, space, keep, avoid, keep_by, stagger, cover_density, density_balance, density_cmp, critical, critical_keep or max_coupling";

const Key = enum(u8) { size, space, keep, avoid, keep_by, stagger, cover_density, density_balance, density_cmp, critical, critical_keep, max_coupling };

comptime {
    for (keys, std.meta.fieldNames(Key)) |k, f| std.debug.assert(std.mem.eql(u8, k, f));
}

/// The values read so far, by key, and where each key was written.
const Reader = struct {
    /// `space`, `keep`, `stagger` and `critical_keep`, by `Key`.
    lengths: [keys.len]?Dbu = @splat(null),
    sizes: ?[]const Dbu = null,
    avoid: ?[]const []const u8 = null,
    keep_by: []const tables.FillKeep = &.{},
    /// `cover_density`, `density_balance`, `density_cmp`.
    fractions: [3]?f64 = @splat(null),
    critical: ?[]const u8 = null,
    max_coupling_af: ?f64 = null,
    seen: [keys.len]bool = @splat(false),
    spans: [keys.len]Span = @splat(.{ .start = 0, .end = 0 }),

    pub fn read(r: *Reader, q: *Parser, at: usize, key: []const u8) PErr!bool {
        const was = r.seen[at];
        r.seen[at] = true;
        const t = q.peek();
        r.spans[at] = .{ .start = t.start, .end = t.end };
        switch (@as(Key, @fromBackingInt(@intCast(at)))) {
            .size => r.sizes = try sizesOf(q, try q.value()),
            .space, .stagger, .critical_keep => {
                const v = try q.value();
                const len = try convert.length(q, v, key);
                // A space draws; a stagger or a critical keep may be zero only as stated.
                if (len < 0 or (at == @backingInt(Key.space) and len == 0)) return q.failCode(v.span(), .E3001, "{s} must be {s}", .{ key, if (at == @backingInt(Key.space)) "positive" else "zero or more" });
                r.lengths[at] = len;
            },
            .keep => {
                const v = try q.value();
                const len = try convert.length(q, v, key);
                // `keep` may be zero: fill may touch what it avoids.
                if (len < 0) return q.failCode(v.span(), .E3001, "keep must be zero or more", .{});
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
