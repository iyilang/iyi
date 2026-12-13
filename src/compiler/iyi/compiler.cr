require "option_parser"
require "file_utils"
require "colorize"
require "crystal/digest/md5"
require "./optimization_mode"
require "./wasm_roots"
require "./release_partition"
require "./preempt_checks"
require "./mod/installer"
require "./stale/encoding"
require "./stale/toolchain"
require "./stale/link"
require "./stale/compiler_env"
require "./stale/roots"
require "./stale/call_path"
require "./stale/machine_key"
require "./stale/check"
{% if flag?(:msvc) %}
  require "./loader"
{% end %}
{% unless flag?(:without_mt) %}
  require "wait_group"
{% end %}

module Iyi
  # This exception describes an error in the compiler.
  # It usually leads to an unsuccessful process exit.
  class CompilerError < Exception
    getter status

    def self.new(message, exit : Command::Exit)
      new message, status: exit.to_i
    end

    def initialize(message, *, @status : Int32 = 1)
      super message
    end
  end

  @[Flags]
  enum Debug
    LineNumbers
    Variables
    Default     = LineNumbers
  end

  enum FramePointers
    Auto
    Always
    NonLeaf
  end

  # Main interface to the compiler.
  #
  # A Compiler parses source code, type checks it and
  # optionally generates an executable.
  class Compiler
    # Read at each use, not once at load: a build daemon's forked child takes
    # its client's environment, and a constant kept the daemon's `CC`, so the
    # daemon linked with its own while the build's record named the client's.
    #
    # Read past the build's recorder. `CC` is the linker's environment
    # (`BuildInputs::CHILD_ENV`): a full recorder holds it whatever the build
    # reads, and a stale one keeps it out of the compiler's fingerprint,
    # where a link is keyed by the toolchain instead.
    def self.default_linker : String
      Crystal::System::Env.get("CC") || {{ env("IYI_CONFIG_CC") || "cc" }}
    end

    def self.msvc_linker : String
      Crystal::System::Env.get("CC") || {{ env("IYI_CONFIG_CC") || "cl.exe" }}
    end

    # A source to the compiler: its filename and source code.
    record Source,
      filename : String,
      code : String

    # The result of a compilation: the program containing all
    # the type and method definitions, and the parsed program
    # as an ASTNode.
    record Result,
      program : Program,
      node : ASTNode

    # If `true`, doesn't generate an executable but instead
    # creates a `.o` file and outputs a command line to link
    # it in the target machine.
    property? cross_compile = false

    # Compiler flags. These will be true when checked in macro
    # code by the `flag?(...)` macro method.
    property flags = [] of String

    # Controls generation of frame pointers.
    property frame_pointers = FramePointers::Auto

    # If `true`, the executable will be generated with debug code
    # that can be understood by `gdb` and `lldb`.
    property debug = Debug::Default

    # If `true`, `.ll` files will be generated in the default cache
    # directory for each generated LLVM module.
    property? dump_ll = false

    # Additional link flags to pass to the linker.
    property link_flags : String?

    # Sets the mcpu. Check LLVM docs to learn about this.
    property mcpu : String?

    # Sets the mattr (features). Check LLVM docs to learn about this.
    property mattr : String?

    # If `false`, color won't be used in output messages.
    #
    # iyi: the colour is off unless a command turns it on, which `Command`
    # does when its output is a terminal. On by default, it reached every
    # compiler made without a command - the language server's, `fix`'s,
    # `check --affected`'s - and the messages they hand on as data carried
    # `\u001b[33;1m (compile-time type is (String | Nil))\u001b[39;22m`.
    property? color = false

    # If `true`, skip cleanup process on semantic analysis.
    property? no_cleanup = false

    # If `true`, no executable will be generated after compilation
    # (useful to type-check a program)
    property? no_codegen = false

    # iyi: whether this build's link is the one the compiler builds itself
    # rather than the one `cc` builds for it, and whether that has already been
    # tried and failed. See `iyi_direct_link_command`.
    @iyi_direct_link = false
    @iyi_link_driver_only = false

    # Maximum number of LLVM modules that are compiled in parallel
    property n_threads : Int32 = {% if Fiber.has_constant?(:ExecutionContext) %}
      Fiber::ExecutionContext.default_workers_count
    {% elsif flag?(:win32) %}
      1
    {% else %}
      8
    {% end %}

    # Default prelude file to use. This ends up adding a
    # `require "prelude"` (or whatever name is set here) to
    # the source file to compile.
    property prelude = "prelude"
    # iyi: true when building with `--crystal`, targeting Crystal's standard library and ABI.
    property? crystal_library = false

    # iyi: directory to write a `.iyimod` per imported module into, or nil
    # (SPEC.md IV.1). Set by `--emit-iyimod`.
    property emit_iyimod : String? = nil

    # iyi: a prepared requirement table (III.7), for a caller that resolved
    # the manifest itself — `iyi mod context` compiles dependencies with the
    # *user's* table, from entries that have no manifest of their own.
    property iyi_mod_table : Array({String, String})? = nil

    # iyi: editor buffers for `iyi lsp`, handed through to the program —
    # see Program#iyi_file_overrides.
    property iyi_file_overrides = {} of String => String

    # iyi: the project root for `iyi lsp` — see Program#iyi_project_root.
    property iyi_project_root : String? = nil

    # iyi: the root the entry file's own header names, if its path ends with
    # it (IV.6 read backwards) — `module calc/parser` in
    # `/p/calc/parser.iyi` is `/p`. Tried *after* the entry's directory, so
    # building a nested module directly resolves its imports the way a build
    # from the root would, and a file whose header happens to end its path
    # does not change what a build that already worked resolves.
    property iyi_header_root : String? = nil

    # iyi: a namespace whose methods this build must define rather than inline.
    #
    # `--emit-iyimod` already says this about iyi modules, and the reason is the
    # same one: a method whose body is a literal is inlined and emits no symbol,
    # which is right for a whole-program build and wrong for one producing code
    # somebody else will call by name. A Crystal shard bound by `tool bind` is
    # that second thing and has no iyi modules to key on, so it says which
    # namespace it is producing.
    property iyi_keep : String? = nil

    # iyi: where `tool bind` writes the boundary it generates (SPEC.md Part V
    # item 12). Not `emit_iyimod`: that one writes this build's own modules and
    # refuses to run under Crystal's library, which is where a shard is read.
    property emit_bind : String? = nil

    # iyi: directory to read a `.iyimod` per imported module from, or nil
    # (SPEC.md IV.1). Set by `--use-iyimod`. An import that finds one there is
    # compiled against it and never opens the module's source, which is R-1's
    # contract and the reason the file exists.
    property use_iyimod : String? = nil

    # iyi: read an artifact only for a module whose source is not there —
    # the language server's order, and nobody else's. See
    # `Program#iyi_prefers_source`.
    property iyi_prefers_source = false

    # iyi: whether a build writing artifacts reads one whose import is
    # compiled from changed source, on the condition that the import hashes
    # as before (`Program#iyi_cuts_off?`). Turned off for the second attempt
    # of a build whose condition failed.
    @iyi_cutoff = true

    # iyi: the broken copies `bench/iyimod_cutoff.sh` proves its cases
    # against, as `IYI_CUTOFF_BROKEN`'s comma-separated words. `1` reads an
    # artifact under the cutoff and checks nothing - not the condition, not
    # the demanded symbols, and a failure is not answered with a second
    # attempt - so a dependent's artifact trusted over an interface change
    # prints the wrong answer or does not build. `keeps` makes none of the
    # calls that compile the artifact's demands
    # (`DefinitionTyping.append_cutoff_keeps`), which `check_iyi_demands`
    # has to catch.
    CUTOFF_BROKEN    = (ENV["IYI_CUTOFF_BROKEN"]? || "").split(',')
    CUTOFF_UNCHECKED = CUTOFF_BROKEN.includes?("1")

    # iyi: an artifact read under early cutoff whose condition failed
    # (`check_iyi_cutoff`), or a build that failed while one was read: the
    # build is made again without the cutoff.
    class CutoffFailed < ::Exception
    end

    # Sets the Optimization mode.
    property optimization_mode = OptimizationMode::O0

    # Sets the code model. Check LLVM docs to learn about this.
    property mcmodel = LLVM::CodeModel::Default

    # If `true`, generates a single LLVM module. By default
    # one LLVM module is created for each type in a program.
    # --release automatically enable this option
    property? single_module = false
    @release_requested = false

    # A `ProgressTracker` object which tracks compilation progress.
    property progress_tracker = ProgressTracker.new

    # Codegen target to use in the compilation.
    # If not set, asks LLVM the default one for the current machine.
    property codegen_target = Config.host_target

    # If `true`, prints the link command line that is performed
    # to create the executable.
    property? verbose = false

    # If `true`, doc comments are attached to types and methods
    # and can later be used to generate API docs.
    property? wants_doc = false

    property stale_drop : Stale::EdgeKind? = nil

    # Warning settings and all detected warnings.
    property warnings = WarningCollection.new

    @[Flags]
    enum EmitTarget
      ASM
      OBJ
      LLVM_BC
      LLVM_IR
    end

    # Can be set to a set of flags to emit other files other
    # than the executable file:
    # * asm: assembly files
    # * llvm-bc: LLVM bitcode
    # * llvm-ir: LLVM IR
    # * obj: object file
    property emit_targets : EmitTarget = EmitTarget::None

    # Base filename to use for `emit` output.
    property emit_base_filename : String?

    # By default the compiler cleans up the default cache directory
    # to keep the most recent 10 directories used. If this is set
    # to `false` that cleanup is not performed.
    property? cleanup = true

    # Default standard output to use in a compilation.
    property stdout : IO = STDOUT

    # Default standard error to use in a compilation.
    property stderr : IO = STDERR

    # Whether to show error trace
    property? show_error_trace = false

    # Whether to link statically
    property? static = false

    property dependency_printer : DependencyPrinter? = nil

    # Program that was created for the last compilation.
    property! program : Program

    # Stale testing properties (S2 pre-listed DISPLAY_ONLY)
    property stale_key : String? = nil
    property stale_accept : String? = nil
    property stale_block : String? = nil
    property stale_dump_elements : String? = nil
    property stale_inputs : String? = nil

    def stale_build? : Bool
      !@stale_key.nil?
    end

    # Compiles the given *source*, with *output_filename* as the name
    # of the generated executable.
    #
    # Raises `Iyi::CodeError` if there's an error in the
    # source code.
    #
    # Raises `InvalidByteSequenceError` if the source code is not
    # valid UTF-8.
    def compile(source : Source | Array(Source), output_filename : String) : Result
      adopt_header_root(source)
      compile_configure_program(source, output_filename) { }
    end

    # iyi: IV.6 read backwards, for every build and not only the server's.
    # A module's path is its file's path, so an entry whose header ends
    # its own path names the project root above both, and `import a/b`
    # from `<root>/x/y.iyi` resolves the way a build from the root would.
    # A tool that knows better has set the root already; an entry whose
    # header and path disagree, or that has none, keeps the entry-dir rule.
    #
    # Asked by the front end alone as well (`top_level_semantic`): it was
    # asked in `compile` only, so `iyi tool dependencies app/main.iyi` and
    # `tool hierarchy` of it answered "can't find module 'app/util'" about
    # the import `run` and `check` of the same file resolve.
    private def adopt_header_root(source : Source | Array(Source)) : Nil
      if @iyi_header_root.nil? && (entry = source.is_a?(Source) ? source : source.first?)
        @iyi_header_root = Compiler.header_root_of(entry.filename, entry.code)
      end
    end

    # iyi: the directory a workspace keeps its artifacts in.
    #
    # One name, probed, because the alternative to one name is a setting
    # every editor has to be told and no agent knows. It is the name the
    # README, the SPEC and every bench in the tree already write, and the
    # verbs that read it — the language server, `check`, `doc`, `mod
    # context` — read a module's artifact only where its source is not
    # there (`Program#iyi_prefers_source`). A build is told with a flag and
    # asks nothing of this.
    ARTIFACT_DIR = "mods"

    def self.workspace_artifacts(root : String) : String?
      candidate = File.join(root, ARTIFACT_DIR)
      Dir.exists?(candidate) ? candidate : nil
    end

    # The module path a file's header declares, or nil: its first line that
    # is neither blank nor a comment, when that line is `module x`. The one
    # reading - the build's root, `iyi doc` and the language server each
    # had their own copy - and past a byte order mark, which the lexer
    # skips and every copy read as part of the line: a file a Windows
    # editor saved with one ran as a script whose imports could not be
    # found, and `iyi doc` said it declared no module. A module's
    # `@[Unsafe("why")]` stands above its header (SPEC.md III.13), so that
    # line is read past as a comment is.
    def self.module_header_of(text : String) : String?
      text.lchop('\uFEFF').each_line do |line|
        line = line.strip
        next if line.empty? || line.starts_with?('#') || unsafe_mark_line?(line)
        return nil unless line.starts_with?("module ")
        module_path = line.lchop("module ").strip
        return nil if module_path.empty? || module_path.includes?(' ')
        return module_path
      end
      nil
    end

    # Whether *line*, stripped, is a module's `@[Unsafe("why")]` mark: one
    # line, the spelling without the `call:` a def's contract takes.
    def self.unsafe_mark_line?(line : String) : Bool
      (line == "@[Unsafe]" || line.starts_with?("@[Unsafe(")) && !line.includes?("call:")
    end

    # The module's overview: every comment line above its `module` line,
    # without the `#` and the one space after it, as the lexer reads a doc
    # comment. A run of blank lines between two of them is one paragraph
    # break, as a `#` line is; blank lines and `#` lines before the first
    # line of text and after the last are dropped, and an annotation line
    # (`@[Unsafe("why")]`) is read past. Empty for a file whose first line of
    # code is not a `module` header.
    #
    # From the text rather than the parsed file, because the parser keeps a
    # doc comment only when it touches a declaration and an overview often
    # does not: std/set's ends in a blank line above `module std/set`. Read
    # as `bench/std_docs.py` (`header_comment`) and the website read it, and
    # whatever the line endings: a CRLF file's overview is the LF file's.
    def self.module_doc_of(text : String) : String
      lines = [] of String
      paragraph = false
      text.lchop('\uFEFF').each_line do |line|
        code = line.lstrip
        if code.starts_with?('#')
          comment = code[1..]
          comment = comment[1..] if comment.starts_with?(' ')
          # A blank line after a `#` line is the same break, not a second one.
          lines << "" if paragraph && !lines.last.empty?
          lines << comment unless lines.empty? && comment.empty?
          paragraph = false
        elsif code.empty?
          paragraph = !lines.empty?
        elsif !code.starts_with?("@[")
          return "" unless code.starts_with?("module ")
          while lines.last?.try(&.empty?)
            lines.pop
          end
          return lines.join('\n')
        end
      end
      ""
    end

    # The root the entry's header names, or nil: `module calc/parser` in
    # `/p/calc/parser.iyi` is `/p`.
    def self.header_root_of(path : String, text : String) : String?
      module_path = module_header_of(text)
      return nil unless module_path
      suffix = "/#{module_path}.iyi"
      # Asked of the posix reading: a module path is posix by grammar (R-1) and
      # a path is the platform's, so on Windows no entry ever ended with its own
      # header — every build fell back to the entry-dir rule and `import
      # shared/helper` from `pkg/eps_test.iyi` could not be found.
      # And asked the way the file system compares: on Windows `APP\main.iyi`
      # is `app/main.iyi`, and a path typed in another case found no root
      # and then no module its header's imports named.
      unless Iyi.path_key(::Path[path].to_posix.to_s).ends_with?(Iyi.path_key(suffix))
        # And asked of the long spelling, which only the file system knows:
        # `APPLIC~1\main.iyi` is `applications_dir\main.iyi`, and an entry
        # reached through the 8.3 name - a CI runner's `RUNNER~1`, a working
        # directory a `cmd` window spelled short - found no root, and `run`,
        # `check` and `test` of it said "can't find module
        # 'applications_dir/util'" where the long spelling printed 42.
        long = Iyi.long_path(File.expand_path(path))
        unless Iyi.path_key(::Path[long].to_posix.to_s).ends_with?(Iyi.path_key(suffix))
          return nil unless header_spelling_same_file?(long, suffix)
        end
        path = long
      end
      root = path[0, path.size - suffix.size]
      root.empty? ? "/" : root
    end

    # Whether *path*, which ends in *suffix* only when case is folded, is the
    # file its root joined to *suffix* opens - on a Mac, asked of the volume.
    # APFS folds case by default but can be formatted not to, so the string
    # cannot say: `iyi run HDR/APP/MAIN.IYI` of a stored `hdr/app/main.iyi`
    # found no root, and its `import app/util` was "can't find module
    # 'app/util'" (macOS 26.6, Apple M2 Pro, the user's machine) where
    # Windows, whose `path_key` folds case, printed 42. Linux volumes are
    # left to the string.
    private def self.header_spelling_same_file?(path : String, suffix : String) : Bool
      {% if flag?(:darwin) %}
        return false unless path.size >= suffix.size
        return false unless path[-suffix.size..].compare(suffix, case_insensitive: true) == 0
        Iyi.same_file?(path[0, path.size - suffix.size] + suffix, path)
      {% else %}
        false
      {% end %}
    end

    # The directory a build of *path* is answered from: the root its header
    # names, or its own directory when the header names none. The manifest
    # is read there, and a workspace keeps `mods` there, for every verb
    # that compiles - a build, `check`, `test`, `mod context`, the language
    # server. The manifest was read beside the entry, so in a project whose
    # `iyi.mod` sits above `greet/`, `iyi run main.iyi` built
    # `greet/greeter.iyi` and `iyi check greet/greeter.iyi` refused it with
    # "no requirement covers 'example.test/user/liba'"; the test beside it
    # "does not build", and `check --affected` said two consumers broke.
    def self.entry_root_of(path : String, text : String) : String
      header_root_of(path, text) || File.dirname(path)
    end

    # Compiles against an already-analysed prelude. This is the same split the
    # fork probe measures (SPEC.md IV.1a): the top-level pass runs over the user
    # file only, and every pass after it runs over both trees, because they walk
    # the prelude for reasons caching its analysis does not remove.
    private def compile_with_preanalysed_prelude(pre : Preanalysed, sources : Array(Source),
                                                 output_filename : String, & : Program -> Nil) : Result
      program = pre.program
      @iyi_link_driver_only = true if stale_build?

      # What the prelude was read from belongs to this build's record too:
      # it was read before this build began, under the analysis's own.
      BuildInputs.current.try &.merge(pre.inputs)

      # The prelude was analysed against a placeholder filename. Adopt this
      # build's, so that anything derived from it — `__temp_` prefixes, error
      # locations — matches what a normal compile would produce.
      program.filename = sources.first.filename

      # And this build's environment where the program holds a copy of it:
      # the predefined constants `CACHE_DIR`, `PATH` and `LIBRARY_PATH`
      # (`define_crystal_constants`) are fixed when a program is made, and
      # this one was made by a daemon from its own environment. A macro
      # reading `CACHE_DIR` in a client's program got the daemon's directory.
      program.adopt_environment_constants

      # And this build's search path, made again here rather than kept. The
      # daemon's held its own `IYI_PATH` entries, so a client with one more
      # entry than the daemon answered `require "extra"` with "can't find
      # file" (the daemon refuses only a path that finds another prelude);
      # and `lib` is resolved against the directory the path was made in, so
      # a shard-using project built from anywhere but the daemon's directory
      # looked for `lib/kemal` beside the daemon. The prelude's files are
      # already in `requires` by their full paths, so none of them is looked
      # up again.
      program.iyi_path = IyiPath.new(codegen_target: program.codegen_target)
      program.compiler = self
      program.progress_tracker = @progress_tracker

      # This path never runs `new_program`, so everything that method decides
      # about a build was decided by whoever analysed the prelude — a
      # `Compiler.new` in a daemon, with none of this build's switches.
      #
      # Most of it is safe by construction: the flags, the target, the
      # optimisation mode, `debug`, `static` and the prelude itself are all in
      # `prelude_cache_key`, so an analysis that differs in any of them is a
      # different analysis. These are the ones that are not, and leaving them
      # was not a degradation but a **silent lie**: `--use-iyimod` was accepted
      # and ignored, and the build compiled every module from source while
      # saying nothing.
      program.iyi_module_dir = @use_iyimod
      program.iyi_prefers_source = @iyi_prefers_source
      program.iyi_wants_object_code = !@no_codegen
      program.iyi_rewrites_artifacts = !@emit_iyimod.nil?
      program.iyi_cuts_off = @iyi_cutoff && !@emit_iyimod.nil?
      # An emitting build parses docs whatever the adopted analysis wanted:
      # the artifact's `Docs` travel per module, and modules are parsed per
      # build — the prelude's own docs are nobody's surface.
      program.wants_doc = true unless @emit_iyimod.nil?
      # The manifest too, for the same reason as `--use-iyimod` above: the
      # analysis was made without this build's directory, and a table it
      # never computed is not one it can be said to have decided against.
      if table = @iyi_mod_table
        program.iyi_mod_table = table
      elsif entry = sources.first?
        begin
          program.iyi_mod_table = Mod::Installer.table_for(Compiler.entry_root_of(entry.filename, entry.code))
        rescue ex : Mod::ModError
          raise Error.new(ex.message)
        end
      end
      program.iyi_root_package = iyi_root_package_of(sources)
      program.warnings = @warnings
      program.iyi_file_overrides = @iyi_file_overrides
      program.iyi_project_root = @iyi_project_root
      program.iyi_header_root = @iyi_header_root
      program.parse_ahead_threads = @n_threads.clamp(..ParseAhead::THREADS)
      program.color = color?
      program.stdout = stdout
      program.show_error_trace = show_error_trace?
      program.crystal_library = crystal_library?
      yield program

      node = @progress_tracker.stage("Parse") do
        nodes = sources.map do |source|
          program.requires.add source.filename
          parse(program, source).as(ASTNode)
        end
        program.normalize(Expressions.from(nodes))
      end

      begin
        iyi_cutoff_guard(program) do
          # Definition typing does not run here: `Program#semantic` calls
          # `DefinitionTyping.append_probes` between these two passes, and this
          # path does not. So an imported artifact's witnesses are not restored.
          # Under `--use-iyimod` a witness the producer numbered stays an
          # unmatchable phantom id, which keeps dispatch but not a trait-valued
          # field's layout, and a carried union or generic match naming one is
          # refused when `semantic_after_top_level` resolves the deferred refs.
          node, processor = program.top_level_semantic(node, processor: pre.processor)
          # A preanalysed prelude was analysed without the entry file, so its module
          # initialisers were spliced at the end of the prelude expressions. Rejoin the
          # prelude's and the entry's module initialisers into a single block placed
          # after the entry's header block (matching whole-program `semantic`).
          node = program.iyi_rejoin_module_initialisers(pre.node, pre.module_inits, node)
          combined = Expressions.from([pre.node, node] of ASTNode)
          DefinitionTyping.append_probes(program, combined)
          node = program.semantic_after_top_level(
            combined, processor,
            cleanup: !no_cleanup?)
        end
      rescue ex : SkipMacroCodeCoverageException
        program.macro_expansion_error_hook.try &.call(ex.cause)
      end

      if iyi_cutoff_guard(program) { stale_check(program, node, sources) }
        return Result.new(program, node)
      end

      prepared = iyi_cutoff_guard(program) { prepare_iyimods program }
      keep_iyi_namespace program

      units = iyi_cutoff_guard(program) { codegen_held program, node, sources, output_filename, prepared }

      @progress_tracker.clear
      print_macro_run_stats(program)
      print_codegen_stats(units)

      Result.new program, node
    end

    # A prelude analysed ahead of a build, for a later compile to adopt instead
    # of analysing it again. The build daemon produces one before forking; the
    # child adopts it, which is where its speed comes from.
    class Preanalysed
      getter program : Program
      getter node : ASTNode
      getter processor : TypeDeclarationProcessor
      getter key : String

      # Every file the prelude pulled in, with the modification time it had when
      # it was read. A daemon outlives edits to its own sources, so serving a
      # build from an analysis of a since-edited prelude is the one way it can
      # be silently, confusingly wrong.
      getter fingerprint : Hash(String, Time)

      # What the analysis read, for the up-to-date record of each build that
      # adopts it.
      getter inputs : BuildInputs
      getter module_inits : Tuple(Array(ASTNode), ASTNode)?

      def initialize(@program, @node, @processor, @key, @inputs, @module_inits = nil)
        @fingerprint = {} of String => Time
        @program.requires.each do |filename|
          if info = File.info?(filename)
            @fingerprint[filename] = info.modification_time
          end
        end
      end

      # Whether the prelude on disk has moved out from under this analysis.
      # Files added since are not detectable from here — a new `require` in an
      # edited file shows up as that file's own mtime changing, which is what
      # actually triggers the reload.
      def stale? : Bool
        @fingerprint.any? do |filename, mtime|
          info = File.info?(filename)
          info.nil? || info.modification_time != mtime
        end
      end
    end

    # Set in the daemon before it forks, adopted by the child. Keyed by
    # `prelude_cache_key`, because a prelude analysed under one set of flags
    # cannot serve a build under another — macros branch on flags.
    class_property preanalysed = {} of String => Preanalysed

    # iyi: what each of this class's switches is to a preanalysed prelude.
    #
    # A cache key is a claim that everything not in it does not matter, and this
    # one was written when the only thing reading it was prelude analysis. Every
    # switch added since had to be checked against it by hand, silently, with
    # nothing enforcing the check — and `--use-iyimod` is what happened when
    # somebody did not: accepted, ignored, and the build compiled every module
    # from source without a word (SPEC.md IV.1d).
    #
    # So the claim is written down and `prelude_cache_key` refuses to compile
    # while any switch is missing from it. Three answers, and a new property has
    # to be given one of them:
    #
    # - it changes what the prelude analyses *to*, so it belongs in the key;
    # - it is the build's own and has to be re-applied to an adopted prelude,
    #   because that path never runs `new_program`;
    # - it reaches neither, which is most of them.
    IN_PRELUDE_KEY = %w(prelude codegen_target optimization_mode debug static wants_doc flags)

    # Re-applied by the adopt path above. `new_program` is what would otherwise
    # have set them, and adoption skips it.
    APPLIED_ON_ADOPT = %w(use_iyimod iyi_prefers_source no_codegen emit_iyimod warnings color stdout show_error_trace iyi_mod_table iyi_file_overrides iyi_project_root iyi_header_root crystal_library iyi_cutoff)
    # Neither, and two of these are judgements rather than facts. `mcpu`,
    # `mattr` and `mcmodel` reach the target machine and the target machine
    # reaches codegen, not analysis — a prelude analysed for one `-mcpu` is the
    # same analysis as for another. `progress_tracker` and `stderr` are where
    # output goes; `new_program` sets the first and the adopt path sets neither,
    # which is visible now rather than merely true.
    OUTSIDE_PRELUDE_ANALYSIS = %w(
      cache_hold cleanup cross_compile dependency_printer dump_ll emit_base_filename
      emit_bind emit_targets frame_pointers iyi_direct_link iyi_keep
      iyi_link_driver_only iyi_link_template_key link_flags mattr mcmodel mcpu n_threads no_cleanup
      program progress_tracker release_requested single_module stale_accept stale_block stale_drop stale_dump_elements
      stale_inputs stale_key stderr target_machine verbose
    )

    # Everything that changes what the prelude analyses *to*. Macros branch on
    # flags, so a build whose key differs cannot adopt a prelude analysed under
    # another one and has to analyse its own.
    def prelude_cache_key : String
      {% begin %}
        {% classified = IN_PRELUDE_KEY + APPLIED_ON_ADOPT + OUTSIDE_PRELUDE_ANALYSIS %}
        {% for ivar in @type.instance_vars %}
          {% unless classified.includes?(ivar.name.stringify) %}
            {% raise "Compiler##{ivar.name} is new, and nothing says what it is to a " +
                     "preanalysed prelude. A daemon serves builds from a key that claims " +
                     "everything not in it does not matter, so say which this is: add it to " +
                     "IN_PRELUDE_KEY, APPLIED_ON_ADOPT or OUTSIDE_PRELUDE_ANALYSIS in " +
                     "compiler.cr (SPEC.md IV.1d)." %}
          {% end %}
        {% end %}
      {% end %}

      String.build do |io|
        io << prelude << '|' << codegen_target << '|' << @optimization_mode << '|'
        io << debug << '|' << static? << '|' << wants_doc? << '|'
        io << @flags.sort.join(',')
      end
    end

    IN_BEHAVIOR_KEY = %w(
      cleanup codegen_target cross_compile crystal_library debug dump_ll
      emit_bind emit_iyimod emit_targets flags frame_pointers iyi_direct_link
      iyi_keep iyi_link_driver_only iyi_prefers_source link_flags mattr mcmodel
      mcpu n_threads no_cleanup no_codegen optimization_mode prelude release_requested single_module
      iyi_cutoff
      static target_machine wants_doc
    )

    LOCATION_ONLY = %w(
      cache_hold
      emit_base_filename iyi_file_overrides iyi_header_root iyi_mod_table
      iyi_link_template_key
      iyi_project_root program use_iyimod
    )

    DISPLAY_ONLY = %w(
      color dependency_printer progress_tracker show_error_trace stale_accept
      stale_block stale_drop stale_dump_elements stale_inputs stale_key stderr stdout verbose warnings
    )

    def behavior_key : Stale::Digest
      {% begin %}
        {% classified = IN_BEHAVIOR_KEY + LOCATION_ONLY + DISPLAY_ONLY %}
        {% for ivar in @type.instance_vars %}
          {% unless classified.includes?(ivar.name.stringify) %}
            {% raise "Compiler##{ivar.name} is new, and nothing says what it is to the " +
                     "behavior key. Say which this is: add it to IN_BEHAVIOR_KEY, " +
                     "LOCATION_ONLY or DISPLAY_ONLY in compiler.cr." %}
          {% end %}
        {% end %}
      {% end %}

      Stale.d("behavior") do |encoder|
        encoder.bool(@cleanup)
        encoder.str(@codegen_target.to_s)
        encoder.bool(@cross_compile)
        encoder.bool(@crystal_library)
        encoder.str(@debug.to_s)
        encoder.bool(@dump_ll)

        if eb = @emit_bind
          encoder.str(eb)
        else
          encoder.absent
        end

        if em = @emit_iyimod
          encoder.str(em)
        else
          encoder.absent
        end

        encoder.uint(@emit_targets.value.to_u64)

        eff_flags = @flags.dup
        eff_flags << "release" if release? && !eff_flags.includes?("release")
        eff_flags << "debug" if !debug.none? && !eff_flags.includes?("debug")
        eff_flags << "static" if static? && !eff_flags.includes?("static")
        eff_flags.sort!
        encoder.list(eff_flags.size) do |enc|
          eff_flags.each { |f| enc.str(f) }
        end

        encoder.str(@frame_pointers.to_s)
        encoder.bool(@iyi_direct_link)

        if ik = @iyi_keep
          encoder.str(ik)
        else
          encoder.absent
        end

        encoder.bool(@iyi_link_driver_only)
        encoder.bool(@iyi_prefers_source)

        if lf = @link_flags
          encoder.str(lf)
        else
          encoder.absent
        end

        if ma = @mattr
          encoder.str(ma)
        else
          encoder.absent
        end

        encoder.str(@mcmodel.to_s)

        if mc = @mcpu
          encoder.str(mc)
        else
          encoder.absent
        end

        if Stale::THREADS_IN_BEHAVIOR
          encoder.int(@n_threads.to_i64)
        else
          encoder.absent
        end

        encoder.bool(@no_cleanup)
        encoder.bool(@no_codegen)
        encoder.str(@optimization_mode.to_s)
        encoder.str(@prelude)
        encoder.bool(@release_requested)
        encoder.bool(@single_module)
        encoder.bool(@static)
        encoder.str(target_machine.triple)
        encoder.bool(@wants_doc)
      end
    end

    def stale_refusals : Array(String)
      refusals = [] of String
      refusals << "refused build mode: --no-cleanup" if @no_cleanup
      refusals << "refused build mode: --emit" unless @emit_targets.none?
      refusals << "refused build mode: --emit-iyimod" if @emit_iyimod
      refusals << "refused build mode: --emit-bind" if @emit_bind
      refusals << "refused build mode: --iyi-keep" if @iyi_keep
      refusals << "refused build mode: --cross-compile" if @cross_compile
      refusals << "refused build mode: --no-codegen" if @no_codegen
      refusals << "refused build mode: IYI_FORK_PROBE" if ENV.has_key?("IYI_FORK_PROBE")
      refusals
    end

    # Analyses the prelude on its own, so a later compile can start from it.
    # The filename is a placeholder: the build that adopts this has its own, and
    # sets it before compiling.
    def preanalyse_prelude : Preanalysed
      inputs = BuildInputs.new(CacheDir.instance.dir)
      held = BuildInputs.current
      BuildInputs.current = inputs
      begin
        program = new_program([Source.new("", "")] of Source)
        location = Location.new(program.filename, 1, 1)
        node = program.normalize(Expressions.new([Require.new(prelude).tap(&.iyi_prelude=(true)).at(location)] of ASTNode))
        node, processor = program.top_level_semantic(node)
      ensure
        BuildInputs.current = held
      end
      @progress_tracker.clear
      Preanalysed.new(program, node, processor, prelude_cache_key, inputs, program.iyi_spliced_module_inits)
    end

    # :ditto:
    #
    # Yields a `Program` instance before compiling.
    def compile_configure_program(source : Source | Array(Source), output_filename : String, & : Program -> Nil) : Result
      source = [source] unless source.is_a?(Array)
      @iyi_link_driver_only = true if stale_build?
      return prelude_fork_probe(source, output_filename) if ENV["IYI_FORK_PROBE"]?

      # iyi: a build that read an artifact under early cutoff and found its
      # condition false is made again, from a program of its own, without
      # the cutoff: what the first attempt read was not the program. Its
      # warnings were about that program, so they go too.
      reports = @warnings.reports.size
      notes = @warnings.notes.size
      begin
        compile_attempt(source, output_filename, adopt: true) { |program| yield program }
      rescue CutoffFailed
        @warnings.reports.pop(@warnings.reports.size - reports)
        @warnings.notes.pop(@warnings.notes.size - notes)
        @iyi_cutoff = false
        compile_attempt(source, output_filename, adopt: false) { |program| yield program }
      end
    end

    private def compile_attempt(source : Array(Source), output_filename : String, adopt : Bool, & : Program -> Nil) : Result
      # iyi: `IYI_WARM=1` — analyse the prelude and adopt it, in one process and
      # **without forking**, printing the two halves.
      #
      # The daemon does three things at once: it analyses a prelude, it keeps
      # it, and it forks a child to use it. When its numbers disappoint there is
      # no way to tell which of the three is at fault, and the answer decides
      # whether the daemon is worth having at all. This removes the fork and
      # leaves the rest, so the two can be priced apart.
      #
      # What it priced: adoption returns essentially the whole prelude analysis,
      # for a program requiring a shard as much as for one that does not, and
      # the fork costs 0.2 to 0.3 s of it (SPEC.md IV.1d). A measurement tool
      # rather than a mode — it analyses the prelude in the foreground, so it is
      # always slower overall than an ordinary build.
      if adopt && ENV["IYI_WARM"]? && !Compiler.preanalysed.has_key?(prelude_cache_key)
        warm = Time.instant
        pre = preanalyse_prelude
        Compiler.preanalysed[pre.key] = pre
        STDERR.puts "[warm] prelude #{warm.elapsed.total_seconds.round(3)}s"
        rest = Time.instant
        result = compile_with_preanalysed_prelude(pre, source, output_filename) { |program| yield program }
        STDERR.puts "[warm] rest    #{rest.elapsed.total_seconds.round(3)}s"
        return result
      end

      if adopt && (pre = Compiler.preanalysed[prelude_cache_key]?)
        return compile_with_preanalysed_prelude(pre, source, output_filename) { |program| yield program }
      end
      program = new_program(source)
      yield program
      node = parse program, source

      begin
        node = iyi_cutoff_guard(program) { program.semantic node, cleanup: !no_cleanup? }
      rescue ex : SkipMacroCodeCoverageException
        program.macro_expansion_error_hook.try &.call(ex.cause)
      end

      if iyi_cutoff_guard(program) { stale_check(program, node, source) }
        return Result.new(program, node)
      end

      prepared = iyi_cutoff_guard(program) { prepare_iyimods program }
      keep_iyi_namespace program

      units = iyi_cutoff_guard(program) { codegen_held program, node, source, output_filename, prepared }

      @progress_tracker.clear
      print_macro_run_stats(program)
      print_codegen_stats(units)
      Prof.report

      Result.new program, node
    end

    # iyi: runs the front end of a build that may have read an artifact
    # under early cutoff. An artifact read on a condition that turns out
    # false may not even type-check against the import it was compiled
    # against — a signature it calls is gone — so any failure while one was
    # read is the cutoff's to answer first, and the build without it says
    # whether the failure is the program's.
    private def iyi_cutoff_guard(program : Program, &)
      yield
    rescue ex : CutoffFailed | SkipMacroCodeCoverageException
      raise ex
    rescue ex
      raise ex if CUTOFF_UNCHECKED || program.iyi_artifact_conditions.empty?
      raise CutoffFailed.new(ex.message, cause: ex)
    end

    # iyi: codegen, and the artifacts that copy objects out of the build's
    # cache directory after it, with the directory held from the moment
    # codegen names it until the last of them is read (`CacheDir#hold`).
    private def codegen_held(program, node, sources, output_filename, prepared)
      units = codegen program, node, sources, output_filename unless @no_codegen

      stale_cross_check(program, sources)

      write_iyimods program, prepared, units
      fill_bind_artifact program, units
      units
    ensure
      @cache_hold.try &.close
      @cache_hold = nil
    end

    @cache_hold : File?

    # iyi: describes a `.iyimod` per imported module (SPEC.md IV.1), when
    # `--emit-iyimod` asked for it. Everything but the object code, which does
    # not exist yet — see `write_iyimods`.
    #
    # Only imported modules. The entry file is a program rather than a
    # dependency, and nothing can import it — III.5 rule 1 puts its initialiser
    # last for the same reason.
    #
    # The file is named after the module path with `/` kept, so `app/greeter`
    # lands at `DIR/app/greeter.iyimod` and the layout mirrors the source tree.
    # IV.6 #6's segment rule is what makes that safe: two module paths cannot
    # collide, so two modules cannot claim one artifact.
    #
    # Run before codegen, because collecting a module's surface is where R-2 is
    # enforced — an exported signature missing a block annotation is refused
    # here. Refusing it after a full codegen and link would make the compiler
    # spend the whole build on a program it had already decided not to write.
    # iyi: `--iyi-keep Kemal`, the same rule `prepare_iyimods` applies to a
    # module it is writing, applied to a namespace named on the command line.
    private def keep_iyi_namespace(program : Program) : Nil
      return unless root = iyi_keep

      type = program.types?.try &.[]?(root)
      return unless type.is_a?(ModuleType)

      program.iyi_fills_boundary = true
      collect_iyi_owners program, type
      program.register_iyi_carried_closure_units(iyi_unit_names(type)) if emit_bind
    end

    private def prepare_iyimods(program : Program) : Array({String, IyiMod::Artifact})?
      return unless dir = emit_iyimod

      flags = program.flags.to_a.sort!

      # Before codegen, because that is what it is for: a method whose body is
      # a literal is inlined and emits no symbol, and this build is producing
      # code somebody else will call by name.
      program.iyi_module_paths.each_value do |module_name|
        if type = program.iyi_module_type(module_name)
          collect_iyi_owners program, type
          program.register_iyi_carried_closure_units(iyi_unit_names(type))
        end
      end

      # iyi: and which of their bodies answer for an open set (SPEC.md III.6).
      #
      # Here, because this is where the owners are known and before the surface
      # below is collected: a body whose machine code enumerates a module's
      # including types is the whole program's answer, so it travels in
      # `MonoBodies` like a block-taking one. Before codegen for the same
      # reason the collection is — the keep file leaves a travelling body
      # alone, so nothing emits a symbol for it.
      @progress_tracker.stage("Open dispatch") do
        OpenTravel.mark program
      end

      prepared = program.iyi_module_paths.map do |filename, module_name|
        # Both hashes, because a dependency may have arrived either way and the
        # edge is keyed on a filename regardless. Asking only the source one
        # left an import read from a `.iyimod` recorded as the path of that
        # file — an edge naming a build's directory layout rather than a
        # module, which the next build cannot resolve.
        #
        # The edges are named here and hashed below: what a dependency compiled
        # in *this* build hashes to is only known once its own artifact has been
        # described (IV.3).
        imports = program.iyi_module_imports[filename]?.try do |dependencies|
          exported = program.iyi_exported_imports[filename]?
          dependencies.map do |dependency|
            name = program.iyi_module_paths[dependency]? ||
                   program.iyi_artifact_modules[dependency]? ||
                   dependency
            IyiMod::ImportEdge.new(name, exported: !exported.nil? && exported.includes?(dependency))
          end
        end

        # First, because collecting the surface is also what records which of
        # its bodies have to travel.
        exports = collect_iyi_exports(program, module_name, filename)
        reopened = collect_iyi_reopened(program, module_name, filename)
        source = File.read(filename)

        artifact = IyiMod::Artifact.new(
          module_name: module_name,
          source_path: filename,
          # Not `Config.description`: that is the multi-line `--version` banner,
          # and this field is compared for equality (IV.5).
          compiler_version: IyiMod.compiler_version,
          target_triple: program.codegen_target.to_s,
          flags: flags,
          imports: imports || [] of IyiMod::ImportEdge,
          usings: program.iyi_usings[filename]? || [] of String,
          exports: exports,
          has_initialiser: program.iyi_module_initialisers.includes?(filename),
          mono_bodies: program.iyi_mono_bodies[filename]? || {} of String => String,
          body_positions: program.iyi_mono_body_positions[filename]? || {} of String => Array(IyiMod::SourcePosition),
          macro_bodies: collect_iyi_macros(program, module_name),
          initialiser: program.iyi_module_initialiser_source[filename]? || "",
          initialiser_positions: program.iyi_module_initialiser_positions[filename]? || [] of IyiMod::SourcePosition,
          requires: program.iyi_module_requires[filename]? || [] of String,
          crystal_library: !program.iyi_prelude?,
          # Always, for a module of iyi's own: the header it was written under
          # desugars to `extend self`, and a consumer reading these
          # declarations back has to get the same module. The field is what
          # says so now — the header a consumer reads them under supplies
          # nothing. See `Artifact#module_extends_self`.
          module_extends_self: true,
          reopened: reopened,
          package_name: program.iyi_module_packages[module_name]? || "",
          # The module's `@[Unsafe("why")]`, so its travelling bodies are
          # allowed in a consumer what they were here (SPEC.md III.13).
          unsafe: program.iyi_unsafe_files[filename]? || "",
          doc: Compiler.module_doc_of(source),
        )

        # What each of its functions reaches of module state, for the walk
        # a consumer's spawn makes into them (SPEC.md III.4.15). Before the
        # hashes, whose interface it is part of. `IYI_SPAWN_BROKEN=reaches`
        # leaves it out: the gate's artifact that does not say.
        unless SPAWN_BROKEN.includes?("reaches")
          artifact.reaches = program.iyi_share_reach.summarise(filename)
        end

        # Here rather than in `write_iyimods`, so that they are taken from the
        # front end alone: an artifact from a `--no-codegen` build and one from
        # a full build describe the same module and have to hash the same, or a
        # build that only typechecks would invalidate what a build that
        # generated code had just written (IV.3).
        artifact.hashes = IyiMod.hashes_for(artifact, source)

        path = File.join(dir, "#{module_name}.iyimod")
        artifact.spawns = collect_iyi_spawns(program, filename)
        artifact.pins = collect_iyi_pins(program, filename)
        note_iyi_spawn_moves(program, path, artifact) unless module_name.includes?('.')

        {path, artifact}
      end

      # Now that every module in this build has been hashed, each edge can say
      # what the module on its far end hashed to — which is what lets the next
      # build ask whether that is still true (IV.3). A dependency that arrived
      # as an artifact is hashed already and was recorded when it was read.
      hashes = {} of String => IyiMod::Hashes
      prepared.each { |(_, artifact)| hashes[artifact.module_name] = artifact.hashes }
      program.iyi_artifact_hashes.each { |name, digests| hashes[name] ||= digests }

      prepared.each do |(_, artifact)|
        artifact.imports = artifact.imports.map do |edge|
          known = hashes[edge.module_name]?
          next edge unless known
          IyiMod::ImportEdge.new(edge.module_name, known.interface, known.implementation, edge.exported)
        end
      end

      check_iyi_cutoff program, hashes
      prepared
    end

    # iyi: the conditions the artifacts read under early cutoff were read on
    # (`Program#iyi_artifact_conditions`), now that every module compiled
    # from source has been hashed: each import that was compiled from its
    # changed source has to hash to what the artifact recorded for it, or
    # the artifact was compiled against a module this build does not have,
    # and the build is made again without the cutoff.
    private def check_iyi_cutoff(program : Program, hashes : Hash(String, IyiMod::Hashes)) : Nil
      return if CUTOFF_UNCHECKED
      program.iyi_artifact_conditions.each do |module_name, edges|
        # Only what was read: a module whose artifact was found fresh while
        # walking the graph, and then not imported, conditions nothing.
        next unless program.iyi_artifact_hashes.has_key?(module_name)
        edges.each do |edge|
          now = hashes[edge.module_name]?
          next if now && now.interface == edge.interface && now.implementation == edge.implementation
          raise CutoffFailed.new("#{module_name}'s artifact was compiled against a \"#{edge.module_name}\" this build does not have")
        end
      end
    end

    # iyi: whether this build's units define every symbol an artifact read
    # under early cutoff calls in a module compiled from source here
    # (`Program#iyi_cutoff_kept`), asked after the IR is made and before
    # LLVM runs. The calls that compile them cover what a written call can
    # reach; a symbol none reaches - a splat's, a dispatch the calls do not
    # make - leaves the artifact calling nothing, and the build is made
    # again without the cutoff rather than failing at the link.
    private def check_iyi_demands(program : Program) : Nil
      return if CUTOFF_UNCHECKED || program.iyi_cutoff_kept.empty?
      defined = Set(String).new
      program.iyi_unit_symbols.each_value { |symbols| defined.concat symbols }
      program.iyi_cutoff_kept.each do |demand|
        next if defined.includes?(demand.symbol)
        raise CutoffFailed.new("an artifact read under early cutoff calls `#{demand.symbol}`, which this build did not compile")
      end
    end

    # iyi: the spawns written in *filename*, as the cleanup placed them, for
    # the artifact's `Spawns` (SPEC.md III.4.16): one record per place, in
    # the order they are written, in parallel only if every instantiation
    # of the def it is in ran it so, with the first reason one did not.
    private def collect_iyi_spawns(program : Program, filename : String) : Array(IyiMod::SpawnRecord)
      by_place = {} of {Int32, Int32} => IyiMod::SpawnRecord
      program.iyi_spawn_sites.each do |site|
        location = site.location.expanded_location || site.location
        next unless location.filename == filename
        key = {location.line_number, location.column_number}
        reason = site.reason || ""
        if known = by_place[key]?
          known = known.copy_with(pinned: true) if site.pinned
          by_place[key] = known
          next unless known.parallel && !site.parallel?
          by_place[key] = known.copy_with(parallel: false, reason: reason)
        else
          by_place[key] = IyiMod::SpawnRecord.new(site.owner, site.digest, key[0], key[1], site.parallel?, site.asked, reason, !site.pinned.nil?)
        end
      end
      by_place.keys.sort!.map { |key| by_place[key] }
    end

    # iyi: the `Unit.new` and `SharedProc.of` calls written in *filename*
    # that the cleanup pinned (heap22), one record per place.
    private def collect_iyi_pins(program : Program, filename : String) : Array(IyiMod::PinRecord)
      by_place = {} of {Int32, Int32} => IyiMod::PinRecord
      program.iyi_pin_sites.each do |site|
        next unless site.location.filename == filename
        key = {site.location.line_number, site.location.column_number}
        by_place[key] ||= IyiMod::PinRecord.new(site.call, key[0], key[1], site.reason)
      end
      by_place.keys.sort!.map { |key| by_place[key] }
    end

    # iyi: a spawn this build placed other than the build that last wrote
    # the module's artifact did (SPEC.md III.4.16), as one note each: the
    # cliff a spawn falls off when a type it captures, declared in a module
    # it imports, stops being Share - a change made elsewhere, and silent
    # until now. Said in both directions, since a spawn that starts running
    # in parallel may start beside its spawner and break an order the code
    # relied on. A spawn is matched by the def it is written in and its
    # block's text, the n-th of those alike, so a spawn whose text was
    # edited is a new one and not a move; one that spelled its placement
    # cannot move. An artifact built under other flags or for another
    # target describes another program, and is not compared.
    private def note_iyi_spawn_moves(program : Program, path : String, artifact : IyiMod::Artifact) : Nil
      return if artifact.spawns.empty? || !File.file?(path) || SPAWN_BROKEN.includes?("moves")
      before = IyiMod.read_spawns(path)
      return unless before
      flags, target, records = before
      return unless flags == artifact.flags && target == artifact.target_triple
      earlier = iyi_spawns_by_name(records)
      iyi_spawns_by_name(artifact.spawns).each do |name, now|
        was = earlier[name]?
        next unless was && !was.asked && !now.asked && was.parallel != now.parallel
        where = now.owner.empty? ? "at #{artifact.module_name}'s top level" : "in `#{now.owner}`"
        location = Location.new(artifact.source_path, now.line, now.column)
        if was.parallel
          program.warnings.add_note(location, "spawn #{where} ran in parallel when #{artifact.module_name} was last built, and stays in its spawner's unit now (SPEC.md III.4.18): #{now.reason}")
        else
          program.warnings.add_note(location, "spawn #{where} stayed in its spawner's unit when #{artifact.module_name} was last built, and runs in parallel now, in a unit of its own: it may start beside its spawner, and `unit: :same` keeps it where it was (SPEC.md III.4.16)")
        end
      end
    end

    # Each record by the name it keeps across builds: the def it is
    # written in, its block's text, and which of those alike it is.
    private def iyi_spawns_by_name(records : Array(IyiMod::SpawnRecord)) : Hash({String, String, Int32}, IyiMod::SpawnRecord)
      seen = Hash({String, String}, Int32).new(0)
      named = {} of {String, String, Int32} => IyiMod::SpawnRecord
      records.each do |record|
        next if record.digest.empty?
        index = seen[{record.owner, record.digest}]
        seen[{record.owner, record.digest}] = index + 1
        named[{record.owner, record.digest, index}] = record
      end
      named
    end

    # iyi: the object code of a namespace `tool bind` wrote a boundary for.
    #
    # `tool bind` runs without codegen — it reads and counts, and the artifact it
    # writes is declarations. The object code is this build's to add: the keep
    # file it generated is what forces every exported method to be emitted, and
    # compiling that file is where the units exist.
    #
    # Per unit rather than as one object, which is the whole point. A keep file
    # compiled with `--emit obj` merges into a single object carrying the whole
    # of Crystal's library with it, and a program can have that library once —
    # link it into a consumer that has none and the shard's state never starts,
    # link it into one that has it and every runtime global is defined twice. An
    # ordinary build leaves one object per type, and the ones this namespace owns
    # carry no runtime at all.
    private def fill_bind_artifact(program : Program, units : Array(CompilationUnit)?) : Nil
      return unless dir = emit_bind
      return unless root = iyi_keep
      return unless units

      type = program.types?.try &.[]?(root)
      return unless type.is_a?(ModuleType)

      names = iyi_unit_names(type)

      path = File.join(dir, "#{Iyi.iyi_module_name(root).gsub('/', '-')}.iyimod")
      return unless File.file?(path)

      artifact = IyiMod.read path
      units_by_name = units.to_h { |unit| {unit.original_name, unit} }
      artifact.object_code = collect_iyi_object_code(names, units_by_name)
      artifact.type_ids = collect_iyi_type_ids(program, names, type)
      artifact.constants = collect_iyi_constants(program, names)
      artifact.regexes = collect_iyi_regexes(program, artifact.constants)
      artifact.class_vars = collect_iyi_unit_class_vars(program, names)
      artifact.match_types = collect_iyi_match_types(program, names)
      artifact.symbol_literals = collect_iyi_symbol_literals(program, names)
      artifact.symbols = collect_iyi_symbols(program, names)
      artifact.libs = collect_iyi_libs(program, names)
      artifact.layouts = collect_iyi_layouts(program, type)
      # Reached only if the keep file compiled, which is the whole of what this
      # says. A boundary whose fill died leaves every declaration on disk and no
      # machine code, and that is not the same thing as having none.
      artifact.filled = true

      add_bind_boundary_imports artifact, dir, path
      IyiMod.write artifact, path

      carried = artifact.object_code.sum { |unit| unit.code.size }
      stdout.puts "filled #{path}: #{artifact.object_code.size} units, " \
                  "#{carried} bytes, #{artifact.type_ids.size} type ids, " \
                  "#{artifact.constants.size} constants"
    end

    # iyi: a boundary this one *numbers* is a boundary this one depends on.
    #
    # A type id is the only place that dependency shows. `Kemal` names no
    # `Radix` type in any declaration and its object code refers to
    # `Array(Radix::Node(...))` — so a consumer that imported `kemal` had never
    # heard of `radix` and could not name what `kemal` numbered.
    #
    # Read from the boundaries sitting beside this one rather than from what
    # `tool bind` knew, because the two are different processes: `tool bind`
    # writes the declarations and this build fills the object code, and only
    # this one knows the type ids.
    private def add_bind_boundary_imports(artifact : IyiMod::Artifact, dir : String,
                                          own : String) : Nil
      edges = artifact.imports.map(&.module_name).to_set
      Dir.glob(Iyi.glob_root(dir).join("*.iyimod")).sort.each do |path|
        next if File.expand_path(path) == File.expand_path(own)

        begin
          other = IyiMod.read path
        rescue
          next
        end
        next if edges.includes?(other.module_name)

        # By whole name, as the *producer* writes it. This was a substring
        # test over the bare declared names, and a bare name is a common word:
        # `DB` declares `Any` and `Kemal` declares `Config`, so every artifact
        # whose object code numbered a `JSON::Any` or a `Log::Configuration`
        # picked up an edge to a shard it had never heard of. `jwt` came out
        # importing eleven boundaries, nine of which it names nothing from,
        # and a program that wanted `jwt` was handed `p_g` — whose own
        # declarations it then could not satisfy, so nothing built at all.
        declared = Set(String).new
        prefix = other.class_root ? "" : other.module_name.split('/').map(&.camelcase).join("::")
        other.exports.types.each { |declaration| collect_bind_declared declaration, prefix, declared }
        next unless artifact.type_ids.any? { |id| type_id_names(id).any? { |name| declared.includes?(name) } }

        # Not if it already points here. Every one of these boundaries was bound
        # in a program that held all of them, so each one's units number the
        # others' instantiations — `Radix`'s number `Result(Kemal::Route)`,
        # which is Kemal's instantiation and not Radix's. Read as a dependency
        # both ways it is a cycle, and an import graph is a DAG (R-1).
        next if other.imports.any? { |edge| edge.module_name == artifact.module_name }

        artifact.imports << IyiMod::ImportEdge.new(other.module_name)
        edges << other.module_name
      end
    end

    # Every name *declared_by* one boundary, qualified the way the program the
    # fill build compiled spells it: a module root's declarations are written
    # under the module (`bin_data` declares `BitField`, which that program
    # calls `BinData::BitField`), a class root's are already absolute.
    private def collect_bind_declared(declaration : IyiMod::TypeDecl, prefix : String,
                                      into : Set(String)) : Nil
      qualified = prefix.empty? ? declaration.name : "#{prefix}::#{declaration.name}"
      into << qualified
      declaration.types.each { |nested| collect_bind_declared nested, qualified, into }
    end

    # The type names inside one type id: `Hash::Entry(String,
    # BinData::BitField)` names three. Every character that cannot be in a
    # name ends one, and a leading `::` is not part of it.
    private def type_id_names(id : String) : Array(String)
      names = [] of String
      from = -1
      id.each_char_with_index do |char, index|
        if char.ascii_alphanumeric? || char == '_' || char == ':'
          from = index if from < 0
        elsif from >= 0
          names << id[from...index].lchop("::")
          from = -1
        end
      end
      names << id[from..].lchop("::") if from >= 0
      names
    end

    # iyi: attaches each module's object code and writes the artifacts.
    #
    # After codegen, because that is when the object files exist. Writing here
    # also says something true: an artifact is written by a build that got all
    # the way through, so a build that failed in codegen leaves the previous
    # artifact in place rather than a newer one describing a program that does
    # not link.
    private def write_iyimods(program : Program, prepared : Array({String, IyiMod::Artifact})?,
                              units : Array(CompilationUnit)?) : Nil
      return unless prepared

      units_by_name = units.try &.to_h { |unit| {unit.original_name, unit} }

      prepared.each do |(path, artifact)|
        # iyi: a package's artifact is III.7 step 5's story — signatures,
        # signing, the registry — and is not written here, because the one
        # this loop would write is hollow: the exports collector keys on the
        # in-package type name and a canonical dotted path reaches nothing.
        # A dotted name is the discriminator IV.6 #6 guarantees: a local
        # module cannot carry one. Skipped loudly enough — an artifact that
        # is absent is a rebuild; one that lies is a debugging session.
        next if artifact.module_name.includes?('.')

        unit_names = iyi_unit_names(program, artifact.module_name)
        artifact.object_code = collect_iyi_object_code(unit_names, units_by_name)

        # The units whose object code actually travelled, which is not the same
        # list. `collect_iyi_object_code` drops a name with no compilation unit
        # behind it or no file on disk, and everything else here was still
        # answering for the whole of `unit_names` — so an artifact could
        # *claim* a symbol it did not carry. `db` claims
        # `*DB::SessionMethods::UnpreparedQuery(DB::Connection+,
        # DB::Statement+)^…#build<String>`, a generic's instantiation whose
        # object file is nobody's, and a consumer reading that claim skipped
        # compiling one of its own: `undefined symbol`, about a method whose
        # body was in the declarations all along.
        #
        # A list of what a module defines is only worth having if it is the
        # list of what it *has*.
        carried = artifact.object_code.map(&.name)
        artifact.type_ids = collect_iyi_type_ids(program, unit_names, program.iyi_module_type(artifact.module_name))
        artifact.constants = collect_iyi_constants(program, unit_names)
        artifact.regexes = collect_iyi_regexes(program, artifact.constants)
        artifact.class_vars = collect_iyi_unit_class_vars(program, unit_names)
        artifact.match_types = collect_iyi_match_types(program, unit_names)
        artifact.symbol_literals = collect_iyi_symbol_literals(program, unit_names)
        artifact.symbols = collect_iyi_symbols(program, carried)
        artifact.libs = collect_iyi_libs(program, unit_names)
        artifact.demands = collect_iyi_demands(program, unit_names)
        # With the object code, because it is about the object code's types:
        # a build that generated none has no lowered types to measure.
        if units
          if module_type = program.iyi_module_type(artifact.module_name)
            artifact.layouts = collect_iyi_layouts(program, module_type)
          end
        end
        artifact.filled = true
        # Said in the file, because the file is what a consumer has: one from
        # a build that generated nothing is refused where a build links
        # (`Artifact#declarations_only`).
        artifact.declarations_only = units.nil?
        IyiMod.write artifact, path
      end
    end

    # iyi: a module's public surface, for the artifact's `Exports` (IV.2).
    #
    # `pub` records a *name* on the module (R-2), so this walks those names and
    # takes the signature of each `def` they resolve to. A name can carry
    # several overloads and each is its own signature.
    #
    # Parameter and return types are the annotations as written. R-2 requires
    # them on anything exported, so an export missing one is not a signature to
    # infer but a rule that was broken somewhere else; it is recorded as `?`
    # rather than guessed at, which keeps that visible in `mod dump` instead of
    # inventing a type the author never wrote.
    private def collect_iyi_exports(program : Program, module_name : String,
                                    filename : String) : IyiMod::Exports
      functions = [] of IyiMod::Signature
      carried_functions = [] of IyiMod::Signature
      types = [] of IyiMod::TypeDecl

      if type = program.iyi_module_type(module_name)
        exported = type.exported_names
        exported.try &.to_a.sort!.each do |name|
          # A name is a function or a type, never both: they share one
          # namespace on the module, which is what makes `pub` a mark on a
          # name rather than on a kind of declaration.
          if signatures = type.defs.try &.[]?(name)
            signatures.each do |item|
              signature = IyiMod.signature(item.def)
              functions << signature
              # A module's own `pub def` that takes a block, or has `forall`
              # parameters, is the consumer's to compile for the same reason,
              # and the module name is the container the far side looks it up
              # under.
              if !item.def.abstract? &&
                 (IyiMod.caller_instantiated?(item.def) || iyi_widened_parameters?(type, item.def) ||
                 IyiMod.answer_travels?(item.def))
                iyi_record_mono_body program, filename, module_name, signature, item.def
              end
            end
          elsif exported_type = type.types?.try &.[]?(name)
            # iyi: a constant is in the same table as a type and is not one.
            # `pub LIMIT = 42` reaches a consumer by being written back into
            # the initialiser, which travels as the module's own source, so
            # there is nothing to declare here.
            types << iyi_type_declaration(program, filename, name, exported_type) unless exported_type.is_a?(Const)
          end
        end

        # And the defs it does not export, for the reason the types below
        # travel: a body that travels calls them. An exported `run` that takes
        # a block is compiled by the consumer, and it may call a `helper` this
        # module kept to itself — a name nobody may reach is still a name the
        # consumer has to typecheck a call against, and a block-taking one is
        # a body it has to compile.
        type.defs.try &.each do |name, items|
          next if exported.try &.includes?(name)
          items.each do |item|
            next if item.def.abstract?
            next if item.def.body.is_a?(Primitive)

            signature = IyiMod.signature(item.def, check_block: false)
            carried_functions << signature
            # A widened one too: an exported body that travels calls it at
            # what it holds, and the consumer keys that call on the
            # declaration (`iyi_widened_parameters?`).
            if IyiMod.caller_instantiated?(item.def) || iyi_widened_parameters?(type, item.def) ||
               IyiMod.answer_travels?(item.def)
              iyi_record_mono_body program, filename, module_name, signature, item.def
            end
          end
        end
        carried_functions.sort_by! &.name

        # And the ones it does not export, which travel as names and layouts
        # rather than as a surface. See `iyi_carried_types`.
        types.concat iyi_carried_types(program, filename, type, exported)
      end

      impls = program.iyi_impls[filename]? || [] of IyiMod::ImplRecord

      # The module's own class variables — the ones owned by the module unit
      # rather than by a type inside it. They belong to no `TypeDecl`, because
      # a module is not one, and a class variable is a global either way.
      module_class_vars = type ? collect_iyi_class_vars(type) : [] of IyiMod::ClassVarDecl

      IyiMod::Exports.new(functions, types, impls, carried_functions, module_class_vars)
    end

    # iyi: what this module added to types it does not own, for
    # `Section::Reopened` — `struct ::Int` in `std/int`, `class ::String`
    # in `std/text`. Twelve std modules are nothing but this, and their
    # artifacts carried nothing: `exports (none)`, `object code (none)`, so
    # a program reading `std/int` from its artifact was told `12.gcd` is an
    # undefined method, which is R-1 broken for every one of them.
    #
    # Every def written in this file on a type outside the module, both
    # sides (`def self.` is on the metaclass), declared under the type's
    # absolute name so the consumer reopens the same one. Every body
    # travels: the machine code sits in the *owner's* unit — `Int32`'s —
    # which is the prelude's and not this module's to ship, so the consumer
    # compiles it the way it compiles a block-taking def (IV.1g). An impl's
    # methods are not here; they travel in the impl record.
    #
    # R-2's type rule is not asked of them, for the reason `iyi_carried_methods`
    # gives: the rule is "nothing can be recovered from a body that stays
    # behind", and these bodies do not stay behind. `Tuple#first` answers
    # `T[0]`, which no annotation can say and no consumer needs said.
    private def collect_iyi_reopened(program : Program, module_name : String,
                                     filename : String) : Array(IyiMod::TypeDecl)
      declarations = [] of IyiMod::TypeDecl
      own = program.iyi_module_type(module_name)
      own_prefix = own ? "#{own}::" : ""

      iyi_each_named_type(program) do |type|
        next if own && (type == own || type.to_s.starts_with?(own_prefix))
        next if type.is_a?(MetaclassType) || type.is_a?(GenericInstanceType)

        methods = [] of IyiMod::Signature
        # Without the type arguments: the header carries them itself.
        container = "::#{type.to_s(generic_args: false)}"

        # A name outside the module's namespace is usually a type somebody
        # else declared and this file added methods to. Sometimes it is a
        # type this file *declares* at an absolute name — `struct
        # ::BitArray` is the whole of `std/bit_array`, and `class ::File`
        # holds an `enum Type` nobody else wrote — and then the methods are
        # not the whole of what has to travel: what the consumer cannot
        # infer is the *state*. `can't infer the type of instance variable
        # '@size' of BitArray`, and `enum ::File::Type must have at least
        # one member`.
        #
        # Told apart by where it is declared. A type reopened here has
        # locations in the file that declared it as well; one declared here
        # has this file and nothing else.
        #
        # State only, and not the rest of a declaration. A primitive is
        # reopened by `std/float` and `std/int` and has no location of its
        # own either, so it reads as declared here — and it has no field to
        # carry, which is what makes the narrow question the safe one. Ask
        # the wide one and `struct ::Float32` arrives with the prelude's
        # methods and macros attached.
        declared_here = iyi_declared_here?(type, filename)
        if declared_here && type.is_a?(EnumType)
          declarations << iyi_enum_declaration(program, filename, type, container, "", container,
            travels: true)
          next
        end
        # Whether this file writes the type down at all. A def that uses
        # `{{@type}}` is copied onto each subclass a call reaches, and the copy
        # keeps the location of the def it was copied from, so the producing
        # program's own `class User < Model` gave kit/lib a `User#type_name`
        # located in kit/lib. Carried, `class ::Main::User` ended up in the
        # library's artifact: the same program built from it was refused with
        # `superclass mismatch for class Main::User`, and a consumer with a
        # `struct User` of its own with `User is not a struct, it's a class`.
        named_here = type.locations.try &.any? { |location| location.original_read_from == filename }
        {type, type.metaclass}.each do |side|
          side.as?(ModuleType).try &.defs.try &.each_value do |items|
            items.each do |item|
              a_def = item.def
              # `original_filename`, through the macro: the integer tower is
              # written once as `{% for %}` over eleven types, and a def a
              # macro wrote is located in its expansion, not in the file.
              next unless a_def.location.try(&.original_read_from) == filename
              next if a_def.iyi_from_impl? || a_def.new? || a_def.abstract?
              next if a_def.macro_def? && !named_here
              # The compiler's instructions are not this module's to describe;
              # the ones it wrote `@[Primitive]` above are. `std/float` writes
              # the whole matrix for `::Float32` this way.
              primitive = a_def.body.is_a?(Primitive)
              next if primitive && !iyi_primitive_written?(a_def)
              signature = IyiMod.signature(a_def, check_block: false)
              methods << signature
              # An instruction has no body to carry — it *is* the body — and
              # the annotation travelling on the signature is what makes the
              # consumer's copy the same instruction.
              iyi_record_mono_body program, filename, container, signature, a_def unless primitive
            end
          end
        end
        # And what this module *included* into a type it does not own, which
        # is the whole of what some of them do. `std/colorize` writes `class
        # ::Object; include ObjectExtensions; end` and nothing else outside
        # its own namespace, so read for defs alone it added nothing to
        # `::Object` and the consumer was told `undefined method 'colorize'
        # for String`.
        #
        # This module's own modules only. A foreign type's other ancestors
        # are the prelude's or another module's, and either way they arrive
        # with the type; an include under this module's namespace could not
        # have been written anywhere but here.
        included = own ? iyi_included_modules(type).select(&.lchop("::").starts_with?(own_prefix)) : [] of String
        # The fields of a type this file declares under a foreign name.
        # Nothing else on this side carries a field: a type the module does
        # not own arrives with its own, and one it owns is declared in the
        # exported or the carried section. `::BitArray` is neither.
        #
        # The ones written *here*, which is narrower than the type's. A
        # `StaticArray(T, N)` has a `@buffer` its own compiler makes and
        # refuses to be given — "can't declare instance variables in
        # StaticArray(T, N)" — and it reads as declared here for the reason
        # a primitive does: the file that reopens it is the only file that
        # mentions it.
        fields = declared_here ? iyi_fields_written_in(type, filename) : [] of {String, String, String}
        # Whoever declared the type. A class variable is a global, its
        # global is defined in the build that compiled it, and the methods
        # that read it travel as machine code naming it — so a `@@temp_counter
        # = 1000_u64` written on a reopened `::File` is this module's to
        # carry however little of `::File` is.
        class_vars = iyi_class_vars_written_in(type, filename)
        # And the macros written here on it, which are its surface as its
        # methods are: `std/static_array` writes `macro [](*args)` on
        # `::StaticArray`, and neither a consumer of the artifact nor `iyi
        # doc` had it.
        macros = iyi_macros_on(type, filename)
        next if methods.empty? && included.empty? && fields.empty? && class_vars.empty? && macros.empty?
        methods.sort_by! &.name

        # `Tuple` and `NamedTuple` describe themselves as "tuple" and "named
        # tuple", which are not keywords; reopened, they are structs.
        kind = type.type_desc
        kind = "struct" if kind == "tuple" || kind == "named tuple"
        declarations << IyiMod::TypeDecl.new(
          name: container,
          kind: kind,
          type_parameters: iyi_type_parameters(type),
          assoc_types: [] of String,
          supertraits: [] of String,
          fields: fields,
          class_vars: class_vars,
          methods: methods,
          visibility: "",
          includes: included,
          usings: iyi_type_usings(program, type, filename),
          types: [] of IyiMod::TypeDecl,
          macros: macros,
        )
      end
      declarations.sort_by! &.name
    end

    # iyi: whether *type* was declared in this file and nowhere else.
    #
    # A type this module reopens has locations in the file that declared it
    # as well as here, and one the compiler built in has none — so "every
    # location is this file" is the question, and both of those answer no.
    private def iyi_declared_here?(type : Type, filename : String) : Bool
      locations = type.locations
      return false if locations.nil? || locations.empty?
      locations.all? { |location| location.original_read_from == filename }
    end

    # iyi: the imports' names written inside *type*'s own body, as the
    # file wrote them (SPEC.md R-2b).
    #
    # For a type reopened under a foreign name, which is the one place they
    # have to travel: the unit's own imports do not reach inside `class
    # ::File`, so `src/std/file.iyi` writes a second one there, and a
    # consumer reading the reopened section without it said `undefined
    # constant Path`.
    #
    # Only directives naming a module this file imports. A foreign type is
    # reopened by whoever likes — `::Object` by four std modules — and they
    # all share one type, so its list of imported names is every reopener's together.
    # Carrying another module's would write a directive for a module this
    # artifact never imported.
    private def iyi_type_usings(program : Program, type : Type,
                                filename : String) : Array(String)
      directives = type.using_modules?
      return [] of String unless directives
      imported = program.iyi_module_imports[filename]?.try do |dependencies|
        dependencies.compact_map { |dependency| program.iyi_module_paths[dependency]? }.to_set
      end
      return [] of String unless imported

      names = [] of String
      directives.each do |directive|
        path = iyi_module_path_of(directive.type)
        next unless imported.includes?(path)
        selected = directive.names
        written = selected ? "#{path}::{#{selected.join(", ")}}" : path
        names << written unless names.includes?(written)
      end
      names
    end

    # iyi: the module path a module type was declared under — `Std::Path` is
    # `std/path`, which is how an import names it.
    private def iyi_module_path_of(type : Type) : String
      type.to_s.split("::").map(&.underscore).join('/')
    end

    # Every named type the program has, depth first, `Program` itself aside.
    private def iyi_each_named_type(program : Program, &block : Type ->) : Nil
      walk = uninitialized Proc(Type, Nil)
      walk = ->(type : Type) do
        type.types?.try &.each_value do |nested|
          next if nested.is_a?(Const) || nested.is_a?(AliasType)
          block.call(nested)
          walk.call(nested)
        end
      end
      walk.call(program)
    end

    # iyi: a generic type's parameters, with the splat one marked.
    #
    # `*T` and `T` are different declarations, and the parser says so:
    # `struct ::Tuple(T)` is "type var must be *T, not T". `Tuple` and
    # `NamedTuple` are the two the prelude declares that way and both are
    # reopened by `src/std`, so `std/tuple` and `std/named_tuple` could not
    # be consumed as artifacts at all.
    #
    # Written into the list rather than carried beside it, which is the
    # convention `Signature#parameters` already uses for a def's splat: the
    # renderer joins these verbatim, so the marker is the text.
    private def iyi_type_parameters(type : Type) : Array(String)
      generic = type.as?(GenericType)
      return [] of String unless generic
      splat = generic.splat_index
      generic.type_vars.map_with_index do |name, index|
        index == splat ? "*#{name}" : name
      end
    end

    # iyi: the machine code for a module's own definitions, for `ObjectCode`
    # (IV.1). Empty on a `--no-codegen` build, which generated none.
    #
    # Codegen emits one LLVM module — and so one object file — per owner type,
    # except that a build writing artifacts puts every type a module declares
    # in the module's own unit (`Program#iyi_owner_units`), and the split is a
    # partition: measured on the Kemal port, no symbol is defined by two of its
    # 23 units. So a module's own code is a set of whole object files,
    # identified by naming the module type and the types it declares and taking
    # the unit of each that has one. A generic type contributes one unit per
    # instantiation, and a module's own `pub def`s are owned by the module type
    # itself, which is why that is in the set alongside the types under it.
    #
    # A module's bodies also instantiate *prelude* generics at its own types —
    # `Array(Kemal::Router::Router::RouteDefinition)` — and that unit is named
    # after `Array`, not after anything the module declares, so it is not here.
    # It does not have to be: a callee the emitting module does not own is
    # copied into the module's own unit with internal linkage, and a generic's
    # instantiated methods are callees like any other. What the copy leaves
    # behind is the type id it refers to, which is what `type_ids` carries.
    #
    # What is here is what the *consuming build* reached, not the module's
    # whole surface. Codegen is demand-driven, so `app/greeter`'s artifact
    # carries `polite` and not `title`, because `modules.iyi` calls one and not
    # the other. That is `--emit-iyimod` living inside an ordinary build: a
    # module compiled on its own would instantiate every exported def at the
    # signature R-2 makes it write down, and it is exactly the command that
    # cannot precede the artifact it produces.
    #
    # The sharp edge of that, because it links rather than refusing: a
    # parameter whose declared type is *wider* than the argument this build
    # passed is compiled at the argument's type, and the consumer - which
    # reads the declaration and widens the call to it, `iyi_artifact_arg_types`
    # - asks the linker for a symbol nobody emitted. Eight lines reproduce it:
    # `pub class Crate` with `property? note : String | Nil` in one module and
    # `crate.note = "hi"` in another emits `Crate#note=<String>` and links
    # against `Crate#note=<(String | Nil)>`. What the keep file does for
    # `iyi bind` - name every declared signature so the fill build compiles
    # it - is what this needs and does not have.
    private def collect_iyi_object_code(unit_names : Array(String),
                                        units_by_name : Hash(String, CompilationUnit)?) : Array(IyiMod::ObjectUnit)
      code = [] of IyiMod::ObjectUnit
      return code unless units_by_name

      unit_names.each do |name|
        next unless unit = units_by_name[name]?
        path = unit.object_name
        next unless File.file?(path)
        code << IyiMod::ObjectUnit.new(name, File.open(path, "rb", &.getb_to_end))
      end
      code
    end

    # The names of the units a module's object code is made of: the module type
    # itself, where its own `pub def`s are owned, and every non-generic type
    # declared under it.
    private def iyi_unit_names(program : Program, module_name : String) : Array(String)
      names = [] of String
      return names unless type = program.iyi_module_type(module_name)

      iyi_unit_names(type)
    end

    private def iyi_unit_names(type : ModuleType) : Array(String)
      names = [type.to_s] of String
      collect_iyi_unit_names type, names
      names.sort!.uniq!
      names
    end

    # iyi: the types the module's object code refers to a type id of, by name,
    # for `TypeIds` (SPEC.md IV.1g).
    #
    # A type id is resolved by the linker from a definition in the consuming
    # program's `_main`, which is what lets one build's object file be linked
    # by another's — and a program defines an id for every type it *has*. The
    # types a module's own code numbers need not be among them:
    # `Array(Item)` exists in the producing build because of a body that stays
    # behind, and nothing the consumer reads would ever create it. So the name
    # travels and the consumer instantiates it.
    #
    # **Every one of them**, and the filters this used to have were each wrong
    # for a different reason.
    #
    # A **generic instance** may not exist in the consumer at all: `Array(Item)`
    # is in the producing build because of a body that stayed behind, and
    # nothing the consumer reads would create it. Naming it is what creates it.
    #
    # An **enum or a module** exists and is still unnumbered. Ids are handed out
    # by walking `Object`'s subclasses, and that walk reaches neither — both
    # take an id from the first code that asks for one, so a consumer whose own
    # code never mentions `Regex::MatchOptions` or `Backtracer::Backtrace::Parser`
    # numbers them nowhere and defines no id global.
    #
    # And a plain **class** was left out on the reasoning that the consumer has
    # it already — which is true only if the consumer *imports the module that
    # declares it*, and that import edge is derived from this very list.
    # `Kemal` numbers `ExceptionPage::Styles`, the name was filtered out here,
    # so no edge was added, so the consumer never read `exception_page` and
    # never had the class. The list is the dependency, so it has to be whole.
    #
    # The cost is a longer list — `Kemal` goes from 303 names to 642 — and a
    # name is a string.
    private def collect_iyi_type_ids(program : Program, unit_names : Array(String), module_type : ModuleType?) : Array(String)
      names = Set(String).new
      unit_names.each do |unit_name|
        program.iyi_unit_type_ids[unit_name]?.try &.each do |type|
          # A metaclass is numbered with its instance type, so instantiating
          # the one defines both. `Array(Item).class:type_id` was the first of
          # the two undefined symbols and the one that reads as a different
          # problem.
          instance = type.instance_type
          names << instance.to_s
        end
      end

      # A witness can affect a trait-valued field's ABI even when no carried
      # instruction numbers it. Walk the module's declarations directly: unit
      # names also include virtual types and are not a source-type lookup API.
      if module_type
        collect_iyi_witness_type_ids(program, module_type, names)
      end

      # Sorted, because a set's order is not a fact about the module and an
      # artifact that changed between two identical builds would defeat IV.3.
      names.to_a.sort!
    end

    private def collect_iyi_witness_type_ids(program : Program, owner : ModuleType, names : Set(String)) : Nil
      owner.types?.try &.each_value do |declared|
        if declared.is_a?(TraitType)
          witness = DefinitionTyping.witness_name(declared)
          names << witness if program.types?.try(&.has_key?(witness))
        end
        if declared.is_a?(ModuleType)
          collect_iyi_witness_type_ids(program, declared, names)
        end
      end
    end

    # iyi: the constants the module's object code reads, by name, for
    # `Constants` (SPEC.md IV.1g).
    #
    # A constant is initialised where something reads it — `codegen_assign`
    # asks `const.used?` — and the reader on the far side of an artifact is
    # machine code the consumer never analysed. So the names travel and the
    # consumer marks them used; the initialiser that assigns them is already in
    # the module's own top level and already runs in III.5's order.
    private def collect_iyi_constants(program : Program, unit_names : Array(String)) : Array(String)
      names = Set(String).new
      unit_names.each do |unit_name|
        program.iyi_unit_constants[unit_name]?.try &.each { |const| names << const.to_s }
      end
      names.to_a.sort!
    end

    # iyi: the symbols the module's object code defines, for `Symbols` (SPEC.md
    # IV.1g).
    #
    # What a consumer needs in order to know what it has to compile for itself,
    # and the one thing no rule about the *shape* of a def gets right: an
    # artifact defines more than it declares and less than its types suggest.
    private def collect_iyi_symbols(program : Program,
                                    unit_names : Array(String)) : Array(String)
      names = Set(String).new
      unit_names.each do |unit_name|
        program.iyi_unit_symbols[unit_name]?.try &.each { |symbol| names << symbol }
      end
      names.to_a.sort!
    end

    # iyi: the symbols the module's object code reads the value of, by name,
    # for `SymbolLiterals` (SPEC.md IV.1g). `collect_iyi_type_ids`' question
    # asked of a symbol, and sorted for the same reason.
    private def collect_iyi_symbol_literals(program : Program,
                                            unit_names : Array(String)) : Array(String)
      names = Set(String).new
      unit_names.each do |unit_name|
        program.iyi_unit_symbol_literals[unit_name]?.try &.each { |name| names << name }
      end
      names.to_a.sort!
    end

    # iyi: the `lib`s the module's object code calls into, by name, for `Libs`
    # (SPEC.md IV.1g).
    #
    # `Requires` says what the consumer has to have compiled and this says what
    # it has to have linked against. The consumer cannot work the second out
    # from the first: it has the `lib` and its `@[Link]` from the replayed
    # require, and drops the flag anyway, because a flag is collected from the
    # libs *this* build marked used and the call is in an object file it did
    # not compile.
    private def collect_iyi_libs(program : Program,
                                 unit_names : Array(String)) : Array(String)
      names = Set(String).new
      unit_names.each do |unit_name|
        program.iyi_unit_libs[unit_name]?.try &.each { |name| names << name }
      end
      names.to_a.sort!
    end

    # iyi: what the module's object code calls in other modules' units, for
    # `Demands` (SPEC.md IV.3, early cutoff). Sorted by symbol, for the
    # reason every list here is: two identical builds write one artifact.
    private def collect_iyi_demands(program : Program,
                                    unit_names : Array(String)) : Array(IyiMod::Demand)
      demands = {} of String => IyiMod::Demand
      unit_names.each do |unit_name|
        program.iyi_unit_demands[unit_name]?.try &.each { |symbol, demand| demands[symbol] = demand }
      end
      demands.keys.sort!.map { |symbol| demands[symbol] }
    end

    # iyi: the types the module's object code asks `~match<T>` about, by name,
    # for `MatchTypes` (SPEC.md IV.1g).
    #
    # `collect_iyi_type_ids`' question asked of a match. The consumer defines
    # these with its own numbering, exactly as it defines the type ids, and for
    # the same reason: the numbering is the program's.
    #
    # A virtual one it could have found for itself, by taking the virtual form
    # of every class it numbers — that is what `iyi_define_all_match_funs`
    # does. A union it could not: `(Char | Iyi::Keyword | String | Nil)` is a
    # type the producer's code formed, and there is no walk over a program that
    # arrives at it.
    private def collect_iyi_match_types(program : Program,
                                        unit_names : Array(String)) : Array(String)
      names = Set(String).new
      unit_names.each do |unit_name|
        # `llvm_name`, not `to_s`, because the *symbol* is built from it:
        # `~match<(File::PReader | IO::FileDescriptor+ | ...)>` is what a
        # unit calls, and `to_s` prints that union without the `+`s. The
        # consumer defines the function under exactly the name that
        # travelled, so a name that is not the symbol's is a link error with
        # a mangled name in it and no way back to this line.
        program.iyi_unit_match_types[unit_name]?.try &.each { |type| names << type.llvm_name }
      end
      names.to_a.sort!
    end

    # iyi: the class variables the module's object code refers to, as
    # `Owner::@@name`, for `ClassVars` (SPEC.md IV.2).
    #
    # `collect_iyi_constants`' question asked of a global. A class variable's
    # global lives in the main module and a main module does not travel, so a
    # consumer that was not told the name emitted nothing and the link ended on
    # an undefined symbol.
    #
    # Not the same list as the declarations. A unit refers to the library's
    # class variables too — a shard that calls `String#upcase` refers to
    # `Unicode::@@upcase_ranges` — and those are already declared in the
    # consumer's own program, which compiles that library. What is missing
    # there is only that codegen never emitted the global, because it emits
    # what the consuming program *reaches* and the reader is a unit it did not
    # compile. One name answers both cases.
    #
    # The separator is `::@@` and it is unambiguous: a type's name may hold
    # `::` and cannot hold `@`.
    private def collect_iyi_unit_class_vars(program : Program,
                                            unit_names : Array(String)) : Array(IyiMod::ClassVarRef)
      lazy = {} of String => Bool
      unit_names.each do |unit_name|
        program.iyi_unit_class_vars[unit_name]?.try &.each do |name, through_read|
          lazy[name] = through_read || lazy[name]? || false
        end
      end
      lazy.keys.sort!.map { |name| IyiMod::ClassVarRef.new(name, lazy[name]) }
    end

    # iyi: what a consumer needs to *build* the synthesised regex constants in
    # `Constants`, for `Regexes` (SPEC.md IV.1g).
    #
    # Every other name in that list is one the consumer's own program already
    # has: its own library's `Int::DIGITS_BASE62`, or a constant this module
    # declared and whose initialiser travelled as source. A regex literal's is
    # neither. It is named for the literal rather than written by anybody, and
    # `$` keeps it out of the source channel — so the pattern travels here and
    # the consumer defines the constant under the name the object code asks for.
    #
    # Read from the names already collected rather than from the units again:
    # what a consumer has to build is exactly what it was told to read.
    private def collect_iyi_regexes(program : Program,
                                    constant_names : Array(String)) : Array(IyiMod::RegexConst)
      constant_names.compact_map do |name|
        next unless made = program.iyi_regex_constants[name]?
        pattern, options = made
        IyiMod::RegexConst.new(name, pattern, options.value.to_u32)
      end
    end

    # The unit names of every type declared under *type*, recursively.
    #
    # A unit is named after the type that owns the methods in it, and **a
    # generic type's instantiations are deliberately not here**. `List(T)` has
    # no machine code; only `List(Int32)` does, and which instantiations exist
    # is decided by whoever writes `List(Int32)` — under separate compilation
    # the consumer, not this module. Those are `MonoBodies`' business (IV.2).
    #
    # Carrying them was tried and is wrong, in a way worth recording because it
    # looks right. `--emit-iyimod` runs inside an ordinary build, so the
    # producer's instantiations *are* the consumer's — it appears to work. It
    # does not: `List(Int32)::new` is synthesized from `initialize` rather than
    # read from the artifact, so the consumer generates its own and the link
    # fails on a duplicate symbol. Carrying an instantiation would also be true
    # only while the two builds are the same build, which is the arrangement
    # this file exists to end.
    #
    # A module with a `module` header of its own is not walked into: `pkg/child`
    # is the namespace `Pkg::Child`, inside `pkg`'s `Pkg`, and it has an
    # artifact of its own. Walked into, `pkg.iyimod` carried the child's units
    # a second time and a program built from both failed to link.
    private def collect_iyi_unit_names(type : ModuleType, names : Array(String)) : Nil
      type.types?.try &.each_value do |declared|
        next if declared.iyi_unit?
        unless declared.is_a?(GenericType)
          names << declared.to_s
          virtual = iyi_virtual_unit_name(declared)
          names << virtual unless virtual.empty?
        end
        collect_iyi_unit_names declared, names if declared.is_a?(ModuleType)
      end
    end

    # iyi: `Shard::Base+`, the second unit a class with subclasses has.
    #
    # A value of a class that something inherits from is held as that class's
    # *virtual* type, and codegen puts the methods reached through one in a
    # module of their own — `*Shard::Base+^Shard::Base#describe` lives in
    # `Shard::Base+`, not in `Shard::Base`. Naming only the plain form carried
    # the wrong half: the artifact held a `Shard::Base` unit with the
    # constructor in it and left every inherited method behind, and a consumer
    # calling one linked against nothing.
    #
    # Empty for a class nothing inherits from, whose virtual type is itself —
    # `names` is deduplicated, so an empty string would be the only thing to
    # guard against, and there is nothing to add.
    private def iyi_virtual_unit_name(type : Type) : String
      return "" unless type.responds_to?(:virtual_type)
      virtual = type.virtual_type
      virtual == type ? "" : virtual.to_s
    end

    # The same walk as `collect_iyi_unit_names`, keeping the types rather than
    # their names — `try_inline_call` is handed an owner, not a string — and
    # the unit each one is compiled into, which is *root*'s
    # (`Program#iyi_owner_units`).
    private def collect_iyi_owners(program : Program, root : ModuleType, type : ModuleType = root) : Nil
      if type == root
        program.iyi_exported_owners << root
        program.iyi_owner_units[root] = root
      end
      type.types?.try &.each_value do |declared|
        next if declared.iyi_unit?
        unless declared.is_a?(GenericType)
          program.iyi_exported_owners << declared
          program.iyi_owner_units[declared] = root
          # And the virtual form, for the reason `iyi_virtual_unit_name` gives:
          # it travels, and code that travels must have its callees copied
          # into its unit. Without this the `Shard::Base+` methods arrived
          # referring to `*String#+<String>:String` — a symbol in the
          # consumer's `String` unit only if the consumer's own code happened
          # to concatenate.
          if declared.responds_to?(:virtual_type)
            virtual = declared.virtual_type
            unless virtual == declared
              program.iyi_exported_owners << virtual
              program.iyi_owner_units[virtual] = root
            end
          end
        end
        collect_iyi_owners program, root, declared if declared.is_a?(ModuleType)
      end
    end

    # iyi: the pointer maps of the types this module owns, for the `Layouts`
    # section (GC_DESIGN.md Stage 1).
    #
    # The set is the walk `collect_iyi_unit_names` does, kept as types rather
    # than names, with one relaxation: a generic the module declares
    # contributes each instantiation this build has, because an instantiation
    # is monomorphic and has a layout. An uninstantiated generic contributes
    # nothing: one entry serving two instantiations by shape is R-4's
    # per-GC-shape keying, which nothing implements yet, so no entry pretends.
    #
    # Only a type laid out as an object gets a map: a class, a struct, or an
    # instantiation of one. `InstanceVarContainer` is not that filter, because
    # a module and a trait are containers too, and a trait's indirection is
    # the union of its implementors, which is exactly not a layout. A module,
    # an enum and an alias declare no fields of their own to scan in any
    # case.
    private def collect_iyi_layouts(program : Program, module_type : ModuleType) : Array({String, IyiMod::TypeLayout})
      types = [] of Type
      collect_iyi_layout_types module_type, types

      layouts = [] of {String, IyiMod::TypeLayout}
      types.each do |type|
        next unless type.is_a?(NonGenericClassType) || type.is_a?(GenericClassInstanceType)
        next if type.is_a?(GenericType) || type.is_a?(StaticArrayInstanceType)
        layouts << {type.to_s, program.gc_type_layout(type)}
      end

      # Sorted, for the reason `mono_bodies` is: a walk's order is not a fact
      # about the module, and an artifact that changed between two identical
      # builds would defeat IV.3.
      layouts.sort_by! &.[0]
      layouts
    end

    # The walk `collect_iyi_unit_names` does, keeping the types. A generic is
    # not collected itself (it has no layout); each instantiation of it in
    # this build is.
    private def collect_iyi_layout_types(type : ModuleType, types : Array(Type)) : Nil
      type.types?.try &.each_value do |declared|
        next if declared.iyi_unit?
        if declared.is_a?(GenericType)
          declared.instantiated_types.each do |instance|
            types << instance unless instance.unbound?
          end
        else
          types << declared
        end
        collect_iyi_layout_types declared, types if declared.is_a?(ModuleType)
      end
    end

    # A trait's methods are its whole point in the artifact: II.6 makes an impl
    # checkable against the trait's requirements, and a consumer can only run
    # that check if the requirements travel.
    #
    # A trait's **defaults travel with their bodies**, and so does every method
    # of a generic type, because in both cases the consumer is what compiles
    # them: a default is stencilled onto the implementing type and a generic's
    # method exists once per instantiation. Neither has a symbol any producer
    # could have emitted, which is what separates them from an ordinary method
    # — that one keeps its body and arrives as machine code (IV.2, IV.1g).
    private def iyi_type_declaration(program : Program, filename : String,
                                     name : String, type : Type) : IyiMod::TypeDecl
      # iyi: an annotation has no members at all - no fields, no methods, no
      # layout and no id. What a consumer needs is the *name*, so that
      # `@[Check::Checker]` in its own class resolves, and asking the walk
      # below for an annotation's instance variables ended the build on
      # "BUG: Shapes::Marked doesn't implement instance_vars".
      # iyi: an exported `alias` has neither a layout nor an id either, and
      # travels as what the module *wrote* — see `iyi_alias_value`.
      if type.is_a?(AliasType)
        return IyiMod::TypeDecl.new(
          name: name,
          kind: type.type_desc,
          type_parameters: [] of String,
          assoc_types: [] of String,
          supertraits: [] of String,
          fields: [] of {String, String, String},
          methods: [] of IyiMod::Signature,
          visibility: "pub",
          value: iyi_alias_value(type, name),
          doc: type.doc || "",
        )
      end

      if type.is_a?(AnnotationType)
        return IyiMod::TypeDecl.new(
          name: name,
          kind: type.type_desc,
          type_parameters: [] of String,
          assoc_types: [] of String,
          supertraits: [] of String,
          fields: [] of {String, String, String},
          methods: [] of IyiMod::Signature,
          visibility: "pub",
          doc: type.doc || "",
        )
      end

      # iyi: an `enum` travels as its members and the integer they are
      # numbered on (SPEC.md IV.2). See `iyi_enum_declaration`.
      if type.is_a?(EnumType)
        return iyi_enum_declaration(program, filename, type, name, "pub", name)
      end

      travels = iyi_bodies_travel?(type)
      methods = [] of IyiMod::Signature

      # Both sides of the type. A `def self.zero` is stored on the metaclass
      # rather than on the type, so walking only the type's own defs dropped
      # every class method a module exported — `Counter.zero` was an undefined
      # method on the far side of an artifact that looked complete.
      #
      # The two are told apart by the signature's receiver, which
      # `render_signature` already writes back as `def self.zero`. Nothing else
      # needs to know: to a consumer it is one more name on the type.
      # The instance side alone: a `def self.` on a module is owned by the
      # module's own metaclass and its code is in this module's units.
      iyi_collect_type_methods program, filename, name, type,
        travels || iyi_stencilled_module?(program, type, filename), methods
      iyi_collect_type_methods program, filename, name, type.metaclass, travels, methods
      methods.sort_by! &.name

      # A generic trait's type variables are its parameters followed by its
      # associated types, which is how they are stored and not how they are
      # declared. They are split apart again here, because II.6 makes them
      # different things to a consumer: it supplies the first at the `impl`
      # line and answers the second in the body.
      if generic_trait = type.as?(GenericTraitType)
        type_parameters = generic_trait.trait_params
        assoc_types = generic_trait.assoc_types
      else
        type_parameters = iyi_type_parameters(type)
        assoc_types = [] of String
      end

      annotations = iyi_share_marker(type)
      # And `@[Primitive(:ReferenceStorageType)]`, which is not decoration
      # either: the annotation is what makes the compiler create this
      # declaration as the special type whose size is the instance size of
      # its parameter, rather than as the struct the declaration looks
      # like. `std/reference_storage` promises `sizeof(ReferenceStorage(T))
      # == instance_sizeof(T)`, and read from an artifact it answered 4 for
      # a `T` whose instances are 0 — a module that built, linked and ran,
      # and was wrong.
      #
      # Read off the type the compiler made rather than out of an
      # annotation record, which is the same thing said once instead of
      # twice: the annotation's only effect is to make this class of type.
      if type.is_a?(GenericReferenceStorageType)
        annotations << "@[Primitive(:ReferenceStorageType)]"
      end
      annotations.concat iyi_read_annotations(type)

      IyiMod::TypeDecl.new(
        name: name,
        kind: iyi_type_kind(type),
        type_parameters: type_parameters,
        assoc_types: assoc_types,
        # The trait's own parameters stay bare: `trait Ord(T) : Cmp(T)` was
        # written `::Lib::Ord::Cmp(::T)`, and the consumer stopped on
        # "undefined constant ::T".
        supertraits: type.responds_to?(:supertraits) ? type.supertraits.map { |supertrait| IyiMod.absolute_type(supertrait.to_s, type.is_a?(GenericType) ? type.type_vars : [] of String) } : [] of String,
        # None for the type the annotation above makes: its `@type_id` is
        # the compiler's, and a compiler handed one back refuses it —
        # "can't declare instance variables in ReferenceStorage(T)". What
        # the author wrote is the header, the annotation and the methods;
        # the state is made from the parameter.
        fields: type.is_a?(GenericReferenceStorageType) ? [] of {String, String, String} : collect_iyi_fields(type),
        class_vars: collect_iyi_class_vars(type),
        methods: methods,
        visibility: "pub",
        types: iyi_carried_types(program, filename, type, path: name),
        macros: iyi_macros_on(type),
        annotations: annotations,
        doc: type.doc || "",
        superclass: iyi_superclass_name(type),
      )
    end

    # iyi: one `enum`, exported or carried (SPEC.md IV.2).
    #
    # Its *members* are the whole of what a consumer needs, and they travel
    # with their numbers rather than being renumbered: the module's own object
    # code was compiled against these, and a consumer that counted from zero
    # again would agree with it only by luck. Everything else an enum has, the
    # consumer's own compiler makes from this declaration — `value`, `new` and
    # a question method per member — so carrying them would declare each of
    # them twice. The methods the *author* wrote on it are not among those and
    # do travel: `Path::Kind.native` is one, and a consumer without it said
    # `undefined method 'native' for Std::Path::Path::Kind.class` — which is
    # what kept `std/path` and `std/dir` out of an artifact build. The two are
    # told apart by `Def#iyi_compiler_made`, set where the question methods
    # are written.
    #
    # Fields are nobody's: an enum has no instance variables, and the walk in
    # `iyi_type_declaration` asked for them anyway — `BUG: Level::Level
    # doesn't implement instance_vars`, on the first `pub enum` that reached
    # an artifact.
    #
    # Shared with `iyi_carried_types` because the carried side had none of
    # this: an enum the module keeps to itself arrived with its question
    # methods and *no members*, and the consumer said `enum Kind must have at
    # least one member` — about a type it could not name, in a module whose
    # own code was the only thing using it. Seven of the sixty
    # `bench/std_*_exercise.iyi` failed that way, `std/path` and `std/dir`
    # among them.
    #
    # *container* is the key a travelling body of one of its methods is
    # recorded under — the enum's own name where it is declared at the
    # module's top level, and the path it is nested under otherwise.
    private def iyi_enum_declaration(program : Program, filename : String,
                                     type : EnumType, name : String,
                                     visibility : String,
                                     container : String = name,
                                     travels : Bool = false) : IyiMod::TypeDecl
      members = [] of {String, String}
      type.types?.try &.each do |member, constant|
        next unless constant.is_a?(Const)
        # `None` and `All` are the compiler's, not the author's: a `@[Flags]`
        # enum gets both wherever it is declared, so writing them down means
        # the consumer is handed them twice — "flags enum can't redefine All
        # member. None and All are autogenerated", on its own copy.
        next if type.flags? && (member == "None" || member == "All")
        members << {member, constant.value.to_s}
      end

      # Both sides, and through the same walk every other type's methods go
      # through, so an enum's method gets the block, open-type and widened
      # rules the rest of the library gets. Its bodies do not travel by being
      # an enum's: it is a non-generic type with a unit of its own in the
      # object code.
      #
      # Unless it is declared under a foreign name, and then they do, for the
      # reason every reopened body travels: the unit is named after the type
      # and this module ships the units under its own namespace only.
      # `src/std/file.iyi` writes `enum Type` inside `class ::File` and its
      # eight question methods by hand, and the link ended on
      # `File::Type#file?`.
      methods = [] of IyiMod::Signature
      iyi_collect_type_methods program, filename, container, type, travels, methods
      iyi_collect_type_methods program, filename, container, type.metaclass, travels, methods
      methods.sort_by! &.name

      IyiMod::TypeDecl.new(
        name: name,
        kind: type.type_desc,
        type_parameters: [] of String,
        assoc_types: [] of String,
        supertraits: [] of String,
        fields: [] of {String, String, String},
        methods: methods,
        visibility: visibility,
        # Written even when it is the default, because a member's number is
        # only the same number if the width is.
        value: type.base_type.to_s,
        members: members,
        annotations: type.flags? ? ["@[Flags]"] : [] of String,
        doc: type.doc || "",
      )
    end

    # iyi: what an `alias` travels as — the type expression the module wrote.
    #
    # It used to travel as what the name *resolved to*, on the argument that a
    # name resolved where the module was read may not resolve where the
    # artifact is. That argument is the wrong way round: the declarations text
    # replays the module's imports, the names they bring in and its requires,
    # and declares its own nested types, so a name the module could write is a
    # name that text can write — and a resolved type is not always writable at
    # all. Two ways it was not:
    #
    # * A generic prints with its type variables. `pub alias Ary = ::Array`
    #   came back `alias Ary = Array(T)`, and the consumer said `undefined
    #   constant T` about a letter nobody wrote.
    # * A resolved name has no `::` on it. `pub alias BitArray = ::BitArray`
    #   came back `alias BitArray = BitArray` inside `module Std::BitArray`,
    #   where that name is the alias being declared: `infinite recursive
    #   definition of alias Std::BitArray::BitArray`. `std/annotations`,
    #   `std/bit_array` and `std/static_array` each hand a prelude type out
    #   under its own name, and all three were unusable as artifacts.
    #
    # The resolved type is kept for the one case the written value cannot be
    # read back: a `typeof` or any other expression the parser does not take
    # as a type. *name* is the alias's own name, which a value equal to it
    # would be a definition of itself.
    private def iyi_alias_value(type : AliasType, name : String) : String
      type.process_value
      written = type.@value.to_s
      return written unless written.empty? || written == name
      type.aliased_type?.try { |aliased| IyiMod.absolute_type(aliased.to_s) } || written
    end

    # iyi: the types declared under *type* that a consumer needs to have rather
    # than to call, for `Exports` (SPEC.md IV.1g). *carried* is the names
    # already travelling as part of the module's surface.
    #
    # A module's own machine code refers to them. `Array(Secret):type_id` is
    # resolved from a definition in the consuming program and a program can
    # only number a type it has, so a type this module keeps to itself still
    # has to arrive — declared, and reachable from nowhere, which is exactly
    # what it is when the module is read from source. Nested types travel for
    # the same reason and inside their container, because R-2 governs the
    # module unit's own body and a type declared in a class belongs to the
    # class.
    #
    # Names, kinds, fields and nesting; no methods. The consumer cannot reach
    # them and the module's object code already defines them — and carrying
    # them would make R-2's block rule refuse a module over a *private*
    # method's unannotated block, which is a rule about what another module
    # reads.
    #
    # *path* is the container half of a travelling body's key: the names this
    # type is nested inside, joined the way `render_type_declaration` joins
    # them on the way back. Without it a nested type's body was recorded
    # under its own bare name and the renderer looked for
    # `ByteFormat::BigEndian#…`, so the body never came out and the link
    # ended on a symbol nobody emitted.
    private def iyi_carried_types(program : Program, filename : String, type : Type,
                                  carried : Set(String)? = nil,
                                  path : String = "") : Array(IyiMod::TypeDecl)
      declarations = [] of IyiMod::TypeDecl
      type.types?.try &.each do |name, declared|
        next if carried.try &.includes?(name)
        # Another module's: it carries its own declarations (see
        # `collect_iyi_unit_names`), and carrying them here declared its
        # aliases twice.
        next if declared.iyi_unit?
        container = path.empty? ? name : "#{path}::#{name}"

        # An alias has neither a layout nor an id, and it travels for the other
        # reason a declaration does: the text that travels names it. A carried
        # record's `handler : Handler` is what the module was written with, and
        # a consumer without the alias reads it as an undefined constant.
        if declared.is_a?(AliasType)
          declarations << IyiMod::TypeDecl.new(
            name: name,
            kind: declared.type_desc,
            type_parameters: [] of String,
            assoc_types: [] of String,
            supertraits: [] of String,
            fields: [] of {String, String, String},
            methods: [] of IyiMod::Signature,
            visibility: declared.private? ? "private" : "",
            types: [] of IyiMod::TypeDecl,
            value: iyi_alias_value(declared, name),
            # The doc comment, as an exported type carries it: a nested
            # type is reached through its container and documented there
            # (`iyi doc` showed `Outer::Inner` without its `# Inner.`).
            doc: declared.doc || "",
          )
          next
        end

        # An annotation the module keeps to itself, because what travels is
        # written under it: `iyi_read_annotations` puts `@[Zone]` above a type
        # and a travelling body asks `{{ @type.annotation(Zone) }}`, and a
        # consumer without it said `undefined constant Zone`. It has nothing
        # but its name, as an exported one has, and no `private` in front:
        # unmarked is what keeps it the module's own, and `private annotation`
        # is refused with "can't apply visibility modifier".
        if declared.is_a?(AnnotationType)
          declarations << IyiMod::TypeDecl.new(
            name: name,
            kind: declared.type_desc,
            type_parameters: [] of String,
            assoc_types: [] of String,
            supertraits: [] of String,
            fields: [] of {String, String, String},
            methods: [] of IyiMod::Signature,
            visibility: "",
            doc: declared.doc || "",
          )
          next
        end

        # An enum, which travels as its members whichever side it is on. This
        # is the same declaration the exported path writes, and the carried
        # side used to fall through to the class branch below: it wrote the
        # question methods the consumer's own compiler generates and none of
        # the members, and the consumer refused the file.
        if declared.is_a?(EnumType)
          declarations << iyi_enum_declaration(program, filename, declared, name,
            declared.private? ? "private" : "", container)
          next
        end

        # A `module` the module keeps to itself. It has no layout and no id,
        # and it travels for the reason a private type does: this module's own
        # machine code names it, and so does a body that travels. `std/float`
        # writes its single printer as `module Float32Text` and calls it from
        # `::Float32#to_s`, whose body is a reopened type's and therefore the
        # consumer's to compile — which said `undefined constant
        # Std::Float::Float32Text` about a module nothing outside the file can
        # name. `std/float` and `std/math` both stopped there.
        if declared.is_a?(NonGenericModuleType)
          declarations << IyiMod::TypeDecl.new(
            name: name,
            kind: declared.type_desc,
            type_parameters: [] of String,
            assoc_types: [] of String,
            supertraits: [] of String,
            fields: [] of {String, String, String},
            class_vars: collect_iyi_class_vars(declared),
            annotations: iyi_read_annotations(declared),
            methods: iyi_carried_methods(program, filename, container, declared),
            visibility: declared.private? ? "private" : "",
            types: iyi_carried_types(program, filename, declared, path: container),
            macros: iyi_macros_on(declared),
            # Read the way `Iyi::Bind` reads it: a module that extends itself
            # is one whose metaclass has it as an ancestor, which is what
            # makes `Helper.twice` and `Helper#twice` the same method.
            extends_self: declared.metaclass.ancestors.includes?(declared),
            includes: iyi_included_modules(declared),
            doc: declared.doc || "",
          )
          next
        end

        # A `lib` the module declares. Its `fun`s are what a travelling body
        # calls: `std/dir` writes `lib LibC` with `opendir` in it and calls
        # it from a body the consumer compiles, which said `undefined fun
        # 'opendir' for LibC` — and `std/file` keeps a `struct Stat` inside
        # one, which was `undefined constant Std::File::LibC::Stat`. A
        # `LibType` is a `ModuleType` and not a `ClassType`, so it fell
        # through every branch here and was dropped whole.
        if declared.is_a?(LibType)
          declarations << iyi_lib_declaration(program, filename, declared, name, container)
          next
        end

        # A class or a struct, which is what has a layout and an id. A constant
        # lives in the same namespace and is neither, and it is IV.2's business
        # rather than this.
        next unless declared.is_a?(ClassType)

        declarations << IyiMod::TypeDecl.new(
          name: name,
          kind: iyi_type_kind(declared),
          type_parameters: iyi_type_parameters(declared),
          assoc_types: [] of String,
          supertraits: [] of String,
          fields: collect_iyi_fields(declared),
          class_vars: collect_iyi_class_vars(declared),
          # The Share marker as an exported type wears it: a private type is
          # still reached by a body that travels, and by the reach a spawn's
          # walk follows through one (iyi-db's `AROUND_HOOKS`, an
          # `AroundHooks` of a `Mutex` and an `Atomic`, read by every query),
          # and without the marker the consumer read it as not Share - a
          # plain spawn that runs in parallel built from source stayed in its
          # unit built from the artifact, and `spawn(unit: :new)` warned.
          annotations: iyi_share_marker(declared) + iyi_read_annotations(declared),
          methods: iyi_carried_methods(program, filename, container, declared),
          visibility: declared.private? ? "private" : "",
          types: iyi_carried_types(program, filename, declared, path: container),
          macros: iyi_macros_on(declared),
          superclass: iyi_superclass_name(declared),
          includes: iyi_included_modules(declared),
          doc: declared.doc || "",
        )
      end
      declarations.sort_by! &.name
    end

    # iyi: a `lib` the module declares, as the lines that declare it.
    #
    # A `fun` is not a symbol this artifact's object code answers for — the
    # system linker resolves `opendir` against libc — but a consumer that
    # compiles a body calling one needs the declaration to make the call
    # with, which is the same reason `Iyi::Bind` carries them for a shard
    # (`TypeDecl#funs`). The types nested inside travel with it: `std/file`
    # writes `struct Stat` in its `lib`, and a field typed `LibC::Stat` is
    # a name the consumer has to have.
    #
    # As text, for the reason `Iyi::Bind` writes them as text: a `fun` has
    # a shape no `def` has, and it is rendered back inside the same `lib`
    # in the same module, where each restriction means what it meant where
    # it was written.
    private def iyi_lib_declaration(program : Program, filename : String,
                                    type : LibType, name : String,
                                    container : String) : IyiMod::TypeDecl
      funs = [] of String
      type.defs.try &.each_value do |overloads|
        overloads.each do |entry|
          a_def = entry.def
          next unless a_def.is_a?(External)
          # An external *variable* — libc's `$daylight` — is two `External`s,
          # a getter and a setter, and travels as the one line that declares
          # both. Dropped, a travelling body that reads one said `undefined
          # fun 'kSecKeyAlgorithm…'` on the far side (#204).
          next if a_def.external_var? && a_def.name.ends_with?('=')
          # Through the macro, like every other location question here: a
          # platform's `lib` is written inside `{% if flag?(:darwin) %}`.
          next unless a_def.location.try(&.original_read_from) == filename
          funs << (a_def.external_var? ? iyi_render_external_var(a_def) : iyi_render_fun(a_def))
        end
      end
      funs.sort!

      # A `lib`'s constants, which are the same shape as an enum's members
      # and render on the same line.
      members = [] of {String, String}
      type.types?.try &.each do |member, declared|
        next unless declared.is_a?(Const)
        members << {member, declared.value.to_s}
      end
      members.sort_by! &.[0]

      IyiMod::TypeDecl.new(
        name: name,
        kind: "lib",
        type_parameters: [] of String,
        assoc_types: [] of String,
        supertraits: [] of String,
        fields: [] of {String, String, String},
        methods: [] of IyiMod::Signature,
        # Not a thing a consumer writes against: it is here so a body that
        # travels can call into it.
        visibility: "",
        # The types nested in it, without the methods: inside a `lib` a
        # struct is C's, its accessors are the compiler's, and written back
        # they were `expecting token ':', not 'initialize'`.
        types: iyi_carried_types(program, filename, type, path: container)
          .map { |nested| nested.copy_with(methods: [] of IyiMod::Signature) },
        members: members,
        funs: funs,
        annotations: iyi_link_annotations(type),
      )
    end

    # iyi: one `fun` line, as the module wrote it.
    #
    # The restriction where the node still has one and the resolved type
    # where it does not, which is the distinction `Iyi::Bind`'s renderer
    # found: an `External`'s args come out of semantic typed and, for some
    # of them, stripped.
    private def iyi_render_fun(a_def : External) : String
      String.build do |io|
        io << "fun " << a_def.name
        unless a_def.name == a_def.real_name
          # Quoted where the C name is not an identifier: `std/math` binds
          # `llvm.copysign.f32`, and written bare the parser stopped on the
          # first dot.
          real = a_def.real_name
          plain = !real.empty? && real.each_char.with_index.all? do |(character, index)|
            character.ascii_letter? || character == '_' || (index > 0 && character.ascii_number?)
          end
          io << " = " << (plain ? real : real.inspect)
        end
        unless a_def.args.empty? && !a_def.varargs?
          io << '('
          a_def.args.join(io, ", ") do |argument, inner|
            written = argument.restriction || argument.type?
            # A `fun` parameter may have no name, and written with the
            # colon anyway it is `unexpected token: ":"`.
            inner << argument.name << " : " unless argument.name.empty?
            inner << written
          end
          io << ", ..." if a_def.varargs?
          io << ')'
        end
        if return_type = a_def.return_type
          io << " : " << return_type
        end
      end
    end

    # iyi: one external variable, as the line that declares it: `$daylight :
    # Int32`, with the C name where it differs and the `@[ThreadLocal]` the
    # module wrote. The type is the resolved one, as for a `fun` parameter
    # whose restriction is gone: the getter keeps no type spec.
    private def iyi_render_external_var(a_def : External) : String
      String.build do |io|
        io << "@[ThreadLocal] " if a_def.thread_local?
        io << '$' << a_def.name
        io << " = " << a_def.real_name unless a_def.name == a_def.real_name
        io << " : " << a_def.type
      end
    end

    # iyi: a `lib`'s `@[Link]` annotations, written back as source.
    #
    # Rebuilt from what the compiler parsed rather than kept as text,
    # because the text is not kept. Carried for the reason the `fun`s are:
    # a consumer compiling a travelling body makes the call itself, so the
    # library has to reach its link line.
    private def iyi_link_annotations(type : Type) : Array(String)
      return [] of String unless type.responds_to?(:link_annotations)
      (type.link_annotations || [] of LinkAnnotation).map do |written|
        parts = [] of String
        if name = written.lib
          parts << name.inspect
          pkg = written.pkg_config
          parts << "pkg_config: #{pkg.inspect}" if pkg && pkg != name
        elsif pkg = written.pkg_config
          parts << "pkg_config: #{pkg.inspect}"
        end
        written.ldflags.try { |flags| parts << "ldflags: #{flags.inspect}" }
        written.framework.try { |framework| parts << "framework: #{framework.inspect}" }
        written.wasm_import_module.try { |name| parts << "wasm_import_module: #{name.inspect}" }
        written.dll.try { |dll| parts << "dll: #{dll.inspect}" }
        parts << "static: true" if written.static?
        "@[Link(#{parts.join(", ")})]"
      end
    end

    # iyi: a type's kind, with `abstract` in front of it where it is one.
    #
    # The word is part of the declaration and not decoration: an `abstract
    # def` is only allowed on an abstract type, so a class that lost the word
    # arrived carrying a requirement it could not hold — `can't define
    # abstract def on non-abstract class`, which is where `std/log` stopped.
    # `Iyi::Bind` writes it into `kind` the same way, and
    # `render_type_header` prints the string as it is.
    #
    # Less the word `generic`, which is the description and not the keyword:
    # `render_type_header` takes it off the front, and behind `abstract` it
    # stayed, so `pub abstract class GA(T)` came back as `pub abstract generic
    # class GA(T)` — "pub abstract takes a class, a struct or a def" from the
    # artifact reader, and the same line in `iyi doc` and `mod context`.
    private def iyi_type_kind(type : Type) : String
      abstract_type = type.responds_to?(:abstract?) && type.abstract?
      abstract_type ? "abstract #{type.type_desc.lchop("generic ")}" : type.type_desc
    end

    # iyi: what a class inherits from, empty where it inherits from the root
    # its kind implies.
    #
    # The edge, and not decoration either. A subclass's `fields` are its
    # *own* — the inherited ones come with the superclass — so a class that
    # lost its `<` arrived missing both the fields and the methods above it:
    # `pub class Memory < IyiIO` came back as `pub class Memory` and the
    # consumer said `undefined method 'puts' for Std::Io::Memory`. Worse, a
    # type id is assigned by walking that same tree, so a consumer with a
    # missing edge numbers the tree differently and a match against a virtual
    # type answers wrongly and links cleanly (`TypeDecl#superclass`).
    #
    # `Reference`, `Struct` and `Value` are what a `class` and a `struct`
    # inherit from when the author wrote no `<`, so writing them down would
    # be writing what the keyword already says. Devirtualised, for the reason
    # `iyi_type_name` gives.
    #
    # Written relative to the namespace the class is declared in when it is
    # declared there too, which is what makes `inheritance_order` able to
    # place it: that walk matches the names in a declaration against its
    # *siblings*, so a superclass spelled `Std::Io::Reader` beside a sibling
    # called `Reader` matched nothing and `pub class Sized < Std::Io::Reader`
    # was rendered above the class it names — `undefined constant
    # Std::Io::Reader`, about a type eleven lines below. See `iyi_edge_name`.
    private def iyi_superclass_name(type : Type) : String
      return "" unless type.responds_to?(:superclass)
      superclass = type.superclass
      return "" unless superclass
      name = superclass.devirtualize.to_s
      # Except on a `@[Primitive(:ReferenceStorageType)]` struct, where the
      # compiler reads the written superclass and refuses anything but
      # `Value`: "BUG: Expected reference_storage_type to inherit from
      # Value". The word is implied for every other struct and required
      # here, which is the one place the rule below is wrong.
      return name if type.is_a?(GenericReferenceStorageType)
      return "" if name == "Reference" || name == "Struct" || name == "Value"
      iyi_edge_name(type, name)
    end

    # iyi: a type a declaration of *type* is written in terms of - its
    # superclass, an include - as the declaration's text names it.
    #
    # Relative to *type*'s namespace where it is a sibling, for
    # `inheritance_order`, and global everywhere else, because the text is
    # read inside the module: `pub class Oops < ::Exception` beside an
    # `app/exception` came back `< Exception`, which there is
    # `App::Exception`. See `IyiMod.absolute_type`.
    private def iyi_edge_name(type : Type, name : String) : String
      absolute = IyiMod.absolute_type(name, iyi_parameter_names(type))
      type.is_a?(NamedType) ? absolute.lchop("::#{type.namespace}::") : absolute
    end

    # iyi: the type parameters *type* declares, which a name written inside
    # it may use and which name no type.
    private def iyi_parameter_names(type : Type) : Array(String)
      type.as?(GenericType).try(&.type_vars) || [] of String
    end

    # iyi: the modules a type includes, written back as the renderer's
    # `include` lines.
    #
    # An edge like `superclass` and for the same reason: a consumer
    # re-declares this type from what arrives, so an include that did not
    # arrive is a set of methods the type no longer has. What it costs is
    # not an error at the boundary but one at the callsite — `std/colorize`
    # is a module whose whole surface is `class ::Object; include
    # ObjectExtensions; end`, and a consumer reading it from its artifact
    # was told `undefined method 'colorize' for String`.
    #
    # `parents` is the superclass and the includes together in resolution
    # order, so the superclass comes off and what is left is what was
    # written. A `GenericModuleInstanceType` — `Comparable(T)` — is an
    # include as much as a plain module is and is not a `ModuleType`, which
    # is the distinction `Iyi::Bind` learned the same way.
    #
    # Relative to the namespace where they are siblings, for the reason
    # `iyi_superclass_name` is: `inheritance_order` places a declaration by
    # matching these names against its siblings.
    private def iyi_included_modules(type : Type) : Array(String)
      names = [] of String
      return names unless type.responds_to?(:parents)
      parents = type.parents
      return names unless parents

      superclass = type.responds_to?(:superclass) ? type.superclass : nil
      parents.each do |parent|
        next if superclass && parent.same?(superclass)
        next unless parent.is_a?(ModuleType) || parent.is_a?(GenericModuleInstanceType)
        next if parent.is_a?(ClassType)
        # A trait is a module underneath, and an `impl` installs it as one —
        # so read for parents alone, every `impl Hashable for Bool` in
        # `std/traits` came back as `include Std::Traits::Hashable`, which is
        # the one thing R-3 says a trait is not. The impl travels in its own
        # record; this is for what the author wrote `include` above.
        next if parent.trait?

        name = iyi_edge_name(type, parent.devirtualize.to_s)
        names << name unless names.includes?(name)
      end
      names
    end

    # iyi: the annotations written above *type* that only a macro reads, as
    # the lines `render_type_declaration` writes back above it.
    #
    # A def using `{{@type}}` travels and is expanded again on the far side,
    # so what it asks of `@type` has to arrive with the type.
    # `bench/migrate_fixture`'s `Report#priced?` is `{{
    # @type.annotation(Shop::Priced) ? true : false }}` over an
    # `@[Shop::Priced] class Report`; the declaration arrived bare, and the
    # program built from the artifacts printed `priced? false` where the
    # source build printed `priced? true`.
    #
    # Not the compiler's own, which `Program` declares at the top: each does
    # something besides being read, and the ones a declaration needs are
    # written by their own rules (`@[Share]` in `iyi_share_marker`,
    # `@[Flags]` on an enum, `@[Link]` on a lib). The path is an edge, for
    # `inheritance_order`: an annotation has to be declared above the type it
    # is written over.
    private def iyi_read_annotations(type : Type) : Array(String)
      written = [] of String
      type.annotations.try &.each do |annotation_type, values|
        next if annotation_type.namespace.is_a?(Program)
        name = iyi_edge_name(type, annotation_type.to_s)
        path = Path.new(name.lchop("::").split("::"), name.starts_with?("::"))
        values.each do |value|
          copy = value.clone
          copy.path = path
          written << copy.to_s
        end
      end
      written
    end

    # iyi: the `Share` marker travels with the declaration (SPEC.md
    # III.4.4): a type this build found shareable is written wearing
    # `@[Share]`, exported or carried, and a consumer trusts that rather
    # than recomputing something it cannot — the bodies that said no field
    # is assigned outside `initialize` are not in the artifact. Only a
    # struct or a class has fields to be shareable over; a trait, alias or
    # lib does not carry the marker.
    private def iyi_share_marker(type : Type) : Array(String)
      return [] of String unless type.is_a?(ClassType) && Iyi::Share.shareable?(type)
      # An owning type says so, or its consumer would read it as trusted
      # only when its arguments are, and `Mutex(Array(Int32))` would stop
      # being Share at the artifact's edge; and one that keeps the lend
      # protocol says that too, or every crossing that reaches it in a
      # consumer would run pinned (heap22, `.iyimod` v63).
      marker = if type.iyi_share_owns? && type.iyi_share_lends?
                 "@[Share(owns: true, lends: true)]"
               elsif type.iyi_share_owns?
                 "@[Share(owns: true)]"
               else
                 "@[Share]"
               end
      [marker]
    end

    # One side of a type's methods — its own, or its metaclass's.
    #
    # `new` is skipped. It is synthesized from `initialize` rather than written,
    # so the consumer generates its own from the `initialize` this artifact
    # does carry; carrying it as well would declare a method the consumer also
    # defines, and for a type whose object code travels it would be defined
    # twice over.
    private def iyi_collect_type_methods(program : Program, filename : String,
                                         container : String, type : Type,
                                         travels : Bool,
                                         methods : Array(IyiMod::Signature)) : Nil
      type.as?(ModuleType).try &.defs.try &.each_value do |items|
        # A method an `impl` defined is the impl's, and travels in its record.
        # The distinction is invisible here — an impl works by defining methods
        # on the target — which is why it is marked where it is made.
        items.each do |item|
          next if item.def.iyi_from_impl?
          next if item.def.new?

          # `allocate` is put on every metaclass by the compiler, not by the
          # author, and the consumer's compiler puts one there too. Anything
          # whose body is a `Primitive` is the compiler's rather than the
          # module's, and describing it as part of the module's surface would
          # be describing this compiler instead.
          #
          # Unless the module asked for it. `@[Primitive]` is a declaration a
          # module makes — `std/float` writes the whole matrix for `Float32`
          # the way the prelude writes it for `Float64` — and the body it has
          # no need of is the instruction itself. Dropped, a consumer got a
          # `Float32` with no arithmetic: `wrong number of arguments for
          # 'Float32#+' (given 1, expected 0)`, about the prelude's unary
          # plus, the only `+` left. The annotation travels with the
          # signature, which is what makes the consumer's copy the same
          # instruction rather than a promise of a symbol nobody emitted.
          next if item.def.body.is_a?(Primitive) && !iyi_primitive_written?(item.def)

          # And an enum's question methods, for the same reason one line up
          # and a different mechanism: their bodies are ordinary code, so
          # `Primitive` does not catch them, and the consumer's own compiler
          # writes one per member out of the members it reads. See
          # `Def#iyi_compiler_made`.
          next if item.def.iyi_compiler_made?

          signature = IyiMod.signature(item.def)
          methods << signature
          # A block-taking or `forall` def travels whatever type it is on: it
          # is instantiated with the caller's block inside it, or at the
          # caller's types, so the consumer is what compiles it — the same
          # reason a generic's method and a trait's default travel (SPEC.md
          # IV.1g).
          #
          # And a def whose machine code enumerates an open type's members, or
          # which calls one that does, for the reason III.6 gives: the set is
          # the whole program's, so the answer is too. `Iyi::OpenTravel` marked
          # it before this ran.
          #
          # And a def whose body uses `{{@type}}` and the like, which is
          # expanded again for each receiver a call reaches: a consumer's
          # `class User < Model` is a receiver this build never saw, so only
          # its own expansion can answer. Kept behind, `type_name` was a header
          # and the consumer's link ended on `Model+^Model#type_name:String`,
          # where the source build printed `Main::User`.
          if (travels || IyiMod.caller_instantiated?(item.def) || item.def.iyi_open_travel? ||
             item.def.macro_def? || iyi_widened_parameters?(type, item.def) ||
             IyiMod.answer_travels?(item.def)) && !item.def.abstract?
            iyi_record_mono_body program, filename, container, signature, item.def
          end
        end
      end
    end

    # iyi: whether *type*'s method bodies have to travel (`MonoBodies`).
    #
    # Two cases, and the same reason under both: the consumer is what compiles
    # the method, so no machine code the producer emits could serve it. A
    # generic type's method exists once per instantiation, and instantiations
    # belong to whoever writes them. A trait's default is stencilled onto the
    # implementing type, which the producer has never heard of —
    # `Samples::Collections::Nums^Std::Enumerable::Enumerable#to_a` is not a
    # symbol any producer could have emitted under any name.
    private def iyi_bodies_travel?(type : Type) : Bool
      type.is_a?(GenericType) || type.is_a?(TraitType)
    end

    # iyi: whether *type* is a module this file included into a type declared
    # somewhere else, which makes its instance methods travel for the reason
    # a trait's defaults do.
    #
    # A module's instance method has no unit of its own: it is stencilled
    # onto whatever includes it, and codegen files the result under the
    # *includer*. Include it into a type this module declares and the result
    # is in this module's object code; include it into `::Object` and the
    # result is in the prelude's, which is not this module's to ship.
    # `std/colorize` is nothing but that — `class ::Object; include
    # ObjectExtensions; end` — and the link ended on
    # `String^Std::Colorize::Colorize::ObjectExtensions#colorize`.
    #
    # Asked of the *namespace* and not of the file. A reopen counts as a
    # location, so `class ::Object` written here put this file among
    # `Object`'s and the question answered itself wrongly: what decides is
    # whose object code the includer's unit lands in, and that is the
    # module that declared it.
    private def iyi_stencilled_module?(program : Program, type : Type,
                                       filename : String) : Bool
      return false if type.is_a?(ClassType)
      including = type.as?(NonGenericModuleType).try &.raw_including_types
      return false unless including
      own = program.iyi_module_paths[filename]?.try { |name| program.iyi_module_type(name) }
      return false unless own
      prefix = "#{own}::"
      including.any? do |includer|
        name = includer.devirtualize.to_s
        name != own.to_s && !name.starts_with?(prefix)
      end
    end

    # iyi: the methods of a type the module keeps to itself.
    #
    # They travel because a *body* that travels calls them: the router's
    # `add_filter` is a block-taking method, so the consumer compiles it, and
    # it writes `FilterDefinition.new(kind: …)`. Without the signature the
    # consumer sees a `record` with no `initialize` and refuses the call.
    #
    # Headers, because the machine code is in this module's own object code and
    # the type is marked as the artifact's so the consumer declares rather than
    # defines — except for the one method that has no machine code here either.
    # A block-taking method is instantiated with the caller's block inside it
    # wherever it is written, and being unreachable does not change who the
    # caller is: `run` travels, `run` calls `Hidden#tweak`, so the consumer
    # compiles both. A header for it would promise a symbol nobody emitted.
    #
    # R-2's block rule is not applied to any of them, because it is about what
    # another module reads and nothing here is readable. It costs nothing to
    # skip: the annotation is what types a call to a def whose body stayed
    # behind, and these bodies do not stay behind.
    #
    # Both sides of it, because a `def self.` is stored on the metaclass and
    # that is where a module keeps everything: `module Float32Text` is three
    # `def self.` and nothing else, and walking the instance side alone
    # carried none of them.
    private def iyi_carried_methods(program : Program, filename : String,
                                    container : String, type : Type) : Array(IyiMod::Signature)
      signatures = [] of IyiMod::Signature
      # A generic's methods and a trait's defaults, for the reason the
      # exported side carries them: the consumer is what compiles them, so
      # no machine code here could serve it. Asked of the carried side too
      # because a type is nested rather than exported by the author's
      # choice, not by any property a consumer can see —
      # `std/colorize`'s whole surface is `Colorize::Object(T)` nested
      # inside an exported module, and the link ended on
      # `Object(String)^Object(T)#to_s`.
      travels = iyi_bodies_travel?(type)
      # And a module this file included into a type declared elsewhere has
      # no unit of its own for its instance methods — see
      # `iyi_stencilled_module?`. The metaclass side keeps its code here.
      stencilled = iyi_stencilled_module?(program, type, filename)
      {type, type.metaclass}.each do |side|
        side.as?(ModuleType).try &.defs.try &.each_value do |items|
          items.each do |item|
            next if item.def.new?
            # The module's own `@[Primitive]` is not the compiler's — see the
            # exported side.
            next if item.def.body.is_a?(Primitive) && !iyi_primitive_written?(item.def)
            next if item.def.abstract?
            next if item.def.iyi_compiler_made?

            signature = IyiMod.signature(item.def, check_block: false)
            signatures << signature
            # The same reasons the exported side travels for: a block-taking
            # or `forall` body is the caller's, one whose code answers for
            # an open set is the program's (SPEC.md III.6), and one whose
            # parameter is written wider than its callers has no symbol the
            # consumer can ask for. A header for any of them would promise a
            # symbol nobody emitted — `std/io` writes
            # `ByteFormat::BigEndian.decode_int32(io : IyiIO)` inside a
            # module it keeps to itself, and the link ended on
            # `decode_int32<IyiIO+>`.
            if travels || (stencilled && side.same?(type)) ||
               IyiMod.caller_instantiated?(item.def) || item.def.iyi_open_travel? || item.def.macro_def? ||
               iyi_widened_parameters?(type, item.def) || IyiMod.answer_travels?(item.def)
              iyi_record_mono_body program, filename, container, signature, item.def
            end
          end
        end
      end
      signatures.sort_by! &.name
    end

    # iyi: whether the *module* asked for this def's `Primitive` body.
    #
    # `allocate` and the prelude's instructions arrive with one and no
    # annotation on the `Def` node, because the compiler puts them there. A
    # `@[Primitive(:binary)]` in a module's own source is on the node, which
    # is the difference. Written absolutely or not — `@[::Primitive]` is how
    # `src/std` spells it — so the last name is what is compared.
    private def iyi_primitive_written?(a_def : Def) : Bool
      !!a_def.all_annotations.try &.any? { |ann| ann.path.names.last? == "Primitive" }
    end

    # iyi: whether a consumer would ask for a symbol this build had no reason
    # to emit (SPEC.md IV.1g).
    #
    # A consumer keys a call on what the *declaration* says, not on what it
    # passes: `Call#iyi_artifact_arg_types` widens every argument to the
    # parameter's written type, because that is the contract and because the
    # producer's object code is supposed to have been keyed the same way.
    # Inside an ordinary build it is not. Codegen is demand-driven, so a
    # parameter written `Path | String` and called with a `String` is compiled
    # as `cd<String>` and the consumer asks the linker for
    # `cd<(Std::Path::Path | String)>` — a symbol nobody emitted. Five of the
    # library's own modules linked no further: `std/dir`, `std/env`,
    # `std/gc`, `std/big` and `std/capsule`, each on a union or on an
    # abstract number's `Int+`.
    #
    # What `iyi bind` does about it is a keep file — a second build that names
    # every declared signature — and an `--emit-iyimod` build has no second
    # build to do it in. So the body travels instead, the way a block-taking
    # def's already does: the consumer compiles it at the types it asked for,
    # and there is no symbol to miss. The producer's own narrow instantiation
    # stays in the object code for its own callers; the two have different
    # names and do not collide. Where the parameter admits a type it does not
    # name — a trait, a class with subclasses — that instantiation is private
    # to the unit that called it instead (`IyiMod.open_parameter?`), because
    # the type may be another module's and the module's own unit would then
    # call into code nothing ties it to (issue #134).
    #
    # Three places the declaration can be wider than what this build
    # compiled, and a symbol carries all three:
    #
    # * a **parameter**, which is where this started;
    # * the **receiver**, because a method on a class something inherits from
    #   is reached through the virtual type wherever a declaration names the
    #   base — `@sink : Sink` holds a `Sink+` — and codegen puts those calls
    #   in a unit of their own, `Sink+^Sink#take`. The producer emits the
    #   ones its own program dispatched virtually and no others, so
    #   `std/io`'s `Reader` has two subclasses and the link ended on
    #   `Reader+^Std::Io::Reader#read_all`;
    # * the **return**, because it is in the name too. A consumer types a
    #   call from the declaration's return annotation and holds the answer as
    #   its virtual type, so `def self.new_element(name : String) : Node`
    #   was asked for as `new_element<String>:Std::Xml::Node+` where the
    #   producer, whose body returns exactly a `Node`, wrote
    #   `…:Std::Xml::Node`.
    #
    # Only where the two can disagree. A signature written in leaf types is
    # the one every call to it has, so the ordinary method is untouched and
    # keeps its body behind — which is the whole point of IV.2 and most of
    # what an artifact saves.
    private def iyi_widened_parameters?(scope : Type, a_def : Def) : Bool
      owner = a_def.owner? || scope

      # The receiver. Asked of the instance side, because a `def self.` is
      # stored on the metaclass and it is the instance's subclasses that make
      # either of them virtual.
      instance = owner.is_a?(MetaclassType) ? owner.instance_type : owner
      return true if instance.is_a?(ClassType) && instance.virtual_type != instance

      # The return. A class with subclasses disagrees by shape: the consumer
      # holds the answer as its virtual type. A union disagrees only where the
      # body answers fewer members than were written - codegen keys the
      # producer's symbol on the type the body inferred and a consumer keys
      # the call on the declaration, so `def mixed(flag : Bool) : Int32 |
      # String | Nil` over `flag ? 4 : "four"` was emitted as
      # `…mixed<Bool>:(Int32 | String)` and asked for with `| Nil` on the end.
      # Asked of the instances this build typed, because reading every union
      # as a widening shipped the bodies of every module that returns one,
      # and a `def scan(source : String) : Array(Token) | BadCharacter` whose
      # body answers both has nothing to disagree about.
      if return_type = a_def.return_type
        declared = owner.lookup_type?(return_type)
        if declared.is_a?(Type) && !declared.is_a?(TypeParameter)
          return true if declared.virtual_type != declared
          return true if declared.is_a?(UnionType) && iyi_answers_narrower?(owner, a_def, declared)
        end
      end

      a_def.args.each do |arg|
        restriction = arg.restriction
        next unless restriction
        return true if iyi_widened_type?(owner, restriction)
      end
      false
    end

    # iyi: whether an instance of *a_def* this build typed answers a narrower
    # type than the union its return annotation wrote. Instances live on the
    # type a call was made through, which for a module's own function is the
    # module's metaclass, so both sides are asked.
    private def iyi_answers_narrower?(owner : Type, a_def : Def, declared : Type) : Bool
      {owner, owner.metaclass}.any? do |container|
        container.is_a?(DefInstanceContainer) &&
          container.def_instances.each_value.any? do |instance|
            next false unless instance.iyi_origin.same?(a_def)
            answered = instance.type?
            !answered.nil? && answered != declared
          end
      end
    end

    # One written parameter type, asked whether the consumer would key a
    # symbol on something else. A free variable is bound per call and is not
    # a widening; a name this scope cannot resolve is not this check's to
    # guess at.
    #
    # A trait or module is one: no value has it as its type, so the producer
    # instantiated `area_of(x : Shape)` at each type its callers passed -
    # `area_of<Sq>`, and `area_of<Main::Tri>` for the consumer's own type -
    # while a consumer reading the declaration asked for `area_of<Shape>`.
    #
    # So is a class with subclasses written `.class`. `Base.class` already
    # looks up as `Base+.class`, its own virtual type, and the producer
    # emitted `name_of<Main::Sub.class>` for a call passing `Sub`.
    private def iyi_widened_type?(owner : Type, written : ASTNode) : Bool
      declared = owner.lookup_type?(written)
      return false unless declared.is_a?(Type)
      return false if declared.is_a?(TypeParameter)
      declared.is_a?(UnionType) || declared.module? || declared.is_a?(VirtualMetaclassType) ||
        declared.virtual_type != declared
    end

    # Records one body against `IyiMod.mono_body_key`.
    #
    # Source text rather than serialised IR, which is what IV.1's table asks
    # for. It is the same choice `Exports` already made and for the same
    # reason: the parser that read the module is the one that reads it back,
    # and a second grammar here is a second thing to keep correct. The text is
    # the *normalised* body rather than the file's, because that is what
    # survives to this point — which makes it worth checking that what comes
    # out still parses, and `spec/compiler/iyimod_spec.cr` does.
    # iyi: the macros a module declares, as source text, for `MacroBodies`
    # (SPEC.md IV.1).
    #
    # A macro is not a declaration a consumer may reach — `pub` does not take
    # one — and it is not code that could arrive as machine code either. It
    # travels because a *body* that travels calls it: the consumer compiles a
    # block-taking `run`, `run` writes `twice(n)`, and `twice` is this module's
    # macro. Without it the artifact is refused on a name its own module has.
    #
    # Rendered from the node rather than sliced out of the file, which is what
    # the bodies beside it do. What the parser produced is what a parser can
    # read back, and the alternative — remembering where in the file it was —
    # is a fact about a file the consumer does not have.
    #
    # Read off the *metaclass*, which is where a macro is declared: `macro
    # twice` in a module body is added to the module's metaclass, the same way
    # `def self.zero` is, and the type's own `macros` is empty for a file full
    # of them.
    private def collect_iyi_macros(program : Program, module_name : String) : Array(String)
      iyi_macros_on(program.iyi_module_type(module_name))
    end

    # The macros declared on one type, which is the same question one level in:
    # a class may declare a macro and a method of that class may call it, and
    # the method's body is what travels. Each with its doc comment
    # (`IyiMod.macro_source`), in the order of the macros themselves. With
    # *filename*, only those written there: a type this module reopens has
    # the macros of whoever declared it too.
    #
    # Its hooks as well — `macro inherited`, `included`, `extended`,
    # `method_added` — which `add_macro` files under `hooks` and not under
    # `macros`, so reading the one table carried none of them. Written back
    # as the macros they were, the consumer's own reading registers them
    # again, and a consumer's `class Mine < P` runs P's hook the way the
    # source build does: without it `Mine.new.kind` was `undefined method
    # 'kind' for Main::Mine`, and a registry hook added nothing and printed
    # `[]` where the source build printed `["Main::Mine"]`.
    private def iyi_macros_on(type : Type?, filename : String? = nil) : Array(String)
      macros = [] of Macro
      metaclass = type.try &.metaclass.as?(ModuleType)
      metaclass.try &.macros.try &.each_value do |overloads|
        overloads.each do |a_macro|
          macros << a_macro if filename.nil? || a_macro.location.try(&.original_read_from) == filename
        end
      end
      metaclass.try &.hooks.try &.each do |hook|
        macros << hook.macro if filename.nil? || hook.macro.location.try(&.original_read_from) == filename
      end
      macros.sort_by!(&.to_s).map { |a_macro| IyiMod.macro_source(a_macro) }
    end

    private def iyi_record_mono_body(program : Program, filename : String,
                                     container : String, signature : IyiMod::Signature,
                                     a_def : Def) : Nil
      key = IyiMod.mono_body_key(container, signature)
      text, positions = IyiMod.located_source(a_def.body)
      (program.iyi_mono_bodies[filename] ||= {} of String => String)[key] = text
      (program.iyi_mono_body_positions[filename] ||= {} of String => Array(IyiMod::SourcePosition))[key] = positions
    end

    # iyi: a type's own instance variables, for `TypeDecl#fields` (IV.2).
    #
    # Rendered from the resolved type rather than kept as the annotation the
    # author wrote, which is a departure from how signatures travel and is
    # deliberate: a field is not part of the surface a consumer writes against,
    # it is what the consumer has to *allocate*, and the resolved type is the
    # thing that answers that. For a generic type the resolution is in terms of
    # its own parameters — `List(T)`'s `@items` is `Array(T)` — which is what
    # lets the declaration stencil at any instantiation.
    #
    # In the order they were declared, which is not a presentation choice: it
    # is the layout. A field's offset is its position in this list, so the two
    # builds have to agree on it — sorting them by name was deterministic and
    # wrong, and it went unnoticed for as long as nothing the consumer compiled
    # touched a field of a type it had only imported. A block-taking method's
    # body is the first thing that does: the consumer's `add_route` wrote
    # `@routes` at the offset the producer's code reads `@filters` from.
    #
    # Deterministic all the same. What the sort was guarding against is a
    # hash's order being an accident, and this one is not — `instance_vars` is
    # insertion-ordered and the insertions are the declarations, in the order
    # the module's author wrote them.
    private def collect_iyi_fields(type : Type) : Array({String, String, String})
      fields = [] of {String, String, String}
      # `is_a?`, not `responds_to?`: every type answers `responds_to?(:instance_vars)`
      # because the base declares it as a raise, and an `enum` declared inside
      # an exported class (`Path::Kind`, `Colorize::ColorANSI`) ended `iyi doc`
      # on "BUG: ... doesn't implement instance_vars".
      return fields unless type.is_a?(InstanceVarContainer)

      # The default the module wrote, where it wrote one. In place beside the
      # field rather than after the others, because a field's position in this
      # list is its position in the layout. See `IyiMod::TypeDecl#fields`.
      defaults = {} of String => String
      if type.responds_to?(:instance_vars_initializers)
        type.instance_vars_initializers.try &.each do |initializer|
          defaults[initializer.name] = initializer.written
        end
      end

      type.instance_vars.each do |name, variable|
        # A variable whose type never resolved is a rule broken elsewhere, and
        # recorded as `?` rather than guessed at — the same convention an
        # unannotated signature takes, and equally visible in `mod dump`.
        resolved = variable.type?
        fields << {name, resolved ? iyi_type_name(resolved, type) : "?", defaults[name]? || ""}
      end
      fields
    end

    # iyi: the fields of *type* that this file declared, for a type the
    # module wrote under a name outside its own namespace.
    #
    # An instance variable the compiler makes for itself — `StaticArray`'s
    # `@buffer` — has no location in any file, and writing one back is
    # refused by the compiler that makes it. What this file wrote has a
    # location and it is this file.
    private def iyi_fields_written_in(type : Type,
                                      filename : String) : Array({String, String, String})
      return [] of {String, String, String} unless type.is_a?(InstanceVarContainer)
      written = type.instance_vars.each_with_object(Set(String).new) do |(name, variable), names|
        names << name if variable.location.try(&.original_read_from) == filename
      end
      collect_iyi_fields(type).select { |field| written.includes?(field[0]) }
    end

    # iyi: a resolved type as a *name*, which is not always how it prints.
    #
    # `IyiIO+` is how a virtual type prints and not a name anybody can write.
    # Rendered into a field declaration the parser read `IyiIO`, then `+` as
    # an operator, and the line after it as its operand: `@out : IyiIO+`
    # above a `def` was `can't declare def dynamically`, pointing at the def.
    # `std/io`'s `Hexdump` holds an `IyiIO+`, and `std/io` and `std/symbol`
    # both stopped there.
    #
    # Declaring the base is not a narrowing: an instance variable of a class
    # type holds that class *or a subclass*, so the consumer's own front end
    # puts the `+` back when it reads the declaration.
    #
    # The top level and a union's members, which is where the two shapes
    # measured are. A virtual type inside a generic argument —
    # `Array(IyiIO+)` — would still print as it prints; a rule that covers
    # what was measured is the one worth having.
    #
    # And global, every name in it, because the declaration is read inside
    # the module: `@pair : ::Tuple(Int32, Int32)` beside an `app/tuple` came
    # back `@pair : Tuple(Int32, Int32)` and the consumer said "App::Tuple is
    # not a generic type". *owner* is the type the name is written in, whose
    # parameters stay as they are. See `IyiMod.absolute_type`.
    private def iyi_type_name(type : Type, owner : Type) : String
      text =
        if type.is_a?(UnionType) && type.union_types.any? { |member| member.devirtualize != member }
          names = [] of String
          type.union_types.each { |member| names << member.devirtualize.to_s }
          names.join(" | ")
        else
          type.devirtualize.to_s
        end
      IyiMod.absolute_type(text, iyi_parameter_names(owner))
    end

    # iyi: a type's own class variables, for `TypeDecl#class_vars` (SPEC.md
    # IV.2).
    #
    # A class variable is a *global*. The methods that read one travel as this
    # module's machine code and refer to it by name, and the global they refer
    # to is defined in the main module — the one part of a build that never
    # travels. So a module with a `@@seen` failed R-1's own round trip: build,
    # delete the source, build again, and the link ended on
    # `undefined symbol: App::Counter::Tally::seen`.
    #
    # Its type comes from the resolved type for the same reason a field's does:
    # what a consumer needs is not the annotation somebody wrote, it is the
    # thing it has to allocate a global of.
    #
    # Its *value* does not. The initialiser has to run on the far side, so what
    # travels is the node as written — the same channel a module's top-level
    # code takes, and faithful for the same reason: normalisation rewrites
    # control flow, not literals.
    #
    # Own only, and `class_vars?` rather than `class_vars` says so. Looking one
    # up walks ancestors and *copies* what it finds onto the asking type, so a
    # module that merely reads `@@x` from an included module would otherwise
    # declare a second one of its own.
    private def collect_iyi_class_vars(type : Type) : Array(IyiMod::ClassVarDecl)
      class_vars = [] of IyiMod::ClassVarDecl
      return class_vars unless type.responds_to?(:class_vars?)

      type.class_vars?.try &.each do |name, variable|
        initialiser = variable.iyi_initialiser_source
        # `@[ThreadLocal]` travels with it: a consumer that declared the
        # variable without it writes to a different global than this module's
        # object code does. See `IyiMod::ClassVarDecl`.
        annotations = variable.thread_local? ? ["@[ThreadLocal]"] : [] of String
        # The same reading a field's type gets, and for the same reason.
        resolved = variable.type?
        class_vars << IyiMod::ClassVarDecl.new(name, resolved ? iyi_type_name(resolved, type) : "?",
          initialiser, annotations)
      end
      class_vars
    end

    # iyi: the class variables of *type* that this file declared, for a type
    # the module wrote under a name outside its own namespace. The same
    # question `iyi_fields_written_in` asks, and for the same reason: a
    # consumer cannot infer `@@temp_counter` from methods alone, and the
    # ones the compiler makes for itself are not this module's to write.
    private def iyi_class_vars_written_in(type : Type,
                                          filename : String) : Array(IyiMod::ClassVarDecl)
      return [] of IyiMod::ClassVarDecl unless type.responds_to?(:class_vars?)
      written = type.class_vars?.try &.each_with_object(Set(String).new) do |(name, variable), names|
        # The declaration's location, or the initialiser's where there is no
        # declaration: `@@temp_counter = 1000_u64` is written as an
        # assignment and has no `location` of its own, and it is exactly the
        # shape a consumer cannot infer.
        location = variable.location || variable.initializer.try(&.node.location)
        next unless location.try(&.original_read_from) == filename
        # A subclass's copy of an ancestor's variable carries the ancestor's
        # location. It is declared where the subclass is: a base class's
        # artifact reopening `class ::Lib::Sub::Sub` for it declared `Sub`
        # with no superclass, and `lib/sub`'s own artifact was refused.
        next if type.ancestors.any? { |ancestor| ancestor.responds_to?(:class_vars?) && ancestor.class_vars?.try &.has_key?(name) }
        names << name
      end
      return [] of IyiMod::ClassVarDecl unless written
      collect_iyi_class_vars(type).select { |class_var| written.includes?(class_var.name) }
    end

    # Measures what a compile costs when the prelude has already been analysed,
    # gated behind IYI_FORK_PROBE=1. Temporary instrumentation, like `Prof`.
    #
    # The parent runs the top-level passes over the prelude alone and forks. The
    # child then compiles the user program against a `Program` that already has
    # the prelude in it, so restoring the prelude costs it a `fork` — around a
    # millisecond, a floor no serialised `.iyimod` can beat. The child's elapsed
    # time is therefore the ceiling of the whole `.iyimod` idea, obtainable
    # without designing the format.
    #
    # Front-end only: the child stops after semantic analysis. Codegen and
    # linking are LLVM's and the linker's problem, and `.iyimod`'s object-code
    # section addresses them separately.
    #
    # Known limit: compiling the compiler itself still fails under both models —
    # a `NilAssertionError` in `add_instance_var_initializer` under the artifact
    # model, and an error during the top-level pass under the full one. The
    # split runs `TypeDeclarationProcessor` twice, and part of its work is
    # global rather than per-tree, so the second run does not see everything the
    # first established. The nine smaller programs in the gate do not exercise
    # that. This is the next thing to fix before the probe becomes a build
    # daemon, and it is a real defect rather than a measurement caveat.
    #
    # Set IYI_FORK_TRACE=1 to see how far the child gets, and
    # IYI_FORK_SELFTEST=1 to check the runtime facilities a build needs (file
    # write, flock, subprocess) before it starts.
    #
    # Two models, because they answer different questions:
    #
    # * `IYI_FORK_PROBE=1` — the artifact exactly as Part IV describes it. The
    #   parent runs only the *top-level* passes over the prelude, so the child
    #   still walks the combined tree in every pass after that, and three passes
    #   still walk the whole type graph. That residual is the work a `.iyimod`
    #   would not remove on its own.
    #
    # * `IYI_FORK_PROBE=full` — the artifact *plus* prelude-aware passes. The
    #   parent analyses the prelude completely and the child touches only its
    #   own nodes. This prices IV.1a's third row: what the later passes would
    #   have to become for the front end to reach its floor.
    #
    #   It is 10× faster than the artifact model on the small programs in the
    #   gate, where it also reports what a normal compile reports and emits an
    #   object with an identical symbol table.
    #
    #   It does not work on real code, and the reason is structural rather than
    #   incidental: analysing the prelude *through `main`* and then declaring new
    #   types into it re-enters machinery that assumes declaration precedes
    #   typing. Subclassing a prelude type is enough to trip it — see SPEC.md
    #   IV.1e. Part IV's artifact carries types and signatures, not typed method
    #   bodies, so this model measures more than `.iyimod` restores. Treat its
    #   numbers as a ceiling on a configuration that does not work.
    #
    #   One trap, because it looks like a soundness failure and is not. Give
    #   codegen only the user tree and it dies with:
    #
    #     Missing __crystal_raise_overflow function
    #
    #   That is a `fun` in `src/raise.cr`, and codegen emits `fun`s and top-level
    #   code by walking the AST — so the prelude's tree has to reach codegen no
    #   matter what the front end did with it. That is the artifact's
    #   object-code section, not its analysis cache: the two need the prelude for
    #   different reasons.
    private def prelude_fork_probe(sources : Array(Source), output_filename : String) : NoReturn
      {% unless flag?(:without_mt) %}
        STDERR.puts "IYI_FORK_PROBE needs a single-threaded compiler: make crystal sequential_codegen=1"
        exit 1
      {% else %}
        program = new_program(sources)
        full = ENV["IYI_FORK_PROBE"]? == "full"

        prelude_elapsed = Time.instant
        location = Location.new(program.filename, 1, 1)
        prelude_node = program.normalize(Expressions.new([Require.new(prelude).tap(&.iyi_prelude=(true)).at(location)] of ASTNode))
        prelude_node, prelude_processor = program.top_level_semantic(prelude_node)
        if full
          # Keep what it returns: the cleanup transformer rewrites the tree, and
          # codegen needs the rewritten one — the original still holds an
          # unexpanded `require`.
          prelude_node = program.semantic_after_top_level(prelude_node, prelude_processor, cleanup: !no_cleanup?)
        end
        prelude_taken = prelude_elapsed.elapsed
        @progress_tracker.clear

        probe_trace "[probe] parent: forking\n"
        pid = Crystal::System::Process.fork do
          probe_trace "[probe] child: alive\n"
          if ENV["IYI_FORK_SELFTEST"]?
            # Which runtime facility does a forked child actually lose? Each of
            # these is something a build needs, so whichever hangs is the one
            # standing between the probe and a real build daemon.
            probe_trace "[probe] selftest: file write\n"
            File.write("/tmp/iyi_probe_selftest", "x")
            probe_trace "[probe] selftest: flock\n"
            File.open("/tmp/iyi_probe_selftest", "w") { |f| f.flock_exclusive { } }
            probe_trace "[probe] selftest: subprocess\n"
            ::Process.run("true", shell: true)
            probe_trace "[probe] selftest: all passed\n"
          end
          child_elapsed = Time.instant
          begin
            nodes = sources.map do |source|
              program.requires.add source.filename
              parse(program, source).as(ASTNode)
            end
            probe_trace "[probe] child: parsed\n"
            user_node = program.normalize(Expressions.from(nodes))

            # Continue with the parent's processor: `Socket` is declared here but
            # includes `IO::Buffered`, which was declared there, and only a
            # shared processor gives the class the module's instance variables.
            user_node, processor = program.top_level_semantic(user_node, processor: prelude_processor)
            probe_trace "[probe] child: top level done\n"

            result = if full
                       # Prelude fully analysed in the parent, including its class-var
                       # check, so the child finishes over its own nodes alone.
                       program.semantic_after_top_level(user_node, processor, cleanup: !no_cleanup?)
                     else
                       # The prelude was processed by the parent's own processor, so its
                       # class-var check has to be threaded through as well, or the child
                       # would skip a check a normal compile performs.
                       combined = Expressions.from([prelude_node, user_node] of ASTNode)
                       program.semantic_after_top_level(combined, processor,
                         cleanup: !no_cleanup?, also_check: prelude_processor)
                     end
            probe_trace "[probe] child: semantic done\n"

            # Proving the child's typed program is *codegen-able* is a stronger
            # claim than proving it reports the same diagnostics, so
            # IYI_FORK_CODEGEN=1 goes on to emit object code. Pair it with
            # `--cross-compile` and expect it to write the object and then hang:
            # everything after the emit spawns a subprocess, which is the one
            # thing the forked child cannot do. Kill it and compare the object.
            #
            # It is a verification tool, not a timing one — it never completes,
            # so it stays off by default and out of every measurement.
            if !@no_codegen && ENV["IYI_FORK_CODEGEN"]?
              # Codegen emits `fun` definitions and top-level code by walking the
              # AST, so it needs the prelude's tree even when the front end did
              # not. That is not a fudge: it is what Part IV's object-code
              # section means — the prelude's machine code comes from the
              # artifact rather than from re-analysing its source. Skipping the
              # prelude in the *front end* is the claim under test; skipping it
              # in codegen too would just be leaving the program half-emitted.
              to_emit = full ? Expressions.from([prelude_node, result] of ASTNode) : result
              codegen program, to_emit, sources, output_filename
              probe_trace "[probe] child: codegen done\n"
            end
          rescue ex : Iyi::CodeError
            # Same decision the driver makes in `Command#run`, so the child's
            # diagnostics are byte-identical to a normal compile's.
            ex.color = color? && Colorize.default_enabled?(STDOUT, STDERR)
            ex.error_trace = show_error_trace?
            STDERR.puts ex
            report_probe(prelude_taken, child_elapsed.elapsed)
            STDOUT.flush
            STDERR.flush
            LibC._exit 1
          end

          report_probe(prelude_taken, child_elapsed.elapsed)
          STDOUT.flush
          STDERR.flush
          LibC._exit 0
        end

        status = ::Process.new(Crystal::System::Process.new(pid.not_nil!)).wait
        exit status.exit_code
      {% end %}
    end

    # Unbuffered and allocation-free, so it still reports if the child is wedged
    # on the event loop or on the collector. Pass string literals only.
    # Resolved in the parent, before the fork, so the child never has to touch
    # ENV (which allocates) just to decide whether to trace.
    PROBE_TRACE = !ENV["IYI_FORK_TRACE"]?.nil?

    private def probe_trace(msg : String) : Nil
      return unless PROBE_TRACE
      LibC.write(2, msg.to_unsafe.as(Void*), LibC::SizeT.new(msg.bytesize))
    end

    private def report_probe(prelude_taken : Time::Span, child_taken : Time::Span) : Nil
      @progress_tracker.clear
      Prof.report
      STDERR.puts
      STDERR.puts "=== IYI_FORK_PROBE ==="
      STDERR.puts "prelude top level (parent, paid once) #{prelude_taken}"
      STDERR.puts "front end with prelude already analysed #{child_taken}"
    end

    # Runs the semantic pass on the given source, without generating an
    # executable nor analyzing methods. The returned `Program` in the result will
    # contain all types and methods. This can be useful to generate
    # API docs, analyze type relationships, etc.
    #
    # Raises `Iyi::CodeError` if there's an error in the
    # source code.
    #
    # Raises `InvalidByteSequenceError` if the source code is not
    # valid UTF-8.
    def top_level_semantic(source : Source | Array(Source)) : Result
      source = [source] unless source.is_a?(Array)
      adopt_header_root(source)
      program = new_program(source)
      node = parse program, source
      node, _ = program.top_level_semantic(node)

      @progress_tracker.clear
      print_macro_run_stats(program)

      Result.new program, node
    end

    # Set maximum level of optimization.
    def release!
      @release_requested = true
      @optimization_mode = OptimizationMode::O3
      @single_module = true
    end

    def release?
      @optimization_mode.o3? && @single_module
    end

    # iyi: how many partitions an optimised single module is cut into, when
    # `IYI_RELEASE_PARTITIONS` says; otherwise nil, and the module's size
    # decides (`ReleasePartition.partition_count`). `1` keeps the one module
    # of every build before partitioning, which is the broken copy
    # `bench/release_cores.sh` holds the default against; `0` is the size's
    # count anywhere.
    #
    # Windows keeps the one module unless told: there the JSON benchmark
    # still ran 1.015x its one-module time cut at the default, best of 45
    # interleaved runs, and the median of three bests of 15 was 1.033x, on
    # Windows 11, 12 logical processors (the user's machine), where the
    # same one-module binary run against itself came out at 0.995x and
    # 1.002x. On macOS 26.6, Apple M2 Pro, 10 cores (the user's machine),
    # 1.012x and 1.011x.
    private def release_partitions : Int32?
      if count = ENV["IYI_RELEASE_PARTITIONS"]?.try(&.to_i?)
        return count == 0 ? nil : count.clamp(1, ReleasePartition::MAX_PARTITIONS)
      end
      1 if @codegen_target.win32?
    end

    # iyi: the largest function, in instructions before optimisation, a
    # partition gets a local copy of to inline
    # (`ReleasePartition::IMPORT_LIMIT`), when `IYI_RELEASE_IMPORT` says.
    private def release_import : Int32
      ENV["IYI_RELEASE_IMPORT"]?.try(&.to_i?).try { |limit| Math.max(limit, 0) } || ReleasePartition::IMPORT_LIMIT
    end

    # iyi: the same for an `available_externally` copy
    # (`ReleasePartition::INLINE_LIMIT`), when `IYI_RELEASE_INLINE` says.
    # `IYI_RELEASE_IMPORT=0 IYI_RELEASE_INLINE=0` copies nothing but what
    # LLVM must inline and what goes with a copy, and `IYI_RELEASE_INLINE=0`
    # nothing external: the broken copies `bench/release_cores.sh` holds the
    # import against.
    private def release_inline : Int32
      ENV["IYI_RELEASE_INLINE"]?.try(&.to_i?).try { |limit| Math.max(limit, 0) } || ReleasePartition::INLINE_LIMIT
    end

    # iyi: how small a share of a partition one function and its inner
    # callees may grow to (`ReleasePartition::GROUP_SHARE`), when
    # `IYI_RELEASE_GROUP` says. `IYI_RELEASE_GROUP=0` lets a group grow
    # whatever its size, as 0.22.0 did: the broken copy
    # `bench/release_cores.sh` holds the balance against.
    private def release_group : Int32
      ENV["IYI_RELEASE_GROUP"]?.try(&.to_i?).try { |share| Math.max(share, 0) } || ReleasePartition::GROUP_SHARE
    end

    private def new_program(sources)
      @program = program = Program.new
      program.iyi_prelude = prelude.ends_with?("iyi/prelude")
      program.compiler = self
      program.filename = sources.first.filename
      program.codegen_target = codegen_target
      program.target_machine = create_target_machine
      program.crystal_library = crystal_library?
      program.flags << "release" if release?
      program.flags << "debug" unless debug.none?
      program.flags << "static" if static?
      program.flags.concat @flags
      program.define_crystal_constants
      program.wants_doc = wants_doc? || !@emit_iyimod.nil?
      program.color = color?
      program.stdout = stdout
      program.show_error_trace = show_error_trace?
      program.progress_tracker = @progress_tracker
      program.warnings = @warnings
      program.iyi_file_overrides = @iyi_file_overrides
      program.iyi_project_root = @iyi_project_root
      program.iyi_header_root = @iyi_header_root
      program.parse_ahead_threads = @n_threads.clamp(..ParseAhead::THREADS)
      program.optimization_mode = @optimization_mode
      program.iyi_module_dir = @use_iyimod
      program.iyi_prefers_source = @iyi_prefers_source
      program.iyi_wants_object_code = !@no_codegen
      program.iyi_rewrites_artifacts = !@emit_iyimod.nil?
      program.iyi_cuts_off = @iyi_cutoff && !@emit_iyimod.nil?
      # iyi: the manifest, if the root the entry is answered from has one
      # (III.7, `Compiler.entry_root_of`) — or the table a tool prepared,
      # which wins because the tool resolved the *user's* manifest and the
      # entry may be a dependency with none.
      # A manifest failure is a build error with the manifest's name in it,
      # not a compiler bug banner.
      if table = @iyi_mod_table
        program.iyi_mod_table = table
      elsif entry = sources.first?
        begin
          program.iyi_mod_table = Mod::Installer.table_for(Compiler.entry_root_of(entry.filename, entry.code))
        rescue ex : Mod::ModError
          raise Error.new(ex.message)
        end
      end
      program.iyi_root_package = iyi_root_package_of(sources)
      program
    end

    # iyi: the program's own package (`Program#iyi_root_package`): the
    # module path the manifest at the root names - the root a tool set, or
    # the one the entry is answered from, which is where the table above
    # was read - and that directory. Nil where there is no manifest; one
    # that does not parse was refused by the table already, or is a tool's
    # to refuse.
    private def iyi_root_package_of(sources : Array(Source)) : {String, String}?
      root = @iyi_project_root || sources.first?.try { |entry| Compiler.entry_root_of(entry.filename, entry.code) }
      return nil unless root
      manifest = File.join(root, Mod::Installer::MANIFEST)
      return nil unless File.file?(manifest)
      {Mod::ModFile.parse(File.read(manifest), manifest).path, root}
    rescue Mod::ModError
      nil
    end

    private def parse(program, sources : Array)
      @progress_tracker.stage("Parse") do
        nodes = sources.map do |source|
          # We add the source to the list of required file,
          # so it can't be required again
          program.requires.add source.filename
          parse(program, source).as(ASTNode)
        end
        nodes = Expressions.from(nodes)

        # Prepend the prelude to the parsed program
        location = Location.new(program.filename, 1, 1)
        nodes = Expressions.new([Require.new(prelude).tap(&.iyi_prelude=(true)).at(location), nodes] of ASTNode)

        # And normalize
        program.normalize(nodes)
      end
    end

    private def parse(program, source : Source)
      parser = program.new_parser(source.code)
      parser.filename = source.filename
      parser.wants_doc = program.wants_doc?
      # The entry is a module of the program's own package as much as a
      # file it imports is (`SemanticVisitor#import_file`).
      if module_path = Compiler.module_header_of(source.code)
        parser.iyi_package_name = program.iyi_record_module_package(module_path,
          program.iyi_root_package_name_for(module_path, source.filename))
      end
      parser.parse
    rescue ex : InvalidByteSequenceError
      # iyi: whichever language the file is written in. A `.iyi` file full of
      # bytes that are not text was reported as "not a valid Crystal source
      # file", which names the other language for a file this one was asked
      # to read - the identity `bench/identity_floor.py` exists to keep.
      language = source.filename.ends_with?(".iyi") ? "iyi" : "Crystal"
      # iyi: raised, never printed and exited on here. `Lsp::Analysis`
      # compiles in the language server's own worker, and one `.iyi` file
      # saved as Windows-1254 ended that worker with exit 1 and its sentence
      # written to a buffer nobody read; and `check -f json`, which writes
      # data (`Command#json_report`), got the sentence as text. Whoever
      # compiles says it their way.
      raise Error.new("file '#{Iyi.relative_filename(source.filename)}' is not a valid #{language} source file: #{ex.message}")
    end

    private def bc_flags_changed?(output_dir)
      bc_flags_changed = true
      current_bc_flags = "#{@codegen_target}|#{@mcpu}|#{@mattr}|#{@link_flags}|#{@mcmodel}"
      # iyi: the back-edge checks go in after the bitcode is compared, so
      # the flags that change their form change no bitcode, and a build
      # with one reused the objects of one without (`preempt_checks`).
      current_bc_flags += "|preempt_check_accessor" if @flags.includes?("preempt_check_accessor")
      current_bc_flags += "|preempt_anchor_entry" if @flags.includes?("preempt_anchor_entry")
      bc_flags_filename = "#{output_dir}/bc_flags#{optimization_mode.suffix}"
      if File.file?(bc_flags_filename)
        previous_bc_flags = File.read(bc_flags_filename).strip
        bc_flags_changed = previous_bc_flags != current_bc_flags
      end
      File.write(bc_flags_filename, current_bc_flags)
      bc_flags_changed
    end

    private def codegen(program, node : ASTNode, sources, output_filename)
      {% if LibLLVM::IS_LT_130 %}
        if @codegen_target.architecture == "aarch64"
          stderr.puts "Error: Target #{@codegen_target} requires a Crystal compiler built with LLVM 13 or a later version."
          exit 1
        end
      {% end %}

      # iyi: the output must not be a file this build read. The command
      # layer refuses an entry named as its own output before anything
      # runs; a module the entry imports, or an artifact it compiled
      # against, is only known now - and linking the program over either
      # would replace it in silence, which is what `-o good.iyi good.iyi`
      # did to its source. Before the first object is written.
      if File.exists?(output_filename) && (read = program.requires.find { |filename| Iyi.same_file?(filename, output_filename) })
        raise Iyi::Error.new("#{Iyi.relative_filename(read)} is a file this build read, and linking the program " \
                             "over it would replace it. Name the program something else")
      end

      # iyi: a `--release` build that writes artifacts keeps a unit per type:
      # an artifact's object code is its type's unit, and under one module
      # there is none - the `.iyimod` said "object code (none)" and a
      # consumer failed to link against it. A cross-compile and an `--emit`
      # still write one module, which is the one file they answer.
      #
      # iyi: a `--release` build that *links* artifacts keeps a unit per type
      # too. One module gives every symbol the program defines internal
      # linkage - the type ids, the class variables, `__iyi_raise_overflow`, the
      # collector's globals - and an artifact's object code refers to them by
      # name from outside that module, so `a + b` in an imported module's
      # body was `undefined reference to '__iyi_raise_overflow'` at link.
      single_module = @cross_compile || !@emit_targets.none? ||
                      (@single_module && @emit_iyimod.nil? && program.iyi_artifact_objects.empty?)
      # iyi: the IR keeps the names of its local values and blocks only for a
      # build that prints it (`--emit`, `--ll`, `DUMP`, `IYI_DEBUG_CODEGEN`).
      # Nothing else reads them: an object is the same bytes without them,
      # and the bitcode compared for reuse is smaller.
      discard_value_names = @emit_targets.none? && !dump_ll? && !ENV["DUMP"]? && !ENV["IYI_DEBUG_CODEGEN"]?
      llvm_modules = @progress_tracker.stage("Codegen (crystal)") do
        modules = program.codegen node, debug: debug, frame_pointers: frame_pointers,
          single_module: single_module, discard_value_names: discard_value_names
        # iyi: recursion's checks go in before optimisation (SPEC.md
        # III.4.13, part 9; `PreemptChecks.mark_recursion`).
        if program.iyi_preempt_flag
          Prof.span("  codegen: mark recursion") { PreemptChecks.mark_recursion(modules.values.map(&.mod), program.iyi_preempt_funs) }
        end
        modules
      end
      check_iyi_demands program

      # Held from here until `codegen_held` has read the last object out of
      # it: the reuse below decides on files that must still be there at the
      # link (`CacheDir#hold`).
      output_dir = CacheDir.instance.directory_for(sources)
      @cache_hold = CacheDir.instance.hold(output_dir)

      bc_flags_changed = bc_flags_changed? output_dir
      target_triple = target_machine.triple

      units = llvm_modules.map do |type_name, info|
        llvm_mod = info.mod
        llvm_mod.target = target_triple
        CompilationUnit.new(self, program, type_name, llvm_mod, output_dir, bc_flags_changed, verify: !single_module)
      end

      # iyi: one optimised module is cut into partitions that are optimised
      # on as many cores (`ReleasePartition`). Not for a cross-compile or an
      # `--emit`, which each answer with the one module's file, and not
      # where the partitions would need LLVM's legacy pass manager.
      {% unless LibLLVM::IS_LT_130 %}
        if single_module && !@cross_compile && @emit_targets.none? && !@optimization_mode.o0? && units.size == 1
          @progress_tracker.stage("Codegen (partition)") do
            units.first.partition(release_partitions, release_import, release_inline, release_group)
          end
        end
      {% end %}

      {% if LibLLVM::IS_LT_170 %}
        # initialize the legacy pass manager once in the main thread/process
        # before we start codegen in threads (MT) or processes (fork)
        init_llvm_legacy_pass_manager unless optimization_mode.o0?
      {% end %}

      if @cross_compile
        cross_compile program, units, output_filename
      else
        units = codegen program, units, output_filename, output_dir

        {% if flag?(:darwin) %}
          run_dsymutil(output_filename) unless debug.none?
        {% end %}

        {% if flag?(:msvc) %}
          copy_dlls(program, output_filename) unless static?
        {% end %}
      end

      CacheDir.instance.cleanup if @cleanup

      units
    end

    private def run_dsymutil(filename)
      dsymutil = Process.find_executable("dsymutil")
      return unless dsymutil

      @progress_tracker.stage("dsymutil") do
        Process.run(dsymutil, ["--flat", filename])
      end
    end

    private def copy_dlls(program, output_filename)
      not_found = nil
      output_directory = File.dirname(output_filename)

      program.each_dll_path do |path, found|
        if found
          dest = File.join(output_directory, File.basename(path))
          begin
            place_dll(path, dest)
          rescue ex : File::Error
            stderr << "Warning: " << dest << " is not the DLL the program was linked against (" << path << ") and could not be replaced: " << ex.message << '\n'
          end
        else
          not_found ||= [] of String
          not_found << path
        end
      end

      if not_found
        stderr << "Warning: The following DLLs are required at run time, but Crystal is unable to locate them in IYI_LIBRARY_PATH, the compiler's directory, or PATH: "
        not_found.sort!.join(stderr, ", ")
      end
    end

    # iyi: a DLL already beside the program is kept only when it is the one
    # the link resolved. Crystal's #14315 kept whatever stood there by that
    # name, so that a DLL a running program holds did not fail the write,
    # and so it kept an older build's DLL too. `crystal spec` and `iyi run`
    # link into the cache directory, and `iyi test` into %TEMP%, one each
    # for the machine: on Windows 11, 12 logical processors (the user's
    # machine) the cache's LLVM-C.dll, 53,079,552 bytes and copied there on
    # 2026-09-17, stood beside the compiler spec program linked against
    # .build's, 55,308,800 bytes (LLVM 23.1.1), which then died before its
    # first line with 0xC0000139, STATUS_ENTRYPOINT_NOT_FOUND - "Process
    # terminated abnormally, the cause is unknown" from `crystal spec` - and
    # passed with .build's DLL beside it. The copy carries its source's
    # modification time, so the same size and time is the same DLL, at two
    # stats a build. A loaded DLL refuses a delete but not a rename, so one
    # a running program holds is moved aside, and the asides a replacement
    # left before go once nothing holds them.
    private def place_dll(source : String, dest : String) : Nil
      info = File.info(source)
      if existing = File.info?(dest)
        return if existing.size == info.size && existing.modification_time == info.modification_time

        directory = File.dirname(dest)
        aside = "#{File.basename(dest)}.old-"
        Dir.each_child(directory) do |name|
          next unless name.starts_with?(aside)
          File.delete?(File.join(directory, name)) rescue nil
        end
        begin
          File.delete(dest)
        rescue File::Error
          File.rename(dest, "#{dest}.old-#{Process.pid}")
        end
      end
      File.copy(source, dest)
      File.utime(info.modification_time, info.modification_time, dest)
    end

    private def cross_compile(program, units, output_filename)
      unit = units.first
      llvm_mod = unit.llvm_mod

      @progress_tracker.stage("Codegen (bc+obj)") do
        optimize llvm_mod, target_machine unless @optimization_mode.o0?
        WasmRoots.run(llvm_mod) if @codegen_target.architecture == "wasm32"
        preempt_checks llvm_mod, program.iyi_preempt_flag

        unit.write_ir
        unit.emit(@emit_targets, emit_base_filename || output_filename)

        target_machine.emit_obj_to_file llvm_mod, output_filename
      end
      object_names = [output_filename]
      output_filename = output_filename.rchop(unit.object_extension)
      _, command, args = linker_command(program, object_names, output_filename, nil)
      print_command(command, args)
    end

    private def print_command(command, args)
      stdout.puts command.sub(%("${@}"), args && Process.quote(args))
    end

    private def linker_command(program : Program, object_names, output_filename, output_dir, expand = false)
      if program.has_flag? "msvc"
        lib_flags = program.lib_flags(@cross_compile)
        lib_flags = expand_lib_flags(lib_flags) if expand

        linker, link_args = program.msvc_compiler_and_flags
        # MSVC link and lld-link are spoken to directly; drivers pass what
        # follows `/link` through to their linker.
        linker_name = File.basename(linker).downcase
        direct = {"link.exe", "link", "lld-link.exe", "lld-link"}.includes?(linker_name)
        reproducible_linker = direct || {"cl.exe", "cl", "clang-cl.exe", "clang-cl"}.includes?(linker_name)

        object_arg = Process.quote_windows(object_names)
        output_arg = Process.quote_windows(direct ? "/OUT:#{output_filename}" : "/Fe#{output_filename}")

        linker = Process.quote_windows(linker)
        link_args.map! { |arg| Process.quote_windows(arg) }

        link_args << "/DEBUG:FULL /PDBALTPATH:%_PDB%" unless debug.none?
        link_args << "/Brepro" if reproducible_linker
        link_args << "/INCREMENTAL:NO /STACK:0x800000"
        link_args << lib_flags
        @link_flags.try { |flags| link_args << flags }

        {% if flag?(:msvc) %}
          unless @cross_compile
            extra_suffix = static? ? "-static" : "-dynamic"
            search_result = Loader.search_libraries(Process.parse_arguments_windows(link_args.join(' ').gsub('\n', ' ')), extra_suffix: extra_suffix)
            if not_found = search_result.not_found?
              raise CompilerError.new("Cannot locate the .lib files for the following libraries: #{not_found.join(", ")}", :FAILURE)
            end

            link_args = search_result.remaining_args.concat(search_result.library_paths).map { |arg| Process.quote_windows(arg) }
          end
        {% end %}

        args = %(/nologo #{object_arg} #{output_arg} #{direct ? "" : "/link "}#{link_args.join(' ')}).gsub("\n", " ")
        cmd = "#{linker} #{args}"

        if cmd.to_utf16.size > 32000
          # The command line would be too big, pass the args through a UTF-16-encoded file instead.
          # TODO: Use a proper way to write encoded text to a file when that's supported.
          # The first character is the BOM; it will be converted in the same endianness as the rest.
          #
          # iyi: one argument to a line when it is `link.exe` that reads it.
          # The linker refuses a line of 131,072 characters or more - "LNK1170:
          # line in command file contains 135135 or more characters", linking
          # Crystal's library specs - where `cl.exe` read the same one-line
          # file and wrote its own for the linker it started.
          if direct
            lines = ["/nologo"]
            object_names.each { |name| lines << Process.quote_windows(name) }
            lines << output_arg
            link_args.each { |arg| lines << arg.gsub("\n", " ") }
            args = lines.join("\r\n")
          end
          args_16 = "\ufeff#{args}".to_utf16
          args_bytes = args_16.to_unsafe_bytes

          args_filename = "#{output_dir}/linker_args.txt"
          File.write(args_filename, args_bytes)
          cmd = "#{linker} #{Process.quote_windows("@" + args_filename)}"
        end

        {linker, cmd, nil}
      elsif program.has_flag? "wasm32"
        # iyi: the compiler driver rather than `wasm-ld`, because a wasi program
        # is more than the module. wasi-libc's `crt1.o` is what exports `_start`
        # and calls `__main_argc_argv`; `wasm-ld -lc` on its own links a module
        # with no entry, which every host refuses to start. Only the driver knows
        # where its sysroot keeps that object, so naming the driver is the only
        # way to print a command that produces a program.
        link_flags = @link_flags || ""
        if program.has_flag? "wasi"
          link_flags += " --target=wasm32-wasi"
          {Compiler.default_linker, %(#{Compiler.default_linker} "${@}" -o #{Process.quote_posix(output_filename)} #{link_flags} #{program.lib_flags(@cross_compile)}), object_names}
        else
          link_flags += " --export=__stack_pointer" if program.iyi_wasm_tasks_reached?
          # A browser does not use DWARF at runtime. Preserve function names for
          # host stack traces, and keep full debug information when -d is asked.
          # Track --release itself so "--release -O z" gets the same policy.
          link_flags += " --strip-debug" if @release_requested && @debug == Debug::Default
          {"wasm-ld", %(wasm-ld "${@}" -o #{Process.quote_posix(output_filename)} --no-entry #{link_flags}), object_names}
        end
      elsif program.has_flag? "avr"
        link_flags = @link_flags || ""
        link_flags += " --target=avr-unknown-unknown -mmcu=#{@mcpu} -Wl,--gc-sections"
        {Compiler.default_linker, %(#{Compiler.default_linker} "${@}" -o #{Process.quote_posix(output_filename)} #{link_flags} #{program.lib_flags(@cross_compile)}), object_names}
      elsif program.has_flag?("win32") && program.has_flag?("gnu")
        link_flags = @link_flags || ""
        link_flags += " -Wl,--stack,0x800000"
        link_flags = use_modern_linker(link_flags)
        lib_flags = program.lib_flags(@cross_compile)
        lib_flags = expand_lib_flags(lib_flags) if expand
        cmd = %(#{Compiler.default_linker} #{Process.quote_windows(object_names)} -o #{Process.quote_windows(output_filename)} #{link_flags} #{lib_flags}).gsub('\n', ' ')

        if cmd.size > 32000
          # The command line would be too big, pass the args through a file instead.
          # GCC response file does not interpret those args as shell-escaped
          # arguments, we must rebuild the whole command line
          args_filename = "#{output_dir}/linker_args.txt"
          File.open(args_filename, "w") do |f|
            object_names.each do |object_name|
              f << object_name.gsub(GCC_RESPONSE_FILE_TR) << ' '
            end
            f << "-o " << output_filename.gsub(GCC_RESPONSE_FILE_TR) << ' '
            f << link_flags << ' ' << lib_flags
          end
          cmd = "#{Compiler.default_linker} #{Process.quote_windows("@" + args_filename)}"
        end

        {Compiler.default_linker, cmd, nil}
      else
        link_flags = @link_flags || ""
        link_flags += " -rdynamic"

        if program.has_flag?("freebsd") || program.has_flag?("openbsd")
          # pkgs are installed to usr/local/lib but it's not in LIBRARY_PATH by
          # default; we declare it to ease linking on these platforms:
          link_flags += " -L/usr/local/lib"
        end

        link_flags = use_modern_linker(link_flags)
        lib_flags = program.lib_flags(@cross_compile)

        if direct = iyi_direct_link_command(object_names, output_filename, link_flags, lib_flags)
          return direct
        end

        {Compiler.default_linker, %(#{Compiler.default_linker} "${@}" -o #{Process.quote_posix(output_filename)} #{link_flags} #{lib_flags}), object_names}
      end
    end

    # iyi: the link without the driver that works out how to do it.
    #
    # `cc` does not link. It computes a command — the dynamic linker's path,
    # `Scrt1.o`, `crti.o`, `crtbeginS.o`, the `-L` directories, `-lgcc -lc` and
    # the rest — and runs `collect2`, which scans the objects for constructors
    # and runs `ld`. Measured here, linking `hello.iyi`: 0.129 s through `cc`
    # and **0.014 s** running the same `ld` command directly. The linker is not
    # the cost and never was; three of them come out between 0.009 s and
    # 0.023 s. The driver and its scanner are 0.11 s of every build.
    #
    # So the driver is asked *once* for the command and the compiler runs `ld`
    # itself from then on. `cc -###` prints that command without linking
    # anything — including for object files that do not exist, which is what
    # makes a reusable template possible: the placeholder marks where this
    # build's objects go.
    #
    # `clang` does this already: it has no `collect2` and execs the linker
    # itself, which is why it measures 0.092 s where `cc` measures 0.129 s.
    # Skipping the scan is not a shortcut around something needed — a program
    # linked this way runs, and every clang-linked binary on the machine was
    # made without it.
    #
    # Nil when anything is unfamiliar, and the driver is used as before. The
    # template is cached against the flags it was computed for; a link that
    # fails with it is retried through the driver and the template is marked
    # unusable, so a machine this does not suit pays one extra link once.
    private def iyi_direct_link_command(object_names, output_filename, link_flags, lib_flags)
      return nil if @cross_compile
      return nil if @iyi_link_driver_only
      return nil if ENV["IYI_LINK_DRIVER"]?
      return nil unless Compiler.default_linker == "cc"
      # Where it has been measured, and nowhere else. The shape this parses is
      # a GNU driver's: `collect2`, an LTO plugin, `-fuse-ld=`. A macOS `cc`
      # prints `ld64` with different arguments, and the template would either
      # fail and fall back — one wasted link per set of flags — or work by
      # accident. Somebody with the machine to measure it can widen this.
      return nil unless codegen_target.linux?

      template = iyi_link_template(link_flags, lib_flags)
      return nil unless template

      linker, prefix, suffix = template
      output = Process.quote_posix(output_filename)
      command = "#{linker} #{prefix.gsub(IYI_LINK_OUTPUT, output)} \"${@}\" #{suffix.gsub(IYI_LINK_OUTPUT, output)}"
      @iyi_direct_link = true
      {linker, command, object_names}
    end

    # What stands where this build's objects and output go in the template.
    IYI_LINK_OBJECTS = "IYI-OBJECTS-PLACEHOLDER.o"
    IYI_LINK_OUTPUT  = "IYI-OUTPUT-PLACEHOLDER"

    # The linker command the driver would have built, as {linker, before, after}.
    private def iyi_link_template(link_flags, lib_flags)
      # The trailing number is the template's format: 2 since a `$`, `"` or `\`
      # the driver printed escaped stopped keeping its backslash, so a template
      # written by a compiler that kept it is not read as this one's.
      key = ::Crystal::Digest::MD5.hexdigest(
        "#{Compiler.default_linker}\n#{link_flags}\n#{lib_flags}\n#{codegen_target}\n2")
      # One file per set of flags, rather than one file: two programs in a
      # directory that link different libraries would otherwise take turns
      # overwriting each other's answer and asking the driver again each time.
      cache = CacheDir.instance.join("#{CacheDir::LINK_TEMPLATE}#{key}")
      @iyi_link_template_key = key

      # Read as one: the cache's rotation may remove the file between a
      # look and a read (`CacheDir#cleanup_used`), and a missing template is
      # one more question to the driver, not a failed build.
      stored = begin
        File.read(cache).split('\n')
      rescue File::Error
        nil
      end
      if stored && stored[0]? == key && stored[1]? == iyi_link_inputs_fingerprint(stored[3]?)
        CacheDir.instance.used(cache)
        return nil if stored[2]? == "unusable"
        if (linker = stored[2]?) && (prefix = stored[3]?) && (suffix = stored[4]?)
          return {linker, prefix, suffix}
        end
      end

      template = iyi_ask_driver_for_link_template(link_flags, lib_flags)
      linker, prefix, suffix = template if template
      stamp = iyi_link_inputs_fingerprint(prefix)
      iyi_store_link_template(key, template ? "#{key}\n#{stamp}\n#{linker}\n#{prefix}\n#{suffix}" : "#{key}\n#{stamp}\nunusable")
      template
    end

    # What the template was computed against, so that a toolchain moving under
    # it is noticed rather than linked with.
    #
    # The template names absolute paths — `Scrt1.o`, `crti.o`, `crtbeginS.o`
    # and the directories around them — and a `libc` or `gcc` upgrade changes
    # them. Each is stat'ed, which is microseconds on files this local, and the
    # answer goes in beside the template: if one has moved, the driver is asked
    # again. Without this, an upgrade turns into a link failure, then a
    # fallback, and then a build that quietly uses the slow path for as long as
    # the flags stay the same.
    private def iyi_link_inputs_fingerprint(prefix : String?) : String
      return "" unless prefix
      stamped = String.build do |io|
        prefix.split(' ').each do |token|
          next unless token.ends_with?(".o") && token.starts_with?('/')
          io << token << ':'
          if info = File.info?(token)
            io << info.size << ':' << info.modification_time.to_unix
          else
            io << "gone"
          end
          io << '\n'
        end
      end
      ::Crystal::Digest::MD5.hexdigest(stamped)
    end

    # Asks the driver what it would run, and turns it into a template.
    #
    # Everything it prints is kept except the parts that belong to the driver
    # rather than to the link: the LTO plugin it loads into `collect2`, and the
    # `-fuse-ld=` that told it which linker to pick — which is read here to
    # pick the same one.
    private def iyi_ask_driver_for_link_template(link_flags, lib_flags)
      probe = "#{Compiler.default_linker} #{IYI_LINK_OBJECTS} -o #{IYI_LINK_OUTPUT} #{link_flags} #{lib_flags} -###"
      printed = IO::Memory.new
      status = Process.run(probe, shell: true, output: Process::Redirect::Close, error: printed)
      return nil unless status.success?

      line = printed.to_s.lines.reverse.find do |candidate|
        candidate.includes?(IYI_LINK_OBJECTS) && candidate.includes?(IYI_LINK_OUTPUT)
      end
      return nil unless line

      arguments = Process.parse_arguments(line.strip)
      return nil if arguments.size < 3

      linker = "ld"
      kept = [] of String
      skip_next = false
      arguments.each_with_index do |argument, index|
        next if index.zero?
        if skip_next
          skip_next = false
          next
        end
        case argument
        when "-plugin"
          skip_next = true
        when .starts_with?("-plugin-opt=")
          # the driver's, not the link's
        when .starts_with?("-fuse-ld=")
          named = "ld.#{argument.lchop("-fuse-ld=")}"
          return nil unless Process.find_executable(named)
          linker = named
        else
          kept << argument
        end
      end

      objects_at = kept.index(IYI_LINK_OBJECTS)
      return nil unless objects_at
      return nil unless Process.find_executable(linker)

      before = kept[0, objects_at].map { |argument| Process.quote_posix(argument) }.join(' ')
      after = kept[(objects_at + 1)..].map { |argument| Process.quote_posix(argument) }.join(' ')
      {linker, before, after}
    end

    # The key of the template this build looked up (`iyi_link_template`).
    @iyi_link_template_key : String?

    # Records that the template does not work here, so the next build does not
    # try it. Called after a direct link failed, before the driver links.
    #
    # Under the key the template was looked up by. It was computed again here
    # from `@link_flags` alone, without the `-rdynamic` (and any `-fuse-ld=`)
    # the link adds before the lookup, so the mark went to a file nobody
    # reads and every build tried the failing template again, then the
    # driver: two links a build where one was meant to be paid once
    # (`bench/rebuild_reuse.py` step 9: a linker counting its calls was
    # called by each of three builds; now by the first alone).
    private def iyi_disable_direct_link : Nil
      if key = @iyi_link_template_key
        # An empty fingerprint, which is what a template with no inputs has: the
        # reader computes the same for this file and so believes it.
        iyi_store_link_template(key, "#{key}\n\nunusable")
      end
      @iyi_direct_link = false
      @iyi_link_driver_only = true
    end

    # Writes a template whole: to a file of this process's, renamed over the
    # template, so a build reading it meanwhile finds the old one or the new
    # one and never half of either. A template that cannot be stored is
    # asked for again next time.
    private def iyi_store_link_template(key : String, text : String) : Nil
      cache = CacheDir.instance.join("#{CacheDir::LINK_TEMPLATE}#{key}")
      temporary = "#{cache}.#{Process.pid}.tmp"
      File.write(temporary, text)
      File.rename(temporary, cache)
    rescue File::Error | IO::Error
      if temporary
        File.delete?(temporary) rescue nil
      end
    end

    # Tests if `mold` or `lld` are available and prefers them as linkers over
    # the default `ld`. Only works when `cc` is the linker driver and can be
    # disabled with `--link-flags=-fuse-ld=bfd`.
    private def use_modern_linker(link_flags)
      return link_flags unless Compiler.default_linker == "cc"
      return link_flags if link_flags.includes?("-fuse-ld=")

      flag = modern_linker_flag
      flag.empty? ? link_flags : link_flags + " " + flag
    end

    # iyi: which of `mold` and `lld` this machine has, asked once per `PATH`
    # rather than once per build.
    #
    # `Process.find_executable` walks `PATH`, and a name that is *not* there
    # costs a stat in every entry of it. That is a millisecond on an ordinary
    # Linux box and it is not one under WSL, where `PATH` carries the Windows
    # directories and a stat across that filesystem takes about 6 ms: measured
    # here, 0.062 s to fail to find `mold` and the same again to fail to find
    # `ld.lld`. Two searches, every build, on a warm build whose whole figure
    # is 0.30 s — **a third of it went looking for linkers nobody installed**,
    # and it was invisible because passing any `-fuse-ld=` skips this and made
    # the alternative look like the faster linker.
    #
    # The answer is written next to the object cache and read back while the
    # `PATH` it was found under is unchanged. Changing `PATH` re-asks, which is
    # what installing one of these usually does; installing one *into* a
    # directory already on `PATH` does not, and the escape hatches are
    # `--link-flags=-fuse-ld=mold` and deleting the file.
    private def modern_linker_flag : String
      path = ENV["PATH"]? || ""
      key = ::Crystal::Digest::MD5.hexdigest(path)
      cache = CacheDir.instance.join("linker-probe")

      if remembered = File.file?(cache) ? File.read(cache).split('\n', 2) : nil
        return remembered[1]? || "" if remembered[0]? == key
      end

      answer =
        if Process.find_executable("mold")
          "-fuse-ld=mold"
        elsif Process.find_executable("ld.lld")
          "-fuse-ld=lld"
        else
          ""
        end

      # Written and then renamed, because builds share a cache directory and a
      # half-written answer read by another one is a build linked with
      # something nobody chose. A cache that cannot be written at all is a slow
      # build rather than a failed one, which is the right way round for
      # something nobody asked for.
      begin
        staging = "#{cache}.#{Process.pid}"
        File.write(staging, "#{key}\n#{answer}")
        File.rename(staging, cache)
      rescue
      end

      answer
    end

    private GCC_RESPONSE_FILE_TR = {
      " ":  %q(\ ),
      "'":  %q(\'),
      "\"": %q(\"),
      "\\": "\\\\",
    }

    # iyi: linker flags may run `` `command` ``. Compiled once here, not per
    # call, and through Iyi::Rx, the compiler's own engine, so this file is
    # not one of the reasons pcre2 stays on the link line (SPEC.md III.10).
    private BACKTICK_SUBCOMMAND = Rx::Pattern.compile("`(.*?)`")

    private def expand_lib_flags(lib_flags)
      Rx.gsub(lib_flags, BACKTICK_SUBCOMMAND) do |match|
        # The group sits between the two backticks, so it always participated.
        command = match[1].not_nil!
        BuildInputs.current.try &.cannot("a linker flag runs `#{command}`, and what that read cannot be listed")
        begin
          error_io = IO::Memory.new
          output = Process.run(command, shell: true, output: :pipe, error: error_io) do |process|
            process.output.gets_to_end
          end
          unless $?.success?
            error_io.rewind
            raise CompilerError.new("Error executing subcommand for linker flags: #{command.inspect}: #{error_io}", :FAILURE)
          end
          output.chomp
        rescue exc
          raise CompilerError.new("Error executing subcommand for linker flags: #{command.inspect}: #{exc}", :FAILURE)
        end
      end
    end

    private def codegen(program, units : Array(CompilationUnit), output_filename, output_dir)
      object_names = units.flat_map &.object_filenames
      object_names.concat write_iyi_artifact_objects(program, output_dir)

      @progress_tracker.stage("Codegen (bc+obj)") do
        if units.size == 1 && units.first.partitioned?
          partitioned_codegen(units.first)
        else
          @progress_tracker.stage_progress_total = units.size

          n_threads = @n_threads.clamp(1..units.size)

          if n_threads == 1
            sequential_codegen(units)
          else
            parallel_codegen(units, n_threads)
          end

          if units.size == 1
            units.first.emit(@emit_targets, emit_base_filename || output_filename)
          end
        end
      end

      # We check again because maybe this directory was created in between (maybe with a macro run)
      if Dir.exists?(output_filename)
        raise CompilerError.new("can't use `#{output_filename}` as output filename because it's a directory", :USAGE_ERROR)
      end

      output_filename = File.expand_path(output_filename)

      # iyi: a build that exists to fill a boundary does not link.
      #
      # The keep file is not a program anybody runs — it is there so codegen
      # emits the methods a consumer will call, and what the boundary needs is
      # the objects rather than the executable they would have gone into.
      # Linking them is waste when it works and worse when it does not: forcing
      # the whole of `IO`'s surface produces a program that will not link, on
      # `Crystal::EventLoop::Polling` internals a demand-driven build never
      # reaches — and the units are written after the link, so a boundary that
      # had everything it needed got nothing.
      if emit_bind && iyi_keep
        @progress_tracker.clear
        return units
      end

      @progress_tracker.stage("Codegen (linking)") do
        Dir.cd(output_dir) do
          begin
            run_linker *linker_command(program, object_names, output_filename, output_dir, expand: true), busy_output: output_filename
          rescue ex : CompilerError
            # A link the compiler built itself, on a machine where that does
            # not work: the driver is asked to do it instead and the template
            # is marked unusable, so this is paid once rather than every build.
            raise ex unless @iyi_direct_link
            iyi_disable_direct_link
            run_linker *linker_command(program, object_names, output_filename, output_dir, expand: true), busy_output: output_filename
          end
        end
      end

      units
    end

    # iyi: unpacks the object files imported artifacts carried, into the same
    # directory the build's own units go to, and returns their names for the
    # link (SPEC.md IV.1g).
    #
    # Written out rather than handed to the linker from memory because a linker
    # takes paths. They are named after the module and the unit so that two
    # modules carrying a unit for the same type — which cannot happen under
    # R-3, and which a corrupt or hand-made artifact could still ask for —
    # collide as two files rather than as one silently overwritten.
    private def write_iyi_artifact_objects(program, output_dir) : Array(String)
      names = [] of String
      extension = codegen_target.object_extension

      program.iyi_artifact_objects.each do |module_name, units|
        units.each do |unit|
          name = "iyimod-#{safe_object_name(module_name)}-#{safe_object_name(unit.name)}#{extension}"
          path = File.join(output_dir, name)

          # Only when it is not already there. This runs on every build, and
          # the file it writes is a copy of bytes that came out of an artifact
          # whose hash the build already checked — so the second build of an
          # unchanged program was writing the module's machine code out again
          # to link exactly what it linked last time. Measured on the Kemal
          # port: a warm build from artifacts was 10% slower than the same
          # build from source, and this was the difference.
          #
          # Sized first because a size that differs settles it without reading,
          # and the bytes after that because a truncated or half-written copy
          # from a killed build has to be replaced rather than linked.
          info = File.info?(path)
          same = info && info.size == unit.code.size &&
                 File.open(path, "rb", &.getb_to_end) == unit.code
          File.write(path, unit.code) unless same

          names << name
        end
      end

      names
    end

    # A module path or a type name as a filename. Neither is one — `app/greeter`
    # has a separator in it and `List(Int32)` has parentheses — and the point is
    # only that two different names cannot produce one file.
    private def safe_object_name(name : String) : String
      # iyi: the `gsub(/[^A-Za-z0-9_]/)` written out, char by char — same map
      # (`A-Za-z0-9_` kept, anything else `-<ord>`, non-ASCII included), but
      # no regex engine behind it (zero-dep).
      String.build do |io|
        name.each_char do |char|
          if char == '_' || char.ascii_alphanumeric?
            io << char
          else
            io << '-' << char.ord
          end
        end
      end
    end

    private def sequential_codegen(units)
      units.each do |unit|
        unit.compile
        @progress_tracker.stage_progress += 1
      end
    end

    private def parallel_codegen(units, n_threads)
      {% if !flag?(:without_mt) %}
        raise "LLVM isn't multithreaded and cannot fork compiler in multithread mode." unless LLVM.multithreaded?
        mt_codegen(units, n_threads)
      {% else %}
        sequential_codegen(units)
      {% end %}
    end

    # iyi: the partitions of one optimised module (`ReleasePartition`), on as
    # many threads as there are partitions or `--threads` allows. Each reads
    # the module's bitcode into a context of its own, so nothing is shared
    # but the bitcode, which nobody writes.
    private def partitioned_codegen(unit)
      @progress_tracker.stage_progress_total = unit.partitions
      if unit.prepare_partitions
        partitions = Array.new(unit.partitions) { |index| index }
        n_threads = @n_threads.clamp(1..unit.partitions)
        {% if !flag?(:without_mt) %}
          if n_threads > 1
            raise "LLVM isn't multithreaded and cannot fork compiler in multithread mode." unless LLVM.multithreaded?
            mt_run(partitions, n_threads) { |index| unit.compile_partition(index) }
            partitions.clear
          end
        {% end %}
        partitions.each do |index|
          unit.compile_partition(index)
          @progress_tracker.stage_progress += 1
        end
      end
      unit.finish_partitions
    end

    # iyi: two rounds on the same threads. Measured on samples/iyi/cores.iyi,
    # a debug build from a cold cache on Linux (12 vCPU VM, release compiler,
    # `IYI_PROF=1` and five interleaved builds per row, 2026-11-04).
    #
    # The first prepares every unit (`CompilationUnit#prepare`): writes its
    # bitcode, compares that with the cache's, and verifies the module of a
    # unit that compiles. Writing and comparing ran the way Crystal ran them,
    # on the main thread, one unit after another, feeding the workers as it
    # went, and then each worker read the bitcode back into a fresh context
    # before compiling, because its modules once shared contexts.
    # Here each has its own (`CodeGenVisitor#type_module`), so a worker
    # compiles the module the visitor built. Writing 404 units' bitcode was
    # 155 ms of the main thread, and verifying them 64 ms more before it; the
    # round that does both takes 25 ms. Reading the bitcode back cost 38 ms of
    # the stage (0.361 s against 0.323, best of five).
    #
    # The second compiles the units whose bitcode changed, the largest first.
    # The order they came in is the order the visitor met their types, and
    # left the largest unit (`Std::Tls::TlsClient`, 212 ms of a 3.3 s round)
    # to start whenever it came up. Bitcode size is the measure of a unit's
    # work that is known before it starts, and taking the largest first is
    # what bounds a round by its largest unit rather than by where that unit
    # stood: in the order they came the stage took 0.373 s, largest first
    # 0.323.
    #
    # What is written does not change: a unit's object is a function of its
    # module alone, and the order only decides which thread writes it. The
    # 404 objects of the build are the same bytes as before the change.
    private def mt_codegen(units, n_threads)
      Prof.span("bc+obj: prepare") { mt_run(units, n_threads, progress: false, &.prepare) }
      compiled, reused = units.partition(&.compiles?)
      # A unit whose bitcode did not change still goes through `compile`,
      # which writes no object for it: that is what marks it reused for
      # `--stats` and writes its `.ll` under `--emit llvm-ir`.
      reused.each(&.compile)
      @progress_tracker.stage_progress += reused.size
      compiled = compiled.map_with_index { |unit, index| {unit, index} }
        .sort_by! { |(unit, index)| {-unit.bitcode_size, index} }
        .map(&.[0])
      Prof.span("bc+obj: compile") { mt_run(compiled, n_threads, &.compile) }
    end

    # *jobs* done by *work* on *n_threads* threads of their own, taken in the
    # order given, each counted in the stage's progress when *progress* is
    # set.
    #
    # iyi: threads of their own (`Fiber::ExecutionContext::Isolated`), each
    # taking the next index from one counter, rather than fibers of the
    # default context receiving from a channel. A fiber the channel wakes is
    # queued on the waking thread, and the default context wakes another
    # thread to steal it only when none is spinning (`Parallel#wake_scheduler`):
    # the round that prepares samples/iyi/cores.iyi's 405 units, 171 ms of
    # work all told and none of it over 8 ms, took 103 ms on 12 vCPUs (Linux,
    # VM) and as long whatever count of fibers it was given (2, 4, 8 and 12:
    # 139, 136, 141 and 140 ms), so about two ran at once. On threads it takes
    # 25 ms, and the whole stage went from 0.605 s to 0.323 (best of five
    # cold builds).
    private def mt_run(jobs : Array(T), n_threads, progress = true, &work : T ->) forall T
      following = Atomic(Int32).new(0)
      mutex = Thread::Mutex.new

      # iyi: kept, and raised after the workers are done.
      #
      # An exception in a spawned fiber prints itself and takes the fiber down,
      # and the build carried on to the link — which then reported the object
      # files nobody had written as the linker failing to find them. That is a
      # codegen failure told as a link failure, and it cost an hour of reading
      # linker output. The forking path already reports its workers' failures;
      # this is the same, for the threads.
      #
      # The first job's failure in *jobs*' order, not the first to happen:
      # which thread fails first is the machine's choice, and two builds of
      # one broken program have to say the same thing.
      failure = nil.as({Int32, Exception}?)

      workers = Array.new(n_threads.clamp(..jobs.size)) do |worker|
        Fiber::ExecutionContext::Isolated.new("codegen-#{worker}") do
          while (index = following.add(1)) < jobs.size
            begin
              work.call(jobs[index])
            rescue ex
              mutex.synchronize do
                failure = {index, ex} if failure.nil? || index < failure.not_nil![0]
              end
              next
            end
            mutex.synchronize { @progress_tracker.stage_progress += 1 } if progress
          end
        end
      end
      workers.each &.wait

      if found = failure
        ex = found[1]
        raise CompilerError.new("a codegen thread failed: #{ex.message} (#{ex.class})")
      end
    end

    private def print_macro_run_stats(program)
      return unless @progress_tracker.stats?
      return if program.compiled_macros_cache.empty?

      puts
      puts "Macro runs:"
      program.compiled_macros_cache.each do |filename, compiled_macro_run|
        print " - "
        print filename
        print ": "
        if compiled_macro_run.reused
          print "reused previous compilation (#{compiled_macro_run.elapsed})"
        else
          print compiled_macro_run.elapsed
        end
        if stats = program.macro_run_stats[filename]?
          print ", #{stats.runs} #{stats.runs == 1 ? "run" : "runs"} in #{stats.elapsed - compiled_macro_run.elapsed}"
          print ", #{stats.reused} reused" if stats.reused > 0
        end
        puts
      end
    end

    private def print_codegen_stats(units)
      return unless @progress_tracker.stats?
      return unless units

      reused = units.count(&.reused_previous_compilation?)

      puts
      puts "Codegen (bc+obj):"
      case reused
      when units.size
        puts " - all previous .o files were reused"
      when .zero?
        puts " - no previous .o files were reused"
      else
        puts " - #{reused}/#{units.size} .o files were reused"
        puts
        puts "These modules were not reused:"
        units.each do |unit|
          next if unit.reused_previous_compilation?
          puts " - #{unit.original_name} (#{unit.name}.bc)"
        end
      end
      # iyi: how evenly a `--release` build was cut (`ReleasePartition`):
      # what the partitions own before optimisation, the smallest and the
      # largest, which `bench/release_cores.sh` reads.
      units.each do |unit|
        next unless plan = unit.plan
        owned = plan.owned
        puts " - #{unit.name}: #{plan.count} partitions owning #{owned.min} to #{owned.max} of #{owned.sum} instructions"
      end
    end

    getter(target_machine : LLVM::TargetMachine) do
      create_target_machine
    end

    # iyi: on x86 an innermost loop starts on a 32-byte boundary, where LLVM
    # aligns every loop to 16. Where a hot loop lands decides how fast it
    # runs, and any change before it moves it: `bench/runtime.py`'s
    # arithmetic loop, the same instructions, ran 0.32 s at offsets 0 to 12
    # of a 64-byte line, 0.43 s at 13 to 16 and 0.30 s from 17 on. Cut into
    # partitions it drew one of the slow offsets, 1.29x its one-module time
    # best of 30 interleaved on a shared 12-vCPU Linux VM, and aligned the
    # same cut ran 0.99x. What alignment leaves is 0 against 32: 1.07x in
    # one cut on Windows 11, 12 logical processors (the user's machine).
    # The padding is 1.5% of `samples/iyi/cores.iyi`'s text on Linux,
    # 1480302 bytes to 1502862, and 1.1% of its binary on Windows. LLVM's
    # own option, there since LLVM 12 and read as code is generated; parsed
    # once a process, before its first target machine.
    @@loops_aligned = false

    def create_target_machine
      {% unless LibLLVM::IS_LT_120 %}
        if !@@loops_aligned && @codegen_target.architecture.in?("x86_64", "i386")
          @@loops_aligned = true
          LLVM.parse_command_line_options({"", "-x86-experimental-pref-innermost-loop-alignment=5"})
        end
      {% end %}
      @codegen_target.to_target_machine(@mcpu || "", @mattr || "", @optimization_mode, @mcmodel)
    rescue ex : ArgumentError
      stderr.print colorize("Error: ").red.bold
      stderr.print "llc: "
      stderr.puts ex.message
      exit 1
    end

    {% if LibLLVM::IS_LT_170 %}
      property! pass_manager_builder : LLVM::PassManagerBuilder

      private def init_llvm_legacy_pass_manager
        registry = LLVM::PassRegistry.instance
        registry.initialize_all

        builder = LLVM::PassManagerBuilder.new
        builder.size_level = 0

        case optimization_mode
        in .o3?
          builder.opt_level = 3
          builder.use_inliner_with_threshold = 275
        in .o2?
          builder.opt_level = 2
          builder.use_inliner_with_threshold = 275
        in .o1?
          builder.opt_level = 1
          builder.use_inliner_with_threshold = 150
        in .o0?
          # default behaviour, no optimizations
        in .os?
          builder.opt_level = 2
          builder.size_level = 1
          builder.use_inliner_with_threshold = 50
        in .oz?
          builder.opt_level = 2
          builder.size_level = 2
          builder.use_inliner_with_threshold = 5
        end

        @pass_manager_builder = builder
      end

      private def optimize_with_pass_manager(llvm_mod)
        fun_pass_manager = llvm_mod.new_function_pass_manager
        pass_manager_builder.populate fun_pass_manager
        fun_pass_manager.run llvm_mod

        module_pass_manager = LLVM::ModulePassManager.new
        pass_manager_builder.populate module_pass_manager
        module_pass_manager.run llvm_mod
      end
    {% end %}

    # iyi: the back-edge checks of a program with a pool, put in after
    # optimisation so they keep no loop from being vectorised (SPEC.md
    # III.4.13, part 9; `PreemptChecks`). `-Dpreempt_check_accessor` builds
    # darwin's and Windows' checks as they were first, an accessor call at
    # every back-edge: the broken copy bench/parallel_exercise.sh catches in
    # the release build's IR, its tight loops' checks calling the accessor.
    # `-Dpreempt_anchor_entry` makes darwin's anchor in the entry block, as
    # it was before it moved to where loops are entered: the broken copy
    # the same gate's short-copy step catches calling the accessor there.
    protected def preempt_checks(llvm_mod, flag : String?) : Nil
      return unless flag
      PreemptChecks.accessor_only = @flags.includes?("preempt_check_accessor")
      PreemptChecks.anchor_at_entry = @flags.includes?("preempt_anchor_entry")
      PreemptChecks.run(llvm_mod, flag, @codegen_target.linux?, @codegen_target.architecture == "aarch64")
    end

    protected def optimize(llvm_mod, target_machine)
      {% if LibLLVM::IS_LT_130 %}
        optimize_with_pass_manager(llvm_mod)
      {% else %}
        optimization_mode = @optimization_mode
        optimization_mode = OptimizationMode::O2 if optimization_mode.os? || optimization_mode.oz?

        LLVM::PassBuilderOptions.new do |options|
          LLVM.run_passes(llvm_mod, "default<#{optimization_mode}>", target_machine, options)
        end
      {% end %}
    end

    # iyi: *busy_output*, on Windows, is the program the link writes. A
    # program that ran just before the build is held by Smart App Control's
    # services from a moment after it exits (`Iyi.move_aside_if_busy`), so
    # the check the build began with can find it free and the link then
    # stop at "LNK1104: cannot open file": 6 of 60 builds begun right after
    # a run of the program, on a Windows 11 machine whose Smart App Control
    # evaluates, and 0 of 60 with this. That link's output is held back,
    # the program waited for, and the link run once more; its words are
    # printed only if it is not.
    private def run_linker(linker_name, command, args, busy_output : String? = nil)
      print_command(command, args) if verbose?
      # iyi: the files the linker will read, for the up-to-date check.
      BuildInputs.current.try &.linked(command, args)

      said = nil
      complained = nil
      {% if flag?(:win32) %}
        if busy_output && !@cross_compile
          said = IO::Memory.new
          complained = IO::Memory.new
        end
      {% end %}
      errors = complained || STDERR
      begin
        {% if flag?(:win32) %}
          Process.run(command, args, shell: true,
            input: Process::Redirect::Close, output: said || Process::Redirect::Inherit, error: Process::Redirect::Pipe) do |process|
            process.error.each_line(chomp: false) do |line|
              # iyi: the three `gsub(/... -l(\S+)\b/, "... \\1 hint")` rewrites,
              # by hand — the compiler's own code must not be what links pcre2
              # (zero-dep). A matching line gets the same hint; any other line
              # passes through unchanged, byte for byte.
              line = linker_library_hint(line, "cannot find -l")
              line = linker_library_hint(line, "unable to find library -l")
              line = linker_library_hint(line, "library not found for -l")
              errors << line
            end
          end
        {% else %}
          if stale_build?
            tokens = Process.parse_arguments_posix(command)
            argv = [] of String
            tokens.each do |token|
              if token == "${@}"
                argv.concat(args) if args
              else
                argv << token
              end
            end
            if argv.empty?
              raise CompilerError.new("empty linker command")
            end
            Process.run(argv[0], argv[1..], shell: false,
              input: Process::Redirect::Close, output: Process::Redirect::Inherit, error: Process::Redirect::Pipe) do |process|
              process.error.each_line(chomp: false) do |line|
                line = linker_library_hint(line, "cannot find -l")
                line = linker_library_hint(line, "unable to find library -l")
                line = linker_library_hint(line, "library not found for -l")
                STDERR << line
              end
            end
          else
            Process.run(command, args, shell: true,
              input: Process::Redirect::Close, output: Process::Redirect::Inherit, error: Process::Redirect::Pipe) do |process|
              process.error.each_line(chomp: false) do |line|
                line = linker_library_hint(line, "cannot find -l")
                line = linker_library_hint(line, "unable to find library -l")
                line = linker_library_hint(line, "library not found for -l")
                STDERR << line
              end
            end
          end
        {% end %}
      rescue exc : File::AccessDeniedError | File::NotFoundError
        linker_not_found exc.class, linker_name
      end

      status = $?
      if said && busy_output && status.exit_code? == 1104 && Iyi.move_aside_if_busy(busy_output)
        return run_linker(linker_name, command, args)
      end
      STDOUT << said.to_s if said
      STDERR << complained.to_s if complained
      unless status.success?
        exit_code = status.exit_code?
        case exit_code
        when 126
          linker_not_found File::AccessDeniedError, linker_name
        when 127
          linker_not_found File::NotFoundError, linker_name
        when nil
          # abnormal exit
          exit_code = 1
        end
        raise CompilerError.new("execution of command failed with exit status #{status}: #{command}", status: exit_code)
      end
    end

    # Appends the "install the development package" hint to linker errors of
    # the form `#{marker}NAME` (`cannot find -lfoo` and friends). The regex
    # this replaces read `#{marker}(\S+)\b`: NAME is the longest non-blank run
    # after the marker that ends on a word boundary — `-lfoo!` hints about
    # `foo` — and a line without such a match is returned unchanged.
    private def linker_library_hint(line : String, marker : String) : String
      io = IO::Memory.new
      copied = 0
      search = 0
      while found = line.index(marker, search)
        tail = line[found + marker.size..]
        run_end = 0
        while (char = tail[run_end]?) && !char.whitespace?
          run_end += 1
        end

        # \b trims the run from the right until its last char sits on a word
        # boundary, exactly the greedy capture's own backtracking
        name_end = run_end
        while name_end > 0 && !word_boundary?(tail, name_end)
          name_end -= 1
        end

        if name_end > 0
          name = tail[0, name_end]
          hint = colorize("(this usually means you need to install the development package for lib#{name})").yellow.bold
          io << line[copied...found] << marker << name << ' ' << hint
          copied = search = found + marker.size + name_end
        else
          search = found + 1
        end
      end
      io << line[copied..]
      io.to_s
    end

    # `\b` between `string[name_end - 1]` and `string[name_end]?` (end of
    # string reads as non-word): a boundary iff exactly one side is a word
    # character. The regex ran UCP, where word chars are Unicode letters,
    # digits and `_` — `Char#alphanumeric?` plus `_`.
    private def word_boundary?(string : String, name_end : Int) : Bool
      before = word_char?(string[name_end - 1])
      after = string[name_end]?
      before != (after ? word_char?(after) : false)
    end

    private def word_char?(char : Char) : Bool
      char.alphanumeric? || char == '_'
    end

    private def linker_not_found(exc_class, linker_name)
      verbose_info = "\nRun with `--verbose` to print the full linker command." unless verbose?
      case exc_class
      when File::AccessDeniedError
        raise CompilerError.new("Could not execute linker: `#{linker_name}`: Permission denied#{verbose_info}", :FAILURE)
      else
        raise CompilerError.new("Could not execute linker: `#{linker_name}`: File not found#{verbose_info}", :FAILURE)
      end
    end

    # iyi: `color?` says whether the *caller* wants colour; this says whether
    # anything can read it. The three error paths that print through here —
    # a source file that is not text, a missing linker, a missing library —
    # colourised whatever they were writing into, so `iyi check` down a pipe
    # answered `\e[31;1mError: \e[39;22m…`, and those bytes reached a JSON
    # payload an agent parses (`iyi mcp`'s tool results) and every log a
    # redirect keeps. The `CodeError` path one screen up has consulted
    # `Colorize.default_enabled?` all along; this is the same question,
    # asked of the streams this compiler was actually given.
    private def colorize(obj)
      obj.colorize.toggle(@color && Colorize.default_enabled?(stdout, stderr))
    end

    private def stale_check(program : Program, node : ASTNode, source_or_sources) : Bool
      return false unless stale_build? || @stale_drop || @stale_dump_elements

      result = Stale::Check.run(self, program, node, source_or_sources)
      result.hit?
    end

    private def stale_cross_check(program : Program, source_or_sources) : Nil
      reach = program.stale_reach
      recorder = program.stale_recorder
      return unless reach && recorder

      reach.cross_check(recorder)

      if (result = program.stale_check_result) && (key_file = @stale_key)
        Stale::KeyFile.write_out(
          path: key_file,
          phase: "linked",
          test_root: result.test_root,
          test_path: result.test_path,
          local: result.local_mode_build,
          portable: result.portable_mode_build,
          not_reusable: result.not_reusable,
          hit: result.hit,
          blocked: result.blocked?,
          reach: reach,
          rg3: result.rg3,
          inputs_refusal: Stale::Check.inputs_refusal
        )
      elsif key_file = @stale_key
        primary_source = source_or_sources.is_a?(Array) ? source_or_sources.first : source_or_sources
        test_root = "src"
        entry_root = Compiler.entry_root_of(primary_source.filename, primary_source.code)
        test_path = ::Path[primary_source.filename].relative_to(entry_root).to_s
        test_path = test_path[2..-1] if test_path.starts_with?("./")
        closure = program.stale_closure_result || Effects.closure_check(program, reach)
        Stale::KeyFile.write_out(key_file, phase: "linked", test_root: test_root, test_path: test_path, reach: reach,
          not_reusable: closure.not_reusable, rg3: closure.rg3_sites)
      end

      unless reach.mismatch.empty?
        raise Error.new("reach mismatch: #{reach.mismatch.join(", ")}")
      end
    end

    # An LLVM::Module with information to compile it.
    class CompilationUnit
      getter compiler
      getter name
      getter original_name
      getter llvm_mod
      property? reused_previous_compilation = false
      getter object_extension : String
      @memory_buffer : LLVM::MemoryBuffer?
      @must_compile : Bool?
      # The bytes of the unit's bitcode, which is what `mt_codegen` orders
      # units by: known once `prepare` has run.
      getter bitcode_size = 0
      @object_name : String?
      @bc_name : String?
      @preempt_flag : String?
      getter plan : ReleasePartition::Plan?

      # *verify*: whether `prepare` verifies the module, which it does for a
      # unit per type; one module is verified by `CodeGenVisitor#finish`.
      def initialize(@compiler : Compiler, program : Program, @name : String,
                     @llvm_mod : LLVM::Module, @output_dir : String, @bc_flags_changed : Bool,
                     @verify : Bool = false)
        @name = "_main" if @name == ""
        @original_name = @name
        @name = String.build do |str|
          @name.each_char do |char|
            case char
            when 'a'..'z', '0'..'9', '_'
              str << char
            when 'A'..'Z'
              # Because OSX has case insensitive filenames, try to avoid
              # clash of 'a' and 'A' by using 'A-' for 'A'.
              str << char << '-'
            else
              str << char.ord
            end
          end
        end

        if @name.size > 50
          # 17 chars from name + 1 (dash) + 32 (md5) = 50
          @name = "#{@name[0..16]}-#{::Crystal::Digest::MD5.hexdigest(@name)}"
        end

        @name = "#{@name}#{@compiler.optimization_mode.suffix}"
        @object_extension = compiler.codegen_target.object_extension
        @preempt_flag = program.iyi_preempt_flag
      end

      def generate_bitcode
        @memory_buffer ||= llvm_mod.write_bitcode_to_memory_buffer.tap do |buffer|
          @bitcode_size = buffer.to_slice.size
        end
      end

      # iyi: everything that happens to the module the visitor built before it
      # is compiled: its bitcode written, and that compared with the last
      # build's, which decides whether it is compiled at all, and the module
      # verified, when the visitor did not and it compiles. It touches this
      # unit's module alone, and that module has a context of its own
      # (`CodeGenVisitor#type_module`), so any thread may run it, every unit's
      # at once (`mt_codegen`).
      #
      # Verified after the comparison, and only when the unit compiles. A
      # unit whose bitcode is the last build's, byte for byte, is the module
      # that build verified: a `.bc` reaches the cache only from a module that
      # passed (`compile` after this, `prepare_partitions` after `finish`
      # verified the one module), and the verifier's answer is a function of
      # the module, so asking it again could only say what it said then. A
      # module that fails stops the build here, before its bitcode is kept.
      # A one-line edit to iyi-benchmarks' medium project compiles 1 of 374
      # units, and verifying the other 373 was 20 to 22 ms of processor time
      # (Linux, 12 vCPU VM, 21 interleaved rebuilds, 2026-11-22).
      def prepare : Nil
        return unless @must_compile.nil?
        @must_compile = must_compile = must_compile?
        @llvm_mod.verify if @verify && must_compile
      end

      # Whether `compile` will write an object rather than reuse the last
      # build's. Asks `prepare` first.
      def compiles? : Bool
        prepare
        @must_compile.not_nil!
      end

      # To compile a file we first generate a `.bc` file and then create an
      # object file from it. These `.bc` files are stored in the cache
      # directory.
      #
      # On a next compilation of the same project, and if the compile flags
      # didn't change (a combination of the target triple, mcpu and link flags,
      # amongst others), we check if the new `.bc` file is exactly the same as
      # the old one. In that case the `.o` file will also be the same, so we
      # simply reuse the old one. Generating an `.o` file is what takes most
      # time.
      #
      # However, instead of directly generating the final `.o` file from the
      # `.bc` file, we generate it to a temporary name (`.o.tmp`) and then we
      # rename that file to `.o`. We do this because the compiler could be
      # interrupted while the `.o` file is being generated, leading to a
      # corrupted file that later would cause compilation issues. Moving a file
      # is an atomic operation so no corrupted `.o` file should be generated.
      def compile
        if compiles?
          update_bitcode_cache
          compile_to_object
        else
          @reused_previous_compilation = true
          write_ir
        end
      end

      # iyi: cuts the module into partitions (`ReleasePartition`), which then
      # stand in for it: each is optimised and compiled on its own, and their
      # objects are what links. Nothing changes when the module is too small
      # to be worth cutting.
      def partition(count : Int32?, import_limit : Int32, inline_limit : Int32, group_share : Int32) : Nil
        named = @preempt_flag.try { |flag| PreemptChecks.named(flag) } || [] of String
        @plan = ReleasePartition.plan(llvm_mod, count, named, import_limit, inline_limit, group_share)
      end

      def partitions : Int32
        @plan.try(&.count) || 1
      end

      def partitioned? : Bool
        !@plan.nil?
      end

      # Whether the partitions have to be compiled, on the main thread before
      # any is, with the bitcode cache brought up to date when they do. The
      # whole module's bitcode is what is compared: the partitions are a
      # function of it.
      def prepare_partitions : Bool
        unless compiles?
          @reused_previous_compilation = true
          return false
        end
        object_names.each { |name| File.delete?(name) }
        File.write(bc_name, @memory_buffer.not_nil!.to_slice)
        true
      end

      # Partition *index*, read from the module's bitcode into a context of
      # its own, optimised and written to its object. Safe on any thread.
      def compile_partition(index : Int32) : Nil
        plan = @plan.not_nil!
        object_name = object_names[index]
        temporary_object_name = "#{object_name}.tmp"
        target_machine = compiler.create_target_machine
        mod = ReleasePartition.materialize(@memory_buffer.not_nil!, plan, index, target_machine)
        begin
          compiler.optimize mod, target_machine
          WasmRoots.run(mod) if compiler.codegen_target.architecture == "wasm32"
          compiler.preempt_checks mod, @preempt_flag
          mod.print_to_file "#{@output_dir}/#{@name}.part#{index}.ll" if compiler.dump_ll?
          target_machine.emit_obj_to_file mod, temporary_object_name
          File.rename(temporary_object_name, object_name)
        rescue ex
          raise CompilerError.new(
            "#{ex.message} while writing #{temporary_object_name} for partition #{index} of unit #{@name}")
        ensure
          LibLLVM.dispose_context(mod.context)
        end
      end

      def finish_partitions : Nil
        @memory_buffer.try &.dispose
      end

      private def must_compile?
        memory_buffer = generate_bitcode

        return true unless compiler.emit_targets.none?
        return true if @bc_flags_changed
        return true unless File.exists?(bc_name)

        object_names.each do |object_name|
          return true unless File.exists?(object_name)

          # If the user cancelled a previous compilation
          # it might be that the .o file is empty
          return true if File.size(object_name) == 0

          # iyi: or that it is short, or that it is not an object at all.
          # The line above guards the one corruption this cache was known
          # to produce; the cache produces others. A directory deleted
          # mid-codegen by another build's cleanup (see `CacheDir#hold`,
          # which exists because that happened), a full disk, a killed
          # process between `emit_obj` and `File.rename` - each leaves
          # bytes that are not an object, and
          # every later build linked them: `ld.lld: error: <file>:1:
          # unknown directive: garbage`, forever, until somebody thought to
          # run `clear_cache`. A cache is a cache. Anything in it that we
          # did not write is a miss.
          unless object_file_intact?(object_name)
            STDERR.puts "#{Iyi::Command.program_name}: #{object_name} was in the cache but is not an object file; compiling it again"
            STDERR.flush
            return true
          end
        end

        memory_io = IO::Memory.new(memory_buffer.to_slice)

        changed = File.open(bc_name) { |bc_file| !IO.same_content?(bc_file, memory_io) }

        memory_buffer.dispose unless changed

        changed
      end

      private def update_bitcode_cache
        return unless memory_buffer = @memory_buffer

        # Delete existing .o file. It cannot be used anymore.
        File.delete?(object_name)
        # Create the .bc file (for next compilations)
        File.write(bc_name, memory_buffer.to_slice)
        memory_buffer.dispose
      end

      private def compile_to_object
        temporary_object_name = self.temporary_object_name
        target_machine = compiler.create_target_machine
        compiler.optimize llvm_mod, target_machine unless compiler.optimization_mode.o0?
        WasmRoots.run(llvm_mod) if compiler.codegen_target.architecture == "wasm32"
        compiler.preempt_checks llvm_mod, @preempt_flag
        write_ir
        target_machine.emit_obj_to_file llvm_mod, temporary_object_name
        File.rename(temporary_object_name, object_name)
      rescue ex
        # iyi: name the file. LLVM reports "No such file or directory" and
        # nothing else, which says neither which file nor which of the two
        # steps above, and that is an hour of somebody's evening.
        raise CompilerError.new(
          "#{ex.message} while writing #{temporary_object_name} for unit #{@name}")
      end

      # iyi: the module's IR, for `--emit llvm-ir` and `--ll`, as it is when
      # the backend is handed it. Writing an object runs the backend's own IR
      # passes on the module in place, and on Windows one of them,
      # WinEHPrepare, simplifies every function with a funclet personality,
      # a program's main among them: an array's `@size`, a
      # `getelementptr inbounds %"Array(T)", ptr %a, i32 0, i32 0`, became
      # `%a` itself. A native Windows build printed IR its codegen had not
      # made and a cross-compile does not print, and bench/array_tbaa.sh
      # could not see the field its tag is on.
      def write_ir : Nil
        llvm_mod.print_to_file ll_name if compiler.dump_ll? || compiler.emit_targets.llvm_ir?
      end

      def emit(emit_targets : EmitTarget, output_filename)
        if emit_targets.asm?
          compiler.target_machine.emit_asm_to_file llvm_mod, "#{output_filename}.s"
        end
        if emit_targets.llvm_bc?
          FileUtils.cp(bc_name, "#{output_filename}.bc")
        end
        if emit_targets.llvm_ir?
          FileUtils.cp(ll_name, "#{output_filename}.ll")
        end
        if emit_targets.obj?
          FileUtils.cp(object_name, output_filename + @object_extension)
        end
      end

      def object_name
        Iyi.relative_filename("#{@output_dir}/#{object_filename}")
      end

      def object_filename
        @name + @object_extension
      end

      # The objects this unit links: its own, or one per partition, named
      # with the count so that a cut into a different number never reuses
      # another cut's objects.
      def object_filenames : Array(String)
        if plan = @plan
          Array.new(plan.count) { |index| "#{@name}.part#{index}of#{plan.count}#{@object_extension}" }
        else
          [object_filename]
        end
      end

      def object_names : Array(String)
        object_filenames.map { |filename| Iyi.relative_filename("#{@output_dir}/#{filename}") }
      end

      def temporary_object_name
        Iyi.relative_filename("#{@output_dir}/#{object_filename}.tmp")
      end

      # Four bytes: whether what the cache holds under `object_name` has
      # the shape of an object file for this target. COFF has no fixed
      # magic, so it is judged by the one thing its first two bytes must
      # be, the target's machine number; a guess that refused a good object
      # would recompile the world on every build, so that is the whole of
      # the COFF test.
      private def object_file_intact?(object_name : String) : Bool
        header = Bytes.new(4)
        # `read_fully?` rather than `read`, which is allowed to answer with
        # fewer bytes than it was asked for: a short read is not a verdict
        # about the four bytes, and the four bytes are the question.
        return false unless File.open(object_name, "rb") { |file| file.read_fully?(header) }

        target = compiler.codegen_target
        if target.macos?
          # Mach-O, thin or fat, either endianness.
          {0xfeedfacf_u32, 0xcffaedfe_u32,
           0xfeedface_u32, 0xcefaedfe_u32,
           0xcafebabe_u32, 0xbebafeca_u32}
            .includes?(IO::ByteFormat::BigEndian.decode(UInt32, header))
        elsif target.architecture == "wasm32"
          header == "\0asm".to_slice
        elsif target.windows?
          # IMAGE_FILE_MACHINE_AMD64 and _ARM64, little-endian, which is what
          # LLVM writes first for these two targets (`win.obj` begins `64 86`).
          machine = IO::ByteFormat::LittleEndian.decode(UInt16, header)
          target.architecture == "aarch64" ? machine == 0xaa64_u16 : machine == 0x8664_u16
        else
          header == "\x7fELF".to_slice
        end
      rescue File::Error
        false
      end

      def bc_name
        "#{@output_dir}/#{@name}.bc"
      end

      def bc_name_new
        "#{@output_dir}/#{@name}.new.bc"
      end

      def ll_name
        "#{@output_dir}/#{@name}.ll"
      end
    end
  end
end
