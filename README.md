# sorted-set

Zero-dependency, pure-Crystal Redis-style sorted set backed by a compact order-statistic skip list and hash table.

## Highlights

- **`O(1)` score lookups** (`#score`, `#[]?`, `#includes?`)
- **`O(log N)` mutations & order queries** (`#add`, `#remove`, `#incr_by`, `#rank`, `#rev_rank`, `#range`, `#each_range`, `#range_by_score`, `#count_by_score`, `#pop_min`, `#pop_max`)
- **Compact memory layout:** level-0 forward/backward pointers live inline inside each node; upper skip-list levels are allocated only for the ~25% of nodes with height > 1.
- **Custom tie-breakers:** ties on equal scores use `M#<=>` automatically, or an optional comparator block for union types and custom ordering.

## Installation

Add this to your application's `shard.yml`:

```yaml
dependencies:
  sorted-set:
    github: algo-cr/sorted-set
    version: ~> 1.0.0
```

Requires Crystal `>= 1.22.0` and has zero third-party dependencies.

## Usage

```crystal
require "sorted-set"

zset = SortedSet::Set(String, Float64).new
zset.add("alice", 150.0)
zset.add("bob", 200.0)
zset.incr_by("alice", 75.0) # => 225.0

zset.rank("alice", reverse: true) # => 0
zset.range(0, 1, reverse: true)   # => [Entry("alice", 225.0), Entry("bob", 200.0)]
zset.count_by_score(100.0, 210.0) # => 1
```

## Development

```bash
crystal tool format --check src spec bench
crystal spec
crystal spec -Dexecution_context
crystal build --release --no-debug -Dexecution_context bench/benchmark.cr -o /tmp/sorted-set-bench
/tmp/sorted-set-bench
/tmp/sorted-set-bench --json
```

## License

MIT — see [LICENSE](LICENSE).
