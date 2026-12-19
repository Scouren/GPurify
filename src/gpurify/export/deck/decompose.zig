//! The deck dump's parameters of a multiple-patterning split (`lele`,
//! `sadp_mask`, `track_mask`, `track_cuts`): an `ingest.deck.Decompose` →
//! its keys inside the layer's `derived` object, lengths in integer nm and
//! masks counted from 1 as the deck spells them. No spec clause: the
//! format is GPurify's own (root.zig documents the document).
//!
//! Contents:
//! - `pub fn writeDecompose(w: *std.Io.Writer, m: Decompose) std.Io.Writer.Error!void`

const std = @import("std");
const Writer = std.Io.Writer;
const Decompose = @import("ingest").deck.Decompose;

/// Split `m`'s keys, each led by a comma: `lele` `mask`, `space_nm`;
/// `sadp_mask` `part`, `different_nm`, `same_nm`, `spacer_nm`,
/// `overlay_nm`; `track_mask` `scheme`, `mask`, `vertical`, `pitch_nm`,
/// `offset_nm`; `track_cuts` `vertical`, `pitch_nm`, `offset_nm`,
/// `extension_nm`.
pub fn writeDecompose(w: *Writer, m: Decompose) Writer.Error!void {
    switch (m) {
        .lele => |x| try w.print(",\"mask\":{d},\"space_nm\":{d}", .{ @as(u32, x.mask) + 1, x.space }),
        .sadp => |x| try w.print(",\"part\":\"{t}\",\"different_nm\":{d},\"same_nm\":{d},\"spacer_nm\":{d},\"overlay_nm\":{d}", .{ x.part, x.different, x.same, x.spacer, x.overlay }),
        .track => |x| try w.print(",\"scheme\":\"{t}\",\"mask\":{d},\"vertical\":{},\"pitch_nm\":{d},\"offset_nm\":{d}", .{ x.scheme, @as(u32, x.mask) + 1, x.grid.vertical, x.grid.pitch, x.grid.offset }),
        .cuts => |x| try w.print(",\"vertical\":{},\"pitch_nm\":{d},\"offset_nm\":{d},\"extension_nm\":{d}", .{ x.grid.vertical, x.grid.pitch, x.grid.offset, x.extension }),
    }
}
