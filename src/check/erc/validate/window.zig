//! Whether a device-stress or ESD-window row holds values its kind can
//! (catalog ERC-F4, report E10; ERC-C8, report E12): a model named,
//! `max_vds` finite and positive, `min_vgs` finite; a safe operating
//! area's gate-source voltages finite and rising strictly, its drain-source
//! limits finite and positive; an ESD window's clamp named, its current and
//! clamp resistance positive, every holding, trigger and failure voltage
//! positive and each trigger at least its holding; a bump P2P row naming a
//! net, its current positive and at least one limit, each positive; an
//! ESD transient's voltage positive, a clamp named, each clamp's holding
//! voltage zero or more and its trigger at least that, its on resistance,
//! failure current and thermal values positive, every failure voltage and
//! CDM value positive, the inductances zero or more. In: one row of a
//! `HotCarrierStressTable`, `SafeOperatingAreaTable`, `EsdWindowTable`,
//! `EsdBumpP2pTable` or `EsdTransientTable`.
//! Out: nothing, or the first failing value as a named error.
//!
//! Contents:
//! - `pub fn hotCarrierStress(c: Check, t: *const HotCarrierStressTable, r: u32) Error!void`
//! - `pub fn safeOperatingArea(c: Check, t: *const SafeOperatingAreaTable, r: u32) Error!void`
//! - `pub fn esdWindow(c: Check, t: *const EsdWindowTable, r: u32) Error!void`
//! - `pub fn esdBumpP2p(c: Check, t: *const EsdBumpP2pTable, r: u32) Error!void`
//! - `pub fn esdTransient(c: Check, t: *const EsdTransientTable, r: u32) Error!void`

const std = @import("std");
const assert = std.debug.assert;
const Error = @import("../../drc/params.zig").Error;
const more = @import("more.zig");
const Check = more.Check;
const stress = @import("../stress.zig");
const HotCarrierStressTable = stress.HotCarrierStressTable;
const SafeOperatingAreaTable = stress.SafeOperatingAreaTable;
const EsdWindowTable = @import("../esd/window.zig").EsdWindowTable;
const EsdBumpP2pTable = @import("../esd/bumps.zig").EsdBumpP2pTable;
const EsdTransientTable = @import("../esd/transient/root.zig").EsdTransientTable;

pub fn hotCarrierStress(c: Check, t: *const HotCarrierStressTable, r: u32) Error!void {
    assert(r < t.head.len());
    assert(t.max_vds.items.len == t.head.len());
    if (more.empty(t.model_start.items, r)) return c.missing("model");
    try c.positive("max_vds", t.max_vds.items[r].raw);
    try c.finite("min_vgs", t.min_vgs.items[r].raw);
}

pub fn safeOperatingArea(c: Check, t: *const SafeOperatingAreaTable, r: u32) Error!void {
    assert(r < t.head.len());
    assert(t.vgs.items.len == t.vds.items.len);
    if (more.empty(t.model_start.items, r)) return c.missing("model");
    const vgs = more.span(t.vgs.items, t.knot_start.items, r);
    const vds = more.span(t.vds.items, t.knot_start.items, r);
    if (vgs.len == 0) return c.missing("vgs");
    for (vgs) |v| try c.finite("vgs", v);
    for (vds) |v| try c.positive("vds", v);
    for (vgs[0 .. vgs.len - 1], vgs[1..]) |a, b| if (!(a < b)) return c.badTable("a safe operating area's vgs rise strictly");
}

pub fn esdWindow(c: Check, t: *const EsdWindowTable, r: u32) Error!void {
    assert(r < t.head.len());
    assert(t.holding.items.len == t.trigger.items.len);
    if (more.empty(t.clamp_start.items, r)) return c.missing("clamp");
    try c.positive("current", t.current.items[r].raw);
    try c.positive("clamp_resistance", t.clamp_resistance.items[r].raw);
    for (more.span(t.holding.items, t.value_start.items, r)) |v| try c.positive("holding", v.raw);
    for (more.span(t.trigger.items, t.value_start.items, r)) |v| try c.positive("trigger", v.raw);
    for (more.span(t.failure.items, t.protected_start.items, r)) |v| try c.positive("failure", v.raw);
    const holding = more.span(t.holding.items, t.value_start.items, r);
    const trigger = more.span(t.trigger.items, t.value_start.items, r);
    for (holding, trigger) |h, v| if (v.raw < h.raw) return c.badTable("an ESD window's trigger voltage is at least its holding voltage");
}

pub fn esdBumpP2p(c: Check, t: *const EsdBumpP2pTable, r: u32) Error!void {
    assert(r < t.head.len());
    assert(t.net_start.items.len == t.head.len() + 1);
    if (more.empty(t.net_start.items, r)) return c.missing("net");
    try c.positive("current", t.current.items[r].raw);
    const limits = [_]struct { []const u8, ?f64 }{
        .{ "max_resistance", if (t.max_resistance.items[r]) |v| v.raw else null },
        .{ "max_density", if (t.max_density.items[r]) |v| v.raw else null },
        .{ "max_current_per_cut", if (t.max_current_per_cut.items[r]) |v| v.raw else null },
    };
    var bounded = false;
    for (limits) |l| if (l[1]) |v| {
        try c.positive(l[0], v);
        bounded = true;
    };
    // A row bounding nothing would report clean forever.
    if (!bounded) return c.missing("max_resistance");
}

pub fn esdTransient(c: Check, t: *const EsdTransientTable, r: u32) Error!void {
    assert(r < t.head.len());
    assert(t.clamp_start.items.len == t.head.len() + 1);
    try c.positive("voltage", t.voltage.items[r].raw);
    if (more.empty(t.clamp_start.items, r)) return c.missing("clamp");
    const from = t.clamp_start.items[r];
    const to = t.clamp_start.items[r + 1];
    for (from..to) |k| {
        try c.notNegative("holding", t.holding.items[k].raw);
        try c.finite("trigger", t.trigger.items[k].raw);
        if (t.trigger.items[k].raw < t.holding.items[k].raw) return c.badTable("an ESD transient's trigger voltage is at least its holding voltage");
        try c.positive("on_resistance", t.on_resistance.items[k].raw);
        try c.positive("failure_current", t.failure_current.items[k].raw);
        try c.notNegative("thermal_resistance", t.thermal_resistance.items[k]);
        try c.notNegative("heat_capacity", t.heat_capacity.items[k]);
        if ((t.thermal_resistance.items[k] == 0) != (t.heat_capacity.items[k] == 0)) try c.positive("heat_capacity", 0);
    }
    if (t.max_temperature_rise.items[r]) |v| try c.positive("max_temperature_rise", v);
    for (more.span(t.failure.items, t.protected_start.items, r)) |f| try c.positive("failure", f.raw);
    try c.notNegative("bus_inductance", t.bus_inductance.items[r]);
    try c.notNegative("package_inductance", t.package_inductance.items[r]);
    if (t.pulse.items[r] == .cdm) {
        try c.positive("body_capacitance", t.body_capacitance.items[r]);
        try c.positive("discharge_resistance", (t.discharge_resistance.items[r] orelse return c.missing("discharge_resistance")).raw);
    }
}
