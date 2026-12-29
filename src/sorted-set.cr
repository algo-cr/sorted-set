# Zero-dependency, pure-Crystal Redis-style sorted set backed by a compact
# order-statistic skip list and hash table:
#
# - `O(1)` score lookup (`#score`, `#[]?`, `#includes?`)
# - `O(log N)` insert, update, remove, increment, rank, reverse rank,
#   index-range lookup, and score-range lookup
# - Compact node layout: level-0 forward/backward pointers sit inline in every
#   node; upper-level `Slice(Link)` arrays are allocated only for the ~25% of
#   nodes with height > 1.
# - Optional custom member tie-breaker comparator for non-`Comparable` or union
#   member types.
#
# ```
# require "sorted-set"
#
# zset = SortedSet::Set(String, Float64).new
# zset.add("alice", 150.0)
# zset.add("bob", 200.0)
# zset.rank("bob", reverse: true) # => 0
# zset.range(0, 1, reverse: true) # => [Entry("bob", 200.0), Entry("alice", 150.0)]
# ```
module SortedSet
  # Current shard version.
  VERSION = "1.0.0"
end

require "./sorted_set/set"
