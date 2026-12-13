//! The device-stress and ESD-window kinds' row builders (catalog ERC-F4,
//! report E10; ERC-C8, report E12; ERC-C7, report E15):
//! `hot_carrier_stress`, `safe_operating_area`, `esd_window` and
//! `esd_bump_p2p`. In: one deck row (`Ctx`). Out: its columns pushed onto
//! its kind's table (stress.zig, esd/window.zig, esd/bumps.zig), parameters
//! in the kind's reading order; `validate/window.zig` holds the values.
//!
//! Contents:
//! - `pub fn hotCarrierStress(c: Ctx) Error!void`, `pub fn safeOperatingArea(c: Ctx) Error!void`, `pub fn esdWindow(c: Ctx) Error!void`,
//!   `pub fn esdBumpP2p(c: Ctx) Error!void`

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

pub fn esdWindow(c: Ctx) Error!void {
    const layers = try c.row.layers(1);
    const clamps = try c.row.models("clamp");
    const current = try c.row.number("current");
    const clamp_resistance = try c.row.number("clamp_resistance");
    const holding = try c.row.numbers("holding");
    const trigger = try c.row.numbers("trigger");
    const protected = try c.row.models("protected");
    const failure = try c.row.numbers("failure");
    if (holding.len != trigger.len) return c.row.badTable("an ESD window states a holding and a trigger voltage per clamp, or neither");
    if (holding.len != 0 and holding.len != clamps.len) return c.row.badTable("an ESD window states one holding voltage per clamp model");
    if (protected.len != failure.len) return c.row.badTable("an ESD window states one failure voltage per protected model");
    if ((holding.len == 0) != (failure.len == 0)) return c.row.badTable("an ESD window states its clamps' voltages and its protected devices' failure voltages together");
    const t = &c.rs.tables.esd_window;
    const gpa = c.gpa;
    try c.row.head(gpa, &t.head);
    try t.pad.append(gpa, layers[0]);
    try pushCsr(gpa, &t.clamp_start, &t.clamp, clamps);
    if (t.value_start.items.len == 0) try t.value_start.append(gpa, 0);
    for (holding, trigger) |h, v| {
        try t.holding.append(gpa, .{ .raw = h });
        try t.trigger.append(gpa, .{ .raw = v });
    }
    try t.value_start.append(gpa, @intCast(t.holding.items.len));
    try t.current.append(gpa, .{ .raw = current });
    try t.clamp_resistance.append(gpa, .{ .raw = clamp_resistance });
    try pushCsr(gpa, &t.protected_start, &t.protected, protected);
    for (failure) |f| try t.failure.append(gpa, .{ .raw = f });
    assert(t.value_start.items.len == t.head.len() + 1 and t.failure.items.len == t.protected.items.len);
}

pub fn esdBumpP2p(c: Ctx) Error!void {
    const layers = try c.row.layers(1);
    const nets = try c.row.models("net");
    const current = try c.row.number("current");
    const max_resistance = try c.row.optNumber("max_resistance");
    const max_density = try c.row.optNumber("max_density");
    const per_cut = try c.row.optNumber("max_current_per_cut");
    const t = &c.rs.tables.esd_bump_p2p;
    const gpa = c.gpa;
    try c.row.head(gpa, &t.head);
    try t.bump.append(gpa, layers[0]);
    try pushCsr(gpa, &t.net_start, &t.net, nets);
    try t.current.append(gpa, .{ .raw = current });
    try t.max_resistance.append(gpa, if (max_resistance) |v| .{ .raw = v } else null);
    try t.max_density.append(gpa, if (max_density) |v| .{ .raw = v } else null);
    try t.max_current_per_cut.append(gpa, if (per_cut) |v| .{ .raw = v } else null);
    assert(t.net_start.items.len == t.head.len() + 1);
}

// ---- private ----

/// The row's `channel` word: its index in `n`, `p`.
fn channelOf(c: Ctx) Error!Channel {
    const k = try c.row.count("channel");
    assert(k < 2);
    return @fromBackingInt(@intCast(k));
}
