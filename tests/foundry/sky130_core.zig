//! Random shapes over the edge of sky130's SRAM core (areaid.ce) against the
//! foundry's KLayout deck: the spacing rules that read one number in the
//! core, another outside, and the outer one on a gap with a side in each.
//! sky130_rules.txt draws the cases somebody thought of; this draws the
//! rest. Run by decks.zig's build alone (`-Dcomparison-tests=true`), where
//! KLayout and the pinned checkouts are.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const testgen = @import("testgen");
const klayout = @import("klayout.zig");
const ours = @import("ours.zig");
const pins = @import("pins.zig");
const Problems = @import("ledger.zig").Problems;
const io = testing.io;

/// One layer, its shapes on multiples of `step` nm: chosen so that gaps fall
/// on both sides of the core's number and of the periphery's.
const Checked = struct {
    name: []const u8,
    pair: [2]u16,
    step: i32,
    /// The foundry's spacing checks of the layer.
    foundry: []const []const u8,
    /// Our rules where the foundry finds one of them too.
    paired: []const []const u8,
    /// Our rules that may hold a gap the foundry passes: the core's number
    /// between two parts in the core of which one shape goes on past its
    /// edge (the foundry checks shapes wholly in the core), and for li the
    /// periphery's number over the edge (tests/xcheck/sky130.tsv li.3.cross).
    /// The width rule flags two corners that touch, a gap to the foundry.
    alone: []const []const u8,
    /// Structures whose one gap under the number runs corner to corner
    /// between shapes across the edge, which our rules do not hold (the
    /// deck says so where it derives `_over`). One that is held fails here
    /// until it leaves the list.
    missed: []const u32 = &.{},
};

const checked = [_]Checked{
    .{
        .name = "nsdm",
        .pair = .{ 93, 44 },
        .step = 95,
        .foundry = &.{ "MR_nsdm.SP.1", "MR_nsdm.SP.2", "MR_nsdm.SP.3" },
        .paired = &.{ "nsd.2", "nsd.2.notch", "nsd.2.cross.in", "nsd.2.cross.side" },
        .alone = &.{ "nsd.2.cross", "nsd.2.core", "nsd.2.core.notch", "nsd.1" },
    },
    .{
        .name = "psdm",
        .pair = .{ 94, 20 },
        .step = 95,
        .foundry = &.{ "MR_psdm.SP.1", "MR_psdm.SP.2", "MR_psdm.SP.3" },
        .paired = &.{ "psd.2", "psd.2.notch", "psd.2.cross.in", "psd.2.cross.side" },
        .alone = &.{ "psd.2.cross", "psd.2.core", "psd.2.core.notch", "psd.1" },
    },
    .{
        .name = "li",
        .pair = .{ 67, 20 },
        .step = 35,
        .foundry = &.{ "li.3", "li.7" },
        .paired = &.{ "li.3", "li.3.notch", "li.3.core", "li.3.core.notch" },
        .alone = &.{ "li.3.cross", "li.3.cross.side", "li.1" },
    },
};

const core_layer: [2]u16 = .{ 81, 2 };
const per_layer: u32 = 400;
/// Structures stand on a grid of `pitch` nm, `columns` to a row, each core a
/// box of `core` nm at its origin; the shapes stay within `reach` of it.
const pitch: i32 = 20_000;
const columns: u32 = 40;
const core: i32 = 5_000;
const reach: i32 = 5_000;

const Rects = std.ArrayList(std.meta.Elem(@FieldType(testgen.gds.Structure, "rects")));

// ---- private ----

/// Draws structure `i` of the layout: the core and two to five boxes near
/// its right edge → the box all of them lie in.
fn structure(a: Allocator, rng: *testgen.Rng, c: *const Checked, i: u32, rects: *Rects) !klayout.Rect {
    const x: i32 = @intCast(i % columns * @as(u32, @intCast(pitch)));
    const y: i32 = @intCast(i / columns * @as(u32, @intCast(pitch)));
    try rects.append(a, .{ core_layer[0], core_layer[1], .{ x, y, x + core, y + core } });
    const steps: i64 = @divFloor(2 * core, 5 * c.step);
    for (0..@intCast(rng.range(2, 5))) |_| {
        const long: i32 = @intCast(rng.range(5, steps + 5));
        const short: i32 = @intCast(rng.range(5, @divFloor(steps, 2) + 5));
        const up = rng.below(2) == 0;
        const w = c.step * if (up) short else long;
        const h = c.step * if (up) long else short;
        const left = x + core + c.step * @as(i32, @intCast(rng.range(-steps, @divFloor(steps, 2))));
        const low = y + c.step * @as(i32, @intCast(rng.range(5, 2 * steps)));
        const box: [4]i32 = .{ left, low, left + w, low + h };
        assert(box[0] >= x - reach and box[1] >= y and box[2] <= x + core + reach and box[3] <= y + core + reach);
        try rects.append(a, .{ c.pair[0], c.pair[1], box });
    }
    return .{ x - reach, y - 1000, x + core + reach, y + core + reach };
}

/// Whether a rule of `ids` flagged a point in `at`; a rule that did not run
/// is an error.
fn flagged(found: *const ours.Ours, ids: []const []const u8, at: klayout.Rect) !bool {
    var any = false;
    for (ids) |id| {
        const rule = found.get(id) orelse return error.TestRuleDidNotRun;
        for (rule.at.items) |p| any = any or klayout.holds(at, p);
    }
    return any;
}

// ---- tests ----

test "foundry differential: sky130's gaps over the core's edge, 400 random structures a layer" {
    // Oracle: a differential against the foundry's sky130A_mr.drc run by
    // KLayout on the same shapes: every structure it flags a gap in, ours
    // flags, and ours alone only under a rule stated to be the stricter one.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rng: testgen.Rng = .init(0x5C1E);
    var rects: Rects = .empty;
    var boxes: std.ArrayList(klayout.Rect) = .empty;
    for (&checked) |*c| for (0..per_layer) |_| try boxes.append(a, try structure(a, &rng, c, @intCast(boxes.items.len), &rects));
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = rects.items }}, &bytes);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "core.gds", .data = bytes.items });
    const dir = try tmp.dir.realPathFileAlloc(io, ".", a);
    const gds = try std.fmt.allocPrint(a, "{s}/core.gds", .{dir});

    const script = try pins.need(a, try pins.checkout(a, "sky130_klayout_pdk"), "tech/sky130/drc/sky130A_mr.drc");
    const theirs = try klayout.foundry(a, &.{ .name = "sky130_core", .gds = gds, .style = .whole, .runs = &.{.{
        .script = script,
        .switches = &.{ .{ "feol", "true" }, .{ "beol", "true" }, .{ "offgrid", "true" }, .{ "thr", "1" } },
    }} }, dir);
    const deck = try std.Io.Dir.cwd().readFileAlloc(io, paths.root ++ "/pdks/sky130.deck", a, .unlimited);
    const mine = try ours.ours(testing.allocator, a, deck, gds, &.{}, dir);

    var problems: Problems = .empty;
    for (&checked, 0..) |*c, k| {
        var both: u32 = 0;
        for (0..per_layer) |i| {
            const at = boxes.items[k * per_layer + i];
            var foundry = false;
            for (c.foundry) |check| {
                const markers = theirs.markers.get(check) orelse return error.TestCheckDidNotRun;
                for (markers.items) |m| foundry = foundry or klayout.touches(m, at);
            }
            const paired = try flagged(&mine, c.paired, at);
            const alone = try flagged(&mine, c.alone, at);
            both += @intFromBool(foundry and (paired or alone));
            const known = std.mem.findScalar(u32, c.missed, @intCast(i)) != null;
            if ((foundry and !paired and !alone) != known) try problems.append(a, try std.fmt.allocPrint(a, "{s} structure {d}: the foundry flags a gap, ours {s}", .{ c.name, i, if (known) "is said to miss it and does not" else "does not" }));
            if (paired and !foundry) try problems.append(a, try std.fmt.allocPrint(a, "{s} structure {d}: ours flags a gap, the foundry does not", .{ c.name, i }));
        }
        try testing.expect(both >= per_layer / 10);
    }
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
