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

/// Every table of `got` equals `want`'s, a name compared by its text and a
/// reference by the name of the cell it resolves to.
fn expectSame(want: *const Library, got: *const Library, strings: *const StrTable) !void {
    try testing.expectEqual(want.metres_per_dbu, got.metres_per_dbu);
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
