//! Latch-up beyond tap distance (report E19, catalog ERC-D5 and ERC-D6):
//! a pad's off-chip over- and undershoot as an injector (injector.zig),
//! victims reported on their part in reach (partial.zig), pockets at
//! different voltages apart or double-ringed (pocket.zig), the lateral
//! injection model's margin against a resistor ladder (margin.zig) and
//! ngspice (margin_ngspice.zig, with `-Dngspice-tests`), and the ESDA and
//! foundry latch-up checks mapped name by name (esda_map.zig).
//!
//! Contents (the run the files share):
//! - `pub const Marked = struct`, `pub fn runMarked(arena: Allocator, f: *const Fixture) ![]const Marked`

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const report = check.report;
const Measurement = report.Measurement;
const erc = check.erc;
const fixture = @import("../fixture.zig");
const Fixture = fixture.Fixture;
const gpa = testing.allocator;

/// One finding of a run with what its marker and properties say: its box
/// (`xlo, ylo, xhi, yhi`, nm) and its one property's name and value.
pub const Marked = struct { id: []const u8, measured: Measurement, limit: Measurement, at: [2]i64, box: ?[4]i64, prop: []const u8, area: ?Measurement };

/// Runs a fixture's ERC rows as `fixture.run` does and keeps each
/// finding's marker box and property, in the run's order.
pub fn runMarked(arena: Allocator, f: *const Fixture) ![]const Marked {
    var b: fixture.Built = .{};
    defer b.deinit();
    try fixture.build(arena, f, &b);
    var out: report.Violations = .{};
    defer out.deinit(gpa);
    var runs: std.ArrayList(report.RuleRun) = .empty;
    defer runs.deinit(gpa);
    const die: geom.Bbox = .{ .xlo = -1_000_000_000, .ylo = -1_000_000_000, .xhi = 1_000_000_000, .yhi = 1_000_000_000 };
    try erc.check(gpa, &b.cd.erc, .{
        .design = b.design(),
        .ports = &b.ports,
        .intent = if (b.intent) |*i| i else null,
        .process = b.process(),
        .die = die,
        .temperature = null,
        .strings = &b.strings,
        .currents = null,
    }, &out, &runs);
    const found = try arena.alloc(Marked, out.len());
    for (found, 0..) |*fd, i| {
        const v = out.get(@intCast(i));
        const box: ?[4]i64 = if (out.markerOf(@intCast(i))) |m| .{ m.points[0].x, m.points[0].y, m.points[1].x, m.points[1].y } else null;
        var prop: []const u8 = "";
        var area: ?Measurement = null;
        for (out.prop_row.items, out.props.items) |r, p| if (r == i) {
            prop = try arena.dupe(u8, b.strings.resolve(p.name));
            area = p.value;
        };
        fd.* = .{ .id = try arena.dupe(u8, b.strings.resolve(v.rule)), .measured = v.measured, .limit = v.limit, .at = .{ v.at.x, v.at.y }, .box = box, .prop = prop, .area = area };
    }
    return found;
}

// ---- tests ----

test {
    _ = @import("injector.zig");
    _ = @import("partial.zig");
    _ = @import("pocket.zig");
    _ = @import("margin.zig");
    _ = @import("esda_map.zig");
    if (@import("paths").ngspice_tests) _ = @import("margin_ngspice.zig");
}
