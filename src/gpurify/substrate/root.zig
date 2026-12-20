//! The deck's substrate as extract's model, and why a solve was refused.
//! In: the loaded deck's `pex_substrate`, `pex_contact`, `pex_junction`,
//! `pex_doping` and `pex_trench` lines. Out: `extract.substrate.Model` in
//! the engine's units (µm, Ω·µm, fF, V), and a refusal's text. Ported
//! from src/engine/run.rs (the substrate lines of `pex_network`); the
//! lines past `pex_substrate` are new (report P30). The `substrate_noise`
//! rows' driver is noise.zig.
//!
//! Contents:
//! - `pub fn modelOf(arena: Allocator, loaded: *const Loaded) Allocator.Error!?Model`
//! - `pub fn refusalText(arena: Allocator, err: extract.substrate.Error, refusal: extract.substrate.Refusal) Allocator.Error![]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const extract = @import("extract");
const sub = extract.substrate;
const Model = sub.Model;
const Loaded = @import("../load.zig").Loaded;

/// The deck's substrate, or null when it states none. A line on a layer
/// the layout lacks is left out (its layer has no shapes). Deck units
/// (nm, Ω·cm, aF, mV) become the engine's (µm, Ω·µm, fF, V).
pub fn modelOf(arena: Allocator, loaded: *const Loaded) Allocator.Error!?Model {
    const deck = &loaded.deck.deck;
    const models = &deck.pex_models;
    const s = models.substrate orelse return null;
    var ports: std.ArrayList(LayerId) = .empty;
    for (s.ports) |name| if (deck.layers.id(&loaded.strings, name)) |l| try ports.append(arena, l);
    const layers = try arena.alloc([2]f64, s.layers.len);
    for (s.layers, layers) |l, *o| o.* = .{ l[0] / 1000.0, l[1] * 1e4 };
    var contacts: std.ArrayList(sub.Contact) = .empty;
    for (models.contacts.items) |c| if (deck.layers.id(&loaded.strings, c.layer)) |l| try contacts.append(arena, .{ .layer = l, .resistivity = c.ohm_um2 });
    var junctions: std.ArrayList(sub.Junction) = .empty;
    for (models.junctions.items) |j| if (deck.layers.id(&loaded.strings, j.layer)) |l| try junctions.append(arena, .{
        .layer = l,
        .depth = j.depth_nm / 1000.0,
        .area = j.area_af_um2 / 1000.0,
        .sidewall = j.sidewall_af_um / 1000.0,
        .grading = j.grading,
        .potential = j.potential_mv / 1000.0,
        .bias = j.bias_mv / 1000.0,
    });
    var regions: std.ArrayList(sub.Region) = .empty;
    for (models.regions.items) |r| if (deck.layers.id(&loaded.strings, r.layer)) |l| try regions.append(arena, .{ .layer = l, .depth = r.depth_nm / 1000.0, .resistivity = r.ohm_cm * 1e4 });
    assert(regions.items.len <= sub.max_regions);
    return .{ .profile = .{ .layers = layers, .backside = if (s.grounded) .grounded else .floating }, .ports = ports.items, .contacts = contacts.items, .junctions = junctions.items, .regions = regions.items };
}

/// Why a substrate solve was refused, in `arena`.
pub fn refusalText(arena: Allocator, err: sub.Error, refusal: sub.Refusal) Allocator.Error![]const u8 {
    return switch (err) {
        error.TooLarge => try std.fmt.allocPrint(arena, "pex_substrate: the substrate grid needs {d} lines on an axis, more than {d}", .{ refusal.lines, sub.max_lines }),
        error.NoConvergence => "pex_substrate: the substrate solve did not converge",
        error.OutOfMemory => error.OutOfMemory,
    };
}
