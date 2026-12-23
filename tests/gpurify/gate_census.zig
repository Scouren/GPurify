//! Every gate is a device or named: one transistor of each kind a shipped
//! deck reads, drawn alone, under each drawn layer of the deck, and under
//! each two of the layers its transistor rows read. In: the shipped decks
//! and the foundry tools' readings of the same drawing. A gate that is in no
//! device row, in no `unwritten` line and refused by none is one LVS drops
//! without a word.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const testgen = @import("testgen");
const geom = @import("geom");
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const gpa = testing.allocator;
const io = testing.io;

/// GDS layer, datatype, box.
const Rect = struct { u16, u16, [4]i32 };

/// A transistor: the layers drawn over the crossing of `active` and the
/// poly, the well among them.
const Kind = struct { active: []const u8, over: []const []const u8 };

/// What both foundry tools, or the one there is, make of `kind` under the
/// layer `under`: a transistor of `model`, or none.
const Reading = struct { kind: u8, under: []const u8, model: ?[]const u8 };

const Pdk = struct { deck: []const u8, poly: []const u8, kinds: []const Kind, readings: []const Reading };

/// A site: its kind and the layers drawn over it besides the kind's own.
const Site = struct { kind: u8, under: [2]?LayerId };

/// What the run made of a site's gate.
const Found = struct { devices: u32 = 0, model: ?[]const u8 = null, named: bool = false, refused: bool = false };

const pdks = [_]Pdk{
    .{
        .deck = "sky130",
        .poly = "poly",
        .kinds = &.{
            .{ .active = "diff", .over = &.{"nsdm"} },
            .{ .active = "diff", .over = &.{ "psdm", "nwell" } },
            .{ .active = "diff", .over = &.{ "nsdm", "hvi" } },
            .{ .active = "diff", .over = &.{ "psdm", "nwell", "hvi" } },
            .{ .active = "tap", .over = &.{ "nsdm", "nwell" } },
            // Poly over a substrate tap: no varactor outside nwell.
            .{ .active = "tap", .over = &.{"psdm"} },
        },
        .readings = &.{
            .{ .kind = 0, .under = "areaid_ed", .model = "sky130_fd_pr__nfet_01v8" },
            .{ .kind = 1, .under = "areaid_ed", .model = "sky130_fd_pr__pfet_01v8" },
            .{ .kind = 0, .under = "lvtn", .model = "sky130_fd_pr__nfet_01v8_lvt" },
            .{ .kind = 1, .under = "lvtn", .model = "sky130_fd_pr__pfet_01v8_lvt" },
            .{ .kind = 1, .under = "hvtp", .model = "sky130_fd_pr__pfet_01v8_hvt" },
            // `pfet_01v8_mvt` to Magic, nothing to KLayout.
            .{ .kind = 1, .under = "hvtr", .model = null },
            // `nfet_05v0_nvt` to both.
            .{ .kind = 2, .under = "lvtn", .model = null },
            .{ .kind = 0, .under = "psdm", .model = null },
            .{ .kind = 1, .under = "nsdm", .model = null },
            .{ .kind = 0, .under = "tap", .model = null },
            .{ .kind = 1, .under = "tap", .model = null },
            .{ .kind = 0, .under = "rpm", .model = null },
            .{ .kind = 0, .under = "areaid_diode", .model = null },
            .{ .kind = 0, .under = "areaid_ce", .model = null },
            .{ .kind = 1, .under = "areaid_ce", .model = null },
        },
    },
    .{
        .deck = "gf180mcu",
        .poly = "poly2",
        .kinds = &.{
            .{ .active = "comp", .over = &.{"nplus"} },
            .{ .active = "comp", .over = &.{ "pplus", "nwell" } },
            .{ .active = "comp", .over = &.{ "nplus", "dualgate" } },
            .{ .active = "comp", .over = &.{ "pplus", "nwell", "dualgate" } },
            // Nothing over it, so the pairs draw each implant in each well.
            .{ .active = "comp", .over = &.{} },
        },
        .readings = &.{
            .{ .kind = 0, .under = "dualgate", .model = "nfet_06v0" },
            .{ .kind = 2, .under = "v5_xtor", .model = "nfet_05v0" },
            .{ .kind = 3, .under = "v5_xtor", .model = "pfet_05v0" },
            .{ .kind = 2, .under = "nat", .model = "nfet_06v0_nvt" },
            .{ .kind = 0, .under = "v5_xtor", .model = null },
            .{ .kind = 1, .under = "v5_xtor", .model = null },
            .{ .kind = 0, .under = "nat", .model = null },
            .{ .kind = 1, .under = "nat", .model = null },
            .{ .kind = 0, .under = "res_mk", .model = null },
            .{ .kind = 1, .under = "res_mk", .model = null },
            .{ .kind = 0, .under = "sab", .model = null },
            .{ .kind = 0, .under = "esd_mk", .model = null },
            .{ .kind = 0, .under = "esd", .model = null },
            .{ .kind = 0, .under = "resistor", .model = null },
            .{ .kind = 0, .under = "plfuse", .model = null },
            .{ .kind = 0, .under = "fusewindow_d", .model = null },
            .{ .kind = 0, .under = "lvs_source", .model = null },
            .{ .kind = 0, .under = "diode_mk", .model = null },
            .{ .kind = 1, .under = "lvpwell", .model = null },
            .{ .kind = 4, .under = "nplus", .model = "nfet_03v3" },
            .{ .kind = 4, .under = "pplus", .model = null },
            .{ .kind = 4, .under = "nwell", .model = null },
        },
    },
    .{
        .deck = "ihp_sg13g2",
        .poly = "gatpoly",
        .kinds = &.{
            .{ .active = "activ", .over = &.{} },
            .{ .active = "activ", .over = &.{ "psd", "nwell" } },
            .{ .active = "activ", .over = &.{"thickgateox"} },
            .{ .active = "activ", .over = &.{ "psd", "nwell", "thickgateox" } },
        },
        .readings = &.{
            .{ .kind = 0, .under = "thickgateox", .model = "sg13_hv_nmos" },
            .{ .kind = 1, .under = "nbulay", .model = "sg13_lv_pmos" },
            .{ .kind = 0, .under = "activ_mask", .model = null },
            .{ .kind = 1, .under = "activ_mask", .model = null },
            .{ .kind = 0, .under = "nsd", .model = null },
            .{ .kind = 0, .under = "nsd_block", .model = null },
            .{ .kind = 1, .under = "nsd_block", .model = null },
            .{ .kind = 0, .under = "substrate", .model = null },
            .{ .kind = 0, .under = "psd", .model = null },
            .{ .kind = 0, .under = "nwell", .model = null },
            .{ .kind = 0, .under = "salblock", .model = null },
            .{ .kind = 0, .under = "extblock", .model = null },
            .{ .kind = 0, .under = "res", .model = null },
            .{ .kind = 0, .under = "recog_diode", .model = null },
        },
    },
};

/// The sites stand on a grid of this step, 40 to a row.
const pitch: i32 = 8000;
const columns = 40;
const gate_box: [4]i32 = .{ 800, 0, 1400, 1000 };

/// A shipped deck on a grid of 1 nm.
const Parsed = struct {
    deck: ingest.deck.Deck,
    strings: geom.StrTable = .empty,

    fn drawn(p: *const Parsed, name: []const u8) LayerId {
        return p.deck.layers.id(&p.strings, name).?;
    }
};

// ---- private ----

fn parse(a: Allocator, name: []const u8) !Parsed {
    const text = for (gpurify.pdks.all) |d| {
        if (std.mem.eql(u8, d.name, name)) break d.text;
    } else unreachable;
    var p: Parsed = .{ .deck = undefined };
    var diag: ingest.deck.Diag = .{};
    p.deck = try ingest.deck.parseDeck(a, a, text, try .init(1000), &p.strings, &diag);
    return p;
}

/// The drawn layers that decide `deck`'s transistor markers, ascending.
fn markerLayers(a: Allocator, deck: *const ingest.deck.Deck) ![]const LayerId {
    const layers = &deck.layers;
    const reads = try a.alloc(bool, layers.len());
    @memset(reads, false);
    const devices = &deck.devices;
    for (devices.kind, devices.marker) |kind, marker| if (kind == .mos) {
        reads[@backingInt(marker)] = true;
    };
    // An operand has a lower id than what reads it.
    var at = reads.len;
    while (at > 0) {
        at -= 1;
        if (reads[at]) for (layers.operands(@fromBackingInt(@intCast(at)))) |o| {
            reads[@backingInt(o)] = true;
        };
    }
    var out: std.ArrayList(LayerId) = .empty;
    for (reads[0..layers.derived_start], 0..) |r, i| if (r) try out.append(a, @fromBackingInt(@intCast(i)));
    return out.items;
}

/// `deck`'s run over one transistor per site; LVS alone, no reference.
fn runSites(a: Allocator, dir: std.Io.Dir, deck: []const u8, rects: []const Rect) !gpurify.Run {
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = rects }}, &bytes);
    try dir.writeFile(io, .{ .sub_path = "top.gds", .data = bytes.items });
    var diag: gpurify.RunDiagnostic = .{};
    return gpurify.run(gpa, a, io, dir, .{ .layout = "top.gds", .deck = deck }, .{ .checks = .{ .lvs = true } }, &gpurify.pdks.decks, &diag);
}

/// The site whose gate `box` covers whole, or null.
fn siteUnder(box: geom.Bbox, sites: usize) ?usize {
    const x = @divFloor(@divFloor(box.xlo + box.xhi, 2), pitch);
    const y = @divFloor(@divFloor(box.ylo + box.yhi, 2), pitch);
    if (x < 0 or x >= columns or y < 0) return null;
    const ox = x * pitch;
    const oy = y * pitch;
    if (box.xlo > ox + gate_box[0] or box.ylo > oy + gate_box[1] or box.xhi < ox + gate_box[2] or box.yhi < oy + gate_box[3]) return null;
    const at: usize = @intCast(y * columns + x);
    return if (at < sites) at else null;
}

/// What `r` made of each site's gate.
fn accounted(a: Allocator, r: *const gpurify.Run, sites: usize) ![]const Found {
    const found = try a.alloc(Found, sites);
    @memset(found, .{});
    const store = &r.loaded.store;
    const devices = &r.extracted.devices;
    for (devices.marker.items, devices.model.items) |marker, model| if (siteUnder(store.polyBbox(marker), sites)) |s| {
        found[s].devices += 1;
        found[s].model = r.loaded.strings.resolve(model);
    };
    for (devices.refused_marker.items) |marker| if (siteUnder(store.polyBbox(marker), sites)) |s| {
        found[s].refused = true;
    };
    for (r.loaded.deck.deck.unwritten) |line| if (line.what == .devices) for (line.layers) |l| {
        const rows = store.polysOnLayer(l);
        for (0..rows.len()) |k| {
            const poly: PolyId = @fromBackingInt(@intCast(rows.start + k));
            if (siteUnder(store.polyBbox(poly), sites)) |s| found[s].named = true;
        }
    };
    return found;
}

// ---- tests ----

test "a gate under any marker of a shipped deck is one device, or the deck or LVS names it" {
    // Oracle: construct-from-answer: every site is drawn with one gate, so
    // the run owes each either one device or a word: a line of the deck that
    // refuses the run over it, or its marker refused for want of a terminal
    // (`lvs.terminal_net`). The readings are two tools' on this drawing, one
    // layer a site: sky130 by KLayout under sky130_klayout_pdk's sky130.lvs
    // (4ea0975) and by Magic 8.3 under sky130A.tech, where both name the
    // model or neither names ours; gf180mcu and ihp_sg13g2 by KLayout under
    // the foundry's own LVS decks (gf180mcu_fd_pv b390a16, IHP-Open-PDK
    // 5e6d592).
    for (pdks) |pdk| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const p = try parse(a, pdk.deck);
        const layers = &p.deck.layers;
        const read = try markerLayers(a, &p.deck);
        try testing.expect(read.len > 6);

        var sites: std.ArrayList(Site) = .empty;
        for (0..pdk.kinds.len) |k| {
            const kind: u8 = @intCast(k);
            try sites.append(a, .{ .kind = kind, .under = .{ null, null } });
            for (0..layers.derived_start) |i| try sites.append(a, .{ .kind = kind, .under = .{ @fromBackingInt(@intCast(i)), null } });
            for (read, 0..) |x, i| for (read[i + 1 ..]) |y| try sites.append(a, .{ .kind = kind, .under = .{ x, y } });
        }
        var rects: std.ArrayList(Rect) = .empty;
        for (sites.items, 0..) |site, s| {
            const x: i32 = @as(i32, @intCast(s % columns)) * pitch;
            const y: i32 = @as(i32, @intCast(s / columns)) * pitch;
            const kind = pdk.kinds[site.kind];
            const active = layers.streamOf(p.drawn(kind.active));
            const poly = layers.streamOf(p.drawn(pdk.poly));
            try rects.append(a, .{ active[0], active[1], .{ x, y, x + 2200, y + 1000 } });
            try rects.append(a, .{ poly[0], poly[1], .{ x + gate_box[0], y - 400, x + gate_box[2], y + 1400 } });
            const cover = [4]i32{ x - 500, y - 600, x + 2700, y + 1600 };
            for (kind.over) |name| {
                const at = layers.streamOf(p.drawn(name));
                try rects.append(a, .{ at[0], at[1], cover });
            }
            for (site.under) |maybe| if (maybe) |u| {
                const at = layers.streamOf(u);
                try rects.append(a, .{ at[0], at[1], cover });
            };
        }
        const r = try runSites(a, tmp.dir, pdk.deck, rects.items);
        const found = try accounted(a, &r, sites.items.len);

        var bad: usize = 0;
        for (sites.items, found) |site, f| {
            if (f.devices == 1 or (f.devices == 0 and (f.named or f.refused))) continue;
            bad += 1;
            if (bad > 20) continue;
            std.debug.print("{s}: kind {d} under", .{ pdk.deck, site.kind });
            for (site.under) |maybe| if (maybe) |u| std.debug.print(" {s}", .{p.strings.resolve(layers.name(u))});
            std.debug.print(": {d} devices, named by nothing\n", .{f.devices});
        }
        for (pdk.readings) |want| {
            const under = p.drawn(want.under);
            const got = for (sites.items, found) |site, f| {
                if (site.kind == want.kind and site.under[0] == under and site.under[1] == null) break f;
            } else unreachable;
            const same = if (want.model) |m| got.devices == 1 and std.mem.eql(u8, got.model.?, m) else got.devices == 0;
            if (same) continue;
            bad += 1;
            std.debug.print("{s}: kind {d} under {s}: {s}, the foundry {s}\n", .{ pdk.deck, want.kind, want.under, got.model orelse "no device", want.model orelse "none" });
        }
        try testing.expectEqual(0, bad);
        for (r.outputs.refusals.items) |row| {
            if (std.mem.eql(u8, r.loaded.strings.resolve(row.rule), "gate.unrecognised")) break;
        } else return error.TestUnexpectedResult;
    }
}
