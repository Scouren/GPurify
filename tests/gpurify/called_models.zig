//! The deck's `subckt` word on a `device` line (catalog PEX-017): a model
//! the simulator calls as a subcircuit is an `X` card in every netlist
//! GPurify writes, SPICE, DSPF, hierarchical, the ESD sub-networks and the
//! ERC simulator's bench, and the netlist reader takes the card back as
//! the device it is. Under ngspice on the PDK's own models:
//! ngspice/called_models.zig (comparison suite).
//!
//! Contents:
//! - `pub fn calling(a, text: []const u8, kind: []const u8) ![]const u8`: a deck with the word on every `device <kind>` line
//! - `pub fn bareCircuit(a, text: []const u8) ![]const u8`: a SPICE netlist without its parasitics

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const gpurify = @import("gpurify");
const extract = @import("extract");
const fixtures = @import("fixtures.zig");
const hier = @import("hier_pex/root.zig");
const esd = @import("esd_netlist.zig");
const erc = @import("erc_simulated.zig");
const gpa = testing.allocator;
const io = testing.io;
const ex = gpurify.@"export";

/// The corpus inverter's run, its netlist's circuit and its text.
const Written = struct { run: gpurify.Run, subckt: ex.subckt.Subckt, spice: []const u8, dspf: []const u8 };

/// How a netlist opens the line that counts its tied bulks.
const tied = "* bulk not in the deck's device line: tied to the source on ";

/// `text` with ` subckt` ending every `device <kind>` line that has none.
pub fn calling(a: Allocator, text: []const u8, kind: []const u8) ![]const u8 {
    const start = try std.fmt.allocPrint(a, "device {s} ", .{kind});
    var out: std.ArrayList(u8) = .empty;
    var added: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        try out.appendSlice(a, line);
        const device = std.mem.startsWith(u8, line, start);
        added += @intFromBool(device);
        if (device and !std.mem.endsWith(u8, line, " subckt")) try out.appendSlice(a, " subckt");
        if (lines.peek() != null) try out.append(a, '\n');
    }
    try testing.expect(added > 0);
    return out.items;
}

/// `text` with every `R`, `C`, `L` and `K` card gone and each node
/// `net#k` its net: the devices on their nets, as a schematic has them.
pub fn bareCircuit(a: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.findScalar(u8, "RCLK*", line[0]) != null) continue;
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        while (words.next()) |word| {
            try out.appendSlice(a, word[0 .. std.mem.findScalar(u8, word, '#') orelse word.len]);
            try out.append(a, if (words.peek() == null) '\n' else ' ');
        }
    }
    return out.items;
}

// ---- private ----

/// The corpus inverter (tests/fixtures/lvs) on `deck`, against `reference`.
fn inverter(a: Allocator, deck: []const u8, reference: ?[]const u8) !Written {
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    _ = try fixtures.ensure(gpa, root);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "layout.gds", .data = try root.readFileAlloc(io, "tests/fixtures/lvs/LVS_CLEAN_MATCH.gds", a, .unlimited) });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });
    if (reference) |text| try tmp.dir.writeFile(io, .{ .sub_path = "ref.spice", .data = text });
    const inputs: gpurify.Inputs = .{ .layout = "layout.gds", .deck = "t.deck", .reference = if (reference != null) &.{"ref.spice"} else &.{} };
    var diag: gpurify.RunDiagnostic = .{};
    var out: Written = .{ .run = try gpurify.run(gpa, a, io, tmp.dir, inputs, .{ .checks = .{ .lvs = reference != null, .pex = true } }, &.{}, &diag), .subckt = .{}, .spice = "", .dspf = "" };
    if (reference != null and out.run.outputs.lvs.?.verdict != .match) return out;
    var why: []const u8 = "";
    const network = &out.run.outputs.parasitics.?;
    try gpurify.subckt_build.buildInto(a, &out.run.loaded, &out.run.extracted, &out.run.outputs, "LVS_INV.gds", network, &out.subckt, &why);
    const head: ex.Header = .{ .tool_version = "test", .deck_path = "t.deck", .layout_path = "layout.gds" };
    var write: ex.Diagnostic = .{};
    var spice: std.Io.Writer.Allocating = .init(a);
    try ex.netlist.writeSpice(&spice.writer, a, network, &out.subckt, "nominal", &head, &write);
    var dspf: std.Io.Writer.Allocating = .init(a);
    try ex.dspf.writeDspfSubckt(&dspf.writer, a, network, &out.subckt, &head, &write);
    out.spice = spice.written();
    out.dspf = dspf.written();
    return out;
}

fn paramsDeck(a: Allocator) ![]const u8 {
    const text = try std.Io.Dir.cwd().readFileAlloc(io, paths.root ++ "/tests/fixtures/params.deck", a, .unlimited);
    return std.mem.concat(a, u8, &.{ text, "\nnetlist_scale 1um\n" });
}

/// `plain` with `name` spelled `X<name>` wherever it opens a word is
/// `called`, and `name` opened at least one.
fn expectOnlyRenamed(a: Allocator, name: []const u8, plain: []const u8, called: []const u8) !void {
    var want: std.ArrayList(u8) = .empty;
    var seen: usize = 0;
    for (plain, 0..) |c, i| {
        const opens = i == 0 or std.mem.findScalar(u8, " \n(", plain[i - 1]) != null;
        const here = opens and std.mem.startsWith(u8, plain[i..], name) and i + name.len < plain.len and std.ascii.isDigit(plain[i + name.len]);
        seen += @intFromBool(here);
        if (here) try want.append(a, 'X');
        try want.append(a, c);
    }
    try testing.expect(seen > 0);
    try testing.expectEqualStrings(want.items, called);
}

test "a model the deck calls as a subcircuit is an X card in SPICE and DSPF, and nothing else changes" {
    // Oracle: metamorphic, and docs/src/reference/deck/devices.md
    // (`subckt`): the word changes how a card is called, `XM0` for `M0`,
    // on the card and on DSPF's instance pins (`XM0:d`), and no number,
    // node or parameter.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck = try paramsDeck(a);
    const plain = try inverter(a, deck, null);
    const called = try inverter(a, try calling(a, deck, "mos"), null);
    try expectOnlyRenamed(a, "M", plain.spice, called.spice);
    try expectOnlyRenamed(a, "M", plain.dspf, called.dspf);
    try testing.expectEqual(2, std.mem.count(u8, called.spice, "\nXM"));
    // The parasitics reader, which `gpurify compare` pairs nets by.
    var read: extract.foreign.Read = .empty;
    var diag: extract.foreign.Diagnostic = .{};
    try extract.dspf.readInto(a, called.dspf, &read, &diag);
    var pins: usize = 0;
    for (0..read.nameCount()) |n| pins += std.mem.count(u8, read.terminals(@intCast(n)), "XM");
    try testing.expect(pins >= 6);
}

test "LVS reads the X cards of our own netlist as the devices they are" {
    // Oracle: round trip. The netlist's devices on their nets, sizes in
    // the deck's `netlist_scale`, are the layout's own circuit, so the
    // layout matches them; another width on one card, and it does not.
    // Matched, the netlist takes the reference's name for the card.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck = try calling(a, try paramsDeck(a), "mos");
    const bare = try bareCircuit(a, (try inverter(a, deck, null)).spice);
    try testing.expectEqual(2, std.mem.count(u8, bare, "\nXM"));
    const named = try std.mem.replaceOwned(u8, a, bare, "XM0 ", "Xfirst ");
    const same = try inverter(a, deck, named);
    try testing.expect(same.run.outputs.lvs.?.verdict == .match);
    try testing.expectEqual(1, std.mem.count(u8, same.spice, "\nXfirst "));
    try testing.expectEqual(1, std.mem.count(u8, same.spice, "\nXM1 "));
    const at = std.mem.find(u8, named, " w=").?;
    const wide = try std.mem.concat(a, u8, &.{ named[0..at], " w=7", named[std.mem.findScalarPos(u8, named, at + 1, ' ').?..] });
    const other = try inverter(a, deck, wide);
    try testing.expect(other.run.outputs.lvs.?.verdict == .mismatch);
}

test "a transistor the deck recognises without a bulk has its source on the card's fourth node" {
    // Oracle: the ngspice manual, `MXXXXXXX nd ng ns nb mname`: four
    // nodes, always; the inverter's deck names three terminals, and its
    // schematic ties each bulk to the source.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck = try paramsDeck(a);
    for ([_][]const u8{ deck, try calling(a, deck, "mos") }) |text| {
        const written = try inverter(a, text, null);
        for ([_][]const u8{ written.spice, written.dspf }) |file| for ([_][]const u8{ "M0 ", "M1 " }) |name| {
            const at = std.mem.find(u8, file, try a.print("\nX{s}", .{name})) orelse std.mem.find(u8, file, try a.print("\n{s}", .{name})).?;
            var words = std.mem.tokenizeScalar(u8, file[at + 1 .. std.mem.findScalarPos(u8, file, at + 1, '\n').?], ' ');
            var card: [6][]const u8 = undefined;
            for (&card) |*word| word.* = words.next().?;
            try testing.expectEqualStrings(card[3], card[4]);
            try testing.expect(std.mem.endsWith(u8, card[5], "fet_01v8"));
        };
    }
}

test "SPICE and DSPF say which transistors' bulk they tie to the source" {
    // Oracle: by hand: params.deck's two `device` lines name three
    // terminals, and the inverter is one transistor of each model.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const written = try inverter(a, try paramsDeck(a), null);
    for ([_][]const u8{ written.spice, written.dspf }) |file| {
        errdefer std.debug.print("{s}\n", .{file[0..@min(file.len, 800)]});
        const models = try std.mem.join(a, " ", try hier.wordsOf(a, file, tied));
        try testing.expect(std.mem.eql(u8, models, "1 card of nfet_01v8, 1 card of pfet_01v8") or std.mem.eql(u8, models, "1 card of pfet_01v8, 1 card of nfet_01v8"));
    }
}

test "a netlist, flat or hierarchical, counts the cards tied to the source, and is silent where the deck names each bulk" {
    // Oracle: by hand, the deck's `device` lines: sky130's name the bulk
    // fourth, so its NAND2 has no such card, until the bulk is taken off
    // the n-type lines: then every NFET card, the flat file's eight and
    // the hierarchical file's two, a cell's cards written once.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cell = "sky130_fd_sc_hd__nand2_1";
    const bytes = try hier.arrayOf(a, "sky130/" ++ cell ++ ".gds", cell, .{ 20000, 20000 }, .{});
    const bare = try std.mem.replaceOwned(u8, a, try std.mem.replaceOwned(u8, a, gpurify.pdks.sky130, "nsd, nsd, psub]", "nsd, nsd]"), "nsd, nsd, pwell_iso]", "nsd, nsd]");
    for ([_][]const u8{ gpurify.pdks.sky130, bare }, [_]?[2][]const u8{ null, .{ "8 cards of sky130_fd_pr__nfet_01v8", "2 cards of sky130_fd_pr__nfet_01v8" } }) |deck, want| {
        const run = try hier.runPex(a, bytes, deck, true, 1);
        var s: ex.subckt.Subckt = .{};
        var why: []const u8 = "";
        try gpurify.subckt_build.buildAnywayInto(a, &run.loaded, &run.extracted, &run.outputs, false, "t.gds", &run.outputs.parasitics.?, &s, &why);
        const head: ex.Header = .{ .tool_version = "test", .deck_path = "t.deck", .layout_path = "t.gds" };
        var diag: ex.Diagnostic = .{};
        var flat: std.Io.Writer.Allocating = .init(a);
        try ex.netlist.writeSpice(&flat.writer, a, &run.outputs.parasitics.?, &s, "nominal", &head, &diag);
        for ([_][]const u8{ flat.written(), try hier.spiceOf(a, &run) }, 0..) |file, k| {
            errdefer std.debug.print("{s}\n", .{file[0..@min(file.len, 800)]});
            const w = want orelse {
                try testing.expectEqual(null, std.mem.find(u8, file, "* bulk not in"));
                continue;
            };
            try testing.expectEqualStrings(w[k], try std.mem.join(a, " ", try hier.wordsOf(a, file, tied)));
        }
    }
}

test "the ESD sub-network says which clamps' bulk it ties to the source" {
    // Oracle: by hand: the deck's one `device` line, a diode, then a MOS of
    // three terminals, a gate over its channel, and two clamps. The
    // simulator's bench is held to the same words below.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const strips = try esd.strips(a, &.{ 2000, 9000 });
    const diode = try esd.netlistOf(a, &try esd.ercOf(a, esd.deck, strips, true));
    try testing.expectEqual(null, std.mem.find(u8, diode, "* bulk not in"));
    const gated = try std.mem.replaceOwned(u8, a, esd.deck, "connect conductors [pad, met1]", "layer gate = gds(5, 0)\nconnect conductors [pad, met1, gate]");
    const mos = try std.mem.replaceOwned(u8, a, gated, "device diode mkd model \"down\" terminals [met1, pad]", "device mos mkd model \"down\" terminals [gate, met1, pad]\npex gate thickness 100nm height 300nm sheet 1ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um");
    // A channel's marker abuts its source and drain and overlaps neither.
    var channels = try esd.strips(a, &.{});
    for ([_]i64{ 2000, 9000 }) |x| for ([_][]const u8{ "mkd", "gate" }) |layer| try channels.rect(a, layer, x - 100, -2000, x + 100, 0);
    const text = try esd.netlistOf(a, &try esd.ercOf(a, mos, channels, true));
    errdefer std.debug.print("{s}\n", .{text});
    try testing.expectEqualStrings("2 cards of down", try std.mem.join(a, " ", try hier.wordsOf(a, text, tied)));
    const card = try hier.wordsOf(a, text, "M0 ");
    try testing.expectEqualStrings(card[2], card[3]);
}

test "the hierarchical netlist calls each device's model as the flat one does" {
    // Oracle: metamorphic, as above, on real cells: the shipped sky130
    // deck over four placements of a NAND2 20 um apart, whose four
    // transistors are written once, in the cell's subcircuit.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cell = "sky130_fd_sc_hd__nand2_1";
    const bytes = try hier.arrayOf(a, "sky130/" ++ cell ++ ".gds", cell, .{ 20000, 20000 }, .{});
    const word = try calling(a, gpurify.pdks.sky130, "mos");
    const without = try std.mem.replaceOwned(u8, a, word, " subckt\n", "\n");
    const plain = try hier.runPex(a, bytes, without, true, 1);
    const called = try hier.runPex(a, bytes, word, true, 1);
    const text = try hier.spiceOf(a, &called);
    try expectOnlyRenamed(a, "M", try hier.spiceOf(a, &plain), text);
    try testing.expectEqual(4, std.mem.count(u8, text, "\nXM"));
}

test "the ESD sub-network and the simulator's bench call a subckt model" {
    // Oracle: metamorphic, as above: a clamp diode's card and a simulated
    // rule's resistor and transistor cards. A subcircuit takes any size
    // its parameters name, so its card also carries those a primitive `R`
    // or `M` refuses (topology/card.zig `Sizes`).
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const strips = try esd.strips(a, &.{ 2000, 9000 });
    const plain = try esd.ercOf(a, esd.deck, strips, true);
    const called = try esd.ercOf(a, try calling(a, esd.deck, "diode"), strips, true);
    try expectOnlyRenamed(a, "D", try esd.netlistOf(a, &plain), try esd.netlistOf(a, &called));

    const nets = [_][]const u8{ "VDD", "VSS" };
    const parts = [_]erc.Part{
        .{ .marker = "mkr", .nets = &.{ 0, 1 }, .name = "R0" },
        .{ .marker = "mkn", .nets = &.{ 1, 1, 0 }, .name = "N0" },
    };
    const intent =
        \\{"domains":{"a":{"voltage_mv":1800}},"supplies":[{"net":"VDD","domain":"a","role":"power"},{"net":"VSS","domain":"a","role":"ground"}]}
    ;
    const head = try calling(a, try calling(a, erc.deck, "resistor"), "mos");
    const ran = try erc.runWith(a, head, erc.models, "rule dc sim_dc_path(; max_current: 2mA, shunt: 1Tohm)\n", intent, &nets, &parts, null);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var out: gpurify.simulate.Simulation = .{};
    defer out.deinit(gpa);
    var refusals: @TypeOf(ran.outputs.refusals) = .empty;
    // A program that reads the bench and answers nothing.
    const simulator: gpurify.simulate.Simulator = .{ .io = io, .dir = tmp.dir, .program = "true" };
    _ = try gpurify.simulate.simulateInto(gpa, a, &ran.loaded, &ran.extracted, simulator, &.{}, &out, &refusals);
    const bench = out.plan.textOf(0);
    errdefer std.debug.print("{s}\n", .{bench});
    const body = try hier.wordsOf(a, bench, "XR1 ");
    try testing.expectEqualStrings("rs", body[2]);
    try testing.expect(std.mem.find(u8, bench, " area=") != null);
    try testing.expectEqualStrings("nfet", (try hier.wordsOf(a, bench, "XM0 "))[4]);
    try testing.expectEqualStrings("1 card of nfet", try std.mem.join(a, " ", try hier.wordsOf(a, bench, tied)));
    try testing.expectEqual(null, std.mem.find(u8, bench, "\nR"));
    try testing.expectEqual(null, std.mem.find(u8, bench, "\nM"));
}
