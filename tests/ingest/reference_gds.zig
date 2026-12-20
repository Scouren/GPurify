//! The GDSII reader as it was before the stream (commit b7aae33's
//! `Library.parse` and the record-reading half of its `elements.zig`),
//! frozen here as the reference the streamed reader is checked against.
//! It shares no record loop with `src/ingest/gds/stream.zig`: it fetches
//! every record by offset from the whole bytes (`records.record`), tracks
//! the open structure with a flag, and reads each element's records
//! itself. What it shares is below the loop: the record decoders of
//! `records.zig`, the ring and path builders (`elements.Reader.ring`,
//! `stroke`, which take no record), and `Library.resolve`. Change it only
//! to follow a deliberate change of what a layout reads as.
//!
//! Contents: `parse`

const std = @import("std");
const Allocator = std.mem.Allocator;
const ingest = @import("ingest");
const geom = @import("geom");
const gds = ingest.gds;
const rec = gds.records;
const Error = gds.Error;
const Diagnostic = gds.Diagnostic;
const Library = gds.Library;
const StrId = geom.StrId;
const StrTable = geom.StrTable;

/// The name of a cell whose `STRNAME` has not been read yet.
const no_name: StrId = @fromBackingInt(std.math.maxInt(u32));

/// What one element reader writes to: the library, and the production
/// builders for a ring or a path outline, which read no record.
const Reader = struct {
    bytes: []const u8,
    build: gds.elements.Reader,

    fn boundary(r: Reader, next: usize, start: usize, kind: rec.Tag) Error!usize {
        const first = r.build.lib.xs.items.len;
        var layer: ?u16 = null;
        var datatype: ?u16 = null;
        var seen_xy = false;
        var at = next;
        const end = while (true) {
            const record = try rec.record(r.bytes, at, r.build.diag);
            switch (record.tag) {
                .layer => layer = try rec.word(record.payload, at, r.build.diag),
                .datatype, .boxtype => datatype = try rec.word(record.payload, at, r.build.diag),
                .xy => {
                    try r.points(record.payload, at);
                    seen_xy = true;
                },
                else => if (try r.elementRecord(record, at)) |done| break done,
            }
            at = record.next;
        };
        if (layer == null or datatype == null or !seen_xy) return rec.unsupported(r.build.diag, kind, start);
        if (!try r.build.ring(first, layer.?, datatype.?)) return rec.unsupported(r.build.diag, kind, start);
        return end;
    }

    fn path(r: Reader, next: usize, start: usize) Error!usize {
        const lib = r.build.lib;
        const diag = r.build.diag;
        const first = lib.xs.items.len;
        var layer: ?u16 = null;
        var datatype: ?u16 = null;
        var seen_xy = false;
        var width: i64 = 0;
        var pathtype: u16 = 0;
        var ext: [2]i64 = .{ 0, 0 };
        var at = next;
        const end = while (true) {
            const record = try rec.record(r.bytes, at, diag);
            switch (record.tag) {
                .layer => layer = try rec.word(record.payload, at, diag),
                .datatype => datatype = try rec.word(record.payload, at, diag),
                .width => width = try rec.long(record.payload, at, diag),
                .pathtype => pathtype = try rec.word(record.payload, at, diag),
                .bgnextn => ext[0] = try rec.long(record.payload, at, diag),
                .endextn => ext[1] = try rec.long(record.payload, at, diag),
                .xy => {
                    try r.points(record.payload, at);
                    seen_xy = true;
                },
                else => if (try r.elementRecord(record, at)) |done| break done,
            }
            at = record.next;
        };
        if (layer == null or datatype == null) return rec.unsupported(diag, .path, start);
        if (!seen_xy or lib.xs.items.len - first < 2) return rec.unsupported(diag, .path, start);
        if (width <= 0 or @rem(width, 2) != 0) return rec.unsupported(diag, .width, start);
        const half = @divExact(width, 2);
        const caps: [2]i64 = switch (pathtype) {
            0, 1 => .{ 0, 0 },
            2 => .{ half, half },
            4 => ext,
            else => return rec.unsupported(diag, .pathtype, start),
        };
        try r.build.stroke(first, layer.?, datatype.?, half, caps, pathtype == 1);
        return end;
    }

    fn reference(r: Reader, next: usize, start: usize, array: bool) Error!usize {
        const diag = r.build.diag;
        var name: ?StrId = null;
        var place = gds.Xform.identity;
        var cols: u32 = 1;
        var rows: u32 = 1;
        var pt: [3][2]i64 = @splat(.{ 0, 0 });
        var points_seen: usize = 0;
        var at = next;
        const end = while (true) {
            const record = try rec.record(r.bytes, at, diag);
            const payload = record.payload;
            switch (record.tag) {
                .sname => name = try r.build.strings.intern(r.build.gpa, rec.ascii(payload)),
                .strans => {
                    const flags = try rec.word(payload, at, diag);
                    if (flags & rec.strans_absolute != 0) return error.UnsupportedTransform;
                    place.flip = flags & rec.strans_reflect != 0;
                },
                .mag => place.mag = gds.elements.magnification(try rec.real(payload, at, diag)) orelse return error.UnsupportedTransform,
                .angle => place.quadrant = gds.elements.quadrant(try rec.real(payload, at, diag)) orelse return error.UnsupportedTransform,
                .colrow => {
                    cols = try rec.word(payload, at, diag);
                    rows = try rec.word(if (payload.len >= 2) payload[2..] else &.{}, at, diag);
                },
                .xy => {
                    if (payload.len % 8 != 0) return rec.truncated(diag, at);
                    points_seen = payload.len / 8;
                    for (0..@min(3, points_seen)) |k| pt[k] = rec.xy(payload[k * 8 ..][0..8]);
                },
                .elflags, .plex => {},
                .endel => break record.next,
                else => return rec.unsupported(diag, record.tag, at),
            }
            at = record.next;
        };
        const cell = name orelse return rec.unsupported(diag, .sref, start);
        if (points_seen != @as(usize, if (array) 3 else 1)) return rec.unsupported(diag, .sref, start);
        place.dx = pt[0][0];
        place.dy = pt[0][1];
        var col_step: [2]i64 = .{ 0, 0 };
        var row_step: [2]i64 = .{ 0, 0 };
        if (array) {
            if (cols == 0 or rows == 0) return error.UnsupportedTransform;
            col_step = step(pt[0], pt[1], cols) orelse return error.UnsupportedTransform;
            row_step = step(pt[0], pt[2], rows) orelse return error.UnsupportedTransform;
        }
        try r.build.lib.refs.append(r.build.gpa, .{ .cell = cell, .child = std.math.maxInt(u32), .place = place, .col_step = col_step, .row_step = row_step, .cols = cols, .rows = rows });
        return end;
    }

    fn text(r: Reader, next: usize, start: usize) Error!usize {
        const diag = r.build.diag;
        var layer: ?u16 = null;
        var texttype: ?u16 = null;
        var point: ?[2]i64 = null;
        var string: ?StrId = null;
        var at = next;
        const end = while (true) {
            const record = try rec.record(r.bytes, at, diag);
            const payload = record.payload;
            switch (record.tag) {
                .layer => layer = try rec.word(payload, at, diag),
                .texttype => texttype = try rec.word(payload, at, diag),
                .xy => {
                    if (payload.len % 8 != 0) return rec.truncated(diag, at);
                    if (payload.len != 8) return rec.unsupported(diag, .text, start);
                    point = rec.xy(payload[0..8]);
                },
                .string => string = try r.build.strings.intern(r.build.gpa, rec.ascii(payload)),
                .presentation, .pathtype, .width, .strans, .mag, .angle => {},
                else => if (try r.elementRecord(record, at)) |done| break done,
            }
            at = record.next;
        };
        if (layer == null or texttype == null or point == null or string == null) return rec.unsupported(diag, .text, start);
        try r.build.lib.texts.append(r.build.gpa, .{ .layer = layer.?, .texttype = texttype.?, .x = point.?[0], .y = point.?[1], .string = string.? });
        return end;
    }

    fn elementRecord(r: Reader, record: rec.Record, at: usize) Error!?usize {
        switch (record.tag) {
            .propattr => _ = try rec.word(record.payload, at, r.build.diag),
            .propvalue => _ = try r.build.strings.intern(r.build.gpa, rec.ascii(record.payload)),
            .elflags, .plex => {},
            .endel => return record.next,
            else => return rec.unsupported(r.build.diag, record.tag, at),
        }
        return null;
    }

    fn points(r: Reader, payload: []const u8, at: usize) Error!void {
        if (payload.len % 8 != 0) return rec.truncated(r.build.diag, at);
        var k: usize = 0;
        while (k < payload.len) : (k += 8) {
            const p = rec.xy(payload[k..][0..8]);
            try r.build.lib.xs.append(r.build.gpa, p[0]);
            try r.build.lib.ys.append(r.build.gpa, p[1]);
        }
    }
};

/// The GDSII library `bytes` hold, read as b7aae33 read it: one loop over
/// records fetched by offset, every record consumed, skipped or refused.
/// GDSII only: the caller tells OASIS apart.
pub fn parse(gpa: Allocator, bytes: []const u8, strings: *StrTable, diag: *Diagnostic) Error!Library {
    var lib: Library = .{};
    errdefer lib.deinit(gpa);
    var scratch: gds.elements.Scratch = .{};
    defer scratch.deinit(gpa);
    const r: Reader = .{ .bytes = bytes, .build = .{ .gpa = gpa, .src = null, .strings = strings, .diag = diag, .lib = &lib, .scratch = &scratch } };
    var open: ?u32 = null;
    var at: usize = 0;
    while (true) {
        const record = try rec.record(bytes, at, diag);
        switch (record.tag) {
            .endlib => break,
            .units => {
                if (record.payload.len < 8) return rec.truncated(diag, at);
                lib.metres_per_dbu = try rec.real(record.payload[8..], at, diag);
            },
            .header, .bgnlib, .libname, .reflibs, .fonts, .generations, .attrtable, .format, .mask, .endmasks, .libdirsize, .srfname, .libsecur => {},
            .bgnstr => {
                if (open != null) return rec.unsupported(diag, record.tag, at);
                open = @intCast(lib.cells.len);
                const e: u32 = @intCast(lib.elems.len);
                const f: u32 = @intCast(lib.refs.len);
                const t: u32 = @intCast(lib.texts.len);
                try lib.cells.append(gpa, .{ .name = no_name, .elem_start = e, .elem_end = e, .ref_start = f, .ref_end = f, .text_start = t, .text_end = t });
            },
            .strname => {
                const index = open orelse return rec.unsupported(diag, record.tag, at);
                lib.cells.items(.name)[index] = try strings.intern(gpa, rec.ascii(record.payload));
            },
            .endstr => {
                const index = open orelse return rec.unsupported(diag, record.tag, at);
                open = null;
                if (lib.cells.items(.name)[index] == no_name) return rec.unsupported(diag, .bgnstr, at);
                lib.cells.items(.elem_end)[index] = @intCast(lib.elems.len);
                lib.cells.items(.ref_end)[index] = @intCast(lib.refs.len);
                lib.cells.items(.text_end)[index] = @intCast(lib.texts.len);
            },
            .boundary, .box, .path, .sref, .aref, .text => {
                if (open == null) return rec.unsupported(diag, record.tag, at);
                at = switch (record.tag) {
                    .boundary, .box => try r.boundary(record.next, at, record.tag),
                    .path => try r.path(record.next, at),
                    .sref, .aref => try r.reference(record.next, at, record.tag == .aref),
                    .text => try r.text(record.next, at),
                    // else: the enclosing prong lists exactly these six
                    else => unreachable,
                };
                continue;
            },
            .node => {
                at = try rec.skipElement(bytes, record.next, diag);
                continue;
            },
            // else: the tag set is open; every record not listed is refused
            else => return rec.unsupported(diag, record.tag, at),
        }
        at = record.next;
    }
    if (open != null) return rec.truncated(diag, at);
    try lib.resolve(gpa, .refuse, diag);
    return lib;
}

// ---- private ----

/// An array pitch: `far - origin` divided by `n`, or null when it does not
/// divide exactly.
fn step(origin: [2]i64, far: [2]i64, n: u32) ?[2]i64 {
    const d = [2]i64{ far[0] - origin[0], far[1] - origin[1] };
    if (@rem(d[0], n) != 0 or @rem(d[1], n) != 0) return null;
    return .{ @divTrunc(d[0], n), @divTrunc(d[1], n) };
}
