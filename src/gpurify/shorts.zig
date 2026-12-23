//! The run's short and open isolation (catalog LVS-005, DRC-086; gap
//! report L02, L03): the selection a run names, resolved against the
//! loaded deck and labels, then `check.lvs.isolateShorts` over the
//! layout's labels and the run's temporary ones, and
//! `check.lvs.isolateOpens` over the layout's. The spine calls the first
//! wherever `lvs.net_seed_conflict` is checked and the second beside
//! `lvs.label_conflict`.
//!
//! A selection the run cannot honour (a layer the deck does not name, a
//! net no label carries, a window that is empty or off the layout's
//! range) refuses every id of its analysis, examining nothing, rather than
//! report a clean run that looked at nothing.
//!
//! Contents:
//! - `pub const Selection = struct`
//! - `pub const open_reach_um: f64`
//! - `pub fn isolateShorts(gpa: Allocator, scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, selection: Selection, markers: bool, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void`
//! - `pub fn isolateOpens(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, selection: Selection, markers: bool, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const Label = @import("ingest").provenance.Label;
const check = @import("check");
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const lvs = check.lvs;
const Kind = lvs.shorts.Kind;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;

/// What to isolate, as a run names it; the default is everything.
pub const Selection = struct {
    /// Label texts: only shorts naming one of them, only opens of them.
    nets: []const []const u8 = &.{},
    /// Deck layer names whose shapes the short analysis leaves out.
    ignore_layers: []const []const u8 = &.{},
    /// Deck layer names the cut may use; empty: any layer but a global one.
    cut_layers: []const []const u8 = &.{},
    /// Only shapes meeting this box, micrometres `x0, y0, x1, y1`.
    window: ?[4]f64 = null,
    /// Shorts naming a deck `lvs supply` first, holding the rest back.
    supplies_first: bool = false,
};

/// The farthest gap reported as an open's missing link, micrometres: a
/// working number, a few routing pitches on any node.
pub const open_reach_um: f64 = 10;

/// The short isolation's rows and runs (module doc), in `scratch`; what it
/// works in is `gpa`'s and freed.
pub fn isolateShorts(gpa: Allocator, scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, selection: Selection, markers: bool, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void {
    const labels = try std.mem.concat(scratch, Label, &.{ loaded.provenance.labels(), loaded.short_labels });
    var options: lvs.shorts.Options = .{ .supplies_first = selection.supplies_first, .markers = markers };
    const resolved = try resolveInto(scratch, loaded, labels, selection, &options);
    if (!resolved) return refuse(scratch, &loaded.strings, &.{ .short_routes, .short_articulation, .short_bridge, .short_cut, .short_route, .short_uncuttable, .short_deferred }, out, runs);
    const deck = &loaded.deck.deck;
    const layout: lvs.shorts.Layout = .{ .connectivity = &deck.connectivity, .labels = labels, .supplies = deck.lvs.supply };
    try lvs.isolateShorts(gpa, scratch, design(loaded, extracted), layout, &loaded.strings, options, out, runs);
}

/// The open isolation's rows and runs (module doc); the selection's nets
/// alone apply.
pub fn isolateOpens(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, selection: Selection, markers: bool, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void {
    const labels = loaded.provenance.labels();
    // A temporary label's name is a name of the run: it selects no open.
    const known = try std.mem.concat(scratch, Label, &.{ labels, loaded.short_labels });
    const nets = try namesOf(scratch, &loaded.strings, known, selection.nets) orelse return refuse(scratch, &loaded.strings, &.{ .open_piece, .open_gap }, out, runs);
    const reach: Dbu = @intFromFloat(@round(open_reach_um * @as(f64, @floatFromInt(loaded.grid.dbu_per_um))));
    const deck = &loaded.deck.deck;
    const layout: lvs.shorts.OpenLayout = .{ .connectivity = &deck.connectivity, .labels = labels, .ports = &extracted.ports, .controls = &deck.lvs };
    try lvs.isolateOpens(scratch, design(loaded, extracted), layout, &loaded.strings, .{ .nets = nets, .reach = reach, .markers = markers }, out, runs);
}

// ---- private ----

fn design(loaded: *const Loaded, extracted: *const Extracted) lvs.Design {
    return .{ .store = &loaded.store, .nets = &extracted.nets, .devices = &extracted.devices };
}

/// Fills `options`' selection from `selection`; false when the run cannot
/// honour it (module doc).
fn resolveInto(scratch: Allocator, loaded: *const Loaded, labels: []const Label, selection: Selection, options: *lvs.shorts.Options) Allocator.Error!bool {
    options.nets = try namesOf(scratch, &loaded.strings, labels, selection.nets) orelse return false;
    options.scope.ignore = try layersOf(scratch, loaded, selection.ignore_layers) orelse return false;
    options.cut_layers = try layersOf(scratch, loaded, selection.cut_layers) orelse return false;
    if (selection.window) |w| options.scope.window = windowOf(loaded.grid.dbu_per_um, w) orelse return false;
    assert(options.nets.len == selection.nets.len);
    return true;
}

/// Each name's id; null when one is carried by no label.
fn namesOf(scratch: Allocator, strings: *const StrTable, labels: []const Label, names: []const []const u8) Allocator.Error!?[]const StrId {
    const out = try scratch.alloc(StrId, names.len);
    for (names, out) |text, *id| {
        id.* = strings.get(text) orelse return null;
        const carried = for (labels) |l| {
            if (l.name == id.*) break true;
        } else false;
        if (!carried) return null;
    }
    return out;
}

/// Each deck layer named; null when the deck names no such layer.
fn layersOf(scratch: Allocator, loaded: *const Loaded, names: []const []const u8) Allocator.Error!?[]const LayerId {
    const out = try scratch.alloc(LayerId, names.len);
    for (names, out) |text, *id| id.* = loaded.deck.deck.layers.id(&loaded.strings, text) orelse return null;
    return out;
}

/// The window in grid units, widened to whole units; null when a corner is
/// not finite, off the layout's range, or the box is empty.
fn windowOf(dbu_per_um: i64, w: [4]f64) ?Bbox {
    const per: f64 = @floatFromInt(dbu_per_um);
    const lo = [2]f64{ @floor(@min(w[0], w[2]) * per), @floor(@min(w[1], w[3]) * per) };
    const hi = [2]f64{ @ceil(@max(w[0], w[2]) * per), @ceil(@max(w[1], w[3]) * per) };
    const max: f64 = @floatFromInt(geom.max_abs_dbu);
    for (lo ++ hi) |v| if (!(@abs(v) <= max)) return null;
    if (w[0] == w[2] or w[1] == w[3]) return null;
    return .{ .xlo = @intFromFloat(lo[0]), .ylo = @intFromFloat(lo[1]), .xhi = @intFromFloat(hi[0]), .yhi = @intFromFloat(hi[1]) };
}

/// Every id of `kinds` refused, examining nothing.
fn refuse(scratch: Allocator, strings: *const StrTable, kinds: []const Kind, out: *const Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void {
    for (kinds) |k| try report.recordRun(scratch, runs, out, out.len(), report.ruleId(strings, k.id()), .refused, 0);
}
