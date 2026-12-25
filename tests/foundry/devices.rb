# The KLayout half of devices.zig: many layouts through one run of a
# foundry's LVS deck, which costs seconds to start and milliseconds a device.
#   -rd mode=sheet  -rd list=F -rd out=G.gds : the layouts F names, a line each, side by side in one cell SHEET;
#                                              G.gds.x holds a line each: the left edge in micrometres, the top
#                                              cell's name and the stream pairs it draws, `1/0,2/0`, tabs between.
#                                              -rd stops=N,M : the layouts N and M have their lines and are not placed.
#   -rd mode=split  -rd list=G.gds.x -rd db=D -rd cir=C -rd out=O : the netlist C the deck wrote of the sheet
#                                              as one `<O>/<i>.sp` a layout, each device filed by its place in D.
case $mode
when "sheet"
  sheet = RBA::Layout::new
  sheet.dbu = 0.001
  top = sheet.create_cell("SHEET")
  x = 0
  File.open($out + ".x", "w") do |table|
    File.readlines($list, chomp: true).each do |file|
      drawn = RBA::Layout::new
      drawn.read(file)
      tops = drawn.top_cells
      raise "#{file}: #{tops.size} top cells" if tops.size != 1
      cell = sheet.create_cell(tops[0].name)
      cell.copy_tree(tops[0])
      box = cell.bbox
      stops = $stops.split(",").include?(File.basename(file, ".gds"))
      top.insert(RBA::CellInstArray::new(cell.cell_index, RBA::Trans::new(x - box.left, -box.bottom))) unless stops
      pairs = drawn.layer_infos.map { |i| "#{i.layer}/#{i.datatype}" }.join(",")
      table.puts([x * sheet.dbu, tops[0].name, pairs].join("\t"))
      x += box.width + 20000
    end
  end
  sheet.write($out)
when "split"
  left = File.readlines($list).map { |row| row.split("\t").first.to_f }
  db = RBA::LayoutVsSchematic::new
  db.read($db)
  # IHP's deck states an rfmode on every MOS card, which its own comparison ignores.
  cards = File.read($cir).gsub(/\n\+/, "").gsub(/ rfmode=\d/, "").lines.grep(/\A[^*.\s]/)
  layers = db.layer_indexes.map { |i| db.layer_by_index(i) }.compact
  # The middle of a net that lies in one layout, in micrometres; nil for the substrate's.
  middle = lambda do |net|
    box = layers.map { |l| db.shapes_of_net(net, l, true).bbox }.reduce(:+)
    box = box.to_dtype(db.internal_layout.dbu)
    box.center.x if !box.empty? && left.rindex { |l| l <= box.left + 1 } == left.rindex { |l| l <= box.right + 1 }
  end
  # Both files list the devices in one order; the numbers in their names differ.
  devices = db.netlist.circuit_by_name("SHEET").each_device.to_a
  raise "#{cards.size} devices in the netlist, #{devices.size} in the database" if cards.size != devices.size
  # The text of a card, with a letter in front: IHP's deck starts an npn13G2L's with its number.
  card_text = lambda { |card| card.gsub("\\", "").gsub("$", "_").gsub("|", "_or_").sub(/\A(?=\d)/, "X") }
  filed = left.map { [] }
  cards.zip(devices) do |card, d|
    raise "#{card}: #{d.device_class.name} in the database" unless card.downcase.split.include?(d.device_class.name.downcase)
    x = d.trans.disp.x
    if d.trans.disp == RBA::DVector::new
      # A device the deck joined of several keeps no place; the nets on its terminals do.
      nets = d.device_class.terminal_definitions.map { |t| d.net_for_terminal(t.id) }.compact
      x = nets.lazy.map(&middle).find(&:itself) || raise("#{card}: on no net of one layout")
    end
    filed[left.rindex { |l| l <= x + 1 }] << card
  end
  filed.each_with_index do |c, i|
    File.write(File.join($out, "#{i}.sp"), ".subckt SHEET\n#{c.map(&card_text).join}.ends\n")
  end
else raise "mode #{$mode}"
end
