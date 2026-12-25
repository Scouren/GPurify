//! LVS over nets that nothing is on: pieces of metal with no label drawn in
//! a cell, and nets the reference names as the bodies of resistors whose deck
//! extracts none, any number of either, flat and cell by cell.
//!
//! The design: `TOP` with one transistor and the cell `BLK` placed twice. In
//! `BLK` a ring of three inverters between n0 and n1 and four resistors, no
//! two on the same nets.

const std = @import("std");
const testing = std.testing;
const harness = @import("harness.zig");
const circuit = @import("lvs_circuit.zig");
const boxes = @import("lvs_boxes.zig");
const Dev = circuit.Dev;
const Circuit = circuit.Circuit;
const runReport = @import("lvs_report.zig").runReport;
const gpa = testing.allocator;

const devices = [_]Dev{
    Dev.mos(.n, 2, 0, 3),       Dev.mos(.p, 2, 1, 3),       Dev.mos(.n, 3, 0, 4),       Dev.mos(.p, 3, 1, 4),
    Dev.mos(.n, 4, 0, 2),       Dev.mos(.p, 4, 1, 2),       Dev.onPins(.r, &.{ 0, 2 }), Dev.onPins(.r, &.{ 0, 3 }),
    Dev.onPins(.r, &.{ 1, 2 }), Dev.onPins(.r, &.{ 1, 3 }),
};

test "idle metal and body nets change no verdict, flat or cell by cell" {
    // Oracle: by hand. The reference is the drawing's own netlist: a match,
    // for 0 to 4 pieces of metal against 0 to 4 body nets. With one gate of
    // the ring written 2 um wide where 1 um is drawn: a mismatch of that
    // width alone, a row in each of the two placements or one in the cell,
    // and no note that it is not proven.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // A model the netlist calls as a subcircuit may name its body.
    const deck = try circuit.edited(arena, circuit.full_deck, "sheet 100ohm", "sheet 100ohm subckt");
    for (0..5) |drawn| for (0..5) |written| {
        const top = try Circuit.init(arena, 2, &.{Dev.mos(.n, 1, 0, 1)});
        var ring = try Circuit.init(arena, 5, &devices);
        for (ring.ports[2..]) |*p| p.* = false;
        var cell = try circuit.draw(arena, &ring);
        for (0..drawn) |k| {
            const y = -2000 - 1000 * @as(i64, @intCast(k));
            try cell.rect(arena, "met2", 0, y, 1000, y + 400);
        }
        var layout = try circuit.draw(arena, &top);
        try layout.cell(arena, "BLK", cell);
        const wide = circuit.column(devices.len);
        for ([_]i64{ 6000, 8000 + wide }) |x| try layout.place(arena, "BLK", .identity, x, 0);
        for (0..2) |k| try layout.rect(arena, "met2", -1000, circuit.track(k), 9000 + wide, circuit.track(k) + 200);
        for ([_]bool{ false, true }) |wrong| {
            var body = try ring.clone(arena);
            if (wrong) body.devs[2] = body.devs[2].sized(2000, 150);
            var reference = try boxes.boxedSpice(arena, &top, "BLK", &body, &.{ &.{ 0, 1 }, &.{ 0, 1 } });
            for (0..written) |k| {
                const d = devices[6 + k];
                const card = try std.fmt.allocPrint(arena, "\nR{d} n{d} n{d}", .{ 6 + k, d.pins[0], d.pins[1] });
                reference = try circuit.edited(arena, reference, card, try std.fmt.allocPrint(arena, "{s} well{d}", .{ card, k }));
            }
            for ([_][]const u8{ "", "lvs hierarchical\n" }, 0..) |how, h| {
                errdefer std.debug.print("{d} drawn, {d} written, wrong {}, {s}{s}\n", .{ drawn, written, wrong, how, reference });
                const r = try runReport(arena, try std.mem.concat(arena, u8, &.{ deck, how }), &layout, reference, .full);
                const o = &r.outputs;
                try testing.expectEqual(h == 1, o.lvs_cells != null);
                for (o.lvs_notes) |note| try testing.expect(std.mem.find(u8, note, "not proven") == null);
                var rows: usize = 0;
                for (0..o.violations.len()) |i| {
                    const rule = r.loaded.strings.resolve(o.violations.get(@intCast(i)).rule);
                    // Its own rule says of a net that nothing is on it.
                    if (std.mem.eql(u8, rule, "lvs.floating_net")) continue;
                    try testing.expectEqualStrings("lvs.parameter_mismatch", rule);
                    rows += 1;
                }
                try testing.expectEqual(@as(usize, if (!wrong) 0 else if (h == 1) 1 else 2), rows);
            }
        }
    };
}
