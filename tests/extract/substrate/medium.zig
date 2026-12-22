//! The substrate solve's medium (catalog PEX-013, report P30): contact
//! films, held volumes, doped and insulating regions, against Ohm's law, a
//! conformal map and the layered engine they must reduce to.
//!
//! Contents: `Volume`, `Film`, `Region`, `one`, `Case`; helpers
//! `solveCase`, `inside`; then the tests.

const std = @import("std");
const testing = std.testing;
const paths = @import("paths");
const extract = @import("extract");
const substrate = extract.substrate;
const gpa = testing.allocator;
const Rect = @import("root.zig").Rect;
const ohm_cm = @import("root.zig").ohm_cm;

/// A port held through its rectangle's top-face nodes down to `depth` µm
/// (0: the face alone, an ideal contact).
const Volume = struct { rect: Rect, depth: f64 = 0.0 };

/// A contact film over `rect` into `port`, `g` S/µm².
const Film = struct { rect: Rect, port: u32, g: f64 };

/// Under `rect` (by cell middles), one column of overrides, the first
/// below a cell's middle winning.
const Region = struct { rect: Rect, stack: []const substrate.Override };

/// A solve: the held ports first, film-only ports numbered after them.
const Case = struct {
    profile: substrate.Profile,
    domain: Rect,
    held: []const Volume = &.{},
    films: []const Film = &.{},
    regions: []const Region = &.{},
    /// More line rectangles and depths, as a region's, with no region.
    lines: []const Rect = &.{},
    depths: []const f64 = &.{},
    ports: u32,
};

/// An epitaxial layer of 10 Ω·cm over a 0.01 Ω·cm bulk (as root.zig's).
const epi_layers = [_][2]f64{ .{ 3.0, 10.0 * ohm_cm }, .{ 30.0, 0.01 * ohm_cm } };

/// Three contacts of unequal size at unequal spacing (one each of
/// root.zig's `threePorts`).
const three = [_]Volume{ .{ .rect = .{ 0.0, 0.0, 2.0, 1.0 } }, .{ .rect = .{ 5.0, 0.0, 6.0, 3.0 } }, .{ .rect = .{ -6.0, 4.0, -5.0, 5.0 } } };

/// The grid level of the two laws that hold at any level: the coarsest by
/// default.
const exact_level: u32 = if (paths.slow_tests) 1 else 0;

// ---- private ----

/// One override down to `depth` µm of `resistivity` Ω·µm.
fn one(comptime depth: f64, comptime resistivity: f64) []const substrate.Override {
    return &.{.{ .depth = depth, .resistivity = resistivity }};
}

fn inside(r: Rect, x: f64, y: f64) bool {
    return r[0] <= x and x <= r[2] and r[1] <= y and y <= r[3];
}

/// Grids and solves `case` at `level` into `out`.
fn solveCase(case: Case, level: u32, out: *substrate.Admittance) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var xs: std.ArrayList(f64) = .empty;
    var ys: std.ArrayList(f64) = .empty;
    var depths: std.ArrayList(f64) = .empty;
    for (case.held) |v| {
        try xs.appendSlice(arena, &.{ v.rect[0], v.rect[2] });
        try ys.appendSlice(arena, &.{ v.rect[1], v.rect[3] });
        try depths.append(arena, v.depth);
    }
    for (case.films) |f| {
        try xs.appendSlice(arena, &.{ f.rect[0], f.rect[2] });
        try ys.appendSlice(arena, &.{ f.rect[1], f.rect[3] });
    }
    for (case.regions) |r| {
        try xs.appendSlice(arena, &.{ r.rect[0], r.rect[2] });
        try ys.appendSlice(arena, &.{ r.rect[1], r.rect[3] });
        for (r.stack) |o| try depths.append(arena, o.depth);
    }
    for (case.lines) |r| {
        try xs.appendSlice(arena, &.{ r[0], r[2] });
        try ys.appendSlice(arena, &.{ r[1], r[3] });
    }
    try depths.appendSlice(arena, case.depths);
    var lines: substrate.Lines = .empty;
    defer lines.deinit(gpa);
    var refusal: substrate.Refusal = .{};
    try substrate.linesInto(gpa, case.profile, case.domain, xs.items, ys.items, depths.items, level, &lines, &refusal);
    const x = lines.x.items;
    const y = lines.y.items;
    const held = try arena.alloc(u32, x.len * y.len);
    const held_depth = try arena.alloc(f64, x.len * y.len);
    for (x, 0..) |xi, i| for (y, 0..) |yj, j| {
        held[i * y.len + j] = substrate.no_port;
        held_depth[i * y.len + j] = 0.0;
        for (case.held, 0..) |v, p| if (inside(v.rect, xi, yj)) {
            held[i * y.len + j] = @intCast(p);
            held_depth[i * y.len + j] = v.depth;
            break;
        };
    };
    const cells = (x.len - 1) * (y.len - 1);
    const film_port = try arena.alloc(u32, cells);
    const film_g = try arena.alloc(f64, cells);
    const column = try arena.alloc(u16, cells);
    const columns = try arena.alloc([]const substrate.Override, case.regions.len);
    for (case.regions, columns) |r, *c| c.* = r.stack;
    for (0..x.len - 1) |i| for (0..y.len - 1) |j| {
        const c = i * (y.len - 1) + j;
        const mx = 0.5 * (x[i] + x[i + 1]);
        const my = 0.5 * (y[j] + y[j + 1]);
        film_port[c] = substrate.no_port;
        film_g[c] = 0.0;
        for (case.films) |f| if (inside(f.rect, mx, my)) {
            film_port[c] = f.port;
            film_g[c] = f.g;
        };
        column[c] = 0;
        for (case.regions, 1..) |r, k| if (inside(r.rect, mx, my)) {
            column[c] = @intCast(k);
        };
    };
    const medium: substrate.Medium = .{ .held = held, .held_depth = held_depth, .film_port = film_port, .film_g = film_g, .column = column, .columns = columns };
    try substrate.admittanceInto(gpa, 8, case.profile, &lines, medium, case.ports, out, null);
}

test "a contact film adds its specific resistivity over its area" {
    // Oracle: closed form (Ohm's law in series): a 10 × 10 µm film of 300
    // Ω·µm² over the two layers of root.zig's series test is `300 / 100 +
    // 52 = 55 Ω`, at every level.
    const profile: substrate.Profile = .{ .layers = &.{ .{ 2.0, 100.0 }, .{ 5.0, 1000.0 } }, .backside = .grounded };
    for (0..3) |level| {
        var y: substrate.Admittance = .empty;
        defer y.deinit(gpa);
        try solveCase(.{ .profile = profile, .domain = .{ 0.0, 0.0, 10.0, 10.0 }, .films = &.{.{ .rect = .{ 0.0, 0.0, 10.0, 10.0 }, .port = 0, .g = 1.0 / 300.0 }}, .ports = 1 }, @intCast(level), &y);
        try testing.expectApproxEqRel(55.0, 1.0 / y.at(0, 0), 1e-9);
        try testing.expectApproxEqRel(55.0, 1.0 / y.toBackside(0), 1e-9);
    }
}

test "a held volume over the face is the slab below it" {
    // Oracle: closed form (Ohm's law): a well holding the whole 10 × 10 µm
    // face down to 4 µm over the series test's layers leaves `3 µm · 1000
    // Ω·µm / 100 µm² = 30 Ω` to the backside.
    const profile: substrate.Profile = .{ .layers = &.{ .{ 2.0, 100.0 }, .{ 5.0, 1000.0 } }, .backside = .grounded };
    var y: substrate.Admittance = .empty;
    defer y.deinit(gpa);
    try solveCase(.{ .profile = profile, .domain = .{ 0.0, 0.0, 10.0, 10.0 }, .held = &.{.{ .rect = .{ 0.0, 0.0, 10.0, 10.0 }, .depth = 4.0 }}, .ports = 1 }, 1, &y);
    try testing.expectApproxEqRel(30.0, 1.0 / y.at(0, 0), 1e-9);
}

test "doped regions stacked over the slab are in series" {
    // Oracle: closed form (Ohm's law, `Σ ρᵢtᵢ / A`): under a 10 × 10 µm
    // contact, 1 µm of 50 Ω·µm over 2 µm of 400 Ω·µm over the last 2 µm of
    // a 5 µm, 1000 Ω·µm slab is `(50 + 800 + 2000) / 100 = 28.5 Ω`: one
    // column of two overrides, the first below a cell's middle winning. A
    // trench through the slab walls the contact's half of a 20 µm die off
    // from the plain half, so the current runs straight down (the regions
    // differ cell to cell: the explicit region, not the fold).
    const profile: substrate.Profile = .{ .layers = &.{.{ 5.0, 1000.0 }}, .backside = .grounded };
    const stack = [_]substrate.Override{ .{ .depth = 1.0, .resistivity = 50.0 }, .{ .depth = 3.0, .resistivity = 400.0 } };
    for (0..2) |level| {
        var y: substrate.Admittance = .empty;
        defer y.deinit(gpa);
        try solveCase(.{
            .profile = profile,
            .domain = .{ 0.0, 0.0, 20.5, 10.0 },
            .held = &.{.{ .rect = .{ 0.0, 0.0, 10.0, 10.0 } }},
            .regions = &.{ .{ .rect = .{ 0.0, 0.0, 10.0, 10.0 }, .stack = &stack }, .{ .rect = .{ 10.0, 0.0, 10.5, 10.0 }, .stack = one(5.0, std.math.inf(f64)) } },
            .ports = 1,
        }, @intCast(level), &y);
        try testing.expectApproxEqRel(28.5, 1.0 / y.at(0, 0), 1e-9);
    }
}

test "a region at the profile's own resistivity changes nothing" {
    // Oracle: reduction to the layered engine: a region under part of the
    // die (the first two contacts) down to the epi's 3 µm at the epi's
    // resistivity is the profile, so the three ports' admittance is the
    // layered solve's to the conjugate gradients' tolerance (1e-12 of the
    // residual; 1e-9 of the entries). Breaks if the region's stencil, its
    // coupling to the eliminated depth, or the depth elimination from a
    // deeper line is wrong.
    const die: Rect = .{ -10.0, -4.0, 12.0, 9.0 };
    for ([_]substrate.Backside{ .grounded, .floating }) |backside| {
        const profile: substrate.Profile = .{ .layers = &epi_layers, .backside = backside };
        var a: substrate.Admittance = .empty;
        defer a.deinit(gpa);
        var b: substrate.Admittance = .empty;
        defer b.deinit(gpa);
        const region = [_]Region{.{ .rect = .{ -1.0, -1.0, 7.0, 4.0 }, .stack = one(3.0, 10.0 * ohm_cm) }};
        // The same grid: the region's lines on both.
        try solveCase(.{ .profile = profile, .domain = die, .held = &three, .regions = &.{.{ .rect = region[0].rect, .stack = one(3.0, 10.0 * ohm_cm) }}, .ports = 3 }, exact_level, &b);
        try solveCase(.{ .profile = profile, .domain = die, .held = &three, .lines = &.{region[0].rect}, .depths = &.{3.0}, .ports = 3 }, exact_level, &a);
        const scale = a.at(0, 0);
        for (a.y.items, b.y.items) |p, q| try testing.expect(@abs(p - q) < 1e-9 * scale);
    }
}

test "a uniform region is the slab with that layer" {
    // Oracle: reduction to the layered engine, bit for bit: 1 µm of 2 Ω·cm
    // drawn as a region over the whole die on top of the epi profile is the
    // profile with that layer added on top (the epi then 2 µm).
    const die: Rect = .{ -10.0, -4.0, 12.0, 9.0 };
    const layered: substrate.Profile = .{ .layers = &.{ .{ 1.0, 2.0 * ohm_cm }, .{ 2.0, 10.0 * ohm_cm }, .{ 30.0, 0.01 * ohm_cm } }, .backside = .grounded };
    const profile: substrate.Profile = .{ .layers = &epi_layers, .backside = .grounded };
    var a: substrate.Admittance = .empty;
    defer a.deinit(gpa);
    var b: substrate.Admittance = .empty;
    defer b.deinit(gpa);
    try solveCase(.{ .profile = layered, .domain = die, .held = &three, .ports = 3 }, 1, &a);
    try solveCase(.{ .profile = profile, .domain = die, .held = &three, .regions = &.{.{ .rect = die, .stack = one(1.0, 2.0 * ohm_cm) }}, .ports = 3 }, 1, &b);
    try testing.expectEqualSlices(f64, a.y.items, b.y.items);
}

test "a trench through the whole slab disconnects exactly" {
    // Oracle: exact zero: an insulating wall across the die and through
    // the slab leaves two islands, so neither port's drive reaches the
    // other: `Y01 = Y10 = 0` bit for bit (an infinite resistance, no
    // resistor written), while each still reaches the grounded backside.
    const profile: substrate.Profile = .{ .layers = &epi_layers, .backside = .grounded };
    var y: substrate.Admittance = .empty;
    defer y.deinit(gpa);
    const die: Rect = .{ -10.0, -4.0, 12.0, 9.0 };
    try solveCase(.{ .profile = profile, .domain = die, .held = &.{ three[0], three[1] }, .regions = &.{.{ .rect = .{ 3.0, -4.0, 3.5, 9.0 }, .stack = one(33.0, std.math.inf(f64)) }}, .ports = 2 }, exact_level, &y);
    try testing.expectEqual(0.0, y.at(0, 1));
    try testing.expectEqual(0.0, y.at(1, 0));
    try testing.expect(y.toBackside(0) > 0.0 and y.toBackside(1) > 0.0);
}

test "a partial wall adds the conformal map's resistance" {
    // Oracle: conformal map (a thin insulating wall from the top of a
    // channel of depth D down to d, between two contacts far away along a
    // uniform strip W wide, adds `ΔR = 4ρ / (πW) · ln csc(π(D − d) / 2D)`:
    // the channel mirrored in its floor is the aperture `2(D − d)` in a
    // wall across a channel `2D`, Smythe's `(2ρ/πW) ln csc(πa/2b)`). Checked
    // first against a 2D finite-volume solve converging to it at first
    // order (0.441 ρ/W at d = D/2: 4.0, 2.0, 1.0 % high at 40, 80, 160
    // cells a depth). The wall here is D/100 thick, which with the grid it
    // draws reads 2.6 and 2.3 % high at the two depths; the slow tier's is
    // D/1000, twenty minutes of conjugate gradients in Debug.
    const deep = 20.0;
    const width = 1.0;
    const rho = ohm_cm;
    const profile: substrate.Profile = .{ .layers = &.{.{ deep, rho }}, .backside = .floating };
    const domain: Rect = .{ -60.0, 0.0, 60.0, width };
    const ends = [_]Volume{ .{ .rect = .{ -60.0, 0.0, -58.0, width } }, .{ .rect = .{ 58.0, 0.0, 60.0, width } } };
    const half: f64 = if (paths.slow_tests) 0.01 else 0.1;
    const wall: Rect = .{ -half, 0.0, half, width };
    inline for ([_]f64{ 10.0, 15.0 }) |d| {
        const exact = 4.0 * rho / (std.math.pi * width) * @log(1.0 / @sin(std.math.pi * (deep - d) / (2.0 * deep)));
        var open: substrate.Admittance = .empty;
        defer open.deinit(gpa);
        var walled: substrate.Admittance = .empty;
        defer walled.deinit(gpa);
        // The open strip with the wall's lines, so both share a grid.
        try solveCase(.{ .profile = profile, .domain = domain, .held = &ends, .regions = &.{.{ .rect = wall, .stack = one(d, rho) }}, .ports = 2 }, 0, &open);
        try solveCase(.{ .profile = profile, .domain = domain, .held = &ends, .regions = &.{.{ .rect = wall, .stack = one(d, std.math.inf(f64)) }}, .ports = 2 }, 0, &walled);
        const added = 1.0 / walled.between(0, 1) - 1.0 / open.between(0, 1);
        try testing.expectApproxEqRel(exact, added, 0.03);
    }
}
