//! sky130's MiM capacitors beside the foundry's own LVS deck, run by KLayout
//! (-Dcomparison-tests=true): the verdict of each on one layout and netlist.
//!
//! Contents: `Case`, `cases`, `ours`, `theirs`; the test.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const oracle = @import("testgen").oracle;
const pins = @import("pins.zig");
const harness = @import("../gpurify/harness.zig");
const mim = @import("../gpurify/sky130_mim.zig");
const gpa = testing.allocator;
const io = testing.io;

/// A capacitor with W on `wire`, its cut drawn or not, and the area its
/// netlist states, um^2 (100 drawn); the foundry's names for the model;
/// GPurify's verdict and the foundry deck's.
const Case = struct { plate: mim.Plate, model: []const u8, wire: []const u8, joined: bool = true, um2: []const u8 = "100", ours: bool, theirs: bool };

const cases = [_]Case{
    .{ .plate = mim.plates[0], .model = "sky130_fd_pr__model__cap_mim", .wire = "met4", .ours = true, .theirs = true },
    .{ .plate = mim.plates[0], .model = "sky130_fd_pr__model__cap_mim", .wire = "met5", .ours = true, .theirs = true },
    .{ .plate = mim.plates[1], .model = "sky130_fd_pr__model__cap_mim_m4", .wire = "met5", .ours = true, .theirs = true },
    .{ .plate = mim.plates[0], .model = "sky130_fd_pr__model__cap_mim", .wire = "met4", .um2 = "110", .ours = false, .theirs = false },
    // The runset extracts the plate as an unnamed net and pairs it with TOP: it
    // compares no net names, and so passes the open.
    .{ .plate = mim.plates[0], .model = "sky130_fd_pr__model__cap_mim", .wire = "met4", .joined = false, .ours = false, .theirs = true },
};

// ---- private ----

/// Whether GPurify matches `layout`, W a port of the netlist.
fn ours(a: Allocator, c: Case, layout: harness.Layout) !bool {
    var f: harness.Fixture = .init("foundry/mim", &.{"LVS-062"}, gpurify.pdks.sky130, .{ .lvs = true });
    f.layout = layout;
    f.reference = try a.print(".subckt TOP TOP BOT W\nC0 TOP BOT {s} area={s} perim=40\n.ends\n", .{ c.plate.model, c.um2 });
    const r = try harness.run(a, &f);
    return r.outputs.lvs.?.verdict == .match;
}

/// Whether the foundry's LVS deck does, which writes the bottom plate first
/// and drops W, a net without a device.
fn theirs(a: Allocator, dir: std.Io.Dir, script: []const u8, c: Case, layout: harness.Layout) !bool {
    const root = try dir.realPathFileAlloc(io, ".", a);
    try dir.writeFile(io, .{ .sub_path = "f.gds", .data = try harness.written(a, gpurify.pdks.sky130, &layout) });
    try dir.writeFile(io, .{ .sub_path = "f.cir", .data = try a.print(".subckt TOP BOT TOP\nC0 BOT TOP {s} A={s}p P=40u\n.ends\n", .{ c.model, c.um2 }) });
    var diag: oracle.Diagnostic = .{};
    // It leaves with 1 where the netlists differ.
    const said = oracle.run(a, io, dir, &.{
        "klayout", "-b",
        "-r",      script,
        "-rd",     try a.print("input={s}/f.gds", .{root}),
        "-rd",     try a.print("schematic={s}/f.cir", .{root}),
        "-rd",     try a.print("report={s}/f.lvsdb", .{root}),
        "-rd",     try a.print("target_netlist={s}/out.cir", .{root}),
        "-rd",     "run_mode=flat",
    }, 600, &diag) catch |err| if (err == error.Failed) diag.stdout else return err;
    const match = std.mem.find(u8, said, "Netlists match") != null;
    try testing.expect(match != (std.mem.find(u8, said, "Netlists don't match") != null));
    return match;
}

// ---- tests ----

test "sky130's MiM under another net's metal matches its netlist as on the foundry's LVS deck, and a wrong area on neither" {
    // Oracle: a reference implementation, the PDK's own sky130.lvs run by
    // KLayout on the same layouts: a tenth more area matches on neither.
    // The plate whose cut is missing is an open by hand: TOP's port reaches
    // met4 alone, no device. The PDK's runset passes it, for the cause at its
    // case.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const script = try pins.need(a, try pins.checkout(a, "sky130_klayout_pdk"), "tech/sky130/lvs/sky130.lvs");
    for (cases, 0..) |c, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var layout = try mim.drawn(a, c.plate, c.wire);
        if (!c.joined) _ = layout.shapes.pop();
        try testing.expectEqual(c.ours, try ours(a, c, layout));
        try testing.expectEqual(c.theirs, try theirs(a, tmp.dir, script, c, layout));
    }
}
