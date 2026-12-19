//! Compiled ERC kinds re-expressed as deck rules (report E01): each pair
//! flags the same nets and devices on seeded random netlists, emitted as
//! layouts and extracted, the two rules of a pair in one run.
//!
//! Oracle: the compiled kind itself (topology/, supply/, domain/), an
//! independent implementation: it walks its own role masks, paths and
//! voltage extremes, where a deck rule reads the measure language's
//! columns through the batch evaluator.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const testgen = @import("testgen");
const nl = testgen.netlist;
const case = @import("case.zig");

/// A compiled kind's row and its deck rule, the rule ids `<name>.k` and
/// `<name>.m`.
const Twin = struct { name: []const u8, kind: []const u8, rule: []const u8 };

const twins = [_]Twin{
    .{ .name = "fg", .kind = "floating_gate(; labels_are_ports: false)", .rule = "measure(nets, where: gates > 0, require: terminals > gates)" },
    .{ .name = "fgp", .kind = "floating_gate(; labels_are_ports: true)", .rule = "measure(nets, where: gates > 0 and not port, require: terminals > gates)" },
    .{ .name = "thl", .kind = "tie_high_low()", .rule = "measure(nets, where: supply or ground, require: gates == 0)" },
    .{ .name = "sp", .kind = "supply_path(; both: false, labels_are_ports: false)", .rule = "measure(nets, where: not supply and not ground and terminals > 0, require: power_path or ground_path)" },
    .{ .name = "spb", .kind = "supply_path(; both: true, labels_are_ports: false)", .rule = "measure(nets, where: not supply and not ground and terminals > 0, require: power_path and ground_path)" },
    .{ .name = "wbp", .kind = "well_bias(; pmos: [\"pch\"], nmos: none)", .rule = "measure(devices(\"pch\"), require: channel_vmax <= bulk_vmin)" },
    .{ .name = "wbn", .kind = "well_bias(; pmos: none, nmos: [\"nch\"])", .rule = "measure(devices(\"nch\"), require: channel_vmin >= bulk_vmax)" },
};

// ---- private ----

/// Every twin's two rule lines.
fn deckRules(arena: std.mem.Allocator) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    for (twins) |tw| try text.print(arena, "rule {s}.k {s}\nrule {s}.m {s}\n", .{ tw.name, tw.kind, tw.name, tw.rule });
    return text.items;
}

/// A random netlist: 3 to 9 nets, 1 to 10 devices, each a transistor of
/// either model on random nets or a resistor; nets 0 and 1 are the rails.
fn randomSpec(arena: std.mem.Allocator, rng: *testgen.Rng) !nl.NetlistSpec {
    const nets: u32 = @intCast(3 + rng.below(7));
    const devices = try arena.alloc(nl.DeviceSpec, 1 + rng.below(10));
    for (devices) |*d| {
        const pick = rng.below(5);
        if (pick == 4) {
            const pins = try arena.alloc(nl.TerminalSpec, 2);
            for (pins, 0..) |*p, k| p.* = .{ .role = .{ .pin = @intCast(k) }, .net = @intCast(rng.below(nets)) };
            d.* = .{ .kind = .resistor, .model = "res", .terminals = pins };
            continue;
        }
        const terms = try arena.alloc(nl.TerminalSpec, 4);
        for (terms, [_]check.topology.TerminalRole{ .gate, .source, .drain, .bulk }) |*p, role| p.* = .{ .role = role, .net = @intCast(rng.below(nets)) };
        d.* = .{ .kind = .mos, .model = if (pick < 2) "nch" else "pch", .terminals = terms };
    }
    return .{ .nets = nets, .devices = devices };
}

test "each re-expressed kind flags what its compiled kind flags on random netlists" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // Oracle: the compiled kind (an independent walk) on the same layout,
    // in the same run; finding lists compared by net or device, never counts.
    const a = arena.allocator();
    const rules = try deckRules(a);
    var rng = testgen.Rng.init(0xE01);
    var hits: [twins.len]usize = @splat(0);
    for (0..150) |seed| {
        const spec = try randomSpec(a, &rng);
        var labelled: std.ArrayList(u32) = .empty;
        for (0..spec.nets) |n| if (rng.below(3) == 0) try labelled.append(a, @intCast(n));
        var r = try case.run(.{ .spec = spec, .rails = if (seed % 10 == 9) null else .{ 0, 1 }, .labelled = labelled.items, .rules = rules });
        defer r.deinit();
        for (twins, 0..) |tw, i| {
            const k = try case.itemsOf(&r, a, try std.fmt.allocPrint(a, "{s}.k", .{tw.name}));
            const m = try case.itemsOf(&r, a, try std.fmt.allocPrint(a, "{s}.m", .{tw.name}));
            testing.expectEqualSlices(u32, k, m) catch |e| {
                std.debug.print("seed {d}: {s}: compiled {any}, deck rule {any}\n", .{ seed, tw.name, k, m });
                return e;
            };
            hits[i] += k.len;
        }
    }
    // The generator must reach findings for every pair, or a pair's
    // agreement proves nothing.
    for (twins, hits) |tw, n| testing.expect(n >= 10) catch |e| {
        std.debug.print("{s}: only {d} findings over every seed\n", .{ tw.name, n });
        return e;
    };
}
