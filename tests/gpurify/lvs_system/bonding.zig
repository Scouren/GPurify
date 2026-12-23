//! 3D assemblies at their edges (gap report L10, catalog LVS-073): dies on
//! grids whose ratio is not whole, bumps that touch at an edge or a corner
//! or overlap by one unit or half a square unit, the least shared area a
//! bond states; the metamorphic relations (a die's grid rescaled with its
//! coordinates, the dies listed in another order, the whole stack under
//! every symmetry of the square); and the refusals, each by name.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const sys = @import("root.zig");
const Place = sys.Place;
const DieSpec = sys.DieSpec;
const Row = sys.Row;
const slotCentre = sys.slotCentre;
const asm_ = @import("assembly.zig");
const Pad = asm_.Pad;
const padded = asm_.padded;
const gpa = testing.allocator;

const bonds = [_][2]sys.FaceOf{.{ .{ "XA", "bump" }, .{ "XB", "bump" } }};

// ---- private ----

/// The inverter pair face to face, unturned: `XA` on `ka` thousand units
/// per µm with `outline` bumps, `XB` on `kb` thousand with `outline_b`
/// bumps, its origin `dx` nm along x; the system file with `extra` after
/// the bond's faces.
fn pair(a: Allocator, ka: i64, kb: i64, outline: ?[]const [2]i64, outline_b: ?[]const [2]i64, dx: i64, extra: []const u8) !struct { []DieSpec, []const u8 } {
    const ca, const cb, _ = try sys.inverters(a);
    const top = try padded(a, &ca, &.{ .{ .net = 1, .slot = 0, .outline = outline }, .{ .net = 2, .slot = 1, .outline = outline }, .{ .net = 3, .slot = 2, .outline = outline } }, ka);
    const bottom = try padded(a, &cb, &.{ .{ .net = 0, .slot = 0, .outline = outline_b }, .{ .net = 2, .slot = 1, .outline = outline_b }, .{ .net = 3, .slot = 2, .outline = outline_b } }, kb);
    const dies = try a.dupe(DieSpec, &.{ .{ .name = "XA", .layout = top, .grid = @intCast(1000 * ka) }, .{ .name = "XB", .layout = bottom, .place = .{ .dx = dx }, .grid = @intCast(1000 * kb) } });
    const system = try sys.systemJson(a, dies, &bonds, null, null);
    return .{ dies, try std.mem.replaceOwned(u8, a, system, "\"layer\": \"bump\" } }", try std.fmt.allocPrint(a, "\"layer\": \"bump\" }}{s} }}", .{extra})) };
}

fn reference(a: Allocator) ![]const u8 {
    _, _, const r = try sys.inverters(a);
    return r;
}

/// The unbonded rows of every bump of `XA` (boxes `xa`) and `XB` (`xb`),
/// slot by slot, at their boxes' floored centres.
fn unbonded(a: Allocator, xa: [4]i64, xb: [4]i64, unit: i64) ![]const Row {
    var out: std.ArrayList(Row) = .empty;
    for (0..3) |slot| for ([_][4]i64{ xa, xb }) |b| {
        const x = unit * (slotCentre(slot)[0] - 100);
        try out.append(a, .{ .rule = "system.unbonded_bump", .at = .{ x + @divFloor(b[0] + b[2], 2), @divFloor(b[1] + b[3], 2) }, .measured = .count(0) });
    };
    std.mem.sort(Row, out.items, {}, lessAt);
    return out.items;
}

fn lessAt(_: void, a: Row, b: Row) bool {
    return a.at[0] < b.at[0] or (a.at[0] == b.at[0] and a.at[1] < b.at[1]);
}

fn lessRow(_: void, a: Row, b: Row) bool {
    return switch (std.mem.order(u8, a.rule, b.rule)) {
        .lt => true,
        .gt => false,
        .eq => lessAt({}, a, b),
    };
}

fn sortedRows(r: *const sys.Ran) ![]Row {
    const rows = try r.arena.dupe(Row, try r.rows());
    std.mem.sort(Row, rows, {}, lessRow);
    return rows;
}

/// The refusal `dies` and `system` give, as `diag.why`.
fn refusal(a: Allocator, dies: []const DieSpec, system: []const u8) ![]const u8 {
    var diag: gpurify.system.Diagnostic = .{};
    _ = sys.checkDies(a, dies, system, try reference(a), &diag) catch |err| {
        try testing.expectEqual(error.Assembly, err);
        return diag.why;
    };
    return error.TestNotRefused;
}

// ---- tests ----

test "dies on grids whose ratio is not whole bond by their exact overlap" {
    // Oracle: hand-derived on the assembly's grid, lcm(1000, 2000, 3000) =
    // 6000 per µm. `XA` (2000 per µm) draws its bumps 401 units wide, to
    // 200.5 nm past each slot's corner; `XB` (3000 per µm), moved 200 nm,
    // starts its bumps 1 unit (1/3 nm) in: they overlap by 1/6 nm, one unit
    // of 6000, and bond: a match, no row. Started 2 units in, a gap of 1/6
    // nm parts every pair: six `system.unbonded_bump` rows at the boxes'
    // centres on 6000 per µm, and no match. Rounding either die to 1 nm
    // would make both cases touch.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    const wide: []const [2]i64 = &.{ .{ 0, 0 }, .{ 401, 0 }, .{ 401, 400 }, .{ 0, 400 } };
    for ([_]i64{ 1, 2 }, [_]bool{ true, false }) |in, bonded| {
        const narrow: []const [2]i64 = &.{ .{ in, 0 }, .{ 600, 0 }, .{ 600, 600 }, .{ in, 600 } };
        const dies, const system = try pair(a, 2, 3, wide, narrow, 200, "");
        const r = try sys.ran(a, dies, system, try reference(a));
        try testing.expectEqual(bonded, try r.matched());
        // XA's box [0, 401·3] x [0, 1200]; XB's [6·200 + 2·in, 6·400] x [0, 1200].
        const want = if (bonded) &.{} else try unbonded(a, .{ 0, 0, 1203, 1200 }, .{ 1200 + 2 * in, 0, 2400, 1200 }, 6);
        try sys.expectRows(try r.of("system.unbonded_bump"), want);
    }
}

test "touching bumps do not bond and a one-unit overlap does" {
    // Oracle: hand-derived. Squares of 200 nm with `XB` moved 200 nm touch
    // along an edge and 200 nm up as well at a corner: no bond, six
    // unbonded rows each; moved 199 nm they share 1 x 200 nm² and bond: a
    // match. Diamonds of half-diagonal 100 nm moved 200 nm touch at a
    // vertex: no bond; moved 199 nm they share a diamond of diagonals 1 and
    // 1, half a square unit, and bond.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    const diamond: []const [2]i64 = &.{ .{ 100, 0 }, .{ 200, 100 }, .{ 100, 200 }, .{ 0, 100 } };
    const Case = struct { outline: ?[]const [2]i64, dx: i64, dy: i64, bonded: bool };
    for ([_]Case{
        .{ .outline = null, .dx = 200, .dy = 0, .bonded = false },
        .{ .outline = null, .dx = 200, .dy = 200, .bonded = false },
        .{ .outline = null, .dx = 199, .dy = 0, .bonded = true },
        .{ .outline = diamond, .dx = 200, .dy = 0, .bonded = false },
        .{ .outline = diamond, .dx = 199, .dy = 0, .bonded = true },
    }) |c| {
        const dies, _ = try pair(a, 1, 1, c.outline, c.outline, c.dx, "");
        dies[1].place.dy = c.dy;
        const r = try sys.ran(a, dies, try sys.systemJson(a, dies, &bonds, null, null), try reference(a));
        errdefer std.debug.print("case {any}\n", .{c});
        try testing.expectEqual(c.bonded, try r.matched());
        const box: [4]i64 = .{ 0, 0, 200, 200 };
        const want = if (c.bonded) &.{} else try unbonded(a, box, .{ c.dx, c.dy, c.dx + 200, c.dy + 200 }, 1);
        try sys.expectRows(try r.of("system.unbonded_bump"), want);
    }
}

test "bonded bumps sharing less than the stated area are rows" {
    // Oracle: hand-derived areas. Squares of 200 nm moved 1 nm share 199 x
    // 200 = 39800 nm²: against a stated 39800 no row; against 39801 one
    // `system.bump_overlap` row per pair, measured 39800, at the middle of
    // the centres (100 and 101 past the slot: 100, floored). Polygons'
    // shared areas are system_checks.zig's.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    for ([_][]const u8{ "39800", "39801" }, [_]bool{ false, true }) |limit, rows| {
        const dies, const system = try pair(a, 1, 1, null, null, 1, try std.fmt.allocPrint(a, ", \"min_overlap_nm2\": {s}", .{limit}));
        const r = try sys.ran(a, dies, system, try reference(a));
        var want: std.ArrayList(Row) = .empty;
        if (rows) for (0..3) |slot| try want.append(a, .{ .rule = "system.bump_overlap", .at = .{ slotCentre(slot)[0], 100 }, .measured = .area(39800) });
        try sys.expectRows(try r.of("system.bump_overlap"), want.items);
        try testing.expectEqual(sys.RunRow{ .outcome = .ran, .examined = 3, .violations = @intCast(want.items.len) }, try r.runOf("system.bump_overlap"));
    }
}

test "a system row names each shape by its die, its layer and its number there" {
    // Oracle: construct-from-answer. `padded` draws a die's bumps in slot
    // order, so slot `k`'s bump is the layer's shape `k` on both dies, and
    // each of the three overlap rows (the test above) is between the two.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    const dies, const system = try pair(a, 1, 1, null, null, 1, ", \"min_overlap_nm2\": 39801");
    const r = try sys.ran(a, dies, system, try reference(a));
    var out: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".text.writeViolations(&out.writer, &r.strings, &.{}, r.grid, &r.outputs.violations, &r.outputs.waived);
    for ([_][]const u8{ " on XA.bump shape 0 and XB.bump shape 0\n", " on XA.bump shape 1 and XB.bump shape 1\n", " on XA.bump shape 2 and XB.bump shape 2\n" }) |want| {
        errdefer std.debug.print("{s}", .{out.written()});
        try testing.expectEqual(@as(usize, 1), std.mem.count(u8, out.written(), want));
    }
}

test "a die's grid rescaled with its coordinates changes nothing" {
    // Oracle: metamorphic. The same assembly with `XB` drawn on 3000 units
    // per µm, every coordinate times 3, is the same physical assembly: the
    // same verdict and the same rows, each place times 3 (the assembly's
    // grid is then 3000 per µm), for the matched pair and for `XB` moved
    // 200 nm, where every bump touches its mate.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    for ([_]i64{ 0, 200 }) |dx| {
        const one_dies, const one_system = try pair(a, 1, 1, null, null, dx, "");
        const one = try sys.ran(a, one_dies, one_system, try reference(a));
        const three_dies, const three_system = try pair(a, 1, 3, null, null, dx, "");
        const three = try sys.ran(a, three_dies, three_system, try reference(a));
        try testing.expectEqual(try one.matched(), try three.matched());
        const want = try sortedRows(&one);
        for (want) |*w| w.at = .{ 3 * w.at[0], 3 * w.at[1] };
        try sys.expectRows(try sortedRows(&three), want);
    }
}

test "listing the dies in another order changes nothing" {
    // Oracle: metamorphic. The three-die stack with its dies listed bottom
    // first gives the same verdict and the same system rows, with and
    // without the TSV; and each die alone the same.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    for ([_]bool{ true, false }) |tsv| {
        const dies, const system, const netlist = try asm_.stack(a, .{}, tsv);
        const base = try sys.ran(a, dies, system, netlist);
        const reversed = [_]DieSpec{ dies[2], dies[1], dies[0] };
        var swapped_system = try sys.systemJson(a, &reversed, &.{ .{ .{ "XM", "bbump" }, .{ "XB", "bump" } }, .{ .{ "XT", "bump" }, .{ "XM", "bump" } } }, null, null);
        if (tsv) swapped_system = try asm_.withTsv(a, swapped_system, "XM");
        const swapped = try sys.ran(a, &reversed, swapped_system, netlist);
        try testing.expectEqual(try base.matched(), try swapped.matched());
        for ([_][]const u8{ "system.unbonded_bump", "system.multi_bonded_bump", "system.open", "system.short", "system.die_mismatch" }) |rule| {
            try sys.expectRows(try swapped.of(rule), try base.of(rule));
        }
    }
}

test "the three-die stack anywhere and in every orientation changes nothing" {
    // Oracle: metamorphic. Every die's placement composed with each of the
    // eight symmetries of the square and a move bonds the same bumps
    // through the same TSV: the same verdict and the same rows, each
    // system row moved with the assembly.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    for ([_]bool{ true, false }) |tsv| {
        const base_dies, const base_system, const netlist = try asm_.stack(a, .{ .mirror = true, .turns = 1, .dx = 7000, .dy = -3000 }, tsv);
        const base = try sys.ran(a, base_dies, base_system, netlist);
        for (0..8) |k| {
            const g: Place = .{ .mirror = k >= 4, .turns = @intCast(k % 4), .dx = 11_000 * @as(i64, @intCast(k)), .dy = -5_000 };
            const dies = try a.dupe(DieSpec, base_dies);
            for (dies) |*d| d.place = g.after(d.place);
            var system = try sys.systemJson(a, dies, &.{ .{ .{ "XT", "bump" }, .{ "XM", "bump" } }, .{ .{ "XM", "bbump" }, .{ "XB", "bump" } } }, null, null);
            if (tsv) system = try asm_.withTsv(a, system, "XM");
            const moved = try sys.ran(a, dies, system, netlist);
            try testing.expectEqual(try base.matched(), try moved.matched());
            const want = try sortedRows(&base);
            for (want) |*w| if (std.mem.startsWith(u8, w.rule, "system.") and !std.mem.eql(u8, w.rule, "system.die_mismatch")) {
                w.at = g.apply(w.at);
            };
            std.mem.sort(Row, want, {}, lessRow);
            try sys.expectRows(try sortedRows(&moved), want);
        }
    }
}

test "the assembly's grid is every die's least common multiple, or refused" {
    // Oracle: hand-derived. lcm(1000, 2000, 3000) = 6000; lcm(1000, 1500)
    // = 3000; a die on 1048583 units per µm (a prime past 2^20) needs a
    // factor of 1048583 > 2^20 on any common grid: refused naming it.
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    const Case = struct { grids: []const i64, want: ?i64 };
    for ([_]Case{ .{ .grids = &.{ 2000, 3000 }, .want = 6000 }, .{ .grids = &.{ 1000, 1500 }, .want = 3000 }, .{ .grids = &.{1000}, .want = 1000 }, .{ .grids = &.{ 1000, 1_048_583 }, .want = null } }) |c| {
        const specs = try a.alloc(ingest.system.DieSpec, c.grids.len);
        const dies = try a.alloc(gpurify.Die, c.grids.len);
        for (specs, dies, c.grids, 0..) |*s, *d, g, i| {
            s.* = .{ .name = try std.fmt.allocPrint(a, "D{d}", .{i}), .layout = "", .deck = "", .intent = null, .origin_nm = .{ 0, 0 }, .quarter_turns = 0, .mirror = false, .tsv = null };
            d.* = .{ .grid = try geom.Grid.init(g), .deck = undefined, .store = .empty, .provenance = .{} };
        }
        const spec: ingest.system.System = .{ .dies = specs, .bonds = &.{}, .bond_limits = &.{}, .bond_interface = &.{}, .bond_pillar = &.{}, .bond_region = &.{}, .package = null, .esd = null };
        var diag: gpurify.system.Diagnostic = .{};
        const got = gpurify.system.assemblyGrid(a, &spec, dies, &diag);
        if (c.want) |w| {
            try testing.expectEqual(w, (try got).dbu_per_um);
        } else {
            try testing.expectError(error.Assembly, got);
            try testing.expect(std.mem.startsWith(u8, diag.why, "die D1 is on a grid of 1048583 units per µm"));
        }
    }
}

test "a face off the nets, a TSV the deck cannot carry and a repeated bond are refused by name" {
    // Oracle: the refusals `checkSystem` documents, each by its reason. (A
    // bump with a hole is refused in system_checks.zig, on a store built
    // with one.)
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    const dies, const system = try pair(a, 1, 1, null, null, 0, "");
    const cut = try std.mem.replaceOwned(u8, a, system, "{ \"die\": \"XB\", \"layer\": \"bump\" }", "{ \"die\": \"XB\", \"layer\": \"vbump\" }");
    try testing.expectEqualStrings("die XB, layer vbump: shape 0 is on no net: the layer is not a conductor", try refusal(a, dies, cut));
    const absent = try std.mem.replaceOwned(u8, a, system, "{ \"die\": \"XB\", \"layer\": \"bump\" }", "{ \"die\": \"XB\", \"layer\": \"bump9\" }");
    try testing.expectEqualStrings("die XB: its deck has no layer bump9", try refusal(a, dies, absent));
    const unknown = try std.mem.replaceOwned(u8, a, try asm_.withTsv(a, system, "XB"), "\"layer\": \"tsv\"", "\"layer\": \"tsv9\"");
    try testing.expectEqualStrings("die XB: its tsv names tsv9, which its deck does not declare", try refusal(a, dies, unknown));
    const via = try std.mem.replaceOwned(u8, a, try asm_.withTsv(a, system, "XB"), "\"front\": \"met1\"", "\"front\": \"cont\"");
    try testing.expectEqualStrings("die XB: its tsv joins cont, which its deck does not connect as a conductor", try refusal(a, dies, via));
    const twice = try sys.systemJson(a, dies, &.{ bonds[0], .{ .{ "XB", "bump" }, .{ "XA", "bump" } } }, null, null);
    try testing.expectEqualStrings("two bonds join die XB's bump to die XA's bump", try refusal(a, dies, twice));
}

fn expectStarts(prefix: []const u8, got: []const u8) !void {
    errdefer std.debug.print("got: {s}\n", .{got});
    try testing.expect(std.mem.startsWith(u8, got, prefix));
}
