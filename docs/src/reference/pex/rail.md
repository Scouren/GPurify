# Supply grid export

`gpurify erc <layout> --deck <deck> --intent <intent> --format rail > grid.sp` writes the supply
grid that ERC solves for its static IR-drop rules (ERC-E8) as a SPICE deck. A third-party
rail-analysis tool, or any SPICE simulator, can read it and add its own loads and analyses. The
grid is the one ERC builds from the design intent: the taps and wire resistances of every supply
a feed reaches, the pads, the feeds behind a series resistance, and each tap's load.

## The deck

```text
* gpurify supply grid: 3 nodes, 2 resistors, 1 pads, 1 series feeds
* n0 VDD at 0 0 um layer 1
* n1 VDD at 1 0 um layer 1
* n2 VDD at 2 0 um layer 1
R1 n0 n1 1.5e0
R2 n1 n2 2e0
V1 n0 0 1.8e0
VF1 f1 0 1.79e0
RF1 f1 n2 2e0
I1 n0 0 1e-4
I2 n1 0 2.5e-4
I3 n2 0 1e-4
.op
.end
```

| Card | Meaning |
|---|---|
| `* n<i> <net> at <x> <y> um layer <l>` | Node `i`: its net's label (`net <id>` when it has none), its position and its deck layer number |
| `R<e> n<a> n<b> <ohms>` | A wire or via resistance between two taps |
| `V<s> n<i> 0 <volts>` | An ideal pad on tap `i` |
| `VF<k> f<k> 0 <volts>`, `RF<k> f<k> n<i> <ohms>` | A feed behind its series resistance, onto tap `i` |
| `I<i> n<i> 0 <amps>` | Tap `i`'s load, drawn from the tap into ground; a negative one injects current |

Values are in volts, ohms and amperes, each in the shortest digits that read back exactly, so the
simulator's operating point is the grid's own. Every tap with no load has no `I` card.

**How GPurify checks it.** Two tests compare the deck's operating point with ERC's own solve of the
same grid, node by node. One reads the deck back with a parser that knows nothing of the writer
and solves it by dense nodal analysis (to 1e-6 mV). The other runs ngspice's `.op` on the deck as
written (to 1e-7 V).

**Status and limits.** The grid has no capacitance or inductance, so the deck carries a static
(DC) analysis only. The loads are the design intent's static currents. A run whose intent declares
no supply a feed reaches is refused, as is a grid ERC cannot extract or solve:

```text
error: --format rail: the design intent declares no supply a feed reaches, so there is no supply grid to write
```
