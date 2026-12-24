//! IHP SG13G2's three poly resistors as IHP's own cells draw them, the body on
//! PolyRes alone between two heads of GatPoly, through the engine's LVS on the
//! shipped deck.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const ingest = @import("ingest");
const testgen = @import("testgen");
const gpurify = @import("gpurify");
const gpa = testing.allocator;
const io = testing.io;

const Rect = struct { []const u8, i32, i32, i32, i32 };

/// The rects of sg13g2_pr.gds's `rppd`, 0.5 um by 0.5 um, less the implants.
const ends = [_]Rect{
    .{ "gatpoly", 0, -430, 500, 0 },   .{ "gatpoly", 0, 500, 500, 930 }, .{ "polyres", 0, 0, 500, 500 },     .{ "extblock", -200, -610, 700, 1110 },
    .{ "cont", 170, -360, 330, -200 }, .{ "cont", 170, 700, 330, 860 },  .{ "metal1", 20, -410, 480, -150 }, .{ "metal1", 20, 650, 480, 910 },
};
const p_plus = [_]Rect{ .{ "psd", -180, -610, 680, 1110 }, .{ "salblock", -200, 0, 700, 500 } };

// ---- private ----

/// `rects` in `TOP` on the shipped deck against one `model` of width 0.5 um
/// and what `card` adds; its body is on a net of its own.
fn compared(a: Allocator, model: []const u8, card: []const u8, rects: []const Rect) !gpurify.Run {
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const d = try ingest.deck.parseDeck(a, a, gpurify.pdks.ihp_sg13g2, try .init(1000), &strings, &diag);
    const boxes = try a.alloc(struct { u16, u16, [4]i32 }, rects.len);
    for (rects, boxes) |r, *b| {
        const pair = d.layers.streamOf(d.layers.id(&strings, r[0]).?);
        b.* = .{ pair[0], pair[1], .{ r[1], r[2], r[3], r[4] } };
    }
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = boxes }}, &bytes);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "top.gds", .data = bytes.items });
    try tmp.dir.writeFile(io, .{ .sub_path = "ref.sp", .data = try std.fmt.allocPrint(a, ".subckt TOP a c\nR1 a c s {s} w=0.5u {s}\n.ends\n", .{ model, card }) });
    var rdiag: gpurify.RunDiagnostic = .{};
    return gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "top.gds", .deck = "ihp_sg13g2", .reference = &.{"ref.sp"} }, .{ .checks = .{ .lvs = true } }, &gpurify.pdks.decks, &rdiag);
}

fn matches(a: Allocator, model: []const u8, card: []const u8, rects: []const Rect) !bool {
    const r = try compared(a, model, card, rects);
    return r.outputs.lvs.?.verdict == .match;
}

/// Whether the run refuses for a PolyRes body it does not recognise; the row
/// is there only when it has one.
fn named(r: *const gpurify.Run) bool {
    for (r.outputs.runs.items) |x| if (std.mem.eql(u8, r.loaded.strings.resolve(x.rule), "poly_res.unrecognised")) return x.outcome != .ran;
    return false;
}

// ---- tests ----

test "the resistors of IHP's own cells are found, sized, and are none without their marks" {
    // Oracle: the PDK's own cells, sg13g2_pr.gds `rppd`, `rhigh`, `rsil`, and
    // its LVS deck res_derivations.lvs: polyres_mk is PolyRes and EXTBlock
    // meeting GatPoly, with pSD and SalBlock an rppd, with nSD too an rhigh,
    // with RES and none of those an rsil, w across and l along the current.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expect(try matches(a, "rppd", "l=500n", &(ends ++ p_plus)));
    try testing.expect(try matches(a, "rhigh", "l=500n", &(ends ++ p_plus ++ [_]Rect{.{ "nsd", -180, -610, 680, 1110 }})));
    try testing.expect(try matches(a, "rsil", "l=500n", &(ends ++ [_]Rect{.{ "res", 0, 0, 500, 500 }})));
    try testing.expect(!try matches(a, "rppd", "l=600n", &(ends ++ p_plus)));
    // Over nBuLay the PDK sees none; nor do we.
    try testing.expect(!try matches(a, "rppd", "l=500n", &(ends ++ p_plus ++ [_]Rect{.{ "nbulay", -1000, -1000, 1500, 1500 }})));
}

test "IHP's folded cell is one resistor, and a card that says nothing of the folds is another" {
    // Oracle: sg13g2_pr.gds draws an `rppd` of b = 1 with SalBlock over its
    // two runs and not over the turn; the card states one run with its turn, 2 um, one
    // fold and the 0.2 um between the runs. resistors_mod.lib has b = 0 for a
    // call that leaves it out.
    const folded = [_]Rect{
        .{ "polyres", 0, 0, 500, 1500 },    .{ "polyres", 700, 0, 1200, 1500 },   .{ "polyres", 0, 1500, 1200, 2000 }, .{ "extblock", -200, -610, 1400, 2180 },
        .{ "psd", -180, -610, 1380, 2180 }, .{ "salblock", -200, 0, 1400, 1500 }, .{ "gatpoly", 0, -430, 500, 0 },     .{ "gatpoly", 700, -430, 1200, 0 },
        .{ "cont", 170, -360, 330, -200 },  .{ "cont", 870, -360, 1030, -200 },   .{ "metal1", 20, -410, 480, -150 },  .{ "metal1", 720, -410, 1180, -150 },
    };
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expect(try matches(a, "rppd", "l=2u b=1 ps=0.2u", &folded));
    try testing.expect(!try matches(a, "rppd", "l=2u b=2 ps=0.2u", &folded));
    try testing.expect(!try matches(a, "rppd", "l=2u ps=0.2u", &folded));
    try testing.expect(!try matches(a, "rppd", "l=2u", &folded));
}

test "a PolyRes body that is none of the three refuses the run by name" {
    // Oracle: the PDK's res_derivations.lvs: no resistor of it has a body
    // without EXTBlock, or with nSD and no pSD. LVS sees no device there, so
    // the run says so rather than match a netlist without it.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const whole = ends ++ p_plus;
    try testing.expect(!named(&try compared(a, "rppd", "l=500n", &whole)));
    const bare = ends[0..3].* ++ ends[4..].* ++ p_plus;
    try testing.expect(named(&try compared(a, "rppd", "l=500n", &bare)));
    try testing.expect(named(&try compared(a, "rppd", "l=500n", &(ends ++ [_]Rect{.{ "nsd", -180, -610, 680, 1110 }}))));
}
