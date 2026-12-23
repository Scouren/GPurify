# GPurify's twenty issues miss most signoff gaps

This report enumerates 241 feature additions that GPurify needs to stand level with Calibre, IC Validator and StarRC, and Pegasus and Quantus, and its 20 open issues address only 27 of them. The issues track 19 of the 101 catalog rows the project itself marks as not fully implemented, plus one cross-cutting 45-degree sweep, so 80 self-declared rows have no issue. Outside DRC hierarchy (#20), rule programmability (#14) and incremental rechecking (#16), no issue exists for any structural gap that the comparison with the proprietary tools exposes: hierarchical LVS and extraction, OASIS, a results database a viewer can open, foreign-deck import, distributed execution, context-aware capacitance, a random-walk field solver, multi-feed power grids or a UPF reader. The shortfall is therefore not rule-kind count but six engine properties: flat-only processing, no programmability in the deck, single-machine execution, closed-form capacitance, results nobody can open in a layout viewer, and a validation harness that is not wired into the build. Of the 241 additions, 196 are closable by code from public definitions. Three classes are not: foundry certification, NDA-bound or encrypted decks and technology files, and data no one publishes (EUV and gate-all-around rules, lithography and CMP models, foundry ESD and electromigration limits). "Beat" is demonstrable only on open PDKs, where GPurify already leads on bit-identical results, fail-closed outcomes, a GPU kernel and an MIT licence. All vendor-side facts below come from search-result summaries of pages that could not be opened, most are vendor marketing, and the GPurify audit was read-only: nothing was built or run.

## The tracker covers 21 of 101 self-declared gaps and few structural ones

GPurify keeps its own scorecard, a 265-row check catalog, and it is the best starting inventory. It records **164 rows implemented, 11 expressible, 89 partial and 1 missing** ([check catalog](https://github.com/Scouren/GPurify/blob/main/tests/check-catalog.tsv), [README](https://github.com/Scouren/GPurify/blob/main/README.md)). "Expressible" means the check has no rule kind of its own but can be written with general deck operations. The catalog attributes almost every gap to one of four causes: flat-only processing, rule kinds that refuse non-rectilinear geometry, LEF58 or foundry semantics with no public definition, and models whose calibration values no open PDK publishes.

| Domain | Implemented | Expressible | Partial | Missing | Total | Not-implemented rows with an open issue |
|---|---:|---:|---:|---:|---:|---:|
| DRC | 56 | 6 | 44 | 0 | 106 | 10 (8 direct, 2 through #21) |
| LVS | 33 | 1 | 15 | 1 | 50 | 4 |
| ERC | 64 | 4 | 14 | 0 | 82 | 0 |
| PEX | 9 | 0 | 8 | 0 | 17 | 2 |
| Flow | 2 | 0 | 8 | 0 | 10 | 5 |
| Total | 164 | 11 | 89 | 1 | 265 | 21 of 101 |

The 20 open issues, numbered #2 to #21, all carry the `enhancement` label, were migrated on 2026-10-29 and have no comments ([issue tracker](https://github.com/Scouren/GPurify/issues)). Nineteen of them mirror one catalog row each and #21 is a sweep across rule kinds. **ERC has 18 not-implemented rows and no issue at all.** The map below gives each issue, the gap it closes, the proprietary capability it answers, and the adjacent gap that stays open after the issue closes. The feature ids in the last column refer to the domain tables later in this report.

| Issue | Catalog row | Gap the issue closes (work left) | Proprietary counterpart | Stays open afterwards |
|---|---|---|---|---|
| [#2](https://github.com/Scouren/GPurify/issues/2) | DRC-028 | Stub-width RANGE; SPACINGTABLE INFLUENCE (two stubs near a wide wire) | LEF influence spacing as signoff decks apply it | Nothing in the row |
| [#3](https://github.com/Scouren/GPurify/issues/3) | DRC-032 | CONCAVECORNER, WIDTH table, SAMEMASK, CORNERONLY, EXCEPTJOGLENGTH, EXCEPTSAMENET/SAMEMETAL; sky130 poly.4 over-report | LEF58_CORNERSPACING | Nothing in the row |
| [#4](https://github.com/Scouren/GPurify/issues/4) | DRC-033 | MINSPANLENGTH/MAXSPANLENGTH; LEF58_FORBIDDENSPACING WIDTH/WITHIN/TWOEDGES; preferred direction | Forbidden spacing and pitch ranges | Nothing in the row |
| [#5](https://github.com/Scouren/GPurify/issues/5) | DRC-035 | Track grids: LEF PITCH, LEF58_PITCH, LEF58_RIGHTWAYONGRIDONLY | Gridded-design rules | Nothing in the row |
| [#6](https://github.com/Scouren/GPurify/issues/6) | DRC-063 | Run-length second value, CENTERTOCENTER, CENTERANDEDGE, SAMENET/SAMEMETAL, cross-layer LAYER tables, EXACTALIGNEDSPACING, SPACINGTABLE ORTHOGONAL | LEF58 cut-class spacing tables | Nothing in the row |
| [#7](https://github.com/Scouren/GPurify/issues/7) | LVS-002 | LEF58_MUSTJOINALLPORTS; remaining implicit-join forms | Calibre VIRTUAL CONNECT COLON and NAME | Text and port policy (L06, L07) |
| [#8](https://github.com/Scouren/GPurify/issues/8) | LVS-005 | Open isolation; short localisation beyond the single shortest path | Calibre LVS ISOLATE SHORTS and OPENS, IC Validator short finder, PVS short locator | Targeted and interactive isolation modes (L03) |
| [#9](https://github.com/Scouren/GPurify/issues/9) | LVS-033 | Unlabelled pins, membership by bounding box, undefined reference subcircuit, 256-pin cap | Calibre LVS BOX per side | Hierarchical compare with cell correspondence (L22) |
| [#10](https://github.com/Scouren/GPurify/issues/10) | LVS-067 | Parameters of a cell recognised by name, Spectre subcircuit instances as device models, recognition by drawn topology; VPP and ESD fixed cells | Calibre LVS DEVICE TYPE mapping | Programmable device properties (L11) |
| [#11](https://github.com/Scouren/GPurify/issues/11) | PEX-003 | Conformal dielectrics in the field solve; polarisation beyond the truncated window | Conformal layers in foundry stacks | Context-aware coupling on every net (P01), random-walk solver (P03) |
| [#12](https://github.com/Scouren/GPurify/issues/12) | PEX-013 | Junction and substrate capacitance, lateral doping, contact resistance, trench isolation, grids above 1,500 lines | Substrate extraction products | Substrate noise analysis (P31) |
| [#13](https://github.com/Scouren/GPurify/issues/13) | FLOW-005 | Shared-deck library as first step; editor integration | Calibre RealTime, IC Validator Live DRC, iPegasus | In-router DRC and repair (F15), resident process (S14) |
| [#14](https://github.com/Scouren/GPurify/issues/14) | FLOW-006 | Custom ERC rules; a KLayout snippet per rule; an expression or scripting language in the deck | TVF, PXL functions, PERC rule interfaces, eqDRC | LVS device property programs (L11), user properties on shapes (D54) |
| [#15](https://github.com/Scouren/GPurify/issues/15) | FLOW-007 | Timing-aware, staggered and multi-size fill; cover_density, density_balance, density_cmp targets; OpenROAD differential | SmartFill, IC Validator fill, Pegasus fill | Multi-patterning-aware and ECO fill (F22) |
| [#16](https://github.com/Scouren/GPurify/issues/16) | FLOW-008 | Incremental ERC, LVS, PEX; net_spacing; changed-nets-only scope; stages, waivers, custom rules; a CLI with persistent state | Incremental engines behind in-design tools | Checkpoint and restart (S10) |
| [#17](https://github.com/Scouren/GPurify/issues/17) | FLOW-009 | New power straps and via arrays, wire spreading, timing-aware choices | Calibre DesignEnhancer | Antenna repair (E38), filler and decap insertion (F25) |
| [#18](https://github.com/Scouren/GPurify/issues/18) | DRC-116 | Arbitrary angles on an exact rational or integer grid; tolerance option; true curves | eqDRC for curved layouts | Diagonal width and spacing kinds (D03) |
| [#19](https://github.com/Scouren/GPurify/issues/19) | DRC-121 | Layer selection by net through a second derivation after extraction | Net-aware derived layers | User properties on shapes (D54) |
| [#20](https://github.com/Scouren/GPurify/issues/20) | DRC-123 | Per-cell rule evaluation with context-dependent interactions; flat stays the oracle | Hierarchical engines of all three vendors | Hierarchical LVS, PEX and ERC (L22, P35, E43); tiling and distribution (S07 to S09) |
| [#21](https://github.com/Scouren/GPurify/issues/21) | DRC-002, DRC-037 | 45-degree support in every remaining rule kind | Every check at any angle | Arbitrary angles, which #18 covers |

Four issue bodies are stale: #9, #10, #12 and #18 still call their rows `missing` while the catalog now says `partial`, so the plan should take the remaining work from the catalog notes, not from the issue text. The documentation also links issue numbers 23 and 25 under an upstream `OpenFAT/GPurify` repository that could not be reached, so newer upstream issues may exist that this report does not reflect ([run features](https://github.com/Scouren/GPurify/blob/main/docs/src/reference/run-features.md)).

Three conventions apply to every table below. The "Issue" column says `none` when no open issue tracks the addition. The "Closable" column is this report's judgement: **Code** means closable from public definitions; **Code, values not public** means the mechanism can be built but its definition or calibration is unpublished, so parity cannot be shown publicly and users must supply the numbers; **No** means code cannot close it. Catalog row ids in the "Evidence" column cite the check catalog linked above.

GPurify is already ahead on four properties, and the plan should protect them. This research found no vendor claim of byte-identical DRC reports across thread counts or devices, no vendor equivalent of the fail-closed outcomes, and no GPU signoff DRC engine. Reports are **bit-identical across thread counts and across CPU and GPU**; a rule that cannot be checked records `refused` or `skipped` and fails the run instead of passing silently; a DRC pair-distance kernel runs on CUDA and HIP; and the licence is MIT, with no per-core fee ([CPU and GPU](https://github.com/Scouren/GPurify/blob/main/docs/src/explanation/cpu-and-gpu.md), [report reference](https://github.com/Scouren/GPurify/blob/main/docs/src/reference/report.md)). Its 83 DRC rule kinds also dwarf the three or four that academic GPU checkers implement ([OpenDRC](https://www.cse.cuhk.edu.hk/~byu/papers/C172-DAC2023-OpenDRC.pdf), [X-Check](https://www.cse.cuhk.edu.hk/~byu/papers/C149-ICCAD2022-GPU-DRC.pdf)).

## DRC needs 59 additions, and 48 have no issue

GPurify's DRC gap is concentrated in three places: router-rule qualifiers, non-rectilinear geometry, and the deck language. Of 106 DRC rows, 44 are partial, and **12 of the 16 spacing rows and 7 of the 8 DFM rows are partial**. Most partial spacing, cut and dimension rows are LEF58 qualifiers whose only public reading is OpenROAD's router, documented in the LEF/DEF 5.8 reference ([LEF syntax](https://coriolis.lip6.fr/doc/lefdef/lefdefref/LEFSyntax.html)). The proprietary decks these rows imitate are large: a 28 nm deck was reported at about 2,500 rules in 15,000 lines of code ([SemiWiki](https://semiwiki.com/?p=519)), and rule complexity keeps rising ([Semiconductor Engineering](https://semiengineering.com/design-rule-complexity-rising)).

Two rows deserve priority because they can produce a wrong pass, the worst outcome for a signoff tool. Edge enclosure misses diagonal gaps and "can pass a layout a sign-off deck would flag" ([overlay reference](https://github.com/Scouren/GPurify/blob/main/docs/src/reference/drc/overlay.md)). And every kind outside a set of about 12 records `refused` on a 45-degree or any-angle layer, which is safe but leaves analog and RF layouts unchecked.

| Id | Feature addition | Evidence | Issue | Closable |
|---|---|---|---|---|
| D01 | 45-degree edges in every remaining kind: max_enclosure, full_width, enclosure with a wire band, asymmetric and adjacent enclosure with a 45-degree inner shape, extension, overlap, cut_size, max_width, end-of-line, run-length, corner, wide and table spacings, density, cheesing, net_spacing, tap distance, multi-patterning, edge kinds | DRC-002, DRC-037 | #21 | Code |
| D02 | Arbitrary angles on an exact rational or integer grid in every kind; a tolerance option; true curves | DRC-116; vendor route is eqDRC ([Siemens](https://blogs.sw.siemens.com/calibre/2017/01/16/using-calibre-eqdrc-verification-methodology-for-curved-layouts-in-silicon-photonics/)) | #18 | Code |
| D03 | DIAGWIDTH, DIAGSPACING and DIAGMINEDGELENGTH as rule kinds | DRC-038 | none | Code |
| D04 | Edge enclosure that sees diagonal gaps | DRC-051 | none | Code |
| D05 | Deck-chosen severity (error, warning, continue with a note) for each layout-input exception; notes for spikes and magnified placements | DRC-124; Calibre `LAYOUT INPUT EXCEPTION SEVERITY` | none | Code |
| D06 | LEF58_WIDTHTABLE fracture into rectangles, WRONGDIRECTION, ORTHOGONAL; ASAP7 M4.W.3 and M4.W.4 | DRC-015 | none | Code |
| D07 | LENGTH qualifier and negative parallel run length on wrong-direction width and spacing | DRC-016 | none | Code |
| D08 | LEF58_MINSTEP CONVEXCORNER, CONCAVECORNER with a second length; MINBETWEENLENGTH with EXCEPTSAMECORNERS; NOADJACENTEOL without MINADJACENTLENGTH | DRC-020 | none | Code |
| D09 | Path length of a bent feature | DRC-021 | none | Code, values not public (no public definition) |
| D10 | PROTRUSIONWIDTH with a positive LENGTH | DRC-125 | none | Code |
| D11 | Two-widths table: negative run length, WRONGDIRECTION, SAMEMASK, EXCEPTEOL, EXCEPTWITHIN | DRC-027 | none | Code |
| D12 | Stub-width RANGE and SPACINGTABLE INFLUENCE; remove the over-hold near a wide corner | DRC-028 | #2 | Code |
| D13 | End-of-line qualifiers: OTHERENDWIDTH, EQUALRECTWIDTH, EXACTWIDTH, SAMEMASK, EXCEPTEXACTWIDTH, FILLCONCAVECORNER, WITHCUT, TOCONCAVECORNER, TONOTCHLENGTH, ENDTOEND cut spaces and wrong-direction extension, WITHIN wrong-direction, PARALLELEDGE run length, SAMEMETAL, NONEOLCORNERONLY, PARALLELSAMEMASK; the two documented differences from TritonRoute | DRC-029 | none | Code, except PARALLELSAMEMASK |
| D14 | LEF58_EOLKEEPOUT CLASS; exemption per maximal rectangle instead of per figure | DRC-030 | none | Code |
| D15 | ASAP7 M4.S.4 tip-to-tip by width class | DRC-031 | none | Code |
| D16 | Corner spacing: CONCAVECORNER, WIDTH table, SAMEMASK, CORNERONLY, EXCEPTJOGLENGTH, EXCEPTSAMENET/SAMEMETAL | DRC-032 | #3 | Code |
| D17 | Forbidden spacing: span-length limits, WIDTH/WITHIN/TWOEDGES, preferred direction | DRC-033 | #4 | Code |
| D18 | Maximum spacing between wires on a routing layer (only the cut form exists) | DRC-034 | none | Code, values not public (no public source) |
| D19 | Track grids: LEF PITCH, LEF58_PITCH, LEF58_RIGHTWAYONGRIDONLY | DRC-035 | #5 | Code |
| D20 | Span-length table ORTHOGONAL | DRC-036 | none | Code |
| D21 | Selectable reading of direction-dependent spacing (Magic's and KLayout's readings of sky130 lvtn.3b differ) | DRC-055 | none | Code |
| D22 | Limits inside implemented rows: LEF58_AREA exceptions, ADJACENTCUTS EXCEPTSAMEPGNET, sky130 via.13 | DRC-017, DRC-062, DRC-049 | none | Code |
| D23 | LEF58_ENCLOSURE EOL | DRC-042 | none | Code |
| D24 | "Meet one of several rows" enclosure semantics; LEF58_ENCLOSURETABLE | DRC-043 | none | Code |
| D25 | LEF58_SPACING EXACTALIGNED (one ASAP7 rule exists today) | DRC-053 | none | Code, LEF form not publicly defined |
| D26 | Cut-class tables: run-length second value, CENTERTOCENTER and CENTERANDEDGE cells, SAMENET/SAMEMETAL, cross-layer tables, EXACTALIGNEDSPACING, SPACINGTABLE ORTHOGONAL | DRC-063 | #6 | Code |
| D27 | LEF58_MINIMUMCUT AREA, SAMEMETALOVERLAP, FULLYENCLOSED | DRC-066 | none | Code |
| D28 | Keep-out zone: EXTENSION without ENDEXTENSION, SPIRALEXTENSION, EXCEPTEXACTALIGNED, square cut classes | DRC-126 | none | Code |
| D29 | Slotting rules GF180 MSLOT.4b and MSLOT.6 | DRC-075 | none | Code, values not public |
| D30 | Wells as nets and text tags for cross-layer net spacing; sky130 nwell.7, vhvi.8, hvnwell.8, hv.nwell.1 in the shipped deck | DRC-081 | none | Code |
| D31 | sky130 x.22 exemption labels and areaid.stdcell exclusion; MUSTJOINALLPORTS read from LEF | DRC-084 | none (LEF reading overlaps #7) | Code |
| D32 | Conditional seal-ring rule (sky130 x.27) | DRC-095 | none | Code |
| D33 | Pad, bump, pillar and circuit-under-pad check kinds (expressible only today; "there is no pad-specific check") | DRC-096 | none | Code |
| D34 | Per-placement pcell rules (sky130 x.26, x.27) | DRC-097 | none | Code |
| D35 | Cell edge-type spacing: EXCEPTNONFILLERINBETWEEN, OPTIONAL, SOFT, EXACT, a DEFAULT type; a differential against OpenROAD | DRC-127 (DEF input only today) | none | Code |
| D36 | Own kinds or shipped deck rows for checks that are only expressible: maximum area, fill geometry, no-fill regions | DRC-018, DRC-073, DRC-074 | none | Code |
| D37 | PARALLELSAMEMASK pre-coloured spacing | DRC-102 | none | Code, values not public |
| D38 | Line-end, corner and via stitch bans | DRC-103 | none | Code, values not public |
| D39 | Further TRIMMETAL rules | DRC-105 | none | Code, values not public |
| D40 | SADP: trim-mask width, space and overlay on feature edges; bent lines | DRC-128 | none | Code |
| D41 | SAQP and SALELE decomposition (only one grid colouring is public) | DRC-128 note; [Siemens](https://blogs.sw.siemens.com/calibre/2020/09/09/samp-series-finishes-with-samp-cut-mask-decomposition-techniques/) | none | Code, partly not public |
| D42 | Cut-mask rule kinds: cut width, minimum and maximum cut length, tip-to-tip, side-to-side, corner-to-corner between cuts | Same Siemens source | none | Code |
| D43 | Decomposition as an output: write the coloured masks, generate the cut mask, repair colouring conflicts | Same Siemens source | none | Code |
| D44 | EUV-specific rules (stochastic-defect and mask rules) | No catalog row; [Siemens](https://blogs.sw.siemens.com/calibre/2025/10/06/design-rule-checking-in-todays-integrated-circuit-design-environment) | none | No: definitions not public |
| D45 | Gate-all-around and nanosheet device rules | No catalog row; [Siemens](https://blogs.sw.siemens.com/calibre/2025/10/30/design-rule-checking-guide) | none | No: definitions not public |
| D46 | DFM scoring beyond space, width and enclosure; cell-level scores | DRC-111; [YieldAnalyzer](https://www.siemens.com/lv-lv/products/ic/calibre-design/design-for-manufacturing/yield-analyzer/) | none | Code |
| D47 | Critical area for opens; per net instead of per figure | DRC-112; YieldAnalyzer | none | Code |
| D48 | CMP topography simulation and lithography process-window hotspots | DRC-113; [CMP Analyzer](https://eda.sw.siemens.com/en-US/ic/calibre-design/design-for-manufacturing/cmp-analyzer) | none | Engine by code; calibrated optical, resist and polish models are not public |
| D49 | Pattern matching with ranged (fuzzy) edges and multi-layer patterns | DRC-114; [Calibre Pattern Matching](https://www.siemens.com/en-us/products/ic/calibre-design/physical-verification/pattern-matching/) | none | Code |
| D50 | Equations over measured values written in the text deck | DRC-115; eqDRC | #14 | Code |
| D51 | Via doubling driven by the redundancy score (the `enhance` command already adds second cuts) | DRC-117, FLOW-009 | none (related to #17) | Code |
| D52 | Layout-dependent-effect and stress limits as DRC kinds (the distances exist only as LVS parameters) | LVS-074; [Siemens](https://blogs.sw.siemens.com/calibre/2017/07/25/in-design-signoff-drc-not-just-a-dream/) | none | Code, values not public |
| D53 | Layer selection by net after extraction | DRC-121 | #19 | Code |
| D54 | User-defined properties carried on shapes and results | [Siemens DFM Property](https://eda.sw.siemens.com/en-US/ic/calibre-design/design-for-manufacturing/yield-enhancer-smartfill) | none | Code |
| D55 | Custom rules written in the deck language or a scripting language | FLOW-006; [PXL functions](https://www.synopsys.com/videos/ic-validator-functions.html) | #14 | Code |
| D56 | Rule selection at run time and named check recipes on the command line | [PXL select](https://www.synopsys.com/videos/drc-four.html); [RealTime recipes](https://eda.sw.siemens.com/en-US/ic/calibre-design/interfaces/realtime-digital) | none | Code |
| D57 | A deck `include` statement; hierarchy controls stated in the deck | [Deck reference](https://github.com/Scouren/GPurify/blob/main/docs/src/reference/deck/README.md); PXL `hierarchy_options()` | none (#20 covers the engine only) | Code |
| D58 | Hierarchical rule evaluation per cell with context-dependent interactions | DRC-123 | #20 | Code |
| D59 | Gray-boxing of unfinished blocks; interface DRC that reads the block's own layout instead of its abstract | FLOW-004; [Calibre Recon](https://www.siemens.com/en-gb/products/ic/calibre-design/physical-verification/early-verification/) | none | Code |

The proprietary deck languages themselves could not be measured. The SVRF manual is under non-disclosure ([KLayout forum](https://www.klayout.de/forum/discussion/comment/9008/)), so no operation count for SVRF, PXL or PVL was obtained and D50 to D57 are derived from product descriptions, not from a language reference.

## LVS falls short on hierarchy and on device measurement

GPurify's LVS compares flat, measures devices by bounding box, and exposes a small option surface. Of 50 LVS rows, 15 are partial and one, semi-series MOS, is the catalog's only `missing` row. The reference netlist is flattened and compared device by device, with no per-cell matching and no cell-correspondence list, and a reference above 2^28 flat elements or 1,024 levels is refused ([flat count](https://github.com/Scouren/GPurify/blob/main/src/ingest/flat_count.zig)). Calibre's hierarchical LVS keeps the database hierarchy and takes a list of corresponding cells, as a public document quoting its manual shows ([brICk Calibre notes](https://github.com/electronicvisions/brick/blob/master/doc/calibre.tex)).

The size of the commercial option surface is visible in public artefacts that were read in full. One Calibre LVS report for an open SerDes design echoes about 60 switches and 179 TRACE PROPERTY lines ([OpenSERDES report](https://github.com/SparcLab/OpenSERDES/blob/master/DFF/DFF.lvs.report)). The other artefacts are the FreePDK45 Calibre rule file ([FP45](https://github.com/mflowgen/freepdk-45nm/blob/master/calibre-lvs.rule)), a sky130 Calibre control file ([SKYBAG](https://github.com/google/skywater-pdk-libs-sky130_bag3_pr/blob/main/calibre_setup/lvs.svrf)) and the FreePDK3 IC Validator runset with its user functions ([FP3](https://github.com/ncsu-eda/FreePDK3/blob/main/icv/FreePDK3_main.lvs.rs), [FP3 functions](https://github.com/ncsu-eda/FreePDK3/blob/main/icv/FreePDK3_main.lvs.rs.user_functions)). The table names these artefacts where they are the evidence. **The largest device gap is L11**: commercial decks compute device properties with programs in the deck, where GPurify has fixed recognisers.

| Id | Feature addition | Evidence | Issue | Closable |
|---|---|---|---|---|
| L01 | Read LEF58_MUSTJOINALLPORTS; colon-suffix virtual connect with a report switch | LVS-002; SKYBAG | #7 | Code |
| L02 | Isolate opens; report every shorting route, not only the shortest path | LVS-005 | #8 | Code |
| L03 | Targeted short isolation: by net, layer or region; power and ground first; extract only the connectivity needed; an interactive locator with temporary labels and re-run on the changed area | [Siemens](https://blogs.sw.siemens.com/calibre/2024/10/21/enhanced-short-isolation-process-for-faster-circuit-verification/); [Synopsys](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/white-papers/explorer-lvs-wp.pdf); [Cadence](https://www.cadence.com/en_US/home/resources/white-papers/pvs-interactive-short-locator-establishing-efficiency-and-predictability-in-the-lvs-short-debug-process-for-advanced-soc-design-wp.html) | none | Code |
| L04 | One cut joining an ordered list of lower layers, with upper layers shielding lower ones | FP45; FP3 | none | Code |
| L05 | One-way soft connect with a rule for which net wins; soft-check abort and upper/lower switches; soft substrate pins | FP3; SKYBAG; OpenSERDES report | none | Code |
| L06 | Text policy: top-only or all-level text; all-numeric names, colon and semicolon handling, illegal-character replacement; merging of same-named open nets and which name survives | FP3 | none | Code |
| L07 | Port objects on separate port text and polygon layers; port policy switches (ignore ports, check port names, ignore trivially named ports, globals as ports) | FP45; OpenSERDES report | none | Code |
| L08 | Power and ground name lists used by extraction and compare; abort on supply error; per-cell supply handling | FP45; SKYBAG | none | Code |
| L09 | Policy for duplicate layout cell definitions at read time | FP3 | none | Code |
| L10 | 3D connectivity: non-rectangular bumps, dies on different grids, interposer and TSV | LVS-073 | none | Code |
| L11 | Programmable property computation in the deck: named properties, geometry functions (area, perimeter, shared-edge length), conditionals, macros reused across devices | FP45; FP3 functions | none | Code |
| L12 | MOS W and L from seed-to-pin shared-edge lengths instead of the marker bounding box; AS/AD/PS/PD where diffusion is drawn in pieces; parameters kept through series merges | LVS-060; FP45 | none | Code |
| L13 | Bent-resistor path length; capacitor w and l; BJT emitter count, multi-emitter, base area and perimeter; spiral-inductor geometry and an inductance computed from it | LVS-061, LVS-062, LVS-064, LVS-065 | none | Code |
| L14 | FinFET junction terms (ADEJ, ASEJ, PDEJ, PSEJ from fin width and length) saved on the device | FP3 functions | none | Code |
| L15 | Device families: high-voltage and extended-drain MOS, resistor families (fixed-width poly, diffusion, metal, fuse, short), MIM and varactor with w, l and m, user-named device classes | OpenSERDES report | none | Code |
| L16 | Subcircuit-modelled devices: parameters of a cell recognised by name, Spectre subcircuit instances as device models, recognition by drawn topology; VPP and ESD fixed cells | LVS-067 | #10 | Code |
| L17 | Optional pins and a per-pin compare switch; netlist conventions (reversed W/L, strict W/L, implied MOS area, multiplier parameter name) | FP3; OpenSERDES report | none | Code |
| L18 | Layout-dependent-effect parameters: SD finger spacing, non-rectangular gates, OD and well holes | LVS-074 | none | Code; no open deck states the layers |
| L19 | Recognisers in the shipped decks: sky130 bipolars, pd2nw, 20 V and native devices; gf180 diodes, well resistors, bipolars, MiM, MOS capacitors; IHP npn13G2, rfmos, varicaps, Schottky, ESD devices, metal resistors | [Shipped decks](https://github.com/Scouren/GPurify/blob/main/docs/src/reference/shipped-decks.md) | none | Code |
| L20 | Semi-series MOS reduction | LVS-042; the Calibre switch appears in the OpenSERDES report | none | Code, values not public (no public definition) |
| L21 | Device extraction by pattern matching | A patent title only | none | Code; weak evidence |
| L22 | Hierarchical comparison: keep the hierarchy, a cell-correspondence list, automatic hierarchy optimisation, expand-unbalanced, flatten-inside and preserve-parameterised-cell switches, instances paired as units, a per-cell result table; lift the 2^28 flat cap | LVS-010, LVS-017; brICk notes; [Siemens](https://blogs.sw.siemens.com/calibre/2024/04/23/balancing-performance-vs-debuggability-in-lvs-circuit-verification/) | none (#20 is DRC only) | Code |
| L23 | Equivalence points; patterns that mark tool-generated names so only user names seed matching | OpenSERDES report | none | Code |
| L24 | Gate recognition for AOI and OAI groups in any order and for mixed sizes; logic injection | LVS-047; FP45; OpenSERDES report | none | Code |
| L25 | Reduction gated by a tolerance on named properties per element and model; reduction priority; user-programmable merged-property rules | OpenSERDES report; FP3 functions | none | Code |
| L26 | Swappable pins on cells | LVS-030 note | none (needs L22) | Code |
| L27 | Filter options K, P and Q and the unlisted ones; filters per side; filtering a named device as a short | LVS-048; SKYBAG; OpenSERDES report | none | Code |
| L28 | Tracing of differently named properties per element and model with absolute or relative tolerance; a subtype strictness switch | FP45; OpenSERDES report | none | Code |
| L29 | Black boxes declared per side; unlabelled pins; membership by cell, not bounding-box extent; undefined reference subcircuits; more than 256 pins | LVS-033 | #9 | Code |
| L30 | Netlist reading: `.global`, `.param` and parameterised subcircuits, `.include`, `.model`, CDL `$` extensions, Spectre `include` and `parameters`, Verilog `ifdef USE_POWER_PINS`, `1'b0` constants, instance arrays, bus-notation mapping, case and SPICE reading switches | [Netlist reference](https://github.com/Scouren/GPurify/blob/main/docs/src/reference/lvs/netlists.md) | none | Code |
| L31 | Structured report: settings in force, object counts before and after reduction, per-cell summary, filter and reduction statistics, report limits | OpenSERDES report | none | Code |
| L32 | Persistent cross-reference database for the extractor and a viewer; layout-to-schematic cross-probing; hierarchical "fix once" reporting | SKYBAG; [Cadence](https://community.cadence.com/cadence_blogs_8/b/di/posts/pegasus-get-your-wings-pegasus-results-viewer--lvs) | none | Code |
| L33 | Reduced early-design compare mode | Explorer LVS white paper cited at L03 | none | Code |
| L34 | OASIS layout input | [GDS reader](https://github.com/Scouren/GPurify/blob/main/src/ingest/gds.zig) | none | Code |
| L35 | Layout and schematic read straight from OpenAccess or DFII | SKYBAG runset | none | No: closed database; stream-out is the route |
| L36 | Parallel and GPU use in extraction and comparison, with a published LVS benchmark | Thread and GPU use in LVS is undocumented | none | Code |

The speed claims attached to the vendors' early-design LVS modes are marketing and relative to the vendor's own baseline: Siemens states 6 to 10 times faster short isolation and Synopsys 30 times faster Explorer LVS, in the sources linked at L03. Calibre's nmLVS fact sheet was only seen as a search summary ([Siemens](https://static.sw.cdn.siemens.com/siemens-disw-assets/public/6KFNhwWdL7pnbYGUMDwSkM/en-US/82860_Siemens%20SW%20Calibre%20nmLVS%20FS%2082860%20F.pdf)).

## ERC has the rule kinds but lacks the engines behind PERC-class tools

GPurify's 57 electrical rule kinds cover antenna, EM and IR drop, ESD, latch-up, voltage and connectivity, and 64 of 82 ERC rows are implemented. The gap is in the engines under those kinds. **A supply is fed at one point**, a clamp is recognised by model name and not by circuit topology, there is no way to write an ERC rule outside the compiled code, and no check runs on a netlist alone ([IR drop and EM](https://github.com/Scouren/GPurify/blob/main/docs/src/explanation/ir-drop-and-em.md), [run features](https://github.com/Scouren/GPurify/blob/main/docs/src/reference/run-features.md)). Programmable electrical rule checkers are defined by exactly those abilities: user-written topology rules over netlist and layout together ([Synopsys glossary](https://www.synopsys.com/glossary/what-is-programmable-electrical-rules-checking.html)). **Only two of the 45 additions below have an issue.**

| Id | Feature addition | Evidence | Issue | Closable |
|---|---|---|---|---|
| E01 | Custom ERC rules through a deck-level or scripting interface | FLOW-006 | #14 | Code |
| E02 | Netlist-only (pre-layout) run of the same checks | [Cadence PVS](https://www.cadence.com/en_US/home/resources/datasheets/cadence-physical-verification-system-ds.html) | none | Code |
| E03 | Clamp recognition by circuit pattern (RC clamp, diode string, primary and secondary stages); a rail-clamp topology rule within a domain | ERC-C1 notes; [Siemens packaged checks](https://resources.sw.siemens.com/en-US/white-paper-ensuring-esd-protection-verification-with-calibre-perc-packaged-check) | none | Code |
| E04 | Derived internal supplies (charge pumps, regulators); voltage propagation with threshold drop and body effect | [Siemens voltage propagation](https://resources.sw.siemens.com/en-US/white-paper-protecting-against-ic-reliability-failures-with-automated-voltage) | none | Code |
| E05 | UPF and CPF reader; retention cells, always-on cells in switched domains, cells on the virtual instead of the real net | ERC-F14 | none | Code |
| E06 | Path checks through other device types and pins, device property constraints, per-cell types and checks; fanout that counts more than gates | ERC-H3, ERC-H4 | none | Code |
| E07 | Analog constraints: anti-parallel current, dummies, identical surroundings and STI context, well-proximity distance, symmetry axes, alignment, clustering; use of the deck's mismatch coefficients | ERC-H2; [Siemens](https://resources.sw.siemens.com/en-US/white-paper-automated-constraint-checks-enhance-analog-design-reliability) | none | Code |
| E08 | Simulator-coupled dynamic checks: transient floating-gate leakage, DC paths, device operating conditions | [PrimeSim Reliability](https://www.synopsys.com/implementation-and-signoff/ams-simulation/primesim-reliability-analysis.html) | none | Code |
| E09 | Export of the ESD sub-network as a SPICE netlist | [Siemens](https://news.siemens.com/de-de/calibre-perc-esd/) | none | Code |
| E10 | HCI static stress condition; safe-operating-area checks on power devices | ERC-F4 | none | Code |
| E11 | Device aging (BTI, HCI) with foundry models | PrimeSim Reliability | none | No: simulator territory with foundry models |
| E12 | ESD design window: each protected device's own terminal voltages, snapback trigger voltage, a voltage per clamp | ERC-C8 | none | Code, values not public |
| E13 | CDM: bus inductance and transient discharge | ERC-C9; [Voltus ESD](https://community.cadence.com/cadence_blogs_8/b/di/posts/voltusesd) | none | Code |
| E14 | TLP and snapback device models, transient HBM and CDM simulation with competitive triggering; pulse waveform and self-heating | ERC-C7, ERC-C8; [PathFinder-SC](https://www.synopsys.com/implementation-and-signoff/signoff/pathfinder-sc.html); [Magwel ESDi](https://primarius-tech.com/en/products/analog_design_eda/ESDien.html) | none | Code, values not public |
| E15 | Multi-bump and bump-to-bump point-to-point resistance and current density; cell-based reuse of results | [Siemens P2P/CD](https://resources.sw.siemens.com/en-US/white-paper-simplify-the-creation-of-customized-p2p-cd-esd-reliability-verification) | none | Code |
| E16 | Finger-count, total-finger-width and ballast rules | ERC-C11 | none | Code |
| E17 | Package, 2.5D and 3D ESD with resistance, current, clamp size and CDM level; package R, L and C; assembly-level P2P/CD across die, interposer and package; hybrid-bond awareness | ERC-C12; [Siemens 3DPERC](https://blogs.sw.siemens.com/calibre/2026/01/21/esd-verification-in-3d-ics/) | none | Code |
| E18 | System-level (IEC) ESD robustness beyond path existence | ERC-C13; [ESDA TR18.0-01](https://www.esda.org/assets/Store/ToC/ESD-TR18.0-01-25-TOC.pdf) | none | Needs simulation, per the catalog |
| E19 | Latch-up: off-chip over- and undershoot as a modelled injector, partial-polygon victims, pocket-to-pocket rules, a substrate-current model, a mapping onto the roughly 14 ESDA-derived guard-ring checks Siemens describes | ERC-D5, ERC-D6; [Siemens](https://blogs.sw.siemens.com/calibre/2025/09/23/safeguarding-ic-reliability-calibre-percs-latch-up-guard-ring-check/) | none | Code |
| E20 | Shipped-deck repairs: ESD pad rows that find no pad, gf180 IO.1 to IO.4 latch-up rows with no target, IHP antenna over-report with a diode | Shipped decks reference | none | Code |
| E21 | Multiple pads or bumps feeding one supply net | ERC-E8 | none | Code |
| E22 | Dynamic IR with phased loads, vector-driven activity (VCD, FSDB) and timing windows | ERC-E11; [RedHawk-SC](https://synopsys.com/implementation-and-signoff/signoff/redhawk-sc.html) | none | Code |
| E23 | Package, bump and wire inductance; chip-package co-analysis | ERC-E11; [Totem](https://www.synopsys.com/implementation-and-signoff/signoff/totem.html) | none | Code |
| E24 | Simulation-driven EM and IR: current-file formats beyond `espice-emir/1`, loads on terminal shapes, multi-feed nets, black boxes | ERC-E14; [Voltus-XFi](https://www.cadence.com/en_US/home/resources/datasheets/voltus-xfi-custom-power-integrity-solution-ds.html) | none | Code |
| E25 | Signal-net EM without simulated currents | [EM reference](https://github.com/Scouren/GPurify/blob/main/docs/src/reference/erc/electromigration.md) | none | Code |
| E26 | Device self-heating (FinFET, gate-all-around) coupled into wire EM; heating of neighbouring wires | ERC-E13; Voltus-XFi | none | Code, values not public |
| E27 | Context-aware statistical EM budgeting and failure-rate accounting | ERC-E13; [Google Research](https://research.google/pubs/optimizing-reliability-em-sign-off-for-2nm-mobile-socs/) | none | Code |
| E28 | Chip thermal map and electro-thermal co-simulation | One temperature per run; RedHawk-SC | none | Code |
| E29 | IR-aware timing and IR-driven ECO | RedHawk-SC | none | Code; outside a checker's usual scope |
| E30 | Substrate noise analysis | Totem | none | Code |
| E31 | Reader for foundry EM rule files (width, length, via and temperature tables) | Limits are deck rows and LEF tables today | none | Format and values not public |
| E32 | Stress-voiding limits on vias landing on wide metal | ERC-E12 | none | Code, values not public (no public rule) |
| E33 | Backside power network in EM, IR and ESD | [Ansys A16 certification](https://www.ansys.com/news-center/press-releases/4-23-25-ansys-tools-certified-for-tsmc-16a) | none | Code, values not public |
| E34 | DEF top-down ANTENNAPIN values; ANTENNAMODEL OXIDE2 to OXIDE4 macro-pin values; no double count of the pin layer | ERC-A14 | none | Code |
| E35 | Fix hints where the ratio moves with the diode or the router places the diode | ERC-A15 | none | Code |
| E36 | Path-based plasma-damage checks: multi-well imbalance, isolated wells, connectivity waivers, unintended diodes | [Siemens](https://resources.sw.siemens.com/en-US/technical-paper-path-based-antenna-design-rules-reduce-pid-susceptibility-in-ic-designs) | none | Code |
| E37 | SOI- and FinFET-specific plasma-damage rules; antenna across bonded wafers | No public rule set found | none | Code, values not public |
| E38 | Automatic antenna repair: layer hop, jumper, diode insertion | ERC-A15 is a hint only | none | Code |
| E39 | Own kinds or shipped rows for expressible checks: minimum protection-diode size, diode well legality, ESD device geometry, high-voltage pocket latch-up | ERC-A9, ERC-A10, ERC-C11, ERC-D6 | none | Code |
| E40 | Least-resistive-path highlight, per-layer resistance breakdown, P2P heat map, viewer-loadable ERC results | [Cadence](https://community.cadence.com/cadence_blogs_8/b/di/posts/voltus-voice-demystifying-esd-charting-your-way-through-voltus-esd-reports) | none | Code |
| E41 | Net-, device- and path-keyed waivers for ERC results | [Waivers reference](https://github.com/Scouren/GPurify/blob/main/docs/src/reference/deck/waivers.md) | none | Code |
| E42 | What-if and floorplan-stage analysis; packaged parameter sets with a setup assistant | Voltus ESD; Siemens packaged checks | none | Code |
| E43 | Hierarchical or distributed ERC with a published capacity and runtime | [Siemens](https://blogs.sw.siemens.com/calibre/2021/10/11/cloud-computing-makes-overnight-tat-attainable/) | none | Code |
| E44 | Incremental ERC | FLOW-008 | #16 | Code |
| E45 | Foundry-qualified ESD, latch-up, P2P/CD and EM decks with their limit values | [Siemens](https://resources.sw.siemens.com/en-US/white-paper-simplify-the-creation-of-customized-p2p-cd-esd-reliability-verification); [SemiWiki](https://semiwiki.com/semiconductor-manufacturers/tsmc/3101-esd-at-tsmc-ip-providers-will-need-to-use-mentor-to-check/) | none | No |

The scale reference for E43 is a vendor claim from 2021: Siemens reported a full-chip PERC run going from about 106 hours on one server to 9.5 hours on 51 servers, in the source linked at E43, and Synopsys states that PathFinder-SC handles designs above 100 million instances, in the source linked at E14. GPurify publishes no ERC capacity figure. Whether any PERC-class tool ingests UPF directly was not confirmed, so E05 rests on GPurify's own catalog note and not on a vendor source.

## PEX cannot match signoff until capacitance is context-aware and bounded

GPurify's extractor is a closed-form model on every net with an opt-in boundary-element solve for named nets, and that architecture is the gap. Its own documentation gives the size of the error: two met1 wires read **1.025 fF of coupling in closed form against 1.543 fF field-solved** ([parasitics](https://github.com/Scouren/GPurify/blob/main/docs/src/explanation/parasitics.md)), and its bench ledger against a public university suite records 66 values agreeing and 57 differing ([PEX bench ledger](https://github.com/Scouren/GPurify/blob/main/tests/xcheck/pex_bench.tsv)). Signoff extractors pair a pattern engine calibrated to a field solver with an embedded solver for critical nets ([StarRC](https://www.synopsys.com/implementation-and-signoff/signoff/starrc.html), [Siemens](https://blogs.sw.siemens.com/calibre/2024/02/12/mastering-parasitic-extraction-at-the-3-nm-process-node/)), and their reference solvers are floating random walk engines with user-set accuracy ([QuickCap NX](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/datasheets/quickcap-nx-ds.pdf), [Quantus FS](https://www.cadence.com/zh_CN/home/resources/technical-briefs/quantus-fs-tb.html)).

The open reference point is favourable to a random-walk engine. A 2026 benchmark paper reports about 20% capacitance error for OpenRCX and about 0.53% for an open random-walk solver against a commercial reference ([CapBench](https://arxiv.org/pdf/2604.11202)), and GPU random walk was measured at 20 to 59 times CPU speed as early as 2013 ([DATE 2013](https://numbda.cs.tsinghua.edu.cn/papers/date13.pdf)). GPurify's boundary-element rows, by contrast, ran at 0.53 times the speed of 32 CPU threads on a laptop GPU ([CPU and GPU](https://github.com/Scouren/GPurify/blob/main/docs/src/explanation/cpu-and-gpu.md)). **P01 to P03 are the additions that decide whether GPurify can claim extraction parity, and none has an issue.**

| Id | Feature addition | Evidence | Issue | Closable |
|---|---|---|---|---|
| P01 | Context-aware capacitance on every net: fringe coupling, shielding and multi-neighbour patterns, calibrated against a field solver | PEX-003 (partial): closed forms price each side's fringe and share it between the metal beside, under and over it. Left: two wires on different layers that do not overlap (50 to 83 % low), line ends, corners, crossings, and the second neighbour, whose coupling goes to ground | none | Code |
| P02 | Pattern pre-characterisation from the stack, generating the area, fringe and coupling tables the deck author supplies by hand today | [Cadence forum](https://community.cadence.com/cadence_technology_forums/f/custom-ic-design/35916/how-to-use-quantus-qrc-for-extraction) | none | Code |
| P03 | Floating-random-walk solver with user-set accuracy and per-net error bounds | QuickCap NX; Quantus FS | none | Code |
| P04 | Automatic engine choice: field solver for device and middle-of-line regions, patterns for metal | Siemens 3 nm blog cited above | none | Code |
| P05 | Full-chip field accuracy by tiling; lift the 1,048,576-panel cap and the quadratic cost | [PEX accuracy](https://github.com/Scouren/GPurify/blob/main/docs/src/reference/pex/accuracy.md) | none | Code |
| P06 | Validation against FastCap or FasterCap, FastHenry, an open random-walk solver and CapBench, with published error statistics | README says these are "not yet compared against this build" | none | Code |
| P07 | Machine-learned capacitance models | Academic only ([CNN-Cap](https://arxiv.org/abs/2107.06511)); commercial use unconfirmed | none | Code; optional |
| P08 | Conformal dielectrics and a per-layer dielectric beside a wire in the field solve; polarisation beyond the truncated window | PEX-003 | #11 | Code |
| P09 | Readers for text ITF and ICT stacks; use of LEF RPERSQ and CPERSQDIST | [ITF constructs](https://mantravlsi.blogspot.com/2014/06/interconnect-technology-file-itf-what-s.html) | none | Code for plain text; No for compiled or encrypted files |
| P10 | Low-k damage and micro-loading; air gaps; trapezoidal cross-sections | StarRC page; air gaps and trapezoids unverified on the vendor side | none | Code, values not public |
| P11 | Width- and spacing-dependent etch bias and sheet-resistance tables; density-dependent (CMP) thickness; via resistance by area, coverage and current | PEX-007; ITF constructs | none | Code, values not public |
| P12 | Multi-patterning colour and mask-shift effects | PEX-007 | none | Code |
| P13 | Device region: trench-contact resistance, gate resistance by contact position with internal nodes, geometry-resolved FinFET and gate-all-around capacitance; CFET | PEX-011; [Siemens](https://blogs.sw.siemens.com/calibre/2026/09/30/solving-the-extraction-challenges-of-cfet-and-backside-power/) | none | Code, values not public |
| P14 | Stress and well-proximity parameters on the device cards | PEX-017 | none | Code |
| P15 | Non-Manhattan conductors (a layer with a diagonal edge is refused today) | [Extraction how-to](https://github.com/Scouren/GPurify/blob/main/docs/src/how-to/extract-parasitics.md) | none | Code |
| P16 | Backside metal stack, nano-TSV and buried power rail | Siemens CFET blog; [arXiv](https://arxiv.org/pdf/2607.13700) | none | Code, values not public |
| P17 | 3D-IC: TSV depletion capacitance, TSV-to-TSV coupling, micro-bumps, redistribution and interposer wiring, hybrid-bond interface, inter-die coupling | PEX-015; [Peng 2017](https://e3da.csce.uark.edu/pub/doc/2017/Y.Peng-IEEE.TCPMT-2017.pdf) | none | Code |
| P18 | Fill: virtual fill, fill inside the field solve, more than 2,048 coupled floating pieces | PEX-012 | none | Code |
| P19 | Per-corner temperature; temperature-dependent capacitance | PEX-006 | none | Code |
| P20 | Per-corner layout bias (etch or width change per corner) | PEX-006 | none | Code |
| P21 | Per-corner SPEF and DSPF as physical corners (the min:typ:max triplet is an envelope and DSPF is nominal only) | [PEX output](https://github.com/Scouren/GPurify/blob/main/docs/src/reference/pex/output.md) | none | Code |
| P22 | Density corners and mask-shift corners | [Synopsys](https://www.synopsys.com/blogs/chip-design/starrc-density-corner-value-proposition.html) | none | Code |
| P23 | Sensitivity or statistical SPEF | Product status unverified | none | Code |
| P24 | Corner sets in the shipped decks ("the shipped decks state no corners") | Extraction how-to | none | Code where the PDK publishes them |
| P25 | Distributed resistance that follows the current path through bends, tees, width steps and via landing positions | PEX-001 limits | none | Code |
| P26 | Meshed resistance of wide plates and power devices; current spreading in point-to-point reports; coupling between points | PEX-016 | none | Code |
| P27 | Loop inductance with a return-path search | [Calibre xL](https://eda.sw.siemens.com/en-US/ic/calibre-design/circuit-verification/xl) | none | Code |
| P28 | Frequency-dependent R and L with skin and proximity effect, beyond the single 1 MHz point | [Siemens](https://support.sw.siemens.com/en-US/okba/KB000132689_EN_US/How-to-Extract-Parasitic-Inductance-using-Calibre-xL/index.html) | none | Code |
| P29 | S-parameter and broadband passive models; EM-aware coupling across nets and blocks | [RaptorH](https://www.ansys.com/products/semiconductors/ansys-raptorh); [Exalto](https://www.synopsys.com/implementation-and-signoff/signoff/exalto.html); [EMX](https://www.cadence.com/en_US/home/resources/datasheets/emx-planar-3d-solver-ds.html) | none | Code |
| P30 | Substrate: junction and substrate capacitance, lateral doping, contact resistance, trench isolation, more than 1,500 grid lines per axis | PEX-013 | #12 | Code, values not public |
| P31 | Substrate noise analysis and noise maps | [Cadence](https://community.cadence.com/cadence_blogs_8/b/di/posts/quantus-s-substrate-noise-analysis-sna-functionality-rf-spurs-impacting-your-performance-not-anymore) | none | Code |
| P32 | SPEF reduced-net (`*R_NET`) sections | PEX output reference | none | Code |
| P33 | Reduction: series-resistor merging, thresholds relative to a net's total capacitance, TICER or PRIMA-class and R-only reduction | PEX-008; [Calibre xACT](https://eda.sw.siemens.com/en-US/ic/calibre-design/circuit-verification/xact) | none | Code |
| P34 | Selected-net and active-net extraction; regions excluded by a marker layer | PEX-008; [StarRC Custom](https://www.synopsys.com/content/dam/synopsys/implementation&signoff/datasheets/starrc-custom-ds.pdf) | none | Code |
| P35 | Hierarchical extraction and netlisting | PEX-019 (partial): a repeated cell whose nets its surroundings leave alone is extracted and written once; placed logic gains nothing, and would gain nothing from masters by context | none (#20 is DRC only) | Code |
| P36 | Extraction of LVS-dirty or partial layouts, black boxes, must-connect joins and unlabelled nets | PEX-017; [Semiconductor Engineering](https://semiengineering.com/signoff-accurate-partial-layout-extraction-and-early-simulation) | none | Code |
| P37 | Incremental extraction | FLOW-008 | #16 | Code |
| P38 | What-if and RC-scaling debug | StarRC Custom | none | Code |
| P39 | Export of power-grid parasitics to third-party rail-analysis tools | ERC-E8 | none | Code |
| P40 | Binary multi-corner parasitic database | [Synopsys](https://news.synopsys.com/2016-01-26-Synopsys-StarRC-Raises-the-Bar-in-Parasitic-Extraction-Performance-and-Scalability) | none | Code for an open format; No for vendor formats |
| P41 | OpenAccess extracted view | [Cadence](https://www.cadence.com/zh_CN/home/resources/technical-briefs/quantus-smart-view-tb.html) | none | No: closed database |
| P42 | Multi-machine extraction | Synopsys 2016 release cited at P40 | none | Code |
| P43 | GPU random-walk extraction | DATE 2013 | none | Code |
| P44 | Foundry-qualified accuracy and foundry technology files per node and corner | [TSMC EDA Alliance](https://www.tsmc.com/english/dedicatedFoundry/oip/eda_alliance) | none | No |

One shipped-deck consequence of P13 is concrete today: the ASAP7 middle-of-line layers have no public resistance, so extraction and IR drop on that deck are refused ([shipped decks](https://github.com/Scouren/GPurify/blob/main/docs/src/reference/shipped-decks.md)). The bench ledger cited above is produced by leftover Rust harness code that the Zig build does not run, so the 66 to 57 split is recorded but not currently enforced.

## Scale: everything is flat, in memory, on one machine

GPurify flattens the layout at load, holds it in memory in one process, runs rules one at a time in deck order, and builds the whole report before writing it. The flat cap is 2^28 polygons, which the source comments put at about 20 GB ([flat count](https://github.com/Scouren/GPurify/blob/main/src/ingest/flat_count.zig)). The commercial reference points are two to three orders of magnitude beyond one machine, and every one is a vendor-published figure: Calibre on a 16/14 nm design in about 3.5 hours on 2,048 CPUs in 2017 ([DeepChip](http://www.deepchip.com/items/0577-02.html)), IC Validator on a GPU design in under nine hours on about 4,000 cores ([Synopsys](https://news.synopsys.com/2020-08-20-Synopsys-IC-Validator-Running-on-AMD-EPYC-Processor-Powered-Azure-Virtual-Machines-Verifies-AMD-Radeon-Pro-VII-GPU-Design-in-Under-Nine-Hours)), and Pegasus on a 16 nm design in 10.5 hours on 384 CPUs ([Cadence](https://community.cadence.com/cadence_blogs_8/b/breakfast-bytes/posts/pegasus-ti)). At 3 nm a Siemens and AWS note describes split decks, 500 or more remote cores and 16 GB per core ([AWS](https://aws.amazon.com/blogs/industries/accelerate-chip-design-verification-process-by-running-siemens-eda-calibre-on-aws)).

GPU use is GPurify's opening, and the measured gain is still narrow. On one laptop GPU against 32 threads, pair distances over 6.2 million pairs ran **1.95 times faster** (13.1 ms against 33 ms), while density windows were slower (190 ms against 7.4 ms) and field-solver rows ran at 0.53 times CPU speed ([CPU and GPU](https://github.com/Scouren/GPurify/blob/main/docs/src/explanation/cpu-and-gpu.md)). This research found no GPU signoff DRC, LVS or extraction product from the three vendors. The nearest are a GPU-native Calibre mask-rule checker with a vendor-claimed 35 to 37 times gain ([Siemens](https://resources.sw.siemens.com/en-US/white-paper-curvilinear-mrc-with-gpu-native-calibre/)) and an NVIDIA list of GPU-accelerated EDA tools that names neither IC Validator nor StarRC ([NVIDIA](https://blogs.nvidia.com/blog/semiconductor-industry-electronic-design-automation-blackwell-cuda-x)). An academic GPU checker reports 36 to 201 times over its CPU baselines on a handful of rule types ([DATE 2023](https://www.cse.cuhk.edu.hk/~byu/papers/C158-DATE2023-DRC-GPU.pdf)), and later work extends the approach ([PDRC](https://www.cse.cuhk.edu.hk/~byu/papers/C219-DAC2024-PDRC.pdf)).

| Id | Feature addition | Evidence | Issue | Closable |
|---|---|---|---|---|
| S01 | Hierarchical DRC | DRC-123 | #20 | Code |
| S02 | Hierarchical LVS, extraction and ERC | LVS-010; PEX-019 and ERC-I1 (both partial) for extraction and ERC | none | Code |
| S03 | Array- and repetition-aware processing | Flattened at load | none | Code |
| S04 | Per-rule choice of hierarchical, pseudo-hierarchical or flat-tiled evaluation, since tiling is invalid for some rules | [KLayout forum](https://klayout.de/forum/discussion/comment/8068) | none | Code |
| S05 | Streaming GDS reader (the file is read whole today) | GDS reader source | none | Code |
| S06 | OASIS reader; files are 5 to 20 times smaller than GDSII | [Semiconductor Digest](https://sst.semiconductor-digest.com/2020/02/oasis-vs-gds-time-to-switch/) | none | Code |
| S07 | Out-of-core, tiled processing with halos sized by rule reach; lift the 2^28 flat cap | Flat count source | none | Code |
| S08 | Rule-level and region-level parallelism on a thread pool | Rules run one at a time in deck order | none | Code |
| S09 | Multi-host distributed execution, elastic scheduling, scheduler and cloud integration | [Synopsys](https://news.synopsys.com/2019-03-18-Synopsys-Unveils-IC-Validator-NXT-to-Cut-Physical-Signoff-Cycle-by-2X); [Calibre administrator guide](https://largo.lip6.fr/fileadmin/user_upload/soc/intranet/vlsi-cad/calbr_admin_gd.pdf) | none | Code |
| S10 | Fault tolerance, checkpoint and restart | Not documented | none | Code |
| S11 | On-disk result cache and persistent incremental state | FLOW-008 | #16 (part) | Code |
| S12 | Selective runs by rule, area or cell from the command line | [CLI reference](https://github.com/Scouren/GPurify/blob/main/docs/src/reference/cli.md) | none | Code |
| S13 | Automatic early-stage rule subset; Siemens claims 14 times faster on about half the rules | [Calibre Recon fact sheet](https://resources.sw.siemens.com/en-US/fact-sheet-calibre-nmdrc-recon) | none | Code |
| S14 | Long-lived resident process for interactive checking | FLOW-005 | #13 (part) | Code |
| S15 | Streaming report output | The report is built in memory | none | Code |
| S16 | GPU candidate-pair generation (spatial join or sweep) | Pair generation is CPU-only; X-Check | none | Code |
| S17 | GPU booleans and derived layers, with derived data kept on the device | CPU-only today | none | Code |
| S18 | GPU connectivity, LVS, antenna and pattern-based extraction | CPU-only today; no GPU LVS paper was found | none | Code |
| S19 | GPU power-grid solve in place of the sequential CPU preconditioner | CPU-only today | none | Code |
| S20 | A density kernel that keeps its data on the device | 190 ms GPU against 7.4 ms CPU | none | Code |
| S21 | Multi-GPU operation; tiling or paging of the device store | Not documented | none | Code |
| S22 | Measurements on data-centre GPUs | One laptop GPU measured | none | Code |
| S23 | End-to-end benchmarks on named public designs against KLayout flat, tiled and deep modes, Magic, Netgen and OpenRCX; a larger test corpus | Fixtures total 1.3 MB | none | Code |
| S24 | Nightly CI that runs the comparison and GPU differentials | [Nightly workflow](https://github.com/Scouren/GPurify/blob/main/.github/workflows/nightly.yml) | none | Code |

"Beat proprietary" has four separate meanings and only some are provable. On open PDKs, GPurify can show identical violation sets to KLayout at lower runtime; KLayout's deep mode has been reported slower than flat on some decks, 375 seconds against 22 ([KLayout forum](https://www.klayout.de/forum/discussion/2814/drc-runs-much-slower-in-deep-mode-compared-to-default-flat-mode)), so the open baseline is beatable. On synthetic layouts of 10^8 to 10^10 shapes it can show scaling. On turnaround it can show sub-second incremental rechecks. At a real advanced node it can show nothing in public, because the decks are closed. The order that unlocks the most rows is S01 and S05 to S07 first, then S08 and S09, then S16 and S17, then S10 and S11, then S13 and S12, then S02, then P03, then S23.

## Flow and ecosystem: results cannot be opened, decks cannot be imported, nothing is packaged

A signoff tool is used through a viewer, a flow manager and a foundry deck, and GPurify connects to none of them yet. It writes text and JSON with one point per violation, reads only its own deck language, does not read OASIS, and has no command-line help or pre-built binary. Commercial results open in viewers that cross-probe to layout ([Calibre RVE](https://www.siemens.com/en-us/products/ic/calibre-design/interfaces/rve/)), and the open equivalent is KLayout's marker browser reading its report database format ([KLayout RDB](https://www.klayout.de/rdb_format.html)). **A report-database writer and an OASIS reader are the two cheapest additions with the largest adoption effect, and neither has an issue.**

| Id | Feature addition | Evidence | Issue | Closable |
|---|---|---|---|---|
| F01 | OASIS read and write | [Electronic Design](https://www.electronicdesign.com/technologies/eda/article/21796281/its-time-to-change-to-the-oasis-data-format) | none | Code |
| F02 | KLayout report-database and Calibre ASCII results writers with marker geometry (edge pairs, polygons) instead of one point | [Marker Browser](https://klayout.de/doc/manual/marker_browser.html) | none | Code |
| F03 | GDS layer-map import | CLI reference | none | Code |
| F04 | UPF and CPF input | ERC-F14 | none | Code |
| F05 | 3Dblox input for multi-die assemblies | [Siemens](https://blogs.sw.siemens.com/calibre/?p=2614) | none | Code |
| F06 | SDF output; CCS and ECSM Liberty; minimum pulse width, recovery and removal | [Characterisation how-to](https://github.com/Scouren/GPurify/blob/main/docs/src/how-to/characterise-a-library.md) | none | Code |
| F07 | OpenAccess, Milkyway and NDM databases | [Si2](https://si2.org/?p=6354) | none | No: closed; stream-out is the route |
| F08 | Mask-data formats such as MEBES | Not examined in depth | none | Code; low priority |
| F09 | Translators from KLayout DRC and LVS scripts and Magic technology files | [X-FAB study](https://ifte.de/mitarbeiter/lienig/ISPD24_Krinke_pp137_142.pdf) | none | Code; legally clean |
| F10 | SVRF, PVL and PXL front end for unencrypted decks a user is licensed to hold | [Synopsys cal2pxl](https://www.synopsys.com/implementation-and-signoff/resources/videos/cal2pxl-utility.html); [open SVRF parser](https://github.com/shipherd/SVRFParser) | none | Code, after legal review; encrypted decks No |
| F11 | Deck quality tooling: test-pattern generation per rule, a versioned compatibility promise for the deck language, deck encryption | Not documented | none | Code |
| F12 | In-design DRC: shared-deck library, editor integration | FLOW-005; [iPegasus](https://www.cadence.com/en_US/home/tools/digital-design-and-signoff/silicon-signoff/ipegasus-for-virtuoso-studio.html) | #13 | Code |
| F13 | KLayout macro or plug-in | Not present | none | Code |
| F14 | LibreLane step, OpenROAD-flow-scripts hook, shuttle precheck integration (wafer.space, Tiny Tapeout, IHP) | [LibreLane](https://librelane.readthedocs.io/en/latest/reference/step_config_vars.html); [IHP precheck](https://ihp-open-pdk-docs.readthedocs.io/en/latest/verification/drc/01_precheck_drc.html) | none | Code |
| F15 | Signoff DRC inside place and route, with automatic repair through a router | Synopsys 2019 release cited at S09 | none | Code |
| F16 | Scripting interface (Tcl or Python), language bindings, a stability promise | Not present | none | Code |
| F17 | `--help` and conventional option syntax; pre-built binaries and packages; Windows; tagged releases on a stable compiler; release notes | [Install how-to](https://github.com/Scouren/GPurify/blob/main/docs/src/how-to/install.md) | none | Code |
| F18 | Waiver management: text and history, pattern-based waivers with a tolerance, waivers kept outside the deck, IP waiver exchange | [Auto-Waivers](https://eda.sw.siemens.com/en-US/ic/calibre-design/physical-verification/auto-waivers); [Siemens](https://resources.sw.siemens.com/en-US/white-paper-dynamic-waiver-methodology-with-calibre-pattern-matching) | none | Code |
| F19 | Heat maps of violation density | Explorer DRC, in the Synopsys 2019 release | none | Code |
| F20 | Clustering by shape, context, cell and root cause; clusters in JSON; shared triage state | FLOW-010; [Vision AI](https://eda.sw.siemens.com/en-US/ic/calibre-design/interfaces/vision-ai) | none | Code |
| F21 | Intermediate-layer dump for deck debugging | Not documented | none | Code |
| F22 | Fill: timing-aware, staggered and multi-size shapes, cover_density, density_balance and density_cmp targets, multi-patterning-aware and ECO fill, OpenROAD differential | FLOW-007; [SmartFill](https://eda.sw.siemens.com/en-US/ic/calibre-design/design-for-manufacturing/yield-enhancer-smartfill) | #15 (not the multi-patterning or ECO forms) | Code |
| F23 | Incremental recheck for ERC, LVS and PEX, net_spacing, changed-nets-only scope, stages, waivers and custom rules, with a command and persistent state | FLOW-008 | #16 | Code |
| F24 | Enhancement: new power straps and via arrays, wire spreading, timing-aware choices | FLOW-009; [DesignEnhancer](https://www.siemens.com/en-us/products/ic/calibre-design/design-for-manufacturing/designenhancer/) | #17 | Code |
| F25 | Filler and decap insertion; chip finishing (seal ring, frame) | Not present | none | Code |
| F26 | SoC integration: a macro's own GDS checked against its LEF abstract | FLOW-003 | none | Code |
| F27 | Inter-die DRC beyond bump alignment; 3D thermal and stress checks | [Siemens](https://blogs.sw.siemens.com/calibre/2026/05/14/the-calibre-3d-ic-solution-mastering-the-complexities-of-advanced-3d-ic-chip-design/) | none | Code |
| F28 | Foundry-ledger harness wired back into the Zig build; ledgers closed against the PDKs' own KLayout and Magic decks | [Harness source](https://github.com/Scouren/GPurify/blob/main/tests/foundry/main.rs) | none | Code |
| F29 | Differentials against Netgen, FastCap, FastHenry, OpenROAD and Yosys | README | none | Code |
| F30 | Shipped-deck coverage: sky130 SRAM, copper back end, high-voltage and seal rules; gf180 stack options beyond one, LDMOS, OTP, eFuse, SRAM; IHP seal-ring, pad and TSV rules; ASAP7 track, alignment and colour rules; corners, temperature, fill and substrate lines in every deck | Shipped decks reference | none | Code |
| F31 | Self-published ISO 26262 tool-qualification kit: confidence-level argument, validation suite, known-defect list | [Siemens](https://blogs.sw.siemens.com/verificationhorizons/2022/04/13/clearing-the-fog-of-iso-26262-tool-qualification/) | none | Code and documents; a third-party certificate is not code |
| F32 | Importer for a licensed tool's results, so a user can difference a private signoff run against GPurify's (this report's inference from the notes' "user-run private qualification") | `gpurify compare` covers extraction netlists only ([PEX output](https://github.com/Scouren/GPurify/blob/main/docs/src/reference/pex/output.md)) | none | Code |
| F33 | A silicon tape-out reference and independent validation | None found | none | No |

The validation debt behind F28 to F30 is measurable. The ledgers against the PDKs' own KLayout decks record 191 rules agreeing, 2 differing, 30 only in GPurify and 58 only in the reference for ASAP7; 197 agreeing, 51 differing and 430 `ours_missing` for gf180mcu; 326, 9 and 383 for IHP; and 107, 2 and 55 for sky130, with 169 `theirs_missing` ([asap7](https://github.com/Scouren/GPurify/blob/main/tests/xcheck/asap7.tsv), [gf180mcu](https://github.com/Scouren/GPurify/blob/main/tests/xcheck/gf180mcu.tsv), [ihp](https://github.com/Scouren/GPurify/blob/main/tests/xcheck/ihp_sg13g2.tsv), [sky130](https://github.com/Scouren/GPurify/blob/main/tests/xcheck/sky130.tsv)). The direction of `ours_missing` is not defined in the ledger header and should be confirmed before any coverage percentage is quoted. Only three cross-tool comparisons run in the current build: KLayout on nine ASAP7 cells, Magic on one sky130 differential pair, and ngspice for Liberty delays ([README](https://github.com/Scouren/GPurify/blob/main/README.md)).

## Three classes of gap that no code can close

Foundry certification, closed decks and unpublished data sit outside the reach of an implementation plan, and the plan should list them as declared-open items with a named substitute. Certification is granted per foundry, node, PDK version and tool, and the public record is a list of names, not criteria. TSMC's alliance page lists the qualified tools by category ([TSMC](https://www.tsmc.com/english/dedicatedFoundry/oip/eda_alliance)); Siemens announces Calibre for N3C, N2P and A16 ([Siemens](https://news.siemens.com/es-es/siemens-tsmc-oip-2025)) and for Intel 14A and 18A-P ([Siemens](https://news.siemens.com/en-us/siemens-intel-dac-2026)); Synopsys announces IC Validator for A16 and N2P ([Synopsys](https://news.synopsys.com/2025-04-23-Synopsys-and-TSMC-Usher-In-Angstrom-Scale-Designs-with-Certified-EDA-Flows-on-Advanced-TSMC-A16-and-N2P-Processes)); Cadence announces its certified flows for N2 ([Business Wire](https://www.businesswire.com/news/home/20230927623068/en)). This research found no open-source tool on any such list, and the thresholds a tool must meet were not found in public.

| Gap | Why code cannot close it | Reachable substitute |
|---|---|---|
| Foundry certification per node and PDK version | Criteria and test suites sit behind foundry customer portals; granted by the foundry | Parity ledgers against open-PDK reference decks (F28), shuttle precheck adoption (F14) |
| Foundry decks in SVRF, PVL and PXL | Delivered under NDA and often encrypted; the KLayout maintainer calls importing them "an IP issue" ([KLayout forum](https://www.klayout.de/forum/discussion/comment/4126)); the ASAP7 Calibre decks are encrypted and academic-only ([ASU](https://asap.asu.edu/download/)) | Translators for open decks (F09); a front end for unencrypted decks the user is licensed to hold (F10) |
| Compiled or encrypted technology files (nxtgrd, qrcTechFile) | Vendor formats produced by vendor characterisers | Own stack format, text ITF and ICT readers (P09), own pattern characteriser (P02) |
| Unpublished rule definitions | EUV and gate-all-around rules (D44, D45); PARALLELSAMEMASK, stitch bans, TRIMMETAL rules (D37 to D39); semi-series MOS (L20); GF180 MSLOT.4b and MSLOT.6 (D29); maximum wire spacing and bent-feature length (D18, D09); stress-voiding via limits (E32) | Build the mechanism, mark the row "definition supplied by the user", keep it fail-closed |
| Unpublished calibration data | Lithography, resist and CMP models (D48); ESD, latch-up and EM limits (E45); substrate doping (P30); middle-of-line resistance (P13); aging models (E11) | Deck fields a licensed user fills in; published correlation against open reference solvers (P06) |
| Closed design databases and viewers | OpenAccess requires coalition membership ([Si2](https://si2.org/?p=6354)); vendor parasitic and results databases are proprietary | GDS, OASIS, LEF/DEF and open result formats (F01, F02) |
| Commercial support, a third-party safety certificate, a tape-out record | These are organisational facts | A self-published qualification kit (F31); user-run private comparison (F32) |

The substitutes are credible because open decks already carry real rule content: a 2024 study expressed 74% of more than 1,000 rules of a commercial 180 nm process in KLayout ([ISPD 2024](https://ifte.de/mitarbeiter/lienig/ISPD24_Krinke_pp137_142.pdf)), and open-PDK shuttles accept open-tool prechecks ([IHP](https://ihp-open-pdk-docs.readthedocs.io/en/latest/verification/drc/01_precheck_drc.html)). The Efabless shutdown in early 2025 removed one such channel ([Tiny Tapeout](https://tinytapeout.com/news/efabless-shutsdown/)), and wafer.space is a current one ([Crowd Supply](https://www.crowdsupply.com/wafer-space/gf180mcu-run-1/updates/were-live)).

## What the evidence supports and what it does not

The inventory above is complete against the notes, but the notes have four limits that an implementation plan must carry. First, **no vendor page was read in full**. The research environment could not open Siemens, Synopsys, Cadence, TSMC or KLayout hosts, so every vendor-side statement comes from search-result summaries, quoted wording is as relayed, and the shared search budget ran out, with LVS receiving only nine searches. The LVS evidence is the strongest because it rests on public rule files, runsets and reports that were read in full.

Second, nearly every vendor number is marketing. No independent benchmark of any commercial tool was found, and every speed-up is relative to the vendor's own older product or a reduced rule set. Third, several things were not sourced at all: operation counts of SVRF, PXL and PVL; EUV and gate-all-around rule definitions; Calibre's lithography checker; certification thresholds; 3 nm and 2 nm runtimes with core counts; OASIS input on the vendor side; AI features in Synopsys and Cadence physical verification; UPF ingestion by PERC tools; the keyword references of ITF and ICT; licence prices; and whether any commercial DRC, LVS or extraction engine uses GPUs.

Fourth, the GPurify side is an audit of the tree at one commit, not a test. Nothing was built or run, so rows marked `implemented` were not executed. The legend for the catalog's oracle codes is not in the tree; `ARCHITECTURE.md`, `TESTING.md` and `docs/testing-plan.md`, which the contributor guide cites, do not exist at that commit; and the "X2 report" said to hold the designs for hierarchy and net selection is absent. The foundry-ledger harness is leftover Rust that the build does not compile, so the ledgers and the PEX bench are unenforced. Two documentation statements contradict the code: the report reference says JSON has no summary while the JSON writer emits one, and the ASAP7 deck says it has no direction rules while using directional edges.

## Conclusion

The plan should be organised around shared engines, not around catalog rows, because six engines account for most of the 241 additions. A hierarchy and tiling layer serves DRC, LVS, extraction and ERC at once (S01 to S09, L22, P35, E43). One expression language serves DRC equations, LVS device properties and ERC rules (D50, D55, L11, E01). A results database with marker geometry plus OASIS serves every viewer, waiver and triage row. A calibrated pattern engine with a random-walk reference serves extraction accuracy. A multi-feed grid solver and a topology matcher serve the ERC rows. A re-wired validation harness serves every claim the project makes. The tracker's current shape, one issue per catalog row, hides this: closing all 20 issues would still leave LVS, extraction and ERC flat, device properties unprogrammable, capacitance closed-form and results unreadable by any viewer.

"No gap at all" needs a definition the plan can meet. Nine of the additions cannot be closed by code, four more can be closed only in part, and 23 depend on definitions or values that are not public. The honest target is that every code-closable addition is built and proven against an independent oracle, every addition with unpublished values ships as a fail-closed mechanism the user can fill in, and every non-closable item sits in a declared-open register with its substitute. The first work item should be the validation harness and not a feature, because until the ledgers run in the build the project cannot tell which of its 164 implemented rows are true.
