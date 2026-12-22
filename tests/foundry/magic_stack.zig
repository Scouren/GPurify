//! The well rows of the gf180mcu deck's parasitic stack against the Magic
//! tech file they cite: `resist (<types>)/well <mohm/sq>` of the typical
//! variant, read from the pinned checkout (`open_pdks_magic`). Built only
//! with `-Dcomparison-tests=true`; it fails, never skips, without the
//! checkout.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const pins = @import("pins.zig");
const gpa = testing.allocator;

// ---- private ----

/// The sheet resistance the typical variant (`variants ()`) gives `types`
/// on `plane`, in ohm per square: the file states milliohm per square.
fn sheetOhm(tech: []const u8, types: []const u8) !f64 {
    const marker = "# Resistances are in milliohms per square";
    const from = std.mem.indexOf(u8, tech, marker) orelse return error.TestNoUnits;
    const end = std.mem.indexOfPos(u8, tech, from, "\nvariants ") orelse return error.TestNoVariant;
    var lines = std.mem.tokenizeScalar(u8, tech[from..end], '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t");
        if (!std.mem.eql(u8, words.next() orelse continue, "resist")) continue;
        if (!std.mem.eql(u8, words.next() orelse continue, types)) continue;
        return try std.fmt.parseFloat(f64, words.next() orelse return error.TestNoValue) / 1000;
    }
    std.debug.print("the tech file states no `resist {s}`\n", .{types});
    return error.TestNoRow;
}

// ---- tests ----

test "gf180mcu's well sheet resistances are the pinned Magic tech file's" {
    // Oracle: open_pdks' gf180mcu.tech at the commit tests/foundry/pdks.tsv
    // pins, its typical `resist` lines, whose own comment gives the unit;
    // Metal1's 90 milliohm per square is the deck's 0.09 from the foundry's
    // table 5, which holds the factor of 1000.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try pins.need(a, try pins.checkout(a, "open_pdks_magic"), "gf180mcu/magic/gf180mcu.tech");
    const tech = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .unlimited);
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const deck = try ingest.deck.parseDeck(a, a, gpurify.pdks.gf180mcu, try .init(1000), &strings, &diag);
    for ([_]struct { []const u8, []const u8 }{
        .{ "metal1_con", "(allm1)/metal1" },
        .{ "nwell_con", "(nwell,dnwell)/well" },
        .{ "dnwell", "(nwell,dnwell)/well" },
        .{ "lvpwell_con", "(pwell,isosub)/well" },
    }) |row| {
        const at = @backingInt(deck.layers.id(&strings, row[0]) orelse return error.TestNoLayer);
        errdefer std.debug.print("layer {s}\n", .{row[0]});
        try testing.expectApproxEqRel(try sheetOhm(tech, row[1]), deck.stack.sheet_res_ohm_sq[at], 1e-12);
    }
}
