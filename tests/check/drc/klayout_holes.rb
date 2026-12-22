# The KLayout side of tests/check/drc/klayout_holes.zig: the same selections
# by hole count on the same structures, by KLayout's own merge and
# `Region#with_holes` (corners joined, KLayout's default merge).
#
# Input ($input): "S <index>" opens a structure; "P x y x y ..." adds a
# polygon to it. Output (stdout): one line "<rule> <index> <area>" per merged
# figure the rule's selection keeps.
#   none  no hole        one   exactly one
#   any   one or more    many  two or more    few  at most two

Rules = {
  "none" => ->(r) { r.with_holes(0, false) },
  "one"  => ->(r) { r.with_holes(1, false) },
  "any"  => ->(r) { r.with_holes(1, nil, false) },
  "many" => ->(r) { r.with_holes(2, nil, false) },
  "few"  => ->(r) { r.with_holes(0, 3, false) },
}

structures = {}
File.foreach($input) do |line|
  f = line.split
  if f[0] == "S"
    structures[f[1].to_i] = RBA::Region.new
  else
    pts = f[1..].map(&:to_i).each_slice(2).map { |x, y| RBA::Point.new(x, y) }
    structures.values.last.insert(RBA::Polygon.new(pts, true))
  end
end
structures.each do |i, region|
  Rules.each { |name, keep| keep.(region).each { |p| puts "#{name} #{i} #{p.area}" } }
end
