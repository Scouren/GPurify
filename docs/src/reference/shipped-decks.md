# Shipped decks

GPurify carries four decks for open process design kits. Name one with `--deck` and GPurify
builds it in, with no file to read. Each deck's source file is in the repository under `pdks/`,
with the sources of every number in its header.

| Name | Process | Grid | Design rules | Electrical rules | Device models |
|---|---|---|---:|---:|---:|
| `sky130` | SkyWater SKY130, 130 nm, five aluminium metals | 5 nm | 379 | 40 | 27 |
| `gf180mcu` | GlobalFoundries GF180MCU, 180 nm, 3.3 V, 5 V and 6 V | 5 nm | 843 | 59 | 38 |
| `ihp_sg13g2` | IHP SG13G2, 130 nm SiGe BiCMOS | 5 nm | 586 | 49 | 12 |
| `asap7` | ASAP7, predictive 7 nm FinFET | 1 nm | 238 | 4 | 8 |

The rule counts are the rule lines a `drc` run and an `erc` run report with the deck. `asap7` is
also accepted under its old name, `generic_finfet`.

A shipped name always means the shipped deck, even when a file of that name is in the working
directory. To read the file instead, give a path: `--deck ./sky130`.

The `sky130`, `gf180mcu` and `ihp_sg13g2` decks declare or ignore every layer of the foundry's own
layer list, so a layout drawn with the kit's layers always loads. Where a layer belongs to rules
or devices the deck lacks, an [`unwritten`](deck/layers.md#layers-with-rules-the-deck-lacks) line
names them, and a run on a layout that draws the layer is refused by that name instead of reading
as clean. The standard cells of `sky130_fd_sc_hd`, `gf180mcu_fd_sc_mcu7t5v0` and `sg13g2_stdcell`
all run with the decks as shipped. A cell checked alone still fails the rules it meets only among
its neighbours, such as the distance to a tap and the metal density.

Every shipped deck takes its rule ids from the foundry's manual, so a violation of `m1.1` is rule
m1.1 in that manual. Where one manual rule needs two checks, the second carries a suffix that says
what it covers, such as `<id>.notch` for the notch half of a spacing rule.

## sky130

SkyWater SKY130 (`sky130A`), the five-metal aluminium back end.

**Sources.** The SKY130 periphery rules and GDS layer map from google/skywater-pdk; the efabless
MPW precheck KLayout deck for the MiM capacitor numbers and derived layers; the SKY130 antenna rules,
table Ig; the open_pdks Magic technology file for layer heights, contact resistance and
capacitance; the SKY130 parasitic tables; the `sky130_fd_sc_hd` technology LEF for
electromigration limits and maximum density; Cadence's SKY130 rule manual of 22 July 2025 for
rules the periphery table leaves unclear; SkyWater's KLayout deck `sky130A_mr.drc` (release
2025.11.17) for the rules the periphery table lacks.

**Covers.**

- Design rules for every drawn layer from deep n-well to `met5`, the MiM capacitors, the pad and
  nitride seal, high-voltage (`hvi`) rules, grid and angle rules, butting-edge rules.
- The SRAM core's own widths, spaces and enclosures inside `areaid.ce` (`.core` ids), and the
  periphery's spacing over its edge (`.cross` ids).
- Seal-ring cuts: a ring's cut is one closed ring, held to its width, and allowed only inside
  `areaid.seal`; every other cut is a box.
- Thick oxide, redistribution metal, the 20 V p-well extension's width and space, and the layers
  the foundry prohibits (`tunm`, `rdl`, `areaid.moduleCut`).
- Antenna ratios (table Ig), electromigration limits per metal and via, and the operating voltage
  of each transistor family.
- Connectivity from the wells to `met5`, with the substrate as a net.
- 31 device models in 36 `device` statements (each n-channel transistor model is recognised
  twice, over the substrate and over an isolated p-well): the 1.8 V and 5 V transistors and their
  low- and high-threshold variants, the ESD transistors, poly, diffusion and local-interconnect
  resistors, the `short` resistor, varactors, MiM capacitors and the p-well and
  n-well diodes.
- A parasitic stack for every conductor and contact, from diffusion to `met5`.
- Resistor mismatch coefficients for the precision poly resistors.

**Does not cover.**

- The whole SRAM core: a rule the foundry gives no core number applies there at its periphery
  number, `poly.c2` is not written, and a layout that draws `areaid.ce` is refused by
  `core.unwritten`.
- The copper back end and its rules (`ct.irdrop` and `via.irdrop` among them).
- Recommended density rules (`m1.pd.1` to `m4.pd.1`, `x.18`) and the waffle-drop window rules.
- The `hv.*` voltage-tag rules, `vhvi.3` to `vhvi.7`, `pwres.*`, `photo.*`, `denmos.*`, `depmos.*`,
  `extd.*`, `uhvi.*`, `vpp.*`, `mf.*`, `indm.*`, the frame and seal-ring rules `x.12`, `x.15a`,
  `x.19` and `x.23c`, and the pin rules `x.5` and `x.20`: a layout that draws one of their layers is refused.
- Rules on shapes no layer marks, which a run cannot name: `dnwell.6`, `difftap.13` and `poly.16`
  (RF transistors the manual lists elsewhere), `poly.X.1` (its table of W and L is not public),
  `x.24` (the `condiode` label) and `hv.nwell.1` (the `shv_nwell` label).
- `x.29`, an nfet inside deep n-well, is checked with the deck's switch `nfet_in_dnwell` on.
- The bipolar transistors, the 20 V devices, the native transistors and the
  metal resistors have no recogniser. VPP capacitors are fixed cells with no marker layer.
- A `short` marker on poly or local interconnect splits the net, as in `sky130_fd_sc_hd__conb_1`,
  and the split is a resistor of model `short`. On `met1` to `met5` the split is not recognised.
- Latch-up guard rings: the periphery rules give no guard-ring width or tap distance.

## gf180mcu

GlobalFoundries GF180MCU, 1P6M with a 9 kÅ top metal and MiM option B between Metal5 and
MetalTop: stack option 16 of the design manual.

**Sources.** The GF180MCU design manual from google/gf180mcu-pdk (layer map, rule tables 10 to 28,
55 and 56, device list, electromigration table); the GF180MCU KLayout DRC and LVS decks for rule
ids, derived layers and device recognition; the fossi-foundation KLayout DRC deck and its unit test
structures; the GF180MCU analog specifications for conductor thickness, dielectric constant and
sheet resistance; the open_pdks Magic technology file.

**Covers.**

- Design rules for every drawn layer from DNWELL to MetalTop and the MiM capacitor. Where the
  manual gives a 3.3 V and a 5 V limit, the rule id carries `_3.3V` or `_5V`, as the KLayout
  deck names them. The 3.3 V limit applies to every shape and the 5 V limit to shapes touching
  `Dualgate`.
- The LDMOS, high-resistance poly, OTP, eFuse, SRAM and scribe-line sections, metal slots, dummy
  fill, density and the MiM capacitor, `MIMTM.11` included.
- Antenna ratios, electromigration at 85 °C, latch-up rules (tables 55 and 56), butted-diffusion,
  end-of-line and guard-ring rules. The [ESD tables](erc/esd.md) are a recommended set, off by
  default.
- 40 device models: the 3.3 V, 5 V and 6 V transistors, the native 6 V transistor, the salicide-blocked
  ESD transistors, eight MOS capacitors, four diodes, the diffusion, well, poly and metal
  resistors, and the MiM capacitor. The layout does not show which MiM dielectric the process run has, so the deck's
  `mim_option` line says it: `cap_mim_2f0fF` as shipped, the foundry's own default. For a run at 1 or
  1.5 fF/µm², copy the deck and write there one of the two other tuples its comment gives. A netlist
  of another option than the deck's is a model mismatch that prints both names.
- A parasitic stack from diffusion to MetalTop.

**Does not cover.**

- Another metal stack: the deck describes option 16 only.
- The 30 kÅ top metal (`MT30.*`).
- The fuse-window, MTP and EEPROM rules.
- The vertical bipolar and asymmetric LDMOS transistors, the eFuse, the inductors, the Schottky and
  Zener diodes and the RF transistors. The deck's `unwritten` lines name each, and a layout that draws one is refused.
- Electromigration lifetime and absolute maximum device voltages, which the open manual does not
  state.

## ihp_sg13g2

IHP SG13G2, 130 nm SiGe BiCMOS with 1.2 V and 3.3 V CMOS, five thin and two thick aluminium
metals.

**Sources.** The SG13G2 layout rules, revision 0.4; the SG13G2 process specification, revision
1.2, for supply voltages, sheet and via resistance, current limits, layer thickness, capacitance
and resistor matching; IHP's open KLayout DRC and LVS decks; the SG13G2 typical ITF file; the
ngspice MOS mismatch models.

**Covers.**

- Design rules from the layout rules' tables, density and filler rules included: every check of
  IHP's KLayout decks, the spacings of wells on different nets among them. The recommended rules
  are warnings.
- Current limits and supply voltages from the process specification.
- 23 device models: the low- and high-voltage MOS transistors, the ESD diodes, isolated ones
  included, and clamps, the antenna diodes, the `pnpMPA` bipolar transistor, the MiM and MOS
  capacitors, and the `rsil`, `rppd` and `rhigh` resistors.
- A parasitic stack from the diffusion contacts to TopMetal2, and MOS mismatch coefficients.

**Does not cover.**

- Metal-to-metal area capacitance beyond Metal1 to substrate, and electromigration lifetime:
  the process specification gives neither in a form the deck states.
- The `ntap1` and `ptap1` ties as devices: a layout with one is refused by name in LVS. Such a tie
  joins its well, as in IHP's DRC deck.
- LVS joins n-wells through drawn nBuLay, as the silicon does; IHP's LVS deck does not, so a pair
  it keeps apart is one net here. To compare as IHP's does, take a copy of the deck and write
  `layer nbl_tie = (nbl not nbulay) and nwell`.
- Densities are taken over prBoundary, else EdgeSeal.boundary, else the box of everything drawn, as
  IHP's density deck takes them. A cell checked alone is then a die of its own and breaks the minimum
  densities; leave them out with `--skip-rule`, one per rule (`--skip-rule M1.j`).
- The spaces beside wide metal at 45°: `M1.e` to `M5.e`, `M1.f` to `M5.f` and `TM2.bR` refuse by name
  on a metal with a 45° side, where IHP's deck measures them. `M1.i` to `M5.i` hold the space of the
  `.e` rules there; nothing holds the 0.6 µm of `.f` or the 5 µm of `TM2.bR`.
- `well_bias`: no rule yet, and no check of IHP's decks asks for one.
- The number of gate fingers `ng` of a transistor, which the kit's netlists state: LVS compares the
  whole width.
- `scr1`, `isolbox`, `rfmos`,
  `SVaricap`, the Schottky diode, the npn13G2 bipolar transistors and the metal
  resistors have no recogniser. A pad protected only by an unrecognised device is reported
  unclamped.
- The seal ring's density rules and the TSV option.

## asap7

ASAP7, the predictive 7 nm FinFET PDK from Arizona State University and ARM. No fab builds it.

**Sources.** The ASAP7 design rule manual, PDK release 1p7, and its layer map; the BSIM-CMG model
cards; the `asap7sc7p5t` standard-cell CDL; the ASAP7 paper in the Microelectronics Journal (2016);
the OpenROAD-flow-scripts RC settings and OpenRCX extraction rules.

**Covers.**

- Design rules from the manual's tables 3.1 to 3.19.
- Eight transistor models (`nmos` and `pmos`, each in `lvt`, `rvt`, `slvt` and `sram`),
  recognised and sized by fin count (`nfin`). LVS matches the OpenROAD-flow-scripts ASAP7 standard
  cells against their CDL.
- Metal and via resistance and metal capacitance for M1 to M9.

**Does not cover.**

- Resistance for the middle of line (the gate, `LIG`, `LISD`, the diffusion and their contacts):
  no public source gives one. PEX on a layout that draws them is refused, naming the layer, and so
  is the IR-drop solve.
- Directional spacing between two layers, extension and net spacing at their stricter limit: the
  deck language gives these no direction, so such a pair of horizontal and vertical limits is one
  rule at the smaller limit. It flags only real violations and misses the stricter direction. A
  directional width, spacing between one layer's edges, enclosure or pitch is checked at both
  limits, the stricter one on chosen edges (`width(L.edges().vertical())`).
- Track and alignment rules, multi-patterning colour spacing, the 13.5 nm SRAM rules (off the
  1 nm grid), and antenna, density, electromigration, reliability, ESD and latch-up limits, which
  the manual does not state.

## Related

- [Choose a deck](../how-to/choose-a-deck.md)
- [Deck language](deck/README.md)
