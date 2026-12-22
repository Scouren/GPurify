//! Magic's own DRC as an oracle: a technology file, preprocessed here for
//! the names it is given, loaded by `magic -dnull`, which reads a GDS
//! layout through the file's `cifinput` style and lists every error box
//! by its rule's reason (`drc listall why`). The boxes come back in the
//! layout's database units, under the rule's name as the category (the
//! last `(...)` of the reason, each character a rule id cannot hold
//! written `_`), in the shape the KLayout oracle gives (`klayout.Foundry`). A missing, failed
//! or overlong run is an error, never a skip.
//!
//! Contents:
//! - `pub const Run = struct`: one technology file and one layout.
//! - `pub fn drc(arena: Allocator, run: Run, dir: []const u8) !klayout.Foundry`
//! - `pub fn named(why: []const u8) ?[]const u8`: the rule name a reason ends with.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const klayout = @import("klayout.zig");
const Rect = klayout.Rect;
const oracle = @import("testgen").oracle;
const io = testing.io;

/// One run: the technology file, the names its `#ifdef`s test, the layout
/// and its top cell, and the layout's database units per micrometre.
pub const Run = struct { tech: []const u8, defines: []const []const u8, gds: []const u8, cell: []const u8, dbu: u32 };

/// The longest one Magic run may take, in seconds.
const limit_s = 1800;

/// The most error boxes one run may list.
const max_boxes = 1 << 20;

/// Magic's DRC of `run.gds` under `run.tech`, in `dir`: every error box
/// in database units, under its rule's name.
pub fn drc(arena: Allocator, run: Run, dir: []const u8) !klayout.Foundry {
    const raw = try std.Io.Dir.cwd().readFileAlloc(io, run.tech, arena, .limited(64 << 20));
    const tech = try std.fmt.allocPrint(arena, "{s}/magic.tech", .{dir});
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tech, .data = try preprocess(arena, raw, run.defines) });
    const out = try std.fmt.allocPrint(arena, "{s}/magic.tsv", .{dir});
    // The reader's default DRC style is the first variant of the first style.
    const script = try std.fmt.allocPrint(arena,
        \\drc off
        \\gds read {s}
        \\load {s}
        \\select top cell
        \\set style [lindex [drc listall style] 0]
        \\drc style [lindex $style 0]
        \\drc check
        \\drc catchup
        \\set out [open {s} w]
        \\puts $out "scale\t[cif scale out]"
        \\foreach {{why boxes}} [drc listall why] {{ foreach b $boxes {{ puts $out "$why\t[join $b \t]" }} }}
        \\close $out
        \\quit -noprompt
        \\
    , .{ run.gds, run.cell, out });
    const tcl = try std.fmt.allocPrint(arena, "{s}/drc.tcl", .{dir});
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tcl, .data = script });
    var cwd = try std.Io.Dir.cwd().openDir(io, dir, .{});
    defer cwd.close(io);
    var diag: oracle.Diagnostic = .{};
    _ = try oracle.run(arena, io, cwd, &.{ "magic", "-dnull", "-noconsole", "-T", tech, tcl }, limit_s, &diag);
    const text = std.Io.Dir.cwd().readFileAlloc(io, out, arena, .unlimited) catch |err| {
        std.debug.print("{s}: magic wrote no {s}\n", .{ run.gds, out });
        return err;
    };
    var found: klayout.Foundry = .{};
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    const head = lines.next() orelse return error.TestHelperOutput;
    if (!std.mem.startsWith(u8, head, "scale\t")) return error.TestHelperOutput;
    // Micrometres per Magic unit, a float Magic prints: rounded to whole database units below.
    const scale = try std.fmt.parseFloat(f64, head["scale\t".len..]);
    var n: usize = 0;
    while (lines.next()) |line| : (n += 1) {
        if (n == max_boxes) return error.TestHelperOutput;
        var f = std.mem.splitScalar(u8, line, '\t');
        const why = f.next().?;
        var r: Rect = undefined;
        for (&r) |*c| {
            const v = try std.fmt.parseFloat(f64, f.next() orelse return error.TestHelperOutput);
            c.* = @intFromFloat(@round(v * scale * @as(f64, @floatFromInt(run.dbu))));
        }
        assert(r[0] <= r[2] and r[1] <= r[3]);
        const g = try found.markers.getOrPut(arena, try category(arena, named(why) orelse why));
        if (!g.found_existing) g.value_ptr.* = .empty;
        try g.value_ptr.append(arena, r);
    }
    return found;
}

/// The rule name a reason ends with, `(m1.2)` → `m1.2`, or null.
pub fn named(why: []const u8) ?[]const u8 {
    const close = std.mem.lastIndexOfScalar(u8, why, ')') orelse return null;
    const open = std.mem.lastIndexOfScalar(u8, why[0..close], '(') orelse return null;
    if (close == open + 1) return null;
    return why[open + 1 .. close];
}

// ---- private ----

/// `name` as a rule id: each character but letters, digits, `_` and `.` written `_`.
fn category(arena: Allocator, name: []const u8) ![]const u8 {
    const out = try arena.dupe(u8, name);
    for (out) |*c| if (!(std.ascii.isAlphanumeric(c.*) or c.* == '_' or c.* == '.')) {
        c.* = '_';
    };
    return out;
}

/// `text` with its `#ifdef`/`#ifndef`/`#else`/`#endif` branches chosen
/// for `defines` and `#define`/`#undef` obeyed, as open_pdks' preproc.py
/// does; every other line kept.
fn preprocess(arena: Allocator, text: []const u8, defines: []const []const u8) ![]const u8 {
    var names: std.StringHashMapUnmanaged(void) = .empty;
    for (defines) |d| try names.put(arena, std.mem.sliceTo(d, '='), {});
    var keep: std.ArrayList(bool) = .empty;
    var done: std.ArrayList(bool) = .empty;
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const live = std.mem.allEqual(bool, keep.items, true);
        var f = std.mem.tokenizeAny(u8, line, " \t\r");
        const w = f.next() orelse "";
        const arg = f.next() orelse "";
        if (std.mem.eql(u8, w, "#ifdef") or std.mem.eql(u8, w, "#ifndef")) {
            const on = names.contains(arg) == std.mem.eql(u8, w, "#ifdef");
            try keep.append(arena, on);
            try done.append(arena, on);
        } else if (std.mem.eql(u8, w, "#else")) {
            if (keep.items.len == 0) return error.TestUnbalancedIf;
            keep.items[keep.items.len - 1] = !done.items[done.items.len - 1];
        } else if (std.mem.eql(u8, w, "#endif")) {
            if (keep.items.len == 0) return error.TestUnbalancedIf;
            _ = keep.pop();
            _ = done.pop();
        } else if (std.mem.eql(u8, w, "#define")) {
            if (live) try names.put(arena, arg, {});
        } else if (std.mem.eql(u8, w, "#undef")) {
            if (live) _ = names.remove(arg);
        } else if (live) {
            try out.appendSlice(arena, line);
            try out.append(arena, '\n');
        }
    }
    if (keep.items.len != 0) return error.TestUnbalancedIf;
    return out.items;
}

// ---- tests ----

test "a reason's rule name is its last parenthesised group" {
    // Oracle: spec example. sky130.tech's reasons end in the rule's name
    // in parentheses; a reason without one names none.
    try testing.expectEqualStrings("diff/tap.1", named("Diffusion width < %d (diff/tap.1)").?);
    try testing.expectEqualStrings("m1.2", named("Space (x) (m1.2)").?);
    try testing.expectEqual(null, named("No name"));
}
