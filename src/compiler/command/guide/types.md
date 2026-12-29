# Types

## Classes and structs

A `class` is a reference; a `struct` is a value, copied when passed.

```iyi
class Counter
  getter count : Int32

  def initialize(@count : Int32 = 0)
  end

  def increment : Nil
    @count += 1
  end
end

c = Counter.new
same = c
same.increment
c.count              # => 1

struct Point
  getter x : Int32
  getter y : Int32

  def initialize(@x : Int32, @y : Int32)
  end
end

p = Point.new(1, 2)
p.x + p.y            # => 3
```

`getter` writes a reader, `property` a reader and writer, `setter` a writer.

## Unions and nil

A value's type is the union of what it may be. `T?` means `T | Nil`. A test
narrows it.

```iyi
def first_even(xs : Array(Int32)) : Int32?
  xs.find { |x| x.even? }
end

if found = first_even([1, 2, 3])
  found + 1                        # => 3
end

case v = first_even([1, 3])
in Int32 then "found #{v}"
in Nil   then "none"
end

mixed = [1, "two"]                 # Array(Int32 | String)
mixed.map { |m| m.is_a?(Int32) ? m * 2 : m.size }  # => [2, 3]
```

A test may assign what it tests: after `if user = find(id)`, `user` is not nil
inside. `case ... in` must be exhaustive: leave a member out and it does not
compile.
`maybe.as(String)` asserts a type and panics if it is wrong.

## Enums

```iyi
enum Color
  Red
  Green
  Blue
end

c = Color::Green
c.green?                           # => true
case c
in .red?, .green? then "warm-ish"
in .blue?         then "cool"
end
```

## Traits

A trait names what a type can do; `impl` says a type does it. A trait is never
`include`d, and a class of another module cannot be reopened.

```iyi
pub trait Greet
  abstract def name : String

  # A default method, shared by every implementer.
  def greet : String
    "hello, #{name}"
  end
end

struct Dog
  def initialize
  end
end

impl Greet for Dog
  def name : String
    "Rex"
  end
end

Dog.new.greet                      # => "hello, Rex"
all = [Dog.new] of Greet
all.map { |g| g.greet }            # => ["hello, Rex"]
```

An `impl` must live in the module that defines the trait or the module that
defines the type. That is what keeps one answer per type.

## Generics

```iyi
struct Box(T)
  getter value : T

  def initialize(@value : T)
  end
end

Box.new(4).value + 1               # => 5
Box.new("x").value.size            # => 1

pub trait Show
  abstract def show : String
end

impl Show for Box(T) forall T
  def show : String
    "Box(#{value})"
  end
end

Box.new(2).show                    # => "Box(2)"

def largest(xs : Array(T)) : T forall T
  xs.sorted.last
end

largest([2, 9, 4])                 # => 9
```

A trait can also declare an associated type (`type Elem`), answered by each
`impl`; `std/enumerable` is built that way.
