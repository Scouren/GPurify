//! Which rules of each shipped deck force the flat store, by name: the
//! census the hierarchical DRC's work list is read from. Per deck, a golden
//! under tests/gpurify/hier_census/ holds the counts, the deck-level
//! reason (if any), then every rule that cannot run per cell whatever the
//! layout (`need.deckRuleNeed`), sorted: its kind, whether the kind runs
//! per cell, whether it reads a derived layer (`ids` when it runs per cell
//! on derived layers computed there, still needing the flat store for
//! their shapes' numbers), its name, and for a local kind on derived
//! layers what holds it back: the operations of the derived layers not
//! computed per cell that it reads, or for `ids` that are stored at or
//! before the highest polygon layer it reads (`chain` when every one is
//! computed per cell but the lists a rule holds overflow). A kind moved to
//! the per-cell route takes its rules off the list: the golden's diff
//! names them. Slanted layers, a property of the layout, are not counted.
//! Rewritten with `-Dupdate-goldens=true`, then the test fails so the diff
//! is reviewed.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const paths = @import("paths");
const geom = @import("geom");
const check = @import("check");
const ingest = @import("ingest");
const LayerTable = ingest.deck.LayerTable;
const LayerId = geom.LayerId;
const gpurify = @import("gpurify");
const need = gpurify.hier_drc.need;
const gpa = testing.allocator;
const io = testing.io;

/// A set of derived operations, by tag.
const Ops = std.EnumSet(std.meta.Tag(ingest.deck.DerivedOp));

/// The layers under one or more layers, each once: drawn and derived.
const Chain = struct {
    drawn: std.ArrayList(LayerId) = .empty,
    derived: std.ArrayList(LayerId) = .empty,

    /// `l` and, below a derived one, every layer it is made from.
    fn add(c: *Chain, a: Allocator, table: *const LayerTable, l: LayerId, drawn: u32) Allocator.Error!void {
        const list = if (@backingInt(l) < drawn) &c.drawn else &c.derived;
        if (std.mem.findScalar(LayerId, list.items, l) != null) return;
        try list.append(a, l);
        for (table.operands(l)) |o| {
            assert(@backingInt(o) < @backingInt(l));
            try c.add(a, table, o, drawn);
        }
    }
};

// ---- private ----

/// A deck's census (module doc): a header with the counts, then one line
/// per rule that runs flat: its kind, whether the kind is local, whether
/// it reads a derived layer, its name.
fn census(a: Allocator, text: []const u8) ![]const u8 {
    var strings: geom.StrTable = .empty;
    var diag: check.deck.compile.Diag = .{};
    const deck = try check.deck.compile.compile(a, a, text, try .init(1000), &strings, &diag);
    const rs = &deck.drc;
    const drawn = need.drawnLayers(rs, std.math.maxInt(u32));
    var lines: std.ArrayList([]const u8) = .empty;
    // Flat kind on drawn layers, flat kind on a derived layer, local kind
    // on a derived layer, then per cell by the flat store's derived ids.
    var counts: [4]u32 = @splat(0);
    for (0..rs.len()) |at| {
        const why = need.deckRuleNeed(rs, &deck.deck.layers, @intCast(at), drawn) orelse continue;
        const rule = rs.get(@intCast(at));
        const local = gpurify.hier_drc.kinds.haloOf(rule) != null;
        const derived = readsDerived(rs, @intCast(at), drawn);
        assert((why == .derived_layer or why == .derived_ids) == (local and derived));
        counts[if (why == .derived_ids) 3 else if (!local and !derived) 0 else if (!local) 1 else 2] += 1;
        const reads = if (why == .derived_ids) "ids" else if (derived) "derived" else "drawn";
        const held = if (local and derived) try heldBy(a, &strings, &deck.deck.layers, rs, @intCast(at), drawn, why == .derived_ids) else "";
        try lines.append(a, try std.fmt.allocPrint(a, "{s} {s} {s} {s}{s}", .{ std.meta.activeTag(rule).name(), if (local) "local" else "flat", reads, strings.resolve(rs.id.items[at]), held }));
    }
    std.mem.sort([]const u8, lines.items, {}, lessName);
    const deck_level = need.deckNeed(.{ .others = false, .mode = .hierarchical }, &deck, false);
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    const flat = counts[0] + counts[1] + counts[2];
    try w.print("rules {d}, per cell {d} (by the flat store's derived ids {d}); flat: {d} (flat kind on drawn layers {d}, flat kind on a derived layer {d}, local kind on a derived layer {d})\n", .{ rs.len(), rs.len() - flat, counts[3], flat, counts[0], counts[1], counts[2] });
    try w.print("deck level: {s}\n", .{if (deck_level) |n| @tagName(n.why) else "none"});
    for (lines.items) |line| try w.print("{s}\n", .{line});
    return out.written();
}

/// What keeps rule `at` (a local kind on derived layers) off the per-cell
/// route, as ` (op, ..., chain)`: the operations not computed per cell
/// under the derived layers it reads or, when `ids`, under every derived
/// polygon layer stored at or before the highest it reads; then every
/// layer computed per cell whose chain overflows what a rule holds, with
/// its drawn and derived layer counts (for a rule's own layers, `rule`).
fn heldBy(a: Allocator, strings: *const geom.StrTable, table: *const LayerTable, rs: *const check.drc.RuleSet, at: u32, drawn: u32, ids: bool) ![]const u8 {
    var ops: Ops = .empty;
    var top: u32 = drawn;
    var own: Chain = .{};
    const read = check.drc.rule_layers.layersOf(rs.get(at));
    for (read.main ++ read.more) |maybe| if (maybe) |l| {
        try own.add(a, table, l, drawn);
        if (@backingInt(l) < drawn) continue;
        ops.setUnion(notLocal(table, l, drawn));
        if (!table.isEdges(l)) top = @max(top, @as(u32, @backingInt(l)) + 1);
    };
    // Each layer computed per cell whose chain overflows, and its sizes.
    var overflow: std.ArrayList(struct { name: []const u8, drawn: usize, derived: usize }) = .empty;
    if (!ids and ops.count() == 0) try overflow.append(a, .{ .name = "rule", .drawn = own.drawn.items.len, .derived = own.derived.items.len });
    if (ids) {
        assert(ops.count() == 0 and top > drawn);
        var chain: need.RuleLayers = .{};
        for (drawn..top) |i| {
            const l: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
            if (table.isEdges(l) or need.chainOf(table, l, drawn, &chain)) continue;
            const below = notLocal(table, l, drawn);
            ops.setUnion(below);
            if (below.count() != 0) continue;
            var c: Chain = .{};
            try c.add(a, table, l, drawn);
            try overflow.append(a, .{ .name = strings.resolve(table.name(l)), .drawn = c.drawn.items.len, .derived = c.derived.items.len });
        }
    }
    var out: std.Io.Writer.Allocating = .init(a);
    var it = ops.iterator();
    while (it.next()) |op| try out.writer.print(", {s}", .{@tagName(op)});
    for (overflow.items) |o| try out.writer.print(", chain {s}: {d} drawn, {d} derived", .{ o.name, o.drawn, o.derived });
    const text = out.written();
    assert(text.len > 2);
    return try std.fmt.allocPrint(a, " ({s})", .{text[2..]});
}

/// The operations under derived layer `l` that `need.localDerived` turns
/// down: of each layer not computed per cell whose derived operands all
/// are, its own operation.
fn notLocal(table: *const LayerTable, l: LayerId, drawn: u32) Ops {
    assert(@backingInt(l) >= drawn);
    var ops: Ops = .empty;
    if (need.localDerived(table, l, drawn)) return ops;
    for (table.operands(l)) |o| {
        assert(@backingInt(o) < @backingInt(l));
        if (@backingInt(o) >= drawn) ops.setUnion(notLocal(table, o, drawn));
    }
    if (ops.count() == 0) ops.insert(std.meta.activeTag(table.op(l).?));
    return ops;
}

/// Whether rule `at` reads a layer past the first `drawn`.
fn readsDerived(rs: *const check.drc.RuleSet, at: u32, drawn: u32) bool {
    const read = check.drc.rule_layers.layersOf(rs.get(at));
    for (read.main ++ read.more) |maybe| if (maybe) |l| {
        if (@backingInt(l) >= drawn) return true;
    };
    return false;
}

fn lessName(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

// ---- tests ----

test "each shipped deck's rules that force the flat store are its census golden" {
    // Oracle: golden with recorded provenance (`need.deckRuleNeed` over
    // each pdks/*.deck as the binary carries it, written by this test
    // under -Dupdate-goldens and reviewed in the commit that changes it).
    // Names are compared, never counts alone.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var failed = false;
    for (gpurify.pdks.all) |shipped| {
        const got = try census(a, shipped.text);
        const golden = try std.fmt.allocPrint(a, "tests/gpurify/hier_census/{s}.txt", .{shipped.name});
        const want = root.readFileAlloc(io, golden, a, .unlimited) catch |err| switch (err) {
            error.FileNotFound => "",
            else => return err,
        };
        if (std.mem.eql(u8, want, got)) continue;
        failed = true;
        if (paths.update_goldens or want.len == 0) {
            try root.createDirPath(io, "tests/gpurify/hier_census");
            try root.writeFile(io, .{ .sub_path = golden, .data = got });
            std.debug.print("{s}: golden written; review the diff\n", .{golden});
        } else {
            const at = std.mem.indexOfDiff(u8, want, got).?;
            std.debug.print("{s}: differs at byte {d}\n    golden: {s}\n    now:    {s}\n", .{ golden, at, want[at -| 60..@min(want.len, at + 60)], got[at -| 60..@min(got.len, at + 60)] });
        }
    }
    try testing.expect(!failed);
}

test "a rule's census line names every lower layer whose chain overflows" {
    // Oracle: spec, worked by hand. With n one past the drawn layers an
    // evaluation holds, of n + 1 drawn layers `o1` ors the first n and
    // `o2` the last n: each chain overflows, under one derived layer. `x`,
    // stored after both, is computed per cell, but its figures' numbers
    // count both, so its rule needs the flat store's ids for both.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const n = gpurify.hier_drc.cells.max_layers + 1;
    var deck: std.Io.Writer.Allocating = .init(a);
    const w = &deck.writer;
    try w.writeAll("grid 1nm\n");
    for (1..n + 2) |d| try w.print("layer d{d} = gds({d}, 0)\n", .{ d, d });
    for ([_][2]usize{ .{ 1, n }, .{ 2, n + 1 } }, 1..) |span, o| {
        try w.print("layer o{d} = d{d}", .{ o, span[0] });
        for (span[0] + 1..span[1] + 1) |d| try w.print(" or d{d}", .{d});
        try w.writeAll("\n");
    }
    try w.writeAll("layer x = d1 and d2\nrule x.width width(x) >= 20nm\n");
    const got = try census(a, deck.written());
    const line = try std.fmt.allocPrint(a, "min_width local ids x.width (chain o1: {d} drawn, 1 derived, chain o2: {d} drawn, 1 derived)\n", .{ n, n });
    if (std.mem.indexOf(u8, got, line) == null) {
        std.debug.print("census:\n{s}\n", .{got});
        return error.TestExpectedEqual;
    }
}
