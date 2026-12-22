//! The PDKs' own standard cells through the decks as shipped (gap F30):
//! one run per cell with DRC, ERC, LVS and PEX selected, no layer ignored
//! beyond the deck's own lines. In: cells, each a layout, the PDK's netlist
//! and the name of its deck. Out: one line per thing some cell did not pass
//! clean, naming every cell that shows it, for a record file to hold
//! (record.zig). root.zig runs it on the pinned sample in
//! tests/fixtures/pdk_cells; decks.zig runs it on every cell.
//!
//! A line is `<pdk> <check> <what> <cells>`, tab-separated. `what` is
//! `flags <rule>`, `refuses <rule>`, `skips <rule>`, `stage <why>`,
//! `verdict <verdict>`, `no netlist` or `error <name>` (the run made no
//! report); one line more per PDK is `<pdk> cells files <n>, cells <n>,
//! compared <n>` with every cell's name: the layout files the cells came
//! from, the cells, and those whose netlist LVS compared. Otherwise
//! `cells` is the names, `*` for every cell of the PDK, or
//! `* but <names>` when that is shorter. A rule skipped for want of design
//! intent is not a line: a cell has none.
//!
//! Contents:
//! - `pub const Cell = struct`
//! - `pub fn linesInto(gpa: Allocator, arena: Allocator, pdk: []const u8, files: usize, cells: []const Cell, out: *std.ArrayList([]const u8)) !void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const gpurify = @import("gpurify");
const io = testing.io;

/// One cell to run: `layout` is absolute, `netlist` the text holding the
/// subcircuit `name` and all it calls, null when the PDK has none.
pub const Cell = struct {
    name: []const u8,
    layout: []const u8,
    netlist: ?[]const u8,
};

/// What each cell showed: `<check>\t<what>` → the cells, in run order.
const Seen = std.StringArrayHashMapUnmanaged(std.ArrayList([]const u8));

/// Runs every cell under the deck GPurify ships as `pdk` and appends its
/// lines, in no fixed order; `files` is the layout files they came from.
/// Asserts the cells' names distinct.
pub fn linesInto(gpa: Allocator, arena: Allocator, pdk: []const u8, files: usize, cells: []const Cell, out: *std.ArrayList([]const u8)) !void {
    assert(cells.len != 0 and files != 0);
    for (cells, 0..) |cell, k| for (cells[0..k]) |before| assert(!std.mem.eql(u8, before.name, cell.name));
    var seen: Seen = .empty;
    var compared: usize = 0;
    var names: std.ArrayList([]const u8) = .empty;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for (cells) |cell| {
        var run_arena: std.heap.ArenaAllocator = .init(gpa);
        defer run_arena.deinit();
        compared += @intFromBool(try runInto(gpa, run_arena.allocator(), arena, tmp.dir, pdk, cell, &seen));
        try names.append(arena, cell.name);
    }
    try out.append(arena, try std.fmt.allocPrint(arena, "{s}\tcells\tfiles {d}, cells {d}, compared {d}\t{s}", .{ pdk, files, cells.len, compared, try std.mem.join(arena, " ", names.items) }));
    for (seen.keys(), seen.values()) |what, shown| {
        assert(shown.items.len != 0 and shown.items.len <= cells.len);
        try out.append(arena, try std.fmt.allocPrint(arena, "{s}\t{s}\t{s}", .{ pdk, what, try namesOf(arena, cells, shown.items) }));
    }
}

// ---- private ----

/// Runs `cell` and notes what it showed; whether its netlist was compared.
fn runInto(gpa: Allocator, run_arena: Allocator, arena: Allocator, dir: std.Io.Dir, pdk: []const u8, cell: Cell, seen: *Seen) !bool {
    assert(std.fs.path.isAbsolute(cell.layout));
    const reference = "reference.spice";
    if (cell.netlist) |text| try dir.writeFile(io, .{ .sub_path = reference, .data = try bareUnits(run_arena, text) });
    var inputs: gpurify.Inputs = .{ .layout = cell.layout, .deck = pdk, .top = .{ .cell = cell.name } };
    if (cell.netlist != null) inputs.reference = &.{reference} else try note(arena, seen, cell.name, "lvs\tno netlist", .{});
    var diag: gpurify.RunDiagnostic = .{};
    var checks: gpurify.Checks = .{ .drc = true, .erc = true, .lvs = cell.netlist != null, .pex = true };
    const r = gpurify.run(gpa, run_arena, io, dir, inputs, .{ .checks = checks }, &gpurify.pdks.decks, &diag) catch |err| again: {
        if (diag.load.stage != .reference) return err;
        // The netlist alone was refused: LVS says so, the rest runs.
        try note(arena, seen, cell.name, "lvs\terror {t}", .{err});
        inputs.reference = &.{};
        checks.lvs = false;
        break :again try gpurify.run(gpa, run_arena, io, dir, inputs, .{ .checks = checks }, &gpurify.pdks.decks, &diag);
    };
    const o = &r.outputs;
    for (o.runs.items, o.run_domain.items) |run, domain| {
        const rule = r.loaded.strings.resolve(run.rule);
        switch (run.outcome) {
            .ran => if (run.violations != 0) try note(arena, seen, cell.name, "{t}\tflags {s}", .{ domain, rule }),
            .refused => try note(arena, seen, cell.name, "{t}\trefuses {s}", .{ domain, rule }),
            .skipped => |why| if (why != .no_design_intent) try note(arena, seen, cell.name, "{t}\tskips {s}", .{ domain, rule }),
        }
    }
    const s = r.summary;
    inline for (.{ "drc", "erc", "lvs", "pex" }) |stage| switch (@field(s, stage)) {
        .ran, .not_selected => {},
        .skipped, .refused => |why| try note(arena, seen, cell.name, stage ++ "\tstage {s}", .{why}),
    };
    const compared = o.lvs orelse return false;
    if (compared.verdict != .match) try note(arena, seen, cell.name, "lvs\tverdict {t}", .{compared.verdict});
    return true;
}

/// Records that `cell` showed `<check>\t<what>`, once.
fn note(arena: Allocator, seen: *Seen, cell: []const u8, comptime fmt: []const u8, a: anytype) !void {
    const slot = try seen.getOrPutValue(arena, try std.fmt.allocPrint(arena, fmt, a), .empty);
    const shown = slot.value_ptr;
    if (shown.items.len != 0 and std.mem.eql(u8, shown.items[shown.items.len - 1], cell)) return;
    try shown.append(arena, cell);
}

/// `shown`, some of `cells` in their order, as the shorter of its names and
/// `* but` the names it lacks.
fn namesOf(arena: Allocator, cells: []const Cell, shown: []const []const u8) ![]const u8 {
    if (shown.len * 2 <= cells.len) return std.mem.join(arena, " ", shown);
    var text: std.ArrayList(u8) = .empty;
    try text.append(arena, '*');
    var at: usize = 0;
    for (cells) |cell| {
        if (at < shown.len and std.mem.eql(u8, shown[at], cell.name)) {
            at += 1;
            continue;
        }
        try text.print(arena, "{s} {s}", .{ if (text.items.len == 1) " but" else "", cell.name });
    }
    assert(at == shown.len);
    return text.items;
}

/// A netlist with each `=<number>u` value written as the bare number it is
/// to a simulator: sky130_fd_sc_hd's netlists state a width of 0.65 um as
/// `w=650000u`, which is 0.65, the number its models scale by 1 um.
/// GPurify reads a value with a suffix as absolute, 0.65 m
/// (docs/src/reference/deck/lvs-controls.md, `netlist_scale`).
fn bareUnits(arena: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var rest = text;
    while (std.mem.findScalar(u8, rest, '=')) |eq| {
        try out.appendSlice(arena, rest[0 .. eq + 1]);
        rest = rest[eq + 1 ..];
        const end = std.mem.indexOfAny(u8, rest, " \t\r\n") orelse rest.len;
        const value = rest[0..end];
        const number = if (value.len > 1 and value[value.len - 1] == 'u') std.fmt.parseFloat(f64, value[0 .. value.len - 1]) catch null else null;
        // A thousand and more: no drawn size is a millimetre.
        if (number != null and number.? >= 1000) try out.print(arena, "{d}", .{number.? / 1e6}) else try out.appendSlice(arena, value);
        rest = rest[end..];
    }
    try out.appendSlice(arena, rest);
    return out.items;
}

// ---- tests ----

test "a huge micro value is written bare, and a drawn size is left alone" {
    // Oracle: hand-worked: 650000 / 1e6 is 0.65 and 1e+06 / 1e6 is 1;
    // 0.13u is a drawn size, `nfet` no number.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings("X0 a b m w=0.65 l=1\nM1 w=0.13u x=nfet\n", try bareUnits(arena.allocator(), "X0 a b m w=650000u l=1e+06u\nM1 w=0.13u x=nfet\n"));
}

test "cells are named by the shorter of the two lists" {
    // Oracle: hand-worked over the cells a, b, c, d.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cells = [_]Cell{
        .{ .name = "a", .layout = "/a", .netlist = null }, .{ .name = "b", .layout = "/b", .netlist = null },
        .{ .name = "c", .layout = "/c", .netlist = null }, .{ .name = "d", .layout = "/d", .netlist = null },
    };
    try testing.expectEqualStrings("a c", try namesOf(a, &cells, &.{ "a", "c" }));
    try testing.expectEqualStrings("* but b", try namesOf(a, &cells, &.{ "a", "c", "d" }));
    try testing.expectEqualStrings("*", try namesOf(a, &cells, &.{ "a", "b", "c", "d" }));
}
