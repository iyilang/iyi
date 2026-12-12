class Iyi::ASTNode
  def wrong_number_of_arguments(subject, given, expected)
    wrong_number_of "arguments", subject, given, expected
  end

  def wrong_number_of(elements, given, expected)
    raise wrong_number_of_message(elements, given, expected)
  end

  def wrong_number_of(elements, subject, given, expected)
    raise wrong_number_of_message(elements, subject, given, expected)
  end

  def wrong_number_of_message(elements, given, expected)
    "wrong number of #{elements} (given #{given}, expected #{expected})"
  end

  def wrong_number_of_message(elements, subject, given, expected)
    "wrong number of #{elements} for #{subject} (given #{given}, expected #{expected})"
  end
end

module Iyi
  # iyi: R-2's refusal of *name*, which *unit* did not mark `pub`, reached
  # by a qualified name written in *scope*. The reason given was always the
  # wall between modules, "Only what a module marks `pub` is reachable from
  # outside it", and `App::Main::Point` written in app/main itself is not
  # outside anything: a qualified name reaches a name the way another module
  # would, from inside too, and there the bare name (*bare*) reaches it.
  def self.iyi_not_exported(unit : Type, name : String, bare : String, scope : Type?) : String
    if scope && iyi_inside?(scope, unit)
      "#{unit} does not export #{name}, and a qualified name reaches only what a module exports, from inside it too: write `#{bare}` here, or mark it `pub` — see SPEC.md R-2"
    else
      "#{unit} does not export #{name}. Only what a module marks `pub` is reachable from outside it — see SPEC.md R-2"
    end
  end

  # Whether *scope* is *unit* or is declared somewhere inside it.
  def self.iyi_inside?(scope : Type, unit : Type) : Bool
    unit = unit.instance_type
    type = scope.instance_type
    until type == unit
      return false if type.is_a?(Program)
      type = type.namespace.instance_type
    end
    true
  end
end

class Iyi::Path
  def raise_undefined_constant(type)
    # A probe's error is not shown (`Program#iyi_probing_macros?`).
    self.raise("undefined constant #{self}") if type.program.iyi_probing_macros?
    private_const = type.lookup_path(self, include_private: true)
    if private_const
      # iyi: a type an iyi module left unmarked is closed by `pub` rather than
      # by Crystal's `private`, so say which word is missing (SPEC.md R-2).
      namespace = private_const.is_a?(Type) ? private_const.namespace : nil
      if namespace && namespace.iyi_unit?
        self.raise(Iyi.iyi_not_exported(namespace, private_const.to_s, names.last, type))
      end

      self.raise("private constant #{private_const} referenced")
    end

    # iyi: a package module reached by the name it had before 0.15.2, when
    # a package's modules stopped sharing one namespace: `Colors` of
    # `example.com/liba/colors` is `Liba::Colors` now. The first segment is
    # the edit, so `iyi fix` moves a program across. `::Colors` too: a
    # package's `pub macro` that names its module absolutely, built in a
    # consumer, is where that spelling meets this.
    if moved = iyi_package_module_name(type.program, names.first)
      lead = global? ? "::" : ""
      self.raise("undefined constant #{self}\n`#{lead}#{names.first}` is `#{lead}#{moved}`: a package's modules live under " \
                 "the package's name, so two packages' modules of one name are two modules (SPEC.md III.7). " \
                 "Did you mean '#{lead}#{moved}'?", suggestion: "#{lead}#{moved}", size: lead.size + names.first.size)
    end

    # iyi: the name is usually not missing, it is out of reach - a type a
    # module this program loaded declares, and this file has not written
    # `import X::{...}` for (SPEC.md R-2b), or one its module never marked `pub`
    # (R-2). The same two answers `iyi_out_of_reach_hint` gives a call.
    if names.size == 1 && (hint = iyi_type_out_of_reach_hint(type.program, names.first))
      self.raise("undefined constant #{self}\n#{hint}")
    end

    # iyi: `App::Util.helper(1)` with no `import app/util` was "undefined
    # constant App::Util", with the module a file away under the very path
    # the name maps to.
    if names.size >= 2 && Iyi::Lexer.iyi_source?(location.try(&.filename)) && (hint = iyi_unimported_module_hint(type.program))
      self.raise("undefined constant #{self}\n#{hint}")
    end

    # iyi: Crystal's name for a thing the prelude spells otherwise, for
    # someone arriving with Crystal's spelling in their fingers. First,
    # because where the table has a sentence it says more than the scan
    # below can (`Time.utc`, and that there is no `Time.now`).
    if hint = Iyi::IYI_ARRIVAL_CONSTANT_HINTS[to_s]?
      self.raise("undefined constant #{self}\n#{hint}")
    end

    # iyi: a name the standard library declares and this program never
    # imported. `Deque`, `JSON`, `Random`, `Socket` and thirty more were a
    # bare "undefined constant" while `std/<module>.iyi` had each of them
    # under `pub`; the file is read, so the hint is the tree's rather than
    # a table's. Above the spelling suggestion, because `Deque` is not a
    # misspelling of anything.
    if hint = iyi_std_declares_hint(type.program, names.first)
      self.raise("undefined constant #{self}\n#{hint}")
    end

    similar_name = type.lookup_similar_path(self)
    if similar_name
      self.raise("undefined constant #{self}\nDid you mean '#{similar_name}'?", suggestion: similar_name.to_s)
    end

    self.raise("undefined constant #{self}")
  end

  # The module a qualified name maps to, `app/util` for `App::Util` (IV.6
  # #6), when that file is where an import would find it: beside the
  # entry, under the root its header names, or on `IYI_PATH`.
  private def iyi_unimported_module_hint(program) : String?
    written = names.map(&.underscore).join('/')
    roots = [program.iyi_project_root || program.filename.try { |entry| File.dirname(entry) }, program.iyi_header_root]
    return nil unless (roots.compact + program.iyi_path.entries).any? { |root| File.file?(File.join(root, "#{written}.iyi")) }
    "`#{self}` is module `#{written}`, which this file has not imported: `import #{written}` (SPEC.md R-2b)"
  end

  # The qualified name of the one package module called *name*, when it
  # lives under a package's name - `Liba::Colors` for `Colors` - or nil.
  private def iyi_package_module_name(program, name : String) : String?
    found = [] of String
    program.types.each_value do |outer|
      next unless outer.is_a?(ModuleType)
      inner = outer.types?.try(&.[name]?)
      next unless inner.is_a?(ModuleType) && inner.iyi_unit?
      file = inner.iyi_unit_file
      canonical = file && program.iyi_module_paths[file]?
      next unless canonical && canonical.includes?('.')
      found << "#{outer}::#{name}"
    end
    found.size == 1 ? found.first : nil
  end

  private def iyi_type_out_of_reach_hint(program, name : String) : String?
    exporting = [] of ModuleType
    hiding = [] of ModuleType
    iyi_each_unit(program) do |mod|
      next unless mod.types?.try &.has_key?(name)
      (mod.exported_name?(name) ? exporting : hiding) << mod
    end

    unless exporting.empty?
      written = exporting.map { |mod| mod.to_s.split("::").map(&.underscore).join('/') }
      return "`#{name}` is exported by #{written.map { |path| "`#{path}`" }.join(" and ")}, " \
             "and this file has not brought it into scope. Import it by name, " \
             "`import #{written.first}::{#{name}}`, or write it as `#{exporting.first}::#{name}` " \
             "(SPEC.md R-2b)"
    end

    unless hiding.empty?
      written = hiding.first.to_s.split("::").map(&.underscore).join('/')
      return "`#{written}` declares `#{name}` and does not mark it `pub`, " \
             "so it is the module's own and no other module can reach it " \
             "(SPEC.md R-2)"
    end

    nil
  end

  # The `std/<module>` whose file declares `pub class|struct|module|trait|
  # enum|alias NAME` at the top level, with the two lines that bring it in.
  # Read off the search path the way an import is resolved, and only on
  # the error path. A string walk rather than a `Regex`: the compiler
  # links no pcre2 (SPEC.md III.9), and one regex here was enough to make
  # it. Public for the impl refusal too: `Enumerable` is a module the
  # compiler declares, so `impl Enumerable for Nums` without the import
  # finds that module instead of an undefined constant.
  IYI_STD_DECLARERS = {"pub class ", "pub struct ", "pub module ", "pub trait ", "pub enum ", "pub alias "}

  def iyi_std_declares_hint(program, name : String) : String?
    program.iyi_path.entries.each do |entry|
      dir = File.join(entry, "std")
      next unless Dir.exists?(dir)
      Dir.each_child(dir) do |file|
        next unless file.ends_with?(".iyi")
        path = File.join(dir, file)
        next unless File.file?(path) && iyi_declares_at_top_level?(File.read(path), name)
        written = "std/#{file.rchop(".iyi")}"
        return "`#{name}` comes with `import #{written}::{#{name}}`."
      end
    end
    nil
  end

  private def iyi_declares_at_top_level?(text : String, name : String) : Bool
    text.each_line do |line|
      next unless line.starts_with?("pub ")
      IYI_STD_DECLARERS.each do |declarer|
        next unless line.starts_with?(declarer)
        rest = line[declarer.size..]
        next unless rest.starts_with?(name)
        after = rest[name.size]?
        return true if after.nil? || !(after.alphanumeric? || after == '_')
      end
    end
    false
  end

  private def iyi_each_unit(type, &block : ModuleType ->) : Nil
    type.types?.try &.each_value do |nested|
      block.call(nested) if nested.is_a?(ModuleType) && nested.iyi_unit?
      iyi_each_unit(nested, &block)
    end
  end
end

module Iyi
  # iyi: Crystal's spellings the prelude does not have, and what it has
  # instead. Read where an undefined constant or a top-level call is
  # reported; a name here is one somebody arriving from Crystal writes
  # first, not a list of everything the prelude lacks.
  IYI_ARRIVAL_CONSTANT_HINTS = {
    "ARGV"       => "The arguments are `Program.args`: an `Array(String)` of what followed the program's name.",
    "ENV"        => "One variable at a time: `Program.env(\"NAME\")` answers a `String?`. The whole map, `ENV[\"NAME\"]?` and `ENV.to_h`, comes with `import std/env::{ENV}`.",
    "Time"       => "`Time` lives in `std/time`: write `import std/time::{Time}`. The clock is `Time.utc`; there is no `Time.now`.",
    "Int32::MAX" => "There is no `Int32::MAX`: the edges are the literals, 2147483647 and -2147483648, and arithmetic past them panics rather than wrapping.",
    "Int32::MIN" => "There is no `Int32::MIN`: the edges are the literals, -2147483648 and 2147483647, and arithmetic past them panics rather than wrapping.",
    "Int64::MAX" => "There is no `Int64::MAX`: the edge is the literal, 9223372036854775807_i64, and arithmetic past it panics rather than wrapping.",
    "Int64::MIN" => "There is no `Int64::MIN`: the edge is the literal, -9223372036854775808_i64, and arithmetic past it panics rather than wrapping.",
    # The names Python, JavaScript, Rust and Java write for values and
    # containers this language has under other names. Each one arrived as
    # `undefined constant X`, which is true and says nothing about what to
    # write instead.
    "None"  => "`nil` is the spelling here, and a value that may be nil is `T?`.",
    "True"  => "`true` is lowercase here.",
    "False" => "`false` is lowercase here.",
    "List"  => "`Array(T)` is the name here: `xs : Array(Int32) = [1, 2]`.",
    "Vec"   => "`Array(T)` is the name here: `xs : Array(Int32) = [1, 2]`.",
    "Dict"  => "`Hash(K, V)` is the name here: `{\"a\" => 1}` is a `Hash(String, Int32)`.",
    "Map"   => "`Hash(K, V)` is the name here: `{\"a\" => 1}` is a `Hash(String, Int32)`.",
    "Set"   => "`Set(T)` comes with `import std/set`; it is declared at the root, so the import alone is enough to write `Set(Int32).new`.",
    # Rust's, Java's and TypeScript's names for what a type here is
    # called, or is not called at all.
    "HashMap"   => "`Hash(K, V)` is the name here: `{\"a\" => 1}` is a `Hash(String, Int32)`.",
    "BTreeMap"  => "`Hash(K, V)` is the name here: `{\"a\" => 1}` is a `Hash(String, Int32)`.",
    "Boolean"   => "`Bool` is the name here.",
    "Str"       => "`String` is the name here.",
    "Result"    => "There is no `Result`: an error is a member of the return type's union, `Int32 | ParseError`, with `impl Error for ParseError` (SPEC.md III.1).",
    "Option"    => "There is no `Option`: a value that may be nil is `T?`, `Int32?`.",
    "Mutex"     => "There is no `Mutex`: an `Atomic(Int32)` keeps a shared count (SPEC.md III.4.10), and a `Channel` hands values between tasks.",
    "Thread"    => "A kernel thread is `IyiThread.start { ... }` (SPEC.md III.4.11); a task is `g.spawn { ... }` inside `group do |g| ... end`.",
    "WaitGroup" => "A `group do |g| ... end` waits for every task it started (SPEC.md III.4.9).",
  }

  IYI_ARRIVAL_CALL_HINTS = {
    "p"       => "`puts value.inspect` is the spelling here; `p` comes with `import std/kernel::{p}`.",
    "pp"      => "`puts value.inspect` is the spelling here; `pp` comes with `import std/kernel::{pp}`.",
    "require" => "iyi has no `require`: a module is reached with `import`, and `--crystal` gives a program Crystal's library.",
    "gets"    => "`stdin.gets` reads a line, a `String?` that is nil at the end; there is no bare `gets`.",
    "printf"  => "`printf`, `sprintf` and `String#%` come with `import std/format::{printf}`.",
    "sprintf" => "`printf`, `sprintf` and `String#%` come with `import std/format::{sprintf}`.",
    "rand"    => "There is no `rand` in the prelude: `Random.new.rand(n)` comes with `import std/random::{Random}`.",
    "spawn"   => "`spawn` is a group's: `group do |g| g.spawn { ... } end` (SPEC.md III.4). A task has a boundary, and the group is it.",
    "let"     => "There is no `let`: a variable is `x = 1`, and its type is the value's.",
    "var"     => "There is no `var`: a variable is `x = 1`, and its type is the value's.",
    # `const x = 5`, the line TypeScript writes most, was "undefined method
    # 'const'" with nothing after it: the parser names `const MAX = 5` and
    # leaves a lower-case name to the call. `let mut x` stopped at `mut`.
    "const"   => "There is no `const`: a variable is `x = 1`, and a constant is an upper-case name, `MAX = 1`.",
    "val"     => "There is no `val`: a variable is `x = 1`, and a constant is an upper-case name, `MAX = 1`.",
    "mut"     => "There is no `mut`: a variable is `x = 1`, and any variable can be assigned again.",
    "elif"    => "`elsif` is the spelling here.",
    "elseif"  => "`elsif` is the spelling here.",
    "println" => "`puts` is the spelling here; it ends the line.",
    "console" => "`puts` is the spelling here; there is no `console`.",
    "len"     => "`.size` is the spelling here: `xs.size`, `s.size`.",
    "str"     => "`.to_s` is the spelling here: `1.to_s`.",
    "int"     => "`.to_i` is the spelling here: `\"1\".to_i`, and it panics on what is not a number.",
    "input"   => "`stdin.gets` reads a line, a `String?` that is nil at the end; there is no `input`.",
    "null"    => "`nil` is the spelling here, and it is a type: a value that may be nil is `T?`.",
    # The words that open a failure, a container or a loop somewhere else.
    "new"   => "There is no `new` keyword: the type answers it — `Array(Int32).new`, `Point.new(1)`.",
    "throw" => "`raise \"why\"` is the spelling here, and it panics rather than unwinding to a handler (SPEC.md III.1.4).",
    "catch" => "iyi has no exceptions to catch: an error is a value the caller handles, and `!` propagates it (SPEC.md III.1, III.1.7a).",
    "range" => "A range is written `(0...3)` — `...` excludes the end, `..` includes it — and `(0...3).each do |i| ... end` iterates it.",
    "echo"  => "`puts` is the spelling here; it ends the line.",
    # A call in this table is one with no receiver, so the method table's
    # `parseInt` never met `parseInt("3")`.
    "parseInt" => "`.to_i` is the spelling here: `\"3\".to_i`, and it panics on what is not a number.",
    # JavaScript's, Python's and Rust's concurrency words. Each was
    # "undefined method" with nothing after it.
    "await" => "There is no `await`: a task started with `t = g.spawn { fetch }` inside `group do |g|` ... `end` answers with `t.value`, which waits for it (SPEC.md III.4).",
    "async" => "There is no `async`: concurrency is a group, `group do |g|` ... `end`, and each `g.spawn { ... }` in it is a task (SPEC.md III.4).",
  }

  # A method called on a receiver in Crystal's spelling, and
  # what the prelude has instead; `/` only where the receiver is an
  # integer.
  IYI_ARRIVAL_METHOD_HINTS = {
    "not_nil"     => "There is no `not_nil!`: `!` propagates an error here (SPEC.md III.1.7a). Narrow the nil first (`if x`) or give it an answer (`x || default`).",
    "try"         => "There is no `try`: narrow the nil first (`if x = a[0]?`) or give it an answer (`x || default`).",
    "/"           => "Integer division is `//` here (`7 // 2` is 3); `/` is the floats' and answers a `Float64` only for them.",
    "%"           => "`%` on a String is a format string, and it comes with `import std/format` (`printf`, `sprintf` and `String#%`).",
    "gets_to_end" => "`read_all` reads the rest of an IO here; `gets` reads a line.",
    # The spellings other languages give the methods this prelude has. The
    # sentence they drew was the library's size rule — true, and silent
    # about the name three characters away.
    "length" => "`size` is the spelling here: `xs.size`, `s.size`.",
    "filter" => "`select` is the spelling here: `xs.select { |x| x > 1 }`.",
    "append" => "`<<` appends here: `xs << 2`, and it answers the collection.",
    "push"   => "`<<` appends here: `xs << 2`, and it answers the collection.",
    # Base64's names in the other library, for what this one calls plainly:
    # `encode` already writes no line breaks, and `decode` answers text.
    "strict_encode" => "`Base64.encode` writes no line breaks here - it is the other library's `strict_encode` (`import std/base64`).",
    "strict_decode" => "`Base64.decode` is the one decoder here, and it refuses what `strict_decode` refuses (`import std/base64`).",
    "decode_string" => "`Base64.decode` answers a String here - the other library's `decode_string` (`import std/base64`).",
    "toString"      => "`to_s` is the spelling here: `1.to_s`.",
    "parseInt"      => "`to_i` is the spelling here: `\"1\".to_i`, and it panics on what is not a number.",
    # More of them, each of which drew the size rule and `iyi build
    # --crystal`: the method is here under another name, and no other
    # library is what the reader needs. `get`, `join` and `await` are
    # read only where the receiver is a Hash or a task (`raise_undefined_method`).
    "len"         => "`size` is the spelling here: `xs.size`, `s.size`.",
    "to_string"   => "`to_s` is the spelling here: `1.to_s`.",
    "unwrap"      => "There is no `unwrap`: `.or_panic` takes the value out of a union with an error member, `.or(default)` gives the error an answer, and a nil is narrowed (`if x`) or given an answer (`x || default`).",
    "unwrap_or"   => "There is no `unwrap_or`: `.or(default)` gives an error member an answer, and `x || default` gives a nil one.",
    "contains"    => "`includes?` is the spelling here: `xs.includes?(2)`, `s.includes?(\"a\")`.",
    "contains?"   => "`includes?` is the spelling here: `xs.includes?(2)`, `s.includes?(\"a\")`.",
    "trim"        => "`strip` is the spelling here: `s.strip`.",
    "upper"       => "`upcase` is the spelling here: `s.upcase`.",
    "lower"       => "`downcase` is the spelling here: `s.downcase`.",
    "toUpperCase" => "`upcase` is the spelling here: `s.upcase`.",
    "toLowerCase" => "`downcase` is the spelling here: `s.downcase`.",
    "clone"       => "`dup` is the copy here: `ys = xs.dup`.",
    "iter"        => "There is no `iter`: a collection takes the block itself, `xs.map { |x| x * 2 }`.",
    "get"         => "`h[key]?` is the lookup here: it answers nil for a missing key, and `h[key]` panics on one.",
    "join"        => "`t.value` waits for a task and answers what its block did (SPEC.md III.4).",
    "await"       => "`t.value` waits for a task and answers what its block did (SPEC.md III.4); there is no `await`.",
    # `Array#sum` asks the element type for its zero, because an empty
    # array has no element to ask. A type that is not a number has none,
    # and the sentence a person is missing is what to use instead.
    "zero" => "A sum starts from the type's zero, and only numbers have one (`Int32.zero`). Strings are put together with `join`, and anything else with `reduce`.",
  }

  # A top-level call whose argument arrived in Crystal's unit: the type
  # it arrived as, and what the call takes.
  IYI_ARRIVAL_ARGUMENT_HINTS = {
    "sleep" => {"Float64", "`sleep` takes milliseconds, an `Int32`: `sleep 100` is a tenth of a second."},
  }
end

class Iyi::Call
  # :nodoc:
  MAX_RENDERED_OVERLOADS = 20

  def raise_matches_not_found(owner, def_name, arg_types, named_args_types, matches = nil, with_autocast = false, number_autocast = true)
    obj = @obj
    with_scope = @with_scope

    # Special case: Foo+.class#new
    if owner.is_a?(VirtualMetaclassType) && def_name == "new"
      raise_matches_not_found_for_virtual_metaclass_new owner
    end

    if super?
      defs = owner.lookup_defs_without_parents(def_name)
    else
      defs = owner.lookup_defs(def_name)
    end

    # Also consider private top-level defs
    if owner.is_a?(Program)
      location = self.location
      if location && (filename = location.original_read_from)
        private_defs = owner.file_module?(filename).try &.lookup_defs(def_name)
        defs.concat(private_defs) if private_defs
      end
    end

    # Another special case: `new` and `initialize` are only looked up one level,
    # so we must find the first one defined.
    new_owner = owner
    while defs.empty? && def_name.in?("initialize", "new")
      new_owner = new_owner.superclass
      if new_owner
        defs = new_owner.lookup_defs(def_name)
      else
        defs = [] of Def
        break
      end
    end

    # Also check with scope
    if with_scope
      defs.concat with_scope.lookup_defs(def_name)
    end

    # Check if it's the case of an abstract def
    check_abstract_def_error(owner, matches, defs, def_name)

    # Check if this is a `foo` call and we actually find it in the Program
    if !obj && defs.empty?
      program_defs = program.lookup_defs(def_name)
      unless program_defs.empty?
        defs = program_defs
        owner = program
      end
    end

    if defs.empty?
      raise_undefined_method(owner, def_name, obj)
    end

    # iyi: `g.spawn(serial: true)`, named by what it is now.
    iyi_raise_retired_placement(owner, def_name)

    # If we made a lookup without the special rule for literals,
    # and we have literals in the call, try again with that special rule.
    if !with_autocast && (args.any?(&.supports_autocast? number_autocast) ||
       named_args.try &.any? &.value.supports_autocast? number_autocast)
      ::raise RetryLookupWithLiterals.new
    end

    # If it's on an initialize method and there's a similar method name, it's probably a typo
    if def_name.in?("initialize", "new") && (similar_def = owner.instance_type.lookup_similar_def("initialize", self.args.size, block))
      inner_msg = colorize("do you maybe have a typo in this '#{similar_def.name}' method?").yellow.bold.to_s
      inner_exception = TypeException.for_node(similar_def, inner_msg)
    end

    # Check why each def can't be called with this Call (what's the error?)
    call_errors = defs.map do |a_def|
      compute_call_error_reason(owner, a_def, arg_types, named_args_types)
    end

    check_block_mismatch(call_errors, owner, def_name)
    call_errors.reject!(BlockMismatch)

    check_missing_named_arguments(call_errors, owner, defs, arg_types, inner_exception)
    check_extra_named_arguments(call_errors, owner, defs, arg_types, inner_exception)
    check_arguments_already_specified(call_errors, owner, defs, arg_types, inner_exception)
    check_wrong_number_of_arguments(call_errors, owner, defs, def_name, arg_types, named_args_types, inner_exception)
    check_extra_types_arguments_mismatch(call_errors, owner, defs, def_name, arg_types, named_args_types, inner_exception)
    check_arguments_type_mismatch(call_errors, owner, defs, def_name, arg_types, named_args_types, inner_exception)

    if args.size == 1 && args.first.type.includes_type?(program.nil)
      owner_trace = args.first.find_owner_trace(program, program.nil)
    else
      owner_trace = inner_exception
    end

    message = String.build do |msg|
      no_overload_matches_message(msg, full_name(owner, def_name), defs, args, arg_types, named_args_types)

      msg << "Overloads are:"
      append_matches(defs, arg_types, msg)

      if matches
        cover = matches.cover
        if cover.is_a?(Cover)
          missing = cover.missing

          uniq_arg_names = defs.map(&.args.map(&.name)).uniq!
          uniq_arg_names = uniq_arg_names.size == 1 ? uniq_arg_names.first : nil
          unless missing.empty?
            msg << "\nCouldn't find overloads for these types:"

            missing.first(MAX_RENDERED_OVERLOADS).each do |missing_types|
              if uniq_arg_names
                signature_names = missing_types.map_with_index do |missing_type, i|
                  if i >= arg_types.size && (named_arg = named_args_types.try &.[i - arg_types.size]?)
                    "#{named_arg.name} : #{missing_type}"
                  else
                    "#{uniq_arg_names[i]? || "_"} : #{missing_type}"
                  end
                end
                signature_args = signature_names.join ", "
              else
                signature_args = missing_types.join ", "
              end
              msg << "\n - #{full_name(owner, def_name)}(#{signature_args}"
              msg << ", &block" if block
              msg << ')'
            end

            if missing.size > MAX_RENDERED_OVERLOADS
              msg << "\nAnd #{missing.size - MAX_RENDERED_OVERLOADS} more..."
            end
          end
        end
      end
    end

    raise message, owner_trace
  end

  private def check_block_mismatch(call_errors, owner, def_name)
    return unless call_errors.all?(BlockMismatch)

    error_message =
      if block
        "'#{full_name(owner, def_name)}' is not expected to be invoked with a block, but a block was given"
      else
        "'#{full_name(owner, def_name)}' is expected to be invoked with a block, but no block was given"
      end

    # iyi: where Crystal passes a block to the same name, this library
    # pairs the method with a `_by` sibling — `sum` and `sum_by`, `min`
    # and `min_by`. Somebody who wrote the block is one word away, and
    # the pair is asked for rather than listed: a `_by` on this very
    # receiver is the answer, and a table would go stale.
    if block && !def_name.ends_with?("_by")
      paired = "#{def_name}_by"
      unless owner.lookup_defs(paired).empty?
        error_message += "\n\n`#{paired}` is the block form: this library " \
                         "spells \"the same question, answered per element\" " \
                         "with `_by` rather than with an overload (SPEC.md III.1.7a)"
      end
    end

    raise error_message
  end

  private def check_missing_named_arguments(call_errors, owner, defs, arg_types, inner_exception)
    gather_names_in_all_overloads(call_errors, MissingNamedArguments) do |call_errors, names|
      raise_no_overload_matches(self, defs, arg_types, inner_exception) do |str|
        if names.size == 1
          str << "missing argument: #{names.first}"
        else
          str << "missing arguments: #{names.join ", "}"
        end
      end
    end
  end

  private def check_extra_named_arguments(call_errors, owner, defs, arg_types, inner_exception)
    gather_names_in_all_overloads(call_errors, ExtraNamedArguments) do |call_errors, names|
      raise_no_overload_matches(self, defs, arg_types, inner_exception) do |str|
        quoted_names = names.map { |name| "'#{name}'" }

        if quoted_names.size == 1
          str << "no parameter named #{quoted_names.first}"
        else
          str << "no parameters named #{quoted_names.join ", "}"
        end

        # Show did you mean for the simplest case for now
        if names.size == 1 && call_errors.size == 1
          extra_name = names.first
          name_index = call_errors.first.names.index!(extra_name)
          similar_name = call_errors.first.similar_names[name_index]
          if similar_name
            str.puts
            str << "Did you mean '#{similar_name}'?"
          end
        end
      end
    end
  end

  private def check_arguments_already_specified(call_errors, owner, defs, arg_types, inner_exception)
    gather_names_in_all_overloads(call_errors, ArgumentsAlreadySpecified) do |call_errors, names|
      raise_no_overload_matches(self, defs, arg_types, inner_exception) do |str|
        quoted_names = names.map { |name| "'#{name}'" }

        if quoted_names.size == 1
          str << "argument for parameter #{quoted_names.first} already specified"
        else
          str << "arguments for parameters #{quoted_names.join ", "} already specified"
        end
      end
    end
  end

  private def gather_names_in_all_overloads(call_errors, error_type : T.class, &) forall T
    return unless call_errors.all?(T)

    call_errors = call_errors.map &.as(T)
    all_names = call_errors.flat_map(&.names).uniq!
    names_in_all_overloads = all_names.select do |missing_name|
      call_errors.all? &.names.includes?(missing_name)
    end
    unless names_in_all_overloads.empty?
      yield call_errors, names_in_all_overloads
    end
  end

  private def check_wrong_number_of_arguments(call_errors, owner, defs, def_name, arg_types, named_args_types, inner_exception)
    return unless call_errors.all?(WrongNumberOfArguments)

    raise_matches_not_found_named_args(owner, def_name, defs, arg_types, named_args_types, inner_exception)
  end

  private def check_extra_types_arguments_mismatch(call_errors, owner, defs, def_name, arg_types, named_args_types, inner_exception)
    call_errors = call_errors.select(ArgumentsTypeMismatch)
    return if call_errors.empty?

    call_errors = call_errors.map &.as(ArgumentsTypeMismatch)
    argument_type_mismatches = call_errors.flat_map(&.errors)

    argument_type_mismatches.select!(&.extra_types)
    return if argument_type_mismatches.empty?

    argument_type_mismatches.each do |target_error|
      index_or_name = target_error.index_or_name

      mismatches = argument_type_mismatches.select(&.index_or_name.==(index_or_name))
      expected_types = mismatches.map(&.expected_type).uniq!
      actual_type = mismatches.first.actual_type

      actual_types =
        if actual_type.is_a?(UnionType)
          actual_type.union_types
        else
          [actual_type] of Type
        end

      # It could happen that a type that's missing in one overload is actually
      # covered in another overload, and eventually all overloads are covered
      if expected_types.to_set == actual_types.to_set
        expected_types = [target_error.expected_type]
      end

      raise_argument_type_mismatch(index_or_name, actual_type, expected_types.sort_by!(&.to_s), owner, defs, def_name, arg_types, inner_exception)
    end
  end

  private def check_arguments_type_mismatch(call_errors, owner, defs, def_name, arg_types, named_args_types, inner_exception)
    call_errors = call_errors.select(ArgumentsTypeMismatch)
    return if call_errors.empty?

    call_errors = call_errors.map &.as(ArgumentsTypeMismatch)
    argument_type_mismatches = call_errors.flat_map(&.errors)

    all_indexes_or_names = argument_type_mismatches.map(&.index_or_name).uniq!
    indexes_or_names_in_all_overloads = all_indexes_or_names.select do |index_or_name|
      call_errors.all? &.errors.any? &.index_or_name.==(index_or_name)
    end

    return if indexes_or_names_in_all_overloads.empty?

    # Only show the first error. We'll still list all overloads.
    index_or_name = indexes_or_names_in_all_overloads.first

    mismatches = argument_type_mismatches.select(&.index_or_name.==(index_or_name))
    expected_types = mismatches.map(&.expected_type).uniq!.sort_by!(&.to_s)
    actual_type = mismatches.first.actual_type

    raise_argument_type_mismatch(index_or_name, actual_type, expected_types, owner, defs, def_name, arg_types, inner_exception)
  end

  private def raise_argument_type_mismatch(index_or_name, actual_type, expected_types, owner, defs, def_name, arg_types, inner_exception)
    arg =
      case index_or_name
      in Int32
        args[index_or_name]?
      in String
        named_args.try &.find(&.name.==(index_or_name))
      end

    enum_types = expected_types.select(EnumType)
    if actual_type.is_a?(SymbolType) && enum_types.size == 1
      enum_type = enum_types.first

      if arg.is_a?(SymbolLiteral)
        symbol = arg.value
      elsif arg.is_a?(NamedArgument) && (named_arg_value = arg.value).is_a?(SymbolLiteral)
        symbol = named_arg_value.value
      end
    end

    # iyi: a one-character string where a `Char` is wanted is the guess
    # every arrival from another language or a model makes about `index`
    # and `chomp` — the prelude takes a `Char` and there is exactly
    # one right spelling. Say it, and hand it over as an edit spanning the
    # literal, so `iyi fix` and the editor's quickfix apply it without a
    # round (AI_FIRST.md §5, the fourth run). The other direction is the
    # same guess learned from it: `xs.join(',')` and `s.includes?('a')`
    # were "expected argument #1 ... to be String, not Char" and no edit.
    char_fix = nil
    char_span = nil
    sole = expected_types.first if expected_types.size == 1
    if arg.is_a?(StringLiteral) && arg.value.size == 1 && sole.is_a?(CharType)
      char_fix = arg.value[0].inspect
    elsif arg.is_a?(CharLiteral) && sole && sole == program.string
      char_fix = arg.value.to_s.inspect
    end
    if char_fix && arg && (from = arg.location) && (to = arg.end_location) && from.line_number == to.line_number
      char_span = to.column_number - from.column_number + 1
    end

    raise_no_overload_matches(arg || self, defs, arg_types, inner_exception, suggestion: char_span ? char_fix : nil, size: char_span) do |str|
      argument_description =
        case index_or_name
        in Int32
          "##{index_or_name + 1}"
        in String
          "'#{index_or_name}'"
        end

      if symbol && enum_type
        str << "expected argument #{argument_description} to '#{full_name(owner, def_name)}' to match a member of enum #{enum_type}."
        str.puts
        str.puts

        options = enum_type.types.map(&.[1].name.underscore)
        similar_name = Levenshtein.find(symbol.underscore, options)
        if similar_name
          str << "Did you mean :#{similar_name}?"
        elsif options.size <= 10
          str << "Options are: "
          to_sentence(str, options.map { |o| ":#{o}" }, " and ")
        end
      else
        str << "expected argument #{argument_description} to '#{full_name(owner, def_name)}' to be "
        to_sentence(str, expected_types, " or ")
        str << ", not #{actual_type.devirtualize}"

        if char_fix && arg.is_a?(CharLiteral)
          str.puts
          str.puts
          str << "Did you mean #{char_fix}? `#{def_name}` takes a `String`, written in double quotes; "
          str << "single quotes make a `Char`"
        elsif char_fix
          str.puts
          str.puts
          str << "Did you mean #{char_fix}? A one-character string is still a "
          str << "`String`; `#{def_name}` takes a `Char`, written in single quotes"
        end

        # iyi: the overload the call wanted may be a std module's: the
        # prelude's `chomp` takes a `Char` and `std/text`'s a `String`.
        if obj && !named_args && iyi_prelude_type?(owner) && (reach = iyi_std_method_hint(program, def_name, owner, args.size))
          str.puts
          str.puts
          str << reach
        end

        # iyi: a trait is not a class, so "not Dog" is the whole answer only if
        # the reader already knows that the way to satisfy it is an `impl`
        # written somewhere specific. R-3 says where: with the trait, or with
        # the type. Nowhere else, and the message names both.
        if wanted = expected_types.find { |type| type.is_a?(Type) && type.trait? }
          actual = actual_type.devirtualize
          str.puts
          str.puts
          if actual.is_a?(UnionType)
            iyi_union_lacks_trait(str, actual, wanted.as(Type), arg)
          else
            str << "`#{actual}` does not implement `#{wanted}`. Write "
            str << "`impl #{wanted} for #{actual}` in the module that declares "
            str << "`#{wanted}` or in the one that declares `#{actual}` — R-3 "
            str << "allows those two and no others (SPEC.md IV.4)"
          end
        end

        # iyi: a unit somebody arriving from Crystal has otherwise
        # (`IYI_ARRIVAL_ARGUMENT_HINTS`).
        if owner.is_a?(Program) && (hint = Iyi::IYI_ARRIVAL_ARGUMENT_HINTS[def_name]?) && actual_type.devirtualize.to_s == hint[0]
          str.puts
          str.puts
          str << hint[1]
        end
      end
    end
  end

  private def to_sentence(str : IO, elements : Array, last_connector : String)
    elements.each_with_index do |element, i|
      if i == elements.size - 1 && elements.size > 1
        str << last_connector
      elsif i > 0
        str << ", "
      end
      str << element
    end
  end

  # iyi: a union implements a trait when every member does, and an impl for
  # the union itself is refused (SPEC.md II.1), so the advice names the
  # members. It used to be "Write `impl Show for (Int32 | Nil)`", which the
  # next build answered with "can't implement a trait for (Int32 | Nil),
  # it's a union". A nil is the usual missing member, and there the answer
  # is mostly the narrowing, not an impl.
  private def iyi_union_lacks_trait(str : IO, actual : UnionType, wanted : Type, arg : ASTNode?) : Nil
    lacking = actual.union_types.map(&.devirtualize).reject(&.implements?(wanted)).uniq!
    str << "`#{actual}` does not implement `#{wanted}`: a union implements a trait when every member does"
    if lacking.empty?
      str << " (SPEC.md II.1)"
      return
    end
    str << ", and "
    to_sentence(str, lacking.map { |type| "`#{type}`" }, " and ")
    str << (lacking.size == 1 ? " does not" : " do not")
    str << " (SPEC.md II.1). "
    if lacking.size == 1 && lacking.first.nil_type?
      value = arg.is_a?(Var) ? arg.name : nil
      if value
        str << "#{value} can be nil here: narrow it first (`if #{value}`) or give the nil an answer (`#{value} || default`)"
      else
        str << "Narrow the nil first (`if value = ...`) or give it an answer (`... || default`)"
      end
      str << "; a nil with an answer of its own is `impl #{wanted} for Nil`, in the module that declares `#{wanted}`"
    else
      str << "A union's impl is not writable; write "
      to_sentence(str, lacking.map { |type| "`impl #{wanted} for #{type}`" }, " and ")
      str << ", each in the module that declares `#{wanted}` or in the one that declares the member — R-3 "
      str << "allows those two and no others (SPEC.md IV.4)"
    end
  end

  private def raise_no_overload_matches(node, defs, arg_types, inner_exception, suggestion : String? = nil, size : Int32? = nil, &)
    error_message = String.build do |str|
      yield str

      str.puts
      str.puts
      str << "Overloads are:"
      append_matches(defs, arg_types, str)
    end

    node.raise(error_message, inner_exception, suggestion: suggestion, size: size)
  end

  record WrongNumberOfArguments
  record MissingNamedArguments, names : Array(String)
  record BlockMismatch
  record ExtraNamedArguments, names : Array(String), similar_names : Array(String?)
  record ArgumentsAlreadySpecified, names : Array(String)
  record ArgumentsTypeMismatch, errors : Array(ArgumentTypeMismatch)
  record ArgumentTypeMismatch,
    index_or_name : (Int32 | String),
    expected_type : Type | ASTNode,
    actual_type : Type,
    extra_types : Array(Type)?

  private def compute_call_error_reason(owner, a_def, arg_types, named_args_types)
    if (block && !a_def.block_arity) || (!block && a_def.block_arity)
      return BlockMismatch.new
    end

    if !named_args_types
      min_size, max_size = a_def.min_max_args_sizes
      unless min_size <= arg_types.size <= max_size
        return WrongNumberOfArguments.new
      end
    end

    missing_named_args = extract_missing_named_args(a_def, named_args)
    if missing_named_args
      return MissingNamedArguments.new(missing_named_args)
    end

    arguments_already_specified = [] of String
    extra_named_argument_names = [] of String
    extra_named_argument_similar_names = [] of String?

    named_args_types.try &.each do |named_arg|
      found_index = a_def.args.index { |arg| arg.external_name == named_arg.name }
      if found_index
        min_size = arg_types.size
        if found_index < min_size
          arguments_already_specified << named_arg.name
        end
      elsif !a_def.double_splat
        similar_name = Levenshtein.find(named_arg.name, a_def.args.select(&.default_value).map(&.external_name))

        extra_named_argument_names << named_arg.name
        extra_named_argument_similar_names << similar_name
      end
    end

    unless arguments_already_specified.empty?
      return ArgumentsAlreadySpecified.new(arguments_already_specified)
    end

    unless extra_named_argument_names.empty?
      return ExtraNamedArguments.new(extra_named_argument_names, extra_named_argument_similar_names)
    end

    # For now let's not deal with splats
    return if a_def.splat_index

    a_def_owner = a_def.owner

    # This is the actual instantiated type where the method was instantiated
    instantiated_owner = owner

    owner.ancestors.each do |ancestor|
      if a_def_owner == ancestor
        instantiated_owner = ancestor
        break
      end

      # If the method is defined in a generic uninstantiated type
      # then the method instantiation happens on the instantiated generic
      # type whose generic type is that uninstantiated one.
      if a_def_owner.is_a?(GenericType) &&
         ancestor.is_a?(GenericInstanceType) &&
         ancestor.generic_type == a_def_owner
        instantiated_owner = ancestor
        break
      end
    end

    match_context = MatchContext.new(
      instantiated_type: instantiated_owner,
      defining_type: instantiated_owner,
      def_free_vars: a_def.free_vars,
    )

    arguments_type_mismatch = [] of ArgumentTypeMismatch

    arg_types.each_with_index do |arg_type, i|
      def_arg = a_def.args[i]?
      next unless def_arg

      check_argument_type_mismatch(def_arg, i, arg_type, match_context, arguments_type_mismatch)
    end

    named_args_types.try &.each do |named_arg|
      def_arg = a_def.args.find &.external_name.==(named_arg.name)
      next unless def_arg

      check_argument_type_mismatch(def_arg, named_arg.name, named_arg.type, match_context, arguments_type_mismatch)
    end

    unless arguments_type_mismatch.empty?
      return ArgumentsTypeMismatch.new(arguments_type_mismatch)
    end

    nil
  end

  private def check_argument_type_mismatch(def_arg, index_or_name, arg_type, match_context, arguments_type_mismatch)
    restricted = arg_type.restrict(def_arg, match_context)

    # iyi: a literal, or a number variable, that the parameter takes by a
    # cast is not where the call fails. Its restriction is the cast's type
    # and never its own, so the comparison below called it a partial match:
    # `max(2, x)` with `x : Int64` against `(Float64, Float64)` and
    # `(Float32, Float32)` said "expected argument #1 ... to be Float32 or
    # Float64, not Int32" about the `2` both overloads take, and nothing
    # about the `x` neither does.
    return if restricted && arg_type.is_a?(AutocastType)

    arg_type = arg_type.remove_literal
    return if restricted == arg_type

    expected_type = compute_expected_type(def_arg, match_context)

    extra_types =
      if restricted
        # This was a partial match
        compute_extra_types(arg_type, expected_type)
      else
        # This wasn't a match
        nil
      end

    arguments_type_mismatch << ArgumentTypeMismatch.new(
      index_or_name: index_or_name,
      expected_type: expected_type,
      actual_type: arg_type.remove_literal,
      extra_types: extra_types,
    )
  end

  private def compute_expected_type(def_arg, match_context)
    expected_type = def_arg.type?
    unless expected_type
      restriction = def_arg.restriction
      if restriction
        expected_type = match_context.instantiated_type.lookup_type?(restriction, free_vars: match_context.bound_free_vars)
      end
    end
    expected_type ||= def_arg.restriction.not_nil!
    expected_type = expected_type.devirtualize if expected_type.is_a?(Type)
    expected_type
  end

  private def compute_extra_types(actual_type, expected_type)
    expected_types =
      if expected_type.is_a?(UnionType)
        expected_type.union_types
      elsif expected_type.is_a?(Type)
        [expected_type] of Type
      else
        return
      end

    actual_types =
      if actual_type.is_a?(UnionType)
        actual_type.union_types
      else
        [actual_type] of Type
      end

    actual_types - expected_types
  end

  private def no_overload_matches_message(io, full_name, defs, args, arg_types, named_args_types)
    if message = single_def_error_message(defs, named_args_types)
      io << message
      io << '\n'
      return
    end

    io << "no overload matches '#{full_name}'"
    unless args.empty?
      io << " with type"
      io << 's' if arg_types.size > 1 || named_args_types
      io << ' '
      arg_types.join(io, ", ")
    end

    if named_args_types
      named_args_types.each do |named_arg|
        io << ", "
        io << named_arg.name
        io << ": "
        io << named_arg.type
      end
    end

    io << '\n'
  end

  # iyi: what "undefined method" means most often in this language.
  #
  # R-2b keeps an imported module's names qualified until the file writes
  # `import X::{...}`, so the commonest way to reach this error is to import
  # a module and call one of its functions the way every other language
  # would. The compiler knows the name, knows which module has it and knows
  # whether it is `pub`; "undefined local variable or method 'polite'" says
  # none of the three.
  #
  # Nothing here fires for a Crystal program: `iyi_unit?` is false for every
  # Crystal module, so the search finds nobody and the message is unchanged.
  # A type the prelude declares: one the compiler itself declares (String,
  # Array, the numbers - no location of their own) or one whose first
  # location is under `src/iyi/`. A class the program declares has its
  # file.
  private def iyi_prelude_type?(owner) : Bool
    return false unless program.iyi_prelude?
    type = owner.is_a?(MetaclassType) ? owner.instance_type : owner
    type = type.generic_type if type.is_a?(GenericInstanceType)
    return false unless type.is_a?(NamedType)
    location = type.locations.try(&.first?)
    return true unless location
    filename = location.read_from
    return false unless filename.is_a?(String)
    # The posix reading, for the platform whose paths are spelled with `\`:
    # `iyi doc` asked the same question the same way and on Windows
    # answered it wrong for every macro-written operator.
    posix = ::Path[filename].to_posix.to_s
    posix.includes?("/src/iyi/") || posix.starts_with?("src/iyi/")
  end

  # iyi: the integer tower is one module's, made by macros over a table of
  # types, so the trait walk below cannot see it: `std/int` gives `UInt32`
  # its arithmetic, every integer `<<`, `>>`, `<=>` and the `to_u32`
  # family. A port that reached for `1_u32 + x` was told the prelude is
  # small by rule and concluded `UInt32` had no methods at all. The names
  # are read off the module's text: a `def`, a `%w(...)` operator list, or
  # a quoted conversion name.
  #
  # The floats are `std/float`'s the same way: `Float32`'s methods and what
  # `Float64` still lacked, unary `-` among it. Without it `1.5_f32.to_f64`
  # was sent to `--crystal` and `-x` on a `Float64` was "wrong number of
  # arguments", neither naming the import. *size* is the arguments the call
  # gave, for that second shape: the module must declare the name with
  # none, or with some, to be the answer. A module the program already
  # loaded is not: its methods are there, so the call is wrong otherwise.
  IYI_STD_NUMBER_MODULES = {
    "int"   => "the module that makes the whole integer tower usable",
    "float" => "the module that makes `Float32` a number and gives `Float64` what the prelude leaves out",
  }

  private def iyi_std_number_hint(program, name : String, owner, size : Int32? = nil) : String?
    module_name =
      case owner.instance_type
      when IntegerType then "int"
      when FloatType   then "float"
      else                  return nil
      end
    loaded = "std/#{module_name}"
    return nil if program.iyi_module_paths.has_value?(loaded) || program.iyi_artifact_modules.has_value?(loaded)
    program.iyi_path.entries.each do |entry|
      path = File.join(entry, "std", "#{module_name}.iyi")
      next unless File.file?(path)
      text = File.read(path)
      return nil unless iyi_std_number_names?(text, name)
      return nil unless size.nil? || iyi_std_number_takes?(text, name, size)
      taking = size.nil? ? "" : " with #{size == 0 ? "no" : size} argument#{size == 1 ? "" : "s"}"
      return "`#{name}`#{taking} on #{owner.instance_type} is in `std/#{module_name}`, " \
             "#{IYI_STD_NUMBER_MODULES[module_name]}: `import std/#{module_name}`."
    end
    nil
  end

  # Whether *text* declares *name* taking no argument (`def - : Float32`, a
  # quoted conversion name) or, for a *size* above zero, taking some (`def
  # name(`, an operator in a `%w(...)` list the template writes binary).
  private def iyi_std_number_takes?(text : String, name : String, size : Int32) : Bool
    if size == 0
      text.includes?("def #{name} :") || text.includes?("\"#{name}\"")
    else
      text.includes?("def #{name}(") || iyi_std_number_listed?(text, name)
    end
  end

  # Whether a number module's *text* declares *name*: a `def`, an operator in a
  # `%w(...)` list, or a quoted conversion name - and the two families
  # written from those by a prefix in the template, `def &{{ op.id }}` for
  # the wrapping `&+ &- &*` and `def unsafe_{{ conv[0].id }}` for the
  # unchecked conversions. Without the prefixes, `x &* 33_u32` on a
  # `UInt32` - a checksum's first line - was told the prelude is small by
  # rule, and a port concluded `UInt32` had no methods at all.
  private def iyi_std_number_names?(text : String, name : String) : Bool
    return true if text.includes?("def #{name}(") || text.includes?("def #{name} ") || text.includes?("\"#{name}\"")
    return true if iyi_std_number_listed?(text, name)
    if name.size > 1 && name.starts_with?('&') && text.includes?("def &{{")
      return true if iyi_std_number_listed?(text, name[1..])
    end
    if name.starts_with?("unsafe_") && text.includes?("def unsafe_{{")
      return true if text.includes?("\"#{name.lchop("unsafe_")}\"")
    end
    false
  end

  private def iyi_std_number_listed?(text : String, name : String) : Bool
    text.each_line.any? do |line|
      line.includes?("%w(") && line.split("%w(", 2)[1].split(')', 2)[0].split(' ').includes?(name)
    end
  end

  # The `std/<module>` that would put `name` on this receiver, and how.
  #
  # "undefined method 'tally' for Array(Int32)" is true and useless when
  # `import std/enumerable` is the whole answer: std implements
  # `Enumerable` for the prelude's collections (R-3 lets the module that
  # owns the trait say so), and the method the person asked for is one
  # line away. The prelude-is-small note that used to be printed here
  # sent them to `iyi doc` or to `--crystal` for something the library
  # already has.
  #
  # Read off the search path the way an import is resolved, on the error
  # path only, and by walking strings rather than a `Regex`: the
  # compiler links no pcre2 (SPEC.md III.9).
  #
  # A class-side receiver is answered by a `def self.name` and by no trait:
  # `String.to_i64` was told `std/text` puts it on this receiver, which
  # gives `String` values a `to_i64` and the class none. *size*, when given,
  # is how many arguments a call passed to a name the receiver has, and only
  # a std `def name` that takes that many is named: with the one-argument
  # `split` in the prelude, `"a,b".split(",", 2)` was "wrong number of
  # arguments" and nothing said `std/text` has the one with a limit (#319).
  private def iyi_std_method_hint(program, name : String, owner, size : Int32? = nil) : String?
    class_side = owner.is_a?(MetaclassType)
    bare = owner.instance_type.to_s.split('(').first
    return nil if bare.empty?

    reopening = [] of String
    program.iyi_path.entries.each do |entry|
      dir = File.join(entry, "std")
      next unless Dir.exists?(dir)
      # Sorted, so the modules are named in the same order on every machine.
      files = Dir.children(dir).select(&.ends_with?(".iyi")).sort!
      files.each do |file|
        path = File.join(dir, file)
        next unless File.file?(path)
        text = File.read(path)
        written = "std/#{file.rchop(".iyi")}"
        if !class_side && !size && (implemented = iyi_std_trait_with_method(text, name, bare))
          return "`#{written}` implements `#{implemented}` for #{bare} and that is where " \
                 "`#{name}` is: `import #{written}` puts it on this receiver " \
                 "(SPEC.md R-3)."
        end
        reopening << written if iyi_std_reopen_with_method?(text, name, bare, class_side, size) && !reopening.includes?(written)
      end
      break unless reopening.empty?
    end
    what = class_side ? "`#{bare}.#{name}`" : "`#{name}` to #{bare}"
    what += " taking #{size} argument#{size == 1 ? "" : "s"}" if size
    case reopening.size
    when 0
      nil
    when 1
      "`#{reopening[0]}` adds #{what}: `import #{reopening[0]}` puts it on this receiver."
    else
      # `gsub` on String is `std/text`'s for a string or a character and
      # `std/regex`'s for a pattern: both are named, since which one fits
      # is the arguments' question.
      named = reopening[0..-2].map { |m| "`#{m}`" }.join(", ") + " and `#{reopening[-1]}`"
      "#{named} each add #{what}, for different arguments: `import` the one whose `#{name}` takes these."
    end
  end

  # Whether *text* reopens *bare* at the top level - `class ::String`,
  # `struct ::Char`, `class ::Array(T)` - with a `def name` in the
  # reopening (`def self.name` for *class_side*), taking *size* arguments
  # when that is given: how `std/text` gives `String` its `gsub`. The trait
  # walk above cannot see it, and `"s".gsub(...)` without the import was
  # told the prelude is small by rule.
  private def iyi_std_reopen_with_method?(text : String, name : String, bare : String, class_side : Bool, size : Int32?) : Bool
    inside = false
    lead = class_side ? "def self." : "def "
    text.each_line do |line|
      if line.starts_with?("class ::") || line.starts_with?("struct ::")
        reopened = line.split("::", 2)[1].split('(').first.split(' ').first.strip
        inside = reopened == bare
        next
      end
      if line.starts_with?("end")
        inside = false
        next
      end
      next unless inside
      stripped = line.lstrip
      next unless stripped.starts_with?(lead)
      rest = stripped[lead.size..]
      next unless rest.starts_with?(name)
      after = rest[name.size]?
      next unless after.nil? || !(after.alphanumeric? || after == '_' || after == '?' || after == '!' || after == '=')
      return true if !size || iyi_std_def_takes?(rest[name.size..], size)
    end
    false
  end

  # Whether a std `def`'s parameter list, *params* - the text after its
  # name, on the `def` line - takes *size* positional arguments: each
  # parameter without a default is required, a splat takes any number
  # more, and a block parameter is no argument.
  private def iyi_std_def_takes?(params : String, size : Int32) : Bool
    return size == 0 unless params.starts_with?('(')
    required = 0
    total = 0
    depth = 0
    piece = String::Builder.new
    pieces = [] of String
    params.each_char_with_index do |char, index|
      next if index == 0
      if depth == 0 && (char == ',' || char == ')')
        pieces << piece.to_s.strip
        piece = String::Builder.new
        break if char == ')'
        next
      end
      depth += 1 if char == '('
      depth -= 1 if char == ')'
      piece << char
    end
    pieces.each do |param|
      next if param.empty? || param.starts_with?('&')
      return size >= required if param.starts_with?('*')
      total += 1
      required += 1 unless param.includes?('=')
    end
    required <= size && size <= total
  end

  # The trait in *text* that declares `def name` and is implemented for
  # `bare` in the same file. Both halves have to be there: a trait with
  # the method and no impl for this type would name an import that
  # changes nothing.
  private def iyi_std_trait_with_method(text : String, name : String, bare : String) : String?
    # `trait` is a keyword here, so the name of the thing this walk is
    # tracking cannot be spelled the obvious way.
    enclosing = nil
    found = nil
    text.each_line do |line|
      if line.starts_with?("pub trait ")
        rest = line["pub trait ".size..]
        enclosing = rest.split('(').first.split(' ').first.strip
      elsif line.starts_with?("pub ") || line.starts_with?("class ")
        # A top-level declaration that is not a trait ends the one above.
        enclosing = nil
      end
      next unless enclosing
      stripped = line.lstrip
      next unless stripped.starts_with?("def ")
      rest = stripped["def ".size..]
      next unless rest.starts_with?(name)
      after = rest[name.size]?
      next unless after.nil? || !(after.alphanumeric? || after == '_')
      found = enclosing
      break
    end
    return nil unless declares = found

    # `impl Enumerable for Array(T)` - the line R-3 makes the owning
    # module write.
    text.each_line do |line|
      next unless line.starts_with?("impl ")
      rest = line["impl ".size..]
      next unless rest.starts_with?(declares)
      after_trait = rest[declares.size..]
      index = after_trait.index(" for ")
      next unless index
      target = after_trait[(index + 5)..].strip.split('(').first.split(' ').first
      return declares if target == bare
    end
    nil
  end

  private def iyi_out_of_reach_hint(def_name : String, obj) : String?
    return nil if obj

    exporting = [] of Type
    hiding = [] of Type
    iyi_each_unit(program) do |mod|
      next unless mod.defs.try &.has_key?(def_name)
      (mod.exported_name?(def_name) ? exporting : hiding) << mod
    end

    unless exporting.empty?
      written = exporting.map { |mod| iyi_written_path(mod) }
      qualified = "#{exporting.first}.#{def_name}"
      return "`#{def_name}` is exported by #{written.map { |path| "`#{path}`" }.join(" and ")}, " \
             "and this file has not brought it into scope. Import it by name, " \
             "`import #{written.first}::{#{def_name}}`, or call it as `#{qualified}` " \
             "(SPEC.md R-2b)"
    end

    unless hiding.empty?
      written = iyi_written_path(hiding.first)
      return "`#{written}` declares `#{def_name}` and does not mark it `pub`, " \
             "so it is the module's own and no other module can reach it " \
             "(SPEC.md R-2)"
    end

    nil
  end

  # iyi: `GC.collect` after `import std/gc`: the bare import keeps the
  # module's names qualified (SPEC.md R-2b), so `GC` is the prelude's own
  # `GC` - which has no `collect` - and the error went on to the prelude's
  # size rule and `--crystal`, while the module the file imported exports a
  # `GC` that has it. The same R-2b answer `iyi_out_of_reach_hint` gives a
  # function, for a type the prelude also declares.
  private def iyi_shadowed_type_hint(def_name : String, owner, obj) : String?
    return nil unless owner.is_a?(MetaclassType) && obj.is_a?(Path) && obj.names.size == 1
    name = obj.names.first
    exporting = [] of ModuleType
    iyi_each_unit(program) do |mod|
      next unless mod.exported_name?(name)
      type = mod.types?.try &.[name]?
      exporting << mod if type && !type.same?(owner.instance_type) && !type.metaclass.lookup_defs(def_name).empty?
    end
    return nil if exporting.empty?
    written = exporting.map { |mod| iyi_written_path(mod) }
    "`#{name}` here is the prelude's, and #{written.map { |path| "`#{path}`" }.join(" and ")} " \
    "exports a `#{name}` that has `#{def_name}`, which this file has not brought into scope. " \
    "Import it by name, `import #{written.first}::{#{name}}`, or write it as " \
    "`#{exporting.first}::#{name}` (SPEC.md R-2b)"
  end

  # iyi: `class String` in `module app/main` declares `App::Main::String`, a
  # type of the module's own, and `String` in that file means it from then
  # on. Measured before: `upcase + "!"` in its `def shout` was "undefined
  # local variable or method 'upcase' for App::Main::String", `self * 2`
  # in a `struct Int32` was "undefined method '*' for App::Main::Int32",
  # and a `struct Thing` beside `import app/util::*` was "undefined local
  # variable or method 'n' for Thing": each named a type the program did
  # not know it had declared. Said where one of two types with one name
  # has the method and the other is the receiver, and only of a type that
  # declares no instance variable - a reopen's shape, not a type's.
  private def iyi_shadowing_type_hint(def_name : String, owner) : String?
    meta = owner.is_a?(MetaclassType)
    type = meta ? owner.instance_type : owner
    return nil unless type.is_a?(NamedType)
    has = ->(other : Type) { !other.same?(type) && !(meta ? other.metaclass : other).lookup_defs(def_name).empty? }
    # Declared in a file of the program's: the compiler's own types and the
    # macro-made integers have no such file, the library's are under it.
    declared = ->(other : Type) do
      file = other.locations.try(&.first?).try(&.read_from)
      file.is_a?(String) && !Iyi.library_source?(file)
    end
    others = [] of Type
    program.types[type.name]?.try { |other| others << other }
    iyi_each_unit(program) { |mod| mod.types?.try(&.[type.name]?).try { |other| others << other } }
    if declared.call(type)
      shadow = type
      shadowed = others.find { |other| has.call(other) }
    else
      shadow = others.find { |other| has.call(other) && declared.call(other) }
      shadowed = type
    end
    return nil unless shadow.is_a?(InstanceVarContainer) && shadowed && shadow.all_instance_vars.empty?
    return nil unless (location = shadow.locations.try(&.first?)) && (file = location.read_from).is_a?(String)
    top = shadowed.namespace.is_a?(Program)
    shown = top ? "::#{type.name}" : shadowed.to_s
    add = if top
            "A method is added to `#{shown}` with `#{shadow.type_desc} #{shown}`"
          else
            "Another module's type is closed (SPEC.md R-3): a method for it is a `def` taking one, " \
            "or a trait of this module's with `impl Trait for #{type.name}`"
          end
    "`#{shadow}` is a new type, declared at #{::Path[file].basename}:#{location.line_number}, that shadows " \
    "`#{shown}`, and `#{def_name}` is on `#{shadow.same?(type) ? shown : shadow}`. #{add}."
  end

  # The written form of a unit's path: `App::Greeter` is `app/greeter`, which
  # is what an import is spelled with and what the file is called.
  private def iyi_written_path(type : Type) : String
    type.to_s.split("::").map(&.underscore).join('/')
  end

  private def iyi_each_unit(type, &block : ModuleType ->) : Nil
    type.types?.try &.each_value do |nested|
      block.call(nested) if nested.is_a?(ModuleType) && nested.iyi_unit?
      iyi_each_unit(nested, &block)
    end
  end

  # iyi: `sorted` for `sort`, `reversed` for `reverse`, `sorted_by` for
  # `sort_by` — the participle this library uses where Crystal's library
  # uses the plain verb, inflected on the verb, the first word of the name.
  #
  # Asked of the type rather than of a list, so it answers for whatever the
  # library grows next and stays quiet for a name nobody spelled that way.
  private def iyi_participle_for(def_name : String, owner) : String?
    return nil if def_name.ends_with?('=') || def_name.ends_with?('?')

    verb, sep, rest = def_name.partition('_')
    return nil if verb.empty?
    tail = sep + rest
    # `sorted`, `reversed`, `mapped`: the three ways English spells the
    # participle of a short verb.
    last = verb[-1]
    {"#{verb}ed#{tail}", "#{verb}d#{tail}", "#{verb}#{last}ed#{tail}"}.each do |candidate|
      next if candidate == def_name
      return candidate if owner.lookup_defs(candidate).any?(&.visibility.public?)
    end

    nil
  end

  # iyi: `sort_in_place` for `a.sort!`. The `!` was written attached, and in
  # the other library that is the mutating `sort!`: offered the participle,
  # the call became `a.sorted` and `a` stayed unsorted. Both spellings the
  # library has are asked: `sort_in_place_by` and `sort_by_in_place`.
  private def iyi_in_place_for(def_name : String, owner) : String?
    verb, sep, rest = def_name.partition('_')
    {"#{def_name}_in_place", "#{verb}_in_place#{sep}#{rest}"}.find do |candidate|
      owner.lookup_defs(candidate).any?(&.visibility.public?)
    end
  end

  # Every name the scope's imports brought into unqualified reach,
  # Levenshtein'd. `import m::{add}` contributes its selection;
  # `import m::*` contributes the module's exported names. The walk is
  # the same namespace climb the call's own lookup performs (call.cr's
  # outward walk), seeded the same way: `owner.instance_type`, because the
  # owner of code in a module body is the metaclass and the directive was
  # recorded on the module itself.
  IYI_PSEUDO_METHODS = %w(is_a? nil? responds_to? as as? or_panic or)

  private def lookup_similar_using_name(owner, def_name : String) : String?
    candidates = [] of String
    scope_type = owner.instance_type
    while scope_type
      # The unit's own functions are in scope for the types declared in it
      # - `shout(...)` inside `impl Greet for User` reaches the module's
      # `def shout` - so they are candidates for a call inside one of its
      # types too; `shut` went unsuggested while `shout` sat in the file.
      if scope_type.is_a?(ModuleType) && scope_type.iyi_unit?
        scope_type.defs.try &.each_key { |name| candidates << name }
      end
      if used = scope_type.using_modules?
        used.each do |using_module|
          if names = using_module.names
            candidates.concat(names)
          elsif exported = using_module.type.as?(ModuleType).try(&.exported_names)
            candidates.concat(exported)
          end
        end
      end
      break if scope_type == program
      scope_type = scope_type.is_a?(NamedType) ? scope_type.namespace : nil
    end
    candidates.uniq!
    candidates.delete(def_name)
    return nil if candidates.empty?
    Levenshtein.find(def_name, candidates)
  end

  # iyi: the `IYI_ARRIVAL_METHOD_HINTS` entry a method name is met with.
  # `xs.lenght` misspells another language's name, and is as far from
  # `size` as `length` is, so a long name near a long key is read as that
  # key. The names other types have for something else are kept to the
  # receiver that has the answer: `get` to a type with `[]?`, `clone` to
  # one with `dup`, `join` and `await` to a task.
  private def iyi_arrival_method_key(def_name : String, owner : Type) : String?
    hints = Iyi::IYI_ARRIVAL_METHOD_HINTS
    key = def_name if hints.has_key?(def_name)
    if !key && def_name.size >= 5
      key = Levenshtein.find(def_name, hints.keys.select { |name| name.size >= 5 && name[0].ascii_letter? })
    end
    case key
    when "get"           then key if owner.has_def?("[]?")
    when "clone"         then key if owner.has_def?("dup")
    when "join", "await" then key if owner.to_s.starts_with?("IyiTask(")
    else                      key
    end
  end

  # iyi: the receiver as a hint can write it in code: its own source when
  # that is one short line. The nil hint said `the receiver` for anything
  # but a variable, inside code spans: "(`if value = the receiver`)".
  private def iyi_receiver_code(obj : ASTNode) : String?
    text = obj.to_s
    text unless text.includes?('\n') || text.size > 60
  end

  private def iyi_nil_receiver_hint(obj : ASTNode, def_name : String) : String
    String.build do |str|
      case def_name
      when "try"     then str << "There is no `try`. "
      when "not_nil" then str << "There is no `not_nil!`: `!` propagates an error here (SPEC.md III.1.7a). "
      end
      receiver = iyi_receiver_code(obj)
      if obj.is_a?(Var)
        str << receiver << " can be nil here: narrow it first (`if " << receiver << "`) or give the nil an answer (`" << receiver << " || default`)"
      elsif obj.is_a?(InstanceVar)
        str << receiver << " can be nil here: narrow it first (`if value = " << receiver << "`) or give the nil an answer (`" << receiver << " || default`)"
      elsif receiver.nil?
        str << "The receiver can be nil here: bind it to a variable and narrow that (`if value = ...`), or give the nil an answer with `||`"
      elsif obj.is_a?(Call)
        # `if name(1)` and then `name(1).upcase` narrows nothing: the
        # second `name(1)` is another call, with another answer.
        str << '`' << receiver << "` can be nil here, and a call is made again each time it is written, so `if " << receiver << "` narrows nothing: "
        str << "bind it and narrow the variable (`if value = " << receiver << "`, then use `value`) or give the nil an answer (`" << receiver << " || default`)"
      else
        str << '`' << receiver << "` can be nil here: narrow it first (`if value = " << receiver << "`) or give the nil an answer (`" << receiver << " || default`)"
      end
    end
  end

  # iyi: a method missing on an error member of the receiver's union: the
  # value was used as though it could not fail. `ch.receive + 1` was sent
  # to the prelude's size rule and `iyi build --crystal`, and a `T | E` of
  # the program's own had no hint at all.
  private def iyi_error_receiver_hint(obj : ASTNode, union : UnionType) : String
    errors, values = union.union_types.partition(&.error?)
    receiver = iyi_receiver_code(obj)
    String.build do |str|
      str << (receiver ? "`#{receiver}`" : "The receiver") << " can be "
      to_sentence(str, errors.map { |type| "`#{type}`" }, " or ")
      str << " here, " << (errors.size == 1 ? "an error" : "errors") << " (SPEC.md III.1): "
      if receiver && !values.empty?
        bound = obj.is_a?(Var) || obj.is_a?(InstanceVar) ? receiver : "value = #{receiver}"
        str << "give " << (errors.size == 1 ? "it" : "them") << " an answer (`" << receiver << ".or(default)`), tell them apart (`case " << bound << "` with `in "
        str << values.join(" | ") << "` and `in " << errors.join(", ") << "`), or propagate "
        str << (errors.size == 1 ? "it" : "them") << " from a def that returns " << (errors.size == 1 ? "it" : "them") << " (`" << receiver << "!`)"
      else
        str << "give them an answer with `.or(default)`, tell them apart with `case`, or propagate them from a def that returns them with `!`"
      end
    end
  end

  # iyi: the two spawn verbs one verb replaced (SPEC.md III.4.16), each
  # with the spelling that does what it did.
  IYI_RETIRED_SPAWNS = {
    "spawn_parallel" => {"spawn(unit: :new)", "runs the task in a unit of its own and refuses a capture that is not Share, as `spawn_parallel` did"},
    "spawn_serial"   => {"spawn(unit: :same)", "keeps the task in its spawner's unit whatever it captures, as `spawn_serial` did"},
  }

  # `g.spawn_parallel { }` on a group: a compile error that names the new
  # spelling, and carries it as the edit when the call is the shape the
  # edit fits - a block written at the call and no parentheses - so `iyi
  # fix` turns `g.spawn_parallel do` into `g.spawn(unit: :new) do`.
  private def iyi_raise_retired_spawn(owner, def_name : String, owner_trace) : Nil
    retired = IYI_RETIRED_SPAWNS[def_name]?
    return unless retired && owner.to_s == "IyiGroup" && !SPAWN_BROKEN.includes?("retired")
    spelling, what = retired
    fits = block && !block_arg && args.empty? && !has_parentheses? && named_args.nil?
    raise "`#{def_name}` is gone: one verb starts a task now. Write `g.#{spelling} { }`, which #{what}; " \
          "`g.spawn { }` lets the compiler place it (SPEC.md III.4.16)",
      owner_trace, suggestion: fits ? spelling : nil
  end

  # iyi: the two placements a spawn spelled before it named its unit
  # (SPEC.md III.4.16, III.4.18), each with the spelling that does what it
  # did. Never released, so neither is an alias.
  IYI_RETIRED_PLACEMENTS = {
    "serial"   => {"unit: :same", "keeps the task in its spawner's unit whatever it captures"},
    "parallel" => {"unit: :new", "runs the task in a unit of its own and refuses a capture that is not Share"},
  }

  # `g.spawn(serial: true) { }`: a compile error at the argument that names
  # its new spelling, and carries it as the edit when the argument is the
  # literal `true` on one line, so `iyi fix` turns `serial: true` into
  # `unit: :same`. Asked before the overloads are listed, since no
  # overload is the answer.
  private def iyi_raise_retired_placement(owner, def_name : String) : Nil
    return unless def_name == "spawn" && owner.to_s == "IyiGroup" && !SPAWN_BROKEN.includes?("retired")
    named_args.try &.each do |named|
      retired = IYI_RETIRED_PLACEMENTS[named.name]?
      next unless retired
      spelling, what = retired
      value = named.value
      start = named.location
      finish = value.location
      size = if value.is_a?(BoolLiteral) && value.value && start && finish && start.line_number == finish.line_number
               finish.column_number + "true".size - start.column_number
             end
      named.raise "`#{named.name}:` is gone: a spawn names its unit now. Write `g.spawn(#{spelling}) { }`, which #{what}; " \
                  "`g.spawn { }` lets the compiler place it (SPEC.md III.4.16, III.4.18)",
        suggestion: size ? spelling : nil, size: size
    end
  end

  private def raise_undefined_method(owner, def_name, obj)
    check_macro_wrong_number_of_arguments(owner, def_name)

    owner_trace = obj.try &.find_owner_trace(owner.program, owner)
    iyi_raise_retired_spawn(owner, def_name, owner_trace) if obj
    # A receiver other than `self` reaches no private def, so it is offered
    # none (`Type#lookup_similar_def`).
    outside = scope? if obj && !(obj.is_a?(Var) && obj.name == "self")
    similar_name = owner.lookup_similar_def_name(def_name, self.args.size, block, outside)
    # iyi: the name may have arrived through an import's names, and those names live
    # on the scope's import list rather than on the owner — the exact miss
    # that made `addd` go unsuggested while `add` sat one edit away in
    # the file's own import line. Receiverless calls only: an imported
    # name is by definition unqualified.
    similar_name ||= lookup_similar_using_name(owner, def_name) unless obj
    # iyi: the compiler's own pseudo-methods are on no type's def list, so
    # `x.i_a?(T)` was "undefined method" with nothing near it. They are
    # names a call can be a typo of like any other.
    similar_name ||= Levenshtein.find(def_name, IYI_PSEUDO_METHODS) if obj && def_name.size >= 3
    # iyi: and for `a.sort!` the receiver's own in-place name, ahead of any
    # near spelling: `a.reverse!` is no request for the copy `reversed`.
    in_place = iyi_in_place_for(def_name, owner) if iyi_banged?
    similar_name = nil if in_place
    # A type that shadows another of its name comes first: every note
    # below is about the receiver the call reached, which is the wrong one.
    # Then the method itself, on this number, one import away.
    shadowing = iyi_shadowing_type_hint(def_name, owner)
    numbers = iyi_std_number_hint(program, def_name, owner) if obj && !shadowing
    # iyi: std has this very name for this very receiver, so the import is
    # the answer and a near spelling is not: `"42".to_i64` was offered
    # `to_i`, a different method answering a different type, and the
    # suggestion travels as `suggested_edit`, which `iyi fix` applies
    # (#319). Read on the error path only, for a receiver the prelude
    # declares, and not where an arrival note answers the name in its own
    # words (`String#%`); it is said whenever it is found, so the near
    # spelling is dropped only for a sentence that replaces it.
    std_reach = iyi_std_method_hint(program, def_name, owner) if obj && !shadowing && !numbers && !in_place &&
                                                                 iyi_prelude_type?(owner) && !iyi_arrival_method_key(def_name, owner)
    similar_name = nil if std_reach

    # The name that the span under this error can be *replaced with* — set
    # only where that is literally true: the suggestion names a different
    # def and the error's own span is the call's name. The ivar aside
    # below reuses `similar_name` for a different token, so the edit is
    # pinned here, not read at the end.
    suggested_edit = nil

    error_msg = String.build do |msg|
      if obj
        could_be_local_variable = false
      elsif logical_op = convert_to_logical_operator(def_name)
        similar_name = logical_op
        could_be_local_variable = false
      elsif args.size > 0 || has_parentheses?
        could_be_local_variable = false
      else
        # This check is for the case `a if a = 1`
        similar_name = parent_visitor.lookup_similar_var_name(def_name) unless similar_name
        could_be_local_variable = (similar_name != def_name)
      end

      if could_be_local_variable
        msg << "undefined local variable or method '#{def_name}'"
      else
        msg << "undefined method '#{def_name}'"
      end

      owner_name = owner.is_a?(Program) ? "top-level" : owner.to_s

      if with_scope && !obj && with_scope != owner
        msg << " for #{with_scope} (with ... yield) and #{owner_name} (current scope)"
      else
        msg << " for #{owner_name}"
      end

      if def_name == "allocate" && owner.is_a?(MetaclassType) && owner.instance_type.module?
        msg << colorize(" (modules cannot be instantiated)").yellow.bold
      end

      if obj && obj.type != owner
        msg << colorize(" (compile-time type is #{obj.type})").yellow.bold
        # iyi: a nilable receiver is the commonest shape this error takes,
        # and the sentence above names the type without saying what to
        # do; the two idioms are one line each. An error member is the
        # same shape with three (SPEC.md III.1).
        if owner.is_a?(NilType)
          msg << '\n' << iyi_nil_receiver_hint(obj, def_name)
          receiver_hinted = true
        elsif owner.error? && (union = obj.type).is_a?(UnionType)
          msg << '\n' << iyi_error_receiver_hint(obj, union)
          receiver_hinted = true
        end
      end

      # iyi: the name is a word of a C-family comment (`x = 1 // the
      # answer`), which is integer division by `the(answer)` here. A
      # near name is still said, but not carried as the edit: `iyi fix`
      # would rewrite a word of the comment.
      floor_div = iyi_after_floor_div unless obj
      if floor_div
        msg << '\n' << "`//` at #{floor_div.line_number}:#{floor_div.column_number} is integer division, so the words after it are read as code: a comment starts with `#` (`x = 1 # the answer`)."
      end

      if similar_name
        msg << '\n'
        if similar_name == def_name
          # This check is for the case `a if a = 1`
          msg << "If you declared '#{def_name}' in a suffix if, declare it in a regular if for this to work. If the variable was declared in a macro it's not visible outside it."
        elsif similar_name.size > 1 && similar_name.ends_with?('!')
          # iyi: a name this language cannot write. `!` is not part of a name
          # here (SPEC.md III.1.7), so the nearest thing to `not_nil` in
          # Crystal's library — or to `sort` in a bound shard's — is a name no
          # call in a `.iyi` file can spell. Suggesting it was worse than
          # saying nothing: the edit travels in `check -f json` as
          # `suggested_edit`, and `iyi fix` applies those, so the answer to an
          # undefined method was a file that no longer parses.
          msg << "'#{similar_name}' is what that library calls it, and `!` cannot end a name in iyi (SPEC.md III.1.7): no call written here can spell it. Reach it through a Crystal-side method whose name this language can write."
        else
          msg << "Did you mean '#{similar_name}'?"
          suggested_edit = similar_name unless floor_div
        end
      end

      # iyi: the participle is there and the plain verb is not (SPEC.md
      # III.1.7a).
      #
      # `!` cannot end a name here, so the pair Crystal spells `sort` and
      # `sort!` is spelled `sorted` and `sort_in_place`. Somebody arriving from
      # Crystal writes the plain verb, and "undefined method 'sort'" is true
      # and teaches nothing. The suggestion machinery above will not reach it —
      # `sort` to `sorted` is two edits — so the rule says it instead.
      if !similar_name && (participle = in_place || iyi_participle_for(def_name, owner))
        msg << '\n' << "'#{participle}' is what this library calls it: `!` cannot end a name here, so the copy takes the participle and the one that changes the receiver says so (SPEC.md III.1.7a)"
        # The participle *is* the name to type here — as much an edit as
        # a Levenshtein hit, and the reason the rule exists.
        suggested_edit = participle
      end

      # iyi: the name is usually not missing, it is out of reach.
      if hint = iyi_out_of_reach_hint(def_name, obj)
        msg << '\n' << hint
      end

      # iyi: Crystal's spelling for something the prelude has under
      # another name (`IYI_ARRIVAL_CALL_HINTS`, `IYI_ARRIVAL_METHOD_HINTS`).
      if !obj && !similar_name && (arrival = Iyi::IYI_ARRIVAL_CALL_HINTS[def_name]?)
        msg << '\n' << arrival
      end
      if shadowing
        msg << '\n' << shadowing
        # iyi: the number's own module is said before a spelling that is
        # merely near it (`to_u32` is not a typo of `to_i32`) and before an
        # arrival note meant for another receiver; and so is the std module
        # that has the very name, which an arrival note's name never is.
      elsif numbers
        msg << '\n' << numbers
      elsif std_reach
        msg << '\n' << std_reach
      elsif obj && !similar_name && (key = iyi_arrival_method_key(def_name, owner))
        fits = case key
               when "/"              then owner.is_a?(IntegerType)
               when "%"              then owner.to_s == "String"
               when "try", "not_nil" then !receiver_hinted # the nil hint opens with it
               else                       true
               end
        msg << '\n' << Iyi::IYI_ARRIVAL_METHOD_HINTS[key] if fits
      elsif obj && (shadowed = iyi_shadowed_type_hint(def_name, owner, obj))
        msg << '\n' << shadowed
      elsif obj && !similar_name && !participle && iyi_prelude_type?(owner) && !receiver_hinted
        # iyi: a method Crystal's library has and this one does not, on a
        # type the prelude declares, with nothing near it in spelling and
        # nothing in std that puts it there: the reader is looking at the
        # library's size rule, not a typo. Not for a nil or an error
        # member: the other library's `Nil` has no `+` either, nor has any
        # library `Cancelled#+`, and the receiver's other members are what
        # the call was written for, so the note sent a nilable `x + 1` to
        # `--crystal` under the hint that is the answer.
        bare = owner.instance_type.to_s.split('(').first
        msg << '\n' << "iyi's prelude has no `#{def_name}` on #{owner}: it is small by rule - a method enters when a program in the repository needs it (SPEC.md III.1). `iyi doc #{bare}` lists what it has; `iyi build --crystal` gives a program Crystal's library instead (README.md, \"The library a program has\")."
      end

      # Check if it's an instance variable that was never assigned a value
      if obj.is_a?(InstanceVar)
        scope = self.scope
        ivar = scope.lookup_instance_var(obj.name)
        if ivar.dependencies.size == 1 && ivar.dependencies.first.same?(program.nil_var)
          similar_name = scope.lookup_similar_instance_var_name(ivar.name)
          if similar_name
            msg << colorize(" (#{ivar.name} was never assigned a value, did you mean #{similar_name}?)").yellow.bold
          else
            msg << colorize(" (#{ivar.name} was never assigned a value)").yellow.bold
          end
        end
      end
    end
    raise error_msg, owner_trace, suggestion: suggested_edit
  end

  private def raise_matches_not_found_named_args(owner, def_name, defs, arg_types, named_args_types, inner_exception)
    all_arguments_sizes = [] of Int32
    min_splat = Int32::MAX
    defs.each do |a_def|
      next if (block && !a_def.block_arity) || (!block && a_def.block_arity)

      min_size, max_size = a_def.min_max_args_sizes
      if max_size == Int32::MAX
        min_splat = Math.min(min_size, min_splat)
        all_arguments_sizes.push min_splat
      else
        min_size.upto(max_size) do |size|
          all_arguments_sizes.push size
        end
      end
    end
    all_arguments_sizes.uniq!.sort!

    raise(String.build do |str|
      if single_message = single_def_error_message(defs, named_args_types)
        str << single_message
        str << '\n'
      else
        str << "wrong number of arguments for '"
        str << full_name(owner, def_name)
        str << "' (given "
        str << arg_types.size
        str << ", expected "

        # If we have 2, 3, 4, show it as 2..4
        if all_arguments_sizes.size > 1 && all_arguments_sizes.last - all_arguments_sizes.first == all_arguments_sizes.size - 1
          str << all_arguments_sizes.first
          str << ".."
          str << all_arguments_sizes.last
        else
          all_arguments_sizes.join str, ", "
        end

        str << '+' if min_splat != Int32::MAX
        str << ")\n"
      end
      # iyi: the overload the call wanted may be a std module's: `-x` on a
      # `Float64` is `std/float`'s unary `-`, and the binary ones listed
      # below are all the prelude has.
      if obj && !named_args_types && (numbers = iyi_std_number_hint(program, def_name, owner, arg_types.size))
        str << numbers << '\n'
      elsif obj && !named_args_types && iyi_prelude_type?(owner) && (reach = iyi_std_method_hint(program, def_name, owner, arg_types.size))
        # And a std module's `def` of the name taking this many: the
        # prelude's `split` takes a separator, `std/text`'s a limit too.
        str << reach << '\n'
      end
      str << "Overloads are:"
      append_matches(defs, arg_types, str)
    end, inner: inner_exception)
  end

  def convert_to_logical_operator(def_name)
    case def_name
    when "and"; "&&"
    when "or" ; "||"
    when "not"; "!"
    else        nil
    end
  end

  def single_def_error_message(defs, named_args)
    if defs.size == 1
      missing_argument_message(defs.first, named_args)
    end
  end

  def missing_argument_message(a_def, named_args)
    missing_args = extract_missing_named_args(a_def, named_args)
    return unless missing_args

    if missing_args.size == 1
      "missing argument: #{missing_args.first}"
    else
      "missing arguments: #{missing_args.join ", "}"
    end
  end

  def extract_missing_named_args(a_def, named_args)
    splat_index = a_def.splat_index
    return if !splat_index && !named_args
    return if splat_index == a_def.args.size - 1

    # Check if some mandatory arguments are missing
    mandatory_args = BitArray.new(a_def.args.size)
    a_def.match(args) do |arg, arg_index, call_arg, call_arg_index|
      mandatory_args[arg_index] = true
    end

    named_args.try &.each do |named_arg|
      found_index = a_def.args.index { |arg| arg.external_name == named_arg.name }
      if found_index
        mandatory_args[found_index] = true
      end
    end

    missing_args = [] of String
    mandatory_args.each_with_index do |value, index|
      next if value

      arg = a_def.args[index]
      next if arg.default_value
      next if arg.external_name.empty?

      missing_args << arg.external_name
    end

    return if missing_args.size.zero?

    missing_args
  end

  def check_abstract_def_error(owner, matches, defs, def_name)
    return unless !matches || (matches.try &.empty?)
    return unless defs.all? &.abstract?

    named_args_types = NamedArgumentType.from_args(named_args)
    signature = CallSignature.new(def_name, args.map(&.type), block, named_args_types)
    defs.each do |a_def|
      context = MatchContext.new(owner, a_def.owner, def_free_vars: a_def.free_vars)
      match = signature.match(DefWithMetadata.new(a_def), context)
      next unless match

      if a_def.owner == owner
        owner.all_subclasses.each do |subclass|
          submatches = subclass.lookup_matches(signature)
          if submatches.empty?
            raise_abstract_method_must_be_implemented a_def, subclass
          end
        end
        raise_abstract_method_must_be_implemented a_def, owner
      else
        raise_abstract_method_must_be_implemented a_def, owner
      end
    end
  end

  def raise_abstract_method_must_be_implemented(a_def, owner)
    if owner.abstract?
      raise "undefined method '#{def_full_name(a_def.owner, a_def)}'"
    else
      raise "abstract `def #{def_full_name(a_def.owner, a_def)}` must be implemented by #{owner}"
    end
  end

  def append_matches(defs, arg_types, str, *, matched_def = nil, argument_name = nil)
    defs.each do |a_def|
      next if a_def.abstract?
      str << "\n - "
      append_def_full_name a_def.owner, a_def, arg_types, str
      if defs.size > 1 && a_def.same?(matched_def)
        str << colorize(" (trying this one)").blue
      end
      if a_def.args.any? { |arg| arg.default_value && arg.external_name == argument_name }
        str << colorize(" (did you mean this one?)").yellow.bold
      end
    end
  end

  def def_full_name(owner, a_def, arg_types = nil)
    Call.def_full_name(owner, a_def, arg_types)
  end

  def self.def_full_name(owner, a_def, arg_types = nil)
    String.build { |io| append_def_full_name(owner, a_def, arg_types, io) }
  end

  def append_def_full_name(owner, a_def, arg_types, str)
    Call.append_def_full_name(owner, a_def, arg_types, str)
  end

  def self.append_def_full_name(owner, a_def, arg_types, str)
    str << full_name(owner, a_def.name)
    str << '('
    printed = false
    a_def.args.each_with_index do |arg, i|
      str << ", " if printed
      str << '*' if a_def.splat_index == i

      if arg.external_name != arg.name
        str << (arg.external_name.presence || '_')
        str << ' '
      end

      str << arg.name

      if arg_type = arg.type?
        str << " : "
        str << arg_type
      elsif res = arg.restriction
        str << " : "
        if owner.is_a?(GenericClassInstanceType) && res.is_a?(Path) && res.names.size == 1 &&
           (type_var = owner.type_vars[res.names[0]]?)
          str << type_var.type
        else
          # Try to use the full name if the argument type and the call
          # argument type have the same string representation
          res_to_s = res.to_s
          if (arg_type = arg_types.try &.[i]?) && arg_type.to_s == res_to_s &&
             (matching_type = a_def.owner.lookup_type?(res))
            str << matching_type
          else
            str << res_to_s
          end
        end
      end
      if arg_default = arg.default_value
        str << " = "
        str << arg_default
      end
      printed = true
    end

    if a_def.double_splat
      str << ", " if printed
      str << "**" << a_def.double_splat
      printed = true
    end

    if a_def.block_arity
      str << ", " if printed
      str << '&'
      if block_arg = a_def.block_arg
        str << block_arg
      end
    end
    str << ')'

    if free_vars = a_def.free_vars
      str << " forall "
      free_vars.join(str, ", ")
    end
  end

  def raise_matches_not_found_for_virtual_metaclass_new(owner)
    owner.each_concrete_type do |concrete_type|
      defs = concrete_type.instance_type.lookup_defs_with_modules("initialize")
      defs = defs.select { |a_def| a_def.args.size != args.size }
      unless defs.empty?
        all_arguments_sizes = Set(Int32).new
        defs.each { |a_def| all_arguments_sizes << a_def.args.size }
        wrong_number_of_arguments "'#{concrete_type.instance_type}#initialize'", args.size, all_arguments_sizes.join(", ")
      end
    end
  end

  def check_macro_wrong_number_of_arguments(owner, def_name)
    return if (obj = self.obj) && !obj.is_a?(Path)

    macros = if obj
               owner.lookup_macros(def_name)
             else
               in_macro_target &.lookup_macros(def_name)
             end
    return unless macros.is_a?(Array(Macro))

    if msg = single_def_error_message(macros, named_args)
      raise msg
    end

    all_arguments_sizes = Set(String).new
    macros.each do |a_macro|
      named_args.try &.each do |named_arg|
        index = a_macro.args.index { |arg| arg.external_name == named_arg.name }
        if index
          if index < args.size
            raise "argument for parameter '#{named_arg.name}' already specified"
          end
        else
          raise "no parameter named '#{named_arg.name}'"
        end
      end

      plus = false

      splat_index = a_macro.splat_index
      if splat_index
        if a_macro.args[splat_index].name.empty?
          min_size = max_size = splat_index
        else
          min_size = splat_index
          max_size = a_macro.args.size
          plus = true
        end
      else
        min_size = a_macro.args.index(&.default_value) || a_macro.args.size
        max_size = a_macro.args.size
      end

      if plus
        all_arguments_sizes << "#{min_size}+"
      else
        min_size.upto(max_size) do |args_size|
          all_arguments_sizes << args_size.to_s
        end
      end
    end

    wrong_number_of_arguments "macro '#{def_name}'", args.size, all_arguments_sizes.join(", ")
  end

  def check_visibility(match)
    case match.def.visibility
    when .private?
      if obj = @obj
        if obj.is_a?(Var) && obj.name == "self"
          # Special case: private method can be called with self
          return
        end

        # iyi: a definition-typing probe (`DefinitionTyping`) is the def's
        # own site asking, not a caller outside the wall. It reaches a
        # module's unmarked function and a type's `private def` the way the
        # module's own code does, which is what typing the body at its
        # definition means (SPEC.md R-2c).
        return if iyi_synthetic?

        if name == "initialize" && parent_visitor.call.try(&.name) == "new"
          # Special case: initialize call inside automatically defined new
          return
        end

        owner = match.def.owner
        if owner.is_a?(ModuleType) && owner.iyi_unit?
          raise Iyi.iyi_not_exported(owner, "'#{match.def.name}'", match.def.name, scope?)
        end

        raise "private method '#{match.def.name}' called for #{owner}"
      end
    when .protected?
      return if iyi_synthetic?
      scope_type = scope.instance_type
      owner_type = match.def.owner.instance_type

      unless scope_type.has_protected_access_to?(owner_type)
        raise "protected method '#{match.def.name}' called for #{match.def.owner}"
      end
    when .public?
      # okay
    end
  end

  def check_recursive_splat_call(a_def, args, &)
    if a_def.splat_index
      previous_splat_types = program.splat_expansions[a_def] ||= [] of Type
      previous_splat_types.push(args.values.last.type)

      # This is just an heuristic, but if a same method is called recursively
      # 5 times or more, and the splat type keeps expanding and containing
      # previous splat types, there's a high chance it will recurse forever.
      if previous_splat_types.size >= 5 &&
         previous_splat_types.each.cons_pair.all? { |t1, t2| t2.has_in_type_vars?(t1) }
        a_def.raise "recursive splat expansion: #{previous_splat_types.join(", ")}, ..."
      end

      yield

      previous_splat_types.pop
      program.splat_expansions.delete a_def if previous_splat_types.empty?
    else
      yield
    end
  end

  def full_name(owner, def_name = name)
    Call.full_name(owner, def_name)
  end

  def self.full_name(owner, method_name = name)
    case owner
    when Program, Nil
      method_name
    when owner.program.class_type
      # Class's instance_type is Object, not Class, so we cannot treat it like
      # other metaclasses
      "#{owner}##{method_name}"
    when .metaclass?
      "#{owner.instance_type}.#{method_name}"
    else
      "#{owner}##{method_name}"
    end
  end

  def signature(io : IO) : Nil
    io << full_name(obj.try(&.type)) << '('

    first = true
    args.each do |arg|
      case {arg_type = arg.type, arg}
      when {TupleInstanceType, Splat}
        next if arg_type.tuple_types.empty?
        io << ", " unless first
        arg_type.tuple_types.join(io, ", ")
      when {NamedTupleInstanceType, DoubleSplat}
        next if arg_type.entries.empty?
        io << ", " unless first
        arg_type.entries.join(io, ", ") do |entry|
          Symbol.quote_for_named_argument(io, entry.name)
          io << ": " << entry.type
        end
      else
        io << ", " unless first
        io << arg.type
      end
      first = false
    end

    if named_args = @named_args
      io << ", " unless first
      named_args.join(io, ", ") do |named_arg|
        Symbol.quote_for_named_argument(io, named_arg.name)
        io << ": " << named_arg.value.type
      end
    end

    io << ')'
  end

  private def colorize(obj)
    program.colorize(obj)
  end
end
