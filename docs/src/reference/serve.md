# Resident process: gpurify serve

`gpurify serve` reads a deck once and keeps it, together with one layout, in
memory for as long as it runs. A layout editor or a layout generator sends it
requests and reads its answers: load a layout, edit it, check it, list the
findings, ask for the net under a point. Each check answers what a cold
`gpurify drc` or `gpurify erc --format json` run of the same layout state
would answer, byte for byte. After an edit, DRC re-runs only the regions the
edit reaches ([incremental DRC](drc/incremental.md)). This is catalog row
[FLOW-005](run-features.md#flow-005-in-design-live-drc).

[Check live in KLayout](../how-to/check-live-in-klayout.md) shows the editor
macro built on this page.

## Synopsis

```text
gpurify serve --deck <deck> [--threads <count>]
```

`--deck` is a deck file or a shipped deck name, as for every other command.
`--threads` is the CPU worker count each check uses; it defaults to the
machine's. Checks run on the CPU. serve takes no other option. A layout is
given by a `load` request, not on the command line.

## The stream

serve reads one JSON object per line on standard input and writes one JSON
object per line on standard output, flushing after each one. Before reading
anything it writes a `ready` line:

```json
{"ok":true,"op":"ready","deck":"asap7","version":"0.1.0"}
```

Each request gets exactly one answer, in the order the requests came. A blank
line is skipped. A line longer than 16 MiB is refused (E4801) and skipped up to
its end. serve exits 0 after `shutdown` or at the end of its input, whatever
its checks found. It exits 1, with the error on standard error, only when its
command line is refused, when the deck cannot be read or compiled at startup
(before the `ready` line), or when standard input cannot be read.

A request's `id` is optional: a whole number or a string. When present it is
copied into the answer. `op` names the operation. A field the operation does
not take is refused (E4803), so a misspelt field is not quietly ignored.

Every answer carries `"ok"`. A refused request answers

```json
{"id":9,"ok":false,"code":"E4806","error":"cell: no cell of the layout is named \"NOPE\""}
```

and changes nothing: the layout, the last check's findings and the incremental
state stay as they were. serve then reads the next line.

Coordinates are whole database units of the loaded layout (`dbu_per_um` in the
`load` answer), within GDSII's 32-bit range.

## Operations

### load

```json
{"id":1,"op":"load","layout":"inv.gds"}
{"id":1,"ok":true,"op":"load","layout":"inv.gds","dbu_per_um":4000}
```

Reads a GDSII or OASIS file and keeps its bytes, replacing any layout loaded
earlier together with its findings and incremental state. The deck is compiled
again on the layout's grid. A DEF layout needs its LEF files, so it is refused
(E4805). A relative path is read from serve's working directory. The path is
the `layout_path` that every later report names.

### edit

```json
{"id":3,"op":"edit","cell":"INVx1_ASAP7_75t_R","add":[{"layer":"M1","box":[0,0,18,400]}]}
{"id":3,"ok":true,"op":"edit","added":1,"removed":0}
```

Adds shapes to one cell and removes shapes from it. `add` and `remove` are
optional arrays of shapes. A shape is

- `{"layer": <layer>, "box": [x0, y0, x1, y1]}`, with `x0 < x1` and `y0 < y1`; or
- `{"layer": <layer>, "points": [[x, y], ...]}`, a ring of 3 to 8190 vertices
  without the closing point.

`layer` is a drawn deck layer's name (`"M1"`), or a GDS `[layer, datatype]`
pair that the deck maps. Any other layer is refused (E4806).

The edit is made on the held GDSII bytes. Each added shape becomes one
`BOUNDARY` at the end of the cell. A shape to remove matches a `BOUNDARY` or
`BOX` of the cell on the same layer and datatype whose ring has the same
vertices: any starting vertex, either orientation. A `BOX` is matched by its
`BOXTYPE`. Each shape to remove takes the first matching element, in file
order, that no other shape has already taken. The edit is all or nothing: a
cell that no structure names, a shape to remove that matches nothing, or an
OASIS layout is refused (E4806) and leaves the bytes unchanged. When the cell
is placed several times, every placement sees the edit, exactly as in a file
edited the same way.

### check

```json
{"id":4,"op":"check"}
{"id":4,"ok":true,"op":"check","passed":false,"reused":54,"rechecked":8,"report":{"header":{...},"violations":[...],"runs":[...],"summary":{...}}}
```

`domain` is `"drc"`, the default, or `"erc"`. `report` is the JSON report that
`gpurify drc <layout> --deck <deck> --format json` (or `erc`) writes for a file
holding the held bytes. The [report format](report.md) describes it.
`passed` is that run's outcome: exit code 0.

`window: [x0, y0, x1, y1]`, DRC only, is `gpurify drc --area` over that
rectangle. Every rule runs on the whole layout, the findings outside the window
are dropped, and the summary names the area and counts what it dropped
([Selecting an area](cli.md#selecting-an-area)).

A DRC check reuses the regions of every rule that
[goes by region](drc/incremental.md), wherever the edits since the last DRC
check did not reach. `reused` and `rechecked` count those regions, summed over
the rules. A check with a window keeps its own state apart from one without,
because a windowed run records marker shapes, so its first check reuses
nothing. ERC, net tracing, and the rules that do not go by region run whole on
every check.

A run that refuses (for example, a transistor's channel drawn over a live
conductor) answers E4807 with the run's own message. A cold run of the same bytes refuses the
same way.

### results

```json
{"id":5,"op":"results"}
{"id":5,"ok":true,"op":"results","current":true,"findings":[{"rule":"M1.W.1","layer":"M1","severity":"error","at":[9,218],"box":[0,-36,648,218]}]}
```

Lists the last check's findings in database units: the rule, the layer, the
severity, the marker point `at`, and `box`, the bounds of the marker point and
the one or two shapes the finding names. An editor can zoom to `box`.
`current` is false once a `load` or `edit` has come after that check.
`results` before any check is refused (E4810).

### net

```json
{"id":6,"op":"net","layer":"M1","at":[9,200]}
{"id":6,"ok":true,"op":"net","found":true,"net":2,"names":["VSS"],"shapes":5,"box":[0,-36,648,432]}
```

Traces the nets of the held layout and answers for the first shape on `layer`
whose ring holds `at`, the boundary included. The answer gives its net's
number (`null` for a shape that is on no net), the names its labels give it,
its shape count across every layer, and its bounds. A point on no shape answers
`"found":false`. A layer the deck does not have is refused (E4808).

### save

```json
{"id":8,"op":"save","layout":"inv2.gds"}
{"id":8,"ok":true,"op":"save","layout":"inv2.gds","bytes":3488}
```

Writes the held bytes to a file, so that a cold run, another tool, or a later
`load` can read the edited layout. A file that cannot be written is refused
(E4809).

### shutdown

```json
{"op":"shutdown"}
{"ok":true,"op":"shutdown"}
```

Answers, then exits 0.

## Codes

| Code | Meaning |
|---|---|
| E4801 | The line is not JSON, or it is longer than 16 MiB. |
| E4802 | Not a JSON object, or `op` is missing or names no operation. |
| E4803 | A field is missing, has the wrong type, is out of range, or is not one the operation takes. |
| E4804 | The operation needs a layout, and none is loaded. |
| E4805 | The layout cannot be read (including DEF), or the deck does not compile on its grid. |
| E4806 | The edit cannot be made: no such cell, a shape to remove matches nothing, a layer the deck does not map, or an OASIS layout. |
| E4807 | The check or net trace refused: the run's own refusal, or a value the JSON report cannot hold. |
| E4808 | The `net` request names a layer the deck does not have. |
| E4809 | The layout cannot be written where `save` says. |
| E4810 | `results` came before any check. |

## How it is tested

The tests compare every check's report with a cold run of the same bytes, byte
for byte. On each shipped deck (sky130, gf180mcu, ihp_sg13g2, asap7) they use
seeded random layouts with rounds of removals and additions, checks with and
without a window, and ERC checks, at 1 and 3 threads. Edits to the ASAP7
cells are saved and checked cold; removing them gives back the original bytes.
A seeded stream of 600 malformed lines must produce one coded answer per line,
with no crash and no leak. Each refusal code is compared by name
(`src/cli/tests/serve.zig`, `tests/gpurify/serve.zig`).

## Latency

The time a small edit takes to come back as a report, against a cold run of
the same file, measured by a client that writes each request and waits for its
answer line. ReleaseFast, 4 CPU threads, `gpurify drc --format json` for the
cold run. The machine was shared with other builds (load average 6 to 17), so
the times carry that noise. Each edit adds or removes one 100 × 400 database
unit box on the first metal. The figures are the median of 10 edit-and-check
rounds and the range of 3 cold runs.

| Layout | Shapes | Cold run | First check | `edit` | `check` after the edit | Regions reused / re-run |
|---|---:|---:|---:|---:|---:|---|
| ASAP7 AOI21x1, the largest shipped test cell | 92 | 20 to 62 ms | 19 ms | 0.1 ms | 17 ms | 52 / 10 |
| sky130, met1 rows and met2 columns, 200 µm square | 34,816 | 1.19 to 1.22 s | 1.41 s | 7.6 ms | 0.27 s | 92 to 94 / 12 to 14 |
| sky130, the same pattern, 400 µm square | 137,149 | 3.52 to 3.57 s | 4.07 s | 20 ms | 0.37 s | 383 to 393 / 12 to 22 |

The sky130 layouts are met1 rows 140 nm wide at a 340 nm pitch and met2
columns 140 nm wide at a 460 nm pitch, each cut into 5 µm segments with 1 µm
gaps, in one cell on a 1 nm grid. They are DRC clean.

On the shipped test cells, a cold run costs mostly process start and deck
compilation, and serve saves that. On the larger layouts, the check after an
edit takes 4.5 times (200 µm) and 9.7 times (400 µm) less than a cold run.
What remains is reading the held bytes, tracing the nets whole, and running
the rules that do not go by region. The first check costs more than a cold
run because it also records the regions for the next check.

## Limits

- A DRC check needs the memory of a run with `--incremental`: every derived
  layer at once, and the state it keeps for the next check. On a routed
  gf180mcu block with 68,000 transistor pairs a cold run that holds every
  layer peaks at 1,957 MB on one thread and 2,152 on four; `gpurify drc`,
  which holds
  [a few rules' layers at a time](../explanation/scale.md#a-few-rules-at-a-time),
  at 1,231 and 1,758. The resident process itself was not measured on it.
- One client at a time, over standard input and output. There is no socket.
- Edits are GDSII only. An OASIS layout can be loaded and checked, but not edited.
- `check` runs DRC or ERC. LVS and PEX are not offered.
- Each check traces the nets of the whole layout, and ERC runs whole.
- A hierarchical or tiled run (`--hierarchy`) is not offered. serve checks the layout flat.
