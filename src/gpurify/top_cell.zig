//! Top-cell selection: a parsed `Library` and the cell a run is to check →
//! the library of that cell's subtree alone, the cell its one root, so that
//! every walk over it (the flattener, the black boxes, the hierarchical
//! load) reads that subtree and nothing else. A layout with several root
//! cells (cells no reference places) names no one design: asked for its
//! only root (`.only`, the command line's default) it is refused, as
//! KLayout refuses it. `.every`, the library's default, keeps every root,
//! flattened together, for callers that check a whole library of cells.
//!
//! Contents:
//! - `pub const Top = union(enum) { every, only, root: []const u8, cell: []const u8 }`, `Top.name(t: Top) ?[]const u8`
//! - `pub const Error = error{ SeveralRoots, UnknownCell, NotARoot, OutOfMemory }`
//! - `pub const Diagnostic = struct { roots, cell, placed_by }`
//! - `pub fn select(arena: Allocator, lib: *const Library, strings: *const StrTable, top: Top, diag: *Diagnostic) Error!Library`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const Library = ingest.gds.Library;

/// Which cell a run checks.
pub const Top = union(enum) {
    /// Every root, flattened together: the library as it is.
    every,
    /// The layout's one root cell; a layout with several is refused.
    only,
    /// This root cell (`--top`): a cell another cell places is refused.
    root: []const u8,
    /// This cell, root or not (`--cell`), checked as its own top.
    cell: []const u8,

    /// The named cell, or null for `.every` and `.only` (the file's first
    /// root is then the one checked, or every root is).
    pub fn name(t: Top) ?[]const u8 {
        return switch (t) {
            .every, .only => null,
            .root, .cell => |n| n,
        };
    }
};

/// `SeveralRoots`: `.only` on a layout with more than one root
/// (`Diagnostic.roots`). `UnknownCell`: no cell has the name
/// (`Diagnostic.cell`). `NotARoot`: `.root` names a cell another cell
/// places (`Diagnostic.placed_by`).
pub const Error = error{ SeveralRoots, UnknownCell, NotARoot, OutOfMemory };

/// Where a selection failed; the names live in the caller's arena.
pub const Diagnostic = struct {
    /// Every root cell's name, in file order (`SeveralRoots`).
    roots: []const []const u8 = &.{},
    /// The name asked for (`UnknownCell`, `NotARoot`).
    cell: []const u8 = "",
    /// The first cell, in file order, that places it (`NotARoot`).
    placed_by: []const u8 = "",
};

/// The library of the selected cell's subtree, the cell its one root, in
/// `arena`: its cells in file order and its references renumbered onto
/// them; its element, text and coordinate tables are `lib`'s own (the
/// result is a view and must not outlive `lib`, and is never deinit'd).
/// A layout whose one root is the selection is returned as it is, so a run
/// of a single-root layout reads exactly what it read before.
pub fn select(arena: Allocator, lib: *const Library, strings: *const StrTable, top: Top, diag: *Diagnostic) Error!Library {
    if (top == .every) return lib.*;
    const n: u32 = @intCast(lib.cells.len);
    const names = lib.cells.items(.name);
    const none = std.math.maxInt(u32);
    // Each cell's first placing cell, in file order; `none` for a root.
    const parent = try arena.alloc(u32, n);
    @memset(parent, none);
    for (lib.cells.items(.ref_start), lib.cells.items(.ref_end), 0..) |first, past, c| {
        for (lib.refs.items(.child)[first..past]) |child| {
            if (parent[child] == none) parent[child] = @intCast(c);
        }
    }
    var roots: u32 = 0;
    for (parent) |p| roots += @intFromBool(p == none);
    const want: u32 = switch (top) {
        .every => unreachable, // returned above
        // No root at all is a cycle, which the flattener's count refuses.
        .only => {
            if (roots <= 1) return lib.*;
            const listed = try arena.alloc([]const u8, roots);
            var k: u32 = 0;
            for (parent, names) |p, name| if (p == none) {
                listed[k] = strings.resolve(name);
                k += 1;
            };
            assert(k == roots);
            diag.roots = listed;
            return error.SeveralRoots;
        },
        .root, .cell => |name| blk: {
            diag.cell = name;
            const id = strings.get(name) orelse return error.UnknownCell;
            const c = std.mem.findScalar(geom.StrId, names, id) orelse return error.UnknownCell;
            if (top == .root and parent[c] != none) {
                diag.placed_by = strings.resolve(names[parent[c]]);
                return error.NotARoot;
            }
            break :blk @intCast(c);
        },
    };
    if (roots == 1 and parent[want] == none) return lib.*;
    return subtree(arena, lib, want);
}

// ---- private ----

/// The cells `root` reaches, in file order, with their references
/// renumbered; every other table shared with `lib`.
fn subtree(arena: Allocator, lib: *const Library, root: u32) Allocator.Error!Library {
    const n: u32 = @intCast(lib.cells.len);
    const none = std.math.maxInt(u32);
    const children = lib.refs.items(.child);
    const ref_start = lib.cells.items(.ref_start);
    const ref_end = lib.cells.items(.ref_end);
    // Reached cells: each is pushed once, so the walk is bounded by `n`.
    const index = try arena.alloc(u32, n);
    @memset(index, none);
    const stack = try arena.alloc(u32, n);
    stack[0] = root;
    index[root] = 0;
    var depth: u32 = 1;
    while (depth > 0) {
        depth -= 1;
        const c = stack[depth];
        for (children[ref_start[c]..ref_end[c]]) |child| if (index[child] == none) {
            assert(depth < n);
            index[child] = 0;
            stack[depth] = child;
            depth += 1;
        };
    }
    var kept: u32 = 0;
    for (index) |*slot| if (slot.* != none) {
        slot.* = kept;
        kept += 1;
    };
    var out: Library = .{ .metres_per_dbu = lib.metres_per_dbu, .elems = lib.elems, .texts = lib.texts, .xs = lib.xs, .ys = lib.ys };
    try out.cells.ensureTotalCapacity(arena, kept);
    for (index, 0..) |slot, c| if (slot != none) {
        var cell = lib.cells.get(c);
        const first: u32 = @intCast(out.refs.len);
        for (ref_start[c]..ref_end[c]) |r| {
            var ref = lib.refs.get(r);
            ref.child = index[ref.child];
            try out.refs.append(arena, ref);
        }
        cell.ref_start = first;
        cell.ref_end = @intCast(out.refs.len);
        out.cells.appendAssumeCapacity(cell);
    };
    assert(out.cells.len == kept and index[root] < kept);
    return out;
}

// ---- tests ----

test "a layout with two roots names neither alone, and each subtree is its own" {
    // Oracle: hand-built hierarchy. `a` places `leaf`, `b` places `leaf`
    // and `mid`, `mid` places `leaf`: two roots `a` and `b`. `.every`
    // keeps all four cells; `.only` lists
    // both in file order; `--top b` keeps `b`, `mid`, `leaf` with b's two
    // references renumbered onto them; `--top mid` is refused, naming `b`;
    // `--cell mid` keeps `mid` and `leaf`; an unknown name is refused.
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: StrTable = .empty;
    var lib: Library = .{};
    const cells = [_]struct { []const u8, []const u32 }{ .{ "leaf", &.{} }, .{ "a", &.{0} }, .{ "mid", &.{0} }, .{ "b", &.{ 0, 2 } } };
    for (cells) |c| {
        const first: u32 = @intCast(lib.refs.len);
        for (c[1]) |child| try lib.refs.append(arena, .{ .cell = undefined, .child = child, .place = .identity, .col_step = .{ 0, 0 }, .row_step = .{ 0, 0 }, .cols = 1, .rows = 1 });
        try lib.cells.append(arena, .{ .name = try strings.intern(arena, c[0]), .elem_start = 0, .elem_end = 0, .ref_start = first, .ref_end = @intCast(lib.refs.len), .text_start = 0, .text_end = 0 });
    }
    var diag: Diagnostic = .{};
    try testing.expectEqual(4, (try select(arena, &lib, &strings, .every, &diag)).cells.len);
    try testing.expectError(error.SeveralRoots, select(arena, &lib, &strings, .only, &diag));
    try testing.expectEqual(2, diag.roots.len);
    try testing.expectEqualStrings("a", diag.roots[0]);
    try testing.expectEqualStrings("b", diag.roots[1]);
    const b = try select(arena, &lib, &strings, .{ .root = "b" }, &diag);
    try testing.expectEqual(3, b.cells.len);
    try testing.expectEqualStrings("b", strings.resolve(b.cells.items(.name)[2]));
    try testing.expectEqualSlices(u32, &.{ 0, 0, 1 }, b.refs.items(.child));
    try testing.expectError(error.NotARoot, select(arena, &lib, &strings, .{ .root = "mid" }, &diag));
    try testing.expectEqualStrings("b", diag.placed_by);
    const mid = try select(arena, &lib, &strings, .{ .cell = "mid" }, &diag);
    try testing.expectEqual(2, mid.cells.len);
    try testing.expectEqualSlices(u32, &.{0}, mid.refs.items(.child));
    try testing.expectError(error.UnknownCell, select(arena, &lib, &strings, .{ .cell = "nope" }, &diag));
    try testing.expectEqualStrings("nope", diag.cell);
}
