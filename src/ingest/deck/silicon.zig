//! The `pex_substrate`, `pex_junction`, `pex_contact`, `pex_doping` and
//! `pex_trench` rows (PEX-013, report P30): the silicon PEX's substrate
//! network solves under the die. In: nothing (types). Out: the row types
//! `PexModels` holds, layers by name as written, values in the units each
//! field names.
//!
//! Six questions, per table. In: deck statements; out: rows the substrate
//! model reads. How many: a deck states one substrate and a handful of the
//! rest (regions at most 64, checked at lowering). Widths: a layer is its
//! name, a value an `f64` (deck values are reals). Access: read once per
//! run when the model is built. Lifetime: the deck's arena. Parallel:
//! read-only.
//!
//! Contents:
//! - `pub const SubstrateModel`, `pub const JunctionModel`, `pub const ContactModel`, `pub const RegionModel`

/// The `pex_substrate` line.
pub const SubstrateModel = struct {
    /// The port layers (taps, wells), as written.
    ports: []const []const u8,
    /// Whether the backside is a grounded contact.
    grounded: bool,
    /// Each layer's `(thickness nm, resistivity Ω·cm)`, top-down.
    layers: []const [2]f64,
};

/// One `pex_junction <layer> depth <d> area <c> sidewall <c> grading <m>
/// potential <v> bias <v>` line: depth in nm, zero-bias capacitance in
/// aF/µm² and aF/µm, potential and reverse bias in mV.
pub const JunctionModel = struct { layer: []const u8, depth_nm: f64, area_af_um2: f64, sidewall_af_um: f64, grading: f64, potential_mv: f64, bias_mv: f64 };

/// One `pex_contact <layer> resistivity <ρc>` line, ρc in Ω·µm².
pub const ContactModel = struct { layer: []const u8, ohm_um2: f64 };

/// One `pex_doping <layer> depth <d> resistivity <ρ>` line (Ω·cm), or a
/// `pex_trench <layer> depth <d>` line, an insulator (`ohm_cm` infinite);
/// depth in nm.
pub const RegionModel = struct { layer: []const u8, depth_nm: f64, ohm_cm: f64 };
