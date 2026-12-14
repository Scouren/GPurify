//! Whether a simulated row holds values its kind can (catalog ERC-H5,
//! report E08): every limit, the leakage resistance and the time finite and
//! positive, a start voltage finite, a model named. In: one row of a
//! `SimDcPathTable`, `SimFloatingGateTable` or `SimOperatingTable`. Out:
//! nothing, or the first failing value as a named error.
//!
//! Contents:
//! - `pub fn simDcPath(c: Check, t: *const SimDcPathTable, r: u32) Error!void`
//! - `pub fn simFloatingGate(c: Check, t: *const SimFloatingGateTable, r: u32) Error!void`
//! - `pub fn simOperating(c: Check, t: *const SimOperatingTable, r: u32) Error!void`

const std = @import("std");
const assert = std.debug.assert;
const Error = @import("../../drc/params.zig").Error;
const more = @import("more.zig");
const Check = more.Check;
const tables = @import("../sim/tables.zig");

pub fn simDcPath(c: Check, t: *const tables.SimDcPathTable, r: u32) Error!void {
    assert(r < t.head.len());
    assert(t.shunt.items.len == t.head.len());
    try c.positive("max_current", t.max_current.items[r].raw);
    try c.positive("shunt", t.shunt.items[r].raw);
}

pub fn simFloatingGate(c: Check, t: *const tables.SimFloatingGateTable, r: u32) Error!void {
    assert(r < t.head.len());
    assert(t.shunt.items.len == t.head.len());
    try c.finite("start", t.start.items[r].raw);
    try c.positive("time", t.time_ns.items[r]);
    try c.positive("max_drift", t.max_drift.items[r].raw);
    try c.positive("shunt", t.shunt.items[r].raw);
}

pub fn simOperating(c: Check, t: *const tables.SimOperatingTable, r: u32) Error!void {
    assert(r < t.head.len());
    assert(t.model_start.items.len == t.head.len() + 1);
    if (more.empty(t.model_start.items, r)) return c.missing("model");
    if (t.max_vgs.items[r]) |v| try c.positive("max_vgs", v.raw);
    if (t.max_vds.items[r]) |v| try c.positive("max_vds", v.raw);
    try c.positive("shunt", t.shunt.items[r].raw);
}
