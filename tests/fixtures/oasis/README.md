# OASIS fixtures

For `tests/ingest/oasis/` (the OASIS reader, writer and edit) and
`tests/gpurify/oasis/klayout.zig` (the KLayout comparison).

- `records/*.oas`: hand-built probes, one construct each: every record type,
  point-list type, path extension scheme, repetition type, real form, modal
  rule, name-table form (implicit and explicit reference numbers, names used
  before their table, offsets in `START` and in `END`), `CBLOCK`, `PAD`,
  `XNAME`, properties, and `END` with CRC32 and CHECKSUM32. Written by
  `python3 gen.py .` here, every byte spelled from SEMI P39 in `gen.py`, not
  by GPurify's encoder.
- `records/klayout.txt`: what KLayout 0.30.12 reads from each probe, the
  golden the reader is compared with, made by
  `for f in records/*.oas; do klayout -b -rd files=$f -r dump.rb; done`.
- `refused/*.oas`: probes GPurify refuses (also from `gen.py`); the error
  and record each is refused with are in `tests/ingest/oasis/records.zig`.
- `klayout/<stem>.<mode>.oas`: KLayout 0.30.12's OASIS of three GDSII
  fixtures (`../_source/conformance.gds`,
  `../asap7/NAND2x1_ASAP7_75t_R.gds`, `../pex_spice/diffpair.gds`) in four
  save modes, made by
  `klayout -b -rd src=<gds> -rd dst_dir=klayout -r convert.rb` (the modes are
  listed in `convert.rb`).

Regenerate the probes and the golden together; a golden that disagrees
with KLayout is wrong, not KLayout.
