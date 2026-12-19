//! Technology files (report P09): a process stack's plain-text description
//! → `Technology`, its rows as the file states them, and the writers back.
//! Two formats: Synopsys's Interconnect Technology Format (ITF, itf.zig)
//! and the Cadence-style ICT text (ict.zig), each in the open subset the
//! reader's header lists. A compiled or encrypted file, and any construct
//! outside the subset, is refused by name, never skipped.
//!
//! The table is the file's numbers in the file's units (µm, Ω/sq, Ω·µm,
//! Ω, µm²): stack layers bottom-up, each a dielectric or a conductor with
//! its bottom above the substrate; vias between two conductors; tables
//! over width and spacing (etch per side, resistivity) and over cut area
//! (resistance per via), their numbers in one pool. The deck lowers it
//! (deck/parse/technology.zig).
//!
//! Contents:
//! - `pub const Error`, `pub const Diagnostic`, `Diagnostic.text(d: *const Diagnostic) []const u8`,
//!   `Diagnostic.set(d: *Diagnostic, line: u32, comptime fmt: []const u8, args: anytype) void`
//! - `pub const Kind = enum(u8) { dielectric, conductor }`, `pub const none: u32`
//! - `pub const Technology = struct`, `Technology.layerCount(t) u32`, `Technology.viaCount(t) u32`,
//!   `Technology.find(t, name: []const u8) ?u32`, `Technology.top(t, layer: u32) f64`,
//!   `Technology.axis(t, table: u32, which: Axis) []const f64`, `Technology.values(t, table: u32) []const f64`,
//!   `pub const Axis = enum(u1) { x, y }`
//! - `pub const readItf`, `pub const writeItf` (itf.zig); `pub const readIct`, `pub const writeIct` (ict.zig)
//! - `pub const binaryAt` (lex.zig)

const std = @import("std");
const assert = std.debug.assert;

pub const readItf = @import("itf.zig").read;
pub const writeItf = @import("itf.zig").write;
pub const readIct = @import("ict.zig").read;
pub const writeIct = @import("ict.zig").write;
pub const binaryAt = @import("lex.zig").binaryAt;

/// Why a technology file was refused; `Diagnostic` says where and what.
pub const Error = error{
    /// Bytes that are not text: a compiled or encrypted file.
    Binary,
    /// Text that is not the format's syntax, or a value out of range.
    Malformed,
    /// A statement or key of the format outside the subset this reader
    /// takes, named in the diagnostic.
    Unsupported,
    OutOfMemory,
};

/// Where a refusal is (a 1-based line, 0 for the whole file) and why.
pub const Diagnostic = struct {
    line: u32 = 0,
    len: u8 = 0,
    buf: [200]u8 = undefined,

    /// The reason in words.
    pub fn text(d: *const Diagnostic) []const u8 {
        return d.buf[0..d.len];
    }

    /// Sets the line and reason; a reason past the buffer keeps what fits.
    pub fn set(d: *Diagnostic, line: u32, comptime fmt: []const u8, args: anytype) void {
        d.line = line;
        const written: []const u8 = std.fmt.bufPrint(&d.buf, fmt, args) catch &d.buf;
        d.len = @intCast(written.len);
    }
};

/// A stack layer's kind.
pub const Kind = enum(u8) { dielectric, conductor };

/// A table or layer reference that is absent.
pub const none: u32 = std.math.maxInt(u32);

/// A table's axis: `x` (width, or cut area) and `y` (spacing; empty for
/// a one-dimensional table).
pub const Axis = enum(u1) { x, y };

/// A technology file's rows, every slice in the reader's arena. Layer
/// columns are parallel, bottom-up by `bottom_um` (a tie in file order
/// from the bottom); a column that does not apply to a row's kind, or a
/// value the file does not state, is NaN, and an absent table `none`.
/// Via columns are parallel; table columns are parallel, each table's
/// numbers in `numbers`: `x` then `y` then `x.len · max(1, y.len)` values,
/// row-major by `x`.
pub const Technology = struct {
    /// The file's technology name; empty when it states none.
    name: []const u8 = "",
    /// ITF's `GLOBAL_TEMPERATURE`, °C; NaN when not stated.
    temperature_c: f64 = std.math.nan(f64),
    layer_name: std.ArrayList([]const u8) = .empty,
    layer_kind: std.ArrayList(Kind) = .empty,
    bottom_um: std.ArrayList(f64) = .empty,
    thickness_um: std.ArrayList(f64) = .empty,
    /// A dielectric's relative permittivity.
    er: std.ArrayList(f64) = .empty,
    /// A conductor's least width and spacing.
    wmin_um: std.ArrayList(f64) = .empty,
    smin_um: std.ArrayList(f64) = .empty,
    /// A conductor's sheet resistance (ITF `RPSQ`), or its resistivity
    /// (`RHO`); a conductor states one of the two.
    rpsq_ohm: std.ArrayList(f64) = .empty,
    rho_ohm_um: std.ArrayList(f64) = .empty,
    /// A conductor's etch per side over width and spacing (positive
    /// narrows), and its resistivity over width and spacing.
    etch_table: std.ArrayList(u32) = .empty,
    rho_table: std.ArrayList(u32) = .empty,
    via_name: std.ArrayList([]const u8) = .empty,
    /// The conductor rows a via joins, `from` below `to`.
    via_from: std.ArrayList(u32) = .empty,
    via_to: std.ArrayList(u32) = .empty,
    /// The resistance of one cut and the cut area it is stated at.
    via_rpv_ohm: std.ArrayList(f64) = .empty,
    via_area_um2: std.ArrayList(f64) = .empty,
    /// Resistance per cut over cut area.
    via_rpv_table: std.ArrayList(u32) = .empty,
    table_x_len: std.ArrayList(u32) = .empty,
    table_y_len: std.ArrayList(u32) = .empty,
    table_start: std.ArrayList(u32) = .empty,
    numbers: std.ArrayList(f64) = .empty,

    pub fn layerCount(t: *const Technology) u32 {
        return @intCast(t.layer_name.items.len);
    }

    pub fn viaCount(t: *const Technology) u32 {
        return @intCast(t.via_name.items.len);
    }

    /// The layer row named `name`, or null.
    pub fn find(t: *const Technology, name: []const u8) ?u32 {
        for (t.layer_name.items, 0..) |n, i| if (std.mem.eql(u8, n, name)) return @intCast(i);
        return null;
    }

    /// A layer's top: its bottom plus its thickness.
    pub fn top(t: *const Technology, layer: u32) f64 {
        return t.bottom_um.items[layer] + t.thickness_um.items[layer];
    }

    /// A table's grid along `which`.
    pub fn axis(t: *const Technology, table: u32, which: Axis) []const f64 {
        const start = t.table_start.items[table];
        const nx = t.table_x_len.items[table];
        return switch (which) {
            .x => t.numbers.items[start..][0..nx],
            .y => t.numbers.items[start + nx ..][0..t.table_y_len.items[table]],
        };
    }

    /// A table's values, row-major by `x`.
    pub fn values(t: *const Technology, table: u32) []const f64 {
        const nx = t.table_x_len.items[table];
        const ny = t.table_y_len.items[table];
        const start = t.table_start.items[table] + nx + ny;
        assert(start <= t.numbers.items.len);
        return t.numbers.items[start..][0 .. nx * @max(1, ny)];
    }
};

// ---- tests ----

test {
    _ = @import("lex.zig");
    _ = @import("itf.zig");
    _ = @import("ict.zig");
}
