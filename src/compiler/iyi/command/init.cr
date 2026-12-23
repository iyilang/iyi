# iyi: `iyi init [MODULE [DIR]]` — a project, from nothing.
#
# `go mod init example.com/me/hello` writes `go.mod` and stops; this writes
# the manifest and the one file the name promises, and stops there too:
#
#     iyi init kemal          # iyi.mod (module kemal) and kemal.iyi
#     iyi run kemal.iyi
#
# Beside them goes the `.gitattributes` line that has GitHub read `.iyi`:
# without it a pushed project is unhighlighted and has no language.
#
# The file is the project's root module - `module kemal`, which is what a
# consumer's `import kemal` of the package reads - and it runs as it lands.
# It wrote four files before: an entry, a `greet.iyi` it imported and a
# test of it, a tutorial every project began by deleting.
#
# It was refused before this: `init` sat in the list of verbs that belong to
# Crystal, because Crystal's `init` writes a shard — `shard.yml`, `src/x.cr`,
# a `spec/` directory — which is the wrong shape for a language whose
# module is a file and whose test is a program. The refusal told the reader
# to run it "with the `crystal` binary in this checkout", and a person who
# installed the zip has neither.
#
# With no MODULE, the current directory's name is the module path, as `npm
# init -y` takes it (#156): `mkdir my-project && cd my-project && iyi init`
# is `module my-project` and `my_project.iyi`. The name is held to the same
# checks as a typed one and never rewritten to pass them. The last path
# segment must also name a root module; `MyProject` cannot. `.` stays
# refused: MODULE is a name, not a directory.
#
# Nothing is ever overwritten: a file that is already there is a refusal
# before anything is written, so `iyi init` twice is one project, not a
# damaged one.
class Iyi::Command
  private def iyi_init
    module_path = nil
    directory = nil
    while option = options.shift?
      case option
      when "--help", "-h"
        puts iyi_init_usage
        exit
      when .starts_with?('-')
        abort! "init: unknown flag #{option}", :USAGE_ERROR
      else
        if module_path.nil?
          module_path = option
        elsif directory.nil?
          directory = option
        else
          abort! "unexpected '#{option}' after the module path and the directory", :USAGE_ERROR
        end
      end
    end

    if module_path == "."
      abort! "init: '.' is a directory, not a module path. `#{Command.program_name} init` with no arguments " \
             "names the project after the directory it runs in, and `#{Command.program_name} init MODULE DIR` " \
             "writes into DIR", :USAGE_ERROR
    end

    # No module path: the directory's name, checked below like a typed one.
    inferred = module_path.nil?
    module_path ||= ::Path[Dir.current].basename

    # The manifest's own grammar decides what a module path is (III.7), and
    # its sentences say why one is not — the same ones a hand-written
    # `iyi.mod` would draw on the first build. Asked of the path alone: it
    # was asked of a whole manifest, `module <path>`, and a path holding a
    # newline was two directives - `x<LF>require a.b/c v1.0.0<LF>#/hello`
    # wrote `module x` and a `require` nobody asked for, beside `hello.iyi`.
    begin
      Mod::ModFile.check_module_path(module_path)
    rescue ex : Mod::ModError
      if inferred
        abort! "init: no module path given, and this directory's name, '#{module_path}', is not one: a module " \
               "path has letter and digit segments joined by `/`, with `.`, `-` and `_` allowed inside a segment. Name it: " \
               "`#{Command.program_name} init example.com/me/hello`, or a bare name like `hello` for a project " \
               "nobody else will import", :USAGE_ERROR
      end
      abort! "init: #{ex.message}", :USAGE_ERROR
    end

    directory ||= Dir.current
    if File.file?(directory)
      abort! "#{directory} is a file, not a directory to write the project into", :USAGE_ERROR
    end

    # The root module's name is the path's last segment, as a package's is
    # (`split_major`: `/v2` is a version, not a name). A repository name
    # with `-` is a module name with `_`, the grammar allowing no dash.
    name = Mod::ModFile.package_name(module_path)
    unless name
      last = Mod::ModFile.split_major(module_path)[0].rpartition('/')[2]
      abort! "init: '#{last}', the last segment of #{module_path}, cannot name a module: a module name is " \
             "lower-case letters and digits with single `_` between them. Name the project so its last segment is one", :USAGE_ERROR
    end
    # The root module is a top-level type, its name's camelcase (`module
    # hello` is `Hello`), and so is every type of the prelude: `iyi init
    # class` wrote `module class`, whose first run was `Class is not a
    # module, it's a metaclass`, and `string`, `set`, `file`, `int` and
    # twenty more wrote a project that did not build either. The prelude is
    # asked rather than listed, so the answer is whatever it declares.
    camel = name.camelcase
    if prelude_type = doc_prelude_program.types[camel]?
      abort! "init: #{module_path} names its root module `#{name}`, which is the type #{camel}, and #{camel} is " \
             "already the prelude's #{prelude_type.type_desc.lchop("generic ")}. Name the project so its last segment " \
             "is a name the prelude does not take", :USAGE_ERROR
    end
    files = iyi_init_files(module_path, name)
    taken = files.keys.select { |name| File.exists?(File.join(directory, name)) }
    unless taken.empty?
      abort! "#{Iyi.relative_filename(directory)} already has #{taken.map { |name| "`#{name}`" }.join(", ")}; " \
             "init writes a new project and never over an old one", :USAGE_ERROR
    end

    # Said before anything is written: the name was a guess, and a project
    # others will import wants its whole path, which no directory spells.
    if inferred
      puts "no module path given; using #{module_path}, this directory's name. Pass a path like " \
           "example.com/you/#{module_path} instead if other projects will import this one"
    end

    Dir.mkdir_p(directory)
    files.each do |name, text|
      File.write(File.join(directory, name), "#{text}\n")
      puts "wrote #{Iyi.relative_filename(File.join(directory, name))}"
    end
    iyi_init_gitattributes(directory)

    # Two lines, not one joined with `&&`: Windows PowerShell 5.1 refuses
    # `&&` ("not a valid statement separator"), and no one separator means
    # the same in cmd, PowerShell and a POSIX shell. None when it is this
    # directory, however it was spelled.
    puts
    unless Iyi.same_file?(directory, Dir.current)
      puts "cd #{iyi_init_shell_word(Iyi.relative_filename(directory))}"
    end
    puts "#{Command.program_name} run #{name}.iyi    # builds and runs it"
  end

  # *path* as one word to `cd`: as it is when every character means itself
  # to every shell, else in double quotes, which cmd, PowerShell and a
  # POSIX shell all read alike - unless it holds what double quotes still
  # expand in PowerShell and a POSIX shell (`$`, a backquote, `!`), where
  # single quotes are the ones that hold it. It was quoted only for a
  # space, and `cd ./x;y` ran `cd ./x` and then `y`; `cd ./d$x` went to
  # `./d`; `cd ./a&b` ran `b` in cmd.
  private def iyi_init_shell_word(path : String) : String
    return path if path.each_char.all? { |c| c.alphanumeric? || c.in?('.', '_', '/', '\\', ':', '-') }
    return %("#{path}") unless path.each_char.any?(&.in?('$', '`', '!', '"'))
    # A quote inside single quotes: PowerShell doubles it, a POSIX shell
    # closes, escapes and reopens.
    {% if flag?(:win32) %}
      "'#{path.gsub('\'', "''")}'"
    {% else %}
      "'#{path.gsub('\'', %q('\''))}'"
    {% end %}
  end

  # GitHub has no iyi language, so `.iyi` is highlighted with Crystal's
  # grammar, which it shares, and kept out of the language stats so a
  # project is not listed as Crystal. A `.gitattributes` is often there
  # before the project is (a repository's `text=auto`), so it is added to
  # rather than refused, and one that already says something about `*.iyi`'s
  # language is left alone.
  private def iyi_init_gitattributes(directory : String) : Nil
    path = File.join(directory, ".gitattributes")
    old = File.file?(path) ? File.read(path) : ""
    return if old.each_line.any? { |line| line.starts_with?("*.iyi ") && line.includes?("linguist-language") }

    separator = old.empty? || old.ends_with?('\n') ? "" : "\n"
    File.write(path, "#{old}#{separator}*.iyi linguist-language=Crystal linguist-detectable=false\n")
    puts "#{old.empty? ? "wrote" : "added *.iyi to"} #{Iyi.relative_filename(path)}"
  end

  # The project's two files, in the order they are written.
  private def iyi_init_files(module_path : String, name : String) : Hash(String, String)
    {
      "iyi.mod" => <<-MOD,
        # `iyi get example.com/someone/lib` adds a dependency here.
        module #{module_path}
        MOD
      "#{name}.iyi" => <<-IYI,
        module #{name}

        puts "hello from #{name}"
        IYI
    }
  end

  private def iyi_init_usage
    <<-USAGE
    Usage: #{Command.program_name} init MODULE [DIR]
           #{Command.program_name} init

    Write a new project: `iyi.mod` naming MODULE, and NAME.iyi, its root
    module, where NAME is MODULE's last segment (`-` written `_`) - `iyi
    init kemal` writes iyi.mod and kemal.iyi. DIR is where, and the current
    directory when it is left out. Nothing that is already there is
    overwritten. `*.iyi linguist-language=Crystal linguist-detectable=false`
    goes into `.gitattributes`, so GitHub highlights the source without
    listing it as Crystal; it is added to a `.gitattributes` that is
    already there.

    MODULE is the path other projects would import this one by — a URL's
    path half, `example.com/me/hello` — or a bare name like `hello` for a
    project nobody else will import. With no MODULE, the current
    directory's name is MODULE: `iyi init` in `my-project` writes `module
    my-project` and my_project.iyi, and a name that is not a module path,
    like `MyProject`, is refused rather than rewritten.
    USAGE
  end
end
