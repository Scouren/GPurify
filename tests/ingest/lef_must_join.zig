//! A LEF macro's `LEF58_MUSTJOINALLPORTS` and its pins' ports, read and
//! placed (catalog LVS-002, report L01).

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const lefdef = ingest.lefdef;

// ---- private ----

/// Macro `m`, 2 × 1 µm, the property `property` (empty: none) and pin `A`
/// with two ports, the second a rectangle and a via-free polygon.
fn lefText(arena: std.mem.Allocator, property: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena,
        \\VERSION 5.8 ;
        \\UNITS DATABASE MICRONS 1000 ; END UNITS
        \\LAYER M1 TYPE ROUTING ; WIDTH 0.1 ; END M1
        \\MACRO m
        \\  SIZE 2 BY 1 ;
        \\{s}  PIN A
        \\    PORT
        \\      LAYER M1 ;
        \\        RECT 0 0 0.2 1 ;
        \\    END
        \\    PORT
        \\      LAYER M1 ;
        \\        RECT 1.8 0 2 0.5 ;
        \\        POLYGON 1.8 0.5 2 0.5 2 1 ;
        \\    END
        \\  END A
        \\  PIN B
        \\    PORT
        \\      LAYER M1 ;
        \\        RECT 1 0 1.1 0.1 ;
        \\    END
        \\  END B
        \\END m
        \\END LIBRARY
        \\
    , .{property});
}

// ---- tests ----

test "a macro's must-join property and its pins' ports read as LEF 5.8 writes them" {
    // Oracle: LEF/DEF 5.8 text worked by hand: `PROPERTY
    // LEF58_MUSTJOINALLPORTS "MUSTJOINALLPORTS ;"` marks the macro; pin A
    // has two PORT statements, the first one rectangle, the second a
    // rectangle and a polygon, so its shapes split 0..1 and 1..3; pin B one
    // port. Any other property value is refused. Cross-read: OpenROAD 26Q2
    // `read_lef` on the same pin (two PORTs, a rectangle each) gives two
    // `dbMPin`s, boxes (0, 0, 200, 1000) and (1800, 0, 2000, 1000), and
    // keeps the property as a master property it does not check.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diag: lefdef.Diagnostic = .{};
    var lef: lefdef.Lef = .{};
    try lefdef.readLefInto(arena, try lefText(arena, "  PROPERTY LEF58_MUSTJOINALLPORTS \"MUSTJOINALLPORTS ;\" ;\n"), 1000, &lef, &diag);
    const m = lef.macros.items[0];
    try testing.expect(m.must_join_all_ports);
    try testing.expectEqual(2, m.pins[0].portCount());
    try testing.expectEqualSlices(u32, &.{ 0, 1, 3 }, m.pins[0].port_shapes);
    try testing.expectEqual(1, m.pins[1].portCount());
    var plain: lefdef.Lef = .{};
    try lefdef.readLefInto(arena, try lefText(arena, ""), 1000, &plain, &diag);
    try testing.expect(!plain.macros.items[0].must_join_all_ports);
    var bad: lefdef.Lef = .{};
    try testing.expectError(error.Invalid, lefdef.readLefInto(arena, try lefText(arena, "  PROPERTY LEF58_MUSTJOINALLPORTS \"MUSTJOIN ;\" ;\n"), 1000, &bad, &diag));
    try testing.expect(std.mem.indexOf(u8, diag.message(), "MUSTJOINALLPORTS") != null);
}

test "a must-join pin's ports are placed as the component is" {
    // Oracle: the DEF placement worked by hand: `u1` at (5000, 7000) N
    // moves pin A's first port (0, 0)-(200, 1000) to (5000, 7000)-(5200,
    // 8000), its second's rectangle to (6800, 7000)-(7000, 7500); pin B has
    // one port and is not listed; `u2` of a macro without the property is
    // not listed.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diag: lefdef.Diagnostic = .{};
    var lef: lefdef.Lef = .{};
    try lefdef.readLefInto(arena, try lefText(arena, "  PROPERTY LEF58_MUSTJOINALLPORTS \"MUSTJOINALLPORTS ;\" ;\n"), 1000, &lef, &diag);
    const text = "VERSION 5.8 ;\nDESIGN top ;\nUNITS DISTANCE MICRONS 1000 ;\nDIEAREA ( 0 0 ) ( 20000 20000 ) ;\nCOMPONENTS 1 ;\n- u1 m + PLACED ( 5000 7000 ) N ;\nEND COMPONENTS\nEND DESIGN\n";
    const def = try lefdef.readDef(arena, text, &lef, &diag);
    const ports = try lefdef.mustJoinPorts(arena, &def, &lef, &diag);
    try testing.expectEqual(2, ports.len);
    try testing.expectEqual(0, ports[0].pin);
    try testing.expectEqual(1, ports[1].port);
    try testing.expectEqual([4]i64{ 5000, 7000, 5200, 8000 }, ports[0].shapes[0].bbox());
    try testing.expectEqual(2, ports[1].shapes.len);
    try testing.expectEqual([4]i64{ 6800, 7000, 7000, 7500 }, ports[1].shapes[0].bbox());
    var plain: lefdef.Lef = .{};
    try lefdef.readLefInto(arena, try lefText(arena, ""), 1000, &plain, &diag);
    const none = try lefdef.mustJoinPorts(arena, &(try lefdef.readDef(arena, text, &plain, &diag)), &plain, &diag);
    try testing.expectEqual(0, none.len);
}
