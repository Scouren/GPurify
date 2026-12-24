# The structures IHP's own unit cells lack for the ihp_sg13g2 ledger
# (tests/xcheck/ihp_sg13g2.tsv), drawn by xcheck.rb (mode=prepare,
# style=drawn): per rule one drawing that just passes and one that just
# fails, a grid step (5 nm) apart. The limits are those of the layout rule
# manual, and both decks give each structure's verdict: this file decides
# only what is drawn. Lengths are nm.
#
# `pair ids, pass, fail do |v| .. end` draws the block at both values.

layers(
  activ: [1, 0], activ_mask: [1, 20], activ_filler: [1, 22], gatpoly: [5, 0], gatpoly_filler: [5, 22], cont: [6, 0], nsd: [7, 0], nsd_block: [7, 21],
  metal1: [8, 0], passiv: [9, 0], metal2: [10, 0], metal2_pin: [10, 2], psd: [14, 0], digibnd: [16, 0], via1: [19, 0], res: [24, 0],
  sram: [25, 0], trans: [26, 0], ind: [27, 0], salblock: [28, 0], metal3: [30, 0], nwell: [31, 0], nbulay: [32, 0], nbulay_block: [32, 21],
  emwind: [33, 0], mim: [36, 0], edgeseal: [39, 0], edgeseal_bound: [39, 4], dfpad: [41, 0], thickgateox: [44, 0],
  pwell_block: [46, 21], metal4: [50, 0], text: [63, 0], metal5: [67, 0], recog_diode: [99, 31], recog_esd: [99, 30], extblock: [111, 0],
  topvia1: [125, 0], topmetal1: [126, 0], polyres: [128, 0], topvia2: [133, 0], topmetal2: [134, 0], emwihv: [156, 0],
  lbe: [157, 0], passiv_sbump: [9, 36], passiv_pillar: [9, 35], dfpad_sbump: [41, 36], dfpad_pillar: [41, 35],
  metal1_slit: [8, 24], metal2_slit: [10, 24], metal3_slit: [30, 24], metal4_slit: [50, 24], metal5_slit: [67, 24],
  vmim: [129, 0], via2: [29, 0], via3: [49, 0], via4: [66, 0],
  topmetal1_slit: [126, 24], topmetal2_slit: [134, 24],
  metal1_filler: [8, 22], metal2_filler: [10, 22], metal3_filler: [30, 22], metal4_filler: [50, 22], metal5_filler: [67, 22],
  topmetal1_filler: [126, 22], topmetal2_filler: [134, 22]
)
METALS = %i[metal1 metal2 metal3 metal4 metal5]

sheet "small", gap: 6_000, width: 200_000, turned: true do
  on_activ = ->(pen, x, y) { %i[activ metal1].each { |l| pen.rect l, -200, -200, x + 200, y + 200 } }
  # 5.15 ContBar: a bar 0.16 um wide and `long`, on the material that `over` names.
  pair("CntB.a", 160, 165) { |v| rect :cont, 0, 0, v, 500; rect :activ, -200, -200, 400, 700; rect :metal1, -200, -200, 400, 700 }
  pair("CntB.a", 160, 155) { |v| rect :cont, 0, 0, v, 500; rect :activ, -200, -200, 400, 700; rect :metal1, -200, -200, 400, 700 }
  pair("CntB.a1", 340, 335) { |v| rect :cont, 0, 0, 160, v; on_activ.(self, 160, v) }
  pair("CntB.b", 280, 275) { |v| rect :cont, 0, 0, 160, 500; rect :cont, 160 + v, 0, 320 + v, 500; on_activ.(self, 320 + v, 500) }
  pair("CntB.b1", 360, 355) { |v| rect :cont, 0, 0, 160, 5_005; rect :cont, 160 + v, 0, 320 + v, 5_005; on_activ.(self, 320 + v, 5_005) }
  pair("CntB.b1", 5_000, 5_005) { |v| rect :cont, 0, 0, 160, v; rect :cont, 500, 0, 660, v; on_activ.(self, 660, v) }
  pair("CntB.b2", 220, 215) { |v| rect :cont, 0, 0, 160, 500; rect :cont, 160 + v, 0, 320 + v, 160; on_activ.(self, 320 + v, 500) }
  pair("CntB.c", 70, 65) { |v| rect :cont, 0, 0, 160, 500; rect :metal1, -100, -100, 260, 600; rect :activ, -v, -200, 400, 700 }
  pair("CntB.d", 70, 65) { |v| rect :cont, 0, 0, 160, 500; rect :metal1, -100, -100, 260, 600; rect :gatpoly, -v, -200, 400, 700 }
  pair("CntB.e", 140, 135) { |v| rect :cont, 0, 0, 160, 500; rect :metal1, -100, -100, 260, 600; rect :gatpoly, -70, -70, 230, 570; rect :activ, 160 + v, 0, 800, 500 }
  pair("CntB.f", 110, 105) { |v| rect :cont, 0, 0, 160, 500; rect :metal1, -100, -100, 260, 600; rect :activ, -200, -200, 1_000, 700; rect :gatpoly, 160 + v, -400, 600, 900 }
  pair("CntB.g", 160, 155) { |v| rect :cont, 0, 0, 160, 500; rect :metal1, -100, -100, 260, 600; rect :activ, 0, 0, v, 500 }
  pair("CntB.g1", 90, 85) { |v| rect :cont, 0, 0, 160, 500; rect :metal1, -100, -100, 260, 600; rect :activ, -200, -200, 1_000, 700; rect :psd, 160 + v, -300, 1_100, 800 }
  pair("CntB.g2", 90, 85) { |v| rect :cont, 0, 0, 160, 500; rect :metal1, -100, -100, 260, 600; rect :activ, -200, -200, 1_000, 700; rect :psd, -v, -300, 1_100, 800 }
  pair("CntB.h", 160, 155) { |v| rect :cont, 0, 0, 160, 500; rect :activ, -200, -200, 400, 700; rect :metal1, -100, -100, v, 600 }
  pair("CntB.h1", 50, 45) { |v| rect :cont, 0, 0, 160, 500; rect :activ, -200, -200, 400, 700; rect :metal1, -v, -100, 300, 600 }
  pair("CntB.j", 160, 155) { |v| rect :cont, 0, 0, 160, 500; rect :metal1, -100, -100, 260, 600; rect :activ, -200, -200, 1_000, 700; rect :gatpoly, v, -400, 600, 900 }

  # 5.19 note 1: an array's cuts 0.29 um apart in one direction, or in neither
  METALS.first(4).each_with_index do |_, i|
    array = lambda do |pen, x, y|
      5.times { |c| 5.times { |r| pen.rect :"via#{i + 1}", c * (190 + x), r * (190 + y), c * (190 + x) + 190, r * (190 + y) + 190 } }
      2.times { |m| pen.rect :"metal#{i + 1 + m}", -50, -50, 1_000 + 4 * x, 1_000 + 4 * y }
    end
    [220, 285].each { |at| pair("V#{i + 1}.b1", 290, 285) { |v| array.(self, at, v) } }
    pair("V#{i + 1}.b1", 290, 220) { |v| array.(self, v, 285) }
  end

  # 45-degree widths and spaces: a wire that runs along x, turns 45 degrees up
  # and goes on along x. Between the bent edges the wire is dy / sqrt(2) wide.
  bent = lambda do |pen, layer, dy, run, x0, y0|
    pen.poly layer, [x0, y0], [x0 + 1_000, y0], [x0 + 1_000 + run, y0 + run], [x0 + 3_000 + run, y0 + run],
             [x0 + 3_000 + run, y0 + run + dy], [x0 + 1_000 + run - 100, y0 + run + dy], [x0 + 1_000 - 100, y0 + dy], [x0, y0 + dy]
  end
  # dy + 100 is the bent part's height; its width is (dy + 100) / sqrt(2), its shorter edge run * sqrt(2) long.
  pair("Gat.g", 130, 125) { |v| bent.(self, :gatpoly, v, 1_000, 0, 0) }  # 162.6 and 159.1 against 160
  pair("Gat.g", 275, 280) { |v| bent.(self, :gatpoly, 100, v, 0, 0) }    # edges 388.9 and 396.0 long against 390
  METALS.each_with_index do |m, i|
    n = i + 1
    pass, space = n == 1 ? [185, 220] : [240, 240]                       # 201.5 and 198.0 against 200, 240.4 and 236.9 against 240
    pair("M#{n}.g", pass, pass - 5) { |v| bent.(self, m, v, 1_000, 0, 0) }
    pair("M#{n}.g", 350, 355) { |v| bent.(self, m, 160, v, 0, 0) }       # edges 495.0 and 502.0 long against 500
    # Two bent wires side by side, `v` apart along y, so v / sqrt(2) between their bent edges.
    bents = n == 1 ? [315, 310] : [340, 335]                             # 222.7 and 219.2; 240.4 and 236.9
    pair("M#{n}.i", *bents) { |v| poly m, [0, 0], [2_000, 2_000], [2_000, 2_400], [0, 400]; poly m, [0, 400 + v], [2_000, 2_400 + v], [2_000, 2_800 + v], [0, 800 + v] }
    # A bent edge's end `space` from a straight wire's side.
    pair("M#{n}.i", space, space - 5) { |v| poly m, [0, 0], [400, 0], [2_400, 2_000], [2_000, 2_000]; rect m, -400, -v - 400, 1_000, -v }
  end
end

# A Cont under Metal1.
contact = ->(pen, x, y) { pen.rect :cont, x, y, x + 160, y + 160; pen.rect :metal1, x - 100, y - 100, x + 260, y + 260 }

# Activ of one kind each, for the rules on wells, ties and implants.
sheet "devices", gap: 8_000, width: 300_000, turned: true do
  # 8.1.1 NWell inside DigiBnd, all in ThickGateOx.
  hv = ->(pen, *box) { pen.rect :thickgateox, *box; pen.rect :digibnd, *box }
  pair("NW.c1.dig", 310, 305) { |v| hv.(self, -2_000, -2_000, 3_000, 3_000); rect :activ, 0, 0, 1_000, 1_000; rect :psd, -300, -300, 1_300, 1_300; rect :nwell, -v, -700, 1_700, 1_700 }
  pair("NW.d1.dig", 310, 305) { |v| hv.(self, -2_000, -2_000, 3_000, 3_000); rect :activ, 0, 0, 1_000, 1_000; rect :nwell, 1_000 + v, 0, 2_900, 1_000 }
  pair("NW.e1.dig", 240, 235) { |v| contact.(self, 400, 400); hv.(self, -2_000, -2_000, 3_000, 3_000); rect :activ, 0, 0, 1_000, 1_000; rect :nwell, -v, -700, 1_700, 1_700 }
  pair("NW.f1.digibnd", 240, 235) { |v| contact.(self, 400, 400); hv.(self, -2_000, -2_000, 3_000, 3_000); rect :activ, 0, 0, 1_000, 1_000; rect :psd, -100, -100, 1_100, 1_100; rect :nwell, 1_000 + v, 0, 2_900, 1_000 }
  # 8.1.2 and 8.3 Cont.
  pair("Cnt.c.digibnd", 50, 45) { |v| rect :digibnd, -1_000, -1_000, 1_000, 1_000; rect :cont, 0, 0, 160, 160; rect :activ, -v, -200, 400, 400; rect :metal1, -100, -100, 260, 260 }
  pair("Cnt.c.SRAM", 10, 5) { |v| rect :sram, -1_000, -1_000, 1_000, 1_000; rect :cont, 0, 0, 160, 160; rect :activ, -v, -200, 400, 400 }

  # 5.6 Activ:filler beside a PWell:block edge.
  pair("AFil.i", 1_500, 1_495) { |v| rect :activ_filler, 0, 0, 2_000, 2_000; rect :pwell_block, 2_000 + v, 0, 7_000, 2_000 }

  # 5.10 Abutted ties: the tie is `v` deep on its lower half and 0.1 um on its upper one.
  pair("pSD.e", 300, 295) { |v| contact.(self, 1_000, 400); rect :activ, 0, 0, 2_000, 1_000; poly :activ, [2_000, 0], [2_000 + v, 0], [2_000 + v, 500], [2_100, 500], [2_100, 1_000], [2_000, 1_000]; rect :psd, 2_000, -300, 3_000, 1_300 }
  pair("pSD.f", 300, 295) { |v| contact.(self, 1_000, 400); rect :nwell, -1_000, -1_000, 4_000, 2_000; rect :psd, -300, -300, 2_000, 1_300; rect :activ, 0, 0, 2_000, 1_000; poly :activ, [2_000, 0], [2_000 + v, 0], [2_000 + v, 500], [2_100, 500], [2_100, 1_000], [2_000, 1_000] }

  # 6.2 Rsil: RES across the GatPoly, or 5 nm short of one side.
  pair("Rsil.c", 0, 5) { |v| rect :gatpoly, 0, 0, 1_000, 5_000; rect :extblock, -200, -200, 1_200, 5_200; rect :polyres, 0, 1_000, 1_000, 4_000; rect :res, v, 1_000, 1_000, 4_000 }
  # 6.4 Rhigh: nSD and pSD one region, or nSD 5 nm past pSD.
  pair("Rhi.b", 0, 5) do |v|
    rect :gatpoly, 0, 0, 1_000, 5_000
    rect :extblock, -200, -200, 1_200, 5_200
    rect :polyres, 0, 1_000, 1_000, 4_000
    rect :salblock, -200, 1_000, 1_200, 4_000
    rect :psd, -200, -200, 1_200, 5_200
    rect :nsd, -200, -200, 1_200 + v, 5_200
  end

  # 6.5 nmosi: an Activ in the hole of an NWell ring, over nBuLay.
  iso = lambda do |pen, w|
    pen.ring :nwell, 0, 0, 6_000, 6_000, 2_000
    pen.rect :nbulay, -w, -w, 6_000 + w, 6_000 + w
    pen.rect :nbulay_block, -5_000, -5_000, 11_000, 11_000 if w.negative?
    pen.rect :activ, 1_000, 1_000, 5_000, 5_000
  end
  pair("nmosi.g", 150, 145) { |v| iso.(self, 1_500); rect :nsd_block, 2_500, 500, 3_500, 5_500; rect :salblock, 2_500 - v, 500, 3_500 + v, 5_500 }
  # A 1 um NWell ring that the drawn nBuLay covers by 0.62 um.
  pair("nmosi.d", 620, 615) { |v| ring :nwell, 0, 0, 6_000, 6_000, 1_000; rect :nbulay, -v, -v, 6_000 + v, 6_000 + v; rect :activ, 1_500, 1_500, 4_500, 4_500 }

  # 6.7 Schottky diode (schottky_nbl1): the PDK's cell, `d` naming what changes.
  schottky = lambda do |pen, w: 300, l: 1_000, pwb: 250, nsdb: 400, sal: 450|
    contact.(pen, -230, 2_000)
    contact.(pen, 1_600, 1_600)
    pen.ring :activ, 0, 0, 5_200, 5_600, 300
    pen.ring :psd, 100, 100, 5_100, 5_500, 500
    pen.rect :thickgateox, -600, -600, 5_800, 6_200
    pen.ring :nwell, 2_200, 2_050, 3_000, 3_550, 850
    pen.rect :nbulay, 1_450, 1_430, 3_750, 4_170
    pen.rect :recog_diode, 1_200, 1_200, 4_000, 4_400
    pen.rect :activ, 1_450, 1_450, 3_750, 4_150
    x, y = 2_450, 2_300
    pen.rect :cont, x, y, x + w, y + l
    pen.rect :pwell_block, x - pwb, y - 250, x + w + 250, y + l + 250
    pen.rect :nsd_block, x - nsdb, y - 400, x + w + 400, y + l + 400
    pen.rect :salblock, x - sal, y - 450, x + w + 450, y + l + 450
    pen.rect :metal1, x - 200, y - 200, x + 500, y + 1_200
  end
  { "Sdiod.a" => [:pwb, 250], "Sdiod.b" => [:nsdb, 400], "Sdiod.c" => [:sal, 450], "Sdiod.d" => [:w, 300], "Sdiod.e" => [:l, 1_000] }.each do |id, (what, at)|
    pair(id, at, at - 5) { |v| schottky.(self, what => v) }
    pair(id, at, at + 5) { |v| schottky.(self, what => v) }
  end
end

# Rules the deck held before, that no unit cell of IHP's fails.
sheet "blocks", gap: 8_000, width: 300_000 do
  # Least width, space and notch of a block layer; `s` between its two parts.
  { "NBLB" => [:nbulay_block, 1_500, 1_000], "nSDB" => [:nsd_block, 310, 310], "EXTB" => [:extblock, 310, 310], "Sal" => [:salblock, 420, 420] }.each do |id, (l, w, s)|
    pair("#{id}.a", w, w - 5) { |v| rect l, 0, 0, v, 3_000 }
    pair("#{id}.b", s, s - 5) { |v| rect l, 0, 0, 2_000, 3_000; rect l, 2_000 + v, 0, 4_000 + v, 3_000 }
    pair("#{id}.b", s, s - 5) { |v| rect l, 0, 0, 4_000 + v, 2_000; rect l, 0, 2_000, 2_000, 4_000; rect l, 2_000 + v, 2_000, 4_000 + v, 4_000 }
  end
  pair("NBLB.c", 1_000, 995) { |v| rect :nbulay, 0, 0, 6_000, 6_000; rect :nbulay_block, v, 1_500, 4_000, 4_000 }
  pair("NBLB.d", 1_500, 1_495) { |v| rect :nbulay, 0, 0, 3_000, 3_000; rect :nbulay_block, 3_000 + v, 0, 7_000, 3_000 }
  # A gate's length under a layer no plain transistor has: a silicide block, an ESD marker.
  { "Gat.a1" => [130, false, false], "Gat.a2" => [130, true, false], "Gat.a3" => [450, false, true], "Gat.a4" => [400, true, true] }.each do |id, (at, p, hv)|
    %i[salblock recog_esd].each do |over|
      pair(id, at, at - 5) do |v|
        rect :activ, 0, 0, 2_000, 1_000; rect :gatpoly, 800, -300, 800 + v, 1_300; rect over, -1_500, -1_500, 3_500, 2_500
        rect :thickgateox, -1_000, -1_000, 3_000, 2_000 if hv
        rect :psd, -300, -300, 2_300, 1_300 if p
        rect :nwell, -1_000, -1_000, 3_000, 2_000 if p
      end
    end
  end
  # A 0.33 um gate of a 3.3 V NFET, legal in a nmoscl clamp and nowhere else (6.8).
  pair("Gat.a3", "nmoscl_2", "") { |v| rect :thickgateox, -1_000, -1_000, 3_000, 2_000; rect :activ, 0, 0, 2_000, 1_000; rect :gatpoly, 800, -300, 1_130, 1_300; rect :recog_esd, -1_500, -1_500, 3_500, 2_500; text :text, 1_500, 500, v }
  pair("nSDB.e", 0, 5) { |v| rect :activ, 0, 0, 2_000, 1_000; rect :cont, 1_000, 400, 1_160, 560; rect :nsd_block, 200, 0, 1_000 + v, 1_000 }
  pair("EXTB.c", 310, 305) { |v| rect :extblock, 0, 0, 1_000, 1_000; rect :psd, 1_000 + v, 0, 3_000, 1_000 }
  pair("Sal.c", 200, 195) { |v| rect :activ, 0, 0, 3_000, 1_000; rect :salblock, 1_000, -v, 2_000, 1_200 }
  pair("Sal.c", 200, 195) { |v| rect :gatpoly, 0, 0, 3_000, 1_000; rect :salblock, 1_000, -v, 2_000, 1_200 }
  pair("Sal.e", 200, 195) { |v| rect :activ, 0, 0, 3_000, 1_000; rect :salblock, 1_000, -200, 2_000, 1_200; rect :cont, 2_000 + v, 400, 2_160 + v, 560 }

  # 6.5 nmosi: the isolated Activ to the edge of nBuLay and to the NWell ring, and the nSD:block in it.
  isolated = ->(pen, nbl: 1_500, at: 1_000) { pen.ring :nwell, 0, 0, 6_000, 6_000, 2_000; pen.rect :nbulay, -nbl, -nbl, 6_000 + nbl, 6_000 + nbl; pen.rect :activ, at, 1_000, 5_000, 5_000 }
  pair("nmosi.b", 240, 235) { |v| isolated.(self, nbl: v) }
  pair("nmosi.c", 390, 385) { |v| isolated.(self, at: v) }
  pair("nmosi.f", 620, 615) { |v| isolated.(self); rect :nsd_block, 2_000, 500, 2_000 + v, 5_500; rect :salblock, 1_800, 300, 2_200 + v, 5_700 }
end

# 6.2 to 6.4 The poly resistors: `w` wide, its marks `past` the GatPoly, the Cont `cont` from the body's end at y = 1 um, the body `l` long.
resistor = lambda do |pen, kind, w: 1_000, l: 3_000, cont: 200, ext: 200, imp: 200, nimp: imp, body: %i[gatpoly polyres]|
  [0, l + 1_000].each { |y| pen.rect :gatpoly, 0, y, w, y + 1_000 }
  body.each { |layer| pen.rect layer, 0, 1_000, w, 1_000 + l }
  pen.rect :extblock, -ext, -200, w + 200, l + 2_200
  pen.rect :cont, w / 2 - 80, 840 - cont, w / 2 + 80, 1_000 - cont
  next pen.rect(:res, 0, 1_000, w, 1_000 + l) if kind == :rsil
  pen.rect :salblock, -200, 1_000, w + 200, 1_000 + l
  pen.rect :psd, -imp, -200, w + 200, l + 2_200
  pen.rect :nsd, -nimp, -200, w + 200, l + 2_200 if kind == :rhigh
end
sheet "resistors", gap: 6_000, width: 200_000 do
  least = { a: [:w, 500], l: [:l, 500], ext: [:ext, 180], imp: [:imp, 180], cont: [:cont, 200] }
  { rsil: { "Rsil.a" => :a, "Rsil.b" => [:cont, 120], "Rsil.e" => :ext, "Rsil.f" => :l },
    rppd: { "Rppd.a" => :a, "Rppd.b" => :imp, "Rppd.c" => :cont, "Rppd.d" => :ext, "Rppd.e" => :l },
    rhigh: { "Rhi.a" => :a, "Rhi.c" => :imp, "Rhi.d" => :cont, "Rhi.e" => :ext, "Rhi.f" => :l } }.each do |kind, rules|
    rules.each do |id, which|
      what, at = least.fetch(which, which)
      # The body on GatPoly, as "Device recognition" names it, on PolyRes, as IHP's own cells draw it, and on both.
      [%i[gatpoly polyres], %i[gatpoly], %i[polyres]].each { |body| pair(id, at, at - 5) { |v| resistor.(self, kind, what => v, body: body) } }
      pair(id, at, at + 5) { |v| resistor.(self, kind, what => v) } if what == :cont && kind != :rsil  # "Min. and max."
    end
  end
  pair("Rsil.d", 180, 175) { |v| resistor.(self, :rsil); rect :psd, 1_000 + v, 0, 3_000, 5_000 }
end

# 6.1 HBTs: TRANS in the hole of its Substrate-Tie, named by a text; `emit`
# is the emitter's length.
hbt = lambda do |pen, name, emit, tie_psd: 200|
  g2 = name == "npn13G2"
  pen.rect :trans, 0, 0, 5_000, 9_000
  pen.ring :activ, -200, -200, 5_200, 9_200, 500
  pen.ring :psd, tie_psd - 200, 0, 5_000, 9_000, 900
  pen.text :text, 1_000, 500, name
  pen.text :text, 2_500, 3_000, "E"
  pen.rect(name == "npn13G2V" ? :emwihv : :emwind, 2_465, 2_000, name == "npn13G2V" ? 2_585 : 2_535, 2_000 + emit)
  pen.rect g2 ? :activ_mask : :activ, 2_000, 1_500, 3_000, 8_000
  pen.rect :nsd_block, 2_000, 1_500, 3_000, 8_000 if g2
  pen.rect :metal2_pin, 1_500, 1_000, 3_500, 8_500
end
sheet "hbt", gap: 8_000, width: 300_000 do
  pair("npnG2.b", 5_000, 0) { |v| hbt.(self, "npn13G2", 900) if v > 0; next if v > 0; contact.(self, -530, 1_000); ring :activ, -200, -200, 5_200, 9_200, 500; ring :psd, 0, 0, 5_000, 9_000, 900; text :text, 1_000, 500, "npn13G2" }
  pair("npnG2.c", 200, 195) { |v| hbt.(self, "npn13G2", 900, tie_psd: v) }
  { "npnG2.d.N_Activ" => [:activ, 1_210], "npnG2.d.NWell" => [:nwell, 1_210], "npnG2.d.PWell_block" => [:pwell_block, 1_210],
    "npnG2.d.nBuLay" => [:nbulay, 1_210], "npnG2.d.nSD_block" => [:nsd_block, 1_210], "npnG2.d1" => [:gatpoly, 900],
    "npnG2.d2" => [:salblock, 900], "npnG2.e" => [:cont, 270] }.each do |id, (layer, at)|
    pair(id, at, at - 5) { |v| hbt.(self, "npn13G2", 900); rect layer, 5_000 + v, 0, 5_000 + v + (layer == :cont ? 160 : 3_000), layer == :cont ? 160 : 3_000 }
  end
  pair("npn13G2.a", 900, 895) { |v| hbt.(self, "npn13G2", v) }
  pair("npn13G2.a", 900, 905) { |v| hbt.(self, "npn13G2", v) }
  pair("npn13G2L.a", 1_000, 995) { |v| hbt.(self, "npn13G2L", v) }
  pair("npn13G2L.b", 2_500, 2_505) { |v| hbt.(self, "npn13G2L", v) }
  pair("npn13G2V.a", 1_000, 995) { |v| hbt.(self, "npn13G2V", v) }
  pair("npn13G2V.b", 5_000, 5_005) { |v| hbt.(self, "npn13G2V", v) }
end

# 3.1 Angles: an edge 1/2000 off 45 degrees. GPurify refuses a layout whose
# transistors hold one, so GatPoly and Activ are on sheets of their own.
angled = lambda do |pen, layer, v, turn = 0|
  corners = [[0, 0], [10_000, 0], [20_000, v], [20_000, 20_000], [0, 20_000]]
  pen.poly layer, *(turn.zero? ? corners : corners.map { |x, y| [-x, y] })  # the 135-degree direction
end
sheet "angles", gap: 6_000, width: 200_000 do
  (%i[activ topmetal1 topmetal2] + METALS).each { |layer| 2.times { |turn| pair("#{layer}_drw_Angle45", 10_000, 10_005) { |v| angled.(self, layer, v, turn) } } }
end
sheet "angles_gatpoly", gap: 6_000, width: 200_000 do
  pair("gatpoly_drw_Angle45", 10_000, 10_005) { |v| angled.(self, :gatpoly, v) }
end

# 6.9 Pads: Passiv over dfpad and TopMetal2.
METAL_IDS = { "M1" => :metal1, "M2" => :metal2, "M3" => :metal3, "M4" => :metal4, "M5" => :metal5, "TM1" => :topmetal1, "TM2" => :topmetal2 }
open_pad = lambda do |pen, x1, y1, x2, y2|
  %i[passiv dfpad topmetal2].each { |layer| pen.rect layer, x1, y1, x2, y2 }
end
sheet "pads", gap: 30_000, width: 1_500_000 do
  pair("Pad.a1", 150_000, 150_005) { |v| open_pad.(self, 0, 0, v, 150_005) }
  pair("Pad.d", 7_500, 7_495) { |v| rect :dfpad, 0, 0, 40_000, 40_000; rect :passiv, 0, 0, 40_000, 40_000; %i[edgeseal activ].each { |l| rect l, 40_000 + v, 0, 65_000 + v, 40_000 } }
  pair("Pad.aR", 30_000, 29_995) { |v| open_pad.(self, 0, 0, v, 40_000) }
  pair("Pad.bR", 8_400, 8_395) { |v| open_pad.(self, 0, 0, 40_000, 40_000); open_pad.(self, 40_000 + v, 0, 80_000 + v, 40_000) }
  pair("Pad.dR", 25_000, 24_995) { |v| open_pad.(self, 0, 0, 40_000, 40_000); %i[edgeseal activ].each { |l| rect l, 40_000 + v, 0, 50_000 + v, 40_000 } }
  pair("Pad.d1R", 11_200, 11_195) { |v| open_pad.(self, 0, 0, 40_000, 40_000); rect :activ, 40_000 + v, 0, 50_000 + v, 40_000 }
  # The line leaves the pad 20 um wide and narrows after `v`.
  METAL_IDS.each { |id, m| pair("Pad.fR_#{id}", 7_000, 6_995) { |v| open_pad.(self, 0, 0, 60_000, 60_000); rect m, 0, 0, 60_000, 60_000; rect m, 60_000, 20_000, 60_000 + v, 40_000; rect m, 60_000, 25_000, 90_000, 35_000 } }
  pair("Pad.gR", 1_400, 1_395) { |v| rect :dfpad, -20_000, -20_000, 20_000, 20_000; rect :passiv, 10_000, 10_000, 20_000, 20_000; rect :topvia2, 0, 0, 900, 900; rect :topmetal2, -2_000, -2_000, 20_000, 20_000; %i[metal5 topmetal1].each { |l| rect l, -v, -2_000, 4_000, 4_000 } }
  pair("Pad.jR", 0, 5) { |v| open_pad.(self, 0, 0, 40_000, 40_000); rect :mim, -2_000, 0, v, 2_000 }
  pair("Pad.jR", 0, 5) { |v| open_pad.(self, 0, 0, 40_000, 40_000); rect :activ, -2_000, 0, 1_000, 2_000; rect :gatpoly, -1_000, -500, v, 2_500 }
  pair("Pad.kR", 0, 900) { |v| open_pad.(self, 0, 0, 40_000, 40_000); rect :topvia2, v - 900, 5_000, v, 5_900; %i[metal5 topmetal1].each { |l| rect l, v - 3_000, 2_000, v + 3_000, 8_000 }; rect :topmetal2, -3_000, 0, 0, 40_000 }
end

# 6.9.1 and 6.9.2: the two pad options, a regular polygon each.
bump = ->(pen, x, d, n) { %i[passiv_sbump dfpad_sbump].each { |l| pen.round l, x, 0, d, n } }
pillar = ->(pen, x, d, n) { %i[passiv_pillar dfpad_pillar passiv].each { |l| pen.round l, x, 0, d, n } }
sheet "bumps", gap: 80_000, width: 1_500_000 do
  pair("Padb.a", 60_000, 59_990) { |v| bump.(self, 0, v, 64); rect :topmetal2, -40_000, -40_000, 40_000, 40_000 }
  pair("Padb.b", 70_000, 69_995) { |v| bump.(self, 0, 60_000, 64); bump.(self, 60_000 + v, 60_000, 64); rect :topmetal2, -40_000, -40_000, 100_000 + v, 40_000 }
  # The foundry deck lets a corner off the circle by two grid steps.
  pair("Padb.c", 10_000, 9_985) { |v| bump.(self, 0, 60_000, 8); rect :topmetal2, -30_000 - v, -40_000, 40_000, 40_000 }
  pair("Padb.d", 50_000, 49_995) { |v| bump.(self, 0, 60_000, 8); rect :topmetal2, -40_000, -40_000, 40_000, 40_000; rect :edgeseal, 30_000 + v, -40_000, 40_000 + v, 40_000 }
  pair("padb.f", 8, 12) { |v| bump.(self, 0, 60_000, v); rect :topmetal2, -40_000, -40_000, 40_000, 40_000 }
  pair("padb.f", 64, 4) { |v| bump.(self, 0, 60_000, v); rect :topmetal2, -40_000, -40_000, 40_000, 40_000 }
end
sheet "pillars", gap: 60_000, width: 1_500_000 do
  pair("Padc.a", 35_000, 34_990) { |v| pillar.(self, 0, v, 64); rect :topmetal2, -30_000, -30_000, 30_000, 30_000 }
  pair("Padc.b", 40_000, 39_995) { |v| pillar.(self, 0, 40_000, 64); pillar.(self, 40_000 + v, 40_000, 64); rect :topmetal2, -30_000, -30_000, 70_000 + v, 30_000 }
  pair("Padc.c", 7_500, 7_495) { |v| pillar.(self, 0, 35_000, 64); rect :topmetal2, -17_500 - v, -30_000, 30_000, 30_000 }
  pair("Padc.d", 30_000, 29_995) { |v| pillar.(self, 0, 35_000, 64); rect :topmetal2, -30_000, -30_000, 30_000, 30_000; %i[edgeseal activ].each { |l| rect l, 17_500 + v, -30_000, 30_000 + v, 30_000 } }
  pair("padc.f", 64, 8) { |v| pillar.(self, 0, 35_000, v); rect :topmetal2, -30_000, -30_000, 30_000, 30_000 }
end

# 6.10 A sealring round an empty chip: `width` of the Passiv ring, `off` its
# distance from the metals, `cut` the length of a break in it.
seal = lambda do |pen, width: 4_200, off: 1_000, cut: 0, size: 60_000, corner: nil|
  pen.ring :edgeseal, 0, 0, size, size, 25_000
  (%i[activ psd topmetal1 topmetal2] + METALS).each { |l| pen.ring l, -1_000, -1_000, size + 1_000, size + 1_000, 24_000 - off }
  contact.(pen, -12_000, 0)
  if cut.zero?
    pen.ring :passiv, -25_000, -25_000, size + 25_000, size + 25_000, width
  else
    a, b = -25_000, size + 25_000
    pen.poly :passiv, [a - width, a - width], [b + width, a - width], [b + width, b + width], [a - width, b + width],
             [a - width, 5], [a, 5], [a, b], [b, b], [b, a], [a, a], [a, 0], [a - width, 0]
  end
end
sheet "seal", gap: 20_000, width: 1_000_000 do
  pair("Seal.e", 4_200, 4_195) { |v| seal.(self, width: v) }
  pair("Seal.f.Activ Seal.f.pSD Seal.f.TopMetal1 Seal.f.TopMetal2 " + (1..5).map { |n| "Seal.f.Metal#{n}" }.join(" "), 1_000, 995) { |v| seal.(self, off: v) }
  pair("Seal.k", 14_850, 14_845) { |v| poly :edgeseal, [0, 0], [60_000, 0], [60_000, 60_000], [v, 60_000], [0, 60_000 - v] }  # 21001 and 20994 long
  pair("Seal.n", 0, 5) { |v| seal.(self, cut: v) }
end

# `n` emitters of one HBT in one TRANS, 100 a row.
emitters = lambda do |pen, name, x, y, n|
  w, h = 60_000, (n + 99) / 100 * 2_000 + 1_000
  pen.rect :trans, x, y, x + w, y + h
  pen.ring :activ, x - 200, y - 200, x + w + 200, y + h + 200, 500
  pen.ring :psd, x, y, x + w, y + h, 900
  pen.text :text, x + 100, y + 100, name
  pen.rect :nsd_block, x + 200, y + 200, x + w - 200, y + h - 200 if name == "npn13G2"
  pen.rect name == "npn13G2" ? :activ_mask : :activ, x + 200, y + 200, x + w - 200, y + h - 200
  n.times { |i| ex, ey = x + 500 + i % 100 * 590, y + 500 + i / 100 * 2_000; pen.rect name == "npn13G2V" ? :emwihv : :emwind, ex, ey, ex + (name == "npn13G2V" ? 120 : 70), ey + (name == "npn13G2" ? 900 : 1_000) }
end

# Rules on the whole chip: one layout that passes them and one that fails each.
CHIP = "Seal.l Seal.m Pad.m MIM.gR npn13G2.bR npn13G2L.cR npn13G2V.cR"
sheet "chip_pass", gap: 100_000, width: 5_000_000 do
  chip(CHIP, "pass") do
    [["npn13G2", 4_000], ["npn13G2L", 800], ["npn13G2V", 800]].each_with_index { |(name, n), i| emitters.(self, name, 150_000 + i * 70_000, 500_000, n) }
    rect :edgeseal_bound, 0, -50_000, 1_000_000, 1_000_000
    ring :edgeseal, 100_000, 100_000, 900_000, 900_000, 25_000
    rect :metal1, 0, 0, 1_000, 1_000
    bump.(self, 300_000, 60_000, 64)
    rect :topmetal2, 260_000, -40_000, 340_000, 40_000
    rect :mim, 400_000, 400_000, 837_000, 800_000                        # 437 x 400 um2 = 174800 um2
  end
end
sheet "chip_fail", gap: 100_000, width: 5_000_000 do
  chip(CHIP, "fail") do
    [["npn13G2", 4_001], ["npn13G2L", 801], ["npn13G2V", 801]].each_with_index { |(name, n), i| emitters.(self, name, 150_000 + i * 70_000, 500_000, n) }
    rect :edgeseal_bound, 0, -50_000, 1_000_000, 1_000_000
    2.times { |i| ring :edgeseal, 100_000 + i * 300_000, 100_000, 300_000 + i * 300_000, 300_000, 25_000 }
    rect :metal1, -5, 0, 1_000, 1_000
    bump.(self, 300_000, 60_000, 64)
    pillar.(self, 500_000, 35_000, 64)
    rect :topmetal2, 260_000, -40_000, 540_000, 40_000
    rect :mim, 400_000, 400_000, 837_005, 800_000
  end
end

# 9 Localized backside etching.
sheet "lbe", gap: 200_000, width: 5_000_000 do
  pair("LBE.c", 100_000, 99_995) { |v| rect :lbe, 0, 0, 200_000, 200_000; rect :lbe, 200_000 + v, 0, 400_000 + v, 200_000 }
  pair("LBE.c", 100_000, 99_995) { |v| poly :lbe, [0, 0], [200_000 + v, 0], [200_000 + v, 200_000], [100_000 + v, 200_000], [100_000 + v, 100_000], [100_000, 100_000], [100_000, 200_000], [0, 200_000] }
  pair("LBE.d", 150_000, 149_995) { |v| ring :edgeseal, 0, 0, 500_000, 500_000, 25_000; rect :lbe, v, 160_000, 340_000, 340_000 }
  pair("LBE.h", 5, 0) { |v| poly :lbe, [0, 0], [400_000, 0], [400_000, 400_000], [0, 400_000], [0, 200_000 + v], [100_000, 200_000 + v], [100_000, 300_000], [300_000, 300_000], [300_000, 100_000], [100_000, 100_000], [100_000, 200_000], [0, 200_000] }
end

# 7.2.2 An abutted tie `v` beyond the Cont of the source it abuts, on a transistor; `beside` an Activ of its own Cont the least space from the tie.
# The foundry deck grows the Cont by 29 steps of 0.21 um, to 6.09 um, so the failing ties are 5 nm past that.
abutted = lambda do |pen, well, v, beside: false|
  pen.rect :nwell, -5_000, -5_000, 15_000, 5_000 if well
  pen.rect :activ, 0, 0, 2_760 + v, 1_000
  pen.rect :gatpoly, 1_000, -500, 1_500, 1_500
  pen.rect :cont, 2_600, 400, 2_760, 560
  well ? pen.rect(:psd, -500, -500, 2_900, 1_500) : pen.rect(:psd, 2_900, -500, 3_500 + v, 1_500)
  next unless beside
  pen.rect :activ, 7_000, 1_210, 9_500, 2_210
  pen.rect :cont, 8_000, 1_600, 8_160, 1_760
end
sheet "latchup", gap: 10_000, width: 300_000 do
  { "LU.c" => true, "LU.c1" => false }.each { |id, well| [false, true].each { |b| pair(id, 6_000, 6_095) { |v| abutted.(self, well, v, beside: b) } } }
end

# 7.3 The slits' own sizes and the vias beside them; 3.1 a cut turned by 45 degrees.
sheet "slit_sizes", gap: 10_000, width: 1_000_000, turned: true do
  METAL_IDS.each do |id, m|
    slit = :"#{m}_slit"
    pair("Slt.a.#{id}", 2_800, 2_795) { |v| rect m, 0, 0, 25_000, 30_000; rect slit, 5_000, 5_000, 5_000 + v, 25_000 }
    [20_005, 21_005].each { |long| pair("Slt.b.#{id}", 20_000, long) { |v| rect m, 0, 0, 30_000, 10_000; rect slit, 5_000, 3_000, 5_000 + v, 5_800 } }  # the foundry deck reports the longer one only
    pair("Slt.f.#{id}", 1_000, 995) { |v| rect m, 0, 0, 25_000, 30_000; rect slit, v, 5_000, 10_000, 25_000 }
  end
  # 5.18, 5.23 A filler's longer side.
  METALS.each_with_index { |m, i| pair("M#{i + 1}Fil.a2", 5_000, 5_005) { |v| rect :"#{m}_filler", 0, 0, v, 2_000 } }
  [1, 2].each { |n| pair("TM#{n}Fil.a1", 10_000, 10_005) { |v| rect :"topmetal#{n}_filler", 0, 0, v, 6_000 } }
  beside = { "Slt.h1" => [%i[metal1_slit cont], %i[metal1_slit via1]], "Slt.h2.M2" => [%i[metal2_slit via1], %i[metal2_slit via2]],
             "Slt.h2.M3" => [%i[metal3_slit via2], %i[metal3_slit via3]], "Slt.h2.M4" => [%i[metal4_slit via3], %i[metal4_slit via4]],
             "Slt.h2.M5" => [%i[metal5_slit via4], %i[metal5_slit topvia1]], "Slt.h3" => [%i[topmetal1_slit topvia1], %i[topmetal1_slit topvia2]],
             "Slt.h4" => [%i[topmetal2_slit topvia2]] }
  # A cut of its own size at (x, 0), between the layers it joins.
  joined = lambda do |pen, cut, x|
    w, *layers = { cont: [160, :activ, :metal1], via1: [190, :metal1, :metal2], via2: [190, :metal2, :metal3], via3: [190, :metal3, :metal4],
                   via4: [190, :metal4, :metal5], topvia1: [420, :metal5, :topmetal1], topvia2: [900, :topmetal1, :topmetal2], vmim: [420, :topmetal1] }.fetch(cut)
    pen.rect cut, x, 0, x + w, w unless x.nil?
    layers.each { |l| pen.rect l, (x || 0) - 700, -700, (x || 0) + 1_600, 1_600 }
  end
  beside.each do |id, pairs|
    at = %w[Slt.h3 Slt.h4].include?(id) ? 1_000 : 300
    pairs.each { |slit, cut| pair(id, at, at - 5) { |v| rect slit, 0, 0, 5_000, 10_000; joined.(self, cut, 5_000 + v); rect slit.to_s.delete_suffix("_slit").to_sym, -2_000, -2_000, 9_000, 12_000 } }
  end
  %i[via1 via2 via3 via4 topvia1 topvia2 vmim].each do |cut|
    pair("#{cut}_drw_Angle90", 0, 300) { |v| poly cut, [v, 0], [600, v], [600 - v, 600], [0, 600 - v]; joined.(self, cut, nil) }
  end
end

# Where a general rule reaches further, or less far, than its first reading:
# the drawing that IHP exempts, or measures, beside the plain one.
sheet "reach", gap: 12_000, width: 400_000, turned: true do
  # 5.10 The P+ side of an abutted tie keeps pSD.c, pSD.c1 at its own sides.
  half_tie = ->(pen, v) { contact.(pen, 1_000, 400); pen.rect :activ, 0, 0, 2_400, 1_000; pen.rect :psd, -300, -v, 2_000, 1_300 }
  pair("pSD.c", 180, 175) { |v| rect :nwell, -1_000, -1_000, 4_000, 2_000; half_tie.(self, v) }
  pair("pSD.c1", 30, 25) { |v| half_tie.(self, v) }

  # 5.10 The N+ side of an Activ that pSD crosses, beside a step of the pSD.
  step = ->(pen, v) { contact.(pen, 400, 400); pen.rect :activ, 0, 0, 1_000, 3_000; pen.rect :psd, -700, 2_000, 1_700, 3_700; pen.rect :psd, 1_000 + v, 1_000, 1_700, 2_000 }
  pair("pSD.d", 180, 175) { |v| step.(self, v) }
  pair("pSD.d1", 30, 25) { |v| rect :nwell, -1_500, -1_000, 3_000, 5_000; step.(self, v) }

  # 5.10 A P+ part 200 nm deep: a substrate tie in the PWell alone.
  pair("pSD.e", "NWell", "PWell") do |well|
    rect :nwell, -1_000, -1_000, 4_000, 2_000 if well == "NWell"
    contact.(self, 1_000, 400)
    rect :activ, 0, 0, 2_200, 1_000
    rect :psd, 2_000, -300, 3_000, 1_300
  end
  # 5.8 Poly beside a jog of the Activ it crosses.
  pair("Gat.d", 70, 0) { |v| rect :activ, 0, 0, 2_000, 1_000; rect :activ, 0, 0, 800 - v, 1_500; rect :gatpoly, 800, -300, 1_000, 2_000 }
  # 5.8 The length of a gate over an Activ 100 nm wide.
  pair("Gat.a1", 130, 125) { |v| rect :activ, 0, 0, 1_000, 100; rect :gatpoly, 400, -300, 400 + v, 400 }
  pair("Gat.a2", 130, 125) { |v| rect :nwell, -700, -1_000, 1_700, 1_100; rect :psd, -300, -300, 1_300, 400; rect :activ, 0, 0, 1_000, 100; rect :gatpoly, 400, -300, 400 + v, 400 }

  # 5.5, 5.8, 5.16, 5.17, 5.22, 5.25 The space to a filler.
  { activ: ["Act.b", 210], gatpoly: ["Gat.b", 180], metal1: ["M1.b", 180], metal2: ["M2.b", 210], metal3: ["M3.b", 210], metal4: ["M4.b", 210],
    metal5: ["M5.b", 210], topmetal1: ["TM1.b", 1_640], topmetal2: ["TM2.b", 2_000] }.each do |layer, (id, at)|
    pair(id, at, at - 5) { |v| rect layer, 0, 0, 5_000, 5_000; rect :"#{layer}_filler", 5_000 + v, 0, 10_000 + v, 5_000 }
  end

  # 5.7 An Activ that crosses the edge of ThickGateOx.
  pair("TGO.a", 270, 265) { |v| rect :activ, 0, 0, 4_000, 1_000; rect :thickgateox, 2_000, -v, 6_000, 2_000 }
  # An Activ that abuts ThickGateOx: the foundry deck takes it for one within.
  pair("TGO.b", 270, 0) { |v| rect :activ, 0, 0, 1_000, 3_000; rect :thickgateox, 1_000 + v, 0, 4_000, 3_000 }

  # 7.2.2 A tie with a Cont and one without, abutted and alone, which the
  # foundry deck passes; and a ring round an HBT.
  { "LU.c" => [:nwell, 2_000], "LU.c1" => [:pwell, 2_000], "LU.d" => [:nwell, 0], "LU.d1" => [:pwell, 0] }.each do |id, (well, abut)|
    pair(id, 1, 0) do |cont|
      rect :nwell, -1_000, -1_000, 5_000, 2_000 if well == :nwell
      rect :activ, 0, 0, 4_000, 1_000
      if well == :pwell then rect(:psd, abut, -300, 4_300, 1_300)
      elsif abut > 0 then rect(:psd, -300, -300, abut, 1_300) end
      rect :gatpoly, 500, -300, 700, 1_300 if abut > 0
      rect :cont, 3_000, 400, 3_160, 560 if cont == 1
    end
  end
  # A tie round a corner: the way along it counts, not the straight line.
  { "LU.d" => :nwell, "LU.d1" => :psd }.each do |id, over|
    pair(id, 2_000, 4_000) { |v| poly :activ, [0, 0], [v, 0], [v, 500], [500, 500], [500, 4_000], [0, 4_000]; rect over, -500, -500, v + 500, 4_500; contact.(self, 170, 3_600) }
  end
  pair("LU.d1", 1, 0) { |hbt| ring :activ, 0, 0, 8_000, 8_000, 500; ring :psd, 0, 0, 8_000, 8_000, 700; rect :cont, 8_170, 0, 8_330, 160; rect :trans, 200, 200, 7_800, 7_800 if hbt == 1 }

  # 5.4 A block over an NWell with no drawn nBuLay, and one short in the drawn.
  pair("NBLB.c", 0, 1) { |drawn| rect :nbulay_block, -500, -500, 3_500, 3_500; drawn == 1 ? rect(:nbulay, -2_000, -2_000, 4_495, 5_000) : rect(:nwell, 0, 0, 3_000, 3_000) }
  # 5.16 and 8.3 A Cont flush with Metal1 on all sides, in an SRAM.
  pair("M1.c1", 1, 0) { |sram| rect :activ, -200, -200, 360, 360; rect :cont, 0, 0, 160, 160; rect :metal1, 0, 0, 160, 600; rect :sram, -1_000, -1_000, 1_000, 1_000 if sram == 1 }
  # 5.25 A gap that TM2.b flags, beside a wide line: TM2.bR adds nothing on a short run.
  pair("TM2.bR", 40_000, 60_000) { |v| rect :topmetal2, 0, 0, v, 6_000; rect :topmetal2, 0, 7_995, v, 11_000 }
  # 7.3 No slit in the TopMetal2 of a bump.
  pair("Slt.c.TM2", 1, 0) { |pad| rect :topmetal2, -40_000, -40_000, 40_000, 40_000; bump.(self, 0, 60_000, 64) if pad == 1 }
end

# 7.3 A slit abutting a pad or a MIM, and 5 nm on it; 5.25 TopMetal2 beside a wide line.
sheet "slits", gap: 10_000, width: 1_000_000, turned: true do
  METAL_IDS.each do |id, m|
    slit = :"#{m}_slit"
    pair("Slt.e.#{id}", 0, 5) { |v| open_pad.(self, 0, 0, 40_000, 40_000); rect m, -10_000, 0, 40_000, 40_000; rect slit, -3_000, 10_000, v, 20_000 }
    pair("Slt.e1_#{id}", 0, 5) { |v| rect :mim, 0, 0, 4_000, 4_000; rect m, -10_000, -2_000, 6_000, 6_000; rect slit, -3_000, 0, v, 4_000 }
  end
  pair("TM2.bR", 5_000, 4_995) { |v| rect :topmetal2, 0, 0, 60_000, 5_005; rect :topmetal2, 0, 5_005 + v, 60_000, 8_000 + v }
  pair("TM2.bR", 50_000, 50_005) { |v| rect :topmetal2, 0, 0, 60_000, 5_005; rect :topmetal2, 0, 8_000, v, 11_000 }
  pair("TM2.bR", 5_000, 5_005) { |v| rect :topmetal2, 0, 0, 60_000, v; rect :topmetal2, 0, v + 3_000, 60_000, v + 6_000 }
  # 5.16, 5.17, 5.25 A gap one shape closes: a stub folded back beside a wide line at the space, at the run and at
  # the width, two wide lines joined at one end, and a step in a wide line's side.
  back = ->(pen, m, w, run, gap, arm) { pen.rect m, 0, 0, w, run; pen.rect m, w + gap, -arm, w + gap + arm, run; pen.rect m, 0, -arm, w + gap, 0 }
  lines = METALS.each_with_index.flat_map { |m, i| [["M#{i + 1}.e", m, i == 0 ? 300 : 390, 1_000, i == 0 ? 220 : 240, 200], ["M#{i + 1}.f", m, 10_000, 10_000, 600, 1_000]] }
  (lines << ["TM2.bR", :topmetal2, 5_000, 50_000, 5_000, 3_000]).each do |id, m, wide, run, space, arm|
    pair(id, space, space - 5) { |v| back.(self, m, 2 * wide, 2 * run, v, arm) }
    pair(id, run, run + 5) { |v| back.(self, m, 2 * wide, v, space - 5, arm) }
    pair(id, wide, wide + 5) { |v| back.(self, m, v, 2 * run, space - 5, arm) }
    pair(id, space, space - 5) { |v| 2.times { |i| rect m, i * (2 * wide + v), 0, i * (2 * wide + v) + 2 * wide, 2 * run }; rect m, 0, -arm, 4 * wide + v, 0 }
    pair(id, 1, 0) { |step| step == 1 ? (rect m, 0, 0, 2 * wide, 2 * run; rect m, 2 * wide, 0, 4 * wide, 2 * run - space) : back.(self, m, 2 * wide, 2 * run, space - 10, arm) }
  end
end

# 5.1, 5.3 Wells on two nets, or on one through the Metal1 between their ties.
sheet "wells", gap: 10_000, width: 300_000 do
  tie = ->(pen, x, y) { pen.rect :activ, x, y, x + 500, y + 500; pen.rect :cont, x + 170, y + 170, x + 330, y + 330; pen.rect :metal1, x, y, x + 500, y + 500 }
  strap = ->(pen, x1, x2, y) { pen.rect :metal1, x1, y, x2, y + 500 }
  wells = ->(pen, a, b, v, w) { pen.rect a, 0, 0, w, 4_000; pen.rect b, w + v, 0, w + v + w, 4_000 }
  pair("NW.b", 620, 615) { |v| wells.(self, :nwell, :nwell, v, 2_000); tie.(self, 700, 700); tie.(self, 2_700 + v, 700); strap.(self, 700, 3_200 + v, 700) }
  pair("NW.b1", 1_800, 1_795) { |v| wells.(self, :nwell, :nwell, v, 2_000); tie.(self, 700, 700); tie.(self, 2_700 + v, 700) }
  # one net at 1 um, and two nets with PWell:block over the whole gap
  pair("NW.b1", 1, 0) { |one| wells.(self, :nwell, :nwell, 1_000, 2_000); tie.(self, 700, 700); tie.(self, 3_700, 700); strap.(self, 700, 4_200, 700) if one == 1 }
  pair("NW.b1", 4_000, 3_000) { |v| wells.(self, :nwell, :nwell, 1_000, 2_000); rect :pwell_block, 2_000, 0, 3_000, v }
  # one drawn nBuLay under both wells joins them
  pair("NW.b1", 1, 0) { |one| wells.(self, :nwell, :nwell, 1_000, 2_000); rect :nbulay, 500, 500, 4_500, 3_500 if one == 1 }
  # the p-well left between a PWell:block that meets one well and the other well
  pair("NW.b1", 1_800, 1_795) { |v| wells.(self, :nwell, :nwell, 1_000 + v, 2_000); rect :pwell_block, 1_500, 0, 3_000, 4_000 }
  pair("NBL.c", 3_200, 3_195) { |v| wells.(self, :nbulay, :nbulay, v, 3_000) }
  # generated within wells 3 and 4 um wide, 1 um from their edges
  [3_000, 4_000].each { |w| pair("NBL.c", 3_200, 3_195) { |v| wells.(self, :nwell, :nwell, v - 2_000, w) } }
  pair("NBL.c", 1, 0) do |one|
    wells.(self, :nbulay, :nbulay, 2_500, 3_000)
    [500, 6_000].each { |x| rect :nwell, x, 1_000, x + 2_000, 3_000; tie.(self, x + 700, 1_700) }
    strap.(self, 1_200, 7_200, 1_700) if one == 1
  end
  pair("NBL.b", 1_500, 1_495) do |v|
    wells.(self, :nbulay, :nbulay, v, 3_000)
    [500, 3_500 + v].each { |x| rect :nwell, x, 1_000, x + 2_000, 3_000; tie.(self, x + 700, 1_700) }
    strap.(self, 1_200, 4_700 + v, 1_700)
  end
  pair("NBL.c", 3_200, 3_195) { |v| wells.(self, :nbulay, :nbulay, v + 1_000, 3_000); rect :pwell_block, 2_500, 0, 4_000, 4_000 }
  pair("NBL.d", 2_200, 2_195) { |v| wells.(self, :nbulay, :nwell, v, 2_000) }
  pair("NW.b1", 1_800, 1_795) { |v| rect :nwell, 0, 0, 5_000, 4_000; rect :nwell, 5_000 + v, 0, 7_000 + v, 4_000 }
  pair("NBL.d", 2_200, 2_195) { |v| wells.(self, :nwell, :nwell, v - 1_000, 4_000) }
  pair("NBL.d", 1, 0) do |one|
    wells.(self, :nbulay, :nwell, 2_000, 2_500)
    rect :nwell, 200, 1_000, 2_300, 3_000
    [700, 5_000].each { |x| tie.(self, x, 1_700) }
    strap.(self, 700, 5_500, 1_700) if one == 1
  end
  pair("NBL.d", 2_200, 2_195) { |v| rect :nwell, 0, 0, 2_000, 4_000; rect :pwell_block, 1_500, 0, 3_000, 4_000; rect :nbulay, 3_000 + v, 0, 6_000 + v, 4_000 }
  { "NBL.e" => 1_000, "NBL.f" => 500 }.each do |id, at|
    beside = lambda do |pen, v, one|
      pen.rect :nbulay, 0, 0, 3_000, 3_000
      pen.rect :nwell, 200, 500, 2_300, 2_500
      [700, 3_000 + v].each { |x| tie.(pen, x, 1_200) }
      pen.rect :psd, 3_000 + v - 100, 1_100, 3_600 + v, 1_800 if id == "NBL.f"
      strap.(pen, 700, 3_500 + v, 1_200) if one
    end
    pair(id, at, at - 5) { |v| beside.(self, v, false) }
    pair(id, at - 5, at - 10) { |v| beside.(self, v, v == at - 5) }
  end
end

# The members of a rule of several parts, each where the others are silent:
# a space beside a notch, one layer of a list, a maximum beside its minimum.
# `apart` draws two squares of side `a`, `notched` one shape with a slot.
apart = ->(pen, l, v, a) { pen.rect l, 0, 0, a, a; pen.rect l, a + v, 0, 2 * a + v, a }
notched = ->(pen, l, v, a) { pen.poly l, [0, 0], [2 * a + v, 0], [2 * a + v, 2 * a], [a + v, 2 * a], [a + v, a], [a, a], [a, 2 * a], [0, 2 * a] }
sheet "members", gap: 12_000, width: 500_000 do
  # NW.b and NBL.b hold one net: the space is on the sheet "wells", with straps.
  pair("NW.b", 620, 615) { |v| notched.(self, :nwell, v, 1_000) }
  pair("NBL.b", 1_500, 1_495) { |v| notched.(self, :nbulay, v, 2_000) }
  { "PWB.b" => [:pwell_block, 620, 1_000], "Act.b" => [:activ, 210, 400],
    "TGO.e" => [:thickgateox, 860, 1_000], "Gat.b" => [:gatpoly, 180, 400], "pSD.b" => [:psd, 310, 600], "M1.b" => [:metal1, 180, 290],
    "M2.b" => [:metal2, 210, 390], "M3.b" => [:metal3, 210, 390], "M4.b" => [:metal4, 210, 390], "M5.b" => [:metal5, 210, 390],
    "TM1.b" => [:topmetal1, 1_640, 2_000], "TM2.b" => [:topmetal2, 2_000, 3_000], "Pas.b" => [:passiv, 3_500, 3_000] }.each do |id, (layer, at, a)|
    [apart, notched].each { |shape| pair(id, at, at - 5) { |v| shape.(self, layer, v, a) } }
  end
  { "AFil.c" => [:activ_filler, 1_100, %i[cont gatpoly]], "AFil.d" => [:activ_filler, 1_000, %i[nwell nbulay]],
    "GFil.d" => [:gatpoly_filler, 1_100, %i[activ gatpoly cont psd nsd_block salblock]], "GFil.e" => [:gatpoly_filler, 1_100, %i[nwell nbulay]] }.each do |id, (fill, at, others)|
    others.each { |l| pair(id, at, at - 5) { |v| rect fill, 0, 0, 2_000, 2_000; l == :cont ? contact.(self, 2_000 + v, 0) : rect(l, 2_000 + v, 0, 4_000 + v, 2_000) } }
  end
  %i[nsd_block salblock].each { |l| pair("AFil.j", 250, 245) { |v| rect :pwell_block, -3_000, -3_000, 5_000, 5_000; rect :activ_filler, 0, 0, 2_000, 2_000; rect l, -v, -1_000, 3_000, 3_000 } }
  # Corner to corner: 50 by 50 is 70.7, 50 by 45 is 67.3.
  pair("Gat.d", 50, 45) { |v| rect :gatpoly, 0, 0, 400, 400; rect :activ, 450, 400 + v, 2_000, 1_000; rect :gatpoly, 1_500, 0, 1_700, 1_500 }
  pair("Gat.d", 50, 45) { |v| rect :gatpoly, 0, 0, 400, 2_000; rect :activ, -300, 500, 700, 1_000; rect :activ, 450, 2_000 + v, 1_000, 2_600 }
  %i[activ gatpoly].each { |l| pair("Sal.d", 200, 195) { |v| rect :salblock, 0, 0, 1_000, 1_000; rect l, 1_000 + v, 0, 2_000 + v, 1_000 } }
  pair("Cnt.a", 160, 165) { |v| rect :cont, 0, 0, v, v; %i[activ metal1].each { |l| rect l, -200, -200, 400, 400 } }
  pair("CntB.b", 280, 275) { |v| poly :cont, [0, 0], [320 + v, 0], [320 + v, 1_000], [160 + v, 1_000], [160 + v, 160], [160, 160], [160, 1_000], [0, 1_000]; %i[activ metal1].each { |l| rect l, -200, -200, 800, 1_200 } }
  { "M1" => :metal1, "M2" => :metal2, "M3" => :metal3, "M4" => :metal4, "M5" => :metal5, "TM1" => :topmetal1 }.each { |n, l| pair("Slt.c.#{n}", 30_000, 30_005) { |v| rect l, 0, 0, v, 40_000 } }
  pair("Rhi.c", 180, 175) { |v| resistor.(self, :rhigh, imp: v, nimp: 200) }
  pair("Rhi.c", 180, 175) { |v| resistor.(self, :rhigh, nimp: v) }
  pair("npnG2.b", 1, 0) { |tie| tie == 1 ? hbt.(self, "npn13G2", 900) : (rect :trans, 0, 0, 5_000, 9_000; text :text, 1_000, 500, "npn13G2") }
  # One 45-degree direction at a time: an allowed list that gained the other would pass.
  { cont: [160, :activ, :metal1], via1: [190, :metal1, :metal2], via2: [190, :metal2, :metal3], via3: [190, :metal3, :metal4], via4: [190, :metal4, :metal5],
    topvia1: [420, :metal5, :topmetal1], topvia2: [900, :topmetal1, :topmetal2], vmim: [420, :metal5, :topmetal1] }.each do |cut, (a, below, above)|
    [true, false].each do |falls|
      pair("#{cut}_drw_Angle90", 0, 100) do |v|
        [below, above].each { |l| rect l, -1_000, -1_000, 2_000, 2_000 }
        poly cut, *(falls ? [[0, v], [v, 0], [a, 0], [a, a], [0, a]] : [[0, 0], [a - v, 0], [a, v], [a, a], [0, a]])
      end
    end
  end
  # A TopVia1 5 nm over the edge of its MIM.
  pair("MIM.h", 0, 5) { |v| rect :metal5, -1_000, -1_000, 6_000, 6_000; rect :topmetal1, -1_000, -1_000, 6_000, 6_000; rect :mim, 0, 0, 5_000, 5_000; [4_580 + v, 2_000].each { |x| rect :topvia1, x, 2_000, x + 420, 2_420 } }
end
sheet "seal_cuts", gap: 20_000, width: 1_000_000 do
  { "Seal.c" => [:cont, 160], "Seal.c1.Via1" => [:via1, 190], "Seal.c1.Via2" => [:via2, 190], "Seal.c1.Via3" => [:via3, 190], "Seal.c1.Via4" => [:via4, 190],
    "Seal.c2" => [:topvia1, 420], "Seal.c3" => [:topvia2, 900] }.each do |id, (cut, at)|
    [-5, 5].each { |by| pair(id, at, at + by) { |v| seal.(self); ring cut, -10_000, -10_000, 70_000, 70_000, v } }
  end
end
