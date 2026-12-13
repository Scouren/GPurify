# How GPurify compares with other tools

GPurify's capacitance and inductance solvers, its LVS and its Verilog reader run beside the
reference tools of each field on the same inputs. This page gives the measured differences, how
each reference tool's own error was bounded, and where GPurify and the reference disagree.

## How a difference is judged

Each reference tool has its own discretisation error. A difference smaller than that error says
nothing about which answer is closer, so GPurify is held to a bound taken from the reference tool
itself, never chosen after the fact.

FastCap and FastHenry are each run three times on the same structure, at successively finer
meshes. The three results converge towards a limit. Richardson extrapolation estimates that limit
from the ratio of successive changes, and the size of the last correction is the reference's
uncertainty for that entry. Where the changes do not shrink, the finest result is used and the
uncertainty is the last change. Each class of structure is held to the largest relative
uncertainty among its entries.

GPurify agrees with the reference on an entry when its value lies within the class bound of the
reference's extrapolated value. Every entry, agreeing or not, is recorded with its value. A change
in either tool's answer shows up as a change against that record.

Closed forms sit beside both solvers, so two wrong answers cannot agree. The flux tube straight
across a gap is a lower bound on the capacitance it carries: \\( \varepsilon_0 \varepsilon_r A / d \\)
between overlapping plates of area \\( A \\) and gap \\( d \\), and the same form between facing
sidewalls and from a wire to the substrate. Both FastCap's value and GPurify's must exceed it. A
straight wire's resistance is its sheet resistance times its squares, exactly.

## Capacitance against FastCap

The structures are conductors in one dielectric (relative permittivity 3.9) over a grounded
substrate: two overlapping plates on two metals, a wire over the substrate, two coupled wires
side by side, two crossing buses of two wires each, and two interdigitated combs. Each is built
at three sizes, its lengths scaled by 1, 2 and 4.

FastCap has no ground plane. Each conductor is given its mirror image below the substrate, and the
grounded matrix is read from FastCap's doubled one by the method of images, which is exact for a
grounded plane in one dielectric. FastCap solves in vacuum and its matrix is multiplied by the
permittivity, also exact in one dielectric. It runs on square panels of 250 nm, 125 nm and
62.5 nm, with an iteration tolerance of 1e-5 and multipole order 3.

GPurify's solver meshes at the stack's finest stated length, here panels of 500 nm. Every entry of
the Maxwell capacitance matrix is compared, except an off-diagonal entry under 5% of the smaller of
its two diagonals.

| Class | Entries | FastCap bound | GPurify mean error | GPurify largest error | Largest at |
|---|---|---|---|---|---|
| Overlapping plates | 9 | 0.93% | 1.06% | 2.34% | Size 1, coupling |
| Wire over substrate | 3 | 0.67% | 1.95% | 2.19% | Size 1, to substrate |
| Coupled wires | 9 | 1.12% | 1.99% | 2.82% | Size 1, coupling |
| Crossing buses | 28 | 1.33% | 2.03% | 3.02% | Size 1, coupling of the two lower wires |
| Combs | 9 | 1.37% | 2.22% | 3.63% | Size 1, coupling |

Errors are relative to FastCap's extrapolated value. 4 of the 58 entries agree within the class
bound: the largest pair of plates and one plate's total at size 2. In every other entry GPurify's
capacitance is smaller in magnitude than FastCap's, by 1.0% to 3.6%. The error is largest on
coupling entries and shrinks as the structure grows, which is the signature of charge at edges
and corners that 500 nm panels resolve too coarsely. On the plates, the wire and the coupled
wires, every value of both tools exceeds its flux-tube lower bound.

## Inductance against FastHenry

The structures are wires on one layer, 1 µm wide and 100 nm thick at 0.1 Ω per square, with no
return path, at 1 MHz: a straight wire 10 µm, 20 µm and 40 µm long, a pair of parallel wires
20 µm, 40 µm and 80 µm long at a 3 µm pitch, and a square spiral of five legs. FastHenry is solved
directly, with no iteration or multipole error, with each segment cut into 1, 3 and 9 filaments
across its width and its height. Its bound is set no tighter than its six printed digits.

| Class | Entries | FastHenry bound | GPurify mean error | GPurify largest error | Largest at |
|---|---|---|---|---|---|
| Straight wire | 6 | 0.001% | 0.043% | 0.197% | 10 µm, self inductance |
| Parallel pair | 15 | 0.001% | 0.011% | 0.060% | 20 µm, self inductance |
| Spiral | 6 | 0.001% | 55.8% | 61.9% | Largest spiral, self inductance |

Resistances of the straight wire and the pair, and the pair's mutual inductance, agree with
FastHenry to its printed digits. Self inductance differs by 0.004% to 0.2%, most on the shortest
wire. GPurify takes a straight bar's self inductance from Grover's closed form, while FastHenry
integrates the bar's filaments. The two converge as the bar grows long against its width.

The spiral differs because the two tools place its port differently. GPurify places a net's port
between its two most distant ends, which on a spiral are the wire's start and the far outer
corner, not the wire's two ends. Its resistance and inductance cover about half the spiral.

## LVS against Netgen

Each of the 16 LVS test cases, a small layout and its reference netlist, is compared twice: by
GPurify's LVS, and by Netgen on the netlist GPurify extracts from the layout. Both answer the
same question:

- Netgen swaps a transistor's source and drain, as GPurify does.
- Width and length are compared at the deck's 2% tolerance, and only where the reference netlist
  states them. GPurify never compares a parameter the reference leaves out.
- The test deck's transistors have no bulk terminal, so GPurify drops the reference's bulks.
  Netgen keeps four terminals, so every bulk on both sides is tied to one net that is not a pin.
- Pin names are not compared. Without `lvs ports_by_name`, GPurify pairs nets by their wiring and
  uses names only to break ties. Netgen's verdict is therefore read from its netlist comparison,
  not from its top-level pin check.

The two tools give the same verdict on all 16 cases, and read the same device and net counts.
Six cases match in both, and ten mismatch in both. Three of those verdicts differ from what the
case was drawn to show. The high and low threshold-voltage transistors carry an implant that the
test deck does not recognise, so both tools see a plain transistor. Both report a mismatch where
the reference names the threshold-voltage model, and a match where it names the plain one.

## Verilog against Yosys

Each structural Verilog netlist of the Verilog LVS cases is read by GPurify and by Yosys, and the
instance and net counts of every module are compared. 15 of the 16 counts agree. In the case
whose first output port is left unconnected, GPurify counts one net more: it gives the open port
a net of its own, while Yosys leaves the port without a net.

## SPEF against OpenROAD's reader

GPurify writes the nominal SPEF, each process corner's, a named triplet and the sensitivity SPEF
for three nets, and OpenROAD's `read_spef` reads each into a design of the same nets. It reads
every file but the sensitivity SPEF, whose `*VARIATION_PARAMETERS` block its parser does not know.
It reads no wire capacitance from any of them: it reduces a net from its driver pin, and GPurify's
SPEF puts every element on the nodes `a:0` onward, none on the port node `a`.

## Not compared

OpenROAD is not compared. Its parasitic extractor, OpenRCX, needs a placed and routed design in
LEF and DEF and a calibrated extraction rules file for the technology, and GPurify's test data has
neither.
