//! Two structures of one name, settled by a policy (the deck's `layout
//! duplicate_cells`) once the deck is read: the reader kept every
//! definition (`Duplicates.keep`) because the layout is read before the
//! deck that says what to do with them. Out: a library with one cell per
//! name, every reference resolved again. No Rust source: the Rust reader
//! refuses every duplicate, as `refuse` does. Cites: KLayout's
//! `LoadLayoutOptions.cell_conflict_resolution` (`SkipNewCell`,
//! `OverwriteCell`, `AddToCell`), which `first`, `last` and `merge` read
//! as.
//!
//! Contents:
//! - `pub const Policy`
//! - `pub fn settle(gpa: Allocator, lib: *Library, policy: Policy, settled: *std.ArrayList(StrId), diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const gds = @import("root.zig");
const Error = gds.Error;
const Diagnostic = gds.Diagnostic;
const Library = gds.Library;

/// Which definition of a name a run reads.
pub const Policy = enum {
    /// `DuplicateCell`, naming the first duplicated name in string order:
    /// which definition a reference places is not stated.
    refuse,
    /// The first definition in the file; the later ones are dropped.
    first,
    /// The last definition in the file, at its place; the earlier ones
    /// are dropped.
    last,
    /// One cell at the first definition's place, holding every
    /// definition's shapes, placements and texts in file order.
    merge,
};

/// Settles every name `lib` defines more than once by `policy`, appending
/// each such name once to `settled`, in string order. A library without a
/// duplicate is left as it is, byte for byte. Under `refuse`, a duplicate
/// is `DuplicateCell` with `diag.cell`, what the reader would have refused.
/// Dropped definitions take their placements with them: a cell only they
/// placed becomes a root. `lib` must come from a reader that kept its
/// duplicates (`Duplicates.keep`); its tables are `gpa`'s and replaced.
pub fn settle(gpa: Allocator, lib: *Library, policy: Policy, settled: *std.ArrayList(StrId), diag: *Diagnostic) Error!void {
    const names = lib.cells.items(.name);
    const n = lib.cells.len;
    const by_name = try gpa.alloc(u32, n);
    defer gpa.free(by_name);
    for (by_name, 0..) |*b, i| b.* = @intCast(i);
    std.mem.sortUnstable(u32, by_name, names, lessNameRow);
    // `owner[row]`: the row its name's definitions settle into.
    const owner = try gpa.alloc(u32, n);
    defer gpa.free(owner);
    // `group[row]`: where its name's rows start in `by_name`, for an owner.
    const group = try gpa.alloc(u32, n);
    defer gpa.free(group);
    const listed = settled.items.len;
    var at: usize = 0;
    while (at < n) {
        var end = at + 1;
        while (end < n and names[by_name[end]] == names[by_name[at]]) end += 1;
        if (end - at > 1) try settled.append(gpa, names[by_name[at]]);
        const kept = if (policy == .last) by_name[end - 1] else by_name[at];
        for (by_name[at..end]) |row| owner[row] = kept;
        group[kept] = @intCast(at);
        at = end;
    }
    if (settled.items.len == listed) return;
    if (policy == .refuse) {
        diag.cell = settled.items[listed];
        return error.DuplicateCell;
    }
    var out: Library = .{ .metres_per_dbu = lib.metres_per_dbu };
    errdefer out.deinit(gpa);
    for (0..n) |row| {
        if (owner[row] != row) continue;
        const start = group[row];
        var end: usize = start + 1;
        while (end < n and names[by_name[end]] == names[row]) end += 1;
        // `by_name` lists a name's rows in file order.
        const from: []const u32 = if (policy == .merge) by_name[start..end] else &.{@intCast(row)};
        try copyCell(gpa, lib, from, names[row], &out);
    }
    assert(out.cells.len == n - (settledRows(by_name, names) - (settled.items.len - listed)));
    try out.resolve(gpa, .refuse, diag);
    lib.deinit(gpa);
    lib.* = out;
}

// ---- private ----

fn lessNameRow(n: []const StrId, a: u32, b: u32) bool {
    const na = @backingInt(n[a]);
    const nb = @backingInt(n[b]);
    return na < nb or (na == nb and a < b);
}

/// The rows of every name defined more than once.
fn settledRows(by_name: []const u32, names: []const StrId) usize {
    var rows: usize = 0;
    for (by_name, 0..) |row, i| {
        const before = i > 0 and names[by_name[i - 1]] == names[row];
        const after = i + 1 < by_name.len and names[by_name[i + 1]] == names[row];
        rows += @intFromBool(before or after);
    }
    return rows;
}

/// One cell named `name` in `out`, holding the shapes, placements and
/// texts of `lib`'s rows `from`, in that order.
fn copyCell(gpa: Allocator, lib: *const Library, from: []const u32, name: StrId, out: *Library) Allocator.Error!void {
    assert(from.len >= 1);
    const c = lib.cells.slice();
    const e = lib.elems.slice();
    var cell: gds.Cell = .{ .name = name, .elem_start = @intCast(out.elems.len), .elem_end = 0, .ref_start = @intCast(out.refs.len), .ref_end = 0, .text_start = @intCast(out.texts.len), .text_end = 0 };
    for (from) |row| {
        assert(c.items(.name)[row] == name);
        for (c.items(.elem_start)[row]..c.items(.elem_end)[row]) |at| {
            var elem = e.get(at);
            const first = elem.vert_start;
            elem.vert_start = @intCast(out.xs.items.len);
            try out.xs.appendSlice(gpa, lib.xs.items[first..][0..elem.vert_len]);
            try out.ys.appendSlice(gpa, lib.ys.items[first..][0..elem.vert_len]);
            try out.elems.append(gpa, elem);
        }
        for (c.items(.ref_start)[row]..c.items(.ref_end)[row]) |at| try out.refs.append(gpa, lib.refs.get(at));
        for (c.items(.text_start)[row]..c.items(.text_end)[row]) |at| try out.texts.append(gpa, lib.texts.get(at));
    }
    cell.elem_end = @intCast(out.elems.len);
    cell.ref_end = @intCast(out.refs.len);
    cell.text_end = @intCast(out.texts.len);
    try out.cells.append(gpa, cell);
}
