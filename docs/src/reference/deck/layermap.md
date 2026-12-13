# Layer maps

A `layermap` line takes the deck's drawn layers from a GDS layer-map file instead of a `layer`
line for each.

```text
layermap "<file>"
```

```text
layermap "sky130.lyp"
rule met1.w width(met1) >= 140nm
```

## What it declares

Each row of the map is declared as if the deck had a `layer <name> = gds(<layer>, <datatype>)`
line in place of the `layermap` line, in the order the map gives the rows. Three kinds of file
are read, by extension:

| File | Rows |
|---|---|
| `.lyp`, KLayout layer properties | Each layer's `<name>` on its `<source>`, `layer/datatype`; a layer with no name is named by its source's name |
| `.lyt`, KLayout technology | The GDS reader's `layer-map`, then the `.lyp` that `layer-properties_file` names (a path relative to the `.lyt`) |
| anything else, a plain table | One `name purpose layer datatype` per line, `#` a comment; the row is `name` for the purpose `drawing`, else `name_purpose` |

What a map cannot state for one GDS pair (a wildcard, a range, a second layout) is refused rather
than guessed. An entry a `.lyt` and its `.lyp` both give is one row.

The path is relative to the deck file holding the line, as an [`include`](include.md) path is. The
files a run read are recorded with the run's inputs.

A deck may hold several `layermap` lines and `layer` lines as well. A `layer` line that declares
a name on the pair a map gives it adds nothing. A name, or a GDS pair, that is given two different
ways, by two maps or by a map and a `layer` line, is an error, whichever comes first. A layer a
rule uses that neither a map nor a line declares is an error naming the maps.

## Errors

| Code | Meaning | Where it points |
|---|---|---|
| E3501 | The file cannot be read, or is not a layer map the reader takes | The file name in quotes |
| E3502 | A name, or a GDS pair, given two different ways | The file name in quotes, or the name on the `layer` line |
| E3503 | A layer the deck uses is not declared, and the deck takes layers from a map | The layer's name |
| E3504 | `layermap` without one file name in quotes | The line |
