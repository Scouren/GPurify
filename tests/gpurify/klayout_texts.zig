//! Selections by text beside KLayout's, which reads the texts of every
//! cell where they are placed. Built only with `-Dcomparison-tests=true`;
//! it fails, never skips, when `klayout` is not on `PATH`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const testgen = @import("testgen");
const gds = testgen.gds;
const common = @import("hier_common.zig");
const hier_text = @import("hier_text.zig");
const gpa = testing.allocator;
const io = testing.io;

/// One `forbidden` rule per selection: a finding per selected figure,
/// measured by its area.
const deck =
    \\grid 1nm
    \\layer a = gds(1, 0)
    \\layer b = gds(2, 0)
    \\layer v = gds(3, 0)
    \\layer t = gds(9, 0)
    \\rule with forbidden(a.with_text(t, "VDD"))
    \\rule without forbidden(a.without_text(t, "VDD"))
    \\rule any_case forbidden((b or v).with_text(t, "vdd", any_case))
    \\rule glob forbidden((a and b).with_text(t, "?D*"))
    \\rule loose forbidden(t.texts_outside(a))
    \\rule off forbidden((a or b).with_text(t, "no such text"))
    \\
;

/// The deck's selections in KLayout, each written as one line: its name,
/// then the area of each merged figure, ascending. A loose text is a
/// point, counted once where several share a place. The library's top
/// cells, several, go into one, where the flat run puts them.
const script =
    \\ly = RBA::Layout::new
    \\ly.read($input)
    \\tops = ly.top_cells
    \\all = ly.create_cell("ALL")
    \\tops.each { |c| all.insert(RBA::CellInstArray::new(c.cell_index, RBA::Trans::new)) }
    \\source(ly, all)
    \\a, b, v = input(1, 0), input(2, 0), input(3, 0)
    \\t = labels(9, 0)
    \\picked = {
    \\  "with" => a.interacting(t.texts("VDD")),
    \\  "without" => a.not_interacting(t.texts("VDD")),
    \\  "any_case" => (b + v).merged.interacting(t.texts("VDD") + t.texts("vdd")),
    \\  "glob" => (a & b).interacting(t.texts("?D*")),
    \\  "off" => (a + b).merged.interacting(t.texts("no such text")),
    \\}
    \\File.open($out, "w") do |f|
    \\  picked.each { |name, l| f.puts([name, *l.merged.data.each.map(&:area).sort].join(" ")) }
    \\  loose = t.data.not_interacting(a.merged.data).each.map { |x| [x.trans.disp.x, x.trans.disp.y] }.uniq
    \\  f.puts("loose #{loose.size}")
    \\end
    \\
;

// ---- tests ----

test "selections by text keep the figures KLayout keeps, on random hierarchies" {
    // Oracle: KLayout's DRC engine on the same file, flat: `interacting`
    // with the texts of every cell (its `labels` input reads each depth).
    // The hierarchies draw texts in the roots, in children, in turned,
    // mirrored, magnified and arrayed placements, and over siblings'
    // figures. Per selection, the same count of figures of the same areas;
    // of the loose texts the distinct places, since stacked texts are one
    // finding each here and one point in KLayout.
    var kept: usize = 0;
    var loose: usize = 0;
    for (0..24) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const cells = try hier_text.texted(a, 9900 + seed, if (seed % 2 == 0) 4 else 20);
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var bytes: std.ArrayList(u8) = .empty;
        try gds.writeLibrary(a, cells, &bytes);
        try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
        try tmp.dir.writeFile(io, .{ .sub_path = "k.drc", .data = script });
        var diag: testgen.oracle.Diagnostic = .{};
        _ = try testgen.oracle.run(a, io, tmp.dir, &.{ "klayout", "-b", "-r", "k.drc", "-rd", "input=t.gds", "-rd", "out=k.txt" }, 120, &diag);
        const theirs = try tmp.dir.readFileAlloc(io, "k.txt", a, .unlimited);

        const loaded = try common.loadCells(a, cells, deck);
        const both = try common.runBoth(a, &loaded, common.cpu(1));
        try common.expectSame(&loaded.strings, &both);
        var lines = std.mem.tokenizeScalar(u8, theirs, '\n');
        var seen: u32 = 0;
        while (lines.next()) |line| : (seen += 1) {
            const name = line[0 .. std.mem.findScalar(u8, line, ' ') orelse line.len];
            var areas: std.ArrayList(i128) = .empty;
            var places: std.AutoArrayHashMapUnmanaged(geom.Point, void) = .empty;
            for (0..both.flat.len()) |row| {
                const found = both.flat.get(@intCast(row));
                if (!std.mem.eql(u8, loaded.strings.resolve(found.rule), name)) continue;
                try areas.append(a, found.measured.raw);
                try places.put(a, found.at, {});
            }
            std.mem.sort(i128, areas.items, {}, std.sort.asc(i128));
            var ours: std.Io.Writer.Allocating = .init(a);
            try ours.writer.writeAll(name);
            if (std.mem.eql(u8, name, "loose")) {
                try ours.writer.print(" {d}", .{places.count()});
                loose += places.count();
            } else for (areas.items) |x| try ours.writer.print(" {d}", .{x});
            testing.expectEqualStrings(line, ours.written()) catch |err| {
                std.debug.print("seed {d}\n", .{9900 + seed});
                return err;
            };
            if (!std.mem.eql(u8, name, "without") and !std.mem.eql(u8, name, "loose")) kept += areas.items.len;
        }
        try testing.expectEqual(loaded.deck.drc.len(), seen);
    }
    try testing.expect(kept >= 30 and loose >= 30);
}
