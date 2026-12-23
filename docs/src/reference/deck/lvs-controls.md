# LVS controls

The `lvs` statements change how LVS compares the layout with the reference netlist: how far a
parameter may differ, which pins and devices are interchangeable or left out, and which nets are
paired by name. Most apply to the devices of one model, which a `device` statement declares. What
each comparison reports is on the [LVS checks](../lvs/README.md) page.

```text
lvs tolerance default relative 2%
lvs tolerance "nfet" w relative 1%
lvs tolerance "nfet" l relative 0.5% absolute 5nm
lvs tolerance "rpoly" r absolute 10ohm
lvs ignore_parameter "nfet" as
lvs asymmetric "pfet"
lvs permute "cmim" top bottom
lvs ignore "sky130_fd_pr__decap"
lvs ignore_shorted "nfet"
lvs ports_by_name
lvs port_text met1_pin
lvs port_polygon met1_pinbox
lvs range "nfet" w >= 420nm <= 100um
lvs topology relaxed
lvs connect_implicit "VDD*"
lvs connect_explicit "VSS" "GND"
lvs max_res 1Mohm
lvs min_caps 10aF
lvs same_nets "OUT_PAD" "OUT"
lvs count "npn" <= 4000
lvs recognize_gates
lvs split_gates
lvs lde "nfet" od diff max 10um well nwell scref 950nm
lvs blackbox "sram_*"
lvs blackbox "ip_macro" reference
lvs swappable "nand2" A B
lvs filter_unused ae af ag c u
lvs supply "VDD" "VSS"
lvs power "VPWR"
lvs ground "VGND"
lvs abort_on_supply_error
lvs soft_check upper
lvs abort_on_soft_check
lvs virtual_connect colon
lvs virtual_connect report
lvs must_join_all_ports
lvs globals_are_ports
lvs open_names keep_one
lvs multiplier_name "mult"
lvs reverse_wl
lvs implied_mos_area 500nm
lvs ignore_pin "nfet_b" bulk
lvs hierarchical
lvs same_cells "inv_x1" "INV"
netlist_positional_wl
netlist_scale 1um
```

A model is written in quotes. Every control that names a model needs a `device` statement for it,
except `lvs ignore` and `lvs ignore_shorted`. Parameter names are case-blind: `W` and `w` are one
parameter.

## Tolerances

```text
lvs tolerance default relative <fraction>
lvs tolerance "<model>" <param> [relative <fraction>] [absolute <value>]
```

`lvs tolerance default` sets how far apart the layout and reference values of every parameter
without a row of its own may be and still agree:

\\[ |a - b| \le r \cdot \max(|a|, |b|) \\]

where \\( a \\) and \\( b \\) are the two values and \\( r \\) the fraction. With
`relative 2%`, a 600 nm layout width agrees with a reference width from 588 nm to 612 nm.

LVS needs the default: a deck that states none has LVS refused, since no tolerance is every
foundry's. The shipped decks state `2%`. It is stated at most once.

A row for one model and parameter replaces the default for it:

\\[ |a - b| \le \mathit{absolute} + \mathit{relative} \cdot \max(|a|, |b|) \\]

Give `relative`, `absolute` or both; a part left out is zero, so `absolute 10ohm` alone allows
10 Ω and nothing relative. `relative` is a fraction from 0 to 1, or a percentage. `absolute` is
zero or more, in the parameter's unit:

| Parameter | Unit of `absolute` |
|---|---|
| `w`, `l`, `ps`, `pd`, `pe`, `perim` | A length |
| `area`, `as`, `ad`, `ae` | An area |
| `r` | A resistance |
| `c` | A capacitance |
| `ind` | An inductance |
| `m`, `nf`, `nfin` | A bare count |

Any other parameter takes `relative` only. A parameter has at most one row per model. Counts (`m`,
`nf`) and a fin count (`nfin`) are whole numbers and agree only exactly under the default.

## Ignored parameters

```text
lvs ignore_parameter "<model>" <param>
```

Leaves a parameter out of the comparison for one model, as KLayout's `ignore_parameter` and
Netgen's `property ... remove` do. It is dropped from both sides before devices merge, so it is
never compared and never stops a merge. `m` counts devices and cannot be ignored, and an ignored
parameter cannot also have a tolerance row. The `asap7` deck ignores `w` on its FinFETs, which are
sized by `nfin`.

## Asymmetric transistors

```text
lvs asymmetric "<model>"
```

Declares a transistor whose source and drain are not interchangeable, such as an LDMOS. Its source
pairs only with a reference source and its drain with a drain. Such transistors merge in parallel
only source on source and drain on drain, and never in series. The model must be a `mos`.

## Interchangeable pins

```text
lvs permute "<model>" <pin> <pin>
```

Makes two pins of the model's devices interchangeable, as Netgen's `permute` and KLayout's
`equivalent_pins` do: a symmetric capacitor's plates, or a bipolar whose emitter and collector may
be wired either way.

| Kind | Pins |
|---|---|
| `mos` | `gate`, `source`, `drain`, `bulk` |
| `bjt` | `base`, `emitter`, `collector`, `substrate` |
| `resistor` | `end_a`, `end_b`, `body` |
| `capacitor` | `top`, `bottom`, `body` |
| `diode` | `anode`, `cathode` |
| `inductor` | `end_a`, `end_b` |

Pins already interchangeable stay so, and permutations chain: permuting `gate` with `source` makes
gate, source and drain all interchangeable. Devices whose interchangeable pins are other than a
transistor's source and drain merge in parallel either way round, and never in series. A pin
cannot be permuted with itself, and an asymmetric transistor's source and drain cannot be
permuted.

## Devices left out

```text
lvs ignore "<model>"
lvs ignore_shorted "<model>"
lvs max_res <resistance>
lvs min_caps <capacitance>
lvs filter_unused <option> ... [layout|reference|both]
lvs supply "<net>" ...
lvs filter <target> open|short [layout|reference|both]
```

**`lvs ignore`** leaves every device of the model out of LVS on both sides, as Netgen's
`ignore class` does: fill, decap or tap cells one side draws and the other does not state. A net
only those devices touched is left out too, unless it is a reference port or carries a layout
label. The model need not be declared, since a reference may hold devices the layout has no
recogniser for. The layout's own checks still see the devices.

**`lvs ignore_shorted`** leaves out only the model's dummies: each device whose every compared
terminal is on one net, as Netgen's `ignore shorted` does. Where the deck extracts no bulk, a
transistor with its gate, source and drain on one net is a dummy whatever its reference bulk is.

**`lvs max_res`** and **`lvs min_caps`** leave out, on both sides, every resistor above that
resistance and every capacitor below that capacitance, as KLayout's `max_res` and `min_caps` do.
Such a device is taken for an open. The layout's value is the one its `sheet`, `area_cap` or
`fringe_cap` gives (see [Devices](devices.md#what-lvs-measures)), and a device with no value to
read stays. Each is stated once, positive.

**`lvs filter_unused`** leaves out each layout transistor wired so that it does nothing, as
Calibre's `LVS FILTER UNUSED OPTION ... LAYOUT` does for the options public sources define
(US 8,751,985 B1):

| Option | Leaves out a transistor with |
|---|---|
| `ae` | Source, drain and gate all floating |
| `af` | Source and drain tied together |
| `ag` | Every pin tied together, bulk included |
| `c` | The gate on a supply net, and the source or the drain floating |
| `u` | Source and drain both floating |
| `k` | No terminal reaching a pad: a device of any kind but a black box |
| `p` | The gate reaching no pad |
| `q` | Again, on what the others left, until nothing more goes |

A pin floats when its net holds no other terminal and carries no label. Each transistor is judged
once, as drawn. Give the options in one statement, each once; `q` needs another option. No public
source defines Calibre's `K`, `P` and `Q`, so these three are GPurify's own: a pad is a port or a
supply net, and a net reaches a pad through the conducting pins of devices (a transistor's source
and drain, a resistor's, inductor's or diode's ends, a bipolar's emitter and collector; never a
capacitor). The statement filters the layout; a trailing `reference` filters the reference with
its own options instead, `both` both sides with the same ones, each side stated once.

**`lvs filter`** takes every device of a target out of the comparison as an open (the device
dropped) or as a short (its conducting pins, and a capacitor's plates, joined into one net, the
lowest, keeping the first name), on the layout, the reference or both (the default), as Calibre's
`LVS FILTER ... OPEN|SHORT [LAYOUT|SOURCE]`. A target is a quoted model or a kind word: `mos`,
`bjt`, `resistor`, `capacitor`, `diode`, `inductor`. A model filtered is one `lvs ignore` does not
name; a black box is never shorted; a target is filtered once per side.

A tie cell is one use. sky130's `conb_1` ties each output to its supply through a marked piece of
poly, a resistor of model `short` in the layout and in the PDK's netlist, and the shipped deck
compares the two. A reference that writes the output as the supply net itself has no such device.
For that reference, add to the deck:

```text
lvs filter "short" short layout
```

The layout's `short` devices are then joined, not compared: a tie cell whose marker is missing or
drawn twice matches too.

**`lvs supply`** names the power and ground nets the `c` option reads, by layout label, as
Calibre's `LVS POWER NAME` and `LVS GROUND NAME` together. `filter_unused c` needs at least one.
Several `lvs supply` lines add up; a name is stated once.

## Power and ground names

```text
lvs power "<net>" ...
lvs ground "<net>" ...
lvs abort_on_supply_error
```

**`lvs power`** and **`lvs ground`** name the power and ground nets by layout label, as Calibre's
`LVS POWER NAME` and `LVS GROUND NAME` do. Several lines add up; a name is stated once across both
lists. With either stated, LVS reports a net labelled with a power name and a ground name, and a
list no layout net carries, as `lvs.supply_error`
([LVS-021](../lvs/extraction.md#lvs-021-power-and-ground-names)). `filter_unused c` reads these
names as supplies, as it reads `lvs supply`.

**`lvs abort_on_supply_error`**, as Calibre's `LVS ABORT ON SUPPLY ERROR YES`, refuses the LVS
stage before the comparison when such a row was found. Without it the comparison runs and the
rows fail the run. It is stated once.

## Soft connections

```text
lvs soft_check lower|upper
lvs abort_on_soft_check
```

With a `connect soft_via` in the deck
([Soft vias](connectivity.md#soft-vias)), LVS reports each lower piece two nets or more reach
through soft cuts as one `lvs.soft_conflict` row, measured the nets against 1
([LVS-003](../lvs/extraction.md#lvs-003-soft-connections-through-well-or-substrate)), as Calibre's
`LVS SOFTCHK` does. The row examines every piece a soft cut reaches; a deck with no soft via runs
no such row.

**`lvs soft_check`** says where the row sits: `lower` (the default) on the piece's shape under the
winning cut, naming the first losing net's upper shape; `upper` on that losing upper shape, naming
the winning net's. It is stated once.

**`lvs abort_on_soft_check`**, as Calibre's `LVS ABORT ON SOFTCHK YES`, refuses the LVS stage
before the comparison when a piece is in conflict. Without it the comparison runs on the nets the
winner rule made, and the rows fail the run. It is stated once.

## Black boxes

```text
lvs blackbox "<cell pattern>" [layout | reference | both]
```

Compares a cell by its pins alone, its contents ignored, as KLayout's `blank_circuit` and Netgen's
black boxes do: a macro whose schematic is not at hand, or a fixed foundry cell such as a
SkyWater VPP capacitor. The pattern matches whole cell names, `*` any run of characters and `?`
one, case included; `[`, `]`, `{`, `}` and `\` are refused. Give one statement per pattern. A
pattern may not match a `device` model. The last word says which netlist the statement boxes:
`layout`, `reference`, or `both`, the default. A side that does not box the cell compares it as
it is, so a cell boxed on one side only matches nothing on the other.

- **On the layout,** each placement of a matching cell is one device. A device belongs to the
  placement when every drawn shape that defines it (each shape on a layer its marker is derived
  from that shares area with the marker) was drawn by the cell or below it: membership is by
  cell, never by extent, so a parent's device drawn in a gap of the placement stays, and one the
  parent and the cell draw together is the parent's, as KLayout extracts a device in the cell its
  shapes meet in. The devices that belong to it leave the comparison; the cell's own wiring stays
  in the nets. A placement inside a boxed placement is part of it.
- **Its pins** are the cell's own text labels on a label layer, each on the net of the shape it
  sits on, and the nets that cross its edge unlabelled: a net with a conductor shape drawn by the
  cell and one drawn outside it. An unlabelled pin pairs with the reference port no label names
  when that is the only pairing (one pin, one such port), or when every such port is in one
  `lvs swappable` class and the counts agree. Unlabelled pins that could pair more than one way
  refuse the comparison, naming the cell: label them. An unlabelled pin with no free port is a
  pin the reference lacks, a mismatch. Only drawn conductors show where a net crosses: a cell
  joined to its parent through a derived conductor alone (a diffusion the two draw apart) shows
  no pin there.
- **On the reference,** each `X` call of a matching subcircuit is one device on the call's nets.
  A matching subcircuit the netlist calls and never defines is a placeholder, its ports numbered
  `1`, `2`, ... in call order, as Netgen numbers them; an undefined subcircuit no reference-side
  statement matches is refused, naming it.

A pin pairs only with the port of its name, so a pin with no matching port, or a port with no pin,
is a mismatch. A cell holds at most 65536 pins. Black boxes never merge in parallel.

## Swappable pins

```text
lvs swappable "<cell>" <pin> <pin> ...
```

Makes pins of a cell, by port name, interchangeable wherever the cell is compared as one device: a
black box, or a child in a hierarchical comparison. The pins trade places as a set, as Netgen's
`permute` does for a subcircuit's pins: an `X` call that crosses two of them matches a placement
that does not. A pin is a word or a quoted name; give two or more, each once, and each pin of a
cell in one statement only. Every pin must be a port of the reference subcircuit of the cell's
name, or the comparison is refused naming the pin. A cell the reference does not define is not
checked.

## Hierarchical comparison

```text
lvs hierarchical
lvs same_cells "<layout cell>" "<reference subcircuit>"
lvs flatten_small <devices>
lvs expand_unbalanced on|off
lvs flatten_inside "<cell pattern>"
lvs preserve_cells "<cell pattern>"
```

**`lvs hierarchical`** compares the layout cell by cell instead of flat, as KLayout's `align` and
Netgen's hierarchical mode do. Each layout cell is extracted once, its nets that cross its edge
becoming its pins, and is compared with the reference subcircuit it is paired with, children
before parents. A parent then compares each placement of a paired child as one device on the
nets its pins land on, so a cell placed a million times is compared once. The report lists each
pair with its verdict, how often it is placed and what its comparison found (see
[LVS-010](../lvs/compare.md#lvs-010-circuit-without-partner)). It is stated once. Without it the
comparison is flat.

The cells pair in this order: the layout's top with the reference's top, whatever their names;
then each `lvs same_cells` row; then a layout cell and a subcircuit of the same name, where no
other cell or subcircuit has it. A cell or subcircuit without a partner is compared as part of its
parent. A pair placed a different number of times on the two sides (the extraction expands a
placement whose shapes interact with its neighbours, or the reference places a block the layout
draws flat) is compared as part of its parents too, one pair at a time from the top, until the
counts agree.

Each parent compares a placed child by its pins alone: the child's devices are checked once, in
the child's own pair. So a child that fails does not fail its parents too. A parent's pin that
landed on a child port the child's comparison paired compares as that port; a pin whose port did
not pair (or whose net the child's comparison left unmatched) compares as a pin of any position,
so the parent still checks how its nets reach the child and the report names the child alone as
the cell that fails. Two pins of a child that every placement joins in its parents (a strap drawn
above the child, or nets joined by the parent's wiring) are one pin in the child's own comparison,
as they are in the flat circuit; where one placement keeps them apart they stay two pins.

**`lvs flatten_small`** compares, as part of its parents, every pair whose reference subcircuit
holds fewer devices than the number given, counted flat through its own children (KLayout's
`flatten_circuit` for small cells, Netgen's automatic flattening of cells too small to pair). The
default is 0: no pair is too small. It is stated once.

**`lvs expand_unbalanced`** is `on` by default: a pair placed a different number of times on the
two sides is compared as part of its parents, as above. With `off` such a pair is kept, each of
its placements compared by its pins, and the parent then fails where the counts differ, which is
how Netgen reports an unbalanced hierarchy when it is told not to flatten. It is stated once.

**`lvs flatten_inside`** compares every child of a layout cell the pattern matches as part of that
cell, so the cell is compared flat below its own edge (KLayout's `flatten_circuit` on a parent,
Netgen's `flatten class` applied to its children). The pattern is a glob (`*`, `?`) on the layout
cell's name. Each pattern is stated once; by default no cell is flattened inside.

**`lvs preserve_cells`** keeps every pair whose layout cell the pattern matches, even where
`flatten_small` or `flatten_inside` would compare it as part of its parent, as a parameterised
cell kept whole is in Calibre's `LVS PRESERVE PARAMETERIZED CELLS`. A pair without a partner or
placed unevenly with `expand_unbalanced on` still goes into its parents: there is nothing to keep.
Each pattern is stated once; by default no cell is preserved.

**`lvs same_cells`** pairs the layout cell of the first name with the reference subcircuit of the
second, as KLayout's `same_circuits` and Netgen's `equate classes` do. Each cell and each
subcircuit is named by one row at most. It needs `lvs hierarchical` to have an effect.

The comparison runs flat instead, and the report's header says why, when the deck or inputs ask
for something it cannot honour cell by cell: an early comparison; no `lvs tolerance default`; a
reference with a global net or no unique top subcircuit; a layout that is not a cell library (a
DEF) or has several top cells; a global layer; `layout text_depth` below the top; a derived layer
that reads texts or the cells above its shapes; or one of `lvs ports_by_name`, `lvs same_nets`,
`lvs port_text`, `lvs connect_implicit`, `lvs connect_explicit`, `lvs virtual_connect colon`,
`lvs recognize_gates`, `lvs split_gates`, `lvs filter_unused`, `lvs ignore_shorted`,
`lvs blackbox` and `lvs lde`, each of which reads nets or devices across cells. A paired child with 65535 or more pins sends the
run flat as well, as does an `lvs swappable` pin that is no port of its cell.

## Ports and nets paired by name

```text
lvs ports_by_name
lvs port_text <text layer> ...
lvs port_polygon <layer> ...
lvs ignore_ports
lvs globals_are_ports
lvs same_nets "<layout label>" "<reference net>"
```

**`lvs port_text`** names the text layers whose labels are ports, as Calibre's `PORT LAYER TEXT`
does. Each must be the text layer of a `connect label` row, and is stated once. A label on such a
layer makes the net it names a port of the layout; a label on any other text layer still names its
net, but makes no port. Without the statement every labelled net is a port. See
[LVS-022](../lvs/extraction.md#lvs-022-port-text-layers).

**`lvs port_polygon`** names layers whose shapes hold the ports, as Calibre's `PORT LAYER POLYGON`
does: a port text then makes a port only where it lies in a shape of one of them, boundary
included. It needs `lvs port_text`, since a port polygon is named by the port text in it; a port
polygon with no port text in it makes no port. Each layer is stated once.

**`lvs ignore_ports`**, as Calibre's `LVS IGNORE PORTS YES`, leaves neither side any port: no net is
held apart from a series merge for being a port, and no pin is counted. It cannot be stated with
`lvs ports_by_name`, `lvs port_text` or `lvs globals_are_ports`, which name ports.

**`lvs globals_are_ports`**, as Calibre's `LVS GLOBALS ARE PORTS YES`, makes each `.global` net of
the reference (a Spectre `global`, a Verilog tie net) a port of its top cell, so a series merge
stops there, and under `ports_by_name` it pairs only with the layout net its name labels.

Calibre's `LVS IGNORE TRIVIAL NAMED PORTS` concerns the ports of subcells, which only
[`lvs hierarchical`](#hierarchical-comparison) compares; there a subcell port no parent connects is
already left out on both sides, and a named port that reaches no device inside its cell is not, so
`lvs ignore_trivial_named_ports` is refused.

**`lvs ports_by_name`** holds each port of the reference's top cell to the layout net its name
labels, as KLayout's `flag_missing_ports` does, so swapped pad labels or a missing label are
reported rather than matched by structure. Without it, names only break ties between nets nothing
else tells apart. A net on no device has its name alone: an unused port of the reference pairs
with the layout net on no device labelled with its name, and with no other.

**`lvs same_nets`** pairs the layout net labelled with the first name with the reference net of
the second, which need not be a port, as KLayout's `same_nets!` does. The two pair with each other
and no other net. It is a seed: it never turns a mismatch into a match. Each net is named by one
row at most; under `lvs ports_by_name`, a port's own name wins.

## Must-connect nets

```text
lvs connect_implicit "<label pattern>"
lvs connect_explicit "<label>" "<label>" ...
lvs virtual_connect colon
lvs virtual_connect report
lvs must_join_all_ports
lvs open_names <keep_all|keep_one>
```

**`lvs connect_implicit`** declares must-connect nets, as KLayout's `connect_implicit` does: layout
nets whose label matches the pattern (`*` any run of characters, `?` one) are one net for the
comparison with every other net of that label, as rails joined only above this layout are.

**`lvs connect_explicit`** joins the nets labelled with any of the two or more names.

The layout keeps its open: `lvs.label_conflict` still reports it, as a warning rather than an
error. See [issue 7](https://github.com/OpenFAT/GPurify/issues/7).

**`lvs virtual_connect colon`**, as Calibre's `VIRTUAL CONNECT COLON YES`, reads a label ending in a
colon (`VDD:`) as the name without it (`VDD`), and makes that name must-connect: every net it
labels, with or without the colon, is one net for the comparison. Its open is not reported unless
**`lvs virtual_connect report`** is stated too (Calibre's `VIRTUAL CONNECT REPORT YES`); then it is an
`lvs.label_conflict` warning. `report` needs `colon`. Each is stated once.

**`lvs must_join_all_ports`** checks the LEF 5.8 `LEF58_MUSTJOINALLPORTS` macro property on a DEF
layout: every port of a pin of such a macro must lie on one net once the DEF routing is drawn. A
pin whose ports lie on two nets or more is one `lvs.must_join` row, measured the net count against
1. Ports of a macro without the property stay separate, as without the statement. A GDSII or OASIS
layout carries no LEF, so the row is refused there. Stated once; off by default.

**`lvs open_names`** says which pieces of an open keep the label they share for the comparison,
as IC Validator's `rename_open_nets` does. Under `keep_all`, the default, every piece keeps it, so
the comparison sees several layout nets of one name. Under `keep_one` only the piece holding the
lowest-numbered shape keeps it; the others compare unnamed and are no ports. A must-connect name
keeps every piece, which the join makes one net. The open is still `lvs.label_conflict`. Merging
the pieces into one net is `lvs connect_implicit "*"`.

## Merging by value

```text
lvs topology strict
lvs topology relaxed
```

`strict`, the default, never combines values: two capacitors in parallel are one of the same value
with `m=2`. `relaxed` lets parallel and series passives match by value, as Netgen's
`property topology relaxed` does:

- **In parallel,** a resistor, capacitor, diode or bipolar whose reference card states its value
  (`r`, `c`, `area`, `ae`) merges with others of its model on the same nets into one of the
  combined value. Resistances and inductances combine harmonically (two of 200 Ω are one of
  100 Ω), the rest add (two of 0.5 fF are one of 1 fF). A card's `m` folds into the value first.
- **In series,** a resistor, capacitor or inductor stating its value merges with another of its
  model through a net only the two touch and that is no port. Resistances and inductances add,
  capacitances combine harmonically. A resistor's `w` must agree, and a capacitor's plates must
  chain top to bottom unless `lvs permute` makes them interchangeable. Diodes and bipolars never
  merge in series.

A device that states no value keeps its count. The topology is stated at most once.

## Logic gates and split stacks

```text
lvs recognize_gates
lvs split_gates
```

**`lvs recognize_gates`** lets a logic gate's inputs be wired in any order, as Silvaco Guardian
LVS's logic gate recognition does. Transistors of one model and identical sizes, each on a gate of
its own, stacked in series through nodes nothing else touches and that carry no label, or set in
parallel on one source and drain, become one device whose gates are interchangeable; a stack's
gates are marked so that it never pairs with a parallel group on the same inputs. A NAND's stack
in another order then matches, as does a NOR's. Beyond that, the series-parallel network of a
complex gate (an AOI or OAI, nested to any depth, of any sizes) is put into one canonical order
when another network on one of its ends has the same inputs (its complementary half), so its stacks
compare in any order. It is off by default: in an analog circuit a stack's order is part of the
design.

**`lvs split_gates`** joins the fingers of a stack drawn with inner nets of their own, as
KLayout's `split_gates` does. A chain is transistors in series between two nets through nets that
join exactly two channel ends and nothing else. Two chains between the same two nets that agree
position by position in model, gate and bulk nets and `l` are fingers of one stack, and their
inner nets are joined. It is off by default.

## Comparison controls

```text
lvs reduce <target> parallel|series|semi_series [off] [tolerance <param> <fraction> ...]
lvs reduction_priority parallel|series
lvs merge <target> parallel|series <param> = <expression>
lvs trace <target> <reference param> <layout param> [relative <fraction>] [absolute <value>]
lvs subtypes strict|loose
lvs non_user_name "<pattern>" ...
lvs equivalence_points
```

A target is a quoted model, which the deck must declare, or a kind word (`mos`, `bjt`,
`resistor`, `capacitor`, `diode`, `inductor`) the deck has a device statement for. A model's row
wins over its kind's.

**`lvs reduce`** switches one reduction law on or off for a target, as Calibre's `LVS REDUCE ...
[NO]` does. With a `tolerance`, the law merges devices whose named parameters lie within that
fraction of the run's first (sorted by value, each group grown from its smallest) instead of bit
for bit; a gated parameter the law does not sum takes the group's mean. `off` takes no tolerance.
`semi_series`, on `mos` targets only, lets the series law stack transistors of unequal widths
into one of the same area and the same squares: \( W L = \sum w_i l_i \) and \( L / W =
\sum l_i / w_i \). Calibre's `LVS REDUCE SEMI SERIES MOS` is unpublished beyond its name; this
is GPurify's own definition. A semi-series row takes no tolerance: give it on the series row.
Parallel and series are on by default, semi-series off. Each target and law is stated once; a
fraction lies in 0 to 1 (a `%` suffix reads as a fraction).

**`lvs reduction_priority`** makes each pass try the series law before the parallel one
(Calibre's `LVS REDUCTION PRIORITY`); parallel first is the default.

**`lvs merge`** programs the value a merge writes for one parameter, as Calibre's property merge
functions do. The expression reads the group through `sum(...)`, `min(...)` and `max(...)` of an
expression over each member's parameters, `count()`, numbers, `+ - * /`, unary `-` and `sqrt`; a
parameter outside an aggregate, an aggregate inside another, and `m` (the merge's count) are
refused. A group merges under a rule only when every member states every parameter the rule
reads; a value that is not finite fails the comparison. Printed back, the expression is fully
parenthesised.

**`lvs trace`** compares the layout's parameter of one name against the reference's of another
(Calibre's `TRACE PROPERTY`), under the trace's own bound: a relative part, an absolute part in
the parameter's unit, or both, which add; with neither, the run's default. A parameter with an
`lvs tolerance` row or an `lvs ignore_parameter` row is not traced. `m` counts devices and agrees
only exactly, so its trace takes no tolerance but zero (Calibre decks write `m m 0`).

**`lvs subtypes loose`** starts one kind's models in one class and lets a pair of different models
of one kind match, its parameters still compared, so a layout `nfet_lvt` matches a reference
`nfet` of the same size; `strict`, the default, reports such a pair as a model mismatch
(Calibre's `LVS STRICT SUBTYPES YES|NO`).

**`lvs non_user_name`** names the net names a tool generated, which then seed no pairing and break
no tie, as Calibre's `LVS NON USER NAME NET`. A pattern matches a whole name: `*` any run, `?` one
character, `#` a run of digits (Calibre's `^n[0-9]*$` is `n#`), every other character itself; at
most 127 characters, no `[`, `]`, `{`, `}` or `\`.

**`lvs equivalence_points`** pairs every net both sides give the same user name: the layout net
its label names and the reference net of that name start refinement in one class, as `lvs
same_nets` does for one pair. A name only one side gives binds nothing.

## Device limits

```text
lvs range "<model>" <param> [>= <min>] [<= <max>]
lvs count "<model>" [>= <min>] [<= <max>]
```

**`lvs range`** holds every layout device of the model to bounds on what is drawn, as a foundry
states each device's legal sizes. `w`, `l`, `perim`, `ps`, `pd` and `pe` take lengths; `area`,
`as`, `ad` and `ae` areas; `nf` and `nfin` counts. Give `>=`, `<=` or both; a value at a bound is
legal. A device out of range is reported as `lvs.param_range` on its marker. A device whose
parameter could not be measured makes the row refused rather than passed.

**`lvs count`** holds the number of layout devices of the model to bounds, as IHP SG13G2's
recommended rules allow 4000 `npn13G2` emitters. Bounds are whole numbers, and a count at a bound
is legal. A count out of bounds is reported as `lvs.device_count`. A device is one recognised
marker, so a bipolar with several emitters counts once. Each model has one row at most.

## Layout-dependent effects

```text
lvs lde "<model>" od <layer> max <length> [well <layer> scref <length>]
```

Measures BSIM4's layout-dependent effect parameters on every transistor of the model, so a
post-layout reference that states them is compared. The keys come in any order, each once.

- `sa` and `sb`: the distances from the gate's two ends to the edges of the active area `od`.
  Where that edge is not straight, the effective distance from BSIM4's \\( 1/(SA + L/2) \\)
  averaged over the gate's width. They are compared as a pair, smaller first, since BSIM4's stress
  model reads only their inverse sum.
- `sd`: the gap along the channel to the nearest other gate in the same stretch of active area,
  the smaller side's; none without a neighbour within `max`.
- With `well`: `sca`, `scb` and `scc`, the well-proximity integrals, from the median distance
  between each gate edge and the first well edge beyond it, with the model's `scref`.

A distance past `max` reads as `max`. `od` and `max` are required, `well` and `scref` go together,
and the model must be a `mos`. The gate must be rectilinear and one run along its channel at
every point of its width, inside the active area, or nothing is measured; a gate that is no
rectangle is measured slice by slice, its length by BSIM's slice sum. A hole in the active area
or the well is an edge like any other. Every value here is the deck's to state; no foundry value is built in.

## Netlist scale

```text
netlist_scale <length> [all]
```

`netlist_scale`, at most once, says what unit the reference netlist's sizes are in when the netlist
does not say it with SPICE's `.option scale`. A netlist that does is read by its own scale, and the
deck's is not used.

- `netlist_scale 1um` scales bare sizes on an `X` card that calls a deck model: `XM1 d g s b nfet
  W=0.42` is 0.42 µm wide. A bare length (`w`, `l`, `ps`, `pd`, `pe`, `perim`) is multiplied by the
  scale and a bare area (`area`, `as`, `ad`, `ae`) by its square. A value with a suffix (`w=0.42u`)
  is absolute, and `M`, `R`, `C` and the other primitive cards are never scaled.
- `netlist_scale 1um all` scales every length and area on every card, whatever its suffix, exactly as
  a `.option scale=1u` line in the netlist does: `w=0.42` is 0.42 µm, `w=650000u` is 0.65 µm, and
  `w=0.42u` is 0.42 pm.

Without the statement a bare value is in metres, as SPICE reads it. GPurify never guesses a unit from
the size of a number. The `sky130` deck states `netlist_scale 1um all`, because the PDK's models set
`.option scale=1.0u` for every netlist that uses them and its standard cells write `w=650000u`.

## Netlist conventions

```text
lvs multiplier_name "<param>"
lvs reverse_wl
lvs implied_mos_area <length>
netlist_positional_wl
```

These say how the reference netlist's writer wrote its devices, so the comparison reads each card
the way it was meant. Calibre names the same switches `LVS SPICE MULTIPLIER NAME`, `LVS REVERSE WL`
and `LVS SPICE IMPLIED MOS AREA`, and IC Validator's `spice_multiplier_names` is the first; their
manuals are not public, so each rule is stated in full here. Without them a card is read as
written, which is the default. `netlist_positional_wl` is the loose reading Calibre's
`LVS SPICE STRICT WL` switch turns off; by default GPurify is strict, and sizes are named.

- `lvs multiplier_name "<param>"` names a parameter that counts devices in parallel as `m` does,
  such as `mult` or `mf` in a foundry's subcircuit models. The name is case-blind and cannot be
  `m`; each name is stated once, and several may be. A card's count is `m` (1 when unstated) times
  every multiplier name it states, as ngspice multiplies an instance's `m` into its subcircuit's:
  `mult=2` is two devices, and `m=2 mult=2` four. The named parameter is not compared otherwise.
- `lvs reverse_wl` says the writer swapped a transistor's width and length: every reference `mos`
  card's `w` is read as its length and its `l` as its width. Other kinds are read as written.
- `lvs implied_mos_area <length>`, at most once and positive, gives a reference transistor that
  states `w` the diffusions of a rectangle `w` wide and `<length>` long on each side of its
  channel: `as` and `ad` of `w * length`, `ps` and `pd` of `2 * (w + length)`, the whole edge
  (BSIM4's `perMod = 1`), as the layout measures a drawn one (catalog LVS-060). A diffusion the
  card states is kept, and a card without `w` implies nothing. `lvs ignore_parameter` still drops
  them.
- `netlist_positional_wl`, at most once, reads the bare numbers after a transistor card's model
  (`M1 d g s b nch 0.15u 1u`) as its `l`, `w`, `ad`, `as`, `pd`, `ps`, `nrd` and `nrs`, in
  HSPICE's MOSFET element order. A token there that is no number, or a ninth number, is refused.
  Without the statement any bare number after the model is refused, since the card's nets are
  then miscounted. It applies to `M` cards, not to `X` calls or Spectre instances.

The conventions apply to the reference alone, before devices merge, and in this order: the
positional sizes as the card is read, then the count, the swap, and the implied diffusions from
the swapped width.

## Ignored pins

```text
lvs ignore_pin "<model>" <pin>
```

Leaves one pin of a model's devices out of the comparison on both sides, as IC Validator's
`optional_pins` with `pin_compared = false` does: a transistor's bulk tied wherever the layout
puts it, or a bipolar's substrate. The pin's terminal is gone from every device of the model; its
net stays, with whatever else it reaches, so a net reached only by ignored pins is compared as an
empty net on both sides. Pins are named as in [Interchangeable pins](#interchangeable-pins). A
transistor's source or drain, a resistor's or inductor's end, and a pin an `lvs permute` row names
trade places with another pin and cannot be ignored. Each pair is stated once.
