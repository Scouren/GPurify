//! Devices that look like another device, or like none, through the engine's
//! LVS on the shipped decks: each drawing matches a reference with its own
//! model and neither one with the neighbour's nor one without the device.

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

const Pdk = enum { ihp_sg13g2, sky130, gf180mcu };

const Case = struct {
    pdk: Pdk,
    model: []const u8,
    /// The model the drawing is mistaken for.
    neighbour: []const u8,
    /// The card, `{s}` its model's place.
    card: []const u8,
    rects: []const Rect,
    /// A text at the origin, on the deck's `text`.
    text: ?[]const u8 = null,
};

/// An IHP ESD diode's two rings, base and collector, 300 nm wide.
const base_ring = [_]Rect{
    .{ "activ", -3000, -3000, 3000, -2700 }, .{ "activ", -3000, 2700, 3000, 3000 }, .{ "activ", -3000, -2700, -2700, 2700 }, .{ "activ", 2700, -2700, 3000, 2700 },
};
const outer_ring = [_]Rect{
    .{ "activ", -5000, -5000, 5000, -4700 }, .{ "activ", -5000, 4700, 5000, 5000 }, .{ "activ", -5000, -4700, -4700, 4700 }, .{ "activ", 4700, -4700, 5000, 4700 },
};
const p_outer = [_]Rect{
    .{ "psd", -5000, -5000, 5000, -4700 }, .{ "psd", -5000, 4700, 5000, 5000 }, .{ "psd", -5000, -4700, -4700, 4700 }, .{ "psd", 4700, -4700, 5000, 4700 },
};
const p_base = [_]Rect{
    .{ "psd", -3000, -3000, 3000, -2700 }, .{ "psd", -3000, 2700, 3000, 3000 }, .{ "psd", -3000, -2700, -2700, 2700 }, .{ "psd", 2700, -2700, 3000, 2700 },
};
const esd = base_ring ++ outer_ring ++ [_]Rect{.{ "recog_esd", -5000, -5000, 5000, 5000 }};
const one = [_]Rect{.{ "activ", -1500, -1000, 1500, 1000 }};
/// Joined by metal, as the 4 kV cells' are.
const two = [_]Rect{
    .{ "activ", -1500, -1500, 1500, -500 }, .{ "activ", -1500, 500, 1500, 1500 }, .{ "cont", -80, -1080, 80, -920 }, .{ "cont", -80, 920, 80, 1080 },
    .{ "metal1", -200, -1200, 200, 1200 },
};
/// The emitters of a `diodevdd` are P+ in an n-well, those of a `diodevss` N+ outside one.
const vdd = esd ++ p_outer ++ [_]Rect{ .{ "nwell", -3500, -3500, 3500, 3500 }, .{ "psd", -2000, -2000, 2000, 2000 } };
const vss = esd ++ p_base ++ [_]Rect{
    .{ "nwell", -5500, -5500, 5500, -4200 }, .{ "nwell", -5500, 4200, 5500, 5500 }, .{ "nwell", -5500, -4200, -4200, 4200 }, .{ "nwell", 4200, -4200, 5500, 4200 },
};
const buried = [_]Rect{.{ "nbulay", -5500, -5500, 5500, 5500 }};
const no_pwell = [_]Rect{.{ "pwell_block", -5500, -5500, 5500, 5500 }};

/// One gate over Activ.
const ihp_gate = [_]Rect{ .{ "activ", -1500, -500, 1500, 500 }, .{ "gatpoly", -500, -1000, 500, 1000 } };
const ihp_pfet = ihp_gate ++ [_]Rect{ .{ "psd", -2000, -1000, 2000, 1000 }, .{ "nwell", -3000, -2000, 3000, 2000 } };

/// A P+ diffusion in an n-well under the diode marker.
const sky_diode = [_]Rect{
    .{ "nwell", -2000, -2000, 2000, 2000 }, .{ "diff", -500, -500, 500, 500 }, .{ "psdm", -700, -700, 700, 700 }, .{ "areaid_diode", -700, -700, 700, 700 },
};

/// A 2 um by 4 um run of a well between its taps.
const gf_taps = [_]Rect{ .{ "comp", -3500, -500, -2500, 500 }, .{ "comp", 2500, -500, 3500, 500 }, .{ "res_mk", -2000, -2000, 2000, 2000 } };

const cases = [_]Case{
    .{ .pdk = .ihp_sg13g2, .model = "diodevdd_2kv", .neighbour = "diodevdd_4kv", .card = "Q1 b e c {s}", .rects = &(vdd ++ one) },
    .{ .pdk = .ihp_sg13g2, .model = "diodevdd_4kv", .neighbour = "diodevdd_2kv", .card = "Q1 b e c {s}", .rects = &(vdd ++ two) },
    .{ .pdk = .ihp_sg13g2, .model = "idiodevdd_2kv", .neighbour = "diodevdd_2kv", .card = "Q1 b e c {s}", .rects = &(vdd ++ one ++ buried ++ no_pwell) },
    .{ .pdk = .ihp_sg13g2, .model = "idiodevdd_4kv", .neighbour = "diodevdd_4kv", .card = "Q1 b e c {s}", .rects = &(vdd ++ two ++ buried ++ no_pwell) },
    .{ .pdk = .ihp_sg13g2, .model = "diodevss_2kv", .neighbour = "diodevss_4kv", .card = "Q1 b e c {s}", .rects = &(vss ++ one) },
    .{ .pdk = .ihp_sg13g2, .model = "diodevss_4kv", .neighbour = "diodevss_2kv", .card = "Q1 b e c {s}", .rects = &(vss ++ two) },
    .{ .pdk = .ihp_sg13g2, .model = "idiodevss_2kv", .neighbour = "diodevss_2kv", .card = "Q1 b e c {s}", .rects = &(vss ++ one ++ buried) },
    .{ .pdk = .ihp_sg13g2, .model = "idiodevss_4kv", .neighbour = "diodevss_4kv", .card = "Q1 b e c {s}", .rects = &(vss ++ two ++ buried) },
    .{ .pdk = .ihp_sg13g2, .model = "pnpMPA", .neighbour = "diodevdd_2kv", .card = "Q1 b e c {s}", .rects = &(base_ring ++ outer_ring ++ p_outer ++ one ++ buried ++ [_]Rect{ .{ "nwell", -3500, -3500, 3500, 3500 }, .{ "psd", -2000, -2000, 2000, 2000 } }) },
    .{ .pdk = .ihp_sg13g2, .model = "sg13_moscap_n", .neighbour = "cap_cmim", .card = "C1 g b {s} w=1u l=1u", .rects = &ihp_gate, .text = "moscap_n" },
    .{ .pdk = .ihp_sg13g2, .model = "sg13_moscap_p", .neighbour = "sg13_moscap_n", .card = "C1 g b {s} w=1u l=1u", .rects = &ihp_pfet, .text = "moscap_p" },
    .{ .pdk = .ihp_sg13g2, .model = "ntap1", .neighbour = "ptap1", .card = "R1 t w {s}", .rects = &.{ .{ "activ", -500, -500, 500, 500 }, .{ "nwell", -2000, -2000, 2000, 2000 } }, .text = "well" },
    .{ .pdk = .ihp_sg13g2, .model = "ptap1", .neighbour = "ntap1", .card = "R1 t w {s}", .rects = &.{ .{ "activ", -500, -500, 500, 500 }, .{ "psd", -700, -700, 700, 700 }, .{ "substrate", -500, -500, 500, 500 } }, .text = "sub!" },
    .{ .pdk = .sky130, .model = "sky130_fd_pr__diode_pd2nw_05v5", .neighbour = "sky130_fd_pr__diode_pw2nd_05v5", .card = "D1 a c {s}", .rects = &sky_diode },
    .{ .pdk = .sky130, .model = "sky130_fd_pr__diode_pd2nw_05v5_lvt", .neighbour = "sky130_fd_pr__diode_pd2nw_05v5", .card = "D1 a c {s}", .rects = &(sky_diode ++ [_]Rect{.{ "lvtn", -700, -700, 700, 700 }}) },
    .{ .pdk = .sky130, .model = "sky130_fd_pr__diode_pd2nw_05v5_hvt", .neighbour = "sky130_fd_pr__diode_pd2nw_05v5", .card = "D1 a c {s}", .rects = &(sky_diode ++ [_]Rect{.{ "hvtp", -700, -700, 700, 700 }}) },
    .{ .pdk = .sky130, .model = "sky130_fd_pr__diode_pd2nw_11v0", .neighbour = "sky130_fd_pr__diode_pd2nw_05v5", .card = "D1 a c {s}", .rects = &(sky_diode ++ [_]Rect{.{ "hvi", -700, -700, 700, 700 }}) },
    .{ .pdk = .gf180mcu, .model = "nwell", .neighbour = "pwell", .card = "X1 a c s {s} w=2u l=4u", .rects = &(gf_taps ++ [_]Rect{ .{ "nwell", -4000, -1000, 4000, 1000 }, .{ "nplus", -4000, -1000, 4000, 1000 } }) },
    .{ .pdk = .gf180mcu, .model = "pwell", .neighbour = "nwell", .card = "X1 a c s {s} w=2u l=4u", .rects = &(gf_taps ++ [_]Rect{ .{ "dnwell", -6000, -3000, 6000, 3000 }, .{ "lvpwell", -4000, -1000, 4000, 1000 }, .{ "pplus", -4000, -1000, 4000, 1000 } }) },
};

// ---- private ----

/// `c`'s drawing in `TOP` against the one card `card`, nothing when it is empty.
fn run(a: Allocator, c: *const Case, card: []const u8) !gpurify.Run {
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const text = switch (c.pdk) {
        inline else => |t| @field(gpurify.pdks, @tagName(t)),
    };
    const d = try ingest.deck.parseDeck(a, a, text, try .init(1000), &strings, &diag);
    const boxes = try a.alloc(std.meta.Child(@FieldType(testgen.gds.Structure, "rects")), c.rects.len);
    for (c.rects, boxes) |r, *b| {
        const pair = d.layers.streamOf(d.layers.id(&strings, r[0]).?);
        b.* = .{ pair[0], pair[1], .{ r[1], r[2], r[3], r[4] } };
    }
    const at = if (d.layers.id(&strings, "text")) |t| d.layers.streamOf(t) else .{ 0, 0 };
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = boxes, .texts = if (c.text) |s| &.{.{ at[0], at[1], 0, 0, s }} else &.{} }}, &bytes);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "top.gds", .data = bytes.items });
    try tmp.dir.writeFile(io, .{ .sub_path = "ref.sp", .data = try std.fmt.allocPrint(a, ".subckt TOP\n{s}\n.ends\n", .{card}) });
    var rdiag: gpurify.RunDiagnostic = .{};
    return gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "top.gds", .deck = @tagName(c.pdk), .reference = &.{"ref.sp"} }, .{ .checks = .{ .lvs = true } }, &gpurify.pdks.decks, &rdiag);
}

fn matches(a: Allocator, c: *const Case, model: ?[]const u8) !bool {
    const card = if (model) |m| try std.mem.replaceOwned(u8, a, c.card, "{s}", m) else "";
    const r = try run(a, c, card);
    // A device the run calls malformed is no match, whatever the graphs say.
    for (r.outputs.violations.rule.items) |rule| if (std.mem.eql(u8, r.loaded.strings.resolve(rule), "lvs.terminal_count")) return false;
    return r.outputs.lvs.?.verdict == .match;
}

// ---- tests ----

test "each drawn device is read as itself, not as its neighbour and not as nothing" {
    // Oracle: the foundries' own KLayout LVS decks on their own cells, which
    // tests/foundry/devices.zig holds row by row: esd_derivations.lvs (one
    // emitter in the base's ring is the 2 kV diode, two are the 4 kV one, over
    // nBuLay the isolated one), bjt_derivations.lvs (pnp_mpa),
    // cap_derivations.lvs (moscap_n, moscap_p) and tap_derivations.lvs of
    // SG13G2; sky130.lvs (diode_pd2nw_*); gf180mcu's res_derivations.lvs
    // (nwell_res, pwell_res).
    var wrong: usize = 0;
    for (&cases) |*c| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const got: [3]bool = .{ try matches(a, c, c.model), try matches(a, c, c.neighbour), try matches(a, c, null) };
        if (got[0] and !got[1] and !got[2]) continue;
        std.debug.print("{s}: matches itself {}, {s} {}, nothing {}\n", .{ c.model, got[0], c.neighbour, got[1], got[2] });
        wrong += 1;
    }
    try testing.expectEqual(0, wrong);
}

test "a device of no row is not read as the plain one it resembles, and its run names it" {
    // Oracle: sky130.lvs takes the tunnel mask off every transistor's gate
    // (sonos_exclude); SG13G2's cap_derivations.lvs makes a MIM in a
    // PWell:block an rfcmim (rfmim_area), no cap_cmim.
    const Named = struct { plain: Case, mark: Rect, rule: []const u8 };
    const rfcmim: Case = .{
        .pdk = .ihp_sg13g2,
        .model = "cap_cmim",
        .neighbour = "",
        .card = "C1 t b {s}",
        .rects = &.{ .{ "metal5", 0, 0, 4000, 4000 }, .{ "mim", 1000, 1000, 3000, 3000 }, .{ "topmetal1", 1000, 1000, 3000, 3000 }, .{ "topvia1", 1800, 1800, 2220, 2220 } },
    };
    const cell: Case = .{
        .pdk = .sky130,
        .model = "sky130_fd_pr__nfet_01v8_lvt",
        .neighbour = "",
        .card = "X1 d g s b {s} w=1 l=1",
        .rects = &.{ .{ "diff", -1500, -500, 1500, 500 }, .{ "nsdm", -1700, -700, 1700, 700 }, .{ "lvtn", -1700, -700, 1700, 700 }, .{ "poly", -500, -1000, 500, 1000 } },
    };
    for ([_]Named{ .{ .plain = cell, .mark = .{ "tunm", -600, -600, 600, 600 }, .rule = "sonos.unrecognised" }, .{ .plain = rfcmim, .mark = .{ "pwell_block", 0, 0, 4000, 4000 }, .rule = "mim.unrecognised" } }) |c| {
        errdefer std.debug.print("{s}\n", .{c.rule});
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        try testing.expect(try matches(a, &c.plain, c.plain.model));
        var marked = c.plain;
        marked.rects = try std.mem.concat(a, Rect, &.{ c.plain.rects, &.{c.mark} });
        const r = try run(a, &marked, try std.mem.replaceOwned(u8, a, marked.card, "{s}", marked.model));
        try testing.expect(r.outputs.lvs.?.verdict != .match);
        const named = for (r.outputs.runs.items) |x| {
            if (std.mem.eql(u8, r.loaded.strings.resolve(x.rule), c.rule)) break x.outcome != .ran;
        } else false;
        try testing.expect(named);
    }
}

test "Vmim alone joins an IHP MIM's plate to TopMetal1, and no via leaves it alone" {
    // Oracle: the layout rules, §6.11: "Within MIM capacitor layer Vmim can be
    // used instead of TopVia1"; cap_derivations.lvs: mim_via is either, on
    // the MIM. Two plates under one TopMetal1 share its net through their vias.
    const plates = [_]Rect{
        .{ "metal5", 0, 0, 4000, 4000 },          .{ "mim", 1000, 1000, 3000, 3000 },
        .{ "metal5", 6000, 0, 10000, 4000 },      .{ "mim", 7000, 1000, 9000, 3000 },
        .{ "topmetal1", 1000, 1000, 9000, 3000 },
    };
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]?[]const u8{ "topvia1", "vmim", null }) |cut| {
        var c: Case = .{ .pdk = .ihp_sg13g2, .model = "cap_cmim", .neighbour = "", .card = "C1 t a {s}\nC2 t b {s}", .rects = &plates };
        if (cut) |v| c.rects = try std.mem.concat(a, Rect, &.{ &plates, &.{ .{ v, 1800, 1800, 2220, 2220 }, .{ v, 7800, 1800, 8220, 2220 } } });
        try testing.expectEqual(cut != null, try matches(a, &c, c.model));
    }
}
