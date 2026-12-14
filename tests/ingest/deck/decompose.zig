//! The multi-patterning split layers (D40, D41, D43): `lele`, `sadp_mask`,
//! `track_mask` and `track_cuts` read their arguments in order, refuse what
//! no public source defines by name, and print back to themselves.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const fx = @import("fixture.zig");
const ok = fx.ok;
const oneError = fx.oneError;

/// One of each split, its arguments in the order the reference states.
const splits =
    \\grid 1nm
    \\layer m1 = gds(1, 0)
    \\layer a = m1.lele(mask: 2, space: 80nm)
    \\layer b = m1.sadp_mask(trim, different: 72nm, same: 120nm, spacer: 24nm, overlay: 6nm)
    \\layer c = m1.track_mask(vertical, saqp, mask: 3, pitch: 32nm, offset: -16nm)
    \\layer d = m1.track_cuts(horizontal, pitch: 40nm, offset: 20nm, extension: 4nm)
    \\
;

// ---- tests ----

test "each split reads its arguments into the derived operation, masks counted from 1" {
    // Oracle: docs/src/reference/drc/multi-patterning.md (Decomposition):
    // the deck's mask k is the engine's k - 1, lengths on the 1 nm grid.
    var o = try fx.runText(splits);
    defer o.deinit();
    try testing.expectEqual(null, o.err);
    const t = &o.d().layers;
    const a = t.op(o.layer("a")).?.decompose.lele;
    try testing.expectEqual(@as(u8, 1), a.mask);
    try testing.expectEqual(@as(i64, 80), a.space);
    const b = t.op(o.layer("b")).?.decompose.sadp;
    try testing.expectEqual(.trim, b.part);
    try testing.expectEqual([4]i64{ 72, 120, 24, 6 }, [4]i64{ b.different, b.same, b.spacer, b.overlay });
    const c = t.op(o.layer("c")).?.decompose.track;
    try testing.expectEqual(.saqp, c.scheme);
    try testing.expectEqual(@as(u8, 2), c.mask);
    try testing.expectEqual(true, c.grid.vertical);
    try testing.expectEqual([2]i64{ 32, -16 }, [2]i64{ c.grid.pitch, c.grid.offset });
    const d = t.op(o.layer("d")).?.decompose.cuts;
    try testing.expectEqual(false, d.grid.vertical);
    try testing.expectEqual([3]i64{ 40, 20, 4 }, [3]i64{ d.grid.pitch, d.grid.offset, d.extension });
}

test "each split prints as written and reads back to the same operation" {
    // Oracle: law (round trip): `print` is the parser's inverse, so the
    // printed deck holds each line as written and parses to equal ops.
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ingest.deck.Diag = .{};
    const src = try ingest.deck.parseSource(a, gpa, splits, try .init(1000), &diag);
    var why: []const u8 = "";
    const printed = try ingest.deck.print(a, &src, try .init(1000), &why);
    var lines = std.mem.splitScalar(u8, splits, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "layer ") or std.mem.indexOf(u8, line, "gds(") != null) continue;
        const expr = line[std.mem.indexOf(u8, line, "= ").? + 2 ..];
        testing.expect(std.mem.indexOf(u8, printed, expr) != null) catch |e| {
            std.debug.print("{s} not in:\n{s}\n", .{ expr, printed });
            return e;
        };
    }
    const again = try ingest.deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expectEqual(src.derived.items.len, again.derived.items.len);
    for (src.derived.items, again.derived.items) |x, y| try testing.expectEqual(x.op, y.op);
}

test "a split refuses what no public source defines, by name" {
    // Oracle: docs/src/reference/drc/multi-patterning.md (Decomposition,
    // Status and limits): `saop` names a form whose track colouring is not
    // public; any other unknown scheme is named as unknown.
    try oneError("layer x = met1.track_mask(horizontal, saop, mask: 1, pitch: 32nm, offset: 0nm)\n", "track scheme `saop` (self-aligned octuple patterning) is refused: its values are not public");
    try oneError("layer x = met1.track_mask(horizontal, lelele, mask: 1, pitch: 32nm, offset: 0nm)\n", "unknown track scheme `lelele`");
}

test "a split checks its arguments" {
    // Oracle: docs/src/reference/drc/multi-patterning.md (Decomposition):
    // two LELE masks, three SAQP masks, `same` at least `different`, the
    // overlay within the spacer, a positive pitch, arguments in order, and
    // a polygon receiver.
    const cases = [_][2][]const u8{
        .{ "layer x = met1.lele(mask: 3, space: 80nm)\n", "splits a layer into masks 1 and 2" },
        .{ "layer x = met1.lele(space: 80nm, mask: 1)\n", "expected `mask:` here" },
        .{ "layer x = met1.track_mask(horizontal, saqp, mask: 4, pitch: 40nm, offset: 0nm)\n", "`saqp` splits a layer into masks 1 to 3" },
        .{ "layer x = met1.track_mask(horizontal, alternate, mask: 3, pitch: 40nm, offset: 0nm)\n", "`alternate` splits a layer into masks 1 to 2" },
        .{ "layer x = met1.sadp_mask(gap, different: 80nm, same: 70nm, spacer: 20nm, overlay: 5nm)\n", "`same` at least `different`" },
        .{ "layer x = met1.sadp_mask(gap, different: 80nm, same: 90nm, spacer: 20nm, overlay: 25nm)\n", "`overlay` from 0 to `spacer`" },
        .{ "layer x = met1.sadp_mask(core, different: 80nm, same: 90nm, spacer: 20nm, overlay: 5nm)\n", "a part: mandrel, gap, spacer or trim" },
        .{ "layer x = met1.track_cuts(diagonal, pitch: 40nm, offset: 0nm, extension: 0nm)\n", "`horizontal` or `vertical`" },
        .{ "layer x = met1.track_cuts(vertical, pitch: 0nm, offset: 0nm, extension: 0nm)\n", "needs a pitch above 0" },
        .{ "layer e = met1.edges()\nlayer x = e.lele(mask: 1, space: 80nm)\n", "`.lele` needs a polygon layer, not edges" },
    };
    for (cases) |c| try oneError(c[0], c[1]);
}

test "a split is a polygon layer a rule reads" {
    // Oracle: docs/src/reference/drc/multi-patterning.md (Decomposition):
    // a mask layer is an ordinary derived layer, and `lele_conflict` is the
    // conflict kind.
    var o = try ok("layer a = met1.lele(mask: 1, space: 80nm)\nrule s space(a) >= 80nm\nrule c lele_conflict(met1) >= 80nm\n");
    defer o.deinit();
    try testing.expect(!o.d().layers.isEdges(o.layer("a")));
    try testing.expectEqualStrings("min_spacing", (try o.rule("s")).kind);
    try testing.expectEqualStrings("lele_conflict", (try o.rule("c")).kind);
}
