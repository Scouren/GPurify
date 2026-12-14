//! BSIM4's layout-dependent effects on the SPICE cards `pex` writes
//! (report P14, catalog PEX-017): a `pex_device "<model>" lde` line puts
//! the LOD terms `sa`, `sb`, `sd` and the WPE terms `sca`, `scb`, `scc`,
//! `sc` its `lvs lde` row measures on each card of that model, as
//! `subckt_build.buildInto` fills them for `writeSpice`.
//!
//! The drawing is lvs_lde.zig's: one `nmos`, gate `x` 500..650 by `y`
//! 0..1000, OD 0..1150 by 0..1000 with a strip `x` -300..0 by `y` 0..500,
//! a well `x` -1500..2650 by `y` -2000..4000.
//!
//! Contents:
//! - `pub const pex_rows`: the fixture's `pex` rows and `rc` extraction (also pex_inner.zig's)

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const Symmetry = harness.Symmetry;
const circuit = @import("lvs_circuit.zig");
const Dev = circuit.Dev;
const Circuit = circuit.Circuit;
const silvacoWpe = @import("lvs_lde.zig").silvacoWpe;
const gpa = testing.allocator;

/// The fixture deck's conductors and cuts, each a `pex` row, and an `rc`
/// extraction.
pub const pex_rows =
    \\pex diff_active thickness 100nm height 0nm sheet 120ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
    \\pex poly thickness 200nm height 200nm sheet 48ohm dielectric 3.9 area_cap 100aF/um2 fringe_cap 50aF/um
    \\pex cont thickness 300nm height 400nm sheet 10ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
    \\pex met1 thickness 400nm height 700nm sheet 0.1ohm dielectric 3.9 area_cap 25aF/um2 fringe_cap 40aF/um
    \\pex via1 thickness 300nm height 1100nm sheet 5ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
    \\pex met2 thickness 400nm height 1400nm sheet 0.08ohm dielectric 3.9 area_cap 15aF/um2 fringe_cap 30aF/um
    \\pex pwell thickness 100nm height 0nm sheet 3000ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
    \\pex tap thickness 300nm height 400nm sheet 10ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
    \\pex pina thickness 100nm height 0nm sheet 100ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
    \\pex pinb thickness 100nm height 0nm sheet 100ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
    \\pex pinc thickness 100nm height 0nm sheet 100ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
    \\extraction rc coupling_halo 10
    \\
;

const Subckt = gpurify.@"export".subckt.Subckt;

const lde_row = "layer wellm = gds(31, 0)\nlvs lde \"nmos\" od diff max 5000nm well wellm scref 1000nm\n";

// ---- private ----

/// The one card's parameters, by name, of the drawing under `s`, with
/// `pex_line` in the deck.
fn cardOf(arena: Allocator, s: Symmetry, pex_line: []const u8) !Subckt {
    const one = try Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2)});
    var layout = try circuit.draw(arena, &one);
    try layout.rect(arena, "diff", -300, 0, 0, 500);
    try layout.rect(arena, "wellm", -1500, -2000, 2650, 4000);
    var f: Fixture = .init("pex/lde", &.{"PEX-017"}, try std.mem.concat(arena, u8, &.{ circuit.full_deck, lde_row, pex_rows, pex_line }), .{ .pex = true });
    f.layout = try layout.transformed(arena, s, 0, 0);
    var r = try harness.run(arena, &f);
    var out: Subckt = .{};
    var why: []const u8 = "";
    try gpurify.subckt_build.buildInto(arena, &r.loaded, &r.extracted, &r.outputs, "fixture.gds", &r.outputs.parasitics.?, &out, &why);
    try testing.expectEqual(1, out.deviceCount());
    return out;
}

/// The value of parameter `name` on the one card; null for none.
fn valueOf(s: *const Subckt, name: []const u8) ?f64 {
    const p = s.paramsOf(0);
    for (p.names, p.values) |n, v| if (std.mem.eql(u8, n, name)) return switch (v) {
        .length => |x| x,
        .area => |x| x,
        .count => |x| @floatFromInt(x),
        .number => |x| x,
    };
    return null;
}

// ---- tests ----

test "pex: an lde line writes BSIM4's LOD and WPE terms on the card, under every symmetry" {
    // Oracle: construct-from-answer by hand (BSIM4 manual, the mechanical
    // stress chapter's "Effective SA and SB for Irregular LOD": `1/(SA +
    // L/2) = Σ wᵢ/W · 1/(saᵢ + L/2)`): the source side is 800 nm from the gate over
    // half its width and 500 nm over the other half, so its effective
    // distance is `1/(0.5/875 + 0.5/575) - 75` nm, the drain side's 500
    // nm: `sa` 500 nm, `sb` 619.0 nm. The well's edges are 2000, 2000,
    // 2000 and 3000 nm from the gate's (`SC1`..`SC4`), so `sca`, `scb`,
    // `scc` are Silvaco's closed forms, written out in lvs_lde.zig and
    // checked there against the note's worked example; BSIM4's
    // single-edge `sc` is the nearest, 2000 nm. No other gate shares the
    // OD, so no `sd`. Lengths are in database units (1 nm). A turn or a
    // mirror of the layout changes none of them (metamorphic).
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const sb = 1.0 / (0.5 / 875.0 + 0.5 / 575.0) - 75.0;
    const wpe = silvacoWpe(.{ 2000e-9, 2000e-9, 2000e-9, 3000e-9 }, 1000e-9, 150e-9, 1000e-9);
    const want = [_]struct { []const u8, f64 }{ .{ "sa", 500.0 }, .{ "sb", sb }, .{ "sca", wpe[0] }, .{ "scb", wpe[1] }, .{ "scc", wpe[2] }, .{ "sc", 2000.0 } };
    for (Symmetry.all) |s| {
        const card = try cardOf(arena, s, "pex_device \"nmos\" lde\n");
        for (want) |w| {
            const got = valueOf(&card, w[0]) orelse {
                std.debug.print("no {s} on the card under {any}\n", .{ w[0], s });
                return error.TestExpectedEqual;
            };
            try testing.expectApproxEqRel(w[1], got, 1e-9);
        }
        try testing.expectEqual(null, valueOf(&card, "sd"));
        try testing.expectEqual(1.0, valueOf(&card, "nf").?);
    }
}

test "pex: without an lde line the card carries no layout-dependent term" {
    // Oracle: definition. The `lvs lde` row alone measures for LVS; the
    // card states the effects only when a `pex_device` line asks.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const card = try cardOf(arena, Symmetry.identity, "");
    for ([_][]const u8{ "sa", "sb", "sd", "sca", "scb", "scc", "sc" }) |name| try testing.expectEqual(null, valueOf(&card, name));
}
