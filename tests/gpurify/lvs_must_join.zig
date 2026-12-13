//! `LEF58_MUSTJOINALLPORTS` through the whole run (catalog LVS-002, report
//! L01): a LEF macro whose pin `A` has two ports at its two ends, placed
//! once by a DEF, routed or not, checked under `lvs must_join_all_ports`.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const gpa = testing.allocator;
const io = testing.io;

/// The macro `PROPERTY` line stating the must-join property.
const must_join_line = "  PROPERTY LEF58_MUSTJOINALLPORTS \"MUSTJOINALLPORTS ;\" ;\n";

const deck_head =
    \\grid 1nm
    \\layer met1 = gds(1, 0)
    \\connect conductors [met1]
    \\connect touch_within_layer
    \\connect label met1 names met1
    \\lvs tolerance default relative 2%
    \\
;

/// The rows of each LVS rule id a run reported, by id.
const Ran = struct {
    must_join: ?u32,
    must_join_refused: bool,
    label_conflict: u32,
    measured: ?i128,
};

/// `TAP4`, 4 × 2 µm, stating the property, pins `A` and `B` of two met1
/// ports each, A's along the bottom and B's along the top.
const two_pin_lef =
    \\VERSION 5.8 ;
    \\UNITS DATABASE MICRONS 1000 ; END UNITS
    \\LAYER met1 TYPE ROUTING ; DIRECTION HORIZONTAL ; WIDTH 0.2 ; END met1
    \\MACRO TAP4
    \\  CLASS CORE ;
    \\  ORIGIN 0 0 ;
    \\  SIZE 4 BY 2 ;
    \\  PROPERTY LEF58_MUSTJOINALLPORTS "MUSTJOINALLPORTS ;" ;
    \\  PIN A
    \\    PORT
    \\      LAYER met1 ;
    \\        RECT 0 0 0.2 0.8 ;
    \\    END
    \\    PORT
    \\      LAYER met1 ;
    \\        RECT 3.8 0 4 0.8 ;
    \\    END
    \\  END A
    \\  PIN B
    \\    PORT
    \\      LAYER met1 ;
    \\        RECT 0 1.2 0.2 2 ;
    \\    END
    \\    PORT
    \\      LAYER met1 ;
    \\        RECT 3.8 1.2 4 2 ;
    \\    END
    \\  END B
    \\END TAP4
    \\END LIBRARY
    \\
;

// ---- private ----

/// A 2 × 1 macro, pin `A` two ports: (0, 0)-(0.2, 1) and (1.8, 0)-(2, 1)
/// µm, the second written as a polygon; `property` is its macro
/// `PROPERTY` line or empty.
fn lefWith(arena: Allocator, property: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena,
        \\VERSION 5.8 ;
        \\UNITS DATABASE MICRONS 1000 ; END UNITS
        \\LAYER met1 TYPE ROUTING ; DIRECTION HORIZONTAL ; WIDTH 0.2 ; END met1
        \\MACRO TAP2
        \\  CLASS CORE ;
        \\  ORIGIN 0 0 ;
        \\  SIZE 2 BY 1 ;
        \\{s}  PIN A
        \\    DIRECTION INOUT ;
        \\    PORT
        \\      LAYER met1 ;
        \\        RECT 0 0 0.2 1 ;
        \\    END
        \\    PORT
        \\      LAYER met1 ;
        \\        POLYGON 1.8 0 2 0 2 1 1.8 1 ;
        \\    END
        \\  END A
        \\END TAP2
        \\END LIBRARY
        \\
    , .{property});
}

/// `u1` at (10, 10) µm; `net` connects its pin `A` (none: no net), and
/// `routed` draws a met1 strap across the macro joining both ports.
fn defWith(arena: Allocator, net: bool, routed: bool) ![]const u8 {
    const wire = if (routed) "\n+ ROUTED met1 ( 10000 10500 ) ( 12000 10500 )" else "";
    const nets = if (net) try std.fmt.allocPrint(arena, "NETS 1 ;\n- A ( u1 A ){s} ;\nEND NETS\n", .{wire}) else "";
    return std.fmt.allocPrint(arena,
        \\VERSION 5.8 ;
        \\DESIGN top ;
        \\UNITS DISTANCE MICRONS 1000 ;
        \\DIEAREA ( 0 0 ) ( 40000 40000 ) ;
        \\COMPONENTS 1 ;
        \\- u1 TAP2 + PLACED ( 10000 10000 ) N ;
        \\END COMPONENTS
        \\{s}END DESIGN
        \\
    , .{nets});
}

fn runLvs(lef: []const u8, def: []const u8, deck: []const u8) !Ran {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "top.def", .data = def });
    try tmp.dir.writeFile(io, .{ .sub_path = "tech.lef", .data = lef });
    try tmp.dir.writeFile(io, .{ .sub_path = "top.deck", .data = deck });
    try tmp.dir.writeFile(io, .{ .sub_path = "top.spice", .data = ".subckt top A\n.ends\n" });
    const inputs: gpurify.Inputs = .{ .layout = "top.def", .deck = "top.deck", .lef = &.{"tech.lef"}, .reference = &.{"top.spice"} };
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, arena, io, tmp.dir, inputs, .{ .checks = .{ .lvs = true } }, &.{}, &diag);
    var out: Ran = .{ .must_join = null, .must_join_refused = false, .label_conflict = 0, .measured = null };
    for (r.outputs.runs.items) |run| {
        if (!std.mem.eql(u8, r.loaded.strings.resolve(run.rule), "lvs.must_join")) continue;
        out.must_join = run.violations;
        out.must_join_refused = run.outcome == .refused;
    }
    for (0..r.outputs.violations.len()) |k| {
        const v = r.outputs.violations.get(@intCast(k));
        const id = r.loaded.strings.resolve(v.rule);
        if (std.mem.eql(u8, id, "lvs.label_conflict")) out.label_conflict += 1;
        if (std.mem.eql(u8, id, "lvs.must_join")) out.measured = v.measured.exact();
    }
    return out;
}

/// `u1` (TAP4) at (10, 10) µm, nets `A` and `B` on its pins, each routed
/// across the macro at its own height when its flag says.
fn twoPinDef(arena: Allocator, a: bool, b: bool) ![]const u8 {
    const wire_a = if (a) "\n+ ROUTED met1 ( 10000 10400 ) ( 14000 10400 )" else "";
    const wire_b = if (b) "\n+ ROUTED met1 ( 10000 11600 ) ( 14000 11600 )" else "";
    return std.fmt.allocPrint(arena,
        \\VERSION 5.8 ;
        \\DESIGN top ;
        \\UNITS DISTANCE MICRONS 1000 ;
        \\DIEAREA ( 0 0 ) ( 40000 40000 ) ;
        \\COMPONENTS 1 ;
        \\- u1 TAP4 + PLACED ( 10000 10000 ) N ;
        \\END COMPONENTS
        \\NETS 2 ;
        \\- A ( u1 A ){s} ;
        \\- B ( u1 B ){s} ;
        \\END NETS
        \\END DESIGN
        \\
    , .{ wire_a, wire_b });
}

/// The pins `lvs.must_join` reports on the two-pin macro, in row order:
/// "A" for a row below y 11 µm, "B" above.
fn pinsFound(arena: Allocator, def: []const u8) ![]const []const u8 {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "top.def", .data = def });
    try tmp.dir.writeFile(io, .{ .sub_path = "tech.lef", .data = two_pin_lef });
    try tmp.dir.writeFile(io, .{ .sub_path = "top.deck", .data = deck_head ++ "lvs must_join_all_ports\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "top.spice", .data = ".subckt top A B\n.ends\n" });
    const inputs: gpurify.Inputs = .{ .layout = "top.def", .deck = "top.deck", .lef = &.{"tech.lef"}, .reference = &.{"top.spice"} };
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, arena, io, tmp.dir, inputs, .{ .checks = .{ .lvs = true } }, &.{}, &diag);
    var out: std.ArrayList([]const u8) = .empty;
    for (0..r.outputs.violations.len()) |k| {
        const v = r.outputs.violations.get(@intCast(k));
        if (!std.mem.eql(u8, r.loaded.strings.resolve(v.rule), "lvs.must_join")) continue;
        try out.append(arena, if (v.at.y < 11000) "A" else "B");
    }
    return out.items;
}

// ---- tests ----

test "a must-join pin's ports are checked on one net only under the switch" {
    // Oracle: LEF/DEF 5.8 (LEF58_MUSTJOINALLPORTS: every port of each pin
    // must be joined by the routing), worked by hand on the drawing: the
    // ports are met1 at x 10.0-10.2 and 11.8-12.0 µm; the strap at y 10.5
    // touches both, and nothing else does. Without the strap they are two
    // nets: one row, 2 nets against 1. Without the property, or without
    // the switch, no must-join row: the ports stay separate shapes, and a
    // net labels both as before (one label_conflict either way).
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const with = try lefWith(arena, must_join_line);
    const without = try lefWith(arena, "");
    const on = deck_head ++ "lvs must_join_all_ports\n";

    const joined = try runLvs(with, try defWith(arena, true, true), on);
    try testing.expectEqual(@as(?u32, 0), joined.must_join);
    try testing.expectEqual(0, joined.label_conflict);

    const open = try runLvs(with, try defWith(arena, true, false), on);
    try testing.expectEqual(@as(?u32, 1), open.must_join);
    try testing.expectEqual(@as(?i128, 2), open.measured);
    try testing.expectEqual(1, open.label_conflict);

    // No DEF net on the pin: no label, so only the must-join row sees it.
    const floating = try runLvs(with, try defWith(arena, false, false), on);
    try testing.expectEqual(@as(?u32, 1), floating.must_join);
    try testing.expectEqual(0, floating.label_conflict);

    const plain = try runLvs(without, try defWith(arena, true, false), on);
    try testing.expectEqual(@as(?u32, 0), plain.must_join);
    try testing.expectEqual(1, plain.label_conflict);

    const off = try runLvs(with, try defWith(arena, true, false), deck_head);
    try testing.expectEqual(@as(?u32, null), off.must_join);
    try testing.expectEqual(1, off.label_conflict);
}

test "two must-join pins of one component are checked each on its own" {
    // Oracle: LEF/DEF 5.8 (LEF58_MUSTJOINALLPORTS joins every port of each
    // pin, never one pin to another), worked by hand on the drawing: TAP4's
    // pin A has ports at y 10.0-10.8 µm and pin B at y 11.2-12.0, each at
    // x 10.0-10.2 and 13.8-14.0; strap A at y 10.4 touches A's two ports
    // only, strap B at y 11.6 B's only. A pin is a finding exactly when its
    // strap is missing, named by the pin its row lies on (y below 11 µm: A).
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cases = [_]struct { a: bool, b: bool, want: []const []const u8 }{
        .{ .a = true, .b = true, .want = &.{} },
        .{ .a = true, .b = false, .want = &.{"B"} },
        .{ .a = false, .b = true, .want = &.{"A"} },
        .{ .a = false, .b = false, .want = &.{ "A", "B" } },
    };
    for (cases) |c| {
        const got = try pinsFound(arena, try twoPinDef(arena, c.a, c.b));
        try testing.expectEqual(c.want.len, got.len);
        for (c.want, got) |w, g| try testing.expectEqualStrings(w, g);
    }
}

test "the must-join switch on a GDS layout is refused by name" {
    // Oracle: the statement's definition: a GDSII layout states no LEF
    // property, so the row is refused, never clean.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const harness = @import("harness.zig");
    var layout: harness.Layout = .{};
    try layout.rect(arena, "met1", 0, 0, 1000, 200);
    const deck = deck_head ++ "lvs must_join_all_ports\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "top.gds", .data = try harness.written(arena, deck, &layout) });
    try tmp.dir.writeFile(io, .{ .sub_path = "top.deck", .data = deck });
    try tmp.dir.writeFile(io, .{ .sub_path = "top.spice", .data = ".subckt top\n.ends\n" });
    const inputs: gpurify.Inputs = .{ .layout = "top.gds", .deck = "top.deck", .reference = &.{"top.spice"} };
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, arena, io, tmp.dir, inputs, .{ .checks = .{ .lvs = true } }, &.{}, &diag);
    const found = for (r.outputs.runs.items) |run| {
        if (std.mem.eql(u8, r.loaded.strings.resolve(run.rule), "lvs.must_join")) break run;
    } else return error.TestUnexpectedResult;
    try testing.expect(found.outcome == .refused);
    try testing.expect(!r.summary.passed());
}
