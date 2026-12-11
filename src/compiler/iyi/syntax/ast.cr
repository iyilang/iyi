require "./effect"

# Helper for `#pretty_print` implementation. It describes the type.
private def pp_type(pp, left, right, &) : Nil
  pp.text left
  pp.group_sub do
    pp.nest(2) do
      pp.breakable ""
      yield
    end
    pp.breakable ""
  end
  pp.text right
end

# Helper for `#pretty_print` to emit optional properties.
private macro pp_option(pp, name, comma = true, default = nil)
  %value = {{ name.id }}
  if %value {% if default %}!= {{ default }}{% end %}
    {{ pp }}.comma if {{ comma }}
    {{ pp }}.group do
      {{ pp }}.text "#{{{name.id.stringify}}.rchop('?').lchop("self.")}: "
      %value.pretty_print({{ pp }})
    end
    true
  else
    false
  end
end

# Helper for joining elements with commas in `#pretty_print`.
private def pp_join(pp, ary)
  ary.each_with_index do |elem, i|
    pp.comma if i > 0
    elem.pretty_print(pp)
  end
end

module Iyi
  # Base class for nodes in the grammar.
  abstract class ASTNode
    # The location where this node starts, or `nil`
    # if the location is not known.
    property location : Location?

    # The location where this node ends, or `nil`
    # if the location is not known.
    property end_location : Location?

    # Updates this node's location and returns `self`
    def at(@location : Location?)
      self
    end

    # Sets this node's location and end location to those
    # of `node`, and returns `self`
    def at(node : ASTNode)
      @location = node.location
      @end_location = node.end_location
      self
    end

    # Updates this node's end location and returns `self`
    def at_end(@end_location : Location?)
      self
    end

    # Sets this node's end location to those of `node` and
    # returns self
    def at_end(node : ASTNode)
      @end_location = node.end_location
      self
    end

    # Returns the number of lines between start and end locations
    def length : Int32?
      Location.lines(location, end_location)
    end

    # Returns a deep copy of this node. Copied nodes retain
    # the location and end location of the original nodes.
    def clone
      clone = clone_without_location
      clone.location = location
      clone.end_location = end_location
      clone.doc = doc
      clone
    end

    # Returns the doc comment attached to this node. Not every node
    # supports having doc comments, so by default this returns `nil`.
    def doc
    end

    # Attaches a doc comment to this node. Not every node supports
    # having doc comments, so by default this does nothing and some
    # subclasses implement this.
    def doc=(doc)
    end

    def name_location
      nil
    end

    def name_size
      0
    end

    def visibility=(visibility : Visibility)
    end

    def visibility
      Visibility::Public
    end

    def nop?
      self.is_a?(Nop)
    end

    def true_literal?
      self.is_a?(BoolLiteral) && self.value
    end

    def false_literal?
      self.is_a?(BoolLiteral) && !self.value
    end

    def self.class_desc : String
      {{@type.name.split("::").last.id.stringify}}
    end

    def class_desc
      self.class.class_desc
    end

    def pretty_print(pp)
      pp.text to_s
    end

    # It yields itself for any node, but `Expressions` yields first node
    # if it holds only a node.
    def single_expression
      single_expression? || self
    end

    # It yields `nil` always.
    # (It is overridden by `Expressions` to implement `#single_expression`.)
    def single_expression?
      nil
    end

    def inspect(io : IO) : Nil
      PrettyPrint.format(self, io, 79)
    end
  end

  class Nop < ASTNode
    def clone_without_location
      Nop.new
    end

    def_equals_and_hash

    def pretty_print(pp) : Nil
      pp.text "Nop.new"
    end
  end

  # A container for one or many expressions.
  class Expressions < ASTNode
    enum Keyword
      None
      Paren
      Begin
    end

    property expressions : Array(ASTNode)
    property keyword : Keyword = Keyword::None

    def self.from(obj : Nil)
      Nop.new
    end

    def self.from(obj : Array)
      case obj.size
      when 0
        Nop.new
      when 1
        obj.first
      else
        new obj
      end
    end

    def self.from(obj : ASTNode)
      obj
    end

    # Concatenates two AST nodes into a single `Expressions` node, removing
    # `Nop`s and merging keyword-less expressions into a single node.
    #
    # *x* and *y* may be modified in-place if they are already `Expressions`
    # nodes.
    def self.concat!(x : ASTNode, y : ASTNode) : ASTNode
      return x if y.is_a?(Nop)
      return y if x.is_a?(Nop)

      if x.is_a?(Expressions) && x.keyword.none?
        if y.is_a?(Expressions) && y.keyword.none?
          x.expressions.concat(y.expressions)
        else
          x.expressions << y
        end
        x.at_end(y.end_location)
      elsif y.is_a?(Expressions) && y.keyword.none?
        y.expressions.unshift(x)
        y.at(x.location)
      else
        Expressions.new([x, y] of ASTNode).at(x.location).at_end(y.end_location)
      end
    end

    def initialize(@expressions = [] of ASTNode)
    end

    def empty?
      @expressions.empty?
    end

    def [](i)
      @expressions[i]
    end

    def last
      @expressions.last
    end

    def location
      @location || @expressions.first?.try &.location
    end

    def end_location
      @end_location || @expressions.last?.try &.end_location
    end

    # It yields first node if this holds only one node, or yields `nil`.
    def single_expression?
      return @expressions.first.single_expression if @expressions.size == 1

      nil
    end

    def accept_children(visitor)
      @expressions.each &.accept visitor
    end

    def clone_without_location
      Expressions.new(@expressions.clone).tap &.keyword = keyword
    end

    def_equals_and_hash expressions

    def pretty_print(pp) : Nil
      if keyword.none?
        before, after = "Expressions[", "]"
      else
        before, after = "Expressions.#{keyword.to_s.downcase}(", ")"
      end
      pp_type(pp, before, after) do
        pp_join(pp, expressions)
      end
    end
  end

  # The nil literal.
  #
  #     'nil'
  #
  class NilLiteral < ASTNode
    def clone_without_location
      NilLiteral.new
    end

    def_equals_and_hash

    def pretty_print(pp) : Nil
      pp.text "NilLiteral.new"
    end
  end

  # A bool literal.
  #
  #     'true' | 'false'
  #
  class BoolLiteral < ASTNode
    property value : Bool

    def initialize(@value)
    end

    def clone_without_location
      BoolLiteral.new(@value)
    end

    def_equals_and_hash value

    def pretty_print(pp) : Nil
      pp_type(pp, "BoolLiteral[", "]") do
        value.pretty_print(pp)
      end
    end
  end

  # The kind of primitive numbers.
  enum NumberKind
    I8
    I16
    I32
    I64
    I128
    U8
    U16
    U32
    U64
    U128
    F32
    F64

    def to_s : String
      super.downcase
    end

    # TODO: rename to `bit_width`
    def bytesize
      case self
      in .i8?   then 8
      in .i16?  then 16
      in .i32?  then 32
      in .i64?  then 64
      in .i128? then 128
      in .u8?   then 8
      in .u16?  then 16
      in .u32?  then 32
      in .u64?  then 64
      in .u128? then 128
      in .f32?  then 32
      in .f64?  then 64
      end
    end

    def signed_int?
      i8? || i16? || i32? || i64? || i128?
    end

    def unsigned_int?
      u8? || u16? || u32? || u64? || u128?
    end

    def float?
      f32? || f64?
    end

    def self.from_number(number : Number::Primitive) : self
      case number
      in Int8    then I8
      in Int16   then I16
      in Int32   then I32
      in Int64   then I64
      in Int128  then I128
      in UInt8   then U8
      in UInt16  then U16
      in UInt32  then U32
      in UInt64  then U64
      in UInt128 then U128
      in Float32 then F32
      in Float64 then F64
      end
    end

    def cast(number) : Number::Primitive
      case self
      in .i8?   then number.to_i8
      in .i16?  then number.to_i16
      in .i32?  then number.to_i32
      in .i64?  then number.to_i64
      in .i128? then number.to_i128
      in .u8?   then number.to_u8
      in .u16?  then number.to_u16
      in .u32?  then number.to_u32
      in .u64?  then number.to_u64
      in .u128? then number.to_u128
      in .f32?  then number.to_f32
      in .f64?  then number.to_f64
      end
    end
  end

  # Any number literal.
  class NumberLiteral < ASTNode
    include Comparable(self)

    property value : String
    property kind : NumberKind
    # iyi: written with a suffix. One written without takes the other operand's
    # integer type in an iyi file (Call#iyi_check_integer_operands), and its
    # kind cannot say which it was: `2` and `2_i32` are both `i32`, and
    # `3000000000` is `i64` with no suffix.
    property? suffixed : Bool
    # iyi: the literal as written, where its value reads otherwise
    # (`0xffffffff`, `1_000`), for a message that quotes it.
    property written : String?

    def initialize(@value : String, @kind : NumberKind = :i32, @suffixed : Bool = false, @written : String? = nil)
    end

    # The kind the lexer gives *value* written with no suffix, nil when a suffix is the only way to write it.
    def self.unsuffixed_integer_kind(value : String) : NumberKind?
      if value.to_i32?
        NumberKind::I32
      elsif value.to_i64?
        NumberKind::I64
      elsif value.to_u64?
        NumberKind::U64
      end
    end

    def self.new(value : Number)
      new(value.to_s, NumberKind.from_number(value))
    end

    def has_sign?
      @value[0].in?('+', '-')
    end

    def integer_value
      unless kind.signed_int? || kind.unsigned_int?
        raise "BUG: called 'integer_value' for non-integer literal"
      end

      kind.cast(value).as(Int)
    end

    # Returns true if this literal is representable in the *other_type*. Used to
    # define number literal autocasting.
    #
    # TODO: if *other_type* is a `FloatType` then precision loss and overflow
    # may occur (#11710)
    def representable_in?(other_type)
      case {self.type, other_type}
      when {IntegerType, IntegerType}
        min, max = other_type.range
        min <= integer_value <= max
      when {IntegerType, FloatType}
        true
      when {FloatType, FloatType}
        true
      else
        false
      end
    end

    def <=>(other : self)
      if (kind.signed_int? || kind.unsigned_int?) && (other.kind.signed_int? || other.kind.unsigned_int?)
        integer_value <=> other.integer_value
      else
        value.to_f64 <=> other.value.to_f64
      end
    end

    def succ : self
      if kind.signed_int? || kind.unsigned_int?
        NumberLiteral.new(integer_value.succ.to_s, kind)
      else
        raise "BUG: called 'succ' for non-integer literal"
      end
    end

    def clone_without_location
      NumberLiteral.new(@value, @kind, @suffixed, @written)
    end

    # Integers are equal by value: `value.to_f64` has 53 bits, so 2^55 - 1
    # and 2^55 were one literal - a `case` refused the pair as a duplicate
    # `when`, and the macro `==` answered true. `<=>` is already exact. The
    # hash follows the same key, so equal literals hash alike.
    def ==(other : self)
      return false unless kind == other.kind
      if (mine = exact_integer?) && (theirs = other.exact_integer?)
        mine == theirs
      elsif (mine = float_value?) && (theirs = other.float_value?)
        mine == theirs
      else
        value == other.value
      end
    end

    def hash(hasher)
      hasher = kind.hash(hasher)
      if integer = exact_integer?
        integer.hash(hasher)
      elsif float = float_value?
        float.hash(hasher)
      else
        value.hash(hasher)
      end
    end

    # iyi: an integer literal's value read off its text, not cast to its kind.
    # The kind does not always hold the text: `StringLiteral#to_i` answers an
    # Int32-kind literal for any Int64, and `integer_value` raised on it, so
    # `"99999999999".to_i == "99999999999".to_i` failed the compile where the
    # other compiler answers true. Every integer text fits Int128 or UInt128,
    # and reading the same number always takes the same branch, so equal
    # literals still hash alike. Nil for a float kind.
    protected def exact_integer? : Int128 | UInt128 | Nil
      return nil unless kind.signed_int? || kind.unsigned_int?
      value.to_i128? || value.to_u128?
    end

    # iyi: a float literal's value, or nil when it is out of Float64's range.
    # `1e400` parses, and `==` and `hash` raised `ArgumentError` on it: the
    # parser's check for a duplicate `when` puts the literals in a set, so
    # `case x when 1e400 ... end` was an unhandled exception in the parser,
    # in `fmt` and in the compiler alike. Out of range, the text is the
    # value; `<=>` still raises, for the macro interpreter to report.
    protected def float_value? : Float64?
      value.to_f64?
    end

    def pretty_print(pp) : Nil
      pp_type(pp, "NumberLiteral[", "]") do
        value.pretty_print(pp)
        pp.comma
        pp.text ":#{kind}"
      end
    end
  end

  # A char literal.
  #
  #     "'" \w "'"
  #
  class CharLiteral < ASTNode
    include Comparable(self)

    property value : Char

    def initialize(@value : Char)
    end

    def clone_without_location
      CharLiteral.new(@value)
    end

    def_equals_and_hash value

    def <=>(other : self)
      value <=> other.value
    end

    def succ : self
      CharLiteral.new(value.succ)
    end

    def pretty_print(pp) : Nil
      pp_type(pp, "CharLiteral[", "]") do
        value.pretty_print(pp)
      end
    end
  end

  class StringLiteral < ASTNode
    property value : String

    def initialize(@value : String)
    end

    def clone_without_location
      StringLiteral.new(@value)
    end

    def_equals_and_hash value

    def pretty_print(pp) : Nil
      pp_type(pp, "StringLiteral[", "]") do
        value.pretty_print(pp)
      end
    end
  end

  class StringInterpolation < ASTNode
    property expressions : Array(ASTNode)

    # Removed indentation size.
    # This property is only available when this is created from heredoc.
    property heredoc_indent : Int32

    def initialize(@expressions : Array(ASTNode), @heredoc_indent = 0)
    end

    def accept_children(visitor)
      @expressions.each &.accept visitor
    end

    def clone_without_location
      StringInterpolation.new(@expressions.clone)
    end

    def_equals_and_hash expressions

    def pretty_print(pp) : Nil
      pp_type(pp, "StringInterpolation[", "]") do
        pp.group do
          pp_join(pp, expressions)
        end
      end
    end
  end

  class SymbolLiteral < ASTNode
    property value : String

    def initialize(@value : String)
    end

    def clone_without_location
      SymbolLiteral.new(@value)
    end

    def_equals_and_hash value

    def pretty_print(pp) : Nil
      pp_type(pp, "SymbolLiteral[", "]") do
        value.pretty_print(pp)
      end
    end
  end

  # An array literal.
  #
  #  '[' [ expression [ ',' expression ]* ] ']'
  #
  class ArrayLiteral < ASTNode
    property elements : Array(ASTNode)
    property of : ASTNode?
    property name : ASTNode?

    def initialize(@elements = [] of ASTNode, @of = nil, @name = nil)
    end

    def self.map(values, of = nil, &)
      new(values.map { |value| (yield value).as(ASTNode) }, of: of)
    end

    def self.map_with_index(values, &)
      new(values.map_with_index { |value, idx| (yield value, idx).as(ASTNode) }, of: nil)
    end

    def accept_children(visitor)
      @name.try &.accept visitor
      elements.each &.accept visitor
      @of.try &.accept visitor
    end

    def clone_without_location
      ArrayLiteral.new(@elements.clone, @of.clone, @name.clone)
    end

    def_equals_and_hash @elements, @of, @name

    def pretty_print(pp) : Nil
      pp_type(pp, "ArrayLiteral[", "]") do
        pp.group do
          pp_join(pp, elements)
        end

        pp_option pp, of, comma: !elements.empty?
        pp_option pp, name, comma: !elements.empty? || of
      end
    end
  end

  class HashLiteral < ASTNode
    property entries : Array(Entry)
    property of : Entry?
    property name : ASTNode?

    def initialize(@entries = [] of Entry, @of = nil, @name = nil)
    end

    def accept_children(visitor)
      @name.try &.accept visitor
      @entries.each do |entry|
        entry.key.accept visitor
        entry.value.accept visitor
      end
      if of = @of
        of.key.accept visitor
        of.value.accept visitor
      end
    end

    def clone_without_location
      HashLiteral.new(@entries.clone, @of.clone, @name.clone)
    end

    def_equals_and_hash @entries, @of, @name

    record Entry, key : ASTNode, value : ASTNode do
      def pretty_print(pp) : Nil
        pp_type(pp, "HashLiteral::Entry[", "]") do
          key.pretty_print pp
          pp.comma
          value.pretty_print pp
        end
      end
    end

    def pretty_print(pp) : Nil
      pp_type(pp, "HashLiteral[", "]") do
        pp.group do
          pp_join(pp, entries)
        end
        pp_option pp, of, comma: !entries.empty?
        pp_option pp, name, comma: !entries.empty? || of
      end
    end
  end

  class NamedTupleLiteral < ASTNode
    property entries : Array(Entry)

    def initialize(@entries = [] of Entry)
    end

    def accept_children(visitor)
      @entries.each do |entry|
        entry.value.accept visitor
      end
    end

    def clone_without_location
      NamedTupleLiteral.new(@entries.clone)
    end

    def_equals_and_hash @entries

    record Entry, key : String, value : ASTNode

    def pretty_print(pp) : Nil
      pp_type(pp, "NamedTupleLiteral[", "]") do
        entries.each_with_index do |entry, i|
          pp.comma if i > 0
          entry.key.pretty_print pp
          pp.text ": "
          entry.value.pretty_print pp
        end
      end
    end
  end

  class RangeLiteral < ASTNode
    property from : ASTNode
    property to : ASTNode
    property? exclusive : Bool

    def initialize(@from, @to, @exclusive)
    end

    def accept_children(visitor)
      @from.accept visitor
      @to.accept visitor
    end

    def clone_without_location
      RangeLiteral.new(@from.clone, @to.clone, @exclusive.clone)
    end

    def_equals_and_hash @from, @to, @exclusive

    def pretty_print(pp) : Nil
      pp_type(pp, "RangeLiteral[", "]") do
        from.pretty_print(pp)
        pp.comma
        to.pretty_print(pp)
        pp_option pp, exclusive?
      end
    end
  end

  # iyi: the flags a regex literal carries, owned by the compiler. This was the
  # stdlib's `Regex::CompileOptions`, which tied the AST to `regex.cr`, the file
  # that links pcre2; the bit values stay pcre2's so a `.cr` program still reads
  # the same `Regex::Options` number it always did (SPEC.md III.10, Appendix B
  # #22). MULTILINE keeps Crystal's meaning, PCRE2's MULTILINE and DOTALL
  # together, which is why it is 6 and not 2.
  @[Flags]
  enum RegexOptions
    None        =           0
    IGNORE_CASE = 0x0000_0001
    MULTILINE   = 0x0000_0006
    EXTENDED    = 0x0000_0008
    # Never set by the parser. @[Flags] inspect prints All when every
    # member is on, and imx is those three bits; a reserved member
    # keeps the inspect naming the flags a literal actually carried.
    Reserved = 0x4000_0000
  end

  class RegexLiteral < ASTNode
    property value : ASTNode
    property options : RegexOptions

    def initialize(@value, @options = RegexOptions::None)
    end

    def accept_children(visitor)
      @value.accept visitor
    end

    def clone_without_location
      RegexLiteral.new(@value.clone, @options)
    end

    def_equals_and_hash @value, @options

    def pretty_print(pp) : Nil
      pp_type(pp, "RegexLiteral[", "]") do
        value.pretty_print(pp)
        pp_option(pp, options, default: RegexOptions::None)
      end
    end
  end

  class TupleLiteral < ASTNode
    property elements : Array(ASTNode)

    def initialize(@elements)
    end

    def self.map(values, &)
      new(values.map { |value| (yield value).as(ASTNode) })
    end

    def self.map_with_index(values, &)
      new(values.map_with_index { |value, idx| (yield value, idx).as(ASTNode) })
    end

    def accept_children(visitor)
      elements.each &.accept visitor
    end

    def clone_without_location
      TupleLiteral.new(elements.clone)
    end

    def_equals_and_hash elements

    def pretty_print(pp) : Nil
      pp_type(pp, "TupleLiteral[", "]") do
        pp_join(pp, elements)
      end
    end
  end

  module SpecialVar
    def special_var?
      @name.starts_with? '$'
    end
  end

  # A local variable or block argument.
  class Var < ASTNode
    include SpecialVar

    property name : String
    property doc : String?

    def initialize(@name : String)
    end

    def name_size
      name.size
    end

    def clone_without_location
      Var.new(@name)
    end

    def_equals_and_hash name

    def pretty_print(pp) : Nil
      pp_type(pp, "Var[", "]") do
        name.pretty_print(pp)
      end
    end
  end

  # A code block.
  #
  #     'do' [ '|' arg [ ',' arg ]* '|' ]
  #       body
  #     'end'
  #   |
  #     '{' [ '|' arg [ ',' arg ]* '|' ] body '}'
  #
  class Block < ASTNode
    property args : Array(Var)
    property body : ASTNode
    property call : Call?
    property splat_index : Int32?

    # When a block argument unpacks, the corresponding Var will
    # have an empty name, and `unpacks` will have the unpacked
    # Expressions in that index.
    property unpacks : Hash(Int32, Expressions)?

    def initialize(@args = [] of Var, body = nil, @splat_index = nil, @unpacks = nil)
      @body = Expressions.from body
    end

    def accept_children(visitor)
      @args.each &.accept visitor
      @body.accept visitor
      @unpacks.try &.each_value &.accept visitor
    end

    def clone_without_location
      Block.new(@args.clone, @body.clone, @splat_index, @unpacks.clone)
    end

    def has_any_args?
      args.present?
    end

    def_equals_and_hash args, body, splat_index, unpacks

    def pretty_print(pp) : Nil
      pp_type(pp, "Block[", "]") do
        pp.group do
          pp_join(pp, args)
        end
        pp_option(pp, body, comma: !args.empty?)
        pp_option(pp, splat_index)
      end
    end
  end

  # A method call.
  #
  #     [ obj '.' ] name '(' ')' [ block ]
  #   |
  #     [ obj '.' ] name '(' arg [ ',' arg ]* ')' [ block ]
  #   |
  #     [ obj '.' ] name arg [ ',' arg ]* [ block ]
  #   |
  #     arg name arg
  #
  # The last syntax is for infix operators, and name will be
  # the symbol of that operator instead of a string.
  #
  class Call < ASTNode
    property obj : ASTNode?
    property name : String
    property args : Array(ASTNode)
    property block : Block?
    property block_arg : ASTNode?
    property named_args : Array(NamedArgument)?
    property name_location : Location?
    # iyi: true only on calls the compiler synthesized itself — the
    # definition-site typing probes (semantic/definition_typing.cr).
    # References and every other "who calls this" answer skip them: a
    # person is never asking about the compiler's own probe.
    property? iyi_synthetic = false
    # iyi: true on a call whose `expanded` is the compiler's own lowering
    # rather than a macro's - the slice literal, which takes the address of
    # the constant holding its elements. The unsafe check (SPEC.md III.13)
    # reads what the person wrote, so it follows the calls of such an
    # expansion and refuses nothing in it.
    property? iyi_compiler_expansion = false
    @name_size = -1
    property doc : String?
    property visibility = Visibility::Public
    property? global : Bool
    property? expansion = false
    property? args_in_brackets = false
    property? has_parentheses = false
    # iyi: a bare `group do ... end` in a `.iyi` file, recognised by name
    # the way `.or` and `.or_panic` are (SPEC.md III.1.3, III.4.9), so the
    # normalizer can expand the typed form without guessing from the name
    # of a call a Crystal file is free to mean differently.
    property? iyi_group = false

    # iyi: written with an attached `!`, which propagates here and is the
    # other library's mutating spelling, so `a.sort!` is asked of `sort`
    # and the undefined-method hint names `sort_in_place` (SPEC.md III.1.7a).
    property? iyi_banged = false

    # iyi: where the `//` this receiverless call stands to the right of
    # begins. `x = 1 // the answer` is a comment in the languages people
    # come from and integer division here, so the words after it are calls,
    # and "undefined local variable or method 'answer'" pointed at the last
    # word of the comment without a word about the `//`.
    property iyi_after_floor_div : Location?

    # iyi: this call's answer came out of an *open* set — a module's including
    # types, or a generic's instantiations (SPEC.md III.6).
    #
    # The machine code under it is one type-id test per member of that set,
    # and the set is the whole program's: anybody may include a module. So the
    # code answers a question the module that wrote the call cannot, and the
    # def holding it cannot cross a boundary as object code. Marked where the
    # set is read — `Call#lookup_matches_in` — because nothing about the
    # call's own shape says which kind of receiver it had.
    property? iyi_open_dispatch = false

    def initialize(@obj : ASTNode?, @name : String, @args : Array(ASTNode) = [] of ASTNode, @block = nil, @block_arg = nil, @named_args = nil, @global : Bool = false)
      if block = @block
        block.call = self
      end
    end

    def self.new(obj : ASTNode?, name : String, *args : ASTNode, block : Block? = nil, block_arg : ASTNode? = nil, named_args : Array(NamedArgument)? = nil, global : Bool = false)
      {% if compare_versions(Crystal::VERSION, "1.5.0") > 0 %}
        new obj, name, [*args] of ASTNode, block: block, block_arg: block_arg, named_args: named_args, global: global
      {% else %}
        new obj, name, args.to_a(&.as(ASTNode)), block: block, block_arg: block_arg, named_args: named_args, global: global
      {% end %}
    end

    def self.new(name : String, args : Array(ASTNode) = [] of ASTNode, block : Block? = nil, block_arg : ASTNode? = nil, named_args : Array(NamedArgument)? = nil, global : Bool = false)
      new(nil, name, args, block: block, block_arg: block_arg, named_args: named_args, global: global)
    end

    def self.new(name : String, *args : ASTNode, block : Block? = nil, block_arg : ASTNode? = nil, named_args : Array(NamedArgument)? = nil, global : Bool = false)
      new(nil, name, *args, block: block, block_arg: block_arg, named_args: named_args, global: global)
    end

    def self.global(name, *args : ASTNode)
      new nil, name, *args, global: true
    end

    def name_size
      if @name_size == -1
        @name_size = name.to_s.ends_with?('=') || name.to_s.ends_with?('@') ? name.size - 1 : name.size
      end
      @name_size
    end

    setter name_size

    def accept_children(visitor)
      @obj.try &.accept visitor
      @args.each &.accept visitor
      @named_args.try &.each &.accept visitor
      @block_arg.try &.accept visitor
      @block.try &.accept visitor
    end

    def clone_without_location
      clone = Call.new(@obj.clone, @name, @args.clone, @block.clone, @block_arg.clone, @named_args.clone, @global)
      clone.name_location = name_location
      clone.has_parentheses = has_parentheses?
      clone.name_size = name_size
      clone.expansion = expansion?
      clone.iyi_group = iyi_group?
      clone.iyi_open_dispatch = iyi_open_dispatch?
      clone.iyi_banged = iyi_banged?
      clone.iyi_after_floor_div = iyi_after_floor_div
      clone
    end

    def name_end_location
      loc = @name_location
      return unless loc

      Location.new(loc.filename, loc.line_number, loc.column_number + name_size - 1, loc.artifact, loc.origin)
    end

    # Returns `true` if this call has any arguments.
    #
    # Does not consider a block, only block argument.
    # `foo {}` would be `false`, but `foo(&x)` would be `true`.
    def has_any_args?
      args.present? || !named_args.nil? || !block_arg.nil?
    end

    def_equals_and_hash obj, name, args, block, block_arg, named_args, global?

    def pretty_print(pp) : Nil
      pp_type(pp, "Call[", "]") do
        if obj = @obj
          obj.pretty_print(pp)
          pp.comma
        end
        name.pretty_print(pp)
        unless args.empty?
          pp.comma
          args.pretty_print(pp)
        end
        pp_option(pp, block)
        pp_option(pp, block_arg)
        pp_option(pp, named_args)
        pp_option(pp, global?)
      end
    end
  end

  class NamedArgument < ASTNode
    property name : String
    property value : ASTNode

    def initialize(@name : String, @value : ASTNode)
    end

    def accept_children(visitor)
      @value.accept visitor
    end

    def clone_without_location
      NamedArgument.new(name, value.clone)
    end

    def end_location
      @end_location || value.end_location
    end

    def_equals_and_hash name, value

    def pretty_print(pp) : Nil
      pp_type(pp, "NamedArgument[", "]") do
        name.pretty_print(pp)
        pp.comma
        value.pretty_print(pp)
      end
    end
  end

  # An if expression.
  #
  #     'if' cond
  #       then
  #     [
  #     'else'
  #       else
  #     ]
  #     'end'
  #
  # An if elsif end is parsed as an If whose
  # else is another If.
  class If < ASTNode
    property cond : ASTNode
    property then : ASTNode
    property else : ASTNode
    property? ternary : Bool

    # The location of the `else` keyword if present.
    property else_location : Location?

    # iyi: the `if false` a definition-site probe is wrapped in
    # (semantic/definition_typing.cr). The main visitor types each one on
    # its own and keeps going past an error, so every def that does not
    # type is reported rather than the first.
    property? iyi_definition_probe = false

    def initialize(@cond, a_then = nil, a_else = nil, @ternary = false)
      @then = Expressions.from a_then
      @else = Expressions.from a_else
    end

    def accept_children(visitor)
      @cond.accept visitor
      @then.accept visitor
      @else.accept visitor
    end

    def clone_without_location
      If.new(@cond.clone, @then.clone, @else.clone, @ternary)
    end

    def_equals_and_hash @cond, @then, @else

    def pretty_print(pp) : Nil
      pp_type(pp, "If[", "]") do
        cond.pretty_print(pp)
        if a_then = @then
          pp.comma
          a_then.pretty_print(pp)
        end
        if a_else = @else
          pp.comma
          a_else.pretty_print(pp)
        end
        pp_option(pp, ternary?)
      end
    end
  end

  class Unless < ASTNode
    property cond : ASTNode
    property then : ASTNode
    property else : ASTNode

    # The location of the `else` keyword if present.
    property else_location : Location?

    def initialize(@cond, a_then = nil, a_else = nil)
      @then = Expressions.from a_then
      @else = Expressions.from a_else
    end

    def accept_children(visitor)
      @cond.accept visitor
      @then.accept visitor
      @else.accept visitor
    end

    def clone_without_location
      Unless.new(@cond.clone, @then.clone, @else.clone)
    end

    def_equals_and_hash @cond, @then, @else

    def pretty_print(pp) : Nil
      pp_type(pp, "Unless[", "]") do
        cond.pretty_print(pp)
        if a_then = @then
          pp.comma
          a_then.pretty_print(pp)
        end
        if a_else = @else
          pp.comma
          a_else.pretty_print(pp)
        end
      end
    end
  end

  # Assign expression.
  #
  #     target '=' value
  #
  class Assign < ASTNode
    property target : ASTNode
    property value : ASTNode
    property doc : String?

    def initialize(@target, @value)
    end

    def visibility=(visibility)
      target.visibility = visibility
    end

    # iyi: `pub` on a constant, forwarded the way visibility is.
    def exported=(exported : Bool)
      target = @target
      target.exported = exported if target.is_a?(Path)
    end

    def accept_children(visitor)
      @target.accept visitor
      @value.accept visitor
    end

    def end_location
      @end_location || value.end_location
    end

    def clone_without_location
      Assign.new(@target.clone, @value.clone)
    end

    def_equals_and_hash @target, @value

    def pretty_print(pp) : Nil
      pp_type(pp, "Assign[", "]") do
        target.pretty_print(pp)
        pp.comma
        value.pretty_print(pp)
      end
    end
  end

  # Operator assign expression.
  #
  #     target op'=' value
  #
  # For example if `op` is `+` then the above is:
  #
  #     target '+=' value
  class OpAssign < ASTNode
    property target : ASTNode
    property op : String
    property value : ASTNode
    property name_location : Location?

    def initialize(@target, @op, @value)
    end

    def accept_children(visitor)
      @target.accept visitor
      @value.accept visitor
    end

    def end_location
      @end_location || value.end_location
    end

    def clone_without_location
      OpAssign.new(@target.clone, @op, @value.clone)
    end

    def_equals_and_hash @target, @op, @value

    def pretty_print(pp) : Nil
      pp_type(pp, "OpAssign[", "]") do
        target.pretty_print(pp)
        pp.comma
        op.pretty_print(pp)
        pp.comma
        value.pretty_print(pp)
      end
    end
  end

  # Assign expression.
  #
  #     target [',' target]+ '=' value [',' value]*
  #
  class MultiAssign < ASTNode
    property targets : Array(ASTNode)
    property values : Array(ASTNode)

    def initialize(@targets, @values)
    end

    def accept_children(visitor)
      @targets.each &.accept visitor
      @values.each &.accept visitor
    end

    def end_location
      @end_location || @values.last.end_location
    end

    def clone_without_location
      MultiAssign.new(@targets.clone, @values.clone)
    end

    def_equals_and_hash @targets, @values

    def pretty_print(pp) : Nil
      pp_type(pp, "MultiAssign[", "]") do
        targets.pretty_print(pp)
        pp.comma
        values.pretty_print(pp)
      end
    end
  end

  # An instance variable.
  class InstanceVar < ASTNode
    property name : String

    def initialize(@name)
    end

    def name_size
      name.size
    end

    def clone_without_location
      InstanceVar.new(@name)
    end

    def_equals_and_hash name

    def pretty_print(pp) : Nil
      pp_type(pp, "InstanceVar[", "]") do
        name.pretty_print(pp)
      end
    end
  end

  class ReadInstanceVar < ASTNode
    property obj : ASTNode
    property name : String

    def initialize(@obj, @name)
    end

    def accept_children(visitor)
      @obj.accept visitor
    end

    def clone_without_location
      ReadInstanceVar.new(@obj.clone, @name)
    end

    def_equals_and_hash @obj, @name

    def pretty_print(pp) : Nil
      pp_type(pp, "ReadInstanceVar[", "]") do
        obj.pretty_print(pp)
        pp.comma
        name.pretty_print(pp)
      end
    end
  end

  class ClassVar < ASTNode
    property name : String

    def initialize(@name)
    end

    def clone_without_location
      ClassVar.new(@name)
    end

    def_equals_and_hash name

    def pretty_print(pp) : Nil
      pp_type(pp, "ClassVar[", "]") do
        name.pretty_print(pp)
      end
    end
  end

  # A global variable.
  class Global < ASTNode
    property name : String

    def initialize(@name)
    end

    def name_size
      name.size
    end

    def clone_without_location
      Global.new(@name)
    end

    def_equals_and_hash name

    def pretty_print(pp) : Nil
      pp_type(pp, "Global[", "]") do
        name.pretty_print(pp)
      end
    end
  end

  abstract class BinaryOp < ASTNode
    property left : ASTNode
    property right : ASTNode

    def initialize(@left, @right)
    end

    def accept_children(visitor)
      @left.accept visitor
      @right.accept visitor
    end

    def end_location
      @end_location || @right.end_location
    end

    def_equals_and_hash left, right

    def pretty_print(pp) : Nil
      _, _, name = self.class.name.rpartition("::")
      pp_type(pp, "#{name}[", "]") do
        left.pretty_print(pp)
        pp.comma
        right.pretty_print(pp)
      end
    end
  end

  # Expressions and.
  #
  #     expression '&&' expression
  #
  class And < BinaryOp
    def clone_without_location
      And.new(@left.clone, @right.clone)
    end
  end

  # Expressions or.
  #
  #     expression '||' expression
  #
  class Or < BinaryOp
    def clone_without_location
      Or.new(@left.clone, @right.clone)
    end
  end

  # A def argument.
  class Arg < ASTNode
    include SpecialVar

    # The internal name
    property name : String
    property external_name : String
    property default_value : ASTNode?
    property restriction : ASTNode?
    property doc : String?
    property parsed_annotations : Array(Annotation)?

    def initialize(@name : String, @default_value : ASTNode? = nil, @restriction : ASTNode? = nil, external_name : String? = nil, @parsed_annotations : Array(Annotation)? = nil)
      @external_name = external_name || @name
    end

    def accept_children(visitor)
      @default_value.try &.accept visitor
      @restriction.try &.accept visitor
    end

    def name_size
      name.size
    end

    def clone_without_location
      Arg.new @name, @default_value.clone, @restriction.clone, @external_name.clone, @parsed_annotations.clone
    end

    def_equals_and_hash name, default_value, restriction, external_name, parsed_annotations

    def pretty_print(pp) : Nil
      pp_type(pp, "Arg[", "]") do
        name.pretty_print(pp)
        pp_option(pp, default_value)
        pp_option(pp, restriction)
        if @external_name != @name
          pp_option(pp, external_name)
        end
      end
    end
  end

  # The Proc notation in the type grammar:
  #
  #    input1, input2, ..., inputN -> output
  class ProcNotation < ASTNode
    property inputs : Array(ASTNode)?
    property output : ASTNode?

    def initialize(@inputs = nil, @output = nil)
    end

    def accept_children(visitor)
      @inputs.try &.each &.accept visitor
      @output.try &.accept visitor
    end

    def clone_without_location
      ProcNotation.new(@inputs.clone, @output.clone)
    end

    def_equals_and_hash inputs, output

    def pretty_print(pp) : Nil
      pp_type(pp, "ProcNotation[", "]") do
        if inputs = @inputs
          pp_join(pp, inputs)
        end
        if output = @output
          pp.comma if @inputs
          output.pretty_print(pp)
        end
      end
    end
  end

  # A method definition.
  #
  #     'def' [ receiver '.' ] name
  #       body
  #     'end'
  #   |
  #     'def' [ receiver '.' ] name '(' [ arg [ ',' arg ]* ] ')'
  #       body
  #     'end'
  #
  class Def < ASTNode
    property free_vars : Array(String)?
    # iyi: `def f(x : T) forall T : Show` — the trait each free variable is
    # bounded by, if any (SPEC.md II.7 rule 3).
    #
    # Unlike a bound on an *impl*'s parameter, this one makes nothing
    # conditional: the method exists either way, and the bound is a check
    # performed where the free variable binds to a concrete type.
    property free_var_bounds : Hash(String, ASTNode)?
    # iyi: `def max : Elem where Elem : Comparable` — a bound on a name the
    # method did not introduce, which is how a trait says a default method is
    # only valid for some answers to its associated types (SPEC.md II.6).
    property where_bounds : Hash(String, ASTNode)?
    property receiver : ASTNode?
    property name : String
    property args : Array(Arg)
    property double_splat : Arg?
    property body : ASTNode
    property block_arg : Arg?
    property return_type : ASTNode?
    # Number of block arguments accepted by this method.
    # `nil` if it does not receive a block.
    property block_arity : Int32?
    property name_location : Location?
    property splat_index : Int32?
    property doc : String?
    property visibility = Visibility::Public
    # iyi: `pub def` — exported, so it appears in `.iyimod` (R-2).
    property? exported = false

    # iyi: written in an `impl` body (SPEC.md IV.2).
    #
    # An impl defines its methods on the target type, so by the time anything
    # looks at them they are the target's like any other. This is the only
    # record that they were the impl's, and the artifact needs it: `impl Cmp
    # for Int32` puts a method on a type its module does not export.
    property? iyi_from_impl = false

    # iyi: read from a `.iyimod` rather than from source (SPEC.md IV.1).
    #
    # There is no body under this signature and there is not meant to be one:
    # the artifact carries what another module may call, not how it is done. A
    # call to it is typed from its return annotation, which R-2 guarantees is
    # written down. That is exactly as far as an artifact takes a build, and it
    # is why one that reads artifacts cannot yet generate code.
    property? iyi_from_artifact = false

    # iyi: read from a `.iyimod` *with* its body, from `MonoBodies` (SPEC.md
    # IV.1g).
    #
    # The opposite of the flag above, and the reason both are needed: a def
    # arrives with a body when it is one the consumer has to compile — a
    # generic type's method, a trait's default, a method that takes a block.
    # The type it is on came from the artifact either way, so the type is no
    # longer enough to say whose machine code this is.
    property? iyi_body_travelled = false

    # iyi: written by the compiler rather than by the module (SPEC.md IV.2).
    #
    # An `enum` gets a question method per member wherever it is declared, so
    # a consumer that read one out of an artifact would be handed a second
    # copy of a method its own compiler already made. The author's own methods
    # on that enum are a different thing entirely and have to travel — `Path::
    # Kind.native` is one, and without it `std/path` and `std/dir` could not
    # be consumed as artifacts — so the two have to be told apart, and the
    # place that knows is the one that writes them.
    property? iyi_compiler_made = false

    # iyi: the *written* def this one was instantiated from (SPEC.md III.6).
    #
    # A typed def is a clone of it, and the clone is what holds the body every
    # question about machine code is asked of — while the artifact writers hold
    # the written one, out of the type's own `defs`. `Iyi::OpenTravel` walks the
    # first and marks the second, and this is the only way back.
    property iyi_origin : Def?

    # iyi: this def's machine code enumerates the members of an open type, or
    # it calls something whose does (SPEC.md III.6).
    #
    # Set after semantic analysis by `Iyi::OpenTravel`, read where an artifact
    # decides what travels. Such a body has to: the producer's object code
    # answers a question only the whole program can, so a consumer that adds a
    # member of its own — one more includer of a module — gets a dispatch that
    # matches none of its cases and falls off the end of one.
    property? iyi_open_travel = false

    # iyi: the proc `defer` registers for the panic walk (normalizer.cr's
    # `apply_defers`). It runs only when its frame will never resume, so a
    # variable it captures keeps narrowing outside it, and a `return`,
    # `next` or `break` leaving it is refused as leaving the `defer`.
    property? iyi_defer = false

    # iyi: generated by a `derive` (SPEC.md II.4). A macro inside the body
    # expands when the def is typed, long after the derive has returned, and
    # the program-wide questions a derive may not ask are refused there too.
    property? iyi_from_derive = false

    property? macro_def : Bool
    property? calls_super = false
    property? calls_initialize = false
    property? calls_previous_def = false
    property? uses_block_arg = false
    property? assigns_special_var = false
    property? abstract : Bool
    # iyi: `@[Share]` on the def: the block it keeps may run on other
    # threads, several at once, so every block given to it is checked where
    # it is written as a parallel task's is (SPEC.md III.4.4, III.4.13), and
    # inside the def the proc it became is the one non-`Share` value a
    # parallel block may capture or pass on. A flag rather than the
    # annotation because an instance is a clone, and a clone carries no
    # annotations.
    property? iyi_share_block = false
    property? iyi_observer_wrapped = false
    setter effect : ::Iyi::Effect? = nil

    def effect : ::Iyi::Effect?
      @effect || iyi_origin.try(&.effect)
    end

    # iyi: `@[Share(serial: workers)]`: the parameter whose literal `1` at a
    # call runs the def on the caller's thread alone, so that call's block
    # and crossing arguments are not checked (SPEC.md III.4.13). Nil when
    # every call crosses.
    property iyi_share_serial : String? = nil
    # iyi: `@[Share(crossing: {tls: "..."})]`: parameters whose values the
    # def hands to other threads, each with the sentence that says what to
    # pass instead when a call's value is not `Share`.
    property iyi_share_crossing : Hash(String, String)? = nil
    # iyi: `@[Share(elements: "...")]`: the values the def hands its block
    # are read on other threads, several at once - std/parallel's
    # `map_parallel` - so each block parameter's type must be `Share`; the
    # sentence says what to do instead when one is not.
    property iyi_share_elements : String? = nil

    def initialize(@name, @args = [] of Arg, body = nil, @receiver = nil, @block_arg = nil, @return_type = nil, @macro_def = false, @block_arity = nil, @abstract = false, @splat_index = nil, @double_splat = nil, @free_vars = nil)
      @body = Expressions.from body
    end

    def accept_children(visitor)
      @receiver.try &.accept visitor
      @args.each &.accept visitor
      @double_splat.try &.accept visitor
      @block_arg.try &.accept visitor
      @return_type.try &.accept visitor
      @body.accept visitor
    end

    def name_size
      name.size
    end

    def clone_without_location
      a_def = Def.new(@name, @args.clone, @body.clone, @receiver.clone, @block_arg.clone, @return_type.clone, @macro_def, @block_arity, @abstract, @splat_index, @double_splat.clone, @free_vars)
      a_def.calls_super = calls_super?
      a_def.calls_initialize = calls_initialize?
      a_def.calls_previous_def = calls_previous_def?
      a_def.uses_block_arg = uses_block_arg?
      a_def.assigns_special_var = assigns_special_var?
      a_def.iyi_from_impl = iyi_from_impl?
      a_def.iyi_from_artifact = iyi_from_artifact?
      a_def.iyi_body_travelled = iyi_body_travelled?
      a_def.iyi_compiler_made = iyi_compiler_made?
      # The clone of an instance answers for the same written def: an expansion
      # of one is still that method's code.
      a_def.iyi_origin = iyi_origin
      a_def.iyi_open_travel = iyi_open_travel?
      a_def.iyi_defer = iyi_defer?
      a_def.iyi_from_derive = iyi_from_derive?
      a_def.iyi_share_block = iyi_share_block?
      a_def.effect = @effect
      a_def.iyi_observer_wrapped = iyi_observer_wrapped?
      a_def.iyi_share_serial = iyi_share_serial
      a_def.iyi_share_crossing = iyi_share_crossing
      a_def.iyi_share_elements = iyi_share_elements
      a_def.name_location = name_location
      a_def.visibility = visibility
      a_def.free_var_bounds = @free_var_bounds.clone
      a_def.where_bounds = @where_bounds.clone
      a_def
    end

    def_equals_and_hash @name, @args, @body, @receiver, @block_arg, @return_type, @macro_def, @block_arity, @abstract, @splat_index, @double_splat

    def autogenerated?
      location == body.location
    end

    def has_any_args?
      args.present? || !block_arity.nil?
    end

    def pretty_print(pp) : Nil
      pp_type(pp, "Def[", "]") do
        name.pretty_print(pp)
        pp.comma
        args.pretty_print(pp)
        pp.comma
        body.pretty_print(pp)

        pp_option(pp, receiver)
        pp_option(pp, block_arg)
        pp_option(pp, return_type)
        pp_option(pp, macro_def?)
        pp_option(pp, block_arity)
        pp_option(pp, abstract?)
        pp_option(pp, splat_index)
        pp_option(pp, double_splat)
      end
    end
  end

  class Macro < ASTNode
    property name : String
    property args : Array(Arg)
    property body : ASTNode
    property double_splat : Arg?
    property block_arg : Arg?
    property name_location : Location?
    property splat_index : Int32?
    property doc : String?
    property visibility = Visibility::Public
    # iyi: `pub macro` — a macro a consumer may run (R-2, SPEC.md IV.4).
    #
    # What it exports is a name and an arity rather than types: a macro takes
    # syntax and returns syntax, and there is no type to write down. Every
    # macro already travels in an artifact, because a body that travels may
    # call one; this is what makes one of them reachable.
    property? exported = false

    def initialize(@name, @args = [] of Arg, @body = Nop.new, @block_arg = nil, @splat_index = nil, @double_splat = nil)
    end

    def accept_children(visitor)
      @args.each &.accept visitor
      @body.accept visitor
      @double_splat.try &.accept visitor
      @block_arg.try &.accept visitor
    end

    def name_size
      name.size
    end

    def clone_without_location
      m = Macro.new(@name, @args.clone, @body.clone, @block_arg.clone, @splat_index, @double_splat.clone)
      m.name_location = name_location
      m.exported = exported?
      m
    end

    def has_any_args?
      args.present? || !block_arg.nil?
    end

    def_equals_and_hash @name, @args, @body, @block_arg, @splat_index, @double_splat

    def pretty_print(pp) : Nil
      pp_type(pp, "Macro[", "]") do
        name.pretty_print(pp)
        pp.comma
        args.pretty_print(pp)
        pp.comma
        body.pretty_print(pp)
        pp_option(pp, block_arg)
        pp_option(pp, splat_index)
        pp_option(pp, double_splat)
      end
    end
  end

  abstract class UnaryExpression < ASTNode
    property exp : ASTNode

    def initialize(@exp)
    end

    def accept_children(visitor)
      @exp.accept visitor
    end

    def end_location
      @end_location || @exp.end_location
    end

    def_equals_and_hash exp

    def pretty_print(pp) : Nil
      _, _, name = self.class.name.rpartition("::")
      pp_type(pp, "#{name}[", "]") do
        exp.pretty_print(pp)
      end
    end
  end

  # Used only for flags
  class Not < UnaryExpression
    def clone_without_location
      Not.new(@exp.clone)
    end
  end

  class PointerOf < UnaryExpression
    def clone_without_location
      PointerOf.new(@exp.clone)
    end
  end

  class SizeOf < UnaryExpression
    def clone_without_location
      SizeOf.new(@exp.clone)
    end
  end

  class InstanceSizeOf < UnaryExpression
    def clone_without_location
      InstanceSizeOf.new(@exp.clone)
    end
  end

  class AlignOf < UnaryExpression
    def clone_without_location
      AlignOf.new(@exp.clone)
    end
  end

  class InstanceAlignOf < UnaryExpression
    def clone_without_location
      InstanceAlignOf.new(@exp.clone)
    end
  end

  class Out < UnaryExpression
    def clone_without_location
      Out.new(@exp.clone)
    end
  end

  class OffsetOf < ASTNode
    property offsetof_type : ASTNode
    property offset : ASTNode

    def initialize(@offsetof_type, @offset)
    end

    def accept_children(visitor)
      @offsetof_type.accept visitor
      @offset.accept visitor
    end

    def clone_without_location
      OffsetOf.new(@offsetof_type.clone, @offset.clone)
    end

    def_equals_and_hash @offsetof_type, @offset

    def pretty_print(pp) : Nil
      pp_type(pp, "OffsetOf[", "]") do
        offsetof_type.pretty_print(pp)
        pp.comma
        offset.pretty_print(pp)
      end
    end
  end

  class VisibilityModifier < ASTNode
    property modifier : Visibility
    property exp : ASTNode
    property doc : String?

    def initialize(@modifier : Visibility, @exp)
    end

    def accept_children(visitor)
      @exp.accept visitor
    end

    def clone_without_location
      VisibilityModifier.new(@modifier, @exp.clone)
    end

    def end_location
      @end_location || @exp.end_location
    end

    def_equals_and_hash modifier, exp

    def pretty_print(pp) : Nil
      pp_type(pp, "VisibilityModifier[", "]") do
        modifier.pretty_print(pp)
        pp.comma
        exp.pretty_print(pp)
      end
    end
  end

  class IsA < ASTNode
    property obj : ASTNode
    property const : ASTNode
    property? nil_check : Bool
    # iyi: the construct this check was written by — `"!"`, `".or"` or
    # `".or_panic"` — so that the semantic phase can judge the operand and name
    # it in the message. An `is_a?` the author wrote is nobody's business and
    # leaves this nil; one a compiler-known construct wrote has rules
    # (SPEC.md III.1.1).
    property error_construct : String? = nil
    # iyi: for `xs.uniq!`, the method's name and its receiver's source -
    # a `!` attached to a method call, which is the other library's in-place
    # spelling when the call answers no error (SPEC.md III.1.7a).
    property iyi_bang_call : {String, String}? = nil

    def initialize(@obj, @const, @nil_check = false)
    end

    def accept_children(visitor)
      @obj.accept visitor
      @const.accept visitor
    end

    def clone_without_location
      clone = IsA.new(@obj.clone, @const.clone, @nil_check)
      clone.error_construct = error_construct
      clone.iyi_bang_call = iyi_bang_call
      clone
    end

    def_equals_and_hash @obj, @const, @nil_check

    def pretty_print(pp) : Nil
      pp_type(pp, "IsA[", "]") do
        obj.pretty_print(pp)
        pp.comma
        const.pretty_print(pp)
        pp_option(pp, nil_check?)
      end
    end
  end

  class RespondsTo < ASTNode
    property obj : ASTNode
    property name : String

    def initialize(@obj, @name)
    end

    def accept_children(visitor)
      obj.accept visitor
    end

    def clone_without_location
      RespondsTo.new(@obj.clone, @name)
    end

    def_equals_and_hash @obj, @name

    def pretty_print(pp) : Nil
      pp_type(pp, "RespondsTo[", "]") do
        obj.pretty_print(pp)
        pp.comma
        name.pretty_print(pp)
      end
    end
  end

  class Require < ASTNode
    property string : String

    # iyi: the one the compiler writes itself, to load the prelude. A `require`
    # in a `.iyi` file is refused and told about `import`; this is not one the
    # author wrote.
    property? iyi_prelude = false

    def initialize(@string)
    end

    def clone_without_location
      node = Require.new(@string)
      node.iyi_prelude = iyi_prelude?
      node
    end

    def_equals_and_hash string

    def pretty_print(pp) : Nil
      pp_type(pp, "Require[", "]") do
        string.pretty_print(pp)
      end
    end
  end

  class When < ASTNode
    property conds : Array(ASTNode)
    property body : ASTNode
    property? exhaustive : Bool

    def initialize(@conds : Array(ASTNode), body : ASTNode? = nil, @exhaustive = false)
      @body = Expressions.from body
    end

    def self.new(cond : ASTNode, body : ASTNode? = nil, exhaustive = false)
      new([cond] of ASTNode, body, exhaustive)
    end

    def accept_children(visitor)
      @conds.each &.accept visitor
      @body.accept visitor
    end

    def clone_without_location
      When.new(@conds.clone, @body.clone, @exhaustive)
    end

    def_equals_and_hash @conds, @body, @exhaustive

    def pretty_print(pp) : Nil
      pp_type(pp, "When[", "]") do
        pp.group do
          pp_join(pp, conds)
        end
        pp.comma
        body.pretty_print(pp)
        pp_option(pp, exhaustive?)
      end
    end
  end

  class Case < ASTNode
    property cond : ASTNode?
    property whens : Array(When)
    property else : ASTNode?
    property? exhaustive : Bool
    # iyi: whether `it` names the value being matched inside every branch
    # (SPEC.md III.1.1). Decided by the parser, because the bodies have to be
    # parsed knowing `it` is a variable rather than a call; the expander is what
    # assigns it.
    property? binds_it = false

    def initialize(@cond : ASTNode?, @whens : Array(When), @else : ASTNode?, @exhaustive : Bool)
      @whens.each do |wh|
        wh.exhaustive = self.exhaustive?
      end
    end

    def accept_children(visitor)
      @cond.try &.accept visitor
      @whens.each &.accept visitor
      @else.try &.accept visitor
    end

    def clone_without_location
      clone = Case.new(@cond.clone, @whens.clone, @else.clone, @exhaustive)
      clone.binds_it = binds_it?
      clone
    end

    def_equals_and_hash @exhaustive, @cond, @whens, @else

    def pretty_print(pp) : Nil
      pp_type(pp, "Case[", "]") do
        pp.group do
          pp_join(pp, whens)
        end
        pp_option(pp, :else)
        pp_option(pp, cond)
        pp_option(pp, exhaustive?)
      end
    end
  end

  class Select < ASTNode
    property whens : Array(When)
    property else : ASTNode?

    def initialize(@whens, @else = nil)
    end

    def accept_children(visitor)
      @whens.each &.accept visitor
      @else.try &.accept visitor
    end

    def clone_without_location
      Select.new(@whens.clone, @else.clone)
    end

    def_equals_and_hash @whens, @else

    def pretty_print(pp) : Nil
      pp_type(pp, "Select[", "]") do
        pp.group do
          pp_join(pp, whens)
        end
        pp_option(pp, :else)
      end
    end
  end

  # Node that represents an implicit obj in:
  #
  #     case foo
  #     when .bar? # this is a call with an implicit obj
  #     end
  class ImplicitObj < ASTNode
    def ==(other : self)
      true
    end

    def clone_without_location
      self
    end

    def_hash

    def pretty_print(pp) : Nil
      pp.text "ImplicitObj.new"
    end
  end

  # A qualified identifier.
  #
  #     const [ '::' const ]*
  #
  class Path < ASTNode
    property names : Array(String)
    property? global : Bool
    property visibility = Visibility::Public
    # iyi: `pub LIMIT = 42` — a constant a consumer may name (R-2).
    #
    # On the path rather than on the `Assign`, because that is where a
    # constant's visibility already lives and `Assign#visibility=` already
    # forwards there. A module's own top level travels as source text, so this
    # reaches a consumer by being written back out.
    property? exported = false

    # iyi: written by a `.iyimod`'s renderer rather than by an author (SPEC.md
    # IV.1g).
    #
    # Such a path may name a type the module keeps to itself — a field of a
    # carried type is `Array(Router::Route)`, and `Route` is a `private record`.
    # R-2b is about what another module may *write*: this is the module's own
    # declaration arriving, and the type it names is unreachable to everyone
    # who did not already have it in their object code.
    property? iyi_from_artifact = false

    # iyi: written by the compiler rather than by an author: the R-2c probe,
    # the observer's `Std::Observe`, and the printed type names an artifact's
    # object code numbers or matches (IV.1g). Neither R-1's import wall nor
    # R-2's export rule applies to them.
    property? iyi_synthetic = false

    def initialize(@names : Array, @global = false)
    end

    def self.new(name : String, global = false)
      new [name], global
    end

    def self.new(name1 : String, name2 : String, global = false)
      new [name1, name2], global
    end

    def self.global(names)
      new names, true
    end

    def name_size
      names.sum(&.size) + (names.size + (global? ? 0 : -1)) * 2
    end

    # Returns true if this path has a single component
    # with the given name
    def single?(name)
      names.size == 1 && names.first == name
    end

    # Returns this path's name if it has only one part and is not global
    def single_name?
      names.first if names.size == 1 && !global?
    end

    def clone_without_location
      ident = Path.new(@names.clone, @global)
      ident.iyi_from_artifact = @iyi_from_artifact
      ident.iyi_synthetic = @iyi_synthetic
      ident
    end

    def_equals_and_hash @names, @global

    def pretty_print(pp) : Nil
      if global?
        before, after = "Path.global(", ")"
      else
        before, after = "Path[", "]"
      end
      pp_type(pp, before, after) do
        pp_join(pp, names)
      end
    end
  end

  # Class definition:
  #
  #     'class' name [ '<' superclass ]
  #       body
  #     'end'
  #
  class ClassDef < ASTNode
    property name : Path
    property body : ASTNode
    property superclass : ASTNode?
    property type_vars : Array(String)?
    property name_location : Location?
    property doc : String?
    property splat_index : Int32?
    property? abstract : Bool
    property? struct : Bool
    property visibility = Visibility::Public
    # iyi: `pub class` / `pub struct` — exported (R-2).
    property? exported = false

    def initialize(@name, body = nil, @superclass = nil, @type_vars = nil, @abstract = false, @struct = false, @splat_index = nil)
      @body = Expressions.from body
    end

    def accept_children(visitor)
      @superclass.try &.accept visitor
      @body.accept visitor
    end

    def clone_without_location
      clone = ClassDef.new(@name, @body.clone, @superclass.clone, @type_vars.clone, @abstract, @struct, @splat_index)
      clone.name_location = name_location
      clone
    end

    def_equals_and_hash @name, @body, @superclass, @type_vars, @abstract, @struct, @splat_index

    def pretty_print(pp) : Nil
      pp_type(pp, "ClassDef[", "]") do
        name.pretty_print(pp)
        pp_option(pp, superclass)
        pp_option(pp, type_vars)
        pp_option(pp, abstract?)
        pp_option(pp, struct?)
        pp_option(pp, body)
      end
    end
  end

  # Module definition:
  #
  #     'module' name
  #       body
  #     'end'
  #
  # iyi: `trait Greet ... end`
  #
  # A named set of required methods, associated types and default methods.
  # Replaces Crystal's mixin modules; see SPEC.md R-3 and II.6.
  class TraitDef < ASTNode
    property name : Path
    property body : ASTNode
    property type_vars : Array(String)?
    # `type Elem` — the associated types this trait declares, in the order
    # they are written. Collected by the parser rather than found while
    # visiting the body, because the trait's type has to be created before the
    # body is visited and these are part of what it is.
    property assoc_types : Array(String)?
    # `trait Ord : Eq` — the traits an implementer must already implement.
    # A requirement, not an inclusion: `Ord` does not hand its implementers
    # `Eq`'s methods, it insists they have their own `impl Eq for ...`, which
    # is what keeps R-3 the only way a type acquires a trait.
    property supertraits : Array(ASTNode)?
    property name_location : Location?
    property doc : String?
    property visibility = Visibility::Public
    # `pub trait` — exported from the module, so it appears in `.iyimod`.
    property? exported = false

    def initialize(@name, body = nil, @type_vars = nil, @exported = false, @assoc_types = nil, @supertraits = nil)
      @body = Expressions.from body
    end

    def accept_children(visitor)
      @supertraits.try &.each &.accept visitor
      @body.accept visitor
    end

    def clone_without_location
      clone = TraitDef.new(@name, @body.clone, @type_vars.clone, @exported, @assoc_types.clone, @supertraits.clone)
      clone.name_location = name_location
      clone
    end

    def_equals_and_hash @name, @body, @type_vars, @exported, @assoc_types, @supertraits
  end

  # iyi: `read(path)!` — propagate an error member out of the enclosing method
  # (SPEC.md III.1.2).
  #
  # If the value is a non-error member of its union, the expression evaluates to
  # it; if it is an error member, it is returned from the enclosing method. Kept
  # as a node of its own rather than desugared at parse time so that `to_s` and
  # the formatter still write the operator the author wrote; the normalizer
  # expands it.
  class Propagate < ASTNode
    property exp : ASTNode

    def initialize(@exp)
    end

    def accept_children(visitor)
      @exp.accept visitor
    end

    def clone_without_location
      Propagate.new(@exp.clone)
    end

    def_equals_and_hash @exp
  end

  # iyi: `defer f.close` — cleanup that runs however the scope is left
  # (SPEC.md III.1.4).
  #
  # `begin`/`ensure` stopped covering cleanup once errors became values returned
  # early, because the interesting exit is now an ordinary `return` in the
  # middle of a body. `defer` names the cleanup where the resource is acquired
  # instead of wrapping everything after it in a block.
  #
  # Kept as a node of its own rather than desugared at parse time so that `to_s`
  # writes back what the author wrote; the normalizer expands it.
  class Defer < ASTNode
    property exp : ASTNode

    def initialize(@exp)
    end

    def accept_children(visitor)
      @exp.accept visitor
    end

    def clone_without_location
      Defer.new(@exp.clone)
    end

    def_equals_and_hash @exp
  end

  # iyi: `read_port().or(8080)` and `read_port().or_panic` — take the value out
  # of an error union without writing a `case` (SPEC.md III.1.3).
  #
  # These cannot be ordinary methods, which is why they are a node. By II.1 an
  # ordinary call on `Int32 | ConfigError` would require *both* members to
  # implement it, and a method every error type has to supply is exactly what
  # this design is avoiding. So the compiler knows them, and `or` / `or_panic`
  # are not names an iyi program can use for anything else.
  #
  # `default` is nil for `.or_panic`, which has no value to fall back to.
  class Recover < ASTNode
    property exp : ASTNode
    property default : ASTNode?

    def initialize(@exp, @default = nil)
    end

    def panic?
      @default.nil?
    end

    def accept_children(visitor)
      @exp.accept visitor
      @default.try &.accept visitor
    end

    def clone_without_location
      Recover.new(@exp.clone, @default.clone)
    end

    def_equals_and_hash @exp, @default
  end

  # iyi: `type Elem` in a trait, `type Elem = String` in an impl (SPEC.md II.6).
  #
  # An associated type is an *output* of the impl, not an input the caller
  # picks: a collection iterates one way, so `arr.map` must not have to say
  # which element type it means. That is the whole difference from a trait
  # parameter, and it is why a trait with associated types can be implemented
  # only once for a given type.
  class AssocTypeDecl < ASTNode
    property name : String
    # The type the impl supplies. `nil` in a trait, which declares the name
    # and requires each impl to answer it.
    property value : ASTNode?
    # Set by the parser on the declarations that sit directly in a trait or
    # impl body — the only place one means anything. Anything else carrying
    # this node is rejected in the semantic phase.
    property? in_type_body = false
    property name_location : Location?
    property doc : String?

    def initialize(@name, @value = nil)
    end

    def accept_children(visitor)
      @value.try &.accept visitor
    end

    def clone_without_location
      clone = AssocTypeDecl.new(@name, @value.clone)
      clone.in_type_body = in_type_body?
      clone.name_location = name_location
      clone
    end

    def_equals_and_hash @name, @value
  end

  # iyi: `impl Greet for User ... end`, `impl Greet for Box(T) forall T`
  #
  # Coherence (R-3): must live in the module defining the trait or the type.
  # SPEC.md IV.4 shows the import DAG makes duplicate impls unrepresentable.
  class ImplDef < ASTNode
    property trait : Path
    # `impl Into(String) for User` — the arguments a parameterised trait is
    # implemented at (SPEC.md II.6). Kept beside the path rather than folded
    # into a `Generic` node, because the checks that follow — coherence and
    # the required-method check — need the trait's own type, not an
    # instantiation of it.
    property trait_args : Array(ASTNode)?
    # Named `target` rather than `type`: ASTNode already declares
    # `@type : Iyi::Type?` for the inferred type of every node.
    property target : ASTNode
    property body : ASTNode
    # The names introduced by `forall`. They are the impl's own, bound
    # positionally to the target's parameters — see SPEC.md II.7.
    property type_vars : Array(String)?
    # `forall T : Show` — the trait each parameter is bounded by, if any.
    property type_var_bounds : Hash(String, ASTNode)?
    # `type Elem = String` — the answer this impl gives to each associated
    # type the trait declares.
    property assoc_types : Hash(String, ASTNode)?
    property name_location : Location?
    property doc : String?
    property visibility = Visibility::Public

    def initialize(@trait, @target, body = nil, @type_vars = nil, @type_var_bounds = nil, @trait_args = nil, @assoc_types = nil)
      @body = Expressions.from body
    end

    def accept_children(visitor)
      @trait.accept visitor
      @trait_args.try &.each &.accept visitor
      @target.accept visitor
      @body.accept visitor
    end

    def clone_without_location
      clone = ImplDef.new(@trait.clone, @target.clone, @body.clone, @type_vars.clone, @type_var_bounds.clone, @trait_args.clone, @assoc_types.clone)
      clone.name_location = name_location
      clone
    end

    def_equals_and_hash @trait, @trait_args, @target, @body, @type_vars, @type_var_bounds, @assoc_types
  end

  # iyi: `module app/user` — the compilation-unit header (R-1).
  #
  # Must be the first statement in a file. Unlike Crystal's `module`, this
  # declares which module the file belongs to and has no body.
  class ModuleHeader < ASTNode
    property path : Array(String)

    def initialize(@path)
    end

    def clone_without_location
      ModuleHeader.new(@path.dup)
    end

    def_equals_and_hash @path
  end

  # iyi: `import std/json`, `import std/json::{parse, Any}`, `import
  # std/json::*` (SPEC.md R-2b, II.3). The module is loaded by all three;
  # the second brings the names it lists into unqualified scope and the
  # third every name the module exports. The parser adds a `UsingDecl`
  # beside an import that names anything, and that node is what scope is
  # made of.
  class ImportDecl < ASTNode
    property path : Array(String)

    # iyi: `pub import x` — the import is re-exported: whoever imports
    # *this* module may reach `x` as if they had imported it themselves.
    # The facade rule (SPEC.md R-1): a module's public surface may
    # include its dependencies, but only by saying so.
    property exported = false

    # The names `::{a, b}` brings into scope, or nil.
    property names : Array(String)?
    # Where each name sits, parallel to `names` - a rename reaches them.
    property name_locations : Array(Location)?
    # `::*`: every name the module exports.
    property? glob = false

    def initialize(@path, @names = nil, @name_locations = nil, @glob = false)
    end

    # Whether this import brings names into scope as well as the module.
    def scopes? : Bool
      @glob || !@names.nil?
    end

    def clone_without_location
      decl = ImportDecl.new(@path.dup, @names.dup, @name_locations.dup, @glob)
      decl.exported = @exported
      decl
    end

    def_equals_and_hash @path, @exported, @names, @glob
  end

  # iyi: the scope half of `import x::{a, b}` and `import x::*`, made by
  # the parser beside the import (`Parser#iyi_scope_imported_names`) -
  # there is no `using` keyword; it is the one name the source has no
  # spelling for. Brings exported names into unqualified scope where it
  # stands. Written by the consumer, never by the library; see SPEC.md
  # II.3.
  class UsingDecl < ASTNode
    property path : Array(String)
    # nil means "everything exported"; otherwise the selected names.
    property names : Array(String)?
    # Where each selected name sits, parallel to `names` — an import's names
    # are references to the defs they select, and rename has to reach them.
    property name_locations : Array(Location)?

    def initialize(@path, @names = nil, @name_locations = nil)
    end

    def clone_without_location
      UsingDecl.new(@path.dup, @names.dup, @name_locations.dup)
    end

    def_equals_and_hash @path, @names
  end

  class ModuleDef < ASTNode
    property name : Path
    property body : ASTNode
    property type_vars : Array(String)?
    property splat_index : Int32?
    property name_location : Location?
    property doc : String?
    property visibility = Visibility::Public

    # iyi: true when this node came from a `module app/greeter` header rather
    # than from Crystal's `module` keyword. The two are not the same thing: an
    # iyi module is a compilation unit whose `def`s are functions in lexical
    # scope, so a type nested inside it may call them unqualified. Crystal
    # modules do not work that way, and existing `.cr` code must keep
    # resolving exactly as it does now — hence the flag rather than a change
    # in how modules behave.
    property? iyi_unit = false

    def initialize(@name, body = nil, @type_vars = nil, @splat_index = nil)
      @body = Expressions.from body
    end

    def accept_children(visitor)
      @body.accept visitor
    end

    def clone_without_location
      clone = ModuleDef.new(@name, @body.clone, @type_vars.clone, @splat_index)
      clone.name_location = name_location
      clone.iyi_unit = iyi_unit?
      clone
    end

    def_equals_and_hash @name, @body, @type_vars

    def pretty_print(pp) : Nil
      pp_type(pp, "ModuleDef[", "]") do
        name.pretty_print(pp)
        pp_option(pp, type_vars)
        pp_option(pp, body)
      end
    end
  end

  # Annotation definition:
  #
  #     'annotation' name
  #     'end'
  #
  class AnnotationDef < ASTNode
    property name : Path
    property doc : String?
    property name_location : Location?
    # iyi: `pub annotation Checker` — an annotation another module writes
    # (R-2). A shard's own annotation is applied by its consumers, which is
    # what makes it part of the surface rather than the module's own.
    property? exported = false

    def initialize(@name)
    end

    def accept_children(visitor)
    end

    def clone_without_location
      clone = AnnotationDef.new(@name)
      clone.name_location = name_location
      clone
    end

    def_equals_and_hash @name

    def pretty_print(pp) : Nil
      pp_type(pp, "AnnotationDef[", "]") do
        name.pretty_print(pp)
      end
    end
  end

  # While expression.
  #
  #     'while' cond
  #       body
  #     'end'
  #
  class While < ASTNode
    property cond : ASTNode
    property body : ASTNode

    def initialize(@cond, body = nil)
      @body = Expressions.from body
    end

    def accept_children(visitor)
      @cond.accept visitor
      @body.accept visitor
    end

    def clone_without_location
      While.new(@cond.clone, @body.clone)
    end

    def_equals_and_hash @cond, @body

    def pretty_print(pp) : Nil
      pp_type(pp, "While[", "]") do
        cond.pretty_print(pp)
        pp_option(pp, body) unless body.is_a?(Nop)
      end
    end
  end

  # Until expression.
  #
  #     'until' cond
  #       body
  #     'end'
  #
  class Until < ASTNode
    property cond : ASTNode
    property body : ASTNode

    def initialize(@cond, body = nil)
      @body = Expressions.from body
    end

    def accept_children(visitor)
      @cond.accept visitor
      @body.accept visitor
    end

    def clone_without_location
      Until.new(@cond.clone, @body.clone)
    end

    def_equals_and_hash @cond, @body

    def pretty_print(pp) : Nil
      pp_type(pp, "Until[", "]") do
        cond.pretty_print(pp)
        pp_option(pp, body) unless body.is_a?(Nop)
      end
    end
  end

  class Generic < ASTNode
    # Usually a Path, but can also be a TypeNode in the case of a
    # custom array/hash-like literal.
    property name : ASTNode
    property type_vars : Array(ASTNode)
    property named_args : Array(NamedArgument)?

    property suffix : Suffix

    enum Suffix
      None
      Question # T?
      Asterisk # T*
      Bracket  # T[N]
    end

    def initialize(@name, @type_vars : Array, @named_args = nil, @suffix = Suffix::None)
    end

    def self.new(name, type_var : ASTNode)
      new name, [type_var] of ASTNode
    end

    def accept_children(visitor)
      @name.accept visitor
      @type_vars.each &.accept visitor
      @named_args.try &.each &.accept visitor
    end

    def clone_without_location
      generic = Generic.new(@name.clone, @type_vars.clone, @named_args.clone, @suffix)
      generic
    end

    def_equals_and_hash @name, @type_vars, @named_args

    def pretty_print(pp) : Nil
      if suffix.none?
        before, after = "Generic[", "]"
      else
        before, after = "Generic.#{suffix.to_s.downcase}(", ")"
      end
      pp_type(pp, before, after) do
        name.pretty_print(pp)
        pp.comma
        type_vars.pretty_print(pp)
        pp_option(pp, named_args)
      end
    end
  end

  class TypeDeclaration < ASTNode
    property doc : String?
    property var : ASTNode
    property declared_type : ASTNode
    property value : ASTNode?

    def initialize(@var, @declared_type, @value = nil)
    end

    def accept_children(visitor)
      var.accept visitor
      declared_type.accept visitor
      value.try &.accept visitor
    end

    def name_size
      var = @var
      case var
      when Var
        var.name.size
      when InstanceVar
        var.name.size
      when ClassVar
        var.name.size
      when Global
        var.name.size
      when Path
        var.name_size
      else
        raise "can't happen"
      end
    end

    def clone_without_location
      TypeDeclaration.new(@var.clone, @declared_type.clone, @value.clone)
    end

    def_equals_and_hash @var, @declared_type, @value

    def pretty_print(pp) : Nil
      pp_type(pp, "TypeDeclaration[", "]") do
        var.pretty_print(pp)
        pp.comma
        declared_type.pretty_print(pp)
        pp_option(pp, value)
      end
    end
  end

  class UninitializedVar < ASTNode
    property var : ASTNode
    property declared_type : ASTNode

    def initialize(@var, @declared_type)
    end

    def accept_children(visitor)
      var.accept visitor
      declared_type.accept visitor
    end

    def name_size
      var = @var
      case var
      when Var
        var.name.size
      when InstanceVar
        var.name.size
      when ClassVar
        var.name.size
      else
        raise "can't happen"
      end
    end

    def clone_without_location
      UninitializedVar.new(@var.clone, @declared_type.clone)
    end

    def_equals_and_hash @var, @declared_type

    def pretty_print(pp) : Nil
      pp_type(pp, "UninitializedVar[", "]") do
        var.pretty_print(pp)
        pp.comma
        declared_type.pretty_print(pp)
      end
    end
  end

  class Rescue < ASTNode
    property body : ASTNode
    property types : Array(ASTNode)?
    property name : String?

    def initialize(body = nil, @types = nil, @name = nil)
      @body = Expressions.from body
    end

    def accept_children(visitor)
      @body.accept visitor
      @types.try &.each &.accept visitor
    end

    def clone_without_location
      Rescue.new(@body.clone, @types.clone, @name)
    end

    def_equals_and_hash @body, @types, @name

    def pretty_print(pp) : Nil
      pp_type(pp, "Rescue[", "]") do
        comma = false
        unless body.is_a?(Nop)
          body.pretty_print(pp)
          comma = true
        end
        c = pp_option(pp, types, comma: comma)
        comma ||= c
        pp_option(pp, name, comma: comma)
      end
    end
  end

  class ExceptionHandler < ASTNode
    property body : ASTNode
    property rescues : Array(Rescue)?
    property else : ASTNode?
    property ensure : ASTNode?
    property implicit = false
    property suffix = false

    # The location of the `else` keyword if present.
    property else_location : Location?

    # The location of the `ensure` keyword if present.
    property ensure_location : Location?

    def initialize(body = nil, @rescues = nil, @else = nil, @ensure = nil)
      @body = Expressions.from body
    end

    def accept_children(visitor)
      @body.accept visitor
      @rescues.try &.each &.accept visitor
      @else.try &.accept visitor
      @ensure.try &.accept visitor
    end

    def clone_without_location
      ex = ExceptionHandler.new(@body.clone, @rescues.clone, @else.clone, @ensure.clone)
      ex.implicit = implicit
      ex.suffix = suffix
      ex.iyi_defer = iyi_defer?
      # iyi: a def's body is cloned when it is typed, and the `ensure` it
      # carries is refused at its keyword (MainVisitor, ExceptionHandler).
      ex.else_location = else_location
      ex.ensure_location = ensure_location
      ex
    end

    # iyi: the handler `defer` lowers to (normalizer.cr, `apply_defers`),
    # which is the one `ensure` an iyi program may carry: a written
    # `ensure` is refused, because a panic unwinds by registry and skips
    # it, and this one is the registry's own pop.
    property? iyi_defer = false

    def_equals_and_hash @body, @rescues, @else, @ensure

    def pretty_print(pp) : Nil
      pp_type(pp, "ExceptionHandler[", "]") do
        comma = false
        c = pp_option(pp, rescues, comma: comma)
        comma ||= c
        c = pp_option(pp, self.else, comma: comma)
        comma ||= c
        c = pp_option(pp, self.ensure, comma: comma)
        comma ||= c
        c = pp_option(pp, implicit, comma: comma)
        comma ||= c
        c = pp_option(pp, suffix, comma: comma)
        comma ||= c
        pp_option(pp, body, comma: comma) unless body.is_a?(Nop)
      end
    end
  end

  class ProcLiteral < ASTNode
    property def : Def

    def initialize(@def = Def.new("->"))
    end

    def accept_children(visitor)
      @def.accept visitor
    end

    def clone_without_location
      ProcLiteral.new(@def.clone)
    end

    def_equals_and_hash @def

    def pretty_print(pp) : Nil
      pp_type(pp, "ProcLiteral[", "]") do
        @def.pretty_print(pp)
      end
    end
  end

  class ProcPointer < ASTNode
    property obj : ASTNode?
    property name : String
    property args : Array(ASTNode)
    property? global : Bool

    def initialize(@obj, @name, @args = [] of ASTNode, @global = false)
    end

    def accept_children(visitor)
      @obj.try &.accept visitor
      @args.each &.accept visitor
    end

    def clone_without_location
      ProcPointer.new(@obj.clone, @name, @args.clone, @global)
    end

    def_equals_and_hash @obj, @name, @args, @global

    def pretty_print(pp) : Nil
      pp_type(pp, "ProcPointer[", "]") do
        if obj = @obj
          obj.pretty_print(pp)
          pp.comma
        end
        name.pretty_print(pp)
        unless args.empty?
          pp.comma
          args.pretty_print(pp)
        end
        pp_option(pp, global?)
      end
    end

    def has_any_args?
      args.present?
    end
  end

  class Union < ASTNode
    property types : Array(ASTNode)
    property? parens : Bool

    def self.parens(type : ASTNode)
      # Wrap existing union in parens if it doesn't already have parens
      if type.is_a?(Union) && !type.parens?
        return type.tap { |t| t.parens = true }
      end

      new [type] of ASTNode, parens: true
    end

    def initialize(@types, @parens = false)
    end

    # A union with only one element typically represents parenthesis in the type grammar: `(A)`
    def singleton?
      types.size == 1
    end

    def accept_children(visitor)
      @types.each &.accept visitor
    end

    def clone_without_location
      Union.new(@types.clone, @parens)
    end

    def_equals_and_hash types, parens?

    def pretty_print(pp) : Nil
      if parens?
        before, after = "Union.parens(", ")"
      else
        before, after = "Union[", "]"
      end
      pp_type(pp, before, after) do
        pp_join(pp, types)
      end
    end
  end

  class Self < ASTNode
    def ==(other : self)
      true
    end

    def clone_without_location
      Self.new
    end

    def_hash

    def pretty_print(pp) : Nil
      pp.text "Self.new"
    end
  end

  abstract class ControlExpression < ASTNode
    property exp : ASTNode?

    def initialize(@exp : ASTNode? = nil)
    end

    def accept_children(visitor)
      @exp.try &.accept visitor
    end

    def end_location
      @end_location || @exp.try(&.end_location)
    end

    def_equals_and_hash exp

    def pretty_print(pp) : Nil
      _, _, name = self.class.name.rpartition("::")
      pp_type(pp, "#{name}[", "]") do
        exp.pretty_print(pp)
      end
    end
  end

  class Return < ControlExpression
    # iyi: set on the `return` that `expr!` expands into, so that a propagation
    # with nowhere to return to can be reported as the rule it breaks rather
    # than as a stray `return` (SPEC.md III.5).
    property? from_propagate = false

    def clone_without_location
      clone = Return.new(@exp.clone)
      clone.from_propagate = from_propagate?
      clone
    end
  end

  class Break < ControlExpression
    def clone_without_location
      Break.new(@exp.clone)
    end
  end

  class Next < ControlExpression
    def clone_without_location
      Next.new(@exp.clone)
    end
  end

  class Yield < ASTNode
    property exps : Array(ASTNode)
    property scope : ASTNode?
    property? has_parentheses = false

    def initialize(@exps = [] of ASTNode, @scope = nil, @has_parentheses = false)
    end

    def accept_children(visitor)
      @scope.try &.accept visitor
      @exps.each &.accept visitor
    end

    def clone_without_location
      Yield.new(@exps.clone, @scope.clone, @has_parentheses)
    end

    def end_location
      @end_location || @exps.last?.try(&.end_location)
    end

    def_equals_and_hash @exps, @scope, @has_parentheses

    def pretty_print(pp) : Nil
      pp_type(pp, "Yield[", "]") do
        pp.group do
          pp_join(pp, exps)
        end
        pp_option(pp, scope, comma: !@exps.empty?)
        pp_option(pp, has_parentheses?)
      end
    end
  end

  class Include < ASTNode
    property name : ASTNode

    def initialize(@name)
    end

    def accept_children(visitor)
      @name.accept visitor
    end

    def clone_without_location
      Include.new(@name)
    end

    def end_location
      @end_location || @name.end_location
    end

    def_equals_and_hash name

    def pretty_print(pp) : Nil
      pp_type(pp, "Include[", "]") do
        name.pretty_print(pp)
      end
    end
  end

  class Extend < ASTNode
    property name : ASTNode

    def initialize(@name)
    end

    def accept_children(visitor)
      @name.accept visitor
    end

    def clone_without_location
      Extend.new(@name)
    end

    def end_location
      @end_location || @name.end_location
    end

    def_equals_and_hash name

    def pretty_print(pp) : Nil
      pp_type(pp, "Extend[", "]") do
        name.pretty_print(pp)
      end
    end
  end

  class LibDef < ASTNode
    property name : Path
    property doc : String?
    property body : ASTNode
    property name_location : Location?
    property visibility = Visibility::Public

    def initialize(@name, body = nil)
      @body = Expressions.from body
    end

    def accept_children(visitor)
      @body.accept visitor
    end

    def clone_without_location
      clone = LibDef.new(@name, @body.clone)
      clone.name_location = name_location
      clone
    end

    def_equals_and_hash @name, @body

    def pretty_print(pp) : Nil
      pp_type(pp, "LibDef[", "]") do
        name.pretty_print(pp)
        pp.comma
        body.pretty_print(pp)
      end
    end
  end

  class FunDef < ASTNode
    property name : String
    property args : Array(Arg)
    property return_type : ASTNode?
    property body : ASTNode?
    property real_name : String
    property doc : String?
    property? varargs : Bool
    property name_location : Location?

    def initialize(@name, @args = [] of Arg, @return_type = nil, @varargs = false, @body = nil, @real_name = name)
    end

    def accept_children(visitor)
      @args.each &.accept visitor
      @return_type.try &.accept visitor
      @body.try &.accept visitor
    end

    def clone_without_location
      clone = FunDef.new(@name, @args.clone, @return_type.clone, @varargs, @body.clone, @real_name)
      clone.name_location = name_location
      clone
    end

    def name_size
      @name.size
    end

    def has_any_args?
      args.present? || varargs
    end

    def_equals_and_hash @name, @args, @return_type, @varargs, @body, @real_name

    def pretty_print(pp) : Nil
      pp_type(pp, "FunDef[", "]") do
        name.pretty_print(pp)
        pp.comma if args.present?
        pp.group do
          pp_join(pp, args)
        end
        pp_option(pp, return_type)
        pp_option(pp, varargs?)
        pp_option(pp, real_name)
        pp_option(pp, body)
      end
    end
  end

  class TypeDef < ASTNode
    property name : String
    property doc : String?
    property type_spec : ASTNode
    property name_location : Location?

    def initialize(@name, @type_spec)
    end

    def accept_children(visitor)
      @type_spec.accept visitor
    end

    def clone_without_location
      clone = TypeDef.new(@name, @type_spec.clone)
      clone.name_location = name_location
      clone
    end

    def_equals_and_hash @name, @type_spec

    def pretty_print(pp) : Nil
      pp_type(pp, "TypeDef[", "]") do
        name.pretty_print(pp)
        pp.comma
        type_spec.pretty_print(pp)
      end
    end
  end

  # A c struct/union definition inside a lib declaration
  class CStructOrUnionDef < ASTNode
    property name : String
    property doc : String?
    property body : ASTNode
    property? union : Bool

    def initialize(@name, body = nil, @union = false)
      @body = Expressions.from(body)
    end

    def accept_children(visitor)
      @body.accept visitor
    end

    def clone_without_location
      CStructOrUnionDef.new(@name, @body.clone, @union)
    end

    def_equals_and_hash @name, @union, @body

    def pretty_print(pp) : Nil
      pp_type(pp, "CStructOrUnionDef[", "]") do
        name.pretty_print(pp)
        pp.comma
        body.pretty_print(pp)
        pp_option(pp, union?)
      end
    end
  end

  class EnumDef < ASTNode
    property name : Path
    property members : Array(ASTNode)
    property base_type : ASTNode?
    property doc : String?
    property visibility = Visibility::Public
    # iyi: `pub enum`. A module that hands out a value of an enum has to be able
    # to hand out the enum, and R-2b keeps an unexported name unreachable rather
    # than merely unmentioned.
    property? exported = false

    def initialize(@name, @members = [] of ASTNode, @base_type = nil)
    end

    def accept_children(visitor)
      @members.each &.accept visitor
      @base_type.try &.accept visitor
    end

    def clone_without_location
      EnumDef.new(@name, @members.clone, @base_type.clone)
    end

    def_equals_and_hash @name, @members, @base_type

    def pretty_print(pp) : Nil
      pp_type(pp, "EnumDef[", "]") do
        name.pretty_print(pp)
        pp.comma if members.present?
        pp.group do
          pp_join(pp, members)
        end
        pp_option(pp, base_type)
      end
    end
  end

  class ExternalVar < ASTNode
    property name : String
    property doc : String?
    property type_spec : ASTNode
    property real_name : String?

    def initialize(@name, @type_spec, @real_name = nil)
    end

    def accept_children(visitor)
      @type_spec.accept visitor
    end

    def clone_without_location
      ExternalVar.new(@name, @type_spec.clone, @real_name)
    end

    def_equals_and_hash @name, @type_spec, @real_name

    def pretty_print(pp) : Nil
      pp_type(pp, "ExternalVar[", "]") do
        name.pretty_print(pp)
        pp.comma
        type_spec.pretty_print(pp)
        pp_option(pp, real_name)
      end
    end
  end

  class Alias < ASTNode
    property name : Path
    property value : ASTNode
    property doc : String?
    property visibility = Visibility::Public
    # iyi: `pub alias Errors = Hash(...)` — a name for a type another module
    # writes (R-2). It travels in the artifact as what it resolved to.
    property? exported = false

    def initialize(@name : Path, @value : ASTNode)
    end

    def accept_children(visitor)
      @value.accept visitor
    end

    def clone_without_location
      Alias.new(@name.clone, @value.clone)
    end

    def_equals_and_hash @name, @value

    def pretty_print(pp) : Nil
      pp_type(pp, "Alias[", "]") do
        name.pretty_print(pp)
        pp.comma
        value.pretty_print(pp)
      end
    end
  end

  class Metaclass < ASTNode
    property name : ASTNode

    def initialize(@name)
    end

    def accept_children(visitor)
      @name.accept visitor
    end

    def clone_without_location
      Metaclass.new(@name.clone)
    end

    def_equals_and_hash name

    def pretty_print(pp) : Nil
      pp_type(pp, "Metaclass[", "]") do
        name.pretty_print(pp)
      end
    end
  end

  # obj as to
  class Cast < ASTNode
    property obj : ASTNode
    property to : ASTNode

    def initialize(@obj : ASTNode, @to : ASTNode)
    end

    def accept_children(visitor)
      @obj.accept visitor
      @to.accept visitor
    end

    def clone_without_location
      Cast.new(@obj.clone, @to.clone)
    end

    def end_location
      @end_location || @to.end_location
    end

    def_equals_and_hash @obj, @to

    def pretty_print(pp) : Nil
      pp_type(pp, "Cast[", "]") do
        obj.pretty_print(pp)
        pp.comma
        to.pretty_print(pp)
      end
    end
  end

  # obj.as?(to)
  class NilableCast < ASTNode
    property obj
    property to

    def initialize(@obj : ASTNode, @to : ASTNode)
    end

    def accept_children(visitor)
      @obj.accept visitor
      @to.accept visitor
    end

    def clone_without_location
      NilableCast.new(@obj.clone, @to.clone)
    end

    def end_location
      @end_location || @to.end_location
    end

    def_equals_and_hash @obj, @to

    def pretty_print(pp) : Nil
      pp_type(pp, "NilableCast[", "]") do
        obj.pretty_print(pp)
        pp.comma
        to.pretty_print(pp)
      end
    end
  end

  # typeof(exp, exp, ...)
  class TypeOf < ASTNode
    property expressions : Array(ASTNode)

    def initialize(@expressions)
    end

    def accept_children(visitor)
      @expressions.each &.accept visitor
    end

    def clone_without_location
      TypeOf.new(@expressions.clone)
    end

    def_equals_and_hash expressions

    def pretty_print(pp) : Nil
      pp_type(pp, "TypeOf[", "]") do
        pp.group do
          pp_join(pp, expressions)
        end
      end
    end
  end

  class Annotation < ASTNode
    property path : Path
    property args : Array(ASTNode)
    property named_args : Array(NamedArgument)?
    property doc : String?
    # iyi: true on `@[Unsafe("why")]` when it is its file's first statement,
    # the mark that says the module handles raw memory (SPEC.md III.13).
    # The parser sets it, and only there is the mark a mark: elsewhere a
    # positional `@[Unsafe]` is refused.
    property? iyi_file_mark = false

    def initialize(@path, @args = [] of ASTNode, @named_args = nil)
    end

    def accept_children(visitor)
      @path.accept visitor
      @args.each &.accept visitor
      @named_args.try &.each &.accept visitor
    end

    def clone_without_location
      Annotation.new(@path.clone, @args.clone, @named_args.clone)
    end

    def has_any_args?
      args.present? || !named_args.nil?
    end

    def_equals_and_hash path, args, named_args

    def pretty_print(pp) : Nil
      pp_type(pp, "Annotation[", "]") do
        path.pretty_print(pp)
        unless !@args.empty?
          pp.comma
          args.pretty_print(pp)
        end
        pp_option(pp, named_args)
      end
    end
  end

  # A macro expression,
  # surrounded by {{ ... }} (output = true)
  # or by {% ... %} (output = false)
  class MacroExpression < ASTNode
    property exp : ASTNode
    property? output : Bool

    def initialize(@exp : ASTNode, @output = true)
    end

    def accept_children(visitor)
      @exp.accept visitor
    end

    def clone_without_location
      MacroExpression.new(@exp.clone, @output)
    end

    def_equals_and_hash exp, output?

    def pretty_print(pp) : Nil
      pp_type(pp, "MacroExpression[", "]") do
        exp.pretty_print(pp)
        pp_option(pp, output?, default: true)
      end
    end
  end

  # Free text that is part of a macro
  class MacroLiteral < ASTNode
    property value : String

    def initialize(@value : String)
    end

    def clone_without_location
      self
    end

    def_equals_and_hash value

    def pretty_print(pp) : Nil
      pp_type(pp, "MacroLiteral[", "]") do
        value.pretty_print(pp)
      end
    end
  end

  class MacroVerbatim < UnaryExpression
    def clone_without_location
      MacroVerbatim.new(@exp.clone)
    end
  end

  # if inside a macro
  #
  #     {% 'if' cond %}
  #       then
  #     {% 'else' %}
  #       else
  #     {% 'end' %}
  class MacroIf < ASTNode
    property cond : ASTNode
    property then : ASTNode
    property else : ASTNode
    property? is_unless : Bool

    def initialize(@cond, a_then = nil, a_else = nil, @is_unless : Bool = false)
      @then = Expressions.from a_then
      @else = Expressions.from a_else
    end

    def accept_children(visitor)
      @cond.accept visitor
      @then.accept visitor
      @else.accept visitor
    end

    def clone_without_location
      MacroIf.new(@cond.clone, @then.clone, @else.clone, @is_unless)
    end

    def_equals_and_hash @cond, @then, @else, @is_unless

    def pretty_print(pp) : Nil
      pp_type(pp, "MacroIf[", "]") do
        cond.pretty_print(pp)
        pp.comma
        @then.pretty_print(pp)
        unless @else.is_a?(Nop)
          pp.comma
          @else.pretty_print(pp)
          pp_option(pp, is_unless?)
        end
      end
    end
  end

  # for inside a macro:
  #
  #    {% for x1, x2, ..., xn in exp %}
  #      body
  #    {% end %}
  class MacroFor < ASTNode
    property vars : Array(Var)
    property exp : ASTNode
    property body : ASTNode

    def initialize(@vars, @exp, @body)
    end

    def accept_children(visitor)
      @vars.each &.accept visitor
      @exp.accept visitor
      @body.accept visitor
    end

    def clone_without_location
      MacroFor.new(@vars.clone, @exp.clone, @body.clone)
    end

    def_equals_and_hash @vars, @exp, @body

    def pretty_print(pp) : Nil
      pp_type(pp, "MacroFor[", "]") do
        vars.pretty_print(pp)
        pp.comma
        exp.pretty_print(pp)
        pp.comma
        body.pretty_print(pp)
      end
    end
  end

  # A uniquely named variable inside a macro (like %var)
  class MacroVar < ASTNode
    property name : String
    property exps : Array(ASTNode)?

    def initialize(@name : String, @exps = nil)
    end

    def accept_children(visitor)
      @exps.try &.each &.accept visitor
    end

    def clone_without_location
      MacroVar.new(@name, @exps.clone)
    end

    def_equals_and_hash @name, @exps

    def pretty_print(pp) : Nil
      pp_type(pp, "MacroVar[", "]") do
        name.pretty_print(pp)
        pp_option(pp, exps)
      end
    end
  end

  # An underscore matches against any type
  class Underscore < ASTNode
    def ==(other : self)
      true
    end

    def clone_without_location
      Underscore.new
    end

    def_hash

    def pretty_print(pp) : Nil
      pp.text "Underscore.new"
    end
  end

  class Splat < UnaryExpression
    def clone_without_location
      Splat.new(@exp.clone)
    end
  end

  class DoubleSplat < UnaryExpression
    def clone_without_location
      DoubleSplat.new(@exp.clone)
    end
  end

  class MagicConstant < ASTNode
    property name : Token::Kind

    def initialize(@name : Token::Kind)
    end

    def clone_without_location
      MagicConstant.new(@name)
    end

    def expand_node(location, end_location)
      case name
      when .magic_line?
        MagicConstant.expand_line_node(location)
      when .magic_end_line?
        MagicConstant.expand_line_node(end_location)
      when .magic_file?
        MagicConstant.expand_file_node(location)
      when .magic_dir?
        MagicConstant.expand_dir_node(location)
      else
        raise "BUG: unknown magic constant: #{name}"
      end
    end

    def self.expand_line_node(location)
      NumberLiteral.new(expand_line(location))
    end

    def self.expand_line(location)
      # An inline macro's text knows its own line (`VirtualFile#line_origins`).
      if location && (file = location.filename).is_a?(VirtualFile) && (line = file.line_origins.try &.[location.line_number]?)
        return line
      end
      (location.try(&.expanded_location) || location).try(&.line_number) || 0
    end

    def self.expand_file_node(location)
      StringLiteral.new(expand_file(location))
    end

    def self.expand_file(location)
      location.try(&.original_filename.to_s) || "?"
    end

    def self.expand_dir_node(location)
      StringLiteral.new(expand_dir(location))
    end

    def self.expand_dir(location)
      location.try(&.dirname) || "?"
    end

    def_equals_and_hash name

    def pretty_print(pp) : Nil
      pp_type(pp, "MagicConstant[", "]") do
        name.pretty_print(pp)
      end
    end
  end

  class Asm < ASTNode
    property text : String
    property outputs : Array(AsmOperand)?
    property inputs : Array(AsmOperand)?
    property clobbers : Array(String)?
    property? volatile : Bool
    property? alignstack : Bool
    property? intel : Bool
    property? can_throw : Bool

    def initialize(@text, @outputs = nil, @inputs = nil, @clobbers = nil, @volatile = false, @alignstack = false, @intel = false, @can_throw = false)
    end

    def accept_children(visitor)
      @outputs.try &.each &.accept visitor
      @inputs.try &.each &.accept visitor
    end

    def clone_without_location
      Asm.new(@text, @outputs.clone, @inputs.clone, @clobbers, @volatile, @alignstack, @intel, @can_throw)
    end

    def_equals_and_hash text, outputs, inputs, clobbers, volatile?, alignstack?, intel?, can_throw?

    def pretty_print(pp) : Nil
      pp_type(pp, "Asm[", "]") do
        text.pretty_print(pp)
        pp_option(pp, outputs)
        pp_option(pp, inputs)
        pp_option(pp, clobbers)
        pp_option(pp, :volatile?)
        pp_option(pp, :alignstack?)
        pp_option(pp, :intel?)
        pp_option(pp, :can_throw?)
      end
    end
  end

  class AsmOperand < ASTNode
    property constraint : String
    property exp : ASTNode

    def initialize(@constraint : String, @exp : ASTNode)
    end

    def accept_children(visitor)
      @exp.accept visitor
    end

    def clone_without_location
      AsmOperand.new(@constraint, @exp)
    end

    def_equals_and_hash constraint, exp

    def pretty_print(pp) : Nil
      pp_type(pp, "AsmOperand[", "]") do
        constraint.pretty_print(pp)
        pp.comma
        exp.pretty_print(pp)
      end
    end
  end

  enum Visibility : Int8
    Public
    Protected
    Private
  end
end

require "./to_s"
