# Proprietary parasitic-extraction (PEX) tool features versus GPurify (state as of December 2026)

Research-conditions note (read before using any number below). Vendor sites (synopsys.com, cadence.com, eda.sw.siemens.com) could not be opened from this session (hosts outside the session's network allow-list), so every vendor finding below comes from web-search result summaries of the linked page, not from a full read of the page. Quoted phrases are as the search tool returned them. The shared web-search budget ran out before six planned queries ran (Empyrean RCExplorer, StarRC resistance-extraction blog, Quantus ICT keywords, Calibre xCalibrate, full-chip power-grid extraction, SPEF sensitivity/statistical extraction); those topics are listed under Gaps, not filled from memory. GPurify status marks are based on local files read on 2026-12-10: `tests/check-catalog.tsv` (17 rows with domain `pex`, PEX-001 to PEX-017), `docs/src/reference/pex/*.md`, `docs/src/explanation/parasitics.md`, `docs/src/how-to/extract-parasitics.md`, `docs/src/explanation/cpu-and-gpu.md`, `docs/src/reference/shipped-decks.md`. Status vocabulary: has / partial / missing / unknown.

## Extraction methods and accuracy: pattern/rule-based 2.5D versus 3D field solvers, calibration against a reference solver, accuracy targets and foundry qualification criteria

### Takeaway
Every commercial sign-off extractor is a hybrid: a fast rule/pattern-based engine for back-end wiring at full-chip scale, plus an embedded 3D field solver (random-walk in QuickCap NX, Quantus FS and Silicon Frontline F3D; deterministic grid/mesh in Calibre xACT 3D; Rapid3D inside StarRC) for device/MOL regions and critical nets, all qualified against a foundry "golden" reference solver whose numeric acceptance thresholds are not public. GPurify has a deterministic boundary-element field solve for named nets and a netlist-comparison/qualification command, but its every-net engine is closed-form parallel-plate with no shielding and no calibrated pattern library, and it has no random-walk solver with per-net error bounds.

### Cited Findings

#### Synopsys StarRC, Rapid3D, QuickCap NX
- Synopsys markets StarRC as the "Gold standard parasitic extraction solution for digital and custom design", with a "unified Rapid3D fast field solver for critical net, IP and custom circuit extraction" (vendor marketing, page undated, retrieved 2026-12) — [Synopsys StarRC page](https://www.synopsys.com/implementation-and-signoff/signoff/starrc.html)
- The StarRC datasheet says the embedded Rapid3D field solver serves circuits that need higher accuracy, and that StarRC uses "QuickCap NX's field solver technology for 3D modeling of layout-dependent middle-end-of-line (MEOL) parasitic effects" (vendor datasheet, undated) — [StarRC datasheet](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/datasheets/starrc-ds.pdf)
- A June 2010 Synopsys white paper says Rapid3D "tightly correlates with Synopsys' Raphael, the reference field solver used by the major foundries"; no percentage is given (vendor claim, 2010) — [Synopsys Rapid3D white paper](https://www.synopsys.com/implementation-and-signoff/resources/whitepapers/starrc-custom-rapid3d.html)
- Rapid3D replaced Raphael NXT in 2010 and has roots in it (trade press, 2010) — [EE Journal, 2010-07-13](https://www.eejournal.com/article/20100713-extraction/)
- QuickCap NX is positioned as "the golden extraction reference tool based on high accuracy 3D Field Solver" for 14 nm FinFET and beyond; its datasheet calls it "the gold standard 3D Field Solver solution for advanced process technologies down to 3nm" (vendor marketing, undated) — [QuickCap NX page](https://www.synopsys.com/implementation-and-signoff/signoff/quickcap-nx.html); [QuickCap NX datasheet](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/datasheets/quickcap-nx-ds.pdf)
- QuickCap NX uses a random-walk algorithm for self, coupling and distributed capacitance of test structures and critical nets, with "dial-in accuracy and error-bounds reporting on each net" (vendor datasheet, undated) — [QuickCap NX datasheet](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/datasheets/quickcap-nx-ds.pdf)
- Foundry validation of QuickCap NX against silicon: a UMC qualification used ring oscillators and critical nets on real designs; random-walk solutions converge within a user-defined accuracy (trade press reporting vendor statements, 2010) — [EE Journal, 2010-06-15](https://www.eejournal.com/article/20100615-06/)
- QuickCap NX was certified to support TSMC's iRCX format for 65 nm and 40 nm processes (press release title, about 2009) — [AZoNano](https://www.azonano.com/news.aspx?newsID=11984)

#### Cadence Quantus and Quantus Field Solver (FS)
- Quantus FS is a built-in 3D capacitance random-walk field solver shipped with the Quantus Extraction Solution; Cadence says it "can handle any capacity" with "linear scalability to 1000s of CPUs", a smaller netlist and lower memory (vendor technical brief, undated) — [Quantus FS technical brief](https://www.cadence.com/zh_CN/home/resources/technical-briefs/quantus-fs-tb.html)
- Cadence says Quantus FS "has been certified and qualified at multiple foundries and provides better accuracy versus foundry golden", and is "foundry certified down to 2nm and for latest versions of 2nm at TSMC" (vendor claim, undated; no error figures given) — [Quantus FS technical brief](https://www.cadence.com/zh_CN/home/resources/technical-briefs/quantus-fs-tb.html)
- Quantus FS target uses: standard-cell and SRAM characterisation, AMS and interface IP (PLL, PHY), other memories, automotive sensors (vendor brief) — [Quantus FS technical brief](https://www.cadence.com/zh_CN/home/resources/technical-briefs/quantus-fs-tb.html)
- The 2017 design goal of Quantus FS was field-solver accuracy at runtimes of the same order of magnitude as 2.5D extraction (vendor blog, 2017) — [Cadence Breakfast Bytes, 2017](https://community.cadence.com/cadence_blogs_8/b/breakfast-bytes/posts/3d-field-solver)

#### Siemens Calibre xRC, xACT, xACT 3D
- Calibre xACT contains "a hybrid-engine parasitic resistance and capacitance extractor": a fast rule-based engine for BEOL and "a mesh-based 3D field-solver" that "calculates the parasitic capacitances in the front-end-of-line (FEOL) and middle-of-line (MOL)"; an "xACT 3D Select" mode runs the field solver on critical nets only (vendor blog, 2024-02-12) — [Siemens Calibre blog](https://blogs.sw.siemens.com/calibre/2024/02/12/mastering-parasitic-extraction-at-the-3-nm-process-node/)
- xACT's "built-in heuristics automatically select the appropriate extraction engine and technique" for BEOL and MOL geometries (vendor material, undated; quote from a search summary of Siemens Calibre pages, exact page not confirmed) — [Calibre xACT page](https://eda.sw.siemens.com/en-US/ic/calibre-design/circuit-verification/xact); [Siemens Calibre blog](https://blogs.sw.siemens.com/calibre/?p=3709)
- xACT 3D is a deterministic field solver; Siemens contrasts it with statistical (random-walk) solvers: it "ensures accuracy in analog circuits by eliminating uncertainties from capacitive coupling effects, unlike statistical field solvers" (vendor marketing, undated) — [Calibre xACT 3D page](https://eda.sw.siemens.com/en-US/ic/calibre-design/circuit-verification/xact-3d)
- The xACT 3D fact sheet says it uses "proprietary grid-based field solver technology to deliver accuracy comparable to traditional finite element and boundary element method solvers but with performance an order of magnitude faster" in single-CPU comparisons, and markets "attofarad accuracy" without an error-bound figure (vendor fact sheet, undated) — [Calibre xACT 3D fact sheet](https://resources.sw.siemens.com/en-US/fact-sheet-calibre-xact-3d)
- Siemens positions xRC for legacy nodes and xACT for advanced nodes; xACT 3D is an add-on for capacitance accuracy (vendor blog, 2026-02-17) — [Siemens Calibre blog](https://blogs.sw.siemens.com/calibre/2026/02/17/how-to-use-calibre-parasitic-extraction-tools-step-by-step-guide/)
- Siemens: "Correlating rule-based PEX results against a field solver extraction provides reference numbers they can trust, as long as they set up the runs properly to ensure an 'apples to apples' comparison" (vendor blog) — [Siemens Calibre blog](https://blogs.sw.siemens.com/calibre/?p=2799)

#### Silicon Frontline F3D / R3D (now Synopsys)
- F3D is a rigorous field solver using a stochastic random-walk method for 3D capacitance and distributed RC of large structures (image-sensor pixels, precision analog); the paper cites detecting capacitance mismatch "down to 0.01% or better" (vendor-authored paper, hosted by Synopsys) — [F3D paper](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/electrical-layout-verification-documents/f3d-paper.pdf)
- F3D "Guaranteed Accuracy": users set the accuracy net by net, per block or by regular expression (vendor press release, 2009 to 2011; which of the two linked releases carries the wording was not confirmed) — [AZoNano](https://www.azonano.com/news.aspx?newsID=12466); [EE Journal industry news](https://eejournal.com/industry_news/20110527-02)
- UMC validated F3D for its 40 nm and 65 nm processes; a 2009 release partitioned designs into blocks of up to 4 million transistors and claimed up to 10x over the previous version (vendor press releases, 2009 to 2011; the claims come from a set of releases and the exact release per claim was not confirmed) — [EE Journal industry news, 2009-11-12](https://www.eejournal.com/industry_news/20091112-02/); [Digital Engineering archive](https://digitalengineering247.com/article/silicon-frontline-technology-improves-performance-and-capacity-f3d-and-r3d)
- Silicon Frontline's H3D (2011) was pitched as hierarchical extraction with hierarchical netlisting and field-solver accuracy (vendor press release, 2011) — [EE Journal industry news, 2011-05-19](https://eejournal.com/industry_news/20110519-04)
- Synopsys acquired Silicon Frontline Technology in May 2023; its products are now Synopsys PrimeESD and Power Device WorkBench — [Synopsys blog](https://origin-www.synopsys.com/blogs/chip-design/silicon-frontline-technology-acquisition.html); [Synopsys electrical layout verification page](https://synopsys.com/implementation-and-signoff/signoff/electrical-layout-verification.html)

#### Accuracy criteria and how accuracy is measured
- No foundry publishes its numeric acceptance thresholds (total-capacitance %, coupling-capacitance %, resistance %): the search found only vendor statements of being "fully certified by all major foundries" (StarRC) and "better accuracy versus foundry golden" (Quantus FS) — [StarRC datasheet](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/datasheets/starrc-ds.pdf); [Quantus FS technical brief](https://www.cadence.com/zh_CN/home/resources/technical-briefs/quantus-fs-tb.html)
- A patented accuracy-measurement method compares extracted static (ground) and coupling capacitance against known reference values, computes an error for each and applies weight factors: evidence that qualification splits error into total and coupling terms — [US6449754](https://patents.google.com/patent/US6449754)
- Published accuracy of an academic reference-grade solver: RWCap's total-capacitance error against the commercial finite-element solver Raphael was about 0.53% on ASAP7 structures (CapBench, arXiv 2026) — [CapBench, arXiv 2604.11202](https://arxiv.org/pdf/2604.11202)
- Published accuracy of ML pattern models: CNN-Cap (ICCAD 2021) reported total-capacitance error under 1.3% on 2-D patterns, over 99.5% of coupling capacitances within 10%, and 4693x the speed of a 2-D field solver on a GPU server — [CNN-Cap, arXiv 2107.06511](https://arxiv.org/abs/2107.06511)
- NAS-Cap (2024) reports that CNN-Cap's 3-D accuracy "is not good enough, especially on coupling capacitances" — [NAS-Cap, arXiv 2408.13195](https://arxiv.org/html/2408.13195v1)
- A Georgia Tech and Samsung ICCAD 2025 paper describes ML standard-cell parasitic extraction and mentions integrating 2.5-D techniques into a commercial tool; no shipped commercial ML extractor was confirmed — [Tsai et al., ICCAD 2025](https://gtcad.gatech.edu/www/papers/Tsai-ICCAD25.pdf)

#### Capability catalogue versus GPurify (methods and accuracy)

| # | Proprietary capability | Tools (source above) | GPurify | Basis in GPurify |
|---|---|---|---|---|
| M1 | Every-net 2.5D rule/pattern engine calibrated to a field solver (shielding, fringe, multi-neighbour context) | StarRC, Quantus, xRC/xACT | partial: every net is closed form (area + fringe to substrate, parallel-plate side and overlap coupling), no shielding, no fringe between sidewalls, no pre-characterised pattern tables | PEX-002, PEX-003; `docs/src/explanation/parasitics.md` ("counts no shielding", lateral coupling "reads low": 1.025 fF closed form vs 1.543 fF field) |
| M2 | Embedded 3D field solver for named critical nets inside the production flow | Rapid3D, Quantus FS, xACT 3D Select | has: `--quasistatic <net>` boundary-element solve (FastCap-style), up to 1,048,576 panels; coupling to un-named nets stays closed form | PEX-005; `docs/src/reference/pex/accuracy.md` |
| M3 | Deterministic (repeatable) field solver | xACT 3D | has: deterministic BEM, byte-identical output for the same inputs | PEX-005; `docs/src/reference/pex/README.md` |
| M4 | Random-walk solver with user-set accuracy and per-net error bounds | QuickCap NX, Quantus FS, F3D | missing: no floating-random-walk engine and no statistical error bound; BEM cost grows with the square of the panel count | PEX-005 (accuracy.md "Status and limits") |
| M5 | Automatic engine selection: field solver for FEOL/MOL, rules for BEOL | xACT, StarRC (QuickCap technology for MEOL) | missing: shapes at height 0 are junctions kept out of the field; device-region capacitance is a deck-supplied per-width constant | PEX-003, PEX-011 |
| M6 | Qualification compare of two extractions (total C, coupling C, R, delay statistics) | Silvaco PEX Certify (named as the model in GPurify's own `output.md`; not researched here), vendor correlation flows | has: `gpurify compare` with tolerance spec, worst/mean/RMS, Elmore delay | PEX-009; `docs/src/reference/pex/output.md` |
| M7 | Silicon-validated, foundry-qualified accuracy | all sign-off tools | missing: validated only against published closed forms (cube capacitance 0.014% at 32 panels a side, Grover inductance within 5%); a differential against FastCap/FastHenry is "not part of this release's checks" | PEX-005 (accuracy.md) |
| M8 | Full-chip field-solver accuracy by tiling/partitioning | F3D, Quantus FS | missing: field solve is for named nets in a window | PEX-005 |
| M9 | ML-accelerated capacitance models | academic (CNN-Cap, NAS-Cap, DeepRWCap); commercial status unconfirmed | missing | no pex catalog row |

### Inferences
- The commercial accuracy story rests on three layers GPurify lacks: (1) a foundry-characterised process description, (2) a pattern library pre-characterised from it by a field solver, and (3) a named reference solver with published error bounds. GPurify's layer (2) equivalent is deck-supplied `area_cap`/`fringe_cap` coefficients plus parallel-plate coupling, which its own docs call a lower bound for lateral coupling.
- GPurify's deterministic BEM puts it on the xACT 3D side of the deterministic-versus-statistical split. To "match or beat" QuickCap NX or Quantus FS on capacity it would need a floating-random-walk engine: FRW is embarrassingly parallel across walks and nets, which is why Cadence can claim linear scaling to thousands of CPUs and why academic GPU FRW exists (see the open-source section).
- Because foundry thresholds are private, an open tool can only demonstrate accuracy against open reference solvers (RWCap, FasterCap) and published benchmarks such as CapBench; GPurify's `compare` command (PEX-009) already provides the reporting side of such a qualification.

### Gaps
- Numeric foundry qualification criteria (for example "total capacitance within x%, coupling within y%, 3-sigma") were not found in any public source; they appear to be under NDA. Any figure quoted from memory would be unsourced.
- No published Rapid3D-versus-QuickCap, StarRC-versus-QuickCap, Quantus-versus-Quantus FS or xACT-versus-xACT 3D correlation percentages were found.
- How each vendor pre-characterises its pattern library (StarRC's nxtgrd generation, Quantus Techgen, Calibre xCalibrate) could only be partly sourced (see next section); the xCalibrate search returned nothing relevant and the retry hit the search cap.
- A source for the often-quoted Rapid3D "20x" speed claim in StarRC Custom material was mentioned in a search summary but not tied to a page; treat as unverified.
- Whether any commercial extractor ships an ML capacitance model in production (as of 2026) is unconfirmed.
- Silvaco's extraction and qualification tools (GPurify's `output.md` names Silvaco PEX Certify as the model for `gpurify compare`) were not researched; no vendor source was retrieved for them.

## Technology modeling: interconnect technology file formats and the process effects modeled

### Takeaway
Commercial extractors consume foundry-supplied (often encrypted) technology descriptions (Synopsys ITF compiled to nxtgrd, Cadence ICT compiled by Techgen into a qrcTechFile, Calibre SVRF rule decks built with xCalibrate) that encode litho/etch bias, CMP and density-dependent thickness, low-k damage, multi-patterning colour effects, FinFET/GAA middle-of-line 3D structures, backside metal and 3D-IC stacks. GPurify's stack is a handful of per-layer numbers in its own deck (`pex` rows) with temperature coefficients; almost every layout-dependent process effect is explicitly listed as "not modelled" in its catalog, and it reads none of the proprietary formats.

### Cited Findings

#### Technology file formats and pre-characterisation
- An ITF file describes the process cross-section plus connectivity with conductor, dielectric and via statements; documented options include conformal dielectrics, width- and spacing-based etch (`ETCH_VS_WIDTH_AND_SPACING`), width-dependent sheet resistance (`RPSQ_VS_SI_WIDTH`) and temperature derating (`CRT1`, `CRT2`) (third-party blog, 2014; old and incomplete) — [mantravlsi blog, 2014](https://mantravlsi.blogspot.com/2014/06/interconnect-technology-file-itf-what-s.html)
- StarRC's 10 nm and 7 nm solutions "are fully color-aware and include updated Interconnect Technology Format (ITF) constructs to support all etch effects associated with a range of foundry multi-patterning lithography strategies" (vendor datasheet, undated) — [StarRC datasheet](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/datasheets/starrc-ds.pdf)
- Cadence: foundries usually supply the qrcTechFile; users can build one from an ICT file (layer thicknesses and dielectrics) with Techgen, which generates the models — [Cadence community forum](https://community.cadence.com/cadence_technology_forums/f/custom-ic-design/35916/how-to-use-quantus-qrc-for-extraction)
- One user reported a Techgen run to build a qrcTechFile from a foundry ICT file that ran 48 hours without finishing (forum anecdote, shows the cost of pattern pre-characterisation) — [Cadence community forum](https://community.cadence.com/cadence_technology_forums/f/rf-design/25013/cadence-qrc-extraction-techfile-generation)
- Techgen output is one technology directory per corner; a `corner.defs` file points Quantus at them (university documentation) — [docs-ee Quantus/QRC usage](https://docs-ee.readthedocs.io/en/latest/cad/cadence/qrc/usage.html)
- The Quantus flow sequence is: create the qrcTechFile with Techgen, run LVS, extract with Quantus, generate netlists or views (vendor training blog) — [Cadence training blog](https://community.cadence.com/cadence_blogs_8/b/cic/posts/from-layout-to-silicon-mastering-parasitic-extraction-with-the-quantus-training)
- Calibre xACT 3D "runs on standard Calibre SVRF rule files" (vendor page) — [Calibre xACT 3D page](https://eda.sw.siemens.com/en-US/ic/calibre-design/circuit-verification/xact-3d)
- Ansys RaptorH "can read encrypted technology files" and is "supported by all major silicon foundries" (vendor page) — [Ansys RaptorH page](https://www.ansys.com/products/semiconductors/ansys-raptorh)

#### Process effects
- StarRC process modeling includes "litho-aware extraction and chemical mechanical polishing (CMP)-based thickness variation extraction, as well as modeling of micro-loading effects and low K dielectric damage" (vendor datasheet, undated) — [StarRC datasheet](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/datasheets/starrc-ds.pdf)
- StarRC density corners: "at advanced technology nodes, density plays a significant role in determining thickness variation due to CMP effects"; the foundry provides the numerical range of density corners and the designer plugs it into StarRC (vendor blog) — [Synopsys StarRC density corner blog](https://www.synopsys.com/blogs/chip-design/starrc-density-corner-value-proposition.html)
- StarRC "supports accurate parasitic extraction for 3D devices such as GAA, FinFET, and accounts for multi-patterning" (vendor page) — [Synopsys StarRC page](https://www.synopsys.com/implementation-and-signoff/signoff/starrc.html)
- Calibre xACT supports "finFETs, multi-patterning and non-Manhattan routing" (vendor material, undated; exact Siemens page not confirmed) — [Calibre xACT page](https://eda.sw.siemens.com/en-US/ic/calibre-design/circuit-verification/xact); [Siemens Calibre blog](https://blogs.sw.siemens.com/calibre/?p=3709)
- Siemens: "complex parasitic capacitance interactions at the finFET and GAAFET device level require the highest level of extraction accuracy", hence the field solver for FEOL/MOL; "interconnect and dielectric geometry variations can significantly influence parasitic capacitances and resistances" (vendor blog, 2024-02-12) — [Siemens Calibre blog](https://blogs.sw.siemens.com/calibre/2024/02/12/mastering-parasitic-extraction-at-the-3-nm-process-node/)
- FinFET device-region capacitance in patents: poly-to-metal-contact capacitance is a separate term from poly-to-fin capacitance, with gate-to-contact spacing as the key parameter and lookup tables built from those spacings — [US8826213](https://patents.google.com/patent/US8826213)
- Cadence's 2023 TSMC N2 certification states that Quantus FS offers "process modeling of comprehensive geometries and parasitic effects at N2" (vendor press release, 2023-09-27) — [Cadence press release via Business Wire](https://www.businesswire.com/news/home/20230927623068/en)

#### Backside power, CFET, TSV and 3D-IC
- Calibre xACT (2026) supports "CFET modeling, extraction for both frontside and backside metal layers, as well as interfaces, through-silicon vias and complex routing patterns"; the companion paper covers xACT and xCalibrate workflow setup, "interface resistance and backside metal stack modeling", and RLCK simulation with TSV coupling (vendor blog and technical paper, 2026-09-30) — [Siemens Calibre blog](https://blogs.sw.siemens.com/calibre/2026/09/30/solving-the-extraction-challenges-of-cfet-and-backside-power/); [Siemens technical paper](https://resources.sw.siemens.com/en-US/technical-paper-extraction-challenges-of-cfet-and-backside-power-delivery)
- An academic 2026 paper states that "commercial signoff tools do not natively support double-sided flows with explicit backside metal layers"; the authors built custom ICT and QRC files and SPICE nano-TSV models with C = 0.444 fF and R = 23 ohm (arXiv 2026; conflicts in emphasis with the Siemens claim above) — [CSCO, arXiv 2607.13700](https://arxiv.org/pdf/2607.13700)
- The StarRC datasheet lists "3DIC extraction for interposers and stacked die" (vendor datasheet, undated) — [StarRC datasheet](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/datasheets/starrc-ds.pdf)
- Siemens' hybrid-bonded 3D-IC flow extracts each die standalone, then runs a separate interface step for the bonding region, using Calibre 3DStack with Calibre xACT 3D (vendor-authored article) — [SemiWiki / Siemens EDA](https://semiwiki.com/eda/siemens-eda/376688-four-signoff-assumptions-that-dont-survive-the-move-to-3d-ics/)
- Why the interface step matters: die-by-die extraction "ignores any interdie coupling and underestimates the total coupling capacitance by 35%" in a face-to-face stack (Peng et al., IEEE TCPMT 2017) — [Peng et al. 2017](https://e3da.csce.uark.edu/pub/doc/2017/Y.Peng-IEEE.TCPMT-2017.pdf)
- A 2025 patent notes that current EDA tools "may only extract parasitic parameters of respective dies" rather than the whole 3D IC, especially at hybrid-bonding interfaces — [US 12,406,116](https://patentsgazette.uspto.gov/week35/OG/html/1538-1/US12406116-20250902.html)
- Samsung certified Ansys RaptorH in April 2020 for advanced SoC and 2.5D/3D-IC electromagnetic effects (vendor press release, 2020-04-30) — [Ansys press release](https://www.ansys.com/en-in/news-center/press-releases/04-30-20-samsung-foundry-certifies-ansys-raptorh-countering-electromagnetic-effects)

#### Capability catalogue versus GPurify (technology modeling)

| # | Proprietary capability | Tools (source above) | GPurify | Basis in GPurify |
|---|---|---|---|---|
| T1 | Read foundry technology files (ITF/nxtgrd, ICT/qrcTechFile, SVRF/xCalibrate decks, encrypted) | StarRC, Quantus, Calibre, RaptorH | missing: own deck `pex <layer> thickness height sheet dielectric area_cap fringe_cap` rows only | `docs/src/reference/pex/README.md` |
| T2 | Pattern pre-characterisation from the stack (Techgen-style) | Quantus Techgen, StarRC, xCalibrate | missing: `area_cap`/`fringe_cap` are supplied by the deck author | PEX-002 |
| T3 | Multi-layer planar dielectrics | all | partial: stratified stack meshed only in the field solve; closed forms see one permittivity per layer | PEX-003 |
| T4 | Conformal dielectrics, per-layer dielectric beside a wire | ITF (conformal), all sign-off tools | missing ("No conformal dielectrics, no per-layer dielectric beside a wire") | PEX-003 |
| T5 | Low-k damage and micro-loading | StarRC | missing | PEX-003, PEX-007 (not among modelled effects) |
| T6 | Air gaps | sign-off tools (not sourced this session) | missing in GPurify; proprietary side unverified | PEX-003 |
| T7 | Trapezoidal / non-rectangular wire cross-sections | sign-off tools (not sourced this session) | missing in GPurify (one thickness per layer, rectangular section); proprietary side unverified | PEX-001, `docs/src/reference/pex/README.md` |
| T8 | Width- and spacing-dependent etch bias; width-dependent sheet resistance | ITF `ETCH_VS_WIDTH_AND_SPACING`, `RPSQ_VS_SI_WIDTH` | missing ("width- and spacing-dependent thickness and sheet R, layer etch") | PEX-007 |
| T9 | CMP / density-dependent thickness variation, density corners, litho-aware extraction | StarRC | missing ("CMP thickness from pattern density") | PEX-007 |
| T10 | Temperature coefficients of resistance | ITF `CRT1`/`CRT2`; xACT temperature corners | has: `tc1`/`tc2` per `pex` row, R(T) = R(T0)(1 + tc1 dT + tc2 dT^2); capacitance not temperature-dependent | PEX-007; `docs/src/explanation/parasitics.md` |
| T11 | Via resistance per cut and via arrays | all | has (per-cut R divided by cut count) | PEX-001 |
| T12 | Via resistance by area/coverage, current-dependent (nonlinear) via R | sign-off tools (per GPurify catalog "SRC:datasheet") | missing ("current-dependent via R ... via-coverage R") | PEX-007 |
| T13 | Contact / MEOL resistance (gate, local interconnect, trench contact) | StarRC (MEOL via QuickCap technology), xACT (MOL field solver) | partial: generic `pex` rows can carry it, but trench-contact R is not modelled and the shipped ASAP7 deck has no MOL resistance, so PEX refuses layouts that draw it | PEX-011; `docs/src/reference/shipped-decks.md` |
| T14 | FinFET / GAA / nanosheet 3D device parasitics (gate-to-contact, gate-to-diffusion, fin/sheet geometry) from a field solver | StarRC, Quantus FS, xACT | partial: deck `pex_device` gives (gate_contact + gate_diffusion) x W per model, values deck-supplied; no geometry-resolved solve; no gate R from contact position | PEX-011 |
| T15 | CFET modeling | xACT (2026) | missing | no pex catalog row |
| T16 | Layout-dependent-effect parameters passed to instances | Custom Compiler PLE with StarRC + IC Validator (see flow section) | missing ("Not done: LOD/WPE parameters on the cards") | PEX-017; `docs/src/how-to/extract-parasitics.md` |
| T17 | Multi-patterning colour-aware extraction / mask-shift | StarRC, xACT | missing ("colour (mask-shift) effects") | PEX-007 |
| T18 | Non-Manhattan routing | xACT | missing: a conductor layer with a diagonal edge is refused | PEX-001; `docs/src/how-to/extract-parasitics.md` |
| T19 | Backside metal stack, nano-TSV, buried power rail | xACT (2026); others unverified | missing: substrate is a grounded plane at height 0, TSV model is a liner capacitor to ground | PEX-003, PEX-015 |
| T20 | TSV R and C | StarRC 3DIC, xACT | partial: copper cylinder in oxide liner, liner C to ground, per-cut R; no depletion C, no TSV-to-TSV coupling | PEX-015 |
| T21 | Micro-bump, RDL, interposer, hybrid-bond interface, inter-die coupling | StarRC 3DIC, Calibre 3DStack + xACT 3D, RaptorH | missing ("micro-bumps, interposer wiring") | PEX-015 |
| T22 | Metal fill: floating, grounded, virtual | sign-off tools (per GPurify catalog "SRC:datasheet") | partial: floating (Kron-reduced), grounded, ignored; no virtual fill; fill not in the field solve; at most 2048 coupled floating pieces | PEX-012 |

### Inferences
- GPurify's own catalog states the reason for most "missing" rows: the models "need foundry calibration data no open PDK publishes" (PEX-007). The gap is therefore two-part: (a) the modelling machinery (tables indexed by width, spacing and density; conformal and damaged dielectrics; trapezoids), which could be built and tested on synthetic stacks, and (b) the data, which is foundry-private.
- Reading ITF or ICT directly would be the shortest route to using real foundry stacks, but those files are foundry-confidential and, in the nxtgrd/qrcTechFile forms foundries actually ship, compiled or encrypted; an open tool cannot rely on them. This is an inference from the findings that foundries "usually supply the qrcTechFile" and that RaptorH reads "encrypted technology files".
- The ASAP7 middle-of-line refusal (`docs/src/reference/shipped-decks.md`) is the same problem in miniature: without a public MOL resistance, GPurify fails closed rather than guess, whereas commercial tools get MOL data from the foundry.
- For 3D-IC, the published 35% coupling underestimate for die-by-die extraction suggests that an "interface window" extraction between bonded dies is the first capability to add after per-die extraction.

### Gaps
- The authoritative ITF keyword reference (damage thickness, air-gap tables, trapezoid side tangent, thickness-versus-density polynomials, via resistance by area tables) could not be retrieved; only the four constructs in the 2014 blog are sourced. Rows T6, T7 and T12 are therefore unverified on the proprietary side.
- ICT file keywords and Techgen modelling options: the targeted query hit the search cap.
- Calibre xCalibrate / MIPT: one query returned nothing relevant; the retry hit the search cap. No sourced description of how xCalibrate builds capacitance rules.
- StarRC- and Quantus-specific backside-PDN / nano-TSV / buried-power-rail extraction features: not found (only Siemens published on this). TSMC A16 (backside "Super Power Rail") flow certifications for Synopsys and Cadence imply support, but the PEX mechanics are unsourced.
- Quantus 3D-IC extraction (Integrity 3D-IC flow) and StarRC hybrid-bonding details: not found.
- Virtual metal fill and fill-emulation features of commercial tools: only GPurify's own catalog attribution ("SRC:datasheet") is available; no vendor wording was retrieved.

## Corners and variation: simultaneous multi-corner extraction, corner sets, temperature, statistical/sensitivity extraction, DPT corners

### Takeaway
Simultaneous multi-corner extraction in one run, with process and temperature corners together and a compact multi-corner output read directly by the timer, is standard in all three sign-off tools; density corners and colour (mask-shift) effects are additional corner axes. GPurify already extracts nominal plus every deck corner in one run, but each corner varies stack values only (one temperature, no per-corner layout bias), SPEF output is a min:typ:max envelope, and it has no density, mask-shift or sensitivity-based extraction.

### Cited Findings
- StarRC simultaneous multi-corner (SMC) handles multiple extraction corners in one run with reduced runtime and disk usage (vendor datasheet, undated) — [StarRC datasheet](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/datasheets/starrc-ds.pdf)
- StarRC 2015.12: SMC allowed "up to 3X faster runtime using the same resources and with the same signoff accuracy"; PrimeTime reads StarRC's multi-corner binary database directly, "eliminating the need for parasitic netlist writing for multiple corners and saving up to 4X disk space" (vendor press release, 2016-01-26) — [Synopsys press release](https://news.synopsys.com/2016-01-26-Synopsys-StarRC-Raises-the-Bar-in-Parasitic-Extraction-Performance-and-Scalability)
- StarRC has a "merge corners" feature (vendor blog; details not retrieved) — [Synopsys blog](https://synopsys.com/blogs/chip-design/exploring-technical-features-of-starrc-merge-corners.html)
- StarRC density corners are a separate corner axis whose ranges come from the foundry (vendor blog) — [Synopsys blog](https://www.synopsys.com/blogs/chip-design/starrc-density-corner-value-proposition.html)
- Quantus writes multi-corner SPEF, which reduces output generation time, Tempus read-in time and file size; Cadence cites up to 3X faster multi-corner runs and up to 120X faster SPEF reading in Tempus (vendor datasheet, undated) — [Quantus datasheet](https://www.cadence.com/ko_KR/home/resources/datasheets/quantus-extraction-solution-ds.html); [Quantus datasheet (ja)](https://www.cadence.com/ja_JP/home/resources/datasheets/quantus-extraction-solution-ds.html)
- Quantus Smart View offers a "single Smart View for multiple process corners" (vendor datasheet) — [Quantus datasheet](https://www.cadence.com/ko_KR/home/resources/datasheets/quantus-extraction-solution-ds.html)
- Calibre xACT extracts several process and temperature corners in one pass, with a per-corner runtime penalty much smaller than sequential runs (vendor blog, 2024-02-12) — [Siemens Calibre blog](https://blogs.sw.siemens.com/calibre/2024/02/12/mastering-parasitic-extraction-at-the-3-nm-process-node/)
- Colour-aware (multi-patterning) extraction is part of StarRC's 10 nm / 7 nm support (vendor datasheet) — [StarRC datasheet](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/datasheets/starrc-ds.pdf)
- Variation-aware extraction in the patent literature: interconnect parasitics are extracted, the sensitivity of each to selected process parameters is computed, and a parameterised SPEF is written for variation-aware STA; the motivation is that capacitance tables for many corners are "almost infeasible in computation" — [US7587691](https://uspto.report/patent/grant/7587691)
- A PrimeTime-based statistical flow described in patents takes variation-aware libraries, parameter distributions and parasitics with sensitivity data and produces timing distributions (patent text, not product documentation; which patent of the retrieved family carries the wording was not confirmed) — [US7882471](https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/7882471); [US7650580](https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/7650580)

#### Capability catalogue versus GPurify (corners and variation)

| # | Proprietary capability | Tools (source above) | GPurify | Basis in GPurify |
|---|---|---|---|---|
| V1 | Simultaneous multi-corner extraction in one run | StarRC SMC, Quantus, xACT | has: deck `corner <name> <layer> <key> <value>`; nominal and every corner in one run, closed form and field solve alike | PEX-006 |
| V2 | Per-corner temperature (process x temperature in one pass) | xACT; StarRC/Quantus (unverified wording) | missing: "Every corner is at the deck's one temperature" | PEX-006 (accuracy.md) |
| V3 | Per-corner layout bias (etch/width change per corner) | sign-off tools | missing: "A corner varies the stack only, with no layout bias per corner" | PEX-006 |
| V4 | Per-corner netlists plus compact multi-corner output read directly by STA | StarRC binary DB to PrimeTime, Quantus multi-corner SPEF to Tempus | partial: SPEF min:typ:max triplets are an envelope (min and max may come from different corners), SPICE writes one file per corner with `-o`, DSPF is nominal only | PEX-006, PEX-010; `docs/src/explanation/parasitics.md` |
| V5 | Named corner sets (typical, Cworst/Cbest, RCworst/RCbest, cross-coupling worst) shipped by the foundry | sign-off tools with foundry tech files | partial: mechanism exists, but "The shipped decks state no corners" | `docs/src/how-to/extract-parasitics.md` |
| V6 | Density (CMP) corners | StarRC | missing | PEX-007 |
| V7 | Multi-patterning mask-shift / colour corners | StarRC, xACT | missing | PEX-007 |
| V8 | Sensitivity / statistical extraction (parameterised SPEF) for variation-aware STA | patents; product status unverified | missing | no pex catalog row |
| V9 | Merge corners | StarRC | unknown (feature details not retrieved); GPurify's SPEF envelope is the nearest analogue | PEX-006 |

### Inferences
- GPurify's architecture already matches the key commercial idea (geometry processed once, electrical values evaluated per corner). The remaining work is additive: a corner record that also carries temperature and a per-layer bias, and per-corner SPEF files in addition to the envelope triplets (an envelope triplet is not a physical corner, so a sign-off timer cannot use it as Cworst or RCworst).
- The corner names in the research brief (typical, Cworst, RCworst, CCworst) are foundry conventions delivered through the technology file; GPurify can express them only if someone supplies the numbers.

### Gaps
- Product documentation for StarRC sensitivity-based extraction and for Quantus statistical extraction / SPEF with sensitivities was not found (one query returned only patents; the retry hit the search cap). Whether these are still promoted features in 2026 is unconfirmed.
- The standard corner definitions (Cworst, Cbest, RCworst, RCbest, CCworst, "_T" variants) and DPT corner counts could not be tied to a public source in this session.
- Details of StarRC "merge corners" were not retrieved.

## R, C, L, K and substrate: resistance of arbitrary shapes, skin effect, inductance, coupled RLCK for RF, substrate coupling, power-grid extraction, EM-aware extraction of passives

### Takeaway
Beyond RC, the proprietary ecosystem offers inductance extraction layered on the RC netlist (Calibre xL, StarRC RLC for clock nets), frequency-aware electromagnetic RLCk and S-parameter extraction for RF and high-speed structures (Synopsys/Ansys RaptorX, RaptorH, Exalto, VeloceRF; Cadence EMX), substrate-noise extraction (Quantus SNA, SubstrateStorm) and power-device/power-grid resistance solvers (R3D, StarRC power-network extraction). GPurify has partial self and mutual inductance and a resistive substrate network, but only at one frequency (1 MHz) for named nets, with no skin/proximity effect, no S-parameters, no substrate capacitance and only a chain-model power grid.

### Cited Findings

#### Resistance
- StarRC Custom offers "optimized power-network extraction for rail analysis", "selective device extraction" and "active-node (critical net) extraction", working with the CustomSim simulator (vendor datasheet, undated) — [StarRC Custom datasheet](https://www.synopsys.com/content/dam/synopsys/implementation&signoff/datasheets/starrc-custom-ds.pdf)
- Silicon Frontline R3D targets "discrete or embedded power devices, as well as designs requiring analysis of large metal interconnects" (vendor press, 2009 to 2011) — [Digital Engineering archive](https://www.digitalengineering247.com/article/silicon-frontline-technology-improves-performance-and-capacity-f3d-and-r3d/products)
- Synopsys Custom Compiler's in-design engine "computes resistance of a net from a single source to a single destination or multiple destinations" (vendor blog) — [Synopsys Custom Compiler blog](https://www.synopsys.com/blogs/chip-design/custom-compiler-design-assistants-part-2.html)
- Middle-of-line contact resistance is a growing share of total parasitic resistance in GAA nanosheet devices (patent background) — [USPTO 11677026](https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/11677026)

#### Inductance and RLCK
- The StarRC datasheet lists "inductance extraction for high-frequency RLC clock nets" (vendor datasheet, undated) — [StarRC datasheet](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/datasheets/starrc-ds.pdf)
- Calibre xL is "a field-solver engine for both self and mutual inductance parasitics of on-chip interconnects"; it "uses either partial or loop inductance and integrates the parasitic inductance with the RC netlist from both Calibre xRC and Calibre xACT" (vendor page, undated) — [Calibre xL page](https://eda.sw.siemens.com/en-US/ic/calibre-design/circuit-verification/xl)
- Calibre xL modes: loop mode uses a return-path search range; PEEC (partial) mode is for straight segments and requires a list of target nets; in PEEC mode "the mutual inductance is extracted and netlisted even if it has not explicitly been specified"; "typically, users run Calibre xL at frequencies up to 60 GHz" (vendor support article) — [Siemens support KB000132689](https://support.sw.siemens.com/en-US/okba/KB000132689_EN_US/How-to-Extract-Parasitic-Inductance-using-Calibre-xL/index.html)
- Siemens' 5G white paper says inductance extraction "accounts for high frequency skin effects" (vendor white paper) — [Siemens 5G PEX white paper](https://resources.sw.siemens.com/es-ES/white-paper-parasitic-extraction-challenges-and-solutions-for-5g-ic-design)

#### EM-aware extraction for RF and high-speed (Synopsys/Ansys RaptorX family, Cadence EMX)
- Ansys RaptorH pairs the HFSS 3D solver with the silicon-optimised RaptorX engine as a pre-LVS electromagnetic modelling solution; it produces "silicon-proven S-parameter and RLCk models": passive, causal S-parameter models for AC, harmonic-balance and SP analyses, and compact RLCk netlists for transient, shooting and noise analyses (vendor page and 2024 datasheet) — [Ansys RaptorH page](https://www.ansys.com/products/semiconductors/ansys-raptorh); [RaptorH datasheet 2024](https://Ansys.com/content/dam/amp/2024/february/asset-requests/raptorh-datasheet-2024.pdf)
- Ansys claims RaptorH "RLCk modeling and simulation is completed in minutes, compared to other solutions which can take hours" (vendor marketing, 2024 datasheet) — [RaptorH datasheet 2024](https://Ansys.com/content/dam/amp/2024/february/asset-requests/raptorh-datasheet-2024.pdf)
- Exalto, now listed on synopsys.com as "Synopsys Exalto", is "an advanced electromagnetic (EM)-aware signoff solution that complements parasitic extraction" to predict EM coupling in the post-LVS phase; it "interfaces seamlessly with LVS and parasitic extraction tools and can automatically combine results to deliver a complete electrical model for post-LVS simulation", covers crosstalk between nets and blocks at different levels of hierarchy, and supports what-if analysis; the Japanese page describes extraction of electrical, magnetic and substrate coupling (vendor page, 2026) — [Synopsys Exalto page](https://www.synopsys.com/implementation-and-signoff/signoff/exalto.html)
- VeloceRF "synthesizes complex spiral structures and transmission lines" (inductor and transformer topologies), works with custom IC platforms, DRC, LVS and extraction tools, and hands inductor-to-inductor coupling to RaptorX (vendor datasheet, 2024) — [VeloceRF datasheet 2024](https://ansys.com/content/dam/amp/2024/february/asset-requests/velocerf-datasheet-2024.pdf)
- Ansys agreed to acquire Diakopto, a provider of interconnect parasitic-analysis tools (ParagonX), in May 2023 (per search summary; link not opened) — [citybiz](https://www.citybiz.co/?p=877221)
- Cadence EMX Planar 3D Solver, marketed as the "Highest Accuracy and Capacity Electromagnetic Solver for Silicon IC Designs", is based on the Fast Multipole Method; it models skin effect and sidewall capacitance, with a hybrid formulation (surface formulation for thick conductors, volume formulation for thin layers) and ties into foundry PDKs (vendor datasheet and page, undated) — [Cadence EMX datasheet](https://www.cadence.com/en_US/home/resources/datasheets/emx-planar-3d-solver-ds.html); [Cadence EMX page](https://www.cadence.com/en_US/home/tools/system-analysis/em-solver/emx-planar-3d-simulator.html)

#### Substrate
- Quantus Substrate Noise Analysis (SNA) lets RF designers "analyze the qualitative effects of noise propagation", estimate attenuation and guard-ring placement; Substrate Noise Distribution (SND) shows the unwanted-frequency distribution in the substrate as a 2D colour map or 1D graph (vendor blog, 2020) — [Cadence blog, 2020](https://community.cadence.com/cadence_blogs_8/b/di/posts/quantus-s-substrate-noise-analysis-sna-functionality-rf-spurs-impacting-your-performance-not-anymore)
- SubstrateStorm (Cadence) "extracts a substrate model consisting of a mesh of resistances between access ports, which is valid for frequencies up to some GHz" (DATE 2003 paper) — [DATE 2003 paper](https://websrv.cecs.uci.edu/~papers/compendium94-03/papers/2003/date03/pdffiles/06f_1.pdf)
- In Cadence QRC, substrate extraction is available only for SPICE or extracted-view output (forum, about 2011) — [Cadence community forum](https://community.cadence.com/cadence_technology_forums/f/custom-ic-design/22589/substrate-noise-analysis)

#### Capability catalogue versus GPurify (R, C, L, K, substrate)

| # | Proprietary capability | Tools (source above) | GPurify | Basis in GPurify |
|---|---|---|---|---|
| E1 | Distributed wire R with current path through bends, tees, width steps on every net | sign-off tools | partial: every net reads as the rectangle of its region's area and perimeter (exact for straight wires only), one node per region end, via landing position not resolved; a filament grid resolves corners only on field-solved nets (0.62 squares vs exact 0.559) | PEX-001, PEX-004; `docs/src/reference/pex/resistance.md` |
| E2 | 2D/3D meshed resistance of wide plates and power devices (current crowding, spreading around vias) | R3D, StarRC power-network extraction | missing: "Current spreading across a wide shape is not modelled"; a via is one filament | PEX-016, PEX-004 |
| E3 | Point-to-point resistance and net coupling reports | Custom Compiler in-design, Calibre PERC P2P (per GPurify catalog), StarRC Parasitic Explorer | partial: `report p2p` (chain model, Kron reduction) and `report coupling` between nets | PEX-016 |
| E4 | Gate resistance and device-internal R nodes | sign-off tools (per GPurify catalog "SRC:datasheet") | missing: needs "a node inside the device" | PEX-011 |
| E5 | Self and mutual partial inductance (PEEC), K elements in the netlist | Calibre xL, StarRC RLC | has for named nets: self L and R per field-solved net, mutual L between every pair, `K` card in DSPF/SPICE (comment in SPEF) | PEX-004 |
| E6 | Loop inductance with return-path search | Calibre xL | missing: open-circuit port coupling only; an unselected net carries no current | PEX-004 |
| E7 | Frequency-dependent R and L (skin and proximity effect) up to tens of GHz | Calibre xL (to 60 GHz), EMX, RaptorX/RaptorH | missing: "one frequency (1 MHz)"; skin and proximity effects not modelled | PEX-004; `docs/src/reference/pex/inductance.md` |
| E8 | Broadband S-parameter models and compact passive, causal RLCk models | RaptorH/RaptorX, EMX | missing: no S-parameter output; RLCK as lumped cards only | PEX-004, PEX-017 |
| E9 | EM-aware post-LVS coupling across nets, blocks and hierarchy, merged with the RC netlist | Exalto | missing: mutual L only between explicitly named nets | PEX-004 |
| E10 | Passive synthesis (inductors, transformers, transmission lines) | VeloceRF | missing (outside a verification tool's scope) | no pex catalog row |
| E11 | Substrate resistive network between taps/wells | SubstrateStorm, Quantus substrate extraction | partial: `pex_substrate` layered-resistivity finite-volume solve, resistors between port nets and to the backside; at most 1500 grid lines per axis | PEX-013 |
| E12 | Substrate and junction capacitance, lateral doping, contact resistance, trench isolation; valid to GHz | SubstrateStorm, Exalto (substrate coupling) | missing ("Not done: junction and substrate capacitance ... lateral doping, contact resistance, trench isolation") | PEX-013 |
| E13 | Substrate noise analysis and visualisation (noise maps, guard-ring what-if) | Quantus SNA/SND | missing | PEX-013 |
| E14 | Power-network extraction for rail (EM/IR) analysis | StarRC Custom | partial: GPurify's ERC solves each declared supply's resistive grid for static IR drop and EM with the same chain model; one feed point per supply | ERC-E8, PEX-016 (`tests/check-catalog.tsv`) |
| E15 | MOM capacitor / device-level field-solved capacitance with mismatch sensitivity (0.01%) | F3D | partial: any named net can be field-solved, but with no conformal dielectric and no accuracy bound | PEX-005 |

### Inferences
- GPurify's inductance model is a quasi-static PEEC at one frequency, comparable in kind to Calibre xL's PEEC mode but without frequency dependence, without loop/return-path handling and without scale (named nets only). RF and mmWave users would still need an EMX or RaptorX class tool.
- The proprietary landscape consolidated: Silicon Frontline (2023) and the Ansys semiconductor line including RaptorX/Exalto (Exalto now carries Synopsys branding) sit under Synopsys, so StarRC + QuickCap NX + Exalto/RaptorX + Power Device WorkBench is one vendor's stack by 2026. This is an inference from the Synopsys-hosted Exalto and Silicon Frontline pages.
- A resistive-only substrate network (GPurify PEX-013) matches what SubstrateStorm documented in 2003; modern RF flows add capacitive and inductive substrate coupling and noise-map analysis.

### Gaps
- Skin-effect handling inside StarRC and Quantus (as opposed to xL and EM solvers) was not found.
- Full-chip power-grid extraction capacity and runtime (RedHawk-SC, Voltus, StarRC) could not be researched: the query hit the search cap.
- RaptorX solver internals (method, frequency range, substrate model) and Exalto accuracy figures were not found; only positioning statements.
- Calibre-specific substrate extraction: no source found.
- Diakopto ParagonX's current owner and feature set were not confirmed (the Ansys acquisition is from a search summary only).
- No reliable sources were found on Empyrean RCExplorer, Primarius, or other emerging extractors: two English/Chinese queries returned only competitors' pages and the third hit the search cap.

## Netlist outputs and flow integration: formats, hierarchical and selective extraction, reduction, back-annotation, STA / simulator / EM-IR / custom-environment integration, in-design and ECO extraction

### Takeaway
Commercial extractors are flow hubs: they write SPEF, DSPF, SPICE, binary multi-corner databases read natively by the timer, and OpenAccess extracted views or their successors, with reduction (TICER in the Calibre family), selective/active-net and partial-layout (in-design) extraction, LVS cross-referenced back-annotation with layout-dependent effects, and debug environments. GPurify covers the three text formats, LVS-paired simulator-ready netlists and threshold-based coupling reduction, but lacks binary databases, extracted views, selective-net and excluded-region extraction, model-order reduction, hierarchical extraction, incremental/in-design PEX and any integration beyond files.

### Cited Findings
- Calibre xACT 3D "generates all the popular parasitic netlist formats" (vendor page) — [Calibre xACT 3D page](https://eda.sw.siemens.com/en-US/ic/calibre-design/circuit-verification/xact-3d)
- TICER reduction is shared across the Calibre family: "Calibre xACT, xACT 3D, xRC, and xL processes all use TICER to reduce parasitic netlist size without affecting the accuracy of the netlist" (vendor material; "without affecting accuracy" is a marketing claim; exact Siemens page not confirmed) — [Calibre xACT page](https://eda.sw.siemens.com/en-US/ic/calibre-design/circuit-verification/xact); [Siemens Calibre blog](https://blogs.sw.siemens.com/calibre/?p=3709)
- Calibre xACT selective net extraction cuts the number of nets extracted to speed up simulation (vendor blog) — [Siemens Calibre blog](https://blogs.sw.siemens.com/calibre/?p=3512)
- StarRC datasheet: "netlist reduction for faster simulation"; integration with IC Compiler II (vendor datasheet, undated) — [StarRC datasheet](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/datasheets/starrc-ds.pdf)
- PrimeTime reads StarRC's multi-corner binary database directly, without per-corner netlist writing (vendor press release, 2016-01-26) — [Synopsys press release](https://news.synopsys.com/2016-01-26-Synopsys-StarRC-Raises-the-Bar-in-Parasitic-Extraction-Performance-and-Scalability)
- StarRC Parasitic Explorer is a command-line or GUI tool for post-layout parasitic analysis: "what-if-analysis, RC scaling, the ability to compare parasitics, open/short debug, etc." (vendor blog) — [Synopsys blog](https://www.synopsys.com/blogs/chip-design/starrc-advanced-features-custom-soc-design.html)
- In the Custom Compiler partial-layout-extraction (PLE) flow, StarRC and IC Validator extract parasitics and LDE effects from a partial layout; unlike engines that need an LVS-clean design and an extracted view, StarRC extracts capacitance from the layout view (vendor-authored article) — [Semiconductor Engineering](https://semiengineering.com/signoff-accurate-partial-layout-extraction-and-early-simulation)
- Active-net flows in the patent literature (attributed to a StarRC-based flow by the search summary; not vendor documentation): coupled nets can be written capacitance-only instead of full RC, trading accuracy for file size, and an "active net" flow reduces netlist size by roughly 2x to 8x — [US8407646](https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/8407646)
- Quantus is "tightly integrated with the Innovus Implementation System for digital designs and Virtuoso ... for custom/analog designs", with integrations to Tempus, Voltus-XFi, Liberate and Spectre (vendor page, undated) — [Quantus product page](https://www.cadence.com/content/cadence-www/global/en_US/home/tools/digital-design-and-signoff/silicon-signoff/quantus-extraction-solution.html)
- Quantus Smart View is "the next generation of the current market-leading Extracted View", with claims of up to 10X performance improvement, up to 7X faster than Extracted View and 10X faster Virtuoso ADE netlisting (vendor technical brief, undated; the 10X and 7X figures are not reconciled by Cadence) — [Quantus Smart View technical brief](https://www.cadence.com/zh_CN/home/resources/technical-briefs/quantus-smart-view-tb.html)
- Quantus coupling-capacitance filtering: with a minimum-capacitance setting of 2 fF, a 1 fF coupling capacitor between two nets is split into two grounded capacitors; a separate "Parasitic reduction" option reduces the number of parasitic devices (forum) — [Cadence community forum](https://community.cadence.com/cadence_technology_forums/f/custom-ic-design/30909/layout-parasitic-extraction-capacitance-filter)
- Projection-based model-order reduction (Krylov subspace, as in PRIMA) is described as the main way to speed up simulation of very large netlists (more than 1M elements, many ports); realizable reductions can be computationally intensive (patent background) — [USPTO 7949970](https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/7949970)
- Silicon Frontline H3D offered hierarchical parasitic extraction with hierarchical netlisting (vendor press, 2011) — [EE Journal industry news](https://eejournal.com/industry_news/20110519-04)
- Exalto merges EM-extracted models with the LVS and RC-extraction results into one post-LVS electrical model (vendor page) — [Synopsys Exalto page](https://www.synopsys.com/implementation-and-signoff/signoff/exalto.html)

#### Capability catalogue versus GPurify (outputs and flow)

| # | Proprietary capability | Tools (source above) | GPurify | Basis in GPurify |
|---|---|---|---|---|
| F1 | SPEF (IEEE 1481) | all | has: `--format spef`, `*D_NET` per net, coupling listed under both nets, min:typ:max triplets; no `*R_NET` reduced nets; mutual L and substrate R only as comments | PEX-010 |
| F2 | DSPF | all | has: DSPF 1.4, nominal corner only; `*|I` lines and instance section with `--reference` | PEX-017; `docs/src/reference/pex/README.md` |
| F3 | Simulator-ready SPICE subcircuit in schematic names and pin order | Calibre xRC DSPF/SPICE, StarRC, Quantus | partial: `.subckt` through the LVS pairing; refused for layouts failing LVS, black boxes, must-connect joins; no LDE parameters | PEX-017 |
| F4 | Binary multi-corner parasitic database read natively by STA | StarRC to PrimeTime | missing | PEX-010 (text formats only) |
| F5 | OpenAccess extracted view / Smart View for Virtuoso or Custom Compiler | Quantus Extracted View and Smart View | missing | `docs/src/reference/pex/README.md` (three text outputs) |
| F6 | Extraction types R, C, C+CC, RC, RCC with coupling threshold | Calibre, Quantus | has: deck `extraction r|c|cc|rc|rcc [coupling_threshold C]`; a coupling below threshold is grounded on both nets | PEX-008 |
| F7 | Relative coupling thresholds, series-resistor merging | Quantus filtering, OpenRCX `-max_res` (per GPurify catalog) | missing ("No series-resistance merging ... no threshold relative to a net's total C") | PEX-008 |
| F8 | Netlist reduction preserving accuracy (TICER, PRIMA-style MOR, R-only reduction) | Calibre TICER, StarRC reduction | missing ("R-only network reduction (CAL:PEX REDUCE RONLY)" not offered; no node elimination) | PEX-008 |
| F9 | Selected-net / active-net / selective-device extraction | xACT selective nets, StarRC Custom active-node | missing ("extraction of selected nets only" not offered); only the field solve is per-net | PEX-008, PEX-005 |
| F10 | Regions excluded from extraction by marker layer | Calibre/Quantus decks (IHP noqrc per GPurify catalog) | missing | PEX-008 |
| F11 | Hierarchical extraction and hierarchical netlisting | H3D, sign-off tools | missing: layout is flattened at load; no hierarchical PEX row | DRC-123 (infra note), no pex row |
| F12 | Gate-level extraction from LEF/DEF | StarRC, Quantus, OpenRCX | has: `gpurify pex top.def --lef ...`; RC from the deck, not LEF RPERSQ/CPERSQDIST | PEX-014 |
| F13 | LVS cross-reference back-annotation (device and net names, pin order) | all | partial: with `--reference`, PEX runs LVS and writes devices as the reference cards; without it, devices are named by layout index and the netlist "cannot be back-annotated" | PEX-017; `docs/src/how-to/extract-parasitics.md` |
| F14 | Instance parameter passing including LDE (LOD, WPE) | StarRC + IC Validator PLE flow | missing: writes w, l, nf, as, ps, ad, pd; no `sa`, `sb`, well-proximity terms | PEX-017 |
| F15 | In-design / partial-layout extraction inside the layout editor | Custom Compiler PLE, Virtuoso integration | missing: PEX needs labelled nets and, for back-annotation, an LVS-clean layout | PEX-017, FLOW-005 (DRC only) |
| F16 | Incremental / ECO extraction | sign-off tools (per GPurify catalog "SRC:datasheet") | missing: incremental recheck exists for local DRC kinds; "Not done: ERC, LVS and PEX" | FLOW-008 |
| F17 | Parasitic debug environment (what-if, RC scaling, compare, open/short debug, P2P) | StarRC Parasitic Explorer, ParagonX | partial: `gpurify compare`, `report p2p`, `report coupling`; no GUI, no what-if scaling | PEX-009, PEX-016 |
| F18 | Native STA integration | StarRC/PrimeTime, Quantus/Tempus | partial: file hand-off via SPEF (written the way OpenSTA's reader expects) | PEX-010 |
| F19 | EM/IR tool integration | StarRC power-network extraction, Quantus/Voltus-XFi | partial: GPurify's own ERC IR-drop and EM checks reuse the extraction; no export to third-party rail tools | ERC-E8, ERC-E14 |
| F20 | Mutual inductance and substrate elements in the STA-facing format | n/a (SPEF has no mutual element) | partial: `K` cards in DSPF/SPICE, comments in SPEF | PEX-004, PEX-010 |

### Inferences
- The largest practical flow gap for custom/analog users is not a file format but reduction and selection: without TICER-class reduction, selected-net extraction or hierarchical output, GPurify's full RCC netlist of a large block will be slower to simulate than a commercial one even if the numbers were identical.
- For digital users the gap is the per-corner hand-off to the timer: commercial flows avoid writing text SPEF per corner at all (binary database), while GPurify writes one envelope SPEF.
- GPurify's refusal policy (no netlist for an LVS-dirty layout) is the opposite of the in-design trend, where StarRC extracts capacitance from a partial, not-yet-LVS-clean layout.

### Gaps
- StarRC's reduction algorithms and options, and whether Quantus uses TICER/PRIMA-style reduction, were not sourced; only Calibre's TICER use is confirmed.
- The name and format of StarRC's binary database ("GPD") was not confirmed by a retrieved source; the 2016 press release says only "multi-corner binary database".
- Details of Quantus in-design extraction in Virtuoso (EAD and successors), Innovus/Tempus ECO extraction and Fusion Compiler in-design StarRC were not found.
- Quantitative accuracy-versus-size trade-offs for commercial reduction were not found.

## Performance and scale: full-chip runtimes, core/machine scaling, GPU or cloud features, memory

### Takeaway
Public performance claims are almost all vendor marketing and mostly undated or old: StarRC "hundreds of millions of instances on more than 200 CPU cores" (2016), Quantus "up to 5X" and "linear scaling to 1000s of CPUs" (cloud-ready), xACT 3D "order of magnitude faster" than other field solvers per CPU. No commercial GPU-accelerated parasitic extractor was confirmed as of 2026, which is the one area where an open GPU-capable tool could differentiate; GPurify's own benchmark, however, shows its dense BEM field solver is not faster on a laptop GPU than on 32 CPU threads.

### Cited Findings
- StarRC 2015.12 scaled "to hundreds of millions of instances on more than 200 CPU cores"; SMC gave "up to 3X faster runtime" on the same resources (vendor press release, 2016-01-26) — [Synopsys press release](https://news.synopsys.com/2016-01-26-Synopsys-StarRC-Raises-the-Bar-in-Parasitic-Extraction-Performance-and-Scalability)
- StarRC "multi-core distributed processing technology delivers excellent scalability" (vendor datasheet, undated, no numbers) — [StarRC datasheet](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/datasheets/starrc-ds.pdf)
- Quantus is marketed as the "Industry's Fastest, Most Accurate Parasitic Tool with Up to 5X Accelerated Extraction", "massively parallel and cloud-ready for fastest single- and multi-corner performance with linear scaling to 1000s of CPUs" (vendor marketing, page undated, retrieved 2026-12) — [Quantus product page](https://www.cadence.com/content/cadence-www/global/en_US/home/tools/digital-design-and-signoff/silicon-signoff/quantus-extraction-solution.html)
- Quantus FS benchmarks against unnamed competitors: "3X Faster vs Competition, 10nm Standard Cells, 16 CPUs" and "PLL Performance, 7X Faster than Competition" (vendor technical brief, undated); an earlier blog cites about 3x a third-party field solver on 14 nm standard cells (2017) — [Quantus FS technical brief](https://www.cadence.com/zh_CN/home/resources/technical-briefs/quantus-fs-tb.html); [Cadence Breakfast Bytes, 2017](https://community.cadence.com/cadence_blogs_8/b/breakfast-bytes/posts/3d-field-solver)
- Calibre xACT 3D "scales almost linearly with additional CPUs or cores" and offers "multi-threaded and distributed processing" with "performance comparable to rule-based extraction" (vendor fact sheet, undated, no numbers) — [Calibre xACT 3D fact sheet](https://resources.sw.siemens.com/en-US/fact-sheet-calibre-xact-3d)
- Synopsys said in July 2026 that it has more than 20 GPU-enabled EDA and multiphysics products (including GPU SPICE); the post does not mention a GPU parasitic extractor (vendor blog, 2026-07) — [Synopsys blog](https://www.synopsys.com/blogs/chip-design/accelerating-product-design-silicon-to-systems.html)
- Academic GPU random walk: a GPU-friendly floating-random-walk algorithm (Zhai, Zhuang, Yu, DATE 2013) reported over 20x speed-up over its CPU counterpart at a 0.5% convergence criterion and up to 59x for multi-net extraction (catalog listing of the paper) — [listing of the DATE 2013 paper](https://ucsd.academia.edu/HZhuang)
- RWCap's multi-core parallel version is over 6x faster than its serial version (IEEE TCAD 2013) — [RWCap paper](https://typeset.io/pdf/rwcap-a-floating-random-walk-solver-for-3-d-capacitance-4bwzl8ewkh.pdf)
- DeepRWCap (2025) reports an average 23% speed-up over the previous state-of-the-art random-walk method with 1.24% mean relative error — [DeepRWCap, arXiv 2511.06831](https://arxiv.org/html/2511.06831v2)
- Pattern pre-characterisation cost: a user's Techgen qrcTechFile build ran 48 hours without finishing (forum anecdote) — [Cadence community forum](https://community.cadence.com/cadence_technology_forums/f/rf-design/25013/cadence-qrc-extraction-techfile-generation)

#### Capability catalogue versus GPurify (performance and scale)

| # | Proprietary capability | Tools (source above) | GPurify | Basis in GPurify |
|---|---|---|---|---|
| P1 | Multi-core plus multi-machine distributed extraction | StarRC (200+ cores, 2016), Quantus (1000s of CPUs), xACT 3D | partial: CPU thread pool or one CUDA/HIP GPU in one process; no multi-machine distribution documented | `docs/src/explanation/cpu-and-gpu.md` |
| P2 | Full-chip gate-level capacity (hundreds of millions of instances) | StarRC (2016 claim) | unknown: no full-chip PEX benchmark in the docs; layouts are flattened at load | PEX-014; DRC-123 (infra note) |
| P3 | Field solver at arbitrary capacity | Quantus FS, F3D (tiling) | partial: mesh capped at 1,048,576 panels; cost grows with the square of the panel count; substrate grid capped at 1500 lines per axis | PEX-005, PEX-013 |
| P4 | GPU-accelerated extraction | none confirmed commercially (2026) | partial: the field solver's potential and field rows have a GPU path, but at 32768 panels the measured RTX 4060 laptop GPU ran at about 0.53x the speed of 32 CPU threads (595 ms vs 316 ms; 3.4 s on one thread), so `auto` keeps it on the CPU there | `docs/src/explanation/cpu-and-gpu.md` |
| P5 | Cloud-ready licensing/scaling | Quantus, Quantus FS | not applicable as a feature (open source); no cluster orchestration | `docs/src/explanation/cpu-and-gpu.md` |
| P6 | Bit-identical results regardless of thread count or device | xACT 3D (deterministic); random-walk tools are statistical | has: "a report is bit-identical whichever device ran each part, and whatever the number of threads" | `docs/src/explanation/cpu-and-gpu.md` |

### Inferences
- GPurify's GPU result is limited by double-precision throughput on a consumer GPU and by a dense O(n^2) BEM formulation. The published GPU speed-ups in this domain (20x to 59x) are for floating random walk, which is single-precision-tolerant and embarrassingly parallel; that is the natural algorithm for a GPU-first extractor and the clearest route to "beating" CPU-only commercial field solvers on throughput.
- None of the vendor speed figures names a design, a machine or a competitor, so they cannot serve as a benchmark target. An open tool would have to publish its own reproducible benchmark (for example on CapBench or OpenROAD designs) to make any comparative claim.

### Gaps
- No dated, independently measured full-chip extraction runtime or memory figure for StarRC, Quantus or xACT at N3/N2 was found; the most concrete number is from 2016.
- Memory consumption figures: none found for any tool (Cadence says only "lower memory").
- Whether Cadence, Synopsys or Siemens shipped GPU acceleration inside a PEX product in 2025 or 2026 could not be confirmed either way; one search found no evidence of it.
- Power-grid extraction scale (billions of nodes) was not researched (search cap).

## Foundry certification at advanced nodes (TSMC N3/N2/A16, Samsung SF3/SF2, Intel 18A) and what it requires

### Takeaway
RC extraction is its own category in TSMC's EDA tool certification programme, and all three large vendors publicly claim certified extraction or certified sign-off flows through TSMC N2P and A16 (Cadence also A14), Samsung SF2/SF2P and Intel 18A/18A-P; what certification numerically requires is not public. An open-source tool cannot obtain this without foundry engagement and foundry-confidential technology data, so GPurify's realistic position is "uncertified, validated against open oracles".

### Cited Findings
- TSMC's EDA Tool Certification Program has "RC extractions (RC)" as a certification category alongside physical verification (DRC, LVS, dummy fill), simulators and thermal; the programme covers A14, A16, N2P, N3C and 3DFabric, with Cadence, Siemens EDA and Synopsys as partners; status tables were dated 2026-07-10 (per-tool RC cells were not readable in the search extract) — [TSMC EDA Alliance page](https://www.tsmc.com/english/dedicatedFoundry/oip/eda_alliance)
- Node context: TSMC N2 entered volume production in 4Q25; A16 is listed as a 2027 technology — [Tom's Hardware](https://www.tomshardware.com/tech-industry/semiconductors/tsmc-unveils-process-technology-roadmap-through-2029-a12-a13-n2u-announced-a16-slips-to-2027)
- Synopsys: analog and digital flows certified on TSMC A16 and N2P (2025-04-23); StarRC is not named in the retrieved text — [Synopsys press release](https://news.synopsys.com/2025-04-23-Synopsys-and-TSMC-Usher-In-Angstrom-Scale-Designs-with-Certified-EDA-Flows-on-Advanced-TSMC-A16-and-N2P-Processes)
- Synopsys: AI-driven digital and analog flows certified on Samsung SF2 with multiple test-chip tape-outs (vendor press release) — [Design & Reuse](https://design-reuse.com/news/news56361.html)
- Synopsys/Ansys (2025-09-24): TSMC certified Ansys tools for N3C, N3P, N2P and A16, covering power integrity (RedHawk-SC, Totem) and electromagnetic extraction (HFSS-IC Pro for N5 and N3P) — [Synopsys press release](https://news.synopsys.com/2025-09-24-Synopsys-Collaborates-with-TSMC-to-Drive-the-Next-Wave-of-AI-and-Multi-Die-Innovation)
- StarRC is described as "fully certified by all major foundries" (vendor datasheet, undated) — [StarRC datasheet](https://origin-www.synopsys.com/content/dam/synopsys/implementation&signoff/datasheets/starrc-ds.pdf)
- Cadence: Quantus is "Foundry certified at TSMC down to 2nm" and "Certified for advanced-node processes down to 2nm at all other leading foundries worldwide" (vendor page, undated) — [Quantus product page](https://www.cadence.com/content/cadence-www/global/en_US/home/tools/digital-design-and-signoff/silicon-signoff/quantus-extraction-solution.html)
- Cadence: TSMC N2 certification including Quantus Field Solver (2023-09-27) — [Business Wire](https://www.businesswire.com/news/home/20230927623068/en)
- Cadence: digital full flow, sign-off flow (including Quantus Extraction Solution) and custom/analog flows certified for TSMC A16 and A14 (vendor announcement; date not captured, 2025 to 2026) — [I-Connect007](https://iconnect007.com/article/151742/cadence-tsmc-collaborate-on-certified-tools-and-siliconproven-ualink-ip/151739/pcb)
- Cadence: Intel 18A certified flow explicitly includes Quantus Extraction Solution and Quantus Field Solver (2024); later certified on Intel 18A-P and 14A — [Cadence blog](https://community.cadence.com/cadence_blogs_8/b/corporate-news/posts/cadence-digital-and-custom-analog-flows-certified-for-latest-intel-18a-process-technology); [Wccftech](https://wccftech.com/intel-18a-p-14a-gain-cadence-full-eda-toolchain-tightening-the-ecosystem-push/)
- Cadence: certified implementation and sign-off platform expanded for Samsung SF2P (Quantus not named in the snippet) — [Cadence blog](https://community.cadence.com/cadence_blogs_8/b/corporate-news/posts/samsung-foundry-and-cadence-expand-infrastructure-and-physical-ai-solution)
- Siemens: Calibre xACT certified for the newest version of TSMC N2P (search summary dated this to April 2025; exact press release not confirmed) — [Siemens press release set](https://news.siemens.com/de-de/siemens-tsmc-oip-2025/)
- Siemens' foundry-support table (as of July 2026) shows check marks in a parasitic-extraction column for TSMC A16 and 2 nm rows and a Samsung SF2 row; a footnote says xACT "was enabled for Parasitic Extraction on Intel Foundry 18A process node but not released to external customers" (column mapping not fully visible in the extract) — [Siemens foundry support page](https://www.siemens.com/en-us/products/ic-packaging/semiconductor-foundry-support/)
- Siemens: Calibre tools certified for Intel 18A and Intel 16 (2024) — [Siemens press release](https://news.siemens.com/sr-rs/siemens-ifs24-intel-18a/)
- Calibre xRC: "almost all flows and nodes are foundry qualified" (vendor page) — [Calibre xRC page](https://www.siemens.com/en-us/products/ic/calibre-design/circuit-verification/xrc/)
- Specialist tools: Samsung certified Ansys RaptorX for its 8 nm LN08LPP process (2023-12-05); RaptorH's 2024 datasheet says it is certified by Samsung and TSMC — [Ansys press release](https://www.ansys.com/news-center/press-releases/12-05-23-samsung-foundry-certifies-raptorx); [RaptorH datasheet 2024](https://Ansys.com/content/dam/amp/2024/february/asset-requests/raptorh-datasheet-2024.pdf)
- A Siemens blog notes that when TSMC certifies a tool for a node "it is making a specific and consequential claim", without giving numeric thresholds (vendor blog, 2025-05-13) — [Siemens Solido blog](https://blogs.sw.siemens.com/cicv/2025/05/13/siemens-solido-custom-ic-and-tsmc-collaborate-to-enable-advanced-process-node-verification/)

#### Capability catalogue versus GPurify (certification)

| # | Proprietary capability | Tools (source above) | GPurify | Basis in GPurify |
|---|---|---|---|---|
| C1 | Foundry-certified extraction at N3/N2/A16, SF2, 18A | StarRC, Quantus/Quantus FS, xACT | missing: shipped decks are open PDKs (for example sky130, ASAP7); values are "deck-supplied" wherever a foundry keeps them private | PEX-007, PEX-011, PEX-013, PEX-015; `docs/src/reference/shipped-decks.md` |
| C2 | Foundry-delivered technology files per node and corner | all sign-off tools | missing: "The shipped decks state no corners"; ASAP7 MOL resistance absent | `docs/src/how-to/extract-parasitics.md`; `docs/src/reference/shipped-decks.md` |
| C3 | Self-run qualification against a reference with pass/fail statistics | vendor and foundry correlation flows | has: `gpurify compare` exits 0 only when every row is within tolerance and both files hold the same nets | PEX-009 |

### Inferences
- Certification is a per-node, per-version process run by the foundry against its golden reference and silicon; the public record shows the result (a check mark), never the criteria. The realistic open-source substitute is a published correlation report against an open reference solver on open PDKs, plus the ability for a user with foundry access to run the same comparison privately; GPurify's PEX-009 is suited to that.
- Backside power (TSMC A16 Super Power Rail, Intel PowerVia on 18A) is inside the certified flows by late 2026, so backside-metal and nano-TSV modelling is now part of the certification baseline, not an exotic add-on.

### Gaps
- What a foundry certification of an RC tool actually requires (test structures, error limits, corner coverage, silicon correlation) is not publicly documented; no source found.
- Per-tool RC certification status for N2P/A16 could not be read from TSMC's tables (cell values were dropped in the search extract); StarRC is not named in the Synopsys releases retrieved.
- Samsung SF3 and Intel 18A status for StarRC specifically, and Samsung status for Quantus specifically, were not confirmed.
- Whether Calibre xACT on Intel 18A has been released externally since the July 2026 footnote is unknown.

## How open-source extractors compare today (Magic, OpenRCX, KLayout-PEX, FasterCap/FastCap/FastHenry, academic random-walk solvers)

### Takeaway
The open ecosystem has three kinds of extractor, none of them sign-off grade: rule-based full-design extractors (Magic for custom layouts, OpenRCX for routed digital designs) whose accuracy depends on uncalibrated or self-calibrated tables (about 20% mean total-capacitance error for default OpenRCX in one 2026 benchmark), small-scale field solvers (FastCap/FasterCap, FastHenry, RWCap), and wrappers that combine them (KLayout-PEX). What is missing everywhere is a foundry-calibrated process model, an integrated hybrid flow, variation and corners at scale, reduction, and certification; GPurify already combines closed-form extraction, BEM and filament field solves, corners, substrate, TSV and LVS-paired output in one tool, which no other open tool does, but shares the calibration and scale gaps.

### Cited Findings
- OpenRCX works on OpenDB and extracts routed LEF/DEF designs; capacitance and resistance come from coupling-distance equations interpolated from a calibration file (the Extraction Rules file), generated from pattern layouts with spacing multipliers, a reference extractor and `write_rules` — [OpenROAD OpenRCX documentation](https://openroad.readthedocs.io/en/latest/main/src/rcx/README.html)
- CapBench (arXiv, 2026): default OpenRCX had mean relative total-capacitance error "near 20%" on Sky130HD and Nangate45 nets in a small-window validation set; the authors judged it not reliable enough for ground-truth labels and used the random-walk solver RWCap instead (about 0.53% total-capacitance error against Raphael on ASAP7) — [CapBench, arXiv 2604.11202](https://arxiv.org/pdf/2604.11202)
- OpenRCX calibration practice in SiliconCompiler compares OpenROAD's pre-route estimate with OpenRCX as the "golden" extraction, that is, it is not an independent accuracy check — [SiliconCompiler PEX calibration tutorial](https://docs.siliconcompiler.com/en/latest/user_guide/tutorials/pex_calibration.html)
- Magic's default extraction gives one lumped resistance per node, which its own manual calls "inappropriate for analog (i.e., SPICE) simulation"; detailed resistance needs the separate multi-step `extresist` flow — [Magic 7.3 extresist reference](https://www.ele.uri.edu/Courses/ele448/fall.2011/MagRef/extresist.html)
- Magic extracts capacitance to substrate and several kinds of internodal coupling capacitance (tutorial; accuracy not quantified) — [Magic Tutorial 8](https://workbench.lafayette.edu/~nestorj/ece425/labs/magic_tut/tut8.pdf)
- KLayout-PEX (KPEX) is a GPL-3.0 tool with three engines: FasterCap integration (field solver), a MAGIC wrapper, and an analytical 2.5D engine that reuses MAGIC's parasitic concepts and formulas on KLayout's API — [KLayout-PEX documentation](https://martinjankoehler.github.io/klayout-pex-website/doc/doc.pdf)
- RWCap is a floating-random-walk solver for VLSI interconnect capacitance (IEEE TCAD 2013) — [RWCap paper](https://typeset.io/pdf/rwcap-a-floating-random-walk-solver-for-3-d-capacitance-4bwzl8ewkh.pdf)
- GPU floating random walk (DATE 2013): over 20x over CPU at 0.5% convergence, up to 59x multi-net — [listing of the DATE 2013 paper](https://ucsd.academia.edu/HZhuang)
- ML capacitance models (CNN-Cap 2021, NAS-Cap 2024, DeepRWCap 2025) are academic; none confirmed in an open or commercial production extractor — [CNN-Cap](https://arxiv.org/abs/2107.06511); [NAS-Cap](https://arxiv.org/html/2408.13195v1); [DeepRWCap](https://arxiv.org/html/2511.06831v2)
- A 2026 arXiv paper using Magic full-RC extraction on SKY130 analog layouts measured post-layout simulation as roughly 30 times slower than extraction, which shows why netlist reduction matters in open flows too — [arXiv 2611.38565](https://arxiv.org/pdf/2611.38565)
- Double-sided (backside) research flows are assembled by hand from custom ICT/QRC files even with commercial tools, and no open extractor was cited as supporting them — [CSCO, arXiv 2607.13700](https://arxiv.org/pdf/2607.13700)

#### Open-tool comparison versus GPurify

| Capability | Magic | OpenRCX | KLayout-PEX | FasterCap / FastHenry / RWCap | GPurify | Basis in GPurify |
|---|---|---|---|---|---|---|
| Full-design rule-based RC | yes, custom layouts (lumped R by default) | yes, routed LEF/DEF, calibrated tables | yes (2.5D engine or Magic wrapper) | no | has: closed forms on GDS layouts and on LEF/DEF | PEX-001, PEX-002, PEX-003, PEX-014 |
| Integrated 3D capacitance field solve | no | no (needs an external reference extractor for calibration) | via FasterCap | yes (stand-alone) | has (BEM for named nets) | PEX-005 |
| Inductance | no | no | no | FastHenry only | has (partial L, mutual K for named nets) | PEX-004 |
| Multi-corner in one run | no (source not found) | multi-corner rules files (source not retrieved) | unknown | no | has | PEX-006 |
| Substrate network, TSV model, fill treatment | no (source not found) | no (source not found) | unknown | no | partial | PEX-013, PEX-015, PEX-012 |
| LVS-paired simulator-ready netlist | yes (ext2spice, per GPurify catalog) | not applicable (gate level) | unknown | no | partial | PEX-017 |
| Independent accuracy evidence | not found | about 20% mean total-C error in default form (CapBench 2026) | not found | RWCap about 0.53% vs Raphael | closed-form oracles only; OpenRCX and Magic differentials on R and sheet terms | PEX-001, PEX-005, PEX-014 |

Cells marked "source not found" or "unknown" are not established facts about those tools; they record that this session retrieved no source either way.

### Inferences
- What the open ecosystem lacks relative to the proprietary one, in order of how often it surfaced in the sources: (1) foundry-calibrated process models and the file formats that carry them; (2) a pattern engine calibrated by a trusted reference solver with published error; (3) a scalable reference solver (random walk) with error bounds; (4) device/MOL-region 3D extraction; (5) variation (density, mask shift, temperature per corner, sensitivities); (6) reduction and selective/hierarchical/incremental flows; (7) frequency-dependent RLCK, S-parameters and substrate coupling; (8) 3D-IC and backside stacks; (9) certification.
- GPurify is already broader than any single open extractor in feature coverage (it is the only one found that unifies closed-form, BEM, filament inductance, corners, substrate, TSV, fill and LVS-paired output), but its every-net capacitance model (parallel plate, no shielding) is simpler than Magic's or OpenRCX's table-driven models, so on dense multi-layer routing its default accuracy is probably not better than theirs. This is an inference from GPurify's own documented limits (PEX-003), not a measurement.
- The cheapest credible "beat the open field" milestone would be a published CapBench-style comparison of GPurify closed-form and `--quasistatic` results against RWCap/FasterCap on sky130 and ASAP7 windows, since GPurify's docs state that a differential against FastCap and FastHenry "is not part of this release's checks".

### Gaps
- FastCap, FasterCap and FastHenry current status, accuracy and scale were not researched individually (search cap); only their roles as cited by KLayout-PEX and GPurify's own docs are recorded.
- The KLayout-PEX document has a "Comparison KPEX/2.5D with MAGIC" section whose numbers were not retrieved.
- Magic's documented limitations on fringe shielding and coupling accuracy (Tutorial 8 "limitations and inaccuracies") were not retrieved.
- No original OpenRCX paper or accuracy study by its authors was retrieved; the 20% figure is from a third-party benchmark of the default configuration and may improve with calibration, as that paper itself notes.
- Whether any open GPU floating-random-walk solver is maintained and usable in 2026 was not established.
