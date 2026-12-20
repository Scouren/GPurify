//! The region cache's work (catalog FLOW-008): every region the cache must
//! run again, of every rule it answers in one stage, run on the device's
//! workers, each into a slot of its own. In: the tasks (a rule, a region's
//! flat rows), the stage's rules and the flat store. Out: one `Result` per
//! task, in task order, so what the cache assembles never depends on the
//! schedule.
//!
//! The dependency DAG: a task reads the store and the rule set, both
//! read-only, and writes only its slot; no task reads another's. So every
//! task is ready at once, and `w` workers (schedule.zig's count for the
//! device) take them by ticket (`each`, which cache.zig's planning uses
//! too), each task on a DRC `Scratch` of its own, freed when it ends, with
//! `threads / w` threads for its kernels, as the rule scheduler shares
//! them.
//!
//! Contents:
//! - `pub const Task = struct { rule, rows, nets }`, `pub const Result = struct`, `Result.deinit`
//! - `pub fn runAll(gpa: Allocator, device: Device, rules: *const RuleSet, store: *const GeometryStore, poly_net: ?[]const u32, request: Request, tasks: []const Task, results: []Result) void`
//! - `pub fn each(workers: u16, n: usize, ctx: anytype, comptime f: fn (@TypeOf(ctx), usize) void) void`

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Device = geom.Device;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const check = @import("check");
const Violations = check.report.Violations;
const RuleRun = check.report.RuleRun;
const RuleSet = check.drc.RuleSet;
const Request = check.drc.Request;
const Scratch = check.drc.scratch.Scratch;
const regions = @import("../regions.zig");
const schedule = @import("../schedule.zig");

/// One region to run: rule `rule` of the set over flat rows `rows`,
/// ascending, with `nets` the net column's values of those rows.
pub const Task = struct { rule: u32, rows: []const u32, nets: bool = false };

/// One task's answer: its findings (shapes as places in `rows`) and run
/// row, or its error.
pub const Result = struct {
    found: Violations = .{},
    runs: std.ArrayList(RuleRun) = .empty,
    err: ?(check.drc.scratch.Error || Allocator.Error) = null,

    pub fn deinit(r: *Result, gpa: Allocator) void {
        r.found.deinit(gpa);
        r.runs.deinit(gpa);
    }
};

/// One `runAll`: what every task reads, and the slots they write.
const Run = struct {
    gpa: Allocator,
    kernels: Device,
    rules: *const RuleSet,
    store: *const GeometryStore,
    poly_net: ?[]const u32,
    request: Request,
    tasks: []const Task,
    results: []Result,

    /// Task `t` into its slot, on a scratch of its own.
    fn one(run: *const Run, t: usize) void {
        var s: Scratch = .{ .p = .{ .device = run.kernels } };
        defer s.deinit(run.gpa);
        const result = &run.results[t];
        runTask(run, &s, run.tasks[t], result) catch |err| {
            result.err = err;
        };
    }

    fn runTask(run: *const Run, s: *Scratch, task: Task, result: *Result) !void {
        const gpa = run.gpa;
        var one_store: GeometryStore = .empty;
        defer one_store.deinit(gpa);
        try regions.subStore(gpa, run.store, @ptrCast(task.rows), &one_store);
        // A net rule reads its rows' nets, in the region's row order.
        const nets: ?[]u32 = if (task.nets) try gpa.alloc(u32, task.rows.len) else null;
        defer if (nets) |own| gpa.free(own);
        if (nets) |own| for (own, task.rows) |*o, r| {
            o.* = run.poly_net.?[r];
        };
        try check.drc.runRule(gpa, s, run.rules, task.rule, &one_store, nets, run.request, &result.found, &result.runs);
        assert(result.runs.items.len == 1);
    }
};

/// Runs every task (module doc) into `results`, one per task.
pub fn runAll(gpa: Allocator, device: Device, rules: *const RuleSet, store: *const GeometryStore, poly_net: ?[]const u32, request: Request, tasks: []const Task, results: []Result) void {
    assert(tasks.len == results.len);
    if (tasks.len == 0) return;
    const w: u16 = @intCast(@min(schedule.workers(device), tasks.len));
    var kernels = device;
    kernels.threads = @max(1, device.threads / w);
    const run: Run = .{ .gpa = gpa, .kernels = kernels, .rules = rules, .store = store, .poly_net = poly_net, .request = request, .tasks = tasks, .results = results };
    each(w, tasks.len, &run, Run.one);
}

/// Calls `f(ctx, k)` once for every `k < n` on up to `workers` threads,
/// the caller's among them, each `k` taken by ticket; `f` must write only
/// what `k` owns. A thread that cannot be spawned leaves its share to the
/// others.
pub fn each(workers: u16, n: usize, ctx: anytype, comptime f: fn (@TypeOf(ctx), usize) void) void {
    assert(workers >= 1);
    if (n == 0) return;
    const Each = struct {
        ctx: @TypeOf(ctx),
        n: usize,
        ticket: std.atomic.Value(usize) = .init(0),

        fn work(e: *@This()) void {
            // Each pass takes one ticket: at most `n` calls, then done.
            for (0..e.n + 1) |_| {
                const k = e.ticket.fetchAdd(1, .monotonic);
                if (k >= e.n) return;
                f(e.ctx, k);
            }
            unreachable;
        }
    };
    var e: Each = .{ .ctx = ctx, .n = n };
    const w: usize = @min(workers, n, schedule.max_workers);
    var threads: [schedule.max_workers]std.Thread = undefined;
    var spawned: usize = 0;
    if (!builtin.single_threaded) for (threads[0 .. w - 1]) |*th| {
        th.* = std.Thread.spawn(.{}, Each.work, .{&e}) catch break;
        spawned += 1;
    };
    e.work();
    for (threads[0..spawned]) |th| th.join();
}
