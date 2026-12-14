//! sky130 lvtn.3b's Magic reading against Magic itself (DRC-055, D21).
//! Each layout of lvtn_cases.zig is written to GDS with an nsdm implant
//! (93/44) over it, so Magic reads its transistors as nfets, and checked by
//! Magic (`drc check`, `drc listall why`) with the sky130A technology file
//! preprocessed here from open_pdks's template by open_pdks's own
//! `preproc.py`, with the definitions its Makefile gives sky130A (checkout
//! `open_pdks_magic`, pinned in tests/foundry/pdks.tsv under
//! `-Dfoundry-root`). Magic's verdict, whether it names lvtn.3b, must equal
//! the ledger tests/xcheck/lvtn_3b_magic.tsv and the deck's Magic reading.
//! Built only with `-Dcomparison-tests=true`; a missing `magic`, `python3`
//! or checkout fails, never skips.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testgen = @import("testgen");
const oracle = testgen.oracle;
const pins = @import("../../foundry/pins.zig");
const common = @import("common.zig");
const cases = @import("lvtn_cases.zig");
const gpa = common.gpa;
const io = testing.io;

/// open_pdks's definitions for sky130A (sky130/Makefile.in `SKY130A_DEFS`),
/// its revision the pinned commit.
const sky130a_defs = [_][]const u8{ "-DTECHNAME=sky130A", "-DREVISION=0ec4fa67", "-DMETAL5", "-DMIM", "-DREDISTRIBUTION" };

/// Reads the layout, checks it in full and prints every violation's
/// reason on one line after `WHY`.
const magic_script =
    \\gds read t.gds
    \\load t
    \\select top cell
    \\drc check
    \\drc catchup
    \\puts "WHY [drc listall why]"
    \\quit -noprompt
    \\
;

/// Bound on one tool run, seconds.
const limit_s = 300;

// ---- private ----

/// The GDS stream pair of a deck layer of lvtn_cases.zig.
fn streamOf(layer: []const u8) [2]u16 {
    assert(layer.len > 0);
    inline for (.{ .{ "diff", 65, 20 }, .{ "poly", 66, 20 }, .{ "lvtn", 125, 44 } }) |m| {
        if (std.mem.eql(u8, layer, m[0])) return .{ m[1], m[2] };
    }
    unreachable; // lvtn_cases.zig draws on these three layers only.
}

/// `shapes` and the nsdm implant as cell `t` of a GDS library.
fn gdsOf(a: Allocator, shapes: []const cases.Rect) ![]const u8 {
    assert(shapes.len > 0);
    const boxes = try a.alloc(struct { u16, u16, [4]i32 }, shapes.len + 1);
    for (shapes, boxes[0..shapes.len]) |r, *b| {
        const s = streamOf(r[0]);
        b.* = .{ s[0], s[1], .{ @intCast(r[1][0]), @intCast(r[1][1]), @intCast(r[1][2]), @intCast(r[1][3]) } };
    }
    boxes[shapes.len] = .{ 93, 44, .{ -200, -200, 4200, 1700 } };
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "t", .rects = boxes }}, &bytes);
    return bytes.items;
}

/// Whether Magic's `drc listall why` line names lvtn.3b.
fn magicFlags(stdout: []const u8) !bool {
    const at = std.mem.indexOf(u8, stdout, "WHY ") orelse return error.NoMagicReport;
    const line = stdout[at..(std.mem.indexOfScalarPos(u8, stdout, at, '\n') orelse stdout.len)];
    assert(line.len >= 4);
    return std.mem.indexOf(u8, line, "(lvtn.3b)") != null;
}

/// A verdict as the ledger writes it.
fn verdict(flagged: bool) []const u8 {
    return if (flagged) "flagged" else "clean";
}

// ---- tests ----

test "lvtn.3b: Magic's verdicts equal the ledger and the deck's Magic reading" {
    // Oracle: Magic itself (the module doc), run on each layout; its
    // verdict must equal the recorded one (the ledger) and the deck's.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const want = try cases.ledger(a);
    const open_pdks = try pins.checkout(a, "open_pdks_magic");
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var pre: std.ArrayList([]const u8) = .empty;
    try pre.appendSlice(a, &.{ "python3", try pins.need(a, open_pdks, "common/preproc.py") });
    try pre.appendSlice(a, &sky130a_defs);
    try pre.appendSlice(a, &.{ try pins.need(a, open_pdks, "sky130/magic/sky130.tech"), "sky130A.tech" });
    var pdiag: oracle.Diagnostic = .{};
    _ = try oracle.run(a, io, tmp.dir, pre.items, limit_s, &pdiag);
    try tmp.dir.writeFile(io, .{ .sub_path = "drc.tcl", .data = magic_script });
    var wrong: usize = 0;
    for (cases.cases, want) |cs, recorded| {
        const shapes = try cases.shapesOf(a, cs);
        try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = try gdsOf(a, shapes) });
        var mdiag: oracle.Diagnostic = .{};
        const stdout = try oracle.run(a, io, tmp.dir, &.{ "magic", "-dnull", "-noconsole", "-rcfile", "/dev/null", "-T", "sky130A.tech", "drc.tcl" }, limit_s, &mdiag);
        const magic = magicFlags(stdout) catch |err| {
            std.debug.print("{s}: Magic printed no DRC report:\n{s}\n{s}\n", .{ cs.name, stdout, mdiag.stderr });
            return err;
        };
        const ours = try cases.flagged(true, shapes);
        if (magic != recorded or ours != magic) {
            std.debug.print("{s}: Magic {s}, the ledger {s}, the deck's Magic reading {s}\n", .{ cs.name, verdict(magic), verdict(recorded), verdict(ours) });
            wrong += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}
