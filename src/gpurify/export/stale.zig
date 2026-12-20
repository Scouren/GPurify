//! Stale waivers in the report (report E41): each waiver of a rule that
//! ran and covered no finding, by its deck line (`Outputs.stale_waivers`).
//! Text: `stale waiver: <line>`, one per waiver, after the violations.
//! JSON: `"stale_waivers":["<line>", ..]`. None writes nothing, so a run
//! whose waivers all cover something reads as before.
//!
//! Contents:
//! - `pub fn writeText(w: *std.Io.Writer, lines: []const []const u8) std.Io.Writer.Error!void`
//! - `pub fn writeJson(w: *std.Io.Writer, lines: []const []const u8) std.Io.Writer.Error!void`

const std = @import("std");
const Writer = std.Io.Writer;
const writeString = @import("json.zig").writeString;

pub fn writeText(w: *Writer, lines: []const []const u8) Writer.Error!void {
    for (lines) |line| try w.print("stale waiver: {s}\n", .{line});
}

/// The key with a leading comma; nothing when `lines` is empty.
pub fn writeJson(w: *Writer, lines: []const []const u8) Writer.Error!void {
    if (lines.len == 0) return;
    try w.writeAll(",\"stale_waivers\":[");
    for (lines, 0..) |line, i| {
        if (i > 0) try w.writeByte(',');
        try writeString(w, line);
    }
    try w.writeByte(']');
}
