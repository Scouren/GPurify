# Devices

A `device` statement tells GPurify how to find one kind of device in the layout: the marker layer
whose shapes are the devices, the model name LVS compares, and the layers of its terminals. LVS
measures every device it finds, and the ERC voltage rules pass voltage through it.

```text
device <kind> <marker> model "<model>" terminals [<layer>, ...] [<value> ...]
```

```text
device mos       ngate model "nfet"      terminals [poly, diff_sd, diff_sd] on_gate_min 1V
device mos       pgate model "pfet"      terminals [poly, diff_sd, diff_sd] on_gate_max 0V
device resistor  rbody model "rpoly"     terminals [poly_c, poly_c] sheet 300ohm
device capacitor cmim  model "cmim"      terminals [met2, met1] area_cap 2fF/um2 fringe_cap 0.2fF/um
device diode     dio   model "dnw"       terminals [diff, nwell]
device bjt       npn   model "npn"       terminals [base, emitter, coll]
device inductor  ind   model "spiral_2n" terminals [met2, met2] inductance 2nH
```

## Kinds and terminals

The terminals are listed in a fixed order for each kind. A row with a number of terminals its kind
does not take is an error at its line.

| Kind | Terminals, in order |
|---|---|
| `mos` | gate, source, drain, and optionally bulk (without one, a written netlist ties it to the source, and [says so](../pex/output.md)) |
| `bjt` | base, emitter, collector, and optionally substrate |
| `diode` | anode, cathode |
| `capacitor` | top plate, bottom plate, and optionally body |
| `resistor` | two ends, and optionally body |
| `inductor` | two ends |

A body is the substrate or well a PDK's resistor or capacitor model ties to its third pin, as
sky130's `res_high_po_0p35` (`r0 r1 b`) and `cap_var_lvt` (`c0 c1 b`) do. It compares like a
transistor's bulk: it never trades places with an end, and a reference call's body is dropped when
no layout device of its kind has one, so a deck that does not draw it still matches. A reference
calls such a model with three nets (`XR1 a b sub rpoly_3`). An `R` or `C` card's third token is its
value, except for a model whose rows say [`subckt`](#models-that-are-subcircuits), which takes no
value: there a third name is the body, and so is CDL's `$SUB=` (`R1 a b sub rppd w=1u l=2u`).

LVS lets a transistor's source and drain trade places, and a resistor's or an inductor's two ends.
A diode and a capacitor are polar: a reversed diode is a mismatch, and so is a capacitor with its
plates swapped, unless an [`lvs permute`](lvs-controls.md#interchangeable-pins) line makes them
interchangeable. A bipolar's emitter and collector never trade places. A transistor's bulk is
dropped from the reference in the same way when no layout transistor has one.

The model name is what LVS compares against the reference netlist's device. A reference resistor,
capacitor, diode or inductor card that names no model is matched to the deck's one `device` of that
kind. A `mos` row's gate terminal is also where an `antenna` rule connects the gate.

## How a device is recognised

Each shape on the marker layer is one candidate device. A terminal shape belongs to it when the two
share a point, so a source that only abuts the gate marker is under it. Terminal shapes that touch
or overlap are one shape.

![A transistor: a poly strip crosses a diffusion rectangle; the dashed marker ngate is their overlap; the diffusion on either side is the source and drain; W is the marker's extent along the poly, L its extent across](../../diagrams/deck-devices-1.svg)

- **Each terminal position needs a shape of its own.** A source drawn twice with no drain is not a
  transistor with its source and drain shorted: the marker is no device, and LVS reports it as
  `lvs.terminal_net`.
- **Layers repeat in order.** When two positions name one layer (`diff_sd` for both source and
  drain), its shapes fill the positions in the order they were read.
- **The first row wins.** When two `device` rows recognise one marker shape, the row written first
  in the deck takes it.

Write the terminal layers as the deck's own derived layers. The source and drain of a transistor
are `diff not poly`, not `diff`, so that each is a shape of its own beside the gate. Make the
marker the region that is the device, such as `poly and diff and nsdm` for an n-channel gate.

## Values a device states

A device row may end with values that every device of the row stands for. Each is optional, given
once, and only on its own kind:

| Value | Kind | Unit | Meaning |
|---|---|---|---|
| `sheet` | `resistor` | `ohm` (per square) | The body's sheet resistance, for `r` |
| `area_cap` | `capacitor` | `aF/um2`, `fF/um2` | Capacitance per area, for `c` |
| `fringe_cap` | `capacitor` | `aF/um`, `fF/um` | Capacitance per perimeter, for `c` |
| `inductance` | `inductor` | `pH`, `nH`, `uH` | The inductance every device of the row has, as a foundry's fixed inductor cell has one value |
| `on_gate_min` | `mos` | voltage | An n-channel switch: on while its gate can reach this voltage or more |
| `on_gate_max` | `mos` | voltage | A p-channel switch: on while its gate can fall to this voltage or less |
| `vth` | `mos` | voltage | The threshold a switch's channel drops, with `on_gate_min` or `on_gate_max` ([ERC-F1](../erc/voltage.md#erc-f1-static-voltage-propagation)) |
| `gamma` | `mos` | a number, sqrt(V) | The body-effect coefficient, with `phi` and `vth` |
| `phi` | `mos` | voltage | The body effect's surface potential, with `gamma` |
| `fins` | `mos` | a layer | The fin layer: the transistor is sized by its fin count, `nfin` |
| `measure` | `mos` | `edges` | Measure `w` and `l` from the gate's edges and each diffusion as one connected region ([LVS-060](../lvs/devices.md#lvs-060-mos-width-length-and-diffusions)) |
| `measure` | `resistor` | `path` | Measure `w` and `l` along the body's drawn path, between the faces it shares with its two ends ([LVS-061](../lvs/devices.md#lvs-061-resistor-value-width-and-length)) |
| `measure` | `resistor` | `folds` | Measure a body folded back and forth as a serpentine's card states it: the width `w`, one run `l`, the folds `b` and the gap `ps` between two runs ([LVS-061](../lvs/devices.md#lvs-061-resistor-value-width-and-length)) |
| `measure` | `capacitor` | `plate` | Measure `w` and `l` as the sides of a rectangular plate ([LVS-062](../lvs/devices.md#lvs-062-capacitor-value-area-and-perimeter)) |
| `measure` | `bjt` | `emitters` | Count the emitters as `ne`, sum their `ae` and `pe`, and measure the base (`ab`, `pb`) and the collector over it (`ac`, `pc`) ([LVS-064](../lvs/devices.md#lvs-064-bipolar-emitter-area-and-perimeter)) |
| `measure` | `inductor` | `spiral` | Measure a square, hexagonal or octagonal spiral's turns, diameters, trace width and spacing, and its inductance by two closed forms ([LVS-065](../lvs/devices.md#lvs-065-inductor-value)) |
| `corner` | `resistor` | squares | Under `measure path`, the squares a bend's corner counts for; 0.559 when not given |
| `fin_pitch` | `mos` with `fins` | a length | Fin to fin: the transistor's `w` is its fins times the pitch |
| `fin_width` | `mos` with `fins` and `measure edges` | a length | One fin's width: the transistor gets the BSIM-CMG junction terms `asej`, `adej`, `psej` and `pdej` ([LVS-060](../lvs/devices.md#lvs-060-mos-width-length-and-diffusions)) |

A row of any kind can also end with the word `subckt`, which takes no value ([Models that are
subcircuits](#models-that-are-subcircuits)).

### Gate conditions

`on_gate_min` and `on_gate_max` tell the ERC voltage rules when a transistor conducts. A
transistor gives one of the two, or neither, in which case it always conducts. When on, a channel
passes its full voltage range, unless the row states `vth`: then an n-channel passes no higher
than its gate less `vth`, and a p-channel no lower than its gate plus `vth`. `gamma` and `phi`
add the body effect, which raises the threshold as the source rises above the bulk
([ERC-F1](../erc/voltage.md#erc-f1-static-voltage-propagation)).

The gate's reach is the range its net can take from the supplies in the
[design intent](../design-intent.md), so a switch is on in voltage propagation if its gate can
reach the condition at any time. A gate no supply reaches, such as an input of the cell, may take
any voltage, so its transistor conducts. This follows Calibre PERC's conditional voltage
propagation, as Siemens's white paper 81822 states it.

### FinFETs

A FinFET's size is its fin count, not a width. Name the fin layer with `fins`, and each transistor
of the row is sized by the fin shapes under its marker, touching pieces counted once. Such a
transistor measures no `w`, unless the row gives `fin_pitch`: then `w` is its fins times the
pitch, as a FinFET schematic states it. With `fin_width` and `measure edges`, it also gets the
junction terms of a bulk FinFET's source and drain.

```text
device mos NMOS_RVT model "nmos_rvt" terminals [GATE_FET, SD, SD] fins FIN measure edges fin_width 7nm fin_pitch 27nm
```

```text
device mos NMOS_RVT model "nmos_rvt" terminals [GATE_FET, SD, SD] fins FIN
```

![A FinFET: a 150 nm poly gate crosses a diffusion with three horizontal fins; the dashed gate marker covers all three, so nfin is 3](../../diagrams/deck-devices-2.svg)

Here three fins pass under the gate marker, so the transistor's `nfin` is 3, and a reference card
with `nfin=4` is a parameter mismatch.

### Models that are subcircuits

A simulator reads a model either as a `.model`, named on the family's own card (`M`, `Q`, `R`, `C`,
`D`, `L`), or as a `.subckt`, which only an `X` card can call. Which one a model is, is a fact of
the PDK's model files, and one PDK can have both. Say so with `subckt` at the end of the row:

```text
device mos   ngate model "sky130_fd_pr__nfet_01v8" terminals [poly, nsd, nsd, psub] subckt
device diode dio   model "dnw"                     terminals [diff, nwell]
```

Every netlist GPurify writes then has `XM3 d g s b sky130_fd_pr__nfet_01v8 w=... l=...` where it
would have `M3 ...`: SPICE, DSPF, the hierarchical netlists, the ESD sub-networks and the ERC
simulator's benches. Only the name changes. Sizes stay in the unit of
[`netlist_scale`](lvs-controls.md#netlist-scale), or in metres without it. A name from a matched
reference is kept as it is. LVS reads an `X` card that names a deck's model as that device, with or
without the word.

When several rows name one model, all of them say `subckt` or none does: a row without it beside one
with it is an error. A resistor or capacitor with a body is always written as an `X` card, since a
simulator reads a primitive card's third token as its value.

## What LVS measures

LVS measures every device from what is drawn, and compares each value a reference card states,
under the card's name for it, within the [`lvs tolerance`](lvs-controls.md#tolerances) for it.

| Name | Devices | Measured |
|---|---|---|
| `w`, `l` | `mos`, `resistor` | The marker's extent across and along the current. The current runs between the two opposite sides of the marker's box that the source and the drain lie against, however either bends past the gate (a resistor's runs toward its first end). Exact for a straight rectangle. A `mos` whose marker is not a rectangle, or whose diffusion lies against its end too, has no `w` and `l` from its box and needs `measure edges`; a bent resistor body reads its bounding box. A `mos` with `measure edges` reads `w` as the mean of the edges its gate shares with source and drain, and `l` as the gate's area over `w`. |
| `b`, `ps` | `resistor` with `measure folds` | The folds, a count compared exactly, and the least gap between two runs, both 0 for a straight body. A card that leaves `b` out states 0 of them. |
| `nf` | `mos` | 1: a marker is one channel, and fingers in parallel add up. |
| `nfin` | `mos` with `fins` | The fin shapes under the marker, touching pieces counted once. Fingers in parallel add up, `m` multiplies it, and it is compared exactly. |
| `area`, `perim` | every kind | The marker's area, less any hole in it, and its perimeter, a hole's edge included. A resistor, capacitor or diode card may also write them `A` and `P`, or the perimeter `pj`. |
| `as`, `ad`, `ps`, `pd` | `mos` | The area and perimeter of the source's and the drain's shape on its terminal layer, the edge along the channel included. A diffusion between two fingers is shared evenly by the transistors it serves, so fingers in parallel add up to it. |
| `ae`, `pe` | `bjt` | The area and perimeter of the emitter's shape on the second terminal layer. |
| `asej`, `adej`, `psej`, `pdej` | `mos` with `fins`, `fin_width` and `measure edges` | Each fin's strip in the source and in the drain: area `nfin × fin_width × lfin`, perimeter `nfin × (2 lfin + fin_width)`, where `lfin` is half the diffusion's perimeter less twice its edge along the gate. A diffusion two gates share is split evenly and has no end term. |
| `r` | `resistor` with `sheet` | `sheet × l / w` |
| `c` | `capacitor` with `area_cap` or `fringe_cap` | `area_cap × area + fringe_cap × perim`, of the terms given |
| `ind` | `inductor` with `inductance` | The inductance the deck states. A reference `L` card's value is compared as `ind`, never as a length. |

A source, drain or emitter is measured only where it is one shape that no other shape of its
layer touches; drawn in pieces, it is not measured, except a `mos` source or drain under
`measure edges`, which is the whole connected diffusion. A value the deck does not give is not
computed, and never taken as zero: a reference card that states it is reported as
`lvs.undeclared_param`. Nothing measures a capacitor's `w` and `l`.

## Example

```text
grid 5nm
layer diff       = gds(65, 20)
layer poly       = gds(66, 20)
layer nsdm       = gds(93, 44)
layer diff_label = gds(65, 5)
layer poly_label = gds(66, 5)

layer ngate   = poly and diff and nsdm
layer diff_sd = diff not poly

connect conductors [diff_sd, poly]
connect touch_within_layer
connect label diff_label names diff_sd
connect label poly_label names poly

device mos ngate model "nfet" terminals [poly, diff_sd, diff_sd]

lvs tolerance default relative 2%
```

The layout draws a 1 µm by 600 nm diffusion crossed by a 150 nm poly strip. The reference states
the transistor's size and its drain:

```text
.subckt INV_N G S D
M1 D G S S nfet W=0.6u L=0.15u ad=0.24p ps=2.1u
.ends
```

```sh
gpurify lvs mos.gds --deck mos.deck --reference mos.sp
```

```text
rules:
  lvs.floating_net: ran, examined 3 shapes, found 0 violations
  lvs.label_conflict: ran, examined 3 shapes, found 0 violations
  lvs.net_seed_conflict: ran, examined 3 shapes, found 0 violations
  lvs.terminal_net: ran, examined 3 shapes, found 0 violations
  lvs.terminal_count: ran, examined 1 shapes, found 0 violations
violations: 0
lvs: match
...
```

LVS measures `w` as 600 nm across the current and `l` as 150 nm along it. The drain's shape is
400 nm by 600 nm, 0.24 µm², and the source's perimeter is 2 × (450 nm + 600 nm), 2.1 µm.
