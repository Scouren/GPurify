//! Cell edge-type spacing (`def.cell_edge_spacing`, catalog DRC-127) on
//! hand-placed DEF rows: each `LEF58_CELLEDGESPACINGTABLE` option and the
//! `DEFAULT` type, one case per reading, with the errors and warnings the
//! gaps give by hand. def_edges_openroad.zig runs the same cases through
//! OpenROAD's detailed-placement check.
//!
//! Contents: tests only; `cases`, `Case`, `Comp`, `lefText`, `defText`
//! and `ours` are shared with def_edges_openroad.zig.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const gpurify = @import("gpurify");
const gpa = testing.allocator;
const io = testing.io;

/// One placed cell: its macro, lower-left corner in nm and orientation.
pub const Comp = struct { model: []const u8, x: i64, y: i64, orient: []const u8 = "N" };

/// One case: the table's entries after `CELLEDGESPACINGTABLE`, the cells,
/// and the findings by hand, errors then warnings.
pub const Case = struct { name: []const u8, table: []const u8, comps: []const Comp, errors: u32, warnings: u32 = 0 };

/// Each case's gaps, by hand: the first cell's right side is at x = 2000,
/// the second's left side at its x, the other sides 1000 or more away.
pub const cases = [_]Case{
    .{ .name = "plain.gap_400", .table = "EDGETYPE GAP GAP 0.6", .comps = &pair(400), .errors = 1 },
    .{ .name = "plain.gap_600", .table = "EDGETYPE GAP GAP 0.6", .comps = &pair(600), .errors = 0 },
    // EXACT: only a gap of exactly the spacing.
    .{ .name = "exact.gap_600", .table = "EDGETYPE GAP GAP EXACT 0.6", .comps = &pair(600), .errors = 1 },
    .{ .name = "exact.gap_400", .table = "EDGETYPE GAP GAP EXACT 0.6", .comps = &pair(400), .errors = 0 },
    // OPTIONAL and SOFT: a warning, not an error.
    .{ .name = "soft.gap_400", .table = "EDGETYPE GAP GAP SOFT 0.6", .comps = &pair(400), .errors = 0, .warnings = 1 },
    .{ .name = "optional.gap_400", .table = "EDGETYPE GAP GAP OPTIONAL 0.6", .comps = &pair(400), .errors = 0, .warnings = 1 },
    // EXCEPTNONFILLERINBETWEEN: a 0.4 um non-filler fills the 400 nm gap;
    // a 0.4 um filler does not exempt.
    .{ .name = "non_filler.other_between", .table = "EDGETYPE GAP GAP EXCEPTNONFILLERINBETWEEN 0.6", .comps = &.{ pair(400)[0], .{ .model = "OTHER", .x = 2000, .y = 0 }, pair(400)[1] }, .errors = 0 },
    .{ .name = "non_filler.filler_between", .table = "EDGETYPE GAP GAP EXCEPTNONFILLERINBETWEEN 0.6", .comps = &.{ pair(400)[0], .{ .model = "FILL", .x = 2000, .y = 0 }, pair(400)[1] }, .errors = 1 },
    .{ .name = "plain.other_between", .table = "EDGETYPE GAP GAP 0.6", .comps = &.{ pair(400)[0], .{ .model = "OTHER", .x = 2000, .y = 0 }, pair(400)[1] }, .errors = 1 },
    // DEFAULT: the untyped sides. PLAIN has none typed; LGAP its left.
    .{ .name = "default.both_untyped", .table = "EDGETYPE DEFAULT DEFAULT 0.6", .comps = &.{ .{ .model = "PLAIN", .x = 1000, .y = 0 }, .{ .model = "PLAIN", .x = 2400, .y = 0 } }, .errors = 1 },
    .{ .name = "default.typed_untouched", .table = "EDGETYPE DEFAULT DEFAULT 0.6", .comps = &.{ .{ .model = "LGAP", .x = 1000, .y = 0 }, .{ .model = "LGAP", .x = 2400, .y = 0 } }, .errors = 0 },
    .{ .name = "default.beside_typed", .table = "EDGETYPE GAP DEFAULT 0.6", .comps = &.{ .{ .model = "LGAP", .x = 1000, .y = 0 }, .{ .model = "INV", .x = 2400, .y = 0 } }, .errors = 1 },
    .{ .name = "default.typed_pair", .table = "EDGETYPE GAP DEFAULT 0.6", .comps = &.{ .{ .model = "INV", .x = 1000, .y = 0 }, .{ .model = "LGAP", .x = 2400, .y = 0 } }, .errors = 0 },
    // Row 1 is flipped: the second cell's bottom side lies on the first's
    // top, a gap of 0.
    .{ .name = "default.stacked", .table = "EDGETYPE DEFAULT DEFAULT 0.6", .comps = &.{ .{ .model = "PLAIN", .x = 1000, .y = 0 }, .{ .model = "PLAIN", .x = 1000, .y = 2000, .orient = "FS" } }, .errors = 1 },
    .{ .name = "default.filler", .table = "EDGETYPE DEFAULT DEFAULT 0.6", .comps = &.{ .{ .model = "PLAIN", .x = 1000, .y = 0 }, .{ .model = "FILL", .x = 2400, .y = 0 } }, .errors = 0 },
    .{ .name = "default.nodefault", .table = "NODEFAULT EDGETYPE DEFAULT DEFAULT 0.6", .comps = &.{ .{ .model = "PLAIN", .x = 1000, .y = 0 }, .{ .model = "PLAIN", .x = 2400, .y = 0 } }, .errors = 0 },
    // EXCEPTABUTTED: a gap of 0 is exempt.
    .{ .name = "abutted.except", .table = "EDGETYPE GAP GAP EXCEPTABUTTED 0.6", .comps = &pair(0), .errors = 0 },
    .{ .name = "abutted.plain", .table = "EDGETYPE GAP GAP 0.6", .comps = &pair(0), .errors = 1 },
    // The last entry naming a pair decides.
    .{ .name = "last.plain_after_exact", .table = "EDGETYPE GAP GAP EXACT 0.6 EDGETYPE GAP GAP 0.4", .comps = &pair(200), .errors = 1 },
    .{ .name = "last.exact_after_plain", .table = "EDGETYPE GAP GAP 0.4 EDGETYPE GAP GAP EXACT 0.6", .comps = &pair(200), .errors = 0 },
};

/// The library: a 0.2 x 2 um site, the table, and six macros 2 um tall.
pub fn lefText(a: Allocator, table: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a,
        \\VERSION 5.8 ;
        \\BUSBITCHARS "[]" ;
        \\DIVIDERCHAR "/" ;
        \\UNITS
        \\  DATABASE MICRONS 1000 ;
        \\END UNITS
        \\MANUFACTURINGGRID 0.005 ;
        \\PROPERTYDEFINITIONS
        \\  LIBRARY LEF58_CELLEDGESPACINGTABLE STRING "CELLEDGESPACINGTABLE {s} ; " ;
        \\  MACRO LEF58_EDGETYPE STRING ;
        \\END PROPERTYDEFINITIONS
        \\LAYER met1
        \\  TYPE ROUTING ;
        \\  DIRECTION HORIZONTAL ;
        \\  PITCH 0.2 ;
        \\  WIDTH 0.1 ;
        \\END met1
        \\SITE core
        \\  CLASS CORE ;
        \\  SIZE 0.2 BY 2.0 ;
        \\END core
        \\{s}{s}{s}{s}{s}{s}END LIBRARY
        \\
    , .{
        table,
        macro("INV", "1.0", "", "EDGETYPE RIGHT GAP ; EDGETYPE LEFT GAP ;"),
        macro("LGAP", "1.0", "", "EDGETYPE LEFT GAP ;"),
        macro("TB", "1.0", "", "EDGETYPE TOP GAP ; EDGETYPE BOTTOM GAP ;"),
        macro("PLAIN", "1.0", "", null),
        macro("OTHER", "0.4", "", null),
        macro("FILL", "0.4", " SPACER", null),
    });
}

/// Two 20 um rows of `core`, row 1 flipped, and the cells.
pub fn defText(a: Allocator, comps: []const Comp) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    try w.writeAll(
        \\VERSION 5.8 ;
        \\DIVIDERCHAR "/" ;
        \\BUSBITCHARS "[]" ;
        \\DESIGN top ;
        \\UNITS DISTANCE MICRONS 1000 ;
        \\DIEAREA ( 0 0 ) ( 20000 4000 ) ;
        \\ROW r0 core 0 0 N DO 100 BY 1 STEP 200 0 ;
        \\ROW r1 core 0 2000 FS DO 100 BY 1 STEP 200 0 ;
        \\
    );
    try w.print("COMPONENTS {d} ;\n", .{comps.len});
    for (comps, 0..) |c, k| try w.print("  - u{d} {s} + PLACED ( {d} {d} ) {s} ;\n", .{ k, c.model, c.x, c.y, c.orient });
    try w.writeAll("END COMPONENTS\nEND DESIGN\n");
    return out.written();
}

/// GPurify's errors and warnings under `def.cell_edge_spacing`.
pub fn ours(a: Allocator, case: Case) ![2]u32 {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "top.def", .data = try defText(a, case.comps) });
    try tmp.dir.writeFile(io, .{ .sub_path = "tech.lef", .data = try lefText(a, case.table) });
    try tmp.dir.writeFile(io, .{ .sub_path = "top.deck", .data = "grid 1nm\nlayer met1 = gds(1, 0)\n" });
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "top.def", .deck = "top.deck", .lef = &.{"tech.lef"} }, .{ .checks = .{ .drc = true } }, &.{}, &diag);
    const id = r.loaded.strings.get("def.cell_edge_spacing").?;
    var found = [2]u32{ 0, 0 };
    for (0..r.outputs.violations.len()) |k| {
        const v = r.outputs.violations.get(@intCast(k));
        if (v.rule == id) found[@intFromBool(v.severity == .warning)] += 1;
    }
    const run = for (r.outputs.runs.items) |run| (if (run.rule == id) break run) else unreachable;
    assert(run.violations == found[0] + found[1]);
    return found;
}

// ---- private ----

/// Two INV cells (both sides `GAP`, 1 um wide) `g` nm apart in row 0.
fn pair(comptime g: i64) [2]Comp {
    return .{ .{ .model = "INV", .x = 1000, .y = 0 }, .{ .model = "INV", .x = 2000 + g, .y = 0 } };
}

/// A 2 um tall macro `w` um wide on `core`, its `LEF58_EDGETYPE` if any.
fn macro(comptime name: []const u8, comptime w: []const u8, comptime spacer: []const u8, comptime edges: ?[]const u8) []const u8 {
    const prop = if (edges) |e| "  PROPERTY LEF58_EDGETYPE \"" ++ e ++ "\" ;\n" else "";
    return "MACRO " ++ name ++ "\n  CLASS CORE" ++ spacer ++ " ;\n  ORIGIN 0 0 ;\n  SIZE " ++ w ++ " BY 2.0 ;\n  SITE core ;\n" ++ prop ++ "END " ++ name ++ "\n";
}

// ---- tests ----

test "cell edge spacing: each table option and the DEFAULT type, by hand" {
    // Oracle: hand-derived gaps between the placed cells (the cases'
    // comments), each held to the entry's reading: below the spacing an
    // error, EXACT only at it, OPTIONAL and SOFT a warning, a non-filler
    // between or a zero gap under EXCEPTABUTTED exempt, an untyped side a
    // DEFAULT edge unless NODEFAULT, the last entry for a pair deciding.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var wrong: u32 = 0;
    for (cases) |case| {
        const got = try ours(arena.allocator(), case);
        if (got[0] != case.errors or got[1] != case.warnings) {
            std.debug.print("{s}: {d} errors, {d} warnings; by hand {d}, {d}\n", .{ case.name, got[0], got[1], case.errors, case.warnings });
            wrong += 1;
        }
    }
    try testing.expectEqual(0, wrong);
}
