//! OASIS writer: a GDSII stream → an OASIS file that the OASIS reader reads
//! to the `Library` the GDSII reader reads from the stream: cells, shapes,
//! placements and texts in their file order, every name inline (non-strict,
//! no name tables), every element property an `S_GDS_PROPERTY`. A
//! `BOUNDARY` or `BOX` is a `RECTANGLE` when it is the box drawn
//! counter-clockwise from its lower left, else a `POLYGON` of its points
//! less a closing one; a `PATH` keeps its centreline, half its width and
//! its `PATHTYPE`'s extensions; an `SREF` or `AREF` is a `PLACEMENT`, an
//! array a type 8 or 9 repetition of its exact pitch; a `TEXT` keeps its
//! layer, type, point and string. Repeated layers, datatypes, cells, point
//! lists, repetitions and positions are left to the modal variables. Ends
//! with a CRC32 `END`.
//!
//! The stream is read by the GDSII reader first, so what it refuses the
//! writer refuses with the same error and `diag`. On top, what OASIS cannot
//! say is refused (`UnsupportedRecord`): a cell name that is not an
//! n-string (printable, no space), a `TEXT` string that is not an a-string,
//! a round-ended `PATH` (`PATHTYPE` 1: OASIS has no round extension),
//! a second `UNITS`, an element before its structure's `STRNAME` and an
//! element of two `XY` records; `NoUnits` when a structure comes before
//! `UNITS`.
//!
//! Contents:
//! - `pub fn fromGds(gpa: Allocator, gds_bytes: []const u8, diag: *Diagnostic) Error![]u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const gds = @import("../gds/root.zig");
const Error = gds.Error;
const Diagnostic = gds.Diagnostic;
const rec = gds.records;
const elements = gds.elements;
const Out = @import("encode.zig").Out;

/// The records of one GDSII element, through its `ENDEL`, as the GDSII
/// reader has already accepted them.
const Element = struct {
    layer: u16 = 0,
    /// `DATATYPE`, `BOXTYPE` or `TEXTTYPE`.
    datatype: u16 = 0,
    width: i64 = 0,
    pathtype: u16 = 0,
    ext: [2]i64 = .{ 0, 0 },
    /// The `XY` payload: big-endian (x, y) pairs.
    xy: []const u8 = &.{},
    /// `SNAME` or `STRING`.
    name: []const u8 = &.{},
    strans: u16 = 0,
    mag: f64 = 1,
    angle: f64 = 0,
    colrow: [2]u16 = .{ 1, 1 },
    /// Each (`PROPATTR`, `PROPVALUE`) pair, in file order.
    props: []const Property = &.{},
    /// The offset past the `ENDEL`.
    next: usize = 0,
};

const Property = struct { attr: u16, value: []const u8 };

/// What the reader's modal variables hold, as last written in this cell.
const Modal = struct {
    layer: ?u16 = null,
    datatype: ?u16 = null,
    textlayer: ?u16 = null,
    texttype: ?u16 = null,
    cell: ?[]const u8 = null,
    text: ?[]const u8 = null,
    geometry: [2]i64 = .{ 0, 0 },
    placement: [2]i64 = .{ 0, 0 },
    text_xy: [2]i64 = .{ 0, 0 },
    property: bool = false,
};

const Writer = struct {
    out: Out,
    gds: []const u8,
    diag: *Diagnostic,
    modal: Modal = .{},
    /// The last point lists and repetition written, as bytes; empty when
    /// undefined. A repeat is left to the modal one.
    polygon_points: std.ArrayList(u8) = .empty,
    path_points: std.ArrayList(u8) = .empty,
    repetition: std.ArrayList(u8) = .empty,
    scratch: std.ArrayList(u8) = .empty,
    props: std.ArrayList(Property) = .empty,

    fn deinit(w: *Writer) void {
        const gpa = w.out.gpa;
        w.polygon_points.deinit(gpa);
        w.path_points.deinit(gpa);
        w.repetition.deinit(gpa);
        w.scratch.deinit(gpa);
        w.props.deinit(gpa);
    }

    /// `CELL` leaves every modal variable undefined, positions at zero.
    fn reset(w: *Writer) void {
        w.modal = .{};
        w.polygon_points.clearRetainingCapacity();
        w.path_points.clearRetainingCapacity();
        w.repetition.clearRetainingCapacity();
    }

    /// Collects an element's records from `next` through its `ENDEL`.
    fn element(w: *Writer, next: usize) Error!Element {
        const diag = w.diag;
        var e: Element = .{};
        w.props.clearRetainingCapacity();
        var attr: u16 = 0;
        var at = next;
        // Bounded by the stream: every record advances `at`.
        const end = while (true) {
            const r = try rec.record(w.gds, at, diag);
            const p = r.payload;
            switch (r.tag) {
                .endel => break r.next,
                .layer => e.layer = try rec.word(p, at, diag),
                .datatype, .boxtype, .texttype => e.datatype = try rec.word(p, at, diag),
                .width => e.width = try rec.long(p, at, diag),
                .pathtype => e.pathtype = try rec.word(p, at, diag),
                .bgnextn => e.ext[0] = try rec.long(p, at, diag),
                .endextn => e.ext[1] = try rec.long(p, at, diag),
                .xy => {
                    if (e.xy.len != 0) return rec.unsupported(diag, .xy, at);
                    e.xy = p;
                },
                .sname, .string => e.name = rec.ascii(p),
                .strans => e.strans = try rec.word(p, at, diag),
                .mag => e.mag = try rec.real(p, at, diag),
                .angle => e.angle = try rec.real(p, at, diag),
                .colrow => e.colrow = .{ try rec.word(p, at, diag), try rec.word(p[2..], at, diag) },
                .propattr => attr = try rec.word(p, at, diag),
                .propvalue => try w.props.append(w.out.gpa, .{ .attr = attr, .value = rec.ascii(p) }),
                // else: glyph records and flags, which the GDSII reader passes over
                else => {},
            }
            at = r.next;
        };
        e.next = end;
        e.props = w.props.items;
        assert(e.xy.len % 8 == 0 and e.xy.len > 0);
        return e;
    }

    /// `BOUNDARY` or `BOX` → `RECTANGLE` or `POLYGON` (module doc).
    fn boundary(w: *Writer, e: Element) Error!void {
        const o = &w.out;
        var n = e.xy.len / 8;
        const p0 = point(e.xy, 0);
        // The closing point the format repeats is the reader's to add back.
        if (n >= 2 and std.mem.eql(i64, &point(e.xy, n - 1), &p0)) n -= 1;
        if (n == 4 and isBox(e.xy)) {
            const size: [2]i64 = .{ point(e.xy, 2)[0] - p0[0], point(e.xy, 2)[1] - p0[1] };
            const square = size[0] == size[1];
            const xyb = positionBits(&w.modal.geometry, p0);
            try o.uint(20);
            try o.bytes.append(o.gpa, @as(u8, if (square) 0xc0 else 0x60) | xyb | w.layerBits(e.layer, e.datatype));
            try w.layerFields(e.layer, e.datatype);
            try o.uint(@intCast(size[0]));
            if (!square) try o.uint(@intCast(size[1]));
            return w.positionFields(p0, xyb);
        }
        try listInto(&w.scratch, o.gpa, e.xy, n);
        const same = std.mem.eql(u8, w.scratch.items, w.polygon_points.items);
        const xyb = positionBits(&w.modal.geometry, p0);
        try o.uint(21);
        try o.bytes.append(o.gpa, @as(u8, if (same) 0 else 0x20) | xyb | w.layerBits(e.layer, e.datatype));
        try w.layerFields(e.layer, e.datatype);
        if (!same) try copyOut(o, &w.polygon_points, w.scratch.items);
        try w.positionFields(p0, xyb);
    }

    /// `PATH` → `PATH`: half the width, the extension scheme of its
    /// `PATHTYPE` (0 flush, 2 half-width, 4 explicit).
    fn path(w: *Writer, e: Element) Error!void {
        assert(e.width > 0 and @rem(e.width, 2) == 0);
        const scheme: u8 = switch (e.pathtype) {
            0 => 0b0101,
            2 => 0b1010,
            4 => 0b1111,
            // else: the GDSII reader refuses every other `PATHTYPE`
            else => unreachable,
        };
        const o = &w.out;
        try listInto(&w.scratch, o.gpa, e.xy, e.xy.len / 8);
        const same = std.mem.eql(u8, w.scratch.items, w.path_points.items);
        const p0 = point(e.xy, 0);
        const xyb = positionBits(&w.modal.geometry, p0);
        try o.uint(22);
        try o.bytes.append(o.gpa, 0xc0 | @as(u8, if (same) 0 else 0x20) | xyb | w.layerBits(e.layer, e.datatype));
        try w.layerFields(e.layer, e.datatype);
        try o.uint(@intCast(@divExact(e.width, 2)));
        try o.uint(scheme);
        if (scheme == 0b1111) {
            try o.sint(e.ext[0]);
            try o.sint(e.ext[1]);
        }
        if (!same) try copyOut(o, &w.path_points, w.scratch.items);
        try w.positionFields(p0, xyb);
    }

    /// `SREF` or `AREF` → `PLACEMENT`: record 17 at magnification 1, else
    /// 18 with the magnification and angle as reals.
    fn placement(w: *Writer, e: Element, array: bool) Error!void {
        const o = &w.out;
        const p0 = point(e.xy, 0);
        const quarter = elements.quadrant(e.angle).?;
        assert(elements.magnification(e.mag) != null);
        try w.arrayInto(e.xy, array, e.colrow);
        const same_cell = if (w.modal.cell) |c| std.mem.eql(u8, c, e.name) else false;
        var info: u8 = @as(u8, if (same_cell) 0 else 0x80) | @intFromBool(e.strans & rec.strans_reflect != 0);
        info |= positionBits(&w.modal.placement, p0) << 1;
        if (w.scratch.items.len > 0) info |= 0x08;
        if (e.mag == 1) {
            try o.uint(17);
            try o.bytes.append(o.gpa, info | @as(u8, quarter) << 1);
        } else {
            try o.uint(18);
            try o.bytes.append(o.gpa, info | 0x04 | @as(u8, if (quarter != 0) 0x02 else 0));
        }
        if (!same_cell) try o.string(e.name);
        w.modal.cell = e.name;
        if (e.mag != 1) {
            try o.real(e.mag);
            if (quarter != 0) try o.real(@as(f64, @floatFromInt(quarter)) * 90);
        }
        try w.positionFields(p0, (info >> 1) & 0x18);
        try o.bytes.appendSlice(o.gpa, w.scratch.items);
    }

    /// An `AREF`'s repetition into `scratch`, empty for an `SREF` or a
    /// 1 × 1 array: type 8 for columns and rows, 9 for one of them, 0
    /// when it repeats the last one written.
    fn arrayInto(w: *Writer, xy: []const u8, array: bool, colrow: [2]u16) Allocator.Error!void {
        const gpa = w.out.gpa;
        w.scratch.clearRetainingCapacity();
        const cols = colrow[0];
        const rows = colrow[1];
        if (!array or (cols == 1 and rows == 1)) return;
        assert(cols > 0 and rows > 0);
        const p0 = point(xy, 0);
        const col_step = step(p0, point(xy, 1), cols);
        const row_step = step(p0, point(xy, 2), rows);
        var o: Out = .{ .gpa = gpa, .bytes = w.scratch };
        defer w.scratch = o.bytes;
        if (cols >= 2 and rows >= 2) {
            try o.uint(8);
            try o.uint(cols - 2);
            try o.uint(rows - 2);
            try o.gdelta(col_step);
            try o.gdelta(row_step);
        } else {
            try o.uint(9);
            try o.uint(@max(cols, rows) - 2);
            try o.gdelta(if (cols >= 2) col_step else row_step);
        }
        if (std.mem.eql(u8, o.bytes.items, w.repetition.items)) {
            o.bytes.clearRetainingCapacity();
            return o.uint(0);
        }
        try w.repetition.resize(gpa, o.bytes.items.len);
        @memcpy(w.repetition.items, o.bytes.items);
    }

    /// `TEXT` → `TEXT`: its string inline, layer, type and point.
    fn text(w: *Writer, e: Element, at: usize) Error!void {
        for (e.name) |ch| if (ch < 0x20 or ch > 0x7e) return rec.unsupported(w.diag, .string, at);
        const o = &w.out;
        const m = &w.modal;
        const p0 = point(e.xy, 0);
        const same = if (m.text) |t| std.mem.eql(u8, t, e.name) else false;
        var info: u8 = if (same) 0 else 0x40;
        if (m.textlayer != e.layer) info |= 0x01;
        if (m.texttype != e.datatype) info |= 0x02;
        info |= positionBits(&m.text_xy, p0);
        try o.uint(19);
        try o.bytes.append(o.gpa, info);
        if (!same) try o.string(e.name);
        if (info & 0x01 != 0) try o.uint(e.layer);
        if (info & 0x02 != 0) try o.uint(e.datatype);
        m.text = e.name;
        m.textlayer = e.layer;
        m.texttype = e.datatype;
        try w.positionFields(p0, info);
    }

    /// Each `PROPATTR`/`PROPVALUE` pair as an `S_GDS_PROPERTY` of two
    /// values: the attribute (unsigned) and the value (b-string).
    fn properties(w: *Writer, e: Element) Allocator.Error!void {
        const o = &w.out;
        for (e.props) |p| {
            try o.uint(28);
            // Two values, the name inline unless modal, standard.
            try o.bytes.append(o.gpa, 0x21 | @as(u8, if (w.modal.property) 0 else 0x04));
            if (!w.modal.property) try o.string("S_GDS_PROPERTY");
            w.modal.property = true;
            try o.uint(8);
            try o.uint(p.attr);
            try o.uint(11);
            try o.string(p.value);
        }
    }

    /// The L and D bits for what the modal layer and datatype do not hold.
    fn layerBits(w: *const Writer, layer: u16, datatype: u16) u8 {
        return @as(u8, @intFromBool(w.modal.layer != layer)) | @as(u8, @intFromBool(w.modal.datatype != datatype)) << 1;
    }

    fn layerFields(w: *Writer, layer: u16, datatype: u16) Allocator.Error!void {
        if (w.modal.layer != layer) try w.out.uint(layer);
        if (w.modal.datatype != datatype) try w.out.uint(datatype);
        w.modal.layer = layer;
        w.modal.datatype = datatype;
    }

    /// X then Y for the bits `positionBits` set.
    fn positionFields(w: *Writer, p: [2]i64, bits: u8) Allocator.Error!void {
        if (bits & 0x10 != 0) try w.out.sint(p[0]);
        if (bits & 0x08 != 0) try w.out.sint(p[1]);
    }
};

/// The OASIS file the GDSII stream `gds_bytes` describes, in `gpa`'s
/// memory, the caller's. Refusals as the module doc says.
pub fn fromGds(gpa: Allocator, gds_bytes: []const u8, diag: *Diagnostic) Error![]u8 {
    if (!std.mem.startsWith(u8, gds_bytes, &.{ 0x00, 0x06, 0x00, 0x02 })) return error.UnknownFormat;
    {
        var strings: geom.StrTable = .empty;
        defer strings.deinit(gpa);
        var lib = try gds.Library.parse(gpa, gds_bytes, &strings, diag);
        lib.deinit(gpa);
    }
    var w: Writer = .{ .out = .{ .gpa = gpa }, .gds = gds_bytes, .diag = diag };
    errdefer w.out.bytes.deinit(gpa);
    defer w.deinit();
    var named = false;
    var at: usize = 0;
    // Bounded by the stream: every record advances `at`.
    while (true) {
        const record = try rec.record(gds_bytes, at, diag);
        switch (record.tag) {
            .endlib => break,
            .units => {
                if (w.out.bytes.items.len != 0) return rec.unsupported(diag, .units, at);
                try w.out.start(unitOf(try rec.real(record.payload[8..], at, diag)));
            },
            .bgnstr => {
                if (w.out.bytes.items.len == 0) return error.NoUnits;
                named = false;
            },
            .strname => {
                const name = rec.ascii(record.payload);
                if (!nString(name)) return rec.unsupported(diag, .strname, at);
                try w.out.uint(14);
                try w.out.string(name);
                w.reset();
                named = true;
            },
            .boundary, .box, .path, .sref, .aref, .text => {
                if (!named) return rec.unsupported(diag, .bgnstr, at);
                const e = try w.element(record.next);
                switch (record.tag) {
                    .boundary, .box => try w.boundary(e),
                    // OASIS states no round extension (`PATHTYPE` 1).
                    .path => if (e.pathtype == 1) return rec.unsupported(diag, .pathtype, at) else try w.path(e),
                    .sref, .aref => try w.placement(e, record.tag == .aref),
                    .text => try w.text(e, at),
                    // else: the enclosing prong lists exactly these six
                    else => unreachable,
                }
                try w.properties(e);
                at = e.next;
                continue;
            },
            .node => {
                at = try rec.skipElement(gds_bytes, record.next, diag);
                continue;
            },
            // else: the library's other records, which the GDSII reader passes over
            else => {},
        }
        at = record.next;
    }
    if (w.out.bytes.items.len == 0) return error.NoUnits;
    try w.out.end();
    return w.out.bytes.toOwnedSlice(gpa);
}

// ---- private ----

/// The X (0x10) and Y (0x08) bits for the coordinates `modal` does not
/// hold; `modal` becomes `p`.
fn positionBits(modal: *[2]i64, p: [2]i64) u8 {
    const bits = @as(u8, if (modal[0] != p[0]) 0x10 else 0) | @as(u8, if (modal[1] != p[1]) 0x08 else 0);
    modal.* = p;
    return bits;
}

/// Appends `list` to the file and keeps it as the modal one.
fn copyOut(o: *Out, modal: *std.ArrayList(u8), list: []const u8) Allocator.Error!void {
    try o.bytes.appendSlice(o.gpa, list);
    try modal.resize(o.gpa, list.len);
    @memcpy(modal.items, list);
}

/// Grid steps per micrometre for `metres` per database unit: the whole
/// number it is within an eight-byte real's 1e-9, else as it comes.
fn unitOf(metres: f64) f64 {
    const per_um = 1e-6 / metres;
    const whole = @round(per_um);
    return if (whole >= 1 and whole < 1e15 and @abs(per_um - whole) <= whole * 1e-9) whole else per_um;
}

/// Whether `s` is an n-string: printable, no space, not empty.
fn nString(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |ch| if (ch < 0x21 or ch > 0x7e) return false;
    return true;
}

/// Point `i` of an `XY` payload.
fn point(xy: []const u8, i: usize) [2]i64 {
    return rec.xy(xy[i * 8 ..][0..8]);
}

/// Whether the first four points of `xy` are the box drawn
/// counter-clockwise from its lower left, both sides positive.
fn isBox(xy: []const u8) bool {
    const a = point(xy, 0);
    const b = point(xy, 1);
    const c = point(xy, 2);
    const d = point(xy, 3);
    return b[1] == a[1] and c[0] == b[0] and d[1] == c[1] and d[0] == a[0] and b[0] > a[0] and c[1] > b[1];
}

/// Points `1..n` of `xy` as a point list from point 0, into `out`
/// (cleared): type 2 when every step runs along an axis, else type 4.
fn listInto(out: *std.ArrayList(u8), gpa: Allocator, xy: []const u8, n: usize) Allocator.Error!void {
    assert(n >= 1 and n * 8 <= xy.len);
    out.clearRetainingCapacity();
    var o: Out = .{ .gpa = gpa, .bytes = out.* };
    defer out.* = o.bytes;
    var manhattan = true;
    for (1..n) |i| {
        const a = point(xy, i - 1);
        const b = point(xy, i);
        manhattan = manhattan and (a[0] == b[0] or a[1] == b[1]);
    }
    try o.uint(if (manhattan) 2 else 4);
    try o.uint(n - 1);
    for (1..n) |i| {
        const a = point(xy, i - 1);
        const b = point(xy, i);
        const d: [2]i64 = .{ b[0] - a[0], b[1] - a[1] };
        if (!manhattan) {
            try o.gdelta(d);
            continue;
        }
        // A 2-delta: the length, then 0 east, 1 north, 2 west, 3 south.
        const dir: u64 = if (d[0] > 0) 0 else if (d[1] > 0) 1 else if (d[0] < 0) 2 else 3;
        try o.uint(@max(@abs(d[0]), @abs(d[1])) << 2 | dir);
    }
}

/// The pitch from `origin` to `far` over `n` steps, which the GDSII reader
/// has checked divides exactly.
fn step(origin: [2]i64, far: [2]i64, n: u16) [2]i64 {
    assert(n > 0);
    const d = [2]i64{ far[0] - origin[0], far[1] - origin[1] };
    assert(@rem(d[0], n) == 0 and @rem(d[1], n) == 0);
    return .{ @divTrunc(d[0], n), @divTrunc(d[1], n) };
}
