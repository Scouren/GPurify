//! A rule's distance tolerance (D02, DRC-116): `rule <id> tolerance
//! <length> <check>` drops each finding whose reported length is within
//! the tolerance of the limit, for curved layouts whose flattening leaves
//! near-misses; with no tolerance every finding stays. Deck text,
//! polygons, the DRC rule set run.
//!
//! Oracle: the definition, by hand: a finding at reported `m` against
//! limit `l` stays exactly when `|l - m| > t`, on 3-4-5 shapes whose
//! diagonal distances are whole (`diagonal_kinds.zig`).

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const oct = @import("octilinear.zig");
const Measurement = check.report.Measurement;
const len = oct.len;
const expectFindings = oct.expectFindings;

/// A bar along (4, 3), 50 long and 10 wide.
const bar = [_][2]i64{ .{ 0, 0 }, .{ 40, 30 }, .{ 34, 38 }, .{ -6, 8 } };

/// `bar` moved 25 along its normal: 15 from `bar`, edge to edge.
const bar_beside = [_][2]i64{ .{ -15, 20 }, .{ 25, 50 }, .{ 19, 58 }, .{ -21, 28 } };

/// Two Manhattan squares 3 apart.
const left = [_][2]i64{ .{ 200, 0 }, .{ 204, 0 }, .{ 204, 4 }, .{ 200, 4 } };
const right = [_][2]i64{ .{ 207, 0 }, .{ 211, 0 }, .{ 211, 4 }, .{ 207, 4 } };

// ---- private ----

/// `found`, a fresh array `Found.of` returns, sorted in place by
/// measured value, least first.
fn sorted(found: []const [2]Measurement) ![]const [2]Measurement {
    const out = @constCast(found);
    std.mem.sort([2]Measurement, out, {}, lessMeasured);
    return out;
}

fn lessMeasured(_: void, a: [2]Measurement, b: [2]Measurement) bool {
    return a[0].raw < b[0].raw;
}

test "a tolerance drops exactly the findings within it of the limit" {
    // Oracle: by hand. The bars are 15 apart and 10 wide, the squares 3
    // apart. Space >= 16 finds 15 (16 - 15 = 1): a 1 nm tolerance drops
    // it, so does none at 17 (17 - 15 = 2 > 1). diag_width >= 12 finds both
    // bars at 10: a 1 nm tolerance keeps them, a 2 nm one drops them. The
    // squares' 3 under a 4 nm space is dropped by 1 nm as the bars' is: the
    // tolerance holds every finding of its rule.
    const rules =
        \\rule s16 space(met1) >= 16nm
        \\rule s16t tolerance 1nm space(met1) >= 16nm
        \\rule s17t tolerance 1nm space(met1) >= 17nm
        \\rule w12t1 tolerance 1nm diag_width(met1) >= 12nm
        \\rule w12t2 tolerance 2nm diag_width(met1) >= 12nm
        \\rule q4t tolerance 1nm space(met1) >= 4nm
        \\rule q5t tolerance 1nm space(met1) >= 5nm
    ;
    var found = try oct.run(rules, &.{ &bar, &bar_beside, &left, &right });
    defer found.deinit();
    try expectFindings(&.{ .{ len(3), len(16) }, .{ len(15), len(16) } }, try sorted(try found.of("s16")));
    try expectFindings(&.{.{ len(3), len(16) }}, try found.of("s16t"));
    try expectFindings(&.{ .{ len(3), len(17) }, .{ len(15), len(17) } }, try sorted(try found.of("s17t")));
    try expectFindings(&.{ .{ len(10), len(12) }, .{ len(10), len(12) } }, try found.of("w12t1"));
    try expectFindings(&.{}, try found.of("w12t2"));
    try expectFindings(&.{}, try found.of("q4t"));
    try expectFindings(&.{.{ len(3), len(5) }}, try found.of("q5t"));
    for ([_][]const u8{ "s16t", "w12t2", "q4t" }) |rule| try testing.expect(found.outcome(rule) == .ran);
}
