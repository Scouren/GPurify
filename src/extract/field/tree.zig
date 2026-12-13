//! The potential rows' far field by a tree of cells, each cell's charges
//! (and their images in the substrate) expanded to the quadrupole about its
//! centre: `P x` in O(P log P) per product where the dense rows take P².
//! In: the panels' centroids and half-diagonals, the near-pair factor, the
//! acceptance parameter `theta`. Out: each row's far-field sum, the sum the
//! dense rows (`matvec.potentialDense`) form exactly, to the bound below.
//!
//! The tree halves its panels at the median of their longest axis until a
//! cell holds `leaf` or fewer; every split is by a total order (coordinate,
//! then index), so the tree, every row's traversal and every row's bits are
//! the same at any thread count. Each product first sums every cell's
//! moments upward (`q`, the dipole `d`, the second moments `t`, about the
//! cell's centre), then each row walks the tree from the root: a cell is
//! accepted when its spread `b` (the largest centroid distance from its
//! centre) is under `theta` times its distance `r` from the row's centroid
//! and it holds none of the row's near pairs (`r − b` at least the near
//! limit with its largest panel), and its image likewise against the image
//! distance; an accepted cell adds its expansion, a leaf that is not adds
//! its far panels one by one, and anything else opens its children.
//!
//! The bound (Greengard and Rokhlin, J. Comput. Phys. 73, 1987, for the
//! remainder of a multipole series): the expansion of point charges `x_j`
//! within `b` of a centre, cut after the quadrupole, errs at distance
//! `r > b` by at most `Σ|x_j| · (b/r)³ / (r − b)`. Every accepted cell has
//! `b < θ r`, and each of its panels is within `r + b` of the row, so a
//! row's far field errs by at most `Σ_accepted Σ|x_j| (b/r)³/(r − b)`
//! (`boundRow`), under `θ³(1 + θ)/(1 − θ)` times the row's far field with
//! every charge's magnitude: 1.2 % at the default `θ`.
//!
//! Contents:
//! - `pub const default_theta: f64`, `pub const leaf: u32`
//! - `pub const Tree = struct`, `Tree.empty`, `deinit`,
//!   `buildInto(t: *Tree, gpa: Allocator, cx: []const f64, cy: []const f64, cz: []const f64, half_diagonal: []const f64, theta: f64) Allocator.Error!void`,
//!   `momentsOf(t: *const Tree, cx: []const f64, cy: []const f64, cz: []const f64, x: []const f64) void`, `cellCount(t) usize`
//! - `pub fn farRow(t: *const Tree, c: anytype, i: usize, x: []const f64) f64`
//! - `pub fn boundRow(t: *const Tree, c: anytype, i: usize, x: []const f64) f64`
//! - `pub fn nearRow(t: *const Tree, c: anytype, i: usize, out: ?[]u32) u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const near_mod = @import("near.zig");

/// The acceptance parameter the field solve uses: `θ³(1 + θ)/(1 − θ)`, the
/// bound's worst case relative to the row's absolute far field, is 1.2 %;
/// a row's measured error is far under it (tests/extract/tree.zig).
pub const default_theta: f64 = 0.2;

/// Most panels in a leaf cell.
pub const leaf: u32 = 16;

/// The cells, preorder (a parent before its children), as columns; cell 0
/// is the root. Invariant: a leaf (`left == none`) holds
/// `order[first..end]`; an inner cell's two children split its range.
/// The moment columns are scratch every product rewrites.
pub const Tree = struct {
    /// Panels in tree order.
    order: std.ArrayList(u32) = .empty,
    first: std.ArrayList(u32) = .empty,
    end: std.ArrayList(u32) = .empty,
    left: std.ArrayList(u32) = .empty,
    right: std.ArrayList(u32) = .empty,
    /// The centre of the cell's centroids' bounding box, metres.
    centre: [3]std.ArrayList(f64) = @splat(.empty),
    /// The largest distance of a centroid from the centre.
    spread: std.ArrayList(f64) = .empty,
    /// The largest half-diagonal of a panel in the cell.
    reach: std.ArrayList(f64) = .empty,
    /// Per product: the charge, the dipole (x, y, z) and the second moments
    /// (xx, yy, zz, xy, xz, yz) about the centre, then the absolute charge.
    moment: [11]std.ArrayList(f64) = @splat(.empty),
    theta: f64 = default_theta,

    pub const empty: Tree = .{};

    pub fn deinit(t: *Tree, gpa: Allocator) void {
        t.order.deinit(gpa);
        t.first.deinit(gpa);
        t.end.deinit(gpa);
        t.left.deinit(gpa);
        t.right.deinit(gpa);
        for (&t.centre) |*c| c.deinit(gpa);
        t.spread.deinit(gpa);
        t.reach.deinit(gpa);
        for (&t.moment) |*m| m.deinit(gpa);
    }

    pub fn cellCount(t: *const Tree) usize {
        return t.first.items.len;
    }

    /// The tree over `n` panels (cleared first), acceptance `theta` in
    /// (0, 1). O(P log² P).
    pub fn buildInto(t: *Tree, gpa: Allocator, cx: []const f64, cy: []const f64, cz: []const f64, half_diagonal: []const f64, theta: f64) Allocator.Error!void {
        const n = cx.len;
        assert(cy.len == n and cz.len == n and half_diagonal.len == n);
        assert(theta > 0.0 and theta < 1.0 and n < none);
        t.theta = theta;
        t.order.clearRetainingCapacity();
        try t.order.ensureTotalCapacity(gpa, n);
        for (0..n) |i| t.order.appendAssumeCapacity(@intCast(i));
        inline for (.{ &t.first, &t.end, &t.left, &t.right, &t.spread, &t.reach }) |col| col.clearRetainingCapacity();
        for (&t.centre) |*c| c.clearRetainingCapacity();
        if (n == 0) return;
        const columns = [3][]const f64{ cx, cy, cz };
        // Preorder by an explicit stack of (cell, depth); a cell's children
        // are appended when it is split, so a parent precedes them.
        _ = try t.appendCell(gpa, 0, @intCast(n));
        var stack: [max_depth + 2]struct { cell: u32, depth: u32 } = undefined;
        var top: usize = 1;
        stack[0] = .{ .cell = 0, .depth = 0 };
        while (top > 0) {
            top -= 1;
            const at = stack[top];
            const from = t.first.items[at.cell];
            const to = t.end.items[at.cell];
            // Bounding box, centre, spread and reach of the cell's panels.
            var lo: [3]f64 = @splat(std.math.inf(f64));
            var hi: [3]f64 = @splat(-std.math.inf(f64));
            var reach: f64 = 0.0;
            for (t.order.items[from..to]) |p| {
                for (columns, 0..) |col, axis| {
                    lo[axis] = @min(lo[axis], col[p]);
                    hi[axis] = @max(hi[axis], col[p]);
                }
                reach = @max(reach, half_diagonal[p]);
            }
            var spread: f64 = 0.0;
            for (0..3) |axis| t.centre[axis].items[at.cell] = (lo[axis] + hi[axis]) / 2.0;
            for (t.order.items[from..to]) |p| {
                var d2: f64 = 0.0;
                for (columns, 0..) |col, axis| d2 += (col[p] - t.centre[axis].items[at.cell]) * (col[p] - t.centre[axis].items[at.cell]);
                spread = @max(spread, @sqrt(d2));
            }
            t.spread.items[at.cell] = spread;
            t.reach.items[at.cell] = reach;
            if (to - from <= leaf or at.depth >= max_depth) continue;
            // Split at the median of the longest axis, ties by panel index.
            var axis: usize = 0;
            for (1..3) |a| {
                if (hi[a] - lo[a] > hi[axis] - lo[axis]) axis = a;
            }
            const Ctx = struct {
                col: []const f64,
                fn lessThan(c: @This(), a: u32, b: u32) bool {
                    if (c.col[a] != c.col[b]) return c.col[a] < c.col[b];
                    return a < b;
                }
            };
            std.mem.sort(u32, t.order.items[from..to], Ctx{ .col = columns[axis] }, Ctx.lessThan);
            const mid = from + (to - from) / 2;
            const l = try t.appendCell(gpa, from, mid);
            const r = try t.appendCell(gpa, mid, to);
            t.left.items[at.cell] = l;
            t.right.items[at.cell] = r;
            assert(top + 2 <= stack.len);
            stack[top] = .{ .cell = r, .depth = at.depth + 1 };
            stack[top + 1] = .{ .cell = l, .depth = at.depth + 1 };
            top += 2;
        }
        for (&t.moment) |*m| try m.resize(gpa, t.cellCount());
        assert(t.spread.items.len == t.cellCount());
    }

    /// Every cell's moments of `x`, about its centre: leaves from their
    /// panels in tree order, inner cells from their children shifted to
    /// their centre, children before parents (reverse preorder).
    pub fn momentsOf(t: *const Tree, cx: []const f64, cy: []const f64, cz: []const f64, x: []const f64) void {
        assert(x.len >= cx.len and cx.len == t.order.items.len);
        const m = &t.moment;
        var cell = t.cellCount();
        while (cell > 0) {
            cell -= 1;
            var s: [11]f64 = @splat(0.0);
            const c = [3]f64{ t.centre[0].items[cell], t.centre[1].items[cell], t.centre[2].items[cell] };
            if (t.left.items[cell] == none) {
                for (t.order.items[t.first.items[cell]..t.end.items[cell]]) |p| {
                    const q = x[p];
                    accumulate(&s, q, @abs(q), .{ 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 }, .{ cx[p] - c[0], cy[p] - c[1], cz[p] - c[2] });
                }
            } else {
                for ([2]u32{ t.left.items[cell], t.right.items[cell] }) |child| {
                    var d: [3]f64 = undefined;
                    for (&d, 0..) |*v, axis| v.* = t.centre[axis].items[child] - c[axis];
                    var child_m: [11]f64 = undefined;
                    for (&child_m, m) |*v, col| v.* = col.items[child];
                    shift(&s, child_m, d);
                }
            }
            for (m, s) |col, v| col.items[cell] = v;
        }
    }

    // ---- private ----

    fn appendCell(t: *Tree, gpa: Allocator, from: u32, to: u32) Allocator.Error!u32 {
        const cell: u32 = @intCast(t.first.items.len);
        try t.first.append(gpa, from);
        try t.end.append(gpa, to);
        try t.left.append(gpa, none);
        try t.right.append(gpa, none);
        for (&t.centre) |*c| try c.append(gpa, 0.0);
        try t.spread.append(gpa, 0.0);
        try t.reach.append(gpa, 0.0);
        return cell;
    }
};

/// Most cells deep: the median split halves a cell, so a tree of 2³² panels
/// is 28 deep.
const max_depth = 40;

/// No child.
const none: u32 = std.math.maxInt(u32);

const Mode = enum { sum, bound };

/// Which of a cell's two fields, its own and its image's, a walk still owes.
const Owe = packed struct(u2) { direct: bool, image: bool };

/// Row `i`'s far field from the tree: what `matvec.potentialDense` sums
/// over every far pair (`1/r` to each far panel less `1/r̄` to its image,
/// times its charge), to the module's bound; the caller scales it by the
/// kernel constant. `c` holds the panels' `cx`, `cy`, `cz`,
/// `half_diagonal` columns and the near `factor`; the moments must be
/// `momentsOf` this `x`. The traversal order is fixed, so are the bits.
pub fn farRow(t: *const Tree, c: anytype, i: usize, x: []const f64) f64 {
    return walk(t, c, i, x, .sum);
}

/// Row `i`'s bound on `|farRow − dense|`: `Σ |x|·(b/r)³/(r − b)` over the
/// cells and images the walk accepts.
pub fn boundRow(t: *const Tree, c: anytype, i: usize, x: []const f64) f64 {
    return walk(t, c, i, x, .bound);
}

/// Row `i`'s near pairs, `i` itself among them: every `j` with
/// `near.within` true for the pair, found by a walk that skips each cell
/// whose every panel is at least the near limit away (`r − b` against its
/// largest panel). Writes them ascending into `out` when given (exactly the
/// count long) and returns the count: O(log P) cells and the near panels'
/// leaves, where testing every panel is O(P).
pub fn nearRow(t: *const Tree, c: anytype, i: usize, out: ?[]u32) u32 {
    if (t.cellCount() == 0) return 0;
    var found: u32 = 0;
    var stack: [max_depth + 2]u32 = undefined;
    var top: usize = 1;
    stack[0] = 0;
    while (top > 0) {
        top -= 1;
        const cell = stack[top];
        var r2: f64 = 0.0;
        for (0..3) |axis| {
            const d = [3]f64{ c.cx[i], c.cy[i], c.cz[i] };
            r2 += (d[axis] - t.centre[axis].items[cell]) * (d[axis] - t.centre[axis].items[cell]);
        }
        const clear = @sqrt(r2) - t.spread.items[cell] >= c.factor * (c.half_diagonal[i] + t.reach.items[cell]) * (1.0 + 1e-12);
        if (clear) continue;
        if (t.left.items[cell] == none) {
            for (t.order.items[t.first.items[cell]..t.end.items[cell]]) |j| {
                // The sum in `near.near`'s order, so the same pairs are near.
                const dx = c.cx[i] - c.cx[j];
                const dy = c.cy[i] - c.cy[j];
                const dz = c.cz[i] - c.cz[j];
                if (j != i and !near_mod.within(dx * dx + dy * dy + dz * dz, c.half_diagonal[i], c.half_diagonal[j], c.factor)) continue;
                if (out) |o| o[found] = j;
                found += 1;
            }
            continue;
        }
        assert(top + 2 <= stack.len);
        stack[top] = t.right.items[cell];
        stack[top + 1] = t.left.items[cell];
        top += 2;
    }
    if (out) |o| {
        assert(o.len == found);
        std.mem.sortUnstable(u32, o, {}, std.sort.asc(u32));
    }
    return found;
}

// ---- private ----

fn walk(t: *const Tree, c: anytype, i: usize, x: []const f64, comptime mode: Mode) f64 {
    if (t.cellCount() == 0) return 0.0;
    const p = [3]f64{ c.cx[i], c.cy[i], c.cz[i] };
    const hd = c.half_diagonal[i];
    var total: f64 = 0.0;
    var stack: [2 * max_depth + 2]struct { cell: u32, owe: Owe } = undefined;
    var top: usize = 1;
    stack[0] = .{ .cell = 0, .owe = .{ .direct = true, .image = true } };
    while (top > 0) {
        top -= 1;
        const at = stack[top];
        const cell = at.cell;
        const centre = [3]f64{ t.centre[0].items[cell], t.centre[1].items[cell], t.centre[2].items[cell] };
        const b = t.spread.items[cell];
        const dx = p[0] - centre[0];
        const dy = p[1] - centre[1];
        const plane = dx * dx + dy * dy;
        const r = @sqrt(plane + (p[2] - centre[2]) * (p[2] - centre[2]));
        const r_image = @sqrt(plane + (p[2] + centre[2]) * (p[2] + centre[2]));
        // No near pair of the row in the cell: every panel is at least the
        // near limit with the cell's largest panel away.
        const far = r - b >= c.factor * (hd + t.reach.items[cell]) * (1.0 + 1e-12);
        var owe = at.owe;
        if (owe.direct and far and b < t.theta * r) {
            total += switch (mode) {
                .sum => expansion(t, cell, .{ dx, dy, p[2] - centre[2] }, false),
                .bound => t.moment[10].items[cell] * std.math.pow(f64, b / r, 3) / (r - b),
            };
            owe.direct = false;
        }
        if (owe.image and far and b < t.theta * r_image) {
            total += switch (mode) {
                .sum => expansion(t, cell, .{ dx, dy, p[2] + centre[2] }, true),
                .bound => t.moment[10].items[cell] * std.math.pow(f64, b / r_image, 3) / (r_image - b),
            };
            owe.image = false;
        }
        if (!owe.direct and !owe.image) continue;
        if (t.left.items[cell] == none) {
            if (mode == .sum) total += leafSum(t, c, cell, i, x, owe);
            continue;
        }
        assert(top + 2 <= stack.len);
        stack[top] = .{ .cell = t.right.items[cell], .owe = owe };
        stack[top + 1] = .{ .cell = t.left.items[cell], .owe = owe };
        top += 2;
    }
    return total;
}

/// The far panels of a leaf, one by one: `x_j (1/r − 1/r̄)`, the parts the
/// walk still owes, skipping the row's own panel and its near pairs as the
/// dense rows do.
fn leafSum(t: *const Tree, c: anytype, cell: u32, i: usize, x: []const f64, owe: Owe) f64 {
    var sum: f64 = 0.0;
    for (t.order.items[t.first.items[cell]..t.end.items[cell]]) |j| {
        const dx = c.cx[i] - c.cx[j];
        const dy = c.cy[i] - c.cy[j];
        const dz = c.cz[i] - c.cz[j];
        const image_z = c.cz[i] + c.cz[j];
        const plane = dx * dx + dy * dy;
        const r2 = plane + dz * dz;
        if (near_mod.within(r2, c.half_diagonal[i], c.half_diagonal[j], c.factor)) continue;
        if (owe.direct) sum += x[j] / @sqrt(r2);
        if (owe.image) sum -= x[j] / @sqrt(plane + image_z * image_z);
    }
    return sum;
}

/// A cell's expansion at offset `d` from its centre (or from its image's,
/// with `mirror`): `q/r + d·D/r³ + ½ Σ T_kl (3 d_k d_l − r² δ_kl)/r⁵`; the
/// image's charges are the cell's negated, its z moments mirrored.
fn expansion(t: *const Tree, cell: u32, d: [3]f64, mirror: bool) f64 {
    const m = &t.moment;
    const sz: f64 = if (mirror) -1.0 else 1.0;
    const sign: f64 = if (mirror) -1.0 else 1.0;
    const q = m[0].items[cell];
    const dip = [3]f64{ m[1].items[cell], m[2].items[cell], sz * m[3].items[cell] };
    // xx, yy, zz, xy, xz, yz; an odd count of z flips with the mirror.
    const sec = [6]f64{ m[4].items[cell], m[5].items[cell], m[6].items[cell], m[7].items[cell], sz * m[8].items[cell], sz * m[9].items[cell] };
    const r2 = d[0] * d[0] + d[1] * d[1] + d[2] * d[2];
    const r = @sqrt(r2);
    const inv = 1.0 / r;
    const inv3 = inv / r2;
    const inv5 = inv3 / r2;
    const dipole = (dip[0] * d[0] + dip[1] * d[1] + dip[2] * d[2]) * inv3;
    const quad = 0.5 * inv5 * (sec[0] * (3.0 * d[0] * d[0] - r2) + sec[1] * (3.0 * d[1] * d[1] - r2) + sec[2] * (3.0 * d[2] * d[2] - r2) +
        6.0 * (sec[3] * d[0] * d[1] + sec[4] * d[0] * d[2] + sec[5] * d[1] * d[2]));
    return sign * (q * inv + dipole + quad);
}

/// Adds a charge `q` (magnitude `a`) at offset `o` from the centre, with
/// its own second moments `own`, to the moments `s`.
fn accumulate(s: *[11]f64, q: f64, a: f64, own: [6]f64, o: [3]f64) void {
    s[0] += q;
    for (0..3) |k| s[1 + k] += q * o[k];
    s[4] += q * o[0] * o[0] + own[0];
    s[5] += q * o[1] * o[1] + own[1];
    s[6] += q * o[2] * o[2] + own[2];
    s[7] += q * o[0] * o[1] + own[3];
    s[8] += q * o[0] * o[2] + own[4];
    s[9] += q * o[1] * o[2] + own[5];
    s[10] += a;
}

/// Adds a child's moments `m`, about a centre `d` from the parent's, to the
/// parent's moments `s`: the parallel-axis shift.
fn shift(s: *[11]f64, m: [11]f64, d: [3]f64) void {
    const q = m[0];
    s[0] += q;
    for (0..3) |k| s[1 + k] += m[1 + k] + q * d[k];
    const pairs = [6][2]usize{ .{ 0, 0 }, .{ 1, 1 }, .{ 2, 2 }, .{ 0, 1 }, .{ 0, 2 }, .{ 1, 2 } };
    for (pairs, 0..) |kl, e| {
        const k = kl[0];
        const l = kl[1];
        s[4 + e] += m[4 + e] + m[1 + k] * d[l] + m[1 + l] * d[k] + q * d[k] * d[l];
    }
    s[10] += m[10];
}
