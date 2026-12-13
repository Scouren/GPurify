//! The layout read as a stream: `Library.read` through a window, the file
//! delivered a few bytes at a time, and `Library.parse`, against the read
//! of the whole bytes by the record loop as it was before the stream
//! (`reference_gds.zig`), which shares no loop with either; gzip members inflated into the
//! window; the memory a streamed read holds; and `gds.window`'s window
//! reads against the whole layout flattened and filtered by box.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const testgen = @import("testgen");
const paths = @import("paths");
const fx = @import("store_fixture.zig");
const reference = @import("reference_gds.zig");
const gds = ingest.gds;
const Box = gds.window.Box;
const StrTable = geom.StrTable;
const PolyId = geom.PolyId;
const LayerTable = ingest.deck.LayerTable;
const gpa = testing.allocator;
const io = testing.io;

/// Bytes per delivery a read is tried at: one, two primes, and as many as fit.
const chunks = [_]std.Io.Limit{ .limited(1), .limited(7), .limited(13), .unlimited };

/// A hierarchy with every placement a window walk prunes: an array of a
/// leaf, a reflected, turned and magnified reference, a turned array of
/// a row whose steps are turned too, root texts, and a second root.
const hierarchy = [_]testgen.gds.Structure{
    .{ .name = "LEAF", .rects = &.{ .{ 1, 0, .{ 0, 0, 100, 50 } }, .{ 2, 0, .{ 20, 10, 60, 40 } } }, .polys = &.{.{ 1, 0, &.{ .{ 0, 60 }, .{ 80, 60 }, .{ 80, 90 }, .{ 30, 90 }, .{ 30, 120 }, .{ 0, 120 } } }}, .texts = &.{.{ 1, 0, 5, 5, "SUB" }} },
    .{ .name = "ROW", .rects = &.{.{ 3, 0, .{ -50, -50, 1200, 0 } }}, .refs = &.{
        .{ .cell = "LEAF", .array = .{ .cols = 5, .rows = 3, .col_step = .{ 200, 0 }, .row_step = .{ 0, 150 } } },
        .{ .cell = "LEAF", .reflect = true, .quarter_turns = 1, .mag = 2, .at = .{ 1500, 300 } },
    } },
    .{ .name = "TOP", .refs = &.{
        .{ .cell = "ROW" },
        .{ .cell = "ROW", .reflect = true, .quarter_turns = 3, .at = .{ 5000, -2000 } },
        .{ .cell = "ROW", .quarter_turns = 2, .at = .{ -300, 4000 }, .array = .{ .cols = 2, .rows = 3, .col_step = .{ 0, 1200 }, .row_step = .{ -3000, 0 } } },
    }, .texts = &.{ .{ 1, 0, 10, 10, "A" }, .{ 2, 0, 5000, -2000, "B" }, .{ 3, 0, -9000, 9000, "FAR" } } },
    .{ .name = "LONE", .rects = &.{.{ 2, 0, .{ 7000, 7000, 7100, 7100 } }} },
};

/// One input file: its path under the repository root and its bytes.
const Input = struct { path: []const u8, bytes: []const u8 };

/// A library flattened as a run flattens it, root labels only.
const Flat = struct {
    store: geom.GeometryStore = .empty,
    provenance: ingest.Provenance = .{},
    tags: std.ArrayList(u64) = .empty,

    fn of(lib: *const gds.Library, table: *const LayerTable, strings: *const StrTable) !Flat {
        var f: Flat = .{};
        errdefer f.deinit();
        var diag: gds.Diagnostic = .{};
        try ingest.layout.flattenInto(gpa, lib, table, strings, .reject, .top, &f.store, &f.provenance, &f.tags, &diag);
        return f;
    }

    fn deinit(f: *Flat) void {
        f.store.deinit(gpa);
        f.provenance.deinit(gpa);
        f.tags.deinit(gpa);
    }
};

// ---- private ----

/// Every GDSII and OASIS fixture, and every fuzz regression of the layout
/// readers, in path order, in `arena`.
fn layoutInputs(arena: std.mem.Allocator) ![]const Input {
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var out: std.ArrayList(Input) = .empty;
    for ([_][]const u8{ "tests/fixtures", "tests/fuzz/regressions/gds", "tests/fuzz/regressions/gds_structured" }) |sub| {
        var dir = try root.openDir(io, sub, .{ .iterate = true });
        defer dir.close(io);
        var walker = try dir.walk(arena);
        defer walker.deinit();
        const fixtures = std.mem.eql(u8, sub, "tests/fixtures");
        while (try walker.next(io)) |entry| {
            if (entry.kind != .file) continue;
            if (fixtures and !std.mem.endsWith(u8, entry.basename, ".gds") and !std.mem.endsWith(u8, entry.basename, ".oas")) continue;
            const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ sub, entry.path });
            try out.append(arena, .{ .path = path, .bytes = try entry.dir.readFileAlloc(io, entry.basename, arena, .unlimited) });
        }
    }
    std.mem.sort(Input, out.items, {}, struct {
        fn less(_: void, a: Input, b: Input) bool {
            return std.mem.lessThan(u8, a.path, b.path);
        }
    }.less);
    return out.items;
}

/// The longest whole record `bytes` holds, hopping record lengths from
/// the start until one is under 4 bytes or runs past the end, an odd
/// length included; at least 16, which holds the format probe. A window
/// this long holds every record a read can reach, so a refusal is the
/// record's own, never the window's.
fn longestRecord(bytes: []const u8) usize {
    var longest: usize = 16;
    var at: usize = 0;
    while (at + 4 <= bytes.len) {
        const len = std.mem.readInt(u16, bytes[at..][0..2], .big);
        if (len < 4 or at + len > bytes.len) break;
        longest = @max(longest, len);
        at += len;
    }
    return longest;
}

/// `bytes` with the record at `at` one byte longer (a zero appended to its
/// payload, its length odd), the records after it unmoved; in `gpa`.
fn withOddRecord(bytes: []const u8, at: usize) ![]u8 {
    const len = std.mem.readInt(u16, bytes[at..][0..2], .big);
    const out = try gpa.alloc(u8, bytes.len + 1);
    @memcpy(out[0 .. at + len], bytes[0 .. at + len]);
    out[at + len] = 0;
    @memcpy(out[at + len + 1 ..], bytes[at + len ..]);
    std.mem.writeInt(u16, out[at..][0..2], len + 1, .big);
    return out;
}

/// The offset of the first record of `tag` in `bytes`, or of the record
/// holding byte `inside` when `tag` is null.
fn recordAt(bytes: []const u8, tag: ?u16, inside: usize) usize {
    var at: usize = 0;
    while (at + 4 <= bytes.len) {
        const len = std.mem.readInt(u16, bytes[at..][0..2], .big);
        std.debug.assert(len >= 4);
        if (tag) |t| {
            if (std.mem.readInt(u16, bytes[at + 2 ..][0..2], .big) == t) return at;
        } else if (inside < at + len) return at;
        at += len;
    }
    unreachable; // every caller names a record the library has
}

/// The reference read of the whole bytes: `readGdsBytes`'s format check,
/// then the pre-stream record loop (`reference_gds.parse`) for GDSII, and
/// `Library.parse` for OASIS, whose reader the stream does not touch.
fn wholeRead(bytes: []const u8, strings: *StrTable, diag: *gds.Diagnostic) gds.Error!gds.Library {
    if (ingest.oasis.isOasis(bytes)) return gds.Library.parse(gpa, bytes, strings, diag);
    if (!std.mem.startsWith(u8, bytes, &gds.stream.gds_header)) return error.UnknownFormat;
    return reference.parse(gpa, bytes, strings, diag);
}

/// `bytes` streamed through a `window`-byte buffer, `chunk` bytes per
/// delivery, and read whole by `Library.parse`, each against `wholeRead`:
/// the same library and strings, or the same error and diagnostic.
fn expectSameRead(bytes: []const u8, window: usize, chunk: std.Io.Limit) !void {
    var whole_strings: StrTable = .empty;
    defer whole_strings.deinit(gpa);
    var whole_diag: gds.Diagnostic = .{};
    const whole = wholeRead(bytes, &whole_strings, &whole_diag);
    var a = whole catch |err| return expectRefused(err, &whole_strings, whole_diag, bytes, window, chunk);
    defer a.deinit(gpa);
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: gds.Diagnostic = .{};
    var b = try streamed(bytes, window, chunk, &strings, &diag);
    defer b.deinit(gpa);
    try expectSameLibrary(&a, &b);
    try expectSameStrings(&whole_strings, &strings);
    var parse_strings: StrTable = .empty;
    defer parse_strings.deinit(gpa);
    var c = try gds.Library.parse(gpa, bytes, &parse_strings, &diag);
    defer c.deinit(gpa);
    try expectSameLibrary(&a, &c);
    try expectSameStrings(&whole_strings, &parse_strings);
}

/// The reference refused `bytes` with `err`: the streamed read, and
/// `Library.parse` on bytes in a known format, refuse them alike.
fn expectRefused(err: gds.Error, want_strings: *const StrTable, want_diag: gds.Diagnostic, bytes: []const u8, window: usize, chunk: std.Io.Limit) !void {
    const known = std.mem.startsWith(u8, bytes, &gds.stream.gds_header) or ingest.oasis.isOasis(bytes);
    for ([_]bool{ true, known }, 0..) |run, way| {
        if (!run) continue;
        var strings: StrTable = .empty;
        defer strings.deinit(gpa);
        var diag: gds.Diagnostic = .{};
        const got = if (way == 0) streamed(bytes, window, chunk, &strings, &diag) else gds.Library.parse(gpa, bytes, &strings, &diag);
        if (got) |lib| {
            var accepted = lib;
            accepted.deinit(gpa);
            return error.TestReadAccepted;
        } else |e| {
            try testing.expectEqual(err, e);
            try testing.expectEqualDeep(want_diag, diag);
            try expectSameStrings(want_strings, &strings);
        }
    }
}

/// `bytes` read by `Library.read` through a `window`-byte buffer, `chunk`
/// bytes per delivery.
fn streamed(bytes: []const u8, window: usize, chunk: std.Io.Limit, strings: *StrTable, diag: *gds.Diagnostic) gds.Error!gds.Library {
    const buffer = try gpa.alloc(u8, window);
    defer gpa.free(buffer);
    var reader: testing.Reader = .init(buffer, &.{.{ .buffer = bytes }});
    reader.artificial_limit = chunk;
    return gds.Library.read(gpa, &reader.interface, strings, diag);
}

fn expectSameLibrary(a: *const gds.Library, b: *const gds.Library) !void {
    try testing.expectEqual(a.metres_per_dbu, b.metres_per_dbu);
    try testing.expectEqual(a.cells.len, b.cells.len);
    for (0..a.cells.len) |i| try testing.expectEqual(a.cells.get(i), b.cells.get(i));
    try testing.expectEqual(a.elems.len, b.elems.len);
    for (0..a.elems.len) |i| try testing.expectEqual(a.elems.get(i), b.elems.get(i));
    try testing.expectEqual(a.refs.len, b.refs.len);
    for (0..a.refs.len) |i| try testing.expectEqual(a.refs.get(i), b.refs.get(i));
    try testing.expectEqual(a.texts.len, b.texts.len);
    for (0..a.texts.len) |i| try testing.expectEqual(a.texts.get(i), b.texts.get(i));
    try testing.expectEqualSlices(i64, a.xs.items, b.xs.items);
    try testing.expectEqualSlices(i64, a.ys.items, b.ys.items);
}

fn expectSameStrings(a: *const StrTable, b: *const StrTable) !void {
    try testing.expectEqual(a.count(), b.count());
    for (0..a.count()) |i| try testing.expectEqualStrings(a.resolve(@fromBackingInt(@intCast(i))), b.resolve(@fromBackingInt(@intCast(i))));
}

/// The hierarchy's cells written again and again into one library past
/// one window, in `gpa`.
fn bigLibrary() ![]u8 {
    var rects: std.ArrayList(@typeInfo(@FieldType(testgen.gds.Structure, "rects")).pointer.child) = .empty;
    defer rects.deinit(gpa);
    for (0..4000) |i| {
        const x: i32 = @intCast(i * 10);
        try rects.append(gpa, .{ @intCast(1 + i % 3), 0, .{ x, -x, x + 5, 7 - x } });
    }
    var cells = hierarchy;
    cells[3].rects = rects.items;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try testgen.gds.writeLibrary(gpa, &cells, &out);
    return out.toOwnedSlice(gpa);
}

/// `bytes` as one gzip member, in `gpa`.
fn gzip(bytes: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = try .initCapacity(gpa, 64);
    defer out.deinit();
    var history: [std.compress.flate.max_window_len]u8 = undefined;
    var deflate = try std.compress.flate.Compress.init(&out.writer, &history, .gzip, .default);
    try deflate.writer.writeAll(bytes);
    try deflate.finish();
    return out.toOwnedSlice();
}

/// `file`'s library read through `stream.Layout` as `readFile` reads a
/// file, the file fed 7 bytes at a time.
fn readGzip(file: []const u8) gds.Error!gds.Library {
    const buffers = try gpa.create(gds.stream.Buffers);
    defer gpa.destroy(buffers);
    var reader: testing.Reader = .init(&buffers.file, &.{.{ .buffer = file }});
    reader.artificial_limit = .limited(7);
    var layout: gds.stream.Layout = undefined;
    const r = try layout.open(&reader.interface, buffers);
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: gds.Diagnostic = .{};
    return gds.Library.read(gpa, r, &strings, &diag);
}

/// A library whose one structure holds a rectangle and then `NODE`
/// elements to at least `size` bytes, in `gpa`.
fn nodeFile(size: usize) ![]u8 {
    var head: std.ArrayList(u8) = .empty;
    defer head.deinit(gpa);
    try testgen.gds.writeLibrary(gpa, &.{.{ .name = "N", .rects = &.{.{ 1, 0, .{ 0, 0, 10, 10 } }} }}, &head);
    const endstr = fx.firstEndstr(head.items);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, head.items[0..endstr]);
    while (out.items.len < size) {
        try gds.fixture.record(&out, gpa, 0x1500, &.{}); // NODE
        try gds.fixture.record(&out, gpa, 0x0D02, &.{ 0, 1 }); // LAYER 1
        try gds.fixture.record(&out, gpa, 0x2A02, &.{ 0, 0 }); // NODETYPE 0
        try gds.fixture.record(&out, gpa, 0x1003, &@as([8]u8, @splat(0))); // XY (0, 0)
        try gds.fixture.record(&out, gpa, 0x1100, &.{}); // ENDEL
    }
    try out.appendSlice(gpa, head.items[endstr..]);
    return out.toOwnedSlice(gpa);
}

/// Stream layers 1/0, 2/0 and 3/0 as a deck's drawn layers, in `arena`.
fn layerTable(arena: std.mem.Allocator, strings: *StrTable) !LayerTable {
    const entries = [_]LayerTable.Entry{
        .{ .name = try strings.intern(gpa, "one"), .layer = 1, .datatype = 0 },
        .{ .name = try strings.intern(gpa, "two"), .layer = 2, .datatype = 0 },
        .{ .name = try strings.intern(gpa, "three"), .layer = 3, .datatype = 0 },
    };
    return LayerTable.build(arena, &entries);
}

/// Every window of `windows` (null: a spread over the layout's box) read
/// from `bytes` through one index, against the whole layout flattened and
/// filtered (`expectWindow`).
fn expectWindows(bytes: []const u8, layers: []const [2]u16, windows: ?[]const Box) !void {
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    const table = try layerTable(arena, &strings);
    var diag: gds.Diagnostic = .{};
    var whole_lib = try reference.parse(gpa, bytes, &strings, &diag);
    defer whole_lib.deinit(gpa);
    var whole = try Flat.of(&whole_lib, &table, &strings);
    defer whole.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "w.gds", .data = bytes });
    const file = try tmp.dir.openFile(io, "w.gds", .{});
    defer file.close(io);
    const buffer = try gpa.alloc(u8, gds.stream.window_bytes);
    defer gpa.free(buffer);
    var reader = file.reader(io, buffer);
    var index: gds.window.Index = .{};
    defer index.deinit(gpa);
    try gds.window.indexInto(gpa, &reader, &strings, &index, &diag);
    for (windows orelse try spread(arena, &whole.store)) |w| {
        var part: gds.Library = .{};
        defer part.deinit(gpa);
        try gds.window.readWindow(gpa, &index, &reader, w, layers, &strings, &part, &diag);
        var got = try Flat.of(&part, &table, &strings);
        defer got.deinit();
        expectWindow(&whole, &got, &table, w, layers) catch |err| {
            std.debug.print("window {any}\n", .{w});
            return err;
        };
    }
}

/// Windows over `store`'s box: a 4 x 4 grid of it, the whole of it, a
/// box past it, and for its first rows the ring's own box, its low corner
/// alone and a line along its top edge.
fn spread(arena: std.mem.Allocator, store: *const geom.GeometryStore) ![]const Box {
    var all: Box = .empty;
    for (0..store.polyCount()) |i| {
        const b = store.polyBbox(@fromBackingInt(@intCast(i)));
        all = .{ .lo = .{ @min(all.lo[0], b.xlo), @min(all.lo[1], b.ylo) }, .hi = .{ @max(all.hi[0], b.xhi), @max(all.hi[1], b.yhi) } };
    }
    var out: std.ArrayList(Box) = .empty;
    const step = [2]i64{ @divFloor(all.hi[0] - all.lo[0], 4), @divFloor(all.hi[1] - all.lo[1], 4) };
    for (0..4) |i| for (0..4) |j| {
        const lo = [2]i64{ all.lo[0] + @as(i64, @intCast(i)) * step[0], all.lo[1] + @as(i64, @intCast(j)) * step[1] };
        try out.append(arena, .{ .lo = lo, .hi = .{ lo[0] + step[0], lo[1] + step[1] } });
    };
    try out.append(arena, all);
    try out.append(arena, .{ .lo = .{ all.hi[0] + 1, all.lo[1] }, .hi = .{ all.hi[0] + 100, all.hi[1] } });
    for (0..@min(store.polyCount(), 40)) |i| {
        const b = store.polyBbox(@fromBackingInt(@intCast(i)));
        try out.append(arena, .{ .lo = .{ b.xlo, b.ylo }, .hi = .{ b.xhi, b.yhi } });
        try out.append(arena, .{ .lo = .{ b.xlo, b.ylo }, .hi = .{ b.xlo, b.ylo } });
        try out.append(arena, .{ .lo = .{ b.xlo, b.yhi }, .hi = .{ b.xhi, b.yhi } });
    }
    return out.items;
}

/// `got` holds exactly `whole`'s rings on `layers` (any, when empty)
/// whose box touches `w`, in `whole`'s order, and its root labels on
/// them inside `w`.
fn expectWindow(whole: *const Flat, got: *const Flat, table: *const LayerTable, w: Box, layers: []const [2]u16) !void {
    var row: u32 = 0;
    for (0..whole.store.polyCount()) |i| {
        const poly: PolyId = @fromBackingInt(@intCast(i));
        const b = whole.store.polyBbox(poly);
        if (b.xlo > w.hi[0] or b.xhi < w.lo[0] or b.ylo > w.hi[1] or b.yhi < w.lo[1]) continue;
        if (!onLayers(layers, table.streamOf(whole.store.polyLayer(poly)))) continue;
        try testing.expect(row < got.store.polyCount());
        const g: PolyId = @fromBackingInt(row);
        try testing.expectEqual(whole.store.polyLayer(poly), got.store.polyLayer(g));
        try testing.expectEqualSlices(i64, whole.store.polyVerts(poly).xs, got.store.polyVerts(g).xs);
        try testing.expectEqualSlices(i64, whole.store.polyVerts(poly).ys, got.store.polyVerts(g).ys);
        row += 1;
    }
    try testing.expectEqual(row, got.store.polyCount());
    var label: usize = 0;
    const placed = got.provenance.placed;
    for (0..whole.provenance.placed.len) |i| {
        const l = whole.provenance.placed.get(i);
        if (l.x < w.lo[0] or l.x > w.hi[0] or l.y < w.lo[1] or l.y > w.hi[1]) continue;
        if (!onLayers(layers, table.streamOf(l.layer))) continue;
        try testing.expect(label < placed.len);
        try testing.expectEqual(l, placed.get(label));
        label += 1;
    }
    try testing.expectEqual(label, placed.len);
}

fn onLayers(layers: []const [2]u16, pair: [2]u16) bool {
    if (layers.len == 0) return true;
    for (layers) |l| if (l[0] == pair[0] and l[1] == pair[1]) return true;
    return false;
}

test "every layout fixture and fuzz input streams to the tables a whole read gives" {
    // Oracle: differential against the read of the whole bytes by the
    // pre-stream record loop (`reference_gds.parse`, b7aae33's, frozen;
    // it shares no loop with the stream), after `readGdsBytes`'s format
    // check; `Library.parse` is held to it too: the same tables, strings
    // and units, or the same refusal at the same offset, through a window
    // of the longest record, one 7 bytes longer and the production 64 KiB,
    // each fed 1, 7, 13 or any bytes at a time, so every record also
    // arrives split across deliveries.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const inputs = try layoutInputs(state.allocator());
    try testing.expect(inputs.len > 0);
    for (inputs) |in| {
        const longest = longestRecord(in.bytes);
        for ([_]usize{ longest, longest + 7, gds.stream.window_bytes }) |window| for (chunks) |chunk| {
            expectSameRead(in.bytes, window, chunk) catch |err| {
                std.debug.print("{s}: window {d}, chunk {any}\n", .{ in.path, window, chunk });
                return err;
            };
        };
    }
}

test "a layout cut short is refused where the whole read refuses it" {
    // Oracle: differential against the whole read of the same cut bytes:
    // the same error and the same offset. The hand-built hierarchy is cut
    // at every byte; every fixture at every 97th, so cuts land inside
    // records, between them and inside a structure's elements.
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try testgen.gds.writeLibrary(gpa, &hierarchy, &bytes);
    for (0..bytes.items.len) |cut| try expectSameRead(bytes.items[0..cut], longestRecord(bytes.items[0..cut]), .limited(7));
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    for (try layoutInputs(state.allocator())) |in| {
        var cut: usize = 0;
        while (cut < in.bytes.len) : (cut += 97) {
            const part = in.bytes[0..cut];
            expectSameRead(part, longestRecord(part), .limited(13)) catch |err| {
                std.debug.print("{s} cut at {d}\n", .{ in.path, cut });
                return err;
            };
        }
    }
}

test "a record of odd length is refused where the whole read refuses it, wherever it falls" {
    // Oracle: the reference loop (`reference_gds.parse`), and by
    // construction the format: a record's length is even, so the whole read
    // refuses an odd one as `Truncated` at that record's own offset (checked
    // here as the offset the length was changed at). The streamed read and
    // `Library.parse` refuse it alike, through every window and delivery
    // size, with the odd record in the library header (`LIBNAME`), in a
    // structure (`STRNAME`, an element's `XY`), as the last record
    // (`ENDLIB`), and across the 64 KiB window's first refill.
    var small: std.ArrayList(u8) = .empty;
    defer small.deinit(gpa);
    try testgen.gds.writeLibrary(gpa, &hierarchy, &small);
    const big = try bigLibrary();
    defer gpa.free(big);
    const Case = struct { bytes: []const u8, at: usize };
    const cases = [_]Case{
        .{ .bytes = small.items, .at = recordAt(small.items, 0x0206, 0) }, // LIBNAME
        .{ .bytes = small.items, .at = recordAt(small.items, 0x0606, 0) }, // STRNAME
        .{ .bytes = small.items, .at = recordAt(small.items, 0x1003, 0) }, // XY
        .{ .bytes = small.items, .at = recordAt(small.items, 0x0400, 0) }, // ENDLIB
        .{ .bytes = big, .at = recordAt(big, null, gds.stream.window_bytes) },
    };
    for (cases) |c| {
        const odd = try withOddRecord(c.bytes, c.at);
        defer gpa.free(odd);
        var strings: StrTable = .empty;
        defer strings.deinit(gpa);
        var diag: gds.Diagnostic = .{};
        try testing.expectError(error.Truncated, reference.parse(gpa, odd, &strings, &diag));
        try testing.expectEqual(c.at, diag.offset);
        const longest = longestRecord(odd);
        for ([_]usize{ longest, longest + 7, gds.stream.window_bytes }) |window| for (chunks) |chunk| {
            expectSameRead(odd, window, chunk) catch |err| {
                std.debug.print("odd record at {d}: window {d}, chunk {any}\n", .{ c.at, window, chunk });
                return err;
            };
        };
    }
}

test "a gzip layout inflates into the window member by member" {
    // Oracle: differential against the reference loop's read of the plain
    // bytes (`reference_gds.parse`). A
    // library past one window (so the inflated window refills), in one
    // gzip member or two split inside a record, the file fed 7 bytes at a
    // time, reads as the plain bytes; bytes after a member that open no
    // other, and a member cut short, fail the read (`Io`), as the whole
    // inflate did.
    const plain = try bigLibrary();
    defer gpa.free(plain);
    try testing.expect(plain.len > gds.stream.window_bytes);
    const one = try gzip(plain);
    defer gpa.free(one);
    const head = try gzip(plain[0..1001]);
    defer gpa.free(head);
    const tail = try gzip(plain[1001..]);
    defer gpa.free(tail);
    const two = try std.mem.concat(gpa, u8, &.{ head, tail });
    defer gpa.free(two);
    for ([_][]const u8{ plain, one, two }) |file| {
        var strings: StrTable = .empty;
        defer strings.deinit(gpa);
        var diag: gds.Diagnostic = .{};
        var whole = try reference.parse(gpa, plain, &strings, &diag);
        defer whole.deinit(gpa);
        var got = try readGzip(file);
        defer got.deinit(gpa);
        try expectSameLibrary(&whole, &got);
    }
    const garbage = try std.mem.concat(gpa, u8, &.{ one, "not gzip" });
    defer gpa.free(garbage);
    try testing.expectError(error.Io, readGzip(garbage));
    try testing.expectError(error.Io, readGzip(one[0 .. one.len / 2]));
}

test "a streamed read holds one window, whatever the file's length" {
    // Oracle: every byte allocated, counted (`testgen.Counting`). A file of
    // `NODE` elements leaves the library one cell, so a read that holds
    // the file peaks at its length at least (`readGdsBytes`, checked), and
    // one that streams it peaks at the same bytes at 1 MiB and 4 MiB,
    // under four windows.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var peaks: [2]usize = undefined;
    for ([_]usize{ 1 << 20, 4 << 20 }, &peaks) |size, *peak| {
        const bytes = try nodeFile(size);
        defer gpa.free(bytes);
        try tmp.dir.writeFile(io, .{ .sub_path = "nodes.gds", .data = bytes });
        var counting: testgen.Counting = .{ .child = gpa };
        const counted = counting.allocator();
        var strings: StrTable = .empty;
        defer strings.deinit(counted);
        var diag: gds.Diagnostic = .{};
        var lib = try gds.readFile(counted, counted, io, tmp.dir, "nodes.gds", .refuse, &strings, &diag);
        try testing.expectEqual(1, lib.cells.len);
        lib.deinit(counted);
        peak.* = counting.peak;
        var whole: testgen.Counting = .{ .child = gpa };
        const raw = try gds.readGdsBytes(whole.allocator(), io, tmp.dir, "nodes.gds");
        whole.allocator().free(raw);
        try testing.expect(whole.peak >= size);
    }
    try testing.expectEqual(peaks[0], peaks[1]);
    try testing.expect(peaks[1] < 4 * gds.stream.window_bytes);
}

test "a store written, streamed back and written again is the same bytes" {
    // Oracle: round trip. The hierarchy flattened and written as one cell
    // (`testgen.gds.writeStore`), read back 7 bytes at a time, flattened
    // and written again, gives the bytes of the first write.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    const table = try layerTable(state.allocator(), &strings);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try testgen.gds.writeLibrary(gpa, &hierarchy, &bytes);
    var writes: [2]std.ArrayList(u8) = .{ .empty, .empty };
    defer for (&writes) |*w| w.deinit(gpa);
    var input = bytes.items;
    for (&writes) |*out| {
        const buffer = try gpa.alloc(u8, gds.stream.window_bytes);
        defer gpa.free(buffer);
        var reader: testing.Reader = .init(buffer, &.{.{ .buffer = input }});
        reader.artificial_limit = .limited(7);
        var diag: gds.Diagnostic = .{};
        var lib = try gds.Library.read(gpa, &reader.interface, &strings, &diag);
        defer lib.deinit(gpa);
        var flat = try Flat.of(&lib, &table, &strings);
        defer flat.deinit();
        try testgen.gds.writeStore(gpa, &flat.store, &table, "TOP", out);
        input = out.items;
    }
    try testing.expectEqualSlices(u8, writes[0].items, writes[1].items);
}

test "a window reads the shapes and root labels the whole layout places in it" {
    // Oracle: the whole layout flattened (`layout.flattenInto`, which
    // places every array element, no box pruned) and filtered: every ring
    // whose bounding box touches the window, every root label inside it,
    // in the flattener's order. Windows split the layout into a grid, sit
    // on shape edges and corners, cover single shapes and lie outside it,
    // over reflected, turned, magnified and arrayed placements.
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try testgen.gds.writeLibrary(gpa, &hierarchy, &bytes);
    try expectWindows(bytes.items, &.{}, null);
    // One layer only: the others neither read nor placed.
    try expectWindows(bytes.items, &.{.{ 2, 0 }}, null);
}

test "a window over a synthetic layout, placed turned and reflected, reads what the whole one places in it" {
    // Oracle: as above, over `testgen.synth` layouts: tile arrays in
    // blocks in a top, read as generated and under a reflected, turned
    // and moved root; windows are the blocks (on cell boundaries) and
    // boxes inside the tile arrays.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    const s = try testgen.synth.generate(arena, .{ .seed = 3, .shapes = 3000 });
    for ([_]testgen.synth.Transform{ .{}, .{ .reflect = true, .quarter_turns = 1, .offset = .{ 7, -11 } } }) |t| {
        const placed = try testgen.synth.transformed(arena, &s, t);
        var windows: std.ArrayList(Box) = .empty;
        const die = placed.die;
        for (0..placed.blocks) |bx| for (0..placed.blocks) |by| {
            const lo = [2]i64{ die.xlo + @as(i64, @intCast(bx)) * placed.window, die.ylo + @as(i64, @intCast(by)) * placed.window };
            try windows.append(arena, .{ .lo = lo, .hi = .{ lo[0] + placed.window, lo[1] + placed.window } });
            try windows.append(arena, .{ .lo = .{ lo[0] + 1234, lo[1] + 2345 }, .hi = .{ lo[0] + 3456, lo[1] + 2700 } });
        };
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(gpa);
        try testgen.synth.writeGds(gpa, &placed, &bytes);
        try expectWindows(bytes.items, &.{}, windows.items);
    }
}
