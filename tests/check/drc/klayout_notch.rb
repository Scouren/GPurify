# The KLayout side of tests/check/drc/klayout_notch.zig: which figures of a
# structure are narrower than each distance, across their material or across
# empty space, by KLayout's own `Region#width_check` and `Region#notch_check`
# (Euclidean, shielded as by default). A point where a figure meets itself is
# a width of 0 and, to GPurify, no notch: zero distances are left out there.
#
# Input ($input): "S <index>" opens a structure; "P x y ..." adds a polygon.
# Output (stdout): "<corner|facing> <width|notch> <index> <distance> l b r t"
# per narrow figure, its box; `facing` when the projection metric has it too.

LIMITS = $limits.split(",").map(&:to_i)
Never = RBA::Region::NeverIncludeZeroDistance

def notch(fig, d, metric)
  fig.notch_check(d, false, metric, nil, nil, nil, true, false, RBA::Region::IgnoreProperties, Never)
end

def width(fig, d, metric) = fig.width_check(d, false, metric)

def check(index, drawn)
  drawn.merged.each do |poly|
    fig = RBA::Region.new(poly)
    fig.merged_semantics = false
    b = poly.bbox
    LIMITS.product([:width, :notch]).each do |d, gap|
      next if method(gap).call(fig, d, RBA::Region::Euclidian).is_empty?
      kind = method(gap).call(fig, d, RBA::Region::Projection).is_empty? ? "corner" : "facing"
      puts "#{kind} #{gap} #{index} #{d} #{b.left} #{b.bottom} #{b.right} #{b.top}"
    end
  end
end

index = nil
drawn = RBA::Region.new
File.foreach($input) do |line|
  f = line.split
  if f[0] == "S"
    check(index, drawn) if index
    index = f[1].to_i
    drawn = RBA::Region.new
  else
    drawn.insert(RBA::Polygon.new(f[1..].map(&:to_i).each_slice(2).map { |x, y| RBA::Point.new(x, y) }))
  end
end
check(index, drawn) if index
