# Reference netlists

LVS reads the reference netlist you give with `--reference` as SPICE or CDL, as Spectre, or as a structural Verilog top level over a SPICE or Spectre cell library. A netlist outside the subset each reader accepts is refused with its file, line and token, and the run stops before any check. An error in an included file names that file.

## SPICE, CDL and Spectre

### LVS-070: SPICE and CDL reader

**What it catches.** A reference that GPurify cannot read exactly. The reader accepts:

- `.subckt` and `.ends` (`.end` closes too), with parameters and their defaults on the `.subckt` line (after `params:` or not);
- the `M`, `Q`, `R`, `C`, `D`, `L` and `X` cards, an `X` card with parameter overrides (`X1 a b inv w=2u`);
- `.param` at the top level and inside a subcircuit, with expressions: `+ - * / ** ^`, parentheses, `'...'` and `{...}` quoting, and the functions `sqrt abs exp ln log log10 pow pwr min max floor ceil int sin cos tan atan`;
- `.global` nets, `.include` (`.inc`) and `.lib <file> <section>` with its `.lib <section>` ... `.endl` blocks, paths relative to the including file;
- `.model <name> <type>` with the types `nmos pmos npn pnp r res c cap d l ind`, and `.option scale=<factor>`;
- `+` continuation lines, `*` comment lines, `;` comments, and `$` comments that begin a word;
- CDL: `$[model]` on an `R`, `C`, `D` or `L` card, `$SUB=<net>` on a three-terminal `Q` card or on an `R` or `C` card whose model the deck calls as a [`subckt`](../deck/devices.md#models-that-are-subcircuits), `$<name>=<value>` parameters, `$X`, `$Y` and `$T` placement (dropped), `/ <cell>` and `$PINS <pin>=<net>` on an `X` card, and the directives `*.PININFO`, `*.CONNECT`, `*.EQUIV`, `*.RESI`, `*.MEGA`, `*.SCALE METER`, with `*.BIPOLAR`, `*.CAPA`, `*.DIODE`, `*.RESVAL`, `*.CAPVAL`, `*.DIOPERI`, `*.DIOAREA` and `*.EQUATION` accepted and changing nothing.

Anything else is refused rather than guessed: other dot cards, `.option` keys other than `scale`, `.lib <section>` outside a file `.lib` includes, sources and other element letters, a card outside every subcircuit, a parameter that names no value in scope, an `X` card override the callee does not declare, an include cycle or a chain deeper than 32 files, a file that is missing, `$SUB=` on a two-terminal device or a MOS card, `*.SCALE` with a unit other than `METER`, and a device with the wrong number of terminals.

**How GPurify measures it.** The first subcircuit opener names the dialect: `.subckt` is SPICE, `subckt` is Spectre. Only a file with neither is read as Spectre by its `.scs` or `.spectre` name. A `simulator lang=spice` or `simulator lang=spectre` line switches the dialect of the lines after it. Card letters and dot keywords are case-blind, parameter names are read lower case, and net and cell names keep their case; with `--case insensitive` cell, net and model names are compared without case too, each keeping its first spelling ([Names without case](#names-without-case)). A number takes the SPICE scale suffixes, `meg` and `mil` before `m` (under `*.MEGA`, `m` is mega); an unknown suffix is refused.

Parameters resolve in any order within a scope: a subcircuit's `.param` lines over its `.subckt` defaults and the caller's overrides, over the top-level `.param`s. A subcircuit placed with values that differ from its defaults is read once per distinct set of values, each copy named as the definition. A `.global` net is one net with the top's net of that name wherever it appears. An `X` card that calls a model a `device` line names, or a `.model` names, is that device, not a subcircuit. An `R`, `C` or `L` card may state its value between its nets and its model (`R1 a b 1k rpoly`), and a `D` card its area and junction perimeter, in that order, after its model (`D1 a k dnw 4p 8u`), as HSPICE reads them. An `R`, `C`, `D` or `L` card that names no model is the deck's one recogniser of its kind, and it is refused when the deck has none of that kind or several. `.option scale=<factor>` multiplies every length parameter (`w`, `l`, `ps`, `pd`) by the factor and every area (`as`, `ad`) by its square; `nf`, `m` and other counts are left as written.

CDL's `*.CONNECT a b` and `*.EQUIV a=b` make two nets of a subcircuit one, and `*.RESI = <value>` makes every `R` card below that value a short between its nets instead of a device. `*.PININFO` directions must name the subcircuit's ports.

![CDL inverter text beside the circuit it reads to, MN1 nfet 1 µm and MP1 pfet 2 µm; an .include line below it is boxed as refused](../../diagrams/lvs-070.svg)

**In the deck.** Nothing to write in the deck beyond its `device` lines for most netlists. When the netlist writes bare sizes, as PDK netlists do on their `X` cards, say what unit they are in:

```text
netlist_scale <length> [all]
```

```text
netlist_scale 1um
```

Added to [the example deck](README.md#the-example-deck). With it, `XM1 Y A VSS VSS nfet W=1 L=0.15` is 1 µm by 0.15 µm and matches `inv.gds`. Without it, a bare `W=1` is 1 m, and every size is reported as `lvs.parameter_mismatch`. With `all` after the length, every size on every card is scaled, suffixed or not, as `.option scale` does; a netlist that states `.option scale` itself is read by that instead. See [LVS controls](../deck/lvs-controls.md#netlist-scale).

**Example violation.** The example inverter, `inv.gds`, against its reference in CDL style: a comment line, a `*.PININFO` line, one card continued on a `+` line, and a `$` comment.

```text
* inverter, CDL style
.SUBCKT inv A Y VDD VSS
*.PININFO A:I Y:O VDD:B VSS:B
MN1 Y A VSS VSS nfet W=1u
+ L=0.15u $ the pull-down
MP1 Y A VDD VDD pfet W=2u L=0.15u
.ENDS
```

```sh
gpurify lvs inv.gds --deck example.deck --reference inv.cdl
```

```text
violations: 0
lvs: match
```

The same inverter written with a parameterised pull-down cell in an included file reads to the same two devices and matches too:

```text
* inv_param.spice
.param wn=1u
.include "cells/pd.spice"
.SUBCKT inv A Y VDD VSS
X1 Y A VSS pd w='wn'
MP1 Y A VDD VDD pfet W='2*wn' L=0.15u
.ENDS
```

```text
* cells/pd.spice
.subckt pd D G S w=2u
MN1 D G S S nfet W=w L=0.15u
.ends
```

The same reference with `.option gmin=1e-12` on its first line is refused:

```sh
gpurify lvs inv.gds --deck example.deck --reference inv_option.spice
```

```text
error: reference inv_option.spice: Unsupported
  line 1: gmin
```

The reader names the token it does not read and its line, and the run exits 1 without comparing.

**Status and limits.** Implemented. There is no open, authoritative CDL specification, so the reader follows the SPICE syntax ngspice documents, plus the CDL conventions of Calibre and Dracula netlists as PDKs ship them; the `*.RESI` threshold follows those conventions, as no manual states it publicly. Simulation cards (sources, analyses, `.option` keys other than `scale`) are refused, not ignored: remove them before you compare. Under `--case insensitive` a `.global` net written in another case is the same global, under its declared spelling. Includes are expanded within a budget of 2²⁶ tokens, every inclusion of a file counted, so a file that includes another many times over is refused as too large. Netgen reading the same SPICE netlists counts the same devices and nets per cell (`-Dcomparison-tests=true`).

**Sources.** ngspice manual, circuit description, `.param`, `.include`, `.lib` and scale factors ([ngspice manual](https://ngspice.sourceforge.io/docs/ngspice-manual.pdf)); KLayout `NetlistSpiceReader` ([KLayout reference](https://www.klayout.de/doc/code/class_NetlistSpiceReader.html)); Netgen `readnet spice` ([Netgen reference](http://opencircuitdesign.com/netgen/reference.html)); Calibre and Dracula CDL conventions (manuals not public).

### LVS-071: Spectre reader

**What it catches.** A Spectre reference GPurify cannot read exactly. The reader accepts `subckt` and `ends` (or `endsubckt`), `parameters` at the top level and inside a subcircuit (a subcircuit's own `parameters` line declares its defaults, overridden by an instance's `name=value`), `global` nets, `include "<file>"`, `simulator lang=spectre` and `simulator lang=spice` (the lines after it are SPICE), `model <name> <master>` cards, and instances `name (nets) master params` of a subcircuit, a model or a built-in primitive master, with `\` continuations and `//` comments. Other statements are refused, `ahdl_include`, analyses and options among them. So is an instance of a primitive master that no `model` card names when the deck has no one recogniser of its kind.

**How GPurify measures it.** Spectre is case-sensitive, and so is the reader: a parameter is compared under the name written. A number takes Spectre's scale factors, one letter each: `T G M K k _ % c m u n p f a`, so `2M` is 2·10⁶ and `3m` is 3·10⁻³; `1meg` and `1uF` are refused. Parameter values are expressions, as in SPICE. A `model` card's name is the model the instances carry, and its master gives the device kind: `nmos`, `pmos`, `bsim4` and the other MOS masters, `npn`, `pnp` and the bipolar masters, `resistor`, `capacitor`, `diode` and `inductor`. An instance whose master is a primitive itself names no model, so it is the deck's one recogniser of that kind, as a SPICE card with no model is.

![Spectre inverter text beside the circuit it reads to, MN1 nfet and MP1 pfet; an instance of the bsim4 master with no model card is boxed as refused](../../diagrams/lvs-071.svg)

**In the deck.** Nothing to write in the deck beyond its `device` lines. Run LVS with a reference netlist.

**Example violation.** The example inverter against its reference in Spectre:

```text
// inverter, Spectre
model nfet bsim4
model pfet bsim4
subckt inv (A Y VDD VSS)
  MN1 (Y A VSS VSS) nfet w=1u l=0.15u
  MP1 (Y A VDD VDD) pfet w=2u \
    l=0.15u
ends inv
```

```sh
gpurify lvs inv.gds --deck example.deck --reference inv.scs
```

```text
violations: 0
lvs: match
```

Without the `model` cards, with each instance calling the `bsim4` master directly:

```text
subckt inv (A Y VDD VSS)
  MN1 (Y A VSS VSS) bsim4 w=1u l=0.15u
  MP1 (Y A VDD VDD) bsim4 w=2u l=0.15u
ends inv
```

```sh
gpurify lvs inv.gds --deck example.deck --reference inv_primitive.scs
```

```text
error: reference inv_primitive.scs: NoModel
  line 2: MN1
  the deck has several mos models: nfet, pfet
```

`MN1` names no model, and the deck recognises two MOS models, so the reader refuses to choose one.

**Status and limits.** Implemented. Spectre's analyses, options and `ahdl_include` are refused: remove them before you compare. Write parameter names as the deck's `device` lines measure them, `w` and `l` in lower case. A card written `W=1u` states a parameter `W` that the layout does not measure, reported as `lvs.undeclared_param`.

**Sources.** Cadence Spectre Circuit Simulator reference, netlist syntax (manual not public).

## Hierarchy

### LVS-072: Hierarchical reference flattening

**What it catches.** A reference written as a hierarchy of subcircuits that no flat comparison could read as it stands. GPurify takes the one subcircuit nothing places as the top and expands every instance below it, at any depth, so the layout's flat devices meet the reference's flat devices. A hierarchy that places itself, directly or through other subcircuits, is refused, since it never ends.

**How GPurify measures it.** Each `X` card is replaced by the devices of the subcircuit it calls, all the way down. A flattened device is named by its instance path, a dot and its card name (`X2.M1`), and an inner net by its instance path and net name (`X1.n1`). The top's ports and nets keep their names. A subcircuit called as a device model, or kept whole by `lvs blackbox`, is not expanded. A reference with more than one subcircuit that nothing places has no top, and the comparison ends `inconclusive`.

![Hierarchical netlist of cells pd and pu placed in inv, flattened to X1.M1 nfet and X2.M1 pfet; X2.M1 is boxed, w 3 µm against the drawn 2 µm](../../diagrams/lvs-072.svg)

**In the deck.** Nothing to write in the deck beyond its `device` lines. Run LVS with a reference netlist.

**Example violation.** The example inverter against a reference that builds it from a pull-down cell `pd` and a pull-up cell `pu`, the pull-up written 3 µm wide:

```text
.subckt pd D G S
M1 D G S S nfet W=1u L=0.15u
.ends
.subckt pu D G S
M1 D G S S pfet W=3u L=0.15u
.ends
.subckt inv A Y VDD VSS
X1 Y A VSS pd
X2 Y A VDD pu
.ends
```

```sh
gpurify lvs inv.gds --deck example.deck --reference inv_hier_w.spice
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.parameter_mismatch error layer pgate at (3450 nm, 0 nm) on shape 0: w is 2e-6 on layout pfet, 3e-6 on reference X2.M1 (pfet)
```

`inv` is the top. Flattened, its devices are `X1.M1` and `X2.M1`, and `X2.M1` pairs with the drawn 2 µm pfet but states 3 µm. With `W=2u` the same hierarchy matches.

A hierarchy where `pd` places `pd2` and `pd2` places `pd` again is refused:

```sh
gpurify lvs inv.gds --deck example.deck --reference inv_cycle.spice
```

```text
error: reference inv_cycle.spice: CyclicHierarchy
  subcircuit pd places itself through its instances
```

The reader names the subcircuit where the cycle closes.

**Status and limits.** Implemented. The comparison is flat, as [LVS-010](compare.md#lvs-010-circuit-without-partner) describes, and the hierarchy only names the instances, unless the deck states `lvs hierarchical`: then each subcircuit is compared with its layout cell as read. A hierarchy nested more than 1024 levels deep, or one that flattens to more than 2²⁸ devices, nets and instances, is refused. Both limits are counted before anything is expanded.

**Sources.** KLayout LVS netlist flattening and `align` ([KLayout LVS reference](https://www.klayout.de/doc/about/lvs_ref_netter.html)); Netgen `flatten` ([Netgen reference](http://opencircuitdesign.com/netgen/reference.html)).

## Multi-die systems

### LVS-073: System LVS across dies

**What it catches.** An assembly of dies (chiplets on an interposer, a 2.5D or 3D stack) whose bumps do not join what the system netlist joins. A bump that lands on nothing leaves its net open between the dies, and a bump on the wrong net shorts two signals. Each die can pass LVS on its own while the assembly is wired wrongly.

**How GPurify measures it.** `gpurify system` reads a system description and the system netlist. It extracts each die with its own deck, and with its through-silicon vias when the description states them (a `tsv` layer joining a front conductor to a back one, as one more `connect via` line of that die's deck), names its labelled nets `<die>.<label>`, and places it on the assembly's grid: the least common multiple of 1 nm and every die's grid, so each die's coordinates scale onto it by a whole factor and nothing is rounded. A die is mirrored in x when asked (`mirror`, or `face: "down"`), turned by quarter turns, then moved to its origin. Two bumps of a bonded pair of faces bond when their placed outlines, of any shape, share area, decided in exact arithmetic: touching along an edge or at a corner is not bonding, and an overlap of half a square grid unit is. A face may meet several dies, as an interposer's does; its bumps count their partners on all of them. A bump that bonds nothing is `system.unbonded_bump`, at its placed centre, measured 0 against 1; one that bonds two or more is `system.multi_bonded_bump`, measured their count against 1. The dies' nets are then merged through the bonds, and through an interposer's own wiring, which is a die no instance names. Each die instance of the system netlist's top pairs with the die of the same name, and its ports are compared pin by pin. A system net whose pins land on two or more assembled nets is `system.open`, one row for each net past the first, measured 2 against 1; a pin no label names is measured 0 against 1. An assembled net that holds pins of two or more system nets is `system.short`. The whole assembly is then compared device by device with the flattened system netlist, as a single layout is, and each row names its die's device or net (`XB: nmos at (1.5, 0) um`, `XB.out`, or the netlist's `XB.M1`). Last, each die is compared alone with its own subcircuit: a die that does not match is `system.die_mismatch`, measured its discrepancies against 0 and naming the die, so a fault inside one die is told from a fault in the bonds.

![Two inverter dies joined by bumps on met2; Xb's VSS bump lies 0.8 µm off Xa's, so both are unbonded and VSS is open](../../diagrams/lvs-073.svg)

**In the deck.** Nothing to write in the deck beyond each die's own deck, which needs its `lvs tolerance default`. The bump layer is a layer of that deck, and must be a conductor. The system description is a JSON file:

```text
{
  "dies": [
    { "name": "<instance>", "layout": "<gds>", "deck": "<deck>", "origin_nm": [<x>, <y>], "rotate": <degrees>, "mirror": <bool>,
      "tsv": { "layer": "<cut>", "front": "<conductor>", "back": "<conductor>" } }
  ],
  "bonds": [
    { "a": { "die": "<instance>", "layer": "<layer>" }, "b": { "die": "<instance>", "layer": "<layer>" }, "min_overlap_nm2": <area> }
  ],
  "package": { "die": "<instance>", "layer": "<layer>" }
}
```

```sh
gpurify system <system.json> --reference <netlist>
```

**Example violation.** Two dies, `Xa` and `Xb`, each the example inverter with three 0.6 µm bumps on met2. `Xa` bumps its `VSS`, `Y` and `VDD`; `Xb`, mirrored face down onto it, bumps its `VSS`, `A` and `VDD`. Both use the example deck:

```json
{
  "dies": [
    { "name": "Xa", "layout": "die_a.gds", "deck": "example.deck" },
    { "name": "Xb", "layout": "die_b.gds", "deck": "example.deck", "mirror": true }
  ],
  "bonds": [
    { "a": { "die": "Xa", "layer": "met2" }, "b": { "die": "Xb", "layer": "met2" } }
  ]
}
```

The system netlist places one instance per die, named as the die, and joins `Xa`'s output to `Xb`'s input:

```text
.subckt inv A Y VDD VSS
M1 Y A VSS VSS nfet W=1u L=0.15u
M2 Y A VDD VDD pfet W=2u L=0.15u
.ends
.subckt buf IN OUT VDD VSS
Xa IN mid VDD VSS inv
Xb mid OUT VDD VSS inv
.ends
```

```sh
gpurify system system.json --reference buf.spice
```

```text
violations: 0
...
  5 rules clean
  0 violations: 0 errors, 0 warnings
```

All six bumps bond, the eight pins agree and the four devices pair. In `die_b_open.gds`, the `VSS` bump of `Xb` is drawn 0.8 µm off, so it meets nothing:

```sh
gpurify system system_open.json --reference buf.spice
```

```text
  system.unbonded_bump error at (-700 nm, -1700 nm) measured 0 against limit 1 on Xa.met2 shape 0
  system.unbonded_bump error at (-700 nm, -900 nm) measured 0 against limit 1 on Xb.met2 shape 0
  system.open error at (-700 nm, -900 nm) measured 2 against limit 1
```

`Xa`'s VSS bump, centred at (−700 nm, −1700 nm), and `Xb`'s at (−700 nm, −900 nm) bond nothing, so the system net `VSS` lands on two assembled nets; the `system.open` row sits at `Xb`'s bump. The three rows cut above are the device comparison: `Xb`'s piece of `VSS` has no partner, and its nfet's source is on it.

**Options.** The keys of the system description:

| Key | Value | Meaning |
|---|---|---|
| `dies` | list, at least one | Each die: `name`, `layout` and `deck` are required. A die no instance of the system netlist names is interconnect only, such as an interposer. |
| `intent` | path | A die's design intent, read by the ESD checks. |
| `origin_nm` | `[x, y]`, nanometres | Where the die's origin lands, a whole number of grid units. Default `[0, 0]`. |
| `rotate` | 0, 90, 180 or 270 | Counter-clockwise turn in degrees, after `mirror`. Default 0. |
| `mirror` | `true` or `false` | Reflect the die in x (y to −y), a die flipped face down. Default `false`. |
| `face` | `"up"` or `"down"` | The same as `mirror` `false` or `true`; state one of the two. |
| `tsv` | `layer`, `front`, `back` | The die's through-silicon vias: deck layer `layer` joins conductor `front` to conductor `back` where it overlaps both. |
| `bonds` | list | Pairs of faces `a` and `b` on two different dies, each a `die` and a deck `layer` whose shapes are the bumps. |
| `max_offset_nm` | nanometres | On a bond: the largest centre-to-centre offset of two bonded bumps, reported as `system.bump_offset`. |
| `min_space_nm` | nanometres | On a bond: the least gap to a facing bump it does not bond, reported as `system.bump_space`. |
| `min_overlap_nm2` | square nanometres | On a bond: the least area two bonded bumps share, reported as `system.bump_overlap`. |
| `resistance_ohm`, `capacitance_ff`, `pillar`, `joint_region` | numbers, an object, `field` or `all` | On a bond: its parasitics, described with [3D-IC extraction](../pex/accuracy.md#pex-015-3d-ic-extraction). |
| `package` | a face | The face that meets the package. Its bumps carry the top's ports, which are then held as pins too. |
| `esd` | object | The package and system-level ESD checks, described with the ERC checks. |

**Status and limits.** Partial. A die turns by quarter turns only, its layout must have one top cell, and a bump with a hole is refused, each by name. A TSV is a connection only: one that lands on nothing is not reported, and 3D parasitics across bonds and TSVs are not extracted (PEX-015). The report lists the rows and the summary, without a `rules:` block or an `lvs:` verdict line. Every instance the system netlist's top places must be a die of the description.

**Sources.** Siemens Calibre 3DSTACK (fact sheet 82850-D2, 2022; manual not public).

## Structural Verilog

### LVS-075: Structural Verilog reference netlist

**What it catches.** A digital top level written in Verilog over a cell library in SPICE or Spectre, as a synthesis or place-and-route flow writes it. GPurify reads the IEEE 1364-2005 structural subset: module ports in either style; `input`, `output`, `inout`, `wire`, `supply0` and `supply1` with constant ranges; `assign` between nets; instances by name or in order; bits, part selects and concatenations; escaped identifiers. It also reads `` `define `` (without arguments), `` `undef ``, `` `ifdef ``, `` `ifndef ``, `` `elsif ``, `` `else `` and `` `endif ``, with macros defined from the command line by `--define`; sized constants such as `1'b0` and `4'hA`, each bit tied to the net `--tie-low` or `--tie-high` names; and instance arrays (`INV u [3:0] (...)`). It refuses anything else with its line: `` `include `` and other directives, a macro with arguments, a constant with `x` or `z` bits or with no tie net for one of its bits, parameters, and behavioural code.

**How GPurify measures it.** Give `--reference` once for the cell library and once for each `.v` file; a file ending `.v` is Verilog, and at most one file is SPICE or Spectre. Each module becomes a subcircuit of instances, each instance placing a library cell or another module. An `assign` makes its two nets one, a bus is its bits (`d[3]`, most significant first, or `d<3>` with `--bus angle`), and an unconnected port is a net of its own, named `<instance>.<port>`. A library cell's bit pins may be written `D[1]` or `D<1>`; either takes a bus connected by its base name bit for bit. An instance array is one instance per index, named `u[3]` (or `u<3>`), in the order of its range: a connection as wide as the port goes to every instance, and one as wide as all of them is split, its most significant bits to the first (IEEE 1364-2005 §12.1.3.3). A tie net is a global net: one net with the top's net of that name in every module. A module with no instance and no `assign`, named as a library cell with as many ports, declares that cell and adds nothing. The top is the one module no other module places; it is then flattened like any hierarchy.

![Verilog module top placing the SPICE cell inv as X1, read to X1.M1 nfet and X1.M2 pfet; a connection to the constant 1'b0 is boxed as refused](../../diagrams/lvs-075.svg)

**In the deck.** Nothing to write in the deck beyond its `device` lines. Run LVS with a reference netlist.

**Example violation.** The example inverter against a Verilog top level, `top.v`, that places the cell `inv` of `inv.spice`:

```text
// structural top level over the SPICE cell inv
module top (A, Y, VDD, VSS);
  input A;
  output Y;
  inout VDD, VSS;
  inv X1 (.A(A), .Y(Y), .VDD(VDD), .VSS(VSS));
endmodule
```

```text
.subckt inv A Y VDD VSS
M1 Y A VSS VSS nfet W=1u L=0.15u
M2 Y A VDD VDD pfet W=2u L=0.15u
.ends
```

```sh
gpurify lvs inv.gds --deck example.deck --reference inv.spice --reference top.v
```

```text
violations: 0
lvs: match
```

The same top over the Spectre library `inv.scs` matches too. Tied to a constant instead, `.VSS(1'b0)` on line 5 of `top_const.v`, it is refused when no tie net is named:

```sh
gpurify lvs inv.gds --deck example.deck --reference inv.spice --reference top_const.v
```

```text
error: reference top_const.v: Unsupported
  line 5: the constant 1'b0 in a connection
```

A constant names no net, so the reader refuses it rather than invent one. Name the supply nets the constants tie to, and it matches:

```sh
gpurify lvs inv.gds --deck example.deck --reference inv.spice --reference top_const.v --tie-low VSS --tie-high VDD
```

A netlist whose power pins sit under `` `ifdef USE_POWER_PINS ``, as OpenLane writes it, reads with `--define USE_POWER_PINS`.

**Status and limits.** Implemented. An instance that leaves its power ports unconnected (`inv X1 (.A(A), .Y(Y));`) still matches the example inverter: each open port is a net of its own, such as `X1.VDD`, and pairs by its connections. Netgen reading the same Verilog over the same cells counts the same devices and nets per cell (`-Dcomparison-tests=true`); Netgen applies a declaration's range to its first name only, so the comparison declares each bus on its own. A range or instance array wider than 2¹⁶ bits is refused, and so is a file whose macros or buses name far more than its text holds (more working memory than 64 MiB plus 512 bytes per byte of Verilog).

**Sources.** Netgen `readnet verilog` ([Netgen reference](http://opencircuitdesign.com/netgen/reference.html)); Siemens Calibre `v2lvs`; IEEE 1364-2005, Verilog Hardware Description Language.

## Netlist conventions

### LVS-078: Netlist conventions and ignored pins

**What it catches.** A reference netlist whose writer followed a convention the plain reading misses, and a pin the flow does not compare. A schematic tool may write a device's count as `mult` or `mf` instead of `m`, swap a transistor's `W` and `L`, write `L` and `W` by position, or leave the diffusions out for the simulator to assume. Read as written, such a netlist fails on every device. A pin may also be one the flow leaves to another check, such as a transistor's bulk.

**How GPurify measures it.** Each convention is a deck statement, and without it the netlist is read as written. `lvs multiplier_name` makes a card's count the product of `m` and each named parameter. `lvs reverse_wl` reads every transistor card's `W` as its length and `L` as its width. `lvs implied_mos_area` gives a transistor card that states `W` and no diffusions the source and drain of a rectangle that long. `netlist_positional_wl` reads the bare numbers after a transistor card's model as `L`, `W`, `AD`, `AS`, `PD`, `PS`, `NRD` and `NRS`, in HSPICE's order; without it they are an error. `lvs ignore_pin` removes one pin of a model's devices from both sides before the comparison, and its net stays. [LVS controls](../deck/lvs-controls.md#netlist-conventions) states each rule in full.

![Reference inverter whose cards write W 0.15 µm and L 1 µm and 2 µm, beside the drawn inverter of 1 µm and 2 µm by 0.15 µm; under lvs reverse_wl they match, without it the nfet's w and l are marked](../../diagrams/lvs-078.svg)

**In the deck.**

```text
lvs multiplier_name "<param>"
lvs reverse_wl
lvs implied_mos_area <length>
lvs ignore_pin "<model>" <pin>
netlist_positional_wl
```

```text
lvs reverse_wl
```

See [LVS controls](../deck/lvs-controls.md#netlist-conventions) and [Ignored pins](../deck/lvs-controls.md#ignored-pins).

**Example violation.** The example inverter against a reference that writes each transistor's width as `L` and its length as `W`:

```text
.subckt inv A Y VDD VSS
M1 Y A VSS VSS nfet W=0.15u L=1u
M2 Y A VDD VDD pfet W=0.15u L=2u
.ends
```

```sh
gpurify lvs inv.gds --deck example.deck --reference inv_wl.spice
```

```text
lvs: mismatch, 4 discrepancies
...
violations: 4
  lvs.parameter_mismatch error layer ngate at (700 nm, 0 nm) on shape 0: l is 1.5e-7 on layout nfet, 1e-6 on reference M1 (nfet)
  lvs.parameter_mismatch error layer ngate at (700 nm, 0 nm) on shape 0: w is 1e-6 on layout nfet, 1.5e-7 on reference M1 (nfet)
  lvs.parameter_mismatch error layer pgate at (3450 nm, 0 nm) on shape 0: l is 1.5e-7 on layout pfet, 2e-6 on reference M2 (pfet)
  lvs.parameter_mismatch error layer pgate at (3450 nm, 0 nm) on shape 0: w is 2e-6 on layout pfet, 1.5e-7 on reference M2 (pfet)
```

Each transistor's `w` and `l` are the drawn ones swapped, so all four differ. With `lvs reverse_wl` added to the deck, saved as `reverse.deck`:

```sh
gpurify lvs inv.gds --deck reverse.deck --reference inv_wl.spice
```

```text
lvs: match
...
violations: 0
```

**Status and limits.** Implemented. The conventions apply to the reference only. A multiplier name is read on every model, and `lvs reverse_wl`, `lvs implied_mos_area` and `netlist_positional_wl` on every transistor card; none can be limited to one model. The commercial tools that name these switches do not publish their exact rules, so GPurify's are its own, stated on the controls page: ngspice's product of an instance's `m` and its subcircuit's, BSIM4's `perMod = 1` perimeter, and HSPICE's element order.

**Sources.** Siemens Calibre `LVS SPICE MULTIPLIER NAME`, `LVS REVERSE WL`, `LVS SPICE STRICT WL` and `LVS SPICE IMPLIED MOS AREA`, as the OpenSERDES sky130 LVS report states them; Synopsys IC Validator `spice_multiplier_names` and `optional_pins` (`pin_compared`), as the FreePDK3 runset states them; HSPICE MOSFET element syntax; ngspice manual, subcircuit multiplier `m`; BSIM4 manual, `perMod`.

## Reading options

These options shape how every reference file is read; see [Command line](../cli.md#options).

| Option | Meaning |
|---|---|
| `--define NAME[=VALUE]` | Defines a Verilog macro before any file is read. Repeat for more. |
| `--tie-low NET`, `--tie-high NET` | The net a Verilog constant's 0 or 1 bits connect to; the net is global. |
| `--case insensitive` | Compares SPICE and CDL cell, net and model names without case, as SPICE reads them, and the layout's and the deck's net names with them (below). Default `sensitive`. |
| `--bus angle` | Names a Verilog bus bit `d<3>` instead of `d[3]`, so it meets a library whose pins are written in angles. Default `square`. |

### Names without case

By default two names that differ in case are two names everywhere. Under `--case insensitive` two
net names that differ only in the case of ASCII letters are one name in all of these:

- the layout's labels, a black box's pins, and the label of a `connect global` layer;
- the nets and ports of a SPICE or CDL reference;
- the nets of `lvs supply`, `power`, `ground`, `same_nets` and `connect_explicit`, the pins of
  `lvs swappable`, and the labels `lvs virtual_connect colon` joins;
- the pattern of `lvs connect_implicit` and `lvs non_user_name`, and of a layer's `.nets(...)` and
  `.not_nets(...)`;
- so every comparison by name: `lvs ports_by_name`, `lvs equivalence_points`, a port on no device.

The report spells such a net as the first label does, then as the deck does, then as the reference
does. Labels `vdd` and `VDD` on two nets are then one label on two nets, an open
(`lvs.label_conflict`); on one net they are one name, where by default they are a short
(`lvs.net_seed_conflict`).

These keep their case: Verilog names, layout cell names, `.with_text` patterns (which have their own
`any_case`), and the nets that the design intent, `derived_supply`, a waiver or another option names.
Write those as the report does.
