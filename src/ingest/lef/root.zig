//! The LEF reader: technology layers, vias, sites, non-default widths and
//! cell abstracts, in DEF database units (LEF/DEF 5.8 Language Reference).
//! In: LEF text and the DEF's units per micrometre. Out: rows appended to a
//! `Lef`. Ported from crates/ingest/src/lefdef/lef.rs.
//!
//! Contents:
//! - `pub const LayerKind`, `pub const LefLayer`, `pub const ViaPoint`, `pub const MacroPin`,
//!   `pub const CellEdgeSpacing`,
//!   `pub const EdgeSide`, `pub const EdgeSpan`, `pub const EdgeType`, `pub const Macro`,
//!   `pub const Site`, `pub const LayerWidth`, `pub const Ndr`, `pub const Lef`
//! - `pub fn portCount(p: MacroPin) usize` (on `MacroPin`): the pin's PORT count
//! - `pub fn readLefInto(arena: Allocator, text: []const u8, dbu: i64, lef: *Lef, diag: *Diagnostic) Error!void`
//! - `pub fn generated(arena: Allocator, lx: *const Lexer, rule: ?ViaRule, shapes: *std.ArrayList(Shape)) Error!void`
//! - re-exported from antenna.zig: `AntennaKind`, `Oxide`, `PinAntenna`; `pub const antenna` (antenna.zig): a pin's
//!   antenna statements, the LEF and the DEF spelling

const std = @import("std");
const Allocator = std.mem.Allocator;
const lex = @import("../lefdef/root.zig").lex;
const Lexer = lex.Lexer;
const Error = lex.Error;
const Diagnostic = lex.Diagnostic;
const Pt = lex.Pt;
const lefdef = @import("../lefdef/root.zig");
const Shape = lefdef.Shape;
const ViaRule = lefdef.ViaRule;
const NamedVia = lefdef.NamedVia;
const props = @import("props.zig");
pub const antenna = @import("antenna.zig");

/// A LEF layer's `TYPE`.
pub const LayerKind = enum(u8) {
    /// Carries wires.
    routing,
    /// Via cuts between two routing or masterslice layers.
    cut,
    /// Poly or diffusion, below the routing.
    masterslice,
    /// The outline of an irregular macro.
    overlap,
    /// Any other type (`IMPLANT`, `TSV`, …), not a conductor here.
    other,
};

/// One `LAYER`, lengths in database units.
pub const LefLayer = struct {
    name: []const u8,
    /// `other` until a `TYPE` statement says.
    kind: LayerKind = .other,
    /// The default wire width: what a regular DEF wire on it is drawn at.
    width: ?i64 = null,
    /// `PITCH` x and y (one value gives both).
    pitch: ?Pt = null,
    /// `DIRECTION HORIZONTAL` (true) or `VERTICAL`.
    horizontal: ?bool = null,
    /// `RESISTANCE RPERSQ`, Ω per square.
    rpersq_ohm: ?f64 = null,
    /// `CAPACITANCE CPERSQDIST`, pF/µm² to the substrate.
    cpersqdist_pf_um2: ?f64 = null,
    /// `EDGECAPACITANCE`, pF/µm of edge to the substrate.
    edge_cap_pf_um: ?f64 = null,
    /// `DIAGWIDTH`, `DIAGSPACING` and `DIAGMINEDGELENGTH` (5.8, routing
    /// layer): the limits for diagonal edges, in database units, positive.
    diag: [3]?i64 = @splat(null),
};

/// A `VIA pt name` statement: the via and where its origin goes.
pub const ViaPoint = struct { name: []const u8, at: Pt };

/// One macro `PIN`: its ports' shapes and vias, unplaced, and its antenna
/// statements (5.8 pp. 140-142), the last of each kind, layer and oxide
/// model kept; gate areas and ratios carry the `ANTENNAMODEL` before them
/// (`OXIDE1` when none is).
pub const MacroPin = struct {
    name: []const u8,
    shapes: []const Shape = &.{},
    vias: []const ViaPoint = &.{},
    antenna: []const PinAntenna = &.{},
    /// Port `k`'s shapes are `shapes[port_shapes[k]..port_shapes[k + 1]]`
    /// and its vias `vias[port_vias[k]..port_vias[k + 1]]`; one boundary
    /// more than `PORT` statements. Empty for a pin built without ports.
    port_shapes: []const u32 = &.{},
    port_vias: []const u32 = &.{},

    /// How many `PORT` statements the pin has.
    pub fn portCount(p: MacroPin) usize {
        std.debug.assert(p.port_shapes.len == p.port_vias.len);
        return if (p.port_shapes.len == 0) 0 else p.port_shapes.len - 1;
    }
};

pub const AntennaKind = antenna.AntennaKind;

pub const Oxide = antenna.Oxide;

pub const PinAntenna = antenna.PinAntenna;

/// One `EDGETYPE` entry of a library's `LEF58_CELLEDGESPACINGTABLE`: the
/// least spacing between cell edges of two types (ISPD 2014 Suite A slides
/// 16, 27; ICCAD 2017 Problem C), the same either way round.
pub const CellEdgeSpacing = struct {
    first: []const u8,
    second: []const u8,
    /// Database units.
    spacing: i64 = 0,
    /// `EXCEPTABUTTED`: two edges that touch are exempt.
    except_abutted: bool = false,
    /// `EXCEPTNONFILLERINBETWEEN`: two edges with a non-filler cell
    /// between them are exempt.
    except_non_filler: bool = false,
    /// `OPTIONAL` or `SOFT`: the entry is advisory, its findings warnings.
    advisory: bool = false,
    /// `EXACT`: only a gap of exactly `spacing` is flagged (OpenROAD
    /// 26Q2 dpl's reading).
    exact: bool = false,
};

/// The side of a cell an `EdgeType` types, in the macro's own frame.
pub const EdgeSide = enum(u8) { left, right, top, bottom };

/// Which stretch of its side an `EdgeType` covers: the whole side, the
/// n-th row or half row from 1 at the bottom, or a range in database units.
pub const EdgeSpan = union(enum) { whole, cell_row: u32, half_row: u32, range: Pt };

/// One `EDGETYPE` statement of a macro's `LEF58_EDGETYPE` property.
pub const EdgeType = struct { side: EdgeSide, name: []const u8, span: EdgeSpan };

/// One `MACRO`: a cell's abstract.
pub const Macro = struct {
    /// As a DEF component's model names it.
    name: []const u8,
    /// `CLASS`'s first word (`CORE`, `BLOCK`, `PAD`, …); empty when none.
    class: []const u8 = "",
    /// `CLASS CORE SPACER`: a filler cell.
    spacer: bool = false,
    edge_types: []const EdgeType = &.{},
    /// `ORIGIN`, added to every shape before placement.
    origin: Pt = .{ 0, 0 },
    /// `SIZE width BY height`.
    size: Pt = .{ 0, 0 },
    pins: []const MacroPin = &.{},
    obs: []const Shape = &.{},
    obs_vias: []const ViaPoint = &.{},
    /// `PROPERTY LEF58_MUSTJOINALLPORTS "MUSTJOINALLPORTS ;"`: each pin's
    /// ports are not joined inside the macro, and the routing must join
    /// them all (LEF/DEF 5.8, LEF58 macro properties).
    must_join_all_ports: bool = false,
};

pub const Site = struct { name: []const u8, size: Pt };

pub const LayerWidth = struct { layer: []const u8, width: i64 };

/// A `NONDEFAULTRULE`'s wire width per layer.
pub const Ndr = struct { name: []const u8, widths: []const LayerWidth };

/// One or more LEF files read into one library in DEF database units; a
/// later definition of a name is appended, and the first one found is used.
/// Lists grow in the arena `readLefInto` is given.
pub const Lef = struct {
    manufacturing_grid: ?i64 = null,
    layers: std.ArrayList(LefLayer) = .empty,
    vias: std.ArrayList(NamedVia) = .empty,
    sites: std.ArrayList(Site) = .empty,
    ndrs: std.ArrayList(Ndr) = .empty,
    macros: std.ArrayList(Macro) = .empty,
    cell_edge_spacing: std.ArrayList(CellEdgeSpacing) = .empty,
    /// `CELLEDGESPACINGTABLE NODEFAULT`: an untyped side is no `DEFAULT` edge.
    cell_edge_no_default: bool = false,
};

/// Reads one LEF file into `lef`, every length converted to `dbu` units per
/// micrometre. Refuses a malformed statement, a `PATH` or `ITERATE`, a via
/// `PATTERN` that does not fit its `ROWCOL`, and a length between two
/// database units; an unknown layer type reads as `other`.
pub fn readLefInto(arena: Allocator, text: []const u8, dbu: i64, lef: *Lef, diag: *Diagnostic) Error!void {
    var lx: Lexer = try .init(arena, text, "LEF", diag);
    while (lx.peek()) |word| {
        _ = try lx.next();
        if (is(word, "END")) {
            _ = try lx.next(); // `END LIBRARY`, the last statement.
        } else if (is(word, "UNITS") or is(word, "SPACING")) {
            try lx.skipToEnd(word);
        } else if (is(word, "PROPERTYDEFINITIONS")) {
            // `object name type [RANGE …] [value] ;`; a library string
            // property may carry its value here.
            while (true) {
                const object = try lx.next();
                if (is(object, "END")) {
                    try lx.expect("PROPERTYDEFINITIONS");
                    break;
                }
                const name = try lx.next();
                var value: ?[]const u8 = null;
                while (true) {
                    const token = try lx.next();
                    if (is(token, ";")) break;
                    if (token[0] == '"') value = token;
                }
                if (value != null and is(object, "LIBRARY")) try props.libraryProperty(arena, &lx, dbu, lef, name, value.?);
            }
        } else if (is(word, "PROPERTY")) {
            // `PROPERTY name value [name value …] ;`.
            while (true) {
                const name = try lx.next();
                if (is(name, ";")) break;
                try props.libraryProperty(arena, &lx, dbu, lef, name, try lx.next());
            }
        } else if (is(word, "MANUFACTURINGGRID")) {
            lef.manufacturing_grid = try lx.microns(dbu);
            try lx.expect(";");
        } else if (is(word, "LAYER")) {
            try lef.layers.append(arena, try layer(&lx, dbu));
        } else if (is(word, "VIA")) {
            try lef.vias.append(arena, try via(arena, &lx, dbu));
        } else if (is(word, "SITE")) {
            const name = try lx.next();
            var size: Pt = .{ 0, 0 };
            while (true) {
                const w = try lx.next();
                if (is(w, "END")) {
                    try lx.expect(name);
                    break;
                } else if (is(w, "SIZE")) {
                    size[0] = try lx.microns(dbu);
                    try lx.expect("BY");
                    size[1] = try lx.microns(dbu);
                    try lx.expect(";");
                } else try lx.skipStatement();
            }
            try lef.sites.append(arena, .{ .name = name, .size = size });
        } else if (is(word, "NONDEFAULTRULE")) {
            try lef.ndrs.append(arena, try ndr(arena, &lx, dbu, lef));
        } else if (is(word, "BEGINEXT")) {
            while (!is(try lx.next(), "ENDEXT")) {}
        } else if (is(word, "VIARULE")) {
            try lx.skipToEnd(try lx.next());
        } else if (is(word, "MACRO")) {
            try lef.macros.append(arena, try macro(arena, &lx, dbu));
        } else try lx.skipStatement();
    }
}

/// Adds a generated via's cut and enclosure shapes to `shapes`, once its
/// rule is checked; nothing for a fixed via.
pub fn generated(arena: Allocator, lx: *const Lexer, rule: ?ViaRule, shapes: *std.ArrayList(Shape)) Error!void {
    const r = rule orelse return;
    if (r.rowcol[0] < 1 or r.rowcol[1] < 1 or r.cut[0] <= 0 or r.cut[1] <= 0) return lx.fail("a generated via needs a positive CUTSIZE and ROWCOL", .{});
    if (r.rowcol[0] > 1024 or r.rowcol[1] > 1024) return lx.fail("a generated via of more than 1024 cuts a side is not read", .{});
    for (r.layers) |l| if (l.len == 0) return lx.fail("a generated via needs its LAYERS", .{});
    if (try r.cuts(arena) == null) return lx.fail("via cut PATTERN {s} does not give the {d} rows of {d} cuts its ROWCOL states", .{ r.pattern, r.rowcol[0], r.rowcol[1] });
    try r.shapes(arena, shapes);
}

// ---- private ----

fn is(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn ndr(arena: Allocator, lx: *Lexer, dbu: i64, lef: *Lef) Error!Ndr {
    const name = try lx.next();
    var widths: std.ArrayList(LayerWidth) = .empty;
    while (true) {
        const word = try lx.next();
        if (is(word, "END")) {
            try lx.expect(name);
            break;
        } else if (is(word, "LAYER")) {
            const l = try lx.next();
            while (true) {
                const w = try lx.next();
                if (is(w, "END")) {
                    try lx.expect(l);
                    break;
                } else if (is(w, "WIDTH")) {
                    try widths.append(arena, .{ .layer = l, .width = try lx.microns(dbu) });
                    try lx.expect(";");
                } else try lx.skipStatement();
            }
        } else if (is(word, "VIA")) {
            try lef.vias.append(arena, try via(arena, lx, dbu));
        } else if (is(word, "SPACING")) {
            try lx.skipToEnd("SPACING");
        } else try lx.skipStatement();
    }
    return .{ .name = name, .widths = widths.items };
}

fn layer(lx: *Lexer, dbu: i64) Error!LefLayer {
    const name = try lx.next();
    var out: LefLayer = .{ .name = name };
    while (true) {
        const word = try lx.next();
        if (is(word, "END")) {
            try lx.expect(name);
            return out;
        } else if (is(word, "TYPE")) {
            const t = try lx.next();
            out.kind = if (is(t, "ROUTING")) .routing else if (is(t, "CUT")) .cut else if (is(t, "MASTERSLICE")) .masterslice else if (is(t, "OVERLAP")) .overlap else .other;
            try lx.skipStatement();
        } else if (is(word, "WIDTH")) {
            out.width = try lx.microns(dbu);
            try lx.expect(";");
        } else if (is(word, "PITCH")) {
            const x = try lx.microns(dbu);
            const y = if (lx.peek() != null and is(lx.peek().?, ";")) x else try lx.microns(dbu);
            out.pitch = .{ x, y };
            try lx.expect(";");
        } else if (is(word, "DIRECTION")) {
            const d = try lx.next();
            out.horizontal = if (is(d, "HORIZONTAL")) true else if (is(d, "VERTICAL")) false else null;
            try lx.skipStatement();
        } else if (is(word, "RESISTANCE") and lx.eat("RPERSQ")) {
            out.rpersq_ohm = try rc(lx, "RESISTANCE RPERSQ");
        } else if (is(word, "CAPACITANCE") and lx.eat("CPERSQDIST")) {
            out.cpersqdist_pf_um2 = try rc(lx, "CAPACITANCE CPERSQDIST");
        } else if (is(word, "EDGECAPACITANCE")) {
            out.edge_cap_pf_um = try rc(lx, "EDGECAPACITANCE");
        } else if (std.meta.stringToEnum(enum { DIAGWIDTH, DIAGSPACING, DIAGMINEDGELENGTH }, word)) |d| {
            const at = lx.line();
            const v = try lx.microns(dbu);
            if (v <= 0) return lx.failAt(at, "{s} must be positive", .{word});
            out.diag[@backingInt(d)] = v;
            try lx.expect(";");
        } else if (is(word, "ACCURRENTDENSITY") or is(word, "DCCURRENTDENSITY")) {
            // `… type value ;`, or `… type` and its own `FREQUENCY`,
            // `CUTAREA`, `WIDTH` statements through `TABLEENTRIES … ;`.
            _ = try lx.next();
            if (lx.peek()) |w| if (!isFloat(w)) while (!is(try lx.next(), "TABLEENTRIES")) {};
            try lx.skipStatement();
        } else if (!is(word, ";")) try lx.skipStatement();
    }
}

/// A layer's RC value `v ;`: finite and not negative (5.8 pp. 96, 112).
fn rc(lx: *Lexer, what: []const u8) Error!f64 {
    const text = try lx.next();
    const v = if (isFloat(text)) std.fmt.parseFloat(f64, text) catch unreachable else std.math.nan(f64);
    if (!(v >= 0.0 and std.math.isFinite(v))) return lx.fail("{s}: `{s}` is not a value of zero or more", .{ what, text });
    try lx.expect(";");
    return v;
}

/// Whether Rust's `str::parse::<f64>` reads `text`: a decimal, `inf` or
/// `nan`, no hex and no `_`.
fn isFloat(text: []const u8) bool {
    if (std.mem.indexOfAny(u8, text, "_xXpP") != null) return false;
    _ = std.fmt.parseFloat(f64, text) catch return false;
    return true;
}

/// A `VIA` after its keyword, through `END name`: its fixed shapes or a
/// generated via's rule.
fn via(arena: Allocator, lx: *Lexer, dbu: i64) Error!NamedVia {
    const name = try lx.next();
    _ = lx.eat("DEFAULT");
    var shapes: std.ArrayList(Shape) = .empty;
    var rule: ?ViaRule = null;
    var on: []const u8 = "";
    while (true) {
        const word = try lx.next();
        if (is(word, "END")) {
            try lx.expect(name);
            break;
        } else if (is(word, "LAYER")) {
            on = try lx.next();
            try lx.skipStatement();
        } else if (is(word, "RECT") or is(word, "POLYGON")) {
            try shapes.append(arena, try geometry(arena, lx, dbu, on, word));
        } else if (is(word, "VIARULE")) {
            _ = try lx.next();
            try lx.expect(";");
            rule = .{};
        } else if (is(word, "PATTERN")) {
            const r = if (rule) |*r| r else return lx.fail("PATTERN without VIARULE", .{});
            r.pattern = try lx.next();
            _ = lx.eat(";");
        } else if (std.meta.stringToEnum(enum { CUTSIZE, CUTSPACING, ROWCOL, ORIGIN, ENCLOSURE, OFFSET, LAYERS }, word)) |key| {
            const r = if (rule) |*r| r else return lx.fail("via rule data without VIARULE", .{});
            switch (key) {
                .LAYERS => for (&r.layers) |*slot| {
                    slot.* = try lx.next();
                },
                .ENCLOSURE, .OFFSET => {
                    var v: [4]i64 = undefined;
                    for (&v) |*slot| slot.* = try lx.microns(dbu);
                    if (key == .ENCLOSURE) r.enclosure = v else r.offset = v;
                },
                .ROWCOL => r.rowcol = .{ try lx.int(), try lx.int() },
                .CUTSIZE => r.cut = .{ try lx.microns(dbu), try lx.microns(dbu) },
                .CUTSPACING => r.spacing = .{ try lx.microns(dbu), try lx.microns(dbu) },
                .ORIGIN => r.origin = .{ try lx.microns(dbu), try lx.microns(dbu) },
            }
            try lx.expect(";");
        } else try lx.skipStatement();
    }
    try generated(arena, lx, rule, &shapes);
    return .{ .name = name, .shapes = shapes.items };
}

/// `RECT [MASK n] pt pt ;` or `POLYGON [MASK n] pt pt pt … ;` on `on`.
fn geometry(arena: Allocator, lx: *Lexer, dbu: i64, on: []const u8, word: []const u8) Error!Shape {
    if (on.len == 0) return lx.fail("{s} before any LAYER", .{word});
    try mask(lx);
    var points: std.ArrayList(Pt) = .empty;
    while (lx.peek() == null or !is(lx.peek().?, ";")) try points.append(arena, try point(lx, dbu));
    try lx.expect(";");
    if (is(word, "RECT")) {
        if (points.items.len != 2) return lx.fail("a RECT has two points", .{});
        return Shape.rect(arena, on, points.items[0], points.items[1]);
    }
    if (points.items.len < 3) return lx.fail("a POLYGON has at least three points", .{});
    return .{ .layer = on, .ring = points.items };
}

/// A LEF point, `x y` in micrometres, bracketed or not.
fn point(lx: *Lexer, dbu: i64) Error!Pt {
    const bracketed = lx.eat("(");
    const at: Pt = .{ try lx.microns(dbu), try lx.microns(dbu) };
    if (bracketed) try lx.expect(")");
    return at;
}

/// Skips a `MASK n`, and refuses `ITERATE` geometry.
fn mask(lx: *Lexer) Error!void {
    if (lx.eat("MASK")) _ = try lx.next();
    if (lx.peek()) |w| if (is(w, "ITERATE")) return lx.fail("ITERATE geometry is not read", .{});
}

/// `LAYER`/`RECT`/`POLYGON`/`VIA` statements up to `END`.
fn geometries(arena: Allocator, lx: *Lexer, dbu: i64, shapes: *std.ArrayList(Shape), vias: *std.ArrayList(ViaPoint)) Error!void {
    var on: []const u8 = "";
    while (true) {
        const word = try lx.next();
        if (is(word, "END")) {
            return;
        } else if (is(word, "LAYER")) {
            on = try lx.next();
            try lx.skipStatement();
        } else if (is(word, "RECT") or is(word, "POLYGON")) {
            try shapes.append(arena, try geometry(arena, lx, dbu, on, word));
        } else if (is(word, "VIA")) {
            try mask(lx);
            const at = try point(lx, dbu);
            try vias.append(arena, .{ .name = try lx.next(), .at = at });
            try lx.expect(";");
        } else if (is(word, "PATH")) {
            return lx.fail("PATH geometry is not read", .{});
        } else if (!is(word, ";")) try lx.skipStatement();
    }
}

fn macro(arena: Allocator, lx: *Lexer, dbu: i64) Error!Macro {
    const name = try lx.next();
    var out: Macro = .{ .name = name };
    var edge_types: std.ArrayList(EdgeType) = .empty;
    var pins: std.ArrayList(MacroPin) = .empty;
    var obs: std.ArrayList(Shape) = .empty;
    var obs_vias: std.ArrayList(ViaPoint) = .empty;
    while (true) {
        const word = try lx.next();
        if (is(word, "END")) {
            try lx.expect(name);
            break;
        } else if (is(word, "CLASS")) {
            out.class = try lx.next();
            out.spacer = is(out.class, "CORE") and lx.peek() != null and is(lx.peek().?, "SPACER");
            try lx.skipStatement();
        } else if (is(word, "PROPERTY")) {
            while (true) {
                const key = try lx.next();
                if (is(key, ";")) break;
                const value = try lx.next();
                if (is(key, "LEF58_EDGETYPE")) try props.edgeTypes(arena, lx, dbu, value, &edge_types);
                if (is(key, "LEF58_MUSTJOINALLPORTS")) out.must_join_all_ports = try props.mustJoinAllPorts(lx, value);
            }
        } else if (is(word, "ORIGIN")) {
            out.origin = try point(lx, dbu);
            try lx.expect(";");
        } else if (is(word, "SIZE")) {
            const w = try lx.microns(dbu);
            try lx.expect("BY");
            out.size = .{ w, try lx.microns(dbu) };
            try lx.expect(";");
        } else if (is(word, "PIN")) {
            try pins.append(arena, try pin(arena, lx, dbu));
        } else if (is(word, "OBS")) {
            try geometries(arena, lx, dbu, &obs, &obs_vias);
        } else if (is(word, "DENSITY")) {
            // `DENSITY LAYER l ; RECT … value ; … END`.
            while (!is(try lx.next(), "END")) {}
        } else if (!is(word, ";")) try lx.skipStatement();
    }
    out.edge_types = edge_types.items;
    out.pins = pins.items;
    out.obs = obs.items;
    out.obs_vias = obs_vias.items;
    return out;
}

fn pin(arena: Allocator, lx: *Lexer, dbu: i64) Error!MacroPin {
    const name = try lx.next();
    var shapes: std.ArrayList(Shape) = .empty;
    var vias: std.ArrayList(ViaPoint) = .empty;
    var statements: std.ArrayList(PinAntenna) = .empty;
    var port_shapes: std.ArrayList(u32) = .empty;
    var port_vias: std.ArrayList(u32) = .empty;
    var oxide: Oxide = .oxide1;
    while (true) {
        const word = try lx.next();
        if (antenna.lef_words.get(word)) |kind| {
            const statement = try antenna.statement(lx, kind, oxide, .lef);
            try antenna.keepLast(arena, &statements, statement);
        } else if (is(word, "END")) {
            try lx.expect(name);
            break;
        } else if (is(word, "ANTENNAMODEL")) {
            oxide = try antenna.model(lx);
            try lx.expect(";");
        } else if (is(word, "PORT")) {
            try port_shapes.append(arena, @intCast(shapes.items.len));
            try port_vias.append(arena, @intCast(vias.items.len));
            try geometries(arena, lx, dbu, &shapes, &vias);
        } else if (!is(word, ";")) try lx.skipStatement();
    }
    if (port_shapes.items.len > 0) {
        try port_shapes.append(arena, @intCast(shapes.items.len));
        try port_vias.append(arena, @intCast(vias.items.len));
    }
    return .{ .name = name, .shapes = shapes.items, .vias = vias.items, .antenna = statements.items, .port_shapes = port_shapes.items, .port_vias = port_vias.items };
}
