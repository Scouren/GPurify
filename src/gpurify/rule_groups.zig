//! Rule groups: a flat DRC of a large layout runs its rules in groups,
//! inside the load, so that only one group's derived layers are held at a
//! time. In: the drawn layout and the compiled deck. Out: the findings and
//! records of every group but the last (`Early`), the store cut back to the
//! drawn layers, and `LayerTable.uses` left at what the rest of the run
//! reads: the last group's layers are then derived as an ungrouped run
//! derives all of them, and every later stage sees the store it always saw.
//!
//! The report is the ungrouped run's, byte for byte. A rule runs whole in
//! one group. Its findings name their shapes by layer and number in the
//! layer, which no group changes; the ids that carry them (`Early.first`)
//! ascend by layer as the flat rows do, so findings that tie on all else
//! keep their order. Every rule that reads a net is in the last group, the
//! one extraction follows, as are the measures and what ERC, LVS, PEX, the
//! waivers and the connectivity read.
//!
//! The cut depends on the deck and the layout alone (`Plan`): the rules in
//! deck order, cut where the layers read so far pass an equal share of all
//! the rules read. Never on time, threads or free memory.
//!
//! A failure in a group is not reported from here. The store is cut back,
//! what the groups found is dropped, and the run goes on ungrouped: it
//! meets the failure where an ungrouped run meets it, with that run's
//! message.
//!
//! These runs keep one group: a per-cell or tiled DRC (they read the flat
//! store for a few rules, or never build it), `--early-rules` and
//! `--incremental`, the resident server's checks among them (they read
//! every layer's rows after the load), a checkpoint (its units are stored
//! after the load, and hold shape ids of the ungrouped store: so no state
//! depends on the groups, and none is keyed on them), a staged deck (a
//! stage's rules wait for the one before), and a deck with custom rules
//! (their code may read any layer) or a `waive ... path` (it reads the
//! shapes of a finding).
//!
//! Six questions:
//! 1. In/out: the drawn store to findings.
//! 2. How many: at most `large_groups` groups; a deck's rules and layers.
//! 3. How wide: a group number a rule, a row a layer found on.
//! 4. Access: groups in order, each group's rules as the scheduler takes them.
//! 5. Lifetime: `Early` is the load's; a group's layers are the group's.
//! 6. Parallel: within a group, over its rules (schedule.zig).
//!
//! Contents:
//! - `pub const Plan = struct { count, least, cuts }`, `pub const How = struct`
//! - `pub const least_vertices`, `pub const large_groups`
//! - `pub const Early = struct`, `has(e: *const Early, rule: StrId) bool`, `nameInto(e: *const Early, gpa: Allocator, layers: *const LayerTable, v: *Violations) Allocator.Error!void`,
//!   `stored(e: *const Early, store: *const GeometryStore, shape: PolyId) PolyId`,
//!   `rest(e: *const Early, arena: Allocator, sel: Select) Allocator.Error!Select`
//! - `pub fn run(gpa: Allocator, arena: Allocator, how: How, sel: Select, loaded: *Loaded, work: *GeometryStore, cell_tags: []const u64) ?Early`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const GeometryStore = geom.GeometryStore;
const ingest = @import("ingest");
const LayerTable = ingest.deck.LayerTable;
const check = @import("check");
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const RuleSet = check.drc.RuleSet;
const readsNets = check.drc.rule_layers.readsNets;
const NetTable = check.topology.net.NetTable;
const hier_drc = @import("hier_drc/root.zig");
const schedule = @import("schedule.zig");
const reads = @import("reads.zig");
const Select = reads.Select;
const Loaded = @import("load.zig").Loaded;

/// A drawn layout below this many vertices runs in one group.
pub const least_vertices = 1_000_000;

/// The groups of a layout past `least_vertices`.
pub const large_groups = 4;

/// Where the rules are cut. The default is the production cut; the rest is
/// for tests.
pub const Plan = struct {
    /// How many groups; 0 leaves it to the layout's size.
    count: u8 = 0,
    /// The drawn vertices, over every placement, from which `count` 0 takes
    /// `large_groups` groups.
    least: u32 = least_vertices,
    /// The rule numbers, among those that may leave the last group, in deck
    /// order, that start a new group, ascending; empty cuts at equal shares.
    cuts: []const u32 = &.{},
};

/// How the DRC runs a group's rules: as its stage would.
pub const How = struct {
    mode: ?hier_drc.Mode,
    device: geom.Device,
    schedule: schedule.Plan,
    request: check.drc.Request,
    plan: Plan,
};

/// What the groups before the last found, in the load arena.
pub const Early = struct {
    /// The rules that ran, ascending.
    rules: []const StrId,
    violations: Violations,
    runs: []const RuleRun,
    /// The derived layers the groups held, ascending, and the id each one's
    /// shapes start at in `violations`: past every row of the store and
    /// below `no_shape`.
    layer: []const LayerId,
    first: []const u32,

    /// Whether `rule` ran.
    pub fn has(e: *const Early, rule: StrId) bool {
        return std.sort.binarySearch(StrId, e.rules, rule, orderId) != null;
    }

    /// Names the layers of the derived shapes in `v`.
    pub fn nameInto(e: *const Early, gpa: Allocator, layers: *const LayerTable, v: *Violations) Allocator.Error!void {
        for (e.layer, e.first) |layer, first| try v.layers.name(gpa, layers.name(layer), @fromBackingInt(first));
    }

    /// The row of `store`, the run's, that holds `shape`: another than its
    /// id for one an early group derived. Left as it is when the store does
    /// not hold its layer.
    pub fn stored(e: *const Early, store: *const GeometryStore, shape: PolyId) PolyId {
        if (@backingInt(shape) < store.polyCount() or shape == report.no_shape) return shape;
        const at = std.sort.upperBound(u32, e.first, @backingInt(shape), orderRow);
        assert(at != 0);
        if (store.isSkipped(e.layer[at - 1])) return shape;
        const rows = store.polysOnLayer(e.layer[at - 1]);
        const number = @backingInt(shape) - e.first[at - 1];
        assert(number < rows.end - rows.start);
        return @fromBackingInt(rows.start + number);
    }

    /// `sel` less the rules that ran: what the rest of the run reads.
    pub fn rest(e: *const Early, arena: Allocator, sel: Select) Allocator.Error!Select {
        var out = sel;
        const off = try std.mem.concat(arena, StrId, &.{ sel.deselected, e.rules });
        std.mem.sortUnstable(StrId, off, {}, idLess);
        out.deselected = off;
        return out;
    }
};

/// A rule's group while none is chosen, and for one the run leaves out.
const no_group = std.math.maxInt(u32);

/// One group's rows in the findings, and the layers' first rows it saw.
const Span = struct { from: u32, layer_start: []const u32 };

/// Runs every group of `loaded`'s DRC but the last over `work`, the drawn
/// store, and points `loaded.deck.deck.layers.uses` at what the rest reads.
/// Null, with `uses` as it was, when the run keeps one group (module doc);
/// the store holds the drawn layers alone either way.
pub fn run(gpa: Allocator, arena: Allocator, how: How, sel: Select, loaded: *Loaded, work: *GeometryStore, cell_tags: []const u64) ?Early {
    const layers = &loaded.deck.deck.layers;
    const uses = layers.uses;
    assert(work.polyCount() == work.layer_start.items[layers.derived_start]);
    const count = groupCount(how, sel, loaded, work);
    if (count < 2) return null;
    return groupsInto(gpa, arena, how, sel, loaded, work, cell_tags, count) catch {
        layers.uses = uses;
        return null;
    };
}

// ---- private ----

fn groupCount(how: How, sel: Select, loaded: *const Loaded, work: *const GeometryStore) u32 {
    const deck = &loaded.deck.deck;
    const flat = hier_drc.modeOf(how.mode, &deck.hierarchy) == .flat;
    if (!sel.drc or !flat or deck.stages.name.len != 0 or loaded.deck.custom.items.len != 0) return 1;
    for (deck.keyed_waivers) |w| if (w.key == .path) return 1;
    if (how.plan.cuts.len != 0) return @intCast(how.plan.cuts.len + 1);
    if (how.plan.count != 0) return how.plan.count;
    return if (work.verts_x.items.len < how.plan.least) 1 else large_groups;
}

/// `run`, failing where a group fails.
fn groupsInto(gpa: Allocator, arena: Allocator, how: How, sel: Select, loaded: *Loaded, work: *GeometryStore, cell_tags: []const u64, count: u32) !?Early {
    var own: std.heap.ArenaAllocator = .init(gpa);
    defer own.deinit();
    const a = own.allocator();
    const deck = &loaded.deck;
    const layers = &deck.deck.layers;
    var spec_of: std.AutoHashMapUnmanaged(StrId, u32) = .empty;
    for (deck.deck.rules.spec, 0..) |spec, k| try spec_of.put(a, spec.id, @intCast(k));
    var walk: reads.RuleReads = try .init(a, deck, &loaded.strings);
    const group = try cut(a, how.plan, sel, loaded, &spec_of, &walk, count);

    var violations: Violations = .{};
    defer violations.deinit(gpa);
    var runs: std.ArrayList(RuleRun) = .empty;
    defer runs.deinit(gpa);
    var spans: std.ArrayList(Span) = .empty;
    var ran: std.ArrayList(StrId) = .empty;
    var specs: std.ArrayList(u32) = .empty;
    for (0..count - 1) |g| {
        specs.clearRetainingCapacity();
        for (group, 0..) |of, k| if (of == g) {
            try specs.append(a, @intCast(k));
            try ran.append(a, deck.deck.rules.spec[k].id);
        };
        if (specs.items.len == 0) continue;
        var rules = deck.drc;
        rules.order = .empty;
        rules.id = .empty;
        rules.severity = .empty;
        for (deck.drc.order.items, deck.drc.id.items, deck.drc.severity.items) |slot, id, severity| if (group[spec_of.get(id).?] == g) {
            try rules.order.append(a, slot);
            try rules.id.append(a, id);
            try rules.severity.append(a, severity);
        };
        const uses = try a.alloc(LayerTable.Use, layers.len());
        walk.into(specs.items, uses);
        layers.uses = uses;
        // On failure too: no half group stays.
        defer work.cutBack(gpa, @fromBackingInt(layers.derived_start));
        try ingest.layout.deriveLayersInto(gpa, work, layers, &loaded.provenance, &loaded.strings, cell_tags);
        try spans.append(a, .{ .from = violations.len(), .layer_start = try a.dupe(u32, work.layer_start.items) });
        try rulesInto(gpa, how, loaded, work, &rules, &violations, &runs);
    }
    if (ran.items.len == 0) return null;
    std.mem.sortUnstable(StrId, ran.items, {}, idLess);
    var early: Early = .{ .rules = try arena.dupe(StrId, ran.items), .violations = .{}, .runs = try arena.dupe(RuleRun, runs.items), .layer = &.{}, .first = &.{} };
    try renumber(a, arena, layers, spans.items, &violations, &early);
    try early.violations.extend(arena, &violations);
    layers.uses = try reads.usesOf(arena, deck, &loaded.strings, try early.rest(arena, sel));
    return early;
}

/// Each deck rule's group, by its row of the rule table; `no_group` for
/// one the DRC does not run here.
fn cut(a: Allocator, plan: Plan, sel: Select, loaded: *const Loaded, spec_of: *const std.AutoHashMapUnmanaged(StrId, u32), walk: *reads.RuleReads, count: u32) Allocator.Error![]const u32 {
    const deck = &loaded.deck;
    const layers = &deck.deck.layers;
    const specs = deck.deck.rules.spec;
    const group = try a.alloc(u32, specs.len);
    @memset(group, no_group);
    // The rules the run selects, those that must be last marked so.
    const last = count - 1;
    for (0..deck.drc.len()) |j| {
        const id = deck.drc.id.items[j];
        if (sel.leavesOut(&deck.deck, &loaded.strings, id)) continue;
        const k = spec_of.get(id).?;
        if (group[k] != last) group[k] = if (readsNets(deck.drc.get(@intCast(j)))) last else 0;
    }
    // How many derived layers they read, those made for others counted.
    const uses = try a.alloc(LayerTable.Use, layers.len());
    const seen = try a.alloc(bool, layers.len());
    @memset(seen, false);
    var total: u64 = 0;
    for (group, 0..) |*g, k| if (g.* != no_group) {
        walk.into(&.{@intCast(k)}, uses);
        total += unseen(layers, uses, seen);
        if (!std.mem.allEqual(LayerTable.Use, uses[layers.netStart()..], .none)) g.* = last;
    };
    @memset(seen, false);
    var read: u64 = 0;
    var number: u32 = 0;
    for (group, 0..) |*g, k| if (g.* != no_group and g.* != last) {
        walk.into(&.{@intCast(k)}, uses);
        read += unseen(layers, uses, seen);
        g.* = if (plan.cuts.len != 0)
            @intCast(std.sort.upperBound(u32, plan.cuts, number, orderRow))
        else
            @intCast(@min(last, if (total == 0) 0 else @as(u64, count) * (read -| 1) / total));
        number += 1;
    };
    return group;
}

/// How many derived layers `uses` marks that `seen` does not, now marked.
fn unseen(layers: *const LayerTable, uses: []const LayerTable.Use, seen: []bool) u64 {
    var n: u64 = 0;
    for (uses[layers.derived_start..], seen[layers.derived_start..]) |u, *s| if (u != .none and !s.*) {
        s.* = true;
        n += 1;
    };
    return n;
}

/// `rules` over `work`, appended to `violations` and `runs`: on the rule
/// scheduler or one after another, as the DRC stage chooses.
fn rulesInto(gpa: Allocator, how: How, loaded: *const Loaded, work: *const GeometryStore, rules: *const RuleSet, violations: *Violations, runs: *std.ArrayList(RuleRun)) !void {
    var found: Violations = .{};
    defer found.deinit(gpa);
    var rows: std.ArrayList(RuleRun) = .empty;
    defer rows.deinit(gpa);
    if (schedule.sequential(how.device, how.schedule)) {
        var resident: geom.ResidentStore = .empty;
        defer resident.deinit();
        try check.drc.runWith(gpa, how.device, &resident, rules, work, null, how.request, &found, &rows);
    } else {
        const nets: NetTable = .{};
        const jobs: schedule.Jobs = .{ .rules = rules, .customs = &.{}, .measures = &.{} };
        const in: schedule.Inputs = .{ .store = work, .nets = &nets, .poly_net = null, .grid = loaded.grid, .strings = &loaded.strings, .exprs = loaded.deck.deck.measures.exprs.slice(), .request = how.request };
        try schedule.run(gpa, how.device, how.schedule, jobs, in, &found, &rows);
    }
    assert(rows.items.len == rules.len());
    try violations.extend(gpa, &found);
    try runs.appendSlice(gpa, rows.items);
}

/// Gives every derived shape in `v` an id no group's rows decide
/// (`Early.first`), from the rows of the group that found it.
fn renumber(a: Allocator, arena: Allocator, layers: *const LayerTable, spans: []const Span, v: *Violations, early: *Early) !void {
    const n = layers.len();
    const first = try a.alloc(u64, n);
    var total: u64 = 0;
    for (layers.derived_start..n) |l| {
        var rows: u32 = 0;
        for (spans) |s| rows = @max(rows, s.layer_start[l + 1] - s.layer_start[l]);
        first[l] = total;
        total += rows;
    }
    // A store holds under 2^32 vertices, so its rows end below a third.
    if (total > std.math.maxInt(u32) / 2) return error.TooManyShapes;
    const base = @backingInt(report.no_shape) - total;
    var layer: std.ArrayList(LayerId) = .empty;
    var start: std.ArrayList(u32) = .empty;
    for (layers.derived_start..n) |l| if ((if (l + 1 == n) total else first[l + 1]) != first[l]) {
        try layer.append(arena, @fromBackingInt(@as(u16, @intCast(l))));
        try start.append(arena, @intCast(base + first[l]));
    };
    for (spans, 0..) |s, g| {
        const to = if (g + 1 == spans.len) v.len() else spans[g + 1].from;
        const drawn = s.layer_start[layers.derived_start];
        for ([_][]PolyId{ v.shape_a.items[s.from..to], v.shape_b.items[s.from..to] }) |column| for (column) |*id| {
            const row = @backingInt(id.*);
            if (row < drawn or id.* == report.no_shape) continue;
            const l = std.sort.upperBound(u32, s.layer_start, row, orderRow) - 1;
            assert(l >= layers.derived_start and l < n);
            id.* = @fromBackingInt(@as(u32, @intCast(base + first[l] + row - s.layer_start[l])));
        };
    }
    early.layer = layer.items;
    early.first = start.items;
}

fn orderRow(a: u32, b: u32) std.math.Order {
    return std.math.order(a, b);
}

fn orderId(a: StrId, b: StrId) std.math.Order {
    return std.math.order(@backingInt(a), @backingInt(b));
}

fn idLess(_: void, a: StrId, b: StrId) bool {
    return @backingInt(a) < @backingInt(b);
}
