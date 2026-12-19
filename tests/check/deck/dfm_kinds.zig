//! The DFM deck forms (reports D46 to D49, D52): defect critical area and
//! failure probability, notch and corner DFM scores, ranged multi-layer
//! patterns, CMP planarisation and LDE limits. Each constructor states what
//! its deck spelling does, every form survives the printer, and a pattern
//! library (a deck file of `pattern` rules, read with `include`) prints
//! back to itself. New in GPurify: no Rust original.
//!
//! Contents:
//! - tests: constructors equal to the text, the printer round trip

const check = @import("check");
const common = @import("common.zig");
const DeckBuilder = check.deck.DeckBuilder;
const row = check.deck.rules.row;
const l = check.deck.expr.layer;

const text =
    \\grid 1nm
    \\layer m = gds(1, 0)
    \\layer v = gds(2, 0)
    \\layer gate = gds(3, 0)
    \\connect conductors [m, v]
    \\device mos gate model "nfet" terminals [m, v, v]
    \\rule ca.open critical_area(m; fault: opens, per: design, sizes: [100nm, 1um]) <= 50um2
    \\rule ca.short critical_area(m; fault: shorts, per: net, sizes: [50nm, 400nm]) <= 2um2
    \\rule pof failure_probability(m; fault: shorts, per: design, sizes: [100nm, 1um], per_defect: 1000000um2) <= 1%
    \\rule dfm.notch dfm_score(m; check: notch, required: 100nm, recommended: 150nm, rate: 0.01) >= 0.99
    \\rule dfm.corner dfm_score(m; check: corner, required: 80nm, recommended: 120nm, rate: 0.02) >= 0.95
    \\rule pat.two pattern(m, v; window: 300nm x 300nm, shapes: [0nm x 0nm, 300nm x 100nm, 100nm x 100nm, 200nm x 200nm], ignore: none, outer: [0nm x 0nm, 300nm x 150nm, 100nm x 100nm, 200nm x 200nm], on: [0, 1], orientation: true)
    \\rule cmp.plan density_cmp(m; window: 10um x 10um, step: 10um x 10um, min: none, max: none, max_delta: none, partial_windows: false, cmp: (target: 50%, sensitivity: 400nm, max_delta: 100nm, planarisation: 50um, kernel: gaussian, max_step: 20nm, max_gradient: 0.001))
    \\rule cmp.ell density_cmp(m; window: 10um x 10um, step: 10um x 10um, min: none, max: none, max_delta: none, partial_windows: false, cmp: (target: 50%, sensitivity: 400nm, max_delta: 100nm, planarisation: 50um))
    \\rule lde.sd lde_limit(; models: ["nfet"], measure: sd, min: 250nm)
    \\rule lde.well lde_limit(; models: ["nfet"], measure: well, min: 2um)
    \\
;

/// A pattern library: a deck file of `pattern` rules, one per hotspot, that
/// a rule deck reads with `include`.
const library =
    \\grid 1nm
    \\layer m1 = gds(1, 0)
    \\layer v1 = gds(2, 0)
    \\rule hs.tip pattern(m1; window: 1um x 600nm, shapes: [0nm x 200nm, 400nm x 400nm, 600nm x 200nm, 1000nm x 400nm], ignore: none, outer: [0nm x 200nm, 450nm x 400nm, 600nm x 200nm, 1000nm x 400nm], orientation: true)
    \\rule hs.via pattern(m1, v1; window: 400nm x 400nm, shapes: [0nm x 100nm, 400nm x 300nm, 150nm x 150nm, 250nm x 250nm], ignore: [0nm x 0nm, 50nm x 50nm], on: [0, 1])
    \\
;

// ---- private ----

/// `text` built in code, statement by statement.
fn build(b: *DeckBuilder) anyerror!void {
    @setEvalBranchQuota(100_000);
    const a = b.arena;
    for ([_][]const u8{ "m", "v", "gate" }, 1..) |name, gds| try b.layer(name, .{ @intCast(gds), 0 });
    try b.doc.connectivity.conductors.appendSlice(a, &.{ "m", "v" });
    try b.doc.devices.append(a, .{ .kind = .mos, .marker = "gate", .model = "nfet", .terminals = &.{ "m", "v", "v" } });
    try b.rule("ca.open", row(.defect_area, .{ .layer = l("m") }, .{ .fault = 1, .per = 0, .sizes = &.{ 100, 1000 }, .limit = 50_000_000 }));
    try b.rule("ca.short", row(.defect_area, .{ .layer = l("m") }, .{ .fault = 0, .per = 1, .sizes = &.{ 50, 400 }, .limit = 2_000_000 }));
    try b.rule("pof", row(.defect_area, .{ .layer = l("m") }, .{ .fault = 0, .per = 0, .sizes = &.{ 100, 1000 }, .per_defect = 1_000_000_000_000, .failure_limit = 0.01 }));
    try b.rule("dfm.notch", row(.dfm_score, .{ .layer = l("m") }, .{ .check = .notch, .required = 100, .recommended = 150, .rate = 0.01, .limit = 0.99 }));
    try b.rule("dfm.corner", row(.dfm_score, .{ .layer = l("m") }, .{ .check = .corner, .required = 80, .recommended = 120, .rate = 0.02, .limit = 0.95 }));
    try b.rule("pat.two", row(.pattern_match, .{ .layer = l("m"), .l1 = l("v") }, .{
        .window_w = 300,
        .window_h = 300,
        .shape_x = &.{ 0, 300, 100, 200 },
        .shape_y = &.{ 0, 100, 100, 200 },
        .outer_x = &.{ 0, 300, 100, 200 },
        .outer_y = &.{ 0, 150, 100, 200 },
        .on = &.{ 0, 1 },
        .ignore_x = &.{},
        .ignore_y = &.{},
        .orientation = true,
    }));
    try b.rule("cmp.plan", row(.density_cmp, .{ .layer = l("m") }, .{ .window_x = 10_000, .window_y = 10_000, .step_x = 10_000, .step_y = 10_000, .include_partial_windows = false, .cmp_target_density = 0.5, .cmp_thickness_sensitivity = 400, .cmp_max_abs_thickness_delta = 100, .cmp_planarisation_length = 50_000, .cmp_kernel = 1, .cmp_max_step = 20, .cmp_max_gradient = 0.001 }));
    try b.rule("cmp.ell", row(.density_cmp, .{ .layer = l("m") }, .{ .window_x = 10_000, .window_y = 10_000, .step_x = 10_000, .step_y = 10_000, .include_partial_windows = false, .cmp_target_density = 0.5, .cmp_thickness_sensitivity = 400, .cmp_max_abs_thickness_delta = 100, .cmp_planarisation_length = 50_000 }));
    try b.rule("lde.sd", row(.lde_limit, .{}, .{ .model = &.{"nfet"}, .measure = 2, .min = 250 }));
    try b.rule("lde.well", row(.lde_limit, .{}, .{ .model = &.{"nfet"}, .measure = 3, .min = 2000 }));
}

// ---- tests ----

test "every dfm deck form has a constructor equal to its text" {
    // Oracle: differential against the parser, the same deck written as
    // text: each word stated (opens, net, notch, gaussian, sd, well) is its
    // index in the kind table's word list.
    try common.assertBuildEqualsText("dfm kinds", text, build);
}

test "every dfm deck form survives printing" {
    // Oracle: round trip: the deck prints, compiles back typed the same and
    // prints again to the same text; the omitted parameters (`outer`, `on`,
    // `orientation`, the planarisation's) stay omitted where unstated.
    var c = try common.compileText(text, 1000);
    defer c.deinit();
    try common.assertRoundTrip("dfm kinds", &c);
}

test "a pattern library prints back to itself" {
    // Oracle: round trip on the library format (DRC-114): ranged edges,
    // two layers, a don't-care box and the orientation flag each print and
    // read back to the same compiled rules.
    var c = try common.compileText(library, 1000);
    defer c.deinit();
    try common.assertRoundTrip("pattern library", &c);
}
