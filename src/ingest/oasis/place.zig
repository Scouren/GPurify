//! OASIS placements and texts: a `PLACEMENT` (17, 18) or `TEXT` (19) record
//! → `Ref` or `Text` rows of the `Library`, as the GDSII reader makes them
//! from an `SREF`/`AREF` or a `TEXT`. A placement's transform is the GDSII
//! one, and refused where the GDSII reader refuses it: reflection about x
//! first, then the counter-clockwise turn, then the magnification, then
//! the move (SEMI P39, the PLACEMENT record; KLayout reads it so); a turn
//! off a quarter or a magnification not whole is `UnsupportedTransform`. A
//! lattice repetition becomes one `Ref` array, as an `AREF` does; a list
//! repetition one `Ref` per position. A text repeats into one `Text` per
//! position.
//!
//! Contents:
//! - `pub fn placement(r: *Reader, c: *Cursor, general: bool) Error!void`
//! - `pub fn text(r: *Reader, c: *Cursor) Error!void`

const std = @import("std");
const assert = std.debug.assert;
const gds = @import("../gds.zig");
const Error = gds.Error;
const Xform = gds.Xform;
const elements = @import("../gds_elements.zig");
const wire = @import("wire.zig");
const Cursor = wire.Cursor;
const read = @import("read.zig");
const Reader = read.Reader;
const repetition = @import("repetition.zig");

/// `PLACEMENT`. Record 17's info byte is `CNXYRAAF`: C a cell follows (N:
/// by reference number), X and Y the position, R a repetition, AA the
/// quarter turn, F the reflection. Record 18 (`general`) is `CNXYRMAF`, M
/// and A each a real that follows: the magnification and the angle in
/// degrees.
pub fn placement(r: *Reader, c: *Cursor, general: bool) Error!void {
    try r.inCell(c);
    const m = &r.modal;
    const info = try c.byte();
    if (info & 0x80 != 0) m.placement_cell = if (info & 0x40 != 0)
        .{ .refnum = try c.uint() }
    else
        .{ .id = try r.strings.intern(r.gpa, try c.string(.n)) };
    const cell = m.placement_cell orelse return c.fail(error.UnsupportedRecord);
    var at = Xform.identity;
    at.flip = info & 0x01 != 0;
    if (general) {
        if (info & 0x04 != 0) at.mag = elements.magnification(try c.real()) orelse return c.fail(error.UnsupportedTransform);
        if (info & 0x02 != 0) at.quadrant = elements.quadrant(try c.real()) orelse return c.fail(error.UnsupportedTransform);
    } else at.quadrant = @intCast((info >> 1) & 3);
    // X and Y sit one bit higher here than in every other element.
    const xy = try r.position(c, info >> 1, .placement);
    at.dx = xy[0];
    at.dy = xy[1];
    const rep = try r.repetition(c, info & 0x08 != 0);
    const refs = &r.lib.refs;
    const first = refs.len;
    if (rep) |p| switch (p) {
        .lattice => |l| try refs.append(r.gpa, .{ .cell = undefined, .child = std.math.maxInt(u32), .place = at, .col_step = l.col_step, .row_step = l.row_step, .cols = l.cols, .rows = l.rows }),
        .list => |offsets| for (offsets) |o| {
            var moved = at;
            moved.dx = try c.add(at.dx, o[0]);
            moved.dy = try c.add(at.dy, o[1]);
            try refs.append(r.gpa, .{ .cell = undefined, .child = std.math.maxInt(u32), .place = moved, .col_step = .{ 0, 0 }, .row_step = .{ 0, 0 }, .cols = 1, .rows = 1 });
        },
    } else try refs.append(r.gpa, .{ .cell = undefined, .child = std.math.maxInt(u32), .place = at, .col_step = .{ 0, 0 }, .row_step = .{ 0, 0 }, .cols = 1, .rows = 1 });
    for (first..refs.len) |row| switch (cell) {
        .id => |id| refs.items(.cell)[row] = id,
        .refnum => |n| {
            refs.items(.cell)[row] = read.unresolved;
            try r.pend(.ref, row, n, c.record_at);
        },
    };
    assert(refs.len > first);
}

/// `TEXT`, info byte `0CNXYRTL`: C a string follows (N: by reference
/// number), X and Y the position, R a repetition, T the text type, L the
/// text layer.
pub fn text(r: *Reader, c: *Cursor) Error!void {
    try r.inCell(c);
    const m = &r.modal;
    const info = try c.byte();
    if (info & 0x80 != 0) return c.fail(error.UnsupportedRecord);
    if (info & 0x40 != 0) m.text_string = if (info & 0x20 != 0)
        .{ .refnum = try c.uint() }
    else
        .{ .id = try r.strings.intern(r.gpa, try c.string(.a)) };
    const string = m.text_string orelse return c.fail(error.UnsupportedRecord);
    if (info & 0x01 != 0) m.textlayer = try c.narrow(u16, try c.uint());
    if (info & 0x02 != 0) m.texttype = try c.narrow(u16, try c.uint());
    const layer = m.textlayer orelse return c.fail(error.UnsupportedRecord);
    const texttype = m.texttype orelse return c.fail(error.UnsupportedRecord);
    const xy = try r.position(c, info, .text);
    const rep = try r.repetition(c, info & 0x04 != 0);
    try r.budget(c, rep, .labels);
    const texts = &r.lib.texts;
    const first = texts.len;
    var at: repetition.Positions = .init(rep orelse .{ .list = &.{.{ 0, 0 }} });
    while (at.next()) |o| {
        const id = switch (string) {
            .id => |id| id,
            .refnum => |n| blk: {
                try r.pend(.text, texts.len, n, c.record_at);
                break :blk read.unresolved;
            },
        };
        try texts.append(r.gpa, .{ .layer = layer, .texttype = texttype, .x = try c.add(xy[0], o[0]), .y = try c.add(xy[1], o[1]), .string = id });
    }
    assert(texts.len > first);
}
