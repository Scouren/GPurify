//! A layout that defines a cell name twice, read with every definition
//! kept and settled by the deck's `layout duplicate_cells` policy
//! (`ingest.gds.duplicate_cells.settle`), against the same layout written
//! without its duplicates by hand. No Rust source: the Rust reader refuses
//! every duplicate.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const gds = ingest.gds;
const fixture = gds.fixture;
const Library = gds.Library;
const Policy = gds.duplicate_cells.Policy;
const gpa = testing.allocator;

const a = fixture.Boundary{ .layer = 1, .datatype = 0, .xs = &.{ 0, 100, 100, 0 }, .ys = &.{ 0, 0, 100, 100 } };
const b = fixture.Boundary{ .layer = 1, .datatype = 0, .xs = &.{ 1000, 1400, 1400, 1000 }, .ys = &.{ 0, 0, 400, 400 } };
const c = fixture.Boundary{ .layer = 2, .datatype = 0, .xs = &.{ 0, 50, 50, 0 }, .ys = &.{ 0, 0, 50, 50 } };
const to_leaf = [_]fixture.Ref{.{ .cell = "LEAF" }};
const to_sub = [_]fixture.Ref{.{ .cell = "SUB", .x = 7 }};
const pin = [_]fixture.Text{.{ .layer = 1, .texttype = 5, .x = 10, .y = 10, .string = "P" }};

/// LEAF twice: first a square, then another square, a placement of SUB
/// and a text; TOP places LEAF between them.
const twice = [_]fixture.Cell{
    .{ .name = "LEAF", .boundaries = &.{a} },
    .{ .name = "TOP", .refs = &to_leaf },
    .{ .name = "LEAF", .boundaries = &.{b}, .refs = &to_sub, .texts = &pin },
    .{ .name = "SUB", .boundaries = &.{c} },
};

// ---- private ----

/// `cells` read with its duplicates kept, as a run reads a layout.
fn readKeeping(cells: []const fixture.Cell, strings: *StrTable, diag: *gds.Diagnostic) !Library {
    const bytes = try fixture.library(gpa, cells, 1e-9);
    defer gpa.free(bytes);
    var reader: std.Io.Reader = .fixed(bytes);
    return gds.stream.read(gpa, &reader, .keep, strings, diag);
}

/// `cells`, which defines each name once, read as every reader reads it.
fn readPlain(cells: []const fixture.Cell, strings: *StrTable) !Library {
    const bytes = try fixture.library(gpa, cells, 1e-9);
    defer gpa.free(bytes);
    var diag: gds.Diagnostic = .{};
    return Library.parse(gpa, bytes, strings, &diag);
}

/// Every table of `got` equals `want`'s, a name compared by its text, a
/// reference by the name of the cell it resolves to, the units by the grid
/// they give.
fn expectSame(want: *const Library, got: *const Library, strings: *const StrTable) !void {
    var diag: gds.Diagnostic = .{};
    try testing.expectEqual(try want.grid(&diag), try got.grid(&diag));
    try testing.expectEqual(want.cells.len, got.cells.len);
    for (0..want.cells.len) |row| {
        const w = want.cells.get(row);
        const g = got.cells.get(row);
        try testing.expectEqualStrings(strings.resolve(w.name), strings.resolve(g.name));
        try testing.expectEqual(w.elem_end - w.elem_start, g.elem_end - g.elem_start);
        try testing.expectEqual(w.ref_end - w.ref_start, g.ref_end - g.ref_start);
        try testing.expectEqual(w.text_end - w.text_start, g.text_end - g.text_start);
    }
    try testing.expectEqual(want.elems.len, got.elems.len);
    for (0..want.elems.len) |row| {
        const w = want.elems.get(row);
        const g = got.elems.get(row);
        try testing.expectEqual(w.layer, g.layer);
        try testing.expectEqual(w.datatype, g.datatype);
        try testing.expectEqualSlices(i64, want.xs.items[w.vert_start..][0..w.vert_len], got.xs.items[g.vert_start..][0..g.vert_len]);
        try testing.expectEqualSlices(i64, want.ys.items[w.vert_start..][0..w.vert_len], got.ys.items[g.vert_start..][0..g.vert_len]);
    }
    try testing.expectEqual(want.refs.len, got.refs.len);
    for (0..want.refs.len) |row| {
        const w = want.refs.get(row);
        const g = got.refs.get(row);
        try testing.expectEqualStrings(strings.resolve(w.cell), strings.resolve(g.cell));
        try testing.expectEqualStrings(strings.resolve(want.cells.items(.name)[w.child]), strings.resolve(got.cells.items(.name)[g.child]));
        try testing.expectEqual(w.place, g.place);
    }
    try testing.expectEqual(want.texts.len, got.texts.len);
    for (0..want.texts.len) |row| {
        const w = want.texts.get(row);
        const g = got.texts.get(row);
        try testing.expectEqualStrings(strings.resolve(w.string), strings.resolve(g.string));
        try testing.expectEqual(.{ w.layer, w.texttype, w.x, w.y }, .{ g.layer, g.texttype, g.x, g.y });
    }
}

/// `cells` settled by `policy` against `plain`, the layout written without
/// its duplicates; the names settled are `names`.
fn expectSettles(cells: []const fixture.Cell, policy: Policy, plain: []const fixture.Cell, names: []const []const u8) !void {
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: gds.Diagnostic = .{};
    var got = try readKeeping(cells, &strings, &diag);
    defer got.deinit(gpa);
    var settled: std.ArrayList(geom.StrId) = .empty;
    defer settled.deinit(gpa);
    try gds.duplicate_cells.settle(gpa, &got, policy, &settled, &diag);
    var want = try readPlain(plain, &strings);
    defer want.deinit(gpa);
    try expectSame(&want, &got, &strings);
    try testing.expectEqual(names.len, settled.items.len);
    for (names, settled.items) |n, id| try testing.expectEqualStrings(n, strings.resolve(id));
}

/// An OASIS unsigned integer (SEMI P39): seven bits a byte, least
/// significant first.
fn oasU(out: *std.ArrayList(u8), v: u64) !void {
    var rest = v;
    while (rest >= 0x80) : (rest >>= 7) try out.append(gpa, @as(u8, @truncate(rest)) | 0x80);
    try out.append(gpa, @truncate(rest));
}

/// An OASIS signed integer: the magnitude shifted up, the sign in bit 0.
fn oasS(out: *std.ArrayList(u8), v: i64) !void {
    try oasU(out, (@abs(v) << 1) | @intFromBool(v < 0));
}

/// An OASIS string: its length, then its bytes.
fn oasString(out: *std.ArrayList(u8), text: []const u8) !void {
    try oasU(out, text.len);
    try out.appendSlice(gpa, text);
}

/// A `RECTANGLE` (info SWHXYRDL: W, H, X, Y, D, L) of the box from
/// `(x, y)`, `w` by `h`.
fn oasRect(out: *std.ArrayList(u8), layer: u64, x: i64, y: i64, w: u64, h: u64) !void {
    try oasU(out, 20);
    try out.append(gpa, 0x40 | 0x20 | 0x10 | 0x08 | 0x02 | 0x01);
    try oasU(out, layer);
    try oasU(out, 0);
    try oasU(out, w);
    try oasU(out, h);
    try oasS(out, x);
    try oasS(out, y);
}

/// The layout `twice` (LEAF, TOP, LEAF again, SUB), spelled as OASIS
/// records from SEMI P39, independently of GPurify's OASIS writer (which
/// reads its input through the GDSII reader, so refuses a duplicate):
/// `START` (version 1.0, 1000 units per micrometre, table offsets in
/// `START`), one `CELL` by name per structure, `END` padded to 256 bytes
/// without validation.
fn twiceOasis() ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "%SEMI-OASIS\r\n");
    try oasU(&out, 1);
    try oasString(&out, "1.0");
    try oasU(&out, 0);
    try oasU(&out, 1000);
    for (0..13) |_| try oasU(&out, 0);
    // LEAF: square a.
    try oasU(&out, 14);
    try oasString(&out, "LEAF");
    try oasRect(&out, 1, 0, 0, 100, 100);
    // TOP: LEAF at the origin (PLACEMENT, info CNXYRAAF: C, X, Y).
    try oasU(&out, 14);
    try oasString(&out, "TOP");
    try oasU(&out, 17);
    try out.append(gpa, 0x80 | 0x20 | 0x10);
    try oasString(&out, "LEAF");
    try oasS(&out, 0);
    try oasS(&out, 0);
    // LEAF again: square b, SUB at x 7, text P on 1/5 at (10, 10).
    try oasU(&out, 14);
    try oasString(&out, "LEAF");
    try oasRect(&out, 1, 1000, 0, 400, 400);
    try oasU(&out, 17);
    try out.append(gpa, 0x80 | 0x20 | 0x10);
    try oasString(&out, "SUB");
    try oasS(&out, 7);
    try oasS(&out, 0);
    try oasU(&out, 19);
    try out.append(gpa, 0x40 | 0x10 | 0x08 | 0x02 | 0x01);
    try oasString(&out, "P");
    try oasU(&out, 1);
    try oasU(&out, 5);
    try oasS(&out, 10);
    try oasS(&out, 10);
    // SUB: square c on layer 2.
    try oasU(&out, 14);
    try oasString(&out, "SUB");
    try oasRect(&out, 2, 0, 0, 50, 50);
    // END: record id, a padding string, validation scheme 0: 256 bytes.
    const end_at = out.items.len;
    try oasU(&out, 2);
    const pad = 256 - 1 - 2 - 1;
    try oasU(&out, pad);
    try out.appendNTimes(gpa, 0, pad);
    try oasU(&out, 0);
    std.debug.assert(out.items.len - end_at == 256);
    return out.toOwnedSlice(gpa);
}

// ---- tests ----

test "first, last and merge read a twice-defined cell as the layout written without the others" {
    // Oracle: metamorphic, against the reader itself on a layout with no
    // duplicate: `first` is the file with the later definitions deleted,
    // `last` the file with the earlier ones deleted, `merge` the file with
    // every definition's shapes, placements and texts moved, in file
    // order, into the first (KLayout's SkipNewCell, OverwriteCell and
    // AddToCell readings). A dropped definition takes its placement of SUB
    // with it.
    try expectSettles(&twice, .first, &.{
        .{ .name = "LEAF", .boundaries = &.{a} },
        .{ .name = "TOP", .refs = &to_leaf },
        .{ .name = "SUB", .boundaries = &.{c} },
    }, &.{"LEAF"});
    try expectSettles(&twice, .last, &.{
        .{ .name = "TOP", .refs = &to_leaf },
        .{ .name = "LEAF", .boundaries = &.{b}, .refs = &to_sub, .texts = &pin },
        .{ .name = "SUB", .boundaries = &.{c} },
    }, &.{"LEAF"});
    try expectSettles(&twice, .merge, &.{
        .{ .name = "LEAF", .boundaries = &.{ a, b }, .refs = &to_sub, .texts = &pin },
        .{ .name = "TOP", .refs = &to_leaf },
        .{ .name = "SUB", .boundaries = &.{c} },
    }, &.{"LEAF"});
}

test "three definitions of one name and two of another settle in file order, the names in string order" {
    // Oracle: metamorphic as above, three definitions merged in file order;
    // the settled names in the order the string table interned them (file
    // order of first appearance: SUB before LEAF here).
    const sub_twice = [_]fixture.Cell{
        .{ .name = "SUB", .boundaries = &.{c} },
        .{ .name = "LEAF", .boundaries = &.{a} },
        .{ .name = "LEAF", .boundaries = &.{b} },
        .{ .name = "SUB" },
        .{ .name = "LEAF", .boundaries = &.{c} },
    };
    try expectSettles(&sub_twice, .merge, &.{
        .{ .name = "SUB", .boundaries = &.{c} },
        .{ .name = "LEAF", .boundaries = &.{ a, b, c } },
    }, &.{ "SUB", "LEAF" });
    try expectSettles(&sub_twice, .last, &.{
        .{ .name = "SUB" },
        .{ .name = "LEAF", .boundaries = &.{c} },
    }, &.{ "SUB", "LEAF" });
}

test "refuse settles as the reader refuses, and a layout without duplicates is left as read" {
    // Oracle: the reader's own refusal (`Library.parse`: `DuplicateCell`
    // naming LEAF) is what `refuse` gives after keeping; and the identity:
    // with no duplicate, every policy leaves the tables the reader built.
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    const bytes = try fixture.library(gpa, &twice, 1e-9);
    defer gpa.free(bytes);
    var parse_diag: gds.Diagnostic = .{};
    try testing.expectError(error.DuplicateCell, Library.parse(gpa, bytes, &strings, &parse_diag));
    var diag: gds.Diagnostic = .{};
    var kept = try readKeeping(&twice, &strings, &diag);
    defer kept.deinit(gpa);
    var settled: std.ArrayList(geom.StrId) = .empty;
    defer settled.deinit(gpa);
    try testing.expectError(error.DuplicateCell, gds.duplicate_cells.settle(gpa, &kept, .refuse, &settled, &diag));
    try testing.expectEqual(parse_diag.cell, diag.cell);

    const once = [_]fixture.Cell{ twice[0], twice[1], twice[3] };
    for ([_]Policy{ .refuse, .first, .last, .merge }) |policy| {
        try expectSettles(&once, policy, &once, &.{});
    }
}

test "an OASIS layout defining a cell twice is kept and settled as the GDSII one is" {
    // Oracle: the GDSII reader on the same layout (`twice`), the OASIS
    // bytes spelled here from SEMI P39 record by record: the OASIS reader
    // refuses it by default with the same cell named, and keeping it then
    // settling by each policy gives the GDSII reader's settled tables.
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    const oas = try twiceOasis();
    defer gpa.free(oas);
    var gds_diag: gds.Diagnostic = .{};
    const gds_bytes = try fixture.library(gpa, &twice, 1e-9);
    defer gpa.free(gds_bytes);
    try testing.expectError(error.DuplicateCell, Library.parse(gpa, gds_bytes, &strings, &gds_diag));
    var oas_diag: gds.Diagnostic = .{};
    try testing.expectError(error.DuplicateCell, ingest.oasis.parse(gpa, oas, .{}, &strings, &oas_diag));
    try testing.expectEqualStrings(strings.resolve(gds_diag.cell.?), strings.resolve(oas_diag.cell.?));
    for ([_]Policy{ .first, .last, .merge, .refuse }) |policy| {
        var diag: gds.Diagnostic = .{};
        var want = try readKeeping(&twice, &strings, &diag);
        defer want.deinit(gpa);
        var got = try ingest.oasis.parse(gpa, oas, .{ .duplicates = .keep }, &strings, &diag);
        defer got.deinit(gpa);
        var settled: std.ArrayList(geom.StrId) = .empty;
        defer settled.deinit(gpa);
        if (policy == .refuse) {
            var want_diag: gds.Diagnostic = .{};
            try testing.expectError(error.DuplicateCell, gds.duplicate_cells.settle(gpa, &want, policy, &settled, &want_diag));
            var got_diag: gds.Diagnostic = .{};
            try testing.expectError(error.DuplicateCell, gds.duplicate_cells.settle(gpa, &got, policy, &settled, &got_diag));
            try testing.expectEqualStrings(strings.resolve(want_diag.cell.?), strings.resolve(got_diag.cell.?));
            continue;
        }
        try gds.duplicate_cells.settle(gpa, &want, policy, &settled, &diag);
        try gds.duplicate_cells.settle(gpa, &got, policy, &settled, &diag);
        try expectSame(&want, &got, &strings);
        try testing.expectEqual(2, settled.items.len);
    }
}
