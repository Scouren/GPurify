//! The early-stage rule subset (gap report S13, catalog FLOW-012): on an
//! early, dirty layout, run the rules that are cheap and local first and
//! report fast. In: the loaded deck and store, the rules the run already
//! leaves out (`RunOptions.deselected`) and the `Options`. Out: the rules
//! the early run leaves out as well, each with its reason, which the run
//! spine records and withholds as it does a deselected rule: every one is
//! listed by name, `not selected (early)` or `not reached (budget)`, and
//! none counts as clean.
//!
//! A rule's class is its kind's (classes.zig), widened by every derived
//! layer it reads (a layer selected by net is `connectivity`, one from the
//! layout's extent `global`), unless the deck states it: a rule a recipe
//! named `class_local`, `class_connectivity` or `class_global` holds takes
//! that class whatever its kind. A rule two of them hold refuses the run
//! (E3405). A rule the deck builder added in code (a custom rule) has no
//! kind and is `connectivity` unless a class recipe names it.
//!
//! The budget is in work units, never time, so 1 job and N jobs give the
//! same bytes: a rule's work is 1 plus the rows (polygons and edges) of the
//! flat store on the layers it reads, the count the scheduler's region
//! split weighs a rule by (`regions.splittable`). The local rules are
//! taken cheapest first (deck order among equals) while their summed work
//! fits the budget; the first that does not fit and every one after it is
//! not reached. A budget of 0 runs none.
//!
//! Contents:
//! - `pub const classes` (classes.zig), `pub const Class`
//! - `pub const Options = struct { budget: ?u64 }`, `pub const Selection = struct`, `Selection.joined(s: Selection, run_arena: Allocator, deselected: []const StrId) Allocator.Error![]const StrId`
//! - `pub const class_recipes: [3][]const u8`
//! - `pub fn select(run_arena: Allocator, loaded: *const Loaded, deselected: []const StrId, options: Options) Allocator.Error!Selection`
//! - `pub fn classOf(loaded: *const Loaded, id: StrId) Class`, `pub fn workOf(loaded: *const Loaded, id: StrId) u64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const LayerId = geom.LayerId;
const check = @import("check");
const RuleSpec = @import("ingest").deck.RuleSpec;
const Loaded = @import("../load.zig").Loaded;

pub const classes = @import("classes.zig");
pub const Class = classes.Class;

/// How an early run is bounded beyond its class: null runs every local rule.
pub const Options = struct {
    /// The most work units (module doc) the local rules run may sum to.
    budget: ?u64 = null,
};

/// What an early run leaves out besides the deselected rules: each list
/// ascending, the two disjoint from each other and from the deselected
/// ones. `refusal` is set, and both lists empty, when the deck's class
/// recipes contradict each other (E3405): the run refuses its checks.
/// Lives in the caller's arena.
pub const Selection = struct {
    /// The rules not classed local: `skipped: not_early`.
    not_early: []const StrId = &.{},
    /// The local rules past the budget: `skipped: over_budget`.
    unreached: []const StrId = &.{},
    refusal: ?[]const u8 = null,

    /// `deselected` and both lists, ascending: every rule the run does
    /// not run.
    pub fn joined(s: Selection, run_arena: Allocator, deselected: []const StrId) Allocator.Error![]const StrId {
        const out = try std.mem.concat(run_arena, StrId, &.{ deselected, s.not_early, s.unreached });
        std.mem.sortUnstable(StrId, out, {}, idLess);
        for (out[0..out.len -| 1], out[@min(1, out.len)..]) |a, b| assert(@backingInt(a) < @backingInt(b));
        return out;
    }
};

/// The recipe names that state a rule's class, in `Class` order.
pub const class_recipes = [3][]const u8{ "class_local", "class_connectivity", "class_global" };

/// The most distinct layers one rule reads, layer arguments and layer
/// parameters together.
const max_layers = 16;

/// One local rule, its work and its place in the deck.
const Costed = struct { id: StrId, work: u64, at: u32 };

/// The rules of `loaded`'s deck an early run under `options` leaves out
/// beyond `deselected` (ascending), and why (module doc).
pub fn select(run_arena: Allocator, loaded: *const Loaded, deselected: []const StrId, options: Options) Allocator.Error!Selection {
    assert(isAscending(deselected));
    if (try conflict(run_arena, loaded)) |why| return .{ .refusal = why };
    const rules = loaded.deck.provenance.items;
    var not_early: std.ArrayList(StrId) = .empty;
    var local: std.ArrayList(Costed) = .empty;
    for (rules, 0..) |p, at| {
        if (contains(deselected, p.id)) continue;
        if (classOf(loaded, p.id) != .local) {
            try not_early.append(run_arena, p.id);
            continue;
        }
        try local.append(run_arena, .{ .id = p.id, .work = workOf(loaded, p.id), .at = @intCast(at) });
    }
    // Cheapest first, deck order among equals; a prefix fits the budget.
    std.mem.sortUnstable(Costed, local.items, {}, cheaper);
    var unreached: std.ArrayList(StrId) = .empty;
    if (options.budget) |budget| {
        var spent: u64 = 0;
        const fit = for (local.items, 0..) |c, k| {
            if (c.work > budget - spent) break k;
            spent += c.work;
        } else local.items.len;
        assert(spent <= budget);
        for (local.items[fit..]) |c| try unreached.append(run_arena, c.id);
    }
    std.mem.sortUnstable(StrId, not_early.items, {}, idLess);
    std.mem.sortUnstable(StrId, unreached.items, {}, idLess);
    assert(not_early.items.len + local.items.len + deselected.len >= rules.len);
    return .{ .not_early = not_early.items, .unreached = unreached.items };
}

/// Rule `id`'s class (module doc): the deck's class recipe naming it, else
/// its kind's widened by the derived layers it reads. A rule with no kind
/// row (a custom rule) is `connectivity`.
pub fn classOf(loaded: *const Loaded, id: StrId) Class {
    const deck = &loaded.deck.deck;
    for (class_recipes, 0..) |name, c| if (deck.recipes.find(&loaded.strings, name)) |held| {
        if (std.mem.findScalar(StrId, held, id) != null) return @fromBackingInt(@intCast(c));
    };
    const spec = specOf(loaded, id) orelse return .connectivity;
    var class = kindClass(loaded, spec);
    var buf: [max_layers]LayerId = undefined;
    // More layers than one rule reads: no claim of locality.
    const read = layersOf(loaded, spec, &buf) orelse return .global;
    for (read) |l| class = class.widest(derivedClass(loaded, l));
    return class;
}

/// Rule `id`'s work (module doc): 1 plus the flat store's polygon and edge
/// rows on the layers it reads, a layer the store does not hold counting 0.
pub fn workOf(loaded: *const Loaded, id: StrId) u64 {
    const store = &loaded.store;
    var work: u64 = 1;
    const spec = specOf(loaded, id) orelse return work;
    var buf: [max_layers]LayerId = undefined;
    for (layersOf(loaded, spec, &buf) orelse &.{}) |l| {
        if (@backingInt(l) >= store.layerCount() or store.isUncomputed(l)) continue;
        work += store.polysOnLayer(l).len() + store.edgesOnLayer(l).len;
    }
    assert(work >= 1);
    return work;
}

// ---- private ----

fn cheaper(_: void, a: Costed, b: Costed) bool {
    return a.work < b.work or (a.work == b.work and a.at < b.at);
}

/// E3405 when one rule is in two class recipes, naming the first such
/// rule in deck order; else null.
fn conflict(run_arena: Allocator, loaded: *const Loaded) Allocator.Error!?[]const u8 {
    const deck = &loaded.deck.deck;
    for (loaded.deck.provenance.items) |p| {
        var first: ?usize = null;
        for (class_recipes, 0..) |name, c| if (deck.recipes.find(&loaded.strings, name)) |held| {
            if (std.mem.findScalar(StrId, held, p.id) == null) continue;
            if (first) |f| return try std.fmt.allocPrint(run_arena, "E3405: the rule `{s}` is in two class recipes, `{s}` and `{s}`", .{ loaded.strings.resolve(p.id), class_recipes[f], name });
            first = c;
        };
    }
    return null;
}

fn specOf(loaded: *const Loaded, id: StrId) ?RuleSpec {
    for (loaded.deck.deck.rules.spec) |s| if (s.id == id) return s;
    return null;
}

/// The class of a rule row's kind: a DRC or edge kind, an ERC kind, or a
/// `measure` rule's source.
fn kindClass(loaded: *const Loaded, spec: RuleSpec) Class {
    const name = loaded.strings.resolve(spec.kind);
    if (check.drc.kinds.byName(name)) |k| return classes.drcClass(k);
    if (check.erc.kinds.byName(name)) |k| return classes.ercClass(k);
    for (loaded.deck.measures.items) |m| if (m.id == spec.id) return classes.measureClass(m.source);
    return .connectivity;
}

/// The class a layer gives a rule reading it: its own operation's, widened
/// by its operands', down to the drawn layers (`local`).
fn derivedClass(loaded: *const Loaded, layer: LayerId) Class {
    const layers = &loaded.deck.deck.layers;
    var class: Class = .local;
    var stack: [256]LayerId = undefined;
    stack[0] = layer;
    var n: usize = 1;
    // Each pass pops one layer; a derived layer's operands precede it, so
    // the walk ends, bounded by the layer table's size per root.
    for (0..layers.len() * layers.len() + 1) |_| {
        if (n == 0) break;
        n -= 1;
        const l = stack[n];
        const op = layers.op(l) orelse continue;
        class = class.widest(classes.layerClass(op));
        for (layers.operands(l)) |o| {
            if (n == stack.len) return .global;
            stack[n] = o;
            n += 1;
        }
    } else unreachable;
    return class;
}

/// The distinct layers a rule row reads, its layer arguments and its layer
/// parameters, or null past `max_layers` of them.
fn layersOf(loaded: *const Loaded, spec: RuleSpec, out: *[max_layers]LayerId) ?[]const LayerId {
    const rules = loaded.deck.deck.rules;
    var n: usize = 0;
    for (rules.layersOf(spec)) |l| n = add(out, n, l) orelse return null;
    for (rules.paramsOf(spec)) |p| switch (p.value) {
        .layer => |l| n = add(out, n, l) orelse return null,
        else => {},
    };
    assert(n <= max_layers);
    return out[0..n];
}

/// `l` added to the first `n` of `out` unless there already; the new
/// count, or null when `out` is full.
fn add(out: *[max_layers]LayerId, n: usize, l: LayerId) ?usize {
    if (std.mem.findScalar(LayerId, out[0..n], l) != null) return n;
    if (n == max_layers) return null;
    out[n] = l;
    return n + 1;
}

fn contains(sorted: []const StrId, id: StrId) bool {
    return std.sort.binarySearch(StrId, sorted, id, order) != null;
}

fn order(key: StrId, item: StrId) std.math.Order {
    return std.math.order(@backingInt(key), @backingInt(item));
}

fn idLess(_: void, a: StrId, b: StrId) bool {
    return @backingInt(a) < @backingInt(b);
}

fn isAscending(ids: []const StrId) bool {
    for (ids[0..ids.len -| 1], ids[@min(1, ids.len)..]) |a, b| if (@backingInt(a) >= @backingInt(b)) return false;
    return true;
}
