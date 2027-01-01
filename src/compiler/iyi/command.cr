# Here we process the compiler's command line options and
# execute the relevant commands.
#
# Some commands are implemented in the `commands` directory,
# some in `tools`, some here, and some create a Compiler and
# manipulate it.
#
# Other commands create a `Compiler` and use it to build
# an executable.

require "json"
require "./command/*"
require "./tools/*"

class Iyi::Command
  enum Exit
    # Successful exit
    OK = 0

    # Expected failure
    FAILURE = 1

    # User error (e.g. wrong CLI argument)
    USAGE_ERROR = 1

    # Code error (e.g. invalid source code)
    CODE_ERROR = 1

    # Internal compiler error
    SOFTWARE_ERROR = 1
  end

  # iyi: what this binary is called when it tells somebody how to call it.
  #
  # The same compiler ships under two names, and a person running `iyi mod`
  # was told "Usage: crystal mod" — the name of a program they had not
  # installed. `src/compiler/iyi.cr` sets this; nothing else does, so `crystal`
  # says `crystal`.
  class_property program_name : String = "crystal"

  # `git`-style: the executable that `<program> <name>` runs, if there is
  # one, in this compiler's own directory, else on PATH (as the compiler
  # written in iyi looks, command/front.iyi). Both dispatches ask this -
  # `iyi`'s own, which decides whether a word is a command at all, and this
  # one's, which runs it.
  def self.external_command(name : String) : String?
    executable = "#{program_name}-#{name}"
    if !name.empty? && !name.includes?('/') && (own = Iyi::Config.exec_path)
      beside = File.join(own, executable)
      {% if flag?(:win32) %}
        beside += ".exe"
      {% end %}
      return beside if File.file?(beside) && File::Info.executable?(beside)
    end
    Process.find_executable(executable)
  end

  USAGE = <<-USAGE
    Usage: crystal [command] [switches] [program file] [--] [arguments]

    Command:
        init                     generate a new project
        get                      add a requirement to iyi.mod, or move one; -u brings all up to date
        doc                      print a module's exported surface, docs included
        guide                    print the language guide, a page at a time
        build                    build an executable
        clear_cache              clear the compiler cache
        check                    type-check only: no codegen, no binary; errors are the exit code
        fix                      apply the compiler's did-you-mean edits until the file is clean
        bind                     put every shard under lib/ behind a boundary, as .iyimod files
        migrate                  write a Crystal tree as iyi modules, the namespace as the path
        env                      print Crystal environment information
        eval                     eval code from args or standard input
        mod                      inspect a .iyimod module artifact
        lsp                      serve the language over stdio (editors, agents)
        mcp                      serve the compiler's verbs as MCP tools over stdio (agents)
        run (default)            build and run program
        spec                     build and run specs (in spec directory)
        test                     run every *_test.iyi: exit 0 passes, anything else fails
        vet                      report unreachable code; findings are the exit code
        tool                     run a tool
        help, --help, -h         show this help
        version, --version, -v   show version

    Run a command followed by --help to see command specific information, ex:
        crystal <command> --help
    USAGE

  # iyi: a method rather than a constant, because a constant interpolates
  # `program_name` when it is initialised, which is before `iyi.cr` has said
  # which binary this is. As a constant it told everybody running `iyi tool`
  # that they were running `crystal tool`.
  def self.commands_usage : String
    <<-USAGE
      Usage: #{Command.program_name} tool [tool] [switches] [program file] [--] [arguments]

      Tool:
          bind                     say what a Crystal shard would cost as an iyi module
          context                  show context for given location
          dependencies             show file dependency tree
          expand                   show macro expansion for given location
          flags                    print all macro `flag?` values
          format                   format project, directories and/or files
          hierarchy                show type hierarchy
          implementations          show implementations for given call in location
          macro_code_coverage      generate a macro code coverage report
          types                    show type of main variables
          unreachable              show methods that are never called
          --help, -h               show this help
      USAGE
  end

  def self.run(options = ARGV)
    new(options).run
  end

  private getter options
  @compiler : Compiler?

  def initialize(@options : Array(String))
    @color = Colorize.default_enabled?(STDOUT, STDERR)
    @error_trace = false
    # iyi: `-f json` was asked for, so every refusal is data (`json_report`).
    @json_output = false
    @progress_tracker = ProgressTracker.new
    # iyi: `build --force`, and whether the source came from standard input,
    # which the up-to-date check has no file to look at again for.
    @force_build = false
    @stdin_source = false
  end

  def run
    command = options.first?
    case
    when !command
      puts USAGE
      exit
    when command == "init"
      options.shift
      init
    when command == "get"
      # Exact: it writes the manifest and fetches; not something to reach
      # by prefix.
      options.shift
      get
    when "build".starts_with?(command)
      options.shift
      # A daemon named by the environment serves ordinary builds too, so the
      # speed does not depend on remembering to type `daemon build`.
      if socket = daemon_socket_from_env
        daemon_build(socket, fallback: true)
      end
      build
      report_warnings
      exit 1 if warnings_fail_on_exit?
    when "deps".starts_with?(command)
      STDERR.puts "Please use 'shards': 'crystal deps' has been removed"
      exit 1
    when command == "env"
      options.shift
      env
    when command == "eval"
      options.shift
      eval
    when command == "run"
      options.shift
      # `--sandbox` re-routes before the native pipeline parses anything:
      # a sandbox that fell back to native on a flag typo would be a lie.
      if options.includes?("--sandbox")
        options.delete("--sandbox")
        run_sandbox
      else
        run_command(single_file: false)
      end
    when "spec/".starts_with?(command)
      options.shift
      spec
    when command == "doc"
      # Exact: `d` would be ambiguous with `daemon` and `deps`.
      options.shift
      doc
    when command == "guide"
      # Exact: `g` stays `get`'s.
      options.shift
      guide
    when command == "test"
      # Exact, like `doc`: `t` stays `tool`'s.
      options.shift
      test
    when command == "vet"
      # Exact, like `test`: `v` stays `version`'s.
      options.shift
      vet
    when command == "check"
      # Exact: `c` must not reach a verb by accident while `clear_cache`
      # holds its full name.
      options.shift
      check
    when command == "fix"
      # Exact: a verb that writes to files is not something to reach by
      # prefix.
      options.shift
      fix
    when command == "bind"
      # Exact: it writes artifacts and runs builds; not something to
      # reach by prefix.
      options.shift
      bind
    when command == "migrate"
      # Exact: it writes a tree of files.
      options.shift
      migrate
    when command == "lsp"
      # Exact: a server is not something to reach by accident from `l`.
      options.shift
      lsp
    when command == "mcp"
      # Exact, beside `lsp`: a server is not something to reach by prefix.
      options.shift
      mcp
    when "tool".starts_with?(command)
      options.shift
      tool
    when command == "clean" && Command.program_name == "iyi"
      options.shift
      clean
    when command == "doctor" && Command.program_name == "iyi"
      options.shift
      doctor
    when command == "clear_cache"
      options.shift
      clear_cache
    when command == "daemon"
      options.shift
      daemon
      # iyi: prefixes, like every other command here. `mo` and `m` reach it, and
      # nothing else in this list starts with an `m`.
    when "mod".starts_with?(command)
      options.shift
      mod
    when "help".starts_with?(command), "--help" == command, "-h" == command
      # `iyi help nonesuch` printed the whole usage and exited 0, which reads
      # as "yes, that is a command"; `iyi help build` did the same, as if
      # the verb had no help of its own. A verb's help is the verb's, and a
      # word that is no verb is said to be none.
      if (verb = options[1]?) && verb != "help"
        # A verb's own help, through the same door `iyi <verb> --help` uses.
        known = USAGE.lines.any? { |line| line.starts_with?("    #{verb} ") }
        abort! "help: there is no `#{verb}` command. Run `#{Command.program_name} help` for what there is", :USAGE_ERROR unless known
        Command.new([verb, "--help"]).run
        exit
      end
      puts USAGE
      exit
    when "version".starts_with?(command), "--version" == command, "-v" == command
      # `iyi version extra` printed the version and exited 0 with the extra
      # word dropped, the way `clear_cache extra` used to.
      if extra = options[1]?
        abort! "version takes no arguments, and '#{extra}' is one", :USAGE_ERROR
      end
      puts Iyi::Config.description
      exit
    when File.file?(command)
      run_command(single_file: true)
    else
      if command.ends_with?(".cr")
        abort! "file '#{command}' does not exist", :USAGE_ERROR
        # iyi: `git`-style subcommand extension, keyed on the name a person
        # typed. Hardcoded to `crystal-`, `iyi foo` could never find `iyi-foo`,
        # so the extension point existed for one of the two binaries only.
      elsif external_command = Command.external_command(command)
        options.shift

        iyi_exec_path = Iyi::Config.exec_path
        path = [iyi_exec_path, ENV["PATH"]?].compact!.join(Process::PATH_DELIMITER)

        {% if flag?(:win32) %}
          # FIXME: `Process.exec` doesn't work as expected on Windows, see https://github.com/crystal-lang/crystal/issues/14422
          options.unshift external_command
          exit_status, _ = Process.run(options, env: {
            "PATH"          => path,
            "IYI_EXEC_PATH" => iyi_exec_path,
          }, input: :inherit, output: :inherit, error: :inherit) do |process|
            # FIXME: There's a race condition between creating the sub-process and
            # registering the `on_terminate` callback.
            # Should be fixed with https://github.com/crystal-lang/crystal/issues/14422

            Process.on_terminate do
              process.terminate
            end
          end
          ::exit exit_status
        {% else %}
          Process.exec(external_command, options, env: {
            "PATH"          => path,
            "IYI_EXEC_PATH" => iyi_exec_path,
          })
        {% end %}
      else
        abort! "unknown command: #{command}", :USAGE_ERROR
      end
    end
  rescue ex : Iyi::CodeError
    ex.color = @color
    ex.error_trace = @error_trace
    if @json_output
      json_report { |json| ex.to_json_single(json) }
    else
      report_warnings
      STDERR.puts ex
    end
    exit 1
  rescue ex : Iyi::Error
    # Under `-f json` the chain is one array, outermost first. Printed a line
    # at a time, `check -f json` on a module with a byte that is not UTF-8
    # answered `Error: while importing "app/lib"` as text.
    if @json_output
      json_report do |json|
        link = ex.as(Exception?)
        while link
          json_message_frame(json, link.message.to_s)
          link = link.cause
        end
      end
      exit Exit::CODE_ERROR.to_i
    end

    report_warnings

    # This unwraps nested errors which could be caused by `require` which wraps
    # errors in order to trace the require path. The causes are listed similarly
    # to `#inspect_with_backtrace` but without the backtrace.
    while cause = ex.cause
      print_error ex.message
      ex = cause
    end

    abort! ex.message, :CODE_ERROR
  rescue ex : OptionParser::Exception
    abort! ex.message, :USAGE_ERROR
  rescue ex : CompilerError
    print_error ex.message
    ::exit ex.status
  rescue ex : IO::Error
    # iyi: `mod dump big.iyimod | head` is somebody reading, not a bug in a
    # compiler. The reader closing the pipe is how `head` says it has enough,
    # and every other tool on the machine treats it as the end of the output
    # rather than as a crash with a backtrace and an invitation to file an
    # issue.
    ::exit 0 if ex.os_error == Errno::EPIPE

    # iyi: and the rest of what the filesystem answers is a sentence too.
    # This clause used to `raise ex` here, and a `raise` inside a rescue
    # clause is not caught by the later clauses of the same `begin`: the
    # catch-all below never saw a `File::Error`, so `iyi doc` on a file
    # with mode 000 printed "Unhandled exception: Error opening file with
    # mode 'r' ... (File::AccessDeniedError)" and a dozen frames of this
    # compiler's own files. A permission bit is not a compiler bug.
    report_warnings
    abort! filesystem_sentence(ex), :FAILURE
  rescue ex
    report_warnings

    ex.inspect_with_backtrace STDERR
    # iyi: this fork's tracker, not the upstream project's. Whoever ran
    # this binary cannot tell which half of it crashed, and the half they
    # can reach is the one that ships it — `iyilang/iyi` carries the
    # fork's patches and every line of the compiler it built from.
    abort! "you've found a bug in the #{Command.program_name} compiler. Please open an issue, " \
           "including the trace above and source code that will allow us to reproduce it: " \
           "https://github.com/iyilang/iyi/issues", :SOFTWARE_ERROR
  end

  private def tool
    tool = options.first?
    case
    when !tool
      puts Command.commands_usage
      exit
    when "context".starts_with?(tool)
      options.shift
      context
    when "format".starts_with?(tool)
      options.shift
      format
    when "flags" == tool
      options.shift
      flags
    when "expand".starts_with?(tool)
      options.shift
      expand
    when "bind" == tool
      options.shift
      tool_bind
    when "hierarchy".starts_with?(tool)
      options.shift
      hierarchy
    when "dependencies".starts_with?(tool)
      options.shift
      dependencies
    when "implementations".starts_with?(tool)
      options.shift
      implementations
    when "types".starts_with?(tool)
      options.shift
      types
    when "unreachable".starts_with?(tool)
      options.shift
      unreachable
    when "macro_code_coverage".starts_with?(tool)
      options.shift
      macro_code_coverage
    when "--help" == tool, "-h" == tool
      puts Command.commands_usage
      exit
    else
      abort! "unknown tool: #{tool}", :USAGE_ERROR
    end
  end

  private def init
    # iyi: the `iyi` binary's `init` writes an iyi project (command/init.cr);
    # `crystal init` underneath is still Crystal's shard scaffold.
    if Command.program_name == "iyi"
      iyi_init
    else
      Init.run(options)
    end
  end

  # iyi: `iyi vet` — SPEC.md III.8 #3's row, closed the way the table
  # said: "a verb, not new analysis". The analysis is `tool
  # unreachable`; the verb is go vet's contract — findings are the exit
  # code, so CI can hold the line with no flag to remember.
  private def vet
    if options.first?.in?("--help", "-h")
      puts <<-USAGE
        Usage: #{Command.program_name} vet [switches] [program file]

        Report methods nothing can reach, and exit 1 when there are any.
        The analysis is `#{Command.program_name} tool unreachable`; this verb adds
        go vet's contract: findings are the exit code. All of that tool's
        switches (`-f json`, `--tallies`, ...) pass through.
        USAGE
      exit
    end
    options.unshift "--check"
    unreachable "vet"
  end

  # iyi: a build that finds nothing changed since its output was built says
  # so and compiles nothing (SPEC.md V.9 (e), `UpToDate`). The recorder
  # starts before the options are read, because reading them reads files too:
  # the source, `IYI_OPTS`, the workspace's `mods` that a build reads without
  # being told.
  private def build
    arguments = options.dup
    stale_build = options.includes?("--stale-key") ||
                  options.any?(&.starts_with?("--stale-key=")) ||
                  ENV["IYI_OPTS"]?.try(&.includes?("--stale-key"))
    # Read from the first option on: a file the build reads before its recorder
    # starts would be missing from the inputs record.
    stale_inputs = (options.includes?("--stale-inputs") ||
                    options.any?(&.starts_with?("--stale-inputs=")) ||
                    ENV["IYI_OPTS"]?.try(&.includes?("--stale-inputs"))) ? true : false
    inputs = BuildInputs.new(nil, env_only: stale_build || stale_inputs, stale: stale_inputs)
    BuildInputs.current = inputs
    begin
      config = create_compiler "build", defer_move_aside: true
      compiler = config.compiler
      if compiler.stale_inputs && !inputs.stale?
        # The flag arrived some other way, so what the build read before this
        # recorder existed is not in it.
        inputs = BuildInputs.new(nil, env_only: true, stale: true)
        inputs.cannot("some of the build's options were read before its inputs were recorded")
        BuildInputs.current = inputs
      elsif compiler.stale_key && !inputs.env_only?
        inputs = BuildInputs.new(nil, env_only: true)
        BuildInputs.current = inputs
      end
      # A record from an earlier build is gone before this one starts, so a
      # record on disk always describes the build that wrote it.
      compiler.stale_inputs.try { |path| BuildInputs.paused { File.delete?(path) } }
      inputs.cache_root = CacheDir.instance.dir
      check = up_to_date_check(config, arguments) unless compiler.stale_key || compiler.stale_inputs

      if check && !@force_build
        reason = @progress_tracker.stage("Up-to-date check") { check.stale_reason }
        unless reason
          BuildInputs.current = nil
          up_to_date_note(compiler, "none of the #{check.checked} files, listings and environment values it was built from changed")
          fingerprint_note(compiler, inputs)
          puts "#{Iyi.relative_filename(check.output)} is up to date" unless @json_output
          return
        end
        up_to_date_note(compiler, "rebuilding: #{reason}")
      elsif check
        up_to_date_note(compiler, "rebuilding: --force")
      end

      check.try &.forget
      move_output_aside(compiler, config.output_filename)
      config.compile
      BuildInputs.current = nil

      # A reason found after the check wrote its record (a link, say) means the
      # record does not describe this build, so it is removed.
      if (path = compiler.stale_inputs) && !inputs.reasons.empty?
        BuildInputs.paused { File.delete?(path) }
      end

      if check
        unless (warnings = compiler.warnings.reports.size).zero?
          inputs.cannot("the build printed #{warnings} warning#{warnings == 1 ? "" : "s"}, which a skipped build would not")
        end
        if reasons = check.record(inputs)
          up_to_date_note(compiler, "the next build compiles: #{reasons.join("; ")}")
        end
        fingerprint_note(compiler, inputs)
      end
    ensure
      BuildInputs.current = nil
    end
  end

  # The files the recorder read whole because their times could not vouch for
  # them (`BuildInputs.racy?`), said when there were any: a file just written,
  # which in the edit loop is the file just edited.
  private def fingerprint_note(compiler : Compiler, inputs : BuildInputs) : Nil
    return if (files = inputs.fingerprinted).empty?
    names = files.first(3).map { |path| Iyi.relative_filename(path) }.join(", ")
    names += " and #{files.size - 3} more" if files.size > 3
    up_to_date_note(compiler, "fingerprinted #{names}, #{inputs.fingerprinted_bytes} bytes, written too recently for their times to vouch for them")
  end

  # The check for this build, or nil where it does not apply: a build that
  # writes no program, or one whose inputs or outputs it cannot follow.
  private def up_to_date_check(config : CompilerConfig, arguments : Array(String)) : UpToDate?
    compiler = config.compiler
    return nil if compiler.no_codegen?
    reason =
      if compiler.cross_compile?
        "a cross-compile prints its link command rather than linking"
      elsif !compiler.emit_targets.none?
        "--emit writes files this check does not follow"
      elsif @stdin_source
        "the source came from standard input"
      end
    if reason
      up_to_date_note(compiler, "off: #{reason}")
      return nil
    end

    output = config.output_filename
    extras = [] of String
    {% if flag?(:msvc) %}
      extras << "#{output.rchop(::Path[output].extension)}.pdb"
    {% end %}
    {% if flag?(:darwin) %}
      extras << "#{output}.dwarf"
    {% end %}
    UpToDate.new(output, config.sources, arguments, extras)
  end

  # What the check decided and why, for `-s` and `--verbose`.
  private def up_to_date_note(compiler : Compiler, text : String) : Nil
    return unless @progress_tracker.stats? || compiler.verbose?
    puts "Up-to-date check: #{text}"
  end

  # The compiler a `crystal build` with these arguments would use, so the daemon
  # can analyse the prelude those flags imply and have it ready next time.
  #
  # Only ever called with arguments a build has already parsed successfully:
  # option parsing exits the process on bad input, and doing that in a daemon
  # would take it down on a client's typo.
  protected def prelude_compiler_for_build : Compiler
    options.shift if options.first? == "build"
    create_compiler("build").compiler
  end

  # iyi: what it would take to put a Crystal shard behind an iyi boundary.
  #
  # `-e` names the shard's own namespace, borrowed from `hierarchy` because it
  # is the same question — which types are this shard's — asked for a different
  # reason. Not `top_level`, because a signature's return type is only known
  # once the method has been instantiated, and that is the whole measurement.
  private def tool_bind
    config, result = compile_no_codegen "tool bind", hierarchy: true
    @progress_tracker.stage("Tool (bind)") do
      Iyi.print_bind result.program, config.hierarchy_exp, STDOUT,
        artifact_dir: config.compiler.emit_bind,
        bound_dir: config.compiler.use_iyimod
    end
  end

  private def hierarchy
    config, result = compile_no_codegen "tool hierarchy", hierarchy: true, top_level: true
    @progress_tracker.stage("Tool (hierarchy)") do
      Iyi.print_hierarchy result.program, STDOUT, config.hierarchy_exp, config.output_format
    end
  end

  private def project_entry(command : String) : String
    {"src/main.iyi", "main.iyi"}.each do |entry|
      return entry if File.file?(entry)
    end

    manifest = Mod::Installer::MANIFEST
    if File.file?(manifest)
      root = Mod::ModFile.parse(File.read(manifest), manifest)
      if name = Mod::ModFile.package_name(root.path)
        entry = "#{name}.iyi"
        return entry if File.file?(entry)
      end
    end
    abort! "#{command}: no entry file found in this directory. Create src/main.iyi or pass a file to `iyi #{command}`.", :USAGE_ERROR
  rescue ex : Mod::ModError
    abort! "#{command}: #{ex.message}", :USAGE_ERROR
  rescue ex : IO::Error
    abort! ex, :CODE_ERROR
  end

  private def run_command(single_file = false)
    config = create_compiler "run", run: true, single_file: single_file
    if config.specified_output
      config.compile
      report_warnings
      exit 1 if warnings_fail_on_exit?
      return
    end

    Iyi.sweep_run_leftovers
    output_filename = Iyi.temp_executable(config.output_filename)

    result = config.compile output_filename

    unless config.compiler.no_codegen?
      report_warnings
      exit 1 if warnings_fail_on_exit?

      execute output_filename, config.arguments, config.compiler, unsafe_modules: result.program.iyi_unsafe_modules_listed
    end
  end

  private def types
    _, result = compile_no_codegen "tool types"
    @progress_tracker.stage("Tool (types)") do
      Iyi.print_types result.node
    end
  end

  private def compile_no_codegen(command, wants_doc = false, hierarchy = false, no_cleanup = false, cursor_command = false, top_level = false, path_filter = false, unreachable_command = false, allowed_formats = ["text", "json"], warning_options = false)
    config = create_compiler command, no_codegen: true, hierarchy: hierarchy, cursor_command: cursor_command, path_filter: path_filter, unreachable_command: unreachable_command, allowed_formats: allowed_formats, warning_options: warning_options
    config.compiler.no_codegen = true
    config.compiler.no_cleanup = no_cleanup
    config.compiler.wants_doc = wants_doc
    result = top_level ? config.top_level_semantic : config.compile
    {config, result}
  end

  # iyi: what a program's death says, when the kernel ended it rather than
  # the program exiting. `Process::Status#description` speaks in the
  # kernel's terms - "Process terminated because of an invalid memory
  # access" - and for an iyi program, which outside a module marked
  # `@[Unsafe]` cannot reach memory it does not own (SPEC.md III.13), that
  # sends a reader hunting for a null dereference in a language whose nil
  # is a type. The stack running out is the program's own panic now
  # (`IyiStackGuard`, on the targets with a runtime), so a fault that
  # reaches here is one of the program's unsafe modules - *unsafe_modules*,
  # std's and the runtime's aside, when the driver built it - a stack on a
  # target with no guard, or ours. Every other signal is named, because
  # "an unhandled signal" is a sentence with the fact left out.
  def self.death_sentence(status : Process::Status, unsafe_modules : String = "") : String
    case status.exit_reason
    when .bad_memory_access?, .access_violation?
      where = unsafe_modules.empty? ? "this program marks none of its own" : "this program's own are #{unsafe_modules}, and that is the place to look"
      "the program died of a memory fault. Outside a module marked `@[Unsafe]`, an iyi program cannot reach " \
      "memory it does not own: #{where}; on a target without iyi's runtime it can also be the stack " \
      "running out. If neither, it is a bug in #{program_name}'s own runtime or std, and ours to fix: " \
      "https://github.com/iyilang/iyi/issues"
    when .unknown?
      # The code is the one fact left, and without it an intermittent
      # Windows exit crash could not be told from another: a stack cookie
      # (0xc0000409), a heap corruption (0xc0000374), a fast-fail.
      "#{status.description} (status 0x#{status.system_exit_status.to_s(16)})"
    else
      if signal = status.exit_signal?
        "the program was killed by signal #{signal} (#{status.description.lchop("Process ")})"
      else
        status.description
      end
    end
  end

  # iyi: a Windows exit code the program chose, where `Process::Status`
  # sees an abnormal end. Every code with the top two bits set reads as an
  # NTSTATUS error to it, and a program's `exit(-1)` is 0xFFFFFFFF: `iyi
  # run` said "terminated abnormally, the cause is unknown" and exited 1
  # where the program itself exits -1. A status the system raises has the
  # customer bit (29) clear; one with it set is an application's - a
  # program's small negative code, or a runtime's own exception code - and
  # is passed on as the exit code it is.
  def self.application_code?(status : Process::Status) : Int32?
    {% if flag?(:win32) %}
      code = status.system_exit_status
      code.to_i32! if code & 0x20000000_u32 != 0
    {% end %}
  end

  private def execute(output_filename, run_args, compiler, *, error_on_exit = false, unsafe_modules = "")
    time = @time && !@progress_tracker.stats?
    status, elapsed_time = @progress_tracker.stage("Execute") do
      elapsed = Time.measure do
        Process.run(output_filename, args: run_args, input: Process::Redirect::Inherit, output: Process::Redirect::Inherit, error: Process::Redirect::Inherit) do |process|
          {% unless flag?(:wasm32) %}
            # Ignore the signal so we don't exit the running process
            # (the running process can still handle this signal)
            Process.ignore_interrupts!
          {% end %}

          # iyi: and pass on the one nobody delivers for us. `SIGINT`
          # reaches the program by itself, because a terminal signals the
          # whole foreground group; `SIGTERM` names one process, and that
          # process is this one. Without this line, killing `iyi run`
          # leaves the program it built running and holding whatever it
          # had open - a port, in every program worth running this way.
          # The editor's `▶ run` is what found it: the lens kills the
          # verb after thirty seconds and the server it started stayed up.
          {% unless flag?(:win32) || flag?(:wasm32) %}
            Signal::TERM.trap { process.terminate rescue nil }
            Signal::HUP.trap { process.terminate rescue nil }
          {% end %}

          # iyi: Windows delivers no signal to trap, and `TerminateProcess`
          # — which is what an editor, a CI step or `taskkill /F` uses —
          # runs no code in this process at all. Measured: `iyi run` on a
          # program that listens, then `taskkill /PID <runner> /F`, left
          # the child alive and the port still LISTENING; the next build
          # of the same program then failed to link, because the orphan
          # holds its own exe open (`LNK1104: cannot open file
          # iyi-run-....exe`). The kernel's own answer is a job object
          # with JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE: the last handle to
          # the job closing kills everything in it, and a dying process
          # closes its handles however it died.
          {% if flag?(:win32) %}
            kill_child_with_runner(process)
          {% end %}
        end
      end
      {$?, elapsed}
    ensure
      Iyi.delete_run_output(output_filename)

      # Delete related PDB generated by MSVC, if any exist
      {% if flag?(:msvc) %}
        unless compiler.debug.none?
          basename = output_filename.rchop(".exe")
          Iyi.delete_run_output("#{basename}.pdb")
        end
      {% end %}

      # Delete related dwarf generated by dsymutil, if any exist
      {% if flag?(:darwin) %}
        unless compiler.debug.none?
          Iyi.delete_run_output("#{output_filename}.dwarf")
        end
      {% end %}
    end

    if time
      puts "Execute: #{elapsed_time}"
    end

    if (exit_code = status.exit_code? || Command.application_code?(status)) && !error_on_exit
      exit exit_code
    end

    unless status.exit_reason.normal?
      # iyi: in iyi's own words when the program is iyi's. A `--crystal`
      # program carries Crystal's runtime, which catches the fault itself
      # and exits saying so; only a program under iyi's library dies here.
      if compiler.prelude == "iyi/prelude"
        STDERR.puts "#{Command.program_name}: #{Command.death_sentence(status, unsafe_modules)}"
      else
        STDERR.puts status.description
      end
      STDERR.flush
    end

    exit 1
  end

  {% if flag?(:win32) %}
    # iyi: the job this runner's child lives in. Every call is one
    # `src/lib_c/x86_64-windows-msvc/c/jobapi2.cr` already binds, and the
    # handle is kept in a class variable because a job dies with its last
    # handle: a local would be closed by the collector and take the
    # running program with it while `iyi run` was still waiting for it.
    @@run_job : Void* = Pointer(Void).null

    # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE, which winnt.cr does not spell.
    JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x2000_u32

    # JOB_OBJECT_LIMIT_BREAKAWAY_OK: a child the program starts with
    # CREATE_BREAKAWAY_FROM_JOB leaves the job, as it does when the program
    # is run from a shell. Without it that start was refused with "Access is
    # denied" under `iyi run` alone.
    JOB_OBJECT_LIMIT_BREAKAWAY_OK = 0x0800_u32

    private def kill_child_with_runner(process)
      job = LibC.CreateJobObjectW(Pointer(LibC::SECURITY_ATTRIBUTES).null, Pointer(UInt16).null)
      return if job.null?
      limits = LibC::JOBOBJECT_EXTENDED_LIMIT_INFORMATION.new
      limits.basicLimitInformation.limitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_BREAKAWAY_OK
      if LibC.SetInformationJobObject(job, LibC::JOBOBJECTINFOCLASS::ExtendedLimitInformation,
           pointerof(limits).as(Void*),
           sizeof(LibC::JOBOBJECT_EXTENDED_LIMIT_INFORMATION).to_u32) == 0
        LibC.CloseHandle(job)
        return
      end
      # PROCESS_TERMINATE | PROCESS_SET_QUOTA, which is what assigning asks for.
      handle = LibC.OpenProcess(0x0001_u32 | 0x0100_u32, 0, process.pid.to_u32)
      if handle.null?
        LibC.CloseHandle(job)
        return
      end
      assigned = LibC.AssignProcessToJobObject(job, handle)
      LibC.CloseHandle(handle)
      if assigned == 0
        LibC.CloseHandle(job)
        return
      end
      @@run_job = job
    end
  {% end %}

  record CompilerConfig,
    compiler : Compiler,
    sources : Array(Compiler::Source),
    output_filename : String,
    emit_base_filename : String?,
    arguments : Array(String),
    specified_output : Bool,
    hierarchy_exp : String?,
    cursor_location : String?,
    output_format : String,
    includes : Array(String),
    excludes : Array(String),
    verbose : Bool,
    check : Bool,
    tallies : Bool do
    def compile(output_filename = self.output_filename)
      compiler.emit_base_filename = emit_base_filename || output_filename.rchop(File.extname(output_filename))
      compiler.compile sources, output_filename
    end

    def compile_configure_program(output_filename = self.output_filename, &)
      compiler.emit_base_filename = emit_base_filename || output_filename.rchop(File.extname(output_filename))
      compiler.compile_configure_program sources, output_filename do |program|
        yield program
      end
    end

    def top_level_semantic
      compiler.top_level_semantic sources
    end
  end

  private def create_compiler(command, no_codegen = false, run = false,
                              hierarchy = false, cursor_command = false,
                              single_file = false, dependencies = false,
                              path_filter = false, unreachable_command = false,
                              allowed_formats = ["text", "json"], defer_move_aside = false,
                              warning_options = false)
    compiler = new_compiler
    compiler.progress_tracker = @progress_tracker
    compiler.no_codegen = no_codegen
    # iyi: `iyi check` says, unasked, where the compiler kept a spawn of
    # the program's own in its spawner's unit (SPEC.md III.4.16): a note
    # per such spawn, which `--explain-spawn` widens to every spawn.
    compiler.warnings.explain_spawn = Iyi::WarningCollection::ExplainSpawn::Fallback if command == "check"
    link_flags = [] of String
    filenames = [] of String
    has_stdin_filename = false
    opt_filenames = nil
    opt_arguments = nil
    opt_output_filename = nil
    specified_output = false
    hierarchy_exp = nil
    cursor_location = nil
    output_format = nil
    excludes = [] of String
    includes = [] of String
    verbose = false
    check = false
    tallies = false
    specified_prelude = false

    accepts_project = Command.program_name == "iyi" && (run || command == "build")
    option_parser = parse_with_iyi_opts do |opts|
      entry = accepts_project ? "<programfile | .>" : "[programfile]"
      opts.banner = "Usage: #{Command.program_name} #{command} [options] #{entry} [--] [arguments]\n\nOptions:"

      unless no_codegen
        unless run
          opts.on("--cross-compile", "cross-compile") do |cross_compile|
            compiler.cross_compile = true
          end
        end
        opts.on("-d", "--debug", "Add full symbolic debug info") do
          compiler.debug = Iyi::Debug::All
        end
        opts.on("--no-debug", "Skip any symbolic debug info") do
          compiler.debug = Iyi::Debug::None
        end

        opts.on("--frame-pointers auto|always|non-leaf", "Control the preservation of frame pointers") do |value|
          if frame_pointers = FramePointers.parse?(value)
            compiler.frame_pointers = frame_pointers
          else
            abort! "Invalid value `#{value}` for frame-pointers", :USAGE_ERROR
          end
        end
      end

      opts.on("-D FLAG", "--define FLAG", "Define a compile-time flag") do |flag|
        compiler.flags << flag
      end

      unless no_codegen
        valid_emit_values = Compiler::EmitTarget.names
        valid_emit_values.map!(&.gsub('_', '-').downcase)

        opts.on("--emit [#{valid_emit_values.join('|')}]", "Comma separated list of types of output for the compiler to emit") do |emit_values|
          compiler.emit_targets |= validate_emit_values(emit_values.split(',').map(&.strip))
        end

        opts.on("--x86-asm-syntax att|intel", "X86 dialect for --emit=asm: AT&T (default), Intel") do |value|
          # `dialect`, not `value`: the parse wrote over the word it read,
          # and the refusal said "Invalid value `` for x86-asm-syntax".
          case dialect = LLVM::InlineAsmDialect.parse?(value)
          in Nil
            abort! "Invalid value `#{value}` for x86-asm-syntax", :USAGE_ERROR
          in .att?
            # Do nothing
          in .intel?
            LLVM.parse_command_line_options({"", "-x86-asm-syntax=intel"})
          end
        end
      end

      if hierarchy
        opts.on("-e NAME", "Filter types by NAME regex") do |exp|
          hierarchy_exp = exp
        end
      end

      if cursor_command
        opts.on("-c LOC", "--cursor LOC", "Cursor location with LOC as path/to/file.cr:line:column") do |cursor|
          cursor_location = cursor
        end
      end

      if dependencies
        opts.on("-i <path>", "--include <path>", "Include path") do |f|
          includes << f
        end

        opts.on("-e <path>", "--exclude <path>", "Exclude path (default: lib)") do |f|
          excludes << f
        end

        opts.on("--verbose", "Show skipped and filtered paths") do
          verbose = true
        end
      end

      opts.on("-f #{allowed_formats.join("|")}", "--format #{allowed_formats.join("|")}", "Output format: #{allowed_formats[0]} (default), #{allowed_formats[1..].join(", ")}") do |f|
        output_format = f
        # iyi: as soon as it is known, so a refusal before the compile (`no
        # such file`) is data too (`json_report`).
        @json_output = true if f == "json" && allowed_formats.includes?(f)
      end

      if unreachable_command
        opts.on("--tallies", "Print reachable methods and their call counts as well") do
          tallies = true
        end

        opts.on("--check", "Exits with error if there is any unreachable code") do |f|
          check = true
        end
      end

      opts.on("--error-trace", "Show full error trace") do
        compiler.show_error_trace = true
        @error_trace = true
      end

      opts.on("-h", "--help", "Show this message") do
        puts opts
        exit
      end

      if path_filter
        opts.on("-i <path>", "--include <path>", "Include path") do |f|
          includes << f
        end

        opts.on("-e <path>", "--exclude <path>", "Exclude path (default: lib)") do |f|
          excludes << f
        end
      end

      unless no_codegen
        opts.on("--ll", "Dump ll to Crystal's cache directory") do
          compiler.dump_ll = true
        end
        opts.on("--link-flags FLAGS", "Additional flags to pass to the linker") do |some_link_flags|
          link_flags << some_link_flags
        end
        target_specific_opts(opts, compiler)
        setup_compiler_warning_options(opts, compiler)
      end
      # iyi: `check` reports warnings as a build does (`Command#check`), and
      # takes the same three switches: `--error-on-warnings` was refused
      # there as an invalid option, so the exit that reads it never fired.
      setup_compiler_warning_options(opts, compiler) if no_codegen && warning_options

      opts.on("--no-color", "Disable colored output") do
        @color = false
        compiler.color = false
      end

      unless no_codegen
        opts.on("--no-codegen", "Don't do code generation") do
          compiler.no_codegen = true
        end
        opts.on("-o FILE", "--output FILE", "Output path. If a directory, the filename is derived from the first source file (default: ./)") do |an_output_filename|
          # `-o ""` is what a shell produces from `-o "$OUT"` with `OUT`
          # unset, and it used to mean the current directory - the
          # program was written beside its source under a name nobody
          # typed, or, when that name was taken, `ld.lld: error: cannot
          # open output file <cwd>: Is a directory`.
          if an_output_filename.empty?
            abort! "-o takes a path", :USAGE_ERROR
          end
          opt_output_filename = an_output_filename
          specified_output = true
        end
      end

      opts.on("--prelude ", "Use given file as prelude") do |prelude|
        # `--prelude ""` went looking for a file called nothing and answered
        # with the other language's advice about shards. A name, or nothing.
        abort! "--prelude takes a file name", :USAGE_ERROR if prelude.empty?
        compiler.prelude = prelude
        specified_prelude = true
      end

      # iyi: write a `.iyimod` per imported module into DIR (SPEC.md IV.1).
      #
      # Emitting from an ordinary build rather than from a "compile this module
      # alone" command, because compiling a module alone is the thing the
      # artifact is *for* and cannot precede it.
      # iyi: which standard library this program has.
      #
      # `--prelude` is the mechanism and this is the question: a program built
      # with it gets Crystal's library, so `require` reaches the ecosystem and
      # means what it means in Crystal. The rules that make a module a module
      # are untouched — they are the language's, and a prelude is a library.
      opts.on("--crystal", "iyi: build against Crystal's standard library, so `require` works") do
        compiler.prelude = "prelude"
        compiler.crystal_library = true
        specified_prelude = true
      end

      opts.on("--iyi-keep NAMESPACE", "iyi: define rather than inline the methods under NAMESPACE") do |root|
        compiler.iyi_keep = root
      end

      # iyi: where `tool bind` writes what it generates.
      #
      # Its own switch rather than `--emit-iyimod`, because it is not that: it
      # writes one artifact it built itself, for a shard, under Crystal's
      # library — which is exactly the combination `--emit-iyimod` refuses.
      opts.on("--emit-bind DIR", "iyi: where `tool bind` writes the boundary it generates") do |dir|
        compiler.emit_bind = dir
      end

      opts.on("--emit-iyimod DIR", "iyi: write a .iyimod per imported module this build reads from source into DIR (a package's is III.7 step 5's, and is not one of these)") do |dir|
        # iyi: answered here rather than by `Dir.mkdir_p` half an hour into a
        # build. A path that names a file, or a directory nobody may write to,
        # used to arrive as `Unable to create directory` and a stack trace.
        # And `""`, which is `"$DIR"` with `DIR` unset, arrived as
        # `--emit-iyimod cannot use : No such file or directory` - a sentence
        # with a hole where the name goes.
        abort! "--emit-iyimod takes a directory", :USAGE_ERROR if dir.empty?
        if File.exists?(dir) && !File.directory?(dir)
          abort! "--emit-iyimod needs a directory, and #{dir} is a file", :USAGE_ERROR
        end
        begin
          Dir.mkdir_p(dir)
        rescue ex : File::Error
          abort! "--emit-iyimod cannot use #{dir}: #{ex.os_error.try(&.message) || ex.message}", :USAGE_ERROR
        end
        compiler.emit_iyimod = dir
      end

      # iyi: read imported modules from DIR's `.iyimod` files (SPEC.md IV.1).
      #
      # No longer implies `--no-codegen`: an artifact carries its module's own
      # object code, the defs it declares are emitted as external declarations,
      # and the linker joins the two. IV.1g names what is still missing from
      # that, and what is missing shows up as an undefined symbol at link —
      # which is the honest failure for this stage, and a great deal more
      # useful than refusing to try.
      # And the line says "first", because the workspace's own `mods` is
      # read without being asked for — after its sources, for a module whose
      # file is not there (`Compiler.workspace_artifacts`, SPEC.md IV.1f).
      # A reader who has seen a build use an artifact it was never told
      # about is owed the difference between the two.
      opts.on("--use-iyimod DIR", "iyi: compile imported modules from DIR's .iyimod files first; `mods` beside the project root is read for a module with no source either way") do |dir|
        # iyi: a module with no artifact is ordinary — the first build of the
        # loop has none at all, and compiles from source. A *directory* that is
        # not there is a typo, and it used to be ignored: the build compiled
        # every module from source and looked like it had used artifacts.
        abort! "--use-iyimod takes a directory", :USAGE_ERROR if dir.empty?
        unless File.directory?(dir)
          # A file that is there is not a directory that is missing: `--use-iyimod
          # mods/app/lib.iyimod` answered "there is no mods/app/lib.iyimod" about
          # the artifact the author had just been looking at.
          if File.exists?(dir)
            abort! "--use-iyimod needs a directory of .iyimod files, and #{dir} is a file", :USAGE_ERROR
          end
          abort! "--use-iyimod needs a directory of .iyimod files, and there is no #{dir}", :USAGE_ERROR
        end
        compiler.use_iyimod = dir
      end

      unless no_codegen
        opts.on("--release", "Compile in release mode (-O3 --single-module)") do
          compiler.release!
        end
        opts.on("-O LEVEL", "Optimization mode: 0, 1, 2, 3, s, z") do |level|
          if mode = Compiler::OptimizationMode.from_level?(level)
            compiler.optimization_mode = mode
          else
            raise Error.new("Invalid optimization mode: O#{level}")
          end
        end
      end

      opts.on("-s", "--stats", "Enable statistics output") do
        @progress_tracker.stats = true
      end

      opts.on("-p", "--progress", "Enable progress output") do
        @progress_tracker.progress = true
      end

      opts.on("-t", "--time", "Enable execution time output") do
        @time = true
      end

      unless no_codegen
        opts.on("--single-module", "Generate a single LLVM module") do
          compiler.single_module = true
        end
        opts.on("--threads NUM", "Maximum number of threads to use") do |n_threads|
          compiler.n_threads = n_threads.to_i? || raise Error.new("Invalid thread count: #{n_threads}")
        end
        unless run
          opts.on("--target TRIPLE", "Target triple") do |triple|
            compiler.codegen_target = Codegen::Target.new(triple)
          end
        end
        opts.on("--verbose", "Display executed commands") do
          compiler.verbose = true
        end
        opts.on("--static", "Link statically") do
          compiler.static = true
        end
        if command == "build"
          opts.on("--force", "Build even when nothing the output was built from has changed") do
            @force_build = true
          end
          opts.on("--stale-key FILE", "iyi: write stale key output to FILE") do |file|
            compiler.stale_key = file
          end
          opts.on("--stale-accept FILE", "iyi: stale accept file") do |file|
            compiler.stale_accept = file
          end
          opts.on("--stale-block FILE", "iyi: stale block file") do |file|
            compiler.stale_block = file
          end
          opts.on("--stale-dump-elements FILE", "iyi: stale dump elements file") do |file|
            compiler.stale_dump_elements = file
          end
          opts.on("--stale-inputs FILE", "iyi: write the inputs this build read to FILE") do |file|
            compiler.stale_inputs = file
          end
        end
      end

      opts.on("--stdin-filename ", "Source file name to be read from STDIN") do |stdin_filename|
        has_stdin_filename = true
        filenames << stdin_filename
      end

      if single_file
        opts.before_each do |arg|
          opts.stop if !arg.starts_with?('-') && arg.ends_with?(".cr")
          opts.stop if File.file?(arg)
        end
      end

      opts.unknown_args do |before, after|
        opt_filenames = before
        opt_arguments = after
      end
    end

    compiler.link_flags = link_flags.join(' ') unless link_flags.empty?

    filenames += opt_filenames.not_nil!
    arguments = opt_arguments.not_nil!

    if single_file && (files = filenames[1..-1]?)
      arguments = files + arguments
      filenames = [filenames[0]]
    end

    if filenames.size == 0 || (cursor_command && cursor_location.nil?)
      STDERR.puts option_parser
      exit 1
    end

    sources = [] of Compiler::Source
    if has_stdin_filename
      sources << Compiler::Source.new(filenames.shift, STDIN.gets_to_end)
      @stdin_source = true
    elsif accepts_project && filenames == ["."]
      filenames[0] = project_entry(command)
    end
    sources.concat gather_sources(filenames)

    # iyi: an iyi program gets iyi's prelude (SPEC.md, "0.1.0", item 3).
    #
    # Decided by the entry file's extension, which is the only thing the
    # compiler knows before it reads anything. `--prelude` still wins, and a
    # `.cr` file is untouched — the two languages share this compiler and do
    # not share a standard library.
    # The extension is the stored name's (`gather_sources`), compared as it
    # is stored. The case was folded here instead, so on Windows a file
    # stored as `UP.IYI` got iyi's prelude and the other language's lexer
    # (`Lexer.iyi_source?`), and valid iyi answered `unexpected token:
    # "!"`; such a name is refused now (`Lexer.iyi_miscased?`).
    if (entry = sources.first?) && Lexer.iyi_miscased?(entry.filename)
      abort! Lexer.iyi_miscased_sentence(entry.filename), :USAGE_ERROR
    end
    if !specified_prelude && sources.first?.try(&.filename.ends_with?(".iyi"))
      compiler.prelude = "iyi/prelude"
    end

    output_extension = compiler.cross_compile? ? compiler.codegen_target.object_extension : compiler.codegen_target.executable_extension

    # FIXME: The explicit cast should not be necessary (#15472)
    output_path = ::Path[opt_output_filename.as?(String) || "./"]

    # The recorder looks away for this one question, which may be about the
    # output itself (`ignore_output`), and is told the answer when it is a
    # directory, which is then an input like any other.
    if output_path.ends_with_separator? || BuildInputs.paused { File.directory?(output_path) }
      BuildInputs.current.try &.looked_at(output_path.to_s)
      first_filename = sources.first.filename
      output_filename = (output_path / "#{::Path[first_filename].stem}#{output_extension}").normalize.to_s
      ignore_output(output_filename)

      # Check if we'll overwrite the main source file
      if !compiler.no_codegen? && !run && Iyi.same_file?(first_filename, output_filename)
        abort! "compilation will overwrite source file '#{Iyi.relative_filename(first_filename)}', either change its extension to '.cr' or specify an output file with '-o'", :USAGE_ERROR
      end
    else
      output_filename = output_path.to_s
      if output_path.extension.empty?
        output_filename += output_extension
      end
      ignore_output(output_filename)

      # iyi: and the same question of a name the author typed. The check
      # above covers only the name the compiler derives itself, so
      # `-o good.iyi good.iyi` - one word, typed twice - read the source,
      # built it and linked the executable over it: the program's only
      # copy was 12 KB of ELF, exit 0. A module the entry imports is the
      # same mistake one step removed, and is refused once it is known
      # (`Compiler#codegen`), before anything is written.
      if !compiler.no_codegen? && !run
        if source = sources.find { |candidate| Iyi.same_file?(candidate.filename, output_filename) }
          abort! "-o #{output_filename} names #{Iyi.relative_filename(source.filename)}, the source it would build from, " \
                 "and linking there would replace it. Name the program something else", :USAGE_ERROR
        end
      end
    end

    output_format ||= allowed_formats[0]
    unless output_format.in?(allowed_formats)
      abort! "You have input an invalid format: #{output_format}. Supported formats: #{allowed_formats.join(", ")}", :USAGE_ERROR
    end
    # iyi: data has no colour. The program's colour reaches the text of its
    # messages, and `check -f json` on a terminal carried `\u001b[33;1m
    # (compile-time type is (String | Nil))\u001b[39;22m` in "message".
    compiler.color = false if output_format == "json"

    abort! "maximum number of threads cannot be lower than 1", :USAGE_ERROR if compiler.n_threads < 1
    validate_mcpu(compiler)

    if !compiler.no_codegen? && !run && Dir.exists?(output_filename)
      abort! "can't use `#{output_filename}` as output filename because it's a directory", :USAGE_ERROR
    end

    # iyi: and the directory it would be written into, which nothing asked
    # about until the linker did: `-o nodir/prog` reached `ld.lld` and came
    # back as "ld.lld: error: cannot open output file ...: No such file or
    # directory" - a message from a program the author did not run, after a
    # whole compilation had already been paid for.
    if !compiler.no_codegen? && !run
      directory = File.dirname(output_filename)
      unless Dir.exists?(directory)
        abort! "there is no #{directory} to write #{File.basename(output_filename)} into", :USAGE_ERROR
      end

      # The same sentence for a directory that is there and will not take
      # the file. `-o ro/prog` under a mode-500 directory was three lines
      # of `ld.lld: error: cannot open output file`, once per link
      # attempt, for a permission bit.
      unless Iyi.writable_directory?(directory)
        abort! "#{directory} will not take #{File.basename(output_filename)}: no permission to write there", :USAGE_ERROR
      end

      # A build moves its output aside after the up-to-date check instead, so
      # that a program that is running and current is left running in place.
      move_output_aside(compiler, output_filename) unless defer_move_aside
    end

    if run
      emit_base_filename = ::Path[sources.first.filename].stem
    end

    # iyi: the artifacts a workspace keeps, where nobody said otherwise.
    #
    # A library arrives as `.iyimod` files and no source (III.7). Told
    # `--use-iyimod DIR` a build reads them first and does not open a
    # source at all — that is the flag's contract and it is untouched here.
    # Told nothing, a build used to have no way to reach one, so a
    # workspace that `build --use-iyimod mods` compiles was `can't find
    # module 'app/base'` under `iyi build`, `iyi run` and `iyi test`: the
    # library was there, as the thing it ships as.
    #
    # Source first, so a workspace with its sources present compiles
    # exactly as it did — the artifact is reached for a module whose file
    # is not there, which is the case that used to be an error. The same
    # reading the language server, `check` and `doc` do; the name is
    # `Compiler.workspace_artifacts`.
    if compiler.use_iyimod.nil?
      if entry = sources.first?
        root = Compiler.header_root_of(entry.filename, entry.code) || File.dirname(entry.filename)
        if artifacts = Compiler.workspace_artifacts(root)
          compiler.use_iyimod = artifacts
          compiler.iyi_prefers_source = true
        end
      end
    end

    @config = CompilerConfig.new compiler, sources, output_filename, emit_base_filename,
      arguments, specified_output, hierarchy_exp, cursor_location, output_format.not_nil!,
      includes, excludes, verbose, check, tallies
  end

  # iyi: the output is what the up-to-date check stamps after the build, not
  # an input, and the questions `create_compiler` asks next are about it. Told
  # before they are asked: an output a build has just written is one whose
  # time cannot vouch for it (`BuildInputs.racy?`), so the recorder would read
  # the whole program to fingerprint it - 1.8 s of a debug compiler's 2.0 s,
  # on a 1.3 MB program, in the build after a build.
  #
  # And what the link writes beside it, which the build asks about too
  # (`move_output_aside` moves a busy `.pdb`): taken for an input, the
  # `.pdb` the last link wrote never matched its record, and a Windows build
  # with nothing changed was never up to date (job 120808845030).
  private def ignore_output(output_filename : String) : Nil
    return unless inputs = BuildInputs.current
    inputs.ignore(output_filename)
    {% if flag?(:msvc) %}
      inputs.ignore("#{output_filename.rchop(::Path[output_filename].extension)}.pdb")
    {% end %}
    {% if flag?(:darwin) %}
      inputs.ignore("#{output_filename}.dwarf")
    {% end %}
  end

  # Windows will not write over a program that is running, nor over a
  # read-only file, and the linker said so only after the whole
  # compile: "LNK1104: cannot open file", exit status 1104, and the
  # linker's command line on stderr. It does let the file be renamed,
  # which is how `make -f Makefile.win` replaces a running `iyi.exe`,
  # so the old program is moved aside - it goes on running - and the
  # new one written where it was.
  private def move_output_aside(compiler : Compiler, output_filename : String) : Nil
    {% if flag?(:win32) %}
      return if compiler.cross_compile?
      # And the program database the MSVC linker writes beside it,
      # first, so a refusal leaves the program as it was. A `.pdb` a
      # debugger holds open, or a read-only one from an extracted tree,
      # failed the link after the whole compile - "LNK1201: error writing
      # to program database", exit status 1201, the linker's command line
      # - and the linker deleted the program on its way out.
      {% if flag?(:msvc) %}
        unless compiler.debug.none?
          pdb = "#{output_filename.rchop(::Path[output_filename].extension)}.pdb"
          unless Iyi.move_aside_if_busy(pdb)
            abort! "#{pdb} is in use and cannot be replaced or moved aside", :USAGE_ERROR
          end
        end
      {% end %}
      unless Iyi.move_aside_if_busy(output_filename)
        abort! "#{output_filename} is in use and cannot be replaced or moved aside", :USAGE_ERROR
      end
    {% end %}
  end

  private def gather_sources(filenames)
    filenames.map do |filename|
      # And the third is no name at all: `iyi run "$FILE"` with `FILE`
      # unset. `File.expand_path("")` is the working directory, so this
      # answered "Error:  is a directory, not a source file" - a sentence
      # with a hole in it, about a directory nobody named.
      abort! "the file name is empty, so it names nothing", :USAGE_ERROR if filename.empty?
      expanded = File.expand_path(filename)
      # iyi: the commonest thing to get wrong about a command is the name of
      # the file, and the answer to it was "Error: Error opening file with
      # mode 'r': '/…/typo.iyi': No such file or directory" — the word Error
      # twice, a mode nobody asked about, and the path spelled out twice over.
      unless File.file?(expanded)
        # And the second commonest is handing it a directory, which used to
        # come back as "no such file" about a path that is right there — so
        # the reader runs `ls`, finds it, and learns nothing. Same sentence
        # `doc` and `mod` give, because it is the same mistake.
        abort! "#{filename} is a directory, not a source file", :USAGE_ERROR if Dir.exists?(expanded)
        abort! "no such file: #{filename}", :USAGE_ERROR
      end
      # The name as stored, which the language and `Lexer.iyi_miscased?`
      # are read off.
      expanded = Lexer.stored_name(expanded)
      Compiler::Source.new(expanded, File.read(expanded))
    end
  rescue exc : IO::Error
    abort! exc, :CODE_ERROR
  end

  private def setup_simple_compiler_options(compiler, opts)
    opts.on("-d", "--debug", "Add full symbolic debug info") do
      compiler.debug = Iyi::Debug::All
    end
    opts.on("--no-debug", "Skip any symbolic debug info") do
      compiler.debug = Iyi::Debug::None
    end
    opts.on("-D FLAG", "--define FLAG", "Define a compile-time flag") do |flag|
      compiler.flags << flag
    end
    opts.on("--error-trace", "Show full error trace") do
      @error_trace = true
      compiler.show_error_trace = true
    end
    opts.on("--release", "Compile in release mode (-O3 --single-module)") do
      compiler.release!
    end
    opts.on("-O LEVEL", "Optimization mode: 0, 1, 2, 3, s, z") do |level|
      if mode = Compiler::OptimizationMode.from_level?(level)
        compiler.optimization_mode = mode
      else
        raise Error.new("Invalid optimization mode: O#{level}")
      end
    end
    opts.on("--single-module", "Generate a single LLVM module") do
      compiler.single_module = true
    end
    opts.on("--threads NUM", "Maximum number of threads to use") do |n_threads|
      compiler.n_threads = n_threads.to_i? || raise Error.new("Invalid thread count: #{n_threads}")
    end
    opts.on("-s", "--stats", "Enable statistics output") do
      compiler.progress_tracker.stats = true
    end
    opts.on("-p", "--progress", "Enable progress output") do
      compiler.progress_tracker.progress = true
    end
    opts.on("-t", "--time", "Enable execution time output") do
      @time = true
    end
    opts.on("-h", "--help", "Show this message") do
      puts opts
      exit
    end
    opts.on("--no-color", "Disable colored output") do
      @color = false
      compiler.color = false
    end
    target_specific_opts(opts, compiler)
    setup_compiler_warning_options(opts, compiler)
    opts.invalid_option { }
  end

  # iyi: whether LLVM knows the `--mcpu` it was given, asked before anything
  # is compiled. It was handed over unchecked, and an unknown name reached
  # each codegen thread: `iyi build --mcpu nonesuch` printed "'nonesuch' is
  # not a recognized processor for this target" once per thread, the lines
  # running into each other, then "LLVM ERROR: 64-bit code requested on a
  # subtarget that doesn't support it!", and died in `abort()`, exit
  # 0xC0000409 on Windows. LLVM's C interface has no question for this, and
  # its one list of the names is what `--mcpu help` prints to stderr as a
  # target machine is made; so a child of this binary is asked for that list,
  # for this target. When it cannot answer, LLVM is left to answer as before.
  private def validate_mcpu(compiler) : Nil
    cpu = compiler.mcpu
    return if cpu.nil? || cpu.empty? || cpu == LLVM.host_cpu_name
    return unless exe = Process.executable_path
    listing = IO::Memory.new
    Process.run(exe, ["build", "--target", compiler.codegen_target.to_s, "--mcpu", "help"],
      env: {"IYI_OPTS" => nil, "CRYSTAL_OPTS" => nil}, error: listing)
    # "Available CPUs for this target:", a blank line, one `  name - what`
    # a line, and "Available features for this target:" after them.
    known = [] of String
    listed = false
    listing.to_s.each_line do |line|
      if line.starts_with?("Available")
        break if listed
        listed = true
      elsif listed && !line.blank?
        known << line.strip.split(' ', 2).first
      end
    end
    return if known.empty? || known.includes?(cpu)
    abort! "--mcpu #{cpu} is not a CPU LLVM knows for #{compiler.codegen_target}; `--mcpu help` lists the ones it does", :USAGE_ERROR
  rescue IO::Error
  end

  private def target_specific_opts(opts, compiler)
    opts.on("--mcpu CPU", "Target specific cpu type") do |cpu|
      if cpu == "native"
        compiler.mcpu = LLVM.host_cpu_name
      else
        compiler.mcpu = cpu
        if cpu == "help"
          # LLVM will display a help message the moment the target machine is
          # created, but "help" is not a valid CPU name, so exit immediately
          compiler.create_target_machine
          exit
        end
      end
    end
    opts.on("--mattr CPU", "Target specific features") do |features|
      compiler.mattr = features
    end
    opts.on("--mcmodel MODEL", "Target specific code model") do |mcmodel|
      compiler.mcmodel = case mcmodel
                         when "default" then LLVM::CodeModel::Default
                         when "tiny"    then LLVM::CodeModel::Tiny
                         when "small"   then LLVM::CodeModel::Small
                         when "kernel"  then LLVM::CodeModel::Kernel
                         when "medium"  then LLVM::CodeModel::Medium
                         when "large"   then LLVM::CodeModel::Large
                         else
                           abort! "--mcmodel should be one of: default, kernel, tiny, small, medium, large", :USAGE_ERROR
                         end
    end
  end

  private def setup_compiler_warning_options(opts, compiler)
    opts.on("--warnings all|none", "Which warnings to detect. (default: all)") do |w|
      compiler.warnings.level = case w
                                when "all"
                                  Iyi::WarningLevel::All
                                when "none"
                                  Iyi::WarningLevel::None
                                else
                                  abort! "--warnings should be all, or none", :USAGE_ERROR
                                end
    end
    opts.on("--error-on-warnings", "Treat warnings as errors.") do |w|
      compiler.warnings.error_on_warnings = true
    end
    opts.on("--exclude-warnings <path>", "Exclude warnings from path (default: lib)") do |f|
      compiler.warnings.exclude_lib_path = false
      compiler.warnings.exclude_path(f)
    end
    # iyi: where each `g.spawn` runs, and what kept one in its spawner's
    # unit (SPEC.md III.4.15, III.4.18): notes, not warnings, so they never
    # fail a build. `-std` adds std's and the prelude's own spawns.
    opts.on("--explain-spawn", "Note where each spawn runs: in parallel in a unit of its own, or in its spawner's unit and why") do
      compiler.warnings.explain_spawn = Iyi::WarningCollection::ExplainSpawn::Program unless compiler.warnings.explain_spawn.all?
    end
    opts.on("--explain-spawn-std", "As --explain-spawn, and std's and the prelude's spawns too") do
      compiler.warnings.explain_spawn = Iyi::WarningCollection::ExplainSpawn::All
    end

    compiler.warnings.exclude_lib_path = true
  end

  private def validate_emit_values(values)
    emit_targets = Compiler::EmitTarget::None
    values.each do |value|
      if target = Compiler::EmitTarget.parse?(value.gsub('-', '_'))
        emit_targets |= target
      else
        abort! "invalid emit value '#{value}'", :USAGE_ERROR
      end
    end
    emit_targets
  end

  # iyi: what the filesystem said, as a sentence about the path the author
  # named. Crystal's own wording for a `File::Error` is "Error opening file
  # with mode 'r': '<path>': Permission denied" — it names an argument of
  # `open(2)` nobody passed, and prefixed with "Error: " it says the word
  # twice. The path and the reason are the two facts.
  private def filesystem_sentence(ex : IO::Error) : String
    reason = ex.os_error.try(&.message) || ex.message.to_s
    ex.is_a?(File::Error) ? "#{ex.file}: #{reason}" : reason
  end

  private def abort!(msg, exit : Command::Exit)
    print_error(msg)
    exit exit.to_i
  end

  private def print_error(msg)
    if @json_output
      json_report { |json| json_message_frame(json, msg.to_s) }
      return
    end
    # This is for the case where the main command is wrong
    @color = false if ARGV.includes?("--no-color") || !Colorize.default_enabled?(STDOUT, STDERR)
    Iyi.print_error(msg, @color)
  end

  # iyi: a refusal with no place in a source file, as a `-f json` frame: the
  # shape every frame has, with the place left empty as an error from a
  # macro's virtual file leaves it. `no such file: x.iyi` was text there.
  private def json_message_frame(json : JSON::Builder, message : String) : Nil
    json.object do
      json.field "file", ""
      json.field "line", nil
      json.field "column", nil
      json.field "size", 0
      json.field "message", message
    end
  end

  private def self.iyi_opts
    Config.env("OPTS").try { |opts| Process.parse_arguments(opts) }
  rescue ex
    raise Error.new("Failed to parse #{Command.program_name.upcase}_OPTS: #{ex.message}")
  end

  # Constructs an `OptionParser` from the given block and runs it twice, first
  # time with `IYI_OPTS`, second time with the given *options*.
  #
  # Only flags are accepted in the first run; positional arguments, invalid
  # options (where they might be treated as normal arguments), and `--` are all
  # disallowed. The option parser should not define any subcommands.
  def self.parse_with_iyi_opts(options, & : OptionParser ->)
    option_parser = OptionParser.new { |opts| yield opts }

    if iyi_opts = self.iyi_opts
      old_unknown_args = option_parser.@unknown_args
      old_invalid_option = option_parser.@invalid_option
      old_before_each = option_parser.@before_each

      option_parser.unknown_args { }
      option_parser.invalid_option { |opt| raise OptionParser::InvalidOption.new(opt) }
      option_parser.before_each do |opt|
        raise Error.new "IYI_OPTS may not contain --" if opt == "--"
      end

      option_parser.parse(iyi_opts)
      unless iyi_opts.empty?
        raise Error.new "IYI_OPTS may not contain positional arguments"
      end

      option_parser.unknown_args(&old_unknown_args) if old_unknown_args
      option_parser.invalid_option(&old_invalid_option)
      if old_before_each
        option_parser.before_each(&old_before_each)
      else
        option_parser.before_each { }
      end
    end

    option_parser.parse(options)
    option_parser
  end

  private def parse_with_iyi_opts(& : OptionParser ->)
    Command.parse_with_iyi_opts(@options) { |opts| yield opts }
  end

  # iyi: with the colour this command has, which is none unless the output
  # is a terminal. `Compiler#color?` defaulted to true and nothing here set
  # it, so a message's colour reached a file `iyi check` was redirected to.
  private def new_compiler
    @compiler = Compiler.new.tap(&.color = @color)
  end
end
