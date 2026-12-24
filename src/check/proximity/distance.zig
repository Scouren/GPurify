//! The shared hot kernel of every spacing, enclosure and net rule: the exact
//! boundary distance of each candidate pair. In: a `GeometryStore`, the
//! candidate pairs and the rule's limit. Out: one squared distance per pair,
//! exact wherever it is below `limit²`, and never below `limit²` where the
//! exact value is not. Ported from crates/check/src/drc/rules/mod.rs
//! (`pair_distances_into`, `capped_distances`, `capped_dist2_*`).
//!
//! A row kernel: `cappedDist2` is one generic body per pair, integer-only
//! (every gap clamped to `2^26`, so `gx² + gy² <= 2^53` fits an `i64`), so the
//! CPU threads and the GPU give the same bits. The device root exports it as
//! `check_capped_dist2`; the CPU runs it over contiguous pair blocks, one
//! `std.Thread` per block (0.18 has no `std.Thread.Pool`). Rust used f64 lanes
//! for SIMD; integers are as exact and lower everywhere. A pair with a non-axis
//! edge reads -1 from the body and is measured on the host by
//! `rects.polyDist2`. The body tests every edge of one ring against every
//! edge of the other; the CPU bounds runs of a long ring's edges first
//! (`prunedDist2`), for the same bits.
//!
//! Contents:
//! - `pub const gap_cap: i64`
//! - `pub const Error = error{ OutOfMemory, SystemResources, ThreadQuotaExceeded, LockedMemoryLimitExceeded, Unexpected }`
//! - `pub fn pairDistancesInto(gpa: Allocator, device: Device, resident: ?*ResidentStore, store: *const GeometryStore, pairs: []const Pair, limit: Dbu, dists: *std.ArrayList(DbuArea)) Error!void`
//! - `pub fn cappedDistancesCpu(store: *const GeometryStore, pairs: []const Pair, threads: u16, out: []i64) error{ SystemResources, ThreadQuotaExceeded, LockedMemoryLimitExceeded, Unexpected }!void`
//! - `pub fn cappedDistancesGpu(gpa: Allocator, backend: Device.Backend, resident: ?*ResidentStore, store: *const GeometryStore, pairs: []const Pair, out: []i64) GpuError!void`, `pub const GpuError`
//! - `pub fn edgePairs(store: *const GeometryStore, pairs: []const Pair) u64`
//! - `pub fn cappedDist2(a: u32, b: u32, vert_start: anytype, vert_len: anytype, xs: anytype, ys: anytype) i64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const g = @import("gompute");
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const Device = geom.Device;
const GeometryStore = geom.GeometryStore;
const ResidentStore = geom.ResidentStore;
const Pair = geom.index.Pair;
const Ring = geom.Ring;
const polyDist2 = @import("../rects.zig").polyDist2;

/// Gaps are clamped here so `gx² + gy²` is exact in an `i64` (and in f64:
/// at most `2^53`). A limit at or past it takes the exact `i128` path. An
/// `i64` (a `Dbu`) spelled without `geom`: the device compile must reach no
/// `geom` declaration, or geom's own kernels export twice.
pub const gap_cap: i64 = 1 << 26;

pub const Error = Allocator.Error || std.Thread.SpawnError;

pub const GpuError = Allocator.Error || g.Error || error{
    /// This build carries no device artifact for the backend asked for.
    NotBuilt,
};

/// Lanes per device block.
const block = 256;

/// Edge pairs up to which `cappedDist2` tests them all: bounding the runs
/// of two rings costs about as much as this many tests.
const direct = 512;

/// A ring's edges are bounded in at most `runs_max` runs of `run_min` or
/// more, so a pair's bounds lie on the stack.
const runs_max = 64;
const run_min = 16;

/// A ring's edges in runs of `per`, the last one shorter, and each run's box.
const Runs = struct {
    box: [runs_max]Bbox,
    count: usize,
    per: usize,
    len: usize,
    rectilinear: bool,

    fn of(r: Ring) Runs {
        const n = r.xs.len;
        assert(n > 0);
        const per = @max(run_min, std.math.divCeil(usize, n, runs_max) catch unreachable);
        var out: Runs = .{ .box = undefined, .count = std.math.divCeil(usize, n, per) catch unreachable, .per = per, .len = n, .rectilinear = isRectilinear(0, @intCast(n), r.xs, r.ys) };
        assert(out.count <= runs_max);
        for (out.box[0..out.count], 0..) |*box, k| {
            const e = out.edges(k);
            box.* = .ofPoints(r.xs[e[0]..e[1]], r.ys[e[0]..e[1]]);
            // The run's last edge ends on the vertex after it.
            const next = if (e[1] == n) 0 else e[1];
            box.* = box.include(r.xs[next], r.ys[next]);
        }
        return out;
    }

    /// Run `k`'s edges: `[first, past]`.
    fn edges(r: *const Runs, k: usize) [2]usize {
        return .{ k * r.per, @min((k + 1) * r.per, r.len) };
    }
};

/// The runs of the last rings asked for, one per slot of the row's low
/// bits: a rail is in a pair with every shape along it, and reading all its
/// edges for each would cost the length of the block squared.
const RunMemo = struct {
    row: [16]u32 = @splat(std.math.maxInt(u32)),
    runs: [16]Runs = undefined,

    /// Row `row`'s runs, valid until the next call.
    fn of(m: *RunMemo, store: *const GeometryStore, row: u32) *const Runs {
        const slot = row % 16;
        if (m.row[slot] != row) {
            m.runs[slot] = .of(store.polyVerts(@fromBackingInt(row)));
            m.row[slot] = row;
        }
        return &m.runs[slot];
    }
};

/// Squared boundary distance for every pair, into `dists` (cleared and
/// refilled): exact below `limit²`, and never below `limit²` where the exact
/// value is not. Rectilinear pairs under a limit below `gap_cap` take the
/// row kernel, on the GPU when `device` says so and the work is at least
/// `device.min_work.resident` edge pairs, falling back to the CPU without a
/// driver; the answer is bit-identical either way. The GPU reads the store
/// from `resident` (uploaded on first use), or from a per-call upload when
/// it is null.
pub fn pairDistancesInto(gpa: Allocator, device: Device, resident: ?*ResidentStore, store: *const GeometryStore, pairs: []const Pair, limit: Dbu, dists: *std.ArrayList(DbuArea)) Error!void {
    assert(limit >= 0);
    try dists.resize(gpa, pairs.len);
    if (limit >= gap_cap) {
        for (dists.items, pairs) |*d, p| d.* = polyDist2(store, p.a, p.b);
        return;
    }
    const capped = try gpa.alloc(i64, pairs.len);
    defer gpa.free(capped);
    const on_gpu = switch (device.backend) {
        .cpu => false,
        .cuda, .hip => edgePairs(store, pairs) >= device.min_work.resident,
    };
    const done = on_gpu and if (cappedDistancesGpu(gpa, device.backend, resident, store, pairs, capped)) true else |_| false;
    if (!done) try cappedDistancesCpu(store, pairs, device.threads, capped);
    for (dists.items, capped, pairs) |*d, c, p| d.* = if (c >= 0) c else polyDist2(store, p.a, p.b);
}

/// `cappedDist2` over every pair, into `out`, on `threads` CPU threads over
/// contiguous blocks (the caller's thread takes the first).
pub fn cappedDistancesCpu(store: *const GeometryStore, pairs: []const Pair, threads: u16, out: []i64) std.Thread.SpawnError!void {
    assert(out.len == pairs.len);
    // A thread under ~1k pairs costs more to spawn than it saves.
    const blocks: usize = @max(1, @min(threads, pairs.len / 1024));
    var workers: [64]std.Thread = undefined;
    const spawned = @min(blocks, workers.len) - 1;
    var started: usize = 0;
    defer for (workers[0..started]) |w| w.join();
    const per = std.math.divCeil(usize, pairs.len, spawned + 1) catch unreachable;
    for (0..spawned) |k| {
        const from = @min((k + 1) * per, pairs.len);
        const to = @min(from + per, pairs.len);
        workers[k] = try std.Thread.spawn(.{}, runBlock, .{ store, pairs[from..to], out[from..to] });
        started += 1;
    }
    runBlock(store, pairs[0..@min(per, pairs.len)], out[0..@min(per, pairs.len)]);
}

/// `cappedDist2` over every pair, into `out`, on the GPU through the raw
/// kernel `check_capped_dist2`, the store's columns read from `resident`
/// (uploaded on first use) or, when null, uploaded for this call alone.
/// Fails (never falls back) when the build or the machine has no such
/// device: the strict path a differential test needs.
pub fn cappedDistancesGpu(gpa: Allocator, backend: Device.Backend, resident: ?*ResidentStore, store: *const GeometryStore, pairs: []const Pair, out: []i64) GpuError!void {
    assert(out.len == pairs.len);
    return switch (backend) {
        .cpu => error.NotBuilt,
        inline .cuda, .hip => |b| if (comptime built(b)) runGpu(b, gpa, resident, store, pairs, out) else error.NotBuilt,
    };
}

/// The work estimate the GPU threshold reads: edge pairs examined.
pub fn edgePairs(store: *const GeometryStore, pairs: []const Pair) u64 {
    const vl = store.poly_vert_len.items;
    var work: u64 = 0;
    for (pairs) |p| work += @as(u64, vl[@backingInt(p.a)]) * vl[@backingInt(p.b)];
    return work;
}

/// The squared boundary distance of store rows `a` and `b`, each gap
/// clamped to `gap_cap`, so exact below `gap_cap²` and at least it
/// otherwise; -1 when either ring has a non-axis edge. Row `r`'s ring is
/// `xs[vert_start[r]..][0..vert_len[r]]`, likewise `ys`: the store's
/// columns, as host slices or device pointers. An axis segment is its own
/// box, so two are `gx² + gy²` apart, `g` the per-axis box gap.
pub fn cappedDist2(a: u32, b: u32, vert_start: anytype, vert_len: anytype, xs: anytype, ys: anytype) i64 {
    const a0 = vert_start[a];
    const an = vert_len[a];
    const b0 = vert_start[b];
    const bn = vert_len[b];
    if (!isRectilinear(a0, an, xs, ys) or !isRectilinear(b0, bn, xs, ys)) return -1;
    var best: i64 = std.math.maxInt(i64);
    var i: u32 = 0;
    while (i < an) : (i += 1) {
        const ia = a0 + i;
        const ja = a0 + if (i + 1 == an) 0 else i + 1;
        const axlo = @min(xs[ia], xs[ja]);
        const axhi = @max(xs[ia], xs[ja]);
        const aylo = @min(ys[ia], ys[ja]);
        const ayhi = @max(ys[ia], ys[ja]);
        var k: u32 = 0;
        while (k < bn) : (k += 1) {
            const ib = b0 + k;
            const jb = b0 + if (k + 1 == bn) 0 else k + 1;
            const gx = std.math.clamp(@max(axlo, @min(xs[ib], xs[jb])) - @min(axhi, @max(xs[ib], xs[jb])), 0, gap_cap);
            const gy = std.math.clamp(@max(aylo, @min(ys[ib], ys[jb])) - @min(ayhi, @max(ys[ib], ys[jb])), 0, gap_cap);
            best = @min(best, gx * gx + gy * gy);
        }
    }
    return best;
}

// ---- private ----

/// The device entry: one lane per pair; `pairs` interleaves `(a, b)`.
fn kernel(n: u64, pairs: g.GlobalPtr(u32), vert_start: g.GlobalPtr(u32), vert_len: g.GlobalPtr(u32), xs: g.GlobalPtr(i64), ys: g.GlobalPtr(i64), out: g.GlobalPtr(i64)) callconv(g.kernel_callconv) void {
    const i = g.globalIdX(block);
    if (i >= n) return;
    out[i] = cappedDist2(pairs[2 * i], pairs[2 * i + 1], vert_start, vert_len, xs, ys);
}

comptime {
    if (g.is_device) g.exportRaw("check_capped_dist2", &kernel);
}

fn runBlock(store: *const GeometryStore, pairs: []const Pair, out: []i64) void {
    const vs = store.poly_vert_start.items;
    const vl = store.poly_vert_len.items;
    const xs = store.verts_x.items;
    const ys = store.verts_y.items;
    var memo: [2]RunMemo = @splat(.{});
    for (pairs, out) |p, *o| {
        const a = @backingInt(p.a);
        const b = @backingInt(p.b);
        o.* = if (@as(u64, vl[a]) * vl[b] <= direct) cappedDist2(a, b, vs, vl, xs, ys) else prunedDist2(store.polyVerts(p.a), memo[0].of(store, a), store.polyVerts(p.b), memo[1].of(store, b));
    }
}

/// `cappedDist2` of two rings, the same bits, testing the edges of two runs
/// only when their boxes lie closer than the nearest edges found, the
/// nearest two runs first. Two long neighbours (a power rail and the wires
/// beside it) meet at a few runs out of many.
fn prunedDist2(a: Ring, ra: *const Runs, b: Ring, rb: *const Runs) i64 {
    if (!ra.rectilinear or !rb.rectilinear) return -1;
    var first: [2]usize = .{ 0, 0 };
    var least: i64 = std.math.maxInt(i64);
    for (ra.box[0..ra.count], 0..) |p, i| for (rb.box[0..rb.count], 0..) |q, k| {
        const gap = cappedGap2(p, q);
        if (gap < least) {
            least = gap;
            first = .{ i, k };
        }
    };
    var best = nearestOf(a, ra.edges(first[0]), b, rb.edges(first[1]), std.math.maxInt(i64));
    assert(best >= least);
    for (ra.box[0..ra.count], 0..) |p, i| for (rb.box[0..rb.count], 0..) |q, k| {
        if (cappedGap2(p, q) < best) best = nearestOf(a, ra.edges(i), b, rb.edges(k), best);
    };
    return best;
}

/// The least `cappedGap2` of the edges `of_a` of `a` and `of_b` of `b`, or
/// `best` when none is under it.
fn nearestOf(a: Ring, of_a: [2]usize, b: Ring, of_b: [2]usize, best: i64) i64 {
    var least = best;
    for (of_a[0]..of_a[1]) |i| {
        const p = edgeBox(a, i);
        for (of_b[0]..of_b[1]) |k| least = @min(least, cappedGap2(p, edgeBox(b, k)));
    }
    return least;
}

/// The box of the edge from vertex `i` of `r`.
fn edgeBox(r: Ring, i: usize) Bbox {
    const j = if (i + 1 == r.xs.len) 0 else i + 1;
    return .{ .xlo = @min(r.xs[i], r.xs[j]), .ylo = @min(r.ys[i], r.ys[j]), .xhi = @max(r.xs[i], r.xs[j]), .yhi = @max(r.ys[i], r.ys[j]) };
}

/// The squared distance of two boxes, each gap clamped to `gap_cap`.
fn cappedGap2(p: Bbox, q: Bbox) i64 {
    const gx = std.math.clamp(@max(p.xlo, q.xlo) - @min(p.xhi, q.xhi), 0, gap_cap);
    const gy = std.math.clamp(@max(p.ylo, q.ylo) - @min(p.yhi, q.yhi), 0, gap_cap);
    return gx * gx + gy * gy;
}

/// Every edge axis-aligned (or zero-length).
fn isRectilinear(start: u32, n: u32, xs: anytype, ys: anytype) bool {
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const j = if (i + 1 == n) 0 else i + 1;
        if (xs[start + i] != xs[start + j] and ys[start + i] != ys[start + j]) return false;
    }
    return true;
}

/// Whether this build compiled the kernel roots for `backend`; any spec
/// answers for the whole build.
fn built(comptime backend: Device.Backend) bool {
    const Auto = g.AutoKernel(geom.linalg.axpy);
    return switch (backend) {
        .cpu => false,
        .cuda => Auto.Cuda.available,
        .hip => Auto.Hip.available,
    };
}

fn runGpu(comptime backend: Device.Backend, gpa: Allocator, resident: ?*ResidentStore, store: *const GeometryStore, pairs: []const Pair, out: []i64) GpuError!void {
    const tag: g.Backend = switch (backend) {
        .cpu => unreachable,
        .cuda => .cuda,
        .hip => .hip,
    };
    if (pairs.len == 0) return;
    var k = try g.RawKernel("check_capped_dist2", tag).init(0);
    defer k.deinit();
    var own: ResidentStore = .empty;
    defer own.deinit();
    const columns = try (resident orelse &own).columns(backend, &k, gpa, store);
    // The call's own traffic: the pair list up as it lies (an extern
    // `Pair` is the kernel's interleaved `(a, b)`) and `out` reserved after
    // it, one allocation and one copy.
    comptime assert(@sizeOf(Pair) == 8 and @offsetOf(Pair, "b") == 4);
    var offsets: [2]usize = undefined;
    var addresses: [2]usize = undefined;
    var buffer = try geom.bulk.upload(@TypeOf(k), &k, gpa, &.{std.mem.sliceAsBytes(pairs)}, &.{out.len * @sizeOf(i64)}, &offsets, &addresses);
    defer buffer.free();
    var n: u64 = pairs.len;
    const arg = g.interface.arg;
    const args = [_]g.interface.Arg{ arg(&n), arg(&addresses[0]), arg(&columns[0]), arg(&columns[1]), arg(&columns[2]), arg(&columns[3]), arg(&addresses[1]) };
    try k.launch(g.Dim3.linear(pairs.len, block), .{ .x = block }, 0, &args);
    try k.synchronize();
    try buffer.downloadAt(out.ptr, offsets[1], out.len * @sizeOf(i64));
}
