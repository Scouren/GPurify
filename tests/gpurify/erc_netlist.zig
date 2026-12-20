//! `gpurify erc` on a netlist and no layout (report E02), end to end: load
//! reads the deck, the SPICE reference and the intent; ERC runs the
//! topological rows and the deck's `measure` rows, names each finding's
//! net or device, records each geometric row `skipped: needs_layout`; the
//! report is the layout run's format, and its bytes do not depend on the
//! thread count.

const std = @import("std");
const testing = std.testing;
const gpurify = @import("gpurify");
const gpa = testing.allocator;
const io = testing.io;

const deck =
    \\grid 1nm
    \\layer poly = gds(1, 0)
    \\layer diff = gds(2, 0)
    \\layer met1 = gds(3, 0)
    \\connect conductors [poly, diff, met1]
    \\device mos poly model "nch" terminals [poly, diff, diff]
    \\device resistor met1 model "res" terminals [met1, met1]
    \\rule fg floating_gate(; labels_are_ports: true)
    \\rule thl tie_high_low()
    \\rule short measure(devices("res"), require: not (power_terminals > 0 and ground_terminals > 0))
    \\rule pin unconnected_pin(met1)
    \\
;

/// FLOAT drives only a gate; VDD is a gate's too; R2 joins the rails.
const spice =
    \\.subckt top VDD VSS IN OUT
    \\M0 OUT IN VSS VSS nch
    \\M1 MID FLOAT VSS VSS nch
    \\M3 MID VDD VSS VSS nch
    \\R2 VDD VSS res
    \\.ends
    \\
;

const intent =
    \\{"domains":{"d":{"voltage_mv":1800}},
    \\ "supplies":[{"net":"VDD","domain":"d","role":"power"},{"net":"VSS","domain":"d","role":"ground"}]}
;

// ---- private ----

/// The run's JSON report with `threads` workers.
fn report(a: std.mem.Allocator, dir: std.Io.Dir, threads: u16) ![]const u8 {
    var diag: gpurify.RunDiagnostic = .{};
    const device: @import("geom").Device = .{ .backend = .cpu, .min_work = .never, .threads = threads };
    const r = try gpurify.run(gpa, a, io, dir, .{ .layout = "", .deck = "d.deck", .reference = &.{"top.sp"}, .intent = "i.json" }, .{ .checks = .{ .erc = true }, .device = device }, &.{}, &diag);
    var w: std.Io.Writer.Allocating = .init(a);
    const o = &r.outputs;
    const header: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = "d.deck", .layout_path = "" };
    try gpurify.@"export".json.writeReport(&w.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &o.violations, &o.waived, o.runs.items, o.run_domain.items, o.refusals.items, r.summary);
    try testing.expect(r.summary.erc == .ran and !r.summary.passed());
    return w.written();
}

test "erc on a netlist names its findings, skips the geometric rows, and is thread-count independent" {
    // Oracle: hand-worked on the netlist above: FLOAT is the one net with
    // a gate, nothing else and no port (`fg`; IN is a port); VDD, a supply, drives M3's gate
    // (`thl`); R2 alone joins VDD and VSS (`short`); `pin` measures met1
    // polygons, which a netlist has none of. Determinism: 1 and 8 threads
    // give the same bytes.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "d.deck", .data = deck });
    try tmp.dir.writeFile(io, .{ .sub_path = "top.sp", .data = spice });
    try tmp.dir.writeFile(io, .{ .sub_path = "i.json", .data = intent });
    const one = try report(a, tmp.dir, 1);
    try testing.expectEqualStrings(one, try report(a, tmp.dir, 8));
    for ([_][]const u8{
        "\"rule\":\"fg\",\"domain\":\"erc\",\"outcome\":\"ran\"",
        "\"rule\":\"pin\",\"domain\":\"erc\",\"outcome\":\"skipped:needs_layout\"",
        "\"net\":\"FLOAT\"",
        "\"net\":\"VDD\"",
        "\"device\":\"R2\"",
    }) |want| testing.expect(std.mem.indexOf(u8, one, want) != null) catch |e| {
        std.debug.print("missing {s} in\n{s}\n", .{ want, one });
        return e;
    };
    // And nothing else: every other net and device is clean.
    for ([_][]const u8{ "\"net\":\"IN\"", "\"net\":\"OUT\"", "\"net\":\"MID\"", "\"net\":\"VSS\"", "\"device\":\"M" }) |not| {
        try testing.expect(std.mem.indexOf(u8, one, not) == null);
    }
}
