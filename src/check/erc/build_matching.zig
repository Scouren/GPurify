//! The matching kinds' row builders (catalog ERC-H2): `matching`,
//! `matching_current`, `matching_dummies`, `matching_surroundings`,
//! `matching_well`, `matching_symmetry`, `matching_alignment`,
//! `matching_cluster` and `matching_mismatch`, every row's first layer the
//! group marker. In: one deck row (`Ctx`). Out: its columns pushed onto its
//! kind's table.
//!
//! Contents:
//! - `pub fn matching(c: Ctx) Error!void`, `current`, `dummies`, `surroundings`, `well`, `symmetry`, `alignment`,
//!   `cluster`, `mismatch`

const std = @import("std");
const Error = @import("../drc/params.zig").Error;
const compile = @import("compile.zig");
const Ctx = compile.Ctx;
const pushCsr = compile.pushCsr;
const tables = @import("matching/root.zig").tables;

pub fn matching(c: Ctx) Error!void {
    const layers = try c.row.layers(1);
    const tolerance = try c.row.length("tolerance");
    const t = &c.rs.tables.matching;
    try c.row.head(c.gpa, &t.head);
    try t.group.append(c.gpa, layers[0]);
    try t.tolerance.append(c.gpa, tolerance);
}

pub fn current(c: Ctx) Error!void {
    const layers = try c.row.layers(1);
    const balanced = try c.row.flagOr("balanced", false);
    const t = &c.rs.tables.matching_current;
    try c.row.head(c.gpa, &t.head);
    try t.group.append(c.gpa, layers[0]);
    try t.balanced.append(c.gpa, balanced);
}

pub fn dummies(c: Ctx) Error!void {
    const layers = try c.row.layers(1);
    const within = try c.row.length("within");
    const ties = try c.row.r.list(.model, "tie");
    const t = &c.rs.tables.matching_dummies;
    try c.row.head(c.gpa, &t.head);
    try t.group.append(c.gpa, layers[0]);
    try t.within.append(c.gpa, within);
    try pushCsr(c.gpa, &t.tie_start, &t.tie, ties);
}

pub fn surroundings(c: Ctx) Error!void {
    const layers = try c.row.layersFrom(2);
    const window = try c.row.length("window");
    const mirror = try c.row.flagOr("mirror", false);
    const t = &c.rs.tables.matching_surroundings;
    try c.row.head(c.gpa, &t.head);
    try t.group.append(c.gpa, layers[0]);
    try pushCsr(c.gpa, &t.layer_start, &t.layer, layers[1..]);
    try t.window.append(c.gpa, window);
    try t.mirror.append(c.gpa, mirror);
}

pub fn well(c: Ctx) Error!void {
    const layers = try c.row.layers(3);
    const tolerance = try c.row.length("tolerance");
    const max = try c.row.length("max");
    const t = &c.rs.tables.matching_well;
    try c.row.head(c.gpa, &t.head);
    try t.group.append(c.gpa, layers[0]);
    try t.od.append(c.gpa, layers[1]);
    try t.well.append(c.gpa, layers[2]);
    try t.tolerance.append(c.gpa, tolerance);
    try t.max.append(c.gpa, max);
}

pub fn symmetry(c: Ctx) Error!void {
    const layers = try c.row.layers(1);
    const at = try c.row.count("axis");
    const axis = std.enums.fromInt(tables.Axis, at) orelse return c.row.wrong("axis");
    const tolerance = try c.row.length("tolerance");
    const t = &c.rs.tables.matching_symmetry;
    try c.row.head(c.gpa, &t.head);
    try t.group.append(c.gpa, layers[0]);
    try t.axis.append(c.gpa, axis);
    try t.tolerance.append(c.gpa, tolerance);
}

pub fn alignment(c: Ctx) Error!void {
    const layers = try c.row.layers(1);
    const tolerance = try c.row.length("tolerance");
    const t = &c.rs.tables.matching_alignment;
    try c.row.head(c.gpa, &t.head);
    try t.group.append(c.gpa, layers[0]);
    try t.tolerance.append(c.gpa, tolerance);
}

pub fn cluster(c: Ctx) Error!void {
    const layers = try c.row.layers(1);
    const radius = try c.row.length("radius");
    const t = &c.rs.tables.matching_cluster;
    try c.row.head(c.gpa, &t.head);
    try t.group.append(c.gpa, layers[0]);
    try t.radius.append(c.gpa, radius);
}

/// `max_sigma_vt` in mV and `max_sigma_beta` a fraction, each optional;
/// `validate` refuses a row stating neither.
pub fn mismatch(c: Ctx) Error!void {
    const layers = try c.row.layers(1);
    const max_vt = try c.row.optNumber("max_sigma_vt");
    const max_beta = try c.row.optNumber("max_sigma_beta");
    const t = &c.rs.tables.matching_mismatch;
    try c.row.head(c.gpa, &t.head);
    try t.group.append(c.gpa, layers[0]);
    try t.max_sigma_vt_mv.append(c.gpa, max_vt);
    try t.max_sigma_beta.append(c.gpa, max_beta);
}
