# Open issues on Scouren/GPurify (fetched 2026-12-10 via GitHub REST API)

Source: https://github.com/Scouren/GPurify/issues (state=open). 20 open issues, all labelled enhancement. Issue text is reproduced verbatim below; treat it as the maintainers' own statement of open work.

## Issue #2: DRC-028: Influence / stub spacing near wide metal

URL: https://github.com/Scouren/GPurify/issues/2
Labels: enhancement
Created: 2026-10-29T23:25:08Z  Updated: 2026-10-29T23:25:08Z  Comments: 0

> Migrated from OmarSiwy/GPurify#2 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#37, which was deleted with that repository. Body as filed there._

Catalog row **DRC-028** (Influence / stub spacing near wide metal), status `partial`, kinds `attached_wide_spacing`, oracle `FR; SE; MR; SY; TX:KL`.

**Left to do:** Stub-width RANGE and SPACINGTABLE INFLUENCE (two stubs near a wide wire); re-read LEF/LEF58 text and TritonRoute before starting (X1 researched, did not start).

**Current catalog note:** attached_wide_spacing holds LEF SPACING RANGE INFLUENCE (a stub within influenceLength of the wide wire inherits its spacing; LEF example tested); its stub-width RANGE and SPACINGTABLE INFLUENCE (two stubs near a wide wire) are missing, and the square growth holds a little more near a wide corner (fails closed)

Sources: `LEF:SPACING RANGE INFLUENCE,SPACINGTABLE INFLUENCE; SKY:m1.3a; drt`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #3: DRC-032: Corner spacing (convex/concave, corner-to-corner)

URL: https://github.com/Scouren/GPurify/issues/3
Labels: enhancement
Created: 2026-10-29T23:25:09Z  Updated: 2026-10-29T23:25:09Z  Comments: 0

> Migrated from OmarSiwy/GPurify#3 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#40, which was deleted with that repository. Body as filed there._

Catalog row **DRC-032** (Corner spacing (convex/concave, corner-to-corner)), status `partial`, kinds `corner_to_corner, convex_corner_spacing`, oracle `BM; FR; TX:KL; MR; SY`.

**Left to do:** CONCAVECORNER, the WIDTH table, SAMEMASK, CORNERONLY, EXCEPTJOGLENGTH, EXCEPTSAMENET/SAMEMETAL.

**Current catalog note:** convex_corner_spacing adds LEF58 CONVEXCORNER (the larger axis gap, CORNERTOCORNER Euclidean) and EXCEPTEOL; CONCAVECORNER, the WIDTH table and the SAMEMASK, CORNERONLY, EXCEPTJOGLENGTH and EXCEPTSAMENET/SAMEMETAL qualifiers are missing; sky130 poly.4 over-reports (limitations.md, "Shipped decks")

Sources: `LEF58_CORNERSPACING; A7:M1.S.6; GF:MT30.3; ISPD19; KL:corners; drt`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #4: DRC-033: Forbidden spacing ranges

URL: https://github.com/Scouren/GPurify/issues/4
Labels: enhancement
Created: 2026-10-29T23:25:11Z  Updated: 2026-10-29T23:25:11Z  Comments: 0

> Migrated from OmarSiwy/GPurify#4 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#41, which was deleted with that repository. Body as filed there._

Catalog row **DRC-033** (Forbidden spacing ranges), status `partial`, kinds `forbidden_spacing`, oracle `MR; SY; TX:KL`.

**Left to do:** MINSPANLENGTH/MAXSPANLENGTH, LEF58_FORBIDDENSPACING WIDTH/WITHIN/TWOEDGES, preferred direction.

**Current catalog note:** forbidden_spacing holds a closed gap range between facing edges running longer than a PRL (LEF58_TWOWIRESFORBIDDENSPACING as drt reads it); its MINSPANLENGTH/MAXSPANLENGTH, LEF58_FORBIDDENSPACING's WIDTH/WITHIN/TWOEDGES, and a preferred direction are missing

Sources: `LEF58_FORBIDDENSPACING; LEF58_TWOWIRESFORBIDDENSPACING; drt`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #5: DRC-035: Pitch / exact pitch / on-track

URL: https://github.com/Scouren/GPurify/issues/5
Labels: enhancement
Created: 2026-10-29T23:25:13Z  Updated: 2026-10-29T23:25:13Z  Comments: 0

> Migrated from OmarSiwy/GPurify#5 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#42, which was deleted with that repository. Body as filed there._

Catalog row **DRC-035** (Pitch / exact pitch / on-track), status `partial`, kinds `exact_pitch`, oracle `FR; MR; SY`.

**Left to do:** Track grids: LEF PITCH, LEF58_PITCH, LEF58_RIGHTWAYONGRIDONLY.

**Current catalog note:** exact_pitch holds neighbouring rectangles to an exact centre-to-centre pitch (A7 FIN.S.1, GATE.S.1); track grids (LEF PITCH, LEF58_PITCH, LEF58_RIGHTWAYONGRIDONLY) are missing. Also covers gridded-design rules (Liebmann 2003; Jhaveri 2010)

Sources: `A7:FIN.S.1,GATE.S.1; LEF:PITCH; LEF58_PITCH; LEF58_RIGHTWAYONGRIDONLY; drt`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #6: DRC-063: Cut-class spacing tables

URL: https://github.com/Scouren/GPurify/issues/6
Labels: enhancement
Created: 2026-10-29T23:25:14Z  Updated: 2026-10-29T23:25:14Z  Comments: 0

> Migrated from OmarSiwy/GPurify#6 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#43, which was deleted with that repository. Body as filed there._

Catalog row **DRC-063** (Cut-class spacing tables), status `partial`, kinds `cut_class_spacing`, oracle `FR; MR; SY; TX:KL`.

**Left to do:** Cut-class spacing table cells beyond SIDE/END: PRL, centre-to-centre, centre-and-edge, same-net/same-metal, cross-layer tables, EXACTALIGNED, ORTHOGONAL.

**Current catalog note:** Class-pair SIDE/END cells only: the PRL second value, CENTERTOCENTER and CENTERANDEDGE cells, SAMENET/SAMEMETAL and LAYER tables, EXACTALIGNEDSPACING and LEF SPACINGTABLE ORTHOGONAL are missing

Sources: `LEF58_SPACINGTABLE cut; LEF:SPACINGTABLE ORTHOGONAL; drt`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #7: LVS-002: Implicit joins (same-label disjoint shapes, must-connect)

URL: https://github.com/Scouren/GPurify/issues/7
Labels: enhancement
Created: 2026-10-29T23:25:16Z  Updated: 2026-10-29T23:25:16Z  Comments: 0

> Migrated from OmarSiwy/GPurify#7 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#45, which was deleted with that repository. Body as filed there._

Catalog row **LVS-002** (Implicit joins (same-label disjoint shapes, must-connect)), status `partial`, kinds `lvs.label_conflict,deck:lvs`, oracle `SY; TX:KL; MR`.

**Left to do:** LEF58_MUSTJOINALLPORTS reading; remaining implicit-join forms.

**Current catalog note:** Same-label disjoint shapes are not joined by default: reported as label_conflict, only with --reference (lvs::check_layout), located on the labelled shapes (F70). The deck's `lvs connect_implicit "pattern"` (glob) and `lvs connect_explicit "a" "b"` declare must-connect nets, joined for the comparison (lvs::join_must_connect, KLayout connect_implicit/connect_explicit), their open still reported as a label_conflict warning, as KLayout warns for a top cell. LEF58_MUSTJOINALLPORTS is not read

Sources: `KL:connect_implicit,connect_explicit; LEF58_MUSTJOINALLPORTS; CAL:VIRTUAL CONNECT COLON,VIRTUAL CONNECT NAME`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #8: LVS-005: Short isolation / localisation

URL: https://github.com/Scouren/GPurify/issues/8
Labels: enhancement
Created: 2026-10-29T23:25:18Z  Updated: 2026-10-29T23:25:18Z  Comments: 0

> Migrated from OmarSiwy/GPurify#8 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#46, which was deleted with that repository. Body as filed there._

Catalog row **LVS-005** (Short isolation / localisation), status `partial`, kinds `lvs.net_seed_conflict,lvs.short_path`, oracle `SY; MR`.

**Left to do:** Isolating opens (Calibre LVS ISOLATE OPENS form) and short localisation beyond lvs.short_path.

**Current catalog note:** Reported in every run, DRC-only included, naming both labelled shapes, located at the first; no abort. The short's path follows as lvs.short_path: the fewest polygons joining the two labelled shapes through the extraction's joins (NetTable::path, breadth first, deterministic), one row per step between consecutive polygons (Calibre LVS ISOLATE SHORTS, ICV ShortFinder); a cut is no step, and the path is the shortest, not every route. Opens are not isolated: one reference net split over several layout nets shows only as label_conflict where labelled, never as an open path (CAL:LVS ISOLATE OPENS)

Sources: `CAL:LVS ISOLATE SHORT,LVS ISOLATE OPENS; ICV:ShortFinder; PEG`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #9: LVS-033: Black boxes

URL: https://github.com/Scouren/GPurify/issues/9
Labels: enhancement
Created: 2026-10-29T23:25:19Z  Updated: 2026-10-29T23:25:19Z  Comments: 0

> Migrated from OmarSiwy/GPurify#9 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#47, which was deleted with that repository. Body as filed there._

Catalog row **LVS-033** (Black boxes), status `missing`, kinds `-`, oracle `SY`.

**Left to do:** Black-box cells (compare ports only); needs reference/layout cell correspondence.

**Current catalog note:** —

Sources: `KL:blank_circuit; NG:model blackbox`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #10: LVS-067: Subcircuit-modelled devices (rsubcircuit, fixed cells: VPP, ESD)

URL: https://github.com/Scouren/GPurify/issues/10
Labels: enhancement
Created: 2026-10-29T23:25:21Z  Updated: 2026-10-29T23:25:21Z  Comments: 0

> Migrated from OmarSiwy/GPurify#10 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#50, which was deleted with that repository. Body as filed there._

Catalog row **LVS-067** (Subcircuit-modelled devices (rsubcircuit, fixed cells: VPP, ESD)), status `missing`, kinds `-`, oracle `SY`.

**Left to do:** Subcircuit-modelled devices (rsubcircuit, fixed cells such as VPP caps) as LVS device kinds.

**Current catalog note:** sky130 VPP caps have no marker (limitations.md)

Sources: `MAG:subcircuit kinds; IHP LVS decks`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #11: PEX-003: Coupling C (same-layer and cross-layer)

URL: https://github.com/Scouren/GPurify/issues/11
Labels: enhancement
Created: 2026-10-29T23:25:23Z  Updated: 2026-10-29T23:25:23Z  Comments: 0

> Migrated from OmarSiwy/GPurify#11 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#51, which was deleted with that repository. Body as filed there._

Catalog row **PEX-003** (Coupling C (same-layer and cross-layer)), status `partial`, kinds `pex:quasistatic`, oracle `TX:FastCap,MAG; CF; MR; SY`.

**Left to do:** Conformal dielectrics in the field solve; the interface window is truncated (polarisation beyond it left out).

**Current catalog note:** The field solve meshes each horizontal interface of the stratified stack (each pex row's dielectric fills up to the next row's height) over a window around the solved nets, FastCap's multi-dielectric formulation; the polarisation beyond the window is left out, and the collocated interface rows make the matrix reciprocal only to the discretisation (refused past 5 %, reported symmetrised). No conformal dielectrics, no per-layer dielectric beside a wire; the closed forms see one permittivity per layer. The substrate is a grounded plane at height 0 (testing-plan F24); a shape at height 0 (well, diffusion) is a junction, out of the field and in closed form, so the field reads metal over another net's junction as coupling to ground (F73); a junction layer needs no dielectric (F94)

Sources: `CAL:xACT3D; SRC; QNT; FasterCap`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #12: PEX-013: Substrate network extraction (substrate and well resistance and coupling)

URL: https://github.com/Scouren/GPurify/issues/12
Labels: enhancement
Created: 2026-10-29T23:25:24Z  Updated: 2026-10-29T23:25:24Z  Comments: 0

> Migrated from OmarSiwy/GPurify#12 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#53, which was deleted with that repository. Body as filed there._

Catalog row **PEX-013** (Substrate network extraction (substrate and well resistance and coupling)), status `missing`, kinds `-`, oracle `CF`.

**Left to do:** Substrate network from a deck-stated layered substrate profile (resistivity, thickness per layer); oracle: uniform spreading-resistance closed form.

**Current catalog note:** —

Sources: `QNT:RFIC; SRC:datasheet`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #13: FLOW-005: In-design / live DRC

URL: https://github.com/Scouren/GPurify/issues/13
Labels: enhancement
Created: 2026-10-29T23:25:26Z  Updated: 2026-10-29T23:25:26Z  Comments: 0

> Migrated from OmarSiwy/GPurify#13 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#54, which was deleted before its body was copied. Rebuilt from the catalog row it was filed from (the Rust tool's `docs/check-catalog.tsv`), in the template its sibling issues used, so the wording may differ from the original._

Catalog row **FLOW-005** (In-design / live DRC), status `partial`, kinds `lib:deck`, oracle `FR; MR`.

**Left to do:** Shared-deck library (Philis) is the first step

**Current catalog note:** Shared-deck library (Philis) is the first step

Sources: `CAL:RealTime; ICV:Live; PEG`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #14: FLOW-006: User-programmable rules

URL: https://github.com/Scouren/GPurify/issues/14
Labels: enhancement
Created: 2026-10-29T23:25:27Z  Updated: 2026-10-29T23:25:27Z  Comments: 0

> Migrated from OmarSiwy/GPurify#14 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#55, which was deleted before its body was copied. Rebuilt from the catalog row it was filed from (the Rust tool's `docs/check-catalog.tsv`), in the template its sibling issues used, so the wording may differ from the original._

Catalog row **FLOW-006** (User-programmable rules), status `partial`, kinds `deck:rust`, oracle `SY; MR`.

**Left to do:** DRC custom rules as Rust fn pointers (deck::CustomRule via DeckBuilder::custom; runner owns accounting) and gpurify::cli::main_with for a binary with its own decks; ERC custom rules and a KLayout snippet per rule not yet (deck-library plan P5)

**Current catalog note:** DRC custom rules as Rust fn pointers (deck::CustomRule via DeckBuilder::custom; runner owns accounting) and gpurify::cli::main_with for a binary with its own decks; ERC custom rules and a KLayout snippet per rule not yet (deck-library plan P5)

Sources: `CAL:TVF; KL:Ruby/Python`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #15: FLOW-007: Fill insertion (density-driven, timing-aware)

URL: https://github.com/Scouren/GPurify/issues/15
Labels: enhancement
Created: 2026-10-29T23:25:29Z  Updated: 2026-10-29T23:25:29Z  Comments: 0

> Migrated from OmarSiwy/GPurify#15 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#56, which was deleted before its body was copied. Rebuilt from the catalog row it was filed from (the Rust tool's `docs/check-catalog.tsv`), in the template its sibling issues used, so the wording may differ from the original._

Catalog row **FLOW-007** (Fill insertion (density-driven, timing-aware)), status `partial`, kinds `deck:fill`, oracle `TX:KL; SY`.

**Left to do:** timing-aware fill (SmartFill), staggered or multi-size fill, cover_density, density_balance and density_cmp targets, an OpenROAD density_fill differential

**Current catalog note:** gpurify fill (gpurify::engine::fill), configured by deck `fill <layer> for <density layer> size space keep avoid [..]` lines: square fill on a grid from the die corner, `keep` from the avoid layers (drawn metal, no-fill regions: DRC-074), `space` from fill already drawn, until every window of each density and global_density rule on the density layer reaches its minimum without passing a maximum, written into the layout's GDS and reported by the deck's own DRC (fill width, spacing and fill-to-drawn spacing, DRC-073, are the deck's rules on the fill). Exact against KLayout Cell#fill_region on maximal fill. Not done: timing-aware fill (SmartFill), staggered or multi-size fill, cover_density, density_balance and density_cmp targets, an OpenROAD density_fill differential

Sources: `KL:fill; OR:density_fill; CAL:SmartFill; ICV; PEG`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #16: FLOW-008: Incremental / ECO re-verification (changed regions or nets only)

URL: https://github.com/Scouren/GPurify/issues/16
Labels: enhancement
Created: 2026-10-29T23:25:30Z  Updated: 2026-10-29T23:25:30Z  Comments: 0

> Migrated from OmarSiwy/GPurify#16 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#57, which was deleted before its body was copied. Rebuilt from the catalog row it was filed from (the Rust tool's `docs/check-catalog.tsv`), in the template its sibling issues used, so the wording may differ from the original._

Catalog row **FLOW-008** (Incremental / ECO re-verification (changed regions or nets only)), status `partial`, kinds `lib:incremental`, oracle `MR; SY`.

**Left to do:** ERC, LVS and PEX, net_spacing (runs without nets), changed-nets-only scoping, stages, waivers and custom rules

**Current catalog note:** gpurify::engine::incremental::recheck: after an edit of a layout held in memory, the local DRC kinds run again only on the clusters of shapes within their reach of what the edit added or removed, and keep the previous run's other findings; the density, whole-design, net, stack and colouring kinds run whole. Equal to a full run on random edits (metamorphic, merge and nightly depth). A library interface (FLOW-005's consumer), with no command: the CLI keeps no run state. Not done: ERC, LVS and PEX, net_spacing (runs without nets), changed-nets-only scoping, stages, waivers and custom rules

Sources: `PEG; SRC:datasheet`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #17: FLOW-009: Automated DRC-clean layout enhancement (via and power-grid insertion)

URL: https://github.com/Scouren/GPurify/issues/17
Labels: enhancement
Created: 2026-10-29T23:25:32Z  Updated: 2026-10-29T23:25:32Z  Comments: 0

> Migrated from OmarSiwy/GPurify#17 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#58, which was deleted before its body was copied. Rebuilt from the catalog row it was filed from (the Rust tool's `docs/check-catalog.tsv`), in the template its sibling issues used, so the wording may differ from the original._

Catalog row **FLOW-009** (Automated DRC-clean layout enhancement (via and power-grid insertion)), status `partial`, kinds `drc:enhance, deck:widen`, oracle `SY; MR`.

**Left to do:** new power straps or via arrays (power-grid insertion proper), wire spreading, timing-aware choices

**Current catalog note:** gpurify enhance (gpurify::engine::enhance): a second cut beside each single-cut via a deck via_redundancy rule measures, where the rule finds room or, for a dead via, with each metal extended under it; and strap sides widened per deck `widen <layer> net "<glob>" by <len>`; an edit touching another net is never tried and one adding a DRC finding is taken back, so the output has no finding the input lacked and the redundant-via rate does not fall. Not done: new power straps or via arrays (power-grid insertion proper), wire spreading, timing-aware choices

Sources: `CAL:DesignEnhancer`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #18: DRC-116: Curvilinear / all-angle tolerance DRC

URL: https://github.com/Scouren/GPurify/issues/18
Labels: enhancement
Created: 2026-10-29T23:25:34Z  Updated: 2026-10-29T23:25:34Z  Comments: 0

> Migrated from OmarSiwy/GPurify#18 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#59, which was deleted with that repository. Body as filed there._

Catalog row **DRC-116** (Curvilinear / all-angle tolerance DRC), status `missing`, kinds `-`, oracle `-`.

**Left to do:** Arbitrary angles (stage 3 of the all-angle work): design on an exact rational or integer grid, or record what blocks it.

**Current catalog note:** In scope since 2026-10-11 (was: Rectilinear only)

Sources: `CAL; SIL; EMP`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #19: DRC-121: Selection by shape class, net or angle; covering/overlapping; anisotropic size

URL: https://github.com/Scouren/GPurify/issues/19
Labels: enhancement
Created: 2026-10-29T23:25:35Z  Updated: 2026-10-29T23:25:35Z  Comments: 0

> Migrated from OmarSiwy/GPurify#19 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#60, which was deleted with that repository. Body as filed there._

Catalog row **DRC-121** (Selection by shape class, net or angle; covering/overlapping; anisotropic size), status `partial`, kinds `deck:derived`, oracle `TX:KL; MR; SY`.

**Left to do:** Selection by net (needs derivation after extraction); X2 wrote a design only.

**Current catalog note:** No selection by net: derived layers are computed before nets are extracted, and connectivity may read derived layers, so a layer selected by net needs a second derivation after extraction (a design is in the X2 report). A derived layer does carry its conductors' nets for net spacing (DRC-081)

Sources: `KL:rectangles,covering,overlapping,sized(dx,dy)`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #20: DRC-123: Hierarchical processing

URL: https://github.com/Scouren/GPurify/issues/20
Labels: enhancement
Created: 2026-10-29T23:25:37Z  Updated: 2026-10-29T23:25:37Z  Comments: 0

> Migrated from OmarSiwy/GPurify#20 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#61, which was deleted with that repository. Body as filed there._

Catalog row **DRC-123** (Hierarchical processing), status `partial`, kinds `ingest:flatten`, oracle `MR`.

**Left to do:** Hierarchical processing; X2 wrote a design only. Flat processing stays the oracle.

**Current catalog note:** Flattened at load (gds::Library::flatten); a scale issue, not correctness. Hierarchical processing (KLayout deep mode) needs per-cell rule evaluation with context-dependent interactions; a design is in the X2 report

Sources: `KL:deep`. Follow the agent rules (oracle-first tests, public sources only, values deck-supplied where a foundry keeps them private, KLayout/Netgen/foundry differentials where they apply) and update `docs/check-catalog.tsv` with the row.

---

## Issue #21: DRC: 45-degree support in the remaining rule kinds

URL: https://github.com/Scouren/GPurify/issues/21
Labels: enhancement
Created: 2026-10-29T23:25:38Z  Updated: 2026-10-29T23:25:38Z  Comments: 0

> Migrated from OmarSiwy/GPurify#21 — issue opened by **OmarSiwy** on 2026-10-27.

_Moved from UW-ASIC/GPurify#62, which was deleted with that repository. Body as filed there._

Stage 2 of the all-angle work (H12/H12b) covers width, notch, space, area, hole area, edge length, forbidden, min/noncoincident/asymmetric/adjacent enclosure (rectangular inner), inside and contains. Remaining: max_enclosure, full_width, enclosure with width:/below:, asymmetric/adjacent with a 45-degree inner, extension (needs a new KLayout comparison class of 45-degree bars crossing rectangles), overlap, cut_size, max_width, EOL, run-length, corner, wide and table spacings, density, cheesing, net_spacing, multi-patterning and the edge kinds. Each: hand-derived cases, 8 symmetries, KLayout mirror on random octilinear layouts, foundry decks.

---

