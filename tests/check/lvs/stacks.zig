//! Complex-gate recognition (report id L24): an AOI or OAI's stacks compare
//! in any input order and with mixed sizes under `lvs recognize_gates`, and
//! only there. The oracle is a brute force over every series order of the
//! layout's gate tree and every bijection of its internal nets, sharing no
//! code with src/check/lvs/stacks.zig.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const StrId = geom.StrId;
const check = @import("check");
const lvs = check.lvs;
const Graph = lvs.Graph;
const Rng = @import("testgen").Rng;
const common = @import("common.zig");
const id = common.id;
const nch = common.nch;
const pch = common.pch;
const T = common.T;
const gpa = testing.allocator;

const max_nodes = 16;

const max_devs = 16;

const Shape = enum { leaf, series, parallel };

/// A gate network as a tree: a leaf is one transistor on input `input`,
/// narrow or wide; children are runs of `kids`.
const Tree = struct {
    shape: [max_nodes]Shape = undefined,
    input: [max_nodes]u8 = undefined,
    wide: [max_nodes]bool = undefined,
    first: [max_nodes]u8 = undefined,
    len: [max_nodes]u8 = undefined,
    kids: [max_nodes]u8 = undefined,
    nodes: u8 = 0,
    nkids: u8 = 0,
    root: u8 = 0,

    fn leaf(t: *Tree, input: u8, wide: bool) u8 {
        t.shape[t.nodes] = .leaf;
        t.input[t.nodes] = input;
        t.wide[t.nodes] = wide;
        t.len[t.nodes] = 0;
        t.nodes += 1;
        return t.nodes - 1;
    }

    fn inner(t: *Tree, shape: Shape, kids: []const u8) u8 {
        t.shape[t.nodes] = shape;
        t.first[t.nodes] = t.nkids;
        t.len[t.nodes] = @intCast(kids.len);
        @memcpy(t.kids[t.nkids..][0..kids.len], kids);
        t.nkids += @intCast(kids.len);
        t.nodes += 1;
        return t.nodes - 1;
    }

    fn kidsOf(t: *const Tree, n: u8) []const u8 {
        return t.kids[t.first[n]..][0..t.len[n]];
    }

    /// The complementary network: series and parallel swapped.
    fn dual(t: *const Tree) Tree {
        var d = t.*;
        for (d.shape[0..d.nodes]) |*s| s.* = switch (s.*) {
            .leaf => .leaf,
            .series => .parallel,
            .parallel => .series,
        };
        return d;
    }
};

/// One transistor: model, gate, the two channel ends, wide.
const Dev = struct { model: StrId, gate: u32, a: u32, b: u32, wide: bool };

/// A whole gate drawn as devices: inputs on nets `0..inputs`, then out,
/// vdd, gnd, then the internal nets.
const Drawn = struct {
    devs: [max_devs]Dev = undefined,
    ndevs: u8 = 0,
    nets: u32,
    inputs: u32,

    fn devices(d: *const Drawn) []const Dev {
        return d.devs[0..d.ndevs];
    }
};

// ---- private ----

/// A random alternating tree over `inputs`, each a leaf of random width.
fn randomTree(rng: *Rng, t: *Tree, inputs: []u8, shape: Shape) u8 {
    if (inputs.len == 1) return t.leaf(inputs[0], rng.below(2) == 0);
    // Cut `inputs` into 2.. runs at random distinct points.
    var points: [max_nodes]u8 = undefined;
    for (0..inputs.len - 1) |i| points[i] = @intCast(i + 1);
    rng.shuffle(u8, points[0 .. inputs.len - 1]);
    const cuts = 1 + @as(usize, @intCast(rng.below(inputs.len - 1)));
    std.mem.sort(u8, points[0..cuts], {}, std.sort.asc(u8));
    var kids: [max_nodes]u8 = undefined;
    var from: usize = 0;
    for (0..cuts + 1) |k| {
        const to: usize = if (k == cuts) inputs.len else points[k];
        kids[k] = randomTree(rng, t, inputs[from..to], other(shape));
        from = to;
    }
    return t.inner(shape, kids[0 .. cuts + 1]);
}

fn other(s: Shape) Shape {
    return if (s == .series) .parallel else .series;
}

/// The `rank`-th permutation of `0..n` (Lehmer code).
fn nthPermutation(n: usize, rank: usize, out: []u8) void {
    var pool: [max_nodes]u8 = undefined;
    for (0..n) |i| pool[i] = @intCast(i);
    var r = rank;
    var left = n;
    for (0..n) |i| {
        var fact: usize = 1;
        for (1..left) |j| fact *= j;
        const pick = r / fact;
        r %= fact;
        out[i] = pool[pick];
        for (pick..left - 1) |j| pool[j] = pool[j + 1];
        left -= 1;
    }
}

fn factorial(n: usize) usize {
    var f: usize = 1;
    for (1..n + 1) |i| f *= i;
    return f;
}

/// Draws `t`'s node `n` between nets `a` and `b`, each series node's kids
/// in the order `order[node]` ranks.
fn draw(t: *const Tree, n: u8, a: u32, b: u32, model: StrId, order: []const usize, out: *Drawn) void {
    switch (t.shape[n]) {
        .leaf => {
            out.devs[out.ndevs] = .{ .model = model, .gate = t.input[n], .a = a, .b = b, .wide = t.wide[n] };
            out.ndevs += 1;
        },
        .parallel => for (t.kidsOf(n)) |k| draw(t, k, a, b, model, order, out),
        .series => {
            const kids = t.kidsOf(n);
            var p: [max_nodes]u8 = undefined;
            nthPermutation(kids.len, order[n], p[0..kids.len]);
            var at = a;
            for (p[0..kids.len], 0..) |pi, i| {
                const to = if (i + 1 == kids.len) b else blk: {
                    out.nets += 1;
                    break :blk out.nets - 1;
                };
                draw(t, kids[pi], at, to, model, order, out);
                at = to;
            }
        },
    }
}

/// The CMOS gate of pull-down `t`: nmos `t` from out to gnd, pmos dual
/// from vdd to out, series orders `down` and `up`.
fn gate(t: *const Tree, inputs: u32, down: []const usize, up: []const usize) Drawn {
    var d: Drawn = .{ .nets = inputs + 3, .inputs = inputs };
    draw(t, t.root, inputs, inputs + 2, nch, down, &d);
    const u = t.dual();
    draw(&u, u.root, inputs + 1, inputs, pch, up, &d);
    return d;
}

/// The oracle: some series order of the layout's trees draws, up to a
/// bijection of internal nets and each channel's two ends, the reference's
/// devices.
fn oracleMatches(t: *const Tree, inputs: u32, reference: *const Drawn) bool {
    const u = t.dual();
    var down: [max_nodes]usize = @splat(0);
    var up: [max_nodes]usize = @splat(0);
    while (true) {
        const d = gate(t, inputs, &down, &up);
        if (sameUpToInternal(&d, reference)) return true;
        // Odometer over every series node's orders, pull-down then pull-up.
        var carried = true;
        for (0..t.nodes) |n| if (carried and t.shape[n] == .series) {
            down[n] += 1;
            carried = down[n] == factorial(t.len[n]);
            if (carried) down[n] = 0;
        };
        for (0..u.nodes) |n| if (carried and u.shape[n] == .series) {
            up[n] += 1;
            carried = up[n] == factorial(u.len[n]);
            if (carried) up[n] = 0;
        };
        if (carried) return false;
    }
}

fn sameUpToInternal(a: *const Drawn, b: *const Drawn) bool {
    if (a.nets != b.nets or a.ndevs != b.ndevs) return false;
    const fixed = a.inputs + 3;
    const free = a.nets - fixed;
    var map: [max_nodes]u32 = undefined;
    for (0..factorial(free)) |rank| {
        var p: [max_nodes]u8 = undefined;
        nthPermutation(free, rank, p[0..free]);
        for (0..a.nets) |n| map[n] = if (n < fixed) @intCast(n) else fixed + p[n - fixed];
        if (sameDevices(a, b, &map)) return true;
    }
    return false;
}

fn sameDevices(a: *const Drawn, b: *const Drawn, map: []const u32) bool {
    var used: [max_devs]bool = @splat(false);
    for (a.devices()) |x| {
        const lo = @min(map[x.a], map[x.b]);
        const hi = @max(map[x.a], map[x.b]);
        const found = for (b.devices(), 0..) |y, j| {
            if (!used[j] and x.model == y.model and x.gate == y.gate and x.wide == y.wide and @min(y.a, y.b) == lo and @max(y.a, y.b) == hi) break j;
        } else null;
        used[found orelse return false] = true;
    }
    return true;
}

/// `d` as a graph, devices in order `rows` and each channel flipped where
/// `flip` says; inputs, out, vdd and gnd named ports, which `matches`
/// pairs by name.
fn graphOf(d: *const Drawn, rows: []const u8, flip: []const bool) !Graph {
    var b = common.GraphBuilder.init(d.nets);
    defer b.deinit();
    for (rows, flip) |r, f| {
        const x = d.devs[r];
        const bulk = if (x.model == nch) d.inputs + 2 else d.inputs + 1;
        const s = if (f) x.b else x.a;
        const dr = if (f) x.a else x.b;
        _ = try b.deviceWithParams(.mos, x.model, &[_]T{ .{ .gate, x.gate }, .{ .source, s }, .{ .drain, dr }, .{ .bulk, bulk } }, &.{.{ common.width, if (x.wide) 2e-6 else 1e-6 }});
    }
    for (0..d.inputs + 3) |n| {
        try b.nameNet(@intCast(n), id(@intCast(100 + n)));
        try b.port(@intCast(n));
    }
    return b.finish();
}

fn matches(layout: *const Graph, reference: *const Graph, gates: bool) !bool {
    var r = try common.compareWith(layout, reference, common.decisive(), &.{ .recognize_gates = gates, .ports_by_name = true });
    defer r.deinit(gpa);
    return r.verdict == .match;
}

fn inOrder(d: *const Drawn) !Graph {
    var rows: [max_devs]u8 = undefined;
    for (0..d.ndevs) |i| rows[i] = @intCast(i);
    const flip: [max_devs]bool = @splat(false);
    return graphOf(d, rows[0..d.ndevs], flip[0..d.ndevs]);
}

/// AOI21 pull-down `(A series B) parallel C`.
fn aoi21(t: *Tree, wide_a: bool) void {
    const a = t.leaf(0, wide_a);
    const b = t.leaf(1, false);
    const c = t.leaf(2, false);
    const ab = t.inner(.series, &.{ a, b });
    t.root = t.inner(.parallel, &.{ ab, c });
}

// ---- tests ----

test "an aoi21 with mixed sizes matches with its stacks either way up" {
    // Oracle: the definition (stacks.zig) worked by hand. The pull-down's A
    // over B against B over A, and the pull-up's (A parallel B) over C
    // against C over it, A twice as wide: no renaming of the internal nets
    // maps one onto the other, so they match only under `recognize_gates`.
    var t: Tree = .{};
    aoi21(&t, true);
    const zero: [max_nodes]usize = @splat(0);
    var swapped = zero;
    swapped[3] = 1;
    var swapped_up = zero;
    swapped_up[4] = 1;
    const reference = gate(&t, 3, &zero, &zero);
    const layout = gate(&t, 3, &swapped, &swapped_up);
    try testing.expect(!sameUpToInternal(&layout, &reference));
    try testing.expect(oracleMatches(&t, 3, &reference));
    var lg = try inOrder(&layout);
    defer lg.deinit(gpa);
    var rg = try inOrder(&reference);
    defer rg.deinit(gpa);
    try testing.expect(!try matches(&lg, &rg, false));
    try testing.expect(try matches(&lg, &rg, true));
}

test "a stack with no complementary half keeps its order" {
    // Oracle: the definition's scope: a network is a gate's half only beside
    // another on the same inputs. A wide A and a narrow B stacked from a
    // named output to ground, nothing else, A on top against B on top: no
    // gate, so no match, as without `recognize_gates`.
    const stack = struct {
        fn f(a_on_top: bool) !Graph {
            var b = common.GraphBuilder.init(5);
            defer b.deinit();
            const wide = [_]common.P{.{ common.width, 2e-6 }};
            const narrow = [_]common.P{.{ common.width, 1e-6 }};
            // Nets: 0 A, 1 B, 2 out, 3 gnd, 4 the middle.
            const top: u32 = if (a_on_top) 0 else 1;
            _ = try b.deviceWithParams(.mos, nch, &[_]T{ .{ .gate, top }, .{ .source, 4 }, .{ .drain, 2 }, .{ .bulk, 3 } }, if (a_on_top) &wide else &narrow);
            _ = try b.deviceWithParams(.mos, nch, &[_]T{ .{ .gate, 1 - top }, .{ .source, 3 }, .{ .drain, 4 }, .{ .bulk, 3 } }, if (a_on_top) &narrow else &wide);
            for (0..4) |n| {
                try b.nameNet(@intCast(n), id(@intCast(100 + n)));
                try b.port(@intCast(n));
            }
            return b.finish();
        }
    }.f;
    var layout = try stack(true);
    defer layout.deinit(gpa);
    var reference = try stack(false);
    defer reference.deinit(gpa);
    try testing.expect(!try matches(&layout, &reference, true));
}

test "random complex gates match exactly when some stack order does" {
    // Oracle: the brute force (`oracleMatches`): every series order of the
    // layout's trees, every bijection of internal nets. Metamorphic: the
    // layout is the reference's gate with every stack in a random order,
    // its devices shuffled and its channels flipped, so it always matches;
    // half the references then take one fault (two inputs swapped, one
    // width changed, one node's shape flipped), which matches only where
    // the brute force finds an order that draws it.
    var rng = Rng.init(0x24);
    var faults_found: usize = 0;
    for (0..60) |_| {
        var t: Tree = .{};
        const inputs: u32 = @intCast(2 + rng.below(3));
        var ins: [4]u8 = .{ 0, 1, 2, 3 };
        rng.shuffle(u8, ins[0..inputs]);
        t.root = randomTree(&rng, &t, ins[0..inputs], if (rng.below(2) == 0) .series else .parallel);
        var ref_tree = t;
        switch (rng.below(6)) {
            0 => {
                const leaves = leafNodes(&ref_tree);
                const i = leaves.at[@intCast(rng.below(leaves.n))];
                const j = leaves.at[@intCast(rng.below(leaves.n))];
                std.mem.swap(u8, &ref_tree.input[i], &ref_tree.input[j]);
            },
            1 => {
                const leaves = leafNodes(&ref_tree);
                const i = leaves.at[@intCast(rng.below(leaves.n))];
                ref_tree.wide[i] = !ref_tree.wide[i];
            },
            2 => ref_tree.shape[ref_tree.root] = other(ref_tree.shape[ref_tree.root]),
            else => {},
        }
        const zero: [max_nodes]usize = @splat(0);
        const reference = gate(&ref_tree, inputs, &zero, &zero);
        var down: [max_nodes]usize = @splat(0);
        var up: [max_nodes]usize = @splat(0);
        const u = t.dual();
        for (0..t.nodes) |n| if (t.shape[n] == .series) {
            down[n] = @intCast(rng.below(factorial(t.len[n])));
        };
        for (0..u.nodes) |n| if (u.shape[n] == .series) {
            up[n] = @intCast(rng.below(factorial(u.len[n])));
        };
        const layout = gate(&t, inputs, &down, &up);
        var rows: [max_devs]u8 = undefined;
        var flip: [max_devs]bool = undefined;
        for (0..layout.ndevs) |i| {
            rows[i] = @intCast(i);
            flip[i] = rng.below(2) == 0;
        }
        rng.shuffle(u8, rows[0..layout.ndevs]);
        var lg = try graphOf(&layout, rows[0..layout.ndevs], flip[0..layout.ndevs]);
        defer lg.deinit(gpa);
        var rg = try inOrder(&reference);
        defer rg.deinit(gpa);
        const want = oracleMatches(&t, inputs, &reference);
        faults_found += @intFromBool(!want);
        const got = try matches(&lg, &rg, true);
        if (want != got) {
            std.debug.print("tree nodes {d}, inputs {d}: oracle {}, LVS {}\n", .{ t.nodes, inputs, want, got });
            return error.TestUnexpectedResult;
        }
    }
    // The faults are not all equivalent rewrites.
    try testing.expect(faults_found > 5);
}

fn leafNodes(t: *const Tree) struct { at: [max_nodes]u8, n: usize } {
    var out: [max_nodes]u8 = undefined;
    var n: usize = 0;
    for (0..t.nodes) |i| if (t.shape[i] == .leaf) {
        out[n] = @intCast(i);
        n += 1;
    };
    return .{ .at = out, .n = n };
}
