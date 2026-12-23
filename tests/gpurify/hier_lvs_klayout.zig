//! A port of the top no label names (catalog LVS-010) against KLayout's
//! LVS, on random hierarchies (hier_lvs_gen.zig) without overlapping
//! implants, clean and with a width planted in `LEAF0`: every label drawn,
//! then none. KLayout extracts the same GDSII flat and compares it with the
//! same reference, transistors by model, `W`, `L` (2 %) and three
//! terminals, as the generator's deck does. Built only with
//! `-Dcomparison-tests=true`; a missing `klayout` fails.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const lvs = @import("check").lvs;
const oracle = @import("testgen").oracle;
const gen = @import("hier_lvs_gen.zig");
const extract_test = @import("hier_lvs_extract.zig");
const compare_test = @import("hier_lvs_compare.zig");
const gpa = testing.allocator;
const io = testing.io;

/// The generator's deck (`gen.deck`) as a KLayout LVS script; its SPICE
/// reader drops the bulk node the deck does not extract.
const script =
    \\class Mos3 < RBA::NetlistSpiceReaderDelegate
    \\  def element(circuit, el, name, model, value, nets, params)
    \\    return super unless el == "M"
    \\    cls = circuit.netlist.device_class_by_name(model)
    \\    unless cls
    \\      cls = RBA::DeviceClassMOS3Transistor.new
    \\      cls.name = model
    \\      circuit.netlist.add(cls)
    \\    end
    \\    d = circuit.create_device(cls, name)
    \\    d.connect_terminal("D", nets[0])
    \\    d.connect_terminal("G", nets[1])
    \\    d.connect_terminal("S", nets[2])
    \\    d.set_parameter("W", params["W"] * 1e6)
    \\    d.set_parameter("L", params["L"] * 1e6)
    \\    true
    \\  end
    \\end
    \\source($input, "TOP")
    \\flat
    \\diff, poly, nsdm, psdm = input(1, 0), input(2, 0), input(3, 0), input(4, 0)
    \\cont, met1, via1, met2, text = input(8, 0), input(10, 0), input(11, 0), input(12, 0), labels(12, 5)
    \\sd = diff - poly
    \\gate = diff & poly
    \\[["nmos", nsdm], ["pmos", psdm]].each { |n, i| extract_devices(mos3(n), { "SD" => sd, "G" => gate & i, "tG" => poly, "tS" => sd, "tD" => sd }) }
    \\connect(sd, cont)
    \\connect(poly, cont)
    \\connect(cont, met1)
    \\connect(met1, via1)
    \\connect(via1, met2)
    \\connect(met2, text)
    \\schematic($reference, RBA::NetlistSpiceReader.new(Mos3.new))
    \\align
    \\["nmos", "pmos"].each { |n| tolerance(n, "W", :relative => 0.02); tolerance(n, "L", :relative => 0.02) }
    \\puts "devices=#{netlist.circuit_by_name("TOP").each_device.count}"
    \\puts "verdict=#{compare}"
    \\
;

// ---- tests ----

test "KLayout: a top whose ports no label names compares by its circuit" {
    // Oracle: KLayout 0.30's LVS of the same GDSII and reference (the
    // module doc): the same verdict, case by case.
    var verdicts: [2]u32 = @splat(0);
    for (0..4) |seed| for ([_]bool{ false, true }) |planted| for ([_]bool{ false, true }) |labelled| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const d = try gen.generate(arena, .{ .seed = seed, .overlaps = false, .planted = if (planted) .{ .leaf = 0, .what = .width } else null });
        if (!labelled) d.cells[d.cells.len - 1].texts.clearRetainingCapacity();
        const bytes = try gen.layout(arena, &d);
        const spice = try gen.spice(arena, &d);
        const b = try extract_test.loadParts(arena, bytes, spice, "");
        const ours: std.meta.Tag(lvs.Verdict) = (try compare_test.compareBoth(arena, &b)).verdict;

        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.writeFile(io, .{ .sub_path = "k.lvs", .data = script });
        try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes });
        try tmp.dir.writeFile(io, .{ .sub_path = "t.spice", .data = spice });
        var diag: oracle.Diagnostic = .{};
        const said = try oracle.run(arena, io, tmp.dir, &.{ "klayout", "-b", "-r", "k.lvs", "-rd", "input=t.gds", "-rd", "reference=t.spice" }, 600, &diag);
        errdefer std.debug.print("seed {d}, planted {}, labelled {}: {s}\n", .{ seed, planted, labelled, said });
        const matches = std.mem.indexOf(u8, said, "verdict=true") != null;
        try testing.expect(matches or std.mem.indexOf(u8, said, "verdict=false") != null);
        try testing.expect(std.mem.indexOf(u8, said, "devices=0") == null);
        try testing.expectEqual(@as(std.meta.Tag(lvs.Verdict), if (matches) .match else .mismatch), ours);
        verdicts[@intFromBool(matches)] += 1;
    };
    try testing.expect(verdicts[0] >= 2 and verdicts[1] >= 8);
}
