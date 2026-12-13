# Layout reading

A `layout` line says how a run reads the layout file the deck is checked against. Each control is
stated once.

```text
layout duplicate_cells <refuse|first|last|merge>
layout text_depth <top|all>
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
([`connect label`](connectivity.md)). `layout text_depth` says which cells' texts are read:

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

The check entry is [LVS-009](../lvs/extraction.md#lvs-009-text-depth).

## Errors

| Message | Meaning |
|---|---|
| `duplicate_cells is already stated` | A second `layout duplicate_cells` line |
| ``unknown duplicate_cells policy `<word>` `` | A policy other than `refuse`, `first`, `last` or `merge` |
| `text_depth is already stated` | A second `layout text_depth` line |
| ``unknown text_depth `<word>` `` | A depth other than `top` or `all` |
| ``unknown layout control `<word>` `` | A `layout` control other than `duplicate_cells` or `text_depth` |
