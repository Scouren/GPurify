//! What the incremental suites share: a layout as a list of polygons with
//! seeded edits, written as GDSII, and one run as the command line makes
//! it, with or without a session, giving the report's bytes (the JSON
//! report and every finding's marker) and the state it leaves.
//!
//! Contents:
//! - `pub const Poly = struct`, `pub const Layout = struct`, `Layout.fromRandom`, `Layout.fromStore`, `Layout.edit`, `Layout.gds`
//! - `pub const How = struct`, `pub const Ran = struct`, `pub fn runOnce(a: Allocator, dir: std.Io.Dir, inputs: gpurify.Inputs, decks: []const gpurify.NamedDeck, how: How) !Ran`
//! - `pub fn cpu(threads: u16) geom.Device`

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const incremental = gpurify.incremental;
const testgen = @import("testgen");
const gpa = testing.allocator;
const io = testing.io;

/// One drawn polygon: its stream pair and its vertices, in database units
/// on the 1 nm grid testgen writes.
pub const Poly = struct { layer: u16, datatype: u16, pts: []const [2]i32 };

/// A layout to edit, in `a`'s arena.
pub const Layout = struct {
    polys: std.ArrayList(Poly) = .empty,
    /// The stream pairs of the deck's drawn layers, for added shapes.
    pairs: []const [2]u16,
    /// The square the shapes lie in, in nm.
    field: i32,

    /// `per_layer` rectangles on each drawn layer of `deck_text`, 20 nm to
    /// 2 um a side in a `field` square, from `seed`.
    pub fn fromRandom(a: Allocator, deck_text: []const u8, seed: u64, per_layer: u32, field: i32) !Layout {
        var strings: geom.StrTable = .empty;
        var diag: ingest.deck.Diag = .{};
        const d = try ingest.deck.parseDeck(a, a, deck_text, try .init(1000), &strings, &diag);
        var pairs: std.ArrayList([2]u16) = .empty;
        for (0..d.layers.len()) |l| {
            const layer: geom.LayerId = @fromBackingInt(@as(u16, @intCast(l)));
            if (d.layers.isDerived(layer)) continue;
            const s = d.layers.streamOf(layer);
            try pairs.append(a, .{ s[0], s[1] });
        }
        var out: Layout = .{ .pairs = pairs.items, .field = field };
        var rng: testgen.Rng = .init(seed);
        for (0..per_layer) |_| for (pairs.items) |p| try out.polys.append(a, try rect(a, p, &rng, field));
        return out;
    }

    /// The drawn rows of `loaded` as polygons, on its deck's stream pairs,
    /// their coordinates kept as database units (testgen writes a 1 nm
    /// grid, so a layout on another grid is scaled: the same file is what
    /// both runs of a comparison read).
    pub fn fromStore(a: Allocator, loaded: *const gpurify.Loaded) !Layout {
        const layers = &loaded.deck.deck.layers;
        const store = &loaded.store;
        var pairs: std.ArrayList([2]u16) = .empty;
        var out: Layout = .{ .pairs = &.{}, .field = 0 };
        for (0..@min(layers.len(), store.layerCount())) |l| {
            const layer: geom.LayerId = @fromBackingInt(@as(u16, @intCast(l)));
            if (layers.isDerived(layer)) continue;
            const s = layers.streamOf(layer);
            try pairs.append(a, .{ s[0], s[1] });
            const rows = store.polysOnLayer(layer);
            for (rows.start..rows.end) |r| {
                const ring = store.polyVerts(@fromBackingInt(@as(u32, @intCast(r))));
                const pts = try a.alloc([2]i32, ring.xs.len);
                for (pts, ring.xs, ring.ys) |*p, x, y| {
                    p.* = .{ @intCast(x), @intCast(y) };
                    out.field = @max(out.field, @as(i32, @intCast(@max(x, y))));
                }
                try out.polys.append(a, .{ .layer = s[0], .datatype = s[1], .pts = pts });
            }
        }
        out.pairs = pairs.items;
        out.field = @max(out.field, 1000);
        return out;
    }

    /// One round of edits from `rng`: up to three polygons removed, up to
    /// three rectangles added, one polygon moved by up to 300 nm each way;
    /// at least one of them.
    pub fn edit(l: *Layout, a: Allocator, rng: *testgen.Rng) !void {
        const before = l.polys.items.len;
        var changed = false;
        for (0..@intCast(rng.range(0, 3))) |_| if (l.polys.items.len > 1) {
            _ = l.polys.orderedRemove(@intCast(rng.below(l.polys.items.len)));
            changed = true;
        };
        for (0..@intCast(rng.range(0, 3))) |_| {
            const p = l.pairs[@intCast(rng.below(l.pairs.len))];
            try l.polys.insert(a, @intCast(rng.below(l.polys.items.len + 1)), try rect(a, p, rng, l.field));
            changed = true;
        }
        if (!changed or rng.below(2) == 0) {
            const at: usize = @intCast(rng.below(l.polys.items.len));
            const dx: i32 = @intCast(rng.range(-30, 30) * 10);
            const dy: i32 = @intCast(rng.range(-30, 30) * 10 + 10);
            const old = l.polys.items[at];
            const pts = try a.alloc([2]i32, old.pts.len);
            for (pts, old.pts) |*p, q| p.* = .{ q[0] + dx, q[1] + dy };
            l.polys.items[at].pts = pts;
        }
        std.debug.assert(l.polys.items.len <= before + 3);
    }

    /// The layout as one GDSII cell, `TOP`.
    pub fn gds(l: *const Layout, a: Allocator) ![]const u8 {
        const polys = try a.alloc(struct { u16, u16, []const [2]i32 }, l.polys.items.len);
        for (polys, l.polys.items) |*p, q| p.* = .{ q.layer, q.datatype, q.pts };
        var bytes: std.ArrayList(u8) = .empty;
        try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .polys = polys }}, &bytes);
        return bytes.items;
    }
};

/// How one run is made.
pub const How = struct {
    checks: gpurify.Checks = .{ .drc = true },
    threads: u16 = 1,
    markers: bool = false,
    /// Run with a session: over this state's bytes, or none.
    session: bool = false,
    previous: ?[]const u8 = null,
    options: incremental.Options = .{},
};

/// One run's report bytes, and with a session its state's bytes and trace.
pub const Ran = struct { report: []const u8, state: []const u8 = "", trace: []const incremental.cache.Trace = &.{}, names: []const []const u8 = &.{}, loaded_rules: u32 };

/// One run of `inputs` (module doc), every result in `a`.
pub fn runOnce(a: Allocator, dir: std.Io.Dir, inputs: gpurify.Inputs, decks: []const gpurify.NamedDeck, how: How) !Ran {
    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    const ra = run_arena.allocator();
    var previous: ?incremental.State = null;
    if (how.previous) |bytes| switch (try incremental.state.decode(ra, bytes, "test")) {
        .ok => |s| previous = s,
        else => |d| {
            std.debug.print("previous state: {any}\n", .{d});
            return error.TestUnexpectedResult;
        },
    };
    var session: incremental.Session = .init(ra, if (previous) |*p| p else null, how.options);
    var diag: gpurify.RunDiagnostic = .{};
    const options: gpurify.RunOptions = .{ .checks = how.checks, .device = cpu(how.threads), .markers = how.markers, .incremental = if (how.session) &session else null };
    const r = try gpurify.run(gpa, ra, io, dir, inputs, options, decks, &diag);
    const header: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = inputs.deck, .layout_path = inputs.layout };
    var out: std.Io.Writer.Allocating = .init(a);
    const o = &r.outputs;
    try gpurify.@"export".json.writeReport(&out.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, r.summary);
    for (0..o.violations.len()) |row| if (o.violations.markerOf(@intCast(row))) |m| {
        try out.writer.print("\nmarker {d} {t}", .{ row, m.shape });
        for (m.points) |p| try out.writer.print(" {d},{d}", .{ p.x, p.y });
    };
    var ran: Ran = .{ .report = out.written(), .loaded_rules = r.loaded.deck.drc.len() };
    if (how.session) {
        ran.state = try a.dupe(u8, try incremental.state.encode(ra, &session.next, "test"));
        ran.trace = try a.dupe(incremental.cache.Trace, session.trace.items);
        const names = try a.alloc([]const u8, session.trace.items.len);
        for (names, session.trace.items) |*n, t| n.* = try a.dupe(u8, r.loaded.strings.resolve(t.rule));
        ran.names = names;
    }
    return ran;
}

/// The CPU backend on `threads` threads, every kernel call there.
pub fn cpu(threads: u16) geom.Device {
    return .{ .backend = .cpu, .min_work = .never, .threads = threads };
}

// ---- private ----

/// A rectangle on stream pair `p`, 20 nm to 2 um a side, its corner in
/// the `field` square.
fn rect(a: Allocator, p: [2]u16, rng: *testgen.Rng, field: i32) !Poly {
    const x: i32 = @intCast(rng.range(0, field));
    const y: i32 = @intCast(rng.range(0, field));
    const w: i32 = @intCast(rng.range(20, 2000));
    const h: i32 = @intCast(rng.range(20, 2000));
    const pts = try a.dupe([2]i32, &.{ .{ x, y }, .{ x + w, y }, .{ x + w, y + h }, .{ x, y + h } });
    return .{ .layer = p[0], .datatype = p[1], .pts = pts };
}
