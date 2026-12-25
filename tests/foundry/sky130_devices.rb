# The SKY130 devices SkyWater's repository holds no layout of, one a file:
# klayout -b -r sky130_devices.rb -rd out=<dir> writes <dir>/<device>.gds.
# The layers of each device are the row of SkyWater's device table it
# stands in; the sizes are ones its models cover. devices.zig says "us" of them.
LAYERS = {
  diff: [65, 20], tap: [65, 44], nwell: [64, 20], dnwell: [64, 18], pwres: [64, 13], hvtr: [18, 20], lvtn: [125, 44], hvtp: [78, 44],
  hvi: [75, 20], tunm: [80, 20], nsdm: [93, 44], psdm: [94, 20], rpm: [86, 20], urpm: [79, 20], poly: [66, 20], poly_res: [66, 13],
  diff_res: [65, 13], npc: [95, 20], licon: [66, 44], li: [67, 20], li_res: [67, 13], mcon: [67, 44], met1: [68, 20], met1_res: [68, 13],
  met2: [69, 20], met2_res: [69, 13], met3: [70, 20], met3_res: [70, 13], via3: [70, 44], capm: [89, 44], met4: [71, 20],
  met4_res: [71, 13], via4: [71, 44], cap2m: [97, 44], met5: [72, 20], met5_res: [72, 13],
  areaid_diode: [81, 23], areaid_esd: [81, 19], areaid_lvnative: [81, 60], areaid_photo: [81, 81]
}.freeze

# One device: `box` draws in nanometres, `cut` a licon with its li (and npc).
class Drawing
  def initialize(name)
    @layout = RBA::Layout::new
    @layout.dbu = 0.001
    @cell = @layout.create_cell("sky130_fd_pr__#{name}")
    # The substrate's tap ring, 30 um inside, and its contact.
    [[-8000, -8000, 38000, -7000], [-8000, 37000, 38000, 38000], [-8000, -8000, -7000, 38000], [37000, -8000, 38000, 38000]].each do |x0, y0, x1, y1|
      box(:tap, x0, y0, x1, y1)
      box(:li, x0, y0, x1, y1)
      box(:psdm, x0 - 130, y0 - 130, x1 + 130, y1 + 130)
    end
    cut(-7500, -7500)
  end

  def box(layer, x0, y0, x1, y1)
    @cell.shapes(@layout.layer(*LAYERS.fetch(layer))).insert(RBA::Box::new(x0, y0, x1, y1))
  end

  def cut(x, y, poly = false)
    box(:licon, x - 85, y - 85, x + 85, y + 85)
    box(:li, x - 165, y - 165, x + 165, y + 165)
    box(:npc, x - 190, y - 190, x + 190, y + 190) if poly
  end

  # An nwell around a device `h` high, tapped above it.
  def well(h = 0)
    box(:nwell, -2000, -2000, 6000, h + 8000)
    box(:tap, -1000, h + 5000, 4000, h + 6000)
    box(:nsdm, -1130, h + 4870, 4130, h + 6130)
    cut(1000, h + 5500)
  end

  def write = @layout.write(File.join($out, "#{@cell.name}.gds"))
end

def draw(name)
  d = Drawing::new(name)
  yield d
  d.write
end

def mos(name, type, w, l, *marks)
  draw(name) do |d|
    d.well(w) if type == :p
    d.box(:diff, 0, 0, 1000 + l, w)
    d.box(:poly, 500, -600, 500 + l, w + 130)
    d.box(type == :p ? :psdm : :nsdm, -130, -130, 1130 + l, w + 130)
    d.cut(250, w / 2)
    d.cut(750 + l, w / 2)
    if l > 300
      d.cut(500 + l / 2, -400, true)
    else
      d.box(:poly, 300, -800, 700 + l, -400)
      d.cut(500 + l / 2, -600, true)
    end
    marks.each { |m| d.box(m, -200, -200, 1200 + l, w + 200) }
  end
end

def diode(name, type, *marks)
  draw(name) do |d|
    d.well if type == :p
    d.box(:diff, 0, 0, 2000, 2000)
    d.box(type == :p ? :psdm : :nsdm, -130, -130, 2130, 2130)
    d.box(:areaid_diode, 0, 0, 2000, 2000)
    d.cut(1000, 1000)
    marks.each { |m| d.box(m, -200, -200, 2200, 2200) }
  end
end

def poly_resistor(name, w, l, *marks)
  draw(name) do |d|
    d.box(:poly, 0, 0, w, l + 4000)
    d.box(:poly_res, 0, 2000, w, 2000 + l)
    marks.each { |m| d.box(m, -300, -300, w + 300, l + 4300) }
    [1000, l + 3000].each { |y| d.cut(w / 2, y, true) }
  end
end

def diff_resistor(name, type, *marks)
  draw(name) do |d|
    if type == :p
      d.box(:nwell, -1500, -1500, 6000, 14000)
      d.box(:tap, 4000, 0, 4500, 3000)
      d.box(:nsdm, 3870, -130, 4630, 3130)
      d.cut(4250, 1000)
    end
    d.box(:diff, 0, 0, 1000, 8000)
    d.box(:diff_res, 0, 2000, 1000, 6000)
    d.box(type == :p ? :psdm : :nsdm, -130, -130, 1130, 8130)
    marks.each { |m| d.box(m, -300, -300, 1300, 8300) }
    [1000, 7000].each { |y| d.cut(500, y) }
  end
end

mos("nfet_01v8", :n, 1000, 150)
mos("nfet_01v8_lvt", :n, 1000, 150, :lvtn)
mos("nfet_g5v0d10v5", :n, 1000, 500, :hvi)
mos("nfet_05v0_nvt", :n, 1000, 900, :hvi, :lvtn)
mos("nfet_03v3_nvt", :n, 1000, 500, :hvi, :lvtn, :areaid_lvnative)
mos("esd_nfet_01v8", :n, 20350, 165, :areaid_esd)
mos("esd_nfet_g5v0d10v5", :n, 17500, 550, :hvi, :areaid_esd)
mos("esd_nfet_05v0_nvt", :n, 17500, 900, :hvi, :lvtn, :areaid_esd)
mos("pfet_01v8", :p, 1000, 150)
mos("pfet_01v8_lvt", :p, 1000, 350, :lvtn)
mos("pfet_01v8_hvt", :p, 1000, 150, :hvtp)
mos("pfet_01v8_mvt", :p, 1680, 150, :hvtr)
mos("pfet_g5v0d10v5", :p, 1000, 500, :hvi)
mos("esd_pfet_g5v0d10v5", :p, 14500, 550, :hvi, :areaid_esd)

diode("diode_pw2nd_05v5", :n)
diode("diode_pw2nd_05v5_lvt", :n, :lvtn)
diode("diode_pw2nd_05v5_nvt", :n, :hvi, :lvtn)
diode("diode_pw2nd_11v0", :n, :hvi)
diode("diode_pd2nw_05v5", :p)
diode("diode_pd2nw_05v5_lvt", :p, :lvtn)
diode("diode_pd2nw_05v5_hvt", :p, :hvtp)
diode("diode_pd2nw_11v0", :p, :hvi)
draw("photodiode") do |d|
  d.box(:dnwell, 0, 0, 3000, 3000)
  d.box(:nwell, 1080, 1080, 1920, 1920)
  d.box(:tap, 1295, 1295, 1705, 1705)
  d.box(:nsdm, 1170, 1170, 1830, 1830)
  d.cut(1500, 1500)
  d.box(:areaid_photo, 0, 0, 3000, 3000)
end

poly_resistor("res_generic_po", 350, 5000)
{ "0p35" => 350, "0p69" => 690, "1p41" => 1410, "2p85" => 2850, "5p73" => 5730 }.each do |tag, w|
  poly_resistor("res_high_po_#{tag}", w, 5000, :rpm, :psdm)
  poly_resistor("res_xhigh_po_#{tag}", w, 5000, :urpm, :psdm)
end
diff_resistor("res_generic_nd", :n)
diff_resistor("res_generic_pd", :p)
diff_resistor("res_generic_nd__hv", :n, :hvi)
diff_resistor("res_generic_pd__hv", :p, :hvi)
draw("res_generic_l1") do |d|
  d.box(:li, 0, 0, 1000, 8000)
  d.box(:li_res, 0, 2000, 1000, 6000)
end
(1..5).each do |n|
  draw("res_generic_m#{n}") do |d|
    d.box(:"met#{n}", 0, 0, 2000, 8000)
    d.box(:"met#{n}_res", 0, 2000, 2000, 6000)
  end
end
draw("res_iso_pw") do |d|
  d.box(:dnwell, -1000, -1000, 8000, 16000)
  [[-1400, -1400, 1000, 16400], [6000, -1400, 8400, 16400], [-1400, -1400, 8400, 1000], [-1400, 14000, 8400, 16400]].each { |b| d.box(:nwell, *b) }
  [2000, 12000].each do |y|
    d.box(:tap, 2000, y, 5000, y + 1000)
    d.box(:psdm, 1870, y - 130, 5130, y + 1130)
    d.cut(3500, y + 500)
  end
  d.box(:pwres, 1000, 3500, 6000, 11500)
end

draw("cap_mim_m3_1") do |d|
  d.box(:met3, 0, 0, 6000, 6000)
  d.box(:capm, 500, 500, 5500, 5500)
  d.box(:via3, 2000, 2000, 2200, 2200)
  d.box(:met4, 1500, 1500, 2700, 2700)
  d.box(:via3, 5700, 2000, 5900, 2200)
  d.box(:met4, 5600, 1500, 6400, 2700)
end
draw("cap_mim_m3_2") do |d|
  d.box(:met4, 0, 0, 6000, 6000)
  d.box(:cap2m, 500, 500, 5500, 5500)
  d.box(:via4, 2000, 2000, 2800, 2800)
  d.box(:met5, 1500, 1500, 3300, 3300)
end
{ "lvt" => [], "hvt" => [:hvtp] }.each do |name, marks|
  draw("cap_var_#{name}") do |d|
    d.box(:nwell, -1500, -1500, 4000, 4500)
    d.box(:tap, 0, 0, 2000, 3000)
    d.box(:poly, 700, -800, 1300, 3130)
    d.box(:nsdm, -130, -130, 2130, 3130)
    marks.each { |m| d.box(m, -1500, -1500, 4000, 4500) }
    d.cut(300, 1500)
    d.cut(1700, 1500)
    d.cut(1000, -500, true)
  end
end
# The SONOS FET of the "star" cell; its name in the foundry's deck starts
# with sky130_fd_bs_flash.
draw("special_sonosfet_star") do |d|
  d.box(:dnwell, -3000, -3000, 5000, 5000)
  d.box(:diff, 0, 0, 1220, 450)
  d.box(:poly, 500, -600, 720, 580)
  d.box(:nsdm, -130, -130, 1350, 580)
  d.box(:tunm, 300, -100, 920, 550)
  d.box(:lvtn, -200, -200, 1400, 650)
end
