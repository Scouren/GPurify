# Layout reading

A `layout` line says how a run reads the layout file the deck is checked against. Each control is
stated once.

```text
layout duplicate_cells <refuse|first|last|merge>
layout text_depth <top|all>
layout select_text_depth <top|all>
layout text_cut "<characters>"
layout text_replace "<characters>" "<character>"
layout text_numeric <keep|ignore>
```

## Duplicate cells

A GDSII or OASIS file may define one cell name twice, most often when two libraries were merged
by concatenation. Which definition a placement of that name places is then not stated by the
file. `layout duplicate_cells` says which one a run reads:

| Policy | The cell a run reads |
|---|---|
| `refuse` | None: the layout is refused with `DuplicateCell`, naming the cell. What a deck without the line does |
| `first` | The first definition in the file; the later ones are dropped |
| `last` | The last definition in the file, where it stands; the earlier ones are dropped |
| `merge` | One cell where the first definition stands, holding every definition's shapes, placements and texts in file order |

A dropped definition takes its placements with it: a cell that only a dropped definition placed
is no longer placed, and becomes a top cell of its own, as `--top` then sees it. Every policy
applies to every name the file defines more than once, and to DRC, ERC, LVS and PEX alike. When
a run reads a duplicate under `first`, `last` or `merge`, it says so on standard error, naming
the cells:

```text
note: layout: cells defined more than once, read by `layout duplicate_cells last`: LEAF
```

The policy applies to GDSII and OASIS layouts, and `xor` reads its second layout by it too. A DEF
layout names its components by instance, and is not affected.

The check entry is [LVS-008](../lvs/extraction.md#lvs-008-duplicate-cell-definitions).

## Text depth

A text names the net of the shape it lies on when its layer is a label layer
([`connect label`](connectivity.md)). `layout text_depth` says which cells' texts are read as labels (a selection by text has [its
own depth](#selection-text-depth)):

| Depth | The texts a run reads |
|---|---|
| `top` | The top cell's alone: a text inside a placed cell names a net of that cell, not of the design. What a deck without the line does |
| `all` | Every cell's, each placed where the cell's placements put it, so one text in a cell placed ten times is ten labels |

```text
layout text_depth all
```

Under `all`, a cell's pin text joins the label of whatever top-level net it lands on: two names
on one net are a short (`lvs.net_seed_conflict`), one name on two nets an open. The placed texts
count with the shapes against the same cap. A hierarchical DRC run reads the flat layout under
`all`, and says so in its `note: hierarchy` line.

A rule with `labels_are_ports: true` is refused under `all`
([ERC-G1](../erc/classic.md#erc-g1-floating-gate)): a pin's text would make a port of an undriven
net. The `port` column of a [`measure`](measure.md) rule over nets is not refused, and reads those
labels as ports.

The check entry is [LVS-009](../lvs/extraction.md#lvs-009-text-depth).

## Selection text depth

A derived layer may select shapes by the texts on them ([`with_text`, `without_text`,
`texts_outside`](layers.md)): a device whose kind a text states, a shape a text exempts.
`layout select_text_depth` says which cells' texts those operations read:

| Depth | The texts a selection reads |
|---|---|
| `all` | Every cell's, each placed where the cell's placements put it. What a deck without the line does: a device's text lies in the device's own cell, and a selection that missed it would leave the device unchecked |
| `top` | The top cell's alone, as SVRF's `PRIMARY ONLY` and KLayout scripts that read one level do |

```text
layout select_text_depth top
```

Selections used to read the texts `text_depth` places, so only the top cell's without that line. A
deck that relied on this gets it back with `layout select_text_depth top`; one that states
`text_depth all` reads what it always read.

A text read this way never names a net: labels are `text_depth`'s alone, `top` unless the deck says
otherwise, and one text layer may serve both. The texts selections read count against the cap on
flat shapes.

## Text policy

Some layouts spell their label texts in ways the reference netlist does not: a pin text with a
comment after a semicolon (`A;in`), a bus bit in angle brackets where the netlist writes
underscores (`d<3>` for `d_3_`), a number left by a tool as a text. Three controls rewrite each
text before it names a net, in this order:

| Control | What it does to a text |
|---|---|
| `text_cut "<characters>"` | Ends it before the first of the characters: `A;in` is `A` under `text_cut ";"` |
| `text_replace "<characters>" "<character>"` | Replaces each of the characters with the one: `d<3>` is `d_3_` under `text_replace "<>" "_"` |
| `text_numeric ignore` | Drops it when it is all digits, so it names no net; `keep`, the default, keeps it |

A text left empty names no net either. The characters are printable and not blank, each given
once; the replacing character is not one it replaces. A colon cut is refused under `lvs
virtual_connect colon`, which reads a trailing colon itself (applied after this policy). Without
these lines every text is read as written, as before.

```text
layout text_cut ";"
layout text_replace "<>" "_"
layout text_numeric ignore
```

The policy applies to the labels of every stage. Derived layers that select shapes by text
(`with_text`) read the texts as written, before the policy; black-box pin texts are read as
written. A hierarchical LVS run that states any of the three compares flat, and says so. This
follows IC Validator's `text_options` (`allow_all_numeric`, `colon_text`, `semicolon_text`,
`replace_text_characters_regex`); GPurify cuts and replaces characters, not regular expressions.

The check entry is [LVS-001](../lvs/extraction.md#lvs-001-port-and-label-consistency).

## Errors

| Message | Meaning |
|---|---|
| `duplicate_cells is already stated` | A second `layout duplicate_cells` line |
| ``unknown duplicate_cells policy `<word>` `` | A policy other than `refuse`, `first`, `last` or `merge` |
| `text_depth is already stated` | A second `layout text_depth` line |
| ``unknown text_depth `<word>` `` | A depth other than `top` or `all` |
| `select_text_depth is already stated` | A second `layout select_text_depth` line |
| ``unknown select_text_depth `<word>` `` | A depth other than `top` or `all` |
| `text_cut is already stated`, `text_replace is already stated`, `text_numeric is already stated` | A second line of the control |
| ``unknown text_numeric `<word>` `` | A word other than `keep` or `ignore` |
| `layout text_cut: no character given` (and `text_replace`) | An empty character string |
| `... holds a blank or unprintable character`, ``... `<c>` is given twice`` | A character set that is not printable, not blank, each once |
| `layout text_replace: "<s>" is not one printable character` | A replacement other than one character |
| ``layout text_replace: `<c>` replaces itself`` | The replacing character among those it replaces |
| `layout text_cut cuts texts at a colon, and lvs virtual_connect colon reads the colon` | A colon cut with colon virtual connects |
| ``unknown layout control `<word>` `` | A `layout` control other than `duplicate_cells`, `text_depth`, `select_text_depth`, `text_cut`, `text_replace` or `text_numeric` |
