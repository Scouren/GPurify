# Foreign decks: KLayout DRC and LVS scripts

`gpurify deck --from klayout-drc` reads a KLayout DRC script (`.drc`, `.lydrc`) and writes it as a
GPurify deck. `--from klayout-lvs` reads a KLayout LVS script (`.lvs`, `.lylvs`) the same way,
with its connections and MOS devices. A KLayout script is a Ruby program. GPurify does not run
Ruby: it reads the part of the script that is the DSL's call chains, and names every other line
on standard error with a code. No statement is dropped without a line saying so.

```sh
gpurify deck <script> --from <klayout-drc|klayout-lvs> [--precision <units>] [--rd <name=value>]... [--partial]
```

```sh
gpurify deck sky130A_mr.drc --from klayout-drc --rd feol=true --rd beol=true --partial > sky130.deck
gpurify drc layout.gds --deck sky130.deck
```

- **Standard output**, **standard error** and the **exit status** are as for the rule-deck
  languages ([SVRF, PVL and PXL](svrf.md)): the deck, one `<file>:<line>: <code>: <statement>`
  line per statement left out or noted, and exit 1 when something was left out unless `--partial`.
- **`--rd name=value`** sets the global `$name` to the string `value`, as KLayout's own `-rd`
  does. Repeat it for more. A global no `--rd` sets is `nil`.
- **`--precision <units>`** gives the database units per micrometre. A script states none (the
  layout does); without the option it is 1000, KLayout's default of 1 nm. A `dbu 0.001` statement
  in the script sets it too. Give the layout's own: an integer length in a script is that many
  database units.

The translation is a starting point, not a certified port. Check the notes on standard error, and
compare the two decks on your own layouts before you rely on the result.

## Reading the script

A `.lydrc` or `.lylvs` macro is read from its `<text>` element, its XML entities decoded, its lines
numbered as in the file. A statement ends at the end of a line, unless a bracket is open, the line
ends in an operator, `.` or `,`, or the next line starts with `.`, `&&` or `||` (the leading-dot
chains sky130A_mr.drc writes).

| Script | Read as |
|---|---|
| `x = expression` | A variable. A layer expression becomes a derived layer named `x` (`x_2` for a second `x`); a drawn layer takes the variable's name; a number, string or check is kept until read. |
| `a, b = l.andnot(o)`, `(a, b) = l.split_interacting(o)` | Two layers: the `and` and the `not`, or the selection and its rest. |
| `$x = value`, `$x ||= value` | A global, as `--rd` sets it. |
| `if c` ... `elsif c` ... `else` ... `end`, `unless c`, `statement if c` | The branch whose condition holds is read, the others are not. A condition reads numbers, strings, `true`, `false`, `nil`, globals, variables, `defined?`, `==`, `!=`, `<` and the other comparisons, `!`, `not`, `&&`, `||`, `and`, `or` and `c ? a : b`. A condition the reader cannot evaluate, or a comparison only float rounding decides, refuses the whole block (E3822). |
| `# %include path` on its own line | The file, read where the line stands, its path relative to the file that names it. Its statements are named with its own file and line. A file that cannot be read, a cycle, or a chain 16 deep is refused (E3808), and no line after it is read: its lines may set any name again. |
| `def`, `class`, `module`, `case`, `while`, `until`, `begin`, `for`, a `do ... end` block | Refused with every line up to its `end` (E3820). |
| `source`, `report`, `deep`, `flat`, `tiles`, `tile_borders`, `threads`, `verbose`, `log`, `info`, `puts`, `logger`, `require` | Noted: run control changes no check (N3851). |

### Lines not read

Ruby runs every line, the reader only some. A rule must not take a value that a line not read has
changed since, so whatever a refused statement, a refused block or a branch behind an unread
condition could change is refused from there on, by name (E3807):

- **A name it could assign.** `=`, `+=` and every other `op=`, `||=`, `a, b = ...`, `for x in`, a
  `rescue => e`, and an assignment inside a condition, a block, a string's `#{...}` or a here-doc,
  for variables and globals alike. A later assignment that is read gives the name a value again.
- **A layer it could change in place.** `size`, `merge`, `insert`, `select_interacting`, `move`, any
  method ending in `!`: the layer is refused under every name that holds it. So is a layer passed
  to a function the script defines, unless the script defines it once and every use of that
  parameter in it calls a method that only reads, or gives the parameter another value (FreePDK45's
  `classify_by_width`). `x.size(d)` on a layer no variable holds is read as `sized`; on a layer
  a variable holds it is refused.
- **What a method or a kept block could set.** The body of a `def`, `lambda`, `proc` or
  `define_method` runs when it is called, which the reader does not follow. A global it assigns,
  and a variable a kept block assigns, is refused for the whole rest of the script, a later
  assignment included. A method's own local variables are not the script's. A function or an
  operator the script defines again is refused wherever it is called (E3820).
- **Everything.** After `eval`, `instance_eval`, `binding`, `load`, a `require` of a file that is no
  Ruby library, `send`, `alias`, `undef` or `prepend`, any name may hold anything: the reading ends
  there, with a note (E3820). It ends at an `exit`, `abort` or `raise` that Ruby reaches, too.
- **The database unit.** After a `dbu` call the reader does not read, every length written as an
  integer is refused. (`dbu = x` in a script only makes a variable; `dbu(x)` sets the unit.)

A name assigned only in a branch that is not taken reads as `nil`, as in Ruby. A refused `connect`
or `clear_connections` in an LVS script leaves the connections named above and below it: the
netlist is then not the script's, and the refusal says so.

## Values

| Script | Meaning |
|---|---|
| `0.14`, `0.14.um`, `140.nm` | A length in micrometres. |
| `140` | An integer length is database units: 140 at 1000 units per micrometre is 0.14 µm. |
| `1.dbu` | One database unit. |
| `0.05` as an area, `with_area(0, 50)` | A float area is µm², an integer area database units squared. |
| `min .. max` | As a filter's bounds: `min` included, `max` not. |

## Layers

| Script | GPurify |
|---|---|
| `input(l, d)`, `polygons(l, d)`, `input("l/d")`, `source.polygons(l, d)` | `layer x = gds(l, d)`. `input(l)` is datatype 0. A layer by name is refused. |
| `a & b`, `a \| b`, `a + b`, `a - b`, `a ^ b`, `a.and(b)`, `.or`, `.join`, `.not`, `.xor` | `and`, `or`, `not`, and `(a not b) or (b not a)`. |
| `.sized(d)`, `.size(d)`, `.sized(dx, dy)` | `.sized(d)`, `.sized(dx, dy)`. A sizing mode is refused. |
| `.interacting`, `.not_interacting`, `.inside`, `.outside`, `.covering`, `.not_covering` | The same selection. |
| `.not_inside(o)` | `x not x.inside(o)`. |
| `.overlapping(o)`, `.not_overlapping(o)`, `.not_outside(o)` | `.overlapping(o)`, `.outside(o)`, `.overlapping(o)`. |
| `.holes`, `.extents`, `.rectangles`, `.non_rectangles`, `.squares`, `.non_squares` | The same. |
| `.with_area(min, max)`, `.with_bbox_max`, `.with_bbox_min` | The same, bounds `>= min, < max`; one value is `==`; `nil` leaves a side open. |
| `.without_area(...)` and the other `without_` filters | `x not x.with_area(...)`. |
| `.merged`, `.merge`, `.clean`, `.dup` | The layer itself: GPurify layers are merged. |
| `.edges` | `.edges()`. |
| `e.with_length(min, max)`, `e.without_length` | `.with_length(>= min, < max)`, and the rest. |
| `e.with_angle(0)`, `e.with_angle(90)` | `.horizontal()`, `.vertical()`. Other angles are refused. |
| `e & l` | `e.inside_part(l) or (e and l.edges())`: KLayout keeps the parts on the boundary. |
| `e - l`, `e.inside_part(l)` | `e.outside_part(l)`, `e.inside_part(l)`. |
| `e.outside_part(l)` | `e.outside_part(l) or (e and l.edges())`: KLayout keeps the parts on the boundary. |
| `e.extended(b, e, o, i)`, `.extended_out(d)`, `.extended_in(d)` | `.extended(begin: b, end: e, out: o, in: i)`. |

## Checks

A check is written as a rule by the `output` that ends its chain. The output's category is the
rule id, each character a rule id cannot hold written `_`; its description is the rule's comment.
A category written twice gives `cat._2` for the second.

| Script | GPurify rule |
|---|---|
| `l.width(d)` | `width(l) >= d` |
| `l.width(d, projection)` | `width(l.edges()) >= d` |
| `l.space(d)` | `space(l) >= d` and `notch(l) >= d` as `cat.notch`: KLayout's space includes notches. |
| `l.space(d, projection)` | `facing_space(l.edges()) >= d` |
| `l.notch(d)`, `l.isolated(d)` | `notch(l) >= d`, `space(l) >= d` |
| `a.separation(b, d)` | `space(a.edges().outside_part(b), b.edges().outside_part(a)) >= d`: the edges where the layers overlap face nothing. `a.separation(a, d)` is `space(a)` and `notch(a)`. |
| `a.separation(b, d, projection)` | `space(a, b, projection) >= d` |
| `outer.enclosing(inner, d)` | `enclosure(inner, outer, euclidean_outer) >= d` |
| `inner.enclosed(outer, d)` | `enclosure(inner, outer, euclidean) >= d` |
| `....enclosing(inner, d, projection)`, `enclosed(outer, d, projection)` | `enclosure(inner.edges().inside_part(outer), outer) >= d` |
| `a.overlap(b, d)` | `overlap(a, b) >= d` |
| `l.ongrid(g)` | `off_grid(l; pitch: g)` |
| `.with_angle(0 \| 90)` after a projection `width` or `space` | The check's edges along that axis. |
| `.polygons.without_area(0)` after a projection `enclosing`, `enclosed` or `separation` | The same rule: it drops only touching pairs. |
| `.output("cat", "text")` | The text is the rule's comment. A `#{...}` in it stays as written; one in the category is refused (E3801). |
| `.forget` | Nothing: it frees memory. |
| `l.output("cat")` of a polygon layer | `forbidden(l)` |
| `e.output("cat")` of an edge layer | `forbidden(e.extended(out: 1 database unit))`: each edge as a thin box beside it. |

A check option other than `euclidian` and `projection` (`whole_edges`, `square`,
`two_opposite_sides_allowed`, a shielding or property option), an `angle_limit` other than 90, and
a method on a check's edge pairs other than these (`.edges`, `.first_edges`, `.polygons.not(...)`)
are refused.

## LVS scripts

| Script | GPurify |
|---|---|
| `labels(l, d)` | A text layer. |
| `connect(a, b)` | `connect conductors [a, b]` and `connect via (a and b) [a, b]`. |
| `connect(l, text)` | `connect label text names l`. |
| `extract_devices(mos4("m"), { "SD" => sd, "G" => g, "P" => p, "W" => w })`, `mos3` | `device mos g model "m" terminals [p, sd, sd, w]`; `mos3` has no bulk. |
| `schematic`, `compare`, `align`, `report_lvs`, `target_netlist`, `netlist.*` | Noted (N3851): the run reads its reference netlist and writes its reports itself. |
| `connect_global`, `connect_implicit`, `same_nets`, `same_circuits`, `same_device_classes`, `tolerance`, `blank_circuit`, `max_res`, `max_caps` | Refused (E3804): GPurify's LVS has no control for them. |
| `extract_devices` of any other class (`resistor`, `capacitor`, `diode`, `bjt3`) | Refused (E3804). |

## Codes

The codes are the rule-deck languages' ([SVRF, PVL and PXL](svrf.md#codes)), with four of the
script's own:

| Code | Meaning |
|---|---|
| E3820 | A Ruby construct outside the DSL's call chains: `def`, `class`, a block, a loop, a hash, a lambda, a multiple assignment. |
| E3821 | A method, function or keyword the reader does not lower. |
| E3822 | A condition the reader cannot evaluate; neither branch is read. |
| E3823 | A check's edge pairs used other than as an output. |

## What it was checked against

Values and branches are checked against Ruby: `tests/ingest/foreign/klayout/values.zig` writes 600
random scripts in the forms above with statements the reader refuses mixed in, KLayout runs them,
and every rule of each translation must be one KLayout ran exactly once, with the same check, limit
and layers.

| Script | Source | Licence |
|---|---|---|
| sky130A_mr.drc | sky130_klayout_pdk (pinned in tests/foundry/pdks.tsv) | GPL-3.0: only run, never copied |
| freepdk45.lydrc | OpenRAM (pinned in tests/xcheck/svrf_sources.tsv) | BSD-3-Clause |
| asap7.lydrc | tests/fixtures/asap7 | BSD-3-Clause |
| gf180mcu.drc | gf180mcu_fd_pv (pinned in tests/foundry/pdks.tsv) | Apache-2.0 |
| ihp-sg13g2.drc, sg13g2_maximal.drc | IHP-Open-PDK (pinned in tests/foundry/pdks.tsv) | Apache-2.0 |

For each script, the statements left out or noted are held line by line to a recorded list
(`tests/xcheck/klayout_<deck>.notes.tsv`), and the translation reads back through GPurify's own
deck parser and prints back to the same tables.

The sky130, FreePDK45 and ASAP7 translations are run by GPurify and compared rule by rule with the
script itself run by KLayout, on the PDK's own layouts and on a seeded random layout of
rectangles on every drawn layer (`tests/xcheck/klayout_<deck>.tsv`). Markers are compared by
place: each GPurify violation point must lie in one of KLayout's marker boxes for the category,
and each cluster of touching KLayout boxes must hold a GPurify point. A row that differs on some
layout says why in its note, and each such layout is a line of
`tests/xcheck/klayout_<deck>.differences.tsv`.

Measured on 22 Dec 2026 (rows are the script's output categories):

| Script | Agree (with markers on some layout) | Differ | Not translated |
|---|---|---|---|
| sky130A_mr.drc | 147 (89) | 11 | 109 |
| freepdk45.lydrc | 72 (66) | 5 | 80 |
| asap7.lydrc | 103 (38) | 6 | 149 |

The differences, each named in its row:

- A projection separation: GPurify reports overlapping or abutting shapes at 0, KLayout never does
  (POLY.5, IMPLANT.1, IMPLANT.2, ACTIVE.WELL.S.4, GCUT.*, SDT.GATE.S.2). These are false
  violations, on clean cells too: check the rule on your layouts before you use it.
- A pair of edges at a right angle beside a crossing of two layers: GPurify reports it, KLayout's
  separation skips angles of 90° and more (CONTACT.6, hvtr.2, licon.13, MR_capm.SP.3,
  MR_cap2m.SP.3).
- Shielding: KLayout's `space` skips a pair with a third edge between them (METAL9.2,
  MR_rpm.SP.1, MR_met5.SP.1, pad.2). lvtn.2 is the same gap across a third rectangle, met because
  GPurify measures each drawn rectangle.
- One report per shape or pair: GPurify gives the narrowest place, KLayout every place (V1.W.1,
  difftap.3, hvi.1).
- MR_capm.SP.2 has one more GPurify point, at the far edge of a shape already reported. V0.S.1's
  second output is refused.

Run as they are, the gf180mcu and IHP scripts give no rule. gf180mcu.drc loads its rule files through
Ruby (`Dir`, `load`) into a registry of blocks; ihp-sg13g2.drc includes its rule files, which are
read, but takes every layer from a function it defines (`get_polygons`) and every value from a JSON
file. Both are refused by name, with each statement that depends on them.

## Limits

- Only the forms in the tables are translated. Everything else is refused by name with its line,
  among them: the universal DRC (`.drc(...)`), `corners`, `with_angle` on polygons, `snap`,
  `with_holes`, `with_perimeter`, `width` and `space` with `square`, every rectangle error filter,
  edge-pair post-processing other than the forms above, `layout(...)` and cell selections,
  `labels` in a DRC script, and every Ruby construct around the DSL.
- `a.separation(b, d)` measures across the edges that face away from both layers; KLayout also
  reports shapes that touch, at a distance of 0. `a.separation(b, d, projection)` reports
  overlapping shapes at 0, where KLayout's separation never does. The ledgers name each place.
