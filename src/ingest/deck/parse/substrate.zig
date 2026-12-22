//! The substrate's own statements beside `pex_substrate` (report P30):
//! `pex_junction`, `pex_contact`, `pex_doping` and `pex_trench` → their
//! rows of the `DeckSource`, each value one a process can have
//! (docs/src/reference/deck/extraction.md). New in GPurify: the Rust deck
//! had no junction, contact or region in the substrate.
//!
//! Contents:
//! - `pub fn pexJunction(p: *Parser) PErr!void`, `pub fn pexContact(p: *Parser) PErr!void`
//! - `pub fn pexDoping(p: *Parser) PErr!void`, `pub fn pexTrench(p: *Parser) PErr!void`
//! - each statement's local `Reader.read`, the `keyed` callback

const std = @import("std");
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const convert = @import("../convert.zig");
const Dim = @import("../kinds.zig").Dim;

/// `pex_junction <layer> depth <d> area <aF/um2> sidewall <aF/um> grading
/// <m> potential <v> bias <v>`, every key required: the depth, the
/// capacitances and the potential positive, the grading between 0 and 1,
/// the reverse bias at least 0. One line per layer.
pub fn pexJunction(p: *Parser) PErr!void {
    const span = p.peek();
    const layer = try p.layerWord();
    for (p.out.pex_models.junctions.items) |j| if (eql(j.layer, layer)) return p.failTok(span, "pex_junction {s} is stated twice", .{layer});
    const keys = [_][]const u8{ "depth", "area", "sidewall", "grading", "potential", "bias" };
    const dims = [_]Dim{ .length, .cap_per_area, .cap_per_length, .scalar, .voltage, .voltage };
    var r: Values(keys.len) = .{ .dims = &dims };
    try p.keyed("pex_junction", &keys, "depth, area, sidewall, grading, potential or bias", "depth, area, sidewall, grading, potential or bias", &r);
    const v = try r.all(p, "pex_junction states depth, area, sidewall, grading, potential and bias");
    const at = p.toks[p.pos - 1];
    if (!(v[0] > 0.0 and v[1] > 0.0 and v[2] >= 0.0 and v[4] > 0.0)) return p.failTok(at, "pex_junction {s}: depth, area and potential are positive and sidewall is not negative", .{layer});
    if (!(v[3] > 0.0 and v[3] < 1.0)) return p.failTok(at, "pex_junction {s}: grading is between 0 and 1", .{layer});
    if (!(v[5] >= 0.0)) return p.failTok(at, "pex_junction {s}: bias is a reverse bias, at least 0", .{layer});
    try p.out.pex_models.junctions.append(p.arena, .{ .layer = layer, .depth_nm = v[0], .area_af_um2 = v[1], .sidewall_af_um = v[2], .grading = v[3], .potential_mv = v[4], .bias_mv = v[5] });
}

/// `pex_contact <layer> resistivity <Ω·µm²>`: positive, one line per layer.
pub fn pexContact(p: *Parser) PErr!void {
    const span = p.peek();
    const layer = try p.layerWord();
    for (p.out.pex_models.contacts.items) |c| if (eql(c.layer, layer)) return p.failTok(span, "pex_contact {s} is stated twice", .{layer});
    const keys = [_][]const u8{"resistivity"};
    const dims = [_]Dim{.scalar};
    var r: Values(keys.len) = .{ .dims = &dims };
    try p.keyed("pex_contact", &keys, "resistivity", "resistivity", &r);
    const v = try r.all(p, "pex_contact states resistivity");
    if (!(v[0] > 0.0)) return p.failTok(p.toks[p.pos - 1], "pex_contact {s}: resistivity is positive", .{layer});
    try p.out.pex_models.contacts.append(p.arena, .{ .layer = layer, .ohm_um2 = v[0] });
}

/// `pex_doping <layer> depth <d> resistivity <Ω·cm>`, both positive.
pub fn pexDoping(p: *Parser) PErr!void {
    const layer = try p.layerWord();
    const keys = [_][]const u8{ "depth", "resistivity" };
    const dims = [_]Dim{ .length, .scalar };
    var r: Values(keys.len) = .{ .dims = &dims };
    try p.keyed("pex_doping", &keys, "depth or resistivity", "depth or resistivity", &r);
    const v = try r.all(p, "pex_doping states depth and resistivity");
    if (!(v[0] > 0.0 and v[1] > 0.0)) return p.failTok(p.toks[p.pos - 1], "pex_doping {s}: depth and resistivity are positive", .{layer});
    try p.out.pex_models.regions.append(p.arena, .{ .layer = layer, .depth_nm = v[0], .ohm_cm = v[1] });
}

/// `pex_trench <layer> depth <d>`, positive: an insulator.
pub fn pexTrench(p: *Parser) PErr!void {
    const layer = try p.layerWord();
    const keys = [_][]const u8{"depth"};
    const dims = [_]Dim{.length};
    var r: Values(keys.len) = .{ .dims = &dims };
    try p.keyed("pex_trench", &keys, "depth", "depth", &r);
    const v = try r.all(p, "pex_trench states depth");
    if (!(v[0] > 0.0)) return p.failTok(p.toks[p.pos - 1], "pex_trench {s}: depth is positive", .{layer});
    try p.out.pex_models.regions.append(p.arena, .{ .layer = layer, .depth_nm = v[0], .ohm_cm = std.math.inf(f64) });
}

// ---- private ----

/// One finite value per key, each at most once, each in its dimension.
fn Values(comptime n: usize) type {
    return struct {
        dims: *const [n]Dim,
        values: [n]?f64 = @splat(null),

        pub fn read(r: *@This(), q: *Parser, at: usize, key: []const u8) PErr!bool {
            const v = try q.value();
            const number = try convert.physical(q, v, r.dims[at], key);
            if (!std.math.isFinite(number)) return q.fail(v.span(), "{s} must be finite", .{key});
            const was = r.values[at];
            r.values[at] = number;
            return was == null;
        }

        /// Every value, or the statement refused with `missing`.
        fn all(r: *const @This(), q: *Parser, missing: []const u8) PErr![n]f64 {
            var out: [n]f64 = undefined;
            for (r.values, &out) |v, *o| o.* = v orelse return q.failTok(q.peek(), "{s}", .{missing});
            return out;
        }
    };
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}
