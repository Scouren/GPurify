//! OASIS reader spine: SEMI P39 bytes → one `Library`, the hierarchy intact,
//! in the tables the GDSII reader fills, so everything after the reader
//! (`flatten`, `flat_count`, the checks) reads either format alike. One
//! pass over the records, a `CBLOCK` inflated and read in place; names
//! given by reference number are resolved once the file is read, wherever
//! their table sits; `Library.resolve` then ties placements to cells.
//!
//! Records (SEMI P39 record ids): `PAD` (0) skipped; `START` (1) gives the
//! unit and says where the table offsets are; `END` (2) is 256 bytes and its
//! CRC32 or CHECKSUM32 is verified when it states one, over every byte from
//! the magic through the validation-scheme byte; the name records (3-12)
//! fill the tables and end the cell before them; `CELL` (13, 14) opens a
//! cell and resets the modal variables; `XYABSOLUTE`/`XYRELATIVE` (15, 16)
//! set the xy-mode; the elements (17-26) are read by `place.zig` and
//! `shapes.zig`; `PROPERTY` (28, 29) is read and dropped as the GDSII reader
//! drops properties: an `S_GDS_PROPERTY` string on a shape or text is
//! interned as a `PROPVALUE` is, and a property on a placement is refused
//! as one on an `SREF` is; `XNAME` (30, 31) is read and ignored (a name no
//! accepted record uses); `CIRCLE` (27) is read by `shapes.zig` as a
//! polygon of grid points within a stated error (`geom.arc`);
//! `XELEMENT` and `XGEOMETRY` (32, 33) are refused,
//! whose meaning is not public; `CBLOCK` (34) is inflated (DEFLATE, RFC
//! 1951). The table offsets are read and not used: names resolve after the
//! whole file, so strict and non-strict files read alike.
//!
//! Contents:
//! - `pub const magic`, `pub const unresolved`, `pub const Limits`, `pub const CellEnd`,
//!   `pub const Offsets`, `Offsets.deinit(o: *Offsets, gpa: Allocator) void`
//! - `pub fn parse(gpa: Allocator, bytes: []const u8, limits: Limits, strings: *StrTable, diag: *Diagnostic) Error!Library`
//! - `pub fn parseEnds(gpa: Allocator, bytes: []const u8, strings: *StrTable, offsets: *Offsets, diag: *Diagnostic) Error!Library`
//! - `pub fn inflate(gpa: Allocator, compressed: []const u8, size: u64) error{ OutOfMemory, Corrupt }![]u8`
//! - `pub const Reader`, `Reader.inCell(r: *const Reader, c: *const Cursor) Error!void`,
//!   `Reader.position(r: *Reader, c: *Cursor, info: u8, which: Which) Error![2]i64`,
//!   `Reader.repetition(r: *Reader, c: *Cursor, present: bool) Error!?Repetition`,
//!   `Reader.budget(r: *Reader, c: *const Cursor, rep: ?Repetition, kind: Budget) Error!void`,
//!   `Reader.pend(r: *Reader, kind: Pending.Kind, row: usize, refnum: u64, at: usize) Allocator.Error!void`
//! - `pub const Which = enum { geometry, placement, text }`, `pub const Budget = enum { shapes, labels }`, `pub const Pending`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const gds = @import("../gds/root.zig");
const Error = gds.Error;
const Diagnostic = gds.Diagnostic;
const Library = gds.Library;
const elements = gds.elements;
const max_flat_polygons = @import("../flat_count.zig").max_flat_polygons;
const wire = @import("wire.zig");
const Cursor = wire.Cursor;
const repetition_ = @import("repetition.zig");
const Repetition = repetition_.Repetition;
const names = @import("names.zig");
const Modal = @import("modal.zig").Modal;
const place = @import("place.zig");
const shapes = @import("shapes.zig");

/// The first bytes of every OASIS file.
pub const magic = "%SEMI-OASIS\r\n";

/// The name a cell, placement or text holds until its reference number
/// resolves.
pub const unresolved: StrId = @fromBackingInt(std.math.maxInt(u32));

/// What the reader may expand from repetitions before refusing, and what
/// it does with two cells of one name.
pub const Limits = struct {
    /// The most shapes, and separately the most texts, the file's records
    /// expand to: past it, `TooManyPolygons` or `TooManyLabels` with
    /// `diag.count`. The flattener's own cap by default, since a layout
    /// past it is refused there anyway.
    max_expanded: u64 = max_flat_polygons,
    /// Refused (`DuplicateCell`) unless the caller keeps them to settle.
    duplicates: gds.Duplicates = .refuse,
};

/// Where a cell's records end: the record after its last one, at `top` in
/// the file, or at `inner` in the inflated bytes of the `CBLOCK` at `top`.
pub const CellEnd = struct { top: usize, inner: ?usize };

/// Where an edit cuts the file: each cell's end, one row per cell, the
/// offset past `START`'s unit and past `START`, and `END`'s offset.
pub const Offsets = struct {
    cells: std.ArrayList(CellEnd) = .empty,
    unit_end: usize = 0,
    body: usize = 0,
    end: usize = 0,

    pub fn deinit(o: *Offsets, gpa: Allocator) void {
        o.cells.deinit(gpa);
    }
};

/// Which modal position a record moves.
pub const Which = enum { geometry, placement, text };

/// Which expansion count a repetition charges.
pub const Budget = enum { shapes, labels };

/// A table row whose name is a reference number, resolved after the file.
pub const Pending = struct {
    pub const Kind = enum { cell, ref, text };
    kind: Kind,
    row: u32,
    refnum: u64,
    /// The referring record's offset, for the refusal when nothing defines it.
    at: usize,
};

/// The state one file is read with; the element readers write through it.
pub const Reader = struct {
    gpa: Allocator,
    strings: *StrTable,
    diag: *Diagnostic,
    lib: *Library,
    limits: Limits,
    offsets: ?*Offsets,
    el: elements.Reader,
    modal: Modal = .{},
    cells: names.Table(StrId) = .{},
    texts: names.Table(StrId) = .{},
    /// Whether each property name is `S_GDS_PROPERTY`.
    propnames: names.Table(bool) = .{},
    /// Property strings, as views of the file or of `inflated`.
    propstrings: names.Table([]const u8) = .{},
    pending: std.ArrayList(Pending) = .empty,
    /// The open cell's row; null outside a cell.
    open: ?u32 = null,
    /// What the next `PROPERTY` belongs to.
    owner: enum { file, name, cell, element, placement } = .file,
    tables_in_end: bool = false,
    /// Shapes and texts expanded so far, held to `limits`.
    shapes: u64 = 0,
    labels: u64 = 0,
    /// Every `CBLOCK`'s inflated bytes, alive until `parse` returns.
    inflated: std.ArrayList([]u8) = .empty,
    /// A shape's vertices relative to its position, reused per record.
    rel: std.ArrayList([2]i64) = .empty,

    /// Refuses an element record outside a cell.
    pub fn inCell(r: *const Reader, c: *const Cursor) Error!void {
        if (r.open == null) return c.fail(error.UnsupportedRecord);
    }

    /// The record's position: its x if `info` has bit 4 (`X`), its y if
    /// bit 3 (`Y`), each absolute or added to the modal one by the
    /// xy-mode, and stored back.
    pub fn position(r: *Reader, c: *Cursor, info: u8, which: Which) Error![2]i64 {
        const m = &r.modal;
        const xy: [2]*i64 = switch (which) {
            .geometry => .{ &m.geometry_x, &m.geometry_y },
            .placement => .{ &m.placement_x, &m.placement_y },
            .text => .{ &m.text_x, &m.text_y },
        };
        for (xy, [2]u8{ 0x10, 0x08 }) |v, bit| if (info & bit != 0) {
            const read = try c.coord(try c.sint(), wire.max_coord);
            v.* = if (m.relative) try c.add(v.*, read) else read;
        };
        assert(@abs(xy[0].*) <= wire.max_coord and @abs(xy[1].*) <= wire.max_coord);
        return .{ xy[0].*, xy[1].* };
    }

    /// The record's repetition when `present`, which becomes the modal one;
    /// null for a single position.
    pub fn repetition(r: *Reader, c: *Cursor, present: bool) Error!?Repetition {
        if (!present) return null;
        const rep = try repetition_.decode(c, r.gpa, r.modal.repetition, &r.modal.repetition_buf);
        r.modal.repetition = rep;
        return rep;
    }

    /// Charges `rep`'s positions (one for none) to `kind`'s count; past
    /// `limits.max_expanded`, refused before anything is expanded.
    pub fn budget(r: *Reader, c: *const Cursor, rep: ?Repetition, kind: Budget) Error!void {
        const n = if (rep) |p| p.count() else 1;
        const count = switch (kind) {
            .shapes => &r.shapes,
            .labels => &r.labels,
        };
        count.* +|= n;
        if (count.* <= r.limits.max_expanded) return;
        r.diag.count = count.*;
        return c.fail(if (kind == .shapes) error.TooManyPolygons else error.TooManyLabels);
    }

    /// Notes that table row `row` of `kind` is named by `refnum`.
    pub fn pend(r: *Reader, kind: Pending.Kind, row: usize, refnum: u64, at: usize) Allocator.Error!void {
        try r.pending.append(r.gpa, .{ .kind = kind, .row = @intCast(row), .refnum = refnum, .at = at });
    }

    // ---- private ----

    fn deinit(r: *Reader) void {
        r.modal.deinit(r.gpa);
        r.cells.deinit(r.gpa);
        r.texts.deinit(r.gpa);
        r.propnames.deinit(r.gpa);
        r.propstrings.deinit(r.gpa);
        r.pending.deinit(r.gpa);
        for (r.inflated.items) |b| r.gpa.free(b);
        r.inflated.deinit(r.gpa);
        r.rel.deinit(r.gpa);
    }

    /// `START`: the version, the unit (grid steps per micrometre), and
    /// whether the table offsets follow here or in `END`.
    fn start(r: *Reader, c: *Cursor) Error!void {
        c.record_at = c.at;
        c.record = 1;
        if (try c.uint() != 1) return c.fail(error.UnsupportedRecord);
        if (!std.mem.eql(u8, try c.string(.a), "1.0")) return c.fail(error.UnknownFormat);
        const unit = try c.real();
        // NaN and the non-positive units are refused by `Library.grid`.
        r.lib.metres_per_dbu = 1e-6 / unit;
        const unit_end = c.at;
        switch (try c.uint()) {
            0 => try skipOffsets(c),
            1 => r.tables_in_end = true,
            else => return c.fail(error.UnsupportedRecord),
        }
        if (r.offsets) |o| {
            o.unit_end = unit_end;
            o.body = c.at;
        }
    }

    /// Reads records until `END` (`base` null: the file) or the end of a
    /// `CBLOCK`'s bytes (`base` its offset); returns whether `END` was read.
    fn records(r: *Reader, c: *Cursor, base: ?usize) Error!bool {
        // Bounded by the stream: every record consumes its id at least.
        while (c.at < c.bytes.len or base == null) {
            const here: CellEnd = if (base) |b| .{ .top = b, .inner = c.at } else .{ .top = c.at, .inner = null };
            c.record_at = base orelse c.at;
            c.record = 0xff;
            const id = try c.uint();
            c.record = @intCast(@min(id, 0xff));
            switch (id) {
                0 => {},
                1 => return c.fail(error.UnsupportedRecord),
                2 => {
                    if (base != null) return c.fail(error.UnsupportedRecord);
                    try r.closeCell(here);
                    if (r.offsets) |o| o.end = here.top;
                    try r.end(c);
                    return true;
                },
                3...12 => {
                    try r.closeCell(here);
                    try r.name(c, @intCast(id));
                    r.owner = .name;
                },
                13, 14 => {
                    try r.closeCell(here);
                    try r.cell(c, id == 13);
                    r.owner = .cell;
                },
                15, 16 => r.modal.relative = id == 16,
                17, 18 => {
                    try place.placement(r, c, id == 18);
                    r.owner = .placement;
                },
                19 => {
                    try place.text(r, c);
                    r.owner = .element;
                },
                20...27 => {
                    try shapes.shape(r, c, @intCast(id));
                    r.owner = .element;
                },
                28, 29 => try r.property(c, id == 29),
                30, 31 => {
                    _ = try c.uint();
                    _ = try c.string(.b);
                    if (id == 31) _ = try c.uint();
                },
                34 => {
                    if (base != null) return c.fail(error.UnsupportedRecord);
                    try r.cblock(c);
                },
                // XELEMENT, XGEOMETRY (module doc), and every id past 34.
                else => return c.fail(error.UnsupportedRecord),
            }
        }
        return false;
    }

    /// Ends the open cell, if any, at `here`.
    fn closeCell(r: *Reader, here: CellEnd) Allocator.Error!void {
        const row = r.open orelse return;
        r.open = null;
        const lib = r.lib;
        lib.cells.items(.elem_end)[row] = @intCast(lib.elems.len);
        lib.cells.items(.ref_end)[row] = @intCast(lib.refs.len);
        lib.cells.items(.text_end)[row] = @intCast(lib.texts.len);
        if (r.offsets) |o| try o.cells.append(r.gpa, here);
    }

    /// A name record (3-12): one row of its table. `LAYERNAME` (11, 12)
    /// names layers the deck already maps by number: read, not kept.
    fn name(r: *Reader, c: *Cursor, id: u8) Error!void {
        const explicit = id % 2 == 0;
        const defined = switch (id) {
            3, 4 => blk: {
                const s = try r.strings.intern(r.gpa, try c.string(.n));
                break :blk r.cells.define(r.gpa, if (explicit) try c.uint() else null, s);
            },
            5, 6 => blk: {
                const s = try r.strings.intern(r.gpa, try c.string(.a));
                break :blk r.texts.define(r.gpa, if (explicit) try c.uint() else null, s);
            },
            7, 8 => blk: {
                const gds_name = std.mem.eql(u8, try c.string(.n), "S_GDS_PROPERTY");
                break :blk r.propnames.define(r.gpa, if (explicit) try c.uint() else null, gds_name);
            },
            9, 10 => blk: {
                const s = try c.string(.b);
                break :blk r.propstrings.define(r.gpa, if (explicit) try c.uint() else null, s);
            },
            11, 12 => {
                _ = try c.string(.n);
                for (0..2) |_| try skipInterval(c);
                return;
            },
            else => unreachable, // `records` dispatches exactly 3-12 here
        };
        defined catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else c.fail(error.UnsupportedRecord);
    }

    /// `CELL` by reference number (13) or by name (14): a new cell row.
    fn cell(r: *Reader, c: *Cursor, by_refnum: bool) Error!void {
        r.modal.reset();
        const lib = r.lib;
        var named: StrId = unresolved;
        if (by_refnum) {
            try r.pend(.cell, lib.cells.len, try c.uint(), c.record_at);
        } else named = try r.strings.intern(r.gpa, try c.string(.n));
        r.open = @intCast(lib.cells.len);
        try lib.cells.append(r.gpa, .{
            .name = named,
            .elem_start = @intCast(lib.elems.len),
            .elem_end = @intCast(lib.elems.len),
            .ref_start = @intCast(lib.refs.len),
            .ref_end = @intCast(lib.refs.len),
            .text_start = @intCast(lib.texts.len),
            .text_end = @intCast(lib.texts.len),
        });
    }

    /// `PROPERTY` (28) or the repeat of the last one (29): read and dropped
    /// (module doc). Info byte `UUUUVCNS`: U the value count (15: a count
    /// follows), V reuse the last value list, C a name follows (N: by
    /// reference number), S a standard property.
    fn property(r: *Reader, c: *Cursor, repeat: bool) Error!void {
        const m = &r.modal;
        if (r.owner == .placement) return c.fail(error.UnsupportedRecord);
        if (repeat) {
            if (m.property_gds == null or !m.value_list) return c.fail(error.UnsupportedRecord);
            return;
        }
        const info = try c.byte();
        if (info & 0x04 != 0) {
            m.property_gds = if (info & 0x02 != 0)
                r.propnames.get(try c.uint()) orelse false
            else
                std.mem.eql(u8, try c.string(.n), "S_GDS_PROPERTY");
        }
        const gds_name = m.property_gds orelse return c.fail(error.UnsupportedRecord);
        if (info & 0x08 != 0) {
            if (info >> 4 != 0 or !m.value_list) return c.fail(error.UnsupportedRecord);
            return;
        }
        const n = if (info >> 4 == 15) try c.uint() else info >> 4;
        // Every value takes a byte at least.
        if (n > c.bytes.len - c.at) return c.fail(error.Truncated);
        var value: ?[]const u8 = null;
        for (0..@intCast(n)) |i| {
            const kind = try c.uint();
            const s: ?[]const u8 = switch (kind) {
                0...7 => blk: {
                    _ = try c.realOf(kind);
                    break :blk null;
                },
                8, 9 => blk: {
                    _ = try c.uint();
                    break :blk null;
                },
                10 => try c.string(.a),
                11 => try c.string(.b),
                12 => try c.string(.n),
                13, 14, 15 => r.propstrings.get(try c.uint()),
                else => return c.fail(error.UnsupportedRecord),
            };
            if (i == 1) value = s;
        }
        m.value_list = true;
        // As the GDSII reader interns an element's PROPVALUE, NULs trimmed.
        if (gds_name and r.owner == .element) if (value) |v| {
            _ = try r.strings.intern(r.gpa, std.mem.trimEnd(u8, v, "\x00"));
        };
    }

    /// `CBLOCK`: DEFLATE bytes inflated and read as records in place.
    fn cblock(r: *Reader, c: *Cursor) Error!void {
        const at = c.record_at;
        if (try c.uint() != 0) return c.fail(error.UnsupportedRecord);
        const size = try c.uint();
        const packed_bytes = try c.take(try c.uint());
        const bytes = inflate(r.gpa, packed_bytes, size) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else c.fail(error.UnsupportedRecord);
        errdefer r.gpa.free(bytes);
        try r.inflated.append(r.gpa, bytes);
        var inner: Cursor = .{ .bytes = bytes, .at = 0, .diag = c.diag };
        _ = try r.records(&inner, at);
        assert(inner.at == bytes.len);
    }

    /// `END`: the table offsets if `START` deferred them, the padding, and
    /// the validation (module doc); exactly 256 bytes.
    fn end(r: *Reader, c: *Cursor) Error!void {
        const at = c.record_at;
        if (r.tables_in_end) try skipOffsets(c);
        _ = try c.string(.b);
        const scheme = try c.uint();
        if (scheme > 2) return c.fail(error.UnsupportedRecord);
        if (scheme != 0) {
            const signed = c.at;
            const want = std.mem.readInt(u32, (try c.take(4))[0..4], .little);
            const got = if (scheme == 1) std.hash.Crc32.hash(c.bytes[0..signed]) else checksum32(c.bytes[0..signed]);
            if (got != want) return c.fail(error.ChecksumMismatch);
        }
        if (c.at - at != 256) return c.fail(error.UnsupportedRecord);
    }

    /// Names every row a reference number named, or refuses the first
    /// reference no record defines.
    fn resolveNames(r: *Reader, c: *Cursor) Error!void {
        const lib = r.lib;
        for (r.pending.items) |p| {
            const table = if (p.kind == .text) &r.texts else &r.cells;
            const id = table.get(p.refnum) orelse {
                c.record = if (p.kind == .text) 5 else 3;
                c.record_at = p.at;
                return c.fail(error.UnsupportedRecord);
            };
            switch (p.kind) {
                .cell => lib.cells.items(.name)[p.row] = id,
                .ref => lib.refs.items(.cell)[p.row] = id,
                .text => lib.texts.items(.string)[p.row] = id,
            }
        }
    }
};

/// Reads an OASIS file whole (module doc). On error, `strings` may have
/// gained names and `diag` names the record (`diag.format == .oasis`).
pub fn parse(gpa: Allocator, bytes: []const u8, limits: Limits, strings: *StrTable, diag: *Diagnostic) Error!Library {
    return parseInto(gpa, bytes, limits, strings, null, diag);
}

/// `parse` with the default limits that also records where each cell's
/// records end and where `START` and `END` sit: where an edit cuts.
pub fn parseEnds(gpa: Allocator, bytes: []const u8, strings: *StrTable, offsets: *Offsets, diag: *Diagnostic) Error!Library {
    offsets.cells.clearRetainingCapacity();
    return parseInto(gpa, bytes, .{}, strings, offsets, diag);
}

/// A raw DEFLATE stream's `size` bytes; the caller owns them. `Corrupt`
/// unless it inflates to exactly `size`. DEFLATE expands at most 1032-fold,
/// so a `size` past that is refused before anything is allocated: memory
/// stays within a fixed multiple of the file.
pub fn inflate(gpa: Allocator, compressed: []const u8, size: u64) error{ OutOfMemory, Corrupt }![]u8 {
    if (size > (compressed.len + 1) * 1032) return error.Corrupt;
    const out = try gpa.alloc(u8, @intCast(size));
    errdefer gpa.free(out);
    const window = try gpa.alloc(u8, std.compress.flate.max_window_len);
    defer gpa.free(window);
    var input: std.Io.Reader = .fixed(compressed);
    var d: std.compress.flate.Decompress = .init(&input, .raw, window);
    d.reader.readSliceAll(out) catch return error.Corrupt;
    // Nothing may follow the declared bytes.
    if (d.reader.takeByte()) |_| return error.Corrupt else |err| switch (err) {
        error.EndOfStream => {},
        error.ReadFailed => return error.Corrupt,
    }
    assert(out.len == size);
    return out;
}

// ---- private ----

fn parseInto(gpa: Allocator, bytes: []const u8, limits: Limits, strings: *StrTable, offsets: ?*Offsets, diag: *Diagnostic) Error!Library {
    if (!std.mem.startsWith(u8, bytes, magic)) return error.UnknownFormat;
    var lib: Library = .{};
    errdefer lib.deinit(gpa);
    var scratch: elements.Scratch = .{};
    defer scratch.deinit(gpa);
    var r: Reader = .{
        .gpa = gpa,
        .strings = strings,
        .diag = diag,
        .lib = &lib,
        .limits = limits,
        .offsets = offsets,
        .el = .{ .gpa = gpa, .src = null, .strings = strings, .diag = diag, .lib = &lib, .scratch = &scratch },
    };
    defer r.deinit();
    var c: Cursor = .{ .bytes = bytes, .at = magic.len, .diag = diag };
    try r.start(&c);
    if (!try r.records(&c, null)) unreachable; // the top level reads to END or fails
    try r.resolveNames(&c);
    try lib.resolve(gpa, limits.duplicates, diag);
    if (offsets) |o| assert(o.cells.items.len == lib.cells.len and o.body <= o.end);
    return lib;
}

/// The six table-offset pairs (strict flag, offset) of `START` or `END`.
fn skipOffsets(c: *Cursor) Error!void {
    for (0..12) |_| _ = try c.uint();
}

/// A `LAYERNAME` interval: its type, then none, one or two bounds.
fn skipInterval(c: *Cursor) Error!void {
    const bounds: u8 = switch (try c.uint()) {
        0 => 0,
        1, 2, 3 => 1,
        4 => 2,
        else => return c.fail(error.UnsupportedRecord),
    };
    for (0..bounds) |_| _ = try c.uint();
}

/// CHECKSUM32: the bytes summed modulo 2³².
fn checksum32(bytes: []const u8) u32 {
    var sum: u32 = 0;
    for (bytes) |b| sum +%= b;
    return sum;
}
