//! A run under `hierarchy` controls (D57): what this build cannot honour
//! (a rule's or a cell's control) refuses every selected check with the
//! reason, never runs flat as if the control were not there; `flat`
//! controls, and the whole-run mode either way (tests/gpurify/
//! hier_flatless.zig), state what it does and change nothing in the
//! report.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const gpurify = @import("gpurify");
const gpa = testing.allocator;
const io = testing.io;

const params_deck = @embedFile("../fixtures/params.deck");

/// The id of params.deck's first rule.
const first_rule = blk: {
    const at = std.mem.indexOf(u8, params_deck, "\nrule ").? + "\nrule ".len;
    break :blk params_deck[at..std.mem.indexOfScalarPos(u8, params_deck, at, ' ').?];
};

// ---- private ----

/// A DRC and ERC run of PEX_COUPLING_C under params.deck with `extra`
/// appended.
fn runWith(a: Allocator, extra: []const u8) !gpurify.Run {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const gds = try std.Io.Dir.cwd().readFileAlloc(io, paths.root ++ "/tests/fixtures/pex/PEX_COUPLING_C.gds", a, .unlimited);
    try tmp.dir.writeFile(io, .{ .sub_path = "top.gds", .data = gds });
    try tmp.dir.writeFile(io, .{ .sub_path = "top.deck", .data = try std.mem.concat(a, u8, &.{ params_deck, extra }) });
    var diag: gpurify.RunDiagnostic = .{};
    return gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "top.gds", .deck = "top.deck" }, .{ .checks = .{ .drc = true, .erc = true } }, &.{}, &diag);
}

fn report(a: Allocator, r: *const gpurify.Run) ![]const u8 {
    const header: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = "deck", .layout_path = "" };
    var out: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &r.outputs.violations, &r.outputs.waived, r.outputs.runs.items, r.outputs.run_domain.items, r.outputs.refusals.items, r.summary);
    return out.written();
}

test "a control the flat engine cannot honour refuses every selected check" {
    // Oracle: the fail-closed rule (docs/src/reference/deck/hierarchy.md):
    // each non-flat form, alone, leaves DRC and ERC refused with a reason
    // naming that statement, no rule run, and the run failed; LVS and PEX,
    // not selected, stay not selected.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const forms = [_][]const u8{
        "hierarchy rule " ++ first_rule ++ " hierarchical",
        "hierarchy cell \"*\" black_box",
        "hierarchy cell \"TOP\" gray_box",
    };
    for (forms) |form| {
        const r = try runWith(a, try std.fmt.allocPrint(a, "{s}\n", .{form}));
        for ([_]gpurify.StageStatus{ r.summary.drc, r.summary.erc }) |s| {
            const why = switch (s) {
                .refused => |why| why,
                else => return error.TestUnexpectedResult,
            };
            const named = try std.fmt.allocPrint(a, "the deck states `{s}`", .{form});
            try testing.expect(std.mem.startsWith(u8, why, named));
        }
        try testing.expect(r.summary.lvs == .not_selected and r.summary.pex == .not_selected);
        try testing.expectEqual(0, r.outputs.runs.items.len);
        try testing.expect(!r.summary.passed());
    }
}

test "flat controls state what the engine does and change nothing" {
    // Oracle: metamorphic relation: `flat` controls (deck, rule and cell),
    // and the deck's `hierarchy hierarchical` alone, appended to a deck
    // give the deck's own report bytes.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const plain = try runWith(a, "");
    const flat = try runWith(a, "hierarchy flat\nhierarchy rule " ++ first_rule ++ " flat\nhierarchy cell \"*\" flat\n");
    try testing.expect(plain.summary.drc == .ran);
    try testing.expectEqualStrings(try report(a, &plain), try report(a, &flat));
    const hierarchical = try runWith(a, "hierarchy hierarchical\n");
    try testing.expectEqualStrings(try report(a, &plain), try report(a, &hierarchical));
}
