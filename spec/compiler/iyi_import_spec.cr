require "../spec_helper"
require "./spec_helper"

# iyi: `import`, which resolves against files on disk — SPEC.md R-1.
#
# `spec/compiler/semantic/iyi_spec.cr` covers everything that needs only a
# module to exist and declares it inline. What is left is what only real files
# can show: where an imported module is declared, and what happens when the
# module a build imports arrives as a `.iyimod` instead of as source.
private def with_iyi_modules(files : Hash(String, String), &)
  with_tempdir("iyi_import") do
    files.each do |path, source|
      directory = File.dirname(path)
      Dir.mkdir_p(directory) unless directory == "."
      File.write path, source
    end
    yield Dir.current
  end
end

private def semantic_iyi(entry : String, iyi_module_dir : String? = nil,
                         prelude_dir : String? = nil, parse_ahead_threads = 0)
  program = Iyi::Program.new
  program.color = false
  program.filename = File.expand_path(entry)
  program.iyi_module_dir = iyi_module_dir
  # A real prelude is not loaded here, so a spec about what the prelude owns
  # says where its files are — the one fact `require`ing it would have left
  # behind (`SemanticVisitor#require_file`).
  program.iyi_prelude_dir = prelude_dir
  program.parse_ahead_threads = parse_ahead_threads

  parser = program.new_parser(File.read(entry))
  parser.filename = program.filename
  node = program.normalize(parser.parse)
  program.semantic node

  program
end

# The same, for a program built `--crystal`: the prelude is the other
# language's, so a type a `.iyi` file reopens is one the library owns.
private def semantic_iyi_crystal(entry : String)
  program = Iyi::Program.new
  program.color = false
  program.iyi_prelude = false
  program.filename = File.expand_path(entry)

  parser = program.new_parser(File.read(entry))
  parser.filename = program.filename
  node = program.normalize(parser.parse)
  program.semantic node

  program
end

private def artifact_signature(name : String, parameters = [] of String, return_type = "")
  Iyi::IyiMod::Signature.new(name, "", parameters, "", return_type,
    [] of String, false)
end

private def exports(functions = [] of Iyi::IyiMod::Signature,
                    types = [] of Iyi::IyiMod::TypeDecl,
                    impls = [] of Iyi::IyiMod::ImplRecord)
  Iyi::IyiMod::Exports.new(functions, types, impls)
end

# Written by hand rather than by a compile, so that what a consumer is being
# fed is on the page: these specs are about what reading one does.
private def write_iyimod(dir : String, module_name : String,
                         exports = exports,
                         imports = [] of String,
                         compiler_version = Iyi::IyiMod.compiler_version)
  reference = Iyi::Program.new
  artifact = Iyi::IyiMod::Artifact.new(
    module_name: module_name,
    source_path: "#{module_name}.iyi",
    compiler_version: compiler_version,
    target_triple: reference.codegen_target.to_s,
    flags: reference.flags.to_a.sort!,
    imports: imports.map { |name| Iyi::IyiMod::ImportEdge.new(name) },
    exports: exports,
  )
  Iyi::IyiMod.write artifact, File.join(dir, "#{module_name}.iyimod")
end

describe "Semantic: iyi import" do
  # iyi: what the compiler says the first time somebody meets these rules.
  # Each of these used to answer with a fact about the compiler's internals —
  # an undefined constant nobody wrote, a name it could not find — rather than
  # with the rule that was broken and what to write instead.
  # iyi: R-1 says a module is loaded at most once. Two paths to the same module
  # is the ordinary shape of a graph, and a module initialised twice would run
  # its top level twice — which III.5's ordering is written to prevent.
  it "loads a module once however many paths reach it" do
    with_iyi_modules({
      "main.iyi"      => "module main\n\nimport app/left::*\nimport app/right\n\npair\n",
      "app/left.iyi"  => "module app/left\n\nimport app/base::*\n\npub def pair : Int32\n  value\nend\n",
      "app/right.iyi" => "module app/right\n\nimport app/base\n",
      "app/base.iyi"  => "module app/base\n\npub def value : Int32\n  41\nend\n",
    }) do
      program = semantic_iyi("main.iyi")

      # Keyed by filename, one entry per module, whichever path reached it.
      program.iyi_module_paths.values.sort.should eq ["app/base", "app/left", "app/right"]
      program.iyi_module_paths.values.count("app/base").should eq 1

      # Both importers still record the edge, because the second one adds no
      # initialiser and does constrain where the first one's may be moved to.
      importers = program.iyi_module_imports.select { |_, edges| edges.any?(&.ends_with?(File.join("app", "base.iyi"))) }
      importers.size.should eq 2
    end
  end

  describe "the message a rule gives the first time it is met" do
    # One keyword for a module and its names: `import app/dep::{value}`
    # loads the module and brings the name into scope, and the edge is
    # this file's, so the import wall still holds.
    it "loads a module and brings in the names its import lists" do
      with_iyi_modules({
        "main.iyi"    => "module app/main\n\nimport app/dep::{value}\n\nvalue\n",
        "app/dep.iyi" => "module app/dep\n\npub def value : Int32\n  2\nend\n\npub def other : Int32\n  3\nend\n",
      }) do
        program = semantic_iyi("main.iyi")
        program.iyi_module_paths.values.should eq ["app/dep"]
        importers = program.iyi_module_imports.select { |_, edges| edges.any?(&.ends_with?(File.join("app", "dep.iyi"))) }
        importers.keys.map { |file| File.basename(file) }.should eq ["main.iyi"]
      end
    end

    it "keeps a name the list left out qualified" do
      with_iyi_modules({
        "main.iyi"    => "module app/main\n\nimport app/dep::{value}\n\nother\n",
        "app/dep.iyi" => "module app/dep\n\npub def value : Int32\n  2\nend\n\npub def other : Int32\n  3\nend\n",
      }) do
        expect_raises(Iyi::TypeException, /undefined local variable or method 'other'/) do
          semantic_iyi("main.iyi")
        end
      end
    end

    it "brings in every exported name with `::*`" do
      with_iyi_modules({
        "main.iyi"    => "module app/main\n\nimport app/dep::*\n\nvalue\nother\n",
        "app/dep.iyi" => "module app/dep\n\npub def value : Int32\n  2\nend\n\npub def other : Int32\n  3\nend\n",
      }) do
        semantic_iyi("main.iyi").iyi_module_paths.values.should eq ["app/dep"]
      end
    end

    # Two lines of one module are one module and one scope: loaded once,
    # the names of both reachable, and neither ambiguous with the other.
    it "loads a module named on two lines once, with the names of both" do
      with_iyi_modules({
        "main.iyi"    => "module app/main\n\nimport app/dep\nimport app/dep::{value}\nimport app/dep::{value, other}\n\nvalue\nother\n",
        "app/dep.iyi" => "module app/dep\n\npub def value : Int32\n  2\nend\n\npub def other : Int32\n  3\nend\n",
      }) do
        program = semantic_iyi("main.iyi")
        program.iyi_module_paths.values.should eq ["app/dep"]
      end
    end

    # A package's root module that imports its own submodule: `rel/util`
    # loads first and makes `Rel` as its namespace, and the wall read the
    # unit's file off that first location - so whoever imported `rel` was
    # refused `Rel`'s names. The unit is the file whose header made it.
    it "reaches a root module whose own submodule loaded first" do
      with_iyi_modules({
        "main.iyi"     => "import rel::*\n\na\nRel.a\n",
        "rel.iyi"      => "module rel\n\nimport rel/util::{twice}\n\npub def a : Int32\n  twice(1)\nend\n",
        "rel/util.iyi" => "module rel/util\n\npub def twice(n : Int32) : Int32\n  n\nend\n",
      }) do
        semantic_iyi("main.iyi").iyi_module_paths.values.sort.should eq ["rel", "rel/util"]
      end
    end

    it "still walls the root module off from a file that imported only its submodule" do
      with_iyi_modules({
        "main.iyi"     => "import rel\nimport other\n",
        "other.iyi"    => "module other\n\nimport rel/util\n\npub def go : Int32\n  Rel.a\nend\n",
        "rel.iyi"      => "module rel\n\nimport rel/util::{twice}\n\npub def a : Int32\n  twice(1)\nend\n",
        "rel/util.iyi" => "module rel/util\n\npub def twice(n : Int32) : Int32\n  n\nend\n",
      }) do
        expect_raises(Iyi::TypeException, /`Rel` is not imported here/) do
          semantic_iyi("main.iyi")
        end
      end
    end

    # The wall: a module in the program only because another file imported
    # it is still not this file's to name.
    it "refuses a qualified name the file wrote no import for" do
      with_iyi_modules({
        "main.iyi"    => "module app/main\n\nimport app/mid::{go}\n\ngo\nApp::Dep.value\n",
        "app/mid.iyi" => "module app/mid\n\nimport app/dep\n\npub def go : Int32\n  App::Dep.value\nend\n",
        "app/dep.iyi" => "module app/dep\n\npub def value : Int32\n  2\nend\n",
      }) do
        expect_raises(Iyi::TypeException, /`App::Dep` is not imported here/) do
          semantic_iyi("main.iyi")
        end
      end
    end

    # `import calc/ad` beside `calc/add.iyi` is a typo, and the sentence
    # about the path rule read as if the rule were the problem.
    it "names the nearest module beside a mistyped import" do
      with_iyi_modules({
        "main.iyi"    => "module app/main\n\nimport app/dpe\n",
        "app/dep.iyi" => "module app/dep\n\npub def value : Int32\n  2\nend\n",
      }) do
        expect_raises(Iyi::TypeException, /can't find module 'app\/dpe'.*Did you mean `app\/dep`\?/m) do
          semantic_iyi("main.iyi")
        end
      end
    end

    it "says which module exports a name that is imported but not used" do
      with_iyi_modules({
        "main.iyi"    => "module app/main\n\nimport app/dep\n\nvalue\n",
        "app/dep.iyi" => "module app/dep\n\npub def value : Int32\n  2\nend\n",
      }) do
        expect_raises(Iyi::TypeException, /`value` is exported by `app\/dep`/) do
          semantic_iyi("main.iyi")
        end
      end
    end

    it "says which module exports a type that is imported but not used" do
      with_iyi_modules({
        "main.iyi"    => "module app/main\n\nimport app/dep\n\nBox.new\n",
        "app/dep.iyi" => "module app/dep\n\npub struct Box\nend\n",
      }) do
        expect_raises(Iyi::TypeException, /`Box` is exported by `app\/dep`.*`import app\/dep::\{Box\}`.*`App::Dep::Box`/) do
          semantic_iyi("main.iyi")
        end
      end
    end

    it "says when the type is there and was not marked `pub`" do
      with_iyi_modules({
        "main.iyi"    => "module app/main\n\nimport app/dep::*\n\nBox.new\n",
        "app/dep.iyi" => "module app/dep\n\nstruct Box\nend\n",
      }) do
        expect_raises(Iyi::TypeException, /declares `Box` and does not mark it `pub`/) do
          semantic_iyi("main.iyi")
        end
      end
    end

    # An imported name called with arguments none of its defs takes is
    # that def's mismatch: it was "undefined method" and a hint to import
    # the very name the file had imported.
    it "says an imported name was called with arguments its defs do not take" do
      with_iyi_modules({
        "main.iyi"    => "module app/main\n\nimport app/dep::{value}\n\nvalue(\"x\")\n",
        "app/dep.iyi" => "module app/dep\n\npub def value(n : Int32) : Int32\n  n\nend\n",
      }) do
        error = expect_raises(Iyi::TypeException, /expected argument #1 to 'App::Dep\.value' to be Int32, not String/) do
          semantic_iyi("main.iyi")
        end
        error.message.to_s.should_not contain("brought it into scope")
      end
    end

    it "says when the name is there and was not marked `pub`" do
      with_iyi_modules({
        "main.iyi"    => "module app/main\n\nimport app/dep::*\n\nsecret\n",
        "app/dep.iyi" => "module app/dep\n\ndef secret : Int32\n  2\nend\n",
      }) do
        expect_raises(Iyi::TypeException, /does not mark it `pub`/) do
          semantic_iyi("main.iyi")
        end
      end
    end

    it "refuses a library `require` and names `import` instead" do
      with_iyi_modules({
        "main.iyi" => "module app/main\n\nrequire \"json\"\n",
      }) do
        expect_raises(Iyi::TypeException, /iyi has no `require`/) do
          semantic_iyi("main.iyi")
        end
      end
    end

    it "says where it looked for a module that is not there" do
      with_iyi_modules({
        "main.iyi" => "module app/main\n\nimport app/ghost\n",
      }) do
        expect_raises(Iyi::TypeException, /this one is `app\/ghost.iyi`/) do
          semantic_iyi("main.iyi")
        end
      end
    end
  end

  # The modules a program imports, parsed on threads ahead of the walk that
  # reads them (SPEC.md IV.7). Whatever the workers did, the walk builds the
  # program a parse on one thread built, and says the same things about it
  # in the same order.
  describe "parsed ahead" do
    modules = {
      "main.iyi"      => "module main\n\nimport app/left::*\nimport app/right\n\npair\n",
      "app/left.iyi"  => "module app/left\n\nimport app/base::*\n\npub def pair: Int32\n  value\nend\n",
      "app/right.iyi" => "module app/right\n\nimport app/base\n",
      "app/base.iyi"  => "module app/base\n\npub def value: Int32\n  41\nend\n",
    }

    it "loads the same modules, in the same order, with the same warnings" do
      with_iyi_modules(modules) do
        one = semantic_iyi("main.iyi")
        four = semantic_iyi("main.iyi", parse_ahead_threads: 4)

        four.iyi_module_paths.should eq one.iyi_module_paths
        four.iyi_module_imports.should eq one.iyi_module_imports
        # `left` is read before `base`, which it imports: its warning first.
        infos = four.warnings.infos
        infos.size.should eq 2
        infos[0].should contain("left.iyi")
        infos[1].should contain("base.iyi")
        infos.should eq one.warnings.infos
      end
    end

    it "says what is wrong with a module that does not parse at its import" do
      with_iyi_modules(modules.merge({"app/base.iyi" => "module app/base\n\npub def value : Int32\n  41 +\nend\n"})) do
        one = expect_raises(Iyi::TypeException) { semantic_iyi("main.iyi") }
        four = expect_raises(Iyi::TypeException) { semantic_iyi("main.iyi", parse_ahead_threads: 4) }
        four.to_s.should eq one.to_s
      end
    end

    # The walk reads the file itself and takes a worker's nodes only for the
    # bytes it read: what changed between the two is parsed again, here.
    it "parses a file again when it is not what was parsed ahead" do
      with_iyi_modules(modules) do
        program = Iyi::Program.new
        program.filename = File.expand_path("main.iyi")
        entry = Iyi::Parser.parse(File.read("main.iyi"))
        ahead = Iyi::ParseAhead.start(program, entry, 2).should_not be_nil
        begin
          filename = Iyi.native_path(File.join(Dir.current, "app/left.iyi"))
          changed = "module app/left\n\npub def other : Int32\n  2\nend\n"
          parser = program.new_parser(changed)
          parser.filename = filename
          nodes = ahead.parse(parser, filename, changed)
          nodes.to_s.should contain("other")
          nodes.to_s.should_not contain("pair")
        ensure
          ahead.stop
        end
      end
    end
  end

  # `protected` is the same case as `private` (SPEC.md IV): a name a module's
  # own code may call and a consumer may not write. Two modules under one root
  # share the root and nothing else, and the namespace climb that decides
  # `protected` went past the unit to the root, so `app/main` called
  # `app/dep`'s protected method.
  it "refuses a protected method from another module under the same root" do
    with_iyi_modules({
      "main.iyi"    => "module app/main\n\nimport app/dep::*\n\nDog.new.prot\n",
      "app/dep.iyi" => "module app/dep\n\npub struct Dog\n  def initialize\n  end\n\n  protected def prot : Int32\n    1\n  end\nend\n",
    }) do
      expect_raises(Iyi::TypeException, /protected method 'prot' called for App::Dep::Dog/) do
        semantic_iyi("main.iyi")
      end
    end
  end

  it "lets a module call its own type's protected method" do
    with_iyi_modules({
      "main.iyi"    => "module app/main\n\nimport app/dep::*\n\nasked\n",
      "app/dep.iyi" => "module app/dep\n\npub struct Dog\n  def initialize\n  end\n\n  protected def prot : Int32\n    1\n  end\nend\n\npub def asked : Int32\n  Dog.new.prot\nend\n",
    }) do
      semantic_iyi("main.iyi")
    end
  end

  # An `import` written below other code used to declare the module inside the
  # importing one — `Samples::InitOrder::Boot::Registry` — which compiled,
  # because the importing file reaches it under the same name either way. The
  # first thing to look from outside was `--emit-iyimod`, which found no
  # `Boot::Registry` at the top level and wrote an artifact with no exports.
  it "declares an imported module at the top level wherever the import is written" do
    with_iyi_modules({
      "main.iyi" => <<-IYI,
        module app/main

        def own : Int32
          1
        end

        import app/dep
        IYI
      "app/dep.iyi" => <<-IYI,
        module app/dep

        pub def value : Int32
          2
        end
        IYI
    }) do
      program = semantic_iyi("main.iyi")

      program.iyi_module_type("app/dep").should_not be_nil

      importer = program.iyi_module_type("app/main").not_nil!
      importer.types?.try(&.has_key?("App")).should be_falsey
    end
  end

  describe "the import wall and a generic's own type variables (SPEC.md R-1)" do
    # The wall asks a *file* whether it imported a name it wrote. A generic's
    # methods are re-resolved against the instance, so `T` in `holder.iyi`
    # comes back as whatever the program chose — and the wall took that for a
    # name `holder.iyi` had written. Any generic instantiated with another
    # module's type was refused on the line declaring its own field.
    it "lets a generic be instantiated with a type its own file never named" do
      with_iyi_modules({
        "lib/holder.iyi" => <<-IYI,
          module lib/holder

          pub struct Holder(T)
            @value : T

            def initialize(@value : T)
            end

            pub def each(& : T -> Nil) : Nil
              yield @value
            end
          end
          IYI
        "lib/badge.iyi" => <<-IYI,
          module lib/badge

          pub struct Badge
            @name : String

            def initialize(@name : String)
            end

            pub def name : String
              @name
            end
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          import lib/holder::{Holder}
          import lib/badge::{Badge}

          kept = ""
          Holder(Badge).new(Badge.new("kept")).each do |badge|
            kept = badge.name
          end
          IYI
      }) do
        semantic_iyi("main.iyi")
      end
    end

    # And the wall still stands where a file really does write the name.
    it "still refuses a name the file did not import" do
      with_iyi_modules({
        "lib/badge.iyi" => <<-IYI,
          module lib/badge

          pub struct Badge
          end
          IYI
        "lib/peek.iyi" => <<-IYI,
          module lib/peek

          import lib/badge

          pub def peek : Lib::Badge::Badge?
            nil
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          import lib/peek

          Lib::Badge::Badge
          IYI
      }) do
        expect_raises(Iyi::TypeException, /is not imported here/) do
          semantic_iyi("main.iyi")
        end
      end
    end
  end

  describe "the import wall and lexical lookup (SPEC.md R-1)" do
    # `module lib/tuple` declares `Lib::Tuple`. Looking `Tuple` up from
    # `Lib::Pair` walks to `Lib` first, where it found the sibling unit —
    # and the wall then refused a name `pair.iyi` never meant. A unit the
    # file has not imported is not in scope: the walk goes on outward and
    # finds the prelude's `::Tuple`.
    it "does not let a sibling module namespace hide a prelude type" do
      with_iyi_modules({
        "lib/tuple.iyi" => <<-IYI,
          module lib/tuple

          pub def arity : Int32
            2
          end
          IYI
        "lib/pair.iyi" => <<-IYI,
          module lib/pair

          pub def pair : Tuple(Int32, Int32)
            {1, 2}
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          import lib/tuple
          import lib/pair::{pair}

          pair
          IYI
      }) do
        semantic_iyi("main.iyi")
      end
    end

    # The sibling is still refused, not merely invisible, when nothing
    # outside resolves the name: the sentence names the import to add.
    it "still refuses a sibling module reached lexically without an import" do
      with_iyi_modules({
        "lib/badge.iyi" => <<-IYI,
          module lib/badge

          pub struct Badge
          end
          IYI
        "lib/peek.iyi" => <<-IYI,
          module lib/peek

          pub def peek : Badge::Badge?
            nil
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          import lib/badge
          import lib/peek::{peek}

          peek
          IYI
      }) do
        expect_raises(Iyi::TypeException, /`Lib::Badge` is not imported here/) do
          semantic_iyi("main.iyi")
        end
      end
    end
  end

  describe "from a .iyimod (SPEC.md IV.1)" do
    # R-1's contract, stated as a test: the source is not opened. Not opened
    # rather than not preferred — there is no `app/dep.iyi` on disk at all.
    it "compiles a module that has no source" do
      with_iyi_modules({
        "main.iyi" => <<-IYI,
          module app/main

          import app/dep

          def check : Int32
            App::Dep.value
          end

          check
          IYI
      }) do |root|
        write_iyimod root, "app/dep", exports(functions: [
          artifact_signature("value", return_type: "Int32"),
        ])

        program = semantic_iyi("main.iyi", iyi_module_dir: root)
        program.iyi_module_type("app/dep").should_not be_nil
      end
    end

    # The one that tells "read the artifact" apart from "read the source and
    # happened to agree": the two disagree, and what compiles is the artifact's.
    it "reads the artifact rather than the source that is sitting next to it" do
      with_iyi_modules({
        "app/dep.iyi" => <<-IYI,
          module app/dep

          pub def from_source : Int32
            1
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          import app/dep

          def check : Int32
            App::Dep.from_artifact
          end

          check
          IYI
      }) do |root|
        write_iyimod root, "app/dep", exports(functions: [
          artifact_signature("from_artifact", return_type: "Int32"),
        ])

        semantic_iyi("main.iyi", iyi_module_dir: root)
      end
    end

    it "does not reach a name that only the source has" do
      with_iyi_modules({
        "app/dep.iyi" => <<-IYI,
          module app/dep

          pub def from_source : Int32
            1
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          import app/dep

          def check : Int32
            App::Dep.from_source
          end

          check
          IYI
      }) do |root|
        write_iyimod root, "app/dep", exports(functions: [
          artifact_signature("from_artifact", return_type: "Int32"),
        ])

        expect_raises(Iyi::TypeException, /undefined method 'from_source'/) do
          semantic_iyi("main.iyi", iyi_module_dir: root)
        end
      end
    end

    # A call is typed from the return annotation, which is the whole of what
    # the front end gets from an artifact — there is no body to type.
    it "types a call from the signature alone" do
      with_iyi_modules({
        "main.iyi" => <<-IYI,
          module app/main

          import app/dep

          def check : Int32
            App::Dep.value
          end

          check
          IYI
      }) do |root|
        write_iyimod root, "app/dep", exports(functions: [
          artifact_signature("value", return_type: "String"),
        ])

        # `check` promises `Int32` and the artifact says `value` gives a
        # `String`. Nothing but the signature could have caught that.
        expect_raises(Iyi::TypeException, /must return Int32/) do
          semantic_iyi("main.iyi", iyi_module_dir: root)
        end
      end
    end

    # IV.5: rejected and rebuilt, never migrated — and never quietly swapped
    # for the source, which would make a build that asked to be compiled
    # against artifacts slower than it looks and prove nothing.
    it "refuses an artifact from another compiler" do
      with_iyi_modules({
        "main.iyi" => <<-IYI,
          module app/main

          import app/dep
          IYI
      }) do |root|
        write_iyimod root, "app/dep", exports, compiler_version: "0.0.0+nope"

        expect_raises(Iyi::TypeException, /written by iyi 0\.0\.0\+nope/) do
          semantic_iyi("main.iyi", iyi_module_dir: root)
        end
      end
    end

    # IV.5, the other half: what two compilers have to agree on is the release
    # they are, not the commit they were built from. Written with the version
    # on the page rather than with `IyiMod.compiler_version`, because a spec
    # that asks the compiler what it is would pass however that is answered —
    # including by going back to naming a build nobody else has.
    it "reads an artifact from another build of the same release" do
      # The rule from both sides of a release, so this spec says the same thing
      # the day the version becomes a `-dev` one again: a named release is the
      # whole identity, and a version between two releases names no compiler,
      # so it keeps the build commit.
      version = Iyi::Config.iyi_version
      if version.ends_with?("-dev") && (commit = Iyi::Config.build_commit)
        Iyi::IyiMod.compiler_version.should eq "#{version}+#{commit}"
      else
        # A released version, or a build that was told no commit — this spec
        # binary is one, being compiled without the variable the Makefile sets.
        Iyi::IyiMod.compiler_version.should eq version
      end

      with_iyi_modules({
        "main.iyi" => <<-IYI,
          module app/main

          import app/dep
          IYI
      }) do |root|
        write_iyimod root, "app/dep", exports,
          compiler_version: Iyi::IyiMod.compiler_version

        semantic_iyi("main.iyi", iyi_module_dir: root)
      end
    end

    # `pub macro` (R-2b): every macro a module writes already travels, because
    # a body that travels may call one. What `pub` adds is a name the consumer
    # may say, and these are the four answers that make up the rule.
    it "runs a macro another module exported" do
      with_iyi_modules({
        "app/dep.iyi" => <<-IYI,
          module app/dep

          pub macro declare(name)
            def {{name.id}} : Int32
              1
            end
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          import app/dep::*

          declare(made)
          IYI
      }) do
        semantic_iyi("main.iyi")
      end
    end

    it "runs an exported macro through the module's name" do
      with_iyi_modules({
        "app/dep.iyi" => <<-IYI,
          module app/dep

          pub macro declare(name)
            def {{name.id}} : Int32
              1
            end
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          import app/dep

          App::Dep.declare(made)
          IYI
      }) do
        semantic_iyi("main.iyi")
      end
    end

    it "refuses an unexported macro by name, as it refuses an unexported def" do
      with_iyi_modules({
        "app/dep.iyi" => <<-IYI,
          module app/dep

          macro declare(name)
            def {{name.id}} : Int32
              1
            end
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          import app/dep

          App::Dep.declare(made)
          IYI
      }) do
        expect_raises(Iyi::TypeException, /does not export 'declare'/) do
          semantic_iyi("main.iyi")
        end
      end
    end

    it "leaves an unexported macro out of what an import's names bring in" do
      with_iyi_modules({
        "app/dep.iyi" => <<-IYI,
          module app/dep

          macro declare(name)
            def {{name.id}} : Int32
              1
            end
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          import app/dep::*

          declare("made")
          IYI
      }) do
        # The argument is a literal so that what fails is the name of the
        # macro. `declare(made)` would be read as a call taking a variable
        # nobody declared, and fail one word earlier for a different reason.
        expect_raises(Iyi::TypeException, /undefined method 'declare'/) do
          semantic_iyi("main.iyi")
        end
      end
    end

    # `pub` on a constant (R-2). A module's own top level travels as source, so
    # the mark travels by being written back out — there is nothing in the
    # format for it, which is why these are the whole of the rule.
    it "reads a constant another module exported" do
      with_iyi_modules({
        "app/dep.iyi" => <<-IYI,
          module app/dep

          pub LIMIT = 42
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          import app/dep

          App::Dep::LIMIT
          IYI
      }) do
        semantic_iyi("main.iyi")
      end
    end

    it "refuses an unmarked constant, as it refuses an unmarked def" do
      with_iyi_modules({
        "app/dep.iyi" => <<-IYI,
          module app/dep

          SECRET = 42
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          import app/dep

          App::Dep::SECRET
          IYI
      }) do
        expect_raises(Iyi::TypeException, /does not export App::Dep::SECRET/) do
          semantic_iyi("main.iyi")
        end
      end
    end

    # `require` is refused in a `.iyi` file because there is nothing to
    # require: the prelude is what a program gets. That reason stops being true
    # when the prelude is Crystal's, and a program built `--crystal` has one.
    # The rules are unaffected either way: they are the language's, and a
    # prelude is a library.
    it "refuses `require` while iyi's own prelude is what a program has" do
      with_iyi_modules({
        "main.iyi" => <<-IYI,
          module app/main

          require "json"
          IYI
      }) do
        expect_raises(Iyi::TypeException, /iyi has no `require`/) do
          semantic_iyi("main.iyi")
        end
      end
    end

    # A reopen of the other language's type can add and cannot replace
    # (SPEC.md R-3). `src/std/text.iyi` is what found it: a `private def
    # byte_slice` of its own took Crystal's public one's place, and the first
    # program that touched `Path` stopped on `private method 'byte_slice'
    # called for String`, pointing at a line in the library that had not
    # changed.
    it "refuses a `.iyi` file that replaces a method of the other language" do
      with_iyi_modules({
        "lib.cr" => <<-CR,
          class ::String
            def shout : String
              self
            end
          end
          CR
        "main.iyi" => <<-IYI,
          module app/main

          require "./lib.cr"

          class ::String
            def shout : String
              self
            end
          end
          IYI
      }) do
        expect_raises(Iyi::TypeException, /String#shout is the library's method, and this replaces it/) do
          semantic_iyi_crystal("main.iyi")
        end
      end
    end

    # And the other half of the same sentence, which is what a reopen is for.
    it "lets a `.iyi` file add a method to a type of the other language" do
      with_iyi_modules({
        "lib.cr" => <<-CR,
          class ::String
            def shout : String
              self
            end
          end
          CR
        "main.iyi" => <<-IYI,
          module app/main

          require "./lib.cr"

          class ::String
            def whisper : String
              self
            end
          end
          IYI
      }) do
        semantic_iyi_crystal("main.iyi")
      end
    end

    # The prelude's own methods are the other half of R-3, and the half a
    # library written against this fork reached first: a module reopening
    # `::Enum` with a `to_s` of its own printed `All` for a two-member flags
    # set, and `parse?("WARN")` answered nil, with one import line as the
    # whole diagnosis. The prelude here is a directory with one file in it,
    # because what the rule reads is where a definition was written.
    it "refuses a module that replaces a method of the prelude" do
      with_iyi_modules({
        "prelude/shout.iyi" => <<-IYI,
          class ::Shouter
            def shout : Int32
              1
            end
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          require "./prelude/shout.iyi"

          class ::Shouter
            def shout : Int32
              2
            end
          end
          IYI
      }) do |dir|
        expect_raises(Iyi::TypeException, /Shouter#shout is the prelude's method, and this replaces it/) do
          semantic_iyi("main.iyi", prelude_dir: File.join(dir, "prelude"))
        end
      end
    end

    # And adding to a prelude type is still how a module extends one.
    it "lets a module add a method to a type of the prelude" do
      with_iyi_modules({
        "prelude/shout.iyi" => <<-IYI,
          class ::Shouter
            def shout : Int32
              1
            end
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          require "./prelude/shout.iyi"

          class ::Shouter
            def whisper : Int32
              shout
            end
          end
          IYI
      }) do |dir|
        semantic_iyi("main.iyi", prelude_dir: File.join(dir, "prelude"))
      end
    end

    # The prelude extends itself: one library deciding its own surface, which
    # is how `number.iyi` writes a method `primitives.iyi` declared.
    it "lets the prelude replace its own method" do
      with_iyi_modules({
        "prelude/shout.iyi" => <<-IYI,
          class ::Shouter
            def shout : Int32
              1
            end
          end
          IYI
        "prelude/louder.iyi" => <<-IYI,
          class ::Shouter
            def shout : Int32
              2
            end
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          require "./prelude/shout.iyi"
          require "./prelude/louder.iyi"
          IYI
      }) do |dir|
        semantic_iyi("main.iyi", prelude_dir: File.join(dir, "prelude"))
      end
    end

    # Another module's methods are that module's, by the same reasoning: its
    # own code calls the one it wrote. Two modules each reopening a prelude
    # type with a `tag` of its own had the first one's code run the second's.
    it "refuses a module that replaces a method another module added" do
      with_iyi_modules({
        "prelude/shout.iyi" => "class ::Shouter\nend\n",
        "app/x.iyi"         => <<-IYI,
          module app/x

          require "../prelude/shout.iyi"

          class ::Shouter
            def tag : Int32
              1
            end
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          import app/x

          class ::Shouter
            def tag : Int32
              2
            end
          end
          IYI
      }) do |dir|
        expect_raises(Iyi::TypeException, /Shouter#tag is app\/x's method, and this replaces it/) do
          semantic_iyi("main.iyi", prelude_dir: File.join(dir, "prelude"))
        end
      end
    end

    # A macro is the same act and a wider one: `getter` is a declaration
    # macro, so a module that reopens `::Object` and writes its own decides
    # what every field declaration in the program means, including the ones
    # in files that never heard of it. It travels in an artifact too, so a
    # consumer can inherit it from a module whose source it never reads.
    it "refuses a module that replaces a macro of the prelude" do
      with_iyi_modules({
        "prelude/macros.iyi" => <<-IYI,
          class ::Object
            macro reader(name)
              def {{name.id}} : Int32
                1
              end
            end
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          require "./prelude/macros.iyi"

          class ::Object
            macro reader(name)
              def {{name.id}} : Int32
                2
              end
            end
          end
          IYI
      }) do |dir|
        expect_raises(Iyi::TypeException, /Object\.reader is the prelude's macro, and this replaces it/) do
          semantic_iyi("main.iyi", prelude_dir: File.join(dir, "prelude"))
        end
      end
    end

    # A macro under a name the prelude does not have is an addition, and a
    # macro on a type the module declared is its own however it is spelled.
    it "lets a module add a macro to a type of the prelude" do
      with_iyi_modules({
        "prelude/macros.iyi" => <<-IYI,
          class ::Object
            macro reader(name)
              def {{name.id}} : Int32
                1
              end
            end
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          require "./prelude/macros.iyi"

          class ::Object
            macro writer(name)
              def {{name.id}}= (value : Int32) : Nil
              end
            end
          end

          class Holder
            macro reader(name)
              def {{name.id}} : Int32
                3
              end
            end
          end
          IYI
      }) do |dir|
        semantic_iyi("main.iyi", prelude_dir: File.join(dir, "prelude"))
      end
    end

    # A module header makes a type, and inside it that name means the module.
    # Found by writing a command-line program called `tally` that imported a
    # `Tally`: what it said was that `Tally` was not `App::Count::Tally`, at
    # the first line that used one, with nothing pointing at the import.
    # A module path is a file's path, so it cannot mean something different
    # depending on where it is written. Found by `samples/iyi/calc`: a module
    # called `samples/calc` importing `calc/lexer` resolved `Calc` to itself
    # and then said the module was not imported, which is a true-looking
    # sentence about the wrong thing.
    it "reads a module path from the root, not from where it is written" do
      with_iyi_modules({
        "calc/lexer.iyi" => <<-IYI,
          module calc/lexer

          pub def scan : Int32
            1
          end
          IYI
        "main.iyi" => <<-IYI,
          module samples/calc

          import calc/lexer::*

          scan
          IYI
      }) do
        semantic_iyi("main.iyi")
      end
    end

    it "refuses an import of a name the module's own name already takes" do
      with_iyi_modules({
        "app/dep.iyi" => <<-IYI,
          module app/dep

          pub struct Thing
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/thing

          import app/dep::{Thing}
          IYI
      }) do
        expect_raises(Iyi::TypeException, /is this module's own name/) do
          semantic_iyi("main.iyi")
        end
      end
    end

    # II.3's conflict rule, with the used module in a file rather than faked as
    # a nested type. It used to be faked, and a lexical lookup found the fake;
    # a module path is a file's path, so the lookup is global now and a fake
    # nested `App::Greeter` is not what `import app/greeter::*` means.
    it "lets a local definition beat a name an import brought in" do
      with_iyi_modules({
        "app/greeter.iyi" => <<-IYI,
          module app/greeter

          pub def polite : Int32
            1
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/consumer

          import app/greeter::*

          def polite : Bool
            true
          end

          struct User
            def greet : Bool
              polite
            end
          end

          User.new.greet
          IYI
      }) do
        semantic_iyi("main.iyi")
      end
    end

    it "falls back to the used one when there is no local definition" do
      with_iyi_modules({
        "app/greeter.iyi" => <<-IYI,
          module app/greeter

          pub def polite : Int32
            1
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/consumer

          import app/greeter::*

          struct User
            def greet : Bool
              polite
            end
          end

          User.new.greet
          IYI
      }) do
        expect_raises(Iyi::TypeException, /must return Bool/) do
          semantic_iyi("main.iyi")
        end
      end
    end

    it "falls back to the source when there is no artifact" do
      with_iyi_modules({
        "app/dep.iyi" => <<-IYI,
          module app/dep

          pub def from_source : Int32
            1
          end
          IYI
        "main.iyi" => <<-IYI,
          module app/main

          import app/dep

          def check : Int32
            App::Dep.from_source
          end

          check
          IYI
      }) do |root|
        semantic_iyi("main.iyi", iyi_module_dir: root)
      end
    end
  end
end

# `iyi fix`'s rewrite of `using`, the keyword one `import` replaced.
describe "Iyi::UsingRewrite" do
  rewrite = ->(text : String) { Iyi::UsingRewrite.rewrite(text, "main.iyi").try(&.[0]) }

  it "writes each `using` as the import that replaced it" do
    rewrite.call("using app/a\nusing app/b::{x, Y}\n\nputs 1\n").should eq(
      "import app/a::*\nimport app/b::{x, Y}\n\nputs 1\n")
  end

  it "folds a bare import of the module into the line, and the blank lines close up" do
    rewrite.call("module app/m\n\nimport app/a\nimport std/time\n\nusing app/a::{x}\n\nputs x\n").should eq(
      "module app/m\n\nimport app/a::{x}\nimport std/time\n\nputs x\n")
  end

  it "never folds into a `pub import`, which hands the module on whole" do
    rewrite.call("module app/m\n\npub import app/a\nusing app/a\n").should eq(
      "module app/m\n\npub import app/a\nimport app/a::*\n")
  end

  it "rewrites a `using` with a comment after it in place, comment kept" do
    rewrite.call("import app/a\nusing app/a # the one\n").should eq(
      "import app/a\nimport app/a::* # the one\n")
  end

  it "rewrites a `using` in a type's body where it stands, and folds only within one scope" do
    rewrite.call("import app/a\n\nclass Box\n  using app/a::{x}\nend\n").should eq(
      "import app/a\n\nclass Box\n  import app/a::{x}\nend\n")
  end

  it "leaves the word alone where the language does not read a `using`" do
    rewrite.call(%(puts "using app/a"\n# using app/b\n)).should be_nil
  end

  it "changes nothing the second time" do
    once = rewrite.call("import app/a\nusing app/a::{x}\nusing app/b\n").not_nil!
    rewrite.call(once).should be_nil
  end
end

# iyi: a package's modules have one name in every build (SPEC.md III.7, #132).
# A package's modules live under its name in a consumer's build; they were at
# the root in the package's own, so a `pub macro` that names one absolutely -
# it expands in the caller's file - had no spelling that built in both. Each
# layout below is built twice, as the program (the package's own `inside.iyi`)
# and as a requirement (`app.iyi`, through `replace`), and the module has to
# be the same type in both.
private IYI_PACKAGE_LAYOUTS = [
  # A module at the package's root.
  {package: "github.com/x/iyi-web", dir: "lib", path: "codec", name: "IyiWeb::Codec", old: "Codec"},
  # One directory down.
  {package: "github.com/x/iyi-web", dir: "lib", path: "web/codec", name: "IyiWeb::Web::Codec", old: "Web::Codec"},
  # One directory down, named like the package: where it always was.
  {package: "github.com/x/iyi-web", dir: "lib", path: "iyi_web/codec", name: "IyiWeb::Codec", old: "IyiWeb::Codec"},
  # A package whose name is not its directory's.
  {package: "example.test/x/web", dir: "checkout", path: "codec", name: "Web::Codec", old: "Codec"},
]

# Writes the issue's two projects under the current directory: the package
# in *dir*, whose `dsl` holds `pub macro loud` naming the module as
# *written*, and `app`, which requires it as `web` and replaces it with *dir*.
private def write_iyi_package_layout(layout, written : String) : Nil
  dir = layout[:dir]
  Dir.mkdir_p(File.join(dir, File.dirname(layout[:path])))
  Dir.mkdir_p("app")
  File.write(File.join(dir, "iyi.mod"), "module #{layout[:package]}\n")
  File.write(File.join(dir, "#{layout[:path]}.iyi"), "module #{layout[:path]}\n\npub def shout(s : String) : String\n  s\nend\n")
  File.write(File.join(dir, "dsl.iyi"), "module dsl\n\npub import #{layout[:path]}\n\npub macro loud(x)\n  #{written}.shout({{ x }})\nend\n")
  File.write(File.join(dir, "inside.iyi"), "module inside\n\nimport dsl::*\n\nloud(\"inside\")\n")
  File.write("app/iyi.mod", "module app\n\nrequire #{layout[:package]} v0.1.0 as web\n\nreplace #{layout[:package]} => ../#{dir}\n")
  File.write("app/app.iyi", "module app\n\nimport web/dsl::*\n\nloud(\"consumer\")\n")
end

private def compile_iyi_package_file(file : String, emit : String? = nil, use : String? = nil) : {Iyi::Compiler::Result, Iyi::Compiler}
  compiler = Iyi::Compiler.new
  compiler.no_codegen = true
  compiler.prelude = "empty"
  compiler.color = false
  compiler.emit_iyimod = emit
  compiler.use_iyimod = use
  path = File.expand_path(file)
  {compiler.compile(Iyi::Compiler::Source.new(path, File.read(path)), "unused"), compiler}
end

private def iyi_package_module(result : Iyi::Compiler::Result, name : String) : String?
  result.program.lookup_path(name.split("::")).as?(Iyi::ModuleType).try(&.to_s)
end

describe "Semantic: a package's modules, one name in every build" do
  IYI_PACKAGE_LAYOUTS.each do |layout|
    absolute = "::#{layout[:name]}"

    it "names #{layout[:path]} of #{layout[:package]} #{layout[:name]} in the package's own build and in a consumer's" do
      with_tempdir("iyi_package_names") do
        write_iyi_package_layout(layout, absolute)
        inside, _ = compile_iyi_package_file(File.join(layout[:dir], "inside.iyi"))
        consumer, _ = compile_iyi_package_file("app/app.iyi")
        iyi_package_module(inside, layout[:name]).should eq(layout[:name])
        iyi_package_module(consumer, layout[:name]).should eq(layout[:name])
        unless layout[:old] == layout[:name]
          # Nothing at the root by the old name: it was the module's.
          inside.program.types[layout[:old].split("::").first]?.should be_nil
        end
      end
    end

    it "expands `pub macro loud` naming #{absolute} through artifacts of the package's own build" do
      with_tempdir("iyi_package_artifacts") do
        write_iyi_package_layout(layout, absolute)
        mods = File.expand_path("mods")
        Dir.mkdir_p(mods)
        compile_iyi_package_file(File.join(layout[:dir], "inside.iyi"), emit: mods)
        File.read(File.join(mods, "#{layout[:path]}.iyimod")).should_not be_empty
        read, _ = compile_iyi_package_file(File.join(layout[:dir], "inside.iyi"), use: mods)
        read.program.iyi_artifact_modules.values.sort.should eq(["dsl", layout[:path]].sort)
        iyi_package_module(read, layout[:name]).should eq(layout[:name])
      end
    end

    unless layout[:old] == layout[:name]
      it "still builds the package with `::#{layout[:old]}`, the name it had there, and warns with the edit" do
        with_tempdir("iyi_package_old_name") do
          write_iyi_package_layout(layout, "::#{layout[:old]}")
          _, compiler = compile_iyi_package_file(File.join(layout[:dir], "inside.iyi"))
          compiler.warnings.infos.join.should contain("`::#{layout[:old]}` is `#{absolute}`")

          # Written in the package's file rather than a macro's expansion,
          # the warning carries the edit `iyi fix` makes.
          File.write(File.join(layout[:dir], "direct.iyi"), "import #{layout[:path]}\n\n::#{layout[:old]}.shout(\"direct\")\n")
          _, compiler = compile_iyi_package_file(File.join(layout[:dir], "direct.iyi"))
          report = compiler.warnings.reports.first.as(Iyi::TypeException)
          report.suggestion.should eq("::#{layout[:name].split("::").first}::#{layout[:old].split("::").first}")
        end
      end

      it "refuses `::#{layout[:old]}` in a consumer, as it always did, naming #{absolute}" do
        with_tempdir("iyi_package_old_consumer") do
          write_iyi_package_layout(layout, "::#{layout[:old]}")
          error = expect_raises(Iyi::CodeError) { compile_iyi_package_file("app/app.iyi") }
          error.to_s.should contain("undefined constant ::#{layout[:old]}")
        end
      end
    end
  end

  # The old name is answered only where a lookup reaches the root, as it was:
  # a generic's own `T` stops the walk there, so a package module `t.iyi`
  # does not become what `T` means inside `Box(T)`. And a type declared with
  # its module's own name is a type in that module, `Repro::Fraction::Fraction`,
  # not the module by its old spelling: the warning landed on the declaration,
  # and `iyi fix` turned it into `struct Repro::Fraction`, which broke every
  # importer (#318).
  it "leaves a type parameter or a type named like a package module alone" do
    with_tempdir("iyi_package_type_parameter") do
      File.write("iyi.mod", "module example.test/x/kit\n")
      File.write("t.iyi", "module t\n\npub def one : Int32\n  1\nend\n")
      File.write("inside.iyi", "module inside\n\nimport t\n\nclass Box(T)\n  def get(x : T) : T\n    x\n  end\nend\n")
      _, compiler = compile_iyi_package_file("inside.iyi")
      compiler.warnings.infos.join.should_not contain("`T` is")
    end

    with_tempdir("iyi_package_own_name") do
      File.write("iyi.mod", "module repro\n")
      File.write("fraction.iyi", <<-IYI)
        module fraction

        pub struct Fraction
          ONE = 1

          def initialize(@top : Int32)
          end

          def top : Int32
            @top
          end

          def self.one : Fraction
            Fraction.new(Fraction::ONE)
          end
        end
        IYI
      File.write("widget.iyi", <<-IYI)
        module widget

        pub abstract class Widget
        end

        pub class Gadget < Widget
        end
        IYI
      File.write("counter.iyi", "module counter\n\npub class Counter\n  def initialize(@n : Int32)\n  end\nend\n")
      File.write("box.iyi", <<-IYI)
        module box

        pub trait Show
          abstract def show : Int32
        end

        pub struct Box(T)
          def initialize(@value : T)
          end
        end

        impl Show for Box(T) forall T
          def show : Int32
            1
          end
        end
        IYI
      File.write("main.iyi", <<-IYI)
        import fraction::{Fraction}
        import widget::{Gadget}
        import counter::{Counter}
        import box::{Box, Show}

        Fraction.one.top
        Gadget.new
        Counter.new(2)
        Box.new(1).show
        IYI
      # Each file as the one built, as `iyi check` and `iyi fix` build it.
      {"main.iyi", "fraction.iyi", "widget.iyi", "counter.iyi", "box.iyi"}.each do |file|
        _, compiler = compile_iyi_package_file(file)
        compiler.warnings.infos.join.should_not contain("` is `Repro::")
      end

      # The module by its old spelling is still the one the warning is for.
      File.write("old.iyi", "import fraction\n\n::Fraction::Fraction.one\n")
      _, compiler = compile_iyi_package_file("old.iyi")
      report = compiler.warnings.reports.first.as(Iyi::TypeException)
      report.message.to_s.should contain("`::Fraction::Fraction` is `::Repro::Fraction::Fraction`")
      report.suggestion.should eq("::Repro::Fraction")
    end
  end
end
