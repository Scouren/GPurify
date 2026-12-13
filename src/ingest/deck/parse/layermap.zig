//! `layermap "file"` (F03): drawn layers taken from a GDS layer-map file
//! (`ingest.layermap`: a plain table, a KLayout `.lyp`, or a `.lyt` and
//! the `.lyp` it names), its path relative to the deck file that holds the
//! line, as `include` resolves one. Each row of the map is declared as
//! `layer <name> = gds(<layer>, <datatype>)` written at the line. A file
//! that cannot be read or is not a map is E3501; a name or a GDS pair
//! given two different ways, by the maps or by a map and a `layer` line,
//! is E3502; a layer the deck uses that neither a map nor a line declares
//! is E3503 (`Parser.anyLayerName`); a malformed line is E3504. The
//! language: docs/src/reference/deck/layermap.md.
//!
//! Contents:
//! - `pub fn layermap(p: *Parser, span: Span) PErr!void`
//! - `pub fn again(p: *Parser, name: parser.Ident, pair: [2]u16) PErr!bool`

const std = @import("std");
const assert = std.debug.assert;
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const Span = parser.Span;
const include = @import("../include.zig");
const lm = @import("../../layermap.zig");

/// The statement after `layermap` (`span` the keyword).
pub fn layermap(p: *Parser, span: Span) PErr!void {
    const t = p.peek();
    if (t.tok != .str) return p.failCode(.{ .start = span.start, .end = @max(span.end, t.end) }, .E3504, "`layermap` takes one file name in quotes: layermap \"tech.lyp\"", .{});
    _ = p.bump();
    const at: Span = .{ .start = t.start, .end = t.end };
    if (!p.lineEnd()) return p.failCode(.{ .start = span.start, .end = p.peek().end }, .E3504, "`layermap` takes one file name in quotes: layermap \"tech.lyp\"", .{});
    const from = if (p.segments.len == 0) "" else p.files[include.place(p.segments, t.start).file].name;
    const path = try include.relative(p.arena, from, p.src[t.start + 1 .. t.end - 1]);
    const before = p.map.name.items.len;
    const props = try read(p, at, path);
    if (props) |file| _ = try read(p, at, try include.relative(p.arena, path, file));
    for (before..p.map.name.items.len) |row| try declare(p, at, path, row);
    assert(p.out.layermaps.items.len > 0);
}

/// A `layer <name> = gds(..)` line, `name` on `pair`, after or before a
/// map gave the name or the pair: true when a map already declared it so
/// (the line adds nothing), E3502 when it gave either otherwise, false
/// when no map names either.
pub fn again(p: *Parser, name: parser.Ident, pair: [2]u16) PErr!bool {
    const by_name = p.map.find(name.name);
    const by_pair = p.map.findPair(pair[0], pair[1]);
    if (by_name == null and by_pair == null) return false;
    if (by_name != null and by_name == by_pair and p.isDrawn(name.name)) return true;
    const row = by_name orelse by_pair.?;
    return p.failCode(name.span, .E3502, "`{s}` = gds({d}, {d}) here, but the layer map gives {s} = {d}/{d} (line {d})", .{ name.name, pair[0], pair[1], p.map.name.items[row], p.map.layer.items[row], p.map.datatype.items[row], p.map.line.items[row] });
}

// ---- private ----

/// Reads the map file `path` (`at` the line's quoted name) into `p.map`;
/// returns the `.lyp` a `.lyt` names, as written.
fn read(p: *Parser, at: Span, path: []const u8) PErr!?[]const u8 {
    const file = for (p.files) |f| {
        if (f.kind == .layermap and std.mem.eql(u8, f.name, path)) break f;
    } else null;
    const text = (if (file) |f| f.text else null) orelse return p.failCode(at, .E3501, "cannot read the layer map {s}", .{path});
    var diag: lm.Diagnostic = .{};
    p.map.properties_file = null;
    lm.readInto(p.arena, text, lm.formatOf(path), &p.map, &diag) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Redefined => p.failCode(at, .E3502, "{s} line {d}: {s} gives a name or a GDS pair twice", .{ path, diag.line, diag.text() }),
        error.Unexpected, error.Unsupported, error.Conflict => p.failCode(at, .E3501, "{s} line {d}: not a layer map this reader takes ({t}): {s}", .{ path, diag.line, err, diag.text() }),
    };
    try p.out.layermaps.append(p.arena, path);
    const named = p.map.properties_file;
    p.map.properties_file = null;
    return named;
}

/// Declares map row `row` as a drawn layer, unless a `layer` line already
/// declared it the same way.
fn declare(p: *Parser, at: Span, path: []const u8, row: usize) PErr!void {
    const name = p.map.name.items[row];
    const pair: [2]u16 = .{ p.map.layer.items[row], p.map.datatype.items[row] };
    const line = p.map.line.items[row];
    for (p.out.layers.items) |l| {
        const same_name = std.mem.eql(u8, l.name, name);
        const same_pair = l.stream[0] == pair[0] and l.stream[1] == pair[1];
        if (same_name and same_pair) return;
        if (same_name or same_pair) return p.failCode(at, .E3502, "{s} line {d} gives {s} = {d}/{d}, but the deck declares {s} = gds({d}, {d})", .{ path, line, name, pair[0], pair[1], l.name, l.stream[0], l.stream[1] });
    }
    if (p.bound(name) != null or p.layers.contains(name)) return p.failCode(at, .E3502, "{s} line {d} gives the layer {s}, a name the deck already binds", .{ path, line, name });
    try p.out.layers.append(p.arena, .{ .name = name, .stream = pair });
    try p.layers.put(p.scratch, name, {});
}
