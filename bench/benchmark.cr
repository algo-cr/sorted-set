require "json"
require "../src/sorted-set"

module BenchHarness
  record Result,
    name : String,
    iterations : Int32,
    min_ms : Float64,
    median_ms : Float64,
    p95_ms : Float64,
    ops_per_sec : Float64,
    throughput : Float64,
    unit : String

  def self.run(
    name : String,
    units_per_iter : Float64,
    unit : String,
    warmup : Int32 = 3,
    iterations : Int32 = 15,
    reps : Int32 = 1,
    &block : -> UInt64
  ) : Result
    sink = 0_u64
    warmup.times { reps.times { sink &+= yield } }

    samples = Array(Float64).new(iterations)
    iterations.times do
      t0 = Time.instant
      reps.times { sink &+= yield }
      samples << (Time.instant - t0).total_milliseconds / reps.to_f64
    end

    raise "unreachable" if sink == 0xDEAD_BEEF_CAFE_BABE_u64 && samples.empty?

    sorted = samples.sort
    n = sorted.size
    min_ms = sorted.first
    median_ms = n.odd? ? sorted[n // 2] : (sorted[n // 2 - 1] + sorted[n // 2]) / 2.0
    p95_idx = Math.min(n - 1, ((0.95 * n).ceil.to_i - 1).clamp(0, n - 1))
    p95_ms = sorted[p95_idx]
    ops_per_sec = median_ms > 0.0 ? 1000.0 / median_ms : 0.0
    throughput = units_per_iter * ops_per_sec

    Result.new(name, iterations, min_ms, median_ms, p95_ms, ops_per_sec, throughput, unit)
  end

  private def self.round_ms(v : Float64) : Float64
    v < 0.1 ? v.round(6) : v.round(4)
  end

  def self.emit(shard : String, results : Array(Result), json_mode : Bool) : Nil
    if json_mode
      JSON.build(STDOUT) do |json|
        json.object do
          json.field "shard", shard
          json.field "benchmarks" do
            json.array do
              results.each do |r|
                json.object do
                  json.field "name", r.name
                  json.field "iterations", r.iterations
                  json.field "min_ms", round_ms(r.min_ms)
                  json.field "median_ms", round_ms(r.median_ms)
                  json.field "p95_ms", round_ms(r.p95_ms)
                  json.field "ops_per_sec", r.ops_per_sec.round(2)
                  json.field "throughput", r.throughput.round(3)
                  json.field "unit", r.unit
                end
              end
            end
          end
        end
      end
      STDOUT.puts
    else
      puts "=== #{shard} ==="
      printf "%-30s %5s %10s %10s %10s %12s %18s\n",
        "Benchmark", "Iters", "Min (ms)", "Med (ms)", "P95 (ms)", "Ops/s", "Throughput"
      puts "-" * 101
      results.each do |r|
        printf "%-30s %5d %10.4f %10.4f %10.4f %12.1f %12.2f %s\n",
          r.name, r.iterations, r.min_ms, r.median_ms, r.p95_ms, r.ops_per_sec, r.throughput, r.unit
      end
    end
  end
end

json_mode = ARGV.includes?("--json")
results = [] of BenchHarness::Result

n = 50_000
rng = Random.new(1)
members = Array(String).new(n) { |i| "player-#{i}" }
scores = Array(Float64).new(n) { rng.rand(1_000_000).to_f64 }

results << BenchHarness.run("zadd_50k", n.to_f64 / 1_000_000.0, "M ops/s") do
  zs = SortedSet::Set(String, Float64).new(n)
  n.times { |i| zs.add(members[i], scores[i]) }
  zs.size.to_u64
end

built = SortedSet::Set(String, Float64).new(n)
n.times { |i| built.add(members[i], scores[i]) }

results << BenchHarness.run("zrank_50k", n.to_f64 / 1_000_000.0, "M ops/s") do
  sum = 0_u64
  n.times { |i| sum &+= (built.rank(members[i]) || 0).to_u64 }
  sum
end

results << BenchHarness.run("zrange_top10_100k", 100_000.0 / 1_000_000.0, "M ops/s") do
  sum = 0_u64
  100_000.times do
    built.each_range(0, 9, reverse: true) { |e| sum &+= e.score.to_u64 }
  end
  sum
end

results << BenchHarness.run("zcount_by_score_100k", 100_000.0 / 1_000_000.0, "M ops/s") do
  sum = 0_u64
  100_000.times { sum &+= built.count_by_score(250_000.0, 750_000.0).to_u64 }
  sum
end

BenchHarness.emit("sorted-set", results, json_mode)
