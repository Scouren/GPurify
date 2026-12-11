# Proprietary signoff DRC feature set (Calibre, IC Validator, Pegasus) versus GPurify

Researcher notes, compiled 2026-12-10. DRC domain only (multi-patterning, antenna, density/fill,
pattern matching and DFM included).

**How to read these notes (limits of this session).**

- Every vendor page I tried to open (`resources.sw.siemens.com`, `blogs.sw.siemens.com`,
  `www.siemens.com`, `www.cadence.com`, `coverity.com`) failed to resolve: the session's network
  allowlist blocks them. GitHub access to other repositories (ASAP7's Calibre deck) was also
  refused. The shared web-search budget ran out after about 45 queries. So every web finding
  below is what the search tool relayed from the linked page, not a full read of the page.
  Wording in quotation marks is as relayed; check the page before quoting it in print.
- Vendor numbers are marketing claims unless marked otherwise. Each carries its date.
- GPurify status comes from the local checkout: `tests/check-catalog.tsv` (row ids such as
  `DRC-029`, `ERC-A3`, `FLOW-001`) and `docs/src/reference/`. Status words: **has**, **partial**,
  **missing**, **unknown**. The catalog's own word `expressible` (no dedicated kind, written with
  generic kinds) is reported as "has (expressible)".
- Things I know from prior reading but could not source in this session are in the Gaps
  sections, labelled "unsourced background". Treat them as leads, not facts.

## 1. Rule classes that foundry signoff decks require (mature and advanced nodes)

### Takeaway

GPurify already has a row for almost every publicly documented rule class, and the mature-node
classes (width, space, tables, enclosure, area, density, antenna, latch-up, voltage spacing) are
mostly `implemented`. Of the 106 DRC rows, 56 are `implemented`, 44 `partial` and 6 `expressible`.
The gap is at advanced nodes: 24 of the partial rows are routing rules that lack LEF58
qualifiers, SAQP and SALELE decomposition are absent, and there are no rows at all for
EUV-specific or GAA-specific rules, whose definitions are not public.

### Cited Findings

**Scale and trend**

- At 28 nm "a typical DRC deck will have about 2,500 rules", needing roughly 15,000 lines of code
  to check (trade press, older article) — [SemiWiki](https://semiwiki.com/?p=519)
- Design-rule growth sped up after 28 nm because of finFETs and multi-patterning; the growth
  figure is sourced to Mentor (now Siemens), with a dotted line for EUV's expected reduction in
  multi-patterning; below 28 nm, rule decks are unique to each foundry —
  [Semiconductor Engineering, "Design Rule Complexity Rising"](https://semiengineering.com/design-rule-complexity-rising)
- A SemiEngineering roundtable puts design-rule complexity as "driven more than 60% to 70% by
  patterning" (etch and CMP as much as lithography). Attribution to this exact page is not
  confirmed — [Semiconductor Engineering, "Design Rules Explode At New Nodes"](https://semiengineering.com/design-rules-explode-at-new-nodes-3)
- "At 3nm and below, sign-off DRC requires highly specialized rules for multiple patterning and
  EUV lithography"; EUV "relieved some multi-patterning burdens but introduced stochastic defects
  and new mask rules"; foundries keep expanding decks for EUV, multi-patterning and
  gate-all-around devices (vendor blog, October 2025) —
  [Siemens Calibre blog 2025-10-06](https://blogs.sw.siemens.com/calibre/2025/10/06/design-rule-checking-in-todays-integrated-circuit-design-environment);
  [Siemens DRC guide 2025-10-30](https://blogs.sw.siemens.com/calibre/2025/10/30/design-rule-checking-guide)
- The public statement of most advanced routing rules is the LEF/DEF 5.8 Language Reference
  (Product Version 5.8, September 2022 copy), whose `LEF58_*` properties include layer-level
  CORNERSPACING, MINSTEP and SPACING, and library-level CELLEDGESPACINGTABLE, CUTMASKTRACK and
  STACKVIARULE — [LEF/DEF 5.8 reference mirror](https://wyz569.github.io/virtuoso/doc/lefdefref/LEFSyntax.html);
  [second mirror](https://coriolis.lip6.fr/doc/lefdef/lefdefref/LEFSyntax.html)
- The three self-aligned multi-patterning flows used for metal at 5 nm and below are SADP, SAQP
  and SALELE; all need cut masks to define line ends, and the cut shapes carry their own rules:
  cut width, minimum and maximum cut length, and tip-to-tip, side-to-side and corner-to-corner
  spacing between cuts (vendor blog, 2020) —
  [Siemens SAMP cut-mask blog 2020-09-09](https://blogs.sw.siemens.com/calibre/2020/09/09/samp-series-finishes-with-samp-cut-mask-decomposition-techniques/);
  [Siemens track-decomposition blog 2020-04-21](https://blogs.sw.siemens.com/calibre/2020/04/21/track-decomposition-for-samp-processes-what-you-need-to-know/)
- Triple and quadruple patterning are "not just linearly more difficult, but actually
  exponentially more difficult to solve" than double patterning (vendor blog, 10 nm era) —
  [Siemens Calibre blog](https://blogs.sw.siemens.com/calibre/?p=773)
- Voltage-dependent spacing makes the required space depend on absolute voltage or on the
  voltage difference between neighbouring wires. The older method is hand-placed voltage marker
  layers; Calibre PERC propagates supply voltages to internal nodes with user-definable
  propagation rules and writes text markers that the unmodified signoff DRC deck reads (vendor
  blogs 2015-2016 and a later technical paper) —
  [Siemens blog 2016-02-02](https://blogs.sw.siemens.com/calibre/2016/02/02/an-automated-solution-for-voltage-aware-drc/);
  [Siemens blog 2015-08-18](https://blogs.sw.siemens.com/calibre/2015/08/18/automate-those-voltage-dependent-drc-checks/);
  [Siemens technical paper](https://resources.sw.siemens.com/en-US/white-paper-calibre-perc-advanced-voltage-aware-drc-delivers-exacting-accuracy-for)
- Silicon-photonics rules relate several measurements, for example a taper's minimum width to
  its end angle, and are written as equations (eqDRC) rather than fixed limits (vendor blogs,
  2015-2017) —
  [Siemens blog 2017-01-16](https://blogs.sw.siemens.com/calibre/2017/01/16/using-calibre-eqdrc-verification-methodology-for-curved-layouts-in-silicon-photonics/);
  [Siemens blog 2015-11-17](https://blogs.sw.siemens.com/calibre/2015/11/17/design-rule-checking-for-silicon-photonics/)

**Catalogue 1A: classes needed at every node (180 nm to 28 nm and below)**

The "public statement" column names the LEF keyword or vendor statement as GPurify's catalog
records it in its `sources` column (`tests/check-catalog.tsv`); LEF keywords are defined in the
[LEF/DEF 5.8 reference](https://coriolis.lip6.fr/doc/lefdef/lefdefref/LEFSyntax.html), which I did
not re-read keyword by keyword in this session.

| # | Rule class | Public statement | GPurify | Basis |
|---|---|---|---|---|
| R01 | Minimum and maximum width | LEF WIDTH, MINWIDTH, MAXWIDTH | has | DRC-010, DRC-012 |
| R02 | Same-layer spacing, notch | LEF SPACING, NOTCHLENGTH | has | DRC-023, DRC-024 |
| R03 | Width-dependent and run-length spacing tables | LEF SPACINGTABLE PARALLELRUNLENGTH | has | DRC-025, DRC-026 |
| R04 | Two-widths spacing table | LEF SPACINGTABLE TWOWIDTHS | partial (negative run length undefined) | DRC-027 |
| R05 | Influence / stub spacing near wide metal | LEF SPACING RANGE INFLUENCE | partial | DRC-028 |
| R06 | Minimum area, hole area, maximum area | LEF AREA, MINENCLOSEDAREA, LEF58_AREA | has; LEF58_AREA exceptions not modelled | DRC-017, DRC-019, DRC-018 |
| R07 | Minimum step, jog, edge length | LEF MINSTEP, LEF58_MINSTEP | partial | DRC-020 |
| R08 | Enclosure: all sides, opposite sides, maximum, non-coincident | LEF ENCLOSURE | has | DRC-040, DRC-041, DRC-044, DRC-054 |
| R09 | Enclosure: end-of-line and width-dependent tables | LEF58_ENCLOSURE EOL, LEF58_ENCLOSURETABLE | partial | DRC-042, DRC-043 |
| R10 | Extension, overlap, separation, containment, forbidden overlap | foundry manuals (sky130, gf180, IHP) | has | DRC-045 to DRC-050 |
| R11 | Off-grid, acute angle, non-simple polygon | LEF MANUFACTURINGGRID; Calibre `FLAG ACUTE`, `FLAG NONSIMPLE` | has | DRC-001, DRC-003, DRC-004 |
| R12 | Allowed edge angles on every check | foundry manuals | partial: 45-degree and any-angle edges measured by about 12 kinds, every other kind refuses the layer | DRC-002, DRC-037, DRC-038 |
| R13 | Rectangle-only and square-only shapes | LEF58_RECTONLY | has | DRC-005 |
| R14 | Global and windowed density (window and step) | LEF MINIMUMDENSITY, MAXIMUMDENSITY, DENSITYCHECKWINDOW, DENSITYCHECKSTEP | has | DRC-070, DRC-071 |
| R15 | Density gradient between neighbouring windows | foundry manuals; Ouma 2002 | has (`density_cmp` `max_delta`) | DRC-071, DRC-113 |
| R16 | Density over a device, cover-dependent (waffle) density | sky130 manual | has | DRC-072, DRC-076 |
| R17 | Wide-metal slotting | IHP, gf180 manuals | partial | DRC-075 |
| R18 | Fill shape rules, no-fill regions | LEF FILLACTIVESPACING; foundry manuals | has (expressible) | DRC-073, DRC-074 |
| R19 | Antenna: per-layer, sidewall, cumulative, cut, diode credit, oxide classes | LEF ANTENNA* keywords; foundry manuals | has | ERC-A1 to ERC-A13 |
| R20 | Antenna on macro pins (hierarchical) and fix hints | LEF PIN antenna data | partial | ERC-A14, ERC-A15 |
| R21 | Latch-up: maximum distance to a tap, tap per well, guard rings | foundry manuals | has (voltage-aware aggressor and victim partial) | ERC-D1, ERC-D1a, ERC-D1b, ERC-D2 to ERC-D9 (ERC-D5 partial), DRC-085 |
| R22 | Same-net versus different-net spacing | LEF SPACING SAMENET | has on one layer; partial across layers and wells | DRC-080, DRC-081 |
| R23 | Voltage-dependent spacing and HV tag propagation | LEF58_VOLTAGESPACING; Calibre, IC Validator, Pegasus | has | DRC-082, DRC-083 |
| R24 | Floating metal, must-join ports, shorts | sky130 x.22; LEF58_MUSTJOINALLPORTS | partial; shorts has | DRC-084, DRC-086 |
| R25 | Device-family rules, per-chip counts, region and cell exemptions | foundry manuals | has | DRC-090, DRC-091, DRC-092 |
| R26 | Seal ring, frame, scribe, cell-name rules | foundry manuals; Calibre `DRC MAXIMUM CELL NAME LENGTH` | partial | DRC-095, DRC-097 |
| R27 | Pads, bumps, pillars | foundry manuals | has (expressible) | DRC-096 |
| R28 | Recommended rules reported as warnings | foundry manuals | has | DRC-110 |
| R29 | Layout input exceptions graded error or warning by the deck | Calibre `LAYOUT INPUT EXCEPTION SEVERITY`, `DRC MAXIMUM VERTEX` | partial (one fixed answer per case, no grading) | DRC-124 |

**Catalogue 1B: advanced-node routing classes (16/14 nm and below)**

| # | Rule class | Public statement | GPurify | Basis |
|---|---|---|---|---|
| R30 | End-of-line spacing with qualifiers | LEF SPACING ENDOFLINE, LEF58_SPACING ENDOFLINE | partial | DRC-029 |
| R31 | End-of-line extension and keep-out | LEF58_EOLEXTENSIONSPACING, LEF58_EOLKEEPOUT | partial | DRC-030 |
| R32 | Tip-to-tip and tip-to-side by width class | ASAP7 M1.S.2 to S.5, M4.S.3, M4.S.4 | partial | DRC-031 |
| R33 | Corner spacing, convex and concave | LEF58_CORNERSPACING | partial (CONCAVECORNER, width table, SAMEMASK and other qualifiers missing) | DRC-032 |
| R34 | Forbidden spacing and forbidden pitch ranges | LEF58_FORBIDDENSPACING, LEF58_TWOWIRESFORBIDDENSPACING | partial | DRC-033 |
| R35 | Maximum spacing (lonely via) | LEF58_MAXSPACING | partial | DRC-034 |
| R36 | Pitch, exact pitch, on-track, gridded design | LEF PITCH, LEF58_PITCH, LEF58_RIGHTWAYONGRIDONLY | partial: exact pitch only, track grids missing | DRC-035 |
| R37 | Span-length table | LEF58_SPANLENGTHTABLE | partial | DRC-036 |
| R38 | Discrete (allowed) width table | LEF58_WIDTHTABLE | partial | DRC-015 |
| R39 | Wrong-direction width and spacing; direction-dependent spacing | LEF58_WIDTH WRONGDIRECTION, LEF58_SPACING WRONGDIRSPACING | partial | DRC-016, DRC-055 |
| R40 | Cut classes and exact cut sizes | LEF58_CUTCLASS | has | DRC-013, DRC-014 |
| R41 | Cut-class spacing tables | LEF58_SPACINGTABLE (cut), SPACINGTABLE ORTHOGONAL | partial (SIDE/END cells only) | DRC-063 |
| R42 | Centre-to-centre, adjacent-cut and array spacing | LEF ADJACENTCUTS, ARRAYSPACING, LEF58_ARRAYSPACING | has | DRC-061, DRC-062 |
| R43 | Minimum cut count, redundant via | LEF MINIMUMCUT, LEF58_MINIMUMCUT | partial | DRC-066 |
| R44 | Via stacking limits, cross-layer cut spacing | LEF MAXVIASTACK, SPACING LAYER STACK | has | DRC-065 |
| R45 | Metal-width-dependent via choice | LEF58_METALWIDTHVIAMAP | has | DRC-067 |
| R46 | Cut keep-out zone by cut class | LEF58_KEEPOUTZONE | partial | DRC-126 |
| R47 | Exact alignment of line ends and vias | LEF58_SPACING EXACTALIGNED | partial (one ASAP7 rule; LEF form undefined publicly) | DRC-053 |
| R48 | Protrusion width | LEF PROTRUSIONWIDTH | partial | DRC-125 |
| R49 | Diagonal width and spacing | LEF DIAGWIDTH, DIAGSPACING, DIAGMINEDGELENGTH | partial | DRC-038 |
| R50 | Cell edge-type spacing between placed cells | LEF58_EDGETYPE, LEF58_CELLEDGESPACINGTABLE | partial (DEF input only) | DRC-127 |
| R51 | Fin and gate pitch, gate-shape rules, channel width and length | ASAP7 FIN.S.1, GATE.S.1; foundry manuals | pitch partial; gate shape and channel has | DRC-035, DRC-052, DRC-011 |

**Catalogue 1C: patterning rules**

| # | Rule class | Public statement | GPurify | Basis |
|---|---|---|---|---|
| R60 | Colouring legality (odd cycle) for a stated number of masks | Calibre, IC Validator, Pegasus decomposition checks | has (`colors` count) | DRC-100 |
| R61 | Decomposition error classes: anchor path, anchor self-conflict, same-mask self-conflict, minimum opposite-mask space | Calibre multi-patterning error classes | has | DRC-101 |
| R62 | Pre-coloured same-mask and different-mask spacing | LEF MASK, LEF58 SAMEMASK | partial (PARALLELSAMEMASK undefined publicly) | DRC-102 |
| R63 | Stitch legality | Calibre and IC Validator stitch checks | has (expressible); line-end, corner and via stitch bans not public | DRC-103 |
| R64 | Per-mask density and mask balance | Calibre per-colour density; Pegasus "color-balancing" ([Cadence datasheet](https://www.cadence.com/en_US/home/resources/datasheets/pegasus-verification-system-ds.html)) | has | DRC-104 |
| R65 | Trim and cut-metal layers | LEF58_TYPE TRIMMETAL, LEF58_TRIMMEDMETAL | has (expressible); further TRIMMETAL rules not public | DRC-105 |
| R66 | SADP mandrel, spacer and line-end legality | US 2015/0286764 A1; Xu, TCAD 2015 | partial (trim mask's own width, space and overlay not checked; bent lines not handled) | DRC-128 |
| R67 | SAQP and SALELE decomposition | [Siemens SAMP blogs](https://blogs.sw.siemens.com/calibre/2020/09/09/samp-series-finishes-with-samp-cut-mask-decomposition-techniques/) | missing | DRC-128 note |
| R68 | Cut-mask rules for SAMP: cut width, min and max cut length, tip-to-tip, side-to-side, corner-to-corner between cuts | [Siemens SAMP cut-mask blog](https://blogs.sw.siemens.com/calibre/2020/09/09/samp-series-finishes-with-samp-cut-mask-decomposition-techniques/) | partial (generic width, space and corner kinds apply to a cut layer; no SAMP-specific kind) | DRC-105, DRC-128, DRC-032 |
| R69 | Decomposition as an output: writing the coloured masks and generating the cut mask | Calibre "automated cut mask generation" ([Siemens](https://blogs.sw.siemens.com/calibre/2020/09/09/samp-series-finishes-with-samp-cut-mask-decomposition-techniques/)); IC Validator "native decomposition ('coloring') engine" and "automatic repair of DPT conflicts" ([EE Journal 2012](https://www.eejournal.com/industry_news/20120906-07/), [Synopsys datasheet](https://coverity.com/content/dam/synopsys/implementation&signoff/datasheets/ic-validator-ds.pdf)); Pegasus "multi-patterning decomposition" ([Cadence](https://www.cadence.com/en_US/home/resources/datasheets/pegasus-verification-system-ds.html)) | missing: the docs describe legality checks only, with no mask output | `docs/src/reference/drc/multi-patterning.md` |
| R70 | EUV-specific rules (stochastic-defect and mask rules) | [Siemens blog 2025-10-06](https://blogs.sw.siemens.com/calibre/2025/10/06/design-rule-checking-in-todays-integrated-circuit-design-environment) | unknown: no catalog row; rule definitions not public | none |
| R71 | GAA / nanosheet device rules | [Siemens DRC guide 2025-10-30](https://blogs.sw.siemens.com/calibre/2025/10/30/design-rule-checking-guide) | unknown: no catalog row; rule definitions not public | none |

**Catalogue 1D: DFM and model-based classes**

| # | Rule class | Public statement | GPurify | Basis |
|---|---|---|---|---|
| R80 | Pattern-matching rules | Calibre Pattern Matching ([Siemens](https://www.siemens.com/en-us/products/ic/calibre-design/physical-verification/pattern-matching/)); IC Validator "2D multi-shape pattern analysis" ([Synopsys datasheet](https://coverity.com/content/dam/synopsys/implementation&signoff/datasheets/ic-validator-ds.pdf)) | partial: exact single-layer match in 8 orientations with don't-care boxes; ranged (fuzzy) edges and multi-layer patterns missing | DRC-114 |
| R81 | Equation-based rules | Calibre eqDRC ([Siemens](https://blogs.sw.siemens.com/calibre/2017/01/16/using-calibre-eqdrc-verification-methodology-for-curved-layouts-in-silicon-photonics/)) | partial: only as a compiled custom rule; the text deck has no expression language | DRC-115, FLOW-006 |
| R82 | Critical-area analysis, shorts and opens, per defect-density distribution | Calibre YieldAnalyzer ([Siemens](https://www.siemens.com/lv-lv/products/ic/calibre-design/design-for-manufacturing/yield-analyzer/)) | partial: shorts only, by figure not by net; opens missing | DRC-112 |
| R83 | DFM scoring of recommended rules | Calibre YieldAnalyzer; GlobalFoundries DFM scoring on IC Validator ([SemiWiki 2017](https://semiwiki.com/eda/synopsys/7918-physical-verification-with-ic-validator/)) | partial | DRC-111 |
| R84 | Via redundancy checking and scoring | Calibre YieldAnalyzer ([Siemens](https://www.siemens.com/lv-lv/products/ic/calibre-design/design-for-manufacturing/yield-analyzer/)) | partial | DRC-117 |
| R85 | CMP hotspot checks from thickness simulation (depth-of-focus and similar) | Calibre CMP Analyzer ([Siemens](https://eda.sw.siemens.com/en-US/ic/calibre-design/design-for-manufacturing/cmp-analyzer)) | partial: first-order density model only, no topography simulation | DRC-113 |
| R86 | Litho hotspot simulation (process-window) | Calibre LFD (named in the task; not sourced this session) | missing: needs foundry optical and resist models | DRC-113 note |
| R87 | Layout-dependent-effect and stress rules | Calibre RealTime lists "layout-dependent effects analysis" ([Siemens blog 2017](https://blogs.sw.siemens.com/calibre/2017/07/25/in-design-signoff-drc-not-just-a-dream/)) | partial: LOD and WPE distances measured as device parameters in LVS; no DRC limit kind | LVS-074 |
| R88 | Curvilinear and all-angle tolerance checks | Calibre eqDRC for curved photonics layouts ([Siemens](https://blogs.sw.siemens.com/calibre/2017/01/16/using-calibre-eqdrc-verification-methodology-for-curved-layouts-in-silicon-photonics/)) | partial: any-angle edges exact on about 12 kinds; no tolerance option; no true curves | DRC-116 |
| R89 | Inter-die alignment for 3D stacks | Calibre 3DSTACK (per GPurify catalog) | has | DRC-129 |

### Inferences

- Calibre, IC Validator and Pegasus are each certified on TSMC N2P and A16 decks (section 6), so
  each can express every rule class those design rule manuals contain. The manuals are under
  NDA, so a class-by-class comparison beyond LEF 5.8 and the open PDKs cannot be made from public
  sources. GPurify's `partial` rows are measured against LEF 5.8 and OpenROAD's reading of it,
  which is the right public yardstick but is known to trail real N3/N2 decks.
- By row count in the DRC domain of `tests/check-catalog.tsv` (106 rows), GPurify's weakest
  categories against advanced-node decks are spacing (R30 to R39), cut tables (R41, R43, R46)
  and self-aligned patterning (R66 to R69). Its strongest relative to open tools are net-aware
  and voltage rules, antenna and latch-up, which commercial flows split across DRC and PERC.
- Decomposition output (R69) is a capability gap of a different kind from a missing rule: the
  commercial tools produce the masks, GPurify only says whether masks exist.
- "Refused" on non-rectilinear layers (R12) is a coverage gap for analog, RF, photonics and
  packaging layouts even at mature nodes; the commercial tools run every check at any angle.

### Gaps

- EUV-specific and GAA-specific rule definitions: no public source found. Vendors name the
  categories only.
- No per-node rule counts beyond the 28 nm figure. The SemiEngineering chart's values were not
  retrievable (search budget exhausted).
- I did not re-read the LEF 5.8 text keyword by keyword; keyword names in catalogues 1A and 1B
  are as recorded in GPurify's catalog.
- Calibre LFD was not sourced at all this session (search budget ran out before the query ran).
- Unsourced background: real N7-and-below decks are widely reported to contain several thousand
  checks and tens of thousands of operations, with many rules conditional on colour, direction,
  neighbouring-wire width and voltage at once. Verify before citing.

## 2. Deck languages and their expressive power (SVRF/TVF, PXL, PVL)

### Takeaway

The three vendor languages are the format in which foundries publish the reference signoff
decks, and none has a public reference manual, so operation counts could not be established.
What is public shows the features that matter for coverage: equation-based measurement with
property annotation, connectivity and net-aware operations, a general-purpose scripting layer
(Tcl in TVF, functions in PXL), and rule selection. GPurify's text deck has loops and switches
but no expressions and no in-deck scripting.

### Cited Findings

- Calibre decks are written in SVRF and TVF; Siemens describes this as the rule-deck syntax
  foundries use "to establish the signoff results against which all designs will be measured"
  (vendor fact sheet copy) — [Calibre nmDRC fact sheet copy](https://www.scribd.com/document/588534400/Calibre-nmDRC-FS-82858-C2)
- SVRF's reference is not public: KLayout forum participants note that SVRF is copyright
  protected and covered by the Calibre licence NDA —
  [KLayout forum](https://www.klayout.de/forum/discussion/comment/9008/)
- Calibre statements that GPurify's own documentation cites by name: `FLAG ACUTE`,
  `FLAG NONSIMPLE`, `LAYOUT INPUT EXCEPTION SEVERITY`, `DRC MAXIMUM VERTEX`,
  `DRC MAXIMUM CELL NAME LENGTH`, `ENCLOSE RECTANGLE` (with options such as `ORTHOGONAL`), and
  `#DEFINE` / `#IFDEF` switches — local: `tests/check-catalog.tsv` rows DRC-003, DRC-004, DRC-097,
  DRC-124, DRC-130; `docs/src/reference/deck/reuse.md`. `ENCLOSE RECTANGLE` selects polygons that
  can fit a rectangle of given dimensions — [KLayout forum](https://www.klayout.de/forum/discussion/comment/7310)
- Calibre eqDRC extends nmDRC with "multi-dimensional tolerance checking and rule-based
  equations", and its language annotates violating geometry "with fully-customized error
  correction information" (vendor blog, 2017) —
  [Siemens blog 2017-01-16](https://blogs.sw.siemens.com/calibre/2017/01/16/using-calibre-eqdrc-verification-methodology-for-curved-layouts-in-silicon-photonics/).
  The eqDRC fact sheet positions it as "identifying and prioritizing layout issues that affect
  manufacturing success" — [Siemens eqDRC fact sheet](https://resources.sw.siemens.com/da-DK/fact-sheet-calibre-eqdrc/)
- A "DFM Property" computes a value and assigns it to a polygon; YieldEnhancer uses it to decide
  how far to move an edge (vendor page) —
  [Siemens SmartFill page](https://eda.sw.siemens.com/en-US/ic/calibre-design/design-for-manufacturing/yield-enhancer-smartfill)
- Auto-Waivers works "without any need to modify foundry rule files": the engine applies
  waivers outside the deck — [Siemens Auto-Waivers](https://eda.sw.siemens.com/en-US/ic/calibre-design/physical-verification/auto-waivers)
- IC Validator's language is PXL. Synopsys ships `cal2pxl`, a utility that converts Calibre DRC
  and LVS runsets to PXL — [Synopsys video page](https://www.synopsys.com/implementation-and-signoff/resources/videos/cal2pxl-utility.html)
- PXL runsets call option functions such as `run_options()` (directories, files, run
  variations), `error_options()` (error output) and `hierarchy_options()` (changes the
  hierarchy of the input layout), and select/unselect functions run only chosen checks of a
  deck — [Synopsys functions video](https://www.synopsys.com/videos/ic-validator-functions.html);
  [Synopsys rule-selection video](https://www.synopsys.com/videos/drc-four.html)
- Pegasus rule decks are written in PVL and "run natively"; at launch Pegasus used "the existing
  foundry-certified PVS decks" (vendor, 2017 and current datasheet) —
  [Cadence datasheet](https://www.cadence.com/en_US/home/resources/datasheets/pegasus-verification-system-ds.html);
  [Cadence launch blog 2017](https://community.cadence.com/cadence_blogs_8/b/di/posts/let-you-drc-fly-cadence-announced-the-biggest-breakthrough-in-soc-physical-verification)
- A 28 nm deck of about 2,500 rules takes about 15,000 lines of deck code, roughly six lines per
  rule — [SemiWiki](https://semiwiki.com/?p=519)

**Catalogue 2: language features**

| # | Feature | Proprietary evidence | GPurify | Basis |
|---|---|---|---|---|
| L01 | Layer booleans, sizing, interaction and containment selections, holes, extents | implied by every certified deck; not individually sourced | has | DRC-120 |
| L02 | Edge-layer operations (edge selection, extension, edge booleans) | not individually sourced | has | DRC-122 |
| L03 | Selection by shape class, angle, anisotropic size | not individually sourced | partial | DRC-121 |
| L04 | Selection of a layer by net (connectivity inside derived layers) | indirect only: the PERC flow hands per-net voltages to the DRC deck as text markers ([Siemens](https://blogs.sw.siemens.com/calibre/2016/02/02/an-automated-solution-for-voltage-aware-drc/)); net-selection operations themselves not sourced | missing: derived layers are computed before nets are extracted | DRC-121 |
| L05 | Equations over measured values in the deck text | eqDRC ([Siemens](https://blogs.sw.siemens.com/calibre/2017/01/16/using-calibre-eqdrc-verification-methodology-for-curved-layouts-in-silicon-photonics/)) | missing in the text deck; available only as a compiled custom rule | DRC-115, FLOW-006 |
| L06 | Property annotation on shapes and results (computed values carried with geometry) | DFM Property ([Siemens](https://eda.sw.siemens.com/en-US/ic/calibre-design/design-for-manufacturing/yield-enhancer-smartfill)); eqDRC annotations | partial: each violation reports measured value and limit; no user-defined properties on layers | `docs/src/reference/drc/README.md` |
| L07 | Scripting layer in the deck (Tcl in TVF; PXL functions) | Calibre TVF (per GPurify catalog FLOW-006); PXL functions ([Synopsys](https://www.synopsys.com/videos/ic-validator-functions.html)) | missing: "no way to write a custom rule in the deck language or in a scripting language"; `let`, `for`, `if` only | `docs/src/reference/run-features.md` FLOW-006; `docs/src/reference/deck/reuse.md` |
| L08 | Preprocessor switches for rule groups | Calibre `#DEFINE`, `#IFDEF` | has (`let` and `if`) | `docs/src/reference/deck/reuse.md` |
| L09 | Rule selection at run time without editing the deck | PXL select/unselect ([Synopsys](https://www.synopsys.com/videos/drc-four.html)); RealTime "check recipes" ([Siemens](https://eda.sw.siemens.com/en-US/ic/calibre-design/interfaces/realtime-digital)) | missing on the command line (no option in `cli.md`); in-deck stages and switches only | `docs/src/reference/cli.md`; FLOW-002 |
| L10 | Hierarchy controls in the deck | PXL `hierarchy_options()` ([Synopsys](https://www.synopsys.com/videos/ic-validator-functions.html)) | missing (always flat) | DRC-123 |
| L11 | Reading a competitor's deck | `cal2pxl` ([Synopsys](https://www.synopsys.com/implementation-and-signoff/resources/videos/cal2pxl-utility.html)) | missing: no SVRF, PXL, PVL or KLayout deck import documented | `docs/src/reference/deck/README.md` |
| L12 | Staged, severity-graded rules | recommended rules; Recon | has | DRC-110, FLOW-002 |
| L13 | Density with windows, steps, gradients, per-region and cover-conditional forms | LEF density keywords; foundry manuals | has; user equations over window values missing | DRC-070 to DRC-076, DRC-115 |
| L14 | Antenna accumulation forms (per layer, cumulative, cut, diode models) | LEF ANTENNA* keywords | has | ERC-A1 to ERC-A13 |

### Inferences

- An open tool cannot implement SVRF, PXL or PVL from public documents, because the manuals are
  licensed. The realistic route to deck coverage is the one GPurify already takes: its own
  language, validated against the public rule statements, plus a translator from the open
  KLayout decks. Reading foundry SVRF decks directly would need licensed documentation and
  raises copyright questions that the KLayout forum thread hints at.
- The largest expressive-power gaps in GPurify's text deck are L04 (net selection inside derived
  layers), L05 (equations) and L07 (scripting). Advanced foundry decks lean on all three.
- GPurify's 83 rule kinds are high-level (one kind per LEF-style rule), while SVRF-style
  languages build the same rules from primitive edge and polygon operations. High-level kinds
  are faster to write and check for the LEF-defined rules, but a foundry rule that fits no kind
  needs a new kind or a custom rule. That is the practical meaning of L05 and L07.

### Gaps

- Number of SVRF, PXL and PVL operations or commands: not found. The manuals are not public and
  the two searches for SVRF statement lists returned nothing relevant.
- No public PVL command summary found.
- Open commercial-format decks (ASAP7 Calibre deck, FreePDK45/15, NanGate) could not be read:
  GitHub access to other repositories is disabled in this session.
- Unsourced background (verify before citing): SVRF dimensional checks are built on three edge
  operations (INTERNAL, EXTERNAL, ENCLOSURE) with qualifiers for opposite, projecting, angled,
  region and abutment cases; it also has DENSITY with user expressions, NET AREA RATIO for
  antenna with accumulation, DFM PROPERTY and DFM SPACE for eqDRC, DFM RDB for result output,
  CONNECT / SCONNECT / STAMP connectivity, and TVF as a Tcl wrapper that generates SVRF. PXL is a
  C-like typed language whose checks are functions (for example `external1()`, `internal1()`,
  `enclose()`). PVL is Cadence's rule syntax carried over from PVS.

## 3. Geometry engine capabilities

### Takeaway

The commercial engines are hierarchical, read OASIS as well as GDS, run every check at any
angle, write fill and decomposition back into the design database, and scale across hundreds
to thousands of cores. GPurify flattens at load, reads GDS and DEF/LEF only, refuses most checks
on non-rectilinear layers, and has first-order versions of fill, XOR, critical area and CMP.

### Cited Findings

- Calibre's waiver engine is "hierarchically invariant": a waiver still applies when a
  violation is promoted up or pushed down the hierarchy, which presupposes hierarchical result
  reporting — [Siemens Auto-Waivers](https://eda.sw.siemens.com/en-US/ic/calibre-design/physical-verification/auto-waivers)
- nmDRC Recon "gray boxes" unfinished blocks: it removes block-specific data to cut check time
  and block-internal errors while still checking the block in context —
  [Siemens early verification page](https://www.siemens.com/en-gb/products/ic/calibre-design/physical-verification/early-verification/)
- Full-chip runs produce "billions or even trillions" of early violations, and Vision AI loads
  results incrementally from OASIS result files (vendor, 2025-2026) —
  [Siemens Vision AI page](https://eda.sw.siemens.com/en-US/ic/calibre-design/interfaces/vision-ai);
  [Siemens blog 2026-08-05](https://blogs.sw.siemens.com/calibre/2026/08/05/calibre-vision-ai-turns-billions-of-drc-errors-into-actionable-insights/)
- At 3 nm, some rule checks scale to more cores than others, so foundries have begun shipping
  "split" rule decks for DRC — [AWS and Siemens blog](https://aws.amazon.com/blogs/industries/accelerate-chip-design-verification-process-by-running-siemens-eda-calibre-on-aws)
- Curved photonics layouts are checked with eqDRC tolerance equations; for curvilinear masks
  Siemens uses the OPCVerify contour engine for mask rule checks (minimum internal and external
  dimension, minimum area, curvature). That is mask-side, not design-side DRC (vendor blogs
  2017, 2022) — [Siemens blog 2017-01-16](https://blogs.sw.siemens.com/calibre/2017/01/16/using-calibre-eqdrc-verification-methodology-for-curved-layouts-in-silicon-photonics/);
  [Siemens blog 2022-06-20](https://blogs.sw.siemens.com/calibre/2022/06/20/curves-ahead-for-ic-manufacturing/)
- SmartFill "combines advanced design density analysis with multiple filling solutions",
  satisfies "complex IC fill constraints in a single pass", covers multi-patterning fill and an
  ECO fill flow, reads LEF/DEF and writes an incremental DEF (vendor page) —
  [Siemens SmartFill](https://eda.sw.siemens.com/en-US/ic/calibre-design/design-for-manufacturing/yield-enhancer-smartfill)
- IC Validator inside Fusion Compiler offers "automatic DRC repair, timing aware FILL" and ECO,
  plus power-grid augmentation (vendor datasheet and white paper) —
  [Synopsys datasheet](https://coverity.com/content/dam/synopsys/implementation&signoff/datasheets/ic-validator-ds.pdf);
  [Synopsys fusion white paper](https://coverity.com/content/dam/synopsys/implementation&signoff/white-papers/ic-validator-fusion-wp.pdf)
- The Innovus and Pegasus flow covers signoff DRC, multi-patterning decomposition,
  colour balancing and timing-aware metal fill, with an incremental fill flow that uses
  foundry-certified fill decks; iPegasus Fill writes signoff-quality fill onto the OpenAccess
  design in Virtuoso (vendor) —
  [Cadence datasheet](https://www.cadence.com/en_US/home/resources/datasheets/pegasus-verification-system-ds.html);
  [Cadence iPegasus page](https://www.cadence.com/en_US/home/tools/digital-design-and-signoff/silicon-signoff/ipegasus-for-virtuoso-studio.html)
- CMP Analyzer takes thickness data from CMP simulators, runs hotspot checks such as
  depth-of-focus, derives a fill strategy that it passes to YieldEnhancer, and feeds thickness
  to extraction (vendor page) —
  [Siemens CMP Analyzer](https://eda.sw.siemens.com/en-US/ic/calibre-design/design-for-manufacturing/cmp-analyzer)
- YieldAnalyzer runs critical-area analysis "on all base and interconnect layers" for shorts
  and opens, from foundry defect-density distributions per process and defect type, plus DFM
  scoring and via-redundancy checks (vendor page) —
  [Siemens YieldAnalyzer](https://www.siemens.com/lv-lv/products/ic/calibre-design/design-for-manufacturing/yield-analyzer/)
- Academic GPU DRC engines cover a narrow rule set: X-Check (ICCAD 2022) reports width, space
  and enclosing checks; OpenDRC (DAC 2023) has sequential CPU and parallel GPU modes; PDRC
  (DAC 2024) targets package DRC on non-Manhattan geometry —
  [X-Check](https://www.cse.cuhk.edu.hk/~byu/papers/C149-ICCAD2022-GPU-DRC.pdf);
  [OpenDRC slides](https://www.cse.cuhk.edu.hk/~byu/papers/C172-DAC2023-OpenDRC-slides.pdf);
  [PDRC](https://www.cse.cuhk.edu.hk/~byu/papers/C219-DAC2024-PDRC.pdf)

**Catalogue 3: engine capabilities**

| # | Capability | Proprietary evidence | GPurify | Basis |
|---|---|---|---|---|
| G01 | Hierarchical processing | hierarchy-invariant waivers ([Siemens](https://eda.sw.siemens.com/en-US/ic/calibre-design/physical-verification/auto-waivers)); PXL `hierarchy_options()` ([Synopsys](https://www.synopsys.com/videos/ic-validator-functions.html)) | missing: flattened at load | DRC-123; `docs/src/reference/drc/infrastructure.md` |
| G02 | Gray-boxing or abstracting unfinished blocks | Recon gray box ([Siemens](https://www.siemens.com/en-gb/products/ic/calibre-design/physical-verification/early-verification/)) | partial: DEF input draws LEF abstracts in place of block layouts | FLOW-004 |
| G03 | OASIS input | sourced only for results: Vision AI loads OASIS result files ([Siemens](https://eda.sw.siemens.com/en-US/ic/calibre-design/interfaces/vision-ai)); OASIS layout input by the three tools is unsourced background | missing ("OASIS is not read") | `src/ingest/gds.zig` line 40 |
| G04 | GDS, LEF/DEF input | SmartFill reads LEF/DEF ([Siemens](https://eda.sw.siemens.com/en-US/ic/calibre-design/design-for-manufacturing/yield-enhancer-smartfill)) | has | `docs/src/reference/cli.md` |
| G05 | Design-database input (OpenAccess, NDM) without stream-out | iPegasus runs "directly on the layout without data translation" ([Cadence](https://www.cadence.com/en_US/home/tools/digital-design-and-signoff/silicon-signoff/ipegasus-for-virtuoso-studio.html)); Live DRC runs in memory in Custom Compiler ([Synopsys](https://origin-www.synopsys.com/blogs/chip-design/innovations-in-ic-validator-physical-signoff.html)) | missing | `docs/src/reference/cli.md` |
| G06 | Every check at any angle | certified decks cover analog and RF; not individually sourced | partial: about 12 kinds measure any-angle edges, the rest refuse | DRC-002, DRC-116 |
| G07 | Curvilinear (true curve) tolerance checks | eqDRC photonics flow ([Siemens](https://blogs.sw.siemens.com/calibre/2017/01/16/using-calibre-eqdrc-verification-methodology-for-curved-layouts-in-silicon-photonics/)) | missing: curves arrive as polygons, no tolerance option | DRC-116 |
| G08 | Density-driven fill insertion | SmartFill; IC Validator fill; Pegasus fill (links above) | partial: square fill on a grid only | FLOW-007 |
| G09 | Timing-aware, multi-patterning-aware and ECO (incremental) fill | SmartFill ECO and multi-patterning fill; IC Validator "timing aware FILL"; Pegasus "timing-aware metal fill" and incremental fill | missing | FLOW-007 |
| G10 | Fill-aware DRC (check the design with its fill) | implied by the signoff fill flows | has: `gpurify fill` runs DRC on the file it wrote | `docs/src/reference/cli.md` |
| G11 | Layout-versus-layout XOR | not sourced for the vendors this session | has | DRC-068 |
| G12 | Critical-area analysis | YieldAnalyzer ([Siemens](https://www.siemens.com/lv-lv/products/ic/calibre-design/design-for-manufacturing/yield-analyzer/)) | partial | DRC-112 |
| G13 | CMP simulation-driven checks and fill | CMP Analyzer ([Siemens](https://eda.sw.siemens.com/en-US/ic/calibre-design/design-for-manufacturing/cmp-analyzer)) | partial (first-order model) | DRC-113 |
| G14 | Litho simulation | Calibre LFD (not sourced this session) | missing | DRC-113 |
| G15 | Automated layout enhancement that stays DRC-clean (via insertion, power-grid strengthening) | DesignEnhancer ([Siemens](https://www.siemens.com/en-us/products/ic/calibre-design/design-for-manufacturing/designenhancer/)) | partial | FLOW-009 |
| G16 | Multi-host distribution over hundreds to thousands of cores | IC Validator "2000+ CPUs" ([Synopsys 2019](https://news.synopsys.com/2019-03-18-Synopsys-Unveils-IC-Validator-NXT-to-Cut-Physical-Signoff-Cycle-by-2X)); Pegasus "up to 960 CPUs" ([Cadence](https://www.cadence.com/en_US/home/resources/datasheets/pegasus-verification-system-ds.html)) | missing: threads of one machine plus one GPU (other researchers cover this) | `docs/src/reference/cli.md` |
| G17 | GPU execution | none found for the three vendors' DRC engines in this session | has (CUDA and HIP, bit-identical to CPU) | `docs/src/explanation/cpu-and-gpu.md` |
| G18 | Byte-identical reports regardless of thread count or device | no vendor claim found | has | `docs/src/reference/report.md` |

### Inferences

- Hierarchy (G01) is the gap that decides full-chip feasibility. GPurify's documentation calls
  it "a matter of run time and memory, not of the result", which is true for correctness but
  not for a multi-billion-instance design, where a flat database does not fit in memory.
- OASIS (G03) is likely a practical blocker at advanced nodes: vendor result databases are in
  OASIS (sourced), and full-chip layouts are generally exchanged in OASIS (my background
  knowledge, not sourced this session).
- GPU execution with bit-identical results (G17, G18) is a point where GPurify is ahead of
  what the vendors publish for DRC, though GPurify's own measurement shows only a 1.95-times
  gain on pair distances against 32 threads on a laptop GPU, and no gain on density windows
  (`docs/src/explanation/cpu-and-gpu.md`).
- The academic GPU engines check three or four rule kinds, so GPurify's 83 kinds already exceed
  published GPU DRC coverage; the comparison that matters is against the CPU signoff tools.

### Gaps

- Hierarchy injection, flat versus hierarchical modes and engine internals of the three tools:
  not described in any source reached.
- Published instance-count capacity ("multi-billion-instance at 3 nm") for any of the three
  tools: not found.
- XOR / layout-versus-layout products (Calibre, Pegasus FastXOR, IC Validator LVL) and "chip
  finishing" features: not sourced this session.
- Whether any vendor DRC engine uses GPUs as of December 2026: not found; another researcher
  covers infrastructure.

## 4. Usability features users rely on

### Takeaway

The vendors' recent investment is in the loop around the checker rather than in new checks:
early "dirty design" modes, in-editor signoff DRC, automatic waiving of IP violations, automatic
DRC-clean fixing, and AI clustering of very large result sets. GPurify has a basic form of
waivers, staging, clustering, incremental re-check and layout enhancement, but no results
viewer or results database, no editor integration and no automatic rule selection.

### Cited Findings

- **Auto-Waivers.** Recognises, removes and tracks waived violations during the nmDRC run with
  no edit to the foundry deck; saves waivers "and their associated text to a specific geometry
  layer"; hierarchy-invariant (vendor page) —
  [Siemens Auto-Waivers](https://eda.sw.siemens.com/en-US/ic/calibre-design/physical-verification/auto-waivers)
- **Pattern-based (contextual) waivers.** Waived geometry is captured as patterns that are
  re-identified on every iteration as the top-level context changes; an IP supplier ships a
  waiver pattern library; a result whose pattern differs from the waived one by more than a
  designer-set amount is reported as a real violation (vendor paper and 2015 blog) —
  [Siemens dynamic-waiver paper](https://resources.sw.siemens.com/en-US/white-paper-dynamic-waiver-methodology-with-calibre-pattern-matching);
  [Siemens blog 2015-05-05](https://blogs.sw.siemens.com/calibre/2015/05/05/how-to-use-pattern-matching-to-improve-automatic-waiver-management/)
- **Pattern Matching.** "Interactive and automated pattern capture, definition, and search" for
  implementation, verification and test; replaces multi-layer device-symmetry rules with one
  pattern call; used for known yield detractors, detecting IP modification and SRAM similarity
  checking (vendor) —
  [Siemens Pattern Matching fact sheet](https://resources.sw.siemens.com/en-US/fact-sheet-calibre-pattern-matching);
  [Siemens Pattern Matching page](https://www.siemens.com/en-us/products/ic/calibre-design/physical-verification/pattern-matching/)
- **nmDRC Recon.** Automatically deselects checks not relevant to the design phase, selects
  rules of local scope so results sit close to their cause, and gray-boxes unfinished blocks
  (vendor, 2024-2025) —
  [Siemens Recon white paper](https://resources.sw.siemens.com/en-US/white-paper-accelerate-early-design-exploration-and-verification-for-faster-time-to);
  [Siemens blog 2024-06-05](https://blogs.sw.siemens.com/calibre/2024/06/05/speeding-up-early-design-rule-checking-with-calibre-nmdrc-recon/);
  [Siemens blog 2025-04-02](https://blogs.sw.siemens.com/calibre/2025/04/02/smarter-drc-for-complex-designs-accelerating-verification-with-calibre-nmdrc-recon-2/)
- **IC Validator Explorer DRC.** A mode for SoC integration with heat-map debugging (vendor,
  March 2019) — [Synopsys press release 2019-03-18](https://news.synopsys.com/2019-03-18-Synopsys-Unveils-IC-Validator-NXT-to-Cut-Physical-Signoff-Cycle-by-2X)
- **IC Validator Live DRC.** Interactive engine that runs DRC in memory inside Custom Compiler
  for immediate feedback (vendor) —
  [Synopsys blog](https://origin-www.synopsys.com/blogs/chip-design/innovations-in-ic-validator-physical-signoff.html)
- **IC Validator VUE.** The layer debugger keeps all intermediate layers of a run without manual
  runset editing (vendor video) —
  [Synopsys VUE video](https://video.synopsys.com/icvalidator/detail/video/5850489787001/07--how-to-use-ic-validator-layer-debugger-for-runset-debugging)
- **IC Validator in-design repair.** Automatic DRC repair calls the Zroute router to fix
  violations with minimal topology or timing impact; a SNUG 2017 paper describes in-design
  auto-fixing of cell-abutment weak points driven by pattern matching (vendor and trade press) —
  [Synopsys datasheet](https://coverity.com/content/dam/synopsys/implementation&signoff/datasheets/ic-validator-ds.pdf);
  [SemiWiki 2017](https://semiwiki.com/eda/synopsys/7918-physical-verification-with-ic-validator/)
- **Calibre RealTime Digital.** Signoff DRC inside place and route on the foundry-qualified deck,
  including base layers, for "last mile" manual fixes; check recipes for cell, block or full
  chip (vendor) — [Siemens RealTime Digital](https://eda.sw.siemens.com/en-US/ic/calibre-design/interfaces/realtime-digital);
  [MaxLinear white paper](https://resources.sw.siemens.com/de-DE/white-paper-maxlinear-and-calibre-realtime-digital-signoff-drc-in-p-and-r)
- **Calibre RealTime (custom).** Same engine and full foundry deck in custom and analog editors;
  listed uses include area optimisation, block reviews, layout-dependent-effect analysis, check
  customisation and multiple rule-deck management (vendor blog, 2017) —
  [Siemens blog 2017-07-25](https://blogs.sw.siemens.com/calibre/2017/07/25/in-design-signoff-drc-not-just-a-dream/)
- **iPegasus.** In-design DRC and fill in Virtuoso Studio on foundry-certified decks, in an
  "instantaneous interactive real-time mode"; replaced Virtuoso iPVS and InDesign DRC; the
  October 2025 release groups Virtuoso DRD, iPegasus DRC and iPegasus FILL; Cadence claims
  "up to 50%" productivity gain (vendor) —
  [Cadence iPegasus page](https://www.cadence.com/en_US/home/tools/digital-design-and-signoff/silicon-signoff/ipegasus-for-virtuoso-studio.html);
  [Cadence blog, IC25.1](https://community.cadence.com/cadence_blogs_8/b/cic/posts/virtuoso-studio-ic25-1-design-smarter-verify-faster---with-ipegasus);
  [Cadence blog](https://community.cadence.com/cadence_blogs_8/b/cic/posts/virtuoso-studio-in_2d00_design-verification-with-ipegasus)
- **Calibre DesignEnhancer.** Design-kit-driven, signoff-aware layout modification: via
  insertion (DE-Via) inside valid regions taken from metal intersections, and power-grid
  enhancement (Pge) that adds metal and vias in open space; a "short-resilient" mode keeps
  running past local shorts and marks them as keep-out; interfaces with several place-and-route
  and EM/IR tools (vendor, 2025-2026) —
  [Siemens DesignEnhancer page](https://www.siemens.com/en-us/products/ic/calibre-design/design-for-manufacturing/designenhancer/);
  [Siemens blog 2025-03-12](https://blogs.sw.siemens.com/calibre/2025/03/12/solving-ir-drop-and-layout-bottlenecks-how-calibre-designenhancer-streamlines-ic-design/);
  [Siemens blog 2026-11-03](https://blogs.sw.siemens.com/calibre/2026/11/03/improve-interconnect-robustness-with-design-enhancers-automated-via-insertion/)
- **Calibre Vision AI.** Introduced in 2025 for "instance-complete, AI-guided triage at full
  chip scale"; groups violations by spatial and semantic similarity into "Signals", each a
  failure pattern or debug entry point; in 2026 it became "a real-time, collaborative closure
  environment" with incremental OASIS result loading, global check and cell filters and
  persistent Signal status for teams (vendor, 2025 and August 2026) —
  [Siemens Vision AI page](https://eda.sw.siemens.com/en-US/ic/calibre-design/interfaces/vision-ai);
  [Siemens blog 2026-08-05](https://blogs.sw.siemens.com/calibre/2026/08/05/calibre-vision-ai-turns-billions-of-drc-errors-into-actionable-insights/);
  [Siemens Vision AI white paper](https://resources.sw.siemens.com/zh-CN/white-paper-from-billions-of-violations-to-actionable-insights-calibre-vision-ai/)
- **Voltage-path debug.** Calibre RVE traces the voltage path from an internal node back to its
  supply for voltage-aware DRC results (vendor blog) —
  [Siemens blog 2016-02-02](https://blogs.sw.siemens.com/calibre/2016/02/02/an-automated-solution-for-voltage-aware-drc/)

**Catalogue 4: usability**

| # | Feature | Vendor product | GPurify | Basis |
|---|---|---|---|---|
| U01 | Waivers kept on a layout layer, honoured at every placement | Auto-Waivers | has (matched by marker point) | FLOW-001 |
| U02 | Waiver text, tracking and history | Auto-Waivers | unknown: docs describe waiver shapes only | `docs/src/reference/deck/waivers.md` |
| U03 | Pattern-based contextual waivers with a tolerance | Auto-Waivers with Pattern Matching | missing ("no pattern-matched waivers") | FLOW-001 |
| U04 | Waivers applied without editing the foundry deck | Auto-Waivers | missing: `waive` is a deck line | `docs/src/reference/deck/waivers.md` |
| U05 | Early-design mode with automatic rule deselection | Recon; Explorer DRC | partial: stages written by hand in the deck | FLOW-002 |
| U06 | Gray-boxing unfinished blocks | Recon | partial (LEF abstracts with DEF input) | FLOW-004 |
| U07 | Results database and graphical viewer with layout cross-probing | Calibre RVE; IC Validator VUE; Pegasus viewer | missing: text and JSON on standard output; no marker database for a layout viewer | `docs/src/reference/cli.md`, `docs/src/reference/report.md` |
| U08 | Heat-map view of violation density | Explorer DRC | missing | none |
| U09 | Clustering of very large result sets by root cause | Vision AI Signals | partial: single-linkage clustering by distance only | FLOW-010 |
| U10 | Team triage state shared across users | Vision AI (2026) | missing | none |
| U11 | Intermediate-layer debugging | VUE layer debugger | unknown: `gpurify deck` dumps the compiled deck, no derived-geometry dump documented | `docs/src/how-to/dump-a-deck.md` |
| U12 | In-editor signoff DRC, custom layout | RealTime Custom; Live DRC; iPegasus | missing ("no editor integration that checks as you draw") | FLOW-005 |
| U13 | In place-and-route signoff DRC | RealTime Digital; IC Validator In-Design; Innovus with Pegasus | missing | FLOW-005 |
| U14 | Incremental re-check after an edit | implied by the in-design tools | partial: library call on an in-memory layout; local kinds only | FLOW-008 |
| U15 | Automatic DRC repair through a router | IC Validator with Zroute | missing | none |
| U16 | DRC-clean via insertion and power-grid enhancement | DesignEnhancer | partial: second cut beside single-cut vias, strap widening | FLOW-009 |
| U17 | Check recipes and run-time rule selection | RealTime recipes; PXL select | missing at run time | `docs/src/reference/cli.md` |
| U18 | SoC integration checks | IC Validator (per GPurify catalog) | partial | FLOW-003 |
| U19 | Explicit "not checked" outcomes that fail the run (`skipped`, `refused`) | no vendor equivalent found | has | `docs/src/reference/drc/README.md` |

### Inferences

- U07 is the most visible gap for a user: without a marker database that KLayout or another
  viewer opens, nobody can debug more than a handful of violations. It is also cheap relative
  to the others, since KLayout's report-database format is open.
- U03 and U04 matter for IP reuse: a foundry or IP vendor will not accept waivers that require
  editing the deck, and marker-point matching breaks when the context around a block changes.
- Vision AI's clustering signatures are not public (GPurify's FLOW-010 note says the same), so
  an open tool has to define its own; distance-only clustering is the documented baseline.
- GPurify's `skipped` and `refused` outcomes (U19) are a usability strength for trust in a clean
  result that the vendor material does not advertise.

### Gaps

- Calibre RVE, the ASCII and RDB result formats, check-text conventions and Pegasus's results
  viewer: not sourced (search budget ran out before those queries ran).
- AI or ML assistance in IC Validator and Pegasus as of 2026: not found. The only AI debug
  product sourced is Calibre Vision AI.
- No independent (non-vendor) evaluation of any of these features was found.

## 5. Published performance and scale figures

### Takeaway

Public figures are sparse, mostly vendor claims, and mostly old. The usable anchors are: full-chip
signoff DRC at 7 nm to 5 nm takes hours on 500 to 2,000 cores with about 16 GB per core, and
vendors still describe full-chip runs as taking "many hours or even days" in 2025. No 3 nm or
2 nm runtime with core count and memory was found.

### Cited Findings

| Figure | Tool | Date | Kind | Source |
|---|---|---|---|---|
| Full-chip DRC of a 7 nm test chip: under 4 hours on 500 cores, under 3 hours on 1,000 cores | IC Validator | about 2019-2020 (undated in the summary) | vendor white paper (which Synopsys white paper is inferred from the result list) | [Synopsys IC Validator solution white paper](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/white-papers/IC%20Validator%20Solution_WP.pdf) |
| Scales to "2000+ CPUs"; "full-chip physical signoff within hours"; "cut physical signoff cycle by 2X" | IC Validator NXT | 2019-03-18 | vendor press release | [Synopsys](https://news.synopsys.com/2019-03-18-Synopsys-Unveils-IC-Validator-NXT-to-Cut-Physical-Signoff-Cycle-by-2X) |
| Explorer DRC: "5X faster runtime with 5X fewer CPUs" and order-of-magnitude faster debug with heat maps | IC Validator | 2019-03-18 | vendor press release | [Synopsys](https://news.synopsys.com/2019-03-18-Synopsys-Unveils-IC-Validator-NXT-to-Cut-Physical-Signoff-Cycle-by-2X) |
| Full-chip DRC signoff "within a day" on AWS (Barefoot Networks); overnight full-chip signoff (Toshiba) | IC Validator | undated | customer statements on a vendor page | [Synopsys video page](https://video.synopsys.com/icvalidator) |
| "Up to 10X faster" DRC than the previous Cadence generation on hundreds of CPUs; near-linear scaling "on up to 960 CPUs" | Pegasus | 2017-04 (launch) | vendor | [EE Journal 2017-04-12](https://www.eejournal.com/industry_news/20170412-05/); [Cadence launch blog](https://community.cadence.com/cadence_blogs_8/b/di/posts/let-you-drc-fly-cadence-announced-the-biggest-breakthrough-in-soc-physical-verification) |
| Full-chip signoff DRC "in a matter of hours"; "up to 10X improved performance on DRC runs" | Pegasus | current page, read 2026-12 | vendor | [Cadence product page](https://www.cadence.com/en_US/home/tools/digital-design-and-signoff/silicon-signoff/pegasus-verification-system.html) |
| Recon cuts overall DRC runtime "by up to 14x" while checking about 50% of the rule set, with 30% fewer reported violations than full-chip DRC | Calibre nmDRC Recon | 2020-2025 material | vendor fact sheet; not signoff | [Siemens Recon fact sheet](https://resources.sw.siemens.com/en-US/fact-sheet-calibre-nmdrc-recon) |
| Hyperscaling: "2X and greater runtime improvement" | Calibre nmDRC | old datasheet | vendor | [Calibre nmDRC datasheet copy](https://www.presseagentur.com/media/971/Datenblatt_Calibre_nmDRC.pdf); [Siemens nmDRC fact sheet](https://resources.sw.siemens.com/en-US/fact-sheet-calibre-nmdrc) |
| HyperScaling 3.5x to 3.9x over plain multithreading; up to 6.4x with Hyper Remote; memory rose from 5.4 GB to 17.0 GB in one case | Calibre 2008.2 | 2009-11 | user report (independent, very old) | [DeepChip ESNUG 483 item 7](https://deepchip.com/items/0483-07.html) |
| Advanced-node full-chip signoff DRC: customers expected to use "at least 500 remote cores" | Calibre nmDRC | AWS post, undated in the summary | cloud provider with vendor | [AWS and Siemens blog](https://aws.amazon.com/blogs/industries/accelerate-chip-design-verification-process-by-running-siemens-eda-calibre-on-aws) |
| 5 nm production design (Annapurna): remote hosts had 1 TB RAM each and peak use stayed under half of it; Siemens recommends 16 GB per core for nmDRC at 7 and 5 nm | Calibre nmDRC | AWS post, undated in the summary | cloud provider with vendor | [AWS and Siemens blog](https://aws.amazon.com/blogs/industries/accelerate-chip-design-verification-process-by-running-siemens-eda-calibre-on-aws); [Siemens cloud best-known-methods paper](https://resources.sw.siemens.com/en-US/technical-paper-running-calibre-solutions-in-the-cloud-best-known-methods) |
| Full-chip runtimes "can extend into many hours or even days" even with distributed computing | Calibre nmDRC | 2025-10 | vendor blog | [Siemens blog 2025-10-06](https://blogs.sw.siemens.com/calibre/2025/10/06/design-rule-checking-in-todays-integrated-circuit-design-environment) |
| Loads and analyses "billions of DRC violations in seconds"; reduces billions of violations to "a few hundred Signals" | Calibre Vision AI | 2025 to 2026-08 | vendor | [Siemens Vision AI page](https://eda.sw.siemens.com/en-US/ic/calibre-design/interfaces/vision-ai); [Siemens blog 2026-08-05](https://blogs.sw.siemens.com/calibre/2026/08/05/calibre-vision-ai-turns-billions-of-drc-errors-into-actionable-insights/) |
| 9 million vias added on key nets with no new DRC errors (Intel); 30% fewer high-IR-drop instances at 5 nm (Google) | Calibre DesignEnhancer | 2025-03 | customer results on a vendor blog | [Siemens blog 2025-03-12](https://blogs.sw.siemens.com/calibre/2025/03/12/solving-ir-drop-and-layout-bottlenecks-how-calibre-designenhancer-streamlines-ic-design/); [Siemens blog](https://blogs.sw.siemens.com/calibre/?p=3109) |
| GPU scanline DRC: average 36x (space) and 201x (enclosing) against a 24-thread CPU baseline | academic | DATE 2023 | paper | [DATE 2023 paper](https://www.cse.cuhk.edu.hk/~byu/papers/C158-DATE2023-DRC-GPU.pdf) |
| X-Check against KLayout: about 1.09x on width, about 45x on space, about 61x on enclosing (read from slide tables, low precision) | academic | ICCAD 2022 | slides | [X-Check slides](https://www.cse.cuhk.edu.hk/~byu/papers/C149-ICCAD2022-GPU-DRC-slides.pdf) |
| PDRC package DRC on GPU: 30 to 50 times faster than two CPU checkers | academic | DAC 2024 | paper | [PDRC](https://www.cse.cuhk.edu.hk/~byu/papers/C219-DAC2024-PDRC.pdf) |
| GPurify's own measurement: 6.2 million candidate pairs in 369 ms on 1 thread, 33 ms on 32 threads, 13.1 ms on an RTX 4060 laptop GPU; density windows and field solver never faster on that GPU | GPurify | repository docs | project benchmark | local: `docs/src/explanation/cpu-and-gpu.md` |

### Inferences

- A defensible target statement from these figures: commercial signoff DRC at 7 nm to 5 nm is a
  2-to-4-hour job on 500 to 1,000 cores (about 2,000 to 4,000 core-hours, IC Validator's own
  figure), with 16 GB of memory per core as the planning number for Calibre. Nothing public
  supports a tighter claim for 3 nm or 2 nm.
- Every vendor speed-up figure is relative to the vendor's own earlier product or to a reduced
  rule set (Recon checks half the rules), so none can be used as a cross-tool benchmark.
- The academic GPU speed-ups are measured against KLayout or a research CPU checker on a few
  rule kinds; they are not evidence about the commercial engines.
- For an open tool, per-rule throughput on flat data (shapes or pairs per second per core) is
  the only quantity that can be compared honestly today; a full-chip wall-clock comparison
  needs hierarchy first (section 3, G01).

### Gaps

- No 3 nm or 2 nm full-chip DRC runtime with core count and memory was found for any tool.
- The AWS post's N5 scaling curves (runtime and peak memory against core count) exist as
  figures, but the values were not retrievable.
- A Siemens/Mentor case study on Calibre 2019.2 was relayed as "24 hours on a typical on-premise
  datacentre, 12 hours with 2,000 cloud cores", but I could not tie it to a specific page; one
  candidate is [this SemiWiki post](https://semiwiki.com/?p=285068). Treat as unconfirmed.
- An AWS post titled "Siemens EDA's Calibre nmDRC on Amazon EC2 X2iezn achieves high performance
  and resource savings" exists
  ([link](https://aws.amazon.com/blogs/industries/siemens-edas-calibre-nmdrc-on-amazon-ec2-x2iezn-achieves-high-performance-and-resource-savings))
  and likely holds per-instance runtimes; its numbers were not retrievable.
- AMD and Intel processor benchmark briefs for Calibre nmDRC, and Pegasus or IC Validator
  figures from 2023 to 2026: searches did not run (budget exhausted).

## 6. Foundry certification

### Takeaway

As of late 2026 all three tools are named in certified flows for TSMC's N2P and A16, though for
Pegasus the evidence found is flow-level listings rather than a dated tool-specific release.
Calibre has the widest dated public record (TSMC N2 through A16, Samsung 14 nm to SF2/SF2P,
Intel 18A, 18A-P and 14A). Certification attaches to a tool running a foundry-qualified deck for
a specific design-rule-manual or PDK version. I found no open-source DRC tool named in any of
these certification announcements.

### Cited Findings

| Tool | Foundry and node | Date | What was stated | Source |
|---|---|---|---|---|
| Calibre nmPlatform | TSMC N2 | 2023 (OIP) | "fully certified", covering nmDRC, nmLVS, PERC and YieldEnhancer | [Siemens press release](https://news.siemens.com/en-us/tsmc-oip-2023/) |
| Calibre nmDRC, nmLVS, PERC, xACT | TSMC N3C, N2P, A16 | 2025-04-24 and 2025-09-24 | certified; collaboration on A14 design enablement started | [Siemens, TSMC OIP 2025](https://news.siemens.com/de-de/siemens-tsmc-oip-2025/); [Siemens, TSMC OIP NA 2025](https://news.siemens.com/de-de/siemens-tsmc-oip-na-2025/) |
| Calibre (cloud) | TSMC N2, N3 on AWS | undated | TSMC certified Siemens EDA tools running on AWS | [AWS blog](https://aws.amazon.com/blogs/industries/tsmc-certifies-siemens-eda-tools-on-aws-for-n2-n3-process-node-technology) |
| Calibre nmPlatform, DesignEnhancer | Samsung 14 nm through 2 nm (SF2, SF2P) | 2025-06 | "qualified" for FinFET and MBCFET processes | [Siemens, Samsung SAFE Forum 2025](https://news.siemens.com/da-dk/siemens-samsung-safe-forum-2025) |
| Calibre nmPlatform | Intel 18A and Intel 16 | 2024-02-21 | certified | [Siemens press release](https://news.siemens.com/et-ee/siemens-ifs24-intel-18a/) |
| Calibre nmDRC, nmLVS | Intel 18A production PDK | 2025-04 | certified; enabled in the Intel Foundry custom reference flow | [Siemens press release](https://news.siemens.com/de-de/siemens-intel-foundry-2025/) |
| Calibre nmDRC, nmLVS, PERC, YieldEnhancer | Intel 14A and 18A-P | 2026-07 | certified | [Siemens press release](https://news.siemens.com/en-us/siemens-intel-dac-2026) |
| Calibre | TSMC A16 and others | table copy dated 2026-01 | checkmarks in the physical-verification columns, some items marked work in progress | [Siemens foundry support table](https://www.siemens.com/en-us/partners/eda-ecosystem-solutions/semiconductor-foundry-support/) |
| IC Validator | TSMC A16 | 2025-04-23 | "certified for TSMC A16 process to support DRC and LVS checking" | [Synopsys press release](https://news.synopsys.com/2025-04-23-Synopsys-and-TSMC-Usher-In-Angstrom-Scale-Designs-with-Certified-EDA-Flows-on-Advanced-TSMC-A16-and-N2P-Processes) |
| IC Validator | TSMC A16 and N2P | 2025-09-24 | certified | [Synopsys press release](https://news.synopsys.com/2025-09-24-Synopsys-Collaborates-with-TSMC-to-Drive-the-Next-Wave-of-AI-and-Multi-Die-Innovation) |
| IC Validator | Samsung 5 nm and 4 nm | about 2020-2021 | certified | [EE Journal](https://www.eejournal.com/industry_news/samsung-foundry-certifies-synopsys-ic-validator-for-5nm-and-4nm-advanced-process-technologies/) |
| Pegasus | TSMC N16, N12, N7 | 2020-10-12 | "latest Design Rule Manual (DRM) certification" | [Cadence press release](https://www.cadence.com/en_US/home/company/newsroom/press-releases/pr/2020/cadence-pegasus-verification-system-certified-for-tsmc-n16--n12-.html) |
| Pegasus | TSMC N16 down to N3 | 2020 | certified decks | [Cadence blog](https://community.cadence.com/cadence_blogs_8/b/breakfast-bytes/posts/pegasus-cert) |
| Pegasus | TSMC N2 | 2023-09-27 | part of the certified digital full flow | [Business Wire](https://www.businesswire.com/news/home/20230927623068/en) |
| Pegasus | TSMC N2P, A16 (and A14 flows) | 2025, undated copies | listed among TSMC-certified signoff tools | [Cadence blog](https://community.cadence.com/cadence_blogs_8/b/corporate-news/posts/how-cadence-and-tsmc-are-accelerating-ai-silicon-design-at-advanced-nodes); [iConnect007](https://iconnect007.com/article/151742/cadence-tsmc-collaborate-on-certified-tools-and-siliconproven-ualink-ip/151739/pcb) |
| Pegasus | Samsung 7 nm and 5 nm | about 2020 | certified | [Design & Reuse](https://design-reuse.com/news/49827/cadence-pegasus-verification-samsung-foundry-5nm-7nm.html) |
| Cadence signoff platform | Samsung SF2P | 2025-2026 | flow certification; Pegasus not named in the summary | [Cadence blog](https://community.cadence.com/cadence_blogs_8/b/corporate-news/posts/samsung-foundry-and-cadence-expand-infrastructure-and-physical-ai-solution) |

- What certification refers to: Cadence's 2020 release calls it "Design Rule Manual (DRM)
  certification", and its 2017 launch material says results are "100 percent accurate when run
  with foundry-certified rule decks", so the certified object is a tool together with a
  foundry-qualified deck for a given manual version —
  [Cadence press release 2020](https://www.cadence.com/en_US/home/company/newsroom/press-releases/pr/2020/cadence-pegasus-verification-system-certified-for-tsmc-n16--n12-.html);
  [Cadence launch blog 2017](https://community.cadence.com/cadence_blogs_8/b/di/posts/let-you-drc-fly-cadence-announced-the-biggest-breakthrough-in-soc-physical-verification)
- Siemens describes its SVRF/TVF decks as what foundries use "to establish the signoff results
  against which all designs will be measured", that is, the reference implementation —
  [Calibre nmDRC fact sheet copy](https://www.scribd.com/document/588534400/Calibre-nmDRC-FS-82858-C2)
- Siemens's foundry coverage table lists Intel 18A with physical verification marked done (the
  relayed wording, "done by the foundry", is ambiguous about who did the work), and
  certification is restated per PDK version ("latest Intel 18A production PDK", April 2025) —
  [Siemens foundry coverage table](https://www.siemens.com/en-us/partners/eda-foundry-ecosystem-solutions/samsung-foundry-coverage-table/);
  [Siemens press release](https://news.siemens.com/de-de/siemens-intel-foundry-2025/)
- Below 28 nm each foundry's deck is unique to it —
  [Semiconductor Engineering](https://semiengineering.com/design-rule-complexity-rising)

### Inferences

- Certification is per tool version, per deck, per manual version, and is repeated at each PDK
  release. It is obtained through a foundry programme (TSMC OIP, Samsung SAFE, Intel Foundry's
  alliance), which requires access to the confidential design rule manual and the foundry's
  test layouts. An open-source tool cannot reach it without a foundry partner.
- Reachable equivalents for GPurify are the open PDKs, where the "foundry deck" is public:
  result parity with the foundry's own KLayout or Magic deck on the foundry's test structures
  (GPurify's catalog already cites gf180mcu's unit structures for DRC-002). GlobalFoundries
  (gf180mcu), SkyWater (sky130) and IHP (sg13g2) are the three foundries where such a claim can
  be made and checked in public.
- Because a certified deck is written in the vendor's language, "matching" a commercial tool at
  an advanced node means reproducing that deck's results, which returns to the language gap in
  section 2.

### Gaps

- IC Validator on TSMC N2 (base), Samsung SF3/SF2 and Intel 18A: no tool-specific statement
  found; the announcements cover Synopsys design flows generally.
- Pegasus on Intel 18A and a dated, Pegasus-specific N2P or A16 design-rule-manual
  certification: not found.
- GlobalFoundries, UMC and SMIC certification lists for the three tools: not searched (budget).
- The mechanics of certification (number of test cases, required match rate, runtime criteria):
  no public description found. Unsourced background: it is generally understood as a regression
  of the vendor's deck against the foundry's golden results on a QA layout suite.
- Synopsys and Cadence announcements from 2026 were not searched; the table may understate
  their current status.
