# GPurify current capabilities and self-declared gaps (repository audit)

Audit basis: local repository `/home/user/GPurify` at HEAD `d6c94b9` (commit date 2026-11-02; working tree clean apart from `research_notes/`), read on 2026-12-10. Read-only: nothing was built or run, so every statement below is what the files say, not a measured behaviour. Convention: **(stated)** = written in the catalog, docs, README or a deck; **(source)** = read from `src/`, `tests/`, `build.zig` or CI files. Catalog rows are cited by their line in `tests/check-catalog.tsv` (line 1 is the header). Link targets are absolute local paths.

Global caveats a writer should carry:
- The repository is a Zig port of a Rust original; many catalog notes still cite Rust-era artefacts (`tests/drc_octilinear.rs`, `crates/...`, docs "in git history"), and AGENTS.md describes work "while siblings are mid-port" — [AGENTS.md](/home/user/GPurify/AGENTS.md). The catalog's `oracle` column therefore records the intended oracle set; the README says several tool differentials have not been run against this build (see "Comparisons").
- The catalog's oracle codes (FR, TX:KL, MR, SY, BM, SE, CF, NV) have no legend in the tree; `docs/testing-plan.md`, `TESTING.md` and `ARCHITECTURE.md`, which AGENTS.md cites, do not exist at HEAD — [AGENTS.md](/home/user/GPurify/AGENTS.md) lines 4, 23, 100.
- The CLI reports `tool_version = "0.1.0"` — [src/main.zig:29](/home/user/GPurify/src/main.zig).

## 1. Check catalog (tests/check-catalog.tsv): counts, what is implemented, and what each partial / missing / expressible row lacks

### Takeaway
The catalog has 265 rows: 164 implemented, 11 expressible, 89 partial, 1 missing. Almost every gap is self-attributed to one of four causes: (a) flat-only processing, (b) rule kinds that refuse non-rectilinear geometry, (c) LEF58 / Calibre / foundry semantics with no public definition, (d) models whose calibration values no open PDK publishes ("values deck-supplied").

### Cited Findings

**Counts (recomputed from the TSV; they equal the README table).**

| Domain | Implemented | Expressible | Partial | Missing | Total |
|---|---:|---:|---:|---:|---:|
| DRC | 56 | 6 | 44 | 0 | 106 |
| LVS | 33 | 1 | 15 | 1 | 50 |
| ERC | 64 | 4 | 14 | 0 | 82 |
| PEX | 9 | 0 | 8 | 0 | 17 |
| Flow | 2 | 0 | 8 | 0 | 10 |
| Total | 164 | 11 | 89 | 1 | 265 |

— [tests/check-catalog.tsv](/home/user/GPurify/tests/check-catalog.tsv); [README.md:95-101](/home/user/GPurify/README.md)

- "Expressible" means the check has no rule kind of its own but can be written with general deck operations — [README.md:103-104](/home/user/GPurify/README.md)
- A test checks that every catalog row has exactly one documentation entry carrying the row's status (stated) — [README.md:145-146](/home/user/GPurify/README.md)
- Per-category counts (impl / expr / partial / missing). DRC: chip 1/1/3/0, cut 7/0/3/0, density 4/2/1/0, device 3/0/0/0, dfm 1/0/7/0, dimension 8/1/5/0, infra 2/0/2/0, integrity 6/0/2/0, mpt 3/2/2/0, net 5/0/2/0, overlay 12/0/5/0, spacing 4/0/12/0. LVS: compare 9/0/2/0, device 3/1/7/0, equiv 6/0/1/0, extract 4/0/2/0, netlist 4/0/1/0, reduce 7/0/2/1. ERC: antenna 11/2/2/0, classic 9/0/0/0, em 11/0/3/0, esd 9/1/4/0, latchup 9/1/1/0, perc 2/0/2/0, planarity 1/0/0/0, voltage 12/0/2/0. PEX: accuracy 3/0/4/0, c 1/0/2/0, l 1/0/0/0, output 3/0/2/0, r 1/0/0/0. Flow: waiver 1/0/0/0, staged 1/0/1/0, soc 0/0/2/0, ide/custom/fill/fix/debug 0/0/1/0 each — [tests/check-catalog.tsv](/home/user/GPurify/tests/check-catalog.tsv)

**What is implemented (summary by domain; ids are catalog rows).**
- DRC implemented (56): off-grid, acute angle, polygon validity, rectangle/square-only, forbidden layer, label/pin rules (DRC-001, 003-007); min/max width, channel W/L, exact cut size, cut classes, min area, hole area, aspect ratio (010-014, 017, 019, 022); same-layer spacing, notch, wide-metal spacing, PRL spacing table (023-026); enclosure (all sides, two opposite sides, max, non-coincident), extension, overlap, inter-layer spacing, containment, count, forbidden overlap, gate-shape rules, contains-rectangle (040, 041, 044-050, 052, 054, 130); cut-to-cut, centre-to-centre, array spacing, bar-cut spacing, via stacking, metal-width via map, cut-area conservation / XOR (060-062, 064, 065, 067, 068); global, windowed, per-region and waffle-window density (070-072, 076); same/different-net spacing, voltage-dependent spacing, HV tag propagation, tap per well, labelled-net shorts (080, 082, 083, 085, 086); device-family rules, per-chip counts, region/cell exemptions (090-092); multi-patterning odd-cycle colouring, MP error taxonomy with anchors, per-colour density balance (100, 101, 104); recommended rules as warnings (110); derived layers and edge-layer ops (120, 122); inter-die bump alignment (129) — [tests/check-catalog.tsv L2-L107](/home/user/GPurify/tests/check-catalog.tsv)
- LVS implemented (33): label/port consistency, soft connections, malformed device, floating nets (LVS-001, 003, 004, 006); device/net/pin/model/parameter mismatches, symmetric matching, verdict classes, undeclared parameter (011-016, 018-020); swappable pins, asymmetric devices, net-name seeding, ignored classes and parasitic filters, shorted-dummy removal, split gates (030-032, 034, 035, 077); parallel MOS, series MOS, R series/parallel, C/diode/BJT parallel, bulk-equality, m/nf folding, strict/relaxed topology (040, 041, 043-046, 049); diode A/P, count/parameter-range limits, FinFET nfin (063, 068, 076); SPICE/CDL, Spectre, hierarchical-reference flattening, structural Verilog (070-072, 075) — [tests/check-catalog.tsv L108-L157](/home/user/GPurify/tests/check-catalog.tsv)
- ERC implemented (64): antenna PAR, side-area, CAR, cut accumulation, subtractive and additive diode credit, PWL limits, with/without-diode limits, MIM victim, oxide classes, substrate-shorted exemption (A1-A8, A11-A13); CMP/planarity (B1); ESD pad path, clamp sizing, exposed devices, cross-domain, ground coupling, P2P discharge-path resistance, pulse current density, parasitic paths, clamp-to-pad resistance (C1-C7, C10, C14); latch-up tap distance and variants, guard rings, ring bias, ring resistance, native-device ring, forward diode, shared well (D1, D1a, D1b, D2-D4, D7-D9); EM DC per width / per cut / banded, Black derating, lifetime, Blech, RMS/peak, static IR drop, PDN integrity, per-segment PDN EM, thermal/statistical EM (E1-E10, E13); voltage propagation, gate-oxide and drain-source overstress, TDDB/BTI/HCI lifetime, level shifter, isolation, undriven gates, domain crossing, HV tag consistency, voltage spacing, well bias, IMD field (F1-F3, F5-F13); floating gate/well, multiple drivers, supply short, soft connection, unconnected pin, tie-high/low, combinational loops, supply path (G1-G9); static leakage in power-down, fanout (H1, H4) — [tests/check-catalog.tsv L158-L239](/home/user/GPurify/tests/check-catalog.tsv)
- PEX implemented (9): sheet/via R (001), area+fringe C to substrate (002), partial self/mutual L (004), field-solver reference for selected nets (005), multi-corner (006), reduction modes (008), PEX netlist diff (009), SPEF (010), route-level extraction from LEF/DEF (014) — [tests/check-catalog.tsv L240-L253](/home/user/GPurify/tests/check-catalog.tsv)
- Flow implemented (2): geometric waivers (FLOW-001), staged runs (FLOW-002) — [tests/check-catalog.tsv L257-L258](/home/user/GPurify/tests/check-catalog.tsv)
- Even "implemented" rows carry limits in their notes, e.g. DRC-017 "LEF58_AREA exceptions (EXCEPTMINWIDTH, EXCEPTRECTANGLE, ...) are not modelled"; DRC-062 "ADJACENTCUTS EXCEPTSAMEPGNET is not modelled (fails closed)"; DRC-049 sky130 via.13 not written; ERC-E8 "One feed point per supply"; ERC-C7 "no waveform, no self-heating"; ERC-H4 fanout counts gates only; PEX-008 "No series-resistance merging (OpenRCX -max_res)" — [tests/check-catalog.tsv L16, L56, L47, L206, L180, L239, L247](/home/user/GPurify/tests/check-catalog.tsv)

**DRC rows not implemented (44 partial, 6 expressible) — what the notes say is lacking.**

Integrity
- DRC-002 allowed edge angles (partial): 45° and any-angle layers are measured only by min_width, notch, min_spacing, min_spacing_diff, min_area, min_enclosed_area, min_edge_length, forbidden, must_be_inside, must_contain, min_enclosure, noncoincident_enclosure (and, at 45° only, asymmetric/adjacent enclosure on rectangular inner shapes). "Every other geometric kind still records Refused on a 45-degree layer (max_width, cut_size, the end-of-line, run-length, corner, wide and table spacings, net_spacing, cheesing, density, full_width, max_enclosure, an enclosure with a wire band, extension, overlap, tap distance, multi-patterning and edge kinds among them)" — [catalog L3](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-124 layout input exceptions (partial): each malformed-input case has one fixed answer in the GDS reader; "Missing: Calibre's grading, each case an error or a warning by the deck's choice: a refusal stops the run with no report, and a spike or a magnified placement is read without a note" — [catalog L101](/home/user/GPurify/tests/check-catalog.tsv)

Dimension
- DRC-015 allowed width set (partial): missing LEF58 WIDTHTABLE fracture into rectangles, WRONGDIRECTION, ORTHOGONAL; ASAP7 M4.W.3/W.4 — [catalog L14](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-016 wrong-direction width/spacing (partial): missing the LENGTH qualifier and negative PRL — [catalog L15](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-018 maximum area (expressible): `forbidden(L.with_area(> A))` — [catalog L17](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-020 min step / jog (partial): missing LEF58_MINSTEP CONVEXCORNER, CONCAVECORNER and second length, MINBETWEENLENGTH with EXCEPTSAMECORNERS, NOADJACENTEOL without MINADJACENTLENGTH — [catalog L19](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-021 feature length (partial): a bent feature's length along its path is not measured (no public definition) — [catalog L20](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-125 protrusion width (partial): only `LENGTH 0`; a positive LENGTH is missing — [catalog L102](/home/user/GPurify/tests/check-catalog.tsv)

Spacing (12 of 16 rows partial)
- DRC-027 two-widths table: missing negative PRL, LEF58_SPACINGTABLE WRONGDIRECTION, SAMEMASK, EXCEPTEOL, EXCEPTWITHIN — [catalog L26](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-028 influence spacing: missing stub-width RANGE and SPACINGTABLE INFLUENCE; over-holds slightly near a wide corner — [catalog L27](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-029 end-of-line spacing: missing OTHERENDWIDTH, EQUALRECTWIDTH, EXACTWIDTH, SAMEMASK, EXCEPTEXACTWIDTH, FILLCONCAVECORNER, WITHCUT, TOCONCAVECORNER, TONOTCHLENGTH, ENDTOEND cut spaces and wrong-direction extension, WITHIN wrong-direction, PARALLELEDGE PRL, SAMEMETAL, NONEOLCORNERONLY, PARALLELSAMEMASK; two documented differences from TritonRoute — [catalog L28](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-030 EOL keep-out / extension: missing LEF58_EOLKEEPOUT CLASS; exemption per figure where TritonRoute exempts per maximal rectangle — [catalog L29](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-031 tip-to-tip by width class: missing ASAP7 M4.S.4 — [catalog L30](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-032 corner spacing: missing CONCAVECORNER, the WIDTH table, SAMEMASK, CORNERONLY, EXCEPTJOGLENGTH, EXCEPTSAMENET/SAMEMETAL; "sky130 poly.4 over-reports" — [catalog L31](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-033 forbidden spacing: missing MINSPANLENGTH/MAXSPANLENGTH, LEF58_FORBIDDENSPACING WIDTH/WITHIN/TWOEDGES, preferred direction — [catalog L32](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-034 maximum spacing: only the cut form (LEF58_MAXSPACING as OpenROAD's router reads it); "A maximum spacing between wires on a routing layer has no public source" — [catalog L33](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-035 pitch / on-track: "track grids (LEF PITCH, LEF58_PITCH, LEF58_RIGHTWAYONGRIDONLY) are missing" — [catalog L34](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-036 span-length table: missing ORTHOGONAL — [catalog L35](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-037 bent / 45° features: "every other geometric kind records Refused on a non-rectilinear layer" — [catalog L36](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-038 diagonal width/spacing: "LEF DIAGWIDTH/DIAGSPACING as separate limits for diagonal edges are not a kind" — [catalog L37](/home/user/GPurify/tests/check-catalog.tsv)

Overlay
- DRC-042 end-cap / adjacent-side enclosure: LEF58_ENCLOSURE EOL not checked — [catalog L40](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-043 width-dependent enclosure: LEF's "only needs to meet one of the rules" among several rows is "not expressible: each row is held on its own"; LEF58_ENCLOSURETABLE missing — [catalog L41](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-051 butting edges: "Edge enclosure misses diagonal gaps"; the doc entry adds it "can pass a layout a sign-off deck would flag" — [catalog L49](/home/user/GPurify/tests/check-catalog.tsv); [docs/src/reference/drc/overlay.md, DRC-051](/home/user/GPurify/docs/src/reference/drc/overlay.md)
- DRC-053 exact alignment: ASAP7 V1.M2.AUX.2 only; LEF58_SPACING EXACTALIGNED missing — [catalog L51](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-055 direction-dependent spacing: reads sky130 lvtn.3b as the KLayout deck does; Magic's reading differs, "a documented implementation difference" — [catalog L53](/home/user/GPurify/tests/check-catalog.tsv)

Cut
- DRC-063 cut-class spacing tables: "Class-pair SIDE/END cells only: the PRL second value, CENTERTOCENTER and CENTERANDEDGE cells, SAMENET/SAMEMETAL and LAYER tables, EXACTALIGNEDSPACING and LEF SPACINGTABLE ORTHOGONAL are missing" — [catalog L57](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-066 minimum cut / redundant via: missing LEF58_MINIMUMCUT AREA, SAMEMETALOVERLAP, FULLYENCLOSED — [catalog L60](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-126 cut keep-out zone: missing EXTENSION without ENDEXTENSION, SPIRALEXTENSION, EXCEPTEXACTALIGNED; a square class is refused — [catalog L103](/home/user/GPurify/tests/check-catalog.tsv)

Density
- DRC-073 fill geometry and DRC-074 no-fill regions (expressible, empty notes) — [catalog L66-L67](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-075 wide-metal slotting (partial): GF180 MSLOT.4b and MSLOT.6 "not definable from public sources" — [catalog L68](/home/user/GPurify/tests/check-catalog.tsv)

Net-aware
- DRC-081 net spacing between layers / wells: sky130 nwell.7, vhvi.8 need wells as nets "which no shipped deck connects"; text tags not read; shipped sky130 deck does not carry hvnwell.8 / hv.nwell.1 — [catalog L71](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-084 floating interconnect / must-join: sky130 x.22 exemption labels and areaid.stdcell exclusion not read; "LEF itself is not read" for MUSTJOINALLPORTS — [catalog L74](/home/user/GPurify/tests/check-catalog.tsv)

Chip
- DRC-095 seal ring: missing the conditional partnum rule (x.27) — [catalog L80](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-096 pads / bumps / pillars / CUP (expressible, empty note; docs: "there is no pad-specific check") — [catalog L81](/home/user/GPurify/tests/check-catalog.tsv); [docs/src/reference/drc/chip.md](/home/user/GPurify/docs/src/reference/drc/chip.md)
- DRC-097 frame / die / cell-name rules: missing "the pcell rules x.26-x.27 (per placement, not per shape)" — [catalog L82](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-127 cell edge-type spacing: entries with EXCEPTNONFILLERINBETWEEN, OPTIONAL, SOFT, EXACT and a DEFAULT type not checked; "a differential against [OpenROAD] is not yet written" — [catalog L104](/home/user/GPurify/tests/check-catalog.tsv)

Multi-patterning
- DRC-102 pre-coloured mask spacing: PARALLELSAMEMASK not definable from public sources — [catalog L85](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-103 stitch legality (expressible): "line-end, corner and via stitch bans are not public" — [catalog L86](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-105 trim / cut-metal (expressible): "TRIMMETAL's further rules are not public" — [catalog L88](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-128 SADP/SAQP legality: "Not checked: the trim mask's own width and space and overlay on feature edges ..., bent lines, SAQP (only Toshiba's grid colouring is public), any foundry's values (ASAP7 states none)" — [catalog L105](/home/user/GPurify/tests/check-catalog.tsv)

DFM (7 of 8 partial)
- DRC-111 DFM scoring: only space, width, enclosure; no cell-level scores; scoring curve is "GPurify's reading" — [catalog L90](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-112 critical area: shorts only; "Missing: opens (a defect cutting a wire), and nets rather than figures" — [catalog L91](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-113 litho / CMP hotspots: only a density-step and first-order CMP thickness model; "Litho hotspots (aerial-image, process-window simulation) and a full CMP topography simulation need a foundry's calibrated optical, resist and polish models, which no open PDK publishes" — [catalog L92](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-114 pattern matching: exact single-layer patterns in eight orientations; "Missing: ranged (fuzzy) edges and multi-layer patterns" — [catalog L93](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-115 equation-based DRC: only as a compiled custom rule; "the text deck has no expression language, so a text deck cannot state one" — [catalog L94](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-116 curvilinear / all-angle: 12 kinds measure any-angle edges exactly; "Missing: every other geometric kind refuses such a layer ...; no tolerance option (an all-angle check is exact, not within a tolerance); true curves (GDSII has none; a curve arrives as a polygon)" — [catalog L95](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-117 via redundancy scoring: "Missing: via doubling itself, a layout edit" (the separate `enhance` command adds second cuts, FLOW-009) — [catalog L96](/home/user/GPurify/tests/check-catalog.tsv)

Rule infrastructure
- DRC-121 selections: "No selection by net: derived layers are computed before nets are extracted" — [catalog L98](/home/user/GPurify/tests/check-catalog.tsv)
- DRC-123 hierarchical processing: "Flattened at load ...; a scale issue, not correctness. Hierarchical processing (KLayout deep mode) needs per-cell rule evaluation with context-dependent interactions; a design is in the X2 report" — [catalog L100](/home/user/GPurify/tests/check-catalog.tsv)

**LVS rows not implemented (15 partial, 1 missing, 1 expressible).**
- LVS-002 implicit joins (partial): same-label shapes joined only with `lvs connect_implicit` / `connect_explicit`; "LEF58_MUSTJOINALLPORTS is not read" — [catalog L109](/home/user/GPurify/tests/check-catalog.tsv)
- LVS-005 short isolation (partial): shortest path only, "not every route"; "Opens are not isolated" (no LVS ISOLATE OPENS equivalent) — [catalog L112](/home/user/GPurify/tests/check-catalog.tsv)
- LVS-010 hierarchical compare (partial): reference flattened and compared device by device; "there is no per-cell matching and no circuit-mismatch report naming a cell"; no cell-correspondence list; references above 2²⁸ flat elements or 1024 levels refused — [catalog L114](/home/user/GPurify/tests/check-catalog.tsv)
- LVS-017 subcircuit instance unpaired (partial): "Instances are not paired as units: a partly unpaired instance is not named, the layout has no instances to name (it is flattened on reading)" — [catalog L121](/home/user/GPurify/tests/check-catalog.tsv)
- LVS-033 black boxes (partial): `lvs blackbox "pattern"`; missing unlabelled pins, membership is by bounding-box extent (a parent device inside the box is taken for the box's), undefined reference subcircuit refused, at most 256 pins — [catalog L128](/home/user/GPurify/tests/check-catalog.tsv)
- LVS-042 semi-series MOS (**missing**, the only missing row): no public definition found — [catalog L133](/home/user/GPurify/tests/check-catalog.tsv)
- LVS-047 logic-gate recognition (partial): series/parallel groups only (INV/NAND/NOR); "AOI/OAI groups in another order still mismatch"; different sizes never merge; off by default — [catalog L138](/home/user/GPurify/tests/check-catalog.tsv)
- LVS-048 filter unused devices (partial): options ae, af, ag, c, u; missing K, P, Q (paths to pads) and unlisted options — [catalog L139](/home/user/GPurify/tests/check-catalog.tsv)
- LVS-060 MOS parameters (partial): W/L from the marker bounding box; AS/AD/PS/PD "not measured where drawn in pieces"; refused in series merges — [catalog L141](/home/user/GPurify/tests/check-catalog.tsv)
- LVS-061 resistor (partial): "A bent body reads its bounding box" — [catalog L142](/home/user/GPurify/tests/check-catalog.tsv)
- LVS-062 capacitor (partial): area/perimeter only, "No w/l" — [catalog L143](/home/user/GPurify/tests/check-catalog.tsv)
- LVS-064 BJT (partial): "no NE or multi-emitter"; sky130 bipolars have no recogniser — [catalog L145](/home/user/GPurify/tests/check-catalog.tsv)
- LVS-065 inductor (partial): fixed deck value per recogniser; "Not extracted: a spiral's own geometry (turns, track width, spacing, diameter ...) and an inductance computed from it" — [catalog L146](/home/user/GPurify/tests/check-catalog.tsv)
- LVS-066 flavour by implant marker (expressible) — [catalog L147](/home/user/GPurify/tests/check-catalog.tsv)
- LVS-067 subcircuit-modelled devices (partial): missing parameters of a cell recognised by name, Spectre instances of a defined subcircuit as a device model, recognition by drawn topology — [catalog L148](/home/user/GPurify/tests/check-catalog.tsv)
- LVS-073 3D / system LVS (partial): bumps must be rectangles and all dies on one grid; "3D extraction (PEX-015) [is] not checked" — [catalog L153](/home/user/GPurify/tests/check-catalog.tsv)
- LVS-074 LDE parameters (partial): SA/SB and SCA/SCB/SCC measured; "Missing: SD (finger spacing within one instance ...), a gate that is no rectangle, OD or well holes (read solid)"; no open PDK deck states the layers — [catalog L154](/home/user/GPurify/tests/check-catalog.tsv)

**ERC rows not implemented (14 partial, 4 expressible).**
- ERC-A9 min protection-diode size, ERC-A10 diode well legality (expressible) — [catalog L166-L167](/home/user/GPurify/tests/check-catalog.tsv)
- ERC-A14 hierarchical / macro-pin antenna (partial): "Not done: DEF top-down ANTENNAPIN* values ..., and the ANTENNAMODEL OXIDE2-OXIDE4 values"; a LEF CAR that already counts the pin layer double-counts (over-report) — [catalog L171](/home/user/GPurify/tests/check-catalog.tsv)
- ERC-A15 fix hint (partial): no hint where the ratio moves with the diode (gf180 ANT.16 rows) or where the router places the diode — [catalog L172](/home/user/GPurify/tests/check-catalog.tsv)
- ERC-C8 ESD window (partial): "Not modelled: each protected device own terminal voltages ..., a snapback clamp trigger (Vt1) before it conducts, one voltage per row for every clamp" — [catalog L181](/home/user/GPurify/tests/check-catalog.tsv)
- ERC-C9 CDM (partial): "The bus inductance a CDM discharge sees is not checked" — [catalog L182](/home/user/GPurify/tests/check-catalog.tsv)
- ERC-C11 ESD device geometry (expressible) — [catalog L184](/home/user/GPurify/tests/check-catalog.tsv)
- ERC-C12 package / 2.5D / 3D ESD (partial): "Path existence only: no resistance, current, clamp size or CDM level; ... package R, L and C not modelled" — [catalog L185](/home/user/GPurify/tests/check-catalog.tsv)
- ERC-C13 system-level ESD (partial): path existence only; robustness "needs simulation, not a layout" — [catalog L186](/home/user/GPurify/tests/check-catalog.tsv)
- ERC-D5 voltage-aware aggressor/victim (partial): off-chip over/undershoot stays a pad selection; whole victim polygon held to the limit — [catalog L194](/home/user/GPurify/tests/check-catalog.tsv)
- ERC-D6 HV latch-up between pockets (expressible): "TR18-02 §3.3's pocket-to-pocket rules were not read" — [catalog L195](/home/user/GPurify/tests/check-catalog.tsv)
- ERC-E11 dynamic / vectorless IR (partial): all loads switch in phase once; "an RC grid with no package, bump or wire inductance (L di/dt), and one feed point per supply" — [catalog L209](/home/user/GPurify/tests/check-catalog.tsv)
- ERC-E12 stress voiding / slotting (partial): slot-required only; "No public rule limits vias landing on wide metal, so that part has no definition" — [catalog L210](/home/user/GPurify/tests/check-catalog.tsv)
- ERC-E14 simulation-driven EM/IR (partial): reads only an `espice-emir/1` current file; "A terminal loads its device's tap, not its own terminal shapes, and each net is fed at one point"; refused without reference, on an unmatched instance/net, or a black box — [catalog L212](/home/user/GPurify/tests/check-catalog.tsv)
- ERC-F4 HCI flag (partial): bi-directional NMOS case only; no static stress condition — [catalog L216](/home/user/GPurify/tests/check-catalog.tsv)
- ERC-F14 power-intent connectivity (partial): "Not checked: retention cells ..., always-on cells in a switched domain, standard cells on the virtual rather than the real net ... UPF itself is not read" — [catalog L226](/home/user/GPurify/tests/check-catalog.tsv)
- ERC-H2 analog constraints (partial): identical units, parallel channels, common centroid only; "Not checked: MP.7 anti-parallel current ..., dummies (MP.4), identical surroundings and STI context (MP.5, MP.10), well-proximity distance, axis symmetry"; the deck's mismatch coefficients are read by no check yet — [catalog L237](/home/user/GPurify/tests/check-catalog.tsv)
- ERC-H3 netlist path checks (partial): "Not modelled: path definitions by other device types and pins, device property constraints, per-cell types and checks, device checks (-pinNetType)" — [catalog L238](/home/user/GPurify/tests/check-catalog.tsv)

**PEX rows not implemented (8 partial).**
- PEX-003 coupling C: field solve leaves out polarisation beyond its window; "No conformal dielectrics, no per-layer dielectric beside a wire; the closed forms see one permittivity per layer"; substrate is a grounded plane — [catalog L242](/home/user/GPurify/tests/check-catalog.tsv)
- PEX-007 process effects: only temperature-dependent R; "Not modelled: CMP thickness from pattern density, current-dependent via R, colour (mask-shift) effects ...; width- and spacing-dependent thickness and sheet R, layer etch, via-coverage R" — [catalog L246](/home/user/GPurify/tests/check-catalog.tsv)
- PEX-011 device-region (MEOL/FEOL) parasitics: one lumped gate-to-contact + gate-to-diffusion C per W; "Not done: trench-contact resistance and the gate resistance a gate contact's position sets" — [catalog L250](/home/user/GPurify/tests/check-catalog.tsv)
- PEX-012 metal fill: floating / grounded / ignored treatments; "Not done: virtual fill ..., and fill in the field solve" — [catalog L251](/home/user/GPurify/tests/check-catalog.tsv)
- PEX-013 substrate network: resistive layered-substrate solve; "Not done: junction and substrate capacitance ..., lateral doping, contact resistance, trench isolation; an axis of more than 1500 grid lines is refused" — [catalog L252](/home/user/GPurify/tests/check-catalog.tsv)
- PEX-015 3D-IC: TSV liner C and per-cut R only; "Not done: the depletion capacitance ..., TSV-to-TSV coupling through the silicon, micro-bumps, interposer wiring" — [catalog L254](/home/user/GPurify/tests/check-catalog.tsv)
- PEX-016 P2P resistance / coupling report: "Not done: current spreading across a wide shape (the chain model's), and coupling between points rather than nets" — [catalog L255](/home/user/GPurify/tests/check-catalog.tsv)
- PEX-017 simulator-ready netlist: "Refused: a layout failing LVS, black boxes, must-connect joins. Not done: LOD/WPE parameters on the cards" — [catalog L256](/home/user/GPurify/tests/check-catalog.tsv)

**Flow rows not implemented (8 partial).**
- FLOW-003 SoC integration: six LEF/DEF checks; "Not checked: macro synchronisation (a macro's own GDS against its LEF abstract)" — [catalog L259](/home/user/GPurify/tests/check-catalog.tsv)
- FLOW-004 interface DRC: "a block's own layout is not read (no hierarchical DRC; its abstract stands in)" — [catalog L260](/home/user/GPurify/tests/check-catalog.tsv)
- FLOW-005 in-design / live DRC: note is only "Shared-deck library (Philis) is the first step"; docs: "GPurify has no editor integration that checks as you draw" — [catalog L261](/home/user/GPurify/tests/check-catalog.tsv); [docs/src/reference/run-features.md, FLOW-005](/home/user/GPurify/docs/src/reference/run-features.md)
- FLOW-006 user-programmable rules: custom DRC rules are compiled functions; "ERC custom rules and a KLayout snippet per rule not yet"; docs: "There is no way to write a custom rule in the deck language or in a scripting language" — [catalog L262](/home/user/GPurify/tests/check-catalog.tsv); [run-features.md, FLOW-006](/home/user/GPurify/docs/src/reference/run-features.md)
- FLOW-007 fill insertion: square single-size grid fill; "Not done: timing-aware fill (SmartFill), staggered or multi-size fill, cover_density, density_balance and density_cmp targets, an OpenROAD density_fill differential" — [catalog L263](/home/user/GPurify/tests/check-catalog.tsv)
- FLOW-008 incremental / ECO: library call only, "with no command: the CLI keeps no run state. Not done: ERC, LVS and PEX, net_spacing ..., changed-nets-only scoping, stages, waivers and custom rules" — [catalog L264](/home/user/GPurify/tests/check-catalog.tsv)
- FLOW-009 layout enhancement: second cuts and strap widening; "Not done: new power straps or via arrays (power-grid insertion proper), wire spreading, timing-aware choices" — [catalog L265](/home/user/GPurify/tests/check-catalog.tsv)
- FLOW-010 result clustering: single-linkage distance clusters; "Not done: Vision AI's other signatures (shape, context, root cause)" — [catalog L266](/home/user/GPurify/tests/check-catalog.tsv)

### Inferences
- The catalog is scoped to "checks a signoff verifier is expected to handle" (README wording), so the 164/265 "implemented" share measures breadth of rule semantics, not capacity, hierarchy or foundry qualification; those live in only a handful of rows (DRC-123, LVS-010/017, FLOW-004/005/008).
- Most DRC `partial` rows in the spacing, cut and dimension categories are LEF58 router-rule qualifiers whose only public reading is OpenROAD's TritonRoute; the catalog treats "no public definition" as the reason for the gap rather than as planned work.
- "Values deck-supplied; no public deck states them" recurs on DFM, ESD, PEX-011/012/013/015, DRC-076, LVS-065/074: the mechanisms exist but ship with no calibrated numbers.

### Gaps
- The oracle-code legend (FR, TX, MR, SY, BM, SE, CF, NV) is not in the tree, so the strength of evidence per row cannot be graded from the repository alone.
- Rows marked `implemented` were not executed in this audit; whether each passes in the Zig build is asserted only by the README and CI badges.

## 2. Documented limits, refusals, unsupported inputs and known inaccuracies (docs/src)

### Takeaway
The docs describe a fail-closed tool: anything it cannot measure exactly is `refused` or `skipped`, and either outcome fails the run. The main documented limits are flat processing, refusal of non-rectilinear layers by most rule kinds, GDS-only layout (plus DEF+LEF), a single-feed-point power-grid model, and closed-form PEX with an opt-in field solver.

### Cited Findings
- Three outcomes per rule (`ran`, `skipped`, `refused`); exit 0 only when every selected check ran, no rule was skipped or refused, and no error was found — [docs/src/explanation/outcomes.md](/home/user/GPurify/docs/src/explanation/outcomes.md); [docs/src/reference/cli.md](/home/user/GPurify/docs/src/reference/cli.md)
- "GPurify refuses a layout that draws on a GDS layer the deck neither declares nor ignores" — [docs/src/explanation/outcomes.md](/home/user/GPurify/docs/src/explanation/outcomes.md)
- Non-rectilinear geometry: 45° edges are measured exactly; edges at any other angle are measured by `width`, `notch`, `space`, `area`, `hole_area`, `edge_length`; "Every other check refuses a layer that holds an edge which is not horizontal or vertical" — [docs/src/explanation/measuring.md:150-152](/home/user/GPurify/docs/src/explanation/measuring.md)
- Angled-edge booleans snap crossings to the grid; `.sized()` moves a 45° edge by `len·√2` along its normal, which differs from KLayout — [docs/src/reference/deck/layers.md, "Angled edges"](/home/user/GPurify/docs/src/reference/deck/layers.md)
- Refusals of angled layers named on individual pages: density rules (DRC-070/071/072), max enclosure, extension, overlap, gate corner, contains-rectangle, `.extended()`, antenna rows, floating well, `xor`, fill, PEX conductor layers — [docs/src/reference/drc/density.md](/home/user/GPurify/docs/src/reference/drc/density.md); [drc/overlay.md](/home/user/GPurify/docs/src/reference/drc/overlay.md); [erc/antenna.md](/home/user/GPurify/docs/src/reference/erc/antenna.md); [pex/resistance.md](/home/user/GPurify/docs/src/reference/pex/resistance.md); [how-to/compare-layouts.md](/home/user/GPurify/docs/src/how-to/compare-layouts.md)
- Hierarchy: "GPurify flattens the layout when it loads it ... only the run time and memory grow with the number of placements"; "GPurify has no hierarchical mode like KLayout's deep mode" — [docs/src/reference/drc/infrastructure.md, DRC-123](/home/user/GPurify/docs/src/reference/drc/infrastructure.md)
- CLI: no `--help`; a layout is "a GDS file, or a DEF file when its name ends in `.def`"; `fill`, `enhance` and `lib` take GDS only; an option a command has no use for is refused — [docs/src/reference/cli.md](/home/user/GPurify/docs/src/reference/cli.md)
- Report: text and JSON only for checks; the whole report is built before the first byte, so a failed run leaves stdout empty; deterministic bytes regardless of threads or backend — [docs/src/reference/report.md](/home/user/GPurify/docs/src/reference/report.md); [cli.md](/home/user/GPurify/docs/src/reference/cli.md)
- Deck language limits: "A deck has no include statement"; `let`, `for`, `if` only; loops cannot declare layers; every parameter is explicit and "nothing has a default"; at most 50 errors reported — [docs/src/reference/deck/README.md](/home/user/GPurify/docs/src/reference/deck/README.md); [deck/reuse.md](/home/user/GPurify/docs/src/reference/deck/reuse.md)
- Waivers match a violation's marker point against a waiver-layer shape; "Waivers are not matched by pattern" — [docs/src/reference/run-features.md, FLOW-001](/home/user/GPurify/docs/src/reference/run-features.md); [deck/waivers.md](/home/user/GPurify/docs/src/reference/deck/waivers.md)
- Staged runs: "You choose the subset in the deck; GPurify does not pick the early rules for you" — [run-features.md, FLOW-002](/home/user/GPurify/docs/src/reference/run-features.md)
- DRC-124: no per-case severity; a bad input "is either refused, which stops the run with no report, or read as stated without a note" — [docs/src/reference/drc/integrity.md](/home/user/GPurify/docs/src/reference/drc/integrity.md)
- Known over-/under-reports named in docs: DRC-051 edge enclosure "can pass a layout a sign-off deck would flag"; sky130 poly.4 over-reports (DRC-032); IHP antenna rows over-report gates with a diode (ERC-A8 note); shipped sky130/gf180mcu/ihp decks' ESD pad rows "find no pad" because the pad layer is not a conductor (ERC-C1); gf180mcu IO.1-IO.4 latch-up rows "check no target" until the pad layer is connected (ERC-D2) — [drc/overlay.md](/home/user/GPurify/docs/src/reference/drc/overlay.md); [catalog L31, L165](/home/user/GPurify/tests/check-catalog.tsv); [erc/esd.md, ERC-C1](/home/user/GPurify/docs/src/reference/erc/esd.md); [erc/latchup.md, ERC-D2](/home/user/GPurify/docs/src/reference/erc/latchup.md)
- Power-grid model "What is not modelled": more than one feed point per net; package, bump and wire inductance; heat from neighbouring wires and R rising with temperature; current crowding at a cut; loads out of phase; signal nets unless simulated currents load them; rescaling a limit to another lifetime — [docs/src/explanation/ir-drop-and-em.md, "What is not modelled"](/home/user/GPurify/docs/src/explanation/ir-drop-and-em.md)
- Liberty (`gpurify lib`): NLDM only, "CCS and ECSM are not" written; no minimum pulse width, recovery/removal or input-pin internal power; needs ngspice and foundry models above `interface` accuracy; five accuracy levels up to `statistical` (Monte Carlo LVF sigma) — [docs/src/how-to/characterise-a-library.md](/home/user/GPurify/docs/src/how-to/characterise-a-library.md)
- `gpurify system`: "A system run runs no DRC, ERC or PEX on the dies"; bumps must be rectangles; all dies on one grid — [docs/src/how-to/check-a-system.md](/home/user/GPurify/docs/src/how-to/check-a-system.md); [docs/src/reference/lvs/netlists.md, LVS-073](/home/user/GPurify/docs/src/reference/lvs/netlists.md)
- `xor`: drawn layers only; derived layers and labels are not compared; layouts on different grids are refused — [docs/src/how-to/compare-layouts.md](/home/user/GPurify/docs/src/how-to/compare-layouts.md)
- Platforms: builds from source on Linux (x86-64, AArch64) and macOS (x86-64, Apple silicon); requires exactly Zig 0.18.0-dev.349; the Nix package has CPU and HIP kernels but no CUDA — [docs/src/how-to/install.md](/home/user/GPurify/docs/src/how-to/install.md)
- Doc/code inconsistency: report.md and use-in-ci.md say "The JSON report has no summary", but the JSON writer emits a `summary` object with per-stage statuses and counts (source) — [docs/src/reference/report.md](/home/user/GPurify/docs/src/reference/report.md); [src/gpurify/export/json.zig:95-108](/home/user/GPurify/src/gpurify/export/json.zig)

### Inferences
- "Refused" protects correctness but means a layout with any 45° or curved geometry on a layer silently loses most rule kinds on that layer as far as coverage is concerned (the run fails, but no violations are produced for those rules); for analog/RF/photonics-style layouts this is a functional gap, not only a reporting choice.
- There is no documented severity/option system for inputs or rules beyond `warning` rows and deck `if` switches, so the tool cannot be told to "continue with a note".

### Gaps
- The docs give no memory or runtime figures for full-chip runs; only kernel-level benchmarks exist (see section 7).
- I did not read every one of the 265 check entries in full; the "Status and limits" paragraph of each was extracted and read, the other paragraphs only for a sample.

## 3. Input and output formats actually supported

### Takeaway
Inputs: GDSII (plain or gzip), DEF with LEF 5.8, GPurify's own deck text, SPICE/CDL, Spectre, structural Verilog, JSON design intent, JSON system description, `espice-emir/1` currents, and foreign SPEF/DSPF for comparison. Outputs: text and JSON reports, SPEF, DSPF, SPICE subcircuit, Liberty (NLDM) plus Verilog blackbox, GDS (fill/enhance), and deck JSON. OASIS is explicitly not read; no OpenAccess, no result-database format (KLayout `.lyrdb`, Calibre RDB/RVE), no UPF, no SDF were found.

### Cited Findings
- Reader inventory (source): "ingest: every reader — GDSII layout, process deck, reference netlists, design intent, multi-die system, LEF/DEF"; "a construct a reader does not support is refused, never skipped" — [src/ingest/root.zig:1-28](/home/user/GPurify/src/ingest/root.zig)
- GDSII (source): plain or gzip; `UnknownFormat` = bytes "do not open with a GDSII `HEADER` record (OASIS is not read)" — [src/ingest/gds.zig:2, 38-40](/home/user/GPurify/src/ingest/gds.zig)
- GDS subset refusals (source): `PATHTYPE` other than 0, 2 or 4; odd or non-positive `PATH` width; absolute `STRANS`; magnification that is not a whole number 1..10^6; angle not a multiple of 90°; `AREF` pitch that does not divide exactly; diagonal `PATH` segments; missing or duplicate cells; database unit not a whole fraction of a micrometre; coordinates beyond ±2^40 dbu — [src/ingest/gds.zig:36-70](/home/user/GPurify/src/ingest/gds.zig); [src/geom/dbu.zig:34](/home/user/GPurify/src/geom/dbu.zig)
- LEF/DEF (source): LEF/DEF 5.8 Language Reference; refused: "a LEF `PATH` or `ITERATE`, a wire `STYLE` or 45-degree segment, `SHIELD` wiring, a `SUBNET`, a regular wire on a layer with no `WIDTH` ..., a coordinate past 32 bits"; output of flatten is shapes with nets and a GDS stream on the deck's layers — [src/ingest/lefdef.zig:1-24](/home/user/GPurify/src/ingest/lefdef.zig)
- DEF use (stated): DRC, ERC antenna (macro pins), PEX and six integration checks run on DEF+LEF; a DEF layout draws each block's LEF abstract, not the block's own layout — [catalog L253, L259, L260, L171](/home/user/GPurify/tests/check-catalog.tsv)
- Netlists (stated + source): `--reference` takes SPICE, CDL or Spectre, plus repeated `.v` structural Verilog files beside one SPICE/Spectre cell library — [docs/src/reference/cli.md](/home/user/GPurify/docs/src/reference/cli.md); [src/ingest/netlist_read.zig:1-12](/home/user/GPurify/src/ingest/netlist_read.zig); [src/ingest/verilog.zig:1-12](/home/user/GPurify/src/ingest/verilog.zig)
- SPICE/CDL limits (stated): "Included files, `.param` expressions and `.global` nets are not read"; "CDL's `$` extensions are not read" (a `$[model] $W=` resistor loses its model and width); no authoritative CDL spec — [docs/src/reference/lvs/netlists.md, LVS-070](/home/user/GPurify/docs/src/reference/lvs/netlists.md)
- Spectre limits (stated): control statements (`simulator lang`, `include`, `parameters`, analyses, options) are not read and must be removed — [lvs/netlists.md, LVS-071](/home/user/GPurify/docs/src/reference/lvs/netlists.md)
- Verilog limits (stated): IEEE 1364-2005 structural subset; a netlist guarding power pins with `` `ifdef USE_POWER_PINS `` "is refused at the directive" — [lvs/netlists.md, LVS-075](/home/user/GPurify/docs/src/reference/lvs/netlists.md); [catalog L155](/home/user/GPurify/tests/check-catalog.tsv)
- Design intent is a strict JSON file (domains, supplies, limits, power states, net types); "UPF itself is not read" — [docs/src/reference/design-intent.md](/home/user/GPurify/docs/src/reference/design-intent.md); [catalog L226](/home/user/GPurify/tests/check-catalog.tsv)
- Simulated currents: only `espice-emir/1` JSON from ESPice `--emir` — [src/ingest/currents.zig:1-10](/home/user/GPurify/src/ingest/currents.zig); [docs/src/reference/cli.md](/home/user/GPurify/docs/src/reference/cli.md)
- Output writers present (source): `deck.zig`, `dspf.zig`, `json.zig`, `netlist.zig`, `spef.zig`, `subckt.zig`, `text.zig` (plus `envelope`, `header`, `network`, `deck_answers`) — [src/gpurify/export/](/home/user/GPurify/src/gpurify/export)
- `--format text|json|spef|dspf|spice`; SPEF is IEEE 1481 with min:typ:max triplets when corners exist; DSPF 1.4 nominal corner only; SPICE is one `.subckt` — [docs/src/reference/cli.md](/home/user/GPurify/docs/src/reference/cli.md); [docs/src/reference/pex/README.md](/home/user/GPurify/docs/src/reference/pex/README.md)
- SPEF limits (stated): no reduced `*R_NET`; mutual inductance and substrate resistances are written as comments; a net with no label, two labels, or one label on two nets is refused — [docs/src/reference/pex/output.md, PEX-010](/home/user/GPurify/docs/src/reference/pex/output.md)
- Foreign parasitic readers for `gpurify compare`: SPEF and DSPF; `*R_NET` and `*D_PNET` refused; nets linked by name only — [src/extract/foreign.zig:1-16](/home/user/GPurify/src/extract/foreign.zig); [pex/output.md, PEX-009](/home/user/GPurify/docs/src/reference/pex/output.md)
- Liberty: one `.lib` per corner plus a Verilog blackbox — [docs/src/how-to/characterise-a-library.md](/home/user/GPurify/docs/src/how-to/characterise-a-library.md)
- Deck dump: `gpurify deck <deck> --format json` (`gpurify-deck/1`) — [docs/src/reference/deck/README.md](/home/user/GPurify/docs/src/reference/deck/README.md)
- Violation output is a point, measured value, limit and shape numbers per row; JSON keys `header`, `violations`, `waived`, `runs` — [docs/src/reference/report.md](/home/user/GPurify/docs/src/reference/report.md)

### Inferences
- No result-database writer exists for a layout viewer: a case-insensitive search of `src/` for `lyrdb`, `rdb`, `rve`, `oasis`, `openaccess`, `svrf`, `tvf` found only the "OASIS is not read" comment and OpenAccess orientation comments in the LEF/DEF reader. Violations carry one marker point (and shape indices), not polygons/edge pairs, so cross-probing into a viewer would need a new exporter.
- No OpenAccess, Milkyway/NDM, OASIS, MEBES, or UPF/CPF reader exists; no SDF or CCS/ECSM writer exists. This is inferred from the file inventory of `src/ingest` and `src/gpurify/export` and from the explicit doc statements above.
- No GDS layer-map file or layer-properties import was found; layers are mapped only by `layer <name> = gds(L, D)` lines in the deck.

### Gaps
- I did not read the GDS reader beyond its header, so support for GDS `BOX`, `NODE` and property records is unverified.
- Maximum single-file size or streaming behaviour is not stated; the loader reads the file bytes into memory (load.zig header) and no streaming reader was seen.

## 4. Hierarchical or flat processing; distributed execution; incremental re-check; waivers; viewer / editor integration

### Takeaway
Everything is flat and in-memory on one machine. The layout is flattened at load (cap 2²⁸ flat polygons, 1024 hierarchy levels); the LVS reference is flattened below its top. There is no distributed or multi-host mode, no CLI incremental mode (a DRC-only library call exists), waivers are geometric only, and there is no viewer or editor integration.

### Cited Findings
- Flatten at load (source): "Flatten: a parsed `Library` and the deck's `LayerTable` → one flat, layer-sorted `GeometryStore`"; depth-first order fixes polygon ids and report bytes — [src/ingest/flatten.zig:1-10](/home/user/GPurify/src/ingest/flatten.zig)
- Capacity caps (source): `max_hierarchy_depth = 1024`; `max_flat_polygons = 1 << 28`, commented "2²⁸ is about 20 GB of flat geometry" and "a flat cap; checking hierarchically, without flattening, is the upgrade that lifts it" — [src/ingest/flat_count.zig:21-30](/home/user/GPurify/src/ingest/flat_count.zig)
- Netlist caps (source): `max_flat_elements = 1 << 28`, `max_cell_pins = 256`, `max_hierarchy_depth = 1024` — [src/ingest/netlist.zig:36-44](/home/user/GPurify/src/ingest/netlist.zig)
- Hierarchy is used only for cell-name scoping (`in_cells` / `not_in_cells`, at most 64 patterns per deck), black-box placement and waiver replication — [docs/src/reference/drc/device.md, DRC-092](/home/user/GPurify/docs/src/reference/drc/device.md); [catalog L79, L128, L257](/home/user/GPurify/tests/check-catalog.tsv)
- A violation inside a cell "is reported once per placement" — [docs/src/reference/drc/infrastructure.md, DRC-123](/home/user/GPurify/docs/src/reference/drc/infrastructure.md)
- LVS is flat: no per-cell matching, no cell-correspondence list; `Inconclusive(RoundLimit)` after 1000 matching passes — [docs/src/reference/lvs/compare.md, LVS-010](/home/user/GPurify/docs/src/reference/lvs/compare.md); [docs/src/reference/lvs/README.md, "Verdicts"](/home/user/GPurify/docs/src/reference/lvs/README.md)
- Parallelism is CPU threads (`--threads` 1..65535, default one per CPU) or one GPU — [docs/src/reference/cli.md](/home/user/GPurify/docs/src/reference/cli.md)
- Incremental (source): `incremental.recheck` re-runs local DRC kinds on dirty clusters and whole-layout kinds in full; "As `drc.run` with no nets: no stages, waivers or custom rules" — [src/gpurify/incremental.zig:1-23](/home/user/GPurify/src/gpurify/incremental.zig)
- Incremental (stated): "A library interface ..., with no command: the CLI keeps no run state"; only DRC — [catalog L264](/home/user/GPurify/tests/check-catalog.tsv); [run-features.md, FLOW-008](/home/user/GPurify/docs/src/reference/run-features.md)
- Waivers: deck `waive <rule> <layer>`; waived rows are still printed under `waived:` — [docs/src/reference/deck/waivers.md](/home/user/GPurify/docs/src/reference/deck/waivers.md)
- Editor integration: none; what exists is the deck JSON dump and the library re-check — [run-features.md, FLOW-005](/home/user/GPurify/docs/src/reference/run-features.md)
- Result triage: deck `report cluster <len>` only — [catalog L266](/home/user/GPurify/tests/check-catalog.tsv)

### Inferences
- No distributed / multi-machine execution: a search of `src/` for `distributed`, `MPI`, `multi-machine`, `remote host`, `checkpoint` matched only "distributed RC" in the Liberty code. Scaling is therefore bounded by one host's RAM (flat geometry) and cores.
- No waiver database, waiver expiry/ownership, or pattern-based waiver matching exists; no checkpoint/restart of long runs was found.
- No GUI, no KLayout/Virtuoso/Custom Compiler plug-in and no marker-file exporter exist in the tree.

### Gaps
- The "X2 report" that the catalog says contains a design for hierarchical processing is not in the tree.
- No statement of peak memory per polygon beyond the "about 20 GB at 2²⁸ polygons" comment.

## 5. Deck languages read

### Takeaway
GPurify reads only its own deck language. Calibre SVRF/TVF, KLayout Ruby/Python DRC, Magic tech files, Synopsys PXL and Cadence PVL are not read; foundry KLayout decks appear only as test oracles run by KLayout itself.

### Cited Findings
- The deck is "one plain-text file" of `layer`, `rule`, `connect`, `device`, `pex`, `lvs`, `waive`, `stage`, `fill`, `report`, `matching` statements; strictly parsed, units mandatory, no defaults, no include — [docs/src/reference/deck/README.md](/home/user/GPurify/docs/src/reference/deck/README.md)
- 83 design-rule kinds and 57 electrical-rule kinds — [README.md:110](/home/user/GPurify/README.md); (source) the DRC kind enum is asserted to have 83 members and the ERC enum lists 57 — [src/check/drc/kinds.zig](/home/user/GPurify/src/check/drc/kinds.zig); [src/check/erc/kinds.zig](/home/user/GPurify/src/check/erc/kinds.zig)
- Reuse constructs: `let`, `for`, `if` / `if not` (the last compared to Calibre `#DEFINE`/`#IFDEF`) — [docs/src/reference/deck/reuse.md](/home/user/GPurify/docs/src/reference/deck/reuse.md)
- "the text deck has no expression language" (equation-based rules need compiled code) — [catalog L94](/home/user/GPurify/tests/check-catalog.tsv)
- Custom rules are compiled functions over the library API, DRC only; no scripting — [src/check/deck/custom.zig:1-12](/home/user/GPurify/src/check/deck/custom.zig); [run-features.md, FLOW-006](/home/user/GPurify/docs/src/reference/run-features.md)
- Deck parser files (source) are all for the native language (`lex`, `parse_*`, `lower*`, `print*`, `decompile`, `convert` = unit conversion) — [src/ingest/deck/](/home/user/GPurify/src/ingest/deck)
- Foundry KLayout decks are oracles: `tests/fixtures/asap7/asap7.lydrc` and the pinned gf180mcu / sky130 / IHP KLayout decks are run by KLayout and compared via ledgers — [tests/xcheck/asap7.tsv header](/home/user/GPurify/tests/xcheck/asap7.tsv); [tests/foundry/pdks.tsv](/home/user/GPurify/tests/foundry/pdks.tsv); [tests/foundry/xcheck.rb](/home/user/GPurify/tests/foundry/xcheck.rb)
- LEF technology properties are read for a few checks only (LEF58 cell-edge spacing, macro-pin antenna values, manufacturing grid, tracks); "The resistance and capacitance come from the deck's `pex` rows, not from the LEF" — [catalog L104, L171, L259](/home/user/GPurify/tests/check-catalog.tsv); [docs/src/reference/pex/output.md, PEX-014](/home/user/GPurify/docs/src/reference/pex/output.md)

### Inferences
- A foundry-supplied signoff deck (SVRF/TVF, PXL, PVL, Assura/Dracula, iTF/nxtgrd/qrcTechFile/ICT for PEX) cannot be consumed; every process must be hand-ported into the GPurify deck language. No translator was found in `src/` or `tools/`.
- The four shipped decks were written by hand from open manuals with per-number source citations (deck headers), which is the only stated deck-authoring path.

### Gaps
- Whether a deck converter is planned is not stated anywhere in the tree.

## 6. Shipped PDK decks, nodes covered, and advanced-node support

### Takeaway
Four open-PDK decks ship: sky130 (130 nm), gf180mcu (180 nm), ihp_sg13g2 (130 nm SiGe BiCMOS) and asap7 (predictive 7 nm FinFET). None is a foundry-qualified signoff deck, each lists what it omits, and the asap7 deck omits track, alignment and multi-patterning colour rules and refuses PEX/IR drop on middle-of-line layers.

### Cited Findings
- Deck sizes: sky130 265 design + 37 electrical rules, 26 device models; gf180mcu 272 + 56, 27; ihp_sg13g2 416 + 49, 12; asap7 238 + 4, 8 — [docs/src/reference/shipped-decks.md](/home/user/GPurify/docs/src/reference/shipped-decks.md)
- README gives drawn layers / rules / devices as ihp_sg13g2 75 / 465 / 12, gf180mcu 56 / 328 / 27, sky130 74 / 302 / 30, asap7 54 / 242 / 8 (the sky130 device count differs from the 26 "device models" in shipped-decks.md; the deck has 30 `device` lines) — [README.md:117-122](/home/user/GPurify/README.md); [pdks/sky130.deck](/home/user/GPurify/pdks/sky130.deck)
- sky130 does not cover: SRAM core rules, the copper back end, recommended density and waffle rules, many `hv.*`/`vhvi.*`/`pwres.*`/`photo.*`/`rdl.*`/frame and seal rules `x.12`-`x.29`, well-by-net spacing, `pd2nw` diode, bipolars, 20 V devices, native transistors, guard rings — [docs/src/reference/shipped-decks.md, sky130](/home/user/GPurify/docs/src/reference/shipped-decks.md)
- gf180mcu covers stack option 16 only; no 30 kÅ top metal, LDMOS, OTP, eFuse, SRAM, scribe-line; no diodes, well resistors, vertical bipolars, MiM capacitor models; no EM lifetime — [shipped-decks.md, gf180mcu](/home/user/GPurify/docs/src/reference/shipped-decks.md)
- ihp_sg13g2: no metal-to-metal area capacitance beyond Metal1-substrate, no `well_bias`, no recogniser for npn13G2 bipolars, `rfmos`, varicaps, Schottky, several ESD devices; "A pad protected only by an unrecognised device is reported unclamped"; no recommended, seal-ring, pad-option or TSV rules — [shipped-decks.md, ihp_sg13g2](/home/user/GPurify/docs/src/reference/shipped-decks.md)
- asap7: "predictive ... No fab builds it"; eight FinFET models sized by `nfin`; LVS matches the OpenROAD-flow-scripts ASAP7 standard cells against their CDL; metal and via R and metal C for M1-M9 — [shipped-decks.md, asap7](/home/user/GPurify/docs/src/reference/shipped-decks.md)
- asap7 MOL blocker: gate, LIG, LISD, diffusion and their contacts have no public resistance, so "PEX on a layout that draws them is refused naming the layer ... and so is the IR-drop solve on any layout" — [pdks/asap7.deck:42-47](/home/user/GPurify/pdks/asap7.deck); [README.md:124-127](/home/user/GPurify/README.md)
- asap7 not written: "Multi-patterning colour spacing for SADP M4-M7 and LELE V4-V7: the DRM states the patterning ... but no same-mask spacing"; track-grid and alignment rules (M4-M7 .W.3/.W.4, .AUX.1/.AUX.2, V0-V3 .S.1 across unaligned tracks); 13.5 nm SRAM rules (off the 1 nm grid); "Antenna, density, electromigration, reliability, ESD and latch-up limits ...: not in the DRM" — [pdks/asap7.deck:532-549](/home/user/GPurify/pdks/asap7.deck)
- asap7 directional gaps listed under "needs:": directional spacing between two layers, directional extension, directional or corner-to-corner net spacing, a via classed by its metal end-cap, extension on both opposite sides — [pdks/asap7.deck:501-530](/home/user/GPurify/pdks/asap7.deck)
- Advanced-node rule kinds that exist in the language: fin-count device sizing (LVS-076), exact pitch (DRC-035), SADP two-colouring and line-end rules (DRC-128), k-colour multi-patterning with anchors (DRC-100/101), cut classes, EOL and tip tables — [catalog L156, L34, L105, L83-L84](/home/user/GPurify/tests/check-catalog.tsv)
- No shipped deck states process corners, a temperature, fill treatment, substrate profile, TSV, device-region capacitance, waivers, stages or fill lines (source: zero `corner`, `temperature`, `pex_fill`, `pex_substrate`, `pex_tsv`, `pex_device`, `waive`, `stage`, `fill` statements in all four decks) — [pdks/](/home/user/GPurify/pdks)
- Every shipped deck states `extraction rcc coupling_halo 10`, described in the asap7 deck as "Not a foundry number" — [pdks/asap7.deck:497-499](/home/user/GPurify/pdks/asap7.deck); [docs/src/reference/pex/README.md](/home/user/GPurify/docs/src/reference/pex/README.md)
- Inconsistency: the asap7 deck header and shipped-decks.md say "The deck language has no direction", while the same deck later uses `width(L.edges().vertical())` / `facing_space(L.edges().horizontal())` and the catalog marks one-direction width/spacing as available (DRC-016) — [pdks/asap7.deck:49-53, 551-560](/home/user/GPurify/pdks/asap7.deck); [catalog L15](/home/user/GPurify/tests/check-catalog.tsv)

### Inferences
- Coverage is limited to open planar nodes at 130-180 nm plus one academic FinFET kit; there is no evidence of support for a production FinFET/GAA process (no EUV-specific, SAQP, coloured-via, or track-grid rule families; no MOL resistance model; no nxtgrd-style calibrated stack).
- Because corners and temperature are absent from all shipped decks, multi-corner extraction is a language feature that is untested against any real process data in the tree.

### Gaps
- Nothing in the repository states whether a commercial or NDA PDK has ever been ported.

## 7. GPU scope, measured speedups, and scale limits

### Takeaway
Three kernel classes can run on a GPU (pair distances for spacing-type rules, density windows, and the BEM field-solver rows); everything else is CPU-only. The only published measurement (one RTX 4060 Laptop GPU vs 32 CPU threads) shows a 1.95x gain for pair distances and no gain for density or the field solver. No full-chip benchmark exists in the tree.

### Cited Findings
- Kernel classes (source): `float` = f64 BEM potential and field rows; `resident` = integer row kernels over the run's resident store (pair distances); `streamed` = density windows — [src/geom/device.zig:29-39](/home/user/GPurify/src/geom/device.zig)
- Pair-distance kernel: "The shared hot kernel of every spacing, enclosure and net rule"; integer-only; "A pair with a non-axis edge reads -1 from the body and is measured on the host" — [src/check/proximity_distance.zig:1-15](/home/user/GPurify/src/check/proximity_distance.zig)
- Field-solver GPU path: operator applied per GMRES iteration on the device; `dot` and `nrm2` stay on the host — [src/extract/field/gpu.zig:1-10](/home/user/GPurify/src/extract/field/gpu.zig)
- Power-grid solve stays on CPU: "the solve stays on the CPU, because IC(0)'s triangular solves are sequential" — [src/check/erc/power_solve.zig:10-16](/home/user/GPurify/src/check/erc/power_solve.zig)
- "Everything else GPurify does runs on the CPU" — [docs/src/explanation/cpu-and-gpu.md](/home/user/GPurify/docs/src/explanation/cpu-and-gpu.md)
- Backends: CUDA and HIP via the Gompute dependency; `--backend auto` calibrates at startup (about 170 ms on the test machine) and sends a call to the GPU only above a measured crossover; results are bit-identical across devices and thread counts — [docs/src/explanation/cpu-and-gpu.md](/home/user/GPurify/docs/src/explanation/cpu-and-gpu.md); [src/gpurify/calibrate.zig:1-17](/home/user/GPurify/src/gpurify/calibrate.zig)
- Measured (one machine: RTX 4060 Laptop GPU, f64 at 1/64 rate, PCIe 4.0 x8, vs 32 threads on 16 cores): pair distances at 6.2 million pairs 369 ms (1 thread) / 33 ms (32 threads) / 13.1 ms (GPU), "1.95 times faster"; density windows at 25 million rectangle visits 44 / 7.4 / 190 ms, "Never faster"; field solver potential rows at 32768 panels 3.4 s / 316 ms / 595 ms, "Never faster (0.53 times the speed)"; field rows 2.8 s / 261 ms / 487 ms — [docs/src/explanation/cpu-and-gpu.md, "What the GPU gains"](/home/user/GPurify/docs/src/explanation/cpu-and-gpu.md)
- "A run with 30 spacing rules spent 508 ms on pair distances with the GPU, against 989 ms on 32 threads"; shapes upload once per run (114 ms) — [docs/src/explanation/cpu-and-gpu.md](/home/user/GPurify/docs/src/explanation/cpu-and-gpu.md)
- README repeats: "DRC pair distances run 1.95 times faster than 32 CPU threads; f64 field solves stay on the CPU there" — [README.md:131-137](/home/user/GPurify/README.md)
- Benchmark sweep sizes (source): BEM 256 to 32768 panels; density 1,000 to 4,000,000 polygons; pair distances 2^10 to 2^24 — [tools/bench.zig:73, 132, 253](/home/user/GPurify/tools/bench.zig)
- Field-solver size limits: mesh coarsened "until the mesh fits 1,048,576 panels"; cost "grows with the square of the panel count"; fill clusters above 2048 floating pieces refused; substrate grid above 1500 lines per axis refused — [docs/src/reference/pex/accuracy.md, PEX-005, PEX-012](/home/user/GPurify/docs/src/reference/pex/accuracy.md); [docs/src/reference/pex/capacitance.md, PEX-013](/home/user/GPurify/docs/src/reference/pex/capacitance.md)
- Flat-geometry cap 2²⁸ polygons (about 20 GB) — [src/ingest/flat_count.zig:26-30](/home/user/GPurify/src/ingest/flat_count.zig)
- Test corpus is small: `tests/fixtures` is 1.3 MB in total; the largest layout is a 47,666-byte `conformance.gds`; ASAP7 fixtures are nine standard cells — [tests/fixtures/README.md](/home/user/GPurify/tests/fixtures/README.md); [tests/gpurify/asap7_klayout.zig](/home/user/GPurify/tests/gpurify/asap7_klayout.zig)
- AGENTS.md names an `auto_min_gpu_work` constant in `src/main.zig`; no such identifier exists at HEAD (the threshold is now measured by `calibrate.zig`) — [AGENTS.md](/home/user/GPurify/AGENTS.md); [src/main.zig:126-135](/home/user/GPurify/src/main.zig)

### Inferences
- GPU acceleration today is a per-kernel offload for one class of DRC work on consumer hardware; booleans/derived layers, connectivity extraction, LVS matching, antenna, power-grid solves and closed-form PEX are CPU-only, so "GPU physical verification" does not yet mean an end-to-end GPU pipeline.
- No multi-GPU support and no out-of-core GPU memory management were found; the resident store is uploaded once per run to a single device.
- The largest design sizes demonstrated in the repository are synthetic kernel sweeps (millions of pairs/polygons), not a full chip; no block- or chip-level runtime or memory figure is published.

### Gaps
- No measurement on a data-centre GPU (the docs only predict the field solver would move there).
- No end-to-end runtime comparison against any other DRC/LVS/PEX tool.

## 8. PEX: models, accuracy evidence, corners and what is absent

### Takeaway
PEX is a closed-form (Weste and Harris) extractor over every labelled net with an opt-in BEM/filament field solve for named nets (`--quasistatic`). The docs say the closed forms have no fringe coupling and no shielding; the JKU bench ledger shows 66 of 123 values agreeing and 57 differing, mostly on overlap and sidewall capacitance. Corners vary the stack only; there is no pattern-dependent, statistical or multi-patterning-aware extraction.

### Cited Findings
- Two methods (source): `analytical` closed forms over every net ("`Rs·L/W` per region, `Rcut/n` per via array, `Ca·A + Cf·P` to ground, lateral `ε₀εr·t·L/S`, interlayer `ε₀εr·A/d`") and `quasistatic`, "a field solve of named nets laid over it"; then device-region, TSV, substrate and fill effects, then `reduce` — [src/extract/root.zig:1-14](/home/user/GPurify/src/extract/root.zig)
- "Known gaps" (source): "analytical R chains a net's regions in layer order, not along the current path, and a region reads as the rectangle of its area and perimeter; analytical coupling is parallel-plate between rectangles, no fringe and no shielding (a lower bound); dielectric interfaces in the field solve are windowed and horizontal only; a junction (height 0) is closed form; only selected nets are in the field; inductance resolves crowding to a four-cell grid and one frequency (1 MHz, no skin effect)" — [src/extract/root.zig:16-24](/home/user/GPurify/src/extract/root.zig)
- Closed-form error example (stated): two met1 wires read 1.025 fF coupling in closed form against 1.543 fF field-solved; ground C 0.859 fF against 0.542 fF — [docs/src/explanation/parasitics.md](/home/user/GPurify/docs/src/explanation/parasitics.md)
- Ground C counts no shielding ("a wire keeps its full capacitance to ground even under another wire"); a one-region net puts all its C at the driver end, so "no delay along the wire itself" — [docs/src/explanation/parasitics.md](/home/user/GPurify/docs/src/explanation/parasitics.md)
- Resistance: a non-straight region is an equal-area/perimeter rectangle; "A region has one node, so GPurify does not tell where along a wire a via lands"; diagonal conductor layers are refused — [docs/src/reference/pex/resistance.md, PEX-001](/home/user/GPurify/docs/src/reference/pex/resistance.md)
- Field-solver accuracy claims (stated): 1 µm cube over a ground plane 1.8% under at 2 panels a side, 0.014% under at 32; dielectric-interface plate within 2%; Grover self inductance within 5%, mutual within 0.1%; right-angle bend 0.62 squares against Hall's 0.559; "A differential against FastCap and FastHenry themselves is not part of this release's checks" — [docs/src/reference/pex/accuracy.md, PEX-005](/home/user/GPurify/docs/src/reference/pex/accuracy.md)
- Field solver scope: BEM capacitance as FastCap with a grounded-plane substrate; filament R/L at 1 MHz only, "without skin or proximity effect"; a via is one filament; coupling from a solved net to an unsolved net stays closed form; a solve more than 5% from reciprocal is refused — [docs/src/reference/pex/accuracy.md](/home/user/GPurify/docs/src/reference/pex/accuracy.md); [docs/src/reference/pex/inductance.md, PEX-004](/home/user/GPurify/docs/src/reference/pex/inductance.md)
- Corners: deck `corner <name> <layer> <key> <value>`; nominal plus every corner in one run; SPEF min:typ:max is an envelope across corners; "Every corner is at the deck's one `temperature`: there is no per-corner temperature. A corner varies the stack only, with no layout bias per corner" — [docs/src/reference/pex/accuracy.md, PEX-006](/home/user/GPurify/docs/src/reference/pex/accuracy.md); [docs/src/explanation/parasitics.md, "Corners and temperature"](/home/user/GPurify/docs/src/explanation/parasitics.md)
- Temperature: R(T) with `tc1`/`tc2`; "Capacitance does not change with temperature" — [docs/src/explanation/parasitics.md](/home/user/GPurify/docs/src/explanation/parasitics.md)
- Reduction: types `r`, `c`, `cc`, `rc`, `rcc` with a coupling threshold; "Not offered: merging series resistors, a threshold relative to a net's total capacitance, an R-only network reduction, extraction of selected nets only, and regions excluded from extraction by a marker layer" — [docs/src/reference/pex/output.md, PEX-008](/home/user/GPurify/docs/src/reference/pex/output.md); [src/extract/reduce.zig:1-15](/home/user/GPurify/src/extract/reduce.zig)
- Substrate: resistive finite-volume model of a layered substrate; "Resistive and quasi-static only: no substrate capacitance, no well junction or depth, no lateral doping, no contact resistance" — [src/extract/substrate.zig:1-16](/home/user/GPurify/src/extract/substrate.zig)
- Comparison metrics for `gpurify compare`: total and ground C, coupling, pin-to-pin R, Elmore delay; default tolerance 5% — [src/extract/compare.zig:1-15](/home/user/GPurify/src/extract/compare.zig); [docs/src/reference/cli.md](/home/user/GPurify/docs/src/reference/cli.md)
- JKU PEX bench ledger (sky130A 39 keys, gf180mcuD 38, ihp-sg13g2 46; held at the bench's 0.05%): 66 `agrees`, 57 `differs`. Stated reasons: overlap C is "closed form eps0*k*A/d, no fringe" vs Magic's `A*ov + P*sideoverlap` (21 rows); sidewall C is "no fringe, a lower bound" vs Magic's `k*L/(S+offset)` (15 rows); IHP deck gives only Metal1 a measured area cap (14 rows); via-pad lateral resistance (6 rows); one gf180 stack mismatch — [tests/xcheck/pex_bench.tsv](/home/user/GPurify/tests/xcheck/pex_bench.tsv)
- Magic comparison: sky130 differential pair extracted by both and simulated: "equal gain, bandwidth within 5.2 % (Magic extracts no wire resistance)" — [README.md:154](/home/user/GPurify/README.md); [tests/gpurify/pex_magic.zig:1-8](/home/user/GPurify/tests/gpurify/pex_magic.zig)
- LEF/DEF route-level extraction: against OpenRCX with LEF RC values "the resistance agrees, and the capacitance agrees except for the fringe on a wire's two ends" (stated) — [docs/src/reference/pex/output.md, PEX-014](/home/user/GPurify/docs/src/reference/pex/output.md)
- PEX requires labels: SPEF refuses an unlabelled net; "GPurify extracts every labelled net of the layout in one run" — [docs/src/reference/pex/README.md](/home/user/GPurify/docs/src/reference/pex/README.md)

### Inferences
- There is no rule-based pattern-matching capacitance model (pre-characterised 2.5D tables over a calibrated stack) and no full-chip 3D solver; accuracy on dense advanced-node interconnect rests on parallel-plate formulas that the docs themselves call a lower bound for lateral coupling and an over-estimate for ground capacitance.
- Absent, by the docs' own lists: statistical / sensitivity extraction, multi-patterning (mask-shift) corners, per-corner temperature, CMP and etch-bias models, width/spacing-dependent sheet resistance, conformal and damascene dielectric profiles, contact and MOL resistance models (LDE on output cards), skin effect and frequency-dependent RLC, S-parameter or broadband model export, R-reduction beyond the five types, selected-net and region-limited extraction, gate-level DSPF back-annotation without a matching LVS.
- No foundry PEX technology format (ITF, nxtgrd, qrcTechFile, ICT, Calibre xCalibrate output) is read; the stack is `pex` lines in the deck.

### Gaps
- No silicon- or golden-solver-correlated accuracy numbers on realistic nets; the FastCap/FastHenry differential is declared not run in this release.
- `tests/foundry/pex_bench.rs`, which the ledger says holds every row, is a Rust file not wired into the Zig build (see section 11), so whether the 66/57 ledger is currently enforced is unverified.

## 9. LVS: devices, reduction, hierarchy, properties, debugging

### Takeaway
LVS is a flat graph comparison with seven device kinds (MOS, BJT, resistor, capacitor, diode, inductor, black-box cell), parallel/series reduction, deck-set tolerances, and a short-path report. Gaps are hierarchical compare, open isolation, bounding-box-based parameter measurement, limited gate recognition, and thin netlist-dialect support.

### Cited Findings
- Device kinds (source): `enum { mos, bjt, resistor, capacitor, diode, inductor, cell }` — [src/ingest/deck/tables.zig:357](/home/user/GPurify/src/ingest/deck/tables.zig)
- Inputs: deck `connect` and `device` lines plus `lvs tolerance default` (LVS is refused without it), and a reference netlist — [docs/src/reference/lvs/README.md](/home/user/GPurify/docs/src/reference/lvs/README.md)
- Verdicts: `Match`, `Mismatch([...])`, `Inconclusive(AmbiguousTop | RoundLimit)`; seven discrepancy rule ids (`lvs.unpaired_device`, `unpaired_net`, `terminal_mismatch`, `parameter_mismatch`, `undeclared_param`, `model_mismatch`, `class_imbalance`) — [docs/src/reference/lvs/README.md](/home/user/GPurify/docs/src/reference/lvs/README.md)
- Tolerances: 2% of the larger value by default; per model and parameter relative and/or absolute; `m`, `nf`, `nfin` compared exactly; `lvs ignore_parameter` — [catalog L118, L137, L156](/home/user/GPurify/tests/check-catalog.tsv)
- Reduction: parallel MOS (identical L required, "Netgen's `l critical` merges nearly equal lengths, GPurify does not"), series MOS on by default, R/C/diode/BJT merging under strict or relaxed topology, split gates, optional logic-gate recognition, unused-device filter — [docs/src/reference/lvs/reduction.md](/home/user/GPurify/docs/src/reference/lvs/reduction.md)
- Model mismatch is reported only "when models are the only difference in the whole circuit" — [docs/src/reference/lvs/compare.md, LVS-013](/home/user/GPurify/docs/src/reference/lvs/compare.md)
- Symmetric matching uses a bounded retry (8 per stall); "a wrong pairing that a later stall exposes is kept" — [docs/src/reference/lvs/compare.md, LVS-018](/home/user/GPurify/docs/src/reference/lvs/compare.md)
- Parameter measurement limits: MOS `w`/`l` from the marker bounding box (bent gate reads its box); resistor bent body reads its bounding box "so its `w`, `l` and `r` are wrong"; BJT multi-emitter is one device — [docs/src/reference/lvs/devices.md, LVS-060, LVS-061, LVS-064](/home/user/GPurify/docs/src/reference/lvs/devices.md)
- Black boxes: pins need text labels; membership by bounding-box extent; at most 256 pins — [docs/src/reference/lvs/equivalence.md, LVS-033](/home/user/GPurify/docs/src/reference/lvs/equivalence.md)
- Debug output: `lvs.short_path` (fewest polygons between two labels), `lvs merges:` and `lvs unpaired instances:` report sections; opens are not isolated; the unused-device filter leaves no trace in the report — [docs/src/reference/report.md, "LVS sections"](/home/user/GPurify/docs/src/reference/report.md); [docs/src/reference/lvs/extraction.md, LVS-005](/home/user/GPurify/docs/src/reference/lvs/extraction.md); [docs/src/reference/lvs/reduction.md, LVS-048](/home/user/GPurify/docs/src/reference/lvs/reduction.md)
- "GPurify's LVS extracts no parasitic capacitance, so there is none to filter" — [docs/src/reference/lvs/equivalence.md, LVS-034](/home/user/GPurify/docs/src/reference/lvs/equivalence.md)
- Shipped-deck device gaps: sky130 has no recogniser for bipolars, `pd2nw`, 20 V and native devices; gf180mcu none for diodes, well resistors, vertical bipolars; IHP none for npn13G2, rfmos, varicaps — [docs/src/reference/shipped-decks.md](/home/user/GPurify/docs/src/reference/shipped-decks.md)
- asap7 LVS: `nfin` sizing, `lvs split_gates`; fingers drawn in a different stacking order mismatch ("The same holds for ASAP7's `NAND3x2` and `OAI21x1`") — [docs/src/reference/lvs/equivalence.md, LVS-077](/home/user/GPurify/docs/src/reference/lvs/equivalence.md)
- System (multi-die) LVS exists via `gpurify system` — [src/gpurify/system.zig:1-18](/home/user/GPurify/src/gpurify/system.zig)

### Inferences
- With no hierarchical compare, no cell correspondence and no per-cell reports, debugging a full-chip mismatch relies on flat device/net indices, marker points and the named unpaired instances; there is no schematic cross-probing or graphical debugger.
- Netlist-dialect gaps (`.include`, `.param`, `.global`, CDL `$` extensions, Spectre `include`/`parameters`) mean foundry or schematic-export netlists usually need preprocessing before use.
- No property expressions or user-defined device property calculations (as in a rule-deck LVS device statement) exist beyond the fixed measured parameter set and `lvs range` bounds.

### Gaps
- No LVS runtime or capacity data for large flat netlists.
- Netgen differentials named in the catalog's oracle column are described in the Zig tests as "the skipped Netgen differential" — [tests/gpurify/lvs_boxes.zig:4-5](/home/user/GPurify/tests/gpurify/lvs_boxes.zig); their status in this build is not otherwise documented.

## 10. ERC: categories of the 57 electrical-rule kinds and the design-intent inputs they need

### Takeaway
The 57 ERC kinds span antenna, EM / IR drop, ESD, latch-up, voltage and power-intent, connectivity, programmable (PERC-like) path and matching checks, and planarity. Most non-antenna rules need a JSON design-intent file; EM/IR and ESD resistance rules also need a `pex` sheet resistance on every conductor; simulation-driven EM/IR needs a matching LVS reference and an ESPice current file.

### Cited Findings
- The 57 kinds (source, enum order): antenna, antenna_electrical, conditional_tie, density_cmp, dielectric_field, domain_crossing, drain_source, dynamic_ir_drop, electromigration, em_current_density, em_rms, em_peak, em_thermal, esd_cross_domain, esd_exposed, esd_ground_coupling, esd_latchup, esd_parasitic, esd_path, esd_pin_pair, esd_clamp_resistance, esd_topological, fanout, floating_gate, floating_well, power_switch, matching, floating_supply, forward_diode, combinational_loop, gate_oxide, gate_path, guard_ring, guard_ring_bias, hot_carrier, hv_domain, hv_tag, ir_drop, latchup_victim, missing_isolation, missing_level_shifter, missing_tie, mixed_tag, multiple_drivers, net_type, p2p_resistance, reliability, soft_connection, supply_short, supply_path, tie_area, tie_high_low, unconnected_pin, undriven_gate, voltage_spacing, well_bias, well_sharing — [src/check/erc/kinds.zig](/home/user/GPurify/src/check/erc/kinds.zig)
- Category pages and intent needs: antenna (A1-A15, no intent); EM and IR drop (E1-E14, intent required); ESD (C1-C14, most rules); voltage (F1-F14, required); latch-up (D1-D9, some); connectivity (G1-G9, some); programmable checks (H1-H4, some); planarity (B1, none) — [docs/src/reference/erc/README.md, "ERC check pages"](/home/user/GPurify/docs/src/reference/erc/README.md)
- Intent file fields: `temperature_c`, `domains` (voltage), `supplies` (net, domain, role), `limits` (max drop, budget/RMS/peak current, frequency, `dynamic` block), `states` (off supplies, held inputs), `net_types`, `type_sets`; strict JSON; at most 64 domains — [docs/src/reference/design-intent.md](/home/user/GPurify/docs/src/reference/design-intent.md)
- A rule needing intent without `--intent` is `skipped`, which fails the run — [docs/src/reference/erc/README.md](/home/user/GPurify/docs/src/reference/erc/README.md)
- `--currents` requires `--reference`, and "if LVS finds any mismatch, the run is refused" — [docs/src/reference/erc/README.md](/home/user/GPurify/docs/src/reference/erc/README.md)
- Power-grid model: every shape a resistor chain; one feed point per net (centre of the highest, largest shape); budget current shared equally among device terminals; "One feed point is a simplification ... The error is on the safe side, but it can be large" — [docs/src/explanation/ir-drop-and-em.md](/home/user/GPurify/docs/src/explanation/ir-drop-and-em.md)
- Point-to-point resistance (source): effective resistance between named points on one net with each shape a chain of `sheet · ∫ ds / w(s)` and each cut its per-cut resistance; coupling is the sum of coupling elements between two nets — [src/gpurify/p2p.zig:1-12](/home/user/GPurify/src/gpurify/p2p.zig)
- Voltage propagation: "no threshold drop and no body effect, and a diode passes voltage both ways. Ranges are worst case"; "No shipped deck states a gate condition" — [docs/src/reference/erc/voltage.md, ERC-F1](/home/user/GPurify/docs/src/reference/erc/voltage.md)
- Power-state checks examine "only the power states the intent declares ..., never every input vector" — [docs/src/reference/erc/voltage.md, ERC-F7, ERC-F8](/home/user/GPurify/docs/src/reference/erc/voltage.md)
- ESD: clamps are devices of listed models "however wired"; every clamp in a row shares one on-resistance and It2; pulse is DC at its peak; "Values deck-supplied; no public deck states them" — [docs/src/reference/erc/esd.md, ERC-C1, C2, C6, C7](/home/user/GPurify/docs/src/reference/erc/esd.md); [catalog L174-L187](/home/user/GPurify/tests/check-catalog.tsv)
- Thermal EM: "A wire heats only itself" — [docs/src/reference/erc/electromigration.md, ERC-E13](/home/user/GPurify/docs/src/reference/erc/electromigration.md)
- Shipped-deck ERC content: sky130 37 electrical rules, gf180mcu 56, ihp_sg13g2 49, asap7 4; only sky130 connects wells, so only it carries `well_bias` — [docs/src/reference/shipped-decks.md](/home/user/GPurify/docs/src/reference/shipped-decks.md); [docs/src/reference/erc/latchup.md, ERC-D3](/home/user/GPurify/docs/src/reference/erc/latchup.md)
- Analog matching: deck `matching` coefficients (A_VT, A_beta, A_R, S_VT, k_A) are stored but "not read by this or any other check yet" — [docs/src/reference/erc/perc.md, ERC-H2](/home/user/GPurify/docs/src/reference/erc/perc.md)
- Custom ERC rules are not supported — [docs/src/reference/run-features.md, FLOW-006](/home/user/GPurify/docs/src/reference/run-features.md)

### Inferences
- The programmable-ERC surface is a fixed set of parameterised kinds (path, net-type, topology checks); there is no general rule language over devices, pins and properties comparable to a scriptable reliability checker, and no UPF import.
- EM/IR is a static, single-feed, resistor-only analysis intended for block-level screening; it has no package model, no multi-pad feeding, no vector/VCD or timing-window input, and reads only one simulator's current format.
- ESD checks are topological plus lumped-resistance; there is no current-density-over-layout solve with multiple discharge scenarios beyond the rows a deck writes, and no CDM modelling.

### Gaps
- No evidence in the tree of ERC validation against a commercial PERC/EM-IR tool; oracles are closed forms, patents' worked text and OpenROAD `psm`/`check_antennas` (status in this build: see section 11).

## 11. Comparisons against other tools recorded in the repository

### Takeaway
In the current Zig build only three cross-tool comparisons are wired: KLayout on nine ASAP7 cells (DRC), Magic `ext2spice` on one sky130 differential pair (PEX netlist), and ngspice (Liberty). The foundry-deck ledgers for gf180mcu, sky130 and IHP and the JKU PEX bench exist as data, but their harness is a leftover Rust test not built by `build.zig`. No comparison against any proprietary tool exists.

### Cited Findings
- README "Against other tools": ngspice "Agrees: Liberty delays and transitions within 0.13 %, leakage within 0.0003 %"; KLayout "asap7 DRC against OpenROAD-flow-scripts' `asap7.lydrc` on nine ASAP7 cells ...: 193 paired rules, two that differ"; Magic "equal gain, bandwidth within 5.2 %"; "Netgen, FastCap, FastHenry, OpenROAD, Yosys | Provided by `nix develop .#comparison`, not yet compared against this build" — [README.md:148-158](/home/user/GPurify/README.md)
- Comparison tests gated by `-Dcomparison-tests` (source): only `gpurify/pex_magic.zig` and `gpurify/asap7_klayout.zig`; `liberty_ngspice.zig` under `ngspice_tests` — [tests/gpurify.zig:8-13](/home/user/GPurify/tests/gpurify.zig)
- asap7 ledger: 191 `agrees`, 2 `differs`, 30 `ours_only`, 58 `theirs_only` (57 of them "Not in pdks/asap7.deck") — [tests/xcheck/asap7.tsv](/home/user/GPurify/tests/xcheck/asap7.tsv)
- gf180mcu ledger vs the foundry KLayout deck on fd_pv unit structures and standard cells: 197 `agrees`, 51 `differs`, 430 `ours_missing`, 30 `theirs_missing`, 13 `not_comparable` — [tests/xcheck/gf180mcu.tsv](/home/user/GPurify/tests/xcheck/gf180mcu.tsv)
- ihp_sg13g2 ledger vs IHP's KLayout decks: 326 `agrees`, 9 `differs`, 383 `ours_missing`, 19 `theirs_missing`, 61 `not_comparable` — [tests/xcheck/ihp_sg13g2.tsv](/home/user/GPurify/tests/xcheck/ihp_sg13g2.tsv)
- sky130 ledger vs `sky130A_mr.drc` on `test_violators.gds` and sky130_fd_sc_hd cells: 107 `agrees`, 2 `differs`, 55 `ours_missing`, 169 `theirs_missing` — [tests/xcheck/sky130.tsv](/home/user/GPurify/tests/xcheck/sky130.tsv)
- PEX bench ledger: 66 `agrees`, 57 `differs` (see section 8) — [tests/xcheck/pex_bench.tsv](/home/user/GPurify/tests/xcheck/pex_bench.tsv)
- The foundry harness is Rust (`use gpurify::...`, run with `cargo test --test foundry`), and the repository has no `Cargo.toml`; `build.zig` and the Zig suites do not reference `tests/foundry` — [tests/foundry/main.rs:1-24](/home/user/GPurify/tests/foundry/main.rs); [build.zig](/home/user/GPurify/build.zig)
- Foundry oracle repositories pinned: gf180mcu fd_pv, gf180mcu 7-track cells, sky130_klayout_pdk, open_pdks, sky130_fd_sc_hd, IHP-Open-PDK, JKU regression tests — [tests/foundry/pdks.tsv](/home/user/GPurify/tests/foundry/pdks.tsv)
- Netgen differentials are referred to as skipped in the Zig tests — [tests/gpurify/lvs_boxes.zig:4-5](/home/user/GPurify/tests/gpurify/lvs_boxes.zig); [tests/gpurify/lvs_verilog.zig:3-4](/home/user/GPurify/tests/gpurify/lvs_verilog.zig)
- Nightly CI runs slow tests, fuzzing and a 1-vs-8-thread determinism check with `-Dgpu=false`; it does not pass `-Dcomparison-tests` or `-Dgpu-tests` — [.github/workflows/nightly.yml](/home/user/GPurify/.github/workflows/nightly.yml)
- Internal oracles named by the README: hand-worked values, closed forms, laws, brute-force references (bitmap DRC, exhaustive LVS isomorphism, dense nodal solve), byte-pinned golden reports, ten fuzzed readers, CPU-vs-GPU bit comparison — [README.md:139-146](/home/user/GPurify/README.md)

### Inferences
- "ours_missing" in the foundry ledgers (430 for gf180mcu, 383 for IHP) is read here as foundry-deck checks with no rule in the shipped GPurify deck; the ledger header defines the status names but not that direction explicitly, so the exact meaning should be confirmed before quoting coverage percentages.
- Not validated at all, per the tree: any proprietary signoff tool; any foundry-qualified runset; LVS against Netgen/KLayout in this build; field solver against FastCap/FastHenry; EM/IR against OpenROAD `psm`; full-chip designs of any size.
- Validation targets are standard cells and unit test structures; there is no tape-out or silicon-correlation evidence.

### Gaps
- Whether the Rust foundry harness results (the ledgers) still hold for the Zig port is not stated.
- The ngspice, KLayout and Magic numbers in the README could not be re-derived without running the comparison shell, which this audit did not do.

## 12. Open issues (GitHub, repo scope Scouren/GPurify)

### Takeaway
`gh api repos/Scouren/GPurify/issues?state=open` returned 20 open enhancement issues (#2-#21) and one dependabot PR (#28). Every issue is a catalog row or all-angle follow-up; all were migrated on 2026-10-29 with zero comments, and several bodies quote older catalog statuses than the current TSV.

### Cited Findings
- Open issues (all labelled `enhancement`, 0 comments): #2 DRC-028 influence/stub spacing; #3 DRC-032 corner spacing; #4 DRC-033 forbidden spacing ranges; #5 DRC-035 pitch / on-track; #6 DRC-063 cut-class spacing tables; #7 LVS-002 implicit joins; #8 LVS-005 short isolation; #9 LVS-033 black boxes; #10 LVS-067 subcircuit-modelled devices; #11 PEX-003 coupling C; #12 PEX-013 substrate network; #13 FLOW-005 in-design / live DRC; #14 FLOW-006 user-programmable rules; #15 FLOW-007 fill insertion; #16 FLOW-008 incremental / ECO; #17 FLOW-009 layout enhancement; #18 DRC-116 curvilinear / all-angle; #19 DRC-121 selection by net; #20 DRC-123 hierarchical processing; #21 "DRC: 45-degree support in the remaining rule kinds" — [GitHub API: repos/Scouren/GPurify/issues?state=open](https://api.github.com/repos/Scouren/GPurify/issues?state=open&per_page=100)
- #21 lists the kinds still lacking 45° support: "max_enclosure, full_width, enclosure with width:/below:, asymmetric/adjacent with a 45-degree inner, extension ..., overlap, cut_size, max_width, EOL, run-length, corner, wide and table spacings, density, cheesing, net_spacing, multi-patterning and the edge kinds" — [issue #21](https://github.com/Scouren/GPurify/issues/21)
- #20: "Left to do: Hierarchical processing; X2 wrote a design only. Flat processing stays the oracle." — [issue #20](https://github.com/Scouren/GPurify/issues/20)
- #16: left to do "ERC, LVS and PEX, net_spacing (runs without nets), changed-nets-only scoping, stages, waivers and custom rules" — [issue #16](https://github.com/Scouren/GPurify/issues/16)
- #11: left to do "Conformal dielectrics in the field solve; the interface window is truncated" — [issue #11](https://github.com/Scouren/GPurify/issues/11)
- #6: left to do "PRL, centre-to-centre, centre-and-edge, same-net/same-metal, cross-layer tables, EXACTALIGNED, ORTHOGONAL" — [issue #6](https://github.com/Scouren/GPurify/issues/6)
- Stale bodies: #18 quotes DRC-116 as `missing`, #12 PEX-013 as `missing`, #9 LVS-033 as `missing`, #10 LVS-067 as `missing`, while the current catalog marks all four `partial` — [issues #18, #12, #9, #10](https://api.github.com/repos/Scouren/GPurify/issues?state=open&per_page=100); [catalog L95, L252, L128, L148](/home/user/GPurify/tests/check-catalog.tsv)
- Open PR #28: dependabot bump of `cachix/install-nix-action` — [GitHub API](https://api.github.com/repos/Scouren/GPurify/issues?state=open&per_page=100)
- Closed issues include "2.0" items now landed: #23 ERC-E14 simulated currents, #24 PEX-017 simulator-ready netlist, #25 deck matching statements, #26 asap7 deck, #22 SPEF coupling listing, #27 docs site — [GitHub API: state=closed](https://api.github.com/repos/Scouren/GPurify/issues?state=closed&per_page=100)
- Docs link issues under `github.com/OpenFAT/GPurify/issues/<n>` with the same numbers (2-21, 23, 25); the OpenFAT repository itself was not reachable from this session (HTTP 403, access not enabled) — [docs/src/reference/run-features.md](/home/user/GPurify/docs/src/reference/run-features.md)

### Inferences
- The issue tracker mirrors a subset (19 of 101) of the non-implemented catalog rows; there is no issue for OASIS input, a result database / viewer export, foreign deck import, distributed execution, hierarchical LVS, multi-feed power grids, or foundry-format PEX stacks, so those gaps are undeclared as planned work.
- No external user reports or feature requests are visible (all issues are author-migrated catalog rows with no comments).

### Gaps
- Issues on the upstream `OpenFAT/GPurify` repository could not be read; if it has additional or newer issues they are not reflected here.
