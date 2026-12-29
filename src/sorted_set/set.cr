module SortedSet
  # A member/score pair stored in a `SortedSet::Set`.
  struct Entry(M, S)
    getter member : M
    getter score : S

    def initialize(@member : M, @score : S)
    end
  end

  # Ranked/scored collection supporting `O(1)` score lookups and `O(log N)`
  # ordered insertion, removal, rank queries, and index/score-range scans via a
  # compact order-statistic skip list (level-0 links inline; upper levels
  # allocated only for the ~25% of nodes with height > 1).
  #
  # Ties on equal scores are broken using `M#<=>` when available, or a custom
  # comparator block passed to `.new(&comparator)`.
  class Set(M, S)
    include Enumerable(Entry(M, S))

    private MAX_LEVEL = 16

    private struct Link(M, S)
      property node : SkipNode(M, S)?
      property span : Int32

      def initialize(@node : SkipNode(M, S)? = nil, @span : Int32 = 0)
      end
    end

    private class SkipNode(M, S)
      getter member : M
      getter score : S
      property prev : SkipNode(M, S)? = nil
      property next0 : SkipNode(M, S)? = nil
      # Upper levels (1..level-1), nil for the ~75% of nodes with height 1.
      @upper : Slice(Link(M, S))?

      def self.sentinel(max_level : Int32) : SkipNode(M, S)
        new(max_level)
      end

      protected def initialize(max_level : Int32)
        @member = uninitialized M
        @score = uninitialized S
        @upper = max_level > 1 ? Slice(Link(M, S)).new(max_level - 1) { Link(M, S).new } : nil
      end

      def initialize(@member : M, @score : S, level : Int32)
        @upper = level > 1 ? Slice(Link(M, S)).new(level - 1) { Link(M, S).new } : nil
      end

      @[AlwaysInline]
      def entry : Entry(M, S)
        Entry(M, S).new(@member, @score)
      end

      @[AlwaysInline]
      def forward(i : Int32) : SkipNode(M, S)?
        i == 0 ? @next0 : @upper.not_nil!.to_unsafe[i - 1].node
      end

      @[AlwaysInline]
      def set_forward(i : Int32, target : SkipNode(M, S)?) : Nil
        if i == 0
          @next0 = target
        else
          ptr = @upper.not_nil!.to_unsafe + (i - 1)
          ptr.value = Link(M, S).new(target, ptr.value.span)
        end
      end

      @[AlwaysInline]
      def span(i : Int32) : Int32
        if i == 0
          @next0 ? 1 : 0
        else
          @upper.not_nil!.to_unsafe[i - 1].span
        end
      end

      @[AlwaysInline]
      def set_span(i : Int32, value : Int32) : Nil
        return if i == 0
        ptr = @upper.not_nil!.to_unsafe + (i - 1)
        ptr.value = Link(M, S).new(ptr.value.node, value)
      end

      @[AlwaysInline]
      def add_span(i : Int32, delta : Int32) : Nil
        return if i == 0
        ptr = @upper.not_nil!.to_unsafe + (i - 1)
        cur = ptr.value
        ptr.value = Link(M, S).new(cur.node, cur.span + delta)
      end
    end

    @scores : Hash(M, S)
    @head : SkipNode(M, S)
    @tail : SkipNode(M, S)? = nil
    @level : Int32 = 1
    @size : Int32 = 0
    @rng_state : UInt64
    @comparator : Proc(M, M, Int32)?

    # Creates an empty sorted set using default member ordering (`M#<=>`) for
    # equal-score tie-breaking.
    def initialize(initial_capacity : Int32 = 0, seed : UInt64 = 0x9e3779b97f4a7c15_u64)
      @scores = initial_capacity > 0 ? Hash(M, S).new(initial_capacity: initial_capacity) : Hash(M, S).new
      @head = SkipNode(M, S).sentinel(MAX_LEVEL)
      @rng_state = seed == 0_u64 ? 0x9e3779b97f4a7c15_u64 : seed
      @comparator = nil
    end

    # Creates an empty sorted set with a custom tie-breaking comparator for
    # members that have equal scores (useful for union types or custom ordering).
    def initialize(initial_capacity : Int32 = 0, seed : UInt64 = 0x9e3779b97f4a7c15_u64, &comparator : (M, M) -> Int32)
      @scores = initial_capacity > 0 ? Hash(M, S).new(initial_capacity: initial_capacity) : Hash(M, S).new
      @head = SkipNode(M, S).sentinel(MAX_LEVEL)
      @rng_state = seed == 0_u64 ? 0x9e3779b97f4a7c15_u64 : seed
      @comparator = comparator
    end

    # Number of members in the sorted set.
    getter size : Int32

    # Returns `true` if the set has no members.
    def empty? : Bool
      @size == 0
    end

    # Returns `true` if *member* is present in the set (`O(1)`).
    def includes?(member : M) : Bool
      @scores.has_key?(member)
    end

    # Returns the score of *member*, or `nil` if absent (`O(1)`).
    def score(member : M) : S?
      @scores[member]?
    end

    # Alias for `#score`.
    def []?(member : M) : S?
      @scores[member]?
    end

    # Returns the lowest-scored entry, or `nil` if empty (`O(1)`).
    def first? : Entry(M, S)?
      @head.next0.try(&.entry)
    end

    # Returns the highest-scored entry, or `nil` if empty (`O(1)`).
    def last? : Entry(M, S)?
      @tail.try(&.entry)
    end

    # Inserts *member* with *score*, or updates its score if already present.
    # Returns `true` if *member* was newly inserted, `false` if updated or unchanged.
    def add(member : M, score : S) : Bool
      if old_score = @scores[member]?
        return false if old_score == score
        delete_node(old_score, member)
        @scores[member] = score
        insert_node(score, member)
        false
      else
        @scores[member] = score
        insert_node(score, member)
        true
      end
    end

    # Removes *member* from the set (`O(log N)`).
    # Returns `true` if *member* was present and removed, `false` otherwise.
    def remove(member : M) : Bool
      if old_score = @scores.delete(member)
        delete_node(old_score, member)
        true
      else
        false
      end
    end

    # Removes *member* and returns its previous score, or `nil` if absent.
    def delete(member : M) : S?
      if old_score = @scores.delete(member)
        delete_node(old_score, member)
        old_score
      end
    end

    # Increments *member*'s score by *delta* (inserting with *delta* if absent)
    # and returns the new score.
    def incr_by(member : M, delta : S) : S
      new_score = if cur = @scores[member]?
                    cur + delta
                  else
                    delta
                  end
      add(member, new_score)
      new_score
    end

    # Removes all members from the sorted set.
    def clear : Nil
      @scores.clear
      @head = SkipNode(M, S).sentinel(MAX_LEVEL)
      @tail = nil
      @level = 1
      @size = 0
    end

    # Returns a shallow copy of the sorted set with independent skip-list structure.
    def dup : Set(M, S)
      copy = if comp = @comparator
               Set(M, S).new(@size, &comp)
             else
               Set(M, S).new(@size)
             end
      each { |entry| copy.add(entry.member, entry.score) }
      copy
    end

    # Returns the 0-based rank of *member* in ascending order (or descending
    # order when `reverse: true`), or `nil` if absent (`O(log N)`).
    def rank(member : M, reverse : Bool = false) : Int32?
      sc = @scores[member]? || return nil
      traversed = 0
      x = @head
      (@level - 1).downto(0) do |i|
        while (nxt = x.forward(i)) && compare_entry(nxt.score, nxt.member, sc, member) < 0
          traversed &+= x.span(i)
          x = nxt
        end
      end
      x = x.next0
      while x && compare_entry(x.score, x.member, sc, member) == 0
        if x.member == member
          return reverse ? (@size - 1 - traversed) : traversed
        end
        traversed &+= 1
        x = x.next0
      end
      nil
    end

    # Convenience alias for `rank(member, reverse: true)`.
    def rev_rank(member : M) : Int32?
      rank(member, reverse: true)
    end

    # Yields every entry in ascending score order (`O(N)`).
    def each(& : Entry(M, S) ->) : Nil
      node = @head.next0
      while node
        yield node.entry
        node = node.next0
      end
    end

    # Yields every entry in descending score order (`O(N)`).
    def reverse_each(& : Entry(M, S) ->) : Nil
      node = @tail
      while node
        yield node.entry
        node = node.prev
      end
    end

    # Yields entries in the inclusive 0-based rank range `[start_idx..stop_idx]`
    # (negative indices count from the end, matching Redis `ZRANGE`), with zero
    # intermediate array allocations (`O(log N + K)`).
    def each_range(start_idx : Int32 = 0, stop_idx : Int32 = -1, reverse : Bool = false, & : Entry(M, S) ->) : Nil
      n = @size
      return if n == 0

      s = start_idx < 0 ? n + start_idx : start_idx
      e = stop_idx < 0 ? n + stop_idx : stop_idx
      s = 0 if s < 0
      e = n - 1 if e >= n
      return if s > e || s >= n

      count = e - s + 1
      if reverse
        node = node_at(n - 1 - s)
        count.times do
          break unless node
          yield node.entry
          node = node.prev
        end
      else
        node = node_at(s)
        count.times do
          break unless node
          yield node.entry
          node = node.next0
        end
      end
    end

    # Returns entries in the inclusive 0-based rank range `[start_idx..stop_idx]`.
    def range(start_idx : Int32 = 0, stop_idx : Int32 = -1, reverse : Bool = false) : Array(Entry(M, S))
      n = @size
      return Array(Entry(M, S)).new if n == 0

      s = start_idx < 0 ? n + start_idx : start_idx
      e = stop_idx < 0 ? n + stop_idx : stop_idx
      s = 0 if s < 0
      e = n - 1 if e >= n
      return Array(Entry(M, S)).new if s > e || s >= n

      result = Array(Entry(M, S)).new(e - s + 1)
      each_range(s, e, reverse: reverse) { |entry| result << entry }
      result
    end

    # Yields entries with scores between *min* and *max* (`O(log N + K)`).
    def each_by_score(
      min : S,
      max : S,
      min_inclusive : Bool = true,
      max_inclusive : Bool = true,
      reverse : Bool = false,
      offset : Int32 = 0,
      limit : Int32? = nil,
      & : Entry(M, S) ->
    ) : Nil
      return if @size == 0 || min > max || (limit && limit <= 0)
      return if min == max && (!min_inclusive || !max_inclusive)

      skipped = 0
      yielded = 0
      if reverse
        node = max_inclusive ? last_with_score_lte(max) : last_with_score_lt(max)
        while node
          sc = node.score
          break if min_inclusive ? (sc < min) : (sc <= min)
          if skipped < offset
            skipped += 1
          else
            yield node.entry
            yielded += 1
            break if limit && yielded >= limit
          end
          node = node.prev
        end
      else
        node = min_inclusive ? first_with_score_gte(min) : first_with_score_gt(min)
        while node
          sc = node.score
          break if max_inclusive ? (sc > max) : (sc >= max)
          if skipped < offset
            skipped += 1
          else
            yield node.entry
            yielded += 1
            break if limit && yielded >= limit
          end
          node = node.next0
        end
      end
    end

    # Returns entries with scores between *min* and *max* (`O(log N + K)`).
    def range_by_score(
      min : S,
      max : S,
      min_inclusive : Bool = true,
      max_inclusive : Bool = true,
      reverse : Bool = false,
      offset : Int32 = 0,
      limit : Int32? = nil,
    ) : Array(Entry(M, S))
      result = Array(Entry(M, S)).new
      each_by_score(min, max, min_inclusive: min_inclusive, max_inclusive: max_inclusive, reverse: reverse, offset: offset, limit: limit) do |entry|
        result << entry
      end
      result
    end

    # Counts entries with scores between *min* and *max* in `O(log N)` using skip-list spans.
    def count_by_score(min : S, max : S, min_inclusive : Bool = true, max_inclusive : Bool = true) : Int32
      return 0 if @size == 0 || min > max
      return 0 if min == max && (!min_inclusive || !max_inclusive)

      first_rank = min_inclusive ? rank_first_gte(min) : rank_first_gt(min)
      return 0 unless first_rank
      last_rank = max_inclusive ? rank_last_lte(max) : rank_last_lt(max)
      return 0 unless last_rank
      last_rank >= first_rank ? (last_rank - first_rank + 1) : 0
    end

    # Removes and returns up to *count* lowest-scored entries (`O(count * log N)`).
    def pop_min(count : Int32 = 1) : Array(Entry(M, S))
      popped = Array(Entry(M, S)).new(Math.min(Math.max(0, count), @size))
      count.times do
        first = @head.next0 || break
        entry = first.entry
        delete_node(entry.score, entry.member)
        @scores.delete(entry.member)
        popped << entry
      end
      popped
    end

    # Removes and returns up to *count* highest-scored entries (`O(count * log N)`).
    def pop_max(count : Int32 = 1) : Array(Entry(M, S))
      popped = Array(Entry(M, S)).new(Math.min(Math.max(0, count), @size))
      count.times do
        last = @tail || break
        entry = last.entry
        delete_node(entry.score, entry.member)
        @scores.delete(entry.member)
        popped << entry
      end
      popped
    end

    @[AlwaysInline]
    private def compare_entry(score_a : S, member_a : M, score_b : S, member_b : M) : Int32
      cmp = (score_a <=> score_b) || 0
      return cmp if cmp != 0
      if comparator = @comparator
        comparator.call(member_a, member_b)
      else
        {% if M.has_method?(:<=>) %}
          (member_a <=> member_b) || 0
        {% else %}
          member_a.to_s <=> member_b.to_s
        {% end %}
      end
    end

    @[AlwaysInline]
    private def random_level : Int32
      lvl = 1
      while lvl < MAX_LEVEL
        x = @rng_state
        x ^= x << 13
        x ^= x >> 7
        x ^= x << 17
        @rng_state = x
        break unless (x & 3_u64) == 0_u64
        lvl += 1
      end
      lvl
    end

    private def insert_node(score : S, member : M) : Nil
      update = StaticArray(SkipNode(M, S)?, MAX_LEVEL).new(nil)
      rank = StaticArray(Int32, MAX_LEVEL).new(0)
      x = @head
      (@level - 1).downto(0) do |i|
        rank[i] = i == @level - 1 ? 0 : rank[i + 1]
        while (nxt = x.forward(i)) && compare_entry(nxt.score, nxt.member, score, member) < 0
          rank[i] &+= x.span(i)
          x = nxt
        end
        update[i] = x
      end

      lvl = random_level
      if lvl > @level
        (@level...lvl).each do |i|
          rank[i] = 0
          update[i] = @head
          @head.set_span(i, @size)
        end
        @level = lvl
      end

      node = SkipNode(M, S).new(member, score, lvl)
      lvl.times do |i|
        u = update[i].not_nil!
        node.set_forward(i, u.forward(i))
        u.set_forward(i, node)
        if i > 0
          u_span = u.span(i)
          node.set_span(i, u_span - (rank[0] - rank[i]))
          u.set_span(i, (rank[0] - rank[i]) + 1)
        end
      end
      (lvl...@level).each do |i|
        update[i].not_nil!.add_span(i, 1)
      end

      u0 = update[0].not_nil!
      node.prev = u0.same?(@head) ? nil : u0
      if nxt = node.next0
        nxt.prev = node
      else
        @tail = node
      end
      @size += 1
    end

    private def delete_node(score : S, member : M) : Bool
      update = StaticArray(SkipNode(M, S)?, MAX_LEVEL).new(nil)
      x = @head
      (@level - 1).downto(0) do |i|
        while (nxt = x.forward(i)) && compare_entry(nxt.score, nxt.member, score, member) < 0
          x = nxt
        end
        update[i] = x
      end

      target = x.next0
      while target && compare_entry(target.score, target.member, score, member) == 0 && target.member != member
        (@level - 1).downto(0) do |i|
          update[i] = target if update[i].not_nil!.forward(i).same?(target)
        end
        target = target.next0
      end
      return false unless target && target.score == score && target.member == member

      @level.times do |i|
        u = update[i].not_nil!
        if u.forward(i).same?(target)
          u.add_span(i, target.span(i) - 1) if i > 0
          u.set_forward(i, target.forward(i))
        else
          u.add_span(i, -1) if i > 0
        end
      end

      if nxt = target.next0
        nxt.prev = target.prev
      else
        @tail = target.prev
      end

      while @level > 1 && @head.forward(@level - 1).nil?
        @level -= 1
      end
      @size -= 1
      true
    end

    private def node_at(index : Int32) : SkipNode(M, S)?
      return nil if index < 0 || index >= @size
      target_rank = index + 1
      traversed = 0
      x = @head
      (@level - 1).downto(0) do |i|
        while (nxt = x.forward(i)) && (traversed + x.span(i) <= target_rank)
          traversed &+= x.span(i)
          x = nxt
        end
      end
      x.same?(@head) ? nil : x
    end

    private def first_with_score_gte(min : S) : SkipNode(M, S)?
      x = @head
      (@level - 1).downto(0) do |i|
        while (nxt = x.forward(i)) && nxt.score < min
          x = nxt
        end
      end
      x.next0
    end

    private def first_with_score_gt(min : S) : SkipNode(M, S)?
      x = @head
      (@level - 1).downto(0) do |i|
        while (nxt = x.forward(i)) && nxt.score <= min
          x = nxt
        end
      end
      x.next0
    end

    private def last_with_score_lte(max : S) : SkipNode(M, S)?
      x = @head
      (@level - 1).downto(0) do |i|
        while (nxt = x.forward(i)) && nxt.score <= max
          x = nxt
        end
      end
      x.same?(@head) ? nil : x
    end

    private def last_with_score_lt(max : S) : SkipNode(M, S)?
      x = @head
      (@level - 1).downto(0) do |i|
        while (nxt = x.forward(i)) && nxt.score < max
          x = nxt
        end
      end
      x.same?(@head) ? nil : x
    end

    private def rank_first_gte(min : S) : Int32?
      traversed = 0
      x = @head
      (@level - 1).downto(0) do |i|
        while (nxt = x.forward(i)) && nxt.score < min
          traversed &+= x.span(i)
          x = nxt
        end
      end
      x.next0 ? traversed : nil
    end

    private def rank_first_gt(min : S) : Int32?
      traversed = 0
      x = @head
      (@level - 1).downto(0) do |i|
        while (nxt = x.forward(i)) && nxt.score <= min
          traversed &+= x.span(i)
          x = nxt
        end
      end
      x.next0 ? traversed : nil
    end

    private def rank_last_lte(max : S) : Int32?
      traversed = 0
      x = @head
      (@level - 1).downto(0) do |i|
        while (nxt = x.forward(i)) && nxt.score <= max
          traversed &+= x.span(i)
          x = nxt
        end
      end
      x.same?(@head) ? nil : (traversed - 1)
    end

    private def rank_last_lt(max : S) : Int32?
      traversed = 0
      x = @head
      (@level - 1).downto(0) do |i|
        while (nxt = x.forward(i)) && nxt.score < max
          traversed &+= x.span(i)
          x = nxt
        end
      end
      x.same?(@head) ? nil : (traversed - 1)
    end
  end
end
