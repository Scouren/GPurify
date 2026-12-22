//! The DRC spine: every rule of a `RuleSet`, one at a time, in deck order.
//! In: the set, the store, its net column (or none) and the backend. Out:
//! `out` refilled with the rules' violations in rule order (not yet
//! canonical; see `Violations.sortCanonical`) and `runs` with exactly one
//! `RuleRun` per rule. A rule on an uncomputed derived layer is refused, a
//! warning rule's findings are warnings, each layer's validation is
//! dropped after the last rule that reads it, and every other buffer of
//! the scratch after each rule (`Scratch.release`). Asked for markers
//! (`runWith`), each finding carries the one its kind draws (markers.zig);
//! `run` computes and stores none. Ported from
//! crates/check/src/drc/ruleset.rs (`RuleSet::run_with_nets`, `dfm_scored`).
//!
//! Contents:
//! - `pub fn run(gpa: Allocator, device: Device, resident: ?*ResidentStore, rs: *const RuleSet, store: *const GeometryStore, poly_net: ?[]const u32, out: *Violations, runs: *std.ArrayList(RuleRun)) Error!void`
//! - `pub const Request = struct { markers: bool }`
//! - `pub fn runWith(gpa: Allocator, device: Device, resident: ?*ResidentStore, rs: *const RuleSet, store: *const GeometryStore, poly_net: ?[]const u32, request: Request, out: *Violations, runs: *std.ArrayList(RuleRun)) Error!void`
//! - `pub fn runRule(gpa: Allocator, s: *Scratch, rs: *const RuleSet, at: u32, store: *const GeometryStore, poly_net: ?[]const u32, request: Request, out: *Violations, runs: *std.ArrayList(RuleRun)) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Device = geom.Device;
const ResidentStore = geom.ResidentStore;
const LayerId = geom.LayerId;
const Dbu = geom.Dbu;
const GeometryStore = geom.GeometryStore;
const report = @import("../report.zig");
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const Verdict = report.Verdict;
const RuleSet = @import("rule_set.zig").RuleSet;
const Rule = @import("rows.zig").Rule;
const Kind = @import("kinds.zig").Kind;
const layersOf = @import("rule_layers.zig").layersOf;
const markers = @import("markers.zig");
const scratch = @import("scratch.zig");
const Scratch = scratch.Scratch;
const Ctx = scratch.Ctx;
const Error = scratch.Error;
const width = @import("width/root.zig");
const width_edges = @import("width/root.zig").edges;
const width_step = @import("width/root.zig").step;
const pattern = @import("pattern.zig");
const pad = @import("pad.zig");
const spacing = @import("spacing/root.zig");
const spacing_ends = @import("spacing/root.zig").ends;
const spacing_net = @import("spacing/root.zig").net;
const spacing_table = @import("spacing/root.zig").table;
const facing = @import("facing/root.zig");
const track = @import("track.zig");
const max_wire = @import("max_wire.zig");
const cut_class = @import("cut_class/root.zig");
const facing_keep_out = @import("facing/root.zig").keep_out;
const facing_span = @import("facing/root.zig").span;
const density = @import("density.zig");
const area = @import("area/root.zig");
const area_density = @import("area/root.zig").density;
const area_critical = @import("area/root.zig").critical;
const area_defect = @import("area/root.zig").defect;
const grid = @import("grid.zig");
const edge = @import("edge/root.zig");
const presence = @import("presence.zig");
const overlay_strips = @import("overlay/root.zig").strips;
const overlay_enclosure = @import("overlay/root.zig").enclosure;
const overlay_octilinear = @import("overlay/root.zig").octilinear;
const overlay = @import("overlay/root.zig");
const dfm = @import("dfm.zig");
const via_cuts = @import("via_cuts.zig");
const via_stack = @import("via_stack.zig");
const via_connectors = @import("via_connectors.zig");
const patterning = @import("patterning/root.zig");

/// What a run computes beyond its findings, decided once per run.
pub const Request = struct {
    /// Each finding's marker geometry (`Violations.markerOf`); off, the
    /// marker table stays empty and no marker search runs.
    markers: bool = false,
};

/// `runWith` without markers: findings and rule records only.
pub fn run(gpa: Allocator, device: Device, resident: ?*ResidentStore, rs: *const RuleSet, store: *const GeometryStore, poly_net: ?[]const u32, out: *Violations, runs: *std.ArrayList(RuleRun)) Error!void {
    return runWith(gpa, device, resident, rs, store, poly_net, .{}, out, runs);
}

/// Runs every rule of `rs` over `store`. `out` and `runs` are cleared
/// first. `poly_net` is the extraction's net column (`NetTable.netColumn`)
/// or null, which a net rule records as refused. Each layer is validated at
/// most once per call. `resident` is the run's device copy of `store` for
/// the pair-distance kernel (null: per-call uploads).
pub fn runWith(gpa: Allocator, device: Device, resident: ?*ResidentStore, rs: *const RuleSet, store: *const GeometryStore, poly_net: ?[]const u32, request: Request, out: *Violations, runs: *std.ArrayList(RuleRun)) Error!void {
    out.truncate(0);
    runs.clearRetainingCapacity();
    if (poly_net) |nets| assert(nets.len == store.polyCount());
    var s: Scratch = .{ .p = .{ .device = device, .resident = resident } };
    defer s.deinit(gpa);
    // The last rule reading each layer; its validation is dropped after it.
    var last_use: std.ArrayList(u32) = .empty;
    defer last_use.deinit(gpa);
    for (0..rs.len()) |at| {
        const read = layersOf(rs.get(@intCast(at)));
        for (read.main ++ read.more) |maybe| if (maybe) |l| {
            const i = @backingInt(l);
            if (i >= last_use.items.len) try last_use.appendNTimes(gpa, 0, i + 1 - last_use.items.len);
            last_use.items[i] = @intCast(at);
        };
    }
    for (0..rs.len()) |at| {
        try runRule(gpa, &s, rs, @intCast(at), store, poly_net, request, out, runs);
        const read = layersOf(rs.get(@intCast(at)));
        for (read.main ++ read.more) |maybe| if (maybe) |l| {
            if (last_use.items[@backingInt(l)] == at) s.p.validated.forget(gpa, l);
        };
        s.release(gpa);
    }
}

/// Rule `at` of `rs` over `store`, on `s`, appended to `out` and `runs`
/// (one `RuleRun`): `runWith`'s step, and a rule scheduler's job, which
/// gives each worker its own `s`. Leaves `s` holding the rule's buffers
/// and validated layers; the caller releases them. Asserts `at` names a
/// rule and `poly_net`, when given, has one net per store row.
pub fn runRule(gpa: Allocator, s: *Scratch, rs: *const RuleSet, at: u32, store: *const GeometryStore, poly_net: ?[]const u32, request: Request, out: *Violations, runs: *std.ArrayList(RuleRun)) Error!void {
    assert(at < rs.len());
    if (poly_net) |nets| assert(nets.len == store.polyCount());
    const runs_before = runs.items.len;
    // Layers `0..drawn` are drawn; the rest are the deck's derived ones.
    const drawn: u32 = if (rs.first_derived) |l| @min(@backingInt(l), store.layerCount()) else store.layerCount();
    const rule = rs.get(at);
    const before = out.len();
    const c: Ctx = .{ .gpa = gpa, .store = store, .rule = rs.id.items[at], .s = s, .out = out, .drawn = drawn, .rs = rs, .poly_net = poly_net, .markers = request.markers };
    const read = layersOf(rule);
    // A rule on a derived layer that could not be computed refuses; the
    // rest run (N-H12-1).
    const uncomputed = for (read.main) |maybe| {
        if (maybe) |l| if (store.isUncomputed(l)) break true;
    } else false;
    const marked = out.marker_row.items.len;
    const verdict = if (uncomputed) report.refused else try dispatch(&c, rule);
    // Each finding's marker (gap report F02), by what its kind draws.
    switch (markers.sourceOf(std.meta.activeTag(rule))) {
        .pair => |want| if (request.markers) try markers.markPairs(gpa, store, out, before, want),
        .own => {},
        .point => assert(out.marker_row.items.len == marked),
    }
    // Unasked, no kind marks anything.
    if (!request.markers) assert(out.marker_row.items.len == marked);
    if (rs.severity.items[at] == .warning) @memset(out.severity.items[before..], .warning);
    try dropWithin(gpa, out, before, rs.toleranceOf(c.rule));
    try report.recordRun(gpa, runs, out, before, c.rule, verdict.outcome, verdict.examined);
    // A rule over every layer (`angle` or `off_grid` with none,
    // `via_stack`) declares none; any other reports only on its own.
    if (read.main[0] != null) for (out.layer.items[before..]) |l| {
        assert(std.mem.indexOfScalar(?LayerId, &read.main, l) != null);
    };
    assert(runs.items.len == runs_before + 1);
}

// ---- private ----

/// Drops each length finding from row `before` on whose reported value is
/// within `tolerance` of its limit (D02: a near-miss on a flattened curve),
/// keeping the rest in order with their markers. 0 keeps every row.
fn dropWithin(gpa: Allocator, out: *Violations, before: u32, tolerance: Dbu) Allocator.Error!void {
    assert(tolerance >= 0 and before <= out.len());
    if (tolerance == 0) return;
    const near = struct {
        fn near(v: *const Violations, row: u32, t: Dbu) bool {
            return v.kind.items[row] == .length and @abs(v.measured.items[row] - v.limit.items[row]) <= t;
        }
    }.near;
    const any = for (before..out.len()) |row| {
        if (near(out, @intCast(row), tolerance)) break true;
    } else false;
    if (!any) return;
    var kept: Violations = .{};
    defer kept.deinit(gpa);
    for (before..out.len()) |row| if (!near(out, @intCast(row), tolerance)) try kept.pushRow(gpa, out, @intCast(row));
    const total = out.len();
    out.truncate(before);
    try out.extend(gpa, &kept);
    assert(out.len() < total);
}

/// One rule row, by kind.
fn dispatch(c: *const Ctx, rule: Rule) Error!Verdict {
    return switch (rule) {
        .min_width => |r| width.facing(c, r.layer, r.limit, .width),
        .max_width => |r| width.maxWidth(c, r),
        .cut_size => |r| width.cutSize(c, r),
        .min_edge_length => |r| width_edges.minEdgeLength(c, r),
        .notch => |r| width.facing(c, r.layer, r.limit, .notch),
        .cut_class => |r| width.cutClass(c, r),
        .allowed_width => |r| width.allowedWidth(c, r),
        .width_table => |r| width.widthTable(c, r),
        .protrusion_width => |r| width.protrusionWidth(c, r),
        .min_step => |r| width_step.minStep(c, r),
        .min_step_adjacent => |r| width_step.minStepAdjacent(c, r),
        .pattern_match => |r| pattern.patternMatch(c, r),
        .min_spacing => |r| spacing.minSpacing(c, r),
        .min_spacing_diff => |r| spacing.minSpacingDiff(c, r),
        .projection_spacing => |r| spacing.projectionSpacing(c, r),
        .eol_spacing => |r| spacing_ends.eolSpacing(c, r),
        .prl_spacing => |r| spacing.prlSpacing(c, r),
        .corner_to_corner => |r| spacing_ends.cornerToCorner(c, r),
        .wide_dependent_spacing => |r| spacing.wideDependent(c, r.layer, r.width_threshold, 0, null, r.limit),
        .attached_wide_spacing => |r| spacing.wideDependent(c, r.layer, r.width_threshold, r.attached, r.stub, r.limit),
        .net_spacing => |r| spacing_net.netSpacing(c, r),
        .stack_spacing => |r| spacing_net.stackSpacing(c, r),
        .spacing_table => |r| spacing_table.spacingTable(c, r),
        .two_width_spacing_table => |r| spacing_table.twoWidthTable(c, r),
        .tip_spacing_table => |r| facing.tipSpacingTable(c, r),
        .forbidden_spacing => |r| facing.forbiddenSpacing(c, r),
        .eol_within_spacing => |r| facing.eolWithinSpacing(c, r),
        .eol_keep_out => |r| facing_keep_out.eolKeepOut(c, r),
        .eol_extension_spacing => |r| facing_keep_out.eolExtensionSpacing(c, r),
        .influence_spacing => |r| facing.influence.influenceSpacing(c, r),
        .corner_spacing => |r| facing.corner.cornerSpacing(c, r),
        .on_track => |r| track.onTrack(c, r),
        .max_wire_spacing => |r| max_wire.maxWireSpacing(c, r),
        .span_length => |r| facing_span.spanLength(c, r),
        .convex_corner_spacing => |r| facing_span.convexCornerSpacing(c, r),
        .exact_pitch => |r| facing_span.exactPitch(c, r),
        .edge_enclosure_euclidean => |r| edge.euclidean.edges(c, r),
        .enclosure_euclidean => |r| edge.euclidean.regions(c, r),
        .separation_euclidean => |r| edge.euclidean.separation(c, r),
        .min_enclosure => |r| overlay_enclosure.enclosure(c, r.outer, r.inner, r.limit, r.wire, .every_side, &.{}),
        .noncoincident_enclosure => |r| overlay_enclosure.enclosure(c, r.outer, r.inner, r.limit, .any, .non_coincident, &.{}),
        .full_width => |r| overlay_enclosure.enclosure(c, r.outer, r.inner, 0, .any, .full_width, &.{}),
        .asymmetric_enclosure => |r| overlay_enclosure.enclosure(c, r.outer, r.inner, r.limit, r.wire, .opposite, if (r.any) |row| c.rs.classes.get(row) else &.{}),
        .adjacent_enclosure => |r| overlay_enclosure.enclosure(c, r.outer, r.inner, r.limit, .any, .adjacent, &.{}),
        .max_enclosure => |r| overlay.maxEnclosure(c, r),
        .min_extension => |r| overlay.minExtension(c, r),
        .gate_corner => |r| overlay.gateCorner(c, r),
        .overlap => |r| overlay.overlap(c, r),
        .max_distance_to_tap => |r| overlay.maxDistanceToTap(c, r),
        .metal_width_via => |r| overlay.metalWidthVia(c, r),
        .forbidden => |r| presence.forbidden(c, r),
        .must_contain => |r| presence.mustContain(c, r),
        .must_be_inside => |r| presence.mustBeInside(c, r),
        .dfm_score => |r| dfm.dfmScore(c, r),
        .off_grid => |r| grid.offGrid(c, r),
        .angle => |r| grid.angle(c, r),
        .min_interior_angle => |r| grid.minInteriorAngle(c, r),
        .polygon_validity => |r| grid.polygonValidity(c, r),
        .origin => |r| grid.origin(c, r),
        .edge_min_length => |r| edge.minLength(c, r),
        .edge_spacing => |r| edge.spacing(c, r),
        .edge_enclosure => |r| edge.enclosure(c, r),
        .edge_width => |r| edge.facing(c, r.layer, r.limit, 0, true),
        .edge_facing_space => |r| edge.facing(c, r.layer, r.limit, r.prl, false),
        .min_area => |r| area.minArea(c, r),
        .min_enclosed_area => |r| area.minEnclosedArea(c, r),
        .cheesing => |r| area.cheesing(c, r),
        .aspect_ratio => |r| area.aspectRatio(c, r),
        .region_density => |r| area.regionDensity(c, r),
        .count => |r| area.count(c, r),
        .total_area => |r| area.totalArea(c, r),
        .global_density => |r| area.globalDensity(c, r),
        .density => |r| area_density.density(c, r),
        .density_balance => |r| area_density.densityBalance(c, r),
        .cover_density => |r| area_density.coverDensity(c, r),
        .critical_area => |r| area_critical.criticalArea(c, r),
        .mean_critical_area => |r| area_critical.meanCriticalArea(c, r),
        .defect_area => |r| area_defect.defectArea(c, r),
        .max_cut_spacing => |r| via_cuts.maxCutSpacing(c, r),
        .redundant_via => |r| via_cuts.redundantVia(c, r),
        .via_array_spacing => |r| via_cuts.viaArraySpacing(c, r),
        .cut_spacing => |r| via_cuts.cutSpacing(c, r),
        .cut_class_spacing => |r| cut_class.spacing(c, r),
        .cut_orthogonal_spacing => |r| cut_class.orthogonal(c, r),
        .keep_out_zone => |r| cut_class.keepOutZone(c, r),
        .minimum_cut => |r| via_stack.minimumCut(c, r),
        .via_stack => |r| via_stack.viaStack(c, r),
        .cut_area_change => |r| via_connectors.cutAreaChange(c, r),
        .via_redundancy => |r| via_connectors.viaRedundancy(c, r),
        .multi_patterning => |r| patterning.multiPatterning(c, r),
        .anchored_patterning => |r| patterning.anchoredPatterning(c, r),
        .sadp => |r| patterning.sadp(c, r),
        .sadp_line_end => |r| patterning.sadpLineEnd(c, r),
        .cut_mask => |r| patterning.cutMask(c, r),
        .lele_conflict => |r| patterning.leleConflict(c, r),
        .diag_width => |r| width.diagonal_limits.diagWidth(c, r),
        .diag_spacing => |r| width.diagonal_limits.diagSpacing(c, r),
        .diag_min_edge_length => |r| width.diagonal_limits.diagMinEdgeLength(c, r),
        .edge_enclosure_round => |r| edge.round.enclosureRound(c, r),
        .pad_shape => |r| pad.padShape(c, r),
        // Compile refuses every slot_pattern row.
        .slot_pattern => unreachable,
    };
}
