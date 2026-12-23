//! A report's shape numbers count within their layer
//! (`Violations.layers`): the numbers of a small layout by hand, and the
//! same report whatever other layers the layout draws or the deck derives
//! beside it, flat, per cell, per cell without the flat store, and tiled;
//! and a refusal that names two shapes.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const gds = @import("testgen").gds;
const gpa = testing.allocator;
const io = testing.io;

/// The rules, all local, on `a`, `b` and what is derived from them.
const rules =
    \\rule a.w width(a) >= 100nm
    \\rule a.b space(a, b) >= 100nm
    \\rule ab.no forbidden(ab)
    \\rule in.no forbidden(a_in)
    \\
;

/// Only the layers the rules read; layers number in stream order.
const alone = "grid 1nm\n\nignore gds(0, 1)\nignore gds(1, 5)\nlayer a = gds(1, 0)\nlayer b = gds(2, 0)\n\nlayer ab = a and b\nlayer a_in = a.inside(b)\n\n" ++ rules;

/// The same rules, with a drawn layer before `a` and one between, and a
/// derived layer before `ab`, each holding shapes.
const crowded = "grid 1nm\n\nlayer low = gds(0, 1)\nlayer a = gds(1, 0)\nlayer mid = gds(1, 5)\nlayer b = gds(2, 0)\n\nlayer both = low or mid\nlayer ab = a and b\nlayer b_or = b or low\nlayer a_in = a.inside(b)\n\n" ++ rules;

/// In file order, `a`'s shapes: 0 clean, 1 too narrow (90 nm), 2 at 60 nm
/// from `b`'s shape 1; `b`'s: 0 over a corner of `a`'s 0, 1. The cell
/// `IN`, placed twice, adds `a`'s 3 and 4 inside `b`'s 2 and 3. Shapes that
/// overlap are at 0 nm, under the limit of `a.b`.
const cells = [_]gds.Structure{
    .{ .name = "IN", .rects = &.{ .{ 1, 0, .{ 200, 200, 400, 400 } }, .{ 2, 0, .{ 0, 0, 600, 600 } }, .{ 0, 1, .{ 0, 0, 50, 50 } }, .{ 1, 5, .{ 100, 0, 150, 50 } } } },
    .{ .name = "TOP", .rects = &.{
        .{ 0, 1, .{ 9000, 0, 9500, 500 } },
        .{ 1, 0, .{ 0, 0, 400, 400 } },
        .{ 1, 0, .{ 2000, 0, 2090, 400 } },
        .{ 1, 0, .{ 4000, 0, 4400, 400 } },
        .{ 2, 0, .{ 300, 300, 700, 700 } },
        .{ 2, 0, .{ 4460, 0, 4900, 400 } },
        .{ 1, 5, .{ 9000, 900, 9500, 1500 } },
    }, .refs = &.{ .{ .cell = "IN", .at = .{ 0, 5000 } }, .{ .cell = "IN", .at = .{ 3000, 5000 } } } },
};

/// How a run goes: its mode, whether it reads the flat layout, and the
/// checkpoint directory it writes or resumes, if any.
const Way = struct { mode: gpurify.hier_drc.Mode, flat_store: bool, resumes: ?gpurify.checkpoint.Mode = null };

/// The last two are one directory, written and then restored whole.
const ways = [_]Way{
    .{ .mode = .flat, .flat_store = true },
    .{ .mode = .hierarchical, .flat_store = true },
    .{ .mode = .hierarchical, .flat_store = false },
    .{ .mode = .tiled, .flat_store = true },
    .{ .mode = .hierarchical, .flat_store = false, .resumes = .fresh },
    .{ .mode = .hierarchical, .flat_store = false, .resumes = .@"resume" },
};

// ---- private ----

/// The findings of `deck` on `cells`: the text report's lines and the JSON
/// `shapes` lists, in report order.
fn findings(a: Allocator, dir: std.Io.Dir, deck: []const u8, way: Way) ![2][]const u8 {
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, &cells, &bytes);
    try dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
    try dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });
    var options: gpurify.RunOptions = .{ .checks = .{ .drc = true }, .drc_mode = way.mode, .reads_layout = way.flat_store };
    const inputs: gpurify.Inputs = .{ .layout = "t.gds", .deck = "t.deck", .request = gpurify.requestOf(options) };
    var diag: gpurify.LoadDiagnostic = .{};
    var loaded = try gpurify.load(gpa, a, io, dir, inputs, &.{}, &diag);
    var ediag: gpurify.ExtractDiagnostic = .none;
    const extracted: gpurify.Extracted = if (loaded.hierarchy != null) .{} else try gpurify.extract(gpa, a, &loaded, &ediag);
    var session: ?gpurify.checkpoint.Session = null;
    defer if (session) |*s| s.close();
    if (way.resumes) |mode| {
        var refusal: gpurify.checkpoint.Refusal = undefined;
        session = try gpurify.checkpoint.begin(a, io, dir, "ck", mode, "t", inputs, &.{}, &loaded, &options, &refusal);
        options.checkpoint = &session.?;
    }
    var o: gpurify.Outputs = .{};
    const summary = try gpurify.runChecks(gpa, a, &loaded, &extracted, options, &o);
    // Every way ran what it says it ran.
    try testing.expectEqual(way.flat_store, loaded.hierarchy == null);
    if (session) |*s| try testing.expectEqual(way.resumes.? == .fresh, s.writtenCount() != 0);
    for (o.runs.items) |run| try testing.expect(run.outcome == .ran);
    const layers = &loaded.deck.deck.layers;
    var text: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".text.writeViolations(&text.writer, &loaded.strings, layers, loaded.grid, &o.violations, &o.waived);
    var json: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".json.writeReport(&json.writer, &.{ .tool_version = "t", .deck_path = "t.deck", .layout_path = "t.gds" }, &loaded.strings, layers, loaded.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, summary);
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, a, json.written(), .{});
    var shapes: std.ArrayList(u8) = .empty;
    for (parsed.object.get("violations").?.array.items) |row| {
        for (row.object.get("shapes").?.array.items) |s| switch (s) {
            .null => try shapes.appendSlice(a, "- "),
            else => try shapes.print(a, "{s} {d} ", .{ s.object.get("layer").?.string, s.object.get("number").?.integer }),
        };
        try shapes.append(a, '\n');
    }
    return .{ text.written(), shapes.items };
}

test "a shape's number counts within its layer, whatever other layers there are" {
    // Oracle: construct-from-answer. Each finding is drawn on shapes whose
    // number on their layer is known by hand (`cells`): `ab` is `a`'s 0
    // where `b`'s 0 covers it, then the two cells' squares, in the order
    // of their least vertices (x, then y: 0,5000's square at 200, the
    // corner at 300, 3000,5000's square at 3200); `a_in` the two squares.
    // And a metamorphic relation: layers no rule reads, drawn or derived,
    // below or between those the rules read, change nothing; nor does the
    // way the run goes.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "alone");
    try tmp.dir.createDirPath(io, "crowded");
    const want = "a 1 - \na 2 b 1 \na 0 b 0 \na 3 b 2 \na 4 b 3 \nab 1 - \nab 0 - \nab 2 - \na_in 0 - \na_in 1 - \n";
    var one = try tmp.dir.openDir(io, "alone", .{ .iterate = true });
    defer one.close(io);
    var other = try tmp.dir.openDir(io, "crowded", .{ .iterate = true });
    defer other.close(io);
    for (ways) |way| {
        errdefer std.debug.print("{t}, the flat store {}\n", .{ way.mode, way.flat_store });
        const bare = try findings(a, one, alone, way);
        errdefer std.debug.print("{s}", .{bare[0]});
        try testing.expectEqualStrings(want, bare[1]);
        try testing.expect(std.mem.indexOf(u8, bare[0], " on shape 1\n") != null);
        try testing.expect(std.mem.indexOf(u8, bare[0], " on a shape 2 and b shape 1\n") != null);
        const among = try findings(a, other, crowded, way);
        try testing.expectEqualStrings(bare[0], among[0]);
        try testing.expectEqualStrings(bare[1], among[1]);
    }
}

test "a refused pair of TSV cuts is named by layer and number, as a finding's shapes are" {
    // Oracle: construct-from-answer. Cuts 1 and 2 of `tsv` are 5 µm squares
    // 5.5 µm apart, each a cylinder of radius 5/√π + 0.2 = 3.02 µm with its
    // liner, so the two meet; cut 0 is 100 µm away. `met1` draws four shapes
    // before them, which no number may count.
    const deck =
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer tsv = gds(2, 0)
        \\layer bm = gds(3, 0)
        \\connect conductors [met1, bm]
        \\connect touch_within_layer
        \\connect via tsv [met1, bm]
        \\connect label met1 names met1
        \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
        \\pex tsv thickness 100nm height 1100nm sheet 0.05ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
        \\pex bm thickness 100nm height 1200nm sheet 0.1ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
        \\extraction rcc coupling_halo 10
        \\pex_tsv tsv length 50um liner 200nm liner_k 3.9 coupling_reach 20um
        \\
    ;
    const top: gds.Structure = .{ .name = "TOP", .rects = &.{
        .{ 1, 0, .{ 100000, 0, 105000, 5000 } }, .{ 2, 0, .{ 100000, 0, 105000, 5000 } }, .{ 3, 0, .{ 100000, 0, 105000, 5000 } },
        .{ 1, 0, .{ 0, 0, 5000, 5000 } },        .{ 2, 0, .{ 0, 0, 5000, 5000 } },        .{ 3, 0, .{ 0, 0, 5000, 5000 } },
        .{ 1, 0, .{ 5500, 0, 10500, 5000 } },    .{ 2, 0, .{ 5500, 0, 10500, 5000 } },    .{ 3, 0, .{ 5500, 0, 10500, 5000 } },
        .{ 1, 0, .{ 50000, 0, 51000, 1000 } },
    } };
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, &.{top}, &bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck" }, .{ .checks = .{ .pex = true } }, &.{}, &diag);
    try testing.expectEqualStrings("pex_tsv: the depletion edges of TSV cuts tsv shape 1 and tsv shape 2 meet, where no pair model holds", r.summary.pex.refused);
}
