//! The kind rows of self-aligned multi-patterning past the Rust table
//! (report D40 to D43), kept beside kinds.zig so that file stays under its
//! size; kinds.zig appends them to its rows. In: nothing (comptime). Out:
//! `rows`.
//!
//! Contents:
//! - `pub const rows`

const kinds = @import("kinds.zig");
const Kind = kinds.Kind;
const Param = kinds.Param;
const Cmp = kinds.Cmp;
const Fixed = kinds.Fixed;

/// The rows, in the order they tie.
pub const rows = cut_rows;

/// The limit every row here compares with: a length.
const limit: Param = .{ .name = "", .engine = "limit", .dim = .length };

/// Cut-mask rules of SADP, SAQP and SALELE (D42; the Siemens SAMP cut-mask
/// series names the kinds): `cut_width(cut, horizontal) >= 20nm` holds each
/// cut's extent along the horizontal lines it cuts, `cut_length` its extent
/// across them (`>=` or `<=`), `cut_tip`, `cut_side` and `cut_corner` the
/// gap between two cuts end to end, side by side and corner to corner. The
/// modifier names the direction of the lines, not of the cut.
const cut_rows = cutRows("cut_width", .ge, &.{.{ "width", true }}) ++
    cutRows("cut_length", .ge, &.{ .{ "length", true }, .{ "maximum", false } }) ++
    cutRows("cut_length", .le, &.{ .{ "length", true }, .{ "maximum", true } }) ++
    cutRows("cut_tip", .ge, &.{.{ "tip", true }}) ++
    cutRows("cut_side", .ge, &.{.{ "side", true }}) ++
    cutRows("cut_corner", .ge, &.{.{ "corner", true }});

// ---- private ----

/// One deck name's two rows, lines horizontal then vertical, each fixing
/// `vertical` and the `measure` flags.
fn cutRows(comptime name: []const u8, comptime cmp: Cmp, comptime measure: []const Fixed) [2]Kind {
    var out: [2]Kind = undefined;
    inline for (&out, .{ "horizontal", "vertical" }, .{ false, true }) |*k, word, vertical| {
        const fixed = [1]Fixed{.{ "vertical", vertical }} ++ measure[0..measure.len].*;
        k.* = .{ .name = name, .modifier = word, .cmp = cmp, .engine = "cut_mask", .layers = &.{0}, .limit = limit, .fixed = &fixed };
    }
    return out;
}
