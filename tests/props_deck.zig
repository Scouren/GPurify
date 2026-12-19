//! The shipped decks' fixed device measures re-expressed as property
//! programs (L11): the main oracle's deck rewrite, shared by the check
//! and gpurify suites. Only std: both suites import it.
//!
//! Contents:
//! - `pub const fixed_macros`, `pub fn reExpressed(a: Allocator, text: []const u8) ![]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The re-expression of every fixed measure the shipped decks' box
/// recognisers make (check/topology/device.zig `emitDevice`), as macros.
pub const fixed_macros =
    \\properties fixed_mos() (w = width(seed), l = length(seed), nf = 1, area = area(seed), perim = perimeter(seed), as = area(source) / shared(source), ad = area(drain) / shared(drain), ps = perimeter(source) / shared(source), pd = perimeter(drain) / shared(drain))
    \\properties fixed_finned(fins) (nfin = count(fins), l = length(seed), nf = 1, area = area(seed), perim = perimeter(seed), as = area(source) / shared(source), ad = area(drain) / shared(drain), ps = perimeter(source) / shared(source), pd = perimeter(drain) / shared(drain))
    \\properties fixed_resistor() (w = width(seed), l = length(seed), area = area(seed), perim = perimeter(seed))
    \\properties fixed_bjt() (area = area(seed), perim = perimeter(seed), ae = area(emitter), pe = perimeter(emitter))
    \\properties fixed_plain() (area = area(seed), perim = perimeter(seed))
    \\
;

/// `text` with `fixed_macros` before its first `device` line and every
/// `device` line calling the macro of its kind.
pub fn reExpressed(a: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (!std.mem.startsWith(u8, trimmed, "device ")) {
            try out.appendSlice(a, line);
            try out.append(a, '\n');
            continue;
        }
        if (first) try out.appendSlice(a, fixed_macros);
        first = false;
        // A comment ends the line's statement.
        const code = if (std.mem.indexOfScalar(u8, trimmed, '#')) |h| std.mem.trimEnd(u8, trimmed[0..h], " ") else trimmed;
        var words = std.mem.tokenizeScalar(u8, code, ' ');
        _ = words.next();
        const kind = words.next().?;
        const call: []const u8 = if (std.mem.eql(u8, kind, "mos")) blk: {
            if (std.mem.indexOf(u8, code, " fins ")) |at| {
                var rest = std.mem.tokenizeScalar(u8, code[at + " fins ".len ..], ' ');
                break :blk try std.fmt.allocPrint(a, "fixed_finned({s})", .{rest.next().?});
            }
            break :blk "fixed_mos()";
        } else if (std.mem.eql(u8, kind, "resistor")) "fixed_resistor()" else if (std.mem.eql(u8, kind, "bjt")) "fixed_bjt()" else "fixed_plain()";
        try out.print(a, "{s} properties {s}\n", .{ code, call });
    }
    return out.items;
}
