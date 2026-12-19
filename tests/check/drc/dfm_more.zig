//! `dfm_score` over the notch and corner-to-corner checks (report D46):
//! the score is the stated product over the findings the plain check
//! reports at the recommended value. New in GPurify: Rust's score reads
//! spacing, width and enclosure only.
//!
//! Contents:
//! - tests: notch and corner scores against the plain checks' findings; a corner score that ignores a facing gap

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const Rule = check.drc.Rule;
const LayoutBuilder = testgen.shapes.LayoutBuilder;

// ---- private ----

/// `check` on layer 0, required 100, recommended 200, rate 0.5.
fn score(check_: check.drc.rows.DfmCheck, limit: f64) Rule {
    return .{ .dfm_score = .{ .check = check_, .layer = common.a, .outer = null, .required = 100, .recommended = 200, .rate = 0.5, .limit = limit } };
}

// ---- tests ----

test "a notch scores where it sits between required and recommended" {
    // Oracle: hand-worked. A U whose notch is 150 wide, required 100,
    // recommended 200: the one finding scores s = (150 - 100)/100 = 0.5,
    // the design 1 - 0.5 (1 - 0.5) = 0.75 at rate 0.5, below 0.9: one
    // violation measuring 0.75; with a 0.7 limit, none.
    var lb = LayoutBuilder.init(1);
    _ = try lb.rect(gpa, 0, 0, 0, 500, 100);
    _ = try lb.rect(gpa, 0, 0, 100, 175, 600);
    _ = try lb.rect(gpa, 0, 325, 100, 500, 600);
    var built = try common.finish(&lb);
    defer built.deinit();
    var sink: common.Sink = .{};
    defer sink.deinit();
    try common.runRules(&sink, &built.store, &common.single(score(.notch, 0.9)));
    try testing.expectEqual(@as(u32, 1), sink.out.len());
    try testing.expectApproxEqRel(@as(f64, 0.75), sink.out.get(0).measured.float(), 1e-15);
    try common.runRules(&sink, &built.store, &common.single(score(.notch, 0.7)));
    try testing.expectEqual(@as(u32, 0), sink.out.len());
}

test "corner scores multiply over the plain check's findings" {
    // Oracle: differential with the formula restated. The plain
    // `corner_to_corner` rule at the recommended 200 lists its findings;
    // the score is `Π (1 - rate (1 - clamp((m - required)/(recommended -
    // required), 0, 1)))` over their measured values, computed here, and
    // reported once when below the limit.
    var lb = LayoutBuilder.init(1);
    _ = try lb.rect(gpa, 0, 0, 0, 100, 100);
    _ = try lb.rect(gpa, 0, 160, 160, 260, 260);
    _ = try lb.rect(gpa, 0, 1_000, 0, 1_100, 100);
    _ = try lb.rect(gpa, 0, 1_190, 190, 1_290, 290);
    var built = try common.finish(&lb);
    defer built.deinit();
    var sink: common.Sink = .{};
    defer sink.deinit();
    try common.runRules(&sink, &built.store, &common.single(.{ .corner_to_corner = .{ .layer = common.a, .limit = 200 } }));
    try testing.expect(sink.out.len() >= 2);
    var design: f64 = 1;
    for (0..sink.out.len()) |k| {
        const m: f64 = @floatFromInt(sink.out.get(@intCast(k)).measured.exact());
        design *= 1 - 0.5 * (1 - std.math.clamp((m - 100) / 100, 0, 1));
    }
    try common.runRules(&sink, &built.store, &common.single(score(.corner, 0.999)));
    try testing.expectEqual(@as(u32, 1), sink.out.len());
    try testing.expectApproxEqRel(design, sink.out.get(0).measured.float(), 1e-15);
}

test "a corner score reads diagonal corners only, never a facing gap" {
    // Oracle: hand-worked. Two squares corner to corner 96 by 128 apart
    // (the corners exactly 160 apart, no facing edges) and, far away, two
    // squares facing across a 150 gap. Corner-to-corner at the recommended
    // 200 finds the diagonal pair only: s = (160 - 100)/100 = 0.6, the
    // design 1 - 0.5 (1 - 0.6) = 0.8, below 0.9: one violation measuring
    // 0.8. Plain spacing would also read the 150 gap (s = 0.5, a 0.75 term)
    // and score below 0.8.
    var lb = LayoutBuilder.init(1);
    _ = try lb.rect(gpa, 0, 0, 0, 100, 100);
    _ = try lb.rect(gpa, 0, 196, 228, 296, 328);
    _ = try lb.rect(gpa, 0, 1_000, 0, 1_100, 100);
    _ = try lb.rect(gpa, 0, 1_250, 0, 1_350, 100);
    var built = try common.finish(&lb);
    defer built.deinit();
    var sink: common.Sink = .{};
    defer sink.deinit();
    try common.runRules(&sink, &built.store, &common.single(score(.corner, 0.9)));
    try testing.expectEqual(@as(u32, 1), sink.out.len());
    try testing.expectApproxEqRel(@as(f64, 0.8), sink.out.get(0).measured.float(), 1e-12);
}
