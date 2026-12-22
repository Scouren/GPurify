//! The command line's one table: every command and every option GPurify
//! takes, which commands take each option, and the line of help that says
//! it. The parser (args.zig) reads it for the spelling, the value and
//! whether an option repeats, and refuses an option for a command the table
//! does not give it to; the help (help.zig) prints it; a test holds
//! docs/src/reference/cli.md's option list to it, name for name.
//!
//! Contents:
//! - `pub const Command = enum`, `pub const Commands = std.EnumSet(Command)`
//! - `pub const About = struct { usage, about }`, `pub const commands: std.enums.EnumArray(Command, About)`
//! - `pub const Flag = enum`, `pub const Repeat = enum { once, many }`
//! - `pub const Row = struct { value, repeat, takes, help }`, `pub const rows: std.enums.EnumArray(Flag, Row)`
//! - `pub fn spelling(flag: Flag) []const u8`
//! - `pub fn flagOf(name: []const u8) ?Flag`
//! - `pub fn conventional(arena: Allocator, argv: []const []const u8, message: *[]const u8) error{ Usage, OutOfMemory }![]const []const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

/// Every command, in the order help lists them.
pub const Command = enum { drc, erc, lvs, pex, all, lib, xor, fill, enhance, system, compare, deck, characterise, serve };

/// A set of commands: the ones an option is given to.
pub const Commands = std.EnumSet(Command);

/// A command's synopsis (after `gpurify `) and one sentence of what it does.
pub const About = struct { usage: []const u8, about: []const u8 };

pub const commands: std.enums.EnumArray(Command, About) = .init(.{
    .drc = .{ .usage = "drc <layout> --deck <deck> [options]", .about = "Checks the deck's design rules." },
    .erc = .{ .usage = "erc <layout> --deck <deck> [options]", .about = "Checks the deck's electrical rules." },
    .lvs = .{ .usage = "lvs <layout> --deck <deck> --reference <netlist> [options]", .about = "Checks the layout's connectivity and compares it with the reference netlist." },
    .pex = .{ .usage = "pex <layout> --deck <deck> [options]", .about = "Extracts parasitic resistance, capacitance and, for field-solved nets, inductance." },
    .all = .{ .usage = "all <layout> --deck <deck> [options]", .about = "Runs DRC, ERC, LVS and PEX. A check whose input is missing is skipped, which fails the run." },
    .lib = .{ .usage = "lib <layout> --deck <deck> --spec <spec.json> --output-dir <dir> [options]", .about = "Writes a macro's Liberty files under --output-dir, as its spec asks. Runs no check." },
    .xor = .{ .usage = "xor <layout> <other> --deck <deck> [options]", .about = "Reports every region where a drawn layer of the two layouts differs." },
    .fill = .{ .usage = "fill <layout> <output.gds|output.oas> --deck <deck> [options]", .about = "Writes the layout with density fill from the deck's fill lines, then runs DRC on the file it wrote." },
    .enhance = .{ .usage = "enhance <layout> <output.gds|output.oas> --deck <deck> [options]", .about = "Writes the layout with redundant vias and widened straps, then runs DRC on the file it wrote." },
    .system = .{ .usage = "system <system.json> --reference <netlist> [options]", .about = "Checks several dies, placed and bonded as the system file says, against one system netlist." },
    .compare = .{ .usage = "compare <reference> <candidate> [--spec <compare.json>]", .about = "Compares two parasitic netlists (SPEF or DSPF) net by net." },
    .deck = .{ .usage = "deck <deck> [--format json | --from <svrf|pvl|pxl|klayout-drc|klayout-lvs|magic> [--precision <units>] [--rd <name=value>]... [--assume-unread-unrelated] [--partial]]", .about = "Compiles a deck without a layout and writes it as JSON, or translates an SVRF, PVL or PXL deck, a KLayout DRC or LVS script or a Magic technology file into a GPurify deck." },
    .characterise = .{ .usage = "characterise <deck> [--threads <count>]", .about = "Writes the deck's pattern capacitance tables, solved by the field solver over its process stack, as deck lines to include." },
    .serve = .{ .usage = "serve --deck <deck> [--threads <count>]", .about = "Holds the deck and a layout resident, reads one JSON request a line on standard input (load, edit, check, results, net, save, shutdown) and answers each on standard output." },
});

/// Every option, in the order help lists them. `o` is spelled `-o`.
pub const Flag = enum {
    deck,
    reference,
    define,
    @"tie-low",
    @"tie-high",
    case,
    bus,
    intent,
    currents,
    power,
    @"esd-netlist",
    @"thermal-map",
    vcd,
    windows,
    @"dynamic-waves",
    @"noise-map",
    @"sim-models",
    quasistatic,
    @"random-walk",
    loop,
    @"return",
    frequency,
    sweep,
    ladder,
    touchstone,
    format,
    from,
    precision,
    @"assume-unread-unrelated",
    partial,
    rd,
    o,
    triplet,
    lef,
    spec,
    @"output-dir",
    top,
    cell,
    rule,
    @"skip-rule",
    recipe,
    @"early-rules",
    @"early-budget",
    area,
    @"short-net",
    @"short-ignore",
    @"short-cut",
    @"short-window",
    @"short-order",
    @"short-labels",
    backend,
    eco,
    threads,
    hierarchy,
    tile,
    checkpoint,
    @"resume",
    incremental,
    whatif,
    floorplan,
    @"write-waivers",
    rdb,
    @"rdb-format",
    heatmap,
    @"heatmap-window",
    @"dump-layers",
    @"lvs-report",
    early,
    l2n,
    lvsdb,
    xref,
    @"xref-net",
    @"xref-device",
    @"xref-shapes",
    help,
    version,
};

/// Whether an option may be given more than once. A `once` option given
/// twice is refused, never last-wins.
pub const Repeat = enum { once, many };

/// One option. `value` is the placeholder help prints for its value, null
/// for a switch, which takes none.
pub const Row = struct { value: ?[]const u8, repeat: Repeat = .once, takes: Commands, help: []const u8 };

pub const rows: std.enums.EnumArray(Flag, Row) = .init(.{
    .deck = .{ .value = "<file|name>", .takes = but(&.{ .system, .compare, .deck, .characterise }), .help = "The deck: a path, or a shipped deck: sky130, gf180mcu, ihp_sg13g2 or asap7 (also generic_finfet)." },
    .reference = .{ .value = "<netlist>", .repeat = .many, .takes = on(&.{ .erc, .lvs, .pex, .all, .lib, .system }), .help = "The reference netlist: SPICE, CDL or Spectre. Repeat it to add Verilog (.v) files for the top level. erc takes it only with --currents or --power." },
    .define = .{ .value = "<NAME[=VALUE]>", .repeat = .many, .takes = reading, .help = "Defines a Verilog macro before the reference is read. Repeat for more." },
    .@"tie-low" = .{ .value = "<net>", .takes = reading, .help = "The supply net a Verilog constant's 0 bits connect to." },
    .@"tie-high" = .{ .value = "<net>", .takes = reading, .help = "The supply net a Verilog constant's 1 bits connect to." },
    .case = .{ .value = "<sensitive|insensitive>", .takes = reading, .help = "Whether SPICE and CDL names compare without case. Default sensitive." },
    .bus = .{ .value = "<square|angle>", .takes = reading, .help = "How a Verilog bus bit is named: d[3] or d<3>. Default square." },
    .intent = .{ .value = "<file>", .takes = on(&.{ .erc, .all }), .help = "The design intent file: supply voltages and per-net limits." },
    .currents = .{ .value = "<file>", .takes = on(&.{ .erc, .all }), .help = "Simulated per-terminal currents for the electromigration and IR-drop rules. Needs --reference." },
    .power = .{ .value = "<file>", .takes = on(&.{ .erc, .all }), .help = "Per-instance power, a table of instance and power in W, as heat on the thermal_map rows' die. Needs --reference." },
    .@"esd-netlist" = .{ .value = "<file>", .takes = on(&.{ .erc, .all }), .help = "Also writes each esd_path pin's discharge network into each supply as a SPICE subcircuit, for a transient run. Needs --intent." },
    .@"thermal-map" = .{ .value = "<file>", .takes = on(&.{ .erc, .all }), .help = "Also writes the thermal_map row's converged die map, each cell's temperature and heat, as a plain grid file." },
    .vcd = .{ .value = "<file>", .takes = on(&.{ .erc, .all }), .help = "A value change dump (VCD text; FSDB is refused): each simulated instance switches at its signals' toggles in dynamic_ir_drop. Needs --currents." },
    .windows = .{ .value = "<file>", .takes = on(&.{ .erc, .all }), .help = "Timing windows, a table of instance (or glob), start and width: each instance switches once in its window in dynamic_ir_drop. Needs --currents." },
    .@"dynamic-waves" = .{ .value = "<file>", .takes = on(&.{ .erc, .all }), .help = "Also writes the RLC dynamic_ir_drop walk's drop at each supply net's worst node, step by step, as a plain table." },
    .@"noise-map" = .{ .value = "<file>", .takes = on(&.{ .erc, .all }), .help = "Also writes the substrate_noise rows' transfer impedances, victim noise and the die's noise map, as CSV." },
    .@"sim-models" = .{ .value = "<file>", .repeat = .many, .takes = on(&.{ .erc, .all }), .help = "A device model file the simulated rules' ngspice benches include. Repeat for more." },
    .quasistatic = .{ .value = "<net>", .repeat = .many, .takes = on(&.{.pex}), .help = "Field-solves this net's capacitance and inductance. Repeat for more nets." },
    .@"random-walk" = .{ .value = "<error>", .takes = on(&.{.pex}), .help = "Solves the --quasistatic nets' capacitance by random walk to this relative error, 0.0001 to 0.5." },
    .loop = .{ .value = "<net>", .repeat = .many, .takes = on(&.{.pex}), .help = "Solves this signal net's loop through the --return nets: its R and L at each --frequency. Repeat for more signals." },
    .@"return" = .{ .value = "<net>", .repeat = .many, .takes = on(&.{.pex}), .help = "A net the --loop current returns on, within 100 um of each signal end. Repeat for more." },
    .frequency = .{ .value = "<hz>", .repeat = .many, .takes = on(&.{.pex}), .help = "A frequency of the --loop solve, in Hz. Repeat for more; default 1 MHz." },
    .sweep = .{ .value = "<start:stop:per-decade>", .takes = on(&.{.pex}), .help = "--loop frequencies from start to stop Hz, log-spaced, this many a decade (1 to 100)." },
    .ladder = .{ .value = "<file>", .takes = on(&.{.pex}), .help = "Writes each --loop net's R(f) and L(f) as a passive SPICE subcircuit named after the net." },
    .touchstone = .{ .value = "<file>", .takes = on(&.{.pex}), .help = "Writes the --loop nets' S-parameters as Touchstone, one port per net, named in its comments." },
    .format = .{ .value = "<text|json|spef|dspf|spice>", .takes = but(&.{ .lib, .compare, .characterise, .serve }), .help = "What standard output carries. Default text; spef, dspf and spice for pex and all, spef and dspf for system; deck writes json only." },
    .from = .{ .value = "<svrf|pvl|pxl|klayout-drc|klayout-lvs|magic>", .takes = on(&.{.deck}), .help = "Reads the deck as Calibre SVRF, Pegasus PVL, IC Validator PXL, a KLayout DRC or LVS script or a Magic technology file and writes it as a GPurify deck. Standard error names each statement left out." },
    .precision = .{ .value = "<units>", .takes = on(&.{.deck}), .help = "With --from: database units per um, for a deck that states none." },
    .@"assume-unread-unrelated" = .{ .value = null, .takes = on(&.{.deck}), .help = "With --from svrf, pvl or pxl: takes an include or an encrypted block that cannot be read to set nothing the rest of the deck reads. The deck written says so. Without it, every statement such text may reach is left out." },
    .partial = .{ .value = null, .takes = on(&.{.deck}), .help = "With --from: writes the GPurify deck even when statements were left out, and exits 0." },
    .rd = .{ .value = "<name=value>", .repeat = .many, .takes = on(&.{.deck}), .help = "With --from klayout-drc or klayout-lvs: sets the script's global $name to the string value, as KLayout's -rd does. With --from magic: a bare NAME for the file's #ifdef, cifinput=<style> or variant=<drc variant>. Repeat for more." },
    .o = .{ .value = "<file>", .takes = on(&.{ .pex, .all }), .help = "With --format spef, dspf or spice, also writes each process corner, alone, to <file>.<corner>." },
    .triplet = .{ .value = "<min,typ,max>", .takes = on(&.{ .pex, .all }), .help = "With --format spef, writes these three corners' values (nominal names the nominal) as each min:typ:max triplet." },
    .lef = .{ .value = "<file>", .repeat = .many, .takes = on(&.{ .drc, .erc, .lvs, .pex, .all, .lib, .xor }), .help = "A LEF file a DEF layout reads, technology LEF first. For lib, the macro's LEF (one)." },
    .spec = .{ .value = "<file>", .takes = on(&.{ .lib, .compare }), .help = "lib: the macro spec. compare: the tolerance, {\"tolerance\": 5} in percent." },
    .@"output-dir" = .{ .value = "<dir>", .takes = on(&.{.lib}), .help = "Where lib writes its Liberty files." },
    .top = .{ .value = "<cell>", .takes = on(&.{ .drc, .erc, .lvs, .pex, .all, .lib, .xor, .fill, .enhance }), .help = "The top cell to check, one no other cell places. Needed when the layout has several." },
    .cell = .{ .value = "<cell>", .takes = selecting, .help = "Checks this cell, top or not, and what it places, as its own top." },
    .rule = .{ .value = "<name>", .repeat = .many, .takes = on(&.{ .drc, .erc, .all }), .help = "Runs this deck rule and no other one not named. Repeat for more." },
    .@"skip-rule" = .{ .value = "<name>", .repeat = .many, .takes = on(&.{ .drc, .erc, .all }), .help = "Does not run this deck rule. Repeat for more." },
    .recipe = .{ .value = "<name>", .takes = on(&.{ .drc, .erc, .all }), .help = "Runs the deck recipe of this name: its rules alone. --rule and --skip-rule narrow it." },
    .@"early-rules" = .{ .value = null, .takes = on(&.{.drc}), .help = "Runs only the rules classed local, which need no nets and read no whole layout; every other rule is listed not selected (early)." },
    .@"early-budget" = .{ .value = "<work>", .takes = on(&.{.drc}), .help = "With --early-rules: runs the local rules cheapest first while their work, 1 plus the shapes on their layers, sums to at most this." },
    .area = .{ .value = "<x0,y0,x1,y1>", .takes = on(&.{.drc}), .help = "Reports only the findings that touch this window, corners in um on the layout's grid." },
    .@"short-net" = .{ .value = "<net>", .repeat = .many, .takes = checking, .help = "Isolates only the shorts naming this net. Repeat for more." },
    .@"short-ignore" = .{ .value = "<layer>", .repeat = .many, .takes = checking, .help = "Leaves this layer's shapes out of short isolation. Repeat for more." },
    .@"short-cut" = .{ .value = "<layer>", .repeat = .many, .takes = checking, .help = "Cuts a short's routes only on this layer. Repeat for more." },
    .@"short-window" = .{ .value = "<x0,y0,x1,y1>", .takes = checking, .help = "Isolates shorts on the shapes that meet this window, corners in um." },
    .@"short-order" = .{ .value = "<names|supplies>", .takes = checking, .help = "supplies: the shorts naming a deck supply first, the rest held back. Default names." },
    .@"short-labels" = .{ .value = "<file>", .takes = checking, .help = "Temporary labels, NAME LAYER X Y in um, that seed short isolation alone." },
    .backend = .{ .value = "<auto|cpu|cuda|hip>", .takes = but(&.{ .compare, .deck, .characterise, .serve }), .help = "Where kernels run. Default auto: the first GPU that loads, else the CPU." },
    .eco = .{ .value = null, .takes = on(&.{.fill}), .help = "The layout holds the fill of an earlier run: keeps every square that may stay, takes out the rest and fills what is short." },
    .threads = .{ .value = "<count>", .takes = but(&.{ .compare, .deck }), .help = "CPU worker threads, 1 to 65535. Default one per CPU." },
    .hierarchy = .{ .value = "<flat|hierarchical|tiled>", .takes = on(&.{ .drc, .erc, .pex, .all }), .help = "How DRC, ERC and PEX run the deck. Default: the deck's hierarchy line for DRC and ERC, else flat; flat for PEX. ERC's hierarchical run checks its per-cell kinds once per cell; PEX's extracts each cell master once and writes a hierarchical netlist; tiled is DRC's alone. The report and the flat network are the same." },
    .tile = .{ .value = "<um>", .takes = on(&.{ .drc, .all }), .help = "Under --hierarchy tiled, the tile edge in um. Default chosen per rule from its shape count. The report is the same." },
    .checkpoint = .{ .value = "<dir>", .takes = checking, .help = "Writes each rule and stage to this directory as it finishes, for --resume after a kill. The directory must hold none." },
    .@"resume" = .{ .value = "<dir>", .takes = checking, .help = "Continues a --checkpoint run: its finished rules and stages are read, not run again. The report is the same." },
    .incremental = .{ .value = "<dir>", .takes = checking, .help = "Keeps the run's state in this directory: the next run over an edited layout re-checks only the DRC regions the edit reached. The report is the same." },
    .whatif = .{ .value = "<file>", .takes = on(&.{ .drc, .erc, .all }), .help = "Runs the checks again with this file's edits, a sheet, add or remove line each, and reports that run with each rule's findings before and after." },
    .floorplan = .{ .value = null, .takes = on(&.{ .erc, .all }), .help = "A floorplan-stage run: refuses each grid or ESD rule over a layer with no shapes, naming it, rather than reading it as clean." },
    .@"write-waivers" = .{ .value = "<file>", .takes = checking, .help = "Also writes a waiver file, a keyed waive line per finding, that waives every finding of this run when the deck includes it." },
    .rdb = .{ .value = "<file>", .takes = checking, .help = "Also writes every finding with its marker shape as a results database." },
    .@"rdb-format" = .{ .value = "<lyrdb|ascii>", .takes = checking, .help = "The --rdb file's format. Default lyrdb." },
    .heatmap = .{ .value = "<file>", .takes = checking, .help = "Also writes the number of violations per window over the die, as JSON." },
    .@"heatmap-window" = .{ .value = "<um>", .takes = checking, .help = "The --heatmap window's side in um. Default the die's longer side over 32." },
    .@"dump-layers" = .{ .value = "<file>", .takes = checking, .help = "Also writes the layout with every derived layer added, and its layer map at <file>.map." },
    .@"lvs-report" = .{ .value = "<file>", .takes = on(&.{ .lvs, .all }), .help = "Also writes the LVS report: settings, counts per model and reduction, discrepancies per cell. JSON for a .json file, else text." },
    .early = .{ .value = null, .takes = on(&.{ .lvs, .all }), .help = "Compares blocks by name and pins and the connections between them, leaving out devices, parameters and bulk. The verdict says early." },
    .l2n = .{ .value = "<file>", .takes = on(&.{ .lvs, .all }), .help = "Also writes the extracted layout netlist with its shapes as KLayout's L2N database." },
    .lvsdb = .{ .value = "<file>", .takes = on(&.{ .lvs, .all }), .help = "Also writes KLayout's LVS database: the layout, the reference and each net, pin and device pair with its status." },
    .xref = .{ .value = "<file>", .takes = on(&.{.lvs}), .help = "Answers from this .lvsdb alone, running nothing: the --xref-net, --xref-device and --xref-shapes questions." },
    .@"xref-net" = .{ .value = "<net>", .repeat = .many, .takes = on(&.{.lvs}), .help = "With --xref: what this layout net (a label, or $id) is in the schematic." },
    .@"xref-device" = .{ .value = "<name>", .repeat = .many, .takes = on(&.{.lvs}), .help = "With --xref: where this schematic device (X1.M0) is in the layout, as a box in um." },
    .@"xref-shapes" = .{ .value = "<net>", .repeat = .many, .takes = on(&.{.lvs}), .help = "With --xref: the layout shapes of this net, by layer, in um." },
    .help = .{ .value = null, .takes = .full, .help = "Prints this help and exits. Also -h." },
    .version = .{ .value = null, .takes = .empty, .help = "Prints the version and exits." },
});

/// The commands that check one layout and so write marker files.
const checking = on(&.{ .drc, .erc, .lvs, .pex, .all });

/// The commands that check one cell of one layout as its own top
/// (`--cell`); `--top` adds `fill` and `enhance`, which write into it.
const selecting = on(&.{ .drc, .erc, .lvs, .pex, .all, .lib, .xor });

/// The commands that read a reference netlist as a design (`--define` and
/// the other reading options).
const reading = on(&.{ .erc, .lvs, .pex, .all, .lib });

/// How `flag` is written on the command line.
pub fn spelling(flag: Flag) []const u8 {
    return switch (flag) {
        .o => "-o",
        inline else => |f| "--" ++ @tagName(f),
    };
}

/// The option `name` spells (`--deck`, `-o`, `-h` for `--help`), or null.
pub fn flagOf(name: []const u8) ?Flag {
    if (std.mem.eql(u8, name, "-h")) return .help;
    if (!std.mem.startsWith(u8, name, "-")) return null;
    const flag = std.meta.stringToEnum(Flag, std.mem.trimStart(u8, name, "-")) orelse return null;
    return if (std.mem.eql(u8, spelling(flag), name)) flag else null;
}

/// `argv` with each `--name=value` of a valued option split into `--name`
/// and `value`, for the commands that read their own few options
/// (`compare`, `deck`); nothing after `--` is touched. A single-valued
/// option given twice is refused (`message` names it), never last-wins.
pub fn conventional(arena: Allocator, argv: []const []const u8, message: *[]const u8) error{ Usage, OutOfMemory }![]const []const u8 {
    var out: std.ArrayList([]const u8) = try .initCapacity(arena, 2 * argv.len);
    var seen: std.EnumSet(Flag) = .empty;
    for (argv, 0..) |token, k| {
        if (std.mem.eql(u8, token, "--")) {
            out.appendSliceAssumeCapacity(argv[k..]);
            break;
        }
        const eq = if (std.mem.startsWith(u8, token, "--")) std.mem.indexOfScalar(u8, token, '=') else null;
        const name = token[0 .. eq orelse token.len];
        const flag = flagOf(name) orelse {
            out.appendAssumeCapacity(token);
            continue;
        };
        if (rows.get(flag).repeat == .once and seen.contains(flag)) {
            message.* = try std.fmt.allocPrint(arena, "{s} was given twice; it takes one value", .{name});
            return error.Usage;
        }
        seen.insert(flag);
        out.appendAssumeCapacity(name);
        if (eq) |e| out.appendAssumeCapacity(token[e + 1 ..]);
    }
    assert(out.items.len >= argv.len and out.items.len <= 2 * argv.len);
    return out.items;
}

// ---- private ----

fn on(comptime list: []const Command) Commands {
    var set: Commands = .empty;
    for (list) |c| set.insert(c);
    return set;
}

fn but(comptime list: []const Command) Commands {
    var set: Commands = .full;
    for (list) |c| set.remove(c);
    return set;
}

// ---- tests ----

test "every spelling reads back as its option, and no other spelling does" {
    // Oracle: law (round trip): flagOf(spelling(f)) == f for every option;
    // the near misses a reader could type (`--o`, `-deck`, `---deck`,
    // `--h`) name none.
    for (std.enums.values(Flag)) |f| try std.testing.expectEqual(f, flagOf(spelling(f)).?);
    try std.testing.expectEqual(Flag.help, flagOf("-h").?);
    for ([_][]const u8{ "--o", "-deck", "---deck", "--h", "deck", "-", "--" }) |name| try std.testing.expectEqual(null, flagOf(name));
}
