//! GF180MCU's ESD MOSFET rules (catalog ERC-C11) through the engine: a
//! multi-finger SAB transistor in its well pick-up ring, drawn at the
//! values the design manual recommends (google/gf180mcu-pdk, pinned in
//! tests/foundry/pdks.tsv, docs/physical_verification/design_manual/
//! tables_clear: 57_LV_SAB_MOSFET_163.csv for LVESD, 58_HV_SAB_MOSFET_168
//! .csv for HVNESD, 59_HV2_SAB_MOSFET_170.csv for HVPESD), then redrawn for
//! each row of the table at the row's limit and one 5 nm grid step past it.
//! The ESD diodes of its sections 14.4.2 and 14.4.5 likewise. The foundry
//! KLayout deck states none of these rows, so the manual is the only
//! witness. LVESD's P-channel devices repeat its rows as `.p`.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const ingest = @import("ingest");
const check = @import("check");
const testgen = @import("testgen");
const gpurify = @import("gpurify");
const gpa = testing.allocator;
const io = testing.io;

/// One table of the manual: what differs between the three, in nm.
const Table = struct {
    /// The rows' prefix, and what follows a row a P-channel device repeats.
    id: []const u8,
    suffix: []const u8 = "",
    pmos: bool = false,
    high: bool = false,
    /// .3: the least length, recommended; LVESD's greatest.
    length: i32,
    length_max: ?i32 = null,
    /// .5(a), .5(b): fingers in one ring.
    fingers: i32,
    fingers_max: i32,
    /// .6(a), .6(b): all fingers' width; .6(c) is 720 um in every table.
    total: i32,
    total_min: i32,
    /// .8(a), .10, .13.
    drain: i32,
    tap: i32,
    source: i32,
};

const tables = [_]Table{
    .{ .id = "LVESD", .length = 300, .length_max = 500, .fingers = 8, .fingers_max = 16, .total = 200_000, .total_min = 160_000, .drain = 2000, .tap = 2000, .source = 700 },
    .{ .id = "LVESD", .suffix = ".p", .pmos = true, .length = 300, .length_max = 500, .fingers = 8, .fingers_max = 16, .total = 200_000, .total_min = 160_000, .drain = 2000, .tap = 2000, .source = 700 },
    .{ .id = "HVNESD", .high = true, .length = 800, .fingers = 12, .fingers_max = 18, .total = 300_000, .total_min = 200_000, .drain = 4000, .tap = 1500, .source = 500 },
    .{ .id = "HVPESD", .pmos = true, .high = true, .length = 700, .fingers = 18, .fingers_max = 24, .total = 450_000, .total_min = 300_000, .drain = 3000, .tap = 2000, .source = 500 },
};

/// How a device differs from its table's recommended one, null the table's
/// own value; two fingers unless a row counts them, since each finger drawn
/// costs the run.
const Change = struct {
    fingers: i32 = 2,
    /// .4(a), the finger width recommended in every table.
    width: i32 = 25_000,
    length: ?i32 = null,
    drain: ?i32 = null,
    source: ?i32 = null,
    tap: ?i32 = null,
    /// COxESD.7: SAB's edge to the contacts.
    contact: i32 = 220,
    /// .7: null covers drain, gate and source; else the drain only, over
    /// the gate by this much.
    overlap: ?i32 = null,
    sab: enum { whole, off_drain, off_source } = .whole,
    esd: enum { whole, off_comp, off_tap } = .whole,
    lvs: enum { butted, short, apart, over } = .butted,
    /// The fingers along x instead of y.
    turned: bool = false,
};

/// A device drawn for a rule: flagged or clean.
const Case = struct { rule: []const u8, table: u8, change: Change, clean: bool };

/// A layer and a rectangle on it: x1 y1 x2 y2.
const Rect = struct { []const u8, i32, i32, i32, i32 };

/// Rectangles of one structure, as the GDSII writer takes them.
const Boxes = @FieldType(testgen.gds.Structure, "rects");

/// A contact's side.
const cut: i32 = 220;

// ---- private ----

/// `change`'s device: fingers along y, a source at the left, the regions
/// source and drain in turn, one contact in each, the active COMP's lower
/// left corner at the origin.
fn draw(a: Allocator, t: Table, change: Change) ![]const Rect {
    const fingers = change.fingers;
    const length = change.length orelse t.length;
    const space = [2]i32{ change.source orelse t.source, change.drain orelse t.drain };
    const w = change.width;
    var out: std.ArrayList(Rect) = .empty;
    var gates: std.ArrayList(i32) = .empty;
    var contacts: std.ArrayList(i32) = .empty;
    var x: i32 = 0;
    for (0..@intCast(fingers + 1)) |i| {
        const last = i == @as(usize, @intCast(fingers));
        const c = x + if (i == 0) 300 else space[i % 2];
        try contacts.append(a, c);
        try out.append(a, .{ "contact", c, 1000, c + cut, 1000 + cut });
        const end = c + cut + if (last) 300 else space[i % 2];
        if (i % 2 == 0) {
            const gap: i32 = switch (change.lvs) {
                .butted, .short => 0,
                .apart => 5,
                .over => -5,
            };
            const left: i32 = if (i > 0) x + gap else if (change.lvs == .short) 5 else 0;
            try out.append(a, .{ "lvs_source", left, 0, if (last) end else end - gap, w });
        }
        x = end;
        if (last) break;
        try gates.append(a, x);
        try out.append(a, .{ "poly2", x, -500, x + length, w + 500 });
        x += length;
    }
    for (gates.items, 0..) |g, i| {
        // The drain is right of every other gate, left of the rest.
        const right = i % 2 == 0;
        const drain_edge = if (right) contacts.items[i + 1] - change.contact else contacts.items[i] + cut + change.contact;
        const side: i32 = if (right) 1 else -1;
        const to_drain = if (right) g + length else g;
        const to_source = if (right) g else g + length;
        const from = if (change.sab == .off_drain) to_drain + side * 5 else if (change.overlap) |by| to_drain - side * by else if (change.sab == .off_source) to_source else if (right) contacts.items[i] + cut + change.contact else contacts.items[i + 1] - change.contact;
        try out.append(a, .{ "sab", @min(from, drain_edge), -200, @max(from, drain_edge), w + 200 });
    }
    try out.append(a, .{ "comp", 0, 0, x, w });
    try out.append(a, .{ if (t.pmos) "pplus" else "nplus", -200, -200, x + 200, w + 200 });
    const tap = change.tap orelse t.tap;
    const hole = [4]i32{ -tap, -2500, x + tap, w + 2500 };
    for ([_][4]i32{
        .{ hole[0] - 500, hole[1] - 500, hole[2] + 500, hole[1] }, .{ hole[0] - 500, hole[3], hole[2] + 500, hole[3] + 500 },
        .{ hole[0] - 500, hole[1], hole[0], hole[3] },             .{ hole[2], hole[1], hole[2] + 500, hole[3] },
    }) |r| {
        try out.append(a, .{ "comp", r[0], r[1], r[2], r[3] });
        try out.append(a, .{ if (t.pmos) "nplus" else "pplus", r[0] - 100, r[1] - 100, r[2] + 100, r[3] + 100 });
    }
    const all = [4]i32{ hole[0] - 1500, hole[1] - 1500, hole[2] + 1500, hole[3] + 1500 };
    if (t.pmos) try out.append(a, .{ "nwell", all[0], all[1], all[2], all[3] });
    if (t.high) try out.append(a, .{ "dualgate", all[0], all[1], all[2], all[3] });
    // Last: a sheet takes the device's extent from the marker or the well.
    try out.append(a, switch (change.esd) {
        .whole => .{ "esd_mk", all[0], all[1], all[2], all[3] },
        .off_comp => .{ "esd_mk", 5, all[1], all[2], all[3] },
        .off_tap => .{ "esd_mk", -300, -600, x + 300, w + 600 },
    });
    if (change.turned) for (out.items) |*q| {
        const r = q.*;
        q.* = .{ r[0], r[2], r[1], r[4], r[3] };
    };
    return out.items;
}

/// Every row's devices: at its limit and a grid step past it.
fn casesInto(a: Allocator, cases: *std.ArrayList(Case)) !void {
    for (tables, 0..) |t, at| {
        const p = t.suffix;
        const all_fingers: Change = .{ .fingers = t.fingers };
        const all = [_]struct { []const u8, Change, Change }{
            .{ "{s}.1{s}", .{}, .{ .esd = .off_comp } },
            .{ "{s}.1.tap{p}", .{}, .{ .esd = .off_tap } },
            .{ "{s}.4b{s}", .{ .width = 20_000 }, .{ .width = 19_995 } },
            .{ "{s}.4c{s}", .{ .width = 60_000 }, .{ .width = 60_005 } },
            .{ "{s}.5b{p}", .{ .fingers = t.fingers_max }, .{ .fingers = t.fingers_max + 1 } },
            .{ "{s}.6b{p}", .{ .fingers = @divExact(t.total_min, 20_000), .width = 20_000 }, .{ .fingers = @divExact(t.total_min, 20_000), .width = 19_995 } },
            .{ "{s}.6c{p}", .{ .fingers = 12, .width = 60_000 }, .{ .fingers = 12, .width = 60_005 } },
            .{ "{s}.7{s}", .{}, .{ .sab = .off_drain } },
            .{ "{s}.7{s}", .{ .overlap = 50 }, .{ .sab = .off_source } },
            .{ "{s}.7a{s}", .{ .overlap = 50 }, .{ .overlap = 45 } },
            .{ "{s}.7a{s}", .{}, .{ .overlap = 55 } },
            .{ "{s}.8b{s}", .{ .drain = 1000 }, .{ .drain = 995 } },
            .{ "{s}.8c{s}", .{ .drain = 4000 }, .{ .drain = 4005 } },
            .{ "{s}.11{s}", .{}, .{ .lvs = .short } },
            .{ "{s}.12{s}", .{}, .{ .lvs = .apart } },
            .{ "{s}.12{s}", .{}, .{ .lvs = .over } },
            .{ "{s}.13a{s}", .{ .source = 150, .contact = 150 }, .{ .source = 145, .contact = 145 } },
            .{ "{s}.13b{s}", .{ .source = 1000 }, .{ .source = 1005 } },
            .{ "CO{s}.7{s}", .{}, .{ .contact = 225 } },
            .{ "CO{s}.7a{s}", .{ .contact = 150 }, .{ .contact = 145 } },
            .{ "G.{s}.4a{s}", .{}, .{ .width = 24_995 } },
            .{ "G.{s}.4a{s}", .{}, .{ .width = 25_005 } },
            .{ "G.{s}.5a{p}", all_fingers, .{ .fingers = t.fingers - 1 } },
            .{ "G.{s}.5a{p}", all_fingers, .{ .fingers = t.fingers + 1 } },
            .{ "G.{s}.6a{p}", all_fingers, .{ .fingers = t.fingers, .width = 24_995 } },
            .{ "G.{s}.6a{p}", all_fingers, .{ .fingers = t.fingers, .width = 25_005 } },
            .{ "G.{s}.8a{s}", .{}, .{ .drain = t.drain - 5 } },
            .{ "G.{s}.8a{s}", .{}, .{ .drain = t.drain + 5 } },
            .{ "G_{s}.10{p}", .{}, .{ .tap = t.tap - 5 } },
            .{ "G_{s}.10{p}", .{}, .{ .tap = t.tap + 5 } },
            // The rows that measure along a finger or off its COMP's ends,
            // on a device turned a quarter.
            .{ "{s}.6b{p}", .{ .fingers = @divExact(t.total_min, 20_000), .width = 20_000, .turned = true }, .{ .fingers = @divExact(t.total_min, 20_000), .width = 19_995, .turned = true } },
            .{ "{s}.6c{p}", .{ .fingers = 12, .width = 60_000, .turned = true }, .{ .fingers = 12, .width = 60_005, .turned = true } },
            .{ "G_{s}.10{p}", .{ .turned = true }, .{ .tap = t.tap - 5, .turned = true } },
            .{ "G_{s}.10{p}", .{ .turned = true }, .{ .tap = t.tap + 5, .turned = true } },
            .{ "G.{s}.13{s}", .{}, .{ .source = t.source - 5 } },
            .{ "G.{s}.13{s}", .{}, .{ .source = t.source + 5 } },
        };
        for (all) |row| {
            const tail = std.mem.cutSuffix(u8, row[0], "{p}");
            const head, const rest = std.mem.cut(u8, tail orelse std.mem.cutSuffix(u8, row[0], "{s}").?, "{s}").?;
            const rule = try std.mem.concat(a, u8, &.{ head, t.id, rest, if (tail != null) p else "" });
            try cases.append(a, .{ .rule = rule, .table = @intCast(at), .change = row[1], .clean = true });
            try cases.append(a, .{ .rule = rule, .table = @intCast(at), .change = row[2], .clean = false });
        }
        if (t.length_max) |most| {
            try cases.append(a, .{ .rule = "LVESD.3a", .table = @intCast(at), .change = .{}, .clean = true });
            try cases.append(a, .{ .rule = "LVESD.3a", .table = @intCast(at), .change = .{ .length = t.length - 5 }, .clean = false });
            try cases.append(a, .{ .rule = "LVESD.3b", .table = @intCast(at), .change = .{ .length = most }, .clean = true });
            try cases.append(a, .{ .rule = "LVESD.3b", .table = @intCast(at), .change = .{ .length = most + 5 }, .clean = false });
        } else {
            const rule = try std.fmt.allocPrint(a, "G_{s}.3", .{t.id});
            try cases.append(a, .{ .rule = rule, .table = @intCast(at), .change = .{}, .clean = true });
            try cases.append(a, .{ .rule = rule, .table = @intCast(at), .change = .{ .length = t.length - 5 }, .clean = false });
        }
    }
}

/// Whether `id` is one of the manual's ESD MOSFET rows.
fn isEsd(id: []const u8) bool {
    return for ([_][]const u8{ "LVESD.", "HVNESD.", "HVPESD." }) |table| {
        if (std.mem.find(u8, id, table) != null) break true;
    } else false;
}

/// The shipped deck with the recommended rows on, and the ESD rows a recipe.
fn recommended(g: Allocator, arena: Allocator, grid: geom.Grid, strings: *geom.StrTable, diag: *check.deck.compile.Diag) check.deck.compile.Error!check.deck.CompiledDeck {
    const on = try std.mem.replaceOwned(u8, arena, gpurify.pdks.gf180mcu, "let esd_recommended = false", "let esd_recommended = true");
    const text = try std.mem.concat(arena, u8, &.{ on, "\nrecipe esd_tables { *LVESD.* *HVNESD.* *HVPESD.* G.ESD.* }\n" });
    return check.deck.compile.compile(g, arena, text, grid, strings, diag);
}

/// The ESD rows on `boxes` in one cell, the recommended ones too.
fn drc(a: Allocator, boxes: Boxes) !@typeInfo(@typeInfo(@TypeOf(gpurify.run)).@"fn".return_type.?).error_union.payload {
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = boxes }}, &bytes);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "top.gds", .data = bytes.items });
    const decks = [_]gpurify.NamedDeck{.{ .name = "esd", .build = recommended }};
    var diag: gpurify.RunDiagnostic = .{};
    return gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "top.gds", .deck = "esd" }, .{ .checks = .{ .drc = true }, .recipe = "esd_tables" }, &decks, &diag);
}

// ---- tests ----

test "each ESD MOSFET row flags the device a grid step past it and passes the one at it" {
    // Oracle: spec value. The numbers in `tables` and `casesInto` are the
    // manual's, row by row (module doc); a device drawn at the recommended
    // values breaks no row, recommended or not.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var cases: std.ArrayList(Case) = .empty;
    try casesInto(a, &cases);
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const d = try ingest.deck.parseDeck(a, a, gpurify.pdks.gf180mcu, try .init(1000), &strings, &diag);

    // One sheet, a device a cell of its grid; a device drawn once a table.
    const Place = struct { table: u8, change: Change, box: [4]i32 };
    var places: std.ArrayList(Place) = .empty;
    const home = try a.alloc(u32, cases.items.len);
    var boxes: std.ArrayList(@typeInfo(Boxes).pointer.child) = .empty;
    const pitch = 250_000;
    for (cases.items, home) |c, *at| {
        at.* = for (places.items, 0..) |p, i| {
            if (p.table == c.table and std.meta.eql(p.change, c.change)) break @intCast(i);
        } else blk: {
            const n: i32 = @intCast(places.items.len);
            const x = @mod(n, 12) * pitch;
            const y = @divFloor(n, 12) * pitch;
            const rects = try draw(a, tables[c.table], c.change);
            for (rects) |r| {
                const pair = d.layers.streamOf(d.layers.id(&strings, r[0]).?);
                try testing.expect(r[3] - r[1] < pitch - 10_000);
                try boxes.append(a, .{ pair[0], pair[1], .{ r[1] + x, r[2] + y, r[3] + x, r[4] + y } });
            }
            try places.append(a, .{ .table = c.table, .change = c.change, .box = .{ x - 10_000, y - 10_000, x + pitch - 10_000, y + pitch - 10_000 } });
            break :blk @intCast(n);
        };
    }
    const r = try drc(a, boxes.items);

    // Per device, the ESD rows it breaks.
    const broken = try a.alloc(std.array_hash_map.String(void), places.items.len);
    @memset(broken, .empty);
    const v = &r.outputs.violations;
    for (v.rule.items, v.at.items) |rule, at| {
        const id = r.loaded.strings.resolve(rule);
        if (!isEsd(id)) continue;
        for (places.items, broken) |p, *b| {
            if (at.x >= p.box[0] and at.x < p.box[2] and at.y >= p.box[1] and at.y < p.box[3]) try b.put(a, id, {});
        }
    }
    var wrong: u32 = 0;
    for (cases.items, home) |c, at| if (broken[at].contains(c.rule) == c.clean) {
        wrong += 1;
        std.debug.print("{s} {s} the {s}{s} device {any}\n", .{ c.rule, if (c.clean) "flags" else "passes", tables[c.table].id, tables[c.table].suffix, c.change });
    };
    for (places.items, broken) |p, b| if (std.meta.eql(p.change, Change{ .fingers = tables[p.table].fingers }) and b.count() > 0) {
        wrong += 1;
        std.debug.print("the recommended {s}{s} device breaks {s}\n", .{ tables[p.table].id, tables[p.table].suffix, b.keys()[0] });
    };
    // Every row of the deck is drawn here and ran.
    for (r.outputs.runs.items) |rr| {
        const id = r.loaded.strings.resolve(rr.rule);
        if (!isEsd(id)) continue;
        try testing.expect(rr.outcome == .ran);
        const drawn = for (cases.items) |c| (if (std.mem.eql(u8, c.rule, id)) break true) else false;
        if (!drawn) {
            wrong += 1;
            std.debug.print("{s} has no device drawn for it\n", .{id});
        }
    }
    try testing.expectEqual(0, wrong);
}

test "each ESD diode bound flags a junction or finger a grid step past it, under ESD_MK alone" {
    // Oracle: spec value: the manual's sections 14.4.2 (3.3 V) and 14.4.5
    // (5V/6V), DL the least junction width and DW the greatest finger width.
    // The same diode with no ESD_MK breaks neither.
    const Kind = enum { n, p, well };
    const kinds = [_]struct { row: []const u8, kind: Kind, high: bool, dl: i32, dw: i32 }{
        .{ .row = "14.4.2.1 14.4.2.2", .kind = .n, .high = false, .dl = 360, .dw = 40_000 },
        .{ .row = "14.4.2.3 14.4.2.4", .kind = .p, .high = false, .dl = 360, .dw = 40_000 },
        .{ .row = "14.4.2.5 14.4.2.6", .kind = .well, .high = false, .dl = 1190, .dw = 40_000 },
        .{ .row = "14.4.5.1 14.4.5.2", .kind = .n, .high = true, .dl = 900, .dw = 25_000 },
        .{ .row = "14.4.5.3 14.4.5.4", .kind = .p, .high = true, .dl = 900, .dw = 25_000 },
    };
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const d = try ingest.deck.parseDeck(a, a, gpurify.pdks.gf180mcu, try .init(1000), &strings, &diag);
    const pitch = 60_000;
    var boxes: std.ArrayList(@typeInfo(Boxes).pointer.child) = .empty;
    for (kinds, 0..) |k, row| {
        // At both bounds, past the first, past the second, past both unmarked.
        for ([_][2]i32{ .{ 0, 0 }, .{ -5, 0 }, .{ 0, 5 }, .{ -5, 5 } }, 0..) |past, column| {
            const x = @as(i32, @intCast(column)) * pitch;
            const y = @as(i32, @intCast(row)) * pitch;
            const w = k.dl + past[0];
            const h = k.dw + past[1];
            var rects: std.ArrayList(Rect) = .empty;
            if (k.kind == .well) {
                try rects.append(a, .{ "nwell", 0, 0, w, h });
            } else {
                try rects.append(a, .{ "comp", 0, 0, w, h });
                try rects.append(a, .{ if (k.kind == .n) "nplus" else "pplus", -100, -100, w + 100, h + 100 });
            }
            if (k.kind == .p) try rects.append(a, .{ "nwell", -900, -900, w + 900, h + 900 });
            if (k.high) try rects.append(a, .{ "dualgate", -1000, -1000, w + 1000, h + 1000 });
            try rects.append(a, .{ if (k.kind == .well) "well_diode_mk" else "diode_mk", -1000, -1000, w + 1000, h + 1000 });
            if (column < 3) try rects.append(a, .{ "esd_mk", -1000, -1000, w + 1000, h + 1000 });
            for (rects.items) |r| {
                const pair = d.layers.streamOf(d.layers.id(&strings, r[0]).?);
                try boxes.append(a, .{ pair[0], pair[1], .{ r[1] + x, r[2] + y, r[3] + x, r[4] + y } });
            }
        }
    }
    const r = try drc(a, boxes.items);
    var found: std.array_hash_map.String(void) = .empty;
    const v = &r.outputs.violations;
    for (v.rule.items, v.at.items) |rule, at| {
        const id = std.mem.cutPrefix(u8, r.loaded.strings.resolve(rule), "G.ESD.") orelse continue;
        const cell = [2]i64{ @divFloor(at.x + 5000, pitch), @divFloor(at.y + 5000, pitch) };
        try found.put(a, try std.fmt.allocPrint(a, "{s} {} {}", .{ id, cell[0], cell[1] }), {});
    }
    for (kinds, 0..) |k, row| {
        const junction, const finger = std.mem.cutScalar(u8, k.row, ' ').?;
        try testing.expect(found.contains(try std.fmt.allocPrint(a, "{s} 1 {}", .{ junction, row })));
        try testing.expect(found.contains(try std.fmt.allocPrint(a, "{s} 2 {}", .{ finger, row })));
    }
    try testing.expectEqual(2 * kinds.len, found.count());
}

test "the ESD rows the manual only recommends are off in the shipped deck" {
    // Oracle: the manual's marks: `G.`, `G_` and `**` are guidelines, and
    // the rows named in the shipped deck carry none of them.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const d = try ingest.deck.parseDeck(a, a, gpurify.pdks.gf180mcu, try .init(1000), &strings, &diag);
    var rows: u32 = 0;
    for (d.rules.spec) |s| {
        const id = strings.resolve(s.id);
        try testing.expect(!std.mem.startsWith(u8, id, "G.") and !std.mem.startsWith(u8, id, "G_"));
        rows += @intFromBool(isEsd(id));
    }
    // Per table: .1, .1.tap, .4b, .4c, .5b, .6b, .6c, .7, .7a, .8b, .8c, .11,
    // .12, .13a, .13b, CO.7 and CO.7a; LVESD's four .p rows, .3a and .3b.
    try testing.expectEqual(3 * 17 + 4 + 2, rows);
}
