require "crystal/digest/md5"
require "./config"

# iyi: `.iyimod`, the module artifact — SPEC.md Part IV.
#
# The contract: to compile module B which imports A, the compiler reads A's
# `.iyimod` and never opens A's source. Everything R-1 rests on is this file,
# and so is the measured win — the top-level pass costs 0.99 s today and 0.004 s
# when the prelude arrives pre-analysed (IV.1a).
#
# ## Shape
#
# A container with a section table, so a reader can take the sections it needs
# and seek past the rest. That is not tidiness: a consumer wants `Exports` and
# emphatically does not want to page in `ObjectCode` to get it, and the table is
# what makes skipping possible without parsing.
#
#     magic          "IYIMOD\0\0"
#     format version u32
#     section count  u32
#     section table  { kind u16, padding u16, length u32 } * count
#     payloads       in table order
#
# Binary, for read speed (IV.1). Little-endian throughout, because the format is
# not portable between targets anyway — the header records a target triple and a
# reader rejects a mismatch.
#
# ## What is not here yet
#
# Every section named in `Section` is written now. An unknown one is skipped and
# a known one that is absent is simply absent, which is what the table is for.
module Iyi::IyiMod
  MAGIC = "IYIMOD\0\0".to_slice

  # Bumped when the layout of any section changes incompatibly. IV.5: a
  # `.iyimod` from another version is rejected and rebuilt, never migrated.
  # v45: the object code allocates class instances through `__iyi_new`
  # with the class's `:headed` byte, and an object's fields begin at its
  # pointer with nothing under them unless that byte says so; v44 code
  # stored a type id under every `__crystal_malloc64`, which under the
  # v45 prelude is the chunk before.
  # v46: a type layout's pointer offsets are u32, not u16 - a type larger
  # than 64 KiB has offsets a u16 cannot say, and `Gcry::Heap` is one.
  # v47: a class variable carries the annotations written above it, because
  # `@[ThreadLocal]` decides which global its object code writes to.
  # v48: a shard's top-level `fun`s travel as source, because their machine
  # code is in a main module and main modules do not travel.
  # v49: a match type is named the way its `~match<...>` symbol is, which for
  # a union of virtual types is not the way it prints.
  # v50: a nested module says whether it writes `extend self`, so a body that
  # travels can call it the way the shard does (SPEC.md III.6).
  # v51: a boundary records the files it was written from, each with what it
  # hashed to, because a bound shard's source is a checkout rather than one
  # file at a module path — and without them a consumer read the artifact as
  # current forever (`Section::Inputs`).
  # v52: a signature carries the annotations written above it, because
  # `@[Primitive]` is a declaration a module makes and not one the compiler
  # made — see `Signature#annotations`.
  # v55: the header says whether the build that wrote the artifact generated
  # code, because one from `--no-codegen` carries no object code and a build
  # that links against it is refused by name (`Artifact#declarations_only`).
  # v56: a signature carries its `forall` and `where` bounds, because a bound
  # is checked where a call matches and a consumer reading the names alone
  # accepted calls the source build refused (`Signature#where_bounds`).
  # v57: the header carries the package name the module's types live under,
  # because a package's own build names its modules the way a consumer's
  # does and `module codec` alone no longer says `IyiWeb::Codec`
  # (`Artifact#package_name`).
  # v58: nothing in the file's own layout changed, but its object code
  # passes and returns a value over 128 bytes through memory
  # (`LLVMTyper::INDIRECT_ABOVE`), and a v57 artifact's object code takes
  # and returns it as a first-class aggregate. Linked together the two
  # disagreed on every such call without a word, so a v57 artifact is
  # refused here as any other stale format is.
  # v59: a travelling body and the initialiser carry the place each of their
  # nodes was written (`Section::SourcePositions`), because read back under
  # the artifact's own path a body's `@caller.first.filename` named
  # `mods/lib/page.iyimod`, and `Eiy.render("../views/greet.eiy")` read its
  # template from beside the artifact (#140).
  # v60: an artifact records what each of its functions reaches of module
  # state (`Section::Reaches`), because a consumer has the declarations
  # and not the bodies, and a `g.spawn` whose block called a v59 module's
  # `note`, which appended to the module's `SEEN : Array(Int32)`, was
  # placed in parallel and lost appends: 19,870 to 19,952 of 20,000 at 4
  # workers on Linux. A v59 artifact is refused and rebuilt rather than
  # read as reaching nothing.
  # v61: nothing in the file's own layout changed, but the symbols its
  # object code defines and its `Symbols` section lists are spelled without
  # `@` (`Iyi::SYMBOL_JOIN`, `Iyi.symbol_text`): an inherited method is
  # `*Derived^Base#hi` where a v60 artifact defines `*Derived@Base#hi`, so
  # a consumer would ask for names a v60 artifact does not have and learn
  # it from the linker. A v60 artifact is refused and rebuilt.
  # v62: the header carries the module's `@[Unsafe("why")]` reason, or
  # nothing (`Artifact#unsafe`), because a generic body that travels is
  # typed again in the consumer at the producer's locations, and what the
  # producer's mark allowed there the consumer has to allow (SPEC.md
  # III.13). A v61 artifact is refused and rebuilt rather than read as a
  # module that handles no raw memory.
  # v63 (heap22): object code built with `-Dheap_partitions` calls
  # `__iyi_new_shared` for a trusted `Share` class's instance and
  # `__iyi_publish` at a class variable's store, allocates a crossing
  # block's closure context typed and with no link to its scope's (C1),
  # and passes `pinned: true` to a crossing that reaches an owning type
  # without `lends:`; a spawn record carries that pin bit, a `Unit.new` or
  # `SharedProc.of` the build pinned is a pin record beside the spawns,
  # and an owning type's Share marker says `lends: true`. Whether the
  # object code was built with the flag is the header's flags, which a
  # consumer already compares whole (IV.5): code without the publication
  # calls is unsound in a partitioned program. A v62 artifact is refused
  # and rebuilt.
  # v64 (heap22 S6): a `Reaches` record may be a pin record (*owning* set):
  # state, or a capture of a block the function may run, that holds an
  # owning type declared outside std without `lends:`, written by a build
  # with `-Dheap_partitions` whatever the state's Share verdict, so that a
  # consumer's crossing calling the function is pinned. A v63 artifact said
  # nothing of such state, and a crossing calling into it ran unpinned; it
  # is refused and rebuilt.
  # v65: `Demands`, what the module's object code calls in the units of the
  # other modules its build compiled (SPEC.md IV.3, early cutoff). A build
  # that reads this artifact while compiling one of those from changed
  # source has the source define each of them, and asks before LLVM runs
  # whether it did. A v64 artifact says nothing of it and is rebuilt.
  # v66: `Doc`, the module's overview: the comment above its `module` line,
  # which `iyi doc` and `mod context` print under that line. Nothing else
  # carried it, and a v65 artifact read here would show a module with no
  # overview, so it is rebuilt.
  FORMAT_VERSION = 66_u32

  FORMAT = IO::ByteFormat::LittleEndian

  enum Section : UInt16
    Header      = 1
    Hashes      = 2
    Imports     = 3
    Exports     = 4
    MacroBodies = 5
    MonoBodies  = 6
    ObjectCode  = 7

    # iyi: the module's own top-level code, as source text. Not in IV.1's
    # table, which had no place for the one part of a module that is neither a
    # declaration nor a body of one — see IV.1g.
    Initialiser = 8

    # iyi: the types this module's object code refers to a type id of, by name.
    # Not in IV.1's table either — see IV.1g.
    TypeIds = 9

    # iyi: the constants this module's object code reads, by name. Same reason
    # as `TypeIds` and a different question, so a section of its own — see
    # IV.1g.
    Constants = 10

    # iyi: under `--crystal`, the library files this module required, in the
    # order it required them. Same reason as `TypeIds` again — see IV.1g.
    Requires = 11

    # iyi: what the synthesised regex constants in `Constants` were made from.
    # A name is enough for every other constant there and not for these — see
    # `Artifact#regexes` and IV.1g.
    Regexes = 12

    # iyi: the class variables this module's object code refers to, as
    # `Owner::@@name`. `Constants` asked of a global — see IV.2.
    ClassVars = 13

    # iyi: the types this module's object code asks `~match<T>` about.
    # `TypeIds` asked of a match — see IV.1g.
    MatchTypes = 14

    # iyi: the symbols this module's object code defines. What a consumer has
    # to compile for itself is everything else — see IV.1g.
    Symbols = 15

    # iyi: under `--crystal`, the shard's own *top-level* `def`s — the ones it
    # writes outside any namespace of its own.
    #
    # Nothing else in this file is outside the module, and that is the point.
    # A shard's boundary is rooted at a namespace, and kemal's `get`, `post`
    # and `error` are written at Crystal's top level, on `Object`, where a
    # boundary rooted at `Kemal` cannot reach them. They are the whole DSL, and
    # `Kemal.run`'s own body calls one — `setup_404` calls `error`.
    #
    # They travel as declarations *and* bodies, because the DSL's blocks are
    # written `-> _`: there is no symbol per method, only one per block a
    # consumer writes, so the consumer compiles them. A separate section rather
    # than a flag on `Exports`, because where a declaration goes is not a
    # property of the declaration — the reader has to put these somewhere the
    # module's own header does not reach.
    TopLevel = 16

    # iyi: under `--crystal`, what the shard added to a type it does not own.
    #
    # Kemal reopens `HTTP::Server::Context` — the *library's* class — and gives
    # it `@params` and the methods that read it. A boundary carries none of the
    # library's types on purpose: the consumer replays the requires and has
    # them, and declaring one a second time is how a build stops on `superclass
    # mismatch`. So the addition had nowhere to go, and a consumer said
    # `undefined method 'params' for HTTP::Server::Context` while the shard's
    # own compiled code read a field that consumer had never allocated.
    #
    # What travels is what the shard *added*, decided by where each member is
    # written — the same test that decides whether a reopened *namespace* is
    # the library's. Written back as `class ::HTTP::Server::Context`, with
    # bodies: these methods belong to a unit the boundary does not carry, being
    # the library's type rather than the shard's.
    Reopened = 17

    # iyi: the `lib`s this module's object code calls into, by name.
    #
    # `Requires` says what the consumer has to have *compiled*; this says what
    # it has to have *linked against*, and the two are not the same list. A
    # consumer that replays `require "yaml"` has `lib LibYAML` and its
    # `@[Link("yaml")]` — and still does not pass `-lyaml`, because the flag is
    # collected from the libs this build marked `used?` and the call to
    # `yaml_parser_parse` is in the artifact's own `YAML::PullParser` unit.
    # `undefined symbol: yaml_parser_parse` was the whole of what stood between
    # `yaml` and a boundary.
    #
    # Names, not annotations. Everything a link line needs — `pkg_config`,
    # `ldflags`, `framework`, static — is already on the consumer's own copy of
    # the annotation. What was missing is only that somebody used it.
    Libs = 18

    # iyi: under `--crystal`, the shard's own top-level `fun`s, as source. See
    # `Artifact#top_level_funs`.
    TopLevelFuns = 19

    # iyi: under `--crystal`, the files `iyi bind` read to write this
    # boundary, each as `<md5> <path>`.
    #
    # A module compiled from source answers staleness with the digest of the
    # one file at its module path (IV.3), and `tool bind` has no such file:
    # `resolve_import("kemal/router")` finds nothing, so the whole content
    # question was skipped and the artifact was read as current however long
    # ago the checkout had changed. The files are what the digest is over, so
    # they travel with it: any that is still on the machine is asked again,
    # and one that is gone is not — a boundary travels without the checkout
    # it was written from, and then the artifact is all there is.
    #
    # A file *added* to a shard that requires by glob moves no recorded
    # digest and is not seen. What is recorded is what was read.
    Inputs = 20

    # iyi: the symbols this module's object code reads the value of, by name.
    # `TypeIds` asked of a symbol: two programs number their symbols in the
    # order each met them, so a unit reads the number from a global the
    # consumer defines, and the consumer can number only a name it has.
    SymbolLiterals = 21

    # iyi: the pointer maps of the types this module owns, one `TypeLayout`
    # per type, keyed in the file by the type's name. Same reason as
    # `TypeIds` for keying by name rather than by the number: two programs
    # number their types differently, and the numbering is the consuming
    # program's (IV.1g). What an entry carries is GC_DESIGN.md Stage 1.
    #
    # 64, and deliberately nowhere near the others. This section has moved
    # twice, 12 to 14 to here, because upstream allocates the next free number
    # for each new section it ships and this fork was sitting on it both times.
    # A section number is on-disk format, so losing that race costs a format
    # bump and a migration for everyone. Sitting at 64 leaves upstream fifty
    # numbers of room, which is more than the format has spent in its whole
    # life, so the next merge is about content rather than about arithmetic.
    Layouts = 64

    # iyi: where each node of a travelling text was written: the bodies in
    # `MonoBodies` and the code in `Initialiser`, by the offset of the node in
    # that text. See `SourcePosition`. 65, beside `Layouts`, for the reason
    # `Layouts` gives for 64.
    SourcePositions = 65

    # iyi: where each `g.spawn` written in the module runs, as the build that
    # wrote the artifact placed it (SPEC.md III.4.16). Not read to compile
    # anything: a build that rewrites the artifact compares its own verdicts
    # with these and prints a line for each spawn that moved, and
    # `iyi mod dump` lists them. Outside the hashes, since no consumer's
    # code depends on it. 66, beside `SourcePositions`, for `Layouts`'
    # reason.
    Spawns = 66

    # iyi: the module state each of the module's functions may reach,
    # through every call it makes, that is not safe for every thread
    # (SPEC.md III.4.15): a constant or a class variable whose type is not
    # Share and whose `@[SafeReach]` does not hold for every program that
    # imports the module. A consumer has the declarations and not the
    # bodies, and its walk from a spawn's block stopped at them: a call to
    # a function that appended to an unguarded `Array` read as reaching
    # nothing, and the spawn ran in parallel. Its presence is the promise:
    # a function absent from a present section reaches nothing unsafe, and
    # an absent section is a module whose functions reach what nobody
    # knows, whose spawns stay in their units. In the interface hash,
    # since a dependent's placement is decided by it. 67, beside `Spawns`.
    Reaches = 67

    # iyi: what the module's object code calls in the units of the *other*
    # modules its build compiled, and how to make a build compile each
    # (`Demand`). Read only by a build that compiles one of those modules
    # from changed source while reading this artifact under early cutoff
    # (SPEC.md IV.3): demand-driven codegen emits what that build reaches,
    # and this module's calls are machine code it does not analyse. Not in
    # a hash: it is about the producer's units, not the module's surface.
    Demands = 68

    # iyi: the module's overview, as text (`Artifact#doc`). Read by the
    # verbs that show a module to a reader - `iyi doc`, `mod context`, the
    # API JSON - and by nothing that compiles, so in no hash. 69, beside
    # `Demands`.
    Doc = 69
  end

  # One piece of module state a function of the module may reach (SPEC.md
  # III.4.15, `Section::Reaches`). *function* is the function as a
  # consumer's typed call names it (`ShareReach.reach_key`), *label* and
  # *type* the state as the source spells it and its type, *kind* "the
  # constant" or "the class variable", *use* the expression it is used in,
  # *path* the functions between *function* and that expression, *why* the
  # reason it is not safe for every thread, and *module_name* the module
  # that declares it. A pin record (heap22) has *owning*, the owning type
  # without `lends:` the state holds, and no *why*: it is not a refusal,
  # and only a pin's walk reads it (`ShareReach#pin_reason`); its *kind*
  # may also be "the capture of the block at file:line".
  record ReachRecord, function : String, label : String, type : String, kind : String,
    use : String, path : Array(String), why : String, module_name : String, owning : String = "" do
    def pin? : Bool
      !owning.empty?
    end
  end

  # One `g.spawn` written in a module, and where the build placed it
  # (SPEC.md III.4.16). *owner* is the def it is written in, as a reader
  # names it (`App::Work.crunch`; empty at the module's top level), and
  # *digest* its block's text, hashed: the two name the spawn across builds,
  # where its line moves with every edit above it. *line* and *column* say
  # where it was this time. *parallel* is whether every instantiation ran
  # it in parallel, in a unit of its own, *asked* whether it spelled its
  # placement (`unit: :new`, `unit: :same`, `in: u`), and *reason* why it
  # stays in its spawner's unit (SPEC.md III.4.18), empty when it does not.
  record SpawnRecord, owner : String, digest : String, line : Int32, column : Int32,
    parallel : Bool, asked : Bool, reason : String, pinned : Bool = false

  # A `Unit.new` or `SharedProc.of` written in a module whose block the
  # build ran in the shared heap (heap22 `pinned:`): *call* names which,
  # *reason* says why. Beside the spawns in `Section::Spawns`.
  record PinRecord, call : String, line : Int32, column : Int32, reason : String

  # One function a module's object code calls in another module's unit
  # (`Section::Demands`): *unit* the unit (the callee module's type),
  # *symbol* the function's symbol, and the call a build makes to compile
  # it - *receiver* the type, *class_call* whether the call is on the type
  # itself, *name* the method, *args* the argument types, or nil where no
  # written call reaches that symbol (a splat, a captured block).
  record Demand, unit : String, symbol : String, receiver : String, class_call : Bool,
    name : String, args : Array(String)?

  # A regex literal's constant: the name its object code reads, and what a
  # consumer has to build under that name.
  #
  # *options* is the flags as the number they are stored as rather than as the
  # enum, because the enum belongs to the compiler that wrote this and the file
  # outlives it. `Regex::Options.new` on the far side turns it back.
  record RegexConst, name : String, pattern : String, options : UInt32

  # A class variable a module's object code refers to: `Owner::@@name`, and how.
  #
  # *lazy* is true when the unit calls `~Owner::name:read` — the main-module
  # function that initialises on first use — and false when it reads the global
  # directly. The consumer owes exactly the one that was emitted, and it cannot
  # be inferred on the far side: a program under iyi's prelude never takes the
  # lazy branch, because that prelude has no `__crystal_once`, while one under
  # Crystal's takes it for anything with a live initialiser.
  record ClassVarRef, name : String, lazy : Bool

  # Where one node of a travelling text was written: *offset* is the byte the
  # node starts at in the text (`Artifact#mono_bodies`, `Artifact#initialiser`),
  # and the rest is its location in the module's source, as the build that
  # wrote the artifact read it.
  #
  # A body travels as text and is parsed again by the consumer, inside the
  # declarations the artifact renders, and that parse put every node of it at
  # a line of that rendering under the artifact's own path. Whatever asks a
  # node where it was written then answered for the artifact: a macro's
  # `@caller.first.filename` was `mods/lib/page.iyimod`, so
  # `Eiy.render("../views/greet.eiy")` read `mods/lib/../views/greet.eiy`,
  # and an error in a body pointed into the rendering (#140). These are the
  # places the source build gives the same nodes, handed to the consumer's
  # lexer as location pragmas (`Bodies`).
  #
  # *filename* is the node's location as the producer had it, unchanged:
  # the path the source build's own locations carry, which is what
  # `@caller.first.filename`, `__DIR__` and an error answer in that build.
  # A node a macro wrote is placed at the call that expanded it, the place
  # an error inside the expansion is reported from.
  record SourcePosition, offset : Int32, filename : String, line : Int32, column : Int32

  # A travelling text as `ASTNode#to_s` writes it, and where each node in it
  # was written. The text is the same bytes `to_s` gives; the positions are
  # taken as it is written, one per offset — the innermost node starting
  # there, which is the one whose token the lexer reads at that offset.
  def self.located_source(node : ASTNode) : {String, Array(SourcePosition)}
    located_source([node] of ASTNode)
  end

  # *nodes*, each as `to_s` writes it, joined by newlines: the initialiser's
  # shape (`SemanticVisitor#iyi_initialiser_source`).
  def self.located_source(nodes : Array(ASTNode)) : {String, Array(SourcePosition)}
    io = IO::Memory.new
    positions = [] of SourcePosition
    nodes.each_with_index do |node, index|
      io << '\n' if index > 0
      node.accept PositionWriter.new(io, positions)
    end
    {io.to_s, positions}
  end

  # `ToSVisitor`, noting where each node starts as it writes it.
  private class PositionWriter < ToSVisitor
    def initialize(@memory : IO::Memory, @positions : Array(SourcePosition))
      super(@memory)
    end

    def visit_any(node)
      if (location = node.location.try(&.expanded_location)) && (filename = location.filename).is_a?(String)
        position = SourcePosition.new(@memory.pos.to_i32, filename, location.line_number, location.column_number)
        if (last = @positions.last?) && last.offset == position.offset
          @positions[-1] = position
        else
          @positions << position
        end
      end
      super
    end
  end

  # The travelling bodies a declarations text is written with, and — when the
  # text is for a parser — the location pragmas that put each node of them
  # back where it was written (`SourcePosition`).
  #
  # Pragmas rather than the positions written into the text: a node can start
  # inside a string, in an interpolation, where text added to say where it
  # was written would change the string. The lexer runs a pragma at the first
  # token at or past its byte, as it does for a macro's expansion. A
  # `LocPushPragma` before a text's first node and a `LocPopPragma` after
  # its last bring the lexer back to the declarations' own lines, which it
  # kept counting underneath.
  class Bodies
    NO_POSITIONS = [] of SourcePosition

    # The source lines the placed nodes were written on, as this rendering
    # has them, by filename and line number, for each source that is not on
    # this machine: what an error shows from then
    # (`Iyi.register_travelled_lines`). Each is indented so its first placed
    # node stands at the column it was written at, which is where an error's
    # caret is put.
    getter travelled_lines = {} of String => Hash(Int32, String)
    @missing = {} of String => Bool

    # *path* is the artifact's own, which a placed node keeps as its
    # `Location#artifact`.
    def initialize(@artifact : Artifact, @pragmas : Hash(Int32, Array(Lexer::LocPragma))? = nil,
                   @path : String? = nil)
    end

    def []?(key : String) : String?
      @artifact.mono_bodies[key]?
    end

    def positions(key : String) : Array(SourcePosition)
      @artifact.body_positions[key]? || NO_POSITIONS
    end

    # Writes *text* to *io*, each line behind *prefix* and ended by a newline
    # when *lines* is true — a body, indented back under its declaration —
    # and as it stands otherwise.
    def write(io : IO, text : String, positions : Array(SourcePosition),
              prefix : String = "", lines : Bool = true) : Nil
      pragmas = @pragmas
      memory = io.as?(IO::Memory)
      unless pragmas && memory && !positions.empty?
        if lines
          text.each_line { |line| io << prefix << line << '\n' }
        else
          io << text
        end
        return
      end

      base = memory.pos.to_i32
      index = 0
      offset = 0
      text.each_line(chomp: false) do |raw|
        line = raw.chomp
        if lines
          io << prefix
          base = memory.pos.to_i32
        end
        # A position past the line's own text is at its line break, which
        # the rendering writes as one `\n` whatever the text had.
        while (position = positions[index]?) && position.offset < offset + raw.bytesize
          within = {position.offset - offset, line.bytesize}.min
          place pragmas, (lines ? base + within : base + position.offset), position, index, line, within
          index += 1
        end
        io << line << '\n' if lines
        offset += raw.bytesize
      end
      io << text unless lines
      (pragmas[memory.pos.to_i32] ||= [] of Lexer::LocPragma) << Lexer::LocPopPragma.new if index > 0
    end

    private def place(pragmas, at : Int32, position : SourcePosition, index : Int32,
                      line : String, within : Int32) : Nil
      list = pragmas[at] ||= [] of Lexer::LocPragma
      list << Lexer::LocPushPragma.new if index == 0
      list << Lexer::LocSetPragma.new(position.filename, position.line, position.column, @path)

      missing = @missing.fetch(position.filename) { @missing[position.filename] = !File.file?(position.filename) }
      return unless missing
      written = @travelled_lines[position.filename] ||= {} of Int32 => String
      unless written.has_key?(position.line)
        stripped = line.lstrip
        indent = position.column - 1 - (within - (line.bytesize - stripped.bytesize))
        written[position.line] = " " * Math.max(indent, 0) + stripped
      end
    end
  end

  class Error < Iyi::Error
  end

  # A count or a length the file states that its own bytes cannot hold
  # (`read_count`). Raised where no path is known and named by the reader
  # that knows it.
  class Overclaim < Error
  end

  # One section's bytes as a reader walks them, and how many of them the
  # counts read so far have claimed between them (`read_count`).
  private class Payload < IO::Memory
    property claimed : UInt64 = 0_u64
  end

  # How deep a type's declarations may nest in a `.iyimod`, written or
  # read. Both sides recurse once a level, and so does everything that
  # walks what was read: a file of one type inside one type twenty
  # thousand times is 1.5 MB of well-formed section, and it ended the
  # reader with the machine's stack rather than with a sentence. Nobody
  # writes a type two hundred types deep; the writer refuses it too, so
  # nothing is written that is not read back.
  MAX_TYPE_NESTING = 200

  # IV.3's three hashes — what decides whether a build is actually incremental.
  #
  # The property the split exists for: **changing a body must not change the
  # interface hash.** One hash over the whole file would make every dependent
  # rebuild for every edit, and the artifact would buy nothing but a slower
  # first build.
  #
  # *interface* covers what a consumer typechecks against — the exports, the
  # A module's own macro, marked the way every other name it exports is.
  #
  # Crystal has no `pub`, so a shard's macros arrive unmarked and R-2 reads
  # that as "not exported": `quartz_mailer`'s `render` expands to
  # `Kilt.render(…)`, and the consumer stopped on `Kilt does not export
  # 'render'` inside a macro expansion it never wrote.
  #
  # Not the hooks. `included` and `extended` are fired by the compiler at a
  # moment, never called by name, and `pub macro included` is a contradiction
  # in terms.
  MACRO_HOOKS = {"included", "extended", "inherited", "method_added", "finished"}

  def self.exported_macro(source : String) : String
    written = macro_line(source)
    # An iyi module's macros are written `pub macro` and travel as their own
    # text, so this is only about the other language's: `pub pub macro
    # described(declaration)` is `can't apply \`pub\` to pub`, and
    # `bench/samples_roundtrip.sh` said so on the derive sample.
    return source if written.starts_with?("pub ")
    return source unless written.starts_with?("macro ")

    name = macro_name(source)
    return source if name.empty? || MACRO_HOOKS.includes?(name)
    doc = source.size - undocumented_macro(source).size
    "#{source[0, doc]}pub #{source[doc..]}"
  end

  # A macro as the artifact carries it: its source, with the doc comment
  # written above it as comment lines, which is where a reader of the
  # declarations finds it and how `mod context` shows it. `Macro#to_s` is
  # the macro alone, so `iyi doc std/derives` showed `pub macro
  # described(declaration)` without the two lines that say what it does.
  # The hashes are taken without them (`undocumented_macro`): a doc edit
  # moves neither, as it moves neither for a def.
  def self.macro_source(a_macro : Macro) : String
    source = a_macro.to_s
    doc = a_macro.doc
    return source if doc.nil? || doc.empty?
    String.build do |io|
      write_doc io, doc, ""
      io << source
    end
  end

  # A carried macro's first line, `pub macro twice(x)`, past its doc.
  def self.macro_line(source : String) : String
    source.each_line do |line|
      text = line.strip
      return text unless text.starts_with?('#')
    end
    ""
  end

  # The name a call writes: `twice` for `pub macro twice(x)`.
  def self.macro_name(source : String) : String
    rest = macro_line(source).lchop("pub ").lchop("macro ").lstrip
    String.build do |io|
      rest.each_char do |char|
        break if char.whitespace? || char == '('
        io << char
      end
    end
  end

  # A carried macro's doc comment, as `Signature#doc` holds a def's.
  def self.macro_doc(source : String) : String
    source.lines.take_while(&.starts_with?('#')).map(&.lchop('#').lchop(' ')).join('\n')
  end

  # A carried macro without its doc comment.
  def self.undocumented_macro(source : String) : String
    source.lines(chomp: false).skip_while(&.starts_with?('#')).join
  end

  # Imports' names that resolve their annotations, and which modules this
  # one imports. A body is not in it, so editing one leaves every dependent's
  # own artifact valid.
  #
  # *implementation* covers what a consumer *compiles*: the bodies that travel
  # because it has to specialise them, and the module's initialiser, which is
  # spliced into the consuming program and runs there. IV.3 says a change here
  # need not make a dependent re-typecheck, only re-codegen; at module
  # granularity there is no way to say that, so a dependent that has one of
  # these edges is invalidated whole and told nothing finer.
  #
  # *source* is IV.3's Private — private types, ordinary bodies, everything
  # that is neither of the above. At module granularity that is the module's
  # own source text, which is also the thing that answers the first question a
  # cache has: does this artifact still describe the file it was written from.
  #
  # **Computed from the front end alone**, before codegen. An artifact written
  # by a `--no-codegen` build and one written by a full build describe the same
  # module and must hash the same, or a build that typechecks would invalidate
  # the artifact a build that generates code had just written.
  record Hashes,
    interface : String = "",
    implementation : String = "",
    source : String = "" do
    def self.empty : Hashes
      new
    end

    def empty? : Bool
      interface.empty? && implementation.empty? && source.empty?
    end
  end

  # One edge of the import DAG, with what the module on the far end hashed to
  # when this one was compiled against it (IV.3).
  #
  # The hashes are what makes an artifact a cache rather than a claim: a build
  # that finds `app/box.iyimod` can ask whether the `std/list` it describes is
  # the `std/list` this build has, and read the artifact only if it is.
  #
  # Both hashes, because a consumer depends on both halves of what a module
  # gives it. The interface is what its own declarations were typechecked
  # against; the implementation is the bodies it specialised and the
  # initialiser it spliced in, which it compiled into its own object code.
  record ImportEdge,
    module_name : String,
    interface : String = "",
    implementation : String = "",
    exported : Bool = false

  # A cache key rather than a signature, which is why MD5 is enough and why the
  # compiler's own vendored copy is the one to use: `.iyimod` decides what to
  # rebuild. It says nothing about who wrote an artifact, and a build does
  # read ones it did not write - a library's, from the workspace's `mods/` -
  # trusting them as it trusts source (SPEC.md IV.2a).
  def self.digest(value : String) : String
    ::Crystal::Digest::MD5.hexdigest(value)
  end

  # iyi: what the section table records so a damaged section is refused rather
  # than compiled against (IV.1, format v19).
  #
  # A single flipped byte in an artifact used to build: seven times out of ten
  # it landed somewhere that changed nothing, and the other three reached the
  # linker, which failed with a message that never mentioned the artifact. A
  # compiled artifact travels — copied into a CI cache, downloaded, restored
  # from a backup — and the reader is the last place that can still tell.
  #
  # Per section rather than per file, because a front-end read seeks past the
  # object code and hashing the whole file would put the largest section back
  # on the path this format exists to keep short. A section that is not read is
  # not checked, and nothing is compiled against it either.
  def self.checksum(payload : Bytes) : UInt64
    bytes = ::Crystal::Digest::MD5.digest(payload)
    value = 0_u64
    8.times { |index| value = (value << 8) | bytes[index] }
    value
  end

  # IV.3's hashes for *artifact*, whose module was read from *source*.
  #
  # Taken from what the artifact carries rather than from the file it came
  # from, which is what makes the interface hash mean anything: it is over the
  # exports themselves, so an edit that does not reach them does not move it,
  # and every dependent stays valid.
  def self.hashes_for(artifact : Artifact, source : String) : Hashes
    interface = IO::Memory.new
    interface.write encode_exports(artifact, docs: false)
    write_strings interface, artifact.usings
    # The edges by name, because which modules resolve a signature's names is
    # part of what that signature means — not their hashes, which are what a
    # *dependent* records about this module and would make this one move for a
    # change it does not see.
    # `pub` rides the name: re-exporting (or ceasing to re-export) an
    # import changes what a consumer may reach through this module,
    # which is interface in R-1's own sense.
    write_strings interface, artifact.imports.map { |edge| edge.exported ? "pub #{edge.module_name}" : edge.module_name }
    # Beside the imports and for the reason they are there: a require is what
    # brings the types an exported signature names into existence, so changing
    # one changes what those signatures mean.
    write_strings interface, artifact.requires
    # And what each function reaches of module state: a dependent's spawn
    # is placed by it, so a change to it is a change to what a dependent
    # compiled, and the dependent is built again (SPEC.md III.4.15).
    artifact.reaches.try { |reaches| interface.write encode_reaches(reaches) }

    implementation = IO::Memory.new
    implementation.write encode_mono_bodies(artifact)
    # With the bodies rather than with the exports: a macro is not reachable
    # from another module, and editing one changes what a consumer compiles.
    # Without their doc comments, as the exports are hashed without theirs.
    implementation.write encode_macro_bodies(artifact, docs: false)
    write_string implementation, artifact.initialiser
    implementation.write_byte(artifact.has_initialiser ? 1_u8 : 0_u8)

    Hashes.new(
      interface: digest(interface.to_s),
      implementation: digest(implementation.to_s),
      source: digest(source),
    )
  end

  # The value the `compiler_version` field is compared against.
  #
  # An equality test rather than a range, because IV.5 rejects and rebuilds an
  # artifact rather than migrating it. What the two sides have to agree on is
  # the **released version**: two builds of iyi 0.1.0 read each other's
  # artifacts, which is what makes a `.iyimod` something to hand to somebody
  # rather than a file that only its own build can open. The target and the
  # flags are checked beside this one and are no less part of the answer.
  #
  # A development version keeps the build commit, and that is not caution. A
  # released number names one compiler; `0.2.0-dev` names every compiler
  # between two releases, and two of those can disagree about anything at all.
  # So the rule is stated by what the version *is*: named releases interoperate,
  # the versions between them do not.
  def self.compiler_version : String
    version = Config.iyi_version
    if version.ends_with?("-dev") && (commit = Config.build_commit)
      "#{version}+#{commit}"
    else
      version
    end
  end

  # One exported function's signature — a `pub def` (R-2).
  #
  # Types are carried as the **source text of the annotation the author wrote**,
  # not as a rendering of the inferred `Iyi::Type`. R-2 is what makes that
  # sound: everything a module exports carries full parameter and return types,
  # so the annotation *is* the signature and there is nothing to infer. It is
  # also the more robust choice — the reader parses it with the same parser that
  # read the source, instead of a second grammar invented for this file.
  #
  # An empty *return_type* means none was written. A constructor is the ordinary
  # case — its result is its type and nobody annotates it — so this is recorded
  # as absent rather than filled in with a type the author never wrote.
  #
  # A parameter is one whole parameter as written — `name : Type = default`,
  # `*rest : T`, `to target : T`. Splitting it into a name and a type lost the
  # rest, and the rest is not decoration: a default value changes the arity a
  # consumer sees, and dropping it makes calls that compile against the source
  # fail against the artifact.
  #
  # *block_parameter* is `& : Elem -> Bool` and empty when there is none. It is
  # here because a consumer cannot type a block without it. With the body gone
  # there is no `yield` left to infer from, so the annotation is the only thing
  # that says what the block receives and returns — which is R-2 reaching a
  # place it was not obviously about.
  #
  # *free_variables* is `forall U`, without which a return type naming `U` does
  # not resolve on the far side. *required* is `abstract def`: a requirement an
  # impl has to satisfy (II.6) rather than something a consumer may call.
  record Signature,
    name : String,
    receiver : String,
    parameters : Array(String),
    block_parameter : String,
    return_type : String,
    free_variables : Array(String),
    required : Bool,
    # iyi: `"private"` for a method the type keeps to itself, empty otherwise.
    #
    # A generic's methods are compiled by the consumer, from the bodies that
    # travel with them — and a body calls the methods beside it.
    # `Radix::Node(T)#initialize` calls `compute_priority`, which `Node` keeps
    # private, so the consumer had a declaration it could not compile. Written
    # `private def` the name is reachable from the bodies it travels with and
    # from nowhere else, which is what it was in the shard.
    visibility : String = "",
    # iyi: the doc comment above the `def`, verbatim — III.7's `Docs`
    # answer, carried beside the signature it explains so the two cannot
    # drift. Empty when the author wrote none; a consumer of `--json` or
    # `mod context` renders it, and a model reading the surface gets the
    # intent line with the shape.
    doc : String = "",
    # iyi: the annotations written above the `def`, as source text.
    #
    # `@[::Primitive(:binary)]` is the one that made this necessary. A def
    # wearing it has no body — the instruction *is* the body, and the compiler
    # puts one there — so `iyi_collect_type_methods`' "anything whose body is
    # a `Primitive` is the compiler's" read it as the compiler's and dropped
    # it. It is the module's: `std/float` declares the whole `@[Primitive]`
    # matrix for `Float32` the way the prelude does for `Float64`, and a
    # consumer that read the artifact got a `Float32` with no arithmetic at
    # all — `wrong number of arguments for 'Float32#+' (given 1, expected 0)`,
    # about the prelude's unary `+`, which was the only one left.
    #
    # Text, like `TypeDecl#annotations` beside it and for the same reason: an
    # annotation is source a reader parses back, and translating it through a
    # record would be a second spelling of something that already has one.
    annotations : Array(String) = [] of String,
    # iyi: `forall T : Show`'s bounds, as `{name, trait}` pairs, and `where
    # Elem : Show`'s, both as written. A bound is part of the signature (II.7
    # rule 3), checked where a call matches (II.6 §3), and the artifact
    # carried the names alone: `def render(x : T) : String forall T` and
    # `def shown : String`, so a consumer reading the artifact accepted
    # `Pair.new(Dog.new, Dog.new).shown` for a `Dog` that never implemented
    # `Show` and printed `dog,dog`, where the source build refused it.
    free_variable_bounds : Array({String, String}) = [] of {String, String},
    where_bounds : Array({String, String}) = [] of {String, String}

  # A type the module declares: `pub struct`, `pub class`, `pub trait` — and,
  # since the object code started travelling, the ones it does not export.
  #
  # Not `pub enum`, which the parser refuses: `pub` takes a def, a class, a
  # struct and a trait and nothing else. There is no `enum` in the prelude or
  # in any sample, so nothing has asked (SPEC.md IV.2).
  #
  # *visibility* is what was written, and it is what keeps R-2b true on the far
  # side: a type carried without `pub` is declared by the consumer and reachable
  # from nowhere, which is exactly what it is when the module is read from
  # source. An unexported type travels at all because the module's own machine
  # code refers to it — `Array(Secret):type_id` is resolved from a definition in
  # the consuming program, and a program can only number a type it has.
  #
  # A type nobody may call travels as its name, its kind and its fields, and
  # its methods stay behind: the consumer has no way to reach them, and the
  # module's own object code already defines them. That is also why carrying
  # them would be worse than useless — R-2's block rule would start refusing
  # modules over a private method's unannotated block.
  #
  # For a trait, *methods* is what the trait requires and supplies — II.6's
  # abstract requirements and the signatures (not bodies) of its defaults,
  # which is what a consumer needs to check an impl against. For a struct or
  # class it is the exported methods declared on it.
  #
  # *assoc_types* is kept apart from *type_parameters* because II.6 keeps them
  # apart: a parameter is chosen by whoever implements the trait and an
  # associated type is answered by the impl. Both are type variables of the
  # same type internally, so a reader that merged them would ask an impl of
  # `Enumerable` to supply `Elem` at the `impl` line, which is the one place
  # II.6 says it does not go.
  #
  # *fields* is the type's own instance variables, `{"@items", "Array(T)"}`.
  #
  # An implementation detail that has to travel anyway, which IV.2 admits in as
  # much: a consumer allocates the type, and allocating needs its size. Left
  # out, a consumer read `pub struct List(T)` as a struct with no fields and
  # generated a `List(Int32)::new` that allocated nothing while the module's
  # own code wrote to `@items`. That is not a missing feature, it is memory
  # corruption waiting for the rest of `ObjectCode` to stop failing at link.
  #
  # Inherited fields are not here. They belong to the supertype's declaration,
  # and a consumer that has this type has that one too.
  # *types* is what this type declares in turn. A nested type belongs to its
  # container rather than to the module's surface (R-2 governs the unit's own
  # body), so it is rendered where it was written and carries the visibility it
  # was written with.
  #
  # *value* is what an `alias` is equal to, and it is empty for everything
  # else. An alias has neither a layout nor an id, and it travels anyway,
  # because a declaration that does names it: a carried record's `handler :
  # Handler` is the text the module was written with, and a consumer without
  # the alias reads it as an undefined constant.
  # One class variable of a declaration: what it is called, its type, the
  # value the shard wrote beside it, and the annotations above it.
  #
  # The annotations are the reason this is a record rather than the triple it
  # was. `@[ThreadLocal]` is not decoration: a thread-local class variable is
  # reached through a function that hands back a per-thread address, and one
  # the consumer declared without it is a different global from the one this
  # artifact's object code writes to. `gcry` has eleven, and a consumer got
  # `relocation R_X86_64_TPOFF32 cannot be used against symbol
  # 'Gcry::Heap::mark_worker'` - the link asking for a thread-local that
  # nobody had declared thread-local.
  record ClassVarDecl,
    name : String,
    type : String,
    value : String,
    annotations : Array(String) = [] of String

  record TypeDecl,
    name : String,
    kind : String,
    type_parameters : Array(String),
    assoc_types : Array(String),
    supertraits : Array(String),
    # iyi: `{"@items", "Array(T)", ""}` — the name, the type, and the default
    # the shard wrote, empty where it wrote none.
    #
    # The default has to be *here* rather than beside the fields, because a
    # field's place in this list is its place in the type's layout, and the
    # module's own object code was compiled against that layout. Carried in
    # `class_vars` — which renders the same `name : type = value` line — the
    # defaulted fields all moved to the end, `DB::Pool(T)`'s `@factory` changed
    # offset, and db's own `Database#initialize` wrote a proc where the
    # consumer read an array.
    fields : Array({String, String, String}),
    methods : Array(Signature),
    visibility : String = "pub",
    types : Array(TypeDecl) = [] of TypeDecl,
    value : String = "",
    macros : Array(String) = [] of String,
    # iyi: an enum's members, `{"Small", "0"}`. Its own field rather than a
    # reading of `fields`, because a member is not a field: it has a value where
    # a field has a type, and the two render differently and mean differently.
    #
    # And a reopened `lib`'s constants, which are the same shape and the same
    # line: `EVP_PKEY_RSA = 6`. A `lib` has no enum of its own to confuse them
    # with, and a name with a value beside it is one thing however it was
    # declared.
    members : Array({String, String}) = [] of {String, String},
    # iyi: the type's own class variables, `{"@@seen", "Int32", "0"}` — name,
    # resolved type, and the initialiser as written, empty when it has none.
    #
    # Beside `fields` because it is the same kind of thing one level up: not
    # part of the surface a consumer writes against, and something the consumer
    # has to *allocate*. A class variable is a global, the methods that read it
    # travel as machine code referring to it by name, and the global itself
    # lives in a main module that never travels — so without this a module with
    # one failed R-1's own round trip on an undefined symbol.
    #
    # Its own field rather than a reading of `fields`, and for the reason
    # `members` is: it renders differently and means differently. A field is
    # allocated per instance and has no value here; a class variable is
    # allocated once and its value is half of what has to arrive.
    class_vars : Array(ClassVarDecl) = [] of ClassVarDecl,
    # iyi: what this class inherits from, empty when it inherits from the root
    # its kind implies.
    #
    # The edge and not decoration. A subclass's `fields` are its *own* — the
    # inherited ones come with the superclass — so a class that lost its `<`
    # arrived missing both the fields and the methods above it: the consumer
    # said `undefined method 'tag' for Shard::Derived`.
    #
    # And a type id is assigned by walking that same tree, so a consumer with a
    # missing edge does not merely lose a method: it *numbers the tree
    # differently*, and a match against a virtual type — which compares an id
    # against the range its subclasses occupy — would answer wrongly and link
    # cleanly. That is why the edge travels rather than the ranges.
    superclass : String = "",
    # iyi: the modules this type includes, by name.
    #
    # The same edge as `superclass` and the same argument, one word further:
    # a class that lost its `include` is not the module's type any more.
    # Kemal's handlers `include HTTP::Handler`, `HANDLERS` is an
    # `Array(HTTP::Handler)`, and a consumer that never saw the include said
    # `type must be HTTP::Handler, not Kemal::InitHandler` — and, where it was
    # not asked that directly, dispatched a virtual call to whichever subtype
    # it *did* know: `handler.class.to_s` answered `HTTP::CompressHandler` for
    # seven handlers in a row.
    #
    # Written back as `include` lines rather than into `supertraits`. A trait
    # list is iyi's own `:` syntax and means something R-2b checks; this is
    # what the shard wrote, in the language it wrote it in.
    includes : Array(String) = [] of String,
    # iyi: a `lib`'s `fun` lines, as the shard wrote them, and its external
    # variables' `$name : Type` lines beside them: a body the consumer
    # compiles reads `LibC.daylight` as it calls `LibC.opendir`, and with
    # only the `fun`s here it said `undefined fun 'daylight'` (#204). Lines
    # of text in the same section, so the format version is as it was: an
    # artifact written without them stops at that same error, and a reader
    # that predates them parses them as the source they are.
    #
    # Text rather than a `Signature`, for the reason `macros` is text: a `fun`
    # has a shape no `def` has — a C name beside Crystal's, a return
    # that is not optional, and no receiver, no block, no visibility — and
    # rendering one back through a record built for methods would be a
    # translation with nothing to gain by it.
    #
    # Why they travel at all is a correction. The first reading was that a
    # `fun` is a C symbol: `BN_new` is resolved by the system linker against
    # `-lcrypto`, so a consumer that never calls one needs no declaration, and
    # what it needed from a reopened `lib` was only to be able to *name* the
    # types. That is true of the object code this artifact carries and false of
    # the bodies it carries — a body the consumer compiles makes the call
    # itself, so the consumer needs the declaration to make it with.
    # `openssl_ext`'s `PKey.read` travels, and it said `undefined fun
    # 'pem_read_bio_rsa_private_key' for LibCrypto`.
    funs : Array(String) = [] of String,
    # iyi: the annotations written above this declaration, as source text.
    #
    # One of them, and the reason it has to travel is the correction to
    # `Libs`. That section carries *names* on the argument that everything a
    # link line needs is already on the consumer's own copy of `@[Link]` — true
    # of a `lib` the library declares, and false of one only the shard has,
    # where there is no other copy. `sqlite3` writes `@[Link("sqlite3")] lib
    # LibSQLite3`, the consumer's copy of that lib arrived bare, nothing asked
    # for `-lsqlite3`, and the link ended on `sqlite3_value_text`. And the
    # ones only a macro reads, because a def using `{{@type}}` is expanded
    # again on the far side: `@[Shop::Priced] class Report` arrived bare and
    # its `{{ @type.annotation(Shop::Priced) }}` answered false there (see
    # `Iyi::Compiler#iyi_read_annotations`).
    #
    # Text, like `macros` and `funs` beside it: an annotation is source a
    # reader parses back, and translating it through a record would be a second
    # spelling of something that already has one.
    annotations : Array(String) = [] of String,
    # iyi: the doc comment above the declaration, verbatim — see
    # `Signature#doc`.
    doc : String = "",
    # iyi: whether this module writes `extend self` (SPEC.md IV.2).
    #
    # `Artifact#module_extends_self` says it of the module a boundary is *of*.
    # A shard nests them: `module Backtrace::Parser; extend self; def parse` is
    # called as `Parser.parse`, and a declaration that carried the instance
    # method alone left a consumer with `undefined method 'parse' for
    # Backtracer::Backtrace::Parser:Module`. It showed when the body that calls
    # it began to travel (III.6) — before that, the call was inside the
    # producer's object code and no consumer ever resolved the name.
    #
    # The word rather than a second copy of every method on the metaclass:
    # `extend self` is what the shard wrote, one line says it, and the compiler
    # on the far side does with it what the compiler here did.
    extends_self : Bool = false,
    # iyi: the imports' names written inside this type's body, as
    # written (R-2b).
    #
    # `Artifact#usings` carries the module unit's own, and those are the
    # only ones that used to travel because they were the only ones thought
    # to reach a consumer. A type reopened under a foreign name is the
    # exception: `class ::File` is not lexically inside the unit, so the
    # unit's imports do not reach it and the file writes a second one
    # inside the class. Without it the consumer reads `def self.size(path :
    # String | Path)` and answers "undefined constant Path... this file has
    # not written `using`" (the keyword `import X::{...}` replaced), about
    # a directive eleven lines above.
    usings : Array(String) = [] of String

  # How a body is found again on the far side.
  #
  # A container plus the whole of what distinguishes one overload from another,
  # which is the *side of the type*, the name, the parameter list and the
  # block. Text rather than an index, because an index is a promise that two
  # builds walked the same declarations in the same order, and nothing in the
  # format makes that true.
  #
  # The side was missing, and `Log` is written the way that finds it: a
  # `{% for %}` loop writes `def info(*, exception : Exception)` on the
  # instance and another writes `def self.info(*, exception : Exception)` on
  # the class. Same container, same name, same parameters, no block — one key,
  # and the second body took it. The consumer read `Log#info` as
  # `Top.info(exception: exception)`, which is `Log#info` calling itself, and
  # said `recursive block expansion: blocks that yield are always inlined`.
  # *ordinal* is which of several identical signatures this is, counting from
  # zero in the order they were written.
  #
  # One container may hold two definitions of one signature, and Crystal has a
  # word for reaching the earlier one: `previous_def`. `db` writes a macro that
  # redefines `around_query_or_exec` with a body calling the definition it
  # replaced, and keyed on the signature alone the second body took the first's
  # place — so the consumer read one definition whose body named a previous one
  # it did not have: `there is no previous definition of
  # 'around_query_or_exec'`.
  #
  # Written only when it is not zero, so the ordinary key — the only key, for
  # every container that redefines nothing — reads as it did.
  def self.mono_body_key(container : String, signature : Signature,
                         ordinal : Int32 = 0) : String
    String.build do |io|
      io << container << '#'
      io << signature.receiver << '.' unless signature.receiver.empty?
      io << signature.name
      io << '(' << signature.parameters.join(", ") << ')'
      io << signature.block_parameter
      io << '#' << ordinal if ordinal > 0
    end
  end

  # The ordinal of each signature in *methods*, parallel to it.
  #
  # Both sides count the same way — the producer as it writes the bodies and
  # the reader as it renders the declarations — because that is what makes a
  # position a name. See `mono_body_key`.
  def self.mono_body_ordinals(methods : Array(Signature)) : Array(Int32)
    seen = Hash(String, Int32).new(0)
    methods.map do |signature|
      key = mono_body_key("", signature)
      ordinal = seen[key]
      seen[key] = ordinal + 1
      ordinal
    end
  end

  # The container half of the key, for an impl.
  def self.mono_body_container(trait_name : String, type_name : String) : String
    "#{trait_name} for #{type_name}"
  end

  # One `(Trait, Type)` pair this module provides.
  #
  # This is the record II.4 depends on: it lets a consumer answer "does
  # `Customer` implement `ToJSON`?" without reading `Customer`. R-3 is what
  # makes the answer complete rather than merely available — an impl may only
  # live in the trait's module or the type's module, so the pairs are always
  # findable from one of two files a consumer already has, and IV.4's argument
  # that no two modules can define the same impl rests on the same rule.
  #
  # The pair alone says the impl exists; the rest is what it takes to state it
  # again on the far side. `impl Enumerable for List(T) forall T` answering
  # `type Elem = T` is four separate things — a trait, a target, the impl's own
  # parameters, and the answers — and an artifact that carried only the first
  # two would leave a consumer knowing `List` enumerates something without
  # knowing what.
  #
  # *methods* is what the impl defines. They are the impl's rather than the
  # target's: `impl Cmp for Int32` puts `cmp` on a prelude type, which is a
  # type this module does not export and cannot describe. Recording them
  # against the target would lose them entirely for every impl written in the
  # trait's module, which R-3 allows and `std/traits` is made of.
  record ImplRecord,
    trait_name : String,
    type_name : String,
    trait_arguments : Array(String),
    free_variables : Array(String),
    free_variable_bounds : Array({String, String}),
    assoc_types : Array({String, String}),
    methods : Array(Signature)

  # What a module offers another module: `Exports` in IV.1's table.
  #
  # Deliberately not everything the module contains. Bodies of ordinary `pub`
  # functions stay out, and so does everything unexported, because a consumer
  # that could reach them would come to depend on an implementation detail —
  # and because a name left unmarked has to be *unreachable*, or these
  # metadata would not be enough to compile against (IV.2).
  #
  # ## What is not here yet
  #
  # Layout templates, type descriptors and constants. Field lists are here, and
  # were the exception that proves the rule: a consumer can typecheck a call
  # against a signature without knowing how the receiver is laid out, and it
  # cannot *allocate* one.
  # *carried_functions* is the other half of the sentence above, and it arrived
  # for the same reason a type the module keeps to itself did: a body that
  # travels calls them. `run` takes a block, so the consumer compiles it, and
  # `run` calls a `helper` the module never exported. They are rendered without
  # `pub`, so the consumer declares them and may not name them — which is what
  # they are when the module is read from source.
  record Exports,
    functions : Array(Signature),
    types : Array(TypeDecl),
    impls : Array(ImplRecord),
    carried_functions : Array(Signature) = [] of Signature,
    # iyi: the module's own class variables, the ones owned by the module
    # rather than by a type inside it. Same triple as `TypeDecl#class_vars`
    # and there for the same reason — a class variable is a global, and the
    # global lives in a main module that does not travel.
    #
    # Its own field because there is nowhere else for it: a module is not a
    # `TypeDecl`. `module Backtracer; class_getter(configuration)` is the case
    # — `Backtracer::configuration` was undefined at the end of a build that
    # had every one of the shard's *types* and their class variables.
    class_vars : Array(ClassVarDecl) = [] of ClassVarDecl do
    def self.empty
      new([] of Signature, [] of TypeDecl, [] of ImplRecord)
    end

    def empty?
      functions.empty? && types.empty? && impls.empty? && carried_functions.empty? &&
        class_vars.empty?
    end
  end

  # One object file: the machine code for the definitions on one type.
  #
  # The unit is a whole object file rather than a filtered part of one because
  # codegen already splits that way — every method is emitted into the LLVM
  # module of the type that owns it, one object file per type. Measured on the
  # Kemal port: 23 units, and **no symbol is defined by two of them**. So "this
  # module's own definitions" is expressible as a set of whole units, which is
  # what makes carrying them a matter of copying bytes rather than of teaching
  # codegen a second way to lay out a program.
  #
  # *name* is the type whose unit this is, as codegen named it —
  # `Kemal::Router::Router`, or `Std::List::List(Int32)` for an instantiation.
  # Kept as the type name and not as the mangled filename because the filename
  # is a function of the name plus this compiler's own escaping rules, and the
  # name is the thing that means something on the far side.
  record ObjectUnit,
    name : String,
    code : Bytes
  # GC_DESIGN.md Stage 1: the pointer map of one type, so a collector reads
  # an object's shape out of the artifact instead of discovering it at run
  # time. Heap-layout precision is the one REQUIREMENT SPEC.md II.5 makes of
  # the collector design, and this record is where it is kept.
  #
  # *type_id* is the design's key, and it carries the producing build's
  # numbering. The section keys its entries by the type's NAME for the reason
  # `TypeIds` is names rather than values: the numbering belongs to the
  # consuming program, so a consumer re-keys by name to its own ids.
  #
  # *alloc_size* is what an allocation of the type occupies: the LLVM
  # struct's size, tail padding included. *scan_cap* is the unrounded
  # instance size, the end of the last field. It caps the conservative
  # fallback a collector takes when it finds no layout for an object, so the
  # fallback word-scans real fields and stops before tail padding.
  #
  # *scan_offsets* is every byte offset in the object that holds a pointer
  # word: reference fields, `Pointer(T)` fields, a proc's context word, and
  # the pointer words inside inlined struct, tuple and static array fields,
  # flattened to the object they sit in. A mixed union field contributes the
  # pointer words of every arm, because which arm is live is runtime
  # business; over-marking retains, and under-marking loses.
  #
  # The offsets are u32. They were u16, which capped a mapped object at 64
  # KiB and refused the one type in this tree that is bigger: `Gcry::Heap`
  # holds a pointer word at byte offset 464,024, and a shard whose own heap
  # cannot be described is a shard that cannot cross a boundary. The
  # runtime table has always been u64 words, so the widening is the
  # artifact's alone.
  #
  # The offsets describe the object as it is laid out today, type id word
  # included. When Stage 2 puts the mark word header on live objects the
  # map shifts with it, and that migration is Stage 2's.
  #
  # *noscan_offsets* is empty today, on purpose, and a guess would be worse.
  # The design's two examples do not classify yet: a weak reference is
  # registration-based (Boehm's disappearing links), with nothing in the type
  # system marking the field, and an `Array(Int32)` buffer's pointee holds no
  # pointers, which a headered collector already gets for free because raw
  # buffer memory carries no type id to recurse into. What noscan *means* is
  # Stage 6's to say; until then the empty list says nothing falsely.
  record TypeLayout,
    type_id : Int32,
    alloc_size : UInt32,
    scan_cap : UInt32,
    scan_offsets : Array(UInt32),
    noscan_offsets : Array(UInt32)

  # What a `.iyimod` says about the module it was built from.
  #
  # Only the parts the compiler can already produce. This grows a field at a
  # time as the sections above are filled in, and each addition is a format
  # version bump rather than an optional field, because a half-understood
  # artifact is the failure mode IV.1 exists to avoid.
  class Artifact
    # The module path as written in `module a/b`, e.g. `app/greeter`.
    getter module_name : String

    # Absolute path of the source this was built from. Diagnostic only — a
    # consumer must never need it, since needing it is the thing R-1 forbids.
    getter source_path : String

    # The compiler that wrote it. IV.5: must match exactly.
    getter compiler_version : String

    getter target_triple : String

    # The build flags that were in effect, sorted. A prelude analysed under one
    # set of flags cannot be adopted by a build under another (see the daemon's
    # `prelude_cache_key`), and the same is true here: macros branch on flags.
    getter flags : Array(String)

    # The modules this one imports, in the order the DAG edges were recorded,
    # each with what it hashed to when this module was compiled against it.
    # III.5's initialisation order is derivable from these.
    # Settable, because an edge's hashes are filled in once every module in the
    # build has been described: what a dependency compiled here hashes to is
    # not known while this artifact is being built (IV.3).
    property imports : Array(ImportEdge)

    # The same, as module paths — which is all a reader that only wants to load
    # them needs.
    def import_names : Array(String)
      imports.map &.module_name
    end

    # Whether the module has top-level code that has to run (III.5).
    #
    # In the artifact because it is what a consumer cannot find out any other
    # way: the initialiser is not a declaration, so it is not in this file and
    # a module read from here contributes none. Without the flag a build links
    # a program whose module never set itself up — correct-looking, and wrong.
    # With it, the build is refused and says so.
    getter has_initialiser : Bool

    # The imports' names the module writes, as written (II.3).
    #
    # Not part of the module's surface — nothing here is reachable through it —
    # but part of what its surface *means*. A signature is stored as the
    # annotation the author wrote, and `pub def handle(ctx : Context)` resolves
    # `Context` through an import further up the file. The annotation travels;
    # so must what resolves it.
    getter usings : Array(String)

    # What another module may reach. See `Exports`.
    getter exports : Exports

    # The machine code for this module's own definitions. See `ObjectUnit`.
    #
    # Empty when the build that wrote this generated no code — `--emit-iyimod`
    # is allowed on a `--no-codegen` build, and an artifact from one carries
    # declarations and nothing to link. That is a build that produced no object
    # code rather than a module that has none, and the two are told apart by
    # the flag the build was given rather than by anything in the file.
    #
    # Settable, and the only field that is, because it is the only one that is
    # not known when the artifact is described. Everything else comes out of
    # semantic analysis; this comes out of codegen, which runs after — and the
    # rest has to be built before it, so that a rule broken in a signature is
    # reported without waiting for a link that was never going to happen.
    property object_code : Array(ObjectUnit)

    # The bodies a consumer has to compile itself, by `mono_body_key`.
    #
    # The two exceptions IV.2 already allows, arriving: a method of a generic
    # type and a trait's default method are both specialised by whoever uses
    # them, so no producer can emit their machine code and the body is the only
    # thing that can travel. Everything else keeps its body to itself.
    #
    # Carried as **source text**, like the declarations and for the same
    # reason: the parser that read the module is the one that should read it
    # back. IV.1's table says serialised typed IR, which is the faster answer
    # and the one with a second grammar to keep correct; it can replace this
    # without changing what travels.
    getter mono_bodies : Hash(String, String)

    # The macros this module declares, as source text.
    #
    # A macro has no machine code to arrive as, and a body that travels may
    # call one: the consumer compiles `run`, `run` writes `twice(n)`, and
    # `twice` is a macro of the module that `run` came from. Without them the
    # artifact is refused on a name its own module has.
    #
    # All of them, rather than the ones somebody marked: `pub` does not take a
    # macro, so none of these is reachable from outside — they are here for the
    # bodies that travel to expand against, exactly as the unexported defs
    # beside them are here to typecheck against.
    #
    # Source text, like the bodies and the initialiser and for the same reason:
    # IV.1's table says serialised AST, which is the faster answer and the one
    # with a second grammar to keep correct.
    getter macro_bodies : Array(String)

    # The module's own top-level code, as source text. Empty when it has none.
    #
    # The one part of a module that is neither a declaration nor the body of
    # one, and the part III.5 is about: it has to *run*, in DAG order, before
    # anything that imports this module. It travels because nothing else can
    # produce it — a consumer that never opens the source cannot invent the
    # module's constants, its proc literals, or the statements between them.
    #
    # Rendered back into the module's own namespace by `declarations`, so it
    # arrives where it was written and takes its place in the import order like
    # any module read from source. `has_initialiser` stays for what this cannot
    # carry: code inside a *type* body, which belongs to the type.
    getter initialiser : String

    # Where the nodes of each body in `mono_bodies` were written, by the same
    # key, and of the `initialiser`. See `SourcePosition`.
    #
    # Out of IV.3's implementation hash, as a doc comment is out of the
    # interface hash: an edit above a body moves where its nodes were written
    # and leaves what a consumer compiles from it as it was. The bytes of the
    # body are hashed, and a dependent rebuilds when they change.
    getter body_positions : Hash(String, Array(SourcePosition))
    getter initialiser_positions : Array(SourcePosition)

    # The module's overview: the comment written above its `module` line
    # (`Compiler.module_doc_of`), empty when there is none. The parser has no
    # node to hang it on - a blank line between it and the header detaches a
    # doc comment, and std/set's is written that way - so it is read from the
    # source the module was compiled from.
    #
    # Out of IV.3's hashes, as an item's doc comment is out of the interface
    # hash: a consumer compiles nothing from it, and an edit to it must leave
    # every dependent's artifact valid.
    getter doc : String

    # The types this module's object code refers to a type id of, by name.
    #
    # A type id is an external reference — the number belongs to the program,
    # not to the module — so the unit that travels here leaves
    # `Array(Item):type_id` undefined and the consumer's `_main` defines it.
    # It can only define an id for a type it has, and `Array(Item)` exists in
    # the producing build because of a body that stays behind: nothing the
    # consumer reads would ever make it. So the name travels and the consumer
    # instantiates it, which is enough — the type has to be *numbered*, not
    # used.
    #
    # Names rather than numbers, for the reason the section exists: two
    # programs number their types differently, and an artifact that carried a
    # value would be carrying this build's numbering into somebody else's.
    #
    # Settable alongside `object_code`, and for the same reason: which ids a
    # unit refers to is not known until it has been generated.
    property type_ids : Array(String)

    # The constants this module's object code reads, by name.
    #
    # A constant is initialised only where something read it, and on the far
    # side of an artifact the only reader is machine code the consumer did not
    # compile — so nothing marked `Kemal::Dsl::APP` used and nothing defined it,
    # while every exported method in the unit called through it. The names
    # travel and the consumer marks them used, which puts them back on the
    # ordinary path: their initialiser is already in the module's own top level
    # and already runs in III.5's order.
    #
    # Settable alongside `object_code`, and for the same reason.
    property constants : Array(String)
    # The pointer maps of the types this module owns, as `(name, layout)`
    # pairs sorted by name. See `TypeLayout`.
    #
    # Settable alongside `object_code`, and for the same reason: a byte
    # offset is LLVM's answer about a lowered type, which does not exist
    # until codegen has run. From a `--no-codegen` build this is empty,
    # exactly as the object code is absent from one.
    property layouts : Array({String, TypeLayout})

    # What the synthesised regex constants above were made from.
    #
    # `constants` carries a name, and for every other constant in it a name is
    # the whole of what a consumer needs: it already has Crystal's, and the ones
    # this module declared arrive in the initialiser that travels as source. A
    # regex literal's constant is neither. Nobody wrote it — the compiler makes
    # one per literal, named for the literal's own bytes — and `$` is not legal
    # in a constant, so it cannot travel through the source channel at all.
    #
    # A consumer handed only the name has nothing to define, and defining
    # nothing is what left `undefined constant ::$Regex:...` at the end of a
    # build that had every declaration it needed. So the pattern and the flags
    # come too, and the consumer builds the constant under the name its object
    # code reads.
    #
    # Empty unless a body that travelled held a regex literal, which makes it
    # empty for every module built under iyi's prelude: a `.iyi` file has no
    # runtime `Regex` and its literals are refused where they are expanded.
    #
    # Settable alongside `object_code`, and for the same reason.
    property regexes : Array(RegexConst)

    # The class variables this module's object code refers to, as
    # `Owner::@@name`.
    #
    # `constants` asked of a global. A class variable's global is defined in
    # the main module, and a main module is the one part of a build that never
    # travels — so the methods that read one arrived as machine code referring
    # to a symbol nothing defined, and a module with a `@@seen` failed R-1's
    # own round trip.
    #
    # Two kinds of name are in here and the consumer treats them alike. One is
    # this module's own, whose declaration travels with its type in
    # `TypeDecl#class_vars`; the other is the library's — a shard that calls
    # `String#upcase` refers to `Unicode::@@upcase_ranges` — and the consumer
    # already has that declaration, having compiled the same library. Either
    # way what is owed is the same: the global, emitted.
    #
    # The declaration alone does not do it, which is why both exist. A
    # `@@cache : String? = nil` has its nil initialiser dropped before an
    # artifact is written, so the consumer read the declaration, made no
    # initialiser from it, and codegen emitted nothing.
    #
    # Settable alongside `object_code`, and for the same reason.
    property class_vars : Array(ClassVarRef)

    # The types this module's object code asks `~match<T>` about, by name.
    #
    # `type_ids` asked of a match. A match against a union or a virtual type is
    # a comparison against a range of the program's own type ids, so the
    # function belongs to the program and cannot be carried as code: a copy
    # compiled by the producer would compare the consumer's ids against the
    # producer's numbers and answer wrongly with no symptom. The name travels
    # and the consumer builds the function with its own numbering.
    #
    # A virtual one the consumer could have found for itself, by taking the
    # virtual form of every class it numbers. A **union** it could not:
    # `(Char | Iyi::Keyword | String | Nil)` is a type the producer's code
    # formed, and no walk over the consumer's program arrives at it.
    #
    # Settable alongside `object_code`, and for the same reason.
    property match_types : Array(String)

    # The symbols this module's object code reads the value of, by name. See
    # `Section::SymbolLiterals`. Settable alongside `object_code`.
    property symbol_literals : Array(String)

    # The symbols this module's object code defines.
    #
    # A consumer compiles what an artifact does not define, and this is the
    # only thing that answers which those are. An artifact defines **more than
    # it declares** — its own units call methods from Crystal's library, so
    # `Kemal::RouteHandler`'s unit calls `FilterHandler#next=` and `next=` is
    # `HTTP::Handler`'s — and **less than its types suggest**, because a method
    # like `Reference::new` is instantiated per receiver and exists only where
    # something reached it.
    #
    # Three rules were tried before this and each was wrong on one side.
    # Assuming the artifact has whatever its types could answer left
    # `Kemal::FilterHandler^Reference::new` undefined; assuming the reverse made
    # it a duplicate symbol; compiling a private copy in the consumer put the
    # definition where `_main` could not see it. A list is not a rule and does
    # not have a wrong side.
    #
    # Settable alongside `object_code`, and for the same reason.
    property symbols : Array(String)

    # iyi: the `lib`s this module's object code calls into. See `Section::Libs`.
    #
    # Settable alongside `object_code`, and for the same reason: it is a fact
    # about the units, and the units do not exist until codegen has run.
    property libs : Array(String)

    # iyi: the shard's own top-level `def`s. See `Section::TopLevel`.
    #
    # Their bodies are in `mono_bodies`, keyed on `TOP_LEVEL_CONTAINER` — a
    # name no namespace can have, because a module path is `[a-z][a-z0-9]*` and
    # a type name starts with a capital, so nothing else can key against it.
    property top_level : Array(Signature)

    # iyi: the shard's own top-level `fun`s, as source.
    #
    # A `fun` written outside every namespace is a C symbol with a body, and
    # neither half of it can travel the way a `def` does: the declaration
    # belongs at the consumer's global scope - inside a module it is `can only
    # declare fun at lib or global scope` - and the machine code is in the
    # *main* module of the build that made it, which never travels. So the
    # source crosses and the consumer compiles it, which is what already
    # happens to a top-level `def`'s body.
    #
    # `gcry` writes two, one per worker thread it starts by `pthread_create`,
    # and its own object code calls them by their C names: without this a
    # consumer's link ended on `undefined symbol: gcry_mark_worker_main`.
    property top_level_funs : Array(String)

    # iyi: what the shard added to types it does not own. See
    # `Section::Reopened`.
    #
    # Each `name` is written `::Absolute::Path`, because that is what it is: a
    # type of the *library's*, reopened. Carrying it is not the same as
    # carrying the type — `types` deliberately holds none of the library's, so
    # that a consumer replaying the requires is not told about `HTTP::Server`
    # twice — and this says only what the shard put there.
    property reopened : Array(TypeDecl)

    # Whether this module was compiled against Crystal's standard library
    # rather than iyi's prelude — `--crystal`.
    #
    # Recorded rather than inferred from `requires`, because a module can be
    # built with `--crystal` and require nothing, and it is still compiled
    # against a different `String`. Two libraries define types of the same
    # names with different layouts and different method symbols, so a program
    # cannot hold one module of each: the link would succeed on the names that
    # happen to agree and be wrong about the rest. Checked on import, beside
    # the version, the target and the flags (IV.5).
    property crystal_library : Bool

    # Whether the step that puts object code in this artifact ran to the end.
    #
    # `crystal tool bind` writes the declarations and a second build fills them,
    # and that second build compiles a *keep file* naming every method a
    # consumer might call. A shard can hold code its own compilation never
    # types — `openssl_ext` has a `LibCrypto` call whose argument is a pointer
    # too deep — and asking for everything is what finds it. The build dies, and
    # what is left on disk is an artifact with every declaration and no machine
    # code at all.
    #
    # Indistinguishable, without this, from one that legitimately has none: an
    # `abstract class` with no subclass in its own shard carries no object code
    # and is complete. So the fill step says it finished, and a consumer of an
    # unfinished boundary is refused rather than handed a hundred undefined
    # symbols with no cause named.
    #
    # True by default, and that is not a convenience: only the two-step path
    # can leave a boundary half-written, so only the step that starts it says
    # so. An artifact anybody else builds — a spec's, a `--no-codegen` build's —
    # is as finished as it was ever going to be.
    property filled : Bool

    # Whether the build that wrote this artifact generated no code at all -
    # `--emit-iyimod` on a `--no-codegen` build.
    #
    # Not `filled`: that says a step of `iyi tool bind` died, and this says
    # nothing was ever going to put machine code here. Without it the two
    # artifacts a consumer could not link looked like a complete one, and
    # `iyi run --use-iyimod mods main.iyi` against a module written with
    # `--no-codegen` ended in 19 `LNK2019: unresolved external symbol`
    # lines about `Kit::Api`, naming the file nowhere. A front-end build
    # reads it as it reads any other: its declarations are all it wants.
    property declarations_only : Bool

    # The package name the module's types live under, empty for a module of
    # no package: `iyi_web` for `codec.iyi` of `github.com/x/iyi-web`, whose
    # types are `IyiWeb::Codec` in every build (SPEC.md III.7). The header
    # below writes `module codec`, and the reader puts it under this name,
    # which the object code's symbols already spell.
    property package_name : String

    # The reason of the module's `@[Unsafe("why")]`, or empty when it is not
    # marked (SPEC.md III.13). A consumer reads it so the module's travelling
    # bodies, typed again there, are allowed what they were here, and a tool
    # lists a program's unsafe modules from its artifacts alone.
    property unsafe : String

    # Whether this artifact's root is a *class* rather than a module.
    #
    # It decides one thing and it is structural: a module's declarations are
    # wrapped in a `module <path>` header, and for a class root that header
    # camelcases to the class's own name — so the class was declared *inside* a
    # module of the same name and every type under it gained a level.
    # `Widget::Part` became `Widget::Widget::Part`, and a consumer told to
    # number `Widget::Part` could not name it.
    #
    # A class root needs no header, because the class is the namespace. iyi's
    # parser wraps a file in its module only when a header is there, so leaving
    # it out puts the declarations where they belong — and a `ClassType` is a
    # `ModuleType`, so everything that looks a module unit up by name still
    # finds it.
    property class_root : Bool

    # Whether the module this artifact is of writes `extend self`.
    #
    # A `--crystal` boundary reopens a module of the other language, where a
    # module is a mixin: a module function is written `def self.` and an
    # instance method is not, and the header says nothing. iyi's own header
    # *is* `extend self`, so a boundary read under it put the module into its
    # own metaclass — `module Random` has `abstract def next_u` for its
    # includers to answer, and its metaclass answered nothing: `abstract def
    # Random#next_u() must be implemented by Random:Module`, on a program whose
    # only line was `import random`.
    #
    # So the header no longer supplies it and this carries it instead, which is
    # the honest place for it: whether a module extends itself is a fact about
    # the module. `module Shard; extend self; def make(...)` is a module
    # function on both sides of the boundary because of this line.
    #
    # True by default, because an artifact written by anything but `tool bind`
    # is a module of iyi's own and iyi's module header is `extend self`. Only
    # `tool bind` has a shard to ask, and it asks.
    property module_extends_self : Bool

    # Under `--crystal`, the library files this module required, in the order
    # it required them.
    #
    # A module compiled against Crystal's library is compiled against the types
    # that library defines, and its object code refers to them by name — a type
    # id, a constant, a method symbol. The consumer defines those names, and it
    # can only define the ones its own program has. A module that required
    # `uri` and a consumer that did not left `URI::Error.class:type_id`
    # undefined at link time: a name from a library the consumer had never
    # heard of, in an object file it did not compile.
    #
    # So the requires travel with the module and the consumer replays them,
    # which makes the consumer's program a superset of the producer's. The
    # *numbering* is still the consumer's — that is what `TypeIds` is for — so
    # this adds types rather than importing anybody else's ids.
    #
    # Empty for a module built under iyi's own prelude, which has no `require`.
    property requires : Array(String)

    # IV.3's three hashes. See `Hashes`.
    #
    # Settable because they are computed *from* the rest of the artifact: the
    # interface hash is over the exports this record already carries, so it can
    # only be taken once they are in it.
    property hashes : Hashes

    # IV.3's inputs for a boundary: `<md5> <path>` per file `tool bind` read.
    # Empty for a module compiled from its own source, whose one file the
    # source hash already answers for. See `Section::Inputs`.
    property inputs : Array(String)

    # Where each spawn written in the module runs (SPEC.md III.4.16). See
    # `Section::Spawns`.
    property spawns = [] of SpawnRecord

    # The `Unit.new` and `SharedProc.of` calls the build pinned (heap22).
    property pins = [] of PinRecord

    # What each function reaches of module state (SPEC.md III.4.15). Nil
    # when the section is absent, which a consumer reads as "not known".
    # See `Section::Reaches`.
    property reaches : Array(ReachRecord)? = nil

    # What the module's object code calls in other modules' units. See
    # `Section::Demands`. Settable alongside `object_code`.
    property demands = [] of Demand

    def initialize(@module_name, @source_path, @compiler_version, @target_triple,
                   @flags, @imports, @usings = [] of String, @exports = Exports.empty,
                   @object_code = [] of ObjectUnit, @has_initialiser = false,
                   @mono_bodies = {} of String => String, @initialiser = "",
                   @type_ids = [] of String, @hashes = Hashes.empty,
                   @constants = [] of String, @macro_bodies = [] of String,
                   @requires = [] of String, @crystal_library = false,
                   @class_root = false, @filled = true,
                   @module_extends_self = true,
                   @regexes = [] of RegexConst, @class_vars = [] of ClassVarRef,
                   @match_types = [] of String, @symbols = [] of String,
                   @top_level = [] of Signature, @top_level_funs = [] of String,
                   @reopened = [] of TypeDecl, @libs = [] of String,
                   @layouts = [] of {String, TypeLayout},
                   @inputs = [] of String, @symbol_literals = [] of String,
                   @declarations_only = false, @package_name = "", @unsafe = "",
                   @body_positions = {} of String => Array(SourcePosition),
                   @initialiser_positions = [] of SourcePosition, @doc = "")
    end
  end

  # The `mono_bodies` key a top-level `def`'s body is stored under.
  TOP_LEVEL_CONTAINER = "::"

  # Writes *artifact* to *path*, atomically.
  #
  # Atomic because a half-written artifact that a later build reads as valid is
  # the worst failure a build cache has: it is wrong, it is cached, and nothing
  # about it looks broken. Written to a sibling temporary and renamed, so a
  # reader sees either the old file or the new one.
  def self.write(artifact : Artifact, path : String) : Nil
    sections = [] of {Section, Bytes}
    sections << {Section::Header, encode_header(artifact)}

    # Second, right behind the header, because a build deciding what to rebuild
    # reads these and nothing else: the section table lets it stop here.
    sections << {Section::Hashes, encode_hashes(artifact)} unless artifact.hashes.empty?

    sections << {Section::Imports, encode_imports(artifact)}

    # With the imports, because it is the same question asked of the other
    # world: what has to be loaded before these declarations mean anything.
    unless artifact.requires.empty?
      sections << {Section::Requires, encode_requires(artifact)}
    end

    # Beside the requires, and for the staleness check rather than for the
    # consumer's program: these are the files the boundary was written from.
    unless artifact.inputs.empty?
      sections << {Section::Inputs, encode_strings(artifact.inputs)}
    end

    sections << {Section::Exports, encode_exports(artifact)}

    # Beside the declarations it introduces, for the verbs that read both.
    sections << {Section::Doc, artifact.doc.to_slice} unless artifact.doc.empty?

    # After the declarations, for `iyi mod dump` and the next build of this
    # module, which compares its own verdicts with these.
    unless artifact.spawns.empty? && artifact.pins.empty?
      sections << {Section::Spawns, encode_spawns(artifact.spawns, artifact.pins)}
    end

    # Whenever it is known, empty or not: its presence is what says the
    # module's functions reach nothing else.
    if reaches = artifact.reaches
      sections << {Section::Reaches, encode_reaches(reaches)}
    end

    unless artifact.demands.empty?
      sections << {Section::Demands, encode_demands(artifact.demands)}
    end

    # Between the declarations and the machine code, which is where it belongs:
    # a front-end reader needs it and a linker does not.
    # Before the bodies, because a body may call one of them and a reader that
    # stops early should have the smaller thing.
    unless artifact.macro_bodies.empty?
      sections << {Section::MacroBodies, encode_macro_bodies(artifact)}
    end

    unless artifact.mono_bodies.empty?
      sections << {Section::MonoBodies, encode_mono_bodies(artifact)}
    end

    unless artifact.initialiser.empty?
      sections << {Section::Initialiser, encode_initialiser(artifact)}
    end

    # Behind the two texts it places.
    unless artifact.body_positions.empty? && artifact.initialiser_positions.empty?
      sections << {Section::SourcePositions, encode_source_positions(artifact)}
    end

    # With the object code rather than with the declarations, because it is
    # about the object code: a front-end reader has nothing to link and so
    # nothing to number.
    unless artifact.type_ids.empty?
      sections << {Section::TypeIds, encode_type_ids(artifact)}
    end

    unless artifact.constants.empty?
      sections << {Section::Constants, encode_constants(artifact)}
    end
    # With the object code rather than with the declarations, for the reason
    # `TypeIds` sits here: a front-end reader has nothing to number, and so
    # nothing to lay out.
    unless artifact.layouts.empty?
      sections << {Section::Layouts, encode_layouts(artifact)}
    end

    # Right behind the names it completes, and read the same way: what a
    # consumer has to build before it can read them.
    unless artifact.regexes.empty?
      sections << {Section::Regexes, encode_regexes(artifact)}
    end

    unless artifact.class_vars.empty?
      sections << {Section::ClassVars, encode_class_vars(artifact)}
    end

    unless artifact.match_types.empty?
      sections << {Section::MatchTypes, encode_match_types(artifact)}
    end

    unless artifact.symbol_literals.empty?
      sections << {Section::SymbolLiterals, encode_strings(artifact.symbol_literals)}
    end

    unless artifact.symbols.empty?
      sections << {Section::Symbols, encode_symbols(artifact)}
    end

    unless artifact.libs.empty?
      sections << {Section::Libs, encode_libs(artifact)}
    end

    unless artifact.reopened.empty?
      sections << {Section::Reopened, encode_reopened(artifact)}
    end

    unless artifact.top_level_funs.empty?
      sections << {Section::TopLevelFuns, encode_strings(artifact.top_level_funs)}
    end
    unless artifact.top_level.empty?
      sections << {Section::TopLevel, encode_top_level(artifact)}
    end

    # Last, and omitted when there is nothing in it. A consumer reading
    # `Exports` seeks past this section rather than through it, and the further
    # it sits from the header the less of the file a front-end-only build has
    # to touch — object code is by far the largest thing in here.
    unless artifact.object_code.empty?
      sections << {Section::ObjectCode, encode_object_code(artifact)}
    end

    Dir.mkdir_p(File.dirname(path))
    temporary = "#{path}.#{Process.pid}.tmp"
    begin
      File.open(temporary, "wb") do |file|
        file.write MAGIC
        file.write_bytes FORMAT_VERSION, FORMAT
        file.write_bytes sections.size.to_u32, FORMAT
        sections.each do |(kind, payload)|
          file.write_bytes kind.value, FORMAT
          file.write_bytes 0_u16, FORMAT # padding, keeps entries 8-byte aligned
          file.write_bytes payload.size.to_u32, FORMAT
          file.write_bytes checksum(payload), FORMAT
        end
        sections.each { |(_, payload)| file.write payload }
      end
      File.rename temporary, path
    rescue ex
      File.delete?(temporary)
      raise ex
    end
  end

  # iyi: a section read is a section checked (format v19).
  private def self.verify(path : String, section : Section?, payload : Bytes, sum : UInt64) : Nil
    return if checksum(payload) == sum
    name = section ? section.to_s : "an unknown"
    raise Error.new("#{path}: the #{name} section is damaged, its checksum does " \
                    "not match what was written. Rebuild it with `--emit-iyimod`")
  end

  # What one entry of the section table takes in the file: kind, padding,
  # length, checksum.
  TABLE_ENTRY_SIZE = 16

  # The magic, the format version and the section table.
  #
  # The table is held to the file before anything is allocated from it. A
  # count is four bytes anybody can write, and so is a length: sixteen bytes
  # that said "two thousand million sections" were a 32 GiB table asked of
  # the allocator before the first entry was read, and one entry that said
  # "4 GiB" was that much zeroed memory before the read that would have
  # found the file ended. So the entries the count names have to be in the
  # file, and the sections they describe have to fit in what follows them;
  # a reader past this point allocates no section larger than the file.
  private def self.read_table(file : File, path : String) : Array({UInt16, UInt32, UInt64})
    magic = Bytes.new(MAGIC.size)
    file.read_fully?(magic) || raise Error.new("#{path} is too short to be a .iyimod")
    raise Error.new("#{path} is not a .iyimod") unless magic == MAGIC

    format_version = file.read_bytes(UInt32, FORMAT)
    unless format_version == FORMAT_VERSION
      raise Error.new("#{path} is .iyimod format v#{format_version}, this compiler writes v#{FORMAT_VERSION}")
    end

    count = file.read_bytes(UInt32, FORMAT)
    room = file.size.to_u64 - file.pos
    if count.to_u64 * TABLE_ENTRY_SIZE > room
      raise Error.new("#{path} is truncated: its table names #{count} sections and " \
                      "#{room} bytes follow it, which is room for #{room // TABLE_ENTRY_SIZE}")
    end
    table = Array({UInt16, UInt32, UInt64}).new(count) do
      kind = file.read_bytes(UInt16, FORMAT)
      file.read_bytes(UInt16, FORMAT) # padding
      {kind, file.read_bytes(UInt32, FORMAT), file.read_bytes(UInt64, FORMAT)}
    end

    room -= count.to_u64 * TABLE_ENTRY_SIZE
    claimed = table.sum(0_u64) { |(_, length, _)| length.to_u64 }
    if claimed > room
      raise Error.new("#{path} is truncated: its table says its sections are #{claimed} " \
                      "bytes together and #{room} bytes follow the table")
    end
    table
  end

  # What a build needs to decide whether to read the rest of *path* (IV.3): the
  # header, the hashes, and the edges with what they were compiled against.
  #
  # Everything else is seeked past. That is the section table earning its keep
  # on the path it matters most: a staleness check that had to page in the
  # exports and the object code to answer would cost more than the analysis it
  # saves, and it runs for every module in the graph including the ones it is
  # about to decide are fine.
  record Summary,
    module_name : String,
    # The file the artifact was written from. A module's path is its file's
    # path, so a reader that finds a *different* file at that path is looking
    # at a name that moved rather than at a file that changed.
    source_path : String,
    compiler_version : String,
    target_triple : String,
    flags : Array(String),
    hashes : Hashes,
    imports : Array(ImportEdge),
    # The files a boundary was written from, `<md5> <path>` each. A staleness
    # check reads these where a module compiled from source reads the one file
    # at its module path. See `Section::Inputs`.
    inputs : Array(String) = [] of String,
    # Which library the artifact was built under, so a refusal can name the
    # verb that rebuilds it: `iyi bind` for a boundary, `--emit-iyimod` for a
    # module of one's own.
    crystal_library : Bool = false,
    # The package name its types live under (`Artifact#package_name`), so a
    # manifest that renames the package makes the artifact stale.
    package_name : String = ""

  def self.read_summary(path : String) : Summary
    File.open(path, "rb") do |file|
      table = read_table(file, path)

      header = nil
      hashes = Hashes.empty
      imports = [] of ImportEdge
      inputs = [] of String

      table.each do |(kind, length, sum)|
        section = Section.from_value?(kind)
        unless section == Section::Header || section == Section::Hashes ||
               section == Section::Imports || section == Section::Inputs
          file.skip length
          next
        end

        payload = Bytes.new(length)
        file.read_fully?(payload) || raise Error.new("#{path} ends inside a section")
        verify(path, section, payload, sum)
        case section
        when Section::Header  then header = decode_header(payload)
        when Section::Hashes  then hashes = decode_hashes(payload)
        when Section::Imports then imports = decode_imports(payload)[:imports]
        when Section::Inputs  then inputs = decode_strings(payload)
        end
      end

      unless header
        raise Error.new("#{path} has no header section")
      end

      Summary.new(header[:module_name], header[:source_path],
        header[:compiler_version], header[:target_triple], header[:flags],
        hashes, imports, inputs, header[:crystal_library], header[:package_name])
    end
  rescue ex : Overclaim
    raise unreadable(path, ex.message)
  rescue ex : Error
    raise ex
  rescue ex : IO::EOFError
    # iyi: a `.iyimod` is the one input here that nobody typed, and this
    # reader assumed it was one this compiler had written. Truncate one and
    # `skip` raised `IO::EOFError` with a stack trace, naming no file and
    # reading as a compiler bug rather than as a damaged file.
    raise Error.new("#{path} is truncated: it ends in the middle of a .iyimod")
  rescue ex : IO::Error
    # The file, not the artifact: no permission to it, gone between the
    # caller's check and this read, or a directory where a file was named.
    # All of them used to come back as the damaged-artifact sentence, which
    # prescribed a rebuild that cannot help - a rebuilt file is no more
    # readable - and carried the exception's class name and the runtime's own
    # wording, which names this reader's open mode rather than what happened.
    raise Error.new("#{path} cannot be read: #{ex.os_error.try(&.message) || "it could not be opened"}")
  rescue ex
    raise unreadable(path, ex.message)
  end

  private def self.unreadable(path : String, why : String?) : Error
    Error.new("#{path} is not a readable .iyimod: #{why || "its bytes are not the ones this reader expects"}. " \
              "It is damaged, or was written by something that is not this " \
              "compiler; rebuild it with `--emit-iyimod`")
  end

  # The spawns the artifact at *path* recorded (`Section::Spawns`), with the
  # flags and target it was built for, which say whether its verdicts and a
  # new build's are about the same program: a build under `-Dgc_none` has
  # no threads and places every spawn in its unit. Reads the header and the
  # one section and seeks past the rest. Nil for a file this compiler
  # cannot read - another format, a damaged one - which the build that asks
  # is about to replace anyway.
  def self.read_spawns(path : String) : {Array(String), String, Array(SpawnRecord)}?
    File.open(path, "rb") do |file|
      table = read_table(file, path)
      header = nil
      spawns = [] of SpawnRecord
      table.each do |(kind, length, sum)|
        section = Section.from_value?(kind)
        unless section == Section::Header || section == Section::Spawns
          file.skip length
          next
        end
        payload = Bytes.new(length)
        file.read_fully?(payload) || return nil
        verify(path, section, payload, sum)
        if section == Section::Header
          header = decode_header(payload)
        else
          spawns = decode_spawns(payload)
        end
      end
      header ? {header[:flags], header[:target_triple], spawns} : nil
    end
  rescue Error | IO::Error
    nil
  end

  # Reads the artifact at *path*.
  #
  # Rejects rather than migrates: a file from another format or compiler version
  # is an error the caller answers by rebuilding it (IV.5).
  #
  # *want_object_code* is false by default because the reader that matters most
  # is `import`, and it is a front-end reader: it needs the declarations and has
  # no use for the machine code. Reading it anyway would put the largest section
  # in the file on the path of the pass this artifact exists to make fast.
  def self.read(path : String, want_object_code : Bool = false) : Artifact
    File.open(path, "rb") do |file|
      table = read_table(file, path)

      header = nil
      imports = {imports: [] of ImportEdge, usings: [] of String}
      exports = Exports.empty
      object_code = [] of ObjectUnit
      mono_bodies = {} of String => String
      macro_bodies = [] of String
      initialiser = ""

      type_ids = [] of String
      constants = [] of String
      regexes = [] of RegexConst
      class_vars = [] of ClassVarRef
      match_types = [] of String
      symbol_literals = [] of String
      symbols = [] of String
      libs = [] of String
      top_level = [] of Signature
      top_level_funs = [] of String
      reopened = [] of TypeDecl
      requires = [] of String
      hashes = Hashes.empty
      layouts = [] of {String, TypeLayout}
      inputs = [] of String
      spawns = [] of SpawnRecord
      pins = [] of PinRecord
      reaches = nil
      demands = [] of Demand
      doc = ""
      positions = {bodies: {} of String => Array(SourcePosition), initialiser: [] of SourcePosition}

      table.each do |(kind, length, sum)|
        section = Section.from_value?(kind)

        # The table's whole purpose, taken literally: a front-end-only build
        # never wants the object code, and reading it would be the largest read
        # in the file. Seek past it rather than allocate it.
        if section == Section::ObjectCode && !want_object_code
          file.skip length
          next
        end

        payload = Bytes.new(length)
        file.read_fully?(payload) || raise Error.new("#{path} ends inside a section")
        verify(path, section, payload, sum)
        case section
        when Section::Header          then header = decode_header(payload)
        when Section::Imports         then imports = decode_imports(payload)
        when Section::Exports         then exports = decode_exports(payload)
        when Section::ObjectCode      then object_code = decode_object_code(payload)
        when Section::MonoBodies      then mono_bodies = decode_mono_bodies(payload)
        when Section::MacroBodies     then macro_bodies = decode_macro_bodies(payload)
        when Section::Initialiser     then initialiser = String.new(payload)
        when Section::TypeIds         then type_ids = decode_type_ids(payload)
        when Section::Constants       then constants = decode_constants(payload)
        when Section::Regexes         then regexes = decode_regexes(payload)
        when Section::ClassVars       then class_vars = decode_class_vars(payload)
        when Section::MatchTypes      then match_types = decode_match_types(payload)
        when Section::Symbols         then symbols = decode_symbols(payload)
        when Section::Libs            then libs = decode_libs(payload)
        when Section::TopLevel        then top_level = decode_top_level(payload)
        when Section::TopLevelFuns    then top_level_funs = decode_strings(payload)
        when Section::Reopened        then reopened = decode_reopened(payload)
        when Section::Requires        then requires = decode_requires(payload)
        when Section::Hashes          then hashes = decode_hashes(payload)
        when Section::Layouts         then layouts = decode_layouts(payload)
        when Section::Inputs          then inputs = decode_strings(payload)
        when Section::SymbolLiterals  then symbol_literals = decode_strings(payload)
        when Section::SourcePositions then positions = decode_source_positions(payload)
        when Section::Spawns          then spawns, pins = decode_spawns_and_pins(payload)
        when Section::Reaches         then reaches = decode_reaches(payload)
        when Section::Demands         then demands = decode_demands(payload)
        when Section::Doc             then doc = String.new(payload)
        else
          # Written by a later compiler, or a section this one does not need.
          # Skipping is the point of the table.
        end
      end

      unless header
        raise Error.new("#{path} has no header section")
      end

      artifact = Artifact.new(header[:module_name], header[:source_path], header[:compiler_version],
        header[:target_triple], header[:flags], imports[:imports], imports[:usings], exports,
        object_code, header[:has_initialiser], mono_bodies, initialiser, type_ids,
        hashes, constants, macro_bodies, requires, header[:crystal_library],
        header[:class_root], header[:filled], header[:module_extends_self],
        regexes, class_vars, match_types, symbols,
        top_level, top_level_funs, reopened, libs, layouts, inputs, symbol_literals,
        declarations_only: header[:declarations_only], package_name: header[:package_name], unsafe: header[:unsafe],
        body_positions: positions[:bodies], initialiser_positions: positions[:initialiser], doc: doc)
      artifact.spawns = spawns
      artifact.pins = pins
      artifact.reaches = reaches
      artifact.demands = demands
      artifact
    end
  rescue ex : Overclaim
    raise unreadable(path, ex.message)
  rescue ex : Error
    raise ex
  rescue ex : IO::EOFError
    # iyi: a `.iyimod` is the one input here that nobody typed, and this
    # reader assumed it was one this compiler had written. Truncate one and
    # `skip` raised `IO::EOFError` with a stack trace, naming no file and
    # reading as a compiler bug rather than as a damaged file.
    raise Error.new("#{path} is truncated: it ends in the middle of a .iyimod")
  rescue ex : IO::Error
    # The same distinction `read_summary` makes: a file this process cannot
    # open is not a damaged artifact, and the remedy it used to be given -
    # rebuild it - reads it no better.
    raise Error.new("#{path} cannot be read: #{ex.os_error.try(&.message) || "it could not be opened"}")
  rescue ex
    raise unreadable(path, ex.message)
  end

  # Text for `crystal mod dump` — under the eventual `iyi` binary this is
  # `iyi mod dump`, which IV.1 requires rather than merely suggests: a cache
  # format nobody can read is a cache format nobody can debug.
  def self.dump(artifact : Artifact, io : IO) : Nil
    io.puts "module        #{artifact.module_name}"
    io.puts "package       #{artifact.package_name}" unless artifact.package_name.empty?
    io.puts "source        #{artifact.source_path}"
    io.puts "compiler      #{artifact.compiler_version}"
    io.puts "target        #{artifact.target_triple}"
    io.puts "flags         #{artifact.flags.empty? ? "(none)" : artifact.flags.join(", ")}"
    io.puts "doc           #{artifact.doc.lines.size} line(s)" unless artifact.doc.empty?
    if artifact.has_initialiser
      io.puts "initialiser   has code this file cannot carry — cannot be linked against"
    elsif artifact.initialiser.empty?
      io.puts "initialiser   none"
    else
      io.puts "initialiser   #{artifact.initialiser.lines.size} line(s)"
    end
    hashes = artifact.hashes
    unless hashes.empty?
      io.puts "hashes"
      io.puts "  interface      #{hashes.interface}"
      io.puts "  implementation #{hashes.implementation}"
      io.puts "  source         #{hashes.source}"
    end

    unless artifact.inputs.empty?
      io.puts "inputs        #{artifact.inputs.size} file(s) the boundary was written from"
      artifact.inputs.each { |entry| io.puts "  #{entry}" }
    end

    if artifact.imports.empty?
      io.puts "imports       (none)"
    else
      io.puts "imports"
      artifact.imports.each do |edge|
        if edge.interface.empty?
          io.puts "  #{edge.module_name}"
        else
          io.puts "  #{edge.module_name} — interface #{edge.interface}, implementation #{edge.implementation}"
        end
      end
    end

    io.puts "library       #{artifact.crystal_library ? "Crystal's standard library (--crystal)" : "iyi's prelude"}"
    io.puts "unsafe        #{artifact.unsafe}" unless artifact.unsafe.empty?
    io.puts "extend self   #{artifact.module_extends_self}" if artifact.module_extends_self

    unless artifact.requires.empty?
      io.puts "requires"
      artifact.requires.each { |name| io.puts "  #{name}" }
    end

    unless artifact.usings.empty?
      io.puts "names imported"
      artifact.usings.each { |directive| io.puts "  #{scoped_import(directive)}" }
    end

    exports = artifact.exports
    if exports.empty?
      io.puts "exports       (none)"
    else
      io.puts "exports"
      exports.class_vars.each { |class_var| io.puts "  #{dump_class_var(class_var)}" }
      exports.functions.each { |signature| io.puts "  #{render_signature(signature)}" }

      # Named for what they are, because the dump renders an exported def and
      # an unexported one the same way and the difference is the whole point of
      # them being in a list of their own.
      unless exports.carried_functions.empty?
        io.puts "  # not exported, carried for the bodies that travel"
        exports.carried_functions.each { |signature| io.puts "  #{render_signature(signature)}" }
      end

      exports.types.each { |declaration| dump_type_declaration io, declaration, "  " }

      exports.impls.each do |record|
        io.puts "  #{render_impl_header(record)}"
        record.assoc_types.each { |(name, answer)| io.puts "    type #{name} = #{answer}" }
        record.methods.each { |signature| io.puts "    #{render_signature(signature)}" }
      end
    end

    # Only when there are any, so a module that spawns nothing dumps as it
    # did before the section existed.
    unless artifact.spawns.empty?
      io.puts "spawns"
      artifact.spawns.each do |record|
        where = record.owner.empty? ? "(top level)" : record.owner
        verdict = record.parallel ? "parallel" : "in its spawner's unit: #{record.reason}"
        io.puts "  #{where} #{record.line}:#{record.column} #{verdict}#{record.asked ? " (asked)" : ""}#{record.pinned ? " (pinned)" : ""}"
      end
    end
    unless artifact.pins.empty?
      io.puts "pins"
      artifact.pins.each do |record|
        io.puts "  #{record.call} #{record.line}:#{record.column} #{record.reason}"
      end
    end

    # Said either way, since an absent section and an empty one mean
    # opposite things to a consumer (`Section::Reaches`).
    if reaches = artifact.reaches
      if reaches.empty?
        io.puts "reaches       (nothing unsafe)"
      else
        io.puts "reaches"
        reaches.each do |record|
          if record.kind.empty?
            io.puts "  #{record.function} calls into #{record.module_name}, whose artifact does not record what it reaches"
            next
          end
          through = (record.path + [record.use]).map { |step| "`#{step}`" }.join(" → ")
          if record.pin?
            io.puts "  #{record.function} reaches #{record.kind} `#{record.label} : #{record.type}` (module `#{record.module_name}`) through #{through}, which holds `#{record.owning}`, an owning type without `lends:` (a crossing calling it is pinned)"
            next
          end
          io.puts "  #{record.function} reaches #{record.kind} `#{record.label} : #{record.type}` (module `#{record.module_name}`) through #{through}"
        end
      end
    else
      io.puts "reaches       (not recorded)"
    end

    macros = artifact.macro_bodies
    if macros.empty?
      io.puts "macros        (none)"
    else
      io.puts "macros"
      macros.each { |source| io.puts "  #{macro_line(source)}" }
    end

    bodies = artifact.mono_bodies
    if bodies.empty?
      io.puts "mono bodies   (none)"
    else
      io.puts "mono bodies"
      bodies.keys.sort!.each { |key| io.puts "  #{key}" }
    end

    type_ids = artifact.type_ids
    unless type_ids.empty?
      io.puts "type ids"
      type_ids.each { |name| io.puts "  #{name}" }
    end

    constants = artifact.constants
    unless constants.empty?
      io.puts "constants"
      constants.each { |name| io.puts "  #{name}" }
    end
    layouts = artifact.layouts
    if layouts.empty?
      io.puts "layouts       (none)"
    else
      io.puts "layouts"
      layouts.each do |(name, layout)|
        io.puts "  #{name}: type id #{layout.type_id}, #{layout.alloc_size} bytes " \
                "(scan cap #{layout.scan_cap}), scan #{layout.scan_offsets}, " \
                "noscan #{layout.noscan_offsets}"
      end
    end

    # With the pattern, because the name is a digest: a reader looking at
    # `$Regex:5f2b…` in the list above has no way to tell which literal it is.
    io.puts "object code   never filled: the fill step did not finish" unless artifact.filled
    io.puts "object code   none: written by a --no-codegen build" if artifact.declarations_only

    symbols = artifact.symbols
    unless symbols.empty?
      # Named, not counted. A count says a claim was made and this says *what*
      # was claimed, which is the question asked whenever a symbol is undefined
      # at the end of a link — and an opaque cache format is one nobody can
      # debug.
      io.puts "symbols       #{symbols.size} defined by this module's units"
      symbols.each { |symbol| io.puts "  #{symbol}" }
    end

    libs = artifact.libs
    unless libs.empty?
      io.puts "libs"
      libs.each { |name| io.puts "  #{name}" }
    end

    unless artifact.reopened.empty?
      io.puts "reopened"
      artifact.reopened.each do |declaration|
        io.puts "  #{declaration.name} (#{declaration.fields.size} fields, " \
                "#{declaration.methods.size} methods)"
      end
    end

    unless artifact.top_level_funs.empty?
      io.puts "top-level funs"
      artifact.top_level_funs.each { |source| io.puts "  #{source.lines.first? || ""}" }
    end

    unless artifact.top_level.empty?
      io.puts "top-level defs"
      artifact.top_level.each { |signature| io.puts "  #{render_signature(signature)}" }
    end

    match_types = artifact.match_types
    unless match_types.empty?
      io.puts "match types"
      match_types.each { |name| io.puts "  #{name}" }
    end

    symbol_literals = artifact.symbol_literals
    unless symbol_literals.empty?
      io.puts "symbol literals"
      symbol_literals.each { |name| io.puts "  :#{name}" }
    end

    demands = artifact.demands
    unless demands.empty?
      io.puts "demands       #{demands.size} calls into other modules' units"
      demands.each { |demand| io.puts "  #{demand.unit}: #{demand.symbol}" }
    end

    class_vars = artifact.class_vars
    unless class_vars.empty?
      io.puts "class variables"
      class_vars.each do |ref|
        io.puts "  #{ref.name}#{ref.lazy ? " (through its read function)" : ""}"
      end
    end

    regexes = artifact.regexes
    unless regexes.empty?
      io.puts "regex constants"
      regexes.each { |regex| io.puts "  #{regex.name} = /#{regex.pattern}/ (#{regex.options})" }
    end

    object_code = artifact.object_code
    if object_code.empty?
      io.puts "object code   (none)"
    else
      io.puts "object code"
      object_code.each { |unit| io.puts "  #{unit.name} — #{unit.code.size} bytes" }
    end

    # Said out loud on every dump, because a reader has no way to tell a field
    # list that is absent from one that is empty.
    io.puts
    io.puts "note          format v#{FORMAT_VERSION} carries declarations,"
    io.puts "              signatures, field lists in declaration order, the"
    io.puts "              constants and class variables this module's"
    io.puts "              own code reads, the macros and"
    io.puts "              bodies a consumer has to compile for itself and"
    io.puts "              where each was written, the"
    io.puts "              object code of this module's own non-generic"
    io.puts "              types, and the pointer maps of the types this"
    io.puts "              module owns (SPEC.md IV.2, GC_DESIGN.md Stage 1)."
  end

  # The artifact as the iyi declarations it was built from.
  #
  # This is the whole point of the file: `import` reads it and compiles against
  # this text instead of opening the module's source (R-1). It is iyi source
  # rather than an AST because the signatures already are source — the parser
  # that read the module is the one that should read its declarations back, and
  # a second grammar for this file would be a second thing to keep correct.
  #
  # Bodies are absent rather than empty. Every `def` here is a header, and a
  # call against it is typed from its return annotation, which R-2 guarantees
  # is written. That is also the boundary: this is enough to typecheck against
  # and not enough to generate code from, which is why a build that reads
  # artifacts is a front-end-only build until `ObjectCode` exists (IV.1a).
  #
  # Everything is `pub`, because everything in the file is: an unexported name
  # never reached `Exports`, and R-2b needs it to stay unreachable rather than
  # merely unmentioned.
  # The shard's top-level `def`s, as their own text.
  #
  # Separate from `declarations` because there is nowhere in that file for
  # them: it opens with `module <name>` and never closes it, which is what puts
  # everything below into the module. These belong outside it — that is what
  # "top-level" means and it is the whole of why they could not travel — so the
  # reader parses this second text and accepts it where it stands.
  #
  # Empty for every module that has none, which is every iyi module: iyi has no
  # top level to write a `def` at. This is a `--crystal` shard's shape.
  def self.top_level_declarations(artifact : Artifact, io : IO) : Nil
    # The `fun`s first, and with their bodies: this is the one text outside the
    # module, which is the only scope a `fun` can be declared in. See
    # `Artifact#top_level_funs`.
    artifact.top_level_funs.each { |source| io << source << '\n' }

    bodies = Bodies.new(artifact)
    artifact.top_level.each_with_index do |signature, index|
      io << '\n' if index > 0
      render_declaration io, signature, bodies, mono_body_key(TOP_LEVEL_CONTAINER, signature)
    end
  end

  # A recorded scope directive - `std/path::{Path}`, or `std/path` for
  # every name - as the import line that makes it.
  def self.scoped_import(directive : String) : String
    directive.includes?("::") ? "import #{directive}" : "import #{directive}::*"
  end

  def self.declarations(artifact : Artifact, io : IO) : Nil
    write_declarations artifact, io, Bodies.new(artifact)
  end

  # The declarations for a parser: with *pragmas* filled with the places the
  # nodes of the travelling bodies and the initialiser were written, for
  # `Parser#macro_expansion_pragmas=`, each still marked as read from *path*
  # (`Location#artifact`). Answers the lines of the sources that are not on
  # this machine, as they were rendered (`Bodies#travelled_lines`).
  def self.declarations(artifact : Artifact, io : IO::Memory,
                        pragmas : Hash(Int32, Array(Lexer::LocPragma)),
                        path : String) : Hash(String, Hash(Int32, String))
    bodies = Bodies.new(artifact, pragmas, path)
    write_declarations artifact, io, bodies
    bodies.travelled_lines
  end

  private def self.write_declarations(artifact : Artifact, io : IO, bodies : Bodies) : Nil
    # A class root writes no header, and the class below is the namespace. With
    # one, iyi wraps the whole file in a module of the header's name — which
    # for a class root is the class's own name — so `Widget` arrived as
    # `Widget::Widget` and `Widget::Part` was a name the consumer could not
    # reach. See `Artifact#class_root`.
    io << "module " << artifact.module_name << '\n' unless artifact.class_root

    # The module's own imports, restated. A consumer needs them loaded before
    # these declarations mean anything — a signature here can name a type from
    # one of them — and writing them as `import` rather than resolving them
    # here means they are loaded by the same rule as any other import, artifact
    # or source, at most once, cycle-checked.
    unless artifact.imports.empty?
      io << '\n'
      artifact.imports.each do |edge|
        # The facade bit replays as written: the consumer's own semantic
        # visit records the re-export exactly as it would from source.
        io << (edge.exported ? "pub import " : "import ") << edge.module_name << '\n'
      end
    end

    # And the other world's, restated for the same reason and one more: a
    # signature here can name `URI::Params`, and the module's object code calls
    # into that library by name. The consumer has to have compiled it too, or
    # the link fails on a name from a library nobody in this program required
    # (IV.1g, `Requires`).
    unless artifact.requires.empty?
      io << '\n'
      artifact.requires.each { |name| io << "require " << name.inspect << '\n' }
    end

    # The names the module brought into scope, as the import that brings
    # them: the parser keeps that scope inside the module, where it resolves
    # names for these declarations and does not reach whoever reads them.
    # The module is loaded once, however many lines import it.
    unless artifact.usings.empty?
      io << '\n'
      artifact.usings.each { |directive| io << scoped_import(directive) << '\n' }
    end

    # Where the module has it, and *after* the directives above: the parser
    # lifts a leading run of `import` and `require` out of the module the
    # header desugars to, and stops at the first line that is neither. Written
    # above them, this line left every `require` inside the module — which is
    # the fault its own comment in `parse_module_header` describes, `require
    # "json"` under `module web` making json's `class String` mean
    # `Web::String`. See `Artifact#module_extends_self`.
    io << "\nextend self\n" if artifact.module_extends_self && !artifact.class_root

    exports = artifact.exports

    # First, because a macro has to be defined before the code that calls it is
    # read, and the bodies below are full of code that calls them.
    # Marked `pub` here only when they are a shard's, which arrive unmarked
    # and are its surface (see `exported_macro`). An iyi module marked the
    # ones it exports, and the rest are its own: marked here, `macro inner`
    # was callable as `App::Lib.inner` through the artifact while the source
    # said `App::Lib does not export 'inner'`.
    artifact.macro_bodies.each do |source|
      io << '\n' << (artifact.crystal_library ? exported_macro(source) : source) << '\n'
    end

    # Before the functions, because one of them reads it: `Backtracer.configure`
    # yields `configuration`, and the accessor around a lazy `class_getter` is
    # a method like any other.
    unless exports.class_vars.empty?
      io << '\n'
      exports.class_vars.each do |class_var|
        class_var.annotations.each { |source| io << source << '\n' }
        io << render_class_var(class_var) << '\n'
      end
    end

    exports.functions.each do |signature|
      io << '\n'
      # A module's own `pub def` that takes a block ships its body, because the
      # consumer is what instantiates it — the block is the consumer's code.
      # The container is the module's own path.
      render_declaration io, signature, bodies, mono_body_key(artifact.module_name, signature),
        exported: true
    end

    # And the ones it does not export, written as they were written: without
    # `pub`, so the consumer has them and cannot name them. They are here
    # because a body that travels may call one, and a block-taking one brings
    # its body along for the reason every travelling body does.
    exports.carried_functions.each do |signature|
      io << '\n'
      render_declaration io, signature, bodies, mono_body_key(artifact.module_name, signature)
    end

    inheritance_order(exports.types).each do |declaration|
      io << '\n'
      render_type_declaration io, declaration, bodies
    end

    # After the types, because an impl needs its target declared and because
    # the requirement check reads the methods off the target rather than out of
    # the impl's body — which is what lets that body be empty here.
    exports.impls.each do |record|
      container = mono_body_container(record.trait_name, record.type_name)
      io << '\n' << render_impl_header(record) << '\n'
      record.assoc_types.each { |(name, answer)| io << "  type " << name << " = " << answer << '\n' }
      record.methods.each do |signature|
        render_declaration io, signature, bodies, mono_body_key(container, signature), indent: "  "
      end
      io << "end\n"
    end

    # What the shard added to types it does not own, reopened.
    #
    # After everything the shard declares, because an addition names them —
    # `HTTP::Server::Context` gets a `Kemal::ParamParser`. Inside the module
    # text all the same, because each name is written `::Absolute` and reopens
    # the library's own wherever this file is read. See `TypeDecl` and
    # `Section::Reopened`.
    artifact.reopened.each do |declaration|
      io << '\n'
      render_type_declaration io, declaration, bodies
    end

    # Last, so that everything it can name is already declared. Inside the
    # module, because the parser wrapped this whole text in one — which is what
    # puts the module's own code back in the namespace it was written in.
    unless artifact.initialiser.empty?
      io << '\n'
      bodies.write io, artifact.initialiser, artifact.initialiser_positions, lines: false
      io << '\n'
    end
  end

  # The declarations reordered so what a type is written in terms of comes
  # before it.
  #
  # `class Derived < Base` does not resolve if `Base` is below it, and the order
  # these arrive in is the order the producer's walk found them — alphabetical
  # for one root, which puts `Apple < Fruit` the wrong way round as often as
  # the right one.
  #
  # Both edges, because an `include` is resolved where it stands exactly as a
  # `<` is. `db` declares `module BeginTransaction` and a `class Connection`
  # that includes it, alphabetical order puts the class first, and the consumer
  # said `undefined constant BeginTransaction`. Ordering by the superclass
  # alone left every `include` to luck, and the luck held until a shard whose
  # module sorts after its includer.
  #
  # Only siblings, which is the whole of what an order can fix: a name in
  # another namespace is one the consumer already has, or one the boundary
  # declined to carry and left empty. Stable, so two identical builds write the
  # same file (IV.3).
  #
  # Recursive, because a nested list has the same question. A cycle in the
  # inheritance edges cannot happen — a type cannot inherit from or include
  # something written in terms of itself — and one through an alias's names
  # is stopped by `placed`, leaving that pair in its arriving order; a name
  # that matches nothing here simply keeps its place.
  #
  # And the types an alias names, the alias's own and those of every alias
  # written inside the declaration, because overloads resolve one at the
  # top level. `std/toml`'s `Any` declared `alias Type = ... | TOMLDateTime
  # | ...` beside `def initialize(raw : Type)` and `def initialize(value :
  # Int32)`. Adding the second `initialize` orders it against the first,
  # and the comparison resolves `Type` there and then
  # (`AliasType#process_value`, from `Type#restriction_of?`). In the source
  # `TOMLDateTime` was written above `Any` and existed by then; in the
  # artifact `Any` sorts first, and the consumer stopped at "undefined
  # constant TOMLDateTime", qualified or not. See `aliased_in`.
  # The names in a piece of declaration text, `Foo::Bar` counted whole.
  private def self.iyi_names_in(text : String) : Array(String)
    names = [] of String
    current = String::Builder.new
    text.each_char do |character|
      if character.alphanumeric? || character == '_' || character == ':'
        current << character
      else
        found = current.to_s
        names << found unless found.empty?
        current = String::Builder.new
      end
    end
    last = current.to_s
    names << last unless last.empty?
    names
  end

  private def self.inheritance_order(types : Array(TypeDecl)) : Array(TypeDecl)
    return types if types.all? { |declaration| declaration.superclass.empty? && declaration.includes.empty? && declaration.annotations.empty? && aliased_in(declaration).empty? }

    by_name = types.to_h { |declaration| {declaration.name, declaration} }
    ordered = [] of TypeDecl
    placed = Set(String).new

    place = uninitialized TypeDecl -> Nil
    place = ->(declaration : TypeDecl) do
      return if placed.includes?(declaration.name)
      placed << declaration.name

      # Every name in the text, not the text itself. An include may be written
      # with type arguments — `include SessionMethods(Connection, Statement)` —
      # and all three of those names are resolved where the line stands: the
      # module under its bare name, and each argument as itself. Matching the
      # whole text found nothing (`undefined constant SessionMethods`), and
      # matching only the head left the arguments behind it (`undefined
      # constant Statement`).
      # And the annotations above it, which are resolved where they stand
      # too: an `@[Priced]` read back above `annotation Priced` names
      # nothing yet (`TypeDecl#annotations`).
      needed = [declaration.superclass].concat(declaration.includes).concat(declaration.annotations)
      needed.each do |written|
        # Split by hand rather than with a literal: a regex in the compiler's
        # own source is a link against PCRE2, and `bench/dependency_floor.sh`
        # forbids one by name — iyi does not get to need a library it tells
        # programs they can do without.
        iyi_names_in(written).each do |name|
          first = by_name[name]?
          place.call(first) if first && first.name != declaration.name
        end
      end

      # Every segment of an alias's names, not only a sibling's whole name:
      # an alias is written as its author wrote it, so `TOMLDateTime` may as
      # well be `::Std::Toml::TOMLDateTime`, whose sibling is its last
      # segment, or `Outer::Inner`, whose sibling is its first. A segment
      # that merely shares a sibling's name moves that sibling up, which is
      # harmless: it is declared earlier than it had to be.
      aliased_in(declaration).each do |written|
        iyi_names_in(written).each do |name|
          name.lchop("::").split("::").each do |segment|
            first = by_name[segment]?
            place.call(first) if first && first.name != declaration.name
          end
        end
      end

      ordered << declaration
      nil
    end

    types.each { |declaration| place.call declaration }
    ordered
  end

  # What every alias in *declaration* is equal to, as written: its own if it
  # is one, and those of the aliases declared inside it. See
  # `inheritance_order`.
  private def self.aliased_in(declaration : TypeDecl) : Array(String)
    values = [] of String
    values << declaration.value if declaration.kind == "alias" || declaration.kind == "type"
    declaration.types.each { |nested| values.concat aliased_in(nested) }
    values
  end

  # One `def`'s header, as the artifact carries it.
  #
  # A parameter travels whole, and everything that decorates the method travels
  # with it: the splat markers, the block parameter, `forall`, the receiver and
  # `abstract`. Each of those was left out once and each is needed by a
  # consumer that has only this file — a block cannot be typed without its
  # annotation, `Array(U)` does not resolve without the `forall` that
  # introduced `U`, and an `abstract def` a consumer took for a definition is a
  # requirement it would never be told it had missed.
  # *check_block* is R-2's rule, and it applies to what another module reads.
  # A type the module keeps to itself is read by nobody, so its methods travel
  # without it — they are there for a body that travels to typecheck against,
  # not for anyone to call.
  def self.signature(a_def : Def, check_block : Bool = true) : Signature
    # A `private def` is not the module's surface: a consumer cannot call
    # it, so R-2 has nothing to protect there. Its signature still travels,
    # for a body that travels to typecheck against — the same reason a
    # kept-to-itself type's methods do. Asking it for types refused every
    # migrated tree with a `private def helper(x)` in an exported class.
    if check_block && !a_def.visibility.private?
      check_block_annotated a_def
      check_types_written a_def
    end

    parameters = a_def.args.map_with_index do |arg, index|
      a_def.splat_index == index ? "*#{arg}" : arg.to_s
    end
    if double_splat = a_def.double_splat
      parameters << "**#{double_splat}"
    end

    Signature.new(
      name: a_def.name,
      receiver: a_def.receiver.try(&.to_s) || "",
      parameters: parameters,
      block_parameter: a_def.block_arg.try { |arg| "&#{arg}" } || "",
      return_type: a_def.return_type.try(&.to_s) || "",
      free_variables: a_def.free_vars || [] of String,
      required: a_def.abstract?,
      doc: a_def.doc || "",
      visibility: signature_visibility(a_def),
      # As the module wrote them. See `Signature#annotations`.
      annotations: a_def.all_annotations.try(&.map(&.to_s)) || [] of String,
      free_variable_bounds: bound_pairs(a_def.free_var_bounds),
      where_bounds: bound_pairs(a_def.where_bounds),
    )
  end

  # A def's bounds as the `{name, trait}` pairs `Signature` carries, in the
  # order they were written.
  private def self.bound_pairs(bounds : Hash(String, ASTNode)?) : Array({String, String})
    return [] of {String, String} unless bounds
    bounds.map { |name, bound| {name, bound.to_s} }
  end

  # iyi: what a signature carries of a def's visibility - `private`,
  # `protected`, or nothing.
  #
  # `protected` was dropped: from source `Box.new(4).secret` is `protected
  # method 'secret' called for App::Vis::Box`, through the artifact it typed
  # and the link failed on `Box#secret`, a symbol the module never meant
  # anyone outside to ask for. Not an `initialize`'s: the compiler marks
  # every one `protected` once it has made its `new`, and the consumer's
  # compiler does the same with the one it reads.
  private def self.signature_visibility(a_def : Def) : String
    case
    when a_def.visibility.private?                                 then "private"
    when a_def.visibility.protected? && a_def.name != "initialize" then "protected"
    else                                                                ""
    end
  end

  # iyi: R-2 reaches the block parameter (SPEC.md IV.2).
  #
  # An exported `def` that takes a block has to say what the block is. R-2 asks
  # for full parameter and return types so that a consumer never infers
  # anything, and a block is the one parameter whose type used not to be
  # written down: `def namespace(path : String, &)` says a block arrives and
  # nothing about it. Inside the module that is enough, because `yield` is
  # right there. Through an artifact it is not — the body stays behind, and
  # what the block receives, returns, and is evaluated in are all in it.
  #
  # Refused where the module is compiled rather than where it is read, because
  # this is the author's to fix and the consumer would only be able to report
  # that somebody else's module cannot be read.
  #
  # Counted before it was ruled: one exported signature in the samples, Kemal's
  # `Router#namespace`, out of about eighty. That one uses `with sub_router
  # yield` — it changes what `self` means inside the block — which is the case
  # no annotation can express yet either. See SPEC.md IV.2.
  private def self.check_block_annotated(a_def : Def) : Nil
    return unless a_def.block_arity || a_def.block_arg
    return if a_def.block_arg.try(&.restriction)

    a_def.raise <<-MSG
      `#{a_def.name}` is exported and takes a block it does not describe

      R-2 asks an exported signature for full types so that a consumer infers \
      nothing, and a block parameter is a parameter. The body stays in this \
      module, so a module reading `#{a_def.name}` from its `.iyimod` has no \
      `yield` left to infer the block from.

      Annotate it — `& : Elem -> Nil` — or leave the def unexported.
      MSG
  end

  # iyi: R-2 itself, asked in two places.
  #
  # This one is called when the artifact is written, which is where an
  # unchecked export does its damage, and again from the top-level visitor when
  # a module-level `pub def` is declared, which is where the author is. Asking
  # only at the artifact meant `pub def twice(x)` compiled all day and failed
  # the first time somebody packaged the module — a rule of the language
  # reported as a packaging error.
  #
  # "Everything a module exports carries full parameter and return types" was a
  # rule the format assumed and nothing checked. What that cost is paid by the
  # consumer rather than by the author: `pub def greet(name)` compiles, the
  # artifact records `def greet(name)`, and a build that reads it types the call
  # from a return type that is not there. The producer emitted
  # `greet<String>:String` and the consumer asks for `greet<String>:Nil`, so the
  # module's own build is fine and somebody else's fails at the linker, naming a
  # mangled symbol and no rule.
  #
  # `initialize` is exempt: it answers the type it is defined on, and writing
  # that down would be the one annotation a reader cannot get wrong. So is a
  # setter, which answers what it was handed.
  def self.check_types_written(a_def : Def) : Nil
    # A method in an `impl` is not asked twice. The trait already wrote the
    # types down (`abstract def show : String`), the impl is checked against
    # them, and a consumer types the call from the trait rather than from here.
    return if a_def.iyi_from_impl?

    # Nor is one whose body came with it, and this is R-2's own premise rather
    # than an exception to it. The rule is "nothing here can be recovered from
    # the body, because the body is what stays behind" — and a `MonoBodies`
    # entry is the body not staying behind. The consumer compiles it, types the
    # call from it, and emits the symbol itself, so there is no header for a
    # missing annotation to make wrong.
    #
    # `Kemal.run(args = ARGV, trap_signal : Bool = true, &)` is what this is
    # for: it yields, so its machine code was always going to be the consumer's,
    # and `args` is untyped in the shard the same way it is untyped in every
    # program that already calls it.
    #
    # An author's own `pub def twice(x)` is untouched — this flag is set only by
    # `DeclarationMarker`, on a def parsed back out of an artifact.
    return if a_def.iyi_body_travelled?

    # Nor a def a *macro* wrote. R-2 asks the author for types so a
    # consumer infers nothing, and the author of `include
    # JSON::Serializable` never saw `def self.new(pull :
    # ::JSON::PullParser)` — there is no line to annotate. The premise
    # does not hold either: a macro travels in the artifact (R-5) and the
    # consumer expands it again, so these declarations are regenerated on
    # its side rather than read from a header. Refusing them refused every
    # class in a migrated tree that serialises itself.
    return if a_def.location.try(&.filename).is_a?(VirtualFile)

    # The bare `*` that says "everything after me is named" is not a
    # parameter and has nothing to annotate: it is one `Arg` with an
    # empty name at the splat index. `include JSON::Serializable`
    # generates `def initialize(*, __pull_for_json_serializable pull :
    # ::JSON::PullParser)`, and counting the marker refused every class
    # in a migrated tree that serialises itself.
    untyped = [] of String
    a_def.args.each_with_index do |arg, index|
      next if arg.restriction
      next if arg.name.empty? && index == a_def.splat_index
      untyped << arg.name
    end
    unless untyped.empty?
      a_def.raise <<-MSG
        `#{a_def.name}` is exported and does not say what #{untyped.size == 1 ? "`#{untyped.first}` is" : "#{untyped.map { |name| "`#{name}`" }.join(", ")} are"}

        R-2 asks an exported signature for full types, so that a module reading \
        it from a `.iyimod` infers nothing. Nothing here can be recovered from \
        the body, because the body is what stays behind.

        Annotate the parameter, or leave the def unexported.
        MSG
    end

    return if a_def.return_type
    return if a_def.name == "initialize"
    return if a_def.name.ends_with?('=')

    a_def.raise <<-MSG
      `#{a_def.name}` is exported and does not say what it returns

      R-2 asks an exported signature for full types. A consumer types a call to \
      this from the return type alone, since the body stays in this module: \
      without one it infers `Nil`, and the symbol it then asks the linker for is \
      not the symbol this module emitted.

      Annotate the return type, or leave the def unexported.
      MSG
  end

  # iyi: whether a def's answer is written nowhere a consumer reads, so its
  # body has to travel for the consumer to have one: a setter, which R-2
  # lets go without a return type (`check_types_written`) because it answers
  # what it was handed. That is the argument's type at each call, not the
  # parameter's restriction, so no header can say it. Carried as a header,
  # `def n=(v : Int32)` was typed `Nil` on the far side, and the link asked
  # for `n=<Int32>:Nil` where this module had emitted `n=<Int32>:Int32`.
  #
  # And a def whose answer is the receiver's own storage: a body that is one
  # instance variable, or `self`. Codegen answers that call with the field's
  # address rather than a copy (`try_inline_call`), so `h.counter.bump` bumps
  # the counter `h` holds, and a return type says `Counter` and nothing about
  # where it lives. Carried as a header, the consumer called the symbol and
  # bumped a copy: `h.counter.bump -> 1`, where the source build says 2.
  def self.answer_travels?(a_def : Def) : Bool
    return true if a_def.return_type.nil? && a_def.name.ends_with?('=')
    case body = a_def.body
    when InstanceVar then true
    when Var         then body.name == "self"
    else                  false
    end
  end

  # iyi: whether a def is instantiated per call site, so its machine code is
  # the caller's and its body has to travel (SPEC.md IV.1g): it takes a block
  # (`&block : …` or a bare `yield`), which is inlined into it, or it has
  # `forall` parameters, which the caller binds. A forall def was neither, so
  # its body stayed behind: `count(x : T) : Int32 forall T` called as
  # `count(1)` by the producing build carried `count<Int32>` alone, and a
  # consumer's `count("s")` was refused because the artifact's object code
  # "has no symbol for it".
  #
  # Or a parameter written with no type at all (`untyped_parameter?`).
  def self.caller_instantiated?(a_def : Def) : Bool
    caller_bound?(a_def) || untyped_parameter?(a_def)
  end

  # The block and `forall` half of `caller_instantiated?`: the two shapes
  # whose instantiation is the caller's however the declaration is written.
  def self.caller_bound?(a_def : Def) : Bool
    return true if a_def.block_arg || a_def.block_arity
    !!a_def.free_vars.try { |vars| !vars.empty? }
  end

  # iyi: whether a parameter has no written type, which is a free variable
  # nobody named: the def is instantiated at whatever each call passes, so
  # an instantiation is the caller's for the reason a `forall` one is.
  #
  # Left behind as a header, its instantiations went into the module's own
  # unit at the producing build's types, and the artifact served exactly
  # those (issue #134). `std/json`'s `write_or_null(val, b : Builder)` is
  # the case: written from a program whose `lib/thing` serialised an
  # `Item`, `std/json`'s `JSON` unit defined
  # `write_or_null<Lib::Thing::Item, Builder>` and called
  # `*Lib::Thing::Item#to_json<Std::Json::Builder>:Nil` from it. `std/json`
  # does not import `lib/thing`, so nothing ties that call to a unit that
  # defines it: the next build compiled `lib/thing` from source, which never
  # instantiated `to_json` because the only caller was machine code it did
  # not compile, and the link ended on the undefined symbol. A program that
  # serialised a type the producing build never saw was refused at the call
  # instead ("its object code has no symbol for it").
  def self.untyped_parameter?(a_def : Def) : Bool
    a_def.args.any? { |arg| arg.restriction.nil? || arg.restriction.is_a?(Underscore) } ||
      !!a_def.double_splat.try { |arg| arg.restriction.nil? || arg.restriction.is_a?(Underscore) }
  end

  # iyi: whether a parameter's written type admits types it does not name,
  # which makes it a bounded free variable: a trait or module (`x : Shape`
  # is `forall T : Shape` with nothing written), a class something inherits
  # from or its `.class`, or a union holding one. Each call instantiates the
  # def at the type it passes, so that instantiation is the caller's for the
  # reason an untyped one is. `kit/lib`'s `area_of(x : Shape)` called with
  # `lib/thing`'s `Tri` put `area_of<Lib::Thing::Tri>` in `kit/lib`'s unit,
  # calling `*Lib::Thing::Tri#area:Int32`; a later build that compiled
  # `lib/thing` from source and no longer called `area_of` ended its link on
  # that symbol.
  #
  # The body travels already (`Iyi::Compiler#iyi_widened_parameters?`, a
  # superset of this), so a consumer compiles its own; what this decides is
  # where the producer's instantiation lives. A union of types it names
  # admits nothing else and keeps its symbols where they were.
  #
  # Only the written forms that name a type are looked up: `self` is the
  # receiver, and a `typeof` is not this question's to evaluate.
  def self.open_parameter?(owner : Type, a_def : Def) : Bool
    a_def.args.any? do |arg|
      case restriction = arg.restriction
      when Path, Generic, Union, Metaclass
        open_type?(owner.lookup_type?(restriction, allow_typeof: false))
      else
        false
      end
    end
  end

  private def self.open_type?(declared : Type?) : Bool
    return false unless declared
    return false if declared.is_a?(TypeParameter)
    return declared.union_types.any? { |member| open_type?(member) } if declared.is_a?(UnionType)
    declared.module? || declared.is_a?(VirtualMetaclassType) || declared.virtual_type != declared
  end

  # Marks a parsed reconstruction as what it is.
  #
  # A `def` from an artifact is a header: a call to it is typed from its return
  # annotation instead of from the body that is not there. The block parameter
  # is marked used for the same reason — with no body there is no `yield` to
  # infer a block from, so the annotation is what types it, which is the path
  # a def taking `&block : A -> B` and calling it already takes.
  class DeclarationMarker < Visitor
    def visit(node : Def)
      # A def whose body travelled is not a header: the consumer compiles it
      # like any other, which is the whole point of `MonoBodies`. Marking it
      # would turn the body it was given back into an external declaration and
      # leave the symbol undefined again.
      #
      # It is marked as the other thing instead, because the type it is on came
      # from the artifact and codegen reads that as "somebody else's machine
      # code". True of the type's ordinary methods and not of this one.
      unless node.body.is_a?(Nop)
        node.iyi_body_travelled = true
        return false
      end

      # Nor is a def whose body is a machine instruction. `@[Primitive]` is
      # the body — the annotation travelled for exactly that reason — and an
      # instruction is compiled here, per receiver, whoever declared it.
      # Marked as the artifact's it was keyed on the *declaring* type
      # instead: `std/reference_storage` writes
      # `@[Primitive(:pre_initialize)]` on `class ::Reference`, every
      # `Point.unsafe_construct` in the consumer called one symbol compiled
      # for `Reference`, and the program linked, ran, and answered with a
      # pointer into nothing.
      if @primitive
        node.iyi_body_travelled = true
        return false
      end

      node.iyi_from_artifact = true
      node.uses_block_arg = true if node.block_arg.try(&.restriction)
      false
    end

    # An annotation is a sibling of the declaration it is written above, not
    # a property of it, so what the next `Def` is annotated with is what the
    # last one seen said.
    @primitive = false

    def visit(node : Annotation)
      @primitive = node.path.names.last? == "Primitive"
      false
    end

    # Every path in this text was rendered from a type the producing build had
    # resolved, and some of them name what the module keeps to itself: a
    # carried type's field is `Array(Router::Route)` and `Route` is declared
    # `private`. Marked so the lookup may reach it — R-2b governs what another
    # module writes, and this is the module's own declaration arriving.
    def visit(node : Path)
      node.iyi_from_artifact = true
      false
    end

    def visit(node : ASTNode)
      # Anything between an annotation and a `Def` is something the
      # annotation was not written above.
      @primitive = false unless node.is_a?(Expressions)
      true
    end
  end

  private def self.render_declaration(io : IO, signature : Signature,
                                      bodies : Bodies, key : String,
                                      exported = false, indent = "") : Nil
    # The doc comment, where it was written: above the declaration, as
    # comment lines a consumer's parser reattaches. Surface for a reader —
    # a model most of all — and absent from the interface hash on purpose.
    signature.doc.each_line { |line| io << indent << "# " << line << '\n' } unless signature.doc.empty?
    # Above the declaration too, and before `pub`: that is where they were
    # written and the only place they mean anything. `@[::Primitive(:binary)]`
    # is what makes the def a machine instruction rather than a promise of a
    # symbol nobody emitted.
    signature.annotations.each { |source| io << indent << source << '\n' }
    io << indent
    io << "pub " if exported && signature.visibility.empty?
    io << render_signature(signature) << '\n'
    # An `abstract def` ends at its signature. Anything else needs the `end`
    # its absent body would have carried.
    return if signature.required

    # A body only where one travelled (`MonoBodies`). Indented back under this
    # declaration, because what is stored is the body the author wrote and the
    # indentation it was written at is not a fact about it.
    #
    # An empty one is written `nil`, which is what an empty body answers.
    # Whether a body travelled is the key's question, and the reader cannot
    # ask it: `DeclarationMarker` tells a header from a body by whether there
    # is one, so `def noop : Nil` with nothing in it came back as a header and
    # the consumer's link ended on `G(Int32)^G(T)#noop:Nil` — and on every
    # generic struct's `initialize`, every empty trait default and every
    # empty block-taking def, each listed in `MonoBodies`.
    if body = bodies[key]?
      if body.blank?
        io << indent << "  nil\n"
      else
        bodies.write io, body, bodies.positions(key), indent + "  "
      end
    end

    io << indent << "end\n"
  end

  # One type declaration in `mod dump`, and the types declared inside it.
  #
  # The visibility is shown, because "carried and unreachable" is a thing a
  # reader of this file has to be able to tell from "carried and exported".
  private def self.dump_type_declaration(io : IO, declaration : TypeDecl, indent : String) : Nil
    prefix = declaration.visibility.empty? ? "" : "#{declaration.visibility} "
    io.puts "#{indent}#{prefix}#{render_type_header(declaration)}"
    return if declaration.kind == "alias"

    inner = indent + "  "
    declaration.macros.each { |source| io.puts "#{inner}#{macro_line(source)}" }
    declaration.assoc_types.each { |name| io.puts "#{inner}type #{name}" }
    declaration.fields.each { |(name, type, _)| io.puts "#{inner}#{name} : #{type}" }
    declaration.class_vars.each { |class_var| io.puts "#{inner}#{dump_class_var(class_var)}" }
    declaration.types.each { |nested| dump_type_declaration io, nested, inner }
    declaration.methods.each { |signature| io.puts "#{inner}#{render_signature(signature)}" }
  end

  # One class variable, as source.
  #
  # `@@x : T = uninitialized T` is not a form any parser here takes:
  # `uninitialized` is the whole right-hand side of an assignment or it is a
  # call to a method nobody wrote - `undefined method 'uninitialized' for
  # Gcry::Platform:Module`. So one the shard declared that way renders as the
  # assignment it wrote, whose type is the one written beside it anyway.
  private def self.render_class_var(class_var : ClassVarDecl) : String
    name, type, value = class_var.name, class_var.type, class_var.value
    return "#{name} = #{value}" if value.starts_with?("uninitialized ")
    value.empty? ? "#{name} : #{type}" : "#{name} : #{type} = #{value}"
  end

  # The same line for a *dump*, where the annotations go beside it rather than
  # above it: one line per class variable is what makes a dump readable.
  private def self.dump_class_var(class_var : ClassVarDecl) : String
    line = render_class_var(class_var)
    class_var.annotations.empty? ? line : "#{class_var.annotations.join(' ')} #{line}"
  end

  # One type declaration, and the types declared inside it.
  #
  # The visibility is written back as it was written: a type carried without
  # `pub` is declared here and reachable from nowhere, which is what it is when
  # the module is read from source rather than from this file. Nesting is kept
  # for the same reason — a nested type belongs to its container, and iyi has
  # no way to reopen the container to add one later.
  # *path* is the container half of a body's key: the declaration's own name
  # with the names it is nested inside in front of it. The simple name was what
  # this used, and two nested types can share one — `db` declares
  # `Connection::Options` and `Pool::Options`, and the second's
  # `from_http_params` body was rendered inside the first, where `default`
  # answers a different struct: `undefined method 'initial_pool_size' for
  # DB::Connection::Options`.
  def self.render_type_declaration(io : IO, declaration : TypeDecl,
                                   bodies : Bodies, indent = "",
                                   path = "", in_lib = false) : Nil
    declaration.doc.each_line { |line| io << indent << "# " << line << '\n' } unless declaration.doc.empty?
    # Above the declaration, which is where they were written and the only
    # place they mean anything. See `TypeDecl#annotations`.
    declaration.annotations.each { |source| io << indent << source << '\n' }

    io << indent
    io << declaration.visibility << ' ' unless declaration.visibility.empty?
    io << render_type_header(declaration) << '\n'

    # An alias is the whole declaration, and there is nothing to close: it
    # names a type rather than declaring one. A `lib`'s `type Engine = Void*`
    # is the same shape under a different keyword — inside a `lib` Crystal
    # spells it `type` — and closing it produced `expecting token '=', not
    # 'end'`, the parser reading the `end` as the missing right-hand side.
    return if declaration.kind == "alias" || declaration.kind == "type"

    inner = indent + "  "

    # Before anything written in terms of the names they bring, which is
    # everything below. See `TypeDecl#usings`.
    declaration.usings.each { |directive| io << inner << scoped_import(directive) << '\n' }

    # First inside the module, because that is where the shard wrote it and
    # because everything below is reached through it: `extend self` is what
    # makes `Parser.parse` the same method as `Parser#parse`. See
    # `TypeDecl#extends_self`.
    io << inner << "extend self\n" if declaration.extends_self

    # Before everything the type declares, because a macro is read before it is
    # called and what it is called from is below it.
    declaration.macros.each do |source|
      source.each_line { |line| io << inner << line << '\n' }
    end

    declaration.assoc_types.each { |name| io << inner << "type " << name << '\n' }

    # Before the methods, where they are written and where a reader looks for
    # them. They are also what a `def initialize` with no body leaves
    # unassigned, which is why they arrive declared rather than inferred.
    declaration.fields.each do |(name, type, value)|
      # Inside a `lib`, a struct's fields are C's and are written without
      # the `@`: `struct Stat; st_dev : UInt64; end`. `std/file` keeps one
      # in its `lib`, and written as an instance variable it was
      # `expecting identifier 'end', not '@st_dev'`.
      io << inner << (in_lib ? name.lchop('@') : name) << " : " << type
      io << " = " << value unless value.empty?
      io << '\n'
    end

    # A class variable is a global, and this line is what makes the consumer
    # define one. Written as a declaration with its value rather than as a bare
    # assignment so that a variable with no initialiser still arrives typed —
    # a lazy `class_getter` has its `||=` in the method that travels as machine
    # code, and all that is owed here is the global it assigns to.
    declaration.class_vars.each do |class_var|
      class_var.annotations.each { |source| io << inner << source << '\n' }
      io << inner << render_class_var(class_var) << '\n'
    end

    # An enum's members, which are what an enum is. `Small = 0` rather than
    # `Small : Int32`: the number is the member, and a consumer that read it as
    # a field would have a type where a value belongs.
    declaration.members.each { |(name, value)| io << inner << name << " = " << value << '\n' }

    here = path.empty? ? declaration.name : path
    inheritance_order(declaration.types).each do |nested|
      render_type_declaration io, nested, bodies, inner, "#{here}::#{nested.name}",
        in_lib: declaration.kind == "lib"
    end

    # After the types this one declares, because one of them may be the module
    # it includes: `ExceptionPage` includes an `ExceptionPage::Helpers` written
    # inside it, and an `include` is resolved where it stands — written above
    # them it named a module that was still eleven lines away. Before the
    # methods, which may override what it brings. See `TypeDecl#includes`.
    declaration.includes.each { |name| io << inner << "include " << name << '\n' }

    # A `lib`'s own, written as the shard wrote them. See `TypeDecl#funs`.
    declaration.funs.each { |source| io << inner << source << '\n' }

    ordinals = mono_body_ordinals(declaration.methods)
    declaration.methods.each_with_index do |signature, index|
      render_declaration io, signature, bodies, mono_body_key(here, signature, ordinals[index]),
        indent: inner
    end
    io << indent << "end\n"
  end

  # iyi: the *caller's* view of a module — AI_FIRST.md §2 #2's text form.
  #
  # `declarations` above is the compile-against text and carries everything
  # a consumer's build needs, travelling bodies included (R-4); grounding a
  # reader needs less and pays per byte, so this renders only what a caller
  # can name: exported functions, macros, constants and types, the members,
  # associated types and nested types of those types, their methods, their
  # docs, the impls — no bodies, no fields, no carried private types. The
  # measurement that forced the split is `bench/context_pack.py`: on the
  # kemal sample the compile-against text was within 4% of the sources it
  # replaces, because the bodies *are* most of a macro-heavy module.
  #
  # A type was its methods and nothing else, and every name a caller writes
  # *through* a type went missing with that: `std/log`'s `Severity` showed
  # `<` and `to_s` and none of `Trace` .. `None`, `Outer::Inner` was not
  # there although `Outer::Inner.new.val` runs, and a trait's `type Elem`
  # was absent under the `abstract def first_elem : Elem` that names it.
  # `pub LIMIT` and `pub macro twice` were not listed at all, and an alias
  # was followed by an `end` it does not have.
  #
  # The module's overview comes first, under its `module` line, as each
  # item's doc comment comes above the item: the sentence a reader looks for
  # before any name. With *summary*, its first paragraph alone, for the pack
  # `mod context` grounds an edit with: the rest of an overview is examples
  # and prose a person reads in `iyi doc`, and the kemal sample's whole
  # overviews took its pack from 63% of the sources it replaces to 78%,
  # past `bench/context_pack.py`'s 70%.
  def self.surface(artifact : Artifact, io : IO, docs : Bool = true, summary : Bool = false) : Nil
    io << "module " << artifact.module_name << '\n'
    if docs
      doc = artifact.doc
      doc = doc[0, doc.index("\n\n") || doc.size] if summary
      write_doc io, doc, ""
    end

    artifact.exports.functions.each do |signature|
      io << '\n'
      write_doc io, signature.doc, "" if docs
      io << "pub " if signature.visibility.empty?
      io << render_signature(signature) << '\n'
    end

    # The macro's line and not its body, as a function is its signature,
    # and its doc comment above it as a function's is.
    exported_macros(artifact).each do |source|
      io << '\n'
      write_doc io, macro_doc(source), "" if docs
      io << macro_line(source) << '\n'
    end

    # A type's constants go under the type, where a caller reaches them;
    # the module's own are listed here.
    constants = Hash(String, Array(String)).new { |hash, key| hash[key] = [] of String }
    exported_constants(artifact).each { |(container, line)| constants[container] << line }
    constants[""]?.try &.each { |line| io << "\npub " << line << '\n' }

    artifact.exports.types.each do |declaration|
      next unless declaration.visibility == "pub"
      io << '\n'
      surface_type io, declaration, "", declaration.name, constants, docs
    end

    # An impl is where a caller's methods come from, so it is rendered like
    # the types above rather than as a bare line. `impl Shape for Box` with
    # nothing under it said Box implements a trait and left `box.area`
    # unnameable in the one answer written to be named from: the type's own
    # block carries `initialize` and `side`, the trait's carries an
    # `abstract def`, and the method that exists on the type was in
    # neither. The artifact has always carried them — `mod dump` prints
    # them — this view dropped them.
    #
    # `render_impl_header` for the same reason: trait arguments and
    # `forall` are part of which impl this is, and the line here was
    # rebuilding a poorer version of that sentence by hand.
    #
    # Names relative to this module's own root, which is how every
    # declaration above is already written: `Geo::Shape::Shape` for a trait
    # declared right there reads as another language's, in an answer whose
    # header line is `module geo/shape` and whose `import` line the caller
    # is told to write. Only this module's prefix, because that is the one
    # mapping that is certain — a camelcased segment does not invert.
    root =
      if artifact.class_root
        ""
      else
        artifact.module_name.split('/').map(&.camelcase).join("::")
      end
    artifact.exports.impls.each do |record|
      io << '\n'
      header = render_impl_header(record, absolute: false)
      header = header.gsub("#{root}::", "") unless root.empty?
      io << header << '\n'
      record.methods.each do |method|
        next if method.visibility == "private"
        write_doc io, method.doc, "  " if docs
        io << "  " << render_signature(method) << '\n'
      end
      io << "end\n"
    end

    # What the module added to types it does not own - the whole of
    # `std/int` and eleven more - which is a caller's surface as much as
    # anything above: `12.gcd(18)` is what importing the module buys.
    artifact.reopened.each do |declaration|
      io << '\n' << render_type_header(declaration) << '\n'
      declaration.methods.each do |method|
        next if method.visibility == "private"
        write_doc io, method.doc, "  " if docs
        io << "  " << render_signature(method) << '\n'
      end
      surface_macros io, declaration, "  ", docs
      io << "end\n"
    end
  end

  # One type of the surface and the types declared inside it, which a
  # caller reaches as `Outer::Inner`. A nested type is carried with the
  # visibility it was written with, and one written `private` is nobody's
  # to name.
  private def self.surface_type(io : IO, declaration : TypeDecl, indent : String, path : String,
                                constants : Hash(String, Array(String)), docs : Bool) : Nil
    write_doc io, declaration.doc, indent if docs
    io << indent
    io << "pub " if indent.empty?
    io << render_type_header(declaration) << '\n'
    # The whole declaration, as in `render_type_declaration`.
    return if declaration.kind == "alias" || declaration.kind == "type"

    inner = indent + "  "
    declaration.assoc_types.each { |name| io << inner << "type " << name << '\n' }
    declaration.members.each { |(name, value)| io << inner << name << " = " << value << '\n' }
    constants[path]?.try &.each { |line| io << inner << line << '\n' }
    declaration.types.each do |nested|
      next if nested.visibility == "private"
      surface_type io, nested, inner, "#{path}::#{nested.name}", constants, docs
    end
    declaration.methods.each do |method|
      next if method.visibility == "private"
      write_doc io, method.doc, inner if docs
      io << inner << render_signature(method) << '\n'
    end
    surface_macros io, declaration, inner, docs
    io << indent << "end\n"
  end

  # A type's macros, each its line under its doc. They are called through
  # the type as its methods are, and were not in the surface: `iyi doc
  # std/eiy` listed `Eiy`'s methods and none of `embed`, `render` and
  # `def_to_s`, which are how the module is used.
  private def self.surface_macros(io : IO, declaration : TypeDecl, indent : String, docs : Bool) : Nil
    declaration.macros.each do |source|
      write_doc io, macro_doc(source), indent if docs
      io << indent << macro_line(source) << '\n'
    end
  end

  # A doc comment as comment lines. A blank line of it is `#`: written
  # `# ` it ended every paragraph break of `iyi doc` and `mod context` in a
  # trailing space.
  def self.write_doc(io : IO, doc : String, indent : String) : Nil
    doc.each_line do |line|
      io << indent << (line.empty? ? "#" : "# ") << line << '\n'
    end
  end

  # The names a caller writes in `import x::{...}`: the module's functions,
  # macros, constants and types, each once, in the order the surface
  # lists them.
  def self.surface_names(artifact : Artifact) : Array(String)
    names = artifact.exports.functions.map(&.name)
    exported_macros(artifact).each { |source| names << macro_name(source) }
    exported_constants(artifact).each do |(container, line)|
      names << line.partition(" = ")[0] if container.empty?
    end
    artifact.exports.types.each do |declaration|
      names << declaration.name if declaration.visibility == "pub"
    end
    names.uniq!
  end

  # Each macro the module wrote `pub`, as it is carried. A shard's arrive
  # unmarked (see `exported_macro`), and their text is no caller's surface.
  def self.exported_macros(artifact : Artifact) : Array(String)
    artifact.macro_bodies.select { |source| macro_line(source).starts_with?("pub macro ") }
  end

  # The constants the module exports, as `{container, "NAME = value"}`, the
  # container empty for the module's own. They travel in the initialiser,
  # which is the module's source (see `Artifact#initialiser`), so they are
  # read from it: `pub LIMIT = 5` and `pub VarInt::MAX = ...` are what it
  # says. A shard's initialiser is the other language's, which has no `pub`.
  def self.exported_constants(artifact : Artifact) : Array({String, String})
    constants = [] of {String, String}
    return constants if artifact.initialiser.empty? || artifact.crystal_library
    parser = Parser.new("module #{artifact.module_name}\n#{artifact.initialiser}")
    parser.filename = "#{artifact.module_name}.iyi"
    collect_exported_constants parser.parse, constants
    constants
  rescue CodeError
    [] of {String, String}
  end

  private def self.collect_exported_constants(node : ASTNode, into : Array({String, String})) : Nil
    case node
    when Expressions
      node.expressions.each { |child| collect_exported_constants child, into }
    when ModuleDef
      collect_exported_constants node.body, into
    when Assign
      target = node.target
      if target.is_a?(Path) && target.exported?
        into << {target.names[0...-1].join("::"), "#{target.names.last} = #{node.value}"}
      end
    else
      # Nothing else at the top level declares a constant.
    end
  end

  # How a type declaration's first line is written back. The kind already
  # describes itself and not how anybody declares one: what makes `List`
  # generic is the `(T)` this line already carries.
  #
  # iyi: wherever the word sits. An abstract generic class's kind is
  # `abstract generic class`, so taking `generic ` off the front left it in
  # the middle, and the consumer read `pub abstract generic class Src(T)` -
  # "`pub abstract` takes a class, a struct or a def" - for a module that
  # had compiled from its source.
  def self.render_type_header(declaration : TypeDecl) : String
    String.build do |io|
      io << declaration.kind.sub("generic ", "") << ' ' << declaration.name

      parameters = declaration.type_parameters
      unless parameters.empty?
        io << '('
        parameters.join(io, ", ")
        io << ')'
      end

      # What it inherits from, which is not what it implements: `<` is a class's
      # superclass and `:` is a trait list, and the two are different edges.
      #
      # `::` where the two names are the same, because then they are certainly
      # not the same type: nothing inherits from itself. `Kemal::ExceptionPage`
      # extends the `exception_page` shard's own root, and both lose their
      # namespace on the way out — one because this artifact's declarations are
      # written relative to its root, the other because a class root *is* the
      # top level. `class ExceptionPage < ExceptionPage` then read as the one
      # being defined and the consumer stopped on `undefined constant`.
      unless declaration.superclass.empty?
        io << " < "
        io << "::" if declaration.superclass == declaration.name
        io << declaration.superclass
      end

      supertraits = declaration.supertraits
      unless supertraits.empty?
        io << " : "
        supertraits.join(io, ", ")
      end

      # `alias Handler = Context -> String`. The right-hand side is the type
      # the alias resolved to rather than the text it was written as, for the
      # reason a field's type is: this file is read where the module was not,
      # and a name that resolved there may not resolve here.
      if declaration.kind == "alias" || declaration.kind == "type"
        io << " = " << declaration.value
      end

      # An enum's base type, written the way it is declared. The same field as
      # an alias's right-hand side, and for the same reason: it is the type this
      # declaration is defined in terms of.
      io << " : " << declaration.value if declaration.kind == "enum" && !declaration.value.empty?
    end
  end

  # A resolved type's name, written so that it names that type wherever it
  # is read.
  #
  # A type prints relative to the top level - `Tuple(Int32, Int32)`,
  # `Std::Traits::Hashable` - and the declarations a consumer compiles
  # against are read inside the module, where a name resolves from the
  # module outwards. So a module beside it took the name for its own:
  # `std/traits` writes `impl Hashable for ::Tuple(*T)` and imports
  # `std/tuple`, its artifact said `impl ... for Tuple(*T)`, and the
  # consumer answered "Std::Tuple is not a generic type" about a module the
  # source had compiled. A field `@pair : ::Tuple(Int32, Int32)` beside an
  # `app/tuple` came back the same way, and a supertrait
  # `Std::Traits::Hashable` beside an `app/std` was "undefined constant".
  #
  # Every path in the name is made global, the arguments' as well.
  # *parameters* are the type parameters in scope - the `T` of `List(T)`,
  # an impl's `forall T` - which name no type and stay as they are.
  #
  # Text that does not parse as a type comes back as it went in. A virtual
  # type inside an argument prints as `Array(IyiIO+)`, which no reader
  # takes either way (`Iyi::Compiler#iyi_type_name`).
  def self.absolute_type(text : String, parameters : Array(String) = [] of String) : String
    return text if text.empty? || text == "?"
    parser = Parser.new(text)
    parser.filename = "type.iyi"
    parser.next_token
    type = parser.parse_bare_proc_type
    parser.check :EOF
    type.accept AbsolutePaths.new(parameters)
    type.to_s
  rescue SyntaxException
    text
  end

  # The visitor half of `absolute_type`.
  private class AbsolutePaths < Visitor
    def initialize(@parameters : Array(String))
    end

    def visit(node : Path)
      node.global = true unless node.names.size == 1 && @parameters.includes?(node.names.first)
      false
    end

    def visit(node : ASTNode)
      true
    end
  end

  # An impl's declaration line — `impl Enumerable for List(T) forall T`.
  #
  # The trait and the target are the resolved pair (`ImplRecord`), and by
  # default they are written `absolute_type`, which is how the consumer
  # reads them back. Not in the record itself: the pair keys the impl's
  # travelling bodies (`mono_body_container`) the same on both sides.
  # *absolute* is false for the caller's view, which shortens names to the
  # module's own root (`surface`).
  def self.render_impl_header(record : ImplRecord, absolute : Bool = true) : String
    String.build do |io|
      parameters = record.free_variables.map(&.lchop('*'))
      arguments = record.trait_arguments

      # A parameterised trait resolves to the generic, which prints with its
      # own parameters, and the arguments this impl gives it follow. Written
      # whole, `impl Into(String) for User` came back from its artifact as
      # `impl App::Lib::Into(T)(String) for App::Lib::User`, and the consumer
      # stopped on "expecting identifier 'for', not '('".
      named = arguments.empty? ? record.trait_name : record.trait_name.partition('(')[0]
      io << "impl " << (absolute ? absolute_type(named, parameters) : named)

      unless arguments.empty?
        io << '('
        arguments.join(io, ", ")
        io << ')'
      end

      io << " for " << (absolute ? absolute_type(record.type_name, parameters) : record.type_name)

      free_variables = record.free_variables
      unless free_variables.empty?
        bounds = record.free_variable_bounds.to_h
        io << " forall "
        free_variables.join(io, ", ") do |name, inner|
          inner << name
          if bound = bounds[name]?
            inner << " : " << bound
          end
        end
      end
    end
  end

  # One signature as the declaration it came from.
  #
  # `mod dump` prints this, and so does the reconstruction a consumer compiles
  # against — deliberately the same text from the same function. A dump that
  # showed something other than what the compiler reads would be a debugging
  # tool that lies at exactly the moment it is needed.
  def self.render_signature(signature : Signature) : String
    String.build do |io|
      # Written as the module wrote it: `mod dump` printed `def hidden` for
      # a `private def hidden`, and `protected` was nowhere.
      io << signature.visibility << ' ' unless signature.visibility.empty?
      io << "abstract " if signature.required
      io << "def "
      io << signature.receiver << '.' unless signature.receiver.empty?
      io << signature.name

      parameters = signature.parameters
      block_parameter = signature.block_parameter
      unless parameters.empty? && block_parameter.empty?
        io << '('
        parameters.join(io, ", ")
        io << ", " unless parameters.empty? || block_parameter.empty?
        io << block_parameter
        io << ')'
      end

      io << " : " << signature.return_type unless signature.return_type.empty?

      free_variables = signature.free_variables
      unless free_variables.empty?
        bounds = signature.free_variable_bounds.to_h
        io << " forall "
        free_variables.join(io, ", ") do |name, inner|
          inner << name
          if bound = bounds[name]?
            inner << " : " << bound
          end
        end
      end

      where_bounds = signature.where_bounds
      unless where_bounds.empty?
        io << " where "
        where_bounds.join(io, ", ") { |(name, bound), inner| inner << name << " : " << bound }
      end
    end
  end

  private def self.encode_header(artifact : Artifact) : Bytes
    io = IO::Memory.new
    write_string io, artifact.module_name
    write_string io, artifact.source_path
    write_string io, artifact.compiler_version
    write_string io, artifact.target_triple
    io.write_bytes artifact.flags.size.to_u32, FORMAT
    artifact.flags.each { |flag| write_string io, flag }
    io.write_byte(artifact.has_initialiser ? 1_u8 : 0_u8)
    io.write_byte(artifact.crystal_library ? 1_u8 : 0_u8)
    io.write_byte(artifact.class_root ? 1_u8 : 0_u8)
    io.write_byte(artifact.filled ? 1_u8 : 0_u8)
    io.write_byte(artifact.module_extends_self ? 1_u8 : 0_u8)
    io.write_byte(artifact.declarations_only ? 1_u8 : 0_u8)
    write_string io, artifact.package_name
    write_string io, artifact.unsafe
    io.to_slice
  end

  private def self.decode_header(payload : Bytes)
    io = Payload.new(payload)
    module_name = read_string(io)
    source_path = read_string(io)
    compiler_version = read_string(io)
    target_triple = read_string(io)
    flags = Array(String).new(read_count(io, 4)) { read_string(io) }
    has_initialiser = io.read_byte == 1_u8
    crystal_library = io.read_byte == 1_u8
    class_root = io.read_byte == 1_u8
    filled = io.read_byte == 1_u8
    module_extends_self = io.read_byte == 1_u8
    declarations_only = io.read_byte == 1_u8
    # Last, and read the way the flag bytes above are: a header that ends
    # before it - a hand-written one - names no package.
    package_name = io.pos < io.size ? read_string(io) : ""
    # And after it the module's `@[Unsafe]` reason, empty when not marked.
    unsafe = io.pos < io.size ? read_string(io) : ""
    {module_name: module_name, source_path: source_path,
     compiler_version: compiler_version, target_triple: target_triple, flags: flags,
     has_initialiser: has_initialiser, crystal_library: crystal_library,
     class_root: class_root, filled: filled,
     module_extends_self: module_extends_self, declarations_only: declarations_only,
     package_name: package_name, unsafe: unsafe}
  end

  private def self.encode_requires(artifact : Artifact) : Bytes
    io = IO::Memory.new
    write_strings io, artifact.requires
    io.to_slice
  end

  private def self.encode_imports(artifact : Artifact) : Bytes
    io = IO::Memory.new
    edges = artifact.imports
    io.write_bytes edges.size.to_u32, FORMAT
    edges.each do |edge|
      write_string io, edge.module_name
      write_string io, edge.interface
      write_string io, edge.implementation
      # v42: whether the import was written `pub import` — the facade
      # bit. It travels so a consumer compiling against this artifact
      # learns what the module hands on without the module's source.
      io.write_byte(edge.exported ? 1_u8 : 0_u8)
    end
    write_strings io, artifact.usings
    io.to_slice
  end

  private def self.decode_requires(payload : Bytes) : Array(String)
    read_strings Payload.new(payload)
  end

  private def self.decode_imports(payload : Bytes)
    io = Payload.new(payload)
    edges = Array(ImportEdge).new(read_count(io, 13)) do
      ImportEdge.new(read_string(io), read_string(io), read_string(io), io.read_byte == 1_u8)
    end
    {imports: edges, usings: read_strings(io)}
  end

  private def self.encode_initialiser(artifact : Artifact) : Bytes
    artifact.initialiser.to_slice
  end

  private def self.encode_mono_bodies(artifact : Artifact) : Bytes
    io = IO::Memory.new
    bodies = artifact.mono_bodies
    io.write_bytes bodies.size.to_u32, FORMAT
    # Sorted, because a hash's order is not a fact about the module and an
    # artifact that changed between two identical builds would defeat IV.3.
    bodies.keys.sort!.each do |key|
      write_string io, key
      write_string io, bodies[key]
    end
    io.to_slice
  end

  private def self.encode_macro_bodies(artifact : Artifact, docs : Bool = true) : Bytes
    io = IO::Memory.new
    write_strings io, docs ? artifact.macro_bodies : artifact.macro_bodies.map { |source| undocumented_macro(source) }
    io.to_slice
  end

  private def self.decode_macro_bodies(payload : Bytes) : Array(String)
    read_strings(Payload.new(payload))
  end

  private def self.encode_strings(values : Array(String)) : Bytes
    io = IO::Memory.new
    write_strings io, values
    io.to_slice
  end

  private def self.decode_strings(payload : Bytes) : Array(String)
    read_strings(Payload.new(payload))
  end

  private def self.encode_spawns(records : Array(SpawnRecord), pins : Array(PinRecord)) : Bytes
    io = IO::Memory.new
    io.write_bytes records.size.to_u32, FORMAT
    records.each do |record|
      write_string io, record.owner
      write_string io, record.digest
      io.write_bytes record.line, FORMAT
      io.write_bytes record.column, FORMAT
      io.write_bytes((record.parallel ? 1_u8 : 0_u8) | (record.asked ? 2_u8 : 0_u8) | (record.pinned ? 4_u8 : 0_u8), FORMAT)
      write_string io, record.reason
    end
    io.write_bytes pins.size.to_u32, FORMAT
    pins.each do |pin|
      write_string io, pin.call
      io.write_bytes pin.line, FORMAT
      io.write_bytes pin.column, FORMAT
      write_string io, pin.reason
    end
    io.to_slice
  end

  private def self.decode_spawns(payload : Bytes) : Array(SpawnRecord)
    decode_spawns_and_pins(payload)[0]
  end

  private def self.decode_spawns_and_pins(payload : Bytes) : {Array(SpawnRecord), Array(PinRecord)}
    io = Payload.new(payload)
    spawns = Array(SpawnRecord).new(read_count(io, 21)) do
      owner = read_string(io)
      digest = read_string(io)
      line = io.read_bytes(Int32, FORMAT)
      column = io.read_bytes(Int32, FORMAT)
      bits = io.read_bytes(UInt8, FORMAT)
      SpawnRecord.new(owner, digest, line, column, bits & 1 != 0, bits & 2 != 0, read_string(io), bits & 4 != 0)
    end
    pins = Array(PinRecord).new(read_count(io, 16)) do
      call = read_string(io)
      line = io.read_bytes(Int32, FORMAT)
      column = io.read_bytes(Int32, FORMAT)
      PinRecord.new(call, line, column, read_string(io))
    end
    {spawns, pins}
  end

  private def self.encode_reaches(records : Array(ReachRecord)) : Bytes
    io = IO::Memory.new
    io.write_bytes records.size.to_u32, FORMAT
    records.each do |record|
      write_string io, record.function
      write_string io, record.label
      write_string io, record.type
      write_string io, record.kind
      write_string io, record.use
      write_strings io, record.path
      write_string io, record.why
      write_string io, record.module_name
      write_string io, record.owning
    end
    io.to_slice
  end

  private def self.decode_reaches(payload : Bytes) : Array(ReachRecord)
    io = Payload.new(payload)
    records = Array(ReachRecord).new(read_count(io, 32)) do
      function = read_string(io)
      label = read_string(io)
      type = read_string(io)
      kind = read_string(io)
      use = read_string(io)
      path = read_strings(io)
      why = read_string(io)
      module_name = read_string(io)
      ReachRecord.new(function, label, type, kind, use, path, why, module_name, read_string(io))
    end
    records
  end

  private def self.encode_demands(demands : Array(Demand)) : Bytes
    io = IO::Memory.new
    io.write_bytes demands.size.to_u32, FORMAT
    demands.each do |demand|
      write_string io, demand.unit
      write_string io, demand.symbol
      write_string io, demand.receiver
      write_string io, demand.class_call ? "class" : "instance"
      write_string io, demand.name
      args = demand.args
      write_string io, args ? "args" : "none"
      write_strings io, args || [] of String
    end
    io.to_slice
  end

  private def self.decode_demands(payload : Bytes) : Array(Demand)
    io = Payload.new(payload)
    Array(Demand).new(read_count(io, 28)) do
      unit = read_string(io)
      symbol = read_string(io)
      receiver = read_string(io)
      class_call = read_string(io) == "class"
      name = read_string(io)
      written = read_string(io) == "args"
      args = read_strings(io)
      Demand.new(unit, symbol, receiver, class_call, name, written ? args : nil)
    end
  end

  private def self.decode_mono_bodies(payload : Bytes) : Hash(String, String)
    io = Payload.new(payload)
    bodies = {} of String => String
    read_count(io, 8).times do
      key = read_string(io)
      bodies[key] = read_string(io)
    end
    bodies
  end

  # The filenames once, in a table each position names by index: a module's
  # positions are nearly all in its one file.
  private def self.encode_source_positions(artifact : Artifact) : Bytes
    filenames = [] of String
    indices = {} of String => UInt32
    index_of = ->(filename : String) do
      indices[filename] ||= begin
        filenames << filename
        (filenames.size - 1).to_u32
      end
    end

    lists = IO::Memory.new
    write_positions = ->(positions : Array(SourcePosition)) do
      lists.write_bytes positions.size.to_u32, FORMAT
      positions.each do |position|
        lists.write_bytes position.offset.to_u32, FORMAT
        lists.write_bytes index_of.call(position.filename), FORMAT
        lists.write_bytes position.line.to_u32, FORMAT
        lists.write_bytes position.column.to_u32, FORMAT
      end
    end
    bodies = artifact.body_positions
    lists.write_bytes bodies.size.to_u32, FORMAT
    # Sorted, for the reason `encode_mono_bodies` sorts.
    bodies.keys.sort!.each do |key|
      write_string lists, key
      write_positions.call bodies[key]
    end
    write_positions.call artifact.initialiser_positions

    io = IO::Memory.new
    write_strings io, filenames
    io.write lists.to_slice
    io.to_slice
  end

  private def self.decode_source_positions(payload : Bytes) : NamedTuple(bodies: Hash(String, Array(SourcePosition)), initialiser: Array(SourcePosition))
    io = Payload.new(payload)
    filenames = read_strings(io)
    read_positions = -> do
      Array(SourcePosition).new(read_count(io, 16)) do
        offset = io.read_bytes(UInt32, FORMAT).to_i32
        filename = filenames[io.read_bytes(UInt32, FORMAT)]? || raise IO::EOFError.new
        line = io.read_bytes(UInt32, FORMAT).to_i32
        column = io.read_bytes(UInt32, FORMAT).to_i32
        SourcePosition.new(offset, filename, line, column)
      end
    end
    bodies = {} of String => Array(SourcePosition)
    read_count(io, 8).times do
      key = read_string(io)
      bodies[key] = read_positions.call
    end
    {bodies: bodies, initialiser: read_positions.call}
  end

  private def self.encode_hashes(artifact : Artifact) : Bytes
    io = IO::Memory.new
    write_string io, artifact.hashes.interface
    write_string io, artifact.hashes.implementation
    write_string io, artifact.hashes.source
    io.to_slice
  end

  private def self.decode_hashes(payload : Bytes) : Hashes
    io = Payload.new(payload)
    Hashes.new(read_string(io), read_string(io), read_string(io))
  end

  private def self.encode_constants(artifact : Artifact) : Bytes
    io = IO::Memory.new
    write_strings io, artifact.constants
    io.to_slice
  end

  private def self.decode_constants(payload : Bytes) : Array(String)
    read_strings(Payload.new(payload))
  end

  private def self.encode_reopened(artifact : Artifact) : Bytes
    io = IO::Memory.new
    write_type_declarations io, artifact.reopened
    io.to_slice
  end

  private def self.decode_reopened(payload : Bytes) : Array(TypeDecl)
    read_type_declarations(Payload.new(payload))
  end

  private def self.encode_top_level(artifact : Artifact) : Bytes
    io = IO::Memory.new
    write_signatures io, artifact.top_level
    io.to_slice
  end

  private def self.decode_top_level(payload : Bytes) : Array(Signature)
    read_signatures(Payload.new(payload))
  end

  private def self.encode_libs(artifact : Artifact) : Bytes
    io = IO::Memory.new
    write_strings io, artifact.libs
    io.to_slice
  end

  private def self.decode_libs(payload : Bytes) : Array(String)
    read_strings(Payload.new(payload))
  end

  private def self.encode_symbols(artifact : Artifact) : Bytes
    io = IO::Memory.new
    write_strings io, artifact.symbols
    io.to_slice
  end

  private def self.decode_symbols(payload : Bytes) : Array(String)
    read_strings(Payload.new(payload))
  end

  private def self.encode_match_types(artifact : Artifact) : Bytes
    io = IO::Memory.new
    write_strings io, artifact.match_types
    io.to_slice
  end

  private def self.decode_match_types(payload : Bytes) : Array(String)
    read_strings(Payload.new(payload))
  end

  private def self.encode_class_vars(artifact : Artifact) : Bytes
    io = IO::Memory.new
    refs = artifact.class_vars
    io.write_bytes refs.size.to_u32, FORMAT
    refs.each do |ref|
      write_string io, ref.name
      io.write_byte(ref.lazy ? 1_u8 : 0_u8)
    end
    io.to_slice
  end

  private def self.decode_class_vars(payload : Bytes) : Array(ClassVarRef)
    io = Payload.new(payload)
    Array(ClassVarRef).new(read_count(io, 5)) do
      ClassVarRef.new(read_string(io), io.read_byte == 1_u8)
    end
  end

  private def self.encode_regexes(artifact : Artifact) : Bytes
    io = IO::Memory.new
    regexes = artifact.regexes
    io.write_bytes regexes.size.to_u32, FORMAT
    regexes.each do |regex|
      write_string io, regex.name
      write_string io, regex.pattern
      io.write_bytes regex.options, FORMAT
    end
    io.to_slice
  end

  private def self.decode_regexes(payload : Bytes) : Array(RegexConst)
    io = Payload.new(payload)
    Array(RegexConst).new(read_count(io, 12)) do
      RegexConst.new(read_string(io), read_string(io), io.read_bytes(UInt32, FORMAT))
    end
  end

  private def self.encode_type_ids(artifact : Artifact) : Bytes
    io = IO::Memory.new
    write_strings io, artifact.type_ids
    io.to_slice
  end

  private def self.decode_type_ids(payload : Bytes) : Array(String)
    read_strings(Payload.new(payload))
  end

  private def self.encode_layouts(artifact : Artifact) : Bytes
    io = IO::Memory.new
    layouts = artifact.layouts
    io.write_bytes layouts.size.to_u32, FORMAT
    layouts.each do |(name, layout)|
      write_string io, name
      io.write_bytes layout.type_id, FORMAT
      io.write_bytes layout.alloc_size, FORMAT
      io.write_bytes layout.scan_cap, FORMAT
      io.write_bytes layout.scan_offsets.size.to_u32, FORMAT
      layout.scan_offsets.each { |offset| io.write_bytes offset, FORMAT }
      io.write_bytes layout.noscan_offsets.size.to_u32, FORMAT
      layout.noscan_offsets.each { |offset| io.write_bytes offset, FORMAT }
    end
    io.to_slice
  end

  private def self.decode_layouts(payload : Bytes) : Array({String, TypeLayout})
    io = Payload.new(payload)
    Array({String, TypeLayout}).new(read_count(io, 24)) do
      name = read_string(io)
      type_id = io.read_bytes(Int32, FORMAT)
      alloc_size = io.read_bytes(UInt32, FORMAT)
      scan_cap = io.read_bytes(UInt32, FORMAT)
      scan_offsets = Array(UInt32).new(read_count(io, 4)) do
        io.read_bytes(UInt32, FORMAT)
      end
      noscan_offsets = Array(UInt32).new(read_count(io, 4)) do
        io.read_bytes(UInt32, FORMAT)
      end
      {name, TypeLayout.new(type_id, alloc_size, scan_cap, scan_offsets, noscan_offsets)}
    end
  end

  private def self.encode_object_code(artifact : Artifact) : Bytes
    io = IO::Memory.new
    units = artifact.object_code
    io.write_bytes units.size.to_u32, FORMAT
    units.each do |unit|
      write_string io, unit.name
      io.write_bytes unit.code.size.to_u32, FORMAT
      io.write unit.code
    end
    io.to_slice
  end

  private def self.decode_object_code(payload : Bytes) : Array(ObjectUnit)
    io = Payload.new(payload)
    Array(ObjectUnit).new(read_count(io, 8)) do
      name = read_string(io)
      code = Bytes.new(read_count(io, 1))
      io.read_fully(code)
      ObjectUnit.new(name, code)
    end
  end

  # *docs* is false on the interface-hash path (IV.3): a doc comment is
  # surface for a reader, not for the type checker, so editing one must
  # not move the hash a dependent's validity hangs on.
  private def self.encode_exports(artifact : Artifact, docs : Bool = true) : Bytes
    io = IO::Memory.new
    write_signatures io, artifact.exports.functions, docs

    write_type_declarations io, artifact.exports.types, docs

    impls = artifact.exports.impls
    io.write_bytes impls.size.to_u32, FORMAT
    impls.each do |record|
      write_string io, record.trait_name
      write_string io, record.type_name
      write_strings io, record.trait_arguments
      write_strings io, record.free_variables
      write_pairs io, record.free_variable_bounds
      write_pairs io, record.assoc_types
      write_signatures io, record.methods, docs
    end

    write_signatures io, artifact.exports.carried_functions, docs

    write_class_vars io, artifact.exports.class_vars

    io.to_slice
  end

  # Recursive, because a type's declarations are types: the nesting a module
  # wrote is the nesting a consumer has to read back, and iyi cannot reopen a
  # container to add one afterwards.
  private def self.write_type_declarations(io : IO, types : Array(TypeDecl), docs : Bool = true, depth : Int32 = 0) : Nil
    if depth > MAX_TYPE_NESTING && !types.empty?
      raise Error.new("#{types.first.name} is declared more than #{MAX_TYPE_NESTING} types deep, " \
                      "which is deeper than a .iyimod holds")
    end
    io.write_bytes types.size.to_u32, FORMAT
    types.each do |declaration|
      write_string io, declaration.name
      write_string io, declaration.kind
      write_string io, declaration.value
      write_string io, declaration.visibility
      write_strings io, declaration.type_parameters
      write_strings io, declaration.assoc_types
      write_strings io, declaration.supertraits
      write_triples io, declaration.fields
      write_pairs io, declaration.members
      write_class_vars io, declaration.class_vars
      write_string io, declaration.superclass
      write_strings io, declaration.includes
      write_strings io, (docs ? declaration.macros : declaration.macros.map { |source| undocumented_macro(source) })
      write_strings io, declaration.funs
      write_strings io, declaration.annotations
      write_string io, (docs ? declaration.doc : "")
      io.write_byte(declaration.extends_self ? 1_u8 : 0_u8)
      write_strings io, declaration.usings
      write_signatures io, declaration.methods, docs
      write_type_declarations io, declaration.types, docs, depth + 1
    end
  end

  private def self.read_type_declarations(io : Payload, depth : Int32 = 0) : Array(TypeDecl)
    count = read_count(io, 77)
    if depth > MAX_TYPE_NESTING && count > 0
      raise Overclaim.new("a section declares types more than #{MAX_TYPE_NESTING} deep inside one another, " \
                          "which is deeper than a .iyimod holds")
    end
    Array(TypeDecl).new(count) do
      name = read_string(io)
      kind = read_string(io)
      value = read_string(io)
      visibility = read_string(io)
      parameters = read_strings(io)
      assoc_types = read_strings(io)
      supertraits = read_strings(io)
      fields = read_triples(io)
      members = read_pairs(io)
      class_vars = read_class_vars(io)
      superclass = read_string(io)
      includes = read_strings(io)
      macros = read_strings(io)
      funs = read_strings(io)
      annotations = read_strings(io)
      doc = read_string(io)
      extends_self = io.read_byte == 1_u8
      usings = read_strings(io)
      methods = read_signatures(io)
      TypeDecl.new(name, kind, parameters, assoc_types, supertraits, fields, methods,
        visibility, read_type_declarations(io, depth + 1), value, macros, members, class_vars,
        superclass, includes, funs, annotations, doc, extends_self, usings)
    end
  end

  private def self.write_signatures(io : IO, signatures : Array(Signature), docs : Bool = true) : Nil
    io.write_bytes signatures.size.to_u32, FORMAT
    signatures.each do |signature|
      write_string io, signature.name
      write_string io, signature.receiver
      write_strings io, signature.parameters
      write_string io, signature.block_parameter
      write_string io, signature.return_type
      write_strings io, signature.free_variables
      io.write_byte(signature.required ? 1_u8 : 0_u8)
      write_string io, (docs ? signature.doc : "")
      write_string io, signature.visibility
      write_strings io, signature.annotations
      write_pairs io, signature.free_variable_bounds
      write_pairs io, signature.where_bounds
    end
  end

  private def self.read_signatures(io : Payload) : Array(Signature)
    Array(Signature).new(read_count(io, 45)) do
      name = read_string(io)
      receiver = read_string(io)
      parameters = read_strings(io)
      block_parameter = read_string(io)
      return_type = read_string(io)
      free_variables = read_strings(io)
      required = io.read_byte == 1_u8
      doc = read_string(io)
      visibility = read_string(io)
      annotations = read_strings(io)
      Signature.new(name, receiver, parameters, block_parameter, return_type,
        free_variables, required, visibility, doc, annotations, read_pairs(io), read_pairs(io))
    end
  end

  private def self.decode_exports(payload : Bytes) : Exports
    io = Payload.new(payload)
    functions = read_signatures(io)

    types = read_type_declarations(io)

    impls = Array(ImplRecord).new(read_count(io, 28)) do
      trait_name = read_string(io)
      type_name = read_string(io)
      trait_arguments = read_strings(io)
      free_variables = read_strings(io)
      free_variable_bounds = read_pairs(io)
      assoc_types = read_pairs(io)
      ImplRecord.new(trait_name, type_name, trait_arguments, free_variables,
        free_variable_bounds, assoc_types, read_signatures(io))
    end

    Exports.new(functions, types, impls, read_signatures(io), read_class_vars(io))
  end

  private def self.write_strings(io : IO, values : Array(String)) : Nil
    io.write_bytes values.size.to_u32, FORMAT
    values.each { |value| write_string io, value }
  end

  private def self.read_strings(io : Payload) : Array(String)
    Array(String).new(read_count(io, 4)) { read_string(io) }
  end

  private def self.write_pairs(io : IO, values : Array({String, String})) : Nil
    io.write_bytes values.size.to_u32, FORMAT
    values.each do |(first, second)|
      write_string io, first
      write_string io, second
    end
  end

  private def self.write_triples(io : IO, values : Array({String, String, String})) : Nil
    io.write_bytes values.size.to_u32, FORMAT
    values.each do |(first, second, third)|
      write_string io, first
      write_string io, second
      write_string io, third
    end
  end

  private def self.read_triples(io : Payload) : Array({String, String, String})
    Array({String, String, String}).new(read_count(io, 12)) do
      {read_string(io), read_string(io), read_string(io)}
    end
  end

  private def self.write_class_vars(io : IO, values : Array(ClassVarDecl)) : Nil
    io.write_bytes values.size.to_u32, FORMAT
    values.each do |class_var|
      write_string io, class_var.name
      write_string io, class_var.type
      write_string io, class_var.value
      write_strings io, class_var.annotations
    end
  end

  private def self.read_class_vars(io : Payload) : Array(ClassVarDecl)
    Array(ClassVarDecl).new(read_count(io, 16)) do
      ClassVarDecl.new(read_string(io), read_string(io), read_string(io), read_strings(io))
    end
  end

  private def self.read_pairs(io : Payload) : Array({String, String})
    Array({String, String}).new(read_count(io, 8)) do
      {read_string(io), read_string(io)}
    end
  end

  private def self.write_string(io : IO, value : String) : Nil
    io.write_bytes value.bytesize.to_u32, FORMAT
    io.write value.to_slice
  end

  private def self.read_string(io : Payload) : String
    size = read_count(io, 1)
    bytes = Bytes.new(size)
    io.read_fully(bytes)
    String.new(bytes)
  end

  # A count of things that each take at least *least* bytes, read from a
  # section and held to what the section has before anything is sized by
  # it. Every count and every length in a section goes through here: the
  # number is the file's claim and the bytes are the evidence, and an array
  # of two thousand million strings asked for on a claim alone was 16 GiB
  # the reader zeroed before the first string turned out not to be there.
  #
  # Held twice. To what is left of the section, which is the sentence a
  # single count that is too large gets. And to the section as a whole:
  # *least* is the bytes an element takes itself, apart from whatever its
  # own counts go on to claim, so the claims of every count in a section
  # are of different bytes and cannot come to more than the section has.
  # The first alone was not a bound on what a section makes a reader
  # allocate, because a type's declarations nest and each level was
  # measured against the same remainder: a level claimed all that was left
  # in elements, spent the 77 bytes of one, and the level inside it claimed
  # all that was left again, every level's array alive at once. 385 KB of
  # section was 1.9 GiB committed before the file was refused. What a
  # section's arrays hold together is now no more elements than it has
  # bytes for.
  private def self.read_count(io : Payload, least : Int32) : Int32
    count = io.read_bytes(UInt32, FORMAT)
    left = io.size - io.pos
    claim = count.to_u64 * least
    if claim > left
      raise Overclaim.new("a section counts #{count} of something that takes #{least} " \
                          "#{least == 1 ? "byte" : "bytes"} or more each, and has #{left} bytes left")
    end
    io.claimed += claim
    if io.claimed > io.size
      raise Overclaim.new("a section's counts claim #{io.claimed} bytes between them, and it is #{io.size} bytes long")
    end
    count.to_i32
  end
end
