require "../syntax/ast"
require "../syntax/visitor"
require "../types"

module Iyi
  # iyi: a declaration the top-level pass met that only a module marked
  # `@[Unsafe]` may write (SPEC.md III.13): an `@[Extern]` struct, an
  # `@[Primitive]` def, a type's `@[Share]` trust. *what* opens the refusal,
  # *hint* says what to write instead, *reason* is what `iyi fix` writes
  # into the mark it inserts.
  record UnsafeSite, node : ASTNode, what : String, hint : String, reason : String

  class Program
    # Every module marked `@[Unsafe("why")]` this compile knows of, by file:
    # the reason. A source mark is recorded when the file is read; an
    # artifact's when it is loaded, since a generic body that travels is
    # typed again here at its module's own locations (SPEC.md IV.1).
    getter iyi_unsafe_files = {} of String => String

    # The marks written in the sources this compile read, by file: what the
    # unneeded-mark warning and the language server's hover point at.
    getter iyi_unsafe_marks = {} of String => Annotation

    getter iyi_unsafe_sites = [] of UnsafeSite

    # The marked modules something in this compile needed the mark for.
    getter iyi_unsafe_used = Set(String).new

    # `Crystal::IYI_UNSAFE_MODULES`'s value (`define_crystal_constants`).
    property iyi_unsafe_modules_literal : StringLiteral?

    # `@[Unsafe("why")]`, first in its file: one reason, a string with
    # something in it, since the reason is what a reader of the module is
    # told about the raw memory it handles.
    def iyi_mark_unsafe_file(mark : Annotation) : Nil
      reason = mark.args.first?.as?(StringLiteral).try(&.value)
      unless mark.args.size == 1 && mark.named_args.nil? && reason && !reason.blank?
        mark.raise "a module's @[Unsafe] says why the module handles raw memory, as one string: " \
                   "`@[Unsafe(\"frames are read straight off the socket buffer\")]` (SPEC.md III.13)"
      end
      return unless file = mark.location.try(&.original_filename)
      @iyi_unsafe_files[file] = reason
      @iyi_unsafe_marks[file] = mark
    end

    # A module marked unsafe by the artifact it arrived as.
    def iyi_mark_unsafe_artifact(source_path : String, reason : String) : Nil
      @iyi_unsafe_files[source_path] = reason unless reason.empty?
    end

    # `@[Unsafe]` anywhere but first in a file: a def's caller contract,
    # `@[Unsafe(call: "index is in 0...size")]`, and nothing else.
    def iyi_check_unsafe_contract(mark : Annotation) : Nil
      contract = mark.named_args.try(&.find { |arg| arg.name == "call" }).try(&.value)
      unless mark.args.empty? && mark.named_args.try(&.size) == 1 && contract.is_a?(StringLiteral) && !contract.value.blank?
        mark.raise "@[Unsafe(\"why\")] marks a module and is the first statement of its file, above its " \
                   "`module` header; on a def it is the promise each caller keeps, " \
                   "`@[Unsafe(call: \"index is in 0...size\")]` (SPEC.md III.13)"
      end
    end

    def iyi_unsafe_site(node : ASTNode, what : String, hint : String, reason : String) : Nil
      @iyi_unsafe_sites << UnsafeSite.new(node, what, hint, reason)
    end

    # The non-std modules of this program marked unsafe, as the runtime's
    # fault message lists them (`Crystal::IYI_UNSAFE_MODULES`).
    def iyi_unsafe_modules_listed : String
      names = @iyi_unsafe_files.keys.compact_map do |file|
        UnsafeCheck.module_label_of(self, file) if iyi_own_unsafe_file?(file)
      end
      names.sort!.uniq!.join(", ")
    end

    # Whether *file* is a module marked unsafe that is not std's or the
    # prelude's: one the program's author, or a dependency's, vouches for.
    # Both sides are read as posix paths, as `iyi_written_in_prelude?`
    # reads them: on Windows the file and the prelude's directory are
    # spelled with `\` and `File::SEPARATOR` is `/`, so nothing was std's,
    # and a spawn reaching `Atomic` was said to reach unsafe code in
    # `src\iyi\atomic.iyi` (bench/spawn_eligible.sh's -f json step, nine
    # notes for seven, on tssh at 046858b9b).
    def iyi_own_unsafe_file?(file : String) : Bool
      return false unless @iyi_unsafe_files.has_key?(file)
      return true unless dir = iyi_prelude_dir
      std_root = "#{::Path[File.dirname(dir)].to_posix}/"
      !::Path[File.expand_path(file)].to_posix.to_s.starts_with?(std_root)
    end

    # The non-std unsafe modules each plain spawn's block reaches, by the
    # place of its `spawn` (`Location#to_s`): a spawn the compiler places
    # in parallel still runs there, since unsafe code is taken at its word,
    # and its note and its hint say so (SPEC.md III.4.15, III.13).
    getter iyi_spawn_unsafe = {} of String => String

    # The notes `--explain-spawn` adds beside a parallel spawn's: the unsafe
    # modules its block reaches.
    def iyi_note_unsafe_spawns : Nil
      return if @iyi_spawn_unsafe.empty?
      level = @warnings.explain_spawn
      return unless level.program? || level.all?
      seen = Set(String).new
      @iyi_spawn_sites.each do |site|
        next unless site.parallel?
        location = site.location.expanded_location || site.location
        next if !level.all? && site.std
        next unless (modules = @iyi_spawn_unsafe[location.to_s]?) && seen.add?(location.to_s)
        @warnings.add_note(location, UnsafeCheck.spawn_reaches(modules))
      end
    end
  end

  # iyi: unsafe code is code in a module that says so (SPEC.md III.13).
  #
  # An operation the compiler does not check - a value whose type is or holds
  # a `Pointer`, `uninitialized`, a `lib` and every call into one, a `fun`,
  # `asm`, `@[Primitive]`, a call to a def whose caller keeps a promise
  # (`@[Unsafe(call: "...")]`), and the trust marks `@[UnsafeReach]` and a
  # type's `@[Share]` - is allowed in a module whose first line is
  # `@[Unsafe("why")]`, and refused in every other `.iyi` file. The check
  # reads the typed program, so a `Pointer` reached through an alias, a
  # generic argument, a block parameter or a method's answer is one, where
  # the syntactic rule this replaces (`PointerFiles`, which marked a file
  # that spelled `Pointer`) saw only the name.
  #
  # It walks every typed def the program reaches, as the code generator
  # does, once each, after typing and before the cleanup, so the language
  # server's compile meets it too. Each def is read on its own, on the
  # walk's threads (`WorkPool`), and what the reads met is merged in the
  # order one thread walking depth first meets it (`#walk`). What the
  # compiler wrote for the person - an array literal's `unsafe_build`, a
  # slice literal's `pointerof`, a definition-site probe's
  # `uninitialized` - is followed for the defs it calls and refused
  # nothing. A def typed with a `Pointer` its caller handed it - a generic
  # instantiated with one, a parameter written without a type - is the
  # caller's raw memory, and the caller's module is the one that has to be
  # marked; a def whose own signature names `Pointer` is its own module's.
  #
  # Off under `--crystal` and in `.cr` files, whose language has no such
  # rule.
  class UnsafeCheck < Visitor
    record Finding, line : Int32, column : Int32, size : Int32, what : String, hint : String, reason : String
    # An unsafe operation a read met, in *file*, a module not marked.
    record Noted, file : String, finding : Finding

    # What reading a def or a root met whose effect the order of the walk
    # decides, in the order met: each def it calls (read, in that order,
    # where the walk first calls it), each spawn whose reach is kept by
    # its place (the last spawn read at a place is the one kept), and each
    # unsafe operation (the first at a module's first place is refused).
    alias Event = Def | Call | Noted
    alias Task = Def | WalkRoot

    @findings = {} of String => Finding
    # The places of each module's unsafe operations, each counted once
    # however many instances of its def were typed.
    getter places = Hash(String, Set({Int32, Int32})).new { |hash, file| hash[file] = Set({Int32, Int32}).new }
    getter walked_defs = Set({String, Int32, Int32}).new
    # The marked modules an operation needed the mark of.
    getter used = Set(String).new
    @pointer = {} of Type => Bool
    # `#pointer_in?`'s: the types whose answer is being worked out, outermost
    # first; the lowest index into them the answer being worked out met; and
    # the types answered false while they met one still being worked out,
    # each with the lowest index it met, until that one is answered.
    @pointer_open = [] of Type
    @pointer_low = Int32::MAX
    @pointer_pending = {} of Type => Int32
    @contracts = {} of Def => String?
    @files = {} of String => Bool
    @headers = {} of String => String?
    # Inside what the compiler wrote: calls are followed, nothing refused.
    @exempt = 0
    # Inside a def typed with a `Pointer` its caller handed it.
    @borrowed = false
    @root : ASTNode?
    # A worker's (`#read`): what the task it reads met, the defs it calls,
    # and whether it ever met an operation or a spawn.
    @events = [] of Event
    @found = [] of Task
    getter? noted = false
    getter? spawned = false

    # *own* is the program's own modules marked unsafe, whose reach each
    # spawn's note names; *worker* reads tasks for a walk, sharing
    # *ancestry* with the walk's other workers (`#contract_of`).
    def initialize(@program : Program, @own = [] of String, @worker = false, @ancestry = Thread::Mutex.new)
      @contracts.compare_by_identity
    end

    def self.run(program : Program, node : ASTNode) : Nil
      return unless program.iyi_prelude?
      new(program).run(node)
    end

    def run(node : ASTNode) : Nil
      @root = node
      @own = @program.iyi_unsafe_files.keys.select { |file| @program.iyi_own_unsafe_file?(file) }
      roots = [WalkRoot.new(node)] of Task
      @program.finished_hooks.each { |hook| roots << WalkRoot.new(hook.node) }
      @program.class_var_initializers.each { |initializer| roots << WalkRoot.new(initializer.node) }
      @program.after_inference_types.each { |type| initializers_of(type, roots) }
      walk(roots)
      check_sites
      @program.iyi_unsafe_used.concat(@used)
      refuse
      warn_unneeded
      @program.iyi_unsafe_modules_literal.try { |literal| literal.value = @program.iyi_unsafe_modules_listed }
    end

    # Reads every root and every def they reach on the walk's threads, each
    # once, and merges what the reads met in the order one thread meets it
    # reading depth first, each def where its first call is: the first
    # unsafe operation at each module's first place, and the reach kept
    # for each spawn's place, are that walk's.
    private def walk(roots : Array(Task)) : Nil
      threads = @program.walk_threads.clamp(1..)
      ancestry = Thread::Mutex.new
      walkers = Array.new(threads) { UnsafeCheck.new(@program, @own, worker: true, ancestry: ancestry) }
      read = WorkPool(Task, Array(Event)).run(roots, threads) { |task, worker| walkers[worker].read(task) }
      walkers.each do |walker|
        @used.concat(walker.used)
        walker.places.each { |file, places| @places[file].concat(places) }
        @walked_defs.concat(walker.walked_defs)
      end
      return unless walkers.any? { |walker| walker.noted? || walker.spawned? }

      reach = nil
      if walkers.any?(&.spawned?)
        spawns = [] of Call
        read.each_value { |events| events.each { |event| spawns << event if event.is_a?(Call) } }
        reach = SpawnReach.new(@program, @own, spawns, threads)
      end
      visited = Set(Def).new.compare_by_identity
      roots.each { |root| replay(read[root], read, visited, reach) }
    end

    private def replay(events : Array(Event), read : Hash(Task, Array(Event)), visited : Set(Def), reach : SpawnReach?) : Nil
      events.each do |event|
        case event
        when Def
          replay(read[event], read, visited, reach) if visited.add?(event)
        when Call
          reach.try &.note(event)
        when Noted
          record(event.file, event.finding)
        end
      end
    end

    # A worker's read of one task: what it met, and the defs it calls. A
    # read that raised may have left `#pointer_in?`'s search half done; the
    # walk is then read again on one thread (`WorkPool.run`), by this
    # worker, so each read starts the search afresh.
    protected def read(task : Task) : {Array(Event), Array(Task)}
      @events = [] of Event
      @found = [] of Task
      @pointer_open.clear
      @pointer_pending.clear
      @pointer_low = Int32::MAX
      case task
      in WalkRoot
        @exempt, @borrowed = 0, false
        task.node.accept self
      in Def
        walk_def(task)
      end
      {@events, @found}
    end

    # --- what the walk visits ---------------------------------------------

    # The defs in the tree are the declarations; their typed instances are
    # reached through the calls that name them.
    def visit(node : Def) : Bool
      node.hook_expansions.try &.each &.accept self
      false
    end

    def visit(node : ClassDef) : Bool
      node.hook_expansions.try &.each &.accept self
      true
    end

    def visit(node : Include | Extend) : Bool
      node.hook_expansions.try &.each &.accept self
      false
    end

    def visit(node : Macro | AnnotationDef | TypeOf) : Bool
      false
    end

    def visit(node : LibDef) : Bool
      note(node, "`lib #{node.name}` declares C functions the compiler does not check", "",
        "declares the C library `#{node.name}`")
      false
    end

    def visit(node : FunDef) : Bool
      note(node, "`fun #{node.name}` is a C function the compiler does not check", "",
        "declares the C function `#{node.name}`")
      node.external?.try(&.body).try &.accept self
      false
    end

    def visit(node : Asm) : Bool
      note(node, "`asm` is machine code the compiler does not check", "", "writes `asm`")
      true
    end

    def visit(node : UninitializedVar) : Bool
      note(node, "`uninitialized #{node.declared_type}` is a value nothing has written, and a reference read from it points anywhere",
        "give it a value, or make it nilable, ", "reads `uninitialized #{node.declared_type}`")
      false
    end

    # A definition-site probe (`DefinitionTyping`): the compiler's own call,
    # with `uninitialized` arguments, that types a def where it is written.
    def visit(node : If) : Bool
      return true unless node.iyi_definition_probe?
      exempt { node.then.accept self }
      false
    end

    # An array literal's expansion builds the array through its buffer.
    def visit(node : ArrayLiteral) : Bool
      node.elements.each &.accept self
      node.expanded.try { |expanded| exempt { expanded.accept self } }
      false
    end

    def visit(node : ExpandableNode) : Bool
      if expanded = node.expanded
        expanded.accept self
        return false
      end
      true
    end

    def visit(node : ProcLiteral) : Bool
      node.def.args.each &.accept self
      node.def.body.accept self
      false
    end

    def visit(node : ProcPointer) : Bool
      if expanded = node.expanded
        expanded.accept self
      else
        node.call?.try &.accept self
      end
      false
    end

    def visit(node : Call) : Bool
      if expanded = node.expanded
        if node.iyi_compiler_expansion?
          exempt { expanded.accept self }
        else
          expanded.accept self
        end
        return false
      end
      pointer_typed(node)
      node.target_defs.try &.each do |target|
        if target.is_a?(External)
          note(node, "`#{target.name}` is a C function the compiler does not check", "",
            "calls the C function `#{target.name}`")
        elsif contract = contract_of(target)
          note(node, "`#{target.owner}##{target.name}` promises \"#{contract}\", and its caller keeps that promise",
            contract_hint(target), "calls `#{target.name}`, whose caller keeps `#{contract}`")
        end
        # heap22: `pinned:` says a crossing's unit runs in the shared heap,
        # which the compiler decides (contract §6); a module that passes it
        # itself takes that on, so it is unsafe code (SPEC.md III.4.19).
        if (call = CleanupTransformer.pinnable_call(target)) && node.named_args.try(&.any?(&.name.==("pinned")))
          note(node, "`pinned:` on `#{call}` runs the block's unit in the shared heap, which the compiler decides",
            "leave `pinned:` out: the compiler pins a crossing that reaches an owning type without `lends:` (SPEC.md III.4.19), ",
            "passes `pinned:` to `#{call}`")
        end
        spawn_met(node) if CleanupTransformer.spawn_def?(target)
      end
      true
    end

    # A plain spawn, whose block's reach of the program's own unsafe
    # modules is kept by its place for its note and its hint
    # (`SpawnReach`), in a program that has such a module.
    private def spawn_met(node : Call) : Nil
      return if @own.empty?
      return unless node.block && (node.name_location || node.location)
      @events << node
      @spawned = true
    end

    # What a spawn's note and hint add when its block reaches unsafe code.
    def self.spawn_reaches(modules : String) : String
      "spawn reaches unsafe code in #{modules}, which the compiler takes at its word (SPEC.md III.13)"
    end

    # The program's own unsafe modules each spawn's block reaches: the
    # files of the block and of every def its calls reach, through each
    # call's targets. Each def's files are read once, on the walk's
    # threads, and what a def reaches is what its strongly connected
    # component of the call graph reaches, settled once, bottom-up
    # (Tarjan). A walk of the whole reach for each spawn was 0.7 s of the
    # check's 1.25 s on compile_native.iyi (debug compiler, Linux).
    class SpawnReach
      # Each own module's bit, by file.
      @bit = {} of String => Int32
      @words : Int32
      @blocks : Hash(Call, WalkRoot)
      @local : Hash(Task, ReachedFiles)
      @reach : Hash(Def, Array(UInt64))
      # Tarjan's: each def's number, the defs whose component is open, and
      # what each open def reaches so far.
      @number : Hash(Def, Int32)
      @open = [] of Def
      @open_bits : Hash(Def, Array(UInt64))

      def initialize(@program : Program, @own : Array(String), spawns : Array(Call), threads : Int32)
        @own.each_with_index { |file, index| @bit[file] = index }
        @words = (@own.size + 63) // 64
        @blocks = Hash(Call, WalkRoot).new.compare_by_identity
        @reach = Hash(Def, Array(UInt64)).new.compare_by_identity
        @number = Hash(Def, Int32).new.compare_by_identity
        @open_bits = Hash(Def, Array(UInt64)).new.compare_by_identity
        roots = [] of Task
        spawns.each do |spawn|
          next if @blocks.has_key?(spawn)
          root = @blocks[spawn] = WalkRoot.new(spawn.block.not_nil!)
          roots << root
        end
        bit, words = @bit, @words
        @local = WorkPool(Task, ReachedFiles).run(roots, threads) do |task, _|
          files = ReachedFiles.new(bit, words)
          case task
          in WalkRoot then task.node.accept files
          in Def      then task.accept_children files
          end
          {files, files.callees}
        end
      end

      # Keeps what the spawn *node*'s block reaches by its place.
      def note(node : Call) : Nil
        block = @local[@blocks[node]]
        bits = block.bits.dup
        block.callees.each { |callee| SpawnReach.join(bits, reach_of(callee.as(Def))) }
        modules = [] of String
        @own.each_with_index do |file, index|
          modules << UnsafeCheck.module_label_of(@program, file) if bits[index // 64].bit(index % 64) == 1
        end
        return if modules.empty?
        location = node.name_location || node.location
        return unless location
        @program.iyi_spawn_unsafe[(location.expanded_location || location).to_s] = modules.sort!.join(", ")
      end

      def self.join(into : Array(UInt64), bits : Array(UInt64)) : Nil
        bits.each_with_index { |word, index| into[index] |= word }
      end

      private def reach_of(target : Def) : Array(UInt64)
        @reach[target]? || begin
          connect(target)
          @reach[target]
        end
      end

      # Tarjan's step from *target*: answers its low number, and settles
      # what every def of its component reaches when it is the root.
      private def connect(target : Def) : Int32
        number = low = @number.size
        @number[target] = number
        @open << target
        local = @local[target]
        bits = @open_bits[target] = local.bits.dup
        local.callees.each do |task|
          callee = task.as(Def)
          if seen = @number[callee]?
            if done = @reach[callee]?
              SpawnReach.join(bits, done)
            else
              low = Math.min(low, seen)
            end
          else
            low = Math.min(low, connect(callee))
            @reach[callee]?.try { |done| SpawnReach.join(bits, done) }
          end
        end
        if low == number
          members = [] of Def
          while member = @open.pop?
            members << member
            break if member.same?(target)
          end
          union = Array(UInt64).new(@words, 0_u64)
          members.each { |member| SpawnReach.join(union, @open_bits.delete(member).not_nil!) }
          members.each { |member| @reach[member] = union }
        end
        low
      end
    end

    # The own unsafe modules one def or block touches itself, by bit, and
    # the targets of its calls.
    class ReachedFiles < Visitor
      getter bits : Array(UInt64)
      getter callees = [] of Task

      def initialize(@bit : Hash(String, Int32), words : Int32)
        @bits = Array(UInt64).new(words, 0_u64)
      end

      private def touch(node : ASTNode) : Nil
        if (location = node.location) && (file = location.expanded_location.try(&.filename)).is_a?(String)
          if index = @bit[file]?
            @bits[index // 64] |= 1_u64 << (index % 64)
          end
        end
      end

      def visit(node : ASTNode) : Bool
        touch(node)
        true
      end

      def visit(node : Call) : Bool
        touch(node)
        node.expanded.try { |expanded| expanded.accept self; return false }
        node.target_defs.try &.each { |target| @callees << target }
        true
      end
    end

    def end_visit(node : Call) : Nil
      return if node.expanded
      node.target_defs.try &.each do |target|
        @events << target
        @found << target
      end
    end

    def visit(node : Var | Arg | InstanceVar | ReadInstanceVar | ClassVar | Global | Cast | NilableCast | PointerOf | Path) : Bool
      pointer_typed(node)
      true
    end

    def visit(node : ASTNode) : Bool
      true
    end

    # --- typed defs ---------------------------------------------------------

    # Reads *target*'s body, a task of the walk's: what it does is its own,
    # whoever called it.
    private def walk_def(target : Def) : Nil
      if (location = target.location) && (file = location.filename).is_a?(String)
        @walked_defs << {file, location.line_number, location.column_number}
      end
      exempt, borrowed = @exempt, @borrowed
      # A definition-site probe's witness (`DefinitionTyping`) implements a
      # trait's requirements with `uninitialized` bodies the compiler wrote,
      # so they are followed and refused nothing, like the probe that calls
      # them: `def area_of(x : Shape) : Int32` over a trait nothing
      # implemented yet was refused for the witness's `uninitialized Int32`.
      @exempt = target.owner?.try(&.to_s.starts_with?(DefinitionTyping::WITNESS_PREFIX)) ? 1 : 0
      @borrowed = borrowed?(target)
      begin
        target.accept_children self
      ensure
        @exempt, @borrowed = exempt, borrowed
      end
    end

    # Whether *target* holds a `Pointer` because its caller handed it one:
    # an instance of a generic whose argument is one, or a parameter whose
    # written type left the choice to the caller - none written, or one of
    # the def's free variables (`forall T`). A parameter whose written type
    # is a `Pointer` however it is spelled - `Pointer(UInt8)`, `UInt8*`, an
    # alias of one - is its own module's raw memory.
    private def borrowed?(target : Def) : Bool
      owner = target.owner?
      if owner.is_a?(GenericInstanceType) && !owner.is_a?(PointerInstanceType)
        return true if owner.type_vars.each_value.any? { |var| var.is_a?(Var) && (type = var.type?) && pointer_in?(type) }
      end
      free = target.free_vars
      target.args.any? do |arg|
        (type = arg.type?) && pointer_in?(type) && caller_chosen?(arg.restriction, free)
      end
    end

    private def caller_chosen?(node : ASTNode?, free : Array(String)?) : Bool
      case node
      when Nil
        true
      when Path
        !!(free && node.names.size == 1 && free.includes?(node.names.first))
      when Generic
        node.type_vars.any? { |var| caller_chosen?(var, free) }
      when Union
        node.types.any? { |type| caller_chosen?(type, free) }
      when ProcNotation
        node.inputs.try(&.any? { |input| caller_chosen?(input, free) }) || (node.output.try { |output| caller_chosen?(output, free) } || false)
      else
        false
      end
    end

    private def initializers_of(type : Type, roots : Array(Task)) : Nil
      case type
      when GenericClassType
        type.each_instantiated_type { |instance| initializers_of(instance, roots) }
      when GenericClassInstanceType, ClassType
        type.instance_vars_initializers.try &.each { |initializer| roots << WalkRoot.new(initializer.value) }
      end
    end

    # --- U1: a value whose type is or holds a Pointer ------------------------

    private def pointer_typed(node : ASTNode) : Nil
      return if @borrowed
      return unless type = node.type?
      return unless pointer_in?(type)
      case node
      when Call
        if node.name == "to_unsafe" && (receiver = node.obj.try(&.type?))
          note(node, "`#{snippet(node)}` answers `#{type}`, raw memory the compiler does not check",
            to_unsafe_hint(receiver), "reads #{article(receiver)} memory through `to_unsafe`")
        else
          note(node, "`#{snippet(node)}` answers `#{type}`, raw memory the compiler does not check", "",
            "handles `#{type}` through `#{node.name}`")
        end
      when PointerOf
        note(node, "`#{snippet(node)}` takes an address, raw memory the compiler does not check", "",
          "takes an address with `pointerof`")
      when Cast, NilableCast
        note(node, "`#{snippet(node)}` casts to `#{type}`, raw memory the compiler does not check", "",
          "casts to `#{type}`")
      when Var, Arg
        note(node, "`#{node.name}` is a `#{type}`, raw memory the compiler does not check", "",
          "holds `#{type}` in `#{node.name}`")
      when InstanceVar, ReadInstanceVar, ClassVar, Global
        note(node, "`#{snippet(node)}` is a `#{type}`, raw memory the compiler does not check", "",
          "keeps `#{type}` in `#{snippet(node)}`")
      else
        note(node, "`#{snippet(node)}` is a `#{type}`, raw memory the compiler does not check", "",
          "handles `#{type}`")
      end
    end

    # Whether a value of *type* is a `Pointer` or holds one where its type
    # says so: a union, a tuple, a proc's parameters or answer, a generic's
    # arguments. A type that keeps one in a field (`Slice`, `Array`) is not:
    # holding one is safe, and only its own module touches the field.
    #
    # A type can hold itself (`alias R = Array(R) | Pointer(Int32)`). The
    # search counts a type whose answer is still being worked out as
    # holding none, which leaves the outermost answer exact, since that
    # type's own search goes on through the rest of what it holds; but it
    # would leave `Array(R)` answering false while `R` is asked. So such a
    # type waits, and takes the answer of the type its cycle comes back to
    # once that one is answered (Tarjan's components): each answer is then
    # the same in whatever order the types are asked, as it has to be, for
    # each walk thread keeps its own and the defs come to each in no fixed
    # order.
    def pointer_in?(type : Type) : Bool
      cached = @pointer[type]?
      return cached unless cached.nil?
      if open = @pointer_open.index { |asked| asked.same?(type) } || @pointer_pending[type]?
        @pointer_low = Math.min(@pointer_low, open)
        return false
      end
      depth = @pointer_open.size
      outer_low, @pointer_low = @pointer_low, Int32::MAX
      @pointer_open << type
      held = holds_pointer?(type)
      @pointer_open.pop
      low = @pointer_low
      if low >= depth
        # The cycles through *type* are all settled here: every type
        # waiting on it holds what it holds.
        @pointer_pending.reject! do |member, met|
          next false if met < depth
          @pointer[member] = held
          true
        end
        @pointer[type] = held
      else
        @pointer_pending.transform_values! { |met| met >= depth ? low : met }
        if held
          @pointer[type] = true
        else
          @pointer_pending[type] = low
        end
      end
      @pointer_low = Math.min(outer_low, low)
      held
    end

    private def holds_pointer?(type : Type) : Bool
      case type
      when PointerInstanceType
        true
      when UnionType
        type.union_types.any? { |member| pointer_in?(member) }
      when TupleInstanceType
        type.tuple_types.any? { |member| pointer_in?(member) }
      when NamedTupleInstanceType
        type.entries.any? { |entry| pointer_in?(entry.type) }
      when ProcInstanceType
        type.arg_types.any? { |arg| pointer_in?(arg) } || pointer_in?(type.return_type)
      when GenericInstanceType
        type.type_vars.each_value.any? { |var| var.is_a?(Var) && (held = var.type?) && pointer_in?(held) }
      when TypeDefType
        pointer_in?(type.typedef)
      when AliasType
        pointer_in?(type.aliased_type)
      else
        false
      end
    end

    # The expression as a message quotes it: one line, and short.
    private def snippet(node : ASTNode) : String
      # `split` on whitespace, not a Regex, which would link pcre2 into
      # the compiler (bench/dependency_floor.sh forbids it).
      text = node.to_s.split.join(' ')
      text.size > 48 ? "#{text[0, 45]}..." : text
    end

    # What reads a value's bytes without its memory: for a string, the
    # checked byte and the read-only view (SPEC.md III.13).
    private def to_unsafe_hint(receiver : Type) : String
      if receiver == @program.string
        "read a byte with `byte_at(i)`, see the bytes with `Bytes.of(text)`, "
      else
        "index it with `[]`, which checks the index, "
      end
    end

    # "a String's", "an Array(Int32)'s".
    private def article(type : Type) : String
      name = type.to_s
      "#{name[0]?.try(&.in?('A', 'E', 'I', 'O', 'U')) ? "an" : "a"} #{name}'s"
    end

    # --- U5: caller contracts ------------------------------------------------

    # The promise a call to *target* makes its caller keep: its own
    # `@[Unsafe(call: "...")]`, or that of the abstract def it implements.
    # Reading the abstract defs walks the owner's ancestors, which makes
    # some of a type's parents and its metaclass the first time they are
    # asked for, so the walk's workers take turns at it.
    def contract_of(target : Def) : String?
      return @contracts[target] if @contracts.has_key?(target)
      @contracts[target] = UnsafeCheck.written_contract(@program, target) ||
                           @ancestry.synchronize { UnsafeCheck.inherited_contract(@program, target) }
    end

    # The promise a call to *target* makes its caller keep, as the language
    # server's hover shows it too: written on *target*, or on the abstract
    # def it implements.
    def self.contract_of(program : Program, target : Def) : String?
      written_contract(program, target) || inherited_contract(program, target)
    end

    def self.inherited_contract(program : Program, target : Def) : String?
      return nil unless owner = target.owner?
      owner.ancestors.each do |ancestor|
        ancestor.defs.try(&.[target.name]?).try &.each do |item|
          next unless item.def.abstract?
          if contract = written_contract(program, item.def)
            return contract
          end
        end
      end
      nil
    end

    def self.written_contract(program : Program, target : Def) : String?
      written = target.annotation(program.unsafe_annotation).try(&.named_args).try(&.find { |arg| arg.name == "call" }).try(&.value)
      written.as?(StringLiteral).try(&.value)
    end

    private def contract_hint(target : Def) : String
      case target.name
      when "unsafe_fetch" then "use `[]`, which checks the index, "
      when "unsafe_put"   then "use `[]=`, which checks the index, "
      else                     ""
      end
    end

    # --- U6 and the declarations the top level met ---------------------------

    private def check_sites : Nil
      @program.iyi_unsafe_sites.each do |site|
        note(site.node, site.what, site.hint, site.reason)
      end
      @program.iyi_reach_claims.each do |claim|
        next unless claim.unsafe?
        note(claim.annotation, "@[UnsafeReach] on `#{claim.label}` is the claim the compiler takes on trust",
          "say @[SafeReach(\"...\")], which the compiler proves, or make the state Share - a `Mutex`, an `Atomic`, a `List` - ",
          "trusts @[UnsafeReach] on `#{claim.label}`")
      end
    end

    # --- recording ----------------------------------------------------------

    private def exempt(&) : Nil
      @exempt += 1
      begin
        yield
      ensure
        @exempt -= 1
      end
    end

    private def note(node : ASTNode, what : String, hint : String, reason : String) : Nil
      return if @exempt > 0
      return if (node.is_a?(Call) || node.is_a?(Path)) && node.iyi_synthetic?
      written = (node.is_a?(Call) ? node.name_location : nil) || node.location
      return unless written
      at = written.expanded_location
      return unless at && (file = at.filename).is_a?(String)
      return unless checked?(file)
      if @program.iyi_unsafe_files.has_key?(file)
        @used << file
        return
      end
      @places[file] << {at.line_number, at.column_number}
      size = written.filename.is_a?(String) && node.is_a?(Call) ? node.name_size : 0
      found = Finding.new(at.line_number, at.column_number, size, what, hint, "#{reason}, line #{at.line_number}")
      if @worker
        @events << Noted.new(file, found)
        @noted = true
      else
        record(file, found)
      end
    end

    # Keeps *found* when it is *file*'s first place so far.
    private def record(file : String, found : Finding) : Nil
      earlier = @findings[file]?
      if earlier.nil? || {found.line, found.column} < {earlier.line, earlier.column}
        @findings[file] = found
      end
    end

    private def checked?(file : String) : Bool
      @files.fetch(file) { @files[file] = Lexer.iyi_source?(file) }
    end

    # Each module with an unsafe operation and no mark, refused at its first
    # such operation, the entry's first, with the mark as the edit.
    private def refuse : Nil
      return if @findings.empty?
      entry = @program.filename
      errors = @findings.keys.sort_by! { |file| {file == entry ? 0 : 1, file} }.map do |file|
        found = @findings[file]
        refusal(file, found, @places[file].size).as(CodeError)
      end
      raise errors.first if errors.size == 1
      raise CodeErrors.new(errors)
    end

    private def refusal(file : String, found : Finding, count : Int32) : TypeException
      header = header_of(file)
      label = UnsafeCheck.module_label_of(@program, file)
      where = header ? "above its `module` header" : "above its first statement"
      more = count > 1 ? " (#{count - 1} more #{count == 2 ? "place in this module does" : "places in this module do"} the same)" : ""
      mark = "if this module handles raw memory, say why #{where}: `@[Unsafe(\"...\")]` (SPEC.md III.13)"
      advice = found.hint.empty? ? "I#{mark[1..]}" : "#{found.hint[0].upcase}#{found.hint[1..]}or, #{mark}"
      message = "#{found.what}, and `#{label}` is not marked unsafe#{more}. #{advice}"
      ex = TypeException.new(message, found.line, found.column, file, found.size)
      if edit = mark_edit(file, found.reason)
        ex.edit_at, ex.suggestion = edit
      end
      ex
    end

    # Where the mark goes and what is written: above the `module` header,
    # or above the first statement of a file without one, by replacing that
    # line's first character with the mark, a line break and itself.
    private def mark_edit(file : String, reason : String) : { {Int32, Int32, Int32}, String }?
      return unless text = source_of(file)
      text.each_line.with_index do |line, index|
        line = line.lchop('\uFEFF') if index == 0
        stripped = line.lstrip
        next if stripped.empty? || stripped.starts_with?('#')
        indent = line.size - stripped.size
        mark = "@[Unsafe(\"#{UnsafeCheck.reason_text(reason)}\")]"
        return { {index + 1, indent + 1, 1}, "#{mark}\n#{line[0, indent]}#{stripped[0]}" }
      end
      nil
    end

    # A reason the compiler writes, as the text of a string literal.
    def self.reason_text(reason : String) : String
      reason.gsub('"', '`').gsub('\\', '/').gsub("\#{", "#(")
    end

    private def source_of(file : String) : String?
      @program.iyi_file_override(file) || (File.read(file) if File.file?(file))
    rescue IO::Error
      nil
    end

    private def header_of(file : String) : String?
      @headers.fetch(file) do
        @headers[file] = source_of(file).try { |text| Compiler.module_header_of(text) }
      end
    end

    # How messages name the module of *file*: its header's path, or the file
    # of a script without one.
    def self.module_label_of(program : Program, file : String) : String
      program.iyi_module_paths[file]? ||
        (File.read(file).try { |text| Compiler.module_header_of(text) } if File.file?(file)) ||
        Iyi.relative_filename(file)
    rescue IO::Error
      Iyi.relative_filename(file)
    end

    # --- the mark nothing needs ----------------------------------------------

    # A marked module that did nothing unsafe in this compile is warned of,
    # when the compile typed every def it declares: a def nothing typed may
    # be the one that needs the mark. A module with a macro conditional is
    # not warned of, since `{% if flag?(:darwin) %}` hides from one target
    # the code another's compile needs the mark for (std/system_roots,
    # whose C calls are darwin's and Windows', was told on Linux to drop it).
    private def warn_unneeded : Nil
      return unless @program.warnings.level.all?
      candidates = @program.iyi_unsafe_marks.keys.reject { |file| @program.iyi_unsafe_used.includes?(file) }
      return if candidates.empty?
      untyped = Set(String).new
      declared = DeclaredDefs.new(candidates.to_set)
      @root.try &.accept(declared)
      declared.defs.each do |(file, line, column)|
        untyped << file unless @walked_defs.includes?({file, line, column})
      end
      candidates.each do |file|
        next if untyped.includes?(file)
        mark = @program.iyi_unsafe_marks[file]
        location = mark.location
        next unless location
        label = UnsafeCheck.module_label_of(@program, file)
        text = source_of(file)
        next if text.nil? || text.includes?("{%")
        line_size = text.lines[location.line_number - 1]?.try(&.size) || 0
        report = TypeException.new("`#{label}` is marked @[Unsafe] and does nothing unsafe: remove the mark, so the " \
                                   "compiler checks this module (SPEC.md III.13)",
          location.line_number, location.column_number, file, line_size - location.column_number + 2)
        report.suggestion = ""
        report.warning = true
        @program.warnings.add_report(report, location)
      end
    end

    # The defs a set of files declares, as {file, line, column}, read off the
    # tree as written: not those a macro wrote, whose bodies are the macro's.
    class DeclaredDefs < Visitor
      getter defs = [] of {String, Int32, Int32}

      def initialize(@files : Set(String))
      end

      def visit(node : Def) : Bool
        if !node.abstract? && (location = node.location) && (file = location.filename).is_a?(String) && @files.includes?(file)
          @defs << {file, location.line_number, location.column_number}
        end
        false
      end

      def visit(node : ExpandableNode) : Bool
        node.expanded.try &.accept self
        false
      end

      def visit(node : Macro | LibDef | FunDef | Call) : Bool
        false
      end

      def visit(node : ASTNode) : Bool
        true
      end
    end
  end
end
