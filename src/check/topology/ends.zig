//! Which terminals of a two-ended device conduct. A resistor, a capacitor, a
//! diode and an inductor have two ends, and a PDK's resistor or capacitor a
//! third terminal, its body: the well or the substrate it stands on, whose
//! role is `bulk` and which joins no net to another. Whoever follows devices
//! from net to net asks here.
//!
//! Contents:
//! - `pub fn isEnd(kind: DeviceKind, role: TerminalRole) bool`, `pub fn isBody(kind: DeviceKind, role: TerminalRole) bool`
//! - `pub fn currentNets(devices: *const DeviceTable, device: DeviceId) []const NetId`,
//!   `pub fn conductsOn(devices: *const DeviceTable, device: DeviceId, net: NetId) bool`
//! - `pub fn resistorEnds(devices: *const DeviceTable, device: DeviceId) ?[2]NetId`,
//!   `pub fn acrossResistor(devices: *const DeviceTable, device: DeviceId, end: NetId) ?NetId`

const std = @import("std");
const assert = std.debug.assert;
const DeviceKind = @import("ingest").deck.DeviceKind;
const device_ = @import("device.zig");
const DeviceId = device_.DeviceId;
const DeviceTable = device_.DeviceTable;
const TerminalRole = device_.TerminalRole;
const NetId = @import("net.zig").NetId;

/// The terminal is one of a two-ended device's ends. False for its body and
/// for every other kind.
pub fn isEnd(kind: DeviceKind, role: TerminalRole) bool {
    return isTwoEnded(kind) and role == .pin;
}

/// The terminal is a two-ended device's body, which carries no current
/// between nets. False for a MOS's bulk, which is no two-ended device's.
pub fn isBody(kind: DeviceKind, role: TerminalRole) bool {
    return isTwoEnded(kind) and role == .bulk;
}

/// The nets current enters or leaves a device by: every terminal's, without a
/// two-ended device's body.
pub fn currentNets(devices: *const DeviceTable, device: DeviceId) []const NetId {
    const t = devices.terminalsOf(device);
    if (!isTwoEnded(devices.kind.items[@backingInt(device)])) return t.nets;
    var n: usize = 0;
    while (n < t.roles.len and t.roles[n] == .pin) n += 1;
    // The body is the last terminal (`device.roleAt`).
    assert(n + 1 >= t.nets.len);
    return t.nets[0..n];
}

/// Current enters or leaves the device by `net`: false on its body's net
/// alone, where `DeviceTable.devicesOn` lists it too.
pub fn conductsOn(devices: *const DeviceTable, device: DeviceId, net: NetId) bool {
    return std.mem.indexOfScalar(NetId, currentNets(devices, device), net) != null;
}

/// The two nets a resistor conducts between. Null for any other kind.
pub fn resistorEnds(devices: *const DeviceTable, device: DeviceId) ?[2]NetId {
    if (devices.kind.items[@backingInt(device)] != .resistor) return null;
    const t = devices.terminalsOf(device);
    assert(t.nets.len >= 2);
    assert(isEnd(.resistor, t.roles[0]) and isEnd(.resistor, t.roles[1]));
    return t.nets[0..2].*;
}

/// The net a resistor joins to `end`; null when `end` is at neither end (its
/// body's, say) or the device is no resistor.
pub fn acrossResistor(devices: *const DeviceTable, device: DeviceId, end: NetId) ?NetId {
    const ends = resistorEnds(devices, device) orelse return null;
    return if (ends[0] == end) ends[1] else if (ends[1] == end) ends[0] else null;
}

// ---- private ----

fn isTwoEnded(kind: DeviceKind) bool {
    return switch (kind) {
        .resistor, .capacitor, .diode, .inductor => true,
        .mos, .bjt, .cell => false,
    };
}

// ---- tests ----

test "a body is no end, and a transistor's bulk is no body" {
    // Oracle: the definitions: the two ends are `pin`s, the third terminal
    // `bulk` (`device.roleAt`), and only two-ended kinds have either.
    for (std.enums.values(DeviceKind)) |kind| {
        const two = kind == .resistor or kind == .capacitor or kind == .diode or kind == .inductor;
        try std.testing.expectEqual(two, isEnd(kind, .{ .pin = 1 }));
        try std.testing.expect(!isEnd(kind, .bulk));
        try std.testing.expectEqual(two, isBody(kind, .bulk));
        try std.testing.expect(!isBody(kind, .{ .pin = 0 }));
    }
}
