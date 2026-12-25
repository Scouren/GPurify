# Device recognition and parameters

These checks cover what LVS measures on each device the deck recognises, and how those values are
compared with the reference netlist's cards. A value outside the tolerance is reported as
`lvs.parameter_mismatch`, and a device of the wrong flavour as `lvs.model_mismatch`.

## Transistors and passives

### LVS-060: MOS width, length and diffusions

**What it catches.** A transistor drawn at another width, length or finger count than the schematic
states, or with source and drain diffusions of another size. Width and length set the drive current
and the matching of a pair. The diffusion areas and perimeters set the junction capacitance that a
post-layout simulation reads.

**How GPurify measures it.** Each shape on the gate marker is one transistor. `w` is the marker's
extent across the current and `l` its extent along it, read from the marker's bounding box. The
current runs between the two opposite sides of that box that the source and the drain lie against,
so a diffusion that bends round the end of its gate, an L or a U, does not turn it. The box is
the channel only when the marker is a rectangle with diffusion on those two sides alone. A bent,
stepped or ring gate, or one whose diffusion also touches its end, gets no `w` and no `l` from its
box: a card that states them is reported as `lvs.undeclared_param`, and the deck needs
`measure edges`. `nf` is 1 for each drawn channel, and fingers merged in parallel add up. `as`, `ad`, `ps` and `pd` are the
area and perimeter of the source and drain shapes on their terminal layer, the edge along the gate
included, as BSIM4 counts them with `perMod=1`. A diffusion shared by two fingers is split evenly
between them. `area` and `perim` are the marker's own. GPurify compares only the parameters the
reference card states.

With `measure edges` on the `device` line, the gate is measured by its edges instead, as KLayout's
MOS3 and MOS4 extractors do. `w` is the mean of the edge length the gate shares with its source
and the edge length it shares with its drain, and `l` is the gate's area over `w`:
\\[ w = \frac{w_s + w_d}{2}, \qquad l = \frac{A_\mathit{gate}}{w} \\]
A straight gate 1 µm across and 0.15 µm long reads `w` 1 µm and `l` 0.15 µm, as from its box. An
L-shaped gate 0.15 µm thick whose source side runs 2.1 µm and drain side 1.8 µm reads `w`
1.95 µm and `l` 0.15 µm. The source and the drain are
each the whole connected diffusion on their terminal layer, however many touching pieces draw
it, so `as`, `ad`, `ps` and `pd` measure a diffusion drawn as abutting rectangles as one shape.
A diffusion shared by two fingers is still split evenly. The source and drain must abut the gate,
as they do when the deck derives them as diffusion not poly.

A FinFET row (`fins`, see [LVS-076](#lvs-076-finfet-size-by-fin-count)) with `fin_pitch` reads `w`
as its fins times the pitch, the width a FinFET schematic states. With `fin_width` and
`measure edges` it also gets the source and drain junction terms of a bulk FinFET, the BSIM-CMG
instance parameters `asej`, `adej`, `psej` and `pdej`, by the definitions of FreePDK3's IC
Validator runset. Each fin is a strip `fin_width` wide that leaves the gate across the diffusion,
`lfin` long, half the diffusion's perimeter less twice the edge it shares with the gate (a
rectangle's extent away from the gate):
\\[ A_j = n_\mathit{fin}\, w_\mathit{fin}\, l_\mathit{fin}, \qquad P_j = n_\mathit{fin}\,(2\, l_\mathit{fin} + w_\mathit{fin}) \\]
The perimeter leaves out the edge under the gate. A diffusion two gates share is split evenly
between them and has no end term, since its fins end under a gate at both ends; FreePDK3 halves
the longer of a transistor's two sides and drops its end, which agrees where the longer side is
the shared one. A side that shares no edge with its gate has no junction. ASAP7's `INVx1` reads
`asej` 525 nm² and `psej` 171 nm on each side of each transistor (three 7 nm fins, 25 nm of
diffusion). A parallel merge does not yet sum these four terms, so a schematic that states them
on fingers it draws apart does not match.

![Reference card W 1 µm, L 0.18 µm beside the drawn nfet, W 1 µm across the gate and L 0.15 µm along it; L is marked as the mismatch](../../diagrams/lvs-060.svg)

**In the deck.**

```text
device mos <marker> model "<model>" terminals [<gate>, <source/drain>, <source/drain>, [<bulk>]] [measure edges]
```

```text
device mos ngate model "nfet" terminals [poly_c, nsd, nsd]
```

This line is already in [the example deck](README.md#the-example-deck). See
[Devices](../deck/devices.md) for the statement.

**Example violation.** The layout is one n-channel transistor, 1 µm wide and 0.15 µm long, with
0.7 µm of diffusion on each side. The reference card states a 0.18 µm length and the drain's
area and perimeter:

```text
.subckt mos G S D
M1 D G S S nfet W=1u L=0.18u AD=0.7p PS=3.4u
.ends
```

```sh
gpurify lvs mos.gds --deck example.deck --reference mos_l.spice
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.parameter_mismatch error layer ngate at (700 nm, 0 nm) on shape 0: l is 1.5e-7 on layout nfet, 1.8e-7 on reference M1 (nfet)
```

The drawn length, 0.15 µm, is 17% short of the card's 0.18 µm. The drain's 0.7 µm² and
3.4 µm agree, so they are not reported.

**Status and limits.** Partial. Without `measure edges`, `w` and `l` come from the marker's
bounding box, so a gate that is not a straight rectangle has neither, and a source or drain drawn in more than
one touching piece is not measured. With it, a gate that shares no edge with its source or its
drain has no `w` or `l`, so a card that states them is reported as `lvs.undeclared_param`, and a
gate whose source and drain are one diffusion has no `as`, `ad`, `ps` or `pd`. Magic sizes a gate
that is not a rectangle its own way and disagrees on a notched gate's `w` and `l`
(`tests/xcheck/mos_measure.tsv`). Fingers merged in series are refused, not combined. `nf` counts
drawn channels only: a card's `nf` agrees with the number of fingers merged
into the device. When the deck lists no bulk terminal, the reference card's bulk is dropped, and an
`lvs note:` line says how many were.

**Sources.** KLayout LVS MOS3 and MOS4 device extractors
(<https://www.klayout.de/doc/about/lvs_ref.html>); Netgen
(<http://opencircuitdesign.com/netgen/reference.html>); SkyWater SKY130 Netgen setup; BSIM4
(<https://bsim.berkeley.edu/models/bsim4/>).

### LVS-061: Resistor value, width and length

**What it catches.** A resistor drawn at another width or length than the schematic states, so its
resistance differs. A wrong bias or feedback resistor shifts a circuit's operating point and gain.

**How GPurify measures it.** `w` and `l` are the resistor body's extent across and along the
current, read from the marker's bounding box. With `measure path` on the `device` line they are
measured along the drawn path instead: `w` is the mean of the two faces the body shares with its
ends, and
\\[ l = \frac{A}{w} - k \, w \, (1 - c) \\]
where \\( A \\) is the body's area, \\( k \\) the number of its inner (reflex) corners and
\\( c \\) the squares one corner counts for. The default \\( c = 0.559 \\) is Hall's
conformal-mapping value for the corner square of a bend (Thin Solid Films 1, 1967). KLayout and
Magic count a corner as a whole square, which is `corner 1`. A body 0.2 µm wide bent once, 1.8 µm
of area over its width, gives \\( l = 1.8 - 0.2 \cdot 0.441 = 1.7118 \\) µm. A body that is not
drawn on the axes, has a hole, or does not share a face with two distinct ends measures no `w` or
`l`. With `measure folds` they are what the card of a serpentine states, as IHP's `rppd` does:
`w`, the folds `b`, the gap `ps` between two runs, and in `l` one run from its end to
the far side of its turn: its straight part \\( s \\) and, where \\( b > 0 \\), one \\( w \\). The straight part
is the mean one, from
\\[ \frac{A}{w} = (b + 1) \, s + 2 b w + \sum \mathit{gaps} \\]
A body 0.5 µm wide with two straight runs of 1 µm and 0.2 µm between them has `l` = 1.5 µm, `b` = 1
and `ps` = 0.2 µm. A body with a corner that is no fold (an L, a step) measures none of the four. A
card without `b` is of a straight resistor, and a folded one in its place is a mismatch. With a
`sheet` resistance on the `device` line,
\\[ r = \mathit{sheet} \cdot \frac{l}{w} \\]
where \\( l \\) and \\( w \\) are the body's length and width. A 300 Ω sheet over a body 5 µm long
and 0.5 µm wide gives 300 Ω × 10 = 3 kΩ. A card's positional value (`R1 a b 1k rpoly`) is read as
`r`. A card that names no model is the deck's one resistor.

![Reference card r 2.5 kΩ beside the drawn poly resistor, l 5 µm and w 0.5 µm under rpm, giving 3 kΩ; r is marked as the mismatch](../../diagrams/lvs-061.svg)

**In the deck.**

```text
device resistor <marker> model "<model>" terminals [<end>, <end>] [sheet <resistance>] [measure path | measure folds] [corner <squares>]
```

```text
device resistor rbody model "rpoly" terminals [poly_c, poly_c] sheet 300ohm
```

This line is already in [the example deck](README.md#the-example-deck). See
[Devices](../deck/devices.md) for the statement.

**Example violation.** The layout is one poly resistor, 0.5 µm wide and 5 µm long. The reference
states 2.5 kΩ:

```text
.subckt res A B
R1 A B rpoly r=2.5k w=0.5u l=5u
.ends
```

```sh
gpurify lvs res.gds --deck example.deck --reference res.spice
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.parameter_mismatch error layer rbody at (500 nm, 0 nm) on shape 0: r is 3e3 on layout rpoly, 2.5e3 on reference R1 (rpoly)
```

The drawn resistor is 3 kΩ against the card's 2.5 kΩ; its `w` and `l` agree.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `sheet` | resistance per square | The body's sheet resistance. Without it, `r` is not measured, and a card that states `r` is reported as `lvs.undeclared_param`. |
| `measure path` | | Measure `w` and `l` along the drawn path rather than from the bounding box. |
| `measure folds` | | Measure `w`, one run `l`, the folds `b` and the gap `ps` of a body folded back and forth. |
| `corner` | squares, more than 0 and at most 1 | Under `measure path`, what one corner of a bend counts for. 0.559 when not given. |

**Status and limits.** Partial. Without `measure path` or `measure folds` a bent body reads its bounding box, so its
`w`, `l` and `r` are wrong. Under either, a body that is not drawn on the axes, or one whose current
does not run end to end between two faces (a contact in its middle, a branch), measures nothing.
Resistors in series merge only under `lvs topology relaxed` (see
[Netlist reduction](reduction.md)).

**Sources.** KLayout LVS resistor extractor (<https://www.klayout.de/doc/about/lvs_ref.html>);
Magic resistor extraction.

### LVS-062: Capacitor value, area and perimeter

**What it catches.** A capacitor drawn at another size than the schematic states. A wrong capacitor
moves a filter's corner, a loop's stability margin or a sampling network's settling.

**How GPurify measures it.** `area` and `perim` are the marker's area and perimeter, a hole's edge
included. With `area_cap` and `fringe_cap` on the `device` line,
\\[ c = \mathit{area\\_cap} \cdot \mathit{area} + \mathit{fringe\\_cap} \cdot \mathit{perim} \\]
of the terms given. A 5 µm by 5 µm plate at 2 fF/µm² gives 50 fF. With `measure plate` on the
`device` line, a plate that is a rectangle also measures `w`, its shorter side, and `l`, its
longer one. Any other plate, an L shape or one with a hole, measures only `area` and `perim`, and
a card that states `w` or `l` is reported as `lvs.undeclared_param`. A card may write a plate's
sides either way round: a card's `w` and `l` too are read the shorter first. A card's `A` and `P` are read as
`area` and `perim`. A card's positional value is read as `c`, and a card that names no model
is the deck's one capacitor.

![Reference card c 40 fF beside the drawn 5 µm by 5 µm MiM capacitor, 2 fF/µm² giving 50 fF; c is marked as the mismatch](../../diagrams/lvs-062.svg)

**In the deck.**

```text
device capacitor <marker> model "<model>" terminals [<top>, <bottom>] [area_cap <c/area>] [fringe_cap <c/length>] [measure plate]
```

```text
device capacitor capm model "cmim" terminals [met2, met1] area_cap 2fF/um2
```

This line is already in [the example deck](README.md#the-example-deck). See
[Devices](../deck/devices.md) for the statement.

**Example violation.** The layout is one MiM capacitor, 5 µm by 5 µm. The reference states 40 fF:

```text
.subckt cap T B
C1 T B cmim c=40f
.ends
```

```sh
gpurify lvs cap.gds --deck example.deck --reference cap.spice
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.parameter_mismatch error layer capm at (0 nm, 0 nm) on shape 0: c is 5e-14 on layout cmim, 4e-14 on reference C1 (cmim)
```

The drawn plate gives 50 fF against the card's 40 fF.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `area_cap` | capacitance per area | The capacitance of 1 µm² of the marker. |
| `fringe_cap` | capacitance per length | The capacitance of 1 µm of the marker's edge. |

**Status and limits.** Partial. Without `measure plate`, or for a plate that is not a rectangle,
a capacitor has no `w` or `l`; no tool compared here states a capacitor's sides. Without `area_cap` or `fringe_cap`,
`c` is not measured, and a card that states it is reported as `lvs.undeclared_param`.

**Sources.** KLayout LVS capacitor extractor (<https://www.klayout.de/doc/about/lvs_ref.html>);
Magic capacitor extraction.

### LVS-063: Diode area and perimeter

**What it catches.** A diode drawn at another size than the schematic states, or wired the other
way round. A diode's area sets its leakage and its current capacity, as in an ESD or
temperature-sensing diode.

**How GPurify measures it.** `area` is the marker's area with any hole taken out. `perim` is the
length of every edge, a hole's included. A card's `A`, `P` and `pj` are read as `area` and `perim`.
Anode and cathode are compared as such, so a reversed diode is a mismatch. A card that names no
model is the deck's one diode.

![Reference card area 3 µm² beside the drawn 2 µm by 2 µm n diode under dmark, area 4 µm²; area is marked as the mismatch](../../diagrams/lvs-063.svg)

**In the deck.**

```text
device diode <marker> model "<model>" terminals [<anode>, <cathode>]
```

```text
device diode ndiode model "dn" terminals [psub, nsd]
```

This line is already in [the example deck](README.md#the-example-deck). See
[Devices](../deck/devices.md) for the statement.

**Example violation.** The layout is one n diode, 2 µm by 2 µm, with a p tap for its anode. The
reference states 3 µm²:

```text
.subckt dio K VSS
D1 VSS K dn area=3p perim=8u
.ends
```

```sh
gpurify lvs diode.gds --deck example.deck --reference diode.spice
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.parameter_mismatch error layer ndiode at (0 nm, 0 nm) on shape 0: area is 4e-12 on layout dn, 3e-12 on reference D1 (dn)
```

The drawn diode is 4 µm² against the card's 3 µm²; its 8 µm perimeter agrees.

> [!WARNING]
> A diode whose two nets touch nothing else pairs by structure either way round. Here a card
> `D1 K VSS dn` reports `match`. Add `lvs ports_by_name` to hold each port to its label, and the
> reversed diode is reported.

**Status and limits.** Implemented. No known limits.

**Sources.** KLayout LVS diode extractor (<https://www.klayout.de/doc/about/lvs_ref.html>).

### LVS-064: Bipolar emitter area and perimeter

**What it catches.** A bipolar transistor drawn with another emitter size than the schematic
states. The emitter area sets the collector current at a given base voltage, so a bandgap
reference built from mismatched emitters gives the wrong voltage.

**How GPurify measures it.** `ae` and `pe` are the area and perimeter of the emitter's shape on
the second terminal layer. `area` and `perim` are the marker's own. With `measure emitters` on the
`device` line, every distinct emitter region under the marker counts once in `ne`, touching
pieces as one; `ae` and `pe` are the sum over them, as KLayout states a multi-emitter device once
its single-emitter devices are combined. `ab` and `pb` are the base region's area and perimeter,
and `ac` and `pc` those of the collector region's overlap with the base: the whole base when the
collector encloses it. Base, emitter and collector are
compared as such, and the emitter and collector never trade places.

![Reference card ae 1.5 µm² beside the drawn pnp, a 1 µm by 1 µm emitter in the n well; ae is marked as the mismatch](../../diagrams/lvs-064.svg)

**In the deck.**

```text
device bjt <marker> model "<model>" terminals [<base>, <emitter>, <collector>] [measure emitters]
```

```text
device bjt pnp model "pnp" terminals [nwell, psd, psub]
```

This line is already in [the example deck](README.md#the-example-deck). See
[Devices](../deck/devices.md) for the statement.

**Example violation.** The layout is one vertical pnp with a 1 µm by 1 µm emitter. The reference
states 1.5 µm²:

```text
.subckt bjt B E C
Q1 C B E pnp ae=1.5p pe=4u
.ends
```

```sh
gpurify lvs bjt.gds --deck example.deck --reference bjt.spice
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.parameter_mismatch error layer pnp at (-500 nm, -500 nm) on shape 0: ae is 1e-12 on layout pnp, 1.5e-12 on reference Q1 (pnp)
```

The drawn emitter is 1 µm² against the card's 1.5 µm²; its 4 µm perimeter agrees.

**Status and limits.** Partial. Without `measure emitters`, the emitter count `ne` is not
measured, and an emitter drawn in more than one touching piece is not measured. `ne`, `ab`, `pb`,
`ac` and `pc` are compared with a card that states them but are not written on a SPICE card. The
shipped `sky130` deck recognises no bipolar.

**Sources.** KLayout LVS BJT3 and BJT4 device extractors
(<https://www.klayout.de/doc/about/lvs_ref.html>).

### LVS-065: Inductor value

**What it catches.** An inductor cell of another value than the schematic states, or one placed
where the schematic has none. A wrong inductor detunes an oscillator or a matching network.

**How GPurify measures it.** Each shape on the marker is one inductor with two interchangeable
ends. Its `ind` is the `inductance` that the `device` line states, the same for every device of
the line, as a foundry's fixed inductor cell has one value. A reference `L` card's positional value
or `l=` is read as `ind`, never as a length. In parallel, inductors count as `m`; under
`lvs topology relaxed`, they combine harmonically in parallel and add in series.

With `measure spiral` on the `device` line, the marker is read as a planar spiral, one polygon
without holes whose leads are on other layers. Its edges name its shape: a square, an octagon
(45-degree edges) or a hexagon (edges at 30 degrees to vertical flats, or 60 degrees to horizontal
ones). A line through the centre of its box runs out along each half-axis that meets a flat side
square on, and crosses the trace once per turn. From those crossings come `nturns` (to a quarter
turn, a half for a hexagon), `w` (the mean trace width), `s` (the mean gap between neighbouring
turns), `din` (the hole across the centre) and `dout` (the outermost trace edges across it), each
the mean over the axes used. From them, the inductance by the two closed forms of Mohan et al.
(1999), with \\( d_\mathit{avg} = (d_\mathit{out} + d_\mathit{in}) / 2 \\) and
\\( \rho = (d_\mathit{out} - d_\mathit{in}) / (d_\mathit{out} + d_\mathit{in}) \\):
\\[ L_\mathit{wheeler} = \frac{K_1 \mu_0 n^2 d_\mathit{avg}}{1 + K_2 \rho}, \qquad
L_\mathit{sheet} = \frac{\mu_0 n^2 d_\mathit{avg} c_1}{2} \left( \ln \frac{c_2}{\rho} + c_3 \rho + c_4 \rho^2 \right) \\]
with the paper's coefficients for each shape. They are compared as `ind_wheeler` and `ind_sheet`;
the deck's `inductance` stays `ind`, and with both, `ind_delta` is `ind_sheet` less `ind`. A
square coil of 2 turns, 20 µm across with a 10 µm hole, gives 92.05 pH and 91.00 pH.

![Reference card 3 nH beside the drawn inductor marker between two met1 pads, whose deck value is 2 nH; ind is marked as the mismatch](../../diagrams/lvs-065.svg)

**In the deck.**

```text
device inductor <marker> model "<model>" terminals [<end>, <end>] [inductance <inductance>] [measure spiral]
```

```text
device inductor indm model "ind" terminals [met1, met1] inductance 2nH
```

This line is already in [the example deck](README.md#the-example-deck). See
[Devices](../deck/devices.md) for the statement.

**Example violation.** The layout is one inductor marker between two met1 pads. The reference
states 3 nH:

```text
.subckt coil A B
L1 A B 3n ind
.ends
```

```sh
gpurify lvs ind.gds --deck example.deck --reference coil.spice
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.parameter_mismatch error layer indm at (500 nm, 0 nm) on shape 0: ind is 2e-9 on layout ind, 3e-9 on reference L1 (ind)
```

The deck's 2 nH differs from the card's 3 nH.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `inductance` | inductance | The value of every inductor the line recognises. |
| `measure spiral` | | Measure the spiral's geometry and compute its inductance from it. |

**Status and limits.** Partial. Without `measure spiral` the value comes from the deck, and no
public PDK deck states one. Under it, a spiral of any other shape, one whose centre is not in its
hole, one drawn with its leads on the marker layer across a half-axis, or a marker with a hole
measures nothing, and a card that states `nturns`, `dout`, `din`, `w` or `s` is reported as
`lvs.undeclared_param`. The two forms are the paper's fits, within a few percent of a field solver
for the coils it tabulates; no field solver is run here. The spiral's geometry is not written on
an `L` card.

**Sources.** KLayout LVS inductor device class (<https://www.klayout.de/doc/about/lvs_ref.html>);
S. S. Mohan, M. del Mar Hershenson, S. P. Boyd and T. H. Lee, "Simple accurate expressions for
planar spiral inductances", IEEE Journal of Solid-State Circuits 34(10), 1999;
IHP SG13G2 layout rules, section 6.12; Netgen `parallel` and `series` properties
(<http://opencircuitdesign.com/netgen/reference.html>).

## Flavours, cell devices and limits

### LVS-066: Device flavour by implant marker

**What it catches.** A transistor drawn with the wrong threshold implant: a high-Vt device where
the schematic asks for a regular one, or the reverse. Topology and size are right, but the
threshold voltage, leakage and speed are not.

**How GPurify measures it.** A flavour is a `device` line of its own, with a marker that includes
the implant: `ngate and hvtp` for the high-Vt transistor. The plain flavour's marker excludes it:
`ngate not hvtp`. Each gate then belongs to exactly one model, and a model swap is reported as
`lvs.model_mismatch` (see [Comparison checks](compare.md#lvs-013-paired-device-with-a-different-model)).
If the plain line does not exclude the implant, a high-Vt gate is two devices, one of each model.

![Reference card M1 nfet beside the drawn transistor with the hvtp implant over its gate, recognised as nfet_hvt; the model is marked as the mismatch](../../diagrams/lvs-066.svg)

**In the deck.** No statement of its own. Write one marker layer and one `device` line per flavour:

```text
layer <flavour marker> = <gate> and <implant>
layer <plain marker> = <gate> not <implant>
```

```text
layer hvtp = gds(78, 44)
layer ngate_hvt = ngate and hvtp
layer ngate_svt = ngate not hvtp
device mos ngate_svt model "nfet" terminals [poly_c, nsd, nsd]
device mos ngate_hvt model "nfet_hvt" terminals [poly_c, nsd, nsd]
```

These lines replace the `device mos ngate` line of [the example deck](README.md#the-example-deck).
The shipped `sky130` and `asap7` decks recognise their threshold flavours this way.

**Example violation.** The layout is one n-channel transistor with the high-Vt implant drawn over
its gate. The reference card asks for the regular model:

```text
.subckt mos G S D
M1 D G S S nfet W=1u L=0.15u
.ends
```

```sh
gpurify lvs hvt.gds --deck hvt.deck --reference mos.spice
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.model_mismatch error layer ngate_hvt at (700 nm, 0 nm) on shape 0: layout nfet_hvt is paired with reference M1 (nfet), another model
```

The drawn gate is `nfet_hvt`, against the card's `nfet`. The same layout without the implant
matches.

**Status and limits.** Expressible. No known limits.

**Sources.** GF180MCU design manual, Appendix A; IHP SG13G2 LVS decks; SkyWater SKY130 device
details (<https://skywater-pdk.readthedocs.io/en/main/rules/device-details.html>).

### LVS-067: Subcircuit-modelled devices

**What it catches.** A device whose PDK model is a subcircuit, written in the schematic as an `X`
call: a resistor or a fixed cell such as a VPP capacitor or an ESD clamp. Read as an ordinary
subcircuit, its body would be flattened into devices the layout never draws, and the comparison
would fail on every such device.

**How GPurify measures it.** An `X` call or a Spectre instance whose subcircuit name is a model a
`device` line names is that device, even where the netlist defines a subcircuit of that name. The
subcircuit's body is not read, and it is never taken as the top. The call's parameters are compared
as a card's are. A PDK resistor or capacitor model whose third pin is its body, as sky130's
`res_high_po_0p35` (`r0 r1 b`) and `cap_var_lvt` (`c0 c1 b`) are, is called with three nets; the
third compares like a transistor's bulk, so the deck's `device` line names the body's layer as a
third terminal, or the body is dropped when no layout device of that kind has one (see
[Devices](../deck/devices.md#kinds-and-terminals)). A fixed
cell recognised by its name is a black box instead, compared by its pins (see
[Equivalence, swappable pins and black boxes](equivalence.md)).

![Reference XR1 calling rpoly, r 2.5 kΩ, with the rpoly subcircuit not read, beside the drawn rpoly resistor of 3 kΩ; r is marked](../../diagrams/lvs-067.svg)

**In the deck.** Nothing to write in the deck beyond the model's `device` line. Run LVS with a
reference netlist.

**Example violation.** The layout is the poly resistor of [LVS-061](#lvs-061-resistor-value-width-and-length).
The reference defines an `rpoly` subcircuit, as a PDK library does, and calls it:

```text
.subckt rpoly a b
.ends
.subckt res A B
XR1 A B rpoly w=0.5u l=5u r=2.5k
.ends
```

```sh
gpurify lvs res.gds --deck example.deck --reference xres.spice
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.parameter_mismatch error layer rbody at (500 nm, 0 nm) on shape 0: r is 3e3 on layout rpoly, 2.5e3 on reference XR1 (rpoly)
```

`XR1` is compared as an `rpoly` resistor: the drawn 3 kΩ against the call's 2.5 kΩ.

**Status and limits.** Partial. A fixed cell recognised by its name has no parameters compared.
GPurify does not recognise a subcircuit by the topology of its drawn devices. A resistor with a
body never merges in series. See
[issue 10](https://github.com/OpenFAT/GPurify/issues/10).

**Sources.** Magic `subcircuit` and `rsubcircuit` device extraction; KLayout SPICE reader
`wants_subcircuit` (<https://www.klayout.de/doc/about/lvs_ref.html>); IHP SG13G2 LVS decks.

### LVS-068: Device count and parameter range limits

**What it catches.** A device drawn outside the sizes its model is valid for, and more or fewer
devices of a model than the foundry allows. A transistor below the model's minimum width simulates
without error but is not characterised. IHP SG13G2 recommends a maximum number of `npn13G2`
emitters on a chip.

**How GPurify measures it.** These checks read only the layout's devices, and the comparison's
verdict does not depend on them. `lvs range` holds every layout device of the model to bounds on a measured parameter; a
value at a bound is legal. A device out of range is reported as `lvs.param_range` on its marker. A
device whose parameter was not measured makes the rule refused. `lvs count` holds the number of the
model's layout devices to bounds, reported as `lvs.device_count`. Over the maximum, the row sits on
the first device past it; under the minimum, on the model's first device.

![Two drawn nfets, W 1 µm and W 3 µm: the first is marked below a 2 µm minimum width, the second as the device past a count of 1](../../diagrams/lvs-068.svg)

**In the deck.**

```text
lvs range "<model>" <param> [>= <min>] [<= <max>]
lvs count "<model>" [>= <min>] [<= <max>]
```

```text
lvs range "nfet" w >= 2um
lvs count "nfet" <= 1
```

Added to [the example deck](README.md#the-example-deck). See
[LVS controls](../deck/lvs-controls.md).

**Example violation.** The layout is two n-channel transistors, 1 µm and 3 µm wide, and the
reference states both:

```text
.subckt two G S D D2
M1 D G S S nfet W=1u L=0.15u
M2 D2 G S S nfet W=3u L=0.15u
.ends
```

```sh
gpurify lvs two.gds --deck limits.deck --reference two.spice
```

```text
lvs: match
...
rules:
...
  lvs.param_range: ran, examined 2 shapes, found 1 violations
  lvs.device_count: ran, examined 1 shapes, found 1 violations
violations: 2
  lvs.param_range error layer ngate at (700 nm, 1000 nm) measured 1000 nm against limit 2000 nm on shape 0
  lvs.device_count error layer ngate at (3450 nm, 3000 nm) measured 2 against limit 1 on shape 1
```

The 1 µm transistor's gate at (700 nm, 1000 nm) is under the 2 µm minimum. The second gate, at
(3450 nm, 3000 nm), is the device past the count of 1. The circuits still match.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `>=` | length, area or count | The smallest legal value. |
| `<=` | length, area or count | The largest legal value. |

**Status and limits.** Implemented. `lvs range` takes `w`, `l`, `perim`, `ps`, `pd`, `pe`, `area`,
`as`, `ad`, `ae`, `nf` and `nfin`. A bipolar with several emitters counts once, since a device is
one marker.

**Sources.** IHP SG13G2 layout rules, `npn13G2.bR`; GF180MCU design manual, Appendix A; Magic
device parameter limits.

## Layout-dependent effects and fins

### LVS-074: Layout-dependent effect parameters

**What it catches.** A transistor whose distance to the edge of its active area, or to the edge of a
well, differs from what a post-layout netlist states. Shallow-trench stress and well proximity
shift a transistor's threshold and mobility, so two transistors of one size placed differently do
not match.

**How GPurify measures it.** `sa` and `sb` are the distances from the gate's two edges across the
channel to the ends of the active area `od`. Where that end is not straight, GPurify takes BSIM4's
effective distance, the average of \\( 1/(SA + L/2) \\) over the gate's width. The two are compared
as a pair, smaller first, since BSIM4's stress model reads only their inverse sum. With `well`,
GPurify computes `sca`, `scb` and `scc` from the median distances between each gate edge and the
first well edge beyond it, by the closed forms of Silvaco's application note. A distance past
`max` reads as `max`.

`sd` is the finger spacing: since each drawn channel is one device, the gap along the channel from
the gate to the nearest other gate in the same stretch of active area, the smaller side's where
there is one on each side. A gate with no neighbour within `max` gets no `sd`.

A gate that is not a rectangle is cut into slices across its width, each of one length. Its
effective width is the slices' widths summed, and its effective length is BSIM's slice sum,
\\( W/L = \sum_i w_i / l_i \\), as if each slice were a channel in parallel. Each slice reads
its own distances from its own edges, \\( 1/(SA + L/2) = \sum_i (w_i/W) / (sa_i + l_i/2) \\),
and the well distances of its ends enter the medians. A gate 150 nm long over 400 nm of its width
and 200 nm over the other 600 nm has an effective length of 1000 / (400/150 + 600/200), 176.5 nm.

A hole in the active area or in the well is an edge like any other. A hole in the active area
ends the strips of the gate's width it crosses, so it enters `sa` and `sb`; a hole in the well
is the first well edge outward from a gate edge it faces, so it enters `sca`, `scb` and `scc`.

![Reference card sa 0.5 µm and sb 0.7 µm beside the drawn nfet, 0.7 µm of diffusion on each side of the gate; sa is marked as the mismatch](../../diagrams/lvs-074.svg)

**In the deck.**

```text
lvs lde "<model>" od <layer> max <length> [well <layer> scref <length>]
```

```text
lvs lde "nfet" od diff max 10um
```

Added to [the example deck](README.md#the-example-deck). See
[LVS controls](../deck/lvs-controls.md).

**Example violation.** The layout is the transistor of
[LVS-060](#lvs-060-mos-width-length-and-diffusions), with 0.7 µm of diffusion on each side of the
gate. The reference states 0.5 µm on one side:

```text
.subckt mos G S D
M1 D G S S nfet W=1u L=0.15u sa=0.5u sb=0.7u
.ends
```

```sh
gpurify lvs mos.gds --deck lde.deck --reference mos_lde.spice
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.parameter_mismatch error layer ngate at (700 nm, 0 nm) on shape 0: sa is 7e-7 on layout nfet, 5e-7 on reference M1 (nfet)
```

The drawn transistor's smaller distance is 0.7 µm, against the card's 0.5 µm. Without the `lvs lde`
line, the card's `sa` and `sb` are reported as `lvs.undeclared_param`.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `od` | layer | The active area that `sa` and `sb` are measured to. Required. |
| `max` | length | The largest distance measured; a farther edge reads as this. Required. |
| `well` | layer | The well that `sca`, `scb` and `scc` are measured to. Needs `scref`. |
| `scref` | length | BSIM4's reference distance for the well-proximity integrals. Needs `well`. |

**Limits.** The ERC rule `lde_limit`, run with `gpurify erc`, reads the same measurement for the
transistors of the models it names. It reports a transistor whose `sa`, `sb`, `sd` or well distance
(the nearest of SC1 to SC4) is under `min`, so LVS and the limit read one distance:

```text
rule <id> lde_limit(; models: ["<model>", ..], measure: sa | sb | sd | well, min: <length>)
```

```text
rule nfet.lod lde_limit(; models: ["nfet"], measure: sa, min: 300nm)
```

A model with no `lvs lde` line is refused, not passed. A transistor the measure does not reach (no
neighbour for `sd`, no well for `well`) is not examined.

**Status and limits.** Partial. OD-to-OD spacing and the poly spacing effect are not limits
`lde_limit` has. `sd`, the spacing between fingers of one instance, is not measured,
since each device is one channel. A gate that is not one rectangle inside the active area is not
measured. Holes in the active area or the well are read as solid. The layers, `max` and `scref`
come from the deck, and no open PDK deck states them.

**Sources.** BSIM4, layout-dependent parasitics and stress effect model
(<https://bsim.berkeley.edu/models/bsim4/>); Silvaco, "Well Proximity and STI Stress Effect
Parameters Extraction in SmartDRC/LVS" (2022).

### LVS-076: FinFET size by fin count

**What it catches.** A FinFET drawn with another number of fins than the schematic states. A
FinFET's width is quantised to whole fins, so the fin count is its size, and a missing fin changes
the drive current by a whole step.

**How GPurify measures it.** With `fins` on the `device` line, each transistor is sized by the
shapes of the fin layer under its marker, touching pieces counted once, as `nfin`. Such a
transistor measures no `w`. Fingers merged in parallel add up their fins, `m` multiplies them, and
`nfin` is compared exactly.

![Reference card nfin 4 beside the drawn n-channel side of INVx2, two gates over three fins each, merged in parallel to nfin 6; nfin is marked](../../diagrams/lvs-076.svg)

**In the deck.**

```text
device mos <marker> model "<model>" terminals [<gate>, <source/drain>, <source/drain>] fins <fin layer>
```

```text
device mos NMOS_RVT model "nmos_rvt" terminals [GATE_FET, SD, SD] fins FIN
```

This line is from the shipped `asap7` deck, which sizes all eight of its transistor models this
way and leaves the schematic's `w` out of the comparison. See [Devices](../deck/devices.md).

**Example violation.** The layout is the ASAP7 cell `INVx2_ASAP7_75t_R`, whose n-channel side is
two fingers of three fins. The reference is its CDL with the n-channel `nfin` changed to 4:

```text
.SUBCKT INVx2_ASAP7_75t_R A VDD VSS Y
MM0 Y A VSS VSS nmos_rvt w=162.00n l=20n nfin=4
MM1 Y A VDD VDD pmos_rvt w=162.00n l=20n nfin=6
.ENDS
```

```sh
gpurify lvs INVx2_ASAP7_75t_R.gds --deck asap7 --reference INVx2_nfin4.cdl
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.parameter_mismatch error layer NMOS_RVT at (71 nm, 27 nm) on shape 0: nfin is 6 on layout nmos_rvt (1 more merged), 4 on reference MM0 (nmos_rvt)
lvs merges:
  layout parallel: 4 devices in 2 groups, each one device
```

The two n-channel fingers merge into one transistor of 6 fins, against the card's 4. With the
cell's own CDL, `nfin=6`, the cell matches.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `fins` | layer | The fin layer whose shapes under the marker give `nfin`. |

**Status and limits.** Implemented. No known limits.

**Sources.** ASAP7 predictive PDK (<https://github.com/The-OpenROAD-Project/asap7>);
`asap7sc7p5t_28` standard-cell CDL; BSIM-CMG `NFIN` (<https://bsim.berkeley.edu/models/bsimcmg/>).

### LVS-084: Device property programs

**What it catches.** A device whose property, computed from its geometry the way the deck states,
differs from the schematic's: a junction area by a foundry's formula, a shared-edge length, a count
of shapes, where no recogniser measures it so.

**How GPurify measures it.** A deck program names properties as expressions over the device's
geometry: `area`, `perimeter`, `shared_edge` and `count` of its marker, terminals and the layers it
reads, `shared` for a diffusion's transistors, and its measured `w` and `l`. Each recogniser's
program is compiled once to a flat table of instructions and run over its devices in batches. A
property named as a measured one replaces it; any other is written on the netlist card and
compared by LVS under its own name, under the same tolerances and controls.

**In the deck.**

```text
properties <macro>(<layer>, ...) (<property> = <expression>, ...)
device <kind> <marker> ... properties <macro>(<layer>, ...)
device <kind> <marker> ... properties (<property> = <expression>, ...)
```

```text
properties junction(d) (as = area(source) / shared(source), sab = shared_edge(seed, d))
device mos gate_n model "nmos" terminals [poly, diff_active, diff_active] properties junction(diff_active)
```

See [Device property programs](../deck/properties.md) for the places, functions and errors.

**Example violation.** With the `junction` program above, a reference card stating `sab=1.5u`
for a transistor whose gate shares 1 um of edge with its diffusions reports a parameter mismatch
on `sab`, as for any measured property.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `properties` | macro call or program | The device's property program. |

**Status and limits.** Partial. Every fixed measure of the four shipped decks, re-expressed as a
program, gives the same device measures; on the ASAP7 cells the same LVS outcome, and on the LVS
corpus the same SPICE netlist byte for byte. A deck with a program does not print back as text; a
new property name feeds no `r` or `c`; a value that is not a whole number or a division of two is
kept to 2^-31 of a grid unit.

**Sources.** Calibre `DEVICE` property computation; KLayout's custom device extractors; report
id L11.
