//! The tree far field (extract.tree, PEX-005's panel cap and cost, report
//! P05) against the dense rows it replaces: every row within the bound the
//! tree states, the bound itself under its closed-form ceiling, the bits
//! the same at any thread count, the near pairs it finds equal to the
//! pairwise scan's, and a capacitance solved through the tree against the
//! same solve through the dense rows.
//!
//! The panels are a real mesh (three combs over three layers, so near
//! pairs, images and every face orientation occur) with random charges of
//! both signs; the dense rows (`Far.dense`) sum every far pair one by one,
//! the oracle.
//!
//! Contents: helpers `meshOf`, `combs`; then the tests.

const std = @import("std");
const testing = std.testing;
const extract = @import("extract");
const testgen = @import("testgen");
const paths = @import("paths");
const fixture = @import("fixture.zig");
const Box = fixture.Box;
const Case = fixture.Case;
const matvec = extract.matvec;
const tree = extract.tree;
const gpa = testing.allocator;

// ---- private ----

/// Three combs, net `k` on layer `2k % 3`, each a rail and four fingers.
fn combs() [15]Box {
    var out: [15]Box = undefined;
    for (0..3) |k| {
        const y: i64 = @intCast(k * 3_000);
        const layer: u16 = @intCast((2 * k) % 3);
        out[5 * k] = .{ .layer = layer, .net = @intCast(k), .r = .{ 0, y, 8_000, y + 500 } };
        for (0..4) |f| {
            const x: i64 = @intCast(f * 2_000);
            out[5 * k + 1 + f] = .{ .layer = layer, .net = @intCast(k), .r = .{ x, y + 500, x + 500, y + 3_500 } };
        }
    }
    return out;
}

/// The mesh of `combs` at a 600 nm edge (250 slow), graded once.
fn meshOf(out: *extract.mesh.Mesh) !void {
    var c = try Case.init(&combs(), &.{}, 3);
    defer c.deinit();
    var refused: @import("geom").LayerId = undefined;
    try extract.mesh.buildInto(gpa, &c.store, &c.nets, &.{}, &.{ 0, 1, 2 }, fixture.coarse.stack(), .{ .max_edge = if (paths.slow_tests) 250 else 600, .proximity_refine = 0, .max_panels = 1 << 20, .grading = 1 }, fixture.grid, out, &refused);
}

test "every tree row is within its stated bound of the dense row" {
    // Oracle: the dense rows, every far pair summed one by one, and the
    // multipole remainder bound (tree.zig's module doc): per row,
    // `|tree − dense| ≤ Σ_accepted |x|·(b/r)³/(r − b)` (`boundRow`), plus
    // the round-off of summing the row (1e-12 of its absolute far field);
    // and the bound under `θ³(1 + θ)/(1 − θ)` times that absolute field
    // (a panel is at most `b` farther than its cell's centre), at three
    // `θ`. Fails if a near pair is summed twice or a cell is accepted that
    // holds one. The bound is a hundred times the error seen here, so a
    // wrong second moment passes under it: the next test holds the moments.
    var m: extract.mesh.Mesh = .empty;
    defer m.deinit(gpa);
    try meshOf(&m);
    const n = m.panel.len;
    try testing.expect(n > 1_000);
    var dense = try matvec.Potential.init(gpa, 4, m.panel.slice(), m.epsilon.items, @intCast(n), .dense);
    defer dense.deinit(gpa);
    var rng: testgen.Rng = .init(0x7ee);
    const x = try gpa.alloc(f64, n);
    defer gpa.free(x);
    for (x) |*v| v.* = rng.unit() * 2e-15 - 1e-15;
    const abs_x = try gpa.alloc(f64, n);
    defer gpa.free(abs_x);
    for (abs_x, x) |*a, v| a.* = @abs(v);
    const want = try gpa.alloc(f64, n);
    defer gpa.free(want);
    dense.apply(x, want);
    // The absolute far field: every far pair's |x|/r plus its |x|/r̄, as a
    // dense row of the same columns would sum it with no image sign.
    const absolute = try gpa.alloc(f64, n);
    defer gpa.free(absolute);
    const c = dense.cols();
    for (absolute, 0..) |*a, i| {
        var sum: f64 = 0.0;
        for (0..n) |j| {
            const dx = c.cx[i] - c.cx[j];
            const dy = c.cy[i] - c.cy[j];
            const dz = c.cz[i] - c.cz[j];
            const iz = c.cz[i] + c.cz[j];
            const r2 = dx * dx + dy * dy + dz * dz;
            const limit = c.factor * (c.half_diagonal[i] + c.half_diagonal[j]);
            if (r2 < limit * limit) continue;
            sum += abs_x[j] / @sqrt(r2) + abs_x[j] / @sqrt(dx * dx + dy * dy + iz * iz);
        }
        a.* = sum;
    }
    const got = try gpa.alloc(f64, n);
    defer gpa.free(got);
    for ([_]f64{ 0.15, tree.default_theta, 0.5 }) |theta| {
        var fast = try matvec.Potential.init(gpa, 4, m.panel.slice(), m.epsilon.items, @intCast(n), .tree);
        defer fast.deinit(gpa);
        try fast.tree.?.buildInto(gpa, fast.cx, fast.cy, fast.cz, fast.half_diagonal, theta);
        fast.apply(x, got);
        const t = &fast.tree.?;
        t.momentsOf(fast.cx, fast.cy, fast.cz, abs_x);
        const ceiling = std.math.pow(f64, theta, 3) * (1.0 + theta) / (1.0 - theta);
        var worst: f64 = 0.0;
        for (0..n) |i| {
            const k = c.k[i];
            const bound = k * tree.boundRow(t, fast.cols(), i, abs_x);
            const gap = @abs(got[i] - want[i]);
            try testing.expect(gap <= bound + 1e-12 * k * absolute[i]);
            try testing.expect(bound <= ceiling * k * absolute[i]);
            worst = @max(worst, gap / (k * absolute[i]));
        }
        // The bound is a worst case; the error itself is far under it.
        try testing.expect(worst < ceiling);
    }
}

test "the tree's error falls as the fourth power of the distance" {
    // Oracle: the order of the truncation, against the charges summed one by
    // one. An expansion cut after the quadrupole errs as r^-4, so twice the
    // distance divides the largest error over eight directions by about 16;
    // a wrong second moment errs as r^-3 (8), a wrong dipole as r^-2 (4).
    // 128 charges of one sign in a cube of side 2, one cell to rows 20 and
    // 40 away and split along all three axes, so every second moment is
    // shifted: on the plane, where the image's own moments count, and 100
    // above it, where the image no longer cancels an error in the moments
    // along the plane.
    const charges = 128;
    const directions = 8;
    const small: [charges + 2 * directions]f64 = @splat(0.01);
    var rng: testgen.Rng = .init(0x7f1);
    for ([2]f64{ 0.0, 100.0 }) |height| {
        var at: [3][charges + 2 * directions]f64 = undefined;
        for (0..charges) |j| {
            at[0][j] = 2.0 * rng.unit() - 1.0;
            at[1][j] = 2.0 * rng.unit() - 1.0;
            at[2][j] = height + 2.0 * rng.unit();
        }
        for ([2]f64{ 20.0, 40.0 }, 0..) |r, ring| for (0..directions) |k| {
            const i = charges + ring * directions + k;
            const steep = k % 2 == 0;
            at[0][i] = r * @as(f64, if (steep) 0.6 else 0.8) * @as(f64, if (k & 2 == 0) 1.0 else -1.0);
            at[1][i] = r * @as(f64, if (steep) 0.48 else 0.36) * @as(f64, if (k & 4 == 0) 1.0 else -1.0);
            at[2][i] = height + r * @as(f64, if (steep) 0.64 else 0.48);
        };
        var x: [charges]f64 = undefined;
        for (&x) |*v| v.* = rng.unit();
        var t: tree.Tree = .empty;
        defer t.deinit(gpa);
        try t.buildInto(gpa, at[0][0..charges], at[1][0..charges], at[2][0..charges], small[0..charges], tree.default_theta);
        try testing.expect(t.cellCount() > 1);
        t.momentsOf(at[0][0..charges], at[1][0..charges], at[2][0..charges], &x);
        const c = .{ .cx = &at[0], .cy = &at[1], .cz = &at[2], .half_diagonal = &small, .factor = @as(f64, 1.0) };
        var worst: [2]f64 = @splat(0.0);
        for (&worst, 0..) |*w, ring| for (0..directions) |k| {
            const i = charges + ring * directions + k;
            var exact: f64 = 0.0;
            for (x, 0..) |q, j| {
                const plane = (at[0][i] - at[0][j]) * (at[0][i] - at[0][j]) + (at[1][i] - at[1][j]) * (at[1][i] - at[1][j]);
                exact += q / @sqrt(plane + (at[2][i] - at[2][j]) * (at[2][i] - at[2][j]));
                exact -= q / @sqrt(plane + (at[2][i] + at[2][j]) * (at[2][i] + at[2][j]));
            }
            w.* = @max(w.*, @abs(tree.farRow(&t, c, i, &x) - exact));
        };
        try testing.expect(worst[0] > 12.5 * worst[1]);
    }
}

test "the tree's rows are the same bytes at any thread count" {
    // Oracle: determinism. Each row walks the tree in one fixed order and
    // writes only itself, so 1 thread and 4 give the same bytes.
    var m: extract.mesh.Mesh = .empty;
    defer m.deinit(gpa);
    try meshOf(&m);
    const n = m.panel.len;
    var rng: testgen.Rng = .init(0x7ef);
    const x = try gpa.alloc(f64, n);
    defer gpa.free(x);
    for (x) |*v| v.* = rng.unit() - 0.5;
    var out: [2][]f64 = undefined;
    for (&out, [_]u16{ 1, 4 }) |*o, threads| {
        var p = try matvec.Potential.init(gpa, threads, m.panel.slice(), m.epsilon.items, @intCast(n), .tree);
        defer p.deinit(gpa);
        o.* = try gpa.alloc(f64, n);
        p.apply(x, o.*);
    }
    defer for (out) |o| gpa.free(o);
    try testing.expectEqualSlices(u64, @ptrCast(out[0]), @ptrCast(out[1]));
}

test "the tree finds exactly the near pairs the scan does" {
    // Oracle: reference implementation, the scan of every pair
    // (`Far.dense`): the tree's walk lists the same columns and so the same
    // exact entries, bit for bit. Fails if a cell is pruned that holds a
    // near pair, or a pair is listed twice or out of order.
    var m: extract.mesh.Mesh = .empty;
    defer m.deinit(gpa);
    try meshOf(&m);
    const n: u32 = @intCast(m.panel.len);
    var dense = try matvec.Potential.init(gpa, 4, m.panel.slice(), m.epsilon.items, n, .dense);
    defer dense.deinit(gpa);
    var walked = try matvec.Potential.init(gpa, 4, m.panel.slice(), m.epsilon.items, n, .tree);
    defer walked.deinit(gpa);
    try testing.expectEqualSlices(u32, dense.near.start.items, walked.near.start.items);
    try testing.expectEqualSlices(u32, dense.near.column.items, walked.near.column.items);
    try testing.expectEqualSlices(u64, @ptrCast(dense.near.value.items), @ptrCast(walked.near.value.items));
}

test "a capacitance solved through the tree is within its bound of the dense one" {
    // Oracle: the dense solve of the same mesh, the same GMRES. The combs'
    // Maxwell matrix through the tree and through the dense rows differ,
    // relative to the diagonals, by less than `tree_reciprocity`, the
    // tree's stated worst case.
    var m: extract.mesh.Mesh = .empty;
    defer m.deinit(gpa);
    try meshOf(&m);
    const n: u32 = @intCast(m.panel.len);
    var matrices: [2][9]f64 = undefined;
    for (&matrices, [_]matvec.Far{ .dense, .tree }) |*matrix, far| {
        var p = try matvec.Potential.init(gpa, 4, m.panel.slice(), m.epsilon.items, n, far);
        defer p.deinit(gpa);
        const Op = struct {
            p: *const matvec.Potential,
            pub fn apply(o: *@This(), x: []const f64, y: []f64) void {
                o.p.apply(x, y);
            }
        };
        var op: Op = .{ .p = &p };
        var ws: extract.solve.Workspace = .empty;
        defer ws.deinit(gpa);
        const rhs = try gpa.alloc(f64, n);
        defer gpa.free(rhs);
        const q = try gpa.alloc(f64, n);
        defer gpa.free(q);
        for (0..3) |col| {
            for (rhs, m.panel.items(.conductor)) |*r, c| r.* = if (c == col) 1.0 else 0.0;
            @memset(q, 0.0);
            var failure: extract.solve.Failure = .{};
            _ = try extract.solve.refine(gpa, &op, rhs, .default, q, &ws, &failure);
            for (0..3) |row| {
                var total: f64 = 0.0;
                for (q, m.panel.items(.conductor)) |v, c| total += if (c == row) v else 0.0;
                matrix[row * 3 + col] = total;
            }
        }
    }
    const gap = extract.estimate.change(&matrices[0], &matrices[1], 3);
    try testing.expect(gap > 0.0 and gap < extract.capacitance.tree_reciprocity);
}
