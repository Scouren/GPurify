//! Same-mask conditions (LEF `SAMEMASK`, `LEF58_SPACING ENDOFLINE ...
//! PARALLELSAMEMASK`) on the two-widths table and the end-of-line row:
//! GPurify reads no mask colours there, so a row stating one true is
//! refused at load by the parameter's name, never read as if the
//! condition were absent (`PARALLELSAMEMASK`, which no public text
//! defines, as an undefined condition); stated false, or left out, the
//! row loads as before.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const common = @import("common.zig");
const gpa = common.gpa;

const head = "grid 1nm\nlayer met1 = gds(68, 20)\n";
const two_widths = "rule t two_width_table(met1; width: [0nm, 250nm], prl: [none, 0nm], space: [[150nm, 200nm], [200nm, 250nm]]";
const eol = "rule e eol_space(met1; eol_width: 110nm, within: 50nm, parallel: none, end_to_end: none, side_length: none, opposite_width: none, parallel_more: none, end_prl: none, wrong_dir: none, extension: none, enclose_cut: none";

// ---- private ----

/// Compiles `rule`; the error and the parameter the diagnostic names, or
/// null for a deck that loads.
fn load(rule: []const u8) !?struct { anyerror, []const u8 } {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: check.deck.compile.Diag = .{};
    const text = try std.mem.concat(arena.allocator(), u8, &.{ head, rule, "\n" });
    var deck = check.deck.compile.compile(gpa, arena.allocator(), text, try geom.Grid.init(1000), &strings, &diag) catch |err| {
        return .{ err, try gpa.dupe(u8, diag.rule.param) };
    };
    deck.deinit(gpa);
    return null;
}

// ---- tests ----

test "a same-mask condition stated true is refused by name; false or absent loads" {
    // Oracle: the kinds' contract (docs/src/reference/drc/spacing.md,
    // DRC-027 and DRC-029): no mask colours are read, so the condition
    // cannot be honoured and the row must not load as if it were absent.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // `PARALLELSAMEMASK` no public text defines (D37, DRC-102): refused as
    // an undefined condition, not as one needing masks.
    for ([_]struct { []const u8, []const u8, []const u8, anyerror }{
        .{ two_widths, ", same_mask: true)", "same_mask", error.NeedsMasks },
        .{ eol, ", same_mask: true) >= 100nm", "same_mask", error.NeedsMasks },
        .{ eol, ", parallel_same_mask: true) >= 100nm", "parallel_same_mask", error.UndefinedCondition },
    }) |cs| {
        const got = (try load(try std.mem.concat(a, u8, &.{ cs[0], cs[1] }))) orelse return error.TestExpectedRefusal;
        defer gpa.free(got[1]);
        try testing.expectEqual(cs[3], got[0]);
        try testing.expectEqualStrings(cs[2], got[1]);
    }
    for ([_][2][]const u8{
        .{ two_widths, ")" },
        .{ two_widths, ", same_mask: false)" },
        .{ eol, ") >= 100nm" },
        .{ eol, ", same_mask: none, parallel_same_mask: false) >= 100nm" },
    }) |cs| try testing.expectEqual(null, try load(try std.mem.concat(a, u8, &.{ cs[0], cs[1] })));
}
