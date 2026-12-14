//! Hierarchical LVS (report ids L22, S02; catalog LVS-010, LVS-017)
//! against Netgen 1.5's hierarchical comparison, cell by cell, on random
//! hierarchies (hier_lvs_gen.zig) without overlapping implants, clean and
//! with one error planted in leaf `LEAF0`. GPurify compares the drawn
//! layout cell by cell with the generator's reference; Netgen compares the
//! generator's own description of what it drew, written as a hierarchical
//! SPICE netlist (every cell a subcircuit, each transistor as drawn), with
//! the same reference. Per case and cell, held to the ledger
//! `tests/xcheck/hier_lvs_netgen.tsv` (values.zig), keyed
//! `<case> <cell> verdict`: 1 match, 2 mismatch, 0 not compared.
//! - Netgen's verdict for a cell is its last comparison of that cell (it
//!   compares a parent again after flattening a failing child into it): a
//!   match when its netlists match without a property error.
//! - GPurify's is the cell pair's own row of the cell pair table: a parent
//!   that compares a failing child by its pins matches when its own
//!   devices and wiring do.
//! Built only with `-Dcomparison-tests=true`; a missing `netgen` fails.
//!
//! The setup is the one tests/gpurify/netgen.zig gives Netgen: `permute
//! default` (source and drain swap, as GPurify's LVS treats them) and `w`
//! and `l` compared at the deck's own 2 %.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const oracle = @import("testgen").oracle;
const values = @import("../foundry/values.zig");
const Problems = @import("../foundry/ledger.zig").Problems;
const gen = @import("hier_lvs_gen.zig");
const extract_test = @import("hier_lvs_extract.zig");
const compare_test = @import("hier_lvs_compare.zig");
const gpa = testing.allocator;
const io = testing.io;

/// Netgen's setup: S/D permutation, then `w` and `l` at the deck's 2 %.
const setup =
    \\permute default
    \\property default
    \\foreach model {nmos pmos} {
    \\  foreach side {-circuit1 -circuit2} {
    \\    catch {property "$side $model" tolerance {w 0.02} {l 0.02}}
    \\  }
    \\}
    \\
;

/// The seeds each planted error is drawn on.
const seeds = 6;

/// One case: what is planted in `LEAF0`, null for none.
const What = ?@FieldType(gen.Planted, "what");

/// The gate net of the planted open, a net of its own in the drawn netlist.
const open_gate = "open_gate";

// ---- private ----

/// `d` as drawn: `gen.spice`'s netlist with each transistor's drawn
/// flavour and width, and under `what == .open` the first transistor of
/// `LEAF0` on a gate net of its own.
fn drawnSpice(a: Allocator, d: *const gen.Design, what: What) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "* hierarchical LVS generator, as drawn\n");
    for (d.cells, 0..) |*c, ci| {
        const top = ci == d.cells.len - 1;
        try out.print(a, ".subckt {s}", .{c.name});
        for (0..c.nets) |n| if (!top or std.mem.startsWith(u8, c.names.items[n], "R")) try out.print(a, " {s}", .{c.names.items[n]});
        try out.append(a, '\n');
        for (c.devs.items, 0..) |dev, k| {
            const opened = what == .open and k == 0 and std.mem.eql(u8, c.name, "LEAF0");
            const gate = if (opened) open_gate else c.names.items[dev.g];
            try out.print(a, "M{d} {s} {s} {s} {s} {s} w={d}n l=150n\n", .{ k, c.names.items[dev.d], gate, c.names.items[dev.s], c.names.items[dev.s], if (dev.p) "pmos" else "nmos", dev.w });
        }
        var at: usize = 0;
        for (c.elem_child.items, 0..) |child, e| {
            try out.print(a, "X{d}", .{e});
            for (0..d.cells[child].nets) |_| {
                try out.print(a, " {s}", .{c.names.items[c.conn.items[at]]});
                at += 1;
            }
            try out.print(a, " {s}\n", .{d.cells[child].name});
        }
        try out.appendSlice(a, ".ends\n");
    }
    return out.items;
}

/// Netgen's verdict for `cell` from its comparison file `summary`: 1 or
/// 2 from its last comparison of the cell, 0 when it compared none.
fn netgenVerdict(summary: []const u8, cell: []const u8) !f64 {
    var verdict: f64 = 0;
    var lines = std.mem.splitScalar(u8, summary, '\n');
    var current = false;
    var budget: u32 = 1 << 20;
    while (lines.next()) |line| : (budget -= 1) {
        assert(budget > 0);
        if (std.mem.startsWith(u8, line, "Circuit 1: ")) {
            var words = std.mem.tokenizeAny(u8, line["Circuit 1: ".len..], " |");
            current = std.mem.eql(u8, words.next() orelse return error.TestNetgenOutput, cell);
            continue;
        }
        if (!current or !std.mem.startsWith(u8, line, "Netlists ")) continue;
        const match = std.mem.startsWith(u8, line, "Netlists match") and std.mem.indexOf(u8, line, "property error") == null;
        verdict = if (match) 1 else 2;
        current = false;
    }
    return verdict;
}

/// GPurify's verdict for layout cell `cell` in `c`: its pair's row, 1 or
/// 2, or 0 when no row compares it.
fn ourVerdict(b: *const extract_test.Both, c: *const @import("gpurify").hier_lvs.Compared, cell: []const u8) f64 {
    const names = b.loaded.library.?.cells.items(.name);
    for (c.pairs.layout.items, 0..) |id, p| {
        if (!std.mem.eql(u8, b.loaded.strings.resolve(names[@backingInt(id)]), cell)) continue;
        const row = c.rowOf(@intCast(p));
        if (row == std.math.maxInt(u32)) return 0;
        return if (c.traced[row].verdict == .match) 1 else 2;
    }
    return 0;
}

test "netgen: each cell pair's verdict against Netgen's hierarchical comparison" {
    // Oracle: Netgen 1.5 comparing the generator's description of what it
    // drew with the same reference, hierarchically (the module doc), case
    // by case and cell by cell of tests/xcheck/hier_lvs_netgen.tsv.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    const rel = "tests/xcheck/hier_lvs_netgen.tsv";
    var problems: Problems = .empty;
    const rows = try values.read(a, rel, try root.readFileAlloc(io, rel, a, .unlimited), &problems);
    var measured: std.ArrayList(values.Measured) = .empty;
    var report: std.Io.Writer.Allocating = .init(a);
    const log = &report.writer;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "setup.tcl", .data = setup });
    const cases = [_]What{ null, .width, .flavour, .open };
    for (0..seeds) |seed| for (cases) |what| {
        const planted: ?gen.Planted = if (what) |w| .{ .leaf = 0, .what = w } else null;
        const spec: gen.Spec = .{ .seed = seed, .overlaps = false, .planted = planted };
        const b = try extract_test.loadBoth(a, spec, "");
        const c = try compare_test.compareBoth(a, &b);
        try tmp.dir.writeFile(io, .{ .sub_path = "lay.spice", .data = try drawnSpice(a, &b.design, what) });
        try tmp.dir.writeFile(io, .{ .sub_path = "ref.spice", .data = try gen.spice(a, &b.design) });
        var odiag: oracle.Diagnostic = .{};
        _ = try oracle.run(a, io, tmp.dir, &.{ "netgen", "-batch", "lvs", "lay.spice TOP", "ref.spice TOP", "setup.tcl", "out.txt" }, 600, &odiag);
        const summary = try tmp.dir.readFileAlloc(io, "out.txt", a, .unlimited);
        const case = try a.print("s{d}_{s}", .{ seed, if (what) |w| @tagName(w) else "clean" });
        for (b.design.cells) |*cell| {
            const theirs = try netgenVerdict(summary, cell.name);
            const ours = ourVerdict(&b, &c, cell.name);
            try log.print("{s:<16} {s:<8} netgen {d} ours {d}\n", .{ case, cell.name, theirs, ours });
            try measured.append(a, .{ .key = try a.print("{s} {s} verdict", .{ case, cell.name }), .want = theirs, .tolerance = 1e-9, .got = .{ .value = ours } });
        }
    };
    try values.judgeInto(a, rel, rows, measured.items, &problems);
    if (problems.items.len != 0) std.debug.print("{s}", .{report.written()});
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
