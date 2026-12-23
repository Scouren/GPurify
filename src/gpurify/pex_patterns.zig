//! The deck's pattern capacitance tables as extract's columns, and which
//! nets the field solver takes instead of them (P01, P04). In: the deck's
//! `pex_patterns`, `pex_pattern` and `pex_field` lines, the extracted
//! shapes. Out: a validated `extract.pattern.Table`, the field-solved nets
//! with the reason each was sent, and the notes the parasitic files carry.
//!
//! The tables hold for the stack they were characterised on: a deck whose
//! stack, or a corner whose stack, hashes otherwise is refused, never read
//! with another stack's numbers. A net goes to the field solver when
//! `--quasistatic` or `pex_field nets` names it, when it is drawn on a
//! `pex_field layers` layer (device and middle-of-line layers), or, under
//! `pex_field uncovered`, when the tables do not cover it
//! (`extract.pattern.pieces.Reason`); every other net takes the tables.
//!
//! Contents:
//! - `pub const Tables = struct { table, hash, solver, error_bound }`
//! - `pub const Found = union(enum) { none, refused, tables }`, `pub fn tablesOf(arena: Allocator, loaded: *const Loaded, stack: extract.Stack) Allocator.Error!Found`
//! - `pub fn stackRefusal(arena: Allocator, t: *const Tables, stack: extract.Stack) Allocator.Error!?[]const u8`
//! - `pub const Engine = struct { nets, notes }`
//! - `pub fn engineInto(scratch: Allocator, arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, problem: extract.analytical.Problem, named: []const u32, out: *Engine, why: *[]const u8) Allocator.Error!bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const extract = @import("extract");
const pattern = extract.pattern;
const Table = pattern.Table;
const Flag = pattern.pieces.Flag;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const unplaced = @import("unplaced.zig");

/// The deck's tables, validated, and their provenance.
pub const Tables = struct {
    table: Table,
    /// The stack hash `gpurify characterise` solved them on.
    hash: []const u8,
    solver: []const u8,
    error_bound: f64,
};

/// What the deck's tables come to: none stated, refused with why, or
/// valid.
pub const Found = union(enum) { none, refused: []const u8, tables: Tables };

/// The field-solved nets, ascending and unique, and one note per engine
/// decision, for the parasitic files' headers.
pub const Engine = struct {
    nets: []const u32 = &.{},
    notes: []const []const u8 = &.{},
};

/// Why one net is field solved.
const Why = struct {
    kind: enum { none, quasistatic, named, layer, uncovered },
    layer: LayerId = @fromBackingInt(0),
    flag: pattern.pieces.Reason = .layer,

    fn text(w: Why, arena: Allocator, loaded: *const Loaded, t: ?Table) Allocator.Error![]const u8 {
        return switch (w.kind) {
            .none => unreachable, // only field-solved nets are named
            .quasistatic => "named by --quasistatic",
            .named => "named by pex_field nets",
            .layer => try std.fmt.allocPrint(arena, "drawn on {s}, a pex_field layer", .{layerName(loaded, w.layer)}),
            .uncovered => try std.fmt.allocPrint(arena, "not covered by the pattern tables ({s})", .{try flagText(arena, loaded, t.?, .{ .net = 0, .layer = w.layer, .reason = w.flag })}),
        };
    }
};

/// The deck's `pex_pattern` rows as columns in `arena`, validated against
/// `stack` (`pattern.table.validate`) and its hash; `pex_field uncovered`
/// with no tables is refused too.
pub fn tablesOf(arena: Allocator, loaded: *const Loaded, stack: extract.Stack) Allocator.Error!Found {
    const deck = &loaded.deck.deck;
    const rows = &deck.pex_models.patterns;
    if (!rows.any()) {
        if (deck.pex_models.field.uncovered) return .{ .refused = "pex_field uncovered: the deck states no pex_pattern tables, so no net is covered by them" };
        return .none;
    }
    const provenance = rows.provenance orelse return .{ .refused = "pex_pattern: the deck states no pex_patterns line, so the tables' stack and solver are unknown; write them with `gpurify characterise`" };
    const n = rows.layer.items.len;
    const layer = try arena.alloc(LayerId, n);
    const width = try arena.alloc(f64, n);
    const area = try arena.alloc(f64, n);
    const fringe = try arena.alloc(f64, n);
    const end = try arena.alloc(f64, n);
    const start = try arena.alloc(u32, n + 1);
    const m = rows.spacing.items.len;
    const spacing = try arena.alloc(f64, m);
    const coupling = try arena.alloc(f64, m);
    const shielded = try arena.alloc(f64, m);
    // The deck lowered every name to a conductor (lower/tables.zig).
    start[0] = 0;
    var at: u32 = 0;
    for (rows.layer.items, 0..) |row, r| {
        layer[r] = deck.layers.id(&loaded.strings, row.layer).?;
        width[r] = row.width_nm;
        area[r] = row.area_af_um2;
        fringe[r] = row.fringe_af_um;
        end[r] = row.corner_af;
        for (rows.spacing.items) |s| if (std.mem.eql(u8, s.layer, row.layer)) {
            spacing[at] = s.spacing_nm;
            coupling[at] = s.coupling_af_um;
            shielded[at] = s.fringe_af_um;
            at += 1;
        };
        start[r + 1] = at;
    }
    assert(at == m);
    const p = rows.pair.items.len;
    const upper = try arena.alloc(u16, p);
    const lower = try arena.alloc(u16, p);
    const plate = try arena.alloc(f64, p);
    const down = try arena.alloc(f64, p);
    const up = try arena.alloc(f64, p);
    const under = try arena.alloc(f64, p);
    const corner = try arena.alloc(f64, p);
    const corner_upper = try arena.alloc(f64, p);
    const corner_lower = try arena.alloc(f64, p);
    for (rows.pair.items, 0..) |row, i| {
        upper[i] = rowNamed(rows, row.upper);
        lower[i] = rowNamed(rows, row.lower);
        plate[i] = row.area_af_um2;
        down[i] = row.down_af_um;
        up[i] = row.up_af_um;
        under[i] = row.under_af_um;
        corner[i] = row.corner_af;
        corner_upper[i] = row.corner_upper_af;
        corner_lower[i] = row.corner_lower_af;
    }
    const t: Table = .{ .layer = layer, .width_nm = width, .area_af_um2 = area, .fringe_af_um = fringe, .end_af = end, .spacing_start = start, .spacing_nm = spacing, .coupling_af_um = coupling, .shielded_af_um = shielded, .pair_upper = upper, .pair_lower = lower, .plate_af_um2 = plate, .down_af_um = down, .up_af_um = up, .under_af_um = under, .corner_af = corner, .corner_upper_af = corner_upper, .corner_lower_af = corner_lower };
    var refused: LayerId = @fromBackingInt(0);
    pattern.table.validate(t, stack, &refused) catch |err| {
        const name = loaded.strings.resolve(deck.layers.name(refused));
        return .{ .refused = try std.fmt.allocPrint(arena, "pex_pattern {s}: {s}", .{ name, switch (err) {
            error.Unordered => "its spacings do not strictly ascend",
            error.Inverted => "a pair names it as the upper layer, but it is not above the lower layer in the stack",
            error.Undescribed => "no pex row gives it a positive thickness",
            error.Uneven => "the rows do not form one table",
            error.Incomplete => "it is above another table layer, and no pair row states the two",
        } }) };
    };
    const found: Tables = .{ .table = t, .hash = provenance.stack, .solver = provenance.solver, .error_bound = provenance.error_bound };
    if (try stackRefusal(arena, &found, stack)) |why| return .{ .refused = why };
    return .{ .tables = found };
}

/// The refusal when `stack` is not the one `t` was characterised on.
pub fn stackRefusal(arena: Allocator, t: *const Tables, stack: extract.Stack) Allocator.Error!?[]const u8 {
    const hash = pattern.table.stackHash(stack);
    if (std.mem.eql(u8, &hash, t.hash)) return null;
    return try std.fmt.allocPrint(arena, "pex_pattern tables were characterised on the stack hashing to {s}, and this stack hashes to {s}: their numbers are another stack's; rerun `gpurify characterise`", .{ t.hash, &hash });
}

/// The nets the field solver takes, and why, into `out` (`arena`): those
/// `named` (`--quasistatic`, ascending), those `pex_field nets` names, those
/// drawn on a `pex_field layers` layer, and under `pex_field uncovered` those
/// the tables (`problem.patterns`) do not cover; uncovered nets left to the
/// tables get a note too. False with `why` set on a name that is no one net
/// or a layer that is not valid geometry.
pub fn engineInto(scratch: Allocator, arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, problem: extract.analytical.Problem, named: []const u32, out: *Engine, why: *[]const u8) Allocator.Error!bool {
    const deck = &loaded.deck.deck;
    const policy = &deck.pex_models.field;
    const net_count = extracted.nets.netCount();
    // Per net: why it is field solved, or not (`none`).
    const reason = try scratch.alloc(Why, net_count);
    @memset(reason, .{ .kind = .none });
    for (named) |n| reason[n] = .{ .kind = .quasistatic };
    for (policy.nets.items) |name| {
        const pieces = if (loaded.strings.get(name)) |id| extracted.ports.netsOf(id) else &.{};
        if (pieces.len != 1) {
            why.* = try std.fmt.allocPrint(arena, "pex_field nets: {s} {s}{s}", .{ name, if (pieces.len == 0) "names no extracted net" else "labels disconnected nets, an open", if (pieces.len == 0) try unplaced.clause(arena, loaded, name) else "" });
            return false;
        }
        const n = @backingInt(pieces[0]);
        if (reason[n].kind == .none) reason[n] = .{ .kind = .named };
    }
    for (policy.layers.items) |name| {
        const layer = deck.layers.id(&loaded.strings, name).?;
        for (0..net_count) |n| if (reason[n].kind == .none) {
            for (problem.nets.polysOf(@intCast(n))) |poly| if (problem.store.polyLayer(poly) == layer) {
                reason[n] = .{ .kind = .layer, .layer = layer };
                break;
            };
        };
    }
    var notes: std.ArrayList([]const u8) = .empty;
    if (problem.patterns) |t| {
        var flags: std.ArrayList(Flag) = .empty;
        var refusal: extract.analytical.Refusal = .{};
        extract.analytical.patternFlagsInto(scratch, problem, t, &flags, &refusal) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                why.* = try std.fmt.allocPrint(arena, "layer {s}: not valid rectilinear geometry, so the pattern tables cannot cut it", .{loaded.strings.resolve(deck.layers.name(refusal.layer))});
                return false;
            },
        };
        const left = try scratch.alloc(bool, net_count);
        @memset(left, false);
        for (flags.items) |f| {
            if (reason[f.net].kind != .none or left[f.net]) continue;
            if (policy.uncovered) reason[f.net] = .{ .kind = .uncovered, .flag = f.reason, .layer = f.layer } else {
                left[f.net] = true;
                try notes.append(arena, try std.fmt.allocPrint(arena, "net {s} is not covered by the pattern tables ({s}) and keeps them: no `pex_field uncovered`", .{ try netName(arena, loaded, extracted, f.net), try flagText(arena, loaded, t, f) }));
            }
        }
        // `tablesOf` refused tables without provenance.
        const from = deck.pex_models.patterns.provenance.?;
        try notes.insert(arena, 0, try std.fmt.allocPrint(arena, "capacitance: pattern tables (stack {s}, solver {s}, error bound {d}) for every net not field solved", .{ from.stack, from.solver, from.error_bound }));
    }
    var nets: std.ArrayList(u32) = .empty;
    for (reason, 0..) |r, n| {
        if (r.kind == .none) continue;
        try nets.append(arena, @intCast(n));
        if (r.kind == .quasistatic and problem.patterns == null and !policy.any()) continue;
        try notes.append(arena, try std.fmt.allocPrint(arena, "net {s} field solved: {s}", .{ try netName(arena, loaded, extracted, @intCast(n)), try r.text(arena, loaded, problem.patterns) }));
    }
    out.* = .{ .nets = nets.items, .notes = notes.items };
    return true;
}

// ---- private ----

/// What a coverage flag says, naming the layer and the table's bound.
fn flagText(arena: Allocator, loaded: *const Loaded, t: Table, f: Flag) Allocator.Error![]const u8 {
    const name = layerName(loaded, f.layer);
    const row = pattern.table.rowOf(t, f.layer);
    return switch (f.reason) {
        .layer => std.fmt.allocPrint(arena, "drawn on {s}, which has no table row", .{name}),
        .narrow => std.fmt.allocPrint(arena, "a shape on {s} narrower than the table's {d}nm", .{ name, t.width_nm[row] }),
        .close => std.fmt.allocPrint(arena, "two shapes on {s} nearer than the table's first spacing {d}nm", .{ name, t.spacing_nm[t.spacing_start[row]] }),
        .beside => std.fmt.allocPrint(arena, "a shape on {s} beside a conductor on another table layer, neither over nor under it, which no pattern prices", .{name}),
    };
}

fn rowNamed(rows: anytype, name: []const u8) u16 {
    for (rows.layer.items, 0..) |row, r| if (std.mem.eql(u8, row.layer, name)) return @intCast(r);
    unreachable; // the deck lowered every pair layer to a width row
}

fn layerName(loaded: *const Loaded, layer: LayerId) []const u8 {
    return loaded.strings.resolve(loaded.deck.deck.layers.name(layer));
}

/// A net by its label, else by its number.
fn netName(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, net: u32) Allocator.Error![]const u8 {
    if (extracted.ports.nameOf(@fromBackingInt(net))) |id| return loaded.strings.resolve(id);
    return std.fmt.allocPrint(arena, "#{d}", .{net});
}
