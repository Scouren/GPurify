# Parasitic extraction

The parasitic statements describe the metal stack that `gpurify pex` extracts resistance and
capacitance from: one `pex` line per conducting layer, and optional lines for temperature, process
corners, the output's type, metal fill, through-silicon vias, the substrate and the capacitance
inside a transistor. What each extraction computes is on the [PEX checks](../pex/README.md) page.

```text
pex <layer> thickness <len> height <len> sheet <res> [dielectric <k>] [side_dielectric <k>] area_cap <c/area> fringe_cap <c/len> [tc1 </K> tc2 </K2>] [dielectric_tc </K>]
pex <layer> sheet unstated
temperature <T> nominal <T0>
corner <name> <layer> <key> <value> ...
corner <name> temperature <T>
corner <name> bias <conductor> <width change>
corner <name> shift <conductor> <dx> <dy>
sensitivity <layer> width|thickness|height|dielectric step <h>
extraction r|c|cc|rc|rcc [coupling_threshold <cap>] [coupling_halo <ratio>]
pex_reduce coupling_ratio <fraction> | r_only | series [max_resistance <res>] | ticer <time> | pi
pex_select nets "<net>" ... | active
pex_exclude <marker layer>
pex_partial
pex_scale [resistance <f>] [capacitance <f>] [coupling <f>] [inductance <f>] [nets "<net>" ...]
resistance path|mesh cell <len> [plate <ratio>] [nets "<net>" ...]
pex_fill <layer> floating|grounded|ignored [virtual]
pex_device "<model>" [gate_contact_cap <c/len> gate_diffusion_cap <c/len>] [lde] [gate_sheet <res>] [trench_contact <res·len>]
pex_tsv <cut layer> length <len> liner <len> liner_k <k> [resistivity <res·len>] [doping <N> substrate p|n bias <V>] [coupling_reach <len>]
pex_substrate ports [<layer>, ...] backside grounded|floating profile [(<len>, <ohm·cm>), ...]
```

## The stack

```text
pex met1 thickness 360nm height 1376nm sheet 0.125ohm dielectric 3.9 area_cap 25.8aF/um2 fringe_cap 40.5aF/um
pex via1 thickness 270nm height 1736nm sheet 4.5ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
pex met2 thickness 360nm height 2006nm sheet 0.125ohm dielectric 3.9 area_cap 16.9aF/um2 fringe_cap 37.6aF/um
```

One line per layer, its keys in any order, each once:

| Key | Unit | Meaning |
|---|---|---|
| `thickness` | length | The layer's thickness. Positive. |
| `height` | length | The height of its bottom above the substrate. |
| `sheet` | resistance | On a conductor, the sheet resistance in Ω per square. On a via cut layer, the resistance of one cut. |
| `dielectric` | bare number | The relative permittivity of the dielectric the layer sits in. Optional; positive when stated. |
| `side_dielectric` | bare number | The relative permittivity beside the layer's shapes, from its `height` to its top, where it differs from `dielectric` above them. Optional; positive when stated. |
| `area_cap` | capacitance per area | Capacitance to the substrate per area. |
| `fringe_cap` | capacitance per length | Capacitance to the substrate per length of edge. |
| `tc1`, `tc2` | `/K`, `/K2` | Temperature coefficients of `sheet`, given together, and only with a `temperature` line. |
| `dielectric_tc` | `/K` | Temperature coefficient of the permittivity: `dielectric`, `area_cap` and `fringe_cap` each scale by `1 + dielectric_tc (T − T0)`. Only with a `temperature` line. |

Every key but `dielectric`, `side_dielectric`, `tc1`, `tc2` and `dielectric_tc` is required. A value is one a process can have:
`thickness` positive, a stated `dielectric` or `side_dielectric` positive, a temperature coefficient of either sign, the
rest zero or more. A negative value, or a `dielectric` of 0, is an error at the value. These
lengths describe the stack, so they are not held to the grid.

A zero means the deck does not state that value. Every conductor and via layer that carries a net
needs a positive `sheet`: without one, PEX is refused, naming the layer, rather than reading it as
a perfect wire. A `connect global` layer needs no line.

A line with no `dielectric` gives no closed-form coupling for its layer, and above the substrate it
is a layer the field solve (`--quasistatic`) refuses. This is how the `asap7` deck says it
extracts no lateral coupling.

A layer at height 0, a well or a diffusion, is a junction in the substrate. Its `area_cap` and
`fringe_cap` are its junction capacitance, which a field solve adds in closed form rather than
solving, so it needs no dielectric.

The dielectrics make a layered stack for the field solve. Each line's dielectric fills the stack
from its `height` up to the next line's height; the lowest reaches down to the substrate and the
highest up without end. Two lines at one height must state the same dielectric, or the field solve
is refused naming the layer. A line with a `side_dielectric` fills its own band, from its `height`
to its top, with that dielectric instead, and its `dielectric` starts at its top; a line whose
height is that top takes precedence there. The side dielectric is a band of the stack, the same
beside a shape as over the space between shapes, so it models the dielectric between the wires of
one layer that differs from the one over them; a film that follows each conductor's top and sides
(a conformal dielectric) is not modelled. A `corner` line may vary it like any other key.

## A layer with no stated resistance

```text
pex nwell sheet unstated
```

Some processes state no sheet resistance for a layer that still joins nets, a well most often. This
line says so, alone, in place of the layer's row. The layer stays a conductor: LVS, net spacing,
antenna sums and the electrical rules follow nets through it. PEX leaves out its resistance, its
capacitance and the vias into it, and never puts a number in their place:

- A net its other layers hold together is extracted from them as if the well were not drawn.
- A net only this layer joins has no known resistance between its pieces, however many there are: a
  wire, or a pad whose only via is into the well. It is written as one node with its other layers'
  capacitance and no resistance.
- A net drawn on such layers alone is one node with no element, so a device's bulk on it stays on
  the netlist.
- A device terminal or port on the layer itself sits on its net's first node through no
  resistance: a bulk that had to be refused would take the whole transistor with it, and a stated
  ideal contact misses less than a missing device.

Every parasitic output says what is missing, one line per layer and one per such net: the SPEF,
DSPF and SPICE headers, the corner files, the GPDB notes, and the text and JSON reports (`pex note`,
`pex_notes`). A net on the layer has more capacitance than its total in the file.

What needs the resistance of a net only this layer joins refuses it by name, and runs on the rest:
the supply-grid rules (`ir_drop`, `dynamic_ir_drop`, the electromigration and thermal rules,
`reliability`), `p2p_resistance`, the ESD rules that follow a path through it, `report p2p`, a field
solve of it, and Liberty timing. A rule refused so keeps its findings on the other nets.
`--hierarchy hierarchical` runs flat when the layout has a net only this layer joins, or one drawn on
it alone, and says so.

The line is refused beside anything that states or needs a value of the layer: another `pex` line,
a `corner`, `sensitivity` or process effect on it, `pex_fill`, `pex_junction`, `pex_contact`,
`pex_doping`, `pex_trench`, `pex_field layers`, a pattern table row, a `pex_substrate` port, a resistor whose body it is, and an
electromigration, thermal-map or `latchup_margin` rule naming it. Say in a comment where the value
was looked for.

## Temperature

```text
temperature <operating> nominal <nominal>
```

```text
temperature 85C nominal 30C
pex met1 thickness 360nm height 1376nm sheet 0.125ohm dielectric 3.9 area_cap 25.8aF/um2 fringe_cap 40.5aF/um tc1 3.179e-3/K tc2 3.094e-7/K2
```

`temperature` says the run is signed off at the operating temperature, and that every `sheet` is
the value at the nominal one. Write each in `K` or `C`, above absolute zero, at most once. Each
row's resistance is read at the operating temperature \\( T \\) as

\\[ R(T) = R(T_0) \left(1 + \mathit{tc1} (T - T_0) + \mathit{tc2} (T - T_0)^2\right) \\]

where \\( T_0 \\) is the nominal temperature. This is the ngspice resistor model's law, and the
coefficients are the ones PDKs publish: the example is SkyWater's met1 (`tc1rm1`, `tc2rm1` at
`tnom = 30`). At 85 °C it scales met1's 0.125 Ω per square by \\( 1 + 0.003179 \cdot 55 +
3.094 \times 10^{-7} \cdot 55^2 = 1.1758 \\), to 0.147 Ω per square.

With a `temperature` line, every `pex` row needs `tc1` and `tc2`; write `tc1 0/K tc2 0/K2` for a
resistance that does not vary. Without one, no row may give them. A coefficient may be negative,
but not so far that a resistance reaches zero at the operating temperature.

Extraction, the power grid and `lib` read the resistance at the operating temperature, and the
electromigration and reliability rules derate to it. A deck without a `temperature` line reads
every `sheet` as written; with no `temperature_c` in the [design intent](../design-intent.md)
either, those rules are refused. Capacitance moves with temperature only where a row gives a
`dielectric_tc`.

## Process corners

```text
corner <name> <layer> <key> <value> ...
```

```text
corner cmax met1 thickness 396nm sheet 0.11ohm area_cap 28.4aF/um2 fringe_cap 44.6aF/um
corner cmin met1 thickness 324nm sheet 0.14ohm
```

A process corner is the stack at the edge of the process window. A `corner` line gives some of one
layer's `pex` values at a named corner, in the keys and units of a `pex` line and within the same
bounds. Every value it does not give is the nominal row's. A corner names each layer at most once,
states at least one value, and varies only a layer that has a `pex` line.

```text
corner <name> temperature <T>
corner <name> bias <conductor> <width change>
corner <name> shift <conductor> <dx> <dy>
```

```text
corner hot temperature 125C
corner wide bias met1 20nm
corner overlay shift met2 10nm 0nm
```

A corner is one state of the process, and these lines give its other parts. `temperature` reads the
corner's rows at its own temperature rather than the deck's operating one, and needs the deck's
`temperature` line. `bias` is the total width change of a conductor's shapes: every edge moves out
by half of it (in, when negative), so it is an even number of grid units, not 0. `shift` moves every
shape of a conductor by a vector on the grid. Each is stated once per corner (per layer for `bias`
and `shift`), and only for a conductor with a `pex` line that is not `connect global`.

PEX extracts the nominal stack and every corner, the same nets the same way, a corner's bias and
shift applied to the shapes its resistance and capacitance are read from, never to connectivity: an
edit that joins two nets, or opens, erases or reroutes one, refuses PEX by name. SPEF writes each
value as the `min:typ:max` triplet of IEEE 1481, by default the envelope: the smallest value at any
corner or the nominal, the nominal, and the largest; `--triplet` puts three named corners in the
slots instead. DSPF and SPICE on standard output are the nominal stack's, and `-o <file>` writes
each corner alone to `<file>.<corner>` in any of the three
([PEX-006](../pex/accuracy.md#pex-006-multi-corner-extraction)).

A corner with no `temperature` line is at the deck's operating temperature. A corner's `sheet` is
the value at the nominal temperature, read at the corner's temperature by the corner line's `tc1`
and `tc2` if it gives them (both, or neither), else by the row's; so with `dielectric_tc`.

## Sensitivities

```text
sensitivity <layer> width|thickness|height|dielectric step <h>
```

```text
sensitivity met1 width step 10nm
sensitivity met2 height step 10nm
```

Each line asks for the derivative of every resistance and capacitance by one value of one layer,
every other value held, by the central difference over `±h`: `width` a bias of `±h/2` a side (a
conductor, `h` an even number of grid units), `thickness` and `height` lengths, `dielectric` a bare
number. The step must leave the value positive. One line per layer and parameter. With `-o <file>`,
`gpurify pex` writes them to `<file>.sensitivity.spef` and `<file>.sensitivity.tsv`
([PEX-006](../pex/accuracy.md#pex-006-multi-corner-extraction)).

## Extraction type

```text
extraction <type> [coupling_threshold <capacitance>] [coupling_halo <ratio>]
```

```text
extraction rcc coupling_threshold 0.1fF coupling_halo 10
```

At most one line. The type says which parasitics PEX writes, in Calibre's names:

| Type | Writes |
|---|---|
| `rcc` | Resistance, capacitance to ground and coupling capacitance: everything |
| `rc` | Resistance and capacitance to ground; every coupling is grounded |
| `r` | Resistance only, no capacitance |
| `cc` | Capacitance only, one node per net, with the coupling between nets |
| `c` | Capacitance to ground only, one node per net, every coupling grounded |

To ground a coupling capacitance is to put the same capacitance from each of its two nets to
ground, so every net keeps its total. A field-solved net's inductance stays wherever its
resistance does.

`coupling_halo` is how far apart two shapes still couple, in thicknesses of the layer: with
`coupling_halo 10`, met1 shapes 360 nm thick couple up to 3.6 µm apart, less over the last tenth
of that. What they couple past it is ground capacitance. It is positive, and every
type but `r` needs it: without it PEX is refused, since no lateral reach is everyone's. Every
shipped deck states `coupling_halo 10`.

`coupling_threshold` grounds every coupling below it, as OpenROAD's
`extract_parasitics -coupling_threshold` does. It is zero or more, and a positive threshold needs a
type that keeps coupling (`cc` or `rcc`).

With `extraction cc coupling_halo 10` and the stack above, the
[tutorial layout](../../tutorials/first-deck.md) extracts to one node per net:

```sh
gpurify pex two_metal.gds --deck pexcc.deck --format spef
```

```text
*D_NET A 0.388703
*CONN
*P A B
*CAP
1 A 0.302630
2 A B 0.086073
*END
...
```

Net A has 0.389 fF in total, of which 0.086 fF couples to net B. With `extraction c`, that
coupling is grounded and net A's single capacitance is the same 0.389 fF.

## Network reduction

```text
pex_reduce coupling_ratio <fraction>
pex_reduce r_only
pex_reduce series [max_resistance <res>]
pex_reduce ticer <time>
pex_reduce pi
```

```text
extraction rcc coupling_halo 10
pex_reduce coupling_ratio 0.01
pex_reduce ticer 1ps
```

Each line names one method, and each method appears at most once. The methods make the extracted
network smaller after extraction and before any output is written. Every method keeps each net's
total capacitance. The methods run in the order of the table, whatever order the lines come in.

| Method | What it does | Needs |
|---|---|---|
| `coupling_ratio <f>` | Grounds a coupling below `f` of both of its nets' total capacitance, on both nets. `f` is above 0 and below 1. | `cc` or `rcc` |
| `r_only` | Eliminates every node with no capacitance and at most 8 neighbours. Resistance between the nodes that stay is exact. | `r`, `rc` or `rcc` |
| `series [max_resistance <R>]` | Merges two resistors that meet at a node with nothing else resistive into one, when the merged resistor is at most `R`. With no `max_resistance`, merges every such pair. The node's capacitance goes to the two ends in proportion to their conductances. | `r`, `rc` or `rcc` |
| `ticer <time>` | Eliminates every node whose capacitance over its conductance is at most `time` (fs, ps or ns), with at most 8 neighbours, by TICER. | `rc` or `rcc` |
| `pi` | Changes no node. SPEF writes each net a device terminal sits on as a reduced `*R_NET`: its pi model and each terminal's Elmore delay ([PEX-010](../pex/output.md#pex-010-spef-output)). | `rc`, no `corner` or `sensitivity` |

A node is never eliminated when it is a labelled net's port, carries a device terminal, or belongs to
a net with inductance or a substrate connection. A node next to a non-positive resistance also
stays. Eliminating a node joins its neighbours through new resistors and capacitors. TICER drops
the capacitive part of a new resistor between two nodes of one net, so every node that stays keeps
its Elmore delay exactly. The [PEX-008](../pex/output.md#pex-008-reduction-modes) entry covers the
accuracy.

The nominal network decides which nodes go. Each process corner and each sensitivity eliminates the
same nodes in the same order, so their networks still line up with the nominal's.

A method the extraction type gives nothing to work on is refused: `r_only`, `series` and `ticer`
with `c` or `cc`, which keep no resistance; `ticer` with `r`, which keeps no capacitance; and
`coupling_ratio` with any type that keeps no coupling; `pi` with any type but `rc`, since a pi
model holds no coupling, and `pi` beside `corner` or `sensitivity` lines, since the pi models are
the nominal stack's.

## Selected nets and excluded regions

```text
pex_select nets "<net>" ...
pex_select active
pex_exclude <marker layer>
```

`pex_select` keeps the output to some nets. `nets` keeps every net a name labels, each piece of an
open included; a name no net carries is refused. `active` keeps every net a device terminal sits
on or a label names, so floating metal and unlabelled pieces leave the output. Lines add up: two
lines keep the nets either selects. A kept net keeps every node and element it had. Its coupling
to a net that is not kept becomes the same capacitance to ground, so its total capacitance does
not change. A mutual inductance or substrate resistance to a net that is not kept is left out. The
whole layout is still extracted, and each corner and sensitivity is kept to the same nets, so
selecting saves output, not extraction time.

`pex_exclude` erases the marker layer's shapes from every other layer before extraction, as IHP's
`noqrc` layer (datatype 28) marks a region extraction skips. The layout's nets, devices and
labels are still the drawn layout's: LVS sees every shape. So the network is that of the layout
with the region erased, under the drawn layout's net names. A net wholly inside the marker has no
parasitics. A wire that runs into the marker loses its length inside, and a net the marker cuts in
two keeps both halves under one name with no path between them. The marker must be a declared
layer; a layer named twice is refused.

## Pattern capacitance

```text
pex_patterns stack "<hash>" solver "<name>" mesh "<settings>" error <fraction>
pex_pattern <layer> width <length> area_cap <aF/um2> fringe_cap <aF/um> corner <capacitance>
pex_pattern <layer> spacing <length> coupling <aF/um> fringe_cap <aF/um>
pex_pattern <upper> over <lower> area_cap <aF/um2> fringe_down <aF/um> fringe_up <aF/um> fringe_under <aF/um> corner <capacitance> corner_upper <capacitance> corner_lower <capacitance>
pex_field nets "<net>" ...
pex_field layers [<layer>, ...]
pex_field uncovered
```

```sh
gpurify characterise sky130 > sky130.patterns
```

```text
include "sky130.patterns"
pex_field layers [poly_c]
pex_field uncovered
```

The `pex_pattern` lines are capacitance tables a field solver measured on the deck's own stack.
`gpurify characterise <deck>` writes them: for each `connect conductors` layer above the
substrate it solves an isolated line (at the layer's narrowest legal width and twice it), two
lines side by side at five spacings (the layer's `space` rule and each double of it), and for each
two layers one above the other a line over a plane, a line under a plane and two lines crossing.
Each value is the difference of two solves of different lengths, so the line ends cancel. The
file it writes is deck text: include it, never edit it. With tables, every region on a table layer
takes its capacitance from them, looked up per piece with its neighbours, and the closed forms keep
only what joins two layers the tables do not describe. See
[PEX-002](../pex/capacitance.md#pex-002-area-and-fringe-capacitance-to-substrate) and
[PEX-018](../pex/accuracy.md#pex-018-automatic-engine-choice).

| Line | Meaning |
|---|---|
| `pex_patterns` | Where the tables came from: the SHA-256 of the stack they were solved on (every row's thickness, height, `dielectric` and `side_dielectric`), the solver, its mesh settings, and the largest change one mesh refinement made to an isolated line. Required with tables, stated once. PEX refuses tables whose hash is not the deck's stack's, or a corner's. |
| `width` | An isolated line `width` wide over the substrate: `area_cap` per µm² and `fringe_cap` per µm of each edge, and per convex corner of a region whose two sides are both exposed, the `corner` a line's end adds past its end edge's fringe (a line has four; signed). One per layer; every other row of the layer needs it. |
| `spacing` | Two such lines `spacing` apart: their `coupling` per µm of run and the `fringe_cap` each facing edge keeps to the substrate. Between two spacings the coupling follows the power law through them and the fringe is linear in the logarithm of the spacing; past the last spacing a line is isolated. |
| `over` | `upper` over `lower`: the coupling per µm² of overlap, per µm of an upper edge over a lower plane its fringe down to it, per µm of a lower edge under an upper plane its fringe up to it and what it keeps to the substrate, and per corner where an edge of each crosses, what the crossing adds to their coupling (`corner`) and to the upper's and the lower's capacitance to the substrate (`corner_upper`, `corner_lower`: the crossing shields some of each line's fringe), all signed. Every two table layers one above the other need one. |
| `pex_field nets` | These nets are field-solved, as `--quasistatic` names them. |
| `pex_field layers` | Every net drawn on one of these layers is field-solved: device and middle-of-line layers the tables do not describe well. |
| `pex_field uncovered` | Every net the tables do not cover is field-solved: a shape on a layer above the substrate with no row, a line narrower than its layer's width row, two lines nearer than its first spacing, or a conductor on another table layer beside an edge, within the layer's reach but neither under the strip outside the edge nor over it (no pattern prices that coupling). Without it, such a net keeps the tables and the parasitic file says so. Needs tables. |

A table row names a `connect conductors` layer, a value is zero or more (a corner may be negative),
and a row is stated once. The parasitic file's header notes which engine gave each net's
capacitance and why.

## Dirty and partial layouts

```text
pex_partial
```

`pex_partial` writes the SPICE or DSPF netlist of a layout that is not yet clean, instead of refusing
it. That covers a layout that fails LVS or was not compared, one with black boxes or must-connect
joins, and one whose labels short two names or open one name. The netlist is then named in the
layout's own terms, as
[PEX-017](../pex/output.md#pex-017-simulator-ready-netlist) describes. A layout that passes LVS is
written exactly as without the line. The line is stated at most once and takes nothing after it.

## What-if scaling

```text
pex_scale [resistance <f>] [capacitance <f>] [coupling <f>] [inductance <f>] [nets "<net>" ...]
```

```text
pex_scale resistance 1.2 capacitance 0.9
pex_scale coupling 0.5 nets "clk"
```

`pex_scale` multiplies the extracted values, to see what a change in the process or the routing
would do without redrawing. `resistance` scales every resistance and substrate resistance,
`capacitance` every capacitance to ground and every coupling, `coupling` the couplings again on
top of that, and `inductance` every inductance and mutual inductance. A factor the line does not
state is 1. With `nets`, only elements on those nets change; a coupling changes when either of its
two nets is named. Each factor is positive and stated at most once a line, and a line states at
least one. The lines apply in deck order, to the nominal network and to every corner and
sensitivity, after extraction and before `pex_select` and `pex_reduce`, so a reduction weighs the
scaled values. A net name no layout net carries is refused.

## Resistance model

```text
resistance path|mesh cell <len> [plate <ratio>] [nets "<net>" ...]
```

Without a `resistance` line, each merged region of a net is one resistor, `sheet × L / W` of the
rectangle with its area and perimeter, the regions chained. With one, each region's resistance is
solved between its terminals, the places current enters or leaves it: each pin (a label's anchor on
the conductor its label layer names, a square `cell` on a side) and each via array landing on it.
Each terminal is a node, so a via's node sits where it lands. See
[PEX-001](../pex/resistance.md#pex-001-sheet-and-via-resistance).

`path` follows the current through bends, tees and width steps at the region's own scale. `mesh`
solves every region on a mesh of pitch `cell`. Under `path`, `plate <ratio>` meshes a region whose
width over length reaches the ratio (0 to 1), and `nets "<net>" ...` meshes the named nets: a wide plate
or a power device spreads its current where a path cannot. `cell` is positive in both, and is also
the side of the square a `report p2p` point contacts.

```text
resistance path cell 50nm plate 0.5 nets "VDD" "VSS"
```

## Metal fill

```text
pex_fill <layer> floating|grounded|ignored [virtual]
```

```text
layer met1_fill = gds(10, 28)
connect conductors [met1, met1_fill, met2]
pex met1_fill thickness 360nm height 1376nm sheet 0.125ohm dielectric 3.9 area_cap 25.8aF/um2 fringe_cap 40.5aF/um
pex_fill met1_fill floating
```

`pex_fill` says how PEX treats metal fill: a net drawn only on that conductor layer is a fill
piece, not a signal.

- `floating` leaves each piece floating, so a net's coupling through it is in series with the
  piece's other capacitances. Two nets coupled to a piece by \\( c_1 \\) and \\( c_2 \\), the piece
  to ground by \\( c_g \\), couple by \\( c_1 c_2 / (c_1 + c_2 + c_g) \\). Pieces coupled to each
  other are eliminated together.
- `grounded` ties each piece to ground, so a net's coupling to it is capacitance to ground.
- `ignored` leaves the fill out.

Fill between field-solved nets is solved with them, each piece a conductor of its own. Either way
the fill's own nets are gone from the output. The layer is a conductor with a `pex`
line, stated once. `virtual` draws the fill inside the run from the layer's `fill` line, as
`gpurify fill` would draw it, and writes no shape; the deck must state that `fill` line. Which treatment a foundry signs off with is its own; no open deck states one.

## Device-region capacitance

```text
pex_device "<model>" [gate_contact_cap <c/len> gate_diffusion_cap <c/len>] [lde] [gate_sheet <res>] [trench_contact <res·len>]
```

```text
pex_device "nfet" gate_contact_cap 0.3aF/um gate_diffusion_cap 0.2aF/um lde gate_sheet 10ohm trench_contact 50ohm·um
```

`pex_device` gives a transistor model's capacitance inside the device that its SPICE model leaves
to extraction: from the gate to the source and drain contacts, and from the gate to the diffusion
beside it, each per µm of gate width. PEX adds \\( (\mathit{gate\_contact\_cap} +
\mathit{gate\_diffusion\_cap}) \cdot W \\) from the gate's net to the source's, and again to the
drain's; a net the gate is on gets nothing. The two values go together, zero or more. The model
needs a `device mos` statement, and is stated once. The values come from the foundry's device
cross-section, which no open PDK publishes.

`lde` writes BSIM4's layout-dependent effects on every SPICE card of the model that `pex --format
spice` writes: `sa`, `sb` and `sd` (length of diffusion) and, when the model's row names a well,
`sca`, `scb`, `scc` and `sc` (well proximity), measured as the model's `lvs lde` row says (see
[LVS-074](../lvs/devices.md#lvs-074-layout-dependent-effect-parameters)). A model with `lde` needs an `lvs lde` row.

`gate_sheet` is the gate's sheet resistance per square, positive. With it, every gate of the model
gets a node inside the device: the card's gate terminal sits on that node, which a resistor joins
to the poly region the gate touches (report P13). The resistor is the distributed gate's, set by
where the gate is contacted. A contact is a cut of a `connect via` with a plate on the model's gate
layer (the first layer of its `terminals`), whose centre lies on the gate's poly: the gate net's
pieces on that layer that hold the channel's centre, or whose boxes touch one that does. Each
contact feeds the gate at its place along the channel's width, one past an end at that end. A
stretch of length \( s \) between two contacts gives \( s/(12L) \) squares, an end stretch fed
from one side \( s/(3L) \), and each stretch counts weighted by its share of the gate squared,
\( (s/W)^2 \), since it charges that share of the gate's capacitance. So a gate contacted past
one end gets \( R_{sh} W/(3L) \), one contacted past both ends, or at its middle, \( R_{sh}
W/(12L) \). A device of \( n \) fingers is \( n \) cards, each with its own resistor, so the
fingers together give \( R_{sh} W/(3 L n^2) \) for a total width \( W \) contacted at one end.
A gate with no contact on its poly is taken as fed from one end. The width runs along the axis the
gate's poly continues past the channel on (its end cap); where both or neither do, the channel's
side nearer the measured \( W \). A finned device (no measured \( W \)) gets no node. An
extraction `c` or `cc` keeps no resistance and makes no node inside a device. The poly region's own
resistance is extracted as before, the stretch over the channel included, so that stretch is
counted twice; a foundry deck's gate sheet value is not public, and no shipped deck states one.

`trench_contact` is the source's and the drain's contact resistance times the gate's width, in
`ohm·um` (or `ohm.um`), positive. A trench contact runs the channel's width along each side, so
each of the model's sources and drains gets a node inside the device, the card's terminal on it,
behind \( \mathit{trench\_contact} / W \) from the diffusion region it touches. Like
`gate_sheet`, it makes no node in a `c` or `cc` extraction, and its value is the foundry's.

Two MOS channels that overlap in plan are a stacked pair, as in a complementary FET (CFET), one
transistor built over the other. The parasitics inside and between stacked transistors are not
modelled, so when a `pex_device` line names either's model the PEX stage is refused, naming the two
devices and the CFET.

A line states the two capacitances, `lde`, `gate_sheet`, `trench_contact`, or more than one.

## Through-silicon vias

```text
pex_tsv <cut layer> length <len> liner <len> liner_k <k> [resistivity <res·len>] [doping <N> substrate p|n bias <V>] [coupling_reach <len>]
```

```text
connect via tsv [met1, bsm]
pex tsv thickness 100nm height 0nm sheet 0.02ohm area_cap 0aF/um2 fringe_cap 0aF/um
pex_tsv tsv length 50um liner 200nm liner_k 3.9
```

`pex_tsv` says a via cut layer is a through-silicon via. Each cut is a copper cylinder through the
silicon, of the radius of the circle with the cut's drawn area, inside an oxide liner. PEX adds the
liner's capacitance to the via's net,

\\[ C = \frac{2 \pi \varepsilon_0 k l}{\ln((r + t) / r)} \\]

where \\( k \\) is `liner_k`, \\( l \\) the `length`, \\( t \\) the `liner` thickness and \\( r \\)
the cut's radius (Katti et al., IEEE Transactions on Electron Devices, 2010). The cut's resistance
is the `pex` row's per cut, or with `resistivity` the copper column's \\( \rho l / A \\). With
`doping`, `substrate` and `bias` (all three or none), the silicon's depletion capacitance is in
series with the liner's, up to inversion. With `coupling_reach`, two cuts of different nets within
that pitch couple through the silicon. `length`, `liner` and `liner_k` are required; every value
but `bias` is positive, and the layer is a `connect via` cut layer, stated once. No open PDK has a
TSV, so the values are the deck's. See [PEX-015](../pex/accuracy.md#pex-015-3d-ic-extraction).

## Substrate network

```text
pex_substrate ports [<layer>, ...] backside grounded|floating profile [(<thickness>, <resistivity>), ...]
```

```text
pex_substrate ports [ptap] backside grounded profile [(3um, 10), (300um, 0.01)]
```

`pex_substrate` asks PEX for the resistance through the silicon between the nets that contact it.
The profile lists the silicon's layers from the top down, each a thickness and a resistivity in
Ω·cm as a bare number, uniform across the die. The backside is a grounded contact, or carries no
current. Every shape on a port layer is a contact on the silicon's top face, and all of one net's
shapes are one contact.

PEX writes, between every two port nets, the resistance that couples them, and from each to a
grounded backside its resistance there: a DSPF `R` card (to `0` for the backside), and a
`// substrate <node> <node | 0> <ohm>` comment in SPEF, whose resistance section cannot join two
nets. The port layers are conductors. Every key is required, every value positive, and the line is
stated once. No open PDK states its substrate profile, so it is the deck's. See
[issue 12](https://github.com/OpenFAT/GPurify/issues/12).

```text
pex_junction <layer> depth <len> area <cap/area> sidewall <cap/len> grading <m> potential <volt> bias <volt>
pex_contact <port layer> resistivity <ohm·um2>
pex_doping <layer> depth <len> resistivity <ohm·cm>
pex_trench <layer> depth <len>
```

```text
pex_junction nwell depth 2um area 500aF/um2 sidewall 200aF/um grading 0.5 potential 800mV bias 1600mV
pex_contact ptap resistivity 300
pex_doping pplus depth 500nm resistivity 0.02
pex_trench dti depth 6um
```

These lines say more about the silicon; each needs the `pex_substrate` line.

- `pex_junction`: each net's connected shapes on the layer are a well or diffusion, a doped volume
  `depth` deep whose boundary is one node in the silicon. PEX joins it to the net through the
  junction's capacitance at its reverse bias, `C = (A · area + P · sidewall) / (1 + bias /
  potential)^grading` over the volume's area `A` and perimeter `P` (the die's edge counts), the SPICE
  diode's depletion law: `grading` 0.5 is an abrupt junction, 1/3 a linearly graded one. The new node
  is the net's, after its other nodes; the capacitance is a DSPF `C` card and, in SPEF, a
  `// junction <node> <node> <fF>` comment (the node is not one of the net's routing nodes). The
  layer is a conductor and not a port layer. `grading` is between 0 and 1, `bias` at least 0, the
  rest positive; one line per layer.
- `pex_contact`: the port layer's shapes contact the silicon through a specific contact resistivity
  in Ω·µm², a film over each shape's area. Positive; one line per port layer.
- `pex_doping`: under the layer's shapes, down to `depth`, the silicon has `resistivity` (Ω·cm, a
  bare number), an implant in the top of the profile. Positive.
- `pex_trench`: under the layer's shapes, down to `depth`, the silicon is an insulator: a shallow or
  deep trench. A trench through the slab cuts the silicon in two, and no resistor joins the halves.

Where a cell lies under several `pex_doping` and `pex_trench` shapes, a trench wins, then the lines in
deck order. A deck states at most 64 of them.

A `pex_tsv` cut layer is neither a substrate port nor a `pex_junction` layer: its liner insulates it
from the silicon, and its depletion is the `pex_tsv` line's (Through-silicon vias), so a deck that
names it in both is refused rather than counting that depletion twice.

## Process effects

```text
pex_etch <layer> widths [<len>, ...] spacings [<len>, ...] values [<len>, ...]
pex_sheet <layer> widths [<len>, ...] spacings [<len>, ...] values [<res>, ...]
pex_density <layer> window <len> thickness [(<density>, <len>), ...]
pex_colour <layer> masks [<layer>, <layer>] sheet [<res>, <res>] [shift <dx> <dy>]
pex_profile <layer> [sidewall <deg>] [air_gap <len>] [damage <len> damage_k <k>]
pex_via <cut layer> [area [(<area>, <res>), ...]] [coverage [(<fraction>, <factor>), ...]] [current [(<current>, <factor>), ...]]
```

```text
pex_etch met1 widths [100nm, 1um] spacings [100nm, 1um] values [-10nm, -5nm, 4nm, 2nm]
pex_density met1 window 50um thickness [(0.2, 380nm), (0.8, 340nm)]
pex_colour met2 masks [met2_a, met2_b] sheet [0.12ohm, 0.13ohm] shift 2nm -3nm
pex_profile met1 sidewall 85 air_gap 20nm
pex_via via1 area [(0.01um2, 4ohm), (0.04um2, 1ohm)] coverage [(0.5, 1.5), (1, 1)]
```

These lines state what the drawn shapes and the `pex` row leave out. Each applies to the
area-perimeter closed forms (`resistance` none); beside `resistance path` or `mesh`, or in the
field solve, PEX refuses them. A width-by-spacing table lists its values row by row, one row per
width; the drawn width of a region and the gap to the nearest shape on its layer pick the value,
read bilinearly between grid points and held at the edge outside the grid.

- `pex_etch`: the total change of a line's width, positive wider. The resistance reads the new
  width; the ground capacitance adds the area the change makes.
- `pex_sheet`: the sheet resistance in place of the `pex` row's.
- `pex_density`: the thickness over the layer's drawn density in a square `window` around each
  region; the sheet resistance scales by the row's thickness over it.
- `pex_colour`: a layer split onto two masks, each the derived layer that holds its shapes, with
  its own sheet resistance, mask 2 moved by `shift` against mask 1 for the gap between them. A
  region on neither mask, or a shift that closes a gap, is refused.
- `pex_profile`: sidewalls at `sidewall` degrees (the top narrower under 90), air in place of the
  dielectric between lines closer than `air_gap`, and a `damage`-thick film of permittivity
  `damage_k` on each sidewall (vertical sidewalls only), all in the lateral coupling.
- `pex_via`: the resistance per cut over its drawn area, a factor over the least fraction of the
  cut either plate covers, and a factor over current. PEX has no current through a via, so a
  `current` table is refused at extraction.

Each layer is a `connect conductors` layer (`pex_via` a `connect via` cut), stated once per
statement; masks are declared layers, and a layer takes `pex_sheet` or `pex_colour`, not both.
Grids ascend strictly from zero or more, every resistance and factor is positive, a density and a
coverage lie within 0 to 1. An effect that leaves a region no width or no thickness is refused,
naming the layer. A layer whose table was read outside its grid is named once in a `note:` line of
the written netlist's header. Every effect at zero magnitude gives the plain run's numbers.

On a layer the `pex_pattern` tables price, the resistance effects apply (`pex_sheet`,
`pex_density`, the sheets of `pex_colour`), as the tables give capacitance only. An effect that
moves capacitance there (`pex_etch`, `pex_profile`, a `pex_colour` shift) is refused, naming the
layer: the tables price the drawn shapes.
