//! Results databases and layout dumps (gap report F02, F19, F21): a run's
//! findings with their marker geometry as KLayout's `.lyrdb` or the ASCII
//! results format, the violation heat map, and the derived layers as
//! GDSII. Only re-exports, and the root-cell lookup the writers share.
//!
//! Contents:
//! - `categories`, `lyrdb`, `ascii`, `heatmap`, `dump`
//! - `Report`, `writeLyrdb`, `writeAscii`, `HeatMap`, `windowOf`, `heatMapInto`, `writeHeatMapJson`
//! - `readGdsBytes`, `GdsError`, `GdsDiagnostic` (ingest.gds), for a caller that imports only gpurify
//! - `pub fn rootCells(gpa: Allocator, arena: Allocator, gds: []const u8, diag: *ingest.gds.Diagnostic) ingest.gds.Error![]const []const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const ingest = @import("ingest");

pub const categories = @import("categories.zig");
pub const lyrdb = @import("lyrdb.zig");
pub const ascii = @import("ascii.zig");
pub const heatmap = @import("heatmap.zig");
pub const dump = @import("dump.zig");

pub const Report = categories.Report;
pub const writeLyrdb = lyrdb.writeLyrdb;
pub const writeAscii = ascii.writeAscii;
pub const HeatMap = heatmap.HeatMap;
pub const windowOf = heatmap.windowOf;
pub const heatMapInto = heatmap.heatMapInto;
pub const writeHeatMapJson = heatmap.writeHeatMapJson;
pub const readGdsBytes = ingest.gds.readGdsBytes;
pub const GdsError = ingest.gds.Error;
pub const GdsDiagnostic = ingest.gds.Diagnostic;

/// Every structure of `gds` (GDSII or OASIS) that no reference places, in
/// file order, names copied into `arena`: the cells a flattened run's
/// findings may lie in. A results database names one cell per item, so
/// its caller wants exactly one. `Truncated` for a stream with none.
pub fn rootCells(gpa: Allocator, arena: Allocator, gds: []const u8, diag: *ingest.gds.Diagnostic) ingest.gds.Error![]const []const u8 {
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var lib = try ingest.gds.Library.parse(gpa, gds, &strings, diag);
    defer lib.deinit(gpa);
    const placed = try gpa.alloc(bool, lib.cells.len);
    defer gpa.free(placed);
    @memset(placed, false);
    for (lib.refs.items(.child)) |child| placed[child] = true;
    var roots: std.ArrayList([]const u8) = .empty;
    for (placed, lib.cells.items(.name)) |is_placed, name| {
        if (!is_placed) try roots.append(arena, try arena.dupe(u8, strings.resolve(name)));
    }
    if (roots.items.len == 0) return error.Truncated;
    assert(roots.items.len <= lib.cells.len);
    return roots.items;
}

// ---- tests ----

test {
    _ = categories;
    _ = lyrdb;
    _ = ascii;
    _ = heatmap;
    _ = dump;
}
