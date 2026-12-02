# Call lookup parity (slice S1c)

Status of the call lookup port (`method_lookup.iyi`, `match.iyi`, `restrictions.iyi`,
`call.iyi`, `call_error.iyi`, `default_arguments.iyi`) against the hosted call pass.
Measured on the pushed head by `bench/selfhost_semantic_calls_exercise.sh` and
`bench/selfhost_semantic_calls_census.sh`.

## Fixture parity (measured)

16 fixtures, 161 call sites: every `# call` line (the hosted lookup result), every
`# error` line (the first line of the hosted error, or `ok`) and every `# expand` line
(the argument list after default arguments are expanded) is byte-identical to the
hosted oracle. 28 guarded mutation proofs, each caught.

`# expand` lines: `DefaultArguments.expand` (positional and named arguments; a
parameter no argument reaches takes a copy of its default). The hosted oracle reads
the values from the hosted `expand_default_arguments` assignments. This fixture gate
still does not cover a magic-constant default or a splat: `supported?` answers false
for a splat or double splat, and `expand` refuses those calls. Positional splat
expansion and call-site magic defaults are proved by
`bench/selfhost_default_values_exercise.sh`, not by this oracle.

## Census over whole programs (measured)

`bench/selfhost_semantic_calls_census.sh` over the 45 whole-program entries
(`samples/iyi/*.iyi` and `src/compiler/tools/*.iyi`), run as
`CALLS_CENSUS_FILES=<list>`. Without the list the script walks every `src/compiler`
file, which is a survey, not the gate.

| Head | Entries loaded in the port | Sites reached | Typed by hosted | Identical |
|---|---|---|---|---|
| `494a4d338` (before the declarations trunk merge) | 17 | 729 | 567 | 331 |
| `2d522629b` (trunk `c3a301dae` merged) | 38 | 7,533 | 1,107 | 668 |

The floor was raised with `CALLS_CENSUS_RAISE=1` for every loaded entry. `basics.iyi`
rose from 79 to 80. `samples/iyi/generics.iyi` is at 19 against a floor of 20: a regression
from the hosted pass's generic implementers, which the port does not instantiate yet
(see the ranked gaps below). The floor is not lowered.

Still not loading: 29 entries (`src/compiler/tools/*` and some samples). The port
refuses or panics on them in the declarations pass (`can't implement Std::Enumerable,
it's a module`, `Compiler::Syntax::Lexer is not a class`, `undefined constant
valid_int_bits?`, `undefined constant ir_quote`, `undefined constant parse_operand`,
`can't find module 'compiler/syntax/ast'` on the typed-parity path). These belong to the
declarations slice.

## Typed parity on this slice's files (measured)

`bench/selfhost_typed_parity_exercise.sh` with `TYPED_PARITY_FILES` set to a list file
holding `method_lookup`, `restrictions`, `call`, `call_error`, `match` and
`default_arguments`: every file has 0 typed nodes matched. Their nodes are typed by the
bodies slice, which uses this lookup; the lookup is measured by the calls gate instead.

## Ranked gaps

1. **Generic implementers.** `impl Show for Box(T)`: an instance reads the traits its
   generic type includes (`GenericClassInstanceType#included_modules`), so `Box(Int32)`
   is accepted where `Show` is expected and the trait dispatch lists it
   (`sem_bodies_trait_generic_implementer`). `lookup_trait` still refuses a trait whose
   implementer is a generic type no call has instantiated. A call through a trait-typed
   value, or on a virtual receiver (`Ref+`, `Ref+.class`, a union holding one, a
   receiverless call on a virtual self), is typed over the implementers and subclasses
   that exist then; once the program is typed, `MainVisitor#recalculate_subclass_calls`
   (hosted `Call#on_new_subclass`) gives it an arm for every implementer, or every
   subclass a generic subclass's new instance adds, made later
   (`sem_bodies_trait_late_implementer`, `pipeline_trait_late_implementer`,
   `sem_bodies_virtual_late_subclass`, `pipeline_virtual_late_subclass`). With no
   dependency graph to re-type what the call's value flows into, a late arm that changes
   the call's type, one on a call with a block, or one on a virtual call dispatched on an
   argument, is refused by name; lowering refuses a call whose targets miss a member of a
   trait value's layout or a concrete subclass of a virtual receiver, and a class method
   dispatched over a virtual metaclass with more than one arm (`match_type_id against
   Ref+.class (hosted match.cr: virtual metaclass concrete types)`). A union or virtual
   value where a trait with associated
   types is expected (`def cont(x : Container)` given `(A | B)` of two implementers, or
   `Base+`) is accepted by hosted and refused by the port (`expected argument #1 to
   'cont' to be Container, not (A | B)`; `types/restrictions.iyi`), as it was before
   the trait work.
2. **`==` and index calls** (`Object#==`, `[]`, `[]?`, `[]=`), the most frequent shapes
   in the port's source. Several prelude overloads are declared inside macro loops, which
   the declarations slice expands (`S1bInlineMacros`); until it lands these are not
   reachable.
3. **`super`** is ported for non-generic class owners and dynamic selves. Named refusals cover
   blocks, captured blocks, proc literals, calls with blocks, missing recorded owners, non-class
   or generic owners and selves, generic ancestors, and omitted defaults that forward.
   **`previous_def`** remains pending.
4. **`call_error.cr`**: protected calls, named-argument errors, and the suggestions in
   `suggestions.cr`. `restrictions_augmenter.cr` and the rest of `call.cr` follow.
5. **A restricted splat parameter** (`Array#push(*values : T)` with a restriction): the
   port refuses it; the hosted pass answers `none` for `# call`.
6. **Free variables** (`forall T`): the port refuses them; the hosted pass says
   `undefined constant T`.
7. **Known text differences:** the hosted pass prints a file's module as `Name:Module`
   and the port prints `Name` (a renderer gap in `ModuleType#to_s`, owned by the types
   slice). The same gap names a module's class type `M.class` where hosted says
   `M:Module`; in `samples/iyi/std_iterator.iyi` this is what still costs the typed
   parity gate its `Iterator.of` nodes.
8. **Default arguments:** this calls fixture gate still does not cover magic-constant
   defaults or splats. The default-values gate proves call-site `__LINE__`,
   `__END_LINE__`, `__FILE__` and `__DIR__` for positional omission, two calls of the
   same signature, a wrapper forced by a normal default, named in-order omission,
   supported out-of-order omission, explicit overrides, and a nested call whose
   coordinates stay in its own file. File and directory values are the emitted string
   constants; line and end-line values are the executable bytes. `pointerof(@c)` plus
   `puts` is not that proof: the native string object has a type-id header, so that
   pointer lands on the length field. Macro-generated calls are not original-source
   parity: `Location` is a flat filename and line, with no VirtualFile line-origin
   map, and this pass does not invent one. `Proc#call(*args : *T)` is still refused
   at lookup (`expected type, got *T`) before this expansion, so `lowglob_cvar_lazy`
   is not a consumer this base can prove. A primitive splat with no `*T` restriction
   does become an arity-specific target; lowering then refuses the missing receiver,
   not the splat.
9. **A local assigned only in an emptied branch** (bodies slice, `main_visitor.iyi`;
   older than PR 274, found while reviewing it, not fixed). The branch's filter leaves
   the value no type, so the assignment has none; the hosted pass still declares the
   local and types its later read `Nil`, the port leaves the read untyped, and with it
   the def's return and the call. For `pick(Leaf.new)`, where `Pair` has `other` and
   `Leaf` does not:

   ```
   def pick(node : Leaf)
     unless node.is_a?(Leaf)
       found = node.other
     end
     found
   end
   ```

   The hosted typed dump has `Var Nil` for the last line, `Expressions Nil` for the
   body and `Call Nil` for the call; the port's dump has none of the three. No fixture
   holds it, since the typed-bodies fixtures are compared exactly.
10. **Impl checks decided by name, not by instance** (`top_level.iyi`
    `check_impl_answers`, `check_impl_default_collision`). Restrictions are compared
    as the hosted lookup reads them where the port can name the type without building
    an instance: plain types by their ancestors, aliases, unions in any order,
    metaclasses, a generic target's parameters and its `self`, generic instances by
    their arguments, a `forall` name (which the hosted lookup raises on, so it answers),
    and block arities. Where the answer still depends on an instance, the impl is
    refused: `not ported: impl …, whether NAME answers the trait's requirement` or
    `… whether NAME collides with a method another trait of the type answers`. The
    shapes that meet it:
    - A requirement answered by a method of a generic ancestor (`class Sub < Base(Int32)`
      with the method in `Base(T)`) whose restriction names `T` or `self`: hosted reads
      it in the instance (`abstract_def_checker.cr:263-275`, `type_lookup.cr:78-84`).
    - A requirement whose two restrictions differ only through ancestors of a type that
      is not plain: a generic instance against a module it includes
      (`Box(Int32)` against `Comparable(Box(Int32))`), a tuple against a wider tuple
      (tuples are covariant, `types.cr:2885`), a metaclass against another; and a
      restriction the port does not resolve here (a proc type, `typeof`, `NamedTuple`,
      a splat argument), which hosted looks up and compares (`check_arg`, 323-344). A
      splat generic target's `self` (`iyi_implementer`, 283) is the same.
    - A default of a parameterised trait whose restriction names the trait's parameter
      or `self`, met by another trait's default or by a second impl of the same trait
      (`Conv(String)` beside `Conv(Int32)`): hosted reads each in its instance
      (`iyi_same_method`, `iyi_restriction_type`, 1983-2014).
    - A restriction one side resolves and the other does not, unless both are
      unresolved paths, compared as written (`iyi_same_restriction?`, 2002-2008).
    A union's members are compared without the virtual type hosted gives a class among
    them (`type_lookup.cr:232`). `with … yield`, whose block arity of 1 the hosted parser
    sets (`parser.cr:7690`), does not parse here.
    `check_impl_target_declared_below` is not ported: the port's refusal is the hosted
    first line (`undefined constant W`) without the line that names where `W` is
    declared. A supertrait with arguments (`trait Ord(T) : Cmp(T)`) does not parse.
    Requirement shapes hosted answers that the port refuses with `not ported:` besides
    those above: a bare generic against its instance (`x : Box` for `x : Box(Int32)`),
    an instance against `Object` or `Value`, `self` of a generic target against
    `Object`, `_`, and a numeric generic argument (`StaticArray(Int32, 3)`).
11. **Derive** (`top_level.iyi` `expand_derive`). A derive's macro is found among the
    file's own macros and the ones it imported; an imported macro called any other way
    is still not expanded. `TypeNode#<=` is answered from the type's ancestors, the
    only type question a derive macro is answered. The generated defs are not marked
    as the derive's (`Def#iyi_from_derive?`), which the artifact writer reads. What a
    macro's expansion declares is in no file for the declaration dumps, as hosted's
    VirtualFile is; the inline macros dump reads it back to its site, as its oracle does.
    A field typed `self`, `self?`, `Array(self)`, `Name.class` or `Union(Int32, String)`
    is refused by name under derive, as are a union of a type and a generic module
    instance it includes, and a member whose generic superclass is bound through a splat.
    Outside derive, a non-generic subclass of a generic instance (`class GSub <
    GBase(Int32)`) keeps the bare generic as its superclass
    (`resolve_pending_generic_superclasses` fixes only generic subclasses), so an ivar
    typed `GSub | GBase(Int32)` is `GBase(T)` where hosted has `GBase(Int32)+`, and
    `Name | Show` stays a union where hosted folds it into `Show`. Ivar and def argument
    types print a splat generic's union argument and a union of procs without hosted's
    parentheses (`Many(Int32 | String, Ref)`, `Int32 -> Nil | String -> Nil`).
12. **Found in review, not chased.** `T.class` in a generic body (`T doesn't have a
    metaclass`); a method's `forall U` not bound by a parameter restriction
    (`undefined constant U`); `uninitialized T` and a `lib` body without the III.13
    unsafe check; a macro interpolation dumped with one more `Expressions` wrapper
    than the hosted tree has. An alias of a generic used as a field type
    (`@x : Boxed(String)` with `alias Boxed = Box`) dumps as `Box(T)` where hosted
    has `Box(String)`. `tools/typed_dump.iyi` does not normalize an imported file's
    nodes as hosted does, so the typed parity gate undercounts files that import:
    normalizing would raise `collections` 533 → 543, `immutable` 370 → 374 and
    `std_iterator` 175 → 187 matched nodes (measured on the branch, not committed).
    Calls through a trait value still refused by name: a receiver that is a union
    holding a trait (`a dispatched call on unsupported receiver Show`), a `Show?` field
    of a struct, and overloads dispatched on an argument through a trait receiver.
    False type errors where hosted accepts, all older than the trait work: `@item ==
    @item` through a trait value (`undefined instance variable '@v' for Box(Int32)`,
    the same without a trait), `@item.class` (`primitive class without a declared
    return type`), and a parameterised trait value with a generic implementer
    (`@c : Conv(Int32)`: `type mismatch for return type: expected Int32, got T`). A lib
    fun written by `{% if %}` in a lib body is dumped where hosted leaves it out, and
    enum members written by an inline `{% for %}` are missing from the dump. `"#{@v}"`
    with `@v : Ref` holding a `Kid` prints `Ref` where hosted prints `Kid` (`to_s` on a
    virtual value).


## Entry points

- `CallRecalculation.recalculate` takes argument nodes and types literal arguments
  (the fixture seed).
- `CallRecalculation.recalculate_signature(rec_type, ts, signature, explicit)` takes a
  `CallSignature` of already-typed arguments and returns the same `CallTarget`. The
  bodies slice calls this one.
- `DefaultArguments.supported?(rec_def, args, named_args)` then
  `DefaultArguments.expand(rec_def, args, named_args) : Array(ASTNode)`: the argument
  list the expanded def is called with. The bodies slice calls these from `visit(Call)`.
