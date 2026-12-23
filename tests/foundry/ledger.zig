//! A foundry ledger (`tests/xcheck/<deck>.tsv`) → its rows, and the ways it
//! fails to give every rule of the shipped deck exactly one row. Ported
//! from tests/foundry/main.rs (`ledger`, `ledger_gaps`, `STATUSES`).
//!
//! A ledger row pairs our rule ids with the foundry's rule id (as its test
//! structures label it) and the foundry deck's report categories, under
//! one status. The direction of the two `*_missing` statuses is the side
//! that lacks the rule, as main.rs's row contract fixed it (`ours_missing`:
//! `ours` empty, `check` not; `theirs_missing`: the reverse).
//!
//! Contents:
//! - `pub const Status = enum`: a row's verdict, each member's definition.
//! - `pub const Row = struct`, `pub const Ledger = std.MultiArrayList(Row)`.
//! - `pub fn read(arena: Allocator, path: []const u8, text: []const u8, problems: *Problems) Allocator.Error!Ledger`:
//!   every row, each malformed line a problem.
//! - `pub fn gapsInto(arena: Allocator, deck: []const u8, ledger: *const Ledger, problems: *Problems) !void`:
//!   each deck rule with no row or several, each row id the deck lacks.
//! - `pub fn statusesDefinedInto(arena: Allocator, path: []const u8, text: []const u8, problems: *Problems) Allocator.Error!void`:
//!   each status the header comment does not define.
//! - `pub const Problems`: named failures, compared as a list.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const ingest = @import("ingest");

/// A row's verdict. `agrees` and `differs` are measured on every layout
/// the harness runs; the other three are never compared.
pub const Status = enum(u8) {
    /// Both sides have the rule, and on every structure compared both give
    /// the structure's verdict (a fail structure flagged, a pass structure
    /// and a library cell clean, a whole layout as the foundry deck finds
    /// it), and both or neither flag each structure drawn for another check.
    agrees,
    /// Both sides have the rule, and on some structure one side does not
    /// give its verdict, or one flags another check's structure alone; the
    /// note says how, and the differences and cross files list each.
    differs,
    /// The foundry deck reports `check`; GPurify's shipped deck has no rule
    /// for it (`ours` is `-`): ours is the side missing.
    ours_missing,
    /// GPurify's shipped deck has the rule; the foundry deck reports no
    /// category for it (`check` is `-`): theirs is the side missing. Its
    /// flags on the library cells are held to their own record.
    theirs_missing,
    /// Both sides have the rule but the harness does not compare them (an
    /// ERC rule, while it runs GPurify's DRC only; a structure the foundry
    /// draws for a run per cell); the note says why.
    not_comparable,
};

/// One ledger line; every slice points into the ledger text.
pub const Row = struct {
    /// Our rule ids (one foundry check our deck splits); empty for `-`.
    ours: []const []const u8,
    /// The rule id the foundry's test structures label it with.
    foundry: []const []const u8,
    /// The foundry deck's report categories for it; empty for `-`.
    checks: []const []const u8,
    status: Status,
    /// 1-based, for messages.
    line: u32,
};

pub const Ledger = std.MultiArrayList(Row);

/// Named failures, each one line; the harness fails unless it is empty.
pub const Problems = std.ArrayList([]const u8);

/// Bound on ledger lines: the largest ledger has 811.
const max_lines = 4096;

/// Reads every row after the column header. A line without five columns, a
/// status outside `Status`, or sides that contradict the status is a
/// problem, and the line is left out.
pub fn read(arena: Allocator, path: []const u8, text: []const u8, problems: *Problems) Allocator.Error!Ledger {
    var rows: Ledger = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var header = true;
    var n: u32 = 0;
    while (lines.next()) |line| {
        n += 1;
        assert(n <= max_lines);
        if (line.len == 0 or line[0] == '#') continue;
        if (header) {
            header = false;
            continue;
        }
        var f: [5][]const u8 = undefined;
        var cols = std.mem.splitScalar(u8, line, '\t');
        var k: usize = 0;
        while (cols.next()) |c| : (k += 1) if (k < f.len) {
            f[k] = c;
        };
        if (k != f.len) {
            try problems.append(arena, try std.fmt.allocPrint(arena, "{s}:{d}: {d} columns, not 5", .{ path, n, k }));
            continue;
        }
        const status = std.meta.stringToEnum(Status, f[3]) orelse {
            try problems.append(arena, try std.fmt.allocPrint(arena, "{s}:{d}: status {s}", .{ path, n, f[3] }));
            continue;
        };
        const row: Row = .{ .ours = try ids(arena, f[0]), .foundry = try ids(arena, f[1]), .checks = try ids(arena, f[2]), .status = status, .line = n };
        const sides_ok = switch (status) {
            .ours_missing => row.ours.len == 0 and row.checks.len != 0,
            .theirs_missing => row.ours.len != 0 and row.checks.len == 0,
            else => row.ours.len != 0 and row.checks.len != 0,
        };
        if (!sides_ok) {
            try problems.append(arena, try std.fmt.allocPrint(arena, "{s}:{d}: {t} with ours `{s}` and check `{s}`", .{ path, n, status, f[0], f[2] }));
            continue;
        }
        try rows.append(arena, row);
    }
    assert(rows.len <= n);
    return rows;
}

/// Appends a problem for each rule of `deck` (every `rule` statement, DRC
/// and ERC) in no row or in several, and each row id the deck lacks.
pub fn gapsInto(arena: Allocator, deck: []const u8, ledger: *const Ledger, problems: *Problems) !void {
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const parsed = try ingest.deck.parseDeck(arena, arena, deck, try .init(1000), &strings, &diag);
    var seen: std.StringArrayHashMapUnmanaged(u32) = .empty;
    for (ledger.items(.ours)) |list| for (list) |id| {
        const slot = try seen.getOrPutValue(arena, id, 0);
        slot.value_ptr.* += 1;
    };
    const before = problems.items.len;
    for (parsed.rules.spec) |spec| {
        const id = strings.resolve(spec.id);
        const rows = if (seen.fetchSwapRemove(id)) |kv| kv.value else 0;
        if (rows == 1) continue;
        try problems.append(arena, if (rows == 0)
            try std.fmt.allocPrint(arena, "rule {s} has no ledger row", .{id})
        else
            try std.fmt.allocPrint(arena, "rule {s} is in {d} ledger rows", .{ id, rows }));
    }
    for (seen.keys()) |id| try problems.append(arena, try std.fmt.allocPrint(arena, "ledger names {s}, which the deck lacks", .{id}));
    assert(problems.items.len >= before);
}

/// Appends a problem for each `Status` member the ledger's header comment
/// does not define on a line of its own (`#     <status>  <definition>`).
pub fn statusesDefinedInto(arena: Allocator, path: []const u8, text: []const u8, problems: *Problems) Allocator.Error!void {
    const header = text[0 .. std.mem.indexOf(u8, text, "\nours\t") orelse 0];
    assert(header.len <= text.len);
    for (std.enums.values(Status)) |status| {
        const tag = try std.fmt.allocPrint(arena, "\n#     {t} ", .{status});
        if (std.mem.indexOf(u8, header, tag) == null)
            try problems.append(arena, try std.fmt.allocPrint(arena, "{s}: the header does not define `{t}`", .{ path, status }));
    }
}

// ---- private ----

/// A space-separated id list; `-` is the empty list.
fn ids(arena: Allocator, field: []const u8) Allocator.Error![]const []const u8 {
    if (std.mem.eql(u8, field, "-")) return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, field, ' ');
    while (it.next()) |id| try out.append(arena, id);
    assert(out.items.len <= field.len);
    return out.items;
}
