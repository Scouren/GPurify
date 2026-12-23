# Accuracy and field solving

GPurify extracts every net in closed form from the deck's parasitic stack, and field-solves the nets
you name for a reference value. The entries on this page cover that field solve, the process
corners and temperature the stack is read at, and the device, fill and through-silicon via effects
the deck adds.

## Field solving

### PEX-005: Field solver reference for selected nets

**What it catches.** The error of the closed forms on a net that matters: a clock, a sensitive
analog node, a matched pair. The closed forms treat lateral coupling as a parallel plate and ignore
shielding, so on narrow, tall, closely spaced wires they misjudge how the capacitance splits between
ground and the neighbours. A field solve gives the number a sign-off extractor's reference mode
gives.

**How GPurify measures it.** With `--quasistatic <net>`, GPurify solves the named nets from the
field instead of the closed forms. Everything else in the run stays in closed form.

| Quantity | Closed form, every net | Field solve, nets named with `--quasistatic` |
|---|---|---|
| Resistance | `sheet × L / W` per region | Filaments, as FastHenry, at 1 MHz |
| Capacitance to ground | `area_cap × A + fringe_cap × P` | Boundary elements on every face, as FastCap; the substrate is a grounded plane |
| Coupling between two solved nets | Parallel plate, side by side or overlapping | From the same solve's capacitance matrix |
| Coupling to a net not solved | Parallel plate | Parallel plate, unchanged |
| Inductance | None | Self and mutual, from the filament solve |

`fringe_cap` is one number for every width, so the closed form's error on a lone wire moves with the
width. The `ihp_sg13g2` deck's numbers are its PDK's own, from the Magic extraction file. Against
FastCap 2.0 on that process's stack, a lone wire of the least width is within 1 % for Metal1 to
Metal5, 3 % over for TopMetal1, 5 % for GatPoly and 11 % for TopMetal2; at four times that width it is
from 10 % under (Metal4) to 4 % over (TopMetal2). The comparison suite holds each
(`tests/gpurify/fastcap_fringe.zig`).

The capacitance solve meshes every face of the solved nets' shapes, and every interface where the
dielectric changes with height, over a window around them. With `--quasistatic` it solves one mesh:
the panel size is the smallest length the stack states, coarsened until the mesh fits 1,048,576
panels. The library also offers a refined solve (`extractRefinedInto`), which the command line does
not use yet because it costs tens of times more: one column of a 23,680-panel level took about 150
iterations and 4.5 minutes on 4 busy host threads. It solves the same scene at refinement levels.
The first level's panels are twice the smallest length the stack states, and the two panels at each
end of a face are halved twice toward the edge, where the charge crowds. Each further level splits
every panel in four. After the third level the solve compares the last two levels and estimates how
far the finest level is from the limit of the refinement. It stops when that estimate is at most 1%
of the two diagonals an entry joins, at the fifth level, or before a level that would hold more than
32,768 panels. The first level is coarsened so that the third fits that budget. The estimate is
returned with the matrix (`Accuracy.estimate`), so a solve stopped short of its target says so.
Where the dielectric changes with height, the refined solve first widens the window, doubling its
margin up to four times, until the change past the window is under half the target. That change is
estimated from what the last doubling changed, and it is added to the estimate. Each solve runs
until its relative residual is below 1e-10, or GPurify refuses the run. A shape on a layer at height
0 (a well or a diffusion) is a junction: it keeps its closed-form capacitance beside the
field-solved metal.

A layer's `pex` row may also state `side_dielectric <k>`: the permittivity beside its wires,
from its height to its top, when it differs from the `dielectric` above (see
[the deck reference](../deck/extraction.md)).

![Met1 wires a and b in cross-section and their network: 0.582 fF closed form or 0.542 fF field-solved to ground, 1.375 fF or 1.543 fF between them](../../diagrams/pex-005.svg)

**In the deck.** Nothing to write beyond the parasitic stack: every layer a solved net uses above
the substrate needs a positive `thickness` and a `dielectric`. Run with `--quasistatic <net>` once
for each net.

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
met2 wire 0.3 µm × 3 µm that crosses over both. In closed form:

```sh
gpurify pex cross.gds --deck wires.deck --format spice > closed.sp
```

```text
.subckt cross a b c
C1 a 0 0.582333f
R1 a a#1 8.928571
C2 a b 1.374687f
C3 a c 0.037421f
...
```

Field-solving `a` and `b`:

```sh
gpurify pex cross.gds --deck wires.deck --quasistatic a --quasistatic b --format spice > field.sp
```

```text
.subckt cross a b c
C1 a 0 0.542137f
...
C2 a b 1.543033f
...
C3 a c 0.037421f
...
```

The field gives 0.542 fF to ground and 1.543 fF to `b`, against 0.582 fF and 1.375 fF in closed form.
The total grows from 1.994 fF to 2.123 fF: the closed forms are fitted to a wire between two
neighbours, and have no term for a line's ends. The coupling to `c` stays
the closed form's 37 aF, since `c` was not solved. To compare two such files net by net, see
[PEX-009](output.md#pex-009-pex-netlist-diff-and-qualification).

A name that labels no net, or a layer the field cannot mesh, is refused before any solve:

```text
  pex: refused, no extracted net is named zz, so it cannot be field solved
```

```text
  pex: refused, layer met2: no pex row gives this layer a positive thickness and permittivity, so it cannot be meshed
```

**Status and limits.** Implemented. Measured against published values:

- A 1 µm cube over a grounded plane reads 1.8% under its published capacitance at 2 panels a side
  and 0.034% under at 32, on uniform panels. Each refinement raises the value. The refined solve
  reads it 0.11% under, with an estimate of 0.21%, at its third level.
- Against FastCap 2.0 on two overlapping plates, a wire over the substrate, two coupled wires,
  crossing buses and two interdigitated combs, each at three sizes, the refined solve's 58 compared
  entries all agree within FastCap's own uncertainty (0.67% to 1.37% by class). The largest
  difference is 0.50%, and the class means are 0.06% to 0.23%. The one-mesh solve `--quasistatic`
  uses leaves the edge charge unresolved: on that mesh, 54 of the 58 entries read 1.0% to 3.6% under
  FastCap. The cause is the charge crowding at edges and corners, which 500 nm uniform panels miss.
  Halving every panel still leaves diagonals up to 2.1% under and couplings up to 3.6% under in
  magnitude. Halving only the end panels of each face, twice, leaves them within 0.8% and 1.9%.
  GPurify's own solves at three panel sizes, extrapolated, agree with FastCap's within 0.43%, so the
  two solve the same problem.
- The random-walk solve and the refined solve, on two coupled wires, agree within 0.06% on every
  entry, inside the walk's standard error.
- A side dielectric of 7 beside two coupled wires in 3.9: the refined solve agrees with the random
  walk within 0.7%, inside five of the walk's standard errors plus the solve's estimate.
- A plate whose bottom face lies on a dielectric interface matches two dielectric layers in series
  in closed form, within 2%.
- A single straight bar matches Grover's self inductance within 5%. Two parallel bars match
  Grover's mutual inductance within 0.1%.
- A right-angle bend reads 0.62 squares at its corner, against Hall's 0.559 for the exact current
  path and 1 square for the centre line.

With `--random-walk <target>` the capacitance comes from a floating random walk instead (see
[How parasitics are modelled](../../explanation/parasitics.md#boundary-elements-or-random-walk)):
every term to the stated relative standard error, a coupling under a thousandth of its net's own
capacitance reported below resolution with a bound, and the run refused if the walk budget runs
out first or the two estimates of one coupling differ by more than six standard errors. Measured:

- Two dielectric layers in each gap of a plate between grounded planes match the layers in series
  within five standard errors at a 1 % target, for either ordering of the permittivities.
- An isolated cube matches Hwang and Mascagni's 0.66067813 × 4πε₀a within five standard errors.
- Two wires over the substrate agree with the boundary-element solve within five standard errors
  plus the boundary elements' own change between 250 nm and 125 nm panels.
- Over 64 seeds the reported errors pass a chi-square test of their coverage.

The walk refuses a selected net with no shape in the field (a net of junctions only), which the
boundary-element solve accepts. The per-term errors and below-resolution bounds are not yet written
to the report or the netlists: the netlists carry the mean of each coupling's two estimates.

The FastCap differentials, of the boundary-element solve and of the random walk, run with the
comparison tests (`-Dcomparison-tests=true`); a differential against FastHenry is not part of this release's checks. The solve models no conformal dielectric (a
film that follows a wire's top and sides) and no dielectric interface that is not horizontal. The
refined solve widens the window until the polarisation beyond it is estimated under half the target,
rather than adding that polarisation; the one-mesh solve leaves it out. Where the dielectric changes
with height, the matrix is reciprocal only to its discretisation: a solve more than 5% from
reciprocal is refused, and any other is written symmetrised. Resistance and inductance are solved at
1 MHz only, without skin or proximity effect (see
[PEX-004](inductance.md#pex-004-partial-self-and-mutual-inductance)). Name the nets you need rather
than every net.

The cost of a solve. Each iteration sums the field of every panel at every other. Up to 32,767
panels it sums every pair: its cost grows with the square of the panel count, and the matrix is
symmetric to the solve's tolerance. From 32,768 panels it sums the far pairs by a tree of panel
clusters, each cluster's charge expanded to its quadrupole, with its image in the substrate. A
cluster of radius `b` at distance `r` from a panel is used only when `b < θ r`. The error it leaves
in a panel's potential is then at most `θ³(1 + θ)/(1 − θ)` of the sum of `|q|/r` over the far
pairs: 1.2% at θ = 0.2. On a three-comb mesh of 2,000 panels, the capacitance through the tree is
within 0.31% of the one through every pair. One product, measured by `zig build bench` on 4 host
threads:

| Panels | Every pair | Tree |
|---|---|---|
| 4,096 | 56 ms | 31 ms |
| 16,384 | 664 ms | 312 ms |
| 32,768 | 2,855 ms | 1,005 ms |
| 131,072 | | 9.9 s |
| 1,048,576 | | 175 s |

A panel holds about 2 KB, almost all of it its near pairs, which are integrated exactly: 116 to 143
pairs of 12 bytes on a graded comb mesh. The cap of 1,048,576 panels, about 2 GB, is a memory budget.
It was set when every product summed every pair; no index is that narrow.

One net's row of the matrix can be solved from a window: the net and every net with a field-solved
shape within a halo of its bounding box (`extract.window`). On seven parallel wires 1 µm apart, the
middle wire's row from a 600 nm halo is within 0.37% of the solve of all seven, measured against its
diagonal. From a 1.6 µm halo it is within 0.12%. With every wire inside the halo, it is the same bits.
Tiling a whole layout by such windows is not part of this release.

**Sources.** Nabors and White, "FastCap: a multipole accelerated 3-D capacitance extraction
program", IEEE Transactions on CAD 10(11), 1991. Kamon, Tsuk and White, "FastHenry: a
multipole-accelerated 3-D inductance extraction program", IEEE Transactions on Microwave Theory and
Techniques 42(9), 1994. Read, Journal of Computational Physics 133, 1997, and Hwang,
Mascagni and Given, 2004, for the capacitance of the unit cube. Grover, *Inductance Calculations* (1946). Hall,
"Resistance calculations for thin film patterns", Thin Solid Films 1(4), 1967.

## Process variation

### PEX-006: Multi-corner extraction

**What it catches.** The spread of each parasitic across the process window. A path that meets
timing at nominal fails with the thickest, most capacitive metal, or the thinnest, most
resistive, when its slack is smaller than the spread. Sign-off reads the extraction at the corners, not only at nominal.

**How GPurify measures it.** A corner is one physical state of the process: a stack, a temperature
and the drawn shapes as the masks and the etch leave them. Each `corner` line gives one part of a
named corner: some of one layer's `pex` values, its temperature, a width change (bias) of one
conductor, or a displacement (shift) of one conductor's mask. Every value it does not give is the
nominal one. GPurify extracts the nominal stack and every corner in one run, the same nets the same
way, `--quasistatic` included.

A corner's temperature reads each row's resistance by its `tc1` and `tc2` (PEX-007) and, where the
row gives a `dielectric_tc`, its permittivity, so its `dielectric`, `area_cap` and `fringe_cap` move as
\\( \varepsilon(T) = \varepsilon(T_0)(1 + \mathit{dielectric\_tc}\,\Delta T) \\). A row with a
capacitance and no `dielectric_tc` keeps it at the nominal temperature, and the corner's files say so
by name (`note: layer met2's capacitance does not move with temperature`). A bias grows (or, negative,
shrinks) each of the layer's net pieces by half the width change on every side, the KLayout
`sized(b, b)` of the merged piece, so a straight wire \\( w \\) wide and \\( L \\) long reads
\\( R = R_s (L + \Delta w)/(w + \Delta w) \\). A shift moves every shape of the layer by its vector,
so the coupling to the layers above and below and the via landings move with it. Both apply to the
shapes resistance and capacitance are read from, never to connectivity, which is the drawn layout's:
an edit that joins two nets is refused, naming the layer, both nets and where they meet, and one
that opens, erases or reroutes a net (a wire shrunk away, a wire shifted off its via) is refused
naming the net.

Each corner is the run of a deck whose nominal stack is that corner's: corner `X` writes the same
network, byte for byte, as a deck with `X`'s values in its `pex` rows at `temperature T nominal T0`
over a layout drawn with `X`'s bias and shift.

The output keeps every corner one state. With `-o <file>`, each corner goes alone to
`<file>.<corner>` in the chosen format (SPEF, DSPF or SPICE), its header naming the corner, its
temperature and its notes. On standard output, SPEF writes each value as the triplet `min:typ:max`:
by default the envelope, the smallest value at any corner or the nominal, the nominal, and the largest.
The envelope is not one state: a net's smallest resistance and smallest capacitance may come from
two corners. `--triplet <min>,<typ>,<max>` writes three named corners into the three slots instead
(`nominal` names the nominal stack), each slot one corner's own values, as IEEE 1481 reads the
triplet; a `// triplet` line names them. DSPF and SPICE on standard output are the nominal stack's.

A `sensitivity <layer> <parameter> step <h>` line asks for the derivative of every resistance and
capacitance by one stated value of one layer: its `width` (a bias of \\( \pm h/2 \\) a side), its
`thickness`, its `height` or its `dielectric`, every other value held. Each is the central difference
\\( (v(+h) - v(-h))/2h \\), exact for a value linear or quadratic in the parameter and otherwise
off by \\( O(h^2) \\). With `-o <file>` they go to `<file>.sensitivity.spef`, the nominal SPEF with
`*VARIATION_PARAMETERS` and a `*SC` coefficient per value, and to `<file>.sensitivity.tsv`, a table.
A statistical corner is then the linear combination
\\( v \approx v_0 + \sum_k (\partial v/\partial p_k)\,\Delta p_k \\), good to second order in the
moves; GPurify runs no Monte Carlo.

![A 10 µm met1 wire a and its network, each value a min:typ:max triplet: 7.857:8.929:10.000 Ω along it, 0.581:0.582:0.628 fF to ground beside its neighbours](../../diagrams/pex-006.svg)

**In the deck.**

```text
corner <name> <layer> [thickness <length>] [height <length>] [sheet <resistance>] [dielectric <k>] [area_cap <aF/um2>] [fringe_cap <aF/um>] [tc1 <1/K> tc2 <1/K2>] [dielectric_tc <1/K>]
corner <name> temperature <T>
corner <name> bias <conductor> <width change>
corner <name> shift <conductor> <dx> <dy>
sensitivity <layer> width|thickness|height|dielectric step <h>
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
corner cmax met1 thickness 396nm sheet 0.11ohm area_cap 28.4aF/um2 fringe_cap 44.6aF/um
corner cmin met1 thickness 324nm sheet 0.14ohm
```

A PDK's five corners at two temperatures read as below (the values are illustrative): each name is
one state, and a state is all its lines together.

```text
temperature 25C nominal 25C
pex met1 thickness 360nm height 1376nm sheet 0.125ohm dielectric 3.9 area_cap 25.8aF/um2 fringe_cap 40.5aF/um tc1 3.179e-3/K tc2 3.094e-7/K2 dielectric_tc 1e-4/K
pex met2 thickness 360nm height 2006nm sheet 0.125ohm dielectric 3.9 area_cap 17.5aF/um2 fringe_cap 37.6aF/um tc1 3.161e-3/K tc2 -7.272e-7/K2 dielectric_tc 1e-4/K
corner typical_125c temperature 125C
corner cworst_25c met1 thickness 396nm dielectric 4.2
corner cworst_25c bias met1 20nm
corner cworst_125c met1 thickness 396nm dielectric 4.2
corner cworst_125c bias met1 20nm
corner cworst_125c temperature 125C
corner cbest_25c met1 thickness 324nm dielectric 3.6
corner cbest_25c bias met1 -20nm
corner cbest_125c met1 thickness 324nm dielectric 3.6
corner cbest_125c bias met1 -20nm
corner cbest_125c temperature 125C
corner rcworst_25c met1 sheet 0.14ohm
corner rcworst_25c bias met1 -20nm
corner rcworst_125c met1 sheet 0.14ohm
corner rcworst_125c bias met1 -20nm
corner rcworst_125c temperature 125C
corner rcbest_25c met1 sheet 0.11ohm
corner rcbest_25c bias met1 20nm
corner rcbest_125c met1 sheet 0.11ohm
corner rcbest_125c bias met1 20nm
corner rcbest_125c temperature 125C
corner overlay shift met2 10nm 0nm
sensitivity met1 width step 10nm
sensitivity met1 thickness step 10nm
sensitivity met2 height step 10nm
sensitivity met1 dielectric step 0.05
```

The nominal stack is the typical corner at 25 °C.

**Example output.** The three nets of the PEX-005 example:

```sh
gpurify pex cross.gds --deck corners.deck --format spef > cross.spef
```

```text
*D_NET a 1.889271:1.994441:2.144389
*CONN
*P a B
*CAP
1 a 0.580983:0.582333:0.628084
2 a b 1.273155:1.374687:1.476152
3 a c 0.035132:0.037421:0.040154
*RES
1 a a:1 7.857143:8.928571:10.000000
*END
...
```

The wire's resistance runs from 7.857 Ω at `cmax`, where met1 is 0.11 Ω per square, to 10.000 Ω at
`cmin`, at 0.14 Ω. Its ground capacitance is highest at `cmax`, which states a larger `area_cap` and
`fringe_cap`; `cmin` leaves both at their nominal values. The coupling to `b` grows with met1's
thickness, from 324 nm to 396 nm.

```sh
gpurify pex cross.gds --deck corners.deck --format spice -o cross.sp > cross.nominal.sp
```

This writes `cross.sp.cmax` and `cross.sp.cmin` beside the nominal netlist. `cross.sp.cmin` holds
`R1 a a#1 10.000000` and `C2 a b 1.273155f`. With the five-corner deck above,

```sh
gpurify pex chip.gds --deck corners.deck --format spef -o chip.spef > chip.envelope.spef
gpurify pex chip.gds --deck corners.deck --format spef --triplet cbest_25c,nominal,cworst_125c > chip.spef
```

the first writes `chip.spef.typical_125c`, `chip.spef.cworst_25c` and so on, one SPEF per corner,
each headed `// corner cworst_25c` and `// temperature 298.15 K`, then `chip.spef.overlay`, and
`chip.spef.sensitivity.spef` and `chip.spef.sensitivity.tsv`; standard output is the envelope. The
second writes each value as `cbest_25c:nominal:cworst_125c`. With `--format dspf` or `spice`, `-o`
writes the same corners as DSPF or SPICE.

**Options.** A `corner` line takes the keys of a `pex` line, each optional, at least one given, or
one of `temperature`, `bias` and `shift`.

| Parameter | Value | Meaning |
|---|---|---|
| `<name>` | identifier | The corner. Lines with one name build one corner. A corner names each layer's values once, its temperature once, and each layer's bias and shift once. |
| `<layer>` | layer | A layer with a `pex` line. |
| `tc1`, `tc2` | per kelvin, per kelvin squared | The corner's own temperature coefficients for its `sheet`, both or neither. Without them, the row's apply. |
| `dielectric_tc` | per kelvin | The corner's own temperature coefficient of permittivity for the layer. |
| `temperature <T>` | temperature | The corner's temperature. The deck must state `temperature <T> nominal <T0>`, the temperature its rows' values are read at. A corner with no `temperature` line is at the deck's operating temperature. |
| `bias <conductor> <Δw>` | length, even in grid units, not 0 | The total width change: each edge moves out by `Δw/2` (in, when negative). A conductor with a `pex` line, not a `connect global` layer. |
| `shift <conductor> <dx> <dy>` | two lengths on the grid, not both 0 | The layer's displacement against every other layer. |
| `sensitivity <layer> <parameter> step <h>` | `width` (length, even in grid units), `thickness`, `height` (length), `dielectric` (number) | One derivative, by the central difference over `±h`. `h` must leave the value positive; `width` needs a conductor. One line per layer and parameter. |

**Status and limits.** Partial. Done: a corner's stack, temperature (resistance by `tc1`/`tc2`,
capacitance by `dielectric_tc`), width bias and mask shift, each corner written alone in every
format, the envelope and the named triplet in SPEF, the sensitivities as SPEF `*SC` and a
table, and each corner's `--loop` solve (see [Inductance](inductance.md)). Not done: density corners, a thickness that follows the local pattern density through a
table (the closed forms and the field solve read one thickness per layer); a bias that depends on
the drawn width and spacing (one bias per layer and corner); the sensitivity SPEF's columns are
GPurify's reading of the IEEE 1481-2009 extension, not checked against the standard's text, and
OpenROAD's `read_spef` stops at them with a syntax error, though it reads each corner's file, the
envelope and the triplet, each net's wire capacitance GPurify's total (tests/xcheck/openroad_spef.tsv);
GPurify's own SPEF reader does not read them either. OpenROAD keeps a triplet's first value only, so
a timing run in OpenROAD takes one corner file per corner. A coupling that the
coupling reach finds at one corner and not at another reads 0 at the corner without it.

**Sources.** IEEE 1481 (SPEF), the `min:typ:max` triplet; IEEE 1481-2009, its process-variation
extension (`*VARIATION_PARAMETERS`, `*SC`). The Synopsys StarRC datasheet, for simultaneous
multi-corner extraction. KLayout's `sized`, for the bias. The example's corner values are
illustrative.

### PEX-007: Process effects

**What it catches.** A resistance that changes with the conditions it is signed off at. Metal
resistance rises by about 0.3% per kelvin, so a wire at 85 °C has about 18% more resistance than
the foundry's sheet value at 30 °C. IR drop, electromigration and delay checks at hot sign-off read
low without it.

**How GPurify measures it.** The deck's `temperature T nominal T0` says the run is signed off at
`T` and every `sheet` is the value at `T0`. Each `pex` row's resistance is then read at `T` as

\\[ R(T) = R(T_0)\left(1 + t_{c1}\,\Delta T + t_{c2}\,\Delta T^2\right), \quad \Delta T = T - T_0 \\]

where \\( t_{c1} \\) and \\( t_{c2} \\) are the row's `tc1` and `tc2`. This is the ngspice resistor
law, in the coefficients PDKs publish. Capacitance moves only where a row gives a `dielectric_tc`
(PEX-006); without one it stays at its nominal-temperature value.
For sky130's met1, \\( t_{c1} = 3.179 \times 10^{-3} \\) /K and \\( t_{c2} = 3.094 \times 10^{-7} \\)
/K². From 30 °C to 85 °C, \\( \Delta T = 55 \\) K and the factor is
\\( 1 + 0.17485 + 0.00094 = 1.17578 \\).

![A 10 µm met1 wire a extracted as one resistor from a to a:1: 8.929 Ω at 30 °C, 10.498 Ω at 85 °C, a factor of 1.1758](../../diagrams/pex-007.svg)

**In the deck.**

```text
temperature <operating> nominal <nominal>
pex <layer> ... tc1 <1/K> tc2 <1/K2>
```

```text
grid 5nm
temperature 85C nominal 30C
layer met1 = gds(68, 20)
layer via = gds(68, 44)
layer met2 = gds(69, 20)
connect conductors [met1, met2]
connect via via [met1, met2]
connect label met1 names met1
connect label met2 names met2
pex met1 thickness 360nm height 1376.1nm sheet 0.125ohm dielectric 4.5 area_cap 25.78aF/um2 fringe_cap 40.57aF/um tc1 3.179e-3/K tc2 3.094e-7/K2
pex via thickness 270nm height 1736.1nm sheet 4.5ohm dielectric 4.5 area_cap 0aF/um2 fringe_cap 0aF/um tc1 0/K tc2 0/K2
pex met2 thickness 360nm height 2006.1nm sheet 0.125ohm dielectric 4.2 area_cap 17.5aF/um2 fringe_cap 37.76aF/um tc1 3.179e-3/K tc2 3.094e-7/K2
extraction rcc coupling_halo 10
```

**Example output.** The three nets of the PEX-005 example at 85 °C:

```sh
gpurify pex cross.gds --deck temp.deck --format spice > cross.sp
```

```text
.subckt cross a b c
C1 a 0 0.582333f
R1 a a#1 10.498044
C2 a b 1.374687f
...
R3 c c#1 1.469726
.ends cross
```

Wire `a` reads 8.928571 Ω × 1.17578 = 10.498044 Ω, and the met2 wire `c` 1.25 Ω × 1.17578 =
1.469726 Ω. The capacitances are those of the nominal run.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `temperature` | temperature (`85C` or kelvin) | The sign-off temperature. At most once. |
| `nominal` | temperature | The temperature every `sheet` is stated at. |
| `tc1` | per kelvin (`/K`) | First-order coefficient. Either sign. Required on every `pex` row once the deck states a `temperature`; write `tc1 0/K tc2 0/K2` for a resistance that does not vary. |
| `tc2` | per kelvin squared (`/K2`) | Second-order coefficient, given with `tc1`. |

GPurify refuses `tc1` and `tc2` without a `temperature`, a `temperature` with a row that lacks them,
and coefficients that bring a resistance to zero or below at `T`.

**Status and limits.** Partial. The deck states temperature-dependent resistance only. The library
holds the engine for the other process effects (report P10, P11, P12), each held to a hand-worked
closed form and, at zero magnitude, to the plain extraction byte for byte:

- etch bias (drawn to effective width) and sheet resistance as tables over drawn width and spacing
  to the nearest facing shape, read linearly between grid points and held at the edges (each layer
  read past its grid noted once);
- thickness over the layer's drawn density in a window around each region, the sheet resistance
  scaled by the nominal thickness over it;
- a sheet resistance per multi-patterning mask, and a shift of mask 2 against mask 1 that moves the
  lateral gap between shapes of two masks (a shift that closes a gap is refused);
- a cross-section: sloped sidewalls (the inclined-plane closed form
  \\( C/L = \varepsilon_0 k \ln(1 + 2t\cot\theta/S)/(\pi - 2\theta) \\) and a mean width
  narrower by \\( t\cot\theta \\)), an air gap between lines closer than a stated spacing, and a
  damaged sidewall film in series with the gap;
- via resistance by cut area, by enclosure coverage and by current (a current table is refused:
  extraction has no current through a via).

Plain-text ITF and ICT technology files are read in their open subsets, round trip, and a compiled
or encrypted file is refused by name. The deck states the effects with `pex_etch`, `pex_sheet`,
`pex_density`, `pex_colour`, `pex_profile` and `pex_via` ([Process effects](../deck/extraction.md#process-effects)),
and `gpurify pex` applies them; a table read outside its grid is held at its edge and the layer is
named in a header note of the written netlist. Left for a later round: the effects in the field
solve (it reads the drawn rectangle in one stratified stack) and its cross-sections, the backside
stack, nano-TSVs and buried rails (P16), lowering a technology file into the deck's `pex` rows, and
density-dependent coupling. The calibration values are the foundry's; no open PDK publishes them.

**Sources.** The [ngspice manual](https://ngspice.sourceforge.io/docs.html), resistor model
parameters `tc1` and `tc2`. The example's coefficients are SkyWater SKY130's met1 `tc1rm1` and
`tc2rm1` at `tnom = 30`, in the
[sky130_fd_pr resistor and capacitor models](https://github.com/google/skywater-pdk-libs-sky130_fd_pr).
The Synopsys StarRC datasheet, for the effects not modelled.

## Device, fill and 3D effects

### PEX-011: Device-region parasitics

**What it catches.** The capacitance inside a transistor's footprint that its SPICE model leaves to
extraction: from the gate to the source and drain contacts, and from the gate to the diffusion
beside it. In advanced nodes it is a large share of a gate's load, and it adds Miller feedback from
drain to gate. Without it, a simulation of the extracted netlist runs fast.

**How GPurify measures it.** For every MOS whose model a `pex_device` line names, GPurify adds
`(gate_contact_cap + gate_diffusion_cap) × W` from the gate's net to the source's, and the same
again to the drain's. `W` is the extracted gate width. A finger has one source side and one drain
side of its width, so the total is the same however the width is split into fingers. A side on the
gate's own net gets nothing. A transistor sized by its fins (`fins` with no `fin_pitch`) has no
width and is left out, with a note naming the model and how many in every parasitic file's header.

![An nfet 2 µm wide, poly gate inp across a diffusion with source tail and drain outp, beside two 1 aF capacitors from inp to tail and from inp to outp](../../diagrams/pex-011.svg)

**In the deck.**

```text
pex_device "<model>" gate_contact_cap <aF/um> gate_diffusion_cap <aF/um>
```

The shipped `sky130` deck with one line added:

```text
pex_device "sky130_fd_pr__nfet_01v8" gate_contact_cap 0.3aF/um gate_diffusion_cap 0.2aF/um
```

**Example output.** A differential pair of two 2 µm nfets, gate `inp` on `XM1` between `tail` and
`outp`:

```sh
gpurify pex diffpair.gds --deck sky130_dev.deck --reference diffpair.spice --format spice > diffpair.sp
```

```text
.subckt diffpair inp inn outp outn tail vss
...
C2 inp inn 0.017049f
C3 inp outp 0.001000f
C4 inp tail 0.001000f
...
```

`C3` and `C4` are the device region: 0.3 aF/µm plus 0.2 aF/µm, times 2 µm, is 1 aF on each side of
`XM1`'s gate. Without the `pex_device` line, both cards are absent.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `<model>` | quoted model name | A `device mos` model of the deck. Each model is stated once. |
| `gate_contact_cap` | capacitance per length (`aF/um`) | Gate to source or drain contact, per µm of gate width. Zero or more. |
| `gate_diffusion_cap` | capacitance per length (`aF/um`) | Gate to the diffusion beside it, per µm of gate width. Zero or more. |

**Status and limits.** Partial. The values are the deck's; they come from the foundry's device
cross-section, which no open PDK publishes. Not modelled: trench-contact resistance, and the gate
resistance that the position of the gate contact sets. Both need a node inside the device, and the
netlist attaches each terminal at the node of the region it touches (see
[PEX-017](output.md#pex-017-simulator-ready-netlist)).

**Sources.** GPurify-specific. The Synopsys StarRC datasheet, for device-region (MEOL)
extraction.

### PEX-012: Metal fill treatment

**What it catches.** The capacitance that dummy metal fill adds to the signal wires around it. Fill
sits between and beside wires, so it raises both their ground capacitance and their coupling. Left
out, the extraction reads low; extracted as signal nets, the fill buries the netlist in thousands of
unnamed nets.

**How GPurify measures it.** A net drawn only on a `pex_fill` layer is a fill piece, not a signal.
GPurify extracts each piece like any net: a fill layer at the height and thickness of a metal layer
couples sideways to that metal as if it were one layer, by the metal's dielectric, coupling reach and
process effects. Then it applies the treatment, and removes the fill nets from the output:

- `floating`: each piece is a conductor with no charge. GPurify eliminates the pieces from the
  capacitance network together (a Kron reduction). Two nets coupled to a lone piece by
  \\( c_1 \\) and \\( c_2 \\), the piece to ground by \\( c_g \\), couple through it by
  \\[ \frac{c_1 c_2}{c_1 + c_2 + c_g} \\]
  and each keeps its share of the path to ground.
- `grounded`: each piece is tied to ground, so a net's coupling to it becomes capacitance to ground.
- `ignored`: the fill is left out, and every element touching it is dropped.

A cluster of up to 2,048 coupled floating pieces is eliminated as one dense matrix. A larger cluster
is eliminated piece by piece instead (the star-mesh transform, fewest couplings first), which is the
same reduction to round-off and is refused only when it would pass 16,777,216 couplings.

When every net a fill cluster couples to is field solved (`pex_field` or `--quasistatic`), the
pieces enter the field solve as conductors of their own: floating pieces carry no charge, and the
solver's capacitance matrix is reduced over them by the Schur complement
\\( C_{ss} - C_{sf} C_{ff}^{-1} C_{fs} \\); grounded pieces are held at 0 V, so their rows leave
the matrix and a solved net's charge on them is capacitance to ground. A cluster that also touches
a net priced by closed forms stays with the closed forms, so a piece is never priced twice.

With `virtual` after the treatment, the fill is drawn inside the run instead of read from the
layout: the deck's `fill` line for that layer places its squares as `gpurify fill` would place them,
each square is a fill net of its own with the row's treatment, and no shape is written. Extracting
the unfilled layout with `virtual` gives what extracting the layout `gpurify fill` writes gives.

![Bars a and b on met1 with three met1_fill squares between them; one square couples 63.4 aF to each bar and 131 aF to ground, reduced to 0.161 fF a to b](../../diagrams/pex-012.svg)

**In the deck.**

```text
pex_fill <layer> floating|grounded|ignored [virtual]
```

```text
grid 5nm
layer met1 = gds(68, 20)
layer met1_fill = gds(68, 28)
connect conductors [met1, met1_fill]
connect label met1 names met1
pex met1 thickness 360nm height 1376.1nm sheet 0.125ohm dielectric 4.5 area_cap 25.78aF/um2 fringe_cap 40.57aF/um
pex met1_fill thickness 360nm height 1376.1nm sheet 0.125ohm dielectric 4.5 area_cap 25.78aF/um2 fringe_cap 40.57aF/um
extraction rcc coupling_halo 10
pex_fill met1_fill floating
```

**Example output.** Nets `a` and `b` are met1 bars 10 µm × 0.5 µm, 2 µm apart. Between them sit
three 1 µm met1_fill squares at x = 1.5, 4.5 and 7.5 µm, each 0.5 µm from both bars (a test runs
this deck on that layout and holds every number below):

```sh
gpurify pex fillpex.gds --deck fillpex.deck --format spice > fillpex.sp
```

```text
.subckt fillpex a b
C1 a 0 0.917805f
R1 a a#1 2.500000
C2 a b 0.175484f
C3 b 0 0.917805f
R2 b b#1 2.500000
.ends fillpex
```

Each square faces each bar over 1 µm across 0.5 µm, which is 63.35 aF, and has 129 aF (the middle
one 117 aF) of its own to ground; neighbouring squares couple by 21.5 aF. They hide 3 of the bars'
10 µm from each other, which leaves 127.7 aF of direct coupling. Floating, the three squares add
47.8 aF to it, and 94.4 aF to each bar's 823.4 aF to ground. With `grounded`, each bar's ground
capacitance is instead 0.823391 fF + 3 × 63.35 aF = 1.013441 fF, and the coupling is the direct
0.127665 fF.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `<layer>` | layer | A conductor layer with a `pex` line, stated once. A net drawn only on it is fill. |
| `floating` | keyword | Fill floats: its couplings are in series. |
| `grounded` | keyword | Fill is at ground: couplings to it are capacitance to ground. |
| `ignored` | keyword | Fill is left out. |
| `virtual` | keyword | Optional. The layer's `fill` line draws the fill inside the run; the deck must state one. |

**Status and limits.** Partial. Done: drawn and virtual fill, floating, grounded or ignored; fill as
conductors of the field solve; clusters of any size up to the coupling limit; and the sideways
coupling of coplanar fill. Left is accuracy beside closed-form nets, which is the closed forms' own
([capacitance](capacitance.md)), and a foundry's pattern. The treatment is the deck's; no open deck
states one, and which a foundry signs off with is its own. Virtual fill is the deck's own `fill` line, not a foundry fill
tool's pattern. A fill cluster that couples to a closed-form net is priced by
the closed forms even beside a field-solved net. A coplanar fill piece's sideways coupling to a
metal is the closed form of two long facing walls and their fringe; field-solved, it is the
field's. The ends of a small square have no term: a 1 µm square 0.5 µm from a 0.36 µm thick bar
couples by 0.063 fF in the closed form and 0.108 fF in the field solver, so put the nets fill
matters to on a `pex_field` line.
A fill piece's resistance plays no part.

**Sources.** The Synopsys StarRC and Cadence Quantus datasheets, for the floating and grounded
treatments. Kron, *Tensor Analysis of Networks* (1939), for the elimination; Rosen, "A new network
theorem", *Journal of the IEE* 62 (1924), for the star-mesh transform.

### PEX-015: 3D-IC extraction

**What it catches.** The capacitance and resistance of a through-silicon via (TSV), which joins
the front-side metal to a backside pad or another die. A TSV is tens of micrometres long, and its
oxide liner to the silicon is a capacitor of tens to hundreds of femtofarads that loads every
signal crossing between dies.

**How GPurify measures it.** Each cut on a `pex_tsv` layer is a copper cylinder through the
silicon, with the radius of the circle of the cut's drawn area, inside an oxide liner. GPurify adds
its liner capacitance to ground on the node of the net it lands on,

\\[ C = \frac{2\pi \varepsilon_0 k\, l}{\ln\left((r + t)/r\right)} \\]

where \\( l \\) is the `length`, \\( t \\) the `liner` thickness, \\( k \\) the `liner_k` and
\\( r = \sqrt{A/\pi} \\) for a cut of area \\( A \\). The cut's resistance is the `pex` row's
resistance per cut, in series between the layers it joins; with `resistivity`, it is the copper
column's own, \\( \rho l / A \\), so a wider cut has less.

With `doping`, `substrate` and `bias`, the TSV, its liner and the silicon are a MOS capacitor
(Katti et al., section II-B). A depletion region grows from the liner's outer radius
\\( r_{ox} \\) to \\( r_d \\) until its charge, \\( qN\pi(r_d^2 - r_{ox}^2) \\) per length, holds the
bias across the liner and the silicon; it stops growing at inversion, where the silicon's potential
reaches \\( 2\phi_F \\). Its capacitance \\( 2\pi\varepsilon_{si} l / \ln(r_d/r_{ox}) \\) is in
series with the liner's. A bias that accumulates the silicon leaves the liner's alone. Silicon is
taken at 300 K: \\( \varepsilon_{si} = 11.9 \\), \\( n_i = 9.65 \times 10^9 \\) cm⁻³.

With `coupling_reach`, two cuts of different nets whose centres are within it couple through the
silicon: each cut's capacitance above, in series with the silicon between their two depletion edges,
the capacitance of two parallel cylinders of radii \\( a \\), \\( b \\) at pitch \\( p \\),
\\( 2\pi\varepsilon_{si} l / \operatorname{acosh}((p^2 - a^2 - b^2)/2ab) \\). This is Xu,
Pavlidis and De Micheli's pair model with the silicon lossless, its high-frequency limit. Two cuts
whose depletion edges meet are refused, since the model has no value there. For a 5 µm square cut,
\\( r = 2.821 \\) µm. With a 50 µm length and a 200 nm liner of \\( k = 3.9 \\),
\\( C = 2\pi \times 8.854 \times 10^{-3} \times 3.9 \times 50 / \ln(3.021/2.821) = 158.4 \\) fF.

![A 50 µm TSV in its 200 nm liner, joining met1 pad t to backside pad bmet, beside its network: 0.02 Ω from t to t#0 and 158.4 fF of liner on t#0](../../diagrams/pex-015.svg)

**In the deck.**

```text
pex_tsv <cut layer> length <length> liner <length> liner_k <k> [resistivity <res·len>] [doping <N> substrate p|n bias <V>] [coupling_reach <length>]
```

```text
grid 5nm
layer met1 = gds(68, 20)
layer tsv = gds(80, 0)
layer bmet = gds(81, 0)
connect conductors [met1, bmet]
connect via tsv [met1, bmet]
connect label met1 names met1
pex met1 thickness 360nm height 1376.1nm sheet 0.125ohm dielectric 4.5 area_cap 25.78aF/um2 fringe_cap 40.57aF/um
pex bmet thickness 1000nm height 0nm sheet 0.02ohm area_cap 0aF/um2 fringe_cap 0aF/um
pex tsv thickness 100nm height 0nm sheet 0.02ohm area_cap 0aF/um2 fringe_cap 0aF/um
extraction rcc coupling_halo 10
pex_tsv tsv length 50um liner 200nm liner_k 3.9
```

**Example output.** Net `t` is a 10 µm met1 pad over one 5 µm TSV cut, landing on a 10 µm backside
pad:

```sh
gpurify pex tsv.gds --deck tsv.deck --format spice > tsv.sp
```

```text
.subckt tsv t
C1 t#0 0 158.375233f
...
C2 t 0 4.200800f
...
```

`C1` is the liner, 158.4 fF, on the backside pad's node. `C2` is the met1 pad's own capacitance to
the substrate: 25.78 aF/µm² × 100 µm² plus 40.57 aF/µm × 40 µm.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `<cut layer>` | layer | A `connect via` cut layer, stated once. |
| `length` | length | The TSV's length through the silicon. Positive. |
| `liner` | length | The oxide liner's thickness. Positive. |
| `liner_k` | number | The liner's relative permittivity. Positive. |
| `resistivity` | resistance × length (`ohm·um`) | The fill's resistivity: each cut's resistance is \\( \rho l / A \\). Positive. Without it, the `pex` row's per cut. |
| `doping` | number, cm⁻³ | The silicon's doping. Positive. With `substrate` and `bias`: all three or none. |
| `substrate` | `p` or `n` | The silicon's type. |
| `bias` | voltage | The TSV's bias against the silicon; negative is allowed. |
| `coupling_reach` | length | The farthest centre-to-centre pitch at which two cuts couple. Positive. Without it, no cut couples to another. |

**Across dies.** `gpurify system <system.json> --reference <netlist> --format spef` (or `dspf`)
writes one file for the whole assembly. Each die is extracted alone with its own deck, as
`gpurify pex` extracts it, so a die's TSVs follow its own `pex_tsv` lines and an interposer or
redistribution layer is a die whose deck states its own stack. The dies' nets are joined as system
LVS joins them, each named `<die>.<label>` by its lowest named member. Every bonded bump pair is a
π: the bond's `resistance_ohm` between the two dies' nets, and half its `capacitance_ff` to
ground on each side. A bond in the system file states both values, or the pillar's geometry in
their place:

```json
"bonds": [{ "a": { "die": "Xint", "layer": "ubump" }, "b": { "die": "Xcpu", "layer": "bump" },
            "resistance_ohm": 0.025, "capacitance_ff": 12.5 }]
```

```json
"bonds": [{ "a": { "die": "Xint", "layer": "ubump" }, "b": { "die": "Xcpu", "layer": "bump" },
            "pillar": { "height_nm": 20000, "resistivity_ohm_um": 0.13, "contact_ohm_um2": 2,
                        "dielectric_k": 3.5, "reach_nm": 60000 } }]
```

A pillar stands on the area \\( A \\) its two bumps share, so its resistance is
\\( (\rho h + \rho_c)/A \\): the column's, from `resistivity_ohm_um` and `height_nm`, and the
contact's, from `contact_ohm_um2`. Two bumps sharing 3 µm² under the values above give
\\( (0.13 \times 20 + 2)/3 = 1.533 \\) Ω. Two pillars of different nets whose centres are within
`reach_nm` couple through the underfill as two parallel cylinders of their areas' radii, half at each
end: at a 10 µm pitch those two couple by 0.841 fF. A third pillar between two does not shield them,
and two that meet are refused. `height_nm` 0 is a hybrid bond: its contact alone, and no coupling.
Where a die's deck keeps no coupling (`extraction c` or `rc`), a bond's couplings are ground; where
one keeps no capacitance (`r`), they are left out.

A bond whose bumps meet and that states neither is refused rather than priced at zero, as is a die
whose own extraction refuses or whose network has nodes inside devices.

Across a face-to-face bond (neither face is its die's TSV back), the nets each die's `pex_field`
lines send to the field solver are solved again in one region spanning both stacks. The die listed
first keeps its frame; the other is turned over above it, the two faces' tops meeting at the bond
plane, so a layer of the upper die at height \( h \) and thickness \( t \) lies at
\( Z - h - t \), where \( Z \) is the two faces' heights summed. The dielectric is each die's
own on its side of the bond plane; a `pillar` with a height holds the faces that far apart, in
its `dielectric_k`. The upper die's substrate is a plate held at ground at
\( Z \), over the solved nets' footprint grown by \( 2Z \): between two grounds a field falls as
\( e^{-\pi x / Z} \), so under 0.2 % of it reaches past the plate. The change this region makes
to each die's own solve is added to the assembly, couplings between the two dies' nets included, so
a solved net's values are the region's. A face whose layer states no height and thickness is refused
when the bond has such nets.

`"joint_region": "all"` on the bond solves every net of both dies in that region, not only the
`pex_field` ones. The change it makes is then added to the closed-form values too, so every net
couples across the bond as the field solver finds. The region is one solve over both dies, so it is
for small dies or cut-out blocks: one past the field solver's panel limit is refused by name. The
pillars are not conductors of the region, and a face-to-back bond with this key is refused.

Against FastCap 2.0, held by `tests/xcheck/fastcap_3d.tsv` (the comparison suite): the liner of a
1 µm radius TSV in 0.5 µm of oxide reads 2.14042 fF over 4 µm of length where FastCap's three
refinements extrapolate to 2.14018 ± 0.00026 fF; two 1 µm plates 0.5 µm apart across a bond couple by
0.0936 fF where FastCap gives 0.0957 ± 0.0024 fF, and the plates' totals are 1.1 % and 1.2 % under
FastCap's, inside its 2.5 % uncertainty on that structure.

**Status and limits.** Partial. The values are the deck's and the system file's; no open PDK has a
TSV. Done: TSV resistance, liner, depletion and pair coupling; interposer and redistribution wiring;
a bump, pillar or hybrid bond by its values or its geometry; and coupling across a face-to-face
bond, for the `pex_field` nets, or for every net with `"joint_region": "all"`. Left:

- Coupling across the bond of a whole die. The region is one field solve, refused past the panel
  limit, and nets left to the closed forms couple across the bond only under `all`.
- The silicon's loss: its conductance, so TSV coupling is the high-frequency limit.
- Shielding: a third TSV or pillar between two does not shield them, and pillars are not conductors
  of the region.
- The region is solved without fill that a die's own solve took into the field (that fill's effect
  stays as the die solved it), and a die in two face-to-face bonds takes each bond's change in turn.

**Sources.** Katti, Stucchi, De Meyer and Dehaene, "Electrical modeling and characterization of
through silicon via for three-dimensional ICs", IEEE Transactions on Electron Devices 57(1), 2010,
equation 2 and section II-B. Xu, Pavlidis and De Micheli, "Analytical models for the inductance and
capacitance of through-silicon vias", IEEE Transactions on Electron Devices 57(12), 2010. Smythe,
*Static and Dynamic Electricity* (1950), §4.13, for two parallel cylinders. Sze and Ng, *Physics of
Semiconductor Devices*, 3rd ed. (2007), Appendix G, for silicon. The Synopsys StarRC datasheet and
Siemens Calibre 3DSTACK, for 3D-IC extraction.

### PEX-018: Automatic engine choice

**What it catches.** The nets the pattern tables price badly: wires narrower than the tables'
narrowest line, wires closer than their first spacing, shapes on a layer the tables do not
describe, and device or middle-of-line layers whose geometry no canonical pattern resembles. A
sign-off extractor sends such regions to its field solver and the rest to its tables; doing it by
hand means knowing in advance which nets those are.

**How GPurify measures it.** Before the extraction, GPurify decides per net which engine prices its
capacitance. A net goes to the field solver (as [PEX-005](#pex-005-field-solver-reference-for-selected-nets)
solves it) when `--quasistatic` names it, when a `pex_field nets` line names it, when any of its
shapes lies on a `pex_field layers` layer, or, under `pex_field uncovered`, when the pattern tables
do not cover it. A net is not covered when one of its shapes lies on a conductor above the substrate
with no table row, is narrower than its layer's `width` row, faces a shape of its own layer
nearer than the layer's first `spacing` row, or has an edge with a conductor on another table layer
beside it, within the layer's reach, that neither lies under the strip outside the edge nor
reaches over it: no pattern prices that coupling, so the tables leave it out. Every other net takes the tables
([Pattern capacitance](../deck/extraction.md#pattern-capacitance)). Each decision is a note in the
parasitic file's header: which tables priced the run, and for every field-solved net why. A net the
tables do not cover, without `pex_field uncovered`, keeps the tables and gets a note saying so.

**In the deck.**

```text
pex_field nets "<net>" ...
pex_field layers [<layer>, ...]
pex_field uncovered
```

```text
include "sky130.patterns"
pex_field layers [poly_c, li_c]
pex_field nets "clk"
pex_field uncovered
```

**Example output.** Three met1 wires A, B and C, 4 µm by 200 nm and 600 nm apart, and a 100 nm
wide wire D, with tables whose `met1` width row is 200 nm, `pex_field nets "B"`,
`pex_field uncovered` and `--quasistatic C`:

```sh
gpurify pex wires.gds --deck wires.deck --quasistatic C --format spef > wires.spef
```

```text
// note: capacitance: pattern tables (stack 3f1c…, solver bem, error bound 0.004) for every net not field solved
// note: net B field solved: named by pex_field nets
// note: net C field solved: named by --quasistatic
// note: net D field solved: not covered by the pattern tables (a shape on met1 narrower than the table's 200nm)
```

**Options.**

| Line | Meaning |
|---|---|
| `pex_field nets` | Field-solve these nets. Each name must label exactly one extracted net. |
| `pex_field layers` | Field-solve every net with a shape on one of these `connect conductors` layers. |
| `pex_field uncovered` | Field-solve every net the tables do not cover. Requires `pex_pattern` tables. |

**Status and limits.** Partial. The choice is per net: a net is solved whole, never one region of
it, and the region list in the report is the list of field-solved nets with their reasons. The
coverage test reads widths, spacings, layers and conductors beside an edge on another layer; a
crossing of two table layers, a line between neighbours above and below, or a dense bus is always
left to the tables. A crossing's coupling is the tables' largest error, so they can be off by more
than the value itself (the measured errors are in
[PEX-002](capacitance.md#pex-002-area-and-fringe-capacitance-to-substrate)). On random routes the
covered nets' totals are within 9.6 % against every net's 12 %. The field solve's cost is
not weighed: a long net sent to the solver can make the run slow, and one past the solver's panel
budget is refused as `--quasistatic` refuses it.

**Sources.** The Siemens Calibre xACT 3D, Synopsys StarRC and Cadence Quantus datasheets, for a
rule-based extractor that sends selected nets to an embedded field solver.
