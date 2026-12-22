//! A PDK's cell library on disk → its cells (cells.zig), each once with its
//! layout and the netlist the library holds for it. A cell is found by
//! name over the whole library, since a PDK may file one in two folders
//! with its netlist beside one of them only. Copies that differ, and a
//! netlist filed under another name, are errors naming the files: which of
//! two layouts was compared, or that none was, must not depend on an order.
//!
//! Contents:
//! - `pub const Library = struct`: the cells and how many layout files they came from.
//! - `pub fn read(a: Allocator, dir: []const u8, comptime ext: []const u8) !Library`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const cells = @import("cells.zig");
const pins = @import("pins.zig");
const io = testing.io;

/// The cells of one library, in the order of their first layout's path.
pub const Library = struct {
    /// Layout files read, second copies included.
    files: usize,
    cells: []const cells.Cell,
};

/// The library under `dir`: one cell per name of a `.gds` file, with the
/// text of the `<name><ext>` file wherever it lies; null only when no
/// `ext` file of the library is named for the cell or defines its
/// subcircuit.
pub fn read(a: Allocator, dir: []const u8, comptime ext: []const u8) !Library {
    const layouts = try pins.filesUnder(a, dir, ".gds");
    const netlists = try pins.filesUnder(a, dir, ext);
    var out: std.ArrayList(cells.Cell) = .empty;
    for (layouts, 0..) |path, k| {
        const name = std.fs.path.stem(path);
        if (named(layouts[0..k], name) != null) continue;
        _ = try onlyText(a, layouts[k..], name);
        const text = try onlyText(a, netlists, name) orelse none: {
            for (netlists) |other| if (try defines(a, other, name)) {
                std.debug.print("{s} has no {s}{s}, and {s} defines its subcircuit\n", .{ path, name, ext, other });
                return error.TestNetlistElsewhere;
            };
            break :none null;
        };
        try out.append(a, .{ .name = name, .layout = path, .netlist = text });
    }
    assert(out.items.len != 0 and out.items.len <= layouts.len);
    return .{ .files = layouts.len, .cells = out.items };
}

// ---- private ----

/// The first of `files` with the stem `name`.
fn named(files: []const []const u8, name: []const u8) ?[]const u8 {
    for (files) |path| if (std.mem.eql(u8, std.fs.path.stem(path), name)) return path;
    return null;
}

/// The bytes of the files with the stem `name`, which must be the same in
/// each; null without one.
fn onlyText(a: Allocator, files: []const []const u8, name: []const u8) !?[]const u8 {
    const first = named(files, name) orelse return null;
    const text = try readAll(a, first);
    for (files) |path| if (std.mem.eql(u8, std.fs.path.stem(path), name) and !std.mem.eql(u8, text, try readAll(a, path))) {
        std.debug.print("two copies of {s} differ: {s} and {s}\n", .{ name, first, path });
        return error.TestCopiesDiffer;
    };
    return text;
}

/// Whether the netlist file at `path` holds the subcircuit `name`.
fn defines(a: Allocator, path: []const u8, name: []const u8) !bool {
    var lines = std.mem.tokenizeAny(u8, try readAll(a, path), "\r\n");
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const card = words.next() orelse continue;
        if (std.ascii.eqlIgnoreCase(card, ".subckt") and std.ascii.eqlIgnoreCase(words.next() orelse "", name)) return true;
    }
    return false;
}

fn readAll(a: Allocator, path: []const u8) ![]const u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited);
}

// ---- tests ----

test "a cell filed in two folders is read once, with the netlist beside either copy" {
    // Oracle: a library built by hand as gf180mcu_fd_sc_mcu7t5v0 is: `inv`
    // and `clkinv` folders both hold buf's layout, the netlist beside the
    // second; tap has a layout alone.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const u8{ "clkinv", "inv", "tap" }) |folder| try tmp.dir.createDirPath(io, folder);
    for ([_][2][]const u8{
        .{ "clkinv/buf.gds", "B" }, .{ "inv/buf.gds", "B" },                 .{ "inv/buf.cdl", ".SUBCKT buf A Y\n.ENDS\n" },
        .{ "inv/not.gds", "N" },    .{ "inv/not.cdl", ".SUBCKT not A Y\n" }, .{ "tap/tap.gds", "T" },
    }) |f| try tmp.dir.writeFile(io, .{ .sub_path = f[0], .data = f[1] });
    const dir = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const got = try read(a, dir, ".cdl");
    try testing.expectEqual(4, got.files);
    try testing.expectEqual(3, got.cells.len);
    for ([_][]const u8{ "buf", "not", "tap" }, [_]?[]const u8{ ".SUBCKT buf A Y\n.ENDS\n", ".SUBCKT not A Y\n", null }, got.cells) |name, text, cell| {
        try testing.expectEqualStrings(name, cell.name);
        try testing.expectEqualDeep(text, cell.netlist);
    }
}

test "two copies of a cell that differ fail, and so does a netlist filed under another name" {
    // Oracle: definition. The library above with one byte of one copy's
    // layout changed, then of a second netlist's, then with tap's
    // subcircuit in the inverter's file: nothing tells which was meant.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base = [_][2][]const u8{ .{ "x/buf.gds", "B" }, .{ "y/buf.gds", "B" }, .{ "y/buf.cdl", ".SUBCKT buf A Y\n" }, .{ "y/tap.gds", "T" } };
    const changes = [_]struct { [2][]const u8, anyerror }{
        .{ .{ "x/buf.gds", "b" }, error.TestCopiesDiffer },
        .{ .{ "x/buf.cdl", ".SUBCKT buf Y A\n" }, error.TestCopiesDiffer },
        .{ .{ "y/inv.cdl", "* two in one\n.subckt\tTAP VPW VNW\n" }, error.TestNetlistElsewhere },
    };
    for (changes) |change| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        for ([_][]const u8{ "x", "y" }) |folder| try tmp.dir.createDirPath(io, folder);
        for (base) |f| try tmp.dir.writeFile(io, .{ .sub_path = f[0], .data = f[1] });
        const dir = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
        try testing.expectEqual(2, (try read(a, dir, ".cdl")).cells.len);
        try tmp.dir.writeFile(io, .{ .sub_path = change[0][0], .data = change[0][1] });
        try testing.expectError(change[1], read(a, dir, ".cdl"));
    }
}
