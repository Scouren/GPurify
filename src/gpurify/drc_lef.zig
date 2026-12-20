//! The DRC rules a LEF states for diagonal edges (D03, catalog DRC-038): a
//! routing layer's `DIAGWIDTH`, `DIAGSPACING` and `DIAGMINEDGELENGTH`
//! become `diag_width`, `diag_space` and `diag_edge_length` rules on the
//! deck layer of the same name, written as deck text for the deck to be
//! compiled again with it. A layer the deck already gives a rule of that
//! kind keeps the deck's. In: the LEF, the compiled deck, the DEF's
//! database units per µm. Out: deck text. New.
//!
//! Contents:
//! - `pub const Error`
//! - `pub fn diagonalRulesInto(gpa: Allocator, lef: *const Lef, cd: *const CompiledDeck, strings: *const StrTable, dbu: i64, out: *std.ArrayList(u8)) Error!u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrTable = geom.StrTable;
const LayerId = geom.LayerId;
const ingest = @import("ingest");
const Lef = ingest.lefdef.Lef;
const check = @import("check");
const CompiledDeck = check.deck.compile.CompiledDeck;
const Kind = check.drc.Kind;

/// A value no decimal of at most nine places writes in µm at these units
/// (`BadUnits`), or no memory.
pub const Error = Allocator.Error || error{BadUnits};

/// One LEF statement and the rule it becomes, in `LefLayer.diag` order.
const Lowered = struct { keyword: []const u8, deck: []const u8, kind: Kind };

const lowered = [3]Lowered{
    .{ .keyword = "DIAGWIDTH", .deck = "diag_width", .kind = .diag_width },
    .{ .keyword = "DIAGSPACING", .deck = "diag_space", .kind = .diag_spacing },
    .{ .keyword = "DIAGMINEDGELENGTH", .deck = "diag_edge_length", .kind = .diag_min_edge_length },
};

/// Appends `rule LEF.<layer>.<KEYWORD> <kind>(<layer>) >= <v>um` per
/// stated limit of a routing layer the deck defines and gives no rule of
/// that kind; returns how many.
pub fn diagonalRulesInto(gpa: Allocator, lef: *const Lef, cd: *const CompiledDeck, strings: *const StrTable, dbu: i64, out: *std.ArrayList(u8)) Error!u32 {
    assert(dbu > 0);
    var added: u32 = 0;
    for (lef.layers.items) |l| {
        if (l.kind != .routing) continue;
        const id = cd.deck.layers.id(strings, l.name) orelse continue;
        inline for (lowered, 0..) |low, k| {
            if (l.diag[k]) |v| if (!stated(cd, low.kind, id)) {
                assert(v > 0);
                try out.print(gpa, "rule LEF.{s}.{s} {s}({s}) >= ", .{ l.name, low.keyword, low.deck, l.name });
                try writeMicrons(gpa, out, v, dbu);
                try out.appendSlice(gpa, "um\n");
                added += 1;
            };
        }
    }
    assert(added <= 3 * lef.layers.items.len);
    return added;
}

// ---- private ----

/// Whether the deck has a rule of `kind` on `layer`.
fn stated(cd: *const CompiledDeck, comptime kind: Kind, layer: LayerId) bool {
    for (cd.drc.table(kind).items(.layer)) |l| if (l == layer) return true;
    return false;
}

/// `v / dbu` as an exact decimal: the whole part, then the fewest places.
fn writeMicrons(gpa: Allocator, out: *std.ArrayList(u8), v: i64, dbu: i64) Error!void {
    assert(v > 0 and dbu > 0);
    try out.print(gpa, "{d}", .{@divTrunc(v, dbu)});
    const rem = @rem(v, dbu);
    if (rem == 0) return;
    var scale: i64 = 1;
    for (1..10) |places| {
        scale *= 10;
        if (@rem(rem * scale, dbu) != 0) continue;
        var digits: [16]u8 = undefined;
        const text = std.fmt.bufPrint(&digits, "{d}", .{@divExact(rem * scale, dbu)}) catch unreachable;
        try out.append(gpa, '.');
        for (0..places - text.len) |_| try out.append(gpa, '0');
        try out.appendSlice(gpa, text);
        return;
    }
    return error.BadUnits;
}

// ---- tests ----

const testing = std.testing;

test "a stated diagonal limit becomes the deck rule unless the deck has one" {
    // Oracle: LEF/DEF 5.8 `DIAGWIDTH`, `DIAGSPACING`, `DIAGMINEDGELENGTH`
    // on a routing layer, hand-converted at 2000 units per µm: 0.21 µm is
    // 420 units; the deck's own `diag_space` on met1 keeps the LEF's out;
    // met2 is no deck layer; the rules compile and land on met1.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var strings: StrTable = .empty;
    var diag: check.deck.compile.Diag = .{};
    const deck = "grid 0.5nm\nlayer met1 = gds(68, 20)\nrule own diag_space(met1) >= 100nm\n";
    const grid = try geom.Grid.init(2000);
    const cd = try check.deck.compile.compile(a, a, deck, grid, &strings, &diag);
    var lef: Lef = .{};
    var lex_diag: ingest.lefdef.Diagnostic = .{};
    try ingest.lefdef.readLefInto(a, "LAYER met1\n TYPE ROUTING ;\n DIAGWIDTH 0.21 ;\n DIAGSPACING 0.3 ;\n DIAGMINEDGELENGTH 0.0005 ;\nEND met1\nLAYER met2\n TYPE ROUTING ;\n DIAGWIDTH 0.2 ;\nEND met2\n", 2000, &lef, &lex_diag);
    try testing.expectEqual([3]?i64{ 420, 600, 1 }, lef.layers.items[0].diag);
    var text: std.ArrayList(u8) = .empty;
    try testing.expectEqual(@as(u32, 2), try diagonalRulesInto(a, &lef, &cd, &strings, 2000, &text));
    try testing.expectEqualStrings("rule LEF.met1.DIAGWIDTH diag_width(met1) >= 0.21um\nrule LEF.met1.DIAGMINEDGELENGTH diag_edge_length(met1) >= 0.0005um\n", text.items);
    const both = try std.mem.concat(a, u8, &.{ deck, text.items });
    const again = try check.deck.compile.compile(a, a, both, grid, &strings, &diag);
    try testing.expectEqual(@as(usize, 1), again.drc.table(.diag_width).len);
    try testing.expectEqual(@as(i64, 420), again.drc.table(.diag_width).items(.limit)[0]);
    try testing.expectEqual(@as(i64, 1), again.drc.table(.diag_min_edge_length).items(.limit)[0]);
}
