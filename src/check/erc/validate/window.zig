//! Whether a device-stress row holds values its kind can (catalog ERC-F4,
//! report E10): a model named, `max_vds` finite and positive, `min_vgs`
//! finite; a safe operating area's gate-source voltages finite and rising
//! strictly, its drain-source limits finite and positive. In: one row of
//! a `HotCarrierStressTable` or a `SafeOperatingAreaTable`. Out: nothing,
//! or the first failing value as a named error.
//!
//! Contents:
//! - `pub fn hotCarrierStress(c: Check, t: *const HotCarrierStressTable, r: u32) Error!void`
//! - `pub fn safeOperatingArea(c: Check, t: *const SafeOperatingAreaTable, r: u32) Error!void`

const std = @import("std");
const assert = std.debug.assert;
const Error = @import("../../drc/params.zig").Error;
const more = @import("more.zig");
const Check = more.Check;
const stress = @import("../stress.zig");
const HotCarrierStressTable = stress.HotCarrierStressTable;
const SafeOperatingAreaTable = stress.SafeOperatingAreaTable;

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
