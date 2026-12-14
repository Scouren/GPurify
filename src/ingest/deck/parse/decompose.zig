//! The derived layers that split a layer into its masks (D43, D40, D41):
//! `m1.lele(mask: 1, space: 80nm)`,
//! `m4.sadp_mask(trim, different: 72nm, same: 120nm, spacer: 24nm, overlay: 6nm)`,
//! `m2.track_mask(horizontal, saqp, mask: 2, pitch: 32nm, offset: 16nm)`,
//! `m2.track_cuts(horizontal, pitch: 32nm, offset: 16nm, extension: 4nm)`.
//! Arguments come in that order; a track scheme no public source defines
//! is refused by name. Semantics: docs/src/reference/drc/multi-patterning.md
//! (Decomposition). No Rust counterpart.
//!
//! Contents:
//! - `pub const ops`
//! - `pub fn decompose(p: *Parser, op: []const u8) PErr!Decompose`

const std = @import("std");
const geom = @import("geom");
const Dbu = geom.Dbu;
const SadpPart = geom.derive.SadpPart;
const TrackScheme = geom.derive.TrackScheme;
const Grid = geom.derive.Grid;
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const Span = parser.Span;
const Decompose = @import("../multi_patterning.zig").Decompose;
const convert = @import("../convert.zig");

/// The operations this file reads.
pub const ops = [_][]const u8{ "lele", "sadp_mask", "track_mask", "track_cuts" };

/// Track forms refused by name, with why: no public source defines how
/// their tracks take masks.
const refused_schemes = [_]struct { []const u8, []const u8 }{
    .{ "saop", "self-aligned octuple patterning" },
};

/// `(..)` after `op`, one of `ops`, as a `Decompose`.
pub fn decompose(p: *Parser, op: []const u8) PErr!Decompose {
    const open = try p.expect("(");
    if (eql(op, "lele")) {
        const mask = try countArg(p, op, "mask", false);
        const space = try lengthArg(p, op, "space");
        const close = try p.expect(")");
        if (mask < 1 or mask > 2) return p.fail(.{ .start = open.start, .end = close.end }, "`lele` splits a layer into masks 1 and 2", .{});
        if (space <= 0) return p.fail(.{ .start = open.start, .end = close.end }, "`lele` needs a same-mask space above 0", .{});
        return .{ .lele = .{ .mask = @intCast(mask - 1), .space = space } };
    }
    if (eql(op, "sadp_mask")) {
        const part = try choice(SadpPart, p, op, "a part: mandrel, gap, spacer or trim");
        var by: [4]Dbu = undefined;
        for (&by, [_][]const u8{ "different", "same", "spacer", "overlay" }) |*b, name| b.* = try lengthArg(p, op, name);
        const close = try p.expect(")");
        const span: Span = .{ .start = open.start, .end = close.end };
        if (by[0] <= 0 or by[1] < by[0]) return p.fail(span, "`sadp_mask` needs `different` above 0 and `same` at least `different`", .{});
        if (by[2] < 0 or by[3] < 0 or by[3] > by[2]) return p.fail(span, "`sadp_mask` needs `spacer` 0 or more and `overlay` from 0 to `spacer`", .{});
        return .{ .sadp = .{ .part = part, .different = by[0], .same = by[1], .spacer = by[2], .overlay = by[3] } };
    }
    const vertical = try direction(p, op);
    if (eql(op, "track_mask")) {
        const scheme = try trackScheme(p);
        const mask = try countArg(p, op, "mask", true);
        const grid = try gridArgs(p, op, vertical);
        const close = try p.expect(")");
        if (mask < 1 or mask > scheme.masks()) return p.fail(.{ .start = open.start, .end = close.end }, "`{s}` splits a layer into masks 1 to {d}", .{ @tagName(scheme), scheme.masks() });
        return .{ .track = .{ .scheme = scheme, .mask = @intCast(mask - 1), .grid = grid } };
    }
    std.debug.assert(eql(op, "track_cuts"));
    const grid = try gridArgs(p, op, vertical);
    const extension = try lengthArg(p, op, "extension");
    const close = try p.expect(")");
    if (extension < 0) return p.fail(.{ .start = open.start, .end = close.end }, "`track_cuts` takes an extension of 0 or more", .{});
    return .{ .cuts = .{ .grid = grid, .extension = extension } };
}

// ---- private ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// `name: <length>`, after a `,` unless it opens the list.
fn lengthArg(p: *Parser, op: []const u8, name: []const u8) PErr!Dbu {
    try label(p, op, name, true);
    return convert.length(p, try p.value(), op);
}

/// `name: <count>`, after a `,` when `comma`.
fn countArg(p: *Parser, op: []const u8, name: []const u8, comma: bool) PErr!u32 {
    try label(p, op, name, comma);
    return convert.count(p, try p.value(), op);
}

/// `[,] name:`: the arguments come in the order the operation lists them.
fn label(p: *Parser, op: []const u8, name: []const u8, comma: bool) PErr!void {
    if (comma) _ = try p.expect(",");
    const t = p.peek();
    const word = try p.ident(try std.fmt.allocPrint(p.scratch, "`{s}:`", .{name}));
    if (!eql(word.name, name)) return p.failTok(t, "`{s}` expected `{s}:` here, found `{s}`", .{ op, name, word.name });
    _ = try p.expect(":");
}

/// A bare word naming a tag of `E`.
fn choice(comptime E: type, p: *Parser, op: []const u8, what: []const u8) PErr!E {
    const t = p.peek();
    const word = try p.ident(what);
    return std.meta.stringToEnum(E, word.name) orelse p.failTok(t, "`{s}` expected {s}, found `{s}`", .{ op, what, word.name });
}

/// `horizontal` or `vertical`: the direction of the lines.
fn direction(p: *Parser, op: []const u8) PErr!bool {
    const t = p.peek();
    const word = try p.ident("`horizontal` or `vertical`");
    if (eql(word.name, "horizontal")) return false;
    if (eql(word.name, "vertical")) return true;
    return p.failTok(t, "`{s}` expected the lines' direction, `horizontal` or `vertical`, found `{s}`", .{ op, word.name });
}

/// `, <scheme>`: a public track colouring, or a refusal naming the form.
fn trackScheme(p: *Parser) PErr!TrackScheme {
    _ = try p.expect(",");
    const t = p.peek();
    const word = try p.ident("a track scheme: alternate or saqp");
    if (std.meta.stringToEnum(TrackScheme, word.name)) |s| return s;
    for (refused_schemes) |r| if (eql(word.name, r[0])) {
        return p.failTok(t, "track scheme `{s}` ({s}) is refused: its values are not public, no public source gives how its tracks take masks", .{ r[0], r[1] });
    };
    return p.failTok(t, "unknown track scheme `{s}`; expected alternate (SADP, SALELE) or saqp", .{word.name});
}

/// `, pitch: <length>, offset: <length>`, the pitch above 0.
fn gridArgs(p: *Parser, op: []const u8, vertical: bool) PErr!Grid {
    const at = p.peek();
    const pitch = try lengthArg(p, op, "pitch");
    if (pitch <= 0) return p.failTok(at, "`{s}` needs a pitch above 0", .{op});
    const offset = try lengthArg(p, op, "offset");
    return .{ .vertical = vertical, .pitch = pitch, .offset = offset };
}
