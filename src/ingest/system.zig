//! The system description: which dies make up a multi-die assembly (2.5D,
//! 3D, chiplets on an interposer), where each sits, which faces are bonded,
//! and which face meets the package. In: the system JSON and the directory
//! it is in. Out: a `System`, every path joined to that directory. It is the
//! configuration Calibre 3DSTACK reads (Siemens fact sheet 82850-D2, 2022);
//! each die's layout, deck and intent stay their own files, and pin-level
//! connectivity is the system netlist. Every key is checked; nothing partial
//! is returned. Ported from crates/ingest/src/system.rs.
//!
//! Contents:
//! - `pub const Error`, `pub const Diagnostic`, `Diagnostic.text(d: *const Diagnostic) []const u8`
//! - `pub const System`, `pub const DieSpec`, `pub const Tsv`, `pub const Face`, `pub const BondLimits`, `pub const BondInterface`, `pub const Pillar`, `pub const JointRegion`, `pub const EsdSpec`
//! - `pub fn parseSystem(arena: Allocator, source: []const u8, base: []const u8, diag: *Diagnostic) Error!System`
//! - `pub fn readSystem(arena: Allocator, io: std.Io, dir: std.Io.Dir, sub_path: []const u8, diag: *Diagnostic) Error!System`

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Why a system description was rejected; `Diagnostic.text` says why.
pub const Error = error{
    /// Not JSON of the schema (an unknown or repeated key, a wrong type), or
    /// a value the schema refuses: no die, a die named twice or not at all,
    /// a rotation that is not a quarter turn, an origin that is not a
    /// number, a `face` other than `up` or `down` or stated beside
    /// `mirror`, a `tsv` joining a layer to itself, a face naming an
    /// unlisted die, a bond between a die and itself, a bond limit below
    /// 0, a bond interface value below 0 or given without its pair, a
    /// `pillar` beside them, of no resistance, or with a height and no
    /// dielectric or a reach and no height, or an `esd` section naming no
    /// clamp, with no package face, or naming system pins without system clamps
    /// (or the reverse).
    Malformed,
    /// The file could not be read.
    Io,
    OutOfMemory,
};

/// The refusal in words, as the Rust tool's `SystemFileError` displayed it.
pub const Diagnostic = struct {
    buf: [512]u8 = undefined,
    len: usize = 0,

    pub fn text(d: *const Diagnostic) []const u8 {
        return d.buf[0..d.len];
    }

    fn set(d: *Diagnostic, comptime fmt: []const u8, args: anytype) void {
        d.len = if (std.fmt.bufPrint(&d.buf, fmt, args)) |t| t.len else |_| d.buf.len;
    }
};

/// A parsed system description; its slices live in the parse's arena.
pub const System = struct {
    /// Every die, in file order; a die's index is how the rest refers to it.
    dies: []const DieSpec,
    /// Bonded face pairs, on two different dies, and each bond's alignment
    /// limits.
    bonds: []const [2]Face,
    bond_limits: []const BondLimits,
    /// Each bond's interface, one bonded bump pair's resistance and
    /// capacitance; null when the file states none.
    bond_interface: []const ?BondInterface,
    /// Each bond's interface as geometry instead; null when the file
    /// states none. Never beside `bond_interface`.
    bond_pillar: []const ?Pillar,
    /// Which nets each bond's joint field region solves.
    bond_region: []const JointRegion,
    /// The face that meets the package substrate: its bumps are the
    /// component's external pins.
    package: ?Face,
    /// The ESD checks to run, if any.
    esd: ?EsdSpec,
};

/// One die of the assembly.
pub const DieSpec = struct {
    /// The system netlist's instance of the die has this name; a die no
    /// instance names is interconnect only (an interposer).
    name: []const u8,
    /// The die's GDSII layout, process deck and design intent.
    layout: []const u8,
    deck: []const u8,
    intent: ?[]const u8,
    /// Where the die's origin lands, in nanometres.
    origin_nm: [2]f64,
    /// Counter-clockwise quarter turns, 0 to 3, applied after `mirror`
    /// (reflection in x, a die flipped face down): a GDSII reference's order.
    quarter_turns: u2,
    mirror: bool,
    /// The die's through-silicon vias, if the system states them.
    tsv: ?Tsv,
};

/// Through-silicon vias: each shape of `layer` joins the shapes of `front`
/// it overlaps to those of `back`, as a `connect via layer [front, back]`
/// line of the die's deck would. Layer names of that deck.
pub const Tsv = struct { layer: []const u8, front: []const u8, back: []const u8 };

/// One face of a die: the deck layer whose shapes are its bumps, TSV
/// landings or bond pads.
pub const Face = struct { die: u32, layer: []const u8 };

/// What a bond's bumps are held to, each null when unstated: the largest
/// centre-to-centre offset of two bonded bumps and the least gap to an
/// unbonded facing bump, nanometres, and the least area two bonded bumps
/// share, square nanometres; each 0 or more.
pub const BondLimits = struct { max_offset_nm: ?f64 = null, min_space_nm: ?f64 = null, min_overlap_nm2: ?f64 = null };

/// One bonded bump pair as a circuit (a micro-bump, a hybrid-bond pad or
/// a copper pillar): the series resistance across the interface, ohms,
/// and its whole capacitance to ground, femtofarads, both 0 or more.
pub const BondInterface = struct { resistance_ohm: f64, capacitance_ff: f64 };

/// One bonded bump pair as a column on the area its two bumps share: its
/// height, nm, 0 for a hybrid bond; its metal's resistivity, Ω·µm; its
/// contact's specific resistivity, Ω·µm²; the relative permittivity of
/// what fills the gap around it; and the farthest centre-to-centre pitch,
/// nm, at which two columns couple, null for none.
pub const Pillar = struct { height_nm: f64, resistivity_ohm_um: f64 = 0, contact_ohm_um2: f64 = 0, dielectric_k: f64 = 0, reach_nm: ?f64 = null };

/// The nets a face-to-face bond's joint field region solves: those the
/// dies' decks send to the field solver, or every net.
pub const JointRegion = enum { field, all };

/// The ESD checks: which device models protect a pin.
pub const EsdSpec = struct {
    /// ESD protection devices and rail clamps; at least one.
    clamps: []const []const u8,
    /// Models rated for system-level stress (IEC 61000-4-2); empty exactly
    /// when `system_pins` is.
    system_clamps: []const []const u8,
    /// Package pins exposed to system-level ESD, by their bump's label.
    system_pins: []const []const u8,
};

/// The wire shape; std.json refuses unknown and repeated keys.
const SystemWire = struct {
    dies: []const struct {
        name: []const u8,
        layout: []const u8,
        deck: []const u8,
        intent: ?[]const u8 = null,
        origin_nm: [2]f64 = .{ 0, 0 },
        rotate: u32 = 0,
        mirror: ?bool = null,
        face: ?[]const u8 = null,
        tsv: ?Tsv = null,
    },
    bonds: []const struct {
        a: FaceWire,
        b: FaceWire,
        max_offset_nm: ?f64 = null,
        min_space_nm: ?f64 = null,
        min_overlap_nm2: ?f64 = null,
        resistance_ohm: ?f64 = null,
        capacitance_ff: ?f64 = null,
        pillar: ?Pillar = null,
        joint_region: JointRegion = .field,
    } = &.{},
    package: ?FaceWire = null,
    esd: ?struct {
        clamps: []const []const u8,
        system_clamps: []const []const u8 = &.{},
        system_pins: []const []const u8 = &.{},
    } = null,
};

const FaceWire = struct { die: []const u8, layer: []const u8 };

/// Parses and validates a system description; relative paths are taken
/// from `base`, the file's directory. Schema (Rust `parse_system`): `dies`
/// required and not empty, each `name`, `layout`, `deck`, optional `intent`,
/// `origin_nm` ([0, 0]), `rotate` (0, 90, 180 or 270), `mirror` (false) or
/// `face` (`up`, or `down`: mirrored), `tsv` (`layer`, `front`, `back`);
/// optional `bonds` (`a`, `b` faces, `max_offset_nm`, `min_space_nm`,
/// `min_overlap_nm2`, `resistance_ohm` with `capacitance_ff`, both or
/// neither, or in their place `pillar` (`height_nm`, `resistivity_ohm_um`,
/// `contact_ohm_um2`, `dielectric_k`, `reach_nm`), and `joint_region`,
/// `field` or `all`), `package` face, `esd` (`clamps`, `system_clamps`,
/// `system_pins`).
pub fn parseSystem(arena: Allocator, source: []const u8, base: []const u8, diag: *Diagnostic) Error!System {
    const wire = blk: {
        var scanner: std.json.Scanner = .initCompleteInput(arena, source);
        var where: std.json.Diagnostics = .{};
        scanner.enableDiagnostics(&where);
        break :blk std.json.parseFromTokenSourceLeaky(SystemWire, arena, &scanner, .{}) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            return malformed(diag, "{s} at line {d} column {d}", .{ @errorName(err), where.getLine(), where.getColumn() });
        };
    };
    if (wire.dies.len == 0) return malformed(diag, "a system needs at least one die", .{});
    const dies = try arena.alloc(DieSpec, wire.dies.len);
    for (wire.dies, dies, 0..) |die, *spec, k| {
        if (die.name.len == 0) return malformed(diag, "a die has an empty name", .{});
        for (dies[0..k]) |seen| if (std.mem.eql(u8, seen.name, die.name)) return malformed(diag, "die {s} is listed twice", .{die.name});
        if (die.rotate % 90 != 0 or die.rotate >= 360) return malformed(diag, "die {s}: rotate is {d}, not 0, 90, 180 or 270", .{ die.name, die.rotate });
        if (!(std.math.isFinite(die.origin_nm[0]) and std.math.isFinite(die.origin_nm[1]))) return malformed(diag, "die {s}: origin_nm is not a number", .{die.name});
        const face_down = if (die.face) |f| blk: {
            if (die.mirror != null) return malformed(diag, "die {s}: states both face and mirror; face down is the mirror", .{die.name});
            if (!std.mem.eql(u8, f, "up") and !std.mem.eql(u8, f, "down")) return malformed(diag, "die {s}: face is {s}, not up or down", .{ die.name, f });
            break :blk std.mem.eql(u8, f, "down");
        } else die.mirror orelse false;
        if (die.tsv) |t| if (std.mem.eql(u8, t.front, t.back)) return malformed(diag, "die {s}: its tsv joins {s} to itself", .{ die.name, t.front });
        spec.* = .{
            .name = die.name,
            .layout = try join(arena, base, die.layout),
            .deck = try join(arena, base, die.deck),
            .intent = if (die.intent) |path| try join(arena, base, path) else null,
            .origin_nm = die.origin_nm,
            .quarter_turns = @intCast(die.rotate / 90),
            .mirror = face_down,
            .tsv = die.tsv,
        };
    }
    const bonds = try arena.alloc([2]Face, wire.bonds.len);
    const bond_limits = try arena.alloc(BondLimits, wire.bonds.len);
    const bond_interface = try arena.alloc(?BondInterface, wire.bonds.len);
    const bond_pillar = try arena.alloc(?Pillar, wire.bonds.len);
    const bond_region = try arena.alloc(JointRegion, wire.bonds.len);
    for (wire.bonds, bonds, bond_limits, bond_interface, bond_pillar, bond_region) |bond, *pair, *limits, *interface, *pillar, *region| {
        for ([_]?f64{ bond.max_offset_nm, bond.min_space_nm, bond.min_overlap_nm2, bond.resistance_ohm, bond.capacitance_ff }, [_][]const u8{ "max_offset_nm", "min_space_nm", "min_overlap_nm2", "resistance_ohm", "capacitance_ff" }) |value, name| {
            const v = value orelse continue;
            if (!(std.math.isFinite(v) and v >= 0)) return malformed(diag, "a bond's {s} is not a number of 0 or more", .{name});
        }
        limits.* = .{ .max_offset_nm = bond.max_offset_nm, .min_space_nm = bond.min_space_nm, .min_overlap_nm2 = bond.min_overlap_nm2 };
        if ((bond.resistance_ohm == null) != (bond.capacitance_ff == null)) return malformed(diag, "a bond states one of resistance_ohm and capacitance_ff: its interface needs both", .{});
        interface.* = if (bond.resistance_ohm) |r| .{ .resistance_ohm = r, .capacitance_ff = bond.capacitance_ff.? } else null;
        if (bond.pillar) |p| try checkPillar(p, bond.resistance_ohm != null, diag);
        pillar.* = bond.pillar;
        region.* = bond.joint_region;
        pair.* = .{ try face(dies, bond.a, diag), try face(dies, bond.b, diag) };
        if (pair[0].die == pair[1].die) return malformed(diag, "a bond joins die {s} to itself", .{dies[pair[0].die].name});
    }
    const package = if (wire.package) |p| try face(dies, p, diag) else null;
    const esd: ?EsdSpec = if (wire.esd) |e| esd: {
        if (e.clamps.len == 0) return malformed(diag, "esd names no clamp model", .{});
        if (package == null) return malformed(diag, "esd checks the package pins, so the system needs a package face", .{});
        if ((e.system_pins.len == 0) != (e.system_clamps.len == 0)) return malformed(diag, "esd: system pins need system clamps, and system clamps need system pins", .{});
        break :esd .{ .clamps = e.clamps, .system_clamps = e.system_clamps, .system_pins = e.system_pins };
    } else null;
    return .{ .dies = dies, .bonds = bonds, .bond_limits = bond_limits, .bond_interface = bond_interface, .bond_pillar = bond_pillar, .bond_region = bond_region, .package = package, .esd = esd };
}

/// Reads `sub_path` under `dir`; paths in it are relative to its directory.
/// `error.Io` names the path when it cannot be read.
pub fn readSystem(arena: Allocator, io: std.Io, dir: std.Io.Dir, sub_path: []const u8, diag: *Diagnostic) Error!System {
    const source = dir.readFileAlloc(io, sub_path, arena, .unlimited) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        diag.set("io: {s}: {s}", .{ sub_path, @errorName(err) });
        return error.Io;
    };
    return parseSystem(arena, source, std.fs.path.dirname(sub_path) orelse "", diag);
}

// ---- private ----

fn malformed(diag: *Diagnostic, comptime fmt: []const u8, args: anytype) Error {
    diag.set("malformed system description: " ++ fmt, args);
    return error.Malformed;
}

/// `path` taken from `base`, as Rust's `Path::join`: an absolute path stands.
fn join(arena: Allocator, base: []const u8, path: []const u8) Allocator.Error![]const u8 {
    if (std.fs.path.isAbsolute(path) or base.len == 0) return path;
    return std.fs.path.join(arena, &.{ base, path });
}

/// Refuses a pillar with no value to extract.
fn checkPillar(p: Pillar, stated: bool, diag: *Diagnostic) Error!void {
    if (stated) return malformed(diag, "a bond states both a pillar and resistance_ohm: its interface is one or the other", .{});
    for ([_]f64{ p.height_nm, p.resistivity_ohm_um, p.contact_ohm_um2, p.dielectric_k, p.reach_nm orelse 0 }, [_][]const u8{ "height_nm", "resistivity_ohm_um", "contact_ohm_um2", "dielectric_k", "reach_nm" }) |v, name| {
        if (!(std.math.isFinite(v) and v >= 0)) return malformed(diag, "a pillar's {s} is not a number of 0 or more", .{name});
    }
    if (p.height_nm * p.resistivity_ohm_um + p.contact_ohm_um2 == 0) return malformed(diag, "a pillar has no resistance: it needs height_nm with resistivity_ohm_um, or contact_ohm_um2", .{});
    if (p.height_nm > 0 and p.dielectric_k == 0) return malformed(diag, "a pillar with a height needs dielectric_k, the permittivity around it", .{});
    if (p.reach_nm != null and p.height_nm == 0) return malformed(diag, "a pillar's reach_nm needs a height_nm: a column of no height couples to none", .{});
}

fn face(dies: []const DieSpec, wire: FaceWire, diag: *Diagnostic) Error!Face {
    for (dies, 0..) |die, k| if (std.mem.eql(u8, die.name, wire.die)) return .{ .die = @intCast(k), .layer = wire.layer };
    return malformed(diag, "a face names die {s}, which the system does not list", .{wire.die});
}

// ---- tests ----

test "a full description reads back as written" {
    // Oracle: construct-from-answer against the schema in `parseSystem`'s
    // doc: every value reads back as written, paths joined to the base,
    // `rotate: 270` is three quarter turns, left-out keys take the defaults.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const system = try parseSystem(arena.allocator(),
        \\{
        \\  "dies": [
        \\    { "name": "Xint", "layout": "int.gds", "deck": "int.deck" },
        \\    { "name": "Xcpu", "layout": "/abs/cpu.gds", "deck": "cpu.deck",
        \\      "intent": "cpu.json", "origin_nm": [1500, -20],
        \\      "rotate": 270, "mirror": true }
        \\  ],
        \\  "bonds": [{ "a": { "die": "Xint", "layer": "ubump" },
        \\              "b": { "die": "Xcpu", "layer": "bump" },
        \\              "resistance_ohm": 0.025, "capacitance_ff": 12.5 }],
        \\  "package": { "die": "Xint", "layer": "c4" },
        \\  "esd": { "clamps": ["dio"], "system_clamps": ["scr"],
        \\           "system_pins": ["usb_dp"] }
        \\}
    , "/work", &diag);
    const int = system.dies[0];
    const cpu = system.dies[1];
    const expectStr = std.testing.expectEqualStrings;
    try expectStr("/work/int.gds", int.layout);
    try expectStr("/abs/cpu.gds", cpu.layout);
    try expectStr("/work/cpu.json", cpu.intent.?);
    try std.testing.expectEqual(null, int.intent);
    try std.testing.expectEqual([2]f64{ 0, 0 }, int.origin_nm);
    try std.testing.expectEqual(0, int.quarter_turns);
    try std.testing.expect(!int.mirror);
    try std.testing.expectEqual([2]f64{ 1500, -20 }, cpu.origin_nm);
    try std.testing.expectEqual(3, cpu.quarter_turns);
    try std.testing.expect(cpu.mirror);
    try std.testing.expectEqual(1, system.bonds.len);
    try std.testing.expectEqual(0, system.bonds[0][0].die);
    try expectStr("ubump", system.bonds[0][0].layer);
    try std.testing.expectEqual(1, system.bonds[0][1].die);
    try expectStr("bump", system.bonds[0][1].layer);
    try std.testing.expectEqual(BondInterface{ .resistance_ohm = 0.025, .capacitance_ff = 12.5 }, system.bond_interface[0].?);
    try std.testing.expectEqual(0, system.package.?.die);
    try expectStr("c4", system.package.?.layer);
    const esd = system.esd.?;
    try expectStr("dio", esd.clamps[0]);
    try expectStr("scr", esd.system_clamps[0]);
    try expectStr("usb_dp", esd.system_pins[0]);
}

test "every malformed description is refused with its reason" {
    // Oracle: the refusals `Error.Malformed` documents, one description
    // breaking each, each message naming the rule broken. An unknown key
    // reads `UnknownField`, std.json's name for serde's "unknown field".
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const die = "{{ \"name\": \"{s}\", \"layout\": \"l.gds\", \"deck\": \"d.deck\"{s} }}";
    const two = try std.fmt.allocPrint(a, die ++ ", " ++ die, .{ "A", "", "B", "" });
    const bond = "{{ \"dies\": [{s}], \"bonds\": [{{ \"a\": {{ \"die\": \"A\", \"layer\": \"b\" }}, \"b\": {{ \"die\": \"{s}\", \"layer\": \"c\" }} }}] }}";
    const interface = "{{ \"dies\": [{s}], \"bonds\": [{{ \"a\": {{ \"die\": \"A\", \"layer\": \"b\" }}, \"b\": {{ \"die\": \"B\", \"layer\": \"c\" }}, {s} }}] }}";
    const cases = [_][2][]const u8{
        .{ "{ \"dies\": [] }", "at least one die" },
        .{ try std.fmt.allocPrint(a, "{{ \"dies\": [" ++ die ++ "] }}", .{ "", "" }), "empty name" },
        .{ try std.fmt.allocPrint(a, "{{ \"dies\": [" ++ die ++ ", " ++ die ++ "] }}", .{ "A", "", "A", "" }), "listed twice" },
        .{ try std.fmt.allocPrint(a, "{{ \"dies\": [" ++ die ++ "] }}", .{ "A", ", \"rotate\": 45" }), "not 0, 90, 180 or 270" },
        .{ try std.fmt.allocPrint(a, "{{ \"dies\": [" ++ die ++ "] }}", .{ "A", ", \"rotate\": 360" }), "not 0, 90, 180 or 270" },
        .{ try std.fmt.allocPrint(a, "{{ \"dies\": [" ++ die ++ "] }}", .{ "A", ", \"flip\": true" }), "UnknownField" },
        .{ try std.fmt.allocPrint(a, bond, .{ two, "C" }), "does not list" },
        .{ try std.fmt.allocPrint(a, bond, .{ two, "A" }), "to itself" },
        .{ try std.fmt.allocPrint(a, interface, .{ two, "\"resistance_ohm\": 0.1" }), "needs both" },
        .{ try std.fmt.allocPrint(a, interface, .{ two, "\"capacitance_ff\": 3" }), "needs both" },
        .{ try std.fmt.allocPrint(a, interface, .{ two, "\"resistance_ohm\": -0.1, \"capacitance_ff\": 3" }), "resistance_ohm is not a number of 0 or more" },
        .{ try std.fmt.allocPrint(a, interface, .{ two, "\"resistance_ohm\": 1, \"capacitance_ff\": 3, \"pillar\": { \"height_nm\": 0, \"contact_ohm_um2\": 1 }" }), "both a pillar and resistance_ohm" },
        .{ try std.fmt.allocPrint(a, interface, .{ two, "\"pillar\": { \"height_nm\": -5, \"contact_ohm_um2\": 1 }" }), "height_nm is not a number of 0 or more" },
        .{ try std.fmt.allocPrint(a, interface, .{ two, "\"pillar\": { \"height_nm\": 5, \"dielectric_k\": 3 }" }), "no resistance" },
        .{ try std.fmt.allocPrint(a, interface, .{ two, "\"pillar\": { \"height_nm\": 5, \"resistivity_ohm_um\": 1 }" }), "needs dielectric_k" },
        .{ try std.fmt.allocPrint(a, interface, .{ two, "\"pillar\": { \"height_nm\": 0, \"contact_ohm_um2\": 1, \"reach_nm\": 9 }" }), "reach_nm needs a height_nm" },
        .{ try std.fmt.allocPrint(a, interface, .{ two, "\"joint_region\": \"some\"" }), "InvalidEnumTag" },
        .{ try std.fmt.allocPrint(a, "{{ \"dies\": [{s}], \"esd\": {{ \"clamps\": [\"d\"] }} }}", .{two}), "needs a package face" },
        .{ try std.fmt.allocPrint(a, "{{ \"dies\": [{s}], \"package\": {{ \"die\": \"A\", \"layer\": \"c4\" }}, \"esd\": {{ \"clamps\": [] }} }}", .{two}), "no clamp model" },
        .{ try std.fmt.allocPrint(a, "{{ \"dies\": [{s}], \"package\": {{ \"die\": \"A\", \"layer\": \"c4\" }}, \"esd\": {{ \"clamps\": [\"d\"], \"system_pins\": [\"p\"] }} }}", .{two}), "system pins need system clamps" },
    };
    for (cases) |c| {
        var diag: Diagnostic = .{};
        try std.testing.expectError(error.Malformed, parseSystem(a, c[0], "", &diag));
        if (std.mem.indexOf(u8, diag.text(), c[1]) == null) {
            std.debug.print("{s}: {s}\n", .{ c[0], diag.text() });
            return error.TestUnexpectedResult;
        }
    }
}

test "face, tsv and an overlap limit read back, and their refusals" {
    // Oracle: construct-from-answer against `parseSystem`'s schema: `face:
    // down` is a mirrored die and `face: up` an unmirrored one, a `tsv`
    // reads back as written, `min_overlap_nm2` sits beside the other limits;
    // a face that is neither, a face beside a mirror, a tsv joining a layer
    // to itself and a negative overlap are refused with their reasons.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: Diagnostic = .{};
    const system = try parseSystem(a,
        \\{ "dies": [
        \\    { "name": "A", "layout": "a.gds", "deck": "d", "face": "down",
        \\      "tsv": { "layer": "tsv", "front": "met1", "back": "bm1" } },
        \\    { "name": "B", "layout": "b.gds", "deck": "d", "face": "up" } ],
        \\  "bonds": [{ "a": { "die": "A", "layer": "bm1" }, "b": { "die": "B", "layer": "bump" },
        \\              "min_overlap_nm2": 2500, "joint_region": "all",
        \\              "pillar": { "height_nm": 1000, "resistivity_ohm_um": 0.13, "dielectric_k": 3.5, "reach_nm": 90000 } }] }
    , "", &diag);
    try std.testing.expect(system.dies[0].mirror);
    try std.testing.expect(!system.dies[1].mirror);
    try std.testing.expectEqualStrings("tsv", system.dies[0].tsv.?.layer);
    try std.testing.expectEqualStrings("met1", system.dies[0].tsv.?.front);
    try std.testing.expectEqualStrings("bm1", system.dies[0].tsv.?.back);
    try std.testing.expectEqual(null, system.dies[1].tsv);
    try std.testing.expectEqual(BondLimits{ .min_overlap_nm2 = 2500 }, system.bond_limits[0]);
    try std.testing.expectEqual(Pillar{ .height_nm = 1000, .resistivity_ohm_um = 0.13, .dielectric_k = 3.5, .reach_nm = 90000 }, system.bond_pillar[0].?);
    try std.testing.expectEqual(JointRegion.all, system.bond_region[0]);
    const one = "{{ \"dies\": [{{ \"name\": \"A\", \"layout\": \"a.gds\", \"deck\": \"d\"{s} }}]{s} }}";
    const cases = [_][3][]const u8{
        .{ ", \"face\": \"sideways\"", "", "not up or down" },
        .{ ", \"face\": \"down\", \"mirror\": true", "", "both face and mirror" },
        .{ ", \"tsv\": { \"layer\": \"t\", \"front\": \"m\", \"back\": \"m\" }", "", "joins m to itself" },
        .{ "", ", \"bonds\": [{ \"a\": { \"die\": \"A\", \"layer\": \"x\" }, \"b\": { \"die\": \"A\", \"layer\": \"y\" }, \"min_overlap_nm2\": -1 }]", "min_overlap_nm2 is not a number of 0 or more" },
    };
    for (cases) |c| {
        try std.testing.expectError(error.Malformed, parseSystem(a, try std.fmt.allocPrint(a, one, .{ c[0], c[1] }), "", &diag));
        if (std.mem.indexOf(u8, diag.text(), c[2]) == null) {
            std.debug.print("{s}{s}: {s}\n", .{ c[0], c[1], diag.text() });
            return error.TestUnexpectedResult;
        }
    }
}
