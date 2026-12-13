//! The device-stress kinds' row builders (catalog ERC-F4, report E10):
//! `hot_carrier_stress` and `safe_operating_area`. In: one deck row
//! (`Ctx`). Out: its columns pushed onto its kind's table (stress.zig),
//! parameters in the kind's reading order; `validate/window.zig` holds the
//! values.
//!
//! Contents:
//! - `pub fn hotCarrierStress(c: Ctx) Error!void`, `pub fn safeOperatingArea(c: Ctx) Error!void`

const std = @import("std");
const assert = std.debug.assert;
const Error = @import("../drc/params.zig").Error;
const compile = @import("compile.zig");
const Ctx = compile.Ctx;
const pushCsr = compile.pushCsr;
const stress = @import("stress.zig");
const Channel = stress.Channel;

pub fn hotCarrierStress(c: Ctx) Error!void {
    _ = try c.row.layers(0);
    const models = try c.row.models("model");
    const channel = try channelOf(c);
    const max_vds = try c.row.number("max_vds");
    const min_vgs = try c.row.number("min_vgs");
    const t = &c.rs.tables.hot_carrier_stress;
    try c.row.head(c.gpa, &t.head);
    try pushCsr(c.gpa, &t.model_start, &t.model, models);
    try t.channel.append(c.gpa, channel);
    try t.max_vds.append(c.gpa, .{ .raw = max_vds });
    try t.min_vgs.append(c.gpa, .{ .raw = min_vgs });
    assert(t.min_vgs.items.len == t.head.len());
}

pub fn safeOperatingArea(c: Ctx) Error!void {
    _ = try c.row.layers(0);
    const models = try c.row.models("model");
    const channel = try channelOf(c);
    const vgs = try c.row.numbers("vgs");
    const vds = try c.row.numbers("vds");
    if (vgs.len == 0) return c.row.missing("vgs");
    if (vds.len == 0) return c.row.missing("vds");
    if (vgs.len != vds.len) return c.row.badTable("a safe operating area needs one vds per vgs");
    const t = &c.rs.tables.safe_operating_area;
    try c.row.head(c.gpa, &t.head);
    try pushCsr(c.gpa, &t.model_start, &t.model, models);
    try t.channel.append(c.gpa, channel);
    try pushCsr(c.gpa, &t.knot_start, &t.vgs, vgs);
    try t.vds.appendSlice(c.gpa, vds);
    assert(t.knot_start.items.len == t.head.len() + 1);
}

// ---- private ----

/// The row's `channel` word: its index in `n`, `p`.
fn channelOf(c: Ctx) Error!Channel {
    const k = try c.row.count("channel");
    assert(k < 2);
    return @fromBackingInt(@intCast(k));
}
