//! The conventional option syntax (gap report F17), table-driven over the
//! option table: both spellings of every valued option, repeats, `--`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const args = @import("../args.zig");
const options = @import("../options.zig");
const Flag = options.Flag;

// ---- tests ----

/// One valued option on a command line that takes it: the rest of the
/// line, and a value it accepts.
const Case = struct { flag: Flag, line: []const []const u8, value: []const u8 };

const drc = &[_][]const u8{ "drc", "t.gds", "--deck", "d" };
const reading = &[_][]const u8{ "lvs", "t.gds", "--deck", "d", "--reference", "r.v" };
const early = &[_][]const u8{ "drc", "t.gds", "--deck", "d", "--early-rules" };
const pex = &[_][]const u8{ "pex", "t.gds", "--deck", "d" };
const looped = &[_][]const u8{ "pex", "t.gds", "--deck", "d", "--loop", "s", "--return", "g" };

const cases = [_]Case{
    .{ .flag = .deck, .line = &.{ "drc", "t.gds" }, .value = "d" },
    .{ .flag = .reference, .line = &.{ "lvs", "t.gds", "--deck", "d" }, .value = "r.sp" },
    .{ .flag = .define, .line = reading, .value = "USE_POWER_PINS=1" },
    .{ .flag = .@"tie-low", .line = reading, .value = "vss" },
    .{ .flag = .@"tie-high", .line = reading, .value = "vdd" },
    .{ .flag = .case, .line = reading, .value = "insensitive" },
    .{ .flag = .bus, .line = reading, .value = "angle" },
    .{ .flag = .intent, .line = &.{ "erc", "t.gds", "--deck", "d" }, .value = "i.json" },
    .{ .flag = .currents, .line = &.{ "erc", "t.gds", "--deck", "d", "--reference", "r.sp" }, .value = "c.txt" },
    .{ .flag = .power, .line = &.{ "erc", "t.gds", "--deck", "d", "--reference", "r.sp" }, .value = "p.txt" },
    .{ .flag = .@"esd-netlist", .line = &.{ "erc", "t.gds", "--deck", "d", "--intent", "i.json" }, .value = "e.sp" },
    .{ .flag = .@"thermal-map", .line = &.{ "erc", "t.gds", "--deck", "d" }, .value = "die.map" },
    .{ .flag = .vcd, .line = &.{ "erc", "t.gds", "--deck", "d", "--reference", "r.sp", "--currents", "c.txt" }, .value = "d.vcd" },
    .{ .flag = .windows, .line = &.{ "erc", "t.gds", "--deck", "d", "--reference", "r.sp", "--currents", "c.txt" }, .value = "w.txt" },
    .{ .flag = .@"dynamic-waves", .line = &.{ "erc", "t.gds", "--deck", "d" }, .value = "waves.txt" },
    .{ .flag = .@"noise-map", .line = &.{ "erc", "t.gds", "--deck", "d" }, .value = "noise.csv" },
    .{ .flag = .@"sim-models", .line = &.{ "erc", "t.gds", "--deck", "d" }, .value = "models.sp" },
    .{ .flag = .quasistatic, .line = pex, .value = "n1" },
    .{ .flag = .@"random-walk", .line = &.{ "pex", "t.gds", "--deck", "d", "--quasistatic", "n1" }, .value = "0.01" },
    .{ .flag = .loop, .line = &.{ "pex", "t.gds", "--deck", "d", "--return", "g" }, .value = "s" },
    .{ .flag = .@"return", .line = &.{ "pex", "t.gds", "--deck", "d", "--loop", "s" }, .value = "g" },
    .{ .flag = .frequency, .line = looped, .value = "1e9" },
    .{ .flag = .sweep, .line = looped, .value = "1e6:1e9:3" },
    .{ .flag = .ladder, .line = looped, .value = "l.sp" },
    .{ .flag = .touchstone, .line = looped, .value = "t.s1p" },
    .{ .flag = .format, .line = pex, .value = "spef" },
    .{ .flag = .o, .line = &.{ "pex", "t.gds", "--deck", "d", "--format", "spice" }, .value = "c.sp" },
    .{ .flag = .triplet, .line = &.{ "pex", "t.gds", "--deck", "d", "--format", "spef" }, .value = "cbest,nominal,cworst" },
    .{ .flag = .lef, .line = &.{ "drc", "t.def", "--deck", "d" }, .value = "tech.lef" },
    .{ .flag = .spec, .line = &.{ "lib", "t.gds", "--deck", "d", "--output-dir", "o" }, .value = "s.json" },
    .{ .flag = .@"output-dir", .line = &.{ "lib", "t.gds", "--deck", "d", "--spec", "s.json" }, .value = "o" },
    .{ .flag = .top, .line = drc, .value = "a" },
    .{ .flag = .cell, .line = drc, .value = "leaf" },
    .{ .flag = .rule, .line = drc, .value = "m1.1" },
    .{ .flag = .@"skip-rule", .line = drc, .value = "m1.2" },
    .{ .flag = .recipe, .line = drc, .value = "quick" },
    .{ .flag = .@"early-budget", .line = early, .value = "10" },
    .{ .flag = .area, .line = drc, .value = "0,-1,1.5,2" },
    .{ .flag = .@"short-net", .line = drc, .value = "VDD" },
    .{ .flag = .@"short-ignore", .line = drc, .value = "poly" },
    .{ .flag = .@"short-cut", .line = drc, .value = "via1" },
    .{ .flag = .@"short-window", .line = drc, .value = "0,-1.5,20,30" },
    .{ .flag = .@"short-order", .line = drc, .value = "supplies" },
    .{ .flag = .@"short-labels", .line = drc, .value = "l.txt" },
    .{ .flag = .backend, .line = drc, .value = "cpu" },
    .{ .flag = .threads, .line = drc, .value = "4" },
    .{ .flag = .hierarchy, .line = drc, .value = "hierarchical" },
    .{ .flag = .tile, .line = &.{ "drc", "t.gds", "--deck", "d", "--hierarchy", "tiled" }, .value = "2.5" },
    .{ .flag = .checkpoint, .line = drc, .value = "run.ck" },
    .{ .flag = .@"resume", .line = drc, .value = "run.ck" },
    .{ .flag = .incremental, .line = drc, .value = "state" },
    .{ .flag = .whatif, .line = drc, .value = "e.txt" },
    .{ .flag = .@"write-waivers", .line = drc, .value = "w.deck" },
    .{ .flag = .rdb, .line = drc, .value = "r.lyrdb" },
    .{ .flag = .@"rdb-format", .line = &.{ "drc", "t.gds", "--deck", "d", "--rdb", "r.db" }, .value = "ascii" },
    .{ .flag = .heatmap, .line = drc, .value = "h.json" },
    .{ .flag = .@"heatmap-window", .line = &.{ "drc", "t.gds", "--deck", "d", "--heatmap", "h.json" }, .value = "2.5" },
    .{ .flag = .@"dump-layers", .line = drc, .value = "d.gds" },
    .{ .flag = .@"lvs-report", .line = &.{ "lvs", "t.gds", "--deck", "d", "--reference", "r.sp" }, .value = "r.json" },
    .{ .flag = .l2n, .line = &.{ "lvs", "t.gds", "--deck", "d", "--reference", "r.sp" }, .value = "r.l2n" },
    .{ .flag = .lvsdb, .line = &.{ "lvs", "t.gds", "--deck", "d", "--reference", "r.sp" }, .value = "r.lvsdb" },
};

/// The options read on a line of their own, never a run's: the `--xref`
/// query's (cli/xref.zig, its syntax tested in cli/tests/xref.zig) and
/// `deck --from`'s (cli/deck.zig, tested in cli/tests/foreign.zig).
const own_line = [_]Flag{ .xref, .@"xref-net", .@"xref-device", .@"xref-shapes", .from, .precision, .rd };

fn parsed(arena: Allocator, line: []const []const u8, extra: []const []const u8) !args.Cli {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, line);
    try argv.appendSlice(arena, extra);
    var message: []const u8 = "";
    return args.parse(arena, argv.items, &message) catch |e| {
        std.debug.print("refused: {s}\n", .{message});
        return e;
    };
}

fn refused(arena: Allocator, line: []const []const u8, extra: []const []const u8) ![]const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, line);
    try argv.appendSlice(arena, extra);
    var message: []const u8 = "";
    if (args.parse(arena, argv.items, &message)) |_| return error.TestUnexpectedResult else |e| try testing.expectEqual(error.Usage, e);
    return message;
}

test "every valued option reads the same as --option value and --option=value" {
    // Oracle: law: `--a=b` and `--a b` are one option and one value, so the
    // two command lines parse to equal `Cli`s, for every valued option of
    // the table (the case list is compared with the table, name for name);
    // `-o`, a short option, takes its value only as the next argument.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var covered: std.EnumSet(Flag) = .empty;
    for (cases) |c| {
        covered.insert(c.flag);
        const name = options.spelling(c.flag);
        const apart = try parsed(arena, c.line, &.{ name, c.value });
        if (c.flag == .o) {
            const joined = try std.fmt.allocPrint(arena, "-o={s}", .{c.value});
            try testing.expectEqualStrings("unknown option -o=c.sp", try refused(arena, c.line, &.{joined}));
            continue;
        }
        const joined = try parsed(arena, c.line, &.{try std.fmt.allocPrint(arena, "{s}={s}", .{ name, c.value })});
        try testing.expectEqualDeep(apart, joined);
    }
    for (std.enums.values(Flag)) |f| {
        const own = std.mem.indexOfScalar(Flag, &own_line, f) != null;
        try testing.expectEqual(options.rows.get(f).value != null and !own, covered.contains(f));
    }
}

test "a single-valued option given twice is refused in either spelling, and a repeatable one keeps both" {
    // Oracle: docs/src/reference/cli.md (Option syntax): never last-wins.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (cases) |c| {
        const name = options.spelling(c.flag);
        const joined = try std.fmt.allocPrint(arena, "{s}={s}", .{ name, c.value });
        switch (options.rows.get(c.flag).repeat) {
            .once => {
                const want = try std.fmt.allocPrint(arena, "{s} was given twice; it takes one value", .{name});
                try testing.expectEqualStrings(want, try refused(arena, c.line, &.{ name, c.value, name, c.value }));
                if (c.flag != .o) try testing.expectEqualStrings(want, try refused(arena, c.line, &.{ joined, name, c.value }));
            },
            .many => _ = try parsed(arena, c.line, &.{ name, c.value, joined }),
        }
    }
    const two = try parsed(arena, drc, &.{ "--rule=a", "--rule", "b" });
    try testing.expectEqual(2, two.selection.rules.len);
    try testing.expectEqualStrings("b", two.selection.rules[1]);
}

test "-- ends the options, and a switch takes no value" {
    // Oracle: docs/src/reference/cli.md (Option syntax): after `--` every
    // argument is a file, even one that starts with `-`.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const dashed = try parsed(arena, &.{ "drc", "--deck", "d", "--", "-t.gds" }, &.{});
    try testing.expectEqualStrings("-t.gds", dashed.inputs.layout);
    try testing.expectEqualStrings("one layout file, but a second was given: --deck", try refused(arena, &.{ "drc", "t.gds", "--", "--deck", "d" }, &.{}));
    try testing.expectEqualStrings("--help takes no value", try refused(arena, drc, &.{"--help=x"}));
    try testing.expectEqualStrings("--version is answered alone: gpurify --version, or gpurify <command> --help", try refused(arena, drc, &.{"--version"}));
    try testing.expectEqualStrings("drc takes no --spec", try refused(arena, drc, &.{ "--spec", "s.json" }));
    try testing.expectEqualStrings("erc takes no --area", try refused(arena, &.{ "erc", "t.gds", "--deck", "d" }, &.{ "--area", "0,0,1,1" }));
    try testing.expectEqualStrings("--area wants x0,y0,x1,y1 in um with x0 < x1 and y0 < y1, got 1,0,0,1", try refused(arena, drc, &.{ "--area", "1,0,0,1" }));
    try testing.expectEqualStrings("--rule m1 and --skip-rule m1 ask for the same rule both ways", try refused(arena, drc, &.{ "--rule", "m1", "--skip-rule=m1" }));
}

test "compare and deck read their options in both spellings, and once" {
    // Oracle: the same law as the other commands', through the one helper
    // the two hand-written readers share (options.conventional).
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var message: []const u8 = "";
    const split = try options.conventional(arena, &.{ "a", "--spec=s.json", "--", "--spec=x" }, &message);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "a", "--spec", "s.json", "--", "--spec=x" }), split);
    try testing.expectError(error.Usage, options.conventional(arena, &.{ "--format", "json", "--format=json" }, &message));
    try testing.expectEqualStrings("--format was given twice; it takes one value", message);
}
