//! A KLayout LVS script's own functions: `connect` to connectivity and
//! text-layer rows, `extract_devices` with a built-in MOS class to device
//! rows, and the comparison setup noted or refused by name. A MOS class's
//! layer hash (`{ "SD" => sd, "G" => gate, "P" => poly, "W" => well }`)
//! is read here, the only hash the reader reads. In: the function's name
//! and the tokens after it. Out: rows, or null for a name it does not own.
//! Cites docs/src/reference/deck/klayout.md (LVS scripts).
//!
//! Contents:
//! - `pub fn function(e: *Eval, name: []const u8) Fail!?Value`

const std = @import("std");
const assert = std.debug.assert;
const program = @import("../program.zig");
const NodeId = program.NodeId;
const StrId = program.StrId;
const none = program.none;
const state = @import("state.zig");
const Reader = state.Reader;
const Value = state.Value;
const Fail = state.Fail;
const Eval = @import("eval.zig").Eval;
const max_args = @import("eval.zig").max_args;

/// Comparison setup that changes no extracted net or device: the run
/// reads the reference netlist and writes the reports itself.
const setup = [_][]const u8{ "schematic", "compare", "report_lvs", "align", "netlist", "target_netlist", "lvs_data", "no_lvs_hints", "flatten_circuit" };

/// Comparison options GPurify's LVS has no control for.
const unlowered = [_][]const u8{ "same_nets", "same_nets!", "same_circuits", "same_device_classes", "tolerance", "blank_circuit", "consider_net_names", "max_res", "max_caps", "max_branch_complexity", "max_depth", "join_symmetric_nets", "connect_global", "connect_implicit", "connect_explicit", "global_net", "split_gates", "enable_parameter", "disable_parameter" };

/// The MOS classes and whether each has a bulk terminal.
const mos_classes = [_]struct { []const u8, bool }{ .{ "mos3", false }, .{ "mos4", true }, .{ "dmos3", false }, .{ "dmos4", true } };

/// The function `name` of an LVS script, its arguments read from `e`;
/// null when it is no LVS function.
pub fn function(e: *Eval, name: []const u8) Fail!?Value {
    const r = e.r;
    assert(r.mode == .lvs);
    for (setup) |s| if (eql(name, s)) {
        var buf: [max_args]Value = undefined;
        _ = try e.args(&buf);
        if (!e.dry) try r.note(try std.fmt.allocPrint(r.arena, "`{s}`: the run's own reference netlist and reports", .{name}), .N3851);
        return .nil;
    };
    for (unlowered) |s| if (eql(name, s)) {
        if (e.dry) return try skip(e);
        return r.refuse("{s}, which GPurify's LVS has no control for", .{name}, .E3804);
    };
    if (eql(name, "connect")) {
        var buf: [max_args]Value = undefined;
        const a = try e.args(&buf);
        if (e.dry) return .nil;
        if (a.len != 2 or a[0] != .layer or a[1] != .layer) return r.refuse("connect wants two layers", .{}, .E3802);
        if (a[0].layer.edges or a[1].layer.edges) return r.refuse("connect of an edge layer", .{}, .E3804);
        try connect(r, a[0].layer.node, a[1].layer.node);
        return .nil;
    }
    if (eql(name, "extract_devices")) return if (e.dry) try skip(e) else try devices(e);
    return null;
}

// ---- private ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Steps over a call's bracketed arguments, if any, unread.
fn skip(e: *Eval) Fail!Value {
    if (!e.isAt(0, "(")) return .nil;
    var depth: u32 = 0;
    while (e.at < e.end) {
        const t = e.peek();
        e.at += 1;
        if (eql(t, "(") or eql(t, "[") or eql(t, "{")) depth += 1;
        if (eql(t, ")") or eql(t, "]") or eql(t, "}")) depth -= 1;
        if (depth == 0) return .nil;
    }
    return e.r.refuse("an unclosed `(`", .{}, .E3802);
}

/// `connect(a, b)`: shapes of the two layers join where they touch; a
/// text layer names the nets of the other.
fn connect(r: *Reader, a: NodeId, b: NodeId) Fail!void {
    const ta = r.texts.contains(@backingInt(a));
    const tb = r.texts.contains(@backingInt(b));
    if (ta and tb) return r.refuse("connect of two text layers", .{}, .E3804);
    if (ta or tb) {
        const text = try nameOf(r, if (ta) a else b);
        const named = try nameOf(r, if (ta) b else a);
        return r.prog.stmt(r.arena, .label, r.where(), @backingInt(text), @backingInt(named));
    }
    const list = try r.prog.list(r.arena, &.{ @backingInt(try nameOf(r, a)), @backingInt(try nameOf(r, b)) });
    try r.prog.stmt(r.arena, .connect, r.where(), none, list);
}

/// The layer name node `n` reads: its own, or a derived layer declared for it.
fn nameOf(r: *Reader, n: NodeId) Fail!StrId {
    const i = @backingInt(n);
    if (r.prog.nodes.items(.tag)[i] == .layer) return @fromBackingInt(r.prog.nodes.items(.a)[i]);
    const id = try r.fresh("conductor");
    try r.prog.stmt(r.arena, .derived, r.where(), @backingInt(id), i);
    return id;
}

/// `extract_devices(mos4("model"), { "SD" => sd, "G" => gate, "P" => poly, "W" => well })`.
fn devices(e: *Eval) Fail!Value {
    const r = e.r;
    try e.expect("(");
    const class = e.peek();
    const bulk = for (mos_classes) |c| {
        if (eql(class, c[0])) break c[1];
    } else return r.refuse("extract_devices of the class {s}", .{class}, .E3804);
    e.at += 1;
    try e.expect("(");
    const model = try e.expression();
    try e.expect(")");
    if (model != .string or model.string.interp) return r.refuse("extract_devices with a computed model name", .{}, .E3801);
    try e.expect(",");
    try e.expect("{");
    var pins: [4]?NodeId = .{ null, null, null, null };
    const keys = [_][]const u8{ "G", "P", "SD", "W" };
    var n: u32 = 0;
    while (!e.isAt(0, "}")) : (n += 1) {
        if (n == 16 or e.at >= e.end) return r.refuse("extract_devices with an unclosed layer hash", .{}, .E3802);
        const key = try e.expression();
        try e.expect("=>");
        const v = try e.expression();
        if (key != .string) return r.refuse("extract_devices with a computed layer key", .{}, .E3801);
        const k = for (keys, 0..) |kk, j| {
            if (eql(key.string.text, kk)) break j;
        } else return r.refuse("extract_devices with the layer key \"{s}\"", .{key.string.text}, .E3804);
        if (v != .layer or v.layer.edges) return r.refuse("extract_devices with \"{s}\" not a polygon layer", .{key.string.text}, .E3804);
        pins[k] = v.layer.node;
        if (!e.isAt(0, ",")) break;
        e.at += 1;
    }
    try e.expect("}");
    try e.expect(")");
    if (e.dry) return .nil;
    for (pins[0..3], keys[0..3]) |p, k| if (p == null) return r.refuse("extract_devices with no \"{s}\" layer", .{k}, .E3802);
    if (bulk != (pins[3] != null)) return r.refuse("extract_devices {s} with a \"W\" layer {s}", .{ class, if (bulk) "missing" else "given" }, .E3804);
    const seed = try nameOf(r, pins[0].?);
    const gate = try nameOf(r, pins[1].?);
    const sd = try nameOf(r, pins[2].?);
    const well: u32 = if (pins[3]) |w| @backingInt(try nameOf(r, w)) else none;
    const list = try r.prog.list(r.arena, &.{ @backingInt(program.DeviceKind.mos), @backingInt(try r.prog.intern(r.arena, model.string.text)), @backingInt(gate), @backingInt(sd), @backingInt(sd), well });
    try r.prog.stmt(r.arena, .device, r.where(), @backingInt(seed), list);
    return .nil;
}
