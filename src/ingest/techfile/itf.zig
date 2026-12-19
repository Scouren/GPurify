//! Synopsys's Interconnect Technology Format, plain text → `Technology`,
//! and back. In: the file's text. Out: its rows (root.zig). Cites: the
//! ITF constructs as public write-ups show them (report P09's source);
//! the vendor's manual is not public, so the subset is what those show.
//!
//! The subset: `TECHNOLOGY = <name>`, `GLOBAL_TEMPERATURE = <°C>`;
//! `DIELECTRIC <name> { THICKNESS = <µm> ER = <k> }`;
//! `CONDUCTOR <name> { THICKNESS = <µm> [WMIN = <µm>] [SMIN = <µm>]
//! RPSQ = <Ω/sq> | RHO = <Ω·µm> [ETCH_VS_WIDTH_AND_SPACING { .. }]
//! [RHO_VS_WIDTH_AND_SPACING { .. }] }`, each table `{ WIDTHS { <µm> .. }
//! SPACINGS { <µm> .. } VALUES { .. } }`, values row-major by width (one
//! row per width, one column per spacing), an etch per side in µm that
//! narrows the conductor when positive;
//! `VIA <name> { FROM = <conductor> TO = <conductor> RPV = <Ω> [AREA =
//! <µm²>] [RPV_VS_AREA { (<µm²>, <Ω>) .. }] }`. Comments run from `$` to
//! the line's end. The stack is listed top-down: each dielectric sits on
//! the one listed after it, the last on the substrate, and a conductor's
//! bottom is the top of the dielectrics listed after it (a conductor adds
//! no height; it is embedded in the dielectrics above its bottom). Any
//! other statement or key is refused by name.
//!
//! Contents:
//! - `pub fn read(arena: Allocator, text: []const u8, t: *Technology, diag: *Diagnostic) Error!void`
//! - `pub fn write(t: *const Technology, w: *std.Io.Writer, diag: *Diagnostic) (Error || std.Io.Writer.Error)!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const root = @import("root.zig");
const Technology = root.Technology;
const Error = root.Error;
const Diagnostic = root.Diagnostic;
const none = root.none;
const lex = @import("lex.zig");
const Cursor = lex.Cursor;
const Token = lex.Token;
const rows = @import("rows.zig");

/// One reading: the cursor, the table, the arena and the diagnostic.
const Reader = struct {
    arena: Allocator,
    c: Cursor,
    t: *Technology,
    diag: *Diagnostic,

    fn expect(r: *Reader, tag: lex.Tag, what: []const u8) Error!Token {
        const tok = r.c.next();
        if (tok.tag == tag) return tok;
        r.diag.set(tok.line, "expected {s}, found `{s}`", .{ what, if (tok.tag == .end) "end of file" else tok.text });
        return error.Malformed;
    }

    fn unsupported(r: *Reader, tok: Token, what: []const u8) Error {
        r.diag.set(tok.line, "ITF {s} `{s}` is not in the subset this reader takes", .{ what, tok.text });
        return error.Unsupported;
    }

    fn number(r: *Reader, key: []const u8) Error!f64 {
        const tok = try r.expect(.word, "a number");
        return rows.number(tok.text) orelse {
            r.diag.set(tok.line, "{s} = {s}: not a finite number", .{ key, tok.text });
            return error.Malformed;
        };
    }

    /// A positive number (zero too when `zero` is `.allowed`).
    fn positive(r: *Reader, key: []const u8, zero: enum { allowed, refused }) Error!f64 {
        const line = r.c.peek().line;
        const v = try r.number(key);
        if (v > 0.0 or (zero == .allowed and v == 0.0)) return v;
        r.diag.set(line, "{s} = {d}: must be {s}", .{ key, v, if (zero == .allowed) "zero or more" else "positive" });
        return error.Malformed;
    }

    /// `DIELECTRIC` or `CONDUCTOR` (`word`) and its block.
    fn layer(r: *Reader, word: Token) Error!void {
        const name = try r.expect(.word, "a layer name");
        if (r.t.find(name.text) != null) {
            r.diag.set(name.line, "layer {s} is stated twice", .{name.text});
            return error.Malformed;
        }
        const dielectric = eql(word.text, "DIELECTRIC");
        const row = try rows.pushLayer(r.arena, r.t, name.text, if (dielectric) .dielectric else .conductor);
        const t = r.t;
        const Key = struct { name: []const u8, col: *std.ArrayList(f64), zero: bool = false };
        const dielectric_keys = [_]Key{ .{ .name = "THICKNESS", .col = &t.thickness_um }, .{ .name = "ER", .col = &t.er } };
        const conductor_keys = [_]Key{
            .{ .name = "THICKNESS", .col = &t.thickness_um },     .{ .name = "WMIN", .col = &t.wmin_um, .zero = true },
            .{ .name = "SMIN", .col = &t.smin_um, .zero = true }, .{ .name = "RPSQ", .col = &t.rpsq_ohm },
            .{ .name = "RHO", .col = &t.rho_ohm_um },
        };
        const keys: []const Key = if (dielectric) &dielectric_keys else &conductor_keys;
        _ = try r.expect(.open, "`{`");
        var steps: usize = 0;
        while (r.c.peek().tag != .close) : (steps += 1) {
            assert(steps <= r.c.src.len);
            const key = try r.expect(.word, "a key");
            const scalar = for (keys) |k| {
                if (eql(k.name, key.text)) break k;
            } else null;
            if (scalar) |k| {
                const slot = &k.col.items[row];
                if (!std.math.isNan(slot.*)) return r.twice(key, name.text);
                _ = try r.expect(.equals, "`=`");
                slot.* = try r.positive(key.text, if (k.zero) .allowed else .refused);
                continue;
            }
            const table: ?*u32 = if (dielectric) null else if (eql(key.text, "ETCH_VS_WIDTH_AND_SPACING")) &t.etch_table.items[row] else if (eql(key.text, "RHO_VS_WIDTH_AND_SPACING")) &t.rho_table.items[row] else null;
            const into = table orelse return r.unsupported(key, if (dielectric) "DIELECTRIC key" else "CONDUCTOR key");
            if (into.* != none) return r.twice(key, name.text);
            into.* = try r.widthSpacing(key);
        }
        _ = r.c.next();
        if (std.math.isNan(t.thickness_um.items[row]) or (dielectric and std.math.isNan(t.er.items[row]))) {
            r.diag.set(name.line, "{s} {s} states {s}", .{ word.text, name.text, if (dielectric) "THICKNESS and ER" else "THICKNESS" });
            return error.Malformed;
        }
        if (!dielectric and std.math.isNan(t.rpsq_ohm.items[row]) == std.math.isNan(t.rho_ohm_um.items[row])) {
            r.diag.set(name.line, "CONDUCTOR {s} states one of RPSQ and RHO, not both or neither", .{name.text});
            return error.Malformed;
        }
    }

    fn twice(r: *Reader, key: Token, name: []const u8) Error {
        r.diag.set(key.line, "{s} is stated twice in {s}", .{ key.text, name });
        return error.Malformed;
    }

    /// `{ WIDTHS { .. } SPACINGS { .. } VALUES { .. } }`, each once, any
    /// order; returns the table's row.
    fn widthSpacing(r: *Reader, key: Token) Error!u32 {
        _ = try r.expect(.open, "`{`");
        var lists: [3]?[]const f64 = .{ null, null, null };
        const names = [3][]const u8{ "WIDTHS", "SPACINGS", "VALUES" };
        var steps: usize = 0;
        while (r.c.peek().tag != .close) : (steps += 1) {
            assert(steps <= 3);
            const sub = try r.expect(.word, "WIDTHS, SPACINGS or VALUES");
            const at = for (names, 0..) |n, i| {
                if (eql(n, sub.text)) break i;
            } else return r.unsupported(sub, "table key");
            if (lists[at] != null) return r.twice(sub, key.text);
            lists[at] = try r.numbers(sub.text);
        }
        _ = r.c.next();
        for (lists, names) |l, n| if (l == null) {
            r.diag.set(key.line, "{s} has no {s}", .{ key.text, n });
            return error.Malformed;
        };
        const w = lists[0].?;
        const s = lists[1].?;
        const v = lists[2].?;
        if (!rows.ascending(w) or !rows.ascending(s)) {
            r.diag.set(key.line, "{s}: WIDTHS and SPACINGS ascend strictly from zero or more", .{key.text});
            return error.Malformed;
        }
        if (v.len != w.len * s.len) {
            r.diag.set(key.line, "{s}: {d} VALUES for {d} widths by {d} spacings", .{ key.text, v.len, w.len, s.len });
            return error.Malformed;
        }
        return rows.pushTable(r.arena, r.t, w, s, v);
    }

    /// `{ <number> .. }`.
    fn numbers(r: *Reader, key: []const u8) Error![]const f64 {
        _ = try r.expect(.open, "`{`");
        var out: std.ArrayList(f64) = .empty;
        while (r.c.peek().tag != .close) try out.append(r.arena, try r.number(key));
        _ = r.c.next();
        return out.items;
    }

    /// `VIA <name> { .. }`; returns its FROM and TO names.
    fn via(r: *Reader) Error![2][]const u8 {
        const name = try r.expect(.word, "a via name");
        for (r.t.via_name.items) |n| if (eql(n, name.text)) {
            r.diag.set(name.line, "VIA {s} is stated twice", .{name.text});
            return error.Malformed;
        };
        const row = try rows.pushVia(r.arena, r.t, name.text);
        var ends: [2]?[]const u8 = .{ null, null };
        _ = try r.expect(.open, "`{`");
        var steps: usize = 0;
        while (r.c.peek().tag != .close) : (steps += 1) {
            assert(steps <= r.c.src.len);
            const key = try r.expect(.word, "a key");
            if (eql(key.text, "FROM") or eql(key.text, "TO")) {
                const end = &ends[@intFromBool(eql(key.text, "TO"))];
                if (end.* != null) return r.twice(key, name.text);
                _ = try r.expect(.equals, "`=`");
                end.* = (try r.expect(.word, "a conductor name")).text;
            } else if (eql(key.text, "RPV") or eql(key.text, "AREA")) {
                const slot = if (eql(key.text, "RPV")) &r.t.via_rpv_ohm.items[row] else &r.t.via_area_um2.items[row];
                if (!std.math.isNan(slot.*)) return r.twice(key, name.text);
                _ = try r.expect(.equals, "`=`");
                slot.* = try r.positive(key.text, .refused);
            } else if (eql(key.text, "RPV_VS_AREA")) {
                if (r.t.via_rpv_table.items[row] != none) return r.twice(key, name.text);
                r.t.via_rpv_table.items[row] = try r.pairs(key);
            } else return r.unsupported(key, "VIA key");
        }
        _ = r.c.next();
        if (ends[0] == null or ends[1] == null or std.math.isNan(r.t.via_rpv_ohm.items[row])) {
            r.diag.set(name.line, "VIA {s} states FROM, TO and RPV", .{name.text});
            return error.Malformed;
        }
        return .{ ends[0].?, ends[1].? };
    }

    /// `{ (<x>, <y>) .. }`: a one-axis table, its grid ascending and its
    /// values positive.
    fn pairs(r: *Reader, key: Token) Error!u32 {
        _ = try r.expect(.open, "`{`");
        var xs: std.ArrayList(f64) = .empty;
        var ys: std.ArrayList(f64) = .empty;
        while (r.c.peek().tag != .close) {
            _ = try r.expect(.lparen, "`(`");
            try xs.append(r.arena, try r.number(key.text));
            _ = try r.expect(.comma, "`,`");
            try ys.append(r.arena, try r.positive(key.text, .refused));
            _ = try r.expect(.rparen, "`)`");
        }
        _ = r.c.next();
        if (!rows.ascending(xs.items)) {
            r.diag.set(key.line, "{s}: the areas ascend strictly from zero or more", .{key.text});
            return error.Malformed;
        }
        return rows.pushTable(r.arena, r.t, xs.items, &.{}, ys.items);
    }

    /// The conductor row named `name`, for via `v`.
    fn conductor(r: *Reader, name: []const u8, v: usize) Error!u32 {
        const row = r.t.find(name) orelse {
            r.diag.set(0, "VIA {s} joins {s}, which no CONDUCTOR states", .{ r.t.via_name.items[v], name });
            return error.Malformed;
        };
        if (r.t.layer_kind.items[row] != .conductor) {
            r.diag.set(0, "VIA {s} joins {s}, a DIELECTRIC", .{ r.t.via_name.items[v], name });
            return error.Malformed;
        }
        return row;
    }
};

/// Reads an ITF text into `t` (empty), layers bottom-up. Errors: `Binary`
/// for a byte that is not text, `Malformed` for broken syntax, a value
/// out of range, a missing required key, a name given twice or a via to
/// no conductor, `Unsupported` for a construct outside the subset;
/// `diag` names the line and the construct.
pub fn read(arena: Allocator, text: []const u8, t: *Technology, diag: *Diagnostic) Error!void {
    assert(t.layerCount() == 0 and t.viaCount() == 0);
    if (lex.binaryAt(text)) |at| {
        diag.set(0, "byte 0x{x:0>2} at offset {d}: a compiled or encrypted ITF, which this reader does not take", .{ text[at], at });
        return error.Binary;
    }
    var r: Reader = .{ .arena = arena, .c = .{ .src = text, .comment = '$' }, .t = t, .diag = diag };
    var from_name: std.ArrayList([]const u8) = .empty;
    var to_name: std.ArrayList([]const u8) = .empty;
    var steps: usize = 0;
    while (r.c.peek().tag != .end) : (steps += 1) {
        assert(steps <= text.len);
        const word = try r.expect(.word, "a statement");
        if (eql(word.text, "TECHNOLOGY")) {
            _ = try r.expect(.equals, "`=`");
            t.name = (try r.expect(.word, "a technology name")).text;
        } else if (eql(word.text, "GLOBAL_TEMPERATURE")) {
            _ = try r.expect(.equals, "`=`");
            t.temperature_c = try r.number("GLOBAL_TEMPERATURE");
        } else if (eql(word.text, "DIELECTRIC") or eql(word.text, "CONDUCTOR")) {
            try r.layer(word);
        } else if (eql(word.text, "VIA")) {
            const names = try r.via();
            try from_name.append(arena, names[0]);
            try to_name.append(arena, names[1]);
        } else return r.unsupported(word, "statement");
    }
    // Bottom-up: reverse the file's order, then stack the dielectrics.
    try reverseLayers(arena, t);
    var z: f64 = 0.0;
    for (t.layer_kind.items, t.bottom_um.items, t.thickness_um.items) |kind, *bottom, thickness| {
        bottom.* = z;
        if (kind == .dielectric) z += thickness;
    }
    for (from_name.items, to_name.items, 0..) |from, to, v| {
        t.via_from.items[v] = try r.conductor(from, v);
        t.via_to.items[v] = try r.conductor(to, v);
        if (t.bottom_um.items[t.via_to.items[v]] < t.top(t.via_from.items[v])) {
            diag.set(0, "VIA {s}: TO {s} does not sit above the top of FROM {s}", .{ t.via_name.items[v], to, from });
            return error.Malformed;
        }
    }
}

/// Writes `t` as ITF text `read` reads back to the same rows: layers
/// top-down, then the vias. `Unsupported` when `t` is not an ITF stack (a
/// dielectric or conductor bottom off the top of the dielectrics below it).
pub fn write(t: *const Technology, w: *std.Io.Writer, diag: *Diagnostic) (Error || std.Io.Writer.Error)!void {
    var z: f64 = 0.0;
    for (t.layer_kind.items, t.bottom_um.items, t.thickness_um.items, t.layer_name.items) |kind, bottom, thickness, name| {
        if (bottom != z) {
            diag.set(0, "{s} starts at {d} um, not on the dielectrics below it ({d} um): no ITF stack", .{ name, bottom, z });
            return error.Unsupported;
        }
        if (kind == .dielectric) z += thickness;
    }
    if (t.name.len != 0) try w.print("TECHNOLOGY = {s}\n", .{t.name});
    if (!std.math.isNan(t.temperature_c)) try w.print("GLOBAL_TEMPERATURE = {d}\n", .{t.temperature_c});
    var row = t.layerCount();
    while (row > 0) {
        row -= 1;
        try writeLayer(t, row, w);
    }
    for (0..t.viaCount()) |v| {
        try w.print("VIA {s} {{ FROM={s} TO={s} RPV={d}", .{ t.via_name.items[v], t.layer_name.items[t.via_from.items[v]], t.layer_name.items[t.via_to.items[v]], t.via_rpv_ohm.items[v] });
        if (!std.math.isNan(t.via_area_um2.items[v])) try w.print(" AREA={d}", .{t.via_area_um2.items[v]});
        const table = t.via_rpv_table.items[v];
        if (table != none) {
            try w.writeAll(" RPV_VS_AREA {");
            for (t.axis(table, .x), t.values(table)) |a, ohm| try w.print(" ({d}, {d})", .{ a, ohm });
            try w.writeAll(" }");
        }
        try w.writeAll(" }\n");
    }
}

// ---- private ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Reverses every layer column (the file's top-down order to bottom-up).
fn reverseLayers(arena: Allocator, t: *Technology) Allocator.Error!void {
    _ = arena;
    inline for (.{ "layer_name", "layer_kind", "bottom_um", "thickness_um", "er", "wmin_um", "smin_um", "rpsq_ohm", "rho_ohm_um", "etch_table", "rho_table" }) |field| {
        std.mem.reverse(@TypeOf(@field(t, field).items[0]), @field(t, field).items);
    }
}

/// One layer as an ITF statement.
fn writeLayer(t: *const Technology, row: u32, w: *std.Io.Writer) std.Io.Writer.Error!void {
    const name = t.layer_name.items[row];
    if (t.layer_kind.items[row] == .dielectric) {
        return w.print("DIELECTRIC {s} {{ THICKNESS={d} ER={d} }}\n", .{ name, t.thickness_um.items[row], t.er.items[row] });
    }
    try w.print("CONDUCTOR {s} {{ THICKNESS={d}", .{ name, t.thickness_um.items[row] });
    if (!std.math.isNan(t.wmin_um.items[row])) try w.print(" WMIN={d}", .{t.wmin_um.items[row]});
    if (!std.math.isNan(t.smin_um.items[row])) try w.print(" SMIN={d}", .{t.smin_um.items[row]});
    if (!std.math.isNan(t.rpsq_ohm.items[row])) try w.print(" RPSQ={d}", .{t.rpsq_ohm.items[row]});
    if (!std.math.isNan(t.rho_ohm_um.items[row])) try w.print(" RHO={d}", .{t.rho_ohm_um.items[row]});
    for ([2]u32{ t.etch_table.items[row], t.rho_table.items[row] }, [2][]const u8{ "ETCH", "RHO" }) |table, what| {
        if (table == none) continue;
        try w.print("\n    {s}_VS_WIDTH_AND_SPACING {{", .{what});
        for ([3][]const f64{ t.axis(table, .x), t.axis(table, .y), t.values(table) }, [3][]const u8{ "WIDTHS", "SPACINGS", "VALUES" }) |list, key| {
            try w.print(" {s} {{", .{key});
            for (list) |v| try w.print(" {d}", .{v});
            try w.writeAll(" }");
        }
        try w.writeAll(" }");
    }
    try w.writeAll(" }\n");
}

// ---- tests ----

test "an ITF stack reads to its own numbers, bottoms stacked from the substrate" {
    // Oracle: the file's numbers, hand-stacked. Listed top-down: D3 0.5 on
    // M2 on D2 0.4 on M1 on D1 0.3. Bottom-up D1 [0, 0.3), M1 at 0.3, D2
    // [0.3, 0.7), M2 at 0.7, D3 [0.7, 1.2).
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var t: Technology = .{};
    var diag: Diagnostic = .{};
    try read(arena_state.allocator(), example, &t, &diag);
    try std.testing.expectEqualStrings("demo", t.name);
    try std.testing.expectEqual(25.0, t.temperature_c);
    const want = [_]struct { []const u8, f64, f64 }{ .{ "D1", 0, 0.3 }, .{ "M1", 0.3, 0.2 }, .{ "D2", 0.3, 0.4 }, .{ "M2", 0.7, 0.35 }, .{ "D3", 0.7, 0.5 } };
    for (want, 0..) |w, i| {
        try std.testing.expectEqualStrings(w[0], t.layer_name.items[i]);
        try std.testing.expectEqual(w[1], t.bottom_um.items[i]);
        try std.testing.expectEqual(w[2], t.thickness_um.items[i]);
    }
    try std.testing.expectEqual(0.08, t.rpsq_ohm.items[1]);
    try std.testing.expectEqual(0.021, t.rho_ohm_um.items[3]);
    try std.testing.expectEqual(4.2, t.er.items[2]);
    const etch = t.etch_table.items[1];
    try std.testing.expectEqualSlices(f64, &.{ 0.1, 0.5 }, t.axis(etch, .x));
    try std.testing.expectEqualSlices(f64, &.{ 0.1, 1 }, t.axis(etch, .y));
    try std.testing.expectEqualSlices(f64, &.{ 0.01, 0.005, 0.008, 0.002 }, t.values(etch));
    try std.testing.expectEqual(@as(u32, 1), t.via_from.items[0]);
    try std.testing.expectEqual(@as(u32, 3), t.via_to.items[0]);
    try std.testing.expectEqual(2.5, t.via_rpv_ohm.items[0]);
    try std.testing.expectEqualSlices(f64, &.{ 0.01, 0.04 }, t.axis(t.via_rpv_table.items[0], .x));
}

test "an ITF read, written and read again gives the same rows" {
    // Oracle: round trip. `write` then `read` reproduces every column and
    // writing again gives the same text.
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var a: Technology = .{};
    var diag: Diagnostic = .{};
    try read(arena, example, &a, &diag);
    var out: std.Io.Writer.Allocating = .init(arena);
    try write(&a, &out.writer, &diag);
    var b: Technology = .{};
    try read(arena, out.written(), &b, &diag);
    inline for (.{ "bottom_um", "thickness_um", "rpsq_ohm", "rho_ohm_um", "via_rpv_ohm", "numbers" }) |field| {
        for (@field(a, field).items, @field(b, field).items) |x, y| try std.testing.expect(x == y or (std.math.isNan(x) and std.math.isNan(y)));
    }
    var again: std.Io.Writer.Allocating = .init(arena);
    try write(&b, &again.writer, &diag);
    try std.testing.expectEqualStrings(out.written(), again.written());
}

test "ITF outside the subset, broken or binary is refused by name" {
    // Oracle: spec example: each planted fault is refused with the
    // construct named.
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const cases = [_]struct { []const u8, Error, []const u8 }{
        .{ "DIELECTRIC D { THICKNESS=1 ER=4 MEASURED_FROM=TOP }", error.Unsupported, "MEASURED_FROM" },
        .{ "CONDUCTOR M { THICKNESS=1 RPSQ=1 THICKNESS_VS_DENSITY { } }", error.Unsupported, "THICKNESS_VS_DENSITY" },
        .{ "CONDUCTOR M { THICKNESS=1 }", error.Malformed, "RPSQ and RHO" },
        .{ "CONDUCTOR M { THICKNESS=1 RPSQ=1 RHO=1 }", error.Malformed, "RPSQ and RHO" },
        .{ "DIELECTRIC D { THICKNESS=0 ER=4 }", error.Malformed, "positive" },
        .{ "VIA V { FROM=A TO=B RPV=1 }", error.Malformed, "no CONDUCTOR" },
        .{ "CONDUCTOR M { THICKNESS=1 RPSQ=1 ETCH_VS_WIDTH_AND_SPACING { WIDTHS { 1 } SPACINGS { 1 2 } VALUES { 0 } } }", error.Malformed, "VALUES" },
        .{ "\x00\x01ITF", error.Binary, "compiled or encrypted" },
        .{ "LAYER_TYPE = X", error.Unsupported, "LAYER_TYPE" },
    };
    for (cases) |case| {
        var t: Technology = .{};
        var diag: Diagnostic = .{};
        try std.testing.expectError(case[1], read(arena_state.allocator(), case[0], &t, &diag));
        if (std.mem.find(u8, diag.text(), case[2]) == null) {
            std.debug.print("{s}: {s}\n", .{ case[0], diag.text() });
            return error.TestUnexpectedResult;
        }
    }
}

/// A hand-written ITF stating its own values.
const example =
    \\$ A two-metal stack, values made up for the test.
    \\TECHNOLOGY = demo
    \\GLOBAL_TEMPERATURE = 25
    \\DIELECTRIC D3 { THICKNESS=0.5 ER=3.9 }
    \\CONDUCTOR M2 { THICKNESS=0.35 WMIN=0.1 SMIN=0.1 RHO=0.021 }
    \\DIELECTRIC D2 { THICKNESS=0.4 ER=4.2 }
    \\CONDUCTOR M1 { THICKNESS=0.2 WMIN=0.09 SMIN=0.09 RPSQ=0.08
    \\    ETCH_VS_WIDTH_AND_SPACING { WIDTHS { 0.1 0.5 } SPACINGS { 0.1 1 }
    \\        VALUES { 0.01 0.005 0.008 0.002 } } }
    \\DIELECTRIC D1 { THICKNESS=0.3 ER=3.9 }
    \\VIA V1 { FROM=M1 TO=M2 RPV=2.5 AREA=0.01 RPV_VS_AREA { (0.01, 2.5) (0.04, 0.7) } }
    \\
;
