//! A pin's process-antenna statements, as a LEF macro `PIN` writes them
//! (`ANTENNAGATEAREA 0.5 LAYER met1 ;`, 5.8 pp. 140-142) and as a DEF
//! `PINS` entry writes them (`+ ANTENNAPINGATEAREA 0.5 LAYER met1`, the
//! top-down values a parent hands a block), each under the `ANTENNAMODEL`
//! before it. In: the lexer at a statement's value. Out: one `PinAntenna`,
//! appended to the pin's list with an earlier one of the same kind, layer
//! and oxide replaced. Areas are µm² in both files; a ratio is a number.
//!
//! Contents:
//! - `pub const AntennaKind = enum(u8)`, `AntennaKind.modelled(k: AntennaKind) bool`
//! - `pub const Oxide = enum(u8)`, `pub const PinAntenna = struct`, `pub const Spelling = enum(u8) { lef, def }`
//! - `pub const lef_words`, `pub const def_words`: the keywords of each spelling, by kind
//! - `pub fn statement(lx: *Lexer, kind: AntennaKind, oxide: Oxide, spelling: Spelling) Error!PinAntenna`
//! - `pub fn model(lx: *Lexer) Error!Oxide`
//! - `pub fn keepLast(arena: Allocator, list: *std.ArrayList(PinAntenna), s: PinAntenna) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const lex = @import("../lefdef/root.zig").lex;
const Lexer = lex.Lexer;
const Error = lex.Error;

/// What a pin's antenna statement states.
pub const AntennaKind = enum(u8) {
    /// `ANTENNAPARTIALMETALAREA`, µm².
    partial_metal,
    /// `ANTENNAPARTIALMETALSIDEAREA`, µm².
    partial_metal_side,
    /// `ANTENNAPARTIALCUTAREA`, µm².
    partial_cut,
    /// `ANTENNADIFFAREA`, µm².
    diff,
    /// `ANTENNAGATEAREA`, µm².
    gate,
    /// `ANTENNAMAXAREACAR`: the cumulative area ratio on the layer.
    max_area_car,
    /// `ANTENNAMAXSIDEAREACAR`.
    max_side_area_car,
    /// `ANTENNAMAXCUTCAR`.
    max_cut_car,

    /// Whether `ANTENNAMODEL` governs the kind: gate areas and the
    /// cumulative ratios (5.8 p. 141); areas of metal, cut and diffusion
    /// belong to every oxide.
    pub fn modelled(k: AntennaKind) bool {
        return switch (k) {
            .partial_metal, .partial_metal_side, .partial_cut, .diff => false,
            .gate, .max_area_car, .max_side_area_car, .max_cut_car => true,
        };
    }
};

/// A gate oxide model, `ANTENNAMODEL OXIDE1` to `OXIDE4` (5.8 p. 141).
pub const Oxide = enum(u8) { oxide1, oxide2, oxide3, oxide4 };

/// One antenna statement: an area in µm² or a ratio, its `LAYER` or null
/// for every layer, and the oxide model it was stated under (`oxide1` for
/// a kind the model does not govern).
pub const PinAntenna = struct { kind: AntennaKind, value: f64, layer: ?[]const u8, oxide: Oxide = .oxide1 };

/// The file a statement is written in: LEF ends it with `;`, DEF with the
/// next `+` or `;` of its `PINS` entry.
pub const Spelling = enum(u8) { lef, def };

/// LEF's keywords (5.8 pp. 140-142).
pub const lef_words = std.StaticStringMap(AntennaKind).initComptime(.{
    .{ "ANTENNAPARTIALMETALAREA", .partial_metal },
    .{ "ANTENNAPARTIALMETALSIDEAREA", .partial_metal_side },
    .{ "ANTENNAPARTIALCUTAREA", .partial_cut },
    .{ "ANTENNADIFFAREA", .diff },
    .{ "ANTENNAGATEAREA", .gate },
    .{ "ANTENNAMAXAREACAR", .max_area_car },
    .{ "ANTENNAMAXSIDEAREACAR", .max_side_area_car },
    .{ "ANTENNAMAXCUTCAR", .max_cut_car },
});

/// DEF's keywords in a `PINS` entry (DEF 5.8, PINS).
pub const def_words = std.StaticStringMap(AntennaKind).initComptime(.{
    .{ "ANTENNAPINPARTIALMETALAREA", .partial_metal },
    .{ "ANTENNAPINPARTIALMETALSIDEAREA", .partial_metal_side },
    .{ "ANTENNAPINPARTIALCUTAREA", .partial_cut },
    .{ "ANTENNAPINDIFFAREA", .diff },
    .{ "ANTENNAPINGATEAREA", .gate },
    .{ "ANTENNAPINMAXAREACAR", .max_area_car },
    .{ "ANTENNAPINMAXSIDEAREACAR", .max_side_area_car },
    .{ "ANTENNAPINMAXCUTCAR", .max_cut_car },
});

/// The statement after its keyword, `value [LAYER name]` and LEF's `;`: a
/// finite value of zero or more, and a ratio names its `LAYER`. `oxide`
/// is the model in force, kept for a kind it governs.
pub fn statement(lx: *Lexer, kind: AntennaKind, oxide: Oxide, spelling: Spelling) Error!PinAntenna {
    const text = try lx.next();
    const value = if (isFloat(text)) std.fmt.parseFloat(f64, text) catch unreachable else std.math.nan(f64);
    if (!(std.math.isFinite(value) and value >= 0)) return lx.fail("antenna value {s} is not a number of zero or more", .{text});
    const on: ?[]const u8 = if (lx.eat("LAYER")) try lx.next() else null;
    const ratio = kind == .max_area_car or kind == .max_side_area_car or kind == .max_cut_car;
    if (ratio and on == null) return lx.fail("an antenna ratio statement names its LAYER", .{});
    if (spelling == .lef) try lx.expect(";");
    const out: PinAntenna = .{ .kind = kind, .value = value, .layer = on, .oxide = if (kind.modelled()) oxide else .oxide1 };
    assert(out.value >= 0);
    assert(kind.modelled() or out.oxide == .oxide1);
    return out;
}

/// `ANTENNAMODEL`'s word, `OXIDE1` to `OXIDE4`; anything else refused.
pub fn model(lx: *Lexer) Error!Oxide {
    const word = try lx.next();
    const models = [_][]const u8{ "OXIDE1", "OXIDE2", "OXIDE3", "OXIDE4" };
    for (models, 0..) |m, i| if (std.mem.eql(u8, word, m)) return @fromBackingInt(@intCast(i));
    return lx.fail("ANTENNAMODEL {s} is not OXIDE1 to OXIDE4", .{word});
}

/// Appends `s`, dropping an earlier statement of its kind, layer and oxide
/// (the last one written stands).
pub fn keepLast(arena: Allocator, list: *std.ArrayList(PinAntenna), s: PinAntenna) Allocator.Error!void {
    var k: usize = 0;
    while (k < list.items.len) {
        const a = list.items[k];
        if (a.kind == s.kind and a.oxide == s.oxide and sameLayer(a.layer, s.layer)) _ = list.orderedRemove(k) else k += 1;
    }
    try list.append(arena, s);
    assert(list.items[list.items.len - 1].kind == s.kind);
}

// ---- private ----

fn isFloat(text: []const u8) bool {
    if (std.mem.indexOfAny(u8, text, "_xXpP") != null) return false;
    _ = std.fmt.parseFloat(f64, text) catch return false;
    return true;
}

fn sameLayer(a: ?[]const u8, b: ?[]const u8) bool {
    if (a == null or b == null) return a == null and b == null;
    return std.mem.eql(u8, a.?, b.?);
}
