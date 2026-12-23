//! The multi-corner parasitic database (P40): a run with process corners
//! written as GPDB (export/gpdb.zig) and read back (extract/gpdb.zig). The
//! layout: a met1 wire W joined by a via to a met2 wire, beside a met1
//! wire Q; a hot corner, a corner that widens met1, and a sensitivity end.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const gpa = testing.allocator;
const ex = @import("gpurify").@"export";

const deck =
    \\grid 1nm
    \\extraction rcc coupling_halo 10
    \\layer met1 = gds(1, 0)
    \\layer via1 = gds(2, 0)
    \\layer met2 = gds(3, 0)
    \\connect conductors [met1, met2]
    \\connect touch_within_layer
    \\connect via via1 [met1, met2]
    \\connect label met1 names met1
    \\temperature 25C nominal 25C
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um tc1 3e-3/K tc2 1e-6/K2
    \\pex via1 thickness 100nm height 1100nm sheet 2ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um tc1 0/K tc2 0/K2
    \\pex met2 thickness 100nm height 2000nm sheet 0.05ohm dielectric 3.9 area_cap 20aF/um2 fringe_cap 30aF/um tc1 3e-3/K tc2 1e-6/K2
    \\corner hot temperature 125C
    \\corner wide bias met1 20nm
    \\
;

// ---- private ----

fn run(a: Allocator) !gpurify.Run {
    var f: harness.Fixture = .init("pex_gpdb", &.{"PEX-006"}, deck, .{ .pex = true });
    var l: harness.Layout = .{};
    try l.rect(a, "met1", 0, 0, 6000, 200);
    try l.rect(a, "via1", 5800, 0, 6000, 200);
    try l.rect(a, "met2", 5800, 0, 12000, 200);
    try l.rect(a, "met1", 0, -800, 12000, -600);
    try l.label(a, "met1", 100, 100, "W");
    try l.label(a, "met1", 100, -700, "Q");
    f.layout = l;
    const r = try harness.run(a, &f);
    switch (r.summary.pex) {
        .ran => return r,
        .refused => |why| std.debug.print("pex refused: {s}\n", .{why}),
        else => {},
    }
    return error.TestUnexpectedResult;
}

fn expectSameBytes(want: *const ParasiticNetwork, got: *const ParasiticNetwork) !void {
    inline for (@typeInfo(ParasiticNetwork).@"struct".field_names) |f|
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(@field(want, f).items), std.mem.sliceAsBytes(@field(got, f).items));
}

// ---- tests ----

test "a GPDB file reads back every corner's network byte for byte, with its name and temperature" {
    // Oracle: round trip: the nominal and both corners written, then read
    // by the independent reader, give byte-equal columns, the names and
    // temperatures as stated (298.15 K nominal, 398.15 K hot, the wide
    // corner at the operating 298.15 K), and the nets' labels. The corners
    // differ from the nominal (so a reader that returned one network for
    // all would fail). Planted fault: the writer emitting `node_layer`
    // as u32 (red: the reader runs past its counts and refuses).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try run(a);
    const o = &r.outputs;
    try testing.expectEqual(2, o.corners.items.len);
    const net_name = try a.alloc(?[]const u8, r.extracted.nets.netCount());
    for (net_name, 0..) |*name, n| name.* = if (r.extracted.ports.nameOf(@fromBackingInt(@intCast(n)))) |id| r.loaded.strings.resolve(id) else null;
    var entries: std.ArrayList(ex.gpdb.Entry) = .empty;
    try entries.append(a, .{ .name = "nominal", .temperature_k = r.loaded.deck.deck.temperature.?.raw, .network = &o.parasitics.? });
    for (o.corners.items) |*c| try entries.append(a, .{ .name = r.loaded.strings.resolve(c.name), .temperature_k = c.temperature_k, .network = &c.network });
    var out: std.Io.Writer.Allocating = .init(a);
    try ex.gpdb.write(&out.writer, net_name, entries.items, &.{});
    var db: extract.gpdb.Database = .{};
    var diag: extract.gpdb.Diagnostic = .{};
    extract.gpdb.readInto(a, out.written(), &db, &diag) catch |e| {
        std.debug.print("at {d}: {s}\n", .{ diag.at, diag.what });
        return e;
    };
    try testing.expectEqual(entries.items.len, db.network.items.len);
    for (entries.items, db.name.items, db.temperature_k.items, db.network.items) |e, name, t, *n| {
        try testing.expectEqualStrings(e.name, name);
        try testing.expectEqual(e.temperature_k, t);
        try expectSameBytes(e.network, n);
    }
    try testing.expectEqualStrings("nominal", db.name.items[0]);
    try testing.expectApproxEqAbs(298.15, db.temperature_k.items[0].?, 1e-9);
    try testing.expectApproxEqAbs(398.15, db.temperature_k.items[1].?, 1e-9);
    for (net_name, db.net_name.items) |want, got| try testing.expectEqualStrings(want orelse "", got);
    try testing.expect(!std.mem.eql(f64, o.parasitics.?.value.items, o.corners.items[0].network.value.items));
}
