//! What a device's measures are named and how each is stated: the
//! parameter vocabulary `DeviceTable` rows hold, LVS compares and the
//! netlist writers print.
//!
//! Contents:
//! - `pub const DeviceParam = enum(u8)`, `pub const DeviceMeasure = union(enum)`
//! - `pub fn spiceName(param: DeviceParam) []const u8`

const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;

/// A measured parameter, and the SPICE name LVS compares it under.
pub const DeviceParam = enum(u8) {
    /// `w`: the marker box's extent across the channel or body.
    width,
    /// `l`: the extent along it, the axis whose two sides the source and
    /// drain (a resistor's ends) lie against (axis.zig). A gate that is not
    /// a rectangle between those two sides has neither from its box.
    length,
    /// `area`: the marker polygon's, holes out.
    area,
    /// `perim`: every ring's length, a diagonal edge rounded down.
    perimeter,
    /// `nfin`: a finned MOS's size, the shapes of the deck's `fins` layer
    /// under the marker, touching ones counted once; it then has no `w`. A
    /// parallel merge sums it.
    fins,
    /// `nf`: 1 per MOS; a parallel merge sums it.
    fingers,
    /// `as`: the source polygon's area shared evenly by every MOS it serves.
    source_area,
    /// `ad`.
    drain_area,
    /// `ps`.
    source_perimeter,
    /// `pd`.
    drain_perimeter,
    /// `ae`: a bipolar's emitter polygon's area.
    emitter_area,
    /// `pe`. Under `measure emitters`, `ae` and `pe` sum every emitter's.
    emitter_perimeter,
    /// `ne`: a bipolar's emitters under `measure emitters`, each the region
    /// its touching pieces make.
    emitters,
    /// `ab`: the base terminal's region's area (`measure emitters`).
    base_area,
    /// `pb`.
    base_perimeter,
    /// `ac`: the collector terminal's region's area (`measure emitters`).
    collector_area,
    /// `pc`.
    collector_perimeter,
    /// `nturns`: an inductor's turns under `measure spiral`, counted in
    /// quarters (a hexagon's in halves, so then always even).
    quarter_turns,
    /// `nsides`: the spiral's sides, 4, 6 or 8 (`measure spiral`).
    sides,
    /// `dout`: the spiral's outer diameter across its flats.
    outer_diameter,
    /// `din`: the spiral's inner diameter across its flats.
    inner_diameter,
    /// `w`: the spiral's trace width.
    trace_width,
    /// `s`: the spiral's spacing between neighbouring turns.
    spacing,
    /// `b`: a resistor's folds under `measure folds`, 0 for a straight one.
    bends,
    /// `ps`: the least gap between two runs of a folded resistor.
    fold_gap,
    /// `asej`: a finned MOS's source junction area under `fin_width`, the
    /// BSIM-CMG instance term (measure/finfet.zig).
    source_junction_area,
    /// `adej`.
    drain_junction_area,
    /// `psej`: the source junction's perimeter, the gate edge out.
    source_junction_perimeter,
    /// `pdej`.
    drain_junction_perimeter,
};

/// A measurement, exact, in layout units; tolerance is the comparator's.
pub const DeviceMeasure = union(enum) {
    length: Dbu,
    area: DbuArea,
    count: u32,
    /// An area shared evenly by `ways` devices: each has that fraction.
    area_share: struct { area: DbuArea, ways: u32 },
    length_share: struct { length: Dbu, ways: u32 },
    /// A length that is no whole number of units, `num / den`, `den > 0`:
    /// a gate's `w` when its two sides differ, its `l` = area / `w`.
    length_ratio: struct { num: DbuArea, den: u32 },
};

/// The SPICE name `param` is compared and written under; a property
/// program (L11) names the measure it replaces by it.
pub fn spiceName(param: DeviceParam) []const u8 {
    return switch (param) {
        .width => "w",
        .length => "l",
        .area => "area",
        .perimeter => "perim",
        .fins => "nfin",
        .fingers => "nf",
        .source_area => "as",
        .drain_area => "ad",
        .source_perimeter => "ps",
        .drain_perimeter => "pd",
        .emitter_area => "ae",
        .emitter_perimeter => "pe",
        .emitters => "ne",
        .base_area => "ab",
        .base_perimeter => "pb",
        .collector_area => "ac",
        .collector_perimeter => "pc",
        .quarter_turns => "nturns",
        .sides => "nsides",
        .outer_diameter => "dout",
        .inner_diameter => "din",
        .trace_width => "w",
        .spacing => "s",
        .bends => "b",
        .fold_gap => "ps",
        .source_junction_area => "asej",
        .drain_junction_area => "adej",
        .source_junction_perimeter => "psej",
        .drain_junction_perimeter => "pdej",
    };
}
