# Connectivity

The `connect` statements say which layers carry current and how they join, so GPurify can build
the layout's nets. LVS, ERC, PEX and the net-aware DRC rules all read these nets, and they name
them by the text labels in the layout.

```text
connect conductors [<layer>, ...]
connect touch_within_layer
connect via <cut layer> [<layer>, <layer>]
connect via <cut layer> [<upper>, <lower>, <lower>, ...]
connect soft_via <cut layer> [<upper>, <lower>]
connect global <layer>
connect label <text layer> names <layer>
```

![The tutorial layout: met1 wire A joined to a met2 strap through a via1 cut, labelled A; met1 wire B, labelled B, crossed by the strap with no via, so it stays a separate net](../../diagrams/deck-connectivity-1.svg)

## Conductors

`connect conductors [...]` lists the layers whose shapes carry a net. Only a shape on a conductor
(or a global layer) is on a net. A deck may write several `connect conductors` lines; they add up.

A derived layer can be a conductor, and usually is: the source and drain diffusion is
`diff not poly`, not `diff`. An edge layer cannot, nor a layer selected by net
([Selection by net](layers.md#selection-by-net)): the nets are made from the layers every
`connect` line names, so none of them may depend on the nets (E3601).

## Touching shapes

`connect touch_within_layer`, written once, joins shapes on one conductor layer that touch or
overlap, a shared corner point included.

> [!WARNING]
> Without `connect touch_within_layer`, two touching shapes on one conductor are two nets unless a
> via joins them. A wire drawn as two abutting rectangles is then an open. Every shipped deck
> states the line.

## Vias

`connect via <cut> [<a>, <b>]` joins a shape on `a` and a shape on `b` wherever a shape on the cut
layer shares a point with both. The cut itself is on no net. Write one line per cut layer and
layer pair; a cut layer that joins different pairs in different places (a contact landing on
diffusion or on poly) gets one line for each pair.

```text
connect via licon [diff_active, li]
connect via licon [poly, li]
connect via mcon  [li, met1]
```

Both joined layers are conductors or global layers: a shape on any other layer is on no net, so
the via joins nothing there.

### Via stacks

`connect via <cut> [<upper>, <lower>, <lower>, ...]`, with three layers or more, is one cut that
joins the first layer to each of the others in turn, and a lower layer listed earlier shields the
ones after it: the cut joins `upper` to a lower layer only where it lies outside every lower layer
listed before that one. A contact that lands on gate poly over diffusion then reaches the poly and
not the diffusion under it:

```text
connect via cont [met1, poly, diff]
```

The shield is by area. A cut that lies partly on poly and partly on bare diffusion joins met1 to
both, as the two pairwise lines would. Where no two of the lower layers overlap, the stack and its
pairwise lines give the same nets. A layer appears in a stack once. GPurify reads the stack as one
pairwise via per lower layer, each through the part of the cut outside the earlier lower layers,
so every check that reads nets sees the same joins (see
[LVS-007](../lvs/extraction.md#lvs-007-via-stacks-with-shielding)).

### Soft vias

`connect soft_via <cut> [<upper>, <lower>]` joins one way. Each piece of the lower side (a net
of the layout as the other `connect` lines make it, through any layers it joins) takes the net
of one upper shape that reaches it through the cut, and no two upper nets are joined through it.
A well tapped from two supply straps then belongs to one of them, and the straps stay two nets:

```text
connect soft_via tap [met1, pwell]
```

**Which net wins.** The net whose cut into the piece lies leftmost, then lowest: the least left
edge of the cut's box, then the least bottom edge. Two nets on one cut box go to the net whose
first shape comes first. Where only one net reaches a piece, the soft via joins as `connect via`
does.

**The soft check.** A piece two nets or more reach is a conflict. LVS reports each as one
`lvs.soft_conflict` row, measured the nets reaching it against 1, on the piece's shape under the
winning cut and naming the first losing net's upper shape (`lvs soft_check upper` puts it on that
upper shape instead, naming the winner's), and `lvs abort_on_soft_check` stops the comparison on
one (see [LVS controls](lvs-controls.md#soft-connections)).

**Soft substrate pins.** The lower layer may be a global layer: the substrate then takes one tie's
net, the leftmost, and a device terminal on it (a bulk) is on that net; the other ties stay apart.

```text
connect global psub
connect soft_via psub_tie [met1, psub]
```

Write exactly two layers, upper first, two different ones, each a conductor or a global layer. A
cut layer is soft or two-way, never both. ERC's `soft_connection` takes soft vias out with the
soft layers. A deck stating one compares flat under `lvs hierarchical`, the winner being decided
across the whole layout, and refuses PEX: the resistor network joins every via both ways.

## Global nets

`connect global <layer>` makes every shape on the layer one net, however many there are and
wherever they lie. This is the substrate: a well tap reaches it through a via like any other cut.

```text
connect global psub
connect via psub_tie [ptap, psub]
```

A global layer is net-only. It carries no modelled current and no parasitics, so neither it nor a
via into it needs a `pex` line. It cannot also be listed in `connect conductors`. A device terminal
can name it, as a diode's anode on the substrate does.

## Labels

`connect label <text layer> names <layer>` names nets from the layout's text: a text on the text
layer names the net of the shape on `<layer>` it sits on, its edge included. The text layer is a
drawn layer, since only a GDS layer carries text records, and the named layer is a conductor or a
global layer. A text layer may be the conductor's own layer, and one conductor may take names from
several text layers:

```text
connect label met1       names met1
connect label met1_label names met1
connect label met1_pin   names met1
```

A text on a label layer that lies on no shape of the layer it names names nothing. The run goes on
and reports it as `lvs.unplaced_label`, a warning with the text, the layer, the place and the cell
([LVS-001](../lvs/extraction.md#lvs-001-port-and-label-consistency)). A text layer may name several
layers, one row each; the first row whose layer has a shape under the text wins.

A global layer is one net everywhere, so a text that names one and lies on no shape of any layer its
rows name still names that net. It is unplaced only when the layout has no shape on the global layer.
The `sky130` deck names its substrate this way, after the isolated p-well inside a deep n-well:

```text
connect label pwell_label names pwell_iso
connect label pwell_label names psub
```

LVS, SPEF and the intent file all refer to nets by these names. A net with no label is
`n<number>` in every netlist `pex` writes.

**One name on two nets** that the layout does not join is an open. LVS reports it as
`lvs.label_conflict`, as a warning when the name is a must-connect name (see
[LVS controls](lvs-controls.md#must-connect-nets)).

**Two names on one net** is a short between them. Every run reports it as
`lvs.net_seed_conflict`, followed by `lvs.short_path`: the fewest shapes that join the two
labelled ones, one row per step from shape to shape. A via joins the shapes it lands on and is no
step itself.

## Example

```text
grid 5nm
layer met1       = gds(10, 0)
layer via1       = gds(11, 0)
layer met2       = gds(12, 0)
layer met1_label = gds(10, 5)

connect conductors [met1, met2]
connect touch_within_layer
connect via via1 [met1, met2]
connect label met1_label names met1
```

In this layout, a met2 strap and two vias join a wire labelled `A` to a wire labelled `B`:

```sh
gpurify erc conn.gds --deck conn.deck
```

```text
rules:
  lvs.net_seed_conflict: ran, examined 2 shapes, found 1 violations
  lvs.short_path: ran, examined 1 shapes, found 2 violations
...
violations: 11
  lvs.net_seed_conflict error layer met1 at (0 nm, 0 nm) measured 2 against limit 1 on shape 0 and shape 1 labels A and B
  lvs.short_path error layer met1 at (0 nm, 0 nm) measured 1 against limit 2 on met1 shape 0 and met2 shape 0 labels A and B
  lvs.short_path error layer met2 at (1750 nm, -200 nm) measured 2 against limit 2 on met2 shape 0 and met1 shape 1 labels A and B
...
```

The net holds 2 names where 1 is allowed. The short path runs from wire A (`met1 shape 0`) to the
met2 strap (`met2 shape 0`) and from the strap to wire B (`met1 shape 1`). The [LVS checks](../lvs/README.md) page
describes each of these reports.
