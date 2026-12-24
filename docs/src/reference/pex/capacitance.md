# Capacitance extraction

GPurify extracts each net's capacitance to the substrate, the coupling capacitance between nets on
one layer and on two layers, and, when the deck describes the silicon, the resistance through the
substrate between the nets that contact it. The capacitances go into the SPEF `*CAP` section and
the DSPF and SPICE `C` cards.

## Capacitance to ground

### PEX-002: Area and fringe capacitance to substrate

**What it catches.** The capacitance from each wire to the substrate below it. It loads every
driver, and it sets the RC delay and the switching power of the net. A long wire on a low metal
layer can carry more capacitance than the gates it drives.

**How GPurify measures it.** Each region of a net (its merged shapes on one layer) gets
`area_cap × A + fringe_cap × P`. Here `A` is the region's area in µm² and `P` its perimeter in µm.
The capacitance sits on the region's node. The substrate is ground.

Metal nearby takes part of that. Area over another conductor is not over the substrate, so it leaves
`A`; the overlap couples instead ([PEX-003](#pex-003-coupling-capacitance)). Each side of the region
gives up fringe to the metal beside, under and over it, within `coupling_halo` thicknesses, and never
gains any: a wire alone over bare substrate keeps exactly `area_cap × A + fringe_cap × P`.

With pattern tables in the deck (the `pex_pattern` lines `gpurify characterise` writes, see
[Pattern capacitance](../deck/extraction.md#pattern-capacitance)), every region on a table layer
takes its capacitance from the tables instead, looked up with its neighbourhood. Its area splits by
the nearest conductor below: over another net's wire it couples to that wire per µm² of overlap,
over its own net it is shielded, elsewhere it sees the substrate. Each exposed edge splits where its
neighbourhood changes. A piece facing a wire of its own layer takes that spacing's coupling and the
fringe it keeps to the substrate, interpolated between the stated spacings. A piece over a lower
conductor sends its fringe down to it. A piece under an upper conductor sends fringe up to it and
keeps the rest to the substrate. Each exposed convex corner adds the layer's `corner`: what a line's
end carries past its end edge. Each corner where an edge of an upper wire crosses an edge of a
lower one adds the pair's crossing terms to their coupling and to each wire's ground. The closed
forms keep only what joins two layers the tables do not describe.

![A met1 wire 10 µm by 0.14 µm over the substrate, its plate and fringe fields drawn, extracted as one capacitor of 0.859 fF from node a to ground](../../diagrams/pex-002.svg)

**In the deck.**

```text
pex <layer> thickness <length> height <length> sheet <resistance> [dielectric <k>] area_cap <aF/um2> fringe_cap <aF/um>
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
```

**Example output.** Nets `a` and `b` are met1 wires 10 µm × 0.14 µm, 0.14 µm apart. Net `c` is a
met2 wire 0.3 µm × 3 µm that crosses over both:

```sh
gpurify pex cross.gds --deck wires.deck --format spef > cross.spef
```

```text
*D_NET a 1.994441
*CONN
*P a B
*CAP
1 a 0.582333
2 a b 1.374687
3 a c 0.037421
...
```

The first `*CAP` line is the ground capacitance. Wire `a` alone has 25.78 aF/µm² × 1.4 µm² plus
40.57 aF/µm × 20.28 µm, or 0.858852 fF. Here its neighbour `b` and the wire `c` over it take part of
the fringe ([PEX-003](#pex-003-coupling-capacitance)), and 0.582333 fF is left. The `*D_NET` line's
total, 1.994441 fF, adds the coupling to `b` and `c`.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `area_cap` | capacitance per area (`aF/um2`) | Plate capacitance to the substrate per µm² of the layer. Zero or more. |
| `fringe_cap` | capacitance per length (`aF/um`) | Fringe capacitance to the substrate per µm of the region's perimeter. Zero or more. |

**Status and limits.** Implemented. The coefficients are the deck's, one pair per layer. A layer
whose `fringe_cap` is 0 has no fringe to share: its sidewalls couple as plates (PEX-003).
`fringe_cap` is one number for every width, though a wider wire has more: by FastCap a lone gf180mcu
wire of four times the least width has 8 % (MetalTop) to 12 % more fringe a side than one of the
least. A layer at height 0 (a well or a diffusion) is a junction: its `area_cap` and
`fringe_cap` are its junction capacitance. For the field-solved value, see
[PEX-005](accuracy.md#pex-005-field-solver-reference-for-selected-nets).

One `fringe_cap` per layer cannot follow the width: a wide wire's sides carry more than a narrow
one's. The `ihp_sg13g2` deck's numbers fit the least width, where a lone wire is within 1 % of
FastCap 2.0 on Metal1 to Metal5. At four times that width the deck's total is 7 to 10 % under the
field's on those metals (Metal1 102.9 against 110.8 aF/µm, Metal4 65.3 against 72.2). See
[PEX-005](accuracy.md#pex-005-field-solver-reference-for-selected-nets) for the other layers.

The pattern tables are partial. They were checked against the boundary-element solve on each
shipped stack. Each stack's `metal1`, `via1` and `metal2` rows were characterised with
`gpurify characterise` at the deck's line width and first spacing; the table names each stack's
error bound and mesh edge. The test layouts were random: parallel lines on one
metal, metal1 lines crossed by metal2 lines, and random routes on both, three of each per stack.
Each layout was extracted by the tables and solved whole at the same mesh. The table gives the
relative error of every net's total capacitance and of every coupling that is at least a tenth of
both of its nets' totals, as mean / 95th percentile / max over all nets. The covered rows count
only the nets `pex_field uncovered` leaves to the tables.

| Stack (error bound, mesh) | Class | Total C, every net | Coupling, every net | Total C, covered | Coupling, covered |
|---|---|---|---|---|---|
| sky130 (0.14 %, edge 270 nm) | lateral | 2.2 / 4.2 / 4.2 % | 18 / 51 / 51 % | 2.2 / 4.2 / 4.2 % | 18 / 51 / 51 % |
| | crossing | 7.2 / 9.7 / 9.7 % | 37 / 63 / 63 % | 7.2 / 9.7 / 9.7 % | 37 / 63 / 63 % |
| | routed | 2.7 / 12 / 12 % | 30 / 100 / 100 % | 2.3 / 5.7 / 5.7 % | 61 / 100 / 100 % |
| gf180mcu (0.17 %, edge 550 nm) | lateral | 1.2 / 3.3 / 3.3 % | 12 / 19 / 19 % | 1.2 / 3.3 / 3.3 % | 12 / 19 / 19 % |
| | crossing | 10 / 12 / 12 % | 56 / 96 / 96 % | 10 / 12 / 12 % | 56 / 96 / 96 % |
| | routed | 3.6 / 9.6 / 9.6 % | 56 / 128 / 128 % | 8.6 / 9.6 / 9.6 % | none |
| ihp_sg13g2 (0.14 %, edge 420 nm) | lateral | 1.3 / 2.5 / 2.5 % | 10 / 16 / 16 % | 1.3 / 2.5 / 2.5 % | 10 / 16 / 16 % |
| | crossing | 7.6 / 9.4 / 9.4 % | 54 / 107 / 107 % | 7.6 / 9.4 / 9.4 % | 54 / 107 / 107 % |
| | routed | 2.1 / 8.6 / 8.6 % | 35 / 100 / 100 % | 0.9 / 2.2 / 2.2 % | 9.8 / 16 / 16 % |

The test (`tests/extract/pattern/slow.zig`) fails when any of these maxima grows. The totals are
good to about 12 %. A single coupling is not: two lines side by side are within about half, and a
crossing's coupling can be off by more than its own value. The crossing terms come from long
crossing lines, so a short wire that ends just past the line it crosses reads high. A coupling the
tables miss entirely reads as an error of 100 %. Against FastCap 2.0 (`fixture.coarse`'s `m1` and
`m2` at 500 nm, sizes 1, 2 and 4, entries over 5 % of their diagonal), the largest differences are
0.68 % for a wire, 3.0 % for coupled wires, 36 % for plates, and 124 % for a crossing bus whose
`m2` wires end 500 nm past the `m1` lines (`tests/extract/pattern/fastcap.zig`,
`-Dcomparison-tests`). For a coupling that matters, solve the net:
[PEX-018](accuracy.md#pex-018-automatic-engine-choice).

**Sources.** Weste and Harris, *CMOS VLSI Design*, 4th edition (2011), chapter 6. The example's
coefficients are the
[SkyWater SKY130 parasitic tables](https://github.com/google/skywater-pdk/tree/main/docs/rules/rcx).

## Coupling between nets

### PEX-003: Coupling capacitance

**What it catches.** The capacitance between two nets: side by side on one layer, or one above the
other on two layers. Coupling slows or speeds a switching net, depending on what its neighbour does,
and injects noise (crosstalk) into a quiet one. A timing tool reads it to find signal-integrity
failures.

**How GPurify measures it.** In closed form, from the sides of each wire and its overlaps.

*Side by side.* A sidewall faces the first shape along each line across the gap, of any net, its own
included, within `coupling_halo` thicknesses. So a neighbour covering part of the length couples over
that part, and the rest looks through to the next one. Two facing walls couple, per µm of the length
they face each other, by `ε₀ εr` times

- over one plane: `t/S·exp(-0.0546 S/h) + 1.3 w/(w + 5.33 S) + 0.868 (w/(w + S))^0.235·exp(-0.644 S/h)`
- between two planes: `t/S·exp(-(1.02 S/(t + 2h))²) + 1.54 (w/(w + S))^0.364·exp(-1.38 S/h)`

Here `t` is the layer's thickness, `S` the gap, `w` the width of the wire (the mean of both wires'
values counts), `h` the distance to the plane below or above and `εr` the layer's `dielectric`. The
plane is the nearest metal under or over the gap, else the substrate; between planes at unequal
distances the two values are averaged. The first term is the two walls as plates, the others their
fringe. The fringe each side keeps to a plane is `ε₀ εr` times

- over one plane: `0.593 exp(-2.45 h/S) + 1.29 (S/(S + 27.6 h))^0.219·(t/h)^0.0927`
- between two planes, to each: `1.04 (S/(S + 2.1 h))^0.694·(t/h)^0.153`

and never more than the deck's own `fringe_cap`.

*On two layers.* Two overlapping rectangles couple by `ε₀ εr A / d`. Here `A` is the overlap area,
`d` the gap from the top of the lower layer to the bottom of the upper one, and `εr` the lower layer's
`dielectric`. Where a third conductor of any net has part of its thickness in that gap, it takes the
field: `A` counts only the area with nothing between, so a plate covered whole by the layers between
couples nothing past them. The fringe of a side that would land on metal within the gap beside it, on
the layer below or above, couples to that metal instead of the substrate: `(2/π) atan(x/h)` of it lands
within `x` of the side. A side with no neighbour starts from the deck's `fringe_cap`, scaled to a plane
at another height by `(t/h)^0.222`.

*The edge of the reach.* A neighbour counts whole up to nine tenths of the reach (`coupling_halo` × `t`), and
from there less in a straight line to nothing at the reach, so no value jumps as a wire crosses it.
In that last tenth and past it, the coupling left out goes to ground: the side reads as if alone. Two
lone met1 wires of sky130, 0.5 µm wide, couple by 10.2 aF/µm in their field at 3.3 µm and by 8.2 here;
at 3.55 µm by 9.2 and 1.2; from the reach, 3.6 µm, by 9.0 and 0. A larger `coupling_halo` keeps more.
That moves a wire's total by up to 5 % on sky130's metals. It moves it by as much as the deck's
`fringe_cap` is off the field of a lone wire: 18 % on sky130's li1, whose row states a third more than
the field, and half for a row that states a third of it.

Shapes couple and hide sideways only on one plane: a layer, or a layer and a fill layer (`pex_fill`)
of the same height and thickness. The couplings of two regions are one element.

A conductor with 45-degree edges is measured on its true outline: its ground capacitance takes its
true area and perimeter, two of its edges couple when they are parallel and face each other, with
`S` their perpendicular gap and `L` the length over which they face, and an overlap on another
layer is the area the two shapes share, not their boxes'. Edges at different angles do not couple,
as two rectangles meeting at a corner do not. A layer with an edge at any other angle is refused,
and `--quasistatic` and the random walk still refuse a 45-degree layer by name.

*Inside a capacitor device.* The model of a recognised `device capacitor` holds the capacitance between
its plates, so the network does not couple them there again: between the nets and the layers of its
first two terminals, over its marker, the overlap and the fringe are left out. The fringe beyond the
marker, the couplings to any other net, the plates' capacitance to ground and their resistance stay. A
marker the deck cannot bind is no device, and its plates couple; the run names each in a `pex note`,
whether or not `lvs` runs, and the network is the same. A finger capacitor, both terminals on one layer,
is not covered: its sidewalls couple in the network too.

What a card holds is its model's, and the network holds the rest once:

| Deck and device | In the card | In the network |
|---|---|---|
| sky130 `sky130_fd_pr__cap_mim_m3_1`, `_2` | the plates' capacitance, by area and by edge; the bottom metal's sheet resistance times `l/w`; the plate's cuts, one cut's resistance over the count that fills the plate | the top plate's 5.8 Ω/sq between cuts of separate shapes above it; 1 mΩ for a cut on the plate, in place of its 3.41 Ω (0.38 Ω); both metals |
| gf180mcu `cap_mim_*fF` | the plates' capacitance, by area and by edge | the top plate's 0.18 Ω/sq, its cuts at 4.5 Ω each, both metals |
| ihp_sg13g2 `cap_cmim` | the plates' capacitance, by area and by edge; 55 mΩ on the top plate, whatever its size | both metals; no plate and no cut on it |

The sky130 card counts a plate full of cuts: with fewer drawn, the resistance of the missing ones is in
neither. (The PDK's `continuous` models of these capacitors hold no resistance at all, so with them the
cuts' and the bottom metal's part is in neither too.) Its bottom metal is in both where current crosses
the plate's length on its way to the device: at most 0.047 Ω/sq more, under `resistance path` or `mesh`;
under `region` a device sits on its region's node, before that region's resistance.

A top plate that is a conductor of the deck, as in sky130 and gf180mcu, takes the coupling of another
net's metal over it. Against FastCap, a 2 µm wire of another net across a 10 µm square `capm`: on met4,
0.1 % more in total, 1.4 % less to the bottom plate and 0.7 % less to the top one; on met5, 0.4 % less,
1.5 % more and 5.4 % less. IHP's `MIM` is no conductor, as no source states its sheet resistance, so
metal over it couples past it to Metal5. The same wire on TopMetal2 has 0.98 fF to the bottom plate where
the field has 0.78, 0.19 to the top one where it has 0.63, and 25 % less in total, 24 % of it with no MIM
drawn. (Rule MIM.e keeps unrelated TopMetal1 0.6 µm away.)

With `--quasistatic <net>`, GPurify solves the named nets' capacitance from the field instead (see
[PEX-005](accuracy.md#pex-005-field-solver-reference-for-selected-nets)). Their coupling to every
net that was not field-solved stays in closed form. So does the coupling between two solved nets that
a recognised capacitor joins, as the solve cannot tell it from the device's; a `pex note` says so.

![Wires a and b on met1, 0.14 µm apart, with c on met2 crossing over them, extracted as a 1.375 fF coupling capacitor between a and b and 37 aF capacitors from c to each](../../diagrams/pex-003.svg)

**In the deck.**

```text
pex <layer> thickness <length> height <length> sheet <resistance> dielectric <k> area_cap <aF/um2> fringe_cap <aF/um>
extraction rcc coupling_halo <thicknesses> [coupling_threshold <capacitance>]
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
```

**Example output.** The same three nets as in PEX-002:

```sh
gpurify pex cross.gds --deck wires.deck --format spef > cross.spef
```

```text
*D_NET c 0.324035
*CONN
*P c B
*CAP
1 c 0.249194
2 c a 0.037421
3 c b 0.037421
...
```

`a` and `b` face each other over 10 µm across a 0.14 µm gap. In ε = 4.5 with met1 0.36 µm thick,
the two walls alone are 1.024556 fF, and with their fringe 1.374687 fF, listed under both nets. Net
`c` overlaps each of them by 0.3 µm × 0.14 µm, 0.27 µm above met1, which is 6.198 aF. The fringe of
the sides that land on each other makes it 37.421 aF.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `dielectric` | number | Relative permittivity around the layer. A layer without one has no closed-form coupling, and a field solve refuses it. |
| `side_dielectric` | number | Relative permittivity beside the layer's wires, from its height to its top, when it differs from `dielectric`. Read by the field solve only. |
| `coupling_halo` | number | How far lateral coupling is looked for, in thicknesses of each layer. Required for every extraction type but `r`. |
| `coupling_threshold` | capacitance | A coupling below this is grounded on both nets. See [PEX-008](output.md#pex-008-reduction-modes). |

**Status and limits.** Partial. The closed forms see one permittivity per layer. The table compares
them with FastCap for the middle wire of a row of sky130 met1 wires 0.14 µm wide
(`tests/extract/facing/fastcap.zig`, `-Dcomparison-tests`):

| Gap | Wires | Total C, FastCap | Total C, here | Nearest coupling, FastCap | Nearest coupling, here |
|---|---|---|---|---|---|
| 0.14 µm | 3 | 305 aF/µm | 305 aF/µm (+0.2 %) | 142 aF/µm | 138 aF/µm (-3.1 %) |
| 0.14 µm | 5 | 306 aF/µm | 305 aF/µm (-0.2 %) | 135 aF/µm | 138 aF/µm (+1.9 %) |
| 0.14 µm | 10 | 307 aF/µm | 305 aF/µm (-0.5 %) | 135 aF/µm | 138 aF/µm (+1.9 %) |
| 0.28 µm | 3 | 189 aF/µm | 192 aF/µm (+1.4 %) | 82 aF/µm | 79 aF/µm (-4.2 %) |
| 0.28 µm | 5 | 190 aF/µm | 192 aF/µm (+0.9 %) | 77 aF/µm | 79 aF/µm (+2.0 %) |
| 0.28 µm | 10 | 191 aF/µm | 192 aF/µm (+0.4 %) | 77 aF/µm | 79 aF/µm (+2.0 %) |
| 0.56 µm | 3 | 129 aF/µm | 131 aF/µm (+1.5 %) | 48 aF/µm | 46 aF/µm (-5.0 %) |
| 0.56 µm | 5 | 130 aF/µm | 131 aF/µm (+0.8 %) | 45 aF/µm | 46 aF/µm (+1.3 %) |
| 0.56 µm | 10 | 130 aF/µm | 131 aF/µm (+0.8 %) | 44 aF/µm | 46 aF/µm (+3.6 %) |

The constants of the four forms are GPurify's own. They are fitted to the two-dimensional field of
five equal long wires (`tools/wire_fringe_fit.py` solves it and fits them again), over `t/h` from 0.09
to 2.5, `S/h` from 0.05 to 25 with `S` up to `10 t`, and `w/h` from 0.06 to 25. There the largest error
is 12 % of a coupling over one plane and 17 % between two, and 11 % and 6 % of a side's total for a
ground fringe. Outside it the forms are evaluated as they stand.

What they leave out:

- What a wire couples past its nearest neighbour goes to ground. The total is right, and the coupling
  to a second neighbour reads 0. FastCap gives it 5 to 12 % of the nearest one's in a row of ten.
- Two wires on different layers that do not overlap couple by fringe alone. Beside each other, they
  read 50 to 83 % low.
- Two overlapping shapes with a layer or more left empty between them read low. On gf180mcu a 10 µm
  square over a 30 µm one reads 1.66 fF for Metal5 over Metal1 where FastCap gives 2.14, and 3.15 fF
  for Metal3 over Metal1 where it gives 3.71. With no layer skipped it is 5 to 8 % low.
- Line ends, corners and crossings have no term of their own. They carry most of a short wire's fringe:
  a 0.2 µm by 0.2 µm crossing 0.3 µm apart reads 30 aF where FastCap gives 91.
- For the same reason a net beside small floating pieces can read a little less than with nothing there,
  which no real conductor can do: 946 aF for a 10 µm wire of 952 aF with twelve floating 0.5 µm squares
  0.5 µm off (`tests/gpurify/fill/bound.zig` holds the value as a known error).

On routed wires of a placed block, each total therefore reads low, and so does each coupling. Against
FastCap, the mean size of error is:

| Window | Used to choose the forms | Total | Coupling over a tenth of its net's total |
| --- | --- | --- | --- |
| 30 µm of gf180mcu, Metal1 to Metal4 | no | 10.5 % (worst 31 %) | 23.0 % (worst 72 %) |
| 25 µm of sky130 | yes | 6.3 % (worst 19 %) | 23.2 % (worst 69 %) |
| 25 µm of sky130 | yes | 6.1 % (worst 22 %) | 18.9 % (worst 68 %) |

Expect the first row's errors on a layout of your own. That window was scored once, blind, and again
after the fade at the edge of the reach was narrowed, which moved it by 0.1 %. The forms were not fitted
to it. On it the forms before these, with the
deck's whole fringe to ground, had 11.1 % on a total and 45.7 % on a coupling. So the couplings are
twice as near, and the totals are not: their size of error hardly moved, and their mean went from 5.0 %
low to 10.4 % low. The capacitance to ground reads about twice FastCap's there, and the coupling
between crossing wires too low by about as much. `tests/extract/facing/window.zig` holds the three. OpenRCX, with the rule file OpenROAD-flow-scripts ships for each
process, has on the first window 11.0 % and 30.3 %, on the others 17.0 % and 41.0 %, and 18.5 % and
35.3 %. For a net that matters, use the pattern tables or solve the net.
A 45-degree shape neither hides a neighbour nor is hidden.
Metal between two layers hides by its drawn shape alone. Two 4 µm plates on met1 and met3 couple by
0.76 fF in FastCap and 0.61 fF here; a met2 plate that just covers them leaves 0.09 fF and here
nothing; 0.14 µm met2 stripes over half of them leave 0.11 fF and here 0.30. Two conductor layers drawn at the
same height, such as a metal and its fill on another datatype, couple sideways as if they were one
layer. The field solve (`--quasistatic`) meshes each interface where the dielectric changes with
height, over a window around the solved nets. A row's `side_dielectric` fills the layer's own band,
from its height to its top, beside its wires and between them. The refined solve of the library
(`extractRefinedInto`) widens the window until the polarisation past it is estimated to change the
matrix by under half a percent, and adds that estimate to its own; `--quasistatic` solves one mesh
and leaves that polarisation out. The solve models no conformal dielectric (a film that follows a
wire's top and sides) and no interface that is not horizontal. Where the dielectric changes with
height, its capacitance matrix is reciprocal only to its discretisation: a solve more than 5% from
reciprocal is refused, and any other is written symmetrised. The substrate is a grounded plane at
height 0. A shape on a layer at height 0 (a well, a diffusion) is a junction in that plane, so the
field reads metal over another net's junction as coupling to ground. The pattern tables' coupling
is measured in [PEX-002](#pex-002-area-and-fringe-capacitance-to-substrate): within about half for
two lines side by side, and worse at crossings. Open issue: [PEX-003: Coupling
C (same-layer and cross-layer)](https://github.com/OpenFAT/GPurify/issues/11).

**Sources.** Weste and Harris, *CMOS VLSI Design*, 4th edition (2011), chapter 6. For the kind of form,
not its constants: Wong, Lee and Ma, "Modeling of interconnect capacitance, delay, and crosstalk in
VLSI", IEEE Transactions on Semiconductor Manufacturing 13(1), 2000. For a side alone: Sakurai and
Tamaru, "Simple formulas for two- and three-dimensional capacitances", IEEE Transactions on Electron
Devices 30(2), 1983. For where fringe lands: Magic's `fringeshieldhalo` (`extract/ExtCouple.c`). Nabors and
White, "FastCap: a multipole accelerated 3-D capacitance extraction program", IEEE Transactions on
CAD 10(11), 1991, for the multi-dielectric field solve.

## Substrate

### PEX-013: Substrate network extraction

**What it catches.** The resistance through the silicon between the nets that contact it, such as
substrate taps and well ties, and from each to a grounded backside. Noise injected into the
substrate by one block reaches another through this network. An RF or mixed-signal design needs it
to check isolation.

**How GPurify measures it.** GPurify models the silicon under the drawn die as horizontal layers of
uniform resistivity, from the deck's profile, with insulating sides. Every shape of a net on a port
layer is one contact on the top face, all of that net's shapes at one potential, ideal or behind the
layer's specific contact resistivity. A well or diffusion on a `pex_junction` layer is a doped
volume down to its depth, its boundary one node, joined to its net through the junction's
capacitance at its reverse bias. Implant regions (`pex_doping`) change the resistivity under their
shapes down to their depth, and trenches (`pex_trench`) carry no current there. GPurify solves the
silicon on a graded grid, the cells above the deepest volume or region one by one and the layers
below them through their lateral modes, and writes the port admittance as resistors: one between
every two ports, and one from each to the backside when the backside is grounded. A junction adds a
capacitor from its net to its silicon node.

![Two substrate taps t1 and t2 on a two-layer silicon profile over a grounded backside, extracted as resistors of 1.78 MΩ between t1 and t2 and 47.3 kΩ from each to ground](../../diagrams/pex-013.svg)

**In the deck.**

```text
pex_substrate ports [<layer>, ..] backside grounded|floating profile [(<thickness>, <ohm-cm>), ..]
```

```text
grid 5nm
layer tap = gds(65, 44)
connect conductors [tap]
connect label tap names tap
pex tap thickness 120nm height 206.2nm sheet 197ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
extraction rcc coupling_halo 10
pex_substrate ports [tap] backside grounded profile [(3um, 10), (300um, 0.01)]
```

**Example output.** Two taps 2 µm square and 10 µm apart, nets `t1` and `t2`:

```sh
gpurify pex taps.gds --deck substrate.deck --format spice > taps.sp
```

```text
.subckt taps t1 t2
R1 t1 0 47260.698418
R2 t1 t1#1 197.000000
R3 t1 t2 1775788.233788
R4 t2 0 47260.698418
R5 t2 t2#1 197.000000
.ends taps
```

Each tap reaches the grounded backside through 47.3 kΩ of the 10 Ω·cm top layer. The two taps
couple through 1.78 MΩ, since the low-resistivity bulk below shunts most of the current to the
backside. `R2` and `R5` are the taps' own sheet resistance. In SPEF, whose `*RES` joins only nodes
of one net, the same values are comments, `// substrate t1 t2 1775788.233788`.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `ports` | list of layers | Conductor layers whose shapes contact the silicon. Each net's shapes on them are one contact. |
| `backside` | `grounded` or `floating` | A grounded backside is a contact at ground; a floating one carries no current. |
| `profile` | list of (thickness, resistivity) | The silicon's layers from the top down. Resistivity is in Ω·cm, written as a bare number. |
| `pex_junction <layer>` | depth, area and sidewall capacitance, grading, potential, bias | A well or diffusion layer: each net's connected shapes a doped volume, `C = (A·area + P·sidewall) / (1 + bias/potential)^grading`. |
| `pex_contact <layer>` | resistivity, Ω·µm² | A port layer's specific contact resistivity, a film over each shape. |
| `pex_doping <layer>` | depth, resistivity (Ω·cm) | An implant: under the shapes, down to the depth, this resistivity. |
| `pex_trench <layer>` | depth | A shallow or deep trench: under the shapes, down to the depth, an insulator. |

The statements are in [the deck reference](../deck/extraction.md#substrate-network). Each is
checked against a closed form or a reference: the junction capacitance against the abrupt and
linearly graded depletion widths from the doping (Sze, *Physics of Semiconductor Devices*, §2.3); a
well filling the die, a contact film and stacked implants against Ohm's law in series; an implant
over the whole die against the profile with that layer, bit for bit; a trench through the slab
against an exact zero coupling; a wall partway down against the conformal map of a thin barrier in a
channel, `ΔR = 4ρ/(πW) · ln csc(π(D − d)/2D)` (within 3 %, the wall's tip resolved to the grid).

The ERC rule `substrate_noise` drives this network with currents at aggressor nets and reads the
noise at victim nets, with a noise map over the die
([ERC-E17](../erc/electromigration.md#erc-e17-substrate-noise-analysis-and-noise-maps)).

**Status and limits.** Partial. The profile is the deck's, and no open PDK publishes one. A grid of
more than 1500 lines on an axis is refused: the lateral modes are dense. The silicon's own
capacitance (its dielectric relaxation) is out, so noise is quasi-static through the silicon, and a
junction's capacitance is its small-signal value at the stated bias. Open issue:
[PEX-013: Substrate network extraction](https://github.com/OpenFAT/GPurify/issues/12).

**Sources.** GPurify-specific; substrate extraction is offered by the Synopsys StarRC and Cadence
Quantus datasheets, whose models are not public. The solve is checked against the spreading
resistance of a square contact on a half-space (from Read, *Journal of Computational Physics* 133,
1997, the capacitance of the unit square) with the image series of a slab subtracted, and against
Ohm's law through layers in series.
