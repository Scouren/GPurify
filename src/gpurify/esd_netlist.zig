//! `erc --esd-netlist` (catalog ERC-C15, report E09): a loaded and
//! extracted design → its ESD sub-networks as one SPICE file, every
//! `esd_path` row's pin into every supply its clamps reach as a `.subckt`
//! (check's `erc.esd.netlist`), after a header naming the run and the unit
//! of every size. The file is ready for a transient run once a bench
//! includes the device models and drives each subcircuit's first port
//! against its second.
//!
//! Refused, with `why`, before the first byte: a deck with no `esd_path`
//! row (the row names the pad layer, the clamps and the current), a run
//! with no design intent or one naming none of this layout's nets (the
//! supplies are the intent's), a net carrying two labels (the intent
//! cannot say which it is), and a design where no pin reaches a supply
//! through its clamps (an empty file would read as a design without ESD
//! paths). Refused while writing: a network that cannot be built or named.
//!
//! Contents:
//! - `pub const Error = error{Refused} || Allocator.Error || std.Io.Writer.Error`
//! - `pub fn write(gpa: Allocator, w: *std.Io.Writer, loaded: *const Loaded, extracted: *const Extracted, head: *const Header, why: *[]const u8) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const geom = @import("geom");
const float = geom.float;
const check = @import("check");
const erc = check.erc;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const Header = @import("export/header.zig").Header;
const unplaced = @import("unplaced.zig");

/// `Refused`: `why` says why, in the caller's allocator.
pub const Error = error{Refused} || Allocator.Error || Writer.Error;

/// Writes the header and every sub-network to `w`. `gpa` holds the
/// networks while each is written and `why`'s text after a refusal.
pub fn write(gpa: Allocator, w: *Writer, loaded: *const Loaded, extracted: *const Extracted, head: *const Header, why: *[]const u8) Error!void {
    const deck = &loaded.deck.deck;
    const t = &loaded.deck.erc.tables.esd_path;
    if (t.head.len() == 0) return refuse(gpa, why, "--esd-netlist: the deck states no esd_path rule, which names the pad layer, the clamps and the current of the network written", .{});
    const intent_doc = if (loaded.intent) |*i| i else return refuse(gpa, why, "--esd-netlist needs --intent: the supplies a pin discharges into are the intent's", .{});
    if (extracted.ports.shortedNet() != null) return refuse(gpa, why, "--esd-netlist: one net carries two labels, a short between named nets, so the intent cannot say which supply it is", .{});
    var intent: erc.facts.IntentMap = .{};
    defer intent.deinit(gpa);
    try erc.facts.resolveIntentInto(gpa, intent_doc, &extracted.ports, &extracted.nets, &intent);
    const missing = try unplaced.clauseOfAny(gpa, loaded, &extracted.ports, intent_doc.supply_net);
    if (missing.len > 0) return refuse(gpa, why, "--esd-netlist: the layout has no net for a supply of the intent{s}", .{missing});
    if (!intent.isUsable()) return refuse(gpa, why, "--esd-netlist: the intent names no supply this layout has", .{});
    const unit_nm = deck.devices.netlist_scale_nm orelse 1e9;
    const naming: erc.esd.netlist.Naming = .{
        .strings = &loaded.strings,
        .ports = &extracted.ports,
        .recognition = &deck.devices,
        .dbu_per_unit = unit_nm * @as(f64, @floatFromInt(loaded.grid.dbu_per_um)) / 1000.0,
    };
    // Every network into memory first, so a refusal leaves `w` untouched.
    var body: Writer.Allocating = .init(gpa);
    defer body.deinit();
    var refusal: erc.esd.netlist.Refusal = .{};
    const design: erc.Design = .{ .store = &loaded.store, .nets = &extracted.nets, .devices = &extracted.devices };
    const process: erc.power_grid.Process = .{ .grid = loaded.grid, .stack = &deck.stack, .connectivity = &deck.connectivity, .bridged = extracted.bridged.items };
    const count = erc.esd.netlist.writeSubnets(gpa, &body.writer, design, &intent, process, t, naming, &refusal) catch |e| switch (e) {
        error.Refused => {
            const at = refusal.at;
            return refuse(gpa, why, "--esd-netlist: esd_path {s}, the pin at ({d}, {d}) dbu: {s}", .{ loaded.strings.resolve(refusal.rule), at.x, at.y, switch (refusal.why) {
                .unbuildable => "its network cannot be built (a conductor with no sheet resistance, or a piece no pin reaches)",
                .name_clash => "two of its nets carry one name, so a node would join them",
            } });
        },
        else => |x| return x,
    };
    if (count == 0) return refuse(gpa, why, "--esd-netlist: no pin of the esd_path rows reaches a supply through their clamps", .{});
    try w.print("* {s} esd sub-network: {s}, deck {s}\n", .{ head.tool_version, head.layout_path, head.deck_path });
    if (head.timestamp) |stamp| try w.print("* written: {s}\n", .{stamp});
    try w.writeAll("* one .subckt per esd_path pin and supply: the interconnect's extracted resistors (ohm) and each clamp's device card on its nodes;\n");
    try w.writeAll("* ports: the pin, the supply, then any clamp terminal off the path. Include the device models and drive the pin against the supply.\n");
    try w.writeAll("* sizes in units of ");
    try float.debug(w, unit_nm / 1e9);
    try w.writeAll(" m: a bench's .option scale must say the same\n");
    try w.writeAll(body.written());
    assert(count > 0);
}

// ---- private ----

fn refuse(gpa: Allocator, why: *[]const u8, comptime fmt: []const u8, args: anytype) Error {
    why.* = try std.fmt.allocPrint(gpa, fmt, args);
    return error.Refused;
}
