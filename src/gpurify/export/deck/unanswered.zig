//! Which rules a layer's answers leave out: a compiled deck → per layer,
//! the rules that constrain it and that no answer of answers.zig reflects,
//! so that a reader of the dump never takes a missing value for a missing
//! rule. A rule constrains the layers it is written on and every layer
//! those are derived from, at any depth; `extent()` and `placements(..)`
//! end the walk, since they read where the drawing lies and no layer's
//! shapes. No spec clause: the format is GPurify's own.
//!
//! Contents:
//! - `pub const Unanswered = struct`, `Unanswered.of(u, layer: LayerId) []const u32`, `Unanswered.deinit`
//! - `pub fn collect(gpa: Allocator, cd: *const CompiledDeck, strings: *const StrTable) Allocator.Error!Unanswered`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const StrTable = geom.StrTable;
const check = @import("check");
const query = check.deck.query;
const Rows = check.deck.region.Rows;
const CompiledDeck = check.deck.CompiledDeck;

/// The rules no answer reflects, by layer.
pub const Unanswered = struct {
    /// Layer `l`'s rules are `rule[start[l]..start[l + 1]]`.
    start: []const u32,
    /// Rows of the deck's rule table, ascending within a layer.
    rule: []const u32,

    pub fn of(u: Unanswered, layer: LayerId) []const u32 {
        return u.rule[u.start[@backingInt(layer)]..u.start[@backingInt(layer) + 1]];
    }

    pub fn deinit(u: Unanswered, gpa: Allocator) void {
        gpa.free(u.start);
        gpa.free(u.rule);
    }
};

/// Walks every rule of `cd` down to the layers it reads. Owned by the caller.
pub fn collect(gpa: Allocator, cd: *const CompiledDeck, strings: *const StrTable) Allocator.Error!Unanswered {
    const t = cd.deck.rules;
    const n = cd.deck.layers.len();
    // The rule that last reached each layer: a layer is taken once a rule.
    const reached = try gpa.alloc(u32, n);
    defer gpa.free(reached);
    @memset(reached, std.math.maxInt(u32));
    var stack: std.ArrayList(LayerId) = .empty;
    defer stack.deinit(gpa);
    var found: std.ArrayList([2]u32) = .empty;
    defer found.deinit(gpa);
    const start = try gpa.alloc(u32, n + 1);
    errdefer gpa.free(start);
    @memset(start, 0);

    var drc_row: u32 = 0;
    for (t.spec, 0..) |spec, i| {
        const named = t.layersOf(spec);
        const kind = check.drc.kinds.byName(strings.resolve(spec.kind));
        defer drc_row += @intFromBool(kind != null);
        assert(kind == null or cd.drc.id.items[drc_row] == spec.id);
        stack.clearRetainingCapacity();
        try stack.appendSlice(gpa, named);
        // Bounded: a layer's operands are pushed once a rule.
        while (stack.pop()) |l| {
            const at = @backingInt(l);
            if (reached[at] == i) continue;
            reached[at] = @intCast(i);
            if (cd.deck.layers.op(l)) |op| if (op != .extent and op != .placements) try stack.appendSlice(gpa, cd.deck.layers.operands(l));
            if (if (kind != null) drcAnswers(cd, drc_row, l) else try ercAnswers(gpa, cd, spec.id, l)) continue;
            try found.append(gpa, .{ at, @intCast(i) });
            start[at + 1] += 1;
        }
    }
    for (start[1..], start[0..n]) |*end, before| end.* += before;
    const rule = try gpa.alloc(u32, found.items.len);
    const next = reached;
    @memcpy(next, start[0..n]);
    for (found.items) |f| {
        rule[next[f[0]]] = f[1];
        next[f[0]] += 1;
    }
    return .{ .start = start, .rule = rule };
}

// ---- private ----

/// Whether an answer about `l`, its own or a pair's, reads DRC rule `row`:
/// a limit, a spacing or an enclosure on `l` or on a region that speaks for
/// it (check's region.zig), any other kind on `l` itself.
fn drcAnswers(cd: *const CompiledDeck, row: u32, l: LayerId) bool {
    const rs = &cd.drc;
    const at = rs.order.items[row].row;
    return switch (rs.get(row)) {
        inline .min_width, .min_area, .min_enclosed_area, .min_step, .aspect_ratio, .total_area, .min_spacing, .wide_dependent_spacing, .attached_wide_spacing, .prl_spacing, .eol_spacing, .spacing_table => |_, k| Rows.of(cd, rs.table(k).items(.layer), null, l).speaks(at),
        inline .min_enclosure, .asymmetric_enclosure, .adjacent_enclosure, .noncoincident_enclosure, .max_enclosure => |r, k| l == r.outer or
            Rows.of(cd, rs.table(k).items(.inner), .{ .column = rs.table(k).items(.outer), .layer = r.outer }, l).speaks(at),
        inline .via_array_spacing, .density, .global_density => |r| r.layer == l,
        // Any one cut among its neighbours only: not `cutSpacing`'s.
        .cut_spacing => |r| r.layer == l and r.adjacent == 0,
        // These answers are the layer's first rule.
        inline .allowed_width, .cut_class => |_, k| at == std.mem.indexOfScalar(LayerId, rs.table(k).items(.layer), l),
        .cut_class_spacing => |r| r.layer == l and r.other == null and first: {
            const t = rs.table(.cut_class_spacing);
            for (t.items(.layer), t.items(.other), 0..) |on, other, i| if (on == l and other == null) break :first i == at;
            unreachable;
        },
        .via_stack => query.maxViaStack(cd, l) != null,
        .minimum_cut => |r| r.thin == null and (l == r.cut or l == r.wide),
        inline .full_width, .must_contain => |r| l == r.inner or l == r.outer,
        .projection_spacing => |r| l == r.a or l == r.b,
        else => false, // else: no query reads the kind
    };
}

/// Whether `l`'s `antenna` or `em` answers hold a row of ERC rule `id`.
fn ercAnswers(gpa: Allocator, cd: *const CompiledDeck, id: geom.StrId, l: LayerId) Allocator.Error!bool {
    var antenna: std.ArrayList(query.AntennaLimit) = .empty;
    defer antenna.deinit(gpa);
    try query.antennaInto(gpa, cd, l, &antenna);
    for (antenna.items) |a| if (a.rule == id) return true;
    var em: std.ArrayList(query.EmLimit) = .empty;
    defer em.deinit(gpa);
    try query.emLimitInto(gpa, cd, l, &em);
    for (em.items) |e| if (e.rule == id) return true;
    return false;
}

// ---- tests ----

test "a layer's unanswered rules are those on it that no answer reads, removed rules gone" {
    // Oracle: by hand from the text. `w` is a's narrowest width and `other`
    // b's; `s` is the spacing of `wide`, and a, which `wide` is grown from,
    // has no answer for it; `f` is on a and b through the layer of its
    // argument, and no answer reads a `forbidden`; `e` reads b, and through
    // `extent()` no layer; `region` is b's spacing, for b away from a marker
    // speaks for b, and core has no answer for it.
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: StrTable = .empty;
    var diag: check.deck.compile.Diag = .{};
    const cd = try check.deck.compile.compile(arena, arena,
        \\grid 1nm
        \\layer a = gds(1, 0)
        \\layer b = gds(2, 0)
        \\layer core = gds(3, 0)
        \\layer wide = a.sized(10nm)
        \\rule w width(a) >= 100nm
        \\rule s space(wide) >= 50nm
        \\rule f forbidden(a and b)
        \\rule other width(b) >= 5nm
        \\rule e forbidden(extent() not b)
        \\rule region space(b not core) >= 40nm
        \\
    , .{ .dbu_per_um = 1000 }, &strings, &diag);
    var builder = try check.deck.DeckBuilder.fromDeck(arena, &cd, &strings);
    try builder.remove("f");
    const without = try builder.finish(arena, &diag);
    for ([_]struct { *const CompiledDeck, []const u8, []const []const u8 }{
        .{ &cd, "a", &.{ "s", "f" } },
        .{ &cd, "b", &.{ "f", "e" } },
        .{ &cd, "wide", &.{} },
        .{ &cd, "core", &.{"region"} },
        .{ &without, "a", &.{"s"} },
        .{ &without, "b", &.{"e"} },
    }) |c| {
        const u = try collect(testing.allocator, c[0], &strings);
        defer u.deinit(testing.allocator);
        const rules = u.of(c[0].deck.layers.id(&strings, c[1]).?);
        try testing.expectEqual(c[2].len, rules.len);
        for (c[2], rules) |want, rule| try testing.expectEqualStrings(want, strings.resolve(c[0].deck.rules.spec[rule].id));
    }
}

test "a rule its kind's answer passes over is unanswered on the layers it is on" {
    // Oracle: by hand from query.zig's contracts, a rule an answer reads
    // beside one of the same kind it passes over. `c.adj` holds a cut with
    // three neighbours, not every cut; `k.second`, `w.second` and `t.second`
    // follow the first rule of their kind on the layer; `t.pair` is between two
    // layers; `mc.thin` holds the thin wires beside a wide one, and `mc` and
    // `mc.thin` say nothing of `m`, the other metal; `stack` names m, m2 and r
    // as the metals between its cuts; `enc` is of v's part away from core.
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: StrTable = .empty;
    var diag: check.deck.compile.Diag = .{};
    const cd = try check.deck.compile.compile(arena, arena,
        \\grid 1nm
        \\layer v = gds(1, 0)
        \\layer v2 = gds(2, 0)
        \\layer m = gds(3, 0)
        \\layer m2 = gds(4, 0)
        \\layer r = gds(5, 0)
        \\layer core = gds(6, 0)
        \\rule c space(v, center) >= 250nm
        \\rule c.adj adjacent_space(v, center; cuts: 3, within: 300nm) >= 280nm
        \\rule k size(v; allowed: [150nm x 150nm])
        \\rule k.second size(v; allowed: [230nm x 150nm])
        \\rule w width(m; allowed: [350nm, 690nm])
        \\rule w.second width(m; allowed: [350nm])
        \\rule t.pair cut_class_space(v2, v; short: [100nm], long: [100nm], space: [[150nm, 150nm], [150nm, 120nm]])
        \\rule t cut_class_space(v; short: [100nm], long: [100nm], space: [[150nm, 150nm], [150nm, 120nm]])
        \\rule t.second cut_class_space(v; short: [100nm], long: [100nm], space: [[160nm, 160nm], [160nm, 130nm]])
        \\rule mc min_cuts(v, m2, m; width: 1000nm) >= 2
        \\rule mc.thin min_cuts(v, m2, m; width: 1000nm, length: 20000nm, distance: 5000nm) >= 2
        \\rule stack via_stack(m, v, m2, v2, r, single) <= 2
        \\rule array via_array_space(v2; array: 3) >= 200nm
        \\rule whole full_width(v, m)
        \\rule holds contains(m, v) >= 1
        \\rule run space(m, r, projection) >= 235nm
        \\rule cover global_density(m) >= 30%
        \\rule enc enclosure(v not core, m2) >= 10nm
        \\
    , .{ .dbu_per_um = 1000 }, &strings, &diag);
    const u = try collect(testing.allocator, &cd, &strings);
    defer u.deinit(testing.allocator);
    for ([_]struct { []const u8, []const []const u8 }{
        .{ "v", &.{ "c.adj", "k.second", "t.pair", "t.second", "mc.thin" } },
        .{ "v2", &.{"t.pair"} },
        .{ "m", &.{ "w.second", "mc", "mc.thin", "stack" } },
        .{ "m2", &.{ "mc.thin", "stack" } },
        .{ "r", &.{"stack"} },
        .{ "core", &.{"enc"} },
    }) |c| {
        const rules = u.of(cd.deck.layers.id(&strings, c[0]).?);
        errdefer for (rules) |rule| std.debug.print("{s}: {s}\n", .{ c[0], strings.resolve(cd.deck.rules.spec[rule].id) });
        try testing.expectEqual(c[1].len, rules.len);
        for (c[1], rules) |want, rule| try testing.expectEqualStrings(want, strings.resolve(cd.deck.rules.spec[rule].id));
    }
}
