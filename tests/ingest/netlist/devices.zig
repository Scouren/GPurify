//! Device families in the reference reader (catalog LVS-067, report ids
//! L15, L16): a deck model called as a device in either dialect, whether or
//! not the netlist defines a subcircuit of that name, and the body terminal
//! a PDK's three-pin passive carries. Each construct is checked against the
//! netlist that states the same devices the way the reader always read.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const nl = ingest.netlist;
const StrTable = geom.StrTable;
const StrId = geom.StrId;
const DeviceKind = ingest.deck.DeviceKind;
const DeviceRecognition = ingest.deck.DeviceRecognition;
const gpa = testing.allocator;

/// A flattened netlist as sorted device lines: model, kind, terminal nets,
/// parameters to six significant digits.
const Flat = struct {
    arena: std.heap.ArenaAllocator,
    devices: []const []const u8 = &.{},

    fn deinit(f: *Flat) void {
        f.arena.deinit();
    }
};

/// The deck's recognisers, by model and kind.
const Model = struct { []const u8, DeviceKind };

// ---- private ----

/// `text` read in `dialect` against a deck of `models`, flattened from its
/// one top.
fn read(text: []const u8, dialect: nl.Dialect, models: []const Model, diag: *nl.Diagnostic) !Flat {
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var kinds: [8]DeviceKind = undefined;
    var ids: [8]StrId = undefined;
    std.debug.assert(models.len <= kinds.len);
    for (models, 0..) |m, k| {
        kinds[k] = m[1];
        ids[k] = try strings.intern(gpa, m[0]);
    }
    const devices: DeviceRecognition = .{ .kind = kinds[0..models.len], .model = ids[0..models.len] };
    var n = try nl.readFiles(gpa, gpa, &.{.{ .path = "t", .text = text }}, dialect, &strings, &devices, .{}, diag);
    defer n.deinit(gpa);
    var f: Flat = .{ .arena = .init(gpa) };
    errdefer f.arena.deinit();
    const a = f.arena.allocator();
    const top = (try n.top(gpa)) orelse return error.NoTop;
    var flat = try nl.flattenTop(gpa, &n, top, &strings, diag);
    defer flat.deinit(gpa);
    const lines = try a.alloc([]const u8, flat.device_model.items.len);
    for (lines, 0..) |*d, row| {
        var text_out: std.ArrayList(u8) = .empty;
        try text_out.print(a, "{s} {s}", .{ strings.resolve(flat.device_model.items[row]), @tagName(flat.device_kind.items[row]) });
        for (flat.terminalsOf(@intCast(row))) |t| try text_out.print(a, " {s}", .{strings.resolve(flat.net_name.items[@backingInt(t)])});
        for (flat.paramsOf(@intCast(row))) |p| try text_out.print(a, " {s}={e:.5}", .{ strings.resolve(p.name), p.value });
        d.* = text_out.items;
    }
    std.mem.sort([]const u8, lines, {}, lessText);
    f.devices = lines;
    return f;
}

fn lessText(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

/// The two texts read to the same flat devices.
fn same(a_text: []const u8, a_dialect: nl.Dialect, b_text: []const u8, b_dialect: nl.Dialect, models: []const Model) !void {
    var diag: nl.Diagnostic = .{};
    var a = try read(a_text, a_dialect, models, &diag);
    defer a.deinit();
    var b = try read(b_text, b_dialect, models, &diag);
    defer b.deinit();
    if (a.devices.len != b.devices.len) {
        for (a.devices) |l| std.debug.print("  a: {s}\n", .{l});
        for (b.devices) |l| std.debug.print("  b: {s}\n", .{l});
        return error.TestExpectedEqual;
    }
    for (a.devices, b.devices) |x, y| try testing.expectEqualStrings(x, y);
}

/// `text` gives exactly the device lines `want`, sorted.
fn gives(text: []const u8, dialect: nl.Dialect, models: []const Model, want: []const []const u8) !void {
    var diag: nl.Diagnostic = .{};
    var f = try read(text, dialect, models, &diag);
    defer f.deinit();
    if (f.devices.len != want.len) {
        for (f.devices) |l| std.debug.print("  got: {s}\n", .{l});
        return error.TestExpectedEqual;
    }
    for (want, f.devices) |w, g| try testing.expectEqualStrings(w, g);
}

test "a Spectre instance of a deck model is that device though the netlist defines the subcircuit" {
    // Oracle: metamorphic, catalog LVS-067 (report L16): the SPICE `X` call
    // of the same model, which the reader already reads as the device, and
    // the line worked by hand. The defined body (one inner resistor) never
    // appears, and the definition is no candidate top.
    const models = [_]Model{ .{ "rhigh", .resistor }, .{ "nch", .mos } };
    const scs =
        \\subckt rhigh a b
        \\r0 (a b) resistor r=1k
        \\ends rhigh
        \\subckt nch d g s b
        \\parameters w=1u l=1u
        \\m0 (d g s b) nmos w=w l=l
        \\ends nch
        \\subckt top n1 n2 n3
        \\xr1 (n1 n2) rhigh w=2u l=10u
        \\xm1 (n2 n3 n1 n1) nch w=1u l=150n
        \\ends top
        \\
    ;
    const spice =
        \\.subckt top n1 n2 n3
        \\XR1 n1 n2 rhigh w=2u l=10u
        \\XM1 n2 n3 n1 n1 nch w=1u l=0.15u
        \\.ends
        \\
    ;
    try same(scs, .spectre, spice, .spice, &models);
    try gives(scs, .spectre, &models, &.{
        "nch mos n2 n3 n1 n1 w=1.00000e-6 l=1.50000e-7",
        "rhigh resistor n1 n2 w=2.00000e-6 l=1.00000e-5",
    });
}
