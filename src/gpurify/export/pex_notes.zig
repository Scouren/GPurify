//! What a run's parasitic networks leave out, in the reports
//! (`Outputs.left_out`: a layer with no stated sheet resistance, the
//! nets only it joins, the finned devices a `pex_device` line skips). The parasitic files say the same in their headers.
//! Text: `pex note: <note>`, one line each, after the checks' tables.
//! JSON: `"pex_notes":["<note>", ..]`. None writes nothing.
//!
//! Contents:
//! - `pub fn writeText(w: *std.Io.Writer, notes: []const []const u8) std.Io.Writer.Error!void`
//! - `pub fn writeJson(w: *std.Io.Writer, notes: []const []const u8) std.Io.Writer.Error!void`

const std = @import("std");
const Writer = std.Io.Writer;
const writeString = @import("json.zig").writeString;

pub fn writeText(w: *Writer, notes: []const []const u8) Writer.Error!void {
    for (notes) |note| try w.print("pex note: {s}\n", .{note});
}

/// The key with a leading comma; nothing when `notes` is empty.
pub fn writeJson(w: *Writer, notes: []const []const u8) Writer.Error!void {
    if (notes.len == 0) return;
    try w.writeAll(",\"pex_notes\":[");
    for (notes, 0..) |note, i| {
        if (i > 0) try w.writeByte(',');
        try writeString(w, note);
    }
    try w.writeByte(']');
}
