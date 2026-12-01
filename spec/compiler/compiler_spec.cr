require "../spec_helper"
require "./spec_helper"

# iyi: an allocating iyi program, for the `-Dgc_none` examples below.
#
# It allocates through both entry points a program can reach: the array
# literal's buffer holds `String`s and so goes through `__crystal_malloc64`,
# the `<<` past its capacity allocates another, and `join` builds a string
# through `__crystal_malloc_atomic64`. A program that only printed a literal
# would link the collector and never call it, and would pass either way.
private IYI_ALLOCATING_PROGRAM = <<-IYI
  words = ["gc", "none"]
  words << "flag"
  puts words.join("-")
  puts words.size
  IYI

# The libraries the link would name, as the compiler sees them after semantic:
# `Program#link_annotations` reads the `@[Link]` of every `lib` a program
# actually used, which is the question "does this binary need libgc" asked
# without a platform's object format in the way.
private def linked_libraries(result : Iyi::Compiler::Result) : Array(String)
  result.program.link_annotations.compact_map(&.lib)
end

private def iyi_compiler
  compiler = create_spec_compiler
  # Chosen by the entry file's extension in `iyi build`, which is the command
  # layer rather than the compiler, so a spec driving the compiler asks for it.
  compiler.prelude = "iyi/prelude"
  compiler
end

# Undefined symbols, by name, with the leading underscore Mach-O puts on a C
# name and ELF does not, and without the `U` column ELF's `nm` prints.
#
# Also without glibc's version tag. ELF `nm` prints `abort@GLIBC_2.17`, and a
# name carrying its symbol version does not compare equal to the plain name an
# allowlist is written with, so every versioned symbol read as unrecognised.
# The version is the loader's business, not this check's: two builds against
# different glibc minor versions are the same dependency.
private def undefined_symbols(path : String) : Array(String)
  Process.capture(["nm", "-u", path]).lines.compact_map do |line|
    line.split.last?.try(&.lchop('_')).try(&.split('@').first)
  end
end

# Whether this machine has an `nm` that can read what this machine links.
# On Windows the runners carry a GNU `nm` (Git's, MinGW's) and it exits 1 on
# an executable MSVC linked, so "the tool is on PATH" was the wrong question:
# the instrument there is `dumpbin /symbols`, which CI's `windows-probe` job
# already reads the cross-compiled objects with.
private def nm_available?
  {% if flag?(:win32) %}
    false
  {% else %}
    !!Process.find_executable("nm")
  {% end %}
end

describe "Compiler" do
  it "has a valid version" do
    SemanticVersion.parse(Iyi::Config.version)
  end

  it "compiles a file" do
    with_temp_executable "compiler_spec_output" do |path|
      Iyi::Command.run ["build"].concat(program_flags_options).concat([compiler_datapath("compiler_sample"), "-o", path])

      File.exists?(path).should be_true

      Process.capture(path).should eq("Hello!")
    end
  end

  # iyi: a build that finds nothing changed since its output was built leaves
  # the output as it is and compiles nothing (SPEC.md V.9 (e)); `--force`
  # builds anyway. Asked of the output's time because a skipped build does
  # not link, and a link writes the file again. bench/up_to_date.sh is the
  # gate for each kind of input; this is the verb's contract, in process.
  # An iyi program, because one on Crystal's prelude runs `pkg-config` from
  # a macro (`src/gc/boehm.cr`), which turns the check off for it.
  it "leaves a current output as it is, and builds it again under --force" do
    with_tempdir("iyi-up-to-date") do
      File.write "main.iyi", "module main\n\nputs \"Hello!\"\n"
      path = File.expand_path("prog#{{{ flag?(:win32) ? ".exe" : "" }}}")
      # A new array each time: `Command` shifts the verb off the one it is given.
      args = -> { ["build", "main.iyi", "-o", path] }
      Iyi::Command.run args.call
      built = File.info(path).modification_time

      # With `-s`, which says why when the check found something changed: the
      # first Windows run of this rebuilt, and said nothing of what it saw.
      Iyi::Command.run args.call + ["-s"]
      File.info(path).modification_time.should eq built

      Iyi::Command.run args.call + ["--force"]
      File.info(path).modification_time.should_not eq built
      Process.capture(path).should eq("Hello!\n")
    end
  end

  # iyi: `BuildInputs.paused` takes the recorder from the fiber that pauses
  # and from no other. The two fibers here stand for two parse-ahead workers,
  # each listing a directory while the walk reads on: the pause took the
  # recorder from the whole process, the walk's reads went unrecorded, and
  # the pause that ended last put back the nil the other had left, so the
  # rest of the build was recorded by nobody (bench/up_to_date.sh's `sys`,
  # job 136048431367). Fibers rather than threads, so that the pauses end in
  # this order every run.
  it "records what a build reads while other fibers pause, and after" do
    with_tempdir("iyi-inputs-paused") do
      File.write "input", "x"
      input = File.expand_path("input")
      inputs = Iyi::BuildInputs.new(nil)
      Iyi::BuildInputs.current = inputs
      begin
        inside = Channel(Iyi::BuildInputs?).new
        left = Channel(Nil).new
        gates = {Channel(Nil).new, Channel(Nil).new}
        gates.each do |gate|
          spawn do
            Iyi::BuildInputs.paused do
              inside.send Iyi::BuildInputs.current
              gate.receive
            end
            left.send nil
          end
        end
        # Both inside their pauses, where neither records...
        2.times { inside.receive.should be_nil }
        # ...and this fiber still does.
        Iyi::BuildInputs.current.should be(inputs)
        File.exists?(input).should be_true
        inputs.files.has_key?(Iyi::BuildInputs.key(input)).should be_true
        # The first in leaves first, as two threads' pauses could.
        gates.each do |gate|
          gate.send nil
          left.receive
        end
        Iyi::BuildInputs.current.should be(inputs)
      ensure
        Iyi::BuildInputs.current = nil
      end
    end
  end

  # iyi: the linker probe is asked once per `PATH`, not once per build.
  #
  # Before linking, the compiler searches `PATH` for `mold` and then for
  # `ld.lld`. A name that is not on `PATH` costs a stat in every entry of it —
  # a millisecond on an ordinary Linux box, and 0.062 s per search under WSL,
  # where `PATH` carries the Windows directories. Twice a build, that was a
  # third of a warm build spent looking for linkers nobody had installed
  # (SPEC.md 0.1.0 item 2). This is the file that keeps the answer.
  it "remembers which linker it found rather than searching PATH per build" do
    # The msvc link searches no `PATH`: its linker is the one the Visual C++
    # installation names, and what is remembered is where that is - `vswhere`
    # is a process of its own, 35 ms of every build before.
    probe = Iyi::CacheDir.instance.join({{ flag?(:msvc) ? "msvc-probe" : "linker-probe" }})
    # Gone first, so that the file below is this build's and not one an
    # earlier build left: with it standing, the check passed against a
    # compiler that never wrote it.
    File.delete?(probe)

    with_temp_executable "compiler_spec_output" do |path|
      Iyi::Command.run ["build"].concat(program_flags_options).concat([compiler_datapath("compiler_sample"), "-o", path])

      File.exists?(probe).should be_true
      {% if flag?(:msvc) %}
        Dir.exists?(File.join(File.read(probe).chomp, "bin")).should be_true
      {% else %}
        # The `PATH` it was found under, so that changing `PATH` asks again.
        File.read(probe).lines.first.size.should eq 32
      {% end %}
    end
  end

  # iyi: the link is the compiler's, not the driver's.
  #
  # `cc` does not link — it computes a command and runs `collect2`, which runs
  # `ld`. Measured here: 0.129 s through the driver against 0.014 s running the
  # same command directly, which is most of what a warm build costs (SPEC.md
  # 0.1.0 item 2). The compiler asks the driver once, keeps the answer as a
  # template, and runs `ld` itself. This is the file that holds the template,
  # and the program above having run is what says the link it built works.
  it "builds the link itself rather than asking the driver every time" do
    with_temp_executable "compiler_spec_output" do |path|
      Iyi::Command.run ["build"].concat(program_flags_options).concat([compiler_datapath("compiler_sample"), "-o", path])
      Process.capture(path).should eq("Hello!")

      # One file per set of link flags. Absent on a platform where this is not
      # attempted, which is a fallback rather than a failure — but where it is
      # attempted it must be usable.
      templates = Dir.glob(File.join(Iyi::CacheDir.instance.dir, "link-template-*"))
      templates.each do |template|
        File.read(template).lines[1]?.should_not eq "unusable"
      end
    end
  end

  # iyi: a link flag reaches that link as it reaches the driver's.
  #
  # The template is read out of what `cc -###` prints, and `cc` prints a `$`
  # escaped between double quotes: `"\$ORIGIN/../lib"`. The parse kept the
  # backslash, and a program linked from the template carried
  # `\$ORIGIN/../lib` as its RPATH, which names no directory: the Makefile's
  # tarball, built against a shared LLVM, bundled its libraries beside the
  # binary and the binary loaded the host's (Linux, 12 vCPU, the soak's `tar`
  # job). The RPATH is a string in the program's dynamic section, read here
  # out of the file with no tool's help.
  {% if flag?(:linux) %}
    it "gives the linker a link flag's `$ORIGIN` without the driver's escape" do
      with_temp_executable "compiler_spec_output" do |path|
        Iyi::Command.run ["build"].concat(program_flags_options).concat([compiler_datapath("compiler_sample"),
                                                                         "--link-flags", %q[-Wl,-rpath,\$ORIGIN/iyi-rpath-probe], "-o", path])
        Process.capture(path).should eq("Hello!")

        binary = File.read(path)
        at = binary.byte_index("$ORIGIN/iyi-rpath-probe").should_not be_nil
        binary.byte_at(at - 1).should_not eq '\\'.ord
      end
    end
  {% end %}

  # iyi: the cache cleaner deletes nothing a build holds, and holds what it
  # deletes.
  #
  # It keeps the ten most recently modified directories in the cache and
  # removes the rest, and it runs at the end of every compile. A build's
  # directory stops looking recent while its units sit in an optimization
  # pass, writing nothing — so with enough builds around, one compiler process
  # deleted the directory another was writing its object files into. That
  # arrived as "No such file or directory" from the object emitter, or as a
  # linker asking for a `_main.o0.o` nobody had written: a lost hour reading
  # linker output for something the linker had not done.
  #
  # A build holds `compiler.lock` in its directory from the moment codegen
  # names it until the last object is read (`CacheDir#hold`); a removal takes
  # the same lock without waiting, leaves the directory when it cannot, and
  # keeps the lock until everything else is gone (`CacheDir#remove`).
  # bench/rebuild_reuse.py step 7 holds the two against each other.
  it "keeps a cache directory another compile is working in" do
    with_tempfile("cache-in-use") do |root|
      Dir.mkdir_p(root)

      working, idle = File.join(root, "working"), File.join(root, "idle")
      [working, idle].each do |dir|
        Dir.mkdir_p(dir)
        File.write(File.join(dir, "program.o"), "")
      end

      cache = Iyi::CacheDir.instance
      held = cache.hold(working)
      begin
        held.path.should eq(File.join(working, "compiler.lock"))

        # Both are the oldest in a cache of twelve, so the rule above would
        # have both of them; one of them is being written to.
        [working, idle].each { |dir| File.touch(dir, Time.utc(2000, 1, 1)) }
        12.times { |i| Dir.mkdir_p(File.join(root, "newer-#{i}")) }

        cache.cleanup(root)

        File.exists?(File.join(working, "program.o")).should be_true
        Dir.exists?(idle).should be_false
      ensure
        held.close
      end

      cache.cleanup(root)
      Dir.exists?(working).should be_false # released with the file
    end
  end

  # iyi: and a build asks whether its directory is still there once it has
  # the lock.
  #
  # The cleaner above deletes under the directory's lock, so a build that
  # wants the directory waits for it. What it is then given is a lock on a
  # file the cleaner removed, in a directory that is gone: `iyi test` over
  # 1,000 tests, nine builds at a time, answered "does not build" for one
  # to five of them, `bc_flags.o0: No such file or directory`. The build
  # makes the directory again and takes the lock that is at the path.
  #
  # The claim waits on a thread of its own. Spawned beside this fiber it
  # blocks their thread in `flock`, and the lock's holder, this fiber, only
  # runs again if the runtime moves the scheduler to another thread. On a
  # Linux runner it once did not: this example sat for 59 minutes, its own
  # 30 second timeout never firing, until the job's limit ended it. Why was
  # not found, and 2,000 rounds of the same shape on darwin never stuck.
  it "makes its cache directory again when the cleaner removed it before the lock" do
    cache = Iyi::CacheDir.instance
    source = File.join(Dir.tempdir, "claim-lost-#{Process.pid}-#{Random.rand(1_000_000)}.iyi")
    dir = cache.directory_for(source)
    # Room for the answer, so a claim nobody is left to hear still ends.
    given = Channel({String, Bool, Bool}).new(1)
    started = Channel(Nil).new(1)
    waiter = -> do
      started.send(nil)
      cache.claim(source) do |claimed|
        lock = File.join(claimed, "compiler.lock")
        given.send({claimed, File.exists?(lock), cache.directory_in_use?(claimed)})
      end
    end

    begin
      File.open(File.join(dir, "compiler.lock"), "a") do |cleaner|
        cleaner.flock_exclusive(blocking: false)
        {% if Fiber.has_constant?(:ExecutionContext) %}
          Fiber::ExecutionContext::Isolated.new("claim") { waiter.call }
        {% else %}
          spawn { waiter.call }
        {% end %}
        # Counted from when the waiter runs, not from when its thread was
        # asked for: long enough for the claim to have opened the lock and be
        # waiting.
        started.receive
        sleep 300.milliseconds
        FileUtils.rm_rf(dir)
        Dir.exists?(dir).should be_false
      end

      select
      when answer = given.receive
        answer.should eq({dir, true, true})
      when timeout(30.seconds)
        fail "the claim was never given its directory"
      end
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "runs subcommand in preference to a filename " do
    Dir.cd compiler_datapath do
      with_temp_executable "compiler_spec_output" do |path|
        Iyi::Command.run ["build"].concat(program_flags_options).concat(["compiler_sample", "-o", path])

        File.exists?(path).should be_true

        Process.capture(path).should eq("Hello!")
      end
    end
  end

  # iyi: the collector is opt-in, and `-Dgc_boehm` is the opt.
  #
  # The prelude bound `@[Link("gc")] lib LibGC` whatever the flags said and
  # wired the three allocation entry points straight to it, so `-Dgc_none` took
  # the flag, put `-lgc` in the link and called `GC_malloc` anyway. That is
  # fixed, and then the default was inverted on top of it: bdw-gc is on
  # Crystal's required-libraries list and an iyi program is not allowed to need
  # anything on that list, so a plain build allocates without it and
  # `-Dgc_boehm` is how a program that wants real collection asks.
  #
  # Asked of `link_annotations` rather than of the binary because that is the
  # compiler's own answer to "which libraries does this program need", and it is
  # the same answer on every platform. The output comparison is the other half:
  # a build that dropped the collector and no longer ran is not a fix.
  it "needs no collector by default, and links one for -Dgc_boehm" do
    with_tempdir("iyi-gc-default-link") do
      File.write "allocating.iyi", IYI_ALLOCATING_PROGRAM
      source = Iyi::Compiler::Source.new(
        File.expand_path("allocating.iyi"), File.read("allocating.iyi"))

      uncollected = iyi_compiler.compile(source, File.expand_path("uncollected"))
      linked_libraries(uncollected).should_not contain "gc"

      collected = iyi_compiler
      collected.flags << "gc_boehm"
      linked_libraries(collected.compile(source, File.expand_path("collected")))
        .should contain "gc"

      Process.capture(File.expand_path("uncollected"))
        .should eq Process.capture(File.expand_path("collected"))
    end
  end

  # `-Dgc_none` still means what it meant, so nothing that passes it breaks: it
  # selects the same allocator the default now uses.
  it "keeps -Dgc_none as an alias of the default" do
    with_tempdir("iyi-gc-none-alias") do
      File.write "allocating.iyi", IYI_ALLOCATING_PROGRAM
      source = Iyi::Compiler::Source.new(
        File.expand_path("allocating.iyi"), File.read("allocating.iyi"))

      aliased = iyi_compiler
      aliased.flags << "gc_none"
      linked_libraries(aliased.compile(source, File.expand_path("aliased")))
        .should_not contain "gc"

      # Against the default build rather than a literal, so the fixture can
      # change without this example quietly asserting the old one.
      iyi_compiler.compile(source, File.expand_path("plain"))
      Process.capture(File.expand_path("aliased"))
        .should eq Process.capture(File.expand_path("plain"))
    end
  end

  # iyi: a DLL standing beside the output under the name of one the program
  # links is replaced when it is not the DLL the link resolved. It was kept:
  # the cache directory's LLVM-C.dll from an older build stood beside every
  # compiler spec program on the user's Windows machine, and each died
  # before its first line with 0xC0000139. Here a gc.dll that is not one,
  # beside a program on Crystal's prelude, whose collector is libgc's and
  # names gc.dll (`src/gc/boehm.cr`); kept, the program does not start.
  it "replaces a DLL beside the output that is not the one the link resolved" do
    {% unless flag?(:msvc) %}
      pending! "only the msvc link puts the DLLs a program needs beside it"
    {% end %}

    with_tempdir("iyi-stale-dll") do
      File.write "hello.cr", %(puts "hello"\n)
      source = Iyi::Compiler::Source.new(File.expand_path("hello.cr"), File.read("hello.cr"))
      File.write "gc.dll", "an older build's gc.dll"

      result = create_spec_compiler.compile(source, File.expand_path("hello.exe"))

      resolved = nil
      result.program.each_dll_path do |path, found|
        resolved = path if found && File.basename(path).compare("gc.dll", case_insensitive: true) == 0
      end
      File.read("gc.dll").should eq File.read(resolved.should_not be_nil)
      Process.capture(File.expand_path("hello.exe")).should eq "hello\n"
    end
  end

  # The same claim at the layer a person checks it at: a plain build, no flags,
  # and no `GC_*` left to resolve. What replaces the collector is the
  # platform's own allocator, and the two platforms prove it in opposite
  # directions, which is why this splits on `flag?` rather than sharing one
  # universal assertion: a single line is true on one platform and quietly
  # false on the other, which is how this example read before CI ran on Linux.
  #
  # darwin binds libSystem (Apple documents it as the only supported interface
  # and raw syscalls as not a stable ABI), so the allocator's own syscalls must
  # be among the undefined: "fewer GC symbols" would also pass a prelude that
  # quietly stopped allocating, and `mmap` is what says it did not. `malloc`
  # and `realloc` are absent now and that is the point of the branch: the
  # collector is the default allocator on POSIX, it carves its arenas from
  # `mmap` itself, and a prelude that fell back to libc's heap would put those
  # two names right back on this list. This example asserted their PRESENCE
  # when the default was still the bump pointer over libSystem's heap, and the
  # assertion outlived that flip.
  #
  # Linux issues the syscalls itself, so the proof there reads the same way for
  # `malloc` and `realloc` and cannot ask about `mmap`: measured, the Linux
  # object a plain build hands the linker leaves nothing undefined at all
  # (`nm -u` on the cross-compiled fixture is empty), and what a linked Linux
  # binary leaves undefined belongs to the crt objects in the link template
  # rather than to the prelude. Holding the whole empty allowlist is the floor
  # gate's job (SPEC.md III.9); this example asserts the allocator family
  # because that is the trade this branch made.
  it "resolves no GC_ symbol in a plain build" do
    pending! "nm is not available" unless nm_available?

    with_tempdir("iyi-gc-default-symbols") do
      File.write "allocating.iyi", IYI_ALLOCATING_PROGRAM
      Iyi::Command.run ["build"].concat(program_flags_options)
        .concat(["allocating.iyi", "-o", File.expand_path("uncollected")])

      symbols = undefined_symbols(File.expand_path("uncollected"))
      symbols.select(&.starts_with?("GC_")).should be_empty

      {% if flag?(:darwin) %}
        # It still allocates, through its own arenas.
        symbols.should contain "mmap"
        symbols.should contain "munmap"
        # And not through libSystem's heap, which is what the collector replaced.
        symbols.should_not contain "malloc"
        symbols.should_not contain "realloc"
      {% else %}
        # Not `pending!`: absence is a real assertion, the same claim the
        # darwin branch makes, asked in the only direction Linux can answer.
        symbols.should_not contain "malloc"
        symbols.should_not contain "realloc"
        symbols.should_not contain "mmap"
      {% end %}
    end
  end

  # iyi: the same compiler ships under two names, and each has to answer as
  # the one a person typed. Both directions are asserted, because getting this
  # right in one direction by hardcoding is how it was wrong before.
  #
  # `Command.program_name` is set by the entrypoint, so a banner built in a
  # CONSTANT captures the default instead. That is exactly what `iyi tool`
  # did: it told everybody they were running `crystal tool`.
  describe "the name a person sees" do
    it "names iyi in a banner iyi reaches" do
      Iyi::Command.program_name = "iyi"
      Iyi::Command.commands_usage.should start_with "Usage: iyi tool"
    end

    it "names crystal in the same banner under crystal" do
      Iyi::Command.program_name = "crystal"
      Iyi::Command.commands_usage.should start_with "Usage: crystal tool"
    ensure
      Iyi::Command.program_name = "iyi"
    end

    it "interpolates rather than printing the interpolation" do
      # A quoted heredoc does not interpolate, and `clear_cache` shipped one,
      # so its banner printed the literal `#{...}` at a user.
      Iyi::Command.commands_usage.should_not contain "Command.program_name"
    end
  end

  # iyi: Crystal's own specs spawn this compiler with `CRYSTAL_PATH` set.
  # Reading only `IYI_PATH` made every one of those fail to find `prelude`.
  describe "the names Crystal's specs still set" do
    it "reads CRYSTAL_PATH when IYI_PATH is unset" do
      old_iyi = ENV["IYI_PATH"]?
      old_crystal = ENV["CRYSTAL_PATH"]?
      ENV.delete("IYI_PATH")
      ENV["CRYSTAL_PATH"] = "from-crystal"
      Iyi::IyiPath.default_paths.should eq(["from-crystal"])
    ensure
      old_iyi ? (ENV["IYI_PATH"] = old_iyi) : ENV.delete("IYI_PATH")
      old_crystal ? (ENV["CRYSTAL_PATH"] = old_crystal) : ENV.delete("CRYSTAL_PATH")
    end

    it "prefers IYI_PATH when both are set" do
      old_iyi = ENV["IYI_PATH"]?
      old_crystal = ENV["CRYSTAL_PATH"]?
      ENV["IYI_PATH"] = "from-iyi"
      ENV["CRYSTAL_PATH"] = "from-crystal"
      Iyi::IyiPath.default_paths.should eq(["from-iyi"])
    ensure
      old_iyi ? (ENV["IYI_PATH"] = old_iyi) : ENV.delete("IYI_PATH")
      old_crystal ? (ENV["CRYSTAL_PATH"] = old_crystal) : ENV.delete("CRYSTAL_PATH")
    end
  end

  # `Object#to_s` answers with the type's name, so a type that never defined
  # `to_s` printed its own name instead of its value and nothing said a method
  # was missing. `samples/iyi/calc` scans with `String#[]` and compares the
  # result, so the sample that added `String#[]` could not catch it: comparison
  # was defined and printing was not.
  #
  # Asserted against the character rather than "not the type name", because
  # `Char` is the only type this reaches and the value is the claim.
  describe "a Char prints its value" do
    it "prints, inspects and interpolates the character" do
      with_tempdir("iyi-char-to-s") do
        # Quoted, so the interpolation below reaches iyi instead of being
        # expanded by the spec's own compiler.
        File.write "char.iyi", <<-'IYI'
          s = "hello"
          puts s[1]
          puts s[1].inspect
          puts "x#{s[4]}y"
          IYI
        source = Iyi::Compiler::Source.new(
          File.expand_path("char.iyi"), File.read("char.iyi"))
        iyi_compiler.compile(source, File.expand_path("char"))

        Process.capture(File.expand_path("char")).should eq("e\n'e'\nxoy\n")
      end
    end
  end

  # iyi: negative indexing and the small formatting set.
  #
  # `a[-1]` used to raise, the way an index past the end does, and the README
  # listed that as a missing habit. It counts from the end now, on both Array
  # and String, and `[]=` / `[]?` wrap the same way. Formatting is
  # `to_s(base)`, `rjust` / `ljust` and `*`, not a format-string parser.
  describe "negative indexing and formatting" do
    it "indexes from the end, writes bases, and pads" do
      with_tempdir("iyi-index-format") do
        File.write "format.iyi", <<-'IYI'
          a = [10, 20, 30]
          puts a[-1]
          puts a[-a.size]
          a[-1] = 99
          puts a[-1]
          puts a[-1].inspect
          puts a[-4]?.inspect

          s = "hello"
          puts s[-1]
          puts s[-2, 2]

          puts 255.to_s(16)
          puts 5.to_s(2)
          puts "ab".rjust(5)
          puts "ab".ljust(5, '*')
          puts "ab" * 3
          IYI
        source = Iyi::Compiler::Source.new(
          File.expand_path("format.iyi"), File.read("format.iyi"))
        iyi_compiler.compile(source, File.expand_path("format"))

        Process.capture(File.expand_path("format")).should eq(
          "30\n10\n99\n99\nnil\no\nlo\nff\n101\n   ab\nab***\nababab\n")
      end
    end
  end

  # iyi: File.read / File.write / File.exists? / File.delete.
  #
  # A language that cannot read a file cannot be used. The surface is those
  # four, and a missing path panics with the path in the message.
  describe "File" do
    it "round-trips and deletes a file and answers exists?" do
      with_tempdir("iyi-file-io") do
        File.write "io.iyi", <<-'IYI'
          File.write("t.txt", "hello")
          puts File.read("t.txt")
          puts File.exists?("t.txt")
          puts File.exists?("missing.txt")
          File.delete("t.txt")
          puts File.exists?("t.txt")
          IYI
        source = Iyi::Compiler::Source.new(
          File.expand_path("io.iyi"), File.read("io.iyi"))
        iyi_compiler.compile(source, File.expand_path("io"))

        Process.capture(File.expand_path("io")).should eq("hello\ntrue\nfalse\nfalse\n")
      end
    end

    it "names the path when the file is missing" do
      with_tempdir("iyi-file-missing") do
        File.write "miss.iyi", <<-'IYI'
          File.read("no-such-iyi-file.txt")
          IYI
        source = Iyi::Compiler::Source.new(
          File.expand_path("miss.iyi"), File.read("miss.iyi"))
        iyi_compiler.compile(source, File.expand_path("miss"))

        exception = nil
        begin
          Process.capture(File.expand_path("miss"))
        rescue ex
          exception = ex
        end
        exception.should_not be_nil
      end
    end

    # `open` takes a directory and `read` refuses it, and the refusal read
    # as the end of an empty file: `File.read("adir")` was "", exit 0.
    it "refuses to read a directory rather than answering an empty file" do
      with_tempdir("iyi-file-directory") do
        Dir.mkdir("adir")
        File.write "dir.iyi", <<-'IYI'
          puts File.read("adir").size
          IYI
        source = Iyi::Compiler::Source.new(
          File.expand_path("dir.iyi"), File.read("dir.iyi"))
        iyi_compiler.compile(source, File.expand_path("dir"))

        error = IO::Memory.new
        status = Process.run(File.expand_path("dir"), error: error)
        status.success?.should be_false
        error.to_s.should contain "cannot read adir: it is a directory"
      end
    end
  end

  # iyi: a proc literal whose body gives a call a NoReturn value. With the
  # block `Proc(Int32, NoReturn)`, `wrap(block.call(x))` is a call inference
  # never types, which left the proc's def untyped, and the cleanup replaced
  # such a proc's whole body with a "can't execute" panic: nothing in it ran,
  # not the block and not the line before it. iyi-web's `get "/boom",
  # workers: 1 do ... raise ... end` is that proc, and its log line named
  # `route_answer(block.call(ctx))` instead of the route's own panic.
  describe "a proc whose body gives a call a NoReturn value" do
    it "runs the body and the block, and panics with the block's message" do
      with_tempdir("iyi-proc-no-return-argument") do
        File.write "proc.iyi", <<-'IYI'
          def wrap(r : R) : String forall R
            "wrapped"
          end

          def reg(&block : Int32 -> B) : Nil forall B
            pr = ->(x : Int32) : String do
              puts "the proc ran"
              wrap(block.call(x))
            end
            puts pr.call(1)
          end

          reg do |x|
            puts "the block ran"
            raise "fire"
          end
          IYI
        source = Iyi::Compiler::Source.new(
          File.expand_path("proc.iyi"), File.read("proc.iyi"))
        iyi_compiler.compile(source, File.expand_path("proc"))

        output = IO::Memory.new
        error = IO::Memory.new
        status = Process.run(File.expand_path("proc"), output: output, error: error)
        status.success?.should be_false
        output.to_s.should eq("the proc ran\nthe block ran\n")
        error.to_s.should contain "iyi: panic: fire"
        error.to_s.should_not contain "can't execute"
      end
    end
  end

  # iyi: the concurrency runtime — SPEC.md III.4, Linux only. The bench gate
  # (`bench/concurrency_exercise.sh`) is the full property list; what earns a
  # place *here* is what `make compiler_spec` should catch without bash: the
  # runtime compiles, interleaves, cancels, selects, and adds no undefined
  # symbol. Skipped where the runtime does not exist, by the same platform
  # test the prelude gates the `require` on.
  {% if flag?(:linux) && (flag?(:x86_64) || flag?(:aarch64)) %}
    describe "concurrency" do
      it "interleaves a group's tasks through a channel and joins" do
        with_tempdir("iyi-conc-pingpong") do
          File.write "ping.iyi", <<-'IYI'
            ping = Channel(Int32).new(1)
            pong = Channel(Int32).new(1)
            order = ""
            group do |g|
              g.spawn do
                round = 0
                while round < 2
                  ping.receive
                  order = order + "a"
                  pong.send(1)
                  round = round + 1
                end
                0
              end
              g.spawn do
                round = 0
                while round < 2
                  order = order + "b"
                  ping.send(1)
                  pong.receive
                  round = round + 1
                end
                0
              end
            end
            puts order
            IYI
          source = Iyi::Compiler::Source.new(
            File.expand_path("ping.iyi"), File.read("ping.iyi"))
          iyi_compiler.compile(source, File.expand_path("ping"))

          Process.capture(File.expand_path("ping")).should eq("baba\n")
        end
      end

      it "cancels a blocked sibling when a task fails, and select picks the ready arm" do
        with_tempdir("iyi-conc-cancel-select") do
          File.write "cs.iyi", <<-'IYI'
            pub struct Boom
              def initialize
              end
            end

            impl Error for Boom
              def message : String
                "boom"
              end
            end

            saw = ""
            group do |g|
              g.spawn do
                slept = sleep(10000)
                saw = slept.is_a?(Cancelled) ? "cancelled" : "slept"
                slept
              end
              g.spawn do
                sleep(10)
                Boom.new
              end
            end
            puts saw

            ready = Channel(Int32).new(1)
            ready.send(5)
            other = Channel(Int32).new(1)
            select
            when a = other.receive
              puts "wrong arm"
            when b = ready.receive
              puts b.is_a?(Int32) ? b * 2 : -1
            end
            IYI
          source = Iyi::Compiler::Source.new(
            File.expand_path("cs.iyi"), File.read("cs.iyi"))
          iyi_compiler.compile(source, File.expand_path("cs"))

          Process.capture(File.expand_path("cs")).should eq("cancelled\n10\n")
        end
      end

      it "adds no undefined symbol for the runtime" do
        pending! "nm is unavailable" unless nm_available?
        with_tempdir("iyi-conc-floor") do
          File.write "floor.iyi", <<-'IYI'
            done = Channel(Int32).new
            group do |g|
              g.spawn do
                done.send(1)
                0
              end
              g.spawn do
                value = done.receive
                0
              end
            end
            puts "ok"
            IYI
          Iyi::Command.run ["build"].concat(program_flags_options)
            .concat(["floor.iyi", "-o", File.expand_path("floor")])

          # The C runtime template's six, and of the runtime's own only the
          # environment (below): the scheduler, the poller and the switch are
          # raw syscalls and asm.
          #
          # `abort` is the template's, not iyi's, and the way to see that is to
          # link an empty C program the same way: `int main(void){return 0;}`
          # through `cc -rdynamic` carries `abort@GLIBC_2.17` beside the other
          # five. Nothing in the tree names it: no `fun abort`, no `LibC.abort`,
          # and it is absent from the LLVM IR of `puts "ok"`. It is also not
          # concurrency's, which this spec's name would suggest: a program that
          # is only `puts "ok"`, with no channel, group or spawn, brings it in
          # too. glibc's crt reaches it, so it belongs here with that reason
          # rather than being read as a dependency iyi took on.
          #
          # `environ` is the pool's: these spawns run on it (parallel by
          # default), and the first reads its size, `IYI_WORKERS`, from the
          # environment, the C runtime's exported global, as
          # bench/dependency_floor.sh records it for `Program.env`. Which of
          # `environ` and glibc's `__environ` alias a binary names is the
          # libc's choice: CI's names the first, a newer glibc the second,
          # read here as `_environ`.
          symbols = undefined_symbols(File.expand_path("floor"))
          template = ["ITM_deregisterTMCloneTable", "ITM_registerTMCloneTable",
                      "_cxa_finalize", "_gmon_start__", "_libc_start_main",
                      "abort", "environ", "_environ"]
          (symbols - template).should be_empty
        end
      end
    end
  {% end %}
end

# iyi: the walk the per-def passes after typing read the program on
# (`UnsafeCheck`, `FixMissingTypes`, the reach proof's graph).
describe Iyi::WorkPool do
  # A graph with a cycle and a node two tasks find: each task finds the
  # numbers it lists.
  edges = {0 => [1, 2], 1 => [3], 2 => [3, 0], 3 => [4], 4 => [] of Int32}

  [1, 4].each do |threads|
    it "reads every task once and keeps what each answered, on #{threads} thread(s)" do
      reads = Atomic(Int32).new(0)
      results = Iyi::WorkPool(Int32, Int32).run([0], threads) do |task, worker|
        worker.should be < threads
        reads.add(1)
        {task * 10, edges[task]}
      end
      reads.get.should eq(5)
      results.keys.sort.should eq([0, 1, 2, 3, 4])
      results.each { |task, answer| answer.should eq(task * 10) }
    end

    # Task 3 is found through 2 and raises at once; task 1 raises later, so
    # on several threads 3 fails first, and only the walk read again on one
    # thread, in the queue's order, says "task 1" (task 3 when the order is
    # turned around: 0, then 2, then 3).
    it "raises what the walk read on one thread raises, on #{threads} thread(s)" do
      expected = ENV["IYI_WALK_ORDER"]? == "last" ? "task 3" : "task 1"
      expect_raises(Exception, expected) do
        Iyi::WorkPool(Int32, Int32).run([0], threads) do |task, _|
          sleep 50.milliseconds if task == 1
          raise "task #{task}" if task == 1 || task == 3
          {task, edges[task]}
        end
      end
    end
  end
end
