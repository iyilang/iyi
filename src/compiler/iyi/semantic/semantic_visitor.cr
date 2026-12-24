# Base visitor for semantic analysis. It traverses the whole
# ASTNode tree, keeping a `current_type` in context, which corresponds
# to the type being visited according to class/module/lib definitions.
abstract class Iyi::SemanticVisitor < Iyi::Visitor
  getter program : Program

  # At every point there's a current type.
  # In the beginning this is the `Program` (top-level), but when
  # a class definition is visited this changes to that type, and so on.
  property current_type : ModuleType

  property! scope : Type
  setter scope

  property vars : MetaVars

  @path_lookup : Type?
  @untyped_def : Def?
  @typed_def : Def?
  @block : Block?

  # iyi: the files `import` is part way through loading, entry file first. A
  # file that appears twice in it is an import cycle — see `check_import_cycle`.
  @iyi_importing = [] of String

  def initialize(@program, @vars = MetaVars.new)
    @current_type = @program
    @exp_nest = 0
    @in_lib = false
    @in_c_struct_or_union = false
    @in_is_a = false
  end

  # Transform require to its source code.
  # The source code can be a Nop if the file was already required.
  def visit(node : Require)
    if expanded = node.expanded
      expanded.accept self
      return false
    end

    if inside_exp?
      node.raise "can't require dynamically"
    end

    location = node.location
    filename = node.string
    relative_to = location.try &.original_read_from

    # iyi: `require "json"` in a `.iyi` file used to load Crystal's standard
    # library and fail somewhere inside it, on a syntax this parser does not
    # have — a syntax error in a file the author never opened, about a library
    # that is not part of this language. A relative require is left alone: it
    # is file inclusion inside one unit, which is how the prelude is written.
    if !node.iyi_prelude? && @program.iyi_prelude? &&
       relative_to.try(&.ends_with?(".iyi")) && !filename.starts_with?('.')
      # `require "json"` was told to write `import json`, which reaches
      # Crystal's `src/json.cr` and fails inside it; iyi's own is std's.
      if iyi_std_module?("std/#{filename}")
        node.raise "iyi has no `require`: iyi's own `#{filename}` is a module of its " \
                   "standard library, reached with `import std/#{filename}` (SPEC.md R-1). " \
                   "`--crystal` gives a program Crystal's library instead, and there " \
                   "`require` means what it means in Crystal"
      end
      node.raise "iyi has no `require`. A module is reached with " \
                 "`import #{filename}`, and it is a path to a file rather than " \
                 "a library name (SPEC.md R-1). There is no standard library " \
                 "to require: the prelude is what a program gets, and README.md " \
                 "says what is in it. `--crystal` gives a program Crystal's " \
                 "library instead, and there `require` means what it means " \
                 "in Crystal"
    end

    # Remember that the program depends on this require
    @program.record_require(filename, relative_to)

    # iyi: and remember it against the file that wrote it, so that a module
    # compiled under `--crystal` can carry its requires to whoever consumes its
    # artifact (SPEC.md IV.1g, `Requires`). A relative require is file
    # inclusion inside this unit and travels with its source, so it is not one
    # of these; a library name is.
    if relative_to && relative_to.ends_with?(".iyi") && !filename.starts_with?('.')
      list = (@program.iyi_module_requires[relative_to] ||= [] of String)
      list << filename unless list.includes?(filename)
    end

    filenames = begin
      @program.find_in_path(filename, relative_to)
    rescue ex : IyiPath::NotFoundError
      message = "can't find file '#{ex.filename}'"
      notes = [] of String

      if ex.filename.starts_with? '.'
        if relative_to
          message += " relative to '#{relative_to}'"
        end
      elsif node.iyi_prelude? && @program.iyi_prelude?
        # iyi: the other language's advice, in iyi's mouth. A program under
        # iyi's library has no shards and no `shard.yml` — `require` is
        # refused for it a few lines above, and `import` is a different node
        # that resolves elsewhere — so the file that reaches here is the
        # prelude this compiler injected, and it is a file on the search
        # path. `IYI_PATH=/nowhere iyi build x.iyi` answered "can't find
        # file 'iyi/prelude'" and then asked whether the author had run
        # `shards install`.
        #
        # Both halves of the condition, because each alone names the wrong
        # language: the node flag marks every injected prelude require,
        # Crystal's included, and the program flag is on for any `Program`
        # that was never told which library it has — which is what made a
        # `require` written in a `.cr` file answer with iyi's search path.
        searched = @program.iyi_path.entries
        notes << String.build do |note|
          note << "This is a file on the search path, not a library name: "
          note << "iyi's prelude and `std` ship beside the compiler. "
          if searched.empty?
            # `IYI_PATH=""` - `"$P"` with `P` unset - is a list with nothing
            # in it, and "Searched, in order:" followed by nothing read as
            # a sentence cut off.
            note << "Nothing was searched: IYI_PATH is set and empty. "
          else
            note << "Searched, in order:\n"
            searched.each { |entry| note << "  " << entry << '\n' }
          end
          note << "IYI_PATH sets that list, and unsetting it uses the one "
          note << "this compiler was built with"
        end
      elsif node.iyi_prelude?
        # iyi: the other half, the prelude `--crystal` injects, which is
        # Crystal's library and not iyi's. The Windows zip does not carry
        # it (Makefile.win says why), and `iyi run --crystal x.iyi` from an
        # install answered with the `shards install` advice below.
        notes << "This is the prelude `--crystal` gives a program: Crystal's standard library, " \
                 "a directory on the search path that iyi's own library does not need. " \
                 "The Windows zip does not include it; a checkout of iyi's source has it in `src`, " \
                 "and IYI_PATH can name that directory"
      else
        notes << <<-NOTE
          If you're trying to require a shard:
          - Did you remember to run `shards install`?
          - Did you make sure you're running the compiler in the same directory as your shard.yml?
          NOTE
      end

      node.raise "#{message}\n\n#{notes.join("\n")}"
    end

    # iyi: and the same for a Crystal source, when a boundary is being written.
    #
    # A bound shard's units number types its own `require`s brought in —
    # `Hash(String, HTTP::Cookie)` needs `require "http/cookie"` — and a
    # consumer whose prelude is Crystal's still does not have every file of it.
    # Kept with where it resolved, because that is what tells a shard's own
    # dependency from Crystal's library, and only the second may travel: the
    # first is another boundary's to carry.
    if filenames && !filename.starts_with?('.') &&
       @program.compiler.try(&.emit_bind) && relative_to.try(&.ends_with?(".cr"))
      @program.iyi_crystal_requires[filename] ||= filenames.first
    end

    if filenames
      nodes = Array(ASTNode).new(filenames.size)

      @program.run_requires(node, filenames) do |filename|
        nodes << require_file(node, filename)
      end

      expanded = Expressions.from(nodes)
    else
      expanded = Nop.new
    end

    node.expanded = expanded
    node.bind_to(expanded)
    false
  end

  # iyi: `import app/user` (R-1)
  #
  # Resolves a module path to a file and loads it at most once, so the import
  # graph is a DAG rather than textual inclusion.
  #
  # The loaded module IS namespaced: `Parser#apply_module_header` turns the
  # file's `module a/b` header into a `ModuleDef` for `A::B` before this ever
  # sees it, so `import a/b` brings in `A::B::Thing`, not a global `Thing`.
  #
  # The module's nodes do NOT land here. `import` leaves a `Nop` where it was
  # written and hands the loaded file to `Program#iyi_module_inits`, which
  # `top_level_semantic` splices ahead of the program's own code. Loading is
  # depth-first, and a module is appended only once the modules it imports
  # already are, so that list is in topological order: III.5 rule 1 — a module
  # initialises after every module it imports — holds by construction rather
  # than by the accident of an `import` preceding the body that needs it.
  #
  # That accident was observable. An `import` written below other top-level
  # code used to splice there, so the importing module ran part of its own
  # initialiser before the imported module ran any of its.
  # Whether the program already has what *path* names, declared by its
  # own source rather than loaded from a file. Any type: the scope beside
  # the import says so when it is a struct or a trait and not a module.
  private def iyi_declared_here?(path : String) : Bool
    type = @program.lookup_type?(Path.new(path.split('/').map(&.camelcase), global: true), allow_typeof: false)
    !type.nil? && !@program.iyi_module_paths.has_value?(path)
  end

  def visit(node : ImportDecl)
    if expanded = node.expanded
      expanded.accept self
      return false
    end

    if inside_exp?
      node.raise "can't import dynamically"
    end

    written = node.path.join('/')
    path = iyi_expand_short_name(node, written)
    node.path = path.split('/') unless path == written
    location = node.location
    relative_to = location.try &.original_read_from

    # iyi: a package import (SPEC.md III.7). The manifest's prefix table is
    # asked first — longest prefix first, so `/v2` is a different module —
    # and a hit resolves inside that requirement's checkout. A dotted path
    # that no requirement covers is refused as what it is, because "can't
    # find `github.com/user/lib.iyi`" would be technically true and useless.
    package = resolve_package(path)
    if package.nil? && path.includes?('.')
      # The repository is a prefix of the path, and which one only the
      # repositories know: `iyi mod tidy` asks them, longest first, down to
      # two segments, since a host alone is never a module. The line used
      # to drop the last segment, so the root module of a package,
      # `example.test/user/liba`, was told `require example.test/user`.
      segments = path.split('/')
      repositories = segments.size < 2 ? [path] : segments.size.downto(2).map { |count| segments[0, count].join('/') }.to_a
      inside = ""
      if repositories.size > 1
        above = repositories[1..].map { |prefix| "`#{prefix}`" }.join(" or ")
        inside = ", or the package the module is inside (#{above}) - `iyi mod tidy` finds which"
      end
      node.raise "no requirement covers '#{path}'. A dotted path is a " \
                 "package (SPEC.md III.7); the file that declares one is " \
                 "`iyi.mod`, at the root the entry's `module` header names or beside " \
                 "the entry, as `require #{repositories.first} v1.2.3`#{inside}"
    end

    # iyi: the artifact, if there is one (SPEC.md IV.1). This is R-1's contract
    # arriving: a module that has a `.iyimod` is compiled against it, and its
    # source is not opened — not read, not parsed, not analysed. The source
    # need not even be there.
    # Source first for the language server, artifact first for everything
    # else — see `Program#iyi_prefers_source`. Asked before
    # `iyi_artifact_path`, not after: that method *raises* on an artifact
    # that no longer describes its module, which is right for a build that
    # asked for artifacts and wrong for an editor holding the source it
    # would have compiled instead.
    artifact_path =
      if package
        nil
      elsif @program.iyi_prefers_source && resolve_import(path)
        nil
      else
        iyi_artifact_path(node, path)
      end

    filename = artifact_path || package.try(&.first) || resolve_import(path)
    # A module this very source declares - a single file that writes its
    # modules out, a spec's inline fixture - is reached without a file of
    # its own: a file reaches what it wrote (R-1), which is the rule the
    # names half of an import always kept. Nothing to load; the scope
    # beside the import does the rest.
    if filename.nil? && package.nil? && iyi_declared_here?(path)
      return false
    end
    unless filename
      # iyi: say where it looked. A module's path *is* its file's path (IV.6),
      # and somebody meeting that rule for the first time is owed the mapping
      # rather than left to infer it from a name in quotes. And the nearest
      # file that is there: `import calc/ad` beside `calc/add.iyi` is a typo,
      # and the sentence about the rule read as if the rule were the problem.
      hint = ""
      if iyi_std_module?("std/#{path}")
        # `import math`: the module is std's, and the siblings of a bare
        # name are the project root's files.
        hint = "\nDid you mean `std/#{path}`?"
      elsif similar = Levenshtein.find(path, import_siblings(path))
        hint = "\nDid you mean `#{similar}`?"
      end
      node.raise "can't find module '#{path}'. A module's path is its file's " \
                 "path, so this one is `#{path}.iyi`, resolved from the " \
                 "directory of the file being built and then from `IYI_PATH`#{hint}"
    end

    # iyi: `import json` under iyi's own prelude found Crystal's
    # `src/json.cr` on `IYI_PATH`, beside the prelude, and the build died
    # inside it - "undefined constant Deque" at src/json/from_json.cr:61,
    # then a hint to import `std/deque`, which mended nothing. That library
    # is written against the other prelude (the converse is refused below),
    # so it is refused at the line that reached it.
    if artifact_path.nil? && package.nil? && @program.iyi_prelude? && iyi_crystal_library_source?(path, filename)
      own = iyi_std_module?("std/#{path}") ? "; iyi's own is `import std/#{path}`" : ""
      node.raise "`#{path}` here is Crystal's library (#{filename}), which builds " \
                 "only under `--crystal`, against Crystal's prelude#{own}"
    end

    # iyi: iyi's own standard library, reached by a program built against
    # Crystal's. `src/std` is written in iyi and against iyi's prelude, so
    # a `--crystal` build importing it died on whichever internal name it
    # reached first — `undefined constant IyiFloatText`, pointed at a line
    # inside a file the author never opened, about a mixture nothing had
    # named. An artifact of the same module is already refused with the
    # sentence below (`check_artifact_matches`, `crystal_library`); this is
    # that rule for the source it was built from.
    if artifact_path.nil? && package.nil? && !@program.iyi_prelude? && iyi_std_source?(filename)
      node.raise "\"#{path}\" is iyi's standard library, and this program is " \
                 "built against Crystal's (`--crystal`). std is written in iyi " \
                 "against iyi's prelude, which defines types of the same names " \
                 "with different layouts, so a program cannot hold both — drop " \
                 "`--crystal`, or reach Crystal's library the way Crystal does"
    end

    # A package module registers under its canonical path — the requirement's
    # prefix plus the in-package path — so the file is one module however it
    # was reached, and two packages' `util`s are two modules.
    canonical =
      if package
        prefix, inner = package[1], package[2]
        # The bare prefix *is* the root module's name; only a sub-module
        # appends its in-package path.
        prefix.ends_with?("/#{inner}") ? prefix : "#{prefix}/#{inner}"
      else
        path
      end
    @program.record_require(canonical, relative_to)

    check_import_cycle(node, filename)

    # Only a module read from source: `iyi_module_paths` is the list
    # `--emit-iyimod` writes from, and a module that arrived as an artifact
    # already has one.
    #
    # The way back from a filename to a module path is still needed for both
    # kinds, because the DAG edges below are keyed on filenames — so an
    # artifact's goes in a hash of its own rather than in the emit list.
    if artifact_path
      @program.iyi_artifact_modules[artifact_path] ||= path
    else
      @program.iyi_module_paths[filename] ||= canonical
    end

    # One edge of the import DAG. Recorded even when the module is already
    # loaded: the second importer adds no initialiser, but it does constrain
    # where that initialiser may be moved to (rule 2).
    (@program.iyi_module_imports[@iyi_importing.last] ||= [] of String) << filename
    @program.iyi_imported_files << filename
    if node.exported
      (@program.iyi_exported_imports[@iyi_importing.last] ||= Set(String).new) << filename
    end

    # Load-once. A module imported by several others is compiled once, and so
    # is initialised once — the second importer adds no entry to the list.
    #
    # `iyi tool dependencies` reads its tree here, and that is the whole
    # reason this is one block rather than two. The printer is fed by
    # `Program#run_requires`, which is `require`'s path — so the tool that
    # says what a file depends on answered *nothing at all* for a file whose
    # dependencies are `import`s: exit 0, empty output, a program that looks
    # like it depends on nothing. The nesting is this walk's own, so the
    # enter/leave pair wraps the recursion rather than the resolution, and a
    # module reached twice is entered twice and printed once, which is what
    # "duplicate skipped" means in the other language's tree.
    printer = @program.compiler.try(&.dependency_printer)
    unseen = @program.requires.add?(File.expand_path(filename))
    printer.try(&.enter_file(filename, unseen))
    begin
      if unseen
        @program.iyi_module_inits <<
          if artifact_path
            import_artifact(node, artifact_path)
          elsif package
            # Inside the package, short imports resolve against its checkout
            # and nothing else: a dependency cannot quietly reach the
            # program's own modules, or the same name would mean two things
            # in two builds.
            @iyi_package_stack << {package[1], package[3]}
            begin
              import_file(node, filename)
            ensure
              @iyi_package_stack.pop
            end
          else
            import_file(node, filename)
          end
      end
    ensure
      printer.try(&.leave_file)
    end

    expanded = Nop.new
    node.expanded = expanded
    node.bind_to expanded
    false
  end

  # iyi: the manifest's answer for *path* — `{filename, prefix, inner,
  # checkout}` — or nil when no requirement covers it (SPEC.md III.7).
  #
  # Two kinds of hit. A path with a requirement's prefix resolves inside
  # that requirement's checkout, the prefix stripped: the in-package path
  # is the one IV.6's grammar and the type mapping apply to, and the
  # prefix never becomes a type name. And a *short* path written inside a
  # package resolves against that package's own checkout only — found or
  # refused, never passed along to the program's roots, because a
  # dependency reaching the consumer's modules by name collision is the
  # accident isolation exists to prevent. The one exception is iyi's own
  # standard library, which is nobody's module: a package's `import
  # std/file` answered "has no module 'std/file'", so a package could not
  # use the library it was written against. Answered nil here, it
  # resolves the way a program's does, on `IYI_PATH` alone
  # (`resolve_import`). Importing a package's bare prefix means its root
  # module, the file `iyi init` writes for it (`ModFile.root_module`).
  private def resolve_package(path : String) : {String, String, String, String}?
    if (current = @iyi_package_stack.last?) && !path.includes?('.')
      prefix, checkout = current
      candidate = File.join(checkout, "#{path}.iyi")
      return {candidate, prefix, path, checkout} if File.file?(candidate)
      return nil if iyi_std_module?(path)
      raise_at_import "package '#{prefix}' has no module '#{path}': " \
                      "`#{path}.iyi` is not in its checkout at #{checkout}"
    end

    @program.iyi_mod_table.each do |(prefix, checkout)|
      inner =
        if path == prefix
          # The package's own name, as `iyi init` writes its root module and
          # as its modules' namespace is named: the last segment, a `/vN`
          # suffix left off and `-` written `_`. The root module of
          # `example.com/lib/v2` is `lib.iyi`, as Go names it, and of
          # `github.com/x/iyi-web` `iyi_web.iyi`; it looked for
          # `iyi-web.iyi`, which no module can be named (#328). A last
          # segment that names no module is kept as it is, and refused below.
          # `iyi_using_segments`, `iyi doc` and `iyi mod context` ask the same.
          Mod::ModFile.root_module(prefix)
        elsif path.starts_with?("#{prefix}/")
          path[(prefix.size + 1)..]
        else
          next
        end
      candidate = File.join(checkout, "#{inner}.iyi")
      return {candidate, prefix, inner, checkout} if File.file?(candidate)
      raise_at_import "requirement '#{prefix}' has no module '#{inner}': " \
                      "`#{inner}.iyi` is not in its checkout at #{checkout}"
    end
    nil
  end

  @iyi_package_stack = [] of {String, String}

  private def iyi_inside_checkout?(filename : String, checkout : String) : Bool
    ::Path[File.expand_path(filename)].to_posix.to_s.starts_with?(::Path[File.expand_path(checkout)].to_posix.to_s + "/")
  end

  @iyi_package_short_names = {} of String => Array({String, String})

  # iyi: a short name at the front of an import's path (III.7):
  # `require github.com/sdogruyol/iyi-web v0.1.0 as web` makes `web/dsl`
  # the module `github.com/sdogruyol/iyi-web/dsl`. Rewritten before
  # anything resolves, so the module is one module under its path however
  # a file spelled it. Inside a package the names are the package's own,
  # from its manifest; everywhere else the program's.
  #
  # A short name that is also this project's own directory would make
  # `web/routes` mean two files, and which one won would be a rule nobody
  # could see from the line. It is refused where it is written.
  private def iyi_expand_short_name(node : ASTNode, written : String) : String
    table =
      if current = @iyi_package_stack.last?
        @iyi_package_short_names[current[1]] ||= Mod::Installer.short_names_in(current[1])
      else
        @program.iyi_mod_table
      end
    expanded = Mod::Installer.expand(written, table)
    return written if expanded == written
    if @iyi_package_stack.empty? && (local = resolve_import(written))
      name = written.partition('/')[0]
      node.raise "`#{written}` names two modules: `#{name}` is iyi.mod's short name for " \
                 "#{expanded.rchop("/#{written.partition('/')[2]}")}, and #{Iyi.relative_filename(local)} " \
                 "is this project's own. Rename the short name, or the directory"
    end
    expanded
  end

  private def raise_at_import(message : String) : NoReturn
    raise Error.new(message)
  end

  # Resolves `a/b` to a file.
  #
  # Module paths are ABSOLUTE, resolved from the project root — never relative
  # to the importing file. That is what makes `import app/greeter` mean the
  # same module no matter which file writes it; a relative reading would make
  # a path's meaning depend on its location, and two files could disagree
  # about what `app/greeter` is. Go takes the same position.
  #
  # The project root is the directory of the entry file until iyi has a
  # manifest to declare one. The roots, their order and the files tried in
  # each are `Program#iyi_import_candidates`'s, which `ParseAhead` guesses
  # with as well.
  private def resolve_import(path : String) : String?
    @program.iyi_import_candidates(path, inside_package: !@iyi_package_stack.empty?).find do |candidate|
      !@program.iyi_file_override(candidate).nil? || File.file?(candidate)
    end
  end

  # iyi: whether *filename* is a module of iyi's own standard library — a
  # file under a `std/` directory that sits beside the prelude those
  # modules are written against. Asked of the resolved path rather than of
  # the written one, because `std/json` is only iyi's when that is where
  # it came from: a project with its own `std/` directory on `IYI_PATH`
  # names its own modules and gets no sentence about preludes.
  private def iyi_std_source?(filename : String) : Bool
    posix = ::Path[filename].to_posix.to_s
    return false unless index = posix.rindex("/std/")
    File.file?(File.join(posix[0, index], "iyi", "prelude.iyi"))
  end

  # iyi: whether *filename*, which *path* resolved to, is a `.cr` file of
  # Crystal's library: one on an `IYI_PATH` entry that also holds iyi's
  # prelude, which is where the two libraries ship side by side.
  private def iyi_crystal_library_source?(path : String, filename : String) : Bool
    return false unless filename.ends_with?(".cr")
    @program.iyi_path.entries.any? do |entry|
      Iyi.native_path(File.join(entry, "#{path}.cr")) == filename &&
        File.file?(File.join(entry, "iyi", "prelude.iyi"))
    end
  end

  # iyi: whether *path* names a module of iyi's own standard library on
  # `IYI_PATH` - `iyi_std_source?` asked of where it would resolve.
  private def iyi_std_module?(path : String) : Bool
    @program.iyi_path.entries.any? do |entry|
      candidate = File.join(entry, "#{path}.iyi")
      File.file?(candidate) && iyi_std_source?(candidate)
    end
  end

  # The module paths that exist in the directory a missing import named,
  # under the same roots `resolve_import` tries: what `Did you mean` is
  # chosen from. `calc/ad` looks in every root's `calc/` and answers
  # `calc/add` for `calc/add.iyi`.
  private def import_siblings(path : String) : Array(String)
    roots = @program.iyi_import_roots

    dir = File.dirname(path)
    prefix = dir == "." ? "" : "#{dir}/"
    siblings = [] of String
    roots.each do |root|
      Dir.glob(Iyi.glob_root(root).join(dir, "*.iyi")) do |file|
        siblings << prefix + File.basename(file, ".iyi")
      end
    end
    siblings.uniq!
  end

  # iyi: refuses an import cycle (R-1, SPEC.md III.5 rule 1).
  #
  # A cycle used to compile. It was refused only where a module needed one of
  # the other's names at *declaration* time — the second module of the pair is
  # loaded from inside the first's `import`, before the first's own body has
  # been seen, so its declarations are not there yet. Everything that resolves
  # later got through: a cycle whose only crossing use is inside a `def` built
  # and ran, and so did one that closed through the entry module.
  #
  # That is the accident rule 1 no longer relies on, and it is the one IV.4's
  # coherence proof rests on. Reported as a cycle, so the author reads the
  # cause rather than an undefined constant somewhere along it.
  private def check_import_cycle(node : ImportDecl, filename : String) : Nil
    # The entry file is the root of the walk and never reaches `import_file`,
    # so seed it here — a cycle that closes through it is still a cycle.
    if @iyi_importing.empty?
      @iyi_importing << @program.filename.to_s
    end

    index = @iyi_importing.index(filename)
    return unless index

    chain = @iyi_importing[index..].map { |file| iyi_module_name(file) }
    chain << iyi_module_name(filename)

    node.raise <<-MSG
      import cycle

          #{chain.join(" -> ")}

      `import` forms a DAG (R-1). A cycle has no initialisation order — a \
      module initialises after every module it imports (SPEC.md III.5 rule 1), \
      and here each would have to go after the other — and it is what makes at \
      most one module able to define any given impl (SPEC.md IV.4). Move what \
      the modules in the cycle share into a module they both import.
      MSG
  end

  # The module path a file would be imported by, for diagnostics. Files outside
  # the project root have none, so they keep their name.
  private def iyi_module_name(filename : String) : String
    root = @program.iyi_import_root
    # The file's path from the root, spelled as a module path: posix by
    # grammar (R-1), while both sides of the question arrive in the
    # platform's own separators. `starts_with?("#{root}/")` therefore
    # answered no for every file of the project on Windows, and an import
    # cycle was reported as a list of absolute file names.
    if root && (relative = Iyi.path_under?(filename, root))
      strip_source_suffix(::Path[relative].to_posix.to_s)
    else
      filename
    end
  end

  # iyi: the `sub(/\.(iyi|cr)$/, "")` above, by hand — the compiler's own
  # code has no business invoking a regex engine for a suffix strip
  # (zero-dep). A regex `$` also matches just before one final newline, so
  # "x.cr\n" used to become "x\n", not "x"; kept that.
  private def strip_source_suffix(name : String) : String
    length = name.size - (name.ends_with?('\n') ? 1 : 0)
    suffix_size = 4 if length >= 4 && name[length - 4, 4] == ".iyi"
    suffix_size ||= 3 if length >= 3 && name[length - 3, 3] == ".cr"
    suffix_size ? name[0, length - suffix_size] + name[length..] : name
  end

  # iyi: an imported module is declared at the top level (R-1).
  #
  # Wherever the `import` is written. `apply_module_header` lifts the ones at
  # the head of a file out of the module they would otherwise be nested in, and
  # that covered every import until one was written lower down: `import
  # boot/registry` below `samples/init_order`'s own code declared
  # `Samples::InitOrder::Boot::Registry`, a module nobody else could name.
  #
  # It compiled, which is why it lasted. The importing file finds the nested
  # module under the same name it would have found the real one under, so the
  # only visible effect was on anyone looking from outside — and the first to
  # look was `--emit-iyimod`, which wrote `boot/registry.iyimod` with no
  # exports at all, because there was no `Boot::Registry` at the top level to
  # read them off. III.5 had already made a module's initialiser independent of
  # where its `import` is written; this is its namespace catching up.
  private def iyi_at_top_level(&)
    old_type = @current_type
    @current_type = @program
    begin
      yield
    ensure
      @current_type = old_type
    end
  end

  # iyi: where `import a/b` would find `a/b.iyimod` (SPEC.md IV.1).
  #
  # Nowhere at all unless `--use-iyimod` named a directory, so an ordinary
  # build is the one that was there before this existed.
  private def iyi_artifact_path(node : ImportDecl, path : String) : String?
    dir = @program.iyi_module_dir
    return unless dir

    candidate = Iyi.native_path(File.join(dir, "#{path}.iyimod"))
    return unless File.file?(candidate)

    reason = iyi_artifact_stale(path, dir)
    return candidate unless reason

    # The artifact is no longer the module. A build that also writes artifacts
    # is the incremental loop, and recompiling this module from its source —
    # and rewriting the artifact on the way out — is what it asked for.
    source = resolve_import(path)
    return nil if @program.iyi_rewrites_artifacts && source

    # iyi: the reason gets its own sentence. It used to be spliced into "is not
    # X any more", which reads as staleness — and a truncated file is not
    # stale, it is broken, and the two want different things done about them.
    #
    # And the remedy names the verb that wrote the file. `--emit-iyimod` has
    # nothing to do with a boundary: a reader told to rebuild with a switch
    # that does not write this artifact has been given a sentence it cannot
    # act on. Read defensively, because a damaged artifact is one of the
    # reasons to be here and its summary will not read twice.
    bound =
      begin
        IyiMod.read_summary(candidate).crystal_library
      rescue IyiMod::Error
        false
      end

    # iyi: both halves of the usual remedy compile the module from its source,
    # and with the source gone neither can. Told to pass --emit-iyimod, a
    # build that had passed it was being handed the sentence it had already
    # acted on.
    remedy =
      if bound
        "Rebuild the boundary with `iyi bind`."
      elsif source.nil?
        "\"#{path}\" has no source here to compile in its place, so " \
        "--emit-iyimod cannot rewrite it: put its source back, or rebuild " \
        "the artifact where its source is, with the artifacts it imports " \
        "beside it."
      else
        "Rebuild it with --emit-iyimod, or pass --emit-iyimod to this build " \
        "and let it rewrite what has moved."
      end

    node.raise <<-MESSAGE
      #{candidate} cannot be read as "#{path}".

      #{reason}

      An artifact is read only while it still describes its module, or a build
      would compile against a surface nobody has and link code nobody wrote
      (SPEC.md IV.3). #{remedy}
      MESSAGE
  end

  # iyi: why *module_path*'s artifact is no longer the module, or nil if it
  # still is (SPEC.md IV.3).
  #
  # Two questions, and the second is the one that makes this a graph. Does the
  # artifact still describe the source it was written from — which is what the
  # source hash answers, and which is unasked when there is no source, since
  # then the artifact is all there is. And is every module it was compiled
  # against still the module it was compiled against: an edge records what the
  # far end hashed to, so a dependency whose *interface* moved invalidates this
  # one even though its own file has not been touched.
  #
  # Memoised on the program, because one module's answer is part of the answer
  # for everything that imports it and the graph is walked from every entry.
  private def iyi_artifact_stale(module_path : String, dir : String) : String?
    staleness = @program.iyi_artifact_staleness
    return staleness[module_path] if staleness.has_key?(module_path)

    # Provisionally stale, so a cycle among the artifacts terminates. R-1
    # forbids one in the source; a directory of stale artifacts is not the
    # source and cannot be trusted to have kept the rule.
    staleness[module_path] = "its imports form a cycle"
    staleness[module_path] = iyi_compute_artifact_stale(module_path, dir)
  end

  private def iyi_compute_artifact_stale(module_path : String, dir : String) : String?
    candidate = Iyi.native_path(File.join(dir, "#{module_path}.iyimod"))
    return "there is no artifact for it" unless File.file?(candidate)

    summary =
      begin
        IyiMod.read_summary(candidate)
      rescue ex : IyiMod::Error
        return ex.message.to_s
      end

    # iyi: the file is not this module's artifact at all (SPEC.md IV.6). A
    # module's path is its file's path, so the name in the header and the path
    # the file was found at are the same fact written twice, and this reader
    # had never compared them. Copy `m1/b.iyimod` onto `m1/a.iyimod` and the
    # import took it: `m1/b`'s declarations were spliced in under `m1/b`, and
    # `m1/a`, asked for and found and read and checksummed, stayed undefined.
    # The first `using m1/a` (the keyword `import X::{...}` replaced) then
    # reported "can't find module 'm1/a'", which sends the reader off to
    # write `m1/a.iyi`: the one action that cannot help, because the file
    # was there and the compiler had already read it.
    #
    # Asked above the hashes, because identity does not need them. An artifact
    # from before the hashes cannot say whether it has gone stale, but it can
    # still say which module it is, and a wrong file is wrong whatever it
    # hashed to.
    unless summary.module_name == module_path
      return "#{candidate} declares module \"#{summary.module_name}\", " \
             "not \"#{module_path}\""
    end

    # A boundary's source is a checkout, not a file at the module path, so the
    # source hash below cannot answer for one: `resolve_import("kemal/router")`
    # finds nothing and the whole content question was skipped. The files
    # `iyi bind` read travel with what each hashed to, and every one still on
    # the machine is asked again. One that is gone is not asked: a boundary
    # travels without the checkout it was written from, and then the artifact
    # is all there is — which is the same reading the missing-source case gets
    # below.
    #
    # Above the hashes for the same reason the identity check is: these are
    # the boundary's own answer and do not need them.
    summary.inputs.each do |entry|
      recorded, _, file = entry.partition(' ')
      next if recorded.empty? || file.empty?
      next unless File.file?(file)
      unless IyiMod.digest(File.read(file)) == recorded
        return "#{Iyi.relative_filename(file)}, which `iyi bind` read to write it, has changed"
      end
    end

    # An artifact from before the hashes existed cannot answer, and IV.5's
    # equality on the header is checked where the artifact is read rather than
    # here: this is about whether the file still describes its module, not
    # about whether this compiler may adopt it at all.
    return nil if summary.hashes.source.empty?

    # `inputs.empty?` — the module-path questions below are not about a
    # boundary. Its `source_path` is the entry file the bind ran on rather
    # than a file at this module's path, and a `shard.cr` sitting beside that
    # entry is not "what `shard` resolves to now": asking anyway answered
    # "the name moved" about a name that had never pointed there, and refused
    # every boundary this compiler wrote. A boundary's answer is its inputs,
    # taken above.
    # Not returned at once: a module whose own source moved is compiled from
    # it, and whether its dependents' artifacts survive that depends on what
    # its edges still say (early cutoff, below).
    source_changed = nil
    if summary.inputs.empty? && (source = resolve_import(module_path))
      # iyi: a module path is a file path (SPEC.md R-1), so the same name can
      # come to mean a different file — delete a program's own `std/text.iyi`
      # and `import std/text` reaches the library's module of that path. The
      # artifact is then not stale, it is about a file nobody asked for, and
      # "src/std/text.iyi has changed since it was written" named a library
      # file the author has never edited. Said as what happened: the name
      # moved.
      written = summary.source_path
      unless written.empty?
        here = File.expand_path(source)
        there = File.expand_path(written)
        if here != there
          # Expanded, because the search path reaches a library through
          # `.build/../src` and a reader comparing two paths should not have
          # to normalise them by eye.
          return "\"#{module_path}\" is #{here} now, and this was written " \
                 "from #{there}"
        end
      end

      unless IyiMod.digest(File.read(source)) == summary.hashes.source
        source_changed = "#{source} has changed since it was written"
      end

      # The names it was written under. A module of the program's own
      # package lives under the package's name, which is iyi.mod's to say,
      # and a manifest that names another package - or one written beside
      # a module that had none - renames every type the artifact declares
      # without touching the file the hash above is of.
      expected = @program.iyi_root_package_name_for(module_path, source) || ""
      unless summary.package_name == expected
        was = summary.package_name.empty? ? "outside any package" : "under the package name `#{summary.package_name}`"
        now = expected.empty? ? "outside any package" : "under `#{expected}`"
        return source_changed || "it was written #{was}, and this build reads \"#{module_path}\" #{now}"
      end
    end

    # iyi: early cutoff (SPEC.md IV.3). An import compiled from its changed
    # source in this build does not make this artifact stale by itself: what
    # this module was compiled against is what the edge recorded, the
    # import's interface and the bodies it ships to be compiled elsewhere,
    # so a change that leaves both hashing the same left nothing here to
    # recompile. Its new hashes exist only once its front end has run, so
    # the artifact is read on that condition and the condition is checked
    # then (`Compiler#check_iyi_cutoff`); a build whose condition failed is
    # built again without the cutoff.
    #
    # Only an import stale for *its own source* and nothing else, and its
    # own conditions come along. An import stale because something *it*
    # imports moved may still hash the same while a type its signatures
    # name from that module changed layout: its hashes name the type, they
    # do not describe it.
    conditions = [] of IyiMod::ImportEdge
    summary.imports.each do |edge|
      if reason = iyi_artifact_stale(edge.module_name, dir)
        if !edge.interface.empty? && (inherited = @program.iyi_artifact_rebuilt[edge.module_name]?)
          conditions.concat inherited
          conditions << edge
          next
        end
        return source_changed || "\"#{edge.module_name}\", which it imports, has: #{reason}"
      end

      dependency = IyiMod.read_summary(Iyi.native_path(File.join(dir, "#{edge.module_name}.iyimod")))
      # An edge `tool bind` wrote records the name and nothing else: a
      # boundary is written before there is anything to compare, and the two
      # hashes it leaves empty are not a claim that the far end hashed to
      # nothing. Comparing "" against a real digest would call every boundary
      # stale the moment the one beside it grew hashes of its own, which is
      # exactly what happened when they did.
      next if edge.interface.empty? && edge.implementation.empty?

      unless dependency.hashes.interface == edge.interface
        return source_changed || "the surface of \"#{edge.module_name}\", which it imports, has changed"
      end
      unless dependency.hashes.implementation == edge.implementation
        return source_changed || "the bodies \"#{edge.module_name}\" ships for it to compile have changed"
      end
    end

    if source_changed
      @program.iyi_artifact_rebuilt[module_path] = conditions if @program.iyi_cuts_off?
      return source_changed
    end
    @program.iyi_artifact_conditions[module_path] = conditions unless conditions.empty?
    nil
  end

  # iyi: compiles an imported module from its `.iyimod` (SPEC.md IV.1).
  #
  # The artifact is read, rendered back to the declarations it was built from,
  # and those are parsed and analysed in place of the module's source. What
  # that removes is the module's *bodies* — the part of a dependency that is
  # not a consumer's business (IV.2) and the part there is most of.
  #
  # The module contributes **no initialiser**. Its top-level code is not a
  # declaration and is not in the file, so III.5's ordering has nothing of it
  # to order. That is the honest edge of what an artifact buys today: enough to
  # typecheck against, not enough to run, which is why a build that reads them
  # is a front-end-only build until `ObjectCode` exists (IV.1a).
  private def import_artifact(node : ImportDecl, artifact_path : String) : ASTNode
    artifact =
      begin
        IyiMod.read(artifact_path, want_object_code: @program.iyi_wants_object_code)
      rescue ex : IyiMod::Error
        node.raise ex.message.to_s
      rescue ex : Iyi::Error
        raise ex
      rescue ex
        # iyi: a `.iyimod` is the one input here that nobody typed, and the
        # reader assumed it was one it had written. Truncate one and it left an
        # `IO::EOFError` and a stack trace; flip a byte inside a name and a
        # regex complained about UTF-8. Neither names the file, and both read
        # as a compiler bug rather than as a damaged file.
        node.raise "#{artifact_path} is not a readable .iyimod: #{ex.message} " \
                   "(#{ex.class}). It is damaged, truncated, or was written by " \
                   "something that is not this compiler. Rebuild it with " \
                   "`--emit-iyimod`"
      end

    check_artifact_matches node, artifact, artifact_path

    # A module's own top-level code travels and is compiled here. What does not
    # is runnable code inside a *type* body — a class variable's initialiser,
    # which belongs to the type — and a build given a module with one would
    # link and run with that part silently missing. Refused here, where the
    # module and the reason are both nameable.
    if artifact.has_initialiser && @program.iyi_wants_object_code
      node.raise <<-MESSAGE
        "#{artifact.module_name}" has code inside a type body that has to run,
        and a .iyimod carries a module's own top level and no more (SPEC.md
        III.5, IV.1g).

        A program built against this artifact would link and run with that part
        never having happened. Build it from source, or pass --no-codegen to
        typecheck against the artifact.
        MESSAGE
    end

    # iyi: both worlds are compiled by the same compiler, so an artifact from
    # one links happily into the other — on the names that happen to agree.
    # `String` is a different type in each, and neither the linker nor anything
    # after it would say so. Said before the declarations are parsed, because a
    # module built under `--crystal` replays its requires there, and `require`
    # in a language that has none is the wrong error to report against a file
    # the author cannot open.
    if artifact.crystal_library != !@program.iyi_prelude?
      built = artifact.crystal_library ? "Crystal's standard library" : "iyi's prelude"
      here = @program.iyi_prelude? ? "iyi's prelude" : "Crystal's standard library"
      fix = artifact.crystal_library ? "build this program with `--crystal` too" \
                                        : "rebuild the module with `--crystal`"
      node.raise "\"#{artifact.module_name}\" was built against #{built} and " \
                 "this program is built against #{here}. The two define types " \
                 "of the same names with different layouts, so a program " \
                 "cannot hold one module of each — #{fix}"
    end

    # iyi: a boundary whose object-code step never finished (SPEC.md IV.1g).
    #
    # `crystal tool bind` writes the declarations and a second build fills them.
    # That build compiles a keep file naming every method a consumer might call,
    # and a shard can hold code its own compilation never types — so the build
    # dies and leaves an artifact with every declaration and no machine code.
    # Read as it stands it is a boundary that promises a hundred methods and
    # defines none, and the linker says so a hundred times without naming the
    # cause once.
    # Only where this build links. A front-end-only build has nothing to link
    # and nothing to miss — `spec/compiler/bind_spec.cr` reads declarations back
    # on purpose and never gets as far as a symbol.
    if !artifact.filled && @program.iyi_wants_object_code
      # iyi: by the verbs' names. It said `crystal tool bind`, the other
      # language's verb, and "the fill step", which no verb is.
      node.raise "\"#{artifact.module_name}\" was never filled: `iyi tool bind` " \
                 "wrote its declarations and the build that puts object code in " \
                 "it did not finish. Every method it declares would be an " \
                 "undefined symbol (SPEC.md IV.1g).\n\n" \
                 "Run `iyi bind` again (or, for a boundary bound by hand, its fill " \
                 "build) and read what it says — a shard can hold code its own " \
                 "compilation never types, and a boundary asks for all of it."
    end

    # iyi: an artifact from a build that generated no code (SPEC.md IV.1g),
    # where this build links. `build --no-codegen --emit-iyimod` writes the
    # declarations and nothing to link, and `iyi run --use-iyimod mods` on
    # one ended in 19 `LNK2019: unresolved external symbol` lines and
    # `LNK1120`, exit 1120, naming the artifact nowhere.
    if artifact.declarations_only && @program.iyi_wants_object_code
      node.raise "#{Iyi.relative_filename(artifact_path)} holds declarations only: the build " \
                 "that wrote it was given --no-codegen, so every method \"#{artifact.module_name}\" " \
                 "declares would be an undefined symbol at the link. Rebuild it without " \
                 "--no-codegen, or pass --no-codegen here to typecheck against it"
    end

    unless artifact.object_code.empty?
      @program.iyi_artifact_objects[artifact.module_name] = artifact.object_code
    end

    # What this module hashed to, for the artifacts this build writes: an edge
    # records the far end's hashes whichever way the far end arrived (IV.3).
    @program.iyi_artifact_hashes[artifact.module_name] = artifact.hashes

    # Read under early cutoff, its calls into a module compiled from source
    # here are machine code this build does not analyse, so they are made
    # once more where it does (`DefinitionTyping.append_cutoff_keeps`).
    if @program.iyi_artifact_conditions.has_key?(artifact.module_name)
      @program.iyi_cutoff_demands.concat artifact.demands
    end

    # And what its functions reach of module state, which the walk from a
    # spawn's block reads where their bodies are not here (SPEC.md
    # III.4.15, `ShareReach#remote_of`).
    @program.iyi_record_artifact_reaches(artifact_path, artifact)

    # And whether the module is marked `@[Unsafe]` (SPEC.md III.13): its
    # travelling bodies are typed again here, at its source's locations,
    # and what its mark allowed there it allows here.
    @program.iyi_mark_unsafe_artifact(artifact.source_path, artifact.unsafe)

    # With the places the travelling bodies and the initialiser were written,
    # so their nodes are located in the module's source and not in this
    # rendering of it (`IyiMod::SourcePosition`): a macro's
    # `@caller.first.filename`, an error and the debug info answer as they
    # do when the module is built from source. Every node keeps the artifact
    # as `Location#artifact`, which is what decisions about the file this
    # build read ask (`Location#read_from`).
    io = IO::Memory.new
    pragmas = {} of Int32 => Array(Lexer::LocPragma)
    travelled = IyiMod.declarations(artifact, io, pragmas, artifact_path)
    source = io.to_s
    parser = @program.new_parser(source)
    parser.filename = artifact_path
    parser.artifact = artifact_path
    parser.macro_expansion_pragmas = pragmas unless pragmas.empty?
    # In the language of the module they came from, which the artifact's
    # name does not say: `.iyimod` is no extension the lexer knows, so an
    # iyi module's declarations were read by the other language's rules,
    # and a `pub macro` whose body writes an `impl` - `std/json`'s
    # `serializable` - ended at that impl's `end`.
    iyi_declarations = Lexer.iyi_source?(artifact.source_path)
    parser.iyi = true if iyi_declarations
    # Declarations say for themselves whether the module extends itself, so
    # the header must not decide it here — a `--crystal` boundary reopens a
    # module of the other language, where a module is a mixin. See the parser's
    # module header and `Artifact#module_extends_self`.
    parser.iyi_module_extends_written = true
    # Under the package name it was written under, which its object code's
    # symbols already spell (`Artifact#package_name`): a module of a
    # package's own build is `IyiWeb::Codec` read back too.
    parser.iyi_package_name = @program.iyi_record_module_package(artifact.module_name, artifact.package_name.presence)
    # The path is where these declarations came from and not a file anyone can
    # read them out of, so the text goes where an error will look for it.
    Iyi.register_iyi_declarations artifact_path, source
    # And the lines its travelling code came from, for a source that is not
    # here to show them from.
    travelled.each { |filename, lines| Iyi.register_travelled_lines filename, lines }
    @iyi_importing << artifact_path
    # Where this module was written, for a `run` inside a macro that
    # travelled — see `Program#iyi_artifact_source_paths`.
    unless artifact.source_path.empty?
      @program.iyi_artifact_source_paths[artifact_path] = artifact.source_path
    end
    begin
      parsed_nodes = parser.parse
      parsed_nodes = @program.normalize(parsed_nodes, inside_exp: false)
      @program.iyi_artifact_symbols.concat artifact.symbols
      @program.iyi_artifact_libs.concat artifact.libs
      artifact.class_vars.each do |ref|
        # `||=` on the flag: two artifacts may name the same class variable of
        # the library, and the lazy reference is the one with a symbol behind
        # it.
        @program.iyi_artifact_class_vars[ref.name] =
          ref.lazy || @program.iyi_artifact_class_vars[ref.name]? || false
      end
      define_iyi_artifact_regexes artifact, artifact_path
      read_iyi_artifact_constants artifact, parsed_nodes, artifact_path
      parsed_nodes.accept IyiMod::DeclarationMarker.new

      # The shard's top-level `def`s, before the module that calls them.
      #
      # Their own text and their own parse, because the text above opens with
      # `module <name>` and never closes it: everything in it is inside the
      # module, and these are the declarations that are not. Accepted first so
      # that a body inside the module naming one finds it already defined —
      # `Kemal.run` reaches `setup_404`, which calls `error`.
      #
      # Nothing marks them as an artifact's: they arrive with their bodies for
      # the same reason the DSL could not travel before — `-> _` blocks have no
      # symbol per method — so the consumer compiles them like its own.
      # The `fun`s are in the same text, and the same reason puts them there:
      # a `fun` can only be declared at global scope. See
      # `IyiMod::Artifact#top_level_funs`.
      top_nodes = nil.as(ASTNode?)
      unless artifact.top_level.empty? && artifact.top_level_funs.empty?
        top_source = String.build { |io| IyiMod.top_level_declarations(artifact, io) }
        top_path = "#{artifact_path} (top level)"
        top_parser = @program.new_parser(top_source)
        top_parser.artifact = top_path
        top_parser.filename = top_path
        top_parser.iyi = true if iyi_declarations
        Iyi.register_iyi_declarations top_path, top_source
        top_nodes = nodes = @program.normalize(top_parser.parse, inside_exp: false)
        # The same mark the module's own declarations take, and for the same
        # two reasons: one that arrived without a body is a header, and a call
        # to it is typed from its return annotation rather than from the body
        # that is not there. Without it `def render_404 : String` read as a
        # definition whose body is empty — `must return String but it is
        # returning Nil`.
        nodes.accept IyiMod::DeclarationMarker.new
        iyi_at_top_level { nodes.accept self }
      end

      iyi_at_top_level { parsed_nodes.accept self }
    rescue ex : CodeError
      node.raise "while importing \"#{node.path.join('/')}\" from its .iyimod", ex
    rescue ex
      raise Error.new "while importing \"#{node.path.join('/')}\" from its .iyimod", ex
    ensure
      @iyi_importing.pop
    end

    # The declarations join the tree, exactly as a module read from source
    # does. Accepting them here is enough for name lookup and no more: an
    # instance variable's type is settled by `TypeDeclarationVisitor`, a
    # separate pass over the *tree*, so `@items : Array(T)` read from an
    # artifact and never spliced in was a declaration the compiler had parsed,
    # accepted, and could not see — "can't infer the type of instance variable
    # `@items`" on the line that assigns it.
    #
    # It is still not an initialiser. There is nothing here to run, which is
    # what makes this safe: III.5 orders what modules *do*, and a file of
    # declarations does nothing.
    mark_iyi_artifact_types artifact
    number_iyi_artifact_types node, artifact
    resolve_iyi_artifact_match_types node, artifact

    # The symbols its object code reads, which this program numbers and
    # defines like its own (`iyi_define_all_symbol_values`): one the unit
    # alone spells is one nothing else here would have met.
    unless artifact.object_code.empty?
      artifact.symbol_literals.each { |name| @program.symbols.add name }
    end

    # The top-level text joins the tree as well, and a `fun` is why it has to.
    # A `def` is emitted when something calls it, so accepting it above was
    # enough; a `fun` is emitted where it is *written*, and a node the codegen
    # pass never walks is machine code nobody produces. `gcry`'s own units
    # call `gcry_mark_worker_main` by its C name, and a consumer's link ended
    # on `undefined symbol` with the declaration in hand.
    if top = top_nodes
      FileNode.new(Expressions.new([top, parsed_nodes] of ASTNode), artifact_path)
    else
      FileNode.new(parsed_nodes, artifact_path)
    end
  end

  # iyi: creates the types the artifact's object code refers to a type id of,
  # so that this program numbers them (SPEC.md IV.1g).
  #
  # A type id is an external reference — the module's unit refers to
  # `Array(Item):type_id` and the linker resolves it from a definition in this
  # program's `_main`. This program defines one for every type it has, and
  # `Array(Item)` is not among them: it exists in the producing build because
  # of a body that stayed behind, and nothing in the declarations read here
  # would ever create it. Naming it is enough — the type has to be numbered,
  # not used, and creating it is what puts it in the numbering.
  #
  # Nothing to do for a build that generates no code: it links nothing, so it
  # numbers nothing.
  private def number_iyi_artifact_types(node : ImportDecl, artifact : IyiMod::Artifact) : Nil
    return if artifact.object_code.empty?

    # Recorded, not resolved: see `Program::IyiArtifactRef`. What a name means
    # is settled once every import is in, and until then a boundary that names
    # another's type is only early rather than wrong.
    artifact.type_ids.each do |name|
      @program.iyi_artifact_refs << Program::IyiArtifactRef.new(
        artifact.module_name, name, node, match: false)
    end
  end

  # iyi: resolves the types an artifact's object code asks `~match<T>` about,
  # so codegen can define those functions (SPEC.md IV.1g).
  #
  # `number_iyi_artifact_types`' walk, for a match rather than for an id. The
  # consumer builds the function with its own numbering, which is the whole
  # reason a name travels instead of a copy.
  #
  # A virtual type is written `Foo+` and a metaclass `Foo+.class`, neither of
  # which is a name the parser takes — they are how a type *prints*, not how
  # anybody writes one. Both are taken apart here and put back together from
  # the base, which is the only place that knows they were ever one string.
  private def resolve_iyi_artifact_match_types(node : ImportDecl,
                                               artifact : IyiMod::Artifact) : Nil
    return if artifact.object_code.empty?

    artifact.match_types.each do |name|
      @program.iyi_artifact_refs << Program::IyiArtifactRef.new(
        artifact.module_name, name, node, match: true)
    end
  end

  # iyi: reads the constants the artifact's object code reads, on its behalf
  # (SPEC.md IV.1g).
  #
  # A constant is typed and initialised where it is *read* — `visit(Path)` types
  # its value the first time, and `codegen_assign` initialises it only if
  # `const.used?`. On the far side of an artifact the only reader is machine
  # code this build did not compile, so `kemal/dsl`'s `APP` was declared,
  # assigned in the initialiser that travelled, and never given a type or a
  # symbol — every exported method in the unit called through a global nothing
  # defined.
  #
  # Marking it used is not enough and was tried first: without a read its value
  # has no type, and the next pass says it cannot infer one. So the compiler
  # reads it, by appending the paths to the declarations before they are
  # analysed. That costs one load in the consuming program and puts the
  # constant back on the ordinary path — initialisation stays lazy and stays in
  # III.5's order, because reading a constant is what initialises it.
  # The reads carry a location, and it is not decoration. A constant's read
  # becomes a call in whatever function the initialiser ends up in, LLVM
  # requires a `!dbg` on a call inside a function that has debug info, and a
  # synthesised node has no location to make one from. With iyi's own library
  # the constants involved were few enough that nothing hit it; under Crystal's,
  # `STDERR` and `String::CHAR_TO_DIGIT` and three more did, and what came out
  # was a module that would not verify.
  #
  # The artifact's own path, because that is where these reads come from: an
  # error or a backtrace pointing at it is pointing at the truth.
  private def read_iyi_artifact_constants(artifact : IyiMod::Artifact, nodes : ASTNode,
                                          artifact_path : String) : Nil
    return if artifact.object_code.empty? || artifact.constants.empty?
    return unless nodes.is_a?(Expressions)

    location = Location.new(artifact_path, 1, 1)
    artifact.constants.each do |name|
      # And remembered, because reading it here is not the whole of what the
      # artifact needs. A constant read before it is initialised is reached
      # through `~NAME:const_read`, a function in the main module that runs the
      # initialiser once; one initialised before anything read it is a plain
      # global. `initialize_const` chooses between them on `const.read?` at the
      # moment initialisation is emitted, and the two builds do not agree: the
      # producer's units read these, so it emitted the function; the consumer
      # initialises them from its own program in its own order and emitted the
      # global. The artifact's object code then asked for a function nobody
      # wrote — `undefined symbol: ~Iterator::Stop::INSTANCE:const_read`,
      # referenced from `Path`'s `PartIterator` unit, in a program whose own
      # source names no iterator.
      #
      # Codegen defines the missing spelling from these nodes, once their
      # `target_const` is resolved. Forcing the flag from here instead — a
      # `pointerof`, which is what `needs_init_flag?` already answers to — was
      # tried and is wrong twice over: it initialises nothing, so `kemal/dsl`'s
      # `APP` came back empty with its routes unregistered, and where the read
      # was kept beside it the changed order closed `STDERR` under
      # `bench/bind_chain.sh`.
      read = Path.new(name.split("::"), global: true).at(location)
      nodes.expressions << read
      @program.iyi_artifact_constant_reads << read
    end
  end

  # iyi: builds the synthesised regex constants the artifact's object code
  # reads, under the names it reads them by (SPEC.md IV.1g).
  #
  # Every other name in `Constants` resolves without help: Crystal's own belong
  # to the library this program compiles, and the module's own arrive in the
  # initialiser that travelled as source. A regex literal's constant is in
  # neither place. The compiler makes it, names it for the literal's own bytes,
  # and `$` keeps it out of any source channel — so the read appended below
  # found nothing and the build ended on `undefined constant ::$Regex:...`
  # with every declaration it needed already in hand.
  #
  # The value is the same call the expander builds for a literal met in source,
  # which is what makes the rest ordinary: this constant is typed when it is
  # read and initialised where it is read, like any other.
  #
  # **Before the declarations are analysed**, because the read that marks it
  # used is appended to them.
  #
  # Skipped when the program already has the name, which is not an edge case
  # but the common one: the name is a digest of the pattern, so a second
  # artifact naming the same literal — or this program's own source writing it
  # — means the same constant, and defining it twice would be two symbols where
  # the object code refers to one. Recorded in `iyi_regex_constants` for the
  # same reason from the other side: an artifact this build goes on to write
  # has to be able to say what it was made from.
  private def define_iyi_artifact_regexes(artifact : IyiMod::Artifact,
                                          artifact_path : String) : Nil
    return if artifact.regexes.empty?

    # The artifact's own path, for the reason the reads below carry one: a
    # constant's initialiser becomes a call in a function with debug info, and
    # LLVM wants a location for it.
    location = Location.new(artifact_path, 1, 1)

    artifact.regexes.each do |regex|
      next if @program.types[regex.name]?

      options = RegexOptions.new(regex.options.to_i32)
      value =
        if regex.name.starts_with?(Program::IYI_REGEX_CONST_PREFIX)
          # An iyi module's literal, rebuilt the way it was built, its flags
          # included: without them `/a/i` read from an artifact would match
          # only `a`.
          Program.iyi_regex_compile_call(StringLiteral.new(regex.pattern).at(location), options, location)
        else
          Call.new(
            Path.global("Regex").at(location), "new",
            StringLiteral.new(regex.pattern).at(location),
            Call.new(Path.global(["Regex", "Options"]).at(location), "new",
              NumberLiteral.new(options.value.to_s).at(location)).at(location)
          ).at(location)
        end

      @program.types[regex.name] = Const.new(@program, @program, regex.name, value)
      @program.iyi_regex_constants[regex.name] = {regex.pattern, options}
    end
  end

  # iyi: marks the types an artifact declares, so codegen declares their
  # methods rather than defining them (SPEC.md IV.1g).
  #
  # Marked whether or not the object code was read, because the mark answers a
  # front-end question too: a type carried without `pub` arrives with fields
  # and no `initialize` to assign them in, and the check that would call them
  # nilable has to know where the declaration came from. Guarding this on the
  # object code left that check firing on a `--no-codegen` build alone.
  #
  # Done here, from the artifact's own list of exported types, rather than by
  # threading a flag through the type-creation path: this is the one place that
  # knows both which module was read from a `.iyimod` and which names it
  # exported, and it is a walk over a handful of names rather than a check on
  # every type a build makes.
  private def mark_iyi_artifact_types(artifact : IyiMod::Artifact) : Nil
    return unless scope = @program.iyi_module_type(artifact.module_name)

    # A class root *is* the scope: the artifact declares one type, and it is
    # the one the module name resolves to. Looking its own name up inside
    # itself finds nothing, so the walk marked neither it nor anything under
    # it — and a type nothing marks is one every "no `initialize` here" check
    # fires on.
    if artifact.class_root
      scope.iyi_from_artifact = true
      root = artifact.exports.types.find { |declaration| declaration.name == scope.to_s }
      return mark_iyi_artifact_types scope, root.types if root
    end

    mark_iyi_artifact_types scope, artifact.exports.types
  end

  # Recursive, because a type's declarations are types. A nested one is as much
  # the artifact's as its container is — the object code carries the container's
  # unit, and what a `private record` inside it declares is in that unit too.
  private def mark_iyi_artifact_types(scope : Type, declarations : Array(IyiMod::TypeDecl)) : Nil
    declarations.each do |declaration|
      type = scope.types?.try &.[]?(declaration.name)
      next unless type

      type.iyi_from_artifact = true
      mark_iyi_artifact_types type, declaration.types
    end
  end

  # iyi: IV.5 — an artifact from another compiler, target or set of flags is
  # refused, never migrated.
  #
  # Refused rather than quietly ignored in favour of the source. A build that
  # asked to be compiled against artifacts and was silently given the source
  # instead is slower than it looks and proves nothing, which for the one
  # measurement this project exists for is the worst answer available.
  private def check_artifact_matches(node : ImportDecl, artifact : IyiMod::Artifact,
                                     artifact_path : String) : Nil
    expected = IyiMod.compiler_version
    unless artifact.compiler_version == expected
      node.raise "#{artifact_path} was written by iyi #{artifact.compiler_version}, this is #{expected}. Artifacts are read by the release that wrote them: same version, same target, same flags. A .iyimod is rejected and rebuilt, never migrated (SPEC.md IV.5) — rebuild it with --emit-iyimod"
    end

    target = @program.codegen_target.to_s
    unless artifact.target_triple == target
      node.raise "#{artifact_path} was built for #{artifact.target_triple}, this build targets #{target} — rebuild it with --emit-iyimod"
    end

    flags = @program.flags.to_a.sort!
    unless artifact.flags == flags
      node.raise "#{artifact_path} was built with flags #{artifact.flags.join(", ")}, this build has #{flags.join(", ")}. Macros branch on flags, so an artifact built under one set cannot be adopted by a build under another — rebuild it with --emit-iyimod"
    end
  end

  private def import_file(node : ImportDecl, filename : String)
    # iyi: the read and the lexer are inside the guard, not above it. A
    # module the process cannot open left `File::AccessDeniedError` to the
    # runtime, and a module of bytes that are not text left
    # `InvalidByteSequenceError` there: `iyi doc` on either printed
    # "Unhandled exception", a dozen frames of this compiler's own files,
    # and an invitation to file an issue against the other language. An
    # entry file has answered "file 'X' is not a valid iyi source file"
    # since the verbs gate was written (`Compiler#parse`); an imported one
    # answers it too, at the `import` line that asked for it.
    source =
      begin
        @program.iyi_file_override(filename) || File.read(filename)
      rescue ex : File::Error
        node.raise "cannot read #{filename}: #{ex.os_error.try(&.message) || ex.message}"
      end
    @iyi_importing << filename
    begin
      parser = @program.new_parser(source)
      parser.filename = filename
      parser.wants_doc = @program.wants_doc?
      # Only the package's own files: a std module a package imports is
      # loaded while the package is still on the stack, and is std's.
      # The program's own package names its modules the same way, so a
      # module of it is one name in its own build and in a consumer's.
      if current = @iyi_package_stack.last?
        if iyi_inside_checkout?(filename, current[1])
          parser.iyi_package_name = Mod::ModFile.package_name(current[0])
        end
      else
        module_path = node.path.join('/')
        parser.iyi_package_name = @program.iyi_record_module_package(module_path,
          @program.iyi_root_package_name_for(module_path, filename))
      end
      parsed_nodes = Prof.span("import: parse") { @program.parse_file(parser, filename, source) }
      parsed_nodes = Prof.span("import: normalize") { @program.normalize(parsed_nodes, inside_exp: false) }
      iyi_at_top_level { parsed_nodes.accept self }
    rescue ex : InvalidByteSequenceError
      # Wherever the byte is. `new_parser` decodes the first character and
      # the lexer the rest as it goes, and only the first was guarded: a
      # 0xFF on line 4 answered `Error: while importing "app/lib"` and
      # `Unexpected byte 0xff at position 39`, with no file or line, and as
      # text under `-f json` (`Command#json_report`). A module imported from
      # here answers at its own `import` line, so the byte is in this file.
      node.raise "file '#{Iyi.relative_filename(filename)}' is not a valid iyi source file: #{ex.message}"
    rescue ex : CodeError
      node.raise "while importing \"#{node.path.join('/')}\"", ex
    rescue ex
      raise Error.new "while importing \"#{node.path.join('/')}\"", ex
    ensure
      @iyi_importing.pop
    end

    # The module's own top-level code, so the artifact can carry it, and
    # separately whether any runnable code is somewhere this cannot reach —
    # which is what a consumer has to be refused over rather than given a
    # module that half sets itself up.
    source, positions = iyi_initialiser_source(parsed_nodes)
    unless source.empty?
      @program.iyi_module_initialiser_source[filename] = source
      @program.iyi_module_initialiser_positions[filename] = positions
    end
    @program.iyi_module_initialisers << filename if iyi_uncarried_initialiser?(parsed_nodes)
    FileNode.new(parsed_nodes, filename)
  end

  # iyi: whether a module's file has top-level code that has to *run* — a
  # module initialiser in III.5's sense, as opposed to declarations.
  #
  # Deliberately conservative: anything this does not recognise as a
  # declaration counts as an initialiser. Answering "no" wrongly gives a build
  # that links and silently omits the module's setup, which is the worst
  # outcome available here; answering "yes" wrongly gives a refusal that says
  # why. A `.iyimod` carries declarations only, so this is what a codegen build
  # reading one has to be told (SPEC.md IV.1g).
  # A type's body is walked rather than taken as a declaration, and that is
  # where the first version of this was wrong. `Parser#apply_module_header`
  # wraps a whole module file in a `ModuleDef` for `A::B`, so treating a
  # `ModuleDef` as a declaration made *every* module answer "no initialiser" —
  # the flag was written, and always false. A body is also where a class
  # variable's initialiser lives, which has to run for the same reason.
  private def iyi_initialiser?(node : ASTNode) : Bool
    case node
    when Expressions
      node.expressions.any? { |child| iyi_initialiser?(child) }
    when ModuleDef, ClassDef, TraitDef, ImplDef
      iyi_initialiser?(node.body)
    when LibDef
      iyi_lib_body_initialiser?(node.body)
    when EnumDef
      node.members.any? { |member| iyi_initialiser?(member) }
    when Arg
      # An enum's member, which is what an `Arg` in a body position is, and
      # nothing to run: the compiler numbers it where it is written, folds the
      # expression if the author wrote one, and stores the answer in the type
      # (`EnumType#add_constant`). Read as code, a `pub enum Level` made its
      # module unimportable — "level has code inside a type body that has to
      # run" — about integers that are part of the declaration a consumer
      # reads.
      false
    when VisibilityModifier
      # `pub struct List(T)` is a `VisibilityModifier` around the declaration,
      # not a declaration — which made every module with a `pub` type read as
      # having an initialiser, and refused three samples that were fine.
      iyi_initialiser?(node.exp)
    when Nop, ModuleHeader, ImportDecl, UsingDecl, Def, Macro, AnnotationDef,
         Alias, TypeDeclaration, AssocTypeDecl, Annotation, Include, Extend
      false
    else
      if expansion = iyi_expansion(node)
        iyi_initialiser?(expansion)
      else
        true
      end
    end
  end

  # iyi: a `lib` body, which is declarations and no code at all.
  #
  # A `fun` is a C prototype, a `type` names a pointer, a `struct` or `union`
  # is a layout, and a `$name` is an external symbol the loader binds. None of
  # the four runs, and none of them can be the thing III.5 is about — a piece
  # of a module's setup that an artifact would leave out.
  #
  # Read as code, they refused the module they were written in: `std/math`
  # binds `llvm.sqrt.f64` and `llvm.copysign.f64` and every consumer was told
  # it "has code inside a type body that has to run", about two intrinsics.
  #
  # A macro in a `lib` body expands to more of the body, and is judged by
  # the same rule: `std/math` binds `llvm.fma` inside `{% if flag?(:aarch64)
  # %}`, and read as code its `fun`s refused the module on arm64 only - the
  # expansion is empty everywhere else.
  #
  # A constant is deliberately not in the list. `SOL_SOCKET = 0xffff` inside a
  # `lib` is a value, nothing carries a lib's constants today, and the
  # conservative answer is the right one until something does.
  private def iyi_lib_body_initialiser?(node : ASTNode) : Bool
    case node
    when Expressions
      node.expressions.any? { |child| iyi_lib_body_initialiser?(child) }
    when FunDef, TypeDef, CStructOrUnionDef, ExternalVar, Nop
      false
    else
      if expansion = iyi_expansion(node)
        iyi_lib_body_initialiser?(expansion)
      else
        iyi_initialiser?(node)
      end
    end
  end

  # iyi: what a macro call turned into, or nil if this is not one.
  #
  # A macro call is not code until it is expanded, and what a module's macros
  # expand to is mostly declarations: `getter name : String` is a `def` and a
  # `record Route, method : String` is a struct. Reading the call itself made
  # every module that writes one read as having runnable code in a type body,
  # which refused the module — and `getter` is the shape of every real
  # library, so the conservative answer was wrong on the ordinary case rather
  # than on a corner of one.
  #
  # Asking is possible because the top-level pass has already run over these
  # nodes by the time this does: the expansion is on the node. A call with
  # none is what it looks like — `puts "hello"` in a type body is code that
  # has to run, and a module with one is still refused.
  private def iyi_expansion(node : ASTNode) : ASTNode?
    case node
    when Call
      node.expanded
    when ExpandableNode
      node.expanded
    end
  end

  # iyi: the module's initialiser as source text, for the artifact (IV.1g).
  #
  # The module's *own* top level, and the constants its types declare. The
  # first is this file's body — `Expressions` and the `ModuleDef` the header
  # desugars to, marked `iyi_unit`. The second is reached into deliberately:
  # a constant in a type body is neither an export nor part of the module's
  # own top level, so it was in the artifact nowhere at all, and a consumer
  # was refused over `Math::PI`. It travels qualified — `Math::PI = 3.14` —
  # which is how `Iyi::Bind.collect_constant_source` already carries a bound
  # Crystal namespace's constants, and it works for the reason that one
  # gives: a qualified assignment defines wherever the namespace exists, and
  # the declarations this text is written after are what make it exist.
  #
  # Runnable code that is *not* a constant stays where it is, uncarried and
  # refused: a class variable's initialiser belongs to the type, and
  # `iyi_uncarried_initialiser?` still sees it.
  #
  # In text order, because that is the order III.5 gives a module's own code.
  # With where each node of it was written (`IyiMod::SourcePosition`).
  private def iyi_initialiser_source(node : ASTNode) : {String, Array(IyiMod::SourcePosition)}
    statements = [] of ASTNode
    iyi_collect_initialiser node, statements
    IyiMod.located_source(statements)
  end

  # The annotations written above a constant travel above it, here as in a
  # type body (`iyi_collect_type_constants`): `@[SafeReach("why")]` and
  # `@[UnsafeReach("why")]` are claims the consumer's reach rule reads
  # (SPEC.md III.4.4).
  private def iyi_collect_initialiser(node : ASTNode, statements : Array(ASTNode)) : Nil
    case node
    when Expressions
      pending = [] of Annotation
      node.expressions.each do |child|
        if child.is_a?(Annotation)
          pending << child
          next
        end
        at = statements.size
        iyi_collect_initialiser child, statements
        statements.insert_all(at, pending) if statements.size > at && iyi_carried_constant?(child)
        pending.clear
      end
    when ModuleDef
      # The module the header desugars to *is* the file, and its body is the
      # module's own top level. A `module` written inside the file is a type
      # like any other, and what it holds is reached through its name.
      if node.iyi_unit?
        iyi_collect_initialiser node.body, statements
      else
        iyi_collect_type_constants node.body, statements, iyi_type_prefix(node, "")
      end
    when ClassDef
      iyi_collect_type_constants node.body, statements, iyi_type_prefix(node, "")
    when TraitDef, ImplDef, LibDef, EnumDef, Nop, ModuleHeader,
         ImportDecl, UsingDecl, Def, Macro, AnnotationDef, Alias,
         TypeDeclaration, AssocTypeDecl, Annotation, Include, Extend, Require
      # A declaration, or a body this does not reach into.
      #
      # A `lib`'s constants and an `enum`'s members are declarations that
      # already travel: both render as `NAME = value` inside the type from
      # `TypeDecl#members`, so reaching in here would declare them twice.
      #
      # `Require` is here for the same reason `ImportDecl` is: it is a
      # directive about which files this build reads, not code the module runs.
      # Carrying one made a module that requires a shard write its library's
      # whole require tree into its own initialiser — 52 lines for a module
      # with none — and a consumer then resolved those paths against the
      # artifact it read them from.
    when VisibilityModifier
      # Whole, not unwrapped. The modifier here is Crystal's `private` — `pub`
      # is a flag on the declaration rather than a wrapper, and it does not take
      # a constant at all (SPEC.md IV.2) — and a `private CONST = compute` is
      # still the module's own code to run. Dropping the modifier on the way
      # through would carry the value and change what it is.
      statements << node if iyi_initialiser?(node.exp)
    else
      # A macro call contributes what it expanded to rather than itself. The
      # call would carry its declarations across as well, and those already
      # travel in `Exports` — a consumer that re-expanded it would declare
      # them twice.
      if expansion = iyi_expansion(node)
        iyi_collect_initialiser expansion, statements
      else
        statements << node
      end
    end
  end

  # iyi: the constants a type body declares, under the name a consumer reaches
  # them by.
  #
  # Nested types are walked for the same reason the outer one is, and the
  # prefix grows with them: `Capsule::Frame::MAX`. A `private` here is dropped
  # rather than carried — a qualified assignment has nowhere to put one — and
  # `pub` rides on the path, which is where `Assign#exported=` puts it and
  # where `to_s` looks for it.
  #
  # A macro contributes what it expanded to, the way `iyi_collect_initialiser`
  # reads one at the top level. `std/file` writes its `AT_FDCWD` inside a `{%
  # if flag?(:linux) %}`, and the expansion is the only place that constant
  # exists — which is right for an artifact, whose target and flags a consumer
  # has to match anyway (IV.5).
  #
  # The annotations written above a constant travel with it, above the
  # qualified assignment: `@[UnsafeReach("why")] ONE = PerThread.new` is a
  # claim the consumer's reach rule reads (SPEC.md III.4.4), and the bare
  # assignment arrived unclaimed and was refused. An annotation above
  # anything else — a class variable, a `def` — is not carried here; those
  # travel with their declarations.
  private def iyi_collect_type_constants(node : ASTNode, statements : Array(ASTNode),
                                         prefix : String) : Nil
    case node
    when Expressions
      pending = [] of Annotation
      node.expressions.each do |child|
        if child.is_a?(Annotation)
          pending << child
          next
        end
        at = statements.size
        iyi_collect_type_constants child, statements, prefix
        statements.insert_all(at, pending) if statements.size > at && iyi_carried_constant?(child)
        pending.clear
      end
    when ClassDef, ModuleDef
      iyi_collect_type_constants node.body, statements, iyi_type_prefix(node, prefix)
    when VisibilityModifier
      iyi_collect_type_constants node.exp, statements, prefix
    when Assign
      target = node.target
      return unless target.is_a?(Path)
      path = Path.new(prefix.split("::") + target.names)
      path.exported = target.exported?
      path.at(target.location)
      statements << Assign.new(path, node.value).at(node.location)
    else
      if expansion = iyi_expansion(node)
        iyi_collect_type_constants expansion, statements, prefix
      end
    end
  end

  private def iyi_type_prefix(node : ClassDef | ModuleDef, prefix : String) : String
    name = node.name.to_s
    prefix.empty? ? name : "#{prefix}::#{name}"
  end

  # Whether *node* is a constant assignment, the statement whose annotations
  # the initialiser carries above it.
  private def iyi_carried_constant?(node : ASTNode) : Bool
    node = node.exp if node.is_a?(VisibilityModifier)
    node.is_a?(Assign) && node.target.is_a?(Path)
  end

  # iyi: a type body asked what a file's top level is asked, with the two
  # things a type body *does* carry left out of the answer.
  #
  # A constant is one: `iyi_collect_type_constants` puts it in the initialiser.
  # A class variable is the other, and it is a correction to this file's own
  # comment. Its initialiser was the case this rule was written for — it
  # belongs to the type rather than to the module's top level, so the
  # initialiser does not hold it — but `TypeDecl#class_vars` has carried the
  # value as written since the day a `@@seen` cost a consumer an undefined
  # symbol, and `render_class_var` writes it back as `@@count : Int32 = 7`.
  # So the consumer declares it, initialises it, and the refusal was over
  # something that already travels: measured on `@@names = ["a", "b"]` and on
  # `@@base : Int32 = seed + 1`, which calls a private def of the module whose
  # body is in the artifact's object code — both answer the same from source
  # and from the artifact.
  #
  # What is left is what the rule is for: a statement in a type body. `puts
  # "x"` there has no declaration to ride on and nothing carries it, so a
  # program built against the artifact would run without it.
  #
  # And a class's field default is the third thing that rides on one:
  # `TypeDecl#fields` carries `@id = 0` beside the field it initialises, from
  # `instance_vars_initializers`, and the consumer's `new` runs it. Counted as
  # a statement, `pub class A; @id = 0; end` made the artifact refuse every
  # consumer of the module, where the source build printed 0. A *module's*
  # field default stays a statement: it is handed to whatever includes the
  # module at the moment of the include, so a consumer's includer is never
  # given it, and *fields* is false there.
  private def iyi_type_body_initialiser?(node : ASTNode, fields = false) : Bool
    case node
    when Expressions
      node.expressions.any? { |child| iyi_type_body_initialiser?(child, fields) }
    when ClassDef
      iyi_type_body_initialiser?(node.body, true)
    when ModuleDef
      iyi_type_body_initialiser?(node.body)
    when VisibilityModifier
      iyi_type_body_initialiser?(node.exp, fields)
    when Assign
      # iyi: an instance variable's initialiser is the third. `@items = [] of
      # Item` runs in every `initialize`, not when the type body is read, and
      # it travels the way a typed `@items : Array(Item) = [] of Item` does:
      # in the type's own `initialize` for object code, and beside the field
      # (`TypeDecl#fields`) where the consumer compiles it. Read as a
      # statement it refused the module.
      target = node.target
      !(target.is_a?(Path) || target.is_a?(ClassVar) || (fields && target.is_a?(InstanceVar)))
    else
      if expansion = iyi_expansion(node)
        iyi_type_body_initialiser?(expansion, fields)
      else
        iyi_initialiser?(node)
      end
    end
  end

  # iyi: whether the module has runnable code `iyi_initialiser_source` leaves
  # behind — which is the thing a consumer has to be refused over.
  #
  # A class variable's initialiser is the case: it belongs to the type rather
  # than to the module's own top level, so it is not in the initialiser and a
  # build given one would run with it missing.
  private def iyi_uncarried_initialiser?(node : ASTNode) : Bool
    case node
    when Expressions
      node.expressions.any? { |child| iyi_uncarried_initialiser?(child) }
    when ModuleDef
      if node.iyi_unit?
        iyi_uncarried_initialiser?(node.body)
      else
        iyi_type_body_initialiser?(node.body)
      end
    when VisibilityModifier
      iyi_uncarried_initialiser?(node.exp)
    when ClassDef
      iyi_type_body_initialiser?(node)
    when TraitDef, ImplDef
      iyi_initialiser?(node.body)
    when LibDef
      iyi_lib_body_initialiser?(node.body)
    when EnumDef
      node.members.any? { |member| iyi_initialiser?(member) }
    else
      false
    end
  end

  private def require_file(node : Require, filename : String)
    # iyi: the prelude's entry, and so the directory every prelude file is in.
    # Only the injected require carries the mark, and it arrives before any
    # program file is read.
    if node.iyi_prelude? && @program.iyi_prelude_dir.nil?
      @program.iyi_prelude_dir = File.dirname(filename)
    end

    # These spans are additive: a require is parsed and normalized before any
    # nested require inside it is expanded, so they never nest. The visit is
    # deliberately not timed here — `accept` recurses into nested requires, so
    # a span around it would count inner files once per enclosing file. Take
    # it as the "Semantic (top level)" stage total minus these.
    source = Prof.span("require: read") { File.read(filename) }
    if Prof.enabled?
      Prof.count("require: files")
      Prof.count("require: lines", source.count('\n'))
    end
    parser = @program.new_parser(source)
    parser.filename = filename
    parser.wants_doc = @program.wants_doc?
    begin
      parsed_nodes = Prof.span("require: parse") { @program.parse_file(parser, filename, source) }
      parsed_nodes = Prof.span("require: normalize") { @program.normalize(parsed_nodes, inside_exp: inside_exp?) }
      # We must type the node immediately, in case a file requires another
      # *before* one of the files in `filenames`
      parsed_nodes.accept self
    rescue ex : CodeError
      node.raise "while requiring \"#{node.string}\"", ex
    rescue ex
      raise Error.new "while requiring \"#{node.string}\"", ex
    end

    FileNode.new(parsed_nodes, filename)
  end

  def visit(node : ClassDef)
    check_outside_exp node, "declare class"
    resolved_type = node.resolved_type?
    node.raise "can't declare class dynamically" unless resolved_type
    pushing_type(resolved_type) do
      node.hook_expansions.try &.each &.accept self
      node.body.accept self
    end
    node.set_type(@program.nil)
    false
  end

  def visit(node : ModuleDef)
    check_outside_exp node, "declare module"
    pushing_type(node.resolved_type) do
      node.body.accept self
    end
    node.set_type(@program.nil)
    false
  end

  # iyi: the top-level visitor already reopened the target and defined the
  # methods on it; this walks the body in the target's scope, the way
  # `ModuleDef` does.
  #
  # Without it the default walk visits `node.target` as an expression, and for
  # `impl Greet for Box(T) forall T` that means resolving `T` as a constant —
  # which it is not.
  def visit(node : ImplDef)
    check_outside_exp node, "declare impl"
    pushing_type(node.resolved_type) do
      node.body.accept self
    end
    node.set_type(@program.nil)
    false
  end

  # iyi: likewise, and for the same reason.
  def visit(node : TraitDef)
    check_outside_exp node, "declare trait"
    pushing_type(node.resolved_type) do
      node.body.accept self
    end
    node.set_type(@program.nil)
    false
  end

  # iyi: the trait and impl visitors above already read what this declares, so
  # by now it carries nothing left to do.
  def visit(node : AssocTypeDecl)
    node.set_type(@program.nil)
    false
  end

  def visit(node : AnnotationDef)
    check_outside_exp node, "declare annotation"
    node.set_type(@program.nil)
    false
  end

  def visit(node : EnumDef)
    check_outside_exp node, "declare enum"
    pushing_type(node.resolved_type) do
      node.members.each &.accept self
    end
    node.set_type(@program.nil)
    false
  end

  def visit(node : LibDef)
    check_outside_exp node, "declare lib"
    node.set_type(@program.nil)
    false
  end

  def visit(node : Include)
    check_outside_exp node, "include"
    node.hook_expansions.try &.each &.accept self
    node.set_type(@program.nil)
    false
  end

  # iyi: already resolved into an `include` by the top-level visitor.
  def visit(node : UsingDecl)
    check_outside_exp node, "import"
    node.set_type(@program.nil)
    false
  end

  def visit(node : Extend)
    check_outside_exp node, "extend"
    node.hook_expansions.try &.each &.accept self
    node.set_type(@program.nil)
    false
  end

  def visit(node : Alias)
    check_outside_exp node, "declare alias"
    node.set_type(@program.nil)
    false
  end

  def visit(node : Def)
    check_outside_exp node, "declare def"
    node.hook_expansions.try &.each &.accept self
    node.set_type(@program.nil)
    false
  end

  def visit(node : Macro)
    check_outside_exp node, "declare macro"
    node.set_type(@program.nil)
    false
  end

  def visit(node : Annotation)
    # iyi: a module's `@[Unsafe("why")]` belongs to its file, not to the
    # declaration after it (SPEC.md III.13).
    if node.iyi_file_mark?
      @program.iyi_mark_unsafe_file(node)
      return false
    end
    @program.iyi_check_unsafe_contract(node) if node.path.single?("Unsafe")
    annotations = @annotations ||= [] of Annotation
    annotations << node
    false
  end

  def visit(node : Call)
    !expand_macro(node, raise_on_missing_const: false)
  end

  def visit(node : MacroExpression)
    expand_inline_macro node
    false
  end

  def visit(node : MacroIf)
    expand_inline_macro node
    false
  end

  def visit(node : MacroFor)
    expand_inline_macro node
    false
  end

  def visit(node : MacroVerbatim)
    expansion = MacroIf.new(BoolLiteral.new(true), node)
    expand_inline_macro expansion

    node.expanded = expansion
    node.bind_to expansion

    false
  end

  def visit(node : ExternalVar | Path | Generic | ProcNotation | Union | Metaclass | Self | TypeOf)
    false
  end

  def visit(node : ASTNode)
    true
  end

  def visit_any(node)
    @exp_nest += 1 if nesting_exp?(node)

    true
  end

  def end_visit_any(node)
    @exp_nest -= 1 if nesting_exp?(node)

    if @annotations
      case node
      when Expressions
        # Nothing, will be taken care in individual expressions
      when Annotation
        # Nothing
      when Nop
        # Nothing (might happen as a result of an evaluated macro if)
      when Call
        # Don't clear annotations if these were generated by a macro
        unless node.expanded
          @annotations = nil
        end
      when MacroExpression, MacroIf, MacroFor
        # Don't clear annotations if these were generated by a macro
      else
        @annotations = nil
      end
    end
  end

  # Returns free variables
  def free_vars : Hash(String, TypeVar)?
    nil
  end

  def nesting_exp?(node)
    case node
    when Expressions, LibDef, CStructOrUnionDef, ClassDef, ModuleDef, FunDef, Def, Macro,
         Alias, Include, Extend, EnumDef, VisibilityModifier, MacroFor, MacroIf, MacroExpression,
         FileNode, TypeDeclaration, Require, AnnotationDef,
    # iyi declarations — like the above, these declare rather than compute,
    # so they must not count as being inside an expression.
         TraitDef, ImplDef, ModuleHeader, ImportDecl, UsingDecl, AssocTypeDecl
      false
    else
      true
    end
  end

  def lookup_type(node : ASTNode,
                  free_vars = nil,
                  find_root_generic_type_parameters = true)
    current_type.lookup_type(
      node,
      free_vars: free_vars,
      allow_typeof: false,
      find_root_generic_type_parameters: find_root_generic_type_parameters
    )
  end

  def check_outside_exp(node, op)
    node.raise "can't #{op} dynamically" if inside_exp?
  end

  def expand_macro(node, raise_on_missing_const = true, first_pass = false, accept = true)
    if expanded = node.expanded
      @exp_nest -= 1
      eval_macro(node) do
        expanded.accept self if accept
      end
      @exp_nest += 1
      return true
    end

    obj = node.obj
    case obj
    when Path
      base_type = @path_lookup || @scope || @current_type
      macro_scope = base_type.lookup_type_var?(obj, free_vars: free_vars, raise: raise_on_missing_const)
      return false unless macro_scope.is_a?(Type)

      macro_scope = macro_scope.remove_alias

      the_macro = macro_scope.metaclass.lookup_macro(node.name, node.args, node.named_args)
      if the_macro.is_a?(Macro) && the_macro.visibility.private?
        # iyi: the same answer an unexported `def` gets, because it is the same
        # rule. A module's macros travel so that a travelling body can call
        # one, and `pub` is what makes one the consumer's to call (R-2).
        # Worded for where the call is written: from inside it too, the
        # qualified name is refused and the bare one is not.
        owner = the_macro.owner
        if owner.is_a?(ModuleType) && owner.instance_type.as?(ModuleType).try(&.iyi_unit?)
          node.raise Iyi.iyi_not_exported(owner.instance_type, "'#{node.name}'", node.name, base_type)
        end

        node.raise "private macro '#{node.name}' called for #{obj}"
      end
    when Nil
      return false if node.super? || node.previous_def?
      the_macro = node.lookup_macro
    else
      return false
    end

    return false unless the_macro.is_a?(Macro)

    # If we find a macro outside a def/block and this is not the first pass it means that the
    # macro was defined before we first found this call, so it's an error
    # (we must analyze the macro expansion in all passes)
    if !@typed_def && !@block && !first_pass
      node.raise "macro '#{node.name}' must be defined before this point but is defined later"
    end

    expansion_scope = (macro_scope || @scope || current_type)

    args, named_args = expand_macro_arguments(node, expansion_scope)

    @exp_nest -= 1
    generated_nodes = expand_macro(the_macro, node, visibility: node.visibility, accept: accept) do
      old_args, old_named_args = node.args, node.named_args
      node.args, node.named_args = args, named_args
      expanded_macro, macro_expansion_pragmas = @program.expand_macro the_macro, node, expansion_scope, expansion_scope, @untyped_def
      node.args, node.named_args = old_args, old_named_args
      {expanded_macro, macro_expansion_pragmas}
    end
    @exp_nest += 1

    node.expanded = generated_nodes
    node.expanded_macro = the_macro
    node.bind_to generated_nodes

    true
  end

  def expand_macro(the_macro, node, mode = nil, *, visibility : Visibility, accept = true, &)
    expanded_macro, macro_expansion_pragmas =
      eval_macro(node) do
        yield
      end

    mode ||= if @in_c_struct_or_union
               Parser::ParseMode::LibStructOrUnion
             elsif @in_lib
               Parser::ParseMode::Lib
             else
               Parser::ParseMode::Normal
             end

    # We could do Set.new(@vars.keys) but that creates an intermediate array
    local_vars = Set(String).new(initial_capacity: @vars.size)
    @vars.each_key { |key| local_vars << key }

    generated_nodes = @program.parse_macro_source(expanded_macro, macro_expansion_pragmas, the_macro, node, local_vars,
      current_def: @typed_def,
      inside_type: !current_type.is_a?(Program),
      inside_exp: @exp_nest > 0,
      mode: mode,
      visibility: visibility,
    )

    node.doc ||= annotations_doc @annotations

    if node_doc = node.doc
      generated_nodes.accept PropagateDocVisitor.new(node_doc)
    end

    generated_nodes.accept self if accept
    generated_nodes
  end

  class PropagateDocVisitor < Visitor
    @doc : String

    def initialize(@doc)
    end

    def visit(node : ClassDef | ModuleDef | EnumDef | Def | FunDef | Macro | AnnotationDef | Alias | Assign | Call)
      node.doc ||= @doc
      false
    end

    def visit(node : ASTNode)
      true
    end
  end

  def expand_macro_arguments(call, expansion_scope)
    # If any argument is a MacroExpression, solve it first and
    # replace Path with Const/TypeNode if it denotes such thing
    args = call.args
    named_args = call.named_args

    if args.any?(MacroExpression) || named_args.try &.any? &.value.is_a?(MacroExpression)
      @exp_nest -= 1
      args = args.map do |arg|
        expand_macro_argument(arg, expansion_scope)
      end
      named_args = named_args.try &.map do |named_arg|
        value = expand_macro_argument(named_arg.value, expansion_scope)
        NamedArgument.new(named_arg.name, value)
      end
      @exp_nest += 1
    end

    {args, named_args}
  end

  def expand_macro_argument(node, expansion_scope)
    if node.is_a?(MacroExpression)
      node.accept self
      expanded = node.expanded.not_nil!
      if expanded.is_a?(Path)
        expanded_type = expansion_scope.lookup_path(expanded)
        case expanded_type
        when Const
          @program.layout_fold_constant_read(expanded_type, node)
          expanded = expanded_type.value
        when Type
          expanded = TypeNode.new(expanded_type)
        end
      end
      expanded
    else
      node
    end
  end

  def expand_inline_macro(node, mode = nil, accept = true)
    if expanded = node.expanded
      eval_macro(node) do
        expanded.accept self if accept
      end
      return expanded
    end

    the_macro = Macro.new("macro_#{node.object_id}", [] of Arg, node).at(node)

    skip_macro_exception = nil

    generated_nodes = expand_macro(the_macro, node, mode: mode, visibility: :public, accept: accept) do
      @program.expand_macro node, (@scope || current_type), @path_lookup, free_vars, @untyped_def
    rescue ex : SkipMacroException
      skip_macro_exception = ex
      {ex.expanded_before_skip, ex.macro_expansion_pragmas}
    end

    node.expanded = generated_nodes
    node.bind_to generated_nodes

    raise skip_macro_exception if skip_macro_exception

    generated_nodes
  end

  def eval_macro(node, &)
    yield
  rescue ex : TopLevelMacroRaiseException
    # If the node that caused a top level macro raise is a `Call`, it denotes it happened within the context of a macro.
    # In this case, we want the inner most exception to be the call of the macro itself so that it's the last frame in the trace.
    # This will make the actual `#raise` method call be the first frame.
    if node.is_a? Call
      ex.inner = Iyi::MacroRaiseException.for_node node, ex.message
    end

    # Otherwise, if the current node is _NOT_ a `Call`, it denotes a top level raise within a method.
    # In this case, we want the same behavior as if it were a `Call`, but do not want to set the inner exception here since that will be handled via `Call#bubbling_exception`.
    # So just re-raise the exception to keep the original location intact.
    raise ex
  rescue ex : MacroRaiseException
    # Raise another exception on this node, keeping the original as the inner exception.
    # This will retain the location of the node specific raise as the last frame, while also adding in this node into the trace.
    #
    # If the original exception does not have a location, it'll essentially be dropped and this node will take its place as the last frame.
    node.raise ex.message, ex, exception_type: Iyi::MacroRaiseException
  rescue ex : Iyi::CodeError
    node.raise "expanding macro", ex
  end

  def process_annotations(annotations, &)
    annotations.try &.each do |ann|
      annotation_type = lookup_annotation(ann)
      validate_annotation(annotation_type, ann)
      yield annotation_type, ann
    end
  end

  def lookup_annotation(ann)
    # TODO: Since there's `Int::Primitive`, and now we'll have
    # `::Primitive`, but there's no way to specify ::Primitive
    # just yet in annotations, we temporarily hardcode
    # that `Primitive` inside annotations means the top
    # level primitive.
    # We also have the same problem with File::Flags, which
    # is an enum marked with Flags annotation.
    if ann.path.single?("Primitive")
      type = @program.primitive_annotation
    elsif ann.path.single?("Flags")
      type = @program.flags_annotation
    else
      type = lookup_type(ann.path)
    end

    unless type.is_a?(AnnotationType)
      ann.raise "#{ann.path} is not an annotation, it's a #{type.type_desc}"
    end

    type
  end

  def validate_annotation(annotation_type, ann)
    case annotation_type
    when @program.must_use_annotation
      ann.raise "MustUse takes no arguments" unless ann.args.empty? && ann.named_args.nil?
    when @program.deprecated_annotation
      # Check whether a DeprecatedAnnotation can be built.
      # There is no need to store it, but enforcing
      # arguments makes sense here.
      DeprecatedAnnotation.from(ann)
    when @program.experimental_annotation
      # ditto DeprecatedAnnotation
      ExperimentalAnnotation.from(ann)
    when @program.effect_annotation
      Effects.validate_annotation(ann)
    end
  end

  private def annotations_doc(annotations)
    annotations.try(&.first?).try &.doc
  end

  # Whether a class variable is `@[ThreadLocal]`, and its
  # `@[SafeReach("...")]` or `@[UnsafeReach("...")]` (SPEC.md III.4.4), if
  # it has one, with whether it is the unsafe one; `iyi_mark_class_var_reach`
  # records it on the variable.
  def check_class_var_annotations : {Bool, {Annotation, Bool}?}
    thread_local = false
    reach = nil
    process_annotations(@annotations) do |annotation_type, ann|
      if annotation_type == @program.thread_local_annotation
        thread_local = true
      elsif annotation_type == @program.safe_reach_annotation
        reach = {ann, false}
      elsif annotation_type == @program.unsafe_reach_annotation
        reach = {ann, true}
      else
        ann.raise "class variables can only be annotated with ThreadLocal, SafeReach or UnsafeReach"
      end
    end
    {thread_local, reach}
  end

  def iyi_mark_class_var_reach(var : MetaTypeVar, reach : {Annotation, Bool}?) : Nil
    return unless reach
    ann, unsafe = reach
    iyi_mark_reach(var, "this class variable", ann, unsafe)
  end

  # The claim `@[SafeReach("why")]` or `@[UnsafeReach("why")]` makes for a
  # constant or a class variable: its reason quiets the reach warning
  # (`ShareReach`), and the program keeps the claim for `ReachProof`, which
  # proves a `SafeReach` once every def is typed and refuses an
  # `UnsafeReach` written where it is not allowed. One state takes one of
  # the two.
  def iyi_mark_reach(state : Const | MetaTypeVar, what : String, ann : Annotation, unsafe : Bool) : Nil
    reason = ShareReach.claim(ann, what)
    label = state.name
    if (earlier = @program.iyi_reach_claim?(state)) && earlier.unsafe? != unsafe
      ann.raise "`#{label}` is marked both @[SafeReach] and @[UnsafeReach]; it takes one: SafeReach when the compiler can prove it, UnsafeReach where it cannot and that is allowed (SPEC.md III.4.4)"
    end
    state.iyi_safe_reach = reason
    @program.iyi_claim_reach(ReachClaim.new(state, label, reason, ann, unsafe))
  end

  def check_allowed_in_lib(node, type = node.type.instance_type)
    if type.remove_typedef.is_a?(UInt64x2Type)
      node.raise "UInt64x2 has no C ABI and cannot be used in a fun or lib declaration."
    end

    unless type.allowed_in_lib?
      msg = String.build do |msg|
        msg << "only primitive types, pointers, structs, unions, enums and tuples are allowed in lib declarations, not #{type}"
        msg << " (did you mean LibC::Int?)" if type == @program.int
        msg << " (did you mean LibC::Float?)" if type == @program.float
      end
      node.raise msg
    end

    type
  end

  def check_declare_var_type(node, declared_type, variable_kind)
    type = declared_type.instance_type

    if type.is_a?(GenericClassType)
      node.raise "can't declare variable of generic non-instantiated type #{type}"
    end

    unless type.can_be_stored?
      node.raise "can't use #{type} as the type of #{variable_kind} yet, use a more specific type"
    end

    declared_type
  end

  def class_var_owner(node)
    scope = (@scope || current_type).class_var_owner

    if scope.is_a?(Program)
      node.raise "can't use class variables at the top level"
    end

    scope.as(ClassVarContainer)
  end

  def interpret_enum_value(node : ASTNode, target_type : IntegerType? = nil)
    scope = current_type
    @program.layout_fold_derive(node, scope, target_type) do
      MathInterpreter
        .new(scope, self, target_type)
        .interpret(node)
    end
  end

  def inside_exp?
    @exp_nest > 0
  end

  def pushing_type(type : ModuleType, &)
    old_type = @current_type
    @current_type = type
    read_annotations
    yield
    @current_type = old_type
  end

  # Returns the current annotations and clears them for subsequent readers.
  def read_annotations
    annotations = @annotations
    @annotations = nil
    annotations
  end
end
