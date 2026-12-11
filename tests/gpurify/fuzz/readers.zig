//! The fuzz oracles of the Verilog reader (with its preprocessor) and the
//! layer-map reader (plain text and KLayout's XML subset): raw bytes →
//! each reader under a memory limit → its laws, an error naming the input
//! when broken. Any bytes in: a refusal or a result that keeps the laws,
//! never a crash, a leak or more memory than the limit.
//!
//! Contents:
//! - `pub fn verilog(gpa: Allocator, data: []const u8) !void`
//! - `pub fn layerMap(gpa: Allocator, data: []const u8) !void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const nl = ingest.netlist;
const Netlist = nl.Netlist;
const layermap = ingest.layermap;
const fuzz = @import("root.zig");
const ensure = fuzz.ensure;

/// The library a Verilog input is read over, the Verilog tests' own: an
/// inverter and a cell with a bus port.
const cells =
    \\.subckt INV A Y VDD VSS
    \\M0 Y A VSS VSS nfet
    \\M1 Y A VDD VDD pfet
    \\.ends
    \\.subckt REG D[1] D[0] Q VDD VSS
    \\M0 Q D[1] VSS VSS nfet
    \\M1 Q D[0] VDD VDD pfet
    \\.ends
    \\
;

/// A constant's bits tie to the library's rails.
const verilog_options: nl.Options = .{ .tie_low = "VSS", .tie_high = "VDD" };

/// An allocator that refuses past a byte limit, and finds leaks.
const Limited = std.heap.DebugAllocator(.{ .enable_memory_limit = true, .thread_safe = false });

/// Every column of a `Netlist`, each an `ArrayList`.
const columns = @typeInfo(Netlist).@"struct".field_names;

/// What one Verilog read gave: its refusal, or the rows it appended as
/// text (names resolved, so two reads compare).
const Outcome = union(enum) { refused: anyerror, read: []const u8 };

/// `readVerilogInto` over `cells`, then the same text with every line
/// break doubled.
///
/// Oracles: within 4 times the reader's own working budget for the text
/// (`verilogArenaBudget`), no leak; a refusal leaves the library as it
/// was and names a line of the input; an accepted read's tables are well
/// formed (`wellFormed`); and, for text without a `\` (an escaped name or
/// a continued line ends at a line break), doubling every line break
/// changes no refusal and no row, as only directives and `//` comments
/// end at one.
pub fn verilog(gpa: Allocator, data: []const u8) !void {
    const first = try verilogLimited(gpa, data);
    defer if (first == .read) gpa.free(first.read);
    if (std.mem.indexOfScalar(u8, data, '\\') != null) return;
    if (first == .refused and first.refused == error.TooLarge) return;
    const doubled = try std.mem.replaceOwned(u8, gpa, data, "\n", "\n\n");
    defer gpa.free(doubled);
    const second = try verilogLimited(gpa, doubled);
    defer if (second == .read) gpa.free(second.read);
    switch (first) {
        .refused => |err| try ensure(second == .refused and second.refused == err, "{t} read, its line breaks doubled, as {s}", .{ err, if (second == .read) "accepted" else @errorName(second.refused) }),
        .read => |rows| try ensure(second == .read and std.mem.eql(u8, rows, second.read), "its line breaks doubled, the read changed:\n{s}\nto\n{s}", .{ rows, if (second == .read) second.read else @errorName(second.refused) }),
    }
}

/// Each of the three formats reads `data`.
///
/// Oracles: within 256 B a byte and 1 MiB, no leak; a refusal names a line
/// of the input; an accepted map names each pair once and each name once,
/// every row on a line of the input; the map agrees with itself as a deck
/// (`checkDeck`) and conflicts with a deck that moves one row's datatype;
/// it written as a `.lyp` reads back to the same rows, and, when no name
/// holds a blank or `#`, written as text too (round trips).
pub fn layerMap(gpa: Allocator, data: []const u8) !void {
    for ([_]layermap.Format{ .text, .lyp, .lyt }) |format| {
        var limited: Limited = .init;
        limited.requested_memory_limit = 256 * data.len + (1 << 20);
        const result = layerMapAs(limited.allocator(), gpa, data, format);
        const leaked = limited.deinit() == .leak;
        result catch |err| {
            if (err == error.OutOfMemory) try ensure(false, "{t}: more than {d} bytes for {d} bytes of input", .{ format, 256 * data.len + (1 << 20), data.len });
            return err;
        };
        try ensure(!leaked, "{t}: a leak", .{format});
    }
}

// ---- private ----

/// One Verilog read under the memory limit, its outcome in `gpa`.
fn verilogLimited(gpa: Allocator, text: []const u8) !Outcome {
    const limit = 4 * nl.verilogArenaBudget(text.len) + (16 << 20);
    var limited: Limited = .init;
    limited.requested_memory_limit = limit;
    const result = verilogOnce(limited.allocator(), gpa, text);
    const leaked = limited.deinit() == .leak;
    const got = result catch |err| {
        if (err == error.OutOfMemory) try ensure(false, "more than {d} bytes for {d} bytes of Verilog", .{ limit, text.len });
        return err;
    };
    errdefer if (got == .read) gpa.free(got.read);
    try ensure(!leaked, "a leak", .{});
    return got;
}

fn verilogOnce(a: Allocator, out: Allocator, text: []const u8) !Outcome {
    var strings: StrTable = .empty;
    defer strings.deinit(a);
    var diag: nl.Diagnostic = .{};
    var n = try nl.readSpice(a, cells, &strings, &.{}, &diag);
    defer n.deinit(a);
    const before = lengths(&n);
    const rows = nl.readVerilogInto(a, &.{text}, &strings, &n, verilog_options, &diag) catch |err| {
        if (err == error.OutOfMemory) return err;
        const after = lengths(&n);
        try ensure(std.mem.eql(usize, &before, &after), "{t} changed the library's tables", .{err});
        try ensure(diag.line <= lineCount(text), "{t} at line {d} of {d}", .{ err, diag.line, lineCount(text) });
        return .{ .refused = err };
    };
    try ensure(rows[0] == before[0] and rows[1] == n.subcktCount(), "rows [{d}, {d}) of {d}, the library {d}", .{ rows[0], rows[1], n.subcktCount(), before[0] });
    try wellFormed(&n, rows);
    return .{ .read = try rowsText(out, &n, &strings, rows) };
}

/// Every column's length, `subckt_name` first.
fn lengths(n: *const Netlist) [columns.len]usize {
    var out: [columns.len]usize = undefined;
    inline for (columns, &out) |name, *o| o.* = @field(n, name).items.len;
    return out;
}

fn lineCount(text: []const u8) usize {
    return std.mem.count(u8, text, "\n") + 1;
}

/// The tables `flattenTop` and LVS index without checking: every CSR
/// column one longer than its table, starting at 0, never falling, ending
/// at its column's length; every net, port and callee in range; a port's
/// net and an instance's nets in their own subcircuit; an instance with
/// one net per port of its callee; the global nets ascending; and the
/// Verilog rows holding instances only.
fn wellFormed(n: *const Netlist, rows: [2]u32) !void {
    const subckts = n.subcktCount();
    const nets = n.net_name.items.len;
    const instances = n.instance_of.items.len;
    try csr("subckt_port_start", n.subckt_port_start.items, subckts, n.port_net.items.len);
    try csr("subckt_device_start", n.subckt_device_start.items, subckts, n.device_model.items.len);
    if (instances > 0 or n.instance_net_start.items.len > 0) try csr("instance_net_start", n.instance_net_start.items, instances, n.instance_net.items.len);
    try ensure(n.net_subckt.items.len == nets and n.instance_subckt.items.len == instances and n.instance_name.items.len == instances, "a table's columns differ in length", .{});
    for (0..subckts) |s| for (n.portsOf(@fromBackingInt(@as(u32, @intCast(s))))) |p| {
        try ensure(@backingInt(p) < nets and @backingInt(n.net_subckt.items[@backingInt(p)]) == s, "subcircuit {d}: port net {d} not its own", .{ s, @backingInt(p) });
    };
    for (n.instance_of.items, n.instance_subckt.items, 0..) |callee, caller, k| {
        try ensure(@backingInt(callee) < subckts and @backingInt(caller) < subckts, "instance {d}: subcircuit out of range", .{k});
        const own = n.instance_net.items[n.instance_net_start.items[k]..n.instance_net_start.items[k + 1]];
        try ensure(own.len == n.portsOf(callee).len, "instance {d}: {d} nets on {d} ports", .{ k, own.len, n.portsOf(callee).len });
        for (own) |net| try ensure(@backingInt(net) < nets and n.net_subckt.items[@backingInt(net)] == caller, "instance {d}: net {d} not its caller's", .{ k, @backingInt(net) });
    }
    for (rows[0]..rows[1]) |row| {
        const devices = n.devicesOf(@fromBackingInt(@as(u32, @intCast(row))));
        try ensure(devices[0] == devices[1], "module row {d} holds devices", .{row});
    }
    const globals = n.global_net.items;
    for (0..globals.len -| 1) |k| try ensure(@backingInt(globals[k]) < @backingInt(globals[k + 1]), "the global nets out of order", .{});
}

fn csr(name: []const u8, starts: []const u32, rows: usize, total: usize) !void {
    try ensure(starts.len == rows + 1 and starts[0] == 0 and starts[rows] == total, "{s}: {d} starts for {d} rows, last of {d}", .{ name, starts.len, rows, total });
    for (0..starts.len -| 1) |k| try ensure(starts[k] <= starts[k + 1], "{s} falls at {d}", .{ name, k + 1 });
}

/// Rows `[first, end)` as text: each subcircuit's name and port nets, then
/// each of its instances' name, callee and nets; then the global nets.
fn rowsText(out: Allocator, n: *const Netlist, strings: *const StrTable, rows: [2]u32) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(out);
    for (rows[0]..rows[1]) |row| {
        const s: nl.SubcktId = @fromBackingInt(@as(u32, @intCast(row)));
        try text.print(out, "{s}:", .{strings.resolve(n.subckt_name.items[row])});
        for (n.portsOf(s)) |p| try text.print(out, " {s}", .{strings.resolve(n.net_name.items[@backingInt(p)])});
        try text.append(out, '\n');
        for (n.instance_subckt.items, 0..) |caller, k| if (caller == s) {
            const callee = n.instance_of.items[k];
            try text.print(out, "  {s} {s}:", .{ strings.resolve(n.instance_name.items[k]), strings.resolve(n.subckt_name.items[@backingInt(callee)]) });
            for (n.instance_net.items[n.instance_net_start.items[k]..n.instance_net_start.items[k + 1]]) |net| try text.print(out, " {s}", .{strings.resolve(n.net_name.items[@backingInt(net)])});
            try text.append(out, '\n');
        };
    }
    for (n.global_net.items) |g| try text.print(out, "global {s}\n", .{strings.resolve(g)});
    return text.toOwnedSlice(out);
}

/// One format's read of `data` and its laws; see `layerMap`.
fn layerMapAs(a: Allocator, gpa: Allocator, data: []const u8, format: layermap.Format) !void {
    var state: std.heap.ArenaAllocator = .init(a);
    defer state.deinit();
    const arena = state.allocator();
    var map: layermap.Map = .{};
    var diag: layermap.Diagnostic = .{};
    const lines = lineCount(data);
    layermap.readInto(arena, data, format, &map, &diag) catch |err| {
        if (err == error.OutOfMemory) return err;
        try ensure(diag.line >= 1 and diag.line <= lines, "{t} {t} at line {d} of {d}: {s}", .{ format, err, diag.line, lines, diag.text() });
        return;
    };
    const rows = map.name.items.len;
    for (map.name.items, map.line.items) |name, line| try ensure(name.len > 0 and line >= 1 and line <= lines, "{t}: row {s} on line {d} of {d}", .{ format, name, line, lines });
    try distinct(gpa, &map, format);
    const pairs = try arena.alloc([2]u16, rows);
    for (pairs, map.layer.items, map.datatype.items) |*p, l, d| p.* = .{ l, d };
    try selfCheck(&map, pairs, &diag, format);
    // A `.lyp` holds any name; plain text one with no blank and no `#`.
    var lyp: std.ArrayList(u8) = .empty;
    try lyp.appendSlice(arena, "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<layer-properties>\n");
    var plain: std.ArrayList(u8) = .empty;
    var plain_ok = true;
    for (map.name.items, pairs) |name, p| {
        try lyp.print(arena, " <properties>\n  <source>{d}/{d}@1</source>\n  <name>", .{ p[0], p[1] });
        for (name) |c| switch (c) {
            '&' => try lyp.appendSlice(arena, "&amp;"),
            '<' => try lyp.appendSlice(arena, "&lt;"),
            '>' => try lyp.appendSlice(arena, "&gt;"),
            '"' => try lyp.appendSlice(arena, "&quot;"),
            '\'' => try lyp.appendSlice(arena, "&apos;"),
            else => try lyp.append(arena, c),
        };
        try lyp.appendSlice(arena, "</name>\n </properties>\n");
        plain_ok = plain_ok and std.mem.indexOfAny(u8, name, " \t\r\n#") == null;
        try plain.print(arena, "{s} drawing {d} {d}\n", .{ name, p[0], p[1] });
    }
    try lyp.appendSlice(arena, "</layer-properties>\n");
    try sameRows(arena, &map, lyp.items, .lyp, format);
    if (plain_ok) try sameRows(arena, &map, plain.items, .text, format);
}

/// Every name once and every pair once.
fn distinct(gpa: Allocator, map: *const layermap.Map, format: layermap.Format) !void {
    const names = try gpa.dupe([]const u8, map.name.items);
    defer gpa.free(names);
    std.mem.sort([]const u8, names, {}, lessText);
    for (0..names.len -| 1) |k| try ensure(!std.mem.eql(u8, names[k], names[k + 1]), "{t}: the name {s} twice", .{ format, names[k] });
    const keys = try gpa.alloc(u32, map.layer.items.len);
    defer gpa.free(keys);
    for (keys, map.layer.items, map.datatype.items) |*k, l, d| k.* = @as(u32, l) << 16 | d;
    std.mem.sort(u32, keys, {}, std.sort.asc(u32));
    for (0..keys.len -| 1) |k| try ensure(keys[k] != keys[k + 1], "{t}: the pair {d}/{d} twice", .{ format, keys[k] >> 16, keys[k] & 0xffff });
}

/// The map as a deck agrees with itself; one datatype moved conflicts.
fn selfCheck(map: *const layermap.Map, pairs: [][2]u16, diag: *layermap.Diagnostic, format: layermap.Format) !void {
    layermap.checkDeck(map, map.name.items, pairs, diag) catch |err| {
        try ensure(false, "{t}: the map against itself: {t} {s}", .{ format, err, diag.text() });
    };
    if (pairs.len == 0) return;
    pairs[0][1] +%= 1;
    defer pairs[0][1] -%= 1;
    const moved = layermap.checkDeck(map, map.name.items, pairs, diag);
    try ensure(moved == error.Conflict, "{t}: a moved datatype did not conflict", .{format});
}

/// `text`, read as `as`, gives the rows of `map` in order.
fn sameRows(arena: Allocator, map: *const layermap.Map, text: []const u8, as: layermap.Format, from: layermap.Format) !void {
    var back: layermap.Map = .{};
    var diag: layermap.Diagnostic = .{};
    layermap.readInto(arena, text, as, &back, &diag) catch |err| {
        if (err == error.OutOfMemory) return err;
        try ensure(false, "{t} written as {t} is refused: {t} line {d}: {s}", .{ from, as, err, diag.line, diag.text() });
    };
    try ensure(back.name.items.len == map.name.items.len, "{t} written as {t}: {d} rows read back, {d} written", .{ from, as, back.name.items.len, map.name.items.len });
    for (map.name.items, back.name.items, 0..) |w, g, k| {
        const same = std.mem.eql(u8, w, g) and map.layer.items[k] == back.layer.items[k] and map.datatype.items[k] == back.datatype.items[k];
        try ensure(same, "{t} written as {t}: row {d} {s} {d}/{d} reads back as {s} {d}/{d}", .{ from, as, k, w, map.layer.items[k], map.datatype.items[k], g, back.layer.items[k], back.datatype.items[k] });
    }
}

fn lessText(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}
