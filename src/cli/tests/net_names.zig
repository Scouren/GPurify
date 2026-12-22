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

/// A file's net names, sorted: `*D_NET`'s, `*R_NET`'s or `*|NET`'s, each unescaped, or
/// the nets of a SPICE file's `R` and `C` cards.
fn namesOf(arena: Allocator, format: []const u8, text: []const u8) ![]const []const u8 {
    var set: std.StringArrayHashMapUnmanaged(void) = .empty;
    const spice = std.mem.eql(u8, format, "spice");
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const head = words.next().?;
        if (!spice) {
            if (std.mem.eql(u8, head, "*D_NET") or std.mem.eql(u8, head, "*R_NET") or std.mem.eql(u8, head, "*|NET")) try set.put(arena, try std.mem.replaceOwned(u8, arena, words.next().?, "\\", ""), {});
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

/// Each device terminal of a SPEF or DSPF file on a net with no port of its
/// name, `<net> <device>:<pin> <node>`, sorted: SPEF's zero ohm ties,
/// DSPF's `*|I` cards.
fn tiesOf(arena: Allocator, format: []const u8, text: []const u8) ![]const []const u8 {
    const spef = std.mem.eql(u8, format, "spef");
    var all: std.ArrayList([]const u8) = .empty;
    var net: []const u8 = "";
    var first: usize = 0;
    var port = false;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var word: [5][]const u8 = @splat("");
        var count: usize = 0;
        var words = std.mem.tokenizeAny(u8, line, " ()");
        while (words.next()) |w| : (count += 1) if (count < word.len) {
            word[count] = w;
        };
        if (std.mem.eql(u8, word[0], "*D_NET") or std.mem.eql(u8, word[0], "*|NET")) {
            if (port) all.shrinkRetainingCapacity(first);
            net = word[1];
            first = all.items.len;
            port = false;
        }
        if (std.mem.eql(u8, word[0], "*P") or std.mem.eql(u8, word[0], "*|P")) port = true;
        if (spef and count == 4 and (std.mem.eql(u8, word[3], "0") or std.mem.eql(u8, word[3], "0:0:0"))) try all.append(arena, try std.fmt.allocPrint(arena, "{s} {s} {s}", .{ net, word[1], word[2] }));
        if (std.mem.eql(u8, word[0], "*|I")) try all.append(arena, try std.fmt.allocPrint(arena, "{s} {s}:{s} {s}", .{ net, word[2], word[3], word[1] }));
    }
    if (port) all.shrinkRetainingCapacity(first);
    std.mem.sort([]const u8, all.items, {}, lessThan);
    return all.items;
}

/// SPEF and DSPF hold the same elements between the same nets, SPICE names
/// the same nets, no SPEF net has an empty `*CONN`, the same nets have a
/// port, and each device terminal DSPF lists on the others is in SPEF's
/// `*CONN` and tied to the same node.
fn expectAlike(arena: Allocator, files: [3][]const u8) !void {
    try testing.expectEqualDeep(try portsOf(arena, "*|P", files[1]), try portsOf(arena, "*P", files[0]));
    const ties = try tiesOf(arena, "spef", files[0]);
    try testing.expectEqualDeep(try tiesOf(arena, "dspf", files[1]), ties);
    try testing.expectEqual(ties.len, std.mem.count(u8, files[0], "\n*I "));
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

/// The names on a file's port lines, which open with `head`, sorted.
fn portsOf(arena: Allocator, head: []const u8, text: []const u8) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " ()");
        if (std.mem.eql(u8, words.next().?, head)) try all.append(arena, words.next().?);
    }
    std.mem.sort([]const u8, all.items, {}, lessThan);
    return all.items;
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

/// sky130's NAND2 for a matched run: `sky130.deck` and `nand.spice` into
/// `dir`, the netlist's sizes as the numbers they are to a simulator
/// (`650000u` there is 0.65 um, which GPurify reads as 0.65 m) and `from`
/// replaced by `to`; the
/// command, its format to follow.
fn nand(arena: Allocator, dir: std.Io.Dir, from: []const u8, to: []const u8) ![]const []const u8 {
    const cell = try std.fmt.allocPrint(arena, "{s}/tests/fixtures/pdk_cells/sky130/sky130_fd_sc_hd__nand2_1", .{paths.root});
    const cwd = std.Io.Dir.cwd();
    try dir.writeFile(testing.io, .{ .sub_path = "sky130.deck", .data = try cwd.readFileAlloc(testing.io, try std.fmt.allocPrint(arena, "{s}/pdks/sky130.deck", .{paths.root}), arena, .unlimited) });
    var reference = try cwd.readFileAlloc(testing.io, try std.mem.concat(arena, u8, &.{ cell, ".spice" }), arena, .unlimited);
    try testing.expect(std.mem.find(u8, reference, from) != null);
    for ([_][2][]const u8{ .{ "=1e+06u", "=1" }, .{ "=650000u", "=0.65" }, .{ "=150000u", "=0.15" }, .{ from, to } }) |edit| if (edit[0].len > 0) {
        reference = try std.mem.replaceOwned(u8, arena, reference, edit[0], edit[1]);
    };
    try dir.writeFile(testing.io, .{ .sub_path = "nand.spice", .data = reference });
    return arena.dupe([]const u8, &.{ "all", try std.mem.concat(arena, u8, &.{ cell, ".gds" }), "--deck", "sky130.deck", "--reference", "nand.spice", "--format" });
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

test "real cells: SPEF, DSPF and SPICE name the same nets" {
    // Oracle: the DSPF and SPICE files, which already named every net, with
    // DSPF's ports and device terminals. The PDKs' cells carry no label on
    // their inner nets (and wells).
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
        try testing.expect(made(names) > 0);
        // The inverter has no inner net: its one unlabelled net is the well.
        if (std.mem.endsWith(u8, c[1], "inv_1.gds")) try testing.expectEqual(1, made(names));
    }
}

test "a matched reference names the nets, and the files name the reference" {
    // Oracle: the PDK's own netlist: the net between its two NMOS is
    // `a_113_47#`, on no label. It is no port: its pins are the two
    // transistors'. SPICE refuses that `#`, so SPEF and DSPF are compared.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const run = try nand(arena, tmp.dir, "", "");
    var both: [2][]const u8 = undefined;
    for (&both, formats[0..2]) |*file, format| {
        const ran = try main.runIn(arena, tmp.dir, try std.mem.concat(arena, []const u8, &.{ run, &.{format} }));
        file.* = ran[1];
        errdefer std.debug.print("{s}\n", .{ran[2]});
        try testing.expect(file.len > 0);
        try testing.expect(std.mem.find(u8, file.*, " reference nand.spice\n") != null);
    }
    const names = try namesOf(arena, "spef", both[0]);
    try testing.expectEqualDeep(try namesOf(arena, "dspf", both[1]), names);
    try testing.expect(std.sort.binarySearch([]const u8, names, @as([]const u8, "a_113_47#"), order) != null);
    const block = both[0][std.mem.find(u8, both[0], "*D_NET a_113_47\\#").?..];
    const conn = block[0..std.mem.find(u8, block, "*CAP").?];
    try testing.expectEqual(2, std.mem.count(u8, conn, "*I "));
    try testing.expectEqual(0, std.mem.count(u8, conn, "*P "));
}

test "a reference's pin on a net with no label is a port in SPEF and DSPF" {
    // Oracle: by hand: the PDK's netlist with the net between the two NMOS,
    // which no label is on, added to its pins.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const run = try nand(arena, tmp.dir, " VPWR Y\n", " VPWR Y a_113_47#\n");
    for ([_][]const u8{ "*P", "*|P" }, formats[0..2]) |head, format| {
        const ran = try main.runIn(arena, tmp.dir, try std.mem.concat(arena, []const u8, &.{ run, &.{format} }));
        const ports = try portsOf(arena, head, ran[1]);
        try testing.expect(std.sort.binarySearch([]const u8, ports, @as([]const u8, "a_113_47\\#"), order) != null);
    }
}

test "a reference that does not match names nothing, and SPEF does not state it" {
    // Oracle: by hand: the PDK's netlist with a gate moved to the other
    // input. The names are the layout's labels and numbers.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const run = try nand(arena, tmp.dir, "X2 VGND B", "X2 VGND A");
    const ran = try main.runIn(arena, tmp.dir, try std.mem.concat(arena, []const u8, &.{ run, &.{"spef"} }));
    try testing.expect(std.mem.find(u8, ran[1], "*D_NET A ") != null);
    try testing.expectEqual(null, std.mem.find(u8, ran[1], "// reference "));
    try testing.expect(try stated(ran[1]) > 0);
}

test "a hierarchical run's top net with no name of its own is no pin" {
    // Oracle: by hand: two top wires carry one label, so neither can have
    // it, and a third is labelled Z. The top's .subckt has the pin Z alone.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = deck });
    const cells = [_]gds.Structure{
        .{ .name = "C", .rects = &.{.{ 1, 0, .{ 0, 0, 1000, 200 } }} },
        .{
            .name = "TOP",
            .refs = &.{ .{ .cell = "C", .at = .{ 0, 0 } }, .{ .cell = "C", .at = .{ 0, 100000 } } },
            .rects = &.{ .{ 1, 0, .{ 0, 50000, 9000, 50200 } }, .{ 1, 0, .{ 0, 150000, 9000, 150200 } }, .{ 1, 0, .{ 0, 200000, 9000, 200200 } } },
            .texts = &.{ .{ 1, 0, 100, 50100, "A" }, .{ 1, 0, 100, 150100, "A" }, .{ 1, 0, 100, 200100, "Z" } },
        },
    };
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
    const ran = try main.runIn(arena, tmp.dir, &.{ "pex", "t.gds", "--deck", "t.deck", "--hierarchy", "hierarchical", "--format", "spice" });
    errdefer std.debug.print("{s}\n{s}\n", .{ ran[1], ran[2] });
    try testing.expectEqual(0, ran[0]);
    try testing.expect(std.mem.find(u8, ran[1], ".subckt TOP Z\n") != null);
}

test "one run's corner, triplet, sensitivity and reduced files name the nets alike" {
    // Oracle: the nominal file of the same layout and deck without the
    // corners, the sensitivity or the reduction, whose names the tests
    // above hold. NAND2 of gf180mcu has labelled ports, an inner net and a
    // well with none.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const layout = try std.fmt.allocPrint(arena, "{s}/tests/fixtures/pdk_cells/gf180mcu/gf180mcu_fd_sc_mcu7t5v0__nand2_1.gds", .{paths.root});
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, try std.fmt.allocPrint(arena, "{s}/pdks/gf180mcu.deck", .{paths.root}), arena, .unlimited);
    const plain = try written(arena, tmp.dir, &.{ "pex", layout, "--deck", "gf180mcu" });
    const names = try namesOf(arena, "spef", plain[0]);
    try testing.expect(made(names) > 0);

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "c.deck", .data = try std.mem.concat(arena, u8, &.{ text, "\ncorner wide bias metal1_con 40nm\ncorner thin bias metal1_con -40nm\nsensitivity metal1_con width step 20nm\n" }) });
    const ran = try main.runIn(arena, tmp.dir, &.{ "pex", layout, "--deck", "c.deck", "--format", "spef", "--triplet", "wide,nominal,thin", "-o", "o.spef" });
    errdefer std.debug.print("{s}\n", .{ran[2]});
    try testing.expectEqual(0, ran[0]);
    try testing.expectEqualDeep(names, try namesOf(arena, "spef", ran[1]));
    try testing.expect(std.mem.find(u8, ran[1], " 0:0:0\n") != null);
    for ([_][]const u8{ "o.spef.wide", "o.spef.thin", "o.spef.sensitivity.spef" }) |file| {
        errdefer std.debug.print("{s}\n", .{file});
        const spef = try tmp.dir.readFileAlloc(testing.io, file, arena, .unlimited);
        try testing.expectEqualDeep(names, try namesOf(arena, "spef", spef));
        try testing.expectEqual(made(names), try stated(spef));
    }

    const rc = try std.mem.replaceOwned(u8, arena, text, "extraction rcc coupling_halo 10", "extraction rc coupling_halo 10");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "r.deck", .data = try std.mem.concat(arena, u8, &.{ rc, "\npex_reduce pi\n" }) });
    const reduced = try main.runIn(arena, tmp.dir, &.{ "pex", layout, "--deck", "r.deck", "--format", "spef" });
    errdefer std.debug.print("{s}\n", .{reduced[2]});
    try testing.expectEqual(0, reduced[0]);
    try testing.expect(std.mem.find(u8, reduced[1], "*R_NET ") != null);
    try testing.expectEqualDeep(names, try namesOf(arena, "spef", reduced[1]));
}

test "a hierarchical run gives a net the number the flat run gives it" {
    // Oracle: the flat file of the same run (`-o`), whose net of a number
    // holds the capacitance the top's document states for that name: two
    // cells with a wire inside each, a long and a short unlabelled wire in
    // the top beside neither, each of its own capacitance.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = deck });
    const cells = [_]gds.Structure{
        .{ .name = "C", .rects = &.{.{ 1, 0, .{ 0, 0, 1000, 200 } }} },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "C", .at = .{ 0, 0 } }, .{ .cell = "C", .at = .{ 0, 100000 } } }, .rects = &.{ .{ 1, 0, .{ 0, 50000, 10000, 50200 } }, .{ 1, 0, .{ 0, 200000, 3000, 200200 } } } },
    };
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
    const ran = try main.runIn(arena, tmp.dir, &.{ "pex", "t.gds", "--deck", "t.deck", "--hierarchy", "hierarchical", "--format", "spef", "-o", "o.spef" });
    errdefer std.debug.print("{s}\n{s}\n", .{ ran[1], ran[2] });
    try testing.expectEqual(0, ran[0]);
    const flat = try tmp.dir.readFileAlloc(testing.io, "o.spef.flat", arena, .unlimited);
    const top = ran[1][std.mem.findLast(u8, ran[1], "*SPEF ").?..];
    try testing.expectEqual(4, (try namesOf(arena, "spef", flat)).len);
    try testing.expectEqual(2, (try namesOf(arena, "spef", top)).len);
    try testing.expectEqual(2, try stated(top));
    var lines = std.mem.tokenizeScalar(u8, top, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "*D_NET ")) try testing.expect(std.mem.find(u8, flat, try std.fmt.allocPrint(arena, "\n{s}\n", .{line})) != null);
    }
}

test "compare pairs a number only with the same device terminals, and names the pairs" {
    // Oracle: two GPurify files by hand, the second of a layout with one
    // more wire below, so its numbers are one up: `n1` is the wire on
    // M0:d in the first and the new one, on M9:g, in the second, `n2` the
    // old `n1`. No number pairs, though every value is alike. `n7` has a
    // port of its own name, so it is a label. The same numbers from
    // another tool are names, paired in silence.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const head = "*SPEF \"IEEE 1481-1999\"\n*PROGRAM \"gpurify\"\n*DELIMITER :\n*C_UNIT 1 FF\n*R_UNIT 1 OHM\n";
    const port = "*D_NET {s} 1\n*CONN\n*P {s} B\n*CAP\n1 {s} 1\n*END\n";
    const inner = "*D_NET {s} 1\n*CONN\n*I {s} B\n*CAP\n1 {s}:0 1\n*RES\n1 {s} {s}:0 0\n*END\n";
    const labels = try std.fmt.allocPrint(arena, port ++ port, .{ "A", "A", "A", "n7", "n7", "n7" });
    const wire = struct {
        fn of(a: Allocator, name: []const u8, pin: []const u8) ![]const u8 {
            return std.fmt.allocPrint(a, inner, .{ name, pin, name, pin, name });
        }
    }.of;
    const old = try std.mem.concat(arena, u8, &.{ head, labels, try wire(arena, "n1", "M0:d"), try wire(arena, "n2", "M1:s") });
    const new = try std.mem.concat(arena, u8, &.{ head, labels, try wire(arena, "n1", "M9:g"), try wire(arena, "n2", "M0:d"), try wire(arena, "n3", "M1:s") });
    const bare = try std.mem.concat(arena, u8, &.{ head, labels, "*D_NET n1 1\n*CAP\n1 n1:0 1\n*END\n*D_NET n2 1\n*CAP\n1 n2:0 1\n*END\n" });
    const relabelled = try std.mem.concat(arena, u8, &.{ head, "*D_NET A 1\n*CONN\n*P A B\n*CAP\n1 A 1\n*END\n*D_NET n7 1\n*CAP\n1 n7:0 1\n*END\n" });
    for ([_][2][]const u8{
        .{ "old.spef", old },
        .{ "new.spef", new },
        .{ "bare.spef", bare },
        .{ "only.spef", try std.mem.concat(arena, u8, &.{ head, labels }) },
        .{ "relabelled.spef", relabelled },
        .{ "old2.spef", try std.mem.replaceOwned(u8, arena, old, "gpurify", "other") },
        .{ "new2.spef", try std.mem.replaceOwned(u8, arena, new, "gpurify", "other") },
    }) |f| try tmp.dir.writeFile(testing.io, .{ .sub_path = f[0], .data = f[1] });
    const Case = struct { files: [2][]const u8, exit: u8, says: []const []const u8, never: []const []const u8 = &.{} };
    for ([_]Case{
        .{ .files = .{ "old.spef", "new.spef" }, .exit = 1, .says = &.{
            "nets: 2 in both, 2 in the reference only, 3 in the candidate only\n",
            "  only in the reference: n1 (another net of that number: device terminal M0:d is on it in the reference only)\n",
            "  only in the candidate: n1 (another net of that number: device terminal M0:d is on it in the reference only)\n",
            "  only in the reference: n2 (another net of that number: device terminal M0:d is on it in the candidate only)\n",
            "  only in the candidate: n3\n",
        }, .never = &.{"paired by number"} },
        .{ .files = .{ "old.spef", "old.spef" }, .exit = 0, .says = &.{ "  paired by number: n1, the same device terminals in both\n", "  paired by number: n2, the" }, .never = &.{ "paired by number: n7", "paired by number: A" } },
        .{ .files = .{ "old.spef", "bare.spef" }, .exit = 0, .says = &.{"  paired by number: n1, not checked: no device terminals to compare\n"} },
        .{ .files = .{ "only.spef", "relabelled.spef" }, .exit = 1, .says = &.{"  only in the candidate: n7 (a label in the reference, a number in the candidate)\n"} },
        .{ .files = .{ "old2.spef", "new2.spef" }, .exit = 1, .says = &.{"nets: 4 in both, 0 in the reference only, 1 in the candidate only\n"}, .never = &.{ "number", "(" } },
    }) |c| {
        const ran = try main.runIn(arena, tmp.dir, &.{ "compare", c.files[0], c.files[1] });
        errdefer std.debug.print("{s} {s}\n{s}{s}\n", .{ c.files[0], c.files[1], ran[1], ran[2] });
        for (c.says) |line| try testing.expect(std.mem.find(u8, ran[1], line) != null);
        for (c.never) |line| try testing.expectEqual(null, std.mem.find(u8, ran[1], line));
        try testing.expectEqual(c.exit, ran[0]);
    }
}

test "compare: one run's SPEF and DSPF pair every number by its device terminals" {
    // Oracle: metamorphic: two formats of one network differ by rounding
    // alone, so every net pairs, the inner net and the well by number with
    // the terminals each writer lists on its own, and the comparison passes.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const layout = try std.fmt.allocPrint(arena, "{s}/tests/fixtures/pdk_cells/gf180mcu/gf180mcu_fd_sc_mcu7t5v0__nand2_1.gds", .{paths.root});
    const files = try written(arena, tmp.dir, &.{ "pex", layout, "--deck", "gf180mcu" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.spef", .data = files[0] });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.dspf", .data = files[1] });
    const ran = try main.runIn(arena, tmp.dir, &.{ "compare", "a.spef", "a.dspf" });
    errdefer std.debug.print("{s}{s}\n", .{ ran[1], ran[2] });
    try testing.expectEqual(0, ran[0]);
    try testing.expectEqual(made(try namesOf(arena, "spef", files[0])), std.mem.count(u8, ran[1], ", the same device terminals in both\n"));
}
