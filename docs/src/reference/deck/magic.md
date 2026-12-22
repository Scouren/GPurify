# Foreign decks: Magic technology files

`gpurify deck --from magic` reads a Magic technology file (`.tech`) and writes its design rules as
a GPurify deck. Magic checks its own types, which it reads from GDS through the file's `cifinput`
section, so the translation does the same: each type a rule names becomes a layer derived from the
GDS layers as the `cifinput` style says, and each rule of the `drc` section a rule on those layers.
Every line it does not carry over is named on standard error with a code.

```sh
gpurify deck <file.tech> --from magic [--precision <units>] [--rd <name>]... [--partial]
```

```sh
gpurify deck sky130.tech --from magic --rd METAL5 --rd MIM --partial > sky130-magic.deck
gpurify drc layout.gds --deck sky130-magic.deck
```

- **Standard output**, **standard error** and the **exit status** are as for the rule-deck
  languages ([SVRF, PVL and PXL](svrf.md)).
- **`--rd NAME`** defines a name the file's `#ifdef` lines test, as open_pdks' `preproc.py -DNAME`
  does: the sources open_pdks ships (`sky130.tech`) are read as they are, without preprocessing.
  **`--rd cifinput=<style>`** chooses the `cifinput` style (the first otherwise), and
  **`--rd variant=<name>`** the `drc` style variant (the first otherwise, `fast` in sky130, as
  Magic's own default).
- **`--precision <units>`** gives the layouts' database units per micrometre; 1000 (1 nm) without
  it.

## Reading the file

A statement is a line; a line ending in `\` continues on the next. A line starting with `#` is a
comment, but for the preprocessor lines (`#ifdef`, `#ifndef`, `#else`, `#endif`, `#define`,
`#undef`); `#ifdef (NAME)` is `#ifdef NAME`. A preprocessor line the reader does not evaluate
(`#if`, `#elseif`, `#include`, an `#ifdef` over more than one name, a `#define` with a value)
refuses the file (E3809) when the branch it stands in is read: run open_pdks' `preproc.py` on it
first. Sections are read in the order Magic needs them, wherever they stand.

| Section | Read as |
|---|---|
| `planes` | The planes and their other names. |
| `types` | Each type, its plane and its other names. |
| `contact` | Each contact type and the types it joins, for `*type`. |
| `aliases` | Each alias and the types it names. |
| `cifinput` | The chosen style: each type's layer (below). Other styles are noted (N3851). |
| `drc` | The chosen variant's rules (below). |
| `tech`, `version`, `styles`, `compose`, `cifoutput`, `mzrouter`, `wiring`, `router`, `plowing`, `plot` | Noted: they change no check (N3851). |
| `connect`, `extract`, `lef` | Refused (E3803): a DRC deck holds no connectivity, devices or LEF names. |

A line that is refused may set a name another line reads. The name is refused with it (E3807): an
alias, a plane or a type set by a refused line or by two lines; `*type` for every type of a refused
`contact` line; `~(...)` and `type/plane` after any refused type or contact; a CIF layer with one
refused `calma` line, a type with one refused `layer` block, a `templayer` set twice; every
distance after a refused `scalefactor`.

A type list (`a,b`) is the union of its items: a type or alias, `*type` (the type and every
contact that joins it), `type/plane` (the type where it has an image on that plane), and
`~(items)/plane` (every type on that plane but those).

## Types from GDS: `cifinput`

| Statement | GPurify |
|---|---|
| `scalefactor n` | A Magic unit is `n` centimicrons (`n` nanometres with `nanometers`); `grow` and `shrink` distances are centimicrons (nanometres). |
| `calma NAME l d` | `NAME` reads `gds(l, d)`; lists of layers or datatypes read each pair. A `*` datatype is refused (E3804): a GPurify layer names one datatype. |
| `layer type A,B` | The type reads `A or B`; a second `layer` line for the type adds to it. |
| `templayer name A,B` | A temporary layer, read the same and named in later lines. |
| A CIF layer no `calma` line or `templayer` fills | Empty, as Magic reads it (Magic names a CIF layer on first use); noted (N3854). |
| `and A`, `and-not A`, `or A` | `and`, `not`, `or` with the union of `A`. |
| `grow d`, `shrink d` | `.sized(d)`, `.sized(-d)`. |
| `copyup name` | Noted (N3854): it passes a subcell's areas up to its parent; GPurify reads the layout flat, where the layer it copies is already there, so `name` reads nothing. |
| `labels`, `ignore`, `options`, `gridlimit` | Noted: texts and Magic's snapping change no check. |
| `bloat-or`, `bloat-all`, `squares`, `boundary` and any other step | Refused (E3804) with the type it builds; every rule naming that type is refused (E3807). |

A type is declared as a layer once a rule names it. Magic keeps one type at each point of a plane,
painting later types over earlier ones; the translation keeps each type's own area, which is the
same wherever the `cifinput` style subtracts the types painted over it, as sky130's does with its
`and-not` chains.

## Rules: `drc`

The rule's id is the last `(...)` of its reason, each character a rule id cannot hold written `_`
(`(diff/tap.1)` is `diff_tap.1`); a reason with none gives `magic.<line>`. The reason is the
rule's comment. Distances are Magic units over the section's `scalefactor`; areas are square ones.

| Magic | GPurify rule |
|---|---|
| `width types w` | `width(types) >= w` |
| `spacing types types d touching_ok` | `space(types) >= d` and `notch(types) >= d`: Magic measures a notch as a space. |
| `spacing a b d touching_ok`, `a` within `b` | Both rules above for `a`, and the line below for `a` against the types of `b` not in `a`. |
| `spacing a b d touching_ok` | `space(a.edges().outside_part(b), b.edges().outside_part(a)) >= d`: types that touch pass. |
| `spacing a b d touching_illegal` | `space(a, b) >= d`: types that touch measure 0. |
| `spacing a b ...`, the lists sharing some types but neither within the other | Refused (E3804). |
| `surround a b d absence_illegal` | `enclosure(a, a or b) >= d`: measured out from `a`'s edges, an `a` shape not inside `b` measuring 0. |
| `surround a b d absence_ok` | `enclosure(a.interacting(b not a), a or b) >= d`: an `a` shape touching no `b` passes. |
| `overhang a b d` | `enclosure((b.edges().inside_part(a or b)) or (b.edges() and plane.edges()), a or b) >= d`, `plane` all the types of their plane together: each edge the two lists share, straight out through `a`, and each edge of `b` beside no type at all, which measures 0. `a` and `b` on two planes: refused (E3804). |
| `area types a halo` | `area(types) >= a` |
| `rect_only types` | `forbidden(types.non_rectangles())` |

A rule over types no `cifinput` layer reads can never fire on a layout read from GDS; it is noted
(N3856) and not written. `spacing` with `surround_ok` or `corner_ok`, `surround directional`,
`edge4way`, `edge`, `exact_overlap`, `extend`, `widespacing`, `maxwidth`, `angles`, `notch`,
`off_grid` and every `cif` rule (`cifwidth`, `cifspacing`, `cifmaxwidth`, `cifarea`) are refused
(E3804); a rule word the reader does not know is refused as such (E3821).

## Codes

The codes are the rule-deck languages' ([SVRF, PVL and PXL](svrf.md#codes)) and KLayout's
([KLayout scripts](klayout.md#codes)), with one of Magic's own:

| Code | Meaning |
|---|---|
| E3824 | A rule that is written and can report fewer places than Magic (below). It counts as not fully translated: without `--partial` the command writes nothing and exits 1. |
| N3856 | A rule over types no `cifinput` layer reads from GDS: it never fires. |

### Rules that report fewer places than Magic

A translated rule can find nothing where Magic finds an error. Each rule whose form allows it gets a
note, E3824, and the same words in the comment above it in the deck. Three causes are read from
the rule and its types:

- **Corners.** `width`, `spacing`, `surround` and `overhang`: Magic reaches a corner with a square,
  so it also marks a diagonal gap or step that is within the distance along x and along y but not
  straight across. GPurify measures straight across.
- **Covered types.** Magic keeps one type at each point of a plane. Where another type of the plane
  is painted over a rule's types, Magic cuts them and checks the pieces; GPurify keeps the whole
  shape. The note names the types that can, leaving out those whose `cifinput` layer takes the
  rule's types away, or is taken away by them.
- **Composed types.** Magic makes the first type of a `compose` line (a gate) wherever it paints the
  other two over each other, also where the type's own `cifinput` layer says there is none. GPurify
  reads the `cifinput` layer alone. A rule over such types alone, none with a `cifinput` layer, is
  refused (E3804).

## What it was checked against

| File | Source | Licence |
|---|---|---|
| sky130.tech | open_pdks (pinned in tests/foundry/pdks.tsv as `open_pdks_magic`) | Apache-2.0 |
| SCN3ME_SUBM.30.tech | OpenRAM (pinned in tests/xcheck/svrf_sources.tsv) | BSD-3-Clause |

For each file, the lines left out or noted are held line by line to a recorded list
(`tests/xcheck/klayout_<deck>.notes.tsv`), and the translation reads back through GPurify's own
deck parser.

The sky130 translation (`--rd METAL5 --rd MIM`) is run by GPurify and compared rule by rule with
Magic's own DRC (`magic -dnull`, style `drc(fast)`) of the same file, on standard cells of
sky130_fd_sc_hd and on a seeded random layout of rectangles on every GDS layer the translation
reads (`tests/xcheck/klayout_sky130_magic.tsv`), markers compared by place as for KLayout.

Measured on 22 Dec 2026: of sky130.tech's 121 rule names, 37 agree, 69 differ and 15 are not
translated. Of the 37, 14 have markers; on the other 23 both tools find nothing on these layouts.
Seven differ on the six standard cells (li.1, li.3, li.c1, li.c2, licon.14, met1.2, poly.2). Six of
them only miss errors that Magic's square corner reach finds; li.c2 gives false violations, across a
gap that another type fills (Limits). The others differ on the random layout alone.

Where GPurify leaves a place of Magic's out, the ledger test requires the rule's E3824 note. On the
random layout that is 65 of the 69 rules; each place was traced by running the same rules on the
types Magic itself painted, by KLayout, and by Magic on the cell it had saved. The ledger counts the
causes per rule:

| Cause | Rules |
|---|---|
| Covered or composed types | li.1, li.3, li.6, li.7, li.c1, li.c2, licon.1b, licon.1c, met1.1, met1.6, met2.1, met2.6, met3.1, met3.4, met3.6, met4.1, met4.2, met4.4a, via.1a, via2.1a, via3.1, capm.3, capm.8, cap2m.8, poly.1a, poly.2, poly.7, poly.8, poly.11, diff_tap.1, diff_tap.3, diff_tap.9, nwell.1, nwell.2a, nsd.10b, rpm.3 (against rpm.7) |
| Magic's GDS reader leaves a contact cut where another is stacked on it; the errors go when Magic reads its own saved cell again, but for one of via2.2, inside a whole via2 shape | via.2, via2.2, via3.2, via4.2 |
| Three of the rule's four lines are `spacing ... corner_ok`, refused (E3804) | poly.5 |
| None missed: a shape or pair GPurify reports at another place (capm.5, cap2m.5, diff_tap.8, diff_tap.11 among them), or a corner | the other rules marked `differs` |

Run Magic itself to sign off on the rules with an E3824 note.

SCN3ME_SUBM.30.tech maps every GDS layer with a `*` datatype, so no type reads a layer and every
rule is refused; its list of left-out lines says which.

## Limits

- Magic's corner checks are not modelled: Magic reaches a corner with a square, GPurify measures
  Euclidean, so a diagonal gap or step under the distance on both axes is an error in Magic only.
- `spacing a b d touching_ok` with `a` within `b` measures the shapes of `a` across a gap that
  other types of `b` fill (an obstruction, fill, or the li1 between two contacts). Magic takes
  such a gap as no gap, so these are false violations.
- Magic's paint order is not modelled: where a `cifinput` style relies on a later type painting
  over an earlier one on the same plane, the earlier type keeps the painted-over area.
- Magic checks each cell of a hierarchy with its own `copyup` areas; GPurify reads the layout flat.
- Every rule form not in the table, and every `cif` rule, is refused by name.
