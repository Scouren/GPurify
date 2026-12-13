//! OASIS edit: an OASIS file and boxes on stream pairs → the same file with
//! one `RECTANGLE` per box added at the end of its first root cell, as
//! `gds.edit.withBoxes` adds `BOUNDARY`s to a GDSII stream: every other
//! record left byte for byte, except that `START` loses its table offsets
//! (the inserted bytes move every table; a file without them is valid),
//! a `CBLOCK` the cell ends inside is replaced by the records it holds, and
//! `END` is written anew, without offsets, with a fresh CRC32.
//!
//! The boxes follow an `XYABSOLUTE` and state every field, so the modal
//! state they land in does not change them; the record after them closes
//! the cell, so they change nothing that follows.
//!
//! Contents:
//! - `pub fn withBoxes(gpa: Allocator, bytes: []const u8, boxes: []const StreamBox, diag: *Diagnostic) Error![]u8`
//! - `pub fn withBoxesIn(gpa: Allocator, bytes: []const u8, root_name: ?[]const u8, boxes: []const StreamBox, diag: *Diagnostic) Error![]u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const gds = @import("../gds/root.zig");
const Error = gds.Error;
const Diagnostic = gds.Diagnostic;
const StreamBox = gds.edit.StreamBox;
const flat_count = @import("../flat_count.zig");
const read = @import("read.zig");
const wire = @import("wire.zig");
const Out = @import("encode.zig").Out;

/// `bytes`, an OASIS file, with `boxes` added to the first cell (in file
/// order) that no placement places; the caller owns the result. The
/// reader's refusals for `bytes`; `Truncated` for a file without a root
/// cell; `CoordinateOutOfRange` for a box past the reader's coordinates.
pub fn withBoxes(gpa: Allocator, bytes: []const u8, boxes: []const StreamBox, diag: *Diagnostic) Error![]u8 {
    return withBoxesIn(gpa, bytes, null, boxes, diag);
}

/// `withBoxes` into the root cell named `root` (null: the first), as
/// `gds.edit.withBoxesIn`. `Truncated` also when no root has that name.
pub fn withBoxesIn(gpa: Allocator, bytes: []const u8, root_name: ?[]const u8, boxes: []const StreamBox, diag: *Diagnostic) Error![]u8 {
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var offsets: read.Offsets = .{};
    defer offsets.deinit(gpa);
    var lib = try read.parseEnds(gpa, bytes, &strings, &offsets, diag);
    defer lib.deinit(gpa);
    var roots: std.ArrayList(u32) = .empty;
    defer roots.deinit(gpa);
    try flat_count.rootsInto(gpa, &lib, &roots);
    const names = lib.cells.items(.name);
    const root = for (roots.items) |r| {
        if (root_name == null or std.mem.eql(u8, root_name.?, strings.resolve(names[r]))) break r;
    } else {
        diag.format = .oasis;
        diag.record = 2;
        diag.offset = offsets.end;
        return error.Truncated;
    };
    const cut = offsets.cells.items[root];
    assert(offsets.body <= cut.top and cut.top <= offsets.end);

    var o: Out = .{ .gpa = gpa };
    errdefer o.bytes.deinit(gpa);
    try o.bytes.ensureTotalCapacity(gpa, bytes.len + boxes.len * 24 + 32);
    // `START` up to its unit, then no table offsets.
    try o.bytes.appendSlice(gpa, bytes[0..offsets.unit_end]);
    for (0..13) |_| try o.uint(0);
    try o.bytes.appendSlice(gpa, bytes[offsets.body..cut.top]);
    const tail = if (cut.inner) |inner| blk: {
        // The CBLOCK at `cut.top`, which the reader has inflated before.
        var c: wire.Cursor = .{ .bytes = bytes, .at = cut.top, .diag = diag };
        const id = try c.uint();
        const method = try c.uint();
        assert(id == 34 and method == 0);
        const size = try c.uint();
        const compressed = try c.take(try c.uint());
        const inflated = read.inflate(gpa, compressed, size) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // the reader has inflated this very CBLOCK
            error.Corrupt => unreachable,
        };
        defer gpa.free(inflated);
        try o.bytes.appendSlice(gpa, inflated[0..inner]);
        try rectangles(&o, boxes, diag);
        try o.bytes.appendSlice(gpa, inflated[inner..]);
        break :blk c.at;
    } else blk: {
        try rectangles(&o, boxes, diag);
        break :blk cut.top;
    };
    try o.bytes.appendSlice(gpa, bytes[tail..offsets.end]);
    try o.end();
    return o.bytes.toOwnedSlice(gpa);
}

// ---- private ----

/// `XYABSOLUTE`, then one `RECTANGLE` per box with its width, height and
/// lower left; its layer and datatype when they differ from the last box's.
fn rectangles(o: *Out, boxes: []const StreamBox, diag: *Diagnostic) Error!void {
    try o.uint(15);
    var last: ?[2]u16 = null;
    for (boxes) |sb| {
        const b = sb.box;
        assert(b.xlo <= b.xhi and b.ylo <= b.yhi);
        for ([_]i64{ b.xlo, b.ylo, b.xhi, b.yhi }) |v| if (@abs(v) > wire.max_coord) {
            diag.coordinate = v;
            return error.CoordinateOutOfRange;
        };
        const same = if (last) |l| l[0] == sb.stream[0] and l[1] == sb.stream[1] else false;
        try o.uint(20);
        // W, H, X, Y always; L and D unless modal.
        try o.bytes.append(o.gpa, 0x78 | @as(u8, if (same) 0 else 0x03));
        if (!same) {
            try o.uint(sb.stream[0]);
            try o.uint(sb.stream[1]);
        }
        try o.uint(@intCast(b.xhi - b.xlo));
        try o.uint(@intCast(b.yhi - b.ylo));
        try o.sint(b.xlo);
        try o.sint(b.ylo);
        last = sb.stream;
    }
}
