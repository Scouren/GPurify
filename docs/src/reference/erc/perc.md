# Programmable electrical checks

Programmable electrical checks look at the extracted transistor netlist for circuit patterns that
fail in silicon although every net is connected: leakage in a power state, mismatched analog
devices, long paths to a rail and heavy loads. You state the patterns in the deck and, where they
depend on the chip, in the [design intent](../design-intent.md) file.

## Power-state leakage

### ERC-H1: Static leakage from a floating gate in power-down

**What it catches.** A powered transistor whose gate floats in one of your power states. A
switched-off block leaves its outputs at no defined voltage, and the gates they drive in an
always-on block sit somewhere between the rails. Both transistors of such a stage then conduct a
little, and the chip leaks static current for as long as the state lasts.

**How GPurify measures it.** GPurify propagates the supply voltages through the layout once with
every supply on, then once for each power state in the intent file, with that state's supplies
off and its held inputs at their voltage. See
[how a voltage reaches a net](voltage.md#erc-f1-static-voltage-propagation). A transistor is
examined when some supply reaches its gate with every supply on. It is flagged when, in a power
state, no supply reaches its gate while a power supply still reaches its source or drain. The
measured value is the number of states in which that happens, against 0, at the transistor's
gate.

![A switched inverter off in sleep leaves net Y floating; both transistors of the always-on inverter it drives are flagged](../../diagrams/erc-h1.svg)

**In the deck.**

```text
rule <id> missing_isolation(; isolation: none)
```

```text
grid 5nm
layer nwell = gds(1, 0)
layer diff = gds(2, 0)
layer poly = gds(3, 0)
layer cont = gds(4, 0)
layer met1 = gds(5, 0)
layer text = gds(5, 1)
layer sd = diff not poly
layer ngate = (poly and diff) not nwell
layer pgate = poly and diff and nwell
connect conductors [sd, poly, met1]
connect touch_within_layer
connect via cont [sd, met1]
connect via cont [poly, met1]
connect label text names met1
device mos ngate model "nfet" terminals [poly, sd, sd]
device mos pgate model "pfet" terminals [poly, sd, sd]
rule leak.hiz missing_isolation(; isolation: none)
```

The layout holds two inverters. The first runs from the switched supplies `VDD_SW` and `VSS_SW`
and drives net `Y`. The second runs from the always-on `VDD` and `VSS`, with `Y` as its input. The
intent file declares the four supplies and a `sleep` state that turns off the switched pair:

```json
{
  "domains": { "aon": { "voltage_mv": 1800 }, "sw": { "voltage_mv": 1800 } },
  "supplies": [
    { "net": "VDD", "domain": "aon", "role": "power" },
    { "net": "VSS", "domain": "aon", "role": "ground" },
    { "net": "VDD_SW", "domain": "sw", "role": "power" },
    { "net": "VSS_SW", "domain": "sw", "role": "ground" }
  ],
  "states": [
    { "name": "sleep", "off": ["VDD_SW", "VSS_SW"] }
  ]
}
```

```sh
gpurify erc sleep.gds --deck leakage.deck --intent sleep.json
```

**Example violation.**

```text
rules:
  leak.hiz: ran, examined 2 shapes, found 2 violations
violations: 2
  leak.hiz error layer ngate at (6400 nm, 1000 nm) measured 1 against limit 0 on shape 44
  leak.hiz error layer pgate at (6400 nm, 4000 nm) measured 1 against limit 0 on shape 46
...
```

In `sleep`, `Y` floats, so both transistors of the always-on inverter at x = 6.4 µm are flagged
in 1 state against a limit of 0. The n-channel transistor counts because the p-channel one still
powers the shared output. The switched inverter's own transistors are not examined: no supply
reaches their input `A`.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `isolation` | model list or `none` | Models of isolation cells, which hold a floating input by design and are not flagged. |

**Status and limits.** Implemented. Only the power states the intent file declares are examined,
never every combination of inputs. The leakage is found, not quantified: no current is computed.
Without `--intent`, or with an intent file that declares no power states, the rule is skipped. The
same check with a list of isolation models is
[missing isolation at a switchable domain's outputs](voltage.md#erc-f7-missing-isolation-at-switchable-domain-outputs).

**Sources.** Siemens Calibre Insight Analyzer, public product material (high-impedance nodes in
power-down states); IEEE 1801 (UPF) power states.

## Analog constraints

### ERC-H2: Analog matching constraints

**What it catches.** Transistors meant to match, such as a differential pair or a current mirror,
that are drawn differently: units of another model, width or length, channels running at right
angles or carrying current opposite ways, two devices whose centroids do not coincide, an edge
unit without a dummy beside it, units with different neighbours or well distances, units off the
group's axis or out of its rows, or a pair whose predicted mismatch is too large. Matched devices
only cancel process gradients and mismatch when their units are identical, parallel, see the same
surroundings and are arranged round a common centre. A pair that fails any of these drifts in
offset with the gradient across it.

**How GPurify measures it.** You mark each matched group with a polygon on a marker layer. A
group's units are the transistors whose gate centre lies inside the polygon. Units with the same
model and the same gate, channel and bulk nets form one device. GPurify compares every unit with
the group's first unit:

- a different model, measured 1 against 0;
- a different width or length, measured as the difference against 0;
- a channel at right angles to the first unit's, measured 1 against 0.

It then takes each device's centroid, its units' gate centres weighted by area. A device whose
centroid lies further than `tolerance` from the first device's on either axis is flagged,
measured as the larger offset, rounded up.

The other kinds read the same groups, one rule each:

- `matching_current` reads each unit's current direction from where its channel ends lie, just
  outside each gate edge, not from extraction order. Current runs from the end more of the
  group's channel ends share (a common source; a tie goes to the lower net) to the other. The
  group's direction is the most common one. A device with units running the other way is flagged
  at its first such unit, measured as their count against 0. With `balanced: true`, a device with
  equally many units each way passes, and otherwise the difference is measured. A unit whose
  gate is square, or whose two sides no layer tells apart, refuses the rule.
- `matching_dummies` looks along each unit's channel, both ways. A side is closed when another
  unit's gate lies within `within` there, overlapping it across the channel. An open side needs a
  dummy at that distance: a transistor of the same model that is no unit, with its gate on a
  supply the intent file declares or on a net labelled with one of `ties`. A missing dummy is
  measured 0 against 1. With no `ties` and no intent file the rule is skipped.
- `matching_surroundings` compares the shapes on the listed layers within `window` of each unit's
  gate with the first unit's, in each unit's own frame. With `mirror: true` a mirror image across
  either axis of the gate may match instead. The comparison is exact. The finding sits at the
  corner of the first differing cell, on that cell's layer, measured as the differing area
  against 0. List the active layer to compare the shallow-trench context. A shape with an edge
  off the axes in a window refuses the rule.
- `matching_well` measures each unit's well distance as the LDE extraction does (BSIM4's `SC`,
  the nearest of the four distances from the gate's edges out to a well edge, capped at `max`).
  A unit further than the group's nearest by more than `tolerance` is flagged, measured as the
  excess. A unit the measurement cannot read refuses the rule.
- `matching_symmetry` reflects each unit's gate centre about an axis through the centre of the
  group polygon's box: `vertical` reflects x, `horizontal` reflects y, `point` both. An image
  further than `tolerance` on either axis from every unit of the same model is flagged, measured
  as that offset.
- `matching_alignment` flags a unit that shares no row (gate centre y) and no column (x) with
  another unit within `tolerance`, measured as the smallest offset that would align it.
- `matching_cluster` flags a unit whose gate centre lies further than `radius` from the group's
  area-weighted centroid, measured as that distance, rounded up.
- `matching_mismatch` computes Pelgrom's predicted σ for each pair of a group's devices from the
  deck's `matching` statement for their model: σ(ΔV_T)² = A_VT²/2 · (1/(WL)₁ + 1/(WL)₂) +
  (S_VT·D)², and σ(Δβ/β) = A_β · √((1/(WL)₁ + 1/(WL)₂)/2). Each device's WL is its units' drawn
  gate areas summed, and D is the distance between the two devices' centroids. A `single`
  statement's area coefficients count √2 times. A pair over `max_sigma_vt` is flagged in mV, one
  over `max_sigma_beta` as a fraction. If the deck gives the model no statement, or not the
  coefficient a limit needs, the rule is skipped.

![Fingers A A B B in one diffusion: the centroids of A and B lie 4.65 µm apart, and the last finger is 0.3 µm long instead of 0.2 µm](../../diagrams/erc-h2.svg)

**In the deck.**

```text
rule <id> matching(<group layer>; tolerance: <length>)
rule <id> matching_current(<group layer>; balanced: <bool>)
rule <id> matching_dummies(<group layer>; within: <length>[, ties: [<net>, ..]])
rule <id> matching_surroundings(<group layer>, <layer>, ..; window: <length>, mirror: <bool>)
rule <id> matching_well(<group layer>, <active layer>, <well layer>; tolerance: <length>, max: <length>)
rule <id> matching_symmetry(<group layer>; axis: vertical|horizontal|point, tolerance: <length>)
rule <id> matching_alignment(<group layer>; tolerance: <length>)
rule <id> matching_cluster(<group layer>; radius: <length>)
rule <id> matching_mismatch(<group layer>; [max_sigma_vt: <voltage>][, max_sigma_beta: <fraction>])
matching "<model>" pair|single avt <mV.um> abeta <%.um> svt <uV/um>
```

```text
grid 5nm
layer nwell = gds(1, 0)
layer diff = gds(2, 0)
layer poly = gds(3, 0)
layer cont = gds(4, 0)
layer met1 = gds(5, 0)
layer text = gds(5, 1)
layer group = gds(16, 0)
layer sd = diff not poly
layer ngate = (poly and diff) not nwell
layer pgate = poly and diff and nwell
connect conductors [sd, poly, met1]
connect touch_within_layer
connect via cont [sd, met1]
connect via cont [poly, met1]
connect label text names met1
device mos ngate model "nfet" terminals [poly, sd, sd]
device mos pgate model "pfet" terminals [poly, sd, sd]
rule mp.cc matching(group; tolerance: 100nm)
```

The layout is a differential pair in one diffusion, four fingers in the order A A B B. The A
fingers share drain `DA`, the B fingers drain `DB`, and all four share source `S`. The last B
finger is drawn 0.3 µm long, the others 0.2 µm. No intent file is needed.

```sh
gpurify erc pair.gds --deck matching.deck
```

**Example violation.**

```text
rules:
  mp.cc: ran, examined 4 shapes, found 2 violations
violations: 2
  mp.cc error layer ngate at (5400 nm, 2000 nm) measured 4650 nm against limit 100 nm on shape 40
  mp.cc error layer ngate at (7600 nm, 2000 nm) measured 100 nm against limit 0 nm on shape 41
...
```

The B device's centroid lies 4650 nm from the A device's, against a 100 nm tolerance. The finger at x = 7.6 µm is 100 nm longer than the first unit. The
count after `examined` is the number of units in groups.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `tolerance` | length | `matching`: how far, on either axis, a device's centroid may lie from the first device's. `matching_well`: how much further from the well than the group's nearest a unit may be. `matching_symmetry`, `matching_alignment`: how far a unit may lie from its image, row or column. |
| `balanced` | true or false | `matching_current`: whether a device with equally many units each way passes. |
| `within` | length | `matching_dummies`: the largest gap between a unit's gate and the next unit's or the dummy's. |
| `ties` | net names | `matching_dummies`: nets a dummy's gate may sit on, besides the intent file's supplies. Optional. |
| `window` | length | `matching_surroundings`: how far beyond the gate the compared shapes reach. |
| `mirror` | true or false | `matching_surroundings`: whether a mirror image of the first unit's surroundings also matches. |
| `max` | length | `matching_well`: the cap on a well distance (BSIM4's `SCREF` too). |
| `axis` | `vertical`, `horizontal` or `point` | `matching_symmetry`: the axis through the group polygon's centre. |
| `radius` | length | `matching_cluster`: how far from the group's centroid a unit may lie. |
| `max_sigma_vt` | voltage | `matching_mismatch`: the largest σ(ΔV_T) a pair may have. |
| `max_sigma_beta` | fraction | `matching_mismatch`: the largest σ(Δβ/β) a pair may have. A row gives this, `max_sigma_vt`, or both. |

The GF180MCU matching guidelines map to these kinds as follows. A rule refused here has no kind,
and a deck cannot check it.

| Rule | GPurify | Notes |
|---|---|---|
| MP.1 | `matching` | Units of one model. |
| MP.2 | `matching` | MP.2a: units of one width and length. Any other MP.2 sub-rule is refused, since its text is not available here. |
| MP.3 | Refused | The rule text is not available to this project (neither the tree nor the pinned gf180mcu sources carry it), so no kind is mapped to it. |
| MP.4 | `matching_dummies` | Dummies beside the edge units. |
| MP.5 | `matching_surroundings` | Identical surroundings. |
| MP.6 | Refused | The rule text is not available to this project, so no kind is mapped to it. |
| MP.7 | `matching`, `matching_current` | Parallel channels, and current in the same direction. |
| MP.8 | Refused | The rule text is not available to this project, so no kind is mapped to it. |
| MP.9 | Refused | The rule text is not available to this project, so no kind is mapped to it. |
| MP.10 | `matching_surroundings` | The same shallow-trench context, with the active layer listed. |
| MP.11 | Refused | The rule text is not available to this project, so no kind is mapped to it. |
| MP.12 | Refused | The rule text is not available to this project, so no kind is mapped to it. |
| MP.13 | Refused | The rule text is not available to this project, so no kind is mapped to it. |

**Status and limits.** Partial. Seven of the GF180MCU matching guidelines (MP.3, MP.6, MP.8,
MP.9, MP.11 to MP.13, and any MP.2 sub-rule but MP.2a) are refused by name, since their text is
not available here (table above). Only MOS transistors are grouped, and only `matching_mismatch`
reads the `matching` statements (its resistor `ar` and bipolar `ka` coefficients are read by no
check). `matching_dummies` looks only along each unit's channel, and a dummy must lie outside the
group polygon, since every transistor inside it is a unit. `matching_symmetry` pairs a unit's image with
any unit of its model, not only of its device, so A B A B of one model passes it (`matching`'s
centroid check catches that). The axis runs through the centre of the group polygon's box, so
draw the polygon symmetric about the axis you intend. `matching_surroundings` compares each unit
with the group's first unit only, and refuses a window holding an edge off the axes.

**Sources.** GlobalFoundries GF180MCU design manual section 10.6.2, matching rules MP.1, MP.2a,
MP.4, MP.5, MP.7 and MP.10; M. J. M. Pelgrom, A. C. J. Duinmaijer and A. P. G. Welbers, "Matching
properties of MOS transistors", IEEE Journal of Solid-State Circuits 24(5), 1989; BSIM4 well
proximity effect model (`SCA`, `SCREF`); M. Karmokar et al., "Common-Centroid Layout for Active and Passive Devices: A Review and the
Road Ahead", ASP-DAC 2022; Sarhan and Arriordaz (Siemens), "Automated Analog Design Constraint
Checking", Semiconductor Engineering, 2019; US patent 10,216,888 (Cadence, constraint
validation).

## Netlist paths and loads

### ERC-H3: Netlist path checks

**What it catches.** A transistor gate that reaches ground (or power) only through a long chain of
devices, or not at all, and nets whose types and connections break a rule you write. A gate far
from its rail charges slowly and floats under leakage. Net types let you write checks such as "no
pad net may reach a transistor gate", the class of rule Calibre PERC programs.

**How GPurify measures it.** By default a path is the set of nets joined through MOS source and
drain pins and resistor pins; gates, bulks, capacitors and diodes do not join it. A row that writes
`through` names the device kinds that join a path instead: `mos` (source and drain), `bjt`
(emitter and collector), and `resistor`, `capacitor`, `diode` and `inductor` (their two pins). A
capacitor listed is a short; unlisted, an open. `pin_models` with `pin_pairs` add pins a model's
devices join whatever their kind, two terminal positions per model in its `device` statement's
order, so a subcircuit or a device declared conductive joins a path too. With `min_width`, a
device whose `w` is below the value joins nothing, so every device on a path has at least that
width. A device with no `w` joins nothing under `min_width`: GPurify measures `w` on MOS and
resistors only. These options are the same on `supply_path`
([ERC-G9](classic.md#erc-g9-nets-with-no-path-to-power-or-ground)).

`gate_path` counts, for each net with a MOS gate on it, the fewest devices a path passes from the
nearest declared ground (with `ground: true`) or power supply (with `ground: false`). A gate net
above `max_devices` is flagged, measured as that count. A gate net with no path at all is flagged,
measured 0 against 1. A supply does not end a path.

`net_type` reads the net types you declare in the intent file. A type picks nets by label, with
`?` matching any run of characters, or by the pins of a model's devices. A type set is any of its
member types. The rule flags a net whose own types meet `net` and whose path's types meet `path`.
A path stops at a net that meets `break`; the break net's types count toward the path, less those
in `exclude`. A finding measures 1 against 0, at the net's lowest shape.

![An inverter whose input A reaches VSS through two series transistors; A is flagged at 2 devices, and gate nets B and C have no path](../../diagrams/erc-h3.svg)

**In the deck.**

```text
rule <id> gate_path(; ground: true | false, max_devices: <count>)
rule <id> net_type(; net: <types> | none, path: <types> | none, break: <types> | none, exclude: <types> | none)
```

To choose the devices a path crosses, either rule adds four arguments:

```text
rule <id> gate_path(; ground: true | false, max_devices: <count>, through: ["mos", "resistor", "diode", ..], min_width: <length> | none, pin_models: ["model", ..] | none, pin_pairs: [<position>, <position>, ..] | none)
```

A list of types is written in quotes, `["pad", "gate"]`. Names after a `"!"` must be absent:
`["pad", "!", "esd"]` needs `pad` and not `esd`. `none` is always met.

```text
grid 5nm
layer nwell = gds(1, 0)
layer diff = gds(2, 0)
layer poly = gds(3, 0)
layer cont = gds(4, 0)
layer met1 = gds(5, 0)
layer text = gds(5, 1)
layer sd = diff not poly
layer ngate = (poly and diff) not nwell
layer pgate = poly and diff and nwell
connect conductors [sd, poly, met1]
connect touch_within_layer
connect via cont [sd, met1]
connect via cont [poly, met1]
connect label text names met1
device mos ngate model "nfet" terminals [poly, sd, sd]
device mos pgate model "pfet" terminals [poly, sd, sd]
rule gp.1 gate_path(; ground: true, max_devices: 1)
```

The layout is an inverter whose input `A` is pulled to `VSS` through two n-channel transistors in
series, with gates `B` and `C`. The intent file declares the supplies:

```json
{
  "domains": { "core": { "voltage_mv": 1800 } },
  "supplies": [
    { "net": "VDD", "domain": "core", "role": "power" },
    { "net": "VSS", "domain": "core", "role": "ground" }
  ]
}
```

```sh
gpurify erc stack.gds --deck gate_path.deck --intent intent.json
```

For `net_type`, the same deck ends instead with this rule, and the layout is one inverter whose
input is labelled `PAD_IN` and output `PAD_OUT`:

```text
rule pad.gate net_type(; net: ["pad"], path: ["gate"], break: none, exclude: none)
```

The intent file adds two net types: `pad`, every net labelled `PAD` and anything after, and
`gate`, every net on a gate pin of an `nfet` or `pfet`.

```json
{
  "domains": { "core": { "voltage_mv": 1800 } },
  "supplies": [
    { "net": "VDD", "domain": "core", "role": "power" },
    { "net": "VSS", "domain": "core", "role": "ground" }
  ],
  "net_types": [
    { "type": "pad", "nets": ["PAD?"] },
    { "type": "gate", "models": ["nfet", "pfet"], "pins": ["g"] }
  ]
}
```

```sh
gpurify erc pad.gds --deck net_type.deck --intent types.json
```

**Example violation.**

```text
rules:
  gp.1: ran, examined 3 shapes, found 3 violations
violations: 3
  gp.1 error layer met1 at (1200 nm, 4900 nm) measured 2 against limit 1 on shape 15
  gp.1 error layer met1 at (1200 nm, 8650 nm) measured 0 against limit 1 on shape 16
  gp.1 error layer met1 at (3200 nm, 8650 nm) measured 0 against limit 1 on shape 17
...
```

`A` reaches `VSS` through 2 devices against a limit of 1. `B` and `C`, the stack's gates, have no
path at all and measure 0 against 1. The count after `examined` is the number of gate nets.

```text
rules:
  pad.gate: ran, examined 4 shapes, found 1 violations
violations: 1
  pad.gate error layer met1 at (1200 nm, 4900 nm) measured 1 against limit 0 on shape 10
...
```

`PAD_IN` is a pad net with a gate on its path: it drives the inverter's gates directly. `PAD_OUT`
is a pad net too, but its path through the inverter's channels to the supplies holds no gate net.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `ground` | `true` or `false` | `gate_path`: count devices to a declared ground (`true`) or power supply (`false`). |
| `max_devices` | count | `gate_path`: the most devices a gate's shortest path may pass. |
| `net` | types or `none` | `net_type`: what the flagged net's own types must meet. |
| `path` | types or `none` | `net_type`: what the types on the net's path must meet. |
| `break` | types or `none` | `net_type`: a net meeting this ends a path. |
| `exclude` | types or `none` | `net_type`: types of a break net that do not count toward the path. |
| `through` | device kinds in quotes | The kinds whose devices join a path: `mos`, `bjt`, `resistor`, `capacitor`, `diode`, `inductor`. Left out, MOS and resistors. |
| `min_width` | length or `none` | A device narrower than this, or with no `w`, joins no path. |
| `pin_models` | models or `none` | Models whose devices join the pins `pin_pairs` names. |
| `pin_pairs` | counts or `none` | Two terminal positions (from 0, the `device` statement's order) per `pin_models` entry. |

In the intent file, a `net_types` entry gives a `type` and either `nets`, a list of label patterns,
or `models` with `pins`. A pattern may be `lvsPower` or `lvsGround`, the declared power or ground
supplies, or `lvsOutline`, every labelled net. Pins are `g`, `s`, `d` and `b` for a transistor,
`c`, `b` and `e` for a bipolar transistor, and `pos` and `neg` for two-pin devices; no pins means
every pin. Source and drain follow extraction order, so list both `s` and `d`. A `models` list
that starts with `"!"` means every model but those. A `type_sets` entry gives a `set` and its
member `types`. At most 64 types and sets may be declared together.

**Status and limits.** Partial. Paths run through the device kinds and model pin pairs a row lists,
and `min_width` is the one device property constraint on a path (a width; no other property is
read). Per-cell types and checks, and checks on a device's pins against net types
(`-pinNetType`), are not modelled. Both
rules are skipped without `--intent`; `gate_path` is skipped when the intent declares no supply,
and `net_type` when it declares no net type.

**Sources.** US patent application 2010/0306720 A1 (Mentor Graphics, programmable electrical rule
checking), paragraphs 0029, 0198 to 0263 and 0450 to 0462; US patent 9,262,574 (Siemens,
voltage-related analysis of layout data); US patent 6,367,062 (Hewlett-Packard), on series pass
transistors.

### ERC-H4: Fanout limits

**What it catches.** A net that drives more transistor gates than your limit. A heavily loaded net
switches slowly and with poor slopes, which costs timing margin and raises short-circuit power in
every stage it drives.

**How GPurify measures it.** GPurify weighs the MOS gates on each net one of three ways and flags
a net above the row's limit. With `max`, it counts the gate terminals. With `max_area`, it sums
each gate's width times its length (`w` times `l`); the row is refused when a gate has no `w` or
`l`, as a finned transistor has no `w`. With `max_load`, it sums a weight per gate: the weight
`weights` gives the gate's model in `weight_models`, or 1 for a model not listed. The finding sits
at the net's lowest shape and measures the count, the area or the load.

![Net A feeds three inverters, six gates in all, against a maximum of 4](../../diagrams/erc-h4.svg)

**In the deck.**

```text
rule <id> fanout(; max: <count>)
rule <id> fanout(; max_area: <area>)
rule <id> fanout(; max_load: <number>, weight_models: ["model", ..] | none, weights: [<number>, ..] | none)
```

```text
grid 5nm
layer nwell = gds(1, 0)
layer diff = gds(2, 0)
layer poly = gds(3, 0)
layer cont = gds(4, 0)
layer met1 = gds(5, 0)
layer text = gds(5, 1)
layer sd = diff not poly
layer ngate = (poly and diff) not nwell
layer pgate = poly and diff and nwell
connect conductors [sd, poly, met1]
connect touch_within_layer
connect via cont [sd, met1]
connect via cont [poly, met1]
connect label text names met1
device mos ngate model "nfet" terminals [poly, sd, sd]
device mos pgate model "pfet" terminals [poly, sd, sd]
rule fo.4 fanout(; max: 4)
```

The layout holds three inverters whose inputs are joined on net `A`. No intent file is needed.

```sh
gpurify erc fanout.gds --deck fanout.deck
```

**Example violation.**

```text
rules:
  fo.4: ran, examined 1 shapes, found 1 violations
violations: 1
  fo.4 error layer met1 at (1200 nm, 4900 nm) measured 6 against limit 4 on shape 22
...
```

Net `A`, reported at its first input pad, drives 6 gates against a maximum of 4. The count after
`examined` is the number of nets with a gate on them.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `max` | count, at least 1 | The most MOS gates a net may drive. |
| `max_area` | area, above 0 | The most summed gate area (`w` times `l`) a net may drive. |
| `max_load` | number, above 0 | The most summed per-model gate weight a net may drive. |
| `weight_models` | models or `none` | The models `weights` weighs; any other model weighs 1. |
| `weights` | numbers, 0 or more, or `none` | One weight per `weight_models` entry. |

**Status and limits.** Implemented. The load is a count of gates, their summed gate area, or a
per-model weight table the deck states. Wire capacitance and the driver's strength are not weighed:
they are timing questions, outside a netlist rule.

**Sources.** Synopsys IC Validator (public product material); GlobalFoundries GF180MCU design
manual section 14.1.4.1.

## Simulated checks

### ERC-H5: Simulated dynamic checks

**What it catches.** Three faults that the static checks can only flag as possible, because
deciding them takes a circuit simulation. A supply that sources more DC current than your limit
in one of your power states, for example through a resistive path into a switched-off domain. A
floating gate whose voltage drifts too far from where it started within a given time, under the
leakage you state. A transistor whose gate or drain voltage at the DC operating point is past the
limit for its model.

**How GPurify measures it.** For each row and each supply state (every supply on, then each power
state in the intent file), GPurify writes one SPICE deck and runs it in batch with `ngspice`, found
on `PATH`. The deck holds every recognised device's card, with the nets as nodes and ideal
interconnect, plus the model files you give with `--sim-models`. Each supply that is on in the
state is a DC source at its voltage (0 V for a ground). Each supply the state turns off, and each
net it holds, is a source at its stated voltage. The row's `shunt` resistance runs from every node
to ground and stands for leakage (`.option rshunt`). The deck prints one value per check, which
GPurify reads back.

- `sim_dc_path` runs an operating point and reads the current from each supply that is on above
  0 V. A finding sits at the supply's net and measures the current, against `max_current`.
- `sim_floating_gate` finds every floating gate net: a net that is not a supply, is not held by
  the state, holds a MOS gate, and touches nothing else but gates and capacitor plates. Each such
  net starts at `start`, the transient runs for `time`, and the finding measures the net's drift
  from `start`, against `max_drift`.
- `sim_operating` runs an operating point and reads each transistor of a listed model. A
  recogniser cannot tell source from drain, so the gate voltage is the larger of the gate's
  voltages to its two ends, against `max_vgs`. The drain-to-source voltage is read against
  `max_vds`. A finding sits at the transistor's marker.

A finding in a declared power state carries the state's name as a property, with the measured
value.

**In the deck.**

```text
rule <id> sim_dc_path(; max_current: <current>, shunt: <resistance>)
rule <id> sim_floating_gate(; start: <voltage>, time: <duration>, max_drift: <voltage>, shunt: <resistance>)
rule <id> sim_operating(; models: ["model", ..], max_vgs: <voltage> | none, max_vds: <voltage> | none, shunt: <resistance>)
```

```text
grid 1nm
layer met1 = gds(1, 0)
layer met2 = gds(4, 0)
layer via1 = gds(5, 0)
layer m2txt = gds(4, 1)
layer mkr = gds(10, 0)
connect conductors [met1, met2]
connect touch_within_layer
connect via via1 [met1, met2]
connect label m2txt names met2
device resistor mkr model "rs" terminals [met1, met1]
rule dc sim_dc_path(; max_current: 2mA, shunt: 1Tohm)
```

The layout holds two 1 kΩ resistors from `VDD`: one to `VSS` and one to `VDD2`. The model file
`models.sp` gives `rs` its sheet resistance, `.model rs r rsh=1000`, and each body is one square.
The intent file declares both supplies at 1.8 V and a `sleep` state that turns `VDD2` off:

```json
{
  "domains": { "a": { "voltage_mv": 1800 } },
  "supplies": [
    { "net": "VDD", "domain": "a", "role": "power" },
    { "net": "VDD2", "domain": "a", "role": "power" },
    { "net": "VSS", "domain": "a", "role": "ground" }
  ],
  "states": [{ "name": "sleep", "off": ["VDD2"] }]
}
```

```sh
gpurify erc sleep.gds --deck sim.deck --intent sleep.json --sim-models models.sp
```

**Example violation.**

```text
rules:
  dc: ran, examined 3 shapes, found 1 violations
violations: 1
  dc error layer met1 at (0 nm, 0 nm) measured 3600.0000018 uA against limit 2000 uA on shape 0
...
```

With every supply on, `VDD` sources 1.8 V over 1 kΩ, 1800 µA, within the limit. In `sleep`, `VDD2`
sits at 0 V and `VDD` also feeds it, so it sources 3600 µA; the finding sits at `VDD`'s lowest
shape and carries the property `sleep`. The last digits are the shunt's 1.8 pA. The count after
`examined` is the number of readings: `VDD` and `VDD2` with every supply on, `VDD` in `sleep`.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `max_current` | current, above 0 | The most DC current a supply may source (`sim_dc_path`). |
| `start` | voltage | The voltage a floating gate starts at (`sim_floating_gate`). |
| `time` | duration, above 0 | How long the transient runs (`sim_floating_gate`). |
| `max_drift` | voltage, above 0 | The most a floating gate may drift from `start` (`sim_floating_gate`). |
| `models` | model list | The MOS models whose operating point is read (`sim_operating`). |
| `max_vgs` | voltage or `none` | The most voltage from the gate to either end (`sim_operating`). |
| `max_vds` | voltage or `none` | The most drain-to-source voltage (`sim_operating`). At least one of the two is stated. |
| `shunt` | resistance, above 0 | The leakage from every node to ground. |

**Status and limits.** Partial. The interconnect is ideal: no extracted resistance or capacitance
enters a bench, only the devices. A resistor or capacitor card carries only its `w` and `l`, as
ngspice's own `R` and `C` take them, so a capacitor is sized only with `measure plate` on its
`device` statement. Leakage is one resistance per row from every node to ground; any
junction or gate leakage beyond that comes from the model files. There are no process corners, no
transient stimuli other than a floating gate's start voltage, and no input combinations beyond the
declared power states. Without a simulator, or with `ngspice` missing from `PATH`, each simulated
rule is refused, and its line under `rules:` says why, for example
`dc: refused (ngspice is not on PATH)`, as does its JSON run object's `why`. Every other ERC rule
still runs and reports, but the run does not pass. A bench that `ngspice` fails, or whose output
lacks a value, refuses its row. Without `--intent` the rows are skipped. The CLI always runs
`ngspice`; a library caller passes the simulator in its run options.

**Sources.** Siemens Calibre PERC and Insight Analyzer, public product material (simulation-based
reliability checks); the ngspice manual (batch mode, `.option rshunt`, `meas`).

## Before layout

### ERC-H6: Netlist-only (pre-layout) ERC

**What it catches.** The connectivity faults of a circuit before anyone draws it: a gate no
device drives, a supply driving a gate, a net with no path to a supply, a well bias that leaves a
junction forward, a device that joins two supplies. Each is found in the schematic's netlist,
weeks before the layout exists.

**How GPurify measures it.** Given a reference netlist and no layout, GPurify reads the one top
subcircuit, flattened, as the design: every net, and every device card with its terminals by
role (a MOS card's drain, gate, source and bulk; a bipolar card's collector, base and emitter; a
resistor's or capacitor's two pins and an optional bulk). The top subcircuit's ports and the
netlist's global nets are the ports. The rows that read only connectivity and the intent then run
as they do on a layout: `floating_gate`, `fanout`, `multiple_drivers`, `supply_path`,
`gate_path`, `net_type`, `combinational_loop`, `tie_high_low`, `gate_oxide`, `drain_source`,
`well_bias`, and every `measure` rule over `nets` or `devices`. A finding names its net or device
instead of a shape. Every other row is `skipped` because it needs a layout, never clean, so the
run does not pass.

**In the deck.** The deck is the layout run's deck; nothing changes in it.

```sh
gpurify erc --deck d.deck --reference top.sp --intent i.json
```

With a deck holding `rule fg floating_gate(; labels_are_ports: true)` and
`rule pin unconnected_pin(met1)`, a netlist whose net `FLOAT` reaches only a gate gives a
finding of `fg` naming `net FLOAT` and `pin` skipped, as its run object in the JSON report says:
`"outcome":"skipped:needs_layout"`.

**Status and limits.** Partial. The netlist must hold one top subcircuit after flattening; more
is refused by name. Card parameters are not read, so a `fanout` by gate area or load is refused.
A supply in the intent is found by its net name among the top subcircuit's nets. Geometric rows
(antenna, wells and ties, latch-up, ESD, electromigration, the electrical layout checks) do not
run. The text and JSON reports name the net or device; the marker outputs (`--rdb`, `--heatmap`)
place findings by shape and carry no name.

**Sources.** Siemens Calibre PERC, public product material (netlist-based reliability checks run
before layout); the SPICE card order of ngspice's manual.
