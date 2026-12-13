//! Floating-random-walk capacitance: a statistical field solver whose every
//! capacitance comes with its standard error, run until the error meets a
//! target the caller sets (QuickCap's and RWCap's method; Le Coz and
//! Iverson 1992; Yu et al., IEEE TCAD 32(3), 2013). In: a `Scene`
//! (Manhattan conductors, a stratified dielectric, an enclosure), the rows
//! wanted, `Options`. Out: `Result`, each row of the Maxwell matrix with
//! its one-sigma error, each coupling resolved or "below resolution" with
//! a bound, and whether the walk budget stopped a row first.
//!
//! The spine is `solveInto`: derive the scene (scene.zig, the one place a
//! scene is refused), build each row's Gaussian surface (gauss.zig), then
//! rounds. A round runs chunks of `chunk` walks of every unfinished row on
//! the host threads; each chunk walks `W` lanes at a time (walk.zig) and
//! reduces its walks in index order to per-column sums; the round adds the
//! chunks' sums in chunk order. Walk `w` of net `n` draws only Philox at
//! (seed, n, w, step), so 1 thread and N threads, `W = 1` and `W = 8`, give
//! the same bytes; the stopping decisions read only those sums, so they do
//! too.
//!
//! Estimate and error: `C_ij` is the mean of `x_j = ω·1{walk ends on j}`
//! over the row's N walks, less a control variate: the first hop's weight
//! `ω₀` has expectation exactly zero, so `y_j = x_j − c_j·ω₀` has the same
//! mean for any `c_j`, and the least-variance `c_j = Σx_jω₀ / Σω₀²` takes
//! out the part of the noise the first hop alone causes (for the self term,
//! a factor `1/(1 − P)`, P the chance a walk returns to its conductor; its
//! estimation biases the mean by O(1/N), far under σ). The error is
//! `σ = √(Σ(y − ȳ)² / (N(N − 1)))`. The enclosure column is minus the sum
//! of the conductor columns, the capacitance to the enclosure exactly as a
//! Maxwell row defines it (a walk that ends on the enclosure over an imaged
//! ground plane carries a sign that is the image's, not the enclosure's).
//! A term is resolved when `σ ≤ target·|C_ij|`. A coupling is below
//! resolution when `|C_ij| + 5σ + 15·ω_max/N ≤ floor·C_ii`; it is
//! reported with that bound and never as a zero. The bound fails with
//! probability under 1e-6: 5σ is the normal tail's 3e-7, and `15·ω_max/N`
//! the most a term no walk has hit could be at `e^-15 = 3e-7` (N walks
//! all missing an end of probability p happens with `(1−p)^N ≤ e^{−pN}`),
//! with `ω_max` the largest weight seen, standing in for the largest
//! possible. A row stops when every
//! conductor column is one of the two, or its walk budget is spent; the
//! next round's size is what the worst term's σ ∝ 1/√N needs, at most four
//! times what ran. Stopping on the observed σ is a sequential test: its
//! bias is a fraction of σ, well inside the reported error.
//!
//! Contents:
//! - `pub const scene`, `pub const green`, `pub const layout` (the sub-files callers use)
//! - `pub const Scene`, `Tables`, `Wall`, `Window`, `Enclosure`, `max_steps` (a walk's step limit)
//! - `pub const LaneCount = enum { scalar, host }`, `pub const Options = struct`
//! - `pub const Term = enum { resolved, below_resolution, unresolved, enclosure }`
//! - `pub const Result = struct`, `Result.empty`, `deinit`, `columns`, `value`, `sigma`, `bound`, `term`
//! - `pub const Report = struct { walks: u64, stopped_early: bool, worst: f64, asymmetry: f64 }`
//! - `pub const Error`, `pub const Diagnostic = struct`
//! - `pub fn solveInto(gpa: Allocator, s: *const Scene, tables: *const Tables, rows: []const u32, keys: []const u32, options: Options, result: *Result, diag: *Diagnostic) Error!Report`
//! - `pub const ExtractError`, `pub const ExtractDiagnostic = struct { layer: LayerId, solve: Diagnostic }`
//! - `pub fn extractInto(gpa: Allocator, problem: Problem, selected: []const u32, options: Options, matrix: *CapMatrix, result: *Result, diag: *ExtractDiagnostic) ExtractError!Report`: a layout's nets, as the boundary-element solve's `extractInto`

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const host_lanes = @import("../lanes.zig").host_lanes;
const capacitance = @import("../capacitance.zig");
const Problem = capacitance.Problem;
const CapMatrix = capacitance.CapMatrix;
const Profile = @import("../profile.zig").Profile;
const philox = @import("philox.zig");
const gauss = @import("gauss.zig");
const walk = @import("walk.zig");

pub const scene = @import("scene.zig");
pub const green = @import("green.zig");
pub const layout = @import("layout.zig");
pub const Scene = scene.Scene;
pub const Tables = green.Tables;
pub const Wall = scene.Wall;
pub const Window = scene.Window;
pub const Enclosure = scene.Enclosure;
pub const max_steps = walk.max_steps;

/// Walks per lane batch: one (the scalar oracle) or the host's vector width.
pub const LaneCount = enum { scalar, host };

/// What the caller sets.
pub const Options = struct {
    /// The run's seed: with the nets, every number a walk draws.
    seed: u64 = 1,
    /// The relative standard error every conductor term must reach.
    target: f64 = 0.01,
    /// A coupling under this fraction of its row's self capacitance, with
    /// confidence, is reported below resolution instead of resolved.
    floor: f64 = 1e-3,
    /// Walks a row may take before it stops unresolved: at most 2³¹.
    max_walks: u64 = 1 << 24,
    /// Walks of every row's first round.
    first_walks: u32 = 1 << 14,
    /// Walks per chunk, the unit a thread takes and a sum is kept for.
    chunk: u32 = 1 << 12,
    /// The capture distance over the smallest box side (scene.derive).
    capture_ratio: f64 = 1e-5,
    threads: u16 = 1,
    lanes: LaneCount = .host,
};

/// A term's state when the solve stopped.
pub const Term = enum(u8) {
    /// Its relative error is at or under the target.
    resolved,
    /// A coupling under the floor with confidence; `bound` caps its magnitude.
    below_resolution,
    /// Neither: the walk budget ran out first.
    unresolved,
    /// The enclosure column: reported, never a target.
    enclosure,
};

/// Rows of the Maxwell matrix, `conductors + 1` columns each (the last the
/// enclosure: minus the row's capacitance to it), farads. Invariant: the
/// per-entry columns hold `rows.len · columns()` entries, row-major.
pub const Result = struct {
    conductors: u32 = 0,
    /// The conductor of each row.
    rows: std.ArrayList(u32) = .empty,
    values: std.ArrayList(f64) = .empty,
    sigmas: std.ArrayList(f64) = .empty,
    /// A below-resolution coupling's bound on `|C_ij|`; 0 otherwise.
    bounds: std.ArrayList(f64) = .empty,
    terms: std.ArrayList(Term) = .empty,
    /// Walks each row took.
    walks: std.ArrayList(u64) = .empty,
    /// Whether the budget stopped each row with a term unresolved.
    early: std.ArrayList(bool) = .empty,

    pub const empty: Result = .{};

    pub fn deinit(r: *Result, gpa: Allocator) void {
        r.rows.deinit(gpa);
        r.values.deinit(gpa);
        r.sigmas.deinit(gpa);
        r.bounds.deinit(gpa);
        r.terms.deinit(gpa);
        r.walks.deinit(gpa);
        r.early.deinit(gpa);
    }

    pub fn columns(r: *const Result) u32 {
        return r.conductors + 1;
    }

    /// `C[row][column]`, farads; `column == conductors` is the enclosure.
    pub fn value(r: *const Result, row: usize, column: usize) f64 {
        return r.values.items[row * r.columns() + column];
    }

    pub fn sigma(r: *const Result, row: usize, column: usize) f64 {
        return r.sigmas.items[row * r.columns() + column];
    }

    pub fn bound(r: *const Result, row: usize, column: usize) f64 {
        return r.bounds.items[row * r.columns() + column];
    }

    pub fn term(r: *const Result, row: usize, column: usize) Term {
        return r.terms.items[row * r.columns() + column];
    }
};

/// The solve at a glance: walks over every row, whether any row stopped
/// on its budget, the worst relative error of a resolved or unresolved
/// conductor term, and the largest `|C_ij − C_ji|` in units of its own
/// error `√(σ_ij² + σ_ji²)` over the pairs both solved (0 with none):
/// reciprocity, which a correct solve meets at the rate a normal
/// distribution gives.
pub const Report = struct { walks: u64, stopped_early: bool, worst: f64, asymmetry: f64 };

/// `scene.Error` from deriving the scene (`diag.scene`), `WalkTooLong` from
/// a walk (`diag.row`, `diag.walk`), or memory.
pub const Error = scene.Error || walk.Error;

pub const Diagnostic = struct { scene: scene.Diagnostic = .{}, row: u32 = 0, walk: u32 = 0 };

/// `layout.Error` building the scene or adding a junction layer's closed
/// form (`diag.layer`), or `Error` from the solve (`diag.solve`).
pub const ExtractError = layout.Error || Error;

pub const ExtractDiagnostic = struct { layer: LayerId = @fromBackingInt(0), solve: Diagnostic = .{} };

/// Cap on the rounds' growth: a round runs at most this many times the
/// walks already run.
const growth: f64 = 4.0;

/// One job of a round: one chunk of one row.
const Job = struct { row: u32, first: u32, count: u32 };

/// What the round's workers share; each job writes only its own slots.
const Round = struct {
    ctxs: []const walk.Ctx,
    jobs: []const Job,
    lanes: LaneCount,
    cols: u32,
    chunk: u32,
    /// Per job: `width` row sums (`solveInto`'s), then the largest |ω|.
    partial: []f64,
    /// Per job: the walks' ends, `chunk` slots each.
    column: []u32,
    weight: []f64,
    first: []f64,
    /// Per job: the walk that failed, or `ok`.
    failed: []u32,

    const ok: u32 = std.math.maxInt(u32);

    fn run(r: *const Round, j: u32) void {
        const job = r.jobs[j];
        const ends: walk.Ends = .{
            .column = r.column[j * r.chunk ..][0..job.count],
            .weight = r.weight[j * r.chunk ..][0..job.count],
            .first = r.first[j * r.chunk ..][0..job.count],
        };
        const ctx = &r.ctxs[job.row];
        var failed: u32 = ok;
        const outcome = switch (r.lanes) {
            .scalar => walk.runChunk(1, ctx, job.first, ends, &failed),
            .host => walk.runChunk(host_lanes, ctx, job.first, ends, &failed),
        };
        outcome catch {
            r.failed[j] = failed;
            return;
        };
        // In walk order: the chunk's sums are a function of its walks only.
        const cols = r.cols;
        const out = r.partial[j * (3 * cols + 3) ..][0 .. 3 * cols + 3];
        @memset(out, 0.0);
        for (ends.column, ends.weight, ends.first) |c, w, w0| {
            out[3 * cols + 2] = @max(out[3 * cols + 2], @abs(w));
            out[3 * cols] += w0;
            out[3 * cols + 1] += w0 * w0;
            if (c == walk.rejected) continue;
            assert(c < cols);
            out[c] += w;
            out[cols + c] += w * w;
            out[2 * cols + c] += w * w0;
        }
    }
};

/// Solves `rows` (conductor indices, each once) of `s`'s Maxwell matrix
/// into `result` (cleared), walk keys from `keys[conductor]` (a net id) or
/// the conductor index when `keys` is empty. Asserts `options` sane: target
/// and floor in [0, 1), a chunk positive, `first_walks` and `max_walks` at
/// least 2 (an error needs two walks), `max_walks` at most 2³¹.
pub fn solveInto(gpa: Allocator, s: *const Scene, tables: *const Tables, rows: []const u32, keys: []const u32, options: Options, result: *Result, diag: *Diagnostic) Error!Report {
    assert(options.target >= 0.0 and options.target < 1.0);
    assert(options.floor >= 0.0 and options.floor < 1.0);
    assert(options.chunk > 0 and options.first_walks >= 2);
    assert(options.max_walks >= 2 and options.max_walks <= 1 << 31);
    assert(keys.len == 0 or keys.len == s.conductors);
    var derived = try scene.derive(gpa, s, options.capture_ratio, &diag.scene);
    defer derived.deinit(gpa);
    const n = s.conductors;
    const cols = n + 1;
    for (rows) |r| assert(r < n);

    const surfaces = try gpa.alloc(gauss.Surface, rows.len);
    defer gpa.free(surfaces);
    for (surfaces) |*f| f.* = .empty;
    defer for (surfaces) |*f| f.deinit(gpa);
    const ctxs = try gpa.alloc(walk.Ctx, rows.len);
    defer gpa.free(ctxs);
    for (rows, surfaces, ctxs) |r, *f, *c| {
        try f.buildInto(gpa, s, &derived, r);
        c.* = .{ .scene = s, .derived = &derived, .tables = tables, .surface = f, .key = philox.keyOf(options.seed, if (keys.len > 0) keys[r] else r) };
    }

    // Per row: Σx, Σx², Σxω₀ per column, then Σω₀ and Σω₀²; the largest
    // |ω|; walks so far.
    const width = 3 * cols + 2;
    const sums = try gpa.alloc(f64, rows.len * width);
    defer gpa.free(sums);
    @memset(sums, 0.0);
    const largest = try gpa.alloc(f64, rows.len);
    defer gpa.free(largest);
    @memset(largest, 0.0);
    const ran = try gpa.alloc(u64, rows.len);
    defer gpa.free(ran);
    @memset(ran, 0);
    const plan = try gpa.alloc(u64, rows.len);
    defer gpa.free(plan);
    @memset(plan, @min(options.first_walks, options.max_walks));

    try resetResult(gpa, result, rows, n);
    var round: u32 = 0;
    while (true) : (round += 1) {
        assert(round < 64);
        var planned: u64 = 0;
        for (plan) |p| planned += p;
        if (planned == 0) break;
        try runRound(gpa, ctxs, plan, ran, options, cols, sums, largest, diag);
        for (0..rows.len) |i| {
            ran[i] += plan[i];
            plan[i] = nextPlan(result, i, sums[i * width ..][0..width], largest[i], ran[i], options);
        }
    }
    var report: Report = .{ .walks = 0, .stopped_early = false, .worst = 0.0, .asymmetry = 0.0 };
    for (0..rows.len) |i| {
        report.walks += ran[i];
        report.stopped_early = report.stopped_early or result.early.items[i];
        for (0..n) |j| {
            const t = result.term(i, j);
            if (t == .resolved or t == .unresolved) report.worst = @max(report.worst, result.sigma(i, j) / @abs(result.value(i, j)));
        }
        for (i + 1..rows.len) |k| {
            const a = rows[i];
            const b = rows[k];
            const spread = @sqrt(result.sigma(i, b) * result.sigma(i, b) + result.sigma(k, a) * result.sigma(k, a));
            const gap = @abs(result.value(i, b) - result.value(k, a));
            if (gap > 0.0) report.asymmetry = @max(report.asymmetry, gap / spread);
        }
    }
    assert(result.values.items.len == rows.len * cols);
    return report;
}

/// `selected` (ascending nets, each once) of a layout solved by random
/// walk into `matrix` (cleared): the boundary-element solve's `CapMatrix`,
/// square in ascending net order, each pair the mean of its two estimates
/// (each row's walks are its own, so `C_ij` and `C_ji` are two
/// independent estimates of one value), the junctions' closed form added
/// on the diagonal as that solve adds it. `result` keeps the rows with
/// their errors and term states. Walks are keyed by net.
pub fn extractInto(gpa: Allocator, problem: Problem, selected: []const u32, options: Options, matrix: *CapMatrix, result: *Result, diag: *ExtractDiagnostic) ExtractError!Report {
    for (selected[1..], selected[0..selected.len -| 1]) |b, a| assert(a < b);
    var profile: Profile = .empty;
    defer profile.deinit(gpa);
    var s: Scene = .empty;
    defer s.deinit(gpa);
    try layout.sceneInto(gpa, problem, selected, &profile, &s, &diag.layer);
    const n: u32 = @intCast(selected.len);
    const junction = try gpa.alloc(f64, n);
    defer gpa.free(junction);
    capacitance.junctionsFarad(gpa, problem, selected, junction, &diag.layer) catch |err| switch (err) {
        error.InvalidGeometry => return error.InvalidGeometry,
        error.MissingThickness => return error.MissingThickness,
        error.OutOfMemory => return error.OutOfMemory,
        // The closed form meshes nothing and solves nothing.
        else => unreachable,
    };
    var tables = try Tables.init(gpa, green.default_cells);
    defer tables.deinit(gpa);
    const rows = try gpa.alloc(u32, n);
    defer gpa.free(rows);
    for (rows, 0..) |*r, i| r.* = @intCast(i);
    const report = try solveInto(gpa, &s, &tables, rows, selected, options, result, &diag.solve);
    matrix.net.clearRetainingCapacity();
    matrix.value.clearRetainingCapacity();
    try matrix.net.appendSlice(gpa, selected);
    try matrix.value.appendNTimes(gpa, 0.0, n * n);
    const v = matrix.value.items;
    for (0..n) |i| {
        for (0..n) |j| v[i * n + j] = (result.value(i, j) + result.value(j, i)) / 2.0;
        v[i * n + i] += junction[i];
    }
    assert(matrix.dim() == n);
    return report;
}

// ---- private ----

fn resetResult(gpa: Allocator, result: *Result, rows: []const u32, n: u32) Allocator.Error!void {
    const cells = rows.len * (n + 1);
    result.conductors = n;
    result.rows.clearRetainingCapacity();
    try result.rows.appendSlice(gpa, rows);
    inline for (.{ &result.values, &result.sigmas, &result.bounds }) |col| {
        col.clearRetainingCapacity();
        try col.appendNTimes(gpa, 0.0, cells);
    }
    result.terms.clearRetainingCapacity();
    try result.terms.appendNTimes(gpa, .unresolved, cells);
    result.walks.clearRetainingCapacity();
    try result.walks.appendNTimes(gpa, 0, rows.len);
    result.early.clearRetainingCapacity();
    try result.early.appendNTimes(gpa, false, rows.len);
}

/// Runs every planned walk of the round and adds each chunk's sums to its
/// row's, chunks in order.
fn runRound(gpa: Allocator, ctxs: []const walk.Ctx, plan: []const u64, ran: []const u64, options: Options, cols: u32, sums: []f64, largest: []f64, diag: *Diagnostic) Error!void {
    var jobs: std.ArrayList(Job) = .empty;
    defer jobs.deinit(gpa);
    for (plan, ran, 0..) |p, done, i| {
        var at: u64 = done;
        while (at < done + p) {
            const count: u32 = @intCast(@min(options.chunk, done + p - at));
            try jobs.append(gpa, .{ .row = @intCast(i), .first = @intCast(at), .count = count });
            at += count;
        }
    }
    const len: u32 = @intCast(jobs.items.len);
    assert(len > 0);
    const partial = try gpa.alloc(f64, len * (3 * cols + 3));
    defer gpa.free(partial);
    const column = try gpa.alloc(u32, len * options.chunk);
    defer gpa.free(column);
    const weight = try gpa.alloc(f64, len * options.chunk);
    defer gpa.free(weight);
    const first = try gpa.alloc(f64, len * options.chunk);
    defer gpa.free(first);
    const failed = try gpa.alloc(u32, len);
    defer gpa.free(failed);
    @memset(failed, Round.ok);
    const r: Round = .{ .ctxs = ctxs, .jobs = jobs.items, .lanes = options.lanes, .cols = cols, .chunk = options.chunk, .partial = partial, .column = column, .weight = weight, .first = first, .failed = failed };
    forJobs(options.threads, len, &r);
    for (jobs.items, 0..) |job, j| {
        if (failed[j] != Round.ok) {
            diag.row = job.row;
            diag.walk = failed[j];
            return error.WalkTooLong;
        }
        const from = partial[j * (3 * cols + 3) ..][0 .. 3 * cols + 3];
        const to = sums[job.row * (3 * cols + 2) ..][0 .. 3 * cols + 2];
        for (to, from[0 .. 3 * cols + 2]) |*t, f| t.* += f;
        largest[job.row] = @max(largest[job.row], from[3 * cols + 2]);
    }
}

/// Runs `r.run(j)` for every job on up to `threads` threads (the caller's
/// included), one job per ticket: a chunk is milliseconds of work, so the
/// row kernels' 64-row blocks (rows.zig) would leave threads idle.
fn forJobs(threads: u16, len: u32, r: *const Round) void {
    var ticket = std.atomic.Value(u32).init(0);
    const Worker = struct {
        fn work(round: *const Round, t: *std.atomic.Value(u32), n: u32) void {
            while (true) {
                const j = t.fetchAdd(1, .monotonic);
                if (j >= n) return;
                round.run(j);
            }
        }
    };
    const max_threads = 64;
    const want: u32 = if (builtin.single_threaded) 1 else @min(@max(threads, 1), len, max_threads);
    var pool: [max_threads]std.Thread = undefined;
    var spawned: usize = 0;
    for (pool[0 .. want - 1]) |*th| {
        th.* = std.Thread.spawn(.{}, Worker.work, .{ r, &ticket, len }) catch break;
        spawned += 1;
    }
    Worker.work(r, &ticket, len);
    for (pool[0..spawned]) |th| th.join();
    assert(ticket.load(.monotonic) >= len);
}

/// Writes row `i`'s estimate, errors and term states from its sums
/// (`solveInto`'s layout), and returns the walks its next round needs (0
/// once it stops).
fn nextPlan(result: *Result, i: usize, sums: []const f64, largest: f64, walks: u64, options: Options) u64 {
    const cols = result.columns();
    const n = result.conductors;
    assert(sums.len == 3 * cols + 2);
    assert(walks > 1);
    const nf: f64 = @floatFromInt(walks);
    const own = result.rows.items[i];
    const sum_first = sums[3 * cols];
    const sum_first2 = sums[3 * cols + 1];
    // Σ over the conductor columns, for the enclosure: the indicators are
    // disjoint, so the squares and cross terms add too.
    var total: [3]f64 = .{ 0.0, 0.0, 0.0 };
    for (0..n) |j| {
        for (0..3) |m| total[m] += sums[m * cols + j];
    }
    for (0..cols) |j| {
        const s, const s2, const sx = if (j < n) .{ sums[j], sums[cols + j], sums[2 * cols + j] } else total;
        const c = if (sum_first2 > 0.0) sx / sum_first2 else 0.0;
        const y = s - c * sum_first;
        const y2 = @max(s2 - 2.0 * c * sx + c * c * sum_first2, 0.0);
        const sign: f64 = if (j < n) 1.0 else -1.0;
        const mean = sign * y / nf;
        const sigma = @sqrt(@max(y2 - y * y / nf, 0.0) / (nf * (nf - 1.0)));
        const at = i * cols + j;
        result.values.items[at] = mean;
        result.sigmas.items[at] = sigma;
        result.bounds.items[at] = 0.0;
    }
    // Then each conductor term against the target and the row's own term.
    var need: f64 = 0.0;
    const self = result.values.items[i * cols + own];
    result.terms.items[i * cols + n] = .enclosure;
    for (0..n) |j| {
        const at = i * cols + j;
        const mean = result.values.items[at];
        const sigma = result.sigmas.items[at];
        const resolved = mean != 0.0 and sigma <= options.target * @abs(mean);
        result.terms.items[at] = if (resolved) .resolved else .unresolved;
        if (!resolved and j != own) {
            const bound = @abs(mean) + 5.0 * sigma + 15.0 * largest / nf;
            if (bound <= options.floor * self) {
                result.terms.items[at] = .below_resolution;
                result.bounds.items[at] = bound;
            }
        }
        if (result.terms.items[at] == .unresolved) {
            // σ falls as 1/√N: the walks this term needs, or a doubling
            // when its estimate is still zero.
            const ratio = if (mean != 0.0 and options.target > 0.0) sigma / (options.target * @abs(mean)) else 2.0;
            need = @max(need, nf * ratio * ratio);
        }
    }
    result.walks.items[i] = walks;
    if (need == 0.0) return 0;
    const left = options.max_walks - walks;
    if (left == 0) {
        result.early.items[i] = true;
        return 0;
    }
    const wanted = std.math.clamp(1.1 * need - nf, @as(f64, @floatFromInt(options.chunk)), growth * nf);
    return @min(left, @as(u64, @intFromFloat(@ceil(wanted))));
}

// ---- tests ----

test {
    _ = philox;
    _ = green;
    _ = scene;
    _ = @import("reach.zig");
    _ = gauss;
    _ = walk;
    _ = layout;
}
