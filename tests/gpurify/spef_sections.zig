//! Every section of a SPEF file holds a line (IEEE 1481-1999: `*CAP
//! cap_elem {cap_elem}`, and so for the others). A reader refuses an empty
//! one: OpenSTA takes `*PORTS` before `*DEFINE` as a syntax error. In: the
//! writers' output on layouts written here, and the goldens, which are
//! theirs. Out: the check.
//!
//! Contents:
//! - `pub fn expectSections(text: []const u8) !usize`

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const gds = @import("testgen").gds;
const paths = @import("paths");
const hier_pex = @import("hier_pex/root.zig");
const io = testing.io;
const ex = gpurify.@"export";

/// A heading alone on its line, and how the grammar opens each line under it.
const Section = struct { heading: []const u8, opens: enum { digit, name_index, name, pin, load } };
const sections = [_]Section{
    .{ .heading = "*NAME_MAP", .opens = .name_index },
    .{ .heading = "*PORTS", .opens = .name },
    .{ .heading = "*PHYSICAL_PORTS", .opens = .name },
    .{ .heading = "*VARIATION_PARAMETERS", .opens = .digit },
    .{ .heading = "*CONN", .opens = .pin },
    .{ .heading = "*CAP", .opens = .digit },
    .{ .heading = "*RES", .opens = .digit },
    .{ .heading = "*INDUC", .opens = .digit },
    .{ .heading = "*LOADS", .opens = .load },
};

/// Fails unless a line of its own kind follows each heading of `text`;
/// returns how many headings there are. A bare `*WORD` the table lacks is
/// an error too, so a section added to a writer is added here.
pub fn expectSections(text: []const u8) !usize {
    var count: usize = 0;
    var open: ?Section = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or std.mem.startsWith(u8, line, "//")) continue;
        if (open) |s| {
            errdefer std.debug.print("`{s}` is followed by `{s}`\n", .{ s.heading, line });
            const second: u8 = if (line.len > 1) line[1] else 0;
            try testing.expect(switch (s.opens) {
                .digit => std.ascii.isDigit(line[0]),
                .name_index => line[0] == '*' and std.ascii.isDigit(second),
                .name => line[0] != '*' or std.ascii.isDigit(second),
                .pin => for ([_][]const u8{ "*P ", "*I ", "*N " }) |p| {
                    if (std.mem.startsWith(u8, line, p)) break true;
                } else false,
                .load => std.mem.startsWith(u8, line, "*RC "),
            });
            open = null;
            continue;
        }
        const bare = line[0] == '*' and std.mem.findScalar(u8, line, ' ') == null;
        if (!bare or std.mem.eql(u8, line, "*END") or std.ascii.isDigit(line[1])) continue;
        errdefer std.debug.print("an unknown section `{s}`\n", .{line});
        open = for (sections) |s| {
            if (std.mem.eql(u8, line, s.heading)) break s;
        } else return error.TestUnexpectedResult;
        count += 1;
    }
    try testing.expectEqual(null, open);
    return count;
}

// ---- private ----

/// The flat SPEF of `run`, its ports where the labels sit.
fn flatOf(a: Allocator, run: *const gpurify.Run) ![]const u8 {
    const network = &run.outputs.parasitics.?;
    const pins = try a.alloc(gpurify.foreign.NodeId, run.extracted.nets.netCount());
    try gpurify.subckt_build.pinNodesInto(a, &run.loaded, &run.extracted, &run.outputs, network, pins);
    const head: ex.Header = .{ .tool_version = "test", .deck_path = "t.deck", .layout_path = "t.gds" };
    var out: std.Io.Writer.Allocating = .init(a);
    var diag: ex.Diagnostic = .{};
    try ex.spef.writeSpef(&out.writer, a, network, .{ .ports = &run.extracted.ports, .strings = &run.loaded.strings, .pin_node = pins }, &head, &diag);
    return out.written();
}

// ---- tests ----

test "a written SPEF has no empty section, flat or by cell, with labels or none" {
    // Oracle: the grammar of IEEE 1481-1999 (module doc). Two wires a
    // cell, twice; alone, no net has a label or leaves its cell, so there
    // is no port anywhere. Then the top joins the upper wires under a
    // label: the top's port, and each cell's where the lower one couples.
    // No net has an inductance, and a lone region no resistance.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cell: gds.Structure = .{ .name = "wires", .rects = &.{ .{ 1, 0, .{ 0, 0, 2000, 200 } }, .{ 1, 0, .{ 0, 500, 2000, 700 } } } };
    const refs = [_]gds.Placement{ .{ .cell = "wires" }, .{ .cell = "wires", .at = .{ 9000, 0 } } };
    const alone: gds.Structure = .{ .name = "top", .refs = &refs };
    const joined: gds.Structure = .{ .name = "top", .refs = &refs, .rects = &.{.{ 1, 0, .{ 0, 500, 11000, 700 } }}, .texts = &.{.{ 1, 0, 5000, 600, "SIG" }} };
    for ([_]gds.Structure{ joined, alone }, [_]bool{ true, false }) |top, labels| {
        errdefer std.debug.print("labels: {}\n", .{labels});
        var bytes: std.ArrayList(u8) = .empty;
        try gds.writeLibrary(a, &.{ cell, top }, &bytes);
        const hier = try hier_pex.runPex(a, bytes.items, hier_pex.deck, true, 1);
        try testing.expectEqual(null, hier.outputs.pex_flat_because);
        const flat = try flatOf(a, &hier);
        const cells = try hier_pex.spefOf(a, &hier);
        try testing.expect(try expectSections(flat) > 0);
        try testing.expect(try expectSections(cells) > 0);
        try testing.expectEqual(labels, std.mem.find(u8, flat, "*CONN\n") != null);
        try testing.expectEqual(labels, std.mem.find(u8, cells, "*PORTS\n") != null);
    }
}

test "no golden SPEF has an empty section" {
    // Oracle: the grammar, as above, on every SPEF the command line writes
    // for the corpus.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var dir = try std.Io.Dir.cwd().openDir(io, try std.fs.path.join(a, &.{ paths.root, "tests/golden/pex" }), .{ .iterate = true });
    defer dir.close(io);
    var files = dir.iterate();
    var seen: usize = 0;
    while (try files.next(io)) |entry| {
        const text = try dir.readFileAlloc(io, entry.name, a, .unlimited);
        const from = std.mem.find(u8, text, "*SPEF \"") orelse continue;
        errdefer std.debug.print("{s}\n", .{entry.name});
        const end = std.mem.findPos(u8, text, from, "--- stderr") orelse text.len;
        _ = try expectSections(text[from..end]);
        seen += 1;
    }
    try testing.expect(seen >= 20);
}
