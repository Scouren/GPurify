//! The rule scheduler: one DRC stage's rules run as independent jobs on a
//! fixed number of workers, each job's findings in a buffer of its own,
//! merged in deck order, so the report's bytes never depend on the
//! schedule. In: the stage's rows (`Jobs`: the deck's DRC rules, then its
//! custom rules, then its measure rules, the order the sequential stage
//! runs them in), what they read (`Inputs`), the device and the `Plan`.
//! Out: `out` and `runs` filled as checks_drc.zig's sequential path fills
//! them, one `RuleRun` per job.
//!
//! The dependency DAG, recovered from the compiled deck: load builds every
//! derived layer before any rule runs, so a rule reads the store, its net
//! column and the deck's tables, all read-only, and no rule reads another
//! rule's output. Within a stage every rule is ready at once; a stage
//! waits for the one before it (checks_drc.zig holds the later stages
//! back after an error), and ERC, LVS and PEX read the DRC stage's
//! outputs, so the domains keep their order (run.zig). The one edge inside
//! a stage is a split rule's: its regions wait for its clusters.
//!
//! Region level: a local rule over enough rows is split (regions.zig): a
//! task clusters its shapes and deals them into regions, one task per
//! region runs the rule over that region's own store, and the merge sums
//! the regions' runs and moves their findings back to flat rows, in region
//! order. Should a region not run (a refusal, an empty layer), the rule is
//! run whole instead, on the caller's thread: the flat run decides what
//! such an outcome means for the whole layer.
//!
//! The thread budget is the device's `threads`, fixed for the run: `w`
//! workers (at most `max_workers`) take one task at a time, cluster tasks
//! first, then whole rules, then regions, and each task's kernels (the
//! pair distances, the density windows) get `threads / w` threads, so the
//! run never holds more than `threads` busy threads. A GPU backend runs
//! one worker: its resident copy of the store is uploaded by the first
//! kernel call and is not shared across host threads.
//!
//! Memory: each worker owns one DRC `Scratch` for the stage and releases
//! all of it, validated layers too, after every task, so the stage's
//! working memory is at most `w` times its largest task's, plus every
//! job's findings and each split rule's row list (4 bytes a row, freed by
//! its last region). tests/gpurify/schedule.zig holds the bound.
//!
//! Failure: a task that fails (memory, a worker thread of a kernel, a
//! derived box out of range) keeps its error in its slot; the other tasks
//! run to their end and their buffers are freed, and the error returned is
//! the first failing job's in deck order, the one the sequential stage
//! stops at. A refusal is a job's recorded outcome, as in the sequential
//! stage, and never an error.
//!
//! Checkpoint: with `Inputs.done` (checkpoint/drc.zig), each job is stored
//! as a unit the moment it finishes, by the worker that ran it (a split
//! rule once its regions are merged), so a failing job leaves every other
//! finished job's unit on disk, and the first failing job is named to it.
//!
//! Contents:
//! - `pub const Order = union(enum) { deck, shuffled: u64 }`, `pub const Plan = struct`, `pub const split_rows`
//! - `pub const Jobs = struct`, `Jobs.len(j: Jobs) u32`
//! - `pub const Inputs = struct`
//! - `pub const max_workers`
//! - `pub fn workers(device: Device) u16`
//! - `pub fn sequential(device: Device, plan: Plan) bool`
//! - `pub fn run(gpa: Allocator, device: Device, plan: Plan, jobs: Jobs, in: Inputs, out: *Violations, runs: *std.ArrayList(RuleRun)) Error!void`

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Device = geom.Device;
const Grid = geom.Grid;
const StrTable = geom.StrTable;
const GeometryStore = geom.GeometryStore;
const check = @import("check");
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const RuleSet = check.drc.RuleSet;
const Request = check.drc.Request;
const Scratch = check.drc.scratch.Scratch;
const CustomRule = check.deck.custom.CustomRule;
const Measure = check.deck.measure.Measure;
const ExprTable = @import("ingest").deck.expr.ExprTable;
const NetTable = check.topology.net.NetTable;
const Error = @import("run.zig").Error;
const regions = @import("regions.zig");
const checkpoint = @import("checkpoint/root.zig");

/// The order workers take tasks in. The merge is in deck order whatever
/// this says.
pub const Order = union(enum) {
    /// Deck order: the order the sequential stage runs them in.
    deck,
    /// A permutation drawn from the seed, within each of the three task
    /// groups: for tests that hold the report to be independent of the
    /// schedule.
    shuffled: u64,
};

/// A local rule over at least this many rows (on every layer it reads)
/// splits into regions when a stage has more than one worker. Measured on
/// the benchmark (docs/src/explanation/scale.md): clustering costs about
/// what the rule's spacing prune costs, a tenth of a width rule's time.
pub const split_rows = 100_000;

/// How a stage is scheduled besides its worker count. The defaults are the
/// production schedule; the rest is for tests.
pub const Plan = struct {
    order: Order = .deck,
    /// The least rows a rule splits at (`split_rows`).
    split_rows: u32 = split_rows,
    /// Regions per split rule: 0 for one per worker, which splits nothing
    /// on one worker; 2 or more splits even on one.
    regions: u16 = 0,
    /// Moves every region cut by this many rows (`regions.assign`).
    shift: u32 = 0,
};

/// One stage's rules, in the order the sequential stage runs them: every
/// rule of `rules`, then `customs`, then `measures`.
pub const Jobs = struct {
    rules: *const RuleSet,
    customs: []const CustomRule,
    measures: []const Measure,

    pub fn len(j: Jobs) u32 {
        return @intCast(j.rules.len() + j.customs.len + j.measures.len);
    }
};

/// What every job reads; all of it read-only while the stage runs.
pub const Inputs = struct {
    store: *const GeometryStore,
    /// The extraction's nets, for custom rules.
    nets: *const NetTable,
    /// `nets`' column (`NetTable.netColumn`): one net per store row, or
    /// null without extraction.
    poly_net: ?[]const u32,
    grid: Grid,
    strings: *const StrTable,
    /// The deck's expression table, for measure rules.
    exprs: ExprTable,
    request: Request,
    /// Each finished job's unit, stored by its worker; null for none.
    done: ?*const checkpoint.drc.Plan = null,
};

/// The most workers a stage runs, as the kernels cap their own threads.
pub const max_workers = 64;

/// One job's findings and run row, on the stage's `gpa`.
const Found = struct {
    violations: Violations = .{},
    runs: std.ArrayList(RuleRun) = .empty,

    fn deinit(f: *Found, gpa: Allocator) void {
        f.violations.deinit(gpa);
        f.runs.deinit(gpa);
    }
};

/// A task: a whole job, a split rule's clustering, or one of its regions.
const Task = struct {
    job: u32,
    part: u16,

    const whole = std.math.maxInt(u16);
    const clusters = std.math.maxInt(u16) - 1;
};

/// One split rule: its regions' rows, written by its cluster task, and
/// each region's findings and result.
const Split = struct {
    job: u32,
    halo: Dbu,
    assignment: regions.Assignment = .{},
    /// The cluster task's result; read once `ready` is set.
    prepared: Error!void = {},
    ready: std.atomic.Value(bool) = .init(false),
    /// Regions not yet run; the one that brings it to 0 frees `assignment`.
    left: std.atomic.Value(u32),
    found: []Found,
    results: [](Error!void),
};

/// One stage's run: the tasks, their slots, and the ticket workers take
/// the next task from.
const Stage = struct {
    gpa: Allocator,
    /// The device each task's kernels run on: a worker's share of the threads.
    kernels: Device,
    jobs: Jobs,
    in: Inputs,
    /// The dispatch order.
    tasks: []const Task,
    /// Per job, by job index: written only by the task that runs it.
    found: []Found,
    results: [](Error!void),
    /// Per job, its index in `splits`, or `whole_job`.
    split_of: []const u32,
    splits: []Split,
    plan: Plan,
    ticket: std.atomic.Value(u32) = .init(0),

    const whole_job = std.math.maxInt(u32);

    /// Runs every task on `w` workers, the caller's thread among them; a
    /// worker thread that cannot be spawned leaves its tasks to the others.
    fn runOn(stage: *Stage, w: u16) void {
        assert(w >= 1);
        assert(w <= max_workers);
        var pool: [max_workers]std.Thread = undefined;
        var spawned: usize = 0;
        for (pool[0 .. w - 1]) |*th| {
            th.* = std.Thread.spawn(.{}, work, .{stage}) catch break;
            spawned += 1;
        }
        work(stage);
        for (pool[0..spawned]) |th| th.join();
    }

    /// Takes tasks until none is left, each on this worker's scratch,
    /// which holds nothing between tasks.
    fn work(stage: *Stage) void {
        const gpa = stage.gpa;
        var s: Scratch = .{ .p = .{ .device = stage.kernels } };
        defer s.deinit(gpa);
        const n = stage.tasks.len;
        // Each pass takes one ticket: at most `n` tasks, then the stage is done.
        for (0..n + 1) |_| {
            const t = stage.ticket.fetchAdd(1, .monotonic);
            if (t >= n) return;
            const task = stage.tasks[t];
            switch (task.part) {
                Task.whole => {
                    stage.results[task.job] = stage.runJob(&s, task.job, &stage.found[task.job]);
                    stage.stored(task.job);
                },
                Task.clusters => stage.cluster(&stage.splits[stage.split_of[task.job]]),
                else => stage.runRegion(&s, &stage.splits[stage.split_of[task.job]], task.part),
            }
            s.release(gpa);
            s.p.validated.deinit(gpa);
            s.p.validated = .{};
        }
        unreachable;
    }

    /// Job `job` into `f`: a DRC rule on `s`, or a custom or measure rule.
    fn runJob(stage: *const Stage, s: *Scratch, job: u32, f: *Found) Error!void {
        const gpa = stage.gpa;
        const in = stage.in;
        const jobs = stage.jobs;
        const drc = jobs.rules.len();
        const custom: u32 = @intCast(jobs.customs.len);
        assert(job < jobs.len());
        assert(f.runs.items.len == 0);
        if (job < drc) return check.drc.runRule(gpa, s, jobs.rules, job, in.store, in.poly_net, in.request, &f.violations, &f.runs);
        if (job < drc + custom) {
            const k = job - drc;
            return check.deck.custom.runCustom(gpa, jobs.customs[k .. k + 1], in.store, in.nets, in.grid, in.strings, &f.violations, &f.runs);
        }
        const k = job - drc - custom;
        return check.deck.measure.run(gpa, stage.kernels, null, jobs.measures[k .. k + 1], in.exprs, jobs.rules, in.store, in.poly_net, &f.violations, &f.runs);
    }

    /// Stores job `job`'s unit when it ran and a checkpoint is asked for.
    fn stored(stage: *const Stage, job: u32) void {
        const done = stage.in.done orelse return;
        _ = stage.results[job] catch return;
        const f = &stage.found[job];
        done.store(stage.gpa, job, &f.violations, f.runs.items);
    }

    /// A split rule's cluster task: its regions' rows, then `ready`.
    fn cluster(stage: *const Stage, split: *Split) void {
        defer split.ready.store(true, .release);
        var buf: [7]geom.LayerId = undefined;
        const layers = regions.layersOf(stage.jobs.rules.get(split.job), &buf);
        const count: u16 = @intCast(split.found.len);
        split.prepared = if (regions.assign(stage.gpa, stage.in.store, layers, split.halo, count, stage.plan.shift)) |a| {
            split.assignment = a;
        } else |err| err;
    }

    /// Region `region` of a split rule: the rule over the region's own
    /// store, its findings in flat rows. Waits for the cluster task, which
    /// every worker takes before any region (`plan`'s groups).
    fn runRegion(stage: *const Stage, s: *Scratch, split: *Split, region: u16) void {
        const gpa = stage.gpa;
        // Bounded by the cluster task, which a worker is running.
        while (!split.ready.load(.acquire)) std.Thread.yield() catch {};
        defer if (split.left.fetchSub(1, .acq_rel) == 1) split.assignment.deinit(gpa);
        split.prepared catch return;
        split.results[region] = stage.regionInto(s, split, region, &split.found[region]);
    }

    fn regionInto(stage: *const Stage, s: *Scratch, split: *const Split, region: u16, f: *Found) Error!void {
        const gpa = stage.gpa;
        const rows = split.assignment.of(region);
        var store: GeometryStore = .empty;
        defer store.deinit(gpa);
        try regions.subStore(gpa, stage.in.store, rows, &store);
        const nets: ?[]u32 = if (stage.in.poly_net != null) try gpa.alloc(u32, rows.len) else null;
        defer if (nets) |own| gpa.free(own);
        if (nets) |own| for (own, rows) |*o, r| {
            o.* = stage.in.poly_net.?[@backingInt(r)];
        };
        try check.drc.runRule(gpa, s, stage.jobs.rules, split.job, &store, nets, stage.in.request, &f.violations, &f.runs);
        regions.toFlat(&f.violations, rows);
    }
};

/// The most workers a stage runs on `device`: one on a GPU backend, else
/// `device.threads`, at most `max_workers`. A stage runs no more workers
/// than it has tasks.
pub fn workers(device: Device) u16 {
    assert(device.threads >= 1);
    if (builtin.single_threaded or device.backend != .cpu) return 1;
    const w: u16 = @intCast(@min(device.threads, max_workers));
    assert(w >= 1);
    assert(w <= device.threads);
    return w;
}

/// Whether `run` would run a stage as the sequential stage does: one
/// worker, deck order, nothing split. The caller then runs that path
/// itself, the reference the scheduler is held to.
pub fn sequential(device: Device, plan: Plan) bool {
    return workers(device) == 1 and plan.order == .deck and plan.regions < 2;
}

/// Runs every job of `jobs` on up to `workers(device)` workers as
/// `plan` says, into `out` and `runs` (cleared first) in deck order. Fails
/// with the first failing job's error in deck order (module doc), `out`
/// and `runs` then empty.
pub fn run(gpa: Allocator, device: Device, plan: Plan, jobs: Jobs, in: Inputs, out: *Violations, runs: *std.ArrayList(RuleRun)) Error!void {
    out.truncate(0);
    runs.clearRetainingCapacity();
    errdefer {
        out.truncate(0);
        runs.clearRetainingCapacity();
    }
    const n = jobs.len();
    if (in.poly_net) |nets| assert(nets.len == in.store.polyCount());
    const most = workers(device);
    const count: u16 = if (plan.regions != 0) plan.regions else most;
    // Which DRC rules split, and into how many regions.
    const split_of = try gpa.alloc(u32, n);
    defer gpa.free(split_of);
    @memset(split_of, Stage.whole_job);
    var splits: std.ArrayList(Split) = .empty;
    defer {
        for (splits.items) |*sp| {
            for (sp.found) |*f| f.deinit(gpa);
            gpa.free(sp.found);
            gpa.free(sp.results);
            sp.assignment.deinit(gpa);
        }
        splits.deinit(gpa);
    }
    if (count >= 2) for (0..jobs.rules.len()) |j| {
        const halo = regions.splittable(jobs.rules.get(@intCast(j)), in.store, plan.split_rows) orelse continue;
        try splits.ensureUnusedCapacity(gpa, 1);
        const found = try gpa.alloc(Found, count);
        errdefer gpa.free(found);
        @memset(found, .{});
        const results = try gpa.alloc(Error!void, count);
        @memset(results, {});
        split_of[j] = @intCast(splits.items.len);
        splits.appendAssumeCapacity(.{ .job = @intCast(j), .halo = halo, .left = .init(count), .found = found, .results = results });
    };
    // The dispatch order: cluster tasks, whole jobs, regions.
    var tasks: std.ArrayList(Task) = .empty;
    defer tasks.deinit(gpa);
    try tasks.ensureTotalCapacityPrecise(gpa, n + splits.items.len * (@as(usize, count) + 1) - splits.items.len);
    for (splits.items) |sp| tasks.appendAssumeCapacity(.{ .job = sp.job, .part = Task.clusters });
    const wholes = tasks.items.len;
    for (split_of, 0..) |sp, j| if (sp == Stage.whole_job) tasks.appendAssumeCapacity(.{ .job = @intCast(j), .part = Task.whole });
    const parts = tasks.items.len;
    for (splits.items) |sp| for (0..count) |r| tasks.appendAssumeCapacity(.{ .job = sp.job, .part = @intCast(r) });
    switch (plan.order) {
        .deck => {},
        .shuffled => |seed| {
            var prng: std.Random.DefaultPrng = .init(seed);
            const random = prng.random();
            random.shuffleWithIndex(Task, tasks.items[0..wholes], u32);
            random.shuffleWithIndex(Task, tasks.items[wholes..parts], u32);
            random.shuffleWithIndex(Task, tasks.items[parts..], u32);
        },
    }
    // Each job's findings and run row, and its result.
    const found = try gpa.alloc(Found, n);
    defer gpa.free(found);
    @memset(found, .{});
    defer for (found) |*f| f.deinit(gpa);
    const results = try gpa.alloc(Error!void, n);
    defer gpa.free(results);
    @memset(results, {});
    const w: u16 = @intCast(@max(1, @min(most, tasks.items.len)));
    var kernels = device;
    kernels.threads = @max(1, device.threads / w);
    var stage: Stage = .{ .gpa = gpa, .kernels = kernels, .jobs = jobs, .in = in, .tasks = tasks.items, .found = found, .results = results, .split_of = split_of, .splits = splits.items, .plan = plan };
    stage.runOn(w);
    assert(stage.ticket.load(.monotonic) >= tasks.items.len);
    // Deck order: each split rule merged, the first failure, then the merge.
    for (splits.items) |*sp| {
        assert(sp.left.load(.monotonic) == 0);
        results[sp.job] = mergeRegions(gpa, &stage, sp, &found[sp.job]);
        stage.stored(sp.job);
    }
    for (results, 0..) |r, j| r catch |e| {
        if (in.done) |done| try done.fail(j);
        return e;
    };
    for (found) |*f| {
        try out.extend(gpa, &f.violations);
        try runs.appendSlice(gpa, f.runs.items);
    }
    assert(runs.items.len == n);
}

// ---- private ----

/// A split rule's regions into `f`, in region order, their runs summed;
/// the rule run whole on this thread when a region did not run.
fn mergeRegions(gpa: Allocator, stage: *const Stage, sp: *const Split, f: *Found) Error!void {
    try sp.prepared;
    for (sp.results) |r| try r;
    const all_ran = for (sp.found) |*region| {
        assert(region.runs.items.len == 1);
        if (region.runs.items[0].outcome != .ran) break false;
    } else true;
    if (!all_ran) {
        var s: Scratch = .{ .p = .{ .device = stage.kernels } };
        defer s.deinit(gpa);
        return check.drc.runRule(gpa, &s, stage.jobs.rules, sp.job, stage.in.store, stage.in.poly_net, stage.in.request, &f.violations, &f.runs);
    }
    var merged: RuleRun = .{ .rule = stage.jobs.rules.id.items[sp.job], .outcome = .ran, .examined = 0, .violations = 0 };
    for (sp.found) |*region| {
        try f.violations.extend(gpa, &region.violations);
        merged.examined += region.runs.items[0].examined;
        merged.violations += region.runs.items[0].violations;
    }
    try f.runs.append(gpa, merged);
    assert(merged.violations == f.violations.len());
}
