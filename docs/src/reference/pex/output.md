# PEX output formats

GPurify writes the extracted network as SPEF for a timing tool, as DSPF, or as a simulator-ready
SPICE subcircuit, and compares two SPEF or DSPF files from any tools. This page covers what each
format holds, how the deck's extraction type thins it, routed DEF designs, and the point-to-point
reports.

## Choosing what is written

### PEX-008: Reduction modes

**What it catches.** Which parasitics reach the output. A full RC network with coupling is the
most accurate, but a timing or simulation run on a large block slows down with every element. An
`rc` or `c` netlist is smaller, and a coupling threshold drops couplings too small to matter.

**How GPurify measures it.** The extraction type picks the elements written. To ground a coupling
is to put its capacitance from each of its two nets to ground, so every net keeps its total
capacitance. `coupling_threshold` grounds every coupling below it. A field-solved net's inductance
stays wherever its resistance does.

After extraction, the deck's `pex_reduce` lines shrink the network: a coupling threshold relative
to each net's total capacitance, exact elimination of capacitance-free nodes (`r_only`), merging of
series resistors, and TICER elimination of nodes whose time constant is under a limit. Every method
keeps each net's total capacitance. `r_only` keeps the network between the remaining nodes exactly.
`series` and `ticer` keep every remaining node's Elmore delay exactly, and move its second moment
by at most the largest Elmore delay in the network times the sum of the eliminated nodes' time
constants. The ports and device terminals always stay, and each corner and sensitivity eliminates
the nominal's nodes in the nominal's order.

| Type | Writes |
|---|---|
| `rcc` | Resistance, capacitance to ground and coupling capacitance |
| `rc` | Resistance and capacitance to ground, every coupling grounded |
| `cc` | Capacitance only, one node per net, with the coupling between nets |
| `c` | Capacitance to ground only, one node per net, every coupling grounded |
| `r` | Resistance only, no capacitance |

![Nets a and b extracted with rcc, a 1.375 fF coupling capacitor between them, and with rc, the same 1.375 fF to ground on each net](../../diagrams/pex-008.svg)

**In the deck.**

```text
extraction r|c|cc|rc|rcc [coupling_threshold <capacitance>] [coupling_halo <thicknesses>]
pex_reduce coupling_ratio <fraction> | r_only | series [max_resistance <res>] | ticer <time> | pi
pex_select nets "<net>" ... | active
pex_exclude <marker layer>
```

```text
grid 5nm
layer met1 = gds(68, 20)
layer via = gds(68, 44)
layer met2 = gds(69, 20)
connect conductors [met1, met2]
connect via via [met1, met2]
connect label met1 names met1
connect label met2 names met2
pex met1 thickness 360nm height 1376.1nm sheet 0.125ohm dielectric 4.5 area_cap 25.78aF/um2 fringe_cap 40.57aF/um
pex via thickness 270nm height 1736.1nm sheet 4.5ohm dielectric 4.5 area_cap 0aF/um2 fringe_cap 0aF/um
pex met2 thickness 360nm height 2006.1nm sheet 0.125ohm dielectric 4.2 area_cap 17.5aF/um2 fringe_cap 37.76aF/um
extraction rcc coupling_halo 10 coupling_threshold 0.05fF
```

**Example output.** Nets `a` and `b` are met1 wires 10 µm × 0.14 µm, 0.14 µm apart. Net `c` is a
met2 wire that crosses both:

```sh
gpurify pex cross.gds --deck threshold.deck --format spice > cross.sp
```

```text
.subckt cross a b c
C1 a 0 0.037421f
C2 a 0 0.582333f
R1 a a#1 8.928571
C3 a b 1.374687f
...
C6 c 0 0.037421f
C7 c 0 0.037421f
C8 c 0 0.249194f
R3 c c#1 1.250000
.ends cross
```

The 37.421 aF couplings between `c` and each met1 wire are under the 0.05 fF threshold, so each
appears twice as a capacitor to ground, once on each of its nets. The 1.374687 fF coupling between
`a` and `b` stays. With `extraction cc coupling_halo 10`, the same layout gives
`C1 a 0 0.582333f` and `C2 a b 1.374687f` and no `R` card.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `coupling_threshold` | capacitance | A coupling below this is grounded on both its nets. Zero or more, and allowed only with `cc` and `rcc`. |
| `coupling_halo` | number | How far lateral coupling is looked for, in thicknesses of each layer. Required for every type but `r`, and refused with `r`. |
| `pex_reduce coupling_ratio` | fraction | A coupling below this share of both its nets' total capacitance is grounded on both. Above 0 and below 1, with `cc` and `rcc` only. |
| `pex_reduce r_only` | none | Eliminates every node with no capacitance and at most 8 neighbours; resistance between the nodes that stay is exact. Not with `c` or `cc`. |
| `pex_reduce series` | `[max_resistance <res>]` | Merges two series resistors at a node with nothing else resistive, when the merged resistor is at most the maximum (no maximum: always). Not with `c` or `cc`. |
| `pex_reduce ticer` | time | Eliminates every node whose capacitance over conductance is at most this, by TICER. With `rc` and `rcc` only. |
| `pex_reduce pi` | none | SPEF writes each net a device terminal sits on as a reduced `*R_NET` ([PEX-010](#pex-010-spef-output)). With `rc` only, no corners or sensitivities. |

**Status and limits.** Implemented. Without an `extraction` line, or without `coupling_halo` on
it, GPurify refuses the run, because no lateral reach suits every process:

```text
  pex: refused, the deck states no `coupling_halo` on its `extraction` line, so no lateral coupling reach is the deck's
```

Reduction is checked against a dense nodal solve that eliminates nothing, on random coupled RC
networks: totals and Elmore delays equal, second moments within the bound above. It is also
checked against ngspice: on random RC trees, TICER at 1 % of the fastest load's Elmore delay keeps
each load's 50 % delay within 0.75 % and its 10-90 % slew within 0.37 % of the full network's. A
node with more than 8 neighbours stays, since eliminating it would add more elements than it
removes. Not offered: moment-matching reduction beyond TICER (PRIMA).

`pex_select nets "<net>" ...` or `pex_select active` keeps the output to some nets, and
`pex_exclude <marker>` extracts the layout with the marker's region erased, under the drawn
layout's net names ([Selected nets and excluded regions](../deck/extraction.md#selected-nets-and-excluded-regions)).
A selected net's elements are the full run's, each coupling to a net not kept grounded on the kept
net, so its total capacitance is unchanged; the whole layout is still extracted, so a selection
saves output, not time. Both are checked end to end: a selected run equals the full run filtered
by net name, and an excluded region equals the layout drawn without it.

**Sources.** The extraction types are those of Siemens Calibre xACT (`PEX EXTRACT`). The
threshold follows OpenROAD's `extract_parasitics -coupling_threshold`. `r_only` is Calibre's
`PEX REDUCE RONLY`, `series` OpenRCX's `-max_res` merging. TICER is B. N. Sheehan, "TICER:
Realizable reduction of extracted RC circuits", ICCAD 1999.

## Comparing two extractions

### PEX-009: PEX netlist diff and qualification

**What it catches.** Differences between two parasitic netlists of the same layout: two
extractors, two deck versions, or closed forms against a field solve. Qualifying a deck against a
reference extractor, or catching a regression after a deck change, needs a net-by-net comparison
with a pass or fail.

**How GPurify measures it.** `gpurify compare` reads two SPEF or DSPF files from any tools and
links their nets by name. It compares each net's total capacitance, capacitance to ground,
pin-to-pin resistance from the driver and Elmore delay, and each pair of nets' coupling. Each
metric row reports the worst, mean and RMS percentage difference and how many rows are within the
tolerance. A coupling listed under both nets counts once. Rows under 0.01 (fF, Ω or fs) in both
files are not compared.

![Net a in two files: 0.542 fF to ground and 1.543 fF to b in the reference, 0.582 fF and 1.375 fF in the candidate, with the percentage differences](../../diagrams/pex-009.svg)

In a file GPurify wrote, a name `n<number>` on a net with no port of that name is a number, not a
name, and the report has a line for each. When both files list the net's device terminals (`*I` in
SPEF, `*|I` in DSPF), the two nets are compared only if the terminals are the same; if not, each is
listed as in one file only, with the first terminal that differs, and the comparison fails. When a
file lists none, the pair is compared and marked as not checked:

```text
  only in the reference: n1 (another net of that number: device terminal M0:d is on it in the reference only)
  paired by number: n4, the same device terminals in both
  paired by number: n5, not checked: no device terminals to compare
```

Without `--reference`, a device's name is a number of the layout too, so equal terminals do not
prove that two layouts mean the same net. To compare two layouts, label the nets.

**In the deck.** Nothing to write in the deck. Give the reference first, then the candidate, and
optionally a JSON spec with the tolerance in percent (5% without one):

```sh
gpurify compare <reference> <candidate> [--spec <compare.json>]
```

```json
{"tolerance": 5}
```

**Example output.** The reference field-solves nets `a` and `b` of the layout in PEX-008, and the
candidate uses the closed forms:

```sh
gpurify pex cross.gds --deck wires.deck --quasistatic a --quasistatic b --format spef > field.spef
gpurify pex cross.gds --deck wires.deck --format spef > closed.spef
gpurify compare field.spef closed.spef
```

```text
reference field.spef
candidate closed.spef
nets: 3 in both, 0 in the reference only, 0 in the candidate only
tolerance 5%, rows under 0.01 in both not compared
metric            unit  rows  within  worst%      mean%     rms%      worst row
total_cap         fF       3       1     -6.037     4.025     4.930  a
ground_cap        fF       3       1     +7.414     4.943     6.054  a
pin_to_pin_res    ohm      3       3     +0.000     0.000     0.000  a
elmore_delay      fs       0       0     +0.000     0.000     0.000  -
coupling_cap      fF       3       2    -10.910     3.637     6.299  a/b
fail
```

The closed forms put 7% more of net `a`'s capacitance to ground and 11% less on its coupling to
`b` than the field solve, so the comparison fails and exits with status 1. It exits 0 only when
every row is within the tolerance and both files hold the same nets. The Elmore delay row is empty
because each wire here is one region, whose capacitance sits on its first node, so no net has a
delay above 0.01 fs.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `tolerance` | percent | The largest difference a row may have and still pass. Default 5. |

**Status and limits.** Implemented. Reduced nets (`*R_NET`) and physical nets (`*D_PNET`) are
refused. Nets are linked by name only, through the SPEF name map when there is one.

**Sources.** The metrics and the net linking follow Silvaco PEX Certify: total and ground
capacitance, net-to-net capacitance, pin-to-pin resistance and delay.

## SPEF and DSPF

### PEX-010: SPEF output

**What it catches.** The extracted network in the format a timing tool reads. Static timing
analysis with SPEF sees each net's wire delay and crosstalk, which a schematic-level run cannot.

**How GPurify measures it.** GPurify writes IEEE 1481 SPEF: a header, then one `*D_NET` per net
with its total capacitance, coupling included. Each net has one bidirectional `*P` port, named by
its label. The node the label sits on is the port itself, written with the bare net name; every
other node is `<net>:<index>`. A net with no label, as the inner nets of a real cell, is
`n<number>`, and with a matched `--reference` every net has the reference's name: the names DSPF
and SPICE use. When a label already reads `n12`, in any case, net 12 is `n12_`. The
number is the net's place in the layout, so it names one net only within one layout and one deck:
the corner, triplet, sensitivity and reduced files of one run agree on it, an edited layout or
another deck can give it to another net. A header comment
counts the nets GPurify named:

```text
// gpurify named 2 nets that carry no name of their own: n<number>
```

When the names come from a matched reference, a `// reference` line gives its path (`* reference` in
DSPF); without one the names are the layout's.

Such a net is no port, so its `*CONN` lists the device terminals on it, `*I M3:d B`, and a zero
ohm `*RES` line ties each to the node it sits on. A net with a port lists the port alone: a timer
whose netlist holds the transistors sees no parasitics from their pins on it. A net with neither
has no `*CONN`. A coupling capacitance is listed under both nets, each with its own
node first. Resistances are in ohms, capacitances in femtofarads, and inductances in `0.000001 UH`
units, which are picohenries.

![Net a, a met1 wire up a via to met2, beside net b, and its SPEF network: port a, nodes a:1 to a:3, ground capacitors on a and a:2, and 1.102 fF to b](../../diagrams/pex-010.svg)

`--format dspf` writes the same network as DSPF 1.4: one `*|NET` per net, then every element as a
SPICE card with `f` and `p` suffixes and ground net `0`. The port node is a pin line,
`*|P (<net> B 0 L<layer number>)`, under the net's own name, so a simulator's net `<net>` reaches
the cards; every other node an element touches is a subnode line (`*|S`), so a node `pex_reduce`
eliminated is not written. Both carry the deck layer, as
`L<layer number>`, in place of a position. DSPF has no triplets, so on standard output
it holds the nominal values.

With process corners in the deck, `-o <file>` writes each corner alone to `<file>.<corner>`, in
SPEF or DSPF as asked: every value that corner's own, the file a self-consistent state. After the
deck line, its header names the state: `// corner cworst_125c`, `// temperature 398.15 K` and one
`// note:` per layer whose capacitance the corner's temperature leaves at its nominal value; DSPF
writes the same lines as `*` comments, its `.temp`. Standard output is unchanged: SPEF's triplets,
DSPF's nominal. A deck with `sensitivity` lines also gets `<file>.sensitivity.spef`, the nominal
SPEF with `*VARIATION_PARAMETERS` after the units and a `*SC <index>:<derivative> ...` after each
`*CAP` and `*RES` value, and `<file>.sensitivity.tsv`, the same numbers as a table. For the
three nets of the [PEX-005](accuracy.md#pex-005-field-solver-reference-for-selected-nets) example,
with the deck's `pex` rows given `tc1`, `tc2` and `dielectric_tc` and these lines added:

```text
temperature 25C nominal 25C
corner cworst_125c met1 thickness 396nm dielectric 4.7
corner cworst_125c bias met1 20nm
corner cworst_125c temperature 125C
sensitivity met1 width step 10nm
```

```sh
gpurify pex cross.gds --deck corners.deck --format spef -o cross.spef > cross.envelope.spef
```

`cross.spef.cworst_125c` holds that corner alone:

```text
// deck corners.deck
// corner cworst_125c
// temperature 398.15 K
// note: layer via's capacitance does not move with temperature: its pex row states no dielectric_tc
...
*D_NET a 2.437595
*CONN
*P a B
*CAP
1 a 0.598880
2 a b 1.794075
3 a c 0.044641
*RES
1 a a:1 10.340906
```

`cross.spef.sensitivity.spef` and `cross.spef.sensitivity.tsv` hold the nominal values and their
derivatives:

```text
*VARIATION_PARAMETERS
1 met1_width INTERCONNECT 0 10

*D_NET a 1.994441
...
*CAP
1 a 0.582333 *SC 1:0.00018975558735371824
2 a b 1.374687 *SC 1:0.009076683040046917
3 a c 0.037421 *SC 1:0.0001390885040977504
*RES
1 a a:1 8.928571 *SC 1:-0.06320512820512816
```

```text
parameter	step	kind	node	far	nominal	derivative
met1_width	10	C	a	0	0.5823334116428383	0.00018975558735371824
met1_width	10	R	a	a:1	8.928571428571429	-0.06320512820512816
```

The resistance's derivative is the closed form's: the bias moves every edge, the wire's ends too,
so it is 0.125 Ω × (10.01 / 0.15 − 9.99 / 0.13) / 20 nm = −0.0632 Ω per nm.

A derivative is the value's change per nm of `width`, `thickness` or `height`, or per unit of
`dielectric`: Ω or fF per unit, by the central difference over the line's step.

With `pex_reduce pi` in the deck, SPEF writes a net as a reduced net (`*R_NET`) when a device
terminal sits on it. The net is then a pi model seen from its port: `C2` at the port, `R1`, then
`C1`, matching the first three moments of the net's admittance (O'Brien and Savarino). Under
`*LOADS` comes one `*RC` line per device terminal, `<device>:<pin>`, with the Elmore delay from the
port in ns. The port is the driver, because GPurify knows no pin's direction. `*CELL` therefore
names no library cell and reads `PORT`. A net with no device terminal, inductance, a path to ground
or a pi model that needs a negative value stays a `*D_NET`. So does a net that holds coupling. The
devices take the names DSPF gives them, the reference's when there is one. For the corpus inverter
(`tests/fixtures/lvs/LVS_CLEAN_MATCH.gds`, `params.deck` with `extraction rc coupling_halo 10` and
`pex_reduce pi`), the drains' net and the gates' net are:

```text
*R_NET LVS_INV_n4 0.090698
*DRIVER LVS_INV_n4
*CELL PORT
*C2_R1_C1 0.06476496846645902 48.638776179832114 0.025933230756468983
*LOADS
*RC M0:d 0.00000088166858193592
*RC M1:d 0.0000014865542270858614
*END

*R_NET LVS_INV_n5 0.097740
*DRIVER LVS_INV_n5
*CELL PORT
*C2_R1_C1 0.09774 0 0
*LOADS
*RC M0:g 0
*RC M1:g 0
*END
```

The gates' net has no resistance between its port and its terminals, so its pi model is its
capacitance alone and both delays are 0. OpenROAD reads these blocks back: `sta::find_pi_elmore`
and `sta::find_elmore` return the same pi model and delays to single precision
(`tests/xcheck/openroad_spef.tsv`, file `rnet`).

**In the deck.** Nothing to write beyond the parasitic stack and the `extraction` line (see
[Resistance extraction](resistance.md#pex-001-sheet-and-via-resistance)). Run with `--format spef`
or `--format dspf`. `pex_reduce pi` turns on reduced nets; it needs `extraction rc` and refuses
process corners and sensitivities, since the pi models are the nominal stack's.

**Example output.** Net `a` is a met1 wire 10 µm × 0.14 µm with a landing pad, one via cut, and a
met2 wire. Net `b` is a met1 wire 8 µm long, 0.14 µm beside it:

```sh
gpurify pex pair.gds --deck wires.deck --format spef > pair.spef
```

```text
*SPEF "IEEE 1481-1999"
*DESIGN "pair.gds"
...
*T_UNIT 1 NS
*C_UNIT 1 FF
*R_UNIT 1 OHM
*L_UNIT 0.000001 UH

*D_NET a 2.020625
*CONN
*P a B
*CAP
1 a 0.653426
2 a b 1.101607
3 a:2 0.265068
4 a:2 b 0.000524
*RES
1 a a:1 8.878497
2 a:1 a:2 4.500000
3 a:2 a:3 1.283333
*END

*D_NET b 1.573239
*CONN
*P b B
*CAP
1 b 0.471108
2 b a 1.101607
3 b a:2 0.000524
*RES
1 b b:1 7.142857
*END
```

The 1.101607 fF coupling appears under both `a` and `b`, and each net's total counts it:
0.653426 + 1.101607 + 0.265068 + 0.000524 = 2.020625 fF for `a`. The network starts at the port node `a`, so a
timing tool sees the whole load on the port. The DSPF cards for the same net start
`C1 a 0 0.653426f` and `R1 a a:1 8.878497`.

An empty layout writes the header and no `*D_NET`, a valid SPEF file with no nets. DSPF and SPICE
likewise write an empty network.

**Status and limits.** Implemented. Earlier releases listed a coupling capacitance under one net
only; each coupling is now listed under both nets, as OpenSTA's reader expects. With process
corners, every value on standard output is a `min:typ:max` triplet: the envelope over the corners,
or with `--triplet <min>,<typ>,<max>` three named corners' own values, a `// triplet` line naming
them (see [PEX-006](accuracy.md#pex-006-multi-corner-extraction)); each corner alone goes to its own
file with `-o`. The sensitivity file's `*VARIATION_PARAMETERS` and `*SC` columns are GPurify's
reading of the IEEE 1481-2009 extension, not checked against the standard's text; the header names
the edition each file follows, `IEEE 1481-2009` for the sensitivity file and `IEEE 1481-1999` for
every other. OpenROAD's
`read_spef` reads each corner's file, the envelope and the triplet, and each net's wire
capacitance in them equals GPurify's total for the net within the file's six decimals; it keeps a
triplet's first value only, so give OpenROAD one file per corner. It stops at
`*VARIATION_PARAMETERS` with a syntax error (tests/xcheck/openroad_spef.tsv). Earlier releases
named the port node `<net>:0` like any other, so no element touched the port and OpenROAD read
no wire capacitance at all; DSPF had the same fault, and ngspice found no capacitance at a DSPF
net's name. SPEF has no element for mutual inductance
or for a resistance between two nets, so these are comments: `// mutual a b 6.409104` and
`// substrate t1 t2 1775788.233788`.

GPurify refuses a file it cannot name honestly: a net with two labels (a short), or one label on
two separate nets. The refusal names the net and its labels:

```text
error: --format spef: net 0 carries 2 labels (a first), a short no pin can name
```

DSPF and SPICE refuse the same shorts and split labels. Under the deck's `pex_partial` they name
them instead (see PEX-017); SPEF refuses them there too.

**Sources.** IEEE 1481-1999, *Standard for Integrated Circuit (IC) Delay and Power Calculation
System*, the SPEF clause (9), which the plain files follow and their header names; IEEE 1481-2009,
*Standard for Integrated Circuit (IC) Open Library Architecture (OLA)*, whose process-variation
extension the sensitivity file follows and its header names. The node naming follows the SPEF examples in the
[OpenTimer SPEF guide](https://github.com/OpenTimer/OpenTimer/blob/master/wiki/io/spef.md).
DSPF 1.4 (Open Verilog International).

## Routed designs

### PEX-014: Route-level extraction from LEF and DEF

**What it catches.** The parasitics of a routed digital block, read from its DEF and the
technology and cell LEF files instead of a GDS. A place-and-route flow can extract its wires with
the same deck the custom layout uses.

**How GPurify measures it.** GPurify draws the DEF's routed wires, vias and pins on the deck's
layers, each wire as its centre line widened to the LEF `WIDTH` and extended by half the width at
each end. A placed cell's LEF pin shapes join their net. Each net takes its DEF name. Extraction
then runs as on any layout, with the deck's `pex` rows, the closed forms and `--quasistatic`.

![A DEF ROUTED met1 segment from (0 0) to (100000 0), drawn 100.2 µm by 0.2 µm, extracted as 50.1 Ω, 7.728 fF to ground and 0.738 fF to the wire b beside it](../../diagrams/pex-014.svg)

**In the deck.** Nothing to write beyond the parasitic stack. The deck's layer names match the LEF
layer names. Give each LEF file with `--lef`:

```sh
gpurify pex <design.def> --lef <tech.lef> [--lef <cells.lef> ..] --deck <deck> --format spef
```

```text
grid 1nm
layer met1 = gds(1, 0)
layer via1 = gds(2, 0)
layer met2 = gds(3, 0)
connect conductors [met1, met2]
connect via via1 [met1, met2]
connect label met1 names met1
connect label met2 names met2
pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
pex via1 thickness 100nm height 1100nm sheet 2ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
pex met2 thickness 100nm height 1200nm sheet 0.05ohm dielectric 3.9 area_cap 20aF/um2 fringe_cap 30aF/um
extraction rcc coupling_halo 10
```

**Example output.** Two nets, each `ROUTED met1` over 100 µm, 1 µm apart on centre, with a LEF
`WIDTH` of 0.2 µm:

```sh
gpurify pex route.def --lef tech.lef --deck routed.deck --format spef > route.spef
```

```text
*D_NET a 8.466232
*CONN
*P a B
*CAP
1 a 7.728366
2 a b 0.737866
*RES
1 a a:1 50.100000
...
```

The wire is 100.2 µm long with its end extensions, or 501 squares at 0.1 Ω: 50.1 Ω. Alone,
its ground capacitance would be 30 aF/µm² × 20.04 µm² plus 40 aF/µm × 200.8 µm, or 8.6332 fF. The
side that faces `b` gives 0.905 fF of its fringe up to it
([PEX-003](capacitance.md#pex-003-coupling-capacitance)).

**Status and limits.** Implemented. The resistance and capacitance come from the deck's `pex`
rows. A routing layer the deck gives no `pex` row reads the LEF's `RESISTANCE RPERSQ`,
`CAPACITANCE CPERSQDIST` and `EDGECAPACITANCE` instead (pF converted to aF), as a first-order row
with no thickness, so no lateral coupling, as OpenROAD's LEF RC model has none; a process corner
keeps the deck's rows only. Against OpenROAD's
extractor with LEF RC values, the resistance agrees, and the capacitance agrees except for the
fringe on a wire's two ends, which GPurify counts. OpenROAD extracts routing only, and GPurify also
joins a placed cell's LEF pin shapes to the net.

**Sources.** LEF/DEF 5.8 Language Reference (Cadence, published through Si2). OpenROAD
`extract_parasitics` (OpenRCX).

## Point-to-point reports

### PEX-016: Point-to-point resistance and net-to-net coupling report

**What it catches.** The resistance between two named points on one net, such as a supply pad and
a cell's power pin, and the total coupling between two nets. These answer one question about one
path without reading a SPEF file.

**How GPurify measures it.** Each point must lie on a conducting shape of the net. GPurify models
each conducting shape as a chain of resistors along its long axis, at its sheet resistance per
square, and each via cut at its layer's resistance. It reduces the network to the points and
prints the effective resistance between every two of them. With `transfer`, it also prints the
transfer resistances from the first point: the voltage at point `i` per ampere into point `j`, both
returning through the first point. Under a deck's `resistance path` or `resistance mesh` line, each
region is solved as a sheet between the points (each a contact square `cell` on a side) and the via
arrays, so current spreads across a wide plate (see
[PEX-001](resistance.md#pex-001-sheet-and-via-resistance)). `report coupling` prints the sum of all
coupling capacitance between two nets in the extracted network.

![Net a with points (0, 0.07) on met1 and (9.85, 3) on met2, and the met1, via and met2 resistances in series between them, 14.515476 Ω](../../diagrams/pex-016.svg)

**In the deck.**

```text
report p2p "<net>" at [(<x>, <y>), (<x>, <y>), ..] [transfer]
report coupling "<net>" "<net>"
```

```text
grid 5nm
layer met1 = gds(68, 20)
layer via = gds(68, 44)
layer met2 = gds(69, 20)
connect conductors [met1, met2]
connect via via [met1, met2]
connect label met1 names met1
connect label met2 names met2
pex met1 thickness 360nm height 1376.1nm sheet 0.125ohm dielectric 4.5 area_cap 25.78aF/um2 fringe_cap 40.57aF/um
pex via thickness 270nm height 1736.1nm sheet 4.5ohm dielectric 4.5 area_cap 0aF/um2 fringe_cap 0aF/um
pex met2 thickness 360nm height 2006.1nm sheet 0.125ohm dielectric 4.2 area_cap 17.5aF/um2 fringe_cap 37.76aF/um
extraction rcc coupling_halo 10
report p2p "a" at [(0um, 70nm), (9850nm, 3um)]
report coupling "a" "b"
```

**Example output.** The layout of PEX-010:

```sh
gpurify pex pair.gds --deck p2p.deck
```

```text
summary:
...
  pex: ran
...
p2p a (0, 0.07) um to (9.85, 3) um: 14.515476 ohm
coupling a b: 1.102131 fF
```

From the left end of the met1 wire to the top of the met2 wire, net `a` reads 14.52 Ω: about
8.79 Ω of met1, 4.5 Ω through the cut and 1.22 Ω of met2. The reports go to the text report only,
not to SPEF, DSPF or JSON.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `at` | list of two or more points | Points on the deck's grid, each on a conducting shape of the net. |
| `transfer` | keyword | Also print the transfer resistances, the first point the return. |

**Status and limits.** Partial. Without a `resistance` line, each shape is one chain along its
long axis, so the resistance across a wide plate reads as if the current flowed in a strip; with
`resistance path` or `mesh` the current spreads, and a point is a contact `cell` on a side, so a
point's spreading resistance depends on that size. Coupling capacitance is reported between nets,
not between points. A net the layout lacks,
or a label on two separate nets, is an error when the report is made.

**Sources.** GPurify-specific. Point-to-point resistance is offered by Siemens Calibre PERC P2P
and the Synopsys StarRC datasheet.

## Simulator-ready netlist

### PEX-017: Simulator-ready netlist

**What it catches.** A post-layout netlist that a schematic testbench runs unchanged: the
subcircuit has the reference's name and pin order, each device is the reference card it matched,
and the parasitic network sits between the pins and the devices. A designer can then simulate the
extracted view by swapping one include line.

**How GPurify measures it.** With `--reference`, `pex` runs LVS first and refuses a layout that
fails it. It writes one `.subckt` with the reference's subcircuit name, pin order and net names.
Each device takes the name and model of the reference card it matched, with its terminals in that
card's order, on the node of the region each terminal touches. Sizes come from the extraction, in
the deck's `netlist_scale` units. Then come the `R`, `C`, `L` and `K` cards, as in DSPF. A node is
the net's name on the pin node and `<net>#<index>` elsewhere.

![The reference card XM1 with drain outp, gate inp and source tail, beside the extracted XM1 on outp#1, inp#1 and tail#1, each joined to its pin through the wiring resistance](../../diagrams/pex-017.svg)

**In the deck.** Nothing to write beyond the parasitic stack and the deck's `device` lines. Run with
`--reference` and `--format spice`; `-o <file>` also writes each process corner to
`<file>.<corner>`, headed by its corner, temperature and notes as SPEF's are.

```sh
gpurify pex <layout> --deck <deck> --reference <netlist> --format spice -o <file>
```

**Example output.** A sky130 differential pair; the reference card is
`XM1 outp inp tail vss sky130_fd_pr__nfet_01v8 W=2 L=0.5`:

```sh
gpurify pex diffpair.gds --deck sky130 --reference diffpair.spice --format spice > diffpair.pex.sp
```

```text
* 0.1.0 pex: diffpair.gds, deck sky130, reference diffpair.spice, corner nominal
* sizes in units of 1e-6 m: a bench's .option scale must say the same
.subckt diffpair inp inn outp outn tail vss
XM1 outp#1 inp#1 tail#1 vss sky130_fd_pr__nfet_01v8 w=2.0 l=0.5 nf=1 as=1.0 ps=3.0 ad=2.0 pd=6.0
XM2 outn#1 inn#1 tail#1 vss sky130_fd_pr__nfet_01v8 w=2.0 l=0.5 nf=1 as=1.0 ps=3.0 ad=2.0 pd=6.0
C1 inp 0 0.053036f
R1 inp inp#1 0.125000
...
.ends diffpair
```

`XM1` keeps the reference's drain `outp` and source `tail`, with the drain diffusion's 2.0 µm² on
`ad` and the shared source's 1.0 µm² on `as`. The second comment line says the sizes are in
micrometres, so a bench needs `.option scale=1e-6`. With `--format dspf`, the same run adds an
`*|I` line for each device terminal and an instance section with the device cards.

**Extracting a dirty or partial layout.** A layout mid-design often fails LVS, holds black boxes,
joins must-connect nets, or carries a label on two pieces of a net. The deck line `pex_partial`
writes its SPICE or DSPF netlist anyway, in the layout's own terms. Whenever the LVS pairing
cannot name the layout (LVS did not run or did not match, black boxes, must-connect joins), the
netlist is the one written without `--reference`. Each net, in ascending order, takes its first
label in string order that no lower net took, and becomes a pin. A net with no label, or one whose
labels a lower net already took, is `n<number>`. So a short is named by one of its labels, and an
open names its lowest piece. A layout that passes LVS is written exactly as without the line.

```text
pex_partial
```

**Status and limits.** Partial. Without `pex_partial`, refused: a layout that fails LVS, black boxes,
must-connect joins, and label shorts and opens. A terminal attaches at the node of the region it touches; with a `pex_device "<model>" gate_sheet` line, a gate of that model attaches at a node inside the device, behind its distributed resistance, and with `trench_contact` its source and drain each behind the contact's (report P13, [extraction](../deck/extraction.md)), and a reduction keeps that node.
With a `pex_device "<model>" lde` line each card of that model also carries BSIM4's
layout-dependent effects, measured as its `lvs lde` row says: `sa`, `sb`, `sd` (length of
diffusion; `sd` only with a neighbouring gate within the row's `max`) and, with a well, `sca`,
`scb`, `scc` and the single-edge `sc`, the nearest well edge. A card is one channel, `nf=1`, so
BSIM4's per-finger sums are its own `sa` and `sb`. The tests hold them to the distances drawn and
to every turn and mirror of the layout.
Without `--reference`, devices are named by layout index and pins come in label order, so the
netlist cannot replace the schematic, and GPurify warns:

```text
warning: no --reference, so devices are named by layout index and pins come in label order: this netlist cannot be back-annotated
```

A layout name is the family letter and the index, `M3`, or `XM3` when the deck says a simulator
calls the model as a subcircuit ([`subckt`](../deck/devices.md#models-that-are-subcircuits)).

A transistor's card has four nodes. When the deck's `device` line names no bulk, the fourth is the
source's node, so the simulated threshold has no body effect, which is wrong for the upper
transistor of a stack. The netlist says so in a comment, SPICE, DSPF and hierarchical alike, as do
the [ESD sub-network](../erc/esd.md) and the benches of simulated ERC rules, and the run warns with
the number of devices:

```text
* bulk not in the deck's device line: tied to the source on 1 card of nfet_01v8, 1 card of pfet_01v8
```

```text
warning: bulk not in the deck's device line: tied to the source on 2 of 2 devices
```

**Sources.** Magic's `ext2spice`, and the DSPF instance section of Siemens Calibre xRC.
