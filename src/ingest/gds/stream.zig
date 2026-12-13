//! A layout file read as a stream: a `std.Io.Reader` → one `Library`, the
//! file seen through a window of at most `window_bytes` at a time, never
//! held whole. Every GDSII record is fetched once, in file order, and its
//! payload decoded before the next is fetched, so the window need hold one
//! record: one that spans two reads of the file is assembled in it, and
//! every offset a refusal names is the file's own, as a read of the whole
//! file gives it. A gzip file is inflated one member at a time into the
//! window (`Layout`). OASIS is not streamed: its name tables may sit at the
//! end of the file (offsets in `END`) and its `CBLOCK`s inflate inside it,
//! so `read` takes an OASIS file into memory whole, as before, and hands it
//! to `oasis.parse`. Cites: the GDSII Stream Format manual, release 6.0 (a
//! record's two-byte length, so no record passes 65535 bytes); RFC 1952
//! (gzip members, one after another).
//!
//! Contents:
//! - `pub const window_bytes`, `pub const Buffers = struct { file, inflate, window }`
//! - `pub const Source = struct`, `Source.record(s: *Source, at: usize, diag: *Diagnostic) Error!Record`,
//!   `Source.skipElement(s: *Source, start: usize, diag: *Diagnostic) Error!usize`
//! - `pub const Layout = struct`, `Layout.open(l: *Layout, file: *std.Io.Reader, buffers: *Buffers) Error!*std.Io.Reader`
//! - `pub fn read(gpa: Allocator, reader: *std.Io.Reader, duplicates: Duplicates, strings: *StrTable, diag: *Diagnostic) Error!Library`
//! - `pub fn records(gpa: Allocator, src: *Source, strings: *StrTable, diag: *Diagnostic) Error!Library`
//! - `pub fn libraryRecord(lib: *Library, record: Record, at: usize, diag: *Diagnostic) Error!bool`
//! - `pub fn structure(r: elements.Reader, start: usize, next: usize) Error!usize`
//! - `pub const gds_header`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const flate = std.compress.flate;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const gds = @import("root.zig");
const Error = gds.Error;
const Diagnostic = gds.Diagnostic;
const Library = gds.Library;
const Duplicates = gds.Duplicates;
const rec = @import("records.zig");
const Record = rec.Record;
const elements = @import("elements.zig");
const oasis = @import("../oasis/root.zig");

/// The window a GDSII stream is read through: one record at most, since a
/// record's length is two bytes. A reader's buffer this long holds any
/// record of any file.
pub const window_bytes: usize = 1 << 16;

/// The memory one streamed read uses, sized once: the caller allocates it
/// (`gpa.create`) and frees it when the read returns.
pub const Buffers = struct {
    /// The file reader's buffer: the window itself for a plain file.
    file: [window_bytes]u8,
    /// A gzip member's history.
    inflate: [flate.max_window_len]u8,
    /// The window a gzip file is inflated into.
    window: [window_bytes]u8,
};

/// A GDSII `HEADER` record's first four bytes: length 6, type 0, data type 2.
pub const gds_header = [4]u8{ 0x00, 0x06, 0x00, 0x02 };

/// The records of a stream, one at a time, at the file offsets they have.
/// A record's payload is valid until the next call.
pub const Source = struct {
    /// The window: its buffer holds every record of the input
    /// (`window_bytes`, or the whole input).
    reader: *std.Io.Reader,
    /// The file offset of the reader's next byte.
    at: usize = 0,
    /// What `records` does with two structures of one name.
    duplicates: Duplicates = .refuse,

    /// The record at `at`, which must be the next one: records are read in
    /// file order. `Truncated` at `at` for a length under 4 (which would
    /// never advance), an odd one, or one running past the end, as the
    /// whole-file decoder (`records.record`) refuses them; `Io` when the
    /// reader fails.
    pub fn record(s: *Source, at: usize, diag: *Diagnostic) Error!Record {
        assert(at == s.at);
        const head = s.reader.peek(4) catch |err| return failed(err, diag, at);
        const len: usize = std.mem.readInt(u16, head[0..2], .big);
        const tag: rec.Tag = @fromBackingInt(std.mem.readInt(u16, head[2..4], .big));
        // Longer than the window: only a window that is the whole input is
        // shorter than a record can be, and there it runs past the end.
        if (len < 4 or len % 2 != 0 or len > s.reader.buffer.len) return rec.truncated(diag, at);
        const bytes = s.reader.take(len) catch |err| return failed(err, diag, at);
        assert(bytes.len == len);
        s.at = at + len;
        return .{ .tag = tag, .payload = bytes[4..], .next = s.at };
    }

    /// Consumes an element whose records carry nothing kept, through its
    /// `ENDEL`; returns the offset past it.
    pub fn skipElement(s: *Source, start: usize, diag: *Diagnostic) Error!usize {
        var at = start;
        while (true) {
            const r = try s.record(at, diag);
            assert(r.next > at);
            at = r.next;
            if (r.tag == .endel) return at;
        }
    }
};

/// What a layout file is read through: the file reader itself, or, for a
/// gzip file, its members inflated one after another into a window. Must
/// not move while the reader `open` returned is in use.
pub const Layout = struct {
    file: *std.Io.Reader,
    inflate: []u8,
    member: flate.Decompress,
    /// The inflated stream; its buffer is `Buffers.window`.
    interface: std.Io.Reader,

    /// The reader `read` takes: `file` itself (whose buffer must be
    /// `buffers.file`), or `l.interface` when its bytes open with the gzip
    /// magic. `Io` when the file cannot be read.
    pub fn open(l: *Layout, file: *std.Io.Reader, buffers: *Buffers) Error!*std.Io.Reader {
        assert(file.buffer.len >= window_bytes);
        const head = peekUpTo(file, gzip_magic.len) catch return error.Io;
        if (!std.mem.eql(u8, head, &gzip_magic)) return file;
        l.* = .{
            .file = file,
            .inflate = &buffers.inflate,
            .member = .init(file, .gzip, &buffers.inflate),
            .interface = .{ .vtable = &.{ .stream = streamMembers }, .buffer = &buffers.window, .seek = 0, .end = 0 },
        };
        return &l.interface;
    }
};

/// The name of a cell whose `STRNAME` has not been read yet.
const no_name: StrId = @fromBackingInt(std.math.maxInt(u32));

/// A gzip member's first two bytes.
const gzip_magic = [2]u8{ 0x1f, 0x8b };

/// The library `reader`'s bytes hold, read through its buffer (the window):
/// GDSII record by record, OASIS whole (module doc). Refuses what
/// `Library.parse` refuses, at the same offsets, and, as `readGdsBytes`
/// did before parsing, bytes in no known format (`UnknownFormat`) and a
/// stream that cannot be read or inflated to its end (`Io`, whatever the
/// bytes before said). The buffer must hold the longest record the input
/// has: `window_bytes` holds any. Strings are interned in file order. Two
/// structures of one name are refused or kept as `duplicates` says.
pub fn read(gpa: Allocator, reader: *std.Io.Reader, duplicates: Duplicates, strings: *StrTable, diag: *Diagnostic) Error!Library {
    var lib = readFormat(gpa, reader, duplicates, strings, diag) catch |err| {
        if (err == error.OutOfMemory or err == error.Io) return err;
        // The whole-file reader read every byte before it parsed one.
        _ = reader.discardRemaining() catch return error.Io;
        return err;
    };
    errdefer lib.deinit(gpa);
    // Bytes after `ENDLIB` (block padding) are ignored, but must read.
    _ = reader.discardRemaining() catch return error.Io;
    return lib;
}

/// The GDSII record stream from `src.at` (a `HEADER`) through `ENDLIB`,
/// into one library: every record consumed, skipped, or refused. Glyph
/// records on a `TEXT` and properties are accepted and discarded. Cell
/// names, `TEXT`s, `SNAME`s and `PROPVALUE`s are interned in file order.
/// On error, `strings` may have gained names.
pub fn records(gpa: Allocator, src: *Source, strings: *StrTable, diag: *Diagnostic) Error!Library {
    var lib: Library = .{};
    errdefer lib.deinit(gpa);
    var scratch: elements.Scratch = .{};
    defer scratch.deinit(gpa);
    const r: elements.Reader = .{ .gpa = gpa, .src = src, .strings = strings, .diag = diag, .lib = &lib, .scratch = &scratch };
    var at: usize = src.at;
    while (true) {
        const record = try src.record(at, diag);
        if (record.tag == .endlib) break;
        if (try libraryRecord(&lib, record, at, diag)) {
            at = record.next;
            continue;
        }
        at = switch (record.tag) {
            .bgnstr => try structure(r, at, record.next),
            // A NODE has no shape and no name: nothing to record.
            .node => try src.skipElement(record.next, diag),
            // else: an element or a structure's record outside a structure
            else => return rec.unsupported(diag, record.tag, at),
        };
    }
    try lib.resolve(gpa, src.duplicates, diag);
    return lib;
}

/// Reads a record the library level carries wherever it stands: `UNITS`
/// (sets `lib.metres_per_dbu`) and the header records, ignored. False for
/// any other record, untouched.
pub fn libraryRecord(lib: *Library, record: Record, at: usize, diag: *Diagnostic) Error!bool {
    switch (record.tag) {
        // Coordinates stay database units; `UNITS` only names their size.
        .units => {
            if (record.payload.len < 8) return rec.truncated(diag, at);
            lib.metres_per_dbu = try rec.real(record.payload[8..], at, diag);
        },
        .header, .bgnlib, .libname, .reflibs, .fonts, .generations, .attrtable, .format, .mask, .endmasks, .libdirsize, .srfname, .libsecur => {},
        // else: not a library-level record; the caller reads it
        else => return false,
    }
    return true;
}

/// One structure, its `BGNSTR` at `start` and its next record at `next`,
/// through its `ENDSTR`, appended to `r.lib` as one cell; returns the
/// offset past `ENDSTR`. A structure without `STRNAME` is refused at its
/// `ENDSTR`, and one still open at `ENDLIB` is `Truncated` there.
pub fn structure(r: elements.Reader, start: usize, next: usize) Error!usize {
    const lib = r.lib;
    const src = r.src.?;
    const index = rows(lib.cells.len);
    assert(start < next);
    // Named by STRNAME; a structure without one is refused at ENDSTR.
    try lib.cells.append(r.gpa, .{
        .name = no_name,
        .elem_start = rows(lib.elems.len),
        .elem_end = rows(lib.elems.len),
        .ref_start = rows(lib.refs.len),
        .ref_end = rows(lib.refs.len),
        .text_start = rows(lib.texts.len),
        .text_end = rows(lib.texts.len),
    });
    var at = next;
    while (true) {
        const record = try src.record(at, r.diag);
        if (try libraryRecord(lib, record, at, r.diag)) {
            at = record.next;
            continue;
        }
        at = switch (record.tag) {
            .strname => blk: {
                lib.cells.items(.name)[index] = try r.strings.intern(r.gpa, rec.ascii(record.payload));
                break :blk record.next;
            },
            .endstr => {
                if (lib.cells.items(.name)[index] == no_name) return rec.unsupported(r.diag, .bgnstr, at);
                lib.cells.items(.elem_end)[index] = rows(lib.elems.len);
                lib.cells.items(.ref_end)[index] = rows(lib.refs.len);
                lib.cells.items(.text_end)[index] = rows(lib.texts.len);
                return record.next;
            },
            .boundary, .box => try r.boundary(record.next, at, record.tag),
            .path => try r.path(record.next, at),
            .sref, .aref => try r.reference(record.next, at, record.tag == .aref),
            .text => try r.text(record.next, at),
            .node => try src.skipElement(record.next, r.diag),
            .endlib => return rec.truncated(r.diag, at),
            // else: the tag set is open; every record not listed is refused
            else => return rec.unsupported(r.diag, record.tag, at),
        };
    }
}

// ---- private ----

/// `Truncated` at `at` when the stream ended, `Io` when it failed.
fn failed(err: std.Io.Reader.Error, diag: *Diagnostic, at: usize) Error {
    return switch (err) {
        error.EndOfStream => rec.truncated(diag, at),
        error.ReadFailed => error.Io,
    };
}

/// The next `n` bytes, or every byte left when fewer remain.
fn peekUpTo(r: *std.Io.Reader, n: usize) std.Io.Reader.ShortError![]u8 {
    assert(n <= r.buffer.len);
    r.fill(n) catch |err| switch (err) {
        error.EndOfStream => {},
        error.ReadFailed => return error.ReadFailed,
    };
    const buffered = r.buffered();
    return buffered[0..@min(n, buffered.len)];
}

/// `Layout.interface`'s stream: the current member's bytes, then the next
/// member's. Bytes after a member that open no other are not gzip, and a
/// member cut short does not inflate: both fail the read (`Io`), as the
/// whole-file inflate did.
fn streamMembers(io_r: *std.Io.Reader, w: *std.Io.Writer, limit: std.Io.Limit) std.Io.Reader.StreamError!usize {
    const l: *Layout = @alignCast(@fieldParentPtr("interface", io_r));
    return l.member.reader.stream(w, limit) catch |err| switch (err) {
        error.EndOfStream => {
            const next = peekUpTo(l.file, gzip_magic.len) catch return error.ReadFailed;
            if (next.len == 0) return error.EndOfStream;
            if (!std.mem.eql(u8, next, &gzip_magic)) return error.ReadFailed;
            l.member = .init(l.file, .gzip, l.inflate);
            return 0;
        },
        error.ReadFailed, error.WriteFailed => |e| return e,
    };
}

/// The format by the first bytes: OASIS read whole, GDSII as records.
fn readFormat(gpa: Allocator, reader: *std.Io.Reader, duplicates: Duplicates, strings: *StrTable, diag: *Diagnostic) Error!Library {
    const head = peekUpTo(reader, oasis.magic.len) catch return error.Io;
    if (oasis.isOasis(head)) {
        const bytes = reader.allocRemaining(gpa, .unlimited) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.ReadFailed, error.StreamTooLong => error.Io,
        };
        defer gpa.free(bytes);
        return oasis.parse(gpa, bytes, .{ .duplicates = duplicates }, strings, diag);
    }
    if (!std.mem.startsWith(u8, head, &gds_header)) return error.UnknownFormat;
    var src: Source = .{ .reader = reader, .duplicates = duplicates };
    return records(gpa, &src, strings, diag);
}

/// A table length as the `u32` rows are indexed by.
fn rows(len: usize) u32 {
    return @intCast(len);
}
