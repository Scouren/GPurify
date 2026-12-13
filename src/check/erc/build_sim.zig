//! The simulated kinds' row builders (catalog ERC-H5, report E08):
//! `sim_dc_path`, `sim_floating_gate` and `sim_operating`. In: one deck row
//! (`Ctx`). Out: its columns pushed onto its kind's table (sim/tables.zig),
//! parameters in the kind's reading order; `validate/sim.zig` holds the
//! values.
//!
//! Contents:
//! - `pub fn simDcPath(c: Ctx) Error!void`, `pub fn simFloatingGate(c: Ctx) Error!void`, `pub fn simOperating(c: Ctx) Error!void`

const std = @import("std");
const assert = std.debug.assert;
const Error = @import("../drc/params.zig").Error;
const compile = @import("compile.zig");
const Ctx = compile.Ctx;
const pushCsr = compile.pushCsr;

pub fn simDcPath(c: Ctx) Error!void {
    _ = try c.row.layers(0);
    const max_current = try c.row.number("max_current");
    const shunt = try c.row.number("shunt");
    const t = &c.rs.tables.sim_dc_path;
    try c.row.head(c.gpa, &t.head);
    try t.max_current.append(c.gpa, .{ .raw = max_current });
    try t.shunt.append(c.gpa, .{ .raw = shunt });
    assert(t.shunt.items.len == t.head.len());
}

pub fn simFloatingGate(c: Ctx) Error!void {
    _ = try c.row.layers(0);
    const start = try c.row.number("start");
    const time_ns = try c.row.number("time");
    const max_drift = try c.row.number("max_drift");
    const shunt = try c.row.number("shunt");
    const t = &c.rs.tables.sim_floating_gate;
    try c.row.head(c.gpa, &t.head);
    try t.start.append(c.gpa, .{ .raw = start });
    try t.time_ns.append(c.gpa, time_ns);
    try t.max_drift.append(c.gpa, .{ .raw = max_drift });
    try t.shunt.append(c.gpa, .{ .raw = shunt });
    assert(t.shunt.items.len == t.head.len());
}

pub fn simOperating(c: Ctx) Error!void {
    _ = try c.row.layers(0);
    const models = try c.row.models("model");
    const max_vgs = try c.row.optNumber("max_vgs");
    const max_vds = try c.row.optNumber("max_vds");
    const shunt = try c.row.number("shunt");
    if (max_vgs == null and max_vds == null) return c.row.missing("max_vgs");
    const t = &c.rs.tables.sim_operating;
    try c.row.head(c.gpa, &t.head);
    try pushCsr(c.gpa, &t.model_start, &t.model, models);
    try t.max_vgs.append(c.gpa, if (max_vgs) |v| .{ .raw = v } else null);
    try t.max_vds.append(c.gpa, if (max_vds) |v| .{ .raw = v } else null);
    try t.shunt.append(c.gpa, .{ .raw = shunt });
    assert(t.model_start.items.len == t.head.len() + 1);
}
