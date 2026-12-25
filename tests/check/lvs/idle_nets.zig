//! Nets that need no partner: a piece of the layout with no name and nothing
//! on it, an nwell under a resistor say, and a net of the reference that only
//! the body of a resistor names, where the deck extracts none. How many there
//! are on either side says nothing of the circuit, so it changes neither a
//! match nor a mismatch nor what a mismatch is known to be.

const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;
const Rng = @import("testgen").Rng;
const common = @import("common.zig");
const blocks = @import("blocks.zig");
const Block = blocks.Block;
const definition = @import("definition.zig");
const compared = definition.compared;

// ---- tests ----

test "idle nets, however many on either side, change no verdict" {
    // Oracle: construct-from-answer. Rings of inverters, unnamed and named,
    // and a random tangle, each with four resistors, against themselves: a
    // match, its pairs checked by definition (`expectOne`). With one size
    // wrong, one model wrong or one transistor missing: a mismatch, proven,
    // with one row that says which of the three; a wrong size or model where
    // names tell the rest apart has no other. 0 to 4 idle nets drawn, 0 to 4 body nets written, all
    // 25 pairs of counts.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for (0..3) |circuit| for (0..5) |drawn| for (0..5) |written| {
        var rng: Rng = .init(100 * circuit + 10 * drawn + written);
        var layout: Block = if (circuit < 2) try blocks.ringsOf(a, &.{ 3, 12 }) else try blocks.tangleOf(a, &rng, 20);
        if (circuit == 0) for (layout.name.items) |*name| {
            name.* = null;
        };
        layout.resistor = .no_body;
        layout.resistors = 4;
        layout.idle = @intCast(drawn);
        var reference = layout;
        reference.resistor = .inner_body;
        reference.bodies = @intCast(written);
        reference.idle = 0;
        errdefer std.debug.print("circuit {d}, {d} idle nets drawn, {d} written\n", .{ circuit, drawn, written });
        {
            var c = try compared(a, &rng, &layout, &reference, &.{});
            defer c.deinit();
            try common.expectMatch(&c.r);
            try definition.expectOne(&c, &.{});
        }
        for ([_]blocks.Edit{ .wrong_size, .wrong_model, .drop_device }) |edit| {
            errdefer std.debug.print("{t}\n", .{edit});
            var edited = layout;
            edited.devices = try layout.devices.clone(a);
            var touched: blocks.Touched = .{};
            try blocks.make(a, &edited, edit, 1, 2, &touched);
            var c = try compared(a, &rng, &edited, &reference, &.{});
            defer c.deinit();
            errdefer for (c.r.found.items) |d| std.debug.print("  {any}\n", .{d});
            try testing.expect(c.r.verdict == .mismatch and !c.r.unproven and !c.r.spread);
            var said: usize = 0;
            for (c.r.found.items) |d| switch (d) {
                .parameter_mismatch => |x| said += @intFromBool(edit == .wrong_size and x.param == common.width),
                .model_mismatch => said += @intFromBool(edit == .wrong_model),
                .unpaired_device => |x| said += @intFromBool(edit == .drop_device and x.side == .reference),
                .terminal_mismatch => {},
                .unpaired_net => |x| {
                    const g, const origin = if (x.side == .layout) .{ &c.layout, c.r.layout_net_origin.items } else .{ &c.reference, c.r.reference_net_origin.items };
                    try testing.expect(g.terminalsOn(origin[x.net]).devices.len != 0);
                },
                .undeclared_param, .class_imbalance => return error.TestUnexpectedRow,
            };
            try testing.expectEqual(1, said);
            if (circuit != 0 and edit != .drop_device) try testing.expectEqual(1, c.r.found.items.len);
        }
        _ = arena.reset(.retain_capacity);
    };
}
