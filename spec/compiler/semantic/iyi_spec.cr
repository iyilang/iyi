require "../../spec_helper"

# Semantics of the iyi declarations: `module` headers, an import's names, and `impl`.
#
# `import` is not covered here — it resolves against files on disk, so it is
# exercised by `samples/iyi/modules.iyi` rather than by this file. Everything
# else needs only that the used module exist, so these specs declare it
# directly instead of importing it.
describe "Semantic: iyi" do
  describe "import names" do
    it "resolves a function of a used module from module top level" do
      assert_type(<<-CODE) { int32 }
        module App
          module Greeter
            extend self

            def polite
              1
            end
          end
        end

        module Consumer
          import app/greeter::*

          def self.go
            polite
          end
        end

        Consumer.go
        CODE
    end

    it "resolves a function of a used module from a nested type" do
      # The case `include` cannot cover: the directive is on `Consumer`, and
      # `Consumer::User` is not on `Consumer`'s ancestor chain.
      assert_type(<<-CODE) { int32 }
        module App
          module Greeter
            extend self

            def polite
              1
            end
          end
        end

        module Consumer
          import app/greeter::*

          struct User
            def greet
              polite
            end
          end
        end

        Consumer::User.new.greet
        CODE
    end

    it "resolves a type of a used module" do
      assert_type(<<-CODE) { types["Consumer"].types["User"] }
        module App
          module Greeter
            module Greet
            end
          end
        end

        module Consumer
          import app/greeter::*

          struct User
            include Greet
          end
        end

        Consumer::User.new
        CODE
    end

    it "does not re-export what it brought in" do
      # An import's names are the consumer's, so importing the consumer must not
      # be a way to reach what the consumer used.
      assert_error <<-CODE, "undefined method 'polite'"
        module App
          module Greeter
            extend self

            def polite
              1
            end
          end
        end

        module Consumer
          import app/greeter::*
        end

        Consumer.polite
        CODE
    end

    it "does not reach a name the selective form left out" do
      assert_error <<-CODE, "undefined local variable or method 'polite'"
        module App
          module Greeter
            extend self

            def polite
              1
            end

            def title
              2
            end
          end
        end

        module Consumer
          import app/greeter::{title}

          polite
        end
        CODE
    end

    it "reaches a name the selective form listed" do
      assert_type(<<-CODE) { int32 }
        module App
          module Greeter
            extend self

            def polite
              1
            end

            def title
              2
            end
          end
        end

        module Consumer
          import app/greeter::{polite}

          def self.go
            polite
          end
        end

        Consumer.go
        CODE
    end

    it "takes type names in the selective form too" do
      assert_type(<<-CODE) { types["Consumer"].types["User"] }
        module App
          module Greeter
            module Greet
            end

            module Loud
            end
          end
        end

        module Consumer
          import app/greeter::{Greet}

          struct User
            include Greet
          end
        end

        Consumer::User.new
        CODE
    end

    it "does not reach a type the selective form left out" do
      assert_error <<-CODE, "undefined constant Loud"
        module App
          module Greeter
            module Greet
            end

            module Loud
            end
          end
        end

        module Consumer
          import app/greeter::{Greet}

          struct User
            include Loud
          end
        end
        CODE
    end

    it "keeps a Crystal file's `using` as a name" do
      assert_type(<<-CODE, filename: "prog.cr") { int32 }
        def connection(using : Int32? = nil)
          using.nil? ? 0 : using
        end

        connection(using: 1)
        CODE
    end
  end

  describe "a nilable receiver" do
    it "says the two idioms for a local" do
      assert_error <<-CODE, "x can be nil here: narrow it first (`if x`) or give the nil an answer (`x || default`)"
        class B
          def size
            1
          end
        end

        def make(b : B) : B?
          if b
            nil
          else
            b
          end
        end

        x = make(B.new)
        x.size
        CODE
    end

    # A union impl is refused (SPEC.md II.1), so the advice for a nilable
    # argument was "Write `impl Show for (Int32 | Nil)`", which the next
    # build refused.
    it "names the narrowing, not a union impl, for a nilable argument to a trait" do
      code = <<-CODE
        trait Show
          abstract def show : String
        end

        impl Show for Int32
          def show : String
            "i"
          end
        end

        def f(x : Show) : String
          x.show
        end

        def make(b : Bool) : Int32?
          if b
            1
          end
        end

        v = make(true)
        f(v)
        CODE
      assert_error code, "a union implements a trait when every member does, and `Nil` does not (SPEC.md II.1). v can be nil here: narrow it first (`if v`)"
      exception = expect_raises(Iyi::TypeException) { semantic code }
      exception.to_s.should_not contain("impl Show for (Int32 | Nil)")
    end

    it "names each member that lacks the trait" do
      assert_error <<-CODE, "and `Char` and `String` do not (SPEC.md II.1). A union's impl is not writable; write `impl Show for Char` and `impl Show for String`"
        trait Show
          abstract def show : String
        end

        def f(x : Show) : String
          x.show
        end

        def pick(b : Bool) : String | Char
          if b
            "s"
          else
            'c'
          end
        end

        f(pick(true))
        CODE
    end

    it "says the narrowing form for an instance variable" do
      assert_error <<-CODE, "@v can be nil here: narrow it first (`if value = @v`)"
        class B
          def size
            1
          end
        end

        class A
          @v : B?

          def initialize
            @v = nil
          end

          def g
            @v.size
          end
        end

        A.new.g
        CODE
    end

    # The other library's `Nil` has no `size` either, so the size rule's
    # `--crystal` note sent a nilable receiver nowhere useful.
    it "keeps the size rule's note off a nil" do
      exception = expect_raises(Iyi::TypeException) do
        semantic <<-CODE
          class B
            def size
              1
            end
          end

          def make(b : Bool) : B?
            if b
              B.new
            end
          end

          x = make(true)
          x.size
          CODE
      end
      exception.to_s.should contain("x can be nil here")
      exception.to_s.should_not contain("small by rule")
    end

    # HuntDiag3: the receiver's own text, not the words `the receiver` in
    # a code span, and why `if make(true)` narrows nothing.
    it "says the narrowing for a call receiver in its own text" do
      assert_error <<-CODE, "`make(true)` can be nil here, and a call is made again each time it is written, so `if make(true)` narrows nothing: bind it and narrow the variable (`if value = make(true)`", filename: "x.iyi"
        class B
          def size
            1
          end
        end

        def make(b : Bool) : B?
          if b
            B.new
          end
        end

        make(true).size
        CODE
    end

    it "names the error members and their three idioms" do
      exception = expect_raises(Iyi::TypeException) do
        semantic <<-CODE, filename: "x.iyi"
          class A
            def size
              1
            end
          end

          struct E
          end

          impl Error for E
            def message : String
              "e"
            end
          end

          def g(b : Bool) : A | E
            return E.new if b
            A.new
          end

          v = g(false)
          v.size
          CODE
      end
      exception.to_s.should contain("`v` can be `E` here, an error (SPEC.md III.1): give it an answer (`v.or(default)`), tell them apart (`case v` with `in A` and `in E`), or propagate it from a def that returns it (`v!`)")
      exception.to_s.should_not contain("small by rule")
    end

    it "says what a C-family comment after code is" do
      assert_error "x = 1 // the answer", "`//` at 1:7 is integer division, so the words after it are read as code: a comment starts with `#`", filename: "x.iyi"
    end

    it "names the spelling of another language's method" do
      assert_error "class A\nend\nA.new.trim", "`strip` is the spelling here", filename: "x.iyi"
      assert_error "class A\nend\nA.new.lenght", "`size` is the spelling here", filename: "x.iyi"
      assert_error "class A\nend\nA.new.to_string", "`to_s` is the spelling here", filename: "x.iyi"
    end

    it "names the in-place spelling of a method whose plain name is here" do
      assert_error "class A\n  def uniq\n    self\n  end\nend\na = A.new\na.uniq!", "`uniq!` is the other library's in-place spelling, and `!` cannot end a name here (SPEC.md III.1.7a): reassign the copy, `a = a.uniq`", filename: "x.iyi"
    end

    it "says a setter in initialize is not the field" do
      assert_error "class P\n  @x : Int32\n\n  def initialize(x : Int32)\n    self.x = x\n  end\nend\nP.new(1)", "`self.x = x` calls a setter, and does not assign the field", filename: "x.iyi"
    end

    it "suggests an ancestor's method one case away over the type's own" do
      assert_error "class P\n  def to_s\n    \"\"\n  end\nend\nclass C < P\n  def to_i\n    1\n  end\nend\nC.new.to_S", "Did you mean 'to_s'?", filename: "x.iyi"
    end
  end

  describe "Crystal's spelling" do
    it "names Program.args for ARGV" do
      assert_error "ARGV", "The arguments are `Program.args`"
    end

    it "names Program.env for ENV, and the module that has the map" do
      assert_error "ENV", "`Program.env(\"NAME\")`"
      assert_error "ENV", "comes with `import std/env::{ENV}`"
    end

    it "names the module that has rand" do
      assert_error "rand(10)", "comes with `import std/random::{Random}`"
    end

    it "names the std module that declares an unimported type" do
      assert_error "x = Deque(Int32).new", "`Deque` comes with `import std/deque::{Deque}`"
      assert_error "x = JSON.parse(\"1\")", "comes with `import std/json::{JSON}`"
      assert_error "x = Nosuch.new", "undefined constant Nosuch"
    end

    it "names Base64's plain spellings for the other library's" do
      assert_error "struct B64\n  def self.encode(s : String) : String\n    s\n  end\nend\nB64.strict_encode(\"x\")", "it is the other library's `strict_encode`"
      assert_error "struct B64\n  def self.decode(s : String) : String\n    s\n  end\nend\nB64.decode_string(\"x\")", "the other library's `decode_string`"
    end

    it "names std/int for a method the integer tower has there" do
      assert_error "x = 5_u32\nx + 1_u32", "`+` on UInt32 is in `std/int`"
      assert_error "x = 5_u64\nx << 3", "`<<` on UInt64 is in `std/int`"
      assert_error "x = 5_u64\nx.to_u32", "`to_u32` on UInt64 is in `std/int`"
      # The wrapping and unchecked families are written from a template
      # with a prefix, `def &{{ op.id }}` and `def unsafe_{{ ... }}`.
      assert_error "x = 5_u32\nx &* 33_u32", "`&*` on UInt32 is in `std/int`"
      assert_error "x = 5_u32\nx &+ 1_u32", "`&+` on UInt32 is in `std/int`"
      assert_error "x = 5_u64\nx.unsafe_to_u32", "`unsafe_to_u32` on UInt64 is in `std/int`"
    end

    it "names std/float for a method the floats have there" do
      assert_error "x = 1.5_f32\nx.to_f64", "`to_f64` on Float32 is in `std/float`"
    end

    it "names puts value.inspect for p" do
      assert_error "p 1", "`puts value.inspect` is the spelling here; `p` comes with `import std/kernel::{p}`"
    end

    it "names elsif for elif, and a plain assignment for let" do
      assert_error "x = true\nif x\n  1\nelif x\n  2\nend", "`elsif` is the spelling here."
      assert_error "let x = 1", "There is no `let`: a variable is `x = 1`"
    end

    it "names a variable for const and mut, double quotes for a Char, and forall for a lone T" do
      assert_error "const x = 5", "There is no `const`: a variable is `x = 1`, and a constant is an upper-case name"
      assert_error "let mut x = 5", "There is no `mut`: a variable is `x = 1`, and any variable can be assigned again"
      assert_error %(class Strs\n  def join(sep : String) : String\n    sep\n  end\nend\nStrs.new.join(',')), %(Did you mean ","? `join` takes a `String`, written in double quotes)
      assert_error "struct U\nend\ndef hello(x : T) : String\n  \"\"\nend\nhello(U.new)", "`T` names no type here: a method's own type parameter is introduced by `forall`"
    end

    it "names the shadowed type, a trait superclass and an Exception subclass" do
      assert_error "struct Box\n  def size : Int32\n    1\n  end\nend\nmodule Inner\n  struct Box\n    def twice : Int32\n      size * 2\n    end\n  end\nend\nInner::Box.new.twice",
        "`Inner::Box` is a new type, declared at x.iyi:7, that shadows `::Box`, and `size` is on `::Box`", filename: "x.iyi"
      assert_error "trait Greet\n  abstract def greet : String\nend\nstruct U < Greet\nend", "it's a trait. A type implements a trait after its declaration: `impl Greet for U`"
    end

    it "names size, to_s and nil for len, str and null" do
      assert_error "len(1)", "`.size` is the spelling here"
      assert_error "str(1)", "`.to_s` is the spelling here"
      assert_error "x = null", "`nil` is the spelling here"
    end

    # The names Python, JavaScript, Rust and Java write for values,
    # containers and methods this language has under other names. Each of
    # these arrived as `undefined constant X` or `undefined method X`,
    # which is true and says nothing about what to write instead — and for
    # a method on a prelude type, as the library's size rule, which is a
    # sentence about policy where the reader needed a spelling.
    it "names the spelling for a value, a container, a method and `new`" do
      assert_error "x = None", "`nil` is the spelling here"
      assert_error "x = True", "`true` is lowercase here"
      assert_error "xs : List(Int32) = [1]", "`Array(T)` is the name here"
      assert_error "puts \"abc\".length", "`size` is the spelling here"
      assert_error "puts \"abc\".filter", "`select` is the spelling here"
      assert_error "throw \"bad\"", "`raise \"why\"` is the spelling here"
    end

    it "names the std module that reopens the type with the method" do
      # `std/text` reopens `String` rather than implementing a trait for
      # it, so the trait walk did not see `gsub` or `chars`, and the
      # reader was told the prelude is small by rule.
      assert_error <<-CODE, "`std/text` adds `chars` to String: `import std/text` puts it on this receiver."
        "abc".chars
        CODE
      assert_error <<-CODE, "`std/regex` and `std/text` each add `gsub` to String, for different arguments"
        "a,b".gsub("a", "b")
        CODE
      # Ahead of a near spelling of another method: `to_i` is one edit from
      # `to_i64` and answers a different type, and the suggestion won, the
      # import went unsaid, and `iyi fix` would have applied it (#319).
      exception = expect_raises(Iyi::TypeException) do
        semantic %("42".to_i64)
      end
      exception.to_s.should contain("`std/text` adds `to_i64` to String: `import std/text` puts it on this receiver.")
      exception.to_s.should_not contain("Did you mean")
      assert_error %("42".to_i64?), "`std/text` adds `to_i64?` to String"
      # A class-side call is not answered by an instance method.
      exception = expect_raises(Iyi::TypeException) do
        semantic %(String.to_i64)
      end
      exception.to_s.should_not contain("std/text")
    end

    it "names the std module that implements the trait the method is on" do
      # "undefined method 'clamp' for String" is true and useless when
      # `import std/traits` is the whole answer: std implements the
      # trait for the prelude's types, so the method is one line away
      # rather than absent.
      assert_error <<-CODE, "`std/traits` implements `Comparable` for String"
        "b".clamp("a", "c")
        CODE
    end

    it "still says the size rule when no std module has the method" do
      assert_error <<-CODE, "iyi's prelude has no `frobnicate` on String"
        "a".frobnicate
        CODE
    end

    it "names the `_by` sibling when a block is given to the plain name" do
      # This library pairs a method with `_by` where Crystal passes a
      # block to the same name, and the pair is looked up on the
      # receiver rather than listed, so it cannot go stale.
      assert_error <<-CODE, "`total_by` is the block form"
        class Ledger
          def total : Int32
            0
          end

          def total_by(& : Int32 -> Int32) : Int32
            yield 1
          end
        end

        Ledger.new.total { |x| x }
        CODE
    end

    it "says nothing about the rule for a class the program declares" do
      exception = expect_raises(Iyi::TypeException) do
        semantic <<-CODE
          class Foo
          end

          Foo.new.bar
          CODE
      end
      exception.to_s.should_not contain("small by rule")
    end

    it "says sleep's unit when it is given seconds" do
      assert_error <<-CODE, "`sleep` takes milliseconds, an `Int32`: `sleep 100` is a tenth of a second."
        def sleep(ms : Int32)
        end

        sleep 0.1
        CODE
    end

    it "names std/time for Time" do
      assert_error "Time.now", "`Time` lives in `std/time`: write `import std/time::{Time}`"
    end

    it "names the literal edges for Int32::MAX" do
      assert_error "Int32::MAX", "There is no `Int32::MAX`: the edges are the literals, 2147483647 and -2147483648"
    end

    it "names stdin.gets for gets" do
      assert_error "line = gets", "`stdin.gets` reads a line"
    end

    it "names std/format for printf and for String#%" do
      assert_error %(printf("%d", 1)), "come with `import std/format::{printf}`"
      assert_error %("%d" % 1), "`%` on a String is a format string, and it comes with `import std/format`"
    end

    it "keeps the format hint off a remainder" do
      exception = expect_raises(Iyi::TypeException) do
        semantic <<-CODE
          class Foo
          end

          Foo.new % 2
          CODE
      end
      exception.to_s.should_not contain("format string")
    end

    it "says there is no try, and what narrows a nil" do
      assert_error "x = 1 || nil\nx.try { |v| v }", "There is no `try`: narrow the nil first"
    end
  end

  # iyi: `rescue` compiled and never ran - a panic unwinds by registry to a
  # task boundary, through no handler on the way - and `ensure` ran on the
  # ordinary exit only. Both are refused in an iyi file; a `.cr` file keeps
  # them, and so does the handler `defer` lowers to (bench/panics.sh runs it).
  describe "rescue and ensure" do
    it "refuses a rescue in an iyi file" do
      assert_error <<-CODE, "iyi has no exceptions to rescue", filename: "prog.iyi"
        begin
          1
        rescue
          2
        end
        CODE
    end

    it "refuses an ensure in an iyi file, naming defer" do
      assert_error <<-CODE, "iyi has no `ensure`", filename: "prog.iyi"
        begin
          1
        ensure
          2
        end
        CODE
    end

    # A def's or a block's handler starts where its body does, and the
    # refusal pointed at the body's first statement, not at the keyword.
    it "points at the `rescue` and the `ensure` of a def" do
      {"rescue" => "iyi has no exceptions to rescue", "ensure" => "iyi has no `ensure`"}.each do |keyword, message|
        ex = expect_raises(TypeException) do
          semantic "def foo\n  1\n#{keyword}\n  2\nend\nfoo", filename: "prog.iyi"
        end
        while (inner = ex.inner).is_a?(TypeException)
          ex = inner
        end
        ex.message.to_s.should contain(message)
        {ex.line_number, ex.column_number}.should eq({3, 1})
      end
    end

    it "keeps a Crystal file's rescue" do
      assert_type("begin; 1; rescue; 2; end", filename: "prog.cr") { int32 }
    end
  end

  # iyi: integer arithmetic took the left operand's type, so `2 * big` was an
  # `Int32` that overflowed at run time where `big * 2` was the `Int64` (#320).
  # A literal written without a suffix takes the other operand's type; two
  # typed operands of different types are refused, the conversion named.
  describe "integer operands of different types (SPEC.md 0.1.0 item 3)" do
    it "gives an unsuffixed literal the other operand's type, on either side" do
      assert_type("big = 3_000_000_000_i64; big * 2", inject_primitives: true, filename: "prog.iyi") { int64 }
      assert_type("big = 3_000_000_000_i64; 2 * big", inject_primitives: true, filename: "prog.iyi") { int64 }
      assert_type("small = 1_u8; 1 + small", inject_primitives: true, filename: "prog.iyi") { uint8 }
    end

    it "gives an unsuffixed literal past Int32 the other operand's type" do
      assert_type("x = 1_u64; x &+ 3000000000", inject_primitives: true, filename: "prog.iyi") { uint64 }
    end

    it "takes the wider of two unsuffixed literals" do
      assert_type("2 * 3000000000", inject_primitives: true, filename: "prog.iyi") { int64 }
      assert_type("3000000000 * 2", inject_primitives: true, filename: "prog.iyi") { int64 }
    end

    it "refuses an unsuffixed literal the other operand's type does not hold" do
      assert_error "small = 1_u8; small + 300", "300 doesn't fit in an UInt8, the type of the other operand of `+`",
        inject_primitives: true, filename: "prog.iyi"
      assert_error "small = 1_u8; -1 * small", "-1 doesn't fit in an UInt8, the type of the other operand of `*`",
        inject_primitives: true, filename: "prog.iyi"
    end

    it "refuses typed operands of different types, naming the conversion" do
      assert_error "a = 1; b = 2_i64; a * b",
        "`Int32 * Int64`: integer operands of different types; convert one: `a.to_i64 * b`, or `a * b.to_i32`",
        inject_primitives: true, filename: "prog.iyi"
    end

    it "counts a suffix as a type, and names the other suffix as the conversion" do
      assert_error "rounds = 3; 9_i64 * rounds",
        "`Int64 * Int32`: integer operands of different types; convert one: `9_i64 * rounds.to_i64`, or `9_i32 * rounds`, or drop the suffix: `9 * rounds`",
        inject_primitives: true, filename: "prog.iyi"
      assert_error "2_i32 * 3_i64", "`Int32 * Int64`: integer operands of different types",
        inject_primitives: true, filename: "prog.iyi"
    end

    it "gives a tree of unsuffixed literals the other operand's type, on either side" do
      assert_type("x = 1_i64; 60 * 60 * x", inject_primitives: true, filename: "prog.iyi") { int64 }
      assert_type("x = 1_i64; x * (60 * 60)", inject_primitives: true, filename: "prog.iyi") { int64 }
      assert_type("x = 1_i64; (2) * x", inject_primitives: true, filename: "prog.iyi") { int64 }
      assert_type("x = 1_i64; x * (1 - 24 * 60)", inject_primitives: true, filename: "prog.iyi") { int64 }
      assert_type("x = 1_u8; x + 2 * 3", inject_primitives: true, filename: "prog.iyi") { uint8 }
    end

    it "folds a literal tree in the other operand's type, past Int32" do
      assert_type("x = 1_i64; 24 * 60 * 60 * 1000 * 1000 * x", inject_primitives: true, filename: "prog.iyi") { int64 }
    end

    it "keeps a tree of literals alone at its own type" do
      assert_type("60 * 60", inject_primitives: true, filename: "prog.iyi") { int32 }
    end

    it "refuses a literal tree whose value the other operand's type does not hold, naming the value" do
      assert_error "x = 1_u8; x + 200 * 2",
        "`200 * 2` is 400, which doesn't fit in an UInt8, the type of the other operand of `+`",
        inject_primitives: true, filename: "prog.iyi"
      assert_error "x = 1_i8; x + 200 * 2", "200 doesn't fit in an Int8, the type of the other operand of `+`",
        inject_primitives: true, filename: "prog.iyi"
    end

    it "quotes a literal that does not fit as written" do
      assert_error "x = 1_u8; x + 0x1ff", "0x1ff doesn't fit in an UInt8, the type of the other operand of `+`",
        inject_primitives: true, filename: "prog.iyi"
    end

    it "refuses a compound assignment of another type" do
      assert_error "total = 0; n = 1_i64; total += n",
        "`Int32 + Int64`: integer operands of different types; convert one: `total.to_i64 + n`, or `total + n.to_i32`",
        inject_primitives: true, filename: "prog.iyi"
    end

    it "refuses signed and unsigned operands of one width" do
      assert_error "a = 1_u32; b = 1; a &+ b",
        "`UInt32 &+ Int32`: integer operands of different types; convert one: `a &+ b.to_u32`, or `a.to_i32 &+ b`",
        inject_primitives: true, filename: "prog.iyi"
    end

    it "refuses a union with an integer member of another type, and lets a literal through" do
      assert_error "x = 1 || 1_i64; y = 2_i64; x + y", "integer operands of different types; narrow the union",
        inject_primitives: true, filename: "prog.iyi"
      assert_type("x = 1 || 1_i64; x + 1", inject_primitives: true, filename: "prog.iyi") { union_of(int32, int64) }
    end

    it "gives a literal left of a union the union's one integer type" do
      assert_type("z = 1.5 || 2_i64; 2 * z", inject_primitives: true, filename: "prog.iyi") { union_of(float64, int64) }
      assert_type("z = 1.5 || 2_i64; 2 * 3 * z", inject_primitives: true, filename: "prog.iyi") { union_of(float64, int64) }
    end

    it "refuses a literal left of a union of two integer types, saying why" do
      assert_error "z = 1 || 2_i64; 2 * z",
        "`2 * (Int32 | Int64)`: an integer literal left of a union takes one type, and the union has 2 integer types (Int32, Int64)",
        inject_primitives: true, filename: "prog.iyi"
    end

    it "gives a literal tree the other operand's type where that type settles later" do
      assert_type(<<-CODE, inject_primitives: true, filename: "prog.iyi") { union_of(float64, int64) }
        z = 1.5
        y = 0.0
        i = 0
        while i < 2
          y = 2 * 3 * z
          z = 3_000_000_000_i64
          i += 1
        end
        y
        CODE
      assert_type("def g(n : Int64); n <= 1 ? 1_i64 : 2 * 1 * g(n - 1); end; g(5_i64)", inject_primitives: true, filename: "prog.iyi") { int64 }
    end

    it "retypes both halves of a literal tree whose other operand's type settles later" do
      assert_type(<<-CODE, inject_primitives: true, filename: "prog.iyi") { tuple_of([union_of(float64, int64), union_of(float64, int64)]) }
        z = 1.5
        y = 0.0
        v = 0.0
        i = 0
        while i < 2
          y = (1 + 2) * (3 + 4) * z
          v = z + (1 + 2 - (3 * 4))
          z = 3_000_000_000_i64
          i += 1
        end
        {y, v}
        CODE
      assert_type("def g(n : Int64); n <= 1 ? 1_i64 : (1 + 1) * (1 + 0) * g(n - 1); end; g(5_i64)", inject_primitives: true, filename: "prog.iyi") { int64 }
      assert_type("def r(n : Int64); n <= 1 ? 1_i64 : (1) * (2) * r(n - 1); end; r(4_i64)", inject_primitives: true, filename: "prog.iyi") { int64 }
    end

    it "still refuses two literal trees whose widening does not fit" do
      assert_error "x = 1_i64; (4000000000 * 4000000000) * (2 + 1) * x", "doesn't fit in an Int64",
        inject_primitives: true, filename: "prog.iyi"
    end

    it "refuses a literal tree whose division overflows, naming the value" do
      assert_error "x = 1_i64; x + (-9223372036854775808 // -1)",
        "`-9223372036854775808 // -1` is 9223372036854775808, which doesn't fit in an Int64, the type of the other operand of `+`",
        inject_primitives: true, filename: "prog.iyi"
      assert_error "x = 1_i8; x * (-128 // -1)",
        "`-128 // -1` is 128, which doesn't fit in an Int8, the type of the other operand of `*`",
        inject_primitives: true, filename: "prog.iyi"
    end

    it "names a division by zero in a literal tree" do
      assert_error "x = 1_i64; x + 1 // 0", "`1 // 0` divides by zero in an Int64, the type of the other operand of `+`",
        inject_primitives: true, filename: "prog.iyi"
    end

    it "quotes a unary minus in a literal tree as written" do
      assert_error "x = 1_u32; x + -(1)", "`-(1)` is -1, which doesn't fit in an UInt32, the type of the other operand of `+`",
        inject_primitives: true, filename: "prog.iyi"
    end

    it "writes the operands of a hint as written, and offers no conversion that cannot succeed" do
      assert_error "r = 1; 0x10_i64 * r",
        "convert one: `0x10_i64 * r.to_i64`, or `0x10_i32 * r`, or drop the suffix: `0x10 * r`",
        inject_primitives: true, filename: "prog.iyi"
      assert_error "x = 1; x + 3000000000_i64",
        "`Int32 + Int64`: integer operands of different types; convert one: `x.to_i64 + 3000000000_i64`\n",
        inject_primitives: true, filename: "prog.iyi"
      assert_error "def g(n : Int64) : Int64; n; end; r = 1; n = 2_i64; g(n - 1) * r",
        "convert one: `g(n - 1) * r.to_i64`, or `g(n - 1).to_i32 * r`",
        inject_primitives: true, filename: "prog.iyi"
    end

    it "converts a tree of literals in a hint by suffixing its literals" do
      assert_error "x = 1_i64; (2 * 3_i32) * x",
        "convert one: `(2_i64 * 3_i64) * x`, or `(2 * 3_i32) * x.to_i32`",
        inject_primitives: true, filename: "prog.iyi"
    end

    it "leaves comparisons and shifts alone" do
      assert_type("a = 1; b = 2_i64; a < b", inject_primitives: true, filename: "prog.iyi") { bool }
      assert_type(<<-CODE, inject_primitives: true, filename: "prog.iyi") { int32 }
        struct Int32
          def <<(count : Int64) : Int32
            unsafe_shl(count)
          end
        end

        a = 1
        n = 2_i64
        a << n
        CODE
    end

    it "keeps a Crystal file's left operand" do
      assert_type("big = 3_000_000_000_i64; 2 * big", inject_primitives: true, filename: "prog.cr") { int32 }
      assert_type("a = 1; b = 2_i64; a * b", inject_primitives: true, filename: "prog.cr") { int32 }
    end
  end

  describe "import name conflicts (SPEC.md II.3)" do
    it "reports an ambiguous function at the point of use" do
      assert_error <<-CODE, "'title' is ambiguous here"
        module App
          module Greeter
            extend self

            def title
              1
            end
          end

          module Formal
            extend self

            def title
              2
            end
          end
        end

        module Consumer
          import app/greeter::*
          import app/formal::*

          def self.go
            title
          end
        end

        Consumer.go
        CODE
    end

    it "reports an ambiguous type at the point of use" do
      assert_error <<-CODE, "'Greet' is ambiguous here"
        module App
          module Greeter
            module Greet
            end
          end

          module Formal
            module Greet
            end
          end
        end

        module Consumer
          import app/greeter::*
          import app/formal::*

          struct User
            include Greet
          end
        end
        CODE
    end

    it "does not report two used modules that merely could clash" do
      # Two modules exporting one name is not by itself a mistake. Nothing is
      # wrong until a name is written that could mean either.
      assert_type(<<-CODE) { int32 }
        module App
          module Greeter
            extend self

            def title
              1
            end

            def polite
              1
            end
          end

          module Formal
            extend self

            def title
              2
            end
          end
        end

        module Consumer
          import app/greeter::*
          import app/formal::*

          def self.go
            polite
          end
        end

        Consumer.go
        CODE
    end

    it "resolves an otherwise ambiguous name once one directive is narrowed" do
      assert_type(<<-CODE) { int32 }
        module App
          module Greeter
            extend self

            def title
              1
            end
          end

          module Formal
            extend self

            def title
              true
            end

            def address
              2
            end
          end
        end

        module Consumer
          import app/greeter::*
          import app/formal::{address}

          def self.go
            title
          end
        end

        Consumer.go
        CODE
    end

    # II.3's other rule, and the one that keeps a library from breaking its
    # consumers by adding an export. Checked from inside a nested type,
    # because that is where getting the search order wrong shows up.
    #
    # It needs a module header, so nothing in the source is at top level and
    # there is no last expression to assert a type on. The `: Bool` return
    # restriction is the assertion instead: only one of the two candidates
    # satisfies it, so which one was chosen decides whether this compiles.
    # The pair of specs is what pins it down — the second shows the used
    # function really is found when there is no local one to beat it.

    it "raises on importing names from something that is not a module" do
      assert_error <<-CODE, %(can't import names from App::Greeter, it's a struct)
        module App
          struct Greeter
          end
        end

        module Consumer
          import app/greeter::*
        end
        CODE
    end
  end

  describe "module header" do
    it "puts a module's own functions in scope for the types declared in it" do
      # An iyi module is a compilation unit, so its `def`s are functions in
      # lexical scope. Crystal modules do not work this way, which is what the
      # next spec pins down.
      assert_no_errors <<-CODE
        module app/thing

        def helper
          1
        end

        struct T
          def go : Int32
            helper
          end
        end

        T.new.go
        CODE
    end

    it "puts a module's own functions in scope for a generic type declared in it" do
      # `Box(Int32)` is a generic instance, which is not a named type: the
      # walk out to the module stopped at it, and only a generic type's
      # methods could not call their own module's functions.
      assert_no_errors <<-CODE
        module app/thing

        def helper
          1
        end

        struct Box(T)
          def go : Int32
            helper
          end
        end

        Box(Int32).new.go
        CODE
    end

    it "leaves a Crystal module scoping exactly as it was" do
      assert_error <<-CODE, "undefined local variable or method 'helper'"
        module Thing
          extend self

          def helper
            1
          end

          struct T
            def go
              helper
            end
          end
        end

        Thing::T.new.go
        CODE
    end
  end

  describe "traits are their own type (SPEC.md R-3)" do
    it "refuses to reopen a struct as a trait" do
      assert_error <<-CODE, "Foo is not a trait, it's a struct"
        module App
          struct Foo
          end

          trait Foo
            abstract def show
          end
        end
        CODE
    end

    it "refuses to reopen a module as a trait" do
      assert_error <<-CODE, "Greet is not a trait, it's a module"
        module App
          module Greet
          end

          trait Greet
            abstract def greet
          end
        end
        CODE
    end

    it "refuses to `include` a trait" do
      # The whole point of R-3: a type acquires a trait through an impl, whose
      # location the orphan rule can check. `include` has no such rule.
      assert_error <<-CODE, "can't include App::Show::Showable, it's a trait"
        module App
          module Show
            trait Showable
              abstract def show
            end

            struct Foo
              include Showable

              def show
                1
              end
            end
          end
        end
        CODE
    end

    it "refuses to `extend` a trait" do
      assert_error <<-CODE, "can't extend App::Show::Showable, it's a trait"
        module App
          module Show
            trait Showable
              abstract def show
            end

            struct Foo
              extend Showable
            end
          end
        end
        CODE
    end

    it "still lets an impl register the trait" do
      # `impl` reaches the same machinery `include` does, so refusing the
      # written directive must not close the path the impl needs.
      assert_type(<<-CODE) { bool }
        module App
          module Show
            trait Showable
              abstract def show : Int32
            end

            struct Foo
            end

            impl Showable for Foo
              def show : Int32
                1
              end
            end
          end
        end

        App::Show::Foo.new.is_a?(App::Show::Showable)
        CODE
    end

    it "refuses to import names from a trait" do
      assert_error <<-CODE, "can't import names from App::Show::Showable, it's a trait"
        module App
          module Show
            trait Showable
              abstract def show
            end
          end
        end

        module Consumer
          import app/show/showable::*
        end
        CODE
    end

    it "still lets the selective form name a trait" do
      # `import app/show::{Showable}` loads the *module* and selects a type name
      # from it, which is II.3 working as specified — only naming the trait as
      # the used module itself is refused.
      assert_type(<<-CODE) { types["App"].types["Show"].types["Foo"] }
        module App
          module Show
            trait Showable
              abstract def show : Int32
            end

            struct Foo
            end

            impl Showable for Foo
              def show : Int32
                1
              end
            end
          end
        end

        module Consumer
          import app/show::{Showable, Foo}

          def self.build : Showable
            Foo.new
          end
        end

        Consumer.build
        CODE
    end

    it "refuses to implement a module" do
      assert_error <<-CODE, "can't implement App::Greeter, it's a module. Only a trait can be implemented"
        module App
          module Greeter
          end

          struct Foo
          end

          impl Greeter for Foo
            def greet
              1
            end
          end
        end
        CODE
    end

    # `Enumerable` is a module the compiler declares, so without the import
    # the name found it and the refusal said "it's a generic module", where
    # `impl Comparable` is told the import.
    it "names std/enumerable for `impl Enumerable` without the import" do
      assert_error <<-CODE, "`Enumerable` comes with `import std/enumerable::{Enumerable}`", filename: "nums.iyi"
        struct Nums
        end

        impl Enumerable for Nums
          def each(& : Int32 -> Nil) : Nil
          end
        end
        CODE
    end

    it "refuses to implement a trait for a trait" do
      # A blanket impl in disguise: it would give every implementer of one
      # trait a second one, from a module that has heard of neither.
      assert_error <<-CODE, "it's a trait"
        module App
          module Show
            trait Showable
              abstract def show
            end

            trait Loud
              abstract def shout
            end

            impl Showable for Loud
              def show
                1
              end
            end
          end
        end
        CODE
    end

    # A module that is not a trait is refused as a target for the reason a
    # written `include Greet` is: an impl for it gave every includer the
    # trait with no impl of its own, and `struct Y; include M` answered
    # `is_a?(Showable)` true.
    it "refuses to implement a trait for a module" do
      assert_error <<-CODE, "can't implement Showable for M, it's a module. A trait is implemented for a type"
        trait Showable
          abstract def show : Int32
        end

        module M
        end

        impl Showable for M
          def show : Int32
            1
          end
        end

        struct Y
          include M
        end

        Y.new.show
        CODE
    end

    it "reports a requirement the impl does not satisfy, at the impl" do
      # Crystal's abstract-def check reports at the point the type is first
      # used and names the type. This names the impl and the method.
      assert_error <<-CODE, "impl App::Show::Showable for App::Show::Foo is missing a method required by the trait: show"
        module App
          module Show
            trait Showable
              abstract def show : Int32
            end

            struct Foo
            end

            impl Showable for Foo
            end
          end
        end
        CODE
    end

    it "reports every missing requirement at once" do
      assert_error <<-CODE, "is missing methods required by the trait: shout, show"
        module App
          module Show
            trait Showable
              abstract def show : Int32
              abstract def shout : Int32

              def loud : Int32
                shout
              end
            end

            struct Foo
            end

            impl Showable for Foo
            end
          end
        end
        CODE
    end

    # A method of the required name answered the requirement whatever it
    # took, and the other library's abstract-def pass reported the mismatch
    # at the struct, naming no impl.
    it "reports a requirement answered with other parameters, at the impl" do
      assert_error <<-CODE, "impl App::Show::Showable for App::Show::Foo does not answer App::Show::Showable#show(n : Int32): App::Show::Foo#show(n : String) takes other parameters"
        module App
          module Show
            trait Showable
              abstract def show(n : Int32) : String
            end

            struct Foo
            end

            impl Showable for Foo
              def show(n : String) : String
                n
              end
            end
          end
        end
        CODE
    end

    # `self` in a requirement is the implementing type, so the impl may
    # write the type. It was read as the trait, and refused.
    it "accepts the implementing type where a requirement says self" do
      assert_type(<<-CODE) { int32 }
        trait Cmp
          abstract def cmp(other : self) : Int32
        end

        struct Foo
          def initialize(@v : Int32)
          end

          def v : Int32
            @v
          end
        end

        impl Cmp for Foo
          def cmp(other : Foo) : Int32
            other.v
          end
        end

        Foo.new(2).cmp(Foo.new(1))
        CODE
    end

    it "does not report a requirement an unused type leaves unimplemented" do
      # The point of checking at the impl: today this compiles clean, because
      # Crystal only reports an unimplemented abstract where the type is used.
      assert_error <<-CODE, "is missing a method required by the trait: show"
        module App
          module Show
            trait Showable
              abstract def show : Int32
            end

            struct Unused
            end

            impl Showable for Unused
            end
          end
        end

        1
        CODE
    end

    it "accepts a requirement satisfied by a default method" do
      # A trait method with a body is not a requirement, so an impl that
      # defines only the abstract one is complete.
      assert_type(<<-CODE) { int32 }
        module App
          module Show
            trait Showable
              abstract def show : Int32

              def shown : Int32
                show
              end
            end

            struct Foo
            end

            impl Showable for Foo
              def show : Int32
                21
              end
            end
          end
        end

        App::Show::Foo.new.shown
        CODE
    end

    it "keeps a trait usable as a type restriction" do
      # The reason `TraitType` subclasses the module type rather than replacing
      # it: a value typed by the trait still dispatches to the impl.
      assert_type(<<-CODE) { int32 }
        module App
          module Show
            trait Showable
              abstract def show : Int32
            end

            struct Foo
            end

            impl Showable for Foo
              def show : Int32
                1
              end
            end

            def self.render(x : Showable) : Int32
              x.show
            end
          end
        end

        App::Show.render(App::Show::Foo.new)
        CODE
    end

    # A requirement's own `forall` variable in its return type was looked up
    # in the trait, which has no `U`: "can't resolve return type U", however
    # the impl answered it, and the same in an abstract class. The impl's
    # variable answers it where it stands in the requirement's place.
    it "answers a requirement whose return names its own forall variable" do
      code = <<-CODE
        trait Ident
          abstract def ident(x : U) : U forall U
        end

        abstract class Base
          abstract def same(x : U) : U forall U
        end

        class A < Base
          def same(x : V) : V forall V
            x
          end
        end

        impl Ident for A
          def ident(x : V) : %s forall V
            %s
          end
        end

        {A.new.ident('a'), A.new.same(1)}
        CODE
      assert_type(code % {"V", "x"}) { tuple_of([char, int32]) }
      assert_error code % {"Int32", "1"}, "this method must return U, which is the return type of the overridden method Ident#ident(x : U) forall U, or a subtype of it, not Int32"
    end
  end

  describe "impl coherence (R-3)" do
    it "allows an impl in the module that defines the trait" do
      assert_type(<<-CODE) { types["App"].types["Data"].types["Foo"] }
        module App
          module Data
            struct Foo
            end
          end

          module Show
            trait Showable
              abstract def show
            end

            impl Showable for App::Data::Foo
              def show
                1
              end
            end
          end
        end

        App::Data::Foo.new
        CODE
    end

    it "allows an impl in the module that defines the type" do
      assert_type(<<-CODE) { types["App"].types["Data"].types["Foo"] }
        module App
          module Show
            trait Showable
              abstract def show
            end
          end

          module Data
            struct Foo
            end

            impl App::Show::Showable for Foo
              def show
                1
              end
            end
          end
        end

        App::Data::Foo.new
        CODE
    end

    it "refuses an impl in a module that defines neither" do
      # The case the import DAG does not rule out on its own: a third module
      # that can name both is free to write the impl, and so is a fourth.
      assert_error <<-CODE, "an impl must live in the module that defines the trait"
        module App
          module Show
            trait Showable
              abstract def show
            end
          end

          module Data
            struct Foo
            end
          end

          module Orphan
            impl App::Show::Showable for App::Data::Foo
              def show
                1
              end
            end
          end
        end
        CODE
    end

    it "refuses an impl where neither declaration belongs to a module" do
      # The top level is not a module. Treating it as one is what used to make
      # the rule vacuous for `Error`, which the compiler owns, and for a
      # prelude type: every module was trivially "inside" it.
      assert_error <<-CODE, "neither belongs to a module, so there is no module this impl could be at home in", filename: "x.iyi"
        module App
          module Orphan
            impl Error for String
              def message : String
                self
              end
            end
          end
        end
        CODE
    end

    it "refuses an impl of a module-less trait outside the type's module" do
      # With no module on the trait's side, only the type's side is left to
      # satisfy — and this impl is in neither.
      assert_error <<-CODE, "an impl must live in the module that defines the type (App::Data)", filename: "x.iyi"
        module App
          module Data
            struct Foo
            end
          end

          module Orphan
            impl Error for App::Data::Foo
              def message : String
                "x"
              end
            end
          end
        end
        CODE
    end

    it "allows an impl of a module-less trait in the type's own module" do
      assert_type(<<-CODE, filename: "x.iyi") { types["App"].types["Data"].types["Foo"] }
        module App
          module Data
            struct Foo
            end

            impl Error for Foo
              def message : String
                "x"
              end
            end
          end
        end

        App::Data::Foo.new
        CODE
    end

    it "allows an impl for a module-less type from the trait's own module" do
      # Implementing a trait you own for a type you do not is the other side of
      # the rule, and it stays open — this is how `std/traits` reaches `Int32`.
      assert_type(<<-CODE, filename: "x.iyi") { int32 }
        module App
          module Show
            trait Showable
              abstract def show : Int32
            end

            impl Showable for Int32
              def show : Int32
                1
              end
            end
          end
        end

        1
        CODE
    end

    it "is vacuous when neither declaration is in a module" do
      # A program that never writes a module header is one compilation unit,
      # so there is no other module for an impl to have gone in.
      assert_type(<<-CODE) { types["Foo"] }
        trait Showable
          abstract def show
        end

        struct Foo
        end

        impl Showable for Foo
          def show
            1
          end
        end

        Foo.new
        CODE
    end

    # The orphan rule keeps a second impl out of every other module, so the
    # one left is the module's own. It was accepted, and its methods replaced
    # the first one's: `S.new.f` answered 2.
    it "refuses a second impl of a trait for the same type" do
      assert_error <<-CODE, "S already implements T: a trait is implemented once for a type"
        trait T
          abstract def f : Int32
        end

        struct S
        end

        impl T for S
          def f : Int32
            1
          end
        end

        impl T for S
          def f : Int32
            2
          end
        end
        CODE
    end

    it "lets a subclass implement a trait its superclass implements" do
      assert_type(<<-CODE) { int32 }
        trait T
          abstract def f : Int32
        end

        class Base
        end

        class Derived < Base
        end

        impl T for Base
          def f : Int32
            1
          end
        end

        impl T for Derived
          def f : Int32
            2
          end
        end

        Derived.new.f
        CODE
    end

    # Two traits can require one method, and a type implement both. The
    # second impl's method replaced the first one's, so a call through the
    # first trait ran the second's.
    it "refuses an impl writing a method another trait's impl answers" do
      assert_error <<-CODE, "and impl B for Y writes it again. A type has one method of a name and parameters"
        trait A
          abstract def name : Int32
        end

        trait B
          abstract def name : Int32
        end

        struct Y
        end

        impl A for Y
          def name : Int32
            1
          end
        end

        impl B for Y
          def name : Int32
            2
          end
        end
        CODE
    end

    # And two impls of one parameterised trait, whose methods take the same
    # arguments: the second silently won (SPEC.md II.6).
    it "refuses two impls of a parameterised trait answering one method" do
      assert_error <<-CODE, "App::Conv::User#into is what impl App::Conv::Into(String) for App::Conv::User answers"
        module App
          module Conv
            trait Into(T)
              abstract def into : T
            end

            struct User
            end

            impl Into(String) for User
              def into : String
                "u"
              end
            end

            impl Into(Int32) for User
              def into : Int32
                1
              end
            end
          end
        end
        CODE
    end

    # The same collisions met through a default method, which reaches the
    # type by the impl's include: a call through the first trait ran the
    # second's default, or the method the second impl wrote over it.
    it "refuses a default method another trait's impl answers too" do
      code = <<-CODE
        trait A
          def name : String
            "a"
          end
        end

        trait B
          %s
        end

        struct Y
        end

        impl A for Y
        end

        impl B for Y
          %s
        end
        CODE
      assert_error code % {"def name : String\n    \"b\"\n  end", ""},
        "Y#name is what impl A for Y answers with A's default"
      assert_error code % {"def name : String\n    \"b\"\n  end", ""},
        "and impl B for Y answers it again with B's default. A type has one method of a name and parameters"
      assert_error code % {"abstract def name : String", "def name : String\n    \"b\"\n  end"},
        "and impl B for Y writes it again. A type has one method of a name and parameters"
    end

    it "refuses two parameterisations of a trait whose default takes the same arguments" do
      code = <<-CODE
        trait Conv(T)
          abstract def conv(x : T) : String

          def twice(x : T) : Int32
            1
          end

          %s
        end

        struct U
        end

        impl Conv(String) for U
          def conv(x : String) : String
            x
          end
        end

        impl Conv(Int32) for U
          def conv(x : Int32) : String
            "i"
          end
        end

        U.new.twice(1)
        CODE
      assert_type(code % "") { int32 }
      assert_error code % "def tname : String\n    T.to_s\n  end",
        "U#tname is what impl Conv(String) for U answers with Conv(String)'s default"
    end

    # What stands for both traits by design is left alone: a method the type
    # writes itself, and a trait layered on another, whose default answers
    # the other's requirement - `Indexable`'s `each` and `first` beside
    # `Enumerable`'s.
    it "leaves a default alone where the type writes the method or the traits are layered" do
      assert_type(<<-CODE) { tuple_of([string, int32]) }
        trait A
          def name : String
            "a"
          end

          abstract def each : Int32

          def first : Int32
            each
          end
        end

        trait B
          def name : String
            "b"
          end

          def each : Int32
            1
          end

          def first : Int32
            2
          end
        end

        struct Y
          def name : String
            "y"
          end
        end

        impl B for Y
        end

        impl A for Y
        end

        {Y.new.name, Y.new.first}
        CODE
    end
  end

  describe "generic impls (SPEC.md II.7)" do
    it "implements a trait for every instantiation of a generic type" do
      assert_type(<<-CODE) { int32 }
        trait Showable
          abstract def show
        end

        struct Box(T)
          def initialize(@value : T)
          end

          def value
            @value
          end
        end

        impl Showable for Box(T) forall T
          def show
            value
          end
        end

        Box.new(1).show
        CODE
    end

    it "binds the impl's own parameter names positionally" do
      # `Pair` declared `A, B`; the impl calls them `X, Y`. An impl states
      # arity, not vocabulary — Crystal requires a reopened generic to repeat
      # the declared names, which leaks a type's private naming.
      assert_type(<<-CODE) { bool }
        trait Showable
          abstract def show
        end

        struct Pair(A, B)
          def initialize(@first : A, @second : B)
          end

          def second
            @second
          end
        end

        impl Showable for Pair(X, Y) forall X, Y
          def show : Y
            second
          end
        end

        Pair.new(1, true).show
        CODE
    end

    it "requires the binder" do
      assert_error <<-CODE, "introduce the parameters with `forall`"
        trait Showable
          abstract def show
        end

        struct Box(T)
        end

        impl Showable for Box(T)
          def show
            1
          end
        end
        CODE
    end

    it "refuses a specialised impl" do
      assert_error <<-CODE, "iyi has no specialised impls"
        trait Showable
          abstract def show
        end

        struct Box(T)
        end

        impl Showable for Box(Int32)
          def show
            1
          end
        end
        CODE
    end

    it "refuses a concrete argument alongside a binder" do
      assert_error <<-CODE, "iyi has no specialised impls"
        trait Showable
          abstract def show
        end

        struct Pair(A, B)
        end

        impl Showable for Pair(T, Int32) forall T
          def show
            1
          end
        end
        CODE
    end

    # A splat parameter is bound the way it was declared. `Tuple(*T) forall
    # T` was told T was not one of the `forall` names.
    it "binds a splat parameter written with its splat" do
      assert_type(<<-CODE) { int32 }
        trait Sized
          abstract def count : Int32
        end

        impl Sized for Tuple(*X) forall X
          def count : Int32
            1
          end
        end

        {1, 2}.count
        CODE
    end

    # The refusal names one parameter for each the generic declares, splat
    # included. Built from the written arguments, `Proc(Int32)` was told to
    # write `Proc(T) forall T`, which is refused for its arity.
    it "suggests the splat generic's own parameters" do
      assert_error <<-CODE, "Write `impl Sized for Proc(*T, R) forall T, R`"
        trait Sized
          abstract def count : Int32
        end

        impl Sized for Proc(Int32)
          def count : Int32
            1
          end
        end
        CODE
    end

    it "refuses a blanket impl" do
      assert_error <<-CODE, "can't implement Showable for every type"
        trait Showable
          abstract def show
        end

        impl Showable for T forall T
          def show
            1
          end
        end
        CODE
    end

    it "refuses a blanket impl before complaining about its bound" do
      # Refusing the blanket form is permanent; the bound being unimplemented
      # is not. The permanent answer is the more useful one.
      assert_error <<-CODE, "can't implement Showable for every type"
        trait Showable
          abstract def show
        end

        impl Showable for T forall T : Showable
          def show
            1
          end
        end
        CODE
    end

    it "rejects bounds as unimplemented" do
      assert_error <<-CODE, "trait bounds on impl type parameters"
        trait Showable
          abstract def show
        end

        struct Box(T)
        end

        impl Showable for Box(T) forall T : Showable
          def show
            1
          end
        end
        CODE
    end

    it "checks arity" do
      assert_error <<-CODE, "wrong number of type vars"
        trait Showable
          abstract def show
        end

        struct Box(T)
        end

        impl Showable for Box(T, U) forall T, U
          def show
            1
          end
        end
        CODE
    end

    it "refuses binding one parameter twice" do
      assert_error <<-CODE, "is bound twice"
        trait Showable
          abstract def show
        end

        struct Pair(A, B)
        end

        impl Showable for Pair(T, T) forall T
          def show
            1
          end
        end
        CODE
    end

    it "refuses an unused binder name" do
      assert_error <<-CODE, "which is never used"
        trait Showable
          abstract def show
        end

        struct Box(T)
        end

        impl Showable for Box(T) forall T, U
          def show
            1
          end
        end
        CODE
    end

    it "refuses a rename that would capture" do
      # `Pair` declared `A`; renaming the impl's `X` to `A` would silently turn
      # a body reference to `A` into the type parameter.
      assert_error <<-CODE, "can't also be used as a name here"
        trait Showable
          abstract def show
        end

        struct A
        end

        struct Pair(A, B)
        end

        impl Showable for Pair(X, Y) forall X, Y
          def show
            A.new
          end
        end
        CODE
    end

    it "refuses `forall` on a target that takes no parameters" do
      assert_error <<-CODE, "has nothing to bind"
        trait Showable
          abstract def show
        end

        struct Foo
        end

        impl Showable for Foo forall T
          def show
            1
          end
        end
        CODE
    end

    # `impl Show for Box(T) forall T` lists the generic `Box(T)` among Show's
    # includers. The recursive-struct check walked that list, never met
    # `Box(Show)`, and the compiler overflowed its stack laying it out.
    it "refuses a generic struct holding a trait it implements" do
      assert_error <<-CODE, "recursive struct Box(Show) detected"
        trait Show
          abstract def show : Int32
        end

        struct Box(T)
          def initialize(@value : T)
          end
        end

        impl Show for Box(T) forall T
          def show : Int32
            1
          end
        end

        impl Show for Int32
          def show : Int32
            2
          end
        end

        Box(Show).new(1)
        CODE
    end
  end

  # A bound on a *method*'s free variable, which is a different mechanism from
  # a bound on an impl's parameter: the method exists either way, so there is
  # one check where the variable binds and nothing to defer. The impl form
  # stays unimplemented — see the `describe` above.
  describe "trait bounds on a method (SPEC.md II.7)" do
    it "accepts a call whose bound type implements the trait" do
      assert_type(<<-CODE) { int32 }
        module App
          module Show
            trait Showable
              abstract def show : Int32
            end

            struct Foo
            end

            impl Showable for Foo
              def show : Int32
                1
              end
            end

            def self.render(x : T) : Int32 forall T : Showable
              x.show
            end
          end
        end

        App::Show.render(App::Show::Foo.new)
        CODE
    end

    it "refuses a call whose bound type does not implement the trait" do
      assert_error <<-CODE, "Char does not implement App::Show::Showable, required by `T` in `render`"
        module App
          module Show
            trait Showable
              abstract def show : Int32
            end

            def self.render(x : T) : Int32 forall T : Showable
              1
            end
          end
        end

        App::Show.render('a')
        CODE
    end

    it "binds through a block's return type" do
      # The shape the Kemal router needs: nothing in the parameter list
      # mentions the bounded variable.
      assert_type(<<-CODE) { int32 }
        module App
          module Router
            trait IntoBody
              abstract def into_body : Int32
            end

            impl IntoBody for Char
              def into_body : Int32
                1
              end
            end

            # The body does not call the block: the spec harness runs a
            # minimal prelude with no `Proc#call`, and what is under test is
            # where `B` binds, not what the body does with it.
            def self.add_route(&block : Int32 -> B) : Int32 forall B : IntoBody
              1
            end
          end
        end

        App::Router.add_route { |x| 'a' }
        CODE
    end

    it "refuses a block whose return type does not implement the trait" do
      assert_error <<-CODE, "Bool does not implement App::Router::IntoBody, required by `B` in `add_route`"
        module App
          module Router
            trait IntoBody
              abstract def into_body : Int32
            end

            def self.add_route(&block : Int32 -> B) : Int32 forall B : IntoBody
              1
            end
          end
        end

        App::Router.add_route { |x| true }
        CODE
    end

    it "checks only the names that carry a bound" do
      assert_error <<-CODE, "does not implement App::Show::Showable, required by `A` in `pair`"
        module App
          module Show
            trait Showable
              abstract def show : Int32
            end

            impl Showable for Char
              def show : Int32
                1
              end
            end

            def self.pair(a : A, b : B) : Int32 forall A : Showable, B
              a.show
            end
          end
        end

        App::Show.pair('a', true)
        App::Show.pair(true, 'a')
        CODE
    end

    it "refuses a bound that is not a trait" do
      assert_error <<-CODE, "can't bound T by App::Helpers, it's a module. A bound is a trait, and nothing else"
        module App
          module Helpers
          end

          def self.f(x : T) : Int32 forall T : Helpers
            1
          end
        end

        App.f(1)
        CODE
    end

    # Read as a path, `Into(String)` was any `Into`: a type with only `impl
    # Into(Int32)` met it, under `forall` and under `where` alike.
    it "checks a parameterised bound at its arguments" do
      code = <<-CODE
        trait Into(T)
          abstract def into : T
        end

        struct B
        end

        impl Into(%s) for B
          def into : %s
            %s
          end
        end

        trait Bag
          type Elem
          abstract def items : Array(Elem)

          def conv : Int32 where Elem : Into(String)
            1
          end
        end

        struct S
        end

        impl Bag for S
          type Elem = B

          def items : Array(B)
            [B.new]
          end
        end

        def as_s(x : T) : Int32 forall T : Into(String)
          1
        end

        %s
        CODE
      assert_type(code % {"String", "String", "\"b\"", "{as_s(B.new), S.new.conv}"}) { tuple_of([int32, int32]) }
      assert_error code % {"Int32", "Int32", "2", "as_s(B.new)"}, "B does not implement Into(String), required by `T` in `as_s`"
      assert_error code % {"Int32", "Int32", "2", "S.new.conv"}, "B does not implement Into(String), required by `where Elem : Into(String)` in `conv`"
    end
  end

  # iyi: `trait Ord : Eq` — a trait requiring another trait (SPEC.md II.6).
  # A requirement, not an inclusion, so a type still acquires `Eq` only by
  # having an `impl Eq for` it — which is what keeps R-3 the only route in.
  describe "supertraits" do
    it "lets a default method call a method the required trait provides" do
      # `Ord` never declares `eq`. It is the requirement that guarantees the
      # implementer has one.
      assert_type(<<-CODE) { bool }
        module App
          module Cmp
            trait Eq
              abstract def eq : Bool
            end

            trait Ord : Eq
              abstract def key : Int32

              def same : Bool
                eq
              end
            end

            struct N
              def initialize
              end
            end

            impl Eq for N
              def eq : Bool
                true
              end
            end

            impl Ord for N
              def key : Int32
                1
              end
            end
          end
        end

        App::Cmp::N.new.same
        CODE
    end

    it "reports a required trait the type does not implement" do
      assert_error <<-CODE, "needs an impl of App::Cmp::Eq for App::Cmp::N first"
        module App
          module Cmp
            trait Eq
              abstract def eq : Bool
            end

            trait Ord : Eq
              abstract def key : Int32
            end

            struct N
            end

            impl Ord for N
              def key : Int32
                1
              end
            end
          end
        end
        CODE
    end

    it "does not let implementing the requiring trait confer the required one" do
      # The reason this is a requirement rather than an `include`: if `Ord`
      # included `Eq`, every implementer of `Ord` would satisfy `Eq` with no
      # impl anywhere, which is the open-class hole R-3 closes.
      assert_error <<-CODE, "needs an impl of App::Cmp::Eq for App::Cmp::M first"
        module App
          module Cmp
            trait Eq
              abstract def eq : Bool
            end

            trait Ord : Eq
              abstract def key : Int32
            end

            struct N
              def initialize
              end
            end

            impl Eq for N
              def eq : Bool
                true
              end
            end

            impl Ord for N
              def key : Int32
                1
              end
            end

            struct M
            end

            impl Ord for M
              def key : Int32
                2
              end
            end
          end
        end
        CODE
    end

    it "reports every required trait that is missing at once" do
      assert_error <<-CODE, "needs impls of App::Cmp::Eq, App::Cmp::Show for App::Cmp::N first"
        module App
          module Cmp
            trait Eq
              abstract def eq : Bool
            end

            trait Show
              abstract def show : String
            end

            trait Ord : Eq, Show
              abstract def key : Int32
            end

            struct N
            end

            impl Ord for N
              def key : Int32
                1
              end
            end
          end
        end
        CODE
    end

    it "refuses a requirement that is not a trait" do
      assert_error <<-CODE, "can't require App::Cmp::Helpers, it's a module. A trait can only require another trait"
        module App
          module Cmp
            module Helpers
            end

            trait Ord : Helpers
              abstract def key : Int32
            end
          end
        end
        CODE
    end

    it "refuses a trait that requires itself" do
      assert_error <<-CODE, "App::Cmp::Ord can't require itself"
        module App
          module Cmp
            trait Ord : Ord
              abstract def key : Int32
            end
          end
        end
        CODE
    end

    it "refuses the same requirement twice" do
      assert_error <<-CODE, "App::Cmp::Ord already requires App::Cmp::Eq"
        module App
          module Cmp
            trait Eq
              abstract def eq : Bool
            end

            trait Ord : Eq, Eq
              abstract def key : Int32
            end
          end
        end
        CODE
    end

    # `trait Ord(T) : Cmp(T)` was a parse error at the `(`. The supertrait is
    # read at each impl's arguments: `impl Ord(N)` needs `Cmp(N)`, and an
    # `impl Cmp(String)` is not that.
    it "reads a parameterised supertrait at the impl's arguments" do
      code = <<-CODE
        module App
          module Cmp
            trait Cmp(T)
              abstract def cmp(other : T) : Int32
            end

            trait Ord(T) : Cmp(T)
              def gt(other : T) : Int32
                cmp(other)
              end
            end

            struct N
              def initialize
              end
            end

            impl Cmp(%s) for N
              def cmp(other : %s) : Int32
                1
              end
            end

            impl Ord(N) for N
            end
          end
        end

        App::Cmp::N.new.gt(App::Cmp::N.new)
        CODE
      assert_type(code % {"N", "N"}) { int32 }
      assert_error code % {"String", "String"}, "impl App::Cmp::Ord(App::Cmp::N) for App::Cmp::N needs an impl of App::Cmp::Cmp(App::Cmp::N) for App::Cmp::N first"
    end
  end

  # iyi: `type Elem` — an associated type (SPEC.md II.6). It is an output of the
  # impl, not an input the caller picks, which is why a trait that declares one
  # can be implemented only once for a type.
  describe "associated types" do
    it "resolves the trait's own signatures through the impl's answer" do
      assert_type(<<-CODE) { string }
        module App
          module Coll
            trait Container
              type Elem

              abstract def first : Elem

              def describe : Elem
                first
              end
            end

            struct Names
              def initialize
              end
            end

            impl Container for Names
              type Elem = String

              def first : String
                "ada"
              end
            end
          end
        end

        App::Coll::Names.new.describe
        CODE
    end

    it "lets two types answer it differently" do
      assert_type(<<-CODE) { int32 }
        module App
          module Coll
            trait Container
              type Elem

              abstract def first : Elem
            end

            struct Names
              def initialize
              end
            end

            impl Container for Names
              type Elem = String

              def first : String
                "ada"
              end
            end

            struct Counts
              def initialize
              end
            end

            impl Container for Counts
              type Elem = Int32

              def first : Int32
                42
              end
            end
          end
        end

        App::Coll::Counts.new.first
        CODE
    end

    it "checks the impl's signature against its own answer" do
      assert_error <<-CODE, "must return String"
        module App
          module Coll
            trait Container
              type Elem

              abstract def first : Elem
            end

            struct Names
              def initialize
              end
            end

            impl Container for Names
              type Elem = String

              def first : Int32
                1
              end
            end
          end
        end

        App::Coll::Names.new.first
        CODE
    end

    it "reports an associated type the impl does not answer" do
      assert_error <<-CODE, "impl App::Coll::Container for App::Coll::Names does not answer an associated type the trait declares: Elem"
        module App
          module Coll
            trait Container
              type Elem

              abstract def first : Elem
            end

            struct Names
            end

            impl Container for Names
              def first : String
                "ada"
              end
            end
          end
        end
        CODE
    end

    it "reports an answer the trait never asked for" do
      assert_error <<-CODE, "App::Coll::Container declares no associated type named Key. It declares: Elem"
        module App
          module Coll
            trait Container
              type Elem

              abstract def first : Elem
            end

            struct Names
            end

            impl Container for Names
              type Elem = String
              type Key = Int32

              def first : String
                "ada"
              end
            end
          end
        end
        CODE
    end

    it "refuses a second impl of the same trait for one type" do
      # The whole difference from a parameter: a second answer would make a
      # call on the type ambiguous about which impl it meant.
      assert_error <<-CODE, "already implements App::Coll::Container, and a trait with associated types can be implemented only once for a type"
        module App
          module Coll
            trait Container
              type Elem

              abstract def first : Elem
            end

            struct Names
              def initialize
              end
            end

            impl Container for Names
              type Elem = String

              def first : String
                "ada"
              end
            end

            impl Container for Names
              type Elem = Int32

              def first : Int32
                1
              end
            end
          end
        end
        CODE
    end

    it "refuses one declared anywhere but a trait or an impl body" do
      assert_error <<-CODE, "an associated type can only be declared directly in a trait or an impl body"
        module App
          module Coll
            trait Container
              type Elem

              abstract def first : Elem
            end

            struct Names
            end

            impl Container for Names
              type Elem = String

              struct Inner
                type Nested = Int32
              end

              def first : String
                "ada"
              end
            end
          end
        end
        CODE
    end

    it "allows a default method bounded on the associated type" do
      assert_type(<<-CODE) { int32 }
        module App
          module Coll
            trait Cmp
              abstract def cmp : Int32
            end

            trait Container
              type Elem

              abstract def first : Elem

              def biggest : Elem where Elem : Cmp
                first
              end
            end

            struct Score
              def initialize
              end
            end

            impl Cmp for Score
              def cmp : Int32
                1
              end
            end

            struct Scores
              def initialize
              end
            end

            impl Container for Scores
              type Elem = Score

              def first : Score
                Score.new
              end
            end
          end
        end

        App::Coll::Scores.new.biggest.cmp
        CODE
    end

    it "reports an element type that does not meet the bound" do
      # The point of the bound: Crystal duck-types these and fails at
      # instantiation, naming neither the bound nor the element type.
      assert_error <<-CODE, "Int32 does not implement App::Coll::Cmp, required by `where Elem : App::Coll::Cmp` in `biggest`"
        module App
          module Coll
            trait Cmp
              abstract def cmp : Int32
            end

            trait Container
              type Elem

              abstract def first : Elem

              def biggest : Elem where Elem : Cmp
                first
              end
            end

            struct Raw
              def initialize
              end
            end

            impl Container for Raw
              type Elem = Int32

              def first : Int32
                1
              end
            end
          end
        end

        App::Coll::Raw.new.biggest
        CODE
    end

    it "leaves an unbounded method alone on the same trait" do
      # Only the bounded method is restricted; the rest of the trait stays
      # available whatever the element type is.
      assert_type(<<-CODE) { int32 }
        module App
          module Coll
            trait Cmp
              abstract def cmp : Int32
            end

            trait Container
              type Elem

              abstract def first : Elem

              def biggest : Elem where Elem : Cmp
                first
              end

              def any : Elem
                first
              end
            end

            struct Raw
              def initialize
              end
            end

            impl Container for Raw
              type Elem = Int32

              def first : Int32
                1
              end
            end
          end
        end

        App::Coll::Raw.new.any
        CODE
    end

    it "refuses a where bound that is not a trait" do
      assert_error <<-CODE, "can't bound Elem by App::Coll::Helpers, it's a module. A bound is a trait, and nothing else"
        module App
          module Coll
            module Helpers
            end

            trait Container
              type Elem

              abstract def first : Elem

              def go : Elem where Elem : Helpers
                first
              end
            end

            struct Raw
              def initialize
              end
            end

            impl Container for Raw
              type Elem = Int32

              def first : Int32
                1
              end
            end
          end
        end

        App::Coll::Raw.new.go
        CODE
    end

    it "refuses a name that is both a parameter and an associated type" do
      assert_error <<-CODE, "declares T both as a parameter and as an associated type"
        module App
          module Coll
            trait Both(T)
              type T

              abstract def go : T
            end
          end
        end
        CODE
    end

    # A subtrait's default naming its supertrait's associated type was
    # "undefined constant Elem", though its body could call `items`.
    it "lets a default name the required trait's associated type" do
      assert_type(<<-CODE) { tuple_of([int32, string]) }
        module App
          module Coll
            trait Bag
              type Elem
              abstract def item : Elem
            end

            trait Sorted : Bag
              def smallest : Elem
                item.as(Elem)
              end
            end

            struct S
            end

            impl Bag for S
              type Elem = Int32

              def item : Int32
                3
              end
            end

            impl Sorted for S
            end

            struct W
            end

            impl Bag for W
              type Elem = String

              def item : String
                "b"
              end
            end

            impl Sorted for W
            end
          end
        end

        {App::Coll::S.new.smallest, App::Coll::W.new.smallest}
        CODE
    end
  end

  # iyi: errors are ordinary union members (SPEC.md III.1). `Error` is the
  # compiler's own marker trait: what makes a member an error member is that
  # its type implements it, which needs no new syntax and no new type machinery.
  describe "errors" do
    it "lets a module implement the compiler's Error trait" do
      assert_type(<<-CODE) { types["App"].types["Fails"].types["IOError"] }
        module App
          module Fails
            struct IOError
              def initialize
              end
            end

            impl Error for IOError
              def message : String
                "boom"
              end
            end
          end
        end

        App::Fails::IOError.new
        CODE
    end

    it "checks Error's own requirement" do
      assert_error <<-CODE, "impl Error for App::Fails::Bad is missing a method required by the trait: message"
        module App
          module Fails
            struct Bad
            end

            impl Error for Bad
            end
          end
        end
        CODE
    end

    it "reports an error member left unhandled" do
      # III.1.3, and the main ergonomic argument for the whole approach:
      # adding an error member turns every incomplete `case` into an error.
      assert_error <<-CODE, "case is not exhaustive"
        module App
          module Fails
            struct IOError
              def initialize
              end
            end

            impl Error for IOError
              def message : String
                "boom"
              end
            end

            def self.read : String | IOError
              IOError.new
            end

            def self.go : Int32
              result = read
              case result
              in String then 1
              end
            end
          end
        end

        App::Fails.go
        CODE
    end

    it "types a call from its declared error union, not from its body" do
      # SPEC.md III.1.8, IV.2: the signature is the contract. Typed from the
      # body, `never` was `Int32` and `never!` was refused as having "no error
      # to propagate", while a build reading `never` from its `.iyimod` typed
      # it `Int32 | IOError`.
      assert_type(<<-CODE, filename: "x.iyi") { union_of(int32, types["App"].types["Fails"].types["IOError"]) }
        module App
          module Fails
            struct IOError
              def initialize
              end
            end

            impl Error for IOError
              def message : String
                "boom"
              end
            end

            def self.never : Int32 | IOError
              1
            end

            def self.go : Int32 | IOError
              never!
            end
          end
        end

        App::Fails.go
        CODE
    end

    it "propagates an error member out of the enclosing method" do
      # III.1.2. `read` can fail; `load` says so in its own return type, and
      # `!` is what carries the failure across without a `case`. The filename
      # matters: `!` is the operator only in a `.iyi` file.
      assert_type(<<-CODE, filename: "x.iyi") { union_of(int32, types["App"].types["Fails"].types["IOError"]) }
        module App
          module Fails
            struct IOError
              def initialize
              end
            end

            impl Error for IOError
              def message : String
                "boom"
              end
            end

            def self.read(missing : Bool) : String | IOError
              return IOError.new if missing
              "contents"
            end

            # `length` takes a `String`, so this only matches if `!` narrowed
            # `text` to the union's non-error member. Without the narrowing it
            # would still be `String | IOError` and no overload would match.
            def self.length(s : String) : Int32
              1
            end

            def self.load(missing : Bool) : Int32 | IOError
              text = read(missing)!
              length(text)
            end
          end
        end

        App::Fails.load(false)
        CODE
    end

    it "refuses to propagate where there is no error member" do
      # III.1.1's degenerate cases are rejected rather than given a surprising
      # meaning: without this, `!` here compiles and silently does nothing.
      assert_error <<-CODE, "`!` has no error to propagate: no member of (Int32 | Nil) implements `Error`", filename: "x.iyi"
        module App
          module Fails
            def self.maybe(missing : Bool) : Int32?
              return nil if missing
              1
            end

            def self.go : Int32?
              maybe(false)!
            end
          end
        end

        App::Fails.go
        CODE
    end

    it "refuses to propagate where every member is an error" do
      assert_error <<-CODE, "`!` can never produce a value: every member of App::Fails::IOError implements `Error`", filename: "x.iyi"
        module App
          module Fails
            struct IOError
              def initialize
              end
            end

            impl Error for IOError
              def message : String
                "boom"
              end
            end

            def self.always : IOError
              IOError.new
            end

            def self.go : IOError
              always!
            end
          end
        end

        App::Fails.go
        CODE
    end

    it "reports an enclosing return type that does not admit the error" do
      # It used to be the ordinary return-type check on the `return` the
      # expansion wrote: "must return String but it is returning IOError",
      # which is true and mentions neither the operator that put it there nor
      # the two ways out. The operator asks the enclosing signature itself now.
      assert_error <<-CODE, "`!` propagates App::Fails::IOError out of `go`", filename: "x.iyi"
        module App
          module Fails
            struct IOError
              def initialize
              end
            end

            impl Error for IOError
              def message : String
                "boom"
              end
            end

            def self.read(missing : Bool) : String | IOError
              return IOError.new if missing
              "contents"
            end

            def self.go : String
              read(false)!
            end
          end
        end

        App::Fails.go
        CODE
    end

    it "reports an error member the enclosing signature does not list at the `!`" do
      # It was the other library's "must return (Int32 | ParseError) but it
      # is returning IOError", reported at the signature.
      assert_error <<-CODE, "`!` propagates App::Fails::IOError out of `go`, and `go` returns (App::Fails::ParseError | Int32), which does not include it", filename: "x.iyi"
        module App
          module Fails
            struct IOError
              def initialize
              end
            end

            impl Error for IOError
              def message : String
                "boom"
              end
            end

            struct ParseError
              def initialize
              end
            end

            impl Error for ParseError
              def message : String
                "bad"
              end
            end

            def self.read(missing : Bool) : Int32 | IOError
              return IOError.new if missing
              1
            end

            def self.go : Int32 | ParseError
              read(false)!
            end
          end
        end

        App::Fails.go
        CODE
    end

    it "does not make Nil an error" do
      # III.1.5: absence and failure stay distinct, so `T?` is not an error
      # union and nothing here touches it.
      assert_type(<<-CODE) { nilable int32 }
        module App
          module Fails
            def self.maybe(missing : Bool) : Int32?
              return nil if missing
              1
            end
          end
        end

        App::Fails.maybe(false)
        CODE
    end

    it "refuses `!` in initialize, where `new` would drop the error" do
      assert_error <<-CODE, "`!` can't propagate out of `initialize`", filename: "x.iyi"
        module App
          module Fails
            struct ParseError
              def initialize
              end
            end

            impl Error for ParseError
              def message : String
                "bad"
              end
            end

            def self.parse(bad : Bool) : Int32 | ParseError
              return ParseError.new if bad
              1
            end

            class Box
              @value : Int32

              def initialize(bad : Bool)
                @value = Fails.parse(bad)!
              end
            end
          end
        end

        App::Fails::Box.new(true)
        CODE
    end

    it "refuses a `return` in initialize that leaves a field unassigned" do
      assert_error <<-CODE, "`return` can't leave `initialize` before @name is assigned", filename: "x.iyi"
        class Box
          @value : Int32
          @name : String

          def initialize(early : Bool)
            @value = 1
            return if early
            @name = "named"
          end
        end

        Box.new(true)
        CODE
    end

    it "keeps a `return` in initialize once every field is assigned" do
      # `std/regex`'s `RxRuns` stops there when the automaton does not apply.
      assert_no_errors <<-CODE, filename: "x.iyi"
        class Box
          @value : Int32
          @name : String

          def initialize(early : Bool)
            @value = 1
            @name = "named"
            return if early
            @value = 2
          end
        end

        Box.new(true)
        CODE
    end

    # iyi: a module's initialisation may not fail (SPEC.md III.5). Already
    # rejected before this, but through Crystal's rule about `return` — which
    # is what the expansion happens to be made of, and explains nothing.
    it "refuses to propagate out of a module's initialisation" do
      assert_error <<-CODE, "`!` can't propagate out of a module's initialisation", filename: "x.iyi"
        module App
          module Fails
            struct IOError
              def initialize
              end
            end

            impl Error for IOError
              def message : String
                "boom"
              end
            end

            def self.read(missing : Bool) : Int32 | IOError
              return IOError.new if missing
              1
            end
          end
        end

        App::Fails.read(false)!
        CODE
    end

    it "still reports a plain top-level `return` as itself" do
      assert_error "return", "can't return from top level", filename: "x.iyi"
    end

    # iyi: `defer` (SPEC.md III.1.4). The shape of the expansion is specced in
    # `spec/compiler/normalize/defer_spec.cr`; what matters here is that it
    # leaves the scope's type alone — the cleanup is a registered proc plus
    # an `ensure`, and neither contributes to a value. The harness has no
    # prelude, so each fixture carries the runtime pair as typed no-ops.
    it "leaves the value of the scope alone" do
      assert_type(<<-CODE, filename: "x.iyi") { int32 }
        def __iyi_defer_push(cleanup : -> Nil) : Nil
        end

        def __iyi_defer_pop_run : Nil
        end

        module App
          module Res
            def self.close : Char
              'x'
            end

            def self.go : Int32
              defer close
              1
            end
          end
        end

        App::Res.go
        CODE
    end

    it "keeps a defer in a method that propagates" do
      assert_type(<<-CODE, filename: "x.iyi") { union_of(int32, types["App"].types["Res"].types["IOError"]) }
        def __iyi_defer_push(cleanup : -> Nil) : Nil
        end

        def __iyi_defer_pop_run : Nil
        end

        module App
          module Res
            struct IOError
              def initialize
              end
            end

            impl Error for IOError
              def message : String
                "boom"
              end
            end

            def self.close : Char
              'x'
            end

            def self.open(missing : Bool) : Int32 | IOError
              return IOError.new if missing
              1
            end

            def self.go(missing : Bool) : Int32 | IOError
              defer close
              open(missing)!
            end
          end
        end

        App::Res.go(false)
        CODE
    end

    # iyi: `it` in a `case` branch (SPEC.md III.1.1). An assignment, not new
    # machinery, so it picks up the narrowing the branch already did.
    it "binds `it` to the value a case is matching, narrowed per branch" do
      # `length` takes a `String`, so this only compiles if `it` is the narrowed
      # value and not the whole union.
      assert_type(<<-CODE, filename: "x.iyi") { int32 }
        module App
          module Fails
            struct IOError
              def initialize
              end
            end

            impl Error for IOError
              def message : String
                "boom"
              end
            end

            def self.read(missing : Bool) : String | IOError
              return IOError.new if missing
              "contents"
            end

            def self.length(s : String) : Int32
              1
            end

            def self.go(missing : Bool) : Int32
              case read(missing)
              in String  then length(it)
              in IOError then length(it.message)
              end
            end
          end
        end

        App::Fails.go(false)
        CODE
    end

    it "binds `it` in a `when` branch and in the else" do
      assert_type(<<-CODE, filename: "x.iyi") { int32 }
        module App
          module Fails
            def self.go(n : Int32) : Int32
              case n
              when Int32 then it
              else            it
              end
            end
          end
        end

        App::Fails.go(1)
        CODE
    end

    it "leaves `it` undefined where a case has a tuple subject" do
      # There is no single value to name, so `it` is left a call rather than
      # bound to one of the elements.
      assert_error <<-CODE, "undefined local variable or method 'it'", filename: "x.iyi"
        module App
          module Fails
            def self.go(a : Int32, b : Int32) : Int32
              case {a, b}
              in {Int32, Int32} then it
              end
            end
          end
        end

        App::Fails.go(1, 2)
        CODE
    end

    it "leaves `it` undefined in a Crystal file" do
      assert_error <<-CODE, "undefined local variable or method 'it'"
        module App
          module Fails
            def self.go(n : Int32) : Int32
              case n
              when Int32 then it
              else            n
              end
            end
          end
        end

        App::Fails.go(1)
        CODE
    end

    # iyi: `.or(default)` and `.or_panic` — III.1.3's two conveniences, for
    # where a `case` is overkill. Compiler-known rather than trait methods:
    # by II.1 an ordinary call on `Int32 | IOError` would need *both* members
    # to implement it, which is the thing this design avoids.
    it "recovers from an error with a default" do
      assert_type(<<-CODE, filename: "x.iyi") { int32 }
        module App
          module Fails
            struct IOError
              def initialize
              end
            end

            impl Error for IOError
              def message : String
                "boom"
              end
            end

            def self.read_port(missing : Bool) : Int32 | IOError
              return IOError.new if missing
              1234
            end

            def self.port(missing : Bool) : Int32
              read_port(missing).or(8080)
            end
          end
        end

        App::Fails.port(true)
        CODE
    end

    it "widens the result when the default is of another type" do
      # Nothing computes this: the expansion is an `if`, so the result is the
      # union of the default and what `is_a?(::Error)` left on the other side.
      assert_type(<<-CODE, filename: "x.iyi") { union_of(int32, char) }
        module App
          module Fails
            struct IOError
              def initialize
              end
            end

            impl Error for IOError
              def message : String
                "boom"
              end
            end

            def self.read_port(missing : Bool) : Int32 | IOError
              return IOError.new if missing
              1234
            end

            def self.port(missing : Bool) : Int32 | Char
              read_port(missing).or('x')
            end
          end
        end

        App::Fails.port(true)
        CODE
    end

    it "recovers by panicking, leaving only the non-error members" do
      # `raise` is `NoReturn`, so the error branch contributes nothing to the
      # type. Defined here because the semantic harness runs without a prelude.
      assert_type(<<-CODE, filename: "x.iyi") { int32 }
        def raise(message : String) : NoReturn
          while true
          end
        end

        module App
          module Fails
            struct IOError
              def initialize
              end
            end

            impl Error for IOError
              def message : String
                "boom"
              end
            end

            def self.read_port(missing : Bool) : Int32 | IOError
              return IOError.new if missing
              1234
            end

            def self.port(missing : Bool) : Int32
              read_port(missing).or_panic
            end
          end
        end

        App::Fails.port(false)
        CODE
    end

    it "reaches `message` across a union of several error types" do
      # `.or_panic` calls `message` on the narrowed value, which here holds two
      # unrelated error types. That resolves by II.1: both implement `Error`,
      # so their union does, and the marker trait carries the call.
      assert_type(<<-CODE, filename: "x.iyi") { int32 }
        def raise(message : String) : NoReturn
          while true
          end
        end

        module App
          module Fails
            struct IOError
              def initialize
              end
            end

            impl Error for IOError
              def message : String
                "boom"
              end
            end

            struct ParseError
              def initialize
              end
            end

            impl Error for ParseError
              def message : String
                "bad"
              end
            end

            def self.read(missing : Bool, bad : Bool) : Int32 | IOError | ParseError
              return IOError.new if missing
              return ParseError.new if bad
              1234
            end

            def self.port(missing : Bool, bad : Bool) : Int32
              read(missing, bad).or_panic
            end
          end
        end

        App::Fails.port(false, false)
        CODE
    end

    it "refuses to recover where there is no error member" do
      assert_error <<-CODE, "`.or` has no error to recover: no member of (Int32 | Nil) implements `Error`", filename: "x.iyi"
        module App
          module Fails
            def self.maybe(missing : Bool) : Int32?
              return nil if missing
              1
            end

            def self.go : Int32?
              maybe(false).or(0)
            end
          end
        end

        App::Fails.go
        CODE
    end

    it "refuses to recover where every member is an error" do
      # The default would be the only outcome, which is dead code dressed up as
      # a fallback — rejected for the same reason `!` rejects this operand.
      assert_error <<-CODE, "`.or` can only ever return its default: every member of App::Fails::IOError implements `Error`", filename: "x.iyi"
        module App
          module Fails
            struct IOError
              def initialize
              end
            end

            impl Error for IOError
              def message : String
                "boom"
              end
            end

            def self.always : IOError
              IOError.new
            end

            def self.go : Int32
              always.or(0)
            end
          end
        end

        App::Fails.go
        CODE
    end

    it "refuses to panic-recover where every member is an error" do
      assert_error <<-CODE, "`.or_panic` can never produce a value: every member of App::Fails::IOError implements `Error`", filename: "x.iyi"
        def raise(message : String) : NoReturn
          while true
          end
        end

        module App
          module Fails
            struct IOError
              def initialize
              end
            end

            impl Error for IOError
              def message : String
                "boom"
              end
            end

            def self.always : IOError
              IOError.new
            end

            def self.go : Int32
              always.or_panic
            end
          end
        end

        App::Fails.go
        CODE
    end
  end

  # iyi: `pub` — what a module exports (R-2), and what an import's names may reach
  # (R-2b). Only a `module app/greeter` compilation unit has a surface; a
  # Crystal module never wrote `pub`, so the import-name specs above are unaffected.
  describe "what a trait mismatch says" do
    # A trait is not a class, so "not Dog" is only half an answer: it says the
    # argument is wrong and not what would make it right. R-3 says exactly
    # where the `impl` may go, and the message names both places.
    it "names the impl to write, and the two modules it may live in" do
      assert_error <<-CODE, "Write `impl"
        module app/thing

        trait Speaker
          abstract def speak : String
        end

        pub struct Dog
        end

        def hear(s : Speaker) : String
          s.speak
        end

        hear(Dog.new)
        CODE
    end
  end

  describe "a return type that does not admit what is returned" do
    # The type reported is the one bound when the check fired, which can be
    # a partial union, so the members outside the declared type are named
    # on their own.
    it "names the members outside the declared type" do
      assert_error <<-CODE, "Nil is not in the declared type", filename: "x.iyi"
        def f(x : Bool) : Int32 | String
          x ? 1 : (x ? "a" : nil)
        end

        f(true)
        CODE
    end
  end

  describe "the naming rule beside Crystal's library" do
    # III.1.7a: `!` cannot end a name, so the pair Crystal spells `sort` and
    # `sort!` is spelled `sorted` and `sort_in_place`. Somebody arriving from
    # Crystal writes the plain verb, and "undefined method" is true and teaches
    # nothing — the suggestion machinery cannot reach it either, `sort` to
    # `sorted` being two edits.
    it "names the participle when the plain verb is missing" do
      assert_error <<-CRYSTAL, "'sorted' is what this library calls it"
        module app/thing

        struct Numbers
          def sorted : Int32
            1
          end
        end

        Numbers.new.sort
        CRYSTAL
    end

    # `a.sort!` is the other library's in-place sort; offered the copy
    # `sorted`, the call became `a.sorted` and left `a` unsorted.
    it "names the in-place form when the verb was written with `!`" do
      assert_error <<-CRYSTAL, "'sort_in_place' is what this library calls it", filename: "x.iyi"
        module app/thing

        struct Numbers
          def sorted : Int32
            1
          end

          def sort_in_place : Int32
            1
          end
        end

        Numbers.new.sort!
        CRYSTAL
    end

    # The participle is on the verb, which is the first word: `sort_by` is
    # `sorted_by`, `map_by` would be `mapped_by`. (`sort_by` itself is one
    # Levenshtein reaches; the doubled consonant here is what it does not.)
    it "inflects the first word of a compound name" do
      assert_error <<-CRYSTAL, "'mapped_by' is what this library calls it"
        module app/thing

        struct Numbers
          def mapped_by : Int32
            1
          end
        end

        Numbers.new.map_by
        CRYSTAL
    end

    it "stays quiet for a name nobody spelled that way" do
      assert_error <<-CRYSTAL, "undefined method 'frist'"
        module app/thing

        struct Numbers
          def first : Int32
            1
          end
        end

        Numbers.new.frist
        CRYSTAL
    end
  end

  describe "pub" do
    # R-2 is a rule of the language, so it is asked at the `pub def`. It used
    # to be asked only where the artifact is written, which meant
    # `pub def twice(x)` compiled all day and failed the first time somebody
    # packaged the module: a rule of the language reported as a packaging
    # error, at a build that need not be the author's.
    it "asks an exported def for its types where it is written" do
      assert_error <<-CODE, "`twice` is exported and does not say what `x` is"
        module app/thing

        pub def twice(x)
          x + x
        end
        CODE
    end

    it "asks an exported def what it returns" do
      assert_error <<-CODE, "`twice` is exported and does not say what it returns"
        module app/thing

        pub def twice(x : Int32)
          x + x
        end
        CODE
    end

    it "leaves an unexported def to infer, which is the point of the mark" do
      assert_no_errors <<-CODE
        module app/thing

        def twice(x)
          x + x
        end

        pub def four : Int32
          twice(2)
        end
        CODE
    end

    # `pub` is what another module may name, and two kinds of declaration
    # were missing from it. An `alias` is a name for a type - half of what
    # the `validator` shard's surface is - and an `annotation` is applied
    # by *consumers*: `annotation Checker` in a shard means a class in
    # somebody else's module writes `@[Check::Checker]`. Both were refused
    # by the parser ("can't apply `pub` to ..."), which left a migrated
    # tree unable to export either.
    it "exports an alias" do
      assert_no_errors <<-CODE
        module app/thing

        pub alias Money = Int32

        pub def owed : Money
          1
        end
        CODE
    end

    it "leaves an unexported alias to the module's own body" do
      assert_error <<-CODE, "does not export `Money`"
        module app/thing

        alias Money = Int32

        module Consumer
          import app/thing::{Money}
        end
        CODE
    end

    it "exports an annotation, which is what a consumer applies" do
      assert_no_errors <<-CODE
        module app/thing

        pub annotation Priced; end

        module Consumer
          import app/thing::{Priced}

          @[Priced]
          class Item
            def priced? : Bool
              {{ @type.annotation(Priced) ? true : false }}
            end
          end
        end
        CODE
    end

    it "leaves an unexported annotation to the module's own body" do
      assert_error <<-CODE, "does not export `Priced`"
        module app/thing

        annotation Priced; end

        module Consumer
          import app/thing::{Priced}
        end
        CODE
    end

    it "refuses an import of a name the module does not export" do
      assert_error <<-CODE, "App::Greeter does not export `internal`"
        module app/greeter

        pub def polite : Int32
          1
        end

        def internal : Int32
          2
        end

        module Consumer
          import app/greeter::{internal}
        end
        CODE
    end

    it "names every unexported name the directive asked for" do
      assert_error <<-CODE, "does not export `internal`, `Hidden`"
        module app/greeter

        def internal : Int32
          2
        end

        trait Hidden
          abstract def go : Int32
        end

        module Consumer
          import app/greeter::{internal, Hidden}
        end
        CODE
    end

    # The other mistake behind "does not export": a name the module does not
    # have at all. `import calc/add::{ad}` was told to add `pub` to a
    # declaration that does not exist; the typo gets the nearest exported name.
    it "tells a name the module lacks from one it did not mark pub" do
      error = assert_error <<-CODE, "App::Greeter has no `polit`: nothing by that name is declared in `app/greeter`, `pub` or not."
        module app/greeter

        pub def polite : Int32
          1
        end

        module Consumer
          import app/greeter::{polit}
        end
        CODE
      error.message.should_not(be_nil).should contain "Did you mean `polite`?"
    end

    # The third mistake behind "has no `X`": a name the module declares at
    # the *root*. `module std/set` with `class ::Set(T)` inside it is how
    # twenty-five modules under `src/std` are written, and `import` alone
    # brings the class — so the answer "nothing by that name is declared
    # in `std/set`, `pub` or not" was true of the module and wrong about
    # the program, where `Set` is right there beside `Array`.
    it "tells a name declared at the root from a name the module lacks" do
      error = assert_error <<-CODE, "`Bag` is declared at the root by `app/bags`, not as a name of it"
        module app/bags

        class ::Bag
          def size : Int32
            0
          end
        end

        module Consumer
          import app/bags::{Bag}
        end
        CODE
      error.message.should_not(be_nil).should contain "`import app/bags` is enough to write `Bag`"
    end

    it "allows an import naming exported names" do
      # `semantic` rather than `assert_type`: a `module app/greeter` header
      # scopes the whole rest of the source into the module, so the last
      # expression is inside it and the program's type is the module's, not the
      # call's. What is being asserted here is that nothing raises.
      semantic(<<-CODE)
        module app/greeter

        pub def polite : Int32
          1
        end

        pub trait Greet
          abstract def greet : Int32
        end

        module Consumer
          import app/greeter::{polite, Greet}

          def self.go : Int32
            polite
          end
        end

        Consumer.go
        CODE
    end

    # An `import app/greeter::*` reaching only the exported names cannot be
    # written here for the same reason: the header scopes the rest of the
    # source into the module, so any consumer declared after it is *inside*
    # the module and sees its names lexically — which is right, R-2 is about
    # what another module reaches. `samples/iyi/modules.iyi` is a separate
    # file and is where that half is exercised.

    # `Consumer` is inside app/greeter (see above), so the reason given is
    # the one for the module's own code; `bench/agent_loop.py` holds the
    # one another module is given.
    it "refuses a qualified call to a name the module does not export" do
      assert_error <<-CODE, "App::Greeter does not export 'helper', and a qualified name reaches only what a module exports, from inside it too: write `helper` here"
        module app/greeter

        pub def polite : Int32
          helper
        end

        def helper : Int32
          1
        end

        module Consumer
          def self.go : Int32
            App::Greeter.helper
          end
        end

        Consumer.go
        CODE
    end

    it "refuses a qualified reference to a type the module does not export" do
      assert_error <<-CODE, "does not export App::Greeter::Closed"
        module app/greeter

        struct Closed
          def initialize
          end
        end

        module Consumer
          def self.go : App::Greeter::Closed
            App::Greeter::Closed.new
          end
        end

        Consumer.go
        CODE
    end

    it "leaves the methods of an exported type alone" do
      # The carve-out that matters: only the unit's own body carries `pub`. A
      # `def` inside a `pub trait` belongs to the trait — `Enumerable#to_a`
      # writes no `pub` and has to stay callable on every implementer.
      semantic(<<-CODE)
        module std/enumerable

        pub trait Container
          type Elem

          abstract def first : Elem

          def again : Elem
            first
          end
        end

        pub struct Nums
          def initialize
          end
        end

        impl Container for Nums
          type Elem = Int32

          def first : Int32
            1
          end
        end

        Nums.new.again
        CODE
    end

    it "leaves a Crystal module's names alone" do
      # A Crystal module has no `pub` and so no surface to enforce. Were the
      # rule applied to it, every import of its names would reach nothing.
      assert_type(<<-CODE) { int32 }
        module App
          module Plain
            extend self

            def helper : Int32
              1
            end
          end

          module Consumer
            import app/plain::{helper}

            def self.go : Int32
              helper
            end
          end
        end

        App::Consumer.go
        CODE
    end
  end

  # iyi: `abstract def self.zero : self` — a trait requiring a class-level
  # method (SPEC.md II.6). Needed for an identity: `Enumerable#sum` has no
  # element to ask when the collection is empty.
  describe "class-level requirements" do
    it "lets a default method reach the requirement through an associated type" do
      assert_type(<<-CODE) { int32 }
        module App
          module Coll
            trait Num
              abstract def self.zero : self
              abstract def add(other : self) : self
            end

            impl Num for Int32
              def self.zero : self
                0
              end

              def add(other : self) : self
                self + other
              end
            end

            trait Container
              type Elem

              abstract def first : Elem

              def start : Elem where Elem : Num
                Elem.zero
              end
            end

            struct Nums
              def initialize
              end
            end

            impl Container for Nums
              type Elem = Int32

              def first : Int32
                1
              end
            end
          end
        end

        App::Coll::Nums.new.start
        CODE
    end

    it "reports a class-level requirement the impl does not satisfy" do
      # Named `self.zero`, because that is what has to be written to fix it.
      assert_error <<-CODE, "is missing a method required by the trait: self.zero"
        module App
          module Coll
            trait Num
              abstract def self.zero : self
              abstract def add(other : self) : self
            end

            struct Money
              def initialize
              end
            end

            impl Num for Money
              def add(other : self) : self
                Money.new
              end
            end
          end
        end
        CODE
    end

    it "reports instance and class requirements together" do
      assert_error <<-CODE, "is missing methods required by the trait: add, self.zero"
        module App
          module Coll
            trait Num
              abstract def self.zero : self
              abstract def add(other : self) : self
            end

            struct Money
            end

            impl Num for Money
            end
          end
        end
        CODE
    end

    it "still refuses an abstract class method outside a trait" do
      # A trait is the only type whose implementers have their class methods
      # checked; anywhere else the requirement would oblige nobody.
      assert_error <<-CODE, "can't define abstract def on metaclass"
        abstract class Base
          abstract def self.make : self
        end
        CODE
    end
  end

  # iyi: `impl Into(String) for User` — a trait with parameters (SPEC.md II.6).
  # Parameters are the form to reach for where several impls for one type are
  # the point; associated types are the form for a single answer per type.
  describe "parameterised traits" do
    it "implements a trait at a type argument" do
      assert_type(<<-CODE) { string }
        module App
          module Conv
            trait Into(T)
              abstract def into : T
            end

            struct User
              def initialize
              end
            end

            impl Into(String) for User
              def into : String
                "u"
              end
            end
          end
        end

        App::Conv::User.new.into
        CODE
    end

    it "checks the impl's signature against the type argument" do
      # The argument is not decoration: `Into(String)` instantiates the trait,
      # so the requirement being satisfied is `into : String`.
      assert_error <<-CODE, "must return String"
        module App
          module Conv
            trait Into(T)
              abstract def into : T
            end

            struct User
              def initialize
              end
            end

            impl Into(String) for User
              def into : Int32
                1
              end
            end
          end
        end

        App::Conv::User.new.into
        CODE
    end

    it "reports a missing type argument at the impl" do
      assert_error <<-CODE, "type arguments must be specified when implementing App::Conv::Into(T), one for each of T"
        module App
          module Conv
            trait Into(T)
              abstract def into : T
            end

            struct User
            end

            impl Into for User
              def into : String
                "u"
              end
            end
          end
        end
        CODE
    end

    # iyi: II.7 × II.6. A generic impl answering an associated type with its own
    # parameter. Both halves were built long before they were ever written
    # together, and the meeting failed on `undefined constant T`.
    it "answers an associated type with the impl's own type parameter" do
      assert_type(<<-CODE, filename: "x.iyi") { int32 }
        module App
          module Coll
            trait Holder
              type Elem
              abstract def get : Elem
            end

            struct Box(T)
              @value : T

              def initialize(@value : T)
              end
            end

            impl Holder for Box(T) forall T
              type Elem = T

              def get : T
                @value
              end
            end

            def self.go : Int32
              Box(Int32).new(1).get
            end
          end
        end

        App::Coll.go
        CODE
    end

    it "keeps the trait's own name resolvable from the impl's module" do
      # The fix must not reach for the target's scope: `Cmp` lives where the
      # impl was written, and `Int32` has never heard of it.
      assert_type(<<-CODE, filename: "x.iyi") { int32 }
        module App
          module Traits
            trait Sized
              abstract def measure : Int32
            end

            impl Sized for Int32
              def measure : Int32
                1
              end
            end

            def self.go : Int32
              1.measure
            end
          end
        end

        App::Traits.go
        CODE
    end

    it "reports type arguments given to a trait that has no parameters" do
      assert_error <<-CODE, "can't implement App::Conv::Plain with type arguments, it's not a generic trait"
        module App
          module Conv
            trait Plain
              abstract def go : Int32
            end

            struct User
            end

            impl Plain(String) for User
              def go : Int32
                1
              end
            end
          end
        end
        CODE
    end

    it "reports the wrong number of type arguments" do
      assert_error <<-CODE, "wrong number of type arguments for App::Conv::Into(T) (given 2, expected 1)"
        module App
          module Conv
            trait Into(T)
              abstract def into : T
            end

            struct User
            end

            impl Into(String, Int32) for User
              def into : String
                "u"
              end
            end
          end
        end
        CODE
    end
  end

  # SPEC.md III.4.9: what qualifies for the typed group is a parameter used
  # as the receiver of direct spawns and nowhere else, and a block of the
  # same parameter name is a scope of its own. A task opening `group do
  # |g|` inside `group do |g|` made the outer group answer its last
  # handle, `IyiTask(Int32)` where `{1, 2}` was written, and `end!` on it
  # was refused.
  describe "typed group" do
    it "types a group whose task opens a group of the same parameter name" do
      typed = Program.new.normalize(parse(<<-CODE, filename: "x.iyi")).to_s
        group do |g|
          a = g.spawn { 1 }
          b = g.spawn do
            group do |g|
              g.spawn { 5 }
            end
            [1].each { |g| g }
            2
          end
        end
        CODE
      typed.should contain("g.first_failure")
    end
  end

  # SPEC.md III.4.4: `Share`, gating the block `IyiThread.start` runs on
  # another thread (III.4.11). The stub stands in for the prelude's thread:
  # the compiler knows the call by its owner's name and the block's shape.
  describe "Share" do
    stub = <<-STUB
      class IyiThread
        def self.start(&block : -> Nil) : Nil
          keep = block
          nil
        end
      end

      STUB

    # A snippet whose stand-in for the prelude (a `@[Primitive]` call, a
    # `Pointer` field, a type marked `@[Share]`) sits in `x.iyi` is marked
    # as the prelude's files are (SPEC.md III.13); without the mark it is
    # refused for that before the Share check is reached.
    unsafe = %(@[Unsafe("stands in for the prelude's raw code the Share check trusts")]\n)

    it "lets a block capture integers, strings and immutable structs" do
      assert_type(stub + <<-CODE, filename: "x.iyi") { nil_type }
        struct Point
          def initialize(@x : Int32, @y : Int32)
          end

          def x : Int32
            @x
          end
        end

        n = 3
        name = "seven"
        point = Point.new(1, 2)
        IyiThread.start do
          n
          point.x
          name
          nil
        end
        CODE
    end

    it "refuses a constant the block names whose type is not shareable" do
      assert_error(stub + <<-CODE, "names the constant `TALLY : Tally`, which is not Share: Tally's field @total is assigned in `bump` (SPEC.md III.4.5)", filename: "x.iyi")
        class Tally
          def initialize
            @total = 0
          end

          def bump : Nil
            @total = 1
          end
        end

        LIMIT = 3
        TALLY = Tally.new
        IyiThread.start do
          LIMIT
          TALLY.bump
          nil
        end
        CODE
    end

    it "refuses a class variable the block names that a method writes after its initializer" do
      assert_error(stub + <<-CODE, "names the class variable `@@total`, which is written after its initializer (in `bump`), so every thread that reaches it shares one mutable cell: a data race (SPEC.md III.4.5)", filename: "x.iyi")
        class Tally
          @@total = 0
          @@limit = 3

          def self.bump : Nil
            @@total = 1
          end

          def self.run : Nil
            IyiThread.start do
              @@limit
              @@total
              nil
            end
          end
        end

        Tally.bump
        Tally.run
        CODE
    end

    it "refuses a captured value whose type has a setter" do
      assert_error(stub + <<-CODE, "the block IyiThread.start runs on another thread captures `counter : Counter`, which is not Share: Counter's field @count is given a setter `count=` (SPEC.md III.4.4)", filename: "x.iyi")
        class Counter
          def initialize
            @count = 0
          end

          def count=(value : Int32)
            @count = value
          end
        end

        counter = Counter.new
        IyiThread.start do
          counter.count = 1
          nil
        end
        CODE
    end

    it "refuses a captured value whose type assigns a field outside initialize" do
      assert_error(stub + <<-CODE, "which is not Share: Tally's field @total is assigned in `bump` (SPEC.md III.4.4)", filename: "x.iyi")
        class Tally
          def initialize
            @total = 0
          end

          def bump : Nil
            @total = 1
          end

          def total : Int32
            @total
          end
        end

        tally = Tally.new
        IyiThread.start do
          tally.total
          nil
        end
        CODE
    end

    it "refuses a captured value whose field a method takes the address of" do
      assert_error(unsafe + stub + <<-CODE, "captures `counter : Counter`, which is not Share: Counter's field @n is given out by `pointerof` in `slot` (SPEC.md III.4.4)", filename: "x.iyi")
        class Counter
          def initialize(@n : Int32)
          end

          def slot : Pointer(Int32)
            pointerof(@n)
          end
        end

        counter = Counter.new(0)
        IyiThread.start do
          counter.slot
          nil
        end
        CODE
    end

    it "refuses a captured value through a field that is not shareable" do
      assert_error(unsafe + stub + <<-CODE, "captures `bag : Bag`, which is not Share: Bag's field @items : Pointer(Int32) is not shareable: Pointer(Int32) is raw memory", filename: "x.iyi")
        class Bag
          def initialize(@items : Pointer(Int32))
          end

          def items : Pointer(Int32)
            @items
          end
        end

        memory = uninitialized Pointer(Int32)
        bag = Bag.new(memory)
        IyiThread.start do
          bag.items
          nil
        end
        CODE
    end

    it "refuses a captured value through a field two levels down" do
      assert_error(unsafe + stub + <<-CODE, "captures `shelf : Shelf`, which is not Share: Shelf's field @bag : Bag is not shareable: Bag's field @items : Pointer(Int32) is not shareable", filename: "x.iyi")
        class Bag
          def initialize(@items : Pointer(Int32))
          end
        end

        class Shelf
          def initialize(@bag : Bag)
          end

          def bag : Bag
            @bag
          end
        end

        memory = uninitialized Pointer(Int32)
        shelf = Shelf.new(Bag.new(memory))
        IyiThread.start do
          shelf.bag
          nil
        end
        CODE
    end

    # `@[Share(owns: true)]`: the synchronised type that owns its contents
    # (`Mutex(T)`), Share whatever it holds, because only the blocks its
    # methods run reach the value, and those blocks are checked instead.
    owning = <<-OWNING
      struct Proc
        @[Primitive(:proc_call)]
        @[Raises]
        def call(*args : *T) : R
        end
      end

      class Bag
        def initialize
          @n = 0
        end

        def add(k : Int32) : Nil
          @n = k
        end

        def n : Int32
          @n
        end
      end

      @[Share(owns: true)]
      class Guard(T)
        @value : T

        def self.new(&block : -> U) : Guard(U) forall U
          Guard(U).build(block.call)
        end

        protected def self.build(value : T) : Guard(T)
          new(value)
        end

        private def initialize(@value : T)
        end

        def lock(&block : T -> _) : Nil
          block.call(@value)
          nil
        end

        def get(&block : T -> R) : R forall R
          block.call(@value)
        end
      end

      OWNING

    it "lets a thread capture an owning type of a value that is not Share" do
      assert_type(unsafe + stub + owning + <<-CODE, filename: "x.iyi") { int32 }
        guard = Guard.new { Bag.new }
        step = 2
        IyiThread.start do
          guard.lock { |bag| bag.add(step) }
          nil
        end
        guard.get { |bag| bag.n }
        CODE
    end

    it "refuses a block behind the lock that captures a value that is not Share" do
      assert_error(unsafe + stub + owning + <<-CODE, "the block Guard#lock runs behind the Guard's lock captures `other : Bag`, which is not Share: Bag's field @n is assigned in `add`; whatever the block can reach, the value behind the lock can reach", filename: "x.iyi")
        guard = Guard.new { Bag.new }
        other = Bag.new
        guard.lock { |bag| other.add(bag.n) }
        CODE
    end

    it "refuses an answer that is not Share leaving the lock" do
      assert_error(unsafe + stub + owning + <<-CODE, "Guard#get answers `Bag`, which is not Share: Bag's field @n is assigned in `add`; what a block behind the Guard's lock answers leaves the lock", filename: "x.iyi")
        guard = Guard.new { Bag.new }
        guard.get { |bag| bag }
        CODE
    end

    it "refuses a constructor's block that hands in a value something else holds" do
      assert_error(unsafe + stub + owning + <<-CODE, "the block Guard.new makes the Guard's value in captures `other : Bag`, which is not Share", filename: "x.iyi")
        other = Bag.new
        Guard.new { other }
        CODE
    end

    it "refuses a constant that is not Share named behind the lock" do
      assert_error(unsafe + stub + owning + <<-CODE, "the block Guard#lock runs behind the Guard's lock names the constant `KEPT : Bag`, which is not Share", filename: "x.iyi")
        KEPT = Bag.new
        guard = Guard.new { 1 }
        guard.lock { |n| KEPT.add(n) }
        CODE
    end

    it "refuses a Share argument it does not know" do
      assert_error(<<-CODE, "unknown Share named argument, valid arguments are: 'owns', 'lends'", filename: "x.iyi")
        @[Share(own: true)]
        class Box
        end
        CODE
    end

    # heap22 (SPEC.md III.4.19): `lends:` promises the lend protocol, which
    # only an owning type has a graph to keep.
    it "refuses lends: on a type that owns nothing" do
      assert_error(unsafe + <<-CODE, "Share's 'lends: true' promises the lend protocol for the graph an owning type hands its units, and `Box` owns nothing", filename: "x.iyi")
        @[Share(lends: true)]
        class Box
        end
        CODE
    end

    it "takes lends: beside owns:" do
      result = semantic(unsafe + <<-CODE, filename: "x.iyi")
        @[Share(owns: true, lends: true)]
        class Pool
        end
        CODE
      pool = result.program.types["Pool"]
      pool.iyi_share_owns?.should be_true
      pool.iyi_share_lends?.should be_true
    end

    it "refuses lends: that is not true or false" do
      assert_error(unsafe + <<-CODE, "Share's 'lends' is true or false", filename: "x.iyi")
        @[Share(owns: true, lends: 1)]
        class Pool
        end
        CODE
    end

    # heap22 contract §6: `pinned:` is the compiler's to pass; a module
    # that passes it itself is unsafe code. Std's own types are stubbed
    # under their std module's name (`Std::Unit::Unit`), the name
    # `CleanupTransformer.pinnable_call` matches.
    it "refuses a pinned: written on Unit.new outside an unsafe module" do
      assert_error(<<-CODE, "`pinned:` on `Unit.new` runs the block's unit in the shared heap, which the compiler decides", filename: "x.iyi")
        module Std::Unit
          class Unit
            def self.new(*, pinned : Bool = false, &block : -> Int32) : Int32
              1
            end
          end
        end

        Std::Unit::Unit.new(pinned: true) { 1 }
        CODE
    end

    it "takes a pinned: written on SharedProc.of in an unsafe module" do
      assert_type(unsafe + <<-CODE, filename: "x.iyi") { int32 }
        module Std::SharedProc
          struct SharedProc
            def self.of(*, pinned : Bool = false, &block : -> Int32) : Int32
              1
            end
          end
        end

        Std::SharedProc::SharedProc.of(pinned: true) { 1 }
        CODE
    end

    it "trusts a type marked @[Share] whatever its fields do" do
      assert_type(unsafe + stub + <<-CODE, filename: "x.iyi") { nil_type }
        @[Share]
        class Box
          def initialize
            @value = 0
          end

          def value=(value : Int32)
            @value = value
          end
        end

        box = Box.new
        IyiThread.start do
          box.value = 1
          nil
        end
        CODE
    end

    it "trusts a generic marked @[Share] only when its arguments are" do
      assert_error(unsafe + stub + <<-CODE, "captures `cell : Cell(Pointer(Int32))`, which is not Share: Cell(Pointer(Int32))'s T is Pointer(Int32): Pointer(Int32) is raw memory", filename: "x.iyi")
        @[Share]
        class Cell(T)
          def initialize(@value : T)
          end

          def value : T
            @value
          end

          def value=(value : T)
            @value = value
          end
        end

        memory = uninitialized Pointer(Int32)
        cell = Cell.new(memory)
        IyiThread.start do
          cell.value
          nil
        end
        CODE
    end

    it "refuses a captured self whose type is not shareable" do
      assert_error(stub + <<-CODE, "captures `self : Worker`, which is not Share: Worker's field @done is assigned in `finish` (SPEC.md III.4.4)", filename: "x.iyi")
        class Worker
          def initialize
            @done = false
          end

          def finish : Nil
            @done = true
          end

          def go : Nil
            IyiThread.start do
              @done
              nil
            end
          end
        end

        Worker.new.go
        CODE
    end

    it "refuses a self reached by a receiverless call whose type is not shareable" do
      assert_error(stub + <<-CODE, "captures `self : Worker`, which is not Share: Worker's field @done is assigned in `finish` (SPEC.md III.4.4)", filename: "x.iyi")
        class Worker
          def initialize
            @done = false
          end

          def finish : Nil
            @done = true
          end

          def go : Nil
            IyiThread.start do
              finish
              nil
            end
          end
        end

        Worker.new.go
        CODE
    end

    # A block a method keeps runs whenever the method's caller calls it,
    # so a captured local it assigns is assigned after the start wherever
    # the block is written: `keep { v = 2 }` compiled on either side of
    # the start, and a thread reading the `Int64 | Float64` it captured
    # while its starter called the kept block counted 28415 torn reads.
    it "refuses a captured local a stored block assigns, on either side of the start" do
      kept = <<-KEPT
        def keep(&block : -> Nil) : Proc(Nil)
          block
        end

        v = 1

        KEPT
      assert_error(stub + kept + <<-CODE, "`v` is assigned here, in a block or a proc that may run after the thread has started", filename: "x.iyi")
        flip = keep do
          v = 2
          nil
        end
        IyiThread.start do
          v
          nil
        end
        CODE
      assert_error(stub + kept + <<-CODE, "`v` is assigned here, in a block or a proc that may run after the thread has started", filename: "x.iyi")
        IyiThread.start do
          v
          nil
        end
        flip = keep do
          v = 2
          nil
        end
        CODE
    end

    # SPEC.md III.4.13: a parallel task's block may run on another core,
    # and is held to what a thread's block is. The stub stands in for the
    # prelude's group, known by its owner's name as the thread is.
    describe "the block spawn(unit: :new) runs" do
      group_stub = <<-STUB
        class IyiGroup
          def spawn(*, unit : Symbol, &block : -> T) : Nil forall T
            keep = block
            nil
          end
        end

        G = IyiGroup.new

        STUB

      it "lets it capture integers, strings and a value whose fields nothing assigns" do
        assert_type(group_stub + <<-CODE, filename: "x.iyi") { nil_type }
          class Totals
            def initialize(@limit : Int32)
            end

            def limit : Int32
              @limit
            end
          end

          n = 3
          name = "seven"
          totals = Totals.new(4)
          g = G
          g.spawn(unit: :new) do
            totals.limit
            n
            name
          end
          CODE
      end

      it "refuses a captured value that is not shareable, by name" do
        assert_error(group_stub + <<-CODE, "the block spawn(unit: :new) runs in a unit of its own, on another thread captures `counter : Counter`, which is not Share: Counter's field @count is given a setter `count=` (SPEC.md III.4.4)", filename: "x.iyi")
          class Counter
            def initialize
              @count = 0
            end

            def count=(value : Int32)
              @count = value
            end
          end

          counter = Counter.new
          g = G
          g.spawn(unit: :new) do
            counter.count = 1
            nil
          end
          CODE
      end

      it "refuses a captured local assigned after the spawn" do
        assert_error(group_stub + <<-CODE, "`count` is assigned here, after the task was spawned, and the block spawn(unit: :new) runs in a unit of its own, on another thread", filename: "x.iyi")
          count = 1
          g = G
          g.spawn(unit: :new) { count }
          count = 2
          CODE
      end

      it "refuses a local of a loop that spawns again" do
        assert_error(group_stub + <<-CODE, "in a loop or a block that spawns the task again", filename: "x.iyi")
          g = G
          going = true
          while going
            seed = 10
            g.spawn(unit: :new) { seed }
            going = false
          end
          CODE
      end

      it "refuses a constant the block names whose type is not shareable" do
        assert_error(group_stub + <<-CODE, "the block spawn(unit: :new) runs in a unit of its own, on another thread names the constant `TALLY : Tally`, which is not Share: Tally's field @total is assigned in `bump` (SPEC.md III.4.5)", filename: "x.iyi")
          class Tally
            def initialize
              @total = 0
            end

            def bump : Nil
              @total = 1
            end
          end

          TALLY = Tally.new
          g = G
          g.spawn(unit: :new) do
            TALLY.bump
            nil
          end
          CODE
      end
    end

    # SPEC.md III.4.16, III.4.18: one verb. A placement names a unit -
    # `unit: :same`, `unit: :new` as written, or `in: u` for a `Unit` - and
    # the two verbs and two placements it replaced are compile errors naming
    # the new spelling.
    describe "the one spawn verb" do
      verb_stub = unsafe + <<-STUB
        struct Proc
          @[Primitive(:proc_call)]
          @[Raises]
          def call(*args : *T) : R
          end
        end

        class Task(T)
        end

        class IyiGroup
          class Unit(T)
            @value : T

            protected def initialize(@value : T)
            end

            protected def iyi_value : T
              @value
            end
          end

          def spawn(&block : -> T) : Nil forall T
            keep = block
            nil
          end

          def spawn(*, unit : Symbol, &block : -> T) : Nil forall T
            keep = block
            nil
          end

          def spawn(*, in owner : Unit(S), &block : S -> T) : Task(T) forall S, T
            keep = block
            Task(T).new
          end

          def spawn(*, in owner : Unit(S), unit : Symbol, &block : S -> T) : Task(T) forall S, T
            keep = block
            Task(T).new
          end
        end

        @[Share(owns: true)]
        class Unit(T) < IyiGroup::Unit(T)
          def self.new(&block : -> U) : Unit(U) forall U
            Unit(U).build(block.call)
          end

          protected def self.build(value : T) : Unit(T)
            new(value)
          end
        end

        class Log
          def initialize
            @n = 0
          end

          def n=(value : Int32)
            @n = value
          end

          def n : Int32
            @n
          end
        end

        G = IyiGroup.new

        STUB

      it "takes each placement as written" do
        assert_type(verb_stub + <<-CODE, filename: "x.iyi") { nil_type }
          log = Log.new
          G.spawn { log.n = 1; 0 }
          G.spawn(unit: :same) { log.n = 2; 0 }
          G.spawn(unit: :new) { 3 }
          CODE
      end

      it "refuses spawn_parallel, naming the new spelling" do
        assert_error(verb_stub + <<-CODE, "`spawn_parallel` is gone: one verb starts a task now. Write `g.spawn(unit: :new) { }`", filename: "x.iyi")
          G.spawn_parallel { 1 }
          CODE
      end

      it "refuses spawn_serial, naming the new spelling" do
        assert_error(verb_stub + <<-CODE, "`spawn_serial` is gone: one verb starts a task now. Write `g.spawn(unit: :same) { }`", filename: "x.iyi")
          G.spawn_serial do
            1
          end
          CODE
      end

      it "refuses serial: true, naming unit: :same" do
        assert_error(verb_stub + <<-CODE, "`serial:` is gone: a spawn names its unit now. Write `g.spawn(unit: :same) { }`", filename: "x.iyi")
          G.spawn(serial: true) { 1 }
          CODE
      end

      it "refuses parallel: true, naming unit: :new" do
        assert_error(verb_stub + <<-CODE, "`parallel:` is gone: a spawn names its unit now. Write `g.spawn(unit: :new) { }`", filename: "x.iyi")
          G.spawn(parallel: true) { 1 }
          CODE
      end

      it "refuses a symbol that names no unit" do
        assert_error(verb_stub + <<-CODE, "`unit: :other` names no unit: `unit: :same` keeps the task in its spawner's unit, and `unit: :new` runs it in a unit of its own", filename: "x.iyi")
          G.spawn(unit: :other) { 1 }
          CODE
      end

      it "refuses a placement the compiler cannot read" do
        assert_error(verb_stub + <<-CODE, "`unit:` takes `:same` or `:new` as written: where a task runs is settled when the program compiles, and `ordered` is known only when it runs", filename: "x.iyi")
          def ordered : Symbol
            :same
          end

          G.spawn(unit: ordered) { 1 }
          CODE
      end

      it "refuses unit: :new without threads" do
        assert_error(verb_stub + <<-CODE, "`unit: :new` needs threads, and a build under -Dgc_none or -Dgc_boehm has none", filename: "x.iyi", flags: "gc_none")
          G.spawn(unit: :new) { 1 }
          CODE
      end

      it "refuses two placements at once" do
        assert_error(verb_stub + <<-CODE, "a spawn is placed one way", filename: "x.iyi")
          counts = Unit.new { Log.new }
          G.spawn(in: counts, unit: :same) { |c| c.n }
          CODE
      end

      it "refuses a capture that is not Share under unit: :new, as spawn_parallel did" do
        assert_error(verb_stub + <<-CODE, "the block spawn(unit: :new) runs in a unit of its own, on another thread captures `log : Log`, which is not Share", filename: "x.iyi")
          log = Log.new
          G.spawn(unit: :new) { log.n = 1; 0 }
          CODE
      end

      it "runs a Unit's task on its value, with Share captures and a Share answer" do
        assert_type(verb_stub + <<-CODE, filename: "x.iyi") { generic_class("Task", int32) }
          counts = Unit.new { Log.new }
          step = 2
          G.spawn(in: counts) { |c| c.n = step; 0 }
          G.spawn(in: counts) { |c| c.n }
          CODE
      end

      it "refuses a Unit's block a capture that is not Share" do
        assert_error(verb_stub + <<-CODE, "the block spawn(in: counts) runs in another unit captures `log : Log`, which is not Share", filename: "x.iyi")
          counts = Unit.new { Log.new }
          log = Log.new
          G.spawn(in: counts) { |c| log.n = c.n; 0 }
          CODE
      end

      it "refuses a Unit's task an answer that is not Share" do
        assert_error(verb_stub + <<-CODE, "spawn(in: counts) answers `Log`, which is not Share", filename: "x.iyi")
          counts = Unit.new { Log.new }
          G.spawn(in: counts) { |c| c }
          CODE
      end

      it "refuses Unit.new's block a capture that is not Share" do
        assert_error(verb_stub + <<-CODE, "the block Unit.new makes the Unit's value in captures `log : Log`, which is not Share", filename: "x.iyi")
          log = Log.new
          Unit.new { log }
          CODE
      end

      it "lets a thread capture a Unit of a value that is not Share" do
        assert_type(verb_stub + <<-CODE, filename: "x.iyi") { nil_type }
          counts = Unit.new { Log.new }
          G.spawn(unit: :new) do
            G.spawn(in: counts) { |c| c.n }
            nil
          end
          CODE
      end
    end

    # SPEC.md III.4.13: `@[Share]` on a def says the block it keeps may run
    # on other threads, several at once (std/http's `Server.serve`).
    describe "the block a @[Share] def keeps" do
      group_stub = <<-STUB
        class IyiGroup
          def spawn(*, unit : Symbol, &block : -> T) : Nil forall T
            keep = block
            nil
          end
        end

        G = IyiGroup.new

        class Counter
          def initialize
            @count = 0
          end

          def count=(value : Int32)
            @count = value
          end
        end

        @[Share]
        def everywhere(&work : -> Int32) : Nil
          G.spawn(unit: :new) do
            kept = work
            1
          end
          G.spawn(unit: :new, &work)
          nil
        end

        STUB

      it "checks every block given to it, and lets the def capture and pass on that block" do
        assert_type(group_stub + <<-CODE, filename: "x.iyi") { nil_type }
          n = 3
          everywhere { n }
          CODE
      end

      it "refuses a captured value that is not shareable, naming the def" do
        assert_error(group_stub + <<-CODE, "everywhere keeps, which may run on other threads captures `counter : Counter`, which is not Share", filename: "x.iyi")
          counter = Counter.new
          everywhere do
            counter.count = 1
            1
          end
          CODE
      end

      it "refuses a captured local assigned after the block was given" do
        assert_error(group_stub + <<-CODE, "`count` is assigned here, after the block was given", filename: "x.iyi")
          count = 1
          everywhere { count }
          count = 2
          CODE
      end

      it "refuses Share on a def that keeps no block" do
        assert_error(<<-CODE, "Share on a def says the block it keeps may run on other threads, and `plain` keeps no block", filename: "x.iyi")
          @[Share]
          def plain(x : Int32) : Int32
            x
          end
          CODE
      end

      it "refuses a proc passed on as the block of a parallel task" do
        assert_error(group_stub + <<-CODE, "the block spawn(unit: :new) runs in a unit of its own, on another thread is given a proc, `&q`", filename: "x.iyi")
          counter = Counter.new
          q = ->do
            counter.count = 1
            1
          end
          G.spawn(unit: :new, &q)
          CODE
      end

      it "takes the def's block on trust only while the def leaves it as given" do
        assert_error(group_stub + <<-CODE, "the block spawn(unit: :new) runs in a unit of its own, on another thread is given a proc, `&work`", filename: "x.iyi")
          @[Share]
          def swapped(&work : -> Int32) : Nil
            work = ->{ 1 }
            G.spawn(unit: :new, &work)
            nil
          end

          swapped { 1 }
          CODE
      end

      # std/http's `Server.serve(..., workers: 1)`: `serial: workers` names
      # the parameter whose literal 1 keeps a call on one thread, and
      # `crossing:` the arguments handed to other threads.
      serial_stub = group_stub + <<-STUB
        @[Share(serial: workers, crossing: {config: "Pass a frozen one"})]
        def serve(config : C = nil, workers : Int32 = 4, &work : -> Int32) : Nil forall C
          G.spawn(unit: :new) do
            kept = work
            1
          end
          nil
        end

        STUB

      it "refuses a captured value that is not shareable, naming the lock and workers: 1" do
        assert_error(serial_stub + <<-CODE, "the block serve keeps, which may run on other threads captures `counter : Counter`, which is not Share: Counter's field @count is given a setter `count=`. Put it behind a lock, a `Mutex(Counter)` (std/mutex), or pass `workers: 1` so the block runs on one thread (SPEC.md III.4.4)", filename: "x.iyi")
          counter = Counter.new
          serve(workers: 8) do
            counter.count = 1
            1
          end
          CODE
      end

      it "takes anything under the literal 1" do
        assert_type(serial_stub + <<-CODE, filename: "x.iyi") { nil_type }
          counter = Counter.new
          count = 1
          serve(counter, workers: 1) do
            counter.count = 1
            count = 2
            1
          end
          CODE
      end

      it "checks a count in a variable, whatever it holds" do
        assert_error(serial_stub + <<-CODE, "captures `counter : Counter`, which is not Share", filename: "x.iyi")
          counter = Counter.new
          one = 1
          serve(workers: one) do
            counter.count = 1
            1
          end
          CODE
      end

      it "refuses a crossing argument that is not shareable, where it is passed" do
        assert_error(serial_stub + <<-CODE, "serve hands `config : Counter` to other threads, several at once, and it is not Share: Counter's field @count is given a setter `count=`. Pass a frozen one, or pass `workers: 1` so it stays on one thread (SPEC.md III.4.4)", filename: "x.iyi")
          serve(Counter.new) { 1 }
          CODE
      end

      it "refuses a serial name that is no parameter" do
        assert_error(<<-CODE, "Share's 'serial' names a parameter of `run`", filename: "x.iyi")
          @[Share(serial: threads)]
          def run(workers : Int32 = 1, &work : -> Int32) : Nil
            nil
          end
          CODE
      end

      it "refuses a named argument a def's Share does not know" do
        assert_error(<<-CODE, "unknown Share named argument on a def, valid arguments are: 'serial', 'crossing', 'elements'", filename: "x.iyi")
          @[Share(owns: true)]
          def run(&work : -> Int32) : Nil
            nil
          end
          CODE
      end

      # std/parallel's `map_parallel`: `elements:` says the values the def
      # hands its block are read on several threads at once, so the
      # block's parameters must be Share as well as what it captures.
      elements_stub = group_stub + <<-STUB
        @[Share(elements: "Make them Share, or use `each`, which stays on one thread")]
        def each_parallel(item : T, &work : T -> Int32) : Nil forall T
          G.spawn(unit: :new) do
            kept = work
            1
          end
          nil
        end

        STUB

      it "refuses an element the def hands its block that is not shareable, at the call" do
        assert_error(elements_stub + <<-CODE, "each_parallel hands its block `Counter` on other threads, several at once, and it is not Share: Counter's field @count is given a setter `count=`. Make them Share, or use `each`, which stays on one thread (SPEC.md III.4.4)", filename: "x.iyi")
          each_parallel(Counter.new) { |counter| 1 }
          CODE
      end

      it "takes shareable elements, and still checks what the block captures, naming the twin" do
        assert_type(elements_stub + <<-CODE, filename: "x.iyi") { nil_type }
          each_parallel("seven") { |name| 7 }
          CODE
        assert_error(elements_stub + <<-CODE, "the block each_parallel keeps, which may run on other threads captures `counter : Counter`, which is not Share: Counter's field @count is given a setter `count=`. Put it behind a lock, a `Mutex(Counter)` (std/mutex), or use `each`, which stays on one thread (SPEC.md III.4.4)", filename: "x.iyi")
          counter = Counter.new
          each_parallel(1) { |n| counter.count = n; n }
          CODE
      end

      it "refuses elements on a def that keeps no block" do
        assert_error(<<-CODE, "Share's 'elements' says the values `run` hands its block are read on other threads", filename: "x.iyi")
          @[Share(elements: "Make them Share")]
          def run(item : Int32) : Nil
            nil
          end
          CODE
      end

      # std/http's `Server.serve(listener, handler)`: a value crossing to
      # the workers, which the def's own parallel block takes on trust.
      value_stub = group_stub + <<-STUB
        @[Share(serial: workers, crossing: {handler: "Make it Share"})]
        def serve_value(handler : H, workers : Int32 = 4) : Nil forall H
          G.spawn(unit: :new) do
            kept = handler
            1
          end
          nil
        end

        STUB

      it "refuses a handler value that is not shareable, at the argument" do
        assert_error(value_stub + <<-CODE, "serve_value hands `handler : Counter` to other threads, several at once, and it is not Share: Counter's field @count is given a setter `count=`. Make it Share, or pass `workers: 1` so it stays on one thread (SPEC.md III.4.4)", filename: "x.iyi")
          serve_value(Counter.new)
          CODE
      end

      it "takes a handler value that is not shareable under the literal 1, its block trusting the parameter" do
        assert_type(value_stub + <<-CODE, filename: "x.iyi") { nil_type }
          serve_value(Counter.new, workers: 1)
          CODE
      end

      it "trusts a crossing parameter only while the def leaves it as given" do
        assert_error(group_stub + <<-CODE, "captures `handler : Counter`, which is not Share", filename: "x.iyi")
          @[Share(serial: workers, crossing: {handler: "Make it Share"})]
          def swapped_value(handler : H, workers : Int32 = 4) : Nil forall H
            handler = Counter.new
            G.spawn(unit: :new) do
              kept = handler
              1
            end
            nil
          end

          swapped_value(Counter.new, workers: 1)
          CODE
      end

      # iyi-web's `get "/boom" do raise ... end`: a route block that only
      # raises makes the handler's block `Proc(Context, NoReturn)`, and the
      # router's `@[Share(serial: workers)]` def passes what it answers to a
      # generic def inside the block it hands `SharedProc.of`. A call given
      # a NoReturn argument is never typed, so that block's proc was left
      # without a type, and code generation stopped on it with a cast from
      # Nil.
      it "compiles a kept block whose body passes a NoReturn block result to a def" do
        codegen(<<-CODE, filename: "x.iyi")
          struct Kept(A, R)
            def initialize(@proc : Proc(A, R))
            end

            @[Share]
            def self.of(&block : A -> R) : Kept(A, R)
              new(block)
            end

            def call(argument : A) : R
              @proc.call(argument)
            end
          end

          def fire : NoReturn
            while true
            end
          end

          def wrap(r : R) : String forall R
            "wrapped"
          end

          @[Share(serial: workers)]
          def reg(*, workers : Int32? = nil, &block : Int32 -> B) : Nil forall B
            kept = Kept(Int32, String).of { |x| wrap(block.call(x)) }
            kept.call(1)
            nil
          end

          reg { |x| fire }
          CODE
      end

      # The same block with a line before that call, with the NoReturn
      # value assigned first, or with the call in both branches of an `if`:
      # the cleanup cuts a list of expressions at its NoReturn one and
      # leaves the list, and the `if`, untyped, so the proc still had no
      # type to take from its body, and code generation stopped on the same
      # cast from Nil.
      it "compiles a kept block whose body is cut at a NoReturn value" do
        codegen(<<-CODE, filename: "x.iyi")
          struct Kept(A, R)
            def initialize(@proc : Proc(A, R))
            end

            @[Share]
            def self.of(&block : A -> R) : Kept(A, R)
              new(block)
            end

            def call(argument : A) : R
              @proc.call(argument)
            end
          end

          def fire : NoReturn
            while true
            end
          end

          def wrap(r : R) : String forall R
            "wrapped"
          end

          first = Kept(Int32, String).of do |x|
            wrap(x)
            wrap(fire)
          end
          first.call(1)
          second = Kept(Int32, String).of do |x|
            v = fire
            wrap(v)
          end
          second.call(1)
          third = Kept(Int32, String).of do |x|
            if x > 0
              wrap(fire)
            else
              wrap(fire)
            end
          end
          third.call(1)
          CODE
      end
    end

    # #148: a parallel block that reaches a constant through the defs it
    # calls is refused, with the path (SPEC.md III.4.5); 0.21 warned. The
    # issue's program kept its database pool in `DATABASE` and read it
    # through `ask`, and compiled silently.
    describe "what a shared block reaches through the defs it calls" do
      reach_stub = <<-STUB
        class IyiGroup
          def spawn(*, unit : Symbol, &block : -> T) : Nil forall T
            keep = block
            nil
          end
        end

        G = IyiGroup.new

        class Database
          def initialize
            @total = 0
          end

          def query_one(n : Int64) : Int64
            @total = 1
            n
          end
        end

        DATABASE = Database.new

        def ask(n : Int64) : Int64
          DATABASE.query_one(n)
        end

        STUB

      reach_warnings = ->(code : String) { semantic(code, filename: "x.iyi").program.warnings.infos }

      # The refusal's text, raised once every block is checked.
      reach_error = ->(code : String) do
        ex = expect_raises(TypeException) { semantic(code, filename: "x.iyi") }
        ex.message.not_nil!
      end

      # `Proc#call`, for the shapes that call a proc they were handed.
      proc_stub = <<-PROC
        struct Proc
          @[Primitive(:proc_call)]
          @[Raises]
          def call(*args : *T) : R
          end
        end

        PROC

      # A type that is not Share - `add` assigns its field - with a reader:
      # what a SafeReach claim the compiler can prove is made on.
      ledger = <<-LEDGER
        class Ledger
          def initialize
            @rows = 0
          end

          def add : Nil
            @rows = 1
          end

          def rows : Int32
            @rows
          end
        end

        LEDGER

      it "refuses the block, naming the constant, its type, why, the path and why no claim is proven" do
        code = reach_stub + <<-CODE
          def ask_twice : Int64
            ask(2_i64)
            ask(3_i64)
          end

          g = G
          g.spawn(unit: :new) do
            ask(1_i64)
            ask_twice
            nil
          end
          CODE
        line = code.lines.index!(&.includes?("g.spawn(unit: :new) do")) + 1
        ex = expect_raises(TypeException) { semantic(code, filename: "x.iyi") }
        ex.line_number.should eq(line)
        ex.message.to_s.should contain("the block spawn(unit: :new) runs in a unit of its own, on another thread (x.iyi:#{line}) reaches `DATABASE : Database` (not Share) through `ask` → `DATABASE.query_one`: Database's field @total is assigned in `query_one`. A parallel unit may not reach module state that is not Share (SPEC.md III.4.5). Keep the value behind a `Mutex` (std/mutex), or, when every thread may reach it safely - every write is before the first parallel task starts, or behind one `Mutex#lock` on a constant or a class variable - say why on the constant: `@[SafeReach(\"...\")]`, which the compiler proves. A claim here would not be proven, so `iyi fix` leaves it to a hand: @[SafeReach] on `DATABASE` is refused: nothing proves every thread may reach it safely. `DATABASE.query_one(n)` in `ask` at x.iyi:")
      end

      # A state nothing writes once a parallel task may start is refused
      # all the same, and told the claim that would be proven.
      it "refuses state a claim would be proven for, naming the claim" do
        message = reach_error.call(reach_stub + ledger + <<-CODE)
          FILLED = Ledger.new
          FILLED.add

          def rows : Int32
            FILLED.rows
          end

          g = G
          g.spawn(unit: :new) do
            rows
            nil
          end
          CODE
        message.should contain("reaches `FILLED : Ledger` (not Share) through `rows` → `FILLED.rows`: Ledger's field @rows is assigned in `add`.")
        message.should contain("Nothing writes it once a parallel task may start, so a claim is proven: write `@[SafeReach(\"set before the first parallel task starts, then only read\")]` on its declaration")
      end

      it "refuses the block a @[Share] def keeps" do
        message = reach_error.call(reach_stub + <<-CODE)
          @[Share]
          def everywhere(&work : -> Int64) : Nil
            G.spawn(unit: :new) do
              kept = work
              1
            end
            nil
          end

          everywhere { ask(1_i64) }
          CODE
        message.should contain("the block everywhere keeps, which may run on other threads (x.iyi:")
        message.should contain(") reaches `DATABASE : Database` (not Share) through `ask` → `DATABASE.query_one`")
      end

      it "still refuses a block that names the constant, marked or not" do
        assert_error(reach_stub + <<-CODE, "the block spawn(unit: :new) runs in a unit of its own, on another thread names the constant `QUIET : Database`, which is not Share", filename: "x.iyi")
          @[SafeReach("set once at startup, then only read")]
          QUIET = Database.new

          g = G
          g.spawn(unit: :new) do
            QUIET.query_one(1_i64)
            nil
          end
          CODE
      end

      it "does not refuse Share constants: an owning type, a trusted one, one whose fields nothing assigns" do
        infos = reach_warnings.call(unsafe + owning + reach_stub + <<-CODE)
          @[Share]
          class Cell
            def initialize
              @n = 0
            end

            def set(n : Int32) : Nil
              @n = n
            end
          end

          class Limit
            def initialize(@limit : Int32)
            end

            def limit : Int32
              @limit
            end
          end

          GUARD = Guard.new { Bag.new }
          CELL = Cell.new
          LIMIT = Limit.new(4)

          def touch : Int32
            GUARD.lock { |bag| bag.add(1) }
            CELL.set(2)
            LIMIT.limit
          end

          g = G
          g.spawn(unit: :new) do
            touch
            nil
          end
          CODE
        infos.should be_empty
      end

      it "takes @[SafeReach] for that constant alone" do
        message = reach_error.call(reach_stub + ledger + <<-CODE)
          @[SafeReach("set once at startup, then only read")]
          QUIET = Ledger.new
          QUIET.add

          def both : Int64
            QUIET.rows
            ask(2_i64)
          end

          g = G
          g.spawn(unit: :new) do
            both
            nil
          end
          CODE
        message.should contain("reaches `DATABASE : Database` (not Share) through `both` → `ask` → `DATABASE.query_one`")
        message.should_not contain("QUIET")
      end

      it "refuses SafeReach without a reason" do
        assert_error(reach_stub + <<-CODE, "SafeReach takes one string, the reason every thread may reach `QUIET` through a call", filename: "x.iyi")
          @[SafeReach]
          QUIET = Database.new
          CODE
      end

      it "follows a path through two defs and a recursive pair to the shortest one" do
        message = reach_error.call(reach_stub + <<-CODE)
          def outer(n : Int32) : Int64
            inner(n)
          end

          def inner(n : Int32) : Int64
            inner(n)
            again(n)
          end

          def again(n : Int32) : Int64
            DATABASE.query_one(1_i64)
            inner(n)
          end

          g = G
          g.spawn(unit: :new) do
            outer(2)
            nil
          end
          CODE
        message.should contain("reaches `DATABASE : Database` (not Share) through `outer` → `inner` → `again` → `DATABASE.query_one`")
      end

      it "walks every target of a virtual call" do
        message = reach_error.call(reach_stub + <<-CODE)
          abstract class Store
            abstract def get : Int64
          end

          class MemStore < Store
            def get : Int64
              1_i64
            end
          end

          class DbStore < Store
            def get : Int64
              ask(1_i64)
            end
          end

          DbStore.new
          g = G
          g.spawn(unit: :new) do
            MemStore.new.as(Store).get
            nil
          end
          CODE
        message.should contain("reaches `DATABASE : Database` (not Share) through `DbStore#get` → `ask` → `DATABASE.query_one`")
      end

      it "refuses a class variable reached through a call" do
        message = reach_error.call(reach_stub + <<-CODE)
          class Registry
            @@db = Database.new

            def self.ask : Int64
              @@db.query_one(1_i64)
            end
          end

          g = G
          g.spawn(unit: :new) do
            Registry.ask
            nil
          end
          CODE
        message.should contain("reaches `@@db : Database` (not Share) through `Registry.ask` → `@@db.query_one`: Database's field @total is assigned in `query_one`. A parallel unit may not reach module state that is not Share (SPEC.md III.4.5). Keep the value behind a `Mutex` (std/mutex), or, when every thread may reach it safely - every write is before the first parallel task starts, or behind one `Mutex#lock` on a constant or a class variable - say why on the class variable: `@[SafeReach(\"...\")]`, which the compiler proves. A claim here would not be proven, so `iyi fix` leaves it to a hand: @[SafeReach] on `@@db` is refused")
      end

      it "takes @[SafeReach] on a class variable" do
        infos = reach_warnings.call(reach_stub + ledger + <<-CODE)
          class Registry
            @[SafeReach("filled at startup, then only read")]
            @@db = Ledger.new

            def self.fill : Nil
              @@db.add
            end

            def self.ask : Int32
              @@db.rows
            end
          end

          Registry.fill
          g = G
          g.spawn(unit: :new) do
            Registry.ask
            nil
          end
          CODE
        infos.should be_empty
      end

      # std's own state is refused as the program's is (SPEC.md III.4.5):
      # a unit's heap is broken by std's state as by the program's, so a
      # def written beside the prelude is walked - the class variable
      # `std_take` reaches is found - and a constant declared there is
      # refused when the program names it in a def of its own. std keeps
      # its own state Share, proven or marked `@[UnsafeReach]`.
      it "refuses state std keeps, as the program's" do
        root = File.tempname("iyi-reach")
        Dir.mkdir_p(File.join(root, "iyi"))
        File.write(File.join(root, "iyi", "prelude.iyi"), "")
        begin
          std = parse(<<-STD, filename: File.join(root, "std", "pool.iyi"))
            class StdPool
              def initialize
                @n = 0
              end

              def take : Int32
                @n = 1
              end
            end

            STDPOOL = StdPool.new

            class StdShelf
              @@pool = StdPool.new

              def self.take : Int32
                @@pool.take
              end
            end

            def std_take : Int32
              StdShelf.take
            end
            STD
          user = parse(reach_stub + <<-CODE, filename: "x.iyi")
            def mine : Int32
              STDPOOL.take
            end

            g = G
            g.spawn(unit: :new) do
              std_take
              mine
              nil
            end
            CODE
          ex = expect_raises(TypeException) do
            semantic(Expressions.new([std, user] of ASTNode))
          end
          message = ex.message.not_nil!
          message.should contain("reaches `STDPOOL : StdPool` (not Share) through `mine` → `STDPOOL.take`: StdPool's field @n is assigned in `take`.")
          message.should contain("1 more piece of module state is reached by parallel units the same way: `@@pool : StdPool`")
        ensure
          FileUtils.rm_rf(root)
        end
      end

      # One refusal, raised at the first block that reaches the first
      # piece of state, counting the other blocks, with the other pieces
      # listed after it: warned once per block, iyiturkiye's 91 blocks
      # gave 1251 warnings about 37 constants.
      it "refuses once for state many blocks reach, counting the others" do
        code = reach_stub + <<-CODE
          TALLY = Database.new

          def tally : Int64
            TALLY.query_one(1_i64)
          end

          g = G
          g.spawn(unit: :new) do
            ask(1_i64)
            nil
          end
          g.spawn(unit: :new) do
            ask(2_i64)
            tally
            nil
          end
          g.spawn(unit: :new) do
            ask(3_i64)
            nil
          end
          CODE
        first = code.lines.index!(&.includes?("g.spawn(unit: :new) do")) + 1
        ex = expect_raises(TypeException) { semantic(code, filename: "x.iyi") }
        ex.line_number.should eq(first)
        message = ex.message.not_nil!
        message.should contain("(x.iyi:#{first}) reaches `DATABASE : Database` (not Share) through `ask` → `DATABASE.query_one`, as do 2 other parallel blocks: Database's field @total is assigned in `query_one`.")
        message.should contain("1 more piece of module state is reached by parallel units the same way: `TALLY : Database`")
        message.should_not contain("TALLY : Database` (not Share)")
      end

      it "counts one other block in the singular" do
        message = reach_error.call(reach_stub + <<-CODE)
          g = G
          g.spawn(unit: :new) do
            ask(1_i64)
            nil
          end
          g.spawn(unit: :new) do
            ask(2_i64)
            nil
          end
          CODE
        message.should contain("through `ask` → `DATABASE.query_one`, as does 1 other parallel block: ")
      end

      it "is an error whatever the warning flags say, and no warning" do
        warnings = WarningCollection.new
        expect_raises(TypeException, "through `ask` → `DATABASE.query_one`, as does 1 other parallel block: ") do
          semantic(parse(reach_stub + <<-CODE, filename: "x.iyi"), warnings: warnings)
            g = G
            g.spawn(unit: :new) do
              ask(1_i64)
              nil
            end
            g.spawn(unit: :new) do
              ask(2_i64)
              nil
            end
            CODE
        end
        warnings.infos.should be_empty
      end

      # A dependency's constant is changed in the dependency: the refusal
      # names the package and the file in its checkout, from the program's
      # requirements (`Program#iyi_mod_table`).
      it "names the package a reached constant is declared in" do
        root = File.tempname("iyi-reach-pkg")
        Dir.mkdir_p(File.join(root, "pool"))
        begin
          package = parse(<<-PKG, filename: File.join(root, "pool", "core.iyi"))
            class Store
              def initialize
                @n = 0
              end

              def take : Int32
                @n = 1
              end
            end

            STORE = Store.new

            def pkg_take : Int32
              STORE.take
            end
            PKG
          user = parse(reach_stub + <<-CODE, filename: "x.iyi")
            g = G
            g.spawn(unit: :new) do
              pkg_take
              ask(1_i64)
              nil
            end
            CODE
          program = Program.new
          program.color = false
          program.warnings = WarningCollection.new
          program.iyi_mod_table = [{"example.com/me/pool", root}, {"@pool", "example.com/me/pool"}]
          ex = expect_raises(TypeException) do
            program.semantic(program.normalize(Expressions.new([package, user] of ASTNode)))
          end
          message = ex.message.not_nil!
          message.should contain("reaches `STORE : Store` (not Share) through `pkg_take` → `STORE.take`: Store's field @n is assigned in `take`. A parallel unit may not reach module state that is not Share (SPEC.md III.4.5). `STORE` is the package example.com/me/pool's at pool/core.iyi:11, so the change goes there. Keep the value behind a `Mutex`")
          message.should contain("1 more piece of module state is reached by parallel units the same way: `DATABASE : Database`")
        ensure
          FileUtils.rm_rf(root)
        end
      end

      # A proc call is followed to the literals it may run, and only to
      # those (R6): a literal is the code of the def that makes it, a def
      # calling its own parameter adds nothing, a literal made in a def
      # that calls the def's parameter reaches what the parameter is bound
      # to, and a proc handed on that the code did not make reaches every
      # literal of its type. `bench/reach_rule.sh` holds the runtime's
      # shapes (`defer`, `IyiDeferNode`, a `Hash`'s default block, a proc
      # handed to a spawn) and the broken copies of each rule.
      describe "through a proc call (R6)" do
        it "reads a block handed to a def that calls it as the code of the def that makes it" do
          message = reach_error.call(unsafe + proc_stub + reach_stub + <<-CODE)
            def twice(&block : -> Int64) : Int64
              block.call
              block.call
            end

            def work : Int64
              twice { ask(1_i64) }
            end

            g = G
            g.spawn(unit: :new) do
              work
              nil
            end
            CODE
          message.should contain("reaches `DATABASE : Database` (not Share) through `work` → `ask` → `DATABASE.query_one`")
        end

        it "adds nothing for a def calling its own parameter, so another caller's block is not reached" do
          infos = reach_warnings.call(unsafe + proc_stub + reach_stub + <<-CODE)
            def run_it(&block : -> Int64) : Int64
              block.call
            end

            def quiet : Int64
              run_it { 1_i64 }
            end

            run_it { ask(1_i64) }

            g = G
            g.spawn(unit: :new) do
              quiet
              nil
            end
            CODE
          infos.should be_empty
        end

        it "follows a kept literal that calls its def's block to the blocks the def is given" do
          message = reach_error.call(unsafe + proc_stub + reach_stub + <<-CODE)
            class Table
              @handler : Proc(Int32)

              def initialize
                @handler = -> { 0 }
              end

              def add(&block : -> Int64) : Nil
                @handler = -> { block.call; 1 }
              end

              def run : Int32
                @handler.call
              end
            end

            @[UnsafeReach("filled before the first parallel task starts, then only read")]
            TABLE = Table.new
            TABLE.add { ask(1_i64) }

            def serve : Int32
              TABLE.run
            end

            g = G
            g.spawn(unit: :new) do
              serve
              nil
            end
            CODE
          message.should contain("reaches `DATABASE : Database` (not Share) through `serve` → `Table#run` → ")
          message.should contain(" → `ask` → `DATABASE.query_one`")
        end

        it "follows a proc handed on that the code did not make to every literal of its type" do
          message = reach_error.call(unsafe + proc_stub + reach_stub + <<-CODE)
            @[SafeReach("made once, then only called")]
            BODY = -> { ask(1_i64) }

            def run_it(&block : -> Int64) : Int64
              block.call
            end

            def work : Int64
              run_it(&BODY)
            end

            g = G
            g.spawn(unit: :new) do
              work
              nil
            end
            CODE
          message.should contain("reaches `DATABASE : Database` (not Share) through `work` → ")
          message.should contain(" → `ask` → `DATABASE.query_one`")
        end
      end

      # `@[SafeReach]` proven, not trusted (`ReachProof`): accepted when the
      # state is Share (a), when every write and every later read is behind
      # one lock (b), or when every write comes before the first parallel
      # task (c); refused otherwise, naming a write that breaks it.
      describe "a SafeReach claim" do
        # Only std's lock names one for (b) (SPEC.md III.4.19): a `Mutex`
        # block runs in the shared heap with its captures published, so
        # what it stores in the state is never a unit's. The owning type
        # stands in for std's, written beside a prelude; a program's own
        # owning type gives no such promise.
        std_guard = ->(code : String) do
          root = File.tempname("iyi-guard")
          Dir.mkdir_p(File.join(root, "iyi"))
          File.write(File.join(root, "iyi", "prelude.iyi"), "")
          begin
            std = parse(unsafe + owning, filename: File.join(root, "std", "guard.iyi"))
            user = parse(code, filename: "x.iyi")
            semantic(Expressions.new([std, user] of ASTNode))
          ensure
            FileUtils.rm_rf(root)
          end
        end

        it "is refused when a parallel block writes the state through a call" do
          assert_error(reach_stub + <<-CODE, "@[SafeReach] on `QUIET` is refused: nothing proves every thread may reach it safely. `QUIET.query_one(1_i64)` in `both` at x.iyi:", filename: "x.iyi")
            @[SafeReach("set once at startup, then only read")]
            QUIET = Database.new

            def both : Int64
              QUIET.query_one(1_i64)
            end

            g = G
            g.spawn(unit: :new) do
              both
              nil
            end
            CODE
        end

        it "names the field the write assigns and the block it runs from" do
          ex = expect_raises(TypeException) do
            semantic(reach_stub + <<-CODE, filename: "x.iyi")
              @[SafeReach("set once at startup, then only read")]
              QUIET = Database.new

              def both : Int64
                QUIET.query_one(1_i64)
              end

              g = G
              g.spawn(unit: :new) do
                both
                nil
              end
              CODE
          end
          ex.message.not_nil!.should contain("writes it (`Database#query_one` assigns `@total`, in `@total = 1`), and it may run once a parallel task has started, behind no lock the compiler can name: the block `spawn(unit: :new)` runs as a parallel task, at x.iyi:")
          ex.message.not_nil!.should contain(", which calls `both`. SafeReach is proven when")
        end

        it "is refused for a class variable written through the getter that answers it" do
          assert_error(reach_stub + ledger + <<-CODE, "@[SafeReach] on `@@db` is refused: nothing proves every thread may reach it safely. `Registry.db.add` in `note` at x.iyi:", filename: "x.iyi")
            class Registry
              @[SafeReach("one thread at a time")]
              @@db = Ledger.new

              def self.db : Ledger
                @@db
              end
            end

            def note : Nil
              Registry.db.add
            end

            g = G
            g.spawn(unit: :new) do
              note
              nil
            end
            CODE
        end

        # A subclass holds a copy of each class variable it inherits: its
        # own storage, set by the same initializer. The claim on the
        # declaration covers the copy, and is proven for it on its own.
        it "covers a subclass's copy of the class variable" do
          semantic(reach_stub + ledger + <<-CODE, filename: "x.iyi")
            class Registry
              @[SafeReach("set once at startup, then only read")]
              @@db = Ledger.new

              def rows : Int32
                @@db.rows
              end
            end

            class Local < Registry
            end

            g = G
            g.spawn(unit: :new) do
              Local.new.rows
              nil
            end
            CODE
        end

        it "is refused for a subclass's copy a parallel block writes" do
          assert_error(reach_stub + ledger + <<-CODE, "@[SafeReach] on `@@db` is refused: nothing proves every thread may reach it safely. `@@db.add` in `Local#note` at x.iyi:", filename: "x.iyi")
            class Registry
              @[SafeReach("set once at startup, then only read")]
              @@db = Ledger.new
            end

            class Local < Registry
              def note : Nil
                @@db.add
              end
            end

            g = G
            g.spawn(unit: :new) do
              Local.new.note
              nil
            end
            CODE
        end

        it "is refused for a write through a local that holds the state" do
          assert_error(reach_stub + ledger + <<-CODE, "@[SafeReach] on `QUIET` is refused: nothing proves every thread may reach it safely. `held.add` in `note`", filename: "x.iyi")
            @[SafeReach("set once at startup, then only read")]
            QUIET = Ledger.new

            def note : Nil
              held = QUIET
              held.add
            end

            g = G
            g.spawn(unit: :new) do
              note
              nil
            end
            CODE
        end

        it "is accepted on a Share type (a)" do
          infos = reach_warnings.call(reach_stub + <<-CODE)
            class Limit
              def initialize(@limit : Int32)
              end

              def limit : Int32
                @limit
              end
            end

            @[SafeReach("nothing writes it once it is made")]
            LIMIT = Limit.new(4)

            def limit : Int32
              LIMIT.limit
            end

            g = G
            g.spawn(unit: :new) do
              limit
              nil
            end
            CODE
          infos.should be_empty
        end

        it "is accepted when every write and every later read is behind one std lock (b)" do
          result = std_guard.call(reach_stub + ledger + <<-CODE)
            GUARD = Guard.new { Bag.new }

            @[SafeReach("every write and every read is behind GUARD")]
            QUIET = Ledger.new

            def note : Nil
              QUIET.add
            end

            def rows : Int32
              QUIET.rows
            end

            g = G
            g.spawn(unit: :new) do
              GUARD.lock { |bag| note }
              GUARD.get { |bag| rows }
              nil
            end
            CODE
          result.program.warnings.infos.should be_empty
        end

        it "is refused when the lock is a program's own owning type's (b)" do
          assert_error(unsafe + owning + reach_stub + ledger + <<-CODE, "behind `GUARD`'s lock, which the compiler cannot name (a std `Mutex` on a constant or a class variable it can)", filename: "x.iyi")
            GUARD = Guard.new { Bag.new }

            @[SafeReach("every write and every read is behind GUARD")]
            QUIET = Ledger.new

            def note : Nil
              QUIET.add
            end

            g = G
            g.spawn(unit: :new) do
              GUARD.lock { |bag| note }
              nil
            end
            CODE
        end

        it "is refused when a write is behind a second lock (b)" do
          ex = expect_raises(TypeException) { std_guard.call(reach_stub + ledger + <<-CODE) }
            GUARD = Guard.new { Bag.new }
            OTHER = Guard.new { Bag.new }

            @[SafeReach("every write is behind a lock")]
            QUIET = Ledger.new

            def note : Nil
              QUIET.add
            end

            g = G
            g.spawn(unit: :new) do
              GUARD.lock { |bag| note }
              OTHER.lock { |bag| note }
              nil
            end
            CODE
          ex.message.to_s.should contain("is behind `OTHER`'s lock, and `QUIET.add` at x.iyi:")
        end

        it "is refused when a read beside the locked writes takes no lock (b)" do
          ex = expect_raises(TypeException) { std_guard.call(reach_stub + ledger + <<-CODE) }
            GUARD = Guard.new { Bag.new }

            @[SafeReach("every write is behind GUARD")]
            QUIET = Ledger.new

            def note : Nil
              QUIET.add
            end

            def rows : Int32
              QUIET.rows
            end

            g = G
            g.spawn(unit: :new) do
              GUARD.lock { |bag| note }
              rows
              nil
            end
            CODE
          ex.message.to_s.should contain("@[SafeReach] on `QUIET` is refused: `QUIET.add` at x.iyi:")
        end

        it "is refused when the lock's receiver is not a constant or a class variable (b)" do
          assert_error(unsafe + owning + reach_stub + ledger + <<-CODE, "behind `guard`'s lock, which the compiler cannot name", filename: "x.iyi")
            @[SafeReach("every write is behind a lock")]
            QUIET = Ledger.new

            def note : Nil
              QUIET.add
            end

            guard = Guard.new { Bag.new }
            g = G
            g.spawn(unit: :new) do
              guard.lock { |bag| note }
              nil
            end
            CODE
        end

        it "is accepted when every write comes before the first parallel task (c)" do
          infos = reach_warnings.call(reach_stub + ledger + <<-CODE)
            @[SafeReach("filled at startup, then only read")]
            QUIET = Ledger.new

            def fill : Nil
              QUIET.add
            end

            fill
            QUIET.add

            def rows : Int32
              QUIET.rows
            end

            g = G
            g.spawn(unit: :new) do
              rows
              nil
            end
            rows
            CODE
          infos.should be_empty
        end

        it "is refused when a write comes after the first parallel task may start (c)" do
          assert_error(reach_stub + ledger + <<-CODE, "`QUIET.add` in the program's top level at x.iyi:", filename: "x.iyi")
            @[SafeReach("filled at startup, then only read")]
            QUIET = Ledger.new
            QUIET.add

            def rows : Int32
              QUIET.rows
            end

            g = G
            g.spawn(unit: :new) do
              rows
              nil
            end
            QUIET.add
            CODE
        end

        it "counts a def that starts a task as the start (c)" do
          assert_error(reach_stub + ledger + <<-CODE, "after the statement at x.iyi:", filename: "x.iyi")
            @[SafeReach("filled at startup, then only read")]
            QUIET = Ledger.new

            def rows : Int32
              QUIET.rows
            end

            def launch : Nil
              G.spawn(unit: :new) do
                rows
                nil
              end
            end

            launch
            QUIET.add
            CODE
        end

        it "is refused when a write at startup sits in a proc kept to run later (c)" do
          assert_error(unsafe + owning + reach_stub + ledger + <<-CODE, "a proc, which may run whenever it is called", filename: "x.iyi")
            @[SafeReach("filled at startup, then only read")]
            QUIET = Ledger.new

            later = -> { QUIET.add }

            def rows : Int32
              QUIET.rows
            end

            g = G
            g.spawn(unit: :new) do
              rows
              nil
            end
            later.call
            CODE
        end

        it "is refused when a proc answers the state and its caller writes it" do
          assert_error(unsafe + owning + reach_stub + ledger + <<-CODE, "answers it from a proc the proof does not follow", filename: "x.iyi")
            @[SafeReach("filled at startup, then only read")]
            QUIET = Ledger.new

            handed = -> { QUIET }

            def rows : Int32
              QUIET.rows
            end

            g = G
            g.spawn(unit: :new) do
              rows
              nil
            end
            handed.call.add
            CODE
        end

        it "refuses @[UnsafeReach] in a module not marked @[Unsafe]" do
          assert_error(reach_stub + <<-CODE, "@[UnsafeReach] on `QUIET` is the claim the compiler takes on trust, and `x.iyi` is not marked unsafe", filename: "x.iyi")
            @[UnsafeReach("one task asks at a time")]
            QUIET = Database.new
            CODE
        end

        it "takes @[UnsafeReach] on trust in a module marked @[Unsafe]" do
          infos = reach_warnings.call(%(@[Unsafe("hands out raw bytes")]\n) + reach_stub + <<-CODE)
            @[UnsafeReach("one task asks at a time")]
            QUIET = Database.new

            def both : Int64
              QUIET.query_one(1_i64)
            end

            def raw(at : Pointer(UInt8)) : Pointer(UInt8)
              at
            end

            g = G
            g.spawn(unit: :new) do
              both
              nil
            end
            CODE
          infos.should be_empty
        end

        it "refuses both marks on one state" do
          assert_error(%(@[Unsafe("trusts its registry")]\n) + reach_stub + <<-CODE, "is marked both @[SafeReach] and @[UnsafeReach]", filename: "x.iyi")
            class Registry
              @[SafeReach("one")]
              @@db = Database.new

              def self.ask : Int64
                @@db.query_one(1_i64)
              end

              @[UnsafeReach("two")]
              @@db = Database.new
            end
            CODE
        end

        # A bracket `IyiSchedLock.lock ... IyiSchedLock.unlock` is a lock
        # in the prelude's own files, and nowhere else.
        it "takes a prelude bracket as a lock, in the prelude alone (b)" do
          root = File.tempname("iyi-bracket")
          Dir.mkdir_p(File.join(root, "iyi"))
          File.write(File.join(root, "iyi", "prelude.iyi"), "")
          code = <<-CODE
            class IyiSchedLock
              def self.lock : Nil
              end

              def self.unlock : Nil
              end
            end

            class Registry
              @[SafeReach("written and read behind the scheduler's lock")]
              @@ledger = Ledger.new

              def self.note : Nil
                IyiSchedLock.lock
                @@ledger.add
                IyiSchedLock.unlock
              end

              def self.rows : Int32
                IyiSchedLock.lock
                rows = @@ledger.rows
                IyiSchedLock.unlock
                rows
              end
            end

            g = G
            g.spawn(unit: :new) do
              Registry.note
              Registry.rows
              nil
            end
            CODE
          begin
            semantic(parse(reach_stub + ledger + code, filename: File.join(root, "iyi", "sched.iyi")), warnings: WarningCollection.new)
            expect_raises(TypeException, /`@@ledger.add` in `Registry.note`/) do
              semantic(parse(reach_stub + ledger + code, filename: File.join(root, "sched.iyi")), warnings: WarningCollection.new)
            end
            late = code.sub("@@ledger.add\n    IyiSchedLock.unlock", "IyiSchedLock.unlock\n    @@ledger.add")
            late.should_not eq(code)
            expect_raises(TypeException, /`@@ledger.add` in `Registry.note`/) do
              semantic(parse(reach_stub + ledger + late, filename: File.join(root, "iyi", "sched.iyi")), warnings: WarningCollection.new)
            end
          ensure
            FileUtils.rm_rf(root)
          end
        end
      end
    end
  end

  # #136. A literal records each type it can be cast to while the overloads
  # are tried, and that record is what calls a call ambiguous; the
  # mismatch message is computed per argument. Both read the literal where
  # the call failed on another argument.
  describe "what a call with a literal says" do
    float_pair = <<-CODE
      def pick(a : Float64, b : Float64)
        a
      end

      def pick(a : Float32, b : Float32)
        a
      end

      CODE

    it "takes the one overload the variable allows, not calling the literal ambiguous" do
      # It was "ambiguous call, implicit cast of 2 matches all of Float64,
      # Float32": the Float32 overload, which `x` rules out, had recorded
      # Float32 for the literal before `x` failed it.
      assert_type(float_pair + <<-CODE) { float64 }
        x = 3
        pick(2, x)
        CODE
    end

    it "names the argument no overload takes" do
      # It was "expected argument #1 to 'pick' to be Float32 or Float64,
      # not Int32", about the literal both overloads take.
      assert_error(float_pair + <<-CODE, "expected argument #2 to 'pick' to be Float32 or Float64, not Int64")
        x = 3_i64
        pick(2, x)
        CODE
    end

    it "still calls a literal ambiguous when two overloads take the call" do
      assert_error(float_pair + <<-CODE, "ambiguous call, implicit cast of 2 matches all of Float64, Float32")
        pick(2, 5)
        CODE
    end

    it "lets a literal before a variable take the type the variable binds" do
      # It bound T to Int32 and refused the Int64, where `same(n, 2)` was
      # an Int64.
      assert_type(<<-CODE) { int64 }
        def same(a : T, b : T) : T forall T
          b
        end

        n = 3_i64
        same(2, n)
        CODE
    end

    it "keeps the written order's type where it matches" do
      assert_type(<<-CODE) { int64 }
        def same(a : T, b : T) : T forall T
          b
        end

        x = 3
        same(1_i64, x)
        CODE
    end

    it "refuses a pair neither of which casts to the other" do
      assert_error(<<-CODE, "expected argument #2 to 'same' to be Int64, not UInt64")
        def same(a : T, b : T) : T forall T
          b
        end

        x = 3_i64
        y = 4_u64
        same(x, y)
        CODE
    end
  end

  # SPEC.md III.13: an operation the compiler does not check is allowed in
  # a module whose first statement is `@[Unsafe("why")]`, and refused in
  # every other `.iyi` file. bench/unsafe.sh holds each way out against the
  # real prelude; these are the shapes a snippet can write without one.
  describe "unsafe code (SPEC.md III.13)" do
    it "refuses `uninitialized` in a module not marked @[Unsafe]" do
      assert_error(<<-CODE, "`uninitialized Int32` is a value nothing has written, and a reference read from it points anywhere, and `x.iyi` is not marked unsafe", filename: "x.iyi")
        x = uninitialized Int32
        x
        CODE
    end

    it "accepts `uninitialized` in a module marked @[Unsafe]" do
      semantic(<<-CODE, filename: "x.iyi")
        @[Unsafe("reads a word before it is written, on purpose")]
        x = uninitialized Int32
        x
        CODE
    end

    it "leaves a file of the other language alone" do
      semantic(<<-CODE, filename: "x.cr")
        x = uninitialized Int32
        x
        CODE
    end

    it "refuses `asm`, a `lib` and a `fun` in a module not marked @[Unsafe]" do
      assert_error(<<-CODE, "`asm` is machine code the compiler does not check", filename: "x.iyi")
        def f : Int32
          asm("nop")
          1
        end
        f
        CODE
      assert_error(<<-CODE, "`lib LibZ` declares C functions the compiler does not check", filename: "x.iyi")
        lib LibZ
          fun z(n : Int32) : Int32
        end
        1
        CODE
      assert_error(<<-CODE, "`fun cb` is a C function the compiler does not check", filename: "x.iyi")
        fun cb(a : Int32) : Int32
          a
        end
        1
        CODE
    end

    it "refuses a call to a def whose caller keeps a promise, and accepts it marked" do
      code = <<-CODE
        @[Unsafe(call: "n is below ten")]
        def small(n : Int32) : Int32
          n
        end
        small(3)
        CODE
      assert_error(code, "promises \"n is below ten\", and its caller keeps that promise, and `x.iyi` is not marked unsafe", filename: "x.iyi")
      semantic(%(@[Unsafe("calls `small` with 3")]\n) + code, filename: "x.iyi")
    end

    it "refuses a mark without a reason, and a contract on a type" do
      assert_error(%(@[Unsafe]\n1), "a module's @[Unsafe] says why the module handles raw memory, as one string", filename: "x.iyi")
      assert_error(<<-CODE, "is the promise a def's caller keeps, and `Foo` is a type", filename: "x.iyi")
        1
        @[Unsafe(call: "x")]
        class Foo
        end
        CODE
    end
  end
end
