//! Structural Verilog text → modules as written: ports as bits, declared
//! ranges, `assign` bit pairs, instances (and instance arrays) with their
//! connections as bits, a constant's bits as the tie nets the options
//! name. The subset is IEEE 1364-2005's netlist subset (crates/ingest/src/
//! netlist/verilog.rs's module docs); comments and attributes are dropped,
//! escaped identifiers read without their `\`, and every construct outside
//! the subset is refused with its line. Ported from crates/ingest/src/
//! netlist/verilog.rs (`tokens`, `skip_block`, `bit_names`, `Parser`,
//! `out_of_subset`); constants follow §3.5.1, instance arrays §12.1.3.
//!
//! Contents:
//! - `pub const Range`, `pub const Conn`, `pub const Inst`, `pub const Module`,
//!   `Module.portBits(m: *const Module, arena: Allocator, bus: BusNotation) Allocator.Error![]const []const u8`
//! - `pub const max_bits`
//! - `pub fn parse(arena: Allocator, source: []const u8, options: *const Options, modules: *std.ArrayList(Module), diag: *Diagnostic) Error!void`
//! - `pub fn bitNames(arena: Allocator, name: []const u8, range: Range, bus: BusNotation) Allocator.Error![]const []const u8`
//! - `pub fn constantBits(arena: Allocator, text: []const u8, low: ?[]const u8, high: ?[]const u8) Allocator.Error!?[]const []const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const netlist = @import("../netlist/root.zig");
const Error = netlist.Error;
const Diagnostic = netlist.Diagnostic;
const Options = netlist.Options;
const BusNotation = netlist.BusNotation;
const Tok = @import("lex.zig").Tok;
const tokens = @import("lex.zig").tokens;

/// A declared net's `[msb:lsb]`, null for a scalar.
pub const Range = ?[2]u32;

/// One connection of an instance: by port name (bits empty for `.port()`)
/// or by position.
pub const Conn = struct { port: ?[]const u8, bits: []const []const u8, line: u32 };

/// One instance as written; `array` is an instance array's range.
pub const Inst = struct { cell: []const u8, name: []const u8, conns: []const Conn, line: u32, array: Range = null };

/// One module as written.
pub const Module = struct {
    name: []const u8,
    line: u32,
    /// Port names in the port list's order.
    ports: std.ArrayList([]const u8) = .empty,
    /// Each declared name's range.
    declared: std.StringHashMapUnmanaged(Range) = .empty,
    assigns: std.ArrayList([2][]const u8) = .empty,
    insts: std.ArrayList(Inst) = .empty,

    /// The module's port bits, in port order.
    pub fn portBits(m: *const Module, arena: Allocator, bus: BusNotation) Allocator.Error![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        for (m.ports.items) |port| try out.appendSlice(arena, try bitNames(arena, port, m.declared.get(port) orelse null, bus));
        return out.items;
    }
};

/// The widest constant, range or instance array read: each is one net
/// name, or one instance, per bit.
pub const max_bits: u32 = 1 << 16;

const keywords = [_][]const u8{ "module", "endmodule", "input", "output", "inout", "wire", "supply0", "supply1", "assign" };

/// A cursor over the tokens.
const Parser = struct {
    arena: Allocator,
    toks: []const Tok,
    at: usize = 0,
    options: *const Options,
    diag: *Diagnostic,

    fn line(p: *const Parser) u32 {
        if (p.at < p.toks.len) return p.toks[p.at].line;
        return if (p.toks.len > 0) p.toks[p.toks.len - 1].line else 1;
    }

    /// The token at the cursor as written.
    fn text(p: *const Parser) []const u8 {
        return if (p.at < p.toks.len) p.toks[p.at].text else "the end of the file";
    }

    fn fail(p: *Parser, err: Error, comptime fmt: []const u8, args: anytype) Error {
        p.diag.set(p.line(), fmt, args);
        return err;
    }

    fn unexpected(p: *Parser) Error {
        return p.fail(error.Unexpected, "{s}", .{p.text()});
    }

    fn isPunct(p: *const Parser, c: u8) bool {
        return p.at < p.toks.len and p.toks[p.at].kind == .punct and p.toks[p.at].text[0] == c;
    }

    fn eat(p: *Parser, c: u8) bool {
        if (!p.isPunct(c)) return false;
        p.at += 1;
        return true;
    }

    fn expect(p: *Parser, c: u8) Error!void {
        if (!p.eat(c)) return p.unexpected();
    }

    /// The identifier at the cursor, or null.
    fn word(p: *const Parser) ?[]const u8 {
        if (p.at < p.toks.len and p.toks[p.at].kind == .ident) return p.toks[p.at].text;
        return null;
    }

    fn isWord(p: *const Parser, w: []const u8) bool {
        const got = p.word() orelse return false;
        return std.mem.eql(u8, got, w);
    }

    fn ident(p: *Parser) Error![]const u8 {
        const w = p.word() orelse return p.unexpected();
        if (isKeyword(w)) return p.unexpected();
        p.at += 1;
        return w;
    }

    fn number(p: *Parser) Error!u32 {
        if (p.at < p.toks.len) switch (p.toks[p.at].kind) {
            .number => {
                p.at += 1;
                return p.toks[p.at - 1].number;
            },
            .constant => return p.fail(error.Unsupported, "the constant {s}", .{p.text()}),
            .ident, .punct => {},
        };
        return p.unexpected();
    }

    /// `[msb:lsb]`, when one follows; at most `max_bits` wide.
    fn range(p: *Parser) Error!Range {
        if (!p.eat('[')) return null;
        const from = try p.number();
        try p.expect(':');
        const to = try p.number();
        try p.expect(']');
        if (@max(from, to) - @min(from, to) >= max_bits) return p.fail(error.TooLarge, "the range [{d}:{d}], wider than {d} bits", .{ from, to, max_bits });
        return .{ from, to };
    }

    /// A keyword outside the subset is `Unsupported`; anything else unexpected.
    fn unsupportedOrUnexpected(p: *Parser) Error {
        if (p.word()) |w| if (outOfSubset(w)) return p.fail(error.Unsupported, "{s}", .{w});
        return p.unexpected();
    }

    fn module(p: *Parser) Error!Module {
        const at_line = p.line();
        p.at += 1;
        const name = try p.ident();
        if (p.isPunct('#')) return p.fail(error.Unsupported, "the parameters of module {s}", .{name});
        var m: Module = .{ .name = name, .line = at_line };
        if (p.eat('(') and !p.eat(')')) while (true) {
            if (p.word() != null and isDirection(p.word().?)) {
                // In place: a direction, a range, then names until the next direction.
                p.at += 1;
                if (p.isWord("wire")) p.at += 1;
                const r = try p.range();
                try p.declarePort(&m, r);
                while (p.isPunct(',') and !(p.at + 1 < p.toks.len and p.toks[p.at + 1].kind == .ident and isDirection(p.toks[p.at + 1].text))) {
                    p.at += 1;
                    try p.declarePort(&m, r);
                }
            } else if (p.isPunct('.')) {
                return p.fail(error.Unsupported, "a port expression", .{});
            } else try m.ports.append(p.arena, try p.ident());
            if (p.eat(')')) break;
            try p.expect(',');
        };
        try p.expect(';');
        while (true) {
            const w = p.word() orelse return p.unsupportedOrUnexpected();
            if (std.mem.eql(u8, w, "endmodule")) {
                p.at += 1;
                return m;
            } else if (isDirection(w) or std.mem.eql(u8, w, "wire") or std.mem.eql(u8, w, "supply0") or std.mem.eql(u8, w, "supply1")) {
                try p.declaration(&m);
            } else if (std.mem.eql(u8, w, "assign")) {
                p.at += 1;
                while (true) {
                    const lhs = try p.expression(&m);
                    try p.expect('=');
                    try p.pair(&m, lhs, try p.expression(&m));
                    if (!p.eat(',')) break;
                }
                try p.expect(';');
            } else if (!isKeyword(w) and !outOfSubset(w)) {
                try p.instances(&m);
            } else return p.unsupportedOrUnexpected();
        }
    }

    fn declarePort(p: *Parser, m: *Module, r: Range) Error!void {
        const port = try p.ident();
        try m.declared.put(p.arena, port, r);
        try m.ports.append(p.arena, port);
    }

    /// `input|output|inout|wire|supply0|supply1 [range] name [= expr], ...;`
    fn declaration(p: *Parser, m: *Module) Error!void {
        const wire = p.isWord("wire");
        p.at += 1;
        if (!wire and p.isWord("wire")) p.at += 1;
        const r = try p.range();
        while (true) {
            const name = try p.ident();
            try m.declared.put(p.arena, name, r);
            if (wire and p.eat('=')) {
                const rhs = try p.expression(m);
                try p.pair(m, try bitNames(p.arena, name, r, p.options.bus), rhs);
            }
            if (!p.eat(',')) break;
        }
        try p.expect(';');
    }

    /// Joins two equally wide expressions bit for bit.
    fn pair(p: *Parser, m: *Module, lhs: []const []const u8, rhs: []const []const u8) Error!void {
        if (lhs.len != rhs.len) return p.fail(error.Unexpected, "an assignment of {d} bits to {d}", .{ rhs.len, lhs.len });
        for (lhs, rhs) |a, b| try m.assigns.append(p.arena, .{ a, b });
    }

    /// A connection expression as its bits, most significant first.
    fn expression(p: *Parser, m: *const Module) Error![]const []const u8 {
        if (p.eat('{')) {
            var bits: std.ArrayList([]const u8) = .empty;
            while (true) {
                try bits.appendSlice(p.arena, try p.expression(m));
                if (p.eat('}')) return bits.items;
                try p.expect(',');
            }
        }
        if (p.at < p.toks.len and (p.toks[p.at].kind == .constant or p.toks[p.at].kind == .number)) {
            // A constant's bits are the tie nets; with none named, a
            // constant names no net and is refused rather than invented.
            const bits = try constantBits(p.arena, p.text(), p.options.tie_low, p.options.tie_high) orelse
                return p.fail(error.Unsupported, "the constant {s} in a connection", .{p.text()});
            p.at += 1;
            return bits;
        }
        const at_line = p.line();
        const name = try p.ident();
        const declared = m.declared.get(name) orelse null;
        if (!p.eat('[')) return bitNames(p.arena, name, declared, p.options.bus);
        const r = declared orelse {
            p.diag.set(at_line, "a bit select of the scalar {s}", .{name});
            return error.Unexpected;
        };
        const from = try p.number();
        const to = if (p.eat(':')) try p.number() else from;
        try p.expect(']');
        const lo = @min(r[0], r[1]);
        const hi = @max(r[0], r[1]);
        if (from < lo or from > hi or to < lo or to > hi) {
            p.diag.set(at_line, "{s}[{d}:{d}] outside {s}[{d}:{d}]", .{ name, from, to, name, r[0], r[1] });
            return error.Unexpected;
        }
        return bitNames(p.arena, name, .{ from, to }, p.options.bus);
    }

    /// `cell name (conns), name (conns);`
    fn instances(p: *Parser, m: *Module) Error!void {
        const cell = try p.ident();
        if (p.isPunct('#')) return p.fail(error.Unsupported, "the parameters of an instance of {s}", .{cell});
        while (true) {
            const at_line = p.line();
            const name = try p.ident();
            const array = try p.range();
            try p.expect('(');
            var conns: std.ArrayList(Conn) = .empty;
            if (!p.eat(')')) while (true) {
                const conn_line = p.line();
                if (p.eat('.')) {
                    const port = try p.ident();
                    try p.expect('(');
                    const bits: []const []const u8 = if (p.eat(')')) &.{} else blk: {
                        const b = try p.expression(m);
                        try p.expect(')');
                        break :blk b;
                    };
                    try conns.append(p.arena, .{ .port = port, .bits = bits, .line = conn_line });
                } else try conns.append(p.arena, .{ .port = null, .bits = try p.expression(m), .line = conn_line });
                if (p.eat(')')) break;
                try p.expect(',');
            };
            try m.insts.append(p.arena, .{ .cell = cell, .name = name, .conns = conns.items, .line = at_line, .array = array });
            if (!p.eat(',')) break;
        }
        try p.expect(';');
    }
};

/// Appends every module of `source` to `modules`, all in `arena`; the
/// options' macros are defined first, and its tie nets are what a
/// constant's bits connect to.
pub fn parse(arena: Allocator, source: []const u8, options: *const Options, modules: *std.ArrayList(Module), diag: *Diagnostic) Error!void {
    var p: Parser = .{ .arena = arena, .toks = try tokens(arena, source, options.defines, diag), .options = options, .diag = diag };
    while (p.at < p.toks.len) {
        if (!p.isWord("module")) return p.unsupportedOrUnexpected();
        try modules.append(arena, try p.module());
    }
}

/// The bits of a net of `range`, most significant (first declared) first,
/// each named `name[i]` or, in angle notation, `name<i>`.
pub fn bitNames(arena: Allocator, name: []const u8, range: Range, bus: BusNotation) Allocator.Error![]const []const u8 {
    const r = range orelse return arena.dupe([]const u8, &.{name});
    const n = @max(r[0], r[1]) - @min(r[0], r[1]) + 1;
    const out = try arena.alloc([]const u8, n);
    for (out, 0..) |*o, k| {
        const bit = if (r[0] >= r[1]) r[0] - @as(u32, @intCast(k)) else r[0] + @as(u32, @intCast(k));
        o.* = switch (bus) {
            .square => try std.fmt.allocPrint(arena, "{s}[{d}]", .{ name, bit }),
            .angle => try std.fmt.allocPrint(arena, "{s}<{d}>", .{ name, bit }),
        };
    }
    return out;
}

/// A sized constant's bits, most significant first, each `low` or `high`:
/// `<size>'[s]<b|o|d|h><digits>` with `_` separators. Null for an unsized
/// constant, an `x`, `z` or `?` bit, a digit its base lacks, a size past
/// `max_bits`, or a bit whose tie net is null.
pub fn constantBits(arena: Allocator, text: []const u8, low: ?[]const u8, high: ?[]const u8) Allocator.Error!?[]const []const u8 {
    const tick = std.mem.indexOfScalar(u8, text, '\'') orelse return null;
    const size = std.fmt.parseInt(u32, text[0..tick], 10) catch return null;
    if (size == 0 or size > max_bits) return null;
    var at = tick + 1;
    if (at < text.len and (text[at] == 's' or text[at] == 'S')) at += 1;
    if (at >= text.len) return null;
    const bits_per: u32 = switch (std.ascii.toLower(text[at])) {
        'b' => 1,
        'o' => 3,
        'h' => 4,
        'd' => 0,
        else => return null,
    };
    var bits = try arena.alloc(bool, size);
    @memset(bits, false);
    const digits = text[at + 1 ..];
    if (digits.len == 0) return null;
    if (bits_per == 0) {
        var value: u64 = 0;
        for (digits) |c| {
            if (c == '_') continue;
            if (!std.ascii.isDigit(c)) return null;
            value = std.math.mul(u64, value, 10) catch return null;
            value = std.math.add(u64, value, c - '0') catch return null;
        }
        for (0..@min(size, 64)) |k| bits[size - 1 - k] = (value >> @intCast(k)) & 1 == 1;
        if (size < 64 and value >> @intCast(size) != 0) return null;
    } else {
        // Digits fill from the least significant end; extra high bits must be zero.
        var k: u32 = 0;
        var i = digits.len;
        while (i > 0) {
            i -= 1;
            const c = digits[i];
            if (c == '_') continue;
            const v = std.fmt.charToDigit(c, @as(u8, 1) << @intCast(bits_per)) catch return null;
            for (0..bits_per) |b| {
                const one = (v >> @intCast(b)) & 1 == 1;
                if (k < size) bits[size - 1 - k] = one else if (one) return null;
                k += 1;
            }
        }
    }
    const out = try arena.alloc([]const u8, size);
    for (out, bits) |*o, one| o.* = (if (one) high else low) orelse return null;
    return out;
}

// ---- private ----

/// Whether `word` is a Verilog keyword outside the subset.
fn outOfSubset(word: []const u8) bool {
    const words = [_][]const u8{ "always", "initial", "reg", "integer", "function", "task", "generate", "parameter", "localparam", "defparam", "specify", "primitive", "tri", "wand", "wor", "logic" };
    for (words) |w| if (std.mem.eql(u8, w, word)) return true;
    return false;
}

fn isKeyword(word: []const u8) bool {
    for (keywords) |w| if (std.mem.eql(u8, w, word)) return true;
    return false;
}

fn isDirection(word: []const u8) bool {
    return std.mem.eql(u8, word, "input") or std.mem.eql(u8, word, "output") or std.mem.eql(u8, word, "inout");
}

// ---- tests ----

test "a bus lists its bits from the first index declared" {
    // Oracle: IEEE 1364-2005 §6.1 (a vector's bits from its msb to its lsb,
    // either order of indices).
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const want = [_][]const []const u8{ &.{ "d[2]", "d[1]", "d[0]" }, &.{ "d[0]", "d[1]" }, &.{"a"}, &.{ "d<1>", "d<0>" } };
    const got = [_][]const []const u8{ try bitNames(a, "d", .{ 2, 0 }, .square), try bitNames(a, "d", .{ 0, 1 }, .square), try bitNames(a, "a", null, .square), try bitNames(a, "d", .{ 1, 0 }, .angle) };
    for (want, got) |w, g| {
        try std.testing.expectEqual(w.len, g.len);
        for (w, g) |x, y| try std.testing.expectEqualStrings(x, y);
    }
}

test "a sized constant's bits are the tie nets, most significant first" {
    // Oracle: IEEE 1364-2005 §3.5.1 worked by hand: 4'b1010 is 1,0,1,0;
    // 8'hA5 is 1010 0101; 3'd6 is 110; 2'o1 is 01; x bits, an unsized
    // constant and a value wider than its size are refused.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { []const u8, []const u8 }{ .{ "4'b1010", "1010" }, .{ "8'hA5", "10100101" }, .{ "3'd6", "110" }, .{ "2'o1", "01" }, .{ "1'b0", "0" }, .{ "4'b1_0", "0010" } };
    for (cases) |c| {
        const got = (try constantBits(a, c[0], "0", "1")).?;
        try std.testing.expectEqual(c[1].len, got.len);
        for (c[1], got) |w, g| try std.testing.expectEqual(w, g[0]);
    }
    for ([_][]const u8{ "1'bx", "'b0", "2'b111", "2'd4", "4'b1z10" }) |bad| try std.testing.expectEqual(null, try constantBits(a, bad, "0", "1"));
    // Only the polarity a constant uses needs its tie net.
    try std.testing.expect(try constantBits(a, "2'b00", "0", null) != null);
    try std.testing.expectEqual(null, try constantBits(a, "2'b01", "0", null));
}

test "a range wider than max_bits is refused, the widest one reads, never an overflow" {
    // Oracle: construct-from-answer: [65535:0] is 2^16 bits and reads;
    // [65536:0] is one more; [4294967295:0] is 2^32 bits, one past what a
    // u32 bit count holds, and is refused like any too wide; an instance
    // array is a range too.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const options: Options = .{};
    const cases = [_]struct { []const u8, bool }{
        .{ "module t (d);\ninput [65535:0] d;\nendmodule\n", true },
        .{ "module t (d);\ninput [65536:0] d;\nendmodule\n", false },
        .{ "module t (d);\ninput [0:4294967295] d;\nendmodule\n", false },
        .{ "module t (input [4294967295:0] d);\nendmodule\n", false },
        .{ "module t (a);\ninput a;\nC u[4294967295:0] (a);\nendmodule\n", false },
    };
    for (cases) |c| {
        var modules: std.ArrayList(Module) = .empty;
        var diag: Diagnostic = .{};
        const got = parse(a, c[0], &options, &modules, &diag);
        if (c[1]) {
            try got;
            try std.testing.expectEqual(max_bits, (try modules.items[0].portBits(a, .square)).len);
        } else {
            try std.testing.expectError(error.TooLarge, got);
        }
    }
}
