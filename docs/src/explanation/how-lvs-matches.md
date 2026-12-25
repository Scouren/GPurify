# How LVS matches devices

LVS answers one question: do the layout and the reference netlist describe the same circuit? This page explains how GPurify decides, so that you can read a mismatch and know where to look. The checks themselves are listed under [LVS checks](../reference/lvs/README.md).

## Two circuits as two graphs

GPurify turns each side into a graph. Every device is a node, every net is a node, and every device terminal is an edge between the two. Each edge carries the terminal's role: a transistor's gate, its channel (source or drain), and its bulk where the deck extracts one.

On the layout side, the devices are the markers the deck's `device` lines recognise, and the nets are the shapes the `connect` lines join. On the reference side, they are the cards and nodes of the netlist's top subcircuit, with every subcircuit call below it expanded in place.

![An inverter's schematic beside its graph: device nodes M1 and M2, net nodes A, Y, VDD and VSS, edges marked gate and channel](../diagrams/how-lvs-matches-1.svg)

Two graphs describe the same circuit when you can pair every node of one with a node of the other so that every edge has a partner of the same role. Net names play no part in that definition. A layout and a reference that differ only in what their nets are called match.

## Reduction comes first

A layout and its schematic often draw the same circuit in different ways. A wide transistor is drawn as four fingers and written as one card with `nf=4`, or as one card with `m=4`. A resistor is drawn as two segments in series and written as one. Comparing such graphs node by node would report differences that are not real.

So, before pairing anything, GPurify reduces both sides by the same rules:

- Devices of one model with every terminal on the same nets merge in parallel. Transistor widths add, and other values follow the deck's topology policy.
- Transistors stacked through a net that nothing else touches, with one gate net, merge in series. Their lengths add.
- A card's `m` multiplies a transistor's width, or counts devices in parallel.

The report lists every merge under `lvs merges:`, so a paired device traces back to what was drawn. [Netlist reduction](../reference/lvs/reduction.md) gives every rule and its conditions.

## Pairing by refinement

GPurify pairs the two reduced graphs by partition refinement, the method of the Gemini LVS program (Ebeling, ICCAD 1988):

1. Every node starts in a class with the nodes that look alike from outside: devices by kind and model, nets all together, except nets the deck holds to a name (`lvs ports_by_name`, `lvs same_nets`).
2. In each pass, a node's signature is the classes of its neighbours, each with the role of the edge that reaches it. A class whose members' signatures differ splits.
3. Passes repeat until nothing splits. Each class then holding one node of each side is a pair.

Some circuits are symmetric: the two halves of a differential pair look alike from every node. Refinement stops with classes of two or more nodes per side, and no structure tells them apart.

Sizes may. GPurify first splits such a class of devices by size, and refines again: two devices whose sizes differ by more than the tolerance never pair, so each size is a class of its own. Values that lie within the tolerance of their neighbours stay together, however many there are. When the two sides hold different sizes, some pair has to disagree. GPurify then keeps the devices of a size one side has more of in one class with the size it lacks, and among the splits left it takes the one that makes the fewest pairs disagree. So a wrong width among a thousand like stages is one size mismatch, on the device that has it.

Next it looks at what hangs together. The nodes that have their partner are left out, the supplies most of all, and the rest falls into parts. Two nodes can only be partners when their parts hold as many nodes of every class, so a class is split by part. An inverter in a ring of 3 looks like one in a ring of 12 from up close, and this tells them apart. A pair may cut a part in two, so GPurify looks again when a trial does not fit, 64 times at most in one comparison.

What is left looks alike in wiring, size and part. GPurify pairs one node by trial and refines again. It keeps the trial when no class comes up short and every device pair it formed agrees on its parameters; otherwise it undoes the trial and tries the next candidate, up to eight. A mismatch reached after such a choice may be the choice's fault, and an `lvs note:` line then says that it is not proven. Candidates rank by closeness: for a device, its parameters; for a net, how well the diffusions of the transistors at its channel ends agree. Between equally close candidates, the reference net that the layout net's label names comes first.

That is the only place names matter. A layout label decides which of two interchangeable nets is which; it never forces a pairing that the wiring contradicts. The sky130 differential pair below shows the consequence. Its reference wires `M2`'s source to `outp` where the layout has `tail`:

```text
.subckt diffpair inp inn outp outn tail vss
XM1 outp inp tail vss sky130_fd_pr__nfet_01v8 W=2 L=0.5
XM2 outn inn outp vss sky130_fd_pr__nfet_01v8 W=2 L=0.5
.ends diffpair
```

```sh
gpurify lvs diffpair.gds --deck sky130 --reference dp_swap.spice
```

```text
violations: 0
lvs: match
```

Both circuits are two transistors that share one channel net, each with its own gate and its own other channel net. Rename the reference's `outp` as `tail` and its `tail` as `outp` and the two are identical, so they match. The labels `tail` and `outp` are only tie-breakers.

![Reference with M2's source on outp beside the layout with both sources on tail: the same graph with two nets renamed, paired as a match](../diagrams/how-lvs-matches-2.svg)

To make names count, add `lvs ports_by_name` to the deck. Each port of the reference's top subcircuit then pairs only with the layout net its label names. In the run above, `outp` and `tail` no longer fit, and the run reports a mismatch. Inside a cell whose inner nets carry no label, structure decides alone; that is what lets a schematic and a layout name their internal nets differently.

## What is compared exactly and what within a tolerance

Once two devices are paired, GPurify compares them.

Compared exactly:

- the device kind and model; two devices wired alike with different models are reported as `lvs.model_mismatch`;
- each terminal's net, by role: the paired device's gate must be on the partner of the reference gate's net. A transistor's source and drain are interchangeable unless the deck declares the model `lvs asymmetric`, and so are a resistor's two ends;
- the counts `m`, `nf` and `nfin`, which are whole numbers.

Compared within a tolerance: every other parameter the reference card states, such as `w`, `l`, `as`, `r` or `c`. Two values agree when the gap between them is at most the tolerance times the larger of the two. With the 2% tolerance most decks state, a 1 µm transistor agrees with a card of 1.02 µm (gap 0.02 µm, 2% of 1.02 µm is 0.0204 µm) and not with 1.03 µm. A deck's `lvs tolerance` for one parameter of one model adds an absolute part, and the two parts add up.

Not compared: a parameter the reference card leaves out, whatever the layout measures. A parameter the card states and the layout does not measure is reported as `lvs.undeclared_param`, never passed in silence. Where the deck extracts no bulk terminal for a model, the reference's bulks on that model's devices are dropped. This is decided per model, not per kind, so an `nmos` recognised without a bulk and an `nmosb` recognised with one can sit in the same layout.

## Where a difference shows up

Refinement alone would spread one error over the whole circuit. A net with one terminal too many no longer looks like its partner, a round later neither do the devices on it, and through the supplies everything follows. So when the netlists differ, GPurify pairs them a second time for the report. It starts from the devices and nets that nothing else resembles, and goes from each pair to its neighbours: two devices, or two nets, are paired when they alone hang on the same paired neighbours by the same terminals. Only what this leaves may pair with a difference in size, in model or in some of its connections: with the partner that hangs on most of the same neighbours. Pairs in conflict are then taken back once more and paired again from the rest. A name is a hint: it pairs two nets only when they look alike as well. A size or a model that only one side has is no difference to start with, so a netlist whose sizes are all wrong still pairs.

The report is made from this second pairing when it has fewer rows than the first.

The second pairing can also show that there is no difference. When it pairs every device and every net one to one, holds to every name the deck makes count, and no pair differs in anything, the circuits are the same by definition, and the verdict is `match`. The first pairing had then tried only some of the look-alikes. Anything less leaves the mismatch as it was.

Read a mismatch from the kind of difference it lists.

A parameter outside its tolerance is the most local report. The devices pair by their wiring, and only that pair is reported. In a chain of three inverters whose reference states 0.3 µm for the last pfet's length, the report names that one pair:

```sh
gpurify lvs chain3.gds --deck example.deck --reference chain3_l.spice
```

```text
lvs: mismatch, 1 discrepancy
...
violations: 1
  lvs.parameter_mismatch error layer pgate at (19450 nm, 0 nm) on shape 2: l is 1.5e-7 on layout pfet, 3e-7 on reference M6 (pfet)
```

The row's place is the layout's last pfet, drawn 0.15 µm long, which pairs with the last card and differs from it in `l`.

A wrong connection changes the circuit's shape. One terminal on the wrong net changes two nets: the net it should reach and the net it does reach. Both still pair by their other terminals, and so does the device. The terminal is reported once as `lvs.terminal_mismatch`, with both nets. Everything else pairs. So look at that terminal: the wrong connection runs between the two nets. A net that an open or a short leaves too many of on one side is `lvs.unpaired_net`.

![Two inverter chains: the reference's last pfet gate on n6, the layout's on n7; nets n6 and n7 marked as the two the gate is reported for](../diagrams/how-lvs-matches-3.svg)

A missing or extra device leaves its model's class one short on one side. It is reported as `lvs.unpaired_device`, and the nets it alone touched as `lvs.unpaired_net`. Where several devices of the model look alike, any one of them may be the one named.

A device of the wrong model, wired as its counterpart, is reported once as `lvs.model_mismatch` naming both models.

## Read more

- [LVS checks](../reference/lvs/README.md): what LVS needs, the verdicts and the report.
- [Comparison checks](../reference/lvs/compare.md): each kind of difference.
- [Equivalence, swappable pins and black boxes](../reference/lvs/equivalence.md): pins that swap, and how names seed the pairing.
- [LVS controls](../reference/deck/lvs-controls.md): every `lvs` statement in the deck.
