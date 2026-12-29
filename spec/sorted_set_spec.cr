require "./spec_helper"

describe SortedSet::Set do
  it "supports add, update, score, incr_by, remove, and rank" do
    zset = SortedSet::Set(String, Float64).new
    zset.empty?.should be_true
    zset.size.should eq 0

    zset.add("bob", 20.0).should be_true
    zset.add("alice", 10.0).should be_true
    zset.add("carol", 20.0).should be_true
    zset.add("bob", 20.0).should be_false
    zset.size.should eq 3

    zset.score("alice").should eq 10.0
    zset["bob"]?.should eq 20.0
    zset.includes?("carol").should be_true
    zset.includes?("dave").should be_false

    # Tie-breaking on equal score (20.0): "bob" < "carol"
    zset.rank("alice").should eq 0
    zset.rank("bob").should eq 1
    zset.rank("carol").should eq 2
    zset.rev_rank("carol").should eq 0
    zset.rev_rank("alice").should eq 2

    # Score update re-orders member
    zset.incr_by("alice", 25.0).should eq 35.0
    zset.rank("alice").should eq 2
    zset.rev_rank("alice").should eq 0
    zset.first?.not_nil!.member.should eq "bob"
    zset.last?.not_nil!.member.should eq "alice"

    zset.remove("bob").should be_true
    zset.remove("bob").should be_false
    zset.size.should eq 2
    zset.rank("carol").should eq 0
    zset.rank("alice").should eq 1
  end

  it "supports forward and reverse rank ranges with negative indices" do
    zset = SortedSet::Set(String, Float64).new
    10.times { |i| zset.add("m#{i}", i.to_f64 * 10.0) }

    zset.range(0, 2).map(&.member).should eq ["m0", "m1", "m2"]
    zset.range(-3, -1).map(&.member).should eq ["m7", "m8", "m9"]
    zset.range(0, 2, reverse: true).map(&.member).should eq ["m9", "m8", "m7"]
    zset.range(2, 4, reverse: true).map(&.member).should eq ["m7", "m6", "m5"]
    zset.range(20, 30).should be_empty
  end

  it "supports inclusive/exclusive score ranges, offset/limit, and O(log N) count_by_score" do
    zset = SortedSet::Set(String, Float64).new
    [10.0, 20.0, 20.0, 30.0, 40.0, 50.0].each_with_index do |sc, i|
      zset.add("k#{i}", sc)
    end

    zset.range_by_score(20.0, 40.0).map(&.member).should eq ["k1", "k2", "k3", "k4"]
    zset.range_by_score(20.0, 40.0, min_inclusive: false, max_inclusive: false).map(&.member).should eq ["k3"]
    zset.range_by_score(20.0, 40.0, reverse: true, offset: 1, limit: 2).map(&.member).should eq ["k3", "k2"]

    zset.count_by_score(20.0, 40.0).should eq 4
    zset.count_by_score(20.0, 40.0, min_inclusive: false).should eq 2
    zset.count_by_score(20.0, 40.0, max_inclusive: false).should eq 3
    zset.count_by_score(20.0, 20.0).should eq 2
    zset.count_by_score(20.0, 20.0, min_inclusive: false).should eq 0
    zset.count_by_score(100.0, 200.0).should eq 0
  end

  it "supports pop_min, pop_max, dup, clear, and custom tie-breaker comparators" do
    zset = SortedSet::Set(Int32 | String, Float64).new do |a, b|
      a.to_s <=> b.to_s
    end
    zset.add("b", 1.0)
    zset.add(10, 1.0)
    zset.add("a", 1.0)
    zset.add("z", 5.0)

    # "10" < "a" < "b"
    zset.range(0, -1).map(&.member).should eq [10, "a", "b", "z"]

    copy = zset.dup
    zset.pop_min(2).map(&.member).should eq [10, "a"]
    zset.pop_max(1).map(&.member).should eq ["z"]
    zset.size.should eq 1
    copy.size.should eq 4

    zset.clear
    zset.empty?.should be_true
  end

  it "matches reference sorted order across randomized inserts, updates, deletes, and rank queries" do
    rng = Random.new(42)
    zset = SortedSet::Set(String, Float64).new
    ref = Hash(String, Float64).new

    2_000.times do
      key = "user-#{rng.rand(400)}"
      op = rng.rand(10)
      if op < 5
        sc = rng.rand(100).to_f64
        zset.add(key, sc).should eq(!ref.has_key?(key))
        ref[key] = sc
      elsif op < 8
        zset.remove(key).should eq(!ref.delete(key).nil?)
      else
        delta = (rng.rand(20) - 10).to_f64
        expected = (ref[key]? || 0.0) + delta
        zset.incr_by(key, delta).should eq expected
        ref[key] = expected
      end
    end

    expected_order = ref.to_a.sort! { |a, b| (a[1] <=> b[1]) != 0 ? (a[1] <=> b[1]) : (a[0] <=> b[0]) }
    zset.size.should eq expected_order.size
    zset.range(0, -1).map { |e| {e.member, e.score} }.should eq expected_order

    expected_order.each_with_index do |(k, _), idx|
      zset.rank(k).should eq idx
      zset.rev_rank(k).should eq(expected_order.size - 1 - idx)
    end
  end
end
