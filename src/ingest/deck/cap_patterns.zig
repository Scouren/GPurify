//! The deck's pattern capacitance tables and its field-solve policy, as
//! written: `pex_patterns`, `pex_pattern` and `pex_field` lines (P01, P02,
//! P04), each layer by name. In: nothing (types). Out: the rows
//! parse/cap_patterns.zig appends and the PEX stage reads. The tables are
//! what `gpurify characterise` writes from the stack by field solves; a deck
//! `include`s that file. The language: docs/src/reference/deck/extraction.md.
//!
//! Contents:
//! - `pub const CapPatterns = struct { provenance, layer, spacing, pair }`, `CapPatterns.any(t: *const CapPatterns) bool`
//! - `pub const Provenance = struct { stack, solver, mesh, error_bound }`
//! - `pub const LayerRow = struct { layer, width_nm, area_af_um2, fringe_af_um, corner_af }`
//! - `pub const SpacingRow = struct { layer, spacing_nm, coupling_af_um, fringe_af_um }`
//! - `pub const PairRow = struct { upper, lower, area_af_um2, down_af_um, up_af_um, under_af_um, corner_af, corner_upper_af, corner_lower_af }`
//! - `pub const FieldPolicy = struct { nets, layers, uncovered }`, `FieldPolicy.any(f: *const FieldPolicy) bool`

const std = @import("std");

/// Every `pex_pattern` line and the one `pex_patterns` line, in deck order.
pub const CapPatterns = struct {
    /// `pex_patterns stack "<hash>" solver "<name>" mesh "<settings>"
    /// error <fraction>`: where the numbers came from; at most one.
    provenance: ?Provenance = null,
    /// `pex_pattern <layer> width <w> area_cap <a> fringe_cap <f> corner
    /// <c>`: an isolated line over the substrate, one per layer.
    layer: std.ArrayList(LayerRow) = .empty,
    /// `pex_pattern <layer> spacing <s> coupling <c> fringe_cap <f>`: two
    /// lines side by side; per layer, spacings strictly ascending.
    spacing: std.ArrayList(SpacingRow) = .empty,
    /// `pex_pattern <upper> over <lower> area_cap <a> fringe_down <f>
    /// fringe_up <f> fringe_under <f> corner <c> corner_upper <c>
    /// corner_lower <c>`: one layer over another, one per pair.
    pair: std.ArrayList(PairRow) = .empty,

    /// Whether the deck states any table row.
    pub fn any(t: *const CapPatterns) bool {
        return t.layer.items.len != 0 or t.spacing.items.len != 0 or t.pair.items.len != 0;
    }
};

/// The characterisation a table came from: the hash of the stack it was
/// solved on, the solver, its mesh settings as text, and the largest
/// relative change its convergence check measured.
pub const Provenance = struct {
    stack: []const u8,
    solver: []const u8,
    mesh: []const u8,
    error_bound: f64,
};

/// An isolated line of width `width_nm` over the substrate: per µm² of
/// area and per µm of each edge, `C' = area · w + 2 · fringe`; and per
/// exposed convex corner of a region, what a line's end adds past its end
/// edge's fringe (signed).
pub const LayerRow = struct { layer: []const u8, width_nm: f64, area_af_um2: f64, fringe_af_um: f64, corner_af: f64 };

/// Two lines of the layer's width `spacing_nm` apart: their coupling per
/// µm of run, and the fringe to the substrate each facing edge keeps.
pub const SpacingRow = struct { layer: []const u8, spacing_nm: f64, coupling_af_um: f64, fringe_af_um: f64 };

/// Layer `upper` over layer `lower`: the coupling per µm² of overlap; per
/// µm of an upper edge over a lower plane, its fringe down to it; per µm of
/// a lower edge under an upper plane, its fringe up to it and the fringe it
/// keeps to the substrate; and per corner where the two layers' edges
/// cross, what a crossing adds past those terms to their coupling and to
/// each line's capacitance to the substrate (signed).
pub const PairRow = struct {
    upper: []const u8,
    lower: []const u8,
    area_af_um2: f64,
    down_af_um: f64,
    up_af_um: f64,
    under_af_um: f64,
    corner_af: f64,
    corner_upper_af: f64,
    corner_lower_af: f64,
};

/// The `pex_field` lines: which nets the field solver takes instead of the
/// pattern tables, by name, by a layer they are drawn on (device and
/// middle-of-line layers), or because the tables do not cover them.
pub const FieldPolicy = struct {
    /// `pex_field nets "<net>" ..`.
    nets: std.ArrayList([]const u8) = .empty,
    /// `pex_field layers [<layer>, ..]`.
    layers: std.ArrayList([]const u8) = .empty,
    /// `pex_field uncovered`.
    uncovered: bool = false,

    /// Whether any `pex_field` line was stated.
    pub fn any(f: *const FieldPolicy) bool {
        return f.uncovered or f.nets.items.len != 0 or f.layers.items.len != 0;
    }
};
