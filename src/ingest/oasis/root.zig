//! OASIS (SEMI P39) read and write: the files beside this one, re-exported.
//! The reader fills the GDSII reader's `Library` (read.zig); the writer
//! turns a GDSII stream into OASIS (write.zig); an edit adds boxes to an
//! OASIS file's first root cell as `gds.edit.withBoxes` does to a GDSII
//! one (edit.zig). A file is OASIS by its first bytes, never its name.
//!
//! Contents:
//! - `pub fn isOasis(bytes: []const u8) bool`
//! - `parse`, `parseEnds`, `Limits`, `CellEnd`, `magic` (read.zig)
//! - `fromGds` (write.zig), `withBoxes`, `withBoxesIn` (edit.zig)

const std = @import("std");
const read = @import("read.zig");
const write = @import("write.zig");
const edit = @import("edit.zig");

pub const parse = read.parse;
pub const parseEnds = read.parseEnds;
pub const Limits = read.Limits;
pub const CellEnd = read.CellEnd;
pub const magic = read.magic;
pub const fromGds = write.fromGds;
pub const withBoxes = edit.withBoxes;
pub const withBoxesIn = edit.withBoxesIn;

/// Whether `bytes` open with the OASIS magic, `%SEMI-OASIS` and CR LF.
pub fn isOasis(bytes: []const u8) bool {
    return std.mem.startsWith(u8, bytes, magic);
}

// ---- tests ----

test {
    _ = @import("wire.zig");
    _ = @import("repetition.zig");
    _ = @import("names.zig");
    _ = @import("read.zig");
    _ = @import("write.zig");
    _ = @import("edit.zig");
}
