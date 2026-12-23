//! tests/foundry/sky130_rules.txt → one layout of test structures drawn as
//! gf180mcu's unit cells are (a pass box on 2/222 or a fail box on 3/222
//! round each, its label on 11/222), for the sky130 rules open_pdks'
//! test_violators.gds draws no violation of. The default suite holds
//! `pdks/sky130.deck` to it here; decks.zig runs the foundry's KLayout deck
//! on the same layout under `-Dcomparison-tests=true`.
//!
//! Contents:
//! - `pub const Structure = struct`: one structure: its label, its rules, its verdict, its box.
//! - `pub const Shapes = enum`: every shape, or those with axis edges alone.
//! - `pub fn draw(arena: Allocator, which: Shapes, out: *std.ArrayList(u8)) ![]const Structure`: the table's structures, their GDSII bytes appended to `out`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const geom = @import("geom");
const ingest = @import("ingest");
const gds = @import("testgen").gds;
const klayout = @import("klayout.zig");
const Problems = @import("ledger.zig").Problems;
const ours = @import("ours.zig");
const io = testing.io;

/// One pass or fail line of the table, as drawn.
pub const Structure = struct {
    /// The ledger's `foundry` id its text carries.
    label: []const u8,
    /// Our rules the line above it names.
    rules: []const []const u8,
    fail: bool,
    /// A `miss` line: a fail structure ours is known to call clean.
    miss: bool,
    /// Its marker box: the shapes and `margin` round them.
    at: klayout.Rect,
};

/// The table as written, or the same less every shape with a slanted edge,
/// for a rule that refuses a layer which holds one. No structure moves.
pub const Shapes = enum { as_written, axis_only };

const pass_layer: u16 = 2;
const fail_layer: u16 = 3;
const text_layer: u16 = 11;
const mark: u16 = 222;
/// Structures stand on a grid of `pitch` nm, `columns` to a row; every
/// rule's reach and every structure is far under it.
const pitch = 100_000;
const columns = 16;
const margin = 2_000;
/// Bounds on the table: lines, and coordinates of one polygon.
const max_lines = 4096;
const max_coords = 64;

const Polygon = std.meta.Elem(@FieldType(gds.Structure, "polys"));

/// Draws every structure of the table, layers named as `pdks/sky130.deck`
/// names them. A line that is no label and no structure, or a layer the
/// deck does not draw, is an error after printing it.
pub fn draw(arena: Allocator, which: Shapes, out: *std.ArrayList(u8)) ![]const Structure {
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const deck = try ingest.deck.parseDeck(arena, arena, try read(arena, "pdks/sky130.deck"), try .init(1000), &strings, &diag);
    var found: std.ArrayList(Structure) = .empty;
    var polys: std.ArrayList(Polygon) = .empty;
    var rects: std.ArrayList(std.meta.Elem(@FieldType(gds.Structure, "rects"))) = .empty;
    var refs: std.ArrayList(gds.Placement) = .empty;
    var cells: std.ArrayList(gds.Structure) = .empty;
    var texts: std.ArrayList(std.meta.Elem(@FieldType(gds.Structure, "texts"))) = .empty;
    var label: []const u8 = "";
    var rules: []const []const u8 = &.{};
    var lines = std.mem.splitScalar(u8, try read(arena, "tests/foundry/sky130_rules.txt"), '\n');
    var n: u32 = 0;
    while (lines.next()) |line| {
        n += 1;
        assert(n <= max_lines);
        errdefer std.debug.print("sky130_rules.txt:{d}: {s}\n", .{ n, line });
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] != ' ') {
            const colon = std.mem.indexOf(u8, line, ": ") orelse return error.TestTableLine;
            label = line[0..colon];
            var ids: std.ArrayList([]const u8) = .empty;
            var words = std.mem.tokenizeScalar(u8, line[colon + 1 ..], ' ');
            while (words.next()) |id| try ids.append(arena, id);
            rules = ids.items;
            continue;
        }
        const body = std.mem.trim(u8, line, " ");
        const miss = std.mem.startsWith(u8, body, "miss ");
        const fail = miss or std.mem.startsWith(u8, body, "fail ");
        if (!fail and !std.mem.startsWith(u8, body, "pass ") or rules.len == 0) return error.TestTableLine;
        const i: i32 = @intCast(found.items.len);
        const origin: [2]i32 = .{ @rem(i, columns) * pitch, @divFloor(i, columns) * pitch };
        var at: [4]i32 = .{ std.math.maxInt(i32), std.math.maxInt(i32), std.math.minInt(i32), std.math.minInt(i32) };
        var shapes = std.mem.splitScalar(u8, body["pass ".len..], ';');
        while (shapes.next()) |shape| {
            const drawing = std.mem.trimStart(u8, shape, " ");
            const cell_end = if (drawing[0] == '@') std.mem.indexOfScalar(u8, drawing, ' ') orelse return error.TestTableLine else 0;
            const pair, const vertices = try polygon(arena, drawing[cell_end..], &deck.layers, &strings, origin);
            for (vertices) |v| at = .{ @min(at[0], v[0]), @min(at[1], v[1]), @max(at[2], v[0]), @max(at[3], v[1]) };
            if (which == .axis_only and hasSlant(vertices)) continue;
            const drawn: Polygon = .{ pair[0], pair[1], vertices };
            if (cell_end == 0) {
                try polys.append(arena, drawn);
                continue;
            }
            const name = try std.fmt.allocPrint(arena, "{s}_{d}", .{ drawing[1..cell_end], cells.items.len });
            try cells.append(arena, .{ .name = name, .polys = try arena.dupe(Polygon, &.{drawn}) });
            try refs.append(arena, .{ .cell = name });
        }
        const box: [4]i32 = .{ at[0] - margin, at[1] - margin, at[2] + margin, at[3] + margin };
        assert(box[2] - box[0] < pitch and box[3] - box[1] < pitch);
        try rects.append(arena, .{ if (fail) fail_layer else pass_layer, mark, box });
        try texts.append(arena, .{ text_layer, mark, box[0] + 100, box[1] + 100, label });
        try found.append(arena, .{ .label = label, .rules = rules, .fail = fail, .miss = miss, .at = .{ box[0], box[1], box[2], box[3] } });
    }
    assert(found.items.len != 0);
    try cells.append(arena, .{ .name = "TOP", .rects = rects.items, .polys = polys.items, .refs = refs.items, .texts = texts.items });
    try gds.writeLibrary(arena, cells.items, out);
    return found.items;
}

// ---- private ----

fn read(arena: Allocator, comptime rel: []const u8) ![]const u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, paths.root ++ "/" ++ rel, arena, .unlimited);
}

fn hasSlant(vertices: []const [2]i32) bool {
    assert(vertices.len >= 3);
    var a = vertices[vertices.len - 1];
    return for (vertices) |b| {
        if (a[0] != b[0] and a[1] != b[1]) break true;
        a = b;
    } else false;
}

/// `<layer> <numbers>`: four numbers a box, six or more a polygon's x y
/// pairs → the layer's stream pair and its vertices, moved by `origin`.
fn polygon(arena: Allocator, shape: []const u8, layers: *const ingest.deck.LayerTable, strings: *const geom.StrTable, origin: [2]i32) !struct { [2]u16, []const [2]i32 } {
    var words = std.mem.tokenizeScalar(u8, shape, ' ');
    const layer = layers.id(strings, words.next() orelse return error.TestTableLine) orelse return error.TestTableLine;
    if (layers.isDerived(layer)) return error.TestTableLine;
    var c: [max_coords]i32 = undefined;
    var n: usize = 0;
    while (words.next()) |w| : (n += 1) {
        assert(n < max_coords);
        c[n] = origin[n % 2] + try std.fmt.parseInt(i32, w, 10);
    }
    if (n < 4 or n % 2 != 0) return error.TestTableLine;
    if (n == 4) return .{ layers.streamOf(layer), try arena.dupe([2]i32, &.{ .{ c[0], c[1] }, .{ c[2], c[1] }, .{ c[2], c[3] }, .{ c[0], c[3] } }) };
    const vertices = try arena.alloc([2]i32, n / 2);
    for (vertices, 0..) |*v, k| v.* = .{ c[2 * k], c[2 * k + 1] };
    return .{ layers.streamOf(layer), vertices };
}

test "sky130 rules: each holds at its limit and flags one grid step past it" {
    // Oracle: the rule's own number, cited beside it in pdks/sky130.deck:
    // tests/foundry/sky130_rules.txt draws both sides of it by hand, 5 nm
    // apart. decks.zig holds the foundry's KLayout deck to the same shapes.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var bytes: std.ArrayList(u8) = .empty;
    const structures = try draw(a, .as_written, &bytes);
    var axis_bytes: std.ArrayList(u8) = .empty;
    _ = try draw(a, .axis_only, &axis_bytes);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "rules.gds", .data = bytes.items });
    try tmp.dir.writeFile(io, .{ .sub_path = "axis.gds", .data = axis_bytes.items });
    const dir = try tmp.dir.realPathFileAlloc(io, ".", a);
    const pairs = [_][2]u16{ .{ pass_layer, mark }, .{ fail_layer, mark }, .{ text_layer, mark } };
    const deck = try read(a, "pdks/sky130.deck");
    const got = try ours.ours(testing.allocator, a, deck, try std.fmt.allocPrint(a, "{s}/rules.gds", .{dir}), &pairs, dir);
    // poly.7 and poly.8 refuse a diff or poly with a slanted edge.
    const axis = try ours.ours(testing.allocator, a, deck, try std.fmt.allocPrint(a, "{s}/axis.gds", .{dir}), &pairs, dir);
    var problems: Problems = .empty;
    var fired: std.StringArrayHashMapUnmanaged(bool) = .empty;
    for (structures) |s| {
        var flagged = false;
        for (s.rules) |id| {
            const as_written = got.get(id);
            const r = (if (as_written != null and as_written.?.outcome == .refused) axis.get(id) else as_written) orelse {
                try problems.append(a, try std.fmt.allocPrint(a, "{s}: {s} did not run", .{ s.label, id }));
                continue;
            };
            const here = for (r.at.items) |p| (if (klayout.holds(s.at, p)) break true) else false;
            const slot = try fired.getOrPutValue(a, id, false);
            slot.value_ptr.* = slot.value_ptr.* or here and s.fail;
            flagged = flagged or here;
        }
        if (flagged != (s.fail and !s.miss)) try problems.append(a, try std.fmt.allocPrint(a, "{s}: a {s} structure at {d} {d} is {s}", .{
            s.label, if (s.miss) "miss" else if (s.fail) "fail" else "pass", s.at[0], s.at[1], if (flagged) "flagged" else "clean",
        }));
    }
    for (fired.keys(), fired.values()) |id, once| if (!once) try problems.append(a, try std.fmt.allocPrint(a, "{s}: flags none of its fail structures", .{id}));
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
