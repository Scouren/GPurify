# Parasitic database (GPDB)

`gpurify pex <layout> --deck <deck> --format gpdb > design.gpdb` writes the nominal network and
every process corner's network into one binary file. The format is open: this page states every
byte, so a reader in any language needs nothing else. GPurify reads it back with
`extract.gpdb.readInto`, and a file written and read back gives every network's columns byte for
byte.

## Layout

Every integer and float is little-endian, and nothing is padded.

| Field | Type | Meaning |
|---|---|---|
| magic | 4 bytes | `GPDB` |
| version | u32 | 1, or 2 for a file with notes |
| net count | u32 | One per layout net, numbered from 0 |
| net names | per net: u32 length, then the bytes | The net's label; length 0 for an unlabelled net |
| network count | u32 | The nominal first, then each corner in deck order |
| networks | per network, below | |
| note count | u32 | Version 2 only |
| notes | per note: u32 length, then the bytes | Version 2 only: what every network leaves out |

Each network:

| Field | Type | Meaning |
|---|---|---|
| name | u32 length, then the bytes | `nominal`, or the corner's name |
| temperature | f64 | The state's temperature in K; NaN when the deck states none |
| node count `N` | u32 | |
| element count `E` | u32 | |
| `node_net` | `N` × u32 | Each node's net |
| `node_layer` | `N` × u16 | Each node's deck layer number |
| `from` | `E` × u32 | Each element's near node |
| `to` | `E` × u32 | Each element's far node; `0xFFFFFFFF` for ground |
| `kind` | `E` × u8 | 0 resistance, 1 capacitance to ground, 2 coupling capacitance, 3 inductance, 4 mutual inductance, 5 substrate resistance |
| `value` | `E` × f64 | Ω for a resistance, fF for a capacitance, pH for an inductance |

A net's nodes are one run of rows, nets ascending, and the elements are sorted by near node, as
the SPEF, DSPF and SPICE writers read them. A reader refuses a file with another magic or
version, a count that runs past the end of the file, a node past its network's node count, a net
past the net count, an unknown kind, or bytes after the last field.

The notes are there when the deck states `pex <layer> sheet unstated`: one line per such layer,
and one per net only it joins. A net on such a layer has more capacitance than its elements add
up to, so a reader that knows version 1 only refuses the file rather than miss that.

## Example

A layout with nets `a` (labelled) and one unlabelled net, whose nominal network at 300 K is one
node of `a` on layer 5 with 2 fF to ground, is these 75 bytes:

```text
47 50 44 42                    GPDB
01 00 00 00                    version 1
02 00 00 00                    2 nets
01 00 00 00 61                 "a"
00 00 00 00                    unnamed
01 00 00 00                    1 network
07 00 00 00 6e 6f 6d 69 6e 61 6c   "nominal"
00 00 00 00 00 c0 72 40        300.0 K
01 00 00 00 01 00 00 00        1 node, 1 element
00 00 00 00                    node_net: 0
05 00                          node_layer: 5
00 00 00 00                    from: node 0
ff ff ff ff                    to: ground
01                             kind: capacitance to ground
00 00 00 00 00 00 00 40        2.0 fF
```

## Status and limits

Implemented. The nominal stack and every `corner` are written; sensitivity ends are not, and
neither are a run's `pex_reduce pi` models or its device terminals. `-o` is refused with
`--format gpdb`: the corners are already in the one file.
