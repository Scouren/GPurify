# Latch-up checks

These checks find the layout that lets the parasitic PNP and NPN of a CMOS process turn on as a
thyristor: diffusions too far from their taps, guard rings missing, distant, narrow or on the wrong
rail, and junctions the supplies can forward-bias. Some are purely geometric; the rest read the
[design intent](../design-intent.md) and the voltages GPurify propagates from it.

## Tap distance and tie area

### ERC-D1: Maximum distance to a well or substrate tap

**What it catches.** A diffusion with a point further from the nearest tap than the foundry allows.
The well or substrate under that point connects to its rail only through a long, resistive path. A
small injected current then raises the local potential enough to turn on the parasitic bipolar
transistor and start latch-up.

**How GPurify measures it.** For every polygon of the region layer, GPurify finds the point of the
polygon furthest from the nearest edge of any tap, every point and not only the corners. The
distance is Euclidean. A region drawn with a hole is measured as if the hole were filled, which only
adds violations.

The well between that point and the tap is the base resistance of the parasitic PNP under the
diffusion. With an N+ diffusion in the substrate beside the well, that PNP and a parasitic NPN form
the thyristor: current through either resistance turns on one transistor, which feeds the other.

![Cross-section: a pdiff in an n-well whose far end is 52 µm from the n-tap against 20 µm, over the parasitic PNP and NPN of the thyristor](../../diagrams/erc-d1.svg)

**In the deck.**

```text
rule <id> missing_tie(<region>, <tap>; max_distance: <length>)
rule <id> tap_distance(<region>, <tap>) <= <length>
```

The two lines measure the same thing. `missing_tie` runs with `gpurify erc`, `tap_distance` with
`gpurify drc`.

```text
grid 5nm
layer nwell = gds(1, 0)
layer diff = gds(2, 0)
layer tap = gds(6, 0)
layer pdiff = diff and nwell
layer ntap = tap and nwell
rule LU.1 missing_tie(pdiff, ntap; max_distance: 20um)
```

```sh
gpurify erc tap_far.gds --deck tap.deck
```

**Example violation.**

```text
rules:
  LU.1: ran, examined 1 shapes, found 1 violations
violations: 1
  LU.1 error layer pdiff at (55000 nm, 2000 nm) measured 52000 nm against limit 20000 nm on shape 0
...
```

The pdiff runs from 5 µm to 55 µm and its only n-tap ends at 3 µm, so its far corner at (55 µm,
2 µm) is 52 µm from the tap against a 20 µm limit.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `max_distance` | length | The furthest any point of a region polygon may lie from a tap edge. |

**Status and limits.** Implemented. The measured distance is rounded up to the next nanometre, so a
reported value is never at or below the limit. A region with no tap of the tap layer anywhere in the
layout measures 0 taps against 1. Taps on other nets count alike: the check reads geometry, not
which rail the tap is on (see [ERC-D3](#erc-d3-guard-ring-or-well-tied-to-the-correct-rail)).

**Sources.** [GlobalFoundries GF180MCU design manual](https://gf180mcu-pdk.readthedocs.io/en/latest/physical_verification/design_man.html)
rules LU.1 to LU.4; [IHP SG13G2 layout rules](https://github.com/IHP-GmbH/IHP-Open-PDK/tree/main/ihp-sg13g2/libs.doc/doc)
LU.a and LU.b; [ASAP7 design rule manual](https://github.com/The-OpenROAD-Project/asap7_pdk_r1p7/blob/main/docs/asap7_drm_201207a.pdf)
ACTIVE.LUP.1; [ESDA TR18.0-02-20, latch-up EDA](https://www.esda.org/store/standards/product/307/esd-tr18-0-02-20/)
section 3.1.1.

### ERC-D1a: Tap distance set by the space to a neighbouring well

**What it catches.** A diffusion further from its tap than a limit that depends on how close the
opposite-type diffusion sits to the well edge. The closer the two, the stronger the parasitic
thyristor between them, so the foundry tightens the tap distance. GF180MCU LU.1 to LU.4 allow 15 µm
when that space is under 1 µm, 30 µm under 2 µm, and 50 µm from 2 µm.

**How GPurify measures it.** For each region polygon, GPurify looks at every `other` polygon within
`within` of it and takes the least distance from one of those to a `well` polygon. That space picks
the band: below the first `spacing` value the first `max_distance`, and so on. With no `other`
polygon that near, the last band applies. The tap distance is then measured as for
[ERC-D1](#erc-d1-maximum-distance-to-a-well-or-substrate-tap).

![Top view: an ndiff 0.5 µm outside the n-well picks the 15 µm band, and the pdiff's far corner is 22 µm from the n-tap](../../diagrams/erc-d1a.svg)

**In the deck.**

```text
rule <id> conditional_tie(<region>, <tap>, <well>, <other>; within: <length>,
    spacing: [<length>, ..], max_distance: [<length>, ..])
```

```text
grid 5nm
layer nwell = gds(1, 0)
layer diff = gds(2, 0)
layer tap = gds(6, 0)
layer pdiff = diff and nwell
layer ndiff = diff not nwell
layer ntap = tap and nwell
rule LU.4 conditional_tie(pdiff, ntap, nwell, ndiff; within: 50um,
    spacing: [1um, 2um], max_distance: [15um, 30um, 50um])
```

```sh
gpurify erc tap_band.gds --deck band.deck
```

**Example violation.**

```text
rules:
  LU.4: ran, examined 1 shapes, found 1 violations
violations: 1
  LU.4 error layer pdiff at (25000 nm, 2000 nm) measured 22000 nm against limit 15000 nm on shape 0
...
```

The ndiff sits 0.5 µm outside the n-well, under the 1 µm threshold, so the pdiff's band is 15 µm.
Its far corner at (25 µm, 2 µm) is 22 µm from the n-tap. Without the ndiff the limit would be 50 µm
and the pdiff would pass.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `within` | length | How near an `other` polygon must be to the region to set its band. |
| `spacing` | list of lengths, rising | The thresholds between bands. |
| `max_distance` | list of lengths, one more than `spacing` | The tap distance in each band, the last for no near neighbour. |

**Status and limits.** Implemented. The neighbour's space is measured to any `well` polygon, not
only the well the region lies in. That only ever picks a tighter band, never a looser one. The
distance is rounded up and an absent tap reads as 0 taps against 1, as for ERC-D1.

**Sources.** [GlobalFoundries GF180MCU design manual](https://gf180mcu-pdk.readthedocs.io/en/latest/physical_verification/design_man.html)
rules LU.1 to LU.4. The shipped `gf180mcu` deck carries all four.

### ERC-D1b: Minimum well tie area

**What it catches.** A well or guard ring whose tap contacts are too small for the channel area
inside it. Each transistor injects substrate current when it switches. Too little contact area
leaves the well resistance high enough for that current to trigger latch-up, even when every point
is near a tap.

**How GPurify measures it.** For every figure of the merged `region` layer, GPurify adds up the
area of `contact` inside it and the area of `channel` inside it, each with overlaps counted once.
The figure fails when the contact area divided by the channel area is below `min_ratio`. A figure
with no channel area is not checked.

![Top view: an n-well with one 0.3 µm tap contact and five gates of 3 µm² each, a ratio of 0.006 against 0.01](../../diagrams/erc-d1b.svg)

**In the deck.**

```text
rule <id> tie_area(<region>, <contact>, <channel>; min_ratio: <fraction>)
```

```text
grid 5nm
layer nwell = gds(1, 0)
layer diff = gds(2, 0)
layer poly = gds(3, 0)
layer cont = gds(4, 0)
layer tap = gds(6, 0)
layer tap_cont = cont and tap and nwell
layer pgate = poly and diff and nwell
rule tie.area tie_area(nwell, tap_cont, pgate; min_ratio: 1%)
```

```sh
gpurify erc tie_area.gds --deck area.deck
```

**Example violation.**

```text
rules:
  tie.area: ran, examined 1 shapes, found 1 violations
violations: 1
  tie.area error layer nwell at (0 nm, 0 nm) measured 0.006 against limit 0.01 on shape 0
...
```

One 0.3 µm × 0.3 µm contact (0.09 µm²) ties five 0.5 µm × 6 µm gates (15 µm²): a ratio of 0.006
against 0.01. The point is the well's first corner.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `min_ratio` | fraction | The least contact area per unit of channel area. For a guard ring, name the ring itself as `channel`. |

**Status and limits.** Implemented. No known limits.

**Sources.** [ESDA TR18.0-02-20, latch-up EDA](https://www.esda.org/store/standards/product/307/esd-tr18-0-02-20/)
Annex A; [GlobalFoundries GF180MCU design manual](https://gf180mcu-pdk.readthedocs.io/en/latest/physical_verification/design_man.html)
rules LU.7, IO.2 and IO.4.

## Guard rings and their rails

### ERC-D2: Guard ring round a pad diffusion

**What it catches.** A diffusion connected to an I/O pad that no guard ring surrounds, whose ring is
too far away, or whose ring is too narrow. A pad sees off-chip overshoot and undershoot, so its
diffusions inject far more current than core devices. A close, wide ring collects that current
before it reaches a neighbouring well.

**How GPurify measures it.** A target lies inside a ring when it sits in a hole of one figure of the
merged ring layer. With `max_space`, GPurify measures the largest gap from the target's bounding box
to the hole's bounding box on any side. With `min_width`, it measures the ring's narrowest width,
as DRC `width` measures it, and reports each narrow ring once. With `pad`, only targets on a net
that also holds a `pad` polygon count.

![Top view: an ndiff under a pad inside a 1 µm n-tap ring whose inner edge is 24.5 µm away, against limits of 15 µm space and 2 µm width](../../diagrams/erc-d2.svg)

**In the deck.**

```text
rule <id> guard_ring(<target>, <ring>; max_space: <length> | none, min_width: <length> | none,
    pad: <layer> | none, near: <layer> | none, within: <length> | none, clear: <layer> | none)
```

The `pad` layer must carry nets: list it in `connect conductors` and join it to the metal under it.

```text
grid 5nm
layer nwell = gds(1, 0)
layer diff = gds(2, 0)
layer cont = gds(4, 0)
layer met1 = gds(5, 0)
layer tap = gds(6, 0)
layer pad = gds(14, 0)
layer ndiff = diff not nwell
layer ntap = tap and nwell
connect conductors [ndiff, met1, pad]
connect touch_within_layer
connect via cont [ndiff, met1]
connect via pad [met1, pad]
rule IO.1 guard_ring(ndiff, ntap; max_space: 15um, min_width: none,
    pad: pad, near: none, within: none, clear: none)
rule IO.2 warning guard_ring(ndiff, ntap; max_space: none, min_width: 2um,
    pad: pad, near: none, within: none, clear: none)
```

```sh
gpurify erc pad_ring.gds --deck ring.deck
```

**Example violation.**

```text
rules:
  IO.1: ran, examined 1 shapes, found 1 violations
  IO.2: ran, examined 1 shapes, found 1 violations
violations: 2
  IO.1 error layer ndiff at (10000 nm, 14000 nm) measured 24500 nm against limit 15000 nm on shape 0
  IO.2 warning layer ntap at (500 nm, 39500 nm) measured 1000 nm against limit 2000 nm on shape 0
...
```

The ndiff ends at 14 µm and the ring's inner edge is at 38.5 µm: a 24.5 µm gap against 15 µm. The
ring itself is 1 µm wide against the recommended 2 µm, reported once at its first corner. A target
in no ring at all measures 0 rings against 1.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `max_space` | length or `none` | The largest gap from the target to the ring's inner edge, on any side. |
| `min_width` | length or `none` | The least width of a ring that surrounds a target. |
| `pad` | layer or `none` | Only targets on a net holding a polygon of this layer are checked. |
| `near`, `within` | layer and length, or `none` | Only targets within `within` of a `near` polygon are checked ([ERC-D7](#erc-d7-native-device-guard-ring)). |
| `clear` | layer or `none` | The ring's hole must hold no area of this layer outside the target ([ERC-D7](#erc-d7-native-device-guard-ring)). |

**Status and limits.** Implemented. The space is measured box to box, which is exact for rectangular
targets and holes and reports more for other shapes. A `pad` layer must be a conductor, named in
`connect conductors`, so that its polygons are on nets. The shipped `gf180mcu` deck writes IO.1 to
IO.4 but does not yet connect its `pad` layer, so those rows check no target until it does. The
`esd_latchup` check of the [ESD checks](esd.md) combines a pad's clamp path with a ring's width.

**Sources.** [GlobalFoundries GF180MCU design manual](https://gf180mcu-pdk.readthedocs.io/en/latest/physical_verification/design_man.html)
rules IO.1 to IO.4; [IHP SG13G2 layout rules](https://github.com/IHP-GmbH/IHP-Open-PDK/tree/main/ihp-sg13g2/libs.doc/doc)
section 7.2.1; [ESDA TR18.0-02-20, latch-up EDA](https://www.esda.org/store/standards/product/307/esd-tr18-0-02-20/)
section 3.1.2.

### ERC-D3: Guard ring or well tied to the correct rail

**What it catches.** An n-type ring or tap that is not on the most positive supply, a p-type ring
or tap that is not on ground, and a transistor whose source or drain can forward-bias the junction
to its own well. An n-well below the P+ diffusions in it, or a p-substrate above the N+ in it,
turns on the emitter of a parasitic bipolar transistor directly. A ring on the wrong rail collects
nothing.

**How GPurify measures it.** `guard_ring_bias` reads the net of every ring polygon. With
`power: true` the net must be a declared supply held at the highest voltage of any declared power
supply; with `power: false` it must be a declared ground. `well_bias` compares each listed
transistor's bulk with its source and drain, using the range of voltages each net can reach from
the supplies ([how a voltage reaches a net](voltage.md#erc-f1-static-voltage-propagation)). A PMOS
fails when its source or drain can rise above the lowest voltage of its well; an NMOS when they can
fall below the highest voltage of its substrate.

![Cross-section: an n-well tied to VDD at 1.8 V holds a PMOS whose source is on VDDIO at 3.3 V, so the source can sit 1.5 V above the well](../../diagrams/erc-d3.svg)

**In the deck.**

```text
rule <id> guard_ring_bias(<ring>; power: true | false)
rule <id> well_bias(; pmos: [<model>, ..] | none, nmos: [<model>, ..] | none)
```

`well_bias` needs a bulk terminal on each `device mos` row: the fourth layer, here the n-well, which
must itself be a conductor tied to its tap.

```text
grid 5nm
layer nwell = gds(1, 0)
layer diff = gds(2, 0)
layer poly = gds(3, 0)
layer cont = gds(4, 0)
layer met1 = gds(5, 0)
layer text = gds(5, 1)
layer tap = gds(6, 0)
layer ntap = tap and nwell
layer nwell_tie = tap and nwell
layer psd = (diff not poly) and nwell
layer pgate = poly and diff and nwell
connect conductors [psd, ntap, nwell, poly, met1]
connect touch_within_layer
connect via cont [psd, met1]
connect via cont [ntap, met1]
connect via nwell_tie [ntap, nwell]
connect label text names met1
device mos pgate model "pfet" terminals [poly, psd, psd, nwell]
rule LU.9 guard_ring_bias(ntap; power: true)
rule well.bias well_bias(; pmos: ["pfet"], nmos: none)
```

Both rules read the [design intent](../design-intent.md). This example needs two power supplies in
two domains:

```json
{
  "domains": {
    "core": { "voltage_mv": 1800 },
    "io": { "voltage_mv": 3300 }
  },
  "supplies": [
    { "net": "VDD", "domain": "core", "role": "power" },
    { "net": "VDDIO", "domain": "io", "role": "power" }
  ]
}
```

```sh
gpurify erc well_rail.gds --deck bias.deck --intent io.json
```

**Example violation.**

```text
rules:
  LU.9: ran, examined 1 shapes, found 1 violations
  well.bias: ran, examined 1 shapes, found 1 violations
violations: 2
  LU.9 error layer ntap at (1000 nm, 5000 nm) measured 1800 mV against limit 3300 mV on shape 0
  well.bias error layer pgate at (5400 nm, 5000 nm) measured 1500 mV against limit 0 mV on shape 0
...
```

The n-tap, and with it the well, sits on VDD at 1800 mV while the highest supply is 3300 mV. The
PMOS in that well has its source on VDDIO, so the source can sit 1500 mV above its well, against a
limit of 0 mV.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `power` | `true` or `false` | `true` for an n-type ring (the highest power supply), `false` for a p-type ring (a ground). |
| `pmos` | models or `none` | Transistors whose bulk is an n-well. |
| `nmos` | models or `none` | Transistors whose bulk is the p-substrate or a p-well. |

**Status and limits.** Implemented. "Most positive" is the highest declared power supply of the
whole design, not of the ring's own domain: a core n-well ring on a 1.8 V supply fails beside a
3.3 V I/O supply. A ring on no declared supply measures 0 against 1. `well_bias` skips a transistor
whose bulk, or both of whose source and drain, no supply reaches; it cannot decide those. Both
rules report `skipped` without `--intent`. Only the shipped `sky130` deck connects its wells, so
only it carries `well_bias`.

**Sources.** [GlobalFoundries GF180MCU design manual](https://gf180mcu-pdk.readthedocs.io/en/latest/physical_verification/design_man.html)
rules LU.9, LU.10, IO.1 and IO.3.

### ERC-D4: Guard ring resistance and current under injection

**What it catches.** A guard ring whose metal path to its supply is too resistive, or too narrow,
for the current a latch-up test injects. JEDEC JESD78 forces ±100 mA into I/O pins. A ring that
collects that current through a long or thin strap rises far enough to forward-bias the junctions
it was meant to protect.

**How GPurify measures it.** GPurify forces `current` into each polygon of the ring layer, at the
point of its net nearest the centre of the polygon's bounding box. The current leaves at the ring's
supply: at that supply's `pad` polygons held at 0 V, or with none at its feed point. GPurify solves
the resistive network of the ring's net, using each conductor's and cut's `pex` sheet resistance.
It reports the path resistance (the ring's rise over `current`) above `max_resistance`, and each
wire segment carrying more than `max_density` times its width.

![Top view: 100 mA forced into a met1 ring flows through a via and a 1 µm met2 strap to VDD's pad, 4.18 Ω against 2 Ω](../../diagrams/erc-d4.svg)

**In the deck.**

```text
rule <id> esd_path(<pad>, <ring>; clamps: none, current: <current>, clamp_resistance: <resistance>,
    max_resistance: <resistance> | none, clamp_it2: none, max_density: <current per width> | none,
    max_current_per_cut: <current> | none, max_voltage: <voltage> | none, min_width: <length> | none,
    clamp_voltage: none)
```

This is the discharge-path check of the [ESD checks](esd.md) with a second layer: the current enters at the ring instead of
at the pad. With `clamps: none` it flows through the ring's own net only.

```text
grid 5nm
layer met1 = gds(5, 0)
layer text = gds(5, 1)
layer met2 = gds(12, 0)
layer via = gds(13, 0)
layer pad = gds(14, 0)
layer padv = gds(17, 0)
connect conductors [met1, met2, pad]
connect touch_within_layer
connect via via [met1, met2]
connect via padv [met2, pad]
connect label text names met1
pex met1 thickness 360nm height 1400nm sheet 0.125ohm dielectric 3.9 area_cap 25aF/um2 fringe_cap 40aF/um
pex via thickness 400nm height 1760nm sheet 1ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
pex met2 thickness 360nm height 2160nm sheet 0.125ohm dielectric 3.9 area_cap 17aF/um2 fringe_cap 37aF/um
pex padv thickness 500nm height 2520nm sheet 0.5ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
pex pad thickness 1000nm height 3020nm sheet 0.01ohm dielectric 3.9 area_cap 10aF/um2 fringe_cap 20aF/um
rule LU.inject esd_path(pad, met1; clamps: none, current: 100mA, clamp_resistance: 1ohm,
    max_resistance: 2ohm, clamp_it2: none, max_density: 80mA/um, max_current_per_cut: none,
    max_voltage: none, min_width: none, clamp_voltage: none)
```

The ring's net must be a declared supply in the [design intent](../design-intent.md):

```json
{
  "domains": { "core": { "voltage_mv": 1800 } },
  "supplies": [
    { "net": "VDD", "domain": "core", "role": "power" }
  ]
}
```

```sh
gpurify erc ring_inject.gds --deck inject.deck --intent vdd.json
```

**Example violation.**

```text
rules:
  LU.inject: ran, examined 1 shapes, found 3 violations
violations: 3
  LU.inject error layer met1 at (0 nm, 0 nm) measured 4.177083333333317 ohm against limit 2 ohm on met1 shape 0 and pad shape 0
  LU.inject error layer met2 at (1000 nm, 6000 nm) measured 99999.99999999977 uA against limit 80000.00000000001 uA on shape 0 and shape 0
  LU.inject error layer met2 at (11500 nm, 6000 nm) measured 99999.99999999972 uA against limit 80000.00000000001 uA on shape 0 and shape 0
...
```

The path from the ring to the pad is 4.18 Ω against 2 Ω: a short run of the ring, one 1 Ω via,
21 squares of met2 at 0.125 Ω and the 0.5 Ω pad cut. The 1 µm met2 strap carries the whole 100 mA against 80 mA, reported
once per segment.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `current` | current | The injected current; JESD78 uses 100 mA. |
| `clamp_resistance` | resistance | Required by the syntax; unused with `clamps: none`. |
| `max_resistance` | resistance or `none` | The largest path resistance from the ring to its supply's pins. |
| `max_density` | current per width or `none` | The most current a wire may carry per unit of width. |
| `max_current_per_cut` | current or `none` | The most current one via cut may carry. |
| `max_voltage` | voltage or `none` | The highest the ring may rise. |
| `min_width` | length or `none` | The narrowest wire that may carry the injected current. |

The [ESD checks](esd.md) describe `clamps`, `clamp_it2` and `clamp_voltage`, which a ring injection leaves at
`none`.

**Status and limits.** Implemented. The injection is a DC current into the ring's metal, leaving at
its supply's pins. The share of the injected carriers that the substrate collects is not modelled.
A ring whose net is no declared supply is not solved; `guard_ring_bias` reports it. Every conductor
and cut on the path needs a `pex` row with a sheet resistance, or the row is refused. The rule
reports `skipped` without `--intent`.

**Sources.** [ESDA TR18.0-02-20, latch-up EDA](https://www.esda.org/store/standards/product/307/esd-tr18-0-02-20/)
section 2.3; [JEDEC JESD78F.02](https://www.jedec.org/standards-documents/docs/jesd-78b) Table 1;
Siemens Calibre PERC public material.

## Injectors and their victims

### ERC-D5: Voltage-aware aggressor and victim

**What it catches.** A diffusion near a junction that can inject carriers, held to a tighter tap
distance than elsewhere. An aggressor is a diffusion on a pad, or one the supplies can
forward-bias against its own well or substrate: a P+ that can rise above its n-well, or an N+ that
can fall below its p-substrate. The victim within reach collects those carriers, and only a nearby
tap keeps it from triggering.

**How GPurify measures it.** GPurify first selects the aggressors: polygons of the `aggressor`
layer, on a pad net when `pad` is given. With `bias` and `forward`, it keeps an aggressor only when
its net's voltage range can pass the range of the `bias` polygon it lies in
([how a voltage reaches a net](voltage.md#erc-f1-static-voltage-propagation)). Every `region`
polygon within `within` of a kept aggressor is then a victim.

A victim is measured on its part in reach only: the region's rectangles cut to each aggressor
rectangle grown by `within` on both axes. That part is held to `max_distance` from a tap, measured
as for [ERC-D1](#erc-d1-maximum-distance-to-a-well-or-substrate-tap). The finding sits at the
part's point furthest from a tap. Its marker is the part's bounding box, and a property named for
the region layer gives the part's area. A long victim tapped at its far end is therefore flagged
only by how far its near part lies from the tap.

**Off-chip over- and undershoot.** A pad driven from off-chip can swing past its own rails. With
`overshoot`, the highest voltage of a pad net is raised by that much before the `bias` test; with
`undershoot`, its lowest is lowered by that much. A P+ pad diffusion in an n-well on its own
supply then injects (the pad's 1.8 V plus 0.5 V passes the well's 1.8 V), and so does an N+ pad
diffusion in a substrate on ground with an undershoot. A pad net no supply reaches has no rails to
bound it: with an over- or undershoot it is an aggressor wherever its `bias` polygon's voltage is
known. Both options need `pad` and `bias`.

**The substrate-current model (`latchup_margin`).** The same victims, measured by the voltage a
lateral injection raises at the victim's far end instead of by distance. Each aggressor in reach
injects `injection` (J, a current per width of junction), which decays laterally with distance
over the length `decay` (λ). The victim's part is read as a one-dimensional strip of the well's
`sheet` resistance (ρ, ohms per square) running D from its tap to its far end, D being the part's
furthest distance from a tap. The aggressor lies g past that end, g being the victim's least
distance to it. The strip collects, per unit length at distance u from its tap,
J·e^(-(g + D - u)/λ)/λ. That current flows back to the tap, so the voltage at the far end is

```text
V = ρ · J · Σ_aggressors e^(-g/λ) · (D - λ + λ·e^(-D/λ))
```

the integral ∫₀ᴰ u·J·e^(-(g + D - u)/λ)/λ du times ρ. The width cancels: a wider strip collects
more current through a proportionally lower resistance. V is compared against `trigger`, the
voltage that turns the victim's junction on (about 0.6 V for silicon at room temperature); a
victim with V above it is flagged, the finding measuring V in millivolts at the part's furthest
point. The margin is `trigger` minus V. Moving a victim away from its aggressors or adding a tap
can only lower V. Below D/λ = 0.005 the bracket is computed from its series,
D²/(2λ) - D³/(6λ²) + …, where the closed form would cancel.

![Cross-section: a pdiff on VDDIO 3.3 V in an n-well on VDD 1.8 V injects; the ndiff victim beside it is 18 µm from its p-tap against 5 µm](../../diagrams/erc-d5.svg)

**In the deck.**

```text
rule <id> latchup_victim(<aggressor>, <region>, <tap>; within: <length>, max_distance: <length>,
    pad: <layer> | none, bias: <layer> | none, forward: above | below | none
    [, overshoot: <voltage> | none] [, undershoot: <voltage> | none])
rule <id> latchup_margin(<aggressor>, <region>, <tap>; within: <length>,
    injection: <current per width>, decay: <length>, sheet: <resistance>, trigger: <voltage>
    [, pad: <layer> | none] [, bias: <layer> | none] [, forward: above | below | none]
    [, overshoot: <voltage> | none] [, undershoot: <voltage> | none])
```

```text
grid 5nm
layer nwell = gds(1, 0)
layer diff = gds(2, 0)
layer cont = gds(4, 0)
layer met1 = gds(5, 0)
layer text = gds(5, 1)
layer tap = gds(6, 0)
layer pdiff = diff and nwell
layer ndiff = diff not nwell
layer ntap = tap and nwell
layer ptap = tap not nwell
layer nwell_tie = tap and nwell
connect conductors [pdiff, ndiff, ntap, nwell, met1]
connect touch_within_layer
connect via cont [pdiff, met1]
connect via cont [ntap, met1]
connect via nwell_tie [ntap, nwell]
connect label text names met1
rule LU.victim latchup_victim(pdiff, ndiff, ptap; within: 15um, max_distance: 5um,
    pad: none, bias: nwell, forward: above)
```

The `bias` layer must be a conductor tied to its tap, so that it has a net and a voltage. The
example uses the same [design intent](../design-intent.md) as ERC-D3: VDD at 1800 mV and VDDIO at
3300 mV.

```sh
gpurify erc victim.gds --deck victim.deck --intent io.json
```

**Example violation.**

```text
rules:
  LU.victim: ran, examined 1 shapes, found 1 violations
violations: 1
  LU.victim error layer ndiff at (12000 nm, 8000 nm) measured 18000 nm against limit 5000 nm on shape 0
...
```

The pdiff sits on VDDIO (3300 mV) in an n-well on VDD (1800 mV), so it can forward-bias and is an
aggressor. The ndiff 5 µm away is within reach, and its corner at (12 µm, 8 µm) is 18 µm from the
p-tap against 5 µm. Had the pdiff been on VDD, it could not rise above its well and nothing would
be checked.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `within` | length | How near a region polygon must be to an aggressor to be a victim. |
| `max_distance` | length | The tap distance a victim is held to. |
| `pad` | layer or `none` | Only aggressors on a net holding a polygon of this layer count. |
| `bias` | layer or `none` | The well or substrate layer an aggressor lies in. |
| `forward` | `above`, `below` or `none` | `above`: the aggressor can rise above its `bias` polygon's lowest voltage (P+ in an n-well). `below`: it can fall below the highest (N+ in the substrate). |
| `overshoot` | voltage or `none` (optional) | How far above its highest rail a pad net is driven from off-chip. Needs `pad` and `bias`. |
| `undershoot` | voltage or `none` (optional) | How far below its lowest rail a pad net is driven from off-chip. Needs `pad` and `bias`. |

`latchup_margin` takes `within` and the selection options above (`pad`, `bias`, `forward`,
`overshoot`, `undershoot`, each optional), and in place of `max_distance`:

| Parameter | Value | Meaning |
|---|---|---|
| `injection` | current per width (`uA/um`, `mA/um`, `A/m`) | J: the current an aggressor injects per width of junction. |
| `decay` | length | λ: the distance over which that current falls by e. |
| `sheet` | resistance (`ohm`, `kohm`) | ρ: the victim well's sheet resistance, ohms per square. |
| `trigger` | voltage | The voltage at the victim's far end that turns its junction on. |

A strip 20 µm long, tapped at its near end, with an aggressor 5 µm past its far end, of sheet 1 kΩ,
injection 1 µA/µm and decay 10 µm, rises to V = 1000 · 1 · e^-0.5 · (20 - 10 + 10·e^-2) µm =
6.886 mV: well under a 600 mV trigger.

**Status and limits.** Implemented. Aggressors are selected by the `pad` layer, not by a pad's
domain. The part in reach grows each aggressor rectangle by `within` on both axes, a square: near
an aggressor's corner the part reaches up to √2 times `within`, so it can only over-report. The
region and aggressor layers must be rectilinear; a row whose region, aggressor or tap layer is not
is refused. An aggressor or `bias` polygon no supply reaches cannot be judged and is not selected,
except a pad with an over- or undershoot. A row with `bias` reports `skipped` without `--intent`.
As in ERC-D2, a `pad` layer must be a conductor.

The substrate model is first order, and its values come from the deck. It reads each victim as a
one-dimensional strip from its tap to its part's furthest point, with the aggressor on the line
beyond that point. Where a tap lies between the victim and the aggressor, the carriers are
collected near the tap and the real voltage is lower: the model over-reports there. The injected current does not depend on how far the junction
is forward-biased, the parasitic bipolars' gain is not modelled, and several aggressors add
linearly. The well's sheet resistance is one value per row, with no depth or vertical current.

**Sources.** [ESDA TR18.0-02-20, latch-up EDA](https://www.esda.org/store/standards/product/307/esd-tr18-0-02-20/)
section 2.2.3; [GlobalFoundries GF180MCU design manual](https://gf180mcu-pdk.readthedocs.io/en/latest/physical_verification/design_man.html)
section 14.3.2, rules IO.1 (b) and IO.3 (b); Siemens Calibre PERC public material;
[Bailey, "CVC: Circuit Validity Checker", WOSET 2020](https://woset-workshop.github.io/PDFs/2020/a05.pdf).

## Rings for special devices

### ERC-D6: Double guard ring round high-voltage devices

**What it catches.** Two isolated pockets (wells or deep wells) at different voltages placed too
close together with no double guard ring between them, and a high-voltage device not surrounded by
both rings the foundry asks for: an inner P+ substrate ring on ground and an outer N+ ring in an
n-well on the highest supply. High-voltage devices inject more current, so the two rings collect
electrons and holes on their way to neighbouring low-voltage pockets.

**How GPurify measures it.** The `pocket_spacing` kind takes every outer polygon of the `pocket`
layer and pairs them. A pair is checked when the two pockets lie on different nets whose
propagated voltages ([how a voltage reaches a net](voltage.md#erc-f1-static-voltage-propagation))
can differ by more than `min_delta`; a pocket no supply reaches counts as differing. Such a pair
closer than `space` (Euclidean, zero where they touch) is flagged, unless a double guard ring
stands between them: one pocket in a hole of an `inner` ring figure, that whole figure in a hole of
an `outer` ring figure, and the other pocket outside that outer hole. The ring layers are merged
first, so a ring drawn as overlapping bars is one figure with a hole. The finding sits at the
middle of the gap between the two pockets' boxes and measures the distance, rounded down, against
`space`; it names both pockets.

The rings themselves are checked as before: two `guard_ring` rows, one per ring, each needing the
target in a hole of that ring ([ERC-D2](#erc-d2-guard-ring-round-a-pad-diffusion)), and two
`guard_ring_bias` rows for their rails
([ERC-D3](#erc-d3-guard-ring-or-well-tied-to-the-correct-rail)).

![Top view: a high-voltage diffusion inside a p-tap ring on VSS, with no n-tap ring around it](../../diagrams/erc-d6.svg)

**In the deck.**

```text
rule <id> pocket_spacing(<pocket>; space: <length>
    [, inner: <layer> | none] [, outer: <layer> | none] [, min_delta: <voltage>])
```

```text
grid 1nm
layer nwell = gds(1, 0)
layer text = gds(1, 1)
layer pring = gds(2, 0)
layer nring = gds(3, 0)
connect conductors [nwell]
connect label text names nwell
rule HV.pocket pocket_spacing(nwell; space: 10um, inner: pring, outer: nring)
```

With the [design intent](../design-intent.md) declaring VDD1 at 1800 mV and VSS1 as its ground,
an n-well on VDD1 at 0 to 5 µm and one on VSS1 at 9 to 14 µm (both 0 to 5 µm high), and no rings:

```sh
gpurify erc pockets.gds --deck pockets.deck --intent domains.json
```

**Example violation.**

```text
rules:
  HV.pocket: ran, examined 2 shapes, found 1 violations
violations: 1
  HV.pocket error layer nwell at (7000 nm, 2500 nm) measured 4000 nm against limit 10000 nm on shape 0 and shape 1
...
```

The two wells differ by 1.8 V and are 4 µm apart against 10 µm. A `pring` ring with its hole
round the first well, inside an `nring` ring whose hole the second well lies outside, clears it;
the `pring` ring alone does not.

The ring rows for the same devices:


```text
rule <id> guard_ring(<hv target>, <p ring>; ...)
rule <id> guard_ring(<hv target>, <n ring>; ...)
rule <id> guard_ring_bias(<p ring>; power: false)
rule <id> guard_ring_bias(<n ring>; power: true)
```

```text
grid 5nm
layer nwell = gds(1, 0)
layer diff = gds(2, 0)
layer cont = gds(4, 0)
layer met1 = gds(5, 0)
layer text = gds(5, 1)
layer tap = gds(6, 0)
layer hv = gds(9, 0)
layer hvdiff = diff and hv
layer ntap = tap and nwell
layer ptap = tap not nwell
connect conductors [ntap, ptap, met1]
connect touch_within_layer
connect via cont [ntap, met1]
connect via cont [ptap, met1]
connect label text names met1
rule HV.ring.p guard_ring(hvdiff, ptap; max_space: none, min_width: none,
    pad: none, near: none, within: none, clear: none)
rule HV.ring.n guard_ring(hvdiff, ntap; max_space: none, min_width: none,
    pad: none, near: none, within: none, clear: none)
rule HV.bias.p guard_ring_bias(ptap; power: false)
rule HV.bias.n guard_ring_bias(ntap; power: true)
```

The [design intent](../design-intent.md) declares the rails:

```json
{
  "domains": { "core": { "voltage_mv": 5000 } },
  "supplies": [
    { "net": "VDD", "domain": "core", "role": "power" },
    { "net": "VSS", "domain": "core", "role": "ground" }
  ]
}
```

```sh
gpurify erc hv_ring.gds --deck hv.deck --intent core.json
```

**Example violation.**

```text
rules:
  HV.ring.p: ran, examined 1 shapes, found 0 violations
  HV.ring.n: ran, examined 1 shapes, found 1 violations
  HV.bias.p: ran, examined 1 shapes, found 0 violations
  HV.bias.n: ran, examined 0 shapes, found 0 violations
violations: 1
  HV.ring.n error layer hvdiff at (10000 nm, 14000 nm) measured 0 against limit 1 on shape 0
...
```

The p-tap ring on VSS surrounds the high-voltage diffusion and passes. No n-tap ring surrounds it,
so `HV.ring.n` measures 0 rings against 1.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `space` | length | The least distance between two pockets at different voltages. |
| `inner` | layer or `none` (optional) | The inner ring of a double guard ring. Given with `outer`, or neither. |
| `outer` | layer or `none` (optional) | The outer ring of a double guard ring. |
| `min_delta` | voltage (optional, default 0) | Pockets whose voltages can differ by no more than this are not checked. |

The ring rows take the options of `guard_ring` ([ERC-D2](#erc-d2-guard-ring-round-a-pad-diffusion))
and `guard_ring_bias` ([ERC-D3](#erc-d3-guard-ring-or-well-tied-to-the-correct-rail)).

**Status and limits.** Implemented. `pocket_spacing` reports `skipped` without `--intent`, and is
refused when a ring layer is not rectilinear. The double ring is read from the rings' shapes only:
which rail each ring sits on is `guard_ring_bias`'s question. Pockets are compared by their own
polygons, so two touching polygons of one well are two pockets unless drawn merged.

The shipped GF180MCU deck carries the foundry KLayout deck's ring rules. From `ldnmos.rb`: MDN.17,
a `warning` `guard_ring` row, the 10 V LDNMOS (its NCOMP, Poly2 under Dualgate and MVSD, all under
LDMOS_XTOR) in the hole of a PCOMP ring; and MDN.17.pcomp, a `forbidden` row, an LDNMOS region
holding no PCOMP. From `ldpmos.rb`: MDP.17a, a `guard_ring` row, the LDPMOS's MVPSD (in DNWELL,
under LDMOS_XTOR) in the hole of an NCOMP ring in DNWELL when an NCOMP outside DNWELL and Nwell
lies within 40 µm; and MDP.17c, a `forbidden` row, a DNWELL ring holding no NCOMP tap. The
manual's §14.3.4 asks for the double ring between high- and low-voltage devices as a guideline,
with no rule or value, so the shipped deck has no `pocket_spacing` row: a deck that sets a space
writes one. The cross-check runs GPurify's DRC only and does not run the LDMOS unit cells, so the
ledger marks all four not compared.

**Sources.** [GlobalFoundries GF180MCU design manual](https://gf180mcu-pdk.readthedocs.io/en/latest/physical_verification/design_man.html)
section 14.3.4; [ESDA TR18.0-02-20, latch-up EDA](https://www.esda.org/store/standards/product/307/esd-tr18-0-02-20/)
section 3.3.

### ERC-D7: Native device guard ring

**What it catches.** A native (zero-threshold) transistor near an n-well that no substrate guard
ring surrounds, or whose ring also encloses other N+ diffusion or n-well. A native device has no
well implant under it, so the substrate there is lightly doped and easily disturbed. GF180MCU LU.5
asks for a P+ ring round it with nothing of the other type in between.

**How GPurify measures it.** This is `guard_ring` with `near` and `clear`. Only targets within
`within` of a `near` polygon are checked. With `clear`, GPurify takes the hole round the target,
removes the target and the ring, and counts the `clear` figures that still have area there.

![Top view: a native device in a p-tap ring that also holds an ndiff; the n-well 31 µm away is within 50 µm](../../diagrams/erc-d7.svg)

**In the deck.**

```text
rule <id> guard_ring(<target>, <ring>; max_space: none, min_width: none, pad: none,
    near: <layer>, within: <length>, clear: <layer>)
```

```text
grid 5nm
layer nwell = gds(1, 0)
layer diff = gds(2, 0)
layer tap = gds(6, 0)
layer nat = gds(10, 0)
layer natdiff = diff and nat
layer ndiff = (diff not nwell) not nat
layer ptap = tap not nwell
layer between = ndiff or nwell
rule LU.5 guard_ring(natdiff, ptap; max_space: none, min_width: none,
    pad: none, near: nwell, within: 50um, clear: between)
```

```sh
gpurify erc native.gds --deck native.deck
```

**Example violation.**

```text
rules:
  LU.5: ran, examined 1 shapes, found 1 violations
violations: 1
  LU.5 error layer natdiff at (5000 nm, 9000 nm) measured 1 against limit 0 on shape 0
...
```

The native device is 31 µm from the n-well, within 50 µm, so it is checked. Its p-tap ring also
holds one ndiff, so it measures 1 figure between ring and device against 0.

**Options.** As for `guard_ring` ([ERC-D2](#erc-d2-guard-ring-round-a-pad-diffusion)).

**Status and limits.** Implemented. The hole is read as its bounding box less the ring. When the
same ring has another hole inside that box, its contents count too, which only adds violations.

**Sources.** [GlobalFoundries GF180MCU design manual](https://gf180mcu-pdk.readthedocs.io/en/latest/physical_verification/design_man.html)
rule LU.5. The shipped `gf180mcu` deck carries it.

### ERC-D8: Forward-biased diode marked and ringed

**What it catches.** A diode that the supplies can forward-bias but that no latch-up marker
covers. A forward-biased junction injects minority carriers into the substrate. GF180MCU section
14.3.3 asks for such diodes to be marked (its Latchup_MK) so that their guard rings can be checked.

**How GPurify measures it.** For each diode of a listed model, GPurify takes the highest voltage its
anode can reach and the lowest its cathode can reach
([how a voltage reaches a net](voltage.md#erc-f1-static-voltage-propagation)). When the anode can
sit above the cathode, the diode must lie entirely inside one `marker` polygon. Check the rings
round the marked diodes with `guard_ring`, the marker layer as the target.

![Cross-section: a P+ to n-well diode with its anode on VDDIO 3.3 V and its well on VDD 1.8 V, forward by 1.5 V, with no latch-up marker](../../diagrams/erc-d8.svg)

**In the deck.**

```text
rule <id> forward_diode(<marker>; models: [<model>, ..])
```

```text
grid 5nm
layer nwell = gds(1, 0)
layer diff = gds(2, 0)
layer cont = gds(4, 0)
layer met1 = gds(5, 0)
layer text = gds(5, 1)
layer tap = gds(6, 0)
layer latchup_mk = gds(10, 0)
layer dio = gds(18, 0)
layer pdiff = diff and nwell
layer ntap = tap and nwell
layer nwell_tie = tap and nwell
connect conductors [pdiff, ntap, nwell, met1]
connect touch_within_layer
connect via cont [pdiff, met1]
connect via cont [ntap, met1]
connect via nwell_tie [ntap, nwell]
connect label text names met1
device diode dio model "pdiode" terminals [pdiff, nwell]
rule LU.mark forward_diode(latchup_mk; models: ["pdiode"])
```

The example uses the [design intent](../design-intent.md) of ERC-D3: VDD at 1800 mV and VDDIO at
3300 mV.

```sh
gpurify erc fwd_diode.gds --deck diode.deck --intent io.json
```

**Example violation.**

```text
rules:
  LU.mark: ran, examined 1 shapes, found 1 violations
violations: 1
  LU.mark error layer dio at (3500 nm, 2500 nm) measured 1500 mV against limit 0 mV on shape 0
...
```

The anode is on VDDIO and the n-well cathode on VDD, so the diode can be forward-biased by 1500 mV
against 0 mV, and no `latchup_mk` polygon covers it.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `models` | models | The diode models to check. |

**Status and limits.** Implemented. Voltages reach each terminal through transistor channels,
resistors and diodes without any drop, so a diode reads as forward-biased even when the circuit never
drives it that way. That errs toward a false violation. A diode with a terminal no supply reaches
cannot be decided and is not examined. The rule reports `skipped` without `--intent`.

**Sources.** [GlobalFoundries GF180MCU design manual](https://gf180mcu-pdk.readthedocs.io/en/latest/physical_verification/design_man.html)
sections 14.3.2 and 14.3.3.

## Wells shared by transistors

### ERC-D9: PMOS or NMOS devices sharing one well

**What it catches.** A transistor whose well is fed from a different supply than the transistor
itself. When transistors share a well, each one's source should reach the well's own net. A
transistor fed from another supply can forward-bias the shared well's junctions whenever the two
supplies differ, which US patent 5,638,286 names as a latch-up path.

**How GPurify measures it.** For each transistor of a listed model with a bulk net, GPurify accepts
any one of three connections: a channel end on the bulk net; with `resistors: true`, one resistor
from a channel end to the bulk net; or a chain of channels of other transistors on the same bulk
net leading to it. A transistor with none of these fails. Source and drain count alike, as a layout
cannot tell them apart. The check reads connectivity only and needs no design intent.

![Schematic: two PMOS share an n-well tied to VDD; P1's source is on VDD, P2's on VDD2 with no channel path to the well's net](../../diagrams/erc-d9.svg)

**In the deck.**

```text
rule <id> well_sharing(; models: [<model>, ..], resistors: true | false)
```

```text
grid 5nm
layer nwell = gds(1, 0)
layer diff = gds(2, 0)
layer poly = gds(3, 0)
layer cont = gds(4, 0)
layer met1 = gds(5, 0)
layer text = gds(5, 1)
layer tap = gds(6, 0)
layer ntap = tap and nwell
layer nwell_tie = tap and nwell
layer psd = (diff not poly) and nwell
layer pgate = poly and diff and nwell
connect conductors [psd, ntap, nwell, poly, met1]
connect touch_within_layer
connect via cont [psd, met1]
connect via cont [ntap, met1]
connect via nwell_tie [ntap, nwell]
connect label text names met1
device mos pgate model "pfet" terminals [poly, psd, psd, nwell]
rule LU.share well_sharing(; models: ["pfet"], resistors: false)
```

```sh
gpurify erc well_share.gds --deck share.deck
```

**Example violation.**

```text
rules:
  LU.share: ran, examined 2 shapes, found 1 violations
violations: 1
  LU.share error layer pgate at (10400 nm, 5000 nm) measured 0 against limit 1 on shape 1
...
```

Both PMOS share an n-well tied to VDD. The first has its source on VDD and passes. The second, at
x = 10.4 µm, has its source on VDD2 and no chain of channels back to VDD, so it measures 0
connections against 1.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `models` | models | The transistor models that sit in a shared well. Each `device mos` row needs a bulk terminal. |
| `resistors` | `true` or `false` | Whether one resistor from a channel end to the bulk net counts as a connection. |

**Status and limits.** Implemented. Which models sit in a well, and whether a resistor counts, are
the deck's to say. Calibre PERC's own "PMOS/NMOS devices sharing the same well" check is described
only in public summaries; GPurify follows the patent.

**Sources.** [US patent 5,638,286](https://patents.google.com/patent/US5638286A);
[Hogan and Medhat (Siemens), "Circuit Reliability Verification For Automotive Electronics", 2021](https://semiengineering.com/circuit-reliability-verification-for-automotive-electronics/).

## Mapping onto the ESDA and Siemens latch-up checks

ESDA TR18.0-02 sets out what a latch-up check in an EDA flow looks at, and Siemens describes the
Calibre PERC latch-up guard-ring check publicly as roughly fourteen checks derived from it, in five
categories: the guard ring's existence, its width, its spacing, its connectivity, and victims left
unprotected in an injector's danger zone. Each row below names the check, the source, the GPurify
kinds that hold it and the catalog row that lists them, or why GPurify refuses it. A test compares
this table with the catalog, name by name.

| Check | Source | GPurify | Catalog |
|---|---|---|---|
| Distance from a diffusion to its well or substrate tap | TR18-02:3.1.1 | `max_distance_to_tap`, `missing_tie` | ERC-D1 |
| Well and substrate tie area against the channel area it serves | TR18-02:Annex A | `tie_area` | ERC-D1b |
| A guard ring round each I/O injector, closed round it (Siemens: existence) | TR18-02:3.1.2 | `guard_ring`, `esd_latchup` | ERC-D2 |
| The guard ring's least width, `guard_ring`'s `min_width` (Siemens: width) | TR18-02:3.1.2 | `guard_ring` | ERC-D2 |
| The guard ring's greatest space to the injector, `guard_ring`'s `max_space` (Siemens: spacing) | TR18-02:3.1.2 | `guard_ring` | ERC-D2 |
| The guard ring or well tied to the right rail (Siemens: connectivity) | Siemens | `guard_ring_bias`, `well_bias` | ERC-D3 |
| The guard ring's resistance and current under injection | TR18-02:2.3 | `p2p_resistance`, `em_current_density`, `esd_path` | ERC-D4 |
| A victim in an injector's reach held to a tighter tap distance, or by the substrate model (Siemens: unprotected victims) | TR18-02:2.2.3 | `latchup_victim`, `latchup_margin` | ERC-D5 |
| Isolated pockets at different voltages apart or double-ringed | TR18-02:3.3 | `pocket_spacing`, `guard_ring`, `guard_ring_bias` | ERC-D6 |
| The resistance of the ESD discharge path between pins | TR18-02:Fig21 | `p2p_resistance`, `esd_path`, `esd_pin_pair` | ERC-C6 |
| Each of the fourteen Siemens checks by its own name and limit | Siemens | refused: the public description names the five categories, not the fourteen checks or their limits; each category is held by its row above, and a check that differs from its category cannot be mapped without the vendor's documentation | — |

## Foundry latch-up rules

Every latch-up rule of the two foundry decks with an open KLayout deck to compare against, and the
shipped deck's rule for it. `Foundry deck` is the rule the foundry's KLayout deck reports, `—` when
it has none (the GF180MCU KLayout deck carries no electrical rule). A test compares this table with
the cross-check ledgers (`tests/xcheck/gf180mcu.tsv`, `tests/xcheck/ihp_sg13g2.tsv`) and the
shipped decks, name by name.

| PDK | Foundry rule | Foundry deck | GPurify rules | Kinds | Notes |
|---|---|---|---|---|---|
| gf180mcu | LU.9_10 | — | LU.9_10 | `supply_short` | N-tap and P-tap on one net. |
| gf180mcu | MDN.17 | MDN.17 | MDN.17, MDN.17.pcomp | `guard_ring`, `forbidden` | The LDNMOS in a PCOMP ring's hole, and an LDNMOS region holding no PCOMP ([ERC-D6](#erc-d6-double-guard-ring-round-high-voltage-devices)). |
| gf180mcu | MDP.17a | MDP.17a | MDP.17a | `guard_ring` | The LDPMOS in an NCOMP ring in DNWELL when an outside NCOMP is within 40 µm. |
| gf180mcu | MDP.17c | MDP.17c | MDP.17c | `forbidden` | A DNWELL ring holding no NCOMP tap. |
| gf180mcu | LU.1 | — | LU.1 | `conditional_tie` | Tap distance set by the neighbouring well's space ([ERC-D1a](#erc-d1a-tap-distance-set-by-the-space-to-a-neighbouring-well)). |
| gf180mcu | LU.2 | — | LU.2 | `conditional_tie` | As LU.1. |
| gf180mcu | LU.3 | — | LU.3 | `conditional_tie` | As LU.1. |
| gf180mcu | LU.4 | — | LU.4 | `conditional_tie` | As LU.1. |
| gf180mcu | LU.1_MV | — | LU.1_MV | `missing_tie` | Medium-voltage tap distance. |
| gf180mcu | LU.2_MV | — | LU.2_MV | `missing_tie` | Medium-voltage tap distance. |
| gf180mcu | LU.5 | — | LU.5 | `guard_ring` | The native device's ring ([ERC-D7](#erc-d7-native-device-guard-ring)). |
| gf180mcu | IO.1 | — | IO.1 | `guard_ring` | The ring round an N+ pad diffusion ([ERC-D2](#erc-d2-guard-ring-round-a-pad-diffusion)). |
| gf180mcu | IO.1b | — | IO.1b | `latchup_victim` | The victim near an N+ pad diffusion ([ERC-D5](#erc-d5-voltage-aware-aggressor-and-victim)). |
| gf180mcu | IO.2 | — | IO.2 | `guard_ring` | The ring's width. |
| gf180mcu | IO.3 | — | IO.3 | `guard_ring` | The ring round a P+ pad diffusion. |
| gf180mcu | IO.3b | — | IO.3b | `latchup_victim` | The victim near a P+ pad diffusion. |
| gf180mcu | IO.4 | — | IO.4 | `guard_ring` | The ring's width. |
| ihp_sg13g2 | LU.a | LU.a | LU.a | `missing_tie` | Tap distance in an n-well. |
| ihp_sg13g2 | LU.b | LU.b | LU.b | `missing_tie` | Tap distance in the substrate. |
| ihp_sg13g2 | LU.c | LU.c | LU.c | `forbidden` | The Cont of the diffusion and its abutted tie, grown 6 µm within the two (steps of 210 nm, each cut back to them), must cover the tie; IHP's deck grows 29 steps, to 6.09 µm. A tie no Cont reaches is reported too; IHP's deck is silent there. |
| ihp_sg13g2 | LU.c1 | LU.c1 | LU.c1 | `forbidden` | As LU.c, for a substrate tie. |
| ihp_sg13g2 | LU.d | LU.d | LU.d, LU.d.cont, LU.d.bent | `enclosure`, `forbidden`, `forbidden` | Contact enclosure by a lone n-well tie; `.cont` is a tie with no Cont, which ties nothing though LU.a counts it (IHP's deck is silent there); `.bent` is a tie with a bend, by LU.c's growth. |
| ihp_sg13g2 | LU.d1 | LU.d1 | LU.d1, LU.d1.cont, LU.d1.bent | `enclosure`, `forbidden`, `forbidden` | As LU.d, for a substrate tie. |
