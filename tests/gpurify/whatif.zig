//! What-if and floorplan-stage runs (catalog FLOW-017, report E42), end to
//! end: an edited run equals the run of the layout or deck with the edit
//! made, byte for byte, its findings beside the unedited run's; each edit
//! it cannot make is refused by name; and a floorplan-stage run refuses a
//! grid rule over a layer with no shapes, naming the layer, instead of
//! reading it as clean.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const Layout = harness.Layout;
const whatif = gpurify.whatif;
const gpa = testing.allocator;
const io = testing.io;

/// Every run reads `d.deck` and `l.gds` from its directory.
const inputs: gpurify.Inputs = .{ .layout = "l.gds", .deck = "d.deck" };

/// The strap of `rail` as what-if edits.
const strap_edits =
    \\# a met2 strap over the loads, one via at each end
    \\add met2 (6um, 0um) (14um, 1um)
    \\add via1 (6000nm, 400nm) (6200nm, 600nm)
    \\add via1 (13800nm, 400nm) (14um, 0.6um)
    \\
;

// ---- private ----

/// path_debug.zig's rail process, met1 at `sheet`, and a p2p limit every
/// rail breaks.
fn deckWith(a: Allocator, sheet: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a,
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer via1 = gds(2, 0)
        \\layer met2 = gds(3, 0)
        \\layer poly = gds(4, 0)
        \\layer mk   = gds(5, 0)
        \\layer met1_text = gds(11, 0)
        \\layer fat = met1.sized(10nm)
        \\connect conductors [met1, met2, poly]
        \\connect touch_within_layer
        \\connect via via1 [met1, met2]
        \\connect label met1_text names met1
        \\device resistor mk model "load" terminals [met1, poly]
        \\pex met1 thickness 100nm height 100nm sheet {s}ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
        \\pex via1 thickness 100nm height 200nm sheet 0.0625ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
        \\pex met2 thickness 100nm height 300nm sheet 0.0625ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
        \\pex poly thickness 100nm height 50nm sheet 8ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
        \\rule p2p p2p_resistance(; max: 0.01ohm)
        \\
    , .{sheet});
}

/// A 20 µm × 1 µm VDD rail with loads at 4 and 16 µm; `strap` adds
/// path_debug.zig's met2 strap over 6..14 µm, one via1 at each end.
fn rail(a: Allocator, strap: bool) !Layout {
    var l: Layout = .{};
    try l.rect(a, "met1", 0, 0, 20_000, 1000);
    try l.label(a, "met1_text", 10_000, 500, "VDD");
    for ([_]i64{ 4000, 16_000 }) |x| {
        try l.rect(a, "mk", x - 100, -100, x + 100, 100);
        try l.rect(a, "poly", x - 100, -400, x + 100, -50);
    }
    if (strap) {
        try l.rect(a, "met2", 6000, 0, 14_000, 1000);
        try l.rect(a, "via1", 6000, 400, 6200, 600);
        try l.rect(a, "via1", 13_800, 400, 14_000, 600);
    }
    return l;
}

/// A directory holding `deck` as `d.deck` and `layout` as `l.gds`.
fn write(a: Allocator, dir: std.Io.Dir, deck: []const u8, layout: *const Layout) !void {
    try dir.writeFile(io, .{ .sub_path = "d.deck", .data = deck });
    try dir.writeFile(io, .{ .sub_path = "l.gds", .data = try harness.written(a, deck, layout) });
}

/// The run's JSON report, the same header for every run.
fn json(a: Allocator, r: *const gpurify.Run) ![]const u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    const o = &r.outputs;
    const header: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = "d.deck", .layout_path = "l.gds" };
    try gpurify.@"export".json.writeReport(&w.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, r.summary);
    return w.written();
}

/// The edited run of `edits` over the deck and layout in `dir`.
fn edited(a: Allocator, dir: std.Io.Dir, edits: []const u8, why: *[]const u8) !gpurify.Run {
    const list = try whatif.parseEdits(a, edits, 1000, why);
    var diag: gpurify.RunDiagnostic = .{};
    return whatif.editedRun(gpa, a, io, dir, inputs, .{ .checks = .{ .erc = true } }, &.{}, list, why, &diag);
}

fn plain(a: Allocator, dir: std.Io.Dir, options: gpurify.RunOptions) !gpurify.Run {
    var diag: gpurify.RunDiagnostic = .{};
    return gpurify.run(gpa, a, io, dir, inputs, options, &.{}, &diag);
}

/// The one p2p finding's measured resistance.
fn worst(r: *const gpurify.Run) !f64 {
    try testing.expectEqual(@as(u32, 1), r.outputs.violations.len());
    return r.outputs.violations.get(0).measured.float();
}

test "an added strap's what-if run is the run of the layout with the strap drawn, byte for byte" {
    // Oracle: the real run with the edit drawn in (report E42), JSON bytes
    // compared; and Rayleigh: metal added in parallel only lowers the
    // resistance, so the side-by-side line shows it falling.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var drawn_tmp = testing.tmpDir(.{});
    defer drawn_tmp.cleanup();
    const deck = try deckWith(a, "0.125");
    try write(a, tmp.dir, deck, &try rail(a, false));
    try write(a, drawn_tmp.dir, deck, &try rail(a, true));
    var why: []const u8 = "";
    const before = try plain(a, tmp.dir, .{ .checks = .{ .erc = true } });
    const after = try edited(a, tmp.dir, strap_edits, &why);
    const drawn = try plain(a, drawn_tmp.dir, .{ .checks = .{ .erc = true } });
    try testing.expectEqualStrings(try json(a, &drawn), try json(a, &after));
    const was = try worst(&before);
    const now = try worst(&after);
    testing.expect(now < was) catch |e| {
        std.debug.print("worst before {d}, after {d}\n", .{ was, now });
        return e;
    };
    var rows: std.ArrayList(whatif.Row) = .empty;
    try whatif.compareInto(a, &before.outputs, &after.outputs, &rows);
    var text: std.Io.Writer.Allocating = .init(a);
    try whatif.writeText(&text.writer, &before.loaded.strings, rows.items);
    try testing.expect(std.mem.startsWith(u8, text.written(), "whatif p2p: 1 -> 1 violations, worst 1.4999999999999998 ohm -> "));
}

test "a removed notch's what-if run is the run of the layout drawn without it, byte for byte" {
    // Oracle: the real run with the notch left undrawn (the rail drawn as
    // the three rectangles around it), JSON bytes compared; and the chain
    // model's closed form: 4 squares to the notch, 4 µm at 0.5 µm wide
    // (8), 4 after it, and at each end of the narrow piece a link between
    // the two centre lines, 250 nm at 500 nm wide (half a square): 17 ×
    // 0.125 Ω. Rayleigh's bound by the slabs alone, 16 squares, is below.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var drawn_tmp = testing.tmpDir(.{});
    defer drawn_tmp.cleanup();
    const deck = try deckWith(a, "0.125");
    try write(a, tmp.dir, deck, &try rail(a, false));
    var notched: Layout = .{};
    for ([_][4]i64{ .{ 0, 0, 8000, 1000 }, .{ 12_000, 0, 20_000, 1000 }, .{ 8000, 0, 12_000, 500 } }) |r| try notched.rect(a, "met1", r[0], r[1], r[2], r[3]);
    try notched.label(a, "met1_text", 10_000, 500, "VDD");
    for ([_]i64{ 4000, 16_000 }) |x| {
        try notched.rect(a, "mk", x - 100, -100, x + 100, 100);
        try notched.rect(a, "poly", x - 100, -400, x + 100, -50);
    }
    try write(a, drawn_tmp.dir, deck, &notched);
    var why: []const u8 = "";
    const after = edited(a, tmp.dir, "remove met1 (8um, 500nm) (12um, 1.5um)\n", &why) catch |e| {
        std.debug.print("refused: {s}\n", .{why});
        return e;
    };
    const drawn = try plain(a, drawn_tmp.dir, .{ .checks = .{ .erc = true } });
    try testing.expectApproxEqRel(2.125, try worst(&drawn), 1e-9);
    try testing.expect(try worst(&drawn) >= 2.0);
    try testing.expectEqualStrings(try json(a, &drawn), try json(a, &after));
}

test "a sheet what-if run is the run of the deck with that sheet resistance, byte for byte" {
    // Oracle: the real run with the deck edited, JSON bytes compared; and
    // the closed form: a bar's resistance is linear in its sheet
    // resistance, so 0.25 Ω/sq doubles 1.5 Ω.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var real_tmp = testing.tmpDir(.{});
    defer real_tmp.cleanup();
    try write(a, tmp.dir, try deckWith(a, "0.125"), &try rail(a, false));
    try write(a, real_tmp.dir, try deckWith(a, "0.25"), &try rail(a, false));
    var why: []const u8 = "";
    const after = try edited(a, tmp.dir, "sheet met1 0.25ohm\n", &why);
    const real = try plain(a, real_tmp.dir, .{ .checks = .{ .erc = true } });
    try testing.expectEqualStrings(try json(a, &real), try json(a, &after));
    try testing.expectApproxEqRel(3.0, try worst(&after), 1e-9);
    // The side-by-side line of docs/src/reference/run-features.md, FLOW-017.
    const before = try plain(a, tmp.dir, .{ .checks = .{ .erc = true } });
    var rows: std.ArrayList(whatif.Row) = .empty;
    try whatif.compareInto(a, &before.outputs, &after.outputs, &rows);
    var text: std.Io.Writer.Allocating = .init(a);
    try whatif.writeText(&text.writer, &before.loaded.strings, rows.items);
    try testing.expectEqualStrings("whatif p2p: 1 -> 1 violations, worst 1.4999999999999998 ohm -> 3.0000000000000004 ohm\n", text.written());
}

test "a what-if edit the run cannot make is refused by name" {
    // Oracle: definition (fail closed): an empty removal, an unknown layer, a
    // derived layer and an edit without its unit are each refused, the
    // reason naming what is wrong; none runs as if unedited.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(a, tmp.dir, try deckWith(a, "0.125"), &try rail(a, false));
    const cases = [_][2][]const u8{
        .{ "remove met1 (0um, 0um) (0um, 1um)\n", "line 1: the rectangle has no area" },
        .{ "remove fat (0um, 0um) (1um, 1um)\n", "what-if: fat is a derived layer" },
        .{ "add met9 (0um, 0um) (1um, 1um)\n", "what-if: the deck has no layer met9" },
        .{ "add fat (0um, 0um) (1um, 1um)\n", "what-if: fat is a derived layer" },
        .{ "\nsheet met1 0.25\n", "line 2: 0.25 needs its unit, ohm" },
    };
    for (cases) |c| {
        var why: []const u8 = "";
        try testing.expectError(error.Refused, edited(a, tmp.dir, c[0], &why));
        testing.expect(std.mem.startsWith(u8, why, c[1])) catch |e| {
            std.debug.print("got: {s}\nwant: {s}\n", .{ why, c[1] });
            return e;
        };
    }
}

test "a floorplan-stage run refuses a grid rule over a layer with no shapes, naming it" {
    // Oracle: definition (report E42: missing layers named, not treated
    // clean). The rail is drawn on met1 and poly; met2 and via1, of the
    // network p2p reads, hold no shape. Unstaged, p2p ran; staged, it is
    // refused, its refusal naming those two alone.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(a, tmp.dir, try deckWith(a, "0.125"), &try rail(a, false));
    const normal = try plain(a, tmp.dir, .{ .checks = .{ .erc = true } });
    for (normal.outputs.runs.items) |r| try testing.expect(r.outcome == .ran);
    const early = try plain(a, tmp.dir, .{ .checks = .{ .erc = true }, .floorplan = true });
    var refused: std.ArrayList([]const u8) = .empty;
    for (early.outputs.runs.items) |r| if (r.outcome == .refused) try refused.append(a, early.loaded.strings.resolve(r.rule));
    try testing.expectEqual(@as(usize, 1), refused.items.len);
    try testing.expectEqualStrings("p2p", refused.items[0]);
    try testing.expectEqualStrings("floorplan: no shape on met2, via1 yet, so the rule is not clean", early.outputs.refusals.items[0].why);
    // The rules line of docs/src/reference/run-features.md, FLOW-017.
    var text: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".text.writeRuns(&text.writer, &early.loaded.strings, early.outputs.runs.items, early.outputs.refusals.items, early.outputs.spared.items);
    try testing.expectEqualStrings("rules:\n  p2p: refused (floorplan: no shape on met2, via1 yet, so the rule is not clean), examined 1 shapes, found 1 violations\n", text.written());
    try testing.expectEqual(@as(u32, 0), normal.summary.rules_skipped);
    try testing.expectEqual(@as(u32, 1), early.summary.rules_skipped);
}
