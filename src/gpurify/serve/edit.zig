//! A resident layout's edit (catalog FLOW-005): GDSII bytes, a cell's
//! name and the shapes to add to it and remove from it → the edited
//! bytes. Every record outside the removed elements is copied byte for
//! byte, and each added shape is one `BOUNDARY` written before the cell's
//! `ENDSTR`, so the edited bytes are a layout file a cold run reads as it
//! reads any other. Cites: the GDSII Stream Format manual, release 6.0
//! (`BOUNDARY`, `BOX`, `XY` with its closing point, the 16-bit record
//! length that bounds a ring).
//!
//! A shape to remove matches one `BOUNDARY` or `BOX` of the cell on its
//! layer and datatype (a box's `BOXTYPE` read as its datatype) whose ring
//! has the same vertices: any starting vertex, either orientation, the
//! closing point not counted. Each shape to remove takes the first element
//! it matches that no other took, in file order. The edit is all or
//! nothing: a cell no structure names, or a shape to remove that matches
//! nothing, leaves `out` empty and the bytes as they were.
//!
//! Contents:
//! - `pub const Shape = struct { stream, xs, ys }`, `pub const max_points`
//! - `pub const Error`, `pub const Diagnostic = struct { remove }`
//! - `pub fn apply(gpa: Allocator, bytes: []const u8, cell: []const u8, add: []const Shape, remove: []const Shape, out: *std.ArrayList(u8), diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const ingest = @import("ingest");
const gds = ingest.gds;
const rec = gds.records;

/// One shape: a GDS layer and datatype, and a ring of `xs.len` vertices,
/// at least 3 and at most `max_points`, without the closing point.
pub const Shape = struct { stream: [2]u16, xs: []const i32, ys: []const i32 };

/// The most vertices a ring holds: one `XY` record of at most 65535 bytes
/// carries 8191 points, the closing one among them.
pub const max_points = 8190;

/// `Oasis`: the layout is OASIS, which an edit does not rewrite. `NoCell`:
/// no structure has the name. `NoMatch`: shape `Diagnostic.remove` of the
/// ones to remove matches no element. `Truncated`: the bytes end inside a
/// record (they were read whole before, so this is a bug in the caller).
pub const Error = error{ Oasis, NoCell, NoMatch, Truncated, OutOfMemory };

/// Which shape to remove matched nothing (`NoMatch`), from 0.
pub const Diagnostic = struct { remove: u32 = 0 };

/// Writes `bytes` with `remove` taken out of the first structure named
/// `cell` and `add` put in it into `out` (empty on entry), as the module
/// doc says. On error `out` is left empty.
pub fn apply(gpa: Allocator, bytes: []const u8, cell: []const u8, add: []const Shape, remove: []const Shape, out: *std.ArrayList(u8), diag: *Diagnostic) Error!void {
    assert(out.items.len == 0);
    for (add) |s| assert(s.xs.len == s.ys.len and s.xs.len >= 3 and s.xs.len <= max_points);
    if (ingest.oasis.isOasis(bytes)) return error.Oasis;
    errdefer out.clearRetainingCapacity();
    // Each shape to remove, its ring in canonical order.
    const wanted = try gpa.alloc([]const [2]i32, remove.len);
    defer gpa.free(wanted);
    var made: usize = 0;
    defer for (wanted[0..made]) |w| gpa.free(w);
    for (remove, wanted) |s, *w| {
        assert(s.xs.len == s.ys.len and s.xs.len >= 3);
        w.* = try canonical(gpa, s.xs, s.ys);
        made += 1;
    }
    const taken = try gpa.alloc(bool, remove.len);
    defer gpa.free(taken);
    @memset(taken, false);

    var gds_diag: gds.Diagnostic = .{};
    var at: usize = 0;
    var copied: usize = 0;
    var in_cell = false;
    var done = false;
    // One record a pass; the bytes bound the loop.
    while (at < bytes.len) {
        const r = rec.record(bytes, at, &gds_diag) catch return error.Truncated;
        switch (r.tag) {
            .strname => in_cell = !done and std.mem.eql(u8, rec.ascii(r.payload), cell),
            .boundary, .box => if (in_cell) {
                const end = rec.skipElement(bytes, at, &gds_diag) catch return error.Truncated;
                if (try takes(gpa, bytes[at..end], remove, wanted, taken)) {
                    try out.appendSlice(gpa, bytes[copied..at]);
                    copied = end;
                }
                at = end;
                continue;
            },
            .endstr => if (in_cell) {
                try out.appendSlice(gpa, bytes[copied..at]);
                copied = at;
                for (add) |s| try boundary(gpa, s, out);
                in_cell = false;
                done = true;
            },
            .endlib => break,
            // else: every other record is copied as it is
            else => {},
        }
        at = r.next;
    }
    if (!done) return error.NoCell;
    if (std.mem.findScalar(bool, taken, false)) |k| {
        diag.remove = @intCast(k);
        return error.NoMatch;
    }
    try out.appendSlice(gpa, bytes[copied..]);
    assert(out.items.len > 0);
}

// ---- private ----

/// Whether the element `element` (its records through `ENDEL`) is one a
/// shape to remove not yet taken matches; marks it taken.
fn takes(gpa: Allocator, element: []const u8, remove: []const Shape, wanted: []const []const [2]i32, taken: []bool) Error!bool {
    var d: gds.Diagnostic = .{};
    var stream: [2]u16 = .{ 0, 0 };
    var xy: []const u8 = &.{};
    var at: usize = 0;
    while (at < element.len) {
        const r = rec.record(element, at, &d) catch return error.Truncated;
        switch (r.tag) {
            .layer => stream[0] = rec.word(r.payload, at, &d) catch return error.Truncated,
            .datatype, .boxtype => stream[1] = rec.word(r.payload, at, &d) catch return error.Truncated,
            .xy => xy = r.payload,
            // else: properties and flags do not name the shape
            else => {},
        }
        at = r.next;
    }
    if (xy.len < 8 * 3) return false;
    var any = false;
    for (remove, taken) |s, t| any = any or (!t and std.mem.eql(u16, &s.stream, &stream));
    if (!any) return false;
    const n = xy.len / 8;
    const xs = try gpa.alloc(i32, n);
    defer gpa.free(xs);
    const ys = try gpa.alloc(i32, n);
    defer gpa.free(ys);
    for (xs, ys, 0..) |*x, *y, k| {
        const p = rec.xy(xy[8 * k ..][0..8]);
        x.* = @intCast(p[0]);
        y.* = @intCast(p[1]);
    }
    const ring = try canonical(gpa, xs, ys);
    defer gpa.free(ring);
    for (remove, wanted, taken) |s, w, *t| {
        if (t.* or !std.mem.eql(u16, &s.stream, &stream) or w.len != ring.len) continue;
        if (!std.mem.eql(u8, std.mem.sliceAsBytes(w), std.mem.sliceAsBytes(ring))) continue;
        t.* = true;
        return true;
    }
    return false;
}

/// The ring as points without a closing point, starting at its least
/// vertex (x, then y), counter-clockwise: one order for every way of
/// writing the same ring. The caller owns the result.
fn canonical(gpa: Allocator, xs: []const i32, ys: []const i32) Allocator.Error![]const [2]i32 {
    assert(xs.len == ys.len and xs.len >= 3);
    var n = xs.len;
    if (xs[0] == xs[n - 1] and ys[0] == ys[n - 1]) n -= 1;
    const out = try gpa.alloc([2]i32, n);
    var least: usize = 0;
    var area: i128 = 0;
    for (0..n) |k| {
        const j = (k + 1) % n;
        area += @as(i128, xs[k]) * ys[j] - @as(i128, xs[j]) * ys[k];
        if (xs[k] < xs[least] or (xs[k] == xs[least] and ys[k] < ys[least])) least = k;
    }
    // Counter-clockwise from `least`: forwards when the area is positive.
    for (out, 0..) |*p, k| {
        const from = if (area >= 0) (least + k) % n else (least + n - k) % n;
        p.* = .{ xs[from], ys[from] };
    }
    assert(out[0][0] == xs[least] and out[0][1] == ys[least]);
    return out;
}

/// `s` as one `BOUNDARY` element, its ring closed.
fn boundary(gpa: Allocator, s: Shape, out: *std.ArrayList(u8)) Allocator.Error!void {
    const n = s.xs.len + 1;
    assert(n >= 4 and 4 + 8 * n <= std.math.maxInt(u16));
    try record(gpa, out, .boundary, &.{});
    try record(gpa, out, .layer, &std.mem.toBytes(std.mem.nativeToBig(u16, s.stream[0])));
    try record(gpa, out, .datatype, &std.mem.toBytes(std.mem.nativeToBig(u16, s.stream[1])));
    var head: [4]u8 = undefined;
    std.mem.writeInt(u16, head[0..2], @intCast(4 + 8 * n), .big);
    std.mem.writeInt(u16, head[2..4], @backingInt(rec.Tag.xy), .big);
    try out.appendSlice(gpa, &head);
    for (0..n) |k| {
        var p: [8]u8 = undefined;
        std.mem.writeInt(i32, p[0..4], s.xs[k % s.xs.len], .big);
        std.mem.writeInt(i32, p[4..8], s.ys[k % s.ys.len], .big);
        try out.appendSlice(gpa, &p);
    }
    try record(gpa, out, .endel, &.{});
}

fn record(gpa: Allocator, out: *std.ArrayList(u8), tag: rec.Tag, payload: []const u8) Allocator.Error!void {
    assert(payload.len % 2 == 0 and 4 + payload.len <= std.math.maxInt(u16));
    var head: [4]u8 = undefined;
    std.mem.writeInt(u16, head[0..2], @intCast(4 + payload.len), .big);
    std.mem.writeInt(u16, head[2..4], @backingInt(tag), .big);
    try out.appendSlice(gpa, &head);
    try out.appendSlice(gpa, payload);
}
