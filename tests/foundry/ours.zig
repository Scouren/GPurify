//! The GPurify side of the foundry-ledger harness: the shipped deck on one
//! layout, every stream pair the deck does not declare ignored, DRC only →
//! per rule its outcome and where it flagged. Ported from
//! tests/foundry/main.rs (`ours`).
//!
//! Contents:
//! - `pub const Found = struct`, `pub const Ours`: per rule id, its outcome and flagged points.
//! - `pub fn ours(gpa: Allocator, arena: Allocator, deck: []const u8, gds: []const u8, pairs: []const [2]u16, dir: []const u8) !Ours`: a load or run error is returned as is.
//! - `pub fn ignoring(arena: Allocator, deck: []const u8, pairs: []const [2]u16) ![]const u8`: the deck, those pairs ignored.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const check = @import("check");
const gpurify = @import("gpurify");
const io = testing.io;

/// One rule's run: its outcome and every point it flagged. compare.zig's
/// fallback sets `outcome` to `.refused` on a rule GPurify refused on the
/// layout as drawn, whose points it then takes from the copy without odd
/// polygons, and on every rule of a layout read only from that copy.
pub const Found = struct { outcome: check.report.Outcome, at: std.ArrayList([2]i64) = .empty };

/// Rule id → what it did; ids and points live in the caller's arena.
pub const Ours = std.StringArrayHashMapUnmanaged(Found);

/// Runs the DRC rules of `deck` on `gds` (absolute), the deck extended by
/// `ignore gds(L, D)` for each pair of `pairs` it neither declares nor
/// ignores, written to `<dir>/ours.deck`. A refused load or extraction is
/// `gpurify.run`'s error, returned unchanged.
pub fn ours(gpa: Allocator, arena: Allocator, deck: []const u8, gds: []const u8, pairs: []const [2]u16, dir: []const u8) !Ours {
    assert(std.fs.path.isAbsolute(gds));
    var cwd = try std.Io.Dir.cwd().openDir(io, dir, .{});
    defer cwd.close(io);
    try cwd.writeFile(io, .{ .sub_path = "ours.deck", .data = try ignoring(arena, deck, pairs) });
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, arena, io, cwd, .{ .layout = gds, .deck = "ours.deck" }, .{ .checks = .{ .drc = true } }, &.{}, &diag);
    var found: Ours = .empty;
    for (r.outputs.runs.items) |run| try found.put(arena, r.loaded.strings.resolve(run.rule), .{ .outcome = run.outcome });
    const v = &r.outputs.violations;
    for (v.rule.items, v.at.items) |rule, at| {
        const slot = found.getPtr(r.loaded.strings.resolve(rule)) orelse continue;
        try slot.at.append(arena, .{ at.x, at.y });
    }
    assert(found.count() <= r.outputs.runs.items.len);
    return found;
}

/// `deck` with `ignore gds(L, D)` added for each pair of `pairs` it neither
/// declares nor ignores.
pub fn ignoring(arena: Allocator, deck: []const u8, pairs: []const [2]u16) ![]const u8 {
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const parsed = try ingest.deck.parseDeck(arena, arena, deck, try .init(1000), &strings, &diag);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, deck);
    for (pairs) |p| if (parsed.layers.ofStream(p[0], p[1]) == null and !parsed.layers.isIgnored(p[0], p[1])) {
        try out.print(arena, "\nignore gds({d}, {d})", .{ p[0], p[1] });
    };
    try out.append(arena, '\n');
    assert(out.items.len > deck.len);
    return out.items;
}
