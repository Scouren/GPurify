//! The PEX stage's `pex_select` and `pex_exclude` (P34) end to end. The
//! layout: three labelled met1 wires A, B and C side by side 600 nm apart,
//! and an unlabelled floating met1 piece F beside C; a `noqrc` marker, in
//! the exclusion tests, over C's right half and F's right quarter.
//! A met1 frame trimmed on two sides keeps its hole through the erasure.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const NodeId = extract.network.NodeId;
const Kind = extract.network.Kind;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const gpa = testing.allocator;

const base =
    \\grid 1nm
    \\extraction rcc coupling_halo 10
    \\layer met1 = gds(1, 0)
    \\layer noqrc = gds(28, 0)
    \\connect conductors [met1]
    \\connect touch_within_layer
    \\connect label met1 names met1
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
    \\
;

/// One element as a reader names it: the near net and its node's index
/// in the net, the far net (`null`: ground) and its index, kind, value.
const Named = struct {
    near: []const u8,
    near_at: u32,
    far: ?[]const u8,
    far_at: u32,
    kind: Kind,
    value: f64,

    fn less(_: void, a: Named, b: Named) bool {
        if (!std.mem.eql(u8, a.near, b.near)) return std.mem.lessThan(u8, a.near, b.near);
        if (a.near_at != b.near_at) return a.near_at < b.near_at;
        const af = a.far orelse "";
        const bf = b.far orelse "";
        if (!std.mem.eql(u8, af, bf)) return std.mem.lessThan(u8, af, bf);
        if (a.far_at != b.far_at) return a.far_at < b.far_at;
        if (a.kind != b.kind) return @backingInt(a.kind) < @backingInt(b.kind);
        return a.value < b.value;
    }
};

// ---- private ----

/// A, B, C: met1 wires 10 µm long (C to `c_end`), 200 wide, 600 apart;
/// F a floating piece 600 above C from x 2000 to `f_end` (null: none);
/// `marker`, when set, over C's right half and F's right quarter.
fn layout(arena: Allocator, c_end: i64, f_end: ?i64, marker: bool) !harness.Layout {
    var l: harness.Layout = .{};
    try l.rect(arena, "met1", 0, 0, 10000, 200);
    try l.rect(arena, "met1", 0, 800, 10000, 1000);
    try l.rect(arena, "met1", 0, 1600, c_end, 1800);
    if (f_end) |x| try l.rect(arena, "met1", 2000, 2400, x, 2600);
    if (marker) try l.rect(arena, "noqrc", 5000, 1500, 11000, 2700);
    try l.label(arena, "met1", 100, 100, "A");
    try l.label(arena, "met1", 100, 900, "B");
    try l.label(arena, "met1", 100, 1700, "C");
    return l;
}

/// A met1 frame R, its four bars x `xlo`..`xhi` by y 0..4000 around the
/// hole 1000..3000; `marker`, when set, two `noqrc` strips over x
/// -500..500 and 3500..4500.
fn frame(arena: Allocator, xlo: i64, xhi: i64, marker: bool) !harness.Layout {
    var l: harness.Layout = .{};
    try l.rect(arena, "met1", xlo, 0, xhi, 1000);
    try l.rect(arena, "met1", xlo, 3000, xhi, 4000);
    try l.rect(arena, "met1", xlo, 1000, 1000, 3000);
    try l.rect(arena, "met1", 3000, 1000, xhi, 3000);
    if (marker) {
        try l.rect(arena, "noqrc", -500, -500, 500, 4500);
        try l.rect(arena, "noqrc", 3500, -500, 4500, 4500);
    }
    try l.label(arena, "met1", 2000, 500, "R");
    return l;
}

fn runWith(a: Allocator, lines: []const u8, l: harness.Layout) !gpurify.Run {
    var f: harness.Fixture = .init("pex_select", &.{"PEX-008"}, try std.mem.concat(a, u8, &.{ base, lines }), .{ .pex = true });
    f.layout = l;
    const r = try harness.run(a, &f);
    switch (r.summary.pex) {
        .ran => return r,
        .refused => |why| std.debug.print("pex refused: {s}\n", .{why}),
        else => {},
    }
    return error.TestUnexpectedResult;
}

/// Net `net`'s name in `r`: its label, or `?` for an unlabelled net.
fn nameOf(r: *const gpurify.Run, net: u32) []const u8 {
    const names = r.extracted.ports.namesOf(@fromBackingInt(net));
    return if (names.len == 0) "?" else r.loaded.strings.resolve(names[0]);
}

/// `n`'s elements named, sorted; with `keep` set, filtered as a selection
/// writes them: an element on a dropped net goes, a coupling from a kept
/// net to a dropped one becomes a ground capacitance on the kept end.
fn namedOf(a: Allocator, r: *const gpurify.Run, n: *const ParasiticNetwork, keep: ?[]const []const u8) ![]Named {
    var out: std.ArrayList(Named) = .empty;
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, value| {
        const ends = [2]?NodeId{ from, if (to == .ground) null else to };
        var named: [2]?struct { []const u8, u32 } = .{ null, null };
        var kept: [2]bool = .{ true, true };
        for (ends, &named, &kept) |end, *nm, *k| if (end) |e| {
            const row = @backingInt(e);
            const net = n.node_net.items[row];
            const first = @backingInt(n.firstNode(net).?);
            nm.* = .{ nameOf(r, net), row - first };
            if (keep) |names| k.* = for (names) |want| (if (std.mem.eql(u8, want, nm.*.?[0])) break true) else false;
        };
        if (kept[0] and kept[1]) {
            try out.append(a, .{ .near = named[0].?[0], .near_at = named[0].?[1], .far = if (named[1]) |f| f[0] else null, .far_at = if (named[1]) |f| f[1] else 0, .kind = kind, .value = value });
        } else if (kind == .coupling_cap and (kept[0] or kept[1])) {
            const at = if (kept[0]) named[0].? else named[1].?;
            try out.append(a, .{ .near = at[0], .near_at = at[1], .far = null, .far_at = 0, .kind = .ground_cap, .value = value });
        }
    }
    std.mem.sort(Named, out.items, {}, Named.less);
    return out.items;
}

fn expectSameNamed(want: []const Named, got: []const Named, tolerance: f64) !void {
    if (want.len != got.len) {
        for ([2][]const Named{ want, got }, [2][]const u8{ "want", "got" }) |list, which| for (list) |e|
            std.debug.print("{s}: {s}:{d} {s}:{d} {t} {e}\n", .{ which, e.near, e.near_at, e.far orelse "0", e.far_at, e.kind, e.value });
        return error.TestExpectedEqual;
    }
    for (want, got) |w, g| {
        try testing.expectEqualStrings(w.near, g.near);
        try testing.expectEqual(w.near_at, g.near_at);
        try testing.expectEqualStrings(w.far orelse "0", g.far orelse "0");
        try testing.expectEqual(w.far_at, g.far_at);
        try testing.expectEqual(w.kind, g.kind);
        if (tolerance == 0) try testing.expectEqual(w.value, g.value) else try testing.expectApproxEqRel(w.value, g.value, tolerance);
    }
}

// ---- tests ----

test "pex_select keeps the full run's elements on the selected nets and grounds their couplings to the rest" {
    // Oracle: the full run filtered by hand (`namedOf` with a keep list,
    // reading each element by net name and node index, not by the code's
    // row mapping): `nets "A" "C"` keeps A's and C's elements, A's
    // coupling to B a ground capacitance on A; `active` drops only the
    // floating piece F. Equal to the bit (the same extraction). Planted
    // fault: dropping a coupling to an unselected net instead of grounding
    // it (red at the element count).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const full = try runWith(a, "", try layout(a, 10000, 6000, false));
    const want_ac = try namedOf(a, &full, &full.outputs.parasitics.?, &.{ "A", "C" });
    const picked = try runWith(a, "pex_select nets \"A\" \"C\"\n", try layout(a, 10000, 6000, false));
    try expectSameNamed(want_ac, try namedOf(a, &picked, &picked.outputs.parasitics.?, null), 0);
    const want_active = try namedOf(a, &full, &full.outputs.parasitics.?, &.{ "A", "B", "C" });
    try testing.expect(want_active.len < (try namedOf(a, &full, &full.outputs.parasitics.?, null)).len);
    const active = try runWith(a, "pex_select active\n", try layout(a, 10000, 6000, false));
    try expectSameNamed(want_active, try namedOf(a, &active, &active.outputs.parasitics.?, null), 0);
}

test "pex_exclude extracts the layout with the marked region erased" {
    // Oracle: the layout drawn without the region: C and F cut at
    // x = 5000, no marker. Its network on A, B and C (F unlabelled, its
    // coupling to C grounded on C in both), read by net name, equals the
    // marked layout's under `pex_exclude noqrc`; the same closed forms
    // over the same rectangles, so to 1e-12. The marked layout extracted
    // without the line differs (C's full length). Planted fault: leaving
    // the erased shapes unused extracts the drawn layout (red).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const erased = try runWith(a, "", try layout(a, 5000, 5000, false));
    const want = try namedOf(a, &erased, &erased.outputs.parasitics.?, &.{ "A", "B", "C" });
    const marked = try runWith(a, "pex_exclude noqrc\n", try layout(a, 10000, 6000, true));
    try expectSameNamed(want, try namedOf(a, &marked, &marked.outputs.parasitics.?, &.{ "A", "B", "C" }), 1e-12);
    const drawn = try runWith(a, "", try layout(a, 10000, 6000, true));
    const drawn_named = try namedOf(a, &drawn, &drawn.outputs.parasitics.?, &.{ "A", "B", "C" });
    const same = drawn_named.len == want.len and for (want, drawn_named) |w, d| {
        if (!std.math.approxEqRel(f64, w.value, d.value, 1e-12)) break false;
    } else true;
    try testing.expect(!same);
}

test "pex_exclude keeps the hole of a frame the marker trims on two sides" {
    // Oracle: the layout drawn without the region, as above: a met1 frame
    // R (outer 0..4000 square, hole 1000..3000) whose outer halves of the
    // left and right bars two `noqrc` strips cover, against the frame
    // drawn already trimmed to x 500..3500. The erased frame is one piece
    // with a hole (every bar reaches a marker, so all four are merged and
    // erased together); its network equals the drawn one's to 1e-12.
    // Planted fault: writing only each erased polygon's outer ring (the
    // hole filled: red, more area and another region).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const drawn = try runWith(a, "", try frame(a, 0, 4000, false));
    const want = try namedOf(a, &drawn, &drawn.outputs.parasitics.?, null);
    const trimmed = try runWith(a, "", try frame(a, 500, 3500, false));
    const want_trimmed = try namedOf(a, &trimmed, &trimmed.outputs.parasitics.?, null);
    const marked = try runWith(a, "pex_exclude noqrc\n", try frame(a, 0, 4000, true));
    try expectSameNamed(want_trimmed, try namedOf(a, &marked, &marked.outputs.parasitics.?, null), 1e-12);
    try testing.expect(want.len != want_trimmed.len or want[0].value != want_trimmed[0].value);
}
