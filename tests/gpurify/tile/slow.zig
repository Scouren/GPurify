//! The tiled run past the old flat cap (`-Dslow-tests`): about 3 x 10^8
//! flat shapes, every one read tile by tile from the hierarchy.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const gds = testgen.gds;
const synth = testgen.synth;
const common = @import("../hier_common.zig");
const gpa = testing.allocator;
const io = testing.io;

test "past the flat cap a tiled run reports the synthetic layout's injected violations" {
    // Oracle: the generator's injected list (testgen/synth: each marker is
    // where it drew a defect, never measured), for the four local rules,
    // on a layout of about 3 x 10^8 flat shapes, past 2^28, where the
    // flat run refuses before it allocates; no flat store is built.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const s = try synth.generate(a, .{ .seed = 1, .shapes = 300_000_000 });
    try testing.expect(s.flat_shapes > ingest.layout.max_flat_polygons);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var deck: std.Io.Writer.Allocating = .init(a);
    try synth.scripts.localDeckText(&deck.writer);
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, s.cells, &bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck.written() });
    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, run_arena.allocator(), io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck" }, .{ .checks = .{ .drc = true }, .drc_mode = .tiled, .device = common.cpu(4) }, &.{}, &diag);
    try testing.expect(r.loaded.hierarchy != null);
    const v = &r.outputs.violations;
    const rules = try a.alloc([]const u8, v.len());
    const at = try a.alloc([2]i64, v.len());
    for (rules, at, v.rule.items, v.at.items) |*name, *p, id, point| {
        name.* = try a.dupe(u8, r.loaded.strings.resolve(id));
        p.* = .{ point.x, point.y };
    }
    for (r.outputs.runs.items) |run| try testing.expect(run.outcome == .ran);
    const local = try synth.answer.localOnly(a, s.kind, s.box);
    const expected = try synth.answer.expectedNames(a, local.kind, local.box);
    const got = try synth.answer.foundNames(a, local.kind, local.box, .{ .rule = rules, .at = at });
    try testing.expect(expected.len >= 4);
    try testing.expectEqual(expected.len, got.len);
    for (expected, got) |e, g| try testing.expectEqualStrings(e, g);
}
