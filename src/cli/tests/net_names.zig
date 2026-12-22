//! The names `pex` gives nets, alike in `--format spef`, `dspf` and
//! `spice`: a label, a matched reference's name, else `n<number>`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const gpurify = @import("gpurify");
const foreign = gpurify.foreign;
const gds = @import("testgen").gds;
const main = @import("../../main.zig");

const deck =
    \\grid 1nm
    \\extraction rcc coupling_halo 10
    \\layer met1 = gds(1, 0)
    \\connect conductors [met1]
    \\connect touch_within_layer
    \\connect label met1 names met1
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
    \\
;

const formats = [_][]const u8{ "spef", "dspf", "spice" };

/// What a file says between two nets (one, for a resistance or a
/// capacitance to ground), by kind and the names sorted.
const Sums = std.StringArrayHashMapUnmanaged(struct { value: f64 = 0, count: usize = 0 });

// ---- private ----

/// The three files of one run, each of which exited 0.
fn written(arena: Allocator, dir: std.Io.Dir, run: []const []const u8) ![3][]const u8 {
    var out: [3][]const u8 = undefined;
    for (formats, &out) |format, *text| {
        const ran = try main.runIn(arena, dir, try std.mem.concat(arena, []const u8, &.{ run, &.{ "--format", format } }));
        errdefer std.debug.print("{s} {s}: {s}\n", .{ run[1], format, ran[2] });
        try testing.expectEqual(0, ran[0]);
        text.* = ran[1];
    }
    return out;
}

/// A SPEF or DSPF file's elements summed (`Sums`), read by extract's own
/// readers. The zero ohm ties of SPEF's device pins are no elements.
fn sumsOf(arena: Allocator, format: []const u8, text: []const u8) !Sums {
    var read: foreign.Read = .empty;
    var diag: foreign.Diagnostic = .{};
    errdefer std.debug.print("{s} line {d}: {s}\n", .{ format, diag.line, diag.token });
    if (std.mem.eql(u8, format, "spef")) try foreign.readSpefInto(arena, text, &read, &diag) else try foreign.readDspfInto(arena, text, &read, &diag);
    var sums: Sums = .empty;
    const n = &read.network;
    for (n.kind.items, n.from.items, n.to.items, n.value.items) |kind, from, to, v| {
        if (kind == .resistance and v == 0) continue;
        const a = read.name(n.node_net.items[@backingInt(from)]);
        const b = if (to == .ground) "" else read.name(n.node_net.items[@backingInt(to)]);
        const low, const high = if (std.mem.order(u8, a, b) == .gt) .{ b, a } else .{ a, b };
        const got = try sums.getOrPutValue(arena, try std.fmt.allocPrint(arena, "{t} {s} {s}", .{ kind, low, high }), .{});
        got.value_ptr.value += v;
        got.value_ptr.count += 1;
    }
    return sums;
}

/// A file's net names, sorted: `*D_NET`'s or `*|NET`'s, each unescaped, or
/// the nets of a SPICE file's `R` and `C` cards.
fn namesOf(arena: Allocator, format: []const u8, text: []const u8) ![]const []const u8 {
    var set: std.StringArrayHashMapUnmanaged(void) = .empty;
    const spice = std.mem.eql(u8, format, "spice");
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const head = words.next().?;
        if (!spice) {
            if (std.mem.eql(u8, head, "*D_NET") or std.mem.eql(u8, head, "*|NET")) try set.put(arena, try std.mem.replaceOwned(u8, arena, words.next().?, "\\", ""), {});
            continue;
        }
        if (head.len < 2 or (head[0] != 'R' and head[0] != 'C') or !std.ascii.isDigit(head[1])) continue;
        for (0..2) |_| {
            const node = words.next().?;
            if (!std.mem.eql(u8, node, "0")) try set.put(arena, node[0 .. std.mem.findScalar(u8, node, '#') orelse node.len], {});
        }
    }
    std.mem.sort([]const u8, set.keys(), {}, lessThan);
    return set.keys();
}

/// SPEF and DSPF hold the same elements between the same nets, SPICE names
/// the same nets, and no SPEF net has an empty `*CONN`.
fn expectAlike(arena: Allocator, files: [3][]const u8) !void {
    const spef = try sumsOf(arena, "spef", files[0]);
    const dspf = try sumsOf(arena, "dspf", files[1]);
    try testing.expect(spef.count() > 0);
    try testing.expectEqual(dspf.count(), spef.count());
    for (dspf.keys(), dspf.values()) |key, want| {
        errdefer std.debug.print("{s}\n", .{key});
        const got = spef.get(key) orelse return error.TestExpectedEqual;
        try testing.expectEqual(want.count, got.count);
        try testing.expectApproxEqAbs(want.value, got.value, 1e-9 * @max(want.value, 1));
    }
    const names = try namesOf(arena, "spef", files[0]);
    try testing.expectEqualDeep(try namesOf(arena, "dspf", files[1]), names);
    try testing.expectEqual(null, std.mem.find(u8, files[0], "*CONN\n*CAP"));
}

/// The names of the form GPurify makes: `n`, digits, then only `_`.
fn made(names: []const []const u8) usize {
    var count: usize = 0;
    for (names) |name| {
        if (name.len < 2 or name[0] != 'n') continue;
        const rest = std.mem.trimEnd(u8, name[1..], "_");
        const all = for (rest) |c| {
            if (!std.ascii.isDigit(c)) break false;
        } else rest.len > 0;
        count += @intFromBool(all);
    }
    return count;
}

/// How many nets the SPEF header says GPurify named.
fn stated(spef: []const u8) !usize {
    const start = "// gpurify named ";
    const at = std.mem.find(u8, spef, start) orelse return 0;
    var words = std.mem.tokenizeScalar(u8, spef[at + start.len ..], ' ');
    return std.fmt.parseInt(usize, words.next().?, 10);
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

fn order(want: []const u8, item: []const u8) std.math.Order {
    return std.mem.order(u8, want, item);
}

// ---- tests ----

test "a net no label names is n<number> in every format, past a label that reads the same" {
    // Oracle: the rule by hand on two met1 wires, nets 0 (y = 0) and 1.
    // The labelled one reads the other's number, in either order and in
    // either case, so the other takes one `_`; unlabelled, each is its
    // number. SPEF's and DSPF's readers then give one network, and SPEF
    // counts the nets it named.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = deck });
    const Case = struct { texts: @FieldType(gds.Structure, "texts"), names: [2][]const u8, made: usize };
    for ([_]Case{
        .{ .texts = &.{.{ 1, 0, 100, 100, "n1" }}, .names = .{ "n1", "n1_" }, .made = 1 },
        .{ .texts = &.{.{ 1, 0, 100, 600, "n0" }}, .names = .{ "n0", "n0_" }, .made = 1 },
        .{ .texts = &.{.{ 1, 0, 100, 600, "N0" }}, .names = .{ "N0", "n0_" }, .made = 1 },
        .{ .texts = &.{.{ 1, 0, 100, 100, "n12" }}, .names = .{ "n1", "n12" }, .made = 1 },
        .{ .texts = &.{}, .names = .{ "n0", "n1" }, .made = 2 },
    }) |c| {
        errdefer std.debug.print("want {s} and {s}\n", .{ c.names[0], c.names[1] });
        const cell: gds.Structure = .{ .name = "TOP", .rects = &.{ .{ 1, 0, .{ 0, 0, 10000, 200 } }, .{ 1, 0, .{ 0, 500, 10000, 700 } } }, .texts = c.texts };
        var bytes: std.ArrayList(u8) = .empty;
        try gds.writeLibrary(arena, &.{cell}, &bytes);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
        const files = try written(arena, tmp.dir, &.{ "pex", "t.gds", "--deck", "t.deck" });
        try expectAlike(arena, files);
        for (formats, files) |format, text| try testing.expectEqualDeep(&c.names, try namesOf(arena, format, text));
        try testing.expectEqual(c.made, try stated(files[0]));
    }
}

test "real cells: SPEF, DSPF and SPICE name the same nets, with and without a reference" {
    // Oracle: the DSPF and SPICE files, which already named every net, and
    // the PDK's own netlist. The PDKs' cells carry no label on their inner
    // nets (and wells). With its reference, sky130's NAND calls the net
    // between its two NMOS what the netlist calls it, `a_113_47#`; SPICE
    // refuses that `#`, so only SPEF and DSPF are compared. An inner net is
    // no port: its pins are the two transistors'.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][2][]const u8{
        .{ "gf180mcu", "gf180mcu/gf180mcu_fd_sc_mcu7t5v0__nand2_1.gds" },
        .{ "gf180mcu", "gf180mcu/gf180mcu_fd_sc_mcu7t5v0__inv_1.gds" },
        .{ "ihp_sg13g2", "ihp_sg13g2/sg13g2_nand2_1.gds" },
        .{ "sky130", "sky130/sky130_fd_sc_hd__nand2_1.gds" },
    }) |c| {
        errdefer std.debug.print("{s}\n", .{c[1]});
        const layout = try std.fmt.allocPrint(arena, "{s}/tests/fixtures/pdk_cells/{s}", .{ paths.root, c[1] });
        const files = try written(arena, tmp.dir, &.{ "pex", layout, "--deck", c[0] });
        try expectAlike(arena, files);
        const names = try namesOf(arena, "spef", files[0]);
        for (try namesOf(arena, "spice", files[2])) |name| try testing.expect(std.sort.binarySearch([]const u8, names, name, order) != null);
        try testing.expectEqual(made(names), try stated(files[0]));
        if (!std.mem.endsWith(u8, c[1], "inv_1.gds")) try testing.expect(made(names) > 0);
    }

    const cell = try std.fmt.allocPrint(arena, "{s}/tests/fixtures/pdk_cells/sky130/sky130_fd_sc_hd__nand2_1", .{paths.root});
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, try std.fmt.allocPrint(arena, "{s}/pdks/sky130.deck", .{paths.root}), arena, .unlimited);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "sky130.deck", .data = text });
    // The netlist's sizes as the numbers they are to a simulator: `650000u`
    // there is 0.65 (um), which GPurify reads as 0.65 m.
    var reference = try std.Io.Dir.cwd().readFileAlloc(testing.io, try std.mem.concat(arena, u8, &.{ cell, ".spice" }), arena, .unlimited);
    for ([_][2][]const u8{ .{ "=1e+06u", "=1" }, .{ "=650000u", "=0.65" }, .{ "=150000u", "=0.15" } }) |size| reference = try std.mem.replaceOwned(u8, arena, reference, size[0], size[1]);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "nand.spice", .data = reference });
    var both: [2][]const u8 = undefined;
    for (&both, formats[0..2]) |*file, format| {
        const ran = try main.runIn(arena, tmp.dir, &.{ "all", try std.mem.concat(arena, u8, &.{ cell, ".gds" }), "--deck", "sky130.deck", "--reference", "nand.spice", "--format", format });
        file.* = ran[1];
        errdefer std.debug.print("{s}\n", .{ran[2]});
        try testing.expect(file.len > 0);
    }
    const names = try namesOf(arena, "spef", both[0]);
    try testing.expectEqualDeep(try namesOf(arena, "dspf", both[1]), names);
    try testing.expect(std.sort.binarySearch([]const u8, names, @as([]const u8, "a_113_47#"), order) != null);
    const block = both[0][std.mem.find(u8, both[0], "*D_NET a_113_47\\#").?..];
    const conn = block[0..std.mem.find(u8, block, "*CAP").?];
    try testing.expectEqual(2, std.mem.count(u8, conn, "*I "));
    try testing.expectEqual(0, std.mem.count(u8, conn, "*P "));
}
