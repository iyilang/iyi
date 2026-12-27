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

A task's `value` is what its block answered, or `Panicked` if it panicked. A
panic nobody reads that way is raised again where the group ends.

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

## Tasks in a loop

A task reads a variable when it runs, and a `while` has one copy of its
variables for all its turns. A task that would read one the loop changes is
refused:

```iyi error
module main

jobs = Channel(Int32).new(4)
group do |g|
  g.spawn { 3.times { |i| jobs.send(i) }; jobs.close }
  while (job = jobs.receive).is_a?(Int32)
    g.spawn { puts job * 2 }
  end
end
```

```text
the closure reads it when it runs
```

Copying the variable inside the `while` does not help: the copy is one for all
turns too. Start the task in a method that takes the value, or loop with a
block (`loop do`, `each`, `times`), whose variables are new each turn.

```iyi
def twice(g, job : Int32, results : Channel(Int32)) : Nil
  g.spawn { results.send(job * 2) }
end

jobs = Channel(Int32).new(4)
results = Channel(Int32).new(4)
sum = 0

group do |g|
  g.spawn { 3.times { |i| jobs.send(i) }; jobs.close }
  while (job = jobs.receive).is_a?(Int32)
    twice(g, job, results)
  end
  3.times do
    value = results.receive
    sum += value if value.is_a?(Int32)
  end
  0
end

sum                # => 6
```

## Parallel tasks and shared state

`g.spawn` may run a task on another core when everything the block uses is safe
to share, and keeps it on its spawner's thread when not: such tasks take turns
and need no lock. `iyi check --explain-spawn FILE` says which and why.
`g.spawn(unit: :new)` asks for a task that may, and a block that is not safe
to share does not compile then. Safe to share are values, strings,
`Atomic(T)`, `Channel(T)`, `Mutex(T)` from `std/mutex` and the lists of `std/list`.

```iyi error
module main

class Counter
  @@hits : Int32 = 0

  def self.hit : Nil
    @@hits += 1
  end
end

group { |g| g.spawn(unit: :new) { Counter.hit } }
```

```text
reaches the class variable `@@hits`
```

```iyi
import std/mutex::{Mutex}

hits = Atomic(Int32).new(0)
names = Mutex.new { [] of String }

group do |g|
  4.times do |i|
    g.spawn(unit: :new) do
      hits.add(1)
      names.lock { |list| list << "task #{i}" }
      0
    end
  end
  0
end

hits.get                                # => 4
names.get { |list| list.size }          # => 4
```

`std/parallel` maps and reduces collections across every core, and
`iyi test --chaos` shuffles scheduling to flush out races.
