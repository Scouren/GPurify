//! The extract stage: a layout's store, deck and labels → `Extracted` (nets,
//! devices, ports), shared read-only by every check. Ported from
//! src/engine/pipeline.rs (`Extracted`, `extract`, `extract_layout`,
//! `ExtractError`).
//!
//! A MOS channel marker over live conductor would fuse source and drain
//! into one net and report the short as clean, so it is refused before nets
//! exist; devices read nets, and ports bind to them.
//!
//! Contents:
//! - `pub const Extracted = struct { nets, devices, ports }`
//! - `pub const Error`, `pub const Diagnostic`
//! - `pub fn extract(scratch: Allocator, extract_arena: Allocator, loaded: *const Loaded, diag: *Diagnostic) Error!Extracted`
//! - `pub fn extractLayout(scratch: Allocator, extract_arena: Allocator, store: *const GeometryStore, deck: *const Deck, provenance: *const Provenance, diag: *Diagnostic) Error!Extracted`
//! - `pub fn deriveByNet(arena: Allocator, loaded: *Loaded, extracted: *Extracted) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const GeometryStore = geom.GeometryStore;
const ingest = @import("ingest");
const Deck = ingest.deck.Deck;
const Provenance = ingest.Provenance;
const topology = @import("check").topology;
const Loaded = @import("load.zig").Loaded;

/// Everything derived from what was loaded; every table lives in the extract arena.
pub const Extracted = struct {
    /// Nets traced through the deck's conductors and vias.
    nets: topology.NetTable = .{},
    /// Devices recognised from the deck's marker layers, terminals on `nets`.
    devices: topology.DeviceTable = .{},
    /// Net names from labels, bound as drawn: an open names every piece, a
    /// short carries every name.
    ports: topology.PortTable = .{},
    /// The nets a layer of no stated resistance (`pex <layer> sheet
    /// unstated`) alone holds together, ascending: no resistance network
    /// takes one. Empty without such a layer.
    bridged: std.ArrayList(topology.bridge.Bridged) = .empty,
};

/// `ConductingChannel`/`Geometry`: a channel marker over conductor, or a
/// layer that does not validate (`Diagnostic`). `OrphanLabel`: a label on a
/// shape on no net. A short between labelled nets is not an error here: LVS
/// reports it as `lvs.net_seed_conflict`.
pub const Error = topology.channel.ChannelError || topology.port.PortError || Allocator.Error;

pub const Diagnostic = topology.channel.ChannelDiagnostic;

/// `extractLayout` over a `Loaded`, with its `bridged` nets.
pub fn extract(scratch: Allocator, extract_arena: Allocator, loaded: *const Loaded, diag: *Diagnostic) Error!Extracted {
    var out = try extractLayout(scratch, extract_arena, &loaded.store, &loaded.deck.deck, &loaded.provenance, diag);
    try topology.bridge.bridgedInto(scratch, extract_arena, &loaded.store, &loaded.deck.deck.connectivity, out.nets.hardJoins(), out.nets.netColumn(), out.nets.netCount(), &out.bridged);
    return out;
}

/// The second derivation: every layer of the deck selected by net, or
/// made from one (`LayerTable.netStart` on), computed into `loaded.store`
/// from the nets and names `extracted` holds, which then covers the new
/// rows (on no net). `arena` is the one `loaded.store` and `extracted`
/// live in. Nothing to do for a deck with none, or a load that left out
/// the flat store: those layers stay marked uncomputed, so a rule reading
/// one refuses rather than pass on nothing.
pub fn deriveByNet(arena: Allocator, loaded: *Loaded, extracted: *Extracted) Allocator.Error!void {
    const deck = &loaded.deck.deck;
    if (deck.layers.netStart() == deck.layers.len() or loaded.hierarchy != null) return;
    assert(extracted.nets.poly_net.items.len == loaded.store.polyCount());
    var picks: topology.picks.Picks = .{};
    defer picks.deinit(arena);
    try topology.picks.netPicksInto(arena, &loaded.store, deck, &loaded.strings, &extracted.nets, &extracted.ports, loaded.provenance.unplaced.items, &picks);
    try ingest.layout.deriveNetLayersInto(arena, &loaded.store, &deck.layers, &loaded.provenance, &loaded.strings, picks.view());
    try topology.picks.coverInto(arena, &loaded.store, &extracted.nets);
    assert(extracted.nets.poly_net.items.len == loaded.store.polyCount());
}

/// Channels refused, nets, devices, ports, in that order. `extract_arena`
/// gets the finished tables, `scratch` what each step works in: an arena
/// there would hold it all to the end of the run.
pub fn extractLayout(scratch: Allocator, extract_arena: Allocator, store: *const GeometryStore, deck: *const Deck, provenance: *const Provenance, diag: *Diagnostic) Error!Extracted {
    var out: Extracted = .{};
    diag.* = .none;
    try topology.refuseConductingChannels(scratch, store, &deck.connectivity, &deck.devices, diag);
    try topology.extractNetsInto(scratch, extract_arena, store, &deck.connectivity, &out.nets);
    try topology.recogniseInto(scratch, extract_arena, store, &out.nets, &deck.devices, &out.devices);
    try topology.bindPortsInto(extract_arena, &out.nets, provenance.labels(), &out.ports);
    return out;
}
