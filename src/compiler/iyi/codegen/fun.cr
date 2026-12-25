require "./codegen"

class Iyi::CodeGenVisitor
  def typed_fun?(mod : LLVM::Module, name : String) : LLVMTypedFunction?
    if func = mod.functions[name]?
      LLVMTypedFunction.new(@fun_types[{mod, name}], func)
    end
  end

  def add_typed_fun(mod : LLVM::Module, name : String, type : LLVM::Type) : LLVMTypedFunction
    func = mod.functions.add(name, type)
    @fun_types[{mod, name}] = type
    LLVMTypedFunction.new(type, func)
  end

  def fetch_typed_fun(mod : LLVM::Module, name : String, & : -> LLVM::Type) : LLVMTypedFunction
    typed_fun?(mod, name) || add_typed_fun(mod, name, yield)
  end

  def target_def_fun(target_def, self_type) : LLVMTypedFunction
    self_type = iyi_artifact_self_type(target_def, self_type)
    mangled_name = target_def.mangled_name(@program, self_type)
    iyi_record_unit_lib(target_def)

    # iyi: a library def the runtime calls is compiled a second time for
    # it, under a name of its own and with no check in it
    # (`iyi_runtime_copy?`); a program's own calls reach the checked one.
    runtime_copy = iyi_runtime_copy?(target_def)
    mangled_name = "#{mangled_name}$runtime" if runtime_copy

    # iyi: a method that takes a block is instantiated with the caller's block
    # inlined into it, and a `forall` method at the caller's types, so its
    # machine code belongs to whoever wrote the call and not to the module
    # that declared the method (SPEC.md IV.1g).
    #
    # Emitted here, private to this unit, and so absent from the artifact —
    # which is what the consumer needs, because it makes its own from the body
    # that travels in `MonoBodies`. Left in the module's own unit it was a
    # duplicate symbol for a block the producer happened to write, and a
    # missing one for every block it did not. A `forall` def left there also
    # took the producer's own types into the library's artifact:
    # `wrap(Meters.new)` in a program put `Lib::Box2::Box(Q4::Meters)` in
    # `lib/box2`'s type ids, and every other program importing it was refused
    # because it "cannot name it".
    if iyi_caller_instantiated?(target_def, self_type)
      here = ModuleInfo.new(@llvm_mod, @llvm_typer, self.builder)
      func = typed_fun?(@llvm_mod, mangled_name) ||
             codegen_fun(mangled_name, target_def, self_type, fun_module_info: here, iyi_internal: true, iyi_runtime_copy: runtime_copy)
      return check_mod_fun @llvm_mod, mangled_name, func
    end

    # iyi: while emitting code for a module whose `.iyimod` is being written, a
    # callee that module does not own is *copied* into the module's own unit
    # with internal linkage, rather than left as a reference to a unit the
    # artifact does not carry (SPEC.md IV.1g).
    #
    # `String::interpolation<String, String, String>` is the case: it lives in
    # the prelude's `String` unit, and the consumer's own `String` unit holds
    # whatever the consumer instantiated, which need not include it. Carrying
    # the producer's `String` unit instead would define symbols the consumer
    # also defines, which the linker refuses; a private copy conflicts with
    # nothing. The price is duplication — each module carries its own copy —
    # and one consequence worth knowing: a proc taken to such a function has a
    # different address on each side of the boundary.
    # iyi: a copy landing in the def's own home unit is not a copy. It is the
    # one definition that unit will hold, and the program's other units reach
    # it by name: `raise`'s home is the main unit, the block-instantiated
    # `Router#get` emitted there makes the main unit the host, and the Linux
    # prelude's `bytes % 8` (unhosted, Linux-only: darwin's allocator has no
    # such code) instantiates `Int64#%`, whose `raise` then had no global
    # definition anywhere and ld.lld refused the link (`undefined symbol:
    # *raise<String>:NoReturn`, on `webapp` only). A copy landing outside its
    # home stays private: two modules each carrying a copy is the collision
    # IV.1g's internal linkage exists to prevent, and a home that defines the
    # symbol itself answers every other reference already.
    if (traced = @trace_def_fun) && mangled_name.includes?(traced)
      STDERR.puts "TDF #{mangled_name} host=#{!iyi_closure_host(self_type).nil?} typemod=#{type_module(self_type).mod.name}"
    end
    if host = iyi_closure_host(self_type)
      internal = host.mod != type_module(self_type).mod
      func = typed_fun?(host.mod, mangled_name) ||
             codegen_fun(mangled_name, target_def, self_type, fun_module_info: host, iyi_internal: internal, iyi_runtime_copy: runtime_copy)
      return check_mod_fun host.mod, mangled_name, func
    end

    self_type_mod = type_module(self_type).mod
    iyi_record_demand(target_def, self_type, mangled_name, self_type_mod)

    func = typed_fun?(self_type_mod, mangled_name) || codegen_fun(mangled_name, target_def, self_type, iyi_runtime_copy: runtime_copy)
    check_mod_fun self_type_mod, mangled_name, func
  end

  @iyi_module_units : Set(String)?

  # iyi: a call from one module's unit into another's, while writing
  # artifacts, for the caller's `Demands` (`IyiMod::Demand`). A build that
  # reads the caller's artifact and compiles the callee's module from
  # changed source (early cutoff, SPEC.md IV.3) emits what *it* reaches,
  # and the caller's machine code is not something it reaches: this is
  # the call that build makes so the callee's unit defines the symbol.
  private def iyi_record_demand(target_def, self_type, mangled_name, callee_mod) : Nil
    return if @program.iyi_exported_owners.empty?
    return if callee_mod == @llvm_mod || @llvm_mod == @main_mod
    callee = @program.iyi_owner_units[self_type.instance_type]?
    return unless callee
    units = @iyi_module_units ||= @program.iyi_owner_units.values.map(&.to_s).to_set
    return unless units.includes?(@llvm_mod.name)

    demands = @program.iyi_unit_demands[@llvm_mod.name] ||= {} of String => IyiMod::Demand
    return if demands.has_key?(mangled_name)

    # The receiver as a value of it is written: `uninitialized Base` is the
    # virtual `Base+` already, and a `+` is not a name.
    receiver = self_type.instance_type.to_s.rchop('+')
    args =
      unless target_def.splat_index || target_def.double_splat || target_def.block_arg
        target_def.args.map { |arg| arg.type.to_s.gsub('+', "") }
      end
    demands[mangled_name] = IyiMod::Demand.new(callee.to_s, mangled_name, receiver,
      self_type.metaclass?, target_def.name, args)
  end

  # iyi: the `lib` a unit calls into, recorded where the call is.
  #
  # `codegen_fun` records it too, at the declaration — but a `lib`'s type
  # has no unit of its own, so its funs are declared in the main module and
  # reach a calling unit through `check_mod_fun`, which never passes that
  # line. The list an artifact carries was empty for every module whose
  # `lib` is its own: `std/socket`'s `LibWs2_32` on Windows, where every
  # program built from that artifact failed to link on sixteen Winsock
  # symbols (`bench/samples_roundtrip.sh`, the first time it ran there), and
  # a `lib` nested in a class on Linux, where `libm` being linked anyway
  # was all that hid it.
  private def iyi_record_unit_lib(target_def) : Nil
    return unless target_def.is_a?(External) && !target_def.external_var?
    return if @program.iyi_exported_owners.empty? || @llvm_mod == @main_mod
    owner = target_def.owner
    return unless owner.is_a?(LibType)
    (@program.iyi_unit_libs[@llvm_mod.name] ||= Set(String).new) << owner.to_s
  end

  # iyi: the receiver a def read from a `.iyimod` is keyed on (SPEC.md IV.1g).
  #
  # The type that *defines* the method, not the one it was called through. A
  # method is instantiated per receiver in an ordinary build, so calling an
  # inherited `tag` on a `Derived` asks for `*Shard::Derived^Shard::Base#tag`
  # — and a boundary has one symbol per method, the one the producer emitted
  # against `Base`. The consumer asked for an instantiation nobody made.
  #
  # This is the same correction the parameter side already carries, on the
  # other end of the call: keying on what the *call site* has is right
  # everywhere the body is present to be compiled once per receiver, and a
  # declaration from an artifact has no body and exactly one symbol. The
  # receiver is a pointer either way, so what changes is the name.
  #
  # A generic type is the exception the rest of this file keeps making: its
  # methods are compiled by the consumer, per instantiation, so they are keyed
  # the ordinary way.
  private def iyi_artifact_self_type(target_def, self_type)
    return self_type unless target_def.iyi_from_artifact?
    return self_type if target_def.iyi_body_travelled?

    defining = target_def.original_owner?
    return self_type unless defining
    return self_type if defining == self_type

    # Only what the artifact defines. `Reference::new` is instantiated per type
    # and belongs to whoever compiles it, so keying it on `Reference` would ask
    # for a symbol that means something else.
    return self_type unless defining.instance_type.iyi_from_artifact?
    return self_type if defining.is_a?(GenericType) || defining.is_a?(GenericInstanceType)

    # A *module*'s method is the same exception one word over, and for the same
    # reason: it is compiled once per *including* type, so there is no single
    # symbol to key on. `db` writes `module Disposable` with a `close` in it,
    # and its artifact defines `*DB::Connection+^DB::Disposable#close`,
    # `*DB::Statement+^…` and `*DB::ResultSet+^…` — one apiece. Keyed on the
    # module the consumer asked for `*DB::Disposable#close`, which is nobody's.
    return self_type if defining.instance_type.module?

    # Both sides of the type: a `def self.` is matched on the metaclass, and the
    # defining owner is recorded on the same side.
    return self_type unless self_type.metaclass? == defining.metaclass?

    # The *virtual* form, because that is what the producer's build gave it. A
    # value of a class something inherits from is held as that class's virtual
    # type, so the one symbol behind `Base#tag` is
    # `*Shard::Base+^Shard::Base#tag` and not `*Shard::Base#tag`. For a class
    # nothing inherits from the two are the same type, which is why this reads
    # as a no-op everywhere else.
    defining.responds_to?(:virtual_type) ? defining.virtual_type : defining
  end

  # iyi: whether this def's machine code is the caller's rather than the
  # module's — a block-taking or `forall` method, one with an untyped
  # parameter, or one whose parameter's type admits types it does not name,
  # of a module whose artifact is being written (SPEC.md IV.1g,
  # `IyiMod.caller_instantiated?`, `IyiMod.open_parameter?`). Not the last
  # two in `iyi bind`'s fill build: the boundary declares such a parameter
  # at the type its keep file passes, and the consumer links the symbol
  # (`Program#iyi_fills_boundary?`).
  #
  # Asked of the def as it was written, which is what the artifact writer
  # asks it of. A call with named arguments instantiates an expansion this
  # compiler wrote, whose parameters carry no restriction whatever the
  # written ones said: `FilterDefinition.new(kind: kind, …)` reached
  # `new:kind:method:path:handler` with four untyped parameters, its code
  # went private to the caller, and `webapp` built from its artifacts was
  # refused on `FilterDefinition#initialize`, which "its object code has no
  # symbol for".
  #
  # An impl's method is left out of the open-parameter rule. Whether its
  # body travels is decided from the written text before any type resolves
  # (`iyi_impl_signature_widened?` in the top-level visitor), so one with a
  # trait-typed parameter on a type its module declares travels as a header,
  # and moving its instantiations here would leave the consumer's call to
  # the header with no symbol.
  private def iyi_caller_instantiated?(target_def, self_type) : Bool
    return false if @program.iyi_exported_owners.empty?
    return false unless @program.iyi_exported_owners.includes?(self_type.instance_type)
    written = target_def.iyi_origin || target_def
    return true if IyiMod.caller_bound?(written)
    return false if @program.iyi_fills_boundary?
    return true if IyiMod.untyped_parameter?(written)
    return false if written.iyi_from_impl?
    IyiMod.open_parameter?(written.owner? || self_type, written)
  end

  # iyi: the refusal for a call to a method an artifact declares and none
  # defines, naming the module the declaration came from — the parser read
  # it under the artifact's path, and `iyi_artifact_modules` is keyed on that.
  private def iyi_refuse_unreached(target_def : Def, self_type) : NoReturn
    file = target_def.location.try(&.original_read_from)
    module_name = file.try { |path| @program.iyi_artifact_modules[path]? } || file || "an imported module"
    owner = target_def.owner? || self_type
    target_def.raise "#{module_name}'s artifact declares `#{Call.def_full_name(owner, target_def)}`, " \
                     "and its object code has no symbol for it: the build that wrote the artifact " \
                     "never reached it. An artifact carries the machine code its producing build " \
                     "compiled (SPEC.md IV.1g). Write #{module_name}'s artifact again from a build " \
                     "that calls it, or build against #{module_name}'s source"
  end

  # The unit a callee should be copied into, or nil to route it normally.
  #
  # Nil unless this build is writing artifacts and is currently emitting code
  # that will travel in one. A callee the emitting module *does* own routes
  # normally, because its own unit travels in the artifact too.
  private def iyi_closure_host(self_type) : ModuleInfo?
    host = @iyi_closure_host
    return nil unless host
    return nil if @program.iyi_exported_owners.includes?(self_type.instance_type)
    host
  end

  # The unit that callees of a function on *self_type* should close into.
  #
  # Emitting a module's own method opens a closure at that method's unit;
  # emitting a copy already inside one keeps it, so the closure is transitive —
  # a copied prelude method's own callees are copied alongside it.
  private def iyi_closure_host_for(self_type, fun_module_info) : ModuleInfo?
    return nil if @program.iyi_exported_owners.empty?
    return fun_module_info if @program.iyi_exported_owners.includes?(self_type.instance_type)
    @iyi_closure_host
  end

  def main_fun(name)
    func = typed_fun?(@main_mod, name) || raise "BUG: #{name} is not defined"
    check_main_fun name, func
  end

  def check_main_fun(name, func : LLVMTypedFunction) : LLVMTypedFunction
    check_mod_fun @main_mod, name, func
  end

  def check_mod_fun(mod, name, func : LLVMTypedFunction) : LLVMTypedFunction
    if @llvm_mod == mod
      func
    elsif existing_func = @llvm_mod.functions[name]?
      LLVMTypedFunction.new(@fun_types[{@llvm_mod, name}], existing_func)
    else
      declare_fun(name, func)
    end
  end

  def declare_fun(mangled_name, func : LLVMTypedFunction) : LLVMTypedFunction
    type = @llvm_typer.copy_type(func.type)
    typed_fun = add_typed_fun(@llvm_mod, mangled_name, type)

    source_fun = func.func
    new_fun = typed_fun.func
    source_fun.params.each_index do |index|
      attrs = source_fun.attributes(index + 1)
      if attrs.value != 0
        param_type = new_fun.params[index].type
        new_fun.add_attribute(attrs, index + 1, param_type)
      end
    end

    typed_fun
  end

  def codegen_fun(mangled_name, target_def, self_type, is_exported_fun = false, fun_module_info = type_module(self_type), is_fun_literal = false, is_closure = false, iyi_internal = false, iyi_runtime_copy = false)
    if (recorder = @program.stale_recorder) && !is_fun_literal
      # A runtime copy (`iyi_runtime_copy?`) is the same def under `$runtime`:
      # the reach walk reaches the def, not its two compilations.
      recorder.record_def(iyi_runtime_copy ? mangled_name.chomp("$runtime") : mangled_name)
    end
    old_position = insert_block
    old_entry_block = @entry_block
    old_alloca_block = @alloca_block
    old_ensure_exception_handlers = @ensure_exception_handlers
    old_rescue_block = @rescue_block
    old_catch_pad = @catch_pad
    old_llvm_mod = @llvm_mod
    old_llvm_context = @llvm_context
    old_llvm_typer = @llvm_typer
    old_builder = self.builder
    old_debug_location = @current_debug_location
    old_fun = context.fun
    old_iyi_closure_host = @iyi_closure_host

    old_needs_value = @needs_value

    with_cloned_context do |old_context|
      context.type = self_type
      context.vars = LLVMVars.new
      context.block_context = nil
      context.indirect_return = nil
      context.iyi_preempt = !iyi_runtime_copy && iyi_preemptible?(target_def)
      context.iyi_runtime = iyi_runtime_copy || ((iyi_preempt_on? || iyi_chaos?) && iyi_runtime_def?(target_def))

      @llvm_mod = fun_module_info.mod
      @llvm_context = @llvm_mod.context
      @llvm_typer = fun_module_info.typer
      @builder = fun_module_info.builder

      @ensure_exception_handlers = nil
      @rescue_block = nil
      @catch_pad = nil
      @needs_value = true
      @iyi_closure_host = iyi_closure_host_for(self_type, fun_module_info)

      args = codegen_fun_signature(mangled_name, target_def, self_type, is_fun_literal, is_closure)

      # iyi: a def read from a `.iyimod` is declared, not defined (SPEC.md
      # IV.1g). Its machine code is in the artifact's `ObjectCode` and reaches
      # the program through the linker, so what this build emits is the
      # signature and nothing under it — the same shape a `lib` function takes,
      # and for the same reason: the body is somebody else's.
      #
      # The type it is written on answers the same question for the methods
      # that arrived as headers. Two things on such a type are still this
      # build's to compile, and both are here because a body travelled: the def
      # that carried it — `Router#get` takes a block, so the producer emitted
      # no symbol for it — and a proc literal written inside that body, whose
      # `self` is the artifact's type and whose code was never anywhere else.
      #
      # A generic type is the exception, and the producer's own rule is why.
      # An artifact carries a unit for every non-generic type the module
      # declares and none for a generic one (`collect_iyi_unit_names`), so a
      # generic's instantiated methods are in nobody's object code: the
      # producer emitted only the instantiations its own bodies reached, and
      # `Box(Int32)` is a type the *consumer* made. `Box.new(42)` is the call
      # that finds this, because inference makes `new` a method on `Box(T)` —
      # the artifact's own type — while `Box(Int32).new(42)` is owned by an
      # instance and was never marked. Both are this build's to compile.
      # iyi: an artifact says which symbols its units define, so this is a
      # lookup rather than a rule (SPEC.md IV.1g). Everything the old rule got
      # right it still gets right — a def read from a `.iyimod` whose type is
      # the artifact's is in the list — and the two it got wrong it no longer
      # guesses at.
      compiled_elsewhere = !is_fun_literal &&
                           @program.iyi_artifact_symbols.includes?(mangled_name)

      # iyi: and a header no artifact defines a symbol for is a call the link
      # cannot answer. An artifact carries the machine code its producing
      # build reached (SPEC.md IV.1g), so a method that build never called is
      # declared in it and compiled nowhere — and left to the linker the
      # program ended on `LNK2019 unresolved external symbol` and a mangled
      # `.2A.Kit.3A..3A.Lib.5E.Kit.3A..3A.Lib.3A..3A.fb_public.3C.Int32.3E.`,
      # naming no module. Refused here, where the module is still known.
      if target_def.iyi_from_artifact? && !compiled_elsewhere && !is_fun_literal &&
         !target_def.is_a?(External)
        iyi_refuse_unreached target_def, self_type
      end

      needs_body = (!target_def.is_a?(External) || is_exported_fun) &&
                   !target_def.iyi_from_artifact? &&
                   !compiled_elsewhere

      # iyi: a def whose body is an artifact's is external whatever the
      # build's module count. `codegen_fun_signature` internalises every def
      # of a single-module build, and a declaration left internal is invalid
      # IR - "Global is external, but doesn't have external or weak
      # linkage!", from `--release --use-iyimod` and a cross-compile against
      # artifacts.
      if target_def.iyi_from_artifact? || compiled_elsewhere
        context.fun.linkage = LLVM::Linkage::External
      end

      # iyi: what this unit *defines*, so the artifact can say so (SPEC.md
      # IV.1g). A consumer compiles what the artifact does not define, and
      # every rule that tried to work that out from the shape of the def was
      # wrong somewhere: an artifact defines more than it declares — its own
      # units call `FilterHandler#next=` and `HTTP::Handler` is Crystal's — and
      # it defines less than its types suggest, because `Reference::new` is
      # instantiated per type and only where something reached it.
      if (traced = @trace_sym) && mangled_name.includes?(traced)
        STDERR.puts "SYM #{mangled_name} needs=#{needs_body} art=#{target_def.iyi_from_artifact?} elsewhere=#{compiled_elsewhere} internal=#{iyi_internal} mod=#{@llvm_mod.name}"
      end
      if needs_body && !iyi_internal && !@program.iyi_exported_owners.empty? && @llvm_mod != @main_mod
        (@program.iyi_unit_symbols[@llvm_mod.name] ||= Set(String).new) << mangled_name
      end

      # iyi: and the `lib` a unit calls into, so the artifact can say which C
      # libraries its object code needs (SPEC.md IV.1g, `Libs`).
      #
      # `link_annotations` walks the program for a `LibType` that is `used?`,
      # and used is a question about *this* build's own code: the call is in
      # the artifact's object code, which the consumer did not compile. So a
      # consumer that has the `lib` — the replayed `require "yaml"` gives it
      # one — still never marks it, and `-lyaml` never reaches the link line:
      # `undefined symbol: yaml_parser_parse`, from `YAML::PullParser`'s own
      # unit.
      #
      # The lib's *name*, not the annotation. The consumer has the annotation
      # already and everything on it — `pkg_config`, `ldflags`, `framework`,
      # static — and carrying a copy would be a second answer to a question
      # that already has one. What the consumer is missing is only that
      # somebody used it.
      #
      # At the declaration rather than at the call, because a declaration is
      # exactly the condition: a unit that names a C symbol is a unit whose
      # object file refers to it.
      if target_def.is_a?(External) && !target_def.external_var? &&
         !@program.iyi_exported_owners.empty? && @llvm_mod != @main_mod
        owner = target_def.owner
        if owner.is_a?(LibType)
          (@program.iyi_unit_libs[@llvm_mod.name] ||= Set(String).new) << owner.to_s
        end
      end

      # iyi: a copy, private to the unit that will travel in the artifact.
      #
      # Only where there is a body to copy, because internal linkage on a
      # declaration is invalid IR. Two kinds of declaration reach here. A C
      # function is one whoever asks — `write` and `exit` do, from the
      # prelude's own `puts` — and the linker resolves it from libc for the
      # artifact as it does for anyone else. And a def read from another
      # module's `.iyimod` is the other, which is what a build that reads one
      # artifact while compiling another module from source hits: its machine
      # code is in *that* module's artifact, so this unit refers to it by name
      # and defines nothing.
      if iyi_internal && needs_body
        context.fun.linkage = LLVM::Linkage::Internal
      end

      # iyi: the prelude's `memcpy`, `memmove` and `memset` are there to
      # answer the calls LLVM makes for this program's own code, and are
      # hidden so they answer nobody else's. Linked with `-rdynamic` they
      # were in the dynamic symbol table, and on Linux a C library the
      # program links (`@[Link]`) bound its own copies to these simple loops
      # rather than to libc's. Hidden, the static link still resolves the
      # program's calls to them, and a shared library keeps libc's.
      if is_exported_fun && needs_body && mangled_name.in?("memcpy", "memmove", "memset")
        context.fun.visibility = LLVM::Visibility::Hidden
      end

      if needs_body
        emit_def_debug_metadata target_def unless @debug.none?
        set_current_debug_location target_def if @debug.line_numbers?

        {% if LibLLVM::IS_LT_150 %}
          context.fun.add_attribute LLVM::Attribute::UWTable
        {% else %}
          context.fun.add_attribute LLVM::Attribute::UWTable, value: @program.has_flag?("aarch64") ? LLVM::UWTableKind::Sync : LLVM::UWTableKind::Async
        {% end %}

        if @frame_pointers.always?
          context.fun.add_attribute "frame-pointer", value: "all"
        elsif @program.has_flag?("darwin") || @program.has_flag?("solaris")
          # Disable frame pointer elimination, as it causes issues during stack unwind
          context.fun.add_target_dependent_attribute "frame-pointer", "all"
        elsif @frame_pointers.non_leaf?
          context.fun.add_attribute "frame-pointer", value: "non-leaf"
        end

        new_entry_block

        # iyi: a function that checks at its back-edges, for the recursion
        # pass to look for call cycles among (`PreemptChecks.mark_recursion`).
        @program.iyi_preempt_funs << context.fun.name if context.iyi_preempt? && !target_def.naked? && iyi_preempt_fun

        if is_closure
          clear_current_debug_location if @debug.line_numbers?
          void_ptr = context.fun.params.first
          closure_type = llvm_typer.copy_type(context.closure_type.not_nil!)
          closure_ptr = pointer_cast void_ptr, closure_type.pointer
          setup_closure_vars target_def, context.closure_vars.not_nil!, self.context, closure_type, closure_ptr
        else
          context.reset_closure
        end

        if !is_fun_literal && self_type.passed_as_self?
          context.vars["self"] = LLVMVar.new(context.fun.params.first, self_type, true)
        end

        if is_closure
          # In the case of a closure proc literal (-> { ... }), the closure_ptr is not
          # the one of the parent context, it's the last parameter of this proc literal.
          closure_parent_context = old_context.clone
          closure_parent_context.closure_ptr = closure_ptr.not_nil!
          context.closure_parent_context = closure_parent_context
        end

        set_current_debug_location target_def if @debug.line_numbers?
        alloca_vars target_def.vars, target_def, args, context.closure_parent_context

        create_local_copy_of_fun_args(target_def, self_type, args, is_fun_literal, is_closure)

        if @debug.variables? && !target_def.naked?
          in_alloca_block do
            location = target_def.location
            context.vars.each do |name, var|
              next if var.debug_variable_created

              # Self always comes as the first parameter, unless it's a closure:
              # then it will be fetched from the closure data.
              if name == "self" && !is_closure
                declare_debug_for_function_argument(name, var.type, 1, var.pointer, location)
                # Method debug parameters are skipped as they were defined in create_local_copy_of_fun_args()
                # due to LLVM variable dominance issue in some closure cases
              elsif args.none? { |arg| arg.name == name }
                declare_variable(name, var.type, var.pointer, location, alloca_block)
              end
            end
          end
        end

        context.return_type = target_def.type?
        context.return_phi = nil

        body = target_def.body

        # If the body is a primitive it means this is a function
        # that was generated by taking a pointer to it, for example
        # `a = 1; ->a.+(Int32)`.
        # In that case we need to inline the primitive code (as usual).
        if body.is_a?(Primitive)
          primitive_params = context.fun.params.to_a

          # If self is a primitive type it's actually passed as a pointer
          # (because the closure data is a pointer) and so we must load the
          # real value first.
          if args.first.type.is_a?(PrimitiveType)
            primitive_params[0] = load(llvm_type(args.first.type), primitive_params[0])
          end

          codegen_primitive(nil, body, target_def, primitive_params)
        else
          accept target_def.body
        end

        codegen_return(target_def)

        br_from_alloca_to_entry
      end

      @last = llvm_nil

      @llvm_mod = old_llvm_mod
      @llvm_context = old_llvm_context
      @llvm_typer = old_llvm_typer
      @builder = old_builder
      position_at_end old_position

      @ensure_exception_handlers = old_ensure_exception_handlers
      @rescue_block = old_rescue_block
      @catch_pad = old_catch_pad
      @entry_block = old_entry_block
      @alloca_block = old_alloca_block
      @needs_value = old_needs_value
      @iyi_closure_host = old_iyi_closure_host

      if @debug.line_numbers?
        # set_current_debug_location associates a scope from the current fun,
        # and at this point the current one should be the old one before
        # defining the fun. We do that. We also clear the debug location
        # if there was none before.
        if old_debug_location
          new_fun = context.fun
          context.fun = old_fun
          set_current_debug_location(old_debug_location)
          context.fun = new_fun
        else
          clear_current_debug_location
        end
      end

      if @program.has_flag?("wasm32")
        if target_def.is_a?(External) && (wasm_import_module = target_def.wasm_import_module)
          context.fun.add_target_dependent_attribute("wasm-import-name", target_def.real_name)
          context.fun.add_target_dependent_attribute("wasm-import-module", wasm_import_module)
        end

        if is_exported_fun
          context.fun.add_target_dependent_attribute("wasm-export-name", mangled_name)
        end
      end

      LLVMTypedFunction.new(context.fun_type, context.fun)
    end
  end

  def codegen_return(target_def : Def)
    # Check if this def must use the C calling convention and the return
    # value must be either casted or passed by sret
    if target_def.c_calling_convention? && target_def.abi_info?
      return_type = target_def.body.type
      if return_type.proc?
        @last = check_proc_is_not_closure(@last, return_type)
      end

      abi_info = abi_info(target_def)
      abi_ret_type = abi_info.return_type
      if cast = abi_ret_type.cast
        casted_last = pointer_cast @last, cast.pointer
        last = load cast, casted_last
        ret last
        return
      end

      if (attr = abi_ret_type.attr) && attr == LLVM::Attribute::StructRet
        store load(llvm_type(return_type), @last), context.fun.params[0]
        ret
        return
      end
    end

    codegen_return target_def.body.type?
  end

  def codegen_fun_signature(mangled_name, target_def, self_type, is_fun_literal, is_closure)
    if !is_closure && (external = target_def.c_calling_convention?)
      codegen_fun_signature_external(mangled_name, external)
    else
      codegen_fun_signature_non_external(mangled_name, target_def, self_type, is_fun_literal, is_closure)
    end
  end

  def codegen_fun_signature_non_external(mangled_name, target_def, self_type, is_fun_literal, is_closure)
    is_primitive = target_def.body.is_a?(Primitive)

    args = Array(Arg).new(target_def.args.size + 1)

    if !is_fun_literal && self_type.passed_as_self?
      args.push Arg.new("self", type: self_type)
    end

    args.concat target_def.args

    if target_def.uses_block_arg?
      block_arg = target_def.block_arg.not_nil!
      args.push Arg.new(block_arg.name, type: block_arg.type)
    end

    target_def.special_vars.try &.each do |special_var_name|
      args.push Arg.new(special_var_name, type: target_def.vars.not_nil![special_var_name].type)
    end

    # iyi: an iyi function takes and returns a large value through memory
    # (`LLVMTyper#passed_indirectly?`). An `External` keeps the shapes its
    # declaration gives, an LLVM intrinsic's included.
    indirect = !target_def.is_a?(External)

    llvm_args_types = args.map_with_index do |arg, i|
      arg_type = arg.type
      if arg_type.void?
        llvm_arg_type = llvm_context.int8
      elsif indirect && !arg.special_var? && passed_indirectly?(arg_type)
        llvm_arg_type = llvm_context.void_pointer
      else
        llvm_arg_type = llvm_type(arg_type)

        # We need an extra pointer for special vars (they always have an extra pointer)
        if arg.special_var?
          llvm_arg_type = llvm_arg_type.pointer
        end

        # Self is always passed by reference (pointer),
        # even if the type is passed by value (like a struct).
        # In case the body is a Primitive it means it's something like
        # `a = 1; ->a.+(Int32)` in which case we must use a pointer for
        # the first argument (because the closure data is a pointer).
        if i == 0 && !is_fun_literal && self_type.passed_as_self? && (self_type.passed_by_value? || (is_primitive && arg_type.is_a?(PrimitiveType)))
          llvm_arg_type = llvm_arg_type.pointer
        end
      end
      llvm_arg_type
    end

    llvm_return_type = {% if LibLLVM::IS_LT_150 %}
                         llvm_return_type(target_def.type)
                       {% else %}
                         target_def.llvm_intrinsic? ? llvm_intrinsic_return_type(target_def.type) : llvm_return_type(target_def.type)
                       {% end %}

    if is_closure
      llvm_args_types.insert(0, llvm_context.void_pointer)
      offset = 1
    else
      offset = 0
    end

    indirect_return = indirect && passed_indirectly?(target_def.type)
    if indirect_return
      llvm_args_types << llvm_context.void_pointer
      llvm_return_type = llvm_context.void
    end

    setup_context_fun(mangled_name, target_def, llvm_args_types, llvm_return_type)

    # A proc that closes over nothing may be called by C, which reads a narrow result extended.
    if is_fun_literal && !is_closure && (attr = narrow_integer_attribute(target_def.type))
      context.fun.add_attribute(attr, LLVM::AttributeIndex::ReturnIndex)
    end

    if indirect_return
      # The caller's own slot, made for the call: nothing else reaches it.
      return_param = context.fun.params[llvm_args_types.size - 1]
      return_param.name = "return"
      context.fun.add_attribute LLVM::Attribute::NoAlias, llvm_args_types.size
      context.indirect_return = return_param
    end

    if @debug.variables?
      context.fun_debug_params.clear
      if context.fun
        context.add_fun_debug_param(get_debug_type(target_def.type))
        args.each do |arg|
          context.add_fun_debug_param(get_debug_type(arg.type))
        end
      end
    end

    if @single_module && !target_def.is_a?(External)
      context.fun.linkage = LLVM::Linkage::Internal
    end

    args.each_with_index do |arg, i|
      param = context.fun.params[i + offset]
      param.name = arg.name
    end

    args
  end

  def codegen_fun_signature_external(mangled_name, target_def)
    args = target_def.args.dup

    # This is the case where we declared a fun that was not used and now we
    # are defining its body.
    if existing_fun = typed_fun?(@llvm_mod, mangled_name)
      context.fun = existing_fun.func
      context.fun_type = existing_fun.type
      return args
    end

    offset = 0

    abi_info = abi_info(target_def)

    llvm_args_types = Array(LLVM::Type).new(abi_info.arg_types.size)
    abi_info.arg_types.each do |arg_type|
      case arg_type.kind
      in .direct?
        llvm_args_types << (arg_type.cast || arg_type.type)
      in .indirect?
        llvm_args_types << arg_type.type.pointer
      in .ignore?
        # ignore
      end
    end

    ret_type = abi_info.return_type
    llvm_return_type =
      case ret_type.kind
      in .direct?
        ret_type.cast || ret_type.type
      in .indirect?
        offset += 1
        llvm_args_types.insert 0, ret_type.type.pointer
        llvm_context.void
      in .ignore?
        llvm_context.void
      end

    setup_context_fun(mangled_name, target_def, llvm_args_types, llvm_return_type)

    if call_convention = target_def.call_convention
      context.fun.call_convention = call_convention
    end

    if iyi_internalise? && (mangled_name.starts_with?("__crystal_") || mangled_name.starts_with?("__iyi_"))
      # FIXME: macos ld fails to link when the personality fun is internal; it
      # might work with lld so we might want to check the linker?
      #
      # `__iyi_sigreturn` joins the list for the reason `__iyi_fiber_` is on
      # it: inline `asm` names it as a literal string, which no pass can see,
      # so internalising it leaves a symbol with no visible reference and the
      # optimiser strips it. On x86_64 Linux that surfaced as
      # `ld.lld: error: undefined symbol: __iyi_sigreturn`, from the two
      # instructions a signal handler returns through. A reference the
      # compiler cannot read is still a reference.
      #
      # `__iyi_preempt` for a reason of the same kind: its calls are put in
      # after optimisation (`PreemptChecks`), so until then nothing calls
      # it, and internal it was stripped before they were.
      asm_referenced = mangled_name.starts_with?("__iyi_fiber_") ||
                       mangled_name.includes?("sigreturn") ||
                       mangled_name == PREEMPT_NAME
      unless (@program.has_flag?("darwin") && mangled_name.starts_with?(@personality_name)) || asm_referenced
        context.fun.linkage = LLVM::Linkage::Internal
      end
    end

    i = 0
    args.each do |arg|
      param = context.fun.params[i + offset]
      param.name = arg.name

      abi_arg_type = abi_info.arg_types[i]

      if attr = abi_arg_type.attr
        context.fun.add_attribute(attr, i + offset + 1, abi_arg_type.type)
      end

      i += 1 unless abi_arg_type.kind == ABI::ArgKind::Ignore
    end

    # This is for sret, and for a narrow result, which the caller reads extended
    if attr = abi_info.return_type.attr
      if attr == LLVM::Attribute::StructRet
        context.fun.add_attribute(attr, 1, abi_info.return_type.type)
      else
        context.fun.add_attribute(attr, LLVM::AttributeIndex::ReturnIndex)
      end
    end

    args
  end

  def abi_info(external : Def)
    external.abi_info = true

    llvm_args_types = external.args.map { |arg| llvm_c_type(arg.type) }
    llvm_return_type = llvm_c_return_type(external.type)
    info = @abi.abi_info(llvm_args_types, llvm_return_type, !llvm_return_type.void?, llvm_context)
    extend_narrow_integers(info, external)
  end

  def abi_info(external : Def, node : Call)
    llvm_args_types = node.args.map_with_index do |arg, i|
      llvm_c_type((external.args[i]? || arg).type)
    end
    llvm_return_type = llvm_c_return_type(external.type)
    info = @abi.abi_info(llvm_args_types, llvm_return_type, !llvm_return_type.void?, llvm_context)
    extend_narrow_integers(info, external)
  end

  # iyi: `ABI#abi_info` sees LLVM's types, which have no sign: what it says of an integer narrower than an `int` is
  # completed here. A `short` of -7 went to C without its sign above it, and a function clang had compiled, which reads
  # the whole 32 bits, took it for 65529.
  private def extend_narrow_integers(info, external)
    arg_types = info.arg_types.map_with_index do |passed, i|
      arg = external.args[i]?
      arg ? extended(passed, arg.type) : passed
    end
    ABI::FunctionType.new(arg_types, extended(info.return_type, external.type))
  end

  private def extended(passed, type)
    return passed if !passed.kind.direct? || passed.cast || passed.attr

    attr = narrow_integer_attribute(type)
    attr ? ABI::ArgType.direct(passed.type, attr: attr) : passed
  end

  # The attribute that has a number of *type* extended to 32 bits for C, or nil if it needs none.
  def narrow_integer_attribute(type) : LLVM::Attribute?
    type = type.remove_indirection
    type = type.base_type if type.is_a?(EnumType)
    return LLVM::Attribute::ZExt if type.is_a?(BoolType)
    return unless type.is_a?(IntegerType) && type.bytes < 4 && @abi.extends_narrow_integers?

    type.signed? ? LLVM::Attribute::SExt : LLVM::Attribute::ZExt
  end

  def setup_context_fun(mangled_name, target_def, llvm_args_types, llvm_return_type) : Nil
    fun_type = LLVM::Type.function(llvm_args_types, llvm_return_type, target_def.varargs?)
    typed_fun = add_typed_fun(@llvm_mod, mangled_name, fun_type)
    context.fun = typed_fun.func
    context.fun_type = typed_fun.type

    optimize_none = @debug.variables?
    features = target_def.target_features
    cpu = target_def.target_cpu

    if optimize_none || features || cpu
      # Make it a hard boundary, disabling inlining
      context.fun.add_attribute LLVM::Attribute::NoInline

      context.fun.add_attribute LLVM::Attribute::OptimizeNone if optimize_none
      context.fun.add_target_dependent_attribute("target-features", features) if features
      context.fun.add_target_dependent_attribute("target-cpu", cpu) if cpu
    else
      context.fun.add_attribute LLVM::Attribute::AlwaysInline if target_def.always_inline?
      context.fun.add_attribute LLVM::Attribute::NoInline if target_def.no_inline?
    end

    {% unless LibLLVM::IS_LT_130 %}
      case @program.optimization_mode
      when .os? then context.fun.add_attribute LLVM::Attribute::OptimizeForSize
      when .oz? then context.fun.add_attribute LLVM::Attribute::MinSize
      end
    {% end %}

    context.fun.add_attribute LLVM::Attribute::ReturnsTwice if target_def.returns_twice?
    context.fun.add_attribute LLVM::Attribute::Naked if target_def.naked?
    context.fun.add_attribute LLVM::Attribute::NoReturn if target_def.no_returns?
  end

  def setup_closure_vars(target_def, closure_vars, context, closure_type, closure_ptr)
    if context.closure_skip_parent
      parent_context = context.closure_parent_context.not_nil!
      setup_closure_vars(target_def, parent_context.closure_vars.not_nil!, parent_context, closure_type, closure_ptr)
    else
      def_vars = target_def.vars
      closure_vars.each_with_index do |var, i|
        # A closured var in this context might have the same name as
        # a local var in another context, for example if the local var
        # was defined before the closured var. In this case, don't
        # consider the local var as closured.
        def_var = def_vars.try &.[var.name]?
        next if def_var && !def_var.closured?

        # iyi: the contexts are walked from the nearest out, and a name the
        # nearer one already gave is a different variable further out. A
        # block's own `doomed`, captured inside the block, and a `doomed`
        # the enclosing def assigns after the block are two variables with
        # two slots; the def's overwrote the block's here, so the proc read
        # the block's Int32 out of the def's String slot and the compiler
        # died with "BUG: trying to downcast Int32 <- String".
        next if self.context.vars.has_key?(var.name)

        var_ptr = gep(closure_type, closure_ptr, 0, i, var.name)
        if var.iyi_boxed?
          # heap22 C1: the slot holds the address of the variable's cell
          # (`MetaVar#iyi_boxed?`), which debug info does not describe.
          var_ptr = load(llvm_type(var.type).pointer, var_ptr)
          debug_variable_created = false
        elsif context.fun.naked?
          debug_variable_created = false
        else
          var_offset = llvm_typer.offset_of(closure_type, i)
          debug_variable_created = declare_variable(var.name, var.type, closure_ptr, target_def.location, offset: var_offset)
        end
        self.context.vars[var.name] = LLVMVar.new(var_ptr, var.type, debug_variable_created: debug_variable_created)
      end

      if (closure_parent_context = context.closure_parent_context) &&
         (parent_vars = closure_parent_context.closure_vars)
        parent_closure_type = llvm_typer.copy_type(closure_parent_context.closure_type.not_nil!)
        parent_closure_ptr = gep(closure_type, closure_ptr, 0, closure_vars.size, "parent_ptr")
        parent_closure = load(parent_closure_type.pointer, parent_closure_ptr, "parent")
        setup_closure_vars(target_def, parent_vars, closure_parent_context, parent_closure_type, parent_closure)
      elsif closure_self = context.closure_self
        self_index = closure_vars.size + (context.closure_parent_context ? 1 : 0)
        if context.fun.naked?
          debug_variable_created = false
        else
          self_offset = llvm_typer.offset_of(closure_type, self_index)
          debug_variable_created = declare_variable("self", closure_self, closure_ptr, target_def.location, offset: self_offset)
        end
        self_value = gep(closure_type, closure_ptr, 0, self_index, "self")
        self_value = load(llvm_type(closure_self), self_value) unless closure_self.passed_by_value?
        self.context.vars["self"] = LLVMVar.new(self_value, closure_self, true, debug_variable_created: debug_variable_created)
      end
    end
  end

  def create_local_copy_of_fun_args(target_def, self_type, args, is_fun_literal, is_closure)
    offset = is_closure ? 1 : 0

    abi_info = target_def.abi_info? ? abi_info(target_def) : nil
    sret = abi_info && sret?(abi_info)
    offset += 1 if sret

    target_def_vars = target_def.vars
    args.each_with_index do |arg, i|
      param = context.fun.params[i + offset]
      if !is_fun_literal && (i == 0 && self_type.passed_as_self?)
        # here self is already in context.vars
      else
        create_local_copy_of_arg(target_def, target_def_vars, arg, param, i + offset)
      end
    end
  end

  def create_local_copy_of_block_self(self_type, call_args)
    args_base_index = 0
    if self_type.passed_as_self?
      context.vars["self"] = LLVMVar.new(call_args[0], self_type, true)
      args_base_index = 1
    end
    args_base_index
  end

  def create_local_copy_of_block_args(target_def, self_type, call_args, args_base_index)
    target_def.args.each_with_index do |arg, i|
      create_local_copy_of_arg(target_def, target_def.vars, arg, call_args[args_base_index + i], args_base_index + i)
    end
  end

  def create_local_copy_of_arg(target_def, target_def_vars, arg, value, index)
    # An argument name can be "_" in the case of a captured block,
    # and we must ignore these
    return if arg.name == "_"

    target_def_var = target_def_vars.try &.[arg.name]
    location = target_def_var.try(&.location) || target_def.location

    var_type = (target_def_var || arg).type
    return if var_type.void?

    # iyi: a value passed indirectly arrives as a pointer to the caller's
    # bytes (`LLVMTyper#passed_indirectly?`), which is the form `assign`
    # takes it in, and is copied from there into this function's own slot
    # before anything else runs. A block's arguments arrive the same way.
    in_memory = arg.type.passed_by_value? && value.type.kind.pointer?

    if closure_var = context.vars[arg.name]?
      pointer = closure_var.pointer

      if arg.type.passed_by_value? && !in_memory
        # Create an alloca and store it there, so assign works well
        pointer2 = alloca(llvm_type(arg.type))
        store value, pointer2
        value = pointer2
      end
    else
      abi_info = target_def.abi_info? ? abi_info(target_def) : nil
      sret = abi_info && sret?(abi_info)

      # If it's an extern struct on a def that must be codegened with C ABI
      # compatibility, and it's not passed byval, we must cast the value
      if target_def.c_calling_convention? && arg.type.extern? && !context.fun.attributes(index + 1).by_val?
        # ... unless it's passed indirectly (ie. as a pointer to memory allocated by the caller)
        if abi_info.try &.arg_types[index - (sret ? 1 : 0)].kind.indirect?
          value = declare_debug_for_function_argument(arg.name, var_type, index + 1, value, location) unless target_def.naked?
          context.vars[arg.name] = LLVMVar.new(value, var_type)
        else
          pointer = alloca(llvm_type(var_type), arg.name)
          casted_pointer = pointer_cast pointer, value.type.pointer
          store value, casted_pointer
          pointer = declare_debug_for_function_argument(arg.name, var_type, index + 1, pointer, location) unless target_def.naked?
          context.vars[arg.name] = LLVMVar.new(pointer, var_type)
        end
        return
      elsif arg.special_var?
        value = declare_debug_for_function_argument(arg.name, var_type, index + 1, value, location) unless target_def.naked?
        context.vars[arg.name] = LLVMVar.new(value, var_type)
        return
      else
        # If an argument is a Proc inside a C function, we need to cast it to Proc
        fun_proc = var_type.is_a?(ProcInstanceType) && target_def.is_a?(External)

        # We don't need to create a copy of the argument if it's never
        # assigned a value inside the function.
        needs_copy = target_def_var.try &.assigned_to?
        needs_copy ||= fun_proc

        if needs_copy
          pointer = alloca(llvm_type(var_type), arg.name)
          pointer = declare_debug_for_function_argument(arg.name, var_type, index + 1, pointer, location) unless target_def.naked?

          if fun_proc
            fun_ptr = cast_to_void_pointer(value)
            value = make_fun(var_type, fun_ptr, llvm_context.void_pointer.null)
          end

          context.vars[arg.name] = LLVMVar.new(pointer, var_type)

          if arg.type.passed_by_value? && !in_memory && !context.fun.attributes(index + 1).by_val?
            # Create an alloca and store it there, so assign works well
            pointer2 = alloca(llvm_type(arg.type))
            store value, pointer2
            value = pointer2
          end
        else
          if arg.type.passed_by_value? && !context.fun.attributes(index + 1).by_val?
            # For pass-by-value we create an alloca so the value
            # is behind a pointer, as everywhere else
            pointer = alloca(llvm_type(var_type), arg.name)
            if in_memory
              copy_value pointer, value, arg.type, fresh: true
            else
              store value, pointer
            end
            pointer = declare_debug_for_function_argument(arg.name, var_type, index + 1, pointer, location) unless target_def.naked?
            context.vars[arg.name] = LLVMVar.new(pointer, var_type)
            return
          else
            value = declare_debug_for_function_argument(arg.name, var_type, index + 1, value, location) unless target_def.naked?
            context.vars[arg.name] = LLVMVar.new(value, var_type, true)
            return
          end
        end
      end
    end

    assign pointer, var_type, arg.type, value
  end

  def type_module(type)
    return @main_module_info if @single_module

    @types_to_modules[type] ||= begin
      type = type.remove_typedef
      case type
      when Nil, Program, LibType
        type_name = ""
      else
        # iyi: a type whose module's `.iyimod` this build writes is compiled
        # into that module's unit, with the module's other types. A unit
        # that travels carries a private copy of every prelude callee it
        # reaches (`target_def_fun`), and that closure is most of the
        # runtime: `Int32#%` can raise, and `raise` reaches the allocator,
        # the collector and the scheduler. One unit per type copied it once
        # per type, so a module of ten types carried it eleven times
        # (SPEC.md IV.1g). Per module it is copied once, and the artifact
        # defines the same symbols, from the same build.
        instance = type.instance_type
        type_name = (@program.iyi_owner_units[instance]? || instance).to_s
      end

      @modules[type_name] ||= begin
        llvm_context = LLVM::Context.new
        llvm_context.discard_value_names = true if @discard_value_names
        # LLVM::Context.register(llvm_context, type_name)

        llvm_typer = LLVMTyper.new(@program, llvm_context)
        llvm_mod = configure_module(llvm_context.new_module(type_name))
        llvm_builder = new_builder(llvm_context)

        ModuleInfo.new(llvm_mod, llvm_typer, llvm_builder)
      end
    end
  end
end
