use reference/lvs/extraction.txt
entry How a mismatch is reported
expect 2
file example.deck of reference/lvs/README.md The example deck block 0
file inv_extra.spice block 0
layout inv.gds
cell TOP
place INV 0 0
text met1_label 1000 3600 VSS
text met1_label 1500 4200 A
text met1_label 1500 4800 Y
text met1_label 3500 5400 VDD
