//! The KLayout reader against real Ruby: random scripts in the DSL's
//! subset with statements the reader refuses mixed in (compound and
//! multiple assignments, in-place methods, unread conditions, loops,
//! blocks, methods, splats, interpolated assignments), each run by KLayout itself
//! under values.drc, which records what every output Ruby reached
//! checked. A rule the translation carries must be one Ruby ran once, with
//! the same limit on the same layers; anything else it must refuse. Runs
//! under -Dcomparison-tests=true.
const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const testgen = @import("testgen");
const Rng = testgen.Rng;
const foreign = @import("ingest").foreign;

/// Scripts one run writes.
const scripts = 600;
/// Statements at a script's top level.
const statements = 14;

/// Variables that always hold a number, and ones that always hold a layer;
/// some carry the names of the DSL's own functions.
const numbers = [_][]const u8{ "w", "mode", "p", "v_1", "extent" };
const layers = [_][]const u8{ "m1", "log", "gate", "x" };

/// One script's writing.
const Writer = struct {
    a: Allocator,
    rng: *Rng,
    k: usize,
    out: std.ArrayList(u8) = .empty,
    depth: u32 = 0,
    rules: u32 = 0,
    names: u32 = 0,
    /// Methods defined so far: `f<k>_<i>()` and, taking layers,
    /// `g<k>_<i>(n, l)` and `s<k>_<i>(n, o, l)`.
    plain: u32 = 0,
    taking: u32 = 0,
    wide: u32 = 0,
    kept: u32 = 0,

    fn line(w: *Writer, comptime fmt: []const u8, args: anytype) !void {
        try w.out.appendNTimes(w.a, ' ', 2 * w.depth);
        try w.out.print(w.a, fmt ++ "\n", args);
    }

    fn pick(w: *Writer, list: []const []const u8) []const u8 {
        return list[w.rng.below(list.len)];
    }

    /// A number's name: a variable, or one of the script's two globals.
    fn num(w: *Writer) ![]const u8 {
        if (w.rng.below(4) == 0) return std.fmt.allocPrint(w.a, "$g{d}_{d}", .{ w.rng.below(2), w.k });
        return w.pick(&numbers);
    }

    fn literal(w: *Writer) ![]const u8 {
        const n = w.rng.below(60) + 5;
        return switch (w.rng.below(5)) {
            0 => std.fmt.allocPrint(w.a, "{d}", .{n * 10}),
            1 => std.fmt.allocPrint(w.a, "0.{d:0>2}.um", .{n}),
            2 => std.fmt.allocPrint(w.a, "{d}.nm", .{n * 10}),
            else => std.fmt.allocPrint(w.a, "0.{d:0>2}", .{n}),
        };
    }

    fn value(w: *Writer, deep: u32) ![]const u8 {
        const a = w.a;
        if (deep == 0) return if (w.rng.below(2) == 0) w.num() else w.literal();
        return switch (w.rng.below(14)) {
            0...3 => w.literal(),
            4...6 => w.num(),
            7 => std.fmt.allocPrint(a, "{s} + {s}", .{ try w.value(deep - 1), try w.value(deep - 1) }),
            8 => std.fmt.allocPrint(a, "({s} - {s}) * 2", .{ try w.value(deep - 1), try w.value(deep - 1) }),
            9 => std.fmt.allocPrint(a, "{s} / 2", .{try w.num()}),
            10 => std.fmt.allocPrint(a, "({s} ? {s} : {s})", .{ try w.condition(), try w.value(0), try w.value(0) }),
            11 => std.fmt.allocPrint(a, "[{s}, {s}].max", .{ try w.value(0), try w.value(0) }),
            12 => std.fmt.allocPrint(a, "{{ :a => {s} }}[:a]", .{try w.literal()}),
            else => std.fmt.allocPrint(a, "({s} = {s})", .{ try w.num(), try w.literal() }),
        };
    }

    fn condition(w: *Writer) ![]const u8 {
        const a = w.a;
        return switch (w.rng.below(15)) {
            0 => "true",
            1 => "false",
            2, 3 => std.fmt.allocPrint(a, "$on == \"{d}\"", .{w.rng.below(2)}),
            4, 5 => std.fmt.allocPrint(a, "{s} {s} {s}", .{ try w.num(), w.pick(&.{ "<", ">", "<=", ">=", "==", "!=" }), try w.literal() }),
            6 => std.fmt.allocPrint(a, "!({s} < 0.3)", .{try w.num()}),
            7 => std.fmt.allocPrint(a, "{s} > 0.2 && {s} < 200", .{ try w.num(), try w.num() }),
            8 => std.fmt.allocPrint(a, "$none || {s} > 0.3", .{try w.num()}),
            9 => std.fmt.allocPrint(a, "[1, 2].include?({d})", .{w.rng.below(4)}),
            10 => std.fmt.allocPrint(a, "\"it's\" =~ /{s}/", .{w.pick(&.{ "'", "\"", "t", "end if x" })}),
            11 => std.fmt.allocPrint(a, "({s} = {s}) > 0.3", .{ try w.num(), try w.literal() }),
            12 => std.fmt.allocPrint(a, "{s}.is_empty?", .{w.pick(&layers)}),
            13 => "$none.nil?",
            else => std.fmt.allocPrint(a, "\"a#{{{s}}}\".size > 4", .{try w.num()}),
        };
    }

    fn layer(w: *Writer, deep: u32) ![]const u8 {
        const a = w.a;
        const l = w.pick(&layers);
        if (deep == 0) return l;
        return switch (w.rng.below(12)) {
            0, 1 => l,
            2 => std.fmt.allocPrint(a, "input({d}, 0)", .{w.rng.below(4) + 1}),
            3, 4 => std.fmt.allocPrint(a, "{s}.sized({s})", .{ l, try w.value(0) }),
            5, 6 => std.fmt.allocPrint(a, "({s} {s} {s})", .{ l, w.pick(&.{ "&", "|", "-", "+" }), w.pick(&layers) }),
            7 => std.fmt.allocPrint(a, "{s}.{s}({s})", .{ l, w.pick(&.{ "and", "not", "join" }), w.pick(&layers) }),
            8 => std.fmt.allocPrint(a, "{s}.{s}", .{ l, w.pick(&.{ "merged", "merge", "dup" }) }),
            9 => std.fmt.allocPrint(a, "{s}.sized({s}).size({s})", .{ l, try w.value(0), try w.value(0) }),
            10 => std.fmt.allocPrint(a, "{s}.size({s})", .{ l, try w.literal() }),
            else => std.fmt.allocPrint(a, "({s} ? {s} : {s})", .{ try w.condition(), l, w.pick(&layers) }),
        };
    }

    fn rule(w: *Writer) !void {
        w.rules += 1;
        const l = try w.layer(@intCast(w.rng.below(2)));
        switch (w.rng.below(8)) {
            0 => try w.line("{s}.output(\"r{d}\")", .{ l, w.rules }),
            1 => try w.line("{s}.{s}({s}, {s}, euclidian).output(\"r{d}\", \"r{d} min #{{{s}}}\")", .{ l, w.pick(&.{ "overlap", "enclosed" }), w.pick(&layers), try w.value(1), w.rules, w.rules, w.pick(&numbers) }),
            else => try w.line("{s}.{s}({s}).output(\"r{d}\")", .{ l, w.pick(&.{ "width", "width", "space", "notch", "isolated" }), try w.value(1), w.rules }),
        }
    }

    fn assign(w: *Writer) !void {
        switch (w.rng.below(13)) {
            0...4 => try w.line("{s} = {s}", .{ try w.num(), try w.value(2) }),
            5, 6 => try w.line("{s} {s}= {s}", .{ try w.num(), w.pick(&.{ "+", "-", "*", "||", "&&" }), try w.value(0) }),
            7 => try w.line("{s}, {s} = {s}, {s}", .{ w.pick(&numbers), try w.num(), try w.value(0), try w.value(0) }),
            8 => try w.line("({s}, *rest) = [{s}, 1]", .{ w.pick(&numbers), try w.value(0) }),
            9 => try w.line("{s} = {s} = {s}", .{ try w.num(), try w.num(), try w.value(0) }),
            10 => try w.line("t = \"set #{{{s} = {s}}}\"", .{ try w.num(), try w.literal() }),
            11 => try w.line("[{s}, {s}].each {{ |q| {s} = q }}", .{ try w.value(0), try w.value(0), try w.num() }),
            else => {
                try w.line("t = <<~TEXT", .{});
                try w.line("it's #{{{s} = {s}}}", .{ try w.num(), try w.literal() });
                try w.line("TEXT", .{});
            },
        }
    }

    fn shape(w: *Writer) !void {
        const l = w.pick(&layers);
        switch (w.rng.below(14)) {
            0...5 => try w.line("{s} = {s}", .{ l, try w.layer(1) }),
            6 => try w.line("{s} = {s}", .{ l, w.pick(&layers) }),
            7, 8 => try w.line("{s}.size({s})", .{ l, try w.value(0) }),
            9 => try w.line("{s} {s}= {s}", .{ l, w.pick(&.{ "&", "|", "-" }), w.pick(&layers) }),
            10 => try w.line("{s}.{s}", .{ l, w.pick(&.{ "merge", "insert(RBA::Box::new(0, 0, 90000, 700))", "snap(0.7)" }) }),
            11 => try w.line("[{s}, {s}].each {{ |q| q.size({s}) }}", .{ l, w.pick(&layers), try w.literal() }),
            12 => try w.line("{s}, {s} = {s}, {s}", .{ l, w.pick(&layers), w.pick(&layers), w.pick(&layers) }),
            else => try w.line("[{s}][0].size({s})", .{ l, try w.literal() }),
        }
    }

    fn body(w: *Writer) error{ OutOfMemory, WriteFailed }!void {
        w.depth += 1;
        for (0..1 + w.rng.below(3)) |_| try w.any();
        w.depth -= 1;
    }

    fn fresh(w: *Writer) u32 {
        w.names += 1;
        return w.names;
    }

    fn block(w: *Writer) !void {
        switch (w.rng.below(12)) {
            0...3 => {
                const no = w.rng.below(3) == 0;
                try w.line("{s} {s}{s}", .{ if (no) "unless" else "if", try w.condition(), w.pick(&.{ "", " then" }) });
                try w.body();
                if (!no and w.rng.below(3) == 0) {
                    try w.line("elsif {s}", .{try w.condition()});
                    try w.body();
                }
                if (w.rng.below(2) == 0) {
                    try w.line("else", .{});
                    try w.body();
                }
                try w.line("end", .{});
            },
            4 => {
                const i = w.fresh();
                try w.line("i{d} = 0", .{i});
                try w.line("while i{d} < {d}", .{ i, w.rng.below(3) });
                try w.body();
                try w.line("  i{d} += 1", .{i});
                try w.line("end", .{});
            },
            5 => {
                try w.line("[{s}, {s}].each do |q|", .{ try w.value(0), try w.value(0) });
                try w.line("  {s} = q", .{try w.num()});
                try w.body();
                try w.line("end", .{});
            },
            6 => {
                try w.line("for {s} in [{s}, {s}]", .{ try w.num(), try w.literal(), try w.literal() });
                try w.body();
                try w.line("end", .{});
            },
            7 => {
                try w.line("case {s}", .{try w.num()});
                try w.line("when {s}", .{try w.literal()});
                try w.body();
                try w.line("else", .{});
                try w.body();
                try w.line("end", .{});
            },
            8 => {
                try w.line("begin", .{});
                try w.body();
                try w.line("rescue => e", .{});
                try w.body();
                try w.line("end", .{});
            },
            9 => {
                try w.line("{s} = if {s}", .{ try w.num(), try w.condition() });
                try w.body();
                try w.line("  {s}", .{try w.literal()});
                try w.line("else", .{});
                try w.line("  {s}", .{try w.literal()});
                try w.line("end", .{});
            },
            10 => {
                try w.line("2.times {{ |q|", .{});
                try w.body();
                try w.line("}}", .{});
            },
            else => try w.line("if {s} then {s} = {s} end", .{ try w.condition(), try w.num(), try w.literal() }),
        }
    }

    /// A method or a kept block, or a call of one from before. A method
    /// answers a layer.
    fn call(w: *Writer) !void {
        const g = w.rng.below(2);
        switch (w.rng.below(8)) {
            0 => {
                try w.line("def f{d}_{d}", .{ w.k, w.plain });
                try w.line("  w = 0.9", .{});
                try w.line("  $g{d}_{d} = {s}", .{ g, w.k, try w.literal() });
                try w.line("end", .{});
                w.plain += 1;
            },
            1 => {
                // It changes the layer, keeps or answers it, or only reads it.
                try w.line("def g{d}_{d}(n, l)", .{ w.k, w.taking });
                try w.line("  {s}", .{w.pick(&.{
                    "l.size(n)",
                    "[l].each { |q| q.size(n) }; l",
                    "p = l; p.size(n)",
                    "$g0 = 0.3; l",
                    "n > 0.2 ? l : l.sized(n)",
                    "l = l.sized(n)",
                    "l = l.sized(n); l.size(0.1); l",
                    "[0.1, 0.2].collect { |d| l = l.sized(d) }; l",
                    "l.sized(n).and(l)",
                    "input(1, 0).join(l).size(n)",
                })});
                try w.line("end", .{});
                w.taking += 1;
                try w.hand();
            },
            2 => {
                try w.line("h{d} = {s} {{ {s} = {s} }}", .{ w.kept, w.pick(&.{ "lambda", "proc", "->" }), try w.num(), try w.literal() });
                w.kept += 1;
            },
            3 => if (w.plain > 0) try w.line("f{d}_{d}", .{ w.k, w.rng.below(w.plain) }),
            4 => if (w.taking > 0) try w.hand(),
            5 => {
                // One of its two layers it changes, the other it only reads.
                const first = w.rng.below(2) == 0;
                try w.line("def s{d}_{d}(n, o, l)", .{ w.k, w.wide });
                try w.line("  {s}", .{if (first) "l.sized(n); o.size(n)" else "o.sized(n); l.size(n)"});
                try w.line("end", .{});
                w.wide += 1;
                try w.splat();
            },
            6 => if (w.wide > 0) try w.splat(),
            else => if (w.kept > 0) try w.line("h{d}.call", .{w.rng.below(w.kept)}),
        }
    }

    /// A layer handed to a method, then a rule on that layer.
    fn hand(w: *Writer) !void {
        const l = w.pick(&layers);
        try w.line("{s}g{d}_{d}({s}, {s})", .{ w.pick(&.{ "", "", "m1 = ", "gate = " }), w.k, w.rng.below(w.taking), try w.value(0), l });
        w.rules += 1;
        try w.line("{s}.width({s}).output(\"r{d}\")", .{ l, try w.literal(), w.rules });
    }

    /// Layers handed to a method behind a splat, which fills one argument or
    /// two, then a rule on each.
    fn splat(w: *Writer) !void {
        const o = w.pick(&layers);
        const l = w.pick(&layers);
        const n = try w.literal();
        const m = w.rng.below(w.wide);
        switch (w.rng.below(3)) {
            0 => try w.line("s{d}_{d}(*[{s}], {s}, {s})", .{ w.k, m, n, o, l }),
            1 => try w.line("s{d}_{d}(*[{s}, {s}], {s})", .{ w.k, m, n, o, l }),
            else => {
                try w.line("two = [{s}, {s}]", .{ n, o });
                try w.line("s{d}_{d}(*two, {s})", .{ w.k, m, l });
            },
        }
        for ([_][]const u8{ o, l }) |of| {
            w.rules += 1;
            try w.line("{s}.width({s}).output(\"r{d}\")", .{ of, try w.literal(), w.rules });
        }
    }

    fn any(w: *Writer) error{ OutOfMemory, WriteFailed }!void {
        switch (w.rng.below(20)) {
            0...4 => try w.assign(),
            5...8 => try w.shape(),
            9, 10 => if (w.depth < 3) try w.block(),
            // A method or a kept block only where Ruby is sure to define it.
            11 => if (w.depth == 0) try w.call(),
            12 => {
                const text = try w.modified();
                try w.line("{s} {s} {s}", .{ text, w.pick(&.{ "if", "unless" }), try w.condition() });
            },
            else => try w.rule(),
        }
    }

    /// A one-line statement a condition follows.
    fn modified(w: *Writer) ![]const u8 {
        if (w.rng.below(3) == 0) return std.fmt.allocPrint(w.a, "{s}.size({s})", .{ w.pick(&layers), try w.literal() });
        if (w.rng.below(3) == 0) {
            w.rules += 1;
            return std.fmt.allocPrint(w.a, "{s}.width({s}).output(\"r{d}\")", .{ w.pick(&layers), try w.num(), w.rules });
        }
        return std.fmt.allocPrint(w.a, "{s} = {s}", .{ try w.num(), try w.literal() });
    }
};

/// The translated deck's layers and rules, their expressions written as
/// values.drc writes KLayout's: `S(x,d)` sized, `A`, `O` and `N`
/// and, or and not.
const Deck = struct {
    a: Allocator,
    layers: std.StringHashMapUnmanaged([]const u8) = .empty,
    text: []const u8 = "",
    at: usize = 0,

    fn eat(d: *Deck, t: []const u8) bool {
        if (!std.mem.startsWith(u8, d.text[d.at..], t)) return false;
        d.at += t.len;
        return true;
    }

    fn word(d: *Deck) []const u8 {
        const start = d.at;
        while (d.at < d.text.len and (std.ascii.isAlphanumeric(d.text[d.at]) or d.text[d.at] == '_')) d.at += 1;
        return d.text[start..d.at];
    }

    /// `0.25um` as database units.
    fn units(d: *Deck) !i64 {
        const start = d.at;
        while (d.at < d.text.len and std.mem.indexOfScalar(u8, "-0123456789.", d.text[d.at]) != null) d.at += 1;
        const v = try std.fmt.parseFloat(f64, d.text[start..d.at]);
        try testing.expect(d.eat("um"));
        return @round(v * 1000);
    }

    fn expr(d: *Deck) anyerror![]const u8 {
        var left = try d.term();
        while (true) {
            const op: []const u8 = if (d.eat(" and ")) "A" else if (d.eat(" or ")) "O" else if (d.eat(" not ")) "N" else return left;
            left = try std.fmt.allocPrint(d.a, "{s}({s},{s})", .{ op, left, try d.term() });
        }
    }

    fn term(d: *Deck) anyerror![]const u8 {
        var out = if (d.eat("(")) blk: {
            const inner = try d.expr();
            try testing.expect(d.eat(")"));
            break :blk inner;
        } else d.layers.get(d.word()) orelse return error.TestUnknownLayer;
        while (d.eat(".sized(")) {
            const by = try d.units();
            try testing.expect(d.eat(")"));
            if (by != 0) out = try std.fmt.allocPrint(d.a, "S({s},{d})", .{ out, by });
        }
        return out;
    }

    /// Each rule's id and what it checks, as `<check>\t<limit>\t<layers>`.
    fn rules(d: *Deck, deck: []const u8) !std.StringArrayHashMapUnmanaged([]const u8) {
        var out: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        var lines = std.mem.tokenizeScalar(u8, deck, '\n');
        while (lines.next()) |l| {
            d.text = l;
            d.at = 0;
            if (d.eat("layer ")) {
                const name = d.word();
                try testing.expect(d.eat(" = "));
                const made = if (d.eat("gds(")) try std.fmt.allocPrint(d.a, "g{s}", .{d.word()}) else try d.expr();
                try d.layers.put(d.a, name, made);
            } else if (d.eat("rule ")) {
                const id = d.word();
                if (d.eat(".notch ")) continue;
                try testing.expect(d.eat(" "));
                const twin = std.mem.indexOf(u8, deck, try std.fmt.allocPrint(d.a, "\nrule {s}.notch ", .{id})) != null;
                const spelled = d.word();
                try testing.expect(d.eat("("));
                const first = try d.expr();
                const second: ?[]const u8 = if (d.eat(", euclidean)")) return error.TestUnexpectedRule else if (d.eat(", ")) try d.expr() else null;
                const kind = if (std.mem.eql(u8, spelled, "enclosure")) "enclosed" else if (std.mem.eql(u8, spelled, "space") and !twin) "isolated" else spelled;
                const limit: i64 = if (std.mem.eql(u8, kind, "forbidden")) 0 else blk: {
                    try testing.expect(d.eat(", euclidean) >= ") or d.eat(") >= "));
                    break :blk try d.units();
                };
                try out.put(d.a, id, try std.fmt.allocPrint(d.a, "{s}\t{d}\t{s}{s}{s}", .{ kind, limit, first, if (second != null) "\t" else "", second orelse "" }));
            } else if (l[0] != '#' and !d.eat("grid ")) return error.TestUnexpectedLine;
        }
        return out;
    }
};

// ---- private ----

/// Script `k`'s text.
fn write(a: Allocator, rng: *Rng, k: usize) ![]const u8 {
    var w: Writer = .{ .a = a, .rng = rng, .k = k };
    for (numbers, 0..) |n, i| try w.line("{s} = 0.{d}", .{ n, i + 1 });
    for (0..2) |i| try w.line("$g{d}_{d} = 0.{d}5", .{ i, k, i + 1 });
    for (layers, 0..) |l, i| try w.line("{s} = input({d}, 0)", .{ l, i % 3 + 1 });
    for (0..statements) |_| try w.any();
    try w.rule();
    return w.out.items;
}

// ---- tests ----

test "every rule translated from a random script is the one Ruby computes" {
    // Oracle: reference implementation: KLayout runs each script and
    // reports the outputs it reached. A rule of the translation that Ruby
    // did not reach exactly once, or reached with another limit or on
    // other layers, is a wrong rule. At least a quarter of the outputs must
    // be carried, or the comparison would say little.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", a);
    var rng: Rng = .init(0x5C817);
    const texts = try a.alloc([]const u8, scripts);
    for (texts, 0..) |*t, k| {
        t.* = try write(a, &rng, k);
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(a, "{d}.drc", .{k}), .data = t.* });
    }
    const harness = try std.fmt.allocPrint(a, "{s}/tests/ingest/foreign/klayout/values.drc", .{paths.root});
    const argv = [_][]const u8{
        "klayout", "-b",                                               "-r",  harness,
        "-rd",     "on=1",                                             "-rd", try std.fmt.allocPrint(a, "scripts={s}", .{dir}),
        "-rd",     try std.fmt.allocPrint(a, "count={d}", .{scripts}), "-rd", try std.fmt.allocPrint(a, "out={s}/out.txt", .{dir}),
    };
    var diag: testgen.oracle.Diagnostic = .{};
    _ = try testgen.oracle.run(a, io, tmp.dir, &argv, 600, &diag);
    const said = try tmp.dir.readFileAlloc(io, "out.txt", a, .unlimited);
    var runs = std.mem.splitSequence(u8, said, "script\t");
    _ = runs.next();
    var wrong: usize = 0;
    var carried: usize = 0;
    var reached: usize = 0;
    for (texts, 0..) |text, k| {
        const files = [_]foreign.File{.{ .name = "deck.drc", .text = text }};
        const t = (try foreign.translate(a, testing.allocator, .@"klayout-drc", &files, .{ .defines = &.{"on=1"} })).done;
        var deck: Deck = .{ .a = a };
        const ours = try deck.rules(t.text.?);
        var theirs: std.StringHashMapUnmanaged(std.ArrayList([]const u8)) = .empty;
        var lines = std.mem.tokenizeScalar(u8, runs.next() orelse return error.TestHelperOutput, '\n');
        try testing.expectEqual(k, try std.fmt.parseInt(usize, lines.next().?, 10));
        while (lines.next()) |l| {
            const tab = std.mem.indexOfScalar(u8, l, '\t') orelse return error.TestHelperOutput;
            const got = try theirs.getOrPutValue(a, l[0..tab], .empty);
            try got.value_ptr.append(a, l[tab + 1 ..]);
        }
        if (theirs.get("raise")) |why| {
            std.debug.print("script {d} stops in Ruby: {s}\n{s}\n", .{ k, why.items[0], text });
            return error.TestScriptStops;
        }
        reached += theirs.count();
        carried += ours.count();
        for (ours.keys(), ours.values()) |id, rule| {
            const ran = if (theirs.get(id)) |list| list.items else &.{};
            if (ran.len == 1 and std.mem.eql(u8, ran[0], rule)) continue;
            wrong += 1;
            if (wrong > 5) continue;
            std.debug.print("script {d}, {s}: translated as `{s}`, Ruby ran it {d} times", .{ k, id, rule, ran.len });
            if (ran.len > 0) std.debug.print(", as `{s}`", .{ran[0]});
            std.debug.print("\n{s}\n", .{text});
        }
    }
    if (wrong > 0) std.debug.print("{d} wrong rules of {d} carried, {d} reached\n", .{ wrong, carried, reached });
    try testing.expectEqual(0, wrong);
    if (carried * 4 < reached) std.debug.print("{d} carried of {d} reached\n", .{ carried, reached });
    try testing.expect(carried * 4 >= reached);
}
