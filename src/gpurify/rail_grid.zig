//! The supply grid of a run, for a third-party rail-analysis tool (P39):
//! a loaded and extracted design and its design intent → the `PowerGrid`
//! ERC builds for its IR-drop rules (catalog ERC-E8) and its solve, built
//! here the same way (`check.erc.power_extract.extractInto` over the
//! intent's supplies, feeds and budgets, `power_solve.solveInto`), and
//! written as a SPICE deck (export/rail.zig). New.
//!
//! Contents:
//! - `pub const Error = error{Refused} || Allocator.Error`
//! - `pub fn gridInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, grid: *PowerGrid, solution: *PowerSolution, why: *[]const u8) Error!void`
//! - `pub fn writeRail(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, w: *std.Io.Writer, why: *[]const u8) (Error || std.Io.Writer.Error)!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const erc = @import("check").erc;
const PowerGrid = erc.power_grid.PowerGrid;
const PowerSolution = erc.power_grid.PowerSolution;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const rail = @import("export/rail.zig");

/// `Refused`: no grid can be written; `why` says why.
pub const Error = error{Refused} || Allocator.Error;

/// The run's supply grid and its solve into `grid` and `solution` (fresh),
/// in `arena`. Refused: the design intent declares no supply, or the grid
/// cannot be extracted or solved (the solve's own error, named).
pub fn gridInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, grid: *PowerGrid, solution: *PowerSolution, why: *[]const u8) Error!void {
    var intent: erc.facts.IntentMap = .{};
    try erc.facts.resolveIntentInto(arena, if (loaded.intent) |*i| i else null, &extracted.ports, &extracted.nets, &intent);
    const deck = &loaded.deck.deck;
    const process: erc.power_grid.Process = .{ .grid = loaded.grid, .stack = &deck.stack, .connectivity = &deck.connectivity, .bridged = extracted.bridged.items };
    var diag: erc.power_grid.PowerDiag = .{};
    erc.power_extract.extractInto(arena, &loaded.store, &extracted.nets, &extracted.devices, &intent, .{}, process, grid, &diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => |e| return refuse(arena, why, "the supply grid cannot be extracted: {t}", .{e}),
    };
    if (grid.isEmpty()) return refuse(arena, why, "the design intent declares no supply a feed reaches, so there is no supply grid to write", .{});
    var scratch: erc.power_solve.SolveScratch = .{};
    erc.power_solve.solveInto(arena, grid, &scratch, solution, &diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => |e| return refuse(arena, why, "the supply grid cannot be solved: {t}", .{e}),
    };
}

/// The run's supply grid as a SPICE deck to `w`, each node's net under
/// its label; refused as `gridInto` refuses.
pub fn writeRail(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, w: *Writer, why: *[]const u8) (Error || Writer.Error)!void {
    var grid: PowerGrid = .{};
    var solution: PowerSolution = .{};
    try gridInto(arena, loaded, extracted, &grid, &solution, why);
    const net_name = try arena.alloc(?[]const u8, extracted.nets.netCount());
    for (net_name, 0..) |*name, n| name.* = if (extracted.ports.nameOf(@fromBackingInt(@intCast(n)))) |id| loaded.strings.resolve(id) else null;
    try rail.writeSpice(w, &grid, net_name, loaded.grid.dbu_per_um);
}

// ---- private ----

fn refuse(arena: Allocator, why: *[]const u8, comptime fmt: []const u8, args: anytype) Error {
    why.* = try std.fmt.allocPrint(arena, fmt, args);
    return error.Refused;
}
