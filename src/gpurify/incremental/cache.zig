//! The DRC region cache (catalog FLOW-008): one stage's rules over the
//! loaded store, each rule whose kind sums over clusters answered region
//! by region from the previous run's state, only the regions an edit
//! touched run again. In: a `Session` (the previous `State`, if any, and
//! the one this run writes), the stage's rules and the flat store. Out:
//! for each rule it answers, its findings in flat rows and one `RuleRun`
//! equal to the whole run's, the rule flagged `taken` for the caller, and
//! its regions in `session.next`; every other rule is the caller's to run
//! as it would without a state.
//!
//! The route table (`routeOf`): a rule goes by region when its kind's
//! findings and `examined` count sum over clusters of shapes farther apart
//! than its reach (the per-cell route's `.figure` and `.reach` kinds,
//! held to the flat run by `hier_drc`'s and PAR's differentials) and
//! `regions.splittable` takes it on this store (its layers computed
//! polygons, rectilinear unless its kind measures any angle alike). A
//! net kind whose verdict reads the nets only by equality within its
//! reach (`net_regions`: `net_spacing`) goes by region too, over its
//! layers and the drawn layers its derived ones take nets from, each
//! region run with its rows' nets; its regions also hold their rows' net
//! classes (state.zig), and a region is reused only while the net column
//! parts its rows the same way, so an edit that joins or splits nets
//! re-checks exactly the regions whose rows it joined or split. The net
//! column itself is the extraction's, traced whole. Every other rule runs
//! whole: a kind that reads windows over the die (`global`), the nets
//! otherwise (`nets`), or that no differential holds per cluster
//! (`unproven`); the deck's custom and measure rules; and a rule whose
//! region did not run.
//!
//! A region is a union of whole clusters (rows within the rule's reach of
//! each other, transitively, on every layer it reads), so the rule's
//! findings on the store are the union of its findings on each region's
//! own store, and its `examined` the sum. The previous run's region is
//! reused when its rows are all in this store (matched by `keys.row`, a
//! hash held once on each side), in the same order, under the same reach,
//! and no other row lies within the reach of one of them: its own store
//! is then byte for byte the one the previous run checked, so its
//! findings and count are. Every other row runs again, clustered and
//! dealt into new regions of about `Options.region_rows` rows.
//!
//! What the caller guarantees, unchecked here: `previous` was written by
//! a run of the same deck (a rule is found by its name alone, so another
//! rule under the same name would reuse the wrong findings) with the same
//! marker request (a region's findings carry markers or not as they were
//! made); one store for every `run` of a session. cli/incremental.zig
//! holds the first two by the state's deck and options keys. What the
//! cache checks itself, per region: every row still there by content, in
//! the same order, the same reach, no other row within it, for a net rule
//! the same net classes, and that each
//! region it runs again ran and made no column a state cannot hold.
//!
//! Cites: regions.zig (subStore, assign, toFlat), hier_drc/kinds.zig
//! (route, haloOf).
//!
//! Contents:
//! - `pub const Options = struct { region_rows, force_halo, ignore_nets }`
//! - `pub const Route = enum { regions, net_regions, global, nets, unproven }`, `pub fn routeOf(kind: Kind) Route`
//! - `pub const Trace = struct`, `Trace.Whole = enum { kind, layers, region }`, `pub const Session = struct`, `Session.init`
//! - `pub fn run(gpa: Allocator, session: *Session, device: Device, rules: *const RuleSet, store: *const GeometryStore, poly_net: ?[]const u32, strings: *const StrTable, request: Request, taken: []bool, out: *Violations, runs: *std.ArrayList(RuleRun)) Error!void`
//! - `pub fn writeTable(w: *std.Io.Writer) std.Io.Writer.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Bbox = geom.Bbox;
const Device = geom.Device;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const StrTable = geom.StrTable;
const GeometryStore = geom.GeometryStore;
const check = @import("check");
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const RuleSet = check.drc.RuleSet;
const Request = check.drc.Request;
const Kind = check.drc.Kind;
const regions = @import("../regions.zig");
const route = @import("../hier_drc/root.zig").kinds;
const no_net = check.proximity.no_net;
const keys = @import("keys.zig");
const tasks = @import("tasks.zig");
const schedule = @import("../schedule.zig");
const state_ = @import("state.zig");
const State = state_.State;

/// The DRC kernels' errors and memory.
pub const Error = check.drc.scratch.Error || Allocator.Error;

/// How the cache cuts a rule into regions.
pub const Options = struct {
    /// The rows a new region aims at: fewer re-check less after an edit,
    /// more keep the state smaller. At least 1.
    region_rows: u32 = 4096,
    /// Tests only: every rule's reach replaced by this, a mutation the
    /// differential against the full run must catch.
    force_halo: ?Dbu = null,
    /// Tests only: a net rule's region reused whatever its rows' nets now,
    /// the stale reuse the differential must catch.
    ignore_nets: bool = false,
};

/// How a DRC kind runs under `--incremental` (module doc).
pub const Route = enum { regions, net_regions, global, nets, unproven };

/// What the cache did with one rule.
pub const Trace = struct {
    rule: geom.StrId,
    /// Null: by region. Else why it ran whole.
    whole: ?Whole = null,
    /// Regions taken from the previous state, and their findings.
    kept: u32 = 0,
    found_kept: u32 = 0,
    /// Regions run again, and their rows.
    ran: u32 = 0,
    rows_ran: u64 = 0,

    pub const Whole = enum { kind, layers, region };
};

/// One run's incremental context: the caller's state in, the state this
/// run leaves, and what each rule did. Every list lives in `arena`, which
/// must outlive the session; `previous` must too.
pub const Session = struct {
    arena: Allocator,
    previous: ?*const State,
    options: Options = .{},
    /// Filled by `run`: the store's row hashes and each rule it answered.
    next: State = .{},
    trace: std.ArrayList(Trace) = .empty,
    /// Per previous state row, its row in this store, or `none`; built
    /// with `next.rows` by the first `run`.
    old_to_new: []u32 = &.{},
    prepared: bool = false,

    /// A session over `previous` (null: no state, every rule runs whole
    /// once by region). Asserts `options.region_rows >= 1`.
    pub fn init(arena: Allocator, previous: ?*const State, options: Options) Session {
        assert(options.region_rows >= 1);
        if (options.force_halo) |h| assert(h >= 0);
        return .{ .arena = arena, .previous = previous, .options = options };
    }
};

/// A row with no counterpart.
const none = std.math.maxInt(u32);

/// One rule's course through `run`: why it runs whole, or its entry,
/// its previous regions, what planning found, and its tasks
/// `first..first + count` of the stage's.
const Plan = struct {
    trace: Trace,
    entry: state_.Rule,
    at: u32,
    old: ?*const state_.Rule = null,
    planned: Planned = .{},
    first: u32 = 0,
    count: u32 = 0,
};

/// What `planRegions` found for one rule, on `gpa`: the previous regions
/// kept (their index in the old rule and their rows here, CSR) and the
/// regions to run again; or its error.
const Planned = struct {
    kept: struct { k: std.ArrayList(u32) = .empty, rows: std.ArrayList(u32) = .empty, start: std.ArrayList(u32) = .empty } = .{},
    tasks: std.ArrayList(tasks.Task) = .empty,
    err: ?Error = null,

    fn deinit(p: *Planned, gpa: Allocator) void {
        p.kept.k.deinit(gpa);
        p.kept.rows.deinit(gpa);
        p.kept.start.deinit(gpa);
        for (p.tasks.items) |t| gpa.free(t.rows);
        p.tasks.deinit(gpa);
    }
};

/// The planning of every rule by region, one rule a call (`tasks.each`):
/// each writes only its own plan's `planned`.
const Planning = struct {
    gpa: Allocator,
    session: *const Session,
    rules: *const RuleSet,
    store: *const GeometryStore,
    nets: ?[]const u32,
    plans: []Plan,

    fn one(p: *const Planning, k: usize) void {
        const plan = &p.plans[k];
        if (plan.trace.whole != null) return;
        const nets = if (plan.entry.nets) p.nets.? else null;
        planRegions(p.gpa, p.session, p.rules, plan.at, p.store, nets, plan.old, plan.entry.halo, &plan.planned) catch |err| {
            plan.planned.err = err;
        };
    }
};

/// The route of every DRC kind: the per-cell route table read for the
/// cache, one exhaustive switch, so a new route is a compile error here.
pub fn routeOf(kind: Kind) Route {
    return switch (route.route(kind)) {
        .figure, .reach => .regions,
        .flat_global => .global,
        .flat_nets => switch (kind) {
            // Pairs within the limit, each judged by whether its two rows'
            // nets are one (spacing/net.zig `Need`), a derived row's net
            // taken from the drawn rows it overlaps: the verdict reads the
            // nets only by equality, within the reach. `examined` counts
            // the pairs of the relation within the limit.
            .net_spacing => .net_regions,
            else => .nets,
        },
        .flat_unproven => .unproven,
    };
}

/// Answers every rule of `rules` the cache takes (module doc): its
/// findings into `out` (flat rows, the rule's id), its run into `runs`,
/// `taken[at]` set, its regions into `session.next`. `store` must be the
/// same at every call of one session. The regions to run again, of every
/// rule, run together on the device's workers (tasks.zig). Asserts
/// `taken` has one flag per rule, none set.
pub fn run(gpa: Allocator, session: *Session, device: Device, rules: *const RuleSet, store: *const GeometryStore, poly_net: ?[]const u32, strings: *const StrTable, request: Request, taken: []bool, out: *Violations, runs: *std.ArrayList(RuleRun)) Error!void {
    assert(taken.len == rules.len());
    // A net column that does not cover the store is none.
    const nets: ?[]const u32 = if (poly_net) |n| (if (n.len == store.polyCount()) n else null) else null;
    for (taken) |t| assert(!t);
    if (!session.prepared) try prepare(gpa, session, store);
    assert(session.next.rows.items.len == store.polyCount());
    var plans: std.ArrayList(Plan) = .empty;
    defer {
        for (plans.items) |*p| p.planned.deinit(gpa);
        plans.deinit(gpa);
    }
    var work: std.ArrayList(tasks.Task) = .empty;
    defer {
        for (work.items) |t| gpa.free(t.rows);
        work.deinit(gpa);
    }
    // Each rule's route; a rule by region gets its entry and old regions.
    try plans.ensureTotalCapacity(gpa, rules.len());
    for (0..rules.len()) |at| {
        const rule = rules.get(@intCast(at));
        const id = rules.id.items[at];
        var plan: Plan = .{ .trace = .{ .rule = id }, .entry = undefined, .at = @intCast(at) };
        const by_nets = routeOf(std.meta.activeTag(rule)) == .net_regions;
        const reach: ?Dbu = switch (routeOf(std.meta.activeTag(rule))) {
            .regions => regions.splittable(rule, store, 1),
            .net_regions => netSplittable(rules, @intCast(at), store, nets),
            .global, .nets, .unproven => null,
        };
        if (routeOf(std.meta.activeTag(rule)) != .regions and !by_nets) {
            plan.trace.whole = .kind;
        } else if (reach) |halo| {
            const name = strings.resolve(id);
            plan.entry = try state_.Rule.init(session.arena, name, session.options.force_halo orelse halo, by_nets);
            plan.old = if (session.previous) |p| p.find(name) else null;
            if (plan.old) |o| if (o.nets != by_nets) {
                plan.old = null;
            };
        } else plan.trace.whole = .layers;
        plans.appendAssumeCapacity(plan);
    }
    // The regions kept and to run, rule by rule on the workers.
    const planning: Planning = .{ .gpa = gpa, .session = session, .rules = rules, .store = store, .nets = nets, .plans = plans.items };
    tasks.each(schedule.workers(device), plans.items.len, &planning, Planning.one);
    for (plans.items) |*plan| if (plan.trace.whole == null) {
        if (plan.planned.err) |err| return err;
        const kept = &plan.planned.kept;
        const old = plan.old;
        for (kept.k.items, 0..) |k, c| {
            const rows = kept.rows.items[kept.start.items[c]..kept.start.items[c + 1]];
            const classes = if (plan.entry.nets) try classesOf(session.arena, nets.?, rows) else null;
            try plan.entry.addRegion(session.arena, rows, classes, old.?.examined.items[k], &old.?.found, old.?.foundOf(k));
            plan.trace.kept += 1;
            plan.trace.found_kept += old.?.foundOf(k)[1] - old.?.foundOf(k)[0];
        }
        plan.first = @intCast(work.items.len);
        plan.count = @intCast(plan.planned.tasks.items.len);
        try work.appendSlice(gpa, plan.planned.tasks.items);
        plan.planned.tasks.clearRetainingCapacity();
    };
    const results = try gpa.alloc(tasks.Result, work.items.len);
    defer {
        for (results) |*r| r.deinit(gpa);
        gpa.free(results);
    }
    @memset(results, .{});
    tasks.runAll(gpa, device, rules, store, nets, request, work.items, results);
    // The answers in rule order; the first error in rule order is returned.
    for (plans.items, 0..) |*plan, at| {
        const id = rules.id.items[at];
        if (plan.trace.whole != null) {
            try session.trace.append(session.arena, plan.trace);
            continue;
        }
        const mine = results[plan.first..][0..plan.count];
        for (mine) |r| if (r.err) |err| return err;
        const whole = for (mine) |r| {
            if (r.runs.items[0].outcome != .ran or !onlyMarkers(&r.found)) break true;
        } else false;
        if (whole) {
            plan.trace.whole = .region;
            try session.trace.append(session.arena, plan.trace);
            continue;
        }
        const entry = &plan.entry;
        for (mine, work.items[plan.first..][0..plan.count]) |*r, t| {
            const classes = if (entry.nets) try classesOf(session.arena, nets.?, t.rows) else null;
            try entry.addRegion(session.arena, t.rows, classes, r.runs.items[0].examined, &r.found, .{ 0, r.found.len() });
            plan.trace.ran += 1;
            plan.trace.rows_ran += t.rows.len;
        }
        // The answer, in flat rows: a state row is a store row.
        const before = out.len();
        var examined: u64 = 0;
        for (0..entry.regionCount()) |k| {
            const rows = entry.rowsOf(@intCast(k));
            const from = entry.foundOf(@intCast(k));
            examined += entry.examined.items[k];
            for (from[0]..from[1]) |row| {
                try out.pushRow(gpa, &entry.found, @intCast(row));
                const last = out.len() - 1;
                out.rule.items[last] = id;
                for ([_]*PolyId{ &out.shape_a.items[last], &out.shape_b.items[last] }) |sh| {
                    if (sh.* != report.no_shape) sh.* = @fromBackingInt(rows[@backingInt(sh.*)]);
                }
            }
        }
        try runs.append(gpa, .{ .rule = id, .outcome = .ran, .examined = examined, .violations = out.len() - before });
        try session.next.rules.append(session.arena, entry.*);
        try session.trace.append(session.arena, plan.trace);
        taken[at] = true;
    }
}

/// The route table, one line per kind in kind order: `name route`.
pub fn writeTable(w: *std.Io.Writer) std.Io.Writer.Error!void {
    for (std.enums.values(Kind)) |k| try w.print("{s} {s}\n", .{ k.name(), @tagName(routeOf(k)) });
}

// ---- private ----

/// Hashes every row of `store` into `session.next.rows` and matches the
/// previous state's rows to them: a hash held once on each side.
fn prepare(gpa: Allocator, session: *Session, store: *const GeometryStore) Allocator.Error!void {
    const n = store.polyCount();
    const rows = try session.arena.alloc(u128, n);
    for (rows, 0..) |*h, r| h.* = keys.row(store, @fromBackingInt(@as(u32, @intCast(r))));
    session.next.rows = .fromOwnedSlice(rows);
    session.prepared = true;
    const previous = session.previous orelse return;
    const old = previous.rows.items;
    session.old_to_new = try session.arena.alloc(u32, old.len);
    @memset(session.old_to_new, none);
    const new_order = try sortedBy(gpa, rows);
    defer gpa.free(new_order);
    const old_order = try sortedBy(gpa, old);
    defer gpa.free(old_order);
    // Merge the two sorted lists one hash at a time.
    var i: usize = 0;
    var j: usize = 0;
    while (i < old_order.len and j < new_order.len) {
        const a = old[old_order[i]];
        const b = rows[new_order[j]];
        if (a < b) {
            i += 1;
        } else if (b < a) {
            j += 1;
        } else {
            const i_end = runEnd(old, old_order, i);
            const j_end = runEnd(rows, new_order, j);
            if (i_end - i == 1 and j_end - j == 1) session.old_to_new[old_order[i]] = new_order[j];
            i = i_end;
            j = j_end;
        }
    }
}

/// Indices of `hashes`, ascending by hash.
fn sortedBy(gpa: Allocator, hashes: []const u128) Allocator.Error![]u32 {
    const order = try gpa.alloc(u32, hashes.len);
    for (order, 0..) |*o, k| o.* = @intCast(k);
    std.sort.pdq(u32, order, hashes, struct {
        fn less(h: []const u128, a: u32, b: u32) bool {
            return h[a] < h[b];
        }
    }.less);
    return order;
}

/// The end of the run of equal hashes starting at `from`.
fn runEnd(hashes: []const u128, order: []const u32, from: usize) usize {
    var end = from + 1;
    while (end < order.len and hashes[order[end]] == hashes[order[from]]) end += 1;
    return end;
}

/// Rule `at` region by region (module doc), into `out`: the previous
/// regions still valid, and every other row of its layers clustered and
/// dealt into new regions, one task each. Reads `session` only.
fn planRegions(gpa: Allocator, session: *const Session, rules: *const RuleSet, at: u32, store: *const GeometryStore, nets: ?[]const u32, old: ?*const state_.Rule, halo: Dbu, out: *Planned) Error!void {
    var buf: [regions.max_clustered]LayerId = undefined;
    const layers = layersOf(rules, at, &buf).?; // `netSplittable` turned the others away
    var classes: std.ArrayList(u32) = .empty;
    defer classes.deinit(gpa);
    // Each previous region whose rows are all here, in order: a candidate.
    const covered = try gpa.alloc(bool, store.polyCount());
    defer gpa.free(covered);
    @memset(covered, false);
    var kept: std.ArrayList(u32) = .empty;
    defer kept.deinit(gpa);
    var mapped: std.ArrayList(u32) = .empty;
    defer mapped.deinit(gpa);
    var mapped_start: std.ArrayList(u32) = .empty;
    defer mapped_start.deinit(gpa);
    try mapped_start.append(gpa, 0);
    if (old) |o| if (o.halo == halo) for (0..o.regionCount()) |k| {
        const rows = o.rowsOf(@intCast(k));
        const start = mapped.items.len;
        const whole = for (rows, 0..) |r, j| {
            const now = session.old_to_new[r];
            if (now == none or (j > 0 and now <= mapped.items[mapped.items.len - 1])) break false;
            try mapped.append(gpa, now);
        } else true;
        // A net rule's region: its rows' nets must part them as before.
        const parted = !whole or nets == null or session.options.ignore_nets or blk: {
            classes.clearRetainingCapacity();
            try classesInto(gpa, nets.?, mapped.items[start..], &classes);
            break :blk std.mem.eql(u32, classes.items, o.classesOf(@intCast(k)));
        };
        if (!whole or !parted) {
            mapped.shrinkRetainingCapacity(start);
            continue;
        }
        try kept.append(gpa, @intCast(k));
        try mapped_start.append(gpa, @intCast(mapped.items.len));
        for (mapped.items[start..]) |r| covered[r] = true;
    };
    // A candidate with a row within the reach of an uncovered row is not a
    // union of whole clusters here: its rows join the rest. Each pass drops
    // at least one candidate or ends.
    var dropped = try gpa.alloc(bool, kept.items.len);
    defer gpa.free(dropped);
    @memset(dropped, false);
    for (0..kept.items.len + 1) |_| {
        var loose: std.ArrayList(Bbox) = .empty;
        defer loose.deinit(gpa);
        for (layers) |l| {
            const r = store.polysOnLayer(l);
            for (r.start..r.end) |row| if (!covered[row]) try loose.append(gpa, store.polyBbox(@fromBackingInt(@as(u32, @intCast(row)))));
        }
        std.mem.sort(Bbox, loose.items, {}, lessXlo);
        var widest: Dbu = 0;
        for (loose.items) |b| widest = @max(widest, b.xhi - b.xlo);
        var changed = false;
        for (kept.items, 0..) |_, c| {
            if (dropped[c]) continue;
            const near = for (mapped.items[mapped_start.items[c]..mapped_start.items[c + 1]]) |row| {
                if (nearAny(loose.items, widest, store.polyBbox(@fromBackingInt(row)), halo)) break true;
            } else false;
            if (!near) continue;
            dropped[c] = true;
            changed = true;
            for (mapped.items[mapped_start.items[c]..mapped_start.items[c + 1]]) |row| covered[row] = false;
        }
        if (!changed) break;
    } else unreachable;
    try out.kept.start.append(gpa, 0);
    for (kept.items, 0..) |k, c| if (!dropped[c]) {
        try out.kept.k.append(gpa, k);
        try out.kept.rows.appendSlice(gpa, mapped.items[mapped_start.items[c]..mapped_start.items[c + 1]]);
        try out.kept.start.append(gpa, @intCast(out.kept.rows.items.len));
    };
    // The rest, clustered and dealt into new regions.
    var rest: std.ArrayList(PolyId) = .empty;
    defer rest.deinit(gpa);
    for (layers) |l| {
        const r = store.polysOnLayer(l);
        for (r.start..r.end) |row| if (!covered[row]) try rest.append(gpa, @fromBackingInt(@as(u32, @intCast(row))));
    }
    if (rest.items.len == 0) return;
    std.mem.sort(PolyId, rest.items, {}, lessPoly);
    const count: u16 = @intCast(@min(std.math.maxInt(u16), (rest.items.len + session.options.region_rows - 1) / session.options.region_rows));
    // Every row of the layers left (a first run): cluster on the store
    // itself; its rows on these layers are `rest`, in the same order.
    var part: GeometryStore = .empty;
    defer part.deinit(gpa);
    var all: u64 = 0;
    for (layers) |l| all += store.polysOnLayer(l).len();
    const whole = all == rest.items.len;
    if (!whole) try regions.subStore(gpa, store, rest.items, &part);
    var assignment = try regions.assign(gpa, if (whole) store else &part, layers, halo, count, 0);
    defer assignment.deinit(gpa);
    try out.tasks.ensureUnusedCapacity(gpa, assignment.regionCount());
    for (0..assignment.regionCount()) |k| {
        const local = assignment.of(@intCast(k));
        if (local.len == 0) continue;
        const flat = try gpa.alloc(u32, local.len);
        for (flat, local) |*f, r| f.* = if (whole) @backingInt(r) else @backingInt(rest.items[@backingInt(r)]);
        out.tasks.appendAssumeCapacity(.{ .rule = at, .rows = flat, .nets = nets != null });
    }
}

/// Rule `at`'s layers, ascending and distinct: `regions.layersOf`, and for
/// `net_spacing` each derived layer's net sources (`RuleSet.netSources`),
/// which its verdict reads through the overlap. Null past `regions.max_clustered`.
fn layersOf(rules: *const RuleSet, at: u32, out: *[regions.max_clustered]LayerId) ?[]const LayerId {
    var own: [7]LayerId = undefined;
    const base = regions.layersOf(rules.get(at), &own);
    var n: usize = 0;
    for (base) |l| {
        out[n] = l;
        n += 1;
    }
    if (rules.get(at) == .net_spacing) for (base) |l| for (rules.netSources(l)) |src| {
        if (std.mem.indexOfScalar(LayerId, out[0..n], src) != null) continue;
        if (n == regions.max_clustered) return null;
        out[n] = src;
        n += 1;
    };
    std.mem.sort(LayerId, out[0..n], {}, lessLayer);
    return out[0..n];
}

/// A net rule's reach when it may run region by region: a net column,
/// every layer it reads (`layersOf`) computed polygons, rectilinear, and
/// no more of them than `regions.max_clustered`, and at least one row; else null.
fn netSplittable(rules: *const RuleSet, at: u32, store: *const GeometryStore, nets: ?[]const u32) ?Dbu {
    if (nets == null) return null;
    const rule = rules.get(at);
    const limit = switch (rule) {
        .net_spacing => |r| r.limit,
        else => unreachable,
    };
    var buf: [regions.max_clustered]LayerId = undefined;
    var rows: u64 = 0;
    for (layersOf(rules, at, &buf) orelse return null) |l| {
        if (@backingInt(l) >= store.layerCount()) return null;
        if (store.isUncomputed(l) or store.edgesOnLayer(l).len != 0) return null;
        const r = store.polysOnLayer(l);
        rows += r.len();
        for (r.start..r.end) |row| {
            const ring = store.polyVerts(@fromBackingInt(@as(u32, @intCast(row))));
            for (ring.xs, ring.ys, 0..) |x, y, i| {
                const j = if (i + 1 == ring.xs.len) 0 else i + 1;
                if (x != ring.xs[j] and y != ring.ys[j]) return null;
            }
        }
    }
    return if (rows == 0) null else limit;
}

/// Each of `rows`' net class (state.zig): the place in `rows` of the first
/// row on its net, `no_class` for a row on no net.
fn classesInto(gpa: Allocator, nets: []const u32, rows: []const u32, out: *std.ArrayList(u32)) Allocator.Error!void {
    try out.ensureUnusedCapacity(gpa, rows.len);
    var first: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer first.deinit(gpa);
    for (rows, 0..) |r, j| {
        const net = nets[r];
        if (net == no_net) {
            out.appendAssumeCapacity(state_.no_class);
            continue;
        }
        const got = try first.getOrPut(gpa, net);
        if (!got.found_existing) got.value_ptr.* = @intCast(j);
        out.appendAssumeCapacity(got.value_ptr.*);
    }
}

/// `classesInto`, in `arena`.
fn classesOf(arena: Allocator, nets: []const u32, rows: []const u32) Allocator.Error![]const u32 {
    var out: std.ArrayList(u32) = .empty;
    try classesInto(arena, nets, rows, &out);
    return out.items;
}

fn lessLayer(_: void, a: LayerId, b: LayerId) bool {
    return @backingInt(a) < @backingInt(b);
}

/// Whether `v` carries no sparse column a state does not hold.
fn onlyMarkers(v: *const Violations) bool {
    return v.fix_row.items.len == 0 and v.load_row.items.len == 0 and v.subject_row.items.len == 0 and v.label_row.items.len == 0 and v.prop_row.items.len == 0 and v.differences.len() == 0;
}

/// Whether a box of `sorted` (by `xlo`, none wider than `widest`) comes
/// within `halo` of `b` on both axes, touching at 0.
fn nearAny(sorted: []const Bbox, widest: Dbu, b: Bbox, halo: Dbu) bool {
    // The first box that can reach `b` from the left starts at or after this.
    const from = b.xlo - halo - widest;
    var k = std.sort.lowerBound(Bbox, sorted, from, struct {
        fn order(x: Dbu, box: Bbox) std.math.Order {
            return std.math.order(x, box.xlo);
        }
    }.order);
    while (k < sorted.len and sorted[k].xlo <= b.xhi + halo) : (k += 1) {
        const o = sorted[k];
        const gx = @max(o.xlo - b.xhi, b.xlo - o.xhi, 0);
        const gy = @max(o.ylo - b.yhi, b.ylo - o.yhi, 0);
        if (gx <= halo and gy <= halo) return true;
    }
    return false;
}

fn lessXlo(_: void, a: Bbox, b: Bbox) bool {
    return a.xlo < b.xlo;
}

fn lessPoly(_: void, a: PolyId, b: PolyId) bool {
    return @backingInt(a) < @backingInt(b);
}

// ---- tests ----

test "every kind the per-cell route takes goes by region, the rest whole" {
    // Oracle: the definition, by hand: min_spacing is a reach kind,
    // min_width a figure kind, density global, net_spacing a net kind
    // judged by net equality, stack_spacing another net kind, eol_spacing
    // unproven.
    try std.testing.expectEqual(Route.regions, routeOf(.min_spacing));
    try std.testing.expectEqual(Route.regions, routeOf(.min_width));
    try std.testing.expectEqual(Route.global, routeOf(.density));
    try std.testing.expectEqual(Route.net_regions, routeOf(.net_spacing));
    try std.testing.expectEqual(Route.nets, routeOf(.stack_spacing));
    try std.testing.expectEqual(Route.unproven, routeOf(.eol_spacing));
}
