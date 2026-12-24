require "../syntax/ast"
require "../syntax/transformer"
require "../types"

module Iyi
  # iyi: the broken copies `bench/spawn_eligible.sh` proves its compiler
  # checks with (SPEC.md III.4.15, III.4.16), each turning one mechanism
  # off, as `IYI_RELEASE_IMPORT=0` is `release_cores.sh`'s: `remote` names
  # no module in a reason, `fallback` gives `iyi check` no note unasked,
  # `moves` prints no line for a spawn a rebuild moved, `retired` answers
  # `spawn_parallel` as any undefined method and `serial: true` as any
  # missing parameter, `reaches` writes an artifact
  # without what its functions reach (`IyiMod::Section::Reaches`),
  # `headers` reads a function from an artifact as reaching nothing,
  # `robust` writes an artifact that leaves out state under any claim its
  # build proved, as if every claim held for every importer, `callbacks`
  # walks no def of std or the prelude (`ShareReach#enqueue`), `claimed`
  # leaves a module's spawn in parallel on a claim proven for its producer
  # alone (`Program#iyi_settle_claimed_spawns`), `modulereach` stores a std
  # module's claim its proof did not cover every def of, and `modulepass`
  # takes a stored one past an importer's override (`reach_module_proof.cr`).
  # And `bench/std_unit_exercise.sh`'s
  # (SPEC.md III.4.18): `unit-capture` lets `spawn(in: u)`'s block capture
  # what is not Share, and `unit-answer` lets its task answer what is not.
  # And `bench/std_lazy_tables_exercise.sh`'s `probeused` counts a
  # definition probe's statements as code that runs
  # (`Program#iyi_mark_reached_constants`). Read once; empty in every
  # other run.
  SPAWN_BROKEN = (ENV["IYI_SPAWN_BROKEN"]? || "").split(',')

  # iyi: a `g.spawn` the cleanup classified (SPEC.md III.4.15): where its
  # name is written, why it stays in its spawner's unit (nil when it runs
  # in a unit of its own), and whether std or the prelude wrote it.
  # *asked* is a spawn that spelled its placement, `unit: :new`, `unit:
  # :same` or `in: u` (III.4.16, III.4.18), which no change elsewhere can
  # move, and *into* the `Unit` an `in:` names, as written. *owner* is the
  # def the spawn is written in, as a reader names it (`App::Work.crunch`;
  # empty at a module's top level), and *digest* the block's text, hashed:
  # the spawn's name in a module's artifact (`IyiMod::SpawnRecord`).
  # *pinned*, in a `-Dheap_partitions` build, says why the spawn's unit
  # runs in the shared heap rather than a heap of its own: its block
  # reaches an owning type that does not keep the lend protocol (heap22
  # `pinned:`, SPEC.md III.4.19); nil when it does not.
  record SpawnSite, location : Location, reason : String?, std : Bool,
    asked : Bool = false, owner : String = "", digest : String = "", into : String? = nil,
    pinned : String? = nil do
    def parallel? : Bool
      reason.nil?
    end
  end

  # iyi: a `Unit.new` or `SharedProc.of` the cleanup pointed at its
  # `pinned: true` instance (heap22), with why, for the artifact's pin
  # bits and the note.
  record PinSite, location : Location, call : String, reason : String

  # iyi: a spawn the cleanup moved to the pool on the strength of a
  # `@[SafeReach]` its block reaches through a call, in a build that writes
  # artifacts: the call, the `spawn` def it was pointed away from, its
  # site's index in `Program#iyi_spawn_sites`, and each claim it stood on,
  # by the state's `object_id`, with the reason it stays in its unit if
  # that claim does not hold for every importer (`Program#iyi_settle_claimed_spawns`).
  record ClaimedSpawn, node : Call, spawn_def : Def, site : Int32, claims : Array({UInt64, String})

  class Program
    # Every spawn site the cleanup classified, in the order it met them;
    # one per instantiation of the def the call is in.
    getter iyi_spawn_sites = [] of SpawnSite

    # Every `Unit.new` and `SharedProc.of` the cleanup pinned (`PinSite`).
    getter iyi_pin_sites = [] of PinSite

    # The spawns placed in parallel on a claim, in a build that writes
    # artifacts (`ClaimedSpawn`).
    getter iyi_claimed_spawns = [] of ClaimedSpawn

    # A spawn compiled into a module's artifact runs in every program that
    # imports the module, and a `@[SafeReach]` this build proved holds for
    # this program: another may call the module's writer from a parallel
    # task, or after its first. So a spawn written in a module this build
    # writes an artifact for runs in parallel on a claim only when the
    # claim holds for every importer (`ReachProof#robust?`); otherwise it
    # goes back to its unit, here, once the proof has run and before code
    # is generated. Before this, a module whose `scan_all` spawned tasks
    # reading a `SEEN` claimed behind a lock was written with those tasks
    # in parallel, and a consumer appending to `SEEN` through an unlocked
    # function - which its own build from source refused the claim for -
    # ran beside them (`bench/spawn_fuzz.py`, SPEC.md III.4.15).
    # `IYI_SPAWN_BROKEN=claimed` leaves every such spawn in parallel.
    def iyi_settle_claimed_spawns : Nil
      return if SPAWN_BROKEN.includes?("claimed")
      @iyi_claimed_spawns.each do |claimed|
        site = @iyi_spawn_sites[claimed.site]
        location = site.location.expanded_location || site.location
        file = location.filename
        next unless file.is_a?(String) && file != @filename && @iyi_module_paths.has_key?(file)
        held = claimed.claims.find { |(key, _)| !@iyi_reach_robust.includes?(key) }
        next unless held
        claimed.node.target_defs = [claimed.spawn_def]
        # A plain spawn takes nothing but its block: the `pinned: true` a
        # pinned crossing passed `spawn_pooled` goes with it (heap22).
        claimed.node.args.clear
        claimed.node.named_args = nil
        @iyi_spawn_sites[claimed.site] = site.copy_with(reason: held[1], pinned: nil)
      end
    end

    # The notes on spawns, once the cleanup has met every spawn: one per
    # place and verdict, since a def typed for two `T`s classified its
    # spawn twice, usually alike. `--explain-spawn` notes every spawn of
    # the program's own, and `--explain-spawn-std` std's and the prelude's
    # too; a path whose warnings are excluded (`lib` by default) is left
    # out of the first. `iyi check` notes, unasked, each spawn the
    # compiler kept in its spawner's unit in a module of the program's own
    # (`ExplainSpawn::Fallback`, SPEC.md III.4.16): the cliff a spawn falls
    # off when a type it captures stops being Share, said where the author
    # looks before a build.
    def iyi_note_spawns : Nil
      level = @warnings.explain_spawn
      return if level.none? || (level.fallback? && SPAWN_BROKEN.includes?("fallback"))
      seen = Set({String, String?}).new
      @iyi_spawn_sites.each do |site|
        location = site.location.expanded_location || site.location
        next if !level.all? && (site.std || @warnings.ignore_warning_due_to_location?(location))
        next if level.fallback? && (site.asked || site.parallel? || !iyi_own_file?(location.filename))
        next unless seen.add?({location.to_s, site.reason})
        if reason = site.reason
          @warnings.add_note(location, "spawn stays in its spawner's unit (SPEC.md III.4.18): #{reason}")
        elsif into = site.into
          @warnings.add_note(location, "spawn runs in the Unit `#{into}`: `in:` asks for it, every capture is Share, and so is what it answers (SPEC.md III.4.18)")
        elsif site.asked
          @warnings.add_note(location, "spawn runs in a unit of its own: `unit: :new` asks for it, and every capture is Share (SPEC.md III.4.16)")
        else
          @warnings.add_note(location, "spawn runs in parallel, in a unit of its own: every capture is Share, and nothing it reaches is module state that is not (SPEC.md III.4.15)")
        end
      end
    end

    # Whether *filename* is the program's own: under the project's root -
    # the entry's directory unless a root was given - and not std's, the
    # prelude's or a dependency's checkout outside it.
    private def iyi_own_file?(filename : String | VirtualFile | Nil) : Bool
      return false unless filename.is_a?(String)
      root = iyi_project_root || @filename.try { |entry| File.dirname(entry) }
      return false unless root
      !Iyi.path_under?(File.expand_path(filename), File.expand_path(root)).nil?
    end

    getter(cleanup_transformer : CleanupTransformer) do
      CleanupTransformer.new(self)
    end

    def cleanup(node, inside_def = false)
      transformer = self.cleanup_transformer
      transformer.inside_def! if inside_def
      transformer.top_level = node unless inside_def
      node = node.transform(transformer)
      check_discarded_result(node) unless inside_def
      puts node if ENV["AFTER"]? == "1"
      node
    end

    def cleanup_types
      transformer = self.cleanup_transformer

      after_inference_types.each do |type|
        cleanup_type type, transformer
      end

      self.class_var_initializers.each do |initializer|
        initializer.node = initializer.node.transform(transformer)
      end
    end

    def cleanup_type(type, transformer)
      case type
      when GenericClassInstanceType
        cleanup_single_type(type, transformer)
      when GenericClassType
        type.each_instantiated_type do |instance|
          cleanup_type instance, transformer
        end
      when ClassType
        cleanup_single_type(type, transformer)
      else
        # no need to clean up
      end
    end

    def cleanup_single_type(type, transformer)
      type.instance_vars_initializers.try &.each do |initializer|
        initializer.value = initializer.value.transform(transformer)
      end
    end

    def cleanup_files
      tempfiles.each do |tempfile|
        File.delete?(tempfile)
      end
    end
  end

  # This visitor runs at the end and does some simplifications to the resulting AST node.
  #
  # For example, it rewrites and `if true; 1; else; 2; end` to a single `1`. It does
  # so for other "always true conditions", such as `x.is_a?(Foo)` where `x` can only
  # be of type `Foo`. These simplifications are needed because the codegen would have no
  # idea on how to generate code for unreachable branches, because they have no type,
  # and for now the codegen only deals with typed nodes.
  class CleanupTransformer < Transformer
    @transformed : Set(Def)

    # The current method we are processing
    @current_def : Def?

    # iyi: the program's top-level code, where a captured top-level
    # variable's assignments are looked for (`check_thread_capture_assigned_once`).
    property top_level : ASTNode?

    def initialize(@program : Program)
      @transformed = Set(Def).new.compare_by_identity
      @exhaustiveness_checker = ExhaustivenessChecker.new(@program)
      @def_nest_count = 0
      @last_is_truthy = false
      @last_is_falsey = false
    end

    def inside_def!
      @def_nest_count += 1
    end

    def after_transform(node)
      case node
      when And, Or, If, RespondsTo, IsA, Assign
        # Nothing
      when BoolLiteral
        if node.value
          @last_is_truthy = true
        else
          @last_is_falsey = true
        end
      when Not
        if @last_is_truthy
          @last_is_falsey = true
          @last_is_truthy = false
        elsif @last_is_falsey
          @last_is_truthy = true
          @last_is_falsey = false
        else
          reset_last_status
        end
      when NilLiteral
        @last_is_falsey = true
      when Nop
        @last_is_falsey = true
      else
        if node.type?.try &.nil_type?
          @last_is_falsey = true
          @last_is_truthy = false
        else
          reset_last_status
        end
      end
    end

    def reset_last_status
      @last_is_truthy = false
      @last_is_falsey = false
    end

    def compute_last_truthiness(&)
      reset_last_status
      yield
      {@last_is_truthy, @last_is_falsey}
    end

    def transform(node : AnnotationDef)
      @program.check_call_to_deprecated_annotation node

      node
    end

    def transform(node : Def)
      node.hook_expansions.try &.map! &.transform self
      node
    end

    def transform(node : ClassDef)
      super

      # check superclass for deprecation if the node isn't deprecated
      #
      # iyi: the declared type and its superclass are the ones the
      # declaration resolved. Looking `node.name` up again went through
      # `node.type`, which is `Nil` by now, so from the root: a nested
      # type was never found, and a type named like its own package
      # module, `struct Fraction` in `module fraction`, found the module
      # by its old spelling and warned that the declaration should say
      # `Repro::Fraction` (#318).
      if (type = node.resolved_type?) && !type.annotation(@program.deprecated_annotation)
        if (superclass = node.superclass).is_a?(Path) && (stype = superclass.type? || type.superclass)
          @program.check_deprecated_type(stype, superclass)
        end
      end

      node.hook_expansions.try &.map! &.transform self
      node
    end

    def transform(node : Include)
      node.hook_expansions.try &.map! &.transform self
      node
    end

    def transform(node : Extend)
      node.hook_expansions.try &.map! &.transform self
      node
    end

    def transform(node : ModuleDef)
      super
      @program.check_discarded_result(node.body)
      node
    end

    def transform(node : FileNode)
      super
      @program.check_discarded_result(node.node)
      node
    end

    def transform(node : Expressions)
      if exp = node.single_expression?
        return exp.transform(self)
      end

      exps = [] of ASTNode

      node.expressions.each_with_index do |exp, i|
        new_exp = exp.transform(self)
        @program.check_discarded_result(new_exp) if i < node.expressions.size - 1

        # We collect the transformed expressions, recursively,
        # by flattening them. We stop collecting when there's
        # a NoReturn expression, next, break or return.
        break if flatten_collect(new_exp, exps)
      end

      node.expressions = exps
      node
    end

    def flatten_collect(exp, exps)
      exp = exp.single_expression
      if exp.is_a?(Expressions)
        exp.expressions.each do |subexp|
          return true if flatten_collect(subexp, exps)
        end
      else
        exps << exp
        if exp.is_a?(Break) || exp.is_a?(Next) || exp.is_a?(Return) || exp.no_returns?
          return true
        end
      end
      false
    end

    def transform(node : Case)
      @exhaustiveness_checker.check(node) if node.exhaustive?

      if expanded = node.expanded
        if node.exhaustive?
          replace_unreachable_if_needed(node, expanded)
        end

        return expanded.transform(self)
      end

      node
    end

    # If any of the types checked in `case` is an enum, it can happen that
    # the unreachable can be reached by doing `SomeEnum.new(some_value)`.
    # In that case we replace the Unreachable node with `raise "..."`.
    # In the future we should disallow creating such values.
    def replace_unreachable_if_needed(node, expanded)
      cond = node.cond
      return unless cond

      if cond.is_a?(TupleLiteral)
        return unless cond.elements.all?(&.type?) &&
                      cond.elements.any? { |element| has_enum_type?(element.type) }
      else
        cond_type = cond.type?
        return unless cond_type && has_enum_type?(cond_type)
      end

      an_if = find_unreachable_parent(expanded)
      unless an_if
        node.raise "BUG: expected to find Unreachable node"
      end

      an_if.else = build_raise("Unhandled case: enum value outside of defined enum members", node)
    end

    def has_enum_type?(type)
      if type.is_a?(UnionType)
        type.union_types.any?(EnumType)
      else
        type.is_a?(EnumType)
      end
    end

    def find_unreachable_parent(expanded)
      # An expanded case is either a series of if/else, or
      # a bunch of assignments and then a series of if/else.
      # The if/else chain always comes last.
      if expanded.is_a?(Expressions)
        expanded = expanded.expressions.last
      end

      while expanded.is_a?(If)
        if an_else = expanded.else
          if an_else.is_a?(Unreachable)
            return expanded
          else
            expanded = an_else
          end
        end
      end
      nil
    end

    def transform(node : StringInterpolation)
      # See if we can solve all the pieces to string literals.
      # If that's the case, we can replace the entire interpolation
      # with a single string literal.
      pieces = node.expressions.dup
      solve_string_interpolation_expressions(pieces)

      if pieces.all?(StringLiteral)
        string = pieces.join(&.as(StringLiteral).value)
        string_literal = StringLiteral.new(string).at(node)
        string_literal.type = @program.string
        return string_literal
      end

      if expanded = node.expanded
        return expanded.transform(self)
      end
      node
    end

    private def solve_string_interpolation_expressions(pieces : Array(ASTNode))
      pieces.each_with_index do |piece, i|
        replacement = solve_string_interpolation_expression(piece)
        next unless replacement

        pieces[i] = replacement
      end
    end

    private def solve_string_interpolation_expression(piece : ASTNode) : StringLiteral?
      if piece.is_a?(ExpandableNode)
        if expanded = piece.expanded
          return solve_string_interpolation_expression(expanded)
        end
      end

      case piece
      when Path
        if target_const = piece.target_const
          return solve_string_interpolation_expression(target_const.value)
        end
      when StringLiteral
        return piece
      end

      nil
    end

    def transform(node : ExpandableNode)
      if expanded = node.expanded
        return expanded.transform(self)
      end
      node
    end

    def transform(node : Assign)
      reset_last_status

      if void_lib_call?(node.value)
        node.value.raise "assigning Void return value of lib fun call has no effect"
      end

      target = node.target

      # Ignore class var initializers
      if target.is_a?(ClassVar) && !target.type?
        return node
      end

      # This is the case of an instance variable initializer
      if @def_nest_count == 0 && target.is_a?(InstanceVar)
        return Nop.new
      end

      if target.is_a?(Path)
        const = target.target_const.not_nil!
        return node if !const.used? || const.cleaned_up?

        unless const.value.type?
          node.raise "can't infer type of constant #{const} (maybe the constant refers to itself?)"
        end

        if const.value.type.no_return?
          node.raise "constant #{const} has illegal type NoReturn"
        end
      end

      node.value = node.value.transform self

      unless node.value.type?
        return untyped_expression node
      end

      if target.is_a?(Path)
        const = const.not_nil!
        const.value = const.value.transform self
        const.cleaned_up = true
      end

      if target == node.value &&
         # This condition is because the interpreter will generate expressions
         # like `$~ = $~` in multidispatches, and that's fine.
         !(target.is_a?(Var) && target.special_var?)
        node.raise "expression has no effect"
      end

      # We don't want to transform constant assignments into no return
      unless node.target.is_a?(Path)
        if node.value.type?.try &.no_return?
          return node.value
        end
      end

      node
    end

    def transform(node : MultiAssign)
      expanded = node.expanded

      if node.values.size == 1 && expanded
        # the expanded node always starts with `temp = {{ node.values[0] }}`;
        # `temp_assign` is this whole Assign node and its deduced type is same
        # as the original RHS's type
        temp_assign = expanded.as(Expressions).expressions.first
        type = temp_assign.type?

        # if the Assign node's RHS is untyped, this and all following
        # assignments are unreachable
        unless type
          return untyped_expression node
        end

        target_count = node.targets.size
        has_strict_multi_assign = @program.has_flag?("strict_multi_assign")

        # disallows `a, *b, c = {0 => "x", 1 => "y", 2 => "z"}`, as `Hash` is
        # not `Indexable`
        # also disallows `a, b, c = ...` if the strict flag is set
        if node.targets.any?(Splat) || has_strict_multi_assign
          unless type.implements?(@program.indexable)
            node.values.first.raise "right-hand side of one-to-many assignment must be an Indexable, not #{type}"
          end
        end

        if has_strict_multi_assign
          case type
          when UnionType
            sizes = type.union_types.map { |union_type| constant_size(union_type) }
            if sizes.none? &.in?(target_count, nil)
              node.values.first.raise "cannot assign #{type} to #{target_count} targets"
            end
          else
            if size = constant_size(type)
              unless size == target_count
                node.values.first.raise "cannot assign #{type} to #{target_count} targets"
              end
            end
          end
        end
      end

      if expanded
        return expanded.transform self
      end

      node
    end

    private def constant_size(type)
      case type
      when TupleInstanceType
        type.size
      end
    end

    def transform(node : Path)
      if const = node.target_const
        @program.check_deprecated_constant(const, node)

        # Some constants might not have been cleaned up at this point because
        # they don't have an explicit `Assign` node. One example is regex
        # literals: a constant is created for them, but there's no `Assign` node.
        if const.used? && !const.cleaned_up?
          const.value = const.value.transform self
          const.cleaned_up = true
        end
      elsif type = node.target_type
        @program.check_deprecated_type(type, node)
      end

      node
    end

    def transform(node : Generic)
      transform_many node.type_vars

      node
    end

    private def void_lib_call?(node)
      return false unless node.is_a?(Call)

      obj = node.obj
      return false unless obj.is_a?(Path)

      type = obj.type?
      return false unless type.is_a?(LibType)

      !!node.type?.try &.nil_type?
    end

    def transform(node : Global)
      if expanded = node.expanded
        return expanded.transform self
      end

      node
    end

    def transform(node : Call)
      if expanded = node.expanded
        return expanded.transform self
      end

      # iyi: `IyiThread.program_calls_c?`, answered here and not in codegen.
      # Cleanup runs after the main pass has typed every call, so the answer
      # is final, and an `if` on a literal compiles one branch: a program
      # that calls no C never names the thread start's libc branch, and one
      # that does never names the raw `clone` (`Program#iyi_calls_c?`).
      if (target_defs = node.target_defs) && target_defs.size == 1 &&
         (primitive = target_defs.first.body).is_a?(Primitive) && primitive.name == "iyi_calls_c"
        answer = BoolLiteral.new(@program.iyi_runs_c?).at(node)
        answer.set_type(@program.bool)
        return answer
      end

      # Need to transform these manually because node.block doesn't
      # need to be transformed if it has a fun_literal
      # ~~~
      if node_obj = node.obj
        node.obj = node_obj.transform(self)
      end
      transform_many node.args

      if (node_block = node.block) && !node_block.fun_literal
        # TODO: if the block isn't used in any of the target defs we could
        # avoid transforming it, because it probably isn't typed **at all**
        node.block = node_block.transform(self)
      end

      if node_block_arg = node.block_arg
        node.block_arg = node_block_arg.transform(self)
      end

      if named_args = node.named_args
        named_args.map! { |named_arg| named_arg.transform(self).as(NamedArgument) }
      end
      # ~~~

      node.args.each do |arg|
        if void_lib_call?(arg)
          arg.raise "passing Void return value of lib fun call has no effect"
        end
      end

      named_args.try &.each do |arg|
        if void_lib_call?(arg)
          arg.raise "passing Void return value of lib fun call has no effect"
        end
      end

      obj = node.obj
      obj_type = obj.try &.type?
      block = node.block

      # It might happen that a call was made on a module or an abstract class
      # and we don't know the type because there are no including classes or subclasses.
      # In that case, turn this into an untyped expression.
      if !node.type? && obj && obj_type && (obj_type.module? || obj_type.abstract? || obj_type.is_a?(GenericType))
        return untyped_expression(node, "`#{node}` has no type")
      end

      if block && (fun_literal = block.fun_literal)
        block.fun_literal = fun_literal.transform(self)
      end

      # Check if we have an untyped expression in this call. Replace it with raise.
      if (obj && !obj_type)
        return untyped_expression(node, "`#{obj}` has no type")
      end

      node.args.each do |arg|
        unless arg.type?
          return untyped_expression(node, "`#{arg}` has no type")
        end
      end

      node.named_args.try &.each do |named_arg|
        unless named_arg.value.type?
          return untyped_expression(node, "`#{named_arg}` has no type")
        end
      end

      # Check if the block has its type frozen and it doesn't match the current type
      if block && (freeze_type = block.freeze_type) && (block_type = block.type?)
        unless block_type.implements?(freeze_type)
          freeze_type = freeze_type.base_type if freeze_type.is_a?(VirtualType)
          node.raise "expected block to return #{freeze_type}, not #{block_type}"
        end
      end

      # If any expression is no-return, replace the call with its expressions up to
      # the one that no returns.
      if (obj.try &.type?.try &.no_return?) || (node.args.any? &.type?.try &.no_return?) ||
         (node.named_args.try &.any? &.value.type?.try &.no_return?)
        call_exps = [] of ASTNode
        call_exps << obj if obj
        unless obj.try &.type?.try &.no_return?
          node.args.each do |arg|
            call_exps << arg
            break if arg.type?.try &.no_return?
          end
          node.named_args.try &.each do |named_arg|
            call_exps << named_arg.value
            break if named_arg.value.type?.try &.no_return?
          end
        end
        exps = Expressions.new(call_exps)
        exps.set_type(call_exps.last.type?) unless call_exps.empty?
        return exps
      end

      if target_defs = node.target_defs
        if target_defs.size == 1
          if target_defs[0].is_a?(External)
            check_args_are_not_closure node, "can't send closure to C function"
          elsif obj_type && obj_type.extern? && node.name.ends_with?('=')
            check_args_are_not_closure node, "can't set closure as C #{obj_type.type_desc} member"
          end
          check_spawn_placement(node, target_defs[0])
          check_share_boundary(node, target_defs[0])
          original = target_defs[0]
          classify_spawn(node, original)
          pin_constructor(node, original)
          # An eligible spawn now names `spawn_pooled`, whose body is the
          # one to transform below; one placed there on a claim may go
          # back to `spawn` once the claim is proven
          # (`Program#iyi_settle_claimed_spawns`), so that body is
          # transformed too.
          target_defs = node.target_defs.not_nil!
          if (claimed = @program.iyi_claimed_spawns.last?) && claimed.node.same?(node) && !target_defs.includes?(original)
            target_defs = target_defs + [original]
          end
        end

        current_def = @current_def

        target_defs.each do |target_def|
          note_pool_start(target_def)
          note_wasm_tasks(target_def)
          if @transformed.add?(target_def)
            node.bubbling_exception do
              @current_def = target_def
              @def_nest_count += 1
              target_def.body = target_def.body.transform(self)
              @program.check_discarded_result(target_def.body) if target_def.type?.try(&.nil_type?)
              @def_nest_count -= 1
              @current_def = current_def
            end
          end

          # If the current call targets a method that raises, the method
          # where the call happens also raises.
          current_def.raises = true if current_def && target_def.raises?
        end

        if node.target_defs.not_nil!.empty?
          exps = [] of ASTNode
          if obj = node.obj
            exps.push obj
          end
          node.args.each { |arg| exps.push arg }
          call_exps = Expressions.from exps
          call_exps.set_type(exps.last.type?) unless exps.empty?
          return call_exps
        end
      end

      node.replace_splats

      # Convert named arguments to regular arguments, because intermediate
      # defs with the needed number of arguments are already defined.
      if named_args = node.named_args
        named_args.each do |named_arg|
          node.args << named_arg.value
        end
        node.named_args = nil
      end

      # Check deprecations last, after the arguments have been flattened.
      unless @current_def.try(&.annotation(@program.deprecated_annotation))
        @program.check_call_to_deprecated_method(node)
      end

      node
    end

    # A call the cleanup keeps to `IyiWorkers.start`: the program has a
    # pool, and its loops check for preemption (`Program#iyi_pool_reached?`).
    private def note_pool_start(target_def : Def) : Nil
      return if @program.iyi_pool_reached?
      owner = target_def.owner
      return unless target_def.name == "start" && owner.metaclass? && owner.instance_type.to_s == "IyiWorkers"
      @program.iyi_pool_reached = true
    end

    # Only paths that can park need the JSPI entry and host imports. Merely
    # compiling the runtime's panic or collector path does not start a task.
    private def note_wasm_tasks(target_def : Def) : Nil
      return if @program.iyi_wasm_tasks_reached? || !@program.has_flag?("wasm32") || @program.has_flag?("wasi")
      owner = target_def.owner
      if target_def.name == "group" && owner.is_a?(Program)
        @program.iyi_wasm_tasks_reached = true
        return
      end
      return unless owner.metaclass? && owner.instance_type.to_s == "IyiScheduler"
      return unless target_def.name.in?("make_stacks_with", "sleep_current", "suspend")
      @program.iyi_wasm_tasks_reached = true
    end

    # iyi: a block that crosses a `Share` boundary may capture only `Share`
    # values (SPEC.md III.4.4). Five blocks cross one. `IyiThread.start { }`'s
    # runs on another thread (III.4.11), and `g.spawn(unit: :new) { }`'s
    # may (III.4.13): a task in a unit of its own is started by whichever
    # pool worker is free, so it is held to exactly what a thread's block
    # is. `g.spawn(in: u) { }`'s runs in the unit of the `Unit` *u*
    # (III.4.18), which the spawner may be outside of - the compiler cannot
    # know - so it is held to the same, and what its task answers, which
    # leaves *u*'s unit while *u* lives on, must be Share too. A def marked
    # `@[Share]` keeps a block that may run on other threads, several at
    # once - std/http's `Server.serve` - and its blocks are held to the
    # same, unless the call passes its `serial` parameter the literal 1
    # (`workers: 1`), which keeps the def on the caller's thread. And the block
    # a method of an owning type runs (`@[Share(owns: true)]`, `Mutex#lock`
    # and the rest) reaches the value the type keeps behind its lock: what
    # the block captures would come within reach of that value, so it must
    # be Share, and what the call answers leaves the lock, so it must be
    # Share too. That is what lets `Mutex(Array(Int32))` be Share although
    # `Array(Int32)` is not: nothing but these blocks reaches the array.
    #
    # The block became a proc when the call was typed, and the proc's def
    # knows which of the enclosing variables it closed over; each one's type
    # is asked, and `self` too when the block reached an instance variable
    # or called one of self's methods receiverless.
    def check_share_boundary(node : Call, target_def : Def)
      owner = target_def.owner
      # `Server.serve(..., workers: 1)`: the def runs on the caller's thread
      # alone, and nothing it is given crosses.
      return if serial_call?(node, target_def)
      check_share_crossing(node, target_def)
      check_share_elements(node, target_def)
      placement = CleanupTransformer.spawn_placement(node, target_def)
      if placement.try(&.in_unit?)
        check_unit_answer(node) unless SPAWN_BROKEN.includes?("unit-answer")
        return if SPAWN_BROKEN.includes?("unit-capture")
      end
      thread = if target_def.name == "start" && owner.metaclass? && owner.instance_type.to_s == "IyiThread"
                 THREAD_BOUNDARY
               elsif placement.try(&.own_unit?)
                 PARALLEL_BOUNDARY
               elsif placement.try(&.in_unit?)
                 unit_boundary(node)
               elsif target_def.iyi_share_block?
                 shared_block_boundary(owner, target_def)
               end
      owning = thread ? nil : share_owning_type(owner)
      return unless thread || owning
      if owning
        name = owning.to_s.split("::").last.split('(').first
        subject = if owner.metaclass?
                    "the block #{name}.#{target_def.name} makes the #{name}'s value in"
                  else
                    "the block #{name}##{target_def.name} runs behind the #{name}'s lock"
                  end
      else
        subject = thread.not_nil!.subject
      end
      check_forwarded_block(node, subject)
      block = node.block
      return unless block
      fun_literal = block.fun_literal
      return unless fun_literal.is_a?(ProcLiteral)
      a_def = fun_literal.def

      if owning
        name = owning.to_s.split("::").last.split('(').first
        consequence = "whatever the block can reach, the value behind the lock can reach, and the lock no longer guards it (SPEC.md III.4.4)"
        # What the call answers has left the lock: a constructor answers
        # the owning type itself, which is Share, and a method that answers
        # the block's value must answer one that is.
        if !owner.metaclass? && (answer = node.type?)
          if why = Iyi::Share.reason(answer)
            node.raise "#{name}##{target_def.name} answers `#{answer}`, which is not Share: #{why}; what a block behind the #{name}'s lock answers leaves the lock, and the lock no longer guards it. Answer a Share value - a count, a copy's numbers, a String - or use `lock`, which answers nil (SPEC.md III.4.4)"
          end
        end
        check_share_constants(a_def, subject, consequence)
        check_share_class_var_types(a_def, subject, consequence)
      elsif thread
        consequence = "(SPEC.md III.4.4)"
        # A def with a `serial` parameter: a lock, or that parameter's 1;
        # a parallel twin's (`map_parallel`): a lock, or the twin.
        unless thread.alone.empty?
          consequence = "(SPEC.md III.4.4); or #{thread.alone}"
        end
        check_thread_constants_share(a_def, thread)
        check_thread_class_vars_share(a_def, thread)
        check_share_reach(block, a_def, thread)
      end
      check_block_captures(node, block, a_def, subject, consequence, thread, owning)
      note_kept_pin(node, target_def) if thread && placement.nil? && target_def.iyi_share_block?
      # The block crosses into another unit or thread: its closure gets a
      # context of its own (heap22 C1), its struct captures boxed. A block
      # behind a lock does not cross, and may assign what it captures.
      fun_literal.iyi_cross if thread && @program.has_flag?("heap_partitions")
    end

    # The captures of a block crossing a boundary: each variable it closed
    # over, and `self` when it reaches it, asked what `check_share_boundary`
    # says; raises at the first that fails. *thread* is the boundary when
    # the block may run on another thread, *owning* the type when it runs
    # behind that type's lock.
    private def check_block_captures(node : Call, block : Block, a_def : Def, subject : String, consequence : String?, thread : ShareBoundary?, owning : Type?) : Nil
      return unless a_def.closure?

      vars = a_def.vars
      seen = Set(String).new
      captures_self = false
      ClosuredVarsCollector.collect(a_def).each do |captured|
        case captured
        when InstanceVar
          # An instance variable read inside the block is `self`, captured.
          captures_self = true
        when Var
          if captured.name == "self"
            captures_self = true
            next
          end
          next unless seen.add?(captured.name)
          meta = vars.try &.[captured.name]?
          next unless meta
          next if meta.belongs_to?(a_def)
          type = meta.type?
          next unless type
          # The block of the `@[Share]` def this call is in: checked where
          # it was given, and a proc, which no type can say that of.
          next if trusted_share_block?(captured.name)
          if why = Iyi::Share.reason(type, @reason_from)
            if thread && !thread.alone.empty?
              captured.raise "#{subject} captures `#{captured.name} : #{type}`, which is not Share: #{why}. Put it behind a lock, a `Mutex(#{type})` (std/mutex), or #{thread.alone} (SPEC.md III.4.4)"
            end
            captured.raise "#{subject} captures `#{captured.name} : #{type}`, which is not Share: #{why}#{owning ? "; " : " "}#{consequence}"
          end
          # A block behind a lock runs in the task that called it, so a
          # local it assigns is that task's alone; only a thread's block
          # and a parallel task's share the cell.
          check_thread_capture_assigned_once(node, captured, meta, a_def, thread) if thread
        end
      end

      # `bump` written for `self.bump` reaches self as `@n` does, and the
      # closure's variables do not list it: a block calling `bump` twenty
      # million times beside its starter's twenty million compiled and
      # counted 28936626 of 40000000, where `@n += 1` in the block was
      # refused. A receiverless call to a method that takes self is a
      # capture of self.
      if captures_self || ReceiverlessSelfCalls.any?(a_def.body)
        if self_type = @current_def.try(&.owner)
          unless self_type.is_a?(Program) || self_type.metaclass?
            if why = Iyi::Share.reason(self_type, @reason_from)
              block.raise "#{subject} captures `self : #{self_type}`, which is not Share: #{why}#{owning ? "; " : " "}#{consequence}"
            end
          end
        end
      end
    end

    # iyi: where a `g.spawn { }` runs, decided here, after typing (SPEC.md
    # III.4.15): on the pool, in a unit of its own, when the block would
    # pass every check `spawn(unit: :new)`'s block is held to - its
    # captures, `self`, the constants and class variables it names - and
    # the module state it reaches through the defs it calls, which such a
    # block is only warned about, holds nothing that is not Share, save
    # state its declaration claims is safe from any thread
    # (`@[SafeReach]`). Such a call is pointed at `IyiGroup#spawn_pooled`,
    # typed for the same `T` beside it; any other stays on `spawn`'s own
    # body, in its spawner's unit, exactly as every spawn ran before.
    # Nothing is refused or warned about: the verdict, and for one kept in
    # its unit the first check that kept it there, is kept for the notes
    # and the artifact (`Program#iyi_spawn_sites`). A spawn that spelled
    # its placement (III.4.16, III.4.18) is kept too, as asked, and one
    # that asked for `unit: :new` is pointed at `IyiGroup#spawn_new` here,
    # the def `spawn(*, unit)` types beside itself, with its argument
    # dropped: the literal has said all it says.
    private def classify_spawn(node : Call, target_def : Def) : Nil
      placement = CleanupTransformer.spawn_placement(node, target_def)
      return unless placement
      location = node.name_location || node.location
      into = nil
      case placement
      in .placed?
        pooled = typed_beside(target_def, "spawn_pooled")
        reason = pooled ? spawn_serial_reason(node) : NO_THREADS
        if pooled && reason.nil?
          node.target_defs = [pooled]
          # In a unit of its own: a crossing, so C1 too.
          mark_crossing(node)
          pinned = pin_spawn(node, target_def, "spawn_pooled")
        end
        asked = false
      in .own_unit?
        if new_unit = typed_beside(target_def, "spawn_new")
          node.target_defs = [new_unit]
          node.named_args = nil
          pinned = pin_spawn(node, target_def, "spawn_new")
        end
        reason = nil
        asked = true
      in .same_unit?
        reason = ASKED_SAME
        asked = true
      in .in_unit?
        into = node.named_args.try(&.find(&.name.==("in"))).try(&.value.to_s)
        reason = nil
        asked = true
        pinned = pin_in_unit(node, target_def)
      end
      return unless location
      if placement.placed? && reason.nil? && !@spawn_claims.empty? && @program.iyi_rewrites_artifacts
        @program.iyi_claimed_spawns << ClaimedSpawn.new(node, target_def, @program.iyi_spawn_sites.size, @spawn_claims.dup)
      end
      @program.iyi_spawn_sites << SpawnSite.new(location, reason, @program.iyi_share_reach.std_at?(location),
        asked, spawn_owner_label, @program.iyi_rewrites_artifacts ? spawn_digest(node) : "", into, pinned)
    end

    # The claims the spawn being classified stood on, as `ClaimedSpawn`
    # keeps them.
    @spawn_claims = [] of {UInt64, String}

    NO_THREADS = "a build under -Dgc_none or -Dgc_boehm has no threads (SPEC.md III.4.13)"
    ASKED_SAME = "`unit: :same` keeps it there (SPEC.md III.4.16)"

    # How a call to `IyiGroup#spawn` places its task (SPEC.md III.4.16,
    # III.4.18): written plain, the compiler places it; `unit: :new` asks
    # for a unit of its own, `unit: :same` for the spawner's, and `in: u`
    # for the `Unit` *u*'s. Asked of the call's named arguments, which the
    # cleanup turns into positional ones only after this.
    enum SpawnPlacement
      Placed
      OwnUnit
      SameUnit
      InUnit
    end

    # The placement *node* spells, when it calls `IyiGroup#spawn`; nil for
    # any other call. A call naming two placements, or a `unit:` that is
    # not `:same` or `:new` as written, is refused before this is asked
    # (`check_spawn_placement`).
    def self.spawn_placement(node : Call, target_def : Def) : SpawnPlacement?
      owner = target_def.owner
      return nil unless target_def.name.split(':').first == "spawn" && !owner.metaclass? && owner.to_s == "IyiGroup"
      named = node.named_args
      return SpawnPlacement::Placed if named.nil? || named.empty?
      return SpawnPlacement::InUnit if named.any?(&.name.==("in"))
      value = named.find(&.name.==("unit")).try(&.value)
      value.is_a?(SymbolLiteral) && value.value == "new" ? SpawnPlacement::OwnUnit : SpawnPlacement::SameUnit
    end

    # Whether *target_def* is `IyiGroup#spawn` written plain, the call the
    # cleanup places.
    def self.spawn_def?(target_def : Def) : Bool
      owner = target_def.owner
      target_def.name == "spawn" && !owner.metaclass? && owner.to_s == "IyiGroup"
    end

    # iyi: `unit:` takes `:same` or `:new` as written (SPEC.md III.4.16).
    # Where a task runs is settled when the program compiles, so a value
    # known only when it runs cannot say; a symbol that is neither names no
    # unit; `:new` needs threads; and a task is placed one way.
    private def check_spawn_placement(node : Call, target_def : Def) : Nil
      placement = CleanupTransformer.spawn_placement(node, target_def)
      return unless placement && !placement.placed?
      named = node.named_args.not_nil!
      if named.size > 1
        node.raise "a spawn is placed one way: `in: u` runs it in the `Unit` u's unit, `unit: :same` in its spawner's and `unit: :new` in one of its own. Write one of them, or none and let the compiler place it (SPEC.md III.4.16)"
      end
      return if placement.in_unit?
      value = named.first.value
      if value.is_a?(SymbolLiteral)
        case value.value
        when "same"
          return
        when "new"
          if @program.has_flag?("wasm32") && !@program.has_flag?("wasi")
            value.raise "`unit: :new` is not available on wasm32-unknown-unknown: it needs threads, and this target runs tasks on one thread (SPEC.md III.4.12a)"
          end
          return unless @program.has_flag?("gc_none") || @program.has_flag?("gc_boehm")
          value.raise "`unit: :new` needs threads, and a build under -Dgc_none or -Dgc_boehm has none: a thread would race the bump pointer, or be one Boehm never heard of (SPEC.md III.4.13)"
        end
        value.raise "`unit: #{value}` names no unit: `unit: :same` keeps the task in its spawner's unit, and `unit: :new` runs it in a unit of its own; or leave it out and let the compiler place the task (SPEC.md III.4.16)"
      end
      value.raise "`unit:` takes `:same` or `:new` as written: where a task runs is settled when the program compiles, and `#{value}` is known only when it runs. Write `unit: :same` or `unit: :new`, or leave it out and let the compiler place the task (SPEC.md III.4.16)"
    end

    # iyi: what a task of a `Unit` answers leaves the unit while the unit
    # lives on (SPEC.md III.4.18), as what `Mutex#get` answers leaves the
    # lock: it must be Share, or `{ |hits| hits }` hands the value the
    # `Unit` owns to its spawner, outside the unit.
    private def check_unit_answer(node : Call) : Nil
      task = node.type?
      return unless task.is_a?(GenericClassInstanceType)
      answer = task.type_vars["T"]?.try(&.type?)
      return unless answer
      if why = Iyi::Share.reason(answer, @reason_from)
        node.raise "#{spelled_unit_spawn(node)} answers `#{answer}`, which is not Share: #{why}; what a task of a Unit answers leaves the unit while the unit lives on, and the unit no longer guards it. Answer a Share value - a count, a copy's numbers, a String (SPEC.md III.4.18)"
      end
    end

    # `spawn(in: counts)`, as the call wrote its `Unit`.
    private def spelled_unit_spawn(node : Call) : String
      into = node.named_args.try(&.find(&.name.==("in"))).try(&.value.to_s) || "u"
      "spawn(in: #{into})"
    end

    # The boundary a `spawn(in: u)` block crosses: from its spawner's unit
    # into *u*'s, which the spawner may not be in.
    private def unit_boundary(node : Call) : ShareBoundary
      ShareBoundary.new(
        subject: "the block #{spelled_unit_spawn(node)} runs in another unit",
        local_owner: "a local of the code that spawned the task, so the task and its spawner",
        pair: "the task and the code that spawned it",
        again: "spawns the task again",
        after: "the task was spawned")
    end

    # The def a spawn is written in, as a reader names it: `App::Work.crunch`
    # for a module's function, `App::Pool#run` for a method, a top-level
    # def by its name, and empty at a module's top level.
    private def spawn_owner_label : String
      a_def = @current_def
      return "" unless a_def
      owner = a_def.owner
      name = a_def.name.split(':').first
      if owner.is_a?(Program)
        name
      elsif owner.metaclass?
        "#{owner.instance_type}.#{name}"
      elsif owner.module?
        "#{owner}.#{name}"
      else
        "#{owner}##{name}"
      end
    end

    # The spawn's block as it is written, hashed: what names it in its
    # module's artifact across builds, where its line moves with every
    # edit above it. The text between the block's two ends in the file;
    # empty for a block no file holds, a macro's.
    private def spawn_digest(node : Call) : String
      block = node.block
      return "" unless block
      start = block.location.try(&.expanded_location) || block.location
      finish = block.end_location.try(&.expanded_location) || block.end_location
      return "" unless start && finish
      filename = start.filename
      return "" unless filename.is_a?(String) && finish.filename == filename
      lines = @spawn_source_lines.fetch(filename) do
        @spawn_source_lines[filename] = File.exists?(filename) ? File.read_lines(filename) : [] of String
      end
      return "" if lines.empty?
      text = String.build do |io|
        (start.line_number..finish.line_number).each do |number|
          line = lines[number - 1]? || ""
          from = number == start.line_number ? start.column_number - 1 : 0
          to = number == finish.line_number ? finish.column_number : line.size
          io << line[from.clamp(0, line.size)...to.clamp(0, line.size)] << '\n'
        end
      end
      ::Crystal::Digest::MD5.hexdigest(text)[0, 16]
    end

    @spawn_source_lines = {} of String => Array(String)

    # The same verdict for a typed tree the cleanup has not run on - the
    # language server's, whose inlay hints say where each spawn runs - for
    # the spawn *node* written in *in_def* (nil at the top level): why it
    # stays in its unit, or nil when it runs in parallel. Changes nothing.
    def spawn_reason_for(node : Call, in_def : Def?) : String?
      return NO_THREADS if @program.has_flag?("gc_none") || @program.has_flag?("gc_boehm")
      saved = @current_def
      @current_def = in_def
      begin
        spawn_serial_reason(node)
      ensure
        @current_def = saved
      end
    end

    # The instance of *name* - `spawn_pooled`, `spawn_new` - that a spawn
    # def's never-taken line typed beside *spawn_def*, read before the
    # cleanup drops that line, and kept per instance; nil under `-Dgc_none`
    # and `-Dgc_boehm`, where the def has no such line. With *pinned*, the
    # instance a `-Dheap_partitions` line typed for `name(pinned: true)`
    # (heap22): both are read in the one walk, since the line is gone once
    # the def's body is cleaned, and a later call may need the other.
    private def typed_beside(spawn_def : Def, name : String, pinned : Bool = false) : Def?
      found = @pooled_spawns.fetch(spawn_def) do
        finder = TypedBesideFinder.new(name)
        spawn_def.body.accept finder
        @pooled_spawns[spawn_def] = {finder.found, finder.found_pinned}
      end
      pinned ? found[1] : found[0]
    end

    class TypedBesideFinder < Visitor
      getter found : Def?
      getter found_pinned : Def?

      def initialize(@name : String)
      end

      def visit(node : Call) : Bool
        if node.name == @name && (targets = node.target_defs) && targets.size == 1
          if node.named_args.try(&.any? { |arg| arg.name == "pinned" && arg.value.is_a?(BoolLiteral) && arg.value.as(BoolLiteral).value })
            @found_pinned ||= targets.first if node.obj.nil?
          elsif !node.named_args.try(&.any?(&.name.==("pinned")))
            @found ||= targets.first
          end
        end
        !done?
      end

      # The line sits in `{% if %}`, whose typed code is its expansion.
      def visit(node : ExpandableNode) : Bool
        node.expanded.try &.accept(self)
        false
      end

      def visit(node : ASTNode) : Bool
        !done?
      end

      private def done? : Bool
        !@found.nil? && !@found_pinned.nil?
      end
    end

    # heap22 C1: the block a plain spawn placed in a unit of its own runs
    # there, so its closure gets a context of its own, as every crossing
    # block's does (`check_share_boundary`).
    private def mark_crossing(node : Call) : Nil
      return unless @program.has_flag?("heap_partitions")
      node.block.try(&.fun_literal).as?(ProcLiteral).try &.iyi_cross
    end

    # heap22 pin codegen (contract §5, §6): a spawn whose block reaches an
    # owning type outside std that does not keep the lend protocol runs in
    # the shared heap, since that type hands its units a graph no publication
    # sees. The call is pointed at *name*'s `pinned: true` instance, typed
    # beside *spawn_def* on a never-taken `-Dheap_partitions` line, and
    # passes it `true`. Answers why, or nil.
    private def pin_spawn(node : Call, spawn_def : Def, name : String) : String?
      return nil unless @program.has_flag?("heap_partitions")
      return nil if SPAWN_BROKEN.includes?("pin")
      reason = pin_reason(node)
      return nil unless reason
      pinned = typed_beside(spawn_def, name, pinned: true)
      return nil unless pinned
      pass_pinned(node, pinned)
      if location = node.name_location || node.location
        location = location.expanded_location || location
        @program.warnings.add_note(location, "this spawn runs in the shared heap because #{reason} (SPEC.md III.4.19)") if @pin_noted.add?(pin_key(node))
      end
      reason
    end

    # The same for the two std calls that start a unit's or a proc's
    # crossing, `Unit.new { }` and `SharedProc.of { }`: their defs carry the
    # never-taken `pinned: true` line themselves. Asked at every call, so
    # the line is read before the def's body is cleaned.
    private def pin_constructor(node : Call, target_def : Def) : Nil
      return unless @program.has_flag?("heap_partitions")
      call = CleanupTransformer.pinnable_call(target_def)
      return unless call
      pinned = typed_beside(target_def, target_def.name.partition(':').first, pinned: true)
      return if SPAWN_BROKEN.includes?("pin")
      return unless pinned && !pinned.same?(target_def)
      reason = pin_reason(node)
      return unless reason
      pass_pinned(node, pinned)
      location = node.name_location || node.location
      return unless location
      location = location.expanded_location || location
      return unless @pin_noted.add?(pin_key(node))
      @program.iyi_pin_sites << PinSite.new(location, call, reason)
      @program.warnings.add_note(location, "#{call} runs its block in the shared heap because #{reason} (SPEC.md III.4.19)")
    end

    # The places a pin was noted at, once each: a def typed twice meets its
    # spawn twice.
    @pin_noted = Set(String).new

    # heap22 S6 (contract §5 amendment): `g.spawn(in: u) { }` runs its
    # block in *u*'s unit, which may have a heap of its own. When the block
    # reaches an owning type without `lends:`, the call is pointed at the
    # `spawn_in(owner, pinned: true)` instance the def types beside itself
    # on a never-taken `-Dheap_partitions` line, and its task pins *u*'s
    # unit before it runs the block, for good. Answers why, or nil.
    # `IYI_SPAWN_BROKEN=pin-in` leaves every such call unpinned.
    private def pin_in_unit(node : Call, spawn_def : Def) : String?
      return nil unless @program.has_flag?("heap_partitions")
      return nil if SPAWN_BROKEN.includes?("pin") || SPAWN_BROKEN.includes?("pin-in")
      owner = node.named_args.try(&.find(&.name.==("in"))).try(&.value)
      return nil unless owner
      reason = pin_reason(node)
      return nil unless reason
      pinned = typed_beside(spawn_def, "spawn_in", pinned: true)
      return nil unless pinned
      node.args = [owner] of ASTNode
      pass_pinned(node, pinned)
      if location = node.name_location || node.location
        location = location.expanded_location || location
        @program.warnings.add_note(location, "this spawn pins the unit it runs in, `#{owner}`, to the shared heap for good, because #{reason} (SPEC.md III.4.19)") if @pin_noted.add?(pin_key(node))
      end
      reason
    end

    # The note at a call handing a block to a `@[Share]` def that keeps it
    # (`get "/" { }` on iyi-web's router): the crossing the def makes of the
    # block, `SharedProc.of` around it, is pinned for that block
    # (`pin_constructor`, through `ShareReach#bound`), and that crossing's
    # note names the def's own line, one for every block of the def's
    # instance; this one names the block's.
    private def note_kept_pin(node : Call, target_def : Def) : Nil
      return unless @program.has_flag?("heap_partitions")
      return if SPAWN_BROKEN.includes?("pin") || CleanupTransformer.pinnable_call(target_def)
      reason = pin_reason(node)
      return unless reason
      location = node.name_location || node.location
      return unless location
      location = location.expanded_location || location
      return unless @pin_noted.add?(pin_key(node))
      @program.warnings.add_note(location, "`#{ShareReach.called(target_def)}` keeps this block for other units, and the crossing that runs it runs in the shared heap because #{reason} (SPEC.md III.4.19)")
    end

    # The key a pin is noted once under: the call as written, not where a
    # macro's expansion of it is said to be, so that two crossings one
    # `{% if %}` or `{% for %}` expands are noted apart.
    private def pin_key(node : Call) : String
      (node.name_location || node.location).to_s
    end

    # `Unit.new` or `SharedProc.of` when *target_def* is std's, else nil:
    # the calls besides a spawn that take the compiler's `pinned:`
    # (contract §5), and which no other module may pass it. Asked of the
    # type's own name in std's module of that name (`Std::Unit::Unit`,
    # `Std::SharedProc::SharedProc`): the full name compared before S6
    # never matched, so neither call was ever pinned, nor a module's own
    # `pinned:` on it called unsafe.
    def self.pinnable_call(target_def : Def) : String?
      owner = target_def.owner
      return nil unless owner.metaclass?
      type = owner.instance_type
      type = type.generic_type.as(Type) if type.is_a?(GenericClassInstanceType)
      return nil unless type.is_a?(NamedType) && std_module_type?(type)
      name = target_def.name.partition(':').first
      case {type.name, name}
      when {"Unit", "new"}      then "Unit.new"
      when {"SharedProc", "of"} then "SharedProc.of"
      end
    end

    # Whether *type* is the type of its own name in std's module of that
    # name, as codegen's `iyi_born_shared_home?` reads it.
    def self.std_module_type?(type : NamedType) : Bool
      namespace = type.namespace
      return false unless namespace.is_a?(NamedType) && namespace.name == type.name
      std = namespace.namespace
      std.is_a?(NamedType) && std.name == "Std" && std.namespace.is_a?(Program)
    end

    private def pass_pinned(node : Call, pinned : Def) : Nil
      node.target_defs = [pinned]
      value = BoolLiteral.new(true)
      value.set_type(@program.bool)
      node.named_args = [NamedArgument.new("pinned", value)]
    end

    # Why the crossing at *node* must run in the shared heap, or nil
    # (`ShareReach#pin_reason`): the first owning type outside std without
    # `lends:` that its block, or any block it may run - a `@[Share]` def's
    # block it wraps, as iyi-web's router wraps every route's - captures,
    # names or reaches. A block forwarded as a proc, `SharedProc.of(&block)`,
    # which only the `@[Share]` def's own block may be
    # (`check_forwarded_block`), is asked for every block that parameter
    # may be bound to; one the walk cannot bind pins.
    private def pin_reason(node : Call) : String?
      reach = @program.iyi_share_reach
      if (fun_literal = node.block.try(&.fun_literal)).is_a?(ProcLiteral)
        return reach.pin_reason([fun_literal.def], true, @current_def.try(&.owner))
      end
      forwarded = node.block_arg
      return nil unless forwarded
      current = @current_def
      if forwarded.is_a?(Var) && current && reach.param?(current, forwarded.name)
        reach.pin_reason(reach.bound_literals(current, forwarded.name), false, nil)
      else
        "its block is a proc, `&#{forwarded}`, and nothing says which blocks it may run"
      end
    end

    # A refusal as a note's reason: the innermost exception's words, since
    # one raised inside a macro's expansion is wrapped in an "expanding
    # macro" frame; and the line it names, when that is not the spawn's,
    # since "is assigned here" means there.
    private def refusal_text(refused : TypeException, node : Call) : String
      deepest = refused
      while (inner = deepest.inner).is_a?(TypeException)
        deepest = inner
      end
      text = deepest.message || ""
      at = node.name_location || node.location
      line = deepest.line_number
      if at && line && line != at.line_number && at.filename.is_a?(String)
        "line #{line}: #{text}"
      else
        text
      end
    end

    # Why the spawn at *node* stays in its unit, in the words of the check
    # that refused its block - the capture, the constant, the class
    # variable, the state reached and the path to it - or nil when nothing
    # does and it may run in parallel. The checks are `check_share_boundary`'s
    # own, run against `SPAWN_BOUNDARY` and caught rather than raised; a
    # type in the chain that another module declares is said with that
    # module (`@reason_from`, SPEC.md III.4.16), since that is where a
    # spawn that ran in parallel is moved back from.
    private def spawn_serial_reason(node : Call) : String?
      @spawn_claims.clear
      if forwarded = node.block_arg
        return "the block is a proc, `&#{forwarded}`, and what a proc captured is not written in its type"
      end
      block = node.block
      return "the call has no block" unless block
      fun_literal = block.fun_literal
      return "the block was not typed" unless fun_literal.is_a?(ProcLiteral)
      a_def = fun_literal.def
      at = node.name_location || node.location
      saved = @reason_from
      @reason_from = (at.try(&.expanded_location) || at).try(&.filename).as?(String)
      begin
        spawn_serial_reason(node, block, a_def)
      ensure
        @reason_from = saved
      end
    end

    # The file of the spawn being explained, while it is: a type the reason
    # names that another module declares is named with that module.
    @reason_from : String?

    private def spawn_serial_reason(node : Call, block : Block, a_def : Def) : String?
      begin
        check_thread_constants_share(a_def, SPAWN_BOUNDARY)
        check_thread_class_vars_share(a_def, SPAWN_BOUNDARY)
        check_block_captures(node, block, a_def, SPAWN_BOUNDARY.subject, "(SPEC.md III.4.4)", SPAWN_BOUNDARY, nil)
      rescue refused : TypeException
        return refusal_text(refused, node)
      end
      reach = @program.iyi_share_reach
      reach.reach(a_def).each do |found|
        named = found.named
        path = found.path.map { |target| "`#{ShareReach.called(target)}`" }
        if named.is_a?(IyiMod::ReachRecord)
          return remote_reach_reason(named, path)
        end
        why = Iyi::Share.reason(named.type, @reason_from)
        next unless why
        path << "`#{named.use}`"
        where = named.state.is_a?(Const) ? "the constant" : "the class variable"
        if named.state.iyi_safe_reach
          @spawn_claims << {named.key, "the block reaches #{where} `#{named.label} : #{named.type}` through #{path.join(" → ")}, and it is not Share: #{why}; " \
                                       "its @[SafeReach] is proven for this program and not for every program importing the module, and this spawn is compiled into the module's artifact, which every such program runs: " \
                                       "a claim holds for every importer when every write is a statement of the module's own initialiser, nothing keeps a copy, no function answers the state and a constant is not exported (SPEC.md III.4.15)"}
          next
        end
        return "the block reaches #{where} `#{named.label} : #{named.type}` through #{path.join(" → ")}, and it is not Share: #{why}; " \
               "if every thread may reach it safely - every write is before the first parallel task starts, or behind one `Mutex#lock` on a constant or a class variable - say why on it with `@[SafeReach(\"...\")]`, which the compiler proves (SPEC.md III.4.4)"
      end
      nil
    end

    # Why a spawn whose block calls a function read from an artifact stays
    # in its unit: what the artifact recorded the function reaches, or that
    # it recorded nothing (SPEC.md III.4.15). *path* is the defs from the
    # block to that function.
    private def remote_reach_reason(record : IyiMod::ReachRecord, path : Array(String)) : String
      if record.kind.empty?
        return "the block calls #{path.join(" → ")}, and #{record.module_name} arrived as an artifact that does not record what its functions reach of module state, so nothing says what that is; " \
               "build #{record.module_name}'s artifact again with this compiler, or build against its source (SPEC.md III.4.15)"
      end
      path.concat record.path.map { |step| "`#{step}`" }
      path << "`#{record.use}`"
      "the block reaches #{record.kind} `#{record.label} : #{record.type}` (module `#{record.module_name}`) through #{path.join(" → ")}, and it is not Share: #{record.why}; " \
      "the artifact of #{record.module_name} recorded that its code reaches it (SPEC.md III.4.15), and if every thread may reach it safely, " \
      "`@[SafeReach(\"...\")]` on it in #{record.module_name} says why, which the compiler proves (SPEC.md III.4.4)"
    end

    # The checks a plain spawn's block is asked (`spawn_serial_reason`),
    # whose refusal is a note's reason rather than an error: the spawn
    # stays in its spawner's unit, where a shared cell is safe (SPEC.md
    # III.4.18), so the words say it would race only across two units.
    SPAWN_BOUNDARY = ShareBoundary.new(
      subject: "the block",
      local_owner: "a local of the code that spawned the task, so the task and its spawner",
      pair: "the task and the code that spawned it",
      again: "spawns the task again",
      after: "the task was spawned",
      race: "safe within one unit and a data race across two",
      lead: "To run it in a unit of its own, ")

    # The owning type a method belongs to, its class method or its
    # instance's: `Mutex` for `Mutex.new` and for `Mutex(Array(Int32))#lock`.
    private def share_owning_type(owner : Type) : Type?
      type = owner.metaclass? ? owner.instance_type : owner
      type = type.generic_type.as(Type) if type.is_a?(GenericClassInstanceType)
      type.iyi_share_owns? ? type : nil
    end

    # A constant or a class variable a block behind a lock names is a way
    # out of it and a way in, as a captured variable is: its type must be
    # Share. Whether another thread writes the cell is the thread check's
    # question, not this one's.
    def check_share_constants(a_def : Def, subject : String, consequence : String) : Nil
      named = NamedConstants.new
      a_def.body.accept named
      named.paths.each do |path, type|
        if why = Iyi::Share.reason(type)
          path.raise "#{subject} names the constant `#{path} : #{type}`, which is not Share: #{why}; #{consequence}"
        end
      end
    end

    def check_share_class_var_types(a_def : Def, subject : String, consequence : String) : Nil
      named = NamedClassVars.new
      a_def.body.accept named
      named.vars.each do |class_var, var|
        type = var.type?
        next unless type
        if why = Iyi::Share.reason(type)
          class_var.raise "#{subject} names the class variable `#{class_var.name} : #{type}`, which is not Share: #{why}; #{consequence}"
        end
      end
    end

    # iyi: who the two parties to a shared cell are, in the sentences the
    # thread check and the parallel task's check refuse one with; *alone*,
    # for a def with a `serial` parameter, the other way out its refusals
    # name: "pass `workers: 1` so the block runs on one thread"; *race*,
    # what sharing the cell is, and *lead*, what the advice opens with.
    record ShareBoundary, subject : String, local_owner : String, pair : String, again : String, after : String, alone : String = "",
      race : String = "a data race", lead : String = ""

    THREAD_BOUNDARY = ShareBoundary.new(
      subject: "the block IyiThread.start runs on another thread",
      local_owner: "a local of the code that started the thread, so the two threads",
      pair: "the thread and the code that started it",
      again: "starts the thread again",
      after: "the thread has started")

    PARALLEL_BOUNDARY = ShareBoundary.new(
      subject: "the block spawn(unit: :new) runs in a unit of its own, on another thread",
      local_owner: "a local of the code that spawned the task, so the task and its spawner",
      pair: "the task and the code that spawned it",
      again: "spawns the task again",
      after: "the task was spawned")

    # The block a `@[Share]` def keeps, in the words its refusals use: the
    # def by its type's short name, as an owning type's are. The other way
    # out they name: a `serial` def's literal 1, or, for a def whose
    # elements cross (`map_parallel`), the method it is the parallel twin
    # of (`map`).
    private def shared_block_boundary(owner : Type, target_def : Def) : ShareBoundary
      called = share_called(owner, target_def)
      serial = target_def.iyi_share_serial
      name = target_def.name.split(':').first
      alone = if serial
                "pass `#{serial}: 1` so the block runs on one thread"
              elsif target_def.iyi_share_elements && name.ends_with?("_parallel")
                "use `#{name.rchop("_parallel")}`, which stays on one thread"
              else
                ""
              end
      ShareBoundary.new(
        subject: "the block #{called} keeps, which may run on other threads",
        local_owner: "a local of the code that gave #{called} its block, so the block and that code",
        pair: "the block and the code that gave it",
        again: "gives the block again",
        after: "the block was given",
        alone: alone)
    end

    # The def as its caller wrote it: an expansion for named arguments is
    # named `serve:tls`, and the refusal says `Server.serve`.
    private def share_called(owner : Type, target_def : Def) : String
      type = owner.metaclass? ? owner.instance_type : owner
      short = type.to_s.split('(').first.split("::").last
      name = target_def.name.split(':').first
      if type.is_a?(Program)
        name
      elsif owner.metaclass?
        "#{short}.#{name}"
      else
        "#{short}##{name}"
      end
    end

    # The argument a call gives the parameter named *param* (by its
    # external name): named, or by position; nil when the default stands.
    private def share_argument(node : Call, target_def : Def, param : String) : ASTNode?
      if named = node.named_args.try &.find(&.name.==(param))
        return named.value
      end
      index = target_def.args.index { |arg| arg.external_name == param }
      index ? node.args[index]? : nil
    end

    # iyi: a call to a def with `@[Share(serial: workers)]` that passes the
    # literal `1` for that parameter: the def runs what it was given on the
    # caller's thread, so neither its block nor its crossing arguments are
    # asked anything. A variable that holds 1 is asked, since the compiler
    # cannot know it does.
    private def serial_call?(node : Call, target_def : Def) : Bool
      param = target_def.iyi_share_serial
      return false unless param
      value = share_argument(node, target_def, param)
      value.is_a?(NumberLiteral) && (value.kind.signed_int? || value.kind.unsigned_int?) && value.integer_value == 1
    end

    # iyi: the arguments a `@[Share(crossing: ...)]` def hands to other
    # threads - std/http's `Server.serve(tls:)`, read by every worker -
    # must be Share, as a captured value is; the refusal is made at the
    # argument, with the def's own sentence for what to pass instead.
    private def check_share_crossing(node : Call, target_def : Def) : Nil
      crossing = target_def.iyi_share_crossing
      return unless crossing
      serial = target_def.iyi_share_serial
      crossing.each do |param, instead|
        value = share_argument(node, target_def, param)
        next unless value
        type = value.type?
        next unless type
        if why = Iyi::Share.reason(type)
          alone = serial ? ", or pass `#{serial}: 1` so it stays on one thread" : ""
          value.raise "#{share_called(target_def.owner, target_def)} hands `#{param} : #{type}` to other threads, several at once, and it is not Share: #{why}. #{instead}#{alone} (SPEC.md III.4.4)"
        end
      end
    end

    # iyi: the values a `@[Share(elements: ...)]` def hands its block are
    # read on other threads, several at once: std/parallel's
    # `map_parallel` gives each element to the block on whichever worker
    # runs its chunk (SPEC.md III.4.14). So every parameter of the block
    # must be Share, as a captured value must be, and the refusal is made
    # at the call, with the def's own sentence for the way out. The block
    # is the one written at the call, or a proc forwarded as it.
    private def check_share_elements(node : Call, target_def : Def) : Nil
      instead = target_def.iyi_share_elements
      return unless instead
      given = [] of Type
      if block = node.block
        block.args.each { |arg| arg.type?.try { |type| given << type } }
      elsif (forwarded = node.block_arg) && (proc = forwarded.type?).is_a?(ProcInstanceType)
        given.concat(proc.arg_types)
      end
      given.each do |type|
        if why = Iyi::Share.reason(type)
          node.raise "#{share_called(target_def.owner, target_def)} hands its block `#{type}` on other threads, several at once, and it is not Share: #{why}. #{instead} (SPEC.md III.4.4)"
        end
      end
    end

    # iyi: a proc passed as the block - `g.spawn(unit: :new, &work)` - was not
    # written at the call, so nothing here saw what it captured, and its
    # type cannot say: such a call compiled whatever `work` closed over.
    # Refused at every boundary, owning types' included, with one
    # exception: the block of the `@[Share]` def the call is in, which was
    # checked where that def was given it.
    private def check_forwarded_block(node : Call, subject : String) : Nil
      forwarded = node.block_arg
      return unless forwarded
      return if forwarded.is_a?(Var) && trusted_share_block?(forwarded.name)
      forwarded.raise "#{subject} is given a proc, `&#{forwarded}`, and what a proc captured is not written in its type: give it the block itself, written here, so what it captures is checked (SPEC.md III.4.4)"
    end

    # Whether *name* is the block parameter of the `@[Share]` def being
    # transformed, or one of its `crossing:` parameters, never assigned in
    # it: what a boundary inside that def takes on trust, since every
    # block and every crossing argument given to the def was checked at
    # the call. A call its `serial:` parameter's literal 1 exempted was
    # not, and the def answers for that: it must not reach the boundary
    # when its serial parameter is 1 (std/http's `Server.serve` serves
    # such a call on its own thread).
    private def trusted_share_block?(name : String) : Bool
      current = @current_def
      return false unless current
      block_arg = current.block_arg
      kept = current.iyi_share_block? && block_arg && block_arg.name == name
      crossing = current.iyi_share_crossing
      crossed = crossing && current.args.any? { |arg| arg.name == name && crossing.has_key?(arg.external_name) }
      return false unless kept || crossed
      assigned = AssignedNames.new
      current.body.accept assigned
      !assigned.names.includes?(name)
    end

    # Every local a body assigns, by any spelling.
    class AssignedNames < Visitor
      getter names = Set(String).new

      def visit(node : Assign) : Bool
        target = node.target
        @names << target.name if target.is_a?(Var)
        true
      end

      def visit(node : OpAssign) : Bool
        target = node.target
        @names << target.name if target.is_a?(Var)
        true
      end

      def visit(node : MultiAssign) : Bool
        node.targets.each { |target| @names << target.name if target.is_a?(Var) }
        true
      end

      def visit(node : ASTNode) : Bool
        true
      end
    end

    # The other way out a refusal at a `serial` def's block, or a parallel
    # twin's, names, after a comma; nothing at any other boundary.
    private def or_alone(boundary : ShareBoundary) : String
      boundary.alone.empty? ? "" : ", or #{boundary.alone}"
    end

    # The advice's first word, *verb*, after the boundary's lead: "Keep",
    # or for a spawn kept in its unit "To run it in a unit of its own, keep".
    private def advise(boundary : ShareBoundary, verb : String) : String
      boundary.lead.empty? ? verb.capitalize : "#{boundary.lead}#{verb}"
    end

    # iyi: a captured local is one cell on the heap, and the thread and the
    # code that started it both reach that cell. A Share type makes the
    # value safe to read from two threads, not the cell safe to write: `count
    # = 0`, a thread adding to `count` two million times and its starter
    # doing the same compiled, and printed 2684265, 2355445 and 4000000 on
    # three runs. The cell is safe when nothing assigns it once the thread
    # can read it: not the thread's block, nothing after the start, nothing
    # in a loop or a block that starts the thread again, and no block or
    # proc that may run later. A variable the typer never saw assigned
    # after a closure took it, in a `while`, or from a block or a proc is
    # not `mutably_closured`, and needs no walk. A parallel task's block is
    # the same cell on two threads, and asked the same.
    def check_thread_capture_assigned_once(start : Call, captured : Var, meta : MetaVar, a_def : Def, boundary : ShareBoundary)
      return unless meta.mutably_closured?

      name = captured.name
      inside = CaptureAssignments.new(@program, meta, nil, a_def.vars)
      a_def.body.accept inside
      if first = inside.assigns.first?
        first[0].raise "#{boundary.subject} assigns `#{name}`, #{boundary.local_owner} share one mutable cell: #{boundary.race} (SPEC.md III.4.4). #{advise(boundary, "keep")} the value in an `Atomic`, or behind a `Mutex` (std/mutex)#{or_alone(boundary)}"
      end

      scope = meta.context
      body, vars = case scope
                   when Def, Block then {scope.body, scope.vars}
                   else                 {@top_level, @program.vars}
                   end
      outside = CaptureAssignments.new(@program, meta, start, vars)
      body.try &.accept(outside)
      line = start.location.try(&.line_number)
      advice = "so #{boundary.pair} share one mutable cell: #{boundary.race} (SPEC.md III.4.4). " \
               "#{advise(boundary, "capture")} a local that is assigned once (a block's own locals are new on every call), " \
               "or keep the value in an `Atomic`, or behind a `Mutex` (std/mutex)#{or_alone(boundary)}"
      # Not found, or found assigned nowhere: the walk does not know this
      # scope, and the typer's answer stands.
      unless outside.found_start? && !outside.assigns.empty?
        captured.raise "#{boundary.subject} captures `#{name}`, which is assigned again after the capture, or inside a loop or a block, #{advice}"
      end

      outside.assigns.each do |assign, regions, after|
        why =
          if regions.any? { |region| outside.start_regions.any?(&.same?(region)) }
            "in a loop or a block that #{boundary.again}"
          elsif regions.any? { |region| region.is_a?(ProcLiteral) || (region.is_a?(Block) && region.fun_literal) }
            "in a block or a proc that may run after #{boundary.after}"
          elsif after
            "after #{boundary.after}"
          end
        next unless why
        assign.raise "`#{name}` is assigned here, #{why}, and #{boundary.subject} (line #{line}) captures it, #{advice}"
      end
    end

    # iyi: a constant is module-level state the block names in its own text,
    # so it is no variable the closure lists, and a block reading only
    # constants is no closure at all: `COUNTS = [0]` with `COUNTS[0] += 1`
    # run a million times in the block and a million by its starter
    # compiled and printed 1061337 (SPEC.md III.4.5). Each constant the
    # block, its inlined blocks and its procs name is asked what a captured
    # variable is. One that a method the block calls reads is reached
    # through the call, and is not seen here.
    def check_thread_constants_share(a_def : Def, boundary : ShareBoundary) : Nil
      named = NamedConstants.new
      a_def.body.accept named
      named.paths.each do |path, type|
        if why = Iyi::Share.reason(type, @reason_from)
          path.raise "#{boundary.subject} names the constant `#{path} : #{type}`, which is not Share: #{why} (SPEC.md III.4.5)#{or_alone(boundary)}"
        end
      end
    end

    # Every constant a body names, once each, with its value's type.
    class NamedConstants < Visitor
      getter paths = [] of {Path, Type}
      @seen = Set(Const).new

      def visit(node : Path) : Bool
        const = node.target_const
        type = node.type?
        @paths << {node, type} if const && type && @seen.add?(const)
        false
      end

      def visit(node : ASTNode) : Bool
        true
      end
    end

    # iyi: a class variable is module-level state as a constant is (SPEC.md
    # III.4.5), named in the block's own text with nothing the closure
    # lists: a class method whose thread block and starter each ran
    # `@@count += 1` two million times compiled, and printed 2548908 and
    # 2461914 of 4000000. One only its initializer writes is a value, asked
    # what a constant is. One written again - by the block, or anywhere
    # the typer reached - is one cell every thread that names it shares,
    # refused as a captured local assigned after the start is. A
    # thread-local one is every thread's own, and neither.
    def check_thread_class_vars_share(a_def : Def, boundary : ShareBoundary) : Nil
      named = NamedClassVars.new
      a_def.body.accept named
      advice = "so every thread that reaches it shares one mutable cell: #{boundary.race} (SPEC.md III.4.5). #{advise(boundary, "keep")} the value in an `Atomic`, or behind a `Mutex` (std/mutex)#{or_alone(boundary)}"
      named.vars.each do |class_var, var|
        next if var.thread_local?
        if assign = named.assigns[var]?
          assign.raise "#{boundary.subject} assigns `#{class_var.name}`, a class variable, #{advice}"
        end
        if written = var.iyi_written
          write, in_def = written
          where = if in_def && in_def.name != "->"
                    "in `#{in_def.name}`"
                  elsif location = write.location
                    "at line #{location.line_number}"
                  else
                    "outside it"
                  end
          class_var.raise "#{boundary.subject} names the class variable `#{class_var.name}`, which is written after its initializer (#{where}), #{advice}"
        end
        type = var.type?
        next unless type
        if why = Iyi::Share.reason(type, @reason_from)
          class_var.raise "#{boundary.subject} names the class variable `#{class_var.name} : #{type}`, which is not Share: #{why} (SPEC.md III.4.5)#{or_alone(boundary)}"
        end
      end
    end

    # Every class variable a body names, once each, with the variable it
    # is, and the first assignment to each.
    class NamedClassVars < Visitor
      getter vars = [] of {ClassVar, MetaTypeVar}
      getter assigns = {} of MetaTypeVar => ASTNode
      @seen = Set(MetaTypeVar).new

      def initialize
        @assigns.compare_by_identity
        @seen.compare_by_identity
      end

      def visit(node : Assign) : Bool
        target = node.target
        if target.is_a?(ClassVar) && (var = target.var?)
          @assigns[var] ||= node
        end
        true
      end

      def visit(node : ClassVar) : Bool
        var = node.var?
        @vars << {node, var} if var && @seen.add?(var)
        false
      end

      def visit(node : ASTNode) : Bool
        true
      end
    end

    # iyi: a parallel unit may not reach module state that is not Share
    # (SPEC.md III.4.5): the module state the block reaches through the defs
    # it calls, std's and the prelude's included, which the checks above,
    # reading the block's own text, do not see. A parallel block calling
    # `ask`, which ran `DATABASE.query_one` on a pool that assumes one
    # thread, compiled silently, and at 12 workers a request was answered
    # another's rows (#148); 0.22 refuses it, where 0.21 warned, because a
    # unit's own heap (III.4.19) holds only where the module state its code
    # reaches never receives a pointer into it. State a proven
    # `@[SafeReach("why")]` covers is reached as Share state is. The walk is
    # `ShareReach`'s.
    #
    # Each piece of state is gathered once, at the first block that reaches
    # it, by that block's shortest path, counting the other blocks that
    # reach it too; `report_share_reach` refuses them once every block is
    # checked. Refused once per block, iyiturkiye's 91 blocks would have
    # given 1251 refusals about 37 constants (`iyi check`, Linux): iyi-db's
    # `LOG` 88 of them, and the app's own pool, `SQL`, 88 more.
    def check_share_reach(block : Block, a_def : Def, boundary : ShareBoundary) : Nil
      reach = @program.iyi_share_reach
      reach.reach(a_def).each do |found|
        named = found.named
        if named.is_a?(IyiMod::ReachRecord)
          gather_remote_reach(block, boundary, found, named)
          next
        end
        next if named.state.iyi_safe_reach
        if gathered = @share_reach_gathered[named.key]?
          gathered.blocks << block.location.to_s
          next
        end
        why = Iyi::Share.reason(named.type)
        next unless why
        path = found.path.map { |target| "`#{ShareReach.called(target)}`" }
        path << "`#{named.use}`"
        where = named.state.is_a?(Const) ? "the constant" : "the class variable"
        instead = "Keep the value behind a `Mutex` (std/mutex), or, when every thread may reach it safely - every write is before the first parallel task starts, or behind one `Mutex#lock` on a constant or a class variable - say why on #{where}: `@[SafeReach(\"...\")]`, which the compiler proves"
        # A list that is only read - iyi-web's `CONTENT_CODINGS : Array(String)`
        # - is the commonest case, and has a third way out that needs no claim.
        if (list = share_reach_list(named.type))
          instead = "If it is only read, make it a `#{list}` (std/list), which is Share. #{instead}"
        end
        # A package's state is changed in the package, which the program
        # cannot do: the refusal says whose it is and where.
        if (package = reach.package_at(named.declared, @program.iyi_mod_table))
          prefix, file = package
          at = named.state.is_a?(Const) ? named.declared.try { |declared| " at #{file}:#{declared.line_number}" } : nil
          instead = "`#{named.label}` is the package #{prefix}'s#{at}, so the change goes there. #{instead}"
        end
        head = "#{boundary.subject} (#{block_place(block)}) reaches `#{named.label} : #{named.type}` (not Share) through #{path.join(" → ")}"
        tail = ": #{why}. A parallel unit may not reach module state that is not Share (SPEC.md III.4.5). #{instead}"
        @share_reach_gathered[named.key] = ShareReachRefusal.new(block, head, tail, Set{block.location.to_s}, named)
      end
    end

    # The refusal for state a function read from an artifact reaches, as
    # its artifact recorded it (SPEC.md III.4.15); gathered by the state,
    # as the others are. Not for a function whose artifact recorded
    # nothing, an `iyi bind` boundary's: that keeps a plain spawn in its
    # unit, and refusing every parallel block that calls into a bound shard
    # would say only that nothing is known.
    private def gather_remote_reach(block : Block, boundary : ShareBoundary, found : ShareReach::Found, record : IyiMod::ReachRecord) : Nil
      return if record.kind.empty?
      key = {record.module_name, record.label}.hash
      if gathered = @share_reach_gathered[key]?
        gathered.blocks << block.location.to_s
        return
      end
      path = found.path.map { |target| "`#{ShareReach.called(target)}`" }
      path.concat record.path.map { |step| "`#{step}`" }
      path << "`#{record.use}`"
      head = "#{boundary.subject} (#{block_place(block)}) reaches `#{record.label} : #{record.type}` (not Share; module `#{record.module_name}`) through #{path.join(" → ")}"
      tail = ": #{record.why}. A parallel unit may not reach module state that is not Share (SPEC.md III.4.5). The change goes in #{record.module_name}, whose artifact recorded it: keep the value behind a `Mutex` (std/mutex), or say why every thread may reach it with `@[SafeReach(\"...\")]`, which the compiler proves (SPEC.md III.4.4, III.4.15)"
      @share_reach_gathered[key] = ShareReachRefusal.new(block, head, tail, Set{block.location.to_s}, nil)
    end

    # Where a block is written, as a refusal raised at the state names it:
    # `app.iyi:22`.
    private def block_place(block : Block) : String
      at = block.location
      at = at.try(&.expanded_location) || at
      at ? "#{File.basename(at.filename.to_s)}:#{at.line_number}" : "a block"
    end

    # One refusal being gathered: the first block to reach the state, the
    # text either side of the count of the others, every block, by its
    # location, that reaches it - one block typed for two instantiations is
    # one block - and the state, when the program has its declaration.
    record ShareReachRefusal, block : Block, head : String, tail : String, blocks : Set(String), named : ShareReach::Named?

    # The gathered refusals, raised once every block is checked
    # (`Program#semantic_after_top_level`), as one error: the front end
    # stops at its first. It is raised at the state's declaration, with
    # the others listed after it, so `iyi fix` can make the one edit that
    # is safe there: a state a `@[SafeReach]` claim would be proven for -
    # nothing writes it once a parallel task may start - gets the claim
    # (`ReachProof.provable`). The first such state is the one raised, so
    # each round of `iyi fix` takes one; a state no claim would be proven
    # for is raised with the write that breaks the claim, and needs a
    # hand: a `Mutex`, an `Atomic`, a `List`, or a race fixed.
    def report_share_reach(root : ASTNode) : Nil
      return if @share_reach_gathered.empty?
      gathered = @share_reach_gathered.values
      @share_reach_gathered.clear
      states = gathered.compact_map(&.named.try(&.state))
      verdicts = ReachProof.provable(@program, root, states)
      chosen_at = gathered.index { |refusal| (state = refusal.named.try(&.state)) && verdicts[state.object_id]?.nil? && fix_edit(state) } || 0
      chosen = gathered[chosen_at]
      others = chosen.blocks.size - 1
      count = case others
              when 0 then ""
              when 1 then ", as does 1 other parallel block"
              else        ", as do #{others} other parallel blocks"
              end
      message = "#{chosen.head}#{count}#{chosen.tail}"
      edit = nil
      at = chosen.block.location
      if state = chosen.named.try(&.state)
        refusal = verdicts[state.object_id]?
        edit = fix_edit(state) unless refusal
        message += if refusal
                     ". A claim here would not be proven, so `iyi fix` leaves it to a hand: #{refusal}"
                   elsif edit
                     ". Nothing writes it once a parallel task may start, so a claim is proven: `iyi fix` adds `#{SAFE_REACH_FIX}`"
                   else
                     ". Nothing writes it once a parallel task may start, so a claim is proven: write `#{SAFE_REACH_FIX}` on its declaration"
                   end
        at = declaration_of(state) || at if edit
      end
      rest = gathered.each_with_index.reject { |(_, index)| index == chosen_at }.map(&.[0]).to_a
      unless rest.empty?
        listed = rest.map do |refusal|
          label = refusal.head.partition(" reaches ")[2].partition(" (not Share")[0]
          fixed = (state = refusal.named.try(&.state)) && verdicts[state.object_id]?.nil? && fix_edit(state)
          fixed ? "#{label} (`iyi fix` claims it)" : label
        end
        message += ". #{rest.size} more #{rest.size == 1 ? "piece" : "pieces"} of module state #{rest.size == 1 ? "is" : "are"} reached by parallel units the same way: #{listed.join(", ")}"
      end
      ex = at ? TypeException.new(message, at) : TypeException.new(message)
      if edit
        ex.edit_at, ex.suggestion = edit
      end
      raise ex
    end

    # What `iyi fix` writes above a state no write reaches once a parallel
    # task may start: the claim, which the compiler then proves.
    SAFE_REACH_FIX = %(@[SafeReach("set before the first parallel task starts, then only read")])

    # Where the claim goes and what is written: above the line that
    # declares the state - a constant's assignment, a class variable's
    # initializer - by replacing that line's first character with the claim,
    # a line break, the line's indentation and that character. Nil when the
    # declaration is not in a source file the program has, or a class
    # variable has no initializer to place it by.
    private def fix_edit(state : Const | MetaTypeVar) : { {Int32, Int32, Int32}, String }?
      at = declaration_of(state)
      return nil unless at
      return nil if at.original_artifact
      file = at.filename
      return nil unless file.is_a?(String) && File.file?(file)
      line = File.read_lines(file)[at.line_number - 1]?
      return nil unless line
      indent = line.size - line.lstrip.size
      first = line[indent]?
      return nil unless first
      { {at.line_number, indent + 1, 1}, "#{SAFE_REACH_FIX}\n#{line[0, indent]}#{first}" }
    end

    # The line a state is declared on: a constant's assignment, a class
    # variable's initializer.
    private def declaration_of(state : Const | MetaTypeVar) : Location?
      state.is_a?(Const) ? (state.locations.try(&.first?) || state.value.location) : state.initializer.try(&.node.location)
    end

    # `List(String)` for an `Array(String)` whose elements are Share: the
    # immutable list a read-only array can become. Nil for anything else.
    private def share_reach_list(type : Type) : String?
      return nil unless type.is_a?(GenericClassInstanceType) && type.generic_type == @program.array
      element = type.type_vars["T"]?.try(&.type?)
      return nil unless element && Iyi::Share.shareable?(element)
      "List(#{element})"
    end

    @share_reach_gathered = {} of UInt64 => ShareReachRefusal
    # `spawn_pooled` or `spawn_new` by the spawn def instance it was typed
    # beside (`typed_beside`), and the `pinned: true` instance beside it;
    # by identity, since a def's `==` compares its text.
    @pooled_spawns = ({} of Def => {Def?, Def?}).compare_by_identity

    # The assignments to one variable in a body, each with the loops,
    # blocks and procs around it and whether it comes after the call that
    # starts the thread. A name is the variable only where the innermost
    # scope's table says so: a block's own variable of the same name is
    # another cell.
    class CaptureAssignments < Visitor
      getter assigns = [] of {ASTNode, Array(ASTNode), Bool}
      getter start_regions = [] of ASTNode
      getter? found_start = false

      def initialize(@program : Program, @meta : MetaVar, @start : Call?, vars : MetaVars?)
        @regions = [] of ASTNode
        @scopes = [vars] of MetaVars?
      end

      def visit(node : Call)
        if node.same?(@start)
          @found_start = true
          @start_regions = @regions.dup
          return false
        end
        if expanded = node.expanded
          expanded.accept self
          return false
        end
        true
      end

      def visit(node : While)
        @regions << node
        true
      end

      def end_visit(node : While)
        @regions.pop
      end

      def visit(node : Block)
        @regions << node
        # iyi: a captured block is typed as the proc it becomes, so its
        # variables are that proc's table: the block's own held cells made
        # before it was captured, `v = 2` in a stored `keep { v = 2 }` read
        # as some other variable, and a thread reading the `v` it captured
        # while its starter called the block counted 28415 torn reads.
        fun_literal = node.fun_literal
        @scopes << (fun_literal.is_a?(ProcLiteral) ? fun_literal.def.vars : node.vars)
        true
      end

      def end_visit(node : Block)
        @scopes.pop
        @regions.pop
      end

      def visit(node : ProcLiteral)
        @regions << node
        @scopes << node.def.vars
        node.def.body.accept self
        @scopes.pop
        @regions.pop
        false
      end

      def visit(node : FileNode)
        @scopes << @program.file_module?(node.filename).try(&.vars)
        node.node.accept self
        @scopes.pop
        false
      end

      def visit(node : MultiAssign)
        if expanded = node.expanded
          expanded.accept self
          return false
        end
        true
      end

      # Macro code is its expansion. Walked as written it is the macro's text,
      # so `v = ...` inside `{% if true %}` after the start was never noted:
      # it compiled, and a thread reading the captured `Int64 | Float64`
      # counted 243585 torn reads in a debug build.
      def visit(node : MacroIf | MacroFor | MacroExpression | MacroVerbatim)
        node.expanded.try &.accept self
        false
      end

      def end_visit(node : MultiAssign)
        node.targets.each { |target| note(node, target) } unless node.expanded
      end

      def end_visit(node : Assign)
        note(node, node.target)
      end

      def end_visit(node : TypeDeclaration)
        note(node, node.var) if node.value
      end

      # A method's body is not this scope's code. A module's is: an iyi
      # file's top level is the body of the `module` its header names.
      def visit(node : Def | Macro | LibDef | AnnotationDef)
        false
      end

      def visit(node : ASTNode)
        true
      end

      private def note(node : ASTNode, target : ASTNode) : Nil
        return unless target.is_a?(Var)
        return unless @scopes.last.try(&.[target.name]?).same?(@meta)
        @assigns << {node, @regions.dup, @found_start}
      end
    end

    class ClosuredVarsCollector < Visitor
      getter vars : Array(ASTNode)
      @a_def : Def

      def self.collect(a_def)
        visitor = new a_def
        a_def.accept visitor
        visitor.vars
      end

      def initialize(@a_def)
        @vars = [] of ASTNode
      end

      def visit(node : Var)
        if @a_def.vars.try &.[node.name]?.try &.closured?
          @vars << node
        end
        false
      end

      def visit(node : InstanceVar)
        @vars << node
        false
      end

      def visit(node : ASTNode)
        true
      end
    end

    # Whether a body, its inlined blocks and the procs inside it included,
    # calls a method on self without writing a receiver. A call is one when
    # its method takes a self argument, which is what codegen passes self
    # for: not a top-level def, a class method of a plain type, or a
    # function an import names (receiverless, but the module's).
    class ReceiverlessSelfCalls < Visitor
      getter? found = false

      def self.any?(body : ASTNode) : Bool
        visitor = new
        body.accept visitor
        visitor.found?
      end

      def visit(node : Call) : Bool
        return false if @found
        target_defs = node.target_defs
        if !node.obj && !node.uses_with_scope? && target_defs && target_defs.any?(&.owner.passed_as_self?)
          @found = true
          return false
        end
        true
      end

      def visit(node : ASTNode) : Bool
        !@found
      end
    end

    def check_args_are_not_closure(node, message)
      node.args.each do |arg|
        check_arg_is_not_closure(node, message, arg)
      end
    end

    def check_arg_is_not_closure(node, message, arg)
      case arg
      when Expressions
        arg.expressions.each do |exp|
          check_arg_is_not_closure(node, message, exp)
        end
      when Call
        # If the call simply returns its captured block unchanged, we can detect
        # closured vars inside the block during compile-time
        if target_def_is_captured_block?(arg)
          check_arg_is_not_closure(node, message, arg.block.not_nil!.fun_literal)
        end
      when ProcLiteral
        if proc_pointer = arg.proc_pointer
          case proc_pointer.obj
          when Var
            arg.raise "#{message} (closured vars: #{proc_pointer.obj})"
          when InstanceVar
            arg.raise "#{message} (closured vars: self)"
          end
        end

        if arg.def.closure?
          vars = ClosuredVarsCollector.collect arg.def
          if vars.empty?
            message += " (closured vars: self)"
          else
            message += " (closured vars: #{vars.join ", "})"
          end

          arg.raise message
        end
      when ProcPointer
        if expanded = arg.expanded
          return check_arg_is_not_closure(node, message, expanded)
        end

        if arg.obj.try &.type?.try &.passed_as_self?
          arg.raise "#{message} (closured vars: self)"
        end

        owner = arg.call.target_def.owner
        if owner.passed_as_self?
          arg.raise "#{message} (closured vars: self)"
        end
      end
    end

    # Checks whether *arg*'s target def has the following definition:
    #
    # ```
    # def f(&block)
    #   block
    # end
    # ```
    #
    # That is, the def returns its captured block and does nothing else. An
    # example is Proc.new(&block).
    def target_def_is_captured_block?(arg : Call)
      a_def = arg.target_defs.try &.first
      return false unless a_def

      block_arg = a_def.block_arg
      return false unless block_arg

      body_var = a_def.body.as?(Var)
      return false unless body_var && body_var.name == block_arg.name

      true
    end

    def transform(node : ProcPointer)
      super

      if expanded = node.expanded
        return transform(expanded)
      end

      if call = node.call?
        result = call.transform(self)

        # If the transform didn't end up in a Call, it means the
        # call will never be executed.
        if result.is_a?(Call)
          node.call = result
        end
      end

      node
    end

    def transform(node : ProcLiteral)
      # iyi: a proc's body is transformed as a def's is, typed or not. One
      # with no type, in a proc whose def inference left without one (and so
      # NoReturn), was replaced whole with a `can't execute` raise; but a call
      # given a NoReturn argument is never typed either, and it runs. With
      # the block `Proc(Int32, NoReturn)`, `->(x : Int32) : String {
      # wrap(block.call(x)) }` panicked with "can't execute `wrap(block.call(
      # x))`" without calling the block, so neither its side effects nor its
      # own panic happened. The transform rewrites that call to the
      # arguments up to the NoReturn one, and an expression that has no
      # type at all to that same raise, so the proc runs what was written.
      node.def.body = node.def.body.transform(self)

      # iyi: a block a def keeps can end up with a body that has a type only
      # now. A call given a NoReturn argument, `wrap(block.call(x))` where
      # the block is `Proc(Int32, NoReturn)`, is never typed, so the block's
      # def and its proc were left without one while the call that keeps the
      # block went on with the type its block parameter declares; the call
      # was rewritten above to the arguments up to the NoReturn one, which
      # are typed. Type the proc from that body, as inference would have,
      # or code generation finds a kept block with no proc type. Only a
      # block's proc: nothing is bound to it, so setting its type here
      # cannot start inference again in a node that observes it.
      #
      # A body still without a type is one no way out of which returns:
      # inference types a node from any dependency that has a type. The
      # cleanup cuts a list of expressions at its first NoReturn one and
      # leaves the list untyped, `puts "x"; wrap(block.call(y))` and
      # `v = raise "x"; v.to_s` both, so such a block is NoReturn, which is
      # what FixMissingTypes calls a block with no type.
      if node.from_block? && !node.type?
        node.def.set_type(node.def.body.type? || @program.no_return)
        node.update
      end

      node
    end

    def untyped_expression(node, msg = nil)
      ex_msg = String.build do |str|
        str << "can't execute `" << node << "` at " << node.location
        if msg
          str << ": "
          str << msg
        end
      end

      build_raise ex_msg, node
    end

    def build_raise(msg : String, node : ASTNode)
      call = Call.global("raise", StringLiteral.new(msg).at(node)).at(node)
      call.accept MainVisitor.new(@program)
      call
    end

    def transform(node : Yield)
      if expanded = node.expanded
        return expanded.transform(self)
      end

      super

      # If the yield has a no-return expression, the yield never happens:
      # replace it with a series of expressions up to the one that no-returns.
      no_return_index = node.exps.index { |exp| !exp.type? || exp.no_returns? }
      if no_return_index
        exps = Expressions.new(node.exps[0, no_return_index + 1])
        exps.bind_to(exps.expressions.last)
        return exps
      end

      node
    end

    def transform(node : While)
      super
      @program.check_discarded_result(node.body)

      # If the condition is a NoReturn, just replace the whole
      # while with it, since the body will never be executed
      if node.cond.no_returns?
        return node.cond
      end

      node
    end

    def transform(node : If)
      cond_is_truthy, cond_is_falsey = compute_last_truthiness do
        node.cond = node.cond.transform(self)
      end

      node_cond = node.cond

      if node_cond.no_returns?
        return node_cond
      end

      case
      when node_cond.true_literal?
        node.truthy = true
      when node_cond.false_literal?
        node.falsey = true
      when (cond_type = node_cond.type?) && cond_type.nil_type?
        node.falsey = true
      when cond_is_truthy
        node.truthy = true
      when cond_is_falsey
        node.falsey = true
      else
        # Not a special condition
      end

      if node.falsey?
        then_is_truthy = false
        then_is_falsey = false
      else
        then_is_truthy, then_is_falsey = compute_last_truthiness do
          node.then = node.then.transform(self)
        end
      end

      if node.truthy?
        else_is_truthy = false
        else_is_falsey = false
      else
        else_is_truthy, else_is_falsey = compute_last_truthiness do
          node.else = node.else.transform(self)
        end
      end

      case node
      when .and?
        @last_is_truthy = cond_is_truthy && then_is_truthy
        @last_is_falsey = cond_is_falsey || then_is_falsey
      when .or?
        @last_is_truthy = cond_is_truthy || else_is_truthy
        @last_is_falsey = cond_is_falsey && else_is_falsey
      else
        reset_last_status
      end

      node
    end

    def transform(node : IsA)
      super
      reset_last_status
      if replacement = node.syntax_replacement
        return replacement.transform(self)
      end

      const_type = node.const.type?
      return untyped_expression(node) unless const_type

      transform_is_a_or_responds_to node, &.filter_by(const_type)
    end

    def transform(node : RespondsTo)
      super
      reset_last_status
      transform_is_a_or_responds_to node, &.filter_by_responds_to(node.name)
    end

    def transform_is_a_or_responds_to(node, &)
      obj = node.obj

      if obj_type = obj.type?
        filtered_type = yield obj_type

        if obj_type == filtered_type
          @last_is_truthy = true
          if var?(obj)
            return true_literal
          else
            exps = Expressions.new([obj, true_literal] of ASTNode)
            exps.type = @program.bool
            return exps
          end
        end

        unless filtered_type
          @last_is_falsey = true
          if var?(obj)
            return false_literal
          else
            exps = Expressions.new([obj, false_literal] of ASTNode)
            exps.type = @program.bool
            return exps
          end
        end
      end

      node
    end

    def var?(node)
      case node
      when Var, InstanceVar, ClassVar, Global
        true
      else
        false
      end
    end

    def transform(node : Cast)
      node = super

      obj_type = node.obj.type?
      return node unless obj_type

      if node.obj.no_returns?
        return node.obj
      end

      to_type = node.to.type

      if to_type.pointer?
        if obj_type.pointer? || obj_type.reference_like?
          return node
        else
          node.raise "can't cast #{obj_type} to #{to_type}"
        end
      end

      if obj_type.pointer?
        unless to_type.pointer? || to_type.reference_like?
          node.raise "can't cast #{obj_type} to #{to_type}"
        end
      else
        resulting_type = obj_type.filter_by(to_type)
        unless resulting_type
          node.raise "can't cast #{obj_type} to #{to_type}"
        end
      end

      node
    end

    def transform(node : NilableCast)
      node = super

      if node.obj.no_returns?
        return node.obj
      end

      node
    end

    def transform(node : FunDef)
      node_body = node.body
      return node unless node_body

      node.body = node_body.transform(self)

      if node_external = node.external
        node_external.body = node_external.body.transform(self)
      end
      node
    end

    def transform(node : ExceptionHandler)
      node = super

      if node.body.no_returns?
        node.else = nil
      end

      node
    end

    def transform(node : InstanceSizeOf)
      exp_type = node.exp.type?

      if exp_type
        instance_type = exp_type.devirtualize
        if instance_type.struct? || instance_type.module? || instance_type.metaclass? || instance_type.is_a?(UnionType)
          node.exp.raise "instance_sizeof can only be used with a class, but #{instance_type} is a #{instance_type.type_desc}"
        end
      end

      if expanded = node.expanded
        return expanded.transform self
      end

      node
    end

    def transform(node : InstanceAlignOf)
      exp_type = node.exp.type?

      if exp_type
        instance_type = exp_type.devirtualize
        if instance_type.struct? || instance_type.module? || instance_type.metaclass? || instance_type.is_a?(UnionType)
          node.exp.raise "instance_alignof can only be used with a class, but #{instance_type} is a #{instance_type.type_desc}"
        end
      end

      if expanded = node.expanded
        return expanded.transform self
      end

      node
    end

    def transform(node : TupleLiteral)
      super

      unless node.elements.all? &.type?
        return untyped_expression node
      end

      no_return_index = node.elements.index &.no_returns?
      if no_return_index
        exps = Expressions.new(node.elements[0, no_return_index + 1])
        exps.bind_to(exps.expressions.last)
        return exps
      end

      # `node.program` is assigned by `MainVisitor` usually, however
      # it may not be assigned in some edge-case (e.g. this `node` is placed
      # at not invoked block.). This assignment is for it.
      node.program = @program
      node.update
      node.validate_splats!

      node
    end

    def transform(node : NamedTupleLiteral)
      super

      unless node.entries.all? &.value.type?
        return untyped_expression node
      end

      no_return_index = node.entries.index &.value.no_returns?
      if no_return_index
        exps = Expressions.new(node.entries[0, no_return_index + 1].map &.value)
        exps.bind_to(exps.expressions.last)
        return exps
      end

      node.program = @program
      node.update

      node
    end

    def transform(node : CStructOrUnionDef)
      type = node.resolved_type.as(NonGenericClassType)
      node.raise "empty #{type.type_desc}s are disallowed" if type.instance_vars.empty?
      node
    end

    def transform(node : Primitive)
      extra = node.extra
      extra = extra.transform(self) if extra

      # For `allocate` on a virtual abstract type we make `extra`
      # be a call to `raise` at runtime. Here we just replace the
      # "allocate" primitive with that raise call.
      if node.name.in?("allocate", "pre_initialize") && extra
        return extra
      end

      node.extra = extra
      node
    end

    def transform(node : TypeOf)
      node = super

      unless node.type?
        node.unbind_from node.dependencies
        node.bind_to node.expressions
      end

      node
    end

    def transform(node : AssignWithRestriction)
      transform(node.assign)
    end

    @false_literal : BoolLiteral?

    def false_literal
      @false_literal ||= begin
        false_literal = BoolLiteral.new(false)
        false_literal.set_type(@program.bool)
        false_literal
      end
    end

    @true_literal : BoolLiteral?

    def true_literal
      @true_literal ||= begin
        true_literal = BoolLiteral.new(true)
        true_literal.set_type(@program.bool)
        true_literal
      end
    end

    def simple_constant?(node)
      simple_constant?(node, [] of Const)
    end

    def simple_constant?(node, consts)
      case node
      when NilLiteral, BoolLiteral, CharLiteral, NumberLiteral, StringLiteral
        return true
      when Call
        obj = node.obj
        return false unless obj

        case node.args.size
        when 0
          case node.name
          when "+", "-", "~"
            return simple_constant?(obj, consts)
          end
        when 1
          case node.name
          when "+", "-", "*", "&+", "&-", "&*", "/", "//", "&", "|"
            return simple_constant?(obj, consts) && simple_constant?(node.args.first, consts)
          end
        end
      when Path
        if target_const = node.target_const
          return false if consts.includes?(target_const)

          consts << target_const
          return simple_constant?(target_const.value, consts)
        end
      end

      false
    end
  end
end
