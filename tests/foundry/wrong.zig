//! A wrong netlist must not pass: each sampled standard cell whose own
//! netlist the shipped deck matches is compared again with one edit to its
//! first transistor card, and LVS must find every one. In: cells (cells.zig)
//! and the name of their deck. Out: how many cells matched as given, and a
//! line per edit that matched too.
//!
//! The edits (`Edit`): the width half as much again; drain and gate nets
//! traded; the card gone; another model of the same kind.
//!
//! Contents:
//! - `pub const Edit = enum { width, net, missing, model }`
//! - `pub fn missedInto(gpa: Allocator, arena: Allocator, pdk: []const u8, cells: []const Cell, want: usize, missed: *std.ArrayList([]const u8)) !usize`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const gpurify = @import("gpurify");
const Cell = @import("cells.zig").Cell;
const io = testing.io;

pub const Edit = enum { width, net, missing, model };

/// A transistor model of a shipped deck, and another of its kind there.
const other_model = [_][2][]const u8{
    .{ "sky130_fd_pr__nfet_01v8", "sky130_fd_pr__nfet_01v8_lvt" },
    .{ "sky130_fd_pr__pfet_01v8_hvt", "sky130_fd_pr__pfet_01v8" },
    .{ "sky130_fd_pr__special_nfet_01v8", "sky130_fd_pr__nfet_01v8" },
    .{ "nfet_05v0", "nfet_03v3" },
    .{ "pfet_05v0", "pfet_03v3" },
    .{ "sg13_lv_nmos", "sg13_hv_nmos" },
    .{ "sg13_lv_pmos", "sg13_hv_pmos" },
};

/// Runs LVS on `want` cells spread over `cells`, each with its own netlist
/// and with each `Edit` of it, under the deck GPurify ships as `pdk`.
/// Returns how many matched their own netlist; `missed` gets a line for
/// each edited netlist that matched as well. A cell with no transistor
/// card is passed over.
pub fn missedInto(gpa: Allocator, arena: Allocator, pdk: []const u8, cells: []const Cell, want: usize, missed: *std.ArrayList([]const u8)) !usize {
    assert(want != 0);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var with_mos: std.ArrayList(Cell) = .empty;
    for (cells) |cell| if (cell.netlist) |text| if (firstMos(text) != null) try with_mos.append(arena, cell);
    const step = @max(1, with_mos.items.len / want);
    var clean: usize = 0;
    var at: usize = 0;
    while (at < with_mos.items.len and clean < want) : (at += step) {
        const cell = with_mos.items[at];
        if (!try matches(gpa, tmp.dir, pdk, cell, cell.netlist.?)) continue;
        clean += 1;
        for (std.enums.values(Edit)) |edit| {
            const text = try edited(arena, cell.netlist.?, edit);
            if (try matches(gpa, tmp.dir, pdk, cell, text)) try missed.append(arena, try std.fmt.allocPrint(arena, "{s} {s}: {t} edited, still a match", .{ pdk, cell.name, edit }));
        }
    }
    return clean;
}

// ---- private ----

fn matches(gpa: Allocator, dir: std.Io.Dir, pdk: []const u8, cell: Cell, netlist: []const u8) !bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    try dir.writeFile(io, .{ .sub_path = "reference.spice", .data = netlist });
    const inputs: gpurify.Inputs = .{ .layout = cell.layout, .deck = pdk, .top = .{ .cell = cell.name }, .reference = &.{"reference.spice"} };
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, arena.allocator(), io, dir, inputs, .{ .checks = .{ .lvs = true } }, &gpurify.pdks.decks, &diag);
    return r.outputs.lvs.?.verdict == .match;
}

/// The first line of `text` that is a transistor card, as its span.
fn firstMos(text: []const u8) ?[2]usize {
    var at: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| : (at += line.len + 1) {
        if (line.len == 0 or std.mem.findScalar(u8, "XxMm", line[0]) == null) continue;
        if (otherOf(fieldOf(line, 5) orelse continue) != null) return .{ at, at + line.len };
    }
    return null;
}

/// The `n`-th field of `line`, from 0.
fn fieldOf(line: []const u8, n: usize) ?[]const u8 {
    var fields = std.mem.tokenizeAny(u8, line, " \t\r");
    for (0..n) |_| _ = fields.next() orelse return null;
    return fields.next();
}

fn otherOf(model: []const u8) ?[]const u8 {
    for (other_model) |row| if (std.mem.eql(u8, row[0], model)) return row[1];
    return null;
}

/// `text` with its first transistor card changed by `edit`.
fn edited(arena: Allocator, text: []const u8, edit: Edit) ![]const u8 {
    const span = firstMos(text).?;
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, text[0..span[0]]);
    const line = text[span[0]..span[1]];
    var wide = false;
    if (edit == .missing) try out.append(arena, '*');
    var fields = std.mem.tokenizeAny(u8, line, " \t\r");
    var n: usize = 0;
    while (fields.next()) |field| : (n += 1) {
        if (n != 0) try out.append(arena, ' ');
        const swapped = edit == .net and (n == 1 or n == 2);
        if (swapped) {
            try out.appendSlice(arena, fieldOf(line, 3 - n).?);
        } else if (edit == .model and n == 5) {
            try out.appendSlice(arena, otherOf(field).?);
        } else if (edit == .width and field.len > 2 and std.ascii.eqlIgnoreCase(field[0..2], "w=")) {
            // The number, then its suffix, if any, as it stands.
            const end = std.mem.findNone(u8, field[2..], "0123456789.eE+-") orelse field.len - 2;
            const width = try std.fmt.parseFloat(f64, field[2..][0..end]);
            try out.print(arena, "{s}{d}{s}", .{ field[0..2], width * 1.5, field[2 + end ..] });
            wide = true;
        } else try out.appendSlice(arena, field);
    }
    assert(wide == (edit == .width));
    try out.appendSlice(arena, text[span[1]..]);
    return out.items;
}

// ---- tests ----

test "each edit changes the first transistor card alone" {
    // Oracle: hand-worked on a two-transistor inverter: 1.5 times 650000 is
    // 975000 and 1.5 times 1e+06 is 1500000.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const head = "* inv\n.subckt inv G A Y N\n";
    const tail = "\nX1 P A Y B sky130_fd_pr__pfet_01v8_hvt w=1e+06u l=150000u\n.ends\n";
    const text = head ++ "X0 G A Y N sky130_fd_pr__nfet_01v8 w=650000u l=150000u" ++ tail;
    const cases = [_]struct { Edit, []const u8 }{
        .{ .width, "X0 G A Y N sky130_fd_pr__nfet_01v8 w=975000u l=150000u" },
        .{ .net, "X0 A G Y N sky130_fd_pr__nfet_01v8 w=650000u l=150000u" },
        .{ .missing, "*X0 G A Y N sky130_fd_pr__nfet_01v8 w=650000u l=150000u" },
        .{ .model, "X0 G A Y N sky130_fd_pr__nfet_01v8_lvt w=650000u l=150000u" },
    };
    for (cases) |case| try testing.expectEqualStrings(try std.mem.concat(a, u8, &.{ head, case[1], tail }), try edited(a, text, case[0]));
}
