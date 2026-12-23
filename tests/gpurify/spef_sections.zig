//! Every section of a SPEF file holds a line and stands once in its block
//! (IEEE 1481-1999: `*CAP cap_elem {cap_elem}`, and so for the others). A
//! reader refuses an empty one: OpenSTA takes `*PORTS` before `*DEFINE` as
//! a syntax error. In: the writers' output on layouts written here, and
//! the goldens, which are theirs. Out: the check.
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

/// A heading alone on its line, how the grammar opens each line under it,
/// and what holds it at most once: the document, or one net (`*LOADS`: one
/// driver of a net).
const Section = struct { heading: []const u8, opens: enum { digit, name_index, name, pin, load }, in: enum { document, net } };
const sections = [_]Section{
    .{ .heading = "*NAME_MAP", .opens = .name_index, .in = .document },
    .{ .heading = "*PORTS", .opens = .name, .in = .document },
    .{ .heading = "*PHYSICAL_PORTS", .opens = .name, .in = .document },
    .{ .heading = "*VARIATION_PARAMETERS", .opens = .digit, .in = .document },
    .{ .heading = "*CONN", .opens = .pin, .in = .net },
    .{ .heading = "*CAP", .opens = .digit, .in = .net },
    .{ .heading = "*RES", .opens = .digit, .in = .net },
    .{ .heading = "*INDUC", .opens = .digit, .in = .net },
    .{ .heading = "*LOADS", .opens = .load, .in = .net },
};

/// Fails unless a line of its own kind follows each heading of `text` and
/// no heading repeats in its block; returns how many headings there are. A bare `*WORD` the table lacks is
/// an error too, so a section added to a writer is added here.
pub fn expectSections(text: []const u8) !usize {
    var count: usize = 0;
    var open: ?Section = null;
    // The headings the document, the net or the driver has so far.
    var seen: std.EnumArray(@FieldType(Section, "in"), std.StaticBitSet(sections.len)) = .initFill(.empty);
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
        if (std.mem.startsWith(u8, line, "*SPEF ")) seen = .initFill(.empty);
        for ([_][]const u8{ "*D_NET ", "*R_NET ", "*DRIVER ", "*END" }) |block| if (std.mem.startsWith(u8, line, block)) {
            seen.set(.net, .empty);
        };
        const bare = line[0] == '*' and std.mem.findScalar(u8, line, ' ') == null;
        if (!bare or std.mem.eql(u8, line, "*END") or std.ascii.isDigit(line[1])) continue;
        errdefer std.debug.print("a section unknown, or twice in its block: `{s}`\n", .{line});
        const at = for (sections, 0..) |s, k| {
            if (std.mem.eql(u8, line, s.heading)) break k;
        } else return error.TestUnexpectedResult;
        const block = seen.getPtr(sections[at].in);
        try testing.expect(!block.isSet(at));
        block.set(at);
        open = sections[at];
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

test "a written SPEF has no empty or repeated section, flat or by cell, with labels or none" {
    // Oracle: the grammar of IEEE 1481-1999 (module doc). Three wires a
    // cell, twice; alone, no net has a label or leaves its cell, so there
    // is no port anywhere. Then the top joins the outer wires, out of the
    // middle one's reach and each under a label: two ports of the top's
    // and, where the middle wire couples, two of the cell's. No net has an inductance, and a lone region no
    // resistance.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cell: gds.Structure = .{ .name = "wires", .rects = &.{ .{ 1, 0, .{ 0, 0, 2000, 200 } }, .{ 1, 0, .{ -1500, 500, 3500, 700 } }, .{ 1, 0, .{ -1500, -500, 3500, -300 } } } };
    const refs = [_]gds.Placement{ .{ .cell = "wires" }, .{ .cell = "wires", .at = .{ 9000, 0 } } };
    const alone: gds.Structure = .{ .name = "top", .refs = &refs };
    const joined: gds.Structure = .{ .name = "top", .refs = &refs, .rects = &.{ .{ 1, 0, .{ 3200, 500, 7900, 700 } }, .{ 1, 0, .{ 3200, -500, 7900, -300 } } }, .texts = &.{ .{ 1, 0, 5000, 600, "SIG" }, .{ 1, 0, 5000, -400, "LOW" } } };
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
        // The cell's document, then the top's.
        try testing.expectEqual(@as(usize, if (labels) 2 else 0), std.mem.count(u8, cells, "*PORTS\n"));
    }
}

test "no golden SPEF has an empty or repeated section" {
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
