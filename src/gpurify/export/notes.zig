//! What a stage says of its whole result in the reports: of PEX, what the
//! networks leave out (`Outputs.left_out`: a layer with no stated sheet
//! resistance, the nets only it joins, the finned devices a `pex_device`
//! line skips; the parasitic files say the same in their headers); of LVS,
//! that nothing but the ports was compared (`Outputs.lvs_notes`).
//! Text: `<stage> note: <note>`, one line each. JSON:
//! `"<stage>_notes":["<note>", ..]`. No note writes nothing.
//!
//! Contents:
//! - `pub fn writeText(w: *std.Io.Writer, comptime stage: []const u8, notes: []const []const u8) std.Io.Writer.Error!void`
//! - `pub fn writeJson(w: *std.Io.Writer, comptime stage: []const u8, notes: []const []const u8) std.Io.Writer.Error!void`

const std = @import("std");
const Writer = std.Io.Writer;
const writeString = @import("json.zig").writeString;

pub fn writeText(w: *Writer, comptime stage: []const u8, notes: []const []const u8) Writer.Error!void {
    for (notes) |note| try w.print(stage ++ " note: {s}\n", .{note});
}

/// The key with a leading comma; nothing when `notes` is empty.
pub fn writeJson(w: *Writer, comptime stage: []const u8, notes: []const []const u8) Writer.Error!void {
    if (notes.len == 0) return;
    try w.writeAll(",\"" ++ stage ++ "_notes\":[");
    for (notes, 0..) |note, i| {
        if (i > 0) try w.writeByte(',');
        try writeString(w, note);
    }
    try w.writeByte(']');
}
