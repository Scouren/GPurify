//! LELE decomposition conflicts (D43): the two-mask split of a layer at its
//! same-mask space, each component no split exists for named by one odd
//! cycle of its figures, edge by edge, with the edge to widen. In: one
//! layer. Out: per odd cycle, one finding per edge, the hint edge's
//! carrying the fix. The split and its cycles are geom `leleInto`'s; the
//! masks themselves are the deck's `lele` derived layers. Cites: Kahng et
//! al. 2008 (LELE layout decomposition as two-colouring); an odd cycle is
//! the certificate that no two-colouring exists.
//!
//! Contents:
//! - `pub fn leleConflict(c: *const Ctx, r: rows.LeleConflict) Error!Verdict`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const report = @import("../../report.zig");
const Verdict = report.Verdict;
const rects = @import("../../rects.zig");
const rows = @import("../rows.zig");
const scratch = @import("../scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;

/// The odd cycles of one layer's LELE split at same-mask space
/// `r.limit`. Touching shapes merge first; figures closer than the limit
/// (edge against edge) take different masks. Per component no split
/// exists for, one odd cycle, reported edge by edge in order around it:
/// each finding names the two figures (their first shapes) and their gap
/// (rounded down) against the limit, at the gap between their boxes, and
/// the finding of the cycle's widest edge carries the fix: by how much to
/// widen that gap to the same-mask space, which breaks the cycle. A cycle's
/// rows run consecutively, each row's second shape the next row's first,
/// the last's the first's. A figure's own notch is not read here (`notch`).
/// `examined` counts merged figures; an empty layer is skipped.
pub fn leleConflict(c: *const Ctx, r: rows.LeleConflict) Error!Verdict {
    assert(r.limit > 0);
    const shapes = c.store.polysOnLayer(r.layer);
    if (shapes.len() == 0) return .{ .outcome = .{ .skipped = .empty_layer }, .examined = 0 };
    if (!try scratch.mergedOwners(c, r.layer)) return .{ .outcome = .refused, .examined = shapes.len() };
    const figures = &c.s.p.layer_out;
    const boxes = figures.bboxes();
    const owners = c.s.owners.items;
    assert(boxes.len == owners.len);
    var found: geom.derive.Conflicts = .{};
    defer found.deinit(c.gpa);
    try geom.derive.leleInto(c.gpa, figures, r.limit, &found);
    for (0..found.count()) |k_| {
        const k: u32 = @intCast(k_);
        const cycle = found.cycle(k);
        const gaps = found.gaps(k);
        assert(cycle.len >= 3 and cycle.len % 2 == 1);
        for (cycle, gaps, 0..) |f, gap2, i| {
            const g = cycle[(i + 1) % cycle.len];
            const gap = geom.ops.isqrt(gap2);
            assert(gap < r.limit);
            try c.push(.{ .rule = c.rule, .layer = r.layer, .severity = .@"error", .at = rects.gapMidpoint(boxes[f], boxes[g]), .measured = .length(gap), .limit = .length(r.limit), .shape_a = owners[f], .shape_b = owners[g] });
            if (i == found.hint.items[k]) try c.out.setFix(c.gpa, c.out.len() - 1, .length(r.limit - gap));
        }
    }
    return scratch.ran(figures.len());
}
