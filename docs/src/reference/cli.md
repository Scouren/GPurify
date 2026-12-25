# Command line

Every GPurify command, its arguments and options, their defaults, and the exit codes.

## Synopsis

```text
gpurify <drc|erc|lvs|pex|all> <layout> --deck <deck> [options]
gpurify lib <layout> --deck <deck> --spec <spec.json> --output-dir <dir> [options]
gpurify xor <layout> <other> --deck <deck> [options]
gpurify <fill|enhance> <layout> <output.gds|output.oas> --deck <deck> [options]
gpurify system <system.json> --reference <netlist> [options]
gpurify compare <reference> <candidate> [--spec <compare.json>]
gpurify deck <deck> [--format json | --from <svrf|pvl|pxl|klayout-drc|klayout-lvs|magic> [--precision <units>] [--rd <name=value>]... [--assume-unread-unrelated] [--partial]]
gpurify characterise <deck> [--threads <count>]
gpurify serve --deck <deck> [--threads <count>]
gpurify --help | gpurify <command> --help | gpurify --version
```

The command comes first. Options and file arguments follow in any order. [Option
syntax](#option-syntax) says how an option takes its value.

## Commands

| Command | Arguments | What it does |
|---|---|---|
| `drc` | `<layout>` | Checks the deck's design rules. |
| `erc` | `<layout>`, or none with `--reference` | Checks the deck's electrical rules; on a netlist alone, the rules that need no layout ([ERC-H6](erc/perc.md#erc-h6-netlist-only-pre-layout-erc)). |
| `lvs` | `<layout>` | Checks the layout's connectivity and compares it with the reference netlist. Requires `--reference`. |
| `pex` | `<layout>` | Extracts parasitic resistance, capacitance and, for field-solved nets, inductance. |
| `all` | `<layout>` | Runs DRC, ERC, LVS and PEX. A check whose input is missing is skipped, which fails the run. |
| `lib` | `<layout>` | Writes a macro's Liberty files under `--output-dir`, as its spec asks. Runs no check. |
| `xor` | `<layout> <other>` | Reports every region where a drawn layer of the two layouts differs. |
| `fill` | `<layout> <output.gds\|output.oas>` | Writes the layout with density fill from the deck's `fill` lines, then runs DRC on the file it wrote. |
| `enhance` | `<layout> <output.gds\|output.oas>` | Writes the layout with redundant vias and widened straps, then runs DRC on the file it wrote. |
| `system` | `<system.json>` | Checks several dies, placed and bonded as the system file says, against one system netlist. |
| `compare` | `<reference> <candidate>` | Compares two parasitic netlists (SPEF or DSPF) net by net. |
| `deck` | `<deck>` | Compiles a deck without a layout and writes it as JSON: layers, rules, connectivity, devices, LVS and PEX settings, and each layer's worked-out limits. [Dump a deck as JSON](../how-to/dump-a-deck.md) reads one. With `--from`, translates a Calibre SVRF, Pegasus PVL or IC Validator PXL deck, a KLayout DRC or LVS script or a Magic technology file into a GPurify deck instead ([Foreign decks](deck/svrf.md), [KLayout scripts](deck/klayout.md), [Magic technology files](deck/magic.md)). |
| `characterise` | `<deck>` | Solves the deck's process stack with the boundary-element field solver over canonical patterns (isolated line, line beside line, line over and under a plane, crossing lines) and writes the area, fringe and coupling tables as deck lines with their provenance, to include from the deck. The deck's layers, widths and spacings choose the patterns. See [Pattern capacitance](deck/extraction.md#pattern-capacitance). |
| `serve` | none | Holds the deck and one layout in memory and answers one JSON request per line on standard input (load, edit, check, results, net, save, shutdown) with one JSON line on standard output. Each check answers what `drc` or `erc --format json` answers for the same layout state, re-checking only the regions an edit reaches. Takes only `--deck` and `--threads`. See [Resident process](serve.md). |

A layout is a GDSII or OASIS file, plain or gzip-compressed, or a DEF file when its name ends in
`.def`. GDSII and OASIS are told apart by their first bytes, never by the file name. `fill`,
`enhance` and `lib` take GDSII or OASIS only. `fill` and `enhance` write OASIS when the output
name ends in `.oas` or `.oasis` (any case), and GDSII otherwise; an OASIS layout is written as
OASIS, so its output must be named `*.oas`.

## Options

| Option | Value | Default | Commands | Meaning |
|---|---|---|---|---|
| `--deck` | file or shipped name | None, required | every command but `system`, `compare`, `deck` and `characterise` | The deck: a path, or `sky130`, `gf180mcu`, `ihp_sg13g2` or `asap7` (also `generic_finfet`). A shipped name wins over a file of that name. |
| `--reference` | file | None | `lvs` (required), `pex`, `all`, `lib`, `system` (exactly one), `erc` (with `--currents` or `--power`, or with no layout to check the netlist alone) | The reference netlist: SPICE, CDL or Spectre. Repeat it to give Verilog files (`.v`) for the top level beside one SPICE or Spectre cell library. |
| `--define` | `NAME` or `NAME=VALUE` | None | any command given `--reference`, but `system` | Defines a Verilog macro before the reference is read, so `` `ifdef USE_POWER_PINS `` selects the powered ports. Repeat for more. See [Netlists](lvs/netlists.md#reading-options). |
| `--tie-low`, `--tie-high` | net name | None | as `--define` | The supply net a Verilog constant's 0 bits (`1'b0`) or 1 bits connect to. A constant whose bit has no tie net is refused. |
| `--case` | `sensitive`, `insensitive` | `sensitive` | as `--define` | Whether SPICE and CDL names are compared without case, as SPICE reads them. The layout's labels and the deck's net names follow it: [Names without case](lvs/netlists.md#names-without-case). |
| `--bus` | `square`, `angle` | `square` | as `--define` | How a Verilog bus bit is named: `d[3]` or `d<3>`, to meet the cell library's pins. |
| `--intent` | file | None | `erc`, `all` | The design intent file: supply voltages and per-net limits. Without it, the rules that need it are skipped. |
| `--currents` | file | None | `erc`, `all` | Simulated per-terminal currents (`espice-emir/1`, or a plain table) for the electromigration and IR-drop rules. Requires `--reference`. |
| `--power` | file | None | `erc`, `all` | Per-instance power as heat on the die's thermal map (`thermal_map`, ERC-E15): the plain table `--currents` reads, with columns `instance` and `power` (W). Each instance is placed through LVS and its watts split over the layout devices it pairs with. Requires `--reference`; refused, naming the instance, for one the layout lacks. See [electromigration](erc/electromigration.md#erc-e15-chip-thermal-map-and-electro-thermal-co-solve). |
| `--esd-netlist` | file | None | `erc`, `all`, with `--intent` | Also writes the ESD sub-network as SPICE: one subcircuit per `esd_path` pin and supply its clamps reach, the extracted interconnect resistors and the clamps' device cards, ports the pin, the supply and any clamp terminal off the path. A bench includes the device models and drives the first port against the second for a transient run. Refused, naming why, when the deck has no `esd_path` rule or no pin reaches a supply. See [ESD](erc/esd.md#erc-c15-esd-sub-network-netlist). |
| `--thermal-map` | file | None | `erc`, `all` | Also writes the converged `thermal_map` row's die map as a plain grid file: the cell size, origin and stack, then each cell's temperature (K) and heat (W). Refused when no `thermal_map` row converged. See [electromigration](erc/electromigration.md#erc-e15-chip-thermal-map-and-electro-thermal-co-solve). |
| `--vcd` | file | None | `erc`, `all` | A value change dump (IEEE 1364 text VCD) timing the loads of `dynamic_ir_drop` (ERC-E11): each instance of `--currents` named by a scope switches at its signals' toggles. An FSDB is refused (E4001); a scope naming no instance of `--currents` refuses the stage (E4007). Requires `--currents`. See [electromigration](erc/electromigration.md#erc-e11-dynamic-vectorless-ir-drop). |
| `--windows` | file | None | `erc`, `all` | A timing-window table (`<instance or glob> <start> <width>`, ps or ns) for `dynamic_ir_drop`: each instance switches once in its window. A row naming no instance of `--currents` refuses the stage (E4008). Requires `--currents`. |
| `--dynamic-waves` | file | None | `erc`, `all` | Also writes the RLC `dynamic_ir_drop` walk's drop at each supply net's worst node, step by step, as a plain table. Refused when no row walked an RLC circuit. |
| `--noise-map` | file | None | `erc`, `all` | Also writes the `substrate_noise` rows' transfer impedances, victim noise and the die's noise map as CSV ([ERC-E17](erc/electromigration.md#erc-e17-substrate-noise-analysis-and-noise-maps)). Refused when no row solved. |
| `--sim-models` | file | None | `erc`, `all` | A device model file every bench of the simulated rules (`sim_dc_path`, `sim_floating_gate`, `sim_operating`) includes. Repeat for more. The benches run `ngspice` from `PATH` in the working directory, so a relative path is read from there. See [Simulated checks](erc/perc.md#erc-h5-simulated-dynamic-checks). |
| `--quasistatic` | net name | None | `pex` | Field-solve this net's capacitance and inductance instead of using the closed-form estimate. Repeat for more nets. |
| `--random-walk` | relative error, 0.0001 to 0.5 | None | `pex`, with `--quasistatic` | Solve the `--quasistatic` nets' capacitance by floating random walk until every term's standard error is below this fraction, instead of by boundary elements. Refused if the walk budget runs out first. |
| `--loop` | net name | None | `pex` | Solve this signal net's loop inductance through the `--return` nets: its resistance and inductance at each `--frequency`, the skin effect included. Repeat for more signals; two or more are coupled ports. See [Loop inductance](pex/inductance.md#loop-inductance-from-the-command-line). |
| `--return` | net name | None | `pex` with `--loop` (required) | A net the `--loop` current returns on. Each signal end must have a return within 100 um. Repeat for more. |
| `--frequency` | frequency in Hz | 1 MHz | `pex` with `--loop` | A frequency of the loop solve. Repeat for more; with `--sweep`, the two lists merge. |
| `--sweep` | `start:stop:per-decade` | None | `pex` with `--loop` | Log-spaced frequencies from `start` to `stop` Hz, `per-decade` (1 to 100) to a decade, both ends included. |
| `--ladder` | file | None | `pex` with `--loop` | Writes each signal's R(f) and L(f) as a passive SPICE subcircuit named after the net, pins `a` and `b`. A fit past 1 % at a listed frequency is refused. Each process corner's goes to the same name with the corner before the extension. |
| `--touchstone` | file | None | `pex` with `--loop` | Writes the loops' S-parameters (Touchstone 1.1, 50 ohm), one port per signal net, each named in the file's comments. Each process corner's goes to the same name with the corner before the extension (`t.s2p`, `t.cworst.s2p`). |
| `--format` | `text`, `json`, `spef`, `dspf`, `spice`, `gpdb`, `rail` | `text` | see below | What standard output carries. |
| `--from` | `svrf`, `pvl`, `pxl`, `klayout-drc`, `klayout-lvs`, `magic` | None | `deck` | Reads the deck as Calibre SVRF, Pegasus PVL, IC Validator PXL, a KLayout DRC or LVS script or a Magic technology file and writes it as a GPurify deck on standard output. Standard error names each statement left out, `file:line: code: what`. See [Foreign decks](deck/svrf.md), [KLayout scripts](deck/klayout.md) and [Magic technology files](deck/magic.md). |
| `--precision` | whole number, 1 or more | the deck's own `PRECISION` or `input_scale` | `deck` with `--from` | Database units per um, for a deck that states none. The translated deck's grid is one such unit. |
| `--rd` | `name=value`, or a name for `magic`; repeatable | None | `deck` with `--from klayout-drc`, `klayout-lvs` or `magic` | For a KLayout script, sets the global `$name` to the string `value`, as KLayout's `-rd` does. For a Magic file, defines a name its `#ifdef` lines test, or chooses `cifinput=<style>` or `variant=<drc variant>`. |
| `--assume-unread-unrelated` | none | | `deck` with `--from svrf`, `pvl` or `pxl` | Takes an include or an encrypted block that cannot be read to set nothing the rest of the deck reads, and says so in the deck's first lines and on standard error (N3857). Without it, every statement such text may reach is left out (E3807). See [Text not read](deck/svrf.md#text-not-read). |
| `--partial` | none | | `deck` with `--from` | Writes the GPurify deck even when statements were left out, and exits 0. Without it, a statement refused, or a rule written that can report fewer places than its source (E3824), exits 1 with standard output empty. |
| `-o` | file | None | `pex` and `all` with `--format spef`, `dspf` or `spice` | Also writes each process corner, alone, to `<file>.<corner>`: one physical state per file. With `--hierarchy hierarchical`, also the flat netlist to `<file>.flat` and, for SPEF, each cell's document to `<file>.cell.<cell>`: a SPEF reader takes one document per file. |
| `--triplet` | `<min>,<typ>,<max>` | None | `pex` and `all` with `--format spef` | Writes these three corners' own values as each `min:typ:max` triplet (`nominal` names the nominal stack). Without it, a triplet is the envelope over every corner. |
| `--lef` | file | None | any command on a `.def` layout; `lib` (at most one) | A LEF file the DEF layout reads, technology LEF first, then cell LEFs. Repeat for more. For `lib`, the macro's LEF, whose pins are checked against the spec. |
| `--spec` | file | None | `lib` (required), `compare` | `lib`: the macro spec. `compare`: a JSON file stating the tolerance, `{"tolerance": 5}` in percent. |
| `--output-dir` | directory | None | `lib` (required) | Where `lib` writes its Liberty files. |
| `--top` | cell name | the layout's one top cell | `drc`, `erc`, `lvs`, `pex`, `all`, `lib`, `xor`, `fill`, `enhance` | The top cell to check, one no other cell places. Required when the layout has several. `fill` and `enhance` write their edit into it. See [Top cell](#top-cell). |
| `--cell` | cell name | None | `drc`, `erc`, `lvs`, `pex`, `all`, `lib`, `xor` | Checks this cell and what it places as its own top, whether or not another cell places it. Not with `--top`, nor with `--dump-layers`. |
| `--rule` | rule id | every rule | `drc`, `erc`, `all` | Runs this deck rule, and no rule not named. Repeat for more. See [Selecting rules](#selecting-rules). |
| `--skip-rule` | rule id | None | `drc`, `erc`, `all` | Does not run this deck rule. Repeat for more. |
| `--recipe` | recipe name | every rule | `drc`, `erc`, `all` | Runs the deck recipe of this name: its rules alone. `--rule` and `--skip-rule` narrow it. See [Recipes](deck/recipes.md). |
| `--early-rules` | None | every rule | `drc` | Runs only the selected rules classed local, which need no nets and read no whole layout; every other rule is listed `not selected (early)`. See [The early subset](#the-early-subset). |
| `--early-budget` | work units, a whole number | no bound | `drc`, with `--early-rules` | Runs the local rules cheapest first while their work sums to at most this; the rest are listed `not reached (budget)`. |
| `--area` | `x0,y0,x1,y1` in um | the whole layout | `drc` | Reports only the findings that touch this window. See [Selecting an area](#selecting-an-area). |
| `--short-net` | label text | every name | `drc`, `erc`, `lvs`, `pex`, `all` | Isolates only the shorts naming this net, and only its opens. Repeat for more. See [Short isolation](#short-isolation). |
| `--short-ignore` | deck layer name | None | as `--short-net` | Leaves this layer's shapes out of the short analysis. Repeat for more. |
| `--short-cut` | deck layer name | any layer but a global one | as `--short-net` | The cut may use only shapes on these layers. Repeat for more. |
| `--short-window` | `x0,y0,x1,y1` in um | the whole layout | as `--short-net` | The short analysis looks only at shapes meeting this box. |
| `--short-order` | `supplies`, `names` | `names` | as `--short-net` | `supplies`: the shorts naming a deck `lvs supply` net first; the others are counted, not analysed. |
| `--short-labels` | file | None | as `--short-net` | Temporary labels for this run's short analysis only. See [Short isolation](#short-isolation). |
| `--backend` | `auto`, `cpu`, `cuda`, `hip` | `auto` | every command but `compare`, `deck`, `characterise` and `serve` | Where kernels run. `auto` uses the first GPU that loads, CUDA before HIP, else the CPU. A named GPU backend that does not load is refused. |
| `--eco` | none | | `fill` | The layout holds the fill of an earlier run: every square that may stay is kept byte for byte, the rest is taken out, and windows left short are filled. GDSII only. See [ECO fill](deck/fill-and-enhance.md#eco-fill). |
| `--threads` | 1 to 65535 | one per CPU | every command but `compare` and `deck` | CPU worker threads; for `serve`, each check's. |
| `--hierarchy` | `flat`, `hierarchical`, `tiled` | the deck's [`hierarchy`](deck/hierarchy.md) line, else `flat` | `drc`, `erc`, `pex`, `all` | How DRC, ERC and PEX run the deck; for DRC and ERC it wins over the deck's line, and PEX runs `flat` unless it is given. For ERC, `hierarchical` checks the per-cell kinds once per cell and the nets crossing cells once, with the same report as `flat`, and leaves out the flat layout when every ERC rule is per cell and nothing else reads it; `tiled` is refused for `erc` and runs ERC flat under `all`. See [ERC-I1](erc/hierarchy.md#erc-i1-hierarchical-erc). For DRC, `hierarchical` checks the local rules once per cell and orientation and places the findings, and leaves out the flat layout when nothing in the run reads it; the report is the same as `flat`'s. See [DRC-123](drc/infrastructure.md#drc-123-hierarchical-processing). `tiled` checks the rules whose kind tiles tile by tile from the hierarchy, the rest as `hierarchical`; see [FLOW-012](run-features.md#flow-012-tiled-drc-with-halos-sized-by-rule-reach). For PEX, `hierarchical` extracts each cell's nets once per cell and orientation and the rest in context, gives the flat run's network, and writes a hierarchical SPEF, DSPF or SPICE netlist; `tiled` is refused. See [PEX-019](pex/hierarchy.md#pex-019-hierarchical-extraction-and-netlisting). |
| `--tile` | a length in um | an edge per rule from its shape count | `drc`, `all` | The tile edge under `--hierarchy tiled`; the report does not depend on it. |
| `--checkpoint` | directory | None | `drc`, `erc`, `lvs`, `pex`, `all` | Writes each DRC rule and each ERC, LVS and PEX stage to the directory as it finishes, so `--resume` can continue a run that was stopped. The directory is created if need be and must hold no unit (E4606). Not with `--incremental` (E4608). See [FLOW-014](run-features.md#flow-014-checkpoint-and-resume). On a layout of a million drawn vertices or more it needs [more memory](run-features.md#flow-014-checkpoint-and-resume) than a plain run. |
| `--resume` | directory | None | `drc`, `erc`, `lvs`, `pex`, `all` | Continues a `--checkpoint` run with the same command line: its finished units are read, not run again, and the report is the uninterrupted run's. A unit from another deck, layout, input or option set refuses by code; a damaged one runs again, named in a note. Not with `--checkpoint`, nor with `--incremental` (E4608). On a layout of a million drawn vertices or more it needs [more memory](run-features.md#flow-014-checkpoint-and-resume) than a plain run. |
| `--incremental` | directory | None | `drc`, `erc`, `lvs`, `pex`, `all` | Reads the state the previous run left in this directory and writes the next one: DRC re-checks only the regions an edit reached, and the report is the same. A state of another deck or other options is refused. See [FLOW-008](run-features.md#flow-008-incremental-re-verification). On a layout of a million drawn vertices or more it needs [more memory](run-features.md#flow-008-incremental-re-verification) than a plain run. |
| `--whatif` | file | None | `drc`, `erc`, `all` | Runs the checks again with the file's edits (`sheet <layer> <v>ohm`, `add <layer> (x, y) (x, y)`, `remove <layer> (x, y) (x, y)`, one a line) without touching the layout, and reports that run, then a `whatif` line per rule whose findings changed (JSON: `whatif`). Not with `--rule`, `--skip-rule`, `--area`, `--checkpoint`, `--resume` or `--incremental`. See [FLOW-017](run-features.md#flow-017-what-if-and-floorplan-stage-runs). |
| `--floorplan` | none | Off | `erc`, `all` | A floorplan-stage run: each grid or ESD rule over a layer with no shapes is refused, naming the layers, and fails the run. See [FLOW-017](run-features.md#flow-017-what-if-and-floorplan-stage-runs). |
| `--write-waivers` | file | None | `drc`, `erc`, `lvs`, `pex`, `all` | Also writes a waiver file: one keyed `waive` line per finding a deck can waive, which waives them when the deck includes it. A note counts those left out: no net or device names them, or no rule of the deck does, as with `lvs.` findings. See [FLOW-016](run-features.md#flow-016-keyed-and-stale-waivers). |
| `--rdb` | file | None | `drc`, `erc`, `lvs`, `pex`, `all` | Also writes every finding with its marker shape as a results database. See [Marker outputs](#marker-outputs). |
| `--rdb-format` | `lyrdb`, `ascii` | `lyrdb` | with `--rdb` | `lyrdb`: KLayout's report database (XML). `ascii`: the ASCII results database format. |
| `--heatmap` | file | None | `drc`, `erc`, `lvs`, `pex`, `all` | Also writes the number of violations per window over the die, as JSON. |
| `--heatmap-window` | length in um | the die's longer side over 32, rounded up | with `--heatmap` | The side of each square window. It must land on the layout's grid. |
| `--dump-layers` | file | None | `drc`, `erc`, `lvs`, `pex`, `all` on a GDSII or OASIS layout | Also writes the layout with every derived layer added, and the layer map at `<file>.map`. |
| `--lvs-report` | file | None | `lvs`, `all` with `--reference` | Also writes the LVS report: the settings in force, device counts per model before and after each reduction, the reference's cells, matching counts, shorts and opens, and the discrepancies grouped per cell. JSON when the file name ends `.json`, text otherwise. See [The LVS report](lvs/compare.md#the-lvs-report). |
| `--early` | none | | `lvs`, `all` with `--reference` | Compares every placed cell as a block, by its name and its pins, and the connections between blocks; device parameters and bulk connections are not compared, and the verdict line says `early`. See [Early LVS](lvs/compare.md#lvs-082-early-lvs). |
| `--l2n` | file | None | `lvs`, `all` with `--reference` | Also writes the extracted layout netlist with every net's shapes and every device's terminal shapes as KLayout's L2N database, which its netlist browser opens. See [The cross-reference databases](lvs/compare.md#lvs-083-the-cross-reference-databases). |
| `--lvsdb` | file | None | `lvs`, `all` with `--reference` | Also writes KLayout's LVS database: the `--l2n` content, the reference netlist, and each net, pin and device pair with its status (`match`, `mismatch`, `nomatch`, `skipped`). See [The cross-reference databases](lvs/compare.md#lvs-083-the-cross-reference-databases). |
| `--xref` | file | None | `lvs` | Answers from this `.lvsdb` (or `.l2n`) alone and runs nothing: `gpurify lvs --xref run.lvsdb --xref-net out`. Takes only the `--xref-*` questions and `--format text\|json`; exit 1 when a name asked is not in the database. |
| `--xref-net` | net | None | `lvs` with `--xref` | What this layout net is in the schematic: its partner and the pair's status. A label, or `$id` for an unlabelled net. Repeatable. |
| `--xref-device` | name | None | `lvs` with `--xref` | Where this schematic device is in the layout: its layout partner's place and box in um, and the status. A device in a subcircuit is named with its placement's path, `X1.M0`. Repeatable. |
| `--xref-shapes` | net | None | `lvs` with `--xref` | The layout shapes of this net, each with its layer and its points in um. Repeatable. |
| `--help`, `-h` | none | | every command | Prints the commands, or with a command its options, to standard output and exits 0. See [Help and version](#help-and-version). |
| `--version` | none | | alone | Prints `gpurify <version>` and exits 0. |

### Option syntax

An option's value is the next argument (`--deck sky130`) or follows an `=` in the same argument
(`--deck=sky130`). `-o` is the one short option with a value, and takes it only as the next
argument. An empty value is refused. An option that takes one value is refused when it is given
twice, in either spelling; it never keeps the last one. `--reference`, `--define`, `--quasistatic`,
`--loop`, `--return`, `--frequency`, `--lef`, `--rule`, `--skip-rule`, `--short-net`,
`--short-ignore` and `--short-cut` repeat. `--` ends the options: every argument after it is a
file, even one that starts with `-`. `compare` and `deck` read their options the same way.

### Help and version

`gpurify --help` (or `-h`) lists the commands. `gpurify <command> --help` lists the options that
command takes, from the same table the parser reads, so it never names an option the command
refuses. Help may come anywhere after the command, before `--`, and wins over everything else on
the line. `gpurify --version` prints the version the build carries, the one every report header
names: the package version in `build.zig.zon`, which the build embeds. Help and the version go to standard output and exit 0; a command line that is refused
still prints its error on standard error and exits 1.

### Top cell

A layout's top cells are the cells no other cell places. A layout with one is checked from it.
A layout with several names no one design, so every check of it is refused, naming the first eight
top cells and counting the rest, until `--top` names the one to check:

```text
error: layout chip.gds has 3 top cells (core, pads, test_a); name the one to check with --top <cell>
```

Only `--top`'s cell and what it places, at any depth, are read: the other top cells' shapes are
not checked, as a file holding that subtree alone would be checked. `--cell` checks any cell
that way, one other cells place included, in its own coordinates. `--top` refuses a cell another
cell places, and both refuse a name no cell has. `--rdb` names the selected cell as the
database's top cell. `xor` selects the same cell in both layouts. Before this option existed a
layout with several top cells was checked with every top cell flattened together; such a run is
now refused.

`fill` and `enhance` take `--top`, not `--cell`. They check the named top cell's subtree as above
and write the whole file back with their shapes added to that cell alone: the other top cells and
every cell they place are written as they were, and the report is the DRC run of the written file
with the same `--top`. `--cell` is refused, because a cell other cells place has no one place in
the file for the edit: every placement would take it. `--dump-layers` follows the same rule: with
`--top` the derived layers go into that cell, and with `--cell` it is refused.

A `system` die is one design, and the system file names a layout file, not a cell, so `--top` has
no place there: a die whose layout has several top cells is refused, naming the die and its top
cells. Give the die a layout file whose one top cell is the die.

### Selecting rules

`--rule` and `--skip-rule` take rule ids as the deck states them (`gpurify deck <deck>` lists
them). A name the deck has no rule of, or a rule of a check the command does not run (an ERC rule
under `drc`), is refused after the layout is read and before any check runs. A DRC rule not selected is not
run; an ERC rule not selected runs with its table and its findings are withdrawn; in a deck with
`stage`s every rule runs, so a later stage is held back exactly when a whole run holds it back,
and the rules not selected are then withdrawn. Every rule not selected is reported as `not
selected` in the rule records and counted on its own summary line (`N rules not selected`). It
does not fail the run, and it is never counted clean. `lvs` and `pex` have no deck rules to select.

`--recipe <name>` selects a deck [recipe](deck/recipes.md), a named set of the deck's rules: every
rule it does not hold is not selected. `--rule` and `--skip-rule` then narrow the recipe's rules:
`--skip-rule` leaves one of them out, and `--rule` names the ones to keep, each of which the
recipe must hold; a `--rule` outside the recipe is refused, as is a recipe the deck does not state
(E3404). A `--skip-rule` outside the recipe changes nothing.

### The early subset

`--early-rules` runs, of the rules otherwise selected (by `--rule`, `--skip-rule`, `--recipe`), only
the ones classed **local**: a rule whose findings for a shape depend only on the shapes within the
rule's own reach, such as a width, a spacing or an enclosure. A rule that reads nets (a net
spacing, a distance to a tap) is classed **connectivity**, and one that reads the whole layout or a
window of it (a density, a count, a pitch to the nearest neighbour however far, a mask
decomposition) is classed **global**. A rule is classed by its kind and by every derived layer it
reads: a layer made from nets is connectivity, one made from the extent of the layout global, and
the wider class wins. Each rule not run is listed by name as `not selected (early)`; it never counts
as clean and does not fail the run. Every rule the early subset runs reports the same record and the
same findings, byte for byte, as the full run. A deck may state a rule's class itself with the
reserved [recipes](deck/recipes.md#class-recipes) `class_local`, `class_connectivity` and
`class_global`.

`--early-budget <work>` bounds the subset by work, never by time: a local rule's work is 1 plus the
shapes (polygon and edge rows of the flat layout) on the layers it reads. The local rules are taken
cheapest first, ties in deck order, while their work sums to at most `<work>`; the first that does
not fit and every rule after it are listed `not reached (budget)`. The choice depends only on the
layout and the deck, so 1 job and N jobs report the same bytes. `--early-budget 0` runs no rule and
says so.

The measured speed-up is in [Scale](../explanation/scale.md#the-early-subset).

### Selecting an area

`--area x0,y0,x1,y1` takes the window's corners in um, `x0 < x1` and `y0 < y1`. A corner must lie
on the layout's grid; it is read as typed, so `1.001` is 1001 units of a 1 nm grid. Every rule runs
on the whole layout, then the report keeps the findings that touch the window: a finding whose
marker (its edge pair, polygon or box, as `--rdb` writes it) shares a point with the closed window,
or, for a finding with no marker, whose location lies in it. A finding at the window's edge is the
finding the whole run reports, measured on the whole layout. The `rules:` lines keep the whole
run's counts, so a rule whose findings all lie outside the window still reads `found <n>
violations` and is not clean. The summary names the window, `area: findings that touch (x0,
y0)-(x1, y1) um`, and counts the rest: `<n> violations outside the area, not listed; every rule
ran on the whole layout`. The `violations` count and the exit code are those of the findings in
the window. Waived findings are filtered the same way.

| Check | Kinds | `--area` |
|---|---|---|
| DRC | width, spacing, enclosure, area and every other local rule | Runs whole, findings filtered by marker. |
| DRC | density, antenna, connectivity-dependent rules, `measure` and custom rules | Runs whole, findings filtered by marker or location. The numbers are the whole run's: a density window or an antenna ratio is never recomputed on the clipped layout. |
| ERC | every rule | Refused: an ERC finding about a net or a missing input has no place in the layout to filter by. |
| LVS, PEX | the comparison, the extraction | Refused: neither is a list of findings at places. |

### Formats

| Format | Commands | Output |
|---|---|---|
| `text` | every command but `lib`, `compare` and `serve` | The text report. |
| `json` | every command but `lib`, `compare` and `serve` | The JSON report. |
| `spef` | `pex`, `all`, `system` | A SPEF file, with `min:typ:max` triplets when the deck has process corners (the envelope, or the `--triplet` corners). For `system`, the whole assembly's network in one file, each net named `<die>.<label>` as system LVS names it, or `n<number>` with no label ([multi-die parasitics](pex/accuracy.md#pex-015-3d-ic-extraction)). |
| `dspf` | `pex`, `all`, `system` | A DSPF file with an instance section; for `system`, the assembly's network without one. |
| `spice` | `pex`, `all` | A `.subckt` of the extracted network and devices, for a simulator. |
| `gpdb` | `pex`, `all` | The nominal and every corner's network in one binary [parasitic database](pex/database.md). |
| `rail` | `erc`, `all` | The supply grid ERC solves for IR drop, as a SPICE deck a rail-analysis tool reads ([supply grid export](pex/rail.md)). |

[Report format](report.md) describes `text` and `json`. With `--format dspf` or `spice` and a
`--reference`, the run also does LVS, so that the netlist is named in the reference's terms.
Without a reference, GPurify writes the netlist with layout names and warns on standard error that
it cannot be back-annotated. It also warns with the number of transistors whose bulk the deck does
not name, which the netlist ties to the source.

`compare` takes only `--spec`. Without it the tolerance is 5%.

`serve` takes only `--deck` and `--threads`. It writes one JSON line per request, and each check's
answer carries the JSON report ([Resident process](serve.md)).

`deck` takes `--format json`, which is also its default, or `--from` with `--precision`, `--rd`, `--assume-unread-unrelated` and `--partial`. It names the deck as `--deck` does, by path or shipped name, and refuses a deck with the message `drc` gives for it. With `--from` it reads a foreign deck file and the files it includes instead, and writes no JSON.

### Refused options

An option a command has no use for is refused, never ignored:

```text
error: --format spef is not something this check produces
```

A few options have moved into the files that state them, and GPurify names where:

| Option | Now |
|---|---|
| `--p2p` | The deck's `report p2p "<net>" at [(x, y), ..]` line. |
| `--coupling` | The deck's `report coupling "<net>" "<net>"` line. |
| `--cluster` | The deck's `report cluster <len>` line. |
| `--accuracy` | The `lib` spec's `accuracy` field. |
| `--tolerance` | The `compare` spec's `tolerance` field. |

The grid is the layout's own (the GDSII `UNITS` record, the OASIS `START` record, or the DEF's `UNITS DISTANCE MICRONS`),
and the temperature and the extra report lines are in the deck. No option sets them.

### Marker outputs

`--rdb`, `--heatmap` and `--dump-layers` write files beside the report. They never change
standard output or the exit code. One thread and many write the same bytes, and so do
`--hierarchy flat` and `--hierarchy hierarchical`. Only `--rdb` makes the run work out the
markers; without it no marker is computed.

`--rdb` writes one category per rule the run checked, clean rules included; a rule not selected
is not one. Each category is described by the rule's engine kind and layers, such as
`min_width(met1)`. Each finding is one item in the checked top cell (`--top` or `--cell`'s, else
the layout's one top cell, or a DEF's `DESIGN`), and its value is the finding's marker.

| Marker | Findings | `lyrdb` value | `ascii` record |
|---|---|---|---|
| Edge pair | spacing, enclosure, extension and width-like gaps | `edge-pair: (x,y;x,y)/(x,y;x,y)` | `e <n> 2` with two edges |
| Polygon | a figure: area, a too-wide shape, a hole, a cut | `polygon: (x,y;...)` | `p <n> <vertices>` |
| Box | a density window, the die for a count or total | `box: (x,y;x,y)` | `p <n> 4` |
| Point | any other finding, at its location, and every finding of a `measure` or custom rule | `edge: (x,y;x,y)`, zero length | `e <n> 1`, zero length |

A pair is kept only when its gap equals the reported measurement. `lyrdb` coordinates are in um,
exact on a power-of-ten grid. `ascii` coordinates are grid units, with the grid's units per um on
the first line after the top cell's name. Each `lyrdb` item also carries
`text: 'measured <value>, limit <value>'`. Waived findings are not written.

`--heatmap` writes `{"unit":"nm","window","origin","columns","rows","violations","cells","rules"}`.
Each cell is `{"column","row","violations"}`, counted from `origin`, the lower-left corner of the
die and every finding. Only windows with findings are listed. Each rule's cells follow its
`{"rule","violations"}`. With `--rdb` in `lyrdb` format, the database also gets a
`gpurify.heatmap` category, one box per window with findings.

`--dump-layers` copies the layout and adds each derived layer to its top cell (`--top`'s, when
given) as disjoint rectangles. The file is written as `fill` writes its output: OASIS when its name ends in `.oas`
or `.oasis` (any case), GDSII otherwise, and an OASIS layout's dump must be named `*.oas`. Derived layer `k` goes on layer `first + k`, datatype 0, where `first` is one
above every layer number the layout or the deck uses. The map lists one `layer/datatype : name`
line per derived layer, KLayout's layer-map syntax. An edge layer has no area, so the map lists it
as a `#` comment and nothing is written for it. A derived layer that is not rectilinear is
refused, because rectangles cannot draw it exactly.

### Short isolation

A short is two label names on one net. Every run reports it as `lvs.net_seed_conflict` and
traces one path along it (`lvs.short_path`). It then lists every route of the short
(`lvs.short_routes`, `lvs.short_route`, `lvs.short_cut` and the other ids in
[LVS-005](lvs/extraction.md#lvs-005-short-isolation-and-localisation)). An open is one name on
several nets. LVS with a reference also reports each piece and the gaps that would join them
(`lvs.open_piece`, `lvs.open_gap`).

The `--short-*` options narrow this analysis. They never change which nets are shorted, because
the nets are extracted from the whole layout either way. Instead they limit the graph each short
is analysed on: the named nets, the shapes meeting the window, and the layers not ignored.

- A route that leaves the window is not seen.
- A net, layer or window the run cannot honour is refused, and the analysis examines nothing.
  This covers a name no label carries, a layer the deck does not name, and a box off the
  layout's range.

`--short-labels FILE` adds labels for this run's short analysis alone. No port, net name, open or
comparison sees them. Each line is `NAME LAYER X Y`, with the point in um and the layer named as
the deck names it; `#` starts a comment. A malformed line is refused with its line number. So is
a point on no shape of its layer, where a layout's own text would be a warning.

To find a short, move a temporary label along a suspect route and run again. A label placed on
one side of the culprit splits the short's routes in two. The analysis keeps no cache between
runs: it takes about twice as long as the net extraction it reads, which every run repeats.
Measured on one thread in ReleaseFast: a chain of 1,000,000 touching shapes extracts in 243 ms
and isolates in 495 ms; a 300 by 300 via mesh of 90,600 shapes extracts in 348 ms and isolates
in 662 ms, past the route cap.

The report goes to standard output. GPurify makes every refusal before writing its first byte, so
a run that is refused leaves standard output empty. A netlist's text (`--format spef`, `dspf`,
`spice` and `gpdb`, and the files of `-o`) is not held in memory: it is written once to nowhere,
which finds what a writer refuses, and then to its place.

Standard error carries:

- errors, each starting `error: `, followed by indented lines that locate the problem,
- warnings, each starting `warning: `,
- what `fill` and `enhance` added, as `wrote <file>: ...`,
- each corner file `-o` wrote, as `wrote <file>: corner <name>`,
- each marker file written, as `wrote <file>`.

`lib` writes one line per file it wrote to standard output, as `<accuracy>: wrote <path>`.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Pass. Every selected check ran, no rule was skipped or refused, and no error was found. Warnings do not fail a run. For `lib`, every file was written. For `compare`, every compared value is within the tolerance and both files hold the same nets. For `deck`, the deck compiled and the whole dump was written. For `serve`, the stream ended or `shutdown` came, whatever the checks found: each answer says how its own request went. |
| 1 | Anything else: an error found, a rule or check skipped or refused, an input missing or refused, a command line refused. For `serve`, a command line refused, a deck that cannot be read, or standard input that cannot be read. |

A run that cannot finish exits 1 and says why in one `error:` line on
standard error, `error: out of memory: <stage>` when it ran out of memory,
where the stage is `load`, `layers` (the derived layers), `nets`, `DRC`,
`ERC`, `LVS`, `PEX` or `report`. It prints no part of a report, unless
standard output itself fails or memory runs out while a netlist is on its
way there: only the exit code then tells the part from a whole one. Each file it was to write is whole, or the
one that was there before, or not there: a file is written under a
temporary name in the same directory and renamed at the end, with the
permissions of the file it replaces; a write-protected file is an error and
stays. A path that is a device, a FIFO or a
symlink stays what it is and is written in place: `--rdb /dev/stdout` prints,
and a symlink's target is overwritten where it stands, so a full disk can
leave part of a file there.

[How a run passes](../explanation/outcomes.md) explains why a skipped rule fails the run.
