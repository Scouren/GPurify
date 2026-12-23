# Layers

Every rule, connection and device in a deck reads layers. A drawn layer is a GDS layer and
datatype from the layout; a derived layer is computed from other layers with Boolean operators and
operations. This page lists both, and every operation's exact result.

## Drawn layers

```text
layer <name> = gds(<layer>, <datatype>)
```

A drawn layer takes every shape and text the layout has on that GDS layer and datatype. Both
numbers are bare whole numbers from 0 to 65535.

```text
layer met1       = gds(10, 0)
layer met1_label = gds(10, 5)
```

Declare each GDS layer and datatype once. To use one layer under a second name, derive it
(`layer metal1 = met1.sized(0nm)`) rather than declaring the pair twice.

A shape or text on a GDS layer the deck neither declares nor ignores refuses the layout. A layer
nobody wrote rules for cannot slip past every check this way. The error names every such layer at
once, how much is on it, a cell that draws it, and the lines that would accept it:

```text
error: layout chip.gds draws on 2 GDS layers the deck neither declares nor ignores
  gds(9, 1): 3 shapes and 0 texts, in cell LEAF and 1 more
  gds(63, 63): 1 shapes and 0 texts, in cell LEAF
No rule of the deck reads them. Declare each layer that carries a rule or a device; to drop one that carries neither, add to the deck:
  ignore gds(9, 1)
  ignore gds(63, 63)
```

## Ignored GDS layers

```text
ignore gds(<layer>, <datatype>)
```

`ignore` drops every shape and text on that GDS layer and datatype, as when a marker layer no rule
reads is in the layout. A pair is ignored once, and a pair cannot be both ignored and declared.

```text
ignore gds(81, 4)
```

## Layers with rules the deck lacks

```text
unwritten <id> <layer> rules ["<name>", ...]
unwritten <id> [<layer>, ...] devices ["<name>", ...]
```

A deck often declares a layer before it holds every rule that belongs to it: a fuse marker whose
rules nobody wrote yet, or a bipolar marker no `device` line recognises. `unwritten` says so. When
a layout draws one of the layers, the run reports the line as `refused` and names what it left
out, so the report does not read as clean:

```text
unwritten efuse.unwritten efuse_mk rules ["EF.01", "EF.02"]
unwritten efuse.unrecognised efuse_mk devices ["efuse"]
```

```text
rules:
  efuse.unwritten: refused (the layout draws efuse_mk, and the deck checks none of EF.01, EF.02), examined 0 shapes, found 0 violations
```

A `rules` line is reported by a DRC run. A `devices` line is reported once, by the first of ERC,
LVS and PEX the run selects. A layout that draws none of the layers gets no row. The id is shared
with no rule and no other line, and the names are free text, usually the foundry's rule ids or model
names. A `rules` line names drawn layers. A `devices` line may also name a part of one, by `and`,
`not` or a shape selection, when the deck recognises some devices under a marker and not others:

```text
layer diode_other = diode_mk.not_interacting(antenna_diode)
unwritten diode.unrecognised diode_other devices ["schottky"]
```

Only the flat layout holds a derived layer's shapes, so ERC under such a line runs flat.

A refused line fails the run, as a refused rule does. To accept the region as it is, leave the
line out with `--skip-rule <id>`: the report then says `not selected`. A `--recipe` and
`--early-rules` hold rules alone, so they leave every line out.

## The die boundary

```text
boundary <layer>
```

`boundary` names the drawn layer whose shapes outline the die, at most once. The extent of its
shapes is what the ERC density rules divide by, what the substrate network spans and the area
`lib` reports. Without a `boundary` line, or with nothing drawn on that layer, the die is the
extent of every drawn layer. A DRC density rule names its own boundary layer as an argument (see
the [DRC checks](../drc/README.md)).

```text
layer prBoundary = gds(235, 4)
boundary prBoundary
```

## Derived layers

```text
layer <name> = <expression>
```

A derived layer combines earlier layers with `and`, `or` and `not`, and with operations written
after a `.`. A derived layer needs at least one operator or operation: `layer copy = met1` is an
error.

| Operator | Result |
|---|---|
| `A and B` | The area both `A` and `B` cover |
| `A or B` | The area either covers |
| `A not B` | The area of `A` that `B` does not cover |

Operators apply left to right, so `met1 or met2 not blockage` is `(met1 or met2) not blockage`.
Use parentheses to group differently. Operations bind to the layer or parenthesised group just
before them, and chain left to right:

```text
layer ngate       = poly and diff and nsdm
layer diff_active = diff not poly
layer m12         = (met1 or met2) not blockage
layer huge_met1   = met1.sized(-1.5um).sized(1.5um)
layer tap_gate    = poly.interacting(tap).not_interacting(licon)
```

![Five panels: met1 and met2 as drawn; their overlap for and; their union for or; met1 outside met2 for not; met1 grown by d on every side for sized](../../diagrams/deck-layers-1.svg)

Wherever a rule or another statement takes a layer, it can take an expression instead:
`forbidden(licon and poly)` is the same as declaring `layer x = licon and poly` and naming `x`.

### How shapes are read

Before an operation or a check reads a layer, the shapes that touch or overlap on it count as one
shape. Shapes that meet only at a corner point are one shape too, joined there by a neck of width
0. Space does not pass through such a corner, so a ring closed only at a corner encloses a hole.
A hole pinched at a point is two holes, for the same reason. Every operation, every check and net
extraction read shapes this way, so `.with_holes`, `.holes()` and the `holes` column of a
[measure rule](measure.md) count the same holes.

### Operations on polygon layers

The selection operations keep or drop whole shapes and never cut one. In the layout below, met1
shape A lies inside a `sel` shape, B crosses its edge, C touches it from outside, D is apart, and
E holds the whole of a second, small `sel` shape.

![Eight panels on one layout of met1 shapes A to E and two sel shapes: interacting keeps A, B, C and E; not_interacting D; inside A; outside C and D; overlapping A, B and E; covering E; not_covering A, B, C and D](../../diagrams/deck-layers-2.svg)


| Operation | Result |
|---|---|
| `.sized(len)` | Every shape grown by `len` on all sides, square at the corners. A negative `len` shrinks, and a part no wider than twice the shrink disappears, so `.sized(-a).sized(a)` keeps the parts wider than `2a`. |
| `.sized(dx, dy)` | Every shape grown by `dx` left and right and by `dy` above and below. Both negative shrinks. One growing and one shrinking is an error; chain two `.sized` for that. |
| `.gaps(< len)` | The gaps narrower than `len` between the layer's shapes, and across a notch in one shape, as shapes. See [Gaps](#gaps). |
| `.gaps(L, < len)` | The gaps narrower than `len` between a shape of the layer and one of `L`. |
| `.interacting(L)` | The shapes that touch or overlap a shape on `L`. Sharing only a corner counts. |
| `.not_interacting(L)` | The shapes that do not. |
| `.interacting(L, lo, hi)` | The shapes that touch or overlap `lo` to `hi` shapes of `L`, counted after `L` merges. `.interacting(L, lo)` has no upper bound. `lo` is 1 or more. It takes no edge layer. |
| `.not_interacting(L, lo, hi)`, `.not_interacting(L, lo)` | The other shapes: those touching fewer than `lo` or more than `hi`. |
| `.inside(L)` | The shapes entirely covered by `L`. A shape may touch `L`'s boundary from inside. |
| `.outside(L)` | The shapes that share no area with `L`. A shape that only touches `L` is outside. |
| `.not_overlapping(L)` | The same as `.outside(L)`. |
| `.overlapping(L)` | The shapes that share area with `L`. Touching is not overlapping. |
| `.covering(L)` | The shapes that hold a whole shape of `L`, which may touch the holder's boundary from inside. |
| `.not_covering(L)` | The shapes that do not. |
| `.holes()` | Each hole, filled. A hole with an island in it is filled over the island. |
| `.extents()` | The bounding box of each shape. Boxes that overlap stay separate shapes until a check or another operation merges the layer. |
| `.corners(len)` | A square reaching `len` to every side of each point where a boundary, a hole's too, turns by exactly 90°, inward or outward and whichever way its edges run. A corner cut at 45° has none, and one that rounding to the grid leaves a fraction off 90° is not marked. Squares that overlap stay separate, as boxes do under `.extents()`. |
| `extent()` | One rectangle: the bounding box of every shape on every drawn layer of the checked top cell (KLayout's `extent`, Calibre's `EXTENT`). It has no receiver and names no layer; a GDS layer the deck does not declare does not count. Empty when nothing is drawn. Under `incremental`, a rule on a layer made from it runs on the whole layout, and under `lvs hierarchical` a deck with one compares flat. |
| `placements("pattern", ...)` | One rectangle per placement of a cell whose name matches one of the patterns, the top cell included: the bounding box of every shape on every drawn layer that placement holds, its own placements included. Boxes stay separate shapes, unmerged, so two placements of one cell are two boxes. Like `extent()` it has no receiver, and under `incremental` and `lvs hierarchical` it behaves as `extent()` does. A placement that holds nothing gives no box. |
| `.with_area(bounds)` | The shapes whose area, holes not counted, is within the bounds. |
| `.with_width(bounds)` | The shapes whose narrowest width, as the `width` check measures it, is within the bounds. A diagonal width is compared exactly: a 70.7 nm neck is `> 70nm`. |
| `.with_bbox_max(bounds)` | The shapes whose bounding box's longer side is within the bounds. |
| `.with_bbox_min(bounds)` | The shapes whose bounding box's shorter side is within the bounds. |
| `.with_holes(bounds)` | The shapes whose number of holes is within the bounds, whole numbers such as `>= 1`. A ring is one shape with one hole however it is drawn: as abutting pieces, or as one outline that runs in to the hole and back out. A shape in another's hole is a shape of its own, with its own holes. |
| `.with_rect(w x h)` | The shapes with room for an axis-aligned `w` by `h` rectangle, either way round, its edges allowed on theirs. Both sides are positive. |
| `.without_rect(w x h)` | The other shapes. |
| `.rectangles()` | The shapes that are one axis-aligned rectangle with no hole. Touching pieces that make one rectangle are one. |
| `.squares()` | The rectangles with equal sides. |
| `.non_rectangles()`, `.non_squares()` | The other shapes. Two rectangles that meet only at a corner are one shape, which is neither. |
| `.with_text(T, "pattern")` | The shapes holding a text on drawn layer `T` that matches the pattern, whichever cell draws the text ([`layout select_text_depth`](layout.md#selection-text-depth)). A text on a shape's edge counts. |
| `.without_text(T, "pattern")` | The shapes holding no such text. |
| `.with_text(T, "pattern", any_case)` | As `.with_text`, the pattern's ASCII letters matching either case (`"isolbox"` matches `ISOLBOX`). `.without_text` takes it too. |
| `T.texts_outside(L)` | Each text on drawn layer `T` that lies on no shape of `L`, neither on its material nor on its edge, as a box one grid unit across at the text. Every cell's texts are read, as for `.with_text`. |
| `.in_cells("pattern", ...)` | The shapes of a drawn layer placed under a cell whose name matches one of the patterns: the cell the shape is drawn in, or any cell above it, the top cell included. Shapes are taken as drawn, before they merge. |
| `.not_in_cells("pattern", ...)` | The other shapes of the drawn layer. With `.in_cells` of the same patterns, it splits the layer in two. |
| `.edges()` | The boundary of each shape, as an edge layer (below). |
| `.lele(mask: k, space: len)` | Mask `k` (1 or 2) of the layer split over two masks, shapes closer than `len` on different masks; masks 1 and 2 together are the layer. See [Decomposition](../drc/multi-patterning.md#decomposition). |
| `.sadp_mask(part, different: len, same: len, spacer: len, overlay: len)` | The `mandrel`, `gap`, `spacer` or `trim` of the layer's self-aligned double patterning split. See [Decomposition](../drc/multi-patterning.md#decomposition). |
| `.track_mask(horizontal \| vertical, alternate \| saqp, mask: k, pitch: len, offset: len)` | The parts of the layer on the tracks the scheme gives mask `k`. See [Decomposition](../drc/multi-patterning.md#decomposition). |
| `.track_cuts(horizontal \| vertical, pitch: len, offset: len, extension: len)` | The cut mask that ends the layer's lines on a track grid. See [Decomposition](../drc/multi-patterning.md#decomposition). |

The shape operations make new shapes. On a 3 µm by 2 µm ring with a 1 µm by 0.8 µm hole, and an
L-shaped wire, `.holes()` gives the hole alone, `.extents()` gives the two bounding boxes, and
`.edges()` with `.extended` gives one box per selected edge:

![Four panels: a met1 ring and an L shape as drawn; holes gives the ring's hole; extents gives each shape's bounding box; edges, horizontal, with_length at least 3 µm and extended 200 nm out gives a box outside each long horizontal edge](../../diagrams/deck-layers-3.svg)

**Bounds** are one or two comparisons, separated by a comma: `>=`, `>`, `<=`, `<`, or a single
`==`. For example `with_area(>= 1um2)`, `with_width(> 1um, <= 3um)`, `with_holes(== 0)`. At most one bound is on each
side, and bounds that nothing can satisfy are an error.

**Patterns.** In a text or cell-name pattern, `*` matches any run of characters and `?` one
character. Everything else matches itself, case included, and the pattern covers the whole text or
name. A cell-name pattern refuses `[`, `]`, `{`, `}` and `\`. A deck holds at most 64 `.in_cells`
and `.not_in_cells` operations, and at most 64 `placements` operations.

`.with_rect` and `.without_rect` refuse a layer with an edge that is neither horizontal nor
vertical: the rules reading such a layer report `refused`.

### Gaps

`.gaps(< len)` draws what `space` and `notch` measure: two boundary parts that face each other
across empty space, closer than `len` in a straight line. A gap of exactly `len` is not drawn.

- Between two sides that face each other, the gap is the box between the stretches that face.
- Between two corners it is the box the corners span. Two corners level with each other span no
  box, and give the line between them, one grid unit wide to each side.
- Where a side is slanted, it is the quadrilateral of the parts of the two sides that are nearer
  than `len` to the other, its corners rounded to the grid.
- Shapes that touch, overlap or meet at a corner have no gap there, where `space(a, b)` reports
  them at 0. The one exception is a wedge: two sides that meet or cross with less than 90° of empty
  space between them have that space, as far out as they are nearer than `len`.

What else lies between the two shapes makes no difference, and gaps that touch or overlap are one
shape. A corner of a shape that faces another corner of the same shape is a gap too, which `notch`
does not read.

```text
layer near   = met1.gaps(< 200nm)
rule marked forbidden(near.interacting(marker))
rule crowd  forbidden(met1.interacting(near))
```

`marked` finds every gap under 200 nm that reaches a marker, and `crowd` every shape with a
neighbour, or a notch, that close.

### Selection by net

A conductor's shapes can be selected by the net they are on. These layers are derived after net
extraction, from the nets the `connect` statements make
([Connectivity](connectivity.md)), and every rule can read them.

| Operation | Result |
|---|---|
| `.nets("pattern", ...)` | The shapes of the layer on a net one of whose names matches one of the patterns. A net's names are the texts of the labels on it (`connect label`); a net with no label matches no pattern, `"*"` included. |
| `.not_nets("pattern", ...)` | The other shapes of the layer, those on unnamed nets included. With `.nets` of the same patterns, it splits the layer in two. |
| `.nets_touching(L)` | The shapes of the layer on a net one of whose shapes, on any conductor or global layer, shares a point with a shape of `L`. Sharing only a corner counts. |
| `.nets_not_touching(L)` | The other shapes of the layer. |
| `.supply_nets()` | The shapes of the layer on a net one of whose names is an `lvs supply` name, exactly ([LVS controls](lvs-controls.md)). |
| `.signal_nets()` | The other shapes of the layer, those on unnamed nets included. |

The layer before the dot is a layer `connect conductors` or `connect global` lists; shapes are
taken as drawn, before they merge, as `.in_cells` takes them. Net-name patterns are written as
text patterns are (above), and refuse `[`, `]`, `{`, `}` and `\`.

```text
layer vdd_m1  = met1.nets("VDD", "VPWR*")
layer pad_net = met2.nets_touching(pad)
layer supply  = met1.supply_nets()
rule vdd.w width(vdd_m1) >= 1um
```

A layer selected by net, and every layer made from one, takes an id after every other derived
layer, whatever order the deck declares them in. Extraction reads the layers the `connect` and
`device` statements name, so those may not be selected by net, and a deck that names one there is
refused. A run that does not extract (the Liberty and system flows, incremental DRC) leaves these
layers empty and marked, and a rule reading one reports `refused`. So does a rule on a selection by
name that a label on no shape (`lvs.unplaced_label`) matches when no other label has its text: the
net it was to name is unknown. Under
`hierarchy hierarchical`, a rule reading one runs flat.

| Code | Refused |
|---|---|
| E3601 | A `connect` or `device` statement naming a layer selected by net, or made from one. |
| E3602 | A selection by net on a layer that carries no net: not a conductor or global layer. |
| E3603 | `.nets_touching(L)` or `.nets_not_touching(L)` where `L` is itself selected by net. |
| E3604 | `.supply_nets()` or `.signal_nets()` in a deck with no `lvs supply` names. |

### Edge layers

`.edges()` turns a polygon layer into an edge layer: the boundary segments of its shapes, each
knowing which side its shape was on. Edge layers combine only with edge layers, and a check takes
one only where its check page says so; every other check refuses it.

| Operation | Result |
|---|---|
| `E and F` | The parts of `E` that coincide with an edge of `F`, whichever side each shape is on. The edges where two layers butt are `A.edges() and B.edges()`. |
| `E not F` | The parts of `E` that do not coincide with `F`. |
| `E or F` | Both, with the shared parts once. |
| `.inside_part(L)` | The parts of each edge strictly inside polygon layer `L`. |
| `.outside_part(L)` | The parts of each edge strictly outside `L`. A part on `L`'s boundary is in neither. |
| `.interacting(L)` | The whole edges that touch or lie in a shape on `L`. |
| `.not_interacting(L)` | The whole edges that do not. |
| `.with_length(bounds)` | The edges whose length is within the bounds. |
| `.horizontal()`, `.vertical()` | The edges running along that axis. |
| `.extended(begin: len, end: len, out: len, in: len)` | A box round each edge, as a polygon layer, one box per edge and not merged: the edge lengthened by `begin` before its start and `end` past its end, and widened by `out` away from its shape and `in` into it. |

An edge runs with its shape on its left, counter-clockwise round the shape, so `begin` is at the
corner the edge leaves. In `.extended`, write the four parts in that order. Each is 0 or more, and
`out` or `in` is above 0.

```text
layer butt    = nsdm.edges() and psdm.edges()
layer m1_long = met1.edges().with_length(>= 1um)
layer m1_end  = met1.edges().vertical().extended(begin: 0nm, end: 0nm, out: 50nm, in: 0nm)
```

### Angled edges

Layer operations take edges at any angle, as GDSII writes a curve: vertices on the grid, edges
between them. Results keep their vertices on the grid.

- Where two edges cross between grid points, the crossing is rounded to the nearest grid point,
  and every edge passing within that point's grid square is bent through it. Rounding moves a
  boundary less than half a grid unit along each axis and creates no new crossing. KLayout rounds
  the same way, except at two 45° edges meeting at a half-grid point: GPurify replaces that vertex
  with a one-unit step between the two nearest grid points, so the two tools differ inside that
  one-unit square.
- `.sized(len)` moves a 45° edge by `len` in x and in y, which is `len·√2` along its normal, so
  every result stays on the grid. KLayout moves every edge `len` along its normal, so the two
  differ on angled edges.
- `.sized(d, 0)` and `.sized(0, d)` are KLayout's one-axis sizing exactly: KLayout too moves every
  edge not along the axis by `d` along it (a Minkowski sum with a segment), so a chain of one-axis
  steps, as gf180mcu's deck writes its wide metal, gives the same shapes in both tools. They differ
  where a one-unit step joins a vertical edge to a 45° edge: KLayout draws one slanted edge across
  it, GPurify keeps the step.
- `.with_length` measures an angled edge exactly, and `.inside_part` and `.outside_part` end a part
  at the last grid point inside it.

Which checks measure angled shapes is on each check page. A check that cannot measure one reports
the rule `refused` rather than guess.

## Example

```text
grid 5nm
layer met1       = gds(10, 0)
layer via1       = gds(11, 0)
layer met2       = gds(12, 0)
layer met1_label = gds(10, 5)

layer m1_no_via = met1.not_interacting(via1)
rule M1.NOVIA forbidden(m1_no_via)
```

On the layout of the [first-deck tutorial](../../tutorials/first-deck.md), wire B has no via:

```text
rules:
  M1.NOVIA: ran, examined 1 shapes, found 1 violations
violations: 1
  M1.NOVIA error layer m1_no_via at (0 nm, 600 nm) measured 200000 nm^2 against limit 0 nm^2 on shape 4
...
```

The derived layer holds wire B alone, 2 µm by 100 nm, and `forbidden` reports its whole area,
0.2 µm².
