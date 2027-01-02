require "llvm"
require "../syntax/parser"
require "../syntax/visitor"
require "../semantic"
require "../program"
require "./llvm_builder_helper"
require "./abi/*"

module Iyi
  # ABI runtime symbol names (__iyi_* vs __crystal_*) are dynamic methods on
  # Program and CodeGenVisitor (abi_name, main_name, raise_name, malloc_name, etc.),
  # selected based on the program language mode (Program#iyi_abi?).
  IYI_NEW_NAME = "__iyi_new"
  # iyi: the collector's write barrier (GC_DESIGN.md Stage 9). While a mark
  # runs beside the program, every store of a pointer-bearing value is
  # bracketed: `begin` marks the thread as inside a barrier so a stop
  # defers past it, the store lands, and the barrier shades whatever the
  # destination now holds. The flag the store checks is `__iyi_marking`,
  # a byte codegen defines and the marker sets.
  WRITE_BARRIER_BEGIN_NAME = "__iyi_write_barrier_begin"
  WRITE_BARRIER_NAME       = "__iyi_write_barrier"
  MARKING_NAME             = "__iyi_marking"
  # iyi: the slow half of a loop's back-edge check (SPEC.md III.4.13, part
  # 9), which the prelude defines and a program with a worker pool calls
  # when the pool's monitor has flagged the worker running it.
  PREEMPT_NAME = "__iyi_preempt"

  class Program
    def run(code, filename : String? = nil, debug = Debug::Default)
      parser = new_parser(code)
      parser.filename = filename
      node = parser.parse
      node = normalize node
      node = semantic node
      evaluate node, debug: debug
    end

    def evaluate(node, debug = Debug::Default)
      visitor = CodeGenVisitor.new self, node, single_module: true, debug: debug
      visitor.accept node
      visitor.process_finished_hooks
      visitor.finish

      llvm_mod = visitor.modules[""].mod
      llvm_mod.target = target_machine.triple

      main = visitor.typed_fun?(llvm_mod, visitor.main_name).not_nil!

      # It seems the JIT doesn't like it if we return an empty type (struct {})
      llvm_context = llvm_mod.context
      main_return_type = main.type.return_type
      main_return_type = llvm_context.void if node.type.nil_type?

      wrapper_type = LLVM::Type.function([] of LLVM::Type, main_return_type)
      wrapper = llvm_mod.functions.add("__evaluate_wrapper", wrapper_type) do |func|
        func.basic_blocks.append "entry" do |builder|
          argc = llvm_context.int32.const_int(0)
          argv = llvm_context.void_pointer.pointer.null
          ret = builder.call(main.type, main.func, [argc, argv])
          (node.type.void? || node.type.nil_type?) ? builder.ret : builder.ret(ret)
        end
      end

      llvm_mod.verify

      # iyi: the value holds the engine, and the engine is disposed when the
      # collector takes both. A value can point into the module - a spec's
      # `to_string` reads a string the code returned - so disposing at the
      # end of this method, as the block form did, frees what the caller is
      # about to read. The block form only ever looked safe because disposing
      # never happened (`JITCompiler#dispose`).
      jit = LLVM::JITCompiler.new(llvm_mod)
      jit.run_function wrapper, [] of LLVM::GenericValue, llvm_context
    end

    def run(code, return_type : T.class, filename : String? = nil, debug = Debug::Default) forall T
      parser = new_parser(code)
      parser.filename = filename
      node = parser.parse
      node = normalize node
      node = semantic node
      evaluate node, T, debug: debug
    end

    def evaluate(node, return_type : T.class, debug = Debug::Default) : T forall T
      llvm_context =
        {% if LibLLVM::IS_LT_110 %}
          LLVM::Context.new
        {% elsif LibLLVM::IS_LT_210 %}
          begin
            ts_ctx = LLVM::Orc::ThreadSafeContext.new
            ts_ctx.context
          end
        {% else %}
          LLVM::Context.new(dispose_on_finalize: false)
        {% end %}

      visitor = CodeGenVisitor.new self, node, single_module: true, debug: debug, llvm_context: llvm_context
      visitor.accept node
      visitor.process_finished_hooks
      visitor.finish

      llvm_mod = visitor.modules[""].mod
      llvm_mod.target = target_machine.triple

      main = visitor.typed_fun?(llvm_mod, visitor.main_name).not_nil!

      # void (*__evaluate_wrapper)(void*)
      wrapper_type = LLVM::Type.function([llvm_context.void_pointer], llvm_context.void)
      wrapper = llvm_mod.functions.add("__evaluate_wrapper", wrapper_type) do |func|
        func.basic_blocks.append "entry" do |builder|
          argc = llvm_context.int32.const_int(0)
          argv = llvm_context.void_pointer.pointer.null
          ret = builder.call(main.type, main.func, [argc, argv])
          unless node.type.void? || node.type.nil_type?
            out_ptr = func.params[0]
            {% if LibLLVM::IS_LT_150 %}
              out_ptr = builder.bit_cast out_ptr, main.type.return_type.pointer
            {% end %}
            builder.store(ret, out_ptr)
          end
          builder.ret
        end
      end

      llvm_mod.verify

      result = uninitialized T

      {% if LibLLVM::IS_LT_110 %}
        LLVM::JITCompiler.new(llvm_mod) do |jit|
          func_ptr = jit.function_address("__evaluate_wrapper")
          func = Proc(T*, Nil).new(func_ptr, Pointer(Void).null)
          func.call(pointerof(result))
        end
      {% else %}
        lljit_builder = LLVM::Orc::LLJITBuilder.new
        lljit = LLVM::Orc::LLJIT.new(lljit_builder)

        {% unless LibLLVM::IS_LT_210 %}
          ts_ctx = LLVM::Orc::ThreadSafeContext.new(llvm_context)
        {% end %}

        dylib = lljit.main_jit_dylib
        dylib.link_symbols_from_current_process(lljit.global_prefix)
        tsm = LLVM::Orc::ThreadSafeModule.new(llvm_mod, ts_ctx)
        lljit.add_llvm_ir_module(dylib, tsm)

        func_ptr = lljit.lookup("__evaluate_wrapper")
        func = Proc(T*, Nil).new(func_ptr, Pointer(Void).null)
        func.call(pointerof(result))
      {% end %}

      result
    end

    def codegen(node, single_module = false, debug = Debug::Default,
                frame_pointers = FramePointers::Auto, discard_value_names = false)
      visitor = CodeGenVisitor.new self, node, single_module: single_module,
        debug: debug, frame_pointers: frame_pointers, discard_value_names: discard_value_names
      Prof.span("  codegen: visitor.accept") { visitor.accept node }
      Prof.span("  codegen: finished hooks") { visitor.process_finished_hooks }
      Prof.span("  codegen: visitor.finish") { visitor.finish }

      visitor.modules
    end

    def llvm_id
      @llvm_id ||= LLVMId.new(self)
    end

    def llvm_typer
      @llvm_typer ||= LLVMTyper.new(self, LLVM::Context.new)
    end

    def size_of(type, typer : LLVMTyper = llvm_typer)
      if type.void?
        # We need `sizeof(Void)` to be 1 because doing
        # `Pointer(Void).malloc` must work like `Pointer(UInt8).malloc`,
        # that is, consider Void like the size of a byte.
        1_u64
      else
        typer.size_of(typer.llvm_type(type))
      end
    end

    def instance_size_of(type, typer : LLVMTyper = llvm_typer)
      typer.size_of(typer.llvm_struct_type(type))
    end

    def align_of(type, typer : LLVMTyper = llvm_typer)
      if type.void?
        # We need `alignof(Void)` to be 1 because it is effectively the smallest
        # possible alignment for any type.
        1_u32
      else
        typer.align_of(typer.llvm_type(type))
      end
    end

    def instance_align_of(type, typer : LLVMTyper = llvm_typer)
      typer.align_of(typer.llvm_struct_type(type))
    end

    def offset_of(type, element_index, typer : LLVMTyper = llvm_typer)
      return 0_u64 if type.extern_union? || type.is_a?(StaticArrayInstanceType)
      typer.offset_of(typer.llvm_type(type), element_index)
    end

    def instance_offset_of(type, element_index, typer : LLVMTyper = llvm_typer)
      # extern unions and static arrays must be value types, which always use
      # the above `offset_of` instead. Under iyi's layout a class's fields
      # are its elements; under Crystal's the type id word comes first.
      typer.offset_of(typer.llvm_struct_type(type), element_index + (iyi_object_layout? ? 0 : 1))
    end
  end

  class CodeGenVisitor < Visitor
    SYMBOL_TABLE_NAME = ":symbol_table"

    include LLVMBuilderHelper

    getter llvm_mod : LLVM::Module
    getter builder : IyiLLVMBuilder
    getter main : LLVM::Function
    getter modules : Hash(String, ModuleInfo)
    getter context : Context
    getter llvm_typer : LLVMTyper
    getter alloca_block : LLVM::BasicBlock
    getter entry_block : LLVM::BasicBlock
    getter personality_name : String
    property last : LLVM::Value

    delegate abi_prefix, abi_name, main_name, raise_name, raise_overflow_name,
      raise_cast_failed_name, raise_closure_to_c_name, malloc_name, malloc_atomic_name, realloc_name,
      get_exception_name, once_init_name, once_name,
      type_id_to_class_name_map_name, to: @program

    class LLVMVar
      getter pointer : LLVM::Value
      getter type : Type

      # Normally a variable is associated with an alloca.
      # So for example, if you have a "x = Reference.new" you will have
      # an "Reference**" llvm value and you need to load that value
      # to access it.
      # However, the "self" argument is not copied to a local variable:
      # it's accessed from the arguments list, and is a "Reference*"
      # llvm value, so in a way it's "already loaded".
      # This field is true if that's the case.
      getter already_loaded : Bool
      getter debug_variable_created : Bool

      def initialize(@pointer, @type, @already_loaded = false, @debug_variable_created = false)
      end
    end

    alias LLVMVars = Hash(String, LLVMVar)

    record Handler, node : ExceptionHandler, context : Context
    record StringKey, mod : LLVM::Module, string : String
    record ModuleInfo, mod : LLVM::Module, typer : LLVMTyper, builder : IyiLLVMBuilder

    @abi : ABI
    @main_ret_type : Type
    @argc : LLVM::Value
    @argv : LLVM::Value
    @rescue_block : LLVM::BasicBlock?
    @catch_pad : LLVM::Value?
    @fun_types : Hash({LLVM::Module, String}, LLVM::Type)
    @sret_value : LLVM::Value?
    @cant_pass_closure_to_c_exception_call : Call?
    @main_llvm_context : LLVM::Context
    @main_llvm_typer : LLVMTyper
    @main_module_info : ModuleInfo
    @main_builder : IyiLLVMBuilder
    @call_location : Location?

    @malloc_fun : LLVMTypedFunction?
    @malloc_atomic_fun : LLVMTypedFunction?
    @iyi_new_fun : LLVMTypedFunction?
    @realloc_fun : LLVMTypedFunction?
    @write_barrier_begin_fun : LLVMTypedFunction?
    @write_barrier_fun : LLVMTypedFunction?
    @iyi_preempt_fun : LLVMTypedFunction?
    @iyi_preempt_on : Bool?
    @raise_overflow_fun : LLVMTypedFunction?
    @raise_cast_failed_fun : LLVMTypedFunction?
    @iyi_cast_sources : Array(Type)?
    @iyi_nilable_unions : Set(Type)?
    @iyi_class_name_count : Int32?
    @raise_closure_to_c_fun : LLVMTypedFunction?
    @c_malloc_fun : LLVMTypedFunction?
    @c_realloc_fun : LLVMTypedFunction?

    def initialize(@program : Program, @node : ASTNode,
                   @single_module : Bool = false,
                   @debug = Debug::Default,
                   @frame_pointers : FramePointers = :auto,
                   @llvm_context : LLVM::Context = LLVM::Context.new,
                   @discard_value_names : Bool = false)
      @llvm_context.discard_value_names = true if @discard_value_names
      # iyi: the debugging switches the hot paths ask about, read once a
      # build rather than at every `unreachable` and every function: each
      # read is a `getenv` and an entry in the build's record (`ENV`, in
      # build_inputs.cr), about 12,000 of them a build of a 7,000-line
      # program.
      @debug_codegen = !ENV["IYI_DEBUG_CODEGEN"]?.nil?
      @trace_def_fun = ENV["IYI_TDF"]?
      @trace_sym = ENV["IYI_SYM"]?
      @abi = ABI.from(@program.target_machine)
      # LLVM::Context.register(@llvm_context, "main")
      @llvm_mod = configure_module(@llvm_context.new_module("main_module"))
      @main_mod = @llvm_mod
      @main_llvm_context = @main_mod.context
      @llvm_typer = LLVMTyper.new(@program, @llvm_context)
      @main_llvm_typer = @llvm_typer
      @main_ret_type = node.type? || @program.nil_type
      ret_type = @llvm_typer.llvm_return_type(@main_ret_type)
      main_type = LLVM::Type.function([llvm_context.int32, llvm_context.void_pointer.pointer], ret_type)
      @main = @llvm_mod.functions.add(main_name, main_type)
      @main.linkage = LLVM::Linkage::Internal if @single_module
      @fun_types = { {@llvm_mod, main_name} => main_type }

      if @program.has_flag?("msvc")
        @personality_name = "__CxxFrameHandler3"
        @main.personality_function = windows_personality_fun.func
      else
        @personality_name = abi_name("personality")
      end

      @context = Context.new @main, main_type, @program
      @context.return_type = @main_ret_type

      @argc = @main.params[0]
      @argc.name = "argc"

      @argv = @main.params[1]
      @argv.name = "argv"

      @builder = new_builder(@main_llvm_context)
      @main_builder = @builder

      @main_module_info = ModuleInfo.new(@main_mod, @main_llvm_typer, @builder)
      @modules = {"" => @main_module_info} of String => ModuleInfo
      @types_to_modules = {} of Type => ModuleInfo

      # iyi: the unit a callee should be copied into while emitting code that
      # will travel in a `.iyimod` (SPEC.md IV.1g). Nil in every build that is
      # not writing artifacts, which is every build that is not making a
      # library out of a module.
      @iyi_closure_host = nil.as(ModuleInfo?)

      set_internal_fun_debug_location(@main, main_name, nil)

      @alloca_block, @entry_block = new_entry_block_chain "alloca", "entry"

      @in_lib = false
      @strings = {} of StringKey => LLVM::Value
      @symbols = {} of String => Int32
      @symbols_by_index = [] of String
      @symbol_table_values = [] of LLVM::Value
      program.symbols.each_with_index do |sym, index|
        @symbols[sym] = index
        @symbols_by_index << sym
        @symbol_table_values << build_string_constant(sym, sym)
      end

      unless program.symbols.empty?
        symbol_table = define_symbol_table @llvm_mod, @llvm_typer
        symbol_table.initializer = llvm_type(@program.string).const_array(@symbol_table_values)
      end

      program.const_slices.each_value do |info|
        define_slice_constant(info)
      end

      @last = llvm_nil
      @fun_literal_count = 0

      # This flag is to generate less code. If there's an if in the middle
      # of a series of expressions we don't need the result, so there's no
      # need to build a phi for it.
      # Also, we don't need the value of unions returned from calls if they
      # are not going to be used.
      @needs_value = true

      @unused_fun_defs = [] of FunDef
      @proc_counts = Hash(String, Int32).new(0)

      # We need to define __crystal_malloc and __crystal_realloc as soon as possible,
      # to avoid some memory being allocated with plain malloc.
      codegen_well_known_functions @node

      initialize_predefined_constants

      if @debug.line_numbers?
        set_current_debug_location Location.new(@program.filename || "(no name)", 1, 1)
      end

      once_init
      initialize_simple_constants
      iyi_declare_artifact_class_vars

      alloca_vars @program.vars, @program

      emit_vars_debug_info(@program.vars) if @debug.variables?

      # iyi: in a chaos build the program's top-level code checks at its
      # loops' back-edges as a def's code does (SPEC.md III.4.17): the main
      # thread is never a pool worker, so nothing preempts it elsewhere, but
      # the chaos scheduler runs every task on it and preempts there.
      @context.iyi_preempt = iyi_chaos? && iyi_preempt_on?
    end

    getter llvm_context

    def configure_module(llvm_mod)
      llvm_mod.data_layout = @program.target_machine.data_layout

      # enable branch authentication instructions (BTI)
      if @program.has_flag?("aarch64")
        if @program.has_flag?("branch-protection=bti")
          llvm_mod.add_flag(:override, "branch-target-enforcement", 1)
        end
      end

      # enable control flow enforcement protection (CET): IBT and/or SHSTK
      if @program.has_flag?("x86_64") || @program.has_flag?("i386")
        if @program.has_flag?("cf-protection=branch") || @program.has_flag?("cf-protection=full")
          llvm_mod.add_flag(:override, "cf-protection-branch", 1)
        end

        if @program.has_flag?("cf-protection=return") || @program.has_flag?("cf-protection=full")
          llvm_mod.add_flag(:override, "cf-protection-return", 1)
        end
      end

      llvm_mod
    end

    def new_builder(llvm_context)
      wrap_builder(llvm_context.new_builder)
    end

    # Here we only initialize simple constants, those
    # that has simple values like 1, "foo" and other literals.
    def initialize_simple_constants
      @program.const_initializers.each do |initializer|
        # Simple constants are never initialized: they are always inlined
        next if initializer.compile_time_value
        next unless initializer.simple?

        initialize_simple_const(initializer)
      end
    end

    # iyi: emits the class variables an imported artifact's object code refers
    # to (SPEC.md IV.2).
    #
    # A class variable is a global defined in the main module, and a main
    # module never travels. Codegen is demand-driven, so the consumer emits the
    # globals its own code reaches — and the code that reaches these is a unit
    # it did not compile. `App::Counter::Tally::seen` was undefined at the end
    # of a build with every declaration it needed.
    #
    # Here rather than beside `iyi_define_all_type_ids`, which runs after
    # `__crystal_main` is closed: a type id is a number and can be written into
    # a global from anywhere, while a class variable may have an *initialiser*
    # that has to run, and it has to run here — before the program's own code,
    # in the same place the module's own build ran it.
    #
    # Resolved by name rather than carried as the variable, because when the
    # artifact was read its declarations had only just been parsed: what settles
    # a class variable's type is a later pass over the tree.
    private def iyi_declare_artifact_class_vars : Nil
      return if @program.iyi_artifact_class_vars.empty?

      @program.iyi_artifact_class_vars.each do |qualified, lazy|
        owner_name, separator, name = qualified.partition("::@@")
        next if separator.empty?

        # `Owner+::@@name` is a read through the virtual owner, and what the
        # unit calls is `~Owner+::name:read` (`+.class` for a class method's).
        virtual = owner_name.ends_with?("+.class") ? :metaclass : (owner_name.ends_with?("+") ? :instance : nil)
        owner_name = owner_name.rchop("+.class").rchop("+") if virtual

        # A type private to a file prints without its file, so the name that
        # travelled is the plain one and the program's own namespace does not
        # hold it: Crystal's Windows `ConsoleUtils` is private to
        # `file_descriptor.cr`, and a bound `JSON` whose object code read
        # `@@remaining_unit` left that global undefined on Windows alone,
        # the one platform whose library has the module. Every file that
        # holds a type of that name is asked; a global defined and not read
        # costs its bytes and nothing else.
        owners = [] of Type
        if owner = iyi_lookup_class_var_owner(owner_name, @program)
          owners << owner
        else
          @program.file_modules.each_value do |file_module|
            if owner = iyi_lookup_class_var_owner(owner_name, file_module)
              owners << owner
            end
          end
        end

        owners.each do |owner|
          next unless owner.is_a?(ClassVarContainer)

          if virtual
            iyi_define_virtual_class_var_read owner, "@@#{name}", virtual == :metaclass
            next
          end

          class_var = owner.class_vars?.try &.[]?("@@#{name}")
          next unless class_var && class_var.type?

          iyi_define_class_var class_var, lazy
        end
      end
    end

    # The dispatching read an artifact's unit calls for a class variable it
    # reached through a virtual owner, defined over this program's own
    # subclasses - which are the producer's and any the consumer added - the
    # way `read_virtual_class_var_ptr` defines it for the program's own read.
    # The variable itself is read inside it on the ordinary path, so its
    # global, its flag and its initialiser come with it. A type this program
    # never subclassed has no virtual type, and nothing could call the read.
    private def iyi_define_virtual_class_var_read(owner : Type, name : String, metaclass : Bool) : Nil
      virtual = owner.virtual_type!
      return unless virtual.is_a?(VirtualType)

      if metaclass
        meta = virtual.metaclass
        return unless meta.is_a?(VirtualMetaclassType)
        class_var = meta.lookup_class_var?(name)
        return unless class_var && class_var.type?
        fun_name = "~#{class_var_global_name(class_var)}:read"
        typed_fun?(@main_mod, fun_name) || create_read_virtual_metaclass_var_ptr_function(fun_name, class_var, meta)
      else
        class_var = virtual.lookup_class_var?(name)
        return unless class_var && class_var.type?
        fun_name = "~#{class_var_global_name(class_var)}:read"
        typed_fun?(@main_mod, fun_name) || create_read_virtual_class_var_ptr_function(fun_name, class_var, virtual)
      end
    end

    # What the unit refers to, made to exist — and only that.
    #
    # *lazy* is the artifact's answer rather than this build's guess, and it has
    # to be. A unit that reads a class variable with a live initialiser calls
    # `~Owner::name:read`, a main-module function that initialises on first
    # use; one reading a variable without an initialiser reads the global. Both
    # are decided where the *producer* emitted the read, and neither side can
    # work the other out: iyi's prelude has no `__crystal_once`, so nothing
    # under it ever takes the lazy branch, and assuming it here dies on
    # `BUG: __crystal_once is not defined`. Assuming the other leaves
    # `~Exception::CallStack::skip:read` undefined in a `--crystal` build,
    # which is what `bench/bind_roundtrip.sh` caught.
    #
    # Marked read before the read function is built, because that is what it
    # *is*: something read it, in code this program links and did not compile.
    # It also puts the consumer's own later pass on the same branch — a class
    # variable it initialises for itself now does it through the flag rather
    # than eagerly, so the initialiser still runs exactly once.
    #
    # Nothing here initialises. A variable whose declaration travelled has its
    # initialiser in the consumer's own tree and runs on the ordinary path, and
    # one of the library's runs where that library says. What is missing is
    # only ever the global, and the function that reaches it.
    private def iyi_define_class_var(class_var : MetaTypeVar, lazy : Bool) : Nil
      # A thread-local one is not reached through its global but through a
      # `noinline` function that hands back the address, and that function is
      # the main module's. Defined whichever way the variable is read: the
      # accessor around it is the unit's own copy either way.
      if class_var.thread_local?
        declare_thread_local_fun class_var_global_name(class_var), class_var.type, class_var
      end

      initializer = class_var.initializer

      if lazy && initializer && !class_var.uninitialized?
        class_var.read = true
        # Builds the init function, the global and the flag, and defines the
        # read function in the main module. Not called: the unit calls it where
        # it means to, and calling it here would make lazy state eager.
        create_read_class_var_function(class_var, initializer)
        return
      end

      global = declare_class_var(class_var)

      # A global with no initialiser is a *declaration* in LLVM rather than a
      # definition, and would leave the symbol as undefined as it was. Null is
      # what the module's own build gave it: nothing had assigned it there
      # either, which is the whole shape of a lazy `class_getter`. Anything
      # that does assign it overwrites this.
      unless global.initializer
        global.initializer = @main_llvm_typer.llvm_type(class_var.type).null
      end
    end

    # The type a qualified name refers to, walking the program's own namespaces.
    #
    # Own rather than looked up: `lookup_class_var?` walks ancestors and copies
    # what it finds onto the asking type, which would answer for a name this
    # program does not actually own.
    private def iyi_lookup_class_var_owner(qualified : String, found : Type) : Type?
      qualified.split("::").each do |part|
        next if part.empty?
        types = found.types?
        return nil unless types
        child = types[part]?
        return nil unless child
        found = child
      end
      found
    end

    def wrap_builder(builder)
      IyiLLVMBuilder.new builder, llvm_typer, c_printf_fun
    end

    # iyi: whether this build may make what its main module defines private
    # to it, which a single module (`--release`) does with every type id,
    # constant, class variable and runtime `fun`.
    #
    # Not when an artifact's object code links in beside it (SPEC.md IV.1g).
    # That code is the units of a build with many modules, and a unit reaches
    # all of these by name in the main module: `x + 1` calls
    # `__iyi_raise_overflow`, a class's `new` reads `X:type_id` and
    # `X:headed`, `group` reads `IyiScheduler`'s class variables. Internal,
    # they were invisible to it, and `--release --use-iyimod` linked no module
    # that did any of that: `unresolved external symbol __iyi_raise_overflow`
    # for a module of one `x + 1`, 126 symbols for one that used `group`. They
    # keep the linkage a build of many modules gives them, which is what every
    # consumer without `--release` already links against.
    def iyi_internalise? : Bool
      @single_module && @program.iyi_artifact_objects.empty?
    end

    def define_symbol_table(llvm_mod, llvm_typer)
      llvm_mod.globals[SYMBOL_TABLE_NAME]? || begin
        global = llvm_mod.globals.add llvm_typer.llvm_type(@program.string).array(@symbol_table_values.size), SYMBOL_TABLE_NAME
        if llvm_mod != @main_mod
          global.linkage = LLVM::Linkage::External
        elsif iyi_internalise?
          global.linkage = LLVM::Linkage::Internal
        end
        global.global_constant = true
        global
      end
    end

    def define_slice_constant(info : Program::ConstSliceInfo)
      initializer = const_slice_data_array(info)
      global = @llvm_mod.globals.add(initializer.type, info.name)
      if @llvm_mod != @main_mod
        global.linkage = LLVM::Linkage::External
      elsif iyi_internalise?
        global.linkage = LLVM::Linkage::Internal
      end
      global.global_constant = true
      global.initializer = initializer
    end

    private def const_slice_data_array(info : Program::ConstSliceInfo)
      args = info.args.to_unsafe
      kind = info.element_type
      llvm_element_type = llvm_type(@program.type_from_literal_kind(kind))

      {% unless LibLLVM::IS_LT_210 %}
        case kind
        when .u8?, .u16?, .u32?, .u64?, .i8?, .i16?, .i32?, .i64?, .f32?, .f64?
          return llvm_element_type.const_data_array(info.to_bytes)
        end
      {% end %}

      case kind
      when .u8?, .i8?
        return llvm_context.const_bytes(info.to_bytes)
      end

      llvm_elements = Array.new(info.args.size) do |i|
        num = args[i].as(NumberLiteral)
        case kind
        in .i8?   then llvm_element_type.const_int(num.value.to_i8)
        in .i16?  then llvm_element_type.const_int(num.value.to_i16)
        in .i32?  then llvm_element_type.const_int(num.value.to_i32)
        in .i64?  then llvm_element_type.const_int(num.value.to_i64)
        in .i128? then llvm_element_type.const_int(num.value.to_i128)
        in .u8?   then llvm_element_type.const_int(num.value.to_u8)
        in .u16?  then llvm_element_type.const_int(num.value.to_u16)
        in .u32?  then llvm_element_type.const_int(num.value.to_u32)
        in .u64?  then llvm_element_type.const_int(num.value.to_u64)
        in .u128? then llvm_element_type.const_int(num.value.to_u128)
        in .f32?  then llvm_element_type.const_float(num.value)
        in .f64?  then llvm_element_type.const_double(num.value)
        end
      end
      llvm_element_type.const_array(llvm_elements)
    end

    class CodegenWellKnownFunctions < Visitor
      @codegen : CodeGenVisitor

      def initialize(@codegen)
      end

      def visit(node : FileNode)
        true
      end

      def visit(node : Expressions)
        true
      end

      def visit(node : FunDef)
        case node.name
        when @codegen.malloc_name, @codegen.malloc_atomic_name, @codegen.realloc_name, @codegen.raise_name,
             @codegen.personality_name, @codegen.get_exception_name, @codegen.raise_overflow_name,
             @codegen.raise_cast_failed_name, @codegen.raise_closure_to_c_name, @codegen.once_init_name, @codegen.once_name,
             WRITE_BARRIER_BEGIN_NAME, WRITE_BARRIER_NAME, PREEMPT_NAME
          @codegen.accept node
        end

        false
      end

      def visit(node : ASTNode)
        false
      end
    end

    def codegen_well_known_functions(node)
      visitor = CodegenWellKnownFunctions.new(self)
      node.accept visitor
    end

    def visit_any(node)
      !@builder.end
    end

    def type
      context.type.not_nil!
    end

    def finish
      clear_current_debug_location if @debug.line_numbers?
      codegen_return @main_ret_type

      # If there are no instructions in the alloca block and the
      # const block, we just removed them (less noise)
      if alloca_block.instructions.empty?
        alloca_block.delete
      else
        br_block_chain alloca_block, entry_block
      end

      @unused_fun_defs.each do |node|
        codegen_fun node.real_name, node.external, @program, is_exported_fun: true
      end

      unless @program.iyi_artifact_objects.empty?
        iyi_define_all_type_ids
        iyi_define_all_symbol_values
        iyi_define_all_match_funs
        iyi_define_metaclass_fun
        iyi_define_all_artifact_const_reads
        iyi_define_msvc_catch_globals if @program.has_flag?("msvc")
        iyi_define_type_id_to_class_name_map if @program.iyi_abi?
      end

      iyi_fill_type_id_to_class_name_map

      # iyi: the mark loop runs inside the built program, so the pointer
      # maps it reads must be embedded in that program's own image (GC_DESIGN.md
      # Stage 5). The prelude's `IyiMark` reaches them through an external
      # global named `__iyi_gc_layouts`; `gc_layouts.cr` gives the symbol its
      # one real definition whenever this flag selected the iyi heap.
      iyi_define_gc_layouts if @program.iyi_gc_arena?

      env_dump = ENV["DUMP"]?
      dump_llvm_regex : Rx::Pattern? = nil
      case env_dump
      when Nil
        # Nothing
      when "1"
        dump_all_llvm = true
      else
        # iyi: DUMP holds a pattern a person typed, and Iyi::Rx refuses what
        # it does not implement rather than matching it with other semantics
        # (SPEC.md III.10). Refusal is one line naming the pattern and the
        # reason, never a backtrace from inside the engine.
        begin
          dump_llvm_regex = Rx::Pattern.compile(env_dump)
        rescue ex : Rx::SyntaxError
          raise CompilerError.new("invalid pattern in DUMP=#{env_dump.inspect}: #{ex.message} (Iyi::Rx, the compiler's engine, keeps linear time: no backreferences, recursion or backtracking controls)", :USAGE_ERROR)
        end
      end

      @modules.each do |name, info|
        mod = info.mod
        push_debug_info_metadata(mod) unless @debug.none?
        iyi_probe_stack(mod)

        mod.dump if dump_all_llvm || dump_llvm_regex.try &.matches?(name)

        # Always run verifications so we can catch bugs earlier and more often.
        # We can probably remove this, or only enable this when compiling in
        # release mode, once we reach 1.0.
        #
        # iyi: one module is verified here; a unit per type is verified by
        # `CompilationUnit#prepare`, on the codegen threads. Each unit's
        # module has a context of its own (`type_module`), so nothing stops
        # them being verified at once, and here they were 64 ms of one core
        # out of `Codegen (crystal)`'s 0.31 s for samples/iyi/cores.iyi
        # (Linux, 12 vCPU, `IYI_PROF=1`, release compiler).
        mod.verify if @single_module
      end

      if type_info_path = ENV["IYI_DUMP_TYPE_INFO"]?.presence
        dump_type_info(type_info_path)
      end
      dump_type_id if ENV["IYI_DUMP_TYPE_ID"]? == "1"
    end

    # iyi: every function this unit defines touches its frame a page at a
    # time, top down, before it uses any of it, so running off the end of a
    # stack faults on the guard page under it rather than past it.
    #
    # A fiber's stack has one guard page (`IyiFiber#map_stack`), and a frame
    # is carved with one `sub rsp`; a frame larger than the page, written
    # first at its low end, stepped over the guard into whatever mapping lay
    # below, which is often another fiber's stack or the heap, and the
    # program went on with that memory overwritten. Inline probes are LLVM's
    # (`"probe-stack"="inline-asm"`): a loop of `sub $4096, %rsp` and a store
    # to the new top, so the guard is the first page past the end anything
    # touches whatever the frame's size, and the fault arrives within a page
    # of the stack pointer, where `IyiStackGuard` names it a stack overflow.
    #
    # Not on Windows: there a frame over a page already calls `__chkstk`,
    # which touches each page below the TEB's StackLimit in order, and
    # LLVM's x86 backend reads the attribute there as the name of the probe
    # function to call. Not on wasm32, whose stack is not paged.
    private def iyi_probe_stack(mod : LLVM::Module) : Nil
      return if @program.has_flag?("win32") || @program.has_flag?("wasm32")
      mod.functions.each do |func|
        next if func.basic_blocks.empty?
        func.add_attribute "probe-stack", value: "inline-asm"
      end
    end

    def visit(node : Annotation)
      false
    end

    def visit(node : FunDef)
      if @in_lib
        return false
      end

      # iyi: the back-edge's slow half is the pool's, and a program with no
      # pool neither calls it nor carries it (`iyi_preempt_on?`).
      return false if node.name == PREEMPT_NAME && !iyi_preempt_on?

      # The JSPI host entry and its wrappers are runtime-only exports. Keep
      # them only when a freestanding program has a path that can park.
      if @program.has_flag?("wasm32") && !@program.has_flag?("wasi") && !@program.iyi_wasm_tasks_reached? &&
         node.name.in?("iyi_fiber_entry", "__iyi_wasm_swap", "__iyi_wasm_idle", "__iyi_wasm_fiber_exit")
        return false
      end

      unless node.external.dead?
        # Mark as dead so we don't generate it twice
        # (can happen with well known functions like __crystal_raise)
        node.external.dead = true

        if node.external.used?
          codegen_fun node.real_name, node.external, @program, is_exported_fun: true
        else
          # If the fun is not invoked we codegen it at the end so
          # we don't have issues with constants being used before
          # they are declared.
          # But, apparently, llvm requires us to define them so that
          # calls can find them, so we do so.
          codegen_fun node.real_name, node.external, @program, is_exported_fun: false
          @unused_fun_defs << node
        end
      end

      false
    end

    def visit(node : FileNode)
      with_context(Context.new(context.fun, context.fun_type, context.type)) do
        file_module = @program.file_module(node.filename)
        if vars = file_module.vars?
          set_current_debug_location Location.new(node.filename, 1, 1) if @debug.line_numbers?
          alloca_vars vars, file_module

          emit_vars_debug_info(vars) if @debug.variables?
        end
        accept node.node
        @last = llvm_nil
      end

      false
    end

    def visit(node : Nop)
      @last = llvm_nil
      false
    end

    def visit(node : NilLiteral)
      @last = llvm_nil
      false
    end

    def visit(node : BoolLiteral)
      @last = int1(node.value ? 1 : 0)
      false
    end

    def visit(node : CharLiteral)
      @last = int32(node.value.ord)
      false
    end

    def visit(node : NumberLiteral)
      case node.kind
      in .i8?
        @last = int8(node.value.to_i8)
      in .u8?
        @last = int8(node.value.to_u8)
      in .i16?
        @last = int16(node.value.to_i16)
      in .u16?
        @last = int16(node.value.to_u16)
      in .i32?
        @last = int32(node.value.to_i32)
      in .u32?
        @last = int32(node.value.to_u32)
      in .i64?
        @last = int64(node.value.to_i64)
      in .u64?
        @last = int64(node.value.to_u64)
      in .i128?
        @last = int128(node.value.to_i128)
      in .u128?
        @last = int128(node.value.to_u128)
      in .f32?
        @last = float32(node.value)
      in .f64?
        @last = float64(node.value)
      end
      false
    end

    def visit(node : StringLiteral)
      @last = build_string_constant(node.value, node.value)
      false
    end

    def visit(node : SymbolLiteral)
      @last = iyi_symbol_value(node.value)
      false
    end

    def visit(node : TupleLiteral)
      request_value do
        type = node.type.as(TupleInstanceType)

        if node.elements.any?(Splat)
          tuple_size = node.elements.sum do |exp|
            exp.is_a?(Splat) ? exp.type.as(TupleInstanceType).tuple_types.size : 1
          end
          exp_values = Array({Type, LLVM::Value}).new(tuple_size)

          node.elements.each do |exp|
            accept exp

            if exp.is_a?(Splat)
              tuple_type = exp.type.as(TupleInstanceType)
              tuple_type.tuple_types.each_with_index do |subtype, j|
                exp_values << {subtype, codegen_tuple_indexer(tuple_type, @last, j)}
              end
            else
              exp_values << {exp.type, @last}
            end
          end

          @last = allocate_tuple(type) do |_, i|
            exp_values[i]
          end
        else
          @last = allocate_tuple(type) do |tuple_type, i|
            exp = node.elements[i]
            accept exp
            {exp.type, @last}
          end
        end
      end
      false
    end

    def visit(node : NamedTupleLiteral)
      request_value do
        type = node.type.as(NamedTupleInstanceType)
        struct_type = llvm_type(type)
        tuple = alloca struct_type
        node.entries.each do |entry|
          accept entry.value
          index = type.name_index(entry.key).not_nil!
          entry_type = type.entries[index].type
          assign aggregate_index(struct_type, tuple, index), entry_type, entry.value.type, @last
        end
        @last = tuple
      end
      false
    end

    def visit(node : PointerOf)
      @last = case node_exp = node.exp
              when Var
                context.vars[node_exp.name].pointer
              when InstanceVar
                instance_var_ptr context.type.remove_typedef, node_exp.name, llvm_self_ptr
              when ClassVar
                # Make sure the class var is initializer before taking a pointer of it
                if node_exp.var.initializer
                  initialize_class_var(node_exp)
                end
                # iyi: recorded here as well as at the two reads, because this
                # is the third way a unit reaches one and it reaches the
                # *global* rather than either read. `gcry` writes
                # `@@old_segv = uninitialized LibC::Sigaction` and only ever
                # passes `pointerof(@@old_segv)` to `sigaction`, so the
                # variable travelled in the declarations, was named by no
                # `ClassVarRef`, and a consumer's link ended on `undefined
                # symbol: Gcry::SegvReport::old_segv`.
                iyi_record_unit_class_var node_exp.var, lazy: false
                get_global class_var_global_name(node_exp.var), node_exp.type, node_exp.var
              when Global
                node.raise "BUG: there should be no use of global variables other than $~ and $?"
              when Path
                # Make sure the constant is initialized before taking a pointer of it
                const = node_exp.target_const.not_nil!
                read_const_pointer(const)
              when ReadInstanceVar
                accept node_exp.obj
                instance_var_ptr (node_exp.obj.type), node_exp.name, @last
              when Call
                # lib external var
                extern = node_exp.dependencies.first.as(External)
                var = get_external_var(extern)
                check_c_fun extern.type, var
              else
                raise "BUG: #{node}"
              end
      false
    end

    def visit(node : ProcLiteral)
      fun_literal_name = fun_literal_name(node)
      @program.stale_recorder.try &.record_proc_literal(node, fun_literal_name)
      is_closure = node.def.closure?

      # If we don't care about a proc literal's return type then we mark the associated
      # def as returning void. This can't be done in the type inference phase because
      # of bindings and type propagation.
      if node.force_nil?
        node.def.set_type @program.nil
      else
        # Use proc literal's type, which might have a broader type then the body
        # (for example, return type: Int32 | String, body: String)
        node.def.set_type node.return_type
      end

      # iyi: into the unit that is travelling, when one is (SPEC.md IV.1g).
      #
      # A proc literal is otherwise emitted into `_main`, and the unit that
      # creates one refers to it from there — which is fine for a program and
      # not for an artifact: the router's unit called
      # `~procProc(Context, String)^kemal/router.iyi:211` and the producing
      # build had left the definition in a module nothing carries. Nor could
      # the consumer make its own, because the name has the file and line it
      # was written on in it and the consumer reads declarations under another
      # filename.
      #
      # So it goes where the code that made it goes, private to that unit —
      # the same answer, and the same reason, as the callees the closure
      # already copies.
      host = @iyi_closure_host
      linkage_name = @program.iyi_closure_linkage_name(fun_literal_name, host.try(&.mod.name),
        host.nil? || host.mod == @main_mod)
      if host && linkage_name != fun_literal_name && @llvm_mod != host.mod
        node.raise "cannot reference a private carried closure from another LLVM module"
      end
      if is_closure && (c1 = iyi_c1_proc(node, linkage_name, host))
        the_fun, ctx_ptr = c1
      else
        the_fun = codegen_fun linkage_name, node.def, context.type,
          fun_module_info: host || @main_module_info, is_fun_literal: true,
          is_closure: is_closure, iyi_internal: !host.nil?
      end
      if linkage_name != fun_literal_name && the_fun.func.name != linkage_name
        node.raise "carried closure LLVM symbol collision: #{linkage_name}"
      end
      the_fun =
        if host
          check_mod_fun host.mod, the_fun.func.name, the_fun
        else
          check_main_fun the_fun.func.name, the_fun
        end

      set_current_debug_location(node) if @debug.line_numbers?
      fun_ptr = cast_to_void_pointer(the_fun.func)
      if ctx_ptr
        ctx_ptr = cast_to_void_pointer(ctx_ptr)
      elsif is_closure
        ctx_ptr = cast_to_void_pointer(context.closure_ptr.not_nil!)
      else
        ctx_ptr = llvm_context.void_pointer.null
      end
      @last = make_fun node.type, fun_ptr, ctx_ptr

      false
    end

    def fun_literal_name(node : ProcLiteral)
      location = node.location.try &.expanded_location
      if location && (type = node.type?)
        proc_name = true
        # The file this build read it from, which for a body read from an
        # artifact is the artifact (`Location#read_from`): the artifact's own
        # object code names its procs after the source, and a body compiled
        # here is not that code.
        filename = location.read_from.as(String)
        # Joined with `SYMBOL_JOIN`, and the type and the path written as text
        # a person chose: a quoted `NamedTuple` key in the type, a package's
        # `@v1.0.0` directory in the path (`Iyi.symbol_text`).
        fun_literal_name = Iyi.safe_mangling(@program, String.build do |str|
          str << "~proc"
          Iyi.symbol_text(str, type.to_s)
          str << SYMBOL_JOIN
          Iyi.symbol_text(str, Iyi.relative_filename(filename))
          str << ':' << location.line_number
        end)
      else
        proc_name = false
        fun_literal_name = "~fun_literal"
      end
      proc_count = @proc_counts[fun_literal_name]
      proc_count += 1
      @proc_counts[fun_literal_name] = proc_count

      if proc_count > 1
        if proc_name
          fun_literal_name = "#{fun_literal_name[0...5]}#{proc_count}#{fun_literal_name[5..-1]}"
        else
          fun_literal_name = "#{fun_literal_name}#{proc_count}"
        end
      end

      fun_literal_name
    end

    def visit(node : ProcPointer)
      owner = node.call.target_def.owner

      if obj = node.obj
        accept obj
        call_self = @last
      elsif owner.passed_as_self?
        call_self = llvm_self
      end

      last_fun = target_def_fun(node.call.target_def, owner)

      set_current_debug_location(node) if @debug.line_numbers?
      fun_ptr = cast_to_void_pointer(last_fun.func)
      if call_self && !owner.metaclass? && !owner.is_a?(LibType)
        ctx_ptr = cast_to_void_pointer(call_self)
      else
        ctx_ptr = llvm_context.void_pointer.null
      end
      @last = make_fun node.type, fun_ptr, ctx_ptr

      false
    end

    def visit(node : Expressions)
      old_needs_value = @needs_value
      @needs_value = false

      last_index = node.expressions.size - 1
      node.expressions.each_with_index do |exp, i|
        @needs_value = true if old_needs_value && i == last_index
        accept exp
      end

      @needs_value = old_needs_value
      false
    end

    def visit(node : Return)
      node_type = accept_control_expression(node)

      codegen_return_node(node, node_type)

      false
    end

    def codegen_return_node(node, node_type)
      execute_ensures_until(node.target.as(Def), node_type)

      if return_phi = context.return_phi
        return_phi.add @last, node_type
      else
        codegen_return node_type
      end
    end

    def codegen_return(type : NoReturnType | Nil)
      unreachable
    end

    def codegen_return(type : Type)
      return if @builder.end

      method_type = context.return_type.not_nil!
      if method_type.void?
        ret
      elsif method_type.nil_type?
        ret
      elsif method_type.no_return?
        unreachable
      else
        value = upcast(@last, method_type, type)
        if indirect_return = context.indirect_return
          store_value value, method_type, indirect_return, fresh: true
          ret
        else
          ret to_rhs(value, method_type)
        end
      end
    end

    def visit(node : ClassDef)
      node.hook_expansions.try &.each do |hook|
        accept hook
      end
      accept node.body
      @last = llvm_nil
      false
    end

    def visit(node : ModuleDef)
      accept node.body
      @last = llvm_nil
      false
    end

    # iyi: like `ModuleDef` — the body is what carries code, and the trait and
    # target paths are declarations rather than expressions, so they are never
    # typed and must not be walked.
    def visit(node : ImplDef | TraitDef)
      accept node.body
      @last = llvm_nil
      false
    end

    # iyi: `type Elem` is answered at declaration time; nothing of it survives
    # into the code.
    def visit(node : AssocTypeDecl)
      @last = llvm_nil
      false
    end

    def visit(node : LibDef)
      @in_lib = true
      accept node.body
      @in_lib = false
      @last = llvm_nil
      false
    end

    def visit(node : CStructOrUnionDef)
      @last = llvm_nil
      false
    end

    def visit(node : EnumDef)
      node.members.each do |member|
        if member.is_a?(Assign)
          accept member
        end
      end

      @last = llvm_nil
      false
    end

    def visit(node : ExternalVar)
      @last = llvm_nil
      false
    end

    def visit(node : TypeDef)
      @last = llvm_nil
      false
    end

    def visit(node : Alias)
      @last = llvm_nil
      false
    end

    def visit(node : TypeOf)
      # convert virtual metaclasses to non-virtual ones, because only the
      # non-virtual type IDs are needed
      set_current_debug_location(node) if @debug.line_numbers?
      @last = type_id(node.type.devirtualize)
      false
    end

    def visit(node : SizeOf)
      @last = trunc(llvm_size(node.exp.type.sizeof_type), llvm_context.int32)
      false
    end

    def visit(node : InstanceSizeOf)
      @last = trunc(llvm_struct_size(node.exp.type.sizeof_type), llvm_context.int32)
      false
    end

    def visit(node : AlignOf)
      @last = trunc(llvm_alignment(node.exp.type.sizeof_type), llvm_context.int32)
      false
    end

    def visit(node : InstanceAlignOf)
      @last = trunc(llvm_struct_alignment(node.exp.type.sizeof_type), llvm_context.int32)
      false
    end

    def visit(node : Include)
      node.hook_expansions.try &.each do |hook|
        accept hook
      end

      @last = llvm_nil
      false
    end

    def visit(node : Extend)
      node.hook_expansions.try &.each do |hook|
        accept hook
      end

      @last = llvm_nil
      false
    end

    def visit(node : If)
      if node.truthy?
        accept node.cond
        accept node.then
        if @needs_value && (node_type = node.type?) && (then_type = node.then.type?)
          @last = upcast(@last, node_type, then_type)
        end
        return false
      end

      if node.falsey?
        accept node.cond
        accept node.else
        if @needs_value && (node_type = node.type?) && (else_type = node.else.type?)
          @last = upcast(@last, node_type, else_type)
        end
        return false
      end

      then_block, else_block = new_blocks "then", "else"

      request_value do
        set_current_debug_location(node) if @debug.line_numbers?
        codegen_cond_branch node.cond, then_block, else_block
      end

      Phi.open(self, node, @needs_value) do |phi|
        codegen_if_branch phi, node.then, then_block, false
        codegen_if_branch phi, node.else, else_block, true
      end

      false
    end

    def codegen_if_branch(phi, node, branch_block, last)
      position_at_end branch_block
      accept node
      phi.add @last, node.type?, last
    end

    def visit(node : While)
      set_ensure_exception_handler(node)

      with_cloned_context do
        context.repeats = true
        cond = node.cond.single_expression
        endless_while = cond.true_literal?

        if endless_while
          while_block = new_block "while"

          Phi.open(self, node, @needs_value) do |phi|
            context.while_block = while_block
            context.break_phi = phi
            context.next_phi = nil

            br while_block

            position_at_end while_block

            discard_value(node.body)
            iyi_back_edge while_block
          end
        else
          while_block, body_block, fail_block = new_blocks "while", "body", "fail"

          Phi.open(self, node, @needs_value) do |phi|
            context.while_block = while_block
            context.break_phi = phi
            context.next_phi = nil

            br while_block

            position_at_end while_block

            request_value do
              set_current_debug_location node.cond if @debug.line_numbers?
              codegen_cond_branch node.cond, body_block, fail_block
            end

            position_at_end body_block

            discard_value(node.body)
            iyi_back_edge while_block

            position_at_end fail_block

            phi.add llvm_nil, @program.nil, last: true
          end
        end
      end

      false
    end

    def codegen_cond_branch(node_cond, then_block, else_block)
      cond codegen_cond(node_cond), then_block, else_block

      nil
    end

    def codegen_cond(node : ASTNode)
      accept node
      codegen_cond node.type.remove_indirection
    end

    def visit(node : Not)
      request_value(node.exp)
      @last = codegen_cond node.exp.type.remove_indirection
      @last = not @last
      false
    end

    def visit(node : Break)
      set_current_debug_location(node) if @debug.line_numbers?
      node_type = accept_control_expression(node)

      case target = node.target
      when Call
        if break_phi = context.break_phi
          execute_ensures_until(target, node_type)

          break_phi.add @last, node_type
          return false
        end
      when While
        if break_phi = context.break_phi
          execute_ensures_until(target, node_type)

          break_phi.add @last, node_type
          return false
        end
      end

      node.raise "BUG: unknown exit for break"
    end

    def visit(node : Next)
      set_current_debug_location(node) if @debug.line_numbers?
      node_type = accept_control_expression(node)

      case target = node.target
      when Block
        if next_phi = context.next_phi
          execute_ensures_until(target, node_type)

          next_phi.add @last, node_type
          return false
        end
      when While
        if while_block = context.while_block
          execute_ensures_until(target)
          iyi_back_edge while_block
          return false
        end
      else
        # The only possibility is that we are in a captured block,
        # so this is the same as a return
        codegen_return_node(node, node_type)
        return false
      end

      node.raise "BUG: unknown exit for next"
    end

    def accept_control_expression(node)
      if exp = node.exp
        request_value(exp)
        exp.type? || @program.nil
      else
        @last = llvm_nil
        @program.nil
      end
    end

    def visit(node : Assign)
      return false if node.discarded?

      target, value = node.target, node.value
      codegen_assign(target, value, node)
    end

    def codegen_assign(target : Underscore, value, node)
      accept value
      false
    end

    def codegen_assign(target : Path, value, node)
      const = target.target_const.not_nil!
      # iyi: a constant only a definition-site probe read is left to its
      # first read, if any (`Program#iyi_mark_reached_constants`).
      reached = const.iyi_reached? || !@program.iyi_reached_marked?
      if const.used? && reached && !const.simple? && !const.compile_time_value
        initialize_const(const)
      end
      @last = llvm_nil
      false
    end

    def codegen_assign(target, value, node)
      target_type = target.type?

      # This means it's an instance variable initialize of a generic type,
      # or a class variable initializer
      unless target_type
        if target.is_a?(ClassVar)
          # This is the case of a class var initializer
          initialize_class_var(target)
        end
        return false
      end

      # This is the case of an instance variable initializer
      if target.is_a?(InstanceVar) && !context.type.is_a?(InstanceVarContainer)
        return false
      end

      request_value(value)

      return false if value.no_returns?

      last = @last

      set_current_debug_location node if @debug.line_numbers?
      ptr = case target
            when InstanceVar
              instance_var_ptr context.type, target.name, llvm_self_ptr
            when Global
              node.raise "BUG: there should be no use of global variables other than $~ and $?"
            when ClassVar
              read_class_var_ptr(target)
            when Var
              # Can't assign void
              return false if target.type.void?

              # If assigning to a special variable in a method that yields,
              # assign to that variable too.
              check_assign_to_special_var_in_block(target, value)

              var = context.vars[target.name]?
              if var
                target_type = var.type
                var.pointer
              else
                target.raise "BUG: missing var #{target}"
              end
            else
              node.raise "Unknown assign target in codegen: #{target}"
            end

      @last = last
      llvm_value = last

      # When setting an instance variable of an extern type, if it's a Proc
      # type we need to check that the value is not a closure and just get
      # the function pointer
      if target.is_a?(InstanceVar) && context.type.extern? && target.type.proc?
        llvm_value = check_proc_is_not_closure(llvm_value, target.type)
      end

      if target.is_a?(InstanceVar) && iyi_array_instance?(context.type)
        iyi_array_stores(ptr, element: false) { assign ptr, target_type, value.type, llvm_value }
      else
        assign ptr, target_type, value.type, llvm_value
      end
      iyi_publish_class_var_store(ptr, target_type, node) if target.is_a?(ClassVar)

      false
    end

    # iyi: whether reading a variable as *node_type* widens rather than narrows.
    #
    # `implements?` alone is not the question and answering it that way broke
    # the compiler's own build: a virtual type implements its base, so
    # `Iyi::Def+` held in a slot and read as `Iyi::Def` looked like a widening
    # and is the opposite. What separates the two is *shape* — a union or a
    # virtual type is the wider thing, and widening is reading a concrete slot
    # as one of those.
    private def iyi_widening_read?(node_type, var_type) : Bool
      return false if node_type == var_type
      return false if iyi_many_typed?(var_type)
      return false unless iyi_many_typed?(node_type)

      var_type.implements?(node_type)
    end

    private def iyi_many_typed?(type) : Bool
      type.is_a?(UnionType) || type.is_a?(VirtualType) || type.is_a?(VirtualMetaclassType)
    end

    def check_assign_to_special_var_in_block(target, value)
      if (block_context = context.block_context?) && target.special_var?
        var = block_context.vars[target.name]
        assign var.pointer, var.type, value.type, @last
      end
    end

    def get_global(name, type, real_var, initial_value = nil)
      # iyi: a program under iyi's prelude, on ELF, reaches a thread-local
      # through the thread pointer as it is at the access, never as it was
      # earlier in the function (`iyi_thread_local_address`): a parallel
      # task parks on one worker and resumes on another (SPEC.md III.4.13),
      # and the address of a thread-local is a different address on the
      # thread it resumed on. Read straight off the global, as it was while
      # a fiber never moved, LLVM takes that address as fixed for the life
      # of a function: on aarch64 it computed `tpidr_el0` plus the offset
      # once at the top of a loop and loaded through it after every call in
      # it, and on x86_64 a thread-local whose address is passed on had
      # `%fs:0` read once and kept in a callee-saved register across the
      # call (llc 21, both seen in its output). A task that moved would
      # have allocated from the cache of the thread it left.
      #
      # Mach-O and COFF keep the NoInline accessor below, which hands back
      # the address on every call and is the guard Crystal's own moving
      # fibers rely on: there is no local-exec on either, a thread-local's
      # address comes from `_tlv_bootstrap` or `_tls_index` and the TEB's
      # array through a call or a load whatever the model, and one accessor
      # per read is what keeps that out of the middle of an allocation -
      # measured, the direct form cost darwin's binary trees six times its
      # wall time. LLVM 21 infers `memory(argmem: write)` for the accessor
      # and still calls it at every read: release cross-builds for
      # aarch64-apple-darwin and x86_64-windows-msvc call it in each turn
      # of a loop whose only other call is the back-edge check's, and again
      # after a channel receive (llvm-objdump). bench/parallel_migrate.iyi's
      # `loops` step, run on both, is what fails if a later LLVM shares it.
      # A `--crystal` program keeps it everywhere.
      if real_var.thread_local?
        if @program.iyi_prelude? && @program.has_flag?("linux")
          iyi_thread_local_address(get_global_var(name, type, real_var, initial_value))
        else
          get_thread_local(name, type, real_var)
        end
      else
        get_global_var(name, type, real_var, initial_value)
      end
    end

    # The address of thread-local *global* on the thread executing this
    # access: the thread pointer read here, every time, plus the variable's
    # offset from it, which is the same on every thread and may be computed
    # once and hoisted anywhere.
    #
    # The offset is a link-time constant (local-exec: an executable, never a
    # shared object) that IR has no spelling for, so it comes out of a pure
    # asm the linker fills in - `$sym@TPOFF`, or `:tprel_g1:`/`:tprel_g0_nc:`
    # on aarch64 - marked `memory(none)` so LLVM may share and hoist it as
    # it would a constant. The thread pointer is what must not be shared,
    # across a call or across a loop's back-edge, where the check put in
    # after optimisation (`PreemptChecks`) may hand the task to another
    # worker: on x86_64 a volatile load of `%fs:0`, which no pass removes,
    # merges or moves, and which instruction selection still folds into an
    # `%fs:`-relative load of the variable; on aarch64 `iyi_tpidr_el0`.
    private def iyi_thread_local_address(global : LLVM::Value) : LLVM::Value
      ctx = llvm_context
      int64 = ctx.int64
      aarch64 = @program.has_flag?("aarch64")
      text = aarch64 ? "movz $0, #:tprel_g1:${1:c}\n\tmovk $0, #:tprel_g0_nc:${1:c}" : "movq $$${1:P}@TPOFF, $0"
      asm_type = LLVM::Type.function([global.type], int64)
      assembly = LLVM::Function.from_value(asm_type.inline_asm(text, "=r,s", false, false, false, LLVM::InlineAsmDialect::ATT))
      offset = call LLVMTypedFunction.new(asm_type, assembly), [global]
      {"memory", "nounwind", "willreturn"}.each do |attribute|
        kind = LibLLVM.get_enum_attribute_kind_for_name(attribute, attribute.bytesize)
        LibLLVM.add_call_site_attribute(offset, LLVM::AttributeIndex::FunctionIndex, LibLLVM.create_enum_attribute(ctx, kind, 0_u64))
      end
      if aarch64
        pointer = iyi_tpidr_el0
      else
        pointer = builder.load(int64, ctx.pointer(257).null)
        pointer.volatile = true
      end
      builder.int2ptr(builder.add(pointer, offset), ctx.pointer)
    end

    # aarch64's thread pointer as it is here: a volatile `mrs` of
    # `tpidr_el0` that reads and writes memory nothing else can name
    # (`memory(inaccessiblemem: readwrite)`), so no two of them are merged
    # and none moves out of a loop, while the loads and stores around it are
    # still optimised as if it were not there. `PreemptChecks` reads the
    # thread pointer the same way.
    #
    # `llvm.read_register` was the read until this one. It is modelled as
    # only reading memory, so it was read again after a call, but LLVM 21
    # hoisted it out of a loop that stores nothing: a release build of a
    # parallel task's loop that reads `IyiThread.current_line` beside a
    # xorshift walk loaded the line once before the loop
    # (`ldr x22, [x9, x8]`), and the back-edge check in it could resume the
    # task on another worker, which went on summing the line of the thread
    # it left. The same `mrs` marked `memory(none)`, as a pure asm, was
    # hoisted too, out of that loop and past calls (opt -O3, LLVM 21).
    private def iyi_tpidr_el0 : LLVM::Value
      ctx = llvm_context
      read_type = LLVM::Type.function([] of LLVM::Type, ctx.int64)
      assembly = LLVM::Function.from_value(read_type.inline_asm("mrs $0, tpidr_el0", "=r", true, false, false, LLVM::InlineAsmDialect::ATT))
      pointer = call LLVMTypedFunction.new(read_type, assembly), [] of LLVM::Value
      {"memory" => PreemptChecks::INACCESSIBLE_READ_WRITE, "nounwind" => 0_u64, "willreturn" => 0_u64}.each do |attribute, value|
        kind = LibLLVM.get_enum_attribute_kind_for_name(attribute, attribute.bytesize)
        LibLLVM.add_call_site_attribute(pointer, LLVM::AttributeIndex::FunctionIndex, LibLLVM.create_enum_attribute(ctx, kind, value))
      end
      pointer
    end

    def get_global_var(name, type, real_var, initial_value = nil)
      ptr = @llvm_mod.globals[name]?
      unless ptr
        llvm_type = llvm_type(type)

        thread_local = real_var.thread_local?

        # Declare global in this module as external
        ptr = @llvm_mod.globals.add(llvm_type, name)
        declare_thread_local(ptr) if thread_local

        if @llvm_mod == @main_mod
          ptr.initializer = initial_value || llvm_type.null
        else
          ptr.linkage = LLVM::Linkage::External

          # Define it in main if it's not already defined
          main_ptr = @main_mod.globals[name]?
          unless main_ptr
            main_llvm_type = @main_llvm_typer.llvm_type(type)
            main_ptr = @main_mod.globals.add(main_llvm_type, name)
            main_ptr.initializer = initial_value || main_llvm_type.null
            declare_thread_local(main_ptr) if thread_local
          end
        end
      end

      ptr
    end

    def get_thread_local(name, type, real_var)
      thread_local_fun = check_main_fun("*#{name}", declare_thread_local_fun(name, type, real_var))
      pointer_type = llvm_type(type).pointer
      indirection_ptr = alloca pointer_type
      call thread_local_fun, indirection_ptr
      load pointer_type, indirection_ptr
    end

    # The main-module function a thread-local global is reached through.
    #
    # If it's thread local, we use a NoInline function to access it
    # because of http://lists.llvm.org/pipermail/llvm-dev/2016-February/094736.html
    #
    # So, we basically make a function like this (assuming the global is a i32):
    #
    # define void @"*$foo"(i32**) noinline {
    #   store i32* @"$foo", i32** %0
    #   ret void
    # }
    #
    # And then in the caller we alloca an i32*, pass it, and then load the pointer,
    # which is the same as the global, but through a non-inlined function.
    #
    # Making a function that just returns the pointer doesn't work: LLVM inlines it.
    #
    # iyi: separated from the call above so that a consumer can *define* it
    # without making one (SPEC.md IV.2). A unit that reads a thread-local class
    # variable calls this function, and the function lives in the main module —
    # which does not travel. `Regex::PCRE2::@@current_jit_stack` is the case:
    # the accessor around it was copied into the unit, the global was defined by
    # `ClassVars`, and the link still ended on
    # `undefined symbol: *Regex::PCRE2::current_jit_stack`.
    def declare_thread_local_fun(name, type, real_var) : LLVMTypedFunction
      fun_name = "*#{name}"
      thread_local_fun = typed_fun?(@main_mod, fun_name)
      unless thread_local_fun
        thread_local_fun = in_main do
          define_main_function(fun_name, [llvm_type(type).pointer.pointer], llvm_context.void) do |func|
            set_internal_fun_debug_location(func, fun_name, real_var.location)
            builder.store get_global_var(name, type, real_var), func.params[0]
            builder.ret
          end
        end
        thread_local_fun.func.add_attribute LLVM::Attribute::NoInline
      end
      thread_local_fun
    end

    def visit(node : TypeDeclaration)
      return false if node.discarded?

      var = node.var
      case var
      when Var
        declare_var var

        if value = node.value
          codegen_assign(var, value, node)
          return false
        end
      when Global
        node.raise "BUG: there should be no use of global variables other than $~ and $?"
      when ClassVar
        # This is the case of a class var initializer
        initialize_class_var(var)
      end

      @last = llvm_nil

      false
    end

    def visit(node : UninitializedVar)
      var = node.var

      case var
      when Var
        llvm_var = declare_var var
        if node.type.nil_type? || !@needs_value
          @last = llvm_nil
        else
          @last = to_lhs(llvm_var.pointer, node.type)
        end
      else
        @last = llvm_nil
      end

      false
    end

    def visit(node : Var)
      # It can happen that a variable ends up with no type, as in:
      #
      #     i = 0
      #     i.is_a?(Int32) ? 1 : i # here
      #
      # In that case we treat it as NoReturn.
      return unreachable unless node.type?

      var = context.vars[node.name]?
      if var
        return unreachable if var.type.no_return?

        # Special variables always have an extra pointer
        already_loaded = (node.special_var? ? false : var.already_loaded)

        # iyi: the slot can be *narrower* than the read, which is a shape only a
        # boundary makes. A call to a method read from a `.iyimod` is keyed on
        # the parameter as declared and the argument widened to it, so an `IO`
        # parameter is read as `IO+`; inside a dispatch arm the same variable's
        # slot holds the arm's concrete type. Widening is `upcast` — `downcast`
        # is for the other direction and says
        # `BUG: trying to downcast IO+ <- IO::Memory` when handed this one.
        #
        # The same correction the call arguments already carry, one level in.
        # Nothing that links today changes: `downcast` *aborts* on a widening,
        # so every build this branch is reached by is one that did not compile.
        @last =
          if iyi_widening_read?(node.type, var.type)
            value = already_loaded ? var.pointer : to_lhs(var.pointer, var.type)
            upcast value, node.type, var.type
          else
            downcast var.pointer, node.type, var.type, already_loaded, extern: false
          end
      elsif node.name == "self"
        if node.type.metaclass?
          @last = type_id(node.type)
        else
          @last = downcast llvm_self_ptr, node.type, context.type, true
        end
      else
        node.raise "BUG: missing context var: #{node.name}"
      end
      false
    end

    def visit(node : Global)
      node.raise "BUG: there should be no use of global variables other than $~ and $?"
    end

    def visit(node : ClassVar)
      @last = read_class_var(node)
      false
    end

    def visit(node : InstanceVar)
      read_instance_var node.type, context.type, node.name, llvm_self_ptr
    end

    def end_visit(node : ReadInstanceVar)
      obj_type = node.obj.type
      if obj_type.is_a?(UnionType)
        union_ptr = @last
        union_type_id = type_id(union_ptr, obj_type)

        Phi.open(self, node, @needs_value) do |phi|
          obj_type.union_types.each do |union_type|
            id_matches = match_type_id(node.type, union_type, union_type_id)

            current_match_label, next_match_label = new_blocks "current_match", "next_match"
            cond id_matches, current_match_label, next_match_label
            position_at_end current_match_label

            value_ptr = downcast union_ptr, union_type, obj_type, true
            ivar_type = union_type.lookup_instance_var(node.name).type
            read_instance_var ivar_type, union_type, node.name, value_ptr

            phi.add @last, ivar_type

            position_at_end next_match_label
          end
          unreachable
        end
      else
        read_instance_var node.type, node.obj.type, node.name, @last
      end
    end

    def read_instance_var(node_type, type, name, value)
      type = type.remove_typedef
      ivar = type.lookup_instance_var(name)
      ivar_ptr = instance_var_ptr type, name, value
      @last = downcast ivar_ptr, node_type, ivar.type, false, extern: type.extern?
      iyi_array_load @last, ivar_ptr, element: false if iyi_array_instance?(type)
      if type.extern?
        # When reading the instance variable of a C struct or union
        # we need to convert C functions to Crystal procs. This
        # can happen for example in Struct#to_s, where all fields
        # are inspected.
        @last = check_c_fun node_type, @last
      end
      false
    end

    def visit(node : Cast)
      request_value(node.obj)

      last_value = @last

      obj_type = node.obj.type
      to_type = node.to.type.virtual_type

      if to_type.pointer?
        if obj_type.nil_type?
          @last = llvm_type(to_type).null
        else
          @last = cast_to last_value, to_type
        end
      elsif obj_type.pointer?
        # Special case: for `ptr.as(Nil)` there's no bitcast involved
        if to_type.nil_type?
          @last = llvm_nil
        else
          @last = cast_to last_value, to_type
        end
      else
        resulting_type = node.type
        if node.upcast?
          @last = upcast last_value, resulting_type, obj_type
        elsif obj_type != resulting_type
          type_id = type_id last_value, obj_type
          cmp = match_type_id obj_type, resulting_type, type_id

          matches_block, doesnt_match_block = new_blocks "matches", "doesnt_match"
          cond cmp, matches_block, doesnt_match_block

          position_at_end doesnt_match_block
          codegen_raise_cast_failed(last_value, type_id, obj_type, to_type, node)

          position_at_end matches_block
          @last = downcast last_value, resulting_type, obj_type, true
        end
      end

      false
    end

    # fallback for stdlib before 1.16.2 when using a 1.16.2 or later compiler
    def type_cast_exception_call(from_type, to_type, node, var_name)
      pieces = [
        StringLiteral.new("Cast from ").at(node),
        Call.new(Var.new(var_name).at(node), "class").at(node),
        StringLiteral.new(" to #{to_type} failed").at(node),
      ] of ASTNode

      if location = node.location
        pieces << StringLiteral.new(", at #{location.expanded_location}:#{location.line_number}").at(node)
      end

      ex = Call.new(Path.global("TypeCastError").at(node), "new", StringInterpolation.new(pieces).at(node)).at(node)
      call = Call.global("raise", ex).at(node)
      call = @program.normalize(call)

      meta_vars = MetaVars.new
      meta_vars[var_name] = MetaVar.new(var_name, type: from_type)
      visitor = MainVisitor.new(@program, meta_vars)
      @program.codegen_visit_main call, visitor: visitor
      call
    end

    def visit(node : NilableCast)
      request_value(node.obj)

      last_value = @last

      obj_type = node.obj.type
      to_type = node.to.type

      resulting_type = node.type

      filtered_type = obj_type.filter_by(to_type)

      unless filtered_type
        @last = upcast llvm_nil, resulting_type, @program.nil
        return false
      end

      non_nilable_type = node.non_nilable_type

      if node.upcast?
        @last = upcast last_value, non_nilable_type, obj_type
        @last = upcast @last, resulting_type, non_nilable_type
      elsif obj_type != non_nilable_type
        type_id = type_id last_value, obj_type
        cmp = match_type_id obj_type, non_nilable_type, type_id

        Phi.open(self, node, @needs_value) do |phi|
          matches_block, doesnt_match_block = new_blocks "matches", "doesnt_match"
          cond cmp, matches_block, doesnt_match_block

          position_at_end doesnt_match_block
          @last = upcast llvm_nil, resulting_type, @program.nil
          phi.add @last, resulting_type

          position_at_end matches_block
          @last = downcast last_value, non_nilable_type, obj_type, true
          @last = upcast @last, resulting_type, non_nilable_type
          phi.add @last, resulting_type, last: true
        end
      else
        @last = upcast last_value, resulting_type, obj_type
      end

      false
    end

    def cant_pass_closure_to_c_exception_call
      @cant_pass_closure_to_c_exception_call ||= begin
        call = Call.global("raise", StringLiteral.new("passing a closure to C is not allowed")).at(UNKNOWN_LOCATION)
        @program.codegen_visit_main call
        call.raise "::raise must be of NoReturn return type!" unless call.type.is_a?(NoReturnType)
        call
      end
    end

    def codegen_raise_cast_failed(value, type_id, obj_type, to_type, node)
      location = node.location
      set_current_debug_location(location) if location && @debug.line_numbers?

      if func = crystal_raise_cast_failed_fun
        iyi_cast_sources << obj_type
        loc_str = if location
                    if @program.iyi_abi?
                      "#{location.expanded_location}:#{location.line_number}"
                    else
                      location.expanded_location.to_s
                    end
                  end
        call_args = [
          cast_to_void_pointer(type_id_to_class_name(type_id)),
          cast_to_void_pointer(build_string_constant(to_type.to_s)),
          loc_str ? cast_to_void_pointer(build_string_constant(loc_str)) : llvm_context.void_pointer.null,
        ] of LLVM::Value

        if (rescue_block = @rescue_block)
          invoke_out_block = new_block "invoke_out"
          invoke func, call_args, invoke_out_block, rescue_block
          position_at_end invoke_out_block
        else
          call func, call_args
        end

        unreachable
      else
        # fallback for stdlib before 1.16.2 when using a 1.16.2 or later compiler
        temp_var_name = @program.new_temp_var_name
        context.vars[temp_var_name] = LLVMVar.new(value, obj_type, already_loaded: true)
        accept type_cast_exception_call(obj_type, to_type, node, temp_var_name)
        context.vars.delete temp_var_name
      end
    end

    def iyi_define_type_id_to_class_name_map : LLVM::Value
      map_name = type_id_to_class_name_map_name

      global = @main_mod.globals[map_name]?
      unless global
        size = @program.llvm_id.@ids.size
        global = @main_mod.globals.add(@main_llvm_typer.llvm_type(@program.string).array(size), map_name)
        global.linkage = LLVM::Linkage::Internal if iyi_internalise?
        global.global_constant = true
        @iyi_class_name_count = size
      end
      global
    end

    # The static types of the values the checked casts take apart (see
    # iyi_fill_type_id_to_class_name_map).
    private def iyi_cast_sources : Array(Type)
      @iyi_cast_sources ||= [] of Type
    end

    # The unions `type_id` has answered for a nilable value: such an id may
    # reach a cast through a wider union too.
    private def iyi_nilable_unions : Set(Type)
      @iyi_nilable_unions ||= Set(Type).new
    end

    # The class-name table's rows, once every cast is generated: a type a cast's
    # value may be has its name, and every other row the one fallback, so a
    # program carries no class name a failed cast cannot print. An artifact's
    # object code casts where this build cannot see, so its table is whole.
    private def iyi_fill_type_id_to_class_name_map : Nil
      count = @iyi_class_name_count
      return unless count

      wanted = @program.iyi_artifact_objects.empty? ? Set(Int32).new : nil
      iyi_cast_sources.each do |source|
        break unless wanted
        wanted = nil unless iyi_mark_cast_ids(source, wanted)
      end

      fallback = build_string_constant("(unnamed type)", llvm_mod: @main_mod, llvm_typer: @main_llvm_typer)
      id_map = Array(LLVM::Value).new(size: count, value: fallback)
      @program.llvm_id.@ids.each do |type, (_, type_id)|
        next if type_id >= count || (wanted && !wanted.includes?(type_id) && !iyi_nilable_unions.includes?(type))
        id_map[type_id] = build_string_constant(type.to_s, llvm_mod: @main_mod, llvm_typer: @main_llvm_typer)
      end

      @main_mod.globals[type_id_to_class_name_map_name].initializer =
        @main_llvm_typer.llvm_type(@program.string).const_array(id_map)
    end

    # Adds the ids a value of static type *type* may carry, the ones
    # match_any_type_id takes, to *wanted*; false when it may carry any, as a
    # value of Object, Value or Class may.
    private def iyi_mark_cast_ids(type : Type, wanted : Set(Int32)) : Bool
      type = type.remove_indirection
      case type
      when TypeDefType
        iyi_mark_cast_ids(type.typedef, wanted)
      when UnionType
        type.union_types.all? { |member| iyi_mark_cast_ids(member, wanted) }
      when VirtualMetaclassType
        type.each_concrete_type do |sub|
          if min_max = @program.llvm_id.min_max_type_id(sub)
            wanted << min_max[1]
          end
        end
        true
      else
        base = type.is_a?(VirtualType) ? type.base_type : type
        return false if base.to_s.in?("Object", "Value", "Class")

        if min_max = @program.llvm_id.min_max_type_id(base)
          min_max[0].upto(min_max[1]) { |id| wanted << id }
        end
        true
      end
    end

    def type_id_to_class_name(type_id)
      map_name = type_id_to_class_name_map_name

      global = iyi_define_type_id_to_class_name_map
      if @llvm_mod != @main_mod
        global = @llvm_mod.globals[map_name]?
        unless global
          global = @llvm_mod.globals.add(@llvm_typer.llvm_type(@program.string).array(@program.llvm_id.@ids.size), map_name)
          global.linkage = LLVM::Linkage::External
          global.global_constant = true
        end
      end

      str_ptr = gep llvm_type(@program.string).array(@program.llvm_id.@ids.size), global, 0, type_id
      load llvm_type(@program.string), str_ptr
    end

    def visit(node : IsA)
      codegen_type_filter node, &.filter_by(node.const.type)
    end

    def visit(node : RespondsTo)
      codegen_type_filter node, &.filter_by_responds_to(node.name)
    end

    def codegen_type_filter(node, &)
      accept node.obj

      if @needs_value
        obj_type = node.obj.type

        type_id = type_id @last, obj_type
        filtered_type = yield(obj_type).not_nil!

        @last = match_type_id obj_type, filtered_type, type_id
      end

      false
    end

    def declare_var(var)
      context.vars[var.name] ||= begin
        pointer = var.no_returns? ? llvm_nil : alloca(llvm_type(var.type), var.name)
        debug_variable_created =
          if context.fun.naked?
            # Naked functions must not have debug info associated with them
            false
          else
            declare_variable(var.name, var.type, pointer, var.location)
          end
        LLVMVar.new(pointer, var.type, debug_variable_created: debug_variable_created)
      end
    end

    def declare_lib_var(name, type, thread_local)
      var = @llvm_mod.globals[name]?
      unless var
        var = llvm_mod.globals.add(llvm_c_return_type(type), name)
        var.linkage = LLVM::Linkage::External
        # `dllimport` says the symbol lives in another image, and two of
        # the prelude's `lib` globals do not: codegen defines the layout
        # table and the marking byte in this program's own main module
        # (gc_layouts.cr, which sets their storage class back to Default).
        # Declaring them as imports made every Windows link print an
        # LNK4217 or LNK4286 for each module that read one.
        if @program.has_flag?("win32") && !@program.has_flag?("static") &&
           name != MARKING_NAME && name != GC_LAYOUTS_NAME
          var.dll_storage_class = LLVM::DLLStorageClass::DLLImport
        end
        var.thread_local = thread_local
      end
      var
    end

    def visit(node : Def)
      node.hook_expansions.try &.each do |hook|
        accept hook
      end

      @last = llvm_nil
      false
    end

    def visit(node : Macro)
      @last = llvm_nil
      false
    end

    def visit(node : Path)
      if const = node.target_const
        read_const(const, node)
      elsif replacement = node.syntax_replacement
        accept replacement
      else
        node_type = node.type
        set_current_debug_location(node) if @debug.line_numbers?
        # Special case: if the type is a type tuple we need to create a tuple for it
        if node_type.is_a?(TupleInstanceType)
          @last = allocate_tuple(node_type) do |tuple_type, i|
            {tuple_type, type_id(tuple_type)}
          end
        else
          @last = type_id(node.type)
        end
      end
      false
    end

    def visit(node : Generic)
      set_current_debug_location(node) if @debug.line_numbers?
      @last = type_id(node.type)
      false
    end

    def visit(node : Yield)
      if node.expanded
        raise "BUG: #{node} at #{node.location} should have been expanded"
      end

      block_context = context.block_context.not_nil!
      block = context.block
      splat_index = block.splat_index

      closured_vars = closured_vars(block.vars, block)

      malloc_closure closured_vars, block_context, block_context.closure_parent_context

      old_scope = block_context.vars["%scope"]?

      if node_scope = node.scope
        request_value(node_scope)
        block_context.vars["%scope"] = LLVMVar.new(@last, node_scope.type)
      end

      # First accept all yield expressions and assign them to block vars
      unless node.exps.empty?
        exp_values = Array({LLVM::Value, Type}).new(node.exps.size)

        # We first accept the expressions and store the values, without
        # assigning them to the block vars yet because we might have
        # a nested yield that would override a block argument's value
        node.exps.each_with_index do |exp, i|
          request_value(exp)

          if exp.is_a?(Splat)
            tuple_type = exp.type.as(TupleInstanceType)
            tuple_type.tuple_types.each_with_index do |subtype, j|
              exp_values << {codegen_tuple_indexer(tuple_type, @last, j), subtype}
            end
          else
            exp_values << {@last, exp.type}
          end
        end

        # Now assign exp values to block arguments
        if splat_index
          exp_index = 0
          block.args.each_with_index do |arg, i|
            if arg.name != "_"
              block_var = block_context.vars[arg.name]
              if i == splat_index
                exp_value = allocate_tuple(arg.type.as(TupleInstanceType)) do
                  exp_value2, exp_type = exp_values[exp_index]
                  exp_index += 1
                  {exp_type, exp_value2}
                end
                exp_type = arg.type
              else
                exp_value, exp_type = exp_values[exp_index]
                exp_index += 1
              end
              assign block_var.pointer, block_var.type, exp_type, exp_value
            else
              exp_index += (i == splat_index ? arg.type.as(TupleInstanceType).size : 1)
            end
          end
        else
          # Check if tuple unpacking is needed
          if exp_values.size == 1 &&
             (exp_type = exp_values.first[1]).is_a?(TupleInstanceType) &&
             block.args.size > 1
            exp_value = exp_values.first[0]
            exp_type.tuple_types.each_with_index do |tuple_type, i|
              arg = block.args[i]?
              if arg && arg.name != "_"
                t_type = tuple_type
                t_value = codegen_tuple_indexer(exp_type, exp_value, i)
                block_var = block_context.vars[arg.name]
                assign block_var.pointer, block_var.type, t_type, t_value
              end
            end
          else
            exp_values.each_with_index do |(exp_value, exp_type), i|
              if (arg = block.args[i]?) && arg.name != "_"
                block_var = block_context.vars[arg.name]
                assign block_var.pointer, block_var.type, exp_type, exp_value
              end
            end
          end
        end
      end

      Phi.open(self, block, @needs_value) do |phi|
        with_cloned_context(block_context) do |old|
          # Reset vars that are declared inside the block and are nilable
          reset_nilable_vars block

          context.break_phi = old.return_phi
          context.next_phi = phi
          context.closure_parent_context = block_context.closure_parent_context

          set_ensure_exception_handler(block)

          request_value(@needs_value) do
            accept block.body
          end
        end

        phi.add @last, block.body.type?, last: true
      end

      if old_scope
        block_context.vars["%scope"] = old_scope
      end

      false
    end

    def visit(node : Unreachable)
      builder.unreachable
      false
    end

    def check_proc_is_not_closure(value, type)
      check_fun_name = "~check_proc_is_not_closure"
      func = typed_fun?(@main_mod, check_fun_name) || create_check_proc_is_not_closure_fun(check_fun_name)
      func = check_main_fun check_fun_name, func
      value = call func, [value] of LLVM::Value
      pointer_cast value, llvm_proc_type(type).pointer
    end

    def create_check_proc_is_not_closure_fun(fun_name)
      in_main do
        define_main_function(fun_name, [llvm_typer.proc_type], llvm_context.void_pointer) do |func|
          set_internal_fun_debug_location(func, fun_name)

          param = func.params.first

          fun_ptr = extract_value param, 0
          ctx_ptr = extract_value param, 1

          ctx_is_null_block = new_block "ctx_is_null"
          ctx_is_not_null_block = new_block "ctx_is_not_null"

          ctx_is_null = equal? ctx_ptr, llvm_context.void_pointer.null
          cond ctx_is_null, ctx_is_null_block, ctx_is_not_null_block

          position_at_end ctx_is_null_block
          ret fun_ptr

          position_at_end ctx_is_not_null_block
          if @program.iyi_abi? && (target_fun = crystal_raise_closure_to_c_fun)
            if (rescue_block = @rescue_block)
              invoke_out_block = new_block "invoke_out"
              invoke target_fun, ([] of LLVM::Value), invoke_out_block, rescue_block
              position_at_end invoke_out_block
            else
              call target_fun
            end
            unreachable
          else
            accept cant_pass_closure_to_c_exception_call
          end
        end
      end
    end

    def make_fun(type, fun_ptr, ctx_ptr)
      struct_type = llvm_type(type)
      closure_ptr = alloca struct_type
      store fun_ptr, aggregate_index(struct_type, closure_ptr, 0)
      store ctx_ptr, aggregate_index(struct_type, closure_ptr, 1)
      load(struct_type, closure_ptr)
    end

    def make_nilable_fun(type)
      null = llvm_context.void_pointer.null
      make_fun type, null, null
    end

    def in_main(&)
      old_builder = self.builder
      old_position = old_builder.insert_block
      old_llvm_mod = @llvm_mod
      old_llvm_context = @llvm_context
      old_llvm_typer = @llvm_typer
      old_fun = context.fun
      old_fun_type = context.fun_type
      old_ensure_exception_handlers = @ensure_exception_handlers
      old_rescue_block = @rescue_block
      old_catch_pad = @catch_pad
      old_entry_block = @entry_block
      old_alloca_block = @alloca_block
      old_needs_value = @needs_value
      old_debug_location = @current_debug_location

      @llvm_mod = @main_mod
      @llvm_context = @main_llvm_context
      @llvm_typer = @main_llvm_typer
      @builder = @main_builder

      @ensure_exception_handlers = nil
      @rescue_block = nil
      @catch_pad = nil

      # iyi: code emitted into `_main` is not part of any module's artifact,
      # so its callees route to their own units (SPEC.md IV.1g). Leaving a
      # closure host open across this switch copied a callee into a module's
      # unit with internal linkage while the caller stayed in `_main`: a
      # regex literal in a module put `~$Regex:<hash>:const_init` in `_main`
      # and `*Regex::new<String, Regex::Options>:Regex` inside the module,
      # and the link ended on an undefined symbol.
      old_iyi_closure_host = @iyi_closure_host
      @iyi_closure_host = nil
      old_iyi_preempt = context.iyi_preempt?

      clear_current_debug_location if @debug.line_numbers?

      block_value = yield

      @builder = old_builder
      position_at_end old_position

      @llvm_mod = old_llvm_mod
      @llvm_context = old_llvm_context
      @llvm_typer = old_llvm_typer
      @ensure_exception_handlers = old_ensure_exception_handlers
      @rescue_block = old_rescue_block
      @catch_pad = old_catch_pad
      @entry_block = old_entry_block
      @alloca_block = old_alloca_block
      @needs_value = old_needs_value
      @iyi_closure_host = old_iyi_closure_host
      context.fun = old_fun
      context.fun_type = old_fun_type
      context.iyi_preempt = old_iyi_preempt
      set_current_debug_location old_debug_location if @debug.line_numbers?

      block_value
    end

    def define_main_function(name, arg_types : Array(LLVM::Type), return_type : LLVM::Type, needs_alloca : Bool = false, &)
      define_main_function(name, LLVM::Type.function(arg_types, return_type), needs_alloca) { |func| yield func }
    end

    def define_main_function(name, type : LLVM::Type, needs_alloca : Bool = false, &)
      if @llvm_mod != @main_mod
        raise "wrong usage of define_main_function: you must put it inside an `in_main` block"
      end

      func = add_typed_fun(@main_mod, name, type)
      context.fun = func.func
      context.fun_type = type
      context.fun.linkage = LLVM::Linkage::Internal if iyi_internalise?
      # A chaos build's top-level code checks (`initialize`); what is
      # defined here is the compiler's own - an initializer, a `~match` -
      # which may run inside the runtime, and never checks there.
      context.iyi_preempt = false if iyi_chaos?
      if needs_alloca
        new_entry_block
        yield func.func
        br_from_alloca_to_entry
      else
        block = func.func.basic_blocks.append "entry"
        position_at_end block
        yield func.func
      end
      func
    end

    # used for generated internal functions like `~metaclass` and `~match`
    def set_internal_fun_debug_location(func, name, location = nil)
      return if @debug.none?
      location ||= UNKNOWN_LOCATION
      emit_fun_debug_metadata(func, name, location)
      set_current_debug_location(location) if @debug.line_numbers?
    end

    private UNKNOWN_LOCATION = Location.new("??", 0, 0)

    def llvm_self(type = context.type)
      self_var = context.vars["self"]?
      if self_var
        downcast self_var.pointer, type, self_var.type, true
      else
        type_id(type.not_nil!)
      end
    end

    def llvm_self_ptr
      type = context.type
      if type.is_a?(VirtualType)
        if type.struct?
          # A virtual struct doesn't need a cast to a more generic pointer
          # (it's the union already)
          llvm_self
        else
          cast_to llvm_self, type.base_type
        end
      else
        llvm_self
      end
    end

    def new_entry_block
      @alloca_block, @entry_block = new_entry_block_chain "alloca", "entry"
    end

    def new_entry_block_chain(*names)
      blocks = new_blocks *names
      position_at_end blocks.last
      blocks
    end

    def br_from_alloca_to_entry
      # If there are no instructions in the alloca we can delete
      # it and just keep the entry block (less noise).
      if alloca_block.instructions.empty?
        alloca_block.delete
      else
        br_block_chain alloca_block, entry_block
      end
    end

    def br_block_chain(*blocks)
      old_block = insert_block

      0.upto(blocks.size - 2) do |i|
        position_at_end blocks[i]
        clear_current_debug_location if @debug.line_numbers?
        br blocks[i + 1]
      end

      position_at_end old_block
    end

    def new_block(name = "")
      context.fun.basic_blocks.append name
    end

    def new_blocks(*names)
      names.map { |name| new_block name }
    end

    def alloca_vars(vars, obj = nil, args = nil, parent_context = nil, reset_nilable_vars = true)
      self_closured = obj.is_a?(Def) && obj.self_closured?
      closured_vars = closured_vars(vars, obj)
      alloca_non_closured_vars(vars, obj, args, reset_nilable_vars)
      malloc_closure closured_vars, context, parent_context, self_closured
    end

    def alloca_non_closured_vars(vars, obj = nil, args = nil, reset_nilable_vars = true)
      return unless vars

      in_alloca_block do
        # Allocate all variables which are not closured and don't belong to an outer closure
        vars.each do |name, var|
          next if name == "self" || context.vars[name]?

          var_type = var.type? || @program.nil

          if var_type.void?
            context.vars[name] = LLVMVar.new(llvm_nil, @program.void)
          elsif var_type.no_return?
            # No alloca for NoReturn
          elsif var.closure_in?(obj)
            # We deal with closured vars later
          elsif !obj || var.belongs_to?(obj)
            # We deal with arguments later
            is_arg = args.try &.any? { |arg| arg.name == var.name }
            next if is_arg

            ptr = alloca llvm_type(var_type), name

            location = var.location
            if location.nil? && obj.is_a?(ASTNode)
              location = obj.location
            end

            debug_variable_created =
              if location && !context.fun.naked?
                declare_variable name, var_type, ptr, location, alloca_block
              else
                false
              end
            context.vars[name] = LLVMVar.new(ptr, var_type, debug_variable_created: debug_variable_created)

            # Assign default nil for variables that are bound to the nil variable
            if reset_nilable_vars && bound_to_mod_nil?(var)
              assign ptr, var_type, @program.nil, llvm_nil
            end
          else
            # The variable belong to an outer closure
          end
        end
      end
    end

    def closured_vars(vars, obj = nil)
      return unless vars

      closure_vars = nil

      vars.each_value do |var|
        # It might be the case that a closured variable ends up without
        # a type, as in #2196, because a branch can't be typed and is
        # finally removed before codegen. In that case we just assume
        # Nil as a type.
        if var.closure_in?(obj) && var.type?
          closure_vars ||= [] of MetaVar
          closure_vars << var
        end
      end

      closure_vars
    end

    def malloc_closure(closure_vars, current_context, parent_context = nil, self_closured = false)
      parent_closure_type = parent_context.try &.closure_type

      if closure_vars || self_closured
        closure_vars ||= [] of MetaVar

        closure_type, closure_has_inner_pointers =
          @llvm_typer.closure_context_type(closure_vars, parent_closure_type, (self_closured ? current_context.type : nil))
        closure_ptr = closure_has_inner_pointers ? malloc(closure_type) : malloc_atomic(closure_type)

        closure_vars.each_with_index do |var, i|
          slot = gep(closure_type, closure_ptr, 0, i, var.name)
          if var.iyi_boxed?
            # heap22 C1: a struct a crossing block captures lives in a cell
            # of its own, which the block's context points at too
            # (`MetaVar#iyi_boxed?`).
            cell_type = llvm_type(var.type)
            cell = var.type.has_inner_pointers? ? malloc(cell_type) : malloc_atomic(cell_type)
            iyi_with_write_barrier(slot, @program.pointer_of(var.type)) do
              store cell, slot
            end
            slot = cell
          end
          current_context.vars[var.name] = LLVMVar.new(slot, var.type)
        end
        closure_skip_parent = false

        if parent_closure_type
          # iyi: a heap pointer into a fresh heap object, under the write
          # barrier like any other (the closure is a `Pointer`-shaped
          # value to the marker: conservative, and bracketed by type).
          slot = gep(closure_type, closure_ptr, 0, closure_vars.size, "parent")
          iyi_with_write_barrier(slot, @program.pointer_of(@program.void)) do
            store parent_context.not_nil!.closure_ptr.not_nil!, slot
          end
        end

        if self_closured
          offset = parent_closure_type ? 1 : 0
          slot = gep(closure_type, closure_ptr, 0, closure_vars.size + offset, "self")
          iyi_with_write_barrier(slot, current_context.type) do
            store_value llvm_self, current_context.type, slot, fresh: true
          end

          current_context.closure_self = current_context.type
        end
      elsif parent_context && parent_context.closure_type
        closure_vars = parent_context.closure_vars
        closure_type = parent_context.closure_type
        closure_ptr = parent_context.closure_ptr
        closure_skip_parent = true
      else
        closure_skip_parent = false
      end

      current_context.closure_vars = closure_vars
      current_context.closure_type = closure_type
      current_context.closure_ptr = closure_ptr
      current_context.closure_skip_parent = closure_skip_parent
    end

    def undef_vars(vars, obj)
      return unless vars

      vars.each do |name, var|
        # Don't remove special vars because they are local for the entire method
        if var.belongs_to?(obj) && !var.special_var?
          context.vars.delete(name)
        end
      end
    end

    # Sets to nil any variable in node that is nilable.
    def reset_nilable_vars(node)
      vars = node.vars
      return unless vars

      vars.each do |name, var|
        if var.context == node && bound_to_mod_nil?(var)
          context_var = context.vars[name]
          assign context_var.pointer, context_var.type, @program.nil, llvm_nil
        end
      end
    end

    def bound_to_mod_nil?(var)
      var.dependencies.any? &.same?(@program.nil_var)
    end

    def alloca(type, name = "")
      in_alloca_block { builder.alloca type, name }
    end

    def in_alloca_block(&)
      old_block = insert_block
      position_at_end alloca_block
      value = yield
      position_at_end old_block
      value
    end

    def printf(format, args = [] of LLVM::Value)
      call c_printf_fun, [builder.global_string_pointer(format)] + args
    end

    # Emits a debug message that shows the current llvm basic block name,
    # the location within the codegen that was used to emit this log.
    #
    # The message is only generated if `IYI_DEBUG_CODEGEN` is set
    #
    # The block given to this method should yield `printf` arguments to show
    # additional information. The following forms are all valid and helps to
    # allocate the arguments only if the message is to be generated.
    #
    # ```
    # debug_codegen_log
    # debug_codegen_log { }
    # debug_codegen_log { "Lorem" }
    # debug_codegen_log { {"Lorem"} }
    # debug_codegen_log { {"Lorem %d", [an_int_llvm_value] of LLVM::Value} }
    # ```
    #
    def debug_codegen_log(file = __FILE__, line = __LINE__, &)
      return unless @debug_codegen
      printf_args = yield || ""
      printf_args = {printf_args, [] of LLVM::Value} if printf_args.is_a?(String)
      printf_args = {printf_args[0], [] of LLVM::Value} if printf_args.is_a?({String})
      msg, args = printf_args
      printf("<function=#{insert_block.parent.try(&.name) || "???"} block=#{insert_block.name || "???"} source=#{Iyi.relative_filename(file)}:#{line}> #{msg}\n", args)
    end

    # :ditto:
    def debug_codegen_log(file = __FILE__, line = __LINE__)
      debug_codegen_log(file, line) { }
    end

    def unreachable(file = __FILE__, line = __LINE__)
      debug_codegen_log(file, line) { "Reached the unreachable!" }
      builder.unreachable
      false
    end

    def allocate_aggregate(type)
      struct_type = llvm_struct_type(type)
      cleared = false
      if type.passed_by_value?
        type_ptr = alloca struct_type
      else
        pointerful = type.is_a?(InstanceVarContainer) && !type.struct? &&
                     type.all_instance_vars.each_value.any? &.type.has_inner_pointers?
        if @program.iyi_gc_arena? && (new_fun = iyi_born_shared?(type) ? iyi_new_shared_fun : iyi_new_fun)
          # iyi: under the arena a class instance is `__iyi_new`'s - or,
          # for a type heap22 has born shared, `__iyi_new_shared`'s: the
          # size, the type id, and whether the object carries the id in a
          # word ahead of it or in its arena's table - the class's
          # `:headed` byte, `gc_layouts.cr` - and whether it is atomic. The
          # clearing entry hands the chunk back zeroed, so the memset
          # below would zero it twice; the atomic one clears nothing.
          flags = builder.zext iyi_headed_flag(type), llvm_context.int64
          flags = builder.or flags, int64(2) unless pointerful
          type_ptr = pointer_cast call(new_fun, [struct_type.size, builder.zext(type_id(type), llvm_context.int64), flags]), struct_type.pointer
          cleared = pointerful
        else
          type_ptr = pointerful ? malloc(struct_type) : malloc_atomic(struct_type)
          cleared = false

          # iyi: the object header's `type_id` (GC_DESIGN.md Stage 5),
          # under every allocator that is not the arena: `malloc` is handed
          # a size and nothing else, so the store belongs here, right after
          # the call returns. The high half of the header word at `P-8`, a
          # u32 at `P-4` on the little-endian targets this reaches, per
          # `object_header.cr`; the same id `gc_layouts.cr` keys the
          # embedded table by and the one every dynamic dispatch reads.
          # Each mode's `__crystal_malloc64` leaves a word of its own under
          # the pointer for it. The other layout stores it in front, below.
          if @program.iyi_object_layout?
            id_slot = gep llvm_context.int8, type_ptr, -4, "type_id"
            store type_id(type), id_slot
          end
        end
      end

      pre_initialize_aggregate(type, struct_type, type_ptr, cleared: cleared)
    end

    def pre_initialize_aggregate(type, struct_type, ptr, cleared = false)
      memset ptr, int8(0), size_t(struct_type.size) unless cleared
      run_instance_vars_initializers(type, type, ptr)

      if !type.struct? && !@program.iyi_object_layout?
        type_id_ptr = aggregate_index(struct_type, ptr, 0)
        store type_id(type), type_id_ptr
      end

      @last = ptr
    end

    def allocate_tuple(type, &)
      struct_type = llvm_type(type)
      tuple = alloca struct_type
      type.tuple_types.each_with_index do |tuple_type, i|
        exp_type, value = yield tuple_type, i
        assign aggregate_index(struct_type, tuple, i), tuple_type, exp_type, value
      end
      tuple
    end

    def run_instance_vars_initializers(real_type, type : ClassType | GenericClassInstanceType, type_ptr)
      if superclass = type.superclass
        run_instance_vars_initializers(real_type, superclass, type_ptr)
      end

      run_instance_vars_initializers_non_recursive real_type, type, type_ptr
    end

    def run_instance_vars_initializers(real_type, type : Type, type_ptr)
      # Nothing to do
    end

    def run_instance_vars_initializers_non_recursive(real_type, type, type_ptr)
      initializers = type.instance_vars_initializers
      return unless initializers

      initializers.each do |init|
        ivar = real_type.lookup_instance_var(init.name)

        with_cloned_context do
          # Instance var initializers must run with "self"
          # properly set up to the type being allocated
          context.type = real_type.metaclass
          context.vars = LLVMVars.new
          alloca_vars init.meta_vars

          request_value(init.value)

          ivar_ptr = instance_var_ptr real_type, init.name, type_ptr
          assign ivar_ptr, ivar.type, init.value.type, @last
        end
      end
    end

    def malloc(type)
      generic_malloc(type) { crystal_malloc_fun }
    end

    def malloc_atomic(type)
      generic_malloc(type) { crystal_malloc_atomic_fun }
    end

    def generic_malloc(type, &)
      size = type.size

      if malloc_fun = yield
        pointer = call malloc_fun, size
      else
        pointer = call c_malloc_fun, size_t(size)
      end

      pointer_cast pointer, type.pointer
    end

    def array_malloc(type, count)
      generic_array_malloc(type, count) { crystal_malloc_fun }
    end

    def array_malloc_atomic(type, count)
      generic_array_malloc(type, count) { crystal_malloc_atomic_fun }
    end

    def generic_array_malloc(type, count, &)
      size = builder.mul type.size, count

      if malloc_fun = yield
        pointer = call malloc_fun, size
      else
        pointer = call c_malloc_fun, size_t(size)
      end

      # iyi: under the arena both entries hand the block back zeroed - a
      # chunk off a list is cleared inside the allocator, a chunk carved
      # from a cold run past its first page (`IyiHeap.carve`), and a
      # frontier chunk or a large mapping is the kernel's zero - so a memset
      # here would clear it twice. It was worse than twice: the memset is the
      # prelude's, runtime code with no preemption check, and on a large
      # block it took every page fault of the fresh mapping as well. A
      # `Hash(Int32, Int32)` of 8,388,608 entries growing, three blocks of
      # 256 MB together, held its worker that way (SPEC.md III.4.13 part
      # 9); left alone, the pages fault in the growth's own loops, which
      # check.
      memset pointer, int8(0), size_t(size) unless malloc_fun && @program.iyi_gc_arena?
      pointer_cast pointer, type.pointer
    end

    def crystal_malloc_fun
      @malloc_fun ||= typed_fun?(@main_mod, malloc_name)
      if malloc_fun = @malloc_fun
        check_main_fun malloc_name, malloc_fun
      else
        nil
      end
    end

    def crystal_malloc_atomic_fun
      @malloc_atomic_fun ||= typed_fun?(@main_mod, malloc_atomic_name)
      if malloc_fun = @malloc_atomic_fun
        check_main_fun malloc_atomic_name, malloc_fun
      else
        nil
      end
    end

    # iyi: the arena's class-instance entry (`allocate_aggregate`).
    #
    # Declared here when an allocation reaches for it before the prelude's
    # `fun __iyi_new` has been emitted; that definition then fills in the
    # body (`codegen_fun_signature_external`). Nothing a program writes
    # calls `__iyi_new`, so it is emitted where the top level reaches it,
    # and the well-known functions (`codegen_well_known_functions`: the
    # allocator's, the raise's, the barrier's) are emitted ahead of the top
    # level with everything they call. `IyiIO.new` was emitted before it,
    # and every class whose `new` was emitted that early took the path
    # meant for another allocator: an untyped chunk from `__iyi_malloc64`,
    # and the type id stored in the four bytes in front of it, which under
    # the arena are the last four of the chunk before. Measured on Windows:
    # STDERR's id, 23, landed in STDOUT's write position, and a program that
    # named both streams wrote 23 NUL bytes ahead of its first output to a
    # pipe. Linux's IR for the same program carries the same store.
    def iyi_new_fun
      new_fun = @iyi_new_fun ||= fetch_typed_fun(@main_mod, IYI_NEW_NAME) do
        int64 = @main_llvm_context.int64
        LLVM::Type.function([int64, int64, int64], @main_llvm_context.void_pointer)
      end
      check_main_fun IYI_NEW_NAME, new_fun
    end

    def crystal_realloc_fun
      @realloc_fun ||= typed_fun?(@main_mod, realloc_name)
      if realloc_fun = @realloc_fun
        check_main_fun realloc_name, realloc_fun
      else
        nil
      end
    end

    # iyi: the barrier's two entry points, and the flag they hang on.
    def iyi_write_barrier_begin_fun
      @write_barrier_begin_fun ||= typed_fun?(@main_mod, WRITE_BARRIER_BEGIN_NAME)
      if barrier_fun = @write_barrier_begin_fun
        check_main_fun WRITE_BARRIER_BEGIN_NAME, barrier_fun
      else
        nil
      end
    end

    def iyi_write_barrier_fun
      @write_barrier_fun ||= typed_fun?(@main_mod, WRITE_BARRIER_NAME)
      if barrier_fun = @write_barrier_fun
        check_main_fun WRITE_BARRIER_NAME, barrier_fun
      else
        nil
      end
    end

    def iyi_marking_flag
      declare_lib_var(MARKING_NAME, @program.uint8, false)
    end

    # iyi: whether this program's loops check for preemption at their
    # back-edges (SPEC.md III.4.13, part 9): a program with a worker pool,
    # which is a program whose kept code calls `IyiWorkers.start` - every
    # `spawn(unit: :new)` does, and every `spawn` the compiler found eligible
    # (III.4.15; `Program#iyi_pool_reached?`). The flag is only ever raised
    # on a pool worker, so a program without one would pay for checks that
    # never fire, and carries none. A build writing artifacts carries none
    # either: the object code it writes is linked into programs that may
    # have no pool, and a check calls the pool's slow half by name.
    def iyi_preempt_on? : Bool
      on = @iyi_preempt_on
      return on unless on.nil?
      @iyi_preempt_on = iyi_preempt_wanted?
    end

    private def iyi_preempt_wanted? : Bool
      return false unless @program.iyi_prelude? && @program.iyi_exported_owners.empty?
      return false unless @program.iyi_pool_reached? || iyi_chaos?
      !iyi_preempt_word.nil?
    end

    # iyi: a build for the chaos scheduler (`-Diyi_chaos`, SPEC.md
    # III.4.17), which `iyi test --chaos` makes. Its loops check at their
    # back-edges whether or not a pool is reached, since the scheduler
    # preempts at them on the program's one thread; and the runtime's code
    # is told from the program's whether or not they do, since a chaos
    # point is dropped from the runtime's copy of a library def (`visit(Call)`).
    def iyi_chaos? : Bool
      on = @iyi_chaos
      return on unless on.nil?
      @iyi_chaos = @program.has_flag?("iyi_chaos")
    end

    @iyi_chaos : Bool?

    # iyi: whether *target_def* is `IyiChaos.at_atomic`, the point an
    # `Atomic` verb makes under `-Diyi_chaos` (`visit(Call)`).
    def iyi_chaos_atomic_point?(target_def : Def) : Bool
      return false unless target_def.name == "at_atomic"
      owner = target_def.owner
      owner.metaclass? && owner.instance_type.to_s == "IyiChaos"
    end

    # The worker's preemption word, `IyiWorkers.@@preempt`: a thread-local
    # the pool's monitor sets on a worker that has run one task for a
    # quantum, through the address the worker published.
    private def iyi_preempt_word : MetaTypeVar?
      workers = @program.types["IyiWorkers"]?
      return nil unless workers.is_a?(ClassVarContainer)
      workers.class_vars["@@preempt"]?
    end

    # Whether the loops of *target_def*'s function check: a def of the
    # program's own, of a library module, or of the prelude's library -
    # `Array`, `Hash`, `String` and the rest - in a program with a pool.
    # Not the runtime's (`iyi_runtime_def?`), and not a def the runtime
    # calls: that is compiled a second time for it, unchecked
    # (`target_def_fun`). Not a `fun`, which C may call on any thread. Not
    # a def marked `@[NoPreempt]`.
    def iyi_preemptible?(target_def : Def) : Bool
      return false unless iyi_preempt_on?
      return false if target_def.is_a?(External)
      return false if target_def.annotation(@program.no_preempt_annotation)
      !iyi_runtime_def?(target_def)
    end

    # iyi: the prelude's files that hold the runtime - the scheduler and the
    # pool (`concurrency.iyi`), kernel threads and the collector's stop
    # (`thread.iyi`), and the allocator, the collector, panics and the
    # entry point (`prelude.iyi`), and a unit's own heap - publication,
    # local collection, a partition's death (`heap_partition.iyi`) and its
    # verifier (`heap_verify.iyi`). Their code never checks for preemption
    # and their `Atomic` verbs are no chaos points: a loop of theirs giving
    # the worker up would park a fiber inside the runtime, with a worker's
    # structures half changed or a reference to one worker's state held
    # across a move to another, and a switch inside a publication walk or a
    # local collection would run another fiber of the unit in the middle of
    # it. The prelude's other files are a library, and check as a program's
    # own code does.
    IYI_RUNTIME_FILES = {"prelude.iyi", "concurrency.iyi", "thread.iyi", "chaos.iyi", "heap_partition.iyi", "heap_verify.iyi"}

    @iyi_runtime_files = {} of String => Bool

    # Whether *target_def* is written in one of `IYI_RUNTIME_FILES`, in the
    # prelude's directory itself.
    def iyi_runtime_def?(target_def : Def) : Bool
      return false unless dir = @program.iyi_prelude_dir
      filename = target_def.location.try(&.expanded_location).try(&.read_from.as?(String))
      return false unless filename
      @iyi_runtime_files.put_if_absent(filename) do
        path = ::Path[filename].to_posix.to_s
        prefix = "#{::Path[dir].to_posix}/"
        path.starts_with?(prefix) && IYI_RUNTIME_FILES.includes?(path[prefix.size..])
      end
    end

    # iyi: whether a call from here to *target_def* goes to the copy of it
    # compiled for the runtime: the caller is the runtime's code, or such a
    # copy, and the callee is a library def, which checks where it is
    # compiled for a program's own code. So nothing the runtime runs checks,
    # whatever it calls - the push that grows the poller's list of closed
    # fds, the `raise` of a failed `clone` - and the runtime needs no rule
    # about which of its calls are safe places to give a worker up. A def
    # read from a `.iyimod` has one body, compiled where no pool was
    # (`iyi_preempt_on?`), and so no checks either.
    def iyi_runtime_copy?(target_def : Def) : Bool
      context.iyi_runtime? && !target_def.is_a?(External) && !target_def.iyi_from_artifact? &&
        !iyi_runtime_def?(target_def)
    end

    # iyi: a loop's back-edge (SPEC.md III.4.13, part 9). Where the
    # function checks, the branch carries a loop property, `iyi.preempt`,
    # in the loop's `!llvm.loop` metadata - one loop ID per `while`, on its
    # every back-edge, as LLVM wants - and the check itself goes in after
    # optimisation (`PreemptChecks`): emitted here, a volatile load in the
    # loop kept LLVM from vectorising it.
    def iyi_back_edge(target : LLVM::BasicBlock) : Nil
      marked = context.iyi_preempt? && !@builder.end && iyi_preempt_fun
      branch = br target
      return unless marked
      LibLLVM.set_metadata(branch, LibLLVM.get_md_kind_id_in_context(llvm_context, "llvm.loop", 9), iyi_loop_id(target))
    end

    @iyi_loop_ids = {} of UInt64 => LLVM::Value

    # The loop ID of the `while` whose condition block is *header*:
    # `distinct !{!self, !{!"iyi.preempt"}}`, made through a temporary node
    # for the self-reference.
    private def iyi_loop_id(header : LLVM::BasicBlock) : LLVM::Value
      @iyi_loop_ids.put_if_absent(header.to_unsafe.address) do
        ctx = llvm_context
        temporary = LibLLVM.temporary_md_node(ctx, nil, 0)
        text = LibLLVM.md_string_in_context2(ctx, PreemptChecks::MARK, PreemptChecks::MARK.bytesize)
        property = LibLLVM.md_node_in_context2(ctx, pointerof(text), 1)
        operands = StaticArray[temporary.as(LibLLVM::ValueRef), property]
        loop_id = LibLLVM.md_node_in_context2(ctx, operands.to_unsafe, 2)
        LibLLVM.metadata_replace_all_uses_with(temporary, loop_id.as(LibLLVM::MetadataRef))
        LLVM::Value.new(LibLLVM.metadata_as_value(ctx, loop_id.as(LibLLVM::MetadataRef)))
      end
    end

    # The slow half, emitted ahead of the program (`CodegenWellKnownFunctions`)
    # and `cold`, so the check's call sits off the loop's path; nil in a
    # program with no pool. Asked first at a back-edge, which is where the
    # word's global is named for `PreemptChecks`.
    #
    # Where the check calls the word's accessor, it is defined here, in the
    # main module, as a read of the variable defines it: `PreemptChecks`
    # only declares it in the module it checks. And external: the check's
    # call comes after optimisation, and before it nothing may call the
    # accessor, which a `--release` build makes internal and so deletes.
    # Nothing in the runtime read `@@preempt` on x86-64 Windows, where the
    # word is a TEB slot, so `-Dpreempt_check_accessor` linked there to
    # `unresolved external symbol *IyiWorkers::preempt` (CI job
    # 121231000410); defined here but internal, the cross-compiled object
    # still named it undefined. darwin had it because its slow half writes
    # the variable.
    #
    # The TEB slot's offset, `IyiWorkers.@@preempt_slot`, which every check
    # on x86-64 Windows reads by name after optimisation, is kept external
    # for the same reason. Only the pool's start writes it and a worker
    # reads it, and a program whose every server is `workers: 1` has a pool
    # in its types and none its optimiser can reach: a `--release` build
    # deleted the internal global with them, and every std/http program
    # built so on Windows stopped at `unresolved external symbol
    # IyiWorkers::preempt_slot referenced in function __iyi_main` (CI job
    # 121953306408). Its checks then read the fallback slot, 0x28, which
    # nothing raises.
    private def iyi_preempt_fun : LLVMTypedFunction?
      return nil unless word = iyi_preempt_word
      preempt = @iyi_preempt_fun ||= typed_fun?(@main_mod, PREEMPT_NAME)
      return nil unless preempt
      preempt.func.add_attribute LLVM::Attribute::Cold
      unless @program.iyi_preempt_flag
        name = class_var_global_name(word)
        @program.iyi_preempt_flag = name
        if iyi_preempt_accessor?
          declare_thread_local_fun(name, word.type, word).func.linkage = LLVM::Linkage::External
        elsif @program.has_flag?("win32") && (slot = iyi_preempt_slot)
          global = declare_class_var(slot)
          global.initializer ||= @main_llvm_typer.llvm_type(slot.type).null
          global.linkage = LLVM::Linkage::External
        end
      end
      preempt
    end

    private def iyi_preempt_slot : MetaTypeVar?
      workers = @program.types["IyiWorkers"]?
      return nil unless workers.is_a?(ClassVarContainer)
      workers.class_vars["@@preempt_slot"]?
    end

    # Whether `PreemptChecks` calls the word's accessor: never on Linux,
    # which reads the thread pointer; on x86-64 Windows only in the
    # accessor-check variant, the TEB slot otherwise; and on darwin and
    # arm64 Windows always, darwin arm64 once per function for the word's
    # offset and the rest at every back-edge.
    private def iyi_preempt_accessor? : Bool
      return false if @program.has_flag?("linux")
      return true if @program.has_flag?("preempt_check_accessor")
      !(@program.has_flag?("win32") && @program.has_flag?("x86_64"))
    end

    # iyi: a store whose destination is a stack slot — an alloca, or a
    # field or element of one — needs no barrier: the stack is rescanned
    # at the mark's final stop. Walked through the GEPs and casts codegen
    # puts between a local and its parts.
    def iyi_stack_pointer?(pointer) : Bool
      value = pointer.to_unsafe
      16.times do
        return true unless LibLLVM.is_a_alloca_inst(value).null?
        if !LibLLVM.is_a_get_element_ptr_inst(value).null? || !LibLLVM.is_a_bit_cast_inst(value).null?
          value = LibLLVM.get_operand(value, 0)
        else
          return false
        end
      end
      false
    end

    # iyi: bracket a pointer-bearing store with the collector's write
    # barrier (GC_DESIGN.md Stage 9). The flag is read once, so `begin`
    # and the barrier pair exactly; a store the flag finds clear pays a
    # load and a branch. `target_pointer` may be a stack slot — the
    # barrier only reads what it finds there, and a stack word shaded is
    # a root shaded early.
    def iyi_with_write_barrier(target_pointer, target_type, &)
      unless @program.iyi_gc_arena? && target_type.has_inner_pointers? && !iyi_stack_pointer?(target_pointer)
        yield
        return
      end
      begin_fun = iyi_write_barrier_begin_fun
      barrier_fun = iyi_write_barrier_fun
      unless begin_fun && barrier_fun
        yield
        return
      end
      marking = load(llvm_context.int8, iyi_marking_flag)
      active = not_equal? marking, int8(0)
      begin_block, plain_block, join_block = new_blocks "barrier_begin", "barrier_plain", "barrier_join"
      cond active, begin_block, plain_block
      position_at_end begin_block
      call begin_fun
      br join_block
      position_at_end plain_block
      br join_block
      position_at_end join_block
      yield
      return if @builder.end
      # The barrier sizes with this module's typer, whose layouts are final.
      bytes = @program.size_of(target_type, @llvm_typer)
      words = size_t(((bytes + 7_u64) // 8_u64).clamp(1_u64..))
      after_block, done_block = new_blocks "barrier_shade", "barrier_done"
      cond active, after_block, done_block
      position_at_end after_block
      call barrier_fun, [cast_to_void_pointer(target_pointer), words]
      br done_block
      position_at_end done_block
    end

    def crystal_raise_overflow_fun
      @raise_overflow_fun ||= typed_fun?(@main_mod, raise_overflow_name)
      if raise_overflow_fun = @raise_overflow_fun
        check_main_fun raise_overflow_name, raise_overflow_fun
      else
        raise Error.new("Missing #{raise_overflow_name} function, either use std-lib's prelude or define it")
      end
    end

    def crystal_raise_cast_failed_fun
      @raise_cast_failed_fun ||= typed_fun?(@main_mod, raise_cast_failed_name)
      if raise_cast_failed_fun = @raise_cast_failed_fun
        check_main_fun raise_cast_failed_name, raise_cast_failed_fun
      else
        nil
      end
    end

    def crystal_raise_closure_to_c_fun
      @raise_closure_to_c_fun ||= typed_fun?(@main_mod, raise_closure_to_c_name)
      if raise_closure_to_c_fun = @raise_closure_to_c_fun
        check_main_fun raise_closure_to_c_name, raise_closure_to_c_fun
      else
        nil
      end
    end

    # Fallbacks to libc malloc and realloc when the expected __crystal_*
    # functions aren't defined (e.g. empty prelude). We only use them in tests
    # that don't require the prelude, so they don't require the GC.
    #
    # Outside tests the __crystal_* functions should have been defined and will
    # be invoked instead.

    def c_malloc_fun
      malloc_fun = @c_malloc_fun = fetch_typed_fun(@main_mod, "malloc") do
        LLVM::Type.function([main_llvm_context_size_t], @main_llvm_context.void_pointer)
      end

      check_main_fun "malloc", malloc_fun
    end

    def c_realloc_fun
      realloc_fun = @c_realloc_fun = fetch_typed_fun(@main_mod, "realloc") do
        LLVM::Type.function([@main_llvm_context.void_pointer, main_llvm_context_size_t], @main_llvm_context.void_pointer)
      end

      check_main_fun "realloc", realloc_fun
    end

    # can't use `#size_t` because it targets @llvm_context instead of
    # @main_llvm_context which confuses LLVM that considers them as distinct
    # types despite the dumped LLVM IR looking identical
    private def main_llvm_context_size_t
      @main_llvm_context.int(@program.size_bit_width)
    end

    def memset(pointer, value, size)
      pointer = cast_to_void_pointer pointer
      res = call c_memset_fun, [pointer, value, size, int1(0)]
      LibLLVM.set_instr_param_alignment(res, 1, 4)

      res
    end

    def memcpy(dest, src, len, align, volatile, *, src_align = align)
      res = call c_memcpy_fun, [dest, src, len, volatile]

      LibLLVM.set_instr_param_alignment(res, 1, align)
      LibLLVM.set_instr_param_alignment(res, 2, src_align)

      res
    end

    def memmove(dest, src, len, align, volatile)
      res = call c_memmove_fun, [dest, src, len, volatile]

      LibLLVM.set_instr_param_alignment(res, 1, align)
      LibLLVM.set_instr_param_alignment(res, 2, align)

      res
    end

    def passed_indirectly?(type)
      llvm_typer.passed_indirectly?(type)
    end

    # Stores *value*, of *type* and in the form `to_lhs` gives it, at
    # *pointer*.
    #
    # iyi: a value passed indirectly (`LLVMTyper#passed_indirectly?`) is
    # copied from memory to memory by `copy_value`, rather than loaded as one
    # first-class aggregate and stored, which LLVM lowers an element at a
    # time through stack slots when it does not optimise. *fresh* says
    # *pointer* is a slot made for this value, which nothing can point into.
    #
    # Then the slot's holes are written as zero (`LLVMTyper#iyi_holes`), so
    # a slot holds the value's bytes and zeros, never what was there before
    # or what the source's padding held. A value with more than
    # `IYI_HOLES_MAX` holes (only one passed indirectly can have them, a
    # `StaticArray` of padded structs) is copied over a zeroed slot
    # instead, through a temporary when the two may overlap.
    def store_value(value, type, pointer, *, fresh = false)
      if passed_indirectly?(type)
        if !IYI_HOLES_BROKEN && iyi_holes(type).size > IYI_HOLES_MAX
          unless fresh
            temporary = alloca llvm_type(type)
            copy_value(temporary, value, type, fresh: true)
            value = temporary
          end
          res = call c_memset_fun, [cast_to_void_pointer(pointer), int8(0), size_t(llvm_typer.size_of(llvm_type(type))), int1(0)]
          LibLLVM.set_instr_param_alignment(res, 1, llvm_typer.align_of(llvm_type(type)))
          return copy_value(pointer, value, type, fresh: true)
        end
        stored = copy_value(pointer, value, type, fresh: fresh)
      else
        stored = store to_rhs(value, type), pointer
        iyi_array_store stored, pointer
      end
      iyi_clear_holes pointer, iyi_holes(type), llvm_typer.align_of(llvm_type(type))
      stored
    end

    IYI_HOLES_MAX = 64

    # The holes of a *type* slot (`LLVMTyper#iyi_holes`). None for a value
    # not passed by value (a scalar or a reference fills its slot), nor for
    # a C type's: a C union's members overlap, so its LLVM struct's padding
    # may be another member's bytes, and C's padding is C's.
    def iyi_holes(type : Type) : Array({UInt64, UInt64})
      return IYI_NO_HOLES unless type.passed_by_value?
      return IYI_NO_HOLES if type.extern? || type.extern_union?
      llvm_typer.iyi_holes(llvm_type(type))
    end

    IYI_NO_HOLES = [] of {UInt64, UInt64}

    # The holes of a *type* slot at *pointer* written as zero.
    def iyi_clear_holes(pointer, type : Type) : Nil
      iyi_clear_holes pointer, iyi_holes(type), llvm_typer.align_of(llvm_type(type))
    end

    IYI_HOLES_BROKEN = SPAWN_BROKEN.includes?("holes")

    # Zero stores over *holes*, byte ranges of the slot at *pointer*, which
    # is aligned to *align*: naturally aligned stores of up to a word, or a
    # `memset` for a range over four words. `IYI_SPAWN_BROKEN=holes` emits
    # none, for bench/union_holes.sh's broken copy.
    def iyi_clear_holes(pointer, holes : Array({UInt64, UInt64}), align) : Nil
      return if holes.empty? || @builder.end || IYI_HOLES_BROKEN
      bytes = pointer_cast(pointer, llvm_context.int8.pointer)
      holes.each do |(from, to)|
        if to - from > 32_u64
          at_align = 1_u64
          while at_align < align.to_u64 && from % (at_align * 2) == 0
            at_align *= 2
          end
          res = call c_memset_fun, [gep(llvm_context.int8, bytes, int64(from)), int8(0), size_t(to - from), int1(0)]
          LibLLVM.set_instr_param_alignment(res, 1, at_align.to_u32)
          next
        end
        at = from
        while at < to
          size = 8_u64
          while size > align.to_u64 || at % size != 0 || at + size > to
            size //= 2
          end
          inst = store llvm_context.int((size * 8).to_i32).const_int(0), gep(llvm_context.int8, bytes, int64(at))
          inst.alignment = size.to_u32
          at += size
        end
      end
    end

    # Copies the bytes of a *type* at *src* to *dest*. Into a *fresh* slot the
    # two cannot overlap and the copy is a `memcpy`; anywhere else it is a
    # `memmove`, which is what loading the whole value before storing it was:
    # `ptr.value = (ptr + 1).value` reads both halves of an overlap before
    # either is written. Neither is volatile, as the load and store were not;
    # a volatile or atomic access is a primitive of its own, on a scalar.
    # Both ends use the ABI alignment, capped at eight for vector or wide
    # integer storage because an arena object may only be eight-aligned.
    def copy_value(dest, src, type, *, fresh = false)
      return if @builder.end

      llvm_value_type = llvm_type(type)
      size = size_t(llvm_typer.size_of(llvm_value_type))
      align = llvm_typer.align_of(llvm_value_type)
      align = 8_u32 if llvm_typer.needs_heap_align8?(llvm_value_type) && align > 8
      if fresh
        memcpy(dest, src, size, align, int1(0))
      else
        memmove(dest, src, size, align, int1(0))
      end
    end

    def realloc(buffer, size)
      if realloc_fun = crystal_realloc_fun
        call realloc_fun, [buffer, size]
      else
        call c_realloc_fun, [buffer, size_t(size)]
      end
    end

    private def c_printf_fun
      fetch_typed_fun(@llvm_mod, "printf") do
        LLVM::Type.function([@llvm_context.void_pointer], @llvm_context.int32, true)
      end
    end

    private def c_memset_fun
      name = {% if LibLLVM::IS_LT_150 %}
               "llvm.memset.p0i8.i#{@program.size_bit_width}"
             {% else %}
               "llvm.memset.p0.i#{@program.size_bit_width}"
             {% end %}

      fetch_typed_fun(@llvm_mod, name) do
        arg_types = [@llvm_context.void_pointer, @llvm_context.int8, size_t, @llvm_context.int1]
        LLVM::Type.function(arg_types, @llvm_context.void)
      end
    end

    private def c_memcpy_fun
      name = {% if LibLLVM::IS_LT_150 %}
               "llvm.memcpy.p0i8.p0i8.i#{@program.size_bit_width}"
             {% else %}
               "llvm.memcpy.p0.p0.i#{@program.size_bit_width}"
             {% end %}

      fetch_typed_fun(@llvm_mod, name) do
        arg_types = [@llvm_context.void_pointer, @llvm_context.void_pointer, size_t, @llvm_context.int1]
        LLVM::Type.function(arg_types, @llvm_context.void)
      end
    end

    private def c_memmove_fun
      name = {% if LibLLVM::IS_LT_150 %}
               "llvm.memmove.p0i8.p0i8.i#{@program.size_bit_width}"
             {% else %}
               "llvm.memmove.p0.p0.i#{@program.size_bit_width}"
             {% end %}

      fetch_typed_fun(@llvm_mod, name) do
        arg_types = [@llvm_context.void_pointer, @llvm_context.void_pointer, size_t, @llvm_context.int1]
        LLVM::Type.function(arg_types, @llvm_context.void)
      end
    end

    def to_lhs(value, type)
      # `llvm_embedded_type` needed for void-like types
      type.passed_by_value? ? value : load(llvm_embedded_type(type), value)
    end

    def to_rhs(value, type)
      type.passed_by_value? ? load(llvm_embedded_type(type), value) : value
    end

    def extern_to_lhs(value, type)
      type.passed_by_value? ? value : load(llvm_embedded_c_type(type), value)
    end

    def extern_to_rhs(value, type)
      type.passed_by_value? ? load(llvm_embedded_c_type(type), value) : value
    end

    # *type* is the pointee type of *ptr* (not the type of the returned
    # element)
    def aggregate_index(type : LLVM::Type, ptr : LLVM::Value, index : Int32)
      gep type, ptr, 0, index
    end

    def instance_var_ptr(type, name, pointer)
      if type.extern_union?
        return union_field_ptr(type, type.instance_vars[name].type, pointer)
      end

      index = type.index_of_instance_var(name).not_nil!
      index += 1 if !type.struct? && !@program.iyi_object_layout?

      target_type = type
      if type.is_a?(VirtualType)
        if type.struct?
          if (actual_type = type.remove_indirection).is_a?(UnionType)
            # For a struct we need to cast the second part of the union to the base type
            value_ptr = union_value(llvm_type(actual_type), pointer)
            target_type = type.base_type
            pointer = cast_to_pointer value_ptr, target_type
          else
            # Nothing, there's only one subclass so it's the struct already
          end
        else
          target_type = type.base_type
          pointer = cast_to pointer, target_type
        end
      end

      aggregate_index llvm_struct_type(target_type), pointer, index
    end

    def process_finished_hooks
      last = @last
      @program.process_finished_hooks(self)
      @last = last
    end

    def build_string_constant(str, name = "str", *, llvm_mod = @llvm_mod, llvm_typer = @llvm_typer)
      name = "#{name[0..18]}..." if name.bytesize > 18
      name = name.gsub '@', '.'
      name = "'#{name}'"
      key = StringKey.new(llvm_mod, str)
      @strings.put_if_absent(key) do
        llvm_context = llvm_mod.context
        global = llvm_mod.globals.add(llvm_typer.llvm_string_type(str.bytesize), name.gsub('\\', "\\\\"))
        global.linkage = LLVM::Linkage::Private
        global.global_constant = true
        if @program.iyi_object_layout?
          # The header word: the type id in its high half, the low half -
          # the collector's colour, flags and parity - zero, and never
          # written, because the marker refuses an address outside its
          # arenas before it touches a header. The program's pointer is to
          # the object, past the word.
          global.initializer = llvm_context.const_struct [
            llvm_context.int64.const_int(@program.llvm_id.type_id(@program.string).to_i64 << 32),
            llvm_context.const_struct([
              llvm_context.int32.const_int(str.bytesize),
              llvm_context.int32.const_int(str.size),
              llvm_context.const_string(str),
            ]),
          ]
          object = llvm_context.const_inbounds_gep(llvm_typer.llvm_string_type(str.bytesize), global, [llvm_context.int32.const_int(0), llvm_context.int32.const_int(1)])
          pointer_cast object, llvm_typer.llvm_type(@program.string)
        else
          global.initializer = llvm_context.const_struct [
            llvm_context.int32.const_int(@program.llvm_id.type_id(@program.string)), # in practice, should always be 1
            llvm_context.int32.const_int(str.bytesize),
            llvm_context.int32.const_int(str.size),
            llvm_context.const_string(str),
          ]
          pointer_cast global, llvm_typer.llvm_type(@program.string)
        end
      end
    end

    def request_value(request : Bool = true, &)
      old_needs_value = @needs_value
      @needs_value = request
      begin
        yield
      ensure
        @needs_value = old_needs_value
      end
    end

    def request_value(node : ASTNode)
      request_value do
        accept node
      end
    end

    def discard_value(node : ASTNode)
      request_value(false) do
        accept node
      end
    end

    def accept(node)
      node.accept self
    end

    def visit(node : ExpandableNode)
      raise "BUG: #{node} (#{node.class}) at #{node.location} should have been expanded"
    end

    def visit(node : ASTNode)
      true
    end
  end

  def self.safe_mangling(program, name)
    if program.has_flag?("msvc")
      String.build do |str|
        name.each_char do |char|
          if char.ascii_alphanumeric? || char == '_'
            str << char
          else
            str << '.'
            char.ord.to_s(str, 16, upcase: true)
            str << '.'
          end
        end
      end
    else
      name
    end
  end
end

require "./*"
