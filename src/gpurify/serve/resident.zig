//! A deck held resident and the layout it checks (catalog FLOW-005, gap
//! report S14 and F12): the library seam `gpurify serve` sits on. In: a
//! deck, then a layout file, edits to it, and checks. Out: per check the
//! run a cold `gpurify drc` or `erc` makes of a file holding the same
//! bytes, in the caller's arena; per net query the net under a point.
//!
//! The deck is read once and validated once (`open`: compiled on a 1 nm
//! grid, as `gpurify deck` compiles it). A layout is read once (`load`)
//! and its deck compiled once on its grid after its names
//! (`load.prepare`). An edit rewrites the held bytes (edit.zig) and adds
//! or removes shapes alone, so the names stay those the deck was compiled
//! after. Every check reads the held bytes again with that deck
//! (`load.loadPrepared`), traces the nets whole, and runs the checks;
//! DRC answers each rule the region cache takes (incremental/cache.zig)
//! from the state the previous DRC check of the same marker choice left,
//! so an edit re-checks only the regions it reached, and the report is
//! the cold run's (the cache's own guarantee, held by its differential).
//! A new layout drops both states: its deck is compiled on its own grid.
//!
//! Memory: the resident owns the deck's arena, the layout's bytes and
//! arena, and one arena per held state, all on the `gpa` given to each
//! call (the same one every time); a check's run lives in the caller's
//! arena. Nothing is kept from a check but its state.
//!
//! Contents:
//! - `pub const Resident = struct`, `Resident.open`, `Resident.deinit`, `Resident.load`,
//!   `Resident.loaded`, `Resident.layoutPath`, `Resident.bytes`, `Resident.edit`, `Resident.check`, `Resident.streamOf`, `Resident.netAt`
//! - `pub const Checked = struct { run, reused, rechecked }`
//! - `pub const Layer = union(enum) { name, stream }`, `pub const Net = struct`
//! - `pub const LoadError`, `pub const NetError`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const PolyId = geom.PolyId;
const ingest = @import("ingest");
const load_ = @import("../load.zig");
const run_ = @import("../run.zig");
const extracted_ = @import("../extracted.zig");
const incremental = @import("../incremental/root.zig");
const edit_ = @import("edit.zig");

/// A load's refusals, and `Def`: a DEF, which needs its LEF files, is not
/// read resident.
pub const LoadError = load_.Error || error{Def};

/// A net query's refusals: the run's, and `UnknownLayer` for a layer the
/// deck does not name or map.
pub const NetError = run_.RunError || error{UnknownLayer};

/// One check's run, in the caller's arena, and what its DRC took from the
/// held state: regions reused and regions checked again.
pub const Checked = struct { run: run_.Run, reused: u64, rechecked: u64 };

/// A deck layer by its name, or a drawn one by its GDS layer and datatype.
pub const Layer = union(enum) { name: []const u8, stream: [2]u16 };

/// The net under a point: its rank (null for a shape on no net, then the
/// shape alone), the names its labels give it, its shapes and their box.
pub const Net = struct { net: ?u32, names: []const []const u8, shapes: u32, box: geom.Bbox };

/// The held deck, layout and states (module doc).
pub const Resident = struct {
    deck_arena: std.heap.ArenaAllocator,
    source: load_.DeckSource,
    /// Null until `load`.
    layout: ?Layout = null,
    /// What the last DRC check left for the next: without markers, with.
    held: [2]?Held = .{ null, null },

    const Layout = struct { arena: std.heap.ArenaAllocator, path: []const u8, bytes: std.ArrayList(u8), prepared: load_.Prepared };
    const Held = struct { arena: std.heap.ArenaAllocator, state: incremental.State };

    /// Reads the deck `deck` (a file under `dir`, or one of `decks` by
    /// name) and validates it as `gpurify deck` does; its refusal in `diag`.
    pub fn open(gpa: Allocator, io: std.Io, dir: std.Io.Dir, deck: []const u8, decks: []const load_.NamedDeck, diag: *load_.Diagnostic) load_.Error!Resident {
        assert(deck.len > 0);
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const name = try arena.allocator().dupe(u8, deck);
        const source = try load_.readDeck(arena.allocator(), io, dir, name, decks, diag);
        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        var strings: geom.StrTable = .empty;
        _ = try load_.compileDeck(scratch.allocator(), source, load_.netlist_grid, &strings, diag);
        assert(source.builtin != null or source.files.len > 0);
        return .{ .deck_arena = arena, .source = source };
    }

    pub fn deinit(r: *Resident, gpa: Allocator) void {
        r.drop(gpa);
        r.deck_arena.deinit();
        r.* = undefined;
    }

    /// Reads the layout file `path` (GDSII or OASIS, plain or gzip) and
    /// compiles the deck on its grid; the layout held before, and both
    /// states, are dropped only once it has. Returns the grid.
    pub fn load(r: *Resident, gpa: Allocator, io: std.Io, dir: std.Io.Dir, path: []const u8, diag: *load_.Diagnostic) LoadError!geom.Grid {
        assert(path.len > 0);
        if (load_.isDef(path)) return error.Def;
        diag.* = .{ .stage = .layout, .path = path };
        var data: std.ArrayList(u8) = .fromOwnedSlice(try ingest.gds.readGdsBytes(gpa, io, dir, path));
        errdefer data.deinit(gpa);
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const owned = try arena.allocator().dupe(u8, path);
        const prepared = try load_.prepare(arena.allocator(), owned, data.items, r.source, diag);
        r.drop(gpa);
        r.layout = .{ .arena = arena, .path = owned, .bytes = data, .prepared = prepared };
        assert(r.held[0] == null and r.held[1] == null);
        return prepared.grid;
    }

    /// Whether a layout is held.
    pub fn loaded(r: *const Resident) bool {
        return r.layout != null;
    }

    /// The held layout's path, as `load` was given it. Asserts one is held.
    pub fn layoutPath(r: *const Resident) []const u8 {
        return r.layout.?.path;
    }

    /// The held layout's bytes, edits applied. Asserts one is held.
    pub fn bytes(r: *const Resident) []const u8 {
        return r.layout.?.bytes.items;
    }

    /// Adds `add` to and removes `remove` from the cell named `cell`, all
    /// or nothing (edit.zig). Asserts a layout is held.
    pub fn edit(r: *Resident, gpa: Allocator, cell: []const u8, add: []const edit_.Shape, remove: []const edit_.Shape, diag: *edit_.Diagnostic) edit_.Error!void {
        const layout = &r.layout.?;
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        try edit_.apply(gpa, layout.bytes.items, cell, add, remove, &out, diag);
        assert(out.items.len > 0);
        layout.bytes.deinit(gpa);
        layout.bytes = out;
    }

    /// The checks `options` selects on the held layout, as a cold run of
    /// the same deck on a file of `bytes()` makes them (module doc), in
    /// `arena`. `options` carries no incremental session or checkpoint:
    /// the resident brings its own state. A DRC check's state replaces
    /// the held one only once the check has finished. Asserts a layout.
    pub fn check(r: *Resident, gpa: Allocator, arena: Allocator, io: std.Io, dir: std.Io.Dir, options: run_.RunOptions, diag: *run_.Diagnostic) run_.RunError!Checked {
        assert(options.incremental == null and options.checkpoint == null);
        const layout = &r.layout.?;
        var inputs: load_.Inputs = .{ .layout = layout.path, .deck = r.source.path };
        inputs.request = run_.requestOf(options);
        var out: Checked = .{ .run = undefined, .reused = 0, .rechecked = 0 };
        const run = &out.run;
        run.loaded = try load_.loadPrepared(gpa, arena, io, dir, inputs, layout.bytes.items, &layout.prepared, &diag.load);
        run.extracted = if (run.loaded.hierarchy != null) .{} else try extracted_.extract(gpa, arena, &run.loaded, &diag.extract);
        try extracted_.deriveByNet(arena, &run.loaded, &run.extracted);
        // DRC answers from the state the last check of this marker choice left.
        const slot = @intFromBool(options.markers);
        var next: std.heap.ArenaAllocator = .init(gpa);
        errdefer next.deinit();
        var session: incremental.Session = .init(next.allocator(), if (r.held[slot]) |*h| &h.state else null, .{});
        var with = options;
        if (options.checks.drc) with.incremental = &session;
        run.outputs = .{};
        run.summary = try run_.runChecks(gpa, arena, &run.loaded, &run.extracted, with, &run.outputs);
        for (session.trace.items) |t| if (t.whole == null) {
            out.reused += t.kept;
            out.rechecked += t.ran;
        };
        if (!options.checks.drc) {
            next.deinit();
            return out;
        }
        if (r.held[slot]) |*h| h.arena.deinit();
        r.held[slot] = .{ .arena = next, .state = session.next };
        return out;
    }

    /// The GDS layer and datatype a shape on `layer` is written with: a
    /// drawn layer's, by name or by a pair the deck maps; null for a name
    /// the deck does not have, a derived layer, or a pair it does not map.
    /// Asserts a layout is held.
    pub fn streamOf(r: *const Resident, layer: Layer) ?[2]u16 {
        const layout = &r.layout.?;
        const layers = &layout.prepared.deck.deck.layers;
        switch (layer) {
            .name => |n| {
                const id = layers.id(&layout.prepared.strings, n) orelse return null;
                return if (layers.isDerived(id)) null else layers.streamOf(id);
            },
            .stream => |s| return if (layers.ofStream(s[0], s[1]) != null) s else null,
        }
    }

    /// The net under `at` on `layer` in the held layout as it is now,
    /// traced as a check traces it; null when no shape of the layer holds
    /// the point (a boundary counts). Asserts a layout is held.
    pub fn netAt(r: *Resident, gpa: Allocator, arena: Allocator, io: std.Io, dir: std.Io.Dir, layer: Layer, at: geom.Point, diag: *run_.Diagnostic) NetError!?Net {
        const layout = &r.layout.?;
        const layers = &layout.prepared.deck.deck.layers;
        const id = switch (layer) {
            .name => |n| layers.id(&layout.prepared.strings, n),
            .stream => |s| layers.ofStream(s[0], s[1]),
        } orelse return error.UnknownLayer;
        const inputs: load_.Inputs = .{ .layout = layout.path, .deck = r.source.path };
        var loaded_ = try load_.loadPrepared(gpa, arena, io, dir, inputs, layout.bytes.items, &layout.prepared, &diag.load);
        var traced = try extracted_.extract(gpa, arena, &loaded_, &diag.extract);
        try extracted_.deriveByNet(arena, &loaded_, &traced);
        const store = &loaded_.store;
        assert(traced.nets.poly_net.items.len == store.polyCount());
        const rows = store.polysOnLayer(id);
        for (rows.start..rows.end) |row| {
            const poly: PolyId = @fromBackingInt(@intCast(row));
            const box = store.polyBbox(poly);
            if (!box.overlaps(.point(at.x, at.y))) continue;
            const ring = store.polyVerts(poly);
            if (!geom.ops.pointInRing(ring.xs, ring.ys, at)) continue;
            const net = traced.nets.netOf(poly);
            if (net == .none) return .{ .net = null, .names = &.{}, .shapes = 1, .box = box };
            const polys = traced.nets.polysOf(net);
            var all = geom.Bbox.empty;
            for (polys) |p| all = all.merge(store.polyBbox(p));
            const ids = traced.ports.namesOf(net);
            const names = try arena.alloc([]const u8, ids.len);
            for (names, ids) |*n, s| n.* = loaded_.strings.resolve(s);
            return .{ .net = @backingInt(net), .names = names, .shapes = @intCast(polys.len), .box = all };
        }
        return null;
    }

    /// Frees the layout and both states.
    fn drop(r: *Resident, gpa: Allocator) void {
        for (&r.held) |*h| if (h.*) |*held| {
            held.arena.deinit();
            h.* = null;
        };
        if (r.layout) |*l| {
            l.bytes.deinit(gpa);
            l.arena.deinit();
            r.layout = null;
        }
    }
};
