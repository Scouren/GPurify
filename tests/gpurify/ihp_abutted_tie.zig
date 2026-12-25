//! IHP SG13G2's abutted well ties on the shipped deck, through the engine:
//! a source butting its well's tie is one net with it through the salicide
//! over both, no contact on the source (nine cells of sg13g2_stdcell draw
//! one), and is not where the foundry's deck keeps them apart: a grid step
//! between the two, SalBlock over the edge, a tie under recog_diode, a tie
//! of a ptap1 or ntap1 device.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const testgen = @import("testgen");
const gpurify = @import("gpurify");
const gpa = testing.allocator;
const io = testing.io;

/// GDS layer, datatype, box.
const Rect = struct { u16, u16, [4]i32 };
const Text = struct { u16, u16, i32, i32, []const u8 };

/// A 1 um by 0.13 um transistor whose drain is contacted and whose source,
/// uncontacted, ends at x = 400, where its tie begins `gap` to the left;
/// metal joins only the tie, labelled S.
const Case = struct {
    pfet: bool,
    gap: i32 = 0,
    rects: []const Rect = &.{},
    texts: []const Text = &.{},
    one_net: bool,
    /// The tap device the marker and text make of the tie.
    tap: ?[]const u8 = null,
};

// ---- private ----

/// Whether source and tie are one net: the layout matches the netlist that
/// joins them, or does not match the one that parts them.
fn verdict(a: Allocator, dir: std.Io.Dir, case: Case) !bool {
    var rects: std.ArrayList(Rect) = .empty;
    try rects.appendSlice(a, &.{
        .{ 1, 0, .{ 0, 0, 400 - case.gap, 1000 } },
        .{ 1, 0, .{ 400, 0, 2000, 1000 } },
        .{ 5, 0, .{ 900, -200, 1030, 1600 } },
        // Contacts on the tie, the drain and the gate, each under Metal1.
        .{ 6, 0, .{ 100, 400, 260, 560 } },
        .{ 6, 0, .{ 1500, 400, 1660, 560 } },
        .{ 6, 0, .{ 885, 1300, 1045, 1460 } },
        .{ 8, 0, .{ 50, 300, 310, 660 } },
        .{ 8, 0, .{ 1450, 300, 1710, 660 } },
        .{ 8, 0, .{ 850, 1250, 1080, 1510 } },
    });
    // pSD on the tie makes it a p-tap; on the transistor, a pfet.
    try rects.append(a, if (case.pfet) .{ 14, 0, .{ 400, -300, 2300, 1200 } } else .{ 14, 0, .{ -300, -300, 400, 1300 } });
    if (case.pfet) try rects.append(a, .{ 31, 0, .{ -600, -600, 2600, 2000 } });
    try rects.appendSlice(a, case.rects);
    var texts: std.ArrayList(Text) = .empty;
    try texts.appendSlice(a, &.{ .{ 8, 25, 180, 480, "S" }, .{ 8, 25, 1580, 480, "D" }, .{ 8, 25, 960, 1380, "G" } });
    try texts.appendSlice(a, case.texts);
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = rects.items, .texts = texts.items }}, &bytes);
    try dir.writeFile(io, .{ .sub_path = "top.gds", .data = bytes.items });
    const model = if (case.pfet) "sg13_lv_pmos" else "sg13_lv_nmos";
    // A tap device stands between the tie and the well, and the source beside
    // the tie, on no contact, is a net of its own.
    const netlist = if (case.tap) |tap|
        try std.fmt.allocPrint(a, ".SUBCKT TOP D G S\nM0 D G SRC WELL {s} w=1u l=130n\nXR1 S WELL {s}\n.ENDS\n", .{ model, tap })
    else
        try std.fmt.allocPrint(a, ".SUBCKT TOP D G S\nM0 D G S S {s} w=1u l=130n\n.ENDS\n", .{model});
    try dir.writeFile(io, .{ .sub_path = "top.cdl", .data = netlist });
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, a, io, dir, .{ .layout = "top.gds", .deck = "ihp_sg13g2", .reference = &.{"top.cdl"} }, .{ .checks = .{ .lvs = true } }, &gpurify.pdks.decks, &diag);
    const traced = r.outputs.lvs.?;
    // One transistor is read whatever the source reaches, and the tap device.
    try testing.expectEqual(@as(usize, if (case.tap == null) 1 else 2), traced.layout_row.items.len);
    // With a tap device the netlist has the two nets apart.
    return (traced.verdict == .match) == (case.tap == null);
}

// ---- tests ----

test "an abutted tie is one net with its source, and a grid step or a blocked salicide parts them" {
    // Oracle: spec example: IHP-Open-PDK's LVS, general_derivations.lvs:112-122
    // (the edges a salicided source and tie share, SalBlock taken off both;
    // ties without recog_diode, "sub!" and "well" markers, :95-108) and
    // general_connections.lvs:49-53 (each joins the two). The netlist has one
    // net on source and tie: the layout matches it exactly where they join.
    // Under those two markers tap_derivations.lvs reads the tie as a device,
    // and the netlist with it and a source of its own is the one that matches.
    const apart_n = [_]Rect{.{ 28, 0, .{ 350, -100, 450, 1100 } }};
    const cases = [_]Case{
        .{ .pfet = false, .one_net = true },
        .{ .pfet = true, .one_net = true },
        // The deck's grid is 5 nm: one step apart is an open.
        .{ .pfet = false, .gap = 5, .one_net = false },
        .{ .pfet = true, .gap = 5, .one_net = false },
        .{ .pfet = false, .rects = &apart_n, .one_net = false },
        .{ .pfet = true, .rects = &apart_n, .one_net = false },
        .{ .pfet = false, .rects = &.{.{ 99, 31, .{ -50, -50, 400, 1050 } }}, .one_net = false },
        .{ .pfet = true, .rects = &.{.{ 99, 31, .{ -50, -50, 400, 1050 } }}, .one_net = false },
        .{ .pfet = false, .rects = &.{.{ 40, 0, .{ -50, -50, 400, 1050 } }}, .texts = &.{.{ 63, 0, 200, 900, "SUB!" }}, .one_net = false, .tap = "ptap1" },
        .{ .pfet = true, .texts = &.{.{ 63, 0, 200, 900, "well" }}, .one_net = false, .tap = "ntap1" },
        // The substrate marker with another text is no ptap1 device.
        .{ .pfet = false, .rects = &.{.{ 40, 0, .{ -50, -50, 400, 1050 } }}, .texts = &.{.{ 63, 0, 200, 900, "core" }}, .one_net = true },
    };
    var wrong: u32 = 0;
    for (cases, 0..) |case, k| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const got = try verdict(arena.allocator(), tmp.dir, case);
        if (got != case.one_net) {
            std.debug.print("case {d}: one net {}, want {}\n", .{ k, got, case.one_net });
            wrong += 1;
        }
    }
    try testing.expectEqual(0, wrong);
}
