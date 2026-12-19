//! A per-instance power table (`--power`) → heat on the die's thermal map
//! (catalog ERC-E15). In: the table's text, the loaded run (its
//! reference), the extraction and the LVS options. Out: `erc.Heat`, each
//! instance's watts at its layout devices' markers, or the refusal in
//! words.
//!
//! The table is the plain table `--currents` reads (ingest/currents.zig):
//! `#` to the end of a line is a comment, blank lines are skipped, fields
//! are split by spaces, tabs or commas, and the first line names the
//! columns, each once, in any order: `instance` and `power`, watts. An
//! instance names a reference device as `--currents` names one: its
//! flattened name (`x1.mn1`, case-blind) or a name under it.
//!
//! The instances are placed through LVS, as currents are: the comparison
//! must conclude, and match once every instance named is paired (so an
//! instance the layout lacks is refused by its name, not as a mismatch),
//! and an instance's watts are split evenly over the layout
//! devices LVS pairs its reference device with (a reduced parallel or
//! series group shares them), each at the centre of its marker. Refused,
//! each by name: no reference; a comparison that could not be made, did
//! not conclude or found a mismatch; a malformed table (a missing or
//! repeated column, a row of the wrong width, a power that is no finite
//! number at least 0, an instance listed twice); an instance that is no
//! reference device, one `lvs ignore` left out, one LVS left unmatched,
//! and one paired with a black box: the layout lacks it.
//!
//! Contents:
//! - `pub const Row = struct { instance: []const u8, watts: f64 }`
//! - `pub fn parsePower(arena: Allocator, source: []const u8, why: *[]const u8) (Allocator.Error || error{Refused})![]const Row`
//! - `pub fn placePower(scratch: Allocator, run_arena: Allocator, source: []const u8, loaded: *const Loaded, extracted: *const Extracted, options: CompareOptions, why: *[]const u8) (Allocator.Error || error{Refused})!Heat`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Point = geom.Point;
const check = @import("check");
const lvs = check.lvs;
const CompareOptions = lvs.CompareOptions;
const unpaired = lvs.compare.unpaired;
const Heat = check.erc.thermal.out.Heat;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const checks_lvs = @import("checks_lvs.zig");
const currents = @import("currents.zig");

/// One instance's dissipation.
pub const Row = struct { instance: []const u8, watts: f64 };

/// The table's rows in file order (module doc), slices of `source` or of
/// `arena`; `error.Refused` with `why` (in `arena`) on a malformed table.
pub fn parsePower(arena: Allocator, source: []const u8, why: *[]const u8) (Allocator.Error || error{Refused})![]const Row {
    const names = [_][]const u8{ "instance", "power" };
    var at: [names.len]?usize = @splat(null);
    var width: usize = 0;
    var out: std.ArrayList(Row) = .empty;
    var lines = std.mem.splitScalar(u8, source, '\n');
    var line_no: usize = 0;
    while (lines.next()) |raw| {
        line_no += 1;
        const line = std.mem.trim(u8, raw[0 .. std.mem.indexOfScalar(u8, raw, '#') orelse raw.len], " \t\r");
        if (line.len == 0) continue;
        var words = std.mem.tokenizeAny(u8, line, " \t,");
        if (width == 0) {
            while (words.next()) |word| : (width += 1) {
                const k = for (names, 0..) |name, k| {
                    if (std.mem.eql(u8, name, word)) break k;
                } else return refuse(arena, why, "--power: line {d}: unknown column {s}", .{ line_no, word });
                if (at[k] != null) return refuse(arena, why, "--power: line {d}: column {s} is named twice", .{ line_no, word });
                at[k] = width;
            }
            for (names, at) |name, a| if (a == null) return refuse(arena, why, "--power: line {d}: no {s} column", .{ line_no, name });
            continue;
        }
        var fields: [names.len][]const u8 = undefined;
        var count: usize = 0;
        while (words.next()) |word| : (count += 1) {
            if (count == width) return refuse(arena, why, "--power: line {d}: more fields than the {d} columns", .{ line_no, width });
            fields[count] = word;
        }
        if (count != width) return refuse(arena, why, "--power: line {d}: {d} fields, not the {d} columns", .{ line_no, count, width });
        const text = fields[at[1].?];
        const watts = std.fmt.parseFloat(f64, text) catch return refuse(arena, why, "--power: line {d}: power {s} is not a number", .{ line_no, text });
        if (!std.math.isFinite(watts) or watts < 0.0) return refuse(arena, why, "--power: line {d}: power {s} is not a finite number of watts at least 0", .{ line_no, text });
        const instance = fields[at[0].?];
        for (out.items) |r| if (std.ascii.eqlIgnoreCase(r.instance, instance)) return refuse(arena, why, "--power: line {d}: {s} is listed twice", .{ line_no, instance });
        try out.append(arena, .{ .instance = instance, .watts = watts });
    }
    if (width == 0) return refuse(arena, why, "--power: no header line names the columns", .{});
    return out.items;
}

/// The table in `source` placed on the layout (module doc), in `scratch`;
/// `error.Refused` with `why` (in `run_arena`) saying why not.
pub fn placePower(scratch: Allocator, run_arena: Allocator, source: []const u8, loaded: *const Loaded, extracted: *const Extracted, options: CompareOptions, why: *[]const u8) (Allocator.Error || error{Refused})!Heat {
    const rows = try parsePower(run_arena, source, why);
    const reference = if (loaded.reference) |*r| r else return refuse(run_arena, why, "--power needs the reference netlist (--reference): LVS is what places each instance on a layout device", .{});

    var layout: lvs.Graph = .{};
    try checks_lvs.layoutGraph(scratch, loaded, extracted, &layout);
    var ref_graph: lvs.Graph = .{};
    var traced: lvs.Traced = .{};
    var box_owner: []const u32 = &.{};
    if (try checks_lvs.compareInto(scratch, run_arena, loaded, extracted, options, .full, &layout, &ref_graph, &traced, &box_owner)) |cause| return refuse(run_arena, why, "--power: LVS made no comparison to place it through: {s}", .{cause});
    if (traced.verdict == .inconclusive) return refuse(run_arena, why, "--power: LVS did not conclude, so no device pairing places it", .{});
    const first = reference.devicesOf((try reference.top(scratch)).?)[0];
    const names = try currents.deviceNames(scratch, reference, first, ref_graph.deviceCount(), &loaded.strings);
    var by_name: std.StringHashMapUnmanaged(u32) = .empty;
    for (names, 0..) |n, d| try by_name.put(scratch, n, @intCast(d));
    const device_of = try currents.inverse(scratch, ref_graph.deviceCount(), traced.reference_row_start.items, traced.reference_row.items);

    var at: std.ArrayList(Point) = .empty;
    var watts: std.ArrayList(f64) = .empty;
    for (rows) |row| {
        const name = try std.ascii.allocLowerString(scratch, row.instance);
        const d = currents.resolve(&by_name, name) orelse return refuse(run_arena, why, "--power: {s} is no device of the reference, so the layout has no instance to heat", .{row.instance});
        const reduced = device_of[d] orelse return refuse(run_arena, why, "--power: {s} ({s}) is a device `lvs ignore` leaves out, so the layout has no instance to heat", .{ row.instance, names[d] });
        const mate = traced.reference_mate.items[reduced];
        if (mate == unpaired) return refuse(run_arena, why, "--power: {s} ({s}) is a reference device LVS left unmatched, so the layout has no instance to heat", .{ row.instance, names[d] });
        const mates = traced.layoutRowsOf(mate);
        assert(mates.len > 0);
        for (mates) |l| {
            if (l >= extracted.devices.len()) return refuse(run_arena, why, "--power: {s} is paired with a black box, which the layout has no device of to heat", .{row.instance});
            const marker = loaded.store.polyBbox(extracted.devices.marker.items[l]);
            try at.append(scratch, .{ .x = @divFloor(marker.xlo + marker.xhi, 2), .y = @divFloor(marker.ylo + marker.yhi, 2) });
            try watts.append(scratch, row.watts / @as(f64, @floatFromInt(mates.len)));
        }
    }
    // Every instance named is paired; a mismatch elsewhere still puts every
    // pairing in doubt.
    if (traced.verdict == .mismatch) return refuse(run_arena, why, "--power: the layout does not match its reference (LVS found {d} discrepancies), so no device pairing places it", .{traced.found.items.len});
    assert(at.items.len == watts.items.len);
    return .{ .at = at.items, .watts = watts.items };
}

// ---- private ----

fn refuse(arena: Allocator, why: *[]const u8, comptime fmt: []const u8, args: anytype) error{ Refused, OutOfMemory } {
    why.* = try std.fmt.allocPrint(arena, fmt, args);
    return error.Refused;
}

// ---- tests ----

test "a power table reads its columns in any order and refuses by line" {
    // Oracle: the format of this file's header, rows written by hand.
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var why: []const u8 = "";
    const rows = try parsePower(arena, "# watts\npower, instance\n0.001 R12\n\n2.5e-3\tx1.mn1 # a comment\n", &why);
    try std.testing.expectEqual(2, rows.len);
    try std.testing.expectEqualStrings("R12", rows[0].instance);
    try std.testing.expectEqual(0.001, rows[0].watts);
    try std.testing.expectEqualStrings("x1.mn1", rows[1].instance);
    try std.testing.expectEqual(2.5e-3, rows[1].watts);
    for ([_][2][]const u8{
        .{ "instance watts\n", "unknown column watts" },
        .{ "instance\n", "no power column" },
        .{ "instance power\nr1\n", "line 2: 1 fields, not the 2 columns" },
        .{ "instance power\nr1 -1\n", "not a finite number of watts" },
        .{ "instance power\nr1 nan\n", "not a finite number of watts" },
        .{ "instance power\nr1 1\nR1 2\n", "R1 is listed twice" },
        .{ "", "no header line" },
    }) |case| {
        try std.testing.expectError(error.Refused, parsePower(arena, case[0], &why));
        if (std.mem.indexOf(u8, why, case[1]) == null) {
            std.debug.print("{s}: {s}\n", .{ case[0], why });
            return error.TestUnexpectedResult;
        }
    }
}
