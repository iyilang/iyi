require "../stale/reach"

# `iyi test --list [--reaching NAME]`: the tests a run would run, and of
# them those whose program reaches NAME. Each candidate is type-checked and
# what it reaches walked (stale/reach.cr): no code generation, and nothing
# runs. Code after a call that never returns still counts, so a test can be
# listed that would not run the definition; one that runs it is not left out.
class Iyi::Command
  private def list_tests(files : Array(String), name : String?, as_json : Bool, build_flags : Array(String), skipped : Int32) : Nil
    unless name
      print_test_list(files, nil, nil, as_json, skipped, [] of String)
      return
    end

    written = without_arguments(name)
    name = by_type(written)
    # `--affected` selected no test: there is nothing to read, so nothing
    # that could say whether NAME is a definition.
    if files.empty?
      print_test_list(files, name, nil, as_json, skipped, [] of String)
      return
    end

    candidates = files.select { |file| may_reach?(file, written) }
    # None can hold it: every test is read, so that a name that is nowhere
    # is told apart from one no test reaches.
    candidates = files if candidates.empty?

    defined = Set(String).new
    reaching = {} of String => Set(String)
    broken = [] of String
    candidates.each do |file|
      program, node = type_check_test(file, build_flags)
      root = closure_root_of(File.expand_path(file))
      collect_labels(program, program, root, defined, Set(Type).new)
      walk = Stale::ReachWalk.new(program)
      targets = Set({Def, Type}).new
      walk.targets = targets
      walk.reach(node)
      reached = Set(String).new
      targets.each do |(a_def, owner)|
        # The type it ran on, and the one that wrote it: a test that calls
        # an inherited or a trait's def runs that def.
        {a_def.owner? || owner, a_def.original_owner?}.each do |named|
          reach_label(a_def, named, root).try { |label| reached << label }
        end
      end
      reaching[file] = reached
    rescue ex : CodeError
      # Not proven either way: a test that does not type-check is listed.
      broken << file
      STDERR.puts "#{file} does not type-check, so it is listed: #{ex.message.to_s.lines.last?}"
    end

    wanted = {written, name}
    matches = defined.select { |label| wanted.any? { |asked| names?(label, asked) } }.sort!
    if matches.empty?
      # The type a def ran on can be one that did not write it: an
      # inherited or a trait's def, asked for as `Circle#describe`.
      ran = reaching.each_value.reduce(Set(String).new) { |all, labels| all.concat(labels) }
      matches = ran.select { |label| wanted.any? { |asked| names?(label, asked) } }.sort!
    end
    if matches.empty? && broken.empty?
      # Compared as written and with its namespace left off, so that
      # `Circle#aria` finds `Shapes::Geo::Circle#area`.
      short = defined.to_h { |label| {label.split("::").last, label} }
      best = Levenshtein.find(name, defined.to_a.sort!) || Levenshtein.find(name, short.keys.sort!).try { |key| short[key] }
      abort! "no definition is named '#{name}'#{best ? ". Did you mean '#{best}'?" : ""}", :USAGE_ERROR
    end
    if matches.size > 1
      abort! "'#{name}' names #{matches.size} definitions: #{matches.join(", ")}. Say which", :USAGE_ERROR
    end

    listed = files.select do |file|
      broken.includes?(file) || reaching[file]?.try { |reached| matches.any? { |label| reached.includes?(label) } }
    end
    print_test_list(listed, name, matches.first?, as_json, skipped, broken)
  end

  private def print_test_list(files : Array(String), name : String?, definition : String?, as_json : Bool, skipped : Int32, broken : Array(String)) : Nil
    unless as_json
      files.each { |file| puts file }
      return
    end
    JSON.build(STDOUT) do |json|
      json.object do
        json.field "reaching", definition || name if name
        json.field "tests" do
          json.array do
            files.each do |file|
              json.object do
                json.field "file", file
                json.field "type_checks", false if broken.includes?(file)
              end
            end
          end
        end
        json.field "skipped", skipped
      end
    end
    puts
  end

  private def type_check_test(file : String, build_flags : Array(String)) : {Program, ASTNode}
    expanded = File.expand_path(file)
    compiler = Compiler.new
    compiler.prelude = "iyi/prelude"
    compiler.no_codegen = true
    compiler.stdout = IO::Memory.new
    compiler.stderr = IO::Memory.new
    compiler.flags.concat(build_flags.compact_map { |flag| flag.lchop?("-D") })
    compiler.flags << "release" if build_flags.includes?("--release")
    code = File.read(expanded)
    root = Compiler.entry_root_of(expanded, code)
    compiler.iyi_project_root = root
    compiler.iyi_mod_table = Mod::Installer.table_for(root)
    if artifacts = Compiler.workspace_artifacts(root)
      compiler.use_iyimod = artifacts
      compiler.iyi_prefers_source = true
    end
    result = compiler.compile(Compiler::Source.new(expanded, code), File.tempname("iyi-test-list", nil))
    {result.program, result.node}
  end

  # Whether *file*'s program could define what *name* asks for, read from the
  # text of its import closure, so a test that cannot is not type-checked. A
  # module path names its file; a type is spelled where it is defined.
  private def may_reach?(file : String, name : String) : Bool
    closure = test_import_closure(file)
    return true unless closure
    # No regex: the compiler links no pcre2 (bench/dependency_floor.sh).
    if at = name.index('#') || name.index('.')
      owner = name[0, at]
    elsif split = name.rindex("::")
      owner = name[0, split]
    else
      return true
    end
    # A module is a type named by its path, `app/greeter` being
    # `App::Greeter`, which no importer has to spell. Every program compiles
    # the prelude's.
    path = folded(owner)
    return true if path.starts_with?("iyi/")
    module_file = "/#{path}.iyi"
    return true if closure.any? { |imported| folded(imported).ends_with?(module_file) }
    word = owner.split("::").last
    mentions?(closure, word) || prelude_mentions?(word)
  end

  # A module's path and its type's name spelled one way: `app/http_client`,
  # `App::HttpClient` and, on Windows, `app\http_client`.
  private def folded(text : String) : String
    text.gsub("::", "/").gsub('\\', '/').delete('_').downcase
  end

  # A type's name with its arguments left off, as a label has it.
  private def bare_type(type : String) : String
    return type unless type.includes?('(')
    depth = 0
    String.build do |bare|
      type.each_char do |char|
        depth += 1 if char == '('
        bare << char if depth == 0
        depth -= 1 if char == ')'
      end
    end
  end

  # *name* as a label spells it: `Box(Int32)#show` is `Box#show`.
  private def without_arguments(name : String) : String
    at = name.index('#') || name.index('.')
    at ? "#{bare_type(name[0, at])}#{name[at..]}" : name
  end

  private def mentions?(files : Set(String), word : String) : Bool
    files.any? { |path| File.file?(path) && word?(File.read(path), word) }
  end

  private def prelude_mentions?(word : String) : Bool
    IyiPath.default_paths.any? do |entry|
      Dir.glob(File.join(::Path[entry].to_posix.to_s, "iyi", "*.iyi")).any? { |path| word?(File.read(path), word) }
    end
  end

  private def word?(text : String, word : String) : Bool
    at = 0
    while found = text.index(word, at)
      before = found == 0 ? ' ' : text[found - 1]
      after = found + word.size >= text.size ? ' ' : text[found + word.size]
      return true unless identifier?(before) || identifier?(after)
      at = found + 1
    end
    false
  end

  private def identifier?(char : Char) : Bool
    char.ascii_alphanumeric? || char == '_'
  end

  # `Type#method` for an instance's, `Type.method` for the type's own,
  # `module/path::name` for a module's, a type's arguments left off.
  private def reach_label(a_def : Def, owner : Type?, root : String) : String?
    return unless owner
    owner = owner.devirtualize
    if owner.is_a?(Program) || owner.is_a?(FileModule)
      location = a_def.location
      path = location && location.original_filename
      return a_def.name unless path
      return "#{module_path(path, root)}::#{a_def.name}"
    end
    metaclass = owner.metaclass?
    owner = owner.instance_type if metaclass
    # A module of functions (`extend self`) is called on itself.
    metaclass ||= owner.module? && owner.metaclass.ancestors.includes?(owner)
    "#{bare_type(owner.to_s)}#{metaclass ? "." : "#"}#{a_def.name}"
  end

  private def module_path(path : String, root : String) : String
    relative = [root].concat(IyiPath.default_paths).compact_map do |base|
      prefix = File.expand_path(base) + File::SEPARATOR
      path.lchop?(prefix)
    end.first? || File.basename(path)
    relative.rchop(".iyi").gsub(File::SEPARATOR, '/')
  end

  private def collect_labels(program : Program, type : Type, root : String, into : Set(String), seen : Set(Type)) : Nil
    return unless seen.add?(type)
    {type, type.metaclass}.each do |scope|
      scope.defs.try &.each_value do |items|
        items.each do |item|
          reach_label(item.def, scope, root).try { |label| into << label }
        end
      end
    end
    type.types?.try &.each_value { |nested| collect_labels(program, nested, root, into, seen) }
  end

  # A module by the path a program imports is its module type:
  # `shapes/geo::perimeter` is `Shapes::Geo.perimeter`,
  # `shapes/geo::Circle#area` is `Shapes::Geo::Circle#area`, and
  # `greeter::fn` is `Greeter.fn`. A type's name starts with a capital.
  private def by_type(name : String) : String
    path, separator, after = name.partition("::")
    return name if separator.empty? || !path[0]?.try(&.lowercase?)
    scope = path.split('/').map(&.camelcase).join("::")
    after.includes?('#') || after.includes?('.') ? "#{scope}::#{after}" : "#{scope}.#{after}"
  end

  private def names?(label : String, name : String) : Bool
    return true if label == name
    if name.includes?('#') || name.includes?('.') || name.includes?("::")
      return label.ends_with?("::#{name}")
    end
    label.ends_with?("##{name}") || label.ends_with?(".#{name}") || label.ends_with?("::#{name}")
  end
end
