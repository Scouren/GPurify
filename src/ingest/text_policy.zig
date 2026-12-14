//! Label text policy (`layout text_cut`, `layout text_replace`, `layout
//! text_numeric`, catalog LVS-001, report id L06): each placed label's text
//! is cut at the first of the cut characters, then each replaced character
//! becomes the replacement, and a text left empty, or all digits under
//! `text_numeric ignore`, names no net and is dropped, before the labels
//! bind. In: a `Provenance`'s placed labels, the string table and the
//! policy. Out: the labels renamed or dropped in place.
//!
//! Contents:
//! - `pub const TextPolicy = struct`, `TextPolicy.isPlain(t: TextPolicy) bool`
//! - `pub fn applyTextPolicy(arena: Allocator, p: *Provenance, strings: *StrTable, policy: TextPolicy) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrTable = geom.StrTable;
const Provenance = @import("provenance.zig").Provenance;

/// What the `layout text_*` statements ask of every label's text.
pub const TextPolicy = struct {
    /// A text ends before the first of these characters (`text_cut`).
    cut: []const u8 = "",
    /// Each of these characters becomes `replace_with` (`text_replace`).
    replace: []const u8 = "",
    replace_with: u8 = '_',
    /// An all-digit text names no net (`text_numeric ignore`).
    numeric_ignored: bool = false,

    /// Whether the policy leaves every text as placed.
    pub fn isPlain(t: TextPolicy) bool {
        return t.cut.len == 0 and t.replace.len == 0 and !t.numeric_ignored;
    }
};

/// Applies `policy` to every placed label of `p`, interning each new text
/// in `strings` (`arena`), keeping the rows' order. Run before
/// `stripColons` and `resolveLabels`.
pub fn applyTextPolicy(arena: Allocator, p: *Provenance, strings: *StrTable, policy: TextPolicy) Allocator.Error!void {
    if (policy.isPlain()) return;
    assert(std.mem.indexOfScalar(u8, policy.replace, policy.replace_with) == null);
    const before = p.placed.len;
    var buf: std.ArrayList(u8) = .empty;
    var kept: usize = 0;
    for (0..before) |row| {
        var label = p.placed.get(row);
        const text = strings.resolve(label.name);
        const end = std.mem.indexOfAny(u8, text, policy.cut) orelse text.len;
        buf.clearRetainingCapacity();
        try buf.appendSlice(arena, text[0..end]);
        for (buf.items) |*c| {
            if (std.mem.indexOfScalar(u8, policy.replace, c.*) != null) c.* = policy.replace_with;
        }
        if (buf.items.len == 0) continue;
        if (policy.numeric_ignored and allDigits(buf.items)) continue;
        if (!std.mem.eql(u8, buf.items, text)) label.name = try strings.intern(arena, buf.items);
        p.placed.set(kept, label);
        kept += 1;
    }
    p.placed.shrinkRetainingCapacity(kept);
    assert(p.placed.len <= before);
}

// ---- private ----

fn allDigits(text: []const u8) bool {
    for (text) |c| if (!std.ascii.isDigit(c)) return false;
    return text.len > 0;
}

// ---- tests ----

test "a label's text is cut, replaced, and dropped when nothing or digits are left" {
    // Oracle: the statements' definitions, worked by hand: cut at `;`,
    // `<` and `>` become `_`, all-digit texts ignored. `A;x` is `A`,
    // `d<3>` is `d_3_`, `;x` and `42` and `4;2` are dropped, `B` stays.
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: StrTable = .empty;
    var p: Provenance = .{};
    const texts = [_][]const u8{ "A;x", "d<3>", ";x", "42", "B", "4;2" };
    for (texts, 0..) |t, k| try p.placed.append(arena, .{ .x = @intCast(k), .y = 0, .layer = @fromBackingInt(0), .name = try strings.intern(arena, t) });
    try applyTextPolicy(arena, &p, &strings, .{ .cut = ";", .replace = "<>", .replace_with = '_', .numeric_ignored = true });
    const want = [_][]const u8{ "A", "d_3_", "B" };
    try std.testing.expectEqual(want.len, p.placed.len);
    for (want, p.placed.items(.name)) |w, got| try std.testing.expectEqualStrings(w, strings.resolve(got));
    try std.testing.expectEqualSlices(geom.Dbu, &.{ 0, 1, 4 }, p.placed.items(.x));
}

test "a plain policy leaves every label as placed" {
    // Oracle: the statements' defaults: nothing stated changes no text.
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strings: StrTable = .empty;
    var p: Provenance = .{};
    for ([_][]const u8{ "42", "A;x", "" }) |t| try p.placed.append(arena, .{ .x = 0, .y = 0, .layer = @fromBackingInt(0), .name = try strings.intern(arena, t) });
    try applyTextPolicy(arena, &p, &strings, .{});
    try std.testing.expectEqual(3, p.placed.len);
    try std.testing.expectEqualStrings("A;x", strings.resolve(p.placed.items(.name)[1]));
}
