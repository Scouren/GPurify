//! Every DRC kind's reach on slanted geometry (D02, DRC-116), held to
//! `check.drc.angles.reach`: each kind that reads boxes or measures at any
//! angle runs on a layer of 3-4-5 slants, each octilinear kind refuses that
//! layer and runs on a 45-degree one, and a sample of rectilinear kinds
//! refuses the 45-degree one. Every kind whose reach is not rectilinear has
//! a rule here, so the table cannot claim a reach nothing ran.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const oct = @import("octilinear.zig");
const Kind = check.drc.Kind;
const Reach = check.drc.angles.Reach;
const reach = check.drc.angles.reach;
const Outcome = check.report.Outcome;
const Ring = oct.Ring;

/// One rule per kind, on met1 (the subject), met2 (around it) and `e`, the
/// edge layer of met1.
const Case = struct { kind: Kind, rule: []const u8 };

const cases = [_]Case{
    .{ .kind = .min_width, .rule = "width(met1) >= 5nm" },
    .{ .kind = .notch, .rule = "notch(met1) >= 5nm" },
    .{ .kind = .min_edge_length, .rule = "edge_length(met1) >= 5nm" },
    .{ .kind = .min_spacing, .rule = "space(met1) >= 5nm" },
    .{ .kind = .min_spacing_diff, .rule = "space(met1, met2) >= 5nm" },
    .{ .kind = .net_spacing, .rule = "space(met1; nets: different) >= 5nm" },
    .{ .kind = .min_area, .rule = "area(met1) >= 5nm2" },
    .{ .kind = .min_enclosed_area, .rule = "hole_area(met1) >= 5nm2" },
    .{ .kind = .min_enclosure, .rule = "enclosure(met1, met2) >= 5nm" },
    .{ .kind = .noncoincident_enclosure, .rule = "enclosure(met1, met2, noncoincident) >= 5nm" },
    .{ .kind = .forbidden, .rule = "forbidden(met1)" },
    .{ .kind = .must_contain, .rule = "contains(met2, met1) >= 1" },
    .{ .kind = .must_be_inside, .rule = "inside(met1, met2)" },
    .{ .kind = .off_grid, .rule = "off_grid(met1; pitch: 1nm)" },
    .{ .kind = .angle, .rule = "angle(met1; allowed: [0deg, 90deg])" },
    .{ .kind = .min_interior_angle, .rule = "interior_angle(met1) >= 45deg" },
    .{ .kind = .polygon_validity, .rule = "valid(met1)" },
    .{ .kind = .origin, .rule = "origin(met1)" },
    .{ .kind = .redundant_via, .rule = "redundant_via(met1; within: 100nm) >= 2" },
    .{ .kind = .via_array_spacing, .rule = "via_array_space(met1; array: 3) >= 5nm" },
    .{ .kind = .edge_min_length, .rule = "length(e) >= 5nm" },
    .{ .kind = .edge_enclosure_round, .rule = "enclosure(e, met2, round) >= 5nm" },
    .{ .kind = .diag_width, .rule = "diag_width(met1) >= 5nm" },
    .{ .kind = .diag_spacing, .rule = "diag_space(met1) >= 5nm" },
    .{ .kind = .diag_min_edge_length, .rule = "diag_edge_length(met1) >= 5nm" },
    .{ .kind = .pad_shape, .rule = "pad_shape(met1; circle: true)" },
    .{ .kind = .max_cut_spacing, .rule = "max_space(met1) <= 2um" },
    .{ .kind = .cut_spacing, .rule = "adjacent_space(met1; cuts: 3, within: 120nm) >= 5nm" },
    .{ .kind = .metal_width_via, .rule = "via_map(met1, met2, region;\n    below_min: 10nm, below_max: 199nm, above_min: 10nm, above_max: 199nm,\n    cut: 10nm x 10nm)" },
    .{ .kind = .cut_size, .rule = "size(met1) == 10nm x 10nm" },
    .{ .kind = .wide_dependent_spacing, .rule = "wide_space(met1; width: 4nm) >= 5nm" },
    .{ .kind = .attached_wide_spacing, .rule = "wide_space(met1; width: 4nm, attached: 2nm) >= 5nm" },
    .{ .kind = .asymmetric_enclosure, .rule = "enclosure(met1, met2, opposite) >= 5nm" },
    .{ .kind = .adjacent_enclosure, .rule = "enclosure(met1, met2, adjacent) >= 5nm" },
    .{ .kind = .gate_corner, .rule = "bend(met1, met2)" },
    .{ .kind = .overlap, .rule = "overlap(met1, met2) >= 5nm" },
    .{ .kind = .edge_spacing, .rule = "space(e) >= 5nm" },
    .{ .kind = .edge_enclosure, .rule = "enclosure(e, met2) >= 5nm" },
    .{ .kind = .edge_enclosure_euclidean, .rule = "enclosure(e, met2, euclidean) >= 5nm" },
    .{ .kind = .enclosure_euclidean, .rule = "enclosure(met1, met2, euclidean) >= 5nm" },
    .{ .kind = .separation_euclidean, .rule = "space(met1, met2, euclidean) >= 5nm" },
    .{ .kind = .edge_width, .rule = "width(e) >= 5nm" },
    .{ .kind = .edge_facing_space, .rule = "facing_space(e) >= 5nm" },
    .{ .kind = .max_width, .rule = "width(met1) <= 50nm" },
    .{ .kind = .count, .rule = "count(met1) <= 4" },
    .{ .kind = .aspect_ratio, .rule = "aspect_ratio(met1) <= 3" },
    .{ .kind = .prl_spacing, .rule = "prl_space(met1; prl: 1um) >= 5nm" },
    .{ .kind = .max_enclosure, .rule = "enclosure(met1, met2) <= 50nm" },
};

/// A bar along (4, 3), 50 by 10, inside a 3-4-5 host on met2 (every edge
/// at a slant), and the same layout turned by 45 degrees' octilinear twin:
/// a diamond in an octagon.
const slanted = [_]Ring{
    .{ .layer = "met1", .points = &.{ .{ 0, 0 }, .{ 40, 30 }, .{ 34, 38 }, .{ -6, 8 } } },
    .{ .layer = "met2", .points = &.{ .{ 6, -8 }, .{ 54, 28 }, .{ 36, 52 }, .{ -12, 16 } } },
};
const octilinear = [_]Ring{
    .{ .layer = "met1", .points = &.{ .{ 50, 40 }, .{ 60, 50 }, .{ 50, 60 }, .{ 40, 50 } } },
    .{ .layer = "met2", .points = &.{ .{ 30, 0 }, .{ 70, 0 }, .{ 100, 30 }, .{ 100, 70 }, .{ 70, 100 }, .{ 30, 100 }, .{ 0, 70 }, .{ 0, 30 } } },
};

// ---- private ----

fn outcomeOf(case: Case, layout: []const Ring) !Outcome {
    var text: [512]u8 = undefined;
    const rules = try std.fmt.bufPrint(&text, "layer e = met1.edges()\nconnect conductors [met1]\nrule r {s}", .{case.rule});
    var found = try oct.runOn(rules, layout);
    defer found.deinit();
    return found.outcome("r");
}

test "every kind runs or refuses slanted layers as its reach says" {
    // DRC-116, D02.
    // Oracle: the table against the engine: each rule run end to end on
    // two hand-built layouts, one of 3-4-5 slants and one of 45-degree
    // edges; `refused` is the outcome a kind past its reach must give, and
    // any other outcome (ran, or skipped for a design with no such
    // feature) means the kernel read the layer.
    for (cases) |case| {
        const on_slant = try outcomeOf(case, &slanted);
        const on_45 = try outcomeOf(case, &octilinear);
        const want_slant = reach(case.kind) == .any or reach(case.kind) == .boxes;
        const want_45 = reach(case.kind) != .rectilinear;
        if ((on_slant != .refused) != want_slant or (on_45 != .refused) != want_45) {
            std.debug.print("{t}: reach {t}, 3-4-5 {any}, 45 degrees {any}\n", .{ case.kind, reach(case.kind), on_slant, on_45 });
            return error.TestUnexpectedResult;
        }
    }
}

test "every kind with more than rectilinear reach is run here" {
    // D02.
    // Oracle: the name lists compared: the kinds the table gives a reach
    // past rectilinear, and the kinds `cases` runs.
    var listed: std.EnumSet(Kind) = .empty;
    for (cases) |case| listed.insert(case.kind);
    for (std.enums.values(Kind)) |k| {
        if (reach(k) == .rectilinear or listed.contains(k)) continue;
        std.debug.print("{t} reads past rectilinear but no case runs it\n", .{k});
        return error.TestUnexpectedResult;
    }
}
