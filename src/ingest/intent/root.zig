//! Design intent: the per-chip inputs a PDK cannot supply. In: an intent
//! file, JSON (json.zig), IEEE 1801 UPF (upf/root.zig) or Si2 CPF
//! (cpf/root.zig), picked by extension. Out: one `DesignIntent` whose nets
//! are `StrId`s in the run's table. Each reader appends what its file
//! states to a `Builder` (build.zig), the one owner that validates and
//! writes the table, so the three spellings of one intent give one value.
//! Optional: rules needing an absent intent are reported as skipped, never
//! as clean. Net types and type sets cite US20100306720A1 [0198]-[0246];
//! power states, power domains, switches and the isolation and retention
//! strategies IEEE 1801-2015 clause 6 and Calibre PERC's vectored inputs.
//! Ported from crates/ingest/src/intent.rs; the power-intent tables are new.
//!
//! Contents:
//! - `pub const Error`, `pub const Diagnostic`, `Diagnostic.text(d: *const Diagnostic) []const u8`,
//!   `Diagnostic.set(d: *Diagnostic, comptime fmt: []const u8, args: anytype) void`
//! - `pub const DomainId`, `pub const PowerDomainId`, `pub const SupplyRole`, `pub const Millivolts`, `pub const Kelvin`
//! - `pub const DesignIntent`,
//!   `DesignIntent.supplyRole(i: *const DesignIntent, net: StrId) ?Supply`,
//!   `DesignIntent.limits(i: *const DesignIntent, net: StrId) NetLimits`,
//!   `DesignIntent.domainVoltage(i: *const DesignIntent, domain: DomainId) Millivolts`,
//!   `DesignIntent.feedsOf(i: *const DesignIntent, net: StrId) [2]u32`,
//!   `DesignIntent.isEmpty(i: *const DesignIntent) bool`
//! - `pub const Feed`, `pub const Supply`, `pub const NetType`, `pub const NetTypeBy`, `pub const TypeSet`,
//!   `pub const PowerState`, `pub const NetLimits`, `pub const Switching`
//! - `pub const PowerDomain`, `pub const PowerSwitch`, `pub const Isolation`, `pub const Retention`,
//!   `pub const CellRole`, `pub const CellModels`
//! - `pub const max_net_types`, `pub const max_domains`
//! - `pub const Format`, `pub fn formatOf(path: []const u8) Format`
//! - `pub const Files`, `Files.read(f: Files, arena: Allocator, sub_path: []const u8, diag: *Diagnostic) Error![]const u8`
//! - `pub const Builder` (build.zig): the intent table's one writer
//! - `pub const parseIntent` (json.zig): the JSON reader on bytes
//! - `pub fn readIntent(arena: Allocator, gpa: Allocator, io: std.Io, dir: std.Io.Dir, sub_path: []const u8, strings: *StrTable, diag: *Diagnostic) Error!DesignIntent`

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const StrTable = geom.StrTable;
const StrId = geom.StrId;
const json = @import("json.zig");
const upf = @import("../upf/root.zig");
const cpf = @import("../cpf/root.zig");
/// The intent table's one writer (build.zig).
pub const Builder = @import("build.zig").Builder;
/// The JSON reader on bytes (json.zig).
pub const parseIntent = json.parseIntent;

/// Why an intent file was rejected; `Diagnostic.text` says it in words.
pub const Error = error{
    /// Not JSON of the schema (an unknown key, a wrong type, a repeated key),
    /// more than 64 domains, a domain voltage that is not finite, a supply
    /// naming an undeclared domain, two `limits` entries for one net, a
    /// temperature that is not finite or not above absolute zero, a
    /// supply's feed with an empty or repeated name, a position or voltage
    /// that is not finite, or a negative or non-finite resistance, a
    /// `dynamic` entry that cannot be simulated (no `budget_current_ua`
    /// beside it, a toggle rate above 1, a rise longer than the period, a
    /// negative decap), a power state repeating a name, turning off a net no
    /// supply declares or pinning an input twice or to a voltage that is not
    /// finite, a net type stating both or neither of `nets` and `models`, an
    /// unknown pin or no model, a type set naming no declared type or earlier
    /// set or reusing a name, or more than `max_net_types` types and sets; a
    /// power domain, switch or strategy repeating a name or naming a supply
    /// of the wrong role, no supply, or an undeclared power domain. For UPF
    /// and CPF: text that is not Tcl the readers can split (an unbalanced
    /// brace or quote), an option without its value, a reference to an
    /// object the file never declared, or two facts that contradict.
    Malformed,
    /// A net listed more than once in `supplies`, in one domain or two.
    DomainConflict,
    /// A declared domain that no supply net belongs to.
    DomainWithoutSupply,
    /// A stated limit of a net is zero, negative, NaN or infinite.
    BadLimit,
    /// A UPF or CPF command, option or form the reader does not lower,
    /// named with its code and line: skipping it could read as "nothing
    /// required" (a skipped `set_isolation` as no isolation).
    Refused,
    /// The intent file, or a file it loads, could not be read.
    Io,
    OutOfMemory,
};

/// The refusal in words, as the Rust tool's `IntentError` displayed it;
/// a UPF or CPF refusal leads with its file, line and code.
pub const Diagnostic = struct {
    buf: [512]u8 = undefined,
    len: usize = 0,
    /// A UPF or CPF diagnostic's number (`tcl.Code`), 0 for any other.
    code: u16 = 0,

    pub fn text(d: *const Diagnostic) []const u8 {
        return d.buf[0..d.len];
    }

    /// Replaces the text and clears the code; one longer than the buffer
    /// is cut at 512 bytes.
    pub fn set(d: *Diagnostic, comptime fmt: []const u8, args: anytype) void {
        d.code = 0;
        d.len = if (std.fmt.bufPrint(&d.buf, fmt, args)) |t| t.len else |_| d.buf.len;
    }
};

/// A named voltage domain: its position among the file's domain names in
/// ascending byte order, from 0, below `max_domains`.
pub const DomainId = enum(u32) { _ };

/// A power domain (IEEE 1801 `create_power_domain`): its row in
/// `DesignIntent.power_domains`, ascending by name.
pub const PowerDomainId = enum(u32) { _ };

/// Which side of a supply pair a net is.
pub const SupplyRole = enum(u8) {
    /// Sits at its domain's voltage.
    power,
    /// Sits at 0 V; its drop is how far it rises.
    ground,
};

pub const Millivolts = geom.Qty(.voltage, .milli);
pub const Kelvin = geom.Qty(.temperature, .base);

/// A declared supply's domain and role.
pub const Supply = struct { domain: DomainId, role: SupplyRole };

/// One pad or bump feeding a supply (catalog ERC-E8): where it lands on the
/// layout and the source behind it. Its point taps the supply's conducting
/// shape that contains it, the highest layer first. Only JSON states feeds:
/// UPF and CPF place nothing on the layout.
pub const Feed = struct {
    /// Unique among its supply's feeds.
    name: StrId,
    /// Layout coordinates, µm.
    x_um: f64,
    y_um: f64,
    /// The series resistance between the ideal source and the layout (a
    /// bump, a package lead), Ω, at least 0; 0 is an ideal source on the
    /// layout.
    resistance_ohm: f64 = 0.0,
    /// The source's voltage; null holds it at the supply's own voltage.
    voltage: ?Millivolts = null,
    /// The most current the feed may carry, µA, either way; null is not
    /// checked.
    max_current_ua: ?f64 = null,
};

/// The most domains: a domain is one bit of a `u64` in ERC's voltage
/// propagation. ponytail: widen the mask past 64 when a design needs it.
pub const max_domains = 64;

/// The most net types and type sets one design may declare together: the
/// patent's "at most 64 unique net types" ([0200]), one bit each.
pub const max_net_types = 64;

/// Everything the design's owner must state that the process does not. Its
/// slices live in the `arena` the reader was given.
pub const DesignIntent = struct {
    /// Nominal supply voltage, indexed by `DomainId`.
    domain_voltage: []const Millivolts = &.{},
    /// Declared supply nets, strictly ascending by id, and each one's supply.
    supply_net: []const StrId = &.{},
    supply: []const Supply = &.{},
    /// The supplies' feeds (pads or bumps), grouped by supply in
    /// `supply_net` order, each supply's in file order: `feed_net[k]` is
    /// the supply `feed[k]` feeds. Empty for a supply fed at its default
    /// point.
    feed_net: []const StrId = &.{},
    feed: []const Feed = &.{},
    /// Nets with limits, strictly ascending, and their limits. Sparse.
    limit_net: []const StrId = &.{},
    limit: []const NetLimits = &.{},
    /// The junction temperature the chip runs at (`temperature_c`).
    temperature: ?Kelvin = null,
    /// Declared power states, net types and type sets, in file order.
    states: []const PowerState = &.{},
    net_types: []const NetType = &.{},
    type_sets: []const TypeSet = &.{},
    /// Power domains, ascending by name bytes; `PowerDomainId` indexes it.
    power_domains: []const PowerDomain = &.{},
    /// Power switches, ascending by name bytes.
    switches: []const PowerSwitch = &.{},
    /// Isolation and retention strategies, ascending by domain then name.
    isolation: []const Isolation = &.{},
    retention: []const Retention = &.{},
    /// The device-model globs of each kind of power-management cell.
    cells: CellModels = .initFill(&.{}),

    /// Whether a net is a declared supply, and in which domain and role.
    pub fn supplyRole(i: *const DesignIntent, net: StrId) ?Supply {
        const row = find(i.supply_net, net) orelse return null;
        return i.supply[row];
    }

    /// The limits declared for a net; all null (unchecked) when undeclared.
    pub fn limits(i: *const DesignIntent, net: StrId) NetLimits {
        const row = find(i.limit_net, net) orelse return .{};
        return i.limit[row];
    }

    /// A domain's nominal voltage, as the file states it (any finite value).
    pub fn domainVoltage(i: *const DesignIntent, domain: DomainId) Millivolts {
        return i.domain_voltage[@backingInt(domain)];
    }

    /// The rows of `feed` that feed supply `net`, `[from, to)`; empty for a
    /// net with no feeds or no supply.
    pub fn feedsOf(i: *const DesignIntent, net: StrId) [2]u32 {
        std.debug.assert(i.feed_net.len == i.feed.len);
        const from = std.sort.lowerBound(StrId, i.feed_net, net, orderId);
        const to = std.sort.upperBound(StrId, i.feed_net, net, orderId);
        std.debug.assert(from <= to);
        return .{ @intCast(from), @intCast(to) };
    }

    /// True when nothing was declared, so every intent-dependent rule reports
    /// skipped, not clean.
    pub fn isEmpty(i: *const DesignIntent) bool {
        var no_cells = true;
        for (i.cells.values) |models| no_cells = no_cells and models.len == 0;
        return i.domain_voltage.len == 0 and i.supply_net.len == 0 and i.limit_net.len == 0 and
            i.states.len == 0 and i.net_types.len == 0 and i.power_domains.len == 0 and
            i.switches.len == 0 and i.isolation.len == 0 and i.retention.len == 0 and no_cells;
    }
};

/// A net type a design assigns, by net name (the patent's `perc::commanda`,
/// [0198]-[0214]) or by the devices on a net (`perc::commanda+`,
/// [0215]-[0239]). A net can have several; a declared supply carries one
/// only through `lvsPower` or `lvsGround` ([0207]).
pub const NetType = struct { name: StrId, by: NetTypeBy };

/// How a `NetType` picks its nets.
pub const NetTypeBy = union(enum) {
    /// Net names, each matched whole against a net's layout label, `?`
    /// matching zero or more characters ([0201]). `lvsPower` and `lvsGround`
    /// are the declared power and ground supplies, `lvsOutline` every
    /// labelled net ([0209]-[0211]).
    names: []const []const u8,
    /// The nets on the `pins` of every device of the `models` (with
    /// `negate`, of every model but those), every pin when `pins` is empty
    /// ([0216], [0230]). Pins: `g s d b` (MOS), `c b e` (bipolar), `pos neg`.
    devices: struct { models: []const StrId, negate: bool, pins: []const []const u8 },
};

/// A type set: the logical OR of its types, which may name earlier sets
/// (US20100306720A1 [0240]-[0246]).
pub const TypeSet = struct { name: StrId, types: []const StrId };

/// One power state: the supplies switched off and the inputs held at a
/// voltage while it lasts. Every supply not in `off` stays on.
pub const PowerState = struct {
    name: StrId,
    /// Declared supply nets switched off.
    off: []const StrId,
    /// Nets held at a voltage, each named once, and the voltages.
    input_net: []const StrId,
    input_mv: []const Millivolts,
};

/// The limits a design states for one net. Null means *not checked*, never
/// *unlimited*. Keys: `max_drop_mv`, `max_drop_fraction`,
/// `max_overvoltage_mv`, `budget_current_ua`, `dynamic` (only beside a
/// budget), `rms_current_ua`, `peak_current_ua`, `frequency_mhz`.
pub const NetLimits = struct {
    max_drop: ?Millivolts = null,
    max_drop_fraction: ?f64 = null,
    max_overvoltage: ?Millivolts = null,
    budget_current_ua: ?f64 = null,
    dynamic: ?Switching = null,
    rms_current_ua: ?f64 = null,
    peak_current_ua: ?f64 = null,
    frequency_mhz: ?f64 = null,
};

/// One net's worst switching cycle, for vectorless dynamic IR drop.
pub const Switching = struct {
    /// The dynamic drop permitted at any node of the net (`max_drop_mv`).
    max_drop: Millivolts,
    /// The fraction of cycles in which a load switches, `0 < α <= 1`.
    toggle_rate: f64,
    clock_period_ps: f64,
    /// The current pulse's base, at most the period.
    rise_time_ps: f64,
    /// Decoupling capacitance, zero when left out.
    decap_pf: f64,
};

/// A power domain (IEEE 1801 `create_power_domain`, CPF
/// `create_power_domain`): its primary supplies and its members.
pub const PowerDomain = struct {
    name: StrId,
    /// The primary power net, a declared `power` supply; null when unstated.
    power: ?StrId,
    /// The primary ground net, a declared `ground` supply; null when unstated.
    ground: ?StrId,
    /// Globs (`*`, `?`) over device models naming the domain's members,
    /// ascending and unique; empty when the file names none (UPF
    /// `-include_scope`, CPF `-default`), so no device is a member.
    elements: []const []const u8,
};

/// A power switch (IEEE 1801 `create_power_switch`, CPF
/// `create_power_switch_rule`): `output` is the virtual (switched) net it
/// drives from the real `input`; both are declared supplies of one role.
pub const PowerSwitch = struct {
    name: StrId,
    input: StrId,
    output: StrId,
    /// The control nets, as stated.
    control: []const StrId,
};

/// An isolation strategy (IEEE 1801 `set_isolation`, CPF
/// `create_isolation_rule`) on the outputs of `domain`.
pub const Isolation = struct {
    name: StrId,
    domain: PowerDomainId,
    /// The isolation supply's power net, a declared `power` supply.
    supply: StrId,
    /// The isolation enable; null when the file states none.
    enable: ?StrId,
};

/// A retention strategy (IEEE 1801 `set_retention`, CPF
/// `create_state_retention_rule`) on the registers of `domain`.
pub const Retention = struct {
    name: StrId,
    domain: PowerDomainId,
    /// The retention supply's power net, a declared `power` supply.
    supply: StrId,
    /// The save and restore controls; null when the file states none.
    save: ?StrId,
    restore: ?StrId,
};

/// The kinds of power-management cell the intent can name.
pub const CellRole = enum(u8) { isolation, retention, level_shifter, always_on, power_switch };

/// Per role, the device-model globs of its cells, ascending and unique.
pub const CellModels = std.EnumArray(CellRole, []const []const u8);

/// Which reader an intent file goes to.
pub const Format = enum { json, upf, cpf };

/// Where a reader finds the files it is pointed at; `null` fields read
/// nothing (a reader on bytes refuses `load_upf` and `include`).
pub const Files = struct {
    io: ?std.Io = null,
    dir: ?std.Io.Dir = null,

    /// The bytes of `sub_path`, into `arena`; `error.Io` naming it when it
    /// cannot be read or there is no file system.
    pub fn read(f: Files, arena: Allocator, sub_path: []const u8, diag: *Diagnostic) Error![]const u8 {
        const io = f.io orelse return noFile(diag, sub_path);
        const dir = f.dir orelse return noFile(diag, sub_path);
        return dir.readFileAlloc(io, sub_path, arena, .unlimited) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            diag.set("io: {s}: {s}", .{ sub_path, @errorName(err) });
            return error.Io;
        };
    }
};

/// The reader of a path: `.upf` and `.cpf` (any letter case) by their
/// extension, everything else JSON, as every intent file was before UPF.
pub fn formatOf(path: []const u8) Format {
    const ext = std.fs.path.extension(path);
    if (std.ascii.eqlIgnoreCase(ext, ".upf")) return .upf;
    if (std.ascii.eqlIgnoreCase(ext, ".cpf")) return .cpf;
    return .json;
}

/// Reads `sub_path` under `dir` with the reader `formatOf` picks. A UPF
/// `load_upf` or CPF `include` reads its file under `dir` too. `error.Io`
/// names the path when one cannot be read; every other error is the
/// reader's, `diag` saying why.
pub fn readIntent(arena: Allocator, gpa: Allocator, io: std.Io, dir: std.Io.Dir, sub_path: []const u8, strings: *StrTable, diag: *Diagnostic) Error!DesignIntent {
    const files: Files = .{ .io = io, .dir = dir };
    return switch (formatOf(sub_path)) {
        .json => json.parseIntent(arena, gpa, try files.read(arena, sub_path, diag), strings, diag),
        .upf => upf.readUpf(arena, gpa, files, sub_path, strings, diag),
        .cpf => cpf.readCpf(arena, gpa, files, sub_path, strings, diag),
    };
}

// ---- private ----

/// The row of `id` in the strictly ascending `ids`.
fn find(ids: []const StrId, id: StrId) ?usize {
    return std.sort.binarySearch(StrId, ids, id, orderId);
}

fn orderId(a: StrId, b: StrId) std.math.Order {
    return std.math.order(@backingInt(a), @backingInt(b));
}

fn noFile(diag: *Diagnostic, sub_path: []const u8) Error {
    diag.set("io: {s}: no file system to read it from", .{sub_path});
    return error.Io;
}

// ---- tests ----

test "the format follows the extension, JSON otherwise" {
    // Oracle: construct-from-answer, the dispatch rule in readIntent's doc.
    try std.testing.expectEqual(Format.upf, formatOf("a/b/power.upf"));
    try std.testing.expectEqual(Format.upf, formatOf("POWER.UPF"));
    try std.testing.expectEqual(Format.cpf, formatOf("top.cpf"));
    try std.testing.expectEqual(Format.json, formatOf("intent.json"));
    try std.testing.expectEqual(Format.json, formatOf("intent"));
    try std.testing.expectEqual(Format.json, formatOf("x.upf.json"));
}
