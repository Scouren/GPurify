//! The cross-reference databases and the `--xref` query (catalog LVS-083,
//! gap report L32): the `.lvsdb` and `.l2n` written from a run read back
//! as the run's own tables, the query's answers are the run's pairing,
//! and a moved layout or a renamed net moves the answers with it. The
//! design is the three-cell one the LVS report page shows
//! (../lvs_report.zig): X1's pmos drawn twice as wide as its schematic.
//!
//! Contents:
//! - `pub fn written(arena, run, lvsdb) ![]const u8`: a run's database text
//! - tests: the round trip, the query against the run, the two
//!   metamorphic relations, a database naming a row it does not hold, an
//!   id at and one past each circuit's last row, an early run's database

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const xref = gpurify.xref;
const query = xref.query;
const Db = xref.read.Db;
const harness = @import("../harness.zig");
const circuit = @import("../lvs_circuit.zig");
const report = @import("../lvs_report.zig");
const three_cell = report.three_cell;

/// `run`'s `.lvsdb` (`lvsdb`) or `.l2n` text.
pub fn written(arena: Allocator, run: *const gpurify.Run, lvsdb: bool) ![]const u8 {
    var bytes: std.Io.Writer.Allocating = .init(arena);
    const in: xref.write.Input = .{ .loaded = &run.loaded, .extracted = &run.extracted, .report = &run.outputs.lvs_report.? };
    if (lvsdb) try xref.write.writeLvsdb(&bytes.writer, arena, in) else try xref.write.writeL2n(&bytes.writer, arena, in);
    return bytes.written();
}

// ---- private ----

/// The three-cell run, its layout moved by `(dx, dy)` and net `en`
/// renamed `rename` on both sides.
fn threeCell(arena: Allocator, dx: i64, dy: i64, rename: ?[]const u8) !gpurify.Run {
    const drawn = try three_cell.layout(arena, 2000, null);
    var layout = try drawn.transformed(arena, harness.Symmetry.identity, dx, dy);
    var reference = try three_cell.hierarchical(arena, 1000);
    if (rename) |name| {
        for (layout.labels.items) |*l| if (std.mem.eql(u8, l.text, "en")) {
            l.text = name;
        };
        const top = try std.fmt.allocPrint(arena, "vdd {s}\n", .{name});
        const x3 = try std.fmt.allocPrint(arena, "X3 {s} ", .{name});
        reference = try std.mem.replaceOwned(u8, arena, try std.mem.replaceOwned(u8, arena, reference, "vdd en\n", top), "X3 en ", x3);
    }
    return report.runReport(arena, circuit.mos_deck, &layout, reference, .full);
}

/// The answers to `nets`, as lines.
fn answers(arena: Allocator, db: *const Db, nets: []const []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    try testing.expectEqual(@as(u32, 0), try query.writeText(&out.writer, db, .{ .nets = nets }));
    return out.written();
}

fn contains(outer: [4]i64, inner: [4]i64) bool {
    return outer[0] <= inner[0] and outer[1] <= inner[1] and inner[2] <= outer[2] and inner[3] <= outer[3];
}

// ---- tests ----

test "the .lvsdb and .l2n read back as the run's nets, shapes, devices and pairs" {
    // Oracle: round trip against the run's own tables, which the reader
    // never sees: each extracted net's label and polygons (layer and
    // points), each device's marker corner (and its box inside the
    // marker), the reference graph's names, and the pairing row by row;
    // every reference row is in exactly one pair; a pin pair joins the
    // nets its nets' pair joins. Spec examples: KLayout's pin numbering
    // (below); X1's pmos
    // mismatches, X2's matches.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var run = try threeCell(arena, 0, 0, null);
    _ = &run;
    const r = &run.outputs.lvs_report.?;
    const p = &r.pairs;
    const ex = &run.extracted;
    const store = &run.loaded.store;
    const strings = &run.loaded.strings;
    const text = try written(arena, &run, true);
    const db = try xref.read.read(arena, text);
    const l2n = try xref.read.read(arena, try written(arena, &run, false));
    try testing.expect(db.lvsdb and !l2n.lvsdb);
    // KLayout numbers a circuit's pins from 0 in the cross-reference (its
    // reader refuses `pin(() 2 ..)` on a circuit of two pins: "Not a valid
    // pin ID: 2"), nets and devices from 1.
    const pins = ex.ports.by_name.items.len;
    try testing.expect(std.mem.indexOf(u8, text, "\n   pin(0 0 ") != null);
    try testing.expect(std.mem.indexOf(u8, text, try std.fmt.allocPrint(arena, "\n   pin({d} ", .{pins})) == null);
    try testing.expect(std.mem.indexOf(u8, text, "\n   net(1 ") != null and std.mem.indexOf(u8, text, "\n   net(0 ") == null);
    try testing.expectEqual(@as(f64, 1000), db.dbu_per_um);
    for ([_]*const Db{ &db, &l2n }) |d| {
        try testing.expectEqual(ex.nets.netCount(), d.layout.net_name.len);
        for (0..ex.nets.netCount()) |n| {
            const net: @TypeOf(ex.ports.by_name_net.items[0]) = @fromBackingInt(@as(u32, @intCast(n)));
            const label = if (ex.ports.nameOf(net)) |s| strings.resolve(s) else "";
            try testing.expectEqualStrings(label, d.layout.net_name[n]);
            const polys = ex.nets.polysOf(net);
            const range = d.layout.shapesOf(@intCast(n));
            try testing.expectEqual(polys.len, range[1] - range[0]);
            for (polys, range[0]..) |poly, s| {
                const ring = store.polyVerts(poly);
                const layer = strings.resolve(run.loaded.deck.deck.layers.name(store.polyLayer(poly)));
                try testing.expectEqualStrings(layer, d.layer[d.layout.shape_layer[s]]);
                const lo = d.layout.point_start[s];
                const hi = d.layout.point_start[s + 1];
                try testing.expectEqualSlices(i64, ring.xs, d.layout.x[lo..hi]);
                try testing.expectEqualSlices(i64, ring.ys, d.layout.y[lo..hi]);
            }
        }
        try testing.expectEqual(ex.devices.len(), d.layout.device_at.len);
        for (0..ex.devices.len()) |k| {
            const marker = store.polyBbox(ex.devices.marker.items[k]);
            try testing.expectEqual([2]i64{ marker.xlo, marker.ylo }, d.layout.device_at[k]);
            try testing.expect(contains(.{ marker.xlo, marker.ylo, marker.xhi, marker.yhi }, d.layout.device_box[k].?));
        }
    }
    const g = &r.reference_graph;
    try testing.expectEqual(g.netCount(), db.reference.net_name.len);
    for (g.net_name.items, db.reference.net_name) |want, got| try testing.expectEqualStrings(if (want) |s| strings.resolve(s) else "", got);
    try testing.expectEqualDeep(r.reference_device_name, db.reference.device_name);

    // The pairs, row by row, each reference row once.
    const PairSet = struct { pairs: *const xref.read.Pairs, layout_mate: []const u32, layout_status: []const gpurify.lvs_result.pairs.Status, reference_rows: usize };
    const sets = [_]PairSet{
        .{ .pairs = &db.nets, .layout_mate = p.layout_net_mate, .layout_status = p.layout_net_status, .reference_rows = g.netCount() },
        .{ .pairs = &db.devices, .layout_mate = p.layout_device_mate, .layout_status = p.layout_device_status, .reference_rows = g.deviceCount() },
    };
    for (sets) |set| {
        const seen = try arena.alloc(u32, set.reference_rows);
        @memset(seen, 0);
        for (set.layout_mate, set.layout_status, 0..) |mate, status, row| {
            const at = std.mem.indexOfScalar(u32, set.pairs.layout, @intCast(row)).?;
            try testing.expectEqual(mate, set.pairs.reference[at]);
            try testing.expectEqualStrings(xref.write.statusName(status), @tagName(set.pairs.status[at]));
        }
        for (set.pairs.reference) |b| if (b != xref.sexpr.none) {
            seen[b] += 1;
        };
        for (seen) |n| try testing.expectEqual(@as(u32, 1), n);
    }
    // Pins: each pair within its circuit's pins (KLayout numbers them from
    // 0), joining the nets the net pairs join; every pin listed.
    try testing.expectEqual(ex.ports.by_name.items.len, db.layout.pin_net.len);
    try testing.expectEqual(g.port_net.items.len, db.reference.pin_net.len);
    for (db.pins.layout, db.pins.reference) |a, b| {
        try testing.expect(a < db.layout.pin_net.len and b < db.reference.pin_net.len);
        try testing.expectEqual(db.reference.pin_net[b], query.netPair(&db, db.layout.pin_net[a])[0]);
    }
    try testing.expectEqual(db.layout.pin_net.len, db.pins.layout.len);
    try testing.expectEqual(xref.read.XStatus.mismatch, query.devicePair(&db, query.referenceDevice(&db, "X1.M1").?)[1]);
    try testing.expectEqual(xref.read.XStatus.match, query.devicePair(&db, query.referenceDevice(&db, "X2.M1").?)[1]);
    try testing.expectEqual(xref.read.XStatus.nomatch, db.circuit_status);
}

test "each query answer is the run's own pairing" {
    // Oracle: the run's in-memory pairing (`Pairs`) and extraction, read
    // directly: per top net label, the reference graph's name of its mate
    // and its status; per schematic device, its mate's marker corner.
    // Spec example: net a is the schematic's a, and matches.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var run = try threeCell(arena, 0, 0, null);
    _ = &run;
    const r = &run.outputs.lvs_report.?;
    const strings = &run.loaded.strings;
    const ex = &run.extracted;
    const db = try xref.read.read(arena, try written(arena, &run, true));
    var rows: [8]u32 = undefined;
    for (three_cell.top_names) |name| {
        const nets = ex.ports.netsOf(strings.get(name).?);
        const found = query.layoutNets(&db, name, &rows);
        try testing.expectEqual(nets.len, found.len);
        for (nets, found) |net, row| {
            const e = @backingInt(net);
            try testing.expectEqual(e, row);
            const mate, const status = query.netPair(&db, row);
            try testing.expectEqual(r.pairs.layout_net_mate[e], mate);
            try testing.expectEqualStrings(strings.resolve(r.reference_graph.net_name.items[mate].?), db.reference.net_name[mate]);
            try testing.expectEqualStrings(xref.write.statusName(r.pairs.layout_net_status[e]), @tagName(status));
        }
    }
    for (r.reference_device_name, 0..) |name, k| {
        const mate, _ = query.devicePair(&db, query.referenceDevice(&db, name).?);
        try testing.expectEqual(r.pairs.reference_device_mate[k], mate);
        const marker = run.loaded.store.polyBbox(ex.devices.marker.items[mate]);
        try testing.expectEqual([2]i64{ marker.xlo, marker.ylo }, db.layout.device_at[mate]);
    }
    var text: std.Io.Writer.Allocating = .init(arena);
    try testing.expectEqual(@as(u32, 1), try query.writeText(&text.writer, &db, .{ .nets = &.{ "a", "nowhere" } }));
    try testing.expectEqualStrings("net a: schematic net a (match)\nnet nowhere: no layout net of that name\n", text.written());
}

test "a moved layout moves every device answer, and a renamed net renames its answer" {
    // Oracle: metamorphic. The layout moved by (1.5, -3) um: every device
    // answer's place and box move by exactly that, every net answer is
    // unchanged. Net en renamed gate_en on both sides: asking gate_en
    // gives what asking en gave, with the new name; en is no longer held.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var base = try threeCell(arena, 0, 0, null);
    var moved = try threeCell(arena, 1500, -3000, null);
    var renamed = try threeCell(arena, 0, 0, "gate_en");
    _ = .{ &base, &moved, &renamed };
    const a = try xref.read.read(arena, try written(arena, &base, true));
    const b = try xref.read.read(arena, try written(arena, &moved, true));
    const c = try xref.read.read(arena, try written(arena, &renamed, true));
    try testing.expectEqualStrings(try answers(arena, &a, &three_cell.top_names), try answers(arena, &b, &three_cell.top_names));
    try testing.expectEqualDeep(a.reference.device_name, b.reference.device_name);
    for (0..a.reference.device_name.len) |k| {
        const ma, const sa = query.devicePair(&a, @intCast(k));
        const mb, const sb = query.devicePair(&b, @intCast(k));
        try testing.expectEqual(sa, sb);
        const pa = a.layout.device_at[ma];
        try testing.expectEqual([2]i64{ pa[0] + 1500, pa[1] - 3000 }, b.layout.device_at[mb]);
        const ba = a.layout.device_box[ma].?;
        try testing.expectEqual([4]i64{ ba[0] + 1500, ba[1] - 3000, ba[2] + 1500, ba[3] - 3000 }, b.layout.device_box[mb].?);
    }
    const before = try answers(arena, &a, &.{"en"});
    try testing.expectEqualStrings(try std.mem.replaceOwned(u8, arena, before, "en", "gate_en"), try answers(arena, &c, &.{"gate_en"}));
    var text: std.Io.Writer.Allocating = .init(arena);
    try testing.expectEqual(@as(u32, 1), try query.writeText(&text.writer, &c, .{ .nets = &.{"en"} }));
}

test "a database naming a row it does not hold is refused, never read" {
    // Oracle: the format's own constraint (KLayout's reader refuses the
    // same: "Not a valid pin ID"): every id in a pair and every pin's net
    // names a row its circuit holds. The run's own file, one id changed.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var run = try threeCell(arena, 0, 0, null);
    _ = &run;
    const text = try written(arena, &run, true);
    const edits = [_][2][]const u8{
        .{ "\n   net(1 ", "\n   net(99 " },
        .{ "\n   pin(0 0 ", "\n   pin(0 99 " },
        .{ "\n   device(1 ", "\n   device(0 " },
        .{ "  pin(1 name(", "  pin(0 name(" },
        .{ " match)\n", " fine)\n" },
    };
    for (edits) |e| {
        try testing.expect(std.mem.indexOf(u8, text, e[0]) != null);
        const broken = try std.mem.replaceOwned(u8, arena, text, e[0], e[1]);
        try testing.expectError(error.Malformed, xref.read.read(arena, broken));
    }
    _ = try xref.read.read(arena, text);
}

test "an early run's database holds no black box in either netlist" {
    // Oracle: the early comparison's own definition (catalog LVS-082):
    // every placed reference cell is a black box, so the reference keeps
    // only the top's own devices, of which the three-cell TOP has none. The
    // layout is drawn flat (no cell to box), so its five devices stay, and
    // with nothing to pair with each is nomatch.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const layout = try three_cell.layout(arena, 2000, null);
    var run = try report.runReport(arena, circuit.mos_deck, &layout, try three_cell.hierarchical(arena, 1000), .early);
    _ = &run;
    const db = try xref.read.read(arena, try written(arena, &run, true));
    try testing.expectEqual(@as(usize, 5), db.layout.device_name.len);
    try testing.expectEqual(@as(usize, 0), db.reference.device_name.len);
    try testing.expectEqual(@as(usize, 5), db.devices.status.len);
    for (db.devices.status, db.devices.reference) |s, b| {
        try testing.expectEqual(xref.read.XStatus.nomatch, s);
        try testing.expectEqual(xref.sexpr.none, b);
    }
}

test "an id one past a circuit's last row is refused on either side; the last row is read" {
    // Oracle: the format's own bound, at its edge: a circuit of n nets
    // (devices) holds ids 1 to n, of n pins 0 to n-1 in the cross-reference
    // (KLayout's numbering, LVS-083). Each case appends one entry naming the
    // last row (read) and one naming the row past it (refused), on the
    // layout side and on the reference side, for nets, devices and pins,
    // and a layout pin on the net past the last. Every case is tried and
    // the ones read wrongly are listed, so one run shows each side.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var run = try threeCell(arena, 0, 0, null);
    _ = &run;
    const ex = &run.extracted;
    const g = &run.outputs.lvs_report.?.reference_graph;
    const text = try written(arena, &run, true);
    const nets = [2]u32{ ex.nets.netCount(), g.netCount() };
    const devices = [2]u32{ ex.devices.len(), g.deviceCount() };
    const pins = [2]u32{ @intCast(ex.ports.by_name.items.len), @intCast(g.port_net.items.len) };
    // The id naming row `row` of a table numbered from `base`.
    const Case = struct { name: []const u8, what: []const u8, side: u1, base: u32, rows: u32 };
    const cases = [_]Case{
        .{ .name = "layout net", .what = "net", .side = 0, .base = 1, .rows = nets[0] },
        .{ .name = "reference net", .what = "net", .side = 1, .base = 1, .rows = nets[1] },
        .{ .name = "layout device", .what = "device", .side = 0, .base = 1, .rows = devices[0] },
        .{ .name = "reference device", .what = "device", .side = 1, .base = 1, .rows = devices[1] },
        .{ .name = "layout pin", .what = "pin", .side = 0, .base = 0, .rows = pins[0] },
        .{ .name = "reference pin", .what = "pin", .side = 1, .base = 0, .rows = pins[1] },
    };
    const end = std.mem.lastIndexOf(u8, text, "  )\n )\n)\n").?;
    var wrong: std.ArrayList([]const u8) = .empty;
    for (cases) |c| for ([_]u32{ c.rows - 1, c.rows }) |row| {
        const id = row + c.base;
        const other: u32 = if (std.mem.eql(u8, c.what, "pin")) 0 else 1;
        const pair = if (c.side == 0) [2]u32{ id, other } else [2]u32{ other, id };
        const line = try std.fmt.allocPrint(arena, "   {s}({d} {d} match)\n", .{ c.what, pair[0], pair[1] });
        const edited = try std.mem.concat(arena, u8, &.{ text[0..end], line, text[end..] });
        const refused = if (xref.read.read(arena, edited)) |_| false else |e| e == error.Malformed;
        if (refused != (row == c.rows)) try wrong.append(arena, try std.fmt.allocPrint(arena, "{s} row {d} of {d}: {s}", .{ c.name, row, c.rows, if (refused) "refused" else "read" }));
    };
    // A layout pin on the last net, and on the net past it.
    const first_pin = std.mem.indexOf(u8, text, "\n  pin(").? + 1;
    for ([_]u32{ nets[0], nets[0] + 1 }) |id| {
        const line = try std.fmt.allocPrint(arena, "  pin({d} name('edge'))\n", .{id});
        const edited = try std.mem.concat(arena, u8, &.{ text[0..first_pin], line, text[first_pin..] });
        const refused = if (xref.read.read(arena, edited)) |_| false else |e| e == error.Malformed;
        if (refused != (id > nets[0])) try wrong.append(arena, try std.fmt.allocPrint(arena, "layout pin on net {d} of {d}: {s}", .{ id, nets[0], if (refused) "refused" else "read" }));
    }
    for (wrong.items) |w| std.debug.print("{s}\n", .{w});
    try testing.expectEqual(@as(usize, 0), wrong.items.len);
}
