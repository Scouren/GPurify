# The KLayout side of tests/check/drc/klayout_any.zig: the same rules on
# the same any-angle and curved structures, by KLayout's own engine.
#
# Input ($input): "S <index>" opens a structure; "P <layer> x y x y ..." adds
# a polygon to it. Output (stdout): one line "<rule> <index> <value>" per
# pair or edge KLayout's check returns at the rule's limit, the value a
# length floored to the database unit, computed exactly from the two
# original edges the returned parts lie on (KLayout rounds a part's cut
# ends onto the grid, so a part's own length or gap can be a unit off):
# KLayout decides which pairs are findings, the value only names them.
# A part KLayout shrank to a point (a vertex two edges share) names no one
# edge: such a pair is measured between its two parts.
#
# Each rule and the KLayout operation that states its reading, on met1
# merged:
#   w   width_check(60, euclidian): a figure's own edges, KLayout's width
#   sp  isolated_check(60, euclidian): edges of two different figures
#   dw  the w pairs whose two original edges are both diagonal (neither
#       horizontal nor vertical): LEF DIAGWIDTH's reading
#   ds  the sp pairs whose two original edges are both diagonal
#   de  each diagonal edge of the merged figures shorter than 80: its
#       length floored

Lim = { w: 60, sp: 60, de: 80 }

def diag?(e)
  e.dx != 0 && e.dy != 0
end

def pt_d2(p, e)
  dx = e.p2.x - e.p1.x
  dy = e.p2.y - e.p1.y
  l2 = dx * dx + dy * dy
  return (p.x - e.p1.x)**2 + (p.y - e.p1.y)**2 if l2 == 0
  t = Rational((p.x - e.p1.x) * dx + (p.y - e.p1.y) * dy, l2)
  t = [[t, 0].max, 1].min
  fx = e.p1.x + t * dx - p.x
  fy = e.p1.y + t * dy - p.y
  fx * fx + fy * fy
end

def seg_d2(a, b)
  return 0 if a.intersects?(b)
  [pt_d2(a.p1, b), pt_d2(a.p2, b), pt_d2(b.p1, a), pt_d2(b.p2, a)].min
end

def floor_len(d2)
  Integer.sqrt(d2.floor)
end

# The original edge `part` lies on: both its ends within one unit of it
# (KLayout rounds a cut point onto the grid), the nearest such edge.
def original(part, edges)
  best = nil
  edges.each do |o|
    d = [pt_d2(part.p1, o), pt_d2(part.p2, o)].max
    best = [d, o] if d <= 2 && (best.nil? || d < best[0])
  end
  best && best[1]
end

def point?(e)
  e.dx == 0 && e.dy == 0
end

# Each returned pair as [value, both diagonal]: from the original edges, or
# from the parts when one is a point or has no original.
def pairs(eps, edges)
  eps.each.map do |ep|
    a = point?(ep.first) ? nil : original(ep.first, edges)
    b = point?(ep.second) ? nil : original(ep.second, edges)
    if a.nil? || b.nil?
      [floor_len(seg_d2(ep.first, ep.second)), false]
    else
      [floor_len(seg_d2(a, b)), diag?(a) && diag?(b)]
    end
  end
end

def check(index, polys)
  m1 = RBA::Region.new
  polys.each { |p| m1.insert(p) }
  m1.merge
  edges = m1.edges.each.to_a
  e = RBA::Metrics::Euclidian
  w = pairs(m1.width_check(Lim[:w], false, e), edges)
  sp = pairs(m1.isolated_check(Lim[:sp], false, e), edges)
  w.each { |v, d| puts "w #{index} #{v}"; puts "dw #{index} #{v}" if d }
  sp.each { |v, d| puts "sp #{index} #{v}"; puts "ds #{index} #{v}" if d }
  edges.each { |x| puts "de #{index} #{Integer.sqrt(x.sq_length)}" if diag?(x) && x.sq_length < Lim[:de]**2 }
end

index = nil
polys = []
File.readlines($input).each do |line|
  f = line.split
  if f[0] == 'S'
    check(index, polys) unless index.nil?
    index = f[1].to_i
    polys = []
  else
    pts = f[2..].each_slice(2).map { |x, y| RBA::Point.new(x.to_i, y.to_i) }
    polys << RBA::Polygon.new(pts)
  end
end
check(index, polys) unless index.nil?
