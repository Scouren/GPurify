//! OpenROAD's detailed-placement check (`check_placement`, DPL-0009) as
//! the second checker of cell edge-type spacing: celledge_cases.zig's cases,
//! the same LEF and DEF, and each side's verdict (flagged or clean; a
//! warning counts as flagged). Every case where the two differ is a line
//! of tests/xcheck/openroad_edge_spacing.differences.tsv with its cause;
//! an unrecorded difference, or a recorded one that is gone, fails. Built
//! only with `-Dcomparison-tests=true`; it fails, never skips, when
//! `openroad` is not on `PATH`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const paths = @import("paths");
const testgen = @import("testgen");
const edges = @import("celledge_cases.zig");
const io = testing.io;

const ledger = "tests/xcheck/openroad_edge_spacing.differences.tsv";

// ---- private ----

/// Whether OpenROAD flags the case: the LEF and DEF written to a fresh
/// directory, `check_placement -verbose` run on them, DPL-0009 looked for.
fn theirs(a: Allocator, case: edges.Case) !bool {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "t.lef", .data = try edges.lefText(a, case.table) });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.def", .data = try edges.defText(a, case.comps) });
    try tmp.dir.writeFile(io, .{ .sub_path = "run.tcl", .data = "read_lef t.lef\nread_def t.def\ncatch {check_placement -verbose}\nexit\n" });
    var diag: testgen.oracle.Diagnostic = .{};
    const stdout = try testgen.oracle.run(a, io, tmp.dir, &.{ "openroad", "-no_splash", "-no_init", "-exit", "run.tcl" }, 300, &diag);
    // A LEF or DEF OpenROAD cannot read would leave nothing to check.
    if (std.mem.indexOf(u8, stdout, "ODB-") == null or std.mem.indexOf(u8, stdout, "ODB-0289") != null or std.mem.indexOf(u8, stdout, "LEFPARS") != null) {
        std.debug.print("{s}: openroad did not read the case:\n{s}\n", .{ case.name, stdout });
        return error.TestUnexpectedResult;
    }
    return std.mem.indexOf(u8, stdout, "DPL-0009") != null;
}

fn lessText(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

fn verdict(flagged: bool) []const u8 {
    return if (flagged) "flagged" else "clean";
}

/// The first three columns of a ledger line: what is compared.
fn key(line: []const u8) []const u8 {
    var tabs: usize = 0;
    for (line, 0..) |ch, i| if (ch == '\t') {
        tabs += 1;
        if (tabs == 3) return line[0..i];
    };
    return line;
}

// ---- tests ----

test "cell edge spacing: OpenROAD gives the same verdict but where the ledger says" {
    // Oracle: OpenROAD 26Q2's dpl on the same LEF table and placement, an
    // implementation that shares nothing with GPurify's; each recorded
    // difference names the reading that causes it.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var found: std.ArrayList([]const u8) = .empty;
    for (edges.cases) |case| {
        const g = try edges.ours(a, case);
        const t = try theirs(a, case);
        const flagged = g[0] + g[1] > 0;
        if (flagged != t) try found.append(a, try std.fmt.allocPrint(a, "{s}\t{s}\t{s}", .{ case.name, verdict(flagged), verdict(t) }));
    }
    const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ paths.root, ledger });
    const text = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited);
    var recorded: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| if (line[0] != '#') try recorded.append(a, key(line));
    assert(recorded.items.len <= edges.cases.len);
    std.mem.sort([]const u8, recorded.items, {}, lessText);
    std.mem.sort([]const u8, found.items, {}, lessText);
    var same = recorded.items.len == found.items.len;
    if (same) for (recorded.items, found.items) |r, f| {
        same = same and std.mem.eql(u8, r, f);
    };
    if (!same) {
        std.debug.print("{s} differs from what OpenROAD and GPurify give (case, ours, theirs):\n", .{ledger});
        for (found.items) |f| std.debug.print("  {s}\n", .{f});
        return error.TestUnexpectedResult;
    }
}
