//! GPurify's OASIS against KLayout's, both ways, on every GDSII fixture
//! under tests/fixtures. Built only with `-Dcomparison-tests=true`; it
//! fails, never skips, when `klayout` is not on `PATH`.
//!
//! Oracles:
//! - KLayout as the independent writer: each fixture written by KLayout as
//!   OASIS in four save modes (no compression; strict tables at the end;
//!   CBLOCKs at compression 10; standard properties and bounding boxes)
//!   loads in GPurify to the shapes and texts it loads from the GDSII.
//! - KLayout as the independent reader: GPurify's OASIS of each fixture,
//!   read by KLayout, XORs empty against KLayout's reading of the GDSII on
//!   every layer, and places the same texts.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const geom = @import("geom");
const ingest = @import("ingest");
const flat = @import("../../ingest/oasis/root.zig").flat;
const oracle = @import("testgen").oracle;
const gpa = testing.allocator;
const io = testing.io;

const modes = [_][]const u8{ "plain", "strict", "packed", "props" };

/// Bound on one KLayout run over every fixture, seconds.
const limit_s = 1800;

/// Writes each `<gds>\t<stem>` of `$list` as `<stem>.<mode>.oas` beside
/// the list, in the save modes of tests/fixtures/oasis/convert.rb.
const convert_rb =
    \\modes = { "plain" => [0, false, false, 0], "strict" => [2, false, true, 0],
    \\          "packed" => [10, true, true, 0], "props" => [1, true, false, 2] }
    \\dir = File.dirname($list)
    \\n = 0
    \\File.readlines($list).each do |line|
    \\  src, stem = line.chomp.split("\t")
    \\  ly = RBA::Layout.new
    \\  ly.read(src)
    \\  modes.each do |name, (level, cblocks, strict, std)|
    \\    o = RBA::SaveLayoutOptions.new
    \\    o.format = "OASIS"
    \\    o.oasis_compression_level = level
    \\    o.oasis_write_cblocks = cblocks
    \\    o.oasis_strict_mode = strict
    \\    o.oasis_write_std_properties = std
    \\    o.oasis_write_cell_bounding_boxes = std > 0
    \\    ly.write(File.join(dir, "#{stem}.#{name}.oas"), o)
    \\    n += 1
    \\  end
    \\end
    \\puts "converted #{n}"
    \\
;

/// For each `<gds>\t<oas>` of `$list`: every layer's XOR of the two
/// readings, flattened, and their placed texts; prints a line per
/// difference, then how many pairs it checked.
const xor_rb =
    \\def flat(ly)
    \\  shapes = {}
    \\  texts = []
    \\  ly.layer_indexes.each do |li|
    \\    info = ly.get_info(li)
    \\    key = "#{info.layer}/#{info.datatype}"
    \\    r = RBA::Region.new
    \\    ly.top_cells.each do |top|
    \\      r.insert(top.begin_shapes_rec(li))
    \\      it = top.begin_shapes_rec(li)
    \\      while !it.at_end?
    \\        if it.shape.is_text?
    \\          t = it.shape.text.transformed(it.trans)
    \\          texts << "#{key} #{t.string} #{t.x},#{t.y}"
    \\        end
    \\        it.next
    \\      end
    \\    end
    \\    shapes[key] = r
    \\  end
    \\  [shapes, texts.sort]
    \\end
    \\n = 0
    \\File.readlines($list).each do |line|
    \\  a, b = line.chomp.split("\t")
    \\  la = RBA::Layout.new
    \\  la.read(a)
    \\  lb = RBA::Layout.new
    \\  begin
    \\    lb.read(b)
    \\  rescue => e
    \\    puts "ERROR #{a}: #{e}"
    \\    next
    \\  end
    \\  puts "DBU #{a}" if la.dbu != lb.dbu
    \\  sa, ta = flat(la)
    \\  sb, tb = flat(lb)
    \\  (sa.keys | sb.keys).each do |k|
    \\    x = (sa[k] || RBA::Region.new) ^ (sb[k] || RBA::Region.new)
    \\    puts "DIFF #{a} #{k} #{x.count}" unless x.is_empty?
    \\  end
    \\  puts "TEXT #{a}" if ta != tb
    \\  n += 1
    \\end
    \\puts "checked #{n}"
    \\
;

// ---- private ----

/// Every GDSII fixture, as paths under the repository root, sorted.
fn gdsFixtures(arena: Allocator) ![][]const u8 {
    const root = try std.fmt.allocPrint(arena, "{s}/tests/fixtures", .{paths.root});
    var dir = try std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true });
    defer dir.close(io);
    var walker = try dir.walk(arena);
    defer walker.deinit();
    var out: std.ArrayList([]const u8) = .empty;
    while (try walker.next(io)) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.path, ".gds")) try out.append(arena, try std.fmt.allocPrint(arena, "{s}/{s}", .{ root, entry.path }));
    }
    std.mem.sort([]const u8, out.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    return out.items;
}

/// Runs KLayout on `script` (written to `dir`) with `$list` the file
/// `list` there, through the one tool runner (`testgen.oracle.run`: a
/// missing, failed or overlong run is an error after printing its output);
/// its stdout.
fn klayout(arena: Allocator, dir: std.Io.Dir, dir_path: []const u8, script: []const u8, list: []const u8) ![]const u8 {
    try dir.writeFile(io, .{ .sub_path = "script.rb", .data = script });
    const list_arg = try std.fmt.allocPrint(arena, "list={s}/{s}", .{ dir_path, list });
    var diag: oracle.Diagnostic = .{};
    const out = try oracle.run(arena, io, dir, &.{ "klayout", "-b", "-rd", list_arg, "-r", "script.rb" }, limit_s, &diag);
    std.debug.assert(diag.term != null and diag.term.?.success());
    return out;
}

/// What GPurify draws from `bytes` (flat.zig's lines), or its refusal.
fn drawn(arena: Allocator, bytes: []const u8) !union(enum) { lines: [][]const u8, refused: anyerror } {
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: ingest.gds.Diagnostic = .{};
    var lib = ingest.gds.Library.parse(gpa, bytes, &strings, &diag) catch |err| return .{ .refused = err };
    defer lib.deinit(gpa);
    return .{ .lines = try flat.linesOf(arena, &lib, &strings) };
}

// ---- tests ----

test "KLayout's OASIS of every fixture, in every save mode, draws what the GDSII draws" {
    // Oracle: KLayout as the independent writer (module doc).
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const tmp_path = try std.fmt.allocPrint(arena, "{s}/.zig-cache/tmp/{s}", .{ paths.root, tmp.sub_path });
    const sources = try gdsFixtures(arena);
    var list: std.Io.Writer.Allocating = .init(arena);
    for (sources, 0..) |src, i| try list.writer.print("{s}\t{d}\n", .{ src, i });
    try tmp.dir.writeFile(io, .{ .sub_path = "list.txt", .data = list.written() });
    const out = try klayout(arena, tmp.dir, tmp_path, convert_rb, "list.txt");
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "converted {d}\n", .{sources.len * modes.len}), out);
    var broken: std.ArrayList([]const u8) = .empty;
    for (sources, 0..) |src, i| {
        const want = try drawn(arena, try std.Io.Dir.cwd().readFileAlloc(io, src, arena, .unlimited));
        for (modes) |mode| {
            const name = try std.fmt.allocPrint(arena, "{d}.{s}.oas", .{ i, mode });
            const got = try drawn(arena, try tmp.dir.readFileAlloc(io, name, arena, .unlimited));
            const same = switch (want) {
                .refused => got == .refused,
                .lines => |w| got == .lines and w.len == got.lines.len and for (w, got.lines) |a, b| {
                    if (!std.mem.eql(u8, a, b)) break false;
                } else true,
            };
            if (!same) try broken.append(arena, try std.fmt.allocPrint(arena, "{s} ({s})", .{ src, mode }));
        }
    }
    if (broken.items.len > 0) {
        std.debug.print("KLayout's OASIS draws otherwise:\n{s}\n", .{try std.mem.join(arena, "\n", broken.items)});
        return error.TestExpectedEqual;
    }
}

test "KLayout reads GPurify's OASIS of every fixture as the GDSII, XOR empty" {
    // Oracle: KLayout as the independent reader (module doc).
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const tmp_path = try std.fmt.allocPrint(arena, "{s}/.zig-cache/tmp/{s}", .{ paths.root, tmp.sub_path });
    var list: std.Io.Writer.Allocating = .init(arena);
    var written: usize = 0;
    for (try gdsFixtures(arena), 0..) |src, i| {
        const stream = try std.Io.Dir.cwd().readFileAlloc(io, src, arena, .unlimited);
        var diag: ingest.gds.Diagnostic = .{};
        // Every fixture is written: one that is not fails, never skips.
        const bytes = ingest.oasis.fromGds(arena, stream, &diag) catch |err| {
            std.debug.print("{s}: not written ({t})\n", .{ src, err });
            return err;
        };
        const name = try std.fmt.allocPrint(arena, "{d}.oas", .{i});
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = bytes });
        try list.writer.print("{s}\t{s}/{s}\n", .{ src, tmp_path, name });
        written += 1;
    }
    try tmp.dir.writeFile(io, .{ .sub_path = "list.txt", .data = list.written() });
    const out = try klayout(arena, tmp.dir, tmp_path, xor_rb, "list.txt");
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "checked {d}\n", .{written}), out);
}
