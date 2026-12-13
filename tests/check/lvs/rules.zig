//! The deck's property rules on the comparison (report ids L20, L25, L28):
//! `lvs reduce` switches and tolerance gates, `lvs merge` programs, `lvs
//! reduction_priority`, the semi-series law, `lvs trace` and `lvs
//! subtypes`, each on graphs built by hand.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const StrId = geom.StrId;
const ingest = @import("ingest");
const deck = ingest.deck;
const LvsControls = deck.LvsControls;
const check = @import("check");
const lvs = check.lvs;
const Graph = lvs.Graph;
const common = @import("common.zig");
const id = common.id;
const nch = common.nch;
const pch = common.pch;
const width = common.width;
const length = common.length;
const P = common.P;
const gpa = testing.allocator;

const m_name = id(91);

/// The layout's own name for a width, which `lvs trace` maps to `w`.
const wd = id(97);

const names: lvs.ParamNames = .{ .width = width, .length = length, .multiplier = m_name };

const kind_mos: deck.LvsTarget = .{ .kind = .mos };

const model_nch: deck.LvsTarget = .{ .model = nch };

// ---- private ----

/// One MOS per parameter list, all on gate 0, source 1, drain 2, bulk 3.
fn parallel(each: []const []const P) !Graph {
    var b = common.GraphBuilder.init(4);
    defer b.deinit();
    for (each) |params| _ = try b.deviceWithParams(.mos, nch, &.{ .{ .gate, 0 }, .{ .source, 1 }, .{ .drain, 2 }, .{ .bulk, 3 } }, params);
    return b.finish();
}

/// A two-transistor stack, gates tied to net 0, through internal net 2.
fn stack(lower: []const P, upper: []const P) !Graph {
    var b = common.GraphBuilder.init(5);
    defer b.deinit();
    _ = try b.deviceWithParams(.mos, nch, &.{ .{ .gate, 0 }, .{ .source, 1 }, .{ .drain, 2 }, .{ .bulk, 4 } }, lower);
    _ = try b.deviceWithParams(.mos, nch, &.{ .{ .gate, 0 }, .{ .source, 2 }, .{ .drain, 3 }, .{ .bulk, 4 } }, upper);
    return b.finish();
}

fn reduceUnder(g: *const Graph, controls: *const LvsControls) !common.Reduced {
    var n = names;
    n.rules = .{ .reduce = controls.reduce, .merge = controls.merge, .series_first = controls.reduction_priority == .series };
    return common.reduce(g, n);
}

fn paramOf(g: *const Graph, device: u32, name: StrId) ?f64 {
    for (g.paramsOf(device)) |p| if (p.name == name) return p.value;
    return null;
}

fn close(want: f64, got: ?f64) bool {
    const g = got orelse return false;
    return @abs(want - g) <= 1e-12 * @abs(want);
}

fn verdictOf(layout: *const Graph, reference: *const Graph, controls: *const LvsControls) !bool {
    var r = try common.compareWith(layout, reference, .{ .params = names }, controls);
    defer r.deinit(gpa);
    return r.verdict == .match;
}

fn oneMos(model: StrId, params: []const P) !Graph {
    var b = common.GraphBuilder.init(4);
    defer b.deinit();
    _ = try b.deviceWithParams(.mos, model, &.{ .{ .gate, 0 }, .{ .source, 1 }, .{ .drain, 2 }, .{ .bulk, 3 } }, params);
    return b.finish();
}

// ---- tests ----

test "lvs reduce off keeps a law from merging, a model row over a kind row" {
    // Oracle: the definition (docs/src/reference/lvs/compare.md, Reduction
    // rules): two transistors of one size in parallel are one; a kind row
    // turning parallel off keeps them two; a model row turning it on again
    // wins for its model.
    var g = try parallel(&.{ &.{ .{ width, 1e-6 }, .{ length, 1e-6 } }, &.{ .{ width, 1e-6 }, .{ length, 1e-6 } } });
    defer g.deinit(gpa);
    for ([_]struct { []const deck.LvsReduce, u32 }{
        .{ &.{}, 1 },
        .{ &.{.{ .target = kind_mos, .mode = .parallel, .on = false, .gate = &.{} }}, 2 },
        .{ &.{ .{ .target = kind_mos, .mode = .parallel, .on = false, .gate = &.{} }, .{ .target = model_nch, .mode = .parallel, .on = true, .gate = &.{} } }, 1 },
        .{ &.{.{ .target = .{ .model = pch }, .mode = .parallel, .on = false, .gate = &.{} }}, 1 },
    }) |row| {
        const controls: LvsControls = .{ .reduce = row[0] };
        var r = try reduceUnder(&g, &controls);
        defer r.deinit();
        try testing.expectEqual(row[1], r.g.deviceCount());
    }
}

test "a parallel gate merges just inside its tolerance and not just outside" {
    // Oracle: the definition |a - b| <= f·max(|a|, |b|), by hand, and the
    // metamorphic pair it implies. L 1.00 against 1.05 µm differ by 0.05,
    // within 5 % of 1.05 (0.0525): one device, L the mean 1.025 µm, W
    // summed. Against 1.06 (0.053 < 0.06): two. Bit-unequal L never merges
    // without the gate.
    const gate = [_]deck.ParamFraction{.{ .param = length, .relative = 0.05 }};
    const controls: LvsControls = .{ .reduce = &.{.{ .target = kind_mos, .mode = .parallel, .on = true, .gate = &gate }} };
    for ([_]struct { f64, u32 }{ .{ 1.05e-6, 1 }, .{ 1.06e-6, 2 } }) |row| {
        var g = try parallel(&.{ &.{ .{ width, 1e-6 }, .{ length, 1e-6 } }, &.{ .{ width, 2e-6 }, .{ length, row[0] } } });
        defer g.deinit(gpa);
        var r = try reduceUnder(&g, &controls);
        defer r.deinit();
        try testing.expectEqual(row[1], r.g.deviceCount());
        if (row[1] == 1) {
            try testing.expect(close(3e-6, paramOf(&r.g, 0, width)));
            try testing.expect(close((1e-6 + row[0]) / 2.0, paramOf(&r.g, 0, length)));
        }
        var plain = try reduceUnder(&g, &.{});
        defer plain.deinit();
        try testing.expectEqual(2, plain.g.deviceCount());
    }
}

test "a gated run groups from its smallest value" {
    // Oracle: the definition, by hand: L 1.00, 1.04, 1.08 µm at 5 %: 1.04
    // is within 5 % of 1.00's group anchor, 1.08 is not (0.08 > 0.054), so
    // two devices: W 2 µm and W 1 µm. Listing the devices in another order
    // (metamorphic) gives the same groups.
    const gate = [_]deck.ParamFraction{.{ .param = length, .relative = 0.05 }};
    const controls: LvsControls = .{ .reduce = &.{.{ .target = model_nch, .mode = .parallel, .on = true, .gate = &gate }} };
    const lengths = [3]f64{ 1.00e-6, 1.04e-6, 1.08e-6 };
    for ([_][3]usize{ .{ 0, 1, 2 }, .{ 2, 0, 1 }, .{ 1, 2, 0 } }) |order| {
        var cards: [3][2]P = undefined;
        var each: [3][]const P = undefined;
        for (order, 0..) |o, at| {
            cards[at] = .{ .{ width, 1e-6 }, .{ length, lengths[o] } };
            each[at] = &cards[at];
        }
        var g = try parallel(&each);
        defer g.deinit(gpa);
        var r = try reduceUnder(&g, &controls);
        defer r.deinit();
        try testing.expectEqual(2, r.g.deviceCount());
        var widths: [2]f64 = .{ paramOf(&r.g, 0, width).?, paramOf(&r.g, 1, width).? };
        std.mem.sort(f64, &widths, {}, std.sort.asc(f64));
        try testing.expect(close(1e-6, widths[0]) and close(2e-6, widths[1]));
    }
}

test "a series gate lets near widths stack, the width their mean" {
    // Oracle: the definition, by hand: a stack's widths must agree bit for
    // bit; gated at 5 % on `w`, 1.00 and 1.03 µm stack into one of L the
    // sum (2 µm) and W the mean (1.015 µm); 1.00 and 1.10 do not.
    const gate = [_]deck.ParamFraction{.{ .param = width, .relative = 0.05 }};
    const controls: LvsControls = .{ .reduce = &.{.{ .target = kind_mos, .mode = .series, .on = true, .gate = &gate }} };
    for ([_]struct { f64, u32 }{ .{ 1.03e-6, 1 }, .{ 1.10e-6, 2 } }) |row| {
        var g = try stack(&.{ .{ width, 1e-6 }, .{ length, 1e-6 } }, &.{ .{ width, row[0] }, .{ length, 1e-6 } });
        defer g.deinit(gpa);
        var plain = try reduceUnder(&g, &.{});
        defer plain.deinit();
        try testing.expectEqual(2, plain.g.deviceCount());
        var r = try reduceUnder(&g, &controls);
        defer r.deinit();
        try testing.expectEqual(row[1], r.g.deviceCount());
        if (row[1] == 1) {
            try testing.expect(close(2e-6, paramOf(&r.g, 0, length)));
            try testing.expect(close((1e-6 + row[0]) / 2.0, paramOf(&r.g, 0, width)));
        }
    }
}

test "the semi-series law stacks unequal widths into one of the same area and squares" {
    // Oracle: GPurify's own definition (report id L20; Calibre publishes the
    // name only), checked by its two invariants rather than its closed
    // form: the merged W·L is the stack's area Σ wᵢlᵢ, its L/W the stack's
    // squares Σ lᵢ/wᵢ. Metamorphic: without the row unequal widths do not
    // stack; equal widths stack exactly as the series law stacks them;
    // the stack compares equal to the one transistor it stands for, a
    // device split into series fingers.
    const semi: LvsControls = .{ .reduce = &.{.{ .target = kind_mos, .mode = .semi_series, .on = true, .gate = &.{} }} };
    const lower = [_]P{ .{ width, 1e-6 }, .{ length, 0.15e-6 } };
    var g = try stack(&lower, &.{ .{ width, 2e-6 }, .{ length, 0.3e-6 } });
    defer g.deinit(gpa);
    var plain = try reduceUnder(&g, &.{});
    defer plain.deinit();
    try testing.expectEqual(2, plain.g.deviceCount());
    var r = try reduceUnder(&g, &semi);
    defer r.deinit();
    try testing.expectEqual(1, r.g.deviceCount());
    const w = paramOf(&r.g, 0, width).?;
    const l = paramOf(&r.g, 0, length).?;
    try testing.expect(close(1e-6 * 0.15e-6 + 2e-6 * 0.3e-6, w * l));
    try testing.expect(close(0.15e-6 / 1e-6 + 0.3e-6 / 2e-6, l / w));
    // Equal widths: the series law's transistor, bit for bit.
    var even = try stack(&lower, &.{ .{ width, 1e-6 }, .{ length, 0.3e-6 } });
    defer even.deinit(gpa);
    var by_series = try reduceUnder(&even, &.{});
    defer by_series.deinit();
    var by_semi = try reduceUnder(&even, &semi);
    defer by_semi.deinit();
    try testing.expectEqual(1, by_semi.g.deviceCount());
    try common.expectGraphEql(&by_series.g, &by_semi.g);
    var one = try oneMos(nch, &.{ .{ width, w }, .{ length, l } });
    defer one.deinit(gpa);
    try testing.expect(!try verdictOf(&g, &one, &.{}));
    try testing.expect(try verdictOf(&g, &one, &semi));
}

test "a merge rule writes its value and lets differing values merge" {
    // Oracle: closed form by hand. `l = sum(w * l) / sum(w)` over W 1 µm L
    // 1 µm and W 2 µm L 2 µm: (1 + 4) / 3 = 5/3 µm, W summed to 3 µm. A
    // device that does not state a parameter the rule reads stays apart.
    const program = [_]deck.MergeNode{
        .{ .op = .param, .name = width },    .{ .op = .param, .name = length }, .{ .op = .mul, .lhs = 0, .rhs = 1 },
        .{ .op = .sum, .lhs = 2 },           .{ .op = .param, .name = width },  .{ .op = .sum, .lhs = 4 },
        .{ .op = .div, .lhs = 3, .rhs = 5 },
    };
    const controls: LvsControls = .{ .merge = &.{.{ .target = model_nch, .mode = .parallel, .param = length, .program = &program }} };
    var g = try parallel(&.{ &.{ .{ width, 1e-6 }, .{ length, 1e-6 } }, &.{ .{ width, 2e-6 }, .{ length, 2e-6 } } });
    defer g.deinit(gpa);
    var r = try reduceUnder(&g, &controls);
    defer r.deinit();
    try testing.expectEqual(1, r.g.deviceCount());
    try testing.expect(close(3e-6, paramOf(&r.g, 0, width)));
    try testing.expect(close(5e-6 / 3.0, paramOf(&r.g, 0, length)));
    // Devices stating no `w`, which the rule reads, are not merged by it.
    var bare = try parallel(&.{ &.{.{ length, 1e-6 }}, &.{.{ length, 2e-6 }} });
    defer bare.deinit(gpa);
    var s = try reduceUnder(&bare, &controls);
    defer s.deinit();
    try testing.expectEqual(2, s.g.deviceCount());
}

test "a merge rule's non-finite value fails the comparison" {
    // Oracle: the definition: a value that is not finite is NaN, which no
    // bound accepts. `l = sum(l) / (count() - count())` divides by zero.
    const program = [_]deck.MergeNode{
        .{ .op = .param, .name = length }, .{ .op = .sum, .lhs = 0 },           .{ .op = .count },
        .{ .op = .count },                 .{ .op = .sub, .lhs = 2, .rhs = 3 }, .{ .op = .div, .lhs = 1, .rhs = 4 },
    };
    const sane = [_]deck.MergeNode{ .{ .op = .param, .name = length }, .{ .op = .smallest, .lhs = 0 } };
    var layout = try parallel(&.{ &.{ .{ width, 1e-6 }, .{ length, 1e-6 } }, &.{ .{ width, 1e-6 }, .{ length, 1e-6 } } });
    defer layout.deinit(gpa);
    var reference = try oneMos(nch, &.{ .{ width, 2e-6 }, .{ length, 1e-6 } });
    defer reference.deinit(gpa);
    const broken: LvsControls = .{ .merge = &.{.{ .target = kind_mos, .mode = .parallel, .param = length, .program = &program }} };
    try testing.expect(!try verdictOf(&layout, &reference, &broken));
    const fine: LvsControls = .{ .merge = &.{.{ .target = kind_mos, .mode = .parallel, .param = length, .program = &sane }} };
    try testing.expect(try verdictOf(&layout, &reference, &fine));
}

test "lvs reduction_priority series tries the series law first" {
    // Oracle: the definition: each pass applies the first law that merges.
    // A parallel pair and, apart, a stack: the first merge recorded is the
    // parallel one by default and the series one under the priority.
    var b = common.GraphBuilder.init(9);
    defer b.deinit();
    const sized = [_]P{ .{ width, 1e-6 }, .{ length, 1e-6 } };
    for (0..2) |_| _ = try b.deviceWithParams(.mos, nch, &.{ .{ .gate, 0 }, .{ .source, 1 }, .{ .drain, 2 }, .{ .bulk, 8 } }, &sized);
    _ = try b.deviceWithParams(.mos, nch, &.{ .{ .gate, 3 }, .{ .source, 4 }, .{ .drain, 5 }, .{ .bulk, 8 } }, &sized);
    _ = try b.deviceWithParams(.mos, nch, &.{ .{ .gate, 3 }, .{ .source, 5 }, .{ .drain, 6 }, .{ .bulk, 8 } }, &sized);
    var g = try b.finish();
    defer g.deinit(gpa);
    for ([_]struct { deck.ReductionPriority, lvs.MergeKind }{ .{ .parallel, .parallel }, .{ .series, .series } }) |row| {
        const controls: LvsControls = .{ .reduction_priority = row[0] };
        var r = try reduceUnder(&g, &controls);
        defer r.deinit();
        try testing.expectEqual(2, r.g.deviceCount());
        try testing.expectEqual(row[1], r.merges.kind.items[0]);
    }
}

test "a traced layout name compares with the reference's under the trace's bound" {
    // Oracle: the definition (Calibre's TRACE PROPERTY, by hand): the
    // layout's `wd` is the reference's `w`. 1.000 against 1.015 µm: within
    // the run's 2 %, not a traced 1 %, within a traced 0.02 µm absolute;
    // with no trace the card's `w` is unmeasured. A model row beats a kind
    // row; a layout `w` beside a traced `wd` is shadowed.
    var layout = try oneMos(nch, &.{ .{ wd, 1.000e-6 }, .{ width, 5e-6 } });
    defer layout.deinit(gpa);
    var reference = try oneMos(nch, &.{.{ width, 1.015e-6 }});
    defer reference.deinit(gpa);
    try testing.expect(!try verdictOf(&layout, &reference, &.{}));
    const row = struct {
        fn of(target: deck.LvsTarget, bounded: bool, relative: f64, absolute: f64) deck.LvsTrace {
            return .{ .target = target, .reference = width, .layout = wd, .bounded = bounded, .relative = relative, .absolute = absolute, .stated = 0 };
        }
    }.of;
    for ([_]struct { []const deck.LvsTrace, bool }{
        .{ &.{row(kind_mos, false, 0, 0)}, true },
        .{ &.{row(kind_mos, true, 0.01, 0)}, false },
        .{ &.{row(model_nch, true, 0, 0.02e-6)}, true },
        .{ &.{ row(kind_mos, true, 0.01, 0), row(model_nch, true, 0.05, 0) }, true },
        .{ &.{ row(model_nch, true, 0.01, 0), row(kind_mos, true, 0.05, 0) }, false },
        .{ &.{row(.{ .model = pch }, false, 0, 0)}, false },
    }) |c| {
        const controls: LvsControls = .{ .trace = c[0] };
        try testing.expectEqual(c[1], try verdictOf(&layout, &reference, &controls));
    }
}

test "loose subtypes pair one kind's models and compare their parameters" {
    // Oracle: the definition (Calibre's LVS STRICT SUBTYPES NO): an nch
    // against a pch of one topology is a model mismatch when strict and a
    // match when loose, whose parameters are still compared.
    var layout = try oneMos(nch, &.{.{ width, 1e-6 }});
    defer layout.deinit(gpa);
    for ([_]struct { f64, deck.Subtypes, bool }{ .{ 1e-6, .strict, false }, .{ 1e-6, .loose, true }, .{ 2e-6, .loose, false } }) |row| {
        var reference = try oneMos(pch, &.{.{ width, row[0] }});
        defer reference.deinit(gpa);
        const controls: LvsControls = .{ .subtypes = row[1] };
        try testing.expectEqual(row[2], try verdictOf(&layout, &reference, &controls));
    }
}
