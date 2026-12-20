//! OASIS shapes: a `RECTANGLE`, `POLYGON`, `PATH`, `TRAPEZOID`,
//! `CTRAPEZOID` or `CIRCLE` record (20-27) → one ring per position appended to the
//! `Library`, each closed by the GDSII reader's own `ring` (repeats and the
//! closing point dropped, a keyhole split, a clockwise ring reversed) or,
//! for a path, stroked by its own `stroke`: a shape reads the same from
//! either format. A path's extensions are lengths, so every OASIS scheme
//! is the GDSII `PATHTYPE` 4 stroke; a half-width of 0 is refused as a
//! GDSII width of 0 is. Trapezoid and the 26 CTRAPEZOID types: SEMI P39,
//! their records' figures, each vertex checked against KLayout 0.30.12
//! reading the same bytes. A `CIRCLE` is flattened as `geom.arc` states:
//! `segments(r)` grid points, within `errorBound(r)` (under one grid unit
//! below a radius of about 6.8 million) of the true circle.
//!
//! Contents:
//! - `pub fn shape(r: *Reader, c: *Cursor, id: u8) Error!void`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Error = @import("../gds/root.zig").Error;
const wire = @import("wire.zig");
const Cursor = wire.Cursor;
const Reader = @import("read.zig").Reader;
const repetition = @import("repetition.zig");
const Repetition = repetition.Repetition;

/// A path's stroke: half-width and the two extensions.
const Path = struct { half: i64, caps: [2]i64 };

/// Each type's vertices, counter-clockwise, as `(a, b, c, d)` for the
/// point `(a·w + b·h, c·w + d·h)`; types 16-23 are triangles (three rows).
const ctraps = [26][4][4]i8{
    .{ .{ 0, 0, 0, 0 }, .{ 1, 0, 0, 0 }, .{ 1, -1, 0, 1 }, .{ 0, 0, 0, 1 } },
    .{ .{ 0, 0, 0, 0 }, .{ 1, -1, 0, 0 }, .{ 1, 0, 0, 1 }, .{ 0, 0, 0, 1 } },
    .{ .{ 0, 0, 0, 0 }, .{ 1, 0, 0, 0 }, .{ 1, 0, 0, 1 }, .{ 0, 1, 0, 1 } },
    .{ .{ 0, 1, 0, 0 }, .{ 1, 0, 0, 0 }, .{ 1, 0, 0, 1 }, .{ 0, 0, 0, 1 } },
    .{ .{ 0, 0, 0, 0 }, .{ 1, 0, 0, 0 }, .{ 1, -1, 0, 1 }, .{ 0, 1, 0, 1 } },
    .{ .{ 0, 1, 0, 0 }, .{ 1, -1, 0, 0 }, .{ 1, 0, 0, 1 }, .{ 0, 0, 0, 1 } },
    .{ .{ 0, 0, 0, 0 }, .{ 1, -1, 0, 0 }, .{ 1, 0, 0, 1 }, .{ 0, 1, 0, 1 } },
    .{ .{ 0, 1, 0, 0 }, .{ 1, 0, 0, 0 }, .{ 1, -1, 0, 1 }, .{ 0, 0, 0, 1 } },
    .{ .{ 0, 0, 0, 0 }, .{ 1, 0, 0, 0 }, .{ 1, 0, -1, 1 }, .{ 0, 0, 0, 1 } },
    .{ .{ 0, 0, 0, 0 }, .{ 1, 0, 0, 0 }, .{ 1, 0, 0, 1 }, .{ 0, 0, -1, 1 } },
    .{ .{ 0, 0, 0, 0 }, .{ 1, 0, 1, 0 }, .{ 1, 0, 0, 1 }, .{ 0, 0, 0, 1 } },
    .{ .{ 0, 0, 1, 0 }, .{ 1, 0, 0, 0 }, .{ 1, 0, 0, 1 }, .{ 0, 0, 0, 1 } },
    .{ .{ 0, 0, 0, 0 }, .{ 1, 0, 1, 0 }, .{ 1, 0, -1, 1 }, .{ 0, 0, 0, 1 } },
    .{ .{ 0, 0, 1, 0 }, .{ 1, 0, 0, 0 }, .{ 1, 0, 0, 1 }, .{ 0, 0, -1, 1 } },
    .{ .{ 0, 0, 0, 0 }, .{ 1, 0, 1, 0 }, .{ 1, 0, 0, 1 }, .{ 0, 0, -1, 1 } },
    .{ .{ 0, 0, 1, 0 }, .{ 1, 0, 0, 0 }, .{ 1, 0, -1, 1 }, .{ 0, 0, 0, 1 } },
    .{ .{ 0, 0, 0, 0 }, .{ 1, 0, 0, 0 }, .{ 0, 0, 1, 0 }, .{ 0, 0, 0, 0 } },
    .{ .{ 0, 0, 0, 0 }, .{ 1, 0, 1, 0 }, .{ 0, 0, 1, 0 }, .{ 0, 0, 0, 0 } },
    .{ .{ 0, 0, 0, 0 }, .{ 1, 0, 0, 0 }, .{ 1, 0, 1, 0 }, .{ 0, 0, 0, 0 } },
    .{ .{ 1, 0, 0, 0 }, .{ 1, 0, 1, 0 }, .{ 0, 0, 1, 0 }, .{ 0, 0, 0, 0 } },
    .{ .{ 0, 0, 0, 0 }, .{ 0, 2, 0, 0 }, .{ 0, 1, 0, 1 }, .{ 0, 0, 0, 0 } },
    .{ .{ 0, 1, 0, 0 }, .{ 0, 2, 0, 1 }, .{ 0, 0, 0, 1 }, .{ 0, 0, 0, 0 } },
    .{ .{ 0, 0, 0, 0 }, .{ 1, 0, 1, 0 }, .{ 0, 0, 2, 0 }, .{ 0, 0, 0, 0 } },
    .{ .{ 1, 0, 0, 0 }, .{ 1, 0, 2, 0 }, .{ 0, 0, 1, 0 }, .{ 0, 0, 0, 0 } },
    .{ .{ 0, 0, 0, 0 }, .{ 1, 0, 0, 0 }, .{ 1, 0, 0, 1 }, .{ 0, 0, 0, 1 } },
    .{ .{ 0, 0, 0, 0 }, .{ 1, 0, 0, 0 }, .{ 1, 0, 1, 0 }, .{ 0, 0, 1, 0 } },
};

/// Reads shape record `id` (20-26) and appends its rings. The info byte's
/// low five bits are the same in all: `X`, `Y`, `R` the position and
/// repetition, `D` and `L` the datatype and layer; the top three are the
/// record's own (module doc of each reader below).
pub fn shape(r: *Reader, c: *Cursor, id: u8) Error!void {
    assert(id >= 20 and id <= 27);
    try r.inCell(c);
    const m = &r.modal;
    const info = try c.byte();
    if (info & 0x01 != 0) m.layer = try c.narrow(u16, try c.uint());
    if (info & 0x02 != 0) m.datatype = try c.narrow(u16, try c.uint());
    const pair: [2]u16 = .{ m.layer orelse return c.fail(error.UnsupportedRecord), m.datatype orelse return c.fail(error.UnsupportedRecord) };
    r.rel.clearRetainingCapacity();
    // The record's own fields, into `r.rel` as offsets from its position.
    const path: ?Path = switch (id) {
        20 => try rectangle(r, c, info),
        21 => try polygon(r, c, info),
        22 => try pathOf(r, c, info),
        23, 24, 25 => try trapezoid(r, c, info, id),
        26 => try ctrapezoid(r, c, info),
        27 => try circle(r, c, info),
        else => unreachable, // asserted above
    };
    const xy = try r.position(c, info, .geometry);
    const rep = try r.repetition(c, info & 0x04 != 0);
    try r.budget(c, rep, .shapes);
    try emit(r, c, xy, rep, pair, path);
}

// ---- private ----

/// `RECTANGLE`, `SWH`: S square (no height follows; the height is the
/// width), W the width, H the height. A box, counter-clockwise from its
/// lower left.
fn rectangle(r: *Reader, c: *Cursor, info: u8) Error!?Path {
    const m = &r.modal;
    const square = info & 0x80 != 0;
    if (square and info & 0x20 != 0) return c.fail(error.UnsupportedRecord);
    if (info & 0x40 != 0) m.geometry_w = try c.length();
    if (info & 0x20 != 0) m.geometry_h = try c.length();
    const w = m.geometry_w orelse return c.fail(error.UnsupportedRecord);
    if (square) m.geometry_h = w;
    const h = m.geometry_h orelse return c.fail(error.UnsupportedRecord);
    try ring(r, &.{ .{ 0, 0 }, .{ w, 0 }, .{ w, h }, .{ 0, h } });
    return null;
}

/// `POLYGON`, `00P`: P a point list follows. The ring is the position, then
/// each point, closed back to the position.
fn polygon(r: *Reader, c: *Cursor, info: u8) Error!?Path {
    const m = &r.modal;
    if (info & 0xc0 != 0) return c.fail(error.UnsupportedRecord);
    if (info & 0x20 != 0) {
        try c.pointList(r.gpa, true, &m.polygon_points);
        m.polygon_defined = true;
    }
    if (!m.polygon_defined) return c.fail(error.UnsupportedRecord);
    try r.rel.append(r.gpa, .{ 0, 0 });
    try r.rel.appendSlice(r.gpa, m.polygon_points.items);
    try r.rel.append(r.gpa, .{ 0, 0 });
    return null;
}

/// `PATH`, `EWP`: E an extension scheme follows (`0000SSEE`, start then
/// end: 0 the modal one, 1 flush, 2 the half-width, 3 a signed length
/// follows), W the half-width, P a point list. The centreline is the
/// position, then each point.
fn pathOf(r: *Reader, c: *Cursor, info: u8) Error!?Path {
    const m = &r.modal;
    if (info & 0x40 != 0) m.path_halfwidth = try c.length();
    if (info & 0x80 != 0) {
        const scheme = try c.uint();
        if (scheme > 0x0f) return c.fail(error.UnsupportedRecord);
        // The half-width scheme takes the half-width read just above.
        for ([2]*?i64{ &m.path_start, &m.path_end }, [2]u6{ 2, 0 }) |ext, shift| switch ((scheme >> shift) & 3) {
            0 => {},
            1 => ext.* = 0,
            2 => ext.* = m.path_halfwidth orelse return c.fail(error.UnsupportedRecord),
            3 => ext.* = try c.coord(try c.sint(), wire.max_coord),
            else => unreachable, // two bits
        };
    }
    if (info & 0x20 != 0) {
        try c.pointList(r.gpa, false, &m.path_points);
        m.path_defined = true;
    }
    const half = m.path_halfwidth orelse return c.fail(error.UnsupportedRecord);
    const caps: [2]i64 = .{ m.path_start orelse return c.fail(error.UnsupportedRecord), m.path_end orelse return c.fail(error.UnsupportedRecord) };
    if (!m.path_defined) return c.fail(error.UnsupportedRecord);
    // No width has no area, and a centreline needs two points.
    if (half == 0 or m.path_points.items.len == 0) return c.fail(error.UnsupportedRecord);
    try r.rel.append(r.gpa, .{ 0, 0 });
    try r.rel.appendSlice(r.gpa, m.path_points.items);
    return .{ .half = half, .caps = caps };
}

/// `TRAPEZOID`, `OWH`: O vertical, W and H the box, then delta-a and
/// delta-b (record 23; 24 only delta-a, 25 only delta-b, the other 0). A
/// horizontal one runs its bottom edge from `(max(0, -a), 0)` to
/// `(w - max(0, b), 0)` and its top from `(max(0, a), h)` to
/// `(w - max(0, -b), h)`; a vertical one is the same with the axes and
/// sides swapped: left side `(0, max(0, a))` to `(0, h - max(0, -b))`,
/// right `(w, max(0, -a))` to `(w, h - max(0, b))`.
fn trapezoid(r: *Reader, c: *Cursor, info: u8, id: u8) Error!?Path {
    const m = &r.modal;
    if (info & 0x40 != 0) m.geometry_w = try c.length();
    if (info & 0x20 != 0) m.geometry_h = try c.length();
    const w = m.geometry_w orelse return c.fail(error.UnsupportedRecord);
    const h = m.geometry_h orelse return c.fail(error.UnsupportedRecord);
    const a = if (id != 25) try c.coord(try c.sint(), wire.max_coord) else 0;
    const b = if (id != 24) try c.coord(try c.sint(), wire.max_coord) else 0;
    const pos = struct {
        fn f(v: i64) i64 {
            return @max(v, 0);
        }
    }.f;
    if (info & 0x80 != 0) {
        try ring(r, &.{ .{ 0, pos(a) }, .{ w, pos(-a) }, .{ w, h - pos(b) }, .{ 0, h - pos(-b) } });
    } else try ring(r, &.{ .{ pos(-a), 0 }, .{ w - pos(b), 0 }, .{ w - pos(-b), h }, .{ pos(a), h } });
    return null;
}

/// `CTRAPEZOID`, `TWH`: T the type (0-25) follows, then W and H. Types
/// 16-19 and 25 take the height from the width, 20 and 21 the width from
/// twice the height, 22 and 23 the height from twice the width, each
/// stored back as the modal value.
fn ctrapezoid(r: *Reader, c: *Cursor, info: u8) Error!?Path {
    const m = &r.modal;
    if (info & 0x80 != 0) m.ctrapezoid_type = try c.narrow(u8, try c.uint());
    if (info & 0x40 != 0) m.geometry_w = try c.length();
    if (info & 0x20 != 0) m.geometry_h = try c.length();
    const kind = m.ctrapezoid_type orelse return c.fail(error.UnsupportedRecord);
    if (kind > 25) return c.fail(error.UnsupportedRecord);
    switch (kind) {
        16...19, 25 => m.geometry_h = m.geometry_w orelse return c.fail(error.UnsupportedRecord),
        20, 21 => m.geometry_w = try c.coord(2 * (m.geometry_h orelse return c.fail(error.UnsupportedRecord)), wire.max_coord),
        22, 23 => m.geometry_h = try c.coord(2 * (m.geometry_w orelse return c.fail(error.UnsupportedRecord)), wire.max_coord),
        else => {},
    }
    const w = m.geometry_w orelse return c.fail(error.UnsupportedRecord);
    const h = m.geometry_h orelse return c.fail(error.UnsupportedRecord);
    const row = ctraps[kind];
    var pts: [4][2]i64 = undefined;
    for (row[0..ctrapCorners(kind)], 0..) |k, i| pts[i] = .{ k[0] * w + k[1] * h, k[2] * w + k[3] * h };
    try ring(r, pts[0..ctrapCorners(kind)]);
    return null;
}

/// `CIRCLE`, `00r`: r a radius follows. The ring is `geom.arc`'s
/// flattening about the position; a radius of 0, or past `2^40`, is
/// refused.
fn circle(r: *Reader, c: *Cursor, info: u8) Error!?Path {
    const m = &r.modal;
    if (info & 0xc0 != 0) return c.fail(error.UnsupportedRecord);
    if (info & 0x20 != 0) m.circle_radius = try c.length();
    const radius = m.circle_radius orelse return c.fail(error.UnsupportedRecord);
    if (radius <= 0 or radius > 1 << 40) return c.fail(error.UnsupportedRecord);
    assert(r.rel.items.len == 0);
    try geom.arc.circleInto(r.gpa, radius, &r.rel);
    try r.rel.append(r.gpa, r.rel.items[0]);
    return null;
}

fn ctrapCorners(kind: u8) usize {
    return if (kind >= 16 and kind <= 23) 3 else 4;
}

/// Appends `corners`, then the first again as the closing point.
fn ring(r: *Reader, corners: []const [2]i64) Error!void {
    try r.rel.appendSlice(r.gpa, corners);
    try r.rel.append(r.gpa, corners[0]);
}

/// `r.rel` placed at `xy` and every position of `rep`: a ring each, or a
/// stroked centreline each when `path`.
fn emit(r: *Reader, c: *Cursor, xy: [2]i64, rep: ?Repetition, pair: [2]u16, path: ?Path) Error!void {
    const lib = r.lib;
    var at: repetition.Positions = .init(rep orelse .{ .list = &.{.{ 0, 0 }} });
    while (at.next()) |o| {
        const first = lib.xs.items.len;
        const origin: [2]i64 = .{ try c.add(xy[0], o[0]), try c.add(xy[1], o[1]) };
        for (r.rel.items) |p| {
            try lib.xs.append(r.gpa, try c.add(origin[0], p[0]));
            try lib.ys.append(r.gpa, try c.add(origin[1], p[1]));
        }
        if (path) |s| {
            r.el.stroke(first, pair[0], pair[1], s.half, s.caps, false) catch |err| return c.fail(err);
        } else if (!try r.el.ring(first, pair[0], pair[1])) return c.fail(error.UnsupportedRecord);
    }
}
