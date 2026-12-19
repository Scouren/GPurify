//! Process effects on the closed forms (report P10, P11, P12, P16): what
//! the drawn shapes and the nominal stack leave out, as plain columns by
//! layer, and the measures and laws that apply them. In: a deck's effect
//! lines as `Effects`. Out: through `analytical.extractInto`, each
//! affected region's resistance and ground capacitance, each affected
//! lateral coupling, each affected via's resistance. An empty `Effects`
//! changes nothing, bit for bit.
//!
//! Per conductor layer (`Layer`): an etch bias and a sheet resistance over
//! drawn width and spacing (`Table2`), a thickness over local density
//! (`Density`), a mask colour's sheet resistance and the shift between
//! masks (`Colour`), and a cross-section (`Profile`: side-wall angle, air
//! gap, damaged sidewall). Per via layer (`Via`): resistance per cut over
//! cut area, a factor over enclosure coverage and one over current. Which
//! effects may combine is the deck's to check (it refuses a sheet table
//! beside a colour's sheets, and a damaged sloped sidewall); the measures
//! assert it.
//!
//! Contents:
//! - `pub const Table1`, `Table2`, `Read`, `at1`, `at2`, `valid1`, `valid2` (table.zig)
//! - `pub const Profile = struct`, `Profile.isPlain(p) bool`, `pub const Density`, `pub const Colour`, `pub const no_colour`
//! - `pub const meanWidthLoss` (lateral.zig)
//! - `pub const Layer = struct`, `pub const Via = struct`
//! - `pub const Effects = struct`, `Effects.layerOf(e, layer: LayerId) ?*const Layer`, `Effects.viaOf(e, layer: LayerId) ?*const Via`,
//!   `Effects.isEmpty(e) bool`
//! - `pub const Clamps = struct`, `Clamps.note(c, gpa, layer) Allocator.Error!void`
//! - `pub const Error`, `pub const Refusal`
//! - `pub fn regionsInto(gpa: Allocator, ctx: Regional, ohm: []f64, ff: []f64, colour: []u8, clamps: ?*Clamps, refusal: *Refusal) (Error || Allocator.Error)!void`,
//!   `pub const Regional = struct` (region.zig)
//! - `pub fn lateralAfPerUm(p: Profile, k: f64, thickness_um: f64, gap_um: f64) ?f64` (lateral.zig)
//! - `pub fn cutOhm(v: *const Via, per_cut: f64, area_um2: f64, coverage: f64, current_ma: ?f64, clamped: *bool) Error!f64` (via.zig)

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const LayerId = geom.LayerId;
const table = @import("table.zig");
pub const regionsInto = @import("region.zig").regionsInto;
pub const Regional = @import("region.zig").Regional;
pub const lateralAfPerUm = @import("lateral.zig").lateralAfPerUm;
pub const meanWidthLoss = @import("lateral.zig").meanWidthLoss;
pub const cutOhm = @import("via.zig").cutOhm;

pub const Table1 = table.Table1;
pub const Table2 = table.Table2;
pub const Read = table.Read;
pub const at1 = table.at1;
pub const at2 = table.at2;
pub const valid1 = table.valid1;
pub const valid2 = table.valid2;

/// A layer's cross-section beyond the drawn rectangle: each sidewall at
/// `sidewall_deg` from the substrate (90: vertical; under 90 the top is
/// narrower), air instead of the dielectric between two lines closer
/// than `air_gap_nm` (0: none), and a damaged film `damage_nm` thick of
/// permittivity `damage_k` on each sidewall (0: none).
pub const Profile = struct {
    sidewall_deg: f64 = 90.0,
    air_gap_nm: f64 = 0.0,
    damage_nm: f64 = 0.0,
    damage_k: f64 = 0.0,

    /// Whether the profile is the drawn rectangle in the layer's dielectric.
    pub fn isPlain(p: Profile) bool {
        return p.sidewall_deg == 90.0 and p.air_gap_nm == 0.0 and p.damage_nm == 0.0;
    }
};

/// Thickness (nm) over the layer's drawn density in a square window of
/// side `window_nm` centred on each region (`xs` densities in [0, 1]).
pub const Density = struct { window_nm: f64, thickness: Table1 };

/// Two masks of a layer (multi-patterning): the derived layers that hold
/// each mask's shapes, each mask's sheet resistance, and the offset of
/// mask 2 from mask 1, nm.
pub const Colour = struct { masks: [2]LayerId, sheet_ohm_sq: [2]f64, shift_nm: [2]f64 = .{ 0, 0 } };

/// A region on no mask, in a colour column.
pub const no_colour: u8 = std.math.maxInt(u8);

/// One conductor layer's effects; a null table is no effect.
pub const Layer = struct {
    layer: LayerId,
    /// Total width change (nm, positive widens) over drawn width and
    /// spacing (µm).
    bias: ?Table2 = null,
    /// Sheet resistance (Ω/sq) over drawn width and spacing (µm).
    sheet: ?Table2 = null,
    density: ?Density = null,
    colour: ?Colour = null,
    profile: Profile = .{},
};

/// One via layer's effects: resistance per cut (Ω) over cut area (µm²),
/// a factor on it over enclosure coverage (the least fraction of the cut
/// either plate covers, 0 to 1), and a factor over current (mA).
pub const Via = struct {
    layer: LayerId,
    area: ?Table1 = null,
    coverage: ?Table1 = null,
    current: ?Table1 = null,
};

/// A deck's effects, by layer; each layer at most once in each list.
pub const Effects = struct {
    layers: []const Layer = &.{},
    vias: []const Via = &.{},

    pub fn layerOf(e: *const Effects, layer: LayerId) ?*const Layer {
        for (e.layers) |*l| if (l.layer == layer) return l;
        return null;
    }

    pub fn viaOf(e: *const Effects, layer: LayerId) ?*const Via {
        for (e.vias) |*v| if (v.layer == layer) return v;
        return null;
    }

    pub fn isEmpty(e: *const Effects) bool {
        return e.layers.len == 0 and e.vias.len == 0;
    }
};

/// The layers a table was read outside its grid on, each once, in the
/// order first met: the caller's diagnostic, once per layer.
pub const Clamps = struct {
    layers: std.ArrayList(LayerId) = .empty,

    pub fn note(c: *Clamps, gpa: Allocator, layer: LayerId) Allocator.Error!void {
        if (std.mem.findScalar(LayerId, c.layers.items, layer) == null) try c.layers.append(gpa, layer);
    }
};

/// Why an effect cannot be applied, on `Refusal.layer`: an etch bias or a
/// side-wall slope that leaves a region no width (`NoWidth`), a mask shift
/// that closes a gap (`Shorted`), a region on neither mask (`NoMask`), a
/// region with a 45-degree edge (`Slanted`: the measures read rectangles),
/// a density thickness at or under zero (`NoThickness`), and a current
/// table with no current (`NoCurrent`).
pub const Error = error{ NoWidth, Shorted, NoMask, Slanted, NoThickness, NoCurrent };

pub const Refusal = struct { layer: LayerId = @fromBackingInt(0) };

// ---- tests ----

test {
    _ = @import("table.zig");
    _ = @import("measure.zig");
    _ = @import("region.zig");
    _ = @import("lateral.zig");
    _ = @import("via.zig");
}
