# 0.23.0: how the compiler came to be

The rest of the changes behind [0.23.0](../CHANGELOG.md), as they were written down
while the compiler was. The faults told here were the new compiler's, before it was
in a release.

"The self-hosted compiler", "stage one" and "the port" are `iyi`, the
compiler written in iyi; "hosted" and "the shipped compiler" are the one built on
Crystal, which 0.22.0 was and this release no longer has.

## Its faults found and repaired before this release

- **More programs answer as in 0.22.0.** `NoReturn` and `Void` written as
  values are their class objects (the program stopped with an illegal
  instruction or did not build). A parameter left to its default whose
  restriction writes a private name is taken where 0.22.0 takes it
  (`x : Array(Shelf::Inn) = 1`). `forall T` picks the same overload where an
  `include` writes a generic instance before a generic subclass. A macro reads
  the class of a generic module's instance as having no superclass before the
  instance is made.
- **More programs 0.22.0 refuses are refused, with its words:** `A | B` written
  as a value and `uninitialized T` where no variable holds the type
  (`Float`, `Object`, a generic with no arguments), a local declared `U?` with
  `U` bound to such a type, a restricted default that never returns
  (`x : Int32 = raise("no")`), and a `typeof` in a restriction of a def typed
  without a call.
- **Programs 0.22.0 builds are no longer refused by a fault of the
  compiler's own or by a wrong error.** A call in a proc or a constant whose
  subclass has a def that would take a number only by converting it; a call on
  a union holding a module nothing includes, typed again with a subclass; a
  spawn writing a value whose generic module has a def with macro code naming
  the module's parameter; `x.as(T)` where a proc writes `x`; and a local that a
  block, or a `defer` cleanup, declares under a name also declared later
  (`variable 'a' already declared`).
- **A call on one of several classes runs the class's own method after a local
  is given another type further down, as in 0.22.0.** With a method that asks
  `{{ @type }}` in the class above and a local declared with a type or held by a
  closure, the call could run the class above's copy instead of the class's own
  method, and where a generic class stands below, `typeof`, `is_a?` and an
  overload could see an instance such as `Kid(Nil)` that the program never
  makes. Some forms with a closure or a loop still do, and past 20,000 methods
  typed again in one build nothing is undone.
- **A value nothing reads again is no longer kept by a register.** The collector
  marked from a register that still held a tree built and dropped a moment
  before, so a `--release` program that builds and drops trees in a loop kept one
  more of them than it used. binary-trees to depth 18 peaked at 56 MB and now at
  45 on one core, 0.22.0 at 43.
- **A value typed as a recursive alias builds wherever it is used.** With
  `alias Tree = Array(Tree)`, `a[0].size` was refused as a fault of the
  compiler's own, and so were the tuple, named tuple and proc forms, and
  `instance_sizeof`. `f(x : Fn?)` of `alias Fn = Proc(Fn?, Nil)` was refused as
  "to be (Proc | Nil), not (Proc | Nil)", and a missing method did not name the
  alias. `a[0].responds_to?(:size)` answered true where 0.22.0 answers false.
- **A macro's `resolve` of a union is what each member resolves to, as in
  0.22.0.** `parse_type("T?").resolve.union_types` answered without the
  subclasses of `T` and in another order, and a member that is itself a union
  (`T | String` with `T` a union) was flattened; `Int32 | Int32` was merged. In a
  def's body `parse_type(...).resolve?` could be `nil` for a type that is there,
  `X.class.class` written as a type is `Object.class`, and the class of a generic
  module's instance has no superclass. All without a word.
- **A macro reads a generic's instance as 0.22.0 does where the generic has a
  class below it, or is abstract.** Written as a type (an alias of a union, a
  type argument, a variable's declaration) it is a hierarchy, neither a class nor
  a struct and with no `type_vars`; in a union a macro writes it is the instance.
  0.23.0-rc1 answered `class?` true or the type arguments where 0.22.0 has none,
  without a word. Before the program makes the instance such a question is
  refused.
- **`--release` takes no more memory for a large `StaticArray` than for a small
  one.** It split the array into its elements, a kilobyte of the compiler's
  memory for each: a `StaticArray(UInt8, 4_000_000)` declared and not read took
  4 GB and 9 seconds to build, where 0.22.0 takes 200 MB.
- **A module a generic class includes holds the classes below that generic too,
  as in 0.22.0.** With `class Held(T)` including `Shown` and
  `class Below < Held(Int32)`, a value typed as `Shown` left `Below` out of its
  types until one was passed as `Shown`: `pick(x : Held(T)) forall T` took a
  `Held(Char)` that 0.22.0 gives to `pick(x)`. The same for a generic module the
  class includes with its arguments written, `include Shown(Int32)`.
- **An abstract generic class that includes a module gives the module no
  value of its own, as in 0.22.0.** `abstract class Held(T)` with
  `include Shown` left `Held(Int32)` among the types of a value typed as
  `Shown` after `is_a?`: `typeof` named it, and `pick(x : Held(T)) forall T`
  could take a value 0.22.0 gives to `pick(x)`.
- **`forall T` given a value of a class hierarchy picks as 0.22.0 does when an
  overload writes an instance of the generic.** `def h(x : Box(Array(Int32)))`
  beside `def h(x : Nil)` makes that instance where the two are declared, before
  `class IntBox < Box(Int32)` below them: `pick(x : Box(T)) forall T` binds `T`
  from the first of the two, and the other order ran another overload.
- **A recursive alias named in a union inside its own value builds, as in
  0.22.0.** `alias Tree = Int32 | Array(Tree?)`, and the same in a `Hash`, a
  `Union(...)`, a proc type or `Tree.class`, was refused as an "infinite
  recursive definition of alias Tree". Also built now: `puts Tree` of a recursive
  alias, `x : Tree.class` given `Tree`, and two aliases that name each other
  (`alias Val = Int32 | Lst` with `alias Lst = Array(Val)`), where the compiler
  reported a fault of its own. As in 0.22.0, such a pair is refused where the
  alias that names the other only in a type argument comes first.
- **A name two imports export is refused where it is written.** `puts LIMIT`,
  `Box.new` or `class Crate < Box` of such a name was refused by 0.23.0-rc1 with
  no line, or with the column of the expression around the name; the refusal now
  stands at the name, as in 0.22.0. A module that changed since its `.iyimod`
  was written is named by its whole path, as in 0.22.0.
- **An `import` a macro writes in a `module` file counts.** With
  `import e::{h}` in `macro imp`, the call `imp` in a `module` file was refused
  by 0.23.0-rc1, as naming a module the file does not reach. 0.22.0 did not
  have this. Still refused, where 0.22.0 builds them: a macro that reads a
  constant or `@type` to say what to import (pass the name as the call's
  argument), and one called with a path, `M.imp`, from a module body or through
  an import (import its name, `import m::{imp}`, and write `imp`).
- **What a class or module body that is one `{% %}` or `{{ }}` site runs, runs
  where it is written, as in 0.22.0.** `puts 0` above `module M` holding only
  `{{ "puts 1".id }}` printed `1` before `0`: the statements of such a body ran
  before the program's own.
- **Programs 0.22.0 refuses that a build took are refused as it refuses them:**
  an argument no built-in generic holds (`alias P = Pointer(Float)`,
  `alias U = {Float}`, `Float ->`, `@p : Pointer(Float)?`); `U.new` of
  `alias U = Array(Float)`; a macro's `Union(G, Int32)` of a bare generic or
  `Pointer(Float)`; a declaration after a `defer` a macro wrote in the same body
  (`can't declare def dynamically`); and, where two files of one package declare
  one module (`module tally` beside `module shop/tally`), a name they import
  from two modules, or a definition that reaches what its file did not import.
- **A `defer` a macro writes as the whole of a class body builds**, as in 0.22.0.
  A build refused it ("visit(Defer) is not ported yet").
- **A block that yields a proc meets a written proc type as in 0.22.0.**
  `def f(& : -> (-> Int32?))` takes `{ -> { nil } }`, which a build refused
  ("expected block to return"), and `-> (-> Nil)` refuses `{ -> { 1 } }`, which
  a build took.
- **A splat call on a class with a subclass that overloads the name with another
  number of parameters builds** (`x.n(*{1, 2})`), where a build refused it
  ("targets miss its subclass").
- **A macro writes a union of one generic's instances** (`Union(G(B), G(C))`,
  `Union(Array(B), Array(C))`), which a build refused as not ported. Where the
  generic class has a superclass of its own, or for tuples, it still refuses:
  0.22.0 merges those. It also refuses, in places, a generic that is abstract or
  has a class below it. In a method, such a union listed each instance twice, and
  `G(B) <= G` in top-level macro code answered `false`.
- **`--release` makes a method's calls of itself a loop again**, as 0.22.0 did.
  A tail call, `n &+ f(n - 1)` (and `&*`, `&`, `|`, `^`), and a call whose
  result is dropped ran to any depth there, and panicked with "stack overflow"
  here past some hundred thousand, sixteen thousand in a task. So did two
  methods that call each other last (`ev(n - 1)` and `od(n - 1)`), and
  `f(n - 1) && n > 0` or `||` with a test that only compares and computes. As
  there, a build without `--release` keeps every call. With `--debug`, a
  debugger does not show an argument that such a loop changes, and a stack of
  two methods that called each other last shows only the one running. A method
  that asks how deep the stack is, through one that answers by the address of
  its own local, stays a recursion.
- **Microsoft's debugger is told of an optimized program's inlined calls in the
  order of their code** (`--debug --release`, Windows). Where a function began
  with an instruction moved there out of an inlined call, the call was said to
  have code there and no line there, the calls of the function stood out of
  order, and the debugger looked no further than the first that began behind
  the place it asked for.
- **`iyi doc --json` answers a package whose root module and a module under the
  package's own name are one**: in the package `.../shop`, `module tally` beside
  `module shop/tally` lost what the second imports by name.
- **A method with an array literal beside a `defer` builds over its module's
  artifact** (`--use-iyimod`). The build numbered the literal's temporaries with
  the name the `defer`'s flag carried in the artifact, and refused the program
  ("variable '__temp_6' is captured").
- **`using` is a name in a `.cr` file under the compiler written in iyi**, as
  under the one written in Crystal. 0.23.0-rc1 had the word in every file and
  refused `def f(using : Int32)` ("can't import inside def").
- **A call that can never run no longer stops the build.** A `super` in a
  method of a module nothing includes, or a call given a value that `is_a?`
  narrowed to a generic class nothing made, was refused. 0.22.0 builds them.
- **A parameter written for a generic over a module no longer stops the build.**
  With `struct G(T)` including `M`, a call on `def f(x : G(M))` and `def f(x)`
  ended in `recursive struct G(M) detected`. 0.22.0 builds it.
- **A build against a module's artifact runs the initialisers of its variables
  in the order the source writes them.** Where a module reopened a type, gave a
  variable a value twice, or a class declared again a variable of a module it
  includes, the values of instance and class variables ran in the order of the
  artifact's types, and of two values of one variable only the last ran.
- **A variable a hook declares is initialised once in a build against a
  module's artifact.** The artifact gave the value beside the declaration and
  the hook (`included`, `inherited`, `extended`) ran again, so it ran twice.
  `--emit-iyimod` refuses a type that gives a value before such a hook's and
  another after it.
- **`typeof` names what 0.22.0 names in places where the new compiler named
  another type, without a word (self-hosted compiler).** A proc over a local that
  is assigned another type, written before a `while` with a `break`, kept the
  type from before the write when the loop came behind it, and lost it when the
  loop came first; `typeof`, an overload and `is_a?` follow. Behind
  `x.is_a?(Box)` a class only named by a `when`, or by a restriction with an alias
  declared further down, was among `x`'s types. A cast to a generic class that the
  object is nothing of yet had the generic for its type once an instance was made
  further down; it has none, and reaching it panics as in 0.22.0.

- **Code a test leaves a variable no type in is built (self-hosted compiler).**
  Five shapes 0.22.0 builds were refused. A call in a loop such code stands in,
  typed once before the loop or a declaration widened, stopped the compiler ("no
  type for the receiver of size"); so did `next`, `break` and `return` with such
  a variable's value in a `while a.is_a?(Int32)` over a `String`. A declared
  local holding `a.as?(T)` of a closured `a` stopped it too ("downcast ... is
  not ported"): the cast of the first, narrower read was kept. And a closured
  variable a scope with a `defer` read was "read before assignment" in the
  cleanup, or behind it.

- **A variable a macro writes, captured by a proc and assigned again, is built
  (self-hosted compiler).** A `%x` of a macro that a proc literal or a block
  reads, and that is then assigned a value of another type, was refused
  ("variable '__temp_7' is captured by a proc literal ..."), as was a plain name
  in a macro's text. 0.22.0 builds them.
- **An exhaustive `case` over an enum in a closure typed again is built
  (self-hosted compiler).** A proc literal with such a `case` in a loop, beside a
  block given to a method, stopped the compiler ("expected to find Unreachable
  node"). 0.22.0 builds it.
- **A `break`, `next` or `return` under a condition that is true as it is
  written is built where its value is asked for (self-hosted compiler).** With
  `yield(x) &+ 1` in the def and `break q if true`, or `break q if x || true`, in
  its block, the compiler stopped ("binary &+ with operand IR types %Nil and
  i32", or "the IR verifier refused the module"). 0.22.0 builds it.
- **A macro reads an alias in a union as the type it names, and a generic member
  as written.** With `alias S = K2` and `alias W = S | K2`, `{{ W.resolve }}` is
  `K2`; 0.23.0-rc1 printed `(K2 | S)` and answered `class?` false. At the top
  level `instance` and `type_vars` of the members of `G(K) | String` answered
  for `G(T)`, without a word. `private?` of a generic instance and of a
  hierarchy is false, and a union's `name(generic_args: false)` holds no `+`.
  Where generic instances nested through aliases cannot be told apart, the
  macro is refused.
- **A macro reads `Union(B, C)` and `AB?` as 0.22.0 does.** Classes of one
  hierarchy are the class above them: `{{ Held(Union(B, C)).stringify }}` prints
  `Held(A)`. The new compiler printed `Held(B | C)`, and `resolve` and `<=` answered
  for that type, without a word.
- **A written proc type takes the proc 0.22.0 takes.** `x : (B | C) -> Nil`,
  `x : -> B | C` and `x : Array(B | C) -> Nil` restrict each input and the output
  by what is written, so they do not take a proc of the class `B` and `C` come
  from. The new compiler took it and could run another overload than 0.22.0 did,
  without a word.
- **The name of a splat generic's instance keeps a union's parentheses, as in
  0.22.0.** `V(Int32 | String).new.class` of `class V(*T)` prints
  `V((Int32 | String))`; the new compiler printed `V(Int32 | String)`. A macro that writes
  such a name keeps them too.
- **Overloads on `.class` of an alias of a class and its subclass take each
  other's place as in 0.22.0.** With `alias AB = A | B` where `B < A`,
  `x : AB.class` and `x : B.class` are one overload, the one written later.
  The new compiler kept both and could run another than 0.22.0 did, without a word.
- **Overloads restricted through an alias are ordered as in 0.22.0, wherever
  the alias is written.** With `alias AB = B | C` under one superclass,
  `x : Box(AB)` written after `x : Box(B)` takes its place; the new compiler kept both
  and ran the earlier one without a word (also with `.class`, nested, in a tuple
  and on a splat). With names, `NamedTuple(a: B)` stays in front of
  `NamedTuple(a: AB)` and of `NamedTuple(a: B | C)`, which the new compiler could
  answer with the wider one.
- **A restriction that writes no `*` takes a splat generic as 0.22.0 did.**
  Against a `V(Int32, String)` of `class V(*T)`, `x : V(_)`, `x : V(Int32)` and
  `x : V(X) forall X` are matched by the arguments written, the others unread.
  The new compiler passed such an overload over without a word and ran the next one.
- **`iyi doc` and `iyi mod context` answer for a module the compiler reads
  twice.** The new compiler said it `does not compile alone: can't find module` of
  the module asked about, and `doc --json` of a package that holds one failed;
  14 files of iyi-web were such modules.
- **`+` and `-` of an enum take an integer wider than its base again**, as
  `Color::Red + 1` where `enum Color : UInt8`. The rule of two integer types had
  refused `std/enum`'s own line. The answer and the panic are 0.22.0's, for
  every base and every integer type.
- **A program run with a standard stream closed finds it closed.** With
  `iyi run x.iyi >&-`, the new compiler printed nothing, ended 0 and wrote what the
  program printed into a file of its cache; `tool format -`,
  `check --stdin-filename` and `iyi mcp` took a closed input for an empty one.
- **A regular expression in a macro matches what 0.22.0 matched.** The new
  compiler read a macro's pattern with `std/regex`, whose `\w`, `\d`, `\s` and
  `\b` are ASCII's, whose `$` is the end alone and which steps past an empty
  match elsewhere: `{{ "é" =~ /\w/ }}` was `false`. A macro's `upcase` of `ǅ`,
  its `lines` of a text that ends with `\r` and a `Float32` floor division by a
  `Float64` answer as 0.22.0 did again. A POSIX class (`[[:alpha:]]`) is now
  read as one, which 0.22.0 did not do. None of these said a word.
- **The variables of included modules stand in the order 0.22.0 has them.** A
  class that included `N`, then `M`, listed `@type.instance_vars` (and so wrote
  its JSON, `inspect` and layout) in another order than by the modules' names.
  A module's `@x = expression` also ran once where several `include`s lead to
  it; it runs once for each.
- **A class variable is the one 0.22.0 reads.** A module included in a class
  holds it ahead of the superclass, and a subclass's copy of an inherited one
  takes its first value from the class that declares it: `@@b : Int32 = @@a + 100`
  read the subclass's `@@a`. A generic class that includes a module with a class
  variable, and a first value that names its own variable, stopped the build.
- **A lazy constant or class variable that tasks read while it is being made is
  made once, and they wait for it.** The new compiler panicked with `a constant's or a
  class variable's first value needs that value itself` where a task of a group
  read what the group's owner was making, and let such a task make another value
  beside it. A task goes ahead only where the value cannot be made without it,
  and two tasks that each need what the other is making panic with both names.
  A task on the maker's own thread no longer hangs the program, and a read after
  an initializer's panic panics, where both waited for good in 0.22.0 too.
- **A module built from its artifact reads its names as from source.** A
  generic, untyped or block method in it read a constant or a type of a module
  its file does not import (a module's private `LIM` in place of the
  program's), and a def a macro hook of a module taken in makes was there in
  place of one written after it. Neither said a word.
- A NaN's bits are 0.22.0's where the compiler folds: `0.0_f32 / 0.0_f32`
  and a constant converted between `Float32`, `Float64` and the integers give
  the same NaN as with a `Float64`. `Math.copysign` of such a NaN answered
  the negative.
- **A module whose path shares a name with a type it imports is the module its
  path says.** With `import b/c::*` in `a/b.iyi` and a `pub struct A` in `b/c`,
  the new compiler declared `a/b` inside that struct: `A::B.go(1)` answered from the
  wrong place, or the import of `a/b` was refused. 0.22.0 did not have this.
- **The overload written for a generic is taken whatever the argument is held
  as.** With `Q < P`, `def f(x : H(P))` takes an `H(Q)`. It was passed over
  without a word, for `def f(x : A)`, when the argument was held as a base class,
  a module or a trait. 0.22.0 takes it.
- **A class below a generic class below the one asked for is one of it.** With
  `class R2(T) < R0(Char)` and `class R3 < R2(String)`, a subclass of `R3`, or
  an instance of a generic one that is only named (`R4(Int32)`), made
  `r.is_a?(R0)` false, `def f(x : R0)` was passed over and `case r` with
  `when R0` stopped at run time; a method called inside the branch could be
  another class's, or read a field as garbage. 0.22.0 takes them. Inside `if r.is_a?(C)`
  for a generic `C`, `r.responds_to?` and `r.is_a?` of a class below it now
  answer no, as in 0.22.0: a yes ran a branch that stopped with
  `has no type`.
- **A union restriction takes what its alternatives name, and no more.** Beside
  an alternative that names what no value holds (`H(Value)`, `H(Int)`,
  `{Int, String}`), `def f(x : B | H(Value))` took every class under the one `B`
  and `H` come from, and a nested union (`B | H(Value)?`, `(B | _)?`), a
  metaclass (`H(Int).class`), `Union(B, H(Int))` or a module written by an alias
  took nothing, so another `f` ran without a word. Two defs that write an alias
  of such a union are placed as in 0.22.0.
- **A restriction by an alias of a union takes what 0.22.0 takes.** With
  `alias X = M | C | Nil` a value held as the class above took `def f(x : X)` for
  some subclasses and not for others; `alias X = C.class | Nil` took class
  objects 0.22.0 does not give it, and `alias X = H(Value)?` passed over an
  `H(Char)` held in a union. Each ran another `f` without a word. So did an
  arrow (`X -> Nil`) written with such an alias.
- **A method redefined beside one written with an alias of a union replaces it
  as in 0.22.0.** With `alias U = Int32 | String`, a second `def m(x : Reference)`
  stood behind `def m(x : U)` written between the two, and `m("s")` ran the `U`
  one without a word. So did `g(x : K5.class)` beside an alias's `.class`, and a
  def written before its alias.
- **A restriction on a generic class nothing made takes no value and makes no
  class.** With `class G(T) < A`, looking at `def m(x : G(String))` made
  `G(String)`, a subclass of `A` that a value held as `A` then met: a module's
  or the parent's `m` was passed over without a word. A `forall` name written
  after a fixed one (`Vr(Char, X)`) is bound by the instance the fixed one fits.
- **What a generic class extends is read at each instance's arguments.** With
  `class K(T)` extending `C(T)` or `C(Int32)`, `K(Int32)` is a `C(Int32)` for
  an alias of it, for `def f(x : C(Int32))` and for `is_a?`, as in 0.22.0:
  without a word it took `def f(x)` or answered no.
- **A name stays exported when a later declaration replaces its `pub` one.**
  With `pub def h` and then `def h` of the same signature, or a macro in place
  of either, `import e::*` and `import e::{h}` bring the declaration that
  stands, as in 0.22.0. The call ran another `h` without a word, or the import
  was refused, and two modules exporting the name were not ambiguous. Writing
  an artifact (`--emit-iyimod`) for such a module is now refused: write `pub`
  on the declaration that stands. A reopened `pub annotation` follows the same
  rule.
- **A generic module met only through a plain module no longer takes an
  overload written for it.** With `module A` including `C(Int32)`, a class that
  includes `A` is no `C(Int32)` for `def f(x : C(Int32))`, as in 0.22.0: it took
  that def without a word, for `def f(x)`. A block or a proc whose result is such
  a value is refused where 0.22.0 refuses it.
- **A class made from a generic of its parent no longer stops the build.** With
  `class K(T) < H(T)` in the program, a call that asks `H(_)` or `forall T` of a
  value held as `H`'s base class ended in a compiler fault.
  The same program could run one instance's method for every value narrowed by
  `is_a?(G)` or `when G`, or end in that fault on a call after the narrowing.
- **A macro's list is no longer given short where a generic is involved.** A
  module's `includers` names the generic classes and modules that include it, as
  in 0.22.0, and `type_vars` of a superclass such as `Holder(Item)` is `[Item]`,
  not `[Item+]`. A list that would be missing an instance such as `G(Int32)`, a
  class object's `subclasses`, and the class object above a class under an
  instance are refused by name; 0.22.0 answers them.
- **A macro at the top level reads a written union as 0.22.0 does.** An alias of
  a union, and a union among a type's arguments, are the class above their
  members where those are of one hierarchy (`alias Both = Side | Low` resolves
  to `Root`), or the module one of them includes; a class with subclasses reached
  so answers `false` to `class?`, and `.class` of an instance such as
  `Array(Mid)` names the instance. Inside a def such an alias was refused as an
  undefined constant. Where two subclasses of one generic instance would merge,
  the union is refused by name. So is a list of subclasses when two defs of one
  name write an instance such as `G(String)`, which 0.22.0 then lists and the
  port left out without a word.
- **A module read from its artifact alone keeps the order it was written in.**
  With two modules giving a class a default for the same instance variable, the
  program built without the module's source could take the wrong one, without
  any message; `.subclasses`, `.includers` and `.methods` listed by name, and a
  type the module exports lost what it extends. `--emit-iyimod` now refuses
  what an artifact cannot hold: a default or an include added by reopening a
  type, out of that order, a list of `.constants` that the module asks of one of
  its types and would come back in another order, and a `macro finished` that
  reads the program or writes a constant.
- **An atomic operation no longer hangs a `--release` build on Apple silicon.**
  The new compiler could keep a value in memory in the middle of an atomic's retry
  loop, when a function had many values alive, and the loop then never ended.
  0.22.0 did not have this.
- **A test that opens or enters a directory (`Dir.new`, `Dir.open`, `Dir.cd`)
  or asks `File.executable?` is no longer answered from a receipt.** The
  directory could be removed, or the file lose its execute bit, and
  `iyi test --cached` still reported the earlier pass.
- **A call with no receiver finds the def 0.22.0 finds.** The scopes around it
  are asked in one order now: each module's own defs and then what its file
  imports, from the module the call is written in outwards, the program's last.
  With an `iyi.mod` the root module is around every other, and its defs ran
  where an import's should, without a word: `total(45)` in `module b`, which
  imports `a::*`, ran the `total` of `main.iyi`, and a call in `a/c` to a name
  only `a` imports did the same. A scope whose defs take only some of a union's
  types leaves the call to the next, and was refused; and of three imports of a
  name, the first and the third taking the call are ambiguous, as two are. A
  `::` call at a file's top level asks the program alone, and a number is no
  longer cast for a def only the module around the call has: 0.22.0 refuses
  both, and both built. A file's `private def` comes before the def of a module
  the program extends, which ran in its place.
- **A module around a call has it only with defs of its own.** A module that
  `extend`s another was asked for its own defs alone, so `def h(x : Int32)` of
  the module ran for a union's `Int32` where the extended module takes the call
  first and 0.22.0 goes on to the next scope, without a word; a `def self.` of
  the module or of an imported one, and a def of an included module taking the
  rest of a union, leave the call to the next scope too. And code typed on a
  generic instance asks no `import` written in the generic type's body, which
  it asked, running the imported def where 0.22.0 runs the program's.
- **A type or a constant a module around the file imports is that one.** A
  module `outer/child` naming `NAME`, which `outer` imports, took the root
  module's or the program's `NAME`, without a word; 0.22.0 takes the import. A
  name written alone that the file does not reach is refused as 0.22.0 refuses
  it, where some built.
- **A module whose name ends like one it imports is itself inside.** In
  `module b/shape`, importing `shape`, `Shape` in a class body was the root
  `shape`: `Shape.go` ran its `go` and not the one of `b/shape`, without a
  word, and names 0.22.0 refuses there built. At the top of the file and in its
  defs, `Shape::LIMIT` and `Shape::T`, which the file's imports supply, were
  refused. A path through a module reaches what its file imports, as in 0.22.0.
- **A module read back from the artifact this compiler wrote is its module.** A
  macro of another module saw no annotation on its instance variables or its
  enums, so a type with `derive serializable` wrote a field marked
  `JSON::Field(ignore: true)` and dropped a `key:`, and it listed methods,
  constants and subclasses by name instead of as written. A build now compiles
  the source of a module of the program where it is there, and an artifact alone
  carries the annotations. An artifact alone also lost the instance variables a
  module gives the classes that include it, and a default a class wrote for a
  variable it inherits.


- **`iyi fix` writes an edit only where the error offers one, in the
  self-hosted compiler.** It read one out of any sentence that said "Did you
  mean": a misspelled named argument renamed the call (`greet("a", timse: 3)`
  became `times("a", timse: 3)`), and a `@[Deprecated("Did you mean 'size'?")]`
  rewrote a program that built. An edit is named where 0.22.0 names one, and is
  written only where the file holds the name it replaces: `c.coutn += 2` and
  `c.coutn = 3` are no longer rewritten into something else, as they were with
  0.22.0 too.
- **`iyi fix` writes an integer conversion only where the line then answers
  what 0.22.0 answered, value, type and overflow.** `+ - *`, and an unsigned
  `&`, are computed in the right side's wider type and converted back:
  `(a.to_i64 + b).to_i32`, and `a = (a.to_i64 + b).to_i32` for `a += b`. The
  forms that kept the wider type changed what the next operator read:
  `(a - b) ^ 1000` of a `UInt8` and a `UInt32` printed 790 where 0.22.0 printed
  22. `|`, `^`, a signed `&`, `&+`, `&-`, `&*`, `//`, `%` and `**` are left to a
  hand.

- **An arm64 Linux program whose variables lie more than 4 GiB apart is
  refused (self-hosted compiler).** It was linked with an address cut short,
  and crashed.

- **A program for musl keeps what its variables hold (self-hosted
  compiler).** `--target x86_64-linux-musl` wrote a class variable or a
  constant where the collector does not look on musl. A program that
  collected stopped with "the static data span is not a range", or, linked
  by `cc`, read memory given to something else. Such variables take no room
  in a Linux executable now.

- **Overloads read from a module's artifact keep their order (self-hosted
  compiler).** With `def pick(x : Shape)` and `def pick(x : Square)` in a
  module whose `Square` is a `Shape`, a build with `--use-iyimod` called the
  first one for a `Square`.

- **A type's own import is kept in its module's artifact (self-hosted
  compiler).** Read back from an `.iyimod`, a class with
  `import a/b::{name}` in its body took the module's own `name` instead, or
  did not compile.

- **A local not every path sets is nil in the self-hosted compiler too.** One
  a block reads inside a loop, where what the call answers goes to a variable
  whose type grows (`while ...; a = once { puts x.inspect; a ? 2.5 : 1 }`),
  printed what an earlier call had left there, or the program ended with
  signal 11 or 4. Others of the kind were refused: "downcast Int32 to (Int32 |
  Nil) ... is not ported yet", or a `break` of a block in a proc whose nil was
  lost ("assign Nil to (Int32 | String): not a member").

- **A block that gives an outer variable an object of a subclass reads that
  object the next time it runs (self-hosted compiler).** In
  `2.times do puts shape.sides; shape = Square.new end` with
  `shape = Shape.new` before it, the second turn called the method of
  `Shape`: the variable kept the class it was first given.

- **An alias of a static array asks for its size (self-hosted compiler).**
  With `alias Three = StaticArray(Int32, 3)`, a parameter of `Three` took an
  array of four, or of two and read past its end, and the first of two
  overloads for different sizes answered for both. The call is refused, or
  goes to the other overload.

- **A tuple that holds an object of a subclass calls that object's methods
  (self-hosted compiler).** `{Shape.new, 1}` and the same tuple with a
  `Square` in it print alike, and the second took a def, or a variable in a
  loop, that had been typed for the first: `pair[0].sides` answered for
  `Shape`. The same held for pointers to such variables. Arrays of both in
  one program were refused.

- **The self-hosted compiler takes the common `asm` instructions.** On x86-64:
  `rdtsc`, `rdtscp`, `popcnt`, `lzcnt`, `tzcnt`, `bswap`, the fences, `lock`,
  `crc32`, shifts, 8-, 16- and 32-bit operations, SSE to SSE4.1, AES, SHA,
  `pclmulqdq`, AVX2 and FMA. On arm64: `mrs` of the clock and the other system
  registers, `dmb` and `dsb`, `clz`, `rbit`, exclusive and atomic accesses,
  `prfm`, floating point and NEON. A register may have any of its names
  (`={eax}`, `"cl"`), `$0` follows the operand's type, `${0:w}` and `i`
  constants work, and an `asm` that names every scratch register compiles.
  Only the system calls and what the library writes were known before. An
  instruction that is still unknown is refused by name, and `.byte` (x86-64) or
  `.inst` (arm64) writes it by its bytes.

- **A program with several threads no longer loses an object it still uses
  (self-hosted compiler, `--release`, Linux and macOS).** A thread that
  stopped itself for a collection did not show one of the registers its
  callers were using. An object held only there was freed, and its memory
  given out a second time. The compiler built by itself crashed on it in
  most of its runs. Programs built by the shipped compiler were not
  affected (#455, @jwaldrip).

- **`self` in a proc of a class method (self-hosted compiler).** `self.hit`,
  `self.new(n)` or `self` alone in a proc literal, `spawn`, `defer` or kept block of a class
  method, or of a module with `extend self`, was refused with "self read by a proc literal". It is
  the class the method was called on, for an inherited method the heir.

- **`--release` no longer stops on two tests of one condition with a value
  handed on between them, in the self-hosted compiler.** The optimizer asked
  a block for a way that does not lead to it, and the build ended with
  "Cast from Nil to Int32 failed". No program was built wrong.

- **A local a block sets on one path is nil on the others when the block goes
  through a second one, in the self-hosted compiler.** With `def twice(&)`
  that yields inside `[1, 2].each`, and a proc behind the call that sets two
  locals the block writes, `found.nil?` was false, or the program ended.

- **A block's local that a loop sets is nil when the loop takes no turn, in
  the self-hosted compiler.** `while i < k; i += 1; a = 7; end` and then
  `a.inspect` in a block printed 0 for `k = 0` where the block also gave a
  local around it a second type.

- **`iyi test --chaos` works with the self-hosted compiler.** A program
  with a task, built by it with `-Diyi_chaos`, ended with "stack overflow" as
  soon as a seed was set (seen on Linux and Windows). It now runs the seeds,
  and takes the schedule the hosted compiler's program takes in a default
  build.

- **The self-hosted compiler no longer ignores a `-D` switch of the
  compiler's own.** `-Dstrict_multi_assign` is read.
  `-Dno_number_autocast`, `-Dpreview_overload_order` and, on Windows,
  `-Dpreempt_check_accessor` are refused by name.

- **`iyi lsp` of the self-hosted compiler answers while it looks through a
  workspace.** References, renames and incoming calls are read by processes of
  their own; hover, completion and diagnostics go on beside them, and
  `$/cancelRequest` ends the reading. Every file under one root is typed once,
  as one program: the first references in iyi-web (161 files) come after
  8 s on a desktop and 18 s on a machine at three times its load, where they
  took 7 and a half minutes and a hover waited as long. The next ones take
  milliseconds until a file changes, and 5 s then. Five minutes after the
  last question the server gives back the memory of its programs, some 90 of
  145 MB with one small file open.

- **References and renames of the self-hosted compiler find the calls they
  left out:** those in a `case`, beside `||` and `&&`, in an interpolation, in
  a list, and in what a macro is called with. A rename takes along the defs
  that override the one renamed, and is refused where a call would be left
  behind: one a macro or the library writes, or one that may reach a def of
  another type. `initialize`, `finalize`, `method_missing` and `to_unsafe`
  are refused too, since the language calls them by these names.

- **The self-hosted compiler builds over a Windows program that is
  running.** `iyi build` ended with "Access is denied" where 0.22.0 moves the
  running program to `prog.exe.old`. It does the same now, waits two seconds
  for a file that a virus scanner or a debugger holds, and then names it. When
  a file cannot be replaced, the program that was there stays, with its
  `.pdb`. `iyi run` and `iyi test` no longer fail over a temporary program
  that is held after it has ended, and a run takes away what killed runs left
  in the cache an hour ago.

- **The self-hosted compiler says where an import is that no requirement
  covers.** The error had no file and no line, in the editor too.

- **The self-hosted compiler names a file it may not write.** `iyi fix`,
  `get`, `mod tidy`, `init`, `clear_cache`, `--emit-iyimod` and a test with no
  temporary directory ended with a panic. A cache that may only be read serves
  `iyi check` again.

- **On Windows and macOS the self-hosted compiler takes a source's name in
  any case.** `iyi run HELLO.IYI` was refused and `iyi fix Main.iyi` did not
  fix `main.iyi`. On Windows `-o out\` is a directory, as `-o out/` is.

- **The self-hosted compiler's language server completes imported types on
  Windows.** `Color::` offered nothing where `Color` comes from another file,
  and a call of `new` showed no names for its arguments.

- **A method that reads `@type` in a macro keeps the names of its own
  module in every class that inherits it, in the self-hosted compiler.** An
  annotation, a class, a constant, an alias or a parameter's type of such a
  method was looked up where the class was written. With a name of its own
  there, `{{ @type.annotation(Zone) }}` answered for the wrong `Zone` and
  said nothing; without one the program was refused, `undefined constant
  Zone`. `previous_def` in such a method is found too.

- **The self-hosted compiler starts no command that `ldflags:` names.** It
  refuses the program and names the way out: `pkg_config:` for a library's
  flags.

- **The self-hosted compiler links a program's own C libraries on macOS and
  Windows.** `@[Link("sqlite3")]`, another framework, `ldflags:`,
  `--link-flags` or a Windows system function it did not know was refused
  there. `cc` or Microsoft's linker now links such a program; any other
  still needs no linker. A Windows program can read a DLL's variables.

- **The self-hosted compiler takes `dll:`, `pkg_config:` and `static:` in
  `@[Link]`, and looks for libraries in `IYI_LIBRARY_PATH` and with
  pkg-config.** On Linux a library outside the system's directories was not
  found, and a C library's thread-local variable was refused.

- **The self-hosted compiler names a missing library or linker and says what
  to install.** An `asm` instruction it does not know is refused with the way
  out: `.byte` writes any instruction by its bytes.

- **`iyi check` in the self-hosted compiler reads what an artifact says its
  functions reach.** With `--no-codegen --use-iyimod`, a `spawn(unit: :new)`
  that reached a class variable or a constant through a function of a module
  read from its artifact was accepted, where the build with code and the
  hosted compiler refuse it.

- **The self-hosted compiler sees four more ways tasks race.** A task that
  makes an object runs what its instance variables start with; `self.bump`
  and `Kind.work(self)` in a task's block capture `self` as `bump` does; a
  class variable assigned after its initializer is one cell to every task
  that reaches it through a def, whatever its type; and a claim
  (`@[SafeReach]`) on a constant that is another constant, or a class
  variable, holds for both names or for neither. A plain `g.spawn` stays in
  its unit then, `unit: :new` and `IyiThread.start` are refused. The hosted
  compiler runs these in parallel.

- **The self-hosted compiler asks what a module's includers write.** A field,
  a generic argument or a channel's element typed as a module or a trait
  counted as `Share` whatever the types that include it do: four tasks adding
  through `box.shape.up` lost up to half of their additions. It is `Share`
  now when every includer is, as a class typed as its base is when every
  subclass is. The hosted compiler takes them all for `Share`.

- **An `initialize` that writes a field when others have the object makes the
  field mutable** (self-hosted compiler): one run again by a method, one that
  assigns in a block or a proc it hands on, and one that assigns after it has
  handed `self` to other code. The hosted compiler reads no `initialize`.

- **A dependency's class that its `.iyimod` says is `Share` is asked again**
  (self-hosted compiler), since the program may add an includer, a subclass
  or an `impl` that writes a field. Built from artifacts such a program ran in
  parallel and lost additions; built from source it was refused.

- **`Mutex.new { rows }` is refused where `rows` answers module state**
  (self-hosted compiler), as are `Unit.new`, `Mutex#update` and a
  `Mutex#lock` whose block stores it in the value: other code reaches the
  array by its name, and two locks on it do not exclude each other. A copy is
  accepted.

- **A constant declared after a task has started is read as made by the
  task** (self-hosted compiler): the module state its initializer writes is
  the task's to answer for.

- **`g.spawn(in: u)` asks that `u` is `Share`** (self-hosted compiler), as a
  `Unit` is. A subclass with a method that lends the value is not.

- **A `@[ThreadLocal]` class variable that may hold a reference is refused**
  (self-hosted compiler): the collector does not look in a thread's own
  memory, and freed a String or an Array only such a variable held while the
  thread used it. Numbers, `Bool`, `Char`, enums, and structs, tuples and
  unions of them stay.

- **Two constants that need each other end the program with their names**
  (self-hosted compiler): ``the first value of `FIRST` needs `SECOND`, and the
  first value of `SECOND` needs `FIRST` ``. The program died of signal 11, or
  went on with a 0. A class variable that reads itself panics too, under both
  compilers, instead of overflowing the stack.

- **What a trusted type guards is its own module's to touch** (self-hosted
  compiler): `mutex.@value`, `@items` in an `impl` for `List`, and a private
  method such as `List(T).owning` need `@[Unsafe("why")]` anywhere else. So
  does assigning a field of a class that keeps raw memory: a subclass of
  `Array` that set `@size` read past its elements and died of signal 11.

- **The self-hosted compiler gives a variable a closure reads every type it
  is assigned after the closure is made.** `p = -> { x }; list.each { x =
  "s" }; p.call` read the string as the number `x` was. A program whose
  closure may meet a nil this way, `while line = gets; g.spawn {
  line.size } end`, is now refused: make the closure in a def that takes
  the variable. A copy beside it is no way out in a `while`, whose turns
  share one. The error says so wherever the variable stands: as an
  argument, an operand, a cast, or what a proc or a block answers, and not
  only where a method is called on it. The hosted compiler builds both, and
  the second can crash. A block the standard library runs before the call
  returns and keeps nowhere, `Mutex#lock`'s, reads the variable as it is
  there: `while (job = jobs.receive).is_a?(Int32); sums.lock { |l| l << job
  }; end` builds. So does a literal called where it is written,
  `-> { line.size }.call`.

- **What a turn of a `while` leaves in a variable is there in the next turn
  and behind the loop, in the self-hosted compiler.** A variable first
  assigned inside the loop was read there without the type an earlier turn or
  a `next` gave it, and the program printed a wrong value or died. It prints
  the value now, and `typeof` names its type. A program that calls a method
  such a value lacks is refused. The hosted compiler still reads it wrongly.

- **The self-hosted compiler reads a variable a condition assigned as what
  was assigned.** `if x.nil? && (x = compute)` panicked in its branch, and
  `if !x && (x = 'c')` read the character as a `Bool`. The hosted compiler
  still does. Where the branch runs, `x` is what was assigned and nothing it
  held before, so `x.size` after `!x && (x = "none")` compiles with
  `x : Int32 | String | Nil` too.

- **The self-hosted compiler keeps a kept block's parameters apart from the
  variables around it.** `b = "outer"; on { |(a, b)| ... }` left the
  block's `b` in the outer one; the hosted compiler still does. A kept
  block may have a splat parameter, `{ |first, *rest| ... }`, and a proc
  or a `defer` may read a class variable in a method that subclasses share.

- **A def written again replaces the first in the self-hosted compiler,
  whatever its parameters say.** With `x : Int32 | Array(Int32)`, `T | Nil`
  or `*x : Int32, k : Int32` the hosted compiler keeps running the first.

- **The self-hosted compiler starts a `@[ThreadLocal]` class variable on
  every thread.** `@@limit : Int32 = "12345".size` was worked out on the first
  thread alone, and any other thread read 0. The hosted compiler still does so.

- **`getter if : Int32` compiles with the self-hosted compiler.** A declared
  name could not be `if`, `unless`, `while`, `until` or `case`, in `getter`,
  `property`, `record` or a macro's arguments: "unexpected token ':'".

- **A call of a def that says `: Nil` answers nil where its block's `break` is
  not taken, in the self-hosted compiler.** `hit = (1..3).each { |i| break i if
  i > 20; i * 100 }` gave 300, what the block ended in, as if it had been found;
  with a `break` of another type it was a wrong value or a refusal.

- **The self-hosted compiler prints what a def's `{% puts %}` says once.** It
  printed it again for every time the def was typed. A macro's warning about a
  value that stands nowhere, `x.id.warning`, is told, and the warnings of a
  file that does not parse stand before its syntax error.

- **`TypeNode#class_vars`, `overrides?` and `has_inner_pointers?` are ported
  to the self-hosted compiler.** The first lists a type's class variables and
  those it inherits, with type and value.

- **The self-hosted compiler's errors name calls and classes as they are
  written.** A def called with named arguments was `double:a`, a struct under
  `G(Int32)` stood under `G(T)`, and a macro's message that ends a line left
  an empty one.

- **A Windows program whose threads start together no longer ends "out of
  memory" with memory free.** Two threads that each asked for their first
  heap arena could take each other's address 64 times running, once in
  many thousand starts. The self-hosted compiler met it too.

- **The self-hosted compiler keeps two files' private types of one name
  apart.** `private struct Item` in two files a program requires was one type
  with the fields of both, or was refused where both have a method of one
  name. The same holds for a private type beside a public one.

- **The self-hosted compiler keeps the type of a large abstract struct's
  value in a union.** Where an `if`, a `case`, a block or a `break` gives such
  a value (over 128 bytes) or an object, a number or nil, a call on it trapped
  or `is_a?` answered wrong.

- **A method of an abstract class that calls another by its bare name runs
  in the self-hosted compiler when the first object below the class is of a
  generic one made later.** `def size; name.size; end` ended the program with
  "can't execute `name`".

- **A `to_s` that calls itself through a wider type builds where a subclass
  adds nothing.** `def to_s` with `@next.to_s` in it and no result type,
  in a class with an empty subclass, was refused by the self-hosted
  compiler.

- **A large `StaticArray` that a program ends with, or that is nil in one
  branch, builds in the self-hosted compiler.** One of a megabyte took over
  3 GB to build and could give a program that crashed.

- **The self-hosted compiler gives each file its own top-level variables.**
  Two files whose top-level code used one name for a variable shared it once
  a proc, a kept block, a spawn or a `defer` closed over it: the proc one
  file kept printed what the other had written. Where the two had different
  types, or were declared with a type, the program was refused.

- **The self-hosted compiler gives the value of a branch beside a loop.**
  `x = if c; while ..; end; else make(7); end` read a random number where
  `make` returns a struct, a tuple or a union of them.

- **A struct of more than 128 bytes given back to its variable keeps its
  value with `--release` in the self-hosted compiler.** `row = ready? ? row :
  row` or `row = row || other` read zeros where the def had another large
  value: the optimizer put both in one place on the stack.

- **A variable assigned just before a `break` keeps that value after the call in
  the self-hosted compiler.** Where the block was yielded to from inside another
  block, and a proc beside the call closed over a variable assigned again, the
  variable was read as the type it had before: a String as a number.

- **A block that jumps out for the one type a variable has there starts its next
  turn right in the self-hosted compiler.** With `break if d.is_a?(String)` last
  in a block that swaps `d` with another variable, a block inside it read `d` as
  a String on the first turn, when it is nil: the program died or printed a wrong
  value, and some such programs were refused.

- **A block may answer with the value a loop is left with in the self-hosted
  compiler.** `work { |n| while true; break value; end }`, `value` narrowed
  around the block, was refused with "expected argument .. not Nil".

- **The self-hosted compiler reads a member of the call that ran.**
  `shape.pair[0]`, a tuple or a named tuple read straight off a call that
  subclasses or overloads answer, was read from the last one's result,
  whichever ran. `x = shape.pair; x[0]` was right.

- **A method called straight on what several classes' getters give reads the
  value in the self-hosted compiler.** `owner.side.to_s`, `owner.side == 3`,
  where one class's `side` is a number and another's is of another type, read
  the address of the number.

- **A module's value has the room of its widest includer in the self-hosted
  compiler.** Where an abstract struct includes the module, a value of one of
  its subclasses was stored in the room of the abstract struct, over what lies
  behind it: `holder.held = Wide.new(10)` wrote the next field.

- **`class` of a module's value works in the self-hosted compiler where one
  abstract class includes the module.** The program ended there.

- **The self-hosted compiler takes a def that returns a module's value and a
  value of a class that includes it.** Where the module had a struct and a
  class for includers, the def was refused by the IR verifier.

- **A proc written outside any class calls a def of a module the program
  extends in the self-hosted compiler.** `extend Greeting` and `-> { greet(2)
  }` was refused.

- **Code for a generic class that nothing instantiates compiles with the
  self-hosted compiler.** `shape.side * 3 if shape.is_a?(Tile)` in a program
  with no `Tile` was refused with "undefined method '*' for T".

- **The self-hosted compiler reads a getter of a value narrowed to a generic
  class with one instance.** `shape.side if shape.is_a?(Tile)` ended it with
  "llvm_struct_type of Tile is not ported yet".

- **A proc in an instance variable's initializer shares the initializer's
  locals in the self-hosted compiler.** `@n : Int32 = (x = 3; f = -> { x += 1
  }; f.call; x)` was 3, and the proc wrote a variable of its own.

- **The self-hosted compiler takes a local of more than one type in an
  initializer.** `N = (y = 1; y = "s" if ready?; y.to_s)`, in a constant, a
  class or instance variable or a `fun`, was refused as not ported.

- **The self-hosted compiler builds a function of more than 21,000 blocks.**
  It stopped with "arithmetic overflow", which named no place. A basic block
  of 100,000 instructions or more was refused as wrong IR.

- **The self-hosted compiler keeps a loop variable that only a rescue reads
  (x86_64 Windows).** Where the loop writes it after the call that raises,
  its register was taken for free ahead of the loop, and the rescue read
  another value. No program built from iyi source is known to have had this.

- **`Pointer(Void)#realloc` compiles with the self-hosted compiler.** It
  ended the compiler with "a void has no size"; the count is in bytes.

- **The self-hosted compiler gives a task group its tasks' answers.** A group
  whose block holds macro code answered one task too few and dropped the
  tasks' errors, and one that holds a task with a group of its own under the
  same name answered that task's handle.

- **The self-hosted compiler hands a macro its arguments as they are
  written.** A parameter with a default after the splat took the last
  argument, `{{*args}}` was written out as `*args`, a call that names the
  parameter after `**` gave it the named tuple, and `{{ yield a, b }}` was
  refused. `id(1)` and the like, which take nothing, are refused.

- **`iyi fix` and `.iyimod` artifacts of the self-hosted compiler keep
  letters beyond ASCII.** An `@[Unsafe]` mark written above a line that
  begins with `ç` replaced the letter by `Ã`. A module with a type or a
  field such as `Çay` was written as `Ãay` into its artifact, which nothing
  could be compiled against, and a named tuple's key that begins with a
  capital or stands in quotes was taken for a type there. An error's caret,
  hints and long calls are told in characters.

- **`iyi lsp` renames a def where its name is.** Where a call leaves out a
  default, fills a splat or names an argument, the self-hosted server wrote
  the new name over the `def` as well, as the hosted one does, and a
  setter's over its `=`. Hover, completion after a dot, signature help and
  rename find names beyond ASCII. What has no name of its own to change, an
  operator or the `red?` of an enum's member, is refused.

- **A macro of the self-hosted compiler resolves an alias of a generic type.**
  `alias Rows = Array(Int32)` was an undefined constant to `resolve`, and an
  alias of a proc was `Proc(*T, R)`.

- **A range in a macro of the self-hosted compiler is the code written.** Its
  ends are evaluated where something walks it or cuts by it, as the hosted
  compiler does: `{{(first..last).stringify}}` printed the numbers, and `0..n`
  kept before `n` got its value ended at the old one.

- **A macro of the self-hosted compiler asks a value's type what it is.**
  Where `T` is a class with subclasses, `T.has_method?`, `T.annotation` and
  the values of `T.instance_vars` answered for the class alone, so `{% if
  T.has_method?("x") %}` took the other branch than with the hosted compiler.
  The methods, superclass and ancestors of the class of a union or of a
  generic's instance are the hosted ones, and none is refused.

- **Macros of the self-hosted compiler read the program's own node.**
  `@top_level` answers `methods`, `has_method?`, `constant` and its other
  questions, `type_vars` those of a named tuple, a proc, a pointer and a
  static array, and `debug` prints the expansion formatted.

- **The self-hosted compiler runs a macro on a list once.** What a macro
  appended to a list of its call or block at the top level was there twice.
  `resolve?` is no longer nil for a generic of the program, `resolve` takes
  `T.class` and `T -> U`, an instance answers `type_vars` and `instance` as
  itself, and the `id` of `f(a: 1)` is `f`. A def a macro writes out again
  keeps a block it never reads, and one written in `{% verbatim do %}` has
  no line breaks of its own around `{{ }}`. Names and text outside ASCII
  are no longer cut short: `gsub` with a block, a setter a macro writes
  again, `in .éa?`, and `é_test.iyi`, which `iyi test` passed over.

- **The self-hosted compiler finds the macro a call names.** `::name` took
  the enclosing type's macro, a type's body ran the top level's where the
  type has a method of that name, a macro that writes `i += 1` for a local
  of the file was refused, and a macro's parameters were locals of the code
  after it.

- **A parameter's default may hold any expression with the self-hosted
  compiler.** `a < b < c`, `||=`, `until`, a block that unpacks and `yield`
  were refused there, and inside a `typeof` within a type.

- **The self-hosted compiler reads what stands between brackets as a
  call's arguments.** `x[&block]` dropped the block, and `x[- 1]` was
  refused.

- **The self-hosted compiler types a value held as a module again when a
  generic class that includes the module got another instance.** A method that
  takes the generic class, called before and after, ran the first call's code
  for both: with `Cell(Int32)` made first, a `Cell(Char)`'s `'c'` read 99.

- **`self` in what a def with a default argument takes is the class that
  wrote the def in the self-hosted compiler.** Of `m(x : self, y = 1)` and
  `m(x : Base, y = 1)`, a subclass's call or a `super` that leaves `y` out
  ran the second one, or was refused where there is no second one.

- **A class answers an abstract def that takes `self` with one that takes
  `self` in the self-hosted compiler.** `abstract def same?(other : self)` and
  `def same?(other : self)` in the subclass was "must be implemented by ..",
  as `Union(A, B)` for `A | B` was. In a generic class, and where the
  parameter is a `_` or an `Array(_)`, it was refused as not ported.

- **The self-hosted compiler reads a number a class gives its generic
  superclass.** `W` in a def of `class Row < Grid(Char, 6)` was a type named 6.

- **Overloads stand in the hosted order in the self-hosted compiler** where one
  takes the class's own `G(T)`, a class method takes a subclass's `H(T)`, one
  takes `_` beside `self`, or one is written again in front of a wider one.

- **The self-hosted compiler binds a free variable to the first type of a
  module's includers by name, not to the first one made.** `f(x : C(T))` given
  a value held as a module took another overload for some of its classes.

- **The self-hosted compiler refuses what is wrong in a branch a test rules
  out also where a later write widens a variable declared above it.** `if s =
  scope.is_a?(Leaf)` and then `s.parent`, with `scope : Tree? = ..` assigned
  below, was built. So was a def that answers another type than it declares,
  when its only call stood in a proc in such a branch.

- **A block whose value a proc gives is not refused in a branch that no value
  reaches yet, in the self-hosted compiler.** The variable the proc reads may
  get its type from a later assignment of the loop.

- **What a block gives back is of every type a declared variable had when it
  was read in the self-hosted compiler.** `[1, 2].map { |b| first }`, with
  `first` read before a later assignment gave its source another type, was
  refused.

- **A block of a loop reads a variable with every type the loop gives it in
  the self-hosted compiler, also in a def with a proc.** The block could keep
  the first type and read a nil as a String.

- **A proc made in a block that writes the variable it holds afterwards knows
  every type the variable is given in the self-hosted compiler.** One given
  in a later block was missing, and reading it crashed.

- **A `defer` whose block or branch closed before a later block writes the
  variable it reads builds with the self-hosted compiler.** The compiler said
  the variable was captured and assigned again.

- **The self-hosted compiler takes a def whose parameter names a type only the
  program's own file imports, as the hosted one does.** It said
  "undefined constant"; where the name does need an import of its own, the
  compiler now names the module to import.

- **A class no longer goes in front of an instance it does not include in
  the self-hosted compiler.** With `show(x : Source(T))`,
  `show(x : Source(String))` and `show(x : Ints)`, where `Ints` includes
  `Source(Int32)`, the last def was called for the first.

- **A class goes in front of a module it includes with its own type
  parameters in the self-hosted compiler.** `m(x : Shelf(T))` was taken over
  `m(x : Box)` in a `Box(T)` that includes `Shelf(T)`.

- **A cleanup may test a variable of one type that a proc holds.** The
  self-hosted compiler refused it.

- **An argument given by name binds a free variable in the self-hosted
  compiler as one in its place does.** `kind(x: a)` with `a` one of two
  classes took the def for the rest instead of `x : T.class`.

- **The self-hosted compiler leaves the uncalled defs of a required file
  alone, as the hosted one does.** A file a `require` loads that has an
  `import` of its own had them typed, and what is wrong in them refused.

- **An error in a block that reads a variable a closure holds is told by the
  self-hosted compiler where it is.** `map { |x| count + x }`, `count` a
  String after it was a number, said "undefined constant U" in the library.

- **The self-hosted compiler builds a `defer` that reads a variable a block
  has one of its own of.** `defer puts v` beside `each { |(a, v)| ... }` was
  refused.

- **A heredoc's name may be one letter or lie outside ASCII with the
  self-hosted compiler.** `<<-A` in a macro ended at the next `A`, and
  `<<-é` never ended.

- **A proc written with an alias of a class takes and gives any class below
  it (self-hosted compiler).** With `alias Any = Shape` and a field
  `@gives : -> Any`, `@gives.call.sides` called the method of `Shape` for a
  `Square`.

- **A kept block may answer a class by its alias (self-hosted compiler).**
  With `alias Any = Shape` and `&b : -> Any`, a `Square` was refused, or taken
  for a `Shape`: its own methods were not called.

- **A generic module may be included twice with other arguments (self-hosted
  compiler).** With `include Has(Int32)` and `include Has(String)`, a def of
  `Has(T)` that took an `Int32` read `T` as `String`: `y.is_a?(T)`,
  `sizeof(T)` and `typeof([] of T)` were of the wrong type.

- **What a class extends is read at the arguments of that class (self-hosted
  compiler).** With `class Base(T)`, `extend Maker(T)` in it and
  `class Down(T) < Base(Array(T))`, `Down(Int32).take([1])` read `Maker`'s `T`
  as `Int32`. An `extend` written a second time counted as another one, and
  what a generic module extends was not found.

- **A local may hold the class object of a generic class, then of one below
  it (self-hosted compiler).** `kind = Box(Int32)`, then `kind = Wide(Int32)`,
  was refused, and so was a class method that reads `T` called on it.

- **`responds_to?` tells which class methods one of several class objects has
  (self-hosted compiler).** With `kind = few ? Low : Up`, `kind.responds_to?(:put)`
  was false for a `def self.put` in `Up`, and the `if` took the other branch.

- **One of several class objects of a generic hierarchy makes its objects
  (self-hosted compiler).** `kind = few ? Low(Int32) : Up(Int32)`, then
  `kind.new(4)` or a class method that takes a `T`, was refused, and so was
  `Low(Int32)` given to a variable written `Up(Int32).class`.

- **A name in the arguments of an `include`, an `extend` or a superclass is
  the type it names in that place (self-hosted compiler).** In a class with a
  `Row` of its own, `include Has(Array(Row))` and `extend Has(Row)` took the
  `Row` outside the class if there was one, and were refused if not. A `Row`
  declared further down in the class around it no longer takes the name either.

- **A module included again in other words is the one that is there
  (self-hosted compiler).** `include Has(Key); include Has(Int32); include
  Has(Same)` with `alias Same = Key` put `Has(Key)` before `Has(Int32)`, and
  a method both have was the other one's.

- **`@@rows : Array(Row)? = nil` may stand above `class Row` (self-hosted
  compiler).** It was "undefined constant Row".

- **Class methods of a generic module can be called by its bare name, and can
  call `super` (self-hosted compiler).** `Lifted.who` for a `module Lifted(T)`
  and `super` in its `def self.who` were "not ported".

- **A class method of a generic class or module can call its macros
  (self-hosted compiler).** In `class A(T)`, `def self.name; tag; end` with
  `macro tag` beside it was "undefined local variable or method 'tag' for
  A(Int32).class".

- **`parse_type("T?")` in macro code of a generic type reads what `T` is
  (self-hosted compiler).** In `Box(Int32)`, `parse_type("T?").resolve` was
  `(T | Nil)`, so a comparison with `Int32?` was false and an `{% if %}` took
  the other branch; so were `T | String` and `Array(T?)`. `parse_type("Shape?")`
  now lists `Shape`, not `Shape+`, among its `union_types`.

- **`@type.ancestors` names what a generic module includes (self-hosted
  compiler).** With `include Sorted(Int32)` in a class and `include Plain` in
  `Sorted(T)`, `Plain` was missing.

- **A macro one module imports answers calls there, not in every module
  (self-hosted compiler).** With `import web::*` in one module, a call of
  `render` in any other ran the macro of `web` in place of the `def render`
  that module has or imports. A macro is seen in the type or module whose
  import brought it and in what is in it; in the whole program where a file
  with no `module` header imports it. There it goes before a def of the
  module, also in the module's own defs, as in the old compiler.

- **A constant does not take the place of a type parameter of its name
  (self-hosted compiler).** With `U = 9` in a program, `["a"].map { ... }`
  ended in "expected argument #1 to 'Array(9)#<<' to be 9": the list of a def
  with `forall U` was made of the constant. `T = 5` broke `g.spawn` so.

- **`super` in a def of a module a class extends goes on to the next one
  (self-hosted compiler).** With `extend Base` and `extend Loud`, `super` in
  `Loud`'s `who` was refused as "not ported", and in a module that extends
  another too.

- **What an exported type includes is kept in its module's artifact
  (self-hosted compiler).** Built from the artifact, `value.is_a?(Worded)`
  in a body of the module was false for a class that includes `Worded`, and a
  def that takes a `Worded` refused it.

- **A type read from a module's artifact has its includes in the order
  written (self-hosted compiler).** Of a class with `include First` and
  `include Second`, both with a `def word`, a build from the artifact called
  the one of `First`, and from source, as it should, the one of `Second`.

- **A Float32 literal given to a Float64 parameter has the value of that
  single (self-hosted compiler).** `wide(0.1_f32)` with
  `def wide(x : Float64)` got 0.1 instead of 0.10000000149011612.

- **A kept block of a generic class answers a list of any class below the
  one it is written with (self-hosted compiler).** In `class Keeper(T)`,
  `&b : -> Array(Shape)` was a list of `Shape` alone: `b.call[0].sides` called
  the method of `Shape` for a `Square`.

- **A module's class variable holds what its class's children are
  (self-hosted compiler).** With `@@shape : Shape = Shape.new` in a file
  another one imports, `@@shape = Square.new` was kept and
  `@@shape.sides` still called the method of `Shape`. One declared with an
  alias of a generic type, `@@table : Table`, was refused.

- **A kept block's own local is no local of the method behind a `defer`
  (self-hosted compiler).** With `defer once { ... }` before
  `kept { x = 1 }`, a later `once { x = "s" }` set the method's `x`, and
  `puts x.inspect` printed `"s"` for a local nothing had set.

- **A `lib` may bind more of LLVM's intrinsics (self-hosted compiler).** The
  larger and smaller of two integers, saturating sums, the operations that
  tell whether they overflowed (`: {Int32, Bool}`), `abs`, `bitreverse`,
  `powi`, `fmuladd`, `minimum`, `maximum` and the bit intrinsics of 128 bits
  were refused. `sin`, `exp`, `pow` and their like are calls into libm, as
  before: such a lib says `@[Link("m")]`.

- **Any object with a `to_unsafe` may be given to C (self-hosted
  compiler).** An array, an object of a generic class, one of several
  classes, and one whose `to_unsafe` declares no type were refused as
  arguments of a `fun`, and every object was as the value of a C struct's
  field: `stream.next_in = text` stores the text's address. As before, a
  struct's field does not keep the object alive: hold it for as long as C
  reads it.

- **`UInt8[sizeof(Point)]` builds with the self-hosted compiler.** A type
  argument may be the `sizeof`, `alignof` or `instance_sizeof` of any type
  whose size is known, where only a number's or a pointer's was taken.

- **`include Ints`, with `alias Ints = Source(Int32)`, builds with the
  self-hosted compiler.** `include`, `extend` and a superclass may be an
  alias of a generic instance, and overloads whose parameters are aliases may
  differ in a computed size, in a splat's arguments, in `Array(Int32).class`
  and in a generic module one class includes twice.

- **`macro finished` may be written in an enum and in a trait** (self-hosted
  compiler).

- **A C struct may include a struct of another `lib`** (self-hosted
  compiler). Its fields keep the types that lib names.

- **A method may `yield` to one block with several scopes when no call of
  the block is a scope's** (self-hosted compiler). Where one is, the refusal
  says to yield the scope as a parameter.

- **`TypeNode#superclass`, `type_vars` and `instance_vars` answer for more
  types, and `includers` in the order written (self-hosted compiler).** A
  superclass that is a generic instance and the variables of a module that
  has none were refused, and the types that include `Source(Int32)` were
  listed the last one first, or left out where they are instances of a
  generic class: those are refused by name.

- **The code behind a `defer` reads what the cleanup wrote (self-hosted
  compiler).** After `defer x = ["s"]` with `x = [7]` before it, the next
  turn of a block printed an address as a number, and a read right behind it
  was refused. `typeof(x)` there is the type `x` has.

- **A name an `&&` is the first to set keeps its nil (self-hosted
  compiler).** Behind `i < 2 && ((x = y).is_a?(Int32) || i == 0)`, with `y`
  nil, `x` was read as an Int32: `x.inspect` printed 0, or the program
  stopped. The hosted compiler still does. Such a name is tested before it is
  used as what is not nil, as any other: `i < 2 && (x = y)` tests it.

- **A closure's variable may be left unassigned on a path (self-hosted
  compiler).** With `x = 1 if k > 0`, a block or proc that reads `x`, and
  `x ||= 2` in a loop behind it, the build was refused as "not ported".
  So was a variable that a `defer` tests and a proc also closes over, and
  `x = 5; return` behind a proc of such an `x`.

- **A module with a trait that is not `pub` can be built from its artifact
  (self-hosted compiler).** The artifact said `private trait`, which no
  compiler reads: "can't apply visibility modifier".

- **A task may call a def of `Proc` that calls the proc (self-hosted
  compiler).** `def told` with `call` in it, in a reopened `struct Proc`, was
  refused in a `spawn` as "spawn classification is not ported".

- **A proc literal may be written to answer a module (self-hosted
  compiler).** `->(k : Int32) : Told { k == 0 ? One.new : Two.new }` was
  refused as "expected Proc to return Told, not (One | Two)".

- **`new` runs the `initialize` that takes the names it is given
  (self-hosted compiler).** With `initialize(*b)` and
  `initialize(a : Int32, **o)`, `Open.new(a: 1)` ran the first.

- **A module's own def and an import's of one name are both called
  (self-hosted compiler).** With `import app/base::{f}` and a `def f` of the
  module's own, a call only the import's `f` takes was refused.

- **A task may hold a loop that its argument never enters (self-hosted
  compiler).** `while x.is_a?(Int32) && i < 3` in a `spawn` of a def called
  with a `String` was refused as "spawn classification is not ported".

- **A pointer to a local of a class is a pointer to its hierarchy
  (self-hosted compiler).** In a loop or a list, `pointerof(one)` with
  `one = Shape.new` and `pointerof(two)`, where `two` may be a `Square`,
  were one type and `x.value.sides` called the method of `Shape` for both.
  A `Square` may now be written through such a pointer, and is what the
  local's name gives after it: that was refused.

- **The self-hosted compiler's cache no longer grows with every new output
  name.** Each `-o` kept a record and a lock file for good, 12 KB a name;
  the 256 outputs built last keep theirs.

- **The self-hosted compiler no longer refuses a `defer` around some calls
  on Windows.** `g.spawn { defer puts "end"; go(n) }`, where `go` raises by
  a cast alone, and a `defer` in a def that calls one whose block is never
  yielded to stopped the build with "a call to the def go inside an MSVC
  handler's body". A call whose raising is not known is now made as one
  that may raise. `std_process_exercise`, `std_signal_exercise` and
  `std_tuple_exercise` build for Windows.

- **A Bool passed to a C function on arm64 macOS keeps its value.** In a
  program of the self-hosted compiler, one passed in a branch and read
  again after it was read from a register that only the branch had written.

- **An `Int128` or `UInt128` converts to a float on arm64 macOS and
  Windows.** The self-hosted compiler refused it there, and with it
  programs that divide such a number or compare it with a `Float64`.

- **`Math.fma` builds on arm64 macOS** with the self-hosted compiler, and
  with it what uses it in `std/math` and `std/complex`.

- **The self-hosted compiler adds to an atomic float.** The atomic
  primitives add to, subtract from, swap and compare a `Float32` or
  `Float64`; it lowered none of them for x86_64.

- **The self-hosted compiler passes C structs and unions by value.** To a
  lib's functions, to a program's own `fun`, through a proc that C calls or
  that holds a C function, and as external variables, by the rules clang
  has for x86_64 Linux, x86_64 Windows and arm64 macOS. It refused them.

- **A negative `Int8` or `Int16` reaches C as it is.** The self-hosted
  compiler left what lies above the number in its register, and a C function
  that clang compiled read -3 as 253. An `Int128` through a proc is C's on
  Windows too.

- **A C function that returns a large struct writes it where the caller
  asked on arm64 macOS.** With an argument on the stack beside it, the
  self-hosted compiler reused the register that holds that address before
  the call, and the program crashed or wrote elsewhere.

- **A packed C struct has room for all of its last field.** Where that
  field is a struct that ends in padding, the self-hosted compiler left the
  padding out, so a C function read an array of such structs, and the
  arguments after one on the stack, at other places than they were written.

- **A C function of more than eight arguments gets them on arm64 macOS.**
  The self-hosted compiler wrote each one past the registers eight bytes
  from the last; Apple's convention gives an `Int32` four and a `Bool` one,
  so the callee read others. A thread-local's address passed after another
  argument no longer replaces it either.

- **The self-hosted compiler places what a generated `new` does where the
  `initialize` is written.** A module whose `initialize(@p : Pointer(Int32))`
  needs `@[Unsafe]` was refused at the parameter, a generic made over a
  `Pointer` was not refused, and `UInt64x2.new(1_u64)` counted arguments
  where hosted finds no method.

- **A wrong program ends in its errors in the self-hosted compiler.** One
  with a mistake in a visitor class ran for minutes and past 9 GB: defs that
  call one another without a declared type were typed twice as often for each
  def of the ring, a def that failed was typed again by every loop on the way
  to it, and a program with a closed over variable was compiled again from
  its source for an error that had nothing to do with it.

- **A class with subclasses calls its own method in the self-hosted
  compiler, whatever the program has of the same name.** A call written
  without a receiver ran the program's def for every subclass that did not
  define the method itself: a class with a `puts` of its own printed to the
  terminal from its other methods as soon as it had a subclass. Such a call
  now asks the class, its subclasses and then the scope around it, as the
  hosted compiler does: the file's private defs before the program's, with a
  number literal cast if need be, and also where the class takes only some
  of an argument's types. One that goes to several functions of a file with a
  `module` header is no longer refused, nor one of a name a file has a
  private def of that takes only some of the argument's types.

- **A def takes a module's value in the self-hosted compiler where an
  abstract class includes the module.** `def weigh(thing : Cube)` was
  refused a value typed as the module, though every value it can have is a
  subclass the def takes.

- **A recursion through a block with a free type builds in the self-hosted
  compiler.** `synchronize { visit(child) }` in an untyped `visit`, with
  `def synchronize(& : -> T) : T forall T`, stopped with "undefined constant
  T".

- **A macro in the self-hosted compiler compares types with type
  arguments.** `{% if T == Array(String) %}` was false for a `T` that is
  `Array(String)`, and so for a `Hash`, a tuple, a nilable type and an alias
  that names itself: the branch after it was compiled. `Array(Int32).resolve
  <= Array(String).resolve` was true. A macro may also write a generic type
  of the program's own there.

- **The self-hosted compiler no longer refuses some spawns below a recursion.**
  A def with a default argument that is called with it and without it in one
  recursion left a body of an earlier pass in the program, and a spawn in it
  stopped the build with "spawn classification of ... is not ported".

- **A type that grows without end is refused in the self-hosted
  compiler.** `a = [a]` in a loop, a hash that holds itself in a block, a
  proc that wraps the variable it closes over, and defs that return one
  another's values in arrays or tuples are "too nested", as they are in the
  hosted compiler. They ran out of memory or time, and a block that did not
  settle was compiled with the types of its last pass.

- **A mistake in a block is told where it is in the self-hosted compiler
  when the block was to give a `forall` variable its type.** In a loop the
  error was "undefined constant R", at the method in the library.

- **The self-hosted compiler's memory does not depend on how busy the
  machine is.** The compiler's own source took 5.4 to 5.7 GB without
  `--release`, and up to 8.8 when a collection fell into the lowering; it
  takes 4.3 to 4.5. An iyi-web program built with `--release` took 0.82 to
  1.25 GB and takes 0.79.

- **The self-hosted compiler says when a method does not implement an
  abstract def for a generic or a tuple parameter.** `def pick(client :
  Array(Int32))` where the abstract def takes a `String` was "not ported:
  whether ... implements", and so was a parameter type with a typing error in
  its name and one that takes any instance of a generic, which is right.

- **The self-hosted compiler refuses a type that takes no arguments and is
  written with some.** `getter title : String(UInt8)` was read as `String`,
  and so was an instance or class variable, a local and a return type.

- **A derive macro in the self-hosted compiler can ask for the defs it
  wrote itself.** `{% unless @type.methods.any? { |m| m.name == "link" }
  %}` further down in the same derive was refused, or the def it guards
  was left out.

- **The self-hosted compiler writes a macro's block body back as code that
  parses.** `got = x == 0 ? [] of Int32 : load(x)!` in a block a macro
  places with `{{ block.body }}` was refused with "unexpected token:
  =". `case`, `select`, `nil?` and operands over several lines print as
  the hosted compiler prints them.

- **A macro in the self-hosted compiler can ask a parameter's type
  whether it is nilable.** `a.restriction.resolve.nilable?` with `name :
  String?` or `tags : Array(String)` was refused with "macro method
  'TypeNode#nilable?' is not ported".

- **The self-hosted compiler keeps the names of a destructured block
  parameter inside the block.** `rows.each_with_index { |(a, b), i| ... }`
  beside a variable `a` wrote the row's value into that variable, or was
  refused when the types differed; the block has an `a` of its own.

- **A def in the self-hosted compiler may yield values of different types
  to one block and use what each yield answers.** `a = yield 1; b = yield
  "s"` with `{ |x| x }` was refused with "union into a non-mixed target",
  `show(yield 1)` ran the overload of the first value alone, and what such
  a block assigned, returned or broke with was typed once for each yield
  (`Array(Int32) | Array(Int32 | String)`). A `return [x]` in a loop that
  widens `x` had the same extra types. So had a block's parameter where the
  yielded value widens in a loop or by a later line.

- **A def with `*rest : V` called by name in the self-hosted compiler.**
  `def go(a = 1, *rest : V) forall V` was no match for `go(a: 3)`: the
  superclass's `go` ran instead, or the call was refused.

- **Restrictions few programs write choose the right overload in the self-hosted
  compiler.** An argument typed by a recursive alias (`alias Tree = Hash(String,
  Tree) | String | Nil`, given `{"a" => "b"}`) or a nil for `Union(List(T), Nil)`
  took another overload. `Union(T, String)` joined what it does not take into
  `T`, an alias of a generic (`alias List = Array`, `x : List(T)`) bound no
  variable, and a value held as a lib's `type` had no `typeof` and no place in a
  union.
  A def that takes `Union(Int32, String)` ran before a later one that takes
  `Int32`, and `Box.new(tree)` named the alias where it holds the union.

- **A value of a lib's `type` keeps its type in the self-hosted compiler.**
  With `type Num = Int32`, `n.class`, `typeof(n + 1)` and the overload chosen
  for `n + 1` were those of an `Int32`. `n.to_s`, `n.to_i64`, a method of
  `Num?`, and the fields of a struct with a `type` of its own were refused. A
  parameter written `Int32*` takes no value of `type Ptr = Int32*`, as in the
  shipped compiler; one written `Ptr` does.

- **A variable after a `defer` in the self-hosted compiler.** Where the
  cleanup loops or gives a block to a call, `typeof(v)` after the `defer`'s
  scope lacked the types `v` had held on the way. A call that answers its
  block's value, in a `while` whose condition leaves `v` no type, was refused.

- **A `rescue` or `ensure` in an untyped def nothing calls is no error in the
  self-hosted compiler**, as in the shipped one, and one written after an
  expression is told at its keyword. A class may declare an instance
  variable again with another type.

- **What the self-hosted compiler says of a wrong program.** An error in a
  block that also closes over a variable it assigns (`group do |g| ... n +=
  1 ... end`) was told as `undefined constant U` at the def the block is
  given to; `@b : Int32 = @a + 1` and `puts @a` in a class's body ended in
  `BUG: instance variable @a is read with no self`; and type arguments given
  to a type that takes none (`@rows : Array(Row(Int32))`), or a class that
  writes its parent's type parameter (`class Pair(T) < Cell(E | T)`), were
  taken. `pair(a: 1, b: wide)` of an `a : T, b : T` was refused as not
  ported, and a block's written output (`-> Int32?`) was told as its type. A
  `super` or `previous_def` nothing takes, and a call with a splat, marked
  another place or named another reason. All are told as the shipped compiler
  tells them.

- **An `if` branch that ends in `while true`, or inside a value
  (`{1, return}`), in the self-hosted compiler.** What the branch gave a
  variable was left out of its type after the `if`: `typeof(x)` said `Int32` where the shipped compiler says
  `Int32 | String`.

- **A tuple read by a range in the self-hosted compiler.** `"#{t[1..]}"`,
  `[t[1..]]` and a `when` branch with `t[1..]` were refused as an index of
  the wrong type, and a constant range (`R = 0..1`, `t[R]`) built a program
  that crashed.

- **Proc literals in the self-hosted compiler.** A parameter with the name of
  a local declared with a type (`x : Int32? = 1; ->(x : String) { x = "b" +
  x }`) was held to that type, and a `typeof` in a literal's types was
  refused. `->(n : Number) { n }` was taken and is refused, as in the shipped
  one.

- **Numbers beside a type parameter in the self-hosted compiler.**
  `Pair.new(1, 2_i64)` of a `class Pair(T)` with two `T`s was refused, and
  so was a number next to an array of a union, `f(1, [n])` for `x : T, y :
  Array(T)`.

- **The self-hosted compiler takes a tuple apart for a block kept as a
  proc.** `Iterator.of(pairs).map { |k, v| ... }` and any block given to a
  `&block : {A, B} -> C` parameter were refused with "read before assignment
  to local variable", and a splat parameter of one was not ported.

- **The self-hosted compiler gives `typeof` of what never returns.**
  `typeof(raise "...")`, and of a method that ends every path in `raise` or
  `exit`, was refused with "NoReturn doesn't have a metaclass".

- **The self-hosted compiler keeps the arguments of `&.abs` apart where a
  block takes several.** `xs.sort(&.abs)` in a file with another `&.` call
  before it gave the proc two arguments of one name: refused by the
  verifier where their types differ from what the body reads.

- **The self-hosted compiler builds a lib that binds LLVM's bit
  intrinsics.** `fun trailing = "llvm.cttz.i64"(...)`, and `ctlz`,
  `ctpop`, `bswap`, `fshl` and `fshr` of 8 to 64 bits, were refused with
  "intrinsic cttz is not lowered for x86_64 yet".

- **The self-hosted compiler lets an `initialize` call a def whose default
  reads `self`.** `@tabs = default_tabs`, with `def default_tabs(cols :
  Int32 = self.cols)`, was refused with "instance variable '@tabs' must be
  Slice(Bool), not Nil".

- **The self-hosted compiler takes an instance variable's type through an
  alias.** `@storage = Bytes.new(1024)`, `Bytes` being `Slice(UInt8)`, gave
  the variable the alias for its type, and reading `@storage.size` was
  refused; `@data = Bytes.of(text)` could not be inferred. A default
  `values : Array(DBValue) = [] of DBValue` was refused with "can't
  restrict" when the alias holds arrays of itself.

- **The self-hosted compiler refuses a parallel unit that reaches state
  other threads change.** A handler of `Server.serve` on several workers,
  or a `spawn(unit: :new)`, that calls a def reading a `Set` or `Hash`
  constant or class variable compiled and raced; hosted refuses it, with
  the way the block reaches the state. A state with a `@[SafeReach]` claim
  is reached as before.

- **The self-hosted compiler builds a table of procs that use blocks.**
  `OPS = {"sum" => ->(list : Array(Int32)) : Int32 { ... list.each { |x|
  ... } ... }}`, a constant or class variable whose first value holds a
  proc with a block that a def keeps, was refused with "a local of the
  enclosing code without closure facts".

- **The self-hosted compiler refuses an exported def without its types.**
  `pub def total(numbers : Array(Int32))` in a module file compiled; hosted
  asks for the return type, and for each parameter's, where the def is
  written.

- **The self-hosted compiler accepts a def whose parameter is written with
  a type no variable holds.** `def attr(value : Number | String | Nil)` with
  a return type was refused with "can't use Number in unions yet" though the
  calls give it `Int32` and `Float64`; `{Number, Int32}`,
  `Tuple(Number, Number)? = nil`, `Number*` and `Hash(String, Int | String)`
  were as well.

- **The self-hosted compiler passes a proc of any result where
  `Proc(Int32, Nil)` is asked for.** `->(n : Int32) { list << n }` was
  refused with "expected argument #1 ... to be Proc(Int32, Nil), not
  Proc(Int32, Array(Int32))". Written `Int32 -> Nil`, the parameter takes
  only a proc that returns nil, and `-> Animal` takes a proc of a subclass
  as it is.

- **The self-hosted compiler splats a tuple in a yield and into a block's
  parameters.** `yield *pair` and `{ |first, *rest| ... }` were refused by
  name.

- **The self-hosted compiler answers what a macro asks of an instance
  variable's type.** `ivar.type.union_types`, `type_vars`, `has_method?`,
  `name(generic_args: false)` and `instance_vars`, and `instance_vars` of a
  type the macro names (`Point.instance_vars`, `@type.superclass`,
  `@type.instance`), were refused by name.

- **The self-hosted compiler tests a module's value against a generic class
  with subclasses.** `x.is_a?(Shelf)`, `x` a module that `Shelf(T)`
  includes and `Capped(T) < Shelf(T)`, ended the compiler. `Pick(Animal.class)`,
  a class as the argument of a generic with an abstract def, was refused, as
  was `Rule(Array(Int32).class)`.

- **The self-hosted compiler leaves a free variable only what the types
  beside it do not take, also when an import names them.** A def with
  `value : T | Bad`, `Bad` brought in by the def's own file, bound `T` to
  the union with `Bad` in it, and the call was refused or answered the
  wrong type.

- **The self-hosted compiler types a def that keeps its block once when it
  calls itself with other blocks.** `def step(n, &rest : Int32 -> Bool)`
  that calls `step(n - 1) { ... }` in its body was refused with
  "instantiation depth exceeded", and a backtracking matcher written that
  way kept the compiler busy without an end.

- **The self-hosted compiler keeps a captured block's parameter apart from
  a variable of its name.** Given a value of another type in a block inside,
  beside a `b` around both, `keep(3) { |b| list.each { |z| b = z } }` was
  refused with "assign String to Int32".

- **The self-hosted compiler lets a proc give a block's parameter another
  type.** `list.each { |a| change = -> { a = [1]; a } ... }` was refused with
  "hosted types every read of it as ...", as was a block that reads a
  variable whose name a block in it uses for a parameter of another type.

- **The self-hosted compiler no longer gives a variable the type of a block
  parameter of its name after `next`.** `rows.each { |row| row.map { |k, a|
  next 0 if k == "x"; ... } }` with an `a` around it was refused where that
  `a` was read next ("downcast ... not ported"), or its `typeof` was wrong.

- **The self-hosted compiler builds a program that imports `std/symbol`
  alone.** A def a program or a module adds to `Int32`, `Bool`, `Symbol` or
  another primitive type was typed even when nothing calls it, and
  `Symbol.quote_for_named_argument(io, name)` read an `IyiIO#<<` only
  `std/io` declares. That method now prints to the `io` it is given with no
  other import.

- **The self-hosted compiler takes a proc literal with `&` where the method
  yields.** `list.each(&->(x : Int32) { total += x })` was refused with
  "proc literal reads total, a local of the enclosing code without closure
  facts" whenever the literal read a variable around it.

- **The self-hosted compiler calls a primitive method by its argument's
  name.** `x.fdiv(other: 2.5)` was refused with "a primitive called with
  named arguments".

- **The self-hosted compiler takes a range as a tuple's index.** `pair[0..1]`
  and `t[-2..]` were refused with "primitive tuple_indexer_known_index
  without a declared return type".

- **The self-hosted compiler indexes a value that is a tuple or something
  else.** `v[0]`, where `v` is `{Int32, String} | Array(Int32)` or a named
  tuple beside a hash, was refused with "a dispatched primitive def [] on
  Tuple(Int32, String) requires AST operands".

- **The self-hosted compiler takes a tuple apart for a block whose def
  answers what the block does.** `pairs.map { |k, v| v }` on an array of
  tuples was refused with "read before assignment to local variable 'v'",
  and `{ |k, v| k }` with "expected block to return Tuple(...)": the block
  of a def with `& : T -> U` is typed before the def's body, and there the
  first parameter took the whole tuple.

- **The self-hosted compiler computes the numbers of macro code as hosted
  does.** `{{ 7 / 2 }}` is `3.5` (it was `3`), `{{ 1.5 + 2 }}` is `3.5`
  (`2.0`), `{{ 1.5 > 1.2 }}` is true, `{{ 1 == 1_i64 }}` is false and an
  unsigned 64-bit or a 128-bit literal keeps all of its digits: every
  literal was read as an `Int64`. `**`, `//`, `<<`, `>>`, `<=>`, `~`,
  `chr`, `kind`, `to_number` and `zero?` were refused by name. A result
  that does not fit its kind and a division by zero are refused with
  hosted's message.

- **The self-hosted compiler changes a struct held in a tuple where the
  tuple lives.** `@pair[1].bump(1)`, `pair[1].x = 1` through a getter and
  `h.pair[1].bump(1)` changed a copy of the element, and the program went on
  with the old value: a tuple or named tuple in an instance variable, in a
  struct's or a generic's instance variable, or picked by a branch.

- **The self-hosted compiler narrows a variable where hosted does, and only
  there.** Each of these built and then went wrong. `if x.as?(T) ... else
  use(x) end` with `Nil` or `Bool` in the union crashed in the `else`: a
  cast says nothing about the variable. `x.is_a?(B | C)` was true for every
  class under the class `B` and `C` share. `pointerof` of a local that holds
  a union read and wrote the type id when a branch had narrowed the local.
  `[1, Animal.new] << Dog.new` crashed at the first call on the `Dog`: a
  class in a union stands for the classes below it. A local assigned in a
  loop or a block after its branch narrowed it out has the type it was given
  there. A failed cast names the type as it is written.

- **The self-hosted compiler builds more ordinary programs, and one it built
  wrong.** An argument whose type is a recursive alias (`alias Json = Nil |
  ... | Array(Json)`) kept the alias in the method: `typeof` named it, the
  `else` of an `is_a?` did not narrow it and `case ... in` over its members
  was not exhaustive. A method with no return type that calls itself in a
  block another method captures (`Stream.new(n) { down(n - 1) }`) typed the
  block as if the call answered nothing: the block gave nil, or the program
  trapped. Refused before, and built now: a method with no return
  type that reaches itself through a call several classes answer
  (`@left.eval + @right.eval`, `kids.map(&.label)`); a class method called
  through a class value and by name; a getter whose return type is wider
  than its variable; `T.class`, and a generic with subclasses, in a generic's
  instance variables; `|=`, `+=` and `until` in an enum's methods; a bare
  `new` or class method in a constant of the class body; `initialize(@xs)`
  over a variable of a trait's type; a `defer` in a spawned block; an
  abstract method of a generic whose parameter is a class with subclasses, a
  tuple, a proc or a type of the class's own parameters. A struct that holds
  itself through a trait, an abstract struct or a recursive alias is refused
  with hosted's message.

- **The self-hosted compiler asks a class's subclasses for a trait.**
  `x.is_a?(Drawn)`, `when Drawn` and `x.as?(Drawn)` were false for every value
  of a class that does not implement `Drawn` itself, though a subclass of it
  does. The bare name of a trait with an associated type or a parameter
  matched none of its implementers, and a value of a trait beside one of an
  implementer made the type `(Drawn | S)` where hosted's is `Drawn`.

- **The self-hosted compiler orders overloads by the names their file
  imports.** Beside an overload whose parameter is an alias of a union, a
  parameter whose type the file imports was looked up with another file's
  imports, and the generic overload was called instead of the specific one.

- **The self-hosted compiler runs the overload and the branch hosted runs in
  more programs.** `x : Array(T) | T` took no array, and `x : B | C` on a
  named, `*` or `**` parameter took any class under the one `B` and `C`
  share, so another overload ran. A variable a loop writes kept a type that
  only an earlier look at the loop gave it. `x.is_a?(Module)` is true for an
  instance of a generic class that is made further down in the program, and a
  call on `Module | Nil` reaches it; hosted misses the first.

- **The self-hosted compiler builds programs it refused or crashed on.** A
  `break` with a value in a `while`, `self` as the declared type of a class
  method called on a class picked at run time, `super` with named arguments
  beside several overloads, a tuple read out of a union that holds a wider
  one. Code that no type can reach, and that runs all the same
  (`if x.nil? && (x = f)`), ends in hosted's `can't execute ...` panic, not in
  an illegal instruction.

- **The self-hosted compiler keeps what a block returns out of a method
  called in a loop's block.** Under a local declared with a type
  (`last : Int32? = nil`), `last = list.find { ... }` in an `each` block
  was typed as `find`'s last value alone: a value stored elsewhere in the
  same block read as nil, and most such programs were refused with
  "downcast Nil to (Int32 | Nil)".

- **The self-hosted compiler types more of the programs that use the `db`
  library and its drivers as hosted does.** An `Array(V)` of a recursive alias
  compared with an array of one of its members answered false when another
  file wrote the alias. A def declared to answer an error type has that type,
  virtual, whatever its body answers; a call through a virtual receiver that
  one def of a subclass answers takes that class as `self`; a call on an
  abstract type with no concrete class leaves what reads it untyped instead
  of refusing the program; the class of a union and of a generic instance is
  read in macros and restrictions. Macro code can write
  `hash[key] = value`, read a named tuple's type by key, write
  `%name{exps}` and ask a path, a generic or a union to `resolve`, and an
  import of a moved package gives hosted's warning. A method a lib's typedef
  does not have is refused with the typedef's name.

- **The self-hosted compiler types a variable a `defer` or a proc closes
  over once per instance of its method.** A generic method called with
  two argument lists was refused when a closure read a variable assigned
  again, and so was a `defer` that narrows one
  (`conn = nil; conn = open; defer conn.close if conn`). A `defer` that
  wrote a variable in a branch, a loop or a block and read it after printed
  the type of the last write only when a panic ran it.

- **The self-hosted compiler divides where hosted divides.** `k.v/2`,
  `list[0]/3`, `(a + b)/2` and `nil/x` read the `/` as the start of a
  regex literal.

- **The self-hosted compiler guesses an instance variable's type from the
  values hosted reads.** A hash, named tuple, range or proc literal, a
  constant, a `case` or `||`, a class method's body and `@a, @b = pair`
  give a variable with no written type its type; each was refused.

- **The self-hosted compiler builds a block in unreachable code that reads
  a variable a closure writes.** It refused it with `undefined constant T`.

- **The self-hosted compiler no longer runs `[f(raise "x")]` in a `case`
  arm with another panic than the program's.** It refuses the literal by
  name there, as it does everywhere else.

- **The self-hosted compiler reports an error in a captured block a loop
  types again.** It ended in an internal message.

- **The self-hosted compiler types a closure in a yielded block with every
  type its variables have there.** After `last = 2`, a proc or a
  `g.spawn { }` made in `2.times { seen = last; ...; last = "w" }` read
  `seen` as an Int32 in the second round and printed a garbage number.

- **The self-hosted compiler builds a closure over a variable that a block
  in a loop declares.** `while true; read do |line|; found = ...; defer
  found.close; end; end` was refused, as if the loop assigned `found`
  again; `tools/iyi-fetch` is such a program.

- **The self-hosted compiler knows an overload's free variable when it takes
  part of a union.** `x : T | Array(T)`, given `Array(Int32) | String`,
  takes the array with `T` as `Int32`; `T` was `Array(Int32)` in the body.

- **The self-hosted compiler calls `value`, `value=`, `+` and `address` on a
  union of pointers.** Each was refused.

- **The self-hosted compiler's programs no longer die after a method, a loop
  or a block that a type test ends early.** A call on an abstract class
  written after one ended in `can't execute` when the first concrete class
  is an instance of a generic made further down. An `if` around a `return`
  that no type passes is no longer refused.

- **The self-hosted compiler takes code after a call that never returns.**
  The `!` of a call and an element of an array or hash literal, given a value
  such a call would have made, were refused though the code is dropped.

- **The self-hosted compiler builds a class variable set to a call in a class
  a nested macro site writes.** `{% for n in %w(V) %} class {{n.id}};
  @@cv = make; end {% end %}` inside a class body stopped the compiler when
  `make`'s type was known before the body was typed.

- **The self-hosted compiler builds a constant whose value is an operator
  on floats or calls.** `RATE = 1.0 / 3.0`, `AREA = 4.0 * Math::PI ** 2`
  and `N = size + 1` were refused as possible compile-time values.

- **The self-hosted compiler reads a class variable from a method several
  subclasses share.** Each class has its own copy, picked by the class of
  `self` at run time; the read was refused.

- **The self-hosted compiler's `--release` build runs independent modules in
  load order.** It ordered them by the hash a debug build uses, so their
  initialisers ran in another order than the hosted compiler's.

- **The self-hosted compiler reads the words of `%w`, `%W` and `%i` as the
  hosted compiler does.** A word ended at every nested bracket, escape and
  interpolation: `%w(a{b}c d)` had five words, `%W(a#{x}b)` lost `x`, and
  `%w()` with no word stopped the compiler.

- **The self-hosted compiler builds a literal of a generic class, and a tuple
  that splats another.** `Set{1, 2}` and `Hash{"a" => 1}` have the types of
  their entries, and `{*pair, 3}` has the members of `pair`; the compiler
  refused both.

- **The self-hosted compiler keeps a proc or a large value in a class
  variable.** `@@step = ->(n : Int32) : Int32 { n + 1 }` and a static array of
  more than 128 bytes were refused, and so was the `typeof` of a class value
  whose class has subclasses.

- **The self-hosted compiler answers the macro methods hosted answers.** A
  macro method of an array, a tuple, a hash, a range, a string, a type or
  another node gives hosted's value, and hosted's sentence where hosted
  refuses it. `[3, 1, 2][0..1]` gave one element, `call.receiver` gave `nil`
  for a call without one, and `push` in an argument ran twice.

- **The self-hosted compiler accepts a block that ends in a call on an
  abstract class nothing implements.** A captured block, or a yield whose
  method's value is the block's, was refused though nothing can reach it.

- **A class variable after a struct is no longer cleared by a write of the
  struct.** The self-hosted compiler placed a global right after the last
  field of the struct before it, inside the struct's trailing padding, and a
  copy of the whole struct overwrote it: `@@b : UInt8 = 200_u8` after a
  struct ending in an `Int16` read 0. Thread-local class variables had the
  same fault.

- **The self-hosted compiler builds, as hosted does, more of the programs
  real projects write** (sdogruyol). A refused
  compile keeps no typed program for the next one (kriterm's compile
  8 GB to about 2 GB flat, `damage_test` 3 GB to 0.5 GB); an `if` whose
  other branch holds a leaf call is typed again when the leaf gets an
  instance; a macro one file imports is found by a call another file writes;
  a captured block's inputs and a generic's arguments under free variables
  are virtual types (a generic def's proc literal answered the wrong class
  silently); a proc passed to a C function is its function pointer (a
  `qsort` callback crashed); `pointerof` in a `Share` block; a recursive
  alias stays a type (`DBValue`); a union written with free variables and a
  block's parameters hold the virtual type of each class (`rs.column_count`
  in `db.query(sql) do |rs|`); a lib's alias and typedef in a `fun`'s
  signature, `T.class` and `T.type_vars` of a bound type; a trait an `impl`
  gives a type is a parent in overload comparison (`IndexableMutable`); a
  generic trait's instance is laid out and dispatched as the union of its
  implementers; a module's class variable is its includer's own; a free
  variable named like a class is told from it by identity; the initializers
  of a generic class are typed in every instance, so `sizeof(G(Int8))`
  refuses what hosted refuses; `offsetof` is an `Int32` of the layout;
  `@type` at the top level is the program's `TypeNode` named `main`; a
  `{{ }}` inside a top-level expression is expanded where the top-level pass
  reads it; `TypeNode#union_types` lists a nilable hierarchy type in hosted's
  order where the port can tell; an annotation a macro writes as a call's
  argument makes the call a raise, as hosted's cleanup does. Each cause has a
  fixture compared with hosted's output and a broken copy in the compile or
  pipeline gate.

- **A captured block's types follow the variables it captures when they
  widen (#415, Jason Waldrip).** `[b].class` read inside a block that a
  holder stores, where `b = a` and a sibling block later writes a `String`
  to `a`, printed `Array(Nil)` where hosted prints `Array(String | Nil)`,
  with no refusal; the self-hosted compiler reused the types the block was
  first typed with. A block keeps what it read of each captured variable
  and is typed again when one of them has widened since, in a nested block,
  a sibling block and the `first ||= current` of a parser's invalid-option
  handler. `bench/lib/selfhost_pipeline.sh` runs the four fixtures against
  hosted's output and proves the check with broken copies. A battery of 320 programs (a
  variable captured by blocks and reassigned, retyped later, nested, in
  generics, in loops, written with `||=`, read through `typeof`, `class`,
  `inspect` and `[v].class`) builds and prints as hosted does in 316 cases in
  the default build and in `--release`, refuses 4 by name and prints a
  different result in none; the compiler before the fix printed a different
  result for 6 and refused 67.

- **The self-hosted formatter aligns consecutive inline comments and writes
  empty and one-line brace blocks as `iyi fmt` does (#411, Jason Waldrip).**
  Comments that follow code on consecutive lines are padded to one column
  (a run with a non-ASCII character keeps its spacing until the hosted
  terminal cell width is measured), `items.each { }` keeps its single space,
  and a block whose body starts on the next line or ends in a comment keeps
  its line structure. The formatter gate formats the new fixture against
  hosted's output and proves the alignment and the empty block with broken
  copies.

- **The self-hosted parser reads a short block's assignments and
  operators (#414, Jason Waldrip).** `x.map(&.[0] = 1)`, `x.each(&.name =
  1)`, `x.each(&.name=(1))`, `x.select(&.!)` and `x.map(&.%(2))` were
  refused with "expecting token ')', not '='". `bench/fixtures/
  syntax_short_block.iyi` holds every form, in the parenthesised and the
  bare argument position, and the parser gate compares its tree with
  hosted's; two broken copies are caught.

- **An operand that never returns ends the construct that holds it, and a
  call with a part that never returns is typed as hosted types it.** A
  call with an argument or receiver that never returns
  (`foo(raise "x")`), a condition of an `if`, `unless`, `while`, `&&`,
  `||` or ternary and an element of a tuple literal left instructions after
  an `unreachable`, which the IR verifier refused: a compiler crash on a
  valid program. The lowering stops where hosted's cleanup replaces the
  construct by the operand. A string interpolation is a `String` whatever
  its parts, a block ending with such a call is "can't infer block return
  type", and a method of `NoReturn` written as a receiver is refused, as
  hosted does. An array or hash literal element that is a call with a
  `NoReturn` argument is refused by name: hosted leaves the stores of the
  literal untyped, so the statement that holds it panics with "can't
  execute ..." before the elements ahead of it run, and the port printed the
  argument's own panic after running them. A battery of 1,292 programs
  (17 operands in 38 contexts, in a def and at the top level) has 0 programs
  the port builds that hosted refuses.

- **On Windows, the compiler's own tools end with the runtime's `exit`, not
  the C library's.** `iyi-compile-native`, the loader's refusals, the stage-one
  driver and the other tools under `src/compiler/tools/` ended with a declared
  `LibC.exit`, which on Windows is `ExitProcess`: it ends every other thread
  first, and a collection of the tool's phase threads that had just suspended
  the main thread left it suspended with nobody to resume it, one thread in
  Wait/Suspended, no CPU, and a process neither `taskkill` nor `Stop-Process`
  could end. One refusal in about sixty hung (34 of 3,000 runs of
  `lowprim_char_ord.iyi` here), and the pipeline gates, which run the tool
  over hundreds of refusals, hung four Windows shards at the job's four hours.
  The tools end with `exit(status)` now, which keeps the runtime lock and
  ends the process with `TerminateProcess`: 0 in 1,500 of the refusals, and 0
  in 3,000 of a program that allocates on four threads and ends at once by
  `exit`, by an unhandled raise or by returning from `main`, built by the
  hosted compiler and by the self-hosted one (7 in 3,000 by the C library's). A program of
  yours that declares the C library's `exit` in a `lib` and calls it keeps the
  hazard on Windows: call `exit` instead. `bench/selfhost_win_exit_exercise.sh`
  runs the tool over refusals, refuses the C `exit` in `src/compiler`, and runs
  a stress program (a fifth thread collecting back to back) whose control, the
  C `exit`, hangs 88 runs in 1,500.

- **An inherited class variable's copy is thread-local exactly when its
  origin is, and a lazily initialised thread-local is initialised on each
  thread.** A subclass's copy of a `@[ThreadLocal]` class variable took the
  annotation only if the hosted compiler reached the declaration before
  anything named the copy: a fully typed def calling `Sub.value` earlier
  in the file made `Sub`'s copy a plain global every thread shared. The
  copy now follows its origin wherever it is named. In the self-hosted
  compiler, the flag that records whether a thread-local class variable
  with a computed initialiser has run was one global for every thread, so
  a second thread skipped its own initialiser and read 0; the flag is now
  thread-local, as the hosted compiler declares it.

- **The self-hosted compiler reads the working directory as the hosted
  one does.** Hosted joins a relative file name to `Dir.current`, which is
  `PWD` when `PWD` is absolute and names the working directory; the port
  read `getcwd`, which resolves a symbolic link. Built from a linked
  directory, a file imported through an `IYI_PATH` entry spelled through
  the link and required by a relative path was two files to the port, and
  its top-level code ran twice. The loader's file keys, R-3's file names,
  the file names in proc symbols and unsafe-code refusals, `doc`'s and
  `build`'s file names and the daemon request's directory now read the
  directory hosted reads (`compiler/foundation/working_dir.iyi`), and a
  file is named relative to it as written, so a `PWD` with a trailing `/`
  names the file by its full path, as hosted does;
  `bench/fixtures/loader_cwd_link.iyi` holds the program

- **The self-hosted compiler reads every import's path from the entry
  file's directory.** Hosted resolves `import a/b` from the directory of
  the file being built, whichever file writes it; the port's loader read
  it from the importing file's own directory, so a required or imported
  file in a subdirectory loaded a different file of that path, or none,
  while the declarations pass read hosted's.
  `bench/fixtures/loader_late_import.iyi` holds the program

- **The self-hosted compiler refuses what a loop's first pass meets, as
  hosted does.** In a def declared `: Array(Int32 | String)`, a `while`
  holding `return [x]` before `x` widens to `Int32 | String` built and
  ran; hosted refuses it ("method ::f must return Array(Int32 | String)
  but it is returning Array(Int32)"), since it types the loop body once at
  the types before the loop. The port types the body in passes until the
  types settle and dropped what a discarded pass refused; it now keeps
  those refusals, first, when the loop settles. What the narrow types
  satisfy (an `Array(Int32)` handed to an `Array(Int32 | String)`
  parameter, a return the declared union admits) still builds.

- **A float converted to a 128-bit integer links under MSVC.** LLVM lowers
  `fptosi`/`fptoui` to i128, and the saturating form it expands around
  them, to compiler-rt's `__fixsfti`, `__fixdfti`, `__fixunssfti` and
  `__fixunsdfti`, which an MSVC link does not have: an empty-prelude
  program that converted one ended on `LNK2019`. For an MSVC target the
  hosted compiler and the port (`lower/primitives.iyi`) now call the
  module's own `__iyi_fix*ti` instead, compiler-rt's algorithm written as
  straight-line IR; every other target keeps the instruction, byte for
  byte. `bench/fixtures/fixint128/values.iyi` holds 50 conversions,
  checked and saturating, to compiler-rt's answers on every host
  (`selfhost_pipeline_exercise`, section 2b), among them a saturating
  value between −2^128 and −2^127 and the subnormals of each form.

- **The port lowers an MSVC handler's exceptional exit.** For an MSVC
  target `lower/ensure.iyi` writes what the hosted compiler writes: the
  `rescue:` block's catchswitch, a catchpad on `void*`'s type descriptor
  into a catch slot, the catchret, the ensure, and the rethrow through
  `_CxxThrowException` (invoked into an enclosing handler), with the C++
  type descriptors and throw info. An overflow or cast-failure raise in a
  handler's body is invoked into its `rescue:` block, as hosted does.
  `lower_defer_closure` now agrees with the hosted module on Windows, and
  the lower_core gate compares `lowcross_defer_overflow` and
  `lowcross_defer_nested` whole for MSVC on every host, with LLVM's two-line
  `invoke` joined. The IR parser reads LLVM's `\HH` escape in a quoted name
  (`@"\01??_R0PEAX@8"`, `@"*caf\C3\A9…"`) as one byte, held for x86_64
  Linux and darwin by `lowcross_utf8_name`; `lower_string_nonascii` now
  agrees too. A call whose target `raises?` is still not
  invoked: the port does not track that mark.

- **A program's own `fun main` is the entry in the typed pipeline, as it
  is in hosted.** With `--pipeline typed --prelude`, a program that
  defined `fun main` silently ran the prelude's `main` instead (its
  top-level code, exit 0). A fun now takes the place of the one declared
  before it under its real name, in a lib or at the top level, as hosted's
  `add_external` has it: the earlier one emits no body, a call finds the
  later one, and one with another signature (another argument count, a
  `UInt8*` argv, another return type) is refused with hosted's "fun
  redefinition with different signature" sentence. The pipeline gate runs
  three such programs as hosted runs them and refuses three, with 8
  mutations caught.

- **The self-hosted compiler gives enum members, path macros, macro
  constants and bare generic `new` calls the hosted compiler's meaning.**
  An enum member written as an expression (`Mix = Green | Blue`) is folded
  in the enum's base type from the members before it and outer constants,
  where the port took the next implicit value (6 instead of 5). A macro
  called on a type's path (`Foo.mac`) is expanded, looked up in that type
  and its ancestors, and a constant's value that calls one (`X = Foo.mac +
  1`) folds as hosted folds it, where the port stopped on "undefined
  method". A macro reads a constant (`{{ CONST }}`) from the scope it is
  expanded in, where the port said "undefined constant". A `new` called on
  a generic class's bare name (`Cell.new(6)`) passes no self and is named
  `*Cell(T)::new<Int32>`, as hosted names it, and one that leaves out a
  defaulted parameter infers the class's type variables from the
  arguments it gives, where the port refused it. A macro an enum member's
  value calls (`Red = Foo.mac`, or one the enum body declares) is expanded
  before the value is folded, and a `Foo.mac` statement is expanded by the
  declarations pass, as hosted expands both. Calling a private macro
  through a type's path, or a module unit's unexported one, is refused
  with the hosted error.

- **Stage one runs a class's or module's initialisers where the type is
  written, as hosted does.** Unit assembly hoisted every class to the top
  of the program, so a class body's constants, class variables and calls
  ran before the code written above the class. An imported unit declaring
  `HA` and `HE` at its top level and `HF` in a class written after them
  printed `faeA` where hosted prints `aefA`, and a class constant reading
  a constant written above it was refused (`__iyi_once is not declared`)
  where hosted runs it. A class body is now split as a module's already
  was: its declarations stay hoisted, and its constants, class variables
  and calls no macro expanded stay at the class's place, in classes and
  modules nested in others too, and so does what a macro call in a class
  body writes that runs. `lowglob_const_class_order` (one file, prints
  `abc-idefghj`) and `lowunit_init_order` (two imported units, prints
  `bdrslaefoA`; stage one refused it before) run the same as hosted on
  macOS arm64 and x86_64 Linux; the pipeline gate reads `lowunit_*`
  fixtures, programs of more than one unit, and catches a class body, a
  class in a module, a class at a file's top level and a macro-written
  constant hoisted again.

- **Stage one no longer runs the initialiser of a constant that only a
  def nothing calls reads.** The definition probes type every declared
  def, so such a constant is used, and stage one called its `~NAME:const_init`
  from main: `UNREAD = make` with `UNREAD` read only in an uncalled def ran
  `make` where hosted does not. Hosted initialises a used constant at its
  declaration only when code that runs reads it
  (`Program#iyi_mark_reached_constants`): the body typer now notes each
  constant read and call under the def, constant initialiser or top-level
  code that makes it, and the lowering walks them from the top level, the
  fun bodies and the variable initialisers before it writes the
  declarations. A constant outside the build's own files, or one a macro
  wrote, is initialised as before. `lowglob_const_unreached` (prints `RF`,
  exits 152; master printed `UDBIRF`) and `lowglob_const_unreached_proc`
  lower to the hosted module, and the first runs the same as hosted on
  x86_64 Linux. Four of the samples and pipeline programs lose extra
  initialisers of `std` constants the same way (`Std::Time::DayOfWeek::Monday`
  and others): stage one's main now calls exactly hosted's initialisers in
  all 62 programs of `samples/iyi` and `bench/fixtures/pipeline_*` it
  compiles, where master called extra ones in those four.
  The lower-globals gate catches the declaration initialising an
  unreached constant, a probe's call counted as code that runs, and a proc
  literal's body counted as the top level.

- **Stage one lowers `sizeof(T)` and a class method called through a
  generic's bare name, so Channel's `send`, `receive` and `close` lower.**
  `IyiScheduler.forget(slot)` measures `sizeof(T)`, and `Channel(T)#send`
  calls `Channel.wake(woken)`. Both were refused by name, and every Channel
  program with them. Hosted typing folds `sizeof` to an Int32 literal
  measured on the instance's `T` (`visit_size_or_align_of`), and the port
  now emits the same number from its own layout. A def whose body is such
  a `sizeof` is inlined at each call, as hosted inlines the literal
  (`try_inline_call`), so the port's module defines no function for it
  either. It still refuses by name the cases hosted leaves unfolded:
  `typeof`, a module, an abstract struct. A class method reached through
  the bare generic name gets no self, which is what hosted
  `passed_as_self?` says for every metaclass; a constructor reached that
  way (`Hold.new(7)` with nothing to bind `T`) is still refused as a
  typing gap. `lower_sizeof_generic` (exit 17) and
  `lowcall_generic_bare_class_method` (exit 28) lower to the hosted module
  and run the same as hosted on darwin. The lowering gates catch a
  `sizeof` that measures the alignment, a `sizeof` body called instead of
  inlined, the bare call refused again, and the constructor's typing-gap
  diagnostic lost.

- **Stage one changes a struct where it is when a method is called on it.**
  A call on a struct reached through a field was lowered on a loaded copy,
  so the change was lost and the program ran on silently: `@wake_word.swap(nonce)`
  on an `Atomic` instance variable never woke a parked Channel receive, for
  example. Hosted codegen carries a struct as the address it lives at and
  passes that address as self (`prepare_call_args`), and the port now does the
  same for these receivers, as it already did for locals, class variables and
  `self`:
  - `@x.m` and `obj.@x.m` (`read_instance_var`, `end_visit(ReadInstanceVar)`);
  - `obj.x.m` and an implicit-self `x.m`, where `def x` is a bare `@x`
    (`try_inline_call` inlines it to the field's address);
  - `obj.me.m`, where `def me` is `self` (`try_inline_call` answers with the
    receiver's own address);
  - `@w.@c.m` and `obj.@w.@c.m`, a struct field of a struct field;
  - `@x.m(v)`, `obj.@x.m(v)` and `obj.x.m(v)` where the call dispatches on
    its argument.
  A getter with any other body, a method returning a struct, and
  `Counter.new(3).m` still hand the call a copy, in hosted and here.
  `bench/fixtures/lower_struct_receiver.iyi` lowers to the hosted module and
  runs the same as hosted (exit 68); the lower-core gate catches each of the
  six receiver kinds going back to the copy.

- **The formatter port no longer changes `b.@v` or `{ a; b }`.** The
  formatter in iyi (`src/compiler/tools/formatter.iyi`, #195) had no
  visitor for an instance variable read through a receiver, so `c = b.@v`
  came back as `c = b`, and it dropped the `;` between statements on one
  line, so `run { d; n }` came back as `run { dn }`. Both changed the
  program. Four layout differences from `iyi tool format` are fixed with
  them: `-> { x }` lost the space after `{`; the body of an `if` assigned
  to a variable was indented from the line start instead of aligned under
  the `if`; an enum body lost its blank lines and the blank line before a
  `def`; and the `=` of consecutive constants and valued enum members was
  not aligned, nor their numbers right-aligned. Four regression fixtures
  (`bench/fixtures/formatter_ivar_and_semicolons.iyi`,
  `formatter_proc_literal.iyi`, `formatter_assign_if.iyi` and
  `formatter_enum_body.fixture`) join the short corpus and the parity
  floor, and `bench/selfhost_formatter_exercise.sh` holds 7 more broken
  copies to failing, 25 in all. The port now formats 176 of the 365 files
  that select the self-host jobs as the hosted formatter does, up from 161:
  the floor lists all 176, and the 11 files that stopped differing leave
  the ceiling, which lists 23.

- **The formatter port writes the wrapping operators.** The formatter in
  iyi (`src/compiler/tools/formatter.iyi`, #195) did not count `&+`, `&-`,
  `&*` and `&**` among the binary operators, so it stopped at the first one
  in a file: `expecting ., not &+`. They are written like `+` now. Of the
  1,682 files that select the self-host jobs, 130 were refused for a
  wrapping operator and nothing else: 127 now format as the hosted
  formatter does, and 3 reach a difference the ceiling already describes
  (a nested tuple literal, a multiline declaration and a multiline
  condition, each collapsed). With
  `bench/fixtures/formatter_wrapping_operators.iyi`, which joins the short
  corpus, 1,210 of 1,683 files match (1,082 of 1,682 before), 41 differ
  (38) and 432 are refused (562). The fixture and the 127 join
  `bench/selfhost_formatter_parity.floor` (1,077 files become 1,205), the 3
  join `bench/selfhost_formatter_differs.ceiling` (38 become 41), and
  `bench/selfhost_formatter_exercise.sh` holds one more broken copy to
  failing, 26 in all.

- **Stage one types its own compiler again (#274).** In a branch a type
  filter emptied, a value that reads the filtered variable has no type. A
  local assigned such a value kept the type it had before, and a local
  first assigned there became nilable where the branches merge. The hosted
  compiler binds the local to the value, which adds nothing, so
  `visit(Assign)` now drops the local's type and `merge_if_vars` takes the
  typed side. `src/compiler/tools/parse.iyi` runs equal through the typed
  pipeline: its row in `bench/selfhost_pipeline.floor` rises from
  `declarations` to `run-equal`. `bench/fixtures/typed_bodies_flow.iyi`
  holds fourteen shapes of such an assignment, each compared with the
  hosted typing node for node (both arms of an `if`, an `elsif` chain, a
  loop's body and its condition, the right side of `&&` and of `||`, a
  nested assignment, a block, the value of an `if`, `||=`, a multiple
  assignment), and `bench/selfhost_typed_bodies_exercise.sh` holds five
  broken copies to them.

- **Stage one lowers a call that cannot run as a trap (#275).** A call with
  no type that reads a local with no type is in a branch a type filter
  emptied. The hosted cleanup replaces it with `raise "can't execute ..."`
  (`untyped_expression`), and an `if` whose condition it is with that
  raise. Stage one's lowering stopped there with `BUG: the analysed program
  has no type for the call`; it now emits a trap and ends the block, in the
  blocks where the hosted compiler emits its raise
  (`bench/fixtures/pipeline_emptied_branch_call.iyi`, which the pipeline
  gate builds and runs). A call with no type that reads no such local is
  still the BUG. In the author's measurement 404 lowering refusals of the
  compiler's own source go away; that section of the pipeline gate needs
  96 GB and runs on no CI host.

- **Stage one converts the value of a folded branch to the type of the
  whole expression (#281).** When a condition is settled at compile time (a
  literal, a type test the types decide, `responds_to?`, a settled `&&` or
  `||`, a value typed Nil), lowering emitted the kept arm alone and left
  its value at the arm's type, while the call, return or store that reads
  it uses the type of the whole `if`. A Nil arm of a nilable reference was
  then stored as `store %Nil undef` where the hosted compiler writes
  `store ptr null`: the IR verifier refused the call and return forms, and
  the store form built and read garbage at run time. The kept arm is now
  converted where the hosted `visit(If)` converts it (`codegen.cr`, the
  `upcast` after `truthy?` and `falsey?`). The author's two fixtures run in
  section 4f of the pipeline gate; four more
  (`bench/fixtures/lower_folded_paths.iyi`, `_shapes`, `_effects`,
  `_logic`) hold each folding condition and each joined type, their
  modules equal to the hosted compiler's function for function on every
  host, and `bench/fixtures/pipeline_folded_branch_paths.iyi` runs the
  shapes whose lowering is not yet the hosted module line for line. The
  lowering-core gate holds seven broken copies. In the author's measurement
  the compiler's own source loses its six `%Nil` operand refusals (34
  lowering refusal sites left); that section of the pipeline gate needs
  96 GB and runs on no CI host.

- **Stage one runs the receiver of a folded `responds_to?`.**
  `maker.responds_to?(:name)` with a call as its receiver lowered to the
  answer alone, as a condition and as a value, so the call never ran. The
  hosted cleanup keeps a receiver that is not a variable ahead of the
  literal the test becomes; lowering now does the same
  (`bench/fixtures/lower_responds_receiver.iyi`). Found while reviewing
  #281.

- **Stage one tests `responds_to?` of a union or virtual receiver whose
  types answer differently as the hosted compiler does.** Lowering
  answered such a test from the static type alone: `false` for every
  union, and the base class's answer for a virtual receiver whose subclass
  alone has the method, so the program linked and gave the wrong answer.
  The hosted compiler folds the test only when every run-time type answers
  alike and otherwise matches the type id at run time (`codegen.cr`,
  `codegen_type_filter`), and narrows the variable it tests to the types
  that answer. Lowering now folds the alike cases the same way
  (`bench/fixtures/lower_responds_union.iyi`, the hosted module function
  for function) and matches the others at run time, and the typer narrows
  the variable, so `x.only_a` under `if x.responds_to?(:only_a)` builds
  (`bench/fixtures/lower_responds_runtime_union.iyi`,
  `lower_responds_runtime_virtual.iyi`); the lowering-core gate holds
  broken copies of the fold, the run-time match and the narrowing. A method
  an included module gives, or a generic instance's generic defines, now
  answers as it does for a call (`lower_responds_runtime_module.iyi`), and
  an `&&` that a `responds_to?` decides no longer lowers the branch it never
  takes (`lower_responds_and_else.iyi`).

- **A yield in a def that also captures or forwards its block calls the
  captured proc** (#282, @jwaldrip). The port refused such a yield ("yield
  with no block in scope"). As in the hosted `visit(Yield)`, the yield is
  now typed and lowered as `block.call(...)` on the def's block parameter;
  a def whose named block is never referenced keeps the inlined yield
  (`bench/fixtures/pipeline_captured_yield.iyi`,
  `bench/selfhost_captured_yield_exercise.sh`). A yield inside a proc
  literal or captured block is refused with the hosted message, as is a
  `break` in a block the def calls as a proc
  (`bench/fixtures/closure_yield_in_proc_refuse.iyi`,
  `closure_break_captured_refuse.iyi`).

## How it was written

- **Stage one emits loop back-edge preemption checks, as hosted does.**
  `src/compiler/lower/preempt.iyi` ports `iyi_preempt_on?`,
  `iyi_preemptible?`, the runtime-file rule and `$runtime` copies, the
  marked back-edge of every `while` and `next`, the recursion entry checks
  and the checks pass itself (Linux's TP-offset anchor, darwin's TLV
  accessor and its anchors outside the loop, x86-64 Windows' TEB slot). A
  reached pool is no longer refused, so a group with
  `spawn(unit: :new)` lowers, links and runs (merged with `port-spawn`).
  The lower-core gate compares `bench/fixtures/lowpre_*.iyi` (a checked
  loop and a `next`, `@[NoPreempt]` on a def, on an inlined yielding def
  and on the expansion a call with an omitted default or a splat goes to,
  recursion, the program's top level, a program file's `fun`, proc
  literals with and without a closure, class and instance variable
  initialisers, and a runtime file's loop left unchecked) with hosted,
  function by function, with the loop IDs and the preemption globals, for
  aarch64-apple-darwin and x86_64 Linux. Two functions are compared by
  their checks, loop IDs and callees only: `main` everywhere and, on x86_64
  Linux, `IyiWorkers.start`, whose thread-local write the port makes
  through the accessor. Each rule a fixture tells apart has a broken copy
  the gate catches. x86_64-pc-windows-msvc, aarch64 Linux and x86_64 darwin are not
  compared: no port driver emits them with a prelude. `@[NoPreempt]` now
  stays on default-argument, splat and `new` expansions, as hosted copies
  the annotations. The IR parser reads `load volatile`, `store
  volatile`, `memory(...)` call attributes and LLVM's `\HH` escapes (each
  one byte, as `origin/win-known` reads them).

- **iyi is a self-hosting project.** The owner accepted Jason Waldrip's
  proposal (#172) on 2026-11-24, reversing Appendix B #10: the compiler is
  ported to iyi and gets its own back end and linker, so that iyi is built
  from iyi with no Crystal and no LLVM on the machine. The order is part of
  the decision: additive pull requests by component, each behind a gate
  against the hosted compiler, changing no default; a target's default
  moves only on that target's measurements; the Crystal-hosted compiler
  builds the first one written in iyi; and deleting the hosted compiler is
  the last pull request, opened on its own once the compiler builds itself
  to the same bytes (SPEC.md III.9, B.2a, Appendix B #27).

- **The first compiler component written in iyi: `src/compiler/platform/`
  (#181).** 727 lines of iyi parse and normalise target triples, derive the
  flags a target implies, name objects and executables, and build linker
  commands, MSVC's included. `bench/selfhost_platform_exercise.sh` builds
  the port plain and `--release`, compares all 24 target triples of its
  corpus with the hosted compiler byte for byte, checks that malformed
  triples are refused, and holds 6 broken copies of the port to failing.
  The `selfhost`, `selfhost-darwin` and `selfhost-windows` jobs run it
  (through `bench/selfhost_gates.sh`) on Linux, darwin arm64 and Windows
  x86_64 on every full run, and on a pull request that touches the iyi
  compiler sources or their gates.
  Nothing in the hosted compiler uses it yet.

- **A Mach-O arm64 object reader and writer in iyi: `src/compiler/native/obj/`
  (#184).** 1,718 lines of iyi hold an object model (sections, symbols,
  relocations, build version, linker options, data in code) and read and
  write arm64 Mach-O objects; `src/compiler/tools/obj_macho.iyi` is its
  driver. `bench/native_obj_exercise.sh` has the hosted compiler
  cross-compile every `samples/iyi` program and an external-globals fixture
  to an arm64 Mach-O object, and requires the port to read each one, write
  it back and read the result equal to the first read (29 objects). It holds
  the driver to the platform's dependency floor and catches 2 broken copies
  on every host; on macOS it also links each rewritten object with the link
  line the compiler printed, requires the program to behave as the original
  does, and catches 3 more. Nothing in the hosted compiler uses it yet.

- **The IR core in iyi: `src/compiler/ir/` (#185).** 5,672 lines of iyi:
  IR types, values and instructions, a builder, the text parser and
  printer, the verifier, the intrinsics and target data layouts;
  `src/compiler/tools/ir_core.iyi` is its driver.
  `bench/native_ir_exercise.sh` requires every valid fixture to print back
  byte for byte and verify, a module the builder made to print the same
  after a parse, 19 malformed fixtures to be refused under their named
  rules and 14 literal and intrinsic fixtures under theirs, the accepted
  intrinsic names to match a checked-in list of 151, and the data and
  struct layouts of five targets to agree with LLVM's. It catches 29 broken
  copies. Windows checks its WASI layouts against the LLVM references the
  Linux `selfhost` job exports from the same commit, so `selfhost-windows`
  now runs after `selfhost`. Nothing in the hosted compiler uses it yet.

- **The lexer, parser and syntax tree in iyi: `src/compiler/syntax/` and
  `src/compiler/foundation/` (#186).** 17,752 lines of iyi (tokens, the
  lexer, the parser, the AST with its visitor and transformer) and 141 of
  foundation types; `src/compiler/tools/parse.iyi` is the parser's driver.
  Three gates hold it to the hosted front end.
  `bench/selfhost_lexer_exercise.sh` compares the token streams of 37
  syntax fixtures (17,596 tokens) and catches 6 broken copies.
  `bench/selfhost_parser_exercise.sh` compares the trees of 46 fixtures
  (3,184 nodes), the refusal text of malformed sources, and the verdict on
  all 464 tracked `.iyi` files, and catches 70 broken copies.
  `bench/selfhost_ast_exercise.sh` builds, clones, compares, hashes and
  prints all 104 node kinds and catches 5. Nothing in the hosted compiler
  uses it yet.

- **The command driver and build-daemon protocol in iyi:
  `src/compiler/command/` (#207).** 3,672 lines of iyi. The hosted CLI
  remains unchanged; these components add no command wiring. Output
  suffixes follow the configured target and source diagnostics use native
  path separators. Windows daemon identity reuses the file module's Win32
  metadata binding. `bench/selfhost_command_exercise.sh` compares 250
  argument vectors with the hosted driver (stdout, stderr and exit status)
  and `bench/selfhost_daemon_exercise.sh` 30 daemon scenarios (frames,
  socket-path limits, executable search and identity); each catches 6
  broken copies. The hosted daemon oracle passes standard-stream selectors
  using Windows' native handle width. `bench/doc_numbers.py` now holds the
  driver's two version literals to `src/IYI_VERSION` and `src/VERSION`.

- **An x86-64 encoder and ABI tables in iyi: `src/compiler/native/amd64/`
  (#191).** 1,056 lines of iyi encode instruction forms and their
  relocations and hold the System V and Win64 argument and return
  conventions, beside 533 lines of target-neutral machine IR, target
  descriptions and AArch64 opcode tables (`native/mir.iyi`,
  `native/target.iyi`, `native/aarch64/`); `src/compiler/tools/native_amd64.iyi`
  is its driver. `bench/native_x86_64_exercise.sh` compares 113 forms with
  LLVM's assembler (bytes and all 11 relocations) and 43 ABI rows with the
  psABI and the Microsoft x64 convention, and catches 5 broken copies.
  Nothing in the hosted compiler uses it yet.

- **A native executable linker in iyi: `src/compiler/native/link/` (#192).**
  3,041 lines of iyi write Mach-O executables, with their imports, rebases
  and ad-hoc code signature, and static-PIE ELF images for x86-64 and
  AArch64, with no system linker; `src/compiler/tools/link_macho.iyi` is its
  driver. `bench/native_link_exercise.sh` links the hosted compiler's arm64
  object of every `samples/iyi` program (28) and requires each to link twice
  to the same bytes, checks both ELF images' headers, segments and
  relocations and rejects 3 damaged copies of each, and runs the linker
  under `ld`, `cc`, `clang`, `codesign` and `dsymutil` shims that must never
  be called. On macOS it also runs the programs against the system linker's,
  checks signatures and library dependencies, and catches 3 broken copies.
  The Linux job runs the x86-64 image; the AArch64 image it links runs in a
  new `selfhost-linux-arm64` job (`bench/native_elf_run.sh`, on GitHub's
  arm64 runner). Nothing in the hosted compiler uses it yet.

- **LLVM bindings and an IR round trip in iyi: `src/compiler/llvm/` and
  `src/compiler/backend/llvm/` (#206).** 2,534 lines of bindings (context,
  types, values, builder, pass manager, target machine) and 2,395 that
  translate `compiler/ir` modules to LLVM and import LLVM's back;
  `src/compiler/tools/ir.iyi` is the `iyi-ir` driver. The bridge reads no
  environment and runs no command: its LLVM version, built targets and link
  flags are build arguments (`-Dllvm_major_N`, `-Dllvm_minor_N`,
  `-Dllvm_patch_N`, `-Dllvm_target_<name>`, `--link-flags`), which
  `bench/lib/host.sh`'s `llvm_bridge_build_args` prints for each host.
  `bench/selfhost_llvm_exercise.sh` builds, verifies, optimises and emits
  modules plain and `--release`, links and runs the emitted object, and
  catches 5 broken copies; `bench/native_llvm_roundtrip_exercise.sh`
  round-trips 16 IR fixtures through LLVM identically and catches 6. The
  whole corpus's round trip is not measured yet. Windows' run of every
  bench exercise skips `selfhost_llvm_exercise.iyi`, which needs those build
  arguments; the Windows self-host job runs its gate.

- **IR cleanup passes in iyi: `src/compiler/ir/opt/` (#225).** 2,406 lines
  of iyi: constant folding and algebraic simplification, mem2reg, CFG
  simplification and dead-code elimination over `compiler/ir`, with no
  LLVM; `src/compiler/tools/ir_opt.iyi` is the `iyi-opt` driver.
  `bench/native_opt_exercise.sh` requires 49 pass and pipeline fixtures to
  produce their expected IR deterministically and idempotently, checks the
  driver's command-line contract and that a diamond chain twice as long
  takes less than three times the CPU time, and catches 5 broken copies.

- **The module artifact reader and writer in iyi:
  `src/compiler/artifact/iyimod.iyi` (#196).** 3,554 lines of iyi read and
  write `.iyimod` format v65; `src/compiler/tools/mod.iyi` is the `iyi-mod`
  driver. `bench/selfhost_iyimod_exercise.sh` requires the port to write 17
  modules from `samples/iyi` and `src/std` byte for byte as the hosted
  compiler does, each reader to read the other's, the driver's dump,
  declarations and JSON to match the hosted reader's, and 11 damaged
  artifacts to be refused with the same verdict, and catches 16 broken
  copies.

- **The macro engine and syntax normalizer in iyi: `src/compiler/macros/`
  and `src/compiler/semantic/normalizer.iyi` (#210).** 3,285 lines of iyi
  parse and expand macros, with a 384-line table of the macro methods the
  hosted compiler answers (`answers.iyi`, generated from its source and
  checked by `bench/macro_method_table.py`), and 780 lower `unless`,
  `until`, operator assignment, interpolation, chained comparisons, `defer`,
  `recover` and the rest to the hosted front end's trees.
  `bench/selfhost_macros_exercise.sh` requires 61 fixtures' expansions (279
  sites) to print byte for byte as the hosted compiler does, 2 refusals by
  name, 31 file-method and env cases to match the hosted confinement rule
  (2 more differ by design), and `bench/macro_sites.py`'s census of the
  prelude and the port's own source to find at least the
  `bench/macro_sites.floor` count of identical sites (150 of 165 today, the
  floor 70), and catches 53 broken copies.
  `bench/selfhost_normalizer_exercise.sh` requires 11 fixtures (620 nodes)
  to normalise as the front end does and catches 8. Hosted commands are
  unchanged.

- **The formatter in iyi: `src/compiler/tools/formatter.iyi` (#195).**
  2,783 lines of iyi format source as `iyi tool format` does;
  `src/compiler/tools/format.iyi` is the standalone `iyi-format` driver.
  `bench/selfhost_formatter_exercise.sh` requires 32 files to format byte
  for byte as the hosted formatter does, through a path and through stdin,
  and a second pass to change nothing, and catches 18 broken copies. Of the
  338 `.iyi` files that select the self-host jobs, the port formats 140 as
  the hosted formatter does, formats 34 differently and refuses 164; each
  of the 140 listed in `bench/selfhost_formatter_parity.floor` must keep
  matching, and `bench/selfhost_formatter_differs.ceiling` must list exactly
  the files it formats differently. Hosted commands are unchanged.

- **Semantic analysis and type operations in iyi: `src/compiler/semantic/`
  and `src/compiler/types/` (#217).** 24,389 lines of iyi port the hosted
  front end's top-level and declaration passes, method lookup and overload
  order, call, block and body typing, closures, literal expansion, `new` and
  default arguments, and the type system's merge, filters, restrictions,
  intersection and unification; a build's `-D` defines reach every macro
  expansion site. `src/compiler/tools/typed_dump.iyi` prints each typed node,
  and `src/compiler/semantic/typed.iyi` with `src/compiler/lower/CONTRACT.md`
  is the typed tree's contract with lowering. Seventeen gates compare it with
  the hosted compiler. `bench/selfhost_typed_parity_exercise.sh` types every
  file of the prelude, std, `samples/iyi` and `src/compiler` with both and
  holds each file's count of identically typed nodes to
  `bench/selfhost_typed_parity.floor`, a drop and an unrecorded gain alike
  (29,616 of 31,576 nodes in 329 files on Linux; a host whose platform arms
  type differently has its own row).
  `bench/selfhost_semantic_declarations_exercise.sh` does the same for
  declarations (24,561 of 25,550 in 330 files; a file the hosted oracle
  cannot analyse fails the gate, and a file the port refuses must be listed
  with its reason in `bench/selfhost_semantic_declarations.refusals`) and
  requires the port's declaration pass to complete all 180 compiler and
  prelude files. `bench/selfhost_typed_bodies_exercise.sh` compares the
  typed nodes of each fixture's entry and of every method body it
  instantiates, each count held exactly (1,309 of 1,657 body nodes in 128
  fixtures). The others compare declaration and typed-expression fixtures,
  refusals, call resolution, `new`, closures, type operations and the
  transforms, and hold broken copies of the port to failing. The self-host
  jobs now run as four shards on each host, dealt by measured weight
  (`bench/selfhost_gates.weights`). Hosted commands are unchanged; nothing
  uses the port yet.

- **AArch64 code generation and register allocation in iyi:
  `src/compiler/native/` (#194).** 6,582 lines of iyi select AArch64
  instructions from `compiler/ir`, lower calls, frames, switches, atomics,
  thread-locals and inline assembly, allocate registers (a pinning
  reference and a linear-scan allocator), encode instructions and emit
  Mach-O objects, with a 253-line IR runtime (`native/rt/builtins.ir`);
  `src/compiler/tools/native_cg.iyi` is its driver.
  `bench/native_encode_exercise.sh` compares 100 instruction forms with the
  hosted compiler's LLVM output, bytes and relocations.
  `bench/native_codegen_exercise.sh` emits 46 fixtures as Mach-O objects,
  compares 3 naked functions with the hosted compiler's bytes, checks stack
  probes, atomic orderings, jump tables and thread-local sequences, and
  encodes each fixture's Linux variant in memory; on macOS arm64 it also runs
  all 46 against hosted twins and holds 32 broken copies to failing.
  `bench/native_regalloc_exercise.sh` requires both allocators' output to be
  deterministic on 10 fixtures and the linear one to use no more spill slots
  than the reference, and on macOS arm64 runs them against hosted twins and
  catches 7 broken copies. Off macOS the execution checks and most broken
  copies report as host-limited (Linux catches 6 of codegen's and 2 of the
  allocator's). The LLVM backend stays the default; no PE/COFF object is
  written by this backend yet.

- **An inventory of inline assembly in iyi:
  `src/compiler/native/asm/inventory.iyi` (#208).** 763 lines of iyi scan
  every `asm(...)` expression of the tree's iyi sources for five targets,
  evaluating the `{% if %}` and `{% unless %}` flag conditions around it;
  `src/compiler/tools/native_asm.iyi` (794 lines) is its driver.
  `bench/native_asm_exercise.sh` runs the iyi parser over every tracked
  `.iyi` file under `src/`, requires the inventory to account for each of
  the 152 lines `git grep` finds with `asm(` (129 expressions, 23 comments,
  strings or identifiers), assembles each AArch64 template with #194's
  assembler and requires its bytes and relocations to equal LLVM's for the
  same template in a naked function the hosted compiler cross-compiles
  (Darwin 12 functions and 2 relocations, Linux 16 and 6, and the 15
  templates both formats take, on both), refuses 8 templates outside the
  supported set by name, checks 21 constraint fixtures, and catches 3 broken
  copies of the assembler. On macOS it also holds the driver to
  `libSystem` alone.

- **ELF objects and Linux start code in iyi:
  `src/compiler/native/obj/elf.iyi` (#209).** 976 lines of iyi read and
  write x86-64 and AArch64 ELF relocatable objects (the reader refuses
  COMDAT groups by name, and drops them when it reads for a link);
  `src/compiler/tools/obj_elf.iyi` and `src/compiler/tools/link_elf.iyi` are
  its drivers. `src/compiler/native/rt/start_linux_x86_64.ir` and
  `start_linux_aarch64.ir` (171 and 181 lines) are the static-PIE start
  code: they apply the image's relative relocations, set `environ`, protect
  RELRO, map the main thread's TLS block and call `main`. The AArch64
  instruction selector now reaches hidden, protected and `dso_local`
  declarations directly rather than through the GOT, which the start code
  needs before it has rebased the GOT. `bench/native_elf_exercise.sh` has the
  hosted compiler cross-compile the 28 programs of `samples/iyi` and 2
  object fixtures for both Linux targets and requires each object to read,
  write back and read equal, with an equal `llvm-readelf` listing (25 of 30
  per target; the 5 with COMDAT groups are refused by name); compiles the
  AArch64 start code with the native backend, and both start files through
  `iyi-ir` and `llc`, with their bootstrap symbols addressed directly; links
  all 60 objects with #192's linker into executables that pass a structural
  check and link to the same bytes twice; runs the 30 x86-64 executables
  against hosted-linked references on Linux x86-64 (exit status, stdout and
  stderr; the address fixture must change its addresses between runs); and
  catches 4 broken copies. AArch64 execution reports as host-limited on the
  current runners.

- **COFF objects, a PE linker and Windows start code in iyi:
  `src/compiler/native/obj/coff.iyi` and
  `src/compiler/native/link/pe_exe.iyi`.** The first reads and writes
  x86-64 COFF objects (sections, the symbol table with its
  section-definition, weak-external and file-name records, long names, and
  the ADDR64, ADDR32, ADDR32NB, REL32, SECTION and SECREL relocations;
  REL32_1 to REL32_5 are read), and the second links them into a PE32+
  console executable with no platform linker and no import library: thunks
  and an import directory, base relocations for a moved image, the sorted
  function table, the TLS directory, and COMDAT sections kept, replaced or
  refused by their selection. `compiler/native/link/link` takes COFF objects
  to it. An import's DLL comes from
  `src/compiler/native/link/pe_imports.iyi`, a table of 168 names under the
  five DLLs of the dependency floor (kernel32, ucrtbase, advapi32, ws2_32,
  crypt32); a name it does not list is refused. The image names no
  vcruntime140.dll and no api-ms-win-crt DLL: the exception personality and
  throw are bound to ucrtbase's own copies, which the table records as
  measured. `src/compiler/native/rt/start_windows_x86_64.ir` is the start
  code: with no C runtime, it aligns the stack, builds argc and argv from
  `GetCommandLineW` as `Program.args` splits the line (the arguments by the
  Microsoft C runtime's rules; the program's name ends at its closing
  quote), calls `main` and exits with its result, and defines `__chkstk`,
  `_fltused` and the `type_info` vtable. `src/compiler/tools/obj_coff.iyi`
  and `src/compiler/tools/link_pe.iyi` are the drivers.
  `bench/native_coff_exercise.sh` has the hosted compiler compile the 28
  programs of `samples/iyi` and 4 fixtures for `x86_64-windows-msvc` on any
  host and requires each object to read, write back and read equal, with an
  equal `llvm-readobj` listing and a reader's listing equal to
  `llvm-readobj`'s; does the same for two objects clang writes from C (weak
  externals, COMDAT sections, a long section name); requires 22 malformed
  files to be refused, each for its reason; and catches 10 broken copies.
  `bench/native_pe_exercise.sh` links hand-assembled objects whose every
  relocated field is known (calls bound to imports of two DLLs by name, two
  objects' thread-locals in one template, a stored image base, eleven COMDAT
  pairs), links 31 of the 32 objects with the start code (the 32nd imports
  `environ`, which no DLL of the floor exports, and is refused by name),
  inspects each image's headers, sections, imports, thunks, base
  relocations, function table and TLS directory, compares that reading with
  `llvm-readobj`'s, requires two links to give the same bytes, and catches
  22 broken copies. On Windows it also checks the import table against the
  system DLLs' export directories, telling a forwarder from an
  implementation, runs each image beside a reference `lld-link` links from
  the same object (exit status, stdout and stderr), starts two probes with
  command lines of quotes and backslashes, and catches a 23rd broken copy,
  of the start code. Both gates run in the `selfhost`, `selfhost-darwin`
  and `selfhost-windows` jobs through `bench/selfhost_gates.sh`. The objects
  still come from the hosted compiler and clang: the x86-64 instruction
  selector does not exist yet, and nothing in the hosted compiler uses the
  linker.

- **Stage one compiles an exhaustive `case` (`case ... in`).** The port's
  literal expander gives one written without an `else` the hosted
  `Unreachable` arm, which types NoReturn and lowers to `unreachable`, so a
  def whose last expression is such a `case` has the arms' type and not one
  with Nil. The body typer runs the hosted exhaustiveness check
  (`src/compiler/semantic/exhaustiveness.iyi`, a port of
  `exhaustiveness_checker.cr` for single and tuple subjects, with the same
  messages) and, when the subject has an enum type, replaces the arm with
  `raise "Unhandled case: enum value outside of defined enum members"` as
  the hosted cleanup does. A nested exhaustive `case` is left for its own
  visit, so it is checked too. `samples/iyi/config.iyi` and
  `samples/iyi/errors.iyi` now build and run the same under stage one.
  Fixtures: `lower_case_exhaustive_{union,bool,enum}` and
  `sem_err_case_in_{union,enum,bool,constant,nested}`.

- **Stage one checks abstract defs.** A concrete class that left an inherited
  abstract def unwritten was built and run; the port now runs the hosted
  `AbstractDefChecker` after the declarations
  (`src/compiler/semantic/abstract_def_checker.iyi`): every abstract class,
  module and trait, each type that inherits or includes it, an implementation
  matched by name, block arity, positional parameters, named parameters,
  splats, defaults and restrictions, a generic base read in the subtype's
  instance, and the implementation's return type, with the hosted messages
  ("abstract `def Base#visit(&)` must be implemented by One", "this method
  must return ..."). A comparison the pass cannot read is refused by name.
  The hosted positional-parameter-name warning changes no verdict and is not
  reported. Fixtures: `sem_err_abstract_def_*` (13 rules) and the accepted
  `lower_abstract_def_implemented`; `bench/selfhost_semantic_exercise.sh`
  gains three broken copies (checker skipped, arity ignored, restriction
  ignored).

- **An exhaustive `case` is checked only where the hosted cleanup reaches
  it.** A def whose parameter is restricted to part of a union and whose
  exhaustive `case` covers what live calls pass was refused under stage one:
  the definition probe, typed under `if false`, instantiated it with the
  whole restriction. The body typer now leaves a branch a literal condition
  never takes unchecked, as the hosted cleanup does not walk it, and keeps
  an instantiation first typed there waiting until live code reaches it.
  Fixture: `lower_case_exhaustive_restricted`, with two broken copies in
  `bench/selfhost_semantic_exercise.sh`.

- **The port's parser reads `in .red?`.** A `.name` condition under a
  `case` with a subject is a call on the implicit object, as in the hosted
  `parse_when_expression`, also inside a tuple condition, and a keyword that
  ends an expression (`then`) ends a call's arguments without parentheses.
  Fixture: `expr_case_in_predicate` in `bench/selfhost_parser_exercise.sh`.

- **The port's abstract-def check reads `extend` and looks return types up
  where they are written.** `extend M` (and `extend self`, and a module
  extending a module) makes the metaclass one of M's including types, so
  `class C; extend M; end` without `def self.f` is refused as hosted refuses
  it ("must be implemented by C.class", "M:Module"). Return types were
  compared by spelling for a generic base: each is now looked up in its own
  def's scope, the base's parameters bound by the subtype's instance, so
  `Foo` against a nested `Sub::Foo`, or `U | Nil` against a nested `Nil`, is
  refused with the hosted message; "can't resolve return type X" takes the
  hosted text. Defaults compare by value as hosted `NumberLiteral#==` does
  (`1.0` and `1.00`, `1e2` and `100.0`). A superclass's `macro inherited`,
  which the port does not expand, is refused by name. Fixtures:
  `sem_err_abstract_def_{extend,extend_self,return_scope,return_nested_nil,return_generic,return_unresolved}`
  and new accepted controls in `lower_abstract_def_implemented`.

- **The port's `parse_case` takes the hosted rules.** The first arm decides
  whether a case is exhaustive: a later `in` after `when`, or `when` after
  `in`, is refused ("expected 'when', not 'in'"), as is an `else` in
  `case ... in`, an `in` without a subject, a splat in a tuple subject, an
  `in` pattern that is not a type, bool, nil or `.question?`, and a constant
  arm written twice ("duplicate when X in case", for `when` too, by value).
  Rows and five broken copies in `bench/selfhost_parser_exercise.sh`.

- **`in .red?` types.** A condition on the implicit object is that
  condition on the subject (hosted `check_implicit_obj`), so `.red?` arms
  reach the enum exhaustiveness check ("case is not exhaustive for enum
  Color"). Fixtures: `lower_case_exhaustive_enum_predicate`,
  `sem_err_case_in_enum_predicate`, `sem_err_case_in_tuple`.

- **The body typer leaves unchecked what the hosted cleanup never walks.**
  Besides a literal condition, the branch an `unless`, a parenthesized
  literal, an `&&` or `||` of literals, an `is_a?` or `responds_to?` the
  type decides, or a Nil-typed condition never takes, and what follows a
  `return`, `break`, `next` or NoReturn expression. The lowering folds a
  parenthesized literal condition (`if (false)`) as well, so the branch it
  never takes is not lowered and the module is the hosted one. Fixture:
  `lower_case_exhaustive_dead`; a transitive dead-branch probe; broken
  copies in `bench/selfhost_semantic_exercise.sh` and
  `bench/selfhost_lower_core_1_exercise.sh` and `bench/selfhost_lower_core_2_exercise.sh`.

- **A port pass that runs after the files are visited reads each name with
  the imports of the file that wrote it.** A `&.` block took no location, so
  its body was typed with the callee's imports: `items.any?(&.is_a?(Marker))`
  with `Marker` imported was "undefined constant Marker" (it stopped the
  port's own `parse_case` at "undefined constant Splat"); the block now sits
  at its `&`, as hosted puts it. The abstract-def check looked up return
  types and restrictions with whichever file's imports were in force last,
  so `std/slice`'s `SliceIterator#next : T | Stop` was "can't resolve return
  type". Fixtures: `pipeline_import_shorthand`, `pipeline_import_return`
  (pipeline section 4h).

- **The port refuses `new` on an abstract type and an assignment with no
  effect, as hosted refuses them.** `Ab.new` on an `abstract class Ab` and
  `Sh(Int32).new` on an abstract generic class built and ran; both are
  now "can't instantiate abstract class Ab" / "can't instantiate abstract
  generic class Sh(Int32)". A
  local, parameter, block parameter, instance or class variable assigned to
  itself (`x = x`, `x = (x)`, `x ||= x`, `@a = @a` in a def) is now
  "expression has no effect" wherever hosted's cleanup reaches it, also in a
  def first called from a literal-false branch; code that branch holds, code
  after a `return` and a class variable's initializer still build. Fixtures:
  `pipeline_abstract_new`, `pipeline_self_assign` and their broken copies
  (pipeline sections 4i, 4i-b).

- **A block given to a def that never yields it builds, as on hosted.**
  `def f(&) : Int32; 1; end; f { 1 }` was "no overload matches" and a typed
  block parameter the body never reads (`&block : Int32 -> Int32`) was a
  port panic ("BUG: node has no type"). Behind an untyped block parameter
  the block is never typed, as hosted types it only at a `yield`, so its
  body may call what its parameters lack and its assignments change
  nothing. Behind a typed one it is typed against the parameter, as hosted
  does at the call: its parameters take the inputs, its writes reach the
  caller, and a body that does not type or a result that does not fit the
  output (`expected block to return Bool, not String`) is refused, also
  for a forwarded `&proc`. A block given to a def that takes none, or none
  given to a def that needs one, is refused with hosted's sentence ("'f' is
  not expected to be invoked with a block, but a block was given"), with
  the `_by` hint where the sibling exists. Fixtures:
  `pipeline_unyielded_block`, `pipeline_unread_typed_block` and their
  broken copies (pipeline sections 4i, 4i-c).

- **A captured `&block` can be forwarded, and an initialize may leave its
  typed block parameter unread.** `def outer(&block); f(&block); end` and
  `initialize(&block : Int32 -> Int32)` with a body that never reads it
  were refused with "undefined local variable or method 'block'". An
  untyped captured block is now a proc of no arguments returning nil, as
  on hosted, and the generated `new` yields to a block its initialize never
  reads instead of forwarding it. A captured block parameter written with
  inputs and no output (`&block : Int32 ->`) returns nil where the port
  returned the block's value, and a block naming more parameters than the
  inputs is refused ("wrong number of block parameters (given 2, expected
  1)") where the port built it. Fixtures: `pipeline_block_forward` and its
  broken copies (pipeline sections 4i, 4i-c).

- **A local's declared type may hold `typeof`.** `y : typeof(x) = 2` and
  `z : Array(typeof(u)) = ...` were "undefined constant typeof(x)"; the
  declared type is now typed where the declaration stands, as hosted types
  it. Fixtures: `pipeline_typeof_declaration` and its broken copy (pipeline
  sections 4i, 4i-c).

- **The self-hosted compiler's codegen pipeline.** `iyi-compile-native`
  builds a source program through the typed pipeline by default, the
  pipeline `iyi build` in the self-hosted compiler already used; the
  prelude stays opt-in with `--prelude`. `--pipeline typed` is still
  accepted, and `--pipeline codegen` is refused by name. The LLVM-backed
  `iyi-compile` tool (`make iyi-compile`) is gone with it. The codegen
  pipeline ran no prelude program and miscompiled some empty-prelude ones
  (unsigned comparisons, `case`, checked arithmetic).

## The compiler built on Crystal

- **`iyi test --cached` starts no compiler for a test whose recorded inputs
  are unchanged.** A stale build records the files, directory listings,
  environment values and `pkg-config` answers it read. When the test's local
  receipt is valid and each one still answers the same, the test passes from
  its receipt with no compiler. `--json` marks that as `check: "inputs"` and
  counts the compiler processes a run started (`builds`); `--explain` says
  `hit from local (inputs unchanged)`. Any other cause runs the check as
  before and names its first cause in `check_reason`. `-p N` now applies to
  `--cached`, `--fresh`, `--explain`, `--shard`, `--import-index` and
  `--export-index` too, with the report in file order.

- **Native stale testing for `iyi test`: opt-in `--cached` reuses passing receipts on equal build keys and replayed observations.** An observation build records run-time reads and effects, and the compiler hashes the reached call path (`CallPathFp`), linked object units, link environment, and compiler environment before codegen. A test that touches clock, entropy, timers, network, processes, signals, runtime timing, directory streams, host state, raw pointers, or shared writes outside its scratch directory runs fresh. In a census of 141 programs (27 sample programs and 114 standard library exercises), 87 of 141 (61.7%) were reusable on a second run, and static build keys were reusable for 138 of 141 (97.9%).

  Repairs cover lost scratch paths, reads of self-written environment variables, cold/warm compiler-environment keys, frame-depth isolation and transfer across threads and fibers, program callbacks during runtime frames, and concurrent observation writes. The recorder serializes records and deduplication state through a leaf CAS lock and reuses its encoding buffer.

  Four exercise fixes, each found by the equivalence and census runs on one macOS machine: `std_dns_exercise` skips its Happy Eyeballs races when a full listener resets SYNs instead of dropping them; `std_digest_exercise` times the best of seven, and `std_big_exercise` judges the pass whose division-to-product ratio is smallest, timed back to back, since both timing checks failed under load; and `std_tar_exercise` writes absolute names past 100 bytes through pax records, which a long `TMPDIR` needs.

- **A buffer reached only from its end stays alive.** With
  `last = finish + -1` and nothing else holding the buffer, a load or a
  store of `last.value` behind a call was made from `finish`, which points
  past the buffer, so a collection in the call freed what `last` pointed
  into, and a store landed in somebody else's buffer. An address that can
  lie outside its base's object is now held itself over a call, on x86-64
  and AArch64. Only modules marked `@[Unsafe]` can write one.

- **Macros read what hosted reads** (train 19). A macro call in a `with ...
  yield` scope asks that scope first; an annotation a macro writes as a call's
  argument makes the call a raise; a variable's annotations and default value
  are hosted's; `TypeNode#includers` of a generic module lists the types that
  include its instances; a top-level site reads the declarations hosted has
  read at that point, in its file and in others; `Annotation#[]` takes an
  index as hosted does and `NamedTupleLiteral#[]` refuses a non-name key; `<<`
  on an array a `for` or `map` walks and an interpolation in an annotation, a
  default value or an argument are read as written; `offsetof` is an `Int32`
  of the layout, as hosted folds it.

- **Unchanged upstream source files are materialized from a pin.** `make`
  puts missing files listed in `crystal-upstream.lock` in place before building.
  Git ignores those files; run `scripts/crystal-upstream.sh adopt path/to/file`
  to bring an edited file into the repository.

- **Whether a type holds a `Pointer` no longer depends on which type the
  unsafe check asks about first, and a spawn's reach of unsafe code is
  settled once per call-graph cycle.** `alias R = Array(R) |
  Pointer(Int32)` was refused at one place or six depending on the order
  of the module's calls; each answer is now settled per cycle of types
  (`bench/unsafe.sh` holds both orders). A spawn's reach of the program's
  own unsafe modules reads each def once and settles each strongly
  connected component of the call graph once, instead of walking the
  whole reach for every spawn.

- **Observed runs no longer record the startup read of the `String#hash` key as
  the program's entropy.** `__iyi_hash_key` is `@[Effect(:primitive)]`, a
  runtime-internal effect that observers do not wrap: every process reads the
  key once, at startup, before the program's own code runs (#212). The key and
  its once-per-process read are unchanged. `String#hash` is now
  `@[Effect(:entropy)]`, so a program that hashes a string records an entropy
  read at that use, and a program that never hashes records none. A program
  that reads entropy itself, through `std/random` or the OS, is recorded as
  before. The observer keeps its written-path and environment sets in arrays,
  so observing a run does not hash strings itself.

- **`iyi test --cached` checks what it imports and keeps what it revokes.**
  These are the fixes to #147's security review. An imported record must be a
  portable, uncontradicted pass whose digests are 64 lowercase hex
  characters, whose signature and trace fingerprint are recomputed and match,
  and whose observation paths stay inside their roots; replay reads only a
  regular file, and a mask is named only by a signature. `--import-index`
  takes only the `master` and `run:<id>` namespaces, and the new
  `--list-imports` and `--clear-imports` show and drop what every later run
  reads. A failing test never keeps its fast record, and a revocation the
  store cannot write leaves the test's contradiction marker or stops the run.
  The store is created 0700 with files 0600; a local record carries a
  plain-digest twin only under `IYI_CI_PRODUCER=1`; the trace and key files
  live in a private directory per check and the runtime opens its channel
  without following a link. A run input modified within the clock's
  resolution of the run makes it not reusable (`racy run input`), and a
  partial or corrupt mask no longer breaks every later run without saying
  which file to delete. On Windows, a test the receipt runner cannot put in a
  job object is refused, while plain `iyi test` runs it outside one as before.

- **Every test `iyi test --cached --json` does not serve names why.** A miss
  used to carry its reason only under `--explain`, so the Windows fresh-runner
  audit printed `reason=` for each of its 17 misses. The reason is now the
  first part of the key that differs from the test's newest receipt (the
  `--explain` line), `fresh run`, or `does not build`. Those 17 receipts
  missed under equal profiles because the two runners had booted image
  versions with different Ruby and JDK directories on PATH, and PATH is part
  of the link key: an import under another PATH misses with `link changed`.
  The Windows receipt steps now give `iyi` a PATH of only the system's,
  Visual Studio's, the Windows SDK's and Git's directories
  (`bench/stale_ci.sh stale-path`), and a profile refusal must name
  `profile changed`.

- **Compiler: omit unread predefined constants from codegen and stale build keys.** Predefined constants (`Crystal::*`) are initialized at startup and included in reach signatures only when referenced by typed code. `ARGC_UNSAFE` and `ARGV_UNSAFE` remain initialized unconditionally. Reading an uninitialized predefined constant in codegen raises an internal compiler bug.

- **A build that writes `.iyimod` artifacts compiles each module once, not
  once per type.** A module's travelling code carries private copies of the
  prelude functions it reaches (SPEC.md IV.1g), and with one unit per type
  that copy, most of the runtime behind `raise`, was made for every type of
  the module: the iyi-benchmarks medium program (30 modules of 10 types)
  compiled 223,188 functions where its plain build compiles 1,973. Every type
  a module declares now shares the module's unit, so the copy is made once
  per module and the artifact defines the same symbols: 22,488 functions.
  The `iyi-mods` lane of iyi-benchmarks against 0.22.0, on the 12-vCPU Linux
  machine, 7 rounds: a first build (`cold`) 13.95 s → 1.17 s, 0.08x
  (0.08–0.09), peak 4,203 → 713 MiB; `fresh` 0.09x; `leaf-body` 1.11 s →
  0.32 s, 0.28x (0.28–0.29); `core-body` 6.92 s → 0.89 s, 0.13x;
  `core-interface` 6.60 s → 0.78 s, 0.12x. The program the first build
  links is 9.0 MB instead of 87.8 MB.

- **A body edit no longer rebuilds the modules that import it, in the
  artifact loop.** An import compiled from its changed source made every
  artifact above it stale, so one number changed in the module 29 others
  import compiled all 30. Now an artifact is read on the condition that
  the import still hashes to what the artifact recorded for it (its
  interface, and the bodies and macros it ships to be compiled
  elsewhere), the condition is checked before codegen, and a build whose
  condition fails is made again without it (SPEC.md IV.3, early cutoff).
  An import whose own import moved never qualifies, since a hash names
  the types it uses and does not describe them. The artifact also records
  what its machine code calls in other modules' units (`Demands`, format
  v65), and the build compiles those calls, then checks before LLVM runs
  that every symbol exists. `bench/iyimod_cutoff.sh` gates it: a body
  edit, through a plain call or a splat, leaves the dependent's artifact
  unwritten and the program prints the new answer, and without those
  calls (`IYI_CUTOFF_BROKEN=keeps`) the check rebuilds the dependent
  where skipping it too fails to link. A signature, a layout, a constant,
  a macro, a generic body, a block-taking method, and a chain through a
  middle module each rebuild the dependent, and each prints a wrong answer
  or fails to build under `IYI_CUTOFF_BROKEN=1`. The `iyi-mods` lane
  against 0.22.0, same machine, 7 rounds: `core-body` 6.74 s → 0.30 s,
  0.05x (0.04–0.05),
  peak 3,941 → 246 MiB; `leaf-body` 0.28x as above; `core-interface`
  6.45 s → 0.88 s, 0.14x (0.13–0.15). That is about 0.1 s more than
  without the cutoff (0.78 s in the run above), the front end that ran
  before its condition failed.

- **A rebuild after a one-line edit does less work it did not need: 9% less
  processor time, 3-4% less wall time.** Measured on iyi-benchmarks' medium
  project (30 modules, 7,266 lines, debug builds; Linux, 12 vCPU VM), 21
  rebuilds interleaved with the same compiler built from 0.22.0's source,
  with the suite's 95% interval: one number changed in a leaf module, 185.6
  to 180.5 ms, 0.972x (0.949-0.984); in the module every other imports, 191.2
  to 184.3 ms, 0.964x (0.936-0.985); processor time 298 to 272 ms and 299 to
  271 ms. IR generation for the leaf edit went from 40.0 to 33.7 ms. The
  suite's own batch, 9 rounds against the same base: leaf-body 0.98x
  (0.93-0.99), core-body 0.95x (0.93-0.99), noop unchanged. What the edit
  paid for:
  - Every unit's module was verified again, though 373 of the 374 come out
    byte for byte the bitcode the last build verified. Only a unit that
    compiles is verified now: 20-22 ms less processor time on the codegen
    threads.
  - `LLVM::Function#attributes` asked LLVM about each of its ~100 attribute
    kinds, one call each, for every parameter of every function copied into
    another unit. It lists the attributes the function has.
  - Local values and blocks were named in IR nothing printed. The names are
    dropped unless `--emit`, `--ll`, `DUMP` or `IYI_DEBUG_CODEGEN` asks for
    the IR: every object and program is the same bytes either way (debug and
    `--release`, seven samples and the medium project compared), and the
    bitcode compared for reuse is 7-16% smaller.
  - The debug scope asked whether a function was the main one by reading
    its name back from LLVM as a new string, once per node, and codegen read
    `IYI_DEBUG_CODEGEN`, `IYI_TDF` and `IYI_SYM` from the environment about
    12,000 times a build. It compares the function, and reads each once.

- **A `--release` build is cut finer and more evenly.** A partition is
  now about 5,000 instructions rather than 20,000 (`ReleasePartition`):
  every program carries the runtime's 30,000, so a hello world was cut in
  two and iyi-benchmarks' compile-axis program (58,209) in three, nine of
  12 cores idle. And a function with the locals only it calls stops
  growing into one group at half an average partition: that program's
  `main` and the 30 functions only it calls were one group of 19,067
  instructions, which cut in 12 left one partition with 18,892 of them and
  two with none. iyi-benchmarks' `release-fresh` on a shared 12-vCPU Linux
  VM, median of 7, the same commit and LLVM (21.1.8) before and after:
  1.095 s to 0.670 s (0.61x), its LLVM phase 0.928 s to 0.506 s, against
  0.22.0's 1.882 s and Go's 0.186 s. The price is processor time, 2.3 s to
  3.7 s for that stage, and binary size, 575 KiB to 645 KiB. What the
  stage cannot go under now is the runtime's largest functions (the
  scheduler's `worker_next`, the collector's `helper_main`), about 0.45 s.
  `-s` prints what the partitions own, and `bench/release_cores.sh` holds
  the balance against groups grown whatever their size
  (`IYI_RELEASE_GROUP=0`).

- **An array's element stores no longer make LLVM reload every array's size
  and buffer.** Each access is marked with type-based alias metadata
  (`!tbaa`) as an `Array`'s own field or one of its elements
  (`src/compiler/iyi/codegen/array_tbaa.cr`; array.iyi reads and writes its
  buffer through `Pointer#array_at`/`#array_put`, which nothing else
  uses), and an element read whose type is a class is marked `!nonnull`,
  `!dereferenceable` and `!align` for that class. The inner loop of plb2's
  matrix product loaded both rows' sizes and buffers again per element and
  was not vectorised; now they are hoisted and it is. `Array#[]`, `#[]?`
  and `#[]=` test an index in `0...size` with one unsigned comparison and
  wrap a negative index only when that fails (the wrap's addition cannot
  overflow, so it is `&+`); every index answers, and every refusal reads,
  as before. iyi-benchmarks' runtime axis, 7 rounds, Linux 12-vCPU VM,
  against 0.22.0: matmul 0.31x (0.31–0.32), sudoku 0.82x (0.81–0.83),
  nqueen 0.98x (0.98–0.99), bedcov 1.03x (1.01–1.04), geomean 0.71x;
  against Go 1.27.4 the geomean goes from 1.39x to 0.99x (matmul 1.92x to
  0.60x, sudoku 1.44x to 1.20x). bedcov's 3% was traced to the toolchain
  the head compiler was built with, not to this change: its IR through the
  same LLVM runs alike with and without the metadata. An element tag goes
  only on a one-scalar slot (number, char, bool, symbol, enum, pointer or
  reference); a struct element is untagged, and only a single non-virtual
  class gets the object marks. `bench/array_tbaa.sh` reads the IR and holds
  both, and runs nilable, struct and shrunk arrays plain and `--release`.
  `bench/collections_exercise.sh` checks a product loop, a row that is its
  own source and an array grown while read in a release build, and that a
  short row is still refused there.

- **The LLVM inside the released compiler is built for speed, not size.**
  `scripts/build-static-llvm.sh` built LLVM 20.1.2 `MinSizeRel`, as
  Crystal's packaging recipe does, and its speed had never been measured.
  Built `Release`, everything else the same, the 0.22.0 commit's
  `release-fresh` on iyi-benchmarks' medium program took 1.071 s against
  1.598 s (0.67x, 0.65–0.69; Linux 12-vCPU VM, 7 runs), its LLVM phase
  0.904 s against 1.421 s, with programs byte for byte the same; edit-loop
  builds do not change (leaf-body 0.95x, no difference by the suite's test).
  The price is size: about 30 MB more text in each binary, about 12.6 MB
  more each compressed, so the tarball grows by about 25 MB. Owner's
  decision of 2026-11-22. The CI cache of the static LLVM is keyed on the
  script, so each platform builds it once again.

- **A program built from an artifact may give a symbol for a member of its
  enum.** `demle(:kirmizi)` was refused as not ported.

- **A stale-test miss on a changed toolchain names the component that
  changed.** The toolchain digest is made of the build inputs, the iyi
  version and description, the compiler's sha256, the LLVM library's path
  and sha256 (or static linking) and the linker driver's path, version line
  and sha256, and a miss said only "toolchain changed": a Windows fresh
  runner missed every receipt of a producer on another windows-2025 image
  that way, and which of the linker's path, version line or bytes had moved
  was never printed. Receipts and key files now keep each component as a
  digest of its own (`toolchain_parts`), and the miss reads, for example,
  `toolchain changed (linker version line, linker sha256)`; a receipt
  written before reads `toolchain changed (the receipt keeps no
  components)`. An imported record's components must carry those names and
  64-hex-digit values.

- **A daemon build uses the client's cache directory.** The daemon looks
  its cache directory up before it forks (the prelude analysis asks for
  it, and so does the default socket path), and the lookup is remembered
  for the process. A forked child swapped in the client's environment but
  kept that answer, so a client with another `IYI_CACHE_DIR`,
  `XDG_CACHE_HOME` or `HOME` had its objects, link templates and
  up-to-date record written into the daemon's directory. Its next direct
  build found nothing to reuse and built again, and the `CACHE_DIR` constant
  in its program named the daemon's directory. The child now forgets the
  remembered directory after the environment swap, and an adopted prelude
  takes the build's `CACHE_DIR`. The daemon is POSIX-only (Windows has no
  `fork`), so this was never wrong on Windows; Linux and darwin share the
  code path.

- **A daemon build reads the client's `IYI_PATH` entries, `CC`,
  `IYI_LIBRARY_PATH` and macOS target.** Like the cache directory, each
  was worked out in the daemon before it forked. An adopted prelude kept
  the daemon's search path, so a client with one more `IYI_PATH` entry
  got "can't find file" for a module a direct build found, and
  the predefined `PATH` and `LIBRARY_PATH` constants named the daemon's values.
  `CC` was a constant read when the compiler loaded, so the daemon linked
  with its own driver while the build's record named the client's. On
  macOS, `Config.host_target` (which reads `MACOSX_DEPLOYMENT_TARGET` and
  `SDKROOT`) was remembered for the process. Now an adopted prelude gets a
  search path and those constants made from the child's environment, `CC`
  is read at each link, and the macOS target is remembered only for the
  environment it was worked out under. A client whose `IYI_PATH` finds
  another prelude is still refused. The test and profiling hooks
  (`IYI_CUTOFF_BROKEN`, `IYI_SPAWN_BROKEN`, `IYI_FORK_TRACE`, `IYI_PROF`)
  stay the daemon's, as SPEC.md IV.1d now says.

- **Private closures hosted in carried artifact units have an owning-unit linkage suffix.** The suffix is `^unit:` and the lowercase hex of the unit's UTF-8 name, so a carried closure cannot collide with a closure the consumer generates. It applies to artifact production and bind filling, `--crystal` included, and can change private symbols and object bytes relative to older compilers. The public method ABI and closure calling convention are unchanged.

- **A `.iyimod` whose section table or sections run past the end of the file is refused before anything is allocated for it.**

- **Stale reach tracks class variables by identity.** Two types' class variables of one name were counted once.

- **Fix (runtime): classify `IyiHeap.release_run` as collector work under stale testing observation.** Calling `__iyi_release_pages` inside `release_run` without an `@[Effect(:collector)]` annotation recorded an unclassified external runtime call, marking every observed test run not reusable under RG3. Classifying `release_run` matches its callers (`close_run`, `age_idle`) and preserves receipt reuse on second runs.

- **Fix (compiler): observed artifact emission supports operator effect defs.** An observed build of a module with an operator-named `@[Effect]` def (such as `[]=` or `[]?`) renames the wrapped implementation with hex-encoded operator bytes rather than raw punctuation, so that serializing declarations into `.iyimod` artifacts preserves valid source text that consumer builds parse and adopt without syntax errors.

- **`iyi test` on a package with a dependency builds in a cold module
  cache (#246).** Its builds run at once (`-p`, six on twelve cores), and
  each fetched the dependency: every one but the first to rename its
  checkout into place stopped at `Directory not empty` and left its
  staging directory in the cache. rename(2) of a directory onto a
  non-empty one fails with ENOTEMPTY, and the fetcher took only EEXIST for
  the race. It now takes any refused rename for the race when the target
  holds a whole checkout, and removes its staging directory either way.
  `iyi test sqlite` in iyilang/sqlite with an empty cache, Linux: 0.22.0
  passed 1 of 6 tests and left 5 staging directories; now 6 of 6, none
  left.

## Gates

- **CI keeps the fixed-point compiler as a seed artifact (#402, Jason
  Waldrip).** When the fixed-point gate builds the compiler by itself, the
  shard that built it uploads the binary per host (`iyi-seed-<host>`, 30
  days) with its host and revision. Nothing consumes the seed yet.

- **iyi's own tests start moving from `spec/` into iyi: `test/`.** Five
  codegen examples (a range arm, pointer equality, two dispatches over
  generic instances' type ids, and a program that names both streams) are
  named cases in `test/language/*_test.iyi`, run by `iyi test test/` in
  the `iyi-tests` job and by `make iyi_test`, which `make test` includes.
  `test/MOVED.tsv` records each moved example, and `bench/test_ledger.py`
  fails when a moved case is deleted, renamed or skipped, or when its
  example is found again anywhere under `spec/`.
  `bench/selfhost_tests_exercise.sh` runs the tests with the hosted
  compiler and with stage one on every host and requires each test's
  output to be the same under both. Four examples of
  `iyi_case_equality_spec.cr` stay in `spec/`, because stage one refuses
  them (#309, jwaldrip). Ninety-four more followed, most of them parser
  examples and those of traits and their impls (#403, jwaldrip).

- The seven gates above run in the `selfhost`, `selfhost-darwin` and
  `selfhost-windows` jobs through `bench/selfhost_gates.sh`, as #181's does.

- These nine gates run in the same three jobs through
  `bench/selfhost_gates.sh`; `bench/native_elf_run.sh` runs in
  `selfhost-linux-arm64`.

- The self-host gates driver records the checked-out and source revisions
  for each run, and the self-host jobs keep every gate's complete log as an
  artifact, even when a gate fails.

- **The body-typing checks run as three independently runnable gates.**
  The second gate's checks and mutation proofs are split between parts 2
  and 3, with the same shared setup and only part 1 writing the fixture
  floors. The shard dealer also spreads gates that cannot fit alongside the
  largest gate under its default memory budget.

- **The self-host gates run as nine shards on each host, the body-typing
  gate is three, and the Windows shards start from one Linux job (#293,
  without its longer Linux limit).** `bench/selfhost_bodies_exercise.sh`
  took 2,810 s on GitHub's ubuntu-24.04 and about 85 minutes on its slower
  runners, which cancelled a Linux shard at its 90 minutes in three runs.
  The original gate became `bench/selfhost_bodies_1_exercise.sh` (every
  fixture against its floor, then the earlier checks and mutation proofs)
  and `bench/selfhost_bodies_2_exercise.sh`. The latter's work is now split
  between parts 2 and 3. They use `bench/lib/selfhost_bodies.sh`; each check
  and proof runs in one part, and only part 1 writes
  `bench/selfhost_bodies.floor`.
  `bench/selfhost_gates.sh` deals nine shards, and the Linux, darwin and
  Windows self-host jobs run nine each. The original nine-shard deal's
  heaviest shards held 44 minutes of gates on Linux, 33 on darwin and 84 on
  Windows by the weights then, where eight held 48, 36 and 95. The Linux
  limit stays 90 minutes. Current weights are in `bench/selfhost_gates.weights`.
  Windows shards need a new `selfhost-ir-oracle` job, which builds the
  compiler and exports the Linux LLVM references `native_ir_exercise`
  reads, instead of all the Linux shards. The nine darwin jobs that build
  their own debug `iyi` (the stale jobs, `darwin-std`, `darwin-heap22`
  and the siblings shards) run on GitHub's macos-15 unless the repository
  variable `DARWIN_DEBUG_JOBS_ON_MACS` is `true`. Each gate's verdict line
  carries its `seconds=`.

- **The lowering core's gate runs as two gates.** A train3 Linux job was
  canceled at its limit while `bench/selfhost_lower_core_exercise.sh` was
  the only gate assigned to its second lane (run 47292162549, job
  144903896586). The first part,
  `bench/selfhost_lower_core_1_exercise.sh`, holds the fixture comparison,
  the module floor and the earlier mutation checks. The second part,
  `bench/selfhost_lower_core_2_exercise.sh`, holds the rest. They share
  `bench/lib/selfhost_lower_core.sh`. The original 274 mutation call sites
  remain in order, 121 in the first part and 153 in the second. Only the
  first writes `bench/selfhost_lower_core_module.floor`. Each part's
  scheduling weight is its seconds in a Linux job that ran it alone, 1,730
  and 2,177 (jwaldrip/iyi run 47480333836); the one gate took 4,050 s at
  train4's tip (run 47406214944). Run on Linux, the two parts report 122
  and 155 caught mutations, the 277 the one gate reported there.

- **The calls gate runs as two gates, and part 4 of the body-typing gate is
  cut from part 1.** In #302's run 47488069430 two Linux shards each held
  one gate on a lane, on runners 1.5 to 1.7 times slower than the medians:
  `bench/selfhost_lower_calls_exercise.sh` took 4,645 s and
  `bench/selfhost_bodies_1_exercise.sh` 4,317 s, and their jobs ended 553 s
  and 887 s inside the 5,400 s limit. The calls gate is now
  `bench/selfhost_lower_calls_1_exercise.sh` (every check before the
  mutation proofs, then the proofs before "a class method through the bare
  generic name names its scope without type variables") and
  `bench/selfhost_lower_calls_2_exercise.sh` (the rest), which share
  `bench/lib/selfhost_lower_calls.sh`; each builds the port driver and
  compares every fixture with the hosted module, whose files its proofs
  read. `bench/selfhost_bodies_4_exercise.sh` makes the checks and proofs
  from "a recursive call targets the instance still being typed" on, which
  were the end of part 1. Each of the calls gate's 171 proof call sites and
  part 1's 71 is in exactly one part (86 and 85, 36 and 35); run on Linux
  the parts report 87 and 85 caught mutations, the one gate's 172, and 36
  and 35, part 1's 71. Dealt by the new
  weights, that run's seconds would hold the slowest shard to 64 of 90
  minutes on Linux (it was 81) and 89 of 150 on Windows (94); master
  0977f4780's darwin seconds would hold it to 50 of 120.

- **The self-host shards are dealt by each gate's largest share of a host's
  limit.** One deal serves Linux, darwin and Windows, and a gate's cost
  differs by host, so a deal by Linux seconds balanced Linux and left
  Windows uneven. A weight in `bench/selfhost_gates.weights` is now
  `max(linux, darwin * 5400 / 7200, windows * 5400 / 9000)`: each host's
  median-runner seconds, scaled by the Linux limit over that host's (#310).
  The rows are measured again from upstream runs 47544491229 and
  47614234822; the split body, calls, lowering core, pipeline, prelude,
  backend-select and self-compile gates keep the host figures of the
  earlier re-measurement, which has three or four samples each, and
  `selfhost_lower_globals_exercise` was weighed 966 and is now 1,670.
  Before setup, each host's longer lane in the largest shard takes 53 of 90
  minutes on Linux, 84 of 150 on Windows and 56 of 120 on darwin.

- **The Linux and Windows self-host shards run two gates at a time, within a
  memory limit (#296).** `SELFHOST_LANES=N` runs a shard's gates N at a time
  in `bench/selfhost_gates.sh`: lane 1 in the checkout, and every other lane
  in a git worktree of its commit under `SELFHOST_LANE_ROOT`, with the built
  compiler copied in, its sources given the checkout's newest source time so
  make does not rebuild the compiler there, and its own `IYI_CACHE_DIR`. A
  checkout that differs from its commit is refused. The gates of one moment
  fit `SELFHOST_LANE_MEMORY_MB` (12,500 unless set, 0 for none) by
  `bench/selfhost_gates.memory`, each gate's largest process on Linux: a
  gate that does not fit beside its shard's largest runs in lane 1 with it,
  and a gate with no row is taken at the largest row. `SELFHOST_GATE_PEAKS=1`
  prints each gate's largest process, to refresh the rows. On every host the
  shards are now dealt in two rounds, the large gates (two of them over the
  limit) first. The workflow runs two lanes on Linux and Windows and one on
  darwin; the repository variables `SELFHOST_LANES` and
  `SELFHOST_LANES_DARWIN` change that without a commit. In the pull
  request's run the Linux shards took 27 to 41 minutes where one gate at a
  time took 42 to 71, and the Windows shards 42 to 66 where they took 60 to
  94. `expected_refusal` in `bench/lib/mutation.sh` now hands its message to
  grep as a here-string: through a pipe, the body gates' trace could end in
  `printf`, and a caught proof read as invalid.

- **Twenty review fixtures for the three optimizer PRs above.** Each one
  fails against a broken copy that every fixture before it let through:
  six for the threading rules (a predecessor with a second predecessor, the
  inversion of the branch and of the incoming value, the successor's phi,
  a wrapper used outside the test, an `xor` with false), twelve for `cse`
  (a volatile or atomic store, a volatile `memset`, a call in the window, a
  store at a variable index or through another pointer, a `memset` at an
  offset or a variable index, the `sizeof` length with and without tail
  padding, the flag's address passed to a call, a constant that reaches the
  flag two levels down), one for the inliner's budget across callers and
  one for `deadfn` keeping a function called only from a raise path.
  `bench/native_opt_exercise.sh` goes from 99 to 117 broken copies caught,
  124 with the loop-header and marking-containment copies above.

- **The IR optimizer's gate runs optimized programs.** Until now
  `bench/native_opt_exercise.sh` compared IR with expected IR and ran
  nothing. Section 4c, on Linux x86_64, compiles each `native_cg` fixture
  the x86_64 backend takes and 24 generated programs
  (`bench/native_amd64_gen.py`) as written and after the default and the
  release tier, links them with `cc`, and requires the same output and exit
  status: 104 optimized runs, 73 of them of IR the tier changed. One broken
  copy (a store counted as having no effect) is caught by the runs alone,
  118 on that host. The runs do not reach the rules of PRs 278 to 280: five
  broken copies of those rules run equal on these programs, which is why
  the fixtures above carry them.

- **CI builds iyi with the compiler written in iyi, from the last seed.** The
  new `selfbuilt` job takes the fixed-point compiler master's self-host gates
  kept, has it build the branch's compile tool twice to identical bytes, and
  builds and runs every test under `test/` and `bench/std_*_test.iyi` with it,
  on Linux x86_64, macOS arm64 and Windows x86_64. No Crystal compiler runs.
  A branch that needs a compiler feature the seed lacks fails with that
  message until master keeps a newer seed. The job is not required yet
  (@jwaldrip).

- **The empty-prelude fixtures that call `getpid` link on Windows.** Six
  fixtures take the process id from kernel32's `GetCurrentProcessId` on
  Windows, as the hosted runtime's `Process.pid` does, and the lowering
  gates' tools expand a fixture's `flag?` for the oracle's target rather
  than the host, so a Windows host still compares them with the darwin
  module that calls `getpid`.

- **The ACME and autocert exercises draw Pebble's DNS port at random, so a
  Windows runner no longer fails them with "no port free for both TCP and
  UDP in 100 draws".** The port had to be free for TCP and UDP, and each
  draw bound TCP's port 0 and tried that port for UDP. Windows hands port
  0's binds out one after another, so a hundred draws tried one window of a
  hundred neighbouring ports, and a block refused for UDP there refused
  every draw (job 142405704991). Ports are now drawn at random from 10000
  to 32767 and bound for both; if a hundred fail, the refusals are counted
  by reason and, on Windows, the excluded port ranges are printed.

- **The stale gate's reach check prints a failing build's output.** One
  build of 141 failed on Windows with only its exit status
  (`bench/stale_callpath.sh`, job 142454517871); the build's own last 60
  lines now follow the line that names it.

- **The fetch gates' test certificates pass a strict verifier on the
  project's Mac.** `bench/fetch_helper/certs.sh` signs with the system
  `openssl`, which on the Mac is LibreSSL: it gave each leaf no authority or
  subject key identifier and signed it with SHA-1. Homebrew's Python 3.14,
  first on that Mac's PATH, verifies with `VERIFY_X509_STRICT`, so
  `bench/packages_proxy.sh` failed with "Missing Authority Key Identifier".
  Each leaf now carries both identifiers and a SHA-256 signature, as
  OpenSSL 3 writes by default.

- **The std/process exercise's two Windows UTF-8 refusals print in one
  order.** Each is a panic in a task of its own, and a panic prints its line
  as it is raised; the two tasks were started together, so on a busy runner
  the lines could reach stderr either way round, and the stale gates' RG2a
  (and RG2) read that as a changed output. The second task now starts once
  the first has answered; both refusals and their messages are still checked.

- **The fetch gate puts a file at the output path while the server holds
  the request, not after a fixed 0.3 s.** The helper refuses an output
  path that already holds something before it sends anything, so a helper
  slow to start on a busy Mac runner met the planted file at that first
  check and never reached the rename the no-replace proof breaks: the proof
  reported its own guard as missing. The gate now waits until the TLS
  server has counted the request. A helper made to start 0.6 s late misses
  the proof under the old wait and is caught under the new one.

- **Gates are limited, named and watched** (train 19). A run, a mutation check
  and each gate of a lane have a deadline and a heartbeat
  (`MUTATION_LIMIT`, `GATE_RUN_LIMIT`, `SELFHOST_GATE_LIMIT`, weights per
  gate): one that hangs is killed with its process tree and named, never
  counted caught, with its resources in the heartbeat; a run, a check and a
  lane's gate read no standard input; on MSYS the tree is found by MSYS's own
  parent links. A partial dispatch (`only_jobs`, shards, `gate_limit`) runs
  part of the gates of a run.

- **A release differential gate.** `bench/native_release_diff_exercise.sh`
  builds the programs of `bench/fixtures/release_diff` with the hosted compiler
  and with the port's tool at every tier and requires the same output and
  status; its mutation proofs break the optimizer, the register allocator, the
  frame and the selector and require a difference.
  `bench/native_regalloc_exercise.sh` proves on MIR, for both instruction
  sets, that values a call crosses in caller-saved registers are saved and that
  a copy between two spilled values of different slots is kept.

- **The compiler written in iyi builds and runs the std exercise programs
  (#307).** `bench/selfhost_std_programs_exercise.sh` builds stage one,
  then builds and runs each `bench/std_*_exercise.iyi` with it on macOS,
  Linux and Windows. `bench/selfhost_std_programs.floor` holds one row per
  program and host: `passes` (built, exit 0, its success line; such a row
  never falls), `fails` (stage one builds it and the program fails its own
  checks while the hosted build passes them) or `refused` (its first
  diagnostic). Linux passes 59 of 113, macOS 58 and Windows 57; the port
  builds one program wrong, `std_indexable`. A program with no row is
  printed as
  `UNLISTED` and does not fail the gate.

- **CI counts the examples iyi still writes as Crystal specs, per file
  (#306).** `bench/spec_census.py` compares every `spec/**/*.cr` file with
  Crystal at the commit iyi took its library from and counts the examples
  iyi added: 1,615 on the compiler side, held per file in
  `bench/spec_census.ceiling`, and 159 in the library, printed only. The
  docs job fails on an added example (`ABOVE CEILING`), a removed one
  (`LOWER THE CEILING`), a new spec file (`NO CEILING`) or a deleted one
  (`STALE ROW`); `SPEC_CENSUS_WRITE=1 python3 bench/spec_census.py`
  rewrites the rows. `--prove` adds one example and drops another in
  memory and needs both lines.

- **The fixed-point gate measures Linux x86_64 too.**
  `bench/selfhost_fixed_point_exercise.sh` now runs its three stages on
  Linux x86_64 hosts with 12 GB, building static ELF executables
  (`--target x86_64-unknown-linux-gnu`): stage two and stage three are
  byte-identical there as on macOS arm64. On tasus at c202c79c4 the
  stages peaked at 3.14, 3.37 and 3.48 GiB in 14, 80 and 84 s, and stage
  two builds each of the 28 samples byte-identically to stage one. On
  Linux the gate also proves itself: the typed pipeline's link is patched
  to append the running compiler's size to every executable it writes,
  the three stages are built again, and stage two and stage three must
  then differ. The gate took 436 s there.

- **The fixed-point gate measures Windows x86_64 too.** On Windows hosts
  with 12 GB it builds PE32+ executables (`--target
  x86_64-pc-windows-msvc`), and stage two and stage three are
  byte-identical: on tssh at e469cad44, 14,354,432 bytes (md5
  30cc26717fb436581cc68abd3fc84e1f). The stages peaked at 2,774, 3,485
  and 4,797 MB working set in 29, 75 and 87 s; stage two builds each of
  the 28 samples byte-identically to stage one, and the gate took 459 s.
  The mutation proof runs there too: the running compiler's path comes
  from `IYI_FP_SELF`, which each stage sets, since iyi's prelude has no
  executable path. An interrupt stops the running stage's compiler, which
  Windows does not stop with its parent, and restores the source.

- **The inline-macros gate's port dump declares the instance variables
  only an assignment types.** The hosted oracle dumps after
  `top_level_semantic`, whose type declaration processor guesses a
  variable such as `@index = Hash(Value, Int32).new` or `@sret_vreg = -1`
  in an `initialize` from the assignment (`type_guess_visitor.cr`). The
  port's driver stopped after the `new` stage and never ran
  `declare_guessed_instance_vars`, so it kept only the variables a getter,
  a written declaration or an initialize argument declares, and
  `X64Isel` in `native/amd64/isel.iyi` lost four. The driver now runs the
  stage, which also installs the type system its own `type_node_system`
  call used to. 41 floor rows rise by 68 declarations in all
  (`amd64/isel.iyi` 166 to 167, every declaration agreeing). The fixture
  `seminl_ivar_init.iyi` holds the case, and a broken copy that drops
  the guessed variables is caught by it.

- **The parser exercise dumps a tree in linear time, so step 2c of
  `bench/native_whole_program_exercise.sh` is no longer near its 30 s
  per-file bound.** `bench/lib/parse_corpus_diff.sh` gives every corpus
  file 30 s, and the dump of `src/std/unicode.iyi` took 10 s on the main
  box and 36 s on tneko (a timeout); `src/iyi/prelude.iyi` took 7 s and
  `src/std/math.iyi` 5.6 s. The parse was never the cost (0.02 s for
  `src/compiler/tools/parse.iyi` on the same files): the dump in
  `bench/selfhost_parser_exercise.iyi` built its text by appending to one
  string, a byte at a time for a string literal and a subtree at a time
  for a body, so a 48 kB table literal or a body of thousands of
  definitions was copied once per byte or per definition: prefixes of
  `unicode.iyi` of 52, 106, 193 and 365 kB took 0.31, 1.4, 4.5 and 10.7 s,
  seven times the input for 34 times the time. The dump
  now gathers its pieces in one array and joins them once: 0.05 s for
  `unicode.iyi`, 0.09 s for `prelude.iyi`, 0.23 s for `math.iyi`, now the
  slowest file. Its output is byte-identical on all 1,842 corpus files.

- **CI builds the compiler's own tool with itself, and checks the fixed
  point.** The pipeline gate's `src/compiler/tools/compile_native.iyi`
  root needs 12 GB of the host, down from 96: built the way the gate
  builds it, it reaches the link at a 3.49 GiB peak in 50 s on Linux
  x86_64 and 3.21 GiB in 47 s on macOS arm64. GitHub's ubuntu-24.04 and
  the project's Macs now build it, and the Macs run it against the hosted
  build (its `run-equal` row); GitHub's 7 GB macos-15 still skips it.
  `bench/selfhost_fixed_point.sh` is now
  `bench/selfhost_fixed_point_exercise.sh`, a self-host gate: the hosted
  compiler builds the tool (stage one), stage one builds it again (stage
  two), stage two builds it once more (stage three), and stages two and
  three must be byte-identical. It runs on macOS arm64 hosts with 12 GB
  (176 s on tmac, stages peaking at 3.58 GiB) and is host-limited
  elsewhere. With the root built, `src/compiler/PIPELINE.md`'s
  generated table is current again: the typed pipeline reaches and
  types 39,336 defs of the tool with no refusal and lowers 35,066, with
  18 lowering refusal sites left, all loop back-edge preemption checks.

- **Stage one is gated on every sample.**
  `bench/selfhost_samples_exercise.sh` builds each of the 28 programs of
  `samples/iyi` with the hosted compiler and with stage one, runs both and
  compares exit status, stdout and stderr. `bench/selfhost_samples.floor`
  holds one row per sample: `same`, or `refused` with stage one's first
  diagnostic. A sample that is the same stays the same; a refusal that
  becomes the same or changes its diagnostic needs a raise
  (`SAMPLES_RAISE=1`); a sample that builds and then prints something else
  always fails. 15 are the same and 13 are refused today. The gate runs
  wherever the self-host jobs run (a compiler or gate change, a push to
  master, the nightly run); a change to a sample alone does not select
  them, like a prelude or std change. On a host other than macOS arm64 the
  gate requires stage one to name the missing back end and is host-limited
  from there. Two broken copies of stage one are held to failing: one that
  refuses every build, and one that lowers the literal 42 as 43, so that
  `hello` builds and prints something else; the gate must measure that as
  `different` and the floor must reject it with and without a raise.

- **The self-hosted compiler's lowering spells an MSVC target as the hosted
  compiler does, and more of its gates pass on Windows.** For
  `x86_64-pc-windows-msvc` the lowering and the stage-two codegen slice
  escape each def's name (`.2A.Counter.23.increment`), count a repeated
  proc literal after the escaped name's first five characters, give the
  entry and every function with a handler the `__CxxFrameHandler3`
  personality, and mark no function `probe-stack`; on a Windows host a
  source file is spelled with `\` in a proc literal's name, a failed cast's
  place and a refusal. The port's own MSVC link names the C runtime the
  hosted empty prelude names (`msvcrt`, or `libcmt` for a static build).
  lower_calls, lower_cast, lower_core and lower_primitives compare every
  fixture for the MSVC target as well, on every host, so Linux and macOS
  hold the target's rules. lower_ensure's generated prelude and the
  `lowglob_cvar_lazy` fixtures name msvcrt for an MSVC target. native_source's
  subtraction proof reads a Windows exit status whole (32 bits, not a byte),
  and lower_calls' `call_expansion` provenance is host-limited on Windows as
  on Linux, since a panic there names no stack frame.
  Of the 14 gates that did not pass on a Windows host, 11 exit 0 there now
  and leave `bench/selfhost_gates.known`: compile, prelude, codegen,
  native_macro, native_source and lower_calls, lower_cast, lower_core,
  lower_ensure, lower_globals, lower_primitives. Three stay listed:
  lower_closure (MSVC exception handlers are not lowered), pipeline (hosted
  empty-prelude fixtures without `getpid` or compiler-rt) and inline_macros
  (five files measure under their plain rows there), each with its gap in
  `src/compiler/lower/NEEDS.md`.

- **The AArch64 codegen gate bounds every program it runs.**
  `bench/native_codegen_exercise.sh` ran its native fixtures, their hosted
  twins, the runtime-helper and thread-pointer programs and each broken
  copy's fixture with no time bound, so one that never ended (a broken
  copy's `wide.native` did) held the macOS job to its timeout. Each now runs
  under 20 s and fails by name when the bound ends it. The bound is the
  Perl alarm the regalloc, MIR-clean and isel-fold gates already used, now
  one `bench/lib/bounded_run.sh` that all four source.

- **Darwin's thread-yield control measures CPU held under load.** The
  hint's throughput ratio failed to distinguish it from the runtime on an
  18-core host, including before the stack-size change. The gate keeps its
  throughput bound and compares CPU per thread born against the hint, with
  alternating runs and a hint-against-hint negative control. It reuses the
  existing core count rather than relying on `sysctl` being on PATH.

- **Bench: std/autocert's exercise runs its own builds by the path it built them to.** `bench/std_autocert_exercise.sh` runs its plain and release binaries as `"$WORK/$name"` from a new `run_own <name>`, rather than passing their paths to `local_run`, so each run can be matched to its build in the driver's own text. Arguments, environment, output files, exit status and verdicts are unchanged; `local_run` still runs the artifact consumer and broken copies.

- **Fix (bench): separate search roots for import candidate shadowing in stale testing.** In `bench/stale_tests.sh` row 3, place candidate modules under dedicated `earlier` and `later` `IYI_PATH` entries with no project-root copy so the entry directory does not preempt resolver order. Verifies that an earlier search path without a candidate hits as a locator-only change, while a shadowed definition with an altered body misses and is named in the explanation.

- **Fix (bench): recognize BSD and GNU `stty -g` formats in std/term exercise.** On Darwin, BSD `/bin/stty -g` outputs `gfmt1:cflag=hex:...:lflag=hex:...` rather than GNU coreutils colon-separated hex fields. The pseudo-terminal driver now parses both formats when masking the kernel-managed `PENDIN` flag on Darwin, leaving unknown text unchanged.

- **Darwin panic dependency floor records `dladdr` and `dprintf` replacing `backtrace_symbols_fd` (SPEC.md III.9).** Commit 68c53c352 resolved boundary return addresses at `addr - 1` using `dladdr` and formatted panic frames to stderr with `dprintf` instead of `backtrace_symbols_fd`. The Darwin dependency floor (`bench/floor_base.sh`, `bench/dependency_floor.sh`, and exercise gates) updates its permitted symbol lists accordingly to match libSystem's interface without linking additional libraries. (Note: `dprintf` is not documented by Darwin as async-signal-safe).

- **Semantic backtrace equivalence for Darwin artifact verification.** Output comparison in standard library exercise gates (`bench/std_exercise.sh`, `bench/std_toml_exercise.sh`, `bench/std_websocket_exercise.sh`, `bench/std_big_exercise.sh`, and `bench/stale_equivalence.sh`) evaluates ordered semantic frames via `bench/frames_equivalent.py` when direct byte comparison fails on Darwin. Comparisons verify equal frame counts, positions, indices, images, and canonicalized function names while abstracting layout addresses, function size offsets, `~iyi` copy suffixes, a carried closure's `^unit:` suffix, and the number a build gave a closure that names its file and line, with plain-vs-optimized comparisons verifying non-frame text and frame sequence structure.

- **std/autocert's and std/acme's gates draw challtestsrv's DNS port free
  for UDP as well as TCP, std/autocert's says what did not come up when
  Pebble does not start, and eleven gates' failure output no longer dies
  in `tail`.** Windows CI jobs 139064806332, 139108403121 and
  139260265084 stopped at "the Pebbles or challtestsrv's DNS did not come
  up in 30 s:", and the three logs meant to say why were lost to "tail:
  option used in invalid context -- 3": `tail -3` is the old form GNU tail
  takes for one file only, so with two or three files Git bash's tail
  refused it, as GNU tail on Linux does; darwin's tail takes it.
  `bench/enum_exercise.sh`, `number_exercise.sh`, `release_cores.sh` and
  the std/acme, std/aead, std/autocert, std/compress, std/curve25519,
  std/idna, std/math and std/password gates used it on their failure
  paths, and use `tail -n` now (`tail -q -n 1` where one last line is
  wanted). The startup failed in 3 of 190 Windows runs from 11-16 to
  11-25 and in none of 183 on Linux and darwin. On a Windows 11 machine
  it failed once in 1,000 startups (300 idle, 300 beside 24 busy
  processes with CI's Python 3.14.10, 400 four at a time): both Pebbles
  answered and challtestsrv's DNS did not, its log ending "listen udp
  127.0.0.1:51592: bind: An attempt was made to access a socket in a way
  forbidden by its access permissions", and netstat showed UDP
  0.0.0.0:51592 and [::]:51592 held by the svchost of the DNS Client
  service, whose [::]:51592 had been bound 18 hours before. The gates drew
  that port as a free TCP port, which says nothing of UDP; challtestsrv
  binds it for both, logs the refused UDP bind and goes on serving DNS
  over TCP alone, and Pebble and the wait ask over UDP. The port is now
  drawn with a UDP bind on it as well, and drawn again while that is
  refused. Beside a process holding a random half of the UDP ephemeral
  range on 0.0.0.0, the old draw failed 17 of 40 startups on Linux and the
  new one none of 40; on Windows such a process of the same account does
  not block challtestsrv's bind on 127.0.0.1 (40 of 40 startups came up
  either way), only another account's does, as the DNS Client's. That
  CI's three failures were this collision is not shown - their logs were
  lost - but the wait ran its 30 s in each, as it does here. So that the
  next failure says which, the gate now names what did not answer - a
  Pebble's directory, with the addresses `localhost` names, or
  challtestsrv's DNS on its UDP port - with its last error and the times
  it waited between, and says of challtestsrv and each Pebble whether it
  is running or exited with which status, beside its log's last five
  lines.

- **The LSP gates read a Windows process's children by when it was
  created, and `bench/lsp_orphan_negative.py` no longer hangs or dies on
  its way out.** Windows CI job 139176708533 sat in "The language server
  holds its session, on Windows" for 51 minutes, from the session gate's
  last line to the job's limit: `lsp_orphan_negative.py`, run next,
  printed nothing. Before its first line it walks the held worker's
  processes (`descendants`), and that walk took kernel32's snapshot at its
  word on each process's parent. The snapshot names a parent by pid, and
  Windows hands a pid on once its process is gone, so a process whose
  parent has exited lists as the child of whatever has that pid now. Once
  the `cmd` a held compile starts is handed the pid that one of the gate's
  own ancestors, its parent gone, still names as its parent, the walk goes
  round for ever. On Windows 11 every gate process's chain of named
  parents ended at the free pid 14104; in 604 runs of the negative control
  (ten at once), one held compile's `cmd` was handed 14104, and that run
  hung exactly as CI's did, silent, its one thread in `descendants` at
  60 s and at 120 s, two hundred processes listed under it, `wininit.exe`
  among them. A `ping` handed its parent's exited parent's pid made the
  same cycle on purpose. The same reading put processes no step started
  among a proxy's children (the owner's `firefox.exe`), where the gate's
  kills land. A child now counts only if it was created no earlier than
  its parent, and a killed worker's are asked after by when it was
  created: the made cycle lists one child and ends. Step 60e kills the
  proxy's workers only: it killed every child, a console-less CI step's
  `conhost.exe` among them, and job 138159371238 stopped at that kill
  with "Access is denied". The negative control runs under the session's
  watchdog, which now prints the gate's own threads, every process under
  each live server and the server's last stderr lines (a server that
  never answers ends the negative control in 185 s with all three);
  `lsp_artifacts.py`'s builds are under it too. And a reader the orphan
  steps stopped waiting for no longer prints as the interpreter exits:
  job 138828714339's negative control died at "could not acquire lock for
  <_io.BufferedWriter name='<stdout>'> at interpreter shutdown" (exit
  127). Such readers stay quiet, and the negative control joins them, and
  each server's stderr reader, before it exits.

- **`bench/packages_resolve.sh` loses every fetch's race to another build
  (#246).** A `git` that finishes the other build's checkout while this
  one clones makes every fetch find its target taken: the build must take
  that checkout, run the code it holds and leave no staging directory.
  0.22.0 fails it at `Directory not empty`. POSIX only: Windows starts no
  shell script as `git`.

- **`bench/lsp_session.py`'s held compile (step 74a) lets go of its FIFO
  while the FIFO still has a name, and no longer hangs on macOS.** Twice on
  darwin CI (jobs 135494265207 and 137179880168) the step after 72j had no
  answer in 180 s, its worker in the top-level pass. The rest of that stack
  is a macro's `read_file` in `read(2)` on the FIFO the gate holds the
  compile with: the gate opened the FIFO's writer, unlinked the FIFO and
  closed the writer, and on macOS a reader still on its way out of
  `open(2)` can then miss the end of file and wait for a writer no path can
  bring. The kernel loses it, not iyi: a C reader and writer doing nothing
  else lost it in 36 of 4,800 rounds, `iyi check` in 4 of 1,600 and the
  step in 4 of 820 on the project's Mac (none on Linux), with nothing
  anywhere holding the FIFO but its reader. The FIFO is now renamed away,
  its writer closed, and the renamed path unlinked: lost in none of 4,800,
  800 and 600. New step 74b holds that order on every POSIX run; a release
  that closes an unlinked FIFO fails it every time.

- **The session gate's watchdog prints each thread's whole call graph on darwin.** Cut to iyi's own frames and to 40 lines, the hang above ended at the top-level visitor, a dozen frames above the `read` that held it. Now every thread's `ps -M` line and its call graph from `sample` are printed, up to 600 lines.

- **The failure proofs of the named bench gates are forced by construction, and their clocks are information.** Each proof runs its broken copy once and forces the planted defect with a copy-only hook that waits on a word, or with a structural check. A proof passes only on its exact whole-line verdict and status. Setup, rendezvous and hang failures have their own sentences and exit 76. No healthy check fails on a wall-clock bound, a retry count or an unmeasured threshold. Where a bound guarded a mechanism, it prints as a `measure:` line and the mechanism has its own forced proof. One guarantee is open and not forced: the parallel gate's 0.6 x K time-weighted occupancy, whose samples are information (`bench/parallel_exercise.sh`, lines 80 to 82). The gates are `chaos_exercise`, `concurrent_mark`, `heap_codegen`, `heap_drain`, `parallel_exercise`, `parallel_migrate`, `parallel_preempt`, `reuse_integrity`, `server_load`, `socket_exercise`, `spawn_eligible`, `std_gc_exercise`, `std_log_exercise`, `std_secure_dns_exercise`, `sweep_exercise` with `trim_stress`, and `thread_exercise`.
  Open, not settled here (each is also stated in its gate's header):
  - parallel gate: `IyiFiber.state` is a plain enum whose writers share no lock. The witnesses that read it end a missed observation at status 76, but its visibility is not proven.
  - parallel gate: whether the allocation load alone triggers a local collection is not judged by this gate. Allocation-triggered collection is proved in heap22 (`heap_local.iyi`, `inflight_check`), not here.
  - thread gate: termination concurrent with collection is not forced. Its failure is a hang in kernel teardown, and the IR check forces the cause rather than the interleaving. The source of the 0 to 2 healthy descriptor delta is not established, and the crash-to-exit-1 routing was checked only with simulated endings.
  - concurrent_mark: about thirty watchdog exits inside awk-generated overlays, and four generated fixtures, are neither routed through the shared helper nor individually forced. Each exits 76 with its own sentence by source reading, and the header lists them. A disabled deadline can leave a later hang unnamed. A launch failure in a registered `IyiThread.start` ends in the runtime's exit 1 with the native error, and cannot pass as a catch.
  - heap_drain: closing the c7 skip-path window is argued from the code. The stderr of the two original c3 failures on Linux and macOS is lost. A local alternate verdict (1 in 20) was reproduced and made impossible by construction.
  - std_secure_dns: the original intermittent failure ("the scripted servers did not start", job 134891405059, empty server log) is unexplained. The gate names the next occurrence (silent exit, crash, hang, import hang) and claims no cause. Windows was tested on windows-2022 only.
  - The lost Windows jobs 135889551336 and 135889551675 of run 44617368204 have no known cause. GNU `timeout` on every Windows pass is a possible cause, removed and not proven.
  - socket_exercise (`unixtcp`): one local darwin run failed with a panic backtrace. The cause is unknown; the gate now keeps the captured output on failure.
  Information only, printed as measurements and judged by no verdict: the ticker, the poller's response, the monitor's look interval and quantum, balance, hand-off (medians and longest wakes), the backstop, join, cancel timing, sampled occupancy (its samples; the 0.6 x K guarantee itself is open, above) and the tight-loop ratios; the thread gate's measurement lines for steps 3, 4b, 4c and 4d, and darwin's threads-born rate beside busy processes (`measure:`); and heap_drain's residency, RSS, arena growth, cold bytes and idle figures. The leak verdict of `concurrent_mark` detects a sweep that never frees an outgrown block. Partial retention is legitimate (0 or 1 of 8 outgrown blocks were kept in healthy runs), so that verdict makes no claim about partial leaks.

- **The darwin spinner step of `thread_exercise` is a forced observer.** One yield goes through a counter that records only after `thread_switch` returns, and the former ARM hint leaves it unanswered on the one run that proves it. Darwin's threads-born rate beside busy processes prints as one `measure:` line, one run each way, and is judged by nothing. The release gate holds a released thread at its allocator park and counts the threads out, with no five-second bound.

- **The listed-page count is counted once per clear, and proved on one thread.** `bench/unlist_count.iyi` plays a neighbouring adoption at a batch's first and last pages between the read and the clear, with no timing. The audit `IyiHeap.audit_listed` checks the count against the bits: the fix passes with `unlist: ok, the audit found no arena count off`, and the copy that also counts its lost clear fails on its one run with `FAIL: unlist: the audit found 1 arena count off: the arena counts 0 listed pages, its bits list 2`. The sweep stress keeps its eight-thread trim run and audits every arena count at each pause, where the first count off ends the program.

- **The pool count of `grows` is information, and a pool that starts one worker is refused by a forced check.** `spawn_eligible` prints how many of its workers four tasks started and judges only the first worker. The 0.22.0 gate's late-start runtime copy and its arrivedonly proof are removed along with the launch-count verdict they served.

- **Parallel clocks are information, and the mechanisms they guarded are forced.** The monitor's period, the quantum, the hand-off, cancel, give-up and speedup figures print as `measure:` lines. The hand-off call, the cancel post, the stale word after a switch and the socket move each have a forced copy that fails on its one run. The occupancy guarantee is the exception, listed above.

- **`stats` and `is_heap_ptr` wait for the runtime lock.** The std/gc gate holds the lock on another thread and checks that each verb answers only after the holder lets go, on the real module every run. The unlocked walks are forced copies (`-Dstats_force`, `-Dis_heap_force`) that fault on their one run.

- **The heap_codegen verifier pins one sentence per check, as heap_lend.sh does.** `c1` and `new-shared` are read at their unit's death, and every other copy at its partition's local collection (`sentence` in `bench/heap_codegen.sh`). `collect_here` in heap_codegen.iyi is a macro since cc7ba9a88, which makes the local collection the point that catches the copies pinned to it. A difference between two runs prints both runs' report lines.

- **Darwin CI jobs run on the project's Mac runners, each with its own compiler caches.** A fork's pull request runs them on GitHub's macos-15, and the Linux jobs run on GitHub's ubuntu-24.04: both ran on Namespace's runners from 2026-11-17 to 11-29. The Linux samples job's later gates run in a `samples-surfaces` job of their own.

- **`bench/array_tbaa.sh` holds on Windows.** Windows CI (job 137545872417)
  failed it two ways: Windows escapes a symbol's punctuation as `.XX.`
  (`*` is `.2A.`), so no `array_at`/`array_put` was recognised, and three
  `@size` reads in the program's main had lost the field's
  `getelementptr` to WinEHPrepare (above). The check reads names back
  unescaped, and reads the IR as codegen made it; its broken prelude is
  still refused on Linux and Windows. `spec/compiler/iyimod_spec.cr`'s
  "does not ship the body" reads the artifact's symbols back unescaped the
  same way.

- **The listed pages are counted before they are listed, and a chunk
  handed out on a listed page ends the program in the pause; both proved
  on one thread.** `bench/unlist_count.iyi`'s `listing:` check lists a
  slice's run with its cursor on the page it shares with the slice below,
  and the sweep gate's copy plays the refill adopting the batch below over
  that page between the slice's count and its bits
  (`IyiHeap.hold_listing`): counted first, the refill reads the page
  unlisted; the old order ("listorder") reads it listed before it is
  counted and fails on its one run with `FAIL: listed: a refill read listed
  a page a slice had listed and not yet counted`. The pause's audit now
  also reads every chunk whose head is on a listed page, which must be
  free, and a count off or a chunk handed out there ends the program in
  the pause: read at the trimmer's next look, as before, a block could read
  wrong first (a copy that unlists nothing did so once on macOS). The
  `adopted:` check takes a batch of the real heap with 64 allocations and
  collects; a refill that unlists nothing ("nounlist") fails there on its
  one run (`FAIL: listed: a pause found 64 chunks handed out on 96 pages
  still listed` on this Linux machine). The trim stress plays the same
  refill at every slice's first page beside the adjacent adoption, and
  prints how often (`IyiHeap.list_hits`). These replace the trim fix's
  first proofs, which spun 20 µs in the stress between the count and the
  bits: the fix, widened, met that window 1,357-8,579 times a run, and the
  old order failed at its first meeting and a refill that unlists nothing
  at the first pause, on run 1 in every gate run (three on this Linux
  machine, 12 vCPUs, one on macOS 26.6, Apple M2 Pro, 10 cores, the user's
  machine), but how often a timed window is met is not a verdict.

- **Check 10b (`cap:`) replays a warm run taken below a sweep slice's
  word, on one thread.** 28,672-byte chunks, the word picked where the
  last chunk beginning below the bound reaches into it; the run must end
  where its last chunk reaches under a page into the rest. A copy that
  cuts at the word fails there on 4 KB and 16 KB pages.

- **`bench/std_zstd_exercise.sh` expected Python to read a frame that
  reaches past its window.** It did up to libzstd 1.5.7. The CPython
  3.14.10 build `uv` installs since 2026-11-24 carries libzstd 1.6.0, which
  holds the offset to the declared window as RFC 8878 3.1.1.4 says and
  refuses the frame, so the oracle stopped before measuring anything. The
  expected verdict now follows the oracle's `zstd_version_info`. iyi still
  has to refuse the frame with its sentence.

- **The self-host gates catch the broken copies their merge reviews found
  (#262).** Twelve gates gain 23 checks, each with a mutation proof, for
  the copies of #184, #185, #186, #191, #194, #207, #208, #209, #225 and
  #254 that passed them: a Mach-O `ldst16` `PAGEOFF12` site read as
  `ldst32`, a two-digit octal escape, an `Or`'s end, `RangeLiteral`'s
  `exclusive`, the asm census's branch shapes, x86-64 start code's
  `environ`, `trunc` to the same width, swapped `icmp`/`fcmp` predicates,
  `icmp ule` of equal operands and `xor` folds, AArch64 unsigned condition
  codes, frame rounding and narrow `lsr`, the x86-64 imm8 boundaries and
  caller-saved tables, and the command driver's `-Oz` and `--threads`.
  `native_elf` already caught an executable `PT_GNU_STACK`.

- **The formatter parity floor holds the files #259, #260 and #262 added.**
  `src/compiler/ir/opt/escape.iyi` and 20 of the new fixtures format as the
  hosted formatter does, so `bench/selfhost_formatter_parity.floor` lists
  them: 142 files become 163. `escape.iyi` and `regalloc_linear.iyi` keep
  each trailing comment on its own line and each condition on one line,
  which both formatters leave as written.
