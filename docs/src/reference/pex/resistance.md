# Resistance extraction

GPurify gives every wire a resistance from its layer's sheet resistance and its number of squares,
and every via array a resistance from its layer's resistance per cut. The values go into the SPEF
`*RES` section and the DSPF and SPICE `R` cards.

## Wires and vias

### PEX-001: Sheet and via resistance

**What it catches.** The series resistance of each wire and via on a net. A long, narrow wire or a
single-cut via adds IR drop and RC delay that the schematic does not show. A timing tool or a
simulator needs these values to predict the real circuit.

**How GPurify measures it.** GPurify first merges a net's shapes on each layer, so a wire reads the
same however it was cut into polygons. Each merged piece is a region. A region's resistance is
`sheet × L / W`, where `L` and `W` are the sides of the rectangle with the region's area and
perimeter. For a straight wire, that is its length over its width. A via array is the cuts that
join the same two regions. Its resistance is the layer's resistance per cut divided by the number of
cuts, in series between the wire below and the wire above.

![A met1 wire 10 µm long climbing a via to a met2 wire, extracted as three resistors in series: met1 8.88 Ω, via 4.5 Ω, met2 1.28 Ω](../../diagrams/pex-001.svg)

Two pieces of a net that touch only at a corner are two regions, since a point carries no current.
GPurify chains them with no resistance between them.

**Along the current path.** With a `resistance path` line in the deck, a region's resistance is
solved between its terminals instead: each pin (a label's anchor) and each via array landing on it.
Every terminal is a node, so a via's node sits where the via lands and a wire tapped in its middle
reads as two resistors. GPurify solves the region as a sheet on cells graded from a quarter of its
narrowest run, solves again with every cell halved, and extrapolates the two with the exponent of a
right-angled corner (`h^(4/3)`). A bend's corner square so counts its conformal value, `1 − 2 ln 2 /
π = 0.559` squares (Hall 1967), a width step from `a` to `b` its conformal excess (0.250 squares at
1:2), and a tee the share of its junction the current crosses. The region's ground C is split evenly
over its nodes: a two-terminal wire is the π model. `resistance mesh`, or `plate` and `nets` under
`path`, solve on a mesh of pitch `cell` instead, for a wide plate or a power device whose current
spreads. See [the deck's resistance model](../deck/extraction.md#resistance-model).

**In the deck.**

```text
pex <layer> thickness <length> height <length> sheet <resistance> [dielectric <k>] area_cap <aF/um2> fringe_cap <aF/um> [tc1 <1/K> tc2 <1/K2>]
```

For a via layer, `sheet` is the resistance of one cut.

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

The values are SkyWater SKY130's met1, via and met2.

**Example output.** Net `a` is a met1 wire 10 µm × 0.14 µm with a 0.3 µm landing pad, a single via
cut, and a met2 wire 0.3 µm × 3.08 µm:

```sh
gpurify pex pair.gds --deck wires.deck --format spef > pair.spef
```

```text
*D_NET a 2.020625
...
*RES
1 a a:1 8.878497
2 a:1 a:2 4.500000
3 a:2 a:3 1.283333
```

The met1 region reads 71.03 squares at 0.125 Ω, or 8.88 Ω. The cut adds 4.5 Ω in series, and the
met2 wire adds 10.27 squares, or 1.28 Ω. From `a` to `a:3` that is 14.66 Ω.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `sheet` | resistance | Sheet resistance per square of a conductor, or resistance of one cut of a via layer. Must be positive on every layer that carries a net. |
| `thickness` | length | Layer thickness. Must be positive. |
| `height` | length | Height of the layer's bottom above the substrate. |
| `tc1`, `tc2` | per kelvin, per kelvin squared | Temperature coefficients, required on every row when the deck states a `temperature`. See [PEX-007](accuracy.md#pex-007-process-effects). |
| `resistance path\|mesh cell <len>` | model, length | Solve each region between its terminals; `cell` is the mesh pitch and a pin's contact side. `plate <ratio>` and `nets "<net>" ...` mesh wide or named regions under `path`. |

**Status and limits.** Implemented. Without a `resistance` line, a region that is not a straight
wire (a bend, a T, a width step) reads as the rectangle of its area and perimeter, and a region has
one node, so GPurify does not tell where along a wire a via lands; the default stays so that
existing decks extract the same bytes. With `resistance path` or `mesh`: a device terminal sits on
its region's first terminal, not where it touches; a via array is one terminal, its cuts lumped;
pieces of a net that touch only at a corner are not joined; a process corner or sensitivity whose
edit moves a pin or via landing on or off a region is refused by name, since its nodes would not be
the nominal's; a region with more than 1024 terminals,
or needing more than 262144 cells, is refused and named. A tee has no published closed form at hand,
so it is held to a Laplace solve written in the tests.

A conductor with 45-degree edges is measured on its true outline: its area, its perimeter (each
diagonal edge its true length) and the rectangle of the two, so a 45-degree bar is `Rs·L/W`
exactly. Under `resistance path` or `mesh` the grid's cells are cut by the diagonal edges and each
face conducts by the part of it inside the conductor, so a uniform current along a 45-degree bar
is exact on any grid; the tests hold a 45-degree strip to the Laplace solve of its staircases,
which converge on it, and to a quarter turn. A layer with an edge at any other angle cannot be
merged exactly, so GPurify refuses it and names the layer. The field solves (`capacitance field`,
`random_walk`), inductance, point-to-point resistance and Liberty characterisation still take
rectilinear shapes only and refuse a 45-degree layer by name. A conductor or via layer that carries
a net and has no `pex` line, or a zero `sheet`, is refused:

```text
  pex: refused, layer via: no pex row gives this via layer a positive resistance per cut
```

**Sources.** Weste and Harris, *CMOS VLSI Design*, 4th edition (2011), chapter 6. P. M. Hall,
"Resistance calculations for thin film patterns", *Thin Solid Films* 1 (1967) 277 (the bend and the
width step). L. F. Richardson, *Phil. Trans. R. Soc. A* 210 (1911) 307, and G. Strang and G. Fix,
*An Analysis of the Finite Element Method* (1973), chapter 8 (the extrapolation and its exponent). The example's
values are the
[SkyWater SKY130 parasitic tables](https://github.com/google/skywater-pdk/tree/main/docs/rules/rcx)
and the cut resistances in Magic's SKY130 technology file.

### PEX-020: A conductor with no stated sheet resistance

**What it catches.** A layer that joins nets, a well most often, whose process states no sheet
resistance. GPurify never fills in a number, and the output says what it leaves out.

**How GPurify measures it.** With `pex <layer> sheet unstated` in the deck, the layer's resistance
and capacitance and the vias into it are left out. A net its other layers hold together keeps every
element of theirs. A net only this layer joins is written as one node with its other layers'
capacitance; the rules and reports that need its resistance refuse it by name and run on the rest.

**In the deck.** See [a layer with no stated resistance](../deck/extraction.md#a-layer-with-no-stated-resistance).

**What a report looks like.**

```text
pex note: layer nwell: its sheet resistance is unstated (...)
pex note: net VDD: one node with no resistance: only layer nwell joins (...)
```

**Status and limits.** Implemented. The grid, point-to-point and ESD path rules, `report p2p`, a
field solve and Liberty refuse a net only such a layer joins, and
[hierarchical extraction](hierarchy.md) runs flat. A bulk or port on the layer is an ideal connection.
