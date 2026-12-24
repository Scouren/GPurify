//! ihp_sg13g2's poly resistors in the foundry's own LVS cases
//! (-Dcomparison-tests=true): the PDK's layouts of `rsil`, `rppd` and `rhigh`
//! read by the shipped deck, the devices found held to the PDK's netlists one
//! by one, then the whole comparison, and again with one card changed.
//!
//! Contents:
//! - `Case`, `cases`, `Size`
//! - The sizes; the match

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const pins = @import("pins.zig");
const gpa = testing.allocator;
const io = testing.io;

/// A card of the netlist drawn as several resistors in a row, which the
/// foundry's deck joins and ours does not: `card` as written, and the same as
/// the layout draws it.
const Case = struct { model: []const u8, row: []const [2][]const u8 = &.{} };

const cases = [_]Case{
    .{ .model = "rsil", .row = &.{.{
        "Rs7 net13 net14 sub rsil m=1 l=1u w=0.5u",
        "Rs7 net13 row sub rsil l=0.5u w=0.5u\nRs7b row net14 sub rsil l=0.5u w=0.5u",
    }} },
    .{ .model = "rppd" },
    .{ .model = "rhigh", .row = &.{
        .{ "R1 p_split p1 sub rhigh w=0.5e-6 l=30e-6 m=1 b=0", "Ra1 p_split a1 sub rhigh w=0.5u l=15u\nRa2 a1 a2 sub rhigh w=0.5u l=7.5u\nRa3 a2 p1 sub rhigh w=0.5u l=7.5u" },
        .{ "R3 p3 p4 sub rhigh w=0.5e-6 l=40e-6 m=1 b=0", "Rb0 p4 b0 sub rhigh w=0.5u l=10u\nRb1 b0 b1 sub rhigh w=0.5u l=15u\nRb2 b1 b2 sub rhigh w=0.5u l=7.5u\nRb3 b2 p3 sub rhigh w=0.5u l=7.5u" },
        .{ "R1 p5 p_intern sub rhigh w=0.5e-6 l=30e-6 m=1 b=0", "Rc1 p_intern c1 sub rhigh w=0.5u l=15u\nRc2 c1 c2 sub rhigh w=0.5u l=7.5u\nRc3 c2 p5 sub rhigh w=0.5u l=7.5u" },
        .{ "R2 p_intern p6 sub", "Rc0 p_intern p6 sub" },
    } },
};

/// A resistor's `w`, `l`, `b` and `ps` as its card states them, lengths in nm.
const Size = struct {
    w: f64 = 0,
    l: f64 = 0,
    b: f64 = 0,
    ps: f64 = 0,

    fn before(_: void, x: Size, y: Size) bool {
        inline for (.{ "w", "l", "b", "ps" }) |f| if (@round(@field(x, f)) != @round(@field(y, f))) return @field(x, f) < @field(y, f);
        return false;
    }
};

/// The most resistors one of the PDK's layouts draws.
const max_resistors = 1024;

// ---- private ----

/// The PDK's netlist of `c`, each row of resistors as drawn.
fn netlist(a: Allocator, dir: []const u8, c: Case) ![]const u8 {
    var text: []const u8 = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/netlist/{s}.cdl", .{ dir, c.model }), a, .unlimited);
    // The deck's own model is no candidate top cell.
    const head = try std.fmt.allocPrint(a, ".SUBCKT {s}", .{c.model});
    try testing.expectEqual(1, std.mem.count(u8, text, head));
    text = try std.mem.replaceOwned(u8, a, text, head, try std.fmt.allocPrint(a, ".SUBCKT ref_{s}", .{c.model}));
    for (c.row) |r| {
        try testing.expectEqual(1, std.mem.count(u8, text, r[0]));
        text = try std.mem.replaceOwned(u8, a, text, r[0], r[1]);
    }
    return text;
}

/// `0.5u` or `30e-6` in nm, a bare count as it is.
fn number(text: []const u8, length: bool) !f64 {
    if (!length) return std.fmt.parseFloat(f64, text);
    if (text[text.len - 1] == 'u') return try std.fmt.parseFloat(f64, text[0 .. text.len - 1]) * 1e3;
    return try std.fmt.parseFloat(f64, text) * 1e9;
}

/// The size of each resistor the netlist's cards call, `m` times each, sorted.
fn stated(a: Allocator, text: []const u8, model: []const u8) ![]const Size {
    var out: std.ArrayList(Size) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line[0] != 'R' or std.mem.find(u8, line, model) == null) continue;
        var s: Size = .{};
        var m: usize = 1;
        var words = std.mem.tokenizeAny(u8, line, " \r");
        while (words.next()) |word| {
            const at = std.mem.findScalar(u8, word, '=') orelse continue;
            const said = word[at + 1 ..];
            if (std.mem.eql(u8, word[0..at], "m")) m = try std.fmt.parseInt(usize, said, 10);
            inline for (.{ "w", "l", "b", "ps" }) |f| if (std.mem.eql(u8, word[0..at], f)) {
                @field(s, f) = try number(said, !std.mem.eql(u8, f, "b"));
            };
        }
        try out.appendNTimes(a, s, m);
        if (out.items.len > max_resistors) return error.TestTooMany;
    }
    std.mem.sort(Size, out.items, {}, Size.before);
    return out.items;
}

/// The resistors of `model` the run found, sorted.
fn found(a: Allocator, r: *const gpurify.Run, model: []const u8) ![]const Size {
    var out: std.ArrayList(Size) = .empty;
    const d = &r.extracted.devices;
    const nm = 1e3 / @as(f64, @floatFromInt(r.loaded.grid.dbu_per_um));
    for (d.model.items, 0..) |name, i| {
        if (!std.mem.eql(u8, r.loaded.strings.resolve(name), model)) continue;
        var s: Size = .{};
        const p = d.paramsOf(@fromBackingInt(@as(u32, @intCast(i))));
        for (p.names, p.measures) |what, v| switch (what) {
            .width => s.w = try value(v) * nm,
            .length => s.l = try value(v) * nm,
            .bends => s.b = try value(v),
            .fold_gap => s.ps = try value(v) * nm,
            else => {},
        };
        try out.append(a, s);
    }
    std.mem.sort(Size, out.items, {}, Size.before);
    return out.items;
}

/// A length or a count as a number, lengths in database units.
fn value(v: anytype) !f64 {
    return switch (v) {
        .length => |x| @floatFromInt(x),
        .count => |x| @floatFromInt(x),
        .length_ratio => |q| @as(f64, @floatFromInt(q.num)) / @as(f64, @floatFromInt(q.den)),
        else => error.TestUnexpectedMeasure,
    };
}

/// The shipped deck's LVS of `layout` against `text`.
fn run(a: Allocator, layout: []const u8, text: []const u8) !gpurify.Run {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "f.gds", .data = layout });
    try tmp.dir.writeFile(io, .{ .sub_path = "f.cdl", .data = text });
    var diag: gpurify.RunDiagnostic = .{};
    return gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "f.gds", .deck = "ihp_sg13g2", .reference = &.{"f.cdl"} }, .{ .checks = .{ .lvs = true } }, &gpurify.pdks.decks, &diag);
}

// ---- tests ----

test "SG13G2's own resistor layouts hold the resistors of their netlists: count, model, width, run, folds and gap" {
    // Oracle: the PDK's LVS test cases, a layout and a netlist each of 84 to
    // 96 resistors, 0 to 9 folds, that its own deck matches. The sizes are
    // compared one by one and not by the verdict alone: a deck that finds no
    // resistor and a reader that drops the cards would match too.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try pins.need(a, try pins.checkout(a, "ihp_open_pdk"), "ihp-sg13g2/libs.tech/klayout/tech/lvs/testing/testcases/unit/res_devices");
    for (cases) |c| {
        errdefer std.debug.print("{s}\n", .{c.model});
        const layout = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/layout/{s}.gds", .{ dir, c.model }), a, .unlimited);
        const text = try netlist(a, dir, c);
        const want = try stated(a, text, c.model);
        try testing.expect(want.len >= 84);
        const r = try run(a, layout, text);
        const got = try found(a, &r, c.model);
        try testing.expectEqual(want.len, got.len);
        for (want, got) |w, g| inline for (.{ "w", "l", "b", "ps" }) |f| {
            // The netlist writes two decimals of a micrometre, the grid is 5 nm.
            testing.expectApproxEqAbs(@field(w, f), @field(g, f), 5) catch |e| {
                std.debug.print("want {any}\n got {any}\n", .{ w, g });
                return e;
            };
        };
        try testing.expectEqual(.match, r.outputs.lvs.?.verdict);
        // One card's folds, and one card's length, are wrong.
        for ([_][2][]const u8{ .{ "w=0.64u l=1.46u b=4", "w=0.64u l=1.46u b=5" }, .{ "w=0.64u l=1.46u b=4", "w=0.64u l=1.56u b=4" } }) |edit| {
            try testing.expectEqual(1, std.mem.count(u8, text, edit[0]));
            const wrong = try run(a, layout, try std.mem.replaceOwned(u8, a, text, edit[0], edit[1]));
            try testing.expectEqual(.mismatch, wrong.outputs.lvs.?.verdict);
        }
    }
}
