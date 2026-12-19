//! Statistical electromigration budgeting (catalog ERC-E13): each wire
//! segment's failure rate in FIT (failures per 10⁹ device-hours) over the
//! lifetime its limits are rated for, the chip's as the sum over its
//! segments (weakest link: the chip fails when any segment does, and for
//! small probabilities the rates add), and the segments that spend most of
//! a budget. In: each mortal segment's lognormal failure probability at the
//! rated lifetime (electrical/thermal.zig: the median from Black's equation
//! at the segment's own current, width and temperature, the spread `σ`).
//! Out: rates, the chip's total and the listed segments.
//!
//! Order: the total sums the rates in ascending order of value, so the same
//! segments in any order give the same bits; the listing takes rates in
//! descending order and lists a tie whole, so it too is a function of the
//! set of segments, never of their order.
//!
//! Contents:
//! - `pub fn fitOf(failed: f64, lifetime_h: f64) f64`
//! - `pub fn budgetInto(gpa: Allocator, fit: []const f64, max_fit: f64, listed: *std.ArrayList(u32)) Allocator.Error!f64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

/// FIT of a segment that fails with probability `failed` within
/// `lifetime_h` hours: its mean rate over that lifetime, `10⁹ F / t`.
pub fn fitOf(failed: f64, lifetime_h: f64) f64 {
    assert(failed >= 0.0 and failed <= 1.0);
    assert(lifetime_h > 0.0 and std.math.isFinite(lifetime_h));
    return 1e9 * failed / lifetime_h;
}

/// The chip's FIT, the sum of `fit`; when it is over `max_fit`, `listed`
/// gets the segments that spend most of it: by descending rate, those
/// above an even share of the budget (`max_fit / fit.len`) until the
/// listed ones carry over half the total, a tie listed whole. Otherwise
/// `listed` is left empty.
pub fn budgetInto(gpa: Allocator, fit: []const f64, max_fit: f64, listed: *std.ArrayList(u32)) Allocator.Error!f64 {
    assert(max_fit >= 0.0);
    listed.clearRetainingCapacity();
    const order = try gpa.alloc(u32, fit.len);
    defer gpa.free(order);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sort(u32, order, fit, descending);
    var total: f64 = 0.0;
    var k = order.len;
    while (k > 0) : (k -= 1) total += fit[order[k - 1]];
    if (!(total > max_fit)) return total;
    const share = max_fit / @as(f64, @floatFromInt(fit.len));
    var carried: f64 = 0.0;
    for (order) |segment| {
        const rate = fit[segment];
        const tie = listed.items.len > 0 and rate == fit[listed.items[listed.items.len - 1]];
        if (!tie and (carried > total / 2.0 or rate <= share)) break;
        try listed.append(gpa, segment);
        carried += rate;
    }
    assert(listed.items.len > 0);
    return total;
}

// ---- private ----

/// Descending by rate, ties by index (which the listing never lets matter).
fn descending(fit: []const f64, a: u32, b: u32) bool {
    if (fit[a] != fit[b]) return fit[a] > fit[b];
    return a < b;
}
