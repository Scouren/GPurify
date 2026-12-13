# Inductance extraction

GPurify extracts the self inductance of each field-solved net and the mutual inductance between
every two of them. Inductance matters on long, wide and fast wires, such as clock spines, supply
straps and RF lines, where `ωL` is comparable to the wire's resistance.

## Self and mutual inductance

### PEX-004: Partial self and mutual inductance

**What it catches.** The partial inductance of a wire and the magnetic coupling between two
wires. On a fast edge or at RF, inductance adds delay, ringing and supply bounce, and mutual
inductance couples noise between parallel wires that capacitance alone does not predict.

**How GPurify measures it.** Only nets named with `--quasistatic` get inductance. GPurify cuts each
such net into current filaments and solves them together at 1 MHz, as FastHenry does. A lone
rectangle is one filament carrying uniform current, its self term the exact integral of the
Neumann formula over its brick, which FastHenry computes the same way. A region of several rectangles (a bend, a
change of width) is a grid four cells across its narrowest part, so the current crowds at an inner
corner: a right-angle corner reads 0.62 squares, against the 0.559 of the exact answer and the
1 square of its centre line. A via is one filament between its landings.

Each field-solved net gets its resistance and self inductance in series between its two electrical
ends: the two rectangle ends farthest apart along the conductor, so a spiral's port runs from its
inner end to its outer end through every turn. Every two field-solved nets get their mutual
inductance: the open-circuit coupling between their ports, where each port's current enters at the
end that comes first by x, then by y. Two parallel wires read a positive mutual inductance. A net that is not field-solved
carries no current in the solve.

![Two parallel met1 wires a and b, each extracted as a resistor of 8.93 Ω in series with an inductor of 8.40 pH, the two inductors coupled by k = 0.763](../../diagrams/pex-004.svg)

**In the deck.** Nothing to write beyond the parasitic stack: every layer of a field-solved net
needs a positive `sheet` and `thickness`, and every layer above the substrate a `dielectric`. Run
with `--quasistatic <net>` once for each net.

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

**Example output.** Nets `a` and `b` are met1 wires 10 µm × 0.14 µm, 0.14 µm apart:

```sh
gpurify pex cross.gds --deck wires.deck --quasistatic a --quasistatic b --format spice > cross.sp
```

```text
.subckt cross a b c
C1 a 0 0.542137f
R1 a a#1 8.928571
L1 a#1 a#2 8.400433p
C2 a b 1.543033f
K1 L1 L2 0.762949
...
```

The 10 µm bar reads 8.40 pH, FastHenry's value for the same bar to its six printed digits
(Grover's closed form for a rectangular bar gives 8.400109 pH, 0.004 % low). `K1` couples
the two wires' inductors by `M / √(L₁L₂)`: a mutual inductance of 6.41 pH over 8.40 pH. SPEF has
no element for mutual inductance, so a SPEF file carries it as a comment in the first net's
block:

```text
*INDUC
1 a:1 a:2 8.400433
// mutual a b 6.409104
```

SPEF's `*L_UNIT 0.000001 UH` makes each inductance a value in picohenries.

<a id="loop-inductance-from-the-command-line"></a>**Loops, frequency and S-parameters.** `--loop <net>` solves a signal net as a loop through the
nets `--return` names (a ground plane, a supply strap): each signal's far end is shorted to a
contact strip on the return conductor under it, the port runs from its near end to the contact
under that, and the solve finds how the return current spreads in the plane at each frequency. A
signal end with no return conductor within 100 µm is refused with the distance to the nearest
one, never reported as its partial inductance. Over the frequencies `--frequency` and `--sweep`
give (1 MHz with neither), every filament is cut across its width and thickness for skin and
proximity effect: pieces of half a skin depth (at the highest frequency) at each face, doubling
toward the middle, at most 25 a side. The text report ends with each signal's R and L at each
frequency.

```sh
gpurify pex chip.gds --deck sky130 --loop clk --return vss --frequency 1e6 --frequency 1e9 --frequency 1e10
gpurify pex chip.gds --deck sky130 --loop clk --return vss --sweep 1e6:1e10:5
gpurify pex chip.gds --deck sky130 --loop clk --return vss --sweep 1e6:1e10:5 --ladder clk.sp
gpurify pex chip.gds --deck sky130 --loop d_p --loop d_n --return vss --sweep 1e8:1e10:10 --touchstone pair.s2p
```

```text
loops:
  clk at <f> Hz: R <ohms> ohm, L <henries> H      (one line per net and frequency, ascending)
```

`--ladder FILE` fits each signal's R(f) and L(f) table with a SPICE subcircuit named after the net,
pins `a` and `b` (`R0 + jωL0` and one `R ∥ L` section per listed frequency, every element zero or
positive, so the ladder is passive at every frequency); a fit off by more than 1 % at any listed
frequency is refused with its errors. `--touchstone FILE` writes the signals' multi-port Z(f) as
Touchstone v1 S-parameters (`# Hz S RI R 50`), one port per signal, each named in the file's
comments, after a reciprocity check (`Z = Zᵀ` to 1e-9) and a passivity check (the smallest
eigenvalue of `Re Z` no less than −1e-9 of its largest); the PEX stage runs both checks on every
loop solve, so a model that fails either refuses the run with its worst frequency and value. Every
refusal (a name on no net, a return named as a signal, no return in reach, a ladder past its
bound, a model not reciprocal or not passive) fails the PEX stage with a line naming the net,
distance or frequency, exits 1, and writes neither file:

```text
  pex: refused, loop clk: the nearest return is 520.000 um from an end, past the 100.000 um a return may be
```

With process corners in the deck, each corner's loops are solved too, on the corner's stack, at its
temperature and over its biased and shifted shapes: a corner equals the run of a deck whose nominal
stack is that corner. The report gives each corner's lines under `loops, corner <name>:` after the
nominal ones, and `--ladder` and `--touchstone` write each corner beside the nominal file, the
corner's name before the extension so a Touchstone reader still finds its `.sNp`: `pair.s2p` and
`pair.cworst.s2p`, `clk.sp` and `clk.cworst.sp`. A corner's refusal names the corner, here a
corner `off` whose `shift met1 300um 0nm` moves the return plate away from signal `sig`:

```text
  pex: refused, corner off: loop sig: the nearest return is 300.626 um from an end, past the 100.000 um a return may be
```

**Status and limits.** Implemented. `--quasistatic` nets get their partial self and mutual
inductance and resistance at 1 MHz; `--loop` nets their loop R and L over frequency through named
returns, checked against FastHenry 3.0 on the same loops and, for the fitted ladder, ngspice. Loops
are solved on the nominal stack and on every process corner's, each corner checked equal to a run of
the deck and layout that are that corner. The model is quasi-static: radiation,
transmission-line delay and substrate eddy currents are out of its scope, so S-parameters are good
where the structure is much shorter than a wavelength. A right-angle corner reads 0.62 squares on
the four-cell grid (Hall's exact value is 0.559), and the return plane is gridded two cells across
the narrowest signal. A via is one filament, so current spreading around a cut is not resolved. A
field-solved net whose shapes do not join into one circuit is refused: two pieces that meet only at
a corner, or pieces joined only through a `connect global` layer (the substrate).

```text
  pex: refused, net g's shapes do not join into one circuit through shared edges and vias, so its inductance is undefined
```

**Sources.** Grover, *Inductance Calculations* (1946). Kamon, Tsuk and White, "FastHenry: a
multipole-accelerated 3-D inductance extraction program", IEEE Transactions on Microwave Theory and
Techniques 42(9), 1994. Hall, "Resistance calculations for thin film patterns", *Thin Solid Films*
1(4), 1967. Kim and Neikirk, "Compact equivalent circuit model for the skin effect", IEEE MTT-S
1996. Touchstone File Format Specification 1.1, EIA/IBIS Open Forum, 2002.
