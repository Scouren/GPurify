//! What a comparison's verdict and rows do not say by themselves. In: both
//! graphs as the comparison was given them, and where it gave up: looking
//! for what still corresponds, or trying look-alikes against each other.
//! Out: note lines for the reports. With no
//! device on either side nothing tells two nets apart but their names, so a
//! match says little and a mismatch does not say which name is missing.
//!
//! Contents:
//! - `pub fn notesOf(arena: Allocator, strings: *const StrTable, layout: *const lvs.Graph, reference: *const lvs.Graph, traced: *const lvs.Traced) Allocator.Error![]const []const u8`
//! - `pub const spread_note: []const u8`, `pub const unproven_note: []const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const StrTable = @import("geom").StrTable;
const lvs = @import("check").lvs;

/// `lvs.Traced.spread` in words.
pub const spread_note = std.fmt.comptimePrint("the unpaired devices and nets were gone through {d} times without an end, so the rows are those of the whole comparison and may lie far from the error", .{lvs.locate.max_sweeps});

/// `lvs.Traced.unproven` in words.
pub const unproven_note = "devices or nets that look alike were paired by trial, and not in every way, so the mismatch is not proven; a net name the layout and the reference share tells such devices apart";

/// `unproven_note` and `spread_note` when `traced` says so, then each model
/// whose body pins were not compared, by name. With no device on either
/// side, that the ports alone were compared, and the reference's named ports
/// no net of the layout carries a label for, in the subcircuit's order.
pub fn notesOf(arena: Allocator, strings: *const StrTable, layout: *const lvs.Graph, reference: *const lvs.Graph, traced: *const lvs.Traced) Allocator.Error![]const []const u8 {
    var notes: std.ArrayList([]const u8) = .empty;
    if (traced.unproven) try notes.append(arena, unproven_note);
    if (traced.spread) try notes.append(arena, spread_note);
    const bodiless = try arena.dupe(lvs.Bodiless, traced.bodiless.items);
    std.mem.sortUnstable(lvs.Bodiless, bodiless, strings, struct {
        fn less(names: *const StrTable, a: lvs.Bodiless, b: lvs.Bodiless) bool {
            return std.mem.lessThan(u8, names.resolve(a.model), names.resolve(b.model));
        }
    }.less);
    for (bodiless) |b| {
        const pins = if (b.devices == 1) "device's body pin is" else "devices' body pins are";
        try notes.append(arena, try std.fmt.allocPrint(arena, "{s}: the deck extracts no body, so {d} {s} not compared", .{ strings.resolve(b.model), b.devices, pins }));
    }
    if (layout.deviceCount() != 0 or reference.deviceCount() != 0) return notes.items;
    try notes.append(arena, "neither the layout nor the reference has a device to compare, so nothing but the ports was compared");
    var missing: std.ArrayList(u8) = .empty;
    for (reference.port_net.items) |port| {
        const name = strings.resolve(reference.net_name.items[port] orelse continue);
        // A SPICE name reads the same in either case.
        const labelled = for (layout.net_name.items) |label| {
            if (label) |l| if (std.ascii.eqlIgnoreCase(strings.resolve(l), name)) break true;
        } else false;
        if (!labelled) try missing.print(arena, "{s}{s}", .{ if (missing.items.len == 0) "" else ", ", name });
    }
    if (missing.items.len != 0) try notes.append(arena, try std.fmt.allocPrint(arena, "no net of the layout is labelled as these reference ports: {s}", .{missing.items}));
    assert(notes.items.len <= 4 + bodiless.len);
    return notes.items;
}
