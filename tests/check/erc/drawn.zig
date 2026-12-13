//! Drawn circuits for the ERC suites: a process with MOS, diode, resistor
//! and capacitor recognisers, parts drawn one column each with risers to
//! labelled met2 tracks, pads, and the net each drawn shape is on, so a
//! finding's marker maps back to its net.
//!
//! Contents:
//! - `pub const process`, `pub const Part`, `pub const Kind`, `marker`, `isMos`, `pub const NetRect`, `pub const Drawn`
//! - `pub fn draw(arena, labels, parts) !Drawn`, `pub fn drawPads(arena, labels, parts, pads) !Drawn`
//! - `pub fn netAt(shapes, layer, at) ?usize`, `pub fn railIntent(arena) ![]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const fixture = @import("fixture.zig");
const Layout = fixture.Layout;
const pc = @import("ported_circuit.zig");

/// `diode_process` and a capacitor recogniser `mkcap` (model `cap`).
pub const process = pc.diode_process ++
    \\layer mkcap = gds(29, 0)
    \\device capacitor mkcap model "cap" terminals [diff, diff]
    \\
;

/// A drawn part: a MOS (`g` its gate, `a` its source, `b` its drain) or a
/// two-pin device (`a` its first pin, `b` its second), `w` its marker's
/// extent across the channel or body, `l` a MOS gate's length (at most
/// 1000 nm, at least 200 nm).
pub const Part = struct { kind: Kind, g: usize = 0, a: usize, b: usize, w: i64 = 1000, l: i64 = 200 };

pub const Kind = enum {
    nfet,
    pfet,
    diode,
    res,
    cap,

    pub fn marker(k: Kind) []const u8 {
        return switch (k) {
            .nfet => "mkn",
            .pfet => "mkp",
            .diode => "mkdi",
            .res => "mkres",
            .cap => "mkcap",
        };
    }

    pub fn isMos(k: Kind) bool {
        return k == .nfet or k == .pfet;
    }
};

/// One shape the circuit drew on a net: where a finding on that net may sit.
pub const NetRect = struct { layer: []const u8, r: pc.Rect, net: usize };

/// A drawn circuit: its layout and every shape with its net.
pub const Drawn = struct { layout: Layout, shapes: []const NetRect };

/// Draws `parts` one column each, then one labelled met2 track per net.
pub fn draw(arena: Allocator, labels: []const []const u8, parts: []const Part) !Drawn {
    return drawPads(arena, labels, parts, &.{});
}

/// `draw`, and a pad (a `pad` square on a `padv` cut) at the left end of
/// each of `pads`' tracks.
pub fn drawPads(arena: Allocator, labels: []const []const u8, parts: []const Part, pads: []const usize) !Drawn {
    var l: Layout = .{};
    var shapes: std.ArrayList(NetRect) = .empty;
    for (parts, 0..) |p, i| {
        const x0 = @as(i64, @intCast(i)) * pc.pitch;
        const h: i64 = if (p.kind.isMos()) p.w else 1000;
        // A MOS's drain diffusion starts past its gate, `l` long.
        const gl: i64 = if (p.kind.isMos()) p.l else 200;
        std.debug.assert(gl >= 200 and gl <= 1000);
        const left: pc.Rect = .{ x0, 0, x0 + 1000, h };
        const right: pc.Rect = .{ x0 + 1000 + gl, 0, x0 + 2000 + gl, h };
        try pc.rect(&l, arena, "diff", left);
        try pc.rect(&l, arena, "diff", right);
        try shapes.appendSlice(arena, &.{ .{ .layer = "diff", .r = left, .net = p.a }, .{ .layer = "diff", .r = right, .net = p.b } });
        try riserOn(&l, arena, &shapes, x0 + 400, 50, p.a);
        try riserOn(&l, arena, &shapes, x0 + 1400 + gl, 50, p.b);
        if (p.kind.isMos()) {
            const gate: pc.Rect = .{ x0 + 1000, 0, x0 + 1000 + gl, p.w + 600 };
            try pc.rect(&l, arena, "poly", gate);
            try shapes.append(arena, .{ .layer = "poly", .r = gate, .net = p.g });
            try pc.rect(&l, arena, p.kind.marker(), .{ x0 + 1000, 0, x0 + 1000 + gl, p.w });
            try riserOn(&l, arena, &shapes, x0 + 1000, p.w + 400, p.g);
        } else {
            try pc.rect(&l, arena, p.kind.marker(), .{ x0 + 900, 500 - @divExact(p.w, 2), x0 + 1300, 500 + @divExact(p.w, 2) });
        }
    }
    const right = @max(@as(i64, @intCast(parts.len)) * pc.pitch + 1000, 20_000);
    for (labels, 0..) |name, net| {
        const ty = pc.trackY(net);
        const track: pc.Rect = .{ -1000, ty, right, ty + pc.track_h };
        try pc.rect(&l, arena, "met2", track);
        try shapes.append(arena, .{ .layer = "met2", .r = track, .net = net });
        try l.label(arena, "m2txt", -900, ty + 200, name);
    }
    for (pads) |net| {
        const ty = pc.trackY(net);
        try pc.rect(&l, arena, "padv", .{ -600, ty + 100, -400, ty + 300 });
        const pad: pc.Rect = .{ -800, ty, -200, ty + pc.track_h };
        try pc.rect(&l, arena, "pad", pad);
        try shapes.append(arena, .{ .layer = "pad", .r = pad, .net = net });
    }
    return .{ .layout = l, .shapes = shapes.items };
}

/// The net of the drawn shape on `layer` holding `at` (edges included);
/// shapes of one layer on different nets never touch.
pub fn netAt(shapes: []const NetRect, layer: []const u8, at: [2]i64) ?usize {
    var found: ?usize = null;
    for (shapes) |s| {
        if (!std.mem.eql(u8, s.layer, layer)) continue;
        if (at[0] < s.r[0] or at[0] > s.r[2] or at[1] < s.r[1] or at[1] > s.r[3]) continue;
        std.debug.assert(found == null or found.? == s.net);
        found = s.net;
    }
    return found;
}

/// One 1.8 V domain `d` of VDD (power) and VSS (ground).
pub fn railIntent(arena: Allocator) ![]const u8 {
    return pc.intentText(arena, &.{.{ .name = "d", .mv = 1800 }}, &.{ .{ "VDD", "d", "power" }, .{ "VSS", "d", "ground" } });
}

// ---- private ----

fn riserOn(l: *Layout, arena: Allocator, shapes: *std.ArrayList(NetRect), x: i64, base: i64, net: usize) !void {
    try pc.riser(l, arena, x, base, net);
    try shapes.append(arena, .{ .layer = "met1", .r = .{ x, base, x + 200, pc.trackY(net) + pc.track_h }, .net = net });
}
