# Comparison checks

These checks compare the layout's extracted circuit with the reference netlist, device by device and
net by net, after both sides are reduced. Each difference is one error row under its rule id, and the
`lvs:` line at the end of the report gives the verdict and lists the differences. Parts far from an
error are paired outward from what nothing else resembles, so the rows stay near it
([where a difference shows up](../../explanation/how-lvs-matches.md#where-a-difference-shows-up)).

## Missing and extra parts

### LVS-010: Circuit without partner

**What it catches.** A block of the reference netlist that the layout does not draw, or draws
differently. A designer places cells as subcircuit instances (`X` cards); a block left out of the
layout, or a cell swapped for another, leaves a whole group of reference devices with nothing to pair.
A chip with a missing block fails at power-up or works without a function it was specified with.

**How GPurify measures it.** GPurify flattens the reference below its top subcircuit: each `X` card is
replaced by the devices of the subcircuit it calls, all the way down. The flat reference is then
compared with the layout device by device. A missing block is a mismatch like any other, and the
report names each reference instance none of whose devices found a partner (see
[LVS-017](#lvs-017-subcircuit-instance-unpaired)).

Under `lvs hierarchical` GPurify compares cell by cell instead
([Hierarchical comparison](../deck/lvs-controls.md#hierarchical-comparison)). Each layout cell is
extracted once and paired with a reference subcircuit: the tops with each other, then by
`lvs same_cells` rows, then by name. Pairs are compared children first; a parent compares each
placement of a paired child as one device on its pins, which pins being the position of the
reference port the child's own comparison paired each pin's net with. A cell or subcircuit with no
partner, and a pair placed a different number of times on the two sides, is compared inside its
parent; `lvs flatten_small`, `lvs expand_unbalanced`, `lvs flatten_inside` and
`lvs preserve_cells` change which. A child that fails is compared by its pins in its parents: a
pin whose port the child's comparison could not pair compares as a pin of any position, so the
parents still check their own devices and wiring, and only the child's row fails. The report then lists every pair, parents first, with its verdict, how many times it is
placed in all, its device counts and its discrepancies under the reference's names in that
subcircuit. A random design whose leaf `LEAF0`, placed six times in all, draws its transistor 700 nm
wide where its subcircuit says 500 nm reports:

```text
cell pairs (layout cell = reference subcircuit, parents first):
  TOP = TOP: match, holds a failing cell compared by its pins; placed 1 time; devices 0 layout, 0 reference; 3 placements kept whole
  MID1 = MID1: match, holds a failing cell compared by its pins; placed 1 time; devices 0 layout, 0 reference; 3 placements kept whole
  MID0 = MID0: match, holds a failing cell compared by its pins; placed 2 times; devices 0 layout, 0 reference; 3 placements kept whole
  LEAF1 = LEAF1: match; placed 3 times; devices 3 layout, 3 reference; 0 placements kept whole
  LEAF0 = LEAF0: mismatch; placed 6 times; devices 1 layout, 1 reference; 0 placements kept whole
    lvs.parameter_mismatch: reference M0, w: layout 6.999999999999999e-7, reference 5.000000000000001e-7
```

The error is reported once, in the pair that holds it, not once per placement.
Its parents match, comparing each placement of `LEAF0` by its pins, and say they hold it. The
report's header reads `(compared cell by cell)`, or `(compared flat: <why>)` when the deck asks for
the hierarchical comparison and the run falls back to the flat one.

![Reference hierarchy with an inverter X1 and a resistor block X2; the layout draws only the inverter, so X2's resistor and nets P and Q have no partner](../../diagrams/lvs-010.svg)

**In the deck.** Nothing to write in the deck beyond its `device` lines. Run LVS with a reference
netlist.

**Example violation.** The layout is one inverter. The reference places that inverter as `X1` and a
resistor block as `X2`:

```text
.subckt inv A Y VDD VSS
M1 Y A VSS VSS nfet W=1u L=0.15u
M2 Y A VDD VDD pfet W=2u L=0.15u
.ends
.subckt load P Q
R1 P Q rpoly w=0.5u l=5u
.ends
.subckt top A Y P Q VDD VSS
X1 A Y VDD VSS inv
X2 P Q load
.ends
```

```sh
gpurify lvs inv.gds --deck example.deck --reference hier_load.spice
```

```text
lvs: mismatch, 3 discrepancies
...
violations: 4
  lvs.unpaired_device error: reference X2.R1 (rpoly) has no partner
  lvs.unpaired_net error: reference net P has no partner
  lvs.unpaired_net error: reference net Q has no partner
  lvs.unpaired_instance error: the one device of reference X2 (load) has no partner
```

The inverter pairs; the resistor of instance `X2` and its nets `P` and `Q` have no partner in the
layout.

**Status and limits.** Partial. The comparison is flat unless the deck states
`lvs hierarchical`. Cell by cell, it gives the flat comparison's verdict on the random hierarchies
and fixtures it is tested on. An error in one cell fails that cell's pair, and only its ancestors
are marked as holding it. A parameter error is reported once in the pair that holds it, where the
flat comparison reports it once per placement; other errors are not held to the flat
comparison's list of discrepancies, only to its verdict. Netgen's hierarchical comparison, on
the same random hierarchies, gives each cell the verdict GPurify's table does but in two cases,
each recorded with its cause: Netgen flattens a failing child into its parents, which then fail
with it, where GPurify compares the child by its pins; and a child whose open gate sits on a port
no parent wires fails in Netgen, which keeps every port, where GPurify leaves that port out, as
the flat comparison does. Many deck
statements, and inputs listed under
[Hierarchical comparison](../deck/lvs-controls.md#hierarchical-comparison), send the run back to
the flat comparison, and the report says why. Load flattens the layout and the reference for the
run's other checks, so the 2²⁸ limit below applies to such a run, unless the caller asks for LVS's
comparison alone read by cell (`Inputs.lvs_by_cell`): load then reads the layout's hierarchy and
keeps the reference as read, so a design whose flat expansion passes 2²⁸ compares. The layout
checks (floating nets, label conflicts, shorts and opens, ranges and counts) read the flat
extraction: each the deck enables is then reported as a refused rule, and the LVS stage is refused
naming them ("… need the flat extraction; read by cell"), so such a run never passes. A reference that calls itself, directly or through other subcircuits, is
refused. So is one nested more than 1024 levels deep, and one that flattens to more than 2²⁸
devices, nets and instances. Flattening takes time in proportion to what it places.

**Sources.** KLayout LVS `align` and `same_circuits`
(<https://www.klayout.de/doc/about/lvs_ref_netter.html>); Netgen `flatten`, `equate classes` and
its hierarchical comparison
(<http://opencircuitdesign.com/netgen/reference.html>).

### LVS-011: Device class only on one side

**What it catches.** A device model that one side holds and the other does not: a capacitor in the
schematic with no capacitor drawn, or a layout device of a model the schematic never uses. The circuit
then differs in a whole kind of component, which a simulation of the schematic never sees.

**How GPurify measures it.** Devices pair only with devices of the same kind and model. A device whose
model the other side has none of finds no partner and is reported as `lvs.unpaired_device`, with the
nets only it touches as `lvs.unpaired_net`. The rest of the circuit still pairs.

![Reference with an nfet and a cmim capacitor on nets P and Q; the layout has only the nfet, so the capacitor is unpaired](../../diagrams/lvs-011.svg)

**In the deck.** Nothing to write in the deck beyond its `device` lines. Run LVS with a reference
netlist.

**Example violation.** The layout is one transistor. The reference adds a MiM capacitor on two nets
of its own:

```text
.subckt t G S D P Q
M1 D G S S nfet W=1u L=0.15u
C1 P Q cmim c=10f
.ends
```

```sh
gpurify lvs nfet.gds --deck example.deck --reference nfet_cap.spice
```

```text
lvs: mismatch, 3 discrepancies
...
violations: 3
  lvs.unpaired_device error: reference C1 (cmim) has no partner
  lvs.unpaired_net error: reference net P has no partner
  lvs.unpaired_net error: reference net Q has no partner
```

The reference's `cmim` capacitor has no layout device of its model, so it and its nets `P` and `Q`
are unpaired; the transistor pairs.

**Status and limits.** Implemented. No known limits.

**Sources.** KLayout LVS netlist comparison, device class mismatch
(<https://www.klayout.de/doc/about/lvs_ref_netter.html>); Netgen `equate classes`
(<http://opencircuitdesign.com/netgen/reference.html>).

### LVS-012: Missing or extra device

**What it catches.** A device drawn in the layout and absent from the reference, or written in the
reference and never drawn: a forgotten transistor, a left-over dummy, a deleted keeper. An extra or
missing device changes the circuit's function or loading.

**How GPurify measures it.** After reduction (see [Netlist reduction](reduction.md)), each device must
pair one to one with a device of the same model on the other side. A device left without a partner is
`lvs.unpaired_device`, and each net only it reaches is `lvs.unpaired_net`. A report made from the first
pairing alone ([where a difference shows up](../../explanation/how-lvs-matches.md#where-a-difference-shows-up))
also has a group of equivalent devices or nets with a different count on each side as
`lvs.class_imbalance`, with the two counts.

![Reference inverter plus an extra nfet M3 on nets P and Q; the layout draws only the inverter](../../diagrams/lvs-012.svg)

**In the deck.** Nothing to write in the deck beyond its `device` lines. Run LVS with a reference
netlist.

**Example violation.** The layout is an inverter. The reference adds a third transistor, `M3`, wired
as a diode between two nets of its own:

```text
.subckt inv A Y P Q VDD VSS
M1 Y A VSS VSS nfet W=1u L=0.15u
M2 Y A VDD VDD pfet W=2u L=0.15u
M3 Q P P VSS nfet W=1u L=0.15u
.ends
```

```sh
gpurify lvs inv.gds --deck example.deck --reference extra.spice
```

```text
lvs: mismatch, 3 discrepancies
...
violations: 3
  lvs.unpaired_device error: reference M3 (nfet) has no partner
  lvs.unpaired_net error: reference net P has no partner
  lvs.unpaired_net error: reference net Q has no partner
```

The reference's third `nfet` and its nets `P` and `Q` have no partner; the inverter pairs.

**Status and limits.** Implemented. No known limits.

**Sources.** KLayout LVS device mismatch (<https://www.klayout.de/doc/about/lvs_ref_netter.html>);
Netgen (<http://opencircuitdesign.com/netgen/reference.html>).

### LVS-013: Paired device with a different model

**What it catches.** A device wired exactly as its counterpart but of another model: a regular-Vt
transistor drawn where the schematic asks for a low-Vt one, or the reverse. The circuit's topology is
right and its electrical behaviour is not.

**How GPurify measures it.** Devices of different models start apart, so a model swap first leaves one
unpaired device on each side. GPurify then compares again with models set aside. When that pairs every
device and net and the only differences are models, the report is one `lvs.model_mismatch` per such
pair, naming both models. Their parameters are not compared. Otherwise the devices stay unpaired.

![Reference inverter whose lower transistor is written as a pfet, against the layout's nfet in the same place](../../diagrams/lvs-013.svg)

**In the deck.** Nothing to write in the deck beyond its `device` lines. Run LVS with a reference
netlist.

**Example violation.** The layout is an inverter. The reference writes its lower transistor with the
`pfet` model:

```text
.subckt inv A Y VDD VSS
M1 Y A VSS VSS pfet W=1u L=0.15u
M2 Y A VDD VDD pfet W=2u L=0.15u
.ends
```

```sh
gpurify lvs inv.gds --deck example.deck --reference model.spice
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.model_mismatch error layer ngate at (700 nm, 0 nm) on shape 0: layout nfet is paired with reference M1 (pfet), another model
```

Every device and net pairs; the one pair whose models differ is reported once, `nfet` drawn against
`pfet` written.

With `lvs subtypes loose` (Calibre's `LVS STRICT SUBTYPES NO`) one kind's models start in one
class and a pair of different models of one kind is no mismatch; its parameters are still compared.

**Status and limits.** Implemented. With another difference in the circuit, a device of the wrong model
is reported as this pair when the parts around it pair, and as two unpaired devices otherwise.

**Sources.** KLayout LVS netlist comparison, devices paired across device classes
(<https://www.klayout.de/doc/about/lvs_ref_netter.html>).

## Values and wiring

### LVS-014: Parameter mismatch with tolerance

**What it catches.** A device drawn at the wrong size: a transistor's width or length, a resistor's
value or a capacitor's area that differs from what the schematic states. A wrong size shifts currents,
gains and matching, and no structural check sees it.

**How GPurify measures it.** For each paired device, GPurify compares every parameter the reference
card states with the value it measures in the layout (see
[Device recognition and parameters](devices.md)). Two values \\( a \\) and \\( b \\) agree when
\\[ |a - b| \le t_\text{abs} + t_\text{rel} \cdot \max(|a|, |b|) \\]
where \\( t_\text{rel} \\) is the relative tolerance and \\( t_\text{abs} \\) the absolute one. By
default \\( t_\text{rel} \\) is the deck's `lvs tolerance default` and \\( t_\text{abs} \\) is zero.
For example, 1 µm against 1.05 µm differ by 0.05 µm, which is 4.8% of the larger value. The counts
`m`, `nf` and `nfin` agree only when equal. A value outside the tolerance is
`lvs.parameter_mismatch`, with both values in SI units.

`lvs trace <target> <reference param> <layout param>` compares a layout parameter of another name
against the reference's, as Calibre's `TRACE PROPERTY` does: from then on the layout's name is the
reference's, and the trace's own `relative` and `absolute` parts, when stated, bound it in place of
the default. A model's trace wins over its kind's, and an `lvs tolerance` row over both. Tested just
inside and just outside each bound (tests/check/lvs/rules.zig).

![Reference inverter with M1 1.05 µm wide against the layout's 1 µm nfet, apart by 4.8%, more than a 3% tolerance](../../diagrams/lvs-014.svg)

**In the deck.**

```text
lvs tolerance default relative <fraction>
lvs tolerance "<model>" <param> relative <fraction> absolute <value>
lvs ignore_parameter "<model>" <param>
```

```text
lvs tolerance "nfet" w relative 3%
```

Added to [the example deck](README.md#the-example-deck). A row for one model and parameter replaces
the default; its relative and absolute parts add, and a part it leaves out is zero. `lvs
ignore_parameter` leaves a parameter out of the comparison and of merging. Both are described under
[LVS controls](../deck/lvs-controls.md).

**Example violation.** The layout's n-channel transistor is 1 µm wide. The reference states 1.05 µm:

```text
.subckt inv A Y VDD VSS
M1 Y A VSS VSS nfet W=1.05u L=0.15u
M2 Y A VDD VDD pfet W=2u L=0.15u
.ends
```

```sh
gpurify lvs inv.gds --deck example.deck --reference param.spice
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.parameter_mismatch error layer ngate at (700 nm, 0 nm) on shape 0: w is 1e-6 on layout nfet, 1.05e-6 on reference M1 (nfet)
```

The widths 1 µm and 1.05 µm differ by 4.8% of the larger, more than the 3% the deck allows for `w` of
`nfet`.

**Options.**

| Parameter | Value | Meaning |
|---|---|---|
| `relative` | fraction or percentage | The allowed difference as a share of the larger value. |
| `absolute` | value in the parameter's unit | The allowed difference added to the relative part. |

**Status and limits.** Implemented. A parameter the layout measures and the reference card does not
state is not compared. A parameter the card states and the layout does not measure is reported (see
[LVS-020](#lvs-020-undeclared-parameter)).

**Sources.** KLayout LVS `tolerance` and `ignore_parameter`
(<https://www.klayout.de/doc/about/lvs_ref_netter.html>); Netgen `property` with `tolerance` and
`remove` (<http://opencircuitdesign.com/netgen/reference.html>).

### LVS-015: Missing, extra or miswired net

**What it catches.** A connection that differs between the layout and the reference: a net drawn
open, two nets shorted together, or a terminal wired to the wrong net. A miswired gate or supply
breaks the circuit even when every device is present and sized right.

**How GPurify measures it.** Nets pair by the devices and terminals they connect. A paired device with a
terminal on a net that is not its partner's is `lvs.terminal_mismatch`, naming the terminal, the
net it is on and the net it should be on. Where several terminals of one role differ, as a source and
a drain that swap, no net belongs to another and each has its own row. A net one side has too many, as an open leaves,
is `lvs.unpaired_net`. The rest of the circuit pairs, and has no row. A report made from the
first pairing alone also has `lvs.class_imbalance`, as for a [missing device](#lvs-012-missing-or-extra-device).

![Reference nfet with its gate tied to its drain, against the layout's nfet with gate, source and drain on three separate nets](../../diagrams/lvs-015.svg)

**In the deck.** Nothing to write in the deck beyond its `device` lines. Run LVS with a reference
netlist.

**Example violation.** The layout is one transistor with gate `G`, source `S` and drain `D` on three
nets. The reference ties the gate to the drain:

```text
.subckt n G S D
M1 D D S S nfet W=1u L=0.15u
.ends
```

```sh
gpurify lvs nfet.gds --deck example.deck --reference diodeconn.spice
```

```text
lvs: mismatch, 3 discrepancies
...
violations: 3
  lvs.unpaired_net error layer li at (675 nm, 2450 nm) on shape 2: layout net G has no partner
  lvs.unpaired_net error: reference net G has no partner
  lvs.terminal_mismatch error layer ngate at (700 nm, 0 nm) on shape 0: the gate of layout nfet is on net G, of reference M1 (nfet) on net D
```

The transistors pair, and so do their sources and drains. Each side's gate is on a net the other side
does not have there: the gate's row names both.

**Status and limits.** Implemented. Two errors side by side may be told apart wrongly: the rows then name
both, and a device or two between them. A search that finds no end after 1,000 rounds is given up with
an `lvs note:` line, and the rows are then those of the whole comparison.

**Sources.** KLayout LVS net mismatch (<https://www.klayout.de/doc/about/lvs_ref_netter.html>); Netgen
(<http://opencircuitdesign.com/netgen/reference.html>).

### LVS-016: Pin or port mismatch

**What it catches.** A port of the reference's top subcircuit whose label in the layout is missing,
misspelt or on the wrong net. The cell then connects wrongly when placed: two pins swapped at a pad, or
a pin that the next level up cannot find.

**How GPurify measures it.** Under `lvs ports_by_name`, each reference port pairs only with the layout
net its name labels. A port with no such net, or one whose wiring disagrees with that net's, is
`lvs.unpaired_net`. Port order never matters. Without the statement, names only break ties between
nets that the circuit itself does not tell apart (see
[LVS-018](#lvs-018-symmetric-or-ambiguous-matching)): a misnamed port then passes, and so does a
reference port that nothing in the reference connects.

![Reference inverter with an extra port Z; the layout has no net labelled Z](../../diagrams/lvs-016.svg)

**In the deck.**

```text
lvs ports_by_name
```

Added to [the example deck](README.md#the-example-deck). See [LVS controls](../deck/lvs-controls.md).

**Example violation.** The layout is an inverter labelled `A`, `Y`, `VDD` and `VSS`. The reference
declares a fifth port, `Z`:

```text
.subckt inv A Y Z VDD VSS
M1 Y A VSS VSS nfet W=1u L=0.15u
M2 Y A VDD VDD pfet W=2u L=0.15u
.ends
```

```sh
gpurify lvs inv.gds --deck example.deck --reference openport.spice
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.unpaired_net error: reference net Z has no partner
```

Port `Z` has no layout net labelled `Z`. Without `lvs ports_by_name` the same run reports `lvs: match`.

**Status and limits.** Implemented. No known limits.

**Sources.** KLayout LVS `flag_missing_ports`
(<https://www.klayout.de/doc/about/lvs_ref_netter.html>); Netgen port matching
(<http://opencircuitdesign.com/netgen/reference.html>); Siemens Calibre LVS `LVS CHECK PORT NAMES`.

## Hierarchy and pairing

### LVS-017: Subcircuit instance unpaired

**What it catches.** A reference instance, an `X` card, whose devices all failed to pair: a block the
layout leaves out or draws wrongly. Naming the instance tells you which block to look at, where a list
of unpaired transistors would not.

**How GPurify measures it.** While flattening the reference, GPurify records each instance it expands:
its path, its cell and the devices it holds. After a mismatch, each reference instance none of whose
devices paired is reported once, as `lvs.unpaired_instance`, with its path, its cell and the
number of its devices. Only the outermost such instance is named, not every level inside it. The
verdict itself comes from the flat comparison.

![Reference hierarchy top, X1 (inv) and X2 (bias) holding XR (load) and R1; X2 is named as the outermost unpaired instance](../../diagrams/lvs-017.svg)

**In the deck.** Nothing to write in the deck beyond its `device` lines. Run LVS with a reference
netlist.

**Example violation.** The layout is one inverter. The reference places the inverter as `X1` and a
bias block `X2`, which places the resistor block `XR`:

```text
.subckt inv A Y VDD VSS
M1 Y A VSS VSS nfet W=1u L=0.15u
M2 Y A VDD VDD pfet W=2u L=0.15u
.ends
.subckt load P Q
R1 P Q rpoly w=0.5u l=5u
.ends
.subckt bias P Q
XR P Q load
.ends
.subckt top A Y P Q VDD VSS
X1 A Y VDD VSS inv
X2 P Q bias
.ends
```

```sh
gpurify lvs inv.gds --deck example.deck --reference hier_deep.spice
```

```text
lvs: mismatch, 3 discrepancies
...
violations: 4
  lvs.unpaired_device error: reference X2.XR.R1 (rpoly) has no partner
  lvs.unpaired_net error: reference net P has no partner
  lvs.unpaired_net error: reference net Q has no partner
  lvs.unpaired_instance error: the one device of reference X2 (bias) has no partner
```

`X2` of cell `bias` is named, not `XR` inside it: it is the outermost instance with no device paired.

**Status and limits.** Partial. In the flat comparison, instances are not paired as units: an
instance with only some of its devices unpaired is not named. Nor is one drawn so wrongly that its
devices pair with others or in conflict: its rows name the devices. Under `lvs hierarchical` each placement of a paired cell is one device in its parent's
comparison, paired whole or reported as an unpaired device of the subcircuit's name, and the cell
pair table names the failing subcircuit (see
[LVS-010](#lvs-010-circuit-without-partner)); a placement of a subcircuit that failed is compared
by its pins, so its parent does not fail with it. An instance there is named by its subcircuit, not
its path.

**Sources.** KLayout LVS subcircuit mismatch (<https://www.klayout.de/doc/about/lvs_ref_netter.html>);
Netgen (<http://opencircuitdesign.com/netgen/reference.html>).

### LVS-018: Symmetric or ambiguous matching

**What it catches.** Nothing on its own: this is how GPurify pairs parts that the wiring alone cannot
tell apart, such as the two halves of a differential pair. A wrong choice there would report a false
parameter mismatch, or hide a real one.

**How GPurify measures it.** GPurify pairs devices and nets by how they connect, refining groups of
look-alikes until each holds one part per side. When a group of devices stops splitting with several
on each side, GPurify first splits it by size: devices whose `w`, `l` or other compared parameter
differ by more than the tolerance cannot pair. A size one side holds more of stays grouped with the
size it lacks, so a wrong size is reported as that. Then it splits by connected part, with the parts that
have their partner left out: a ring of 3 inverters and one of 12 on the same supplies are told apart
there, since the one has fewer devices. When a group still holds several parts, GPurify picks
one layout part and pairs it with the reference part whose parameters are closest. For a net, the closest is the pairing that puts the paired transistors' diffusions closest at
each channel end. On a tie, the net whose name its layout label carries wins, then the first. The
choice is a trial: if refinement then shows it wrong, GPurify undoes it and tries the next closest, up
to eight per stall.

![Two nfets on a shared net T on each side; the reference halves are 1.5 µm and 2 µm, the layout's 1 µm and 2 µm, and the closest widths pair](../../diagrams/lvs-018.svg)

**In the deck.** Nothing to write in the deck beyond its `device` lines. Run LVS with a reference
netlist.

**Example violation.** The layout is a differential pair, 1 µm and 2 µm wide, labelled `INP`, `INN`,
`OUTP`, `OUTN` and `T`. The reference names its nets differently, so only the widths tell the halves
apart:

```text
.subckt pair P N X Z T
M1 Z N T T nfet W=2u L=0.5u
M2 X P T T nfet W=1.5u L=0.5u
.ends
```

```sh
gpurify lvs pair.gds --deck example.deck --reference tie.spice
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.parameter_mismatch error layer ngate at (700 nm, 0 nm) on shape 0: w is 1e-6 on layout nfet, 1.5e-6 on reference M2 (nfet)
```

The 2 µm halves pair, and the 1 µm layout transistor pairs with the 1.5 µm card, the closest: one
mismatch, not two. With `M2` at 1 µm the same run reports `lvs: match`.

**Status and limits.** Implemented. A trial is judged only against what follows it directly: a wrong
pairing that a later stall exposes is kept, and so is one whose right partner ranks past the eighth.
Where net names in common then pair every part with nothing left to report, the verdict is `match` all
the same. A mismatch that rests on such a trial says that it is not proven, in an `lvs note:` line.
Splitting by size does not read `as`, `ad`, `ps` and `pd`, which swap with a transistor's ends, and it
cannot tell apart sizes joined by a run of others, each within the tolerance of the next. Where a size
is wrong and another device could as well stand in for the wrong one, either is named.

**Sources.** KLayout LVS `consider_net_names`
(<https://www.klayout.de/doc/about/lvs_ref_netter.html>); Netgen symmetry resolution by property value
(<http://opencircuitdesign.com/netgen/reference.html>); C. Ebeling, "GeminiII: a second generation
layout validation program", ICCAD 1988.

## Verdict and undeclared parameters

### LVS-019: Verdict classes

**What it catches.** Whether the layout matches the reference, and whether the comparison could decide
at all. A run that could not decide must not read as a pass.

**How GPurify measures it.** Every comparison ends in one of three verdicts on the `lvs:` line:

| Verdict | Exit code | Meaning |
|---|---|---|
| `match` | 0, if nothing else failed | After reduction every device, and every net with a terminal or a name, paired one to one, and every pair agrees in kind, model, terminals and parameters. |
| `mismatch, <n> discrepancies` | 1 | At least one difference, each reported as an error row. |
| `inconclusive, the reference has no unique top subcircuit` | 1 | The reference has no single top: more than one subcircuit that nothing places. LVS is refused. |
| `inconclusive, refinement kept splitting a class past its round limit` | 1 | Refinement split groups for more than 1000 passes in a row without settling. LVS is refused, and nothing is said about whether the circuits match. |

Nothing turns an inconclusive comparison into a match. A deck with no `lvs tolerance default` is
refused before comparing, with the message
``the deck states no `lvs tolerance default`, so no parameter tolerance is the deck's``.

![A comparison leads to Match with exit code 0, Mismatch with one row per difference, or Inconclusive when no unique top exists](../../diagrams/lvs-019.svg)

**In the deck.**

```text
lvs tolerance default relative <fraction>
```

The [example deck](README.md#the-example-deck) states `lvs tolerance default relative 2%`, as every
shipped deck does. See [LVS controls](../deck/lvs-controls.md).

**Example violation.** The layout is an inverter. The reference defines two subcircuits and places
neither, so it has no single top:

```text
.subckt inv A Y VDD VSS
M1 Y A VSS VSS nfet W=1u L=0.15u
M2 Y A VDD VDD pfet W=2u L=0.15u
.ends
.subckt buf A Y VDD VSS
M1 Y A VSS VSS nfet W=1u L=0.15u
M2 Y A VDD VDD pfet W=2u L=0.15u
.ends
```

```sh
gpurify lvs inv.gds --deck example.deck --reference twotops.spice
```

```text
lvs: inconclusive, the reference has no unique top subcircuit
...
violations: 0
summary:
  drc: not selected
  erc: not selected
  lvs: refused, the comparison did not conclude: AmbiguousTop
```

Zero violations and still a failed run: LVS is refused, and the exit code is 1. A matching run prints
`lvs: match` and `lvs: ran`; a mismatch is shown under each entry above.

**Status and limits.** Implemented. To compare one of several subcircuits, make it the only one that
nothing places, for example by removing the others from the file.

**Sources.** KLayout LVS netlist cross-reference status
(<https://www.klayout.de/doc/about/lvs_ref_netter.html>); Netgen comparison result
(<http://opencircuitdesign.com/netgen/reference.html>).

### LVS-020: Undeclared parameter

**What it catches.** A parameter the reference card states that the layout does not measure, such as
a stress parameter `sa` when the deck measures none. Passing it silently would read as "checked" when
nothing was compared.

**How GPurify measures it.** For each paired device, every parameter its reference card states is
looked up among the layout's measured values. One the layout does not measure is reported as
`lvs.undeclared_param`, per device, naming the parameter. A value measured in the layout and not
stated on the card is not compared.

![Reference inverter whose M1 states sa of 0.5 µm; the layout's nfet measures no sa](../../diagrams/lvs-020.svg)

**In the deck.** Nothing to write in the deck beyond its `device` lines. To compare the parameter,
make the deck measure it (for `sa`, `lvs lde`, see [LVS controls](../deck/lvs-controls.md)); to skip it,
write `lvs ignore_parameter "<model>" <param>`.

**Example violation.** The layout is an inverter. The reference states `sa` on its n-channel
transistor:

```text
.subckt inv A Y VDD VSS
M1 Y A VSS VSS nfet W=1u L=0.15u sa=0.5u
M2 Y A VDD VDD pfet W=2u L=0.15u
.ends
```

```sh
gpurify lvs inv.gds --deck example.deck --reference undeclared.spice
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.undeclared_param error layer ngate at (700 nm, 0 nm) on shape 0: reference M1 (nfet) states sa, which layout nfet does not measure
```

The card states `sa`, which the example deck does not measure, so the pair is reported rather than
passed.

**Status and limits.** Implemented. No known limits.

**Sources.** GPurify-specific.

## The LVS report

The stdout report lists every LVS finding as an error row. `--lvs-report <file>` also writes the
report a designer reads to fix a mismatch: the settings the comparison ran under, how many devices
each side had before and after merging, and each difference said once, in the cell it lies in. The
file is text, or JSON when its name ends `.json`; both carry the same sections in the same order.
It is written only when the comparison concluded, match or mismatch.

```sh
gpurify lvs top.gds --deck example.deck --reference top.spice --lvs-report top.lvs.txt
```

### LVS-080: Structured LVS report

**What it catches.** A mismatch the error rows alone do not explain: a setting that was not the one
you meant, devices one side merged and the other did not, a model filtered away, or a list of
differences too long to read.

**How GPurify measures it.** The report's sections, always in this order:

1. **Header and verdict.** The input files, the reference's top cell, `match` or `mismatch`. An
   [early](#lvs-082-early-lvs) run says so on the verdict line.
2. **Settings.** Every compare control with its value and where the value came from: `deck`,
   `flag` or `default`. An unset control is listed with its default, so two reports compare line
   by line.
3. **Counts.** For each side and device model: the devices given, those `lvs ignore` and the value
   limits left out, those `lvs filter_unused` left out, those parallel merges removed, those series
   merges removed, and those compared. Given, less the four columns, is compared. Then each side's
   devices, nets and pins.
4. **Cells.** The reference's cells below its top, with how many placements each has.
5. **Matching.** How many devices and nets paired.
6. **Shorts and opens.** The shorted label pairs, those between two `lvs supply` nets first, and
   the row count of each short and open check.
7. **Discrepancies.** One block per kind of difference with how many were found. A block lists at
   most 50 entries and says how many more it did not list.
8. **Merges.** Every group of devices one side reduced to one before the comparison, by name.

**Example.** `TOP` places the cell `INV` twice, as `X1` and `X2`, and the cell `PASS` once, as `X3`.
The schematic's `INV` makes its nmos 3 µm wide; the layout draws both 1 µm wide. The layout also
draws `X1`'s pmos 2 µm wide where the schematic has 1 µm. The report, settings section cut:

```text
lvs report
layout: three_cell.gds (compared flat)
reference: three_cell.spice, top TOP
verdict: mismatch

settings:
  mode = full (default)
  max_rounds = 1000 (default)
  tolerance default = 0.02 (deck)
  ...
  report limit per class = 50 (default)
  report placements per entry = 8 (default)

counts:
  side       model                given  ignored  filtered  parallel  series  compared
  layout     nmos                     3        0         0         0       0         3
  layout     pmos                     2        0         0         0       0         2
  reference  nmos                     3        0         0         0       0         3
  reference  pmos                     2        0         0         0       0         2
  (parallel and series: devices each law removed)
  layout: 5 devices, 6 nets, 6 pins; compared 5 devices, 6 nets
  reference: 5 devices, 6 nets, 6 pins; compared 5 devices, 6 nets

cells (reference; the layout is compared flat):
  INV: 2 placements, 2 devices each
  PASS: 1 placement, 1 device each

matching:
  devices: 5 of 5 paired
  nets: 6 of 6 paired

shorts and opens:
  lvs.net_seed_conflict: 0 rows

discrepancies:
  lvs.parameter_mismatch: 3 found, 2 entries
    in cell INV, all 2 placements (X1, X2): M0: w: layout 1e-6, reference 3e-6
    in cell INV, 1 of 2 placements, context-dependent (X1): M1: w: layout 2e-6, reference 1e-6
```

Parameter values are in SI units: `w` in metres.

**Status and limits.** Partial. The layout is reported flat: its cells are not compared as cells
yet, so a layout-only difference is listed at the top. The cross-reference databases and their
query are [LVS-083](#lvs-083-the-cross-reference-databases).

**Sources.** Calibre `LVS REPORT` and `LVS REPORT MAXIMUM`; Netgen's `comp.out`; KLayout's
`LayoutVsSchematic` report.

### LVS-081: Fix once

**What it catches.** The same mistake reported once per placement. A wrong width in a cell placed
200 times is one fix, not 200.

**How GPurify measures it.** A difference on the reference side belongs to the innermost reference
cell holding every device it names. Differences of the same kind, cell, name in the cell and detail
are one entry, which says how many of the cell's placements show it:

- `all 2 placements (X1, X2)`: every placement shows it. Fix the cell.
- `1 of 2 placements, context-dependent (X1)`: only those placements show it. The cell may be
  right, and what surrounds those placements wrong.

An entry lists at most 8 placement paths and counts the rest. In the example above the nmos width
is one entry for both placements of `INV`; the pmos width, wrong only in `X1`, is its own entry.

**Status and limits.** Partial. The layout is compared flat, so an unpaired layout device or net,
or a class imbalance, is one entry at the top rather than one per layout cell.

**Sources.** Calibre's hierarchical `LVS REPORT`; Netgen's hierarchical comparison.

### LVS-082: Early LVS

**What it catches.** Wrong connections between blocks, before the blocks are finished. A floorplan
whose blocks are empty or still changing can be checked for the wiring between them.

**How GPurify measures it.** `--early` treats every placed cell, in the layout and in the
reference, as a [black box](equivalence.md): compared by its name and its pins, whatever it holds.
The top's own devices are compared without their parameters and without bulk connections. Shorts
between two `lvs supply` nets are isolated first. The verdict line reads `lvs (early):`, and the
lines after it name every check the run left out:

```text
lvs (early): match
lvs (early) left out:
  the devices inside every subcircuit: each placement is compared as a box, by its name and its pins
  device parameters
  substrate and well (bulk) connections
```

A block whose contents differ from the schematic still matches. A top-level transistor of another
width still matches. Two pins of a placement swapped mismatch.

**Status and limits.** Partial. The JSON stdout report does not say the run was early; the
`--lvs-report` JSON does, in its `mode` and `left_out` keys.

**Sources.** Calibre `LVS BOX`; Netgen `model blackbox`; KLayout `blank_circuit`.

### LVS-083: The cross-reference databases

**What it catches.** Nothing new: it keeps the comparison. A mismatch is fixed by finding its net
or device in the layout, and finding it again after the run has ended is what these files are for.

**How GPurify measures it.** Two files in KLayout's own formats, which its netlist browser opens
and cross-probes:

- `--l2n <file>`: the extracted layout netlist. Every net with its label and its polygons on each
  layer; every device with its model, its parameters (lengths in um, areas in um², as KLayout's
  device classes name them), its location (the lower-left corner of its marker) and the shape of
  each terminal.
- `--lvsdb <file>`: the same, then the reference netlist, then the pairing: each layout net, pin
  and device with its schematic partner and the pair's status. `match`: paired and no difference
  names the pair. `mismatch`: paired, and a terminal, parameter or model difference names it.
  `nomatch`: compared, with no partner. `skipped`: never compared (`lvs ignore`,
  `lvs filter_unused`, or inside a black box).

```sh
gpurify lvs top.gds --deck example.deck --reference top.spice --lvsdb top.lvsdb
```

The query reads the file alone and runs nothing:

```sh
gpurify lvs --xref top.lvsdb --xref-net LVS_INV_n4 --xref-device M0
```

```text
net LVS_INV_n4: schematic net Y (match)
device M0: layout device $1 at (0.2, 0), box (0.2, 0) to (0.25, 0.2) um (mismatch)
```

- `--xref-net <net>`: what this layout net is in the schematic. A net is named by its label, or
  by `$` and its id in the file for an unlabelled one.
- `--xref-device <name>`: where this schematic device is in the layout: its partner's location
  and the box of its terminal shapes, in um. A device inside a subcircuit is named with its
  placement's path, `X1.M0`.
- `--xref-shapes <net>`: the layout shapes of this net, each with its layer and its points in um.

Each question may repeat. `--format json` writes one object with `nets`, `devices`, `shapes` and
`missing`. A name the file does not hold is answered as such and the exit code is 1. An `.l2n`
holds no pairs, so it answers `--xref-shapes` only.

**Status and limits.** Partial. Both circuits are written flat: the layout's cells are not
written as cells, and a hierarchical schematic is written flattened, so no subcircuit pairs are
listed. A terminal's shape is the bounding box of its net's first polygon at the device, clipped
to the device's marker, not the exact terminal geometry. KLayout reads both files back with the
same circuits, counts, pairs, statuses and shapes per net; KLayout's own LVS on the same pairs is
not compared yet.

**Sources.** Calibre's SVDB and its Query Server; KLayout's `LayoutToNetlist` and
`LayoutVsSchematic` databases (the L2N and LVSDB formats).
