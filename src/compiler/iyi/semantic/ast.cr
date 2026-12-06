require "../syntax/ast"

module Iyi
  class ASTNode
    def raise(message, inner = nil, exception_type = Iyi::TypeException, suggestion : String? = nil, size : Int32? = nil)
      ::raise exception_type.for_node(self, message, inner, suggestion, size)
    end

    def simple_literal?
      case self
      when Nop, NilLiteral, BoolLiteral, NumberLiteral, CharLiteral,
           StringLiteral, SymbolLiteral
        true
      else
        false
      end
    end

    # `number_autocast` defines if casting numeric expressions to larger ones is enabled
    def supports_autocast?(number_autocast : Bool = true)
      case self
      when NumberLiteral, SymbolLiteral
        true
      else
        if number_autocast
          case self_type = self.type?
          when IntegerType
            self_type.kind.bytesize <= 64
          when FloatType
            self_type.kind.f32?
          else
            false
          end
        else
          false
        end
      end
    end
  end

  class Var
    def initialize(@name : String, @type : Type)
    end
  end

  # Fictitious node to represent primitives
  class Primitive < ASTNode
    getter name : String
    property extra : ASTNode?

    def initialize(@name : String, @type : Type? = nil)
    end

    def clone_without_location
      Primitive.new(@name, @type)
    end

    def_equals_and_hash name
  end

  # Fictitious node to represent a tuple indexer
  class TupleIndexer < Primitive
    getter index : TupleInstanceType::Index

    def initialize(@index)
      super("tuple_indexer_known_index")
    end

    def clone_without_location
      TupleIndexer.new(index)
    end

    def_equals_and_hash index
  end

  # Fictitious node to represent a type
  class TypeNode < ASTNode
    def initialize(@type : Type)
    end

    def to_macro_id
      @type.not_nil!.devirtualize.to_s
    end

    def clone_without_location
      self
    end

    def_equals_and_hash type
  end

  # Fictitious node to represent an assignment with a type restriction,
  # created to match the assignment of a method argument's default value.
  class AssignWithRestriction < ASTNode
    property assign
    property restriction

    def initialize(@assign : Assign, @restriction : ASTNode)
    end

    def clone_without_location
      AssignWithRestriction.new @assign.clone, @restriction.clone
    end

    def_equals_and_hash assign, restriction
  end

  class Arg
    include Annotatable

    # Name of the original arg if its def has been expanded (default arguments)
    property? original_name : String?

    def initialize(@name : String, @default_value : ASTNode? = nil, @restriction : ASTNode? = nil, external_name : String? = nil, @type : Type? = nil)
      @external_name = external_name || @name
    end

    def original_name
      @original_name || @name
    end

    def clone_without_location
      arg = previous_def

      # An arg's type can sometimes be used as a restriction,
      # and must be preserved when cloned
      arg.set_type @type

      arg.annotations = @annotations.dup
      arg.original_name = original_name

      arg
    end
  end

  class Def
    include Annotatable

    # iyi: Under `-Diyi_observe`, each `@[Effect]` def becomes a wrapper keeping
    # the def's name and a renamed body `__iyi_effect_<name>`.
    # To prevent synthetic `__iyi_effect_` frames from appearing in panics and
    # backtraces, codegen emits the renamed body directly inside its wrapper in
    # every build that has the body (source, producer, and consumer of a travelled body).
    # Codegen dispatch, reach analysis, and stale call-path encoding must use
    # this exact predicate so inlined emission, reachability, and fingerprinting
    # agree across whole-program and artifact builds without reach mismatches.
    def iyi_observer_body? : Bool
      name.starts_with?("__iyi_effect_") && (iyi_observer_wrapped? || iyi_body_travelled?)
    end

    def iyi_observer_body_inlined? : Bool
      iyi_observer_body? && !is_a?(External) && !iyi_from_artifact? && !body.is_a?(Primitive)
    end

    property! owner : Type
    property! original_owner : Type
    # iyi: whether a call has typed this def, as written, at least once: a
    # std module's stored proof leaves out a def that names claimed state
    # and that the proving program never typed, and its claim holds in a
    # program that has not typed it either (`ReachProof#module_proven?`).
    property? iyi_instantiated = false
    property vars : MetaVars?
    property yield_vars : Array(Var)?
    property previous : DefWithMetadata?
    property next : Def?
    property special_vars : Set(String)?
    property freeze_type : Type?
    property block_nest = 0
    property? raises = false
    property? closure = false
    property? self_closured = false
    property? captured_block = false

    # `true` if this def has the `@[NoInline]` annotation
    property? no_inline = false

    # `true` if this def has the `@[AlwaysInline]` annotation
    property? always_inline = false

    # `true` if this def has the `@[ReturnsTwice]` annotation
    property? returns_twice = false

    # Set to the value of the `@[TargetFeature("+sve,+sve2")]` annotation
    property target_features : String? = nil

    # Set to the value of the `@[TargetFeature(cpu: "apple-m4")]` annotation
    property target_cpu : String? = nil

    # `true` if this def has the `@[Naked]` annotation
    property? naked = false

    # Is this a `new` method that was expanded from an initialize?
    property? new = false

    # Name of the original def if this def has been expanded (default arguments)
    property? original_name : String?

    @macro_owner : Type?

    # Used to override the meaning of `self` in restrictions
    property self_restriction_type : Type?

    def macro_owner=(@macro_owner)
    end

    def macro_owner
      @macro_owner || @owner
    end

    def macro_owner?
      @macro_owner
    end

    def original_name
      @original_name || @name
    end

    def add_special_var(name)
      special_vars = @special_vars ||= Set(String).new
      special_vars << name
    end

    # Returns the minimum and maximum number of positional arguments that must
    # be passed to this method, assuming positional parameters are not matched
    # by named arguments.
    def min_max_args_sizes
      max_size = args.size
      default_value_index = args.index(&.default_value)
      min_size = default_value_index || max_size
      splat_index = self.splat_index
      if splat_index
        min_size = {default_value_index || splat_index, splat_index}.min
        if args[splat_index].name.empty?
          max_size = splat_index
        else
          if splat_restriction = args[splat_index].restriction
            min_size += 1 unless splat_restriction.is_a?(Splat) || default_value_index.try(&.< splat_index)
          end
          max_size = Int32::MAX
        end
      end
      {min_size, max_size}
    end

    def clone_without_location
      a_def = previous_def
      a_def.previous = previous
      a_def.raises = raises?
      a_def.no_inline = no_inline?
      a_def.always_inline = always_inline?
      a_def.returns_twice = returns_twice?
      a_def.target_features = target_features
      a_def.target_cpu = target_cpu
      a_def.naked = naked?
      a_def.annotations = annotations
      a_def.new = new?
      a_def.original_name = original_name?
      a_def
    end

    # Yields `arg, arg_index, object, object_index` corresponding
    # to arguments matching the given objects, taking into account this
    # def's splat index.
    def match(objects, &block)
      Splat.match(self, objects) do |arg, arg_index, object, object_index|
        yield arg, arg_index, object, object_index
      end
    end

    def free_var?(node : Path)
      free_vars = @free_vars
      return false unless free_vars
      name = node.single_name?
      !name.nil? && free_vars.includes?(name)
    end

    def free_var?(any)
      false
    end
  end

  class Macro
    include Annotatable

    property! owner : Type

    # Yields `arg, arg_index, object, object_index` corresponding
    # to arguments matching the given objects, taking into account this
    # macro's splat index.
    def match(objects, &block)
      Splat.match(self, objects) do |arg, arg_index, object, object_index|
        yield arg, arg_index, object, object_index
      end
    end

    def matches?(call_args, named_args)
      call_args_size = call_args.size
      my_args_size = args.size
      min_args_size = args.index(&.default_value) || my_args_size
      max_args_size = my_args_size
      splat_index = self.splat_index

      if splat_index
        if args[splat_index].external_name.empty?
          min_args_size = max_args_size = splat_index
        else
          min_args_size -= 1
          max_args_size = Int32::MAX
        end
      end

      # If there are arguments past the splat index and no named args, there's no match,
      # unless all args past it have default values
      if splat_index && my_args_size > splat_index + 1 && !named_args
        unless (splat_index + 1...args.size).all? { |i| args[i].default_value }
          return false
        end
      end

      # If there are more positional arguments than those required, there's no match
      # (if there's less they might be matched with named arguments)
      if call_args_size > max_args_size
        return false
      end

      # If there are named args we must check that all mandatory args
      # are covered by positional arguments or named arguments.
      if named_args
        mandatory_args = BitArray.new(my_args_size)
      elsif call_args_size < min_args_size
        # Otherwise, they must be matched by positional arguments
        return false
      end

      self.match(call_args) do |my_arg, my_arg_index, call_arg, call_arg_index|
        mandatory_args[my_arg_index] = true if mandatory_args
      end

      # Check named args
      named_args.try &.each do |named_arg|
        found_index = args.index { |arg| arg.external_name == named_arg.name }
        if found_index
          # A named arg can't target the splat index
          if found_index == splat_index
            return false
          end

          # Check whether the named arg refers to an argument that was already specified
          if mandatory_args
            if mandatory_args[found_index]
              return false
            end

            mandatory_args[found_index] = true
          else
            if found_index < call_args_size
              return false
            end
          end
        else
          # A double splat matches all named args
          next if double_splat

          return false
        end
      end

      # Check that all mandatory args were specified
      # (either with positional arguments or with named arguments)
      if mandatory_args
        self.args.each_with_index do |arg, index|
          if index != splat_index && !arg.default_value && !mandatory_args[index]
            return false
          end
        end
      end

      true
    end
  end

  class Splat
    # Yields `arg, arg_index, object, object_index` corresponding
    # to def arguments matching the given objects, taking into account the
    # def's splat index.
    def self.match(a_def, objects, &block)
      Splat.before(a_def, objects) do |arg, arg_index, object, object_index|
        yield arg, arg_index, object, object_index
      end
      Splat.at(a_def, objects) do |arg, arg_index, object, object_index|
        yield arg, arg_index, object, object_index
      end
    end

    # Yields `arg, arg_index, object, object_index` corresponding
    # to arguments before a def's splat index, matching the given objects.
    # If there are more objects than arguments in the method, they are not yielded.
    # If splat index is `nil`, all args and objects (with their indices) are yielded.
    def self.before(a_def, objects, &block)
      splat = a_def.splat_index || a_def.args.size
      splat.times do |i|
        obj = objects[i]?
        break unless obj

        yield a_def.args[i], i, obj, i
        i += 1
      end
      nil
    end

    # Yields `arg, arg_index, object, object_index` corresponding
    # to arguments at a def's splat index, matching the given objects.
    # If there are more objects than arguments in the method, they are not yielded.
    # If splat index is `nil`, all args and objects (with their indices) are yielded.
    def self.at(a_def, objects, &block)
      splat_index = a_def.splat_index
      return unless splat_index

      splat_size = Splat.size(a_def, objects, splat_index)
      splat_size.times do |i|
        obj_index = splat_index + i
        obj = objects[obj_index]?
        break unless obj

        yield a_def.args[splat_index], splat_index, obj, obj_index
      end

      nil
    end

    # Returns the splat size of this def matching the given objects.
    def self.size(a_def, objects, splat_index = a_def.splat_index)
      if splat_index
        objects.size - splat_index
      else
        0
      end
    end
  end

  class FunDef
    property! external : External
  end

  class If
    # This is set to `true` for an `If` that was created from an `&&` expression.
    property? and = false

    # This is set to `true` for an `If` that was created from an `||` expression.
    property? or = false

    # This is set to `true` when the compiler is sure that the condition is truthy
    property? truthy = false

    # This is set to `true` when the compiler is sure that the condition is falsey
    property? falsey = false

    def clone_without_location
      a_if = previous_def
      a_if.and = and?
      a_if.or = or?
      a_if
    end
  end

  class MetaVar < ASTNode
    include SpecialVar

    property name : String

    # This is the context of the variable: who allocates it.
    # It can either be the Program (for top level variables),
    # a Def or a Block.
    property context : ASTNode | NonGenericModuleType | Nil

    property freeze_type : Type?

    # True if we need to mark this variable as nilable
    # if this variable is read.
    property? nil_if_read = false

    # A variable is closured if it's used in a ProcLiteral context
    # where it wasn't created.
    getter? closured = false

    # Is this metavar assigned a value?
    property? assigned_to = false

    # Is this metavar closured in a mutable way?
    # This means it's closured and it got a value assigned to it more than once.
    # If that's the case, when it's closured then all local variable related to
    # it will also be bound to it.
    property? mutably_closured = false

    # iyi heap22 C1: a struct (an `Atomic`, a record, a static array) a
    # crossing block captures (`ProcLiteral#iyi_cross`). The scope changes
    # it in place after the block is made, and the block must see that, so
    # it is not copied into the block's context: it lives in a cell of its
    # own, the scope's slot and the block's context both holding the
    # cell's address. Publishing the block's context then publishes the
    # cell and not the scope's context with its other slots.
    property? iyi_boxed = false

    # Local variables associated with this meta variable.
    # Can be Var or MetaVar.
    property(local_vars) { [] of ASTNode }

    # iyi: closured so far by nothing but `defer`'s panic-walk proc
    # (`Def#iyi_defer?`). That proc runs when the frame never resumes, so
    # it cannot change the variable under a narrowing: reads outside it
    # stay in `local_vars`, unbound, until an ordinary closure arrives, and
    # the proc's own reads wait in `iyi_defer_local_vars`. Before this a
    # `defer x` made a later `x = x.size` unbind every `is_a?` on `x`.
    getter? iyi_defer_only = false
    property(iyi_defer_local_vars) { [] of ASTNode }

    def initialize(@name : String, @type : Type? = nil)
    end

    # Marks this variable as closured; *by_defer* when every proc it is
    # captured through is a `defer`'s.
    def mark_as_closured(by_defer : Bool = false)
      @iyi_defer_only = (!@closured || @iyi_defer_only) && by_defer
      @closured = true

      return unless mutably_closured?

      # If a meta var is not readonly and it became a closure we must
      # bind all previously related local vars to it so that
      # they get all types assigned to it.
      @iyi_defer_local_vars.try &.each &.bind_to self
      return if @iyi_defer_only

      @local_vars.try &.each &.bind_to self
    end

    # True if this variable belongs to the given context
    # but must be allocated in a closure.
    def closure_in?(context)
      closured? && belongs_to?(context)
    end

    # True if this variable belongs to the given context.
    def belongs_to?(context)
      @context.same?(context)
    end

    # Is this metavar associated with any local vars?
    def local_vars?
      @local_vars
    end

    def ==(other : self)
      name == other.name
    end

    def clone_without_location
      self
    end

    def inspect(io : IO) : Nil
      io << name
      if type = type?
        io << " : "
        type.to_s(io)
      end
      io << " (nil-if-read)" if nil_if_read?
      io << " (closured)" if closured?
      io << " (mutably-closured)" if mutably_closured?
      io << " (assigned-to)" if assigned_to?
      io << " (object id: #{object_id})"
    end

    def pretty_print(pp)
      pp.text inspect
    end
  end

  alias MetaVars = Hash(String, MetaVar)

  # A variable belonging to a type: a global,
  # class or instance variable (globals belong to the program).
  class MetaTypeVar < Var
    include Annotatable

    property nil_reason : NilReason?

    # The owner of this variable, useful for showing good
    # error messages.
    property! owner : Type

    # The (optional) initial value of a class variable
    property initializer : ClassVarInitializer?

    # iyi: the initial value as it was *written*, for `TypeDecl#class_vars`
    # (SPEC.md IV.2).
    #
    # A class variable's value has to run on the far side of an artifact, so it
    # travels as source — and the node above is not that source by the time an
    # artifact is written. `CleanupTransformer` replaces it with what the
    # literal expanded to, so `@@nums = [1, 2, 3]` reached the format as five
    # statements over three temporaries and a consumer parsing them back said
    # "read before assignment to local variable '__temp_2'".
    #
    # Recorded where the initialiser is first gathered, which is before any of
    # that. Empty for a variable with none, and for one written `= nil`: the
    # compiler drops a nil initialiser because assigning nil assigns nothing.
    property iyi_initialiser_source : String = ""

    # iyi: the first write to a class variable the typer met outside its
    # initializer - an assignment, or a `pointerof` that can write it - and
    # the def it is in, for the thread gate (SPEC.md III.4.5). A class
    # variable only its initializer writes is a value; one written again is
    # a cell every thread that names it shares. Code nothing calls is never
    # typed, and never runs, so it writes nothing here.
    property iyi_written : {ASTNode, Def?}? = nil

    property freeze_type : Type?

    # Flag used during codegen to indicate the initializer is simple
    # and doesn't require a call to a function
    property? simple_initializer = false

    # Is this variable thread local? Only applicable
    # to global and class variables.
    setter thread_local = false

    # iyi: the class variable this one is a copy of, for a subclass's or a
    # generic instance's copy of an inherited class variable
    # (`lookup_class_var?`). The copy is thread-local exactly when its origin
    # is. It used to take the origin's flag when it was made, but the typer
    # sets the flag when it reaches the declaration, and a fully typed def
    # naming `Sub.inh` is typed before the class body: `Sub::inh` came out a
    # plain global shared by every thread or a thread-local by where that def
    # stood.
    property iyi_copy_of : MetaTypeVar? = nil

    def thread_local? : Bool
      @thread_local || !!@iyi_copy_of.try(&.thread_local?)
    end

    # iyi: the reason a class variable's `@[SafeReach("...")]` gives: the
    # program says every thread may reach it through a call, and the walk
    # from a shared block does not warn about it (SPEC.md III.4.4).
    property iyi_safe_reach : String? = nil

    # Is this variable "unsafe" (no need to check if it was initialized)?
    property? uninitialized = false

    # Was this class_var already read during the codegen phase?
    # If not, and we are at the place that declares the class var, we can
    # directly initialize it now, without checking for an `init` flag.
    property? read = false

    # If true, there's no need to check whether the class var was initialized or
    # not when reading it.
    property? no_init_flag = false

    enum Kind
      Class
      Instance
      Global
    end

    def kind
      case name[0]
      when '@'
        if name[1] == '@'
          Kind::Class
        else
          Kind::Instance
        end
      else
        Kind::Global
      end
    end

    def global?
      kind.global?
    end
  end

  class ClassVar
    # The "real" variable associated with this node,
    # belonging to a type.
    property! var : MetaTypeVar
  end

  class Global
    property! var : MetaTypeVar
  end

  class Path
    property target_const : Const?
    property target_type : Type?
    property syntax_replacement : ASTNode?
  end

  class Call
    property before_vars : MetaVars?

    def clone_without_location
      cloned = previous_def

      # This is needed because this call might have resolved
      # to a macro and has an expansion.
      cloned.expanded = expanded.clone

      cloned
    end
  end

  class Block
    property scope : Type?
    property vars : MetaVars?
    property after_vars : MetaVars?
    property context : Def | NonGenericModuleType | Nil
    property fun_literal : ASTNode?
    property freeze_type : Type?
    property? visited = false

    getter(:break) { Var.new("%break") }
  end

  class ProcLiteral
    # iyi: the literal is a crossing block's - a parallel unit's, a
    # thread's, a `@[Share]` def's - in a `-Dheap_partitions` build
    # (heap22 C1): its closure gets a typed context of its own, holding
    # only its captures, with no link to the scope's context, so that
    # publishing it publishes nothing else (`CodeGenVisitor#iyi_c1_proc`).
    getter? iyi_crossing = false

    # Marks the literal a crossing block's, and boxes each variable of the
    # scope it captures that a copy would part from the scope's
    # (`MetaVar#iyi_boxed?`).
    def iyi_cross : Nil
      @iyi_crossing = true
      vars = self.def.vars
      return unless vars
      iyi_capture_names.each do |name|
        meta = vars[name]?
        next unless meta && meta.closured? && !meta.belongs_to?(self.def) && (type = meta.type?)
        meta.iyi_boxed = true unless ProcLiteral.iyi_copyable?(type)
      end
    end

    # Every variable name the body uses, its blocks and procs included: the
    # captures are the scope's closured variables among these.
    def iyi_capture_names : Array(String)
      names = IyiNames.new
      self.def.body.accept names
      names.names
    end

    # Whether a capture of *type* may be copied into a C1 context: a value
    # nothing changes in place - a reference, a number, a bool, a char, a
    # symbol, nil, a pointer, a proc, or a tuple or union of them. A struct
    # is changed in place through the scope's variable after the block is
    # made, and a copy would not see it: bench/heap_crossings' `ring` spun
    # forever on a copied `Atomic(Int32)` the scope set (Linux, 2026-11-11).
    # The rule refuses a capture assigned again after the crossing, so a
    # value copied at the block is the one it reads.
    def self.iyi_copyable?(type : Type) : Bool
      case type
      when UnionType
        type.union_types.all? { |member| iyi_copyable?(member) }
      when TupleInstanceType
        type.tuple_types.all? { |member| iyi_copyable?(member) }
      when NamedTupleInstanceType
        type.entries.all? { |entry| iyi_copyable?(entry.type) }
      when PrimitiveType, PointerInstanceType, ProcInstanceType
        true
      else
        !type.struct?
      end
    end

    class IyiNames < Visitor
      getter names = [] of String
      @seen = Set(String).new

      def visit(node : Var) : Bool
        @names << node.name if @seen.add?(node.name)
        false
      end

      def visit(node : ASTNode) : Bool
        true
      end
    end
  end

  class While
    property break_vars : Array(MetaVars)?

    def has_breaks?
      !!@break_vars
    end
  end

  class Break
    property! target : ASTNode
  end

  class Next
    property! target : ASTNode
  end

  class Return
    property! target : Def
  end

  class IsA
    property syntax_replacement : Call?
  end

  module ExpandableNode
    property expanded : ASTNode?
  end

  {% for name in %w(And Or
                   ArrayLiteral HashLiteral RegexLiteral RangeLiteral
                   Case StringInterpolation
                   MacroExpression MacroIf MacroFor MacroVerbatim MultiAssign
                   SizeOf InstanceSizeOf AlignOf InstanceAlignOf OffsetOf Global Require Select
                   ImportDecl) %}
    class {{name.id}}
      include ExpandableNode
    end
  {% end %}

  class ClassDef
    property! resolved_type : ClassType
  end

  class ModuleDef
    property! resolved_type : ModuleType
  end

  class TraitDef
    property! resolved_type : ModuleType
  end

  class ImplDef
    # The type the trait is implemented for. For a generic impl this is the
    # uninstantiated generic type — `Box`, not `Box(Int32)`.
    property! resolved_type : ModuleType
  end

  class LibDef
    property! resolved_type : LibType
  end

  class CStructOrUnionDef
    property! resolved_type : NonGenericClassType
  end

  class Alias
    property! resolved_type : AliasType
  end

  class AnnotationDef
    include Annotatable

    property! resolved_type : AnnotationType
  end

  class External < Def
    property? external_var : Bool = false
    property real_name : String
    property! fun_def : FunDef
    property call_convention : LLVM::CallConvention?
    property wasm_import_module : String?

    property? dead = false
    property? used = false
    property? varargs = false

    # An External is also used to represent external variables
    # such as libc's `$errno`, which can be annotated with
    # `@[ThreadLocal]`. This property is `true` in that case.
    property? thread_local = false

    def initialize(name : String, args : Array(Arg), body, @real_name : String)
      super(name, args, body, nil, nil, nil)
    end

    def mangled_name(program, obj_type)
      case real_name
      when "__crystal_main", "__iyi_main"
        program.main_name
      else
        real_name
      end
    end

    def compatible_with?(other)
      return false if args.size != other.args.size
      return false if varargs? != other.varargs?

      args.each_with_index do |arg, i|
        return false if arg.type != other.args[i].type
      end

      type == other.type
    end

    def_hash @real_name, @varargs, @fun_def
  end

  class EnumDef
    property! resolved_type : EnumType
  end

  class Yield
    property expanded : Call?
  end

  class NilReason
    enum Reason
      UsedBeforeInitialized
      UsedSelfBeforeInitialized
      InitializedInRescue
    end

    getter name : String
    getter reason : Reason
    getter nodes : Array(ASTNode)?
    getter scope : Type?

    def initialize(@name, @reason : Reason, @nodes = nil, @scope = nil)
    end
  end

  class Asm
    property output_ptrofs : Array(PointerOf)?
  end

  # Fictitious node that means "all these nodes come from this file"
  class FileNode < ASTNode
    property node : ASTNode
    property filename : String

    def initialize(@node : ASTNode, @filename : String)
    end

    def accept_children(visitor)
      @node.accept visitor
    end

    def clone_without_location
      self
    end

    def_equals_and_hash node, filename
  end

  class Assign
    # Whether a class variable assignment needs to be skipped
    # because it was replaced with another initializer
    #
    # ```
    # class Foo
    #   @@x = 1 # This will never execute
    #   @@x = 2
    # end
    # ```
    property? discarded = false
  end

  class TypeDeclaration
    # Whether a class variable assignment needs to be skipped
    # because it was replaced with another initializer
    #
    # ```
    # class Foo
    #   @@x : Int32 = 1 # This will never execute
    #   @@x : Int32 = 2
    # end
    # ```
    property? discarded = false
  end

  # Fictitious node to represent an id inside a macro
  class MacroId < ASTNode
    property value : String

    def initialize(@value)
    end

    def to_macro_id
      @value
    end

    def clone_without_location
      self
    end

    def_equals_and_hash value
  end

  # Fictitious node representing a variable in macros
  class MetaMacroVar < ASTNode
    property name : String
    property default_value : ASTNode?

    # The instance variable associated with this meta macro var
    property! var : MetaTypeVar

    def initialize(@name, @type)
    end

    def self.class_desc
      "MetaVar"
    end

    def clone_without_location
      self
    end
  end

  # Fictitious node to mean a location in code shouldn't be reached.
  # This is used in the implicit `else` branch of a case.
  class Unreachable < ASTNode
    def clone_without_location
      Unreachable.new
    end
  end

  class ProcLiteral
    # If this ProcLiteral was created from expanding a ProcPointer,
    # this holds the reference to it.
    property proc_pointer : ProcPointer?
  end

  class ProcPointer
    property expanded : ASTNode?
  end
end
