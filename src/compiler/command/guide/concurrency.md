# Concurrency

Tasks are started inside a `group`, and the group's `end` waits for all of
them. No task outlives the scope that started it.

```iyi
results = [] of Int32

group do |g|
  a = g.spawn { 2 * 21 }
  b = g.spawn { "done".size }
  case v = a.value
  in Int32    then results << v
  in Panicked then results << -1
  end
  case v = b.value
  in Int32    then results << v
  in Panicked then results << -1
  end
  0
end

results            # => [42, 4]
```

A task's `value` is what its block answered, or `Panicked` if it panicked.

## A group as a value

`end!` makes the group answer a tuple of its tasks' values, or the first
error among them, which cancels the rest.

```iyi
struct Timeout
  def initialize(@what : String)
  end
end

impl Error for Timeout
  def message : String
    "#{@what} timed out"
  end
end

def fetch(name : String) : String | Timeout
  return Timeout.new(name) if name == "slow"
  "<#{name}>"
end

def both(a : String, b : String) : Tuple(String, String) | Timeout | Panicked
  group do |g|
    g.spawn { fetch(a) }
    g.spawn { fetch(b) }
  end!
end

case r = both("one", "two")
in Tuple(String, String) then "#{r[0]} #{r[1]}"
in Timeout               then r.message
in Panicked              then "panicked"
end

case r = both("one", "slow")
in Tuple(String, String) then "#{r[0]} #{r[1]}"
in Timeout               then r.message
in Panicked              then "panicked"
end
```

## Channels

`receive` answers a value, `ChannelClosed` once the channel is closed and
drained, or `Cancelled` when the group is shutting down.

```iyi
jobs = Channel(Int32).new(8)
done = Channel(Int32).new(8)
total = 0

group do |g|
  3.times do
    g.spawn do
      loop do
        case v = jobs.receive
        in Int32                    then done.send(v * v)
        in ChannelClosed, Cancelled then break
        end
      end
      0
    end
  end

  (1..4).each { |n| jobs.send(n) }
  jobs.close

  4.times do
    case v = done.receive
    in Int32                    then total += v
    in ChannelClosed, Cancelled then break
    end
  end
  0
end

total              # => 30
```

## Parallel tasks and shared state

`g.spawn` runs tasks concurrently on the group's thread. `g.spawn(unit: :new)`
may run one in parallel; what it reaches in module state must be safe to share
(`@[Share]`, `Mutex(T)`, `Atomic(T)`, `std/list`), or the program does not
compile. `std/parallel` maps and reduces collections across every core, and
`iyi test --chaos` shuffles scheduling to flush out races.
